//! Runtime fallback model management for Whisper models.
//!
//! This module owns the runtime Whisper fallback truth for the `develop`
//! branch. If embedded Whisper is unavailable, every caller should resolve a
//! model from here instead of re-implementing its own precedence rules.

use anyhow::{Context, Result, anyhow};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant};

use crate::hf_cache;

/// Default Whisper model name used for runtime fallback lookup.
pub const DEFAULT_MODEL: &str = "whisper-large-v3-turbo";
/// Hugging Face repo backing [`DEFAULT_MODEL`], used for cache lookup and for
/// the Settings → Dictation download. fp16 weights: no q8→F32 dequantization
/// on load, at the cost of a larger download than the q8 repo.
pub const DEFAULT_WHISPER_REPO: &str = "mlx-community/whisper-large-v3-turbo";
/// Official Transformers tokenizer paired with Whisper large-v3-turbo.
pub(crate) const TOKENIZER_WHISPER_REPO: &str = "openai/whisper-large-v3-turbo";
/// Pinned OpenAI Whisper asset. The checksum is asserted by the installer.
pub(crate) const MEL_FILTERS_URL: &str = "https://raw.githubusercontent.com/openai/whisper/5f86d1d86363843179951550570367b37c5d6f78/whisper/assets/mel_filters.npz";
/// Files that must all be present for a directory to count as a usable model.
const REQUIRED_MODEL_FILES: [&str; 3] = ["config.json", "tokenizer.json", "mel_filters.npz"];
/// Weight file names, of which **any one** satisfies the completeness check —
/// upstream repos ship either `model.safetensors` or `weights.safetensors`.
const REQUIRED_MODEL_WEIGHTS: [&str; 2] = crate::whisper_weights::SUPPORTED_NAMES;

/// Report the canonical location when known, retaining a failed input for a
/// diagnostic row. Readiness is established separately by the typed validator;
/// returning an input here never certifies it usable or on internal media.
fn canonicalize_or_self(path: PathBuf) -> PathBuf {
    match hf_cache::resolve_local_path(&path) {
        Ok(canonical) => canonical,
        Err(err) => {
            tracing::warn!(
                "canonicalize failed for {} ({err}); using non-canonical path",
                path.display()
            );
            path
        }
    }
}

/// Expand a leading `~/` in operator-provided model paths.
fn expand_home_path(value: &str) -> PathBuf {
    if let Some(relative) = value.strip_prefix("~/")
        && let Some(home) = std::env::var_os("HOME")
    {
        return PathBuf::from(home).join(relative);
    }
    PathBuf::from(value)
}

/// Whether `path` holds a fully usable, structurally valid Whisper model.
fn is_complete_whisper_model_dir(path: &Path) -> bool {
    validate_whisper_model_bundle(path).is_ok()
}

/// Validate every artifact required by the runtime loader.
///
/// Safetensors validation is structural rather than cryptographic: the format
/// has no payload checksum. The validator checks the complete tensor table,
/// dtype allowlist, byte sizes, contiguous offsets, and final file length.
pub fn validate_whisper_model_bundle(path: &Path) -> Result<()> {
    let resolved = hf_cache::validate_model_directory(path)?;
    crate::whisper_weights::validate_whisper_model_bundle(&resolved)
}

/// One child of the user's models directory. Status uses the loader's own
/// validator, so a renamed quantized bundle is still refused.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ModelDirectoryInfo {
    pub name: String,
    pub bytes_on_disk: u64,
    pub status: String,
    pub detail: String,
    pub duplicate_tokenizer_with: Option<String>,
}

fn disk_bytes(path: &Path) -> Result<u64> {
    use std::os::unix::fs::MetadataExt;
    let metadata = fs::symlink_metadata(path)?;
    if !metadata.file_type().is_dir() {
        return Ok(metadata.blocks() * 512);
    }
    let mut bytes = metadata.blocks() * 512;
    // nosemgrep: rust.actix.path-traversal.tainted-path.tainted-path -- recursion starts at a child returned by read_dir under the configured models root; symlinks are not followed.
    for child in fs::read_dir(path)? {
        bytes += disk_bytes(&child?.path())?;
    }
    Ok(bytes)
}

fn tokenizer_hash(path: &Path) -> Result<(u64, [u8; 32])> {
    // nosemgrep: rust.actix.path-traversal.tainted-path.tainted-path -- callers pass only regular files returned by read_dir of one model directory.
    let mut file = fs::File::open(path)?;
    let size = file.metadata()?.len();
    let mut digest = Sha256::new();
    let mut buffer = [0u8; 1024 * 1024];
    loop {
        let read = file.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        digest.update(&buffer[..read]);
    }
    Ok((size, digest.finalize().into()))
}

pub fn inspect_model_directories(
    data_dir: &Path,
    active_model: Option<&Path>,
) -> Result<Vec<ModelDirectoryInfo>> {
    let root = data_dir.join("models");
    // nosemgrep: rust.actix.path-traversal.tainted-path.tainted-path -- data_dir is the application's configured local data directory, never request input.
    let entries = match fs::read_dir(&root) {
        Ok(entries) => entries,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(error) => return Err(error.into()),
    };
    let active = active_model.and_then(|path| hf_cache::resolve_local_path(path).ok());
    let mut models = Vec::new();
    let mut tokenizers = Vec::new();
    for entry in entries {
        let entry = entry?;
        let path = entry.path();
        let metadata = fs::symlink_metadata(&path)?;
        if !metadata.file_type().is_dir() && !metadata.file_type().is_symlink() {
            continue;
        }
        let name = entry.file_name().to_string_lossy().into_owned();
        let is_active = active.as_ref().is_some_and(|selected| {
            hf_cache::resolve_local_path(&path).ok().as_ref() == Some(selected)
        });
        let verdict = if name == "moshiko-q8" || name == "moshika-q8" {
            let mut config = if name == "moshiko-q8" {
                crate::conversation::MoshiConfig::moshiko()
            } else {
                crate::conversation::MoshiConfig::moshika()
            };
            config.model_path = path.join("model.q8.gguf");
            config.mimi_path = root.join("csm-1b/mimi.safetensors");
            config.validate().map_err(anyhow::Error::msg)
        } else if name == "csm-1b" {
            if path.join("mimi.safetensors").is_file() {
                Ok(())
            } else {
                Err(anyhow!("Mimi codec weights are missing"))
            }
        } else {
            validate_whisper_model_bundle(&path)
        };
        let (status, detail) = if is_active {
            ("active", "Selected by the runtime".to_string())
        } else if verdict.is_ok() {
            ("usable", "Runtime loader accepts this bundle".to_string())
        } else {
            let error = verdict.unwrap_err();
            let refused_by_loader = error.chain().any(|cause| {
                let message = cause.to_string();
                message == "quantized Whisper config is unsupported"
                    || message.starts_with("quantized Whisper companion tensor refused:")
            });
            let detail = format!("{error:#}");
            if refused_by_loader {
                ("refused", detail)
            } else {
                ("broken", detail)
            }
        };
        let index = models.len();
        if metadata.file_type().is_dir() {
            for child in fs::read_dir(&path)? {
                let child = child?;
                if child.file_name().to_string_lossy().starts_with("tokenizer")
                    && child.file_type()?.is_file()
                {
                    let (size, hash) = tokenizer_hash(&child.path())?;
                    tokenizers.push((index, size, hash));
                }
            }
        }
        models.push(ModelDirectoryInfo {
            name,
            bytes_on_disk: disk_bytes(&path)?,
            status: status.to_string(),
            detail,
            duplicate_tokenizer_with: None,
        });
    }
    // Compare by content; matching names or file sizes alone do not prove
    // that two tokenizer payloads can share physical blocks.
    let names: Vec<String> = models.iter().map(|model| model.name.clone()).collect();
    for (left, size, hash) in &tokenizers {
        for (right, other_size, other_hash) in &tokenizers {
            if left != right && size == other_size && hash == other_hash {
                let left_name = &names[*left];
                let right_name = &names[*right];
                if let Some(model) = models.iter_mut().find(|model| &model.name == left_name) {
                    model.duplicate_tokenizer_with = Some(right_name.clone());
                }
            }
        }
    }
    models.sort_by(|a, b| a.name.cmp(&b.name));
    Ok(models)
}

pub fn remove_model_directory(
    data_dir: &Path,
    name: &str,
    active_model: Option<&Path>,
) -> Result<()> {
    anyhow::ensure!(
        matches!(
            Path::new(name).components().next(),
            Some(std::path::Component::Normal(_))
        ) && Path::new(name).components().count() == 1,
        "model name must identify one directory"
    );
    let path = data_dir.join("models").join(name);
    let metadata = fs::symlink_metadata(&path)
        .with_context(|| format!("model directory {} is missing", path.display()))?;
    anyhow::ensure!(
        metadata.file_type().is_dir() || metadata.file_type().is_symlink(),
        "model is not a directory"
    );
    let active = active_model.and_then(|path| path.canonicalize().ok());
    anyhow::ensure!(
        active
            .as_ref()
            .is_none_or(|selected| path.canonicalize().ok().as_ref() != Some(selected)),
        "the active model cannot be removed"
    );
    if metadata.file_type().is_symlink() {
        fs::remove_file(&path)?;
    } else {
        fs::remove_dir_all(&path)?;
    }
    Ok(())
}

#[cfg(test)]
use crate::whisper_weights::resolve_valid_whisper_weights_path;
/// Resolve the first structurally valid supported weight file.
///
/// Upstream snapshots may contain either filename, and stale composition can
/// leave both behind. Preserve the documented filename priority, but never let
/// an invalid primary shadow a valid alternative that the runtime can load.
pub(crate) use crate::whisper_weights::{
    resolve_compatible_whisper_weights_path, validate_safetensors_file,
};

/// Whether a candidate models root owns at least one complete Whisper model.
///
/// A bundled `Resources/models` directory may contain only another model
/// family (for example the semantic embedder). Treating mere directory
/// existence as Whisper ownership shadows the user-installed fp16 model and
/// could incorrectly select a quantized cache instead.
fn models_root_contains_complete_whisper_model(path: &Path) -> bool {
    let Ok(path) = hf_cache::resolve_local_path(path) else {
        return false;
    };
    fs::read_dir(path).is_ok_and(|entries| {
        entries
            .filter_map(std::result::Result::ok)
            .any(|entry| is_complete_whisper_model_dir(&entry.path()))
    })
}

/// Find a complete Hugging Face cache snapshot for a model reference.
///
/// A reference containing `/` is treated as a repo id and looked up directly.
/// The bare [`DEFAULT_MODEL`] alias maps to [`DEFAULT_WHISPER_REPO`]. Any other
/// bare name is a models-dir alias, not a repo, so it yields `None` here.
fn hf_snapshot_for_model(model_ref: &str) -> Result<Option<PathBuf>> {
    let trimmed = model_ref.trim();
    if trimmed.is_empty() {
        return Ok(None);
    }

    let repo = if trimmed.contains('/') {
        trimmed
    } else if trimmed == DEFAULT_MODEL {
        DEFAULT_WHISPER_REPO
    } else {
        return Ok(None);
    };
    hf_cache::find_snapshot_with_any_matching_checked(
        repo,
        &REQUIRED_MODEL_FILES,
        &REQUIRED_MODEL_WEIGHTS,
        |path| {
            validate_whisper_model_bundle(path)?;
            Ok(true)
        },
    )
}

/// Find a warm default-repo snapshot containing one valid config/weights pair.
fn find_cached_default_model_pair() -> Option<PathBuf> {
    hf_cache::find_snapshot_with_any_matching(
        DEFAULT_WHISPER_REPO,
        &["config.json"],
        &REQUIRED_MODEL_WEIGHTS,
        |snapshot| crate::whisper_weights::validate_whisper_model_pair(snapshot).is_ok(),
    )
}

/// Find a warm OpenAI snapshot containing a parseable Whisper tokenizer.
fn find_cached_whisper_tokenizer(
    architecture: crate::whisper_weights::WhisperArchitecture,
) -> Option<PathBuf> {
    hf_cache::find_snapshot_with_any_matching(
        TOKENIZER_WHISPER_REPO,
        &["tokenizer.json"],
        &[],
        |snapshot| {
            crate::whisper_weights::validate_whisper_tokenizer_for_architecture(
                &snapshot.join("tokenizer.json"),
                architecture,
            )
            .is_ok()
        },
    )
}

/// Compose every available official warm-cache artifact and report final truth.
fn complete_default_model_from_warm_cache(dest: &Path) -> Result<bool> {
    if crate::whisper_weights::validate_whisper_model_pair(dest).is_err()
        && let Some(snapshot) = find_cached_default_model_pair()
        && snapshot != dest
    {
        copy_default_model_pair(&snapshot, dest)?;
    }
    if let Ok(architecture) =
        crate::whisper_weights::load_whisper_architecture(&dest.join("config.json"))
        && let Some(snapshot) = find_cached_whisper_tokenizer(architecture)
    {
        copy_model_files(&snapshot, dest, &["tokenizer.json"], true)?;
    }
    Ok(is_complete_whisper_model_dir(dest))
}

/// Owner of the resolved runtime models directory.
///
/// Scope is deliberately narrow: it locates and inspects model directories on
/// disk. It performs no loading and no downloading, and it is only consulted
/// when embedded Whisper is unavailable.
pub struct ModelManager {
    models_dir: PathBuf,
}

impl ModelManager {
    /// Create a new ModelManager for runtime fallback lookup.
    ///
    /// Resolves the runtime models directory:
    /// 1. Bundled .app: Contents/Resources/models/
    /// 2. Development: ./models/ relative to executable
    /// 3. Fallback: ~/.x9bus/models/
    pub fn new() -> Result<Self> {
        let models_dir = Self::resolve_models_dir()?;
        Ok(Self { models_dir })
    }

    /// Locate the models directory. Resolution is read-only: nothing is created.
    ///
    /// Order: `CODESCRIBE_MODELS_DIR` override, bundled `Contents/Resources/models`,
    /// the development tree two levels above the executable, a repo-root-relative
    /// `../../models`, and finally `~/.x9bus/models`, which is returned even
    /// when it does not exist; callers treat a missing directory as no models.
    fn resolve_models_dir() -> Result<PathBuf> {
        // Environment override
        if let Ok(path) = std::env::var("CODESCRIBE_MODELS_DIR") {
            let p = expand_home_path(path.trim());
            if let Ok(resolved) = hf_cache::resolve_local_path(&p)
                && resolved.is_dir()
            {
                return Ok(p);
            }
        }

        let exe = std::env::current_exe().context("Failed to get executable path")?;
        let exe_dir = exe.parent().context("Failed to get executable directory")?;

        // 1. Bundled .app: Contents/MacOS/binary -> Contents/Resources/models/
        let bundled_path = exe_dir.join("../Resources/models");
        if models_root_contains_complete_whisper_model(&bundled_path) {
            return bundled_path
                .canonicalize()
                .context("Failed to canonicalize bundled models path");
        }

        // 2. Development: exe in target/debug/ -> ../../models/
        // NOTE: deliberately NOT matched from target/debug/deps (test
        // binaries): the repo models/ dir holds only Silero, and models_dir
        // means "directory with ALL models" — hijacking it from tests sends
        // runtime Whisper resolution to the wrong place.
        let dev_path = exe_dir.join("../../models");
        if models_root_contains_complete_whisper_model(&dev_path) {
            return dev_path
                .canonicalize()
                .context("Failed to canonicalize dev models path");
        }

        // 3. Direct ./models/ (running from repo root)
        let local_path = PathBuf::from("../../models");
        if models_root_contains_complete_whisper_model(&local_path) {
            return local_path
                .canonicalize()
                .context("Failed to canonicalize local models path");
        }

        // 4. Fallback: ~/.x9bus/models/ (lowercase!)
        // Anchored to HOME, not CODESCRIBE_DATA_DIR: an isolated data dir
        // (read-only CLI decodes, parity) must still find the installed model.
        let home = std::env::var("HOME").unwrap_or_else(|_| ".".to_string());
        let user_models = PathBuf::from(&home).join(".x9bus/models");
        Ok(user_models)
    }

    /// Where a model of this name would live: the path itself if `model_name` is
    /// an existing absolute path, otherwise the name joined onto the models dir.
    ///
    /// Purely positional — the returned path is not checked for completeness and
    /// need not exist.
    pub fn get_model_path(&self, model_name: &str) -> PathBuf {
        // An explicit absolute reference remains explicit even if its volume
        // is disconnected; the validator must retain the actual failure.
        let candidate = PathBuf::from(model_name);
        if candidate.is_absolute() {
            return candidate;
        }

        self.models_dir.join(model_name)
    }

    /// Resolve a reference that may be a path or a models-dir alias.
    ///
    /// Accepts explicit paths even while unavailable, retaining their identity
    /// for diagnostics, before falling back to models-directory alias semantics.
    pub fn resolve_model_reference(&self, model_ref: &str) -> PathBuf {
        let candidate = expand_home_path(model_ref);
        if candidate.is_absolute() || model_ref.starts_with("./") || model_ref.starts_with("../") {
            return candidate;
        }
        if hf_cache::resolve_local_path(&candidate).is_ok() {
            return candidate;
        }

        self.models_dir.join(model_ref)
    }

    /// Whether the reference resolves to a *complete* model directory.
    ///
    /// A directory that exists but is missing weights or metadata reports
    /// `false` — existence alone is not the contract.
    pub fn check_model_exists(&self, model_name: &str) -> bool {
        let path = self.resolve_model_reference(model_name);
        is_complete_whisper_model_dir(&path)
    }

    /// Sorted names of every complete model in the models directory.
    ///
    /// Half-downloaded directories are filtered out rather than listed, so the
    /// result is safe to surface as user-selectable options. A missing models
    /// directory yields an empty list, not an error.
    pub fn list_models(&self) -> Result<Vec<String>> {
        let Ok(models_dir) = hf_cache::resolve_local_path(&self.models_dir) else {
            return Ok(Vec::new());
        };
        if !models_dir.is_dir() {
            return Ok(Vec::new());
        }

        let mut out = Vec::new();
        let entries = fs::read_dir(&models_dir).context("Failed to read models directory")?;
        for entry in entries {
            let entry = entry.context("Failed to read models directory entry")?;
            let path = entry.path();
            if hf_cache::resolve_local_path(&path).is_ok_and(|resolved| resolved.is_dir()) {
                // Only advertise fully usable Whisper models, not half-downloaded shells.
                if is_complete_whisper_model_dir(&path)
                    && let Some(name) = path.file_name().and_then(|s| s.to_str())
                {
                    out.push(name.to_string());
                }
            }
        }
        out.sort();
        Ok(out)
    }

    /// The resolved models directory this manager is anchored to.
    pub fn models_dir(&self) -> &PathBuf {
        &self.models_dir
    }
}

/// Resolve the authoritative runtime Whisper fallback model path.
///
/// Precedence:
/// 1. Explicit `CODESCRIBE_MODEL_PATH`
/// 2. Configured local model path / models-dir alias
/// 3. Configured Hugging Face repo snapshot
/// 4. Default models-dir alias (`whisper-large-v3-turbo`)
/// 5. Default Hugging Face snapshot (`mlx-community/whisper-large-v3-turbo`)
pub fn resolve_runtime_whisper_model_path(configured_model: Option<&str>) -> Result<PathBuf> {
    if let Ok(path) = std::env::var("CODESCRIBE_MODEL_PATH")
        && !path.trim().is_empty()
    {
        // An explicit path is the operator's choice of model. A bundle that
        // does not validate is refused here: resolving another model instead
        // would report a transcription of a model nobody asked for.
        let candidate = expand_home_path(path.trim());
        validate_whisper_model_bundle(&candidate).with_context(|| {
            format!(
                "CODESCRIBE_MODEL_PATH names {}, which is not a usable Whisper model",
                candidate.display()
            )
        })?;
        return Ok(canonicalize_or_self(candidate));
    }

    let mut path_failure = None;
    let manager = ModelManager::new()?;
    let configured_model = configured_model
        .map(str::trim)
        .filter(|value| !value.is_empty());

    if let Some(model_ref) = configured_model {
        let local_candidate = manager.resolve_model_reference(model_ref);
        match validate_whisper_model_bundle(&local_candidate) {
            Ok(()) => return Ok(canonicalize_or_self(local_candidate)),
            Err(error) => {
                let missing = error
                    .downcast_ref::<hf_cache::CachePathStatus>()
                    .is_some_and(|status| {
                        matches!(status, hf_cache::CachePathStatus::Missing { .. })
                    });
                if path_failure.is_none()
                    && (!missing
                        || Path::new(model_ref).is_absolute()
                        || model_ref.starts_with("~/")
                        || model_ref.starts_with("./")
                        || model_ref.starts_with("../"))
                {
                    path_failure = Some(error);
                }
            }
        }

        match hf_snapshot_for_model(model_ref) {
            Ok(Some(snapshot)) => return Ok(snapshot),
            Ok(None) => {}
            Err(error) => {
                if path_failure.is_none() {
                    path_failure = Some(error);
                }
            }
        }
    }

    let default_local = manager.get_model_path(DEFAULT_MODEL);
    match validate_whisper_model_bundle(&default_local) {
        Ok(()) => return Ok(canonicalize_or_self(default_local)),
        Err(error) => {
            let missing = error
                .downcast_ref::<hf_cache::CachePathStatus>()
                .is_some_and(|status| matches!(status, hf_cache::CachePathStatus::Missing { .. }));
            if path_failure.is_none() && !missing {
                path_failure = Some(error);
            }
        }
    }

    match hf_snapshot_for_model(DEFAULT_MODEL) {
        Ok(Some(snapshot)) => return Ok(snapshot),
        Ok(None) => {}
        Err(error) => {
            if path_failure.is_none() {
                path_failure = Some(error);
            }
        }
    }

    if let Some(error) = path_failure {
        return Err(error);
    }

    Err(anyhow!(
        "Unquantized Whisper runtime model not available.\n\
         Public builds do not embed Whisper; install it from Settings → Dictation,\n\
         set CODESCRIBE_MODEL_PATH, configure LOCAL_MODEL, or warm the Hugging Face cache.\n\n\
         Quantized q8 models are intentionally refused.\n\n\
         Download with: make download-model\n\
         Or: Settings → Dictation → Download Whisper",
    ))
}

/// Live status of the default local Whisper model for Settings / bridge.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WhisperModelStatus {
    /// Transcription can start: either embedded, or a complete model on disk.
    pub available: bool,
    /// The binary carries an embedded payload, so no download is ever required.
    pub embedded: bool,
    /// Resolved on-disk model directory, when one was found.
    pub path: Option<String>,
    /// Directory a download writes into, for display (`~` for the home prefix).
    pub models_dir: String,
    /// Model alias the runtime fallback looks for ([`DEFAULT_MODEL`]).
    pub model_id: String,
    /// Hugging Face repo a download would pull from ([`DEFAULT_WHISPER_REPO`]).
    pub repo: String,
    /// Short human size hint for the UI (not a network probe).
    pub size_hint: String,
}

/// Render `path` with the home directory written as `~`, as the UI shows it.
fn display_with_home_tilde(path: &Path) -> String {
    let display = path.display().to_string();
    let Some(home) = std::env::var_os("HOME") else {
        return display;
    };
    let home = Path::new(&home);
    match path.strip_prefix(home) {
        Ok(relative) => format!("~/{}", relative.display()),
        Err(_) => display,
    }
}

/// Snapshot whether Whisper is embedded, already on disk, or still needs download.
///
/// Reading the status is also where a `.partial` left next to a model that is
/// now complete is dropped: this is the one call that runs whenever a surface
/// showing the model appears, and the `.partial` convention is owned here.
pub fn whisper_model_status() -> WhisperModelStatus {
    let embedded = crate::stt::whisper::embedded::is_embedded_available();
    let manager = ModelManager::new().ok();
    if let Some(manager) = &manager {
        let default_dir = manager.get_model_path(DEFAULT_MODEL);
        if is_complete_whisper_model_dir(&default_dir) {
            remove_partial_files(&default_dir);
        }
    }
    let path = resolve_runtime_whisper_model_path(None)
        .ok()
        .map(|p| p.display().to_string());
    let models_dir = manager
        .as_ref()
        .map(|manager| display_with_home_tilde(manager.models_dir()))
        .unwrap_or_else(|| "~/.x9bus/models".to_string());
    WhisperModelStatus {
        available: embedded || path.is_some(),
        embedded,
        path,
        models_dir,
        model_id: DEFAULT_MODEL.to_string(),
        repo: DEFAULT_WHISPER_REPO.to_string(),
        size_hint: "~1.6 GB".to_string(),
    }
}

/// One selectable (or visibly refused) local Whisper model.
///
/// The canonical catalog behind Settings → Dictation → Whisper. Built from the
/// same resolver, validator and inventory the runtime uses — never from a
/// parallel scanner — so a row the picker offers is a row the loader accepts.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WhisperModelOption {
    /// Value persisted as `LOCAL_MODEL`: a models-dir alias, an HF repo id, or
    /// an explicit path. The runtime resolver accepts all three forms.
    pub id: String,
    /// Human label, e.g. `Large v3 Turbo · FP16`.
    pub label: String,
    /// Resolved on-disk directory this option loads from.
    pub path: String,
    /// `models_dir` | `hf_cache` | `configured_path` | `env_override`.
    pub source: String,
    /// The runtime loader accepts this bundle.
    pub usable: bool,
    /// Short refusal/incompleteness reason when the bundle is not selectable.
    pub reason: Option<String>,
    /// The runtime resolution for the current configuration lands on this row
    /// (compared by resolved path identity, not by string equality).
    pub active: bool,
}

/// The available rows and whether optional cache discovery is still in flight.
pub struct WhisperCatalogInventory {
    pub options: Vec<WhisperModelOption>,
    pub discovery_pending: bool,
}

#[derive(Default)]
struct WhisperCacheScan {
    options: Vec<WhisperModelOption>,
    in_flight: bool,
    completed: Option<Instant>,
}

/// One bounded worker per cache root. A filesystem call cannot be cancelled
/// safely; a stalled root therefore retains its worker, never accumulating
/// another one on every refresh or preventing healthy roots from publishing.
#[derive(Default)]
struct WhisperModelCatalogDiscovery {
    scans: Mutex<HashMap<PathBuf, WhisperCacheScan>>,
    changed: Condvar,
}

impl WhisperModelCatalogDiscovery {
    fn snapshot<F>(
        self: &Arc<Self>,
        bases: &[PathBuf],
        budget: Duration,
        read: F,
    ) -> (Vec<WhisperModelOption>, bool)
    where
        F: Fn(&Path) -> Vec<WhisperModelOption> + Send + Sync + 'static,
    {
        let read = Arc::new(read);
        let deadline = Instant::now() + budget;
        let mut scans = self.scans.lock().unwrap_or_else(|error| error.into_inner());
        for base in bases {
            let scan = scans.entry(base.clone()).or_default();
            if scan.in_flight
                || scan
                    .completed
                    .is_some_and(|when| when.elapsed() < Duration::from_secs(2))
            {
                continue;
            }
            scan.in_flight = true;
            let owner = Arc::clone(self);
            let base = base.clone();
            let worker_base = base.clone();
            let read = Arc::clone(&read);
            if let Err(error) = std::thread::Builder::new()
                .name("whisper-cache-catalog".into())
                .spawn(move || {
                    let options = read(&worker_base);
                    let mut scans = owner
                        .scans
                        .lock()
                        .unwrap_or_else(|error| error.into_inner());
                    let scan = scans.entry(worker_base).or_default();
                    scan.options = options;
                    scan.completed = Some(Instant::now());
                    scan.in_flight = false;
                    owner.changed.notify_all();
                })
            {
                let scan = scans
                    .get_mut(&base)
                    .expect("scan registered before spawning");
                scan.in_flight = false;
                scan.completed = Some(Instant::now());
                tracing::warn!(%error, "Cannot start optional Whisper cache discovery");
            }
        }
        while bases.iter().any(|base| scans[base].in_flight) {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                break;
            }
            let (next, _) = self
                .changed
                .wait_timeout(scans, remaining)
                .unwrap_or_else(|error| error.into_inner());
            scans = next;
        }
        let pending = bases.iter().any(|base| scans[base].in_flight);
        let mut options = Vec::new();
        for base in bases {
            for option in &scans[base].options {
                // Preserve cache-root precedence for the same HF repository.
                if !options
                    .iter()
                    .any(|known: &WhisperModelOption| known.id == option.id)
                {
                    options.push(option.clone());
                }
            }
        }
        (options, pending)
    }
}

/// Whether a directory that failed validation still belongs to the Whisper
/// family (a broken or refused Whisper bundle), as opposed to another model
/// family (embedder, Moshi, Silero) that must stay out of the Whisper picker.
fn is_whisper_family_dir(path: &Path, name: &str) -> bool {
    if name.to_ascii_lowercase().contains("whisper") {
        return true;
    }
    let Ok(config) = hf_cache::resolve_local_path(&path.join("config.json")) else {
        return false;
    };
    crate::whisper_weights::read_bounded_metadata_file(
        &config,
        crate::whisper_weights::MAX_WHISPER_CONFIG_BYTES,
        "config",
    )
    .map(|config| {
        std::str::from_utf8(&config).is_ok()
            && (config
                .windows(b"\"n_mels\"".len())
                .any(|part| part == b"\"n_mels\"")
                || config
                    .windows(b"whisper".len())
                    .any(|part| part.eq_ignore_ascii_case(b"whisper")))
    })
    .unwrap_or(false)
}

/// Short single-line refusal reason for the picker; quantized bundles get the
/// explicit cause instead of a generic validation error.
fn short_validation_reason(error: &anyhow::Error) -> String {
    if let Some(status) = error.downcast_ref::<hf_cache::CachePathStatus>() {
        return status.to_string();
    }
    if error
        .chain()
        .any(|cause| cause.to_string().contains("quantized"))
    {
        return "Quantized weights are not supported by the local engine".to_string();
    }
    let message = format!("{error:#}");
    message
        .split(':')
        .next()
        .unwrap_or("invalid Whisper model bundle")
        .trim()
        .chars()
        .take(160)
        .collect()
}

/// `whisper-large-v3-turbo` / `mlx-community/whisper-large-v3` → `Large v3 Turbo`.
/// Version tokens (`v3`) and pure numbers keep their case; every other token is
/// capitalized. Usable rows carry the `· FP16` mark — the only weight format
/// the runtime accepts.
fn whisper_display_label(reference: &str, usable: bool) -> String {
    let base = reference.rsplit('/').next().unwrap_or(reference);
    let base = base.strip_prefix("whisper-").unwrap_or(base);
    let mut words = Vec::new();
    for token in base.split(['-', '_']) {
        if token.is_empty() {
            continue;
        }
        let is_version =
            token.starts_with('v') && token.chars().nth(1).is_some_and(|ch| ch.is_ascii_digit());
        if is_version || token.chars().all(|ch| ch.is_ascii_digit()) {
            words.push(token.to_string());
        } else {
            let mut chars = token.chars();
            if let Some(first) = chars.next() {
                words.push(first.to_uppercase().collect::<String>() + chars.as_str());
            }
        }
    }
    let name = if words.is_empty() {
        reference.to_string()
    } else {
        words.join(" ")
    };
    if usable {
        format!("{name} · FP16")
    } else {
        name
    }
}

/// Validate and record one catalog row, deduplicated by resolved path identity.
fn push_whisper_option(
    id: String,
    path: PathBuf,
    source: &str,
    active: Option<&PathBuf>,
    options: &mut Vec<WhisperModelOption>,
    seen: &mut Vec<PathBuf>,
) {
    // Validate the selected path before canonicalization loses a cache alias's
    // exact trust boundary. Preserve the typed cause for the existing UI field.
    let validation = validate_whisper_model_bundle(&path);
    let canonical = canonicalize_or_self(path);
    if seen.contains(&canonical) {
        return;
    }
    seen.push(canonical.clone());
    let usable = validation.is_ok();
    let reason = validation
        .err()
        .map(|error| short_validation_reason(&error));
    let is_active = active == Some(&canonical);
    options.push(WhisperModelOption {
        label: whisper_display_label(&id, usable),
        id,
        path: canonical.display().to_string(),
        source: source.to_string(),
        usable,
        reason,
        active: is_active,
    });
}

/// The canonical catalog of local Whisper model options.
///
/// Local Whisper-family children, the configured reference and explicit model
/// override are checked first. Optional Hugging Face cache roots are read and
/// validated independently, with a bounded wait and an explicit pending flag.
/// Complete and refused/broken bundles retain the loader's own validation
/// result. Rows are deduplicated by resolved path identity; this performs no
/// disk-wide scan or tensor loading.
pub fn whisper_model_options(configured: Option<&str>) -> WhisperCatalogInventory {
    let active = resolve_runtime_whisper_model_path(configured)
        .ok()
        .map(canonicalize_or_self);
    let configured = configured.map(str::trim).filter(|value| !value.is_empty());
    let mut options: Vec<WhisperModelOption> = Vec::new();
    let mut seen: Vec<PathBuf> = Vec::new();

    // 1. Whisper-family children of the resolved models directory.
    if let Ok(manager) = ModelManager::new()
        && let Ok(root) = hf_cache::resolve_local_path(manager.models_dir())
        && let Ok(entries) = fs::read_dir(root)
    {
        for entry in entries.flatten() {
            let path = entry.path();
            let Ok(metadata) = fs::symlink_metadata(&path) else {
                continue;
            };
            if !metadata.file_type().is_dir() && !metadata.file_type().is_symlink() {
                continue;
            }
            let name = entry.file_name().to_string_lossy().into_owned();
            if !is_complete_whisper_model_dir(&path) && !is_whisper_family_dir(&path, &name) {
                continue;
            }
            push_whisper_option(
                name,
                path,
                "models_dir",
                active.as_ref(),
                &mut options,
                &mut seen,
            );
        }
    }

    // The configured reference and override must not wait for optional caches.
    if let Some(reference) = configured
        && let Ok(manager) = ModelManager::new()
    {
        let path = manager.resolve_model_reference(reference);
        if hf_cache::resolve_local_path(&path).is_ok()
            || Path::new(reference).is_absolute()
            || reference.starts_with("~/")
            || reference.starts_with("./")
            || reference.starts_with("../")
        {
            push_whisper_option(
                reference.to_string(),
                path,
                "configured_path",
                active.as_ref(),
                &mut options,
                &mut seen,
            );
        }
    }

    // 4. The explicit env override is always visible, never silently merged.
    if let Ok(value) = std::env::var("CODESCRIBE_MODEL_PATH") {
        let value = value.trim();
        if !value.is_empty() {
            push_whisper_option(
                value.to_string(),
                expand_home_path(value),
                "env_override",
                active.as_ref(),
                &mut options,
                &mut seen,
            );
        }
    }

    // Optional cache listing and validation both happen outside this read.
    // A disconnected mount must not hide usable local models or make selecting
    // one wait on that mount. The catalog reports incomplete discovery and the
    // visible Settings observer refreshes until the remaining roots settle.
    static DISCOVERY: OnceLock<Arc<WhisperModelCatalogDiscovery>> = OnceLock::new();
    let discovery = DISCOVERY.get_or_init(|| Arc::new(WhisperModelCatalogDiscovery::default()));
    let (cached, discovery_pending) = discovery.snapshot(
        &hf_cache::cache_bases(),
        Duration::from_millis(100),
        |base| {
            let mut options = Vec::new();
            let mut seen = Vec::new();
            if let status @ (hf_cache::CachePathStatus::UnmountedExternalVolume { .. }
            | hf_cache::CachePathStatus::Io { .. }
            | hf_cache::CachePathStatus::SymlinkLoop { .. }
            | hf_cache::CachePathStatus::Missing { .. }) = hf_cache::classify_cache_root(base)
            {
                if !matches!(status, hf_cache::CachePathStatus::Missing { .. })
                    || hf_cache::is_configured_cache_base(base)
                {
                    options.push(WhisperModelOption {
                        id: format!("hf-cache-root:{}", base.display()),
                        label: "Hugging Face cache".into(),
                        path: base.display().to_string(),
                        source: "hf_cache".into(),
                        usable: false,
                        reason: Some(status.to_string()),
                        active: false,
                    });
                }
                return options;
            }
            for (repo, snapshot) in hf_cache::whisper_cache_snapshots(base) {
                push_whisper_option(repo, snapshot, "hf_cache", None, &mut options, &mut seen);
            }
            options
        },
    );
    for mut option in cached {
        let path = PathBuf::from(&option.path);
        if !seen.contains(&path) {
            option.active = active.as_ref() == Some(&path);
            seen.push(path);
            options.push(option);
        }
    }

    options.sort_by(|a, b| {
        b.active
            .cmp(&a.active)
            .then_with(|| b.usable.cmp(&a.usable))
            .then_with(|| a.label.cmp(&b.label))
    });
    WhisperCatalogInventory {
        options,
        discovery_pending,
    }
}

/// The transfer was stopped on request, so it is not a failure to report.
///
/// Carried inside the `anyhow` chain of [`download_default_whisper_model`] so a
/// caller can tell "the user pressed Cancel" from "the download broke".
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WhisperDownloadCancelled;

impl std::fmt::Display for WhisperDownloadCancelled {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Whisper model download cancelled")
    }
}

impl std::error::Error for WhisperDownloadCancelled {}

/// Whether `error` reports a transfer stopped on request rather than a failure.
pub fn is_whisper_download_cancelled(error: &anyhow::Error) -> bool {
    error.downcast_ref::<WhisperDownloadCancelled>().is_some()
}

/// Download the default Whisper model into `~/.x9bus/models/<DEFAULT_MODEL>/`.
///
/// Files are fetched from the Hugging Face resolve endpoint (same repo as
/// `make download-model`). Optional `on_progress(file, bytes_done, bytes_total)`
/// is called during each file transfer. Uses `HF_TOKEN` when set.
///
/// `is_cancelled` is polled before each file and between body chunks. When it
/// answers `true` the transfer stops, every `.partial` file in the model
/// directory is removed, and the error carries [`WhisperDownloadCancelled`].
pub fn download_default_whisper_model<F>(
    mut on_progress: F,
    is_cancelled: &dyn Fn() -> bool,
) -> Result<PathBuf>
where
    F: FnMut(&str, u64, Option<u64>),
{
    let manager = ModelManager::new()?;
    let dest = manager.get_model_path(DEFAULT_MODEL);
    if is_complete_whisper_model_dir(&dest) {
        return Ok(canonicalize_or_self(dest));
    }

    // Compose from warm official sources first, so Settings "Download" is a
    // no-op when the pieces are already on disk. Config and weights come from
    // mlx-community's fp16 conversion; tokenizer comes from OpenAI's matching
    // Transformers repository. The pinned mel filterbank is fetched below.
    if complete_default_model_from_warm_cache(&dest)? {
        return Ok(canonicalize_or_self(dest));
    }

    fs::create_dir_all(&dest).with_context(|| format!("create {}", dest.display()))?;

    let client = reqwest::blocking::Client::builder()
        .user_agent(format!(
            "codescribe-whisper-download/{}",
            env!("CARGO_PKG_VERSION")
        ))
        .timeout(std::time::Duration::from_secs(60 * 30))
        .build()
        .context("build HTTP client for Whisper download")?;

    if let Err(err) = fetch_default_whisper_files(&client, &dest, &mut on_progress, is_cancelled) {
        // A stopped transfer leaves no half-written bytes behind: the next
        // attempt starts clean and the directory never looks half-installed.
        if is_whisper_download_cancelled(&err) {
            remove_partial_files(&dest);
        }
        return Err(err);
    }

    validate_whisper_model_bundle(&dest).with_context(|| {
        format!(
            "Whisper download finished but bundle validation failed: {}",
            dest.display()
        )
    })?;

    Ok(canonicalize_or_self(dest))
}

/// Fetch the files of the default bundle into `dest`, cheapest first.
fn fetch_default_whisper_files<F>(
    client: &reqwest::blocking::Client,
    dest: &Path,
    on_progress: &mut F,
    is_cancelled: &dyn Fn() -> bool,
) -> Result<()>
where
    F: FnMut(&str, u64, Option<u64>),
{
    // Small files first so a failed auth fails fast before multi-GB weights.
    download_hf_file(
        client,
        DEFAULT_WHISPER_REPO,
        "config.json",
        &dest.join("config.json"),
        on_progress,
        true,
        is_cancelled,
    )?;
    download_hf_file(
        client,
        TOKENIZER_WHISPER_REPO,
        "tokenizer.json",
        &dest.join("tokenizer.json"),
        on_progress,
        true,
        is_cancelled,
    )?;
    download_url_file(
        client,
        MEL_FILTERS_URL,
        "mel_filters.npz",
        &dest.join("mel_filters.npz"),
        on_progress,
        is_cancelled,
    )?;
    let weights_dest = dest.join("weights.safetensors");
    let weights_alt = dest.join("model.safetensors");
    // An incomplete default bundle is repaired as one model generation. Even
    // structurally valid installed weights may belong to another architecture,
    // so pair them with the freshly selected default config instead of reusing
    // them independently.
    match download_hf_file(
        client,
        DEFAULT_WHISPER_REPO,
        "weights.safetensors",
        &weights_dest,
        on_progress,
        true,
        is_cancelled,
    ) {
        Ok(()) => remove_other_weight_file(dest, "weights.safetensors")?,
        // A stopped transfer is not a missing file: never fall back to the
        // alternate weight name after the user asked the download to end.
        Err(err) if is_whisper_download_cancelled(&err) => return Err(err),
        Err(err) => {
            tracing::warn!(
                error = %err,
                "weights.safetensors missing; trying model.safetensors"
            );
            download_hf_file(
                client,
                DEFAULT_WHISPER_REPO,
                "model.safetensors",
                &weights_alt,
                on_progress,
                true,
                is_cancelled,
            )?;
            remove_other_weight_file(dest, "model.safetensors")?;
        }
    }
    Ok(())
}

/// Copy selected model files from a local source into the user models directory.
///
/// Lets Settings → Download complete without network traffic when the pieces are
/// already on disk (warm official caches). Every copied file is validated in a
/// sibling `.partial` path before atomic promotion. Callers may preserve valid
/// destinations or deliberately replace a config/weights generation as a pair.
fn copy_model_files(src: &Path, dest: &Path, names: &[&str], replace_valid: bool) -> Result<()> {
    if !src.is_dir() {
        return Ok(());
    }
    fs::create_dir_all(dest).with_context(|| format!("create {}", dest.display()))?;
    for name in names {
        let from = src.join(name);
        let to = dest.join(name);
        if !from.is_file() || (!replace_valid && validate_model_file(name, &to).is_ok()) {
            continue;
        }
        if let Err(err) = validate_model_file(name, &from) {
            tracing::warn!(source = %from.display(), error = %err, "ignoring invalid cached model artifact");
            continue;
        }
        let partial = partial_path(&to);
        // nosemgrep: rust.actix.path-traversal.tainted-path.tainted-path -- Both ends are internal: `name` comes from compile-time model file constants, and callers pass HF cache snapshot dirs or ModelManager::get_model_path outputs. No caller-supplied path component reaches here.
        fs::copy(&from, &partial)
            .with_context(|| format!("copy {} → {}", from.display(), partial.display()))?;
        if let Err(err) = validate_model_file(name, &partial) {
            let _ = fs::remove_file(&partial);
            return Err(err).with_context(|| format!("validate copied {}", name));
        }
        replace_file(&partial, &to)?;
    }
    Ok(())
}

/// Replace config and weights only when both come from one valid default snapshot.
fn copy_default_model_pair(src: &Path, dest: &Path) -> Result<bool> {
    if crate::whisper_weights::validate_whisper_model_pair(src).is_err() {
        return Ok(false);
    }
    let architecture = crate::whisper_weights::parse_whisper_config(
        // nosemgrep: rust.actix.path-traversal.tainted-path.tainted-path -- `src` is a resolved child of an internal HF cache root selected by repository id; no request path component reaches this repair path.
        &fs::read_to_string(src.join("config.json"))?,
        &src.join("config.json").display().to_string(),
    )?;
    let weights = resolve_compatible_whisper_weights_path(src, architecture)?;
    let Some(weight_name) = weights.file_name().and_then(|name| name.to_str()) else {
        return Ok(false);
    };

    copy_model_files(src, dest, &["config.json"], true)?;
    copy_model_files(src, dest, &[weight_name], true)?;
    remove_other_weight_file(dest, weight_name)?;
    Ok(true)
}

fn remove_other_weight_file(dest: &Path, selected: &str) -> Result<()> {
    for name in REQUIRED_MODEL_WEIGHTS {
        if name == selected {
            continue;
        }
        let stale = dest.join(name);
        if stale.exists() {
            fs::remove_file(&stale)
                .with_context(|| format!("remove stale Whisper weights {}", stale.display()))?;
        }
    }
    Ok(())
}

/// Fetch one file from the Hugging Face resolve endpoint into `dest`.
///
/// Downloads to a sibling `.partial` file and renames on success, so an aborted
/// transfer can never leave a truncated file that passes bundle validation.
/// A valid `dest` is preserved unless the caller is repairing a paired default
/// model generation. `HF_TOKEN` is sent as bearer auth when set, for gated repos.
fn download_hf_file<F>(
    client: &reqwest::blocking::Client,
    repo: &str,
    filename: &str,
    dest: &Path,
    on_progress: &mut F,
    replace_valid: bool,
    is_cancelled: &dyn Fn() -> bool,
) -> Result<()>
where
    F: FnMut(&str, u64, Option<u64>),
{
    let url = format!("https://huggingface.co/{repo}/resolve/main/{filename}");
    download_url_file_authenticated(
        client,
        &url,
        filename,
        dest,
        on_progress,
        FetchPolicy {
            use_hf_token: true,
            replace_valid,
        },
        is_cancelled,
    )
}

fn download_url_file<F>(
    client: &reqwest::blocking::Client,
    url: &str,
    filename: &str,
    dest: &Path,
    on_progress: &mut F,
    is_cancelled: &dyn Fn() -> bool,
) -> Result<()>
where
    F: FnMut(&str, u64, Option<u64>),
{
    download_url_file_authenticated(
        client,
        url,
        filename,
        dest,
        on_progress,
        FetchPolicy {
            use_hf_token: false,
            replace_valid: false,
        },
        is_cancelled,
    )
}

/// The two decisions one file transfer makes before it opens a socket.
///
/// Bundled rather than passed as a pair of positional booleans, which the
/// cancellation predicate would have grown into a `too_many_arguments` silencer.
#[derive(Debug, Clone, Copy)]
struct FetchPolicy {
    /// Send `HF_TOKEN` as bearer auth, for gated Hugging Face repos.
    use_hf_token: bool,
    /// Re-fetch even when `dest` already holds a valid file.
    replace_valid: bool,
}

fn download_url_file_authenticated<F>(
    client: &reqwest::blocking::Client,
    url: &str,
    filename: &str,
    dest: &Path,
    on_progress: &mut F,
    policy: FetchPolicy,
    is_cancelled: &dyn Fn() -> bool,
) -> Result<()>
where
    F: FnMut(&str, u64, Option<u64>),
{
    let FetchPolicy {
        use_hf_token,
        replace_valid,
    } = policy;
    if is_cancelled() {
        return Err(anyhow::Error::new(WhisperDownloadCancelled));
    }
    if !replace_valid && validate_model_file(filename, dest).is_ok() {
        on_progress(
            filename,
            dest.metadata().map(|metadata| metadata.len()).unwrap_or(0),
            None,
        );
        return Ok(());
    }
    let mut request = client.get(url);
    if use_hf_token && let Ok(token) = std::env::var("HF_TOKEN") {
        let token = token.trim();
        if !token.is_empty() {
            request = request.bearer_auth(token);
        }
    }

    let mut response = request
        .send()
        .with_context(|| format!("GET {url}"))?
        .error_for_status()
        .with_context(|| format!("HTTP error for {url}"))?;

    let total = response.content_length();
    let partial = partial_path(dest);

    if let Some(parent) = partial.parent() {
        fs::create_dir_all(parent)?;
    }
    // nosemgrep: rust.actix.path-traversal.tainted-path.tainted-path -- `partial` is `dest` with a ".partial" suffix on its own file name; `dest` is built from ModelManager::get_model_path(DEFAULT_MODEL) plus REQUIRED_MODEL_* constants, never from request data. The URL is remote, the path is not.
    let mut file = fs::File::create(&partial)
        .with_context(|| format!("create partial {}", partial.display()))?;

    use std::io::{Read, Write};
    let mut buf = [0u8; 1024 * 256];
    let mut done: u64 = 0;
    loop {
        if is_cancelled() {
            drop(file);
            if let Err(err) = fs::remove_file(&partial) {
                tracing::warn!(
                    error = %err,
                    "remove cancelled partial {}",
                    partial.display()
                );
            }
            return Err(anyhow::Error::new(WhisperDownloadCancelled));
        }
        let n = response
            .read(&mut buf)
            .with_context(|| format!("read body {url}"))?;
        if n == 0 {
            break;
        }
        file.write_all(&buf[..n])
            .with_context(|| format!("write {}", partial.display()))?;
        done += n as u64;
        on_progress(filename, done, total);
    }
    file.flush()?;
    drop(file);

    if let Err(err) = validate_model_file(filename, &partial) {
        let _ = fs::remove_file(&partial);
        return Err(err).with_context(|| format!("validate downloaded {filename}"));
    }
    replace_file(&partial, dest)?;
    on_progress(filename, done, total.or(Some(done)));
    Ok(())
}

/// Remove every `*.partial` file directly inside `dir`.
///
/// Only regular files are touched: a directory that happens to carry the
/// suffix is somebody else's artifact and is left where it is. Failures are
/// logged, never fatal — a leftover partial costs disk, not correctness.
fn remove_partial_files(dir: &Path) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.extension().is_some_and(|suffix| suffix == "partial")
            && entry.file_type().is_ok_and(|kind| kind.is_file())
            && let Err(err) = fs::remove_file(&path)
        {
            tracing::warn!(error = %err, "remove stale partial {}", path.display());
        }
    }
}

fn partial_path(dest: &Path) -> PathBuf {
    dest.with_file_name(format!(
        "{}.partial",
        dest.file_name()
            .and_then(|name| name.to_str())
            .unwrap_or("download")
    ))
}

fn replace_file(partial: &Path, dest: &Path) -> Result<()> {
    if dest.exists() {
        fs::remove_file(dest)
            .with_context(|| format!("remove invalid model artifact {}", dest.display()))?;
    }
    fs::rename(partial, dest)
        .with_context(|| format!("rename {} → {}", partial.display(), dest.display()))
}

fn validate_model_file(filename: &str, path: &Path) -> Result<()> {
    match filename {
        "config.json" => crate::whisper_weights::validate_whisper_config(path),
        "tokenizer.json" => crate::whisper_weights::validate_whisper_tokenizer(path),
        "mel_filters.npz" => crate::whisper_weights::verify_mel_filters(path),
        "weights.safetensors" | "model.safetensors" => validate_safetensors_file(path),
        _ => Err(anyhow!("unsupported Whisper model artifact: {filename}")),
    }
}

/// ModelManager resolution, completeness gates, and env-override isolation tests.
#[cfg(test)]
mod tests {
    use super::*;
    use serial_test::serial;
    use std::fs;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use tempfile::TempDir;

    #[test]
    fn bundle_and_catalog_reason_retain_detached_optional_link() {
        let temp = TempDir::new().unwrap();
        let model = temp.path().join("model");
        create_complete_whisper_model(&model);
        std::os::unix::fs::symlink(
            "/Volumes/NonExistentExternalDrive/tokenizer_config.json",
            model.join("tokenizer_config.json"),
        )
        .unwrap();
        let error = validate_whisper_model_bundle(&model).unwrap_err();
        assert!(
            matches!(
                error.downcast_ref::<hf_cache::CachePathStatus>(),
                Some(hf_cache::CachePathStatus::UnmountedExternalVolume { .. })
            ),
            "{error:#}"
        );
        let mut options = Vec::new();
        push_whisper_option(
            "selected".into(),
            model,
            "models_dir",
            None,
            &mut options,
            &mut Vec::new(),
        );
        assert_eq!(options.len(), 1);
        assert!(!options[0].usable);
        assert!(
            options[0]
                .reason
                .as_ref()
                .unwrap()
                .contains("NonExistentExternalDrive")
        );
    }

    #[test]
    #[serial]
    fn runtime_and_catalog_keep_full_snapshot_refusal_then_accept_valid_older() {
        let temp = TempDir::new().unwrap();
        let base = temp.path().join("hub");
        let snapshots = base
            .join("models--fixture--whisper-diagnostic")
            .join("snapshots");
        let broken = snapshots.join("newest");
        create_complete_whisper_model(&broken);
        std::os::unix::fs::symlink(
            "/Volumes/NonExistentExternalDrive/optional.json",
            broken.join("tokenizer_config.json"),
        )
        .unwrap();
        let _hf = EnvGuard::set("CODESCRIBE_HF_CACHE", &base);
        let _hf_other = EnvGuard::set("HF_HUB_CACHE", &base);
        let _hf_old = EnvGuard::set("HUGGINGFACE_HUB_CACHE", &base);
        let _hf_home = EnvGuard::set("HF_HOME", temp.path());
        fs::create_dir_all(temp.path().join("models")).unwrap();
        let _models = EnvGuard::set("CODESCRIBE_MODELS_DIR", temp.path().join("models"));
        let _path = EnvGuard::remove("CODESCRIBE_MODEL_PATH");
        let _local = EnvGuard::remove("LOCAL_MODEL");
        let error =
            resolve_runtime_whisper_model_path(Some("fixture/whisper-diagnostic")).unwrap_err();
        assert!(
            matches!(
                error.downcast_ref::<hf_cache::CachePathStatus>(),
                Some(hf_cache::CachePathStatus::UnmountedExternalVolume { .. })
            ),
            "{error:#}"
        );
        let started = Instant::now();
        loop {
            let catalog = whisper_model_options(Some("fixture/whisper-diagnostic"));
            if !catalog.discovery_pending {
                assert!(
                    catalog.options.iter().any(|row| !row.usable
                        && row
                            .reason
                            .as_ref()
                            .is_some_and(|reason| reason.contains("NonExistentExternalDrive"))),
                    "{:?}",
                    catalog.options
                );
                break;
            }
            assert!(
                started.elapsed() < Duration::from_secs(2),
                "fixture discovery never settled"
            );
            std::thread::sleep(Duration::from_millis(10));
        }
        let older = snapshots.join("older");
        create_complete_whisper_model(&older);
        std::fs::File::open(&older)
            .unwrap()
            .set_times(
                std::fs::FileTimes::new()
                    .set_modified(std::time::SystemTime::UNIX_EPOCH + Duration::from_secs(10)),
            )
            .unwrap();
        assert_eq!(
            resolve_runtime_whisper_model_path(Some("fixture/whisper-diagnostic"))
                .unwrap()
                .canonicalize()
                .unwrap(),
            older.canonicalize().unwrap()
        );
    }

    #[test]
    fn explicit_missing_model_reference_keeps_its_path_and_refusal_row() {
        let temp = TempDir::new().unwrap();
        let missing = temp.path().join("missing-model");
        let manager = ModelManager {
            models_dir: temp.path().join("models"),
        };
        assert_eq!(
            manager.resolve_model_reference(missing.to_str().unwrap()),
            missing
        );
        let mut options = Vec::new();
        push_whisper_option(
            "selected".into(),
            missing.clone(),
            "models_dir",
            None,
            &mut options,
            &mut Vec::new(),
        );
        assert!(!options[0].usable);
        assert_eq!(options[0].path, missing.display().to_string());
        assert!(
            options[0]
                .reason
                .as_ref()
                .unwrap()
                .contains("Missing cache/model path")
        );
    }

    #[test]
    fn inventory_reports_active_usable_refused_broken_and_duplicate_tokenizers() {
        let temp = TempDir::new().unwrap();
        let root = temp.path().join("models");
        let active = root.join("active");
        let usable = root.join("usable");
        let refused = root.join("renamed-quantized");
        let broken = root.join("quantized-broken");
        let moshiko = root.join("moshiko-q8");
        let mimi = root.join("csm-1b");
        create_complete_whisper_model(&active);
        create_complete_whisper_model(&usable);
        create_q8_whisper_model(&refused);
        fs::create_dir_all(&broken).unwrap();
        fs::create_dir_all(&moshiko).unwrap();
        fs::create_dir_all(&mimi).unwrap();
        fs::write(moshiko.join("model.q8.gguf"), b"fixture").unwrap();
        fs::write(mimi.join("mimi.safetensors"), b"fixture").unwrap();
        let rows = inspect_model_directories(temp.path(), Some(&active)).unwrap();
        let status = |name: &str| {
            rows.iter()
                .find(|row| row.name == name)
                .unwrap()
                .status
                .as_str()
        };
        assert_eq!(status("active"), "active");
        assert_eq!(status("usable"), "usable");
        assert_eq!(status("renamed-quantized"), "refused");
        assert_eq!(status("quantized-broken"), "broken");
        assert_eq!(status("moshiko-q8"), "usable");
        assert_eq!(status("csm-1b"), "usable");
        assert!(
            rows.iter()
                .find(|row| row.name == "active")
                .unwrap()
                .duplicate_tokenizer_with
                .is_some()
        );
    }

    #[test]
    fn active_model_cannot_be_removed() {
        let temp = TempDir::new().unwrap();
        let active = temp.path().join("models/active");
        create_complete_whisper_model(&active);
        let error = remove_model_directory(temp.path(), "active", Some(&active)).unwrap_err();
        assert!(error.to_string().contains("active model"));
        assert!(active.is_dir());
    }

    #[test]
    fn removing_one_model_preserves_every_sibling() {
        let temp = TempDir::new().unwrap();
        let active = temp.path().join("models/active");
        let spare = temp.path().join("models/spare");
        create_complete_whisper_model(&active);
        create_complete_whisper_model(&spare);
        remove_model_directory(temp.path(), "spare", Some(&active)).unwrap();
        assert!(active.is_dir());
        assert!(!spare.exists());
        assert!(remove_model_directory(temp.path(), "../active", Some(&active)).is_err());
    }

    use crate::test_isolation::EnvGuard;

    /// Create a directory that passes `is_complete_whisper_model_dir`.
    fn create_complete_whisper_model(path: &Path) {
        fs::create_dir_all(path).unwrap();
        fs::write(
            path.join("config.json"),
            include_str!("../../tests/fixtures/whisper_test_config.json"),
        )
        .unwrap();
        let mut tokenizer = tokenizers::Tokenizer::new(tokenizers::models::bpe::BPE::default());
        tokenizer
            .add_special_tokens([
                tokenizers::AddedToken::from("<|startoftranscript|>", true),
                tokenizers::AddedToken::from("<|endoftext|>", true),
                tokenizers::AddedToken::from("<|transcribe|>", true),
                tokenizers::AddedToken::from("<|pl|>", true),
            ])
            .expect("add fixture special tokens");
        tokenizer.save(path.join("tokenizer.json"), false).unwrap();
        fs::write(
            path.join("mel_filters.npz"),
            decode_hex(include_str!(
                "../../tests/fixtures/whisper_mel_filters.npz.hex"
            )),
        )
        .unwrap();
        let architecture = crate::whisper_weights::parse_whisper_config(
            include_str!("../../tests/fixtures/whisper_test_config.json"),
            "test fixture",
        )
        .unwrap();
        crate::whisper_weights::write_test_whisper_weights(
            &path.join("model.safetensors"),
            architecture,
        )
        .unwrap();
    }

    fn decode_hex(raw: &str) -> Vec<u8> {
        let digits: String = raw.chars().filter(|ch| !ch.is_whitespace()).collect();
        assert!(digits.len().is_multiple_of(2));
        digits
            .as_bytes()
            .as_chunks::<2>()
            .0
            .iter()
            .map(|pair| u8::from_str_radix(std::str::from_utf8(pair).unwrap(), 16).unwrap())
            .collect()
    }

    fn create_q8_whisper_model(path: &Path) {
        create_complete_whisper_model(path);
        fs::write(
            path.join("config.json"),
            r#"{"quantization":{"group_size":32,"bits":8}}"#,
        )
        .unwrap();
    }

    /// A bundle containing only the semantic embedder must not claim ownership
    /// of Whisper resolution and hide the user's complete fp16 install.
    #[test]
    fn embedder_only_models_root_does_not_qualify_as_whisper_root() {
        let temp_dir = TempDir::new().unwrap();
        let models_dir = temp_dir.path().join("models");
        let embedder = models_dir.join("embedder");
        fs::create_dir_all(&embedder).unwrap();
        fs::write(embedder.join("config.json"), "{}").unwrap();
        fs::write(embedder.join("tokenizer.json"), "{}").unwrap();
        fs::write(embedder.join("model.safetensors"), "not-a-safetensors-file").unwrap();

        assert!(!models_root_contains_complete_whisper_model(&models_dir));

        create_complete_whisper_model(&models_dir.join(DEFAULT_MODEL));
        assert!(models_root_contains_complete_whisper_model(&models_dir));
    }

    /// Smoke: `list_models` succeeds against the live models dir.
    #[test]
    #[serial]
    fn test_model_manager_list_models() {
        let manager = ModelManager::new().unwrap();
        let models = manager.list_models();
        assert!(models.is_ok());
        println!("Models dir: {}", manager.models_dir().display());
        println!("Found models: {:?}", models.unwrap());
    }

    /// Non-existent model ids report missing.
    #[test]
    #[serial]
    fn test_model_manager_check_exists() {
        let manager = ModelManager::new().unwrap();
        // Non-existent model should return false
        assert!(!manager.check_model_exists("nonexistent-model-xyz"));
    }

    /// Complete custom models under `CODESCRIBE_MODELS_DIR` are listed and found.
    #[test]
    #[serial]
    fn test_model_manager_custom_models() {
        let temp_dir = TempDir::new().unwrap();
        let models_dir = temp_dir.path().join("../../models");
        fs::create_dir_all(&models_dir).unwrap();

        let model_names = ["whisper-base-fp16", "whisper-medium-fp16", DEFAULT_MODEL];

        for name in &model_names {
            let model_path = models_dir.join(name);
            create_complete_whisper_model(&model_path);
        }

        let _models_dir = EnvGuard::set("CODESCRIBE_MODELS_DIR", &models_dir);

        let manager = ModelManager::new().unwrap();
        let models = manager.list_models().unwrap();

        for name in &model_names {
            assert!(models.contains(&name.to_string()));
            assert!(manager.check_model_exists(name));
        }
    }

    /// An isolated data dir isolates data, not the installed model: the
    /// fallback tier stays under HOME and nothing is created in the data dir.
    #[test]
    #[serial]
    fn isolated_data_dir_still_resolves_models_under_home() {
        let temp_dir = TempDir::new().unwrap();
        let home = temp_dir.path().join("home");
        let data_dir = temp_dir.path().join("isolated-data");
        fs::create_dir_all(&data_dir).unwrap();
        let installed = home.join(".x9bus/models");
        create_complete_whisper_model(&installed.join(DEFAULT_MODEL));

        let _home = EnvGuard::set("HOME", &home);
        let _data_dir = EnvGuard::set("CODESCRIBE_DATA_DIR", &data_dir);
        let _models_dir = EnvGuard::remove("CODESCRIBE_MODELS_DIR");

        let manager = ModelManager::new().unwrap();
        assert_eq!(manager.models_dir(), installed.as_path());
        assert!(manager.check_model_exists(DEFAULT_MODEL));
        assert!(!data_dir.join("models").exists());
    }

    /// A leading `~/` in the supported models-root override resolves via HOME.
    #[test]
    #[serial]
    fn model_manager_expands_tilde_models_root() {
        let temp_dir = TempDir::new().unwrap();
        let home = temp_dir.path().join("home");
        let models_dir = home.join("custom-models");
        create_complete_whisper_model(&models_dir.join(DEFAULT_MODEL));

        let _home = EnvGuard::set("HOME", &home);
        let _models_dir = EnvGuard::set("CODESCRIBE_MODELS_DIR", "~/custom-models");

        let manager = ModelManager::new().unwrap();
        assert_eq!(manager.models_dir(), models_dir.as_path());
        assert!(manager.check_model_exists(DEFAULT_MODEL));
    }

    /// Incomplete Whisper dirs are neither listed nor treated as existing.
    #[test]
    #[serial]
    fn test_model_manager_rejects_incomplete_whisper_models() {
        let temp_dir = TempDir::new().unwrap();
        let models_dir = temp_dir.path().join("models");
        let complete = models_dir.join("complete-whisper");
        let incomplete = models_dir.join("incomplete-whisper");

        create_complete_whisper_model(&complete);
        fs::create_dir_all(&incomplete).unwrap();
        fs::write(incomplete.join("tokenizer.json"), "{}").unwrap();

        let _models_dir = EnvGuard::set("CODESCRIBE_MODELS_DIR", &models_dir);
        let manager = ModelManager::new().unwrap();

        assert!(manager.check_model_exists("complete-whisper"));
        assert!(!manager.check_model_exists("incomplete-whisper"));
        assert_eq!(manager.list_models().unwrap(), vec!["complete-whisper"]);
    }

    /// Q8 is refused even when every expected file exists.
    #[test]
    #[serial]
    fn model_manager_rejects_complete_q8_model() {
        let temp_dir = TempDir::new().unwrap();
        let models_dir = temp_dir.path().join("models");
        let q8 = models_dir.join("renamed-as-fp16");
        create_q8_whisper_model(&q8);

        let _models_dir = EnvGuard::set("CODESCRIBE_MODELS_DIR", &models_dir);
        let manager = ModelManager::new().unwrap();
        assert!(!manager.check_model_exists("renamed-as-fp16"));
        assert!(manager.list_models().unwrap().is_empty());
    }

    /// Presence alone is insufficient when the loader architecture is absent.
    #[test]
    fn model_manager_rejects_config_without_required_dimensions() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        fs::write(model.join("config.json"), "{}").unwrap();

        let err = validate_whisper_model_bundle(&model).unwrap_err();
        assert!(format!("{err:#}").contains("n_mels"));
        assert!(!is_complete_whisper_model_dir(&model));
    }

    /// A syntactically valid tokenizer must cover every configured vocabulary id.
    #[test]
    fn model_manager_rejects_tokenizer_smaller_than_configured_vocabulary() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        fs::write(
            model.join("config.json"),
            include_str!("../../tests/fixtures/whisper_config.json"),
        )
        .unwrap();

        let err = validate_whisper_model_bundle(&model).unwrap_err();
        assert!(format!("{err:#}").contains("does not cover configured vocabulary"));
        assert!(!is_complete_whisper_model_dir(&model));
    }

    /// A structurally valid safetensors file is not a Whisper model without its required tensors.
    #[test]
    fn model_manager_rejects_weights_missing_required_whisper_tensors() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        let header = br#"{"model.weight":{"dtype":"F16","shape":[1],"data_offsets":[0,2]}}"#;
        let mut safetensors = (header.len() as u64).to_le_bytes().to_vec();
        safetensors.extend_from_slice(header);
        safetensors.extend_from_slice(&[0, 0]);
        fs::write(model.join("model.safetensors"), safetensors).unwrap();

        let err = validate_whisper_model_bundle(&model).unwrap_err();
        assert!(format!("{err:#}").contains("missing tensor"));
        assert!(!is_complete_whisper_model_dir(&model));
    }

    /// Header-level detection catches packed q8 even if config metadata lies.
    #[test]
    fn model_manager_rejects_q8_tensor_header_without_quantization_config() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        let header = br#"{"encoder.weight":{"dtype":"U32","shape":[1],"data_offsets":[0,4]},"encoder.scales":{"dtype":"F16","shape":[1],"data_offsets":[4,6]}}"#;
        let mut safetensors = (header.len() as u64).to_le_bytes().to_vec();
        safetensors.extend_from_slice(header);
        safetensors.extend_from_slice(&[0; 6]);
        fs::write(model.join("model.safetensors"), safetensors).unwrap();

        assert!(!is_complete_whisper_model_dir(&model));
    }

    /// A non-Q8 integer tensor is still outside the fp16/fp32 runtime contract.
    #[test]
    fn model_manager_rejects_non_allowlisted_integer_tensor() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        let header = br#"{"encoder.weight":{"dtype":"I32","shape":[1],"data_offsets":[0,4]}}"#;
        let mut safetensors = (header.len() as u64).to_le_bytes().to_vec();
        safetensors.extend_from_slice(header);
        safetensors.extend_from_slice(&[0; 4]);
        fs::write(model.join("model.safetensors"), safetensors).unwrap();

        assert!(!is_complete_whisper_model_dir(&model));
    }

    /// A stale invalid primary filename must not shadow a valid alternative.
    #[test]
    fn model_manager_uses_valid_alternative_weights() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        fs::write(model.join("weights.safetensors"), b"stale invalid weights").unwrap();

        let resolved = resolve_valid_whisper_weights_path(&model).unwrap();
        assert_eq!(
            resolved.file_name().and_then(|name| name.to_str()),
            Some("model.safetensors")
        );
        assert!(is_complete_whisper_model_dir(&model));
    }

    /// Filename priority remains deterministic when both alternatives validate.
    #[test]
    fn model_manager_prefers_valid_primary_weights() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        fs::copy(
            model.join("model.safetensors"),
            model.join("weights.safetensors"),
        )
        .unwrap();

        let resolved = resolve_valid_whisper_weights_path(&model).unwrap();
        assert_eq!(
            resolved.file_name().and_then(|name| name.to_str()),
            Some("weights.safetensors")
        );
    }

    /// Existing alternatives do not count when neither payload is valid.
    #[test]
    fn model_manager_rejects_all_invalid_weight_alternatives() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        fs::write(model.join("weights.safetensors"), b"bad primary").unwrap();
        fs::write(model.join("model.safetensors"), b"bad alternative").unwrap();

        let err = resolve_valid_whisper_weights_path(&model).unwrap_err();
        let message = format!("{err:#}");
        assert!(message.contains("weights.safetensors"));
        assert!(message.contains("model.safetensors"));
        assert!(!is_complete_whisper_model_dir(&model));
    }

    /// Metadata alone is not a model and must not satisfy discovery.
    #[test]
    fn model_manager_rejects_safetensors_without_tensor_entries() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        let header = br#"{"__metadata__":{"format":"mlx"}}"#;
        let mut safetensors = (header.len() as u64).to_le_bytes().to_vec();
        safetensors.extend_from_slice(header);
        fs::write(model.join("model.safetensors"), safetensors).unwrap();

        assert!(!is_complete_whisper_model_dir(&model));
    }

    /// Discovery must enforce the metadata schema used by the runtime loader.
    #[test]
    fn model_manager_rejects_malformed_safetensors_metadata() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        let header = br#"{"__metadata__":{"format":1},"model.weight":{"dtype":"F16","shape":[1],"data_offsets":[0,2]}}"#;
        let mut safetensors = (header.len() as u64).to_le_bytes().to_vec();
        safetensors.extend_from_slice(header);
        safetensors.extend_from_slice(&[0, 0]);
        fs::write(model.join("model.safetensors"), safetensors).unwrap();

        assert!(!is_complete_whisper_model_dir(&model));
    }

    /// Structurally empty tensors cannot represent a loadable Whisper model.
    #[test]
    fn model_manager_rejects_zero_element_tensor() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        let header = br#"{"model.weight":{"dtype":"F16","shape":[0],"data_offsets":[0,0]}}"#;
        let mut safetensors = (header.len() as u64).to_le_bytes().to_vec();
        safetensors.extend_from_slice(header);
        fs::write(model.join("model.safetensors"), safetensors).unwrap();

        assert!(!is_complete_whisper_model_dir(&model));
    }

    /// String-valued safetensors metadata is compatible with the runtime loader.
    #[test]
    fn model_manager_accepts_string_safetensors_metadata() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        let header = br#"{"__metadata__":{"format":"mlx"},"model.weight":{"dtype":"F16","shape":[1],"data_offsets":[0,2]}}"#;
        let mut safetensors = (header.len() as u64).to_le_bytes().to_vec();
        safetensors.extend_from_slice(header);
        safetensors.extend_from_slice(&[0, 0]);
        fs::write(model.join("model.safetensors"), safetensors).unwrap();

        assert!(validate_safetensors_file(&model.join("model.safetensors")).is_ok());
    }

    /// Header offsets must describe the actual payload, not a truncated file.
    #[test]
    fn model_manager_rejects_truncated_safetensors_payload() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        let weights = model.join("model.safetensors");
        let len = fs::metadata(&weights).unwrap().len();
        fs::OpenOptions::new()
            .write(true)
            .open(&weights)
            .unwrap()
            .set_len(len - 1)
            .unwrap();

        assert!(!is_complete_whisper_model_dir(&model));
    }

    /// Settings re-reads the model status on every page change. An unchanged
    /// bundle answers from memory without opening a file; touching any file
    /// makes the next call read and validate everything again.
    #[test]
    fn unchanged_bundle_validates_without_reading_and_any_change_revalidates() {
        use std::os::unix::fs::PermissionsExt;
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        assert!(is_complete_whisper_model_dir(&model));

        let tokenizer = model.join("tokenizer.json");
        let modified = fs::metadata(&tokenizer).unwrap().modified().unwrap();
        fs::set_permissions(&tokenizer, fs::Permissions::from_mode(0o000)).unwrap();
        assert!(
            fs::read(&tokenizer).is_err(),
            "fixture: the tokenizer must be unreadable for this witness"
        );
        assert!(
            is_complete_whisper_model_dir(&model),
            "an unchanged bundle must not be read again"
        );

        fs::File::options()
            .write(true)
            .open(model.join("config.json"))
            .unwrap()
            .set_modified(modified + std::time::Duration::from_secs(1))
            .unwrap();
        assert!(
            validate_whisper_model_bundle(&model).is_err(),
            "a touched file revalidates, and the unreadable tokenizer fails"
        );
        fs::set_permissions(&tokenizer, fs::Permissions::from_mode(0o644)).unwrap();
        assert!(is_complete_whisper_model_dir(&model));
        fs::write(model.join("mel_filters.npz"), b"corrupt").unwrap();
        assert!(!is_complete_whisper_model_dir(&model));
    }

    /// A checksum mismatch cannot leave a directory advertised as complete.
    #[test]
    fn model_manager_rejects_corrupt_mel_filters() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        fs::write(model.join("mel_filters.npz"), b"corrupt").unwrap();

        assert!(!is_complete_whisper_model_dir(&model));
    }

    /// Parseable non-Whisper tokenizers must not be advertised as ready.
    #[test]
    fn model_manager_rejects_tokenizer_without_control_tokens() {
        let temp_dir = TempDir::new().unwrap();
        let model = temp_dir.path().join("model");
        create_complete_whisper_model(&model);
        tokenizers::Tokenizer::new(tokenizers::models::bpe::BPE::default())
            .save(model.join("tokenizer.json"), false)
            .unwrap();

        assert!(!is_complete_whisper_model_dir(&model));
        assert!(
            validate_whisper_model_bundle(&model)
                .unwrap_err()
                .to_string()
                .contains("missing required token")
        );
    }

    /// A valid existing mel asset is reused without contacting the network.
    #[test]
    fn valid_existing_mel_skips_download() {
        let temp_dir = TempDir::new().unwrap();
        let mel = temp_dir.path().join("mel_filters.npz");
        fs::write(
            &mel,
            decode_hex(include_str!(
                "../../tests/fixtures/whisper_mel_filters.npz.hex"
            )),
        )
        .unwrap();
        let client = reqwest::blocking::Client::new();
        let mut progress = |_name: &str, _done: u64, _total: Option<u64>| {};

        download_url_file(
            &client,
            "http://127.0.0.1:0/must-not-be-called",
            "mel_filters.npz",
            &mel,
            &mut progress,
            &|| false,
        )
        .unwrap();
    }

    /// Invalid warm destinations are replaced from validated cache artifacts.
    #[test]
    fn cached_composition_repairs_invalid_destination_files() {
        let temp_dir = TempDir::new().unwrap();
        let source = temp_dir.path().join("source");
        let destination = temp_dir.path().join("destination");
        create_complete_whisper_model(&source);
        create_complete_whisper_model(&destination);
        fs::write(destination.join("config.json"), b"not json").unwrap();
        fs::write(destination.join("tokenizer.json"), b"not json").unwrap();
        fs::write(destination.join("mel_filters.npz"), b"bad mel").unwrap();
        fs::write(destination.join("model.safetensors"), b"bad weights").unwrap();

        copy_model_files(&source, &destination, &REQUIRED_MODEL_FILES, false).unwrap();
        copy_model_files(&source, &destination, &REQUIRED_MODEL_WEIGHTS, false).unwrap();

        validate_whisper_model_bundle(&destination).unwrap();
        assert!(!destination.join("config.json.partial").exists());
        assert!(!destination.join("model.safetensors.partial").exists());
    }

    /// Default repair replaces individually valid weights from another bundle.
    #[test]
    fn cached_default_pair_replaces_stale_valid_weights() {
        let temp_dir = TempDir::new().unwrap();
        let source = temp_dir.path().join("source");
        let destination = temp_dir.path().join("destination");
        create_complete_whisper_model(&source);
        create_complete_whisper_model(&destination);
        fs::rename(
            destination.join("model.safetensors"),
            destination.join("weights.safetensors"),
        )
        .unwrap();

        assert!(copy_default_model_pair(&source, &destination).unwrap());
        assert_eq!(
            fs::read(destination.join("model.safetensors")).unwrap(),
            fs::read(source.join("model.safetensors")).unwrap()
        );
        assert!(!destination.join("weights.safetensors").exists());
        validate_whisper_model_bundle(&destination).unwrap();
    }

    /// Offline repair skips invalid newest cache entries for both model pieces.
    #[test]
    #[serial]
    fn cached_repair_falls_back_to_older_valid_snapshots() {
        use std::fs::FileTimes;
        use std::time::{Duration, SystemTime};

        let temp_dir = TempDir::new().unwrap();
        let cache = temp_dir.path().join("cache");
        let home = temp_dir.path().join("home");
        fs::create_dir_all(&home).unwrap();

        let _home = EnvGuard::set("HOME", &home);
        let _cache = EnvGuard::set("CODESCRIBE_HF_CACHE", &cache);
        let _hf_home = EnvGuard::remove("HF_HOME");
        let _hf_hub = EnvGuard::remove("HF_HUB_CACHE");
        let _huggingface_hub = EnvGuard::remove("HUGGINGFACE_HUB_CACHE");

        let snapshot = |repo: &str, revision: &str| {
            cache
                .join(format!("models--{}", repo.replace('/', "--")))
                .join("snapshots")
                .join(revision)
        };
        let set_modified = |path: &Path, seconds: u64| {
            fs::File::open(path)
                .unwrap()
                .set_times(
                    FileTimes::new()
                        .set_modified(SystemTime::UNIX_EPOCH + Duration::from_secs(seconds)),
                )
                .unwrap();
        };

        let older_model = snapshot(DEFAULT_WHISPER_REPO, "older");
        let newer_model = snapshot(DEFAULT_WHISPER_REPO, "newer");
        create_complete_whisper_model(&older_model);
        create_complete_whisper_model(&newer_model);
        fs::write(newer_model.join("model.safetensors"), b"corrupt").unwrap();
        set_modified(&older_model, 10);
        set_modified(&newer_model, 20);
        assert_eq!(find_cached_default_model_pair(), Some(older_model.clone()));

        let older_tokenizer = snapshot(TOKENIZER_WHISPER_REPO, "older");
        let newer_tokenizer = snapshot(TOKENIZER_WHISPER_REPO, "newer");
        create_complete_whisper_model(&older_tokenizer);
        create_complete_whisper_model(&newer_tokenizer);
        let mut incomplete_tokenizer =
            tokenizers::Tokenizer::new(tokenizers::models::bpe::BPE::default());
        incomplete_tokenizer
            .add_special_tokens([
                tokenizers::AddedToken::from("<|startoftranscript|>", true),
                tokenizers::AddedToken::from("<|endoftext|>", true),
            ])
            .expect("add fixture special tokens");
        incomplete_tokenizer
            .save(newer_tokenizer.join("tokenizer.json"), false)
            .unwrap();
        set_modified(&older_tokenizer, 10);
        set_modified(&newer_tokenizer, 20);
        let architecture =
            crate::whisper_weights::load_whisper_architecture(&older_model.join("config.json"))
                .unwrap();
        assert_eq!(
            find_cached_whisper_tokenizer(architecture),
            Some(older_tokenizer)
        );
    }

    /// Cached tokenizer repair preserves an already-valid installed model pair.
    #[test]
    #[serial]
    fn cached_tokenizer_completion_preserves_valid_installed_pair() {
        use std::os::unix::fs::MetadataExt as _;

        let temp_dir = TempDir::new().unwrap();
        let cache = temp_dir.path().join("cache");
        let home = temp_dir.path().join("home");
        let destination = temp_dir.path().join("destination");
        create_complete_whisper_model(&destination);
        fs::remove_file(destination.join("tokenizer.json")).unwrap();

        let model_snapshot = cache
            .join("models--mlx-community--whisper-large-v3-turbo")
            .join("snapshots")
            .join("model-pair");
        create_complete_whisper_model(&model_snapshot);

        let tokenizer_snapshot = cache
            .join("models--openai--whisper-large-v3-turbo")
            .join("snapshots")
            .join("tokenizer-only");
        fs::create_dir_all(&tokenizer_snapshot).unwrap();
        fs::write(
            tokenizer_snapshot.join("tokenizer.json"),
            include_bytes!("../../tests/fixtures/whisper_tokenizer.json"),
        )
        .unwrap();

        let _home = EnvGuard::set("HOME", &home);
        let _cache = EnvGuard::set("CODESCRIBE_HF_CACHE", &cache);
        let _hf_home = EnvGuard::remove("HF_HOME");
        let _hf_hub = EnvGuard::remove("HF_HUB_CACHE");
        let _huggingface_hub = EnvGuard::remove("HUGGINGFACE_HUB_CACHE");

        let config_before = fs::read(destination.join("config.json")).unwrap();
        let weights_before = fs::read(destination.join("model.safetensors")).unwrap();
        let config_inode = fs::metadata(destination.join("config.json")).unwrap().ino();
        let weights_inode = fs::metadata(destination.join("model.safetensors"))
            .unwrap()
            .ino();
        let weight_partial_sentinel = destination.join("model.safetensors.partial");
        fs::create_dir(&weight_partial_sentinel).unwrap();

        assert_eq!(find_cached_default_model_pair(), Some(model_snapshot));
        assert!(complete_default_model_from_warm_cache(&destination).unwrap());
        validate_whisper_model_bundle(&destination).unwrap();
        assert_eq!(
            fs::read(destination.join("config.json")).unwrap(),
            config_before
        );
        assert_eq!(
            fs::read(destination.join("model.safetensors")).unwrap(),
            weights_before
        );
        assert_eq!(
            fs::metadata(destination.join("config.json")).unwrap().ino(),
            config_inode
        );
        assert_eq!(
            fs::metadata(destination.join("model.safetensors"))
                .unwrap()
                .ino(),
            weights_inode
        );
        assert!(weight_partial_sentinel.is_dir());
    }

    /// A downloaded checksum mismatch is never promoted to the final mel path.
    #[test]
    fn corrupt_download_is_removed_before_promotion() {
        use std::io::{Read as _, Write as _};
        use std::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut request = [0_u8; 1024];
            let _ = stream.read(&mut request);
            stream
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 7\r\n\r\ncorrupt")
                .unwrap();
        });

        let temp_dir = TempDir::new().unwrap();
        let mel = temp_dir.path().join("mel_filters.npz");
        let client = reqwest::blocking::Client::new();
        let mut progress = |_name: &str, _done: u64, _total: Option<u64>| {};
        let result = download_url_file(
            &client,
            &format!("http://{address}/mel_filters.npz"),
            "mel_filters.npz",
            &mel,
            &mut progress,
            &|| false,
        );
        server.join().unwrap();

        assert!(result.is_err());
        assert!(!mel.exists(), "corrupt download must not be promoted");
        assert!(
            !partial_path(&mel).exists(),
            "failed partial must be removed"
        );
    }

    /// Complete `CODESCRIBE_MODEL_PATH` wins over the bundled default tier.
    #[test]
    #[serial]
    fn resolve_runtime_whisper_model_path_prefers_complete_env_override() {
        let temp_dir = TempDir::new().unwrap();
        let env_model = temp_dir.path().join("env-model");
        let models_dir = temp_dir.path().join("models");
        let bundled_default = models_dir.join(DEFAULT_MODEL);

        create_complete_whisper_model(&env_model);
        create_complete_whisper_model(&bundled_default);

        let _env_override = EnvGuard::set("CODESCRIBE_MODEL_PATH", &env_model);
        let _models_dir = EnvGuard::set("CODESCRIBE_MODELS_DIR", &models_dir);
        let _hf_cache = EnvGuard::remove("CODESCRIBE_HF_CACHE");

        let resolved = resolve_runtime_whisper_model_path(Some(DEFAULT_MODEL)).unwrap();
        assert_eq!(resolved, canonicalize_or_self(env_model));
    }

    /// HF-style repo ids resolve to a complete snapshot under the cache root.
    #[test]
    #[serial]
    fn resolve_runtime_whisper_model_path_uses_hf_repo_id_from_cache() {
        let temp_dir = TempDir::new().unwrap();
        let _hf_isolation = isolate_from_real_hf_cache(temp_dir.path());
        let hf_cache = temp_dir.path().join("hf-cache");
        let snapshot = hf_cache
            .join("models--vetcoders--custom-whisper")
            .join("snapshots")
            .join("abc123");

        create_complete_whisper_model(&snapshot);

        let _models_dir = EnvGuard::set(
            "CODESCRIBE_MODELS_DIR",
            temp_dir.path().join("models").as_path(),
        );
        let _env_override = EnvGuard::remove("CODESCRIBE_MODEL_PATH");
        let _hf_cache = EnvGuard::set("CODESCRIBE_HF_CACHE", &hf_cache);

        let resolved =
            resolve_runtime_whisper_model_path(Some("vetcoders/custom-whisper")).unwrap();
        assert_eq!(resolved, snapshot);
    }

    // ── Negative-path coverage (P2-07): each tier of the fallback chain must
    //    either accept a complete model or fall through cleanly. The error path
    //    is user-visible guidance, so we assert against its content.
    //
    //    These tests redirect HOME plus every HF cache env var to temp dirs so
    //    `BaseDirs::new()` does not silently find the developer's real HF cache
    //    and turn the negative path into a false positive.

    /// Point HOME and HF cache env vars at empty temps so real caches cannot leak in.
    fn isolate_from_real_hf_cache(temp_dir: &Path) -> Vec<EnvGuard> {
        let empty_hf_cache = temp_dir.join("empty-hf-cache");
        std::fs::create_dir_all(&empty_hf_cache).unwrap();
        let fake_home = temp_dir.join("fake-home");
        std::fs::create_dir_all(&fake_home).unwrap();

        vec![
            EnvGuard::set("HOME", &fake_home),
            EnvGuard::set("CODESCRIBE_HF_CACHE", &empty_hf_cache),
            EnvGuard::remove("HUGGINGFACE_HUB_CACHE"),
            EnvGuard::remove("HF_HUB_CACHE"),
            EnvGuard::remove("HF_HOME"),
        ]
    }

    /// An unusable env override is refused even when another tier would
    /// resolve: the operator named a model, and no other one may answer.
    #[test]
    #[serial]
    fn resolve_runtime_whisper_model_path_refuses_unusable_env_override() {
        let temp_dir = TempDir::new().unwrap();
        let incomplete_env = temp_dir.path().join("env-incomplete");
        std::fs::create_dir_all(&incomplete_env).unwrap();
        std::fs::write(incomplete_env.join("tokenizer.json"), "{}").unwrap();

        let models_dir = temp_dir.path().join("models");
        create_complete_whisper_model(&models_dir.join(DEFAULT_MODEL));

        let _hf_isolation = isolate_from_real_hf_cache(temp_dir.path());
        let _env_override = EnvGuard::set("CODESCRIBE_MODEL_PATH", &incomplete_env);
        let _models_dir = EnvGuard::set("CODESCRIBE_MODELS_DIR", &models_dir);

        let error = resolve_runtime_whisper_model_path(Some(DEFAULT_MODEL))
            .expect_err("a usable default must not answer for an unusable explicit path");
        let message = format!("{error:#}");
        assert!(
            message.contains("CODESCRIBE_MODEL_PATH") && message.contains("env-incomplete"),
            "the refusal names the variable and the path, got: {message}"
        );
    }

    /// All-empty fallback chain returns guidance mentioning env and the composer.
    #[test]
    #[serial]
    fn resolve_runtime_whisper_model_path_errors_with_guidance_when_all_tiers_empty() {
        let temp_dir = TempDir::new().unwrap();
        let empty_models_dir = temp_dir.path().join("empty-models");
        std::fs::create_dir_all(&empty_models_dir).unwrap();

        let _hf_isolation = isolate_from_real_hf_cache(temp_dir.path());
        let _env_override = EnvGuard::remove("CODESCRIBE_MODEL_PATH");
        let _models_dir = EnvGuard::set("CODESCRIBE_MODELS_DIR", &empty_models_dir);

        let err = resolve_runtime_whisper_model_path(Some(DEFAULT_MODEL))
            .expect_err("all tiers empty must return Err");
        let message = format!("{err:#}");
        assert!(
            message.contains("CODESCRIBE_MODEL_PATH"),
            "error must mention the env override knob, got: {message}"
        );
        assert!(
            message.contains("make download-model"),
            "error must point to the complete-model composer, got: {message}"
        );
    }

    /// Missing paths return unchanged rather than failing resolution.
    #[test]
    #[serial]
    fn canonicalize_or_self_returns_input_when_path_does_not_exist() {
        let phantom = PathBuf::from("/__codescribe__/nonexistent/phantom/model");
        let returned = canonicalize_or_self(phantom.clone());
        assert_eq!(returned, phantom);
    }

    /// A cancelled transfer stops mid-body, promotes nothing and leaves no partial.
    #[test]
    fn cancelled_download_removes_its_partial_and_reports_cancellation() {
        use std::io::{Read as _, Write as _};
        use std::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut request = [0_u8; 1024];
            let _ = stream.read(&mut request);
            // The client stops reading; a refused write is the expected end.
            let _ =
                stream.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 16\r\n\r\nsixteen bytes!!!");
        });

        let temp_dir = TempDir::new().unwrap();
        let mel = temp_dir.path().join("mel_filters.npz");
        let client = reqwest::blocking::Client::new();
        let mut progress = |_name: &str, _done: u64, _total: Option<u64>| {};
        // False once, so the transfer starts and is stopped between chunks.
        let polls = std::cell::Cell::new(0_u32);
        let result = download_url_file(
            &client,
            &format!("http://{address}/mel_filters.npz"),
            "mel_filters.npz",
            &mel,
            &mut progress,
            &|| {
                let seen = polls.get();
                polls.set(seen + 1);
                seen > 0
            },
        );
        let _ = server.join();

        let error = result.expect_err("a cancelled transfer must not report success");
        assert!(
            is_whisper_download_cancelled(&error),
            "cancellation must be distinguishable from a failure, got: {error:#}"
        );
        assert!(!mel.exists(), "a cancelled download must promote nothing");
        assert!(
            !partial_path(&mel).exists(),
            "a cancelled download must leave no partial file"
        );
    }

    /// Reading the status drops a `.partial` stranded next to a complete model.
    #[test]
    #[serial]
    fn whisper_model_status_drops_a_partial_left_next_to_a_complete_model() {
        let temp_dir = TempDir::new().unwrap();
        let models_dir = temp_dir.path().join("models");
        let model = models_dir.join(DEFAULT_MODEL);
        create_complete_whisper_model(&model);
        let stale = model.join("weights.safetensors.partial");
        fs::write(&stale, b"half a download").unwrap();
        let foreign_directory = model.join("tokenizer.json.partial");
        fs::create_dir(&foreign_directory).unwrap();

        let _models_dir = EnvGuard::set("CODESCRIBE_MODELS_DIR", &models_dir);
        let _env_override = EnvGuard::remove("CODESCRIBE_MODEL_PATH");
        let _hf_cache = EnvGuard::remove("CODESCRIBE_HF_CACHE");

        let status = whisper_model_status();

        assert!(status.available);
        assert!(!stale.exists(), "a stale partial must be dropped");
        assert!(
            foreign_directory.is_dir(),
            "only regular partial files are removed"
        );
        assert_eq!(status.models_dir, display_with_home_tilde(&models_dir));
    }

    /// Status surface advertises default model id, repo, and size-hint shape.
    #[test]
    #[serial]
    fn whisper_model_status_reports_default_ids() {
        let status = whisper_model_status();
        assert_eq!(status.model_id, DEFAULT_MODEL);
        assert_eq!(status.repo, DEFAULT_WHISPER_REPO);
        assert!(status.size_hint.contains("GB"));
        // embedded flag must match cfg(embed_model) payload; we only assert type wiring.
        let _ = status.available;
        let _ = status.embedded;
    }
    #[test]
    fn whisper_catalog_blocked_cache_keeps_healthy_rows_and_one_worker() {
        let discovery = Arc::new(WhisperModelCatalogDiscovery::default());
        let bases = vec![PathBuf::from("blocked"), PathBuf::from("healthy")];
        let (release, gate) = std::sync::mpsc::channel();
        let gate = Arc::new(Mutex::new(gate));
        let blocked_reads = Arc::new(AtomicUsize::new(0));
        let read = {
            let gate = Arc::clone(&gate);
            let blocked_reads = Arc::clone(&blocked_reads);
            move |base: &Path| {
                if base == Path::new("blocked") {
                    blocked_reads.fetch_add(1, Ordering::SeqCst);
                    let _ = gate.lock().unwrap().recv();
                }
                vec![WhisperModelOption {
                    id: base.display().to_string(),
                    label: base.display().to_string(),
                    path: base.display().to_string(),
                    source: "hf_cache".into(),
                    usable: true,
                    reason: None,
                    active: false,
                }]
            }
        };
        let start = Instant::now();
        let (rows, pending) = discovery.snapshot(&bases, Duration::from_millis(100), read.clone());
        assert!(start.elapsed() < Duration::from_secs(1));
        assert!(pending);
        assert_eq!(
            rows.iter().map(|row| row.id.as_str()).collect::<Vec<_>>(),
            ["healthy"]
        );
        for _ in 0..20 {
            let (_, pending) = discovery.snapshot(&bases, Duration::ZERO, read.clone());
            assert!(pending);
        }
        assert_eq!(blocked_reads.load(Ordering::SeqCst), 1);
        release.send(()).unwrap();
        let (rows, pending) = discovery.snapshot(&bases, Duration::from_secs(1), read);
        assert!(!pending);
        assert_eq!(
            rows.iter().map(|row| row.id.as_str()).collect::<Vec<_>>(),
            ["blocked", "healthy"]
        );
    }

    #[test]
    fn whisper_catalog_cache_snapshot_keeps_root_precedence() {
        let discovery = Arc::new(WhisperModelCatalogDiscovery::default());
        let bases = vec![PathBuf::from("first"), PathBuf::from("second")];
        let (rows, pending) = discovery.snapshot(&bases, Duration::from_secs(1), |base| {
            vec![WhisperModelOption {
                id: "same/repository".into(),
                label: "Same model".into(),
                path: base.display().to_string(),
                source: "hf_cache".into(),
                usable: false,
                reason: Some("invalid bundle".into()),
                active: false,
            }]
        });
        assert!(!pending);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].path, "first");
        assert!(!rows[0].usable);
        assert_eq!(rows[0].reason.as_deref(), Some("invalid bundle"));
    }
}

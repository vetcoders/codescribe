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
pub const DEFAULT_MODEL: &str = "whisper-large-v3-turbo-mlx-q8";
/// Hugging Face repo backing the default MLX Q8 model. Used for cache
/// lookup and for the onboarding / Settings download.
pub const DEFAULT_WHISPER_REPO: &str = "LibraxisAI/whisper-large-v3-turbo-mlx-q8";
/// The files of a catalog repository the runtime reads, in download order:
/// the small ones first so a refused request fails before the weights, and
/// the weights last so a snapshot without them never looks like a model.
const CATALOG_WHISPER_FILES: [&str; 4] = [
    "config.json",
    "generation_config.json",
    "tokenizer.json",
    "model.safetensors",
];

/// One curated Whisper publication the app can download on request.
///
/// Each publication owns its artifact list and precision. Sizes are decimal
/// bytes of published weights. Only complete downloadable bundles are listed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WhisperCatalogProfile {
    /// Hugging Face repo id. Also the value persisted as `LOCAL_MODEL`.
    pub repo: &'static str,
    /// Name shown before the bundle is on disk, e.g. `Large v3`.
    pub label: &'static str,
    /// Mel bins the encoder reads (80 or 128).
    pub mel_bins: usize,
    /// Decoder depth: the main cost of every decoded token.
    pub decoder_layers: usize,
    /// Bytes of the published weight file.
    pub download_bytes: u64,
    pub files: &'static [&'static str],
    /// Affine MLX precision, or None for unquantized Transformers weights.
    pub quantization_bits: Option<usize>,
}

/// The files of an MLX catalog repository (LibraxisAI layout), in the same
/// download order: the weights last.
const MLX_WHISPER_FILES: [&str; 4] = [
    "config.json",
    "tokenizer.json",
    "mel_filters.npz",
    "weights.safetensors",
];

/// The download catalog, default first. A model outside this table (a local
/// bundle, a fine-tune already in the models directory or the Hugging Face
/// cache) is still discovered and selectable through the same `LOCAL_MODEL`.
pub const WHISPER_CATALOG: [WhisperCatalogProfile; 5] = [
    WhisperCatalogProfile {
        repo: DEFAULT_WHISPER_REPO,
        label: "Large v3 Turbo · MLX Q8",
        mel_bins: 128,
        decoder_layers: 4,
        download_bytes: 913_683_718,
        files: &MLX_WHISPER_FILES,
        quantization_bits: Some(8),
    },
    WhisperCatalogProfile {
        repo: "LibraxisAI/whisper-large-v3-mlx-q8",
        label: "Large v3 · MLX Q8",
        mel_bins: 128,
        decoder_layers: 32,
        download_bytes: 1_740_790_320,
        files: &MLX_WHISPER_FILES,
        quantization_bits: Some(8),
    },
    WhisperCatalogProfile {
        repo: "LibraxisAI/whisper-large-v3-mlx-GPTQ-Hessian-q4",
        label: "Large v3 · MLX GPTQ Hessian Q4",
        mel_bins: 128,
        decoder_layers: 32,
        download_bytes: 973_591_027,
        files: &MLX_WHISPER_FILES,
        quantization_bits: Some(4),
    },
    WhisperCatalogProfile {
        repo: "openai/whisper-large-v3-turbo",
        label: "Large v3 Turbo · FP16",
        mel_bins: 128,
        decoder_layers: 4,
        download_bytes: 1_617_824_864,
        files: &CATALOG_WHISPER_FILES,
        quantization_bits: None,
    },
    WhisperCatalogProfile {
        repo: "openai/whisper-large-v3",
        label: "Large v3",
        mel_bins: 128,
        decoder_layers: 32,
        download_bytes: 3_087_130_976,
        files: &CATALOG_WHISPER_FILES,
        quantization_bits: None,
    },
];

/// The catalog entry a reference names: its repo id, or the repo's bare name
/// (`whisper-large-v3`), which is how [`DEFAULT_MODEL`] names the default.
pub fn whisper_catalog_profile(reference: &str) -> Option<&'static WhisperCatalogProfile> {
    let reference = reference.trim();
    WHISPER_CATALOG.iter().find(|profile| {
        profile.repo.eq_ignore_ascii_case(reference)
            || profile
                .repo
                .rsplit_once('/')
                .is_some_and(|(_, name)| name.eq_ignore_ascii_case(reference))
    })
}
const HUGGING_FACE_ENDPOINT: &str = "https://huggingface.co";
/// Files every cached snapshot must hold before it is validated as a model.
/// Whether it also needs `mel_filters.npz` depends on its layout, which the
/// validator decides from `config.json`.
const REQUIRED_MODEL_FILES: [&str; 2] = ["config.json", "tokenizer.json"];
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
/// validator, so renaming a malformed or unsupported bundle cannot admit it.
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
/// The bare name of a catalog entry maps to its repo, as [`DEFAULT_MODEL`]
/// maps to [`DEFAULT_WHISPER_REPO`]. Any other bare name is a models-dir
/// alias, not a repo, so it yields `None` here.
fn hf_snapshot_for_model(model_ref: &str) -> Result<Option<PathBuf>> {
    let trimmed = model_ref.trim();
    if trimmed.is_empty() {
        return Ok(None);
    }

    let repo = if trimmed.contains('/') {
        trimmed
    } else if let Some(profile) = whisper_catalog_profile(trimmed) {
        profile.repo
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

/// Whether `error` says a path is simply not there, as opposed to present
/// and unusable. An explicitly configured cache root that is missing stays an
/// error: the operator named it.
fn is_absent_path(error: &anyhow::Error) -> bool {
    match error.downcast_ref::<hf_cache::CachePathStatus>() {
        Some(hf_cache::CachePathStatus::Missing { path }) => {
            !hf_cache::is_configured_cache_base(path)
        }
        _ => false,
    }
}

/// Locate the default model ([`DEFAULT_MODEL`]).
///
/// The Hugging Face cache is its home: a usable snapshot of
/// [`DEFAULT_WHISPER_REPO`] wins. `<models dir>/whisper-large-v3-turbo-mlx-q8` is the
/// additional place, which is where installations made before the cache
/// became the default keep their model. `Ok(None)` means neither place holds
/// it; an error means a candidate is there and was refused.
fn find_default_whisper_model(manager: &ModelManager) -> Result<Option<PathBuf>> {
    let mut refusal = None;
    match hf_snapshot_for_model(DEFAULT_MODEL) {
        Ok(Some(snapshot)) => return Ok(Some(snapshot)),
        Ok(None) => {}
        Err(error) => {
            if !is_absent_path(&error) {
                refusal = Some(error);
            }
        }
    }
    let local = manager.get_model_path(DEFAULT_MODEL);
    match validate_whisper_model_bundle(&local) {
        Ok(()) => return Ok(Some(canonicalize_or_self(local))),
        Err(error) => {
            if refusal.is_none() && !is_absent_path(&error) {
                refusal = Some(error);
            }
        }
    }
    refusal.map_or(Ok(None), Err)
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
    /// 3. Fallback: ~/.codescribe/models/
    pub fn new() -> Result<Self> {
        let models_dir = Self::resolve_models_dir()?;
        Ok(Self { models_dir })
    }

    /// Locate the models directory. Resolution is read-only: nothing is created.
    ///
    /// Order: `CODESCRIBE_MODELS_DIR` override, bundled `Contents/Resources/models`,
    /// the development tree two levels above the executable, a repo-root-relative
    /// `../../models`, and finally `~/.codescribe/models`, which is returned even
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

        // 4. Fallback: ~/.codescribe/models/ (lowercase!)
        // Anchored to HOME, not CODESCRIBE_DATA_DIR: an isolated data dir
        // (read-only CLI decodes, parity) must still find the installed model.
        let home = std::env::var("HOME").unwrap_or_else(|_| ".".to_string());
        let user_models = PathBuf::from(&home).join(".codescribe/models");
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
/// 4. Default Hugging Face snapshot (`LibraxisAI/whisper-large-v3-turbo-mlx-q8`)
/// 5. Default models-dir alias (`whisper-large-v3-turbo-mlx-q8`)
///
/// A configured value equal to [`DEFAULT_MODEL`] is the shipped default, not a
/// choice of the models directory, so it resolves through steps 4 and 5.
pub fn resolve_runtime_whisper_model_path(configured_model: Option<&str>) -> Result<PathBuf> {
    resolve_whisper_model_path(configured_model, true)
}

/// Resolve the active Whisper model's autoregressive decoder depth (`4` for
/// `Turbo`, `12` for `Small`, `24` for `Medium`, `32` for `Large v2`/`v3`) so
/// the live capture scheduler and stop-closure budgets scale with actual
/// per-token decode latency. Reads `CODESCRIBE_MODEL_PATH` `config.json` first,
/// then catalog metadata, then on-disk `config.json`, defaulting to `4` (`Turbo`).
pub fn resolve_whisper_decoder_layers(configured_model: Option<&str>) -> usize {
    if let Ok(path) = std::env::var("CODESCRIBE_MODEL_PATH")
        && !path.trim().is_empty()
    {
        let candidate = expand_home_path(path.trim());
        if let Ok(arch) =
            crate::whisper_weights::load_whisper_architecture(&candidate.join("config.json"))
        {
            return arch.n_text_layer;
        }
    }
    if let Some(reference) = configured_model.map(str::trim).filter(|v| !v.is_empty())
        && let Some(profile) = whisper_catalog_profile(reference)
    {
        return profile.decoder_layers;
    }
    if let Ok(path) = resolve_whisper_model_path(configured_model, true)
        && let Ok(arch) =
            crate::whisper_weights::load_whisper_architecture(&path.join("config.json"))
    {
        return arch.n_text_layer;
    }
    4
}

/// The same precedence owner serves runtime admission and selected-model status.
/// Status does not borrow availability from the runtime's temporary default.
fn resolve_whisper_model_path(
    configured_model: Option<&str>,
    allow_default: bool,
) -> Result<PathBuf> {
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
        .filter(|value| !value.is_empty() && *value != DEFAULT_MODEL);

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

    if configured_model.is_none() || allow_default {
        match find_default_whisper_model(&manager) {
            Ok(Some(path)) => return Ok(path),
            Ok(None) => {}
            Err(error) => {
                if path_failure.is_none() {
                    path_failure = Some(error);
                }
            }
        }
    }

    if let Some(error) = path_failure {
        return Err(error);
    }

    Err(anyhow!(
        "Whisper runtime model not available.\n\
         Public builds do not embed Whisper; download it from Settings → Dictation\n\
         (it is saved in the Hugging Face cache), set CODESCRIBE_MODEL_PATH,\n\
         configure LOCAL_MODEL, or place a bundle in ~/.codescribe/models/{DEFAULT_MODEL}.\n\n\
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
    /// Directory a download writes into, for display (`~` for the home
    /// prefix): the Hugging Face hub cache, see `hf_cache::hub_write_root`.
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

/// Snapshot whether Whisper is embedded, already on disk, or still needs
/// download, for the default model.
pub fn whisper_model_status() -> WhisperModelStatus {
    whisper_model_status_for(None)
}

/// Availability of the selected model, never borrowed from a different fallback
/// bundle. The runtime catalog separately exposes the currently loaded identity.
/// Explicit environment paths retain their authority and their own metadata.
pub fn whisper_model_status_for(configured: Option<&str>) -> WhisperModelStatus {
    let embedded = crate::stt::whisper::embedded::is_embedded_available();
    let reference = configured
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .unwrap_or(DEFAULT_MODEL);
    let override_path = std::env::var("CODESCRIBE_MODEL_PATH")
        .ok()
        .filter(|value| !value.trim().is_empty());
    let selected_profile = whisper_catalog_profile(reference);
    let path = resolve_whisper_model_path(Some(reference), false).ok();
    if let Some(payload) = crate::stt::whisper::embedded::get_embedded_data() {
        return WhisperModelStatus {
            available: true,
            embedded: true,
            path: None,
            models_dir: display_with_home_tilde(&hf_cache::hub_write_root()),
            model_id: "Whisper".to_string(),
            repo: "—".to_string(),
            size_hint: format!("~{:.1} GB", payload.total_size() as f64 / 1e9),
        };
    }
    // HF snapshot parents carry the repository identity even when settings
    // contain a filesystem path rather than a catalog ID.
    let cached_repo = path.as_ref().and_then(|path| {
        path.ancestors().find_map(|part| {
            part.file_name()?
                .to_str()?
                .strip_prefix("models--")
                .map(|name| name.replace("--", "/"))
        })
    });
    let profile = cached_repo
        .as_deref()
        .and_then(whisper_catalog_profile)
        .or_else(|| {
            if override_path.is_none() && path.is_none() {
                selected_profile
            } else {
                None
            }
        });
    let repo = profile
        .map(|profile| profile.repo.to_string())
        .or(cached_repo)
        .unwrap_or_else(|| {
            path.as_ref()
                .map(|path| path.display().to_string())
                .unwrap_or_else(|| override_path.as_deref().unwrap_or(reference).to_string())
        });
    let model_id = repo.rsplit('/').next().unwrap_or(&repo).to_string();
    let bytes = profile
        .map(|profile| profile.download_bytes)
        .or_else(|| {
            path.as_ref().and_then(|path| {
                REQUIRED_MODEL_WEIGHTS
                    .iter()
                    .find_map(|name| fs::metadata(path.join(name)).ok().map(|m| m.len()))
            })
        })
        .unwrap_or(0);
    WhisperModelStatus {
        available: embedded || path.is_some(),
        embedded,
        path: path.map(|path| path.display().to_string()),
        models_dir: display_with_home_tilde(&hf_cache::hub_write_root()),
        model_id,
        repo,
        size_hint: format!("~{:.1} GB", bytes as f64 / 1e9),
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
    ///
    /// [`DEFAULT_MODEL`] names the default model wherever it resolves (the
    /// Hugging Face cache first, then the models directory), so the row it
    /// resolves to carries that alias and the other copy, when both exist,
    /// carries an explicit reference that selects exactly that copy.
    pub id: String,
    /// Human label, e.g. `Large v3 Turbo · FP16`.
    pub label: String,
    /// Resolved on-disk directory this option loads from.
    pub path: String,
    /// `models_dir` | `hf_cache` | `configured_path` | `env_override` |
    /// `catalog`. A `catalog` row is a [`WHISPER_CATALOG`] entry with no
    /// bundle on disk yet: its `path` is empty and it becomes selectable once
    /// [`download_whisper_model`] has fetched it.
    pub source: String,
    /// The runtime loader accepts this bundle.
    pub usable: bool,
    /// Short refusal/incompleteness reason when the bundle is not selectable.
    /// `None` for a `catalog` row: nothing was refused, nothing is there yet.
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

/// Short single-line refusal reason for the picker. Unsupported quantization
/// formats retain their cause; complete MLX affine bundles never reach here.
fn short_validation_reason(error: &anyhow::Error) -> String {
    if let Some(status) = error.downcast_ref::<hf_cache::CachePathStatus>() {
        return status.to_string();
    }
    if error
        .chain()
        .any(|cause| cause.to_string() == "quantized Whisper config is unsupported")
    {
        return "Unsupported Whisper quantization format".to_string();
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
/// capitalized. A usable row carries the storage precision of its weights
/// (`· FP16`, `· FP32`), read from the file rather than assumed.
fn whisper_display_label(reference: &str, precision: Option<&str>) -> String {
    let base = reference.rsplit('/').next().unwrap_or(reference);
    let base = base.strip_prefix("whisper-").unwrap_or(base);
    let mut words = Vec::new();
    for token in base.split(['-', '_']) {
        if token.is_empty() {
            continue;
        }
        let lower = token.to_ascii_lowercase();
        if let Some(precision) = precision
            && lower.eq_ignore_ascii_case(precision)
        {
            // Omit trailing `-q4` / `-q8` / `-fp16` when the measured `· Q4`
            // suffix already states the exact storage precision.
            continue;
        }
        let formatted = match lower.as_str() {
            "mlx" | "gptq" | "awq" | "dwq" | "fp16" | "fp32" | "bf16" | "q4" | "q8" | "pl" => {
                token.to_ascii_uppercase()
            }
            "lora" => "LoRA".to_string(),
            _ => {
                let is_version = token.starts_with('v')
                    && token.chars().nth(1).is_some_and(|ch| ch.is_ascii_digit());
                if is_version || token.chars().all(|ch| ch.is_ascii_digit()) {
                    token.to_string()
                } else {
                    let mut chars = token.chars();
                    match chars.next() {
                        Some(first) => first.to_uppercase().collect::<String>() + chars.as_str(),
                        None => continue,
                    }
                }
            }
        };
        words.push(formatted);
    }
    let name = if words.is_empty() {
        reference.to_string()
    } else {
        words.join(" ")
    };
    match precision {
        Some(precision) => format!("{name} · {precision}"),
        None => name,
    }
}

/// Storage precision of a bundle the validator accepted: `FP16`, `FP32`, or
/// `FP16/FP32` when its tensors mix both. Only the safetensors header is
/// read. `None` when it cannot be read again; the row then carries no
/// precision rather than a guessed one.
fn usable_bundle_precision(bundle: &Path) -> Option<&'static str> {
    const MAX_HEADER_BYTES: u64 = 16 * 1024 * 1024;
    let architecture =
        crate::whisper_weights::load_whisper_architecture(&bundle.join("config.json")).ok()?;
    if let Some(quantization) = architecture.quantization {
        return match quantization.bits {
            4 => Some("Q4"),
            8 => Some("Q8"),
            _ => None,
        };
    }
    let weights = resolve_compatible_whisper_weights_path(bundle, architecture).ok()?;
    let mut file = fs::File::open(weights).ok()?;
    let mut length = [0_u8; 8];
    file.read_exact(&mut length).ok()?;
    let length = u64::from_le_bytes(length);
    if length == 0 || length > MAX_HEADER_BYTES {
        return None;
    }
    let mut header = vec![0_u8; usize::try_from(length).ok()?];
    file.read_exact(&mut header).ok()?;
    let header: serde_json::Value = serde_json::from_slice(&header).ok()?;
    let (mut half, mut full) = (false, false);
    for (name, tensor) in header.as_object()? {
        // The alignment-head index is metadata, not model weights.
        if name == "__metadata__" || name == "alignment_heads" {
            continue;
        }
        match tensor.get("dtype").and_then(serde_json::Value::as_str) {
            Some("F16") => half = true,
            Some("F32") => full = true,
            _ => {}
        }
    }
    match (half, full) {
        (true, false) => Some("FP16"),
        (false, true) => Some("FP32"),
        (true, true) => Some("FP16/FP32"),
        (false, false) => None,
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
    let precision = usable
        .then(|| usable_bundle_precision(&canonical))
        .flatten();
    options.push(WhisperModelOption {
        label: whisper_display_label(&id, precision),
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
    let manager = ModelManager::new().ok();
    // Where the default alias lands right now; see `WhisperModelOption::id`.
    let default_target = manager
        .as_ref()
        .and_then(|manager| find_default_whisper_model(manager).ok().flatten())
        .map(canonicalize_or_self);

    // 1. Whisper-family children of the resolved models directory.
    if let Some(manager) = &manager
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
            // The default alias selects this directory only while the cache
            // holds no default snapshot; otherwise name the directory itself.
            let id = if name == DEFAULT_MODEL
                && default_target
                    .as_ref()
                    .is_some_and(|target| target != &canonicalize_or_self(path.clone()))
            {
                path.display().to_string()
            } else {
                name
            };
            push_whisper_option(
                id,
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
        && let Some(manager) = &manager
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
            if option.id.eq_ignore_ascii_case(DEFAULT_WHISPER_REPO)
                && default_target.as_ref() == Some(&path)
                && configured.is_none_or(|reference| reference == DEFAULT_MODEL)
            {
                option.id = DEFAULT_MODEL.to_string();
            }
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

    // Catalog entries with no row above are offered for download, in catalog
    // order after everything that was found. A cache root still being read
    // can add the real row on the next refresh; the entry then leaves here.
    for profile in &WHISPER_CATALOG {
        let names_profile = |option: &WhisperModelOption| {
            option.source != "catalog"
                && (option.id == DEFAULT_MODEL && profile.repo == DEFAULT_WHISPER_REPO
                    || whisper_catalog_profile(&option.id) == Some(profile))
        };
        let found = options
            .iter()
            .any(|option| option.usable && names_profile(option));
        if !found {
            // A copy on disk that the loader refuses keeps its row and its
            // reason, but gives the reference up to the downloadable entry:
            // selecting the model must lead to a download, not to the refusal.
            for refused in options.iter_mut().filter(|option| names_profile(option)) {
                if !refused.path.is_empty() {
                    refused.id = refused.path.clone();
                }
            }
            // The default entry carries the alias while the alias is what is
            // configured, so the picker finds the saved selection in it.
            let id = if profile.repo == DEFAULT_WHISPER_REPO
                && configured.is_none_or(|reference| reference == DEFAULT_MODEL)
            {
                DEFAULT_MODEL
            } else {
                profile.repo
            };
            options.push(WhisperModelOption {
                id: id.to_string(),
                label: profile.label.to_string(),
                path: String::new(),
                source: "catalog".to_string(),
                usable: false,
                reason: None,
                active: false,
            });
        }
    }
    WhisperCatalogInventory {
        options,
        discovery_pending,
    }
}

/// Resolve a saved model reference onto the selectable option id that
/// represents it in `options`.
///
/// Bare catalog names (`whisper-large-v3-turbo`) and case-variant repo ids
/// (`libraxisai/...`) resolve in the engine via [`whisper_catalog_profile`];
/// mapping them to the catalog row's `id` keeps the Settings picker aligned
/// with runtime truth while leaving genuinely refused references untouched.
pub fn canonical_whisper_selection(configured: &str, options: &[WhisperModelOption]) -> String {
    let trimmed = configured.trim();
    if options
        .iter()
        .any(|option| option.id == trimmed && (option.usable || option.source == "catalog"))
    {
        return trimmed.to_string();
    }
    if let Some(profile) = whisper_catalog_profile(trimmed)
        && let Some(option) = options.iter().find(|option| {
            (option.usable || option.source == "catalog")
                && (option.id.eq_ignore_ascii_case(profile.repo)
                    || whisper_catalog_profile(&option.id) == Some(profile))
        })
    {
        return option.id.clone();
    }
    trimmed.to_string()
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

/// Download the default Whisper model into the Hugging Face cache.
///
/// The files of [`DEFAULT_WHISPER_REPO`] land in [`hf_cache::hub_write_root`]
/// in the hub's own layout, so `hf cache ls` lists them and every other
/// Hugging Face client on the machine can reuse them. Nothing is fetched when
/// the default model is already usable, in the cache or in the models
/// directory. Optional `on_progress(file, bytes_done, bytes_total)` is called
/// during each file transfer. Uses `HF_TOKEN` when set.
///
/// `is_cancelled` is polled before each file and between body chunks. When it
/// answers `true` the transfer stops, the unfinished file is removed, and the
/// error carries [`WhisperDownloadCancelled`].
pub fn download_default_whisper_model<F>(
    on_progress: F,
    is_cancelled: &dyn Fn() -> bool,
) -> Result<PathBuf>
where
    F: FnMut(&str, u64, Option<u64>),
{
    download_default_whisper_model_from(HUGGING_FACE_ENDPOINT, on_progress, is_cancelled)
}

fn download_default_whisper_model_from<F>(
    endpoint: &str,
    on_progress: F,
    is_cancelled: &dyn Fn() -> bool,
) -> Result<PathBuf>
where
    F: FnMut(&str, u64, Option<u64>),
{
    download_catalog_profile_from(endpoint, &WHISPER_CATALOG[0], on_progress, is_cancelled)
}

/// Download the catalog model that `reference` names into the Hugging Face
/// cache; the default model only when `reference` is absent. Explicit local
/// paths are not silently replaced by a download of another model.
///
/// `reference` is the single `LOCAL_MODEL` selection, so the model fetched is
/// the model the runtime resolves afterwards. The transfer, its per-file and
/// whole-snapshot validation, the atomic promotion and cancellation are those
/// of [`download_default_whisper_model`]. Nothing is fetched when the cache
/// already holds a usable snapshot of that repository.
pub fn download_whisper_model<F>(
    reference: Option<&str>,
    on_progress: F,
    is_cancelled: &dyn Fn() -> bool,
) -> Result<PathBuf>
where
    F: FnMut(&str, u64, Option<u64>),
{
    let profile = match reference.map(str::trim).filter(|value| !value.is_empty()) {
        None => &WHISPER_CATALOG[0],
        Some(reference) => whisper_catalog_profile(reference).ok_or_else(|| {
            anyhow!("Select a catalog Whisper model before downloading: {reference}")
        })?,
    };
    download_catalog_profile_from(HUGGING_FACE_ENDPOINT, profile, on_progress, is_cancelled)
}

fn download_catalog_profile_from<F>(
    endpoint: &str,
    profile: &WhisperCatalogProfile,
    mut on_progress: F,
    is_cancelled: &dyn Fn() -> bool,
) -> Result<PathBuf>
where
    F: FnMut(&str, u64, Option<u64>),
{
    if profile.repo == DEFAULT_WHISPER_REPO {
        let manager = ModelManager::new()?;
        if let Ok(Some(installed)) = find_default_whisper_model(&manager) {
            return Ok(installed);
        }
    } else if let Ok(Some(installed)) = hf_snapshot_for_model(profile.repo) {
        return Ok(installed);
    }
    let hub = hf_cache::hub_write_root();
    crate::hf_hub_download::download_snapshot(
        &crate::hf_hub_download::HubDownload {
            endpoint,
            hub: &hub,
            repo: profile.repo,
            revision: "main",
            files: profile.files,
        },
        &crate::hf_hub_download::HubChecks {
            file: &validate_model_file,
            snapshot: &|snapshot| validate_catalog_snapshot(profile, snapshot),
        },
        &mut on_progress,
        is_cancelled,
    )
    .map_err(|error| {
        if error
            .downcast_ref::<crate::hf_hub_download::HubDownloadCancelled>()
            .is_some()
        {
            anyhow::Error::new(WhisperDownloadCancelled)
        } else {
            error
        }
    })
}

/// A downloaded snapshot is the model its catalog entry describes.
///
/// The bundle validates as a Whisper model first; then its mel width and
/// decoder depth must be the catalog's. A repository whose contents drifted
/// from the entry is refused before its ref is written, so the label and size
/// the picker showed never describe a different model.
fn validate_catalog_snapshot(profile: &WhisperCatalogProfile, snapshot: &Path) -> Result<()> {
    validate_whisper_model_bundle(snapshot)?;
    let architecture =
        crate::whisper_weights::load_whisper_architecture(&snapshot.join("config.json"))?;
    if architecture.n_mels != profile.mel_bins
        || architecture.n_text_layer != profile.decoder_layers
        || architecture.quantization.map(|q| q.bits) != profile.quantization_bits
        || (architecture.layout == crate::whisper_weights::WhisperLayout::Mlx)
            != profile.files.contains(&"weights.safetensors")
    {
        return Err(anyhow!(
            "{} was downloaded with {} mel bins and {} decoder layers; \
             the catalog lists {} and {} (layout and precision must also match)",
            profile.repo,
            architecture.n_mels,
            architecture.n_text_layer,
            profile.mel_bins,
            profile.decoder_layers
        ));
    }
    Ok(())
}

fn validate_model_file(filename: &str, path: &Path) -> Result<()> {
    match filename {
        "config.json" => crate::whisper_weights::validate_whisper_config(path),
        "tokenizer.json" => crate::whisper_weights::validate_whisper_tokenizer(path),
        "generation_config.json" => {
            let bytes = crate::whisper_weights::read_bounded_metadata_file(
                path,
                crate::whisper_weights::MAX_WHISPER_CONFIG_BYTES,
                "generation config",
            )?;
            serde_json::from_slice::<serde_json::Map<String, serde_json::Value>>(&bytes)
                .map(|_| ())
                .with_context(|| format!("parse Whisper generation config {}", path.display()))
        }
        "model.safetensors" | "weights.safetensors" => validate_safetensors_file(path),
        "mel_filters.npz" => crate::whisper_weights::verify_mel_filters(path),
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
        let _home = EnvGuard::set("HOME", temp.path());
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
        create_unsupported_quantized_whisper_model(&refused);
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

    fn create_unsupported_quantized_whisper_model(path: &Path) {
        create_complete_whisper_model(path);
        fs::write(
            path.join("config.json"),
            r#"{"quantization":{"group_size":32,"bits":3}}"#,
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
        let installed = home.join(".codescribe/models");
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

    /// Unknown quantization is refused even when every expected file exists.
    #[test]
    #[serial]
    fn model_manager_rejects_unknown_quantization_format() {
        let temp_dir = TempDir::new().unwrap();
        let models_dir = temp_dir.path().join("models");
        let q8 = models_dir.join("renamed-as-fp16");
        create_unsupported_quantized_whisper_model(&q8);

        let _models_dir = EnvGuard::set("CODESCRIBE_MODELS_DIR", &models_dir);
        let manager = ModelManager::new().unwrap();
        assert!(!manager.check_model_exists("renamed-as-fp16"));
        assert!(manager.list_models().unwrap().is_empty());
    }

    #[test]
    #[serial]
    fn model_manager_lists_complete_affine_bundles() {
        let temp = TempDir::new().unwrap();
        let models_dir = temp.path().join("models");
        for bits in [4, 8] {
            let model = models_dir.join(format!("affine-{bits}"));
            fs::create_dir_all(&model).unwrap();
            crate::whisper_weights::affine_tests::write_bundle(&model, bits, 64);
            validate_whisper_model_bundle(&model).unwrap();
        }
        let _models_dir = EnvGuard::set("CODESCRIBE_MODELS_DIR", &models_dir);
        let manager = ModelManager::new().unwrap();
        let mut names = manager.list_models().unwrap();
        names.sort();
        assert_eq!(names, ["affine-4", "affine-8"]);
        let rows = inspect_model_directories(temp.path(), None).unwrap();
        assert!(rows.iter().all(|row| row.status == "usable"));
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

    // ── The default model's two homes: the Hugging Face cache first, the
    //    models directory as the additional place.

    const FIXTURE_COMMIT: &str = "41f01f3fe87f28c78e2fbf8b568835947dd65ed9";

    /// A HOME that holds nothing, an empty hub selected as the cache, and a
    /// models directory. Nothing of the developer's machine is visible.
    struct DefaultModelHome {
        hub: PathBuf,
        models: PathBuf,
        _guards: Vec<EnvGuard>,
    }

    fn default_model_home(temp: &Path) -> DefaultModelHome {
        let home = temp.join("home");
        let hub = temp.join("hub");
        let models = home.join(".codescribe").join("models");
        fs::create_dir_all(&hub).unwrap();
        fs::create_dir_all(&models).unwrap();
        let guards = vec![
            EnvGuard::set("HOME", &home),
            EnvGuard::set("CODESCRIBE_HF_CACHE", &hub),
            EnvGuard::remove("HUGGINGFACE_HUB_CACHE"),
            EnvGuard::remove("HF_HUB_CACHE"),
            EnvGuard::remove("HF_HOME"),
            // Named explicitly: the unset lookup also tries directories
            // relative to the test binary and the working directory.
            EnvGuard::set("CODESCRIBE_MODELS_DIR", &models),
            EnvGuard::remove("CODESCRIBE_MODEL_PATH"),
            EnvGuard::remove("LOCAL_MODEL"),
        ];
        DefaultModelHome {
            hub,
            models,
            _guards: guards,
        }
    }

    /// The default MLX Q8 repository as `hf download` leaves it: blobs, and a
    /// snapshot of relative links to them, including pinned `mel_filters.npz`.
    fn default_mlx_q8_snapshot_in_hub(hub: &Path) -> PathBuf {
        let repo = hub.join("models--LibraxisAI--whisper-large-v3-turbo-mlx-q8");
        let snapshot = repo.join("snapshots").join(FIXTURE_COMMIT);
        let blobs = repo.join("blobs");
        fs::create_dir_all(&snapshot).unwrap();
        let mel_donor = hub.join("_mel_donor");
        create_complete_whisper_model(&mel_donor);
        let mel_bytes = fs::read(mel_donor.join("mel_filters.npz")).unwrap();
        fs::remove_dir_all(&mel_donor).unwrap();
        crate::whisper_weights::affine_tests::write_bundle(&snapshot, 8, 32);
        fs::write(snapshot.join("mel_filters.npz"), mel_bytes).unwrap();
        fs::create_dir_all(&blobs).unwrap();
        for (index, entry) in fs::read_dir(&snapshot).unwrap().enumerate() {
            let file = entry.unwrap().path();
            let etag = hex::encode([index as u8 + 1; 20]);
            fs::rename(&file, blobs.join(&etag)).unwrap();
            std::os::unix::fs::symlink(Path::new("../../blobs").join(etag), &file).unwrap();
        }
        fs::create_dir_all(repo.join("refs")).unwrap();
        fs::write(repo.join("refs").join("main"), FIXTURE_COMMIT).unwrap();
        snapshot
    }

    /// An OpenAI Transformers repository as `hf download` leaves it: blobs, and a
    /// snapshot of relative links to them. No `mel_filters.npz`.
    fn openai_snapshot_in_hub(hub: &Path) -> PathBuf {
        let repo = hub.join("models--openai--whisper-large-v3-turbo");
        let snapshot = repo.join("snapshots").join(FIXTURE_COMMIT);
        let blobs = repo.join("blobs");
        crate::whisper_weights::write_transformers_bundle(&snapshot);
        fs::write(
            snapshot.join("generation_config.json"),
            r#"{"alignment_heads": [[0, 0]]}"#,
        )
        .unwrap();
        fs::create_dir_all(&blobs).unwrap();
        for (index, entry) in fs::read_dir(&snapshot).unwrap().enumerate() {
            let file = entry.unwrap().path();
            let etag = hex::encode([index as u8 + 1; 20]);
            fs::rename(&file, blobs.join(&etag)).unwrap();
            std::os::unix::fs::symlink(Path::new("../../blobs").join(etag), &file).unwrap();
        }
        fs::create_dir_all(repo.join("refs")).unwrap();
        fs::write(repo.join("refs").join("main"), FIXTURE_COMMIT).unwrap();
        snapshot
    }

    fn canonical(path: impl AsRef<Path>) -> PathBuf {
        path.as_ref().canonicalize().unwrap()
    }

    /// The catalog once every cache root has been read.
    fn settled_catalog(configured: Option<&str>) -> Vec<WhisperModelOption> {
        let started = Instant::now();
        loop {
            let catalog = whisper_model_options(configured);
            if !catalog.discovery_pending {
                return catalog.options;
            }
            assert!(
                started.elapsed() < Duration::from_secs(5),
                "cache discovery never settled"
            );
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    #[test]
    #[serial]
    fn default_model_resolves_from_an_mlx_q8_snapshot_in_the_hf_cache() {
        let temp = TempDir::new().unwrap();
        let home = default_model_home(temp.path());
        let snapshot = default_mlx_q8_snapshot_in_hub(&home.hub);
        assert!(snapshot.join("mel_filters.npz").exists());

        for configured in [
            None,
            Some(DEFAULT_MODEL),
            Some("libraxisai/whisper-large-v3-turbo-mlx-q8"),
        ] {
            let resolved = resolve_runtime_whisper_model_path(configured).unwrap();
            assert_eq!(canonical(resolved), canonical(&snapshot), "{configured:?}");
        }
        let status = whisper_model_status();
        assert!(status.available);
        assert_eq!(canonical(status.path.unwrap()), canonical(&snapshot));
        assert_eq!(status.repo, DEFAULT_WHISPER_REPO);

        let rows = settled_catalog(Some(DEFAULT_MODEL));
        let row = rows
            .iter()
            .find(|row| row.source == "hf_cache")
            .unwrap_or_else(|| panic!("no cache row in {rows:?}"));
        assert!(row.usable && row.active, "{row:?}");
        assert_eq!(row.id, DEFAULT_MODEL);
        assert!(row.label.contains("Q8"), "{row:?}");
        assert_eq!(PathBuf::from(&row.path), canonical(&snapshot));
    }

    #[test]
    #[serial]
    fn openai_fp16_snapshot_remains_selectable_in_the_hf_cache() {
        let temp = TempDir::new().unwrap();
        let home = default_model_home(temp.path());
        let snapshot = openai_snapshot_in_hub(&home.hub);
        assert!(!snapshot.join("mel_filters.npz").exists());

        let resolved =
            resolve_runtime_whisper_model_path(Some("openai/whisper-large-v3-turbo")).unwrap();
        assert_eq!(canonical(resolved), canonical(&snapshot));
        // Selecting the missing default does not borrow availability from OpenAI FP16.
        assert!(!whisper_model_status_for(Some(DEFAULT_WHISPER_REPO)).available);
        let fp16_status = whisper_model_status_for(Some("openai/whisper-large-v3-turbo"));
        assert!(fp16_status.available);
        assert_eq!(fp16_status.repo, "openai/whisper-large-v3-turbo");
    }

    /// An installation made before the cache became the default: its model
    /// stays ready and a download request fetches nothing.
    #[test]
    #[serial]
    fn mlx_bundle_in_the_models_directory_is_ready_without_a_download() {
        let temp = TempDir::new().unwrap();
        let home = default_model_home(temp.path());
        let installed = home.models.join(DEFAULT_MODEL);
        create_complete_whisper_model(&installed);
        assert!(installed.join("mel_filters.npz").is_file());

        for configured in [None, Some(DEFAULT_MODEL)] {
            let resolved = resolve_runtime_whisper_model_path(configured).unwrap();
            assert_eq!(resolved, canonical(&installed), "{configured:?}");
        }
        let status = whisper_model_status();
        assert!(status.available);
        assert_eq!(status.path.as_deref(), canonical(&installed).to_str());

        // Port 1 answers nothing: reaching the network would fail the call.
        let downloaded =
            download_default_whisper_model_from("http://127.0.0.1:1", |_, _, _| {}, &|| false)
                .unwrap();
        assert_eq!(downloaded, canonical(&installed));
        assert_eq!(fs::read_dir(&home.hub).unwrap().count(), 0);

        let rows = settled_catalog(Some(DEFAULT_MODEL));
        let row = rows.iter().find(|row| row.source == "models_dir").unwrap();
        assert!(row.usable && row.active, "{row:?}");
        assert_eq!(row.id, DEFAULT_MODEL);
    }

    /// A ref and a snapshot that never received its files, as an interrupted
    /// `hf download` leaves them, do not hide the installed model.
    #[test]
    #[serial]
    fn unfinished_default_snapshot_in_the_cache_does_not_hide_the_installed_model() {
        let temp = TempDir::new().unwrap();
        let home = default_model_home(temp.path());
        let installed = home.models.join(DEFAULT_MODEL);
        create_complete_whisper_model(&installed);
        let repo = home
            .hub
            .join("models--LibraxisAI--whisper-large-v3-turbo-mlx-q8");
        let empty = repo.join("snapshots").join(FIXTURE_COMMIT);
        fs::create_dir_all(&empty).unwrap();
        fs::create_dir_all(repo.join("refs")).unwrap();
        fs::write(repo.join("refs").join("main"), FIXTURE_COMMIT).unwrap();

        assert_eq!(
            resolve_runtime_whisper_model_path(Some(DEFAULT_MODEL)).unwrap(),
            canonical(&installed)
        );
        // A tokenizer alone, as older releases cached it from this repository.
        fs::write(
            empty.join("tokenizer.json"),
            fs::read(installed.join("tokenizer.json")).unwrap(),
        )
        .unwrap();
        assert_eq!(
            resolve_runtime_whisper_model_path(Some(DEFAULT_MODEL)).unwrap(),
            canonical(&installed)
        );
        assert!(whisper_model_status().available);

        // Without the installed model the same cache state reads as "not
        // installed", with the guidance, not as a broken path.
        fs::remove_dir_all(&installed).unwrap();
        let error = resolve_runtime_whisper_model_path(Some(DEFAULT_MODEL)).unwrap_err();
        assert!(
            format!("{error:#}").contains("Settings → Dictation"),
            "{error:#}"
        );
        assert!(!whisper_model_status().available);
    }

    #[test]
    #[serial]
    fn hf_cache_wins_when_the_default_model_is_in_both_places() {
        let temp = TempDir::new().unwrap();
        let home = default_model_home(temp.path());
        let installed = home.models.join(DEFAULT_MODEL);
        create_complete_whisper_model(&installed);
        let snapshot = default_mlx_q8_snapshot_in_hub(&home.hub);

        for configured in [None, Some(DEFAULT_MODEL)] {
            let resolved = resolve_runtime_whisper_model_path(configured).unwrap();
            assert_eq!(canonical(resolved), canonical(&snapshot), "{configured:?}");
        }

        let rows = settled_catalog(Some(DEFAULT_MODEL));
        let cached = rows.iter().find(|row| row.source == "hf_cache").unwrap();
        let local = rows.iter().find(|row| row.source == "models_dir").unwrap();
        assert!(cached.usable && cached.active, "{cached:?}");
        assert_eq!(cached.id, DEFAULT_MODEL);
        assert!(local.usable && !local.active, "{local:?}");
        // The additional copy stays selectable: its id names exactly it.
        assert_ne!(local.id, DEFAULT_MODEL);
        assert_eq!(
            resolve_runtime_whisper_model_path(Some(&local.id)).unwrap(),
            canonical(&installed)
        );
    }

    /// The production download against a local stand-in for the endpoint:
    /// the default MLX Q8 model lands in the selected hub and is loaded by the runtime.
    #[test]
    #[serial]
    fn download_puts_the_default_model_in_the_hf_cache_and_the_resolver_finds_it() {
        use crate::hf_hub_download::test_hub::{MockHub, Served};

        let temp = TempDir::new().unwrap();
        let home = default_model_home(temp.path());
        let source = temp.path().join("source");
        fs::create_dir_all(&source).unwrap();
        let donor = temp.path().join("mel_donor");
        create_complete_whisper_model(&donor);
        crate::whisper_weights::affine_tests::write_bundle(&source, 8, 32);
        fs::copy(
            donor.join("mel_filters.npz"),
            source.join("mel_filters.npz"),
        )
        .unwrap();
        let body = |name: &str| fs::read(source.join(name)).unwrap();
        let files = HashMap::from([
            ("config.json", Served::small(1, &body("config.json"))),
            ("tokenizer.json", Served::small(2, &body("tokenizer.json"))),
            (
                "mel_filters.npz",
                Served::small(3, &body("mel_filters.npz")),
            ),
            (
                "weights.safetensors",
                Served::lfs(&body("weights.safetensors")),
            ),
        ]);
        let hub = MockHub::start(FIXTURE_COMMIT, files);
        assert!(!whisper_model_status().available);

        let mlx_profile = WhisperCatalogProfile {
            repo: DEFAULT_WHISPER_REPO,
            label: "MLX Q8 Fixture",
            mel_bins: 80,
            decoder_layers: 1,
            download_bytes: 0,
            files: WHISPER_CATALOG[0].files,
            quantization_bits: Some(8),
        };
        let seen = std::cell::RefCell::new(Vec::new());
        let downloaded = download_catalog_profile_from(
            &hub.endpoint,
            &mlx_profile,
            |file, _, _| {
                if seen.borrow().last().map(String::as_str) != Some(file) {
                    seen.borrow_mut().push(file.to_string());
                }
            },
            &|| false,
        )
        .unwrap();

        let repo = home
            .hub
            .join("models--LibraxisAI--whisper-large-v3-turbo-mlx-q8");
        assert_eq!(downloaded, repo.join("snapshots").join(FIXTURE_COMMIT));
        assert_eq!(
            fs::read_to_string(repo.join("refs").join("main")).unwrap(),
            FIXTURE_COMMIT
        );
        assert_eq!(*seen.borrow(), WHISPER_CATALOG[0].files);
        assert!(
            hub.requests().iter().all(|line| {
                line.contains("/LibraxisAI/whisper-large-v3-turbo-mlx-q8/resolve/")
            }),
            "one repository only: {:?}",
            hub.requests()
        );
        assert_eq!(
            canonical(resolve_runtime_whisper_model_path(Some(DEFAULT_MODEL)).unwrap()),
            canonical(&downloaded)
        );
        let status = whisper_model_status();
        assert!(status.available);
        assert_eq!(status.models_dir, display_with_home_tilde(&home.hub));
        assert_eq!(fs::read_dir(&home.models).unwrap().count(), 0);
    }

    /// A catalog entry with the dimensions of the Transformers test bundle, so a download
    /// of the fixture passes the catalog check under any Transformers repository name.
    fn fixture_profile(repo: &'static str) -> WhisperCatalogProfile {
        WhisperCatalogProfile {
            repo,
            label: "Fixture",
            mel_bins: 80,
            decoder_layers: 1,
            download_bytes: 0,
            files: &CATALOG_WHISPER_FILES,
            quantization_bits: None,
        }
    }

    fn fixture_hub() -> crate::hf_hub_download::test_hub::MockHub {
        use crate::hf_hub_download::test_hub::{MockHub, Served};

        let source = TempDir::new().unwrap();
        crate::whisper_weights::write_transformers_bundle(source.path());
        let body = |name: &str| fs::read(source.path().join(name)).unwrap();
        MockHub::start(
            FIXTURE_COMMIT,
            HashMap::from([
                ("config.json", Served::small(1, &body("config.json"))),
                (
                    "generation_config.json",
                    Served::small(2, br#"{"alignment_heads": [[0, 0]]}"#),
                ),
                ("tokenizer.json", Served::small(3, &body("tokenizer.json"))),
                ("model.safetensors", Served::lfs(&body("model.safetensors"))),
            ]),
        )
    }

    /// The selection decides which model the status describes: a downloaded
    /// catalog model is available although the default was never fetched.
    #[test]
    #[serial]
    fn a_downloaded_catalog_model_is_available_without_the_default() {
        let temp = TempDir::new().unwrap();
        let home = default_model_home(temp.path());
        let hub = fixture_hub();
        let selection = "openai/whisper-large-v3";

        let downloaded = download_catalog_profile_from(
            &hub.endpoint,
            &fixture_profile(selection),
            |_, _, _| {},
            &|| false,
        )
        .unwrap();

        assert_eq!(
            downloaded,
            home.hub
                .join("models--openai--whisper-large-v3")
                .join("snapshots")
                .join(FIXTURE_COMMIT)
        );
        assert!(!whisper_model_status().available);
        let status = whisper_model_status_for(Some(selection));
        assert!(status.available);
        assert_eq!(status.path.map(canonical), Some(canonical(&downloaded)));
        assert_eq!(status.repo, selection);
        assert_eq!(status.model_id, "whisper-large-v3");
        assert_eq!(status.size_hint, "~3.1 GB");
    }

    /// A repository that no longer holds the model its entry describes is
    /// refused before anything is installed.
    #[test]
    #[serial]
    fn a_download_that_differs_from_its_catalog_entry_installs_nothing() {
        let temp = TempDir::new().unwrap();
        let home = default_model_home(temp.path());
        let hub = fixture_hub();
        let selection = "openai/whisper-large-v3";
        let profile = WhisperCatalogProfile {
            decoder_layers: 32,
            ..fixture_profile(selection)
        };

        let error = download_catalog_profile_from(&hub.endpoint, &profile, |_, _, _| {}, &|| false)
            .unwrap_err();

        let message = format!("{error:#}");
        assert!(message.contains("1 decoder layers"), "{message}");
        assert!(!is_whisper_download_cancelled(&error));
        let repo = home.hub.join("models--openai--whisper-large-v3");
        assert!(!repo.join("refs").join("main").exists());
        assert!(!repo.join("snapshots").join(FIXTURE_COMMIT).exists());
        assert!(!whisper_model_status_for(Some(selection)).available);
    }

    /// A stop requested by the user is reported as such, not as a failure.
    #[test]
    #[serial]
    fn cancelled_download_reports_cancellation_and_installs_nothing() {
        use crate::hf_hub_download::test_hub::{MockHub, Served};

        let temp = TempDir::new().unwrap();
        let home = default_model_home(temp.path());
        let hub = MockHub::start(
            FIXTURE_COMMIT,
            HashMap::from([("config.json", Served::small(1, b"{}"))]),
        );

        let error =
            download_default_whisper_model_from(&hub.endpoint, |_, _, _| {}, &|| true).unwrap_err();

        assert!(is_whisper_download_cancelled(&error), "{error:#}");
        assert_eq!(fs::read_dir(&home.hub).unwrap().count(), 0);
        assert!(!whisper_model_status().available);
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

    #[test]
    fn whisper_catalog_profile_matches_case_insensitively() {
        let turbo_q8 = whisper_catalog_profile("libraxisai/WHISPER-large-v3-turbo-mlx-q8").unwrap();
        assert_eq!(turbo_q8.repo, DEFAULT_WHISPER_REPO);
        assert_eq!(turbo_q8.mel_bins, 128);
        assert_eq!(turbo_q8.decoder_layers, 4);
        assert_eq!(turbo_q8.quantization_bits, Some(8));
        assert_eq!(turbo_q8.download_bytes, 913_683_718);
        assert_eq!(turbo_q8.files, &MLX_WHISPER_FILES);

        let lv3_q8 = whisper_catalog_profile("libraxisai/whisper-large-v3-mlx-q8").unwrap();
        assert_eq!(lv3_q8.repo, "LibraxisAI/whisper-large-v3-mlx-q8");
        assert_eq!(lv3_q8.mel_bins, 128);
        assert_eq!(lv3_q8.decoder_layers, 32);
        assert_eq!(lv3_q8.quantization_bits, Some(8));
        assert_eq!(lv3_q8.download_bytes, 1_740_790_320);
        assert_eq!(lv3_q8.files, &MLX_WHISPER_FILES);

        let lv3_q4 =
            whisper_catalog_profile("libraxisai/whisper-large-v3-mlx-gptq-hessian-q4").unwrap();
        assert_eq!(
            lv3_q4.repo,
            "LibraxisAI/whisper-large-v3-mlx-GPTQ-Hessian-q4"
        );
        assert_eq!(lv3_q4.mel_bins, 128);
        assert_eq!(lv3_q4.decoder_layers, 32);
        assert_eq!(lv3_q4.quantization_bits, Some(4));
        assert_eq!(lv3_q4.download_bytes, 973_591_027);
        assert_eq!(lv3_q4.files, &MLX_WHISPER_FILES);

        let fp16_turbo = whisper_catalog_profile("OPENAI/whisper-large-v3-turbo").unwrap();
        assert_eq!(fp16_turbo.repo, "openai/whisper-large-v3-turbo");
        assert_eq!(fp16_turbo.mel_bins, 128);
        assert_eq!(fp16_turbo.decoder_layers, 4);
        assert_eq!(fp16_turbo.quantization_bits, None);
        assert_eq!(fp16_turbo.download_bytes, 1_617_824_864);
        assert_eq!(fp16_turbo.files, &CATALOG_WHISPER_FILES);

        let fp16_v3 = whisper_catalog_profile("OPENAI/whisper-large-v3").unwrap();
        assert_eq!(fp16_v3.repo, "openai/whisper-large-v3");
        assert_eq!(fp16_v3.mel_bins, 128);
        assert_eq!(fp16_v3.decoder_layers, 32);
        assert_eq!(fp16_v3.quantization_bits, None);
        assert_eq!(fp16_v3.download_bytes, 3_087_130_976);
        assert_eq!(fp16_v3.files, &CATALOG_WHISPER_FILES);

        assert!(
            whisper_catalog_profile("LibraxisAI/whisper-large-v3-turbo-mlx-GPTQ-Hessian-q4")
                .is_none()
        );
        assert!(whisper_catalog_profile("openai/whisper-small").is_none());
    }

    #[test]
    #[serial]
    fn curated_whisper_catalog_profiles_are_offered_for_download() {
        let temp = TempDir::new().unwrap();
        let _home = default_model_home(temp.path());

        let rows = settled_catalog(Some(DEFAULT_MODEL));
        let offered: Vec<&WhisperModelOption> =
            rows.iter().filter(|row| row.source == "catalog").collect();
        let ids: Vec<&str> = offered.iter().map(|row| row.id.as_str()).collect();
        assert_eq!(ids.len(), WHISPER_CATALOG.len(), "{rows:?}");
        assert_eq!(
            ids,
            vec![
                DEFAULT_MODEL,
                "LibraxisAI/whisper-large-v3-mlx-q8",
                "LibraxisAI/whisper-large-v3-mlx-GPTQ-Hessian-q4",
                "openai/whisper-large-v3-turbo",
                "openai/whisper-large-v3",
            ]
        );
        for row in &offered {
            assert!(!row.usable && !row.active && row.path.is_empty(), "{row:?}");
        }
    }

    #[test]
    fn whisper_display_label_formats_mlx_and_precision_without_duplication() {
        assert_eq!(
            whisper_display_label("whisper-large-v3-turbo-mlx-GPTQ-Hessian-q4", Some("Q4")),
            "Large v3 Turbo MLX GPTQ Hessian · Q4"
        );
        assert_eq!(
            whisper_display_label("whisper-large-v3-turbo-mlx-q8", Some("Q8")),
            "Large v3 Turbo MLX · Q8"
        );
        assert_eq!(
            whisper_display_label("whisper-large-v3-turbo-pl-bigos-mlx-q8", Some("Q8")),
            "Large v3 Turbo PL Bigos MLX · Q8"
        );
        assert_eq!(
            whisper_display_label("openai/whisper-large-v3-turbo", Some("FP16")),
            "Large v3 Turbo · FP16"
        );
    }

    #[test]
    fn bare_catalog_reference_resolves_to_selectable_option_id_without_masking_refusals() {
        let installed_openai = WhisperModelOption {
            id: "openai/whisper-large-v3-turbo".to_string(),
            label: "Large v3 Turbo · FP16".to_string(),
            path: "/cache/openai-turbo".to_string(),
            source: "hf_cache".to_string(),
            usable: true,
            reason: None,
            active: true,
        };
        let default_alias = WhisperModelOption {
            id: DEFAULT_MODEL.to_string(),
            label: "Large v3 Turbo MLX · Q8".to_string(),
            path: String::new(),
            source: "catalog".to_string(),
            usable: false,
            reason: None,
            active: false,
        };
        let refused_custom = WhisperModelOption {
            id: "/broken/custom-model".to_string(),
            label: "Broken".to_string(),
            path: "/broken/custom-model".to_string(),
            source: "configured_path".to_string(),
            usable: false,
            reason: Some("missing weights".to_string()),
            active: false,
        };
        let options = vec![installed_openai, default_alias, refused_custom];

        assert_eq!(
            canonical_whisper_selection("whisper-large-v3-turbo", &options),
            "openai/whisper-large-v3-turbo"
        );
        assert_eq!(
            canonical_whisper_selection("OPENAI/WHISPER-LARGE-V3-TURBO", &options),
            "openai/whisper-large-v3-turbo"
        );
        assert_eq!(
            canonical_whisper_selection(DEFAULT_MODEL, &options),
            DEFAULT_MODEL
        );
        assert_eq!(
            canonical_whisper_selection("libraxisai/whisper-large-v3-turbo-mlx-q8", &options),
            DEFAULT_MODEL
        );
        assert_eq!(
            canonical_whisper_selection("/broken/custom-model", &options),
            "/broken/custom-model"
        );
    }
}

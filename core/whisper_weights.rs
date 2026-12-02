//! Shared Whisper safetensors validation for runtime and fat-build selection.

use anyhow::{Context, Result, anyhow};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::fs;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

/// Supported weight filenames in deterministic preference order.
pub const SUPPORTED_NAMES: [&str; 2] = ["weights.safetensors", "model.safetensors"];
/// SHA-256 of the pinned official OpenAI mel filterbank.
pub const MEL_FILTERS_SHA256: &str =
    "7450ae70723a5ef9d341e3cee628c7cb0177f36ce42c44b7ed2bf3325f0f6d4c";
/// Byte length of the pinned official OpenAI mel filterbank.
pub const MEL_FILTERS_SIZE_BYTES: u64 = 4_271;
pub(crate) const MAX_WHISPER_CONFIG_BYTES: u64 = 1024 * 1024;
pub(crate) const MAX_WHISPER_TOKENIZER_BYTES: u64 = 16 * 1024 * 1024;
const REQUIRED_TOKENIZER_TOKENS: [&str; 2] = ["<|startoftranscript|>", "<|endoftext|>"];
const OPTIONAL_PROMPT_TOKENS: [&str; 3] = ["<|transcribe|>", "<|notimestamps|>", "<|startofprev|>"];
const MAX_WHISPER_LAYERS: usize = 64;
const MAX_WHISPER_AUDIO_CONTEXT: usize = 1_500;
const MAX_WHISPER_TEXT_CONTEXT: usize = 448;
const MAX_WHISPER_STATE_WIDTH: usize = 1_280;
/// Vocabulary rows a config may declare beyond its tokenizer. Fine-tunes
/// published from Transformers often round `vocab_size` up, leaving a few
/// embedding rows at the top that no token names.
const MAX_UNNAMED_VOCAB_ROWS: usize = 32;
/// The largest published Whisper vocabulary (large-v3) plus the unnamed rows
/// a fine-tune of it may add; without that room the allowance above could
/// never apply to the large-v3 family.
const MAX_WHISPER_VOCAB: usize = 51_866 + MAX_UNNAMED_VOCAB_ROWS;
const WHISPER_TIMESTAMP_STEPS: u32 = 1_500;
const LANG_TOKEN_START: u32 = 50_259;
const LANG_TOKEN_END: u32 = 50_358;
const TRANSFORMERS_ENCODER_POSITIONS: &str = "model.encoder.embed_positions.weight";
const TRANSFORMERS_TIED_PROJECTION: &str = "proj_out.weight";
const FALLBACK_LANGUAGES: [&str; 12] = [
    "en", "pl", "de", "fr", "es", "it", "pt", "nl", "ru", "uk", "cs", "sk",
];
/// How a Whisper bundle names its config keys and tensors on disk.
///
/// The runtime model is the same for both; only the reading differs. The
/// layout is decided once, from `config.json`, and the weights must agree.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum WhisperLayout {
    /// OpenAI's original names as MLX conversions keep them (`n_mels`,
    /// `encoder.blocks.0.attn.query.weight`), with an `alignment_heads`
    /// tensor beside the weights. `mel_filters.npz` is optional: a bundle
    /// that ships it must ship the pinned official file.
    Mlx,
    /// Hugging Face Transformers names (`num_mel_bins`,
    /// `model.encoder.layers.0.self_attn.q_proj.weight`): what
    /// `openai/whisper-*` and fine-tunes publish. The mel filterbank is not
    /// part of such a repository, and alignment heads live in
    /// `generation_config.json`.
    Transformers,
}

/// MLX affine quantization declared by an MLX bundle's `config.json`
/// (`"quantization": {"bits": 4|8, "group_size": 32|64|128}`).
///
/// A packed weight row holds `32 / bits` codes per `u32`, least significant
/// first; each run of `group_size` input columns shares one `scales` and one
/// `biases` entry, and the weight is `scale * code + bias`. The runtime keeps
/// the packed words on the device and decodes them inside its matmul kernels.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct AffineQuantization {
    pub bits: usize,
    pub group_size: usize,
}

impl AffineQuantization {
    const SUPPORTED_BITS: [usize; 2] = [4, 8];
    const SUPPORTED_GROUP_SIZES: [usize; 3] = [32, 64, 128];

    /// Shapes `(weight, scales/biases)` of a packed `[rows, columns]` weight.
    fn packed_shapes(self, rows: usize, columns: usize) -> Option<(Vec<usize>, Vec<usize>)> {
        let packed_bits = columns.checked_mul(self.bits)?;
        if !packed_bits.is_multiple_of(32) || !columns.is_multiple_of(self.group_size) {
            return None;
        }
        Some((
            vec![rows, packed_bits / 32],
            vec![rows, columns / self.group_size],
        ))
    }
}

/// Whisper architecture shared by validation, disk loading, and embedding.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct WhisperArchitecture {
    pub layout: WhisperLayout,
    /// `Some` for an MLX bundle whose projections are affine packed.
    pub quantization: Option<AffineQuantization>,
    pub n_mels: usize,
    pub n_audio_ctx: usize,
    pub n_audio_state: usize,
    pub n_audio_head: usize,
    pub n_audio_layer: usize,
    pub n_vocab: usize,
    pub n_text_ctx: usize,
    pub n_text_state: usize,
    pub n_text_head: usize,
    pub n_text_layer: usize,
}

/// Validate every artifact required by runtime and embedded Whisper loaders.
///
/// A bundle that validated is remembered with the identity of every file in
/// its directory. Validation parses the tokenizer and hashes a shipped mel
/// filterbank, about a quarter of a second, and Settings asks on every page
/// change. Any added, removed, rewritten or replaced file changes that
/// identity, so the next call validates again; failures are never remembered.
pub fn validate_whisper_model_bundle(path: &Path) -> Result<()> {
    let identity = bundle_identity(path);
    if let Some(identity) = &identity
        && validated_bundles().get(path) == Some(identity)
    {
        return Ok(());
    }
    validate_whisper_model_bundle_uncached(path)?;
    // Taken before validation: a file changed meanwhile misses next time.
    if let Some(identity) = identity {
        validated_bundles().insert(path.to_path_buf(), identity);
    }
    Ok(())
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct BundleFileIdentity {
    name: std::ffi::OsString,
    len: u64,
    modified: std::time::SystemTime,
    inode: u64,
}

type ValidatedBundles = BTreeMap<PathBuf, Vec<BundleFileIdentity>>;

static VALIDATED_BUNDLES: std::sync::Mutex<ValidatedBundles> =
    std::sync::Mutex::new(BTreeMap::new());

fn validated_bundles() -> std::sync::MutexGuard<'static, ValidatedBundles> {
    VALIDATED_BUNDLES
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// Name, length, modification time and inode of each regular file directly in
/// the bundle, symlinks followed (Hugging Face snapshots link into blobs).
/// `None` when any of it cannot be read; such a bundle is never remembered.
fn bundle_identity(path: &Path) -> Option<Vec<BundleFileIdentity>> {
    use std::os::unix::fs::MetadataExt;
    let mut files = Vec::new();
    // nosemgrep: rust.actix.path-traversal.tainted-path.tainted-path -- Read-only listing of the same local model directory the validator below opens.
    for entry in fs::read_dir(path).ok()? {
        let entry = entry.ok()?;
        // nosemgrep: rust.actix.path-traversal.tainted-path.tainted-path -- Metadata of an entry returned by read_dir of that directory.

        let metadata = fs::metadata(entry.path()).ok()?;
        if !metadata.is_file() {
            continue;
        }
        files.push(BundleFileIdentity {
            name: entry.file_name(),
            len: metadata.len(),
            modified: metadata.modified().ok()?,
            inode: metadata.ino(),
        });
    }
    files.sort_by(|left, right| left.name.cmp(&right.name));
    Some(files)
}

fn validate_whisper_model_bundle_uncached(path: &Path) -> Result<()> {
    let architecture = load_whisper_architecture(&path.join("config.json"))?;
    validate_whisper_tokenizer_for_architecture(&path.join("tokenizer.json"), architecture)?;
    match architecture.layout {
        WhisperLayout::Mlx => verify_shipped_mel_filters(path)?,
        WhisperLayout::Transformers => {
            load_transformers_alignment_heads(path, architecture)?;
        }
    }
    resolve_compatible_whisper_weights_path(path, architecture).map(|_| ())
}

/// Check the `mel_filters.npz` of an MLX bundle when the bundle ships one.
///
/// The official file holds both the 80-bin and the 128-bin filterbank, so one
/// checksum covers every supported `n_mels`. Many MLX conversions leave the
/// file out; the runtime then reads [`pinned_mel_filters`], exactly as it does
/// for a Transformers bundle. A file that is present and is not the pinned one
/// is refused: a different filterbank changes what the encoder hears.
fn verify_shipped_mel_filters(bundle: &Path) -> Result<()> {
    match verify_mel_filters(&bundle.join("mel_filters.npz")) {
        Err(error) if is_missing_file(&error) => Ok(()),
        verdict => verdict,
    }
}

fn is_missing_file(error: &anyhow::Error) -> bool {
    error.chain().any(|cause| {
        cause
            .downcast_ref::<std::io::Error>()
            .is_some_and(|io| io.kind() == std::io::ErrorKind::NotFound)
    })
}

/// The pinned official OpenAI mel filterbank, the one every engine load reads.
///
/// It holds `mel_80` and `mel_128`. A Transformers repository carries no
/// `mel_filters.npz` and an MLX bundle may omit it; a bundle that ships the
/// file must ship these bytes (see [`MEL_FILTERS_SHA256`]), so the binary
/// holds the single copy.
pub(crate) fn pinned_mel_filters() -> Result<Vec<u8>> {
    let digits: String = include_str!("../tests/fixtures/whisper_mel_filters.npz.hex")
        .chars()
        .filter(|ch| !ch.is_whitespace())
        .collect();
    let bytes = hex::decode(digits).context("decode the pinned Whisper mel filterbank")?;
    let actual = hex::encode(Sha256::digest(&bytes));
    if bytes.len() as u64 != MEL_FILTERS_SIZE_BYTES || actual != MEL_FILTERS_SHA256 {
        return Err(anyhow!(
            "the pinned Whisper mel filterbank does not match its checksum"
        ));
    }
    Ok(bytes)
}

/// Read `(layer, head)` alignment pairs from a Transformers bundle's
/// `generation_config.json`.
///
/// A repository without the file, or without the key, has no alignment heads:
/// that is common for fine-tunes and yields an empty list, never invented
/// heads. A list that is present must be well formed and inside the decoder.
pub(crate) fn load_transformers_alignment_heads(
    path: &Path,
    architecture: WhisperArchitecture,
) -> Result<Vec<(usize, usize)>> {
    let file = path.join("generation_config.json");
    if !file.is_file() {
        return Ok(Vec::new());
    }
    let bytes = read_bounded_metadata_file(&file, MAX_WHISPER_CONFIG_BYTES, "generation config")?;
    parse_transformers_alignment_heads(&bytes, &file.display().to_string(), architecture)
}

/// The same reading from bytes already in memory (the embedded payload).
/// `source` names them in errors. No bytes means no generation config.
pub(crate) fn parse_transformers_alignment_heads(
    bytes: &[u8],
    source: &str,
    architecture: WhisperArchitecture,
) -> Result<Vec<(usize, usize)>> {
    if bytes.is_empty() {
        return Ok(Vec::new());
    }
    let config: serde_json::Value = serde_json::from_slice(bytes)
        .with_context(|| format!("parse Whisper generation config {source}"))?;
    let Some(value) = config
        .get("alignment_heads")
        .filter(|value| !value.is_null())
    else {
        return Ok(Vec::new());
    };
    let malformed = || {
        anyhow!(
            "Whisper generation config {source} requires alignment_heads to be a list of [layer, head] pairs"
        )
    };
    let pairs = value.as_array().ok_or_else(malformed)?;
    let mut heads = Vec::with_capacity(pairs.len());
    for pair in pairs {
        let pair = pair
            .as_array()
            .filter(|pair| pair.len() == 2)
            .ok_or_else(malformed)?;
        let index = |value: &serde_json::Value| {
            value
                .as_u64()
                .and_then(|value| usize::try_from(value).ok())
                .ok_or_else(malformed)
        };
        let (layer, head) = (index(&pair[0])?, index(&pair[1])?);
        if layer >= architecture.n_text_layer || head >= architecture.n_text_head {
            return Err(anyhow!(
                "Whisper generation config {source} names alignment head ({layer}, {head}) outside the decoder ({} layers x {} heads)",
                architecture.n_text_layer,
                architecture.n_text_head
            ));
        }
        heads.push((layer, head));
    }
    Ok(heads)
}

/// Parse the tokenizer and require the control tokens used by every decode.
pub(crate) fn validate_whisper_tokenizer(path: &Path) -> Result<()> {
    let tokenizer = load_bounded_whisper_tokenizer(path)?;
    for token in REQUIRED_TOKENIZER_TOKENS {
        if tokenizer.token_to_id(token).is_none() {
            return Err(anyhow!(
                "Whisper tokenizer {} is missing required token {token}",
                path.display()
            ));
        }
    }
    Ok(())
}

pub(crate) fn validate_whisper_tokenizer_for_architecture(
    path: &Path,
    architecture: WhisperArchitecture,
) -> Result<()> {
    load_validated_whisper_tokenizer_for_architecture(path, architecture).map(|_| ())
}

pub(crate) fn load_validated_whisper_tokenizer_for_architecture(
    path: &Path,
    architecture: WhisperArchitecture,
) -> Result<tokenizers::Tokenizer> {
    let tokenizer = load_bounded_whisper_tokenizer(path)?;
    validated_timestamp_token_range(&tokenizer, architecture.n_vocab)
        .with_context(|| format!("validate Whisper timestamp tokens in {}", path.display()))?;
    for token in REQUIRED_TOKENIZER_TOKENS {
        let id = tokenizer.token_to_id(token).ok_or_else(|| {
            anyhow!(
                "Whisper tokenizer {} is missing required token {token}",
                path.display()
            )
        })?;
        if id as usize >= architecture.n_vocab {
            return Err(anyhow!(
                "Whisper tokenizer {} required token {token} has id {id} outside configured vocabulary 0..{}",
                path.display(),
                architecture.n_vocab
            ));
        }
    }
    for token in OPTIONAL_PROMPT_TOKENS {
        if let Some(id) = tokenizer.token_to_id(token)
            && id as usize >= architecture.n_vocab
        {
            return Err(anyhow!(
                "Whisper tokenizer {} prompt token {token} has id {id} outside configured vocabulary 0..{}",
                path.display(),
                architecture.n_vocab
            ));
        }
    }
    let vocab = tokenizer.get_vocab(true);
    if let Some((token, id)) = vocab.iter().find(|(token, id)| {
        parse_language_token(token).is_some() && (**id as usize) >= architecture.n_vocab
    }) {
        return Err(anyhow!(
            "Whisper tokenizer {} language token {token} has id {id} outside configured vocabulary 0..{}",
            path.display(),
            architecture.n_vocab
        ));
    }
    if let Some((token, id)) = vocab
        .iter()
        .find(|(_, id)| (**id as usize) >= architecture.n_vocab)
    {
        return Err(anyhow!(
            "Whisper tokenizer {} token {token} has id {id} outside configured vocabulary 0..{}",
            path.display(),
            architecture.n_vocab
        ));
    }
    // Every id is inside the configured vocabulary (checked above). The ids
    // must form one block from zero, and the config may declare at most
    // `MAX_UNNAMED_VOCAB_ROWS` rows above it; the decoder never samples those.
    let covered: HashSet<u32> = vocab.values().copied().collect();
    let contiguous = covered
        .iter()
        .max()
        .is_some_and(|highest| *highest as usize + 1 == covered.len());
    let unnamed_rows = architecture.n_vocab.saturating_sub(covered.len());
    if !contiguous || unnamed_rows > MAX_UNNAMED_VOCAB_ROWS {
        return Err(anyhow!(
            "Whisper tokenizer {} does not cover configured vocabulary 0..{}",
            path.display(),
            architecture.n_vocab
        ));
    }
    if language_token_candidates(&tokenizer, architecture.n_vocab).is_empty() {
        return Err(anyhow!(
            "Whisper tokenizer {} has no runtime-discoverable language token required for automatic detection",
            path.display()
        ));
    }
    Ok(tokenizer)
}

fn load_bounded_whisper_tokenizer(path: &Path) -> Result<tokenizers::Tokenizer> {
    let bytes = read_bounded_metadata_file(path, MAX_WHISPER_TOKENIZER_BYTES, "tokenizer")?;
    tokenizers::Tokenizer::from_bytes(bytes)
        .map_err(|err| anyhow!("invalid Whisper tokenizer {}: {err}", path.display()))
}

/// Resolve and validate the optional 20 ms timestamp-token block.
pub(crate) fn validated_timestamp_token_range(
    tokenizer: &tokenizers::Tokenizer,
    n_vocab: usize,
) -> Result<Option<(u32, u32)>> {
    let begin = tokenizer.token_to_id("<|0.00|>");
    let end = tokenizer.token_to_id("<|30.00|>");
    let (begin, end) = match (begin, end) {
        (None, None) => return Ok(None),
        (Some(_), None) | (None, Some(_)) => {
            return Err(anyhow!("incomplete Whisper timestamp token range"));
        }
        (Some(begin), Some(end)) => (begin, end),
    };
    if begin.checked_add(WHISPER_TIMESTAMP_STEPS) != Some(end) {
        return Err(anyhow!(
            "invalid Whisper timestamp token span: begin={begin}, end={end}, expected delta={WHISPER_TIMESTAMP_STEPS}"
        ));
    }
    if end as usize >= n_vocab {
        return Err(anyhow!(
            "Whisper timestamp endpoint id {end} is outside configured vocabulary 0..{n_vocab}"
        ));
    }
    for step in 0..=WHISPER_TIMESTAMP_STEPS {
        let hundredths = step * 2;
        let expected = format!("<|{}.{:02}|>", hundredths / 100, hundredths % 100);
        let id = begin + step;
        if tokenizer.id_to_token(id).as_deref() != Some(expected.as_str()) {
            return Err(anyhow!(
                "Whisper timestamp token id {id} must be {expected}"
            ));
        }
    }
    Ok(Some((begin, end)))
}

pub(crate) fn language_token_candidates(
    tokenizer: &tokenizers::Tokenizer,
    vocab_size: usize,
) -> Vec<(u32, String)> {
    let mut out = Vec::new();
    for id in LANG_TOKEN_START..=LANG_TOKEN_END {
        if id as usize >= vocab_size {
            break;
        }
        if let Some(token) = tokenizer.id_to_token(id)
            && let Some(language) = parse_language_token(&token)
        {
            out.push((id, language.to_string()));
        }
    }
    if !out.is_empty() {
        return out;
    }
    for language in FALLBACK_LANGUAGES {
        let token = format!("<|{language}|>");
        if let Some(id) = tokenizer.token_to_id(&token)
            && (id as usize) < vocab_size
        {
            out.push((id, language.to_string()));
        }
    }
    out
}

fn parse_language_token(token: &str) -> Option<&str> {
    let inner = token.strip_prefix("<|")?.strip_suffix("|>")?;
    ((2..=3).contains(&inner.len()) && inner.chars().all(|ch| ch.is_ascii_alphabetic()))
        .then_some(inner)
}

/// Validate the config schema. MLX affine quantization is admitted; every
/// other declared quantization mode is refused.
pub(crate) fn validate_whisper_config(path: &Path) -> Result<()> {
    load_whisper_architecture(path).map(|_| ())
}

pub(crate) fn load_whisper_architecture(path: &Path) -> Result<WhisperArchitecture> {
    let bytes = read_bounded_metadata_file(path, MAX_WHISPER_CONFIG_BYTES, "config")?;
    let raw = std::str::from_utf8(&bytes)
        .with_context(|| format!("Whisper config {} is not UTF-8", path.display()))?;
    parse_whisper_config(raw, &path.display().to_string())
}

pub(crate) fn read_bounded_metadata_file(
    path: &Path,
    max_bytes: u64,
    label: &str,
) -> Result<Vec<u8>> {
    let mut file = {
        // nosemgrep: rust.actix.path-traversal.tainted-path.tainted-path -- Read-only validation of an operator-selected local model artifact or internally resolved cache child.
        fs::File::open(path)
    }
    .with_context(|| format!("open Whisper {label} {}", path.display()))?;
    let metadata = file
        .metadata()
        .with_context(|| format!("inspect Whisper {label} {}", path.display()))?;
    if !metadata.is_file() {
        return Err(anyhow!(
            "Whisper {label} {} is not a regular file",
            path.display()
        ));
    }
    if metadata.len() > max_bytes {
        return Err(anyhow!(
            "Whisper {label} {} size {} exceeds the {max_bytes}-byte limit",
            path.display(),
            metadata.len()
        ));
    }

    let mut bytes = Vec::with_capacity(metadata.len() as usize);
    (&mut file)
        .take(max_bytes + 1)
        .read_to_end(&mut bytes)
        .with_context(|| format!("read Whisper {label} {}", path.display()))?;
    if bytes.len() as u64 > max_bytes {
        return Err(anyhow!(
            "Whisper {label} {} grew beyond the {max_bytes}-byte limit while reading",
            path.display()
        ));
    }
    Ok(bytes)
}

/// Parse and validate the MLX architecture consumed by Candle's Whisper loader.
pub(crate) fn parse_whisper_config(raw: &str, source: &str) -> Result<WhisperArchitecture> {
    let config: serde_json::Value =
        serde_json::from_str(raw).with_context(|| format!("parse Whisper config {source}"))?;
    if !config.is_object() {
        return Err(anyhow!("Whisper config must be a JSON object: {source}"));
    }
    // A Transformers config names the same ten dimensions differently and
    // has one width for both towers.
    let layout = if config.get("n_mels").is_none() && config.get("num_mel_bins").is_some() {
        WhisperLayout::Transformers
    } else {
        WhisperLayout::Mlx
    };
    let quantization = parse_affine_quantization(&config, layout, source)?;
    let dimension = |mlx: &str, transformers: &str| -> Result<usize> {
        let name = match layout {
            WhisperLayout::Mlx => mlx,
            WhisperLayout::Transformers => transformers,
        };
        let value = config
            .get(name)
            .and_then(serde_json::Value::as_u64)
            .and_then(|value| usize::try_from(value).ok())
            .filter(|value| *value > 0)
            .ok_or_else(|| anyhow!("Whisper config {source} requires a positive integer {name}"))?;
        Ok(value)
    };
    let architecture = WhisperArchitecture {
        layout,
        quantization,
        n_mels: dimension("n_mels", "num_mel_bins")?,
        n_audio_ctx: dimension("n_audio_ctx", "max_source_positions")?,
        n_audio_state: dimension("n_audio_state", "d_model")?,
        n_audio_head: dimension("n_audio_head", "encoder_attention_heads")?,
        n_audio_layer: dimension("n_audio_layer", "encoder_layers")?,
        n_vocab: dimension("n_vocab", "vocab_size")?,
        n_text_ctx: dimension("n_text_ctx", "max_target_positions")?,
        n_text_state: dimension("n_text_state", "d_model")?,
        n_text_head: dimension("n_text_head", "decoder_attention_heads")?,
        n_text_layer: dimension("n_text_layer", "decoder_layers")?,
    };
    if architecture.n_vocab > u32::MAX as usize {
        return Err(anyhow!(
            "Whisper config {source} requires n_vocab to fit tokenizer u32 IDs"
        ));
    }
    if architecture.n_vocab > MAX_WHISPER_VOCAB {
        return Err(anyhow!(
            "Whisper config {source} exceeds the supported Whisper vocabulary of {MAX_WHISPER_VOCAB} tokens"
        ));
    }
    if architecture.n_audio_layer > MAX_WHISPER_LAYERS
        || architecture.n_text_layer > MAX_WHISPER_LAYERS
    {
        return Err(anyhow!(
            "Whisper config {source} exceeds the resource limit of {MAX_WHISPER_LAYERS} encoder or decoder layers"
        ));
    }
    if !(5..=MAX_WHISPER_TEXT_CONTEXT).contains(&architecture.n_text_ctx) {
        return Err(anyhow!(
            "Whisper config {source} requires n_text_ctx in 5..={MAX_WHISPER_TEXT_CONTEXT} for the supported decoder context"
        ));
    }
    if !matches!(architecture.n_mels, 80 | 128) {
        return Err(anyhow!(
            "Whisper config {source} requires n_mels to be 80 or 128"
        ));
    }
    if architecture.n_audio_ctx != MAX_WHISPER_AUDIO_CONTEXT {
        return Err(anyhow!(
            "Whisper config {source} requires n_audio_ctx={MAX_WHISPER_AUDIO_CONTEXT} for the supported 30-second runtime window"
        ));
    }
    if architecture.n_audio_state != architecture.n_text_state {
        return Err(anyhow!(
            "Whisper config {source} requires n_audio_state to equal n_text_state"
        ));
    }
    if architecture.n_audio_state > MAX_WHISPER_STATE_WIDTH {
        return Err(anyhow!(
            "Whisper config {source} exceeds the supported Whisper state width of {MAX_WHISPER_STATE_WIDTH}"
        ));
    }
    if architecture.n_audio_state < 4 || !architecture.n_audio_state.is_multiple_of(2) {
        return Err(anyhow!(
            "Whisper config {source} requires an even n_audio_state of at least 4"
        ));
    }
    if !architecture
        .n_audio_state
        .is_multiple_of(architecture.n_audio_head)
    {
        return Err(anyhow!(
            "Whisper config {source} requires n_audio_state divisible by n_audio_head"
        ));
    }
    if !architecture
        .n_text_state
        .is_multiple_of(architecture.n_text_head)
    {
        return Err(anyhow!(
            "Whisper config {source} requires n_text_state divisible by n_text_head"
        ));
    }
    if let Some(quantization) = architecture.quantization
        && !architecture
            .n_audio_state
            .is_multiple_of(quantization.group_size)
    {
        return Err(anyhow!(
            "Whisper config {source} requires n_audio_state divisible by the affine group_size {}",
            quantization.group_size
        ));
    }
    Ok(architecture)
}

/// Read the quantization a config declares.
///
/// Only an MLX bundle may declare one, and only MLX affine with `bits` 4 or 8
/// and `group_size` 32, 64 or 128 (`mode` absent or `"affine"`). A mirrored
/// `quantization_config` must repeat the `quantization` block exactly.
/// Transformers quantization configs, per-layer recipes and every other mode
/// are refused as unsupported.
fn parse_affine_quantization(
    config: &serde_json::Value,
    layout: WhisperLayout,
    source: &str,
) -> Result<Option<AffineQuantization>> {
    let declared = |key: &str| config.get(key).filter(|value| !value.is_null());
    let quantization = declared("quantization");
    let mirrored = declared("quantization_config");
    if quantization.is_none() && mirrored.is_none() {
        return Ok(None);
    }
    let unsupported = |reason: &str| {
        anyhow!("quantized Whisper config is unsupported")
            .context(format!("Whisper config {source}: {reason}"))
    };
    if layout == WhisperLayout::Transformers {
        return Err(unsupported(
            "only MLX bundles carry MLX affine quantization",
        ));
    }
    let Some(quantization) = quantization else {
        return Err(unsupported(
            "quantization_config without an MLX quantization block",
        ));
    };
    if mirrored.is_some_and(|mirrored| mirrored != quantization) {
        return Err(unsupported("quantization and quantization_config disagree"));
    }
    let Some(fields) = quantization.as_object() else {
        return Err(unsupported("quantization must be an object"));
    };
    if fields
        .keys()
        .any(|key| !matches!(key.as_str(), "bits" | "group_size" | "mode"))
    {
        return Err(unsupported(
            "quantization may only name bits, group_size and mode (per-layer recipes are not supported)",
        ));
    }
    if fields
        .get("mode")
        .is_some_and(|mode| mode.as_str() != Some("affine"))
    {
        return Err(unsupported(
            "only the MLX affine quantization mode is supported",
        ));
    }
    let integer = |key: &str| {
        fields
            .get(key)
            .and_then(serde_json::Value::as_u64)
            .and_then(|value| usize::try_from(value).ok())
    };
    let bits = integer("bits")
        .filter(|bits| AffineQuantization::SUPPORTED_BITS.contains(bits))
        .ok_or_else(|| unsupported("bits must be 4 or 8"))?;
    let group_size = integer("group_size")
        .filter(|size| AffineQuantization::SUPPORTED_GROUP_SIZES.contains(size))
        .ok_or_else(|| unsupported("group_size must be 32, 64 or 128"))?;
    Ok(Some(AffineQuantization { bits, group_size }))
}

/// Verify the pinned mel filterbank used by Whisper.
pub(crate) fn verify_mel_filters(path: &Path) -> Result<()> {
    let mut file = {
        // nosemgrep: rust.actix.path-traversal.tainted-path.tainted-path -- Read-only checksum of an operator-selected local model artifact or internally resolved download destination.
        fs::File::open(path)
    }
    .with_context(|| format!("open {} for checksum", path.display()))?;
    let metadata_len = file
        .metadata()
        .with_context(|| format!("stat {} for checksum", path.display()))?
        .len();
    if metadata_len != MEL_FILTERS_SIZE_BYTES {
        return Err(anyhow!(
            "size mismatch for {}: expected {} bytes, got {}",
            path.display(),
            MEL_FILTERS_SIZE_BYTES,
            metadata_len
        ));
    }

    let mut hasher = Sha256::new();
    let mut total = 0_u64;
    let mut buffer = [0_u8; 8 * 1024];
    let mut bounded = (&mut file).take(MEL_FILTERS_SIZE_BYTES + 1);
    loop {
        let read = bounded
            .read(&mut buffer)
            .with_context(|| format!("read {} for checksum", path.display()))?;
        if read == 0 {
            break;
        }
        total += read as u64;
        hasher.update(&buffer[..read]);
    }
    if total != MEL_FILTERS_SIZE_BYTES {
        return Err(anyhow!(
            "size changed while reading {}: expected {} bytes, got {}",
            path.display(),
            MEL_FILTERS_SIZE_BYTES,
            total
        ));
    }

    let actual = hex::encode(hasher.finalize());
    if actual != MEL_FILTERS_SHA256 {
        return Err(anyhow!(
            "SHA-256 mismatch for {}: expected {}, got {}",
            path.display(),
            MEL_FILTERS_SHA256,
            actual
        ));
    }
    Ok(())
}

/// Resolve the first structurally valid supported weight file.
#[cfg(test)]
pub fn resolve_valid_whisper_weights_path(path: &Path) -> Result<PathBuf> {
    let mut failures = Vec::new();
    for name in SUPPORTED_NAMES {
        let candidate = path.join(name);
        if !candidate.is_file() {
            continue;
        }
        match validate_safetensors_file(&candidate) {
            Ok(()) => return Ok(candidate),
            Err(err) => failures.push(format!("{name}: {err:#}")),
        }
    }

    if failures.is_empty() {
        Err(anyhow!(
            "Whisper weights are missing from {}",
            path.display()
        ))
    } else {
        Err(anyhow!(
            "no valid Whisper weights in {} ({})",
            path.display(),
            failures.join("; ")
        ))
    }
}

/// Resolve the first supported weight file matching the configured architecture.
pub(crate) fn resolve_compatible_whisper_weights_path(
    path: &Path,
    architecture: WhisperArchitecture,
) -> Result<PathBuf> {
    let mut failures = Vec::new();
    for name in SUPPORTED_NAMES {
        let candidate = path.join(name);
        if !candidate.is_file() {
            continue;
        }
        match validate_whisper_weights_for_architecture(&candidate, architecture) {
            Ok(()) => return Ok(candidate),
            Err(err) => failures.push(format!("{name}: {err:#}")),
        }
    }
    if failures.is_empty() {
        Err(anyhow!(
            "Whisper weights are missing from {}",
            path.display()
        ))
    } else {
        Err(anyhow!(
            "no architecture-compatible Whisper weights in {} ({})",
            path.display(),
            failures.join("; ")
        ))
    }
}

/// Validate the complete safetensors structure without loading tensor data.
pub(crate) fn validate_safetensors_file(path: &Path) -> Result<()> {
    read_validated_tensor_header(path).map(|_| ())
}

/// Shape and safetensors dtype of every tensor in a weights file.
struct TensorHeader {
    shapes: BTreeMap<String, Vec<usize>>,
    dtypes: BTreeMap<String, String>,
}

/// Parse and structurally verify a safetensors header: element sizes, byte
/// ranges, contiguity and file length. Which dtype a tensor may have is
/// decided per role by the architecture checks.
fn read_validated_tensor_header(path: &Path) -> Result<TensorHeader> {
    const MAX_HEADER_BYTES: u64 = 16 * 1024 * 1024;
    // nosemgrep: rust.actix.path-traversal.tainted-path.tainted-path -- Read-only model inspection. `path` is an operator-selected local model file or an internally resolved bundle/cache child; no network/request path component reaches it.
    let mut file = fs::File::open(path).with_context(|| format!("open {}", path.display()))?;
    let mut len_bytes = [0_u8; 8];
    file.read_exact(&mut len_bytes)
        .with_context(|| format!("read safetensors header length from {}", path.display()))?;
    let header_len = u64::from_le_bytes(len_bytes);
    if header_len == 0 || header_len > MAX_HEADER_BYTES {
        return Err(anyhow!(
            "invalid safetensors header length in {}",
            path.display()
        ));
    }
    let mut header = vec![0_u8; header_len as usize];
    file.seek(SeekFrom::Start(8))?;
    file.read_exact(&mut header)
        .with_context(|| format!("read safetensors header from {}", path.display()))?;
    let metadata: serde_json::Value = serde_json::from_slice(&header)
        .with_context(|| format!("parse safetensors header from {}", path.display()))?;
    let Some(tensors) = metadata.as_object() else {
        return Err(anyhow!(
            "safetensors header is not an object: {}",
            path.display()
        ));
    };

    if let Some(metadata) = tensors.get("__metadata__") {
        let valid = metadata.is_null()
            || metadata
                .as_object()
                .is_some_and(|entries| entries.values().all(serde_json::Value::is_string));
        if !valid {
            return Err(anyhow!(
                "invalid safetensors __metadata__ in {}",
                path.display()
            ));
        }
    }

    let file_len = file.metadata()?.len();
    let data_start = 8_u64
        .checked_add(header_len)
        .ok_or_else(|| anyhow!("safetensors header offset overflow"))?;
    let data_len = file_len
        .checked_sub(data_start)
        .ok_or_else(|| anyhow!("truncated safetensors file: {}", path.display()))?;
    let mut ranges = Vec::new();
    let mut tensor_shapes = BTreeMap::new();
    let mut tensor_dtypes = BTreeMap::new();

    for (name, tensor) in tensors.iter().filter(|(name, _)| *name != "__metadata__") {
        let tensor = tensor
            .as_object()
            .ok_or_else(|| anyhow!("invalid tensor entry {name}"))?;
        let dtype = tensor
            .get("dtype")
            .and_then(serde_json::Value::as_str)
            .ok_or_else(|| anyhow!("tensor {name} has no dtype"))?;
        let bytes_per_element = match (name.as_str(), dtype) {
            ("alignment_heads", "I64") => 8_u64,
            ("alignment_heads", _) => {
                return Err(anyhow!(
                    "unsupported Whisper tensor dtype {dtype} for {name}"
                ));
            }
            (_, "F16" | "BF16") => 2_u64,
            (_, "F32" | "U32") => 4_u64,
            _ => {
                return Err(anyhow!(
                    "unsupported Whisper tensor dtype {dtype} for {name}"
                ));
            }
        };

        let shape = tensor
            .get("shape")
            .and_then(serde_json::Value::as_array)
            .ok_or_else(|| anyhow!("tensor {name} has no shape"))?;
        let dimensions = shape
            .iter()
            .map(|dim| {
                dim.as_u64()
                    .and_then(|value| usize::try_from(value).ok())
                    .ok_or_else(|| anyhow!("tensor {name} has an invalid shape"))
            })
            .collect::<Result<Vec<_>>>()?;
        let element_count = dimensions.iter().try_fold(1_u64, |count, dim| {
            count
                .checked_mul(*dim as u64)
                .ok_or_else(|| anyhow!("tensor {name} shape overflows"))
        })?;
        if element_count == 0 {
            return Err(anyhow!("tensor {name} has an empty shape"));
        }
        let expected_bytes = element_count
            .checked_mul(bytes_per_element)
            .ok_or_else(|| anyhow!("tensor {name} byte size overflows"))?;

        let offsets = tensor
            .get("data_offsets")
            .and_then(serde_json::Value::as_array)
            .filter(|offsets| offsets.len() == 2)
            .ok_or_else(|| anyhow!("tensor {name} has invalid data_offsets"))?;
        let start = offsets[0]
            .as_u64()
            .ok_or_else(|| anyhow!("tensor {name} has invalid start offset"))?;
        let end = offsets[1]
            .as_u64()
            .ok_or_else(|| anyhow!("tensor {name} has invalid end offset"))?;
        if end.checked_sub(start) != Some(expected_bytes) {
            return Err(anyhow!(
                "tensor {name} byte range does not match its shape/dtype"
            ));
        }
        ranges.push((start, end, name));
        tensor_shapes.insert(name.clone(), dimensions);
        tensor_dtypes.insert(name.clone(), dtype.to_string());
    }

    if ranges.is_empty() {
        return Err(anyhow!(
            "safetensors file contains no tensors: {}",
            path.display()
        ));
    }
    ranges.sort_by_key(|(start, _, _)| *start);
    let mut cursor = 0_u64;
    for (start, end, name) in ranges {
        if start != cursor {
            return Err(anyhow!("tensor {name} has a non-contiguous data offset"));
        }
        cursor = end;
    }
    if cursor != data_len {
        return Err(anyhow!(
            "safetensors data length mismatch in {}: header covers {cursor}, file has {data_len}",
            path.display()
        ));
    }
    Ok(TensorHeader {
        shapes: tensor_shapes,
        dtypes: tensor_dtypes,
    })
}

fn validate_whisper_weights_for_architecture(
    path: &Path,
    architecture: WhisperArchitecture,
) -> Result<()> {
    let header = read_validated_tensor_header(path)?;
    if architecture.quantization.is_none() {
        refuse_undeclared_quantized_tensors(&header)?;
    }
    validate_mapped_tensor_name_uniqueness(header.shapes.keys().map(String::as_str))?;
    validate_whisper_tensor_shapes(&header.shapes, architecture)
        .and_then(|()| validate_whisper_tensor_dtypes(&header, architecture))
        .with_context(|| format!("validate Whisper tensor schema in {}", path.display()))
}

/// A config without a quantization block admits only float weights: packed
/// words or affine companions mean the config does not describe the file.
fn refuse_undeclared_quantized_tensors(header: &TensorHeader) -> Result<()> {
    for (name, dtype) in &header.dtypes {
        if is_affine_companion(name) {
            return Err(anyhow!(
                "quantized Whisper companion tensor refused: {name}"
            ));
        }
        if matches!(dtype.as_str(), "U32" | "BF16") {
            return Err(anyhow!(
                "unsupported Whisper tensor dtype {dtype} for {name}"
            ));
        }
    }
    Ok(())
}

fn is_affine_companion(name: &str) -> bool {
    name.ends_with(".scales") || name.ends_with(".biases")
}

/// Which weights an MLX affine bundle packs.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum AffineWeightRole {
    /// Attention and MLP projections: packed in every affine bundle.
    Projection,
    /// The tied token table, packed with the same format as the projections.
    TokenTable,
}

/// The role of an MLX-named weight under affine quantization, if it has one.
/// Convolutions, layer norms and positional tables are never packed.
fn affine_weight_role(name: &str) -> Option<AffineWeightRole> {
    if name == "decoder.token_embedding.weight" {
        return Some(AffineWeightRole::TokenTable);
    }
    let stem = name.strip_suffix(".weight")?;
    let in_block = stem.starts_with("encoder.blocks.") || stem.starts_with("decoder.blocks.");
    let projection = stem.rsplit('.').next()?;
    (in_block
        && matches!(
            projection,
            "query" | "key" | "value" | "out" | "mlp1" | "mlp2"
        ))
    .then_some(AffineWeightRole::Projection)
}

/// Packed layout an affine bundle stores for `name` instead of `plain`.
struct PackedWeight {
    weight: Vec<usize>,
    groups: Vec<usize>,
}

fn packed_weight(
    name: &str,
    plain: &[usize],
    architecture: WhisperArchitecture,
) -> Option<PackedWeight> {
    let quantization = architecture.quantization?;
    affine_weight_role(name)?;
    let [rows, columns] = plain else {
        return None;
    };
    let (weight, groups) = quantization.packed_shapes(*rows, *columns)?;
    Some(PackedWeight { weight, groups })
}

/// `X.scales` / `X.biases` beside the packed `X.weight`.
fn affine_companion(weight_name: &str, suffix: &str) -> String {
    let stem = weight_name.strip_suffix(".weight").unwrap_or(weight_name);
    format!("{stem}.{suffix}")
}

/// Every tensor's dtype against its role: packed weights `U32`, affine
/// companions `F16`/`BF16` (one dtype per pair), alignment heads `I64`, and
/// every other tensor `F16`/`F32`.
fn validate_whisper_tensor_dtypes(
    header: &TensorHeader,
    architecture: WhisperArchitecture,
) -> Result<()> {
    let expected_shapes = expected_whisper_tensor_shapes(architecture)?;
    for (name, dtype) in &header.dtypes {
        let packed = expected_shapes
            .get(name)
            .and_then(|plain| packed_weight(name, plain, architecture))
            .is_some_and(|packed| header.shapes.get(name) == Some(&packed.weight));
        let allowed: &[&str] = if name == "alignment_heads" {
            &["I64"]
        } else if is_affine_companion(name) {
            &["F16", "BF16"]
        } else if packed {
            &["U32"]
        } else {
            &["F16", "F32"]
        };
        if !allowed.contains(&dtype.as_str()) {
            return Err(anyhow!(
                "Whisper tensor {name} has dtype {dtype}, expected one of {allowed:?}"
            ));
        }
        if let Some(stem) = name.strip_suffix(".scales")
            && header.dtypes.get(&format!("{stem}.biases")) != Some(dtype)
        {
            return Err(anyhow!(
                "MLX affine pair {stem}.scales/{stem}.biases must share one dtype"
            ));
        }
    }
    Ok(())
}

/// Every expected tensor at its shape. Under MLX affine quantization a
/// projection must be stored packed (`[out, in * bits / 32]`) with `scales`
/// and `biases` of `[out, in / group_size]`; the tied token table follows the
/// same format.
fn validate_whisper_tensor_shapes(
    tensors: &BTreeMap<String, Vec<usize>>,
    architecture: WhisperArchitecture,
) -> Result<()> {
    let expected_shapes = expected_whisper_tensor_shapes(architecture)?;
    let mut companions = BTreeSet::new();
    if let Some(shape) = tensors.get("alignment_heads") {
        let maximum = architecture
            .n_text_layer
            .checked_mul(architecture.n_text_head)
            .ok_or_else(|| anyhow!("Whisper alignment-head bound overflows"))?;
        if shape.len() != 2 || shape[0] == 0 || shape[0] > maximum || shape[1] != 2 {
            return Err(anyhow!(
                "Whisper alignment_heads has shape {:?}, expected [N, 2] with 1 <= N <= {maximum}",
                shape
            ));
        }
    }
    for (name, expected) in &expected_shapes {
        let actual = tensors
            .get(name)
            .ok_or_else(|| anyhow!("Whisper weights are missing tensor {name}"))?;
        if let Some(packed) = packed_weight(name, expected, architecture) {
            if actual == &packed.weight {
                for suffix in ["scales", "biases"] {
                    let companion = affine_companion(name, suffix);
                    let shape = tensors
                        .get(&companion)
                        .ok_or_else(|| anyhow!("MLX affine weight {name} has no {companion}"))?;
                    if shape != &packed.groups {
                        return Err(anyhow!(
                            "MLX affine tensor {companion} has shape {:?}, expected {:?}",
                            shape,
                            packed.groups
                        ));
                    }
                    companions.insert(companion);
                }
                continue;
            }
            return Err(anyhow!(
                "MLX affine bundle is incomplete: {name} has shape {:?}, expected the packed shape {:?}",
                actual,
                packed.weight
            ));
        }
        if actual != expected {
            return Err(anyhow!(
                "Whisper tensor {name} has shape {:?}, expected {:?}",
                actual,
                expected
            ));
        }
    }
    let optional = optional_whisper_tensor_shapes(architecture);
    for (name, expected) in &optional {
        if let Some(actual) = tensors.get(name)
            && actual != expected
        {
            return Err(anyhow!(
                "Whisper tensor {name} has shape {:?}, expected {:?}",
                actual,
                expected
            ));
        }
    }
    // MLX bundles keep alignment heads as an integer tensor beside the weights.
    let is_metadata =
        |name: &str| architecture.layout == WhisperLayout::Mlx && name == "alignment_heads";
    if let Some(unexpected) = tensors.keys().find(|name| {
        !is_metadata(name)
            && !expected_shapes.contains_key(*name)
            && !optional.contains_key(*name)
            && !companions.contains(*name)
    }) {
        let hint = match architecture.layout {
            WhisperLayout::Mlx if unexpected.starts_with("model.") => {
                " (Transformers tensor names beside an MLX config.json)"
            }
            WhisperLayout::Transformers if !unexpected.starts_with("model.") => {
                " (not a Transformers Whisper tensor; adapter and non-Whisper checkpoints are unsupported)"
            }
            _ => "",
        };
        return Err(anyhow!("unexpected Whisper tensor {unexpected}{hint}"));
    }
    Ok(())
}

/// Tensors a bundle may carry that the runtime model does not read as weights.
fn optional_whisper_tensor_shapes(
    architecture: WhisperArchitecture,
) -> BTreeMap<String, Vec<usize>> {
    let mut out = BTreeMap::new();
    // The output projection is tied to the token embedding; some exports
    // store it a second time.
    if architecture.layout == WhisperLayout::Transformers {
        out.insert(
            TRANSFORMERS_TIED_PROJECTION.to_string(),
            vec![architecture.n_vocab, architecture.n_audio_state],
        );
    }
    out
}

/// Whether a Transformers tensor is carried by the file but not loaded.
///
/// The encoder's positions are the fixed sinusoids the runtime computes, and
/// the tied projection repeats the token embedding.
pub(crate) fn is_unread_transformers_tensor(name: &str) -> bool {
    name == TRANSFORMERS_ENCODER_POSITIONS || name == TRANSFORMERS_TIED_PROJECTION
}

pub(crate) fn validate_mapped_tensor_name_uniqueness<'a>(
    names: impl IntoIterator<Item = &'a str>,
) -> Result<()> {
    let mut mapped_sources = BTreeMap::<String, String>::new();
    for name in names {
        if name == "alignment_heads" {
            continue;
        }
        let mapped = map_whisper_tensor_name(name);
        if let Some(previous) = mapped_sources.insert(mapped.clone(), name.to_string()) {
            let mut sources = [previous, name.to_string()];
            sources.sort();
            return Err(anyhow!(
                "Whisper tensors {} and {} collide after runtime mapping to {mapped}",
                sources[0],
                sources[1]
            ));
        }
    }
    Ok(())
}

/// Rewrite an MLX/OpenAI tensor name into Candle's Whisper namespace.
///
/// Replacement order is load-bearing: cross-attention names must be handled
/// before the generic attention rules so aliases map exactly as the loader sees
/// them and the shared collision gate can reject ambiguous payloads.
pub(crate) fn map_whisper_tensor_name(name: &str) -> String {
    let mut mapped = name.to_string();
    mapped = mapped.replace("blocks", "layers");
    mapped = mapped.replace("mlp1", "fc1");
    mapped = mapped.replace("mlp2", "fc2");
    mapped = mapped.replace("decoder.ln", "decoder.layer_norm");
    mapped = mapped.replace("cross_attn_ln", "encoder_attn_layer_norm");
    mapped = mapped.replace("attn_ln", "self_attn_layer_norm");
    mapped = mapped.replace("mlp_ln", "final_layer_norm");
    mapped = mapped.replace("ln_post", "layer_norm");
    mapped = mapped.replace("cross_attn", "encoder_attn");
    mapped = mapped.replace(".attn.", ".self_attn.");
    mapped = mapped.replace("query", "q_proj");
    mapped = mapped.replace("key", "k_proj");
    mapped = mapped.replace("value", "v_proj");
    mapped = mapped.replace(".out.", ".out_proj.");
    mapped = mapped.replace("decoder.token_embedding", "decoder.embed_tokens");
    if !mapped.starts_with("model.") {
        mapped = format!("model.{mapped}");
    }
    if mapped == "model.decoder.positional_embedding" {
        mapped = "model.decoder.embed_positions.weight".to_string();
    }
    // `.biases` stays distinct from `.bias`: an affine projection carries both
    // (the quantization offsets and the layer bias).
    mapped
}

fn expected_whisper_tensor_shapes(
    architecture: WhisperArchitecture,
) -> Result<BTreeMap<String, Vec<usize>>> {
    fn add(out: &mut BTreeMap<String, Vec<usize>>, name: String, shape: &[usize]) {
        out.insert(name, shape.to_vec());
    }

    fn add_attention(out: &mut BTreeMap<String, Vec<usize>>, prefix: &str, model_width: usize) {
        add(
            out,
            format!("{prefix}.key.weight"),
            &[model_width, model_width],
        );
        add(
            out,
            format!("{prefix}.query.weight"),
            &[model_width, model_width],
        );
        add(out, format!("{prefix}.query.bias"), &[model_width]);
        add(
            out,
            format!("{prefix}.value.weight"),
            &[model_width, model_width],
        );
        add(out, format!("{prefix}.value.bias"), &[model_width]);
        add(
            out,
            format!("{prefix}.out.weight"),
            &[model_width, model_width],
        );
        add(out, format!("{prefix}.out.bias"), &[model_width]);
    }

    fn add_block_tail(
        out: &mut BTreeMap<String, Vec<usize>>,
        prefix: &str,
        model_width: usize,
        feed_forward_width: usize,
    ) {
        add(out, format!("{prefix}.attn_ln.weight"), &[model_width]);
        add(out, format!("{prefix}.attn_ln.bias"), &[model_width]);
        add(
            out,
            format!("{prefix}.mlp1.weight"),
            &[feed_forward_width, model_width],
        );
        add(out, format!("{prefix}.mlp1.bias"), &[feed_forward_width]);
        add(
            out,
            format!("{prefix}.mlp2.weight"),
            &[model_width, feed_forward_width],
        );
        add(out, format!("{prefix}.mlp2.bias"), &[model_width]);
        add(out, format!("{prefix}.mlp_ln.weight"), &[model_width]);
        add(out, format!("{prefix}.mlp_ln.bias"), &[model_width]);
    }

    let mut out = BTreeMap::new();
    let d = architecture.n_audio_state;
    let ff = d
        .checked_mul(4)
        .ok_or_else(|| anyhow!("Whisper feed-forward width overflows"))?;
    add(
        &mut out,
        "encoder.conv1.weight".into(),
        &[d, 3, architecture.n_mels],
    );
    add(&mut out, "encoder.conv1.bias".into(), &[d]);
    add(&mut out, "encoder.conv2.weight".into(), &[d, 3, d]);
    add(&mut out, "encoder.conv2.bias".into(), &[d]);
    add(&mut out, "encoder.ln_post.weight".into(), &[d]);
    add(&mut out, "encoder.ln_post.bias".into(), &[d]);
    add(
        &mut out,
        "decoder.token_embedding.weight".into(),
        &[architecture.n_vocab, d],
    );
    add(
        &mut out,
        "decoder.positional_embedding".into(),
        &[architecture.n_text_ctx, d],
    );
    add(&mut out, "decoder.ln.weight".into(), &[d]);
    add(&mut out, "decoder.ln.bias".into(), &[d]);

    for layer in 0..architecture.n_audio_layer {
        let prefix = format!("encoder.blocks.{layer}");
        add_attention(&mut out, &format!("{prefix}.attn"), d);
        add_block_tail(&mut out, &prefix, d, ff);
    }
    for layer in 0..architecture.n_text_layer {
        let prefix = format!("decoder.blocks.{layer}");
        add_attention(&mut out, &format!("{prefix}.attn"), d);
        add_attention(&mut out, &format!("{prefix}.cross_attn"), d);
        add(&mut out, format!("{prefix}.cross_attn_ln.weight"), &[d]);
        add(&mut out, format!("{prefix}.cross_attn_ln.bias"), &[d]);
        add_block_tail(&mut out, &prefix, d, ff);
    }
    match architecture.layout {
        WhisperLayout::Mlx => Ok(out),
        WhisperLayout::Transformers => Ok(transformers_tensor_shapes(out, architecture)),
    }
}

/// The same tensors under their Transformers names. Convolution kernels are
/// stored `[out, in, kernel]` there, and the encoder positions are a tensor.
fn transformers_tensor_shapes(
    mlx: BTreeMap<String, Vec<usize>>,
    architecture: WhisperArchitecture,
) -> BTreeMap<String, Vec<usize>> {
    let mut out = BTreeMap::new();
    for (name, mut shape) in mlx {
        if name == "encoder.conv1.weight" || name == "encoder.conv2.weight" {
            shape.swap(1, 2);
        }
        out.insert(map_whisper_tensor_name(&name), shape);
    }
    out.insert(
        TRANSFORMERS_ENCODER_POSITIONS.to_string(),
        vec![architecture.n_audio_ctx, architecture.n_audio_state],
    );
    out
}

#[cfg(test)]
pub(crate) fn write_test_whisper_weights(
    path: &Path,
    architecture: WhisperArchitecture,
) -> Result<()> {
    let mut offset = 0_u64;
    let mut header = serde_json::Map::new();
    for (name, shape) in expected_whisper_tensor_shapes(architecture)? {
        let elements = shape.iter().try_fold(1_u64, |count, dim| {
            count
                .checked_mul(*dim as u64)
                .ok_or_else(|| anyhow!("test tensor shape overflows"))
        })?;
        let end = offset
            .checked_add(elements * 2)
            .ok_or_else(|| anyhow!("test tensor payload overflows"))?;
        header.insert(
            name,
            serde_json::json!({
                "dtype": "F16",
                "shape": shape,
                "data_offsets": [offset, end]
            }),
        );
        offset = end;
    }
    let header = serde_json::to_vec(&header)?;
    let mut bytes = (header.len() as u64).to_le_bytes().to_vec();
    bytes.extend_from_slice(&header);
    bytes.resize(bytes.len() + offset as usize, 0);
    fs::write(path, bytes)?;
    Ok(())
}

/// The test architecture of `whisper_test_config.json`, in Transformers keys.
#[cfg(test)]
pub(crate) const TRANSFORMERS_TEST_CONFIG: &str = r#"{
    "model_type": "whisper",
    "num_mel_bins": 80,
    "max_source_positions": 1500,
    "d_model": 4,
    "encoder_attention_heads": 1,
    "encoder_layers": 1,
    "vocab_size": 4,
    "max_target_positions": 5,
    "decoder_attention_heads": 1,
    "decoder_layers": 1
}"#;

/// A bundle as a Transformers repository ships it: no `mel_filters.npz`.
#[cfg(test)]
pub(crate) fn write_transformers_bundle(path: &Path) -> WhisperArchitecture {
    fs::create_dir_all(path).unwrap();
    fs::write(path.join("config.json"), TRANSFORMERS_TEST_CONFIG).unwrap();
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
    let architecture = parse_whisper_config(TRANSFORMERS_TEST_CONFIG, "fixture").unwrap();
    write_test_whisper_weights(&path.join("model.safetensors"), architecture).unwrap();
    architecture
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::TempDir;

    fn valid_config() -> serde_json::Value {
        serde_json::from_str(include_str!("../tests/fixtures/whisper_config.json")).unwrap()
    }

    #[test]
    fn transformers_config_names_the_same_architecture() {
        let transformers = parse_whisper_config(TRANSFORMERS_TEST_CONFIG, "fixture").unwrap();
        let mlx = parse_whisper_config(
            include_str!("../tests/fixtures/whisper_test_config.json"),
            "fixture",
        )
        .unwrap();
        assert_eq!(transformers.layout, WhisperLayout::Transformers);
        assert_eq!(mlx.layout, WhisperLayout::Mlx);
        assert_eq!(
            WhisperArchitecture {
                layout: WhisperLayout::Mlx,
                ..transformers
            },
            mlx
        );
    }

    #[test]
    fn transformers_names_are_what_the_runtime_model_reads() {
        let architecture = parse_whisper_config(TRANSFORMERS_TEST_CONFIG, "fixture").unwrap();
        let shapes = expected_whisper_tensor_shapes(architecture).unwrap();
        for name in shapes.keys() {
            assert_eq!(
                &map_whisper_tensor_name(name),
                name,
                "a Transformers name must pass the runtime mapping unchanged"
            );
        }
        assert_eq!(shapes["model.encoder.conv1.weight"], vec![4, 80, 3]);
        assert_eq!(
            shapes["model.encoder.embed_positions.weight"],
            vec![1500, 4]
        );
        assert!(is_unread_transformers_tensor(
            "model.encoder.embed_positions.weight"
        ));
        assert!(!is_unread_transformers_tensor(
            "model.decoder.embed_positions.weight"
        ));
    }

    #[test]
    fn transformers_bundle_validates_without_a_mel_filter_file() {
        let temp = TempDir::new().unwrap();
        let bundle = temp.path().join("bundle");
        let architecture = write_transformers_bundle(&bundle);
        assert!(!bundle.join("mel_filters.npz").exists());
        validate_whisper_model_bundle(&bundle).unwrap();
        assert!(
            load_transformers_alignment_heads(&bundle, architecture)
                .unwrap()
                .is_empty(),
            "a repository without generation_config.json has no alignment heads"
        );
    }

    #[test]
    fn transformers_config_refuses_mlx_named_weights() {
        let temp = TempDir::new().unwrap();
        let bundle = temp.path().join("bundle");
        let architecture = write_transformers_bundle(&bundle);
        write_test_whisper_weights(
            &bundle.join("model.safetensors"),
            WhisperArchitecture {
                layout: WhisperLayout::Mlx,
                ..architecture
            },
        )
        .unwrap();
        let error = format!("{:#}", validate_whisper_model_bundle(&bundle).unwrap_err());
        assert!(error.contains("missing tensor model."), "got: {error}");
    }

    #[test]
    fn transformers_alignment_heads_come_from_the_generation_config() {
        let temp = TempDir::new().unwrap();
        let bundle = temp.path().join("bundle");
        let architecture = write_transformers_bundle(&bundle);
        let generation = bundle.join("generation_config.json");

        fs::write(&generation, r#"{"alignment_heads": [[0, 0]]}"#).unwrap();
        assert_eq!(
            load_transformers_alignment_heads(&bundle, architecture).unwrap(),
            vec![(0, 0)]
        );
        validate_whisper_model_bundle(&bundle).unwrap();

        fs::write(&generation, r#"{"alignment_heads": null}"#).unwrap();
        assert!(
            load_transformers_alignment_heads(&bundle, architecture)
                .unwrap()
                .is_empty()
        );

        fs::write(&generation, r#"{"alignment_heads": [[1, 0]]}"#).unwrap();
        let error = format!("{:#}", validate_whisper_model_bundle(&bundle).unwrap_err());
        assert!(error.contains("outside the decoder"), "got: {error}");

        fs::write(&generation, r#"{"alignment_heads": [[0]]}"#).unwrap();
        assert!(load_transformers_alignment_heads(&bundle, architecture).is_err());
    }

    #[test]
    fn pinned_mel_filterbank_matches_its_checksum() {
        assert_eq!(
            pinned_mel_filters().unwrap().len() as u64,
            MEL_FILTERS_SIZE_BYTES
        );
    }

    #[test]
    fn official_whisper_architecture_is_accepted() {
        let raw = include_str!("../tests/fixtures/whisper_config.json");
        let architecture = parse_whisper_config(raw, "fixture").unwrap();
        assert_eq!(architecture.n_mels, 128);
        assert_eq!(architecture.n_audio_state, 1280);
        assert_eq!(architecture.n_text_state, 1280);
    }

    #[test]
    fn every_loader_dimension_is_required() {
        let fields = [
            "n_mels",
            "n_audio_ctx",
            "n_audio_state",
            "n_audio_head",
            "n_audio_layer",
            "n_vocab",
            "n_text_ctx",
            "n_text_state",
            "n_text_head",
            "n_text_layer",
        ];
        for field in fields {
            let mut config = valid_config();
            config.as_object_mut().unwrap().remove(field);
            let err = parse_whisper_config(&config.to_string(), "fixture").unwrap_err();
            assert!(err.to_string().contains(field), "{field}: {err:#}");
        }
    }

    #[test]
    fn non_positive_or_non_integer_dimensions_are_rejected() {
        for value in [
            serde_json::Value::Null,
            serde_json::json!("128"),
            serde_json::json!(-1),
            serde_json::json!(0),
            serde_json::json!(80.5),
        ] {
            let mut config = valid_config();
            config["n_mels"] = value;
            assert!(parse_whisper_config(&config.to_string(), "fixture").is_err());
        }
    }

    #[test]
    fn incompatible_architecture_relationships_are_rejected() {
        for (field, value, expected) in [
            ("n_mels", 81, "n_mels"),
            ("n_text_state", 640, "equal"),
            ("n_audio_head", 3, "n_audio_head"),
            ("n_text_head", 3, "n_text_head"),
            ("n_audio_state", 3, "equal"),
        ] {
            let mut config = valid_config();
            config[field] = serde_json::json!(value);
            let err = parse_whisper_config(&config.to_string(), "fixture").unwrap_err();
            assert!(err.to_string().contains(expected), "{field}: {err:#}");
        }

        let mut odd_state = valid_config();
        odd_state["n_audio_state"] = serde_json::json!(3);
        odd_state["n_text_state"] = serde_json::json!(3);
        assert!(
            parse_whisper_config(&odd_state.to_string(), "fixture")
                .unwrap_err()
                .to_string()
                .contains("even")
        );
    }

    #[test]
    fn architecture_resource_limits_are_enforced_before_schema_expansion() {
        for field in ["n_audio_layer", "n_text_layer"] {
            let mut accepted = valid_config();
            accepted[field] = serde_json::json!(MAX_WHISPER_LAYERS);
            parse_whisper_config(&accepted.to_string(), "fixture").unwrap();

            let mut rejected = valid_config();
            rejected[field] = serde_json::json!(MAX_WHISPER_LAYERS + 1);
            let err = parse_whisper_config(&rejected.to_string(), "fixture").unwrap_err();
            assert!(
                format!("{err:#}").contains("resource limit"),
                "{field}: {err:#}"
            );
        }

        for value in [
            1,
            MAX_WHISPER_AUDIO_CONTEXT - 1,
            MAX_WHISPER_AUDIO_CONTEXT + 1,
        ] {
            let mut rejected_context = valid_config();
            rejected_context["n_audio_ctx"] = serde_json::json!(value);
            let err = parse_whisper_config(&rejected_context.to_string(), "fixture").unwrap_err();
            assert!(format!("{err:#}").contains("30-second"), "{value}: {err:#}");
        }

        for value in [MAX_WHISPER_STATE_WIDTH + 1, 100_000] {
            let mut rejected_state = valid_config();
            rejected_state["n_audio_state"] = serde_json::json!(value);
            rejected_state["n_text_state"] = serde_json::json!(value);
            let err = parse_whisper_config(&rejected_state.to_string(), "fixture").unwrap_err();
            assert!(
                format!("{err:#}").contains("state width of 1280"),
                "{value}: {err:#}"
            );
        }

        let mut maximum_state = valid_config();
        maximum_state["n_audio_state"] = serde_json::json!(MAX_WHISPER_STATE_WIDTH);
        maximum_state["n_text_state"] = serde_json::json!(MAX_WHISPER_STATE_WIDTH);
        parse_whisper_config(&maximum_state.to_string(), "fixture").unwrap();

        let mut oversized_vocab = valid_config();
        oversized_vocab["n_vocab"] = serde_json::json!(MAX_WHISPER_VOCAB + 1);
        let err = parse_whisper_config(&oversized_vocab.to_string(), "fixture").unwrap_err();
        assert!(format!("{err:#}").contains(&format!("vocabulary of {MAX_WHISPER_VOCAB}")));
    }

    #[test]
    fn text_context_reserves_decode_output() {
        for value in 1..5 {
            let mut config = valid_config();
            config["n_text_ctx"] = serde_json::json!(value);
            let err = parse_whisper_config(&config.to_string(), "fixture").unwrap_err();
            assert!(format!("{err:#}").contains("5..=448"), "{value}: {err:#}");
        }
        for value in [5, MAX_WHISPER_TEXT_CONTEXT] {
            let mut config = valid_config();
            config["n_text_ctx"] = serde_json::json!(value);
            parse_whisper_config(&config.to_string(), "fixture").unwrap();
        }
        for value in [MAX_WHISPER_TEXT_CONTEXT + 1, 100_000] {
            let mut config = valid_config();
            config["n_text_ctx"] = serde_json::json!(value);
            let err = parse_whisper_config(&config.to_string(), "fixture").unwrap_err();
            assert!(format!("{err:#}").contains("5..=448"), "{value}: {err:#}");
        }
    }

    fn timestamp_tokenizer(begin: u32, malformed_step: Option<u32>) -> tokenizers::Tokenizer {
        let mut vocab = BTreeMap::from([
            ("<unk>".to_string(), 0_u32),
            ("<|startoftranscript|>".to_string(), 1_u32),
            ("<|endoftext|>".to_string(), 2_u32),
            ("<|pl|>".to_string(), 3_u32),
        ]);
        for step in 0..=WHISPER_TIMESTAMP_STEPS {
            let hundredths = step * 2;
            let token = if malformed_step == Some(step) {
                "lexical-collision".to_string()
            } else {
                format!("<|{}.{:02}|>", hundredths / 100, hundredths % 100)
            };
            vocab.insert(token, begin + step);
        }
        let model = tokenizers::models::wordlevel::WordLevel::builder()
            .vocab(vocab.into_iter().collect())
            .unk_token("<unk>".to_string())
            .build()
            .unwrap();
        tokenizers::Tokenizer::new(model)
    }

    #[test]
    fn timestamp_token_range_matches_runtime_semantics() {
        let tokenizer = timestamp_tokenizer(100, None);
        assert_eq!(
            validated_timestamp_token_range(&tokenizer, 1_601).unwrap(),
            Some((100, 1_600))
        );

        let malformed = timestamp_tokenizer(100, Some(1));
        let err = validated_timestamp_token_range(&malformed, 1_601).unwrap_err();
        assert!(format!("{err:#}").contains("must be <|0.02|>"));

        let err = validated_timestamp_token_range(&tokenizer, 1_600).unwrap_err();
        assert!(format!("{err:#}").contains("outside configured vocabulary"));

        let no_timestamps =
            tokenizers::Tokenizer::new(tokenizers::models::wordlevel::WordLevel::default());
        assert_eq!(
            validated_timestamp_token_range(&no_timestamps, 1).unwrap(),
            None
        );
    }

    #[test]
    fn tokenizer_without_language_tokens_is_rejected() {
        let temp = TempDir::new().unwrap();
        let path = temp.path().join("tokenizer.json");
        let mut tokenizer = tokenizers::Tokenizer::new(tokenizers::models::bpe::BPE::default());
        tokenizer
            .add_special_tokens([
                tokenizers::AddedToken::from("<|startoftranscript|>", true),
                tokenizers::AddedToken::from("<|endoftext|>", true),
                tokenizers::AddedToken::from("<|transcribe|>", true),
                tokenizers::AddedToken::from("<|notimestamps|>", true),
            ])
            .expect("add fixture special tokens");
        tokenizer.save(&path, false).unwrap();
        let architecture = parse_whisper_config(
            include_str!("../tests/fixtures/whisper_test_config.json"),
            "test fixture",
        )
        .unwrap();

        let err = validate_whisper_tokenizer_for_architecture(&path, architecture).unwrap_err();
        assert!(format!("{err:#}").contains("runtime-discoverable"));
    }

    #[test]
    fn mel_filter_verification_pins_size_before_checksum() {
        let temp = TempDir::new().unwrap();
        let path = temp.path().join("mel_filters.npz");

        fs::write(&path, vec![0_u8; MEL_FILTERS_SIZE_BYTES as usize]).unwrap();
        let checksum_err = verify_mel_filters(&path).unwrap_err();
        assert!(format!("{checksum_err:#}").contains("SHA-256 mismatch"));

        for size in [MEL_FILTERS_SIZE_BYTES - 1, MEL_FILTERS_SIZE_BYTES + 1] {
            fs::File::create(&path).unwrap().set_len(size).unwrap();
            let err = verify_mel_filters(&path).unwrap_err();
            let message = format!("{err:#}");
            assert!(message.contains("size mismatch"), "{message}");
            assert!(message.contains("4271"), "{message}");
            assert!(message.contains(&size.to_string()), "{message}");
        }
    }

    #[test]
    fn config_and_tokenizer_are_bounded_before_json_parsing() {
        let temp = TempDir::new().unwrap();
        let config = temp.path().join("config.json");
        let tokenizer = temp.path().join("tokenizer.json");
        fs::File::create(&config)
            .unwrap()
            .set_len(MAX_WHISPER_CONFIG_BYTES + 1)
            .unwrap();
        fs::File::create(&tokenizer)
            .unwrap()
            .set_len(MAX_WHISPER_TOKENIZER_BYTES + 1)
            .unwrap();

        let config_err = load_whisper_architecture(&config).unwrap_err();
        let tokenizer_err = validate_whisper_tokenizer(&tokenizer).unwrap_err();
        assert!(format!("{config_err:#}").contains("1048576-byte limit"));
        assert!(format!("{tokenizer_err:#}").contains("16777216-byte limit"));
    }

    #[test]
    fn sparse_tokenizer_rejects_extreme_vocab_without_dense_allocation() {
        let temp = TempDir::new().unwrap();
        let path = temp.path().join("tokenizer.json");
        let tokenizer = tokenizers::Tokenizer::from_file(
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../tests/fixtures/whisper_tokenizer.json"),
        )
        .unwrap();
        tokenizer.save(&path, false).unwrap();
        let mut architecture = parse_whisper_config(
            include_str!("../tests/fixtures/whisper_test_config.json"),
            "test fixture",
        )
        .unwrap();
        architecture.n_vocab = u32::MAX as usize;

        let err = validate_whisper_tokenizer_for_architecture(&path, architecture).unwrap_err();
        assert!(format!("{err:#}").contains("does not cover configured vocabulary"));
    }

    fn write_wordlevel_tokenizer(path: &Path, vocab: &[(&str, u32)]) {
        let mut tokenizer: serde_json::Value =
            serde_json::from_str(include_str!("../tests/fixtures/whisper_tokenizer.json")).unwrap();
        tokenizer["model"]["vocab"] = serde_json::Value::Object(
            vocab
                .iter()
                .map(|(token, id)| ((*token).to_string(), serde_json::json!(id)))
                .collect(),
        );
        fs::write(path, serde_json::to_vec(&tokenizer).unwrap()).unwrap();
    }

    #[test]
    fn tokenizer_language_gate_matches_runtime_candidates() {
        let temp = TempDir::new().unwrap();
        let path = temp.path().join("tokenizer.json");
        write_wordlevel_tokenizer(
            &path,
            &[
                ("<unk>", 0),
                ("<|startoftranscript|>", 1),
                ("<|endoftext|>", 2),
                ("<|ja|>", 3),
            ],
        );
        let architecture = parse_whisper_config(
            include_str!("../tests/fixtures/whisper_test_config.json"),
            "test fixture",
        )
        .unwrap();
        let tokenizer = tokenizers::Tokenizer::from_file(&path).unwrap();
        assert!(language_token_candidates(&tokenizer, architecture.n_vocab).is_empty());
        let err = validate_whisper_tokenizer_for_architecture(&path, architecture).unwrap_err();
        assert!(format!("{err:#}").contains("runtime-discoverable"));
    }

    #[test]
    fn tokenizer_control_tokens_must_fit_model_vocabulary() {
        let temp = TempDir::new().unwrap();
        let path = temp.path().join("tokenizer.json");
        write_wordlevel_tokenizer(
            &path,
            &[
                ("<unk>", 0),
                ("ordinary", 1),
                ("other", 2),
                ("<|pl|>", 3),
                ("<|startoftranscript|>", 4),
                ("<|endoftext|>", 5),
            ],
        );
        let architecture = parse_whisper_config(
            include_str!("../tests/fixtures/whisper_test_config.json"),
            "test fixture",
        )
        .unwrap();
        let err = validate_whisper_tokenizer_for_architecture(&path, architecture).unwrap_err();
        let message = format!("{err:#}");
        assert!(message.contains("<|startoftranscript|>"), "{message}");
        assert!(message.contains("id 4"), "{message}");
    }

    #[test]
    fn tokenizer_cannot_encode_any_id_without_an_embedding_row() {
        let temp = TempDir::new().unwrap();
        let path = temp.path().join("tokenizer.json");
        write_wordlevel_tokenizer(
            &path,
            &[
                ("<unk>", 0),
                ("<|startoftranscript|>", 1),
                ("<|endoftext|>", 2),
                ("<|pl|>", 3),
                ("surplus", 4),
            ],
        );
        let architecture = parse_whisper_config(
            include_str!("../tests/fixtures/whisper_test_config.json"),
            "test fixture",
        )
        .unwrap();
        let err = validate_whisper_tokenizer_for_architecture(&path, architecture).unwrap_err();
        let message = format!("{err:#}");
        assert!(message.contains("surplus"), "{message}");
        assert!(message.contains("id 4"), "{message}");
    }

    #[test]
    fn mapped_tensor_aliases_are_rejected_deterministically() {
        let err = validate_mapped_tensor_name_uniqueness([
            "decoder.layer_norm.weight",
            "decoder.ln.weight",
        ])
        .unwrap_err();
        let message = format!("{err:#}");
        assert!(message.contains("decoder.layer_norm.weight"), "{message}");
        assert!(message.contains("decoder.ln.weight"), "{message}");
        assert!(
            message.contains("model.decoder.layer_norm.weight"),
            "{message}"
        );
    }

    #[test]
    fn tensor_schema_rejects_surplus_but_allows_bounded_alignment_metadata() {
        let architecture = parse_whisper_config(
            include_str!("../tests/fixtures/whisper_test_config.json"),
            "test fixture",
        )
        .unwrap();
        let mut tensors = expected_whisper_tensor_shapes(architecture).unwrap();
        tensors.insert("surplus.weight".to_string(), vec![1]);
        let err = validate_whisper_tensor_shapes(&tensors, architecture).unwrap_err();
        assert!(format!("{err:#}").contains("unexpected Whisper tensor surplus.weight"));

        tensors.remove("surplus.weight");
        tensors.insert("alignment_heads".to_string(), vec![1, 2]);
        validate_whisper_tensor_shapes(&tensors, architecture).unwrap();

        tensors.insert("alignment_heads".to_string(), vec![2, 2]);
        let err = validate_whisper_tensor_shapes(&tensors, architecture).unwrap_err();
        assert!(format!("{err:#}").contains("alignment_heads"));
    }
}

#[cfg(test)]
#[path = "whisper_weights_affine_tests.rs"]
pub(crate) mod affine_tests;

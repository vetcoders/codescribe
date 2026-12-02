//! Global Whisper engine singleton with embedded-first model provisioning.
//!
//! The canonical product path is an embedded Whisper payload built into the
//! binary. Runtime lookup remains as a fallback for explicit no-embed builds,
//! developer overrides, and recovery when the payload is unavailable.
//!
//! ## Idle unload
//!
//! The Whisper model lives on the GPU (Metal) and is by far the largest single
//! memory consumer (~3–7 GB resident after a good pass). Keeping it loaded
//! across long idle periods wastes that memory, so the engine is held in a
//! *resettable* slot: after a configurable idle period with no transcription a
//! background reaper drops the **weights** (the `LocalWhisperEngine`), and the
//! next call transparently reloads them.
//!
//! The Candle Metal `Device` is **not** recreated on reload — it is process-
//! cached in `engine::process_device` so unload→reload does not leak
//! IOAccelerator Mach ports / dispatch threads (the reason idle-unload was
//! previously disabled with `DEFAULT_IDLE_UNLOAD_SECS = 0`).
//!
//! Dropping the weights alone is not enough: their `MTLBuffer`s return to the
//! `MetalDevice` free-buffer pool, which candle only prunes during the next
//! inference. The reaper therefore forces that prune right after the drop
//! (`memory::reclaim_metal_buffer_pool`) so RSS actually falls while idle.
//!
//! Default TTL is thirty minutes after the last transcription *finishes*.
//! Idle is not "the app looks quiet" and not "a long HQ pass has been running".
//! Set `CODESCRIBE_WHISPER_IDLE_UNLOAD_SECS=0` to keep weights resident for
//! the whole process life.
//!
//! ## Model switching
//!
//! The configured model is a living setting, so no path is frozen for the
//! process lifetime: every cold load resolves the current configuration fresh.
//! [`apply_model_switch`] is the single owner corridor for changing the model
//! of a *running* process: it validates the new selection (a failure keeps the
//! running model and the real error), drops warm weights only when the caller
//! warrants no take owns the engine, and otherwise arms a deferred switch that
//! the bridge recording-idle hook applies through [`apply_pending_model_switch`].
//! An ongoing capture/decode and its tail therefore always keep their model and
//! their full audio; the new selection applies from the next safe take.

// This entire module is a public API for library consumers

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use anyhow::{Context, Result, anyhow};
use tracing::{info, warn};

use crate::config::models::resolve_runtime_whisper_model_path;
use crate::config::{Config, UserSettings};
use crate::pipeline::contracts::{FileTranscriptionOptions, RawTranscript, TranscriptionVerdict};
use crate::stt::LocalExecutionControl;
use crate::stt::recognizer_vocabulary::RecognizerVocabulary;

use super::engine::LocalWhisperEngine;
use super::hotwords::Hotword;
use super::params::DecodingParams;

/// Default model name (for dev/fallback mode)
pub use crate::config::models::DEFAULT_MODEL;

/// Default idle period after which Whisper **weights** are unloaded.
///
/// Thirty minutes is a hard wall-clock TTL from the last finished decode —
/// Retranscribe / file HQ can run longer than a minute, and the reaper must
/// not treat an in-flight pass as idle. An explicit `0` override remains
/// available for power users who choose keep-warm.
/// Metal `Device` stays process-cached (see engine module), so reloads after
/// TTL reuse the same device.
const DEFAULT_IDLE_UNLOAD_SECS: u64 = 1800;

/// How often the reaper wakes to check for idleness.
const REAPER_TICK: Duration = Duration::from_secs(30);

/// A slot waiter emits its first overdue receipt after this much blocked
/// waiting. Visibility only: admission still belongs to the caller's
/// `LocalExecutionControl`, which keeps sole authority over giving up.
const SLOT_WAIT_WARN_AFTER: Duration = Duration::from_secs(10);

/// Cadence of repeated waiter receipts while the wait continues, so one wedged
/// pass yields a bounded trickle instead of a flood or a single lost line.
const SLOT_WAIT_REWARN_EVERY: Duration = Duration::from_secs(30);

/// An engine pass holding the slot lock longer than this is reported by the
/// reaper-side witness. Must stay above the longest legitimate pass: file HQ
/// decodes run past 90s and a cold load adds its 5s+20s budget on top.
const PASS_OVERDUE_AFTER: Duration = Duration::from_secs(180);

/// Cadence of repeated pass-overdue reports (reaper ticks are the sampling
/// clock, so the effective spacing rounds up to a multiple of `REAPER_TICK`).
const PASS_OVERDUE_REWARN_EVERY: Duration = Duration::from_secs(300);

/// What the resident engine was built from. Recorded at load so the Settings
/// surface can tell the actually-loaded model apart from the saved preference,
/// and so a switch request can no-op when the warm engine already matches.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ModelIdentity {
    /// Weights came from the embedded payload of a fat build.
    Embedded,
    /// Weights were loaded from this on-disk directory.
    Path(PathBuf),
}

impl ModelIdentity {
    /// Stable provenance label: `embedded` or the model directory path.
    pub fn describe(&self) -> String {
        match self {
            ModelIdentity::Embedded => "embedded".to_string(),
            ModelIdentity::Path(path) => path.display().to_string(),
        }
    }
}

/// Resettable engine slot: `None` when unloaded, plus the last-use timestamp the
/// reaper consults. A single `Mutex` serializes loads, transcriptions, unloads
/// and model switches — exactly as the previous `Mutex<LocalWhisperEngine>` did.
struct WhisperSlot {
    engine: Option<LocalWhisperEngine>,
    /// Provenance of `engine`; `None` exactly while `engine` is `None`.
    loaded_identity: Option<ModelIdentity>,
    last_used: Instant,
}

/// The one process-wide engine slot. Lazily created by [`slot`]; `OnceLock`
/// guards creation of the `Mutex`, the `Mutex` guards the engine inside it.
static SLOT: OnceLock<Mutex<WhisperSlot>> = OnceLock::new();

/// Armed model switch, set when a take (or an in-flight decode) owns the
/// engine. Applied at the next safe boundary: the bridge recording-idle hook
/// calls [`apply_pending_model_switch`], and every cold load resolves the
/// current configuration fresh regardless.
static PENDING_SWITCH: AtomicBool = AtomicBool::new(false);

/// Guard so the idle reaper thread is spawned at most once.
static REAPER_STARTED: OnceLock<()> = OnceLock::new();

/// Process-lifetime residency transition counters. These deliberately record
/// lifecycle only: no audio, transcript, or model-path content enters them.
static RESIDENCY_LOAD_COUNT: AtomicU64 = AtomicU64::new(0);
static RESIDENCY_UNLOAD_COUNT: AtomicU64 = AtomicU64::new(0);
static RESIDENCY_RECLAIM_COUNT: AtomicU64 = AtomicU64::new(0);

/// Millisecond UNIX time at which the current engine pass acquired the slot
/// lock; `0` while no pass holds it. Written only by the pass owner (via
/// [`PassWitness`]), read lock-free by the reaper witness so a wedged pass
/// cannot silence its own report.
static PASS_HELD_SINCE_MS: AtomicU64 = AtomicU64::new(0);

/// Millisecond UNIX time of the last pass-overdue report; bounds the re-warn
/// cadence across reaper ticks.
static PASS_OVERDUE_WARNED_MS: AtomicU64 = AtomicU64::new(0);

/// Test-only witness for callers that would initialize the heavyweight local
/// engine. It lets routing tests exercise the real selected-engine seam without
/// loading a model or inferring from source text.
#[cfg(test)]
static TEST_INIT_CALLS: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

#[cfg(test)]
static TEST_LOAD_CALLS: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

/// Access the engine slot, creating it (unloaded) on first use.
fn slot() -> &'static Mutex<WhisperSlot> {
    SLOT.get_or_init(|| {
        Mutex::new(WhisperSlot {
            engine: None,
            loaded_identity: None,
            last_used: Instant::now(),
        })
    })
}

/// The effective residency policy at this instant.
///
/// `effective_ttl_secs=0` is intentionally a meaningful, explicit keep-warm
/// value rather than an absent configuration. Every residency lifecycle log
/// emits both fields so an operator dotenv override cannot masquerade as the
/// shipped default.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
struct WhisperResidencyPolicy {
    effective_ttl_secs: u64,
    keep_warm: bool,
}

fn whisper_residency_policy() -> WhisperResidencyPolicy {
    let secs = std::env::var("CODESCRIBE_WHISPER_IDLE_UNLOAD_SECS")
        .ok()
        .and_then(|s| s.trim().parse::<u64>().ok())
        .unwrap_or(DEFAULT_IDLE_UNLOAD_SECS);
    WhisperResidencyPolicy {
        effective_ttl_secs: secs,
        keep_warm: secs == 0,
    }
}

/// Resolve the configured idle-unload period, or `None` for keep-warm.
fn idle_unload_after() -> Option<Duration> {
    let policy = whisper_residency_policy();
    (!policy.keep_warm).then(|| Duration::from_secs(policy.effective_ttl_secs))
}

/// Resolve the model path for runtime Whisper fallback loading.
fn resolve_model_path_fallback() -> Result<PathBuf> {
    let local_model = configured_local_model();
    let resolved = resolve_runtime_whisper_model_path(Some(local_model.as_str()))?;
    info!(
        "Using runtime Whisper fallback model: {}",
        resolved.display()
    );
    Ok(resolved)
}

/// Resolve which Whisper model the runtime fallback should look for.
///
/// Precedence, first non-empty wins: `LOCAL_MODEL` in the process environment,
/// then the persisted [`UserSettings`] value, then `LOCAL_MODEL` in the on-disk
/// env file, then [`DEFAULT_MODEL`]. Only consulted when embedded Whisper is
/// unavailable.
fn configured_local_model() -> String {
    std::env::var("LOCAL_MODEL")
        .ok()
        .and_then(non_empty)
        .or_else(|| UserSettings::load().local_model.and_then(non_empty))
        .or_else(|| {
            Config::parse_env_file(&Config::env_path())
                .ok()
                .and_then(|vars| vars.get("LOCAL_MODEL").cloned())
                .and_then(non_empty)
        })
        .unwrap_or_else(|| DEFAULT_MODEL.to_string())
}

/// Trim a configured value and treat blank as absent, so an empty `LOCAL_MODEL=`
/// falls through to the next precedence tier instead of resolving to `""`.
fn non_empty(value: String) -> Option<String> {
    let trimmed = value.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_string())
}

/// Resolve the model path the runtime Whisper fallback would load *now*.
///
/// Deliberately a fresh resolution on every call: the configured model is a
/// living setting, so nothing here may freeze the first answer for the process
/// lifetime. Engine (re)loads call this at cold-load time, which is what makes
/// a model switch take effect from the next safe take.
pub fn get_model_path() -> Result<PathBuf> {
    resolve_model_path_fallback()
}

/// The configured model reference the runtime fallback resolves, with the full
/// precedence chain (process env → settings.json → env file → default).
pub fn configured_model_reference() -> String {
    configured_local_model()
}

/// What the resident engine was built from; `None` while weights are unloaded
/// (idle reaper or a just-applied switch). This is runtime truth, never the
/// persisted preference.
pub fn loaded_model_identity() -> Option<ModelIdentity> {
    SLOT.get()
        .and_then(|mutex| mutex.lock().ok())
        .and_then(|guard| guard.loaded_identity.clone())
}

/// Outcome of one model-switch request.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ModelSwitch {
    /// Nothing to drop: no weights are resident (the next cold load follows
    /// the new selection), or the resident weights already match it.
    Current,
    /// Warm weights were dropped; the next take cold-loads the new selection.
    Unloaded,
    /// The engine was mid-decode; the switch is armed and lands at the next
    /// safe boundary instead of interrupting the pass.
    Pending,
}

/// The identity the engine should hold under the current configuration.
/// Embedded provisioning always wins, mirroring [`load_engine`].
fn desired_model_identity() -> Result<ModelIdentity> {
    if super::embedded::is_embedded_available() {
        return Ok(ModelIdentity::Embedded);
    }
    Ok(ModelIdentity::Path(resolve_model_path_fallback()?))
}

/// Drop the resident engine and reclaim its Metal buffers, mirroring the idle
/// reaper's unload discipline. Caller holds the slot lock.
fn unload_slot_engine(guard: &mut WhisperSlot) {
    guard.engine = None;
    guard.loaded_identity = None;
    // Dropped weight buffers only return to the MetalDevice free-buffer pool;
    // force candle's prune so the multi-GB does not stay resident until the
    // next inference. Same discipline as the idle reaper.
    if let Some(device) = super::engine::cached_process_device() {
        crate::memory::reclaim_metal_buffer_pool(&device);
    }
}

/// Apply the persisted model selection now.
///
/// The caller warrants that no take owns the engine (the bridge checks the
/// recording controller before calling). A resolution/validation failure keeps
/// the running model untouched and returns the real error; a mid-decode call
/// never interrupts the pass — it arms the deferred switch instead.
pub fn apply_model_switch() -> Result<ModelSwitch> {
    let desired = desired_model_identity()?;
    let mut guard = match slot().try_lock() {
        Ok(guard) => guard,
        Err(_) => {
            PENDING_SWITCH.store(true, Ordering::Release);
            return Ok(ModelSwitch::Pending);
        }
    };
    PENDING_SWITCH.store(false, Ordering::Release);
    if guard.engine.is_none() || guard.loaded_identity.as_ref() == Some(&desired) {
        return Ok(ModelSwitch::Current);
    }
    unload_slot_engine(&mut guard);
    drop(guard);
    crate::memory::release_freed_heap();
    Ok(ModelSwitch::Unloaded)
}

/// Arm the deferred switch: a take owns the engine right now, so the change
/// lands when recording returns to idle (or at the next cold load).
pub fn mark_model_switch_pending() {
    PENDING_SWITCH.store(true, Ordering::Release);
}

/// Recording-idle hook: apply an armed switch. A no-op when none is armed, so
/// the bridge can call this on every return to idle.
pub fn apply_pending_model_switch() -> Result<ModelSwitch> {
    if !PENDING_SWITCH.swap(false, Ordering::AcqRel) {
        return Ok(ModelSwitch::Current);
    }
    apply_model_switch()
}

/// Build a fresh engine, embedded-first with a runtime-path fallback, plus the
/// provenance of what it was built from.
fn load_engine() -> Result<(LocalWhisperEngine, ModelIdentity)> {
    #[cfg(test)]
    TEST_LOAD_CALLS.fetch_add(1, std::sync::atomic::Ordering::SeqCst);

    // 1. Primary shipped path: embedded Whisper payload.
    if let Some(embedded) = super::embedded::get_embedded_data() {
        let engine = LocalWhisperEngine::from_embedded(&embedded)
            .context("Failed to initialize from embedded model")?;
        info!("Whisper engine loaded from embedded model (zero I/O)");
        return Ok((engine, ModelIdentity::Embedded));
    }

    // 2. Fallback path: resolve Whisper model at runtime. Fresh resolution on
    // every cold load, so a changed selection takes effect here.
    let path = get_model_path()?;
    let engine = LocalWhisperEngine::new_with_params(&path, DecodingParams::default())
        .context("Failed to initialize Whisper engine from path")?;
    info!("Whisper engine loaded from path: {}", path.display());
    Ok((engine, ModelIdentity::Path(path)))
}

/// Emit the load transition without leaking transcription content.
fn record_residency_load(model_load_ms: u64) {
    let policy = whisper_residency_policy();
    let load_count = RESIDENCY_LOAD_COUNT.fetch_add(1, Ordering::Relaxed) + 1;
    info!(
        event = "whisper_residency_load",
        load_count,
        model_load_ms,
        effective_ttl_secs = policy.effective_ttl_secs,
        keep_warm = policy.keep_warm,
        "Whisper residency load complete"
    );
}

/// Spawn the idle reaper once (only when idle-unload is enabled).
fn ensure_reaper() {
    let policy = whisper_residency_policy();
    if policy.keep_warm {
        info!(
            event = "whisper_residency_policy",
            effective_ttl_secs = policy.effective_ttl_secs,
            keep_warm = true,
            "Whisper residency keep-warm selected; idle reaper is disabled"
        );
        return;
    }
    REAPER_STARTED.get_or_init(|| {
        info!(
            event = "whisper_residency_policy",
            effective_ttl_secs = policy.effective_ttl_secs,
            keep_warm = false,
            "Whisper residency idle reaper armed"
        );
        let spawned = std::thread::Builder::new()
            .name("whisper-idle-reaper".into())
            .spawn(reaper_loop);
        if let Err(e) = spawned {
            warn!(
                event = "whisper_residency_policy",
                effective_ttl_secs = policy.effective_ttl_secs,
                keep_warm = false,
                "Failed to spawn Whisper idle reaper: {e}"
            );
        }
    });
}

/// Millisecond UNIX time, saturating; `0` only if the clock reads pre-epoch.
fn epoch_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis().min(u128::from(u64::MAX)) as u64)
        .unwrap_or(0)
}

/// RAII marker for "an engine pass holds the slot lock". Armed right after
/// acquisition, cleared on every exit path (including `?` during cold load),
/// so the reaper witness never reports a pass that already released the lock.
struct PassWitness;

impl PassWitness {
    fn arm() -> Self {
        // `.max(1)` keeps `0` as the unambiguous idle sentinel.
        PASS_HELD_SINCE_MS.store(epoch_ms().max(1), Ordering::Release);
        PASS_OVERDUE_WARNED_MS.store(0, Ordering::Release);
        PassWitness
    }
}

impl Drop for PassWitness {
    fn drop(&mut self) {
        PASS_HELD_SINCE_MS.store(0, Ordering::Release);
    }
}

/// Decide whether a pass-overdue report is due. Returns the held duration to
/// report, or `None` when idle, under threshold, or inside the re-warn window.
fn overdue_report_due(held_since_ms: u64, last_warned_ms: u64, now_ms: u64) -> Option<u64> {
    if held_since_ms == 0 {
        return None;
    }
    let held_ms = now_ms.saturating_sub(held_since_ms);
    if held_ms < PASS_OVERDUE_AFTER.as_millis() as u64 {
        return None;
    }
    if last_warned_ms != 0
        && now_ms.saturating_sub(last_warned_ms) < PASS_OVERDUE_REWARN_EVERY.as_millis() as u64
    {
        return None;
    }
    Some(held_ms)
}

/// Reaper-side pass witness: reads only atomics, never the slot lock, so a
/// wedged pass (e.g. a GPU barrier that never returns) still gets reported.
fn witness_overdue_pass() {
    let held_since = PASS_HELD_SINCE_MS.load(Ordering::Acquire);
    let last_warned = PASS_OVERDUE_WARNED_MS.load(Ordering::Acquire);
    let now = epoch_ms();
    if let Some(held_ms) = overdue_report_due(held_since, last_warned, now)
        && PASS_OVERDUE_WARNED_MS
            .compare_exchange(last_warned, now, Ordering::AcqRel, Ordering::Acquire)
            .is_ok()
    {
        warn!(
            event = "whisper_engine_pass_overdue",
            held_ms,
            "Whisper engine pass holds the slot lock beyond the overdue threshold; \
             a decode or GPU barrier may be wedged"
        );
    }
}

/// Background loop: drops the engine after it has been idle long enough.
fn reaper_loop() {
    loop {
        std::thread::sleep(REAPER_TICK);
        witness_overdue_pass();
        let Some(threshold) = idle_unload_after() else {
            continue;
        };
        // `try_lock`, not `lock`: queuing behind a long or wedged pass would
        // park this thread and stop both the witness above and future ticks.
        // A busy slot is by definition not idle; the next tick re-checks.
        let mut guard = match slot().try_lock() {
            Ok(g) => g,
            Err(_) => continue,
        };
        let idle_for = guard.last_used.elapsed();
        let idle_ms = idle_for.as_millis().min(u128::from(u64::MAX)) as u64;
        if guard.engine.is_some() && idle_for >= threshold {
            // Drop weights only (LocalWhisperEngine). The process-cached Metal
            // Device in engine::process_device stays alive so the next cold load
            // reuses it — no Device::new_metal churn / port leak.
            let unload_started = Instant::now();
            guard.engine = None;
            guard.loaded_identity = None;
            let unload_drop_ms = unload_started.elapsed().as_millis() as u64;
            // Dropped weight buffers only return to the MetalDevice free-buffer
            // pool; force candle's prune or the multi-GB stays resident until
            // the NEXT inference. Done under the slot lock so a concurrent
            // reload cannot interleave with the pool sweep.
            let metal_reclaim_started = Instant::now();
            let metal_reclaim_attempted =
                if let Some(device) = super::engine::cached_process_device() {
                    crate::memory::reclaim_metal_buffer_pool(&device);
                    true
                } else {
                    false
                };
            let metal_reclaim_ms = metal_reclaim_started.elapsed().as_millis() as u64;
            drop(guard);
            let heap_release_started = Instant::now();
            crate::memory::release_freed_heap();
            let heap_release_ms = heap_release_started.elapsed().as_millis() as u64;
            let unload_count = RESIDENCY_UNLOAD_COUNT.fetch_add(1, Ordering::Relaxed) + 1;
            let reclaim_count = RESIDENCY_RECLAIM_COUNT.fetch_add(1, Ordering::Relaxed) + 1;
            info!(
                event = "whisper_residency_reclaim",
                unload_count,
                reclaim_count,
                effective_ttl_secs = threshold.as_secs(),
                keep_warm = false,
                idle_ms,
                unload_drop_ms,
                metal_reclaim_attempted,
                metal_reclaim_ms,
                heap_release_ms,
                "Whisper residency unload and reclaim complete"
            );
        }
    }
}

/// Run `f` with the engine, loading it on demand and refreshing the idle clock.
fn with_engine<R>(f: impl FnOnce(&mut LocalWhisperEngine) -> Result<R>) -> Result<R> {
    with_engine_controlled(&LocalExecutionControl::default(), f)
}

/// Poll only our own admission. A waiter must not acquire a foreign holder's
/// engine after its deadline, nor install cancellation on that holder.
fn acquire_controlled<'a, T>(
    mutex: &'a Mutex<T>,
    control: &LocalExecutionControl,
) -> Result<std::sync::MutexGuard<'a, T>> {
    let wait_started = Instant::now();
    let mut next_warn_at = SLOT_WAIT_WARN_AFTER;
    loop {
        control.check()?;
        match mutex.try_lock() {
            Ok(guard) => {
                control.check()?;
                return Ok(guard);
            }
            Err(std::sync::TryLockError::WouldBlock) => {
                // Visibility only: a wait with no deadline used to be fully
                // silent until acquisition stamped `lock_wait_ms`, which a
                // wedged holder turns into "never". The receipt pairs the
                // waiter's view with the holder's pass clock for correlation.
                let waited = wait_started.elapsed();
                if waited >= next_warn_at {
                    let held_since = PASS_HELD_SINCE_MS.load(Ordering::Acquire);
                    let holder_pass_ms = if held_since == 0 {
                        0
                    } else {
                        epoch_ms().saturating_sub(held_since)
                    };
                    warn!(
                        event = "whisper_slot_wait_overdue",
                        waited_ms = waited.as_millis() as u64,
                        holder_pass_ms,
                        "Whisper slot wait exceeds the visibility threshold; \
                         the holding engine pass has not released the lock"
                    );
                    next_warn_at = waited + SLOT_WAIT_REWARN_EVERY;
                }
                std::thread::sleep(Duration::from_millis(5));
            }
            Err(std::sync::TryLockError::Poisoned(_)) => {
                return Err(anyhow!("Failed to lock poisoned Whisper engine"));
            }
        }
    }
}

fn with_engine_controlled<R>(
    control: &LocalExecutionControl,
    f: impl FnOnce(&mut LocalWhisperEngine) -> Result<R>,
) -> Result<R> {
    let lock_started = Instant::now();
    let mut guard = acquire_controlled(slot(), control)?;
    let _pass_witness = PassWitness::arm();
    let lock_wait_ms = lock_started.elapsed().as_millis() as u64;
    let mut model_load_ms = 0u64;
    let cold_load = guard.engine.is_none();
    if cold_load {
        control.check()?;
        let load_started = Instant::now();
        let (engine, identity) = load_engine()?;
        guard.engine = Some(engine);
        guard.loaded_identity = Some(identity);
        // A fresh load follows the current configuration; any armed switch is
        // satisfied by construction.
        PENDING_SWITCH.store(false, Ordering::Release);
        model_load_ms = load_started.elapsed().as_millis() as u64;
        ensure_reaper();
        record_residency_load(model_load_ms);
    }
    // Loading/native Metal calls cannot be preempted. Ownership stays here
    // until they return; expiry then prevents entering the decoder.
    control.check()?;
    super::timing::record_engine_acquire(lock_wait_ms, model_load_ms, cold_load);
    let engine = guard
        .engine
        .as_mut()
        .ok_or_else(|| anyhow!("Engine not initialized"))?;
    let result = f(engine);
    // Idle starts when the pass ends. Stamping last_used at acquire made a
    // 90s HQ file look 90s-idle the instant the lock dropped, so the 60s
    // reaper murdered candle before Overlay could paint the result.
    guard.last_used = Instant::now();
    result
}

/// Run `f` with a per-call Whisper initial prompt and the current vocabulary
/// bias installed on the engine.
///
/// The engine is shared, so the previous request state is captured and
/// restored afterwards — including when `f` fails — leaving no prompt or bias
/// bleed into the next caller.
fn with_engine_initial_prompt<R>(
    initial_prompt: Option<String>,
    f: impl FnOnce(&mut LocalWhisperEngine) -> Result<R>,
) -> Result<R> {
    let hotwords = request_vocabulary().hotwords;
    with_engine(|engine| engine.with_request(initial_prompt, hotwords, f))
}

/// Full-file decoding is deliberately prompt-free. The live A/B measured a
/// vocabulary prompt deleting roughly half the file; lexicon voice belongs to
/// bounded tail/utterance windows only.
fn file_transcription_initial_prompt() -> Option<String> {
    None
}

/// What one decode request takes from the recognizer vocabulary.
#[derive(Clone, Default)]
struct RequestVocabulary {
    hotwords: Vec<Hotword>,
    prompt: Option<String>,
}

/// How long one vocabulary snapshot serves decode requests. Live dictation
/// decodes a window every few seconds; reading the dictionary, the protected
/// terms and the agent leases for each of them would put disk work on the
/// decode path, and a dictionary edit reaching the decoder ten seconds later
/// is not noticeable.
const REQUEST_VOCABULARY_TTL: Duration = Duration::from_secs(10);

/// The recognizer vocabulary as decode requests use it, re-read at most once
/// per [`REQUEST_VOCABULARY_TTL`].
fn request_vocabulary() -> RequestVocabulary {
    static SNAPSHOT: Mutex<Option<(Instant, RequestVocabulary)>> = Mutex::new(None);
    let mut snapshot = SNAPSHOT
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    if let Some((read_at, vocabulary)) = snapshot.as_ref()
        && read_at.elapsed() < REQUEST_VOCABULARY_TTL
    {
        return vocabulary.clone();
    }
    let source = RecognizerVocabulary::load_read_only();
    let vocabulary = RequestVocabulary {
        hotwords: if hotword_bias_enabled() {
            source.whisper_hotwords()
        } else {
            Vec::new()
        },
        prompt: source.whisper_initial_prompt(),
    };
    *snapshot = Some((Instant::now(), vocabulary.clone()));
    vocabulary
}

/// The decoder bias is on unless `CODESCRIBE_WHISPER_HOTWORD_BIAS` turns it
/// off, which is how an unbiased bench or A/B run is taken.
fn hotword_bias_enabled() -> bool {
    !std::env::var("CODESCRIBE_WHISPER_HOTWORD_BIAS").is_ok_and(|value| {
        matches!(
            value.trim().to_ascii_lowercase().as_str(),
            "0" | "false" | "no" | "off" | "disabled"
        )
    })
}

/// Whether bounded windows may carry the vocabulary as a previous-context
/// prompt. Off unless the user opted in: the process environment decides
/// first, then the persisted setting.
fn window_prompt_enabled() -> bool {
    match std::env::var("CODESCRIBE_STT_INITIAL_PROMPT_ENABLED") {
        Ok(value) => matches!(value.trim(), "1" | "true" | "yes" | "on" | "enabled"),
        Err(_) => UserSettings::load()
            .stt_initial_prompt_enabled
            .unwrap_or(false),
    }
}

/// Prompt and bias for one bounded window. A prompt the caller supplies wins;
/// otherwise the vocabulary prompt applies only when the user opted in. The
/// bias terms apply either way.
fn window_request(initial_prompt: Option<String>) -> (Option<String>, Vec<Hotword>) {
    let RequestVocabulary { hotwords, prompt } = request_vocabulary();
    let prompt = initial_prompt.or_else(|| prompt.filter(|_| window_prompt_enabled()));
    (prompt, hotwords)
}

/// Initialize the global engine (call once at startup).
///
/// Embedded Whisper is the product-default truth. Runtime path resolution is a
/// deliberate fallback for no-embed builds and local recovery. Idempotent: a
/// no-op if the engine is already loaded.
pub fn init() -> Result<()> {
    #[cfg(test)]
    TEST_INIT_CALLS.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
    with_engine(|_| Ok(()))
}

#[cfg(test)]
pub(crate) fn test_init_calls() -> usize {
    TEST_INIT_CALLS.load(std::sync::atomic::Ordering::SeqCst)
}

#[cfg(test)]
pub(crate) fn test_load_calls() -> usize {
    TEST_LOAD_CALLS.load(std::sync::atomic::Ordering::SeqCst)
}

/// Check if the engine is currently loaded.
///
/// Note: with idle-unload enabled this can become `false` again after a period
/// of inactivity; the next transcription call reloads transparently.
pub fn is_initialized() -> bool {
    SLOT.get()
        .and_then(|m| m.lock().ok().map(|g| g.engine.is_some()))
        .unwrap_or(false)
}

/// Transcribe audio samples using the global engine
pub fn transcribe(samples: &[f32], sample_rate: u32, language: Option<&str>) -> Result<String> {
    Ok(transcribe_with_segments(samples, sample_rate, language)?.text)
}

/// Transcribe audio samples with segment-level timestamps.
pub fn transcribe_with_segments(
    samples: &[f32],
    sample_rate: u32,
    language: Option<&str>,
) -> Result<RawTranscript> {
    with_engine(|engine| {
        engine.transcribe_long_with_language_segments(samples, sample_rate, language)
    })
}

/// Transcribe audio samples with a per-call Whisper initial prompt.
pub fn transcribe_with_segments_with_initial_prompt(
    samples: &[f32],
    sample_rate: u32,
    language: Option<&str>,
    initial_prompt: Option<String>,
) -> Result<RawTranscript> {
    transcribe_controlled(
        samples,
        sample_rate,
        language,
        initial_prompt,
        &LocalExecutionControl::default(),
    )
}

pub(crate) fn transcribe_controlled(
    samples: &[f32],
    sample_rate: u32,
    language: Option<&str>,
    initial_prompt: Option<String>,
    control: &LocalExecutionControl,
) -> Result<RawTranscript> {
    let (initial_prompt, hotwords) = window_request(initial_prompt);
    with_engine_controlled(control, |engine| {
        engine.with_request(initial_prompt, hotwords, |engine| {
            engine.transcribe_long_controlled(samples, sample_rate, language, control)
        })
    })
}

/// L1 tail window. Phrase segments stay on the transcript. Word segments are
/// measured only when the checkpoint's alignment heads produce a DTW path.
pub(crate) fn transcribe_tail_window(
    samples: &[f32],
    sample_rate: u32,
    language: Option<&str>,
    initial_prompt: Option<String>,
    control: &LocalExecutionControl,
) -> Result<(
    RawTranscript,
    Option<Vec<crate::pipeline::contracts::TranscriptSegment>>,
)> {
    let (initial_prompt, hotwords) = window_request(initial_prompt);
    with_engine_controlled(control, |engine| {
        engine.with_request(initial_prompt, hotwords, |engine| {
            engine.transcribe_tail_window(samples, sample_rate, language, control)
        })
    })
}

/// Transcribe a file with full structured verdict (VAD stats, confidence, provenance).
pub fn transcribe_file_verdict(
    path: &std::path::Path,
    language: Option<&str>,
    options: FileTranscriptionOptions,
) -> Result<TranscriptionVerdict> {
    transcribe_file_verdict_observed(path, language, options, &mut |_| Ok(()))
}

/// Streaming observes the process-owned engine instead of creating a second model.
pub fn transcribe_file_verdict_observed(
    path: &std::path::Path,
    language: Option<&str>,
    options: FileTranscriptionOptions,
    on_segments: &mut dyn FnMut(&[crate::pipeline::contracts::TranscriptSegment]) -> Result<()>,
) -> Result<TranscriptionVerdict> {
    #[cfg(unix)]
    let (leased_path, _audio_read_lease) =
        crate::state::history::audio_retention::AudioReadLease::acquire_for_path(
            &crate::config::Config::config_dir(),
            path,
        )?;
    #[cfg(unix)]
    let path = leased_path.as_path();
    with_engine_initial_prompt(file_transcription_initial_prompt(), |engine| {
        engine.transcribe_file_with_language_observed(path, language, options, on_segments)
    })
}

/// Detect language from audio samples
pub fn detect_language(samples: &[f32], sample_rate: u32) -> Result<String> {
    with_engine(|engine| engine.detect_language(samples, sample_rate))
}

/// Whisper singleton: prompt opt-in, idle unload, model path precedence, load.
#[cfg(test)]
mod tests {
    use super::*;
    use serial_test::serial;

    use crate::test_isolation::EnvGuard;

    /// File transcription stays prompt-free by contract.
    #[test]
    #[serial]
    fn file_transcription_initial_prompt_defaults_off() {
        let _data_dir = EnvGuard::capture("CODESCRIBE_DATA_DIR");
        let _env_path = EnvGuard::capture("CODESCRIBE_ENV_PATH");
        let _prompt_enabled = EnvGuard::capture("CODESCRIBE_STT_INITIAL_PROMPT_ENABLED");
        let temp_dir = tempfile::tempdir().expect("temp data dir");

        unsafe {
            std::env::set_var("CODESCRIBE_DATA_DIR", temp_dir.path());
            std::env::remove_var("CODESCRIBE_ENV_PATH");
            std::env::remove_var("CODESCRIBE_STT_INITIAL_PROMPT_ENABLED");
        }

        assert_eq!(file_transcription_initial_prompt(), None);
    }

    /// Window opt-in must never leak into full-file transcription.
    #[test]
    #[serial]
    fn file_transcription_initial_prompt_stays_off_when_window_prompt_is_opted_in() {
        let _data_dir = EnvGuard::capture("CODESCRIBE_DATA_DIR");
        let _env_path = EnvGuard::capture("CODESCRIBE_ENV_PATH");
        let _prompt_enabled = EnvGuard::capture("CODESCRIBE_STT_INITIAL_PROMPT_ENABLED");
        let temp_dir = tempfile::tempdir().expect("temp data dir");

        unsafe {
            std::env::set_var("CODESCRIBE_DATA_DIR", temp_dir.path());
            std::env::remove_var("CODESCRIBE_ENV_PATH");
            std::env::set_var("CODESCRIBE_STT_INITIAL_PROMPT_ENABLED", "1");
        }

        assert_eq!(
            file_transcription_initial_prompt(),
            None,
            "full-file prompting is forbidden even when window prompting is enabled"
        );
    }

    /// Hard 30-minute wall after the last finished decode. Not "app looks idle".
    #[test]
    #[serial]
    fn whisper_default_ttl_is_1800() {
        let _ttl = EnvGuard::capture("CODESCRIBE_WHISPER_IDLE_UNLOAD_SECS");

        unsafe { std::env::remove_var("CODESCRIBE_WHISPER_IDLE_UNLOAD_SECS") };
        assert_eq!(
            idle_unload_after(),
            Some(Duration::from_secs(1800)),
            "normal Whisper residency must default to 30 minutes"
        );
    }

    /// Supporting GREEN guard: runtime overrides remain effective, including
    /// explicit zero as the power-user keep-warm setting.
    #[test]
    #[serial]
    fn fleet_red_whisper_effective_ttl_overrides_include_zero_keep_warm() {
        let _ttl = EnvGuard::capture("CODESCRIBE_WHISPER_IDLE_UNLOAD_SECS");

        unsafe { std::env::set_var("CODESCRIBE_WHISPER_IDLE_UNLOAD_SECS", "17") };
        assert_eq!(idle_unload_after(), Some(Duration::from_secs(17)));

        unsafe { std::env::set_var("CODESCRIBE_WHISPER_IDLE_UNLOAD_SECS", "0") };
        assert_eq!(
            idle_unload_after(),
            None,
            "explicit zero is the power-user keep-warm override"
        );
    }

    #[test]
    #[serial]
    fn whisper_residency_policy_exposes_effective_ttl_and_keep_warm() {
        let _ttl = EnvGuard::capture("CODESCRIBE_WHISPER_IDLE_UNLOAD_SECS");

        unsafe { std::env::remove_var("CODESCRIBE_WHISPER_IDLE_UNLOAD_SECS") };
        assert_eq!(
            whisper_residency_policy(),
            WhisperResidencyPolicy {
                effective_ttl_secs: 1800,
                keep_warm: false,
            }
        );

        unsafe { std::env::set_var("CODESCRIBE_WHISPER_IDLE_UNLOAD_SECS", "0") };
        assert_eq!(
            whisper_residency_policy(),
            WhisperResidencyPolicy {
                effective_ttl_secs: 0,
                keep_warm: true,
            }
        );
    }

    /// LOCAL_MODEL precedence: process env > UserSettings > env file on disk.
    #[test]
    #[serial]
    fn configured_local_model_prefers_env_then_settings_then_env_file() {
        let _data_dir = EnvGuard::capture("CODESCRIBE_DATA_DIR");
        let _local_model = EnvGuard::capture("LOCAL_MODEL");
        let temp_dir = tempfile::tempdir().expect("temp data dir");

        unsafe {
            std::env::set_var("CODESCRIBE_DATA_DIR", temp_dir.path());
            std::env::remove_var("LOCAL_MODEL");
        }

        let env_path = Config::env_path();
        std::fs::create_dir_all(env_path.parent().expect("env parent")).expect("env dir");
        std::fs::write(&env_path, "LOCAL_MODEL=env-file-model\n").expect("env file");

        assert_eq!(configured_local_model(), "env-file-model");

        let mut settings = UserSettings::load();
        settings.set_string("LOCAL_MODEL", "settings-model");
        assert_eq!(configured_local_model(), "settings-model");

        unsafe { std::env::set_var("LOCAL_MODEL", "runtime-model") };
        assert_eq!(configured_local_model(), "runtime-model");
    }

    /// Resolved model path must load; empty PCM no-op stays empty (soft-skip if no model).
    #[test]
    #[serial]
    fn test_model_path_resolution_and_real_whisper_noop_load() {
        let path = match resolve_model_path_fallback() {
            Ok(path) => path,
            Err(err) => {
                println!("No model found (expected in CI): {err:?}");
                return;
            }
        };

        assert!(path.join("tokenizer.json").exists());
        println!("Found model at: {}", path.display());

        // This is the real contract we care about in core tests:
        // if the runtime can resolve a model, Whisper must actually load and
        // survive a no-op transcription path without mocking the engine.
        let text = transcribe(&[], 16_000, Some("pl")).expect("Whisper no-op load should work");
        assert!(
            text.is_empty(),
            "empty input should stay empty after no-op load"
        );
    }

    /// Real Metal footprint of large-v3-turbo: after load, after ≥60 s of
    /// speech in the capture plan's 9 s windows, and after `reclaim_metal_buffer_pool`
    /// with the weights still resident.
    ///
    /// Ignored because it loads the on-disk Whisper weights and decodes about
    /// a minute of audio. Skip reason when the model file is absent is printed
    /// before return. Run with `--ignored`.
    #[test]
    #[serial]
    fn whisper_metal_pool_footprint_with_resident_weights() {
        let _ttl = EnvGuard::capture("CODESCRIBE_WHISPER_IDLE_UNLOAD_SECS");
        // Keep the weights resident for the whole measurement. The reaper's
        // 30-minute unload must not race this bench.
        unsafe { std::env::set_var("CODESCRIBE_WHISPER_IDLE_UNLOAD_SECS", "0") };

        let model = match resolve_model_path_fallback() {
            Ok(path) => path,
            Err(err) => {
                println!(
                    "skip: whisper model file absent ({err:#}) — named reason: runtime Whisper weights are not installed"
                );
                return;
            }
        };
        if !model.join("weights.safetensors").is_file()
            && !model.join("model.safetensors").is_file()
        {
            println!(
                "skip: whisper model file absent at {} — named reason: weights file missing",
                model.display()
            );
            return;
        }

        let pcm = match relay_speech_pcm() {
            Some(pcm) => pcm,
            None => {
                println!(
                    "skip: speech fixture absent — named reason: tests/assets/synthetic_speech_tts.wav is missing or silent"
                );
                return;
            }
        };

        let window = 9 * 16_000;
        let mut plan = crate::pipeline::streaming::layer1_window::CaptureWindowPlan::new(
            "resident-pool-proof".into(),
            1,
            16_000,
        );
        let mut windows = 0;
        let covered = 60 * 16_000;
        assert!(pcm.len() >= covered, "fixture must cover at least 60 s");

        init().expect("Whisper weights load");
        assert!(is_initialized(), "weights resident after load");
        let after_load = crate::memory::phys_footprint_bytes().expect("phys_footprint after load");

        let control = LocalExecutionControl::default();
        let mut first_text = String::new();
        while let Some(range) = plan.next_due(covered as u64, true) {
            let (transcript, _) = transcribe_tail_window(
                &pcm[range.sample_start as usize..range.sample_end as usize],
                16_000,
                Some("pl"),
                None,
                &control,
            )
            .expect("Relay window decode");
            if windows == 0 {
                first_text = transcript.text;
            }
            assert!(plan.account(&range));
            windows += 1;
        }
        assert_eq!(windows, 18);
        assert!(plan.is_finished());
        assert!(
            !first_text.trim().is_empty(),
            "first 9 s window produced no text; the fixture did not exercise a decode"
        );
        let after_decode =
            crate::memory::phys_footprint_bytes().expect("phys_footprint after decode");
        // Same wait as the post-prune sample, with the pool still untouched,
        // so a later drop can be told apart from the process just settling.
        std::thread::sleep(Duration::from_secs(2));
        let after_decode_settled =
            crate::memory::phys_footprint_bytes().expect("phys_footprint after decode settled");

        {
            let guard = slot().lock().expect("whisper slot");
            assert!(
                guard.engine.is_some(),
                "prune must run while the weights are still loaded"
            );
            let device = super::super::engine::cached_process_device()
                .expect("process Metal device after a resident load");
            crate::memory::reclaim_metal_buffer_pool(&device);
            assert!(guard.engine.is_some(), "prune must not drop the weights");
        }
        assert!(is_initialized(), "weights still resident after prune");
        let after_prune =
            crate::memory::phys_footprint_bytes().expect("phys_footprint after prune");
        std::thread::sleep(Duration::from_secs(2));
        let after_prune_settled =
            crate::memory::phys_footprint_bytes().expect("phys_footprint after prune settled");

        let (again, _) = transcribe_tail_window(&pcm[..window], 16_000, Some("pl"), None, &control)
            .expect("decode after prune");
        assert_eq!(
            again.text, first_text,
            "decode after a resident-weight prune diverged from the pre-prune decode"
        );

        let reclaimed = after_decode_settled.saturating_sub(after_prune_settled);
        println!(
            "WHISPER_METAL_FOOTPRINT after_load_bytes={after_load} after_decode_bytes={after_decode} after_decode_settled_bytes={after_decode_settled} after_prune_bytes={after_prune} after_prune_settled_bytes={after_prune_settled} reclaimed_vs_settled_decode_bytes={reclaimed} windows={windows} window_samples={window} weights_still_loaded=true"
        );
    }

    /// Tile the checked-in 16 kHz mono speech clip out to at least 60 s.
    fn relay_speech_pcm() -> Option<Vec<f32>> {
        let path = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../tests/assets/synthetic_speech_tts.wav");
        let mut reader = hound::WavReader::open(path).ok()?;
        let spec = reader.spec();
        if spec.channels != 1 || spec.sample_rate != 16_000 {
            return None;
        }
        let samples = reader
            .samples::<i16>()
            .collect::<Result<Vec<_>, _>>()
            .ok()?;
        if samples.is_empty() {
            return None;
        }
        let pcm: Vec<f32> = samples
            .into_iter()
            .map(|sample| f32::from(sample) / f32::from(i16::MAX))
            .collect();
        let energy: f32 = pcm.iter().map(|sample| sample * sample).sum();
        let rms = (energy / pcm.len() as f32).sqrt();
        if rms < 0.01 {
            return None;
        }
        let mut tiled = Vec::new();
        while tiled.len() < 60 * 16_000 {
            tiled.extend_from_slice(&pcm);
        }
        Some(tiled)
    }
}

#[cfg(test)]
mod pass_witness_tests {
    use super::*;

    const OVERDUE_MS: u64 = PASS_OVERDUE_AFTER.as_millis() as u64;
    const REWARN_MS: u64 = PASS_OVERDUE_REWARN_EVERY.as_millis() as u64;

    #[test]
    fn idle_slot_never_reports() {
        assert_eq!(overdue_report_due(0, 0, 1_000_000), None);
    }

    #[test]
    fn pass_under_threshold_never_reports() {
        let held_since = 1_000;
        let now = held_since + OVERDUE_MS - 1;
        assert_eq!(overdue_report_due(held_since, 0, now), None);
    }

    #[test]
    fn overdue_pass_reports_held_duration() {
        let held_since = 1_000;
        let now = held_since + OVERDUE_MS;
        assert_eq!(overdue_report_due(held_since, 0, now), Some(OVERDUE_MS));
    }

    #[test]
    fn rewarn_window_suppresses_then_releases() {
        let held_since = 1_000;
        let first_warn = held_since + OVERDUE_MS;
        let inside_window = first_warn + REWARN_MS - 1;
        assert_eq!(
            overdue_report_due(held_since, first_warn, inside_window),
            None
        );
        let past_window = first_warn + REWARN_MS;
        assert_eq!(
            overdue_report_due(held_since, first_warn, past_window),
            Some(past_window - held_since)
        );
    }
}

#[cfg(test)]
mod local_execution_contention_tests {
    use super::*;

    #[test]
    fn cancelled_and_expired_waiters_exit_before_foreign_holder_release() {
        for expire in [false, true] {
            // The exact acquisition helper used by the singleton, with a
            // separately held slot. No process-global engine/model fixture.
            let held = std::sync::Arc::new(Mutex::new("foreign prompt/cache"));
            let holder_slot = std::sync::Arc::clone(&held);
            let (held_tx, held_rx) = std::sync::mpsc::channel();
            let (release_tx, release_rx) = std::sync::mpsc::channel();
            let holder = std::thread::spawn(move || {
                let guard = holder_slot.lock().unwrap();
                held_tx.send(()).unwrap();
                release_rx.recv().unwrap();
                assert_eq!(*guard, "foreign prompt/cache");
            });
            held_rx.recv().unwrap();
            let control = LocalExecutionControl::default();
            let waiter_control = control.clone();
            let waiter_slot = std::sync::Arc::clone(&held);
            let (started_tx, started_rx) = std::sync::mpsc::channel();
            let (done_tx, done_rx) = std::sync::mpsc::channel();
            let waiter = std::thread::spawn(move || {
                started_tx.send(()).unwrap();
                let result = acquire_controlled(&waiter_slot, &waiter_control);
                done_tx.send(result.is_err()).unwrap();
            });
            started_rx.recv().unwrap();
            if expire {
                control.limit_until(Instant::now());
            } else {
                control.cancel();
            }
            // Release even on failure so the falsifier itself cannot strand a
            // native thread when an assertion fails.
            let result = done_rx.recv_timeout(Duration::from_secs(1));
            release_tx.send(()).unwrap();
            holder.join().unwrap();
            waiter.join().unwrap();
            assert!(result.unwrap());
            assert_eq!(*held.lock().unwrap(), "foreign prompt/cache");
            assert!(acquire_controlled(&held, &control).is_err());
            assert!(acquire_controlled(&held, &LocalExecutionControl::default()).is_ok());
        }
    }
}

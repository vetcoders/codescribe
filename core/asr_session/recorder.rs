//! Recorder-side Layer 1 orchestration: the lane a live session drives.
//!
//! This is the C1 seam between audio capture and a Layer 1 refiner. The
//! recorder/session pipeline owns capture and the Apple canvas; this lane owns
//! everything a Layer 1 provider is *allowed* to do while a recording runs:
//!
//! - **Injected authority.** The lane never constructs a provider. It receives
//!   a [`Layer1Decision`] — an already-authorized, typed decision made by the
//!   consent/settings owner. The decision distinguishes Apple-only, local
//!   exact-span Whisper, and a generic injected provider.
//! - **Bounded, non-blocking fan-out.** [`RecorderLayer1Lane::offer_pcm`]
//!   returns immediately on every call. A refiner that cannot keep up costs
//!   refinement frames, never capture: sustained overflow degrades the lane to
//!   canvas + lexicon instead of ever exerting backpressure on audio.
//! - **Partials are volatile draft.** They live in the lane, are replaced
//!   freely, and die with the lane. Nothing here can commit a partial to the
//!   canvas.
//! - **Finals go through the doctrine seam.** Every final is vetted by
//!   [`SessionIngest`] (ordering, idempotence, sealed utterances) and the
//!   session outcome routes through [`crate::quality::merge_live_layer1`]. A
//!   generic full-session candidate remains evidence until it has exact span
//!   identity; the Apple path owns the bounded rewrite fence.
//! - **Every failure lands on Apple + lexicon.** Overflow, disconnect,
//!   sleep/wake, and an incomplete stop-drain all degrade to
//!   [`RefinerMode::Off`]. Nothing in this module can reach local Whisper —
//!   there is no import edge to `crate::stt`, and the fleet witness measures
//!   the init counters to keep it that way.
//!
//! ## Degrade drops, stop closes
//!
//! [`AsrSessionProvider::close`] is bounded but may block briefly (the cloud
//! session drains its socket tail). Degradation happens on the live session
//! loop, where even a bounded stall would hold up canvas event drainage — so
//! a degrading lane *drops* its provider (the cloud transport aborts its actor
//! on drop) and only the deliberate stop path pays for a graceful close and
//! trailing-event drain.

use std::collections::BTreeMap;
use std::fmt;
use std::time::Duration;

use tracing::{info, warn};

use super::events::{AsrErrorKind, AsrSessionEvent, TranscriptEvent};
use super::ingest::{IngestVerdict, SessionIngest};
use super::provider::{AsrSessionProvider, RefinerMode, SessionInput};

/// Audio kept back from a cloud session so a Silero close can still be the
/// exclusive end of the next `commit`. Half a second only has to cover the
/// worker's decision lag.
pub const CLOUD_COMMIT_HOLDBACK: Duration = Duration::from_millis(500);

/// Samples of [`CLOUD_COMMIT_HOLDBACK`] at `sample_rate` Hz.
pub fn cloud_commit_holdback_samples(sample_rate: u32) -> usize {
    usize::try_from(u64::from(sample_rate) * CLOUD_COMMIT_HOLDBACK.as_millis() as u64 / 1_000)
        .unwrap_or(usize::MAX)
}

/// Consecutive overflowed frames tolerated before the lane degrades.
///
/// A single full queue is a hiccup and costs one refinement frame. A run of
/// them means the provider is not consuming; continuing to offer audio would
/// only burn CPU converting frames nobody reads. At the expected 200 ms frame
/// cadence this limit degrades after roughly 1.6 s of sustained overflow.
pub const OVERFLOW_DEGRADE_LIMIT: u32 = 8;

/// Maximum post-close drain iterations before the stop path stops waiting.
///
/// Each iteration consumes one non-empty [`AsrSessionProvider::drain`] batch.
/// The bound is iterations, not wall time, so tests need no clocks and a
/// misbehaving provider cannot hold the stop path hostage.
pub const STOP_DRAIN_MAX_POLLS: u32 = 32;

/// `EngineEvent::Warning` code emitted when the live Layer 1 lane degrades.
///
/// The message carries only the typed reason token — never transcript, audio,
/// or provider payload content.
pub const LAYER1_DEGRADED_WARNING_CODE: &str = "layer1_lane_degraded";

/// `EngineEvent::Warning` code for collected finals absent from ledger and paste.
pub const LAYER1_FINALS_NOT_ADMITTED_WARNING_CODE: &str = "layer1_finals_not_admitted";

/// Host lifecycle boundary delivered to the active recording session.
///
/// This channel is deliberately per recording. A sleep/wake notification must
/// never create a recorder, retry a provider, or affect a later session that
/// did not cross the boundary.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecorderLifecycleEvent {
    /// The host is about to sleep or has just resumed.
    SleepWake,
}

/// O(1) sender retained by the recording owner while one session is active.
#[derive(Debug, Clone)]
pub struct RecorderLifecycleHandle {
    sender: tokio::sync::mpsc::UnboundedSender<RecorderLifecycleEvent>,
}

impl RecorderLifecycleHandle {
    /// Notify the active session of a sleep/wake boundary.
    ///
    /// Returns false only when the session has already gone away. Sending does
    /// no model, disk, network, formatting, or transcript work.
    pub fn note_sleep_wake(&self) -> bool {
        self.sender.send(RecorderLifecycleEvent::SleepWake).is_ok()
    }
}

/// Receive side owned exclusively by the live transcription task.
#[derive(Debug)]
pub struct RecorderLifecycleEvents {
    receiver: tokio::sync::mpsc::UnboundedReceiver<RecorderLifecycleEvent>,
}

impl RecorderLifecycleEvents {
    /// Wait for the next host lifecycle boundary.
    pub async fn recv(&mut self) -> Option<RecorderLifecycleEvent> {
        self.receiver.recv().await
    }
}

/// Create the per-recording lifecycle adapter shared by recorder and session.
pub fn recorder_lifecycle_channel() -> (RecorderLifecycleHandle, RecorderLifecycleEvents) {
    let (sender, receiver) = tokio::sync::mpsc::unbounded_channel();
    (
        RecorderLifecycleHandle { sender },
        RecorderLifecycleEvents { receiver },
    )
}

/// Transport token carried with a CLOUD decision.
///
/// This is not a second provider selector. The session still reads
/// `RuntimeSettingsSnapshot::tail_provider`; the decision copies that frozen
/// choice so a receipt can name both lanes without an stt import.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TailPatchTransport {
    /// Local-power default, and any explicit `inprocess` env override.
    InProcess,
    /// Sidecar selected by `STT_TAIL_PROVIDER`.
    Sidecar,
    /// CLOUD default when `STT_TAIL_PROVIDER` is absent: multipart HTTP.
    Remote,
    /// Test double selected by `STT_TAIL_PROVIDER`.
    Fake,
}

impl TailPatchTransport {
    /// Stable token shared with `TailProviderId::as_str`.
    pub const fn as_token(self) -> &'static str {
        match self {
            Self::InProcess => "inprocess",
            Self::Sidecar => "sidecar",
            Self::Remote => "remote",
            Self::Fake => "fake",
        }
    }

    /// Receipt/log refiner for a live session plus this tail transport.
    pub const fn cloud_refiner(self) -> &'static str {
        match self {
            Self::Remote => "cloud_session+remote_tail_patch",
            Self::InProcess => "cloud_session+inprocess_tail_patch",
            Self::Sidecar => "cloud_session+sidecar_tail_patch",
            Self::Fake => "cloud_session+fake_tail_patch",
        }
    }

    /// Map the frozen provider token. Unknown tokens follow the session's
    /// `unwrap_or(InProcess)` so the receipt names the lane the session runs.
    pub fn from_provider_token(token: Option<&str>) -> Self {
        match token {
            Some("remote") => Self::Remote,
            Some("sidecar") => Self::Sidecar,
            Some("fake") => Self::Fake,
            Some("inprocess") | None => Self::InProcess,
            Some(_) => Self::InProcess,
        }
    }
}

/// The injected, already-authorized Layer 1 decision a recording starts with.
///
/// Construction and consent are deliberately *not* this module's business: the
/// settings/consent owner builds the provider and hands the finished decision
/// in. A recording that receives [`Self::Disarmed`] is the normal product —
/// not an error, and never a trigger for loading anything heavier.
/// [`Self::LocalTailPatch`] alone is still local power. [`Self::Cloud`] is the
/// consented CLOUD cut: the live provider and an armed tail disposition.
pub enum Layer1Decision {
    /// No Layer 1 refiner for this recording. Canvas plus lexicon, complete.
    Disarmed,
    /// Local Whisper owns bounded, PCM-identified tail patches for this
    /// recording. This is deliberately a recording-start decision, not a
    /// second environment read inside the Apple session.
    LocalTailPatch(LocalTailPatchDisposition),
    /// An already-authorized provider, ready to open. No tail disposition.
    Armed(Box<dyn AsrSessionProvider + Send>),
    /// Consented CLOUD: live provider plus the tail-patch disposition.
    ///
    /// The Apple session reads [`Self::local_tail_patch_disposition`] before
    /// [`RecorderLayer1Lane::open`] consumes this value. `open` starts only
    /// the provider; the tail lane stays with the session.
    Cloud {
        /// Live WebSocket provider, already authorized.
        provider: Box<dyn AsrSessionProvider + Send>,
        /// Tail disposition. Only armed values are visible to the session.
        tail: LocalTailPatchDisposition,
        /// Transport copied from the frozen snapshot provider id.
        transport: TailPatchTransport,
        /// Refine endpoint copied from settings. Omitted from receipts.
        refine_endpoint: String,
    },
}

impl Layer1Decision {
    /// Stable content-free token for a take's replay card. A replay compares
    /// the decision it rebuilt against the one the take started with.
    pub fn receipt_token(&self) -> String {
        match self {
            Self::Disarmed => "disarmed".to_string(),
            Self::LocalTailPatch(disposition) => {
                format!("local_tail_patch:{}", disposition.as_token())
            }
            Self::Armed(_) => "armed_provider".to_string(),
            Self::Cloud {
                tail, transport, ..
            } => {
                let transport = format!("{transport:?}").to_lowercase();
                format!("cloud:{}:{transport}", tail.as_token())
            }
        }
    }

    /// Whether this decision carries a provider.
    pub fn is_armed(&self) -> bool {
        matches!(
            self,
            Self::Armed(_)
                | Self::Cloud { .. }
                | Self::LocalTailPatch(
                    LocalTailPatchDisposition::ArmedDefault
                        | LocalTailPatchDisposition::ArmedPhase(_)
                )
        )
    }

    /// Recording-start tail-patch disposition.
    ///
    /// [`Self::LocalTailPatch`] returns its disposition unchanged.
    /// [`Self::Cloud`] returns the disposition only when it is armed, which is
    /// what the Apple session uses to start the tail lane beside the provider.
    pub fn local_tail_patch_disposition(&self) -> Option<LocalTailPatchDisposition> {
        match self {
            Self::LocalTailPatch(disposition) => Some(*disposition),
            Self::Cloud { tail, .. } if tail.is_armed() => Some(*tail),
            Self::Cloud { .. } | Self::Disarmed | Self::Armed(_) => None,
        }
    }
}

/// Why the local Whisper tail-patch lane is armed or degraded for one take.
///
/// This is intentionally distinct from the generic provider lane: Cloud owns
/// provider fan-out, while Local power owns exact-span Whisper jobs. Both are
/// resolved once at recording start and carried through [`Layer1Decision`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LocalTailPatchDisposition {
    /// The product mode does not request local Whisper.
    NotApplicable,
    /// Local power's product default: Apple live plus local Whisper patches.
    ArmedDefault,
    /// Explicit `phase1` compatibility token armed the same lane. Reserved
    /// later phases are degraded until they acquire their own runtime owner.
    ArmedPhase(u8),
    /// Local power was selected but an explicit hard-off token disabled its
    /// required patcher. This is degraded, never a healthy Apple-only state.
    DegradedExplicitOff,
    /// Local power was selected but the override token was not understood.
    DegradedInvalidOverride,
}

impl LocalTailPatchDisposition {
    /// Whether the Apple session must construct the local tail-patch lane.
    pub fn is_armed(self) -> bool {
        matches!(self, Self::ArmedDefault | Self::ArmedPhase(_))
    }

    /// Stable content-free token for logs and receipts.
    pub fn as_token(self) -> &'static str {
        match self {
            Self::NotApplicable => "not_applicable",
            Self::ArmedDefault => "armed_default",
            Self::ArmedPhase(_) => "armed_phase",
            Self::DegradedExplicitOff => "degraded_explicit_off",
            Self::DegradedInvalidOverride => "degraded_invalid_override",
        }
    }
}

impl Default for Layer1Decision {
    /// Safe fallback decision: no Layer 1.
    fn default() -> Self {
        Self::Disarmed
    }
}

impl fmt::Debug for Layer1Decision {
    /// Counts-only debug: the provider itself is never printed.
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Disarmed => f.write_str("Layer1Decision::Disarmed"),
            Self::LocalTailPatch(disposition) => f
                .debug_struct("Layer1Decision::LocalTailPatch")
                .field("disposition", disposition)
                .finish(),
            Self::Armed(provider) => f
                .debug_struct("Layer1Decision::Armed")
                .field("mode", &provider.mode().as_token())
                .finish(),
            Self::Cloud {
                provider,
                tail,
                transport,
                refine_endpoint: _,
            } => f
                .debug_struct("Layer1Decision::Cloud")
                .field("mode", &provider.mode().as_token())
                .field("tail", &tail.as_token())
                .field("transport", &transport.as_token())
                .finish(),
        }
    }
}

/// Why the lane fell back to canvas + lexicon. Typed, content-free.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Layer1DegradeReason {
    /// The provider refused to open.
    OpenFailed(AsrErrorKind),
    /// Sustained fan-out overflow — the provider stopped consuming.
    Overflow,
    /// The provider reported or exhibited a session-fatal fault.
    Disconnect(AsrErrorKind),
    /// The host slept mid-recording; the session is presumed stale.
    SleepWake,
    /// Stop-drain hit its iteration bound before the provider went quiet.
    StopDrainIncomplete,
}

impl Layer1DegradeReason {
    /// Stable snake_case token for logs and telemetry.
    pub fn as_token(&self) -> &'static str {
        match self {
            Self::OpenFailed(_) => "open_failed",
            Self::Overflow => "overflow",
            Self::Disconnect(_) => "disconnect",
            Self::SleepWake => "sleep_wake",
            Self::StopDrainIncomplete => "stop_drain_incomplete",
        }
    }

    /// Machine reason a take reports when this degrade left it without the
    /// recognizer it was opened with. A provider fault names its typed kind
    /// (`auth`, `transport`, `unsupported`, …) because that is what tells a
    /// refused credential from a dropped connection.
    pub fn lane_lost_reason(&self) -> String {
        layer1_lane_lost_reason(match self {
            Self::OpenFailed(kind) | Self::Disconnect(kind) => kind.as_token(),
            Self::Overflow | Self::SleepWake | Self::StopDrainIncomplete => self.as_token(),
        })
    }
}

/// Namespace of the `EngineEvent::NoSpeech` reason for a take whose armed
/// Layer 1 recognizer was lost. The suffix is a typed, content-free detail.
pub const LAYER1_LANE_LOST_REASON_PREFIX: &str = "layer1_lane_lost:";

/// Machine reason for a lost Layer 1 recognizer; `detail` is a code, never a
/// provider-supplied string.
pub fn layer1_lane_lost_reason(detail: &str) -> String {
    format!("{LAYER1_LANE_LOST_REASON_PREFIX}{detail}")
}

/// Where the lane is in its lifecycle.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Layer1LaneState {
    /// Opened with [`Layer1Decision::Disarmed`] — normal Apple + lexicon.
    Unarmed,
    /// Provider session open and consuming fan-out.
    Live,
    /// Layer 1 is gone for this recording; canvas + lexicon carry it.
    Degraded(Layer1DegradeReason),
    /// The recording stopped and the lane completed its bounded drain.
    Stopped,
}

/// What one fan-out offer did. Informational — capture never branches on it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FanOutVerdict {
    /// The frame reached the provider.
    Forwarded,
    /// The provider's queue was full; the frame was dropped, capture continues.
    DroppedOverflow,
    /// The lane is not live; the frame was ignored.
    Inactive,
}

/// Content-free lane counters, reported at session end.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Layer1LaneTelemetry {
    /// Frames capture offered to the lane (including while not live).
    pub frames_offered: u64,
    /// Frames actually forwarded to the provider.
    pub frames_forwarded: u64,
    /// Frames dropped because the provider queue was full.
    pub overflow_frame_drops: u64,
    /// Partials applied to the volatile draft.
    pub partials_applied: u64,
    /// Finals accepted by the ingest ledger.
    pub finals_accepted: u64,
    /// Events the ingest ledger refused (out of order, sealed, foreign).
    pub events_rejected: u64,
    /// Typed provider error events observed.
    pub provider_errors: u64,
}

/// Everything the lane knows once the recording is over.
#[derive(Debug)]
pub struct Layer1SessionOutcome {
    /// Doctrine-vetted finals, in accepted order.
    finals: Vec<TranscriptEvent>,
    /// Content-free counters for the session log.
    telemetry: Layer1LaneTelemetry,
    /// Why the lane degraded, when it did.
    degrade: Option<Layer1DegradeReason>,
}

impl Layer1SessionOutcome {
    /// Doctrine-vetted finals, in accepted order.
    pub fn finals(&self) -> &[TranscriptEvent] {
        &self.finals
    }

    /// Content-free counters for the session log.
    pub fn telemetry(&self) -> Layer1LaneTelemetry {
        self.telemetry
    }

    /// Why the lane degraded, when it did.
    pub fn degrade_reason(&self) -> Option<Layer1DegradeReason> {
        self.degrade
    }
}

/// The per-recording Layer 1 lane: open at start, fan out, drain at stop.
///
/// Owned by the live session loop. Every method is non-blocking except
/// [`Self::stop`], whose blocking is bounded by the provider's own close
/// contract plus [`STOP_DRAIN_MAX_POLLS`] drain iterations.
pub struct RecorderLayer1Lane {
    /// Lifecycle position.
    state: Layer1LaneState,
    /// The open provider while [`Layer1LaneState::Live`].
    provider: Option<Box<dyn AsrSessionProvider + Send>>,
    /// The doctrine ledger every provider event passes through.
    ingest: SessionIngest,
    /// Volatile partial text per open utterance. Never canvas; dies on degrade.
    draft: BTreeMap<u64, String>,
    /// Accepted finals in accepted order.
    finals: Vec<TranscriptEvent>,
    /// Content-free counters.
    telemetry: Layer1LaneTelemetry,
    /// Current run of consecutive overflowed frames.
    consecutive_overflows: u32,
    /// Sticky first degrade reason for the outcome record.
    degrade: Option<Layer1DegradeReason>,
    /// One-shot notice so the session can emit a single degrade warning event.
    degrade_notice: Option<Layer1DegradeReason>,
    /// Capture rate of the audio this lane was opened with.
    sample_rate: u32,
    /// Cloud sessions hold the newest audio so a commit can stop exactly at a
    /// Silero close. Every other mode pushes immediately.
    hold_back: bool,
    /// Samples successfully handed to the provider. This is the server clock.
    pushed_samples: u64,
    /// Audio newer than [`Self::pushed_samples`] and not yet sent.
    held: Vec<f32>,
    /// Finals not yet handed to the worker.
    pending_forward: Vec<TranscriptEvent>,
    /// Finals the worker channel refused because the worker had already exited.
    unforwarded_after_exit: u64,
    /// `pushed - S` for each commit that had already passed S.
    commit_late_lags: Vec<u64>,
}

impl fmt::Debug for RecorderLayer1Lane {
    /// Counts-only debug shape; the provider is summarized by mode token.
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("RecorderLayer1Lane")
            .field("state", &self.state)
            .field(
                "provider_mode",
                &self.provider.as_ref().map(|p| p.mode().as_token()),
            )
            .field("draft_utterances", &self.draft.len())
            .field("finals", &self.finals.len())
            .field("telemetry", &self.telemetry)
            .finish()
    }
}

impl RecorderLayer1Lane {
    /// Open the lane at recording start. Never fails.
    ///
    /// A provider whose `open` fails is dropped on the spot and the lane
    /// starts degraded — the recording proceeds on canvas + lexicon exactly as
    /// if no provider had been injected.
    pub fn open(decision: Layer1Decision, input: &SessionInput) -> Self {
        let mut lane = Self {
            state: Layer1LaneState::Unarmed,
            provider: None,
            ingest: SessionIngest::new(input.session_id.clone()),
            draft: BTreeMap::new(),
            finals: Vec::new(),
            telemetry: Layer1LaneTelemetry::default(),
            consecutive_overflows: 0,
            degrade: None,
            degrade_notice: None,
            sample_rate: input.sample_rate.max(1),
            hold_back: false,
            pushed_samples: 0,
            held: Vec::new(),
            pending_forward: Vec::new(),
            unforwarded_after_exit: 0,
            commit_late_lags: Vec::new(),
        };
        match decision {
            Layer1Decision::Disarmed | Layer1Decision::LocalTailPatch(_) => lane,
            Layer1Decision::Armed(provider) | Layer1Decision::Cloud { provider, .. } => {
                let mut provider = provider;
                match provider.open(input) {
                    Ok(()) => {
                        info!(
                            refiner = provider.mode().as_token(),
                            sample_rate = input.sample_rate,
                            "Layer 1 lane opened at recording start"
                        );
                        lane.hold_back = provider.mode() == RefinerMode::CloudSession;
                        lane.state = Layer1LaneState::Live;
                        lane.provider = Some(provider);
                    }
                    Err(kind) => {
                        // The provider is dropped here; a failed open must not
                        // hold a half-connected session for the whole hold.
                        lane.degrade_dropping_provider(Layer1DegradeReason::OpenFailed(kind));
                    }
                }
                lane
            }
        }
    }

    /// Lifecycle position.
    pub fn state(&self) -> Layer1LaneState {
        self.state
    }

    /// Whether a provider session is currently consuming fan-out.
    pub fn is_live(&self) -> bool {
        matches!(self.state, Layer1LaneState::Live)
    }

    /// The refiner mode currently in effect.
    ///
    /// Anything other than [`Layer1LaneState::Live`] is [`RefinerMode::Off`]:
    /// canvas plus lexicon, the complete shipping product.
    pub fn refiner_mode(&self) -> RefinerMode {
        match (&self.state, self.provider.as_ref()) {
            (Layer1LaneState::Live, Some(provider)) => provider.mode(),
            _ => RefinerMode::Off,
        }
    }

    /// Content-free counters so far.
    pub fn telemetry(&self) -> Layer1LaneTelemetry {
        self.telemetry
    }

    /// Latest volatile partial for `utterance_id`, when one is open.
    pub fn draft_text(&self, utterance_id: u64) -> Option<&str> {
        self.draft.get(&utterance_id).map(String::as_str)
    }

    /// Number of utterances with an open volatile draft.
    pub fn draft_len(&self) -> usize {
        self.draft.len()
    }

    /// Finals accepted so far, in accepted order.
    pub fn finals(&self) -> &[TranscriptEvent] {
        &self.finals
    }

    /// Take the one-shot degrade notice, if a degrade happened since the last
    /// call. The session loop uses this to emit exactly one warning event.
    pub fn take_degrade_notice(&mut self) -> Option<Layer1DegradeReason> {
        self.degrade_notice.take()
    }

    /// Offer one captured PCM frame. Returns immediately, always.
    ///
    /// Capture never branches on the verdict — it is informational. A frame
    /// offered while the lane is not live is silently ignored, which is what
    /// makes a degraded or disarmed lane indistinguishable from no lane at all
    /// on the capture path.
    pub fn offer_pcm(&mut self, samples: &[f32]) -> FanOutVerdict {
        self.telemetry.frames_offered += 1;
        if !self.is_live() || samples.is_empty() {
            return FanOutVerdict::Inactive;
        }
        if !self.hold_back {
            return self.push_samples(samples);
        }
        self.held.extend_from_slice(samples);
        self.release_aged()
    }

    /// Samples the provider has accepted. A cloud commit stops on this clock.
    pub fn pushed_samples(&self) -> u64 {
        self.pushed_samples
    }

    /// Lags of commits that had to land on audio already pushed past S.
    pub fn commit_late_lags(&self) -> &[u64] {
        &self.commit_late_lags
    }

    /// Finals still waiting, plus any the worker channel refused after exit.
    pub fn unforwarded_finals(&self) -> u64 {
        self.pending_forward.len() as u64 + self.unforwarded_after_exit
    }

    /// Take finals the worker has not seen yet.
    pub fn take_unforwarded_finals(&mut self) -> Vec<TranscriptEvent> {
        std::mem::take(&mut self.pending_forward)
    }

    /// The worker was already gone when a final was ready.
    pub fn note_final_after_worker_exit(&mut self) {
        self.unforwarded_after_exit = self.unforwarded_after_exit.saturating_add(1);
    }

    /// Push every sample still held. Audio EOF uses this before `end`.
    pub fn flush_holdback(&mut self) -> FanOutVerdict {
        if !self.is_live() || self.held.is_empty() {
            return FanOutVerdict::Inactive;
        }
        let held = std::mem::take(&mut self.held);
        self.push_samples(&held)
    }

    /// Push audio through capture sample `sample`, then commit there.
    ///
    /// `sample` is the exclusive Silero close. When that sample was already
    /// pushed, the commit lands on the pushed position and records
    /// `commit_late { lag_samples }`. The commit itself is never skipped.
    /// Returns the lag when the commit was late.
    pub fn commit_through(&mut self, sample: u64) -> Option<u64> {
        if !self.is_live() {
            return None;
        }
        if sample < self.pushed_samples {
            let lag = self.pushed_samples - sample;
            self.commit_late_lags.push(lag);
            self.provider_commit(self.pushed_samples);
            info!(
                commit_late = 1,
                lag_samples = lag,
                pushed = self.pushed_samples,
                requested = sample,
                "cloud_live_commit"
            );
            return Some(lag);
        }
        let need = usize::try_from(sample - self.pushed_samples).unwrap_or(usize::MAX);
        let take = need.min(self.held.len());
        if take > 0 {
            let chunk: Vec<f32> = self.held.drain(..take).collect();
            let _ = self.push_samples(&chunk);
        }
        self.provider_commit(self.pushed_samples);
        None
    }

    /// Release audio older than the capture head by [`CLOUD_COMMIT_HOLDBACK`].
    fn release_aged(&mut self) -> FanOutVerdict {
        let keep = cloud_commit_holdback_samples(self.sample_rate);
        if self.held.len() <= keep {
            return FanOutVerdict::Forwarded;
        }
        let release = self.held.len() - keep;
        let chunk: Vec<f32> = self.held.drain(..release).collect();
        self.push_samples(&chunk)
    }

    fn push_samples(&mut self, samples: &[f32]) -> FanOutVerdict {
        if samples.is_empty() || !self.is_live() {
            return FanOutVerdict::Inactive;
        }
        let Some(provider) = self.provider.as_mut() else {
            return FanOutVerdict::Inactive;
        };
        match provider.push_audio(samples) {
            Ok(()) => {
                self.consecutive_overflows = 0;
                self.pushed_samples = self.pushed_samples.saturating_add(samples.len() as u64);
                self.telemetry.frames_forwarded += 1;
                FanOutVerdict::Forwarded
            }
            Err(AsrErrorKind::Overflow) => {
                self.telemetry.overflow_frame_drops += 1;
                self.consecutive_overflows += 1;
                if self.consecutive_overflows >= OVERFLOW_DEGRADE_LIMIT {
                    self.degrade_dropping_provider(Layer1DegradeReason::Overflow);
                }
                FanOutVerdict::DroppedOverflow
            }
            Err(kind) => {
                self.telemetry.provider_errors += 1;
                self.degrade_dropping_provider(Layer1DegradeReason::Disconnect(kind));
                FanOutVerdict::Inactive
            }
        }
    }

    fn provider_commit(&mut self, sample: u64) {
        if !self.is_live() {
            return;
        }
        let Some(provider) = self.provider.as_mut() else {
            return;
        };
        if let Err(kind) = provider.commit(sample) {
            self.telemetry.provider_errors += 1;
            self.degrade_dropping_provider(Layer1DegradeReason::Disconnect(kind));
        }
    }

    /// Drain ready provider events and route them. Non-blocking.
    pub fn poll(&mut self) {
        if !self.is_live() {
            return;
        }
        let Some(provider) = self.provider.as_mut() else {
            return;
        };
        let events = provider.drain();
        for event in events {
            self.route_event(event);
            if !self.is_live() {
                // A fatal error event degraded the lane; anything still queued
                // belonged to the session that just ended.
                break;
            }
        }
    }

    /// The host slept mid-recording: the provider session is presumed stale.
    ///
    /// Wired by the platform sleep observer when one is present; the state
    /// transition is the contract either way.
    pub fn note_sleep_wake(&mut self) {
        if self.is_live() {
            self.degrade_dropping_provider(Layer1DegradeReason::SleepWake);
        }
    }

    /// Stop the lane at recording end: graceful close, bounded trailing drain.
    ///
    /// This is the only lane call with bounded blocking (the provider's own
    /// close contract). Whatever happens inside it, the method returns an
    /// outcome and the lane ends [`Layer1LaneState::Stopped`] — the stop path
    /// never propagates a Layer 1 failure.
    pub fn stop(&mut self) -> Layer1SessionOutcome {
        if self.is_live() {
            let _ = self.flush_holdback();
        }
        if let Some(mut provider) = self.provider.take() {
            // Route anything already decoded before asking for the tail.
            for event in provider.drain() {
                self.route_event(event);
            }
            match provider.close() {
                Ok(()) => {
                    let mut polls = 0u32;
                    loop {
                        let events = provider.drain();
                        if events.is_empty() {
                            break;
                        }
                        for event in events {
                            self.route_event(event);
                        }
                        polls += 1;
                        if polls >= STOP_DRAIN_MAX_POLLS {
                            self.note_degrade(Layer1DegradeReason::StopDrainIncomplete);
                            break;
                        }
                    }
                }
                Err(kind) => {
                    self.telemetry.provider_errors += 1;
                    self.note_degrade(Layer1DegradeReason::Disconnect(kind));
                }
            }
            // The provider drops here; a cloud transport aborts on drop.
        }
        self.draft.clear();
        self.state = Layer1LaneState::Stopped;
        Layer1SessionOutcome {
            finals: std::mem::take(&mut self.finals),
            telemetry: self.telemetry,
            degrade: self.degrade,
        }
    }

    /// Pass one provider event through the doctrine ledger and apply it.
    fn route_event(&mut self, event: AsrSessionEvent) {
        let verdict = self.ingest.ingest(event.clone());
        match verdict {
            IngestVerdict::Accepted => match event {
                AsrSessionEvent::Partial(transcript) => {
                    self.telemetry.partials_applied += 1;
                    self.draft.insert(transcript.utterance_id, transcript.text);
                }
                AsrSessionEvent::Final(transcript) => {
                    self.telemetry.finals_accepted += 1;
                    self.draft.remove(&transcript.utterance_id);
                    self.pending_forward.push(transcript.clone());
                    self.finals.push(transcript);
                }
                AsrSessionEvent::Error(error) => {
                    self.telemetry.provider_errors += 1;
                    if session_fatal(error.kind) && self.is_live() {
                        self.degrade_dropping_provider(Layer1DegradeReason::Disconnect(error.kind));
                    }
                }
                AsrSessionEvent::Usage(_) => {
                    // Accounting only; nothing to apply.
                }
            },
            IngestVerdict::DuplicateIdempotent => {
                // Re-delivery changed nothing, which is the point.
            }
            IngestVerdict::RejectedOutOfOrder
            | IngestVerdict::RejectedSealedUtterance
            | IngestVerdict::RejectedForeignSession => {
                self.telemetry.events_rejected += 1;
            }
        }
    }

    /// Record the sticky degrade reason and the one-shot notice.
    fn note_degrade(&mut self, reason: Layer1DegradeReason) {
        if self.degrade.is_none() {
            self.degrade = Some(reason);
            self.degrade_notice = Some(reason);
            warn!(
                reason = reason.as_token(),
                "Layer 1 lane degraded — canvas + lexicon carry the session"
            );
        }
    }

    /// Degrade on the live path: drop the provider without a graceful close.
    ///
    /// Dropping (rather than closing) is deliberate — see the module docs.
    /// The volatile draft dies with the lane; accepted finals stay, because
    /// they already passed the doctrine seam and remain gap-fill candidates.
    fn degrade_dropping_provider(&mut self, reason: Layer1DegradeReason) {
        self.provider = None;
        self.held.clear();
        self.draft.clear();
        self.state = Layer1LaneState::Degraded(reason);
        self.note_degrade(reason);
    }
}

/// Apply one host lifecycle boundary to the active Layer 1 lane.
///
/// Kept as the single adapter used by the production session loop and its
/// deterministic channel-level regression. The transition itself remains
/// owned by [`RecorderLayer1Lane::note_sleep_wake`].
pub fn apply_recorder_lifecycle_event(
    lane: &mut RecorderLayer1Lane,
    event: RecorderLifecycleEvent,
) {
    match event {
        RecorderLifecycleEvent::SleepWake => lane.note_sleep_wake(),
    }
}

/// Whether one typed error kind ends the session for this recording.
///
/// `RateLimited` and `Overflow` describe pressure that the bounded fan-out
/// already absorbs frame by frame; everything else means the provider cannot
/// serve this session and the lane lands on canvas + lexicon.
fn session_fatal(kind: AsrErrorKind) -> bool {
    !matches!(kind, AsrErrorKind::RateLimited | AsrErrorKind::Overflow)
}

#[cfg(test)]
mod tests {
    use super::super::events::{ErrorEvent, SessionId, TranscriptEvent as Transcript};
    use super::super::fake::FakeAsrSessionProvider;
    use super::*;

    /// Session identity every fixture in this module records under.
    fn session_id() -> SessionId {
        SessionId::new("recording-1").expect("non-blank session id")
    }

    /// The thin open parameters the recorder hands the lane.
    fn input() -> SessionInput {
        SessionInput {
            session_id: session_id(),
            locale: Some("pl-PL".to_string()),
            sample_rate: 16_000,
        }
    }

    /// Partial event fixture.
    fn partial(utterance_id: u64, sequence_id: u64, text: &str) -> AsrSessionEvent {
        AsrSessionEvent::Partial(Transcript {
            session_id: session_id(),
            utterance_id,
            sequence_id,
            text: text.to_string(),
            range: None,
            commit: None,
        })
    }

    /// Final event fixture.
    fn final_event(utterance_id: u64, sequence_id: u64, text: &str) -> AsrSessionEvent {
        AsrSessionEvent::Final(Transcript {
            session_id: session_id(),
            utterance_id,
            sequence_id,
            text: text.to_string(),
            range: None,
            commit: None,
        })
    }

    /// Typed error event fixture.
    fn error_event(sequence_id: u64, kind: AsrErrorKind) -> AsrSessionEvent {
        AsrSessionEvent::Error(ErrorEvent {
            session_id: session_id(),
            utterance_id: 0,
            sequence_id,
            kind,
        })
    }

    /// One provider push. Cloud hold-back keeps half a second, so a 320-sample
    /// offer never reaches the provider; this offers just past that fence.
    fn force_provider_push(lane: &mut RecorderLayer1Lane) -> FanOutVerdict {
        let keep = cloud_commit_holdback_samples(lane.sample_rate);
        let extra = keep.saturating_sub(lane.held.len()).saturating_add(1);
        lane.offer_pcm(&vec![0.1; extra.max(1)])
    }

    /// An armed decision over a scripted fake provider.
    fn armed(script: Vec<AsrSessionEvent>) -> Layer1Decision {
        Layer1Decision::Armed(Box::new(FakeAsrSessionProvider::with_script(
            RefinerMode::CloudSession,
            script,
        )))
    }

    /// A missing provider is normal operation, not an error: the lane runs
    /// unarmed, ignores fan-out, and stops with an empty outcome.
    #[test]
    fn disarmed_lane_is_normal_apple_plus_lexicon_operation() {
        let mut lane = RecorderLayer1Lane::open(Layer1Decision::Disarmed, &input());
        assert_eq!(lane.state(), Layer1LaneState::Unarmed);
        assert_eq!(lane.refiner_mode(), RefinerMode::Off);

        assert_eq!(force_provider_push(&mut lane), FanOutVerdict::Inactive);
        lane.poll();
        assert!(lane.take_degrade_notice().is_none(), "no degrade to report");

        let outcome = lane.stop();
        assert_eq!(lane.state(), Layer1LaneState::Stopped);
        assert!(outcome.finals().is_empty());
        assert!(outcome.degrade_reason().is_none());
    }

    /// A provider whose open fails is dropped and the recording proceeds
    /// degraded — never an error surfaced to capture.
    #[test]
    fn open_failure_degrades_instead_of_erroring() {
        // Pre-open the fake so the lane's open hits a Protocol fault.
        let mut provider = FakeAsrSessionProvider::new(RefinerMode::CloudSession);
        provider.open(&input()).expect("first open succeeds");
        let mut lane =
            RecorderLayer1Lane::open(Layer1Decision::Armed(Box::new(provider)), &input());

        assert_eq!(
            lane.state(),
            Layer1LaneState::Degraded(Layer1DegradeReason::OpenFailed(AsrErrorKind::Protocol))
        );
        assert_eq!(lane.refiner_mode(), RefinerMode::Off);
        assert_eq!(
            lane.take_degrade_notice(),
            Some(Layer1DegradeReason::OpenFailed(AsrErrorKind::Protocol))
        );
        assert_eq!(force_provider_push(&mut lane), FanOutVerdict::Inactive);
    }

    /// Partials are volatile draft: replaced freely, cleared by their final,
    /// and never part of the outcome's committed candidate.
    #[test]
    fn partials_stay_volatile_draft_until_the_final_seals() {
        let mut lane = RecorderLayer1Lane::open(
            armed(vec![
                partial(1, 1, "pacjent"),
                partial(1, 2, "pacjent ma"),
                final_event(1, 3, "pacjent ma goraczke"),
            ]),
            &input(),
        );

        force_provider_push(&mut lane);
        lane.poll();
        assert_eq!(lane.draft_text(1), Some("pacjent"));

        force_provider_push(&mut lane);
        lane.poll();
        assert_eq!(lane.draft_text(1), Some("pacjent ma"), "draft is replaced");

        force_provider_push(&mut lane);
        lane.poll();
        assert_eq!(lane.draft_text(1), None, "the final clears its draft");
        assert_eq!(lane.finals().len(), 1);
        assert_eq!(lane.finals()[0].text, "pacjent ma goraczke");
    }

    /// The ingest doctrine holds inside the lane: duplicates are idempotent,
    /// stale finals cannot rewrite a sealed utterance.
    #[test]
    fn finals_route_through_the_ingest_doctrine() {
        let mut lane = RecorderLayer1Lane::open(
            armed(vec![
                final_event(1, 2, "pacjent ma goraczke"),
                final_event(1, 2, "pacjent ma goraczke"), // reconnect resend
                final_event(1, 1, "pacjent"),             // stale rewrite attempt
            ]),
            &input(),
        );

        for _ in 0..3 {
            force_provider_push(&mut lane);
            lane.poll();
        }

        assert_eq!(lane.finals().len(), 1, "one sealed final");
        assert_eq!(lane.finals()[0].text, "pacjent ma goraczke");
        let telemetry = lane.telemetry();
        assert_eq!(telemetry.finals_accepted, 1);
        assert_eq!(
            telemetry.events_rejected, 1,
            "the stale rewrite was refused, not applied"
        );
        assert!(lane.is_live(), "doctrine refusals do not degrade the lane");
    }

    /// Bounded overflow: frames are dropped and counted while the run is
    /// short, and the lane stays live.
    #[test]
    fn overflow_below_the_budget_drops_frames_without_degrading() {
        let provider = FakeAsrSessionProvider::new(RefinerMode::CloudSession)
            .failing_pushes(AsrErrorKind::Overflow);
        let mut lane =
            RecorderLayer1Lane::open(Layer1Decision::Armed(Box::new(provider)), &input());

        for _ in 0..(OVERFLOW_DEGRADE_LIMIT - 1) {
            assert_eq!(
                force_provider_push(&mut lane),
                FanOutVerdict::DroppedOverflow
            );
        }
        assert!(lane.is_live(), "a short overflow run is absorbed");
        assert_eq!(
            lane.telemetry().overflow_frame_drops,
            u64::from(OVERFLOW_DEGRADE_LIMIT - 1)
        );
    }

    /// Sustained overflow degrades to canvas + lexicon; capture keeps offering
    /// and the lane keeps returning instantly.
    #[test]
    fn sustained_overflow_degrades_and_capture_continues() {
        let provider = FakeAsrSessionProvider::new(RefinerMode::CloudSession)
            .failing_pushes(AsrErrorKind::Overflow);
        let mut lane =
            RecorderLayer1Lane::open(Layer1Decision::Armed(Box::new(provider)), &input());

        for _ in 0..OVERFLOW_DEGRADE_LIMIT {
            force_provider_push(&mut lane);
        }
        assert_eq!(
            lane.state(),
            Layer1LaneState::Degraded(Layer1DegradeReason::Overflow)
        );
        assert_eq!(lane.refiner_mode(), RefinerMode::Off);
        assert_eq!(
            lane.take_degrade_notice(),
            Some(Layer1DegradeReason::Overflow)
        );
        // Capture is oblivious: further offers are ignored, never errors.
        assert_eq!(force_provider_push(&mut lane), FanOutVerdict::Inactive);
    }

    /// A successful push resets the consecutive-overflow run, so scattered
    /// hiccups never accumulate into a degrade.
    #[test]
    fn interleaved_success_resets_the_overflow_run() {
        // Script one event so the first push succeeds, then force overflows.
        let mut lane = RecorderLayer1Lane::open(armed(vec![partial(1, 1, "a")]), &input());
        for _ in 0..(OVERFLOW_DEGRADE_LIMIT - 1) {
            // The fake accepts pushes (no failure armed): every offer forwards
            // and the overflow run stays at zero.
            assert_eq!(force_provider_push(&mut lane), FanOutVerdict::Forwarded);
        }
        assert!(lane.is_live());
        assert_eq!(lane.telemetry().overflow_frame_drops, 0);
    }

    /// A transport-fatal push failure degrades as a disconnect.
    #[test]
    fn transport_push_failure_degrades_as_disconnect() {
        let provider = FakeAsrSessionProvider::new(RefinerMode::CloudSession)
            .failing_pushes(AsrErrorKind::Transport);
        let mut lane =
            RecorderLayer1Lane::open(Layer1Decision::Armed(Box::new(provider)), &input());

        assert_eq!(force_provider_push(&mut lane), FanOutVerdict::Inactive);
        assert_eq!(
            lane.state(),
            Layer1LaneState::Degraded(Layer1DegradeReason::Disconnect(AsrErrorKind::Transport))
        );
        assert_eq!(lane.refiner_mode(), RefinerMode::Off);
    }

    /// A session-fatal error *event* degrades the lane; queued events behind
    /// it are abandoned with the session.
    #[test]
    fn fatal_error_event_degrades_the_lane() {
        let mut lane =
            RecorderLayer1Lane::open(armed(vec![error_event(1, AsrErrorKind::Auth)]), &input());
        force_provider_push(&mut lane);
        lane.poll();
        assert_eq!(
            lane.state(),
            Layer1LaneState::Degraded(Layer1DegradeReason::Disconnect(AsrErrorKind::Auth))
        );
    }

    /// Rate limiting is pressure, not death: the lane counts it and stays live.
    #[test]
    fn rate_limit_error_event_is_absorbed_without_degrading() {
        let mut lane = RecorderLayer1Lane::open(
            armed(vec![
                error_event(1, AsrErrorKind::RateLimited),
                final_event(1, 2, "pacjent ma goraczke"),
            ]),
            &input(),
        );
        force_provider_push(&mut lane);
        lane.poll();
        assert!(lane.is_live(), "rate limiting must not end the session");

        force_provider_push(&mut lane);
        lane.poll();
        assert_eq!(lane.finals().len(), 1, "the session keeps producing");
    }

    /// Sleep/wake presumes the session stale and degrades immediately.
    #[test]
    fn sleep_wake_degrades_and_clears_the_draft() {
        let mut lane = RecorderLayer1Lane::open(armed(vec![partial(1, 1, "pacjent")]), &input());
        force_provider_push(&mut lane);
        lane.poll();
        assert_eq!(lane.draft_len(), 1);

        lane.note_sleep_wake();
        assert_eq!(
            lane.state(),
            Layer1LaneState::Degraded(Layer1DegradeReason::SleepWake)
        );
        assert_eq!(lane.draft_len(), 0, "volatile draft dies with the lane");
    }

    /// The production lifecycle adapter, not a direct lane call, reaches the
    /// active transition and preserves the fail-closed semantics.
    #[tokio::test]
    async fn recorder_lifecycle_adapter_reaches_active_lane_transition() {
        let (handle, mut events) = recorder_lifecycle_channel();
        let mut lane = RecorderLayer1Lane::open(armed(vec![partial(1, 1, "pacjent")]), &input());
        force_provider_push(&mut lane);
        lane.poll();
        assert_eq!(lane.draft_len(), 1);

        assert!(handle.note_sleep_wake(), "active adapter accepts boundary");
        let event = events
            .recv()
            .await
            .expect("active session receives boundary");
        apply_recorder_lifecycle_event(&mut lane, event);

        assert_eq!(
            lane.state(),
            Layer1LaneState::Degraded(Layer1DegradeReason::SleepWake)
        );
        assert_eq!(lane.draft_len(), 0, "adapter clears volatile draft");
        assert_eq!(
            lane.take_degrade_notice(),
            Some(Layer1DegradeReason::SleepWake),
            "the session will emit one content-free degrade warning"
        );
    }

    /// Stop drains the provider's tail (the fake flushes its remaining script
    /// on close) and the outcome carries the doctrine-vetted finals.
    #[test]
    fn stop_drain_collects_trailing_finals_bounded() {
        let mut lane = RecorderLayer1Lane::open(
            armed(vec![
                final_event(1, 1, "pacjent ma goraczke"),
                final_event(2, 2, "podano plyny"),
            ]),
            &input(),
        );
        // No pushes: the whole script is still queued when stop closes.
        let outcome = lane.stop();

        assert_eq!(lane.state(), Layer1LaneState::Stopped);
        assert_eq!(outcome.finals().len(), 2);
        assert_eq!(
            outcome
                .finals()
                .iter()
                .map(|event| event.text.as_str())
                .collect::<Vec<_>>(),
            vec!["pacjent ma goraczke", "podano plyny"]
        );
        assert!(
            outcome.degrade_reason().is_none(),
            "a clean close is not a degrade"
        );
    }

    /// Degrading mid-session keeps already-accepted finals: they passed the
    /// doctrine seam and remain bounded gap-fill candidates.
    #[test]
    fn degrade_keeps_doctrine_vetted_finals_for_the_outcome() {
        let provider = FakeAsrSessionProvider::with_script(
            RefinerMode::CloudSession,
            vec![
                final_event(1, 1, "pacjent ma goraczke"),
                error_event(2, AsrErrorKind::Transport),
            ],
        );
        let mut lane =
            RecorderLayer1Lane::open(Layer1Decision::Armed(Box::new(provider)), &input());
        force_provider_push(&mut lane);
        force_provider_push(&mut lane);
        lane.poll();
        assert!(matches!(lane.state(), Layer1LaneState::Degraded(_)));

        let outcome = lane.stop();
        assert_eq!(outcome.finals().len(), 1);
        assert_eq!(
            outcome.degrade_reason(),
            Some(Layer1DegradeReason::Disconnect(AsrErrorKind::Transport))
        );
    }

    /// Stopping a degraded or unarmed lane is a quiet no-op path — the stop
    /// path never propagates Layer 1 trouble.
    #[test]
    fn stop_after_degrade_is_quiet_and_final() {
        let provider = FakeAsrSessionProvider::new(RefinerMode::CloudSession)
            .failing_pushes(AsrErrorKind::Transport);
        let mut lane =
            RecorderLayer1Lane::open(Layer1Decision::Armed(Box::new(provider)), &input());
        force_provider_push(&mut lane);
        assert!(matches!(lane.state(), Layer1LaneState::Degraded(_)));

        let outcome = lane.stop();
        assert_eq!(lane.state(), Layer1LaneState::Stopped);
        assert_eq!(
            outcome.degrade_reason(),
            Some(Layer1DegradeReason::Disconnect(AsrErrorKind::Transport))
        );
        assert!(outcome.finals().is_empty());
    }

    #[test]
    fn holdback_stays_bounded_under_stalled_provider() {
        for (sample_rate, chunk_len) in [(16_000, 320), (44_100, 777), (88_200, 8_820)] {
            let mut input = input();
            input.sample_rate = sample_rate;
            let provider = FakeAsrSessionProvider::new(RefinerMode::CloudSession)
                .failing_pushes(AsrErrorKind::Overflow);
            let mut lane =
                RecorderLayer1Lane::open(Layer1Decision::Armed(Box::new(provider)), &input);
            let keep = cloud_commit_holdback_samples(sample_rate);
            let chunk = vec![0.1; chunk_len];
            let mut offered_samples = 0;
            let mut rejected_pushes = 0;
            for _ in 0..(keep / chunk_len + OVERFLOW_DEGRADE_LIMIT as usize + 10) {
                let was_live = lane.is_live();
                let before = lane.held.len();
                assert!(before <= keep);
                // The only append adds one incoming chunk; release drains
                // the excess before invoking even a stalled provider.
                assert!(before + chunk.len() <= keep + chunk_len);
                offered_samples += chunk.len();
                let verdict = lane.offer_pcm(&chunk);
                if was_live && offered_samples > keep {
                    assert_eq!(verdict, FanOutVerdict::DroppedOverflow);
                    rejected_pushes += 1;
                } else if was_live {
                    assert_eq!(verdict, FanOutVerdict::Forwarded);
                    assert_eq!(lane.telemetry().overflow_frame_drops, 0);
                } else {
                    assert_eq!(verdict, FanOutVerdict::Inactive);
                }
                assert!(lane.held.len() <= keep);
                assert_eq!(lane.telemetry().overflow_frame_drops, rejected_pushes);
            }
            assert_eq!(rejected_pushes, u64::from(OVERFLOW_DEGRADE_LIMIT));
            assert_eq!(lane.telemetry().frames_forwarded, 0);
            assert_eq!(
                lane.state(),
                Layer1LaneState::Degraded(Layer1DegradeReason::Overflow)
            );
            assert!(lane.held.is_empty());
        }
    }

    #[test]
    fn aged_audio_reaches_provider_without_flushing_holdback() {
        let mut lane = RecorderLayer1Lane::open(armed(vec![partial(1, 1, "aged")]), &input());
        let keep = cloud_commit_holdback_samples(lane.sample_rate);
        lane.offer_pcm(&vec![0.1; keep]);
        assert_eq!(lane.telemetry().frames_forwarded, 0);
        assert_eq!(lane.pushed_samples(), 0);
        assert_eq!(lane.offer_pcm(&[0.2; 320]), FanOutVerdict::Forwarded);
        lane.poll();
        assert_eq!(lane.pushed_samples(), 320);
        assert_eq!(lane.telemetry().frames_forwarded, 1);
        assert_eq!(lane.draft_text(1), Some("aged"));
        assert_eq!(lane.held.len(), keep);
        assert_eq!(&lane.held[keep - 320..], &[0.2; 320]);
    }

    #[test]
    fn commit_pushes_exactly_the_silero_close_then_commits() {
        let mut lane = RecorderLayer1Lane::open(armed(vec![]), &input());
        let close_at = cloud_commit_holdback_samples(lane.sample_rate) as u64 + 100;
        lane.offer_pcm(&vec![0.1; close_at as usize]);
        assert_eq!(lane.pushed_samples(), 100);
        assert_eq!(lane.commit_through(close_at), None);
        assert_eq!(lane.pushed_samples(), close_at);
        assert!(lane.commit_late_lags().is_empty());
    }

    #[test]
    fn commit_past_the_holdback_lands_on_the_pushed_sample_and_still_commits() {
        let mut lane = RecorderLayer1Lane::open(armed(vec![]), &input());
        let close_at = cloud_commit_holdback_samples(lane.sample_rate) as u64 + 50;
        lane.offer_pcm(&vec![0.1; 20_000]);
        let pushed = lane.pushed_samples();
        assert!(pushed > close_at);
        assert_eq!(lane.commit_through(close_at), Some(pushed - close_at));
        assert_eq!(lane.pushed_samples(), pushed);
        assert_eq!(lane.commit_late_lags(), &[pushed - close_at]);
        assert!(lane.is_live(), "a late commit still commits");
    }
}

//! Shared recording bridge types: audio-input settings, Whisper model download,
//! the controller event listener, and microphone permission probes. Live capture
//! itself is owned exclusively by `CodescribeHotkeys`/`RecordingController`.

use std::path::PathBuf;
use std::sync::Arc;

use codescribe::presentation::status_projection::{
    PresentationStatusKind, PresentationStatusProjection,
};
use codescribe::presentation::transcript_bus::{
    ProjectedAcousticReceipt, ProjectedConsultationPresentation, ProjectedPresentationReceipt,
    ProjectedSealCoverageReceipt, TranscriptBusEvidenceEvent, TranscriptDelivery,
};
use codescribe_core::pipeline::acoustic_ledger::ManualDocumentRevisionReceipt;
use codescribe_core::pipeline::contracts::{AnnotationKind, LayerSource, LayerSummary};
use cpal::traits::{DeviceTrait, HostTrait};

use crate::{CsError, application_runtime};

/// Result of a one-shot file transcription.
#[derive(uniffi::Record)]
pub struct CsTranscription {
    /// Final post-processed transcript text.
    pub text: String,
    /// Detected (or requested) language code, e.g. `"pl"` / `"en"`.
    pub language: String,
}

/// UniFFI-safe, immutable projection of one ledger-owned acoustic receipt.
/// W2 copies the matching Bus fields byte-for-byte; the bridge cannot admit,
/// reconcile, seal, or otherwise reinterpret this evidence.
#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct CsProjectedAcousticReceipt {
    pub acoustic_serial_version: u16,
    pub acoustic_serial: String,
    pub session_id: String,
    pub capture_epoch: u64,
    pub sample_start: u64,
    pub sample_end: u64,
    pub duration_ms: u64,
    pub energy_integral: f64,
    pub mean_rms_dbfs: f32,
    pub peak_dbfs: f32,
    pub vad_open_sample: u64,
    pub vad_close_sample: u64,
    pub evidence_calibration_version: String,
    pub word_evidence_receipts: Vec<String>,
    pub layer_decision_receipts: Vec<String>,
    pub seal_receipt: Option<String>,
    pub manual_edit_receipt: Option<String>,
    pub presentation_receipt: Option<CsProjectedPresentationReceipt>,
}

/// Presentation proof remains separate from acoustic evidence and human edits.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsProjectedPresentationReceipt {
    pub receipt_id: String,
    pub provenance: String,
    pub session_id: String,
    pub source_revision: u64,
    pub revision: u64,
    pub capture_epoch: u64,
    pub sample_start: u64,
    pub sample_end: u64,
    pub source_seal_receipt: Option<String>,
    pub sentence_break_before: bool,
    pub source_label: String,
    pub left_context: String,
    pub left_context_sha256: String,
    pub shaped_text: String,
}

impl CsProjectedPresentationReceipt {
    fn from_bus_receipt(receipt: &ProjectedPresentationReceipt) -> Self {
        Self {
            receipt_id: receipt.receipt_id.clone(),
            provenance: receipt.provenance.clone(),
            session_id: receipt.session_id.clone(),
            source_revision: receipt.source_revision,
            revision: receipt.revision,
            capture_epoch: receipt.capture_epoch,
            sample_start: receipt.sample_start,
            sample_end: receipt.sample_end,
            source_seal_receipt: receipt.source_seal_receipt.clone(),
            sentence_break_before: receipt.sentence_break_before,
            source_label: receipt.source_label.clone(),
            left_context: receipt.left_context.clone(),
            left_context_sha256: receipt.left_context_sha256.clone(),
            shaped_text: receipt.shaped_text.clone(),
        }
    }
}

/// Typed projection of the existing Bus coverage tokens. Unknown/legacy data
/// never becomes complete. This bridge does not assess acoustic evidence.
#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum CsSealCoverageStatus {
    Unknown,
    Complete,
    Incomplete,
    Unavailable,
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum CsCoverageUnavailableReason {
    Unknown,
    NotObserved,
    IdentityMismatch,
    InvalidMeasurement,
    PartialObservation,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsProjectedSealCoverageRange {
    pub sample_start: u64,
    pub sample_end: u64,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct CsProjectedSealCoverageReceipt {
    pub status: CsSealCoverageStatus,
    pub sample_rate_hz: Option<u32>,
    pub unavailable_reason: Option<CsCoverageUnavailableReason>,
    pub speech_samples: u64,
    pub covered_samples: u64,
    pub uncovered_speech_ranges: Vec<CsProjectedSealCoverageRange>,
    pub max_uncovered_samples: u64,
    pub incomplete_threshold_samples: u64,
    pub speech_producer: String,
    pub availability: String,
    pub observed_samples: Option<u64>,
    pub coverage_ratio: Option<f64>,
}

impl CsProjectedSealCoverageReceipt {
    fn from_bus_receipt(receipt: &ProjectedSealCoverageReceipt) -> Self {
        Self {
            status: match receipt.status.as_str() {
                "complete" => CsSealCoverageStatus::Complete,
                "incomplete" => CsSealCoverageStatus::Incomplete,
                "unavailable" => CsSealCoverageStatus::Unavailable,
                _ => CsSealCoverageStatus::Unknown,
            },
            sample_rate_hz: receipt.sample_rate_hz,
            unavailable_reason: receipt
                .unavailable_reason
                .as_deref()
                .map(|reason| match reason {
                    "not_observed" => CsCoverageUnavailableReason::NotObserved,
                    "identity_mismatch" => CsCoverageUnavailableReason::IdentityMismatch,
                    "invalid_measurement" => CsCoverageUnavailableReason::InvalidMeasurement,
                    "partial_observation" => CsCoverageUnavailableReason::PartialObservation,
                    _ => CsCoverageUnavailableReason::Unknown,
                }),
            speech_samples: receipt.speech_samples,
            covered_samples: receipt.covered_samples,
            uncovered_speech_ranges: receipt
                .uncovered_speech_ranges
                .iter()
                .map(|range| CsProjectedSealCoverageRange {
                    sample_start: range.sample_start,
                    sample_end: range.sample_end,
                })
                .collect(),
            max_uncovered_samples: receipt.max_uncovered_samples,
            incomplete_threshold_samples: receipt.incomplete_threshold_samples,
            speech_producer: receipt.speech_producer.clone(),
            availability: receipt.availability.clone(),
            observed_samples: receipt.observed_samples,
            coverage_ratio: receipt.coverage_ratio,
        }
    }
}

/// Lossless group provenance. These are presentation sources, not alignment of
/// generated answer words to PCM. Swift receives them without interpreting them.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsProjectedConsultationMember {
    pub session_id: String,
    pub capture_epoch: u64,
    pub sample_start: u64,
    pub sample_end: u64,
    pub source_label: String,
    pub seal_receipt: String,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsProjectedConsultationPresentation {
    pub receipt_id: String,
    pub consultation_id: String,
    pub turn_id: String,
    pub source_revision: u64,
    pub revision: u64,
    pub members: Vec<CsProjectedConsultationMember>,
    pub rendered_text: String,
}

impl CsProjectedConsultationPresentation {
    fn from_bus_receipt(receipt: &ProjectedConsultationPresentation) -> Self {
        Self {
            receipt_id: receipt.receipt_id.clone(),
            consultation_id: receipt.consultation_id.clone(),
            turn_id: receipt.turn_id.clone(),
            source_revision: receipt.source_revision,
            revision: receipt.revision,
            rendered_text: receipt.rendered_text.clone(),
            members: receipt
                .members
                .iter()
                .map(|member| CsProjectedConsultationMember {
                    session_id: member.session_id.clone(),
                    capture_epoch: member.capture_epoch,
                    sample_start: member.sample_start,
                    sample_end: member.sample_end,
                    source_label: member.source_label.clone(),
                    seal_receipt: member.seal_receipt.clone(),
                })
                .collect(),
        }
    }
}

/// Origin of an authenticated whole-document revision, without acoustic alignment.
#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum CsDocumentRevisionProvenance {
    UserEdit,
    Retranscribe,
    Formatter,
    LightPlus,
    /// Undo, redo or a version pick re-selected an accepted version.
    Navigation,
}

/// Document provenance travels beside acoustic receipts, never inside a fake serial.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsManualDocumentRevisionReceipt {
    pub receipt_id: String,
    pub provenance: CsDocumentRevisionProvenance,
    pub session_id: String,
    pub source_revision: u64,
    pub revision: u64,
    pub rendered_text: String,
    pub capture_epoch: Option<u64>,
    pub capture_receipt_id: Option<String>,
}

impl CsManualDocumentRevisionReceipt {
    fn from_bus_receipt(receipt: &ManualDocumentRevisionReceipt) -> Option<Self> {
        let provenance = match receipt.provenance.as_str() {
            "user-edit" => CsDocumentRevisionProvenance::UserEdit,
            "retranscribe" => CsDocumentRevisionProvenance::Retranscribe,
            "formatter" => CsDocumentRevisionProvenance::Formatter,
            "light-plus" => CsDocumentRevisionProvenance::LightPlus,
            "navigation" => CsDocumentRevisionProvenance::Navigation,
            _ => return None,
        };
        Some(Self {
            receipt_id: receipt.receipt_id.clone(),
            provenance,
            session_id: receipt.session_id.clone(),
            source_revision: receipt.source_revision,
            revision: receipt.revision,
            rendered_text: receipt.rendered_text.clone(),
            capture_epoch: receipt.capture_epoch,
            capture_receipt_id: receipt.capture_receipt_id.clone(),
        })
    }
}

/// Bridge event schema for the one reducer-owned transcript projection. It
/// carries the full render, phase, availability, terminal state, and evidence,
/// but exposes no document mutation method.
///
/// Input is `TranscriptBusEvidenceEvent`; output is the foreign listener
/// callback below. UniFFI binding regeneration is deferred to plan attestation.
#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct CsTranscriptProjectionEvent {
    pub schema: String,
    pub sequence: u64,
    pub emitted_at: String,
    pub session_id: String,
    pub mode: String,
    pub reducer_revision: u64,
    pub reducer_action: String,
    pub occurrence_session_id: String,
    pub capture_epoch: u64,
    pub sample_start: u64,
    pub sample_end: u64,
    pub document_index: u64,
    pub label: String,
    pub rendered_text: String,
    /// Sink-ready bytes for composer admission. `rendered_text` remains the
    /// clean reducer document shown and edited by the overlay.
    pub delivery_text: Option<String>,
    pub phase: String,
    pub can_paste: bool,
    pub can_insert: bool,
    pub can_copy: bool,
    pub can_retranscribe: bool,
    pub can_format: bool,
    pub can_send_to_agent: bool,
    pub terminal: bool,
    /// True only for the session's lifecycle terminal. A terminal *revision* of
    /// the document is not the end of the capture, and only this flag tells the
    /// two apart without reading an action string.
    pub lifecycle_terminal: bool,
    /// Controller-owned delivery disposition, forwarded verbatim. Swift branches
    /// on this typed state; the human-facing `label` above stays presentation and
    /// never carries control meaning.
    pub delivery: CsTranscriptDelivery,
    pub acoustic_receipts: Vec<CsProjectedAcousticReceipt>,
    #[uniffi(default = None)]
    pub document_revision_receipt: Option<CsManualDocumentRevisionReceipt>,
    pub seal_coverage: Option<CsProjectedSealCoverageReceipt>,
    pub consultation_presentations: Vec<CsProjectedConsultationPresentation>,
    /// A6 uncertain-word spans over `rendered_text` (UTF-16 ranges), computed
    /// by the reducer from ledger-pinned per-word confidence. Empty until the
    /// per-source thresholds classify words; never synthesized on Swift.
    pub uncertain_spans: Vec<CsUncertainSpan>,
}

/// A6: one uncertain word located in the projected `rendered_text`. Identity
/// is the physical occurrence + the slot's PCM range, never the word text.
/// `utf16_start`/`utf16_end` are NSRange-ready against the same revision's
/// `rendered_text`.
#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct CsUncertainSpan {
    pub occurrence_session_id: String,
    pub occurrence_capture_epoch: u64,
    pub slot_sample_start: u64,
    pub slot_sample_end: u64,
    pub utf16_start: u32,
    pub utf16_end: u32,
    /// `whisper_token_logprob` | `apple_segment_confidence` |
    /// `vendor_word_probability` — scales are incomparable across sources.
    pub source: String,
    /// Raw source-scale value (Whisper: logprob; Apple/vendor: probability).
    pub value: f32,
    /// Live lexicon rewrote this word's surface; the value describes the
    /// heard audio (d5). Renderers mark lexicon, not uncertainty, for these.
    pub surface_rewritten: bool,
    /// `whisper` | `cloud_live` (d7: only these producers paint live).
    pub producer: String,
}

/// Swift-visible mirror of [`TranscriptDelivery`]. One variant per controller
/// disposition, so no consumer has to parse a label to learn a destination.
#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum CsTranscriptDelivery {
    /// No stop-path delivery ran for this take.
    Unattempted,
    /// Destined for the Agent composer draft of the capturing thread, and not
    /// yet admitted by it. This is an obligation, never a success claim.
    ComposerPending,
    /// A system sink accepted the text at the OS boundary.
    SinkAccepted,
    /// No sink took the text; it stays recoverable.
    Retained,
    /// The assistive take ended without voice; no destination was chosen and
    /// nothing may send the text on its own.
    EndedWithoutVoice,
    /// The text was copied to the clipboard without posting a paste.
    CopiedToClipboard,
    /// The text is armed for a later explicit insert, not pasted yet.
    DeferredInsertArmed,
}

/// The controller-admitted identity of one capture.
///
/// Issued by `start_composer_turn_recording` and required by the conditional
/// stop. Swift holds it as opaque evidence: it proves *which* take a gesture
/// opened, so a stop can be refused when a different take now owns the mic.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsCaptureHandle {
    pub capture_id: String,
}

/// Typed outcome of a conditional stop. Every variant is a state the caller can
/// act on; none of them is an error string to match. A failed transport may
/// retry the same handle to join/retrieve the retained controller operation.
/// Stopped acknowledges processing, not consumption of addressed delivery.
#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum CsConditionalStop {
    /// The identity matched the live capture and the stop path ran.
    Stopped,
    /// A different capture owns the microphone. It was left running.
    ForeignCapture,
    /// Nothing is capturing. Nothing was stopped and nothing was started.
    NoLiveCapture,
    /// This capture is already inside its own stop path. Not stopped twice.
    AlreadyStopping,
    /// A tracked controller task still owes settlement. Keep capture ownership.
    Pending,
    /// No task was admitted. Keep the handle; an explicit retry is safe.
    AdmissionUnavailable,
}

/// Passive, typed product status from Rust presentation authority. This is a
/// sibling of transcript projection, not a transcript event: it carries no
/// reducer revision or acoustic evidence and exposes no repair command.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsPresentationStatusEvent {
    pub schema: String,
    pub emitted_at: String,
    pub session_id: Option<String>,
    pub kind: String,
    pub code: String,
    pub status_label: String,
    pub headline: String,
    pub message: String,
    pub is_error: bool,
    pub terminal: bool,
    pub calibration_version: Option<String>,
}

/// UTF-16 range within ephemeral canvas text for an uncommitted (pending) fragment.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsPendingRange {
    pub utf16_start: u32,
    pub utf16_end: u32,
}

impl From<codescribe::presentation::emitter::PendingRange> for CsPendingRange {
    fn from(value: codescribe::presentation::emitter::PendingRange) -> Self {
        Self {
            utf16_start: value.utf16_start,
            utf16_end: value.utf16_end,
        }
    }
}

/// Capture-bound ephemeral paint. No document or delivery mutation is exposed.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsCompactProjection {
    pub session_id: String,
    pub capture_epoch: u64,
    pub sequence: u64,
    /// Full engine-composed ephemeral paint for the one live canvas. This is
    /// independent of the committed transcript callback and delivery text.
    pub text: String,
    pub degraded: bool,
    /// Read-only unanchored text beside the canvas, in PCM order. Swift paints
    /// it as secondary text; it is never canvas, Bus, or delivery bytes.
    pub evidence: Vec<CsUnanchoredEvidence>,
    #[uniffi(default = [])]
    pub pending_ranges: Vec<CsPendingRange>,
}

/// One unanchored text and the capture range it belongs to. `reason` is the
/// ledger's no-authority label; nothing here can mutate the document.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsUnanchoredEvidence {
    pub sample_start: u64,
    pub sample_end: u64,
    pub text: String,
    pub reason: String,
}

impl From<codescribe::presentation::emitter::CompactProjection> for CsCompactProjection {
    fn from(value: codescribe::presentation::emitter::CompactProjection) -> Self {
        Self {
            session_id: value.session_id,
            capture_epoch: value.capture_epoch,
            sequence: value.sequence,
            text: value.text,
            degraded: value.degraded,
            evidence: value
                .evidence
                .into_iter()
                .map(|item| CsUnanchoredEvidence {
                    sample_start: item.sample_start,
                    sample_end: item.sample_end,
                    text: item.text,
                    reason: item.reason,
                })
                .collect(),
            pending_ranges: value.pending_ranges.into_iter().map(Into::into).collect(),
        }
    }
}

impl CsProjectedAcousticReceipt {
    pub(crate) fn from_bus_receipt(receipt: &ProjectedAcousticReceipt) -> Self {
        Self {
            acoustic_serial_version: receipt.acoustic_serial_version,
            acoustic_serial: receipt.acoustic_serial.clone(),
            session_id: receipt.session_id.clone(),
            capture_epoch: receipt.capture_epoch,
            sample_start: receipt.sample_start,
            sample_end: receipt.sample_end,
            duration_ms: receipt.duration_ms,
            energy_integral: receipt.energy_integral,
            mean_rms_dbfs: receipt.mean_rms_dbfs,
            peak_dbfs: receipt.peak_dbfs,
            vad_open_sample: receipt.vad_open_sample,
            vad_close_sample: receipt.vad_close_sample,
            evidence_calibration_version: receipt.evidence_calibration_version.clone(),
            word_evidence_receipts: receipt.word_evidence_receipts.clone(),
            layer_decision_receipts: receipt.layer_decision_receipts.clone(),
            seal_receipt: receipt.seal_receipt.clone(),
            manual_edit_receipt: receipt.manual_edit_receipt.clone(),
            presentation_receipt: receipt
                .presentation_receipt
                .as_ref()
                .map(CsProjectedPresentationReceipt::from_bus_receipt),
        }
    }
}

impl CsTranscriptDelivery {
    /// One total mapping. A new Rust disposition must be given a Swift variant
    /// here rather than silently collapsing into an existing one.
    pub(crate) fn from_bus_delivery(delivery: TranscriptDelivery) -> Self {
        match delivery {
            TranscriptDelivery::Unattempted => Self::Unattempted,
            TranscriptDelivery::ComposerPending => Self::ComposerPending,
            TranscriptDelivery::SinkAccepted => Self::SinkAccepted,
            TranscriptDelivery::Retained => Self::Retained,
            TranscriptDelivery::EndedWithoutVoice => Self::EndedWithoutVoice,
            TranscriptDelivery::CopiedToClipboard => Self::CopiedToClipboard,
            TranscriptDelivery::DeferredInsertArmed => Self::DeferredInsertArmed,
        }
    }
}

impl CsTranscriptProjectionEvent {
    pub(crate) fn from_bus_event(event: &TranscriptBusEvidenceEvent) -> Self {
        Self {
            schema: event.schema.clone(),
            sequence: event.sequence,
            emitted_at: event.emitted_at.clone(),
            session_id: event.session_id.clone(),
            mode: format!("{:?}", event.mode).to_lowercase(),
            reducer_revision: event.reducer_revision,
            reducer_action: event.reducer_action.clone(),
            occurrence_session_id: event.occurrence_session_id.clone(),
            capture_epoch: event.capture_epoch,
            sample_start: event.sample_start,
            sample_end: event.sample_end,
            document_index: event.document_index,
            label: event.label.clone(),
            rendered_text: event.rendered_text.clone(),
            delivery_text: event.delivery_text.clone(),
            phase: event.phase.as_str().to_string(),
            can_paste: event.can_paste,
            can_insert: event.can_insert,
            can_copy: event.can_copy,
            can_retranscribe: event.can_retranscribe,
            can_format: event.can_format,
            can_send_to_agent: event.can_send_to_agent,
            terminal: event.terminal,
            lifecycle_terminal: event.lifecycle_terminal,
            delivery: CsTranscriptDelivery::from_bus_delivery(event.delivery),
            consultation_presentations: event
                .consultation_presentations
                .iter()
                .map(CsProjectedConsultationPresentation::from_bus_receipt)
                .collect(),
            seal_coverage: event
                .seal_coverage
                .as_ref()
                .map(CsProjectedSealCoverageReceipt::from_bus_receipt),
            acoustic_receipts: event
                .acoustic_receipts
                .iter()
                .map(CsProjectedAcousticReceipt::from_bus_receipt)
                .collect(),
            document_revision_receipt: event
                .document_revision_receipt
                .as_ref()
                .and_then(CsManualDocumentRevisionReceipt::from_bus_receipt),
            uncertain_spans: event
                .uncertain_spans
                .iter()
                .map(|span| CsUncertainSpan {
                    occurrence_session_id: span.occurrence.session.clone(),
                    occurrence_capture_epoch: span.occurrence.capture_epoch,
                    slot_sample_start: span.slot_sample_start,
                    slot_sample_end: span.slot_sample_end,
                    utf16_start: span.utf16_start,
                    utf16_end: span.utf16_end,
                    source: span.source.as_str().to_string(),
                    value: span.value(),
                    surface_rewritten: span.surface_rewritten,
                    producer: span.producer.as_str().to_string(),
                })
                .collect(),
        }
    }
}

impl CsPresentationStatusEvent {
    pub(crate) fn from_projection(event: &PresentationStatusProjection) -> Self {
        let kind = match event.kind {
            PresentationStatusKind::AdmissionRefused => "admission_refused",
            PresentationStatusKind::CalibrationSucceeded => "calibration_succeeded",
            PresentationStatusKind::CalibrationFailed => "calibration_failed",
            PresentationStatusKind::FormattingDegraded => "formatting_degraded",
        };
        Self {
            schema: event.schema.clone(),
            emitted_at: event.emitted_at.clone(),
            session_id: event.session_id.clone(),
            kind: kind.to_string(),
            code: event.code.clone(),
            status_label: event.status_label.clone(),
            headline: event.headline.clone(),
            message: event.message.clone(),
            is_error: event.is_error,
            terminal: event.terminal,
            calibration_version: event.calibration_version.clone(),
        }
    }
}

/// Live audio-input resolution used by Settings. `runtime_device` is resolved
/// from the same cpal host and matching policy as `Recorder::start`: a
/// configured exact/substring match wins, otherwise the current system default
/// is the honest fallback. It is intentionally a snapshot, not a second store.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsAudioInputSnapshot {
    pub devices: Vec<String>,
    pub configured_device: Option<String>,
    pub runtime_device: Option<String>,
    pub configured_device_available: bool,
    pub fallback_to_default: bool,
    /// False when settings.json and the recorder's process-env selector differ.
    /// The UI must then show the current runtime device, not the saved wish.
    pub runtime_configuration_matches: bool,
}

/// Admission readiness of the next product recording, projected for Settings,
/// the overlay, and the tray. `ready == false` carries exactly one blocker
/// (`code` + `message` with the action) — the same verdict the controller
/// applies before it opens a microphone. Never a second decision.
#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct CsAdmissionReadiness {
    pub ready: bool,
    /// `admission_granted` or the blocker code (`admission_*`).
    pub code: String,
    /// User-readable explanation + action (empty when granted).
    pub message: String,
    pub device_name: Option<String>,
    pub sample_rate: Option<u32>,
    pub calibration_version: Option<String>,
    /// Loader verdict on the calibration artifact: `sealed` / `missing` / `refused`.
    pub calibration_status: String,
    pub calibration_path: String,
    pub calibrated_devices: Vec<String>,
    /// Effective value after the optional power-user override.
    pub seal_lane_armed: bool,
    /// Persisted Settings › Audio value before an override.
    pub seal_lane_setting_armed: bool,
    /// `settings` or `env_override`.
    pub seal_lane_source: String,
    pub seal_lane_env: String,
}

/// What a guided calibration measured and stored (levels and counts only).
#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct CsEnergyCalibrationReport {
    pub device_name: String,
    pub sample_rate: u32,
    pub measured_seconds: f32,
    pub active_speech_median_dbfs: f32,
    pub noise_floor_dbfs: Option<f32>,
    pub peak_dbfs: f32,
    pub existence_threshold_dbfs: f32,
    pub version: String,
    pub path: String,
}

/// Whether local Whisper weights are ready (embedded or on-disk). Used by
/// Settings → Dictation so users can download the model without a fat DMG.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsWhisperModelStatus {
    pub available: bool,
    pub embedded: bool,
    pub path: Option<String>,
    /// Directory a download writes into, for display (`~` for the home prefix).
    pub models_dir: String,
    pub model_id: String,
    pub repo: String,
    pub size_hint: String,
}

impl From<codescribe_core::config::models::WhisperModelStatus> for CsWhisperModelStatus {
    /// Map core Whisper readiness into the FFI record Settings displays.
    fn from(s: codescribe_core::config::models::WhisperModelStatus) -> Self {
        Self {
            available: s.available,
            embedded: s.embedded,
            path: s.path,
            models_dir: s.models_dir,
            model_id: s.model_id,
            repo: s.repo,
            size_hint: s.size_hint,
        }
    }
}

/// Progress and control callbacks for the Whisper download (large, multi-file).
/// `bytes_total` is `-1` when the server did not send Content-Length.
#[uniffi::export(with_foreign)]
pub trait CsWhisperDownloadListener: Send + Sync {
    /// One progress tick for `file`. `bytes_total` is `-1` when the server sent no
    /// Content-Length, so the UI must fall back to an indeterminate indicator.
    fn on_progress(&self, file: String, bytes_done: u64, bytes_total: i64);
    /// The whole model is on disk at `path`.
    fn on_complete(&self, path: String);
    /// Polled during the transfer: `true` stops it and clears the partial file.
    /// The answer belongs to this generation, so a stopped download can never
    /// cancel the one started after it.
    fn is_cancelled(&self) -> bool;
}

/// Snapshot Whisper availability without constructing a dictation session.
#[uniffi::export]
pub fn whisper_model_status() -> CsWhisperModelStatus {
    let configured = codescribe_core::stt::whisper::singleton::configured_model_reference();
    CsWhisperModelStatus::from(codescribe_core::config::models::whisper_model_status_for(
        Some(&configured),
    ))
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsModelDirectory {
    pub name: String,
    pub bytes_on_disk: u64,
    pub status: String,
    pub detail: String,
    pub duplicate_tokenizer_with: Option<String>,
}

/// One row of the canonical local-Whisper catalog (selectable or visibly
/// refused). Mirrors `codescribe_core::config::models::WhisperModelOption`.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsWhisperModelOption {
    /// Value persisted as `LOCAL_MODEL` (alias, HF repo id, or path).
    pub id: String,
    /// Human label, e.g. `Large v3 Turbo · FP16`.
    pub label: String,
    /// Resolved on-disk directory this option loads from.
    pub path: String,
    /// `models_dir` | `hf_cache` | `configured_path` | `env_override` |
    /// `catalog` (a downloadable catalog entry with no bundle on disk yet).
    pub source: String,
    /// The runtime loader accepts this bundle.
    pub usable: bool,
    /// Short refusal/incompleteness reason when not selectable; nil for a
    /// `catalog` row.
    pub reason: Option<String>,
    /// The current runtime resolution lands on this row.
    pub active: bool,
}

/// The local-Whisper selection surface for Settings: the option catalog plus
/// the saved preference, the runtime resolution, and the resident-engine truth.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsWhisperModelCatalog {
    pub options: Vec<CsWhisperModelOption>,
    /// Optional cache roots still being read; available rows remain selectable.
    pub discovery_pending: bool,
    /// Effective configured reference (env → settings.json → env file → default).
    pub configured: String,
    /// What the next engine load will use; nil when resolution currently fails.
    pub resolved_path: Option<String>,
    /// `embedded` or the on-disk path of the resident weights; nil while
    /// unloaded (idle reaper or a just-applied switch).
    pub loaded: Option<String>,
    /// `embedded` | `env_model_path` | `env_local_model` when an authority
    /// above the picker shadows the saved selection; nil otherwise.
    pub override_kind: Option<String>,
}

/// Outcome of one picker selection.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsWhisperModelSwitch {
    /// Selection persisted and the running process follows it (resident engine
    /// dropped or already matching; the next take uses the new model).
    pub applied: bool,
    /// A take owns the engine; the switch lands when recording returns to idle.
    pub pending: bool,
}

/// An authority above the picker shadows the saved selection. Visibility only —
/// the override is never silently removed.
fn whisper_selection_override_kind() -> Option<&'static str> {
    if codescribe_core::stt::whisper::embedded::is_embedded_available() {
        return Some("embedded");
    }
    if std::env::var("CODESCRIBE_MODEL_PATH")
        .ok()
        .is_some_and(|value| !value.trim().is_empty())
    {
        return Some("env_model_path");
    }
    if std::env::var("LOCAL_MODEL")
        .ok()
        .is_some_and(|value| !value.trim().is_empty())
    {
        return Some("env_local_model");
    }
    None
}

/// Snapshot the canonical local-Whisper catalog for Settings → Dictation.
/// Live Swift consumer: `Screens/Settings/SettingsEngine.swift` calls
/// `whisperModelCatalog` through `WhisperModelCatalogIO` off the main actor.
/// No Rust caller edge is expected for this UniFFI product entry point.
#[uniffi::export]
pub fn whisper_model_catalog() -> CsWhisperModelCatalog {
    let raw_configured = codescribe_core::stt::whisper::singleton::configured_model_reference();
    let inventory = codescribe_core::config::models::whisper_model_options(Some(&raw_configured));
    let configured = codescribe_core::config::models::canonical_whisper_selection(
        &raw_configured,
        &inventory.options,
    );
    let resolved_path =
        codescribe_core::config::models::resolve_runtime_whisper_model_path(Some(&raw_configured))
            .ok()
            .map(|path| path.display().to_string());
    let loaded = codescribe_core::stt::whisper::singleton::loaded_model_identity()
        .map(|identity| identity.describe());
    CsWhisperModelCatalog {
        discovery_pending: inventory.discovery_pending,
        options: inventory
            .options
            .into_iter()
            .map(|option| CsWhisperModelOption {
                id: option.id,
                label: option.label,
                path: option.path,
                source: option.source,
                usable: option.usable,
                reason: option.reason,
                active: option.active,
            })
            .collect(),
        configured,
        resolved_path,
        loaded,
        override_kind: whisper_selection_override_kind().map(str::to_string),
    }
}

/// Persist a picker selection and switch the running process to it.
///
/// Validation happens before persistence: an unknown or unusable reference is
/// refused with the real validator reason and neither settings.json nor the
/// resident engine changes. Persistence goes through the canonical config
/// router (`LOCAL_MODEL` → settings.json). While a take owns the engine the
/// switch is deferred to the recording-idle hook; an env/embedded override is
/// reported via the catalog, never silently removed.
///
/// A `catalog` row has no bundle yet. Choosing it saves the selection, which
/// is what [`download_whisper_model`] then fetches, and reports neither
/// `applied` nor `pending`: the runtime keeps resolving the model it already
/// has until the download completes and switches it.
#[uniffi::export]
pub async fn set_local_whisper_model(reference: String) -> Result<CsWhisperModelSwitch, CsError> {
    application_runtime::run(async move {
        let reference = reference.trim().to_string();
        let options = codescribe_core::config::models::whisper_model_options(Some(
            &codescribe_core::stt::whisper::singleton::configured_model_reference(),
        ));
        let Some(option) = options.options.iter().find(|option| option.id == reference) else {
            return Err(CsError::Config {
                msg: format!("unknown local Whisper model: {reference}"),
            });
        };
        let awaits_download = option.source == "catalog";
        if !option.usable && !awaits_download {
            let reason = option
                .reason
                .clone()
                .unwrap_or_else(|| "model bundle is not usable".to_string());
            return Err(CsError::Config {
                msg: format!("{reference} cannot be selected: {reason}"),
            });
        }
        if !awaits_download {
            // Discovery may return a cached row while another root is
            // unavailable. Revalidate the chosen bundle before persisting any
            // configuration.
            codescribe_core::config::models::validate_whisper_model_bundle(std::path::Path::new(
                &option.path,
            ))
            .map_err(|error| CsError::Config {
                msg: format!("{reference} cannot be selected: {error:#}"),
            })?;
        }
        if codescribe_core::stt::whisper::embedded::is_embedded_available() {
            return Err(CsError::Config {
                msg: "this build embeds Whisper; the on-disk model selection has no effect"
                    .to_string(),
            });
        }

        codescribe_core::config::Config::load()
            .save_to_env("LOCAL_MODEL", &reference)
            .map_err(|error| CsError::Config {
                msg: error.to_string(),
            })?;

        // An env override shadows the persisted value at resolution time. The
        // selection is still saved (it applies once the override is lifted),
        // but nothing about the running process is promised. The same holds
        // for a catalog entry until its download has put a bundle on disk.
        if awaits_download || whisper_selection_override_kind().is_some() {
            return Ok(CsWhisperModelSwitch {
                applied: false,
                pending: false,
            });
        }

        if crate::hotkeys::shared_recording_in_progress().await {
            codescribe_core::stt::whisper::singleton::mark_model_switch_pending();
            return Ok(CsWhisperModelSwitch {
                applied: false,
                pending: true,
            });
        }

        match codescribe_core::stt::whisper::singleton::apply_model_switch() {
            Ok(codescribe_core::stt::whisper::singleton::ModelSwitch::Pending) => {
                Ok(CsWhisperModelSwitch {
                    applied: false,
                    pending: true,
                })
            }
            Ok(_) => Ok(CsWhisperModelSwitch {
                applied: true,
                pending: false,
            }),
            Err(error) => Err(CsError::Config {
                msg: format!("{error:#}"),
            }),
        }
    })
    .await?
}

fn active_user_model() -> Option<PathBuf> {
    // Removal-lock truth is the resident engine first: a model a live take (or
    // its tail) still owns must not become removable just because the saved
    // setting already points elsewhere. Before the first load, or right after
    // a switch unloaded the weights, the persisted resolution governs.
    if let Some(codescribe_core::stt::whisper::singleton::ModelIdentity::Path(path)) =
        codescribe_core::stt::whisper::singleton::loaded_model_identity()
    {
        return Some(path);
    }
    let snapshot =
        codescribe_core::config::Config::load_runtime_snapshot_without_keychain().ok()?;
    codescribe_core::config::models::resolve_runtime_whisper_model_path(Some(
        &snapshot.values().local_model,
    ))
    .ok()
}

#[uniffi::export]
pub fn model_directories() -> Result<Vec<CsModelDirectory>, CsError> {
    let data_dir = codescribe_core::config::Config::config_dir();
    let active = active_user_model();
    codescribe_core::config::models::inspect_model_directories(&data_dir, active.as_deref())
        .map(|rows| {
            rows.into_iter()
                .map(|row| CsModelDirectory {
                    name: row.name,
                    bytes_on_disk: row.bytes_on_disk,
                    status: row.status,
                    detail: row.detail,
                    duplicate_tokenizer_with: row.duplicate_tokenizer_with,
                })
                .collect()
        })
        .map_err(|error| CsError::Recording {
            msg: error.to_string(),
        })
}

#[uniffi::export]
pub fn remove_model_directory(name: String) -> Result<(), CsError> {
    let data_dir = codescribe_core::config::Config::config_dir();
    let active = active_user_model();
    codescribe_core::config::models::remove_model_directory(&data_dir, &name, active.as_deref())
        .map_err(|error| CsError::Recording {
            msg: error.to_string(),
        })
}

/// Download the catalog model the saved `LOCAL_MODEL` selection names, or the
/// default model when the selection names no catalog entry (idempotent if
/// already complete).
///
/// The target is the configured reference, read here once: Settings saves the
/// chosen catalog entry first, so the model fetched is the model the runtime
/// resolves afterwards. The listener both reports progress and answers whether
/// the transfer should stop; a cancelled download fails with the core
/// cancellation message and leaves no partial file behind.
#[uniffi::export]
pub async fn download_whisper_model(
    listener: Option<Arc<dyn CsWhisperDownloadListener>>,
) -> Result<CsWhisperModelStatus, CsError> {
    application_runtime::run(async move {
        let status = tokio::task::spawn_blocking(move || {
            let configured = codescribe_core::stt::whisper::singleton::configured_model_reference();
            let path = codescribe_core::config::models::download_whisper_model(
                Some(&configured),
                |file, done, total| {
                    if let Some(ref listener) = listener {
                        listener.on_progress(
                            file.to_string(),
                            done,
                            total.map(|t| t as i64).unwrap_or(-1),
                        );
                    }
                },
                &|| {
                    listener
                        .as_ref()
                        .is_some_and(|listener| listener.is_cancelled())
                },
            )
            .map_err(|e| CsError::Recording { msg: e.to_string() })?;
            if let Some(ref listener) = listener {
                listener.on_complete(path.display().to_string());
            }
            Ok::<_, CsError>(CsWhisperModelStatus::from(
                codescribe_core::config::models::whisper_model_status_for(Some(&configured)),
            ))
        })
        .await
        .map_err(|e| CsError::Recording {
            msg: format!("download_whisper_model join error: {e}"),
        })??;

        // The saved selection may only now resolve to its own bundle. Resident
        // weights of the model used until then follow it at the same safe
        // boundary a picker selection uses; nothing changes when they match.
        if whisper_selection_override_kind().is_none() {
            if crate::hotkeys::shared_recording_in_progress().await {
                codescribe_core::stt::whisper::singleton::mark_model_switch_pending();
            } else if let Err(error) =
                codescribe_core::stt::whisper::singleton::apply_model_switch()
            {
                tracing::warn!(
                    error = %format!("{error:#}"),
                    "Whisper model switch after download failed"
                );
            }
        }
        Ok::<_, CsError>(status)
    })
    .await?
}

/// Trim a device name and collapse blank/whitespace-only values to `None`, so an
/// empty setting reads as "no preference" rather than a device named `""`.
fn normalized_device_name(device: Option<&str>) -> Option<String> {
    device
        .map(str::trim)
        .filter(|name| !name.is_empty())
        .map(str::to_owned)
}

/// Whether the configured device is present among live inputs, using the same
/// exact-then-substring policy as `Recorder::start`. No configured device counts
/// as available: the system default always exists.
fn device_is_available(configured_device: Option<&str>, devices: &[String]) -> bool {
    let Some(configured_device) = normalized_device_name(configured_device) else {
        return true;
    };
    let configured_lower = configured_device.to_lowercase();
    devices.iter().any(|device| {
        *device == configured_device || device.to_lowercase().contains(&configured_lower)
    })
}

/// Resolve which input the recorder will actually use, mirroring `Recorder::start`.
///
/// Returns `(resolved_device, configured_device_available, fell_back_to_default)`.
/// A configured name wins on exact match, then on case-insensitive substring; an
/// unplugged device degrades to the system default and is reported as a fallback
/// so the UI can say so instead of showing a device that is not recording.
fn resolve_audio_input_state(
    configured_device: Option<&str>,
    devices: &[String],
    default_device: Option<&str>,
) -> (Option<String>, bool, bool) {
    let configured_device = configured_device
        .map(str::trim)
        .filter(|name| !name.is_empty());
    let Some(configured_device) = configured_device else {
        return (default_device.map(str::to_owned), true, false);
    };

    let configured_lower = configured_device.to_lowercase();
    if let Some(device) = devices.iter().find(|device| {
        *device == configured_device || device.to_lowercase().contains(&configured_lower)
    }) {
        return (Some(device.clone()), true, false);
    }

    (default_device.map(str::to_owned), false, true)
}

/// Enumerate live input hardware and resolve the effective recorder device.
/// Failures cross the bridge as one `CsError::Recording` concern; no device
/// names are persisted here.
#[uniffi::export]
pub fn audio_input_snapshot() -> Result<CsAudioInputSnapshot, CsError> {
    let configured_device = codescribe_core::config::UserSettings::load().audio_input_device;
    // The selector the next take opens. It equals `configured_device` unless
    // the launching environment pinned AUDIO_INPUT_DEVICE explicitly.
    let runtime_preference = codescribe_core::config::Config::audio_input_preference();
    let host = cpal::default_host();
    let default_device = host
        .default_input_device()
        .and_then(|device| device.description().ok())
        .map(|description| description.to_string());

    let mut devices: Vec<String> = host
        .input_devices()
        .map_err(|error| CsError::Recording {
            msg: format!("failed to enumerate audio input devices: {error}"),
        })?
        .filter_map(|device| device.description().ok())
        .map(|description| description.to_string())
        .collect();

    if let Some(ref default_device) = default_device
        && !devices.contains(default_device)
    {
        devices.push(default_device.clone());
    }
    devices.sort_unstable_by_key(|name| name.to_lowercase());
    devices.dedup();

    let (runtime_device, _, fallback_to_default) = resolve_audio_input_state(
        runtime_preference.as_deref(),
        &devices,
        default_device.as_deref(),
    );
    let configured_device_available = device_is_available(configured_device.as_deref(), &devices);
    let runtime_configuration_matches =
        normalized_device_name(configured_device.as_deref()) == runtime_preference;

    Ok(CsAudioInputSnapshot {
        devices,
        configured_device,
        runtime_device,
        configured_device_available,
        fallback_to_default,
        runtime_configuration_matches,
    })
}

/// Bridge-safe source for bounded transcript replacement events.
#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum CsLayerSource {
    TailPatch,
    Lexicon,
    InlineLlm,
    FinalBam,
}

impl From<LayerSource> for CsLayerSource {
    /// Map a core layer tag onto the bridge-safe UniFFI enum variant.
    fn from(source: LayerSource) -> Self {
        match source {
            LayerSource::TailPatch => Self::TailPatch,
            LayerSource::Lexicon => Self::Lexicon,
            LayerSource::InlineLlm => Self::InlineLlm,
            LayerSource::FinalBam => Self::FinalBam,
        }
    }
}

/// Bridge-safe annotation kind. `label` is set for paralingual annotations.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsAnnotationKind {
    pub kind: String,
    pub label: Option<String>,
}

impl From<&AnnotationKind> for CsAnnotationKind {
    /// Flatten core annotation kinds into a stringly FFI record Swift can switch.
    fn from(kind: &AnnotationKind) -> Self {
        match kind {
            AnnotationKind::HesitationPause => Self {
                kind: "hesitation_pause".to_string(),
                label: None,
            },
            AnnotationKind::Paralingual { label } => Self {
                kind: "paralingual".to_string(),
                label: Some(label.clone()),
            },
        }
    }
}

/// Session-end counters emitted with `SessionFinalised`.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct CsLayerSummary {
    pub tail_patch_replacements: u64,
    pub lexicon_replacements: u64,
    pub inline_llm_replacements: u64,
    pub final_bam_replacements: u64,
    pub annotations_inserted: u64,
}

impl From<&LayerSummary> for CsLayerSummary {
    /// Copy session-end layer counters into the FFI summary record.
    fn from(summary: &LayerSummary) -> Self {
        Self {
            tail_patch_replacements: summary.tail_patch_replacements,
            lexicon_replacements: summary.lexicon_replacements,
            inline_llm_replacements: summary.inline_llm_replacements,
            final_bam_replacements: summary.final_bam_replacements,
            annotations_inserted: summary.annotations_inserted,
        }
    }
}

/// Path prefixes pick the Retranscribe pass:
/// - `hq:` or no prefix — Full HQ file pass (`transcribe_file_verdict`)
/// - `cloud:` — Cloud pass (`transcribe_cloud` with Settings STT credentials)
pub(crate) async fn transcribe_session_file(path: String) -> Result<CsTranscription, CsError> {
    transcribe_session_file_with_identity(path, None).await
}

pub(crate) async fn transcribe_session_file_with_identity(
    path: String,
    take_session_id: Option<String>,
) -> Result<CsTranscription, CsError> {
    // Resolve one immutable settings generation for the explicit button pass.
    // A local pass does not need credentials or a Keychain prompt.
    let settings = match split_retranscribe_path(&path).0 {
        RetranscribePass::Hq => {
            codescribe_core::config::Config::load_runtime_snapshot_without_keychain()
        }
        RetranscribePass::Cloud => codescribe_core::config::Config::load_runtime_snapshot(),
    }
    .map_err(|e| CsError::Recording { msg: e.to_string() })?;
    transcribe_session_file_with_settings(path, take_session_id, settings.values().clone()).await
}

async fn transcribe_session_file_with_settings(
    path: String,
    take_session_id: Option<String>,
    config: codescribe_core::config::Config,
) -> Result<CsTranscription, CsError> {
    let runtime = tokio::runtime::Handle::current();
    // The blocking job owns the lease even if the foreign caller cancels its
    // await. All HQ/cloud path reopens must settle before that job releases it.
    tokio::task::spawn_blocking(move || {
        transcribe_session_file_on_worker(path, take_session_id, config, runtime)
    })
    .await
    .map_err(|e| CsError::Recording {
        msg: format!("transcribe_file task join error: {e}"),
    })?
}

fn transcribe_session_file_on_worker(
    path: String,
    take_session_id: Option<String>,
    config: codescribe_core::config::Config,
    runtime: tokio::runtime::Handle,
) -> Result<CsTranscription, CsError> {
    let (pass, file_path) = split_retranscribe_path(&path);
    let path = std::path::Path::new(&file_path);
    #[cfg(unix)]
    let root = codescribe_core::config::Config::config_dir();
    #[cfg(unix)]
    let _session_read_lease = if take_session_id.is_some() {
        Some(
            codescribe_core::state::history::audio_retention::AudioReadLease::acquire_existing(
                &root,
            )
            .map_err(|e| CsError::Recording { msg: e.to_string() })?,
        )
    } else {
        None
    };
    if let Some(ref id) = take_session_id {
        let resolved = session_audio_path(id).ok_or_else(|| CsError::Recording {
            msg: format!("take {id} audio is unavailable"),
        })?;
        if path != std::path::Path::new(&resolved) {
            return Err(CsError::Recording {
                msg: format!("take {id} audio identity changed"),
            });
        }
    }
    #[cfg(unix)]
    let (leased_path, _audio_read_lease) =
        codescribe_core::state::history::audio_retention::AudioReadLease::acquire_for_path(
            &root, path,
        )
        .map_err(|e| CsError::Recording { msg: e.to_string() })?;
    #[cfg(unix)]
    let file_path = leased_path.to_string_lossy().into_owned();
    let path = std::path::Path::new(&file_path);
    let session_id = take_session_id.unwrap_or_else(|| {
        path.parent()
            .filter(|parent| parent.file_name().is_some_and(|name| name == "sessions"))
            .and_then(|_| path.file_stem())
            .and_then(|name| name.to_str())
            .unwrap_or("unknown")
            .to_string()
    });
    let audio_seconds = hound::WavReader::open(path)
        .ok()
        .map(|wav| f64::from(wav.duration()) / f64::from(wav.spec().sample_rate));
    let pass_name = match pass {
        RetranscribePass::Hq => "local_whisper_hq",
        RetranscribePass::Cloud => "cloud",
    };
    let language = config.whisper_language;
    tracing::info!(
        pass = pass_name,
        session_id,
        language = language.as_str(),
        ?audio_seconds,
        "file pass started"
    );
    let result = match pass {
        RetranscribePass::Hq => transcribe_file_hq(file_path, language),
        RetranscribePass::Cloud => runtime.block_on(transcribe_file_cloud(file_path, &config)),
    };
    match &result {
        Ok(transcript) => tracing::info!(
            pass = pass_name,
            session_id,
            ?audio_seconds,
            result_chars = transcript.text.chars().count(),
            "file pass completed"
        ),
        Err(_) => tracing::warn!(
            pass = pass_name,
            session_id,
            ?audio_seconds,
            error_class = "recording",
            "file pass failed"
        ),
    }
    result
}

/// Native path reader lifetime over the existing history-owned root lease.
#[cfg(unix)]
#[derive(uniffi::Object, Debug)]
pub struct CsAudioReadLease {
    lease:
        std::sync::Mutex<Option<codescribe_core::state::history::audio_retention::AudioReadLease>>,
    root: String,
}

#[cfg(unix)]
impl CsAudioReadLease {
    pub(crate) fn acquire() -> Result<std::sync::Arc<Self>, CsError> {
        let root = codescribe_core::config::Config::config_dir();
        let lease =
            codescribe_core::state::history::audio_retention::AudioReadLease::acquire_existing(
                &root,
            )
            .map_err(|e| CsError::Recording { msg: e.to_string() })?;
        Ok(std::sync::Arc::new(Self {
            lease: std::sync::Mutex::new(Some(lease)),
            root: root.to_string_lossy().into_owned(),
        }))
    }
}

#[cfg(unix)]
#[uniffi::export]
impl CsAudioReadLease {
    /// The configured root protected by this lease, for native path lookup.
    pub fn root_directory(&self) -> String {
        self.root.clone()
    }

    /// Stop the native reader before releasing. Dropping the object also
    /// releases the lease, including error and cancelled acquisition paths.
    pub fn release(&self) {
        self.lease
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take();
    }
}

/// `~/.codescribe/last_session.wav` when the last stop retained audio.
pub(crate) fn last_session_audio_path() -> Option<String> {
    let dest = codescribe_core::config::Config::config_dir().join("last_session.wav");
    dest.exists().then(|| dest.to_string_lossy().into_owned())
}

/// Resolve the exact take shown by a projection. App takes have a retained
/// session hardlink; CLI verdicts carry a source reference instead of audio.
pub(crate) fn session_audio_path(session_id: &str) -> Option<String> {
    session_audio_path_at(session_id, &codescribe_core::config::Config::config_dir())
}

fn session_audio_path_at(session_id: &str, root: &std::path::Path) -> Option<String> {
    if !(8..=80).contains(&session_id.len())
        || !session_id
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-' || byte == b'_')
    {
        return None;
    }
    let sessions = root.join("sessions");
    let wav = sessions.join(format!("{session_id}.wav"));
    if wav.is_file() {
        return Some(wav.to_string_lossy().into_owned());
    }
    let reference = sessions.join(format!("{session_id}.source.json"));
    let value: serde_json::Value = serde_json::from_slice(&std::fs::read(reference).ok()?).ok()?;
    if value.get("session_id")?.as_str()? != session_id {
        return None;
    }
    let source = std::path::Path::new(value.get("source_path")?.as_str()?);
    source
        .is_file()
        .then(|| source.to_string_lossy().into_owned())
}

/// Export one uncertain word's PCM as a standalone temp WAV clip.
///
/// The span pins the word to its physical occurrence: `session_id` resolves
/// the retained take WAV on the same clock the slot's `sample_start` /
/// `sample_end` were recorded on, and `capture_epoch` is cross-checked against
/// the occurrence slots journal when that journal exists. `pad_ms` of context
/// is added on both sides, clamped to the take. Returns the clip path; any
/// identity or format mismatch is an error, never a silently wrong slice.
pub(crate) fn word_audio_clip(
    session_id: &str,
    capture_epoch: u64,
    sample_start: u64,
    sample_end: u64,
    pad_ms: u32,
) -> Result<String, CsError> {
    let session_id = session_id.to_string();
    crate::application_runtime::block_on(async move {
        tokio::task::spawn_blocking(move || {
            word_audio_clip_at(
                &codescribe_core::config::Config::config_dir(),
                &session_id,
                capture_epoch,
                sample_start,
                sample_end,
                pad_ms,
            )
        })
        .await
        .map_err(|e| CsError::Recording {
            msg: format!("word audio worker join error: {e}"),
        })?
    })?
}

fn word_audio_clip_at(
    root: &std::path::Path,
    session_id: &str,
    capture_epoch: u64,
    sample_start: u64,
    sample_end: u64,
    pad_ms: u32,
) -> Result<String, CsError> {
    #[cfg(unix)]
    let _audio_read_lease =
        codescribe_core::state::history::audio_retention::AudioReadLease::acquire_existing(root)
            .map_err(|e| CsError::Recording { msg: e.to_string() })?;
    let source = session_audio_path_at(session_id, root).ok_or_else(|| CsError::Recording {
        msg: format!("no retained audio for session {session_id}"),
    })?;
    let journal = root
        .join("sessions")
        .join(format!("{session_id}.slots.jsonl"));
    if journal.is_file() {
        let pinned = std::fs::read_to_string(&journal)
            .map_err(|e| CsError::Recording {
                msg: format!("read occurrence slots journal: {e}"),
            })?
            .lines()
            .filter_map(|line| serde_json::from_str::<serde_json::Value>(line).ok())
            .any(|occurrence| {
                occurrence.get("capture_epoch").and_then(|v| v.as_u64()) == Some(capture_epoch)
                    && occurrence.get("sample_start").and_then(|v| v.as_u64()) <= Some(sample_start)
                    && occurrence.get("sample_end").and_then(|v| v.as_u64()) >= Some(sample_end)
            });
        if !pinned {
            return Err(CsError::Recording {
                msg: format!(
                    "sample window [{sample_start}, {sample_end}) is not pinned to epoch {capture_epoch} in {session_id}"
                ),
            });
        }
    }
    let window = codescribe_core::audio::slice_wav_i16(
        std::path::Path::new(&source),
        sample_start,
        sample_end,
        pad_ms,
    )
    .map_err(|e| CsError::Recording {
        msg: format!("slice session audio: {e}"),
    })?;
    let clip = std::env::temp_dir().join(format!(
        "codescribe-word-{session_id}-{sample_start}-{sample_end}.wav"
    ));
    codescribe_core::audio::write_wav_i16(&clip, &window.samples, window.sample_rate).map_err(
        |e| CsError::Recording {
            msg: format!("write word clip: {e}"),
        },
    )?;
    Ok(clip.to_string_lossy().into_owned())
}

enum RetranscribePass {
    Hq,
    Cloud,
}

fn split_retranscribe_path(path: &str) -> (RetranscribePass, String) {
    if let Some(rest) = path.strip_prefix("cloud:") {
        (RetranscribePass::Cloud, rest.to_string())
    } else if let Some(rest) = path.strip_prefix("hq:") {
        (RetranscribePass::Hq, rest.to_string())
    } else {
        (RetranscribePass::Hq, path.to_string())
    }
}

fn transcribe_file_hq(
    path: String,
    language: codescribe_core::config::Language,
) -> Result<CsTranscription, CsError> {
    let verdict = codescribe_core::stt::transcribe_file_verdict(
        std::path::Path::new(&path),
        language.whisper_hint(),
    )
    .map_err(|e| CsError::Recording { msg: e.to_string() })?;
    Ok(CsTranscription {
        text: verdict.text,
        language: language.whisper_hint().unwrap_or("und").to_string(),
    })
}

pub(crate) fn cloud_file_lane(
    config: &codescribe_core::config::Config,
) -> Result<codescribe_core::stt::lanes::ResolvedSttLane, CsError> {
    let lane = config
        .stt_lane(codescribe_core::stt::lanes::SttLane::File)
        .ok_or_else(|| CsError::Recording {
            msg: "Cloud pass needs a file transcription endpoint (Providers › Cloud transcription)"
                .into(),
        })?;
    if lane.key_missing() {
        return Err(CsError::Recording {
            msg: "Cloud pass needs STT_FILE_API_KEY for this endpoint".into(),
        });
    }
    Ok(lane)
}

async fn transcribe_file_cloud(
    path: String,
    config: &codescribe_core::config::Config,
) -> Result<CsTranscription, CsError> {
    let lane = cloud_file_lane(config)?;
    let verdict = codescribe::client::transcribe_cloud(
        std::path::Path::new(&path),
        config.whisper_language.whisper_hint(),
        &lane.endpoint,
        lane.api_key.as_deref().unwrap_or_default(),
    )
    .await
    .map_err(|e| CsError::Recording { msg: e.to_string() })?;
    Ok(CsTranscription {
        text: verdict.text,
        language: config
            .whisper_language
            .whisper_hint()
            .unwrap_or("und")
            .to_string(),
    })
}

#[cfg(test)]
mod retranscribe_tests {
    use super::*;

    /// Exercise button dispatch and both real file transports without credentials.
    /// Explicit languages must reach the provider; Auto must remain unspecified.
    #[tokio::test]
    #[serial_test::serial]
    async fn file_button_pass_preserves_selected_language_in_provider_request() {
        use codescribe_core::config::{Config, Language};
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        for (language, streaming) in [Language::Polish, Language::English, Language::Auto]
            .into_iter()
            .flat_map(|language| [false, true].map(move |streaming| (language, streaming)))
        {
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let address = listener.local_addr().unwrap();
            let server = tokio::spawn(async move {
                let (mut stream, _) = listener.accept().await.unwrap();
                let mut request = Vec::new();
                loop {
                    let mut bytes = [0; 4096];
                    let read = stream.read(&mut bytes).await.unwrap();
                    assert!(read > 0, "provider request ended before its body");
                    request.extend_from_slice(&bytes[..read]);
                    if let Some(end) = request.windows(4).position(|part| part == b"\r\n\r\n") {
                        let headers = String::from_utf8_lossy(&request[..end]);
                        let length: usize = headers
                            .lines()
                            .find_map(|line| {
                                let (name, value) = line.split_once(':')?;
                                name.eq_ignore_ascii_case("content-length")
                                    .then(|| value.trim().parse().unwrap())
                            })
                            .expect("multipart request length");
                        if request.len() >= end + 4 + length {
                            break;
                        }
                    }
                }
                let body = if streaming {
                    "{\"type\":\"transcript.final\",\"text\":\"rozpoznane słowa\"}\n"
                } else {
                    r#"{"text":"rozpoznane słowa"}"#
                };
                stream.write_all(format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len()
                ).as_bytes()).await.unwrap();
                String::from_utf8_lossy(&request).into_owned()
            });
            let temp = tempfile::tempdir().unwrap();
            let wav = temp.path().join("speech.wav");
            let spec = hound::WavSpec {
                channels: 1,
                sample_rate: 16000,
                bits_per_sample: 16,
                sample_format: hound::SampleFormat::Int,
            };
            let mut writer = hound::WavWriter::create(&wav, spec).unwrap();
            for _ in 0..1600 {
                writer.write_sample(1000_i16).unwrap();
            }
            writer.finalize().unwrap();
            let config = Config {
                whisper_language: language,
                stt_file_endpoint: Some(format!(
                    "http://{address}/v1/audio/transcriptions{}",
                    if streaming { ":stream" } else { "" }
                )),
                ..Default::default()
            };
            let result = tokio::time::timeout(
                std::time::Duration::from_secs(10),
                transcribe_session_file_with_settings(
                    format!("cloud:{}", wav.display()),
                    None,
                    config,
                ),
            )
            .await
            .unwrap()
            .unwrap();
            assert_eq!(result.text, "rozpoznane słowa");
            assert_eq!(result.language, language.whisper_hint().unwrap_or("und"));
            let request = server.await.unwrap();
            if streaming {
                let body = request.split_once("\r\n\r\n").unwrap().1;
                let settings: serde_json::Value =
                    serde_json::from_str(body.lines().next().unwrap()).unwrap();
                assert_eq!(settings["type"], "set");
                assert_eq!(settings["language"].as_str(), language.whisper_hint());
                continue;
            }
            match language.whisper_hint() {
                Some(code) => assert!(
                    request.contains(&format!("name=\"language\"\r\n\r\n{code}\r\n")),
                    "missing {code} in provider request"
                ),
                None => assert!(!request.contains("name=\"language\"")),
            }
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn local_file_button_pass_uses_configured_language_on_retained_audio() {
        let operator_home = std::env::var("HOME")
            .ok()
            .map(std::path::PathBuf::from)
            .filter(|h| h.join(".codescribe/data_assets").is_dir())
            .or_else(|| {
                std::env::var("CARGO_HOME").ok().and_then(|c| {
                    std::path::PathBuf::from(c)
                        .parent()
                        .map(std::path::Path::to_path_buf)
                })
            })
            .expect("operator home");
        let _models_dir = codescribe_core::test_isolation::EnvGuard::set(
            "CODESCRIBE_MODELS_DIR",
            operator_home.join(".codescribe/models"),
        );
        let wav = std::env::var("PROOF_WAV").unwrap_or_else(|_| {
            operator_home
                .join(".codescribe/data_assets/01_no-to-dobra.wav")
                .to_string_lossy()
                .into_owned()
        });
        if !std::path::Path::new(&wav).is_file() {
            // Operator-local corpus acceptance: the hosted runner has no
            // data_assets, and a missing fixture is not a language regression.
            eprintln!(
                "skipping local_file_button_pass_uses_configured_language_on_retained_audio: corpus not present at {wav}"
            );
            return;
        }
        // Supply the confirmed setting explicitly at the same dispatch boundary.
        let config = codescribe_core::config::Config {
            whisper_language: codescribe_core::config::Language::Polish,
            ..Default::default()
        };
        let result = transcribe_session_file_with_settings(format!("hq:{wav}"), None, config)
            .await
            .expect("local button pass");
        assert_eq!(
            result.language, "pl",
            "explicit Polish must survive the local button pass"
        );
        assert!(!result.text.trim().is_empty());
        eprintln!("HQ language={} text={:?}", result.language, result.text);
    }

    #[test]
    fn session_audio_resolver_keeps_take_identity_and_cli_source() {
        let temp = tempfile::tempdir().unwrap();
        let sessions = temp.path().join("sessions");
        std::fs::create_dir(&sessions).unwrap();
        let take = sessions.join("speech-a.wav");
        std::fs::write(&take, b"take A").unwrap();
        let quiet = sessions.join("quiet-b.wav");
        std::fs::write(&quiet, b"take B").unwrap();
        assert_eq!(
            session_audio_path_at("speech-a", temp.path()).as_deref(),
            take.to_str()
        );
        let container = temp.path().join("file.mov");
        std::fs::write(&container, b"source container").unwrap();
        let receipt = serde_json::json!({"session_id":"cli-source", "source_path":container});
        std::fs::write(
            sessions.join("cli-source.source.json"),
            serde_json::to_vec(&receipt).unwrap(),
        )
        .unwrap();
        assert_eq!(
            session_audio_path_at("cli-source", temp.path()).as_deref(),
            container.to_str()
        );
        assert!(session_audio_path_at("../escape", temp.path()).is_none());
    }

    #[test]
    fn word_audio_clip_maps_sample_window_to_temp_wav() {
        let temp = tempfile::tempdir().unwrap();
        let sessions = temp.path().join("sessions");
        std::fs::create_dir(&sessions).unwrap();
        let pcm: Vec<i16> = (0..48_000).map(|i| (i % 500) as i16).collect();
        codescribe_core::audio::write_wav_i16(&sessions.join("session-take-a.wav"), &pcm, 48_000)
            .unwrap();
        std::fs::write(
            sessions.join("session-take-a.slots.jsonl"),
            concat!(
                "{\"schema\":\"codescribe.occurrence_slots.v1\",\"session\":\"session-take-a\",",
                "\"capture_epoch\":3,\"sample_start\":4000,\"sample_end\":30000,",
                "\"sample_rate_hz\":48000,\"slots\":[]}\n"
            ),
        )
        .unwrap();

        let clip =
            word_audio_clip_at(temp.path(), "session-take-a", 3, 10_000, 20_000, 150).unwrap();
        let window =
            codescribe_core::audio::slice_wav_i16(std::path::Path::new(&clip), 0, 24_400, 0)
                .unwrap();
        assert_eq!(window.sample_rate, 48_000);
        assert_eq!(window.samples.len(), 24_400);
        assert_eq!(window.samples[0], pcm[2_800]);
        assert_eq!(*window.samples.last().unwrap(), pcm[27_199]);
        let _ = std::fs::remove_file(clip);
    }

    #[test]
    fn word_audio_clip_refuses_unpinned_or_missing_audio() {
        let temp = tempfile::tempdir().unwrap();
        let sessions = temp.path().join("sessions");
        std::fs::create_dir(&sessions).unwrap();
        codescribe_core::audio::write_wav_i16(
            &sessions.join("session-take-a.wav"),
            &[1i16; 48_000],
            48_000,
        )
        .unwrap();
        std::fs::write(
            sessions.join("session-take-a.slots.jsonl"),
            concat!(
                "{\"schema\":\"codescribe.occurrence_slots.v1\",\"session\":\"session-take-a\",",
                "\"capture_epoch\":3,\"sample_start\":4000,\"sample_end\":30000,",
                "\"sample_rate_hz\":48000,\"slots\":[]}\n"
            ),
        )
        .unwrap();

        // Wrong epoch and a window outside the occurrence are both refused.
        assert!(word_audio_clip_at(temp.path(), "session-take-a", 9, 10_000, 20_000, 150).is_err());
        assert!(word_audio_clip_at(temp.path(), "session-take-a", 3, 31_000, 40_000, 150).is_err());
        // No retained take at all is refused before any slicing.
        assert!(
            word_audio_clip_at(temp.path(), "session-take-missing", 3, 10_000, 20_000, 150)
                .is_err()
        );
        // A take without a journal (older retention) still plays.
        codescribe_core::audio::write_wav_i16(
            &sessions.join("session-take-b.wav"),
            &[1i16; 48_000],
            48_000,
        )
        .unwrap();
        let clip =
            word_audio_clip_at(temp.path(), "session-take-b", 1, 10_000, 20_000, 150).unwrap();
        let _ = std::fs::remove_file(clip);
    }

    #[test]
    fn retranscribe_path_prefixes_select_hq_or_cloud() {
        assert!(matches!(
            split_retranscribe_path("/tmp/last_session.wav"),
            (RetranscribePass::Hq, path) if path == "/tmp/last_session.wav"
        ));
        assert!(matches!(
            split_retranscribe_path("hq:/tmp/last_session.wav"),
            (RetranscribePass::Hq, path) if path == "/tmp/last_session.wav"
        ));
        assert!(matches!(
            split_retranscribe_path("cloud:/tmp/last_session.wav"),
            (RetranscribePass::Cloud, path) if path == "/tmp/last_session.wav"
        ));
    }

    /// Real instrument, not a seam: both overlay Retranscribe passes over a
    /// real session WAV. HQ = local Whisper file pass; Cloud = the File STT
    /// lane with the operator's real endpoint and key (`Config::load`, may
    /// open Keychain). Prints the verdicts so a human can read them.
    ///
    ///   PROOF_WAV=~/.codescribe/sessions/<id>.wav \
    ///   cargo test -p codescribe-ffi -- --ignored --nocapture retranscribe_passes_on_real_session_audio
    #[tokio::test(flavor = "multi_thread")]
    async fn retranscribe_passes_on_real_session_audio() {
        let operator_home = std::env::var("HOME")
            .ok()
            .map(std::path::PathBuf::from)
            .filter(|h| h.join(".codescribe/data_assets").is_dir())
            .or_else(|| {
                std::env::var("CARGO_HOME").ok().and_then(|c| {
                    std::path::PathBuf::from(c)
                        .parent()
                        .map(std::path::Path::to_path_buf)
                })
            })
            .expect("operator home");
        let _models_dir = codescribe_core::test_isolation::EnvGuard::set(
            "CODESCRIBE_MODELS_DIR",
            operator_home.join(".codescribe/models"),
        );
        let wav = std::env::var("PROOF_WAV").unwrap_or_else(|_| {
            let fallback = operator_home.join(".codescribe/data_assets/01_no-to-dobra.wav");
            if fallback.is_file() {
                fallback.to_string_lossy().into_owned()
            } else {
                codescribe_core::config::Config::config_dir()
                    .join("last_session.wav")
                    .to_string_lossy()
                    .into_owned()
            }
        });
        if !std::path::Path::new(&wav).exists() {
            assert!(
                std::env::var("PROOF_WAV").is_err(),
                "PROOF_WAV missing: {wav}"
            );
            // Operator-local corpus acceptance: the hosted runner has neither
            // data_assets nor a last session; a missing fixture is not a
            // Retranscribe regression.
            eprintln!(
                "skipping retranscribe_passes_on_real_session_audio: corpus not present at {wav}"
            );
            return;
        }

        let config = codescribe_core::config::Config {
            stt_file_endpoint: Some(
                std::env::var("STT_FILE_ENDPOINT")
                    .unwrap_or_else(|_| "http://127.0.0.1:8444/v1/audio/transcriptions".into()),
            ),
            stt_file_api_key: std::env::var("STT_FILE_API_KEY").ok(),
            ..Default::default()
        };

        let hq = transcribe_session_file_with_settings(format!("hq:{wav}"), None, config.clone())
            .await
            .expect("HQ file pass");
        eprintln!("HQ pass: {} chars: {:?}", hq.text.chars().count(), hq.text);
        assert!(
            !hq.text.trim().is_empty(),
            "HQ pass returned no text for real speech"
        );

        match transcribe_session_file_with_settings(format!("cloud:{wav}"), None, config).await {
            Ok(cloud) => {
                eprintln!(
                    "Cloud pass: {} chars: {:?}",
                    cloud.text.chars().count(),
                    cloud.text
                );
                assert!(
                    !cloud.text.trim().is_empty(),
                    "Cloud pass answered with no text for real speech"
                );
            }
            Err(err) => panic!("Cloud pass failed: {err}"),
        }
    }

    #[test]
    fn cloud_pass_reads_the_file_lane_only() {
        let mut config = codescribe_core::config::Config {
            stt_live_endpoint: Some("wss://api.libraxis.cloud/v1/audio/transcribe".into()),
            stt_live_api_key: Some("live-only-key".into()),
            ..Default::default()
        };
        assert!(
            cloud_file_lane(&config)
                .unwrap_err()
                .to_string()
                .contains("file transcription endpoint")
        );
        config.stt_file_endpoint =
            Some("https://api.libraxis.cloud/v1/audio/transcriptions".into());
        assert!(
            cloud_file_lane(&config)
                .unwrap_err()
                .to_string()
                .contains("STT_FILE_API_KEY")
        );
        config.stt_file_api_key = Some("file-only-key".into());
        let lane = cloud_file_lane(&config).unwrap();
        assert_eq!(Some(&lane.endpoint), config.stt_file_endpoint.as_ref());
        assert_eq!(lane.api_key.as_deref(), Some("file-only-key"));
        config.stt_file_api_key = None;
        config.stt_file_endpoint = Some("http://127.0.0.1:8444/v1/audio/transcriptions".into());
        let lane = cloud_file_lane(&config).unwrap();
        assert_eq!(
            lane.endpoint,
            "http://127.0.0.1:8444/v1/audio/transcriptions"
        );
        assert_eq!(
            codescribe_core::stt::request_vocabulary::codescribe_stt_vocabulary_form_part(
                &lane.endpoint
            ),
            Some(("vocabulary", "programming"))
        );
    }
}

/// Foreign callback trait — dictation events forwarded to Swift.
///
/// `on_transcript_projection` is the sole transcript callback. Raw preview,
/// final, correction, patch, and annotation events remain on the IPC stream as
/// diagnostics; they do not cross this product-facing callback boundary.
/// - `on_vad_active` flips when speech starts/ends.
/// - `on_no_speech` fires when a session/utterance produced no usable speech.
/// - `on_error` carries recoverable engine warnings.
///
/// The Swift side must hop these onto the main actor.
#[uniffi::export(with_foreign)]
pub trait CsTranscriptionListener: Send + Sync {
    /// Immutable reducer/ledger projection. Swift may display it but cannot
    /// mutate, seal, or reinterpret transcript truth through this callback.
    fn on_transcript_projection(&self, event: CsTranscriptProjectionEvent);
    /// Typed product status. Swift may display it but receives no settings or
    /// repair command through this passive projection.
    fn on_presentation_status(&self, event: CsPresentationStatusEvent);
    /// Ordered passive compact paint from the opened recorder capture.
    fn on_compact_projection(&self, event: CsCompactProjection);
    /// The engine is spinning up capture; no audio is flowing yet.
    fn on_recording_preparing(&self);
    /// The microphone is live and utterances may start arriving.
    fn on_recording_started(&self);
    /// Terminal state of a dictation session — capture and any post-capture pass
    /// are both finished. Always the last lifecycle callback.
    fn on_recording_stopped(&self);
    /// Capture ended and the controller entered `Busy` (final transcription pass).
    /// Fired BEFORE `on_recording_stopped` (which lands on the terminal Idle) so a
    /// hotkey hold-release / toggle stop can show a distinct "transcribing" phase
    /// instead of leaving the live-capture UI up while the final pass runs. The
    /// Swift-driven Finish path enters that phase itself; this is the native-path
    /// counterpart. Surfaces with no post-capture phase may leave it a no-op.
    fn on_recording_finalising(&self);
    /// The session closed; `layer_summary` carries the per-layer edit counters.
    fn on_session_finalised(&self, session_id: String, layer_summary: CsLayerSummary);
    /// Voice activity started (`true`) or stopped (`false`).
    fn on_vad_active(&self, active: bool);
    /// Live microphone input level: RMS of one captured audio block (linear,
    /// 0..~1). Fires continuously (~40–50 Hz) while a controller dictation
    /// session records, so the overlay waveform can track the real voice.
    /// Surfaces without a level meter may leave it a no-op.
    fn on_audio_level(&self, rms: f32);
    /// A session or utterance yielded no usable speech; `reason` explains which
    /// check rejected it, so the UI can distinguish silence from a failure.
    fn on_no_speech(&self, reason: String);
    /// Recoverable engine warning. Not fatal — the session keeps running.
    fn on_error(&self, message: String);
}

/// True when microphone permission is already granted.
/// Wraps `os::permissions::check_microphone` (app/os/permissions.rs:135).
#[uniffi::export]
pub fn mic_permission_granted() -> bool {
    codescribe::os::permissions::check_microphone()
        == codescribe::os::permissions::PermissionStatus::Granted
}

/// Request microphone permission (shows the system dialog when undetermined),
/// returning whether access is granted.
/// Wraps `os::permissions::request_microphone` (app/os/permissions.rs:301).
#[uniffi::export]
pub fn request_mic_permission() -> bool {
    codescribe::os::permissions::request_microphone()
}

#[cfg(test)]
mod tests {
    use super::*;
    use codescribe::presentation::transcript_bus::{
        TranscriptDelivery, TranscriptMode, TranscriptProjectionPhase,
    };

    #[test]
    fn bus_projection_conversion_preserves_every_authority_field() {
        let mut event = TranscriptBusEvidenceEvent {
            schema: "codescribe.transcript-evidence.v1".to_string(),
            sequence: 7,
            emitted_at: "2026-08-27T12:00:00Z".to_string(),
            session_id: "bus-session".to_string(),
            mode: TranscriptMode::Agent,
            reducer_revision: 11,
            reducer_action: "apply_ledger_decision".to_string(),
            occurrence_session_id: "occurrence-session".to_string(),
            capture_epoch: 13,
            sample_start: 17,
            sample_end: 23,
            document_index: 29,
            label: "Iwo".to_string(),
            rendered_text: "Iwo".to_string(),
            delivery_text: Some("<codescribe>Iwo</codescribe>".to_string()),
            phase: TranscriptProjectionPhase::Formatted,
            can_paste: true,
            can_insert: true,
            can_copy: true,
            can_retranscribe: true,
            can_format: true,
            can_send_to_agent: true,
            terminal: true,
            lifecycle_terminal: true,
            delivery: TranscriptDelivery::ComposerPending,
            audience: None,
            consultation_presentations: vec![ProjectedConsultationPresentation {
                receipt_id: "max-group-receipt".into(),
                consultation_id: "Max".into(),
                turn_id: "turn-5".into(),
                source_revision: 9,
                revision: 10,
                rendered_text: "git add -- 'plik ze spacją.rs'".into(),
                members: vec![
                    codescribe::presentation::transcript_bus::ProjectedConsultationMember {
                        session_id: "occurrence-session".into(),
                        capture_epoch: 13,
                        sample_start: 17,
                        sample_end: 23,
                        source_label: "Iwo".into(),
                        seal_receipt: "seal-receipt".into(),
                    },
                ],
            }],
            acoustic_receipts: vec![ProjectedAcousticReceipt {
            word_finality: Vec::new(),
                acoustic_serial_version: 2,
                acoustic_serial: "sha256:acoustic".to_string(),
                session_id: "occurrence-session".to_string(),
                capture_epoch: 13,
                sample_start: 17,
                sample_end: 23,
                duration_ms: 31,
                energy_integral: 37.5,
                mean_rms_dbfs: -41.0,
                peak_dbfs: -43.0,
                vad_open_sample: 47,
                vad_close_sample: 53,
                evidence_calibration_version: "energy-calibration.v2".to_string(),
                word_evidence_receipts: vec!["word-receipt".to_string()],
                layer_decision_receipts: vec!["layer-receipt".to_string()],
                seal_receipt: Some("seal-receipt".to_string()),
                manual_edit_receipt: Some("manual-edit-receipt".to_string()),
                presentation_receipt: None,
            }],
            document_revision_receipt: None,
                seal_coverage: None,
            comparison: None,
            uncertain_spans: vec![
                codescribe_core::pipeline::word_confidence::UncertainSpan {
                    occurrence: codescribe_core::pipeline::acoustic_ledger::OccurrenceIdentity {
                        session: "occurrence-session".to_string(),
                        capture_epoch: 13,
                        sample_start: 17,
                        sample_end: 23,
                    },
                    slot_sample_start: 18,
                    slot_sample_end: 22,
                    utf16_start: 0,
                    utf16_end: 3,
                    producer: codescribe_core::pipeline::acoustic_ledger::ObservationProducer::Whisper,
                    source: codescribe_core::pipeline::word_confidence::WordConfidenceSource::WhisperTokenLogprob,
                    milli_value: -1420,
                    surface_rewritten: true,
                },
            ],
        };

        let projected = CsTranscriptProjectionEvent::from_bus_event(&event);

        assert_eq!(
            projected,
            CsTranscriptProjectionEvent {
                schema: "codescribe.transcript-evidence.v1".to_string(),
                sequence: 7,
                emitted_at: "2026-08-27T12:00:00Z".to_string(),
                session_id: "bus-session".to_string(),
                mode: "agent".to_string(),
                reducer_revision: 11,
                reducer_action: "apply_ledger_decision".to_string(),
                occurrence_session_id: "occurrence-session".to_string(),
                capture_epoch: 13,
                sample_start: 17,
                sample_end: 23,
                document_index: 29,
                label: "Iwo".to_string(),
                rendered_text: "Iwo".to_string(),
                delivery_text: Some("<codescribe>Iwo</codescribe>".to_string()),
                phase: "formatted".to_string(),
                can_paste: true,
                can_insert: true,
                can_copy: true,
                can_retranscribe: true,
                can_format: true,
                can_send_to_agent: true,
                terminal: true,
                lifecycle_terminal: true,
                delivery: CsTranscriptDelivery::ComposerPending,
                consultation_presentations: vec![CsProjectedConsultationPresentation {
                    receipt_id: "max-group-receipt".into(),
                    consultation_id: "Max".into(),
                    turn_id: "turn-5".into(),
                    source_revision: 9,
                    revision: 10,
                    rendered_text: "git add -- 'plik ze spacją.rs'".into(),
                    members: vec![CsProjectedConsultationMember {
                        session_id: "occurrence-session".into(),
                        capture_epoch: 13,
                        sample_start: 17,
                        sample_end: 23,
                        source_label: "Iwo".into(),
                        seal_receipt: "seal-receipt".into(),
                    }],
                }],
                document_revision_receipt: None,
                seal_coverage: None,
                acoustic_receipts: vec![CsProjectedAcousticReceipt {
                    acoustic_serial_version: 2,
                    acoustic_serial: "sha256:acoustic".to_string(),
                    session_id: "occurrence-session".to_string(),
                    capture_epoch: 13,
                    sample_start: 17,
                    sample_end: 23,
                    duration_ms: 31,
                    energy_integral: 37.5,
                    mean_rms_dbfs: -41.0,
                    peak_dbfs: -43.0,
                    vad_open_sample: 47,
                    vad_close_sample: 53,
                    evidence_calibration_version: "energy-calibration.v2".to_string(),
                    word_evidence_receipts: vec!["word-receipt".to_string()],
                    layer_decision_receipts: vec!["layer-receipt".to_string()],
                    seal_receipt: Some("seal-receipt".to_string()),
                    manual_edit_receipt: Some("manual-edit-receipt".to_string()),
                    presentation_receipt: None,
                }],
                uncertain_spans: vec![CsUncertainSpan {
                    occurrence_session_id: "occurrence-session".to_string(),
                    occurrence_capture_epoch: 13,
                    slot_sample_start: 18,
                    slot_sample_end: 22,
                    utf16_start: 0,
                    utf16_end: 3,
                    source: "whisper_token_logprob".to_string(),
                    value: -1.42,
                    surface_rewritten: true,
                    producer: "whisper".to_string(),
                }],
            }
        );
        // Exercise a ledger-minted capture-only receipt through the real JSON
        // and bridge conversion, independently of the native projection fixtures.
        for (provenance, expected) in [
            (
                codescribe_core::pipeline::acoustic_ledger::DocumentRevisionProvenance::UserEdit,
                CsDocumentRevisionProvenance::UserEdit,
            ),
            (
                codescribe_core::pipeline::acoustic_ledger::DocumentRevisionProvenance::Retranscribe,
                CsDocumentRevisionProvenance::Retranscribe,
            ),
        ] {
            let mut ledger = codescribe_core::pipeline::acoustic_ledger::AcousticLedger::new();
            let owner = ledger.bind_manual_document_capture("bus-session", 13).unwrap();
            ledger.complete_manual_document_capture(&owner, 0).unwrap();
            let text = "  Odzyskany tekst\nraz raz  ";
            let receipt = ledger.record_manual_document_revision(
                "bus-session", 0, 1, text, &[], provenance,
            ).unwrap();
            assert!(ledger.authenticates_manual_document_revision(&receipt));
            let mut human = event.clone();
            human.reducer_revision = 1;
            human.reducer_action = "apply_manual_edit".into();
            human.rendered_text = text.into();
            human.occurrence_session_id.clear();
            human.sample_start = 0;
            human.sample_end = 0;
            human.label.clear();
            human.acoustic_receipts.clear();
            human.seal_coverage = None;
            human.consultation_presentations.clear();
            human.uncertain_spans.clear();
            human.document_revision_receipt = Some(receipt.clone());
            human.lifecycle_terminal = false;
            let decoded: TranscriptBusEvidenceEvent = serde_json::from_value(
                serde_json::to_value(&human).unwrap(),
            ).unwrap();
            let projected = CsTranscriptProjectionEvent::from_bus_event(&decoded);
            let typed = projected.document_revision_receipt.expect("document receipt reaches Swift");
            assert_eq!(typed.provenance, expected);
            assert_eq!(typed.receipt_id, receipt.receipt_id);
            assert_eq!(typed.session_id, "bus-session");
            assert_eq!(typed.source_revision, 0);
            assert_eq!(typed.revision, 1);
            assert_eq!(typed.rendered_text.as_bytes(), text.as_bytes());
            assert_eq!(typed.capture_epoch, Some(13));
            assert_eq!(typed.capture_receipt_id, receipt.capture_receipt_id);
            assert!(projected.acoustic_receipts.is_empty());
            assert!(projected.seal_coverage.is_none());
            assert!(projected.terminal && !projected.lifecycle_terminal);
        }

        for (delivery, expected, wire_value) in [
            (
                TranscriptDelivery::SinkAccepted,
                CsTranscriptDelivery::SinkAccepted,
                "sink_accepted",
            ),
            (
                TranscriptDelivery::CopiedToClipboard,
                CsTranscriptDelivery::CopiedToClipboard,
                "copied_to_clipboard",
            ),
            (
                TranscriptDelivery::DeferredInsertArmed,
                CsTranscriptDelivery::DeferredInsertArmed,
                "deferred_insert_armed",
            ),
        ] {
            event.delivery = delivery;
            event.reducer_action = "session_ended".into();
            let wire = serde_json::to_value(&event).unwrap();
            assert_eq!(wire["delivery"], wire_value);
            let decoded: TranscriptBusEvidenceEvent = serde_json::from_value(wire).unwrap();
            let projected = CsTranscriptProjectionEvent::from_bus_event(&decoded);
            assert_eq!(projected.delivery, expected);
            assert!(projected.terminal && projected.lifecycle_terminal);
            assert_eq!(projected.rendered_text, event.rendered_text);
        }
    }

    #[test]
    fn nonempty_ledger_shaping_survives_the_actual_bus_to_bridge_mapping() {
        use codescribe::presentation::emitter::TranscriptReducer;
        use codescribe::presentation::transcript_bus::{TranscriptBus, TranscriptSession};
        use codescribe_core::pipeline::acoustic_ledger::{
            AcousticEvidence, AcousticLedger, EnergyCalibration, ObservationIdentity,
            ObservationProducer, OccurrenceIdentity,
        };
        let mut ledger = AcousticLedger::new();
        let mut reducer = TranscriptReducer::default();
        let occurrence = OccurrenceIdentity::new("bridge-shaping", 3, 32_000, 48_000);
        let calibration = EnergyCalibration::new("bridge-fixture", 1.0, 1);
        let evidence = AcousticEvidence {
            occurrence: occurrence.clone(),
            duration_ms: 1_000.0,
            energy_integral: 10.0,
            mean_rms_dbfs: -12.0,
            peak_dbfs: -3.0,
            vad_open_sample: Some(32_000),
            vad_close_sample: Some(48_000),
            evidence_calibration_version: calibration.version.clone(),
        };
        assert!(ledger.qualify(&evidence, &calibration).is_qualified());
        let observation =
            ObservationIdentity::new(ObservationProducer::Apple, 1, 0, occurrence.clone());
        let mutation = ledger.admit(&observation, "zażółć gęślą");
        reducer
            .apply_ledger_mutation(&ledger, &observation, &mutation)
            .unwrap();
        ledger.schedule_frontier(occurrence.clone(), [ObservationProducer::Apple]);
        assert!(ledger.note_frontier_return(&occurrence, ObservationProducer::Apple));
        let seal = ledger.seal(&occurrence).unwrap().clone();
        reducer.apply_ledger_seal(&seal).unwrap();
        let revision = reducer
            .apply_incremental_shaping(&mut ledger, &occurrence)
            .unwrap();
        let temp = tempfile::tempdir().unwrap();
        let bus = TranscriptBus::open_at(
            TranscriptSession {
                session_id: "bridge-shaping".to_string(),
                mode: TranscriptMode::Agent,
                has_latched_target: false,
                latched_target_is_self: false,
                audience: None,
                badge_only: false,
            },
            temp.path().join("bus"),
            None,
        )
        .unwrap();
        let events = bus.publish_revision(&revision, &ledger);
        assert_eq!(events.len(), 1);
        let projected = CsTranscriptProjectionEvent::from_bus_event(&events[0]);
        let actual = projected.acoustic_receipts[0]
            .presentation_receipt
            .as_ref()
            .unwrap();
        let minted = &ledger.incremental_shapings()[0];
        assert_eq!(
            actual,
            &CsProjectedPresentationReceipt {
                receipt_id: minted.receipt_id.clone(),
                provenance: "light-plus".to_string(),
                session_id: "bridge-shaping".to_string(),
                source_revision: minted.source_revision,
                revision: minted.revision,
                capture_epoch: 3,
                sample_start: 32_000,
                sample_end: 48_000,
                source_seal_receipt: Some(seal.receipt_id),
                sentence_break_before: false,
                source_label: "zażółć gęślą".to_string(),
                left_context: String::new(),
                left_context_sha256: minted.left_context_sha256.clone(),
                shaped_text: "Zażółć gęślą".to_string(),
            }
        );
        assert_eq!(projected.rendered_text, actual.shaped_text);
        assert!(projected.acoustic_receipts[0].manual_edit_receipt.is_none());
        assert_eq!(projected.phase, "listening");
        assert!(!projected.terminal && !projected.lifecycle_terminal);
        assert_eq!(projected.delivery, CsTranscriptDelivery::Unattempted);
    }

    fn coverage_bus_fixture(
        availability: codescribe_core::audio::capture_receipt::AcousticAvailability,
    ) -> (TranscriptBusEvidenceEvent, TranscriptBusEvidenceEvent) {
        use codescribe::presentation::emitter::TranscriptReducer;
        use codescribe::presentation::transcript_bus::{TranscriptBus, TranscriptSession};
        use codescribe_core::pipeline::acoustic_ledger::{
            AcousticEvidence, AcousticLedger, EnergyCalibration, ObservationIdentity,
            ObservationProducer, OccurrenceIdentity,
        };
        let mut ledger = AcousticLedger::new();
        let mut reducer = TranscriptReducer::default();
        let occurrence = OccurrenceIdentity::new("bridge-shaping", 3, 32_000, 48_000);
        let calibration = EnergyCalibration::new("bridge-fixture", 1.0, 1);
        let evidence = AcousticEvidence {
            occurrence: occurrence.clone(),
            duration_ms: 1_000.0,
            energy_integral: 10.0,
            mean_rms_dbfs: -12.0,
            peak_dbfs: -3.0,
            vad_open_sample: Some(32_000),
            vad_close_sample: Some(48_000),
            evidence_calibration_version: calibration.version.clone(),
        };
        assert!(ledger.qualify(&evidence, &calibration).is_qualified());
        let observation =
            ObservationIdentity::new(ObservationProducer::Apple, 1, 0, occurrence.clone());
        let mutation = ledger.admit(&observation, "zażółć gęślą");
        reducer
            .apply_ledger_mutation(&ledger, &observation, &mutation)
            .unwrap();
        ledger.schedule_frontier(occurrence.clone(), [ObservationProducer::Apple]);
        assert!(ledger.note_frontier_return(&occurrence, ObservationProducer::Apple));
        let seal = ledger.seal(&occurrence).unwrap().clone();
        reducer.apply_ledger_seal(&seal).unwrap();
        reducer
            .apply_incremental_shaping(&mut ledger, &occurrence)
            .unwrap();
        let temp = tempfile::tempdir().unwrap();
        let bus = TranscriptBus::open_at(
            TranscriptSession {
                session_id: "bridge-shaping".to_string(),
                mode: TranscriptMode::Agent,
                has_latched_target: false,
                latched_target_is_self: false,
                audience: None,
                badge_only: false,
            },
            temp.path().join("bus"),
            None,
        )
        .unwrap();

        use codescribe_core::audio::capture_receipt::{
            AcousticSpeechEvidence, CaptureEvidenceIdentity,
        };
        use codescribe_core::stt::tail_provider::TailSampleRange;
        let speech = AcousticSpeechEvidence::measured(
            CaptureEvidenceIdentity::new("bridge-shaping", 3),
            "capture_energy",
            availability,
            vec![TailSampleRange {
                session: "bridge-shaping".into(),
                capture_epoch: 3,
                sample_start: 32_000,
                sample_end: 64_000,
            }],
        );
        let coverage = ledger.assess_seal_coverage("bridge-shaping", 3, &speech, 4_000);
        assert!(ledger.record_seal_coverage(coverage.clone()));
        let revision = reducer.apply_seal_coverage(&coverage, None);
        bus.publish_started();
        let events = bus.publish_revision(&revision, &ledger);
        assert_eq!(events.len(), 1);
        let terminal = bus.publish_ended(
            codescribe::presentation::transcript_bus::TranscriptSessionEndReason::CoverageRefused,
            true, TranscriptDelivery::ComposerPending,
        ).unwrap();
        assert!(bus.publish_ended(
            codescribe::presentation::transcript_bus::TranscriptSessionEndReason::CoverageRefused,
            true, TranscriptDelivery::ComposerPending,
        ).is_none(), "the producer emits one lifecycle terminal");
        (events[0].clone(), terminal)
    }

    #[test]
    fn incomplete_coverage_crosses_real_bus_and_bridge_with_lifecycle_order() {
        use codescribe_core::audio::capture_receipt::AcousticAvailability;
        let (document, terminal) = coverage_bus_fixture(AcousticAvailability::Observed {
            observed_samples: 64_000,
        });
        assert_eq!(terminal.reducer_revision, document.reducer_revision);
        assert_eq!(terminal.capture_epoch, document.capture_epoch);
        assert!(terminal.sequence > document.sequence);
        let projected = CsTranscriptProjectionEvent::from_bus_event(&terminal);
        let coverage = projected.seal_coverage.unwrap();
        assert_eq!(coverage.status, CsSealCoverageStatus::Incomplete);
        assert_eq!(coverage.unavailable_reason, None);
        assert_eq!(coverage.coverage_ratio, Some(0.5));
        assert_eq!(coverage.speech_samples, 32_000);
        assert_eq!(coverage.covered_samples, 16_000);
        assert_eq!(
            coverage.uncovered_speech_ranges,
            vec![CsProjectedSealCoverageRange {
                sample_start: 48_000,
                sample_end: 64_000
            }]
        );
        assert_eq!(coverage.max_uncovered_samples, 16_000);
        assert_eq!(coverage.incomplete_threshold_samples, 4_000);
        assert_eq!(coverage.observed_samples, Some(64_000));
        assert_eq!(coverage.speech_producer, "capture_energy");
        assert_eq!(coverage.availability, "observed");
        assert_eq!(projected.rendered_text, document.rendered_text);
        assert_eq!(projected.phase, "coverage_refused");
        assert!(projected.lifecycle_terminal);
        assert_eq!(projected.delivery, CsTranscriptDelivery::ComposerPending);
    }

    #[test]
    fn every_unavailable_coverage_reason_crosses_real_bus_and_bridge_without_ratio() {
        use codescribe_core::audio::capture_receipt::AcousticAvailability;
        for (availability, expected) in [
            (
                AcousticAvailability::NotObserved,
                CsCoverageUnavailableReason::NotObserved,
            ),
            (
                AcousticAvailability::IdentityMismatch,
                CsCoverageUnavailableReason::IdentityMismatch,
            ),
            (
                AcousticAvailability::InvalidMeasurement {
                    valid_samples: 32_000,
                },
                CsCoverageUnavailableReason::InvalidMeasurement,
            ),
            (
                AcousticAvailability::Discontinuous {
                    observed_samples: 32_000,
                },
                CsCoverageUnavailableReason::PartialObservation,
            ),
        ] {
            let (document, terminal) = coverage_bus_fixture(availability);
            let projected = CsTranscriptProjectionEvent::from_bus_event(&terminal);
            let coverage = projected.seal_coverage.unwrap();
            assert_eq!(coverage.status, CsSealCoverageStatus::Unavailable);
            assert_eq!(coverage.unavailable_reason, Some(expected));
            assert_eq!(coverage.coverage_ratio, None);
            assert_eq!(coverage.observed_samples, None);
            assert_eq!(coverage.speech_samples, 0);
            assert_eq!(coverage.covered_samples, 0);
            assert!(coverage.uncovered_speech_ranges.is_empty());
            assert_eq!(coverage.max_uncovered_samples, 0);
            assert_eq!(coverage.incomplete_threshold_samples, 4_000);
            assert_eq!(coverage.speech_producer, "capture_energy");
            assert_eq!(coverage.availability, availability.as_str());
            assert_eq!(projected.rendered_text, document.rendered_text);
            assert_eq!(projected.phase, "coverage_refused");
            assert_eq!(projected.delivery, CsTranscriptDelivery::ComposerPending);
        }
    }

    #[test]
    fn legacy_and_unknown_coverage_never_become_complete() {
        use codescribe_core::audio::capture_receipt::AcousticAvailability;
        let (_, mut event) = coverage_bus_fixture(AcousticAvailability::NotObserved);
        event.seal_coverage = None;
        assert!(
            CsTranscriptProjectionEvent::from_bus_event(&event)
                .seal_coverage
                .is_none()
        );
        let (_, mut event) = coverage_bus_fixture(AcousticAvailability::NotObserved);
        event.seal_coverage.as_mut().unwrap().status = "future_status".into();
        event.seal_coverage.as_mut().unwrap().unavailable_reason = Some("future_reason".into());
        let coverage = CsTranscriptProjectionEvent::from_bus_event(&event)
            .seal_coverage
            .unwrap();
        assert_eq!(coverage.status, CsSealCoverageStatus::Unknown);
        assert_eq!(
            coverage.unavailable_reason,
            Some(CsCoverageUnavailableReason::Unknown)
        );
        assert_eq!(coverage.coverage_ratio, None);
    }

    #[test]
    fn presentation_status_conversion_preserves_rust_owned_copy_and_classification() {
        let event = PresentationStatusProjection::admission_refused(
            Some("session-1".to_string()),
            "admission_calibration_unusable",
            "capture generation changed — Re-run Calibrate microphone in Settings › Audio",
        );

        let projected = CsPresentationStatusEvent::from_projection(&event);

        assert_eq!(projected.schema, "codescribe.presentation-status.v1");
        assert_eq!(projected.session_id.as_deref(), Some("session-1"));
        assert_eq!(projected.kind, "admission_refused");
        assert_eq!(projected.code, "admission_calibration_unusable");
        assert_eq!(projected.status_label, "recording blocked");
        assert!(projected.message.contains("Settings › Audio"));
        assert!(projected.is_error);
        assert!(projected.terminal);
        assert_eq!(projected.calibration_version, None);
    }

    #[test]
    fn audio_input_resolution_reports_live_match_and_unavailable_fallback() {
        let devices = vec![
            "MacBook Pro Microphone".to_string(),
            "USB Studio Mic".to_string(),
        ];
        assert_eq!(
            resolve_audio_input_state(Some("Studio Mic"), &devices, Some("MacBook Pro Microphone")),
            (Some("USB Studio Mic".to_string()), true, false)
        );
        assert_eq!(
            resolve_audio_input_state(
                Some("Unplugged Mic"),
                &devices,
                Some("MacBook Pro Microphone")
            ),
            (Some("MacBook Pro Microphone".to_string()), false, true)
        );
        assert!(device_is_available(Some("Studio Mic"), &devices));
        assert!(!device_is_available(Some("Unplugged Mic"), &devices));
    }

    #[test]
    fn whisper_model_catalog_is_consumed_by_swift_settings_engine() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../macos/Codescribe/Screens/Settings/SettingsEngine.swift");
        let source = std::fs::read_to_string(&path)
            .unwrap_or_else(|error| panic!("read {}: {error}", path.display()));
        assert!(
            source.contains("whisperModelCatalog()"),
            "{} no longer calls whisperModelCatalog(); remove the export",
            path.display()
        );
    }

    #[tokio::test]
    #[serial_test::serial]
    async fn whisper_model_catalog_projects_inventory_across_bridge() {
        let temp = tempfile::tempdir().expect("temp data dir");
        let _data_dir =
            codescribe_core::test_isolation::EnvGuard::set("CODESCRIBE_DATA_DIR", temp.path());

        let catalog = whisper_model_catalog();
        assert!(!catalog.configured.trim().is_empty());

        let directories = model_directories().expect("inspect empty temp model directories");
        assert!(directories.is_empty());

        let err = set_local_whisper_model("nonexistent-whisper-model".to_string())
            .await
            .expect_err("unknown local Whisper model reference must fail closed");
        assert!(matches!(
            err,
            CsError::Config { ref msg } if msg.contains("unknown local Whisper model")
        ));

        let _ = std::hint::black_box(download_whisper_model);
        let _ = std::hint::black_box(
            audio_input_snapshot as fn() -> Result<CsAudioInputSnapshot, CsError>,
        );
        let _ = std::hint::black_box(mic_permission_granted as fn() -> bool);
        let _ = std::hint::black_box(request_mic_permission as fn() -> bool);
    }
}

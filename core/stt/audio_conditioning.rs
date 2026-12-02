//! Recognizer-side speech conditioning and Whisper hallucination evidence.
//!
//! [`condition_speech_pcm`] derives a *recognizer view* of a PCM window for
//! Whisper-family engines (the in-process file pass or the audio helper):
//! DC offset removal, a first-order 60 Hz high-pass for mains hum and
//! handling rumble, and a bounded peak gain for quiet speech. It returns
//! exactly one output sample per input sample, so the capture clock and every
//! sample identity derived from it are unchanged. Raw PCM stays authoritative
//! for calibration, energy, archives and the acoustic ledger; this view is
//! never written back as capture evidence. The live Apple lane keeps its own
//! projection in `crate::audio::speech_input`.
//!
//! [`is_likely_whisper_hallucination`] classifies one decoded segment from
//! its decoder metrics with the reference Whisper thresholds
//! (`compression_ratio > 2.4`, or `no_speech_prob > 0.6` together with
//! `avg_logprob < -1.0`). It is evidence for adjudication, not a deletion
//! authority: whether an occurrence exists is decided by PCM energy, VAD and
//! `AcousticLedger`, never by this predicate or by text.
//!
//! Pure Rust, no allocation beyond the output buffer, no new dependencies.

use std::f32::consts::PI;

/// High-pass corner frequency, in Hz.
pub const SPEECH_HIGH_PASS_HZ: f32 = 60.0;

/// Largest gain applied to quiet speech, in dB.
pub const MAX_QUIET_SPEECH_GAIN_DB: f32 = 12.0;

/// Peak ceiling after gain, in dBFS.
pub const CONDITIONED_PEAK_CEILING_DBFS: f32 = -1.0;

/// Windows whose filtered peak is below this level are silence: no gain.
pub const SILENCE_FLOOR_DBFS: f32 = -60.0;

/// Segments compressing better than this are likely repetition loops.
pub const HALLUCINATION_COMPRESSION_RATIO: f32 = 2.4;

/// No-speech probability above which a low-confidence segment is suspect.
pub const HALLUCINATION_NO_SPEECH_PROB: f32 = 0.6;

/// Average log-probability below which a no-speech segment is suspect.
pub const HALLUCINATION_AVG_LOGPROB: f32 = -1.0;

/// What [`condition_speech_pcm_detailed`] did to a window.
#[derive(Debug, Clone, PartialEq)]
pub struct ConditionedSpeech {
    /// Conditioned samples; same length as the input.
    pub samples: Vec<f32>,
    /// Mean removed before filtering.
    pub dc_offset: f32,
    /// Peak after DC removal and high-pass, in dBFS (`-inf` for silence).
    pub filtered_peak_dbfs: f32,
    /// Gain applied after filtering, in dB (`0.0` when none).
    pub applied_gain_db: f32,
    /// Whether the 60 Hz high-pass ran (it needs a usable sample rate).
    pub high_pass_applied: bool,
}

fn dbfs(amplitude: f32) -> f32 {
    if amplitude > 0.0 {
        20.0 * amplitude.log10()
    } else {
        f32::NEG_INFINITY
    }
}

fn db_to_gain(db: f32) -> f32 {
    10.0_f32.powf(db / 20.0)
}

/// Condition one mono window for a Whisper-family recognizer.
///
/// See [`condition_speech_pcm_detailed`]; this returns only the samples.
pub fn condition_speech_pcm(samples: &[f32], sample_rate: u32) -> Vec<f32> {
    condition_speech_pcm_detailed(samples, sample_rate).samples
}

/// Condition one mono window and report what was done.
///
/// 1. Non-finite samples become `0.0` (they would poison the filter state).
/// 2. The window mean (DC offset) is subtracted.
/// 3. A first-order high-pass at [`SPEECH_HIGH_PASS_HZ`] runs when
///    `sample_rate` is above twice the corner; otherwise it is skipped and
///    reported. The filter starts at rest, so the first sample is not a step.
/// 4. If the filtered peak is at or above [`SILENCE_FLOOR_DBFS`], gain of up
///    to [`MAX_QUIET_SPEECH_GAIN_DB`] lifts the peak toward
///    [`CONDITIONED_PEAK_CEILING_DBFS`]; louder windows get no gain and
///    nothing is ever attenuated. Silence is left at its level.
pub fn condition_speech_pcm_detailed(samples: &[f32], sample_rate: u32) -> ConditionedSpeech {
    let mut output: Vec<f32> = samples
        .iter()
        .map(|sample| if sample.is_finite() { *sample } else { 0.0 })
        .collect();
    if output.is_empty() {
        return ConditionedSpeech {
            samples: output,
            dc_offset: 0.0,
            filtered_peak_dbfs: f32::NEG_INFINITY,
            applied_gain_db: 0.0,
            high_pass_applied: false,
        };
    }

    let sum: f64 = output.iter().map(|sample| f64::from(*sample)).sum();
    let dc_offset = (sum / output.len() as f64) as f32;
    for sample in &mut output {
        *sample -= dc_offset;
    }

    let rate = sample_rate as f32;
    let high_pass_applied = rate > 2.0 * SPEECH_HIGH_PASS_HZ;
    if high_pass_applied {
        // y[n] = a · (y[n-1] + x[n] − x[n-1]), a = RC / (RC + dt).
        let rc = 1.0 / (2.0 * PI * SPEECH_HIGH_PASS_HZ);
        let dt = 1.0 / rate;
        let alpha = rc / (rc + dt);
        let mut previous_input = output[0];
        let mut previous_output = 0.0_f32;
        for sample in &mut output {
            let input = *sample;
            let filtered = alpha * (previous_output + input - previous_input);
            previous_input = input;
            previous_output = filtered;
            *sample = filtered;
        }
    }

    let peak = output.iter().fold(0.0_f32, |peak, s| peak.max(s.abs()));
    let filtered_peak_dbfs = dbfs(peak);
    let mut applied_gain_db = 0.0;
    if filtered_peak_dbfs >= SILENCE_FLOOR_DBFS {
        let headroom_db = CONDITIONED_PEAK_CEILING_DBFS - filtered_peak_dbfs;
        let gain_db = headroom_db.clamp(0.0, MAX_QUIET_SPEECH_GAIN_DB);
        if gain_db > 0.0 {
            let gain = db_to_gain(gain_db);
            let ceiling = db_to_gain(CONDITIONED_PEAK_CEILING_DBFS);
            for sample in &mut output {
                // The clamp only guards float rounding at the ceiling.
                *sample = (*sample * gain).clamp(-ceiling, ceiling);
            }
            applied_gain_db = gain_db;
        }
    }
    if peak > 1.0 {
        for sample in &mut output {
            *sample = sample.clamp(-1.0, 1.0);
        }
    }

    ConditionedSpeech {
        samples: output,
        dc_offset,
        filtered_peak_dbfs,
        applied_gain_db,
        high_pass_applied,
    }
}

/// Decoder metrics of one Whisper segment. Missing or non-finite values
/// never count toward a hallucination verdict.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct WhisperHallucinationMetrics {
    /// Text length over its gzip length.
    pub compression_ratio: Option<f32>,
    /// Probability of the no-speech token.
    pub no_speech_prob: Option<f32>,
    /// Mean token log-probability.
    pub avg_logprob: Option<f32>,
}

impl WhisperHallucinationMetrics {
    /// [`is_likely_whisper_hallucination`] over these metrics.
    pub fn is_likely_hallucination(&self) -> bool {
        is_likely_whisper_hallucination(
            self.compression_ratio,
            self.no_speech_prob,
            self.avg_logprob,
        )
    }
}

/// Whether a decoded segment is likely a Whisper hallucination:
/// `compression_ratio > 2.4`, or `no_speech_prob > 0.6` and
/// `avg_logprob < -1.0`. Evidence only — see the module documentation.
pub fn is_likely_whisper_hallucination(
    compression_ratio: Option<f32>,
    no_speech_prob: Option<f32>,
    avg_logprob: Option<f32>,
) -> bool {
    let finite = |value: Option<f32>| value.filter(|value| value.is_finite());
    if finite(compression_ratio).is_some_and(|ratio| ratio > HALLUCINATION_COMPRESSION_RATIO) {
        return true;
    }
    matches!(
        (finite(no_speech_prob), finite(avg_logprob)),
        (Some(no_speech), Some(logprob))
            if no_speech > HALLUCINATION_NO_SPEECH_PROB && logprob < HALLUCINATION_AVG_LOGPROB
    )
}

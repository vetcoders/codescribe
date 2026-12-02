//! Engine tuning catalog: the live-engine parameters a developer may turn.
//!
//! Each knob has one name, a unit, a range and the trade-off it moves. The
//! value and the evidence behind it stay beside the mechanism that uses it;
//! this catalog only gathers them into one closed list.
//!
//! [`EngineTuning::DEFAULT`] is today's behaviour. The one knob a take reads
//! today is the Lab ledger slider (`CODESCRIBE_LEDGER_SENSITIVITY`), frozen in
//! the take's settings snapshot: [`EngineTuning::with_ledger_sensitivity`]
//! moves the two word-admission knobs together along one axis.

use super::streaming::layer1_window::{LIVE_STEP_SECS, LIVE_WINDOW_SECS};
use super::streaming::silero_fusion::{
    ACOUSTIC_SPEECH_MERGE_GAP_SECS, ACOUSTIC_SPEECH_PAD_SECS, DEFAULT_LEFT_PAD_SECS,
};
use super::whisper_word_speech::{WHISPER_REPEAT_MIN_MS_PER_SYLLABLE, WHISPER_WORD_SPEECH_NEAR_MS};

/// The trade-off a knob moves, for the surface that draws it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TuningAxis {
    /// Overlapping Whisper windows: a second opinion on every word and
    /// duplicated words, against decoder context and cost.
    WindowOverlap,
    /// Words written over silence against real words lost.
    WordOverSilence,
    /// Where speech starts and ends on the capture clock.
    SpeechEdges,
}

/// One knob as a developer surface shows it.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TuningKnob {
    pub key: &'static str,
    pub unit: &'static str,
    pub default: f64,
    pub min: f64,
    pub max: f64,
    pub axis: TuningAxis,
}

/// Every live-engine parameter in the catalog, with today's values.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct EngineTuning {
    /// Layer 1 Whisper window length on the capture clock.
    pub live_window_sec: u32,
    /// Grid step between Layer 1 window starts. Never longer than the window.
    pub live_step_sec: u32,
    /// A Whisper word with no Silero speech this close to its span is refused.
    pub whisper_word_speech_near_ms: u64,
    /// Voiced span per syllable an identical repeat needs to stay a word.
    pub whisper_repeat_min_ms_per_syllable: u64,
    /// Pad around a Silero threshold crossing in the seal speech set.
    pub acoustic_speech_pad_sec: f32,
    /// Padded speech ranges this close together are one range.
    pub acoustic_speech_merge_gap_sec: f32,
    /// Pre-roll replayed ahead of the first speech edge in a fresh epoch.
    pub epoch_left_pad_sec: f32,
}

impl EngineTuning {
    pub const DEFAULT: Self = Self {
        live_window_sec: LIVE_WINDOW_SECS,
        live_step_sec: LIVE_STEP_SECS,
        whisper_word_speech_near_ms: WHISPER_WORD_SPEECH_NEAR_MS,
        whisper_repeat_min_ms_per_syllable: WHISPER_REPEAT_MIN_MS_PER_SYLLABLE,
        acoustic_speech_pad_sec: ACOUSTIC_SPEECH_PAD_SECS,
        acoustic_speech_merge_gap_sec: ACOUSTIC_SPEECH_MERGE_GAP_SECS,
        epoch_left_pad_sec: DEFAULT_LEFT_PAD_SECS,
    };

    /// The catalog in display order. Ranges are what a developer surface may
    /// offer, not proven-safe operating points.
    pub const KNOBS: [TuningKnob; 7] = [
        knob(
            "live_window_sec",
            "s",
            LIVE_WINDOW_SECS as f64,
            3.0,
            28.0,
            TuningAxis::WindowOverlap,
        ),
        knob(
            "live_step_sec",
            "s",
            LIVE_STEP_SECS as f64,
            1.0,
            28.0,
            TuningAxis::WindowOverlap,
        ),
        knob(
            "whisper_word_speech_near_ms",
            "ms",
            WHISPER_WORD_SPEECH_NEAR_MS as f64,
            128.0,
            2_000.0,
            TuningAxis::WordOverSilence,
        ),
        knob(
            "whisper_repeat_min_ms_per_syllable",
            "ms",
            WHISPER_REPEAT_MIN_MS_PER_SYLLABLE as f64,
            50.0,
            200.0,
            TuningAxis::WordOverSilence,
        ),
        knob(
            "acoustic_speech_pad_sec",
            "s",
            ACOUSTIC_SPEECH_PAD_SECS as f64,
            0.0,
            0.25,
            TuningAxis::SpeechEdges,
        ),
        knob(
            "acoustic_speech_merge_gap_sec",
            "s",
            ACOUSTIC_SPEECH_MERGE_GAP_SECS as f64,
            0.0,
            0.5,
            TuningAxis::SpeechEdges,
        ),
        knob(
            "epoch_left_pad_sec",
            "s",
            DEFAULT_LEFT_PAD_SECS as f64,
            0.0,
            1.0,
            TuningAxis::SpeechEdges,
        ),
    ];

    /// The value behind one catalog key, in the knob's unit.
    pub fn value(&self, key: &str) -> Option<f64> {
        Some(match key {
            "live_window_sec" => f64::from(self.live_window_sec),
            "live_step_sec" => f64::from(self.live_step_sec),
            "whisper_word_speech_near_ms" => self.whisper_word_speech_near_ms as f64,
            "whisper_repeat_min_ms_per_syllable" => self.whisper_repeat_min_ms_per_syllable as f64,
            "acoustic_speech_pad_sec" => f64::from(self.acoustic_speech_pad_sec),
            "acoustic_speech_merge_gap_sec" => f64::from(self.acoustic_speech_merge_gap_sec),
            "epoch_left_pad_sec" => f64::from(self.epoch_left_pad_sec),
            _ => return None,
        })
    }
}

/// Ledger slider bounds: -100 is the strict end, +100 the loose end.
pub const LEDGER_SENSITIVITY_MIN: i32 = -100;
pub const LEDGER_SENSITIVITY_MAX: i32 = 100;

/// Word-admission knobs at the strict end of the ledger slider: an identical
/// repeat needs more voiced time per syllable, and a word finds speech only
/// within a narrower radius. Fewer repeated and stray words, more cut words.
const LEDGER_STRICT_REPEAT_MS_PER_SYLLABLE: u64 = 160;
const LEDGER_STRICT_NEAR_MS: u64 = 250;
/// The loose end: more repeats and words far from speech stay.
const LEDGER_LOOSE_REPEAT_MS_PER_SYLLABLE: u64 = 60;
const LEDGER_LOOSE_NEAR_MS: u64 = 1_000;

impl EngineTuning {
    /// Today's engine with the ledger slider applied. 0 is [`Self::DEFAULT`];
    /// the knobs move linearly to the strict end at -100 and to the loose end
    /// at +100. Out-of-range positions are clamped.
    ///
    /// Too many repeats: move it left. Too many cut words: move it right. The
    /// two ends are chosen inside each knob's catalog range; they are not
    /// measured operating points.
    pub fn with_ledger_sensitivity(position: i32) -> Self {
        let position = position.clamp(LEDGER_SENSITIVITY_MIN, LEDGER_SENSITIVITY_MAX);
        let base = Self::DEFAULT;
        let (repeat_end, near_end) = if position < 0 {
            (LEDGER_STRICT_REPEAT_MS_PER_SYLLABLE, LEDGER_STRICT_NEAR_MS)
        } else {
            (LEDGER_LOOSE_REPEAT_MS_PER_SYLLABLE, LEDGER_LOOSE_NEAR_MS)
        };
        let share = u64::from(position.unsigned_abs());
        Self {
            whisper_repeat_min_ms_per_syllable: toward(
                base.whisper_repeat_min_ms_per_syllable,
                repeat_end,
                share,
            ),
            whisper_word_speech_near_ms: toward(base.whisper_word_speech_near_ms, near_end, share),
            ..base
        }
    }

    /// Scale live Layer 1 capture window geometry (`window = 3 * step`, staying
    /// `<= 15 s` so Whisper's encoder executes one 30 s mel block) for models
    /// deeper than `Turbo` (`4` decoder layers). Keeps `(9 s, 3 s)` unchanged
    /// for `Turbo` (`<= 6` layers), `(12 s, 4 s)` for `Small`/`Medium` (`7..=26`
    /// layers), and `(15 s, 5 s)` for `Large v2`/`v3` (`>= 27` layers).
    pub const fn with_whisper_decoder_layers(mut self, decoder_layers: usize) -> Self {
        let (window_sec, step_sec) = match decoder_layers {
            0..=6 => (LIVE_WINDOW_SECS, LIVE_STEP_SECS),
            7..=26 => (12, 4),
            _ => (15, 5),
        };
        self.live_window_sec = window_sec;
        self.live_step_sec = step_sec;
        self
    }

    /// `(warm_closure_budget, cold_start_closure_budget)` for end-of-session
    /// Layer 1 drain. When nothing is outstanding, Stop exits immediately; when
    /// accepted jobs remain in flight, deeper decoders (`Medium` `24L`, `Large`
    /// `32L`) need proportionally wider caps than 4-layer `Turbo` (`5 s / 20 s`)
    /// so active tail refinements are not cancelled mid-decode.
    pub const fn whisper_live_closure_budgets(
        decoder_layers: usize,
    ) -> (std::time::Duration, std::time::Duration) {
        match decoder_layers {
            0..=6 => (
                std::time::Duration::from_secs(5),
                std::time::Duration::from_secs(20),
            ),
            7..=16 => (
                std::time::Duration::from_secs(9),
                std::time::Duration::from_secs(25),
            ),
            17..=26 => (
                std::time::Duration::from_secs(12),
                std::time::Duration::from_secs(30),
            ),
            _ => (
                std::time::Duration::from_secs(16),
                std::time::Duration::from_secs(35),
            ),
        }
    }
}

/// `from` moved `share` hundredths of the way to `to`.
fn toward(from: u64, to: u64, share: u64) -> u64 {
    if to >= from {
        from + (to - from) * share / 100
    } else {
        from - (from - to) * share / 100
    }
}

impl Default for EngineTuning {
    fn default() -> Self {
        Self::DEFAULT
    }
}

const fn knob(
    key: &'static str,
    unit: &'static str,
    default: f64,
    min: f64,
    max: f64,
    axis: TuningAxis,
) -> TuningKnob {
    TuningKnob {
        key,
        unit,
        default,
        min,
        max,
        axis,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeSet;

    #[test]
    fn every_knob_reads_its_default_back_inside_its_range() {
        let mut keys = BTreeSet::new();
        for knob in EngineTuning::KNOBS {
            assert!(keys.insert(knob.key), "{} listed twice", knob.key);
            assert_eq!(
                EngineTuning::DEFAULT.value(knob.key),
                Some(knob.default),
                "{}",
                knob.key
            );
            assert!(
                knob.min <= knob.default && knob.default <= knob.max,
                "{}",
                knob.key
            );
        }
        assert_eq!(EngineTuning::DEFAULT.value("not_a_knob"), None);
    }

    #[test]
    fn default_is_todays_engine() {
        let tuning = EngineTuning::default();
        assert_eq!((tuning.live_window_sec, tuning.live_step_sec), (9, 3));
        assert!(tuning.live_step_sec <= tuning.live_window_sec);
        assert_eq!(tuning.whisper_word_speech_near_ms, 500);
        assert_eq!(tuning.whisper_repeat_min_ms_per_syllable, 100);
    }

    #[test]
    fn ledger_slider_centre_is_todays_engine_and_ends_stay_in_range() {
        assert_eq!(
            EngineTuning::with_ledger_sensitivity(0),
            EngineTuning::DEFAULT
        );
        let strict = EngineTuning::with_ledger_sensitivity(-100);
        let loose = EngineTuning::with_ledger_sensitivity(100);
        assert_eq!(
            (
                strict.whisper_repeat_min_ms_per_syllable,
                strict.whisper_word_speech_near_ms
            ),
            (160, 250)
        );
        assert_eq!(
            (
                loose.whisper_repeat_min_ms_per_syllable,
                loose.whisper_word_speech_near_ms
            ),
            (60, 1_000)
        );
        assert_eq!(EngineTuning::with_ledger_sensitivity(-500), strict);
        assert_eq!(EngineTuning::with_ledger_sensitivity(500), loose);
        let half_left = EngineTuning::with_ledger_sensitivity(-50);
        assert_eq!(
            (
                half_left.whisper_repeat_min_ms_per_syllable,
                half_left.whisper_word_speech_near_ms
            ),
            (130, 375)
        );
        for position in [-100, -37, 0, 41, 100] {
            let tuning = EngineTuning::with_ledger_sensitivity(position);
            for knob in EngineTuning::KNOBS {
                let value = tuning.value(knob.key).expect("catalog key");
                assert!(
                    knob.min <= value && value <= knob.max,
                    "{} at {position}",
                    knob.key
                );
            }
            // Only the two word-admission knobs move.
            assert_eq!(
                tuning.live_window_sec,
                EngineTuning::DEFAULT.live_window_sec
            );
            assert_eq!(
                tuning.epoch_left_pad_sec,
                EngineTuning::DEFAULT.epoch_left_pad_sec
            );
        }
    }

    #[test]
    fn moving_left_never_loosens_either_knob() {
        let mut previous = EngineTuning::with_ledger_sensitivity(100);
        for position in (-100..=100).rev() {
            let tuning = EngineTuning::with_ledger_sensitivity(position);
            assert!(
                tuning.whisper_repeat_min_ms_per_syllable
                    >= previous.whisper_repeat_min_ms_per_syllable
            );
            assert!(tuning.whisper_word_speech_near_ms <= previous.whisper_word_speech_near_ms);
            previous = tuning;
        }
    }

    #[test]
    fn decoder_layer_schedule_preserves_turbo_and_scales_deeper_models_within_single_mel_block() {
        let turbo = EngineTuning::DEFAULT.with_whisper_decoder_layers(4);
        assert_eq!(turbo, EngineTuning::DEFAULT);
        assert_eq!(
            EngineTuning::whisper_live_closure_budgets(4),
            (
                std::time::Duration::from_secs(5),
                std::time::Duration::from_secs(20)
            )
        );

        let medium = EngineTuning::DEFAULT.with_whisper_decoder_layers(24);
        assert_eq!((medium.live_window_sec, medium.live_step_sec), (12, 4));
        assert_eq!(medium.live_window_sec, medium.live_step_sec * 3);
        assert!(medium.live_window_sec <= 15);
        assert_eq!(
            EngineTuning::whisper_live_closure_budgets(24),
            (
                std::time::Duration::from_secs(12),
                std::time::Duration::from_secs(30)
            )
        );

        let large = EngineTuning::DEFAULT.with_whisper_decoder_layers(32);
        assert_eq!((large.live_window_sec, large.live_step_sec), (15, 5));
        assert_eq!(large.live_window_sec, large.live_step_sec * 3);
        assert!(large.live_window_sec <= 15);
        assert_eq!(
            EngineTuning::whisper_live_closure_budgets(32),
            (
                std::time::Duration::from_secs(16),
                std::time::Duration::from_secs(35)
            )
        );
    }
}

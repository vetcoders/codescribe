//! Local lexical evidence owned by AcousticLedger. PCM and SlotTarget identify
//! a component; strings are compared only after that component is resolved.
use super::*;
use serde::{Deserialize, Serialize};

/// A repeated PCM frame cannot corroborate a trial. Replay rejects earlier
/// policies rather than reinterpret their recorded lexical decisions.
/// v4: an uncorroborated disagreement is settled by PCM authority, not by
/// which decode arrived first (`band_authority`).
/// v5: context authority alone may revise one word, never repartition a
/// component. Changing its word partition requires lexical corroboration.
/// v6: assembled witnesses keep their original producer pass and pin scope;
/// alternatives from one frame cannot become a complete group witness.
/// v7: uncorroborated relabelling must keep the exact physical word partition,
/// including its boundaries when admission handles a group as separate words.
/// v8: phrase refinement cannot bypass a negation dispute. Context authority
/// alone cannot add, remove or move a negation against an existing label.
/// v9: decode context is an eligibility gate, never lexical corroboration.
/// A different label needs source agreement or a confirmed bounded trial.
/// v10: trial targets include measured neighbours intersecting the disputed
/// source lineage before dispatch. Returned context cannot expand that scope.
/// v11: unresolved trial groups retain their scope for ordinary evidence;
/// partial observations cannot discard their witnesses or renew trial budgets.
/// v12: all unresolved groups keep one scope; settled groups may separate
/// into physical words while retaining producer identity and spent budgets.
/// v13: incomplete Apple labels cannot veto complete independent Whisper
/// agreement; complete Apple contradictions and negation disputes retain veto.
/// v14: decode identity survives rolling witness eviction and component
/// regrouping; replaying an old frame never restores its freshness.
/// v15: an incomplete Apple label plus one banded complete Whisper frame
/// may request a fresh live trial; requesting work grants no mutation rights.
/// v16: an unmatched new Whisper Word must have a complete decode fence;
/// an exact-edge pin needs measured quiet even without a closed Silero range.
/// v17: an unmatched late Apple pin intersecting a complete Whisper Word
/// needs a measured partition before it can add another occurrence.
/// v18: recovery requires complete held decoder words; a Whisper word at
/// capture origin shares the existing hypothesis boundary exception.
/// v19: dictionary spelling retains the decoder's returned scope and rank,
/// without creating a newer acoustic witness or a higher acoustic authority.
/// v20: complete bijective word refinements can pose their first group
/// question without a prior reservation; lexical adjudication still decides.
/// v21: capture origin does not prove a complete acoustic onset. Retain the
/// observed word without granting boundary, trial or recovery completeness.
/// v22: returned scope needs complete evidence for every held decoder word;
/// one complete neighbour cannot settle a clipped word through its window.
/// v23: an exact leading fence needs authenticated quiet PCM, like the trailing
/// fence; capture origin alone still supplies no acoustic boundary evidence.
/// v24: historical Whisper words retain their recorded acoustic completeness;
/// a later decode fence cannot revoke or supply that evidence during regrouping.
/// v25: shared trials and live unowned recovery use the same authenticated
/// quiet onset as word admission, instead of rejecting every exact-left pin.
/// v26: measured speech crossing the left fence keeps near-edge Whisper
/// timestamps within one encoder frame from claiming a complete onset.
/// v27: an incomplete Apple negation context cannot block asking for the
/// second live witness; returned evidence still needs full lexical adjudication.
/// v28: a reserved coarse target admits contained trial pins to the ordinary
/// partition proof; unreserved coarse neighbors remain protected.
/// v29: word-pin multiplicity survives resegmentation even when the source
/// has no decoder-fence completeness receipt.
/// v30: owner projection cannot hide a new Whisper word's clipped onset or
/// trailing fence; unprojected incomplete onsets retain visible evidence.
/// v36: one capture-grid publication per physical word; later Whisper context
/// cannot relabel or retime it. Measured provisional Apple words require a
/// unique full-range acoustic mapping; coarse utterance labels carry speech debt.
/// v37: source-bound interior publication pins use the full decoder context
/// when a shorter speech component crosses its window's later fence.
/// v38: an explicit sequence correspondence names one physical target across
/// decoder passes; another observation cannot regain that target by overlap.
/// v39: complete native DT evidence may address the unique overlapping word
/// between two mapped neighbours; its resolved exact word decision survives
/// the commit guard, and explicit neighbours bound clock overshoot.
/// v40: sequence exclusions expire with their target; complete original
/// Whisper context corroborates owned words without republishing them, and
/// a lone DT label cannot override distinct complete Whisper agreement.
/// v41: retaining Whisper consensus settles its lexical question; context-only
/// witnesses retain that provenance and cannot authorize a lexical mutation.
pub const WORD_POLICY: &str = "word-adjudication/v41-retained-consensus-context-rights";
const MAX_OPEN_COMPONENTS: usize = 4_096;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceWord {
    /// Lexical order inside one measured compound pin, never an invented timestamp.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lexical_position: Option<usize>,
    pub sample_start: u64,
    pub sample_end: u64,
    /// Absent when the caller supplied only a rewritten surface.
    pub original_text: Option<String>,
    pub surface: String,
    pub confidence: Option<crate::pipeline::word_confidence::WordConfidence>,
    pub surface_rewritten: bool,
    pub decode: Option<(u64, u64)>,
}

/// Raw decoder evidence and the disjoint interval this observation may publish.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WordPublicationEvidence {
    pub sample_start: u64,
    pub sample_end: u64,
    pub terminal_tail: bool,
    pub decoded_words: Vec<SourceWord>,
}

/// Capture-hop observation at the physical join between two source pins.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WordBoundaryEvidence {
    pub left: SlotTarget,
    pub right: SlotTarget,
    pub probe_start: u64,
    pub probe_end: u64,
    pub continuously_voiced: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WordEvidenceInput {
    pub producer_request: Option<crate::stt::tail_provider::TailRequestIdentity>,
    pub observation: ObservationIdentity,
    pub words: Vec<SourceWord>,
    #[serde(default)]
    pub publication: Option<WordPublicationEvidence>,
    #[serde(default)]
    pub boundary_evidence: Vec<WordBoundaryEvidence>,
    pub backend: Option<String>,
    /// Unknown is deliberate: positive confidence does not prove finality.
    pub finality: String,
    pub timing: String,
    pub trial: Option<WordTrial>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WordHypothesis {
    pub producer_request: Option<crate::stt::tail_provider::TailRequestIdentity>,
    pub observation: ObservationIdentity,
    pub pins: Vec<SourceWord>,
    pub targets: Vec<SlotTarget>,
    pub decode: Option<(u64, u64)>,
    pub original_text: Option<String>,
    pub surface: String,
    pub backend: Option<String>,
    pub finality: String,
    pub timing: String,
    /// The decoder covered the material source scope; not a boundary verdict.
    pub complete: bool,
    #[serde(default)]
    pub acoustic_boundaries_complete: bool,
    /// A complete nonpublication word may corroborate retention, never mutation.
    #[serde(default)]
    pub publication_context_only: bool,
    pub q: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WordChoiceReceipt {
    pub policy: String,
    pub observation: ObservationIdentity,
    pub targets: Vec<SlotTarget>,
    pub source_ranges: Vec<OccurrenceIdentity>,
    pub candidate: WordHypothesis,
    pub support: Vec<WordHypothesis>,
    pub selected_label: String,
    pub reason: String,
    pub accepted: bool,
    /// Admission eligibility alone never discharges a lexical dispute.
    #[serde(default)]
    pub lexical_resolved: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WordTrial {
    pub id: u64,
    pub owner: OccurrenceIdentity,
    pub targets: Vec<SlotTarget>,
    pub source_ranges: Vec<OccurrenceIdentity>,
    pub q: u32,
    /// This trial reserves new native work rather than sharing a returned grid
    /// frame. Persist the distinction so replay enforces the same budget.
    #[serde(default)]
    pub fresh_decode: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WordTrialReceipt {
    pub trial: WordTrial,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WordFinality {
    pub targets: Vec<SlotTarget>,
    pub selected: WordHypothesis,
    pub unresolved: bool,
    pub trial: Option<WordTrialReceipt>,
}

#[derive(Debug, Clone)]
struct WordAdjudication {
    owner: OccurrenceIdentity,
    targets: Vec<SlotTarget>,
    incumbent: WordHypothesis,
    apple: Vec<WordHypothesis>,
    whisper: Vec<WordHypothesis>,
    /// Identity only, retained until this owner's components close. Evicting
    /// a lexical alternative must not make its PCM frame independent again.
    seen_decodes: BTreeSet<(u64, u64)>,
    conflict: bool,
    attempted: bool,
    fresh_attempted: bool,
    trial: Option<WordTrial>,
    last_trial: Option<WordTrialReceipt>,
}

#[derive(Debug, Clone, Default)]
pub(super) struct WordAdjudicationState {
    input: Option<WordEvidenceInput>,
    components: Vec<WordAdjudication>,
    pub(super) choices: Vec<WordChoiceReceipt>,
    closed_trials: BTreeMap<u64, [u8; 32]>,
    retain_closed_history: bool,
    active_trials: Vec<WordTrial>,
    next_trial: u64,
    /// Speech crossing a live decode fence is evidence awaiting a whole
    /// window, not an admitted lexical occurrence or a request for final-pass work.
    deferred_anchor_words: Vec<DeferredAnchorWord>,
    pub(super) provider: Option<(
        crate::stt::tail_provider::TailRequestIdentity,
        String,
        String,
        String,
    )>,
}

#[derive(Debug, Clone)]
struct DeferredAnchorWord {
    owner: OccurrenceIdentity,
    anchor: crate::stt::tail_provider::TailSampleRange,
    target: SlotTarget,
    hypothesis: WordHypothesis,
}

fn acoustic_pair(a: ObservationProducer, b: ObservationProducer) -> bool {
    matches!(
        a,
        ObservationProducer::Apple
            | ObservationProducer::AppleDictation
            | ObservationProducer::Whisper
    ) && matches!(
        b,
        ObservationProducer::Apple
            | ObservationProducer::AppleDictation
            | ObservationProducer::Whisper
    )
}

fn trial_digest(trial: &WordTrial) -> [u8; 32] {
    Sha256::digest(serde_json::to_vec(trial).expect("serializable word trial")).into()
}

pub(super) fn label_equal(a: &str, b: &str) -> bool {
    // Equality is evidence about a resolved component, never a target finder.
    normalize_word_token(a) == normalize_word_token(b)
}

/// Two spellings of one word that differ only within the third of its
/// letters nearest a window fence: the ending at a right fence, the onset at
/// a left fence. The letters on the far side were decoded with context.
fn respelled_toward_fence(held: &str, heard: &str, right_fence: bool) -> bool {
    if [held, heard]
        .iter()
        .any(|label| label.split_whitespace().nth(1).is_some())
    {
        return false;
    }
    let letters = |text: &str| {
        let mut letters = text
            .chars()
            .filter(|ch| ch.is_alphanumeric())
            .flat_map(char::to_lowercase)
            .collect::<Vec<_>>();
        if !right_fence {
            letters.reverse();
        }
        letters
    };
    let (held, heard) = (letters(held), letters(heard));
    let budget = held.len().max(heard.len()) / 3;
    let shared = held.iter().zip(&heard).take_while(|(a, b)| a == b).count();
    budget > 0 && held.len() - shared <= budget && heard.len() - shared <= budget
}

/// Two labels spell the same letters in the same order, however a decoder
/// split them into tokens or punctuated them ("gabowa to." and "gabowato").
/// It proves that no letter was added or lost, nothing about the boundary.
pub(super) fn same_letters(a: &str, b: &str) -> bool {
    let letters = |text: &str| {
        text.chars()
            .filter(|ch| ch.is_alphanumeric())
            .flat_map(char::to_lowercase)
            .collect::<String>()
    };
    let a = letters(a);
    !a.is_empty() && a == letters(b)
}

impl AcousticLedger {
    /// Resolve rolling-window replays on capture-owned voiced bursts first.
    /// Anchor starts are stable when a live burst extends. Shared bursts do
    /// not alone identify a word: its capture-clipped spans must also share
    /// the addressed word. Labels only corroborate that physical match.
    pub(super) fn acoustic_replay_source(
        &self,
        word: &WordSlot,
        sources: &[WordSlot],
    ) -> Option<WordSlot> {
        if word.producer != ObservationProducer::Whisper {
            return None;
        }
        let identity = self.word_anchor_identity(word)?;
        if identity.anchors.is_empty() {
            return None;
        }
        let decode_of = |slot: &WordSlot| {
            self.word_anchor_source(slot)
                .and_then(|(pin, _)| pin.decode_sample_start.zip(pin.decode_sample_end))
                .or_else(|| self.decoded_word_windows.get(&slot.observation).copied())
        };
        let decode = decode_of(word)?;
        sources.iter().filter(|source| {
            source.producer == word.producer
                && self.complete_word_slot(source)
                && source.observation.occurrence.same_capture(&word.observation.occurrence)
                && !self.unresolved_word_target_groups(&source.observation.occurrence).iter().any(|group| {
                    group.contains(&SlotTarget::from(*source))
                })
        }).find(|source| {
            let Some(prior_decode) = decode_of(source) else { return false; };
            if decode == prior_decode || decode.0 >= prior_decode.1 || prior_decode.0 >= decode.1 {
                return false;
            }
            let Some(prior) = self.word_anchor_identity(source) else { return false; };
            let same_voice = identity.anchors.len() == prior.anchors.len()
                && identity.anchors.iter().zip(&prior.anchors).all(|(left, right)| {
                    left.same_capture(right) && left.sample_start == right.sample_start
                });
            // A separate valley gives each real repeat a different burst.
            // Neither missing anchors nor nearby speech proves a replay.
            same_voice && identity.shares_word(prior)
                && self.speech_evidence.as_ref().is_some_and(|speech| {
                speech.is_observed()
                    && speech.identity().matches(&word.observation.occurrence.session,
                        word.observation.occurrence.capture_epoch)
                    && speech.producer() == super::super::streaming::silero_fusion::SILERO_BOUNDARIES_PRODUCER
                    && speech.ranges().iter().any(|range| {
                    range.sample_start < source.sample_end && source.sample_start < range.sample_end
                        && range.sample_start < word.sample_end && word.sample_start < range.sample_end
                })
            }) && label_equal(&source.text, &word.text)
        }).cloned()
    }

    /// A lexical verdict is attached only after physical target resolution.
    /// Every geometric operation uses this same state, including group cuts.
    pub(super) fn stamp_word_witness(
        &self,
        observation: &ObservationIdentity,
        sources: &[WordSlot],
        outputs: &mut [WordSlot],
    ) {
        let independent = sources.iter().any(|source| {
            matches!(
                source.producer,
                ObservationProducer::Apple | ObservationProducer::AppleDictation
            ) != matches!(
                observation.producer,
                ObservationProducer::Apple | ObservationProducer::AppleDictation
            )
        });
        if !independent {
            return;
        }
        let agrees = label_equal(&compose_label(sources), &compose_label(outputs));
        for output in outputs {
            output.witness = if agrees {
                SlotWitness::Confirmed
            } else {
                SlotWitness::Contested {
                    witness_label: output.text.clone(),
                    range: OccurrenceIdentity::new(
                        &observation.occurrence.session,
                        observation.occurrence.capture_epoch,
                        output.sample_start,
                        output.sample_end,
                    ),
                }
            };
        }
    }

    /// An empty independent return records omission on its decoded range;
    /// its absence cannot retire even one committed source.
    pub(super) fn record_witness_absence(
        &mut self,
        observation: &ObservationIdentity,
    ) -> Option<MutationReceipt> {
        let decode = self
            .word_evidence_input(observation)?
            .producer_request
            .as_ref()?
            .range
            .clone();
        if !decode.session.eq(&observation.occurrence.session)
            || decode.capture_epoch != observation.occurrence.capture_epoch
            || self.is_sealed(&observation.occurrence)
        {
            return None;
        }
        let held = self.slots_of(&observation.occurrence)?.to_vec();
        let mut outputs = held.clone();
        let mut operations = Vec::new();
        for (source, output) in held.iter().zip(&mut outputs) {
            if source.sample_start < decode.sample_start
                || source.sample_end > decode.sample_end
                || !matches!(&source.witness, SlotWitness::Unwitnessed)
            {
                continue;
            }
            output.witness = SlotWitness::Absent {
                range: OccurrenceIdentity::from(&decode),
            };
            operations.push(SlotOperationReceipt {
                observation: observation.clone(),
                kind: SlotOperationKind::Correct,
                sources: vec![source.clone()],
                outputs: vec![output.clone()],
                source_ranges: self.slot_source_ranges(source),
                rule_id: "witness_absence_preserves_speech/v1".into(),
            });
        }
        let label = compose_label(&outputs);
        Some(self.admit_slot_batch(observation, &label, Some(outputs), true, &operations))
    }

    /// A cross-family Whisper correction needs measured decode context. Missing
    /// bounds are no evidence, and an edge decode cannot spend Whisper's higher
    /// authority rank to replace a CloudLive label.
    pub(super) fn whisper_has_correction_context(
        &self,
        observation: &ObservationIdentity,
        sample_start: u64,
        sample_end: u64,
    ) -> bool {
        if observation.producer != ObservationProducer::Whisper || sample_start >= sample_end {
            return false;
        }
        let Some(decode) = self.decoded_word_windows.get(observation).copied() else {
            return false;
        };
        context_quality(sample_start, sample_end, decode) >= BAND_RIGHTS_FLOOR
    }
}

/// Compare labels only after PCM has resolved the addressed component.
/// Neighbours distinguish a moved negation from a punctuation/case change;
/// these tokens never find a target, create pins or certify what was spoken.
pub(super) fn negation_contexts(label: &str) -> Vec<(String, String, String)> {
    let words = label
        .split_whitespace()
        .map(|token| normalize_word_token(token).replace('’', "'"))
        .filter(|word| !word.is_empty())
        .collect::<Vec<_>>();
    words
        .iter()
        .enumerate()
        .filter(|(_, word)| {
            matches!(
                word.as_str(),
                "nie"
                    | "bez"
                    | "nigdy"
                    | "not"
                    | "never"
                    | "without"
                    | "don't"
                    | "doesn't"
                    | "can't"
                    | "cannot"
                    | "won't"
                    | "isn't"
                    | "aren't"
            )
        })
        .map(|(index, word)| {
            (
                index
                    .checked_sub(1)
                    .and_then(|i| words.get(i))
                    .cloned()
                    .unwrap_or_default(),
                word.clone(),
                words.get(index + 1).cloned().unwrap_or_default(),
            )
        })
        .collect()
}

/// Whether `candidate` reverses polarity within `held` when `held` is a coarse
/// unanchored phrase stub, as opposed to uncovering a new clause that `held`
/// never reached.
pub(super) fn coarse_polarity_disagrees(held: &str, candidate: &str) -> bool {
    let held_neg = negation_contexts(held);
    let cand_neg = negation_contexts(candidate);
    if held_neg == cand_neg {
        return false;
    }
    let held_words = held
        .split_whitespace()
        .map(|token| normalize_word_token(token).replace('’', "'"))
        .filter(|word| !word.is_empty())
        .collect::<Vec<_>>();
    let cand_words = candidate
        .split_whitespace()
        .map(|token| normalize_word_token(token).replace('’', "'"))
        .filter(|word| !word.is_empty())
        .collect::<Vec<_>>();
    if !held_words.is_empty()
        && cand_words.len() > held_words.len()
        && cand_words.starts_with(&held_words)
    {
        let prefix_end = (held_words.len() + 1).min(cand_words.len());
        let cand_prefix = cand_words[..prefix_end].join(" ");
        return negation_contexts(&cand_prefix) != held_neg;
    }
    // A stub can also be the phrase's tail or middle: at Stop Apple can hold
    // only the last word heard (Maciej, 19 X 09:55: "jest" for a 16-word
    // sentence with "czy nie?"). A negation-free stub reached with no negation
    // beside it reverses nothing; other negations belong to unreached clauses.
    if held_neg.is_empty() && !held_words.is_empty() && cand_words.len() > held_words.len() {
        let unreversed = cand_words
            .windows(held_words.len())
            .enumerate()
            .filter(|(_, run)| *run == held_words.as_slice())
            .any(|(start, _)| {
                let from = start.saturating_sub(1);
                let to = (start + held_words.len() + 1).min(cand_words.len());
                negation_contexts(&cand_words[from..to].join(" ")).is_empty()
            });
        if unreversed {
            return false;
        }
    }
    true
}

/// `context_quality` saturation: the pin sits in the middle third of its
/// decode window. That region is the publication band — with 9 s windows at
/// 3 s strides every instant has exactly one window whose band owns it, and
/// an EOF-shortened window shrinks its band proportionally instead of losing
/// the recording tail.
pub const FULL_CONTEXT_QUALITY: u32 = 1_000_000;

/// Label-changing rights floor: margin of at least one SIXTH of the decode
/// window (half saturation; 1.5 s a side at 9 s windows).
///
/// Requiring full saturation was measurably too strict: the
/// `two_complete_windows_can_correct_an_earlier_wrong_number` product
/// contract corrects through windows at q = 0.94 and 0.75, and the grid
/// guarantees a later window with a deeper margin only one stride away —
/// stalling a two-witness correction that long trades a real fix for
/// ceremony. The incidents this floor must stop sit far below it: the
/// "odwzujący" take-over decoded at q ≈ 0.06 and the "56" edge pins at
/// q ≈ 0.08–0.17. Everything between is decided by the existing agreement
/// machinery, not by geometry alone.
pub const BAND_RIGHTS_FLOOR: u32 = FULL_CONTEXT_QUALITY / 2;

/// Fixed point context ranking. Overflow cannot turn a long window into a vote.
pub fn context_quality(start: u64, end: u64, decode: (u64, u64)) -> u32 {
    let (left, right) = decode;
    if left >= right || start >= end || start < left || end > right {
        return 0;
    }
    let margin = (start - left).min(right - end);
    ((u128::from(margin) * 3 * u128::from(FULL_CONTEXT_QUALITY) / u128::from(right - left))
        .min(u128::from(FULL_CONTEXT_QUALITY))) as u32
}

impl WordHypothesis {
    fn family(&self) -> ObservationProducer {
        if self.observation.producer == ObservationProducer::AppleDictation
            || self
                .backend
                .as_ref()
                .is_some_and(|backend| backend.ends_with(":apple_speech"))
        {
            ObservationProducer::Apple
        } else {
            self.observation.producer
        }
    }
}

impl WordAdjudication {
    fn has_decode(&self, capture: &OccurrenceIdentity, decode: Option<(u64, u64)>) -> bool {
        decode.is_some_and(|decode| {
            (self.owner.same_capture(capture) && self.seen_decodes.contains(&decode))
                || self
                    .whisper
                    .iter()
                    .chain(std::iter::once(&self.incumbent))
                    .any(|hypothesis| {
                        hypothesis.family() == ObservationProducer::Whisper
                            && hypothesis.observation.occurrence.same_capture(capture)
                            && hypothesis.decode == Some(decode)
                    })
        })
    }

    fn support(&self) -> Vec<WordHypothesis> {
        let mut support = self.apple.clone();
        support.extend(self.whisper.clone());
        if self.incumbent.complete && !support.contains(&self.incumbent) {
            support.push(self.incumbent.clone());
        }
        support
    }

    fn observe(&mut self, hypothesis: WordHypothesis) -> bool {
        match hypothesis.family() {
            ObservationProducer::Apple => {
                if self.apple.last().is_some_and(|prior| {
                    (prior.observation.producer == hypothesis.observation.producer
                        && prior.observation.generation > hypothesis.observation.generation)
                        || (prior.original_text == hypothesis.original_text
                            && prior.pins == hypothesis.pins)
                }) {
                    return false;
                }
                self.apple.push(hypothesis);
                if self.apple.len() > 2 {
                    self.apple.remove(0);
                }
                true
            }
            ObservationProducer::Whisper => {
                // The same audio with a new request id is still one witness.
                let Some(decode) = hypothesis.decode else {
                    return false;
                };
                let fresh = self.seen_decodes.insert(decode);
                if let Some(prior) = self.whisper.iter_mut().find(|prior| {
                    prior.family() == ObservationProducer::Whisper
                        && prior.decode == hypothesis.decode
                        && prior
                            .observation
                            .occurrence
                            .same_capture(&hypothesis.observation.occurrence)
                }) {
                    // Publication evidence outranks context metadata from the
                    // same frame. Promotion never creates another PCM vote;
                    // later context cannot revoke existing publication rights.
                    if (prior.publication_context_only && !hypothesis.publication_context_only)
                        || (prior.publication_context_only == hypothesis.publication_context_only
                            && hypothesis.observation.generation > prior.observation.generation)
                    {
                        *prior = hypothesis;
                    }
                    return false;
                }
                self.whisper.push(hypothesis);
                self.whisper.sort_by_key(|h| h.decode.map(|(s, e)| (e, s)));
                if self.whisper.len() > 3 {
                    self.whisper.remove(0);
                }
                fresh
            }
            _ => false,
        }
    }
}

impl AcousticLedger {
    pub(super) fn record_word_decode_bounds(
        &mut self,
        observation: &ObservationIdentity,
        words: &[WordPin],
    ) {
        let owner = &observation.occurrence;
        let onset_complete = |pin: &WordPin| {
            pin.decode_sample_start
                .zip(pin.decode_sample_end)
                .is_some_and(|(start, end)| {
                    if observation.producer == ObservationProducer::Whisper {
                        self.decode_word_onset_complete(owner, start, end, pin.sample_start)
                    } else {
                        start < pin.sample_start
                    }
                })
        };
        let fence_complete = |pin: &WordPin| {
            pin.decode_sample_end.is_some_and(|end| {
                if observation.producer == ObservationProducer::Whisper {
                    pin.sample_end <= end
                        && !self.decode_word_fence_incomplete(
                            owner,
                            pin.decode_sample_start.unwrap(),
                            end,
                            pin.sample_start,
                            pin.sample_end,
                        )
                } else {
                    pin.sample_end < end
                }
            })
        };
        let complete_words = words
            .iter()
            .filter(|pin| {
                onset_complete(pin)
                    && fence_complete(pin)
                    && pin.sample_start < pin.sample_end
                    && pin.text.split_whitespace().count() == 1
            })
            // Completeness belongs to the original decoded word. Index its
            // bounded projection so a cut at an owner edge is not a decode cut.
            .map(|pin| {
                (
                    pin.sample_start.max(owner.sample_start),
                    pin.sample_end.min(owner.sample_end),
                )
            })
            .collect::<Vec<_>>();
        // The window heard everything between its fences except a word the
        // fence itself cut: that word's range stays owed.
        let heard_span = words
            .first()
            .and_then(|pin| Some((pin.decode_sample_start?, pin.decode_sample_end?)))
            .map(|window| {
                words.iter().fold(window, |(start, end), pin| {
                    let start = if onset_complete(pin) {
                        start
                    } else {
                        start.max(pin.sample_end)
                    };
                    let end = if fence_complete(pin) {
                        end
                    } else {
                        end.min(pin.sample_start)
                    };
                    (start, end)
                })
            });
        if words
            .iter()
            .any(|pin| pin.decode_sample_start.is_some() || pin.decode_sample_end.is_some())
        {
            self.complete_decoded_words
                .insert(observation.clone(), complete_words);
        }
        if let Some((start, end)) = words
            .first()
            .and_then(|pin| Some((pin.decode_sample_start?, pin.decode_sample_end?)))
            && start < end
            && words.iter().all(|pin| {
                pin.decode_sample_start == Some(start)
                    && pin.decode_sample_end == Some(end)
                    && start <= pin.sample_start
                    && pin.sample_end <= end
            })
        {
            self.decoded_word_windows
                .insert(observation.clone(), (start, end));
            if let Some((mut span_start, mut span_end)) = heard_span {
                // A Whisper window's surrounding context is not publication
                // work for another owner or for an unowned band. Keep the
                // full decoder fences above for acoustic/lexical context.
                if let Some(publication) = self
                    .word_evidence_input(observation)
                    .and_then(|input| input.publication.as_ref())
                {
                    span_start = span_start
                        .max(publication.sample_start)
                        .max(owner.sample_start);
                    span_end = span_end.min(publication.sample_end).min(owner.sample_end);
                }
                self.record_complete_decode_span(observation, (span_start, span_end));
            }
        }
    }

    /// Original producer pins enter before a surface rewrite or rank refusal.
    /// This staging fact has no document or seal authority.
    pub(crate) fn stage_word_evidence(
        &mut self,
        observation: &ObservationIdentity,
        original: &[WordPin],
        backend: Option<&str>,
        finality: &str,
    ) {
        let provider = self
            .word_adjudication
            .provider
            .as_ref()
            .filter(|(request, _, _, _)| {
                matches!(
                    observation.producer,
                    ObservationProducer::Whisper | ObservationProducer::AppleDictation
                ) && request.range.session == observation.occurrence.session
                    && request.range.capture_epoch == observation.occurrence.capture_epoch
                    && original.iter().all(|pin| {
                        pin.decode_sample_start == Some(request.range.sample_start)
                            && pin.decode_sample_end == Some(request.range.sample_end)
                    })
            });
        self.word_adjudication.input = Some(WordEvidenceInput {
            producer_request: provider.map(|p| p.0.clone()),
            observation: observation.clone(),
            words: original
                .iter()
                .map(|pin| SourceWord {
                    lexical_position: None,
                    sample_start: pin.sample_start,
                    sample_end: pin.sample_end,
                    original_text: (!pin.surface_rewritten).then(|| pin.text.clone()),
                    surface: pin.text.clone(),
                    confidence: pin.confidence,
                    surface_rewritten: pin.surface_rewritten,
                    decode: pin.decode_sample_start.zip(pin.decode_sample_end),
                })
                .collect(),
            publication: None,
            boundary_evidence: Vec::new(),
            backend: backend
                .map(str::to_owned)
                .or_else(|| provider.map(|p| p.1.clone())),
            finality: provider.map_or_else(|| finality.to_owned(), |p| p.2.clone()),
            timing: provider.map_or_else(|| "capture_word_pins".into(), |p| p.3.clone()),
            trial: None,
        });
    }

    /// Attach the untouched full decode independently of selected publication pins.
    pub(crate) fn stage_word_publication(
        &mut self,
        observation: &ObservationIdentity,
        band: (u64, u64),
        terminal_tail: bool,
        original: &[WordPin],
    ) {
        let Some(input) = self
            .word_adjudication
            .input
            .as_mut()
            .filter(|input| input.observation == *observation)
        else {
            return;
        };
        input.publication = Some(WordPublicationEvidence {
            sample_start: band.0,
            sample_end: band.1,
            terminal_tail,
            decoded_words: original
                .iter()
                .map(|pin| SourceWord {
                    lexical_position: None,
                    sample_start: pin.sample_start,
                    sample_end: pin.sample_end,
                    original_text: (!pin.surface_rewritten).then(|| pin.text.clone()),
                    surface: pin.text.clone(),
                    confidence: pin.confidence,
                    surface_rewritten: pin.surface_rewritten,
                    decode: pin.decode_sample_start.zip(pin.decode_sample_end),
                })
                .collect(),
        });
    }

    /// Retain a full native frame's context for words already published in
    /// this owner. Context adds evidence to their existing components; it
    /// grants no publication, replacement, retiming or recovery rights.
    pub(super) fn record_whisper_publication_context(&mut self, observation: &ObservationIdentity) {
        if observation.producer != ObservationProducer::Whisper {
            return;
        }
        let Some(input) = self.word_evidence_input(observation).cloned() else {
            return;
        };
        let (Some(request), Some(publication)) =
            (input.producer_request.as_ref(), input.publication.as_ref())
        else {
            return;
        };
        let owner = &observation.occurrence;
        let decode = (request.range.sample_start, request.range.sample_end);
        if input.finality != "final"
            || input.timing != "exact_sample_range"
            || !input
                .backend
                .as_deref()
                .is_some_and(|backend| backend.ends_with(":whisper"))
            || request.range.session != owner.session
            || request.range.capture_epoch != owner.capture_epoch
            || decode.0 >= decode.1
            || publication.sample_start >= publication.sample_end
            || decode.0 > publication.sample_start
            || publication.sample_end > decode.1
            || publication.decoded_words.iter().any(|word| {
                word.decode != Some(decode)
                    || word.sample_start >= word.sample_end
                    || word.sample_start < decode.0
                    || word.sample_end > decode.1
            })
        {
            return;
        }
        let slots = self.slots_of(owner).unwrap_or(&[]).to_vec();
        let pending = {
            let addresses = |source: &WordSlot, word: &SourceWord| {
                if source.sample_start >= decode.1 || source.sample_end <= decode.0 {
                    return false;
                }
                self.original_anchor_word_range(source)
                    .is_some_and(|range| {
                        range.same_capture(owner)
                            && declared_ranges_share_word(
                                range.sample_start,
                                range.sample_end,
                                word.sample_start,
                                word.sample_end,
                            )
                    })
            };
            let mut pending = Vec::new();
            for source in &slots {
                if source.producer != ObservationProducer::Whisper
                    || source.sample_start >= decode.1
                    || source.sample_end <= decode.0
                    || self.coarse_word_source(source)
                    || !self.complete_word_slot(source)
                {
                    continue;
                }
                let target = SlotTarget::from(source);
                if self.word_adjudication.components.iter().any(|component| {
                    component.targets.contains(&target)
                        && component.targets.as_slice() != std::slice::from_ref(&target)
                }) {
                    continue;
                }
                let mut matches = publication
                    .decoded_words
                    .iter()
                    .filter(|word| addresses(source, word));
                let Some(word) = matches.next() else {
                    continue;
                };
                let midpoint = word.sample_start + (word.sample_end - word.sample_start) / 2;
                if matches.next().is_some()
                    || (publication.sample_start <= midpoint && midpoint < publication.sample_end)
                    || word.surface_rewritten
                    || word.original_text.as_deref() != Some(word.surface.as_str())
                    || word.surface.split_whitespace().count() != 1
                    || slots.iter().filter(|held| addresses(held, word)).count() != 1
                {
                    continue;
                }
                let context = WordSlot {
                    sample_start: word.sample_start,
                    sample_end: word.sample_end,
                    text: word.surface.clone(),
                    producer: observation.producer,
                    observation: observation.clone(),
                    witness: SlotWitness::Unwitnessed,
                    confidence: word.confidence,
                    surface_rewritten: false,
                };
                let mut hypothesis = self.hypothesis(
                    observation,
                    std::slice::from_ref(source),
                    std::slice::from_ref(&context),
                );
                hypothesis.publication_context_only = true;
                if hypothesis.complete
                    && hypothesis.acoustic_boundaries_complete
                    && hypothesis.decode == Some(decode)
                    && hypothesis.pins.len() == 1
                    && hypothesis.pins[0].sample_start == word.sample_start
                    && hypothesis.pins[0].sample_end == word.sample_end
                    && hypothesis.pins[0].original_text == word.original_text
                {
                    pending.push((source.clone(), hypothesis));
                }
            }
            pending
        };
        for (source, hypothesis) in pending {
            let target = SlotTarget::from(&source);
            if let Some(component) =
                self.word_adjudication
                    .components
                    .iter_mut()
                    .find(|component| {
                        component.owner == *owner
                            && component.targets.as_slice() == std::slice::from_ref(&target)
                    })
            {
                component.observe(hypothesis);
            } else if self.word_adjudication.components.len() < MAX_OPEN_COMPONENTS {
                let mut component =
                    self.component_for_sources(owner, std::slice::from_ref(&source));
                component.observe(hypothesis);
                self.word_adjudication.components.push(component);
            }
        }
    }

    /// Stage same-capture hop observations at candidate source joins. These
    /// facts are carried by the word input into the ordinary durable trail.
    pub(crate) fn stage_dt_boundary_evidence(
        &mut self,
        observation: &ObservationIdentity,
        energy: &crate::audio::capture_receipt::CaptureEnergyOwner,
        captured_samples: u64,
    ) {
        use crate::audio::capture_receipt::ACTIVE_SPEECH_LINEAR_FLOOR;
        let Some(input) = self.word_evidence_input(observation) else {
            return;
        };
        let Some(request) = input.producer_request.as_ref() else {
            return;
        };
        if observation.producer != ObservationProducer::AppleDictation
            || !energy.identity().matches(
                &observation.occurrence.session,
                observation.occurrence.capture_epoch,
            )
            || request.range.session != observation.occurrence.session
            || request.range.capture_epoch != observation.occurrence.capture_epoch
            || input.words.len() != 1
        {
            return;
        }
        let pin_start = input.words[0].sample_start;
        let pin_end = input.words[0].sample_end;
        let Some(rate) = self.capture_rate_hz else {
            return;
        };
        let resolution = u64::from(rate).div_ceil(50);
        let Some(levels) = energy.session_hop_levels(
            &observation.occurrence.session,
            observation.occurrence.capture_epoch,
        ) else {
            return;
        };
        let mut sources = self
            .slots_of(&observation.occurrence)
            .unwrap_or(&[])
            .iter()
            .filter(|source| {
                source.producer == ObservationProducer::Whisper
                    && source.sample_start < pin_end
                    && pin_start < source.sample_end
            })
            .cloned()
            .collect::<Vec<_>>();
        sources.sort_by_key(|source| (source.sample_start, source.sample_end));
        let mut evidence = Vec::new();
        for pair in sources.windows(2) {
            if pair[0].sample_end != pair[1].sample_start {
                continue;
            }
            let boundary = pair[0].sample_end;
            let start = boundary.saturating_sub(resolution);
            let end = boundary.saturating_add(resolution);
            if resolution == 0
                || start < request.range.sample_start
                || start < observation.occurrence.sample_start
                || end > observation.occurrence.sample_end
                || end > request.range.sample_end
                || end > captured_samples
            {
                continue;
            }
            let hops = levels
                .iter()
                .filter(|hop| hop.sample_start < end && start < hop.sample_end)
                .collect::<Vec<_>>();
            let continuously_voiced = !hops.is_empty()
                && hops.first().is_some_and(|hop| hop.sample_start <= start)
                && hops.last().is_some_and(|hop| hop.sample_end >= end)
                && hops
                    .windows(2)
                    .all(|pair| pair[0].sample_end == pair[1].sample_start)
                && hops.iter().all(|hop| {
                    hop.rms.is_finite()
                        && hop.rms >= ACTIVE_SPEECH_LINEAR_FLOOR
                        && energy.digital_zero_in(
                            &observation.occurrence.session,
                            observation.occurrence.capture_epoch,
                            hop.sample_start,
                            hop.sample_end,
                        ) == Some(false)
                });
            evidence.push(WordBoundaryEvidence {
                left: SlotTarget::from(&pair[0]),
                right: SlotTarget::from(&pair[1]),
                probe_start: start,
                probe_end: end,
                continuously_voiced,
            });
        }
        if let Some(input) = self.word_adjudication.input.as_mut()
            && input.observation == *observation
        {
            input.boundary_evidence = evidence;
        }
    }

    pub(crate) fn bind_word_provider(
        &mut self,
        payload: &crate::stt::tail_provider::TailProviderPayload,
    ) {
        self.word_adjudication.provider = Some((
            payload.identity.clone(),
            format!(
                "{}:{}",
                payload.provider_id.as_str(),
                payload.evidence.source.as_str()
            ),
            format!("{:?}", payload.evidence.stability).to_lowercase(),
            payload.evidence.timing_quality.as_str().into(),
        ));
    }

    pub(super) fn prepare_word_evidence(
        &mut self,
        observation: &ObservationIdentity,
        pins: &[WordPin],
    ) {
        if self
            .word_adjudication
            .input
            .as_ref()
            .is_none_or(|input| input.observation != *observation)
        {
            self.stage_word_evidence(observation, pins, None, "unknown");
        }
        if let Some(input) = self.word_adjudication.input.as_mut() {
            for source in &mut input.words {
                if let Some(pin) = pins.iter().find(|pin| {
                    pin.sample_start == source.sample_start && pin.sample_end == source.sample_end
                }) {
                    source.surface = pin.text.clone();
                    source.surface_rewritten = pin.surface_rewritten;
                }
            }
        }
    }

    /// Locate one original source pin in its authenticated publication frame.
    /// This proves source ownership, not spelling or acoustic completeness.
    fn authenticated_publication_word<'a>(
        &'a self,
        observation: &ObservationIdentity,
        pin: &SourceWord,
    ) -> Option<(&'a WordPublicationEvidence, usize)> {
        let input = self.word_evidence_input(observation)?;
        let publication = input.publication.as_ref()?;
        let request = input.producer_request.as_ref()?;
        let midpoint = pin.sample_start + pin.sample_end.saturating_sub(pin.sample_start) / 2;
        if input.finality != "final"
            || input.timing != "exact_sample_range"
            || request.range.session != observation.occurrence.session
            || request.range.capture_epoch != observation.occurrence.capture_epoch
            || request.range.sample_start > publication.sample_start
            || publication.sample_end > request.range.sample_end
            || midpoint < publication.sample_start
            || midpoint >= publication.sample_end
            || pin.decode != Some((request.range.sample_start, request.range.sample_end))
            || pin.original_text.is_none()
        {
            return None;
        }
        let mut originals = publication
            .decoded_words
            .iter()
            .enumerate()
            .filter(|(_, raw)| {
                raw.sample_start == pin.sample_start
                    && raw.sample_end == pin.sample_end
                    && raw.decode == pin.decode
                    && raw.original_text == pin.original_text
            });
        let (index, _) = originals.next()?;
        originals.next().is_none().then_some((publication, index))
    }

    fn has_owned_interior_context(
        &self,
        observation: &ObservationIdentity,
        pin_index: usize,
        pin: &WordPin,
    ) -> bool {
        let Some(input) = self.word_evidence_input(observation) else {
            return false;
        };
        let Some(source) = input.words.get(pin_index).filter(|source| {
            !pin.surface_rewritten
                && !source.surface_rewritten
                && source.original_text.as_deref() == Some(source.surface.as_str())
                && source.sample_start == pin.sample_start
                && source.sample_end == pin.sample_end
                && source.surface == pin.text
                && source.decode == pin.decode_sample_start.zip(pin.decode_sample_end)
        }) else {
            return false;
        };
        let Some((publication, index)) = self.authenticated_publication_word(observation, source)
        else {
            return false;
        };
        let Some(request) = input
            .producer_request
            .as_ref()
            .map(|request| &request.range)
        else {
            return false;
        };
        let Some(rate) = self.capture_rate_hz else {
            return false;
        };
        let raw = &publication.decoded_words[index];
        let (window_sec, step_sec) = self.live_window_geometry();
        !publication.terminal_tail
            && crate::pipeline::streaming::layer1_window::CaptureWindowPlan::interior_publication_band_for_geometry(
                request, rate, window_sec, step_sec,
            ) == Some((publication.sample_start, publication.sample_end))
            && !raw.surface_rewritten
            && raw.surface == source.surface
            && raw.original_text.as_deref() == Some(raw.surface.as_str())
            && index > 0
            && index + 1 < publication.decoded_words.len()
            && publication.decoded_words.iter().all(|word| {
                word.decode == Some((request.sample_start, request.sample_end))
                    && request.sample_start <= word.sample_start
                    && word.sample_start < word.sample_end
                    && word.sample_end <= request.sample_end
            })
            && publication
                .decoded_words
                .windows(2)
                .all(|pair| pair[0].sample_end <= pair[1].sample_start)
    }

    /// Preserve the complete producer hypothesis while withholding only words
    /// whose measured speech crosses a decode fence. This policy is identical
    /// for ordinary live and terminal windows; it schedules no extra decode.
    pub(super) fn defer_edge_cut_words(
        &mut self,
        observation: &ObservationIdentity,
        words: &[WordPin],
        anchors: &[crate::audio::capture_receipt::SpeechAnchor],
    ) -> Vec<WordPin> {
        self.prepare_word_evidence(observation, words);
        if observation.producer != ObservationProducer::Whisper || anchors.is_empty() {
            return words.to_vec();
        }
        let owner = &observation.occurrence;
        // Owner boundaries are independently qualified by the utterance VAD.
        // A preceding burst outside this owner cannot make its first word cut.
        // For fence completeness a 60 ms valley is not authenticated quiet:
        // neighbouring anchor pieces may belong to one multi-syllable word.
        let mut fence_components: Vec<crate::audio::capture_receipt::SpeechAnchor> = Vec::new();
        // Each component's measured extent before the owner clip. Whether
        // speech continues across the whole decode window is a fact of the
        // capture, not of this owner: a short owner inside one long burst
        // (take 4804e41e: owner 33024..450240 inside anchor 0..646080, window
        // 0..432000) made the clipped burst look like a phrase opening inside
        // the window, and every interior word inherited the window fence.
        let mut fence_extents: Vec<(u64, u64)> = Vec::new();
        let quiet = u64::from(self.capture_rate_hz.unwrap_or(16_000))
            * super::slot_ops::WORD_CONTINUITY_MS
            / 1000;
        let continuous_beyond = |extent: (u64, u64), start: u64, end: u64| {
            (extent.0 <= start.saturating_add(quiet) && extent.1 >= end.saturating_sub(quiet))
                || extent.1.saturating_sub(extent.0) > end.saturating_sub(start)
        };
        for measured in anchors {
            if measured.range.session != owner.session
                || measured.range.capture_epoch != owner.capture_epoch
            {
                continue;
            }
            // The owner-clipped component's physical burst, as measured over
            // the whole capture before `measured_word_anchors` clipped it.
            let extent = self
                .speech_anchors
                .as_ref()
                .and_then(|evidence| {
                    evidence.anchors.iter().find(|physical| {
                        physical.range.session == measured.range.session
                            && physical.range.capture_epoch == measured.range.capture_epoch
                            && physical.range.sample_start <= measured.range.sample_start
                            && measured.range.sample_end <= physical.range.sample_end
                    })
                })
                .map_or(
                    (measured.range.sample_start, measured.range.sample_end),
                    |physical| (physical.range.sample_start, physical.range.sample_end),
                );
            let mut measured = measured.clone();
            measured.range.sample_start = measured.range.sample_start.max(owner.sample_start);
            measured.range.sample_end = measured.range.sample_end.min(owner.sample_end);
            if measured.range.sample_start >= measured.range.sample_end {
                continue;
            }
            if let Some(last) = fence_components.last_mut()
                && measured
                    .range
                    .sample_start
                    .saturating_sub(last.range.sample_end)
                    <= quiet
            {
                last.range.sample_end = measured.range.sample_end;
                last.open_at_end = measured.open_at_end;
                if let Some(merged) = fence_extents.last_mut() {
                    *merged = (merged.0.min(extent.0), merged.1.max(extent.1));
                }
            } else {
                fence_components.push(measured);
                fence_extents.push(extent);
            }
        }
        let mut closed = Vec::with_capacity(words.len());
        let mut deferred = false;
        for (pin_index, pin) in words.iter().enumerate() {
            let Some((start, end)) = pin.decode_sample_start.zip(pin.decode_sample_end) else {
                closed.push(pin.clone());
                continue;
            };
            let midpoint = pin
                .sample_start
                .saturating_add(pin.sample_end.saturating_sub(pin.sample_start) / 2);
            let native_cut = (pin.sample_start < owner.sample_start
                && !self.decode_word_onset_complete(owner, start, end, pin.sample_start))
                || self.decode_word_fence_incomplete(
                    owner,
                    start,
                    end,
                    pin.sample_start,
                    pin.sample_end,
                );
            let window = OccurrenceIdentity::new(&owner.session, owner.capture_epoch, start, end);
            let silero_trailing_quiet = pin.sample_end < end
                && self.measured_speech_for(&window).is_some_and(|speech| {
                    speech.producer()
                        == crate::pipeline::streaming::silero_fusion::SILERO_BOUNDARIES_PRODUCER
                        && !speech.ranges().iter().any(|r| {
                            r.sample_start < pin.sample_end
                                && r.sample_end.saturating_add(quiet) >= end
                        })
                });
            let cut = fence_components
                .iter()
                .zip(&fence_extents)
                .find(|(anchor, extent)| {
                    let range = &anchor.range;
                    let centre = range
                        .sample_start
                        .saturating_add(range.sample_end.saturating_sub(range.sample_start) / 2);
                    // A continuous burst can contain many words and span more
                    // than one decode window. Its interior lexical positions must
                    // not all wait for an impossible whole-burst window. Only the
                    // first/last offered position can inherit that open fence.
                    // Inside continuous speech the fence cuts the word that
                    // reaches it, never an interior word that happens to be the
                    // only one offered.
                    let continuous_beyond_window = continuous_beyond(**extent, start, end);
                    let owns_open_edge = native_cut
                        || (!self.has_owned_interior_context(observation, pin_index, pin)
                            && !continuous_beyond_window
                            && range.sample_start >= start
                            && range.sample_end >= end)
                        || (pin_index == 0
                            && range.sample_start <= start
                            && pin.sample_start <= start.saturating_add(quiet))
                        || (!silero_trailing_quiet
                            && pin_index + 1 == words.len()
                            && range.sample_end >= end
                            && pin.sample_end.saturating_add(quiet) >= end);
                    owns_open_edge
                        && range.session == owner.session
                        && range.capture_epoch == owner.capture_epoch
                        && ((pin.sample_start <= centre && centre < pin.sample_end)
                            || (range.sample_start <= midpoint && midpoint < range.sample_end))
                        && (native_cut
                            || (range.sample_start < start && start < range.sample_end)
                            || (range.sample_start < end && end < range.sample_end)
                            || (range.sample_end == end && anchor.open_at_end))
                });
            let Some((anchor, extent)) = cut else {
                closed.push(pin.clone());
                continue;
            };
            deferred = true;
            // A leading quiet prefix must not make a component longer than
            // the decode window behave like one short edge-cut word. No
            // equal-sized later window can cover that component in full.
            let continuous_beyond_window = continuous_beyond(*extent, start, end);
            let mut held_speech = anchor.range.clone();
            if continuous_beyond_window {
                // This is a lexical position within continuous speech, not the
                // entire long burst. The next overlapping live window must be
                // able to cover it without reaching back to capture start.
                held_speech.sample_start =
                    pin.sample_start.min(start).max(anchor.range.sample_start);
                if pin_index + 1 == words.len() {
                    held_speech.sample_start = pin.sample_start.max(anchor.range.sample_start);
                }
                held_speech.sample_end = pin
                    .sample_end
                    .max(end.min(anchor.range.sample_end))
                    .min(anchor.range.sample_end);
                if pin_index == 0 && pin_index + 1 != words.len() {
                    held_speech.sample_end = pin.sample_end.min(anchor.range.sample_end);
                }
            }
            let already_complete = self.slots_of(owner).unwrap_or(&[]).iter().any(|source| {
                self.complete_word_slot(source)
                    && self
                        .original_anchor_word_range(source)
                        .is_some_and(|range| {
                            range.sample_start <= pin.sample_start
                                && pin.sample_end <= range.sample_end
                        })
                    && self
                        .decoded_word_windows
                        .get(&source.observation)
                        .is_some_and(|(lo, hi)| {
                            *lo <= held_speech.sample_start && held_speech.sample_end <= *hi
                        })
            });
            if already_complete {
                // Incomplete later evidence cannot reopen a complete source.
                // The full callback is retained below, without trial/debt.
                continue;
            }
            let slot = WordSlot {
                sample_start: pin.sample_start,
                sample_end: pin.sample_end,
                text: pin.text.clone(),
                producer: observation.producer,
                observation: observation.clone(),
                witness: super::SlotWitness::Unwitnessed,
                confidence: pin.confidence,
                surface_rewritten: pin.surface_rewritten,
            };
            self.retain_rejected_word_pin(observation, &slot);
            self.require_text_recovery(owner);
            let target = SlotTarget::from(&slot);
            if !self
                .word_adjudication
                .deferred_anchor_words
                .iter()
                .any(|held| {
                    held.owner == *owner
                        && held.target == target
                        && held.hypothesis.observation == *observation
                })
            {
                let hypothesis = self.hypothesis(observation, &[], std::slice::from_ref(&slot));
                self.word_adjudication
                    .deferred_anchor_words
                    .push(DeferredAnchorWord {
                        owner: owner.clone(),
                        anchor: held_speech,
                        target,
                        hypothesis,
                    });
                self.record_word_choice(
                    observation,
                    &[],
                    std::slice::from_ref(&slot),
                    "live_edge_cut_pending",
                    false,
                );
            }
        }
        if deferred {
            let candidate = words
                .iter()
                .map(|pin| pin.text.as_str())
                .collect::<Vec<_>>()
                .join(" ");
            self.retain_slot_alternative(
                observation,
                &candidate,
                Vec::new(),
                "live_edge_cut_pending",
            );
        }
        closed
    }

    /// Clear deferred evidence only after a complete-window word actually
    /// reached the ledger. Merely receiving or rejecting a later window cannot
    /// erase the outstanding speech.
    pub(super) fn settle_closed_edge_words(&mut self, owner: &OccurrenceIdentity) {
        let slots = self.slots_of(owner).unwrap_or(&[]);
        let mut settled = BTreeSet::new();
        let mut settled_targets = Vec::new();
        for (index, held) in self
            .word_adjudication
            .deferred_anchor_words
            .iter()
            .enumerate()
        {
            if held.owner != *owner {
                continue;
            }
            let no_speech = self.word_deletions.iter().any(|deletion| {
                let range = deletion.verdict.target();
                range.same_capture(owner)
                    && range.sample_start <= held.target.sample_start
                    && held.target.sample_end <= range.sample_end
            });
            let mut coverage = slots
                .iter()
                .filter(|slot| {
                    slot.observation != held.hypothesis.observation
                        && self.complete_word_slot(slot)
                        && self.word_anchor_identity(slot).is_some_and(|identity| {
                            identity.anchors.iter().any(|anchor| {
                                anchor.same_capture(owner)
                                    && anchor.sample_start < held.anchor.sample_end
                                    && held.anchor.sample_start < anchor.sample_end
                            })
                        })
                        && self
                            .complete_word_source(slot)
                            .and_then(|measured| {
                                self.decoded_word_windows.get(&measured.observation)
                            })
                            .is_some_and(|(start, end)| {
                                *start <= held.anchor.sample_start && held.anchor.sample_end <= *end
                            })
                })
                .filter_map(|slot| self.original_anchor_word_range(slot).cloned())
                .collect::<Vec<_>>();
            coverage.sort_by_key(|range| (range.sample_start, range.sample_end));
            let mut frontier = held.target.sample_start;
            for range in coverage {
                if range.sample_start > frontier {
                    break;
                }
                if range.sample_end > frontier {
                    frontier = range.sample_end;
                }
            }
            // This is complete source-PCM coverage, not lexical identity.
            // Merely touching a shared burst (e.g. the preceding "z") cannot
            // settle a later cut word or erase its pending recovery evidence.
            if no_speech || frontier >= held.target.sample_end {
                settled.insert(index);
                settled_targets.push(held.target.clone());
            }
        }
        let mut index = 0;
        self.word_adjudication.deferred_anchor_words.retain(|_| {
            let keep = !settled.contains(&index);
            index += 1;
            keep
        });
        if let Some(rejected) = self.rejected_word_pins.get_mut(owner) {
            rejected.retain(|pin| {
                !settled_targets.iter().any(|target| {
                    pin.sample_start == target.sample_start
                        && pin.sample_end == target.sample_end
                        && pin.producer == target.observation.producer
                        && pin.observation.generation <= target.observation.generation
                })
            });
            if rejected.is_empty() {
                self.rejected_word_pins.remove(owner);
            }
        }
    }

    pub(super) fn has_deferred_anchor_words(&self, owner: &OccurrenceIdentity) -> bool {
        self.word_adjudication
            .deferred_anchor_words
            .iter()
            .any(|held| &held.owner == owner)
    }

    /// One-word labels Apple or DT proposed for these slots: retained
    /// alternatives over any of them, and Apple hypotheses of the component.
    fn independent_labels<'a>(
        &'a self,
        targets: &[SlotTarget],
        component: &'a WordAdjudication,
    ) -> Vec<&'a str> {
        self.slot_alternatives
            .iter()
            .filter(|alternative| {
                matches!(
                    alternative.observation.producer,
                    ObservationProducer::Apple | ObservationProducer::AppleDictation
                ) && alternative
                    .sources
                    .iter()
                    .any(|source| targets.contains(&SlotTarget::from(source)))
            })
            .map(|alternative| alternative.candidate.as_str())
            .chain(
                component
                    .apple
                    .iter()
                    .filter_map(|hypothesis| hypothesis.original_text.as_deref()),
            )
            .filter(|label| label.split_whitespace().nth(1).is_none())
            .collect()
    }

    pub(crate) fn word_evidence_input(
        &self,
        observation: &ObservationIdentity,
    ) -> Option<&WordEvidenceInput> {
        self.word_adjudication
            .input
            .as_ref()
            .filter(|input| input.observation == *observation)
    }

    pub(crate) fn restore_word_evidence(&mut self, input: WordEvidenceInput) {
        self.word_adjudication.input = Some(input);
    }

    /// Material playback sources, excluding a split child's retired siblings.
    fn word_source_ranges(&self, sources: &[WordSlot]) -> Vec<OccurrenceIdentity> {
        let mut ranges = Vec::new();
        for source in sources {
            for range in self.slot_source_ranges(source) {
                if !ranges.contains(&range) {
                    ranges.push(range);
                }
            }
        }
        ranges.sort();
        ranges
    }

    fn provisional_apple_revision(
        &self,
        observation: &ObservationIdentity,
        sources: &[WordSlot],
    ) -> bool {
        observation.producer == ObservationProducer::Apple
            && !sources.is_empty()
            && sources
                .iter()
                .all(|source| source.producer == ObservationProducer::Apple)
            && self.word_evidence_input(observation).is_some_and(|input| {
                sources.iter().all(|source| {
                    input.words.iter().any(|pin| {
                        pin.sample_start == source.sample_start
                            && pin.sample_end == source.sample_end
                    })
                })
            })
            && !self.word_adjudication.components.iter().any(|component| {
                component.targets.iter().any(|target| {
                    sources
                        .iter()
                        .any(|source| SlotTarget::from(source) == *target)
                }) && !component.whisper.is_empty()
            })
    }

    pub(super) fn asr_source_scope_complete(
        &self,
        observation: &ObservationIdentity,
        sources: &[WordSlot],
    ) -> bool {
        if observation.producer == ObservationProducer::ManualHuman
            || sources.iter().all(|source| self.coarse_word_source(source))
            || self.provisional_apple_revision(observation, sources)
        {
            return true;
        }
        let decode = self
            .decoded_word_windows
            .get(observation)
            .copied()
            .or_else(|| {
                let input = self.word_evidence_input(observation)?;
                let decode = input.words.first()?.decode?;
                input
                    .words
                    .iter()
                    .all(|pin| pin.decode == Some(decode))
                    .then_some(decode)
            });
        let Some((start, end)) = decode else {
            return false;
        };
        start < end
            && self.word_source_ranges(sources).iter().all(|range| {
                range.same_capture(&observation.occurrence)
                    && start <= range.sample_start
                    && range.sample_end <= end
            })
    }

    fn hypothesis(
        &self,
        observation: &ObservationIdentity,
        sources: &[WordSlot],
        outputs: &[WordSlot],
    ) -> WordHypothesis {
        let input = self.word_evidence_input(observation);
        let pins = outputs
            .iter()
            .map(|output| {
                self.word_anchor_source(output)
                    .map(|(pin, position)| {
                        let decode = pin.decode_sample_start.zip(pin.decode_sample_end);
                        // Anchor normalization retains the rewritten surface.
                        // Recover its raw spelling only from this observation's
                        // unique original pin, with unchanged PCM and decode.
                        let staged_original = input
                            .filter(|_| output.observation == *observation)
                            .and_then(|input| {
                                let mut matching = input.words.iter().filter(|source| {
                                    source.sample_start == pin.sample_start
                                        && source.sample_end == pin.sample_end
                                        && source.decode == decode
                                        && source.surface == pin.text
                                });
                                let source = matching.next()?;
                                matching.next().is_none().then_some(source)
                            })
                            .and_then(|source| source.original_text.as_deref())
                            .filter(|raw| {
                                raw.split_whitespace().count()
                                    == pin.text.split_whitespace().count()
                            })
                            .and_then(|raw| raw.split_whitespace().nth(position))
                            .map(str::to_owned);
                        SourceWord {
                            lexical_position: Some(position),
                            sample_start: pin.sample_start,
                            sample_end: pin.sample_end,
                            original_text: staged_original.or_else(|| {
                                (!pin.surface_rewritten)
                                    .then(|| {
                                        pin.text.split_whitespace().nth(position).map(str::to_owned)
                                    })
                                    .flatten()
                            }),
                            surface: output.text.clone(),
                            confidence: output.confidence,
                            surface_rewritten: pin.surface_rewritten,
                            decode,
                        }
                    })
                    .or_else(|| {
                        input
                            .and_then(|input| {
                                input.words.iter().find(|pin| {
                                    pin.sample_start.max(observation.occurrence.sample_start)
                                        == output.sample_start
                                        && pin.sample_end.min(observation.occurrence.sample_end)
                                            == output.sample_end
                                })
                            })
                            .cloned()
                    })
                    .unwrap_or_else(|| SourceWord {
                        lexical_position: None,
                        sample_start: output.sample_start,
                        sample_end: output.sample_end,
                        original_text: (!output.surface_rewritten).then(|| output.text.clone()),
                        surface: output.text.clone(),
                        confidence: output.confidence,
                        surface_rewritten: output.surface_rewritten,
                        decode: self.decoded_word_windows.get(&output.observation).copied(),
                    })
            })
            .collect::<Vec<_>>();
        let decode = pins
            .first()
            .and_then(|pin| pin.decode)
            .filter(|decode| pins.iter().all(|pin| pin.decode == Some(*decode)));
        let ranges = self.word_source_ranges(sources);
        let start = ranges
            .iter()
            .map(|r| r.sample_start)
            .chain(pins.iter().map(|p| p.sample_start))
            .min()
            .unwrap_or(0);
        let end = ranges
            .iter()
            .map(|r| r.sample_end)
            .chain(pins.iter().map(|p| p.sample_end))
            .max()
            .unwrap_or(0);
        let measured = !pins.is_empty() && pins.iter().all(|pin| pin.sample_start < pin.sample_end);
        let timing = input.map_or("capture_word_pins", |input| input.timing.as_str());
        // Scope completeness and acoustic boundary quality are separate.
        // The existing geometry guards protect splits/contractions; q ranks
        // context without converting a capture-edge word into missing speech.
        let complete = measured
            && matches!(timing, "capture_word_pins" | "exact_sample_range")
            && decode.is_some_and(|(s, e)| s < e && s <= start && end <= e);
        let acoustic_boundaries_complete = complete
            && if input.is_none() && observation.producer == ObservationProducer::Whisper {
                // Historical Whisper pins were projected onto their owner.
                // Their original boundary verdict is indexed by that exact
                // projection and observation, before another decode replaces
                // fence energy. Missing evidence cannot borrow the new fence.
                outputs.iter().all(|output| {
                    self.complete_decoded_words
                        .get(&output.observation)
                        .is_some_and(|ranges| {
                            ranges.contains(&(output.sample_start, output.sample_end))
                        })
                })
            } else {
                // Fresh producer pins use this decode's measured fence,
                // including early Apple evidence before decode bounds are saved.
                decode.is_some_and(|(s, e)| {
                    pins.iter().all(|pin| {
                        (if observation.producer == ObservationProducer::Whisper {
                            self.decode_word_onset_complete(
                                &observation.occurrence,
                                s,
                                e,
                                pin.sample_start,
                            )
                        } else {
                            s < pin.sample_start
                        }) && !self.decode_word_fence_incomplete(
                            &observation.occurrence,
                            s,
                            e,
                            pin.sample_start,
                            pin.sample_end,
                        )
                    })
                })
            };
        WordHypothesis {
            producer_request: input.and_then(|input| input.producer_request.clone()),
            observation: observation.clone(),
            original_text: pins
                .iter()
                .map(|pin| pin.original_text.clone())
                .collect::<Option<Vec<_>>>()
                .map(|words| words.join(" ")),
            surface: compose_label(outputs),
            pins,
            targets: sources.iter().map(SlotTarget::from).collect(),
            decode,
            backend: input.and_then(|input| input.backend.clone()),
            finality: input.map_or_else(|| "unknown".into(), |input| input.finality.clone()),
            timing: input.map_or_else(|| "capture_word_pins".into(), |input| input.timing.clone()),
            complete,
            acoustic_boundaries_complete,
            publication_context_only: false,
            q: decode.map_or(0, |decode| context_quality(start, end, decode)),
        }
    }

    pub(super) fn record_word_choice(
        &mut self,
        observation: &ObservationIdentity,
        sources: &[WordSlot],
        outputs: &[WordSlot],
        reason: &str,
        accepted: bool,
    ) {
        let targets = sources.iter().map(SlotTarget::from).collect::<Vec<_>>();
        let support = self
            .word_adjudication
            .components
            .iter()
            .find(|c| c.targets == targets)
            .map_or_else(Vec::new, WordAdjudication::support);
        self.word_adjudication.choices.push(WordChoiceReceipt {
            policy: WORD_POLICY.into(),
            observation: observation.clone(),
            targets,
            source_ranges: self.word_source_ranges(sources),
            candidate: self.hypothesis(observation, sources, outputs),
            support,
            selected_label: if accepted {
                compose_label(outputs)
            } else {
                compose_label(sources)
            },
            reason: reason.into(),
            accepted,
            lexical_resolved: false,
        });
    }

    /// Revision proofs for open owners. Closed-owner proofs live in the disk
    /// trail, while their selected hypothesis lives in the immutable seal.
    pub fn word_choices(&self) -> &[WordChoiceReceipt] {
        &self.word_adjudication.choices
    }

    /// Bind commit authority to the latest lexical decision for this exact
    /// physical target and proposal. An older acceptance cannot defeat a
    /// later refusal, and an accepted word cannot authorize its neighbours.
    pub(super) fn resolved_independent_word_operation(
        &self,
        operation: &SlotOperationReceipt,
    ) -> bool {
        let ([source], [output]) = (operation.sources.as_slice(), operation.outputs.as_slice())
        else {
            return false;
        };
        if operation.kind != SlotOperationKind::Correct
            || operation.observation.producer != ObservationProducer::AppleDictation
            || source.producer != ObservationProducer::Whisper
            || source.observation.occurrence != operation.observation.occurrence
            || self.coarse_word_source(source)
            || output.producer != ObservationProducer::AppleDictation
            || output.observation != operation.observation
            || source.sample_start != output.sample_start
            || source.sample_end != output.sample_end
        {
            return false;
        }
        let target = SlotTarget::from(source);
        self.word_adjudication
            .choices
            .iter()
            .rev()
            .find(|choice| {
                choice.observation == operation.observation
                    && choice.targets.as_slice() == std::slice::from_ref(&target)
            })
            .is_some_and(|choice| {
                choice.accepted
                    && choice.lexical_resolved
                    && choice.candidate.complete
                    && choice.candidate.acoustic_boundaries_complete
                    && choice.candidate.original_text.is_some()
                    && choice.candidate.pins.len() == 1
                    && choice.candidate.observation == operation.observation
                    && choice.candidate.targets.as_slice() == std::slice::from_ref(&target)
                    && choice.candidate.surface == output.text
                    && choice.selected_label == output.text
            })
    }

    fn component_for_sources(
        &self,
        owner: &OccurrenceIdentity,
        sources: &[WordSlot],
    ) -> WordAdjudication {
        let targets = sources.iter().map(SlotTarget::from).collect::<Vec<_>>();
        let members = self
            .word_adjudication
            .components
            .iter()
            .filter(|c| {
                c.owner == *owner && c.targets.iter().all(|target| targets.contains(target))
            })
            .collect::<Vec<_>>();
        let mut incumbent = self.hypothesis(&sources[0].observation, sources, sources);
        if sources
            .iter()
            .any(|source| source.observation != sources[0].observation)
        {
            incumbent.original_text = None;
            incumbent.complete = false;
            incumbent.acoustic_boundaries_complete = false;
        }
        let mut component = WordAdjudication {
            owner: owner.clone(),
            targets: targets.clone(),
            incumbent,
            apple: Vec::new(),
            whisper: Vec::new(),
            seen_decodes: members
                .iter()
                .flat_map(|member| member.seen_decodes.iter().copied())
                .collect(),
            conflict: members.iter().any(|c| c.conflict),
            attempted: members.iter().any(|c| c.attempted),
            fresh_attempted: members.iter().any(|c| c.fresh_attempted),
            trial: None,
            last_trial: members.iter().find_map(|c| c.last_trial.clone()),
        };
        // A partial member is not a complete group hypothesis. Assemble only
        // witnesses whose same producer pass accounts for every named target.
        let mut groups: Vec<(WordHypothesis, Vec<SlotTarget>)> = Vec::new();
        for member in members {
            for hypothesis in member.support() {
                let group = groups.iter_mut().find(|(h, _)| {
                    h.family() == hypothesis.family()
                        && h.backend == hypothesis.backend
                        && h.observation
                            .occurrence
                            .same_capture(&hypothesis.observation.occurrence)
                        && if h.family() == ObservationProducer::Whisper {
                            h.decode.is_some()
                                && h.decode == hypothesis.decode
                                && match (&h.producer_request, &hypothesis.producer_request) {
                                    (Some(a), Some(b)) => a == b,
                                    (None, None) => {
                                        h.observation.request == hypothesis.observation.request
                                            && h.observation.generation
                                                == hypothesis.observation.generation
                                    }
                                    _ => false,
                                }
                        } else {
                            h.observation.request == hypothesis.observation.request
                                && h.observation.generation == hypothesis.observation.generation
                        }
                });
                if let Some((group, covered)) = group {
                    group.complete &= hypothesis.complete;
                    group.acoustic_boundaries_complete &= hypothesis.acoustic_boundaries_complete;
                    group.publication_context_only |= hypothesis.publication_context_only;
                    for pin in hypothesis.pins {
                        if !group.pins.contains(&pin) {
                            group.pins.push(pin);
                        }
                    }
                    for target in &member.targets {
                        if !covered.contains(target) {
                            covered.push(target.clone());
                        }
                    }
                } else {
                    groups.push((hypothesis, member.targets.clone()));
                }
            }
        }
        let ranges = self.word_source_ranges(sources);
        for (mut hypothesis, covered) in groups {
            if !targets.iter().all(|target| covered.contains(target)) {
                continue;
            }
            hypothesis
                .pins
                .sort_by_key(|pin| (pin.sample_start, pin.sample_end, pin.lexical_position));
            // support() can retain an incumbent and another alternative from
            // the same frame. They are alternative labels/partitions, not
            // additional physical words in one recognition. Exact duplicate
            // pins were removed above; remaining overlaps cannot certify a
            // complete group, even if their member targets cover this scope.
            if hypothesis.pins.windows(2).any(|pair| {
                pair[0].sample_end > pair[1].sample_start
                    && !(pair[0].sample_start == pair[1].sample_start
                        && pair[0].sample_end == pair[1].sample_end
                        && pair[0]
                            .lexical_position
                            .zip(pair[1].lexical_position)
                            .is_some_and(|(left, right)| left < right))
            }) {
                continue;
            }
            hypothesis.original_text = hypothesis
                .pins
                .iter()
                .map(|pin| pin.original_text.clone())
                .collect::<Option<Vec<_>>>()
                .map(|words| words.join(" "));
            hypothesis.surface = hypothesis
                .pins
                .iter()
                .map(|pin| pin.surface.as_str())
                .collect::<Vec<_>>()
                .join(" ");
            hypothesis.targets = targets.clone();
            let start = ranges
                .iter()
                .map(|range| range.sample_start)
                .chain(hypothesis.pins.iter().map(|pin| pin.sample_start))
                .min()
                .unwrap_or(0);
            let end = ranges
                .iter()
                .map(|range| range.sample_end)
                .chain(hypothesis.pins.iter().map(|pin| pin.sample_end))
                .max()
                .unwrap_or(0);
            hypothesis.complete = hypothesis.complete
                && hypothesis
                    .decode
                    .is_some_and(|(s, e)| s <= start && end <= e);
            hypothesis.acoustic_boundaries_complete &= hypothesis.complete;
            hypothesis.q = hypothesis
                .decode
                .map_or(0, |decode| context_quality(start, end, decode));
            component.observe(hypothesis);
        }
        if component.apple.is_empty()
            && component.whisper.is_empty()
            && component.incumbent.original_text.is_some()
        {
            component.observe(component.incumbent.clone());
        }
        component
    }

    /// Project one retained witness onto a settled physical word. Ambiguous
    /// partitions remain incomplete frame markers, so they cannot vote but
    /// reissuing that decode still cannot count as independent evidence.
    fn project_word_hypothesis(
        &self,
        hypothesis: &WordHypothesis,
        sources: &[WordSlot],
        index: usize,
    ) -> WordHypothesis {
        let source = &sources[index];
        let mut projected = hypothesis.clone();
        projected.targets = vec![SlotTarget::from(source)];
        // Targets are explicit ordered acoustic identities established at
        // admission. Project their witness by that binding, not by comparing
        // normalized coordinates to an original model timestamp.
        let pin = (hypothesis.pins.len() == hypothesis.targets.len())
            .then(|| {
                hypothesis
                    .targets
                    .iter()
                    .position(|target| target == &SlotTarget::from(source))
            })
            .flatten()
            .and_then(|position| hypothesis.pins.get(position));
        let Some(pin) = pin else {
            projected.pins.clear();
            projected.original_text = None;
            projected.surface.clear();
            projected.complete = false;
            projected.acoustic_boundaries_complete = false;
            projected.q = 0;
            return projected;
        };
        let ranges = self.word_source_ranges(std::slice::from_ref(source));
        let start = ranges
            .iter()
            .map(|range| range.sample_start)
            .chain(std::iter::once(pin.sample_start))
            .min()
            .unwrap_or(pin.sample_start);
        let end = ranges
            .iter()
            .map(|range| range.sample_end)
            .chain(std::iter::once(pin.sample_end))
            .max()
            .unwrap_or(pin.sample_end);
        projected.pins = vec![pin.clone()];
        projected.original_text = pin.original_text.clone();
        projected.surface = pin.surface.clone();
        projected.complete &= hypothesis
            .decode
            .is_some_and(|(s, e)| s < e && s <= start && end <= e);
        projected.acoustic_boundaries_complete &= projected.complete;
        projected.q = hypothesis
            .decode
            .map_or(0, |decode| context_quality(start, end, decode));
        projected
    }

    /// Separating a settled group changes only adjudication metadata. Keep
    /// every word's frame identity and budgets before a narrower observation
    /// can replace one target and retire the former group.
    fn split_settled_word_components(
        &mut self,
        owner: &OccurrenceIdentity,
        targets: &[SlotTarget],
    ) -> Result<(), &'static str> {
        let current = self.slots_of(owner).unwrap_or(&[]);
        let mut splits = Vec::new();
        let mut count = self.word_adjudication.components.len();
        for (index, component) in self.word_adjudication.components.iter().enumerate() {
            if component.owner != *owner
                || component.conflict
                || component.trial.is_some()
                || !component
                    .targets
                    .iter()
                    .any(|target| targets.contains(target))
                || component
                    .targets
                    .iter()
                    .all(|target| targets.contains(target))
            {
                continue;
            }
            if self
                .word_adjudication
                .components
                .iter()
                .enumerate()
                .any(|(other, member)| {
                    other != index
                        && member.owner == *owner
                        && member
                            .targets
                            .iter()
                            .any(|target| component.targets.contains(target))
                })
            {
                return Err("overlapping_adjudication_scope");
            }
            let sources = current
                .iter()
                .filter(|source| component.targets.contains(&SlotTarget::from(*source)))
                .cloned()
                .collect::<Vec<_>>();
            if sources.len() != component.targets.len()
                || sources.iter().any(|source| self.coarse_word_source(source))
            {
                return Err("partial_adjudication_scope");
            }
            count = count.saturating_sub(1).saturating_add(sources.len());
            if count > MAX_OPEN_COMPONENTS {
                return Err("evidence_capacity");
            }
            let words = sources
                .iter()
                .enumerate()
                .map(|(word, source)| {
                    let mut separated = component.clone();
                    separated.targets = vec![SlotTarget::from(source)];
                    separated.incumbent =
                        self.project_word_hypothesis(&component.incumbent, &sources, word);
                    // Selected surface remains the current committed word,
                    // even when an older witness cannot be projected safely.
                    separated.incumbent.surface = source.text.clone();
                    separated.apple = component
                        .apple
                        .iter()
                        .map(|h| self.project_word_hypothesis(h, &sources, word))
                        .collect();
                    separated.whisper = component
                        .whisper
                        .iter()
                        .map(|h| self.project_word_hypothesis(h, &sources, word))
                        .collect();
                    separated
                })
                .collect::<Vec<_>>();
            splits.push((index, words));
        }
        // All preparations and capacity checks succeeded. No refused partial
        // preparation may leave half of a group separated.
        for (index, words) in splits.into_iter().rev() {
            self.word_adjudication.components.remove(index);
            self.word_adjudication.components.extend(words);
        }
        Ok(())
    }

    /// Returns None for non-Apple/Whisper authority domains. A lexical refusal
    /// never creates missing-speech debt; geometry is checked separately.
    pub(super) fn adjudicate_word_sources(
        &mut self,
        observation: &ObservationIdentity,
        sources: &[WordSlot],
        outputs: &[WordSlot],
    ) -> Option<bool> {
        if let Some(trial) = self
            .word_evidence_input(observation)
            .and_then(|input| input.trial.as_ref())
            && trial.targets != sources.iter().map(SlotTarget::from).collect::<Vec<_>>()
        {
            self.record_word_choice(
                observation,
                sources,
                outputs,
                "trial_target_mismatch",
                false,
            );
            return Some(false);
        }
        let all_coarse = sources.iter().all(|source| self.coarse_word_source(source));
        // Once a Whisper word has entered the document, another overlapping
        // decode may supply context but cannot rewrite that physical word.
        // Coarse provisional slots still need their first word refinement.
        if self.published_whisper_sources_protected(observation, sources) {
            self.record_word_choice(
                observation,
                sources,
                outputs,
                "published_whisper_word",
                false,
            );
            return Some(false);
        }
        let held_label = compose_label(sources);
        let candidate_label = compose_label(outputs);
        let coarse_witness = observation.producer == ObservationProducer::AppleDictation
            && sources.len() == 1
            && outputs.len() == 1
            && all_coarse
            && sources[0].producer == ObservationProducer::Whisper
            && matches!(
                &sources[0].witness,
                SlotWitness::Unwitnessed | SlotWitness::Absent { .. }
            )
            && sources[0].sample_start == outputs[0].sample_start
            && sources[0].sample_end == outputs[0].sample_end
            && self.word_evidence_input(observation).is_some_and(|input| {
                input.words.len() == 1
                    && input.words[0].decode.is_some_and(|(start, end)| {
                        start < input.words[0].sample_start
                            && input.words[0].sample_end < end
                            && start <= sources[0].sample_start
                            && sources[0].sample_end <= end
                    })
            })
            && self.speech_evidence.as_ref().is_some_and(|speech| {
                speech.is_observed()
                    && speech.identity().matches(
                        &observation.occurrence.session,
                        observation.occurrence.capture_epoch,
                    )
                    && speech.producer()
                        == super::super::streaming::silero_fusion::SILERO_BOUNDARIES_PRODUCER
                    && speech.ranges().iter().any(|range| {
                        range.sample_start < outputs[0].sample_end
                            && outputs[0].sample_start < range.sample_end
                    })
            });
        let negation_disagrees = if all_coarse {
            coarse_polarity_disagrees(&held_label, &candidate_label)
        } else {
            negation_contexts(&held_label) != negation_contexts(&candidate_label)
        };
        if sources.is_empty()
            || (all_coarse && !negation_disagrees && !coarse_witness)
            || !sources
                .iter()
                .all(|source| acoustic_pair(source.producer, observation.producer))
        {
            return None;
        }
        let targets = sources.iter().map(SlotTarget::from).collect::<Vec<_>>();
        if self
            .unresolved_word_target_groups(&observation.occurrence)
            .iter()
            .any(|group| {
                group.iter().any(|target| targets.contains(target))
                    && !group.iter().all(|target| targets.contains(target))
            })
        {
            self.record_word_choice(
                observation,
                sources,
                outputs,
                "partial_adjudication_scope",
                false,
            );
            return Some(false);
        }
        if let Err(reason) = self.split_settled_word_components(&observation.occurrence, &targets) {
            self.record_word_choice(observation, sources, outputs, reason, false);
            return Some(false);
        }
        let provisional_apple = self.provisional_apple_revision(observation, sources);
        let candidate = self.hypothesis(observation, sources, outputs);
        let complete = self.asr_source_scope_complete(observation, sources)
            && (candidate.complete || coarse_witness);
        // The independent witness contests a resolved physical partition,
        // not a spelling-nearest token or a provider rank. Its full original
        // decode and measured speech anchors must cover every target.
        let independent_witness_geometry = self.independent_dt_partition_debt(observation, sources, outputs).is_some()
            || coarse_witness || (observation.producer == ObservationProducer::AppleDictation
            && complete
            && candidate.acoustic_boundaries_complete
            && sources.len() == outputs.len()
            && sources.iter().zip(outputs).all(|(source, output)| {
                source.producer == ObservationProducer::Whisper
                    && matches!(&source.witness, SlotWitness::Unwitnessed | SlotWitness::Absent { .. })
                    && self.word_anchor_identity(source).is_some()
                    && self.word_anchor_identity(output).is_some()
                    && self.same_anchored_word(source, output)
                    && self.speech_evidence.as_ref().is_some_and(|speech| {
                        speech.is_observed()
                            && speech.producer() == super::super::streaming::silero_fusion::SILERO_BOUNDARIES_PRODUCER
                            && speech.ranges().iter().any(|range| {
                                range.sample_start < source.sample_end && source.sample_start < range.sample_end
                                    && range.sample_start < output.sample_end && output.sample_start < range.sample_end
                            })
                    })
            }));
        let existing = self
            .word_adjudication
            .components
            .iter()
            .position(|c| c.targets == targets);
        let mut component = if let Some(index) = existing {
            self.word_adjudication.components.remove(index)
        } else {
            if self.word_adjudication.components.len() >= MAX_OPEN_COMPONENTS {
                self.record_word_choice(observation, sources, outputs, "evidence_capacity", false);
                return Some(false);
            }
            let component = self.component_for_sources(&observation.occurrence, sources);
            self.word_adjudication.components.retain(|c| {
                c.owner != observation.occurrence
                    || !c.targets.iter().all(|target| targets.contains(target))
            });
            component
        };
        // A rejected older Apple callback cannot revise the provisional
        // label or reopen a conflict against fresher retained evidence.
        if candidate.family() == ObservationProducer::Apple
            && component.apple.last().is_some_and(|prior| {
                prior.observation.producer == candidate.observation.producer
                    && prior.observation.generation >= candidate.observation.generation
            })
        {
            self.word_adjudication.components.push(component);
            self.record_word_choice(
                observation,
                sources,
                outputs,
                "stale_apple_generation",
                false,
            );
            return Some(false);
        }
        let trial = self
            .word_evidence_input(observation)
            .and_then(|input| input.trial.as_ref());
        let trial_matches = trial.is_some_and(|trial| {
            component.trial.as_ref() == Some(trial) && trial.targets == targets
        });
        let prior_support = component
            .support()
            .into_iter()
            .filter(|hypothesis| !hypothesis.publication_context_only)
            .collect::<Vec<_>>();
        // The incumbent can outlive the three retained Whisper alternatives.
        // Replaying its frame does not become fresh when that history rolls.
        let repeated_decode = candidate.family() == ObservationProducer::Whisper
            && component.has_decode(&candidate.observation.occurrence, candidate.decode);
        let fresh = component.observe(candidate.clone()) && !repeated_decode;
        let provisional_apple = provisional_apple && fresh;
        let repeated_label = label_equal(&candidate.surface, &compose_label(sources));
        let raw = candidate.original_text.as_deref();
        let apple_hypothesis = component.apple.last();
        let apple = apple_hypothesis.and_then(|h| h.original_text.as_deref());
        let observed_support = component.support();
        let whisper_witnesses = observed_support
            .iter()
            .filter(|h| {
                h.family() == ObservationProducer::Whisper
                    && h.complete
                    && h.acoustic_boundaries_complete
                    && h.original_text.is_some()
                    && h.original_text
                        .as_deref()
                        .zip(raw)
                        .is_some_and(|(a, b)| label_equal(a, b))
            })
            .collect::<Vec<_>>();
        let whisper_support = whisper_witnesses
            .iter()
            .filter(|hypothesis| !hypothesis.publication_context_only)
            .map(|hypothesis| hypothesis.decode)
            .collect::<BTreeSet<_>>()
            .len();
        let incumbent_whisper_support = observed_support
            .iter()
            .filter(|hypothesis| {
                hypothesis.family() == ObservationProducer::Whisper
                    && hypothesis.complete
                    && hypothesis.acoustic_boundaries_complete
                    && hypothesis.targets == targets
                    && hypothesis
                        .original_text
                        .as_deref()
                        .is_some_and(|raw| label_equal(raw, &held_label))
            })
            .filter_map(|hypothesis| hypothesis.decode)
            .collect::<BTreeSet<_>>()
            .len();
        let lone_dt_against_consensus = observation.producer == ObservationProducer::AppleDictation
            && sources.len() == 1
            && outputs.len() == 1
            && !all_coarse
            && !repeated_label
            && incumbent_whisper_support >= 2
            && whisper_witnesses.is_empty();
        let independent_witness = independent_witness_geometry && !lone_dt_against_consensus;
        // A label without complete source scope and acoustic boundaries is
        // still retained evidence, but cannot permanently block two complete
        // independent decoder frames. Negation disputes keep their existing
        // cross-source requirement even when Apple's timing is incomplete.
        let apple_veto = apple_hypothesis.is_some_and(|h| {
            h.original_text
                .as_deref()
                .zip(raw)
                .is_some_and(|(a, b)| !label_equal(a, b))
                && ((h.complete && h.acoustic_boundaries_complete) || negation_disagrees)
        });
        let agreement = raw.is_some()
            && ((apple.zip(raw).is_some_and(|(a, b)| label_equal(a, b)) && whisper_support > 0)
                || (whisper_support >= 2 && !apple_veto));
        let confirmed_trial = trial_matches
            && fresh
            && complete
            && candidate.acoustic_boundaries_complete
            && raw.is_some()
            && prior_support.iter().any(|h| {
                // A new request for the same PCM cannot corroborate itself,
                // including an incumbent no longer in the rolling history.
                ((h.family() == ObservationProducer::Whisper
                    && h.complete
                    && h.acoustic_boundaries_complete
                    && h.decode.is_some()
                    && h.decode != candidate.decode)
                    || (h.family() == ObservationProducer::Apple
                        && component.apple.last() == Some(h)))
                    && h.original_text
                        .as_deref()
                        .zip(raw)
                        .is_some_and(|(a, b)| label_equal(a, b))
            });
        let raw_disagrees = raw
            .zip(component.incumbent.original_text.as_deref())
            .is_some_and(|(a, b)| !label_equal(a, b));
        // Apple remains provisional until the unique owning Whisper window
        // returns. A complete bijection preserves every physical word while
        // allowing this first publication to supply the Whisper labels.
        let same_covered_word = |source: &WordSlot, output: &WordSlot| {
            output.sample_start <= source.sample_start
                && source.sample_end <= output.sample_end
                && self.same_anchored_word(source, output)
        };
        let owned_apple_word = fresh
            && complete
            && candidate.acoustic_boundaries_complete
            && observation.producer == ObservationProducer::Whisper
            && !sources.is_empty()
            && sources.len() == outputs.len()
            && candidate.pins.len() == outputs.len()
            && !negation_disagrees
            && sources.iter().all(|source| {
                source.producer == ObservationProducer::Apple
                    && !self.coarse_word_source(source)
                    && self.word_anchor_identity(source).is_some()
                    && outputs
                        .iter()
                        .filter(|output| same_covered_word(source, output))
                        .count()
                        == 1
            })
            && outputs.iter().all(|output| {
                output.producer == ObservationProducer::Whisper
                    && output.observation == *observation
                    && self.word_anchor_identity(output).is_some()
                    && sources
                        .iter()
                        .filter(|source| same_covered_word(source, output))
                        .count()
                        == 1
            })
            && candidate.pins.iter().all(|pin| {
                self.authenticated_publication_word(observation, pin)
                    .is_some()
            });
        let geometry_preserves_complete_source = candidate.acoustic_boundaries_complete
            || !sources.iter().any(|source| self.complete_word_slot(source));
        // Publication band: a Whisper recognition from the edge of its decode
        // window may inform a dispute, never overwrite a disagreeing
        // incumbent through plain stream agreement. The decoder completes
        // clipped phonemes into plausible non-words there ("56" take-over;
        // "obiecujący" → "odwzujący"), so label-changing agreement requires
        // the candidate's pin in the middle third of its window — or a banded
        // prior hypothesis that already proposed the same label. Two paths
        // stay ungated on purpose: first placement (at recording start there
        // is no earlier window to own those seconds), and a confirmed trial —
        // the trial is already the controlled escalation (retained acoustic
        // evidence, fresh PCM, a receipt) and is at times the only repair
        // when the banded window itself misread.
        let band_rights = candidate.family() != ObservationProducer::Whisper
            || !raw_disagrees
            || component.incumbent.original_text.is_none()
            || candidate.q >= BAND_RIGHTS_FLOOR
            || prior_support.iter().any(|h| {
                h.q >= BAND_RIGHTS_FLOOR
                    && h.original_text
                        .as_deref()
                        .zip(raw)
                        .is_some_and(|(a, b)| label_equal(a, b))
            });
        // A complete decode can supersede a label whose own PCM burst was
        // physically cut. This is not a higher context score winning a vote:
        // the capture anchor proves which original window omitted speech.
        let complete_fence_authority = fresh
            && complete
            && candidate.acoustic_boundaries_complete
            && raw.is_some()
            && !negation_disagrees
            && component.incumbent.decode.is_some_and(|(start, end)| {
                component.incumbent.pins.iter().any(|pin| {
                    !self.decode_word_onset_complete(
                        &observation.occurrence,
                        start,
                        end,
                        pin.sample_start,
                    ) || self.decode_word_fence_incomplete(
                        &observation.occurrence,
                        start,
                        end,
                        pin.sample_start,
                        pin.sample_end,
                    )
                })
            });
        // Window position: the symmetric half of `band_rights`. An incumbent
        // pinned below the rights floor of its own decode sits where the
        // decoder completes clipped phonemes into plausible words, but only
        // on the side its window cut: near the right fence the ending, near
        // the left fence the onset. A banded copy of the same word may
        // replace those letters, never the side that was heard in full, and
        // only when another engine already heard the banded spelling.
        // Position alone measured worse: over 15 corpus takes the banded
        // ending was wrong 3 times in 4 ("Ciekawie", "informacje", "chce").
        // Take d8d1da2a (2026-10-22): "obudziłem." at q 0.11 kept the slot
        // over "obudziła." at q 0.97, which Apple had heard 2.2 s earlier.
        // Clip02 fcf12e76 (2026-10-10): the right-edge "Gentamycyną."
        // (q 0.17) is right and the banded "kentamycyną." (q 1.0) is wrong in
        // the onset, so it stays.
        let window_position_authority = trial.is_none()
            && fresh
            && complete
            && candidate.family() == ObservationProducer::Whisper
            && candidate.acoustic_boundaries_complete
            && candidate.q >= BAND_RIGHTS_FLOOR
            && raw_disagrees
            && !negation_disagrees
            && !apple_veto
            && sources.len() == 1
            && outputs.len() == 1
            && component
                .incumbent
                .original_text
                .as_deref()
                .zip(raw)
                .zip(component.incumbent.decode)
                .zip(
                    component
                        .incumbent
                        .pins
                        .iter()
                        .map(|pin| pin.sample_start)
                        .min()
                        .zip(component.incumbent.pins.iter().map(|pin| pin.sample_end).max()),
                )
                .is_some_and(|(((held, heard), (left, right)), (start, end))| {
                    let right_fence = right.saturating_sub(end) < start.saturating_sub(left);
                    respelled_toward_fence(held, heard, right_fence)
                })
            && component.incumbent.family() == ObservationProducer::Whisper
            && component.incumbent.q < BAND_RIGHTS_FLOOR
            && component
                .incumbent
                .decode
                .is_some_and(|decode| candidate.decode != Some(decode))
            // One edge copy against one banded copy: a second complete frame
            // agreeing with the incumbent is lexical evidence, whatever its q.
            && !prior_support.iter().any(|h| {
                h.family() == ObservationProducer::Whisper
                    && h.complete
                    && h.decode != component.incumbent.decode
                    && h.original_text
                        .as_deref()
                        .zip(component.incumbent.original_text.as_deref())
                        .is_some_and(|(a, b)| label_equal(a, b))
            })
            && {
                let heard = self.independent_labels(&targets, &component);
                raw.is_some_and(|raw| heard.iter().any(|label| label_equal(label, raw)))
                    && !component
                        .incumbent
                        .original_text
                        .as_deref()
                        .is_some_and(|held| heard.iter().any(|label| label_equal(label, held)))
            };
        // A settled selection need not accept the proposed replacement.
        // Retaining consensus closes this question on the existing target.
        let lexical_resolved = lone_dt_against_consensus
            || independent_witness
            || owned_apple_word
            || complete_fence_authority
            || window_position_authority
            || provisional_apple
            || confirmed_trial
            || (trial.is_none()
                && complete
                && candidate.acoustic_boundaries_complete
                && agreement
                && fresh
                && band_rights);
        // Decode margin measures available context, not the truth of a label.
        // Even an exact 1:1 replacement needs lexical evidence. Partition
        // changes retain a distinct refusal for the addressed PCM component.
        let preserves_word_partition = sources.len() == 1
            && outputs.len() == 1
            && sources[0].sample_start == outputs[0].sample_start
            && sources[0].sample_end == outputs[0].sample_end;
        let (accepted, reason) = if provisional_apple {
            // A still-provisional Apple word may evolve on the same exact
            // pins. Once Whisper supplies evidence, normal adjudication owns it.
            (true, "apple_provisional_revision")
        } else if !complete {
            (false, "incomplete_source_scope")
        } else if lone_dt_against_consensus {
            (false, "whisper_consensus_retained")
        } else if independent_witness {
            (true, "independent_same_speech_range")
        } else if owned_apple_word {
            (true, "owned_whisper_apple_word")
        } else if complete_fence_authority {
            (true, "live_complete_fences")
        } else if window_position_authority {
            (true, "window_position")
        } else if !geometry_preserves_complete_source {
            (false, "incomplete_acoustic_boundary")
        } else if trial.is_some() {
            if confirmed_trial {
                (true, "trial_confirmed")
            } else {
                (false, "trial_unresolved")
            }
        } else if !band_rights {
            (false, "outside_publication_band")
        } else if negation_disagrees && !lexical_resolved {
            (false, "negation_requires_lexical_evidence")
        } else if repeated_label {
            // Corroborated timing can extend the same physical word. Keeping
            // its first, shorter pin would turn a later suffix into a new word.
            let same_geometry = sources.len() == outputs.len()
                && sources.iter().zip(outputs).all(|(old, new)| {
                    old.sample_start == new.sample_start && old.sample_end == new.sample_end
                });
            (
                (same_geometry && !component.conflict && raw.is_some() && !raw_disagrees)
                    || lexical_resolved,
                "same_label_evidence",
            )
        } else if lexical_resolved {
            (true, "source_agreement")
        } else if !preserves_word_partition {
            (false, "partition_requires_lexical_evidence")
        } else {
            (false, "lexical_disagreement")
        };
        let apple_disagrees = candidate.family() == ObservationProducer::Apple
            && raw.is_some()
            && !candidate
                .original_text
                .as_deref()
                .zip(component.incumbent.original_text.as_deref())
                .is_some_and(|(a, b)| label_equal(a, b))
            && component
                .support()
                .iter()
                .any(|h| h.family() == ObservationProducer::Whisper && h.complete);
        let held_whisper_disagrees = repeated_label
            && apple.is_some()
            && !apple.zip(raw).is_some_and(|(a, b)| label_equal(a, b))
            && candidate.family() == ObservationProducer::Whisper
            && complete;
        if (complete && (!repeated_label || raw_disagrees) && !lexical_resolved)
            || apple_disagrees
            || held_whisper_disagrees
        {
            component.conflict = true;
        }
        if lexical_resolved {
            component.conflict = false;
            component.attempted = false;
            // Keep the active trial until its completion receipt is recorded.
            if trial.is_none() {
                component.trial = None;
            }
        }
        let support = component.support();
        self.word_adjudication.components.push(component);
        self.word_adjudication.choices.push(WordChoiceReceipt {
            policy: WORD_POLICY.into(),
            observation: observation.clone(),
            targets,
            source_ranges: self.word_source_ranges(sources),
            candidate,
            support,
            selected_label: if accepted {
                compose_label(outputs)
            } else {
                compose_label(sources)
            },
            reason: reason.into(),
            accepted,
            lexical_resolved,
        });
        Some(accepted)
    }

    /// Called only after admission committed. Failed batches cannot advance targets.
    pub(super) fn remember_word_outputs(&mut self, observation: &ObservationIdentity) {
        let outputs = self
            .slots_of(&observation.occurrence)
            .unwrap_or(&[])
            .to_vec();
        let operations = self
            .slot_operations
            .iter()
            .filter(|op| op.observation == *observation)
            .cloned()
            .collect::<Vec<_>>();
        for op in operations {
            if op.outputs.is_empty() {
                continue;
            }
            let targets = op.sources.iter().map(SlotTarget::from).collect::<Vec<_>>();
            if let Some(index) = self
                .word_adjudication
                .components
                .iter()
                .position(|c| c.targets == targets)
            {
                let hypothesis = self.hypothesis(observation, &op.outputs, &op.outputs);
                let component = &mut self.word_adjudication.components[index];
                let next_targets = op.outputs.iter().map(SlotTarget::from).collect::<Vec<_>>();
                // An admitted one-to-one correction advances the target binding
                // of every retained witness, not its original PCM or text.
                // Otherwise a later group split silently loses earlier evidence
                // because its targets still name the retired generation.
                if targets.len() == next_targets.len() {
                    for witness in component.apple.iter_mut().chain(&mut component.whisper) {
                        for target in &mut witness.targets {
                            if let Some(position) = targets.iter().position(|old| old == target) {
                                *target = next_targets[position].clone();
                            }
                        }
                    }
                }
                component.targets = next_targets;
                component.incumbent = hypothesis;
            }
        }
        self.word_adjudication.components.retain(|component| {
            component.owner != observation.occurrence
                || component.targets.iter().all(|target| {
                    outputs
                        .iter()
                        .any(|output| SlotTarget::from(output) == *target)
                })
        });
        for output in outputs
            .iter()
            .filter(|output| output.observation == *observation)
        {
            let target = SlotTarget::from(output);
            if !matches!(
                output.producer,
                ObservationProducer::Apple | ObservationProducer::Whisper
            ) || self
                .word_adjudication
                .components
                .iter()
                .any(|c| c.targets.contains(&target))
                || self.word_adjudication.components.len() >= MAX_OPEN_COMPONENTS
            {
                continue;
            }
            let hypothesis = self.hypothesis(
                observation,
                std::slice::from_ref(output),
                std::slice::from_ref(output),
            );
            let mut component = WordAdjudication {
                owner: observation.occurrence.clone(),
                targets: vec![target],
                incumbent: hypothesis.clone(),
                apple: Vec::new(),
                whisper: Vec::new(),
                seen_decodes: BTreeSet::new(),
                conflict: false,
                attempted: false,
                fresh_attempted: false,
                trial: None,
                last_trial: None,
            };
            component.observe(hypothesis);
            self.word_adjudication.components.push(component);
        }
    }

    /// An unresolved question keeps its physical scope, with or without a trial.
    /// Later ordinary evidence must answer the same group before its witnesses
    /// or spent budgets can be replaced by narrower components.
    pub(super) fn unresolved_word_target_groups(
        &self,
        owner: &OccurrenceIdentity,
    ) -> Vec<Vec<SlotTarget>> {
        self.word_adjudication
            .components
            .iter()
            .filter(|component| {
                component.owner == *owner
                    && (component.conflict || component.trial.is_some())
                    && component.targets.len() > 1
            })
            .map(|component| component.targets.clone())
            .collect()
    }

    /// A historical pin can straddle the current boundary with a neighbour.
    /// Reserve both physical targets before decoding instead of rejecting the
    /// returned partition as an attempt to rewrite unreserved context. This is
    /// one expansion from the disputed lineage, never a recursive owner sweep.
    fn word_trial_sources(&self, index: usize, fresh_decode: bool) -> Option<Vec<WordSlot>> {
        let component = self.word_adjudication.components.get(index)?;
        let current = self.slots_of(&component.owner)?;
        let held = current
            .iter()
            .filter(|slot| component.targets.contains(&SlotTarget::from(*slot)))
            .cloned()
            .collect::<Vec<_>>();
        if held.is_empty() || held.len() != component.targets.len() {
            return None;
        }
        let ranges = self.word_source_ranges(&held);
        if ranges.is_empty() {
            return None;
        }
        let sources = current
            .iter()
            .filter(|slot| {
                component.targets.contains(&SlotTarget::from(*slot))
                    || ranges.iter().any(|range| {
                        range.same_capture(&slot.observation.occurrence)
                            && range.sample_start < slot.sample_end
                            && slot.sample_start < range.sample_end
                    })
            })
            .cloned()
            .collect::<Vec<_>>();
        // An unmeasured phrase or manual word cannot become a neighbour target
        // merely because its label occupies a broad interval.
        if sources.iter().any(|slot| {
            !component.targets.contains(&SlotTarget::from(slot))
                && (self.coarse_word_source(slot)
                    || !matches!(
                        slot.producer,
                        ObservationProducer::Apple | ObservationProducer::Whisper
                    ))
        }) {
            return None;
        }
        let targets = sources.iter().map(SlotTarget::from).collect::<Vec<_>>();
        // Grouping cannot steal an active trial, split another component or
        // reset a neighbour's already-spent shared/fresh trial budget.
        if self.word_adjudication.components.iter().any(|member| {
            member.owner == component.owner
                && member.targets.iter().any(|target| targets.contains(target))
                && (member
                    .targets
                    .iter()
                    .any(|target| !targets.contains(target))
                    || member.trial.is_some()
                    || if fresh_decode {
                        member.fresh_attempted
                    } else {
                        member.attempted
                    })
        }) {
            return None;
        }
        Some(sources)
    }

    /// Only adjudication metadata is grouped. No slot, PCM identity or label
    /// changes until the returned evidence passes ordinary admission.
    fn group_word_trial_component(&mut self, index: usize, sources: &[WordSlot]) -> usize {
        let component = &self.word_adjudication.components[index];
        let targets = sources.iter().map(SlotTarget::from).collect::<Vec<_>>();
        if component.targets == targets {
            return index;
        }
        let owner = component.owner.clone();
        let grouped = self.component_for_sources(&owner, sources);
        self.word_adjudication.components.retain(|member| {
            member.owner != owner || !member.targets.iter().any(|target| targets.contains(target))
        });
        self.word_adjudication.components.push(grouped);
        self.word_adjudication.components.len() - 1
    }

    /// Owners holding a conflict no trial has attempted: the only owners for
    /// which [`Self::close_word_adjudication_horizon`] can do any work. One
    /// pass over the components lets a horizon sweep skip every other owner
    /// instead of scanning all components once per owner.
    pub(crate) fn owners_with_unattempted_conflicts(&self) -> BTreeSet<OccurrenceIdentity> {
        self.word_adjudication
            .components
            .iter()
            .filter(|component| component.conflict && !component.attempted)
            .map(|component| component.owner.clone())
            .collect()
    }

    /// The live scheduler proved that every window able to own these words
    /// returned. Keep unresolved incumbents and record expiry through the
    /// existing trial receipts; expiry supplies no new acoustic witness.
    pub(crate) fn close_word_adjudication_horizon(&mut self, owner: &OccurrenceIdentity) -> usize {
        let mut closed = 0;
        while let Some(index) = self
            .word_adjudication
            .components
            .iter()
            .position(|component| {
                component.conflict && !component.attempted && &component.owner == owner
            })
        {
            let Some(trial) = self.open_word_trial(index, false) else {
                break;
            };
            self.close_word_trial(&trial, "admission_horizon_closed");
            closed += 1;
        }
        closed
    }

    fn open_word_trial(&mut self, index: usize, fresh_decode: bool) -> Option<WordTrial> {
        let component = &self.word_adjudication.components[index];
        let sources = self
            .slots_of(&component.owner)
            .unwrap_or(&[])
            .iter()
            .filter(|slot| component.targets.contains(&SlotTarget::from(*slot)))
            .cloned()
            .collect::<Vec<_>>();
        if sources.len() != component.targets.len() {
            return None;
        }
        self.word_adjudication.next_trial = self.word_adjudication.next_trial.saturating_add(1);
        let trial = WordTrial {
            id: self.word_adjudication.next_trial,
            owner: component.owner.clone(),
            targets: component.targets.clone(),
            source_ranges: self.word_source_ranges(&sources),
            q: component.whisper.iter().map(|h| h.q).max().unwrap_or(0),
            fresh_decode,
        };
        let component = &mut self.word_adjudication.components[index];
        component.attempted = true;
        component.fresh_attempted |= fresh_decode;
        component.trial = Some(trial.clone());
        self.word_adjudication.active_trials.push(trial.clone());
        super::super::trail::record(
            &trial.owner,
            super::super::trail::TrailEvent::WordTrialOpened {
                trial: trial.clone(),
            },
        );
        Some(trial)
    }

    pub(crate) fn close_word_trial(&mut self, trial: &WordTrial, reason: &str) {
        if self.word_adjudication.closed_trials.contains_key(&trial.id) {
            return;
        }
        self.word_adjudication
            .active_trials
            .retain(|active| active != trial);
        for component in &mut self.word_adjudication.components {
            if component.trial.as_ref() == Some(trial) {
                component.trial = None;
                component.attempted = component.conflict;
                component.last_trial = Some(WordTrialReceipt {
                    trial: trial.clone(),
                    reason: reason.into(),
                });
            }
        }
        self.word_adjudication
            .closed_trials
            .insert(trial.id, trial_digest(trial));
        super::super::trail::record(
            &trial.owner,
            super::super::trail::TrailEvent::WordTrialClosed {
                receipt: WordTrialReceipt {
                    trial: trial.clone(),
                    reason: reason.into(),
                },
            },
        );
    }

    pub(crate) fn restore_word_trial(&mut self, trial: &WordTrial) -> Result<(), &'static str> {
        if self.word_adjudication.active_trials.contains(trial) {
            return Ok(());
        }
        if let Some(digest) = self.word_adjudication.closed_trials.get(&trial.id) {
            return if *digest == trial_digest(trial) {
                Ok(())
            } else {
                Err("closed trial identity differs")
            };
        }
        let current = self.slots_of(&trial.owner).unwrap_or(&[]);
        let sources = current
            .iter()
            .filter(|slot| trial.targets.contains(&SlotTarget::from(*slot)))
            .cloned()
            .collect::<Vec<_>>();
        if sources.len() != trial.targets.len()
            || self.word_source_ranges(&sources) != trial.source_ranges
        {
            return Err("recorded trial source ranges differ");
        }
        if trial.id != self.word_adjudication.next_trial.saturating_add(1) {
            return Err("recorded trial sequence differs");
        }
        let index = self
            .word_adjudication
            .components
            .iter()
            .position(|c| {
                c.owner == trial.owner
                    && c.targets == trial.targets
                    && c.conflict
                    && c.trial.is_none()
                    && if trial.fresh_decode {
                        !c.fresh_attempted
                    } else {
                        !c.attempted
                    }
            })
            .or_else(|| {
                // TrialOpened already contains the pre-dispatch target group.
                // Reconstruct that group by the same physical rule, never by
                // trusting additional targets supplied by a replay record.
                self.word_adjudication
                    .components
                    .iter()
                    .enumerate()
                    .find_map(|(index, component)| {
                        (component.owner == trial.owner && component.conflict)
                            .then(|| self.word_trial_sources(index, trial.fresh_decode))
                            .flatten()
                            .filter(|expanded| {
                                expanded.iter().map(SlotTarget::from).collect::<Vec<_>>()
                                    == trial.targets
                            })
                            .map(|_| index)
                    })
            })
            .ok_or("recorded trial has no current unresolved component")?;
        let index = self.group_word_trial_component(index, &sources);
        self.word_adjudication.next_trial = trial.id;
        let component = &mut self.word_adjudication.components[index];
        component.attempted = true;
        component.fresh_attempted |= trial.fresh_decode;
        component.trial = Some(trial.clone());
        self.word_adjudication.active_trials.push(trial.clone());
        Ok(())
    }

    pub(super) fn word_trial_input_refusal(
        &self,
        observation: &ObservationIdentity,
        words: &[WordPin],
    ) -> Option<&'static str> {
        let trial = self.word_evidence_input(observation)?.trial.as_ref()?;
        let current = self.slots_of(&trial.owner).unwrap_or(&[]);
        if observation.occurrence != trial.owner
            || self.is_sealed(&trial.owner)
            || !trial
                .targets
                .iter()
                .all(|target| current.iter().any(|slot| SlotTarget::from(slot) == *target))
            || !self
                .word_adjudication
                .components
                .iter()
                .any(|c| c.trial.as_ref() == Some(trial))
        {
            return Some("stale_target");
        }
        if words.is_empty()
            || words.iter().any(|pin| {
                let range = OccurrenceIdentity::new(
                    &trial.owner.session,
                    trial.owner.capture_epoch,
                    pin.sample_start,
                    pin.sample_end,
                );
                current.iter().any(|slot| {
                    !trial.targets.contains(&SlotTarget::from(slot))
                        && (self.word_slot_targets_pin(slot, &range)
                            || (self.coarse_word_source(slot)
                                && range.is_anchored()
                                && range.same_capture(&slot.observation.occurrence)
                                && slot.sample_start < range.sample_end
                                && range.sample_start < slot.sample_end))
                })
            })
        {
            return Some("trial_target_mismatch");
        }
        None
    }

    /// Components held for adjudication, settled or not.
    #[cfg(test)]
    pub(crate) fn word_component_count(&self) -> (usize, usize) {
        let components = &self.word_adjudication.components;
        (
            components.len(),
            components.iter().filter(|c| c.conflict).count(),
        )
    }

    #[cfg(test)]
    pub(crate) fn has_word_conflicts(&self) -> bool {
        self.word_adjudication
            .components
            .iter()
            .any(|c| c.conflict && (!c.attempted || c.trial.is_some()))
    }

    /// Formatting consumes settled words; it cannot choose an alternative
    /// or turn an inconclusive acoustic trial into a semantic decision.
    pub(crate) fn word_labels_settled(&self, owner: &OccurrenceIdentity) -> bool {
        !self
            .word_adjudication
            .components
            .iter()
            .any(|c| &c.owner == owner && c.conflict)
    }

    /// Raw lexical witnesses for exact current targets, keyed by original
    /// decode geometry. One request replay is never a second PCM witness.
    /// A merge needs the same complete frame covering EVERY named word.
    pub(crate) fn dictionary_witnesses(
        &self,
        owner: &OccurrenceIdentity,
        targets: &[SlotTarget],
    ) -> Vec<((u64, u64), String)> {
        if targets.is_empty() || self.is_sealed(owner) {
            return Vec::new();
        }
        let mut common: Option<BTreeMap<(u64, u64), String>> = None;
        for target in targets {
            let Some(component) = self.word_adjudication.components.iter().find(|c| {
                &c.owner == owner && c.targets.as_slice() == std::slice::from_ref(target)
            }) else {
                return Vec::new();
            };
            if component.conflict || component.trial.is_some() {
                return Vec::new();
            }
            let mut frames = BTreeMap::new();
            for witness in component.support().into_iter().filter(|h| {
                h.family() == ObservationProducer::Whisper
                    && !h.publication_context_only
                    && h.complete
                    && h.acoustic_boundaries_complete
                    && h.q >= BAND_RIGHTS_FLOOR
                    && h.observation.occurrence.same_capture(owner)
                    && h.pins.len() == 1
            }) {
                if let (Some(decode), Some(raw)) = (witness.decode, witness.original_text)
                    && raw.split_whitespace().count() == 1
                {
                    if frames.get(&decode).is_some_and(|prior| prior != &raw) {
                        return Vec::new();
                    }
                    frames.insert(decode, raw);
                }
            }
            common = Some(match common {
                None => frames,
                Some(prior) => prior
                    .into_iter()
                    .filter_map(|(decode, label)| {
                        frames
                            .get(&decode)
                            .map(|raw| (decode, format!("{label} {raw}")))
                    })
                    .collect(),
            });
        }
        common.unwrap_or_default().into_iter().collect()
    }

    pub(super) fn word_finality(&self, owner: &OccurrenceIdentity) -> Vec<WordFinality> {
        self.word_adjudication
            .components
            .iter()
            .filter(|c| &c.owner == owner)
            .map(|c| WordFinality {
                targets: c.targets.clone(),
                selected: c.incumbent.clone(),
                unresolved: c.conflict,
                trial: c.last_trial.clone(),
            })
            .chain(
                self.word_adjudication
                    .deferred_anchor_words
                    .iter()
                    .filter(|held| &held.owner == owner)
                    .map(|held| WordFinality {
                        targets: vec![held.target.clone()],
                        selected: held.hypothesis.clone(),
                        unresolved: true,
                        trial: None,
                    }),
            )
            .collect()
    }

    pub(super) fn word_trials_pending(&self, owner: &OccurrenceIdentity) -> bool {
        self.word_adjudication
            .components
            .iter()
            .any(|c| &c.owner == owner && c.conflict && (!c.attempted || c.trial.is_some()))
    }

    pub(super) fn close_word_components(&mut self, owner: &OccurrenceIdentity) {
        self.word_adjudication
            .components
            .retain(|c| &c.owner != owner);
        if !self.word_adjudication.retain_closed_history {
            self.word_adjudication
                .choices
                .retain(|choice| &choice.observation.occurrence != owner);
        }
        if self
            .word_adjudication
            .input
            .as_ref()
            .is_some_and(|input| &input.observation.occurrence == owner)
        {
            self.word_adjudication.input = None;
        }
    }

    /// v2 trails used an unpruned choice-vector cursor. Preserve that historic
    /// replay contract without retaining closed revision payloads in live runs.
    pub(crate) fn retain_closed_word_history_for_legacy_replay(&mut self) {
        self.word_adjudication.retain_closed_history = true;
    }
}

#[cfg(test)]
mod boundary_group_tests {
    use super::*;

    #[test]
    fn a_group_cannot_borrow_its_first_words_complete_boundary() {
        let owner = OccurrenceIdentity::new("mixed-word-boundaries", 1, 0, 160_000);
        let mut ledger = AcousticLedger::new();
        let calibration = EnergyCalibration::new("boundary-group-test", 1.0, 1);
        assert!(
            ledger
                .qualify(
                    &AcousticEvidence {
                        occurrence: owner.clone(),
                        duration_ms: 10_000.0,
                        energy_integral: 100.0,
                        mean_rms_dbfs: -20.0,
                        peak_dbfs: -10.0,
                        vad_open_sample: Some(0),
                        vad_close_sample: Some(160_000),
                        evidence_calibration_version: calibration.version.clone(),
                    },
                    &calibration
                )
                .is_qualified()
        );
        // Keep a legally observed Apple baseline. Assess the incomplete Whisper
        // candidate without admitting a new word clipped at its decode fence.
        let apple = ObservationIdentity::new(ObservationProducer::Apple, 1, 0, owner.clone());
        assert!(
            ledger
                .admit_word_slots(
                    &apple,
                    &[
                        WordPin::new(16_000, 32_000, "pierwsze"),
                        WordPin::new(48_000, 64_000, "ucięte"),
                    ]
                )
                .grants_mutation()
        );
        let sources = ledger.slots_of(&owner).unwrap().to_vec();
        assert_eq!(sources.len(), 2);
        let observation =
            ObservationIdentity::new(ObservationProducer::Whisper, 1, 0, owner.clone());
        ledger.prepare_word_evidence(
            &observation,
            &[
                WordPin::new(16_000, 32_000, "pierwsze").with_decode_window(0, 64_000),
                WordPin::new(48_000, 64_000, "ucięte").with_decode_window(0, 64_000),
            ],
        );
        let first = ledger.hypothesis(&observation, &sources[..1], &sources[..1]);
        let second = ledger.hypothesis(&observation, &sources[1..], &sources[1..]);
        let group = ledger.hypothesis(&observation, &sources, &sources);
        assert!(first.acoustic_boundaries_complete);
        assert!(!second.acoustic_boundaries_complete);
        assert!(group.complete);
        assert!(!group.acoustic_boundaries_complete);
    }

    fn capture_boundaries(
        owner: &OccurrenceIdentity,
        pcm: &[f32],
        rate: u32,
    ) -> (
        AcousticLedger,
        crate::audio::capture_receipt::CaptureEnergyOwner,
    ) {
        use crate::audio::capture_receipt::{CaptureEnergyOwner, CaptureLevelAccumulator};
        let mut ledger = super::super::word_adjudication_tests::measured_ledger(owner, pcm);
        ledger.bind_capture_rate(rate);
        let energy = CaptureEnergyOwner::bind(&owner.session, owner.capture_epoch);
        let mut writer = CaptureLevelAccumulator::bound_to(&energy);
        for chunk in pcm.chunks(320) {
            writer.push_samples(chunk);
        }
        ledger.record_speech_evidence(&energy.session_active_speech_ranges(
            &owner.session,
            owner.capture_epoch,
            rate,
        ));
        ledger.record_decode_fence_energy(&energy, pcm.len() as u64, [None, None]);
        (ledger, energy)
    }

    #[test]
    fn integrator_v26_near_left_crossing_respects_capture_rate_and_actual_quiet() {
        for rate in [16_000_u32, 48_000] {
            let resolution = u64::from(rate).div_ceil(50) + 1;
            let end = u64::from(rate);
            let owner = OccurrenceIdentity::new("near-left-measured", 1, 0, end);
            let voiced = vec![0.2_f32; end as usize];
            let (mut ledger, _) = capture_boundaries(&owner, &voiced, rate);
            for offset in [1, resolution - 1, resolution] {
                assert!(
                    !ledger.decode_word_onset_complete(&owner, 0, end, offset),
                    "voiced crossing: rate={rate}, offset={offset}"
                );
            }
            assert!(ledger.decode_word_onset_complete(&owner, 0, end, resolution + 1));
            ledger.speech_evidence = None;
            assert!(
                ledger.decode_word_onset_complete(&owner, 0, end, 1),
                "missing interior measurement does not invent an exact-edge requirement"
            );
            assert!(!ledger.decode_word_onset_complete(&owner, 0, end, 0));

            let mut pcm = voiced;
            pcm[..resolution as usize].fill(0.0);
            let (mut ledger, energy) = capture_boundaries(&owner, &pcm, rate);
            let edge = OccurrenceIdentity::new(&owner.session, owner.capture_epoch, 0, resolution);
            ledger.record_decode_fence_energy(
                &energy,
                end,
                [Some((&edge, &pcm[..resolution as usize])), None],
            );
            assert!(ledger.decode_word_onset_complete(&owner, 0, end, 0));
            for offset in [1, resolution - 1, resolution] {
                assert!(ledger.decode_word_onset_complete(&owner, 0, end, offset));
            }
            ledger.record_decode_fence_energy(
                &energy,
                end - 1,
                [Some((&edge, &pcm[..resolution as usize])), None],
            );
            assert!(
                !ledger.decode_word_onset_complete(&owner, 0, end, 0),
                "short writer cannot authenticate the whole decode"
            );
            let foreign =
                crate::audio::capture_receipt::CaptureEnergyOwner::bind(&owner.session, 2);
            ledger.record_decode_fence_energy(
                &foreign,
                end,
                [Some((&edge, &pcm[..resolution as usize])), None],
            );
            assert!(
                !ledger.decode_word_onset_complete(&owner, 0, end, 0),
                "another epoch cannot lend quiet"
            );
        }
    }

    #[test]
    fn integrator_v24_historical_whisper_keeps_original_boundary_verdict() {
        for originally_measured in [true, false] {
            let owner = OccurrenceIdentity::new("retained-boundary-verdict", 1, 0, 64_000);
            let mut pcm = vec![0.0_f32; 96_000];
            pcm[8_000..32_000].fill(0.2);
            let (mut ledger, energy) = capture_boundaries(&owner, &pcm, 16_000);
            let edge = OccurrenceIdentity::new(&owner.session, owner.capture_epoch, 0, 321);
            if originally_measured {
                ledger.record_decode_fence_energy(
                    &energy,
                    96_000,
                    [Some((&edge, &pcm[..321])), None],
                );
            }
            let original =
                ObservationIdentity::new(ObservationProducer::Whisper, 1, 1, owner.clone());
            assert!(
                ledger
                    .admit_word_slots(
                        &original,
                        &[WordPin::new(0, 32_000, "Iwo").with_decode_window(0, 96_000)]
                    )
                    .grants_mutation()
            );
            let sources = ledger.slots_of(&owner).unwrap().to_vec();
            assert_eq!(ledger.complete_word_slot(&sources[0]), originally_measured);
            // The next decode rolls the producer input and fence snapshot.
            let next = ObservationIdentity::new(ObservationProducer::Whisper, 2, 2, owner.clone());
            ledger.prepare_word_evidence(
                &next,
                &[WordPin::new(8_000, 32_000, "inne").with_decode_window(4_000, 96_000)],
            );
            if originally_measured {
                ledger.record_decode_fence_energy(&energy, 96_000, [None, None]);
            } else {
                ledger.record_decode_fence_energy(
                    &energy,
                    96_000,
                    [Some((&edge, &pcm[..321])), None],
                );
            }
            let historical = ledger.hypothesis(&original, &sources, &sources);
            assert!(historical.complete);
            assert_eq!(
                historical.acoustic_boundaries_complete, originally_measured,
                "a new fence cannot revoke or grant an original observation's verdict"
            );
            let mut changed = sources.clone();
            changed[0].sample_start += 1;
            assert!(
                !ledger
                    .hypothesis(&original, &changed, &changed)
                    .acoustic_boundaries_complete,
                "range drift cannot borrow an exact recorded verdict"
            );
            assert_eq!(ledger.conservation().residue(), 0);
        }
    }
}

#[cfg(test)]
#[path = "historical_word_trial_fixtures.rs"]
mod historical_word_trial_fixtures;

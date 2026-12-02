//! Shallow-fusion vocabulary bias for the Whisper decoder.
//!
//! The recognizer vocabulary (agent names, the user's dictionary, protected
//! terms) is spelled into the tokenizer's subword sequences and kept as a
//! trie. While the decoder is inside one of those sequences, the token that
//! continues it gets a bonus; everything else is left exactly as the model
//! scored it.
//!
//! The bonus is a potential. A node `d` tokens into a term of `L` tokens holds
//! `boost * d / L`, so a term earns its full boost only by being completed.
//! Potential-based shaping pays `potential(next) - potential(current)` per
//! step and takes the collected credit back when the decoder leaves the term.
//! That per-step form differs from "add `potential(next)` to the continuing
//! token" only by the constant `-potential(current)` on every token of the
//! step, and a constant is invisible to both argmax and softmax. The second
//! form is the one applied: a term the audio does not support costs nothing
//! to abandon, no partial match carries a bonus forward, and timestamp and
//! end-of-text logits are never touched.

use std::collections::HashMap;

use tokenizers::Tokenizer;

/// Boost for an active agent name or a dictionary entry, in logit units.
pub const NAMED_TERM_BOOST: f32 = 2.5;
/// Boost for a protected term.
pub const PROTECTED_TERM_BOOST: f32 = 1.5;
/// Longest spelling kept. A term that needs more subword tokens is left to
/// the model: its early tokens would earn almost nothing anyway.
const MAX_TERM_TOKENS: usize = 16;

/// One vocabulary term and the boost its completed spelling earns.
#[derive(Debug, Clone, PartialEq)]
pub struct Hotword {
    pub term: String,
    pub boost: f32,
}

#[derive(Default)]
struct Node {
    children: HashMap<u32, usize>,
    potential: f32,
}

/// Root of spellings that follow a space: a term anywhere in running text.
const WORD_ROOT: usize = 0;
/// Root of spellings without the leading space: a term opening a segment.
const SEGMENT_ROOT: usize = 1;

/// The trie of one request's vocabulary, applied to each decoder step.
pub(super) struct HotwordLogitProcessor {
    nodes: Vec<Node>,
    /// Ids below this are text. Control, language and timestamp tokens sit at
    /// or above it and are neither matched nor boosted.
    text_limit: u32,
    longest: usize,
}

impl HotwordLogitProcessor {
    /// Spell every term with this tokenizer. `None` when nothing could be
    /// spelled as plain text tokens, so a request without vocabulary decodes
    /// through the unbiased path.
    pub(super) fn new(
        tokenizer: &Tokenizer,
        hotwords: &[Hotword],
        text_limit: u32,
    ) -> Option<Self> {
        let mut processor = Self {
            nodes: vec![Node::default(), Node::default()],
            text_limit,
            longest: 0,
        };
        for hotword in hotwords {
            let term = hotword.term.trim();
            if term.is_empty() || !hotword.boost.is_finite() || hotword.boost <= 0.0 {
                continue;
            }
            for (root, spelling) in [
                (WORD_ROOT, format!(" {term}")),
                (SEGMENT_ROOT, term.to_owned()),
            ] {
                let Ok(encoding) = tokenizer.encode(spelling.as_str(), false) else {
                    continue;
                };
                // A tokenizer with an unknown-token entry encodes a word it
                // cannot spell as that entry. Biasing it would push the
                // decoder toward a token that is not the term at all.
                let spelled = tokenizer
                    .decode(encoding.get_ids(), false)
                    .is_ok_and(|decoded| decoded.trim() == term);
                if spelled {
                    processor.insert(root, encoding.get_ids(), hotword.boost);
                }
            }
        }
        (processor.longest > 0).then_some(processor)
    }

    fn insert(&mut self, root: usize, tokens: &[u32], boost: f32) {
        if tokens.is_empty()
            || tokens.len() > MAX_TERM_TOKENS
            || tokens.iter().any(|token| *token >= self.text_limit)
        {
            return;
        }
        let length = tokens.len() as f32;
        let mut node = root;
        for (index, token) in tokens.iter().enumerate() {
            let next = match self.nodes[node].children.get(token) {
                Some(next) => *next,
                None => {
                    let next = self.nodes.len();
                    self.nodes.push(Node::default());
                    self.nodes[node].children.insert(*token, next);
                    next
                }
            };
            let potential = boost * (index + 1) as f32 / length;
            if potential > self.nodes[next].potential {
                self.nodes[next].potential = potential;
            }
            node = next;
        }
        self.longest = self.longest.max(tokens.len());
    }

    /// Follow `tokens` from `root`. `Some` only when the path exists and ends
    /// on a node that still has a continuation: a completed term is over.
    fn unfinished(&self, root: usize, tokens: &[u32]) -> Option<usize> {
        let mut node = root;
        for token in tokens {
            node = *self.nodes[node].children.get(token)?;
        }
        (!self.nodes[node].children.is_empty()).then_some(node)
    }

    /// Every node the decoder stands on: each unfinished term spelling that
    /// ends the text generated so far. Terms overlap — one can begin inside
    /// another that is still being matched — so all of them stay open.
    fn open_terms(&self, generated: &[u32]) -> Vec<usize> {
        let run_start = generated
            .iter()
            .rposition(|token| *token >= self.text_limit)
            .map_or(0, |index| index + 1);
        let run = &generated[run_start..];
        let mut open = Vec::new();
        for length in 1..=run.len().min(self.longest) {
            let suffix = &run[run.len() - length..];
            open.extend(self.unfinished(WORD_ROOT, suffix));
            // A spelling without the leading space is only a term when it
            // opens the segment, never in the middle of another word.
            if length == run.len() {
                open.extend(self.unfinished(SEGMENT_ROOT, suffix));
            }
        }
        open
    }

    /// Add this step's bonuses to `logits`, given the tokens sampled so far
    /// in this window. Only text tokens that continue or begin a term change,
    /// and a token another rule has already masked stays masked.
    pub(super) fn apply(&self, generated: &[u32], logits: &mut [f32]) {
        let at_segment_start = generated
            .last()
            .is_none_or(|token| *token >= self.text_limit);
        let mut origins = self.open_terms(generated);
        origins.push(WORD_ROOT);
        if at_segment_start {
            origins.push(SEGMENT_ROOT);
        }

        let mut bonuses: HashMap<u32, f32> = HashMap::new();
        for origin in origins {
            for (token, child) in &self.nodes[origin].children {
                let potential = self.nodes[*child].potential;
                let bonus = bonuses.entry(*token).or_insert(0.0);
                if potential > *bonus {
                    *bonus = potential;
                }
            }
        }
        for (token, bonus) in bonuses {
            if let Some(logit) = logits.get_mut(token as usize)
                && logit.is_finite()
            {
                *logit += bonus;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const EOT: u32 = 8;
    const TIMESTAMP: u32 = 9;

    /// Whole words as tokens: `vibe`=1 `crafted`=2 `loc`=3 `tree`=4 `code`=5
    /// `the`=6 `craft`=7, then end-of-text and one timestamp.
    fn tokenizer() -> Tokenizer {
        let json = serde_json::json!({
            "version": "1.0",
            "truncation": null,
            "padding": null,
            "added_tokens": [],
            "normalizer": null,
            "pre_tokenizer": {"type": "Whitespace"},
            "post_processor": null,
            "decoder": null,
            "model": {
                "type": "WordLevel",
                "vocab": {
                    "<unk>": 0, "vibe": 1, "crafted": 2, "loc": 3, "tree": 4,
                    "code": 5, "the": 6, "craft": 7, "<|endoftext|>": 8, "<|0.00|>": 9
                },
                "unk_token": "<unk>"
            }
        });
        Tokenizer::from_bytes(serde_json::to_vec(&json).unwrap()).unwrap()
    }

    fn hotword(term: &str, boost: f32) -> Hotword {
        Hotword {
            term: term.to_owned(),
            boost,
        }
    }

    fn processor() -> HotwordLogitProcessor {
        HotwordLogitProcessor::new(
            &tokenizer(),
            &[
                hotword("vibe crafted", NAMED_TERM_BOOST),
                hotword("loc tree code", NAMED_TERM_BOOST),
                hotword("tree craft", PROTECTED_TERM_BOOST),
            ],
            EOT,
        )
        .expect("three spellable terms")
    }

    fn biased(generated: &[u32]) -> Vec<f32> {
        let mut logits = vec![0.0; 10];
        processor().apply(generated, &mut logits);
        logits
    }

    fn close(actual: f32, expected: f32) -> bool {
        (actual - expected).abs() < 1e-5
    }

    #[test]
    fn nothing_spellable_means_no_processor() {
        let tokenizer = tokenizer();
        assert!(HotwordLogitProcessor::new(&tokenizer, &[], EOT).is_none());
        // `zebra` is not in the vocabulary; it encodes as `<unk>`.
        let unknown = [hotword("zebra", NAMED_TERM_BOOST), hotword("  ", 2.0)];
        assert!(HotwordLogitProcessor::new(&tokenizer, &unknown, EOT).is_none());
        // A term that would need a control token is not text.
        let control = [hotword("<|endoftext|>", NAMED_TERM_BOOST)];
        assert!(HotwordLogitProcessor::new(&tokenizer, &control, EOT).is_none());
    }

    #[test]
    fn first_tokens_earn_their_share_and_nothing_else_moves() {
        let logits = biased(&[]);
        assert!(close(logits[1], NAMED_TERM_BOOST / 2.0), "vibe: 1 of 2");
        assert!(close(logits[3], NAMED_TERM_BOOST / 3.0), "loc: 1 of 3");
        assert!(close(logits[4], PROTECTED_TERM_BOOST / 2.0), "tree: 1 of 2");
        for untouched in [0, 2, 5, 6, 7, EOT as usize, TIMESTAMP as usize] {
            assert_eq!(logits[untouched], 0.0, "token {untouched}");
        }
    }

    #[test]
    fn completing_a_term_earns_the_full_boost() {
        let logits = biased(&[6, 1]);
        assert!(close(logits[2], NAMED_TERM_BOOST));
        assert_eq!(logits[6], 0.0, "leaving the term costs nothing");
        assert_eq!(logits[EOT as usize], 0.0);
        assert_eq!(logits[TIMESTAMP as usize], 0.0);
    }

    #[test]
    fn a_term_beginning_inside_another_stays_open() {
        // `loc tree` is two thirds of one term and `tree` opens another.
        let logits = biased(&[3, 4]);
        assert!(close(logits[5], NAMED_TERM_BOOST), "loc tree code");
        assert!(close(logits[7], PROTECTED_TERM_BOOST), "tree craft");
    }

    #[test]
    fn a_finished_or_abandoned_term_carries_nothing_forward() {
        assert_eq!(biased(&[1, 2]), biased(&[]), "finished");
        assert_eq!(biased(&[1, 6]), biased(&[]), "abandoned");
    }

    #[test]
    fn a_timestamp_ends_the_word_in_progress() {
        assert_eq!(biased(&[1, TIMESTAMP]), biased(&[]));
    }

    #[test]
    fn a_masked_logit_stays_masked() {
        let mut logits = vec![0.0; 10];
        logits[2] = f32::NEG_INFINITY;
        processor().apply(&[1], &mut logits);
        assert_eq!(logits[2], f32::NEG_INFINITY);
    }
}

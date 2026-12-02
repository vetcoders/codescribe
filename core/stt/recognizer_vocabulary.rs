//! Recognition vocabulary, independent of document correction and PCM identity.
//! Apple live requests take one bounded snapshot at stream open. Local Whisper
//! reads the same snapshot as decoder bias terms and, for bounded windows that
//! opted in, as a short previous-context prompt.

use std::collections::{BTreeMap, HashSet};

use unicode_casefold::UnicodeCaseFold;

use crate::config::Config;
use crate::quality::lexicon_gate::ProtectedTerms;
use crate::quality::overlay_quality::{custom_lexicon_entries, custom_lexicon_entries_read_only};
use crate::stt::whisper::{Hotword, NAMED_TERM_BOOST, PROTECTED_TERM_BOOST};

/// SFSpeech contextualStrings ceiling, applied after source-priority deduplication.
pub const APPLE_VOCABULARY_LIMIT: usize = 100;
/// Character ceiling of the Whisper window prompt. Names and dictionary
/// entries spell into roughly one subword token per two or three characters,
/// so this stays under about a hundred of the decoder's 448 positions and
/// leaves the window its room to transcribe.
pub const WHISPER_PROMPT_CHAR_LIMIT: usize = 240;

/// Counts of terms retained from each source, after deduplication and budgeting.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct VocabularySources {
    pub active_names: usize,
    pub custom_canonicals: usize,
    pub protected_terms: usize,
}

/// One deterministic vocabulary snapshot for recognition engines.
#[derive(Debug, Default)]
pub struct RecognizerVocabulary {
    terms: Vec<String>,
    pub sources: VocabularySources,
}

impl RecognizerVocabulary {
    /// Read the existing production sources. Tests use `from_sources` instead.
    /// Loading this snapshot does not itself bias any recognizer; each engine
    /// takes what it needs from the accessors below.
    pub fn load() -> Self {
        Self::with_dictionary(custom_lexicon_entries())
    }

    /// Read-only snapshot for live recognition and lab: no dictionary cleanup
    /// or configuration writes.
    pub fn load_read_only() -> Self {
        Self::with_dictionary(custom_lexicon_entries_read_only())
    }

    fn with_dictionary(
        entries: anyhow::Result<Vec<crate::quality::overlay_quality::CustomLexiconEntry>>,
    ) -> Self {
        let names = super::active_names::active_names();
        let canonicals = match entries {
            Ok(entries) => entries.into_iter().map(|entry| entry.canonical).collect(),
            Err(error) => {
                tracing::warn!(%error, "recognizer vocabulary: custom dictionary unavailable");
                Vec::new()
            }
        };
        let protected =
            ProtectedTerms::load_from(&ProtectedTerms::default_path(&Config::config_dir()));
        let vocabulary = Self::from_sources(names, canonicals, &protected);
        tracing::info!(
            terms = vocabulary.terms.len(),
            active_names = vocabulary.sources.active_names,
            custom_canonicals = vocabulary.sources.custom_canonicals,
            protected_terms = vocabulary.sources.protected_terms,
            "recognizer vocabulary built"
        );
        tracing::debug!(terms = ?vocabulary.terms, "recognizer vocabulary terms");
        vocabulary
    }

    /// Inject sources without reading the user's configuration or agent leases.
    /// Source priority is names, custom canonical forms, then protected terms.
    /// Within each source, Unicode casefold order and lexical spelling ties
    /// make the result independent of file, lease, and hash-map iteration order.
    pub fn from_sources(
        active_names: impl IntoIterator<Item = String>,
        custom_canonicals: impl IntoIterator<Item = String>,
        protected: &ProtectedTerms,
    ) -> Self {
        let mut vocabulary = Self::default();
        let mut seen = HashSet::new();
        for (source, values) in [
            active_names.into_iter().collect::<Vec<_>>(),
            custom_canonicals.into_iter().collect(),
            protected.terms().map(str::to_owned).collect(),
        ]
        .into_iter()
        .enumerate()
        {
            let mut sorted = BTreeMap::<String, String>::new();
            for raw in values {
                let term = raw.trim();
                if term.is_empty() {
                    continue;
                }
                let key: String = term.case_fold().collect();
                sorted
                    .entry(key)
                    .and_modify(|spelling| {
                        if term < spelling.as_str() {
                            *spelling = term.to_owned();
                        }
                    })
                    .or_insert_with(|| term.to_owned());
            }
            for (key, term) in sorted {
                if vocabulary.terms.len() == APPLE_VOCABULARY_LIMIT {
                    break;
                }
                if seen.insert(key) {
                    vocabulary.terms.push(term);
                    match source {
                        0 => vocabulary.sources.active_names += 1,
                        1 => vocabulary.sources.custom_canonicals += 1,
                        _ => vocabulary.sources.protected_terms += 1,
                    }
                }
            }
        }
        vocabulary
    }

    /// Empty context is omitted from requests, never sent as an empty array.
    pub fn apple_contextual_strings(&self) -> Option<&[String]> {
        (!self.terms.is_empty()).then_some(self.terms.as_slice())
    }

    /// Terms the user or a live agent session named: active names first, then
    /// dictionary entries. Protected terms follow them in `terms`.
    fn named_terms(&self) -> &[String] {
        let named = self.sources.active_names + self.sources.custom_canonicals;
        &self.terms[..named.min(self.terms.len())]
    }

    /// Every term as a Whisper decoder bias, in source-priority order. Names
    /// and dictionary entries carry the stronger boost; protected terms the
    /// weaker one.
    pub fn whisper_hotwords(&self) -> Vec<Hotword> {
        let named = self.named_terms().len();
        self.terms
            .iter()
            .enumerate()
            .map(|(index, term)| Hotword {
                term: term.clone(),
                boost: if index < named {
                    NAMED_TERM_BOOST
                } else {
                    PROTECTED_TERM_BOOST
                },
            })
            .collect()
    }

    /// The named terms as a previous-context prompt for one bounded Whisper
    /// window: a plain comma-separated list, cut at
    /// [`WHISPER_PROMPT_CHAR_LIMIT`] on a term boundary. Protected terms stay
    /// out, and so does any lead-in word the decoder could repeat as speech.
    pub fn whisper_initial_prompt(&self) -> Option<String> {
        let mut prompt = String::new();
        let mut length = 0;
        for term in self.named_terms() {
            let separator = if prompt.is_empty() { "" } else { ", " };
            let added = separator.chars().count() + term.chars().count();
            if length + added > WHISPER_PROMPT_CHAR_LIMIT {
                break;
            }
            prompt.push_str(separator);
            prompt.push_str(term);
            length += added;
        }
        (!prompt.is_empty()).then_some(prompt)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn owned(values: &[&str]) -> Vec<String> {
        values.iter().map(|term| (*term).to_owned()).collect()
    }

    #[test]
    fn source_priority_keeps_agent_and_custom_spellings() {
        let vocabulary = RecognizerVocabulary::from_sources(
            owned(&["Zoe", "Iwo"]),
            owned(&["Vibecrafted", "iwo", "CLI-ów"]),
            &ProtectedTerms::builtin(),
        );
        let terms = vocabulary.apple_contextual_strings().unwrap();
        assert_eq!(&terms[..4], ["Iwo", "Zoe", "CLI-ów", "Vibecrafted"]);
        assert_eq!(terms[4], "anthropic");
        assert!(
            !terms
                .iter()
                .any(|term| term == "iwo" || term == "vibecrafted")
        );
        assert_eq!(vocabulary.sources.active_names, 2);
        assert_eq!(vocabulary.sources.custom_canonicals, 2);
        assert_eq!(
            vocabulary.sources.protected_terms,
            ProtectedTerms::builtin().len() - 1
        );
    }

    #[test]
    fn whisper_bias_weights_named_terms_above_protected_ones() {
        let vocabulary = RecognizerVocabulary::from_sources(
            owned(&["Zoe"]),
            owned(&["Vibecrafted"]),
            &ProtectedTerms::builtin(),
        );
        let hotwords = vocabulary.whisper_hotwords();
        assert_eq!(
            hotwords.len(),
            vocabulary.apple_contextual_strings().unwrap().len()
        );
        assert_eq!(hotwords[0].term, "Zoe");
        assert_eq!(hotwords[1].term, "Vibecrafted");
        assert!(
            hotwords[..2]
                .iter()
                .all(|word| word.boost == NAMED_TERM_BOOST)
        );
        assert!(
            hotwords[2..]
                .iter()
                .all(|word| word.boost == PROTECTED_TERM_BOOST)
        );
    }

    #[test]
    fn whisper_prompt_lists_named_terms_only_within_its_budget() {
        let vocabulary = RecognizerVocabulary::from_sources(
            owned(&["Zoe"]),
            owned(&["Vibecrafted"]),
            &ProtectedTerms::builtin(),
        );
        assert_eq!(
            vocabulary.whisper_initial_prompt().as_deref(),
            Some("Zoe, Vibecrafted")
        );

        let protected_only =
            RecognizerVocabulary::from_sources(Vec::new(), Vec::new(), &ProtectedTerms::builtin());
        assert_eq!(protected_only.whisper_initial_prompt(), None);

        let many = (0..60)
            .map(|index| format!("Termin{index:02}"))
            .collect::<Vec<_>>();
        let prompt =
            RecognizerVocabulary::from_sources(Vec::new(), many, &ProtectedTerms::default())
                .whisper_initial_prompt()
                .unwrap();
        assert!(prompt.chars().count() <= WHISPER_PROMPT_CHAR_LIMIT);
        assert!(
            prompt.ends_with(|last: char| last.is_ascii_digit()),
            "cut on a term"
        );
    }

    #[test]
    fn unicode_casefold_deduplicates_and_trims_without_losing_spelling() {
        let vocabulary = RecognizerVocabulary::from_sources(
            owned(&[" Straße ", "Σ", "ŁÓDŹ"]),
            owned(&["STRASSE", "ς", "łódź", "", "  "]),
            &ProtectedTerms::default(),
        );
        assert_eq!(
            vocabulary.apple_contextual_strings().unwrap(),
            ["Straße", "ŁÓDŹ", "Σ"]
        );
        assert_eq!(vocabulary.sources.custom_canonicals, 0);
    }

    #[test]
    fn ordering_is_independent_of_source_iteration_order() {
        let first = RecognizerVocabulary::from_sources(
            owned(&["zoe", "Iwo", "Zoe"]),
            owned(&["worktrees", "Checkout", "checkout"]),
            &ProtectedTerms::builtin(),
        );
        let second = RecognizerVocabulary::from_sources(
            owned(&["Zoe", "Iwo", "zoe"]),
            owned(&["checkout", "Checkout", "worktrees"]),
            &ProtectedTerms::builtin(),
        );
        assert_eq!(
            first.apple_contextual_strings(),
            second.apple_contextual_strings()
        );
        assert_eq!(first.sources, second.sources);
    }

    #[test]
    fn apple_limit_applies_after_dedup_and_preserves_source_priority() {
        let custom = (0..150).map(|index| format!("Term{index:03}"));
        let vocabulary = RecognizerVocabulary::from_sources(
            owned(&["Iwo", "iwo"]),
            custom,
            &ProtectedTerms::builtin(),
        );
        let terms = vocabulary.apple_contextual_strings().unwrap();
        assert_eq!(terms.len(), 100);
        assert_eq!(terms[0], "Iwo");
        assert_eq!(terms[99], "Term098");
        assert_eq!(
            vocabulary.sources,
            VocabularySources {
                active_names: 1,
                custom_canonicals: 99,
                protected_terms: 0,
            }
        );
    }

    #[test]
    fn empty_sources_omit_context() {
        let vocabulary = RecognizerVocabulary::from_sources(
            owned(&[" "]),
            owned(&[""]),
            &ProtectedTerms::default(),
        );
        assert_eq!(vocabulary.apple_contextual_strings(), None);
        assert_eq!(vocabulary.sources, VocabularySources::default());
    }

    #[test]
    fn protected_file_extends_the_same_gate_vocabulary() {
        let directory = tempfile::tempdir().unwrap();
        let path = ProtectedTerms::default_path(directory.path());
        std::fs::write(&path, "# domain\nCheckout\n\nWORKTREES\ncheckout\n").unwrap();
        let protected = ProtectedTerms::load_from(&path);
        let vocabulary = RecognizerVocabulary::from_sources(Vec::new(), Vec::new(), &protected);
        let terms = vocabulary.apple_contextual_strings().unwrap();
        assert!(terms.iter().any(|term| term == "checkout"));
        assert!(terms.iter().any(|term| term == "worktrees"));
        assert!(terms.windows(2).all(|pair| pair[0] < pair[1]));
        assert_eq!(vocabulary.sources.protected_terms, protected.len());
    }
}

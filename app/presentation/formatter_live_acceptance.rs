//! Acceptance tests for live formatted whole-document derived paint during active capture.

use super::*;
use crate::presentation::transcript_bus::TranscriptBusEvidenceEvent;
use codescribe_core::config::FormattingPolicy;
use codescribe_core::llm::inline_format::{LabelProposalDisposition, OccurrenceLabelProposal};
use codescribe_core::pipeline::acoustic_ledger::{
    AcousticEvidence, AcousticLedger, EnergyCalibration, ObservationIdentity, ObservationProducer,
    OccurrenceIdentity,
};
use codescribe_core::pipeline::contracts::{EngineEvent, EventSink, LayerSummary};
use std::sync::{Arc, Mutex as StdMutex};

const LIVE_TAKE: &str = "formatter-live-acceptance";
const RAW_FRAGMENTS: [&str; 6] = [
    "pierwsze zdanie na zywo",
    "drugie zdanie na zywo",
    "trzecie zdanie na zywo",
    "czwarte zdanie na zywo",
    "piate zdanie na zywo",
    "szoste zdanie na zywo",
];
const FORMATTED_FRAGMENTS: [&str; 6] = [
    "Pierwsze zdanie na żywo.",
    "Drugie zdanie na żywo.",
    "Trzecie zdanie na żywo.",
    "Czwarte zdanie na żywo.",
    "Piąte zdanie na żywo.",
    "Szóste zdanie na żywo.",
];

struct LiveFixture {
    emitter: Arc<PresentationEmitter>,
    sources: Vec<ObservationIdentity>,
    derived_events: Arc<StdMutex<Vec<TranscriptBusEvidenceEvent>>>,
    _dir: tempfile::TempDir,
}

impl LiveFixture {
    fn open_and_admit_six() -> Self {
        Self::open_for_document(LIVE_TAKE)
    }

    fn open_for_document(document_id: &str) -> Self {
        let dir = tempfile::tempdir().expect("tempdir");
        let bus = Arc::new(
            TranscriptBus::open_at(
                crate::presentation::transcript_bus::TranscriptSession {
                    session_id: document_id.into(),
                    mode: crate::presentation::transcript_bus::TranscriptMode::Dictation,
                    has_latched_target: true,
                    latched_target_is_self: false,
                    audience: None,
                    badge_only: false,
                },
                dir.path().join("live-bus.jsonl"),
                None,
            )
            .expect("bus")
            .with_capture_session(LIVE_TAKE.into()),
        );
        bus.publish_started();
        let ledger = Arc::new(StdMutex::new(AcousticLedger::new()));
        let derived_events: Arc<StdMutex<Vec<TranscriptBusEvidenceEvent>>> =
            Arc::new(StdMutex::new(Vec::new()));
        let derived_sink = Arc::clone(&derived_events);
        let projection_callback: ProjectionObserver =
            Arc::new(move |event: &TranscriptBusEvidenceEvent| {
                if event.reducer_action == "derived_projection" {
                    derived_sink.lock().expect("lock").push(event.clone());
                }
            });
        let emitter = Arc::new(PresentationEmitter::new_with_authority(
            Arc::new(tokio::sync::Mutex::new(String::new())),
            None,
            None,
            Some(bus),
            Some(Arc::clone(&ledger)),
            Some(projection_callback),
        ));
        emitter.on_capture_opened(LIVE_TAKE, 1);

        let mut sources = Vec::with_capacity(RAW_FRAGMENTS.len());
        for (index, label) in RAW_FRAGMENTS.iter().enumerate() {
            let start = index as u64 * 16_000;
            let end = start + 16_000;
            let occurrence = OccurrenceIdentity::new(LIVE_TAKE, 1, start, end);
            let source = ObservationIdentity::new(
                ObservationProducer::Apple,
                index as u64 + 1,
                0,
                occurrence.clone(),
            );
            let (mutation, seal) = {
                let mut guard = ledger.lock().expect("ledger");
                let calibration = EnergyCalibration {
                    version: "formatter-live-acceptance".into(),
                    min_energy_integral: 1.0,
                    min_valley_samples: 1,
                };
                let evidence = AcousticEvidence {
                    occurrence: occurrence.clone(),
                    duration_ms: 1000.0,
                    energy_integral: 10.0,
                    mean_rms_dbfs: -12.0,
                    peak_dbfs: -3.0,
                    vad_open_sample: Some(start),
                    vad_close_sample: Some(end),
                    evidence_calibration_version: calibration.version.clone(),
                };
                assert!(guard.qualify(&evidence, &calibration).is_qualified());
                let receipt = guard.admit(&source, label);
                let mutation = EngineEvent::LedgerMutation {
                    observation: source.clone(),
                    label: (*label).into(),
                    receipt,
                };
                guard.schedule_frontier(occurrence.clone(), [ObservationProducer::Apple]);
                assert!(guard.note_frontier_return(&occurrence, ObservationProducer::Apple));
                (mutation, guard.seal(&occurrence).expect("seal").clone())
            };
            emitter.on_event(&mutation);
            emitter.on_event(&EngineEvent::LedgerSeal { receipt: seal });
            sources.push(source);
        }

        Self {
            emitter,
            sources,
            derived_events,
            _dir: dir,
        }
    }

    fn propose(
        &self,
        index: usize,
        text: &str,
        policy: FormattingPolicy,
        disposition: LabelProposalDisposition,
    ) {
        let source = self.sources[index].clone();
        let occurrence = &source.occurrence;
        self.emitter
            .on_event(&EngineEvent::OccurrenceLabelProposal {
                proposal: OccurrenceLabelProposal::for_existing_occurrence(
                    occurrence.session.clone(),
                    occurrence.capture_epoch,
                    occurrence.sample_start,
                    occurrence.sample_end,
                    text,
                    disposition,
                )
                .with_source(source, RAW_FRAGMENTS[index].into(), policy),
            });
    }
}

#[tokio::test]
async fn live_formatter_keeps_accepted_prefix_at_stop_when_another_fragment_fails() {
    let fixture = LiveFixture::open_and_admit_six();
    let canvas_floor = fixture
        .emitter
        .visible_canvas_snapshot()
        .expect("canvas")
        .text;
    assert_eq!(
        canvas_floor,
        "Pierwsze zdanie na zywo drugie zdanie na zywo trzecie zdanie na zywo czwarte zdanie na zywo piate zdanie na zywo szoste zdanie na zywo"
    );

    // Format the first 4 fragments while the take is still capturing (before SessionFinalised).
    for (index, formatted) in FORMATTED_FRAGMENTS.iter().enumerate().take(4) {
        fixture.propose(
            index,
            formatted,
            FormattingPolicy::Smart,
            LabelProposalDisposition::Propose,
        );
    }

    let events = fixture.derived_events.lock().expect("events").clone();
    let latest_live = events
        .iter()
        .rev()
        .find(|event| !event.terminal)
        .expect("non-terminal derived_projection published during active capture");
    let expected_live = format!(
        "{} {} {} {} {} {}",
        FORMATTED_FRAGMENTS[0],
        FORMATTED_FRAGMENTS[1],
        FORMATTED_FRAGMENTS[2],
        FORMATTED_FRAGMENTS[3],
        RAW_FRAGMENTS[4],
        RAW_FRAGMENTS[5]
    );
    assert_eq!(
        latest_live.delivery_text.as_deref(),
        Some(expected_live.as_str())
    );
    assert_eq!(latest_live.rendered_text, canvas_floor);

    // Stale source label is refused and cannot overwrite the live view.
    let stale_source = fixture.sources[0].clone();
    fixture
        .emitter
        .on_event(&EngineEvent::OccurrenceLabelProposal {
            proposal: OccurrenceLabelProposal::for_existing_occurrence(
                LIVE_TAKE,
                1,
                stale_source.occurrence.sample_start,
                stale_source.occurrence.sample_end,
                "Stale replacement.",
                LabelProposalDisposition::Propose,
            )
            .with_source(
                stale_source,
                "nieaktualny tekst".into(),
                FormattingPolicy::Smart,
            ),
        });
    let after_stale = fixture
        .derived_events
        .lock()
        .expect("events")
        .iter()
        .rev()
        .find(|event| !event.terminal)
        .expect("live_view")
        .delivery_text
        .clone();
    assert_eq!(after_stale.as_deref(), Some(expected_live.as_str()));

    // One failed fragment cannot discard the four accepted live fragments.
    fixture.propose(
        4,
        "",
        FormattingPolicy::Smart,
        LabelProposalDisposition::Refuse,
    );
    fixture.emitter.on_event(&EngineEvent::SessionFinalised {
        session_id: LIVE_TAKE.into(),
        layer_summary: LayerSummary::default(),
    });
    let raw_full = fixture
        .emitter
        .terminal_formatter_request()
        .expect("owned terminal document")
        .source_text;
    let terminal_selection = fixture
        .emitter
        .delivery_projection(FormattingPolicy::Smart, &raw_full)
        .expect("terminal delivery projection");
    assert_eq!(terminal_selection.status, "applied");
    assert_eq!(
        terminal_selection.rendered_text,
        format!("{expected_live}.")
    );
    assert_eq!(
        fixture
            .emitter
            .visible_canvas_snapshot()
            .expect("canvas")
            .text,
        format!("{canvas_floor}.")
    );
}

#[tokio::test]
async fn stop_preserves_current_live_correction_for_distinct_document_and_capture() {
    for policy in [FormattingPolicy::Correction, FormattingPolicy::Smart] {
        let fixture = LiveFixture::open_for_document("owned-dictation-document");
        fixture.propose(
            0,
            FORMATTED_FRAGMENTS[0],
            policy,
            LabelProposalDisposition::Propose,
        );
        fixture.propose(1, "", policy, LabelProposalDisposition::Refuse);
        fixture.emitter.on_event(&EngineEvent::SessionFinalised {
            session_id: LIVE_TAKE.into(),
            layer_summary: LayerSummary::default(),
        });
        let raw = fixture
            .emitter
            .terminal_formatter_request()
            .expect("owned terminal document")
            .source_text;
        assert!(
            fixture
                .emitter
                .delivery_projection_with_assembly(
                    Some("foreign-document"),
                    policy,
                    &raw,
                    ProjectionAssembly::TerminalDocument
                )
                .is_none(),
            "a different document cannot select this capture's formatting"
        );
        let selected = fixture
            .emitter
            .delivery_projection_with_assembly(
                Some("owned-dictation-document"),
                policy,
                &raw,
                ProjectionAssembly::TerminalDocument,
            )
            .expect("source-bound delivery for the owning document");
        assert_eq!(selected.status, "applied");
        assert_eq!(selected.delivered_mode, policy.as_str());
        assert_eq!(
            selected.rendered_text,
            format!(
                "{} {}.",
                FORMATTED_FRAGMENTS[0],
                RAW_FRAGMENTS[1..].join(" ")
            )
        );
        // Late formatting is history, not authority for a second handoff.
        fixture.propose(
            2,
            FORMATTED_FRAGMENTS[2],
            policy,
            LabelProposalDisposition::Propose,
        );
        assert_eq!(
            fixture
                .emitter
                .delivery_projection_with_assembly(
                    Some("owned-dictation-document"),
                    policy,
                    &raw,
                    ProjectionAssembly::TerminalDocument
                )
                .unwrap(),
            selected
        );
    }
}

#[tokio::test]
async fn live_formatter_suppresses_raw_flicker_and_republishes_when_revision_advances() {
    let dir = tempfile::tempdir().expect("tempdir");
    let bus = Arc::new(
        TranscriptBus::open_at(
            crate::presentation::transcript_bus::TranscriptSession {
                session_id: LIVE_TAKE.into(),
                mode: crate::presentation::transcript_bus::TranscriptMode::Dictation,
                has_latched_target: true,
                latched_target_is_self: false,
                audience: None,
                badge_only: false,
            },
            dir.path().join("live-no-flicker.jsonl"),
            None,
        )
        .expect("bus")
        .with_capture_session(LIVE_TAKE.into()),
    );
    bus.publish_started();
    let ledger = Arc::new(StdMutex::new(AcousticLedger::new()));
    let all_events: Arc<StdMutex<Vec<TranscriptBusEvidenceEvent>>> =
        Arc::new(StdMutex::new(Vec::new()));
    let all_sink = Arc::clone(&all_events);
    let projection_callback: ProjectionObserver =
        Arc::new(move |event: &TranscriptBusEvidenceEvent| {
            all_sink.lock().expect("lock").push(event.clone());
        });
    let emitter = Arc::new(PresentationEmitter::new_with_authority(
        Arc::new(tokio::sync::Mutex::new(String::new())),
        None,
        None,
        Some(bus),
        Some(Arc::clone(&ledger)),
        Some(projection_callback),
    ));
    emitter.on_capture_opened(LIVE_TAKE, 1);

    let calibration = EnergyCalibration {
        version: "formatter-live-acceptance".into(),
        min_energy_integral: 1.0,
        min_valley_samples: 1,
    };

    // Admit and seal first occurrence, then apply Smart live proposal.
    let occ1 = OccurrenceIdentity::new(LIVE_TAKE, 1, 0, 16_000);
    let src1 = ObservationIdentity::new(ObservationProducer::Apple, 1, 0, occ1.clone());
    let (mut1, seal1) = {
        let mut guard = ledger.lock().expect("ledger");
        let evidence = AcousticEvidence {
            occurrence: occ1.clone(),
            duration_ms: 1000.0,
            energy_integral: 10.0,
            mean_rms_dbfs: -12.0,
            peak_dbfs: -3.0,
            vad_open_sample: Some(0),
            vad_close_sample: Some(16_000),
            evidence_calibration_version: calibration.version.clone(),
        };
        assert!(guard.qualify(&evidence, &calibration).is_qualified());
        let receipt = guard.admit(&src1, RAW_FRAGMENTS[0]);
        guard.schedule_frontier(occ1.clone(), [ObservationProducer::Apple]);
        assert!(guard.note_frontier_return(&occ1, ObservationProducer::Apple));
        let seal = guard.seal(&occ1).expect("seal").clone();
        (
            EngineEvent::LedgerMutation {
                observation: src1.clone(),
                label: RAW_FRAGMENTS[0].into(),
                receipt,
            },
            seal,
        )
    };
    emitter.on_event(&mut1);
    emitter.on_event(&EngineEvent::LedgerSeal { receipt: seal1 });
    emitter.on_event(&EngineEvent::OccurrenceLabelProposal {
        proposal: OccurrenceLabelProposal::for_existing_occurrence(
            LIVE_TAKE,
            1,
            0,
            16_000,
            "Pierwsze zdanie na żywo. Czary Mary John",
            LabelProposalDisposition::Propose,
        )
        .with_source(src1, RAW_FRAGMENTS[0].into(), FormattingPolicy::Smart),
    });

    // Clear recorded events after the live Smart view is active.
    all_events.lock().expect("lock").clear();

    // Admit and seal second occurrence while Smart live view is active.
    let occ2 = OccurrenceIdentity::new(LIVE_TAKE, 1, 16_000, 32_000);
    let src2 = ObservationIdentity::new(ObservationProducer::Apple, 2, 0, occ2.clone());
    let (mut2, seal2) = {
        let mut guard = ledger.lock().expect("ledger");
        let evidence = AcousticEvidence {
            occurrence: occ2.clone(),
            duration_ms: 1000.0,
            energy_integral: 10.0,
            mean_rms_dbfs: -12.0,
            peak_dbfs: -3.0,
            vad_open_sample: Some(16_000),
            vad_close_sample: Some(32_000),
            evidence_calibration_version: calibration.version.clone(),
        };
        assert!(guard.qualify(&evidence, &calibration).is_qualified());
        let receipt = guard.admit(&src2, RAW_FRAGMENTS[1]);
        guard.schedule_frontier(occ2.clone(), [ObservationProducer::Apple]);
        assert!(guard.note_frontier_return(&occ2, ObservationProducer::Apple));
        let seal = guard.seal(&occ2).expect("seal").clone();
        (
            EngineEvent::LedgerMutation {
                observation: src2.clone(),
                label: RAW_FRAGMENTS[1].into(),
                receipt,
            },
            seal,
        )
    };
    emitter.on_event(&mut2);
    emitter.on_event(&EngineEvent::LedgerSeal { receipt: seal2 });

    let observed = all_events.lock().expect("lock").clone();
    assert_eq!(
        observed.len(),
        2,
        "live view must publish on both occurrence admission and occurrence seal (even when text is unchanged on seal)"
    );
    assert!(
        observed[1].reducer_revision > observed[0].reducer_revision,
        "seal must advance source_raw_revision on the republished derived_projection"
    );
    assert!(
        observed
            .iter()
            .all(|event| event.reducer_action == "derived_projection"),
        "once live formatted view is active, non-terminal raw reducer events must not flash to the overlay: {:?}",
        observed
            .iter()
            .map(|e| (&e.reducer_action, e.reducer_revision))
            .collect::<Vec<_>>()
    );
    let last = observed.last().expect("latest event");
    assert_eq!(
        last.delivery_text.as_deref(),
        Some("Pierwsze zdanie na żywo. Czary Mary John drugie zdanie na zywo")
    );
}

// Integrator-owned architectural contracts. No recognizer accuracy claims.
use super::CaptureWindowPlan;
use crate::stt::tail_provider::TailSampleRange;

#[test]
fn interior_band_proof_matches_the_plan_and_refuses_noncanonical_frames() {
    for (window_sec, step_sec) in [(9_u32, 3_u32), (12, 4), (15, 5)] {
        for rate in [100, 16_000, 48_000] {
            let mut owner = CaptureWindowPlan::with_geometry(
                "capture-plan-proof".into(),
                4,
                rate,
                window_sec,
                step_sec,
            );
            assert_eq!(
                owner.window_samples(),
                u64::from(rate) * u64::from(window_sec)
            );
            let head = u64::from(rate) * u64::from(window_sec) * 2;
            for frame in collect(&mut owner, head, false) {
                let proof = CaptureWindowPlan::interior_publication_band_for_geometry(
                    &frame, rate, window_sec, step_sec,
                );
                if (window_sec, step_sec) == (9, 3) {
                    assert_eq!(
                        proof,
                        CaptureWindowPlan::interior_publication_band(&frame, rate)
                    );
                }
                if frame.sample_start == 0 {
                    assert_eq!(proof, None, "the first frame owns a different band");
                } else {
                    assert_eq!(proof, Some(owner.publication_band(&frame, head, false)));
                    let mut shifted = frame.clone();
                    shifted.sample_start += 1;
                    shifted.sample_end += 1;
                    assert_eq!(
                        CaptureWindowPlan::interior_publication_band_for_geometry(
                            &shifted, rate, window_sec, step_sec
                        ),
                        None
                    );
                    let mut partial = frame.clone();
                    partial.sample_end -= 1;
                    assert_eq!(
                        CaptureWindowPlan::interior_publication_band_for_geometry(
                            &partial, rate, window_sec, step_sec
                        ),
                        None
                    );
                    assert_eq!(
                        CaptureWindowPlan::interior_publication_band_for_geometry(
                            &frame, 0, window_sec, step_sec
                        ),
                        None
                    );
                }
            }
        }
    }
    let overflow = TailSampleRange {
        session: "overflow".into(),
        capture_epoch: 1,
        sample_start: u64::MAX,
        sample_end: u64::MAX,
    };
    assert_eq!(
        CaptureWindowPlan::interior_publication_band(&overflow, 1),
        None
    );
}

#[test]
fn forward_publication_tiles_capture_without_context_overlap() {
    for rate in [100_u32, 16_000, 48_000] {
        for milliseconds in [10_u64, 5990, 8990, 9000, 9010, 12000, 12010, 25000] {
            let end = u64::from(rate) * milliseconds / 1000;
            let mut owner = plan(rate);
            let frames = collect(&mut owner, end, true);
            let mut bands = frames
                .iter()
                .rev()
                .map(|frame| {
                    let band = owner.publication_band(frame, end, true);
                    assert!(frame.sample_start <= band.0 && band.1 <= frame.sample_end);
                    band
                })
                .collect::<Vec<_>>();
            bands.sort_unstable();
            let mut cursor = 0;
            for (start, stop) in bands {
                assert_eq!(start, cursor, "rate={rate} duration={milliseconds}");
                assert!(stop > start);
                cursor = stop;
            }
            assert_eq!(cursor, end);
            assert!(owner.next_due(end + u64::from(rate), true).is_none());
        }
    }
}

#[test]
fn exact_live_eof_publishes_only_the_unowned_tail_without_new_decode() {
    let mut owner = plan(100);
    let frames = collect(&mut owner, 1200, false);
    assert_eq!(bounds(&frames), [(0, 900), (300, 1200)]);
    let live = frames
        .iter()
        .map(|frame| owner.publication_band(frame, 1200, false))
        .collect::<Vec<_>>();
    assert_eq!(live, [(0, 600), (600, 900)]);
    assert!(collect(&mut owner, 1200, true).is_empty());
    let last = frames.last().unwrap();
    let terminal = owner.publication_band(last, 1200, true);
    assert_eq!(terminal, (600, 1200));
    assert_eq!((live.last().unwrap().1, terminal.1), (900, 1200));
}

#[test]
fn publication_midpoint_has_one_owner_on_both_sides_of_the_seam() {
    let mut owner = plan(100);
    let frames = collect(&mut owner, 1500, true);
    for (start, end) in [(570_u64, 629_u64), (570, 630), (571, 631), (890, 910)] {
        let midpoint = start + (end - start) / 2;
        let owning = frames
            .iter()
            .filter(|frame| {
                let (left, right) = owner.publication_band(frame, 1500, true);
                left <= midpoint && midpoint < right
            })
            .collect::<Vec<_>>();
        assert_eq!(owning.len(), 1, "{start}..{end}");
        assert!(owning[0].sample_start <= start && end <= owning[0].sample_end);
    }
}

#[test]
fn direct_mode_publication_keeps_every_sample_of_each_disjoint_frame() {
    let mut owner = plan(100);
    owner.set_non_overlapping_publications();
    let frames = collect(&mut owner, 2050, true);
    assert_eq!(bounds(&frames), [(0, 900), (900, 1800), (1800, 2050)]);
    for frame in frames {
        assert_eq!(
            owner.publication_band(&frame, 2050, true),
            (frame.sample_start, frame.sample_end)
        );
    }
}

fn plan(rate: u32) -> CaptureWindowPlan {
    CaptureWindowPlan::new("capture-plan-proof".into(), 4, rate)
}

fn collect(plan: &mut CaptureWindowPlan, end: u64, stop: bool) -> Vec<TailSampleRange> {
    let mut out = Vec::new();
    while let Some(range) = plan.next_due(end, stop) {
        assert!(plan.account(&range), "offered work must be account-able");
        out.push(range);
        assert!(out.len() < 100, "work plan must advance");
    }
    out
}

fn bounds(ranges: &[TailSampleRange]) -> Vec<(u64, u64)> {
    ranges
        .iter()
        .map(|r| (r.sample_start, r.sample_end))
        .collect()
}

#[test]
fn fragmented_ingress_and_single_ingress_produce_the_same_pcm_work() {
    let mut fragmented = plan(100);
    let mut ranges = Vec::new();
    for end in [
        1, 173, 600, 899, 900, 933, 1199, 1200, 1781, 2100, 2499, 2500,
    ] {
        ranges.extend(collect(&mut fragmented, end, false));
    }
    ranges.extend(collect(&mut fragmented, 2500, true));
    let once = collect(&mut plan(100), 2500, true);
    assert_eq!(ranges, once);
    assert_eq!(
        bounds(&once),
        vec![
            (0, 900),
            (300, 1200),
            (600, 1500),
            (900, 1800),
            (1200, 2100),
            (1500, 2400),
            (1800, 2500)
        ]
    );
    let mut visits = vec![0_u8; 2500];
    for range in &once {
        assert_eq!(range.session, "capture-plan-proof");
        assert_eq!(range.capture_epoch, 4);
        for sample in range.sample_start..range.sample_end {
            visits[sample as usize] += 1;
        }
    }
    assert!(visits.iter().all(|n| (1..=3).contains(n)));
    assert_eq!(visits.iter().max(), Some(&3));
}

#[test]
fn exact_full_window_eof_has_no_repeated_tail_and_short_take_has_one_tail() {
    let mut exact = plan(100);
    let windows = collect(&mut exact, 2400, true);
    assert_eq!(windows.len(), 6);
    assert_eq!(bounds(&windows).last(), Some(&(1500, 2400)));
    assert!(exact.next_due(2400, true).is_none());
    assert!(exact.next_due(2400, false).is_none());
    for end in [1, 299, 300, 899] {
        let mut short = plan(100);
        assert!(short.next_due(end, false).is_none());
        assert_eq!(bounds(&collect(&mut short, end, true)), vec![(0, end)]);
        assert!(short.next_due(end, true).is_none());
    }
}

#[test]
fn blocked_transport_does_not_discard_reanchor_or_duplicate_due_work() {
    let mut owner = plan(100);
    let first = owner.next_due(900, false).unwrap();
    assert_eq!(owner.next_due(1700, false), Some(first.clone()));
    assert_eq!(owner.next_due(1700, true), Some(first.clone()));
    assert!(owner.account(&first));
    // An accepted call that fails has already consumed this work. No rewind.
    assert!(!owner.account(&first));
    assert_eq!(
        bounds(&collect(&mut owner, 1700, true)),
        vec![(300, 1200), (600, 1500), (900, 1700)]
    );
    assert!(owner.next_due(1700, true).is_none());
}

#[test]
fn frozen_eof_drains_queued_work_despite_later_counter_changes() {
    let mut owner = plan(100);
    let first = owner.next_due(900, false).unwrap();
    assert_eq!(owner.next_due(1700, true), Some(first.clone()));
    assert_eq!(owner.next_due(2500, true), Some(first.clone()));
    assert!(owner.account(&first));
    assert_eq!(
        bounds(&collect(&mut owner, 2500, true)),
        vec![(300, 1200), (600, 1500), (900, 1700)]
    );
    assert!(owner.is_finished());
    assert_eq!(owner.admission_horizon(), u64::MAX);
}

#[test]
fn regressed_stop_head_cannot_revoke_the_outstanding_offer() {
    let mut owner = plan(100);
    let first = owner.next_due(900, false).unwrap();
    assert!(owner.next_due(899, true).is_none());
    assert_eq!(owner.next_due(900, true), Some(first.clone()));
    assert!(owner.account(&first));
    assert!(owner.next_due(1200, true).is_none());
    assert!(owner.is_finished());
}

#[test]
fn foreign_wrong_unoffered_and_stale_coordinates_cannot_advance_the_plan() {
    let mut owner = plan(100);
    let candidate = TailSampleRange {
        session: "capture-plan-proof".into(),
        capture_epoch: 4,
        sample_start: 0,
        sample_end: 900,
    };
    assert!(!owner.account(&candidate));
    assert_eq!(owner.next_due(900, false), Some(candidate.clone()));
    let mut foreign = candidate.clone();
    foreign.capture_epoch += 1;
    assert!(!owner.account(&foreign));
    foreign = candidate.clone();
    foreign.session = "different-capture".into();
    assert!(!owner.account(&foreign));
    foreign = candidate.clone();
    foreign.sample_start += 1;
    assert!(!owner.account(&foreign));
    assert!(owner.next_due(899, false).is_none());
    assert_eq!(owner.next_due(900, false), Some(candidate.clone()));
    assert!(owner.account(&candidate));
    assert!(owner.next_due(900, true).is_none());
    assert!(
        owner.next_due(1200, true).is_none(),
        "EOF cannot reopen capture"
    );
}

#[test]
fn grid_uses_original_sample_rate_and_preserves_half_open_three_visit_bound() {
    for rate in [1, 16000, 44100, 48000] {
        let mut owner = plan(rate);
        let r = u64::from(rate);
        let windows = collect(&mut owner, 25 * r + 1, true);
        assert_eq!(windows.len(), 7);
        for (index, range) in windows.iter().enumerate() {
            assert_eq!(range.sample_start, index as u64 * 3 * r);
            assert_eq!(
                range.sample_end,
                (range.sample_start + 9 * r).min(25 * r + 1)
            );
        }
        for sample in [
            0,
            3 * r - 1,
            3 * r,
            6 * r,
            9 * r - 1,
            9 * r,
            18 * r,
            24 * r,
            25 * r,
        ] {
            let visits = windows
                .iter()
                .filter(|range| range.sample_start <= sample && sample < range.sample_end)
                .count();
            assert!((1..=3).contains(&visits), "rate {rate}, sample {sample}");
        }
    }
    assert!(plan(0).next_due(100, true).is_none());
}

// Integrator-authored tests for the same production capture planner.
#[test]
fn direct_windows_own_all_pcm_once_including_short_stop_tail() {
    for duration in [1_u64, 8, 9, 10, 18, 24] {
        let rate = 16_000_u64;
        let end = duration * rate;
        let mut plan = CaptureWindowPlan::new("direct-window".into(), 7, rate as u32);
        plan.set_non_overlapping_publications();
        let mut cursor = 0;
        while let Some(range) = plan.next_due(end, true) {
            assert_eq!(range.sample_start, cursor);
            assert!(range.sample_end > range.sample_start);
            assert!(range.sample_end <= end);
            assert_eq!(
                plan.next_due(end + rate, true),
                Some(range.clone()),
                "Stop freezes capture; backpressure retains the exact offer"
            );
            cursor = range.sample_end;
            assert!(plan.account(&range));
        }
        assert_eq!(cursor, end, "no short recording or trailing PCM lost");
        assert!(plan.is_finished());
    }
}

#[test]
fn direct_windows_do_not_republish_live_pcm_at_stop() {
    let rate = 16_000_u64;
    let mut plan = CaptureWindowPlan::new("direct-live-stop".into(), 7, rate as u32);
    plan.set_non_overlapping_publications();
    let first = plan.next_due(9 * rate, false).unwrap();
    assert_eq!((first.sample_start, first.sample_end), (0, 9 * rate));
    assert!(plan.account(&first));
    assert!(plan.next_due(10 * rate, false).is_none());
    let tail = plan.next_due(10 * rate, true).unwrap();
    assert_eq!((tail.sample_start, tail.sample_end), (9 * rate, 10 * rate));
    assert!(plan.account(&tail));
    assert!(plan.next_due(10 * rate, true).is_none());
    assert!(plan.is_finished());
}

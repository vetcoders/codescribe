import Foundation
import OSLog
import Observation

/// The one Swift owner of acoustic-admission readiness: whether the
/// controller's acoustic admission (`app/controller/admission.rs`) would let
/// the next take's occurrences qualify. It is not a full answer to "can a take
/// be transcribed right now"; two cases are outside it:
/// - a fresh profile with no calibration while `seal_ledger_enabled` is false:
///   admission then returns `Ok` without a calibration, so this store reads
///   ready;
/// - a missing Speech Recognition grant: the controller emits no admission
///   code for it, so `admission_speech_recognition_unavailable`, which
///   `AdmissionRefusalCopy` can word, never reaches this store.
///
/// The controller's acoustic admission decides; this store only remembers the
/// last verdict it was told about so three surfaces can say the same thing:
/// the overlay footer chip while a take is live, the overlay toast, and the
/// tray row with its direct calibration action. Nothing here polls, opens
/// Settings, raises a window or takes focus.
///
/// Inputs, and nothing else:
/// - presentation statuses: `transcription_unavailable`,
///   `channel_admission_refused` and an `admission_refused` carrying a
///   calibration or seal code block it; `calibration_succeeded` clears a
///   calibration blocker only; both calibration outcomes re-read admission;
/// - `refresh()`: one `admissionReadiness()` read, called at app start, when
///   the tray panel opens, after a Settings or Quick Settings write
///   (`ConfigurationInvalidation.settingsWritten`), after a permission
///   re-probe in Settings or setup, and when a take starts with no blocker
///   status of its own while the verdict is blocked. Every call follows an
///   event; there is no timer.
@MainActor
@Observable
final class TranscriptionReadinessStore {
  enum State: Equatable, Sendable {
    case ready
    /// `code` is the controller's admission blocker code (`admission_*`).
    case blocked(code: String)
  }

  typealias Probe = @Sendable () async throws -> CsAdmissionReadiness

  private(set) var state: State = .ready

  /// Admission codes an `admission_refused` status can carry that mean takes
  /// cannot be transcribed until the user repairs Settings › Audio.
  static let blockingRefusalCodes: Set<String> = AdmissionCode.calibration.union([
    "admission_seal_lane_disarmed", "admission_seal_vad_unavailable",
  ])

  /// Called after the verdict changes, for a surface that is not a SwiftUI
  /// view (the status-bar item).
  @ObservationIgnored var onChange: (() -> Void)?
  @ObservationIgnored private let probe: Probe?
  /// Bumped by every applied verdict. A readiness read started before a newer
  /// verdict arrived is older evidence and is dropped.
  @ObservationIgnored private var revision: UInt64 = 0
  /// The admission read whose answer the store is waiting for, or nil. Every
  /// `refresh()` follows an event (a Settings write, a grant, a take start),
  /// so the latest request asks the freshest question: a newer request
  /// replaces this one, and an older read that finishes first is dropped
  /// instead of recording an answer from before that event. Cleared when it
  /// finishes. Set synchronously by `refresh()`, so a caller can tell whether
  /// a read was requested without waiting for its asynchronous answer.
  @ObservationIgnored private(set) var pendingRead: Task<Void, Never>?
  /// Identifies `pendingRead`; bumped by every request.
  @ObservationIgnored private var pendingReadID: UInt64 = 0
  @ObservationIgnored private let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.vetcoders.codescribe",
    category: "transcription-readiness")

  /// Without a probe `refresh()` does nothing: tests and previews never reach
  /// the core.
  init(probe: Probe? = nil) {
    self.probe = probe
  }

  var blockedCode: String? {
    if case .blocked(let code) = state { return code }
    return nil
  }

  var isBlocked: Bool { blockedCode != nil }

  /// Fold one presentation status into the verdict.
  func apply(_ event: CsPresentationStatusEvent) {
    switch event.kind {
    case "transcription_unavailable", "channel_admission_refused":
      record(.blocked(code: event.code))
    case "admission_refused" where Self.blockingRefusalCodes.contains(event.code):
      record(.blocked(code: event.code))
    case "calibration_succeeded":
      // A calibration proves the calibration, nothing else: a seal or device
      // blocker stays up until the controller's own verdict says otherwise.
      if let code = blockedCode, AdmissionCode.calibration.contains(code) { record(.ready) }
      refresh()
    case "calibration_failed":
      refresh()
    default:
      break
    }
  }

  /// Re-read the controller's admission once. Opens no stream. The answer is
  /// recorded only if this is still the latest read requested and no newer
  /// verdict arrived while it was in flight.
  @discardableResult
  func refresh() -> Task<Void, Never>? {
    guard let probe else { return nil }
    let startedAt = revision
    pendingReadID &+= 1
    let readID = pendingReadID
    let read = Task { [weak self] in
      let verdict: CsAdmissionReadiness?
      do {
        verdict = try await probe()
      } catch {
        self?.logger.error(
          "admission readiness read failed: \(error.localizedDescription, privacy: .public)")
        verdict = nil
      }
      guard let self, self.pendingReadID == readID else { return }
      self.pendingRead = nil
      guard let verdict, self.revision == startedAt else { return }
      self.record(verdict.ready ? .ready : .blocked(code: verdict.code))
    }
    pendingRead = read
    return read
  }

  private func record(_ next: State) {
    revision &+= 1
    guard state != next else { return }
    state = next
    onChange?()
  }
}

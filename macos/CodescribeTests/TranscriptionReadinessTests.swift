import XCTest

@testable import Codescribe

@MainActor
final class TranscriptionReadinessTests: XCTestCase {
  private let en = Locale(identifier: "en")
  private let pl = Locale(identifier: "pl")

  private func status(kind: String, code: String) -> CsPresentationStatusEvent {
    CsPresentationStatusEvent(
      schema: "codescribe.presentation-status.v1",
      emittedAt: "2026-11-13T00:00:00Z",
      sessionId: kind == "channel_admission_refused" ? "agent-channel-1-refused-1" : nil,
      kind: kind,
      code: code,
      statusLabel: kind,
      headline: kind,
      message: "diagnostic",
      isError: kind != "calibration_succeeded",
      terminal: kind != "transcription_unavailable",
      calibrationVersion: nil
    )
  }

  // MARK: Owner

  func testStatusesBlockAndCalibrationSuccessClears() {
    let store = TranscriptionReadinessStore()
    XCTAssertEqual(store.state, .ready)

    store.apply(status(kind: "transcription_unavailable", code: "admission_calibration_unusable"))
    XCTAssertEqual(store.state, .blocked(code: "admission_calibration_unusable"))

    store.apply(status(kind: "calibration_succeeded", code: "calibration_succeeded"))
    XCTAssertEqual(store.state, .ready)

    store.apply(status(kind: "admission_refused", code: "admission_calibration_missing"))
    XCTAssertEqual(store.state, .blocked(code: "admission_calibration_missing"))

    store.apply(status(kind: "calibration_succeeded", code: "calibration_succeeded"))
    store.apply(status(kind: "admission_refused", code: "admission_speech_recognition_unavailable"))
    XCTAssertEqual(
      store.state, .ready, "a refusal outside calibration and seal is not a readiness notice")
  }

  /// A calibration proves the calibration only. A speech-detection blocker
  /// stays up through a successful calibration, and through the re-read while
  /// the controller still reports it.
  func testCalibrationSuccessNeverClearsABlockerItDoesNotRepair() async {
    var verdict = CsAdmissionReadiness.sampleMissing
    verdict.code = "admission_seal_vad_unavailable"
    let vadBlocked = verdict
    let store = TranscriptionReadinessStore(probe: { vadBlocked })
    store.apply(status(kind: "transcription_unavailable", code: "admission_seal_vad_unavailable"))
    var changes = 0
    store.onChange = { changes += 1 }

    store.apply(status(kind: "calibration_succeeded", code: "calibration_succeeded"))
    XCTAssertEqual(
      store.state, .blocked(code: "admission_seal_vad_unavailable"),
      "never ready between the calibration and the controller's verdict")
    await store.refresh()?.value
    XCTAssertEqual(store.state, .blocked(code: "admission_seal_vad_unavailable"))
    XCTAssertEqual(changes, 0, "the surfaces were never told it was ready")
  }

  func testRefreshReadsAdmissionWithoutPolling() async {
    let blocked = TranscriptionReadinessStore(probe: { .sampleMissing })
    await blocked.refresh()?.value
    XCTAssertEqual(blocked.state, .blocked(code: "admission_calibration_missing"))

    let ready = TranscriptionReadinessStore(probe: { .sampleGranted })
    ready.apply(status(kind: "channel_admission_refused", code: "admission_calibration_refused"))
    await ready.refresh()?.value
    XCTAssertEqual(ready.state, .ready)

    XCTAssertNil(TranscriptionReadinessStore().refresh(), "no probe, no core read")
  }

  /// A verdict that arrives while a readiness read is in flight is newer
  /// evidence than that read.
  func testReadStartedBeforeANewerStatusIsDropped() async {
    let store = TranscriptionReadinessStore(probe: { .sampleGranted })
    let read = store.refresh()
    store.apply(status(kind: "transcription_unavailable", code: "admission_calibration_refused"))
    await read?.value
    XCTAssertEqual(store.state, .blocked(code: "admission_calibration_refused"))
  }

  // MARK: Tray

  func testTrayExposesTheNoticeAndItsRepairOnlyWhileBlocked() throws {
    let store = TranscriptionReadinessStore()
    let model = TrayViewModel(readiness: store)
    XCTAssertNil(model.transcriptionNotice)

    store.apply(status(kind: "channel_admission_refused", code: "admission_calibration_refused"))
    let notice = try XCTUnwrap(model.transcriptionNotice)
    XCTAssertEqual(notice.code, "admission_calibration_refused")
    XCTAssertEqual(notice, TranscriptionReadinessNotice(code: "admission_calibration_refused"))

    var intents: [TrayIntent] = []
    var settingsOpened = 0
    model.onIntent = { intents.append($0) }
    model.openTranscriptionRepair { settingsOpened += 1 }
    XCTAssertEqual(settingsOpened, 1)
    XCTAssertEqual(
      SettingsDeepLink.shared.consume(),
      SettingsDeepLinkTarget(section: .audio, anchor: .audioReadiness))
    XCTAssertEqual(intents.count, 1)
    guard let intent = intents.first, case .closeTray = intent else {
      return XCTFail("the tray steps aside")
    }

    store.apply(status(kind: "calibration_succeeded", code: "calibration_succeeded"))
    XCTAssertNil(model.transcriptionNotice)
  }

  func testTrayNoticeCopyInBothLanguages() {
    let calibration = TranscriptionReadinessNotice(code: "admission_calibration_unusable", locale: en)
    XCTAssertEqual(calibration.title, "Microphone needs recalibration")
    XCTAssertEqual(calibration.actionTitle, "Calibrate microphone")

    let polish = TranscriptionReadinessNotice(code: "admission_calibration_unusable", locale: pl)
    XCTAssertEqual(polish.title, "Wymagana ponowna kalibracja mikrofonu")
    XCTAssertEqual(
      TranscriptionReadinessNotice(code: "admission_calibration_missing", locale: pl).title,
      "Wymagana jest kalibracja mikrofonu")
    XCTAssertEqual(polish.actionTitle, "Kalibruj mikrofon")

    let seal = TranscriptionReadinessNotice(code: "admission_seal_lane_disarmed", locale: en)
    XCTAssertEqual(seal.actionTitle, "Open Audio settings")
  }

  // MARK: Copy

  func testUnavailableHeadlineIsDerivedFromTheCode() {
    for code in ["admission_calibration_refused", "admission_calibration_unusable"] {
      XCTAssertEqual(
        AdmissionRefusalCopy.unavailableHeadline(code: code, locale: en),
        "Microphone needs recalibration")
      XCTAssertEqual(
        AdmissionRefusalCopy.unavailableHeadline(code: code, locale: pl),
        "Wymagana ponowna kalibracja mikrofonu")
    }
    for code in ["admission_calibration_missing", "admission_calibration_no_profile"] {
      XCTAssertEqual(
        AdmissionRefusalCopy.unavailableHeadline(code: code, locale: en),
        "Microphone calibration required")
      XCTAssertEqual(
        AdmissionRefusalCopy.unavailableHeadline(code: code, locale: pl),
        "Wymagana jest kalibracja mikrofonu")
    }
    for code in ["admission_seal_lane_disarmed", "admission_seal_vad_unavailable"] {
      XCTAssertEqual(
        AdmissionRefusalCopy.unavailableHeadline(code: code, locale: en),
        AdmissionRefusalCopy.headline(code: code, fallback: "wire", locale: en))
    }
    XCTAssertEqual(
      AdmissionRefusalCopy.unavailableHeadline(code: "admission_unknown", locale: en),
      "Transcription unavailable")
    XCTAssertEqual(
      AdmissionRefusalCopy.unavailableHeadline(code: "admission_unknown", locale: pl),
      "Transkrypcja niedostępna")
    XCTAssertEqual(AdmissionRefusalCopy.messageNotSent(locale: en), "Message not sent")
    XCTAssertEqual(AdmissionRefusalCopy.messageNotSent(locale: pl), "Nie wysłano wiadomości")
  }

  func testLiveTakeChipNeverSaysRecordingFailed() {
    let chip = OverlayWarningCopy.transcriptionUnavailable(code: "admission_calibration_refused")
    XCTAssertEqual(chip.owner, .microphone, "the calibration button applies")
    XCTAssertEqual(
      chip.chip, AdmissionRefusalCopy.unavailableHeadline(code: "admission_calibration_refused"))
    XCTAssertFalse(chip.sentence.localizedCaseInsensitiveContains("failed"))
  }

  /// A pulsing agent dot repaints the menu bar corner; while the readiness
  /// warning holds that corner the pulse must not run, and it resumes after.
  func testWarningMarkStopsTheMenuBarPulseAndReadyResumesIt() {
    XCTAssertFalse(MenuBarStatusImage.pulseIsDue(pulses: true, warning: true))
    XCTAssertTrue(MenuBarStatusImage.pulseIsDue(pulses: true, warning: false))
    XCTAssertFalse(MenuBarStatusImage.pulseIsDue(pulses: false, warning: false))
    XCTAssertFalse(MenuBarStatusImage.pulseIsDue(pulses: false, warning: true))
  }

  /// The warning mark is drawn instead of a dot and yields a different image.
  func testWarningMarkIsNotADot() throws {
    let base = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
      NSColor.black.setFill()
      rect.fill()
      return true
    }
    let dotted = MenuBarStatusImage.make(base: base, dot: .systemYellow)
    let warned = MenuBarStatusImage.make(base: base, dot: .systemYellow, warning: true)
    XCTAssertNotEqual(
      try XCTUnwrap(dotted.tiffRepresentation), try XCTUnwrap(warned.tiffRepresentation))
    XCTAssertFalse(warned.isTemplate)
  }
}

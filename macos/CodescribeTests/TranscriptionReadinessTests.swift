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

  /// A request is visible at once, before its answer: a newer request
  /// replaces the pending read, and the pending read is cleared when it
  /// finishes.
  func testPendingReadIsTheLatestRequest() async throws {
    let store = TranscriptionReadinessStore(probe: { .sampleMissing })
    XCTAssertNil(store.pendingRead)

    let older = try XCTUnwrap(store.refresh())
    XCTAssertEqual(store.pendingRead, older)
    let newer = try XCTUnwrap(store.refresh())
    XCTAssertEqual(store.pendingRead, newer, "the newer request replaces the older")

    await older.value
    await newer.value
    XCTAssertNil(store.pendingRead)
    XCTAssertEqual(store.state, .blocked(code: "admission_calibration_missing"))

    let unprobed = TranscriptionReadinessStore()
    unprobed.refresh()
    XCTAssertNil(unprobed.pendingRead, "no probe, no request")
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
    let calibration = TranscriptionReadinessNotice(
      code: "admission_calibration_unusable", locale: en)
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

  // MARK: Tray composition

  private let allTrayKinds: [CsTrayStatusKind] = [
    .starting, .idle, .listening, .processing, .success, .error, .thermal, .hotkeyConflict,
  ]

  /// Without a blocker the readiness input changes nothing; with one, the
  /// resting phrases ("Ready", "Done!") are withdrawn, as the resting pill is,
  /// and every other status keeps its own phrase beside the blocker.
  func testMenuBarTooltipComposesReadinessWithTheTrayStatus() {
    let blocker = "Microphone calibration required"

    for kind in allTrayKinds {
      let store = TrayStatusStore.preview(kind: kind)
      XCTAssertEqual(
        store.menuBarTooltip(transcriptionBlocker: nil), store.tooltip,
        "no blocker leaves the tooltip as it was for \(kind)")
    }

    let resting: [(CsTrayStatusKind, String)] = [(.idle, "Ready"), (.success, "Done!")]
    for (kind, phrase) in resting {
      let tooltip = TrayStatusStore.preview(kind: kind)
        .menuBarTooltip(transcriptionBlocker: blocker)
      XCTAssertTrue(tooltip.contains(blocker), "\(kind) names the blocker: \(tooltip)")
      XCTAssertFalse(tooltip.contains(phrase), "\(phrase) would read as ready: \(tooltip)")
    }

    // The tooltip and the header pill withdraw the same kinds: a kind keeps
    // its own line above the blocker exactly when it keeps its pill.
    for kind in allTrayKinds {
      let store = TrayStatusStore.preview(kind: kind)
      let keepsOwnPhrase = store.menuBarTooltip(transcriptionBlocker: blocker).contains("\n")
      XCTAssertEqual(
        keepsOwnPhrase, store.showsHeaderPill(transcriptionBlocked: true),
        "\(kind): tooltip and pill agree")
    }

    let separate: [(CsTrayStatusKind, String)] = [
      (.hotkeyConflict, "Hotkey conflict"),
      (.error, "Backend unavailable!"),
      (.thermal, "Thermal throttling"),
      (.listening, "Recording..."),
    ]
    for (kind, phrase) in separate {
      let tooltip = TrayStatusStore.preview(kind: kind)
        .menuBarTooltip(transcriptionBlocker: blocker)
      XCTAssertTrue(tooltip.contains(phrase), "\(kind) keeps its own phrase: \(tooltip)")
      XCTAssertTrue(tooltip.contains(blocker), "\(kind) still names the blocker: \(tooltip)")
    }
  }

  /// A resting pill would read as ready while takes cannot be transcribed, so
  /// only idle and success step aside, and only while blocked.
  func testHeaderPillStepsAsideOnlyForRestingKindsWhileBlocked() {
    for kind in allTrayKinds {
      let store = TrayStatusStore.preview(kind: kind)
      XCTAssertTrue(
        store.showsHeaderPill(transcriptionBlocked: false),
        "\(kind) always shows its pill when nothing blocks transcription")
      let restingKind = kind == .idle || kind == .success
      XCTAssertEqual(
        store.showsHeaderPill(transcriptionBlocked: true), !restingKind,
        "\(kind) while blocked")
    }
  }

  /// The tray view draws the status row from `showsDetailStatusRow` alone and
  /// the notice row from the readiness owner, so a warning kind and a blocker
  /// are both on screen. This checks what the view reads, not the render.
  func testWarningStatusRowCoexistsWithTheReadinessNotice() {
    let readiness = TranscriptionReadinessStore()
    let model = TrayViewModel(readiness: readiness)
    readiness.apply(
      status(kind: "transcription_unavailable", code: "admission_calibration_missing"))
    XCTAssertNotNil(model.transcriptionNotice)

    for kind in [CsTrayStatusKind.hotkeyConflict, .error, .thermal] {
      let store = TrayStatusStore.preview(kind: kind)
      XCTAssertTrue(store.showsDetailStatusRow, "\(kind) keeps its row beside the notice")
      XCTAssertTrue(
        store.showsHeaderPill(transcriptionBlocked: model.transcriptionNotice != nil),
        "\(kind) keeps its pill beside the notice")
    }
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

  // MARK: - Menu bar warning indicator

  /// A mark that is one opaque colour, standing in for any application icon.
  private func coloredMark(_ color: NSColor, side: CGFloat = 18) -> NSImage {
    let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
      color.setFill()
      rect.fill()
      return true
    }
    image.isTemplate = false
    return image
  }

  /// A template glyph that fills only part of its box.
  private func templateMark(side: CGFloat = 18) -> NSImage {
    let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(ovalIn: rect.insetBy(dx: 3, dy: 3)).fill()
      return true
    }
    image.isTemplate = true
    return image
  }

  /// The image at one pixel per point, drawn under `appearance`.
  private func pixels(
    _ image: NSImage, appearance name: NSAppearance.Name = .aqua
  ) throws -> NSBitmapImageRep {
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(image.size.width.rounded(.up)),
        pixelsHigh: Int(image.size.height.rounded(.up)), bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
        bitsPerPixel: 0))
    rep.size = image.size
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
    try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = context
      image.draw(in: CGRect(origin: .zero, size: image.size))
      NSGraphicsContext.restoreGraphicsState()
    }
    return rep
  }

  private struct Pixel: Equatable {
    let red: Int
    let green: Int
    let blue: Int
    let alpha: Int
  }

  private func pixel(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> Pixel {
    var raw = [Int](repeating: 0, count: 4)
    rep.getPixel(&raw, atX: x, y: y)
    return Pixel(red: raw[0], green: raw[1], blue: raw[2], alpha: raw[3])
  }

  /// Columns that hold any ink, as a closed range, or nil for an empty image.
  private func inkColumns(_ rep: NSBitmapImageRep, from start: Int) -> ClosedRange<Int>? {
    let columns = (start..<rep.pixelsWide).filter { x in
      (0..<rep.pixelsHigh).contains { y in pixel(rep, x, y).alpha > 0 }
    }
    guard let first = columns.first, let last = columns.last else { return nil }
    return first...last
  }

  /// Without a warning the image is the mark exactly as it was made.
  func testNoWarningLeavesTheMenuBarMarkAsItWas() throws {
    for base in [coloredMark(.systemBlue), coloredMark(.systemPurple, side: 22)] {
      let plain = MenuBarStatusImage.make(base: base, dot: nil)
      XCTAssertEqual(plain.size, base.size)
      XCTAssertEqual(
        try XCTUnwrap(plain.tiffRepresentation), try XCTUnwrap(base.tiffRepresentation))
    }
  }

  /// The warning takes its own width to the right of the mark. Every pixel of
  /// the mark, activity dot included, is the pixel it was without the warning,
  /// whatever the mark is.
  func testWarningStandsBesideTheMarkAndLeavesEveryMarkPixelAlone() throws {
    let marks: [(NSImage, NSColor?)] = [
      (coloredMark(.systemBlue), nil),
      (coloredMark(.systemPurple, side: 22), .systemRed),
      (templateMark(), nil),
      (templateMark(), .systemYellow),
    ]
    for (base, dot) in marks {
      let plain = try pixels(MenuBarStatusImage.make(base: base, dot: dot))
      let warnedImage = MenuBarStatusImage.make(base: base, dot: dot, warning: true)
      let warned = try pixels(warnedImage)
      XCTAssertEqual(warned.pixelsHigh, plain.pixelsHigh)
      XCTAssertGreaterThan(warned.pixelsWide, plain.pixelsWide)
      for x in 0..<plain.pixelsWide {
        for y in 0..<plain.pixelsHigh where pixel(plain, x, y) != pixel(warned, x, y) {
          XCTFail("mark pixel (\(x), \(y)) changed under the warning")
          return
        }
      }
      let gap = Int(MenuBarWarningIndicator.gap)
      for x in plain.pixelsWide..<(plain.pixelsWide + gap) {
        for y in 0..<warned.pixelsHigh {
          XCTAssertEqual(pixel(warned, x, y).alpha, 0, "the gap beside the mark stays clear")
        }
      }
      let ink = try XCTUnwrap(inkColumns(warned, from: plain.pixelsWide + gap))
      XCTAssertGreaterThanOrEqual(ink.count, 8, "the symbol is wide enough to read as a shape")
    }
  }

  /// The warning carries no hue: beside a coloured mark it is the label
  /// colour of the appearance it is drawn under, dark ink on a light bar and
  /// light ink on a dark one; beside a template mark the whole image stays a
  /// template for the menu bar to tint.
  func testWarningIsMonochromeAndFollowsTheAppearance() throws {
    let warned = MenuBarStatusImage.make(
      base: coloredMark(.systemBlue), dot: .systemYellow, warning: true)
    XCTAssertFalse(warned.isTemplate)
    var brightness: [NSAppearance.Name: Int] = [:]
    for name in [NSAppearance.Name.aqua, .darkAqua] {
      let rep = try pixels(warned, appearance: name)
      let start = 18 + Int(MenuBarWarningIndicator.gap)
      var inked = 0
      var sum = 0
      for x in start..<rep.pixelsWide {
        for y in 0..<rep.pixelsHigh {
          let p = pixel(rep, x, y)
          // The label colour is translucent (alpha about 217), so the symbol's
          // core sits below 255; 150 still counts the core and drops the
          // antialiased edge.
          guard p.alpha > 150 else { continue }
          XCTAssertLessThanOrEqual(
            max(p.red, p.green, p.blue) - min(p.red, p.green, p.blue), 12,
            "warning pixel (\(x), \(y)) is tinted")
          if name == .darkAqua {
            // The bitmap is premultiplied: pure white at this alpha has every
            // component equal to the alpha, and a translucent label colour
            // leaves no opaque pixel. A black layer left under the fill
            // (`.sourceAtop`) gives alpha 255 with components near 217.
            for component in [p.red, p.green, p.blue] {
              XCTAssertLessThanOrEqual(
                abs(component - p.alpha), 4,
                "warning pixel (\(x), \(y)) is not pure label colour")
            }
            XCTAssertLessThan(p.alpha, 250, "warning pixel (\(x), \(y)) is opaque")
          }
          inked += 1
          sum += (p.red + p.green + p.blue) / 3
        }
      }
      XCTAssertGreaterThan(inked, 20, "the symbol was drawn")
      brightness[name] = sum / max(inked, 1)
    }
    XCTAssertLessThan(try XCTUnwrap(brightness[.aqua]), 90)
    XCTAssertGreaterThan(try XCTUnwrap(brightness[.darkAqua]), 165)

    let template = MenuBarStatusImage.make(base: templateMark(), dot: nil, warning: true)
    XCTAssertTrue(template.isTemplate)
  }
}

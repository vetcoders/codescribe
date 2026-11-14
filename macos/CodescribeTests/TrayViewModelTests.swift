import AppKit
import XCTest

@testable import Codescribe

@MainActor
final class TrayViewModelTests: XCTestCase {
  func testOpenWidgetIsNavigationWithoutStartingDictationOrChangingPreferences() {
    let model = TrayViewModel(isRecording: true)
    var intents: [TrayIntent] = []
    var captureStarts = 0
    var preferenceChanges = 0
    model.onIntent = { intents.append($0) }
    model.onDictationStartRequested = { captureStarts += 1 }
    model.onOverlayPreferenceChanged = { preferenceChanges += 1 }
    model.onOpenWidget()
    XCTAssertEqual(intents.count, 1)
    guard case .openWidget = intents[0] else { return XCTFail("wrong navigation intent") }
    XCTAssertTrue(model.isRecording)
    XCTAssertEqual(captureStarts, 0)
    XCTAssertEqual(preferenceChanges, 0)
  }

  /// Maciej, 2026-10-14: after a start from the tray the panel stayed open over
  /// the overlay it had just raised.
  func testTrayStartAndStopCloseThePanelThatWouldCoverTheOverlay() async {
    let engine = MockTrayEngine()
    let model = TrayViewModel(engine: engine)
    var events: [String] = []
    model.onDictationStartRequested = { events.append("overlay") }
    model.onIntent = { intent in
      guard case .closeTray = intent else { return events.append("other") }
      events.append("close")
    }
    model.toggleDictationFromTray()
    XCTAssertEqual(events, ["overlay", "close"], "the overlay rises before the tray steps aside")
    for _ in 0..<100 where model.isStartingDictation { await Task.yield() }
    XCTAssertFalse(model.isStartingDictation)
    XCTAssertTrue(engine.recording)
    model.toggleDictationFromTray()
    XCTAssertEqual(events, ["overlay", "close", "close"], "a stop uncovers it too")
  }

  func testHoldBadgeCyclePersistsAndUpdatesTrayState() {
    let engine = TrackingTrayEngine(
      showDockIcon: true,
      overlayEnabled: true,
      pasteMode: .safe,
      autoFormatLevel: .correction,
      notesMode: false,
      startInAssistive: false,
      holdBadgeOption: .eight
    )
    let model = TrayViewModel(engine: engine)
    model.refreshStatus()
    XCTAssertEqual(model.holdBadgeOption, .eight)

    model.setHoldBadgeOption(.four)
    XCTAssertEqual(model.holdBadgeOption, .four)
    XCTAssertEqual(engine.holdBadgeWrites.last, .four)
  }

  func testHoldBadgeChangesSynchronizeTrayAndSettingsInBothDirections() {
    var persisted = CsSettings.sample
    persisted.holdIndicator = true
    persisted.holdBadgeSize = 8

    let trayEngine = TrackingTrayEngine(
      showDockIcon: true,
      overlayEnabled: true,
      pasteMode: .safe,
      autoFormatLevel: .correction,
      notesMode: false,
      startInAssistive: false,
      holdBadgeOption: .eight
    )
    trayEngine.holdBadgeReader = {
      HoldBadgeOption(
        indicatorEnabled: persisted.holdIndicator,
        size: persisted.holdBadgeSize
      )
    }
    trayEngine.holdBadgeWriteObserver = { option in
      persisted.holdIndicator = option != .off
      if let size = option.size { persisted.holdBadgeSize = size }
    }

    let settingsEngine = MockSettingsEngine(
      settingsLoader: { persisted },
      updateConfigManyObserver: { entries in
        for entry in entries {
          if entry.key == "HOLD_INDICATOR" {
            persisted.holdIndicator = entry.value == "1"
          } else if entry.key == "HOLD_BADGE_SIZE", let size = UInt32(entry.value) {
            persisted.holdBadgeSize = size
          }
        }
      },
      updateConfigObserver: { key, value in
        if key == "HOLD_INDICATOR" { persisted.holdIndicator = value == "1" }
      }
    )
    let tray = TrayViewModel(engine: trayEngine)
    let settings = SettingsViewModel(engine: settingsEngine, permissionProbe: MockPermissionProbe())
    tray.refreshStatus()
    settings.refresh()

    tray.setHoldBadgeOption(.four)
    settings.refresh()
    XCTAssertEqual(settings.holdBadgeOption, .four, "Settings must re-read persisted tray truth")

    settings.setHoldBadgeOption(.twelve)
    tray.refreshStatus()
    XCTAssertEqual(tray.holdBadgeOption, .twelve, "tray must re-read persisted Settings truth")
  }

  /// The tray's Auto Format row cycles the automatic wheel: Off → Correction →
  /// Smart → back to Off. One canonical order, no dead ends.
  func testAutoFormatLevelCyclesFullWheel() {
    XCTAssertEqual(FormattingPolicyOption.off.next, .correction)
    XCTAssertEqual(FormattingPolicyOption.correction.next, .smart)
    XCTAssertEqual(FormattingPolicyOption.smart.next, .off)
    XCTAssertEqual(FormattingPolicyOption.max.next, .off)
  }

  func testHoldBadgeRollingRowCyclesFiveObservedStatesBackToStart() {
    let engine = TrackingTrayEngine(
      showDockIcon: true,
      overlayEnabled: true,
      pasteMode: .safe,
      autoFormatLevel: .correction,
      notesMode: false,
      startInAssistive: false,
      holdBadgeOption: .off
    )
    let model = TrayViewModel(engine: engine)
    model.refreshStatus()

    var observed = [model.holdBadgeOption]
    for _ in 0..<4 {
      model.setHoldBadgeOption(model.holdBadgeOption.next)
      observed.append(model.holdBadgeOption)
    }

    XCTAssertEqual(observed, [.off, .four, .eight, .twelve, .off])
    XCTAssertEqual(engine.holdBadgeWrites, [.four, .eight, .twelve, .off])
  }

  func testDisclosureChevronUsesOneRightGlyphRotatedDownWhenExpanded() {
    switch TrayDisclosureChevron.icon {
    case .chevronRight:
      break
    default:
      XCTFail("Expandable tray rows must use the shared chevron.right glyph")
    }
    XCTAssertEqual(TrayDisclosureChevron.rotationDegrees(expanded: false), 0)
    XCTAssertEqual(TrayDisclosureChevron.rotationDegrees(expanded: true), 90)
  }

  /// Cold-open tray must not dump Notes / Quick settings / History open —
  /// product grew a wall of rows; default is collapsed-on-demand.
  func testTrayDisclosuresDefaultCollapsed() {
    let model = TrayViewModel()
    XCTAssertFalse(model.notesExpanded)
    XCTAssertFalse(model.diagnosticsExpanded)
    XCTAssertFalse(model.historyExpanded)
    XCTAssertFalse(model.quickSettingsExpanded)
  }

  func testTrayDisclosuresCollapseWhenPopoverCloses() {
    let model = TrayViewModel()
    model.notesExpanded = true
    model.diagnosticsExpanded = true
    model.historyExpanded = true
    model.quickSettingsExpanded = true

    model.collapseDisclosures()

    XCTAssertFalse(model.notesExpanded)
    XCTAssertFalse(model.diagnosticsExpanded)
    XCTAssertFalse(model.historyExpanded)
    XCTAssertFalse(model.quickSettingsExpanded)
  }

  func testTrayDisclosureSectionsOpenIndependently() {
    let model = TrayViewModel()

    model.toggleHistory()
    model.quickSettingsExpanded.toggle()
    model.notesExpanded.toggle()
    model.diagnosticsExpanded.toggle()

    XCTAssertTrue(model.historyExpanded)
    XCTAssertTrue(model.quickSettingsExpanded)
    XCTAssertTrue(model.notesExpanded)
    XCTAssertTrue(model.diagnosticsExpanded)

    model.toggleHistory()
    XCTAssertFalse(model.historyExpanded)
    XCTAssertTrue(model.quickSettingsExpanded, "closing one section leaves the others open")
  }

  func testStatusDotCompositesInsideGlyphBottomRightCorner() throws {
    let size = NSSize(width: 20, height: 20)
    let bounds = NSRect(origin: .zero, size: size)
    let dotRect = TrayStatusDotIcon.dotRect(in: bounds)

    XCTAssertEqual(
      dotRect.minX, bounds.minX + bounds.width * TrayStatusDotIcon.dotOriginXFraction,
      accuracy: 0.001)
    XCTAssertEqual(
      dotRect.minY, bounds.minY + bounds.height * TrayStatusDotIcon.dotOriginYFraction,
      accuracy: 0.001)
    XCTAssertTrue(bounds.contains(dotRect))

    let base = NSImage(size: size, flipped: false) { rect in
      NSColor.white.setFill()
      rect.fill()
      return true
    }
    base.isTemplate = true
    let dot = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
    let composite = TrayStatusDotIcon.composite(base: base, dot: dot)

    XCTAssertEqual(composite.size, size)
    XCTAssertFalse(composite.isTemplate)
    let representation = try XCTUnwrap(composite.tiffRepresentation)
    let bitmap = try XCTUnwrap(NSBitmapImageRep(data: representation))
    let center = CGPoint(x: dotRect.midX, y: dotRect.midY)
    // AppKit drawing uses a bottom-left origin; NSBitmapImageRep indexes
    // the TIFF rows top-down, so mirror the y-coordinate for sampling.
    let bitmapY = bitmap.pixelsHigh - 1 - Int(center.y)
    let sampledColor = try XCTUnwrap(bitmap.colorAt(x: Int(center.x), y: bitmapY))
    let sampled = try XCTUnwrap(sampledColor.usingColorSpace(.sRGB))
    XCTAssertGreaterThan(sampled.redComponent, 0.9)
    XCTAssertLessThan(sampled.greenComponent, 0.4)
    XCTAssertGreaterThan(sampled.blueComponent, 0.9)
    XCTAssertGreaterThan(sampled.alphaComponent, 0.95)
  }

  func testIdleMenuBarKeepsItsMonochromeCornerIndicator() throws {
    let image = MenuBarStatusImage.make(base: menuBarMark(), dot: nil)
    XCTAssertTrue(image.isTemplate)
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      let bitmap = try menuBarBitmap(menuBarArtwork(image), appearance: appearance)
      let rect = TrayStatusDotIcon.dotRect(in: NSRect(origin: .zero, size: image.size))
      let center = try menuBarColor(bitmap, image: image, at: CGPoint(x: rect.midX, y: rect.midY))
      XCTAssertGreaterThan(center.alphaComponent, 0.9, "Idle indicator must stay visible")
      XCTAssertEqual(center.redComponent, center.greenComponent, accuracy: 0.01)
      XCTAssertEqual(center.greenComponent, center.blueComponent, accuracy: 0.01)
    }
  }

  func testMenuBarIdleAndSuccessStayTemplateWhileActivityKeepsADot() throws {
    for kind in [
      CsTrayStatusKind.starting, .idle, .success, .error, .thermal, .hotkeyConflict,
    ] {
      let store = TrayStatusStore.preview(kind: kind, tone: kind == .error ? .critical : .neutral)
      XCTAssertNil(store.menuBarDotColor, "\(kind) should not decorate the menu bar")
      let image = MenuBarStatusImage.make(base: menuBarMark(), dot: nil)
      XCTAssertTrue(image.isTemplate)
      let bitmap = try menuBarBitmap(menuBarArtwork(image), appearance: .aqua)
      XCTAssertGreaterThan(menuBarMaxAlpha(bitmap), 0.5, "\(kind) mark has no ink")
      XCTAssertFalse(
        menuBarHasSaturatedPixel(bitmap), "\(kind) template mark carries a colored dot")
    }

    let plain = TrayStatusStore.preview(kind: .listening, tone: .active)
    let assistive = TrayStatusStore.preview(
      kind: .listening, tone: .active, indicatorMode: .assistive, assistive: true)
    XCTAssertNotEqual(plain.menuBarDotColor, assistive.menuBarDotColor)
    XCTAssertEqual(assistive.menuBarDotColor, CSColor.modeAgent)
    try assertActivityDot(plain, red: true)
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      let agent = try menuBarDotSample(assistive, appearance: appearance)
      XCTAssertGreaterThan(agent.alphaComponent, 0.9)
      XCTAssertGreaterThan(agent.blueComponent, agent.greenComponent)
    }

    let processing = TrayStatusStore.preview(kind: .processing, tone: .active)
    try assertActivityDot(processing, red: false)
    let light = try menuBarDotSample(processing, appearance: .aqua)
    let dark = try menuBarDotSample(processing, appearance: .darkAqua)
    XCTAssertGreaterThan(
      abs(light.redComponent - dark.redComponent)
        + abs(light.greenComponent - dark.greenComponent)
        + abs(light.blueComponent - dark.blueComponent),
      0.04,
      "processing dot should follow the appearance")

    let returning = TrayStatusStore.preview(kind: .listening, tone: .active)
    XCTAssertNotNil(returning.menuBarDotColor)
    returning.testingApply(kind: .idle, tone: .neutral, generation: 1)
    XCTAssertNil(returning.menuBarDotColor)
    let settled = MenuBarStatusImage.make(base: menuBarMark(), dot: nil)
    XCTAssertTrue(settled.isTemplate)
    XCTAssertFalse(
      menuBarHasSaturatedPixel(try menuBarBitmap(menuBarArtwork(settled), appearance: .darkAqua)))
  }

  /// The header pill already paints idle / success / listening / processing.
  /// A second "Status: Idle" row is the duplicate the operator saw; keep the
  /// extra row only for warning / critical kinds that need an attention banner.
  func testDetailStatusRowShowsOnlyForWarningAndCriticalKinds() {
    let cases: [(CsTrayStatusKind, Bool)] = [
      (.starting, false),
      (.idle, false),
      (.listening, false),
      (.processing, false),
      (.success, false),
      (.error, true),
      (.thermal, true),
      (.hotkeyConflict, true),
    ]
    for (kind, expected) in cases {
      XCTAssertEqual(
        TrayStatusStore.preview(kind: kind).showsDetailStatusRow,
        expected,
        "showsDetailStatusRow for \(String(describing: kind))"
      )
    }

    let idle = TrayStatusStore.preview(kind: .idle)
    XCTAssertEqual(idle.compactLabel, "Idle")
    XCTAssertFalse(idle.showsDetailStatusRow)
  }

  func testRefreshStatusReadsEntirePersistedTraySnapshot() {
    let engine = TrackingTrayEngine(
      showDockIcon: true,
      overlayEnabled: false,
      pasteMode: .comfort,
      autoFormatLevel: .smart,
      notesMode: false,
      startInAssistive: true
    )
    let model = TrayViewModel(engine: engine)
    model.showDockIcon = false
    model.overlayEnabled = true
    model.pasteMode = .off
    model.autoFormatLevel = .off
    model.notesModeEnabled = true
    model.startInAssistive = false

    model.refreshStatus()

    XCTAssertTrue(model.showDockIcon)
    XCTAssertFalse(model.overlayEnabled)
    XCTAssertEqual(model.pasteMode, .comfort)
    XCTAssertEqual(model.autoFormatLevel, .smart)
    XCTAssertFalse(model.notesModeEnabled)
    XCTAssertTrue(model.startInAssistive)
    XCTAssertEqual(engine.currentToggleReads, 1)
  }

  func testOverlayToggleResyncsToPersistedSettingsTruth() {
    let engine = TrackingTrayEngine(
      showDockIcon: true,
      overlayEnabled: false,
      pasteMode: .safe,
      autoFormatLevel: .correction,
      notesMode: false,
      startInAssistive: false
    )
    engine.persistOverlayWrites = false
    let model = TrayViewModel(engine: engine)
    model.refreshStatus()

    model.setOverlayEnabled(true)

    XCTAssertFalse(model.overlayEnabled)
    XCTAssertEqual(engine.quickToggleWrites, [.transcriptionOverlay])
    XCTAssertEqual(engine.currentToggleReads, 2)
  }

  func testOverlayToggleTellsTheOverlayOwnerAfterTheWriteLanded() {
    let engine = TrackingTrayEngine(
      showDockIcon: true,
      overlayEnabled: true,
      pasteMode: .safe,
      autoFormatLevel: .correction,
      notesMode: false,
      startInAssistive: false
    )
    let model = TrayViewModel(engine: engine)
    model.refreshStatus()
    var persistedAtNotice: [Bool] = []
    model.onOverlayPreferenceChanged = { persistedAtNotice.append(engine.overlayEnabled) }

    model.setOverlayEnabled(false)

    XCTAssertEqual(persistedAtNotice, [false], "one notice, after the preference is on disk")
    XCTAssertFalse(model.overlayEnabled)
  }

  func testPasteModeWriteReconcilesSuccessAndFailureToPersistedTruth() {
    for persists in [true, false] {
      let engine = TrackingTrayEngine(
        showDockIcon: true,
        overlayEnabled: true,
        pasteMode: .off,
        autoFormatLevel: .correction,
        notesMode: false,
        startInAssistive: false
      )
      engine.persistPasteModeWrites = persists
      let model = TrayViewModel(engine: engine)
      model.refreshStatus()

      model.setPasteMode(.comfort)

      XCTAssertEqual(model.pasteMode, persists ? .comfort : .off)
      XCTAssertEqual(engine.pasteModeWrites, [.comfort])
      XCTAssertEqual(engine.currentToggleReads, 2)
    }
  }

  /// The Quick settings row cycles Safe → Comfort → Off → Safe, one persisted
  /// write per click, each re-read from the engine.
  func testPasteModeRowCyclesThreeModesBackToStart() {
    let engine = TrackingTrayEngine(
      showDockIcon: true,
      overlayEnabled: true,
      pasteMode: .safe,
      autoFormatLevel: .correction,
      notesMode: false,
      startInAssistive: false
    )
    let model = TrayViewModel(engine: engine)
    model.refreshStatus()

    var observed: [CsPasteMode] = [model.pasteMode]
    for _ in 0..<3 {
      model.setPasteMode(model.pasteMode.next)
      observed.append(model.pasteMode)
    }

    XCTAssertEqual(observed, [.safe, .comfort, .off, .safe])
    XCTAssertEqual(engine.pasteModeWrites, [.comfort, .off, .safe])
    XCTAssertEqual(CsPasteMode.allModes.map(\.visibleName), ["Safe", "Comfort", "Off"])
  }

  func testAutoFormatWritesEveryNormalizedLevelAndReconcilesSuccess() {
    for level in FormattingPolicyOption.automaticCases {
      let engine = TrackingTrayEngine(
        showDockIcon: true,
        overlayEnabled: true,
        pasteMode: .safe,
        autoFormatLevel: level == .off ? .smart : .off,
        notesMode: false,
        startInAssistive: false
      )
      let model = TrayViewModel(engine: engine)
      model.refreshStatus()

      model.setAutoFormatLevel(level)

      XCTAssertEqual(model.autoFormatLevel, level)
      XCTAssertEqual(engine.autoFormatWrites, [level.rawValue])
      XCTAssertEqual(engine.currentToggleReads, 2)
    }
  }

  func testAutoFormatRejectedWritesKeepPersistedTruthForEveryLevel() {
    for level in FormattingPolicyOption.automaticCases {
      let persisted: FormattingPolicyOption = level == .off ? .smart : .off
      let engine = TrackingTrayEngine(
        showDockIcon: true,
        overlayEnabled: true,
        pasteMode: .safe,
        autoFormatLevel: persisted,
        notesMode: false,
        startInAssistive: false
      )
      engine.persistAutoFormatWrites = false
      let model = TrayViewModel(engine: engine)
      model.refreshStatus()

      model.setAutoFormatLevel(level)

      XCTAssertEqual(model.autoFormatLevel, persisted)
      XCTAssertEqual(engine.autoFormatWrites, [level.rawValue])
      XCTAssertEqual(engine.currentToggleReads, 2)
    }
  }

  func testAutoFormatPresentationHasFourExplicitAccessibleNames() {
    XCTAssertEqual(
      FormattingPolicyOption.allCases.map(\.rawValue),
      ["off", "correction", "smart", "max"]
    )
    XCTAssertEqual(
      FormattingPolicyOption.allCases.map(\.visibleName),
      ["Off", "Correction", "Smart", "Max"]
    )
  }

  /// Maciej, 2026-10-14: the Agent glyph dot follows the voice like the pointer
  /// dot. Purple while speaking, white with a purple rim between phrases,
  /// pulsing amber while words are owed. Dictation keeps its red.
  func testAgentGlyphDotFollowsTheVoice() throws {
    let agent = { (voice: CsCursorVoice) in
      TrayStatusStore.preview(
        kind: .listening, tone: .active, indicatorMode: .assistive, assistive: true, voice: voice)
    }
    XCTAssertEqual(agent(.speaking).menuBarDotColor, CSColor.modeAgent)
    XCTAssertEqual(agent(.unobserved).menuBarDotColor, CSColor.modeAgent)
    XCTAssertNil(agent(.speaking).menuBarDotRim)
    XCTAssertFalse(agent(.speaking).menuBarDotPulses)
    XCTAssertEqual(agent(.quiet).menuBarDotColor, CSColor.indicatorAgentQuiet)
    XCTAssertEqual(agent(.quiet).menuBarDotRim, CSColor.modeAgent)
    XCTAssertFalse(agent(.quiet).menuBarDotPulses)
    XCTAssertEqual(agent(.lagging).menuBarDotColor, CSColor.modeAgent, "orange means processing")
    XCTAssertTrue(agent(.lagging).menuBarDotPulses)

    let dictation = TrayStatusStore.preview(kind: .listening, tone: .active, voice: .lagging)
    XCTAssertEqual(dictation.menuBarDotColor, CSColor.indicatorRecording)
    XCTAssertNil(dictation.menuBarDotRim)
    XCTAssertFalse(dictation.menuBarDotPulses)
    let thinking = TrayStatusStore.preview(
      kind: .processing, tone: .active, indicatorMode: .processing, voice: .lagging)
    XCTAssertFalse(thinking.menuBarDotPulses)

    // The white dot keeps a purple rim, so it stays visible on a light menu bar.
    let quiet = TrayStatusDotIcon.composite(
      base: menuBarMark(), dot: CSPalette.indicatorAgentQuiet, rim: CSPalette.assistive)
    let canvas = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 72, pixelsHigh: 72, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    canvas.size = quiet.size
    NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
      quiet.draw(in: NSRect(origin: .zero, size: quiet.size))
      NSGraphicsContext.restoreGraphicsState()
    }
    let dot = TrayStatusDotIcon.dotRect(in: NSRect(origin: .zero, size: quiet.size))
    let center = try menuBarColor(canvas, image: quiet, at: CGPoint(x: dot.midX, y: dot.midY))
    let rim = try menuBarColor(
      canvas, image: quiet,
      at: CGPoint(x: dot.minX + TrayStatusDotIcon.rimWidth / 2, y: dot.midY))
    XCTAssertGreaterThan(center.greenComponent, 0.85, "the quiet dot is white")
    XCTAssertGreaterThan(rim.alphaComponent, 0.9)
    XCTAssertGreaterThan(rim.blueComponent, rim.greenComponent + 0.2, "the rim is purple")
  }

  private func menuBarArtwork(_ image: NSImage) -> NSImage {
    let copy = (image.copy() as? NSImage) ?? image
    copy.isTemplate = false
    return copy
  }

  private func menuBarMark() -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(ovalIn: rect.insetBy(dx: 4, dy: 4)).fill()
      return true
    }
    image.isTemplate = true
    return image
  }

  private func assertActivityDot(_ store: TrayStatusStore, red: Bool) throws {
    let aqua = try menuBarRendered(store, appearance: .aqua)
    let dark = try menuBarRendered(store, appearance: .darkAqua)
    XCTAssertFalse(aqua.image.isTemplate)
    XCTAssertFalse(dark.image.isTemplate)
    let aquaDot = try menuBarColor(aqua.bitmap, image: aqua.image, at: aqua.dot)
    let darkDot = try menuBarColor(dark.bitmap, image: dark.image, at: dark.dot)
    if red {
      XCTAssertGreaterThan(aquaDot.redComponent, 0.85)
      XCTAssertLessThan(aquaDot.blueComponent, 0.35)
      XCTAssertGreaterThan(darkDot.redComponent, aquaDot.blueComponent)
    } else {
      XCTAssertGreaterThan(max(aquaDot.redComponent, aquaDot.greenComponent), 0.45)
      XCTAssertLessThan(aquaDot.blueComponent, 0.4)
    }
    let aquaMark = try menuBarColor(aqua.bitmap, image: aqua.image, at: aqua.mark)
    let darkMark = try menuBarColor(dark.bitmap, image: dark.image, at: dark.mark)
    XCTAssertGreaterThan(
      abs(menuBarLuma(darkMark) - menuBarLuma(aquaMark)), 0.35,
      "activity glyph should follow the menu bar appearance, not a fixed white")
    XCTAssertGreaterThan(aquaDot.alphaComponent, 0.9)
  }

  private func menuBarDotSample(
    _ store: TrayStatusStore, appearance: NSAppearance.Name
  ) throws -> NSColor {
    let rendered = try menuBarRendered(store, appearance: appearance)
    return try menuBarColor(rendered.bitmap, image: rendered.image, at: rendered.dot)
  }

  private func menuBarRendered(
    _ store: TrayStatusStore, appearance: NSAppearance.Name
  ) throws -> (image: NSImage, bitmap: NSBitmapImageRep, dot: CGPoint, mark: CGPoint) {
    let dot = try XCTUnwrap(store.menuBarDotColor)
    var color: NSColor?
    NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
      color = NSColor(dot)
    }
    let image = MenuBarStatusImage.make(base: menuBarMark(), dot: try XCTUnwrap(color))
    let bitmap = try menuBarBitmap(image, appearance: appearance)
    let dotRect = TrayStatusDotIcon.dotRect(in: NSRect(origin: .zero, size: image.size))
    return (
      image, bitmap,
      CGPoint(x: dotRect.midX, y: dotRect.midY),
      CGPoint(x: 6.5, y: image.size.height / 2)
    )
  }

  func testMenuBarDotSitsOnNineBowlAndLeavesXAndTailUncovered() throws {
    let bounds = NSRect(x: 0, y: 0, width: 18, height: 18)
    let dotRect = TrayStatusDotIcon.dotRect(in: bounds)
    XCTAssertEqual(dotRect.midX, 13.0952, accuracy: 0.01)
    XCTAssertEqual(dotRect.midY, 10.4715, accuracy: 0.01)
    XCTAssertEqual(dotRect.width, 8.4096, accuracy: 0.01)
    XCTAssertEqual(dotRect.height, 8.4096, accuracy: 0.01)

    let base = try XCTUnwrap(NSImage(named: "MenuBarIcon")?.copy() as? NSImage)
    base.isTemplate = true
    let composited = MenuBarStatusImage.make(base: base, dot: CSPalette.assistive)
    let bitmap = try menuBarBitmap(composited, appearance: .darkAqua)

    let bowlCenter = try menuBarColor(
      bitmap, image: composited, at: CGPoint(x: dotRect.midX, y: dotRect.midY))
    XCTAssertGreaterThan(bowlCenter.alphaComponent, 0.9)
    XCTAssertGreaterThan(
      bowlCenter.blueComponent, bowlCenter.greenComponent + 0.15,
      "the circular head of the 9 carries the status dot color")

    let xCenter = try menuBarColor(bitmap, image: composited, at: CGPoint(x: 4.3, y: 7.5))
    XCTAssertGreaterThan(xCenter.alphaComponent, 0.7, "the x glyph stays visible on the left")
    XCTAssertLessThan(
      abs(xCenter.blueComponent - xCenter.greenComponent), 0.05,
      "the x glyph remains monochrome label ink")

    let nineTail = try menuBarColor(bitmap, image: composited, at: CGPoint(x: 13.8, y: 5.25))
    XCTAssertGreaterThan(
      nineTail.alphaComponent, 0.6,
      "the curved tail of the 9 below the bowl stays uncovered")
    XCTAssertLessThan(
      abs(nineTail.blueComponent - nineTail.greenComponent), 0.05,
      "the 9 tail remains monochrome label ink")
  }

  private func menuBarBitmap(_ image: NSImage, appearance: NSAppearance.Name) throws
    -> NSBitmapImageRep
  {
    var data: Data?
    NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
      data = image.tiffRepresentation
    }
    return try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(data)))
  }

  private func menuBarColor(
    _ bitmap: NSBitmapImageRep, image: NSImage, at point: CGPoint
  ) throws -> NSColor {
    let column = Int((point.x / image.size.width) * CGFloat(bitmap.pixelsWide - 1))
    let row = Int((1 - point.y / image.size.height) * CGFloat(bitmap.pixelsHigh - 1))
    return try XCTUnwrap(bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB))
  }

  private func menuBarMaxAlpha(_ bitmap: NSBitmapImageRep) -> CGFloat {
    var maxAlpha: CGFloat = 0
    for y in 0..<bitmap.pixelsHigh {
      for x in 0..<bitmap.pixelsWide {
        maxAlpha = max(maxAlpha, bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0)
      }
    }
    return maxAlpha
  }

  private func menuBarHasSaturatedPixel(_ bitmap: NSBitmapImageRep) -> Bool {
    for y in 0..<bitmap.pixelsHigh {
      for x in 0..<bitmap.pixelsWide {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
          color.alphaComponent > 0.4
        else { continue }
        let peak = max(color.redComponent, color.greenComponent, color.blueComponent)
        let floor = min(color.redComponent, color.greenComponent, color.blueComponent)
        if peak > 0.2, (peak - floor) / peak > 0.35 { return true }
      }
    }
    return false
  }

  private func menuBarLuma(_ color: NSColor) -> CGFloat {
    0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
  }

  private func assertColor(
    _ actual: NSColor,
    equals expected: NSColor,
    accuracy: CGFloat = 0.005,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertEqual(
      actual.redComponent, expected.redComponent, accuracy: accuracy, file: file, line: line)
    XCTAssertEqual(
      actual.greenComponent, expected.greenComponent, accuracy: accuracy, file: file, line: line)
    XCTAssertEqual(
      actual.blueComponent, expected.blueComponent, accuracy: accuracy, file: file, line: line)
    XCTAssertEqual(
      actual.alphaComponent, expected.alphaComponent, accuracy: accuracy, file: file, line: line)
  }
}

private final class TrackingTrayEngine: TrayEngine {
  var recording = false
  var agentAvailable = true
  var showDockIcon: Bool
  var overlayEnabled: Bool
  var pasteMode: CsPasteMode
  var autoFormatLevel: FormattingPolicyOption
  var notesMode: Bool
  var startInAssistive: Bool
  var holdBadgeOption: HoldBadgeOption
  var persistOverlayWrites = true
  var persistPasteModeWrites = true
  var persistAutoFormatWrites = true
  private(set) var currentToggleReads = 0
  private(set) var quickToggleWrites: [TrayQuickToggle] = []
  private(set) var pasteModeWrites: [CsPasteMode] = []
  private(set) var autoFormatWrites: [String] = []
  private(set) var holdBadgeWrites: [HoldBadgeOption] = []
  var holdBadgeReader: (() -> HoldBadgeOption)?
  var holdBadgeWriteObserver: ((HoldBadgeOption) -> Void)?

  init(
    showDockIcon: Bool,
    overlayEnabled: Bool,
    pasteMode: CsPasteMode,
    autoFormatLevel: FormattingPolicyOption,
    notesMode: Bool,
    startInAssistive: Bool,
    holdBadgeOption: HoldBadgeOption = .twelve
  ) {
    self.showDockIcon = showDockIcon
    self.overlayEnabled = overlayEnabled
    self.pasteMode = pasteMode
    self.autoFormatLevel = autoFormatLevel
    self.notesMode = notesMode
    self.startInAssistive = startInAssistive
    self.holdBadgeOption = holdBadgeOption
  }

  func isAgentAvailable() -> Bool { agentAvailable }
  func isRecording() async -> Bool { recording }
  func startRecording(assistive: Bool) async throws { recording = true }
  func stopRecording() async throws { recording = false }

  func currentToggles() -> (
    showDockIcon: Bool,
    overlayEnabled: Bool,
    pasteMode: CsPasteMode,
    autoFormatLevel: FormattingPolicyOption,
    notesMode: Bool,
    startInAssistive: Bool,
    holdBadgeOption: HoldBadgeOption
  )? {
    currentToggleReads += 1
    return (
      showDockIcon,
      overlayEnabled,
      pasteMode,
      autoFormatLevel,
      notesMode,
      startInAssistive,
      holdBadgeReader?() ?? holdBadgeOption
    )
  }

  func setQuickToggle(_ toggle: TrayQuickToggle, enabled: Bool) {
    quickToggleWrites.append(toggle)
    switch toggle {
    case .showDockIcon:
      showDockIcon = enabled
    case .transcriptionOverlay:
      if persistOverlayWrites {
        overlayEnabled = enabled
      }
    }
  }

  func setPasteMode(_ mode: CsPasteMode) {
    pasteModeWrites.append(mode)
    if persistPasteModeWrites {
      pasteMode = mode
    }
  }

  func setAutoFormatLevel(_ level: FormattingPolicyOption) {
    autoFormatWrites.append(level.rawValue)
    if persistAutoFormatWrites {
      autoFormatLevel = level
    }
  }

  func setHoldBadgeOption(_ option: HoldBadgeOption) -> Bool {
    holdBadgeWrites.append(option)
    holdBadgeOption = option
    holdBadgeWriteObserver?(option)
    return true
  }

  func setNotesMode(_ enabled: Bool) -> Bool {
    notesMode = enabled
    return true
  }
  func setStartInAssistive(_ enabled: Bool) -> Bool {
    startInAssistive = enabled
    return true
  }
  func latestHistoryPath() -> String? { nil }
  func latestTranscriptText() -> String? { nil }
  func recentTranscripts(limit: Int) -> [TrayTranscript] { [] }
  func transcriptText(forPath path: String) -> String? { nil }
}

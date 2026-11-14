import AppKit
import SwiftUI
import XCTest

@testable import Codescribe

/// Header controls carry the action pill's hint and a hairline hover ring in
/// the hue of what they open. The hint floats in a child window because the
/// mini and compact header is the whole 46 pt panel.
@MainActor
final class OverlayHeaderChromeTests: XCTestCase {
  /// Hint cards are retained while the pointer lies in them. The suite moves
  /// the pointer itself, so the physical mouse is taken out of the answer.
  override func setUp() async throws {
    try await super.setUp()
    OverlayHintPanel.shared.pointerLocation = { NSPoint(x: -10_000, y: -10_000) }
  }

  override func tearDown() async throws {
    OverlayHintPanel.shared.pointerLocation = { NSEvent.mouseLocation }
    try await super.tearDown()
  }

  func testHintSitsBelowItsControlCenteredInsideTheScreen() {
    let visible = NSRect(x: 0, y: 0, width: 1_440, height: 900)
    let anchor = NSRect(x: 700, y: 800, width: 22, height: 22)
    let frame = OverlayHintPanel.frame(
      size: CGSize(width: 120, height: 20), below: anchor, within: visible)
    XCTAssertEqual(frame.maxY, anchor.minY - OverlayHintPanel.gap)
    XCTAssertEqual(frame.midX, anchor.midX)
  }

  func testHintFlipsAboveWhenTheScreenEndsBelowTheControl() {
    let visible = NSRect(x: 0, y: 0, width: 1_440, height: 900)
    let anchor = NSRect(x: 700, y: 10, width: 22, height: 22)
    let frame = OverlayHintPanel.frame(
      size: CGSize(width: 120, height: 20), below: anchor, within: visible)
    XCTAssertEqual(frame.minY, anchor.maxY + OverlayHintPanel.gap)
  }

  func testHintNeverRunsPastTheScreenEdge() {
    let visible = NSRect(x: 0, y: 0, width: 1_440, height: 900)
    let nearRight = OverlayHintPanel.frame(
      size: CGSize(width: 240, height: 20),
      below: NSRect(x: 1_420, y: 800, width: 22, height: 22), within: visible)
    XCTAssertEqual(nearRight.maxX, visible.maxX - OverlayHintPanel.screenInset)
    let nearLeft = OverlayHintPanel.frame(
      size: CGSize(width: 240, height: 20),
      below: NSRect(x: 0, y: 800, width: 22, height: 22), within: visible)
    XCTAssertEqual(nearLeft.minX, visible.minX + OverlayHintPanel.screenInset)
  }

  /// The hint is a click-through child of the panel that owns the control: it
  /// follows that panel and leaves with it, and only its owner can hide it.
  func testHintIsAClickThroughChildOfTheOverlayPanelAndLeavesWithIt() throws {
    let parent = NSPanel(
      contentRect: NSRect(x: 300, y: 500, width: 400, height: 46),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let control = NSView(frame: NSRect(x: 300, y: 12, width: 22, height: 22))
    parent.contentView?.addSubview(control)
    BackgroundTestWindow.present(parent)
    defer { parent.orderOut(nil) }
    let owner = OverlayHintAnchor()
    owner.view = control
    let stranger = OverlayHintAnchor()

    owner.show("Show transcription", palette: .dark)
    let hint = try XCTUnwrap(OverlayHintPanel.shared.presentedPanel)
    XCTAssertTrue(hint.parent === parent)
    XCTAssertTrue(hint.ignoresMouseEvents)
    XCTAssertLessThanOrEqual(
      hint.frame.height, 18, "A one-line hint must stay subordinate to its 22 pt control")
    XCTAssertFalse(hint.hasShadow, "A hint must not cast a second floating-card shadow")
    XCTAssertFalse(hint.canBecomeKey)
    let controlOnScreen = parent.convertToScreen(control.convert(control.bounds, to: nil))
    XCTAssertEqual(hint.frame.maxY, controlOnScreen.minY - OverlayHintPanel.gap, accuracy: 0.5)
    XCTAssertEqual(hint.appearance?.name, .darkAqua)

    stranger.hide()
    XCTAssertNotNil(OverlayHintPanel.shared.presentedPanel, "another control cannot hide it")

    owner.hide()
    XCTAssertNil(OverlayHintPanel.shared.presentedPanel)
    XCTAssertNil(hint.parent)

    owner.show("Agents", palette: .light)
    XCTAssertNotNil(OverlayHintPanel.shared.presentedPanel)
    parent.orderOut(nil)
    XCTAssertFalse(hint.isVisible, "no hint outlives its header")
    owner.hide()
  }

  func testHintIsNotShownForAControlOutsideAVisibleWindow() {
    let owner = OverlayHintAnchor()
    let detached = NSView(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
    owner.view = detached
    owner.show("Pin", palette: .light)
    XCTAssertNil(OverlayHintPanel.shared.presentedPanel)
    withExtendedLifetime(detached) {}
  }

  func testScrollableMessageHintKeepsFocusAndRejectsAnEarlierOwnersExit() async throws {
    let parent = NSPanel(
      contentRect: NSRect(x: 300, y: 500, width: 400, height: 100),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let control = NSView(frame: NSRect(x: 300, y: 12, width: 80, height: 50))
    parent.contentView?.addSubview(control)
    BackgroundTestWindow.present(parent)
    let first = OverlayHintAnchor()
    first.view = control
    let second = OverlayHintAnchor()
    second.view = control
    defer {
      first.hide()
      second.hide()
      parent.orderOut(nil)
    }
    let responder = parent.firstResponder
    first.show(
      "Full message", palette: .dark, leading: true,
      content: AnyView(ScrollView { Text(String(repeating: "Message paragraph\n", count: 50)) }),
      size: CGSize(width: 380, height: 280), interactive: true)
    let hint = try XCTUnwrap(OverlayHintPanel.shared.presentedPanel)
    XCTAssertFalse(hint.ignoresMouseEvents, "the full message accepts pointer scrolling")
    XCTAssertFalse(hint.canBecomeKey, "hover cannot take the composer's keyboard")
    XCTAssertTrue(parent.firstResponder === responder)
    XCTAssertEqual(hint.alphaValue, parent.alphaValue, "the preview follows its owner's visibility")

    func previewRegion(in view: NSView) -> OverlayMenuCursorRegionView? {
      if let region = view as? OverlayMenuCursorRegionView, region.bounds.width > 300 {
        return region
      }
      return view.subviews.lazy.compactMap { previewRegion(in: $0) }.first
    }
    let root = try XCTUnwrap(hint.contentView)
    root.layoutSubtreeIfNeeded()
    let region = try XCTUnwrap(previewRegion(in: root))
    region.updateTrackingAreas()
    XCTAssertTrue(region.trackingAreas.contains { $0.options.contains(.activeAlways) })

    first.hide(allowPointerRetention: true)
    region.updateHover(
      at: region.convert(NSPoint(x: region.bounds.midX, y: region.bounds.midY), to: nil))
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertTrue(first.isPresented, "the pointer can move from the row into its message")

    region.updateHover(at: NSPoint(x: -10_000, y: -10_000))
    second.show("Next control", palette: .dark)
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(OverlayHintPanel.shared.presentedTitle, "Next control")
    XCTAssertTrue(hint.ignoresMouseEvents, "ordinary hints remain click-through")
    XCTAssertFalse(hint.hasShadow)
    first.hide()
    XCTAssertTrue(second.isPresented, "an old row cannot dismiss its successor")
  }

  func testScrollableMessageHintDismissesAfterLeavingBothTargets() async throws {
    let parent = NSPanel(
      contentRect: NSRect(x: 300, y: 500, width: 400, height: 100),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let control = NSView(frame: NSRect(x: 300, y: 12, width: 80, height: 50))
    parent.contentView?.addSubview(control)
    BackgroundTestWindow.present(parent)
    let owner = OverlayHintAnchor()
    owner.view = control
    defer {
      owner.hide()
      parent.orderOut(nil)
    }
    owner.show(
      "Full message", palette: .dark,
      content: AnyView(Text("Message")), size: CGSize(width: 380, height: 280),
      interactive: true)
    owner.hide(allowPointerRetention: true)
    XCTAssertTrue(owner.isPresented, "the row-to-preview gap has a short grace period")
    // The grace is a 220 ms timer on the main actor. A fixed 300 ms wait
    // raced it by 80 ms and lost under a loaded full suite; wait for the
    // dismissal itself, bounded.
    let deadline = ContinuousClock.now + .seconds(3)
    while owner.isPresented, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(owner.isPresented, "the card closes once the grace has passed")
    XCTAssertNil(OverlayHintPanel.shared.presentedTitle)
  }

  /// The list under ✦ hangs below the pinned bar, outside the bar's frame.
  /// At the default normal level a foreground application lay over it, so
  /// the pointer never entered the list (it closed after the grace) and the
  /// clicks reached that application. The list takes the bar's level, stays
  /// ordered above it and follows its presence policy.
  func testAgentsListCrossesTheGapAboveAPinnedBarAndFollowsItsLevel() async throws {
    let parent = NSPanel(
      contentRect: NSRect(x: 300, y: 500, width: 400, height: 46),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    parent.level = OverlayPresencePolicy.rest.windowLevel
    let star = NSView(frame: NSRect(x: 300, y: 12, width: 22, height: 22))
    parent.contentView?.addSubview(star)
    BackgroundTestWindow.present(parent)
    let owner = OverlayHintAnchor()
    owner.view = star
    defer {
      owner.hide()
      parent.orderOut(nil)
    }
    owner.show(
      "Agents", palette: .dark,
      content: AnyView(Button("1 · Kaja") {}.frame(maxWidth: .infinity, maxHeight: .infinity)),
      size: CGSize(width: 180, height: 60), interactive: true)
    let list = try XCTUnwrap(OverlayHintPanel.shared.presentedPanel)
    XCTAssertTrue(list.parent === parent)
    XCTAssertFalse(list.ignoresMouseEvents, "the list takes its own clicks")
    XCTAssertEqual(list.level, parent.level, "the list cannot sit under a foreground app")

    func listRegion(in view: NSView) -> OverlayMenuCursorRegionView? {
      if let region = view as? OverlayMenuCursorRegionView, region.bounds.width > 150 {
        return region
      }
      return view.subviews.lazy.compactMap { listRegion(in: $0) }.first
    }
    let root = try XCTUnwrap(list.contentView)
    root.layoutSubtreeIfNeeded()
    let region = try XCTUnwrap(listRegion(in: root))
    region.updateTrackingAreas()
    XCTAssertTrue(region.trackingAreas.contains { $0.options.contains(.activeAlways) })

    // Exit ✦, then enter the list inside the grace window.
    owner.hide(allowPointerRetention: true)
    try await Task.sleep(for: .milliseconds(60))
    region.updateHover(
      at: region.convert(NSPoint(x: region.bounds.midX, y: region.bounds.midY), to: nil))
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertTrue(owner.isPresented, "the pointer crosses from ✦ into the list")
    XCTAssertTrue(list.isVisible)
    XCTAssertTrue(parent.childWindows?.contains(list) == true, "ordered above its bar")
    XCTAssertGreaterThanOrEqual(list.level.rawValue, parent.level.rawValue)

    // The bar's presence policy moves; the open list moves with it.
    parent.level = .statusBar
    OverlayHintPanel.shared.synchronizeLevel(with: parent)
    XCTAssertEqual(list.level, .statusBar)
    parent.level = .normal
    OverlayHintPanel.shared.synchronizeLevel(with: parent)
    XCTAssertEqual(list.level, .normal)

    // Leaving the list closes it after the grace.
    region.updateHover(at: NSPoint(x: -10_000, y: -10_000))
    try await Task.sleep(for: .milliseconds(400))
    XCTAssertFalse(owner.isPresented)
  }

  /// Window-server routing: a point over a list row belongs to the list's
  /// window, never to the bar or whatever lies under the list. Needs real
  /// window ordering, so it runs only in the isolated GUI session.
  func testAgentsListRowPointRoutesToTheListWindow() throws {
    try BackgroundTestWindow.requireIsolatedGUI()
    let parent = NSPanel(
      contentRect: NSRect(x: 300, y: 500, width: 400, height: 46),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    parent.level = OverlayPresencePolicy.rest.windowLevel
    let star = NSView(frame: NSRect(x: 300, y: 12, width: 22, height: 22))
    parent.contentView?.addSubview(star)
    BackgroundTestWindow.present(parent)
    let owner = OverlayHintAnchor()
    owner.view = star
    defer {
      owner.hide()
      parent.orderOut(nil)
    }
    owner.show(
      "Agents", palette: .dark,
      content: AnyView(Button("1 · Kaja") {}.frame(maxWidth: .infinity, maxHeight: .infinity)),
      size: CGSize(width: 180, height: 60), interactive: true)
    let list = try XCTUnwrap(OverlayHintPanel.shared.presentedPanel)
    let row = NSPoint(x: list.frame.midX, y: list.frame.midY)
    XCTAssertEqual(
      NSWindow.windowNumber(at: row, belowWindowWithWindowNumber: 0), list.windowNumber,
      "a click over a row reaches the list, not the bar or the app beneath")
    let root = try XCTUnwrap(list.contentView)
    root.layoutSubtreeIfNeeded()
    XCTAssertNotNil(
      root.hitTest(root.convert(list.convertPoint(fromScreen: row), from: nil)),
      "the row's content answers the click")
  }

  func testAccentsShareOneHoverHue() {
    for palette in [OverlayAppearancePalette.light, .dark] {
      let hover = OverlayHeaderAccent.state.color(in: palette)
      XCTAssertEqual(OverlayHeaderAccent.agents.color(in: palette), hover)
      XCTAssertEqual(OverlayHeaderAccent.state.color(in: palette), hover)
      XCTAssertNotEqual(hover, palette.successStatus.color)
      XCTAssertNotEqual(hover, palette.agentAccent.color)
      XCTAssertEqual(hover, CSColor.chromeAccent)
    }
  }

  func testHeaderControlsRestHoverAndLeaveInLight() throws {
    try assertHeaderControlsRestHoverAndLeave(palette: .light)
  }

  func testHeaderControlsRestHoverAndLeaveInDark() throws {
    try assertHeaderControlsRestHoverAndLeave(palette: .dark)
  }

  private func assertHeaderControlsRestHoverAndLeave(palette: OverlayAppearancePalette) throws {
    let loose = OverlayState()
    let name = palette.appearance == .dark ? "dark" : "light"
    try assertNeutralHover(
      "transcription-\(name)", palette: palette, view: HeaderHoverTranscription(palette: palette))
    try assertNeutralHover(
      "agents-\(name)", palette: palette,
      view: HeaderHoverAgents(palette: palette, unread: true))
    try assertNeutralHover(
      "pin-resting-\(name)", palette: palette,
      view: OverlayPinButton(state: loose, palette: palette))
    try assertNeutralHover(
      "presentation-\(name)", palette: palette,
      view: headerHoverControls(palette: palette, microphone: false, preview: true))
    try assertMicrophoneKeepsActivity(name, palette: palette)
    try assertDisabledMicrophoneStaysCalm(name, palette: palette)
  }

  /// Founder, 2026-10-15: the chosen mode was "lekko rozjaśnione tylko kółko"
  /// that ignored hover. A chosen control sits on a pastel of its mode's
  /// colour (Agents lavender, Pin the system accent) or, for the
  /// transcription since decision D7, the window state's neutral primary ink:
  /// noticeable, never the full colour, and hover still moves it.
  func testSelectedControlsWearAPastelOfTheirModeAndStillAnswerHover() throws {
    let pinned = OverlayState()
    pinned.engine = OverlayChromePolicyEngine()
    pinned.setKeepVisibleBetweenTakes(true)
    XCTAssertTrue(pinned.keepVisibleBetweenTakes)
    let loose = OverlayState()
    for palette in [OverlayAppearancePalette.light, .dark] {
      var agentsSelected = OverlayChannelStatusView(
        channels: [], unavailable: false, palette: palette, animates: false,
        unreadCounts: [:], onShowMonitor: {})
      agentsSelected.headerSelected = true
      let agentsResting = OverlayChannelStatusView(
        channels: [], unavailable: false, palette: palette, animates: false,
        unreadCounts: [:], onShowMonitor: {})
      let cases: [(String, OverlayColorToken, AnyView, AnyView)] = [
        (
          "transcription", palette.primaryText,
          AnyView(HeaderHoverTranscription(palette: palette, selected: true)),
          AnyView(HeaderHoverTranscription(palette: palette))
        ),
        ("agents", palette.agentAccent, AnyView(agentsSelected), AnyView(agentsResting)),
        (
          "pin", headerSystemAccent(palette),
          AnyView(OverlayPinButton(state: pinned, palette: palette)),
          AnyView(OverlayPinButton(state: loose, palette: palette))
        ),
      ]
      for (name, token, selectedView, restingView) in cases {
        let label = "\(name)-\(palette.appearance == .dark ? "dark" : "light")"
        let selected = try hoverFrames(selectedView, palette: palette)
        // Only the resting frame of the unchosen control is compared. The
        // full hover cycle for it put this test at 9.8 s under a 10 s ceiling.
        let resting = try hoverFrames(restingView, palette: palette, restOnly: true)
        XCTAssertGreaterThan(
          headerShift(resting.rest, selected.rest, toward: token), 0.04,
          "\(label): the choice is not tinted toward its mode colour")
        let scale = CGFloat(selected.width) / 64
        let plateSample = Int(40 * scale) * selected.width + Int(32 * scale)
        let plate = selected.rest[plateSample]
        XCTAssertGreaterThan(
          headerDistance(plate, resting.rest[plateSample]), 0.03,
          "\(label): the choice must wash its plate")
        XCTAssertGreaterThan(
          headerDistance(plate, headerPixel(token.nsColor)), 0.15,
          "\(label): a pastel, not the full colour")
        XCTAssertGreaterThan(
          headerDelta(selected.rest, selected.hover), 0.02,
          "\(label): a chosen control must still answer hover")
        XCTAssertLessThan(
          headerDelta(selected.rest, selected.leave), 0.02, "\(label): hover did not clear")
      }
    }
  }

  /// Every header control goes through the one hover chrome, in its family's
  /// hue; none relies on the native tooltip that a non-activating panel does
  /// not reliably present.
  func testEveryHeaderControlUsesTheHoverChromeInsteadOfANativeTooltip() throws {
    let view = try source("Overlay/DictationOverlayView.swift")
    XCTAssertTrue(
      view.contains("title: transcriptPreviewHelp, accent: .state, palette: palette"))
    XCTAssertTrue(view.contains("accent: recordingDisabled ? nil : .state, palette: palette"))
    XCTAssertTrue(
      view.contains("title: previewAccessibilityLabel, accent: .state, palette: palette"))
    XCTAssertTrue(
      view.contains("title: OverlayIntent.close.helpText, accent: nil, palette: palette"))
    for native in [
      ".help(transcriptPreviewHelp)", ".help(previewAccessibilityLabel)",
      ".help(OverlayIntent.close.helpText)", ".help(recordingLabel",
    ] {
      XCTAssertFalse(view.contains(native), native)
    }

    let roster = try source("Overlay/OverlayChannelStatusView.swift")
    // The Agents button wraps the one hover chrome in its list chrome
    // (bar redesign, 2026-11-04): the title and the agents hue stay.
    XCTAssertTrue(
      roster.contains("OverlayAgentsHoverListChrome(\n        title: headerTitle, palette: palette")
    )
    let listChrome = try source("Overlay/OverlayChannelMapHoverView.swift")
    XCTAssertTrue(listChrome.contains("title: title, accent: .agents, palette: palette"))
    XCTAssertTrue(
      roster.contains("guard agentCaptureOpen else { return String(localized: \"Agents\") }"),
      "without an agent recording the hover chrome still says Agents")
    XCTAssertFalse(roster.contains(".help(\"Agents\")"))

    let menu = try source("Overlay/OverlayHeaderMenu.swift")
    XCTAssertTrue(
      menu.contains(
        "OverlayHeaderControlChrome(title: help, accent: .state, palette: palette, selected: pinned)"
      ))
    XCTAssertFalse(menu.contains(".help(help)"))
  }

  /// A name pill invokes only the supplied Frame action. With no target it
  /// remains a passive label; the rail owns revealing the agents list.
  func testConversationNamePillUsesOnlyAnAvailableFrameAction() throws {
    try BackgroundTestWindow.requireIsolatedGUI()
    let conversation = OverlayConversation(
      id: "pill-agent", channel: "3", name: "Astra", owner: nil, messages: [])
    var focused = 0
    for available in [false, true] {
      let action: (() -> Void)? = available ? { focused += 1 } : nil
      let view = OverlayConversationView(
        conversation: conversation, palette: .dark, topInset: 48, bottomInset: 20,
        pendingControls: [], controlErrors: [:], onControl: { _, _ in },
        draft: .constant(""), sending: false, sendError: nil, onSend: {},
        onFocusAgentPanel: action)
      let host = NSHostingView(rootView: view.frame(width: 600, height: 400))
      let window = NSWindow(
        contentRect: NSRect(x: 150, y: 150, width: 600, height: 400),
        styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      BackgroundTestWindow.present(window)
      defer { window.close() }
      host.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.1))
      let label = try XCTUnwrap(
        NativeAccessibilityProbe.waitForElements("overlay-conversation-name").elements.first)
      _ = try NativeAccessibilityProbe.query("overlay-conversation-name", press: true)
      if available {
        XCTAssertEqual(label.role, "AXButton")
        XCTAssertEqual(focused, 1, "the press reaches the supplied Frame action")
      } else {
        XCTAssertNotEqual(label.role, "AXButton", "a passive name offers no button")
        XCTAssertEqual(focused, 0)
      }
      XCTAssertFalse(window.isKeyWindow)
      XCTAssertFalse(NSApp.isActive, "the synthetic AX press must not activate the host")
    }
  }

  /// Clicking an agent's name in its reply bubble jumps to that agent's own
  /// conversation (Maciej, 2026-10-16). The name stays plain text in the
  /// agent's own chat, and an owner without a conversation changes nothing.
  func testBubbleAgentNameOpensThatAgentsConversation() throws {
    let conversation = try source("Overlay/OverlayConversationView.swift")
    XCTAssertTrue(conversation.contains("BubbleOwnerNameButton("))
    XCTAssertTrue(conversation.contains("owner.id != conversation.owner?.id"))
    // Maciej (2026-10-16): hover brightens the name; no outline, nothing more.
    let nameButton = try XCTUnwrap(
      conversation.range(of: "struct BubbleOwnerNameButton").map { range in
        String(conversation[range.lowerBound...].prefix(900))
      })
    XCTAssertFalse(nameButton.contains("csFocusOutline"))
    XCTAssertTrue(nameButton.contains(".conversationActionHover("))
    XCTAssertTrue(nameButton.contains("restingColor: palette.mutedText.color"))
    XCTAssertTrue(nameButton.contains("hoverColor: palette.primaryText.color"))
    let overlay = try source("Overlay/DictationOverlayView.swift")
    XCTAssertTrue(overlay.contains("onOpenOwnerConversation: { state.openConversation(for: $0) },"))

    let owner = try XCTUnwrap(
      OverlayConversationOwner(row: [
        "provider": "codex", "provider_session_id": "lena-session",
        "lease_id": String(repeating: "ab", count: 16), "name": "lena", "channel": "2",
      ]))
    let state = OverlayState()
    let broadcast = OverlayConversation(
      id: "bubble-all", channel: "0", name: "All", owner: nil, messages: [])
    let agent = OverlayConversation(
      id: owner.id, channel: "2", name: "lena", owner: owner, messages: [])
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [broadcast, agent]))
    state.selectConversation(broadcast.id)
    state.openConversation(for: owner)
    XCTAssertEqual(state.selectedConversationID, agent.id, "the click lands in the agent's chat")
    XCTAssertFalse(state.showsAgentMonitor, "the jump opens the chat, not the drawer")

    let stranger = try XCTUnwrap(
      OverlayConversationOwner(row: [
        "provider": "codex", "provider_session_id": "other-session",
        "lease_id": String(repeating: "cd", count: 16), "name": "ghost", "channel": "3",
      ]))
    state.openConversation(for: stranger)
    XCTAssertEqual(
      state.selectedConversationID, agent.id, "an unknown owner keeps the current selection")
  }

  /// The production agent monitor washes the empty span of a roster row on a
  /// native pointer enter and clears it on leave. Light and dark both use the
  /// live panel appearance. A disabled monitor stays calm.
  func testProductionRosterRowHoverWashesTheWholeRow() throws {
    for palette in [OverlayAppearancePalette.light, OverlayAppearancePalette.dark] {
      let frames = try hoverFrames(
        try rosterMonitor(palette: palette, interactive: true),
        palette: palette,
        size: NSSize(width: 320, height: 280),
        minimumWidth: 180)
      let name = palette.appearance == .dark ? "dark" : "light"
      XCTAssertGreaterThan(
        headerBandCount(frames.rest, frames.hover, width: frames.width, from: 0.45, to: 0.75),
        400, "\(name) roster row did not wash its empty span")
      XCTAssertTrue(
        headerBandStaysOffRole(frames.rest, frames.hover, width: frames.width, palette: palette),
        "\(name) roster hover recolored the row")
      XCTAssertLessThan(
        headerDelta(frames.rest, frames.leave), 0.08, "\(name) roster hover did not clear")
    }
    let calm = try hoverFrames(
      try rosterMonitor(palette: .dark, interactive: false),
      palette: .dark,
      size: NSSize(width: 320, height: 280))
    XCTAssertLessThan(
      headerBandCount(calm.rest, calm.hover, width: calm.width, from: 0.45, to: 0.75),
      80, "disabled roster row took a hover wash")
  }

  /// Exercise sibling controls in one native panel. A per-control fixture cannot
  /// catch stale hover left on an earlier button or a region spanning the group.
  func testHeaderPointerTraversalHighlightsOnlyOneHairlineAndKeepsGlyphsNeutral() throws {
    let pinned = OverlayState()
    let controls = HStack(spacing: 8) {
      HeaderHoverTranscription(palette: .dark)
      HeaderHoverAgents(palette: .dark, unread: false)
      OverlayPinButton(state: pinned, palette: .dark)
      headerHoverControls(palette: .dark, microphone: true, preview: true)
    }
    .padding(12)
    .background(OverlayAppearancePalette.dark.desktopBackground.color)
    .preferredColorScheme(.dark)
    let panel = FloatingOverlayPanel(
      contentRect: NSRect(x: 280, y: 460, width: 180, height: 46),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.appearance = NSAppearance(named: .darkAqua)
    let host = NSHostingView(rootView: controls)
    host.frame = NSRect(x: 0, y: 0, width: 180, height: 46)
    panel.contentView = host
    BackgroundTestWindow.present(panel)
    defer { panel.orderOut(nil) }
    headerSettle(host)
    let regions = panel.menuCursorRegions.allObjects.compactMap {
      $0 as? OverlayMenuCursorRegionView
    }.filter { $0.onHover != nil }.sorted {
      $0.convert($0.bounds, to: host).minX < $1.convert($1.bounds, to: host).minX
    }
    XCTAssertEqual(regions.count, 5)
    try headerPointer(false, on: host)
    headerSettle(host, seconds: CSMotion.Tempo.hover + 0.05)
    let rest = headerRaster(host)
    let scale = CGFloat(rest.width) / host.bounds.width
    for target in regions {
      let rect = target.convert(target.bounds, to: host)
      XCTAssertLessThanOrEqual(rect.width, 22.1, "hover region must fit one button")
      let location = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: .mouseMoved, location: location, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
          context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
      panel.sendEvent(event)
      headerSettle(host, seconds: CSMotion.Tempo.hover + 0.05)
      XCTAssertEqual(regions.filter(\.hovered).count, 1, "hover must leave earlier controls")
      XCTAssertTrue(target.hovered)
      let current = headerPixels(host)
      var ringChanges = 0
      var interiorChanges = 0
      var siblingChanges = 0
      for other in regions {
        let otherRect = other.convert(other.bounds, to: host)
        let cx = otherRect.midX * scale
        let cy = otherRect.midY * scale
        for y in Int(otherRect.minY * scale)..<Int(otherRect.maxY * scale) {
          for x in Int(otherRect.minX * scale)..<Int(otherRect.maxX * scale) {
            let index = y * rest.width + x
            guard rest.pixels.indices.contains(index), current.indices.contains(index) else {
              continue
            }
            let a = rest.pixels[index]
            let b = current[index]
            let delta = abs(a.red - b.red) + abs(a.green - b.green) + abs(a.blue - b.blue)
            guard delta > 0.12 else { continue }
            if other !== target {
              siblingChanges += 1
            } else if hypot(CGFloat(x) + 0.5 - cx, CGFloat(y) + 0.5 - cy) < 8 * scale {
              interiorChanges += 1
            } else {
              ringChanges += 1
            }
          }
        }
      }
      XCTAssertGreaterThan(ringChanges, 5, "hover hairline must be visible")
      XCTAssertEqual(interiorChanges, 0, "hover must not fill or recolor the glyph")
      XCTAssertEqual(siblingChanges, 0, "hover must not paint sibling controls")
    }
    try headerPointer(false, on: host)
    headerSettle(host, seconds: CSMotion.Tempo.hover + 0.05)
    XCTAssertTrue(regions.allSatisfy { !$0.hovered })
  }

  private func assertNeutralHover<V: View>(
    _ name: String, palette: OverlayAppearancePalette, view: V
  ) throws {
    let frames = try hoverFrames(view, palette: palette)
    for role in [palette.successStatus, palette.agentAccent, palette.processingStatus] {
      XCTAssertFalse(
        headerContainsHue(
          frames.rest, near: headerRendered(role, palette: palette), tolerance: 0.16),
        "\(name) rests on a role color")
    }
    XCTAssertGreaterThan(
      headerShift(frames.rest, frames.hover, toward: headerSystemAccent(palette)), 0.04,
      "\(name) hover did not move toward the shared accent")
    XCTAssertGreaterThan(
      headerAccentPixelCount(frames.rest, frames.hover, accent: headerSystemAccent(palette)), 5,
      "\(name) hover must blend the shared accent into its antialiased hairline")
    XCTAssertLessThan(
      headerDelta(frames.rest, frames.leave), 0.08, "\(name) hover did not clear")
  }

  private func assertMicrophoneKeepsActivity(
    _ name: String, palette: OverlayAppearancePalette
  ) throws {
    let frames = try hoverFrames(
      headerHoverControls(
        palette: palette, microphone: true, preview: false, canFinish: true,
        recordingLight: .holdToTalk),
      palette: palette)
    // A dictation records in the brand terracotta (decision D6).
    let dictation = OverlayColorToken(CSPalette.terracotta, in: palette.appearance)
    XCTAssertTrue(
      headerContains(frames.rest, near: dictation, tolerance: 0.2),
      "\(name) microphone lost its recording color before hover")
    XCTAssertTrue(
      headerContains(frames.hover, near: dictation, tolerance: 0.2),
      "\(name) microphone lost its recording color on hover")
    XCTAssertGreaterThan(
      headerShift(frames.rest, frames.hover, toward: headerSystemAccent(palette)), 0.03,
      "\(name) microphone hover ring did not appear")
    XCTAssertLessThan(
      headerDelta(frames.rest, frames.leave), 0.08, "\(name) microphone hover stuck")
  }

  private func assertDisabledMicrophoneStaysCalm(
    _ name: String, palette: OverlayAppearancePalette
  ) throws {
    let frames = try hoverFrames(
      headerHoverControls(
        palette: palette, microphone: true, preview: false, canFinish: false,
        isFinalizing: true, recordingLight: .processing),
      palette: palette)
    XCTAssertLessThan(
      headerShift(frames.rest, frames.hover, toward: headerSystemAccent(palette)), 0.02,
      "\(name) disabled microphone took the hover accent")
    XCTAssertLessThan(headerDelta(frames.rest, frames.hover), 0.08)
  }

  private func hoverFrames<V: View>(
    _ view: V, palette: OverlayAppearancePalette,
    size: NSSize = NSSize(width: 64, height: 64),
    minimumWidth: CGFloat = 0,
    restOnly: Bool = false
  ) throws -> (rest: [HeaderPixel], hover: [HeaderPixel], leave: [HeaderPixel], width: Int) {
    let root =
      view
      .frame(width: size.width, height: size.height)
      .background(palette.desktopBackground.color)
      .preferredColorScheme(palette.appearance == .dark ? .dark : .light)
    let panel = FloatingOverlayPanel(
      contentRect: NSRect(x: 280, y: 460, width: size.width, height: size.height),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.appearance = NSAppearance(named: palette.appearance == .dark ? .darkAqua : .aqua)
    panel.isOpaque = true
    panel.backgroundColor = palette.desktopBackground.nsColor
    let host = NSHostingView(rootView: root)
    host.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
    panel.contentView = host
    BackgroundTestWindow.present(panel)
    defer { panel.orderOut(nil) }
    headerSettle(host)
    try headerPointer(false, on: host)
    headerSettle(host)
    let rest = headerRaster(host)
    XCTAssertFalse(rest.pixels.isEmpty, "control did not render")
    // A caller that compares resting frames alone skips the hover round trip
    // and its two animation waits.
    if restOnly { return (rest.pixels, rest.pixels, rest.pixels, rest.width) }
    try headerPointer(
      true, on: host, minimumWidth: minimumWidth)
    headerSettle(host, seconds: CSMotion.Tempo.hover + 0.05)
    let hover = headerPixels(host)
    try headerPointer(
      false, on: host, minimumWidth: minimumWidth)
    headerSettle(host, seconds: CSMotion.Tempo.hover + 0.05)
    return (rest.pixels, hover, headerPixels(host), rest.width)
  }

  private func headerPointer(
    _ inside: Bool, on root: NSView, minimumWidth: CGFloat = 0
  ) throws {
    root.layoutSubtreeIfNeeded()
    let window = try XCTUnwrap(root.window)
    window.acceptsMouseMovedEvents = true
    let point =
      inside
      ? NSPoint(x: root.bounds.midX, y: root.bounds.midY)
      : NSPoint(x: root.bounds.maxX + 20, y: root.bounds.maxY + 20)
    var location = root.convert(point, to: nil)
    if inside, minimumWidth > 0, let panel = window as? FloatingOverlayPanel {
      let rows = panel.menuCursorRegions.allObjects.compactMap {
        $0 as? OverlayMenuCursorRegionView
      }
      .filter {
        $0.onHover != nil && $0.bounds.intersection($0.visibleRect).width >= minimumWidth
          && $0.bounds.height <= 120
      }
      let row = try XCTUnwrap(rows.first, "Production drawer must mount a full-width hover region")
      let rect = row.bounds.intersection(row.visibleRect)
      location = row.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    }
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .mouseMoved,
        location: location, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 0, pressure: 0))
    window.sendEvent(event)
  }

  private func headerSettle(_ view: NSView, seconds: TimeInterval = 0.08) {
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    view.layoutSubtreeIfNeeded()
  }

  private func headerPixels(_ view: NSView) -> [HeaderPixel] {
    headerRaster(view).pixels
  }

  /// Row-major sRGB samples. Every bitmap cell is kept so a column band is
  /// `index % width`.
  private func headerRaster(_ view: NSView) -> (width: Int, pixels: [HeaderPixel]) {
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
      return (0, [])
    }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    var pixels: [HeaderPixel] = []
    pixels.reserveCapacity(bitmap.pixelsWide * bitmap.pixelsHigh)
    for y in 0..<bitmap.pixelsHigh {
      for x in 0..<bitmap.pixelsWide {
        let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
        pixels.append(
          HeaderPixel(
            red: color?.redComponent ?? 0, green: color?.greenComponent ?? 0,
            blue: color?.blueComponent ?? 0, alpha: color?.alphaComponent ?? 0))
      }
    }
    return (bitmap.pixelsWide, pixels)
  }

  /// Pixels that moved inside a horizontal band. The band is the empty span
  /// of a full-width roster row: left of the audio controls, right of the label.
  private func headerBandCount(
    _ before: [HeaderPixel], _ after: [HeaderPixel], width: Int,
    from start: CGFloat, to end: CGFloat
  ) -> Int {
    guard width > 0, before.count == after.count, before.count.isMultiple(of: width) else {
      return 0
    }
    let lower = Int(CGFloat(width) * start)
    let upper = Int(CGFloat(width) * end)
    var count = 0
    for index in before.indices where headerDistance(before[index], after[index]) > 0.05 {
      let column = index % width
      if column >= lower && column < upper { count += 1 }
    }
    return count
  }

  private func headerBandStaysOffRole(
    _ before: [HeaderPixel], _ after: [HeaderPixel], width: Int,
    palette: OverlayAppearancePalette
  ) -> Bool {
    guard width > 0, before.count == after.count else { return false }
    let roles = [
      palette.successStatus, palette.agentAccent, palette.processingStatus,
      palette.listeningStatus,
    ].map { headerPixel($0.nsColor) }
    let lower = Int(CGFloat(width) * 0.45)
    let upper = Int(CGFloat(width) * 0.75)
    for index in before.indices {
      let column = index % width
      guard column >= lower, column < upper,
        headerDistance(before[index], after[index]) > 0.05
      else { continue }
      let pixel = after[index]
      if pixel.alpha > 0.45, roles.contains(where: { headerDistance(pixel, $0) < 0.16 }) {
        return false
      }
    }
    return true
  }

  /// Production monitor: the transcription row plus one live agent row.
  private func rosterMonitor(palette: OverlayAppearancePalette, interactive: Bool) throws
    -> some View
  {
    let owner = try XCTUnwrap(
      OverlayConversationOwner(row: [
        "provider": "codex", "provider_session_id": "roster-hover",
        "lease_id": String(repeating: "c", count: 32),
        "channel": "1", "name": "Atlas",
      ]))
    let conversation = OverlayConversation(
      id: owner.id, channel: "1", name: "Atlas", owner: owner, messages: [])
    let channel = OverlayChannelDelivery(
      channel: "1", agent: "Atlas", deliveryID: nil, stage: nil, isOpen: false)
    let status = OverlayChannelStatusView(
      channels: [channel],
      unavailable: false,
      palette: palette,
      animates: false,
      hudStates: interactive
        ? [
          "1": .init(
            open: false, loud: false, autosealDeadline: nil, followerAlive: true,
            provider: owner.provider, providerSessionID: owner.providerSessionID)
        ] : [:],
      conversations: interactive ? [conversation] : [],
      onSelectConversation: interactive ? { _ in } : nil
    )
    return status.monitorBody(maximumHeight: 260)
  }

  private func headerSystemAccent(_ palette: OverlayAppearancePalette) -> OverlayColorToken {
    var color = CSPalette.chromeAccent
    NSAppearance(named: palette.appearance == .dark ? .darkAqua : .aqua)?
      .performAsCurrentDrawingAppearance {
        color = CSPalette.chromeAccent.usingColorSpace(.sRGB) ?? CSPalette.chromeAccent
      }
    let hex =
      UInt32((color.redComponent * 255).rounded()) << 16
      | UInt32((color.greenComponent * 255).rounded()) << 8
      | UInt32((color.blueComponent * 255).rounded())
    return OverlayColorToken(hex)
  }

  private func headerContains(
    _ pixels: [HeaderPixel], near token: OverlayColorToken, tolerance: CGFloat
  ) -> Bool {
    headerContains(pixels, near: headerPixel(token.nsColor), tolerance: tolerance)
  }

  private func headerContains(
    _ pixels: [HeaderPixel], near target: HeaderPixel, tolerance: CGFloat
  ) -> Bool {
    pixels.contains { pixel in
      pixel.alpha > 0.45 && headerDistance(pixel, target) < tolerance
    }
  }

  /// A role colour is a hue, not a lightness. The olive status is muted
  /// enough that a neutral grey of its lightness lies 0.13 from it, and the
  /// antialiased rim of the Agents button's unread dot (primary text, black
  /// or white) paints such greys in both appearances (div0 swiftc probe,
  /// 2026-10-19: 0.127 light, 0.133 dark; without the dot 0.272 and 0.175).
  /// Only a pixel with at least half the role's chroma can wear the role; a
  /// glyph painted in the agent violet still matches at 0.000.
  private func headerContainsHue(
    _ pixels: [HeaderPixel], near target: HeaderPixel, tolerance: CGFloat
  ) -> Bool {
    let floor = headerChroma(target) / 2
    return pixels.contains { pixel in
      pixel.alpha > 0.45 && headerChroma(pixel) >= floor
        && headerDistance(pixel, target) < tolerance
    }
  }

  private func headerChroma(_ pixel: HeaderPixel) -> CGFloat {
    max(pixel.red, pixel.green, pixel.blue) - min(pixel.red, pixel.green, pixel.blue)
  }

  /// A role colour as this raster paints it. The raster comes back through
  /// the display's colour transform: on div0 (2026-10-19) the dark sheet
  /// #16161C reads 0.113 instead of 0.086 and the muted grey 0.667 instead of
  /// 0.604, which put the resting grey 0.158 from the nominal olive and only
  /// 0.175 from the olive as painted. Comparing a painted glyph with a
  /// nominal token measures the display, not the control.
  private func headerRendered(
    _ token: OverlayColorToken, palette: OverlayAppearancePalette
  ) -> HeaderPixel {
    let size = NSSize(width: 8, height: 8)
    let panel = FloatingOverlayPanel(
      contentRect: NSRect(x: 280, y: 460, width: size.width, height: size.height),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.appearance = NSAppearance(named: palette.appearance == .dark ? .darkAqua : .aqua)
    let host = NSHostingView(
      rootView: Rectangle().fill(token.color)
        .frame(width: size.width, height: size.height)
        .preferredColorScheme(palette.appearance == .dark ? .dark : .light))
    host.frame = NSRect(origin: .zero, size: size)
    panel.contentView = host
    BackgroundTestWindow.present(panel)
    defer { panel.orderOut(nil) }
    headerSettle(host)
    let raster = headerRaster(host)
    guard !raster.pixels.isEmpty else { return headerPixel(token.nsColor) }
    return raster.pixels[raster.pixels.count / 2]
  }

  // A one-device-pixel 80%-opacity stroke is composited with the background;
  // its pixels need the accent's direction, not the unblended opaque RGB value.
  private func headerAccentPixelCount(
    _ before: [HeaderPixel], _ after: [HeaderPixel], accent: OverlayColorToken
  ) -> Int {
    let target = headerPixel(accent.nsColor)
    return zip(before, after).filter { background, observed in
      let dr = target.red - background.red
      let dg = target.green - background.green
      let db = target.blue - background.blue
      let length = dr * dr + dg * dg + db * db
      guard length > 0.01 else { return false }
      let coverage =
        ((observed.red - background.red) * dr
          + (observed.green - background.green) * dg
          + (observed.blue - background.blue) * db) / length
      guard (0.15...0.9).contains(coverage) else { return false }
      let expected = HeaderPixel(
        red: background.red + coverage * dr, green: background.green + coverage * dg,
        blue: background.blue + coverage * db, alpha: observed.alpha)
      return observed.alpha > 0.45 && headerDistance(observed, expected) < 0.08
    }.count
  }

  func testHairlineColorMeasurementAcceptsCompositingAndRejectsAnotherHueOrNoChange() {
    let background = HeaderPixel(red: 1, green: 1, blue: 1, alpha: 1)
    let blueBlend = HeaderPixel(red: 0.6, green: 0.8, blue: 1, alpha: 1)
    let wrongHue = HeaderPixel(red: 1, green: 0.6, blue: 0.8, alpha: 1)
    let baseline = Array(repeating: background, count: 12)
    let accent = OverlayColorToken(0x007FFF)
    XCTAssertEqual(
      headerAccentPixelCount(baseline, Array(repeating: blueBlend, count: 12), accent: accent), 12)
    XCTAssertEqual(
      headerAccentPixelCount(baseline, Array(repeating: wrongHue, count: 12), accent: accent), 0)
    XCTAssertEqual(headerAccentPixelCount(baseline, baseline, accent: accent), 0)
  }

  private func headerShift(
    _ before: [HeaderPixel], _ after: [HeaderPixel], toward token: OverlayColorToken
  ) -> CGFloat {
    let target = headerPixel(token.nsColor)
    var moved = 0
    var gain: CGFloat = 0
    for (lhs, rhs) in zip(before, after) where headerDistance(lhs, rhs) > 0.05 {
      gain += headerDistance(lhs, target) - headerDistance(rhs, target)
      moved += 1
    }
    guard moved > 8 else { return 0 }
    return gain / CGFloat(moved)
  }

  private func headerDelta(_ before: [HeaderPixel], _ after: [HeaderPixel]) -> CGFloat {
    zip(before, after).reduce(CGFloat(0)) { partial, pair in
      max(partial, headerDistance(pair.0, pair.1))
    }
  }

  private func headerInteriorDelta(
    _ before: [HeaderPixel], _ after: [HeaderPixel], width: Int
  ) -> CGFloat {
    let scale = CGFloat(width) / 64
    let center = CGFloat(width) / 2
    return zip(before, after).enumerated().reduce(CGFloat(0)) { delta, item in
      let x = CGFloat(item.offset % width) - center
      let y = CGFloat(item.offset / width) - center
      guard x * x + y * y < 64 * scale * scale else { return delta }
      return max(delta, headerDistance(item.element.0, item.element.1))
    }
  }

  private func headerPixel(_ color: NSColor) -> HeaderPixel {
    let resolved = color.usingColorSpace(.sRGB) ?? color
    return HeaderPixel(
      red: resolved.redComponent, green: resolved.greenComponent,
      blue: resolved.blueComponent, alpha: resolved.alphaComponent)
  }

  private func headerDistance(_ lhs: HeaderPixel, _ rhs: HeaderPixel) -> CGFloat {
    let red = lhs.red - rhs.red
    let green = lhs.green - rhs.green
    let blue = lhs.blue - rhs.blue
    return (red * red + green * green + blue * blue).squareRoot()
  }

  /// Founder, 2026-10-15: the lit speaker swallowed its glyph, because the
  /// glass and the symbol wore the same violet. A lit control washes its glass
  /// with a pastel of the colour; the glyph keeps the whole colour. (An
  /// offscreen raster does not draw glass tint, so this pins the contract.)
  func testLitAgentControlWashesItsGlassWithAPastelOfItsColour() {
    for palette in [OverlayAppearancePalette.dark, .light] {
      let accent = palette.agentAccent.color
      let glass = OverlayAgentAudioControls.litGlass(accent)
      XCTAssertEqual(glass, accent.opacity(OverlayAgentAudioControls.litGlassOpacity))
      XCTAssertNotEqual(glass, accent)
    }
    XCTAssertEqual(
      OverlayAgentAudioControls.litGlass(.red),
      Color.red.opacity(OverlayAgentAudioControls.litGlassOpacity))
    XCTAssertLessThanOrEqual(OverlayAgentAudioControls.litGlassOpacity, 0.35)
    XCTAssertNil(OverlayAgentAudioControls.litGlass(nil), "an unlit control keeps plain glass")
  }

  /// Founder's website shots (2026-10-18): bubbles stayed legible under the
  /// header glass, a mouse brought back legacy scrollers, the expandable
  /// receipt sat right of a plain one and a jargon badge rode on replies.
  func testConversationFadesUnderTheHeaderAndKeepsItsChromeQuiet() throws {
    let conversation = try source("Overlay/OverlayConversationView.swift")
    XCTAssertTrue(
      conversation.contains(".contentMargins(.top, topInset + visibleNavigationHeight)"))
    XCTAssertTrue(conversation.contains(".scrollClipDisabled()"))
    XCTAssertTrue(conversation.contains(".scrollEdgeEffectHidden(true, for: .top)"))
    XCTAssertTrue(conversation.contains(".scrollEdgeEffectHidden(true, for: .bottom)"))
    XCTAssertFalse(conversation.contains("scrollEdgeEffectHidden(true, for: [.top, .bottom])"))
    XCTAssertTrue(conversation.contains(".csAutohidingScrollers()"), "one scroller owner")
    let scroller = try source("../DesignSystem/CSScroller.swift")
    XCTAssertTrue(scroller.contains("scrollView.scrollerStyle = .overlay"))
    XCTAssertTrue(scroller.contains("NSScroller.preferredScrollerStyleDidChangeNotification"))
    XCTAssertFalse(
      try source("Overlay/OverlayCanvasSurface.swift").contains("scrollerStyle"),
      "the overlay keeps no scroller policy of its own")
    XCTAssertTrue(
      conversation.contains(".menuStyle(.borderlessButton)"), "the receipt stays a native menu")
    XCTAssertTrue(
      conversation.contains(".padding(.leading, -Self.receiptMenuLabelInset)"),
      "receipt keeps the edge")
    XCTAssertFalse(conversation.contains("\"Unsolicited reply\""))
  }

  /// Founder, 2026-10-18: "te scrolle muszą zniknąć". SwiftUI's indicator
  /// visibility cannot keep that promise with a mouse attached, so no screen
  /// rests on it; every surface goes through `CSScrollerPin`.
  func testNoScreenRestsOnSwiftUIScrollIndicatorsAlone() throws {
    let screens = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Codescribe/Screens")
    let files = try XCTUnwrap(
      FileManager.default.enumerator(at: screens, includingPropertiesForKeys: nil)
    )
    .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    XCTAssertFalse(files.isEmpty)
    for file in files {
      // Comments may still name what stood there; code may not.
      let code = try String(contentsOf: file, encoding: .utf8)
        .split(separator: "\n")
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
      XCTAssertFalse(
        code.contains(".scrollIndicators(.hidden)"), "\(file.lastPathComponent) hides by hope")
      XCTAssertFalse(code.contains("overlayAutohidingScroller"), file.lastPathComponent)
    }
  }

  /// Store-minted attachment names never reach a chip.
  func testAttachmentChipNamesThePictureOrTheChosenFile() {
    let hash = String(repeating: "a1", count: 32)
    let image = String(localized: "Image")
    XCTAssertEqual(ConversationAttachmentLabel.display(fileName: "inline_\(hash).png"), image)
    let size = ByteCountFormatter.string(fromByteCount: 2_048, countStyle: .file)
    XCTAssertEqual(
      ConversationAttachmentLabel.display(fileName: "inline_\(hash).png", bytes: 2_048),
      "\(image) · \(size)")
    XCTAssertEqual(
      ConversationAttachmentLabel.display(fileName: "clipboard_\(hash)_report.pdf"), "report.pdf")
    XCTAssertEqual(
      ConversationAttachmentLabel.display(fileName: "clipboard_short_report.pdf"),
      "clipboard_short_report.pdf", "only a full content hash is peeled")
    XCTAssertEqual(ConversationAttachmentLabel.display(fileName: "notes.txt"), "notes.txt")
  }

  func testLeadingHintNeverClampsOverFiszkaAnchorAndClearsNarrowFiszkaLeadingControls() {
    let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let fiszka = NSRect(x: 1180, y: 740, width: 215, height: 30)
    let innerNameButton = NSRect(x: 1225, y: 741, width: 96, height: 28)

    // Even a compact card/chip small enough to fit inside `fiszka`'s width and
    // height must not clamp onto the hovered control when there is no room
    // beside or under it inside `fiszka`.
    let compactPlacement = OverlayHintPanel.frame(
      size: CGSize(width: 68, height: 18),
      leading: innerNameButton,
      parentFrame: fiszka,
      within: screen)
    XCTAssertFalse(
      compactPlacement.intersects(fiszka),
      "a compact fiszka must place its hint beside the window, never over its own label")
    XCTAssertEqual(compactPlacement.maxX, fiszka.minX - OverlayHintPanel.gap, accuracy: 0.5)

    // A narrow fiszka (168pt) whose inner name button starts ~45pt from the
    // leading edge (after detach grip + digit + status dot) still anchors to
    // `parentFrame.minX` so the 280pt preview popover never overlaps `[grip 2 •]`.
    let narrowFiszka = NSRect(x: 1240, y: 740, width: 168, height: 28)
    let narrowNameButton = NSRect(x: 1285, y: 740, width: 64, height: 28)
    let previewPlacement = OverlayHintPanel.frame(
      size: CGSize(width: 280, height: 110),
      leading: narrowNameButton,
      parentFrame: narrowFiszka,
      within: screen)
    XCTAssertEqual(previewPlacement.maxX, narrowFiszka.minX - OverlayHintPanel.gap, accuracy: 0.5)
    XCTAssertFalse(previewPlacement.intersects(narrowFiszka))

    // A wide split window with a sidebar row still keeps its preview card
    // inside the window without covering the sidebar row.
    let splitWindow = NSRect(x: 200, y: 160, width: 760, height: 520)
    let sidebarRow = NSRect(x: 212, y: 580, width: 190, height: 32)
    let splitPlacement = OverlayHintPanel.frame(
      size: CGSize(width: 260, height: 140),
      leading: sidebarRow,
      parentFrame: splitWindow,
      within: screen)
    XCTAssertTrue(splitWindow.contains(splitPlacement))
    XCTAssertFalse(splitPlacement.intersects(sidebarRow))
  }

  private func source(_ relative: String) throws -> String {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Codescribe/Screens")
      .appendingPathComponent(relative)
    return try String(contentsOf: url, encoding: .utf8)
  }
}

private struct HeaderPixel {
  var red: CGFloat
  var green: CGFloat
  var blue: CGFloat
  var alpha: CGFloat
}

/// The transcription button is private to the overlay. This mounts the same
/// production glyph (`OverlayTranscriptionGlyph`) and chrome the header uses.
private struct HeaderHoverTranscription: View {
  let palette: OverlayAppearancePalette
  var selected = false

  var body: some View {
    Button(action: {}) {
      OverlayTranscriptionGlyph(selected: selected, palette: palette)
    }
    .buttonStyle(.plain)
    .modifier(
      OverlayHeaderControlChrome(
        title: "Show transcription", accent: .state, palette: palette,
        selected: selected))
  }
}

private struct HeaderHoverAgents: View {
  let palette: OverlayAppearancePalette
  let unread: Bool

  var body: some View {
    OverlayChannelStatusView(
      channels: [],
      unavailable: false,
      palette: palette,
      animates: false,
      unreadCounts: unread ? ["thread": 2] : [:],
      onShowMonitor: {}
    )
  }
}

@MainActor

private func headerHoverControls(
  palette: OverlayAppearancePalette,
  microphone: Bool,
  preview: Bool,
  canFinish: Bool = false,
  isFinalizing: Bool = false,
  recordingLight: OverlayRecordingLight? = nil
) -> OverlayRecordingControls {
  var controls = OverlayRecordingControls(
    canFinish: canFinish,
    presentationMode: .mini,
    compact: false,
    palette: palette,
    onIntent: { _ in },
    onPreviewToggle: {},
    isFinalizing: isFinalizing,
    recordingLight: recordingLight,
    animates: false
  )
  controls.showsRecordingButton = microphone
  controls.showsPreviewButton = preview
  return controls
}

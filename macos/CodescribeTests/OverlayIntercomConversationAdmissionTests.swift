import AppKit
import SwiftUI
import Vision
import XCTest

@testable import Codescribe

@MainActor
final class OverlayIntercomConversationAdmissionTests: XCTestCase {
  // Founder correction, 2026-10-26 12:26Z and 12:41Z: a grouped card
  // reveals header -> context -> messages -> input as its size permits.
  // Monika, 2026-11-07: the 13 pt text / content-sized mini bar is the contract.
  // The card is as tall as the first readable preview needs (context strip,
  // three body lines at `bodyFontSize` since 032cbc10, its route line and the
  // preview's padding), so it stays below the composer gate at every scale.
  func testGroupedCardBelowComposerGateRendersOnlyLatestPreview() throws {
    // The height comes from the product's own admission numbers, so a change
    // of the preview minimum moves this fixture with it instead of leaving a
    // constant that admits nothing. `renderCard` multiplies by the scale;
    // 1 pt absorbs the round trip.
    for scale in [CGFloat(0.8), 1, 1.6] {
      let type = IntercomPreviewTypography.measured(scale: scale)
      let lines = CGFloat(OverlayIntercomWidgetLayout.minimumCompactPreviewBodyLines)
      let admitted =
        OverlayIntercomWidgetLayout.controlHeight(scale: scale)
        + OverlayIntercomWidgetLayout.contextStripHeight(scale: scale)
        + lines * (type.lineHeight + OverlayIntercomWidgetLayout.compactPreviewBodyLineSpacing)
        - OverlayIntercomWidgetLayout.compactPreviewBodyLineSpacing
        + type.metadataLineHeight
        + 2 * OverlayIntercomWidgetLayout.compactPreviewVerticalPadding
        + OverlayIntercomWidgetLayout.compactPreviewSpacing
      try renderCard(scale: scale, height: (admitted + 1) / scale, expectsComposer: false)
    }
  }

  func testGroupedCardAboveComposerGateKeepsHistoryAndSharedDraft() throws {
    for scale in [CGFloat(0.8), 1, 1.6] {
      try renderCard(scale: scale, expectsComposer: true)
    }
  }

  func testOpenedCardKeepsFullConversationAndSharedDraft() throws {
    try renderCard(scale: 1, expanded: true, expectsComposer: true)
  }

  private func renderCard(
    scale: CGFloat, expanded: Bool = false, height: CGFloat = 500, expectsComposer: Bool
  ) throws {
    let identity = AgentPlaybackIdentity(
      provider: "codex", session: "compact-admission", bus: "/fixture/bus")
    let owner = try XCTUnwrap(
      OverlayConversationOwner(row: [
        "provider": "codex", "provider_session_id": identity.session,
        "lease_id": identity.leaseID, "channel": "3", "name": "Agent",
      ]))
    let messages = ["Earlier amber sentence", "**Latest olive sentence**"].enumerated().map {
      index, text in
      OverlayConversationMessage(
        id: "reply-\(index)", kind: .reply, text: text, order: UInt64(index),
        emittedAt: "2026-10-25T18:00:00Z", owner: owner, recipients: [], deliveryID: nil,
        replyTo: nil, unsolicited: false, playback: nil, busPath: identity.bus)
    }
    let conversation = OverlayConversation(
      id: owner.id, channel: "3", name: "Agent", owner: owner, messages: messages)
    let state = OverlayState()
    state.applyChannelRoster([
      .init(
        channel: "3", audience: "Agent", provider: "codex", providerSessionId: identity.session,
        open: false, loud: false, autosealDeadlineUnixMs: nil, followerAlive: true,
        unreadSinceUnixMs: nil)
    ])
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [conversation]))
    state.conversationDrafts[conversation.id] = "Preserve shared draft"
    state.publishConversationText = { _, _, _, _ in
      XCTFail("Rendering must not send")
      return .empty
    }
    let generation = state.captureGeneration
    let keyBefore = NSApp.keyWindow
    let suite = "CodescribeTests.compact-conversation.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let controller = OverlayIntercomWidgetController(
      state: state, textScale: TextScaleController(key: suite),
      desktopStore: OverlayIntercomDesktopStore(defaults: defaults))
    defer { controller.invalidate() }
    let width = 600 * scale
    let height = height * scale
    let host = NSHostingView(
      rootView: controller.offscreenCard(
        .init(digit: "3", conversation: conversation), width: width, height: height, scale: scale,
        expanded: expanded
      )
      .environment(\.csTextScale, scale).environment(\.colorScheme, .dark)
      .symbolEffectsRemoved().transaction { $0.disablesAnimations = true }
      .background(OverlayAppearancePalette.dark.desktopBackground.color))
    host.sizingOptions = []
    host.frame = CGRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(
      contentRect: CGRect(x: -10000, y: -10000, width: width, height: height),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    host.layoutSubtreeIfNeeded()
    let editors = descendants(host).compactMap { $0 as? NSTextView }.filter(\.isEditable)
    if expectsComposer {
      XCTAssertEqual(editors.count, 1)
      XCTAssertEqual(editors.first?.string, "Preserve shared draft")
    } else {
      XCTAssertTrue(editors.isEmpty, "A card below the gate remains a passive preview")
    }
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let cgImage = try XCTUnwrap(bitmap.cgImage)
    let attachment = XCTAttachment(image: NSImage(cgImage: cgImage, size: host.bounds.size))
    attachment.name = "Closed-rich-preview-scale-\(scale)"
    attachment.lifetime = .keepAlways
    add(attachment)
    let request = VNRecognizeTextRequest()
    // These assertions only need phrase presence; fast mode keeps three
    // offscreen scale renders under the suite's per-test time ceiling.
    request.recognitionLevel = .fast
    request.usesLanguageCorrection = false
    // The offscreen bitmap is 1x: at scale 0.8 the 13 pt body is about ten
    // pixels tall and fast recognition reads "Latest" as "Late8t". Reading an
    // enlarged copy keeps the fast mode and its time budget.
    let enlarged = try XCTUnwrap(
      CGContext(
        data: nil, width: cgImage.width * 3, height: cgImage.height * 3, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    enlarged.interpolationQuality = .high
    enlarged.draw(
      cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width * 3, height: cgImage.height * 3))
    try VNImageRequestHandler(cgImage: try XCTUnwrap(enlarged.makeImage())).perform([request])
    let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(
      separator: " ")
    XCTAssertEqual(
      text.localizedCaseInsensitiveContains("Earlier amber sentence"), expectsComposer, text)
    XCTAssertFalse(text.contains("**"), "Markdown must render, not expose its source")
    XCTAssertTrue(text.localizedCaseInsensitiveContains("Latest olive sentence"), text)
    XCTAssertTrue(
      text.contains(String(localized: "You")), "The route must identify the recipient: \(text)")
    XCTAssertEqual(state.conversationDrafts[conversation.id], "Preserve shared draft")
    XCTAssertEqual(state.captureGeneration, generation)
    XCTAssertTrue(state.pendingTextMessages.isEmpty)
    XCTAssertEqual(controller.interactionWindowCounts.owned, 0)
    XCTAssertTrue(NSApp.keyWindow === keyBefore)
  }

  private func descendants(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(descendants)
  }
}

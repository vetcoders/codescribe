import AppKit
import SwiftUI
import XCTest

@testable import Codescribe

@MainActor
final class OverlayComposerSyncTests: XCTestCase {
  func testNativeComposerActionsRenderAlignedAndMuted() throws {
    try assertNativeComposerActions(compact: false, width: 480)
  }

  func testNarrowInlineComposerKeepsAllThreeActionsAlignedAndMuted() throws {
    try assertNativeComposerActions(compact: true, width: 220)
  }

  func testLinkedSyncUsesAccentWhileOtherActionsStayMuted() throws {
    try assertNativeComposerActions(compact: true, width: 220, linked: true)
  }

  func testDisabledSendIsDimmerThanAvailableActions() throws {
    try assertNativeComposerActions(compact: true, width: 220, sendEnabled: false)
  }

  private func assertNativeComposerActions(
    compact: Bool, width: CGFloat, linked: Bool = false, sendEnabled: Bool = true
  ) throws {
    let palette = OverlayAppearancePalette.dark
    let composer = OverlayConversationComposer(
      palette: palette, draft: .constant(sendEnabled ? "A shared draft" : ""),
      maximumEditorHeight: compact ? 28 : nil, sending: false, onSubmit: {},
      onToggleDraftMicrophone: {},
      draftSyncChoices: [.init(id: "peer", title: "Peer", selected: linked, enabled: true)],
      draftSyncNames: linked ? ["Agent", "Peer"] : [], draftSyncEnabled: true,
      onActivateDraftSync: {})
    let host = NSHostingView(
      rootView:
        composer
        .padding(12).background(palette.desktopBackground.color)
        .environment(\.colorScheme, .dark)
        // Production hosts the composer under the window's focus policy; this
        // fixture is an idle background window, so no keyboard outline is ink.
        .csFocusPolicy()
        .environment(\.appearsActive, false))
    host.sizingOptions = []
    let height: CGFloat = compact ? 120 : 160
    host.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(
      contentRect: NSRect(x: -10000, y: -10000, width: width, height: height),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    BackgroundTestWindow.present(window)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let image = NSImage(cgImage: try XCTUnwrap(bitmap.cgImage), size: host.bounds.size)
    let screenshot = XCTAttachment(image: image)
    screenshot.name =
      linked
      ? "Compact-linked-sync-accent"
      : !sendEnabled
        ? "Compact-disabled-send"
        : compact ? "Compact-narrow-composer-actions" : "Muted-aligned-composer-actions"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    // Measure visible ink, rather than assuming equal layout metrics imply
    // equal native Menu/Button output. AX is unavailable in this background host.
    let pixelScale = CGFloat(bitmap.pixelsWide) / host.bounds.width
    let controlSize = ComposerControlMetrics.hitTargetSize
    let stride =
      controlSize
      + (compact
        ? ComposerControlMetrics.intercomSpacing : ComposerControlMetrics.spacing)
    let rightInset: CGFloat =
      12
      + (compact
        ? ComposerControlMetrics.intercomHorizontalPadding
        : ComposerControlMetrics.horizontalPadding)
    let textView = try XCTUnwrap(editor(in: host))
    let viewport = try XCTUnwrap(textView.enclosingScrollView)
    let editorFrame = viewport.convert(viewport.bounds, to: host)
    let editorBottom = host.isFlipped ? editorFrame.maxY : host.bounds.height - editorFrame.minY
    // Actions occupy the editor's bottom corners. The Sync action is folded
    // into the leading plus menu; it is not a third trailing control.
    let actionStart = max(0, Int(floor((editorBottom - controlSize) * pixelScale)))
    let actionEnd = min(bitmap.pixelsHigh, Int(ceil(editorBottom * pixelScale)))
    XCTAssertGreaterThan(textView.enclosingScrollView?.bounds.width ?? 0, 60)
    XCTAssertEqual(textView.font?.pointSize ?? 0, 14)
    var centers: [CGFloat] = []
    var heights: [CGFloat] = []
    var peaks: [CGFloat] = []
    for slot in 0..<3 {
      let right =
        slot == 2
        ? editorFrame.minX + controlSize
        : host.bounds.width - rightInset - CGFloat(slot) * stride
      let left = right - controlSize
      var minY = bitmap.pixelsHigh
      var maxY = -1
      var inkCount = 0
      var peak = CGFloat.zero
      var pixels: [(y: Int, brightness: CGFloat)] = []
      for y in min(actionStart, actionEnd)..<actionEnd {
        for x in Int(left * pixelScale)..<Int(right * pixelScale) {
          guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
          let brightness = max(color.redComponent, color.greenComponent, color.blueComponent)
          pixels.append((y, brightness))
          peak = max(peak, brightness)
        }
      }
      // Measure each glyph against its own peak. A fixed low threshold for
      // disabled ink also counts the glass background as a sixty-point icon.
      for pixel in pixels where pixel.brightness > peak * 0.8 {
        inkCount += 1
        minY = min(minY, pixel.y)
        maxY = max(maxY, pixel.y)
      }
      XCTAssertGreaterThan(inkCount, 20, "Each action must actually render its glyph")
      if !linked || slot != 2 {
        XCTAssertLessThan(peak, 0.8, "Idle action must not render bright white/accent ink")
      }
      centers.append(CGFloat(minY + maxY) / (2 * pixelScale))
      heights.append(CGFloat(maxY - minY + 1) / pixelScale)
      peaks.append(peak)
    }
    for index in 1..<3 {
      XCTAssertEqual(centers[index], centers[0], accuracy: 1.5, "Visible glyph centers must align")
      if index == 1 {
        XCTAssertEqual(
          heights[index], heights[0], accuracy: 2, "Microphone and Send retain their optical size")
      } else {
        // The leading action is now the system plus, not the former link
        // symbol. Its shorter ink bounds do not imply a smaller control/font.
        XCTAssertGreaterThan(heights[index], controlSize / 3)
        XCTAssertLessThan(heights[index], controlSize)
      }
      if !linked && sendEnabled {
        XCTAssertEqual(peaks[index], peaks[0], accuracy: 0.05, "Idle glyphs must use the same ink")
      }
    }
    if linked { XCTAssertGreaterThan(peaks[2], max(peaks[0], peaks[1]) + 0.1) }
    if !sendEnabled { XCTAssertLessThan(peaks[0], min(peaks[1], peaks[2]) * 0.6) }
  }

  func testForwardSyncJoinKeepsDifferentPrivateDraftsUnchanged() throws {
    let (state, agents) = try fixture(count: 2)
    state.setConversationDraft("Private source", for: agents[0].id)
    state.setConversationDraft("Private target", for: agents[1].id)

    XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: agents[1].id))
    XCTAssertEqual(state.conversationDraft(for: agents[0].id), "Private source")
    XCTAssertEqual(state.conversationDraft(for: agents[1].id), "Private target")
  }

  func testForwardSyncJoinNeverCopiesExistingProseIntoEmptyTarget() throws {
    let (state, agents) = try fixture(count: 2)
    state.setConversationDraft("Private source", for: agents[0].id)

    XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: agents[1].id))
    XCTAssertEqual(state.conversationDraft(for: agents[0].id), "Private source")
    XCTAssertEqual(state.conversationDraft(for: agents[1].id), "")
  }

  func testTypedPublisherCarriesOnlyExplicitOwnerCoordinatesAsSyncContext() throws {
    let (_, agents) = try fixture(count: 2)
    let owner = try XCTUnwrap(agents[0].owner)
    let peer = try XCTUnwrap(agents[1].owner)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("leases"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let receipt: [String: String] = [
      "schema": "codescribe.agent-bridge.lease.v1", "provider": owner.provider,
      "provider_session_id": owner.providerSessionID, "lease_id": owner.leaseID,
      "bus": root.appendingPathComponent("bus.jsonl").path,
    ]
    try JSONSerialization.data(withJSONObject: receipt).write(
      to: root.appendingPathComponent("leases/\(owner.leaseID).json"))
    let args = try RealAgentBridgeInstaller.busTextArguments(
      holdSeconds: 0, owner: owner, root: root, alsoSentTo: [peer])
    let index = try XCTUnwrap(args.firstIndex(of: "--also-sent-to"))
    let metadata = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(args[index + 1].utf8)) as? [[String: String]])
    XCTAssertEqual(
      metadata,
      [
        [
          "channel": peer.channel, "provider": peer.provider,
          "provider_session_id": peer.providerSessionID, "lease_id": peer.leaseID,
        ]
      ])
    let single = try RealAgentBridgeInstaller.busTextArguments(
      holdSeconds: 0, owner: owner, root: root)
    let broadcast = try RealAgentBridgeInstaller.busTextArguments(
      holdSeconds: 0, owner: nil, root: root, alsoSentTo: [peer])
    XCTAssertFalse(single.contains("--also-sent-to"))
    XCTAssertFalse(broadcast.contains("--also-sent-to"))
  }

  func testFutureTypingAndAttachmentsUsePerOwnerDraftsAndUnlinkRetainsBoth() throws {
    let (state, agents) = try fixture()
    let privateText = ["First", "Second", "Third"]
    for (agent, text) in zip(agents, privateText) {
      state.setConversationDraft(text, for: agent.id)
    }
    XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: agents[1].id))
    XCTAssertTrue(state.toggleDraftSync(from: agents[1].id, with: agents[2].id))
    XCTAssertEqual(agents.map { state.conversationDraft(for: $0.id) }, privateText)
    append(" shared", to: agents[1].id, state: state)
    let attachment = ConversationAttachmentPointer.configDirectory
      .appendingPathComponent("attachments/sync-\(UUID().uuidString).txt")
    try FileManager.default.createDirectory(
      at: attachment.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("Shared attachment".utf8).write(to: attachment)
    defer { try? FileManager.default.removeItem(at: attachment) }
    let path = attachment.path
    let parts = ConversationDraft.split(state.conversationDraft(for: agents[1].id))
    state.setConversationDraft(
      ConversationDraft.compose(text: parts.text, attachments: [path]), for: agents[1].id)
    XCTAssertEqual(state.conversationDrafts.count, 3, "Each exact owner retains its full draft")
    XCTAssertFalse(state.conversationDrafts.keys.contains { $0.hasPrefix("draft-sync:") })
    for (agent, text) in zip(agents, privateText) {
      let own = ConversationDraft.split(state.conversationDraft(for: agent.id))
      XCTAssertEqual(own.text, text + " shared")
      XCTAssertEqual(try attachmentIdentities(own.attachments), try attachmentIdentities([path]))
    }
    state.stopDraftSync(for: agents[0].id)
    append(" local", to: agents[0].id, state: state)
    XCTAssertEqual(
      ConversationDraft.split(state.conversationDraft(for: agents[0].id)).text, "First shared local"
    )
    XCTAssertEqual(
      ConversationDraft.split(state.conversationDraft(for: agents[1].id)).text, "Second shared")
    state.stopDraftSync(for: agents[1].id)
    XCTAssertTrue(state.conversationDraftGroups.isEmpty)
    XCTAssertEqual(
      ConversationDraft.split(state.conversationDraft(for: agents[2].id)).text, "Third shared")
  }

  /// The inbox and 0 · All are chosen from, never offered: they are sources
  /// of a draft link, not destinations (Maciej, 2026-10-30 13:58–14:24).
  func testJoiningAllowsDifferentPrivateDraftsAndNeverOffersBroadcastOrInbox() throws {
    let (state, agents) = try fixture()
    let broadcast = OverlayConversation(
      id: "0", channel: "0", name: "All", owner: nil, messages: [])
    let inbox = OverlayConversation(
      id: "10", channel: "10", name: "Your Inbox", owner: nil, messages: [])
    state.applyConversationSnapshot(
      .init(deliveries: [], conversations: [broadcast, inbox] + agents))
    state.setConversationDraft("Source", for: agents[0].id)
    state.setConversationDraft("Retain this private draft", for: agents[1].id)
    let choices = state.draftSyncChoices(for: agents[0])
    XCTAssertEqual(Set(choices.map(\.id)), Set(agents.dropFirst().map(\.id)))
    XCTAssertEqual(choices.first(where: { $0.id == agents[1].id })?.enabled, true)
    XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: agents[1].id))
    XCTAssertEqual(state.conversationDraft(for: agents[0].id), "Source")
    XCTAssertEqual(state.conversationDraft(for: agents[1].id), "Retain this private draft")
    for source in [broadcast, inbox] {
      XCTAssertTrue(source.isDraftSyncSource)
      XCTAssertEqual(
        Set(state.draftSyncChoices(for: source).map(\.id)), Set(agents.map(\.id)),
        "a source offers every agent and never the other source")
    }
  }

  func testPartialPublicationRetriesOnlyMissingExactOwnersAndKeepsGroupForNextDraft() async throws {
    let (state, agents) = try fixture()
    for target in agents.dropFirst() {
      XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: target.id))
    }
    append("First", to: agents[0].id, state: state)
    let reply = try XCTUnwrap(
      OverlayUserReplyReference(row: [
        "message_id": "parent", "author": "Agent 2", "text": "Question",
      ]))
    state.conversationReplies[agents[1].id] = reply
    var calls: [(String, String, OverlayUserReplyReference?)] = []
    var refuseSecond = true
    var expectedText = "First"
    var coAddressed = true
    state.publishConversationText = { owner, text, reference, peers in
      let owner = try XCTUnwrap(owner)
      XCTAssertEqual(
        Set(peers.map(\.id)), coAddressed ? Set(agents.map(\.id)).subtracting([owner.id]) : [])
      XCTAssertEqual(text, expectedText, "Co-addressing must never become user text")
      calls.append((owner.id, text, reference))
      if owner.id == agents[1].id && refuseSecond { throw CocoaError(.fileWriteNoPermission) }
      return .empty
    }
    await state.sendConversationText(agents[0])
    XCTAssertEqual(calls.map { $0.0 }, agents.map(\.id))
    XCTAssertNotNil(state.draftSyncSendError(for: agents[0].id))
    XCTAssertEqual(agents.map { state.conversationDraft(for: $0.id) }, ["", "First", ""])
    XCTAssertEqual(calls[1].2, reply)
    refuseSecond = false
    coAddressed = false
    await state.sendConversationText(agents[1])
    XCTAssertEqual(calls.map { $0.0 }, [agents[0].id, agents[1].id, agents[2].id, agents[1].id])
    XCTAssertEqual(calls.last?.2, reply)
    XCTAssertNil(state.conversationReplies[agents[1].id])
    for agent in agents { XCTAssertEqual(state.conversationDraft(for: agent.id), "") }
    XCTAssertEqual(state.conversationDraftGroups.count, 1, "Sync remains enabled after Send")
    XCTAssertTrue(state.pendingTextMessages.isEmpty)
    expectedText = "Second"
    coAddressed = true
    append("Second", to: agents[1].id, state: state)
    await state.sendConversationText(agents[1])
    XCTAssertEqual(calls.suffix(3).map { $0.1 }, ["Second", "Second", "Second"])
  }

  func testEditsDuringPublicationAreNotClearedOrSentAsPartOfOlderBatch() async throws {
    let (state, agents) = try fixture(count: 2)
    XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: agents[1].id))
    append("Frozen outgoing text", to: agents[0].id, state: state)
    var texts: [String] = []
    state.publishConversationText = { _, text, _, _ in
      texts.append(text)
      if texts.count == 1 {
        state.setConversationDraft("New private draft", for: agents[1].id)
        await state.sendConversationText(agents[1])
      }
      return .empty
    }
    await state.sendConversationText(agents[0])
    XCTAssertEqual(
      texts, ["Frozen outgoing text", "Frozen outgoing text"],
      "Editing does not recall a Send already authorized for an exact live owner")
    XCTAssertEqual(state.conversationDraft(for: agents[0].id), "")
    XCTAssertEqual(state.conversationDraft(for: agents[1].id), "New private draft")
    await state.sendConversationText(agents[1])
    XCTAssertEqual(texts, ["Frozen outgoing text", "Frozen outgoing text", "New private draft"])
    XCTAssertEqual(state.conversationDraft(for: agents[1].id), "")
  }

  func testSyncCoAddressesStayFrozenWhenAChannelIsReboundDuringSend() async throws {
    let (state, agents) = try fixture(count: 2)
    XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: agents[1].id))
    append("Frozen group", to: agents[0].id, state: state)
    let successor = try conversation(channel: agents[1].channel, suffix: "new-owner")
    var targets: [String] = []
    state.publishConversationText = { owner, text, _, peers in
      let owner = try XCTUnwrap(owner)
      targets.append(owner.id)
      XCTAssertEqual(text, "Frozen group")
      XCTAssertEqual(peers.map(\.id), [agents[1].id])
      XCTAssertFalse(peers.contains { $0.id == successor.id })
      self.apply([agents[0], successor], to: state)
      return .empty
    }
    await state.sendConversationText(agents[0])
    XCTAssertEqual(
      targets, [agents[0].id], "Retirement during an await cancels the queued old owner")
    XCTAssertFalse(state.hasSynchronizedDraft(successor.id))
    XCTAssertEqual(state.conversationDraft(for: agents[1].id), "Frozen group")
    XCTAssertEqual(state.conversationDraft(for: successor.id), "")
  }

  func testChannelReuseDoesNotJoinSuccessorAndRetiredDraftIsPreserved() throws {
    let (state, agents) = try fixture()
    for target in agents.dropFirst() {
      XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: target.id))
    }
    append("Old shared text", to: agents[0].id, state: state)
    let successor = try conversation(channel: agents[1].channel, suffix: "replacement")
    apply([agents[0], successor, agents[2]], to: state)
    XCTAssertFalse(state.hasSynchronizedDraft(agents[1].id))
    XCTAssertFalse(state.hasSynchronizedDraft(successor.id))
    append(" next", to: agents[0].id, state: state)
    XCTAssertEqual(state.conversationDraft(for: agents[2].id), "Old shared text next")
    XCTAssertEqual(state.conversationDraft(for: agents[1].id), "Old shared text")
    XCTAssertEqual(state.conversationDraft(for: successor.id), "")
  }

  func testLinkedPasteRemainsManualInsteadOfBeingStagedOnLiveCapture() throws {
    let (state, agents) = try fixture(count: 2)
    XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: agents[1].id))
    XCTAssertFalse(state.stageConversationAttachments(["/fixture/file"], in: agents[0]))
    XCTAssertTrue(state.captureAttachmentDrafts.isEmpty)
    XCTAssertTrue(state.pendingCaptureAttachmentSends.isEmpty)
  }

  func testNativePasteUpdatesThreeEditorsAndStoresLongAttachmentOnce() throws {
    let (state, agents) = try fixture()
    for target in agents.dropFirst() {
      XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: target.id))
    }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let file = ConversationAttachmentPointer.configDirectory
      .appendingPathComponent("attachments/sync-\(UUID().uuidString).txt")
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: file) }
    var saves = 0
    var hosts: [NSHostingView<OverlayConversationComposer>] = []
    var windows: [NSWindow] = []
    let keyBefore = NSApp.keyWindow
    for agent in agents {
      let host = NSHostingView(
        rootView: OverlayConversationComposer(
          palette: .dark,
          draft: Binding(
            get: { state.conversationDraft(for: agent.id) },
            set: { state.setConversationDraft($0, for: agent.id) }),
          maximumEditorHeight: agent.id == agents[1].id ? 28 : nil,
          sending: false, onSubmit: { XCTFail("Editing must not publish") }, clipboard: board,
          saveFile: { data, _ in
            saves += 1
            try data.write(to: file)
            return file
          },
          draftSyncChoices: state.draftSyncChoices(for: agent),
          draftSyncNames: state.draftSyncNames(for: agent.id),
          draftSyncEnabled: state.canActivateDraftSync(for: agent.id),
          onActivateDraftSync: { state.activateDraftSync(for: agent.id) },
          onProseEdit: { state.applyConversationProseEdit($0, for: agent.id) }))
      host.sizingOptions = []
      host.frame = NSRect(x: 0, y: 0, width: 480, height: 180)
      let window = NSWindow(
        contentRect: NSRect(x: -10000, y: -10000, width: 480, height: 180),
        styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      hosts.append(host)
      windows.append(window)
      host.layoutSubtreeIfNeeded()
    }
    defer { for window in windows { window.close() } }
    let editors = try hosts.map { try XCTUnwrap(editor(in: $0)) }
    board.setString("Shared native paste", forType: .string)
    editors[0].paste(nil)
    settle(hosts)
    XCTAssertEqual(editors.map(\.string), Array(repeating: "Shared native paste", count: 3))
    board.clearContents()
    board.setString(String(repeating: "long text ", count: 600), forType: .string)
    editors[1].paste(nil)
    settle(hosts)
    XCTAssertEqual(saves, 1)
    for agent in agents {
      let paths = ConversationDraft.split(state.conversationDraft(for: agent.id)).attachments
      XCTAssertEqual(paths.count, 1)
      let attributes = try FileManager.default.attributesOfItem(atPath: XCTUnwrap(paths.first))
      let saved = try FileManager.default.attributesOfItem(atPath: file.path)
      XCTAssertEqual(attributes[.systemNumber] as? NSNumber, saved[.systemNumber] as? NSNumber)
      XCTAssertEqual(
        attributes[.systemFileNumber] as? NSNumber, saved[.systemFileNumber] as? NSNumber)
    }
    editors[2].insertText(
      "New shared text",
      replacementRange: NSRange(location: 0, length: editors[2].string.utf16.count))
    settle(hosts)
    XCTAssertEqual(editors.map(\.string), Array(repeating: "New shared text", count: 3))
    XCTAssertFalse(
      editors[0].undoManager?.canUndo ?? false, "External replacement invalidates stale local undo")
    for (agent, text) in zip(agents, ["aa", "X", "Y"]) {
      state.setConversationDraft(text, for: agent.id)
    }
    settle(hosts)
    editors[0].insertText("a", replacementRange: NSRange(location: 2, length: 0))
    settle(hosts)
    XCTAssertEqual(editors.map(\.string), ["aaa", "Xa", "Ya"])
    editors[0].insertText("a", replacementRange: NSRange(location: 1, length: 0))
    settle(hosts)
    XCTAssertEqual(
      editors.map(\.string), ["aaaa", "Xa", "Ya"],
      "A real private insertion cannot leak through repeated text")
    editors[0].insertText("a", replacementRange: NSRange(location: 4, length: 0))
    settle(hosts)
    XCTAssertEqual(editors.map(\.string), ["aaaaa", "Xaa", "Yaa"])
    let undo = try XCTUnwrap(editors[0].undoManager)
    XCTAssertTrue(undo.canUndo)
    // These direct insertText calls are one native typing undo group.
    // Its private insertion reverses only locally; both shared insertions
    // reverse in all linked composers.
    undo.undo()
    settle(hosts)
    XCTAssertEqual(editors.map(\.string), ["aa", "X", "Y"])
    XCTAssertTrue(undo.canRedo)
    undo.redo()
    settle(hosts)
    XCTAssertEqual(editors.map(\.string), ["aaaaa", "Xaa", "Yaa"])
    editors[0].setMarkedText(
      "漢", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: 1, length: 0))
    settle(hosts)
    let marked = editors[0].markedRange()
    XCTAssertNotEqual(marked.location, NSNotFound)
    editors[0].insertText("語", replacementRange: marked)
    settle(hosts)
    XCTAssertEqual(
      editors.map(\.string), ["a語aaaa", "Xaa", "Yaa"], "Private IME text remains local")
    editors[0].insertText(
      "!", replacementRange: NSRange(location: editors[0].string.utf16.count, length: 0))
    settle(hosts)
    XCTAssertEqual(editors.map(\.string), ["a語aaaa!", "Xaa!", "Yaa!"])
    XCTAssertTrue(state.pendingTextMessages.isEmpty)
    XCTAssertTrue(NSApp.keyWindow === keyBefore)
    let bitmap = try XCTUnwrap(hosts[0].bitmapImageRepForCachingDisplay(in: hosts[0].bounds))
    hosts[0].cacheDisplay(in: hosts[0].bounds, to: bitmap)
    let attachment = XCTAttachment(
      image: NSImage(cgImage: try XCTUnwrap(bitmap.cgImage), size: hosts[0].bounds.size))
    attachment.name = "Three-linked-composers"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testRosterProjectsTheOpenGroupRatherThanEveryLinkedAgent() throws {
    let (state, agents) = try fixture(count: 4)
    XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: agents[1].id))
    XCTAssertTrue(state.toggleDraftSync(from: agents[2].id, with: agents[3].id))
    state.selectConversation(agents[0].id)

    XCTAssertEqual(state.draftSyncRosterIDs(), Set(agents.prefix(2).map(\.id)))
    XCTAssertEqual(state.draftSyncOccupiedElsewhereIDs(), Set(agents.suffix(2).map(\.id)))
    let choices = state.draftSyncChoices(for: agents[0])
    XCTAssertEqual(choices.filter(\.selected).map(\.id), [agents[1].id])
    let elsewhere = try XCTUnwrap(choices.first { $0.id == agents[2].id })
    XCTAssertTrue(elsewhere.enabled, "An explicit choice may merge the two live groups")
    XCTAssertTrue(elsewhere.joinsExistingSync)
    XCTAssertTrue(try XCTUnwrap(elsewhere.note).contains(agents[3].name))

    state.selectConversation(agents[2].id)
    XCTAssertEqual(state.draftSyncRosterIDs(), Set(agents.suffix(2).map(\.id)))
    XCTAssertEqual(state.draftSyncNames(for: agents[2].id), agents.suffix(2).map(\.name))
    state.selectConversation(nil)
    XCTAssertTrue(state.draftSyncRosterIDs().isEmpty)
  }

  func testRecipientPickerExplainsSyncMergeOnceAndStaysNarrow() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Codescribe/Screens/Overlay/OverlayConversationComposer.swift")
    let source = try String(contentsOf: url, encoding: .utf8)
    let start = try XCTUnwrap(source.range(of: "private var recipientPicker: some View"))
    let end = try XCTUnwrap(
      source.range(of: "private var recipientMenuHint:", range: start.upperBound..<source.endIndex))
    let picker = String(source[start.lowerBound..<end.lowerBound])

    XCTAssertEqual(picker.components(separatedBy: "Text(verbatim: mergeNote)").count - 1, 1)
    XCTAssertTrue(picker.contains("!choice.joinsExistingSync"))
    XCTAssertTrue(picker.contains(".frame(width: 220, alignment: .leading)"))
    XCTAssertFalse(picker.contains(".fixedSize()"), "the picker must not grow to its widest row")
  }

  func testPickerRosterAndPublicationAgreeWithoutLeakingAnUnrelatedGroup() async throws {
    let (state, agents) = try fixture(count: 4)
    XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: agents[1].id))
    XCTAssertTrue(state.toggleDraftSync(from: agents[2].id, with: agents[3].id))
    state.selectConversation(agents[0].id)
    state.setConversationDraft("Private third", for: agents[2].id)
    state.setConversationDraft("Private fourth", for: agents[3].id)
    append("New shared words", to: agents[0].id, state: state)
    let expected = Set(agents.prefix(2).map(\.id))
    let selected = Set(state.draftSyncChoices(for: agents[0]).filter(\.selected).map(\.id))
      .union([agents[0].id])
    XCTAssertEqual(selected, expected)
    XCTAssertEqual(state.draftSyncRosterIDs(), expected)
    var delivered: [String] = []
    state.publishConversationText = { owner, text, _, peers in
      let owner = try XCTUnwrap(owner)
      delivered.append(owner.id)
      XCTAssertEqual(text, "New shared words")
      XCTAssertEqual(Set(peers.map(\.id)), expected.subtracting([owner.id]))
      return .empty
    }
    await state.sendConversationText(agents[0])
    XCTAssertEqual(Set(delivered), expected)
    XCTAssertEqual(delivered.count, 2)
    XCTAssertEqual(state.conversationDraft(for: agents[2].id), "Private third")
    XCTAssertEqual(state.conversationDraft(for: agents[3].id), "Private fourth")
  }

  func testStaleChannelSeatIsExcludedFromThePickerRosterAndPublication() async throws {
    let (state, agents) = try fixture(count: 3)
    for peer in agents.dropFirst() {
      XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: peer.id))
    }
    state.selectConversation(agents[0].id)
    append("Keep exact owners", to: agents[0].id, state: state)
    try staleChannelSeat(for: agents[1], in: state)
    let expected = Set([agents[0].id, agents[2].id])
    XCTAssertEqual(state.draftSyncRosterIDs(), expected)
    let stale = try XCTUnwrap(
      state.draftSyncChoices(for: agents[0]).first { $0.id == agents[1].id })
    XCTAssertFalse(stale.selected)
    XCTAssertFalse(stale.enabled)
    XCTAssertNotNil(stale.note)
    var delivered: [String] = []
    state.publishConversationText = { owner, _, _, peers in
      let owner = try XCTUnwrap(owner)
      delivered.append(owner.id)
      XCTAssertEqual(Set(peers.map(\.id)), expected.subtracting([owner.id]))
      return .empty
    }
    await state.sendConversationText(agents[0])
    XCTAssertEqual(Set(delivered), expected)
    XCTAssertEqual(state.conversationDraft(for: agents[1].id), "Keep exact owners")
  }

  func testOneRemainingOwnerDoesNotLookSyncedBeforeReconciliation() throws {
    let (state, agents) = try fixture(count: 2)
    XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: agents[1].id))
    state.selectConversation(agents[0].id)
    try staleChannelSeat(for: agents[1], in: state)
    XCTAssertTrue(state.draftSyncRosterIDs().isEmpty)
    XCTAssertTrue(state.draftSyncNames(for: agents[0].id).isEmpty)
    XCTAssertTrue(state.draftSyncChoices(for: agents[0]).allSatisfy { !$0.selected })
  }

  func testTheSameOwnerSnapshotRetainsTheExistingSync() throws {
    let (state, agents) = try fixture(count: 2)
    XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: agents[1].id))
    apply(agents, to: state)
    state.selectConversation(agents[0].id)
    XCTAssertEqual(state.draftSyncRosterIDs(), Set(agents.map(\.id)))
    XCTAssertEqual(
      state.draftSyncChoices(for: agents[0]).filter(\.selected).map(\.id), [agents[1].id])
  }

  private func staleChannelSeat(for conversation: OverlayConversation, in state: OverlayState)
    throws
  {
    let owner = try XCTUnwrap(conversation.owner)
    let stale = try XCTUnwrap(
      OverlayConversationOwner(row: [
        "provider": owner.provider, "provider_session_id": owner.providerSessionID,
        "lease_id": owner.leaseID, "channel": "7", "name": owner.name,
      ]))
    XCTAssertEqual(stale.id, owner.id, "The boundary is the channel coordinate, not a new session")
    let index = try XCTUnwrap(state.draftGroupIndex(for: conversation.id))
    let seat = try XCTUnwrap(state.conversationDraftGroups[index].participants[conversation.id])
    state.conversationDraftGroups[index].participants[conversation.id] = OverlayDraftSyncMember(
      owner: stale, proseAnchor: seat.proseAnchor, privateAttachments: seat.privateAttachments)
  }

  // MARK: Draft microphone freezes Sync membership (Roman's pre-join leak)

  private final class MicrophoneFixture: ComposerCaptureControlling, @unchecked Sendable {
    func isRecording() async -> Bool { false }
    func startComposerTurnRecording() async throws -> CsCaptureHandle {
      CsCaptureHandle(captureId: "sync-draft-capture")
    }
    func stopComposerTurnRecording(handle: CsCaptureHandle) async throws -> CsConditionalStop {
      .stopped
    }
  }

  /// Falsifier 1: while A's composer microphone is live, B cannot be linked
  /// from either side, and the Sync menu shows the choice disabled.
  func testLiveDraftMicrophoneRefusesLinkingAnotherConversation() async throws {
    let (state, agents) = try fixture(count: 2)
    state.draftCapture = OverlayDraftCapture(controller: MicrophoneFixture())
    await state.toggleDraftMicrophone(in: agents[0])
    XCTAssertTrue(state.draftCapture.hasRequest)

    XCTAssertFalse(state.toggleDraftSync(from: agents[0].id, with: agents[1].id))
    XCTAssertFalse(state.toggleDraftSync(from: agents[1].id, with: agents[0].id))
    XCTAssertFalse(state.hasSynchronizedDraft(agents[1].id))
    XCTAssertEqual(state.draftSyncChoices(for: agents[0]).map(\.enabled), [false])
  }

  /// An existing group is frozen too: no member leaves and nobody joins
  /// while the take's words are still being spoken.
  func testLiveDraftMicrophoneFreezesAnExistingGroup() async throws {
    let (state, agents) = try fixture(count: 3)
    XCTAssertTrue(state.toggleDraftSync(from: agents[0].id, with: agents[1].id))
    state.draftCapture = OverlayDraftCapture(controller: MicrophoneFixture())
    await state.toggleDraftMicrophone(in: agents[1])

    XCTAssertFalse(state.toggleDraftSync(from: agents[0].id, with: agents[2].id))
    XCTAssertFalse(state.toggleDraftSync(from: agents[0].id, with: agents[1].id))
    state.stopDraftSync(for: agents[0].id)
    XCTAssertEqual(
      Set(state.draftSyncNames(for: agents[0].id)), [agents[0].name, agents[1].name])
  }

  private func append(_ text: String, to id: String, state: OverlayState) {
    let before = ConversationDraft.split(state.conversationDraft(for: id)).text
    state.applyConversationProseEdit(
      OverlayComposerProseEdit(
        before: before, after: before + text,
        replacements: [
          .init(range: NSRange(location: before.utf16.count, length: 0), replacement: text)
        ]), for: id)
  }

  private func attachmentIdentities(_ paths: [String]) throws -> [String] {
    try paths.map { path in
      let attributes = try FileManager.default.attributesOfItem(atPath: path)
      let device = try XCTUnwrap(attributes[.systemNumber] as? NSNumber)
      let file = try XCTUnwrap(attributes[.systemFileNumber] as? NSNumber)
      return "\(device.uint64Value):\(file.uint64Value)"
    }
  }

  private func editor(in view: NSView) -> NSTextView? {
    if let text = view as? NSTextView, text.isEditable { return text }
    return view.subviews.lazy.compactMap { self.editor(in: $0) }.first
  }

  private func settle(_ hosts: [NSHostingView<OverlayConversationComposer>]) {
    RunLoop.main.run(until: Date().addingTimeInterval(0.08))
    for host in hosts { host.layoutSubtreeIfNeeded() }
  }

  private func fixture(count: Int = 3) throws -> (OverlayState, [OverlayConversation]) {
    let agents = try (1...count).map { try conversation(channel: String($0), suffix: "initial") }
    let state = OverlayState()
    apply(agents, to: state)
    return (state, agents)
  }

  private func conversation(channel: String, suffix: String) throws -> OverlayConversation {
    let owner = try XCTUnwrap(
      OverlayConversationOwner(row: [
        "provider": "codex", "provider_session_id": "sync-\(channel)-\(suffix)",
        "lease_id": String(repeating: channel, count: 32), "channel": channel,
        "name": "Agent \(channel)",
      ]))
    return OverlayConversation(
      id: owner.id, channel: channel, name: owner.name, owner: owner, messages: [])
  }

  private func apply(_ agents: [OverlayConversation], to state: OverlayState) {
    state.applyChannelRoster(
      agents.map { agent in
        .init(
          channel: agent.channel, audience: agent.name, provider: "codex",
          providerSessionId: agent.owner?.providerSessionID ?? "", open: false, loud: false,
          autosealDeadlineUnixMs: nil, followerAlive: true, unreadSinceUnixMs: nil)
      })
    state.applyConversationSnapshot(.init(deliveries: [], conversations: agents))
  }
}

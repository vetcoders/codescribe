import AppKit
import Observation
import SwiftUI
import XCTest
import os

@testable import Codescribe

// Executed by `make test-swift`. The marker-rebase assertions below run for
// real; see CodescribeTests/README.md.

@MainActor
private final class OverlayStateTestEngine: DictationEngine {
  struct RevisionRequest: Equatable {
    let sessionId: String
    let sourceRevision: UInt64
    let renderedText: String
  }

  struct FormatterRequest: Equatable {
    let sessionId: String
    let sourceRevision: UInt64
    var level: FormattingPolicyOption? = nil
  }

  var startedRecordingCount = 0
  var pastedText: String?
  var onStopRecording: (() -> Void)?
  var pasteCallCount = 0
  var pasteOutcome: CsPasteOutcome = .pasteRequested
  var pasteFrontmostAppNameValue: String?
  var deferredText: String?
  var deferOutcome: CsPasteOutcome = .deferredInsertArmed
  var deferredInsertShortcutValue: String? = "⌘⌥V"
  var deferredInsertFailureValue: String?
  var copiedTaggedText: String?
  var onCopyTagged: (() -> Void)?
  var copyTaggedHandler: (() async throws -> Void)?
  var pasteHandler: (() async throws -> Void)?
  var onPaste: (() -> Void)?
  var onDefer: (() -> Void)?
  var pasteTargetAppNameValue: String?
  var onPasteTargetRead: (() -> Void)?
  var persistedPolicy = OverlayPolicySnapshot(autoFormatLevel: .correction)
  var pinEnabled = false
  var pinWrites: [Bool] = []
  func overlayKeepVisibleBetweenTakes() -> Bool { pinEnabled }
  func setOverlayKeepVisibleBetweenTakes(_ enabled: Bool) -> Bool {
    pinEnabled = enabled
    pinWrites.append(enabled)
    return true
  }
  var autoFoldSeconds: UInt32 = 10
  func overlayAutoFoldSeconds() -> UInt32 { autoFoldSeconds }
  func setOverlayAutoFoldSeconds(_ seconds: UInt32) -> Bool {
    guard [UInt32(0), 5, 10, 30, 60].contains(seconds) else { return false }
    autoFoldSeconds = seconds
    return true
  }
  var policyReadCount = 0
  var sentAssistiveTexts: [String] = []
  var assistiveSendResult = true
  var onAssistiveSend: (() -> Void)?
  var assistiveSendHandler: (() async throws -> Bool)?
  var revisionRequests: [RevisionRequest] = []
  var onRevision: (() -> Void)?
  var retranscribeCommitHandler: ((String, UInt64, String) async throws -> CsUserRevisionResult)?
  var formatterRequests: [FormatterRequest] = []
  var formatterRenderedText = "Tekst sformatowany."
  var formatterShouldFail = false
  var onFormatter: (() -> Void)?
  var historyEntries: [CsDocumentHistoryEntry] = []
  var onHistoryRead: (() -> Void)?
  var historyCursor: UInt64?
  var historySourceRevision: UInt64?
  var formatterArchiveRefusal: CsArchiveRefusal?
  var onRestore: (() -> Void)?
  var restoredSelections: [UInt64] = []
  var rosterSnapshot: [CsChannelRosterState] = []
  var rosterSnapshotHandler: (() async -> [CsChannelRosterState])?
  var toggledDigits: [UInt8] = []
  var toggleFailure: Error?
  var toggleHandler: (() async throws -> Void)?
  struct WordClipRequest: Equatable {
    let sessionId: String
    let captureEpoch: UInt64
    let sampleStart: UInt64
    let sampleEnd: UInt64
    let padMs: UInt32
  }
  struct TeachRequest: Equatable {
    let variant: String
    let canonical: String
    let kind: String
  }
  var wordClipRequests: [WordClipRequest] = []
  var wordClipPath: String?
  var teachRequests: [TeachRequest] = []
  var teachAcknowledgement = "Saved as evidence — 1/3 manual confirmations"

  func wordAudioClip(
    sessionId: String, captureEpoch: UInt64, sampleStart: UInt64, sampleEnd: UInt64,
    padMs: UInt32
  ) throws -> String {
    wordClipRequests.append(
      WordClipRequest(
        sessionId: sessionId, captureEpoch: captureEpoch, sampleStart: sampleStart,
        sampleEnd: sampleEnd, padMs: padMs))
    guard let wordClipPath else {
      throw NSError(domain: "OverlayStateTestWordClip", code: 1)
    }
    return wordClipPath
  }
  func teachSpan(variant: String, canonical: String, kind: String) throws
    -> CsQualityCommitResult
  {
    teachRequests.append(TeachRequest(variant: variant, canonical: canonical, kind: kind))
    return CsQualityCommitResult(
      pairsLearned: 0, evidenceOnly: true, acknowledgement: teachAcknowledgement,
      teachSeen: 1, teachRequired: 3)
  }

  func channelRosterSnapshot() async -> [CsChannelRosterState] {
    if let rosterSnapshotHandler { return await rosterSnapshotHandler() }
    return rosterSnapshot
  }
  func toggleAgentChannel(digit: UInt8) async throws {
    toggledDigits.append(digit)
    if let toggleHandler { try await toggleHandler() }
    if let toggleFailure { throw toggleFailure }
  }

  func setListener(_ listener: CsTranscriptionListener) {}
  func startsInAssistiveMode() -> Bool { false }
  func startRecording(assistive: Bool, language: CsLanguage?) async throws {
    startedRecordingCount += 1
  }
  func stopRecording() async throws -> String {
    onStopRecording?()
    return ""
  }
  func commitUserRevision(
    sessionId: String, sourceRevision: UInt64, renderedText: String
  ) async throws -> CsUserRevisionResult {
    revisionRequests.append(
      RevisionRequest(
        sessionId: sessionId,
        sourceRevision: sourceRevision,
        renderedText: renderedText
      )
    )
    appendHistory(renderedText, source: sourceRevision, provenance: "retranscribe")
    onRevision?()
    return CsUserRevisionResult(
      sessionId: sessionId,
      sourceRevision: sourceRevision,
      revision: sourceRevision + 1,
      renderedText: renderedText,
      provenanceReceipt: "user-edit-test-\(sourceRevision + 1)"
    )
  }
  func commitRetranscribeRevision(
    sessionId: String, sourceRevision: UInt64, renderedText: String
  ) async throws -> CsUserRevisionResult {
    if let retranscribeCommitHandler {
      return try await retranscribeCommitHandler(sessionId, sourceRevision, renderedText)
    }
    return try await commitUserRevision(
      sessionId: sessionId, sourceRevision: sourceRevision, renderedText: renderedText)
  }

  func commitFormatterRevision(
    sessionId: String, sourceRevision: UInt64, level: FormattingPolicyOption?
  ) async throws -> CsUserRevisionResult {
    formatterRequests.append(
      FormatterRequest(sessionId: sessionId, sourceRevision: sourceRevision, level: level)
    )
    onFormatter?()
    if formatterShouldFail {
      throw NSError(
        domain: "OverlayStateTestFormatter", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "gateway unavailable"])
    }
    return CsUserRevisionResult(
      sessionId: sessionId,
      sourceRevision: sourceRevision,
      revision: sourceRevision + 1,
      renderedText: formatterRenderedText,
      provenanceReceipt: "formatter-test-\(sourceRevision + 1)",
      archiveRefusal: formatterArchiveRefusal
    )
  }
  func documentVersions(sessionId _: String) async throws -> CsDocumentVersions {
    onHistoryRead?()
    return CsDocumentVersions(
      sourceRevision: historySourceRevision ?? historyEntries.last?.revision ?? 0,
      cursor: historyCursor ?? UInt64(max(0, historyEntries.count - 1)),
      versions: historyEntries.enumerated().map { index, entry in
        CsDocumentVersion(
          step: UInt64(index), provenance: entry.provenance, detail: nil,
          renderedText: entry.renderedText, emittedAt: entry.emittedAt,
          receiptId: "version-\(entry.revision)")
      })
  }
  func appendHistory(_ text: String, source: UInt64, provenance: String) {
    guard !historyEntries.isEmpty else { return }
    let cursor = Int(historyCursor ?? UInt64(historyEntries.count - 1))
    historyEntries = Array(historyEntries.prefix(cursor + 1))
    historyEntries.append(
      CsDocumentHistoryEntry(
        revision: source + 1, renderedText: text,
        provenance: provenance, emittedAt: "2026-10-10T00:00:00Z"))
    historyCursor = UInt64(historyEntries.count - 1)
    historySourceRevision = source + 1
  }
  func navigateDocumentVersion(
    sessionId: String, sourceRevision: UInt64, step: UInt64
  ) async throws -> CsUserRevisionResult {
    restoredSelections.append(step)
    historyCursor = step
    historySourceRevision = sourceRevision + 1
    onRestore?()
    return CsUserRevisionResult(
      sessionId: sessionId, sourceRevision: sourceRevision, revision: sourceRevision + 1,
      renderedText: historyEntries[Int(step)].renderedText,
      provenanceReceipt: "navigation-test-\(sourceRevision + 1)")
  }
  func isRecording() async -> Bool { false }
  func initModel() async throws {}
  func isModelLoaded() -> Bool { true }
  func currentOverlayPolicy() -> OverlayPolicySnapshot? {
    policyReadCount += 1
    return persistedPolicy
  }
  func pasteText(text: String) async throws -> CsPasteResult {
    pastedText = text
    pasteCallCount += 1
    onPaste?()
    if let pasteHandler { try await pasteHandler() }
    return CsPasteResult(
      outcome: pasteOutcome,
      targetAppName: pasteTargetAppNameValue,
      frontmostAppName: pasteFrontmostAppNameValue,
      deferredInsertShortcut: deferredInsertShortcutValue,
      deferredInsertFailure: deferredInsertFailureValue
    )
  }
  func deferText(text: String) async throws -> CsPasteResult {
    deferredText = text
    onDefer?()
    return CsPasteResult(
      outcome: deferOutcome,
      targetAppName: pasteTargetAppNameValue,
      frontmostAppName: "Codescribe",
      deferredInsertShortcut: deferredInsertShortcutValue,
      deferredInsertFailure: deferredInsertFailureValue
    )
  }
  func copyTaggedTranscript(text: String) async throws {
    copiedTaggedText = text
    onCopyTagged?()
    if let copyTaggedHandler { try await copyTaggedHandler() }
  }
  func pasteTargetAppName() async -> String? {
    onPasteTargetRead?()
    return pasteTargetAppNameValue
  }
  func sendAssistiveTranscript(text: String) async throws -> Bool {
    sentAssistiveTexts.append(text)
    onAssistiveSend?()
    if let assistiveSendHandler { return try await assistiveSendHandler() }
    return assistiveSendResult
  }
  var lastSessionAudioPathValue: String?
  var requestedAudioSessionIds: [String] = []
  var audioPathsBySession: [String: String] = [:]
  var transcriptionText = ""
  var transcribedPaths: [String] = []
  var transcriptionHandler: ((String) async throws -> CsTranscription)?
  func lastSessionAudioPath() -> String? { lastSessionAudioPathValue }
  func sessionAudioPath(sessionId: String) -> String? {
    requestedAudioSessionIds.append(sessionId)
    return audioPathsBySession[sessionId] ?? lastSessionAudioPathValue
  }
  func transcribeFile(path: String) async throws -> CsTranscription {
    transcribedPaths.append(path)
    if let transcriptionHandler { return try await transcriptionHandler(path) }
    return CsTranscription(text: transcriptionText, language: "pl")
  }
  struct ArchivedFormatRequest: Equatable {
    let archivePath: String
    let sourceRevision: UInt64
    let level: FormattingPolicyOption?
  }
  var archivedFormatRequests: [ArchivedFormatRequest] = []
  var archivedFormatHandler: ((ArchivedFormatRequest) async throws -> CsArchivedFormat)?
  func formatArchivedTranscript(
    archivePath: String, sourceRevision: UInt64, level: FormattingPolicyOption?
  ) async throws -> CsArchivedFormat {
    let request = ArchivedFormatRequest(
      archivePath: archivePath, sourceRevision: sourceRevision, level: level)
    archivedFormatRequests.append(request)
    let result: CsArchivedFormat
    if let archivedFormatHandler {
      result = try await archivedFormatHandler(request)
    } else {
      result = CsArchivedFormat(
        outcome: .applied,
        document: archiveDocument(
          path: archivePath, revision: sourceRevision + 1, text: "Sformatowane archiwum.",
          provenance: "formatter", undo: sourceRevision))
    }
    if let document = result.document { rememberArchive(document) }
    return result
  }
  struct ArchiveCommitRequest: Equatable {
    let path: String
    let sourceRevision: UInt64
    let text: String
    let kind: CsArchiveRevisionKind
    let detail: String?
  }
  var archiveCommitRequests: [ArchiveCommitRequest] = []
  var archiveCommitHandler: ((ArchiveCommitRequest) async throws -> CsArchivedDocument)?
  var archivedDocuments: [String: CsArchivedDocument] = [:]
  var archivedVersions: [String: [UInt64: String]] = [:]
  var archiveRestoreRequests: [(String, UInt64, UInt64)] = []
  var sentArchivedTexts: [String] = []
  var archivedSendHandler: (() async throws -> Bool)?
  func archiveDocument(
    path: String, revision: UInt64, text: String, provenance: String, undo: UInt64? = nil
  ) -> CsArchivedDocument {
    let prior = archivedDocuments[path]
    var versions =
      prior?.versions ?? CsArchivedDocument.unrevised(path: path, text: "tekst A").versions
    if revision > (prior?.revision ?? 0) {
      versions = Array(versions.prefix(Int(prior?.cursor ?? 0) + 1))
      versions.append(
        CsDocumentVersion(
          step: UInt64(versions.count), provenance: provenance,
          detail: nil, renderedText: text, emittedAt: "2026-10-10T00:00:00Z",
          receiptId: "archive-test-\(revision)"))
    }
    return CsArchivedDocument(
      path: path, originalText: prior?.originalText ?? "tekst A",
      revision: revision, renderedText: text, provenance: provenance,
      receiptId: "archive-test-\(revision)", versions: versions, cursor: UInt64(versions.count - 1))
  }
  func rememberArchive(_ document: CsArchivedDocument) {
    archivedDocuments[document.path] = document
    archivedVersions[document.path, default: [:]][0] = document.originalText
    archivedVersions[document.path, default: [:]][document.revision] = document.renderedText
  }
  func commitArchivedRevision(
    archivePath: String, sourceRevision: UInt64, renderedText: String, kind: CsArchiveRevisionKind,
    detail: String?
  ) async throws -> CsArchivedDocument {
    let request = ArchiveCommitRequest(
      path: archivePath, sourceRevision: sourceRevision, text: renderedText, kind: kind,
      detail: detail)
    archiveCommitRequests.append(request)
    let document: CsArchivedDocument
    if let archiveCommitHandler {
      document = try await archiveCommitHandler(request)
    } else {
      document = archiveDocument(
        path: archivePath, revision: sourceRevision + 1, text: renderedText,
        provenance: kind == .retranscribe ? "retranscribe" : "user-edit",
        undo: kind == .retranscribe ? sourceRevision : nil)
    }
    rememberArchive(document)
    return document
  }
  func navigateArchivedVersion(archivePath: String, sourceRevision: UInt64, step: UInt64)
    async throws -> CsArchivedDocument
  {
    archiveRestoreRequests.append((archivePath, sourceRevision, step))
    let prior = archivedDocuments[archivePath] ?? .unrevised(path: archivePath, text: "tekst A")
    let selected = prior.versions[Int(step)]
    let document = CsArchivedDocument(
      path: archivePath, originalText: prior.originalText, revision: sourceRevision + 1,
      renderedText: selected.renderedText, provenance: selected.provenance,
      receiptId: "archive-navigation-\(sourceRevision + 1)", versions: prior.versions, cursor: step)
    rememberArchive(document)
    return document
  }
  func sendArchivedTranscript(text: String) async throws -> Bool {
    sentArchivedTexts.append(text)
    if let archivedSendHandler { return try await archivedSendHandler() }
    return true
  }
  var cloudConfigured = false
  func cloudRetranscribeConfigured() -> Bool { cloudConfigured }
}

private final class OverlayStateTestClock {
  var now: TimeInterval = 0
}

@MainActor
final class OverlayStateTests: XCTestCase {
  private final class DraftCaptureFixture: ComposerCaptureControlling, @unchecked Sendable {
    var recording = false
    var startFails = false
    var starts = 0
    var stops: [String] = []
    var outcome: CsConditionalStop = .stopped
    var onStart: (@MainActor @Sendable () async -> Void)?
    func isRecording() async -> Bool { recording }
    func startComposerTurnRecording() async throws -> CsCaptureHandle {
      starts += 1
      await onStart?()
      if startFails { throw CocoaError(.fileReadUnknown) }
      return CsCaptureHandle(captureId: "draft-capture")
    }
    func stopComposerTurnRecording(handle: CsCaptureHandle) async throws -> CsConditionalStop {
      stops.append(handle.captureId)
      return outcome
    }
  }

  /// Maciej, 2026-10-22: the bus field's microphone "raced". A click landing
  /// in the previous take's teardown window used to vanish silently; the
  /// capture now waits out a short grace and starts.
  func testDraftMicrophoneClickSurvivesThePreviousTakesTeardown() async throws {
    let surface = DraftCaptureFixture()
    surface.recording = true
    let capture = OverlayDraftCapture(controller: surface)
    Task {
      try? await Task.sleep(nanoseconds: 120_000_000)
      surface.recording = false
    }
    await capture.toggle(conversationID: "bus-draft", busy: false)
    XCTAssertEqual(surface.starts, 1, "the click waits out the teardown instead of dying")
    XCTAssertTrue(capture.hasRequest)
    XCTAssertNil(capture.error)
  }

  /// A controller that stays busy past the grace answers with words, not a
  /// silently dead button; an explicitly busy toggle does the same.
  func testDraftMicrophoneSaysWhyWhenTheControllerStaysBusy() async throws {
    let surface = DraftCaptureFixture()
    surface.recording = true
    let capture = OverlayDraftCapture(controller: surface)
    await capture.toggle(conversationID: "bus-draft", busy: false)
    XCTAssertEqual(surface.starts, 0)
    XCTAssertFalse(capture.hasRequest)
    XCTAssertNotNil(capture.error)
    XCTAssertEqual(capture.errorConversationID, "bus-draft")

    let idle = DraftCaptureFixture()
    let refused = OverlayDraftCapture(controller: idle)
    await refused.toggle(conversationID: "bus-draft", busy: true)
    XCTAssertEqual(idle.starts, 0)
    XCTAssertNotNil(refused.error, "busy is a message, never silence")
  }

  /// Roman's pre-join leak: A's take ends before its document arrives, B is
  /// linked in that window, and the late document must stay A's alone.
  func testDraftMicrophoneNeverDeliversPreJoinSpeechToALateSyncMember() async throws {
    let (state, a, b) = try syncedDraftPair()
    let surface = DraftCaptureFixture()
    surface.outcome = .noLiveCapture
    state.draftCapture = OverlayDraftCapture(controller: surface)
    state.setConversationDraft("Mine", for: a.id)

    await state.toggleDraftMicrophone(in: a)
    XCTAssertFalse(state.toggleDraftSync(from: a.id, with: b.id), "no join while A speaks")
    await state.toggleDraftMicrophone(in: a)
    XCTAssertFalse(state.draftCapture.hasRequest, "the take ended; its document is late")
    XCTAssertTrue(state.toggleDraftSync(from: a.id, with: b.id))

    projectText(
      "Prywatne zdanie", to: state, terminal: true, delivery: .composerPending,
      sessionId: "draft-capture", reducerAction: "session_ended")
    XCTAssertEqual(
      ConversationDraft.split(state.conversationDraft(for: a.id)).text,
      "Mine\nPrywatne zdanie")
    XCTAssertEqual(state.conversationDraft(for: b.id), "", "B joined after the words")

    // Sync itself survives: typing after the private words is shared.
    let before = ConversationDraft.split(state.conversationDraft(for: a.id)).text
    state.applyConversationProseEdit(
      OverlayComposerProseEdit(
        before: before, after: before + " razem",
        replacements: [
          .init(range: NSRange(location: before.utf16.count, length: 0), replacement: " razem")
        ]), for: a.id)
    XCTAssertEqual(state.conversationDraft(for: b.id), " razem")
  }

  /// Members linked before the take started still receive its words.
  func testDraftMicrophoneDeliversToMembersLinkedBeforeTheTake() async throws {
    let (state, a, b) = try syncedDraftPair()
    state.draftCapture = OverlayDraftCapture(controller: DraftCaptureFixture())
    XCTAssertTrue(state.toggleDraftSync(from: a.id, with: b.id))

    await state.toggleDraftMicrophone(in: a)
    projectText(
      "Wspólne zdanie", to: state, terminal: true, delivery: .composerPending,
      sessionId: "draft-capture", reducerAction: "session_ended")
    XCTAssertEqual(state.conversationDraft(for: a.id), "Wspólne zdanie")
    XCTAssertEqual(state.conversationDraft(for: b.id), "Wspólne zdanie")
  }

  private func syncedDraftPair() throws -> (OverlayState, OverlayConversation, OverlayConversation)
  {
    let state = OverlayState()
    let a = try navigationConversation(channel: "2", session: "sync-a", lease: "a")
    let b = try navigationConversation(channel: "3", session: "sync-b", lease: "b")
    state.applyChannelRoster([
      navigationRoster(channel: "2", session: "sync-a", open: false),
      navigationRoster(channel: "3", session: "sync-b", open: false),
    ])
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [a, b]))
    XCTAssertEqual(Set(state.draftSyncConversations.map(\.id)), [a.id, b.id])
    return (state, a, b)
  }

  func testDraftMicrophoneDeliversToItsOriginAfterNavigationWithoutSending() async throws {
    let state = OverlayState()
    let surface = DraftCaptureFixture()
    state.draftCapture = OverlayDraftCapture(controller: surface)
    let origin = try navigationConversation()
    let other = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [origin, other]))
    state.openConversation(for: origin.owner!)
    let file = ConversationAttachmentPointer.configDirectory.appendingPathComponent(
      "assets/fixture.png")
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([1]).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let attachment = file.resolvingSymlinksInPath().path
    state.conversationDrafts[origin.id] = ConversationDraft.compose(
      text: "Edited", attachments: [attachment])
    state.conversationDrafts[other.id] = "Other draft"
    var sends = 0
    state.publishConversationText = { _, _, _, _ in
      sends += 1
      return .empty
    }
    await state.toggleDraftMicrophone(in: origin)
    state.openConversation(for: other.owner!)
    projectText(
      "Dictated", to: state, terminal: true, delivery: .composerPending,
      sessionId: "draft-capture", reducerAction: "session_ended")
    projectText(
      "Dictated", to: state, terminal: true, delivery: .composerPending,
      sessionId: "draft-capture", reducerAction: "session_ended")
    let parts = ConversationDraft.split(state.conversationDrafts[origin.id]!)
    XCTAssertEqual(parts.text, "Edited\nDictated")
    XCTAssertEqual(parts.attachments, [attachment])
    XCTAssertEqual(state.conversationDrafts[other.id], "Other draft")
    XCTAssertFalse(state.draftCapture.hasRequest)
    XCTAssertEqual(sends, 0)
    XCTAssertEqual(state.selectedConversation?.id, other.id)
  }

  /// Maciej, 2026-10-23: the composer microphone closed the Agent view it was
  /// dictating into. The take-start form must not fold a draft's conversation.
  func testComposerMicrophoneTakeKeepsItsConversationExpanded() async throws {
    let state = OverlayState()
    let engine = OverlayChromePolicyEngine()
    engine.expanded = false
    state.engine = engine
    state.attach()
    let surface = DraftCaptureFixture()
    state.draftCapture = OverlayDraftCapture(controller: surface)
    let origin = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [origin]))
    state.openConversation(for: origin.owner!)
    state.setPresentationMode(.expanded)
    await state.toggleDraftMicrophone(in: origin)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    XCTAssertEqual(state.presentationMode, .expanded)
    XCTAssertEqual(state.selectedConversation?.id, origin.id)
    XCTAssertTrue(state.draftCapture.hasRequest)
    XCTAssertFalse(state.draftMicrophoneBusy(in: origin), "its own Stop stays reachable")
  }

  /// Maciej, 2026-10-23 (take 0250cc19, ElevenLabs): the composer microphone
  /// "zamyka mi widok agenta". With expand-by-default off, take 89e47c0e folded
  /// the expanded Agents canvas to the strip at its start, and the composer
  /// the words were going to left the screen. A composer take keeps the
  /// conversation and its form; an ordinary take still folds
  /// (`testTakeStartHonorsOptOutAfterLocalExpansion`).
  func testComposerTakeStartKeepsTheExpandedConversationOnScreen() async throws {
    let engine = OverlayChromePolicyEngine()
    engine.expanded = false
    let state = OverlayState()
    state.engine = engine
    state.attach()
    let surface = DraftCaptureFixture()
    state.draftCapture = OverlayDraftCapture(controller: surface)
    let origin = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [origin]))
    state.openConversation(for: origin.owner!)
    state.setPresentationMode(.expanded)
    var modes: [OverlayPresentationMode] = []
    state.onPresentationModeChanged = { modes.append($0) }
    surface.onStart = { [weak state] in
      state?.handleRecordingPreparing()
      state?.handleRecordingStarted()
    }
    await state.toggleDraftMicrophone(in: origin)
    XCTAssertTrue(state.draftCapture.hasRequest)
    XCTAssertTrue(state.recording)
    XCTAssertEqual(state.presentationMode, .expanded)
    XCTAssertTrue(modes.isEmpty, "a composer take never morphs the overlay")
    XCTAssertEqual(state.selectedConversation?.id, origin.id)
    XCTAssertTrue(engine.expansionWrites.isEmpty)
    state.finishControllerRecording()
  }

  /// Take 2a350ca4 (2026-10-23 09:36): a composer take started beside a mini
  /// overlay grew it to the strip. The card owns that take; mini stays mini.
  func testComposerTakeStartLeavesAMiniOverlayAlone() async throws {
    let engine = OverlayChromePolicyEngine()
    engine.expanded = false
    let state = OverlayState()
    state.engine = engine
    state.attach()
    XCTAssertEqual(state.presentationMode, .mini)
    let surface = DraftCaptureFixture()
    state.draftCapture = OverlayDraftCapture(controller: surface)
    let origin = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [origin]))
    surface.onStart = { [weak state] in
      state?.handleRecordingPreparing()
      state?.handleRecordingStarted()
    }
    await state.toggleDraftMicrophone(in: origin)
    XCTAssertTrue(state.draftCapture.hasRequest)
    XCTAssertEqual(state.presentationMode, .mini)
    state.finishControllerRecording()
  }

  func testDraftTerminalBeforeStartReplyJoinsOnlyAdmittedCapture() async throws {
    let state = OverlayState()
    let surface = DraftCaptureFixture()
    state.draftCapture = OverlayDraftCapture(controller: surface)
    let origin = try navigationConversation()
    surface.onStart = { [weak self, weak state] in
      guard let self, let state else { return }
      self.projectText(
        "Foreign recovery", to: state, terminal: true, delivery: .composerPending,
        sessionId: "foreign-capture", reducerAction: "session_ended")
      self.projectText(
        "Early owned words", to: state, terminal: true, delivery: .composerPending,
        sessionId: "draft-capture", reducerAction: "session_ended")
      XCTAssertNil(state.conversationDrafts[origin.id])
    }
    await state.toggleDraftMicrophone(in: origin)
    XCTAssertEqual(state.conversationDrafts[origin.id], "Early owned words")
    XCTAssertEqual(state.retainedComposerDelivery, "Foreign recovery")
    XCTAssertFalse(state.draftCapture.hasRequest)
  }

  func testDraftCaptureRefusesBusyAndStopsOnlyItsOwnHandleUntilTerminal() async {
    let surface = DraftCaptureFixture()
    let capture = OverlayDraftCapture(controller: surface)
    await capture.toggle(conversationID: "A", busy: true)
    XCTAssertEqual(surface.starts, 0)
    surface.recording = true
    await capture.toggle(conversationID: "A", busy: false)
    XCTAssertEqual(surface.starts, 0)
    surface.recording = false
    await capture.toggle(conversationID: "A", busy: false)
    await capture.toggle(conversationID: "B", busy: true)
    XCTAssertTrue(surface.stops.isEmpty)
    surface.outcome = .pending
    await capture.toggle(conversationID: "A", busy: true)
    XCTAssertEqual(surface.stops, ["draft-capture"])
    capture.ended(sessionID: "foreign-capture")
    XCTAssertTrue(capture.hasRequest)
    capture.ended(sessionID: "draft-capture")
    XCTAssertFalse(capture.hasRequest)
    XCTAssertEqual(capture.destination(for: "draft-capture"), "A")
  }

  func testEmptyDraftCaptureTerminalStillReleasesLease() async throws {
    let state = OverlayState()
    let surface = DraftCaptureFixture()
    state.draftCapture = OverlayDraftCapture(controller: surface)
    let origin = try navigationConversation()
    await state.toggleDraftMicrophone(in: origin)
    projectText(
      "", to: state, terminal: true, delivery: .composerPending,
      sessionId: "draft-capture", reducerAction: "session_ended")
    XCTAssertFalse(state.draftCapture.hasRequest)
    XCTAssertNil(state.conversationDrafts[origin.id])
  }

  func testDraftFailureAndNoLiveOwnerKeepLateTextAddressedAndExposeError() async throws {
    let state = OverlayState()
    let surface = DraftCaptureFixture()
    state.draftCapture = OverlayDraftCapture(controller: surface)
    let origin = try navigationConversation()
    await state.toggleDraftMicrophone(in: origin)
    surface.outcome = .noLiveCapture
    await state.draftCapture.failed(sessionID: "draft-capture", message: "Interrupted")
    XCTAssertFalse(state.draftCapture.hasRequest)
    XCTAssertNotNil(state.draftCapture.error)
    XCTAssertEqual(state.draftCapture.errorConversationID, origin.id)
    projectText(
      "Late retained text", to: state, terminal: true, delivery: .composerPending,
      sessionId: "draft-capture", reducerAction: "session_ended")
    XCTAssertEqual(state.conversationDrafts[origin.id], "Late retained text")
    XCTAssertNil(state.draftCapture.error)
    XCTAssertNil(state.draftCapture.errorConversationID)
    XCTAssertEqual(surface.stops, ["draft-capture"])
  }

  func testReplyPublicationFreezesReferenceAndPreservesNewerSelectionAndDraft() async throws {
    let state = OverlayState()
    let origin = try navigationConversation()
    state.applyChannelRoster([navigationRoster()])
    state.applyConversationSnapshot(
      OverlayChannelDeliverySnapshot(deliveries: [], conversations: [origin]))
    let first = try XCTUnwrap(
      OverlayUserReplyReference(row: ["message_id": "parent-A", "author": "Lena", "text": "First"]))
    let newer = try XCTUnwrap(
      OverlayUserReplyReference(row: ["message_id": "parent-B", "author": "Astra", "text": "Next"]))
    state.conversationDrafts[origin.id] = "Initial"
    state.conversationReplies[origin.id] = first
    state.publishConversationText = { owner, text, reference, _ in
      XCTAssertEqual(owner, origin.owner)
      XCTAssertEqual(text, "Initial")
      XCTAssertEqual(reference, first)
      state.conversationDrafts[origin.id] = "Newer draft"
      state.conversationReplies[origin.id] = newer
      return .empty
    }
    await state.sendConversationText(origin)
    XCTAssertEqual(state.conversationDrafts[origin.id], "Newer draft")
    XCTAssertEqual(state.conversationReplies[origin.id], newer)
    state.publishConversationText = { _, _, reference, _ in
      XCTAssertEqual(reference, newer)
      return .empty
    }
    await state.sendConversationText(origin)
    XCTAssertEqual(state.conversationDrafts[origin.id], "")
    XCTAssertNil(state.conversationReplies[origin.id])
  }

  private func navigationConversation(
    channel: String = "2", session: String = "lena-session", lease: String = "a"
  ) throws -> OverlayConversation {
    let owner = try XCTUnwrap(
      OverlayConversationOwner(row: [
        "provider": "codex", "provider_session_id": session,
        "lease_id": String(repeating: lease, count: 32), "channel": channel, "name": "Lena",
      ]))
    return OverlayConversation(
      id: owner.id, channel: channel, name: owner.name,
      owner: owner, messages: [])
  }

  private func navigationRoster(
    channel: String = "2", session: String = "lena-session", open: Bool = true
  ) -> CsChannelRosterState {
    .init(
      channel: channel, audience: "Lena", provider: "codex", providerSessionId: session,
      open: open, loud: open, autosealDeadlineUnixMs: nil, followerAlive: true,
      unreadSinceUnixMs: nil)
  }

  private func replyFocusConversation(
    _ conversation: OverlayConversation, id: String = "reply:admission-1",
    text: String = "Odpowiedź", owner: OverlayConversationOwner? = nil,
    playback: OverlayReplyPlayback? = nil, sourceChannel: String? = nil
  ) -> OverlayConversation {
    var message = OverlayConversationMessage(
      id: id, kind: .reply, text: text, order: 1, emittedAt: "2026-10-05T18:50:00Z",
      owner: owner ?? conversation.owner, recipients: [], deliveryID: nil,
      replyTo: nil, unsolicited: true, playback: playback, busPath: "/fixture/owned-bus")
    message.sourceChannel = sourceChannel
    return OverlayConversation(
      id: conversation.id, channel: conversation.channel, name: conversation.name,
      owner: conversation.owner, messages: [message])
  }

  func testColdDrawerDoesNotClaimDisconnectionBeforeControllerRoster() {
    let state = OverlayState()
    XCTAssertFalse(
      DictationOverlayView(state: state).channelStatusView.showsConnectionHint,
      "No controller snapshot has arrived; a cold drawer cannot assert disconnection")
  }

  func testDrawerWaitsForAuthoritativeRosterBeforeOfferingConnectionHint() {
    let state = OverlayState()
    func drawer() -> OverlayChannelStatusView {
      DictationOverlayView(state: state).channelStatusView
    }
    XCTAssertFalse(state.hasLoadedChannelRoster)
    XCTAssertTrue(drawer().showsRosterLoading)
    XCTAssertFalse(drawer().showsConnectionHint)
    state.applyChannelRoster([])
    state.applyConversationSnapshot(
      .init(
        deliveries: [],
        conversations: [
          OverlayConversation(id: "0", channel: "0", name: "All", owner: nil, messages: [])
        ]))
    XCTAssertTrue(drawer().showsRosterLoading, "History cannot establish controller readiness")
    XCTAssertFalse(drawer().showsConnectionHint)

    let broadcast = navigationRoster(channel: "0", open: false)
    state.applyChannelRoster([broadcast])
    XCTAssertTrue(state.hasLoadedChannelRoster)
    XCTAssertFalse(drawer().showsRosterLoading)
    XCTAssertTrue(drawer().showsConnectionHint, "Channel 0 confirms a ready, unbound controller")
    state.applyChannelRoster([broadcast, navigationRoster(open: false)])
    XCTAssertFalse(drawer().showsConnectionHint)
    state.applyChannelRoster([broadcast])
    XCTAssertTrue(drawer().showsConnectionHint, "Removing the last binding restores the hint")
  }

  func testChannelRosterRefreshesWhileHistoryIsSuspended() async throws {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let historyEntered = expectation(description: "history read suspended")
    let initialRoster = expectation(description: "pre-controller roster requested")
    let readyRoster = expectation(description: "ready roster requested despite suspended history")
    let changedRoster = expectation(description: "changed roster requested")
    let readyPainted = expectation(description: "newly ready roster painted")
    let changePainted = expectation(description: "changed roster painted")
    var rosterResponse: CheckedContinuation<[CsChannelRosterState], Never>?
    var historyResponse: CheckedContinuation<OverlayChannelDeliverySnapshot, Never>?
    var rosterReads = 0
    engine.rosterSnapshotHandler = {
      await withCheckedContinuation { continuation in
        rosterResponse = continuation
        rosterReads += 1
        switch rosterReads {
        case 1: initialRoster.fulfill()
        case 2: readyRoster.fulfill()
        case 3: changedRoster.fulfill()
        default: XCTFail("Unexpected roster read")
        }
      }
    }
    state.onChannelPresentationChanged = {
      if state.channelRosterNames["2"] != nil { readyPainted.fulfill() }
      if state.channelRosterNames["3"] != nil { changePainted.fulfill() }
    }
    // The closure seam is explicitly driven: each roster read below follows a
    // wake this test issues, never a timer, while history stays suspended.
    let source = OverlayChannelObservationSource.manual()
    let observation = state.observeChannelDelivery(source: source) { _ in
      await withCheckedContinuation { continuation in
        historyResponse = continuation
        historyEntered.fulfill()
      }
    }
    defer {
      state.stopObservingChannelDelivery()
      state.onChannelPresentationChanged = nil
      rosterResponse?.resume(returning: [])
      historyResponse?.resume(returning: .init(deliveries: [], conversations: []))
    }
    await fulfillment(of: [initialRoster, historyEntered], timeout: 2)
    let first = try XCTUnwrap(rosterResponse)
    rosterResponse = nil
    first.resume(returning: [])
    // The roster consumer holds one pending wake, so this lands whether or not
    // the first read has finished applying; history keeps only its own pending one.
    source.wake()
    await fulfillment(of: [readyRoster], timeout: 2)
    XCTAssertFalse(state.hasLoadedChannelRoster)
    let broadcast = navigationRoster(channel: "0", open: false)
    let second = try XCTUnwrap(rosterResponse)
    rosterResponse = nil
    second.resume(returning: [broadcast, navigationRoster(open: false)])
    source.wake()
    await fulfillment(of: [readyPainted, changedRoster], timeout: 2)
    XCTAssertTrue(state.hasLoadedChannelRoster)
    XCTAssertNotNil(historyResponse, "History is still held at the same barrier")
    XCTAssertTrue(state.conversations.isEmpty)
    let third = try XCTUnwrap(rosterResponse)
    rosterResponse = nil
    third.resume(returning: [broadcast, navigationRoster(channel: "3", open: false)])
    await fulfillment(of: [changePainted], timeout: 2)
    XCTAssertEqual(Set(state.channelRosterNames.keys), ["0", "3"])
    XCTAssertFalse(DictationOverlayView(state: state).channelStatusView.showsConnectionHint)

    state.stopObservingChannelDelivery()
    let history = try XCTUnwrap(historyResponse)
    historyResponse = nil
    history.resume(returning: .init(deliveries: [], conversations: []))
    await observation.value
  }

  /// FSEvents reports real paths, while Foundation's resolvingSymlinksInPath
  /// strips `/private` from a temporaryDirectory path, so the observer's root
  /// filter would never match it. A scratch root under the repo's ignored
  /// build/ directory crosses no symlink, so both sides see one path.
  private func channelObservationScratchRoot() throws -> URL {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let root = repo.appendingPathComponent(
      "build/test-scratch/channel-observation-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("buses", isDirectory: true),
      withIntermediateDirectories: true)
    return root
  }

  func testFileSystemChannelObservationWakesOnBridgeWrite() async throws {
    let root = try channelObservationScratchRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let state = OverlayState()
    let bootstrap = expectation(description: "bootstrap read before any bridge write")
    let written = expectation(description: "bridge write woke the history reader")
    // FileEvents can split one write into a few coalesced batches; a reread
    // loop would exceed this bound many times over inside the idle window.
    let idleLoop = expectation(description: "history kept rereading after the write settled")
    idleLoop.isInverted = true
    idleLoop.expectedFulfillmentCount = 3
    let channelLog = root.appendingPathComponent("buses/channel-4.jsonl")
    var reads = 0
    var readsAfterWrite = 0
    let source = OverlayChannelObservationSource.fileSystem(root: root)
    let observation = state.observeChannelDelivery(source: source) { _ in
      reads += 1
      if reads == 1 { bootstrap.fulfill() }
      if FileManager.default.fileExists(atPath: channelLog.path) {
        readsAfterWrite += 1
        if readsAfterWrite == 1 { written.fulfill() } else { idleLoop.fulfill() }
      }
      return .init(deliveries: [], conversations: [])
    }
    defer { state.stopObservingChannelDelivery() }
    await fulfillment(of: [bootstrap], timeout: 5)
    // No `source.wake()` from here on: only the native file event may wake.
    try Data("{\"kind\":\"agent_reply\"}\n".utf8).write(to: channelLog)
    await fulfillment(of: [written], timeout: 5)
    await fulfillment(of: [idleLoop], timeout: 0.5)
    state.stopObservingChannelDelivery()
    await observation.value
  }

  func testFileSystemChannelObservationFiresScheduledDeadlineOnce() async throws {
    let root = try channelObservationScratchRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let state = OverlayState()
    let deadline = Date().addingTimeInterval(0.25)
    let deadlineUnixMs = Int64(deadline.timeIntervalSince1970 * 1000)
    let bootstrap = expectation(description: "bootstrap read")
    let deadlineRead = expectation(description: "deadline woke the history reader")
    let expiredLoop = expectation(description: "an expired deadline woke the reader again")
    expiredLoop.isInverted = true
    var reads = 0
    var firedAtDeadline = false
    let source = OverlayChannelObservationSource.fileSystem(root: root)
    let observation = state.observeChannelDelivery(
      source: source, nextDeadlineUnixMs: { deadlineUnixMs },
      readSnapshot: { _ in
        reads += 1
        if reads == 1 { bootstrap.fulfill() }
        // The bootstrap read never stands in for the deadline. The timer has a
        // 5 ms leeway and never fires early; allow skew between DispatchTime
        // and wall-clock Date.
        if reads > 1, Date() >= deadline.addingTimeInterval(-0.02) {
          if firedAtDeadline { expiredLoop.fulfill() } else { deadlineRead.fulfill() }
          firedAtDeadline = true
        }
        return .init(deliveries: [], conversations: [])
      })
    defer { state.stopObservingChannelDelivery() }
    await fulfillment(of: [bootstrap], timeout: 5)
    XCTAssertLessThan(
      Date(), deadline, "The deadline must be scheduled before it elapses to prove the wake")
    await fulfillment(of: [deadlineRead], timeout: 5)
    // Both consumers already re-passed the expired deadline after that read;
    // passing it once more must not arm an immediate wakeup either.
    source.setDeadline(deadlineUnixMs)
    await fulfillment(of: [expiredLoop], timeout: 0.4)
    state.stopObservingChannelDelivery()
    await observation.value
  }

  func testStoppingChannelObservationFinishesConsumerStreams() async throws {
    let root = try channelObservationScratchRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let state = OverlayState()
    let bootstrap = expectation(description: "bootstrap read")
    let lateRead = expectation(description: "a stopped observation read again")
    lateRead.isInverted = true
    var reads = 0
    let source = OverlayChannelObservationSource.fileSystem(root: root)
    let observation = state.observeChannelDelivery(source: source) { _ in
      reads += 1
      if reads == 1 { bootstrap.fulfill() } else { lateRead.fulfill() }
      return .init(deliveries: [], conversations: [])
    }
    await fulfillment(of: [bootstrap], timeout: 5)
    state.stopObservingChannelDelivery()
    // Joining the parent proves both consumers and the fan-out loop returned.
    await observation.value
    // The cancelled source finished its stream: draining terminates, at most
    // after one buffered wake, instead of waiting for further events.
    let drained = expectation(description: "cancelled source stream finished")
    Task {
      for await _ in source.events {}
      drained.fulfill()
    }
    await fulfillment(of: [drained], timeout: 2)
    // The native stream is closed: neither a bridge write nor an explicit wake
    // reaches a reader any more.
    source.wake()
    try Data("{\"kind\":\"agent_reply\"}\n".utf8)
      .write(to: root.appendingPathComponent("buses/channel-4.jsonl"))
    await fulfillment(of: [lateRead], timeout: 0.4)
  }

  func testStoppedChannelObservationRejectsLateRosterAndHistory() async throws {
    try await assertCancelledChannelObservation(reobserve: false, historyFails: false)
  }

  func testReobservedChannelRejectsLateRosterAndHistory() async throws {
    try await assertCancelledChannelObservation(reobserve: true, historyFails: false)
  }

  func testReobservedChannelRejectsLateHistoryFailure() async throws {
    try await assertCancelledChannelObservation(reobserve: true, historyFails: true)
  }

  private func assertCancelledChannelObservation(reobserve: Bool, historyFails: Bool) async throws {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let broadcast = navigationRoster(channel: "0", open: false)
    state.applyChannelRoster([broadcast, navigationRoster(channel: "3", open: false)])
    let oldRosterEntered = expectation(description: "old roster suspended")
    let oldHistoryEntered = expectation(description: "old history suspended")
    var oldRoster: CheckedContinuation<[CsChannelRosterState], Never>?
    var oldHistory: CheckedContinuation<OverlayChannelDeliverySnapshot, Error>?
    var newHistory: CheckedContinuation<OverlayChannelDeliverySnapshot, Never>?
    var replacement: Task<Void, Never>?
    engine.rosterSnapshotHandler = {
      await withCheckedContinuation { continuation in
        oldRoster = continuation
        oldRosterEntered.fulfill()
      }
    }
    let old = state.observeChannelDelivery { _ in
      try await withCheckedThrowingContinuation { continuation in
        oldHistory = continuation
        oldHistoryEntered.fulfill()
      }
    }
    defer {
      state.stopObservingChannelDelivery()
      state.onChannelPresentationChanged = nil
      oldRoster?.resume(returning: [])
      oldHistory?.resume(throwing: CancellationError())
      newHistory?.resume(returning: .init(deliveries: [], conversations: []))
    }
    await fulfillment(of: [oldRosterEntered, oldHistoryEntered], timeout: 2)
    if reobserve {
      let replacementPainted = expectation(description: "replacement roster painted")
      let replacementHistoryEntered = expectation(description: "replacement history suspended")
      engine.rosterSnapshotHandler = nil
      engine.rosterSnapshot = [broadcast, navigationRoster(channel: "4", open: false)]
      state.onChannelPresentationChanged = {
        if state.channelRosterNames["4"] != nil { replacementPainted.fulfill() }
      }
      replacement = state.observeChannelDelivery { _ in
        await withCheckedContinuation { continuation in
          newHistory = continuation
          replacementHistoryEntered.fulfill()
        }
      }
      await fulfillment(of: [replacementPainted, replacementHistoryEntered], timeout: 2)
    } else {
      state.stopObservingChannelDelivery()
    }
    state.onChannelPresentationChanged = nil
    let roster = try XCTUnwrap(oldRoster)
    oldRoster = nil
    roster.resume(returning: [broadcast, navigationRoster(open: true)])
    let history = try XCTUnwrap(oldHistory)
    oldHistory = nil
    if historyFails {
      history.resume(throwing: CocoaError(.fileReadCorruptFile))
    } else {
      history.resume(
        returning: .init(deliveries: [], conversations: [try navigationConversation()]))
    }
    // Joining the cancelled observation proves both late results were handled;
    // no yield count, delay or inverted timeout stands in for completion.
    await old.value
    XCTAssertEqual(Set(state.channelRosterNames.keys), ["0", reobserve ? "4" : "3"])
    XCTAssertFalse(state.hasOpenChannel)
    XCTAssertTrue(state.conversations.isEmpty)
    XCTAssertFalse(state.channelStatusUnavailable)
    state.stopObservingChannelDelivery()
    newHistory?.resume(returning: .init(deliveries: [], conversations: []))
    newHistory = nil
    if let replacement { await replacement.value }
  }

  func testReplyAdmissionEmptyFirstSnapshotDoesNotHideFirstFreshReply() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: []))
    state.applyConversationSnapshot(
      .init(deliveries: [], conversations: [replyFocusConversation(lena)]))
    XCTAssertEqual(state.selectedConversationID, lena.id)
    XCTAssertFalse(state.showsMyDictation)
  }

  func testReplyAdmissionPrunedHistoryReplayDoesNotRetakeManualFocus() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    let oldReply = replyFocusConversation(lena, id: "reply:old-history")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [oldReply, astra]))
    state.selectConversation(astra.id)
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena, astra]))
    let focus = state.conversationFocusRevision
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [oldReply, astra]))
    XCTAssertEqual(state.selectedConversationID, astra.id)
    XCTAssertEqual(state.conversationFocusRevision, focus)
  }

  func testReplyAdmissionClosedHiddenPanelRequestsExistingPanelFront() throws {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    var fronted = 0
    var factories = 0
    let controller = OverlayController(
      state: state, engine: engine, overlayEnabledProvider: { true },
      assistiveStatusProvider: { false },
      panelFactory: { _, _ in
        factories += 1
        return NSPanel()
      },
      orderPanelFront: { _ in fronted += 1 }, orderPanelOut: { _ in })
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    XCTAssertFalse(state.hasOpenChannel)
    XCTAssertEqual(fronted, 0)
    state.applyConversationSnapshot(
      .init(deliveries: [], conversations: [replyFocusConversation(lena)]))
    XCTAssertEqual(state.selectedConversationID, lena.id)
    XCTAssertGreaterThan(
      fronted, 0, "selection must request presentation on the actual AppModel seam")
    XCTAssertEqual(factories, 1, "use the existing panel owner, never a separate window")
    XCTAssertEqual(engine.startedRecordingCount, 0)
    XCTAssertTrue(engine.toggledDigits.isEmpty)
    withExtendedLifetime(controller) {}
  }

  func testReplyAdmissionFreshOwnerUsesSessionAndLeaseRatherThanChannelOrName() throws {
    let state = OverlayState()
    let old = try navigationConversation(session: "old", lease: "a")
    let current = try navigationConversation(session: "current", lease: "b")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [old, current]))
    state.selectConversation(old.id)
    state.applyConversationSnapshot(
      .init(deliveries: [], conversations: [old, replyFocusConversation(current)]))
    XCTAssertEqual(state.selectedConversationID, current.id)
    XCTAssertEqual(state.conversations.first, old)
  }

  func testReplyAdmissionInitialHistoryIdenticalSnapshotAndPlaybackNeverStealFocus() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    let old = replyFocusConversation(lena)
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [old]))
    XCTAssertTrue(state.showsMyDictation)
    state.showAgentMonitor()
    let focus = state.conversationFocusRevision
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [old]))
    let playback = OverlayReplyPlayback(
      replyID: "admission-1", ticket: String(repeating: "a", count: 24),
      state: "spoken", reason: nil, spoken: true, emittedAt: "2026-10-05T18:51:00Z")
    state.applyConversationSnapshot(
      .init(deliveries: [], conversations: [replyFocusConversation(lena, playback: playback)]))
    state.applyConversationSnapshot(
      .init(
        deliveries: [
          .init(
            channel: "2", agent: "Lena", deliveryID: "ack",
            stage: .received, isOpen: false)
        ],
        conversations: [replyFocusConversation(lena, playback: playback)]))
    XCTAssertTrue(state.showsAgentMonitor)
    XCTAssertNil(state.selectedConversationID)
    XCTAssertEqual(state.conversationFocusRevision, focus)
  }

  func testReplyAdmissionEqualTextDistinctRepliesRemainDistinctAdmissions() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena, astra]))
    state.applyConversationSnapshot(
      .init(
        deliveries: [], conversations: [replyFocusConversation(lena, id: "reply:first"), astra]))
    XCTAssertEqual(state.selectedConversationID, lena.id)
    state.selectConversation(astra.id)
    state.applyConversationSnapshot(
      .init(
        deliveries: [], conversations: [replyFocusConversation(lena, id: "reply:second"), astra]))
    XCTAssertEqual(state.selectedConversationID, lena.id)
  }

  /// A reply heard to the end counts as read (L14b, 2026-11-07): the
  /// playback state its bubble reads as "Spoken". Waiting, playing,
  /// stopped, failed and refused replies and a reply with no playback stay
  /// unread until viewed.
  func testSpokenReplyCountsAsRead() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    let owner = try XCTUnwrap(lena.owner)
    func reply(_ id: String, _ playback: String?) -> OverlayConversationMessage {
      OverlayConversationMessage(
        id: id, kind: .reply, text: "Gotowe.", order: 1, emittedAt: "2026-11-06T19:36:00Z",
        owner: owner, recipients: [], deliveryID: nil, replyTo: nil, unsolicited: true,
        playback: playback.map {
          OverlayReplyPlayback(
            replyID: id, ticket: "t-\(id)", state: $0, reason: nil, spoken: $0 == "spoken",
            emittedAt: "2026-11-06T19:36:01Z")
        }, busPath: "/dev/null")
    }
    for (playback, unread) in [
      ("spoken", 0), ("playing", 1), ("waiting", 1), ("stopped", 1), ("failed", 1),
      ("refused", 1), (nil, 1),
    ] as [(String?, Int)] {
      let conversation = OverlayConversation(
        id: lena.id, channel: lena.channel, name: lena.name, owner: owner,
        messages: [reply("reply:\(playback ?? "none")", playback)])
      XCTAssertEqual(state.unreadReplies(in: conversation), unread, playback ?? "none")
    }
  }

  func testReplyAdmissionAmbiguousOwnersPreserveManualViewAndUnread() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena, astra]))
    state.showAgentMonitor()
    let focus = state.conversationFocusRevision
    let left = replyFocusConversation(lena, id: "reply:left")
    let right = replyFocusConversation(astra, id: "reply:right")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [left, right]))
    XCTAssertTrue(state.showsAgentMonitor)
    XCTAssertEqual(state.conversationFocusRevision, focus)
    XCTAssertEqual(state.unreadReplies(in: left), 1)
    XCTAssertEqual(state.unreadReplies(in: right), 1)
  }

  func testReplyAdmissionWrongMessageOwnerCannotAcquireConversationFocus() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena, astra]))
    state.showAgentMonitor()
    state.applyConversationSnapshot(
      .init(
        deliveries: [],
        conversations: [
          replyFocusConversation(lena, owner: astra.owner), astra,
        ]))
    XCTAssertTrue(state.showsAgentMonitor)
    XCTAssertNil(state.selectedConversationID)
  }

  /// Founder decision 2026-10-26: a reply that sits in channel 0 never
  /// moves the Founder off channel 0, even with a copy in its owner's view.
  func testReplyAdmissionBroadcastReplyNeverLeavesChannelZero() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    let broadcast = OverlayConversation(
      id: "0", channel: "0", name: "All", owner: nil, messages: [])
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [broadcast, lena]))
    state.selectConversation(broadcast.id)
    let focus = state.conversationFocusRevision
    let reply = replyFocusConversation(lena)
    let all = OverlayConversation(
      id: "0", channel: "0", name: "All", owner: nil,
      messages: reply.messages)
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [all, reply]))
    XCTAssertEqual(state.selectedConversationID, broadcast.id)
    XCTAssertEqual(state.conversationFocusRevision, focus)
    XCTAssertEqual(state.conversations.first?.messages.count, 1)
  }

  /// Founder decision 2026-10-26: a message between agents is not a message
  /// to the Founder. It stays unread in both conversations, the selection and
  /// the panel stay where they are, and the next poll does not admit it again.
  func testReplyAdmissionAgentToAgentMessageNeverMovesFocusOrShowsThePanel() throws {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    var fronted = 0
    let controller = OverlayController(
      state: state, engine: engine, overlayEnabledProvider: { true },
      assistiveStatusProvider: { false },
      panelFactory: { _, _ in NSPanel() },
      orderPanelFront: { _ in fronted += 1 }, orderPanelOut: { _ in })
    let broadcast = OverlayConversation(
      id: "0", channel: "0", name: "All", owner: nil, messages: [])
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(
      .init(deliveries: [], conversations: [broadcast, lena, astra]))
    state.selectConversation(broadcast.id)
    let focus = state.conversationFocusRevision
    let frontedBefore = fronted
    let authored = replyFocusConversation(lena, id: "reply:peer", sourceChannel: "3")
    let received = replyFocusConversation(
      astra, id: "reply:peer", owner: lena.owner, sourceChannel: "3")
    for _ in 0..<2 {
      state.applyConversationSnapshot(
        .init(deliveries: [], conversations: [broadcast, authored, received]))
      XCTAssertEqual(state.selectedConversationID, broadcast.id)
      XCTAssertEqual(state.conversationFocusRevision, focus)
      XCTAssertEqual(fronted, frontedBefore, "a message between agents never shows the panel")
    }
    XCTAssertEqual(state.unreadReplies(in: authored), 1)
    XCTAssertEqual(state.unreadReplies(in: received), 1)
    XCTAssertEqual(engine.startedRecordingCount, 0)
    withExtendedLifetime(controller) {}
  }

  func testReplyAdmissionInboxMessageFollowsItsAuthor() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(
      .init(deliveries: [], conversations: [.humanInbox(), lena, astra]))
    state.selectConversation(astra.id)
    let authored = replyFocusConversation(lena, id: "reply:inbox", sourceChannel: "10")
    state.applyConversationSnapshot(
      .init(
        deliveries: [],
        conversations: [.humanInbox(messages: authored.messages), authored, astra]))
    XCTAssertEqual(state.selectedConversationID, lena.id)
  }

  /// One poll carries a reply to the Founder and a message between agents:
  /// the reply to the Founder alone decides, so its author is selected.
  func testReplyAdmissionFounderReplyOutranksAgentToAgentInOneSnapshot() throws {
    let state = OverlayState()
    let broadcast = OverlayConversation(
      id: "0", channel: "0", name: "All", owner: nil, messages: [])
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(
      .init(deliveries: [], conversations: [broadcast, lena, astra]))
    state.selectConversation(broadcast.id)
    let peer = replyFocusConversation(lena, id: "reply:peer", sourceChannel: "3")
    let peerCopy = replyFocusConversation(
      astra, id: "reply:peer", owner: lena.owner, sourceChannel: "3")
    let toFounder = replyFocusConversation(astra, id: "reply:to-founder")
    let astraView = OverlayConversation(
      id: astra.id, channel: astra.channel, name: astra.name, owner: astra.owner,
      messages: peerCopy.messages + toFounder.messages)
    state.applyConversationSnapshot(
      .init(deliveries: [], conversations: [broadcast, peer, astraView]))
    XCTAssertEqual(state.selectedConversationID, astra.id)
  }

  /// Every automatic choice leaves one `overlay-presentation` line naming
  /// ids and channels, so a later jump is attributed without guessing.
  func testReplyAdmissionTracesSelectionsAndSkipsWithoutMessageText() throws {
    let trace = OverlayPresentationTrace.shared
    trace.mirrorsToLog = false
    defer { trace.mirrorsToLog = true }
    let state = OverlayState()
    let broadcast = OverlayConversation(
      id: "0", channel: "0", name: "All", owner: nil, messages: [])
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(
      .init(deliveries: [], conversations: [broadcast, lena, astra]))
    state.selectConversation(broadcast.id)
    let before = trace.recorded
    let secret = "Prywatnie do Astry"
    let peer = replyFocusConversation(
      lena, id: "reply:peer", text: secret, sourceChannel: "3")
    let peerCopy = replyFocusConversation(
      astra, id: "reply:peer", text: secret, owner: lena.owner, sourceChannel: "3")
    state.applyConversationSnapshot(
      .init(deliveries: [], conversations: [broadcast, peer, peerCopy]))
    let toFounder = replyFocusConversation(astra, id: "reply:to-founder", text: secret)
    let astraView = OverlayConversation(
      id: astra.id, channel: astra.channel, name: astra.name, owner: astra.owner,
      messages: peerCopy.messages + toFounder.messages)
    state.applyConversationSnapshot(
      .init(deliveries: [], conversations: [broadcast, peer, astraView]))
    let left = replyFocusConversation(lena, id: "reply:left", text: secret)
    let right = replyFocusConversation(astra, id: "reply:right", text: secret)
    let lenaBoth = OverlayConversation(
      id: lena.id, channel: lena.channel, name: lena.name, owner: lena.owner,
      messages: peer.messages + left.messages)
    let astraBoth = OverlayConversation(
      id: astra.id, channel: astra.channel, name: astra.name, owner: astra.owner,
      messages: astraView.messages + right.messages)
    state.applyConversationSnapshot(
      .init(deliveries: [], conversations: [broadcast, lenaBoth, astraBoth]))
    XCTAssertEqual(state.selectedConversationID, astra.id)
    let lines = trace.entries(after: before)
      .filter { [.conversationAutoSelected, .conversationAutoSkipped].contains($0.kind) }
      .map(OverlayPresentationTrace.line)
    XCTAssertEqual(
      lines,
      [
        "conversation.auto_skipped reply=reply:peer owner=codex:lena-ses:aaaaaaaa"
          + " source=3 reason=agent-to-agent stays=0",
        "conversation.auto_selected reply=reply:to-founder owner=codex:astra:bbbbbbbb"
          + " source=- from=0 to=3",
        "conversation.auto_skipped reply=reply:left,reply:right"
          + " owner=codex:astra:bbbbbbbb,codex:lena-ses:aaaaaaaa"
          + " source=- reason=ambiguous_owner stays=3",
      ])
    XCTAssertFalse(lines.contains { $0.contains(secret) })
  }

  func testReplyAdmissionCapturePhasesKeepDictationAndDoNotDeferFocusToReplay() throws {
    for phase in ["preparing", "started", "warming", "processing"] {
      let state = OverlayState()
      let engine = OverlayStateTestEngine()
      state.engine = engine
      let lena = try navigationConversation()
      state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
      if phase == "preparing" { state.handleRecordingPreparing() }
      if phase == "started" { state.handleRecordingStarted() }
      if phase == "warming" { state.warmingUp = true }
      if phase == "processing" { state.transcribing = true }
      let focus = state.conversationFocusRevision
      let reply = replyFocusConversation(lena)
      state.applyConversationSnapshot(.init(deliveries: [], conversations: [reply]))
      XCTAssertTrue(state.showsMyDictation, phase)
      XCTAssertEqual(state.conversationFocusRevision, focus, phase)
      XCTAssertEqual(state.unreadReplies(in: reply), 1, phase)
      state.finishControllerRecording()
      state.warmingUp = false
      state.transcribing = false
      state.applyConversationSnapshot(.init(deliveries: [], conversations: [reply]))
      XCTAssertTrue(state.showsMyDictation, "old suppressed reply is not a delayed admission")
      XCTAssertEqual(engine.startedRecordingCount, 0)
      XCTAssertTrue(engine.toggledDigits.isEmpty)
    }
  }

  func testReplyAdmissionHiddenFocusDoesNotMarkUnreadUntilVisibleAndExpanded() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    state.setConversationVisible(false)
    if !state.isCollapsed { state.setPresentationMode(.mini) }
    let reply = replyFocusConversation(lena)
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [reply]))
    XCTAssertEqual(state.selectedConversationID, lena.id)
    XCTAssertEqual(state.unreadReplies(in: reply), 1)
    if !state.isCollapsed { state.setPresentationMode(.mini) }
    state.setConversationVisible(true)
    XCTAssertEqual(state.unreadReplies(in: reply), 1)
    if state.isCollapsed { state.setPresentationMode(.expanded) }
    state.setConversationVisible(true)
    XCTAssertEqual(state.unreadReplies(in: reply), 0)
  }

  @MainActor
  private final class ReplyPanelWitness {
    var factories = 0
    var fronted = 0
    var orderedOut = 0
    var enabled = false
    var panels: [NSPanel] = []
  }

  private func replyPanelController(
    state: OverlayState, engine: OverlayStateTestEngine, witness: ReplyPanelWitness,
    enabled: @escaping @MainActor () -> Bool = { true }
  ) -> OverlayController {
    OverlayController(
      state: state, engine: engine, overlayEnabledProvider: enabled,
      assistiveStatusProvider: { false },
      panelFactory: { _, _ in
        witness.factories += 1
        let panel = NSPanel()
        witness.panels.append(panel)
        return panel
      },
      orderPanelFront: { panel in
        witness.fronted += 1
        XCTAssertTrue(panel === witness.panels.first)
      }, orderPanelOut: { _ in witness.orderedOut += 1 })
  }

  func testReplyPanelSeamReusesCachedPanelOnlyForDistinctAdmissions() throws {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    let witness = ReplyPanelWitness()
    let controller = replyPanelController(state: state, engine: engine, witness: witness)
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    let first = replyFocusConversation(lena, id: "reply:panel-first")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [first]))
    XCTAssertEqual(witness.factories, 1)
    XCTAssertEqual(witness.fronted, 1)
    controller.hide()
    state.showAgentMonitor()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [first]))
    let playback = OverlayReplyPlayback(
      replyID: "panel-first", ticket: String(repeating: "a", count: 24),
      state: "spoken", reason: nil, spoken: true, emittedAt: "2026-10-05T19:00:00Z")
    let repainted = replyFocusConversation(lena, id: "reply:panel-first", playback: playback)
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [repainted]))
    state.applyConversationSnapshot(
      .init(
        deliveries: [
          .init(
            channel: "2", agent: "Lena", deliveryID: "late-ack",
            stage: .received, isOpen: false)
        ], conversations: [repainted]))
    state.selectConversation(lena.id)
    XCTAssertEqual(witness.fronted, 1)
    XCTAssertFalse(state.freshReplyPresentationRequested)
    state.applyConversationSnapshot(
      .init(
        deliveries: [],
        conversations: [
          replyFocusConversation(lena, id: "reply:panel-second")
        ]))
    XCTAssertEqual(witness.fronted, 2)
    XCTAssertEqual(witness.factories, 1)
    XCTAssertEqual(engine.startedRecordingCount, 0)
    XCTAssertTrue(engine.toggledDigits.isEmpty)
    withExtendedLifetime(controller) {}
  }

  func testReplyPanelSeamDisabledPreferenceDoesNotDeferPresentation() throws {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    let witness = ReplyPanelWitness()
    let controller = replyPanelController(
      state: state, engine: engine, witness: witness, enabled: { witness.enabled })
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    let old = replyFocusConversation(lena, id: "reply:disabled")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [old]))
    XCTAssertEqual(witness.fronted, 0)
    XCTAssertEqual(witness.factories, 0)
    XCTAssertFalse(state.transcriptOverlayEnabled)
    XCTAssertFalse(state.freshReplyPresentationRequested)
    XCTAssertEqual(state.unreadReplies(in: old), 1)
    witness.enabled = true
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [old]))
    XCTAssertEqual(witness.fronted, 0, "preference enable never replays a suppressed admission")
    state.applyConversationSnapshot(
      .init(
        deliveries: [],
        conversations: [
          replyFocusConversation(lena, id: "reply:enabled-new")
        ]))
    XCTAssertEqual(witness.fronted, 1)
    XCTAssertEqual(witness.factories, 1)
    XCTAssertEqual(engine.startedRecordingCount, 0)
    withExtendedLifetime(controller) {}
  }

  func testReplyPanelSeamCapturePhasesNeverOpenOrDeferReplyPanel() throws {
    for phase in ["recording", "warming", "transcribing"] {
      let state = OverlayState()
      let engine = OverlayStateTestEngine()
      let witness = ReplyPanelWitness()
      state.engine = engine
      if phase == "recording" { state.handleRecordingStarted() }
      let controller = replyPanelController(state: state, engine: engine, witness: witness)
      let lena = try navigationConversation()
      state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
      state.warmingUp = phase == "warming"
      state.transcribing = phase == "transcribing"
      let reply = replyFocusConversation(lena, id: "reply:captured-" + phase)
      state.applyConversationSnapshot(.init(deliveries: [], conversations: [reply]))
      XCTAssertTrue(state.showsMyDictation, phase)
      XCTAssertEqual(witness.factories, 0, phase)
      XCTAssertEqual(witness.fronted, 0, phase)
      XCTAssertEqual(state.unreadReplies(in: reply), 1, phase)
      if phase != "recording" {
        state.warmingUp = false
        state.transcribing = false
        state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
        state.applyConversationSnapshot(.init(deliveries: [], conversations: [reply]))
      }
      XCTAssertEqual(witness.fronted, 0, phase)
      XCTAssertTrue(state.showsMyDictation, phase)
      XCTAssertEqual(engine.startedRecordingCount, 0)
      XCTAssertTrue(engine.toggledDigits.isEmpty)
      withExtendedLifetime(controller) {}
    }
  }

  func testReplyPanelSeamAmbiguousAndForeignOwnersNeverRequestPanel() throws {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    let witness = ReplyPanelWitness()
    let controller = replyPanelController(state: state, engine: engine, witness: witness)
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena, astra]))
    state.showAgentMonitor()
    state.applyConversationSnapshot(
      .init(
        deliveries: [],
        conversations: [
          replyFocusConversation(lena, id: "reply:ambiguous-left"),
          replyFocusConversation(astra, id: "reply:ambiguous-right"),
        ]))
    state.applyConversationSnapshot(
      .init(
        deliveries: [],
        conversations: [
          replyFocusConversation(lena, id: "reply:foreign", owner: astra.owner), astra,
        ]))
    XCTAssertTrue(state.showsAgentMonitor)
    XCTAssertEqual(witness.fronted, 0)
    XCTAssertEqual(witness.factories, 0)
    XCTAssertFalse(state.freshReplyPresentationRequested)
    XCTAssertTrue(engine.toggledDigits.isEmpty)
    withExtendedLifetime(controller) {}
  }

  func testReplyPanelSeamAlreadySelectedCollapsedOwnerShowsOnceWithoutReadingHiddenReply() throws {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    let witness = ReplyPanelWitness()
    let controller = replyPanelController(state: state, engine: engine, witness: witness)
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    state.selectConversation(lena.id)
    if !state.isCollapsed { state.setPresentationMode(.mini) }
    state.setConversationVisible(false)
    let reply = replyFocusConversation(lena, id: "reply:collapsed-owner")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [reply]))
    XCTAssertEqual(state.selectedConversationID, lena.id)
    XCTAssertFalse(state.isCollapsed)
    XCTAssertEqual(witness.fronted, 1)
    XCTAssertEqual(witness.factories, 1)
    XCTAssertEqual(state.unreadReplies(in: reply), 1)
    XCTAssertFalse(state.freshReplyPresentationRequested)
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [reply]))
    XCTAssertEqual(witness.fronted, 1)
    state.setConversationVisible(true)
    XCTAssertEqual(state.unreadReplies(in: reply), 0)
    withExtendedLifetime(controller) {}
  }

  func testReplyPanelSeamEmptyBaselineAndPrunedReplayRemainPassive() throws {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    let witness = ReplyPanelWitness()
    let controller = replyPanelController(state: state, engine: engine, witness: witness)
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: []))
    state.applyConversationSnapshot(.init(deliveries: [], conversations: []))
    XCTAssertEqual(witness.factories, 0)
    let reply = replyFocusConversation(lena, id: "reply:after-empty")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [reply]))
    XCTAssertEqual(witness.fronted, 1)
    controller.hide()
    state.showAgentMonitor()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: []))
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [reply]))
    XCTAssertTrue(state.showsAgentMonitor)
    XCTAssertEqual(witness.fronted, 1)
    XCTAssertEqual(witness.factories, 1)
    withExtendedLifetime(controller) {}
  }

  /// Founder, 2026-10-15: reaching an agent took mini → midi → drawer →
  /// conversation. One press on Agents lands in the conversation itself.
  func testAgentsPressFromMiniOpensTheNewestUnreadConversationInOneStep() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena, astra]))
    state.showTranscription()
    // Two replies at once follow nobody; both stay unread, Astra's is newer.
    let older = replyFocusConversation(lena, id: "reply:older")
    var newer = replyFocusConversation(astra, id: "reply:newer")
    newer = OverlayConversation(
      id: newer.id, channel: newer.channel, name: newer.name, owner: newer.owner,
      messages: newer.messages.map { message in
        OverlayConversationMessage(
          id: message.id, kind: message.kind, text: message.text, order: 2,
          emittedAt: message.emittedAt, owner: message.owner, recipients: [],
          deliveryID: nil, replyTo: nil, unsolicited: true, playback: nil,
          busPath: message.busPath)
      })
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [older, newer]))
    state.setPresentationMode(.mini)
    state.setConversationVisible(true)
    XCTAssertTrue(state.isMini)

    state.toggleAgentSidebar()

    XCTAssertEqual(state.selectedConversationID, astra.id)
    XCTAssertFalse(state.showsAgentMonitor, "the drawer is not a step on the way")
    XCTAssertFalse(state.isCollapsed)
    XCTAssertEqual(state.unreadReplies(in: newer), 0)
  }

  func testAgentsPressReturnsToTheLastConversationThenFocusesPinnedRoster() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena, astra]))
    state.selectConversation(astra.id)
    state.showTranscription()
    XCTAssertNil(state.selectedConversationID)

    state.toggleAgentSidebar()
    XCTAssertEqual(state.selectedConversationID, astra.id, "back where the user left")
    XCTAssertFalse(state.showsAgentMonitor)

    let focus = state.agentDrawerFocusRevision
    state.toggleAgentSidebar()
    XCTAssertTrue(state.agentListPinned, "The split layout already pins the roster")
    XCTAssertFalse(state.showsAgentMonitor, "No floating drawer competes with the pinned roster")
    XCTAssertEqual(state.agentDrawerFocusRevision, focus + 1)

    state.toggleAgentSidebar()
    XCTAssertTrue(state.agentListPinned)
    XCTAssertFalse(state.showsAgentMonitor)
    XCTAssertEqual(state.agentDrawerFocusRevision, focus + 2)
    XCTAssertEqual(state.selectedConversationID, astra.id)
  }

  /// The expanded window's Agents control and "Show agents" return from the
  /// transcription to the Agents view the user left: the list without a
  /// conversation, or the conversation with its panes as they were.
  func testExpandedAgentsPressAndShowAgentsRestoreTheAgentsViewTheUserLeft() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena, astra]))
    state.setPresentationMode(.expanded)

    state.showAgentMonitor()
    XCTAssertTrue(state.showsAgentMonitor)
    XCTAssertNil(state.selectedConversationID)
    state.showTranscription()
    XCTAssertEqual(state.windowContentSurface, .transcription)
    state.toggleAgentSidebar()
    XCTAssertEqual(state.windowContentSurface, .agents)
    XCTAssertTrue(state.showsAgentMonitor, "the list comes back, not a conversation")
    XCTAssertNil(state.selectedConversationID)

    state.setAgentsLayout(.agents)
    state.selectConversation(astra.id)
    state.showTranscription()
    XCTAssertEqual(state.windowContentSurface, .transcription)
    state.showAgents()
    XCTAssertEqual(state.selectedConversationID, astra.id)
    XCTAssertEqual(state.agentsLayout, .agents, "the panes stay as the user left them")
    XCTAssertFalse(state.showsAgentMonitor)
  }

  func testAgentsPressOpensTheDrawerOnlyWithNothingToShow() throws {
    let empty = OverlayState()
    empty.toggleAgentSidebar()
    XCTAssertTrue(empty.showsAgentMonitor)
    XCTAssertNil(empty.selectedConversationID)

    let silent = OverlayState()
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    silent.applyConversationSnapshot(.init(deliveries: [], conversations: [lena, astra]))
    silent.showTranscription()
    silent.toggleAgentSidebar()
    XCTAssertTrue(silent.showsAgentMonitor, "two silent agents: the user chooses")

    let single = OverlayState()
    single.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    single.showTranscription()
    single.toggleAgentSidebar()
    XCTAssertEqual(single.selectedConversationID, lena.id, "the only agent needs no choice")
  }

  /// Maciej, 2026-10-19 08:52: agent recording lives on the violet Agents
  /// button. From mini the press opens the agent that records; on it, the
  /// press stops the capture. The header microphone stays dictation's.
  func testAgentsPressOpensTheRecordingAgentThenStopsIt() async throws {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena, astra]))
    state.applyChannelRoster([
      navigationRoster(open: true), navigationRoster(channel: "3", session: "astra", open: false),
    ])
    engine.rosterSnapshot = [
      navigationRoster(open: false), navigationRoster(channel: "3", session: "astra", open: false),
    ]
    state.selectConversation(astra.id)
    state.setPresentationMode(.mini)
    XCTAssertTrue(state.isCollapsed)
    XCTAssertTrue(state.channelAudioCaptureActive)
    XCTAssertNil(state.recordingLight, "the header microphone stays ready for dictation")
    XCTAssertEqual(state.recordingAgentConversationID, lena.id)
    // Maciej, 2026-10-20: in mini the press is the stop, not the opening.
    XCTAssertTrue(state.agentsButtonStopsRecording)
    state.setPresentationMode(.midi)
    XCTAssertFalse(state.agentsButtonStopsRecording)

    state.toggleAgentSidebar()
    XCTAssertEqual(state.selectedConversationID, lena.id, "the press opens the agent that records")
    XCTAssertFalse(state.isCollapsed)
    XCTAssertFalse(state.showsAgentMonitor)
    XCTAssertEqual(engine.toggledDigits, [])
    XCTAssertTrue(state.agentsButtonStopsRecording)

    state.toggleAgentSidebar()
    for _ in 0..<200 where state.channelAudioCaptureActive {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(engine.toggledDigits, [2], "on the recording agent the press stops it")
    XCTAssertFalse(state.channelAudioCaptureActive)
    XCTAssertEqual(state.selectedConversationID, lena.id)
    XCTAssertNil(state.recordingAgentConversationID)

    let focus = state.agentDrawerFocusRevision
    state.toggleAgentSidebar()
    XCTAssertTrue(state.agentListPinned)
    XCTAssertFalse(state.showsAgentMonitor, "The stopped agent keeps the split roster pinned")
    XCTAssertEqual(state.agentDrawerFocusRevision, focus + 1)
  }

  /// Maciej, 2026-10-20: a press on the mini megaphone while he talks to
  /// channel 1 stops that capture; it never opens channel 0 or the monitor.
  func testMiniMegaphonePressDuringCaptureStopsThatChannelNotZero() async throws {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let bruno = try navigationConversation(channel: "1", session: "bruno", lease: "c")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [bruno]))
    state.applyChannelRoster([
      navigationRoster(channel: "1", session: "bruno", open: true)
    ])
    engine.rosterSnapshot = [navigationRoster(channel: "1", session: "bruno", open: false)]
    state.setPresentationMode(.mini)
    XCTAssertTrue(state.agentsButtonStopsRecording)

    state.toggleAgentSidebar()
    for _ in 0..<200 where state.channelAudioCaptureActive {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(engine.toggledDigits, [1], "the press stops the channel that listens")
    XCTAssertFalse(engine.toggledDigits.contains(0), "channel 0 is never opened")
    XCTAssertFalse(state.showsAgentMonitor, "the press does not open the monitor instead")
    XCTAssertTrue(state.isCollapsed, "mini stays mini")
  }

  func testHeaderReceiptOpensFullMonitorWithoutChangingCaptureOrReceipt() {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let channel = OverlayChannelDelivery(
      channel: "2", agent: "Lena", deliveryID: "receipt",
      stage: .sent, isOpen: false)
    state.applyChannelDelivery([channel])
    let header = OverlayChannelStatusView(
      channels: [channel], unavailable: false,
      palette: .dark, animates: false, onShowMonitor: { state.showAgentMonitor() })
    header.showMonitor()
    XCTAssertTrue(state.showsAgentMonitor)
    XCTAssertTrue(state.showsMyDictation, "Sidebar preserves the selected canvas")
    XCTAssertFalse(state.isCollapsed)
    XCTAssertEqual(state.channelDelivery, [channel])
    XCTAssertTrue(engine.toggledDigits.isEmpty)
    XCTAssertEqual(engine.startedRecordingCount, 0)
    state.selectConversation(nil)
    XCTAssertTrue(state.showsMyDictation)
    XCTAssertFalse(state.showsAgentMonitor)
  }

  func testOpeningChannelFollowsItsConversationButSteadyPollingPreservesManualReview() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra-session", lease: "b")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena, astra]))
    state.applyChannelRoster([navigationRoster()])
    XCTAssertEqual(state.selectedConversationID, lena.id)
    XCTAssertFalse(state.isCollapsed)
    state.selectConversation(astra.id)
    state.applyChannelRoster([navigationRoster()])
    XCTAssertEqual(state.selectedConversationID, astra.id)
    state.applyChannelRoster([
      navigationRoster(), navigationRoster(channel: "3", session: "astra-session"),
    ])
    XCTAssertEqual(state.selectedConversationID, astra.id)
    XCTAssertTrue(state.pendingReplyControls.isEmpty)
  }

  func testOrdinaryCaptureLeavesSavedConversationAndMonitorForDictation() throws {
    for monitor in [false, true] {
      let state = OverlayState()
      let lena = try navigationConversation()
      state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
      if monitor { state.showAgentMonitor() } else { state.selectConversation(lena.id) }
      state.handleRecordingPreparing()
      XCTAssertTrue(state.showsMyDictation)
      XCTAssertNil(state.selectedConversationID)
      XCTAssertTrue(state.recording)
      XCTAssertEqual(state.conversations.map(\.id), [lena.id], "history is not removed")
      state.finishControllerRecording()
    }
  }

  func testManualReturnToDictationNotifiesPresentationOwnerWithoutRecording() throws {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    state.selectConversation(lena.id)
    var notifications = 0
    state.onChannelPresentationChanged = { notifications += 1 }
    state.selectConversation(nil)
    XCTAssertTrue(state.showsMyDictation)
    XCTAssertEqual(notifications, 1)
    XCTAssertEqual(engine.startedRecordingCount, 0)
    XCTAssertTrue(engine.toggledDigits.isEmpty)
  }

  func testOrdinaryCaptureCorrectsStaleOpenRosterThroughController() async throws {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    state.applyChannelRoster([navigationRoster()])
    let requested = expectation(description: "controller roster requested")
    var response: CheckedContinuation<[CsChannelRosterState], Never>?
    engine.rosterSnapshotHandler = {
      await withCheckedContinuation {
        response = $0
        requested.fulfill()
      }
    }
    state.handleRecordingPreparing()
    XCTAssertEqual(state.selectedConversationID, lena.id, "stale roster is not guessed away")
    await fulfillment(of: [requested], timeout: 1)
    let applied = expectation(description: "ordinary canvas selected")
    state.onChannelPresentationChanged = {
      if state.showsMyDictation { applied.fulfill() }
    }
    response?.resume(returning: [])
    await fulfillment(of: [applied], timeout: 1)
    XCTAssertTrue(state.showsMyDictation)
    XCTAssertFalse(state.hasOpenChannel)
    XCTAssertTrue(engine.toggledDigits.isEmpty)
    state.finishControllerRecording()
  }

  func testActiveChannelCaptureKeepsItsOwnedConversation() async throws {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    engine.rosterSnapshot = [navigationRoster()]
    state.applyChannelRoster(engine.rosterSnapshot)
    state.handleRecordingPreparing()
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(state.selectedConversationID, lena.id)
    XCTAssertTrue(state.hasOpenChannel)
    XCTAssertTrue(engine.toggledDigits.isEmpty)
    state.finishControllerRecording()
  }

  func testFreshEmptyControllerRosterOverridesOlderBusOpenPaintForCaptureFocus() async throws {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    let oldDelivery = OverlayChannelDelivery(
      channel: "2", agent: "Lena", deliveryID: "old", stage: .received, isOpen: true)
    state.applyChannelDelivery([oldDelivery])
    state.selectConversation(lena.id)
    XCTAssertTrue(state.hasOpenChannel, "old observer paint remains explicit")
    engine.rosterSnapshot = []
    state.handleRecordingPreparing()
    for _ in 0..<10 { await Task.yield() }
    XCTAssertTrue(state.showsMyDictation, "current controller ownership decides this capture")
    XCTAssertEqual(state.channelDelivery, [oldDelivery], "focus does not rewrite bus evidence")
    XCTAssertTrue(engine.toggledDigits.isEmpty)
    state.finishControllerRecording()
  }

  func testFreshActiveRosterOpensExactAgentInsteadOfOrdinaryCanvas() async throws {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    engine.rosterSnapshot = [navigationRoster()]
    state.handleRecordingPreparing()
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(state.selectedConversationID, lena.id)
    XCTAssertTrue(state.hasOpenChannel)
    state.finishControllerRecording()
  }

  func testLateCaptureRosterDoesNotStealManualConversationSelection() async throws {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena, astra]))
    state.applyChannelRoster([navigationRoster()])
    let requested = expectation(description: "old roster read started")
    var response: CheckedContinuation<[CsChannelRosterState], Never>?
    engine.rosterSnapshotHandler = {
      await withCheckedContinuation {
        response = $0
        requested.fulfill()
      }
    }
    state.handleRecordingPreparing()
    await fulfillment(of: [requested], timeout: 1)
    state.selectConversation(astra.id)
    response?.resume(returning: [])
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(state.selectedConversationID, astra.id)
    state.finishControllerRecording()
  }

  func testLatePreviousCaptureRosterCannotReplaceSuccessorChannel() async throws {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let lena = try navigationConversation()
    let astra = try navigationConversation(channel: "3", session: "astra", lease: "b")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena, astra]))
    state.applyChannelRoster([navigationRoster()])
    var responses: [CheckedContinuation<[CsChannelRosterState], Never>] = []
    let first = expectation(description: "first capture roster")
    let second = expectation(description: "successor capture roster")
    engine.rosterSnapshotHandler = {
      await withCheckedContinuation {
        responses.append($0)
        if responses.count == 1 { first.fulfill() } else { second.fulfill() }
      }
    }
    state.handleRecordingPreparing()
    await fulfillment(of: [first], timeout: 1)
    state.finishControllerRecording()
    state.handleRecordingPreparing()
    await fulfillment(of: [second], timeout: 1)
    responses[1].resume(returning: [navigationRoster(channel: "3", session: "astra")])
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(state.selectedConversationID, astra.id)
    responses[0].resume(returning: [])
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(state.selectedConversationID, astra.id)
    XCTAssertTrue(state.hasOpenChannel)
    state.finishControllerRecording()
  }

  func testStartedCaptureRefreshesRosterAfterOptimisticPreparingSawOpenChannel() async throws {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    engine.rosterSnapshot = [navigationRoster()]
    state.applyChannelRoster(engine.rosterSnapshot)
    state.handleRecordingPreparing()
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(state.selectedConversationID, lena.id)
    engine.rosterSnapshot = []
    state.handleRecordingStarted()
    for _ in 0..<10 { await Task.yield() }
    XCTAssertTrue(
      state.showsMyDictation, "admitted ordinary capture follows the closed controller roster")
    XCTAssertFalse(state.hasOpenChannel)
    XCTAssertTrue(engine.toggledDigits.isEmpty, "presentation never closes the recorder itself")
    XCTAssertEqual(state.conversations.map(\.id), [lena.id])
    state.finishControllerRecording()
  }

  func testProductionLifecycleReturnsFromHistoryToExpandedDictationInTheSamePanel() async throws {
    for monitor in [false, true] {
      let engine = OverlayStateTestEngine()
      let state = OverlayState()
      let panel = NSPanel()
      var factories = 0
      var presented: [NSPanel] = []
      let controller = OverlayController(
        state: state, engine: engine,
        overlayEnabledProvider: { true }, assistiveStatusProvider: { false },
        panelFactory: { _, _ in
          factories += 1
          return panel
        },
        orderPanelFront: { presented.append($0) }, orderPanelOut: { _ in })
      defer {
        state.finishControllerRecording()
        panel.orderOut(nil)
      }
      let lena = try navigationConversation()
      state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
      engine.rosterSnapshot = [navigationRoster()]
      state.applyChannelRoster(engine.rosterSnapshot)
      if monitor { state.showAgentMonitor() } else { state.selectConversation(lena.id) }
      controller.show()
      let beforePreparing = presented.count

      // Keep the actual callbacks installed in AppModel.swift. Replacing them
      // with showForRecording would miss composition/lifecycle regressions.
      state.handleRecordingPreparing()
      for _ in 0..<10 { await Task.yield() }
      XCTAssertGreaterThan(presented.count, beforePreparing)
      XCTAssertFalse(state.showsMyDictation, "the old controller roster still owns capture")
      let beforeStarted = presented.count
      engine.rosterSnapshot = []
      state.handleRecordingStarted()
      for _ in 0..<10 { await Task.yield() }
      XCTAssertGreaterThan(presented.count, beforeStarted)
      XCTAssertEqual(factories, 1, "ordinary admission reuses the existing panel")
      XCTAssertTrue(presented.allSatisfy { $0 === panel })
      XCTAssertTrue(state.transcriptOverlayEnabled)
      XCTAssertTrue(state.expandedByDefault)
      XCTAssertFalse(state.isCollapsed)
      XCTAssertTrue(state.showsMyDictation)
      XCTAssertFalse(state.showsAgentMonitor)
      XCTAssertNil(state.selectedConversationID)
      XCTAssertFalse(state.hasOpenChannel)
      XCTAssertEqual(engine.startedRecordingCount, 0, "presentation never starts a recorder")
      XCTAssertTrue(engine.toggledDigits.isEmpty)

      state.selectConversation(lena.id)
      let focus = state.conversationFocusRevision
      state.handleRecordingPreparing()
      state.handleRecordingStarted()
      for _ in 0..<10 { await Task.yield() }
      XCTAssertEqual(state.selectedConversationID, lena.id)
      XCTAssertEqual(state.conversationFocusRevision, focus)
      withExtendedLifetime(controller) {}
    }
  }

  func testProductionLifecycleRetainsChannelAssistiveAndDisabledOverlayControls() async throws {
    for control in ["channel", "assistive", "disabled"] {
      let engine = OverlayStateTestEngine()
      let state = OverlayState()
      var presented = 0
      var factories = 0
      let controller = OverlayController(
        state: state, engine: engine,
        overlayEnabledProvider: { control != "disabled" },
        assistiveStatusProvider: { control == "assistive" },
        panelFactory: { _, _ in
          factories += 1
          return NSPanel()
        },
        orderPanelFront: { _ in presented += 1 }, orderPanelOut: { _ in })
      defer { state.finishControllerRecording() }
      let lena = try navigationConversation()
      state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
      state.selectConversation(lena.id)
      if control == "channel" {
        engine.rosterSnapshot = [navigationRoster()]
        state.applyChannelRoster(engine.rosterSnapshot)
      } else if control == "assistive" {
        controller.handleIndicatorModeChange(.assistive)
      }
      state.handleRecordingPreparing()
      state.handleRecordingStarted()
      for _ in 0..<10 { await Task.yield() }
      if control == "channel" {
        XCTAssertEqual(state.selectedConversationID, lena.id)
        XCTAssertTrue(state.hasOpenChannel)
        XCTAssertGreaterThan(presented, 0)
        XCTAssertEqual(factories, 1)
      } else if control == "assistive" {
        // An Agent take keeps the panel: its words and send countdown live
        // there until the turn opens (Maciej, 2026-10-14).
        XCTAssertGreaterThan(presented, 0)
        XCTAssertEqual(factories, 1)
        XCTAssertEqual(state.selectedConversationID, lena.id)
        XCTAssertEqual(state.indicatorMode, .assistive)
      } else {
        XCTAssertEqual(presented, 0)
        XCTAssertEqual(factories, 0)
        XCTAssertTrue(state.showsMyDictation)
        XCTAssertFalse(state.transcriptOverlayEnabled)
      }
      XCTAssertEqual(engine.startedRecordingCount, 0)
      XCTAssertTrue(engine.toggledDigits.isEmpty)
      withExtendedLifetime(controller) {}
    }
  }

  func testDuplicateStartedCallbackPreservesManualSelectionAfterOrdinaryHandover() async throws {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    for _ in 0..<10 { await Task.yield() }
    XCTAssertTrue(state.showsMyDictation)
    state.selectConversation(lena.id)
    state.handleRecordingStarted()
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(state.selectedConversationID, lena.id)
    state.finishControllerRecording()
  }

  func testDuplicateLifecycleDoesNotSelectDictationRepeatedly() throws {
    let state = OverlayState()
    let lena = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
    state.selectConversation(lena.id)
    state.handleRecordingPreparing()
    let focus = state.conversationFocusRevision
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    state.handleRecordingStarted()
    XCTAssertEqual(state.conversationFocusRevision, focus)
    XCTAssertTrue(state.showsMyDictation)
    state.finishControllerRecording()
  }

  func testRepeatedPreparingPreservesManuallyViewedHistoryWithinSameCapture() throws {
    for started in [false, true] {
      let state = OverlayState()
      let lena = try navigationConversation()
      state.applyConversationSnapshot(.init(deliveries: [], conversations: [lena]))
      state.handleRecordingPreparing()
      if started { state.handleRecordingStarted() }
      XCTAssertTrue(state.showsMyDictation)
      state.selectConversation(lena.id)
      let focus = state.conversationFocusRevision
      state.handleRecordingPreparing()
      XCTAssertEqual(state.selectedConversationID, lena.id)
      XCTAssertEqual(state.conversationFocusRevision, focus)
      XCTAssertTrue(state.recording, "history selection does not stop the existing capture")
      state.finishControllerRecording()
    }
  }

  func testOpeningChannelBeforeObserverSnapshotWaitsForExactSession() throws {
    let state = OverlayState()
    let old = try navigationConversation(session: "old-session", lease: "b")
    let current = try navigationConversation()
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [old]))
    state.applyChannelRoster([navigationRoster()])
    XCTAssertTrue(state.showsAgentMonitor)
    XCTAssertNil(
      state.selectedConversationID, "an old owner on the same digit cannot become the active view")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [old, current]))
    XCTAssertEqual(state.selectedConversationID, current.id)
    XCTAssertFalse(state.showsAgentMonitor)
  }

  func testClosingPendingChannelOrExplicitReviewCancelsLateAutomaticSelection() throws {
    for explicitlyChooseMonitor in [false, true] {
      let state = OverlayState()
      state.applyChannelRoster([navigationRoster()])
      if explicitlyChooseMonitor {
        state.showAgentMonitor()
      } else {
        state.applyChannelRoster([navigationRoster(open: false)])
      }
      state.applyConversationSnapshot(
        .init(deliveries: [], conversations: [try navigationConversation()]))
      XCTAssertNil(state.selectedConversationID)
      XCTAssertTrue(state.showsAgentMonitor)
    }
  }

  func testRebindingAnOpenChannelFollowsNewOwnerWithoutRelabelingHistory() throws {
    let state = OverlayState()
    let original = try navigationConversation()
    let replacement = try navigationConversation(session: "replacement-session", lease: "b")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [original, replacement]))
    state.applyChannelRoster([navigationRoster()])
    XCTAssertEqual(state.selectedConversationID, original.id)
    state.applyChannelRoster([navigationRoster(session: "replacement-session")])
    XCTAssertEqual(state.selectedConversationID, replacement.id)
    XCTAssertEqual(state.conversations.first, original)
  }

  func testSimultaneousChannelsOpenAggregateConversationWithoutArbitraryRecipient() throws {
    let state = OverlayState()
    let all = OverlayConversation(id: "0", channel: "0", name: "All", owner: nil, messages: [])
    state.applyConversationSnapshot(
      .init(deliveries: [], conversations: [all, try navigationConversation()]))
    state.applyChannelRoster([
      navigationRoster(), navigationRoster(channel: "3", session: "astra-session"),
    ])
    XCTAssertEqual(state.selectedConversationID, "0")
  }

  func testNewestMessagesAppearLastAndFivePhysicalOccurrencesRemainDistinct() throws {
    var bus = OverlayChannelDelivery.Bus()
    for index in 0..<5 {
      bus.consume([
        "schema": "codescribe.transcript-evidence.v1",
        "session_id": "agent-channel-2-test-\(index)",
        "occurrence_session_id": "agent-channel-2-test-\(index)",
        "capture_epoch": 1, "sample_start": index * 3200, "sample_end": index * 3200 + 1600,
        "document_index": 0, "reducer_revision": index + 1, "sequence": index + 1,
        "reducer_action": "record_ledger_terminal_seal", "audience": "Lena", "rendered_text": "Iwo",
        "recipients": [
          [
            "provider": "codex", "provider_session_id": "lena-session",
            "lease_id": String(repeating: "a", count: 32), "channel": "2", "name": "Lena",
          ]
        ],
      ])
    }
    let all = try XCTUnwrap(bus.conversations(busPath: "/fixture/bus").first { $0.channel == "2" })
    XCTAssertEqual(all.messages.count, 5)
    XCTAssertEqual(Set(all.messages.flatMap { $0.occurrenceIDs ?? [] }).count, 5)
    let view = OverlayConversationView(
      conversation: all, palette: .dark, topInset: 50,
      bottomInset: 20, pendingControls: [], controlErrors: [:], onControl: { _, _ in },
      draft: .constant(""), sending: false, sendError: nil, onSend: {})
    XCTAssertEqual(view.orderedMessages.map(\.order), [1, 2, 3, 4, 5])
    XCTAssertEqual(Set(view.orderedMessages.map(\.id)).count, 5)
    XCTAssertEqual(view.orderedMessages.map(\.text), Array(repeating: "Iwo", count: 5))
    XCTAssertEqual(
      all.messages.map(\.order), [1, 2, 3, 4, 5],
      "presentation must not reorder the canonical observer")
  }

  @MainActor
  func testTextPublicationRetainsDraftOnFailureAndClearsOnlyPublishedBytes() async throws {
    let state = OverlayState()
    let owner = try XCTUnwrap(
      OverlayConversationOwner(row: [
        "provider": "codex", "provider_session_id": "agent-a",
        "lease_id": String(repeating: "a", count: 32), "channel": "2", "name": "Lena",
      ]))
    let conversation = OverlayConversation(
      id: owner.id, channel: "2", name: "Lena", owner: owner, messages: [])
    state.applyChannelRoster([navigationRoster(session: "agent-a")])
    state.applyConversationSnapshot(
      OverlayChannelDeliverySnapshot(deliveries: [], conversations: [conversation]))
    state.conversationDrafts[owner.id] = "Pierwszy szkic"
    state.publishConversationText = { _, _, _, _ in throw CocoaError(.fileWriteUnknown) }
    await state.sendConversationText(conversation)
    XCTAssertEqual(state.conversationDrafts[owner.id], "Pierwszy szkic")
    XCTAssertNotNil(state.textMessageErrors[owner.id])
    XCTAssertTrue(state.pendingTextMessages.isEmpty)
    state.publishConversationText = { recipient, text, _, peers in
      XCTAssertEqual(recipient?.id, owner.id)
      XCTAssertTrue(peers.isEmpty, "An ordinary send has no sync co-addressing")
      XCTAssertEqual(text, "Pierwszy szkic")
      state.conversationDrafts[owner.id] = "Nowszy szkic"
      return .empty
    }
    await state.sendConversationText(conversation)
    XCTAssertEqual(state.conversationDrafts[owner.id], "Nowszy szkic")
    XCTAssertNil(state.textMessageErrors[owner.id])
    state.publishConversationText = { _, _, _, _ in .empty }
    await state.sendConversationText(conversation)
    XCTAssertEqual(state.conversationDrafts[owner.id], "")
    let focus = state.conversationFocusRevision
    state.applyConversationSnapshot(
      OverlayChannelDeliverySnapshot(deliveries: [], conversations: [conversation]))
    state.selectConversation(conversation.id)
    XCTAssertGreaterThan(state.conversationFocusRevision, focus)
  }

  @MainActor
  func testBroadcastComposerRetainsFailureAndNewerDraft() async {
    let state = OverlayState()
    let conversation = OverlayConversation(
      id: "0", channel: "0", name: "All", owner: nil, messages: [])
    state.applyConversationSnapshot(
      OverlayChannelDeliverySnapshot(deliveries: [], conversations: [conversation]))
    state.conversationDrafts["0"] = "Do wszystkich"
    state.publishConversationText = { owner, _, _, _ in
      XCTAssertNil(owner)
      throw CocoaError(.fileWriteUnknown)
    }
    await state.sendConversationText(conversation)
    XCTAssertEqual(state.conversationDrafts["0"], "Do wszystkich")
    XCTAssertNotNil(state.textMessageErrors["0"])
    state.publishConversationText = { owner, text, _, peers in
      XCTAssertNil(owner)
      XCTAssertTrue(peers.isEmpty, "Broadcast must not inherit a sync cohort")
      XCTAssertEqual(text, "Do wszystkich")
      state.conversationDrafts["0"] = "Nowy szkic"
      return .empty
    }
    await state.sendConversationText(conversation)
    XCTAssertEqual(state.conversationDrafts["0"], "Nowy szkic")
    XCTAssertNil(state.textMessageErrors["0"])
    state.publishConversationText = { _, _, _, _ in .empty }
    await state.sendConversationText(conversation)
    XCTAssertEqual(state.conversationDrafts["0"], "")
    XCTAssertTrue(state.pendingTextMessages.isEmpty)
  }

  func testDecodeBusTextPublicationExtractsRecipientsAndSkippedFromMessagePublishedJSON() throws {
    let payload = """
      {"kind":"other_diagnostic","ignored":true}
      {"kind":"message_published","hold_until":"2026-11-04T02:00:05.000000+00:00","message_id":"0123456789abcdef01234567","recipients":[{"channel":"1","audience":"as","name":"as","provider":"claude","provider_session_id":"sess-as","lease_id":"11111111111111111111111111111111","bus":"/tmp/bus.jsonl","broadcast":"on"}],"skipped":[{"channel":"2","reason":"not_listening","audience":"beta","name":"beta","provider":"codex","provider_session_id":"sess-beta","lease_id":"22222222222222222222222222222222","bus":"/tmp/bus.jsonl"}]}

      """
    let publication = RealAgentBridgeInstaller.decodeBusTextPublication(
      from: Data(payload.utf8))
    XCTAssertEqual(publication.messageID, "0123456789abcdef01234567")
    XCTAssertEqual(publication.holdUntil, "2026-11-04T02:00:05.000000+00:00")
    XCTAssertEqual(publication.recipients.count, 1)
    XCTAssertEqual(publication.recipients.first?.name, "as")
    XCTAssertEqual(publication.recipients.first?.channel, "1")
    XCTAssertEqual(publication.recipients.first?.provider, "claude")
    XCTAssertEqual(publication.recipients.first?.providerSessionID, "sess-as")
    XCTAssertEqual(
      publication.recipients.first?.leaseID, "11111111111111111111111111111111")
    XCTAssertEqual(publication.skipped.count, 1)
    let skipped = try XCTUnwrap(publication.skipped.first)
    XCTAssertEqual(skipped.channel, "2")
    XCTAssertEqual(skipped.reason, "not_listening")
    XCTAssertEqual(skipped.reasonText, String(localized: "not listening"))
    XCTAssertEqual(skipped.displayName, "beta")
    XCTAssertEqual(skipped.owner?.name, "beta")
    XCTAssertEqual(skipped.owner?.channel, "2")
    XCTAssertEqual(skipped.owner?.leaseID, "22222222222222222222222222222222")
    XCTAssertEqual(
      RealAgentBridgeInstaller.decodeBusTextPublication(from: Data()),
      .empty)
  }

  @MainActor
  func testBroadcastSendConversationTextClearsDraftAndSurfacesSkippedRecipients() async throws {
    let state = OverlayState()
    let conversation = OverlayConversation(
      id: "0", channel: "0", name: "All", owner: nil, messages: [])
    state.applyConversationSnapshot(
      OverlayChannelDeliverySnapshot(deliveries: [], conversations: [conversation]))
    state.conversationDrafts["0"] = "Broadcast with skipped recipient"
    let skippedBeta = AgentBusSkippedRecipient(
      channel: "2",
      reason: "not_listening",
      audience: "beta",
      name: "beta",
      provider: "codex",
      providerSessionID: "sess-beta",
      leaseID: String(repeating: "b", count: 32),
      bus: "/tmp/bus.jsonl")
    let skippedGamma = AgentBusSkippedRecipient(
      channel: "4",
      reason: "stale_lease",
      audience: "gamma",
      name: nil)
    let messageID = "abcdef0123456789abcdef01"
    state.publishConversationText = { owner, text, _, peers in
      XCTAssertNil(owner)
      XCTAssertEqual(text, "Broadcast with skipped recipient")
      XCTAssertTrue(peers.isEmpty)
      return AgentBusTextPublication(
        messageID: messageID,
        holdUntil: nil,
        recipients: [],
        skipped: [skippedBeta, skippedGamma])
    }
    await state.sendConversationText(conversation)
    XCTAssertEqual(state.conversationDraft(for: "0"), "")
    XCTAssertEqual(state.publishedMessageSkips[messageID], [skippedBeta, skippedGamma])
    let beta = String(
      localized: "Skipped \("beta") (channel \("2")): \(String(localized: "not listening"))")
    let gamma = String(
      localized:
        "Skipped \("gamma") (channel \("4")): \(String(localized: "connection out of date"))")
    XCTAssertEqual(state.textMessageErrors["0"], "\(beta); \(gamma)")
    // The helper's raw code never reaches the screen.
    XCTAssertFalse(try XCTUnwrap(state.textMessageErrors["0"]).contains("stale_lease"))
    XCTAssertFalse(try XCTUnwrap(state.textMessageErrors["0"]).contains("not_listening"))
  }

  func testSkippedRecipientWithoutNameFallsBackToLocalizedChannelAndUnknownReasonIsSkipped() {
    let nameless = AgentBusSkippedRecipient(channel: "7", reason: "some_new_code")
    XCTAssertEqual(nameless.displayName, String(localized: "channel \("7")"))
    XCTAssertEqual(nameless.reasonText, String(localized: "skipped"))
    XCTAssertEqual(
      OverlayState.formatSkippedRecipientsNotice([nameless]),
      String(
        localized:
          "Skipped \(String(localized: "channel \("7")")) (channel \("7")): \(String(localized: "skipped"))"
      ))
  }

  func testSelectingConversationExpandsTheCanvasWithoutChangingCapture() {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    state.applyConversationSnapshot(
      .init(
        deliveries: [],
        conversations: [
          OverlayConversation(id: "0", channel: "0", name: "All", owner: nil, messages: [])
        ]))
    XCTAssertTrue(state.isCollapsed)
    state.selectConversation("0")
    XCTAssertFalse(state.isCollapsed, "a chosen conversation must actually open on the canvas")
    XCTAssertEqual(state.selectedConversation?.id, "0")
    XCTAssertTrue(engine.toggledDigits.isEmpty)
    XCTAssertEqual(engine.startedRecordingCount, 0)
  }

  func testViewingConversationRetainsLiveCaptureAndDictationDraft() throws {
    let engine = OverlayStateTestEngine()
    let state = OverlayState.previewListening()
    state.engine = engine
    state.revisionDraft = "Mój niezapisany szkic"
    var stopped = false
    engine.onStopRecording = { stopped = true }
    let all = OverlayConversation(id: "0", channel: "0", name: "All", owner: nil, messages: [])
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [all]))
    state.selectConversation("0")
    state.selectConversation(nil)
    XCTAssertTrue(state.showsMyDictation)
    XCTAssertEqual(state.mode, .listening)
    XCTAssertEqual(state.revisionDraft, "Mój niezapisany szkic")
    XCTAssertEqual(engine.startedRecordingCount, 0)
    XCTAssertFalse(stopped)
    XCTAssertTrue(engine.toggledDigits.isEmpty)
    XCTAssertTrue(engine.revisionRequests.isEmpty)
    XCTAssertEqual(engine.pasteCallCount, 0)
  }

  func testOffscreenReplyStaysUnreadUntilExpandedConversationIsVisible() throws {
    let state = OverlayState()
    var bus = OverlayChannelDelivery.Bus()
    bus.consume([
      "schema": "codescribe.agent-reply.v1", "kind": "agent_reply",
      "reply_id": String(repeating: "d", count: 24), "text": "Odpowiedź",
      "provider": "codex", "provider_session_id": "agent-a",
      "lease_id": String(repeating: "a", count: 32), "channel": "2", "name": "Lena",
      "association": "unsolicited",
    ])
    let snapshot = OverlayChannelDeliverySnapshot(
      deliveries: [], conversations: bus.conversations(busPath: "/fixture/bus"))
    state.applyConversationSnapshot(snapshot)
    let named = try XCTUnwrap(snapshot.conversations.first { $0.channel == "2" })
    state.selectConversation(named.id)
    XCTAssertEqual(state.unreadReplies(in: named), 1, "selection while hidden is not reading")
    if state.isCollapsed { state.setPresentationMode(.expanded) }
    state.setConversationVisible(true)
    XCTAssertEqual(state.unreadReplies(in: named), 0)
    XCTAssertTrue(state.pendingReplyControls.isEmpty, "reading does not request playback")
  }

  /// Founder, 2026-10-15: unread behaves like a messaging app across a
  /// relaunch. History keeps its read marks; a reply that arrived while the
  /// app was closed is still unread.
  func testReadMarksSurviveRelaunchAndRepliesWhileClosedStayUnread() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("overlay-read-state-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var bus = OverlayChannelDelivery.Bus()
    func reply(_ letter: Character) {
      let id = String(repeating: letter, count: 24)
      bus.consume([
        "schema": "codescribe.agent-reply.v1", "kind": "agent_reply",
        "reply_id": id, "text": "Odpowiedź \(letter)",
        "provider": "codex", "provider_session_id": "agent-a",
        "lease_id": String(repeating: "a", count: 32), "channel": "2", "name": "Lena",
        "association": "unsolicited",
      ])
    }
    func snapshot() -> OverlayChannelDeliverySnapshot {
      .init(deliveries: [], conversations: bus.conversations(busPath: "/fixture/bus"))
    }
    func lena() throws -> OverlayConversation {
      try XCTUnwrap(snapshot().conversations.first { $0.channel == "2" })
    }

    // No stored marks yet: the history already on screen is adopted as read.
    reply("b")
    let first = OverlayState()
    first.restoreReadState(cacheRoot: root)
    first.applyConversationSnapshot(snapshot())
    XCTAssertEqual(first.unreadReplies(in: try lena()), 0)

    reply("c")
    first.applyConversationSnapshot(snapshot())
    XCTAssertEqual(first.unreadReplies(in: try lena()), 1)
    first.selectConversation(try lena().id)
    if first.isCollapsed { first.setPresentationMode(.expanded) }
    first.setConversationVisible(true)
    XCTAssertEqual(first.unreadReplies(in: try lena()), 0)
    XCTAssertEqual(OverlayReadStateStore.load(cacheRoot: root), Set(try lena().replyIDs))
    let attributes = try FileManager.default.attributesOfItem(
      atPath: OverlayReadStateStore.url(cacheRoot: root).path)
    XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    // The marks sit directly in the high-churn folder, not under a bridge runtime.
    XCTAssertEqual(
      OverlayReadStateStore.url(cacheRoot: root),
      root.appendingPathComponent("overlay-read-state.v1.json"))

    // The app is closed while one more reply lands on the bus.
    reply("e")
    let relaunched = OverlayState()
    relaunched.restoreReadState(cacheRoot: root)
    relaunched.applyConversationSnapshot(snapshot())
    XCTAssertEqual(
      relaunched.unreadReplies(in: try lena()), 1, "only the reply that came while closed")

    // A mark outlives its reply leaving the retained snapshot.
    relaunched.applyConversationSnapshot(.init(deliveries: [], conversations: []))
    relaunched.applyConversationSnapshot(snapshot())
    XCTAssertEqual(relaunched.unreadReplies(in: try lena()), 1)
  }

  func testBroadcastMicrophoneUsesDigitZeroWithoutAnAgentLease() async {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let broadcast = OverlayConversation(
      id: "0", channel: "0", name: "All", owner: nil, messages: [])
    let closed = CsChannelRosterState(
      channel: "0", audience: "*", provider: "", providerSessionId: "",
      open: false, loud: false, autosealDeadlineUnixMs: nil, followerAlive: false,
      unreadSinceUnixMs: nil)
    state.applyChannelRoster([closed])
    engine.rosterSnapshot = [
      CsChannelRosterState(
        channel: "0", audience: "*", provider: "", providerSessionId: "",
        open: true, loud: false, autosealDeadlineUnixMs: nil, followerAlive: false,
        unreadSinceUnixMs: nil)
    ]
    XCTAssertTrue(state.canToggleConversationMicrophone(broadcast))
    await state.toggleConversationMicrophone(broadcast)
    XCTAssertEqual(engine.toggledDigits, [0])
    XCTAssertTrue(state.conversationMicrophoneOpen(broadcast))
    let privateUnbound = OverlayConversation(
      id: "3", channel: "3", name: "Other", owner: nil, messages: [])
    XCTAssertFalse(state.canToggleConversationMicrophone(privateUnbound))
    await state.toggleConversationMicrophone(privateUnbound)
    XCTAssertEqual(engine.toggledDigits, [0])
  }

  func testRosterToggleUsesEngineOnceAndRefreshesItsOpenState() async {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    state.applyChannelDelivery([
      .init(channel: "2", agent: "miron", deliveryID: nil, stage: nil, isOpen: false)
    ])
    engine.rosterSnapshot = [
      .init(
        channel: "2", audience: "miron", provider: "codex", providerSessionId: "miron-session",
        open: true, loud: false,
        autosealDeadlineUnixMs: nil, followerAlive: true, unreadSinceUnixMs: nil)
    ]

    await state.toggleAgentChannel(2)

    XCTAssertEqual(engine.toggledDigits, [2])
    XCTAssertTrue(state.channelHudStates["2"]?.open == true)
    XCTAssertTrue(state.hasOpenChannel)
    XCTAssertNil(state.channelToggleError)
  }

  /// Maciej (2026-10-17): a microphone click in the open agent list keeps the
  /// list; the same channel opened from elsewhere still follows its chat.
  func testAgentListMicrophoneClickKeepsTheListOpen() async throws {
    for keepsAgentList in [true, false] {
      let engine = OverlayStateTestEngine()
      engine.rosterSnapshot = [
        .init(
          channel: "2", audience: "miron", provider: "codex", providerSessionId: "miron-session",
          open: true, loud: false,
          autosealDeadlineUnixMs: nil, followerAlive: true, unreadSinceUnixMs: nil)
      ]
      let state = OverlayState()
      state.engine = engine
      let owner = try XCTUnwrap(
        OverlayConversationOwner(row: [
          "provider": "codex", "provider_session_id": "miron-session",
          "lease_id": String(repeating: "cd", count: 16), "name": "miron", "channel": "2",
        ]))
      let agent = OverlayConversation(
        id: owner.id, channel: "2", name: "miron", owner: owner, messages: [])
      state.applyConversationSnapshot(.init(deliveries: [], conversations: [agent]))
      state.showAgentMonitor()
      XCTAssertTrue(state.showsAgentMonitor)

      await state.toggleAgentChannel(2, keepsAgentList: keepsAgentList)

      XCTAssertTrue(state.channelHudStates["2"]?.open == true)
      if keepsAgentList {
        XCTAssertTrue(state.showsAgentMonitor, "the list stays for the next click")
        XCTAssertNotEqual(state.selectedConversationID, agent.id)
      } else {
        XCTAssertFalse(state.showsAgentMonitor, "a toggle from elsewhere follows the chat")
        XCTAssertEqual(state.selectedConversationID, agent.id)
      }
    }
  }

  func testFailedRosterToggleRetainsStateAndReportsError() async {
    let engine = OverlayStateTestEngine()
    engine.toggleFailure = NSError(
      domain: "Channel test", code: 1,
      userInfo: [NSLocalizedDescriptionKey: "Controller unavailable"])
    let state = OverlayState()
    state.engine = engine
    state.applyChannelDelivery([
      .init(channel: "3", agent: "roman", deliveryID: nil, stage: nil, isOpen: false)
    ])

    await state.toggleAgentChannel(3)

    XCTAssertEqual(engine.toggledDigits, [3])
    XCTAssertFalse(state.hasOpenChannel, "a failed click cannot optimistically open a channel")
    XCTAssertTrue(state.channelHudStates.isEmpty)
    XCTAssertEqual(state.channelToggleError, "Controller unavailable")
  }

  func testPendingChannelToggleRejectsSecondClickUntilControllerReceipt() async throws {
    let engine = OverlayStateTestEngine()
    var resume: CheckedContinuation<Void, Never>?
    engine.toggleHandler = { await withCheckedContinuation { resume = $0 } }
    engine.rosterSnapshot = [
      .init(
        channel: "3", audience: "astra", provider: "codex", providerSessionId: "session",
        open: true, loud: false, autosealDeadlineUnixMs: nil, followerAlive: true,
        unreadSinceUnixMs: nil)
    ]
    let state = OverlayState()
    state.engine = engine
    let first = Task { await state.toggleAgentChannel(3) }
    for _ in 0..<50 {
      if resume != nil { break }
      await Task.yield()
    }
    let continuation = try XCTUnwrap(resume)
    XCTAssertEqual(state.pendingChannelToggles, ["3"])
    XCTAssertFalse(state.hasOpenChannel, "pending commands cannot optimistically claim capture")
    await state.toggleAgentChannel(3)
    XCTAssertEqual(engine.toggledDigits, [3])
    continuation.resume()
    await first.value
    XCTAssertTrue(state.pendingChannelToggles.isEmpty)
    XCTAssertTrue(state.channelHudStates["3"]?.open == true)
  }

  func testAgentOnlyMeasuredLevelsDoNotChangeDictationDocumentPhase() {
    let state = OverlayState.previewFormatted()
    let text = state.activeText
    let mode = state.mode
    let roster = CsChannelRosterState(
      channel: "3", audience: "astra", provider: "codex", providerSessionId: "session",
      open: true, loud: false, autosealDeadlineUnixMs: nil, followerAlive: true,
      unreadSinceUnixMs: nil)
    state.applyChannelRoster([roster])
    XCTAssertFalse(state.recording)
    XCTAssertTrue(state.audioCaptureActive)
    state.applyAudioLevel(0.03)
    XCTAssertNotNil(state.levelMeter.gain)
    XCTAssertEqual(state.mode, mode)
    XCTAssertEqual(state.activeText, text)

    var closed = roster
    closed.open = false
    state.applyChannelRoster([closed])
    XCTAssertFalse(state.audioCaptureActive)
    XCTAssertNil(state.levelMeter.gain)
    state.applyAudioLevel(0.9)
    XCTAssertNil(state.levelMeter.gain, "late blocks cannot paint a closed channel")
    state.applyChannelRoster([roster])
    XCTAssertNil(state.levelMeter.gain, "reopening cannot inherit a previous capture's gain")
  }

  func testDictationStopKeepsMeasuredLevelWhileAgentCaptureRemainsOpen() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    state.applyChannelRoster([
      .init(
        channel: "3", audience: "astra", provider: "codex", providerSessionId: "session",
        open: true, loud: false, autosealDeadlineUnixMs: nil, followerAlive: true,
        unreadSinceUnixMs: nil)
    ])
    state.applyAudioLevel(0.03)
    let gain = state.levelMeter.gain
    state.finishControllerRecording()
    XCTAssertFalse(state.recording)
    XCTAssertTrue(state.audioCaptureActive)
    XCTAssertEqual(state.levelMeter.gain, gain)
    state.applyAudioLevel(0.3)
    XCTAssertGreaterThan(state.levelMeter.gain ?? 0, gain ?? 0)
    state.applyChannelRoster([])
    XCTAssertFalse(state.audioCaptureActive)
    XCTAssertNil(state.levelMeter.gain)
  }

  func testRosterSnapshotProjectsDeadAndUnknownFollowersWithoutGuessing() {
    let state = OverlayState()
    state.applyChannelRoster([
      .init(
        channel: "1", audience: "ada", provider: "claude",
        providerSessionId: "ada-session", open: false, loud: false,
        autosealDeadlineUnixMs: 1_700_000_000_000, followerAlive: false, unreadSinceUnixMs: nil),
      .init(
        channel: "2", audience: "miron", provider: "codex", providerSessionId: "miron-session",
        open: false, loud: false,
        autosealDeadlineUnixMs: nil, followerAlive: nil, unreadSinceUnixMs: nil),
    ])

    XCTAssertEqual(state.channelHudStates["1"]?.followerAlive, false)
    XCTAssertNil(state.channelHudStates["2"]?.followerAlive)
    XCTAssertEqual(
      state.channelHudStates["1"]?.autosealDeadline,
      Date(timeIntervalSince1970: 1_700_000_000))
    XCTAssertNil(state.channelHudStates["2"]?.autosealDeadline)
    XCTAssertTrue(state.channelDelivery.isEmpty, "there is no lease-backed mailbox row")
    XCTAssertEqual(state.visibleChannelRows.map(\.channel), ["1", "2"])
    XCTAssertEqual(state.visibleChannelRows.first?.agent, "ada")
    XCTAssertNil(
      state.visibleChannelRows.first?.stage, "the roster must not invent delivery evidence")
    let view = OverlayChannelStatusView(
      channels: state.visibleChannelRows, unavailable: false, palette: .dark, animates: false,
      hudStates: state.channelHudStates)
    XCTAssertTrue(view.hasDeadFollower(state.visibleChannelRows[0]))
    XCTAssertFalse(view.hasDeadFollower(state.visibleChannelRows[1]))
  }

  func testCompactPaintCannotAdmitCaptureOrMutateDocument() {
    let state = OverlayState()
    let initial = CsCompactProjection(
      sessionId: "A", captureEpoch: 7, sequence: 1, text: "", degraded: false, evidence: [])
    state.applyCompactProjection(initial)
    XCTAssertNil(state.compactProjection)
    state.handleRecordingPreparing()
    state.applyCompactProjection(initial)
    let warning = CsCompactProjection(
      sessionId: "A", captureEpoch: 7, sequence: 2, text: "…", degraded: true, evidence: [])
    state.applyCompactProjection(warning)
    XCTAssertEqual(state.compactProjection, warning)
    for stale in [
      initial,
      CsCompactProjection(
        sessionId: "A", captureEpoch: 8, sequence: 9, text: "bad epoch", degraded: false,
        evidence: []),
      CsCompactProjection(
        sessionId: "B", captureEpoch: 7, sequence: 9, text: "bad session", degraded: false,
        evidence: []),
    ] {
      state.applyCompactProjection(stale)
      XCTAssertEqual(state.compactProjection, warning)
    }
    XCTAssertNil(state.latestTranscriptProjection)
    XCTAssertTrue(state.formattedText.isEmpty)
    state.finishControllerRecording()
    state.handleRecordingPreparing()
    XCTAssertNil(state.compactProjection)
    state.applyCompactProjection(initial)
    state.applyCompactProjection(warning)
    XCTAssertNil(state.compactProjection)
    let successor = CsCompactProjection(
      sessionId: "B", captureEpoch: 1, sequence: 1, text: "", degraded: false, evidence: [])
    state.applyCompactProjection(successor)
    XCTAssertEqual(state.compactProjection, successor)
    state.finishControllerRecording()
  }

  func testListenerQueuesCompactPaintWithoutReinterpretation() async {
    let channel = AsyncStream<OverlayListenerEvent>.makeStream()
    let listener = DictationListener(continuation: channel.continuation)
    let paint = CsCompactProjection(
      sessionId: "A", captureEpoch: 7, sequence: 2, text: "…", degraded: true, evidence: [])
    listener.onCompactProjection(event: paint)
    channel.continuation.finish()
    var iterator = channel.stream.makeAsyncIterator()
    guard case .compactProjection(let received) = await iterator.next() else {
      return XCTFail("Missing compact projection")
    }
    XCTAssertEqual(received, paint)
  }

  /// Counterexample A at the Swift boundary: a refused Whisper alternative
  /// rides the compact paint as evidence and never reaches the canvas or the
  /// delivered text. The overlay shows no evidence; Voice Lab reviews it.
  func testUnanchoredEvidenceNeverReachesTheCanvasOrDelivery() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    projectText("Apple mówi tak", to: state, sessionId: "A")
    let alternative = CsUnanchoredEvidence(
      sampleStart: 16_000, sampleEnd: 32_000, text: "Whisper mówi inaczej",
      reason: "exclusive_tail_awaiting_whole_span")
    state.applyCompactProjection(
      CsCompactProjection(
        sessionId: "A", captureEpoch: 1, sequence: 1, text: "Apple mówi tak",
        degraded: false, evidence: [alternative]))
    XCTAssertEqual(state.canvasText, "Apple mówi tak", "evidence never enters the canvas")
    XCTAssertEqual(state.activeText, "Apple mówi tak", "nor the delivered text")
    projectText("Apple mówi tak", to: state, terminal: true, sessionId: "A")
    XCTAssertEqual(state.canvasText, "Apple mówi tak")
  }

  func testLivePaintOfFiveUncommittedRepeatedWordsIsNotDeliveryAuthority() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    projectText("Zatwierdzony dokument", to: state, sessionId: "five-word-review")
    var evidence: [CsUnanchoredEvidence] = []
    for index in 0..<5 {
      let start = UInt64(16_000 + index * 1600)
      evidence.append(
        CsUnanchoredEvidence(
          sampleStart: start, sampleEnd: start + 1600,
          text: "Iwo", reason: "slot_admission_rejected"))
    }
    state.applyCompactProjection(
      CsCompactProjection(
        sessionId: "five-word-review", captureEpoch: 1, sequence: 1,
        text: "Zatwierdzony dokument Iwo Iwo Iwo Iwo Iwo", degraded: true,
        evidence: evidence))
    XCTAssertEqual(state.canvasText, "Zatwierdzony dokument Iwo Iwo Iwo Iwo Iwo")
    XCTAssertEqual(
      state.activeText, "Zatwierdzony dokument", "live paint is not delivery authority")
    projectText("Zatwierdzony dokument", to: state, terminal: true, sessionId: "five-word-review")
    XCTAssertEqual(state.canvasText, "Zatwierdzony dokument")
    XCTAssertEqual(state.activeText, "Zatwierdzony dokument", "review is not delivery authority")
  }

  func testForensicTerminalReviewFencesForeignStaleAndRetiredPaint() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    projectText("Przyjęty tekst", to: state, sessionId: "review-owner")
    let unresolved = CsUnanchoredEvidence(
      sampleStart: 8_000, sampleEnd: 14_000, text: "Nierozstrzygnięte słowo",
      reason: "word_speech_unproven")
    state.applyCompactProjection(
      CsCompactProjection(
        sessionId: "review-owner", captureEpoch: 1, sequence: 1,
        text: "Przyjęty tekst", degraded: false, evidence: [unresolved]))
    projectText("Przyjęty tekst", to: state, terminal: true, sessionId: "review-owner")
    for (session, epoch) in [("foreign-capture", UInt64(1)), ("review-owner", UInt64(2))] {
      state.applyCompactProjection(
        CsCompactProjection(
          sessionId: session, captureEpoch: epoch, sequence: 2,
          text: "Nieuprawniona podmiana", degraded: false, evidence: []))
      XCTAssertTrue(state.terminal)
      XCTAssertFalse(state.recording)
      XCTAssertEqual(state.activeText, "Przyjęty tekst")
    }
    state.applyCompactProjection(
      CsCompactProjection(
        sessionId: "review-owner", captureEpoch: 1, sequence: 2,
        text: "Przyjęty tekst", degraded: false, evidence: []))
    state.applyCompactProjection(
      CsCompactProjection(
        sessionId: "review-owner", captureEpoch: 1, sequence: 1,
        text: "Przyjęty tekst", degraded: false, evidence: [unresolved]))
    XCTAssertTrue(state.terminal)
    XCTAssertFalse(state.recording)
    XCTAssertEqual(state.canvasText, "Przyjęty tekst")
    state.handleRecordingPreparing()
    projectText("Nowe nagranie", to: state, sessionId: "next-owner")
    state.applyCompactProjection(
      CsCompactProjection(
        sessionId: "review-owner", captureEpoch: 1, sequence: 3,
        text: "Poprzednie nagranie", degraded: false, evidence: [unresolved]))
    XCTAssertEqual(state.activeText, "Nowe nagranie")
  }

  private var nextProjectionSequence: UInt64 = 0

  func testListenerQueuesLifecycleEventsInCallbackOrder() async {
    let channel = AsyncStream<OverlayListenerEvent>.makeStream()
    let listener = DictationListener(continuation: channel.continuation)
    listener.onRecordingPreparing()
    listener.onRecordingStarted()
    listener.onRecordingFinalising()
    listener.onRecordingStopped()

    var iterator = channel.stream.makeAsyncIterator()
    guard case .recordingPreparing = await iterator.next() else {
      return XCTFail("preparing callback lost or reordered")
    }
    guard case .recordingStarted = await iterator.next() else {
      return XCTFail("started callback lost or reordered")
    }
    guard case .recordingFinalising = await iterator.next() else {
      return XCTFail("finalising callback lost or reordered")
    }
    guard case .recordingStopped = await iterator.next() else {
      return XCTFail("stopped callback lost or reordered")
    }
  }

  func testListenerCarriesTypedPresentationStatusWithoutTextParsing() async {
    let channel = AsyncStream<OverlayListenerEvent>.makeStream()
    let listener = DictationListener(continuation: channel.continuation)
    listener.onPresentationStatus(event: refusalStatus())

    var iterator = channel.stream.makeAsyncIterator()
    guard case .presentationStatus(let event) = await iterator.next() else {
      return XCTFail("typed presentation status callback was lost")
    }
    XCTAssertEqual(event.code, "admission_calibration_unusable")
    XCTAssertTrue(event.message.contains("Settings › Audio"))
  }

  /// Admit Rust-owned transcript truth through the same projection boundary as
  /// production. Tests may choose rendered documents; they do not replay the
  /// demolished Swift preview/final/patch reducer.
  private func projectText(
    _ text: String,
    to state: OverlayState,
    mode: String = "dictation",
    phase: String? = nil,
    canPaste: Bool = false,
    canInsert: Bool = false,
    canCopy: Bool? = nil,
    canRetranscribe: Bool = false,
    canFormat: Bool = false,
    canSendToAgent: Bool? = nil,
    terminal: Bool = false,
    lifecycleTerminal: Bool? = nil,
    delivery: CsTranscriptDelivery = .unattempted,
    includesWordEvidence: Bool = true,
    sessionId: String = "overlay-state-tests",
    reducerRevision: UInt64? = nil,
    reducerAction: String? = nil,
    manualEditReceipt: String? = nil,
    label: String? = nil,
    deliveryText: String? = nil,
    sealCoverage: CsProjectedSealCoverageReceipt? = nil,
    documentReceipt: CsManualDocumentRevisionReceipt? = nil,
    consultationPresentations: [CsProjectedConsultationPresentation] = []
  ) {
    nextProjectionSequence += 1
    let sequence = nextProjectionSequence
    let sampleStart = (sequence - 1) * 16_000
    let sampleEnd = sequence * 16_000
    let projectedPhase = phase ?? (terminal ? "formatted" : "listening")
    let action =
      reducerAction
      ?? (terminal
        ? (projectedPhase == "coverage_refused"
          ? "session_ended" : "record_ledger_terminal_seal")
        : "record_ledger_projection")
    let receipt = projectedAcousticReceipt(
      serial: "test-acoustic-\(sequence)",
      sessionId: sessionId,
      sampleStart: sampleStart,
      sampleEnd: sampleEnd,
      wordEvidence: includesWordEvidence ? ["test-word-evidence-\(sequence)"] : [],
      layerDecisions: ["test-layer-decision-\(sequence)"],
      sealReceipt: terminal && projectedPhase != "coverage_refused" ? "test-seal-\(sequence)" : nil,
      manualEditReceipt: manualEditReceipt
    )
    state.applyTranscriptProjection(
      transcriptProjection(
        sequence: sequence,
        emittedAt: "2026-08-25T00:00:00Z",
        sessionId: sessionId,
        renderedText: text,
        phase: projectedPhase,
        terminal: terminal,
        reducerAction: action,
        mode: mode,
        reducerRevision: reducerRevision,
        sampleStart: sampleStart,
        sampleEnd: sampleEnd,
        label: label,
        deliveryText: deliveryText,
        canPaste: canPaste,
        canInsert: canInsert,
        canCopy: canCopy,
        canRetranscribe: canRetranscribe,
        canFormat: canFormat,
        canSendToAgent: canSendToAgent ?? (terminal && !text.isEmpty),
        lifecycleTerminal: lifecycleTerminal ?? (terminal && action != "apply_manual_edit"),
        delivery: delivery,
        acousticReceipts: [receipt],
        documentRevisionReceipt: documentReceipt,
        sealCoverage: sealCoverage,
        consultationPresentations: consultationPresentations
      )
    )
  }

  /// UI-88: through a take the main thread sat 94-98% busy because every
  /// transcript tick re-ran the root overlay body, header, channel map and
  /// intercom included (Silver samples, 23 X). A tick may re-render the scoped
  /// slots that read the live transcript, never the root body.
  func testLiveTickDoesNotInvalidateTheOverlayRootBody() {
    let state = OverlayState()
    projectText("Dzień", to: state)
    let root = OSAllocatedUnfairLock(initialState: false)
    let rail = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking {
      _ = DictationOverlayView(state: state).body
    } onChange: {
      root.withLock { $0 = true }
    }
    withObservationTracking {
      _ = state.transcriptVersions
      _ = OverlayIntentRail.projectedIntents(for: state)
    } onChange: {
      rail.withLock { $0 = true }
    }
    projectText("Dzień dobry", to: state)
    XCTAssertTrue(rail.withLock { $0 }, "the tick must reach what reads the transcript")
    XCTAssertFalse(root.withLock { $0 }, "a live tick re-ran the root overlay body")
  }

  func testRepeatedProjectionDoesNotInvalidateUnchangedChrome() {
    let state = OverlayState()
    projectText("Dzień", to: state, reducerRevision: 7)
    let invalidated = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking {
      _ = state.transcriptMode
      _ = state.mode
      _ = state.revision
      _ = state.canPaste
      _ = state.canCopy
      _ = state.terminal
    } onChange: {
      invalidated.withLock { $0 = true }
    }
    projectText("Dzień dobry", to: state, reducerRevision: 7)
    XCTAssertEqual(state.formattedText, "Dzień dobry")
    XCTAssertFalse(invalidated.withLock { $0 }, "Unchanged chrome must not publish on a text tick")
    projectText("Dzień dobry!", to: state, reducerRevision: 8)
    XCTAssertTrue(invalidated.withLock { $0 }, "A real revision must still reach the chrome")
  }

  func testRepeatedIndicatorDoesNotInvalidateItsReaders() {
    let state = OverlayState()
    state.applyIndicatorMode(.assistive)
    let invalidated = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking {
      _ = state.indicatorMode
    } onChange: {
      invalidated.withLock { $0 = true }
    }
    state.applyIndicatorMode(.assistive)
    XCTAssertFalse(invalidated.withLock { $0 })
    state.applyIndicatorMode(.hold)
    XCTAssertTrue(invalidated.withLock { $0 })
  }

  // W2 contracts: synthetic projections enter the production boundary; unrun
  // until the integrator restores Swift gates and regenerates the bindings.
  // A6: a projection carrying one uncertain span surfaces it on OverlayState
  // verbatim — the overlay classifies nothing itself (renderer is cut 3).
  func testUncertainSpanFromProjectionReachesOverlayState() {
    let state = OverlayState()
    let span = CsUncertainSpan(
      occurrenceSessionId: "a6-session",
      occurrenceCaptureEpoch: 1,
      slotSampleStart: 32_000,
      slotSampleEnd: 48_000,
      utf16Start: 8,
      utf16End: 11,
      source: "whisper_token_logprob",
      value: -1.9,
      surfaceRewritten: false,
      producer: "whisper"
    )
    state.applyTranscriptProjection(
      transcriptProjection(
        sequence: 1,
        emittedAt: "2026-09-30T00:00:00Z",
        sessionId: "a6-session",
        renderedText: "Iwo Iwo Iwo Iwo Iwo",
        phase: "listening",
        terminal: false,
        reducerAction: "record_ledger_projection",
        uncertainSpans: [span]
      )
    )

    XCTAssertEqual(state.uncertainSpans.count, 1)
    XCTAssertEqual(state.uncertainSpans.first, span)
    XCTAssertEqual(state.formattedText, "Iwo Iwo Iwo Iwo Iwo")

    // A later revision without spans replaces, never accumulates.
    state.applyTranscriptProjection(
      transcriptProjection(
        sequence: 2,
        emittedAt: "2026-09-30T00:00:01Z",
        sessionId: "a6-session",
        renderedText: "Iwo Iwo Iwo Iwo Iwo",
        phase: "listening",
        terminal: false,
        reducerAction: "record_ledger_projection"
      )
    )
    XCTAssertTrue(state.uncertainSpans.isEmpty)
  }

  // A6-3: canvas projection of the spans — the renderer's input contract.
  private func a6Span(utf16Start: UInt32, utf16End: UInt32, rewritten: Bool = false)
    -> CsUncertainSpan
  {
    CsUncertainSpan(
      occurrenceSessionId: "a6-session",
      occurrenceCaptureEpoch: 1,
      slotSampleStart: 32_000,
      slotSampleEnd: 48_000,
      utf16Start: utf16Start,
      utf16End: utf16End,
      source: "whisper_token_logprob",
      value: -1.9,
      surfaceRewritten: rewritten,
      producer: "whisper"
    )
  }

  func testCanvasUncertainWordsPaintExactlyTheThirdIwo() {
    let state = OverlayState()
    state.applyTranscriptProjection(
      transcriptProjection(
        sequence: 1,
        emittedAt: "2026-09-30T00:00:00Z",
        sessionId: "a6-session",
        renderedText: "Iwo Iwo Iwo Iwo Iwo",
        phase: "listening",
        terminal: false,
        reducerAction: "record_ledger_projection",
        uncertainSpans: [a6Span(utf16Start: 8, utf16End: 11)]
      )
    )

    let words = state.canvasUncertainWords
    XCTAssertEqual(words.count, 1)
    XCTAssertEqual(words.first?.range, NSRange(location: 8, length: 3))
    XCTAssertEqual(words.first?.word, "Iwo")
    XCTAssertEqual(words.first?.occurrenceSessionId, "a6-session")
    XCTAssertEqual(words.first?.slotSampleStart, 32_000)
  }

  func testDirtyRevisionDraftDropsAllUncertainPaint() {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    state.applyTranscriptProjection(
      transcriptProjection(
        sequence: 1,
        emittedAt: "2026-09-30T00:00:00Z",
        sessionId: "a6-session",
        renderedText: "Iwo Iwo Iwo",
        phase: "formatted",
        terminal: true,
        reducerAction: "apply_ledger_decision",
        uncertainSpans: [a6Span(utf16Start: 0, utf16End: 3)]
      )
    )
    XCTAssertEqual(state.canvasUncertainWords.count, 1)

    state.beginTranscriptEdit()
    state.updateRevisionDraft("Iwo Iwo changed")

    XCTAssertTrue(state.isRevisionDraftDirty)
    XCTAssertTrue(
      state.canvasUncertainWords.isEmpty,
      "a dirty draft invalidates every span — never paint the wrong bytes")
  }

  func testCoverageRefusedWithoutSpansHasNoUncertainPaint() {
    let state = OverlayState()
    state.applyTranscriptProjection(
      transcriptProjection(
        sequence: 1,
        emittedAt: "2026-09-30T00:00:00Z",
        sessionId: "a6-session",
        renderedText: "Tekst zachowany",
        phase: "coverage_refused",
        terminal: true,
        reducerAction: "record_coverage_refusal"
      )
    )
    XCTAssertTrue(
      state.canvasUncertainWords.isEmpty,
      "coverage_refused is the completeness axis; it never creates word paint")
  }

  func testPlayUncertainWordRequestsThePinnedClipWithPadding() {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    let word = OverlayUncertainWord(
      range: NSRange(location: 8, length: 3),
      word: "Iwo",
      source: "whisper_token_logprob",
      value: -1.9,
      surfaceRewritten: false,
      producer: "whisper",
      occurrenceSessionId: "a6-session",
      occurrenceCaptureEpoch: 1,
      slotSampleStart: 32_000,
      slotSampleEnd: 48_000
    )

    state.playUncertainWord(word)

    XCTAssertEqual(
      engine.wordClipRequests,
      [
        OverlayStateTestEngine.WordClipRequest(
          sessionId: "a6-session", captureEpoch: 1, sampleStart: 32_000,
          sampleEnd: 48_000, padMs: 150)
      ])
    XCTAssertEqual(state.toast, "Word audio unavailable", "a missing clip is an honest notice")
  }

  func testTeachUncertainWordUsesTheExistingQualityPath() {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    let word = OverlayUncertainWord(
      range: NSRange(location: 8, length: 3),
      word: "iwo",
      source: "whisper_token_logprob",
      value: -1.9,
      surfaceRewritten: false,
      producer: "whisper",
      occurrenceSessionId: "a6-session",
      occurrenceCaptureEpoch: 1,
      slotSampleStart: 32_000,
      slotSampleEnd: 48_000
    )

    state.teachUncertainWord(word, canonical: "Iwo")

    XCTAssertEqual(
      engine.teachRequests,
      [
        OverlayStateTestEngine.TeachRequest(
          variant: "iwo", canonical: "Iwo", kind: "lexicon_corrected")
      ]
    )
    XCTAssertEqual(state.toast, "Saved as evidence — 1/3 manual confirmations")

    state.teachUncertainWord(word, canonical: "   ")
    XCTAssertEqual(engine.teachRequests.count, 1, "an empty correction teaches nothing")
  }

  func testContinueMaxChatUsesOnlyCompletedReceiptAndNeverResendsTranscript() {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    var opened: [String] = []
    state.onContinueMaxConsultation = {
      opened.append($0)
      return true
    }
    let receipt = CsProjectedConsultationPresentation(
      receiptId: "receipt-owned", consultationId: "max-owned-thread", turnId: "completed-turn",
      sourceRevision: 1, revision: 2, members: [], renderedText: "Finished answer")
    projectText("Live answer", to: state, consultationPresentations: [receipt])
    XCTAssertNil(state.completedMaxConsultationID)
    state.continueMaxConsultationInChat()
    XCTAssertTrue(opened.isEmpty)
    projectText("Finished answer", to: state, terminal: true, consultationPresentations: [receipt])
    XCTAssertEqual(state.completedMaxConsultationID, "max-owned-thread")
    state.continueMaxConsultationInChat()
    XCTAssertEqual(opened, ["max-owned-thread"])
    XCTAssertTrue(engine.sentAssistiveTexts.isEmpty)
    XCTAssertEqual(engine.pasteCallCount, 0)
    projectText("Another take", to: state, terminal: true, sessionId: "next-take")
    XCTAssertNil(state.completedMaxConsultationID)
  }

  func testStorageReadinessFailureSurvivesNewTakeAndClearsOnlyOnRecovery() {
    let state = OverlayState()
    state.setTranscriptStorageError("unverified bus storage linkage")
    let failure = state.transcriptStorageError
    XCTAssertNotNil(failure)
    state.prepareForExternalStart()
    XCTAssertEqual(state.transcriptStorageError, failure)
    state.setTranscriptStorageError(nil)
    XCTAssertNil(state.transcriptStorageError)
  }

  func testMaxPreparationWarningSurvivesNewTakeWithoutExposingRawFailure() {
    let state = OverlayState()
    state.setMaxPreparationError("private endpoint token and provider exception")
    XCTAssertEqual(
      state.maxPreparationError, String(localized: "Max could not prepare its conversation."))
    state.prepareForExternalStart()
    XCTAssertNotNil(state.maxPreparationError)
    state.setMaxPreparationError(nil)
    XCTAssertNil(state.maxPreparationError)
  }

  func testPostedPasteEventsDoNotClaimConfirmedInsertion() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    state.insertCaretInCodescribeProbe = { false }
    projectText("Retained text", to: state, canPaste: true, canInsert: true, terminal: true)
    let requested = expectation(description: "paste dispatched")
    engine.onPaste = { requested.fulfill() }
    state.relayIntent(.insertPaste)
    await fulfillment(of: [requested], timeout: 1)
    XCTAssertEqual(state.toast, String(localized: "Paste requested"))
    XCTAssertEqual(state.formattedText, "Retained text")
  }

  func testLiveConsultationProjectionPreservesGroupEvidenceWithoutEndingCapture() {
    let state = OverlayState()
    var ended: [String] = []
    state.onCaptureEnded = { ended.append($0) }
    let group = CsProjectedConsultationPresentation(
      receiptId: "group-receipt", consultationId: "Max", turnId: "turn-1",
      sourceRevision: 4, revision: 5,
      members: [
        CsProjectedConsultationMember(
          sessionId: "max-live", captureEpoch: 1, sampleStart: 0, sampleEnd: 16_000,
          sourceLabel: "Iwo", sealReceipt: "seal-1"),
        CsProjectedConsultationMember(
          sessionId: "max-live", captureEpoch: 1, sampleStart: 16_000, sampleEnd: 32_000,
          sourceLabel: "Iwo", sealReceipt: "seal-2"),
      ],
      renderedText: "git add -- 'plik ze spacją.rs'")
    let text = group.renderedText + " dalsze słowa"
    projectText(
      text, to: state, sessionId: "max-live", reducerRevision: 5,
      reducerAction: "apply_consultation_presentation", consultationPresentations: [group])
    XCTAssertEqual(state.latestTranscriptProjection?.consultationPresentations, [group])
    XCTAssertEqual(state.latestTranscriptProjection?.renderedText, text)
    XCTAssertEqual(state.revisionDraft, text)
    XCTAssertFalse(state.terminal)
    XCTAssertTrue(ended.isEmpty)
    projectText(
      text + " jutro", to: state, sessionId: "max-live", reducerRevision: 6,
      consultationPresentations: [group])
    XCTAssertEqual(state.latestTranscriptProjection?.consultationPresentations, [group])
    XCTAssertEqual(state.revisionDraft, text + " jutro")
    XCTAssertTrue(ended.isEmpty)
  }

  func testComposerCallbackCarriesTheProjectionSessionIdentity() {
    let state = OverlayState()
    var identities: [String] = []
    state.onComposerTranscript = { _, sessionID in
      identities.append(sessionID)
      return .admitted(threadID: UUID())
    }
    projectText(
      "same", to: state, terminal: true, delivery: .composerPending,
      sessionId: "A", reducerAction: "session_ended")
    projectText(
      "same", to: state, terminal: true, delivery: .composerPending,
      sessionId: "B", reducerAction: "session_ended")
    projectText(
      "same", to: state, terminal: true, delivery: .composerPending,
      sessionId: "A", reducerAction: "session_ended")
    XCTAssertEqual(identities, ["A", "B"])
    XCTAssertEqual(state.latestTranscriptProjection?.sessionId, "B")
  }

  func testMissingReceiverRecoverySurvivesNewSessionAndDeduplicatesIdentityOnly() {
    let state = OverlayState()
    let text = "  identical\t🙂  "
    for sessionID in ["A", "A", "B", "A"] {
      projectText(
        text, to: state, terminal: true, delivery: .composerPending,
        sessionId: sessionID, reducerAction: "session_ended")
    }
    XCTAssertEqual(state.retainedComposerDelivery, text + "\n" + text)
    state.onComposerTranscript = { _, _ in .admitted(threadID: UUID()) }
    projectText(
      text, to: state, terminal: true, delivery: .composerPending,
      sessionId: "A", reducerAction: "session_ended")
    XCTAssertEqual(state.retainedComposerDelivery, text)
    XCTAssertEqual(state.latestTranscriptProjection?.sessionId, "B")
  }

  func testFirstObservedComposerTerminalAdmitsExactBytesOnce() throws {
    for receipt in [
      ComposerDeliveryReceipt.admitted(threadID: UUID()),
      ComposerDeliveryReceipt.parked(threadID: UUID()),
    ] {
      let state = OverlayState()
      let text = "  Zażółć\nrepeat repeat\t🙂  "
      var received: [String] = []
      state.onComposerTranscript = { text, _ in
        received.append(text)
        return receipt
      }

      projectText(
        text, to: state, terminal: true, delivery: .composerPending,
        sessionId: "S", reducerAction: "session_ended")
      let terminal = try XCTUnwrap(state.latestTranscriptProjection)
      state.applyTranscriptProjection(terminal)

      XCTAssertEqual(received.count, 1)
      XCTAssertEqual(received.first.map { Array($0.utf8) }, Array(text.utf8))
      XCTAssertEqual(Array(state.activeText.utf8), Array(text.utf8))
      XCTAssertNil(state.retainedComposerDelivery)
    }
  }

  func testNewSessionFirstTerminalReplacesPriorReceiptWithoutDuplicateAdmission() throws {
    let state = OverlayState()
    var received: [String] = []
    state.onComposerTranscript = { text, _ in
      received.append(text)
      return .admitted(threadID: UUID())
    }
    projectText(
      "prior R", to: state, terminal: true, delivery: .composerPending,
      sessionId: "R", reducerAction: "session_ended")
    state.applyTranscriptProjection(try XCTUnwrap(state.latestTranscriptProjection))

    let text = "  new S\nS  "
    projectText(
      text, to: state, terminal: true, delivery: .composerPending,
      sessionId: "S", reducerAction: "session_ended")
    state.applyTranscriptProjection(try XCTUnwrap(state.latestTranscriptProjection))

    XCTAssertEqual(received, ["prior R", text])
    XCTAssertEqual(Array(state.activeText.utf8), Array(text.utf8))
    XCTAssertNil(state.retainedComposerDelivery)
  }

  func testFirstTerminalMissingOrRefusingReceiverRetainsBytesAndAllowsAdmissionRetry() throws {
    for hasPriorSession in [false, true] {
      for hasReceiver in [false, true] {
        let state = OverlayState()
        if hasPriorSession {
          state.onComposerTranscript = { _, _ in .admitted(threadID: UUID()) }
          projectText(
            "prior R", to: state, terminal: true, delivery: .composerPending,
            sessionId: "R", reducerAction: "session_ended")
        }
        var refused: [String] = []
        state.onComposerTranscript = nil
        if hasReceiver {
          state.onComposerTranscript = { text, _ in
            refused.append(text)
            return .retained(text)
          }
        }
        let text = "  refused S\nrepeat repeat\t🙂  "
        projectText(
          text, to: state, phase: "error", terminal: true,
          delivery: .composerPending, sessionId: "S", reducerAction: "session_ended")
        let terminal = try XCTUnwrap(state.latestTranscriptProjection)
        XCTAssertEqual(state.retainedComposerDelivery.map { Array($0.utf8) }, Array(text.utf8))
        state.applyTranscriptProjection(terminal)
        XCTAssertEqual(state.retainedComposerDelivery.map { Array($0.utf8) }, Array(text.utf8))
        XCTAssertEqual(refused, hasReceiver ? [text, text] : [])

        var admitted: [String] = []
        state.onComposerTranscript = { text, _ in
          admitted.append(text)
          return .admitted(threadID: UUID())
        }
        state.applyTranscriptProjection(terminal)
        state.applyTranscriptProjection(terminal)
        XCTAssertEqual(admitted, [text], "refusal must not consume admission")
        XCTAssertNil(state.retainedComposerDelivery)
      }
    }
  }

  func testFirstTerminalDisposesDeliveryBeforeStoppedClearsCaptureOwner() throws {
    for accepts in [false, true] {
      let state = OverlayState()
      // Capture callbacks can precede the first transcript projection.
      state.handleRecordingStarted()
      let owner = UUID()
      var captureOwner: UUID? = owner
      var order: [String] = []
      state.onComposerTranscript = { text, _ in
        XCTAssertEqual(captureOwner, owner)
        order.append("delivery")
        return accepts ? .admitted(threadID: owner) : .retained(text)
      }
      state.onRecordingStopped = { [weak state] in
        order.append("stopped")
        if !accepts { XCTAssertEqual(state?.retainedComposerDelivery, "S words") }
        captureOwner = nil
      }
      projectText(
        "S words", to: state, terminal: true, delivery: .composerPending,
        sessionId: "S", reducerAction: "session_ended")
      XCTAssertEqual(order, ["delivery", "stopped"])
      XCTAssertNil(captureOwner)
      if accepts {
        state.applyTranscriptProjection(try XCTUnwrap(state.latestTranscriptProjection))
        XCTAssertEqual(order, ["delivery", "stopped"])
      }
    }
  }

  func testDocumentRevisionBeforeLifecycleTerminalPreservesDeliveryAndStoppedOrder() throws {
    for manualReceipt in ["user-edit-test-1", "formatter-test-1"] {
      let state = OverlayState()
      state.handleRecordingStarted()
      let owner = UUID()
      var captureOwner: UUID? = owner
      var order: [String] = []
      state.onComposerTranscript = { text, _ in
        XCTAssertEqual(captureOwner, owner)
        XCTAssertEqual(text, "revised S")
        order.append("delivery")
        return .admitted(threadID: owner)
      }
      state.onRecordingStopped = {
        order.append("stopped")
        captureOwner = nil
      }
      projectText(
        "revised S", to: state, terminal: true, lifecycleTerminal: false,
        sessionId: "S", reducerAction: "apply_manual_edit", manualEditReceipt: manualReceipt)
      XCTAssertTrue(order.isEmpty)
      XCTAssertEqual(captureOwner, owner)
      XCTAssertTrue(state.audioReady, "a document revision does not release capture")
      XCTAssertEqual(state.activeText, "revised S")

      projectText(
        "revised S", to: state, terminal: true, delivery: .composerPending,
        sessionId: "S", reducerAction: "session_ended")
      state.applyTranscriptProjection(try XCTUnwrap(state.latestTranscriptProjection))
      XCTAssertEqual(order, ["delivery", "stopped"])
      XCTAssertNil(captureOwner)
      XCTAssertFalse(state.audioReady)
    }
  }

  func testFirstAndDuplicateComposerTerminalsNeverAutoSendAtElapsedDeadline() async throws {
    for receiverKind in ["missing", "refused", "admitted", "parked", "empty"] {
      let clock = OverlayStateTestClock()
      let engine = OverlayStateTestEngine()
      let state = OverlayState(nowProvider: { clock.now }, autoSendEnabled: { true })
      state.engine = engine
      state.applyIndicatorMode(.assistive)
      state.handleRecordingStarted()
      if receiverKind != "missing" {
        state.onComposerTranscript = { text, _ in
          switch receiverKind {
          case "admitted": return .admitted(threadID: UUID())
          case "parked": return .parked(threadID: UUID())
          case "empty": return .empty
          default: return .retained(text)
          }
        }
      }
      let text = receiverKind == "empty" ? "" : "S words"
      projectText(
        text, to: state, terminal: true, delivery: .composerPending,
        sessionId: "S", reducerAction: "session_ended")
      let terminal = try XCTUnwrap(state.latestTranscriptProjection)
      for _ in 0..<2 {
        clock.now += OverlayState.autoHideDelaySeconds
        state.fireAutoHideNowForTests()
        // Drain the MainActor task that an erroneous auto-send would enqueue.
        await Task { @MainActor in }.value
        XCTAssertTrue(engine.sentAssistiveTexts.isEmpty)
        state.applyTranscriptProjection(terminal)
      }
    }
  }

  func testEmptyAndNonComposerTerminalsDoNotConsumeComposerAdmission() throws {
    for delivery in [
      CsTranscriptDelivery.unattempted, .sinkAccepted, .retained, .composerPending,
      .copiedToClipboard, .deferredInsertArmed,
    ] {
      let state = OverlayState()
      var received: [String] = []
      state.onComposerTranscript = { text, _ in
        received.append(text)
        return .admitted(threadID: UUID())
      }
      let initialText = delivery == .composerPending ? " \n\t " : "sink words"
      projectText(
        initialText, to: state, terminal: true, delivery: delivery,
        sessionId: "S", reducerAction: "session_ended")
      state.applyTranscriptProjection(try XCTUnwrap(state.latestTranscriptProjection))
      XCTAssertTrue(received.isEmpty)
      XCTAssertNil(state.retainedComposerDelivery)

      projectText(
        "actual composer words", to: state, terminal: true, delivery: .composerPending,
        sessionId: "S", reducerAction: "session_ended")
      state.applyTranscriptProjection(try XCTUnwrap(state.latestTranscriptProjection))
      XCTAssertEqual(received, ["actual composer words"])
    }
  }

  /// A calibration outcome as the producer actually emits it: `session_id` is
  /// `None` by construction in `PresentationStatusProjection::calibration_*`,
  /// because it is a Settings-owned microphone result, not a capture verdict.
  private func calibrationFailure() -> CsPresentationStatusEvent {
    CsPresentationStatusEvent(
      schema: "codescribe.presentation-status.v1",
      emittedAt: "2026-09-05T00:00:00Z",
      sessionId: nil,
      kind: "calibration_failed",
      code: "calibration_failed",
      statusLabel: "calibration failed",
      headline: "Microphone calibration failed",
      message: "calibration_capture_failed: microphone disconnected",
      isError: true,
      terminal: true,
      calibrationVersion: nil
    )
  }

  private func refusalStatus(sessionId: String? = "refused-session")
    -> CsPresentationStatusEvent
  {
    CsPresentationStatusEvent(
      schema: "codescribe.presentation-status.v1",
      emittedAt: "2026-09-05T00:00:00Z",
      sessionId: sessionId,
      kind: "admission_refused",
      code: "admission_calibration_unusable",
      statusLabel: "recording blocked",
      headline: "Stored microphone calibration cannot be used",
      message:
        "capture generation changed: measured 88200Hz/1ch, current 48000Hz/1ch — Re-run Calibrate microphone in Settings › Audio.",
      isError: true,
      terminal: true,
      calibrationVersion: nil
    )
  }

  private func makeFinalizedState(
    clock: OverlayStateTestClock,
    text: String = "ready transcript"
  ) -> OverlayState {
    let state = OverlayState(nowProvider: { clock.now })
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText(text, to: state, terminal: true)
    state.finishControllerRecording()
    return state
  }

  func testOverlaySessionTimerTracksCaptureAndFreezesOnStop() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    XCTAssertNil(state.elapsedCaptureSeconds())
    XCTAssertEqual(state.sessionTimerText, "00:00")
    XCTAssertTrue(state.sessionTimerPaused)

    clock.now = 100
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    XCTAssertEqual(state.elapsedCaptureSeconds(), 0)
    XCTAssertFalse(state.sessionTimerPaused)

    clock.now = 165
    XCTAssertEqual(state.elapsedCaptureSeconds(), 65)
    XCTAssertEqual(state.sessionTimerText, "01:05")

    // Native finalising freezes the clock — the final pass must not tick.
    state.handleRecordingFinalising()
    XCTAssertTrue(state.sessionTimerPaused)
    clock.now = 200
    XCTAssertEqual(state.elapsedCaptureSeconds(), 65)
    state.finishControllerRecording()
    XCTAssertEqual(state.elapsedCaptureSeconds(), 65)

    // A fresh session restarts from zero and formats hours past 59:59.
    clock.now = 300
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    XCTAssertEqual(state.elapsedCaptureSeconds(), 0)
    XCTAssertFalse(state.sessionTimerPaused)
    clock.now = 3900
    XCTAssertEqual(state.sessionTimerText, "1:00:00")
    XCTAssertTrue(state.showsSessionTimer)
  }

  /// Maciej, 2026-10-17 11:20Z: the counter did not run during agent takes,
  /// because only the dictation lifecycle started the capture clock.
  func testSessionTimerRunsForAChannelTakeAndFreezesWhenTheLastChannelCloses() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    let broadcast = navigationRoster(channel: "0", open: false)
    state.applyChannelRoster([broadcast, navigationRoster(open: false)])
    XCTAssertNil(state.elapsedCaptureSeconds())

    clock.now = 100
    state.applyChannelRoster([broadcast, navigationRoster(open: true)])
    XCTAssertTrue(state.showsSessionTimer, "An open channel take shows the counter")
    XCTAssertFalse(state.sessionTimerPaused, "An open channel take must tick")
    clock.now = 112
    XCTAssertEqual(state.sessionTimerText, "00:12")

    clock.now = 120
    state.applyChannelRoster([
      broadcast, navigationRoster(open: true), navigationRoster(channel: "3", open: true),
    ])
    clock.now = 130
    state.applyChannelRoster([
      broadcast, navigationRoster(open: false), navigationRoster(channel: "3", open: true),
    ])
    XCTAssertEqual(
      state.elapsedCaptureSeconds(), 30, "A second channel neither restarts nor stops the clock")

    clock.now = 145
    state.applyChannelRoster([
      broadcast, navigationRoster(open: false), navigationRoster(channel: "3", open: false),
    ])
    XCTAssertTrue(state.sessionTimerPaused, "Closing the last channel freezes the take length")
    clock.now = 200
    XCTAssertEqual(state.elapsedCaptureSeconds(), 45)

    clock.now = 300
    state.applyChannelRoster([broadcast, navigationRoster(open: true)])
    XCTAssertEqual(state.elapsedCaptureSeconds(), 0, "The next channel take starts from zero")
  }

  func testChannelRosterChangesDoNotRestartAnOpenDictationClock() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    let broadcast = navigationRoster(channel: "0", open: false)
    state.applyChannelRoster([broadcast, navigationRoster(open: false)])
    clock.now = 100
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    clock.now = 110
    state.applyChannelRoster([broadcast, navigationRoster(open: true)])
    state.applyChannelRoster([broadcast, navigationRoster(open: false)])
    clock.now = 120
    XCTAssertEqual(state.elapsedCaptureSeconds(), 20, "Dictation owns its clock while recording")
    XCTAssertFalse(state.sessionTimerPaused)
  }

  /// Maciej, 2026-10-19 02:07Z on div0: after an agent take, with nothing
  /// recording, the header held a disabled stop under the take's frozen
  /// length, and a new start from it was refused.
  func testAFinishedAgentTakeLeavesTheHeaderReadyToRecord() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    let broadcast = navigationRoster(channel: "0", open: false)
    state.applyChannelRoster([broadcast, navigationRoster(open: false)])
    clock.now = 100
    state.applyChannelRoster([broadcast, navigationRoster(open: true)])
    XCTAssertFalse(state.isFinalizingDictation, "an open agent take is not a dictation")
    clock.now = 227
    state.applyChannelRoster([broadcast, navigationRoster(open: false)])

    XCTAssertEqual(state.sessionTimerText, "02:07", "the agent take keeps its frozen length")
    XCTAssertFalse(state.terminal, "no dictation ran, so none ended")
    XCTAssertFalse(state.isFinalizingDictation, "no dictation awaits its text")
    XCTAssertNil(state.archiveOpenRefusal, "history opens after an agent take")
  }

  /// Founder, 2026-10-23: a Fn press the controller never turned into a take
  /// (released inside the hold delay, or a hold declined beside an open
  /// channel) left a disabled stop at 00:00 until the next take. The bridge
  /// answers such a preparing with a bare stop.
  func testAnOrphanedPreparingLeavesTheHeaderReadyToRecord() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    clock.now = 100
    state.handleRecordingPreparing()
    state.finishControllerRecording()

    XCTAssertFalse(state.isFinalizingDictation, "no capture started, so no dictation awaits text")
    XCTAssertFalse(state.showsSessionTimer, "no capture started, so there is no length to show")
    XCTAssertNil(state.archiveOpenRefusal, "history opens after an orphaned preparing")
  }

  func testAnOrphanedPreparingAfterAFinishedDictationLeavesTheHeaderReady() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    clock.now = 100
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    clock.now = 110
    state.finishControllerRecording()
    projectText("gotowe", to: state, terminal: true)
    XCTAssertFalse(state.isFinalizingDictation)

    clock.now = 200
    state.handleRecordingPreparing()
    state.finishControllerRecording()
    XCTAssertFalse(state.isFinalizingDictation, "the earlier take's clock does not reopen it")
    XCTAssertNil(state.archiveOpenRefusal)

    clock.now = 300
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    clock.now = 304
    XCTAssertEqual(state.elapsedCaptureSeconds(), 4, "the next take counts from its own start")
  }

  func testAnOrphanedPreparingDuringAChannelTakeKeepsItsClockRunning() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    let broadcast = navigationRoster(channel: "0", open: false)
    state.applyChannelRoster([broadcast, navigationRoster(open: false)])
    clock.now = 100
    state.applyChannelRoster([broadcast, navigationRoster(open: true)])
    clock.now = 110
    state.handleRecordingPreparing()
    state.finishControllerRecording()

    clock.now = 130
    XCTAssertEqual(state.elapsedCaptureSeconds(), 30, "the channel take keeps counting")
    XCTAssertFalse(state.sessionTimerPaused)
    XCTAssertFalse(state.isFinalizingDictation, "an open agent take is not a dictation")

    clock.now = 140
    state.applyChannelRoster([broadcast, navigationRoster(open: false)])
    clock.now = 150
    XCTAssertEqual(state.elapsedCaptureSeconds(), 40, "the last channel closing freezes it")
    XCTAssertFalse(state.isFinalizingDictation)
  }

  /// Founder, 2026-10-23 02:11Z: a dictation still recording when the channel
  /// opened beside it left its clock under the channel; the hang-up chord's
  /// Fn-down reset the document and, once the channel closed, the header held
  /// a disabled stop until the next take.
  func testADictationStoppedBesideAnOpenChannelHandsTheCounterToTheChannel() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    let broadcast = navigationRoster(channel: "0", open: false)
    state.applyChannelRoster([broadcast, navigationRoster(open: false)])
    clock.now = 100
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    clock.now = 101
    state.applyChannelRoster([broadcast, navigationRoster(open: true)])
    clock.now = 102
    state.finishControllerRecording()
    clock.now = 110
    XCTAssertEqual(state.elapsedCaptureSeconds(), 8, "the channel counts from the hand-over")
    XCTAssertFalse(state.sessionTimerPaused)
    XCTAssertFalse(state.isFinalizingDictation, "an open agent take is not a dictation")

    // The hang-up chord: its Fn-down paints a preparing the bridge answers
    // with a bare stop before the digit closes the channel.
    state.handleRecordingPreparing()
    state.finishControllerRecording()
    XCTAssertFalse(state.isFinalizingDictation, "the reset document does not await text")
    clock.now = 112
    state.applyChannelRoster([broadcast, navigationRoster(open: false)])
    XCTAssertFalse(state.isFinalizingDictation)
    XCTAssertNil(state.archiveOpenRefusal, "history opens once the channel closed")
    clock.now = 120
    XCTAssertEqual(state.elapsedCaptureSeconds(), 10, "the last channel closing freezes it")
  }

  func testAStoppedDictationAwaitsItsTerminalTextEvenAfterAnAgentTake() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    let broadcast = navigationRoster(channel: "0", open: false)
    state.applyChannelRoster([broadcast, navigationRoster(open: false)])
    clock.now = 100
    state.applyChannelRoster([broadcast, navigationRoster(open: true)])
    state.applyChannelRoster([broadcast, navigationRoster(open: false)])

    clock.now = 200
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    clock.now = 210
    state.finishControllerRecording()
    XCTAssertEqual(state.elapsedCaptureSeconds(), 10, "the dictation took over the counter")
    XCTAssertTrue(state.isFinalizingDictation, "a stopped dictation waits for its text")
    XCTAssertNotNil(state.archiveOpenRefusal, "history waits for the dictation to finish")

    projectText("gotowe", to: state, terminal: true)
    XCTAssertFalse(state.isFinalizingDictation, "the terminal projection closes the take")
  }

  func testTranscriptionMarkerIsAbsentOnIdleAndCompletedCanvas() {
    let state = OverlayState()
    state.setPresentationMode(.expanded)
    XCTAssertFalse(state.animatesTranscriptCaret, "Idle is not active transcription")
    projectText("Iwo Iwo Iwo Iwo Iwo", to: state, phase: "formatted", terminal: true)
    XCTAssertFalse(state.animatesTranscriptCaret, "Settlement removes the marker")
    XCTAssertEqual(state.canvasText, "Iwo Iwo Iwo Iwo Iwo")
    state.setPresentationMode(.mini)
    XCTAssertFalse(state.animatesTranscriptCaret)
    state.setPresentationMode(.expanded)
    XCTAssertFalse(state.animatesTranscriptCaret)
  }

  func testTranscriptionCaretWaitsForFinalTextWithoutKeepingTimerRunning() {
    let state = OverlayState()
    state.setPresentationMode(.expanded)
    XCTAssertFalse(state.animatesTranscriptCaret)
    state.handleRecordingPreparing()
    XCTAssertTrue(state.animatesTranscriptCaret, "Preparing starts transcription activity")
    state.handleRecordingStarted()
    XCTAssertTrue(state.animatesTranscriptCaret)

    state.setPresentationMode(.mini)
    XCTAssertFalse(state.animatesTranscriptCaret, "Clipped content stays mounted")
    state.setPresentationMode(.expanded)
    XCTAssertTrue(state.animatesTranscriptCaret)

    projectText("streaming", to: state, phase: "finalizing")
    state.handleRecordingFinalising()
    XCTAssertTrue(state.animatesTranscriptCaret, "Final text can still stream")
    XCTAssertTrue(state.sessionTimerPaused, "Capture duration is already frozen")

    state.finishControllerRecording()
    XCTAssertTrue(state.animatesTranscriptCaret)
    XCTAssertTrue(state.sessionTimerPaused)

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    XCTAssertTrue(state.animatesTranscriptCaret, "The next take restarts motion")
    XCTAssertFalse(state.sessionTimerPaused)
    state.finishControllerRecording()
    XCTAssertEqual(state.mode, .listening)
    XCTAssertTrue(state.animatesTranscriptCaret, "Stop still awaits its terminal result")
    projectText("late old take", to: state, terminal: true)
    XCTAssertTrue(state.animatesTranscriptCaret, "A retired take cannot settle the current marker")
    projectText("settled", to: state, terminal: true, sessionId: "next-take")
    XCTAssertFalse(state.animatesTranscriptCaret)
  }

  func testTerminalOverlayPhasesRemoveActivityAndStopTimer() {
    for phase in ["formatted", "no_speech", "error", "coverage_refused"] {
      let clock = OverlayStateTestClock()
      let state = OverlayState(nowProvider: { clock.now })
      state.setPresentationMode(.expanded)
      state.handleRecordingPreparing()
      state.handleRecordingStarted()
      XCTAssertTrue(state.animatesTranscriptCaret)
      clock.now += 12
      projectText("kept words", to: state, phase: phase, terminal: true)

      XCTAssertFalse(state.animatesTranscriptCaret, phase)
      XCTAssertTrue(state.sessionTimerPaused, phase)
      XCTAssertTrue(state.showsSessionTimer, "Frozen duration remains readable")
      let frozen = state.sessionTimerText
      clock.now += 10
      XCTAssertEqual(state.sessionTimerText, frozen, phase)
    }
  }

  func testErrorBeforeTerminalProjectionRemovesActivityAndStopsTimer() {
    let state = OverlayState()
    state.setPresentationMode(.expanded)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    state.handleError(message: "Capture failed")
    XCTAssertFalse(state.animatesTranscriptCaret)
    XCTAssertTrue(state.sessionTimerPaused)
  }

  func testCanvasPreservesEmptyAndExactEngineTextWithoutLifecyclePlaceholders() {
    let state = OverlayState()
    XCTAssertEqual(state.activeText, "")
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    XCTAssertEqual(state.activeText, "")

    let text = "  raz raz\nZażółć — e\u{301} 👩‍💻  "
    projectText(text, to: state)
    XCTAssertEqual(Array(state.activeText.utf8), Array(text.utf8))
    state.handleRecordingFinalising()
    XCTAssertEqual(Array(state.activeText.utf8), Array(text.utf8))

    projectText("", to: state)
    XCTAssertEqual(state.activeText, "")
  }

  func testUnknownChromePhaseCannotRejectEngineText() {
    let state = OverlayState()
    let text = "  raz raz\nZażółć — e\u{301} 👩‍💻  "
    projectText(text, to: state, phase: "future_engine_phase")
    XCTAssertEqual(Array(state.activeText.utf8), Array(text.utf8))
    projectText("", to: state, phase: "future_engine_phase", terminal: true)
    XCTAssertEqual(state.activeText, "")
    XCTAssertTrue(state.terminal)
  }

  func testCanonicalProjectionOwnsCanvasAndCopyFromFirstAdmittedRevision() {
    let state = OverlayState()
    XCTAssertFalse(state.canCopy)
    XCTAssertFalse(state.showsSessionTimer)

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    XCTAssertTrue(state.showsSessionTimer)

    projectText("analyze the repo", to: state)
    XCTAssertTrue(state.canCopy)
    XCTAssertEqual(state.activeText, "analyze the repo")
    XCTAssertEqual(state.activeText, "analyze the repo")

    projectText("analyze the repo for duplicate dispatch", to: state)
    XCTAssertTrue(state.canCopy)
    XCTAssertEqual(state.activeText, "analyze the repo for duplicate dispatch")
    XCTAssertEqual(state.activeText, "analyze the repo for duplicate dispatch")
  }

  func testAdmittedProjectionPaintsWithoutSwiftRevalidatingReceipts() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()

    projectText("unproven shadow", to: state, includesWordEvidence: false)

    XCTAssertTrue(state.canCopy)
    XCTAssertEqual(state.activeText, "unproven shadow")
    XCTAssertEqual(state.mode, .listening)
  }

  func testLatestProjectionIsPaintedWithoutASecondSequenceReducer() {
    let state = OverlayState()
    var successfulSignals = 0
    state.onSuccessfulDictation = { successfulSignals += 1 }
    state.handleRecordingPreparing()
    state.handleRecordingStarted()

    projectText("sealed document", to: state, terminal: true)
    projectText("late competing document", to: state)

    XCTAssertEqual(state.activeText, "late competing document")
    XCTAssertEqual(state.formattedText, "late competing document")
    XCTAssertEqual(state.mode, .listening)
    XCTAssertEqual(successfulSignals, 1)
  }

  func testPresencePolicyRisesForScreenshotAndYieldsToAlerts() {
    XCTAssertEqual(
      OverlayPresencePolicy.resolve(screenshotChord: true, shouldYield: true),
      .capture
    )
    XCTAssertEqual(
      OverlayPresencePolicy.resolve(screenshotChord: false, shouldYield: true),
      .yield
    )
    XCTAssertEqual(
      OverlayPresencePolicy.resolve(screenshotChord: false, shouldYield: false),
      .rest
    )
    // Maciej (2026-10-17): pinned stays on top, unpinned slips under other
    // windows; alerts and screenshots still win over either.
    let pinned = OverlayPresencePolicy.resolve(
      screenshotChord: false, shouldYield: false, pinned: true
    ).windowLevel
    XCTAssertGreaterThan(
      pinned.rawValue, NSWindow.Level.floating.rawValue,
      "Pinned transcription stays above ordinary floating agent cards")
    XCTAssertLessThan(
      pinned.rawValue, NSWindow.Level.modalPanel.rawValue,
      "Modal alerts remain above the resting pinned overlay")
    XCTAssertEqual(
      OverlayPresencePolicy.resolve(screenshotChord: false, shouldYield: false, pinned: false),
      .unpinned
    )
    XCTAssertEqual(OverlayPresencePolicy.unpinned.windowLevel, .normal)
    XCTAssertEqual(
      OverlayPresencePolicy.resolve(screenshotChord: false, shouldYield: true, pinned: true),
      .yield
    )
    XCTAssertEqual(
      OverlayPresencePolicy.resolve(screenshotChord: true, shouldYield: false, pinned: false),
      .capture
    )
    // One word across the app: the agent chat's pin maps to the same levels.
    XCTAssertEqual(AgentWindowLevelPolicy.level(isPinned: true), .floating)
    XCTAssertEqual(AgentWindowLevelPolicy.level(isPinned: false), .normal)
    XCTAssertTrue(
      OverlayPresencePolicy.shouldYield(
        frontmostBundleId: "com.apple.SecurityAgent",
        modalWindowPresent: false
      )
    )
    XCTAssertFalse(
      OverlayPresencePolicy.shouldYield(
        frontmostBundleId: "com.apple.Terminal",
        modalWindowPresent: false
      )
    )
    XCTAssertTrue(
      OverlayPresencePolicy.shouldYield(
        frontmostBundleId: "com.apple.Terminal",
        modalWindowPresent: true
      )
    )
  }

  func testOverlayPolicyRefreshesAtSessionEntryFromPersistedTruth() {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    engine.persistedPolicy = OverlayPolicySnapshot(autoFormatLevel: .off)
    state.engine = engine

    state.handleRecordingPreparing()
    XCTAssertEqual(state.autoFormatLevel, .off)
    XCTAssertEqual(engine.policyReadCount, 1)

    engine.persistedPolicy = OverlayPolicySnapshot(autoFormatLevel: .max)
    state.handleRecordingStarted()
    XCTAssertEqual(state.autoFormatLevel, .max)
    XCTAssertEqual(engine.policyReadCount, 2)
    XCTAssertEqual(engine.pasteCallCount, 0, "a policy read never delivers")
  }

  func testCanonicalPolicyInvalidationRefreshesIdleOverlayButPreservesTakeSnapshot() {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    engine.persistedPolicy = OverlayPolicySnapshot(autoFormatLevel: .smart)
    state.canonicalConfigurationDidChange()
    XCTAssertEqual(state.autoFormatLevel, .smart)
    XCTAssertEqual(engine.policyReadCount, 1)

    state.handleRecordingStarted()
    defer { state.finishControllerRecording() }
    let readsAtStart = engine.policyReadCount
    engine.persistedPolicy = OverlayPolicySnapshot(autoFormatLevel: .max)
    state.canonicalConfigurationDidChange()
    XCTAssertEqual(state.autoFormatLevel, .smart)
    XCTAssertEqual(engine.policyReadCount, readsAtStart)
    XCTAssertEqual(engine.pasteCallCount, 0)
  }

  func testQuietInputAdvisoryPreservesTranscriptAndDelivery() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("Recorded words stay here", to: state, terminal: false)
    state.applyVad(true)
    let text = state.formattedText
    let revision = state.revision
    let actions = OverlayIntentRail.projectedIntents(for: state)
    for tick in 0...150 {
      state.applyAudioLevel(0.0025, now: Double(tick) / 50)
    }
    XCTAssertTrue(state.levelMeter.hasLowInputSignal)
    XCTAssertEqual(state.formattedText, text)
    XCTAssertEqual(state.revision, revision)
    XCTAssertEqual(OverlayIntentRail.projectedIntents(for: state), actions)
    XCTAssertTrue(state.recording)
    state.handleRecordingPreparing()
    XCTAssertTrue(state.levelMeter.hasLowInputSignal, "A repeated start is the same take")
    projectText(text, to: state, terminal: true)
    state.finishControllerRecording()
    state.handleRecordingPreparing()
    XCTAssertFalse(state.levelMeter.hasLowInputSignal)
  }

  func testQuietInputNoticeUsesExistingFooterOnlyWhileListening() {
    XCTAssertTrue(
      OverlayBottomChromeSlots(
        mode: .listening, hasPresentationStatus: false, isCollapsed: false,
        hasLowInputSignal: true
      ).showsCoverageWarning)
    XCTAssertFalse(
      OverlayBottomChromeSlots(
        mode: .listening, hasPresentationStatus: false, isCollapsed: true,
        hasLowInputSignal: true
      ).showsCoverageWarning)
    XCTAssertFalse(
      OverlayBottomChromeSlots(
        mode: .formatted, hasPresentationStatus: false, isCollapsed: false,
        hasLowInputSignal: true
      ).showsCoverageWarning)
    // Only the measured quiet input is a microphone fact; it alone may send
    // the user to mic calibration.
    XCTAssertEqual(OverlayWarningCopy.quietInput.owner, .microphone)
    XCTAssertTrue(OverlayWarningCopy.quietInput.sentence.contains("mic calibration"))
  }

  func testQuietInputAdvisoryRequiresSpeechAndRecoversWithoutFlicker() {
    let meter = AudioLevelMeter()
    func feed(_ db: Double, speech: Bool, from start: Double, seconds: Double) {
      for tick in 0...Int(seconds * 50) {
        meter.push(
          rms: Float(pow(10, db / 20)), speechActive: speech,
          now: start + Double(tick) / 50)
      }
    }
    feed(-52, speech: false, from: 0, seconds: 3)
    XCTAssertFalse(meter.hasLowInputSignal, "Quiet pauses are not a speech-quality verdict")
    feed(-52, speech: true, from: 3.02, seconds: 1)
    XCTAssertFalse(meter.hasLowInputSignal, "A brief soft word must not flash a warning")
    feed(-52, speech: true, from: 4.04, seconds: 1.2)
    XCTAssertTrue(meter.hasLowInputSignal)
    feed(-44, speech: true, from: 5.26, seconds: 2.2)
    XCTAssertTrue(meter.hasLowInputSignal, "The recovery margin prevents flicker")
    feed(-38, speech: true, from: 7.48, seconds: 4.2)
    XCTAssertFalse(meter.hasLowInputSignal)
    meter.reset()
    XCTAssertNil(meter.gain)
    XCTAssertFalse(meter.hasLowInputSignal)
  }

  func testQuietInputAdvisoryIgnoresMissingAudioAndClockGaps() {
    let meter = AudioLevelMeter()
    for tick in 0...150 {
      meter.push(rms: 0, speechActive: true, now: Double(tick) / 50)
      meter.push(rms: .nan, speechActive: true, now: Double(tick) / 50)
    }
    XCTAssertFalse(meter.hasLowInputSignal)
    meter.push(rms: 0.0025, speechActive: true, now: 100)
    meter.push(rms: 0.0025, speechActive: true, now: 200)
    XCTAssertFalse(meter.hasLowInputSignal, "Missing callbacks are not measured speech")
  }

  func testAudioLevelMeterOrdersFiniteEnergyAndRejectsInvalidInput() throws {
    let meter = AudioLevelMeter()
    XCTAssertNil(meter.gain)

    meter.push(rms: 0)
    let silence = try XCTUnwrap(meter.gain)
    meter.reset()
    meter.push(rms: 0.01)
    let quiet = try XCTUnwrap(meter.gain)
    meter.reset()
    meter.push(rms: 0.8)
    let loud = try XCTUnwrap(meter.gain)

    XCTAssertTrue(silence.isFinite && quiet.isFinite && loud.isFinite)
    XCTAssertLessThan(silence, quiet)
    XCTAssertLessThan(quiet, loud)

    meter.reset()
    meter.push(rms: .nan)
    XCTAssertNil(meter.gain)
  }

  func testNoMeasuredLevelRemainsExplicitAndDoesNotClaimAudioEvidence() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()

    XCTAssertNil(state.levelMeter.gain)
    XCTAssertFalse(state.hasMeasuredAudioLevel)
    XCTAssertEqual(state.statusText, "listening")
    XCTAssertEqual(state.audioLevelAccessibilityValue, "Waiting for measured level")
  }

  func testMeasuredAudioLevelHasAnHonestAccessibilityValue() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()

    state.applyAudioLevel(0.0001)
    XCTAssertEqual(state.audioLevelAccessibilityValue, "Very quiet")

    state.applyAudioLevel(0.8)
    state.applyAudioLevel(0.8)
    XCTAssertEqual(state.audioLevelAccessibilityValue, "Strong level")
  }

  func testSuccessfulDictationSignalFiresOnceAndNeverForNoSpeech() {
    let successful = OverlayState()
    var successfulSignals = 0
    successful.onSuccessfulDictation = { successfulSignals += 1 }
    successful.handleRecordingPreparing()
    successful.handleRecordingStarted()
    projectText("activation without payload", to: successful, terminal: true)
    successful.finishControllerRecording()
    successful.finishControllerRecording()
    XCTAssertEqual(successfulSignals, 1)

    let silent = OverlayState()
    var silentSignals = 0
    silent.onSuccessfulDictation = { silentSignals += 1 }
    silent.handleRecordingPreparing()
    silent.handleRecordingStarted()
    silent.applyNoSpeech(reason: "no_speech_detected")
    projectText("", to: silent, phase: "no_speech", terminal: true)
    silent.finishControllerRecording()
    XCTAssertEqual(silentSignals, 0)
  }

  func testAudioLevelLifecycleDropsLateSamplesAndResets() {
    let state = OverlayState()

    state.applyAudioLevel(0.8)
    XCTAssertNil(state.levelMeter.gain, "levels before capture must be ignored")

    state.handleRecordingPreparing()
    state.applyAudioLevel(0.2)
    state.handleRecordingStarted()
    XCTAssertNotNil(state.levelMeter.gain)
    XCTAssertTrue(state.hasMeasuredAudioLevel)
    XCTAssertEqual(state.statusText, "listening")

    state.handleRecordingFinalising()
    XCTAssertNil(state.levelMeter.gain)
    XCTAssertFalse(state.hasMeasuredAudioLevel)

    state.applyAudioLevel(0.9)
    XCTAssertNil(state.levelMeter.gain, "late levels during finalisation must be ignored")

    state.finishControllerRecording()
    state.applyAudioLevel(0.9)
    XCTAssertNil(state.levelMeter.gain, "late levels after finalisation must be ignored")

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    XCTAssertNil(state.levelMeter.gain, "a new session must not inherit old amplitude")
    XCTAssertEqual(state.statusText, "listening")
  }

  func testControllerStopDoesNotInventAProjectionPhase() {
    let state = OverlayState()
    var stoppedCallbacks = 0
    state.onRecordingStopped = { stoppedCallbacks += 1 }

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    state.applyAudioLevel(0.7)
    state.applyVad(true)
    state.handleRecordingFinalising()
    state.finishControllerRecording()

    XCTAssertEqual(state.mode, .listening)
    XCTAssertEqual(state.statusText, "listening")
    XCTAssertNil(state.errorMessage)
    XCTAssertFalse(state.warmingUp)
    XCTAssertFalse(state.transcribing)
    XCTAssertFalse(state.audioReady)
    XCTAssertFalse(state.vadActive)
    XCTAssertFalse(state.isFinalPass)
    XCTAssertFalse(state.hasMeasuredAudioLevel)
    XCTAssertNil(state.levelMeter.gain)
    XCTAssertEqual(stoppedCallbacks, 1)

    state.finishControllerRecording()
    XCTAssertEqual(stoppedCallbacks, 1, "terminal recovery must be idempotent")
  }

  func testNoSpeechSidebandDoesNotReplaceProjectedPhase() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    state.applyNoSpeech(reason: "no_speech_detected")

    state.finishControllerRecording()
    XCTAssertEqual(state.mode, .listening)

    projectText("", to: state, phase: "no_speech", terminal: true)

    XCTAssertEqual(state.mode, .noSpeech)
    XCTAssertEqual(state.statusText, "no speech")
    XCTAssertEqual(state.noSpeechNotice, OverlayState.defaultNoSpeechNotice)
  }

  func testProjectionOwnsFinalizingAndFormattedPhases() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("captured text", to: state)

    state.handleRecordingFinalising()
    XCTAssertEqual(state.statusText, "listening")

    projectText("captured text", to: state, phase: "finalizing")
    XCTAssertEqual(state.statusText, "finalizing")

    state.applySessionFinalised()
    XCTAssertEqual(state.mode, .finalizing)
    XCTAssertEqual(state.statusText, "finalizing")

    projectText("captured text", to: state, terminal: true)
    state.finishControllerRecording()
    XCTAssertEqual(state.mode, .formatted)
    XCTAssertEqual(state.statusText, "formatted")
    XCTAssertEqual(state.formattedText, "captured text")
  }

  func testFailurePhaseIsExplicit() {
    let state = OverlayState()

    state.handleError(message: "engine unavailable")
    XCTAssertEqual(state.mode, .listening)

    projectText("", to: state, phase: "error", terminal: true)

    XCTAssertEqual(state.mode, .error)
    XCTAssertEqual(state.statusText, "error")
  }

  func testAutoHideDelayIsFiveSeconds() {
    XCTAssertEqual(OverlayState.autoHideDelaySeconds, 5)
  }

  func testPinnedTerminalDoesNotArmOrHonorAnAutoHideWake() {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now })
    state.engine = engine
    state.setKeepVisibleBetweenTakes(true)
    var closes = 0
    state.onClose = { closes += 1 }
    state.onCloseIntent = { closes += 1 }

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectSessionText("sealed", sessionId: "pin-take", sequence: 1, to: state, terminal: true)
    XCTAssertNil(state.autoHideDeadline)
    clock.now += OverlayState.autoHideDelaySeconds + 1
    state.fireAutoHideNowForTests(armedDeadline: 0)
    XCTAssertNil(state.autoHideDeadline)
    XCTAssertEqual(closes, 0)

    state.relayIntent(.close)
    XCTAssertEqual(closes, 1)
    XCTAssertTrue(state.keepVisibleBetweenTakes)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    XCTAssertTrue(state.keepVisibleBetweenTakes)
  }

  /// Unpinning a held, finished take starts the pin's own three-second
  /// release (it used to fall back to the five-second countdown).
  func testUnpinStartsThePinReleaseInsteadOfTheFiveSecondCountdown() throws {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now })
    state.engine = engine
    state.setKeepVisibleBetweenTakes(true)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectSessionText("sealed", sessionId: "unpin-take", sequence: 1, to: state, terminal: true)
    state.setKeepVisibleBetweenTakes(false)
    XCTAssertEqual(
      try XCTUnwrap(state.autoHideDeadline), clock.now + OverlayState.pinReleaseDelaySeconds)
  }

  func testInjectedClockFiresFiveSecondsAfterFinalization() {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock)
    var closeCount = 0
    state.onClose = { closeCount += 1 }

    clock.now = 4.9
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 0)

    clock.now = 5
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 1)
  }

  func testWindowDragReanchorsAutoHide() {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock)
    var closeCount = 0
    state.onClose = { closeCount += 1 }

    clock.now = 4
    state.userDraggedOverlay()
    clock.now = 5
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 0)

    clock.now = 9
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 1)
  }

  func testWindowResizeReanchorsAutoHide() {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock)
    var closeCount = 0
    state.onClose = { closeCount += 1 }

    clock.now = 4
    state.userResizedOverlay()
    clock.now = 5
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 0)

    clock.now = 9
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 1)
  }

  func testHoverPausesAndPointerExitStartsFreshCountdown() {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock)
    var closeCount = 0
    state.onClose = { closeCount += 1 }

    clock.now = 4
    state.setPointerHovering(true)
    clock.now = 100
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 0)

    state.setPointerHovering(false)
    clock.now = 104.9
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 0)
    clock.now = 105
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 1)
  }

  func testPasteUsesLatestProjectedTextKeepsOverlayVisibleAndRearmsAutoHide() async {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock, text: "original delivered transcript here")
    let engine = OverlayStateTestEngine()
    let pasteCalled = expectation(description: "paste called")
    engine.onPaste = { pasteCalled.fulfill() }
    var closeCount = 0
    state.engine = engine
    state.onClose = { closeCount += 1 }
    state.insertCaretInCodescribeProbe = { false }
    projectText("newest projected transcript", to: state, terminal: true, lifecycleTerminal: false)

    clock.now = 4
    state.relayInsertPasteIntent()
    await fulfillment(of: [pasteCalled], timeout: 1)
    await Task.yield()

    XCTAssertEqual(engine.pastedText, "newest projected transcript")
    XCTAssertEqual(closeCount, 0)
    clock.now = 5
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 0)
    clock.now = 9
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 1)
  }

  func testInsertArmsDeferredSlotWithoutCopyWhenCaretIsInCodescribe() async {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock, text: "guarded transcript")
    let engine = OverlayStateTestEngine()
    let deferCalled = expectation(description: "deferred insert armed")
    engine.onDefer = { deferCalled.fulfill() }
    engine.pasteTargetAppNameValue = "Pensieve"
    state.engine = engine
    state.insertCaretInCodescribeProbe = { true }

    state.relayInsertPasteIntent()
    await fulfillment(of: [deferCalled], timeout: 1)
    await Task.yield()

    XCTAssertEqual(engine.deferredText, "guarded transcript")
    XCTAssertNil(engine.copiedTaggedText)
    XCTAssertNil(engine.pastedText, "guard must not fall through to synthetic paste")
    XCTAssertEqual(state.toast, "⌘⌥V")
  }

  func testInsertShowsBindingFailureWhileKeepingDeferredText() async {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock, text: "fallback transcript")
    let engine = OverlayStateTestEngine()
    engine.deferOutcome = .deferredInsertArmed
    engine.deferredInsertShortcutValue = nil
    engine.deferredInsertFailureValue = "Paste Here hotkey registration failed"
    engine.pasteTargetAppNameValue = "Pensieve"
    let deferCalled = expectation(description: "deferred insert fallback")
    engine.onDefer = { deferCalled.fulfill() }
    state.engine = engine
    state.insertCaretInCodescribeProbe = { true }

    state.relayInsertPasteIntent()
    await fulfillment(of: [deferCalled], timeout: 1)
    await Task.yield()

    XCTAssertEqual(state.toast, "Paste Here hotkey registration failed")
    XCTAssertEqual(engine.deferredText, "fallback transcript")
    XCTAssertNil(engine.copiedTaggedText)
    XCTAssertNil(engine.pastedText)
  }

  func testInsertShowsCopiedToastWhenControllerGuardDegrades() async {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock, text: "belt and braces transcript")
    let engine = OverlayStateTestEngine()
    engine.pasteOutcome = .copiedToClipboard
    engine.deferredInsertShortcutValue = nil
    engine.pasteTargetAppNameValue = "Pensieve"
    engine.pasteFrontmostAppNameValue = "Alacritty"
    let pasteCalled = expectation(description: "paste called")
    engine.onPaste = { pasteCalled.fulfill() }
    state.engine = engine
    state.insertCaretInCodescribeProbe = { false }

    state.relayInsertPasteIntent()
    await fulfillment(of: [pasteCalled], timeout: 1)
    await Task.yield()

    XCTAssertEqual(engine.pastedText, "belt and braces transcript")
    XCTAssertEqual(state.toast, "copied")
  }

  func testStopCopyShowsPassiveFooterWithoutChangingTerminalState() {
    for delivery in [
      CsTranscriptDelivery.copiedToClipboard, .sinkAccepted, .deferredInsertArmed,
    ] {
      let state = OverlayState()
      let engine = OverlayStateTestEngine()
      state.engine = engine
      state.handleRecordingStarted()
      var ended: [String] = []
      var stopped = 0
      state.onCaptureEnded = { ended.append($0) }
      state.onRecordingStopped = { stopped += 1 }

      projectText(
        "stop transcript", to: state, canPaste: true, canInsert: true,
        canCopy: true, canRetranscribe: true, canFormat: true, canSendToAgent: true,
        terminal: true, delivery: delivery, reducerAction: "session_ended")

      XCTAssertEqual(state.toast, delivery == .copiedToClipboard ? "copied" : nil)
      XCTAssertNil(state.errorMessage)
      XCTAssertEqual(state.mode, .formatted)
      XCTAssertTrue(state.terminal)
      XCTAssertTrue(state.finalized)
      XCTAssertFalse(state.recording)
      XCTAssertTrue(state.canPaste)
      XCTAssertTrue(state.canInsert)
      XCTAssertTrue(state.canCopy)
      XCTAssertTrue(state.canRetranscribe)
      XCTAssertTrue(state.canFormat)
      XCTAssertTrue(state.canSendToAgent)
      XCTAssertEqual(state.activeText, "stop transcript")
      XCTAssertEqual(ended, ["overlay-state-tests"])
      XCTAssertEqual(stopped, 1)
      XCTAssertEqual(engine.pasteCallCount, 0)
      XCTAssertNil(engine.deferredText)
      XCTAssertNil(engine.copiedTaggedText)
    }
  }

  func testStopCopyFooterIgnoresRevisionReplayAndRetiredTake() throws {
    let state = OverlayState()
    projectText(
      "stop transcript", to: state, terminal: true, lifecycleTerminal: false,
      delivery: .copiedToClipboard, sessionId: "old", reducerAction: "apply_manual_edit")
    XCTAssertNil(state.toast, "document revision is not stop delivery")

    projectText(
      "stop transcript", to: state, terminal: true, delivery: .copiedToClipboard,
      sessionId: "old", reducerAction: "session_ended")
    XCTAssertEqual(state.toast, "copied")
    let copiedTerminal = try XCTUnwrap(state.latestTranscriptProjection)
    state.showFooterNotice("new notice", persists: true)
    state.applyTranscriptProjection(copiedTerminal)
    XCTAssertEqual(state.toast, "new notice", "replay cannot restart the copied notice")

    projectText("new capture", to: state, sessionId: "new")
    state.showFooterNotice("current notice", persists: true)
    projectText(
      "old transcript", to: state, terminal: true, delivery: .copiedToClipboard,
      sessionId: "old", reducerAction: "session_ended")
    XCTAssertEqual(state.toast, "current notice")
    XCTAssertEqual(state.activeText, "new capture")
    XCTAssertFalse(state.finalized)
  }

  func testInsertShowsAccessibilityPermissionToastWhenEventPostingDenied() async {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock, text: "permission transcript")
    let engine = OverlayStateTestEngine()
    engine.pasteOutcome = .accessibilityPermissionNeeded
    engine.deferredInsertFailureValue = "Paste Here hotkey registration failed"
    engine.pasteTargetAppNameValue = "Pensieve"
    engine.pasteFrontmostAppNameValue = "Pensieve"
    let pasteCalled = expectation(description: "permission fallback called")
    engine.onPaste = { pasteCalled.fulfill() }
    state.engine = engine
    state.insertCaretInCodescribeProbe = { false }

    state.relayInsertPasteIntent()
    await fulfillment(of: [pasteCalled], timeout: 1)
    await Task.yield()

    XCTAssertEqual(engine.pastedText, "permission transcript")
    XCTAssertEqual(state.toast, "no ax")
  }

  func testRailCopyRelaysToControllerWithoutOptimisticProjectionMutation() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    projectText(
      "projected transcript",
      to: state,
      phase: "formatted",
      canPaste: true,
      canInsert: true,
      canCopy: true,
      canRetranscribe: true,
      canFormat: true,
      terminal: true
    )
    let copied = expectation(description: "copy intent reached controller")
    engine.onCopyTagged = { copied.fulfill() }

    state.relayIntent(.copy)
    await fulfillment(of: [copied], timeout: 1)

    XCTAssertEqual(engine.copiedTaggedText, "projected transcript")
    XCTAssertEqual(state.mode, .formatted)
    XCTAssertEqual(state.formattedText, "projected transcript")
    XCTAssertEqual(state.revision, 1)
    XCTAssertTrue(state.canPaste)
    XCTAssertTrue(state.canInsert)
    XCTAssertTrue(state.canCopy)
    XCTAssertTrue(state.canRetranscribe)
    XCTAssertTrue(state.canFormat)
    XCTAssertTrue(state.terminal)
    XCTAssertEqual(state.toast, "copied")
  }

  func testRailInsertRelaysToControllerWithoutOptimisticProjectionMutation() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    engine.pasteOutcome = .accessibilityPermissionNeeded
    state.engine = engine
    state.insertCaretInCodescribeProbe = { false }
    projectText(
      "projected transcript",
      to: state,
      phase: "formatted",
      canPaste: true,
      canInsert: true,
      canCopy: true,
      canRetranscribe: true,
      canFormat: true,
      terminal: true
    )
    let pasted = expectation(description: "insert intent reached controller")
    engine.onPaste = { pasted.fulfill() }

    state.relayIntent(.insertPaste)
    await fulfillment(of: [pasted], timeout: 1)

    XCTAssertEqual(engine.pastedText, "projected transcript")
    XCTAssertEqual(state.mode, .formatted)
    XCTAssertEqual(state.formattedText, "projected transcript")
    XCTAssertEqual(state.revision, 1)
    XCTAssertTrue(state.canPaste)
    XCTAssertTrue(state.canInsert)
    XCTAssertTrue(state.canCopy)
    XCTAssertTrue(state.canRetranscribe)
    XCTAssertTrue(state.canFormat)
    XCTAssertTrue(state.terminal)
    XCTAssertEqual(state.toast, "no ax")
    XCTAssertNil(state.errorMessage)
  }

  func testEngineRevisionReplacesTerminalDocumentWithoutALocalEdit() {
    let state = OverlayState()
    projectText("Tekst bazowy", to: state, terminal: true, reducerRevision: 7)
    let text = "  Tekst poprawiony\nraz raz  "
    projectText(
      text, to: state, canCopy: true, terminal: true, reducerRevision: 8,
      reducerAction: "apply_manual_edit", manualEditReceipt: "user-edit-test-7-8")
    XCTAssertEqual(Array(state.activeText.utf8), Array(text.utf8))
    XCTAssertEqual(state.revision, 8)
    XCTAssertEqual(state.userRevisionProvenance, "user-edit-test-7-8")
    XCTAssertEqual(OverlayIntentRail.projectedIntents(for: state), [.copy, .sendToAgent, .close])
  }

  private func emptyRecoveryProjection(
    sequence: UInt64, text: String = "", revision: UInt64 = 0,
    receipt: CsManualDocumentRevisionReceipt? = nil
  ) -> CsTranscriptProjectionEvent {
    transcriptProjection(
      sequence: sequence, emittedAt: "2026-10-03T00:00:00Z",
      sessionId: "empty-native-recovery", renderedText: text,
      phase: "coverage_refused", terminal: true,
      reducerAction: receipt == nil ? "session_ended" : "apply_manual_edit",
      reducerRevision: revision, captureEpoch: 7,
      sampleStart: 0, sampleEnd: 0, documentIndex: 0, label: "",
      canCopy: !text.isEmpty, canRetranscribe: true,
      lifecycleTerminal: receipt == nil, acousticReceipts: [],
      documentRevisionReceipt: receipt
    )
  }

  private func emptyRecoveryReceipt(
    text: String, provenance: CsDocumentRevisionProvenance = .userEdit,
    sessionId: String = "empty-native-recovery", source: UInt64 = 0,
    revision: UInt64 = 1, epoch: UInt64? = 7, captureReceipt: String? = "owned-capture"
  ) -> CsManualDocumentRevisionReceipt {
    CsManualDocumentRevisionReceipt(
      receiptId: "user-edit-empty-native-0-1", provenance: provenance,
      sessionId: sessionId, sourceRevision: source, revision: revision,
      renderedText: text, captureEpoch: epoch, captureReceiptId: captureReceipt
    )
  }

  func testFirstHumanDocumentFinishesPendingOnlyThroughDocumentProjection() async {
    for newerDraft in [false, true] {
      let state = OverlayState()
      let engine = OverlayStateTestEngine()
      state.engine = engine
      var captureEnds: [String] = []
      state.onCaptureEnded = { captureEnds.append($0) }
      state.applyTranscriptProjection(emptyRecoveryProjection(sequence: 1))
      XCTAssertTrue(state.isTranscriptEditable)
      state.beginTranscriptEdit()
      let text = "  Odzyskany tekst\nraz raz  "
      state.updateRevisionDraft(text)
      let requested = expectation(description: "first human document sent to Rust")
      engine.onRevision = { requested.fulfill() }
      state.commitRevisionDraft()
      await fulfillment(of: [requested], timeout: 1)
      XCTAssertTrue(state.revisionCommitPending)
      XCTAssertEqual(state.activeText, "", "ACK cannot commit or paint the human document")
      XCTAssertEqual(engine.revisionRequests.first?.sourceRevision, 0)
      if newerDraft { state.updateRevisionDraft(text + " późniejszy szkic") }
      let endedBeforeRevision = captureEnds
      let receipt = emptyRecoveryReceipt(text: text)
      state.applyTranscriptProjection(
        emptyRecoveryProjection(sequence: 2, text: text, revision: 1, receipt: receipt))
      XCTAssertFalse(state.revisionCommitPending)
      XCTAssertEqual(Array(state.activeText.utf8), Array(text.utf8))
      XCTAssertEqual(state.revision, 1)
      XCTAssertEqual(state.userRevisionProvenance, receipt.receiptId)
      XCTAssertEqual(state.revisionDraft, newerDraft ? text + " późniejszy szkic" : text)
      XCTAssertEqual(state.isRevisionDraftDirty, newerDraft)
      XCTAssertTrue(state.isTranscriptEditable)
      XCTAssertEqual(state.mode, .coverageRefused, "human recovery cannot certify capture")
      XCTAssertEqual(
        captureEnds, endedBeforeRevision, "a document receipt cannot end capture again")
      XCTAssertTrue(state.latestTranscriptProjection?.acousticReceipts.isEmpty == true)
      XCTAssertNil(state.latestTranscriptProjection?.sealCoverage)
    }
  }

  func testDirectDocumentEditReceiptSettlesPendingAndKeepsANewerDraft() async {
    for newerDraft in [false, true] {
      let state = OverlayState()
      let engine = OverlayStateTestEngine()
      state.engine = engine
      state.applyTranscriptProjection(
        emptyRecoveryProjection(sequence: 1, text: "Original direct document"))
      state.beginTranscriptEdit()
      let proposed = "  Poprawiony bezpośredni tekst\nIwo Iwo Iwo Iwo Iwo  "
      state.updateRevisionDraft(proposed)
      let requested = expectation(description: "direct edit submitted")
      engine.onRevision = { requested.fulfill() }
      state.commitRevisionDraft()
      await fulfillment(of: [requested], timeout: 1)
      XCTAssertTrue(state.revisionCommitPending)
      XCTAssertEqual(state.activeText, "Original direct document", "ACK does not paint")
      if newerDraft { state.updateRevisionDraft(proposed + " następna poprawka") }
      var projection = emptyRecoveryProjection(
        sequence: 2, text: proposed, revision: 1,
        receipt: CsManualDocumentRevisionReceipt(
          receiptId: "user-edit-direct-empty-native-recovery-1", provenance: .userEdit,
          sessionId: "empty-native-recovery", sourceRevision: 0, revision: 1,
          renderedText: proposed, captureEpoch: 7,
          captureReceiptId: "direct-publication-test"))
      projection.reducerAction = "apply_direct_document_revision"
      projection.phase = "formatted"
      state.applyTranscriptProjection(projection)
      XCTAssertFalse(
        state.revisionCommitPending, "the matching direct projection completes the edit")
      XCTAssertNil(state.revisionCommitError)
      XCTAssertEqual(state.activeText, proposed)
      XCTAssertEqual(state.revisionDraft, newerDraft ? proposed + " następna poprawka" : proposed)
      XCTAssertEqual(state.isRevisionDraftDirty, newerDraft)
      XCTAssertTrue(state.isTranscriptEditable)
      XCTAssertTrue(state.latestTranscriptProjection?.acousticReceipts.isEmpty == true)
    }
  }

  func testMalformedDirectDocumentReceiptCannotSettlePendingEdit() async {
    let proposed = "Poprawione słowa"
    for receipt in [
      emptyRecoveryReceipt(text: proposed, provenance: .formatter),
      emptyRecoveryReceipt(text: proposed, sessionId: "foreign"),
      emptyRecoveryReceipt(text: proposed, source: 1),
      emptyRecoveryReceipt(text: proposed, revision: 2),
      emptyRecoveryReceipt(text: proposed + " other"),
      emptyRecoveryReceipt(text: proposed, epoch: 8),
      emptyRecoveryReceipt(text: proposed, captureReceipt: ""),
    ] {
      let state = OverlayState()
      let engine = OverlayStateTestEngine()
      state.engine = engine
      state.applyTranscriptProjection(
        emptyRecoveryProjection(sequence: 1, text: "Original direct document"))
      state.beginTranscriptEdit()
      state.updateRevisionDraft(proposed)
      let requested = expectation(description: "direct edit remains pending")
      engine.onRevision = { requested.fulfill() }
      state.commitRevisionDraft()
      await fulfillment(of: [requested], timeout: 1)
      var projection = emptyRecoveryProjection(
        sequence: 2, text: proposed, revision: 1, receipt: receipt)
      projection.reducerAction = "apply_direct_document_revision"
      state.applyTranscriptProjection(projection)
      XCTAssertTrue(
        state.revisionCommitPending, "foreign or malformed evidence cannot complete an edit")
      XCTAssertNil(state.userRevisionProvenance)
      XCTAssertEqual(state.revisionDraft, proposed)
    }
  }

  func testEndedErrorDocumentKeepsItsExplicitFormatAction() async {
    for phase in ["error", "coverage_refused", "formatted"] {
      let state = OverlayState()
      let engine = OverlayStateTestEngine()
      state.engine = engine
      projectText("Zachowany długi tekst", to: state, phase: phase, canFormat: true, terminal: true)
      XCTAssertTrue(
        OverlayIntentRail.projectedIntents(for: state).contains(.format),
        "producer-authorized review is available after Stop even with diagnostics")
      state.formatTranscript(at: .smart)
      for _ in 0..<30 { await Task.yield() }
      XCTAssertEqual(engine.formatterRequests.count, 1)
      XCTAssertEqual(engine.formatterRequests.first?.sourceRevision, state.revision)
      XCTAssertEqual(state.activeText, "Zachowany długi tekst", "ACK never paints")
    }
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    projectText("Zachowane", to: state, phase: "error", canFormat: false, terminal: true)
    state.formatTranscript(at: .smart)
    for _ in 0..<10 { await Task.yield() }
    XCTAssertFalse(OverlayIntentRail.projectedIntents(for: state).contains(.format))
    XCTAssertTrue(engine.formatterRequests.isEmpty)
  }

  func testRetranscribeWaitsForAcknowledgementAndMatchingProjectionInEitherOrder() async {
    for projectionFirst in [false, true] {
      let state = OverlayState()
      let engine = OverlayStateTestEngine()
      state.engine = engine
      engine.lastSessionAudioPathValue = "/tmp/synthetic-retranscribe-order.wav"
      engine.transcriptionText = "Iwo Iwo Iwo Iwo Iwo po poprawie"
      state.applyTranscriptProjection(
        transcriptProjection(
          sequence: 1, emittedAt: "2026-10-17T00:00:00Z",
          sessionId: "retranscribe-order", renderedText: "Original",
          phase: "formatted", terminal: true, reducerAction: "session_ended",
          reducerRevision: 7, captureEpoch: 7, canRetranscribe: true,
          canFormat: true, lifecycleTerminal: true))
      let projected = transcriptProjection(
        sequence: 2, emittedAt: "2026-10-17T00:00:01Z",
        sessionId: "retranscribe-order", renderedText: engine.transcriptionText,
        phase: "formatted", terminal: true, reducerAction: "apply_direct_document_revision",
        reducerRevision: 8, captureEpoch: 7, canRetranscribe: true, canFormat: true,
        lifecycleTerminal: false,
        documentRevisionReceipt: CsManualDocumentRevisionReceipt(
          receiptId: "retranscribe-direct-retranscribe-order-8", provenance: .retranscribe,
          sessionId: "retranscribe-order", sourceRevision: 7, revision: 8,
          renderedText: engine.transcriptionText, captureEpoch: 7,
          captureReceiptId: "direct-publication-test"))
      let gate = ExpectationGate(expectation(description: "retranscribe commit awaiting ACK"))
      engine.retranscribeCommitHandler = { session, source, text in
        if projectionFirst { state.applyTranscriptProjection(projected) }
        await gate.wait()
        return CsUserRevisionResult(
          sessionId: session, sourceRevision: source, revision: source + 1,
          renderedText: text, provenanceReceipt: "retranscribe-direct-retranscribe-order-8")
      }
      state.retranscribe(pass: .fullHq)
      await fulfillment(of: [gate.entered], timeout: 1)
      XCTAssertTrue(state.retranscribePending)
      if !projectionFirst {
        gate.release()
        for _ in 0..<40 { await Task.yield() }
        XCTAssertTrue(
          state.retranscribePending, "ACK alone must not unblock actions on the old CAS")
        XCTAssertEqual(state.activeText, "Original")
      }
      state.formatTranscript(at: .smart)
      for _ in 0..<10 { await Task.yield() }
      XCTAssertTrue(
        engine.formatterRequests.isEmpty, "a result still in transit owns the operation slot")
      if projectionFirst { gate.release() } else { state.applyTranscriptProjection(projected) }
      for _ in 0..<50 { await Task.yield() }
      XCTAssertFalse(state.retranscribePending)
      XCTAssertFalse(state.documentOperationPending)
      XCTAssertEqual(state.activeText, engine.transcriptionText)
      XCTAssertTrue(state.latestTranscriptProjection?.acousticReceipts.isEmpty == true)
    }
  }

  func testMalformedFirstDocumentReceiptCannotCompletePendingDraft() async {
    let text = "Odzyskany tekst"
    let receipts = [
      emptyRecoveryReceipt(text: text, provenance: .formatter),
      emptyRecoveryReceipt(text: text, sessionId: "other-capture"),
      emptyRecoveryReceipt(text: text, source: 1),
      emptyRecoveryReceipt(text: text, revision: 2),
      emptyRecoveryReceipt(text: text + " altered"),
      emptyRecoveryReceipt(text: text, epoch: 8),
      emptyRecoveryReceipt(text: text, epoch: nil),
      emptyRecoveryReceipt(text: text, captureReceipt: ""),
    ]
    for receipt in receipts {
      let state = OverlayState()
      let engine = OverlayStateTestEngine()
      state.engine = engine
      state.applyTranscriptProjection(emptyRecoveryProjection(sequence: 1))
      state.beginTranscriptEdit()
      state.updateRevisionDraft(text)
      let requested = expectation(description: "pending draft before malformed receipt")
      engine.onRevision = { requested.fulfill() }
      state.commitRevisionDraft()
      await fulfillment(of: [requested], timeout: 1)
      XCTAssertTrue(state.revisionCommitPending)
      state.updateRevisionDraft(text + " local")
      state.applyTranscriptProjection(
        emptyRecoveryProjection(sequence: 2, text: text, revision: 1, receipt: receipt))
      XCTAssertTrue(state.revisionCommitPending, "invalid receipt cannot acknowledge the draft")
      XCTAssertNil(state.userRevisionProvenance)
      XCTAssertEqual(state.revisionDraft, text + " local")
    }
  }

  func testUserEditCommitsOnlyThroughReturnedRustProjection() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    projectText(
      "Tekst bazowy",
      to: state,
      canPaste: true,
      canInsert: true,
      canCopy: true,
      terminal: true,
      sessionId: "revision-session",
      reducerRevision: 7
    )
    XCTAssertTrue(state.isTranscriptEditable, "a sealed formatted take is the editor")
    XCTAssertEqual(state.canvasText, "Tekst bazowy")

    state.beginTranscriptEdit()
    XCTAssertTrue(state.isEditingTranscript)
    state.updateRevisionDraft("Tekst poprawiony")
    XCTAssertTrue(state.isRevisionDraftDirty)
    XCTAssertEqual(state.canvasText, "Tekst poprawiony", "the canvas paints the local draft")
    XCTAssertEqual(state.formattedText, "Tekst bazowy", "typing never touches projected truth")
    XCTAssertEqual(state.activeText, "Tekst bazowy", "delivery never reads the draft")
    XCTAssertEqual(
      OverlayIntentRail.projectedIntents(for: state),
      [.commitRevision, .discardRevision, .close]
    )

    let requested = expectation(description: "revision intent reached Rust bridge")
    engine.onRevision = { requested.fulfill() }
    state.relayIntent(.commitRevision)
    await fulfillment(of: [requested], timeout: 1)

    XCTAssertEqual(
      engine.revisionRequests,
      [
        OverlayStateTestEngine.RevisionRequest(
          sessionId: "revision-session",
          sourceRevision: 7,
          renderedText: "Tekst poprawiony"
        )
      ]
    )
    XCTAssertEqual(state.formattedText, "Tekst bazowy", "FFI acknowledgement is not projection")
    XCTAssertEqual(
      state.canvasText, "Tekst poprawiony", "draft stays visible until the ledger answers")
    XCTAssertEqual(state.revision, 7)
    XCTAssertTrue(state.revisionCommitPending)
    XCTAssertTrue(
      state.isTranscriptEditable, "typing remains available while a revision is in flight")
    XCTAssertEqual(OverlayIntentRail.projectedIntents(for: state), [])

    projectText(
      "Tekst poprawiony",
      to: state,
      canPaste: true,
      canInsert: true,
      canCopy: true,
      terminal: true,
      sessionId: "revision-session",
      reducerRevision: 8,
      reducerAction: "apply_manual_edit",
      manualEditReceipt: "user-edit-revision-session-7-8-1"
    )

    XCTAssertEqual(state.formattedText, "Tekst poprawiony")
    XCTAssertEqual(state.revisionDraft, "Tekst poprawiony")
    XCTAssertFalse(state.isRevisionDraftDirty)
    XCTAssertEqual(state.revision, 8)
    XCTAssertFalse(state.revisionCommitPending)
    XCTAssertTrue(state.isTranscriptEditable, "the new revision is editable again")
    XCTAssertEqual(state.userRevisionProvenance, "user-edit-revision-session-7-8-1")
    XCTAssertEqual(
      OverlayIntentRail.projectedIntents(for: state),
      [.insertPaste, .copy, .sendToAgent, .close],
      "delivery actions return only after the new ledger projection"
    )

    state.insertCaretInCodescribeProbe = { false }
    let pasted = expectation(description: "new revision reached delivery")
    engine.onPaste = { pasted.fulfill() }
    state.relayIntent(.insertPaste)
    await fulfillment(of: [pasted], timeout: 1)
    XCTAssertEqual(engine.pastedText, "Tekst poprawiony")
  }

  func testFocusExitCommitsDirtyDraftAfterClickGrace() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    projectText("Ledger text", to: state, terminal: true, reducerRevision: 3)

    state.beginTranscriptEdit()
    state.updateRevisionDraft("Focus-exit draft")
    state.endTranscriptEdit()
    XCTAssertFalse(state.isEditingTranscript)
    XCTAssertTrue(engine.revisionRequests.isEmpty, "a focus exit waits one click before FFI")

    let requested = expectation(description: "focus-exit commit crossed the bridge")
    engine.onRevision = { requested.fulfill() }
    await fulfillment(of: [requested], timeout: 2)
    XCTAssertEqual(engine.revisionRequests.map(\.renderedText), ["Focus-exit draft"])
    XCTAssertTrue(state.revisionCommitPending)
    XCTAssertEqual(state.formattedText, "Ledger text", "still the ledger's bytes until projection")
  }

  func testDiscardAndCloseCancelDraftWithoutCreatingRevision() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    projectText("Ledger text", to: state, terminal: true, reducerRevision: 3)

    // Escape: the canvas discards, then resigns.
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Escaped draft")
    state.discardRevisionDraft()
    state.endTranscriptEdit()
    XCTAssertEqual(state.revisionDraft, "Ledger text")
    XCTAssertEqual(state.canvasText, "Ledger text")

    // Focus exit, then an explicit Discard inside the grace window.
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Focus-exit draft")
    state.endTranscriptEdit()
    state.discardRevisionDraft()
    XCTAssertEqual(state.revisionDraft, "Ledger text")

    // Close with a dirty draft.
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Close draft")
    state.close()
    XCTAssertEqual(state.formattedText, "Ledger text")
    XCTAssertEqual(state.revisionDraft, "Ledger text")

    try? await Task.sleep(
      nanoseconds: OverlayState.focusExitCommitGraceNanoseconds + 200_000_000)
    XCTAssertTrue(
      engine.revisionRequests.isEmpty,
      "discard and close must cancel every deferred focus commit"
    )
    XCTAssertFalse(state.revisionCommitPending)
  }

  func testListeningCanvasIsReadOnlyAndTheDraftFollowsProjection() {
    let state = OverlayState()
    projectText("live words", to: state)
    XCTAssertFalse(state.isTranscriptEditable)
    state.beginTranscriptEdit()
    XCTAssertFalse(state.isEditingTranscript, "a live take never takes the keyboard")
    state.updateRevisionDraft("typed into a live take")
    XCTAssertEqual(state.canvasText, "live words")
    XCTAssertFalse(state.isRevisionDraftDirty)

    projectText("live words and more", to: state)
    XCTAssertEqual(state.canvasText, "live words and more")
    projectText("sealed words", to: state, terminal: true)
    XCTAssertTrue(state.isTranscriptEditable)
    XCTAssertEqual(state.revisionDraft, "sealed words", "the seal seeds the draft")
    XCTAssertEqual(state.canvasText, "sealed words")
  }

  func testPendingPaintRangesUseTheirOwnUnicodeBytesAndClearOnSettlement() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    let text = "A 🐢 e\u{301} Z"
    state.applyCompactProjection(
      CsCompactProjection(
        sessionId: "pending-ranges", captureEpoch: 1, sequence: 1,
        text: text, degraded: false, evidence: [],
        pendingRanges: [
          CsPendingRange(utf16Start: 2, utf16End: 4),
          CsPendingRange(utf16Start: 5, utf16End: 7),
          CsPendingRange(utf16Start: 3, utf16End: 4),
          CsPendingRange(utf16Start: 8, utf16End: UInt32.max),
          CsPendingRange(utf16Start: 40, utf16End: 45),
          CsPendingRange(utf16Start: 7, utf16End: 2),
        ]))
    XCTAssertEqual(
      state.canvasPendingRanges,
      [
        NSRange(location: 2, length: 2), NSRange(location: 5, length: 2),
        NSRange(location: 8, length: 1),
      ])
    XCTAssertEqual(Array(state.canvasText.utf8), Array(text.utf8))
    XCTAssertEqual(state.activeText, "", "Paint metadata grants no document authority")
    projectText(text, to: state, terminal: true, sessionId: "pending-ranges")
    XCTAssertTrue(state.canvasPendingRanges.isEmpty)
    XCTAssertFalse(state.animatesTranscriptCaret)
    XCTAssertEqual(Array(state.canvasText.utf8), Array(text.utf8))
    state.beginTranscriptEdit()
    state.updateRevisionDraft("edited")
    XCTAssertTrue(state.canvasPendingRanges.isEmpty)
  }

  func testLivePreviewPaintDoesNotBecomeDocumentOrSurviveItsTerminal() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    state.applyCompactProjection(
      CsCompactProjection(
        sessionId: "preview-only", captureEpoch: 1, sequence: 1,
        text: "Iwo Iwo Iwo Iwo Iwo", degraded: false, evidence: []))
    XCTAssertEqual(state.canvasText, "Iwo Iwo Iwo Iwo Iwo")
    XCTAssertEqual(state.activeText, "")
    XCTAssertFalse(state.isRevisionDraftDirty)
    XCTAssertFalse(state.isTranscriptEditable)
    XCTAssertFalse(state.canPaste)
    XCTAssertFalse(state.canInsert)
    XCTAssertFalse(state.canSendToAgent)

    state.handleRecordingFinalising()
    state.applyCompactProjection(
      CsCompactProjection(
        sessionId: "preview-only", captureEpoch: 1, sequence: 2,
        text: "Iwo Iwo Iwo Iwo Iwo. Koniec.", degraded: false, evidence: []))
    XCTAssertEqual(state.canvasText, "Iwo Iwo Iwo Iwo Iwo. Koniec.")
    XCTAssertEqual(state.activeText, "")

    projectText("Przyjęty tekst", to: state, terminal: true, sessionId: "preview-only")
    XCTAssertEqual(state.canvasText, "Przyjęty tekst")
    XCTAssertEqual(state.activeText, "Przyjęty tekst")
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Moja poprawka")
    state.applyCompactProjection(
      CsCompactProjection(
        sessionId: "preview-only", captureEpoch: 1, sequence: 3,
        text: "Późny podgląd", degraded: false, evidence: []))
    XCTAssertEqual(state.canvasText, "Moja poprawka")
    XCTAssertEqual(state.activeText, "Przyjęty tekst")
    state.discardRevisionDraft()
    state.endTranscriptEdit()
  }

  func testLivePreviewDoesNotBorrowUncertainSpansFromDifferentDocumentBytes() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    state.applyTranscriptProjection(
      transcriptProjection(
        sequence: 1, emittedAt: "2026-10-13T05:00:00Z", sessionId: "preview-spans",
        renderedText: "Iwo Iwo Iwo", phase: "listening", terminal: false,
        reducerAction: "record_ledger_projection",
        uncertainSpans: [a6Span(utf16Start: 0, utf16End: 3)]))
    XCTAssertEqual(state.canvasUncertainWords.count, 1)
    state.applyCompactProjection(
      CsCompactProjection(
        sessionId: "preview-spans", captureEpoch: 1, sequence: 1,
        text: "Nowe Iwo Iwo Iwo", degraded: false, evidence: []))
    XCTAssertEqual(state.canvasText, "Nowe Iwo Iwo Iwo")
    XCTAssertTrue(state.canvasUncertainWords.isEmpty, "document spans cannot index preview bytes")
    XCTAssertEqual(state.activeText, "Iwo Iwo Iwo")
    state.applyCompactProjection(
      CsCompactProjection(
        sessionId: "preview-spans", captureEpoch: 1, sequence: 2,
        text: "Iwo Iwo Iwo", degraded: false, evidence: []))
    XCTAssertEqual(state.canvasUncertainWords.count, 1)
  }

  func testEditingAndDirtyDraftHoldAutoHide() {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock)
    let engine = OverlayStateTestEngine()
    state.engine = engine
    var closeCount = 0
    state.onClose = { closeCount += 1 }

    clock.now = 1
    state.beginTranscriptEdit()
    clock.now = 100
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 0, "a caret in the canvas holds the panel")

    state.updateRevisionDraft("ready transcript, corrected")
    state.discardRevisionDraft()
    state.endTranscriptEdit()
    clock.now = 101
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 0)
    clock.now = 200
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 1, "a clean canvas re-arms the usual countdown")
  }

  func testOneShotFormatterForwardsEveryLevelWithoutWritingSettings() async {
    for level in FormattingPolicyOption.allCases {
      let state = OverlayState()
      let engine = OverlayStateTestEngine()
      engine.persistedPolicy = OverlayPolicySnapshot(autoFormatLevel: .smart)
      state.engine = engine
      state.handleRecordingPreparing()
      projectText(
        "source words for one-shot formatting", to: state,
        canCopy: true, canFormat: true, terminal: true,
        sessionId: "one-shot", reducerRevision: 11)
      let requested = expectation(description: "one-shot level forwarded")
      engine.onFormatter = { requested.fulfill() }

      state.formatTranscript(at: level)
      await fulfillment(of: [requested], timeout: 1)

      XCTAssertEqual(
        engine.formatterRequests,
        [.init(sessionId: "one-shot", sourceRevision: 11, level: level)])
      XCTAssertEqual(engine.persistedPolicy.autoFormatLevel, .smart)
      XCTAssertEqual(state.autoFormatLevel, .smart)
      XCTAssertEqual(state.formattedText, "source words for one-shot formatting")
      XCTAssertTrue(state.formatterCommitPending, "only a reducer projection repaints")
    }
  }

  func testFormatCommitsOnlyThroughFormatterProjectionAndFailureStaysVisible() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    projectText(
      "tekst bazowy do formatowania",
      to: state,
      canCopy: true,
      canFormat: true,
      terminal: true,
      sessionId: "formatter-session",
      reducerRevision: 11
    )
    let requested = expectation(description: "formatter intent reached Rust bridge")
    engine.onFormatter = { requested.fulfill() }

    state.relayIntent(.format)
    await fulfillment(of: [requested], timeout: 1)

    XCTAssertEqual(
      engine.formatterRequests,
      [OverlayStateTestEngine.FormatterRequest(sessionId: "formatter-session", sourceRevision: 11)]
    )
    XCTAssertEqual(state.formattedText, "tekst bazowy do formatowania")
    XCTAssertTrue(state.formatterCommitPending)
    XCTAssertTrue(OverlayIntentRail.projectedIntents(for: state).isEmpty)

    projectText(
      "tekst bazowy do formatowania",
      to: state,
      canCopy: true,
      canFormat: true,
      terminal: true,
      lifecycleTerminal: false,
      sessionId: "formatter-session",
      reducerRevision: 12,
      reducerAction: "derived_projection",
      label: "formatter-derived-formatter-session-12-9223372036854775809",
      deliveryText: engine.formatterRenderedText
    )

    XCTAssertEqual(state.formattedText, engine.formatterRenderedText)
    XCTAssertEqual(state.latestTranscriptProjection?.renderedText, "tekst bazowy do formatowania")
    XCTAssertEqual(state.revision, 12)
    XCTAssertFalse(state.formatterCommitPending)
    XCTAssertNil(state.formatterError)
    XCTAssertNil(state.userRevisionProvenance, "formatter is not a human correction")

    engine.formatterShouldFail = true
    let refused = expectation(description: "second formatter request was refused")
    engine.onFormatter = { refused.fulfill() }
    state.relayIntent(.format)
    await fulfillment(of: [refused], timeout: 1)
    await Task.yield()

    XCTAssertFalse(state.formatterCommitPending)
    XCTAssertEqual(state.formattedText, engine.formatterRenderedText)
    XCTAssertTrue(state.formatterError?.contains("gateway unavailable") == true)
  }

  func testDerivedOverlayDisplaysSmartButSendsRawToAgent() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    let raw = " Iwo yyy [laugh] plan.\n"
    projectText(raw, to: state, terminal: true, reducerRevision: 11)
    projectText(
      raw, to: state, terminal: true, lifecycleTerminal: false,
      reducerRevision: 11, reducerAction: "derived_projection",
      label: "formatter-derived-test", deliveryText: "Smart version")
    XCTAssertEqual(state.formattedText, "Smart version")
    XCTAssertEqual(state.latestTranscriptProjection?.renderedText, raw)
    let delivered = expectation(description: "Raw delivered to agent")
    engine.onAssistiveSend = { delivered.fulfill() }
    state.sendToAgent()
    await fulfillment(of: [delivered], timeout: 1)
    XCTAssertEqual(engine.sentAssistiveTexts, [raw])
  }

  func testLightPlusDeadlineReceiptKeepsRawAndShowsNotice() {
    let state = OverlayState()
    projectText("Iwo yyy [laugh] plan", to: state, terminal: true, reducerRevision: 11)
    projectText(
      "Iwo yyy [laugh] plan", to: state, terminal: true, lifecycleTerminal: false,
      reducerRevision: 11, reducerAction: "light_plus_tick_deadline",
      label: "Light+ skipped — delivered Raw")
    XCTAssertEqual(state.formattedText, "Iwo yyy [laugh] plan")
    XCTAssertEqual(state.toast, "Light+ skipped — delivered Raw")
  }

  func testCloseIsImmediateAndAgentButtonUsesControllerDelivery() async {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now })
    state.engine = engine
    state.applyIndicatorMode(.assistive)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("ready transcript", to: state, terminal: true)
    state.finishControllerRecording()
    var closeCount = 0
    var sentText: String?
    state.onClose = { closeCount += 1 }
    state.onCloseIntent = { closeCount += 1 }
    state.onSendToAgent = { sentText = $0 }
    let delivered = expectation(description: "agent button delivered")
    engine.onAssistiveSend = { delivered.fulfill() }

    state.sendToAgent()
    await fulfillment(of: [delivered], timeout: 1)
    XCTAssertEqual(sentText, "ready transcript")
    XCTAssertEqual(engine.sentAssistiveTexts, ["ready transcript"])
    XCTAssertEqual(closeCount, 1)

    state.close()
    XCTAssertEqual(closeCount, 2, "explicit close intent stays immediate")
  }

  func testAgentAutoSendDefaultsOffAndKeepsTranscriptForExplicitSend() async {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now }, autoSendEnabled: { false })
    state.engine = engine
    state.applyIndicatorMode(.assistive)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("kept for review", to: state, terminal: true)
    state.finishControllerRecording()
    XCTAssertNil(state.autoHideDeadline)

    clock.now = 5
    state.fireAutoHideNowForTests(armedDeadline: 5)
    await Task.yield()
    XCTAssertTrue(engine.sentAssistiveTexts.isEmpty)
    XCTAssertEqual(state.activeText, "kept for review")
    XCTAssertNil(state.autoHideDeadline)

    let delivery = state.sendToAgent()
    await delivery?.value
    XCTAssertEqual(engine.sentAssistiveTexts, ["kept for review"])
  }

  /// W2-09: an Agent take that 30 s without voice ended is archived on
  /// purpose. The opted-in auto-send stays off for it; an explicit send works.
  func testAnAgentTakeEndedWithoutVoiceNeverAutoSends() async {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now }, autoSendEnabled: { true })
    state.engine = engine
    state.applyIndicatorMode(.assistive)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText(
      "words heard in the room", to: state, terminal: true, delivery: .endedWithoutVoice)
    state.finishControllerRecording()

    clock.now = 5
    state.fireAutoHideNowForTests(armedDeadline: 5)
    await Task.yield()
    clock.now = 60
    state.fireAutoHideNowForTests(armedDeadline: 60)
    await Task.yield()
    XCTAssertTrue(engine.sentAssistiveTexts.isEmpty)
    XCTAssertNil(state.agentSendCountdownSeconds)

    let delivery = state.sendToAgent()
    await delivery?.value
    XCTAssertEqual(engine.sentAssistiveTexts, ["words heard in the room"])
  }

  func testUntouchedAgentFinalAutoSendsAtDeadline() async {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now }, autoSendEnabled: { true })
    state.engine = engine
    state.applyIndicatorMode(.assistive)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("untouched final", to: state, terminal: true)
    state.finishControllerRecording()
    let delivered = expectation(description: "untouched final delivered")
    engine.onAssistiveSend = { delivered.fulfill() }

    clock.now = 5
    state.fireAutoHideNowForTests()
    await fulfillment(of: [delivered], timeout: 1)
    state.fireAutoHideNowForTests()
    XCTAssertEqual(engine.sentAssistiveTexts, ["untouched final"])
  }

  func testUntouchedRefusedAgentTakeAutoSendsOnceAtDeadline() async {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now }, autoSendEnabled: { true })
    state.engine = engine
    state.applyIndicatorMode(.assistive)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText(
      "usable refused words", to: state, phase: "coverage_refused",
      canSendToAgent: true, terminal: true)
    state.finishControllerRecording()
    let delivered = expectation(description: "refused Agent take delivered")
    engine.onAssistiveSend = { delivered.fulfill() }
    clock.now = 5
    state.fireAutoHideNowForTests()
    await fulfillment(of: [delivered], timeout: 1)
    state.fireAutoHideNowForTests()
    XCTAssertEqual(engine.sentAssistiveTexts, ["usable refused words"])
  }

  func testEditingRefusedAgentTakeCancelsAutoSend() async {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now }, autoSendEnabled: { true })
    state.engine = engine
    state.applyIndicatorMode(.assistive)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText(
      "words for review", to: state, phase: "coverage_refused",
      canSendToAgent: true, terminal: true)
    state.finishControllerRecording()
    state.beginTranscriptEdit()
    state.updateRevisionDraft("edited words")
    state.endTranscriptEdit()
    clock.now = 5
    state.fireAutoHideNowForTests()
    await Task.yield()
    XCTAssertTrue(state.isRevisionDraftDirty)
    XCTAssertTrue(engine.sentAssistiveTexts.isEmpty)
  }

  func testArchiveWriteRefusalSurvivesProjectionArrivingBeforeFormatAcknowledgement() async {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    projectText("raw", to: state, canFormat: true, terminal: true, reducerRevision: 7)
    engine.formatterArchiveRefusal = .stepNotAdmitted
    engine.onFormatter = {
      self.projectText(
        "raw", to: state, canFormat: true, terminal: true,
        lifecycleTerminal: false, reducerRevision: 8, reducerAction: "derived_projection",
        label: "formatter-derived-overlay-state-tests-8-9223372036854775809",
        deliveryText: engine.formatterRenderedText)
    }
    state.formatTranscript(at: .smart)
    for _ in 0..<50 { await Task.yield() }
    XCTAssertFalse(state.formatterCommitPending)
    XCTAssertEqual(
      state.revisionCommitError,
      OverlayState.archiveRefusalSentence(.stepNotAdmitted),
      "the later receipt must reveal failed durability even after paint cleared pending")
  }

  func testVersionPickMovesCursorWithoutAppendingAnAttemptOrOptimisticPaint() async {
    let engine = OverlayStateTestEngine()
    engine.historyEntries = ["first", "second", "third"].enumerated().map { index, text in
      CsDocumentHistoryEntry(
        revision: UInt64(index + 1), renderedText: text,
        provenance: "retranscribe", emittedAt: "2026-10-10T00:00:00Z")
    }
    let state = OverlayState()
    state.engine = engine
    let loaded = expectation(description: "versions loaded")
    engine.onHistoryRead = { loaded.fulfill() }
    projectText("third", to: state, terminal: true, reducerRevision: 3)
    await fulfillment(of: [loaded], timeout: 1)
    engine.onHistoryRead = nil
    XCTAssertEqual(state.transcriptVersions.options.count, 3)
    let requested = expectation(description: "version selection reached Rust")
    engine.onRestore = { requested.fulfill() }
    state.selectDocumentVersion(0)
    await fulfillment(of: [requested], timeout: 1)
    XCTAssertEqual(engine.restoredSelections, [0])
    XCTAssertEqual(state.formattedText, "third", "only the reducer projection repaints")
    let refreshed = expectation(description: "cursor read")
    engine.onHistoryRead = { refreshed.fulfill() }
    projectText(
      "first", to: state, terminal: true, lifecycleTerminal: false,
      reducerRevision: 4, reducerAction: "apply_manual_edit",
      documentReceipt: emptyRecoveryReceipt(
        text: "first", provenance: .navigation,
        sessionId: "overlay-state-tests", source: 3, revision: 4,
        epoch: nil, captureReceipt: nil))
    await fulfillment(of: [refreshed], timeout: 1)
    XCTAssertEqual(state.formattedText, "first")
    XCTAssertEqual(state.transcriptVersions.options.count, 3)
    XCTAssertEqual(state.transcriptVersions.cursor, 0)
    XCTAssertTrue(state.transcriptVersions.canRedo)
  }

  func testDirectDocumentNavigationSettlesOnlyItsMatchingTypedReceipt() async {
    for wrongEpoch in [false, true] {
      let engine = OverlayStateTestEngine()
      engine.historySourceRevision = 3
      engine.historyEntries = ["original", "edited"].enumerated().map { index, text in
        CsDocumentHistoryEntry(
          revision: UInt64(index + 2), renderedText: text,
          provenance: "user-edit", emittedAt: "2026-10-17T00:00:00Z")
      }
      let state = OverlayState()
      state.engine = engine
      let loaded = expectation(description: "direct versions loaded")
      engine.onHistoryRead = { loaded.fulfill() }
      state.applyTranscriptProjection(
        transcriptProjection(
          sequence: 1, emittedAt: "2026-10-17T00:00:00Z",
          sessionId: "direct-navigation", renderedText: "edited",
          phase: "formatted", terminal: true, reducerAction: "session_ended",
          reducerRevision: 3, captureEpoch: 7, lifecycleTerminal: true))
      await fulfillment(of: [loaded], timeout: 1)
      engine.onHistoryRead = nil
      let requested = expectation(description: "direct version requested")
      engine.onRestore = { requested.fulfill() }
      state.selectDocumentVersion(0)
      await fulfillment(of: [requested], timeout: 1)
      XCTAssertNotNil(state.pendingNavigation, "ACK cannot finish a version move")
      let refreshed = wrongEpoch ? nil : expectation(description: "direct cursor refreshed")
      engine.onHistoryRead = { refreshed?.fulfill() }
      state.applyTranscriptProjection(
        transcriptProjection(
          sequence: 2, emittedAt: "2026-10-17T00:00:01Z",
          sessionId: "direct-navigation", renderedText: "original",
          phase: "formatted", terminal: true, reducerAction: "apply_direct_document_revision",
          reducerRevision: 4, captureEpoch: 7, lifecycleTerminal: false,
          documentRevisionReceipt: CsManualDocumentRevisionReceipt(
            receiptId: "navigation-direct-direct-navigation-4", provenance: .navigation,
            sessionId: "direct-navigation", sourceRevision: 3, revision: 4,
            renderedText: "original", captureEpoch: wrongEpoch ? 8 : 7,
            captureReceiptId: "direct-publication-test")))
      if let refreshed { await fulfillment(of: [refreshed], timeout: 1) }
      XCTAssertEqual(state.pendingNavigation != nil, wrongEpoch)
      XCTAssertEqual(state.activeText, "original")
      if !wrongEpoch {
        XCTAssertEqual(state.transcriptVersions.cursor, 0)
      }
    }
  }

  func testSharedCaptureVersionRoundTripSettlesNavigationAndKeepsEditAndRailAlive() async {
    let docSession = "8f264669-2026-4000-8000-000000000001"
    let captureSession = "dictation-capture-\(docSession)"
    let rawText = "Ja tylko 6 ciekawości."
    let smartText = "Ja tylko z ciekawości."

    let engine = OverlayStateTestEngine()
    engine.historySourceRevision = 2
    engine.historyCursor = 1
    engine.historyEntries = [
      CsDocumentHistoryEntry(
        revision: 1, renderedText: rawText, provenance: "acoustic-ledger",
        emittedAt: "2026-11-12T20:33:43Z"),
      CsDocumentHistoryEntry(
        revision: 2, renderedText: smartText, provenance: "formatter",
        emittedAt: "2026-11-12T20:33:43Z"),
    ]
    let state = OverlayState()
    state.engine = engine

    func sharedProjection(
      sequence: UInt64,
      text: String,
      deliveryText: String? = nil,
      action: String,
      revision: UInt64,
      label: String = "terminal",
      lifecycleTerminal: Bool = false,
      receipt: CsManualDocumentRevisionReceipt? = nil
    ) -> CsTranscriptProjectionEvent {
      var event = transcriptProjection(
        sequence: sequence, emittedAt: "2026-11-12T20:33:43Z",
        sessionId: docSession, renderedText: text, phase: "formatted",
        terminal: true, reducerAction: action, reducerRevision: revision,
        captureEpoch: 1, label: label, deliveryText: deliveryText,
        canCopy: true, canRetranscribe: true, canFormat: true,
        lifecycleTerminal: lifecycleTerminal,
        acousticReceipts: [
          projectedAcousticReceipt(
            serial: "acoustic-1", sessionId: captureSession, sampleStart: 0, sampleEnd: 16_000,
            wordEvidence: ["word-1"], layerDecisions: ["layer-1"], captureEpoch: 1,
            sealReceipt: "seal-1")
        ],
        documentRevisionReceipt: receipt)
      event.occurrenceSessionId = captureSession
      return event
    }

    let initialLoaded = expectation(description: "initial versions loaded")
    engine.onHistoryRead = { initialLoaded.fulfill() }
    state.applyTranscriptProjection(
      sharedProjection(
        sequence: 1, text: rawText, deliveryText: smartText, action: "derived_projection",
        revision: 2, label: "formatter-derived-\(captureSession)-2-1", lifecycleTerminal: true))
    await fulfillment(of: [initialLoaded], timeout: 1)
    engine.onHistoryRead = nil
    XCTAssertEqual(state.transcriptVersions.cursor, 1)
    XCTAssertTrue(state.transcriptVersions.canUndo)

    // Step back from Sformatowana to Surowa (step 0).
    let undoSent = expectation(description: "undo version sent")
    engine.onRestore = { undoSent.fulfill() }
    state.undoDocumentVersion()
    await fulfillment(of: [undoSent], timeout: 1)
    XCTAssertNotNil(state.pendingNavigation)

    // Falsifier: an untranslated capture-session receipt must never settle the document.
    let falsifierRead = expectation(description: "falsifier history read")
    engine.onHistoryRead = { falsifierRead.fulfill() }
    state.applyTranscriptProjection(
      sharedProjection(
        sequence: 2, text: rawText, action: "apply_manual_edit", revision: 3,
        receipt: CsManualDocumentRevisionReceipt(
          receiptId: "navigation-\(captureSession)-3", provenance: .navigation,
          sessionId: captureSession, sourceRevision: 2, revision: 3,
          renderedText: rawText, captureEpoch: nil, captureReceiptId: nil)))
    await fulfillment(of: [falsifierRead], timeout: 1)
    engine.onHistoryRead = nil
    XCTAssertNotNil(state.pendingNavigation)

    // Projected document-session receipt settles step 0 and restores the action rail.
    let rawLoaded = expectation(description: "raw step cursor loaded")
    engine.onHistoryRead = { rawLoaded.fulfill() }
    state.applyTranscriptProjection(
      sharedProjection(
        sequence: 3, text: rawText, action: "apply_manual_edit", revision: 3,
        receipt: CsManualDocumentRevisionReceipt(
          receiptId: "navigation-\(captureSession)-3", provenance: .navigation,
          sessionId: docSession, sourceRevision: 2, revision: 3,
          renderedText: rawText, captureEpoch: nil, captureReceiptId: nil)))
    await fulfillment(of: [rawLoaded], timeout: 1)
    engine.onHistoryRead = nil
    XCTAssertNil(state.pendingNavigation)
    XCTAssertFalse(state.documentOperationPending)
    XCTAssertEqual(state.transcriptVersions.cursor, 0)
    XCTAssertTrue(state.transcriptVersions.canRedo)
    XCTAssertFalse(OverlayIntentRail.projectedIntents(for: state).isEmpty)

    // Step forward back to Sformatowana (step 1: navigation receipt + derived_projection).
    let redoSent = expectation(description: "redo version sent")
    engine.onRestore = { redoSent.fulfill() }
    state.redoDocumentVersion()
    await fulfillment(of: [redoSent], timeout: 1)
    XCTAssertEqual(state.pendingNavigation?.expectsPresentation, true)
    let redoReceiptRead = expectation(description: "redo receipt history read")
    engine.onHistoryRead = { redoReceiptRead.fulfill() }
    state.applyTranscriptProjection(
      sharedProjection(
        sequence: 4, text: rawText, action: "apply_manual_edit", revision: 4,
        receipt: CsManualDocumentRevisionReceipt(
          receiptId: "navigation-\(captureSession)-4", provenance: .navigation,
          sessionId: docSession, sourceRevision: 3, revision: 4,
          renderedText: rawText, captureEpoch: nil, captureReceiptId: nil)))
    await fulfillment(of: [redoReceiptRead], timeout: 1)
    engine.onHistoryRead = nil
    XCTAssertNotNil(state.pendingNavigation, "formatted target waits for derived presentation")

    let smartLoaded = expectation(description: "formatted step cursor loaded")
    engine.onHistoryRead = { smartLoaded.fulfill() }
    state.applyTranscriptProjection(
      sharedProjection(
        sequence: 5, text: rawText, deliveryText: smartText, action: "derived_projection",
        revision: 4, label: "formatter-derived-\(captureSession)-4-2"))
    await fulfillment(of: [smartLoaded], timeout: 1)
    engine.onHistoryRead = nil
    XCTAssertNil(state.pendingNavigation)
    XCTAssertFalse(state.documentOperationPending)
    XCTAssertEqual(state.formattedText, smartText)
    XCTAssertEqual(state.transcriptVersions.cursor, 1)

    // Editing after version round-trip exposes commit/discard intents and commits on blur.
    state.beginTranscriptEdit()
    let editedText = "Ja tylko z czystej ciekawości."
    state.updateRevisionDraft(editedText)
    XCTAssertTrue(state.isRevisionDraftDirty)
    XCTAssertEqual(
      OverlayIntentRail.projectedIntents(for: state),
      [.commitRevision, .discardRevision, .close])
    let editSent = expectation(description: "manual edit sent on blur")
    engine.onRevision = { editSent.fulfill() }
    state.endTranscriptEdit()
    await fulfillment(of: [editSent], timeout: 1)
    let editHistoryRead = expectation(description: "edit history read")
    engine.onHistoryRead = { editHistoryRead.fulfill() }
    state.applyTranscriptProjection(
      sharedProjection(
        sequence: 6, text: editedText, action: "apply_manual_edit", revision: 5,
        receipt: CsManualDocumentRevisionReceipt(
          receiptId: "user-edit-\(captureSession)-5", provenance: .userEdit,
          sessionId: docSession, sourceRevision: 4, revision: 5,
          renderedText: editedText, captureEpoch: nil, captureReceiptId: nil)))
    await fulfillment(of: [editHistoryRead], timeout: 1)
    engine.onHistoryRead = nil
    XCTAssertFalse(state.revisionCommitPending)
    XCTAssertFalse(state.isRevisionDraftDirty)
    XCTAssertEqual(state.activeText, editedText)
  }

  func testTerminalProjectionBurstReadsHistoryAtMostOnce() async {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    var reads = 0
    engine.onHistoryRead = { reads += 1 }
    for revision in 1...10 {
      projectText(
        "version \(revision)", to: state, terminal: true,
        lifecycleTerminal: revision == 10, reducerRevision: UInt64(revision))
    }
    try? await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(reads, 1)
  }

  func testAgentDeadlineRequiresProjectedSendPermission() async {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now }, autoSendEnabled: { true })
    state.engine = engine
    state.applyIndicatorMode(.assistive)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("not authorized", to: state, canSendToAgent: false, terminal: true)
    state.finishControllerRecording()

    clock.now = 5
    state.fireAutoHideNowForTests(armedDeadline: 5)
    // No actor suspension between the refused deadline and explicit send:
    // an incorrect automatic send would already hold the delivery latch.
    projectText(
      "authorized revision", to: state, canSendToAgent: true, terminal: true,
      lifecycleTerminal: false)
    let delivery = state.sendToAgent()
    XCTAssertNotNil(delivery)
    await delivery?.value
    XCTAssertEqual(engine.sentAssistiveTexts, ["authorized revision"])
  }

  func testAgentReviewCancelsAutoSendAfterFocusExitButAllowsExplicitSend() async {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now }, autoSendEnabled: { true })
    state.engine = engine
    state.applyIndicatorMode(.assistive)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("reviewed final", to: state, terminal: true)
    state.finishControllerRecording()
    XCTAssertTrue(state.isTranscriptEditable)

    state.beginTranscriptEdit()
    state.endTranscriptEdit()
    clock.now = 5
    state.fireAutoHideNowForTests()
    // Explicit send follows on the same actor. An incorrectly queued
    // automatic send would already hold the latch and emit the old text.
    projectText("reviewed revision", to: state, terminal: true, lifecycleTerminal: false)
    let delivered = expectation(description: "reviewed transcript explicitly sent")
    engine.onAssistiveSend = { delivered.fulfill() }
    state.sendToAgent()
    await fulfillment(of: [delivered], timeout: 1)
    XCTAssertEqual(engine.sentAssistiveTexts, ["reviewed revision"])
  }

  func testAgentSendCompletionCannotDismissSuccessorCapture() async {
    enum SendFailure: Error { case refused }
    let results: [Result<Bool, Error>] = [
      .success(true), .success(false), .failure(SendFailure.refused),
    ]
    for result in results {
      let engine = OverlayStateTestEngine()
      let state = OverlayState()
      state.engine = engine
      state.applyIndicatorMode(.assistive)
      state.handleRecordingPreparing()
      state.handleRecordingStarted()
      projectText("outgoing final", to: state, terminal: true)
      state.finishControllerRecording()
      var closes = 0
      var presentations = 0
      state.onClose = { closes += 1 }
      state.onSendToAgent = { _ in presentations += 1 }
      let suspended = expectation(description: "send suspended")
      var completion: CheckedContinuation<Bool, Error>?
      engine.assistiveSendHandler = {
        try await withCheckedThrowingContinuation { continuation in
          completion = continuation
          suspended.fulfill()
        }
      }
      let deliveryTask = state.sendToAgent()
      XCTAssertNotNil(deliveryTask)
      await fulfillment(of: [suspended], timeout: 1)
      state.handleRecordingPreparing()
      state.handleRecordingStarted()
      let generation = state.captureGeneration
      completion?.resume(with: result)
      engine.assistiveSendHandler = nil
      await deliveryTask?.value
      XCTAssertEqual(state.captureGeneration, generation)
      XCTAssertEqual(closes, 0)
      XCTAssertEqual(presentations, 0)
      XCTAssertNil(state.toast)
      XCTAssertEqual(engine.sentAssistiveTexts, ["outgoing final"])
      let stopped = expectation(description: "successor remains stoppable after prior send")
      engine.onStopRecording = { stopped.fulfill() }
      state.stop()
      await fulfillment(of: [stopped], timeout: 1)
    }
  }

  func testAgentRailRequiresProjectedPermissionAndRelaysExplicitSend() async {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("retained final", to: state, canSendToAgent: false, terminal: true)
    state.finishControllerRecording()
    XCTAssertFalse(OverlayIntentRail.projectedIntents(for: state).contains(.sendToAgent))
    XCTAssertNil(state.sendToAgent(), "direct invocation must also respect the producer")

    projectText(
      "accepted final", to: state, canSendToAgent: true, terminal: true,
      lifecycleTerminal: false)
    XCTAssertTrue(OverlayIntentRail.projectedIntents(for: state).contains(.sendToAgent))
    let sent = expectation(description: "rail intent reached the engine")
    engine.onAssistiveSend = { sent.fulfill() }
    state.relayIntent(.sendToAgent)
    await fulfillment(of: [sent], timeout: 1)
    XCTAssertEqual(engine.sentAssistiveTexts, ["accepted final"])
  }

  func testRustRenderedContextMarkerPassesThroughUnchanged() {
    let state = OverlayState()
    state.applyIndicatorMode(.assistive)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("alpha {selection_1} beta", to: state)
    XCTAssertEqual(state.activeText, "alpha {selection_1} beta")

    projectText("alpha {selection_1} beta", to: state, terminal: true)
    state.finishControllerRecording()
    XCTAssertEqual(state.formattedText, "alpha {selection_1} beta")
    XCTAssertEqual(state.activeText, "alpha {selection_1} beta")
  }

  func testLatestAgentProjectionAutoSendsAtDeadline() async {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now }, autoSendEnabled: { true })
    state.engine = engine
    state.applyIndicatorMode(.assistive)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("original final", to: state, terminal: true)
    state.finishControllerRecording()
    projectText("newest projected final", to: state, terminal: true, lifecycleTerminal: false)

    let delivered = expectation(description: "latest projected final delivered")
    engine.onAssistiveSend = { delivered.fulfill() }
    clock.now = 5
    state.fireAutoHideNowForTests()
    await fulfillment(of: [delivered], timeout: 1)
    XCTAssertEqual(engine.sentAssistiveTexts, ["newest projected final"])
  }

  func testNoSpeechAutoHidesAfterFiveSeconds() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    var closeCount = 0
    state.onClose = { closeCount += 1 }
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    state.applyNoSpeech(reason: "no_speech_detected")
    projectText("", to: state, phase: "no_speech", terminal: true)
    state.finishControllerRecording()

    XCTAssertEqual(state.mode, .noSpeech)
    clock.now = 5
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 1)
  }

  func testErrorAutoHidesAfterFiveSeconds() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    var closeCount = 0
    state.onClose = { closeCount += 1 }

    state.handleError(message: "engine unavailable")
    projectText("", to: state, phase: "error", terminal: true)
    XCTAssertEqual(state.mode, .error)
    clock.now = 5
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 1)
  }

  func testOverlayOffNeverOrdersPanelFront() {
    var factoryCount = 0
    var frontCount = 0
    let controller = OverlayController(
      state: OverlayState(),
      engine: nil,
      overlayEnabledProvider: { false },
      assistiveStatusProvider: { false },
      panelFactory: { _, _ in
        factoryCount += 1
        return NSPanel()
      },
      orderPanelFront: { _ in frontCount += 1 },
      orderPanelOut: { _ in }
    )

    controller.showForRecording()
    XCTAssertEqual(factoryCount, 0)
    XCTAssertEqual(frontCount, 0)
    XCTAssertNotEqual(controller.state.indicatorMode, .assistive)
  }

  /// An Agent take keeps the panel in front even with the transcript overlay
  /// toggle off: the words and the send countdown have nowhere else to be
  /// seen before the turn opens. Only a take the Agent composer captures
  /// itself stays headless (Maciej, 2026-10-14).
  func testAgentTakeKeepsOverlayFrontUnlessComposerOwnsCapture() {
    for composerOwned in [false, true] {
      var frontCount = 0
      let controller = OverlayController(
        state: OverlayState(),
        engine: nil,
        overlayEnabledProvider: { false },
        assistiveStatusProvider: { true },
        composerOwnsCaptureProvider: { composerOwned },
        panelFactory: { _, _ in NSPanel() },
        orderPanelFront: { _ in frontCount += 1 },
        orderPanelOut: { _ in }
      )

      controller.showForRecording()
      XCTAssertEqual(
        frontCount, composerOwned ? 0 : 1,
        composerOwned
          ? "a composer-captured take streams into the composer field"
          : "an Agent take shows its words and countdown on the panel")
      XCTAssertEqual(controller.state.indicatorMode, .assistive)
    }
  }

  func testMidHoldAssistiveUpgradeKeepsOverlayAndFlipsSemantics() {
    var frontCount = 0
    var outCount = 0
    let controller = OverlayController(
      state: OverlayState(),
      engine: nil,
      overlayEnabledProvider: { true },
      assistiveStatusProvider: { false },
      panelFactory: { _, _ in NSPanel() },
      orderPanelFront: { _ in frontCount += 1 },
      orderPanelOut: { _ in outCount += 1 }
    )

    controller.showForRecording()
    XCTAssertEqual(frontCount, 1)
    XCTAssertEqual(outCount, 0)

    controller.handleIndicatorModeChange(.assistive)
    XCTAssertEqual(outCount, 0, "the upgrade flips the lane, never the window")
    XCTAssertEqual(controller.state.indicatorMode, .assistive)
  }

  /// The deadline that sends an armed Agent take is shown as whole seconds and
  /// follows the clock; taking the canvas for an edit ends it, because an
  /// edited take needs an explicit send.
  func testArmedAgentTakeShowsCountdownThatFollowsTheClockAndAnEditEnds() {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now }, autoSendEnabled: { true })
    state.engine = engine
    state.applyIndicatorMode(.assistive)
    projectText(
      "send me", to: state, terminal: true, sessionId: "S", reducerAction: "session_ended")
    XCTAssertEqual(state.agentSendCountdownSeconds, Int(OverlayState.autoHideDelaySeconds))

    clock.now += 2.4
    state.refreshAgentSendCountdown()
    XCTAssertEqual(state.agentSendCountdownSeconds, 3)

    state.beginTranscriptEdit()
    XCTAssertTrue(state.isEditingTranscript)
    XCTAssertNil(state.agentSendCountdownSeconds)
    XCTAssertNil(state.autoHideDeadline)
  }

  func testAgentCountdownNeedsOptInAutoSendAndAnArmedTake() {
    let clock = OverlayStateTestClock()
    for (armed, autoSend) in [(true, false), (false, true)] {
      let state = OverlayState(nowProvider: { clock.now }, autoSendEnabled: { autoSend })
      state.engine = OverlayStateTestEngine()
      if armed { state.applyIndicatorMode(.assistive) }
      projectText(
        "plain words", to: state, terminal: true, sessionId: "S", reducerAction: "session_ended")
      XCTAssertNil(
        state.agentSendCountdownSeconds, "armed=\(armed) autoSend=\(autoSend) shows no countdown")
    }
  }

  func testFormattedReviewBlocksAssistiveHideWithoutFormatInFlight() {
    var outCount = 0
    let state = OverlayState()
    projectText("review take", to: state, terminal: true)
    let controller = OverlayController(
      state: state,
      engine: nil,
      overlayEnabledProvider: { true },
      assistiveStatusProvider: { false },
      panelFactory: { _, _ in NSPanel() },
      orderPanelFront: { _ in },
      orderPanelOut: { _ in outCount += 1 }
    )
    controller.show()
    XCTAssertTrue(state.blocksAssistiveOverlayHide)

    controller.handleIndicatorModeChange(.assistive)
    XCTAssertEqual(outCount, 0)
    XCTAssertNotEqual(state.indicatorMode, .assistive)
  }

  func testOverlayPanelUsesNonActivatingStyle() {
    let state = OverlayState()
    let panel = DictationOverlayWindow.make(
      state: state,
      textScale: TextScaleController(key: "OverlayStateTests.textScale")
    )

    XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
    XCTAssertTrue(panel.isFloatingPanel)
    XCTAssertFalse(panel.canBecomeMain)
    XCTAssertFalse(panel.canBecomeKey)
  }

  // MARK: Speech Recognition TCC error rewriting

  func testSpeechAuthNotDeterminedRewritesToActionableNotice() {
    let notice = OverlayState.speechAuthNotice(
      from: "Apple STT bridge probe failed: speech_auth_not_determined"
    )
    XCTAssertNotNil(notice)
    XCTAssertTrue(notice?.contains("Speech Recognition") == true)
    XCTAssertFalse(notice?.contains("speech_auth") == true)
  }

  func testSpeechAuthDeniedRewritesToSystemSettingsHint() {
    let notice = OverlayState.speechAuthNotice(
      from: "Couldn't start recording: speech_auth_denied: enable Speech Recognition"
    )
    XCTAssertNotNil(notice)
    XCTAssertTrue(notice?.contains("System Settings") == true)
  }

  func testNonSpeechErrorsAreNotRewritten() {
    XCTAssertNil(OverlayState.speechAuthNotice(from: "Couldn't start recording: mic busy"))
  }

  // MARK: Typed admission/calibration presentation status

  private func formattingNotice(sessionID: String?, terminal: Bool = false)
    -> CsPresentationStatusEvent
  {
    CsPresentationStatusEvent(
      schema: "codescribe.presentation-status.v1", emittedAt: "2026-10-27T00:00:00Z",
      sessionId: sessionID, kind: "formatting_degraded", code: "formatting_not_applied",
      statusLabel: "formatting not applied", headline: "Formatting was not applied",
      message: "Transcript retained", isError: false, terminal: terminal,
      calibrationVersion: nil)
  }

  func testFormattingNoticePreservesCurrentDocumentPhaseAndCommands() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText(
      "  retained 🦊\ntext  ", to: state, canPaste: true, canInsert: true,
      canCopy: true, canRetranscribe: true, canFormat: true, sessionId: "formatter-current")
    let text = state.activeText
    let mode = state.mode
    let terminal = state.terminal
    let commands = [
      state.canPaste, state.canInsert, state.canCopy, state.canRetranscribe, state.canFormat,
    ]
    var callbacks = 0
    state.onPresentationStatus = { callbacks += 1 }
    state.applyPresentationStatus(formattingNotice(sessionID: "formatter-current"))
    XCTAssertEqual(state.activeText, text)
    XCTAssertEqual(state.mode, mode)
    XCTAssertEqual(state.terminal, terminal)
    XCTAssertEqual(
      [state.canPaste, state.canInsert, state.canCopy, state.canRetranscribe, state.canFormat],
      commands)
    XCTAssertEqual(state.presentationStatus?.kind, "formatting_degraded")
    XCTAssertEqual(callbacks, 1)
  }

  func testFormattingNoticeCannotAffectSuccessorOrUnidentifiedTake() {
    for identity: String? in [nil, "formatter-predecessor"] {
      let state = OverlayState()
      projectText("new take", to: state, sessionId: "formatter-current")
      let mode = state.mode
      var callbacks = 0
      state.onPresentationStatus = { callbacks += 1 }
      state.applyPresentationStatus(formattingNotice(sessionID: identity))
      XCTAssertNil(state.presentationStatus)
      XCTAssertEqual(state.activeText, "new take")
      XCTAssertEqual(state.mode, mode)
      XCTAssertEqual(callbacks, 0)
    }
  }

  func testFormattingNoticeCannotMasqueradeAsTerminalCaptureError() {
    let state = OverlayState()
    projectText("retained", to: state, sessionId: "formatter-current")
    let mode = state.mode
    state.applyPresentationStatus(formattingNotice(sessionID: "formatter-current", terminal: true))
    XCTAssertNil(state.presentationStatus)
    XCTAssertEqual(state.activeText, "retained")
    XCTAssertEqual(state.mode, mode)
    XCTAssertFalse(state.terminal)
  }

  func testAdmissionRefusalProjectionBecomesRenderablePassiveOverlayState() {
    let state = OverlayState()
    var visibleCallbacks = 0
    state.onPresentationStatus = { visibleCallbacks += 1 }

    state.applyPresentationStatus(refusalStatus())

    XCTAssertEqual(state.mode, .error)
    XCTAssertEqual(state.statusText, "recording blocked")
    XCTAssertEqual(state.presentationStatus?.kind, "admission_refused")
    XCTAssertEqual(state.presentationStatus?.code, "admission_calibration_unusable")
    XCTAssertEqual(
      state.presentationStatus?.headline,
      "Stored microphone calibration cannot be used"
    )
    XCTAssertTrue(state.presentationStatus?.message.contains("Settings › Audio") == true)
    XCTAssertTrue(state.terminal)
    XCTAssertFalse(state.canPaste)
    XCTAssertFalse(state.canInsert)
    XCTAssertFalse(state.canCopy)
    XCTAssertFalse(state.canRetranscribe)
    XCTAssertFalse(state.canFormat)
    XCTAssertEqual(OverlayIntentRail.projectedIntents(for: state), [.close])
    XCTAssertEqual(visibleCallbacks, 1)
  }

  func testStatusCannotEraseTheEngineTranscript() {
    let state = OverlayState()
    let text = "  silnik\nraz raz 👩‍💻  "
    projectText(text, to: state)
    state.applyPresentationStatus(refusalStatus())
    XCTAssertEqual(Array(state.activeText.utf8), Array(text.utf8))
    XCTAssertEqual(Array(state.activeText.utf8), Array(text.utf8))
  }

  func testCalibrationSuccessProjectionCarriesNewProfileVersion() {
    let state = OverlayState()
    state.applyPresentationStatus(
      CsPresentationStatusEvent(
        schema: "codescribe.presentation-status.v1",
        emittedAt: "2026-09-05T00:00:00Z",
        sessionId: nil,
        kind: "calibration_succeeded",
        code: "calibration_succeeded",
        statusLabel: "calibrated",
        headline: "Microphone calibration saved",
        message: "Built-in Microphone at 48000 Hz is ready for recording.",
        isError: false,
        terminal: true,
        calibrationVersion: "cal2-built-in-microphone-1"
      )
    )

    XCTAssertEqual(state.statusText, "calibrated")
    XCTAssertEqual(state.presentationStatus?.kind, "calibration_succeeded")
    XCTAssertEqual(state.presentationStatus?.calibrationVersion, "cal2-built-in-microphone-1")
    XCTAssertNil(state.errorMessage)
    XCTAssertEqual(OverlayIntentRail.projectedIntents(for: state), [.close])
  }

  func testCalibrationFailureProjectionKeepsReasonPassiveAndRenderable() {
    let state = OverlayState()
    state.applyPresentationStatus(
      CsPresentationStatusEvent(
        schema: "codescribe.presentation-status.v1",
        emittedAt: "2026-09-05T00:00:00Z",
        sessionId: nil,
        kind: "calibration_failed",
        code: "calibration_failed",
        statusLabel: "calibration failed",
        headline: "Microphone calibration failed",
        message: "calibration_capture_failed: microphone disconnected",
        isError: true,
        terminal: true,
        calibrationVersion: nil
      )
    )

    XCTAssertEqual(state.mode, .error)
    XCTAssertEqual(state.presentationStatus?.kind, "calibration_failed")
    XCTAssertTrue(state.presentationStatus?.message.contains("microphone disconnected") == true)
    XCTAssertTrue(state.terminal)
    XCTAssertEqual(OverlayIntentRail.projectedIntents(for: state), [.close])
  }

  func testPostStopFailureDoesNotClaimRecordingNeverStarted() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    state.handleRecordingFinalising()
    state.finishControllerRecording()
    state.handleError(message: "transcription_failed: controlled failure")

    XCTAssertFalse(state.recording)
    XCTAssertEqual(
      state.errorLifecycleDetail, "Recording started, but transcription did not finish.")
    XCTAssertEqual(state.errorMessage, "Couldn't finish transcription")
    XCTAssertEqual(state.errorDiagnosticDetail, "transcription_failed: controlled failure")
  }

  func testNewCaptureDoesNotInheritPreviousSuccessfulStart() {
    let state = OverlayState()
    state.handleRecordingStarted()
    state.finishControllerRecording()
    state.handleRecordingPreparing()
    state.handleError(message: "capture_start_failed: controlled failure")

    XCTAssertEqual(state.errorLifecycleDetail, "Recording did not start.")
    XCTAssertEqual(state.errorFooterSummary, "Recording failed")
    XCTAssertFalse(state.captureDidStart)
  }

  func testDuplicatePreparingDoesNotEraseConfirmedStartHistory() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    state.handleRecordingPreparing()
    state.finishControllerRecording()
    state.handleError(message: "transcription_failed: controlled failure")

    XCTAssertTrue(state.captureDidStart)
    XCTAssertEqual(
      state.errorLifecycleDetail, "Recording started, but transcription did not finish.")
  }

  func testHandleErrorSurfacesFriendlySpeechAuthToast() {
    let state = OverlayState()
    state.handleError(
      message: "Apple STT bridge probe failed: speech_auth_not_determined (no Whisper fallback)")
    XCTAssertEqual(state.mode, .listening)
    XCTAssertTrue(state.errorMessage?.contains("Speech Recognition") == true)
    XCTAssertFalse(state.toast?.contains("speech_auth") == true)
  }

  /// Born from the 2026-08-12 Founder report: a routine
  /// `apple_final_window_overlap_normalized` warning reached `handleError`,
  /// matched none of the three literal phrases the old guard looked for, and ran
  /// `presentTerminalError` — discarding two utterances the engine log had
  /// already recorded as committed (`rendered_chars=282`). The screen said
  /// "failed" while the transcript existed.
  ///
  /// Since the bridge-side warning split, quality receipts no longer travel
  /// here at all — but the content rule this test pins is unconditional:
  /// NOTHING arriving on this channel may discard a non-empty draft.
  func testEngineWarningNeverDiscardsCommittedTranscript() {
    let state = OverlayState()
    projectText("zdanie pierwsze zdanie drugie", to: state)

    state.handleError(
      message:
        "apple_final_window_overlap_normalized: Apple final overlap removed at segment boundary")

    XCTAssertNotEqual(state.mode, .error, "an error with a draft must not discard the take")
    XCTAssertEqual(state.activeText, "zdanie pierwsze zdanie drugie")
    XCTAssertEqual(state.activeText, "zdanie pierwsze zdanie drugie")
  }

  func testTerminalFailureSidebandEndsCaptureWithoutRewritingProjection() {
    let state = OverlayState()
    var stopped = false
    state.onRecordingStopped = { stopped = true }
    state.handleRecordingStarted()
    projectText("zdanie pierwsze", to: state)

    state.handleError(message: "transcription_failed: engine gave up mid-take")

    XCTAssertEqual(state.mode, .listening, "sideband errors do not invent a projection phase")
    XCTAssertEqual(state.statusText, "listening")
    XCTAssertTrue(stopped, "stop parity must fire — no zombie Recording pill")
    XCTAssertEqual(state.activeText, "zdanie pierwsze")
    XCTAssertEqual(state.toast, "Transcription incomplete")
  }

  /// Wait for a main-actor condition instead of a fixed yield budget: the
  /// versions read lands only after the engine's async reply returns, and no
  /// number of yields proves that assignment happened.
  private func waitUntil(
    timeout: TimeInterval = 2, _ condition: @MainActor () -> Bool
  ) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      guard Date() < deadline else { return false }
      await Task.yield()
      try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return true
  }

  /// A worse retranscription must never be a one-way door (operator,
  /// 2026-09-24: "nie można zrobić back po retranscribe"). The commit replaces
  /// the rendered text on the reducer tip; the rail must retain the replaced
  /// text and Back must restore it as a NEW revision on the same session.
  func testRetranscribeUndoAndRedoUseRustCursorAndKeepOriginalAvailable() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    engine.lastSessionAudioPathValue = "/tmp/take-undo.wav"
    engine.transcriptionText = "gorsza wersja"
    engine.historyEntries = [
      CsDocumentHistoryEntry(
        revision: 7, renderedText: "dobra wersja",
        provenance: "raw", emittedAt: "2026-10-10T00:00:00Z")
    ]
    state.engine = engine
    projectText(
      "dobra wersja", to: state, canRetranscribe: true, terminal: true,
      sessionId: "take-undo", reducerRevision: 7)
    let seeded = await waitUntil { !state.transcriptVersions.options.isEmpty }
    XCTAssertTrue(seeded, "revision 7 history applied")
    let committed = expectation(description: "retranscribe committed")
    engine.onRevision = { committed.fulfill() }
    state.retranscribe(pass: .fullHq)
    await fulfillment(of: [committed], timeout: 2)
    XCTAssertEqual(engine.revisionRequests.first?.renderedText, "gorsza wersja")
    projectText(
      "gorsza wersja", to: state, canRetranscribe: true, terminal: true,
      sessionId: "take-undo", reducerRevision: 8, reducerAction: "apply_manual_edit",
      documentReceipt: CsManualDocumentRevisionReceipt(
        receiptId: "user-edit-test-8", provenance: .retranscribe,
        sessionId: "take-undo", sourceRevision: 7, revision: 8,
        renderedText: "gorsza wersja", captureEpoch: nil, captureReceiptId: nil))
    let settled = await waitUntil { !state.retranscribePending }
    XCTAssertTrue(settled, "Undo starts after the authenticated retranscription projection")
    let undoable = await waitUntil { state.transcriptVersions.canUndo }
    XCTAssertTrue(undoable, "revision 8 history applied with a step behind it")
    let restored = expectation(description: "undo selected original")
    engine.onRestore = { restored.fulfill() }
    state.undoDocumentVersion()
    await fulfillment(of: [restored], timeout: 2)
    projectText(
      "dobra wersja", to: state, terminal: true, lifecycleTerminal: false,
      sessionId: "take-undo", reducerRevision: 9, reducerAction: "apply_manual_edit",
      documentReceipt: emptyRecoveryReceipt(
        text: "dobra wersja", provenance: .navigation,
        sessionId: "take-undo", source: 8, revision: 9,
        epoch: nil, captureReceipt: nil))
    let redoable = await waitUntil { state.transcriptVersions.canRedo }
    XCTAssertTrue(redoable, "revision 9 history applied at the restored step")
    XCTAssertEqual(engine.restoredSelections, [0])
    XCTAssertFalse(state.transcriptVersions.canUndo)
    XCTAssertTrue(state.transcriptVersions.canRedo)
    XCTAssertEqual(state.transcriptVersions.options.count, 2)
  }

  func testLateRetranscriptionCannotCommitOverANewCapture() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    engine.audioPathsBySession["old-take"] = "/tmp/old-take.wav"
    state.engine = engine
    projectText(
      "old words", to: state, canRetranscribe: true, terminal: true,
      sessionId: "old-take", reducerRevision: 4)
    var completion: CheckedContinuation<CsTranscription, Error>?
    let entered = expectation(description: "old inference entered")
    let finished = expectation(description: "old inference returned")
    engine.transcriptionHandler = { _ in
      let result = try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<CsTranscription, Error>) in
        completion = continuation
        entered.fulfill()
      }
      finished.fulfill()
      return result
    }
    state.retranscribe(pass: .fullHq)
    await fulfillment(of: [entered], timeout: 2)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("new words", to: state, sessionId: "new-take", reducerRevision: 1)
    completion?.resume(returning: CsTranscription(text: "late old result", language: "pl"))
    await fulfillment(of: [finished], timeout: 2)
    await Task.yield()

    XCTAssertTrue(engine.revisionRequests.isEmpty, "superseded inference must not issue a revision")
    XCTAssertEqual(state.activeText, "new words")
    XCTAssertTrue(state.recording)
    XCTAssertNil(state.errorDiagnosticDetail)
  }

  func testRetranscribeUsesVisibleTakeAfterLaterQuietTake() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    engine.lastSessionAudioPathValue = "/tmp/quiet-b.wav"
    engine.audioPathsBySession["spoken-a"] = "/tmp/spoken-a.wav"
    engine.transcriptionText = "poprawione A"
    state.engine = engine
    projectText(
      "pierwotne A", to: state, canRetranscribe: true, terminal: true,
      sessionId: "spoken-a", reducerRevision: 4)
    let committed = expectation(description: "A revision committed")
    engine.onRevision = { committed.fulfill() }
    state.retranscribe(pass: .cloud)
    await fulfillment(of: [committed], timeout: 2)
    XCTAssertEqual(Set(engine.requestedAudioSessionIds), ["spoken-a"])
    XCTAssertEqual(engine.transcribedPaths, ["cloud:/tmp/spoken-a.wav"])
    XCTAssertEqual(engine.revisionRequests.first?.sessionId, "spoken-a")
    XCTAssertTrue(
      state.retranscribePending,
      "the selected audio was decoded, but its projection is still in transit")
    projectText(
      "poprawione A", to: state, canRetranscribe: true, terminal: true,
      sessionId: "spoken-a", reducerRevision: 5, reducerAction: "apply_manual_edit",
      documentReceipt: CsManualDocumentRevisionReceipt(
        receiptId: "user-edit-test-5", provenance: .retranscribe,
        sessionId: "spoken-a", sourceRevision: 4, revision: 5,
        renderedText: "poprawione A", captureEpoch: nil, captureReceiptId: nil))
    let settled = await waitUntil { !state.retranscribePending }
    XCTAssertTrue(settled)
    XCTAssertEqual(state.engineChip, "cloud")
  }

  /// The rollback repaints the canvas, so it dies with its take: a new capture
  /// must never restore words over a different session's document.
  func testVersionNavigationDoesNotSurviveANewCapture() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    engine.historyEntries = ["stary", "nowy"].enumerated().map { index, text in
      CsDocumentHistoryEntry(
        revision: UInt64(index + 2), renderedText: text,
        provenance: "retranscribe", emittedAt: "2026-10-10T00:00:00Z")
    }
    state.engine = engine
    projectText("nowy", to: state, terminal: true, sessionId: "take-a", reducerRevision: 3)
    for _ in 0..<30 { await Task.yield() }
    XCTAssertTrue(state.transcriptVersions.canUndo)
    state.handleRecordingStarted()
    XCTAssertFalse(state.transcriptVersions.canUndo)
    XCTAssertFalse(state.transcriptVersions.canRedo)
  }

  func testTerminalFailureHandsTheDraftToTheComposerJoin() {
    let state = OverlayState()
    var delivered: [(text: String, sessionId: String)] = []
    state.onComposerTranscript = { text, sessionId in
      delivered.append((text: text, sessionId: sessionId))
      return .admitted(threadID: UUID())
    }
    state.handleRecordingStarted()
    projectText("zdanie pierwsze", to: state, sessionId: "failed-take-join")

    state.handleError(message: "transcription_failed: engine gave up mid-take")

    XCTAssertEqual(delivered.count, 1, "the failed take must reach the composer join")
    XCTAssertEqual(delivered.first?.text, "zdanie pierwsze")
    XCTAssertEqual(delivered.first?.sessionId, "failed-take-join")
    XCTAssertEqual(state.toast, "Transcription incomplete")

    state.handleError(message: "transcription_failed: engine gave up mid-take")
    XCTAssertEqual(delivered.count, 1, "a duplicate terminal must not insert a second copy")
  }

  func testEngineErrorSidebandPreservesProjectedPhaseOnEmptyTake() {
    let state = OverlayState()
    state.handleError(message: "layer1_lane_degraded: Layer 1 lane fell back")
    XCTAssertEqual(state.mode, .listening)
    XCTAssertEqual(state.errorDiagnosticDetail, "layer1_lane_degraded: Layer 1 lane fell back")
    XCTAssertEqual(state.errorMessage, "Couldn't start recording")
  }

  @MainActor
  func testFormattedOverlayMinimumHeightSnapshotRenders() throws {
    let state = OverlayState()
    state.setPresentationMode(.expanded)
    let longTranscript = Array(
      repeating:
        "Choose Insert to paste the text where you want it and press Return. The clipboard is untouched.",
      count: 20
    ).joined(separator: "\n")
    projectText(longTranscript, to: state, terminal: true)
    let size = CGSize(
      width: 617,
      height: DictationOverlayWindow.minSize.height
    )
    let hostingView = NSHostingView(
      rootView: DictationOverlayView(state: state)
        .environment(\.csTextScale, 0.8)
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .dark)
    )
    let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.appearance = appearance
    hostingView.appearance = appearance
    hostingView.sizingOptions = []
    hostingView.safeAreaRegions = []
    window.contentView = hostingView
    window.setContentSize(size)
    hostingView.frame = CGRect(origin: .zero, size: size)
    hostingView.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    guard let bitmap = hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds) else {
      return XCTFail("could not allocate the formatted overlay bitmap")
    }
    appearance.performAsCurrentDrawingAppearance {
      hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)
    }
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
      XCTFail("could not render the formatted overlay")
      return
    }
    let dest = FileManager.default.temporaryDirectory
      .appendingPathComponent("codescribe-formatted-overlay-min-height.png")
    try png.write(to: dest)
    XCTAssertGreaterThan(png.count, 800)

    // Measure an empty right-hand footer corridor, away from the engine label,
    // the centered live-wire dock handle, and the developer-power mark. Work
    // in logical coordinates, then scale into the Retina bitmap: the previous
    // raw x=140 range accidentally crossed `local apple` at 2x. Bright glyphs
    // here mean the transcript escaped its clipped body.
    let scaleX = CGFloat(bitmap.pixelsWide) / size.width
    let scaleY = CGFloat(bitmap.pixelsHigh) / size.height
    func brightPixels(x: Range<Int>, y: Range<Int>) -> Int {
      var count = 0
      for column in x {
        for row in y {
          guard let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB)
          else { continue }
          if color.redComponent > 0.7 && color.greenComponent > 0.7
            && color.blueComponent > 0.7 && color.alphaComponent > 0.5
          {
            count += 1
          }
        }
      }
      return count
    }
    // Bitmap rows start at the top. Prove text rendered before checking its
    // exclusion from the bottom strip; a collapsed/empty canvas cannot pass.
    XCTAssertGreaterThan(
      brightPixels(
        x: Int(40 * scaleX)..<Int(520 * scaleX),
        y: Int(60 * scaleY)..<Int(170 * scaleY)),
      Int(100 * scaleX * scaleY), "transcript body did not render")
    XCTAssertLessThan(
      brightPixels(
        x: Int(390 * scaleX)..<Int(520 * scaleX),
        y: Int((size.height - 28) * scaleY)..<Int((size.height - 6) * scaleY)),
      Int(20 * scaleX * scaleY), "formatted transcript painted into the footer band")
  }

  func testProjectionFixturesMirrorEveryCanvasField() {
    let state = OverlayState()
    let rows:
      [(
        phase: String, text: String, mode: String, paste: Bool, insert: Bool,
        copy: Bool, retranscribe: Bool, format: Bool, terminal: Bool
      )] = [
        ("listening", "  exact live\ntext  ", "dictation", false, false, true, false, true, false),
        ("finalizing", "final pass", "assistive", false, false, true, false, false, false),
        ("formatted", "final text", "dictation", true, true, true, true, true, true),
        ("no_speech", "", "dictation", false, false, false, true, false, true),
        // The refused phase round-trips its raw value like any other. Before
        // the enum case existed this row would have failed on `mode.rawValue`
        // alone, because the parse fell back to the previous phase.
        ("coverage_refused", "unsealed words", "dictation", false, false, true, true, false, true),
        ("error", "kept draft", "dictation", false, false, true, true, false, true),
      ]

    for (index, row) in rows.enumerated() {
      projectText(
        row.text,
        to: state,
        mode: row.mode,
        phase: row.phase,
        canPaste: row.paste,
        canInsert: row.insert,
        canCopy: row.copy,
        canRetranscribe: row.retranscribe,
        canFormat: row.format,
        terminal: row.terminal,
        sessionId: "canvas-row-\(index)"
      )

      XCTAssertEqual(state.mode.rawValue, row.phase)
      XCTAssertEqual(state.formattedText, row.text)
      XCTAssertEqual(state.activeText, row.text)
      XCTAssertEqual(state.transcriptMode, row.mode)
      XCTAssertEqual(state.revision, UInt64(index + 1))
      XCTAssertEqual(state.canPaste, row.paste)
      XCTAssertEqual(state.canInsert, row.insert)
      XCTAssertEqual(state.canCopy, row.copy)
      XCTAssertEqual(state.canRetranscribe, row.retranscribe)
      XCTAssertEqual(state.canFormat, row.format)
      XCTAssertEqual(state.terminal, row.terminal)
    }
  }

  func testCanvasKeepsProjectedActionsAndDiscretePlacementChrome() throws {
    let macosDir = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let overlayDir = macosDir.appendingPathComponent("Codescribe/Screens/Overlay")
    let overlaySource = try String(
      contentsOf: overlayDir.appendingPathComponent("DictationOverlayView.swift"),
      encoding: .utf8
    )
    let splitPath = overlayDir.appendingPathComponent("OverlaySplitPrimaryAction.swift").path

    XCTAssertFalse(FileManager.default.fileExists(atPath: splitPath))
    XCTAssertFalse(
      overlaySource.contains("overlay-auto-paste"),
      "paste mode lives in Settings and the tray, not in the overlay header")
    XCTAssertTrue(overlaySource.contains(".contextMenu { OverlayHeaderMenu(state: state) }"))
    XCTAssertFalse(overlaySource.contains("OverlayPlacementMenu"))
    XCTAssertFalse(overlaySource.contains("private var placementMenu"))
    XCTAssertFalse(overlaySource.contains("performPrimaryAction"))
    XCTAssertTrue(overlaySource.contains("OverlayIntentRail"))
    XCTAssertFalse(
      overlaySource.contains("CloseDot"),
      "the rail is the sole overlay control surface"
    )
    XCTAssertTrue(
      overlaySource.contains("chromeWaveform"),
      "waveform stays in the primary chrome"
    )
    XCTAssertFalse(
      overlaySource.contains("private var actionRow"),
      "do not restore the fat bottom Finish/Close row"
    )
  }

  @MainActor
  func testSlimOverlayListeningChromeRendersWithoutBottomActionMass() throws {
    let state = OverlayState.previewListening()
    let size = CGSize(
      width: DictationOverlayWindow.minSize.width,
      height: DictationOverlayWindow.minSize.height
    )
    let hostingView = NSHostingView(
      rootView: DictationOverlayView(state: state)
        .frame(width: size.width, height: size.height)
        .preferredColorScheme(.dark)
    )
    hostingView.frame = CGRect(origin: .zero, size: size)
    hostingView.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    guard let bitmap = hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds) else {
      return XCTFail("could not allocate the slim listening overlay bitmap")
    }
    hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
      XCTFail("could not render the slim listening overlay")
      return
    }
    let dest = FileManager.default.temporaryDirectory
      .appendingPathComponent("codescribe-slim-listening-overlay-min-width.png")
    try png.write(to: dest)
    XCTAssertGreaterThan(png.count, 800)
    XCTAssertEqual(DictationOverlayWindow.minSize.width, 360)
    XCTAssertEqual(
      DictationOverlayWindow.minSize.height,
      OverlayTranscriptActionsLayout.minimumExpandedHeight)
  }

  /// Project one event for an explicitly named session, so a test can replay
  /// two Bus sessions whose sequences both restart at 1 — the production shape
  /// `projectText` cannot express because it pins a single session id.
  private func projectSessionText(
    _ text: String,
    sessionId: String,
    sequence: UInt64,
    to state: OverlayState,
    terminal: Bool = false
  ) {
    let sampleStart = (sequence - 1) * 16_000
    let sampleEnd = sequence * 16_000
    let receipt = projectedAcousticReceipt(
      serial: "\(sessionId)-acoustic-\(sequence)",
      sessionId: sessionId,
      sampleStart: sampleStart,
      sampleEnd: sampleEnd,
      wordEvidence: ["\(sessionId)-word-\(sequence)"],
      layerDecisions: ["\(sessionId)-layer-\(sequence)"],
      sealReceipt: terminal ? "\(sessionId)-seal-\(sequence)" : nil
    )
    state.applyTranscriptProjection(
      transcriptProjection(
        sequence: sequence,
        emittedAt: "2026-08-28T00:00:00Z",
        sessionId: sessionId,
        renderedText: text,
        phase: terminal ? "formatted" : "listening",
        terminal: terminal,
        reducerAction: terminal ? "record_ledger_terminal_seal" : "record_ledger_projection",
        sampleStart: sampleStart,
        sampleEnd: sampleEnd,
        canPaste: terminal,
        canInsert: terminal,
        canRetranscribe: terminal,
        canFormat: !terminal,
        acousticReceipts: [receipt]
      )
    )
  }

  /// Regression, div0 2026-08-28: three takes in one app process, sessions
  /// `5567c17a` → `f15f4ad3`. Rust sealed both correctly, but the overlay kept
  /// painting the first take's text over the second and then raised
  /// "Recording ended before a sealed transcript was committed". Bus sequences
  /// restart at 1 per session, so a terminal-seal latch and a monotonic
  /// sequence guard held across sessions drop every projection of take 2.
  func testSecondSessionProjectionsAreNotLatchedByTheFirstSessionSeal() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectSessionText(
      "Panie agenci masz brzydkie pięty",
      sessionId: "5567c17a",
      sequence: 42,
      to: state,
      terminal: true
    )
    XCTAssertEqual(state.formattedText, "Panie agenci masz brzydkie pięty")

    // Take 2 in the same process: a fresh session whose sequences start at 1.
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectSessionText(
      "Jestem naprawdę na skraju",
      sessionId: "f15f4ad3",
      sequence: 1,
      to: state
    )
    projectSessionText(
      "Jestem naprawdę na skraju wytrzymałości",
      sessionId: "f15f4ad3",
      sequence: 2,
      to: state,
      terminal: true
    )

    XCTAssertEqual(state.formattedText, "Jestem naprawdę na skraju wytrzymałości")
    XCTAssertEqual(state.mode, .formatted)
    state.finishControllerRecording()
    XCTAssertNil(state.errorMessage)
  }

  /// Admission fences stale paint without reducing or sealing transcript text.
  /// The producer still owns the contents of every accepted snapshot.
  func testWithinOneSessionSwiftRejectsStalePaintWithoutReducingText() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    state.handleRecordingPreparing()
    state.handleRecordingStarted()

    projectSessionText("pierwsza", sessionId: "same-session", sequence: 5, to: state)
    XCTAssertEqual(state.formattedText, "pierwsza")

    projectSessionText("spóźniona", sessionId: "same-session", sequence: 3, to: state)
    XCTAssertEqual(state.formattedText, "pierwsza")

    projectSessionText(
      "zapieczętowana",
      sessionId: "same-session",
      sequence: 6,
      to: state,
      terminal: true
    )
    XCTAssertEqual(state.formattedText, "zapieczętowana")

    projectSessionText("po pieczęci", sessionId: "same-session", sequence: 7, to: state)
    XCTAssertEqual(state.formattedText, "po pieczęci")
    XCTAssertEqual(state.mode, .listening)
    XCTAssertFalse(state.terminal)
  }

  /// Founder witness, Dragon build `3bae96614` (2026-09-09): a new take opened
  /// showing the PREVIOUS take's transcript. The lifecycle used to keep the old
  /// projection in the paint path — this test previously asserted that as the
  /// contract (`…DoesNotClearTheLastProjection`, `mode == .formatted` and the
  /// old words on a fresh capture). The witness falsified it.
  ///
  /// The real concern that test defended survives and is asserted here: the
  /// lifecycle must not DESTROY the last projection. It is retired out of the
  /// paint path and stays readable, which is a different thing from painting it
  /// as new speech.
  func testRecordingLifecycleRetiresThePriorProjectionInsteadOfPaintingIt() {
    let state = OverlayState()

    state.handleRecordingStarted()
    projectSessionText(
      "tekst poprzedniego nagrania",
      sessionId: "previous-take",
      sequence: 9,
      to: state,
      terminal: true
    )
    state.finishControllerRecording()
    XCTAssertEqual(state.activeText, "tekst poprzedniego nagrania")
    let firstGeneration = state.captureGeneration

    state.handleRecordingStarted()

    XCTAssertEqual(state.mode, .listening, "a pending capture is not a formatted take")
    XCTAssertEqual(state.activeText, "", "no old speech on a new take's canvas")
    XCTAssertEqual(state.formattedText, "")
    XCTAssertEqual(state.canvasText, "")
    XCTAssertFalse(state.terminal)
    XCTAssertFalse(state.canPaste)
    XCTAssertFalse(state.canInsert)
    XCTAssertFalse(state.canCopy)
    XCTAssertFalse(state.canRetranscribe)
    XCTAssertFalse(state.canFormat)
    XCTAssertGreaterThan(state.captureGeneration, firstGeneration)

    // Not destroyed — the prior document is still readable, and its session is
    // retired so its own late events cannot repaint this capture.
    XCTAssertEqual(state.supersededTakes.count, 1)
    XCTAssertEqual(state.pendingSupersededTake?.renderedText, "tekst poprzedniego nagrania")
    XCTAssertEqual(state.pendingSupersededTake?.sessionId, "previous-take")
    XCTAssertNil(state.pendingSupersededTake?.unsavedDraft)

    projectSessionText(
      "tekst nowego nagrania",
      sessionId: "new-take",
      sequence: 1,
      to: state
    )
    XCTAssertEqual(state.mode, .listening)
    XCTAssertEqual(state.formattedText, "tekst nowego nagrania")
  }

  // MARK: Acceptance 1 — old formatted take + dirty draft cannot reach a new one

  func testFormattedTakeWithDirtyDraftLeavesNoOldSpeechOnTheNextCapture() {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine

    projectText(
      "Tekst poprzedniej sesji.",
      to: state,
      canPaste: true,
      canInsert: true,
      canRetranscribe: true,
      terminal: true,
      sessionId: "take-1"
    )
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Tekst poprzedniej sesji z moją poprawką.")
    XCTAssertTrue(state.isRevisionDraftDirty)
    XCTAssertEqual(state.canvasText, "Tekst poprzedniej sesji z moją poprawką.")
    // A genuine focus exit schedules the commit; the next capture arrives first.
    state.endTranscriptEdit()

    state.handleRecordingPreparing()
    XCTAssertEqual(state.canvasText, "", "preparing alone must clear the canvas")
    XCTAssertEqual(state.formattedText, "")
    XCTAssertFalse(state.isRevisionDraftDirty)
    XCTAssertFalse(state.isEditingTranscript)
    XCTAssertFalse(state.isTranscriptEditable)

    state.handleRecordingStarted()
    XCTAssertEqual(state.canvasText, "")
    XCTAssertEqual(state.mode, .listening)

    // Both the sealed document and the uncommitted draft stayed recoverable,
    // and nothing was committed across the capture boundary.
    XCTAssertEqual(state.supersededTakes.count, 1)
    XCTAssertEqual(state.pendingSupersededTake?.sessionId, "take-1")
    XCTAssertEqual(state.pendingSupersededTake?.renderedText, "Tekst poprzedniej sesji.")
    XCTAssertEqual(
      state.pendingSupersededTake?.unsavedDraft, "Tekst poprzedniej sesji z moją poprawką.")
    XCTAssertEqual(
      state.pendingSupersededTake?.recoverableText,
      "Tekst poprzedniej sesji z moją poprawką.",
      "an explicit recovery hands back the user's own edit, not the ledger render")
    XCTAssertTrue(
      engine.revisionRequests.isEmpty,
      "a superseded draft is preserved for recovery, never committed mid-capture")
    XCTAssertFalse(state.revisionCommitPending)
    XCTAssertNil(state.revisionCommitError)
  }

  func testCleanDraftLeavesNoRecoverySlotBehind() {
    let state = OverlayState()
    projectText("Dokładnie ta sama treść.", to: state, terminal: true, sessionId: "clean-take")
    XCTAssertFalse(state.isRevisionDraftDirty)

    state.handleRecordingPreparing()
    XCTAssertNil(
      state.pendingSupersededTake?.unsavedDraft,
      "an unedited draft is not unsaved work and must not be offered as recovery")
    XCTAssertEqual(state.unacknowledgedSupersededEditCount, 0)
    XCTAssertEqual(state.pendingSupersededTake?.renderedText, "Dokładnie ta sama treść.")
  }

  // MARK: Recovery — retired status fencing and identity disposition

  /// The sibling status path released the capture BEFORE it ever looked at
  /// `event.sessionId`, while the projection path had been fencing retired
  /// sessions since the previous cut. A predecessor's delayed refusal therefore
  /// aborted its successor and reset the successor's transcript. The status
  /// carries the identity needed to refuse it.
  func testKnownRetiredStatusLeavesItsSuccessorsCaptureUntouched() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    var stoppedCount = 0
    var statusCallbacks = 0
    var closeCount = 0
    state.onRecordingStopped = { stoppedCount += 1 }
    state.onPresentationStatus = { statusCallbacks += 1 }
    state.onClose = { closeCount += 1 }

    // Take A runs to a terminal projection, then a successor retires it.
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectSessionText(
      "pierwsze nagranie", sessionId: "take-A", sequence: 1, to: state, terminal: true)
    state.finishControllerRecording()
    let stoppedAfterA = stoppedCount

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    clock.now += 3
    projectSessionText("drugie nagranie", sessionId: "take-B", sequence: 2, to: state)
    let generation = state.captureGeneration

    XCTAssertEqual(
      state.statusAddressing(for: refusalStatus(sessionId: "take-A")), .retiredSession)
    state.applyPresentationStatus(refusalStatus(sessionId: "take-A"))

    XCTAssertNil(
      state.presentationStatus, "a retired status must not paint the successor's card")
    XCTAssertEqual(state.formattedText, "drugie nagranie", "the successor's text survives")
    XCTAssertEqual(state.mode, .listening, "the successor's chrome is untouched")
    XCTAssertFalse(state.terminal)
    XCTAssertTrue(state.audioReady, "the successor's capture is not released")
    XCTAssertEqual(state.captureGeneration, generation)
    XCTAssertEqual(state.elapsedCaptureSeconds(), 3, "the successor's clock keeps running")
    XCTAssertEqual(stoppedCount, stoppedAfterA, "no release was owed for the successor")
    XCTAssertEqual(statusCallbacks, 0)
    // No countdown was armed against the live take.
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closeCount, 0)
  }

  /// Paired control for the fence above: a failure addressed to the CURRENT
  /// capture still presents its card and still releases its own capture.
  func testCurrentAddressedFailureStillPresentsAndReleasesItsOwnCapture() {
    let state = OverlayState()
    var stoppedCount = 0
    var statusCallbacks = 0
    state.onRecordingStopped = { stoppedCount += 1 }
    state.onPresentationStatus = { statusCallbacks += 1 }

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectSessionText("bieżące nagranie", sessionId: "take-live", sequence: 1, to: state)

    XCTAssertEqual(
      state.statusAddressing(for: refusalStatus(sessionId: "take-live")), .currentCapture)
    state.applyPresentationStatus(refusalStatus(sessionId: "take-live"))

    XCTAssertEqual(state.presentationStatus?.sessionId, "take-live")
    XCTAssertEqual(state.mode, .error)
    XCTAssertTrue(state.terminal)
    XCTAssertFalse(state.audioReady, "the addressed failure released its own capture")
    XCTAssertEqual(stoppedCount, 1)
    XCTAssertEqual(statusCallbacks, 1)
  }

  /// Explicit disposition for the two identity-less cases, read off the
  /// producer rather than guessed. An unobserved session id is addressed here,
  /// because the lifecycle callbacks carry no session id at all and the sole
  /// producer of `admission_refused` emits it from the start path of the take
  /// the user just asked for. A calibration outcome has NO capture identity by
  /// construction, so ending a live take on one would be minting identity.
  func testIdentitylessStatusDispositionIsExplicitAndNeverMintsIdentity() {
    let state = OverlayState()
    var stoppedCount = 0
    state.onRecordingStopped = { stoppedCount += 1 }

    XCTAssertEqual(
      state.statusAddressing(for: refusalStatus(sessionId: "never-observed")),
      .currentCapture,
      "an unobserved identity cannot be classified as a predecessor by presentation alone")
    XCTAssertEqual(
      state.statusAddressing(for: calibrationFailure()), .currentCapture,
      "with nothing in flight a calibration card is simply the current card")

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectSessionText("nagranie w toku", sessionId: "live", sequence: 1, to: state)

    XCTAssertEqual(
      state.statusAddressing(for: calibrationFailure()), .foreignToLiveCapture)
    state.applyPresentationStatus(calibrationFailure())

    XCTAssertEqual(
      state.presentationStatus?.kind, "calibration_failed",
      "the card is still product truth")
    XCTAssertEqual(
      state.formattedText, "nagranie w toku",
      "a Settings calibration result may not wipe a live take")
    XCTAssertTrue(state.audioReady)
    XCTAssertEqual(state.mode, .listening)
    XCTAssertFalse(state.terminal)
    XCTAssertEqual(stoppedCount, 0)

    // A refusal with no session id IS a capture verdict, and still lands.
    state.applyPresentationStatus(refusalStatus(sessionId: nil))
    XCTAssertEqual(state.mode, .error)
    XCTAssertTrue(state.terminal)
    XCTAssertEqual(stoppedCount, 1)
  }

  // MARK: Transcription readiness — never silent, never ends a live take

  /// The two readiness kinds as `PresentationStatusProjection` emits them. The
  /// message is the blocker's diagnostic action and must never be painted.
  private func readinessStatus(
    kind: String, code: String, sessionId: String?, terminal: Bool
  ) -> CsPresentationStatusEvent {
    CsPresentationStatusEvent(
      schema: "codescribe.presentation-status.v1",
      emittedAt: "2026-11-13T00:00:00Z",
      sessionId: sessionId,
      kind: kind,
      code: code,
      statusLabel: kind == "transcription_unavailable"
        ? "transcription unavailable" : "message not sent",
      headline: kind == "transcription_unavailable"
        ? "Transcription unavailable" : "Message not sent",
      message: "measured 88200Hz/1ch, current 48000Hz/1ch — Re-run Calibrate microphone.",
      isError: true,
      terminal: terminal,
      calibrationVersion: nil
    )
  }

  private func calibrationSuccess() -> CsPresentationStatusEvent {
    CsPresentationStatusEvent(
      schema: "codescribe.presentation-status.v1",
      emittedAt: "2026-11-13T00:00:00Z",
      sessionId: nil,
      kind: "calibration_succeeded",
      code: "calibration_succeeded",
      statusLabel: "calibrated",
      headline: "Microphone calibration saved",
      message: "Built-in Microphone at 48000 Hz is ready for recording.",
      isError: false,
      terminal: true,
      calibrationVersion: "cal2-built-in-microphone-1"
    )
  }

  /// Everything a live take shows that a foreign status may not move.
  private struct LiveTakePresentation: Equatable {
    let mode: OverlayMode
    let text: String
    let draft: String
    let recording: Bool
    let warmingUp: Bool
    let transcribing: Bool
    let audioReady: Bool
    let presentationStatus: OverlayPresentationStatus?
    let finalized: Bool
    let terminal: Bool
    let countdown: Int?
    let generation: UInt64

    @MainActor init(_ state: OverlayState) {
      mode = state.mode
      text = state.formattedText
      draft = state.revisionDraft
      recording = state.recording
      warmingUp = state.warmingUp
      transcribing = state.transcribing
      audioReady = state.audioReady
      presentationStatus = state.presentationStatus
      finalized = state.finalized
      terminal = state.terminal
      countdown = state.agentSendCountdownSeconds
      generation = state.captureGeneration
    }
  }

  /// QC P1: a refused voice message for channel B names no capture. Live
  /// dictation A keeps every pixel of its presentation; B is answered by a
  /// toast and by the readiness owner the tray reads.
  func testChannelRefusalLeavesALiveDictationTakeUntouched() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectSessionText("nagranie A w toku", sessionId: "take-A", sequence: 1, to: state)
    var stoppedCount = 0
    var statusCallbacks = 0
    state.onRecordingStopped = { stoppedCount += 1 }
    state.onPresentationStatus = { statusCallbacks += 1 }
    let before = LiveTakePresentation(state)

    state.applyPresentationStatus(
      readinessStatus(
        kind: "channel_admission_refused", code: "admission_calibration_refused",
        sessionId: "agent-channel-2-refused-1", terminal: true))

    XCTAssertEqual(LiveTakePresentation(state), before, "take A must not move")
    XCTAssertEqual(state.formattedText, "nagranie A w toku")
    XCTAssertEqual(stoppedCount, 0)
    XCTAssertEqual(statusCallbacks, 0)
    XCTAssertEqual(
      state.readiness.state, .blocked(code: "admission_calibration_refused"))
    XCTAssertEqual(state.toast, AdmissionRefusalCopy.messageNotSent())
  }

  /// With nothing on the canvas the refusal is a short card that hides itself,
  /// in the app's words, never the Rust diagnostic.
  func testChannelRefusalOnAnIdleOverlayShowsAShortCard() throws {
    let state = OverlayState()
    var statusCallbacks = 0
    state.onPresentationStatus = { statusCallbacks += 1 }

    state.applyPresentationStatus(
      readinessStatus(
        kind: "channel_admission_refused", code: "admission_calibration_unusable",
        sessionId: "agent-channel-3-refused-1", terminal: true))

    let status = try XCTUnwrap(state.presentationStatus)
    XCTAssertEqual(status.headline, AdmissionRefusalCopy.messageNotSent())
    XCTAssertEqual(
      status.message,
      AdmissionRefusalCopy.unavailableHeadline(code: "admission_calibration_unusable"))
    XCTAssertFalse(status.message.contains("88200"), "no raw diagnostics")
    XCTAssertTrue(state.terminal)
    XCTAssertEqual(state.mode, .error)
    XCTAssertTrue(state.formattedText.isEmpty, "no transcript is invented")
    XCTAssertEqual(statusCallbacks, 1)
  }

  /// A retired take's delayed status is old evidence. After the calibration
  /// was repaired it may neither block the shared readiness verdict (tray,
  /// chip, status-bar mark) nor toast; a fresh channel refusal still does.
  func testRetiredTakesLateStatusCannotBlockReadinessAfterARepair() {
    let state = OverlayState()
    let code = "admission_calibration_unusable"
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectSessionText(
      "pierwsze nagranie", sessionId: "take-A", sequence: 1, to: state, terminal: true)
    state.finishControllerRecording()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectSessionText("drugie nagranie", sessionId: "take-B", sequence: 2, to: state)
    XCTAssertEqual(
      state.statusAddressing(
        for: readinessStatus(
          kind: "transcription_unavailable", code: code, sessionId: "take-A", terminal: false)),
      .retiredSession)
    XCTAssertEqual(state.readiness.state, .ready)
    let toastBefore = state.toast

    state.applyPresentationStatus(
      readinessStatus(
        kind: "transcription_unavailable", code: code, sessionId: "take-A", terminal: false))

    XCTAssertEqual(state.readiness.state, .ready, "old evidence never blocks the shared verdict")
    XCTAssertEqual(state.toast, toastBefore)
    XCTAssertNil(state.footerWarning)

    state.applyPresentationStatus(
      readinessStatus(
        kind: "channel_admission_refused", code: code,
        sessionId: "agent-channel-3-refused-2", terminal: true))
    XCTAssertEqual(
      state.readiness.state, .blocked(code: code), "a fresh refusal is current evidence")
  }

  /// The status may land before the take's start callbacks, whose reset
  /// clears the toast; the chip comes from the readiness owner and the take
  /// start names the blocker again. Capture is never ended.
  func testTranscriptionUnavailableKeepsTheTakeRecordingAndRaisesTheMicrophoneChip() {
    let state = OverlayState()
    var stoppedCount = 0
    var statusCallbacks = 0
    state.onRecordingStopped = { stoppedCount += 1 }
    state.onPresentationStatus = { statusCallbacks += 1 }
    let code = "admission_calibration_unusable"
    let unavailable = readinessStatus(
      kind: "transcription_unavailable", code: code, sessionId: "take-1", terminal: false)

    state.applyPresentationStatus(unavailable)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()

    XCTAssertEqual(state.readiness.state, .blocked(code: code))
    XCTAssertTrue(state.recording)
    XCTAssertEqual(state.mode, .listening)
    XCTAssertFalse(state.finalized)
    XCTAssertFalse(state.terminal)
    XCTAssertNil(state.presentationStatus)
    XCTAssertEqual(state.footerWarning, OverlayWarningCopy.transcriptionUnavailable(code: code))
    XCTAssertEqual(state.footerWarning?.owner, .microphone)
    XCTAssertTrue(state.liveTakeCannotBeTranscribed)
    XCTAssertEqual(state.toast, AdmissionRefusalCopy.unavailableHeadline(code: code))

    // Arriving after the start changes nothing about the capture either.
    let before = LiveTakePresentation(state)
    state.applyPresentationStatus(unavailable)
    XCTAssertEqual(LiveTakePresentation(state), before)
    XCTAssertEqual(stoppedCount, 0)
    XCTAssertEqual(statusCallbacks, 0)
  }

  func testCalibrationSuccessClearsTheReadinessNoticeAndTheChip() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    state.applyPresentationStatus(
      readinessStatus(
        kind: "transcription_unavailable", code: "admission_calibration_refused",
        sessionId: "take-1", terminal: false))
    XCTAssertNotNil(state.footerWarning)

    state.applyPresentationStatus(calibrationSuccess())

    XCTAssertEqual(state.readiness.state, .ready)
    XCTAssertFalse(state.liveTakeCannotBeTranscribed)
    XCTAssertNil(state.footerWarning)
    XCTAssertTrue(state.recording, "a Settings calibration result does not end the take")
  }

  // MARK: Transcription readiness — a started take settles from its own evidence

  /// A readiness owner whose probe counts its reads and answers `verdict`.
  private func countingReadiness(
    verdict: CsAdmissionReadiness
  ) -> (store: TranscriptionReadinessStore, reads: OSAllocatedUnfairLock<Int>) {
    let reads = OSAllocatedUnfairLock(initialState: 0)
    let store = TranscriptionReadinessStore(probe: {
      reads.withLock { $0 += 1 }
      return verdict
    })
    return (store, reads)
  }

  /// A blocker repaired outside a calibration (a grant, a device, the Seal
  /// lane) leaves the store blocked. A take the controller named no blocker
  /// for shows no toast from that old verdict; the store is re-read once and
  /// settles to ready.
  func testStartedTakeWithoutItsOwnBlockerStatusRereadsTheVerdictAndShowsNoToast() async {
    let (store, reads) = countingReadiness(verdict: .sampleGranted)
    let state = OverlayState(readiness: store)
    state.readiness.apply(
      readinessStatus(
        kind: "admission_refused", code: "admission_seal_lane_disarmed", sessionId: nil,
        terminal: true))
    XCTAssertEqual(state.readiness.state, .blocked(code: "admission_seal_lane_disarmed"))

    state.handleRecordingPreparing()
    state.handleRecordingStarted()

    XCTAssertNil(state.toast, "the stored verdict is not evidence about this take")
    let settled = await waitUntil { state.readiness.state == .ready }
    XCTAssertTrue(settled, "the re-read verdict settles the store")
    XCTAssertEqual(reads.withLock { $0 }, 1, "exactly one admission read")
    XCTAssertNil(state.toast)
    XCTAssertTrue(state.recording)
  }

  /// The controller's `transcription_unavailable` for this take precedes its
  /// `started` on the same stream: the toast names that take's own code and
  /// nothing is re-read. `pendingRead` is set synchronously by a request, so
  /// its absence right after `started` proves no read was asked for, however
  /// slowly a wrongly started read would have run.
  func testStartedTakeNamesItsOwnBlockerCodeWithoutReadingAdmission() {
    let (store, reads) = countingReadiness(verdict: .sampleGranted)
    let state = OverlayState(readiness: store)
    let code = "admission_calibration_refused"

    state.applyPresentationStatus(
      readinessStatus(
        kind: "transcription_unavailable", code: code, sessionId: "take-1", terminal: false))
    state.handleRecordingPreparing()
    XCTAssertNil(state.toast, "preparing precedes the take's own admission")
    state.handleRecordingStarted()

    XCTAssertEqual(state.toast, AdmissionRefusalCopy.unavailableHeadline(code: code))
    XCTAssertNil(store.pendingRead, "a named blocker needs no re-read")
    XCTAssertEqual(reads.withLock { $0 }, 0)
    XCTAssertEqual(state.readiness.state, .blocked(code: code))
  }

  /// A repeated `started` for an open capture settles nothing a second time.
  func testDuplicateStartedDoesNotReadAdmissionTwice() async throws {
    var verdict = CsAdmissionReadiness.sampleMissing
    verdict.code = "admission_seal_lane_disarmed"
    let (store, reads) = countingReadiness(verdict: verdict)
    let state = OverlayState(readiness: store)
    state.readiness.apply(
      readinessStatus(
        kind: "admission_refused", code: "admission_seal_lane_disarmed", sessionId: nil,
        terminal: true))

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    let firstRead = try XCTUnwrap(store.pendingRead, "the first started requests one read")
    await firstRead.value
    XCTAssertNil(store.pendingRead, "a finished read is no longer pending")
    state.handleRecordingStarted()

    XCTAssertNil(store.pendingRead, "the duplicate started must not request another read")
    XCTAssertEqual(reads.withLock { $0 }, 1)
    XCTAssertEqual(state.readiness.state, .blocked(code: "admission_seal_lane_disarmed"))
  }

  /// Names a blocker for take 1, lets `end` stop or abandon that take before
  /// its `started`, then starts the next take with no status of its own. That
  /// take gets no toast from take 1's code and re-reads the verdict once.
  private func assertBlockerDoesNotOutliveItsTake(
    _ path: String, file: StaticString = #filePath, line: UInt = #line,
    end: (OverlayState) -> Void
  ) async throws {
    let (store, reads) = countingReadiness(verdict: .sampleGranted)
    let state = OverlayState(readiness: store)
    let code = "admission_calibration_unusable"
    state.applyPresentationStatus(
      readinessStatus(
        kind: "transcription_unavailable", code: code, sessionId: "take-1", terminal: false))

    end(state)
    XCTAssertFalse(state.recording, "\(path) let take 1 go", file: file, line: line)
    state.handleRecordingPreparing()
    state.handleRecordingStarted()

    XCTAssertNil(
      state.toast, "\(path): take 1's blocker marker must not reach the next take",
      file: file, line: line)
    let read = try XCTUnwrap(
      store.pendingRead, "\(path): the next take re-reads the stored verdict",
      file: file, line: line)
    await read.value
    XCTAssertEqual(reads.withLock { $0 }, 1, path, file: file, line: line)
    XCTAssertEqual(state.readiness.state, .ready, path, file: file, line: line)
    XCTAssertNil(state.toast, path, file: file, line: line)
  }

  /// Every path that stops or abandons a take drops the blocker named for it.
  func testBlockerNamedForOneTakeDoesNotToastTheNextTake() async throws {
    try await assertBlockerDoesNotOutliveItsTake("a stop") { state in
      state.handleRecordingPreparing()
      state.finishControllerRecording()
    }
    try await assertBlockerDoesNotOutliveItsTake("an engine error") { state in
      state.handleRecordingPreparing()
      state.handleError(message: "capture_start_failed: controlled failure")
    }
    try await assertBlockerDoesNotOutliveItsTake("the warm-up watchdog") { state in
      state.handleRecordingPreparing()
      state.fireWarmupWatchdogForTests(generation: state.captureGeneration)
    }
    try await assertBlockerDoesNotOutliveItsTake("a terminal status") { state in
      state.handleRecordingPreparing()
      state.applyPresentationStatus(
        readinessStatus(
          kind: "admission_refused", code: "admission_calibration_unusable",
          sessionId: "take-1", terminal: true))
    }
    try await assertBlockerDoesNotOutliveItsTake("closing the overlay") { state in
      state.close()
    }
  }

  // MARK: Recovery — retained work is never implicitly evicted

  /// Edited A -> B -> clean B ends -> C. The old one-slot store replaced A's
  /// draft with `nil` at C's boundary, so an edit no user decision had ever
  /// consumed was gone. A capture boundary is not a user decision.
  func testEditedTakeSurvivesACleanSuccessorAndKeepsItsSessionAssociation() {
    let state = OverlayState()

    projectText("Zdanie A.", to: state, terminal: true, sessionId: "take-A")
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Zdanie A z moją poprawką.")
    XCTAssertTrue(state.isRevisionDraftDirty)
    state.endTranscriptEdit()

    // B is admitted, runs, and ends CLEAN — its seal seeds its own draft.
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("Zdanie B.", to: state, terminal: true, sessionId: "take-B")
    XCTAssertFalse(state.isRevisionDraftDirty)

    // C: the boundary that used to clear A's unacknowledged edit.
    state.handleRecordingPreparing()

    XCTAssertEqual(state.pendingSupersededTake?.sessionId, "take-A")
    XCTAssertEqual(state.pendingSupersededTake?.renderedText, "Zdanie A.")
    XCTAssertEqual(state.pendingSupersededTake?.unsavedDraft, "Zdanie A z moją poprawką.")
    XCTAssertEqual(state.unacknowledgedSupersededEditCount, 1)
    XCTAssertTrue(
      state.supersededTakes.contains { $0.sessionId == "take-B" },
      "B's clean document is retained too, but never at A's expense")
    XCTAssertEqual(state.canvasText, "", "and C still opens on an empty canvas")
  }

  /// A second edited outgoing take cannot silently overwrite unacknowledged A.
  func testASecondEditedTakeCannotOverwriteAnUnacknowledgedEdit() {
    let state = OverlayState()

    projectText("Zdanie A.", to: state, terminal: true, sessionId: "take-A")
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Zdanie A poprawione.")
    state.endTranscriptEdit()

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("Zdanie B.", to: state, terminal: true, sessionId: "take-B")
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Zdanie B poprawione.")
    state.endTranscriptEdit()

    state.handleRecordingPreparing()

    XCTAssertEqual(state.supersededTakes.map(\.sessionId), ["take-A", "take-B"])
    XCTAssertEqual(
      state.supersededTakes.compactMap(\.unsavedDraft),
      ["Zdanie A poprawione.", "Zdanie B poprawione."])
    XCTAssertEqual(state.unacknowledgedSupersededEditCount, 2)
    XCTAssertEqual(
      state.supersededRecoveryNotice, "2 unsaved edits to recover",
      "the number of waiting decisions is reported, never silently resolved")
  }

  /// Explicit recovery: reachable through the production intent route, hands
  /// the bytes back, and touches neither the reducer nor the current canvas.
  func testExplicitRecoveryHandsBackTheEditWithoutTouchingTheCurrentCapture() async {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let written = RecoveryWriteRecorder()
    state.recoveryClipboardWriter = written.writer

    projectText("Zdanie A.", to: state, terminal: true, sessionId: "take-A")
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Zdanie A z moją poprawką.")
    state.endTranscriptEdit()

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    XCTAssertEqual(state.canvasText, "", "the successor opens empty")
    XCTAssertTrue(
      OverlayIntentRail.projectedIntents(for: state).contains(.recoverSuperseded),
      "the retained edit is reachable from the sole action surface, mid-capture")

    state.relayIntent(.recoverSuperseded)
    await state.recoveryCopyTask?.value

    XCTAssertEqual(state.canvasText, "", "recovery never paints old words as current speech")
    XCTAssertFalse(state.hasRecoverableSupersededWork, "the decision was consumed")
    XCTAssertTrue(engine.revisionRequests.isEmpty, "recovery commits nothing to the reducer")
    XCTAssertNil(engine.pastedText, "recovery submits nothing")
    XCTAssertTrue(engine.sentAssistiveTexts.isEmpty)
    XCTAssertFalse(state.isEditingTranscript, "recovery takes no focus")
    XCTAssertFalse(
      OverlayIntentRail.projectedIntents(for: state).contains(.recoverSuperseded))

    // The bytes themselves left through the injected writer, never the reducer
    // and never the canvas.
    XCTAssertEqual(written.texts, ["Zdanie A z moją poprawką."])
    XCTAssertNil(state.recoveryFailure)
  }

  /// A failed clipboard write must keep the EXACT retained item and expose the
  /// failure. The item is the only copy of an unsaved edit, so consuming it on
  /// an unchecked return value would be the silent loss this owner exists to
  /// prevent — reintroduced one line below the guard that prevents it.
  /// Both outcomes are driven through the real production action, and neither
  /// touches the user's real clipboard.
  func testFailedRecoveryKeepsTheExactItemAndExposesTheFailure() async {
    let state = OverlayState()
    let attempts = RecoveryWriteRecorder(succeeds: false)
    state.recoveryClipboardWriter = attempts.writer

    projectText("Zdanie A.", to: state, terminal: true, sessionId: "take-A")
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Zdanie A z moją poprawką.")
    state.endTranscriptEdit()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    let retainedBefore = state.pendingSupersededTake
    XCTAssertNotNil(retainedBefore)

    state.relayIntent(.recoverSuperseded)
    await state.recoveryCopyTask?.value

    XCTAssertEqual(attempts.texts, ["Zdanie A z moją poprawką."], "the real write was attempted")
    XCTAssertEqual(
      state.pendingSupersededTake, retainedBefore,
      "a failed write keeps the exact retained item, identity and draft included")
    XCTAssertEqual(state.supersededTakes.count, 1)
    XCTAssertEqual(state.unacknowledgedSupersededEditCount, 1)
    XCTAssertNotNil(state.recoveryFailure, "the failure is user-visible, not swallowed")
    XCTAssertEqual(state.toast, "recover failed — kept")
    XCTAssertTrue(
      OverlayIntentRail.projectedIntents(for: state).contains(.recoverSuperseded),
      "recovery stays reachable so the user can try again")
    XCTAssertEqual(state.canvasText, "", "a failed recovery leaves the live capture alone")
    XCTAssertTrue(state.audioReady)

    // The retry consumes exactly the one selected item and clears the failure.
    attempts.succeeds = true
    state.relayIntent(.recoverSuperseded)
    await state.recoveryCopyTask?.value

    XCTAssertEqual(attempts.texts.count, 2)
    XCTAssertNil(state.recoveryFailure)
    XCTAssertFalse(state.hasRecoverableSupersededWork)
    XCTAssertEqual(state.canvasText, "")
    XCTAssertTrue(state.audioReady, "the current capture was never the recovery's business")
  }

  /// An explicit discard also clears a standing failure: the decision the
  /// failure was asking for has been made, the other way.
  func testDiscardClearsAStandingRecoveryFailure() async {
    let state = OverlayState()
    state.recoveryClipboardWriter = { _ in false }

    projectText("Zdanie A.", to: state, terminal: true, sessionId: "take-A")
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Zdanie A poprawione.")
    state.endTranscriptEdit()
    state.handleRecordingPreparing()

    state.relayIntent(.recoverSuperseded)
    await state.recoveryCopyTask?.value
    XCTAssertNotNil(state.recoveryFailure)
    XCTAssertEqual(state.unacknowledgedSupersededEditCount, 1)

    state.relayIntent(.discardSuperseded)
    XCTAssertNil(state.recoveryFailure)
    XCTAssertFalse(state.hasRecoverableSupersededWork)
  }

  /// Discard is the only path that drops retained work.
  func testDiscardIsTheOnlyPathThatDropsRetainedWork() {
    let state = OverlayState()

    projectText("Zdanie A.", to: state, terminal: true, sessionId: "take-A")
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Zdanie A poprawione.")
    state.endTranscriptEdit()
    state.handleRecordingPreparing()
    XCTAssertEqual(state.unacknowledgedSupersededEditCount, 1)

    // Neither a further capture nor a stale watchdog may consume the decision.
    state.handleRecordingStarted()
    state.fireWarmupWatchdogForTests(generation: state.captureGeneration)
    state.finishControllerRecording()
    state.handleRecordingPreparing()
    XCTAssertEqual(
      state.unacknowledgedSupersededEditCount, 1, "only the user resolves retained work")

    state.relayIntent(.discardSuperseded)
    XCTAssertFalse(state.hasRecoverableSupersededWork)
    XCTAssertEqual(state.unacknowledgedSupersededEditCount, 0)
  }

  // MARK: Acceptance 5 — duplicate preparing/started is idempotent

  func testDuplicatePreparingAndStartedKeepAdmittedTextAndClock() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })

    state.handleRecordingPreparing()
    let generation = state.captureGeneration
    state.handleRecordingStarted()
    clock.now += 7
    projectSessionText("już przyjęte słowa", sessionId: "open-take", sequence: 1, to: state)
    XCTAssertEqual(state.formattedText, "już przyjęte słowa")
    XCTAssertEqual(state.elapsedCaptureSeconds(), 7)

    // The controller can repeat either beat for an OPEN capture.
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    state.handleRecordingPreparing()

    XCTAssertEqual(state.captureGeneration, generation, "one open capture, one generation")
    XCTAssertEqual(
      state.formattedText, "już przyjęte słowa", "a duplicate beat cannot erase admitted text")
    XCTAssertEqual(state.canvasText, "już przyjęte słowa")
    XCTAssertEqual(state.elapsedCaptureSeconds(), 7, "the session clock is not restarted")
    XCTAssertTrue(state.supersededTakes.isEmpty)
    XCTAssertEqual(state.latestTranscriptProjection?.sessionId, "open-take")
    // The live audio state itself must survive the duplicate beats, because it
    // is what the warmup watchdog reads. See the dedicated watchdog falsifier.
    XCTAssertTrue(state.audioReady, "a duplicate beat cannot un-confirm the recorder")
    XCTAssertFalse(state.warmingUp, "a live take is not back in warmup")
  }

  /// The counterexample the previous cut's idempotence test never drove:
  /// preparing -> started -> admitted text -> repeated preparing -> the CURRENT
  /// generation's warmup watchdog. The generation fence cannot catch this —
  /// nothing about the capture changed — so the duplicate beat itself must not
  /// put a proven take back into warmup.
  func testDuplicatePreparingCannotArmAWatchdogThatAbortsTheLiveCapture() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    var stoppedCount = 0
    var closeCount = 0
    state.onRecordingStopped = { stoppedCount += 1 }
    state.onClose = { closeCount += 1 }

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    clock.now += 5
    projectSessionText("słowa w toku", sessionId: "live-take", sequence: 1, to: state)
    XCTAssertTrue(state.audioReady)
    XCTAssertFalse(state.warmingUp)
    let generation = state.captureGeneration

    state.handleRecordingPreparing()

    XCTAssertFalse(state.warmingUp, "a duplicate beat cannot put a live take back into warmup")
    XCTAssertTrue(state.audioReady, "the recorder is still confirmed")
    XCTAssertEqual(state.captureGeneration, generation, "one open capture, one generation")

    // Fire the watchdog for the capture that is genuinely open — the exact wake
    // that used to abort it four seconds after a duplicate preparing.
    state.fireWarmupWatchdogForTests(generation: state.captureGeneration)

    XCTAssertEqual(
      state.formattedText, "słowa w toku", "the watchdog aborted a live capture")
    XCTAssertTrue(state.audioReady)
    XCTAssertFalse(state.terminal)
    XCTAssertEqual(state.elapsedCaptureSeconds(), 5, "the capture clock was not frozen")
    XCTAssertEqual(stoppedCount, 0, "no release was owed")
    XCTAssertEqual(closeCount, 0, "the overlay stayed open")
  }

  /// The paired positive: a genuine first warmup that never gets audio still
  /// dismisses itself, and a duplicated INITIAL preparing keeps that recovery.
  func testFirstWarmupTimeoutStillRecoversAcrossADuplicateInitialPreparing() {
    let state = OverlayState()
    var stoppedCount = 0
    state.onRecordingStopped = { stoppedCount += 1 }

    state.handleRecordingPreparing()
    XCTAssertTrue(state.warmingUp)
    // Repeated before any audio proved life: still un-proven, still armed.
    state.handleRecordingPreparing()
    XCTAssertTrue(state.warmingUp)
    XCTAssertFalse(state.audioReady)

    state.fireWarmupWatchdogForTests(generation: state.captureGeneration)

    XCTAssertFalse(state.warmingUp, "an orphaned starting overlay must still dismiss itself")
    XCTAssertEqual(stoppedCount, 1, "the stalled warmup still releases the capture")
  }

  // MARK: Acceptance 3 — stale async work cannot close or repaint a successor

  func testAutoHideWakeArmedByAnEarlierTakeCannotCloseTheSuccessor() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    var closes = 0
    state.onClose = { closes += 1 }

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectSessionText("pierwszy take", sessionId: "take-1", sequence: 1, to: state, terminal: true)
    let staleGeneration = state.captureGeneration

    // Take 2 opens before the first take's five-second wake resumes.
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectSessionText("drugi take", sessionId: "take-2", sequence: 1, to: state)
    clock.now += OverlayState.autoHideDelaySeconds + 1

    state.fireAutoHideForTests(generation: staleGeneration)
    XCTAssertEqual(closes, 0, "take 1's countdown has no authority over take 2")
    XCTAssertEqual(state.formattedText, "drugi take")

    // The successor's own terminal countdown still closes its own overlay.
    projectSessionText(
      "drugi take zamknięty", sessionId: "take-2", sequence: 2, to: state, terminal: true)
    clock.now += OverlayState.autoHideDelaySeconds + 1
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closes, 1)
  }

  func testWarmupWatchdogArmedByAnEarlierTakeCannotDismissTheSuccessor() {
    let state = OverlayState()
    var closes = 0
    state.onClose = { closes += 1 }

    state.handleRecordingPreparing()
    let staleGeneration = state.captureGeneration
    state.finishControllerRecording()
    state.handleRecordingPreparing()

    XCTAssertTrue(state.warmingUp, "the successor is still in its own warmup window")
    state.fireWarmupWatchdogForTests(generation: staleGeneration)
    XCTAssertEqual(closes, 0, "a stale orphan-dismiss cannot abort a live capture")
    XCTAssertTrue(state.warmingUp)

    state.fireWarmupWatchdogForTests(generation: state.captureGeneration)
    XCTAssertEqual(closes, 1, "the successor's own watchdog still recovers a stuck start")
  }

  func testLateTerminalOfASupersededTakeCannotRepaintOrFinalizeTheSuccessor() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    var closes = 0
    state.onClose = { closes += 1 }
    var endedSessions: [String] = []
    state.onCaptureEnded = { endedSessions.append($0) }

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectSessionText("stary take", sessionId: "old", sequence: 1, to: state)

    state.finishControllerRecording()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectSessionText("nowy take", sessionId: "new", sequence: 1, to: state)

    // The predecessor's terminal seal finally arrives.
    projectSessionText(
      "stary take domknięty", sessionId: "old", sequence: 2, to: state,
      terminal: true)

    XCTAssertEqual(state.formattedText, "nowy take", "a retired seal cannot repaint")
    XCTAssertEqual(state.mode, .listening, "nor change the successor's chrome")
    XCTAssertFalse(state.terminal, "nor finalize it")
    XCTAssertEqual(
      endedSessions, ["old"],
      "the retired take still completes its own addressed capture release")

    clock.now += OverlayState.autoHideDelaySeconds + 1
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closes, 0, "a retired terminal never armed a countdown for this capture")
  }

  // MARK: Acceptance 2 and 4 — visibility follows the capture route

  /// The lifecycle hooks are replaced with the panel calls they perform in
  /// production. `OverlayController`'s own hooks reach `AppModel.shared`, which
  /// would build the real chat/license stack inside a unit test.
  private func makeRoutedController(
    state: OverlayState,
    overlayEnabled: Bool,
    assistive: Bool,
    panel: NSPanel,
    frontCount: @escaping () -> Void,
    outCount: @escaping () -> Void
  ) -> OverlayController {
    let controller = OverlayController(
      state: state,
      engine: nil,
      overlayEnabledProvider: { overlayEnabled },
      assistiveStatusProvider: { assistive },
      panelFactory: { _, _ in panel },
      orderPanelFront: { panel in
        BackgroundTestWindow.present(panel)
        frontCount()
      },
      orderPanelOut: { panel in
        panel.orderOut(nil)
        outCount()
      }
    )
    state.onRecordingPreparing = { [unowned controller] in controller.showForRecording() }
    state.onRecordingStarted = { [unowned controller] in controller.showForRecording() }
    state.onRecordingStopped = { [unowned controller] in controller.markStopped() }
    return controller
  }

  func testPinnedCloseHidesPanelAndNextDictationShowsItWithoutUnpinning() {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    let panel = NSPanel()
    var shows = 0
    var hides = 0
    let controller = makeRoutedController(
      state: state, overlayEnabled: true, assistive: false, panel: panel,
      frontCount: { shows += 1 }, outCount: { hides += 1 })
    // The controller's init attaches its own (nil) engine and re-reads the pin,
    // as AppModel does with the real engine; pin only after that attach.
    state.engine = engine
    state.setKeepVisibleBetweenTakes(true)
    // Close reaches the panel through the controller's own intent wiring.

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    XCTAssertTrue(panel.isVisible)
    state.relayIntent(.close)
    XCTAssertFalse(panel.isVisible)
    XCTAssertTrue(state.keepVisibleBetweenTakes)
    state.handleRecordingPreparing()
    XCTAssertTrue(panel.isVisible)
    XCTAssertGreaterThanOrEqual(shows, 2)
    XCTAssertGreaterThanOrEqual(hides, 1)
    XCTAssertEqual(engine.pinWrites, [true])
    panel.orderOut(nil)
    withExtendedLifetime(controller) {}
  }

  // MARK: The "Transcription Overlay" preference closes what is on screen

  /// A controller whose preference can change mid-test, as the tray toggle and
  /// the Settings preview preset change it in production.
  private func makePreferenceController(
    state: OverlayState,
    overlayEnabled: @escaping () -> Bool,
    panel: NSPanel,
    frontCount: @escaping () -> Void,
    outCount: @escaping () -> Void
  ) -> OverlayController {
    OverlayController(
      state: state,
      engine: nil,
      overlayEnabledProvider: overlayEnabled,
      assistiveStatusProvider: { false },
      panelFactory: { _, _ in panel },
      orderPanelFront: { _ in frontCount() },
      orderPanelOut: { _ in outCount() }
    )
  }

  func testTurningThePreferenceOffClosesTheOverlayAlreadyOnScreen() {
    var overlayEnabled = true
    var fronts = 0
    var outs = 0
    let controller = makePreferenceController(
      state: OverlayState(), overlayEnabled: { overlayEnabled }, panel: NSPanel(),
      frontCount: { fronts += 1 }, outCount: { outs += 1 })

    controller.showForRecording()
    XCTAssertEqual(fronts, 1)

    controller.overlayPreferenceChanged()
    XCTAssertEqual(outs, 0, "a write that left the preference on closes nothing")

    overlayEnabled = false
    controller.overlayPreferenceChanged()
    XCTAssertEqual(outs, 1, "off takes effect now, not at the next take")
    XCTAssertEqual(fronts, 1)
  }

  func testTurningThePreferenceOffBeforeAnyOverlayExistsBuildsNoPanel() {
    var factoryCount = 0
    var outs = 0
    let controller = OverlayController(
      state: OverlayState(),
      engine: nil,
      overlayEnabledProvider: { false },
      assistiveStatusProvider: { false },
      panelFactory: { _, _ in
        factoryCount += 1
        return NSPanel()
      },
      orderPanelFront: { _ in },
      orderPanelOut: { _ in outs += 1 }
    )

    controller.overlayPreferenceChanged()
    XCTAssertEqual(factoryCount, 0)
    XCTAssertEqual(outs, 0)
  }

  func testTurningThePreferenceOffYieldsToAnOpenChannel() {
    var overlayEnabled = true
    var outs = 0
    let state = OverlayState()
    let controller = makePreferenceController(
      state: state, overlayEnabled: { overlayEnabled }, panel: NSPanel(),
      frontCount: {}, outCount: { outs += 1 })
    controller.showForRecording()
    state.applyChannelDelivery([
      OverlayChannelDelivery(
        channel: "1", agent: "james", deliveryID: nil, stage: nil, isOpen: true)
    ])

    overlayEnabled = false
    controller.overlayPreferenceChanged()
    XCTAssertEqual(outs, 0, "a channel's live microphone stays on screen")

    state.applyChannelDelivery([])
    controller.overlayPreferenceChanged()
    XCTAssertEqual(outs, 1)
  }

  func testStatusCardShownWithThePreferenceOffLeavesOnTheCountdownDespiteThePin() throws {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now })
    var fronts = 0
    var outs = 0
    var preferenceReads = 0
    let controller = makePreferenceController(
      state: state,
      overlayEnabled: {
        preferenceReads += 1
        return false
      }, panel: NSPanel(),
      frontCount: { fronts += 1 }, outCount: { outs += 1 })
    // Pin only after the controller's own attach, as in the pinned-close test.
    state.engine = engine
    state.setKeepVisibleBetweenTakes(true)
    XCTAssertEqual(preferenceReads, 0, "building the controller reads no settings")

    state.applyPresentationStatus(refusalStatus())
    XCTAssertEqual(fronts, 1, "the card is product feedback even with the preference off")
    XCTAssertEqual(
      try XCTUnwrap(state.autoHideDeadline), clock.now + OverlayState.autoHideDelaySeconds,
      "the pin keeps the transcript overlay, and there is none with the preference off")

    state.setPointerHovering(true)
    state.setPointerHovering(false)
    clock.now += OverlayState.autoHideDelaySeconds + 1
    state.fireAutoHideNowForTests()
    XCTAssertEqual(outs, 1)
    XCTAssertTrue(state.keepVisibleBetweenTakes, "the pin itself is not rewritten")
    XCTAssertEqual(
      preferenceReads, 1,
      "one read when the card appears; hover-out and the countdown reuse that value")
    withExtendedLifetime(controller) {}
  }

  func testTurningThePreferenceOffKeepsATakeUnderReviewUntilTheDraftIsResolved() throws {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now })
    var overlayEnabled = true
    var outs = 0
    let controller = makePreferenceController(
      state: state, overlayEnabled: { overlayEnabled }, panel: NSPanel(),
      frontCount: {}, outCount: { outs += 1 })
    state.engine = engine
    state.setKeepVisibleBetweenTakes(true)
    controller.showForRecording()
    projectText("Ledger text", to: state, terminal: true, reducerRevision: 3)
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Draft the user has not committed")
    state.endTranscriptEdit()
    XCTAssertTrue(state.isRevisionDraftDirty)

    overlayEnabled = false
    controller.overlayPreferenceChanged()
    XCTAssertEqual(outs, 0, "an uncommitted draft is not closed out from under the user")

    state.discardRevisionDraft()
    XCTAssertEqual(
      try XCTUnwrap(state.autoHideDeadline), clock.now + OverlayState.autoHideDelaySeconds,
      "with the preference off the pin no longer holds the resolved take")
    clock.now += OverlayState.autoHideDelaySeconds + 1
    state.fireAutoHideNowForTests()
    XCTAssertEqual(outs, 1)
  }

  func testPinningWithThePreferenceOffKeepsTheStatusCardCountdown() throws {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now })
    state.engine = engine
    state.transcriptOverlayEnabled = false
    var closes = 0
    state.onClose = { closes += 1 }

    state.applyPresentationStatus(refusalStatus())
    state.setKeepVisibleBetweenTakes(true)
    XCTAssertEqual(
      try XCTUnwrap(state.autoHideDeadline), clock.now + OverlayState.autoHideDelaySeconds)

    clock.now += OverlayState.autoHideDelaySeconds + 1
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closes, 1)
  }

  func testPinStillHoldsAStatusCardWhileThePreferenceIsOn() {
    let clock = OverlayStateTestClock()
    let engine = OverlayStateTestEngine()
    let state = OverlayState(nowProvider: { clock.now })
    state.engine = engine
    state.transcriptOverlayEnabled = true
    state.setKeepVisibleBetweenTakes(true)
    var closes = 0
    state.onClose = { closes += 1 }

    state.applyPresentationStatus(refusalStatus())
    XCTAssertNil(state.autoHideDeadline)
    clock.now += OverlayState.autoHideDelaySeconds + 1
    state.fireAutoHideNowForTests(armedDeadline: 0)
    XCTAssertEqual(closes, 0)
  }

  // MARK: Pin release — Unpin lets a resting overlay go, never at the click

  func testUnpinUnderThePointerWaitsForExitThenGivesTheFullGrace() throws {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock)
    state.engine = OverlayStateTestEngine()
    var closes = 0
    var releases = 0
    state.onClose = { closes += 1 }
    state.onPinReleased = { releases += 1 }
    state.setKeepVisibleBetweenTakes(true)
    XCTAssertNil(state.autoHideDeadline, "the pin holds the resting overlay")

    // The Unpin click itself puts the pointer on the header.
    state.setPointerHovering(true)
    clock.now = 50
    state.setKeepVisibleBetweenTakes(false)
    XCTAssertNil(state.autoHideDeadline, "Unpin must not dismiss the panel under its pointer")

    clock.now = 100
    state.fireAutoHideNowForTests(armedDeadline: 0)
    XCTAssertEqual(releases, 0, "an older wake cannot hide a hovered panel either")
    state.setPointerHovering(false)
    XCTAssertEqual(
      try XCTUnwrap(state.autoHideDeadline), 100 + OverlayState.pinReleaseDelaySeconds)
    clock.now = 100 + OverlayState.pinReleaseDelaySeconds - 0.1
    state.fireAutoHideNowForTests()
    XCTAssertEqual(releases, 0)
    clock.now = 100 + OverlayState.pinReleaseDelaySeconds
    state.fireAutoHideNowForTests()
    XCTAssertEqual(releases, 1, "the full grace starts only after pointer exit")
    XCTAssertEqual(closes, 0, "the release fades through its own seam, not the abrupt close")
    XCTAssertFalse(state.keepVisibleBetweenTakes)
  }

  func testPinAgainDuringTheGraceKeepsTheOverlay() {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock)
    state.engine = OverlayStateTestEngine()
    var closes = 0
    var releases = 0
    state.onClose = { closes += 1 }
    state.onPinReleased = { releases += 1 }
    state.setKeepVisibleBetweenTakes(true)

    clock.now = 10
    state.setKeepVisibleBetweenTakes(false)
    clock.now = 11
    state.setKeepVisibleBetweenTakes(true)
    XCTAssertNil(state.autoHideDeadline)

    clock.now = 100
    state.fireAutoHideNowForTests(armedDeadline: 0)
    XCTAssertEqual(releases, 0)
    XCTAssertEqual(closes, 0)
  }

  func testNativeMenuHoldsUnpinnedPanelAndClosingItStartsTheFullGrace() throws {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock)
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 80),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let controller = makeRoutedController(
      state: state, overlayEnabled: true, assistive: false, panel: panel,
      frontCount: {}, outCount: {})
    let menu = NSMenu()
    defer {
      NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
      panel.orderOut(nil)
      withExtendedLifetime(controller) {}
    }
    controller.show()
    state.engine = OverlayStateTestEngine()
    state.setPresentationMode(.mini)
    var releases = 0
    state.onPinReleased = { releases += 1 }
    state.setKeepVisibleBetweenTakes(true)
    state.setPointerHovering(true)
    clock.now = 50
    state.setKeepVisibleBetweenTakes(false)
    NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
    state.setPointerHovering(false)
    XCTAssertNil(state.autoHideDeadline, "the menu remains an interaction outside the panel")
    clock.now = 100
    state.fireAutoHideNowForTests(armedDeadline: 0)
    XCTAssertEqual(releases, 0, "a native menu protects the window from an older deadline")
    NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
    XCTAssertEqual(
      try XCTUnwrap(state.autoHideDeadline), clock.now + OverlayState.pinReleaseDelaySeconds)
    clock.now += OverlayState.pinReleaseDelaySeconds - 0.1
    state.fireAutoHideNowForTests()
    XCTAssertEqual(releases, 0)
    clock.now += 0.1
    state.fireAutoHideNowForTests()
    XCTAssertEqual(releases, 1)
  }

  func testPointerEntryPausesTheReleaseAndLeavingGivesAFreshGrace() throws {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock)
    state.engine = OverlayStateTestEngine()
    var releases = 0
    state.onPinReleased = { releases += 1 }
    state.setKeepVisibleBetweenTakes(true)

    clock.now = 10
    state.setKeepVisibleBetweenTakes(false)
    clock.now = 12
    state.setPointerHovering(true)
    XCTAssertNil(state.autoHideDeadline, "a pointer coming back pauses the release")
    clock.now = 100
    state.fireAutoHideNowForTests()
    XCTAssertEqual(releases, 0)

    state.setPointerHovering(false)
    XCTAssertEqual(
      try XCTUnwrap(state.autoHideDeadline), 100 + OverlayState.pinReleaseDelaySeconds,
      "leaving restarts the release's own grace, not the five-second countdown")
    clock.now = 100 + OverlayState.pinReleaseDelaySeconds
    state.fireAutoHideNowForTests()
    XCTAssertEqual(releases, 1)
  }

  func testAnUncommittedDraftHoldsTheReleaseUntilItIsResolved() throws {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock)
    state.engine = OverlayStateTestEngine()
    var releases = 0
    state.onPinReleased = { releases += 1 }
    state.setKeepVisibleBetweenTakes(true)
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Draft the user has not committed")
    state.endTranscriptEdit()
    XCTAssertTrue(state.isRevisionDraftDirty)

    clock.now = 10
    state.setKeepVisibleBetweenTakes(false)
    XCTAssertNil(state.autoHideDeadline, "a take under review is never released under the user")

    clock.now = 20
    state.discardRevisionDraft()
    XCTAssertEqual(
      try XCTUnwrap(state.autoHideDeadline), 20 + OverlayState.pinReleaseDelaySeconds)
    clock.now = 20 + OverlayState.pinReleaseDelaySeconds
    state.fireAutoHideNowForTests()
    XCTAssertEqual(releases, 1)
  }

  func testANewTakeEndsTheReleaseArmedForItsPredecessor() throws {
    let clock = OverlayStateTestClock()
    let state = makeFinalizedState(clock: clock)
    state.engine = OverlayStateTestEngine()
    var closes = 0
    var releases = 0
    state.onClose = { closes += 1 }
    state.onPinReleased = { releases += 1 }
    state.setKeepVisibleBetweenTakes(true)
    clock.now = 10
    state.setKeepVisibleBetweenTakes(false)
    // Without a settings engine the successor opens in its current form, so
    // its hide does not wait for an automatic expansion's return.
    state.engine = nil

    clock.now = 11
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("second take", to: state, terminal: true, sessionId: "pin-release-successor")
    state.finishControllerRecording()
    XCTAssertEqual(
      try XCTUnwrap(state.autoHideDeadline), 11 + OverlayState.autoHideDelaySeconds,
      "the successor's terminal gets the ordinary countdown")
    clock.now = 11 + OverlayState.autoHideDelaySeconds
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closes, 1)
    XCTAssertEqual(releases, 0)
  }

  func testPinReleaseFadesTheRestingPanelAndAPinBeforeTheFadeEndsKeepsIt() throws {
    let state = OverlayState()
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 80),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    var outs = 0
    var durations: [TimeInterval] = []
    var pendingFade: (@MainActor @Sendable () -> Void)?
    let controller = OverlayController(
      state: state, engine: nil,
      overlayEnabledProvider: { true }, assistiveStatusProvider: { false },
      panelFactory: { _, _ in panel },
      orderPanelFront: { BackgroundTestWindow.present($0) },
      orderPanelOut: { shown in
        shown.orderOut(nil)
        outs += 1
      },
      runFade: { faded, duration, completed in
        durations.append(duration)
        faded.alphaValue = 0
        pendingFade = completed
      })
    defer { panel.orderOut(nil) }
    // The controller's init attaches its own (nil) engine; pin afterwards.
    state.engine = OverlayStateTestEngine()
    controller.show()
    XCTAssertTrue(panel.isVisible)
    state.setKeepVisibleBetweenTakes(true)
    state.setKeepVisibleBetweenTakes(false)

    // The controller wired the release seam the deadline calls.
    let release = try XCTUnwrap(state.onPinReleased)
    release()
    XCTAssertEqual(durations, [OverlayController.pinReleaseFadeSeconds])
    state.setKeepVisibleBetweenTakes(true)
    try XCTUnwrap(pendingFade)()
    XCTAssertEqual(outs, 0, "a Pin before the fade completes keeps the panel")
    XCTAssertTrue(panel.isVisible)
    XCTAssertEqual(panel.alphaValue, 1)

    state.setKeepVisibleBetweenTakes(false)
    release()
    state.setPointerHovering(true)
    try XCTUnwrap(pendingFade)()
    XCTAssertEqual(outs, 0, "returning during the fade keeps the panel")
    XCTAssertTrue(panel.isVisible)
    XCTAssertEqual(panel.alphaValue, 1)

    state.setPointerHovering(false)
    release()
    try XCTUnwrap(pendingFade)()
    XCTAssertEqual(outs, 1)
    XCTAssertFalse(panel.isVisible)
    XCTAssertEqual(panel.alphaValue, 1, "a reused panel is never left invisible")
    withExtendedLifetime(controller) {}
  }

  func testEnabledDictationStaysVisibleThroughCaptureAndSilence() {
    var fronts = 0
    var outs = 0
    let state = OverlayState()
    let panel = NSPanel()
    let controller = makeRoutedController(
      state: state, overlayEnabled: true, assistive: false, panel: panel,
      frontCount: { fronts += 1 }, outCount: { outs += 1 })

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    XCTAssertGreaterThan(fronts, 0)
    XCTAssertEqual(outs, 0)

    // Silence: no VAD, no measured level, no projection — and a non-assistive
    // tray tick arriving mid-capture. None of these is a hide decision.
    state.applyVad(false)
    // `AudioLevelMeter.push` takes LINEAR rms and rejects negatives, so a quiet
    // room is a tiny positive block, not a dBFS number. It measures silence.
    state.applyAudioLevel(0.0002)
    controller.handleIndicatorModeChange(.hold)
    controller.handleIndicatorModeChange(.toggle)
    controller.handleIndicatorModeChange(.processing)
    controller.showForRecording()

    XCTAssertEqual(outs, 0, "an enabled Dictation overlay survives measured silence")
    XCTAssertFalse(state.vadActive)
    XCTAssertTrue(state.hasMeasuredAudioLevel, "the mic is alive and reporting")
    XCTAssertEqual(state.levelMeter.gain, 0, "what it reports is silence")
    XCTAssertNotEqual(state.indicatorMode, .assistive)
    withExtendedLifetime(controller) {}
  }

  func testExplicitOffRunsHeadlessWhileAnAgentTakeShowsWithoutStealingFocus() {
    var offFronts = 0
    let offState = OverlayState()
    let offPanel = NSPanel()
    let offController = makeRoutedController(
      state: offState, overlayEnabled: false, assistive: false, panel: offPanel,
      frontCount: { offFronts += 1 }, outCount: {})
    offState.handleRecordingPreparing()
    offState.handleRecordingStarted()
    XCTAssertEqual(offFronts, 0, "explicit overlay-off runs headless")
    XCTAssertFalse(offPanel.isVisible)

    var agentFronts = 0
    let agentState = OverlayState()
    let agentPanel = NSPanel()
    let agentController = makeRoutedController(
      state: agentState, overlayEnabled: true, assistive: true, panel: agentPanel,
      frontCount: { agentFronts += 1 }, outCount: {})
    agentState.handleRecordingPreparing()
    agentState.handleRecordingStarted()
    XCTAssertGreaterThan(
      agentFronts, 0, "an Agent take shows its words and the send countdown on the panel")
    XCTAssertEqual(agentState.indicatorMode, .assistive)

    // The visible Dictation route never takes key or main away from the user.
    var visibleFronts = 0
    let visibleState = OverlayState()
    let realPanel = DictationOverlayWindow.make(
      state: visibleState,
      textScale: TextScaleController(key: "OverlayStateTests.route.textScale")
    )
    let visibleController = makeRoutedController(
      state: visibleState, overlayEnabled: true, assistive: false, panel: realPanel,
      frontCount: { visibleFronts += 1 }, outCount: {})
    visibleState.handleRecordingPreparing()
    XCTAssertGreaterThan(visibleFronts, 0)
    XCTAssertTrue(realPanel.isVisible)
    XCTAssertFalse(realPanel.isKeyWindow, "showing the overlay is not a focus grab")
    XCTAssertFalse(realPanel.isMainWindow)
    realPanel.orderOut(nil)
    withExtendedLifetime([offController, agentController, visibleController]) {}
  }

  // MARK: Refusal visibility (rc-w2-refusal-visibility) — UNRUN under W2

  func testRefusedCoverageNeverArmsAutoHideAfterProjectionOrInteraction() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    var closes = 0
    var successes = 0
    state.onClose = { closes += 1 }
    state.onSuccessfulDictation = { successes += 1 }
    let words = "Zażółć — bez pieczęci.\nPowtórz. Powtórz."

    projectText(
      words, to: state, phase: "coverage_refused", canInsert: true, canCopy: true,
      canRetranscribe: true, terminal: true)
    XCTAssertNil(state.autoHideDeadline, "refusal must not arm a countdown")

    state.setPointerHovering(true)
    state.setPointerHovering(false)
    state.userDraggedOverlay()
    state.userResizedOverlay()
    XCTAssertNil(state.autoHideDeadline, "interaction must not rearm refused recovery")
    clock.now += OverlayState.autoHideDelaySeconds * 3
    state.fireAutoHideNowForTests()

    XCTAssertEqual(closes, 0)
    XCTAssertEqual(successes, 0)
    XCTAssertEqual(state.mode, .coverageRefused)
    XCTAssertEqual(Array(state.canvasText.utf8), Array(words.utf8))
    XCTAssertNotNil(state.coverageRefusalNotice)
    XCTAssertEqual(
      OverlayIntentRail.projectedIntents(for: state),
      [.insertPaste, .copy, .retranscribe, .sendToAgent, .close])
  }

  func testWakeArmedBeforeRefusalCannotCloseRecoveryAtItsDeadline() throws {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    var closes = 0
    state.onClose = { closes += 1 }
    projectText("earlier verdict", to: state, terminal: true, lifecycleTerminal: false)
    let generation = state.captureGeneration
    let armedDeadline = try XCTUnwrap(state.autoHideDeadline)

    clock.now += 1
    projectText("kept words", to: state, phase: "coverage_refused", terminal: true)
    XCTAssertEqual(state.captureGeneration, generation)
    XCTAssertNil(state.autoHideDeadline, "refusal cancels the earlier countdown")

    // Restore the saved deadline only at the existing test seam. Without the
    // execution guard this closes the panel, even if scheduling is protected.
    clock.now = armedDeadline
    state.fireAutoHideNowForTests(armedDeadline: armedDeadline)
    XCTAssertEqual(closes, 0)
    XCTAssertNil(state.autoHideDeadline)
    XCTAssertEqual(state.activeText, "kept words")
    XCTAssertNotNil(state.coverageRefusalNotice)
  }

  func testEarlyWakeArmedBeforeRefusalCannotLeaveARecoveryDeadline() throws {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    var closes = 0
    state.onClose = { closes += 1 }
    projectText("earlier verdict", to: state, terminal: true, lifecycleTerminal: false)
    let armedDeadline = try XCTUnwrap(state.autoHideDeadline)
    projectText("kept words", to: state, phase: "coverage_refused", terminal: true)

    clock.now = armedDeadline - 1
    state.fireAutoHideNowForTests(armedDeadline: armedDeadline)
    XCTAssertNil(state.autoHideDeadline, "an early refused wake must retire its deadline")
    clock.now = armedDeadline + 1
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closes, 0)
  }

  func testExplicitCloseStillDismissesRefusedRecoveryWithoutDiscardingWords() {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    var closes = 0
    state.onClose = { closes += 1 }
    state.onCloseIntent = { closes += 1 }
    state.onComposerTranscript = { text, _ in .retained(text) }
    projectText(
      "recover these words", to: state, phase: "coverage_refused", canCopy: true,
      terminal: true, delivery: .composerPending, sessionId: "explicit-close-refused")

    XCTAssertTrue(OverlayIntentRail.projectedIntents(for: state).contains(.close))
    state.relayIntent(.close)

    XCTAssertEqual(closes, 1, "the human Close intent must reach the actual close callback")
    XCTAssertEqual(state.mode, .coverageRefused)
    XCTAssertEqual(state.activeText, "recover these words")
    XCTAssertEqual(state.retainedComposerDelivery, "recover these words")
    XCTAssertNil(state.autoHideDeadline)
    clock.now += OverlayState.autoHideDelaySeconds * 2
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closes, 1)
  }

  func testRefusalSuccessorKeepsItsOwnSuccessfulCountdownDespitePredecessorWake() throws {
    let clock = OverlayStateTestClock()
    let state = OverlayState(nowProvider: { clock.now })
    var closes = 0
    state.onClose = { closes += 1 }
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("earlier verdict", to: state, terminal: true, sessionId: "predecessor")
    let staleGeneration = state.captureGeneration
    XCTAssertNotNil(state.autoHideDeadline)
    projectText(
      "refused predecessor", to: state, phase: "coverage_refused", terminal: true,
      sessionId: "predecessor")

    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText("successor live", to: state, sessionId: "successor")
    XCTAssertGreaterThan(state.captureGeneration, staleGeneration)
    state.fireAutoHideForTests(generation: staleGeneration)
    XCTAssertEqual(closes, 0)
    XCTAssertEqual(state.activeText, "successor live")
    XCTAssertNil(state.coverageRefusalNotice)

    projectText("successor complete", to: state, terminal: true, sessionId: "successor")
    let successorDeadline = try XCTUnwrap(state.autoHideDeadline)
    clock.now = successorDeadline - 0.1
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closes, 0, "ordinary success still waits the full interval")
    clock.now = successorDeadline
    state.fireAutoHideForTests(generation: staleGeneration)
    XCTAssertEqual(closes, 0, "even an expired successor deadline is not the predecessor's")
    XCTAssertEqual(state.autoHideDeadline, successorDeadline)
    state.fireAutoHideNowForTests()
    XCTAssertEqual(closes, 1, "the successor's successful countdown still works")
    XCTAssertEqual(state.mode, .formatted)
    XCTAssertEqual(state.activeText, "successor complete")
  }

  // MARK: Refusal recovery (rc-w2-refusal-ui) — UNRUN under W2

  /// The gap this cut closes, stated as its falsifier. Before the enum case
  /// existed, `OverlayMode(rawValue:) ?? mode` kept the PREVIOUS phase, so a
  /// refused take finished its life painted as `finalizing` — a spinner over a
  /// settled document. The assertion on `formattedText` is the other half: a
  /// new terminal phase may not cost the user a single byte.
  func testRefusedCoverageIsItsOwnTerminalPhaseAndKeepsEveryWord() {
    let state = OverlayState()
    projectText("mowa w toku", to: state, phase: "finalizing")
    XCTAssertEqual(state.mode, .finalizing)

    let refused = "Zażółć gęślą jaźń — słowa bez pieczęci."
    projectText(refused, to: state, phase: "coverage_refused", canCopy: true, terminal: true)

    XCTAssertEqual(state.mode, .coverageRefused)
    XCTAssertEqual(state.statusText, "unverified coverage")
    XCTAssertEqual(Array(state.activeText.utf8), Array(refused.utf8))
    XCTAssertEqual(state.canvasText, refused)
    XCTAssertTrue(state.terminal)
    XCTAssertFalse(state.statusRippling)
  }

  /// Positive and negative in one place: the explanation is present and
  /// persistent, and the seal-success callback does not fire. Agent auto-send
  /// has its separate lifecycle and untouched-text gate.
  func testRefusedCoverageExplainsItselfWithoutMintingSuccess() {
    let state = OverlayState()
    var successes = 0
    state.onSuccessfulDictation = { successes += 1 }

    projectText("usable words", to: state, phase: "coverage_refused", canCopy: true, terminal: true)

    XCTAssertEqual(state.coverageRefusalNotice, OverlayWarningCopy.sealRefused(nil).sentence)
    XCTAssertEqual(
      state.footerWarning?.owner, .coverage, "a refused seal reports an observation, not a culprit")
    XCTAssertEqual(successes, 0, "a refused seal fired the success callback")
    XCTAssertNil(state.errorMessage, "refusal is not an error message")
    XCTAssertTrue(state.isTranscriptEditable, "review is possible even when a seal was refused")
    XCTAssertTrue(state.blocksAssistiveOverlayHide)

    // The same document arriving as a real seal clears the notice, because the
    // notice mirrors the producer rather than latching on the first refusal.
    projectText(
      "usable words", to: state, phase: "formatted", canCopy: true, terminal: true,
      reducerAction: "apply_manual_edit", manualEditReceipt: "formatter-refusal-followup")
    XCTAssertNil(state.coverageRefusalNotice)
    XCTAssertEqual(state.mode, .formatted)
  }

  /// A refused take must survive the Assistive tray tick that calls `hide()`.
  /// Every other terminal outcome already did; the refusal is the one whose
  /// only recovery handle lives on this panel.
  func testAssistiveTickCannotTakeTheRecoveryPanelAway() {
    let state = OverlayState()
    XCTAssertFalse(state.blocksAssistiveOverlayHide, "an idle overlay yields normally")
    projectText("live", to: state, phase: "listening")
    XCTAssertFalse(state.blocksAssistiveOverlayHide, "a live capture is not post-take review")

    projectText("refused", to: state, phase: "coverage_refused", canCopy: true, terminal: true)
    XCTAssertTrue(state.blocksAssistiveOverlayHide)
  }

  /// The next capture owns its own chrome and nothing else. It clears the
  /// predecessor's notice — otherwise the panel describes the wrong take — and
  /// it must NOT clear the predecessor's retained work, which is keyed by that
  /// take's own identity and is the only copy the user has left.
  func testNextCaptureClearsTheNoticeAndKeepsThePredecessorsRetainedWork() {
    let state = OverlayState()
    state.onComposerTranscript = { text, _ in .retained(text) }

    projectText(
      "words with nowhere to go", to: state, phase: "coverage_refused", canCopy: true,
      terminal: true, delivery: .composerPending, sessionId: "refused-A",
      reducerAction: "session_ended")

    XCTAssertEqual(state.retainedComposerDelivery, "words with nowhere to go")
    XCTAssertEqual(state.toast, "kept for recovery")
    XCTAssertNotNil(state.coverageRefusalNotice)

    state.handleRecordingPreparing()
    state.handleRecordingStarted()

    XCTAssertNil(state.coverageRefusalNotice, "the successor inherited a refusal it never had")
    XCTAssertNil(state.toast, "a persisting chip described the wrong take")
    XCTAssertEqual(
      state.retainedComposerDelivery, "words with nowhere to go",
      "the successor erased the predecessor's only remaining copy")
    XCTAssertEqual(state.mode, .listening)
  }

  /// A retained handover is standing state, not an event. The chip used to
  /// clear itself after `showFooterNotice`'s 2.6 s window, leaving words on
  /// screen with nothing saying their destination refused them.
  ///
  /// This test spends real time on purpose. There is no injected clock behind
  /// `showFooterNotice`, so the only honest falsifier is to outlive the window
  /// the transient path would have used — a shorter sleep would pass with or
  /// without the fix and prove nothing. The paired transient assertion is what
  /// makes the wait meaningful: it shows the window really does expire in this
  /// same test run.
  func testRetainedDeliveryNoticePersistsWhileOrdinaryChipsExpire() async {
    let transient = OverlayState()
    transient.showFooterNotice("copied")

    let state = OverlayState()
    state.onComposerTranscript = { text, _ in .retained(text) }
    projectText(
      "retained", to: state, phase: "coverage_refused", canCopy: true, terminal: true,
      delivery: .composerPending, sessionId: "refused-persist",
      reducerAction: "session_ended")
    XCTAssertEqual(state.toast, "kept for recovery")

    try? await Task.sleep(nanoseconds: 2_900_000_000)

    XCTAssertNil(
      transient.toast, "the ordinary toast window did not expire; the wait proves nothing")
    XCTAssertEqual(state.toast, "kept for recovery", "the recovery notice was scheduled away")
  }

  /// Empty typed refusal (`coverage_refused_empty`) reaches Swift as an Error
  /// phase with no text and no capability bits. Nothing may be invented for it.
  func testEmptyRefusalInventsNoTextAndNoRecovery() {
    let state = OverlayState()
    var deliveries: [String] = []
    state.onComposerTranscript = { text, _ in
      deliveries.append(text)
      return .admitted(threadID: UUID())
    }

    projectText(
      "", to: state, phase: "error", canCopy: false, terminal: true,
      delivery: .composerPending, sessionId: "refused-empty", reducerAction: "session_ended")

    XCTAssertEqual(state.mode, .error)
    XCTAssertEqual(state.activeText, "")
    XCTAssertTrue(deliveries.isEmpty, "an empty document was offered to the receiver")
    XCTAssertNil(state.retainedComposerDelivery)
    XCTAssertNil(state.coverageRefusalNotice, "an empty refusal is not the refused-words card")
    XCTAssertEqual(OverlayIntentRail.projectedIntents(for: state), [.close])
  }

  /// An unfamiliar phase must still behave as it did before this cut: the
  /// enum grew by one case, and that is not a licence to start rejecting the
  /// next phase the producer invents.
  func testAddingRefusedCoverageDidNotChangeUnknownPhaseHandling() {
    let state = OverlayState()
    projectText("kept", to: state, phase: "coverage_refused", canCopy: true, terminal: true)
    projectText(
      "still kept", to: state, phase: "future_engine_phase", canCopy: true, terminal: true,
      lifecycleTerminal: false)
    XCTAssertEqual(state.mode, .coverageRefused, "an unknown phase retains the current chrome")
    XCTAssertEqual(state.activeText, "still kept")
  }
  private func coverage(
    _ status: CsSealCoverageStatus,
    reason: CsCoverageUnavailableReason? = nil
  ) -> CsProjectedSealCoverageReceipt {
    CsProjectedSealCoverageReceipt(
      status: status, sampleRateHz: nil, unavailableReason: reason,
      speechSamples: status == .incomplete ? 32_000 : 0,
      coveredSamples: status == .incomplete ? 16_000 : 0, uncoveredSpeechRanges: [],
      maxUncoveredSamples: status == .incomplete ? 16_000 : 0, incompleteThresholdSamples: 4_000,
      speechProducer: "capture_energy",
      availability: status == .incomplete ? "observed" : "not_observed",
      observedSamples: status == .incomplete ? 64_000 : nil,
      coverageRatio: status == .incomplete ? 0.5 : nil)
  }

  func testCompleteMeasuredCoverageWithoutTerminalSealKeepsWordsWithoutPromisingSuccess() {
    for copyAllowed in [false, true] {
      let state = OverlayState()
      var successes = 0
      var sends = 0
      state.onSuccessfulDictation = { successes += 1 }
      state.onSendToAgent = { _ in sends += 1 }
      let receipt = CsProjectedSealCoverageReceipt(
        status: .complete, sampleRateHz: nil, unavailableReason: nil, speechSamples: 32_000,
        coveredSamples: 32_000, uncoveredSpeechRanges: [], maxUncoveredSamples: 0,
        incompleteThresholdSamples: 4_000, speechProducer: "capture_energy",
        availability: "observed", observedSamples: 64_000, coverageRatio: 1.0)
      let words = "  Zażółć — zachowane słowa.\n"
      projectText(
        words, to: state, phase: "coverage_refused", canCopy: copyAllowed,
        terminal: true, sealCoverage: receipt)

      XCTAssertEqual(state.mode, .coverageRefused)
      XCTAssertEqual(state.statusText, "unsealed transcript")
      XCTAssertEqual(
        state.coverageRefusalNotice,
        "Speech coverage was measured as complete, but this take has no terminal seal."
      )
      XCTAssertEqual(Array(state.activeText.utf8), Array(words.utf8))
      XCTAssertEqual(state.canCopy, copyAllowed, "measurement must not grant copy permission")
      XCTAssertFalse(state.canInsert)
      XCTAssertFalse(state.canRetranscribe)
      XCTAssertTrue(state.terminal)
      XCTAssertFalse(state.statusRippling)
      XCTAssertNil(state.autoHideDeadline)
      state.fireAutoHideNowForTests()
      XCTAssertEqual(successes, 0)
      XCTAssertEqual(sends, 0)
    }
  }

  func testTypedCoverageExplainsIncompleteAndEveryUnavailableReasonWithoutChangingBytes() {
    let cases: [(CsProjectedSealCoverageReceipt, String, String)] = [
      (coverage(.incomplete), "incomplete coverage", "no usable uncovered speech interval"),
      (
        coverage(.unavailable, reason: .notObserved), "measurement unavailable",
        "no acoustic measurement was taken"
      ),
      (
        coverage(.unavailable, reason: .identityMismatch), "measurement unavailable",
        "did not match this take"
      ),
      (
        coverage(.unavailable, reason: .invalidMeasurement), "measurement unavailable",
        "could not be used"
      ),
      (
        coverage(.unavailable, reason: .partialObservation), "measurement unavailable",
        "only part of this take"
      ),
      (
        coverage(.unavailable, reason: .unknown), "measurement unavailable",
        "measurement was unavailable"
      ),
      (coverage(.unknown), "unverified coverage", "No coverage measurement"),
    ]
    for (receipt, status, explanation) in cases {
      let state = OverlayState()
      var successes = 0
      var sends = 0
      state.onSuccessfulDictation = { successes += 1 }
      state.onSendToAgent = { _ in sends += 1 }
      let words = "  Zażółć — tak tak!\n"
      projectText(
        words, to: state, phase: "coverage_refused", canInsert: true, canCopy: true,
        canRetranscribe: true, terminal: true, sealCoverage: receipt)
      XCTAssertEqual(state.statusText, status)
      XCTAssertTrue(state.coverageRefusalNotice?.contains(explanation) == true)
      XCTAssertEqual(Array(state.activeText.utf8), Array(words.utf8))
      XCTAssertTrue(state.canCopy)
      XCTAssertTrue(state.canInsert)
      XCTAssertTrue(state.canRetranscribe)
      XCTAssertNil(state.autoHideDeadline)
      state.fireAutoHideNowForTests()
      XCTAssertEqual(successes, 0)
      XCTAssertEqual(sends, 0)
    }
  }

  func testStaleProjectionCannotOverwriteRefusalOrRepeatLifecycleDelivery() throws {
    for staleAxis in ["sequence", "revision", "epoch", "duplicate"] {
      let state = OverlayState()
      var deliveries = 0
      var releases = 0
      state.onComposerTranscript = { _, _ in
        deliveries += 1
        return .admitted(threadID: UUID())
      }
      state.onCaptureEnded = { _ in releases += 1 }
      projectText(
        "tak tak", to: state, phase: "coverage_refused", canCopy: true,
        terminal: true, delivery: .composerPending,
        sealCoverage: coverage(.unavailable, reason: .notObserved))
      let accepted = try XCTUnwrap(state.latestTranscriptProjection)
      var stale = accepted
      if staleAxis != "duplicate" {
        stale.sequence += 1
        stale.renderedText = "stale replacement"
        stale.phase = "formatted"
        stale.sealCoverage = coverage(.complete)
      }
      switch staleAxis {
      case "sequence": stale.sequence = accepted.sequence - 1
      case "revision": stale.reducerRevision = accepted.reducerRevision - 1
      case "epoch": stale.captureEpoch = accepted.captureEpoch - 1
      default: break
      }
      state.applyTranscriptProjection(stale)
      XCTAssertEqual(state.latestTranscriptProjection, accepted, staleAxis)
      XCTAssertEqual(state.activeText, "tak tak", staleAxis)
      XCTAssertEqual(state.statusText, "measurement unavailable", staleAxis)
      XCTAssertEqual(deliveries, 1, staleAxis)
      XCTAssertEqual(releases, 1, staleAxis)
    }
  }

  func testLaterDocumentRevisionClearsOnlyItsOwnRefusalAndPreservesRepetition() throws {
    let state = OverlayState()
    projectText(
      "tak", to: state, phase: "coverage_refused", terminal: true,
      sealCoverage: coverage(.unavailable, reason: .partialObservation))
    var revision = try XCTUnwrap(state.latestTranscriptProjection)
    revision.sequence += 1
    revision.reducerRevision += 1
    revision.lifecycleTerminal = false
    revision.phase = "formatted"
    revision.renderedText = "tak tak"
    state.applyTranscriptProjection(revision)
    XCTAssertEqual(state.activeText, "tak tak")
    XCTAssertNil(state.coverageRefusalNotice)
    state.handleRecordingPreparing()
    projectText("new take", to: state, sessionId: "successor-low-sequence")
    let successor = state.latestTranscriptProjection
    revision.sequence += 1
    revision.reducerRevision += 1
    revision.phase = "coverage_refused"
    state.applyTranscriptProjection(revision)
    XCTAssertEqual(state.latestTranscriptProjection, successor)
    XCTAssertNil(state.coverageRefusalNotice)
  }

  func testEmptyUnavailableRefusalCreatesNoDeliveryOrCapability() {
    let state = OverlayState()
    var offers = 0
    state.onComposerTranscript = { _, _ in
      offers += 1
      return .empty
    }
    projectText(
      "", to: state, phase: "error", canCopy: false, terminal: true,
      delivery: .composerPending, sealCoverage: coverage(.unavailable, reason: .invalidMeasurement))
    XCTAssertEqual(state.activeText, "")
    XCTAssertEqual(offers, 0)
    XCTAssertNil(state.coverageRefusalNotice)
    XCTAssertEqual(OverlayIntentRail.projectedIntents(for: state), [.close])
  }

  func testMultiEpochRevisionPaintsItsFinalCurrentEpochRow() throws {
    let state = OverlayState()
    projectText("first epoch", to: state)
    var row = try XCTUnwrap(state.latestTranscriptProjection)
    row.sequence += 1
    row.reducerRevision += 1
    row.captureEpoch = 2
    row.renderedText = "first epoch second epoch"
    state.applyTranscriptProjection(row)
    XCTAssertEqual(state.activeText, row.renderedText)
    // Bus republishes all sorted entries for a new revision, each carrying the
    // same full document. Its first old-epoch row cannot regress the fence;
    // the last current-epoch row still admits the complete new document.
    row.sequence += 1
    row.reducerRevision += 1
    row.captureEpoch = 1
    row.renderedText = "first epoch second epoch second epoch"
    state.applyTranscriptProjection(row)
    XCTAssertEqual(state.activeText, "first epoch second epoch")
    row.sequence += 1
    row.captureEpoch = 2
    state.applyTranscriptProjection(row)
    XCTAssertEqual(state.activeText, "first epoch second epoch second epoch")
  }

  func testLive1656CoverageDebtDoesNotClaimRecognizersFoundNoWords() {
    let receipt = CsProjectedSealCoverageReceipt(
      status: .incomplete, sampleRateHz: 16_000, unavailableReason: nil,
      speechSamples: 374_784, coveredSamples: 374_784, uncoveredSpeechRanges: [],
      maxUncoveredSamples: 0, incompleteThresholdSamples: 4_000,
      speechProducer: "capture_energy", availability: "observed",
      observedSamples: 400_000, coverageRatio: 1.0)
    let warning = OverlayWarningCopy.sealRefused(receipt)
    XCTAssertFalse(warning.chip.lowercased().contains("no words"))
    XCTAssertFalse(warning.sentence.contains("no recognizer turned into words"))
    XCTAssertEqual(warning.owner, .coverage)
  }

  func testLive1656MissingClockDoesNotDiagnoseMissingRecognizedWords() {
    let warning = OverlayWarningCopy.sealRefused(coverage(.incomplete))
    XCTAssertFalse(warning.chip.lowercased().contains("no words"))
    XCTAssertFalse(warning.sentence.contains("no recognizer turned into words"))
  }

  func testLive1656TerminalWordsRemainManuallyEditableWithoutEngineSuccess() {
    for phase in ["coverage_refused", "finalizing", "no_speech"] {
      let state = OverlayState()
      let words = "Słowa są moje — mogę je poprawić."
      projectText(words, to: state, phase: phase, canCopy: true, terminal: true)
      XCTAssertTrue(state.isTranscriptEditable, "terminal words must be editable: \(phase)")
      state.beginTranscriptEdit()
      XCTAssertTrue(state.isEditingTranscript)
      XCTAssertEqual(state.canvasText, words)
      XCTAssertFalse(state.canInsert, "editing cannot create a delivery seal")
    }
  }

  func testLive1656AcceptedPreviewNotifiesLayoutWithoutAdmittingAWord() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.applyCompactProjection(
      CsCompactProjection(
        sessionId: "layout-only", captureEpoch: 1, sequence: 1,
        text: "", degraded: false, evidence: []))
    var changes = 0
    state.onTranscriptPresentationChanged = { changes += 1 }
    let paint = CsCompactProjection(
      sessionId: "layout-only", captureEpoch: 1, sequence: 2,
      text: "Jedna tafla rośnie razem z podglądem.", degraded: false, evidence: [])
    state.applyCompactProjection(paint)
    XCTAssertEqual(changes, 1)
    state.applyCompactProjection(paint)
    state.applyCompactProjection(
      CsCompactProjection(
        sessionId: "foreign", captureEpoch: 1, sequence: 99,
        text: "wrong take", degraded: false, evidence: []))
    XCTAssertEqual(changes, 1, "rejected paint must not trigger layout")
    XCTAssertEqual(state.compactProjection, paint)
    XCTAssertNil(state.latestTranscriptProjection)
    XCTAssertTrue(state.formattedText.isEmpty)
    XCTAssertFalse(state.canInsert)
  }

  func testStoppedCaptureRemainsEditableAfterLateDocumentObservation() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText(
      "Moje słowa", to: state, phase: "finalizing", canCopy: true,
      terminal: false, lifecycleTerminal: false)
    state.finishControllerRecording()
    XCTAssertTrue(state.finalized)
    XCTAssertTrue(state.isTranscriptEditable)
    // A later document/coverage observation has no authority to restart the microphone.
    projectText(
      "Moje słowa do poprawy", to: state, phase: "coverage_refused", canCopy: true,
      terminal: false, lifecycleTerminal: false)
    XCTAssertFalse(state.recording)
    XCTAssertTrue(state.finalized, "document update cannot revoke observed capture completion")
    XCTAssertTrue(
      state.isTranscriptEditable,
      "visible stopped-take words remain editable without an acoustic seal")
    state.beginTranscriptEdit()
    state.updateRevisionDraft("Moja ręczna poprawka")
    XCTAssertTrue(state.isEditingTranscript)
    XCTAssertTrue(state.isRevisionDraftDirty)
    XCTAssertEqual(state.canvasText, "Moja ręczna poprawka")
    XCTAssertFalse(state.canInsert, "human typing cannot fabricate a delivery seal")
  }

  func testDocumentSealDoesNotEnableEditingDuringActiveCapture() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText(
      "Jeszcze mówię", to: state, phase: "formatted", canCopy: true,
      terminal: true, lifecycleTerminal: false)
    XCTAssertTrue(state.recording)
    XCTAssertFalse(state.finalized)
    XCTAssertFalse(state.isTranscriptEditable, "document seal is not capture completion")
    state.beginTranscriptEdit()
    XCTAssertFalse(state.isEditingTranscript)
    state.updateRevisionDraft("nieuprawniona poprawka")
    XCTAssertNotEqual(state.canvasText, "nieuprawniona poprawka")
    state.finishControllerRecording()
  }

  func testNewCaptureResetsCompletedEditPermission() {
    let state = OverlayState()
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    projectText(
      "Zakończone słowa", to: state, phase: "coverage_refused", canCopy: true,
      terminal: false, lifecycleTerminal: false)
    state.finishControllerRecording()
    XCTAssertTrue(state.isTranscriptEditable)
    state.handleRecordingPreparing()
    XCTAssertFalse(state.finalized)
    XCTAssertFalse(
      state.isTranscriptEditable, "new capture cannot inherit completed-take editing rights")
  }
}

// MARK: - Transcript reopened from history

extension OverlayStateTests {
  private func archived(
    _ path: String, text: String, audio: String?, timestampMs: Int64 = 1_759_000_000_000
  ) -> OverlayArchivedTranscript {
    OverlayArchivedTranscript(
      entry: CsHistoryEntry(path: path, timestampMs: timestampMs, preview: text, kind: .raw),
      text: text, audioPath: audio)
  }

  /// The visible take B is terminal; archive A goes on the canvas and every
  /// action reads A — never B's text, B's session audio or B's reducer.
  func testArchiveOnCanvasRoutesEveryActionToItsOwnSource() async throws {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    engine.lastSessionAudioPathValue = "/tmp/latest-b.wav"
    engine.audioPathsBySession["take-b"] = "/tmp/take-b.wav"
    engine.transcriptionText = "A transkrybowane ponownie"
    state.engine = engine
    state.insertCaretInCodescribeProbe = { false }
    projectText(
      "tekst B", to: state, canPaste: true, canCopy: true, canRetranscribe: true,
      canFormat: true, terminal: true, sessionId: "take-b", reducerRevision: 3)
    // B's own terminal probes B's audio availability; only archive actions are measured.
    engine.requestedAudioSessionIds.removeAll()

    XCTAssertNil(state.archiveOpenRefusal)
    XCTAssertTrue(
      state.openArchivedTranscript(
        archived("/history/101500_a_raw.txt", text: "tekst A", audio: "/history/101500_a_raw.m4a")))

    XCTAssertEqual(state.activeText, "tekst A")
    XCTAssertEqual(state.canvasText, "tekst A")
    XCTAssertEqual(state.mode, .formatted)
    XCTAssertTrue(state.isTranscriptEditable)
    XCTAssertNotNil(state.archivedTranscriptOrigin)
    let intents = OverlayIntentRail.projectedIntents(for: state)
    XCTAssertEqual(intents, [.insertPaste, .copy, .retranscribe, .format, .sendToAgent, .close])
    XCTAssertNil(engine.pastedText, "opening history never pastes")
    XCTAssertNil(engine.copiedTaggedText, "opening history never writes the clipboard")

    let copied = expectation(description: "copy")
    engine.onCopyTagged = { copied.fulfill() }
    state.relayIntent(.copy)
    await fulfillment(of: [copied], timeout: 2)
    XCTAssertEqual(engine.copiedTaggedText, "tekst A")

    let pasted = expectation(description: "insert")
    engine.onPaste = { pasted.fulfill() }
    state.relayIntent(.insertPaste)
    await fulfillment(of: [pasted], timeout: 2)
    XCTAssertEqual(engine.pastedText, "tekst A", "insert goes through the guarded paste route")

    state.retranscribe(pass: .fullHq)
    for _ in 0..<50 where state.archiveActionPending { await Task.yield() }
    XCTAssertEqual(engine.transcribedPaths, ["hq:/history/101500_a_raw.m4a"])
    XCTAssertTrue(engine.requestedAudioSessionIds.isEmpty, "B's session audio is never asked for")
    XCTAssertTrue(engine.revisionRequests.isEmpty, "B's reducer is never revised")
    XCTAssertEqual(state.activeText, "A transkrybowane ponownie")
    XCTAssertTrue(state.transcriptVersions.canUndo)
    state.undoDocumentVersion()
    for _ in 0..<50 where state.archiveActionPending { await Task.yield() }
    XCTAssertEqual(state.activeText, "tekst A")
    XCTAssertEqual(engine.archiveRestoreRequests.first?.1, 1)
    XCTAssertEqual(engine.archiveRestoreRequests.first?.2, 0)

    state.close()
    XCTAssertNil(state.archivedTranscript)
    XCTAssertEqual(state.activeText, "tekst B", "leaving history returns the projected take")
    XCTAssertTrue(state.canSendToAgent, "B's own capabilities come back unchanged")
  }

  /// Format sends A's path, A's text and the chosen level. A result that
  /// returns after the user moved to archive C can never repaint C.
  func testArchiveFormatResultCannotLandOnALaterSelection() async throws {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    var release: CheckedContinuation<Void, Never>?
    let entered = expectation(description: "format entered")
    engine.archivedFormatHandler = { _ in
      await withCheckedContinuation { continuation in
        release = continuation
        entered.fulfill()
      }
      return CsArchivedFormat(
        outcome: .applied,
        document: engine.archiveDocument(
          path: "/history/a_raw.txt", revision: 1, text: "Późny wynik A.", provenance: "formatter",
          undo: 0))
    }
    XCTAssertTrue(
      state.openArchivedTranscript(archived("/history/a_raw.txt", text: "tekst A", audio: nil)))
    state.formatTranscript(at: .max)
    await fulfillment(of: [entered], timeout: 2)
    XCTAssertEqual(
      engine.archivedFormatRequests,
      [.init(archivePath: "/history/a_raw.txt", sourceRevision: 0, level: .max)])
    XCTAssertNotNil(state.archiveOpenRefusal, "no second archive while A's format runs")

    state.close()
    XCTAssertTrue(
      state.openArchivedTranscript(archived("/history/c_raw.txt", text: "tekst C", audio: nil)))
    release?.resume()
    for _ in 0..<20 { await Task.yield() }

    XCTAssertEqual(state.archivedTranscript?.path, "/history/c_raw.txt")
    XCTAssertEqual(state.activeText, "tekst C", "A's late result must not overwrite C")
    XCTAssertEqual(engine.archivedDocuments["/history/a_raw.txt"]?.renderedText, "Późny wynik A.")
    XCTAssertFalse(state.archiveActionPending)
    XCTAssertTrue(engine.formatterRequests.isEmpty, "no reducer formatter revision is requested")
  }

  func testArchiveFormatFailureKeepsTextAndStatesIt() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    engine.archivedFormatHandler = { _ in
      CsArchivedFormat(outcome: .failed, document: nil)
    }
    state.openArchivedTranscript(archived("/history/a_raw.txt", text: "tekst A", audio: nil))
    state.formatTranscript(at: .smart)
    for _ in 0..<50 where state.archiveActionPending { await Task.yield() }
    XCTAssertEqual(state.activeText, "tekst A")
    XCTAssertNotNil(state.archiveActionError)
    XCTAssertFalse(state.archiveActionPending)
  }

  /// Without its own audio, A is not transcribed again — not from B's
  /// session, not from the last recording.
  func testArchiveWithoutAudioNeverRetranscribesAnotherTake() {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    engine.lastSessionAudioPathValue = "/tmp/latest-b.wav"
    engine.audioPathsBySession["take-b"] = "/tmp/take-b.wav"
    state.engine = engine
    projectText(
      "tekst B", to: state, canRetranscribe: true, terminal: true, sessionId: "take-b",
      reducerRevision: 2)
    engine.requestedAudioSessionIds.removeAll()
    state.openArchivedTranscript(archived("/history/a_raw.txt", text: "tekst A", audio: nil))

    XCTAssertNotNil(state.retranscribeUnavailableReason)
    XCTAssertTrue(OverlayIntentRail.projectedIntents(for: state).contains(.retranscribe))
    state.retranscribe(pass: .fullHq)
    state.retranscribe(pass: .cloud)

    XCTAssertTrue(engine.transcribedPaths.isEmpty)
    XCTAssertTrue(engine.requestedAudioSessionIds.isEmpty)
    XCTAssertEqual(state.archiveActionError, state.retranscribeUnavailableReason)
    XCTAssertEqual(state.activeText, "tekst A")
  }

  /// History never takes the canvas from a live capture, and a capture that
  /// starts over an open archive takes the canvas back.
  func testLiveCaptureRefusesHistoryAndANewTakeLeavesTheArchive() {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    state.handleRecordingPreparing()
    state.handleRecordingStarted()
    XCTAssertNotNil(state.archiveOpenRefusal)
    XCTAssertFalse(
      state.openArchivedTranscript(archived("/history/a_raw.txt", text: "tekst A", audio: nil)))
    XCTAssertNil(state.archivedTranscript)
    XCTAssertTrue(state.recording, "opening history must not stop the take")

    let idle = OverlayState()
    idle.engine = engine
    projectText("tekst B", to: idle, terminal: true, sessionId: "take-b", reducerRevision: 1)
    XCTAssertTrue(
      idle.openArchivedTranscript(archived("/history/a_raw.txt", text: "tekst A", audio: nil)))
    idle.handleRecordingPreparing()
    XCTAssertNil(idle.archivedTranscript, "a new take owns the canvas")
    XCTAssertEqual(idle.mode, .listening)
    XCTAssertEqual(idle.activeText, "")
  }

  /// An archive edit replaces only the canvas document of that archive; the
  /// archived text and the take behind it stay untouched.
  func testArchiveEditIsLocalToTheArchiveAndNeverRevisesTheTakeBehind() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    projectText("tekst B", to: state, terminal: true, sessionId: "take-b", reducerRevision: 4)
    state.openArchivedTranscript(archived("/history/a_raw.txt", text: "tekst A", audio: nil))

    state.beginTranscriptEdit()
    state.updateRevisionDraft("tekst A poprawiony")
    XCTAssertTrue(state.isRevisionDraftDirty)
    XCTAssertNotNil(state.archiveOpenRefusal, "an unsaved edit is never stranded by history")
    XCTAssertEqual(
      OverlayIntentRail.projectedIntents(for: state), [.commitRevision, .discardRevision, .close])
    state.commitRevisionDraft()
    XCTAssertEqual(state.activeText, "tekst A", "draft is not accepted before the owner receipt")
    XCTAssertEqual(state.canvasText, "tekst A poprawiony")
    for _ in 0..<50 where state.archiveActionPending { await Task.yield() }

    XCTAssertEqual(state.activeText, "tekst A poprawiony")
    XCTAssertEqual(state.archivedTranscript?.archivedText, "tekst A")
    XCTAssertTrue(engine.revisionRequests.isEmpty)
    XCTAssertEqual(engine.archiveCommitRequests.first?.sourceRevision, 0)
    XCTAssertEqual(engine.archiveCommitRequests.first?.kind, .userEdit)
    XCTAssertFalse(state.isRevisionDraftDirty)

    // A late revision of B keeps the archive on the canvas; a new session takes it back.
    projectText(
      "tekst B2", to: state, terminal: true, sessionId: "take-b", reducerRevision: 5,
      reducerAction: "apply_manual_edit")
    XCTAssertEqual(state.activeText, "tekst A poprawiony")
    XCTAssertEqual(state.mode, .formatted)
    projectText("tekst D", to: state, terminal: true, sessionId: "take-d", reducerRevision: 1)
    XCTAssertNil(state.archivedTranscript)
    XCTAssertEqual(state.activeText, "tekst D")
  }

  func testArchiveClipboardCompletionsCannotPaintAnotherCanvas() async {
    for paste in [false, true] {
      for fails in [false, true] {
        let state = OverlayState()
        let engine = OverlayStateTestEngine()
        state.engine = engine
        state.insertCaretInCodescribeProbe = { false }
        var release: CheckedContinuation<Void, Never>?
        let entered = expectation(description: "clipboard operation entered")
        let operation: () async throws -> Void = {
          await withCheckedContinuation { continuation in
            release = continuation
            entered.fulfill()
          }
          if fails { throw NSError(domain: "clipboard-test", code: 1) }
        }
        if paste { engine.pasteHandler = operation } else { engine.copyTaggedHandler = operation }
        XCTAssertTrue(
          state.openArchivedTranscript(archived("/history/a_raw.txt", text: "tekst A", audio: nil)))
        state.relayIntent(paste ? .insertPaste : .copy)
        await fulfillment(of: [entered], timeout: 2)
        state.close()
        XCTAssertTrue(
          state.openArchivedTranscript(archived("/history/c_raw.txt", text: "tekst C", audio: nil)))
        let toast = state.toast
        let deadline = state.autoHideDeadline
        release?.resume()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(state.canvasText, "tekst C")
        XCTAssertEqual(state.toast, toast, "old clipboard result must not paint C")
        XCTAssertEqual(state.autoHideDeadline, deadline, "old action must not close C")
        XCTAssertNil(state.archiveActionError)
        XCTAssertEqual(paste ? engine.pastedText : engine.copiedTaggedText, "tekst A")
      }
    }
  }

  func testArchiveRetranscriptionRetryPreservesProvenanceUntilHumanChangesWords() async {
    for humanChanges in [false, true] {
      let state = OverlayState()
      let engine = OverlayStateTestEngine()
      state.engine = engine
      engine.transcriptionText = "Nowe słowa A"
      engine.archiveCommitHandler = { _ in throw NSError(domain: "archive-disk", code: 1) }
      XCTAssertTrue(
        state.openArchivedTranscript(
          archived("/history/a_raw.txt", text: "tekst A", audio: "/history/a_raw.m4a")))
      state.retranscribe(pass: .fullHq)
      for _ in 0..<100 where state.archiveActionPending { await Task.yield() }
      XCTAssertEqual(state.activeText, "tekst A", "failed write cannot become accepted text")
      XCTAssertEqual(state.canvasText, "Nowe słowa A", "generated work remains recoverable")
      XCTAssertTrue(state.isRevisionDraftDirty)
      XCTAssertNotNil(state.archiveActionError)
      XCTAssertEqual(engine.archiveCommitRequests.first?.kind, .retranscribe)
      let passDetail = engine.archiveCommitRequests.first?.detail
      XCTAssertNotNil(passDetail)
      if humanChanges { state.updateRevisionDraft("Moja ręczna poprawka A") }
      engine.archiveCommitHandler = nil
      state.commitRevisionDraft()
      for _ in 0..<100 where state.archiveActionPending { await Task.yield() }
      XCTAssertEqual(engine.archiveCommitRequests.count, 2)
      XCTAssertEqual(engine.archiveCommitRequests.last?.sourceRevision, 0)
      XCTAssertEqual(
        engine.archiveCommitRequests.last?.kind, humanChanges ? .userEdit : .retranscribe)
      XCTAssertEqual(engine.archiveCommitRequests.last?.detail, humanChanges ? nil : passDetail)
      XCTAssertEqual(state.activeText, humanChanges ? "Moja ręczna poprawka A" : "Nowe słowa A")
      XCTAssertFalse(state.isRevisionDraftDirty)
      XCTAssertTrue(engine.revisionRequests.isEmpty)
    }
  }

  func testArchiveAgentSendUsesArchiveRouteAndLateReplyCannotCloseAnotherCanvas() async {
    let state = OverlayState()
    let engine = OverlayStateTestEngine()
    state.engine = engine
    projectText("tekst B", to: state, terminal: true, sessionId: "take-b", reducerRevision: 4)
    var release: CheckedContinuation<Void, Never>?
    let entered = expectation(description: "archive send entered")
    engine.archivedSendHandler = {
      await withCheckedContinuation { continuation in
        release = continuation
        entered.fulfill()
      }
      return true
    }
    var closeCount = 0
    var delivered: [String] = []
    state.onClose = { closeCount += 1 }
    state.onSendToAgent = { delivered.append($0) }
    XCTAssertTrue(
      state.openArchivedTranscript(archived("/history/a_raw.txt", text: "tekst A", audio: nil)))
    state.relayIntent(.sendToAgent)
    await fulfillment(of: [entered], timeout: 2)
    state.close()
    XCTAssertTrue(
      state.openArchivedTranscript(archived("/history/c_raw.txt", text: "tekst C", audio: nil)))
    let closesBeforeReply = closeCount
    release?.resume()
    for _ in 0..<50 { await Task.yield() }
    XCTAssertEqual(engine.sentArchivedTexts, ["tekst A"])
    XCTAssertTrue(engine.sentAssistiveTexts.isEmpty, "A must not consume B's live delivery route")
    XCTAssertEqual(state.canvasText, "tekst C")
    XCTAssertEqual(closeCount, closesBeforeReply)
    XCTAssertTrue(delivered.isEmpty, "late completion cannot trigger another canvas' callbacks")
  }
}

/// Maciej, 2026-10-17 12:19Z–12:23Z: a middle click opens the agents with the
/// first row focused; the wheel moves the focus, a left click opens that
/// conversation, a middle click talks to that agent until the next middle
/// click anywhere, and a microphone clicked in the list disarms that click.
@MainActor
final class OverlayAgentGestureTests: XCTestCase {
  /// Records every write to the Rust capture lease.
  private final class CaptureLog {
    var calls: [Bool] = []
  }

  private struct Fixture {
    let state: OverlayState
    let engine: OverlayStateTestEngine
    let captures: CaptureLog
    let all: OverlayConversation
    let lena: OverlayConversation
    let olek: OverlayConversation
  }

  private func roster(_ channel: String, _ name: String, open: Bool = false)
    -> CsChannelRosterState
  {
    let broadcast = channel == "0"
    return CsChannelRosterState(
      channel: channel, audience: broadcast ? "*" : name,
      provider: broadcast ? "" : "codex",
      providerSessionId: broadcast ? "" : "\(name)-session",
      open: open, loud: false, autosealDeadlineUnixMs: nil, followerAlive: !broadcast,
      unreadSinceUnixMs: nil)
  }

  private func agent(_ channel: String, _ name: String) throws -> OverlayConversation {
    let owner = try XCTUnwrap(
      OverlayConversationOwner(row: [
        "provider": "codex", "provider_session_id": "\(name)-session",
        "lease_id": String(repeating: channel, count: 32), "name": name, "channel": channel,
      ]))
    return OverlayConversation(
      id: owner.id, channel: channel, name: name, owner: owner, messages: [])
  }

  private func fixture(lenaOpen: Bool = false, docked: Bool = false) throws -> Fixture {
    let engine = OverlayStateTestEngine()
    let state = OverlayState()
    state.engine = engine
    let captures = CaptureLog()
    state.agentChooserCapture = { captures.calls.append($0) }
    state.setAgentDrawerDocked(docked)
    let all = OverlayConversation(id: "0", channel: "0", name: "All", owner: nil, messages: [])
    let lena = try agent("2", "lena")
    let olek = try agent("3", "olek")
    state.applyConversationSnapshot(.init(deliveries: [], conversations: [all, lena, olek]))
    state.applyChannelRoster([
      roster("0", "all"), roster("2", "lena", open: lenaOpen), roster("3", "olek"),
    ])
    return Fixture(
      state: state, engine: engine, captures: captures, all: all, lena: lena, olek: olek)
  }

  /// Lets the chooser's channel toggle task land.
  private func settle(_ condition: () -> Bool) async {
    for _ in 0..<500 {
      if condition() { return }
      await Task.yield()
    }
  }

  func testMiddleClickOpensTheAgentsWithTheFirstRowFocused() throws {
    let f = try fixture()

    f.state.handleAgentGesture(.middleClick)

    XCTAssertTrue(f.state.showsAgentMonitor)
    XCTAssertFalse(f.state.isCollapsed)
    XCTAssertEqual(f.state.agentGesturePhase, .choosing(focus: f.all.id), "0 · All is first")
    XCTAssertEqual(f.captures.calls, [true], "the chooser takes the wheel")
  }

  func testTheWheelMovesTheFocusAndStopsAtBothEnds() throws {
    let f = try fixture()
    f.state.handleAgentGesture(.middleClick)

    f.state.handleAgentGesture(.scroll(steps: 1))
    XCTAssertEqual(f.state.agentGestureFocusID, f.lena.id)
    f.state.handleAgentGesture(.scroll(steps: 5))
    XCTAssertEqual(f.state.agentGestureFocusID, f.olek.id)
    f.state.handleAgentGesture(.scroll(steps: -9))
    XCTAssertEqual(f.state.agentGestureFocusID, f.all.id)
    XCTAssertEqual(f.captures.calls, [true, true, true, true], "every input renews the lease")
  }

  func testLeftClickOpensTheFocusedConversationAndGivesTheWheelBack() throws {
    let f = try fixture()
    f.state.handleAgentGesture(.middleClick)
    f.state.handleAgentGesture(.scroll(steps: 1))

    f.state.handleAgentGesture(.leftClick)

    XCTAssertEqual(f.state.selectedConversationID, f.lena.id)
    XCTAssertEqual(f.state.agentGesturePhase, .idle)
    XCTAssertEqual(f.captures.calls.last, false)
    XCTAssertTrue(f.engine.toggledDigits.isEmpty, "opening a conversation leaves microphones alone")
  }

  func testMiddleClickTalksToTheFocusedAgentUntilTheNextMiddleClick() async throws {
    let f = try fixture()
    f.engine.rosterSnapshot = [
      roster("0", "all"), roster("2", "lena", open: true), roster("3", "olek"),
    ]
    f.state.handleAgentGesture(.middleClick)
    f.state.handleAgentGesture(.scroll(steps: 1))

    f.state.handleAgentGesture(.middleClick)

    XCTAssertEqual(f.state.agentGesturePhase, .talking(channel: "2"))
    XCTAssertEqual(f.captures.calls.last, false, "talking gives the wheel back")
    await settle { f.state.channelHudStates["2"]?.open == true }
    XCTAssertEqual(f.engine.toggledDigits, [2])

    // The next middle click, wherever the pointer is, closes and sends.
    f.engine.rosterSnapshot = [roster("0", "all"), roster("2", "lena"), roster("3", "olek")]
    f.state.handleAgentGesture(.middleClick)

    XCTAssertEqual(f.state.agentGesturePhase, .idle)
    await settle { f.state.channelHudStates["2"]?.open == false }
    XCTAssertEqual(f.engine.toggledDigits, [2, 2])
  }

  func testAMicrophoneClickedInTheListDisarmsTheNextMiddleClick() async throws {
    let f = try fixture()
    f.engine.rosterSnapshot = [
      roster("0", "all"), roster("2", "lena", open: true), roster("3", "olek"),
    ]
    f.state.handleAgentGesture(.middleClick)
    f.state.handleAgentGesture(.scroll(steps: 1))
    f.state.handleAgentGesture(.middleClick)
    await settle { f.state.channelHudStates["2"]?.open == true }

    f.engine.rosterSnapshot = [
      roster("0", "all"), roster("2", "lena", open: true), roster("3", "olek", open: true),
    ]
    await f.state.toggleAgentChannel(3, keepsAgentList: true)
    XCTAssertEqual(f.state.agentGesturePhase, .idle, "the hand's click disarms the gesture")

    f.state.handleAgentGesture(.middleClick)

    XCTAssertTrue(f.state.agentChooserOpen, "a disarmed middle click opens the chooser again")
    XCTAssertEqual(f.engine.toggledDigits, [2, 3], "and closes nothing")
  }

  func testAnAlreadyOpenMicrophoneStaysOpenUntilTheNextMiddleClick() async throws {
    let f = try fixture(lenaOpen: true, docked: true)
    f.state.handleAgentGesture(.middleClick)
    f.state.handleAgentGesture(.scroll(steps: 1))
    XCTAssertEqual(f.state.agentGestureFocusID, f.lena.id, "the docked column lists every row")

    f.state.handleAgentGesture(.middleClick)

    XCTAssertEqual(f.state.agentGesturePhase, .talking(channel: "2"))
    XCTAssertTrue(f.engine.toggledDigits.isEmpty, "talking to an open microphone keeps it open")

    f.engine.rosterSnapshot = [roster("0", "all"), roster("2", "lena"), roster("3", "olek")]
    f.state.handleAgentGesture(.middleClick)
    await settle { !f.engine.toggledDigits.isEmpty }
    XCTAssertEqual(f.engine.toggledDigits, [2])
  }

  func testAMicrophoneClosedElsewhereTurnsTheNextMiddleClickIntoTheChooser() async throws {
    let f = try fixture(lenaOpen: true, docked: true)
    f.state.handleAgentGesture(.middleClick)
    f.state.handleAgentGesture(.scroll(steps: 1))
    f.state.handleAgentGesture(.middleClick)
    XCTAssertEqual(f.state.agentGesturePhase, .talking(channel: "2"))

    f.state.applyChannelRoster([roster("0", "all"), roster("2", "lena"), roster("3", "olek")])
    f.state.handleAgentGesture(.middleClick)

    XCTAssertTrue(f.state.agentChooserOpen)
    XCTAssertTrue(f.engine.toggledDigits.isEmpty)
  }

  func testAMiddleClickOnADisconnectedAgentKeepsChoosing() throws {
    let f = try fixture()
    var gone = roster("2", "lena")
    gone.followerAlive = false
    f.state.applyChannelRoster([roster("0", "all"), gone, roster("3", "olek")])
    f.state.handleAgentGesture(.middleClick)
    f.state.handleAgentGesture(.scroll(steps: 1))

    f.state.handleAgentGesture(.middleClick)

    XCTAssertEqual(f.state.agentGesturePhase, .choosing(focus: f.lena.id))
    XCTAssertTrue(f.engine.toggledDigits.isEmpty, "nobody listens on that channel")
    XCTAssertEqual(f.captures.calls.last, true, "the wheel stays for another row")
  }

  /// Below the threshold the list is the docked one over the whole window:
  /// the open conversation keeps its row, so the wheel walks it too.
  func testTheNarrowListKeepsTheOpenConversationInTheWheelOrder() throws {
    let f = try fixture()
    f.state.selectConversation(f.lena.id)

    f.state.handleAgentGesture(.middleClick)
    f.state.handleAgentGesture(.scroll(steps: 1))

    XCTAssertEqual(f.state.agentGesturePhase, .choosing(focus: f.lena.id))
  }

  func testEscapeLeavesTheChooserAndClosesTheList() throws {
    let f = try fixture()
    f.state.handleAgentGesture(.middleClick)

    f.state.handleAgentGesture(.cancel)

    XCTAssertEqual(f.state.agentGesturePhase, .idle)
    XCTAssertFalse(f.state.showsAgentMonitor)
    XCTAssertEqual(f.captures.calls, [true, false])
  }

  func testHoverMovesTheFocusOnlyWhileChoosing() throws {
    let f = try fixture()
    f.state.hoverAgentGestureTarget(f.olek.id)
    XCTAssertEqual(f.state.agentGesturePhase, .idle)

    f.state.handleAgentGesture(.middleClick)
    f.state.hoverAgentGestureTarget(f.olek.id)
    XCTAssertEqual(f.state.agentGestureFocusID, f.olek.id)
    f.state.hoverAgentGestureTarget("not-a-row")
    XCTAssertEqual(f.state.agentGestureFocusID, f.olek.id)
  }

  func testCollapsingTheOverlayGivesTheWheelBack() throws {
    let f = try fixture()
    f.state.handleAgentGesture(.middleClick)

    f.state.setPresentationMode(.mini)

    XCTAssertEqual(f.state.agentGesturePhase, .idle)
    XCTAssertEqual(f.captures.calls.last, false)
  }

  func testAnIdleChooserGivesTheWheelBack() async throws {
    let f = try fixture()
    f.state.agentChooserIdleSeconds = 0.01
    f.state.handleAgentGesture(.middleClick)

    for _ in 0..<100 where f.state.agentChooserOpen {
      try await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertEqual(f.state.agentGesturePhase, .idle)
    XCTAssertEqual(f.captures.calls, [true, false])
  }

  func testInputOutlivingItsChooserReleasesTheLease() throws {
    let f = try fixture()

    f.state.handleAgentGesture(.scroll(steps: 1))
    f.state.handleAgentGesture(.leftClick)

    XCTAssertEqual(f.state.agentGesturePhase, .idle)
    XCTAssertFalse(f.state.showsAgentMonitor)
    XCTAssertEqual(f.captures.calls, [false, false])
  }

  // MARK: The vertical Intercom hosts the chooser (Maciej, 2026-10-23 seal)

  private final class OpenLog { var ids: [String] = [] }

  /// The widget's order, not the roster's: Olek's row stands above Lena's.
  private func host(_ f: Fixture, order: [OverlayConversation]) -> OpenLog {
    let log = OpenLog()
    f.state.agentChooserHost = .init(targets: { order }, open: { log.ids.append($0) })
    return log
  }

  func testAHostedChooserWalksTheWidgetRowsAndLeavesTheBigOverlayAlone() throws {
    let f = try fixture()
    let opened = host(f, order: [f.all, f.olek, f.lena])

    f.state.handleAgentGesture(.middleClick)
    XCTAssertFalse(f.state.showsAgentMonitor, "the big overlay's list stays closed")
    XCTAssertEqual(f.state.agentGesturePhase, .choosing(focus: f.all.id))
    f.state.handleAgentGesture(.scroll(steps: 1))
    XCTAssertEqual(f.state.agentGestureFocusID, f.olek.id, "the wheel follows the widget")
    XCTAssertFalse(f.state.showsAgentMonitor, "the wheel does not summon the list either")

    f.state.handleAgentGesture(.leftClick)

    XCTAssertEqual(opened.ids, [f.olek.id], "the widget opens the row")
    XCTAssertNil(f.state.selectedConversationID, "the big overlay selects nothing")
    XCTAssertEqual(f.state.agentGesturePhase, .idle)
    XCTAssertEqual(f.captures.calls, [true, true, false])
  }

  func testEscapeOnAHostedChooserOnlyGivesTheWheelBack() throws {
    let f = try fixture()
    f.state.selectConversation(f.lena.id)
    let opened = host(f, order: [f.all, f.lena, f.olek])
    f.state.handleAgentGesture(.middleClick)

    f.state.handleAgentGesture(.cancel)

    XCTAssertEqual(f.state.agentGesturePhase, .idle)
    XCTAssertEqual(f.state.selectedConversationID, f.lena.id, "the big overlay keeps its form")
    XCTAssertTrue(opened.ids.isEmpty)
    XCTAssertEqual(f.captures.calls, [true, false])
  }

  func testAHostedChooserSurvivesTheBigOverlayCollapsing() throws {
    let f = try fixture()
    _ = host(f, order: [f.all, f.lena])
    f.state.handleAgentGesture(.middleClick)

    f.state.setPresentationMode(.mini)

    XCTAssertEqual(f.state.agentGesturePhase, .choosing(focus: f.all.id))
  }

  func testAHostedTakeKeepsTheBigOverlayOffTheAgent() async throws {
    let f = try fixture()
    _ = host(f, order: [f.all, f.lena, f.olek])
    f.engine.rosterSnapshot = [
      roster("0", "all"), roster("2", "lena", open: true), roster("3", "olek"),
    ]
    f.state.handleAgentGesture(.middleClick)
    f.state.handleAgentGesture(.scroll(steps: 1))

    f.state.handleAgentGesture(.middleClick)

    XCTAssertEqual(f.state.agentGesturePhase, .talking(channel: "2"))
    await settle { f.state.channelHudStates["2"]?.open == true }
    XCTAssertEqual(f.engine.toggledDigits, [2])
    XCTAssertNil(f.state.selectedConversationID, "the take stays on the Intercom row")
    XCTAssertFalse(f.state.showsAgentMonitor)
  }
}

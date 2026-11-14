import AppKit
import CoreServices
import OSLog
import Observation
import SwiftUI
import Synchronization

/// One wake source, shared by the independent roster and history readers.
/// Tests can inject a controlled stream without a timer or a live bridge.
struct OverlayChannelObservationSource: Sendable {
  let events: AsyncStream<Void>
  let wake: @Sendable () -> Void
  let setDeadline: @Sendable (Int64?) -> Void
  let cancel: @Sendable () -> Void

  /// An explicitly driven source for injected readers. It observes no real
  /// files and owns no clock; a caller supplies the events it wants to read.
  static func manual() -> Self {
    let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    return Self(
      events: events,
      wake: { continuation.yield(()) },
      setDeadline: { _ in },
      cancel: { continuation.finish() })
  }

  static func fileSystem(root: URL) -> Self {
    let observer = OverlayChannelFileObservation(root: root)
    return Self(
      events: observer.events,
      wake: { observer.wake() },
      setDeadline: { observer.setDeadline($0) },
      cancel: { observer.cancel() })
  }
}

/// The C callback owns only this sink, never the UI or the native observer.
/// A mutex preserves a root-change signal even when wakeups are coalesced.
private final class OverlayChannelObservationSink: Sendable {
  let continuation: AsyncStream<Void>.Continuation
  let root: String
  private let rootChanged = Mutex(false)

  init(continuation: AsyncStream<Void>.Continuation, root: String) {
    self.continuation = continuation
    self.root = root
  }

  func changedRoot() { rootChanged.withLock { $0 = true } }
  func takeRootChange() -> Bool {
    rootChanged.withLock { value in
      let changed = value
      value = false
      return changed
    }
  }

  func wake() { continuation.yield(()) }
}

/// FSEvents and one reschedulable timer are the only producers of wakeups.
/// All native handles and scheduling state are owned under the same mutex;
/// callbacks retain a Sendable sink and perform no file I/O or UI work.
private final class OverlayChannelFileObservation: Sendable {
  private struct State {
    var stream: FSEventStreamRef?
    var timer: DispatchSourceTimer?
    var deadlineUnixMs: Int64?
    var nextSafety = DispatchTime.now() + 60
    var stopped = false
  }

  private static let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "app.vetcoders.x9bus",
    category: "channel-observation")
  let events: AsyncStream<Void>
  private let sink: OverlayChannelObservationSink
  private let root: URL
  private let queue = DispatchQueue(label: "app.vetcoders.x9bus.channel-observation")
  private let state: Mutex<State>

  /// The path FSEvents will name. `resolvingSymlinksInPath` drops `/private`
  /// from `/private/var` and `/private/tmp`, FSEvents does not, so a bridge
  /// under a temporary directory matched none of its own events. `realpath`
  /// answers for the deepest directory that exists; the rest is appended.
  private static func physical(_ url: URL) -> URL {
    var existing = url.standardizedFileURL
    var missing: [String] = []
    while existing.path != "/", !FileManager.default.fileExists(atPath: existing.path) {
      missing.insert(existing.lastPathComponent, at: 0)
      existing.deleteLastPathComponent()
    }
    guard let resolved = realpath(existing.path, nil) else {
      return url.standardizedFileURL.resolvingSymlinksInPath()
    }
    defer { free(resolved) }
    return missing.reduce(URL(fileURLWithPath: String(cString: resolved), isDirectory: true)) {
      $0.appendingPathComponent($1)
    }
  }

  init(root: URL) {
    let root = Self.physical(root)
    self.root = root
    let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    self.events = events
    sink = OverlayChannelObservationSink(continuation: continuation, root: root.path)
    state = Mutex(State())
    state.withLock { value in
      // Native callbacks touch only the sink. Keep timer callbacks, which take
      // the state mutex, off the FSEvents queue used during stream shutdown.
      let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
      timer.setEventHandler { [weak self] in self?.timerFired() }
      value.timer = timer
      value.stream = makeStream()
      schedule(&value)
      timer.activate()
    }
  }

  deinit { cancel() }

  func wake() { sink.wake() }

  func setDeadline(_ deadlineUnixMs: Int64?) {
    state.withLock { value in
      guard !value.stopped else { return }
      // A past deadline was already evaluated by the read that just finished.
      // Do not turn an unchanged expired value into an immediate-wakeup loop.
      value.deadlineUnixMs = deadlineUnixMs.flatMap {
        Double($0) / 1000 > Date().timeIntervalSince1970 ? $0 : nil
      }
      if sink.takeRootChange(), let stream = value.stream {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        value.stream = nil
      }
      if value.stream == nil { value.stream = makeStream() }
      schedule(&value)
    }
  }

  func cancel() {
    let resources: (FSEventStreamRef?, DispatchSourceTimer?) = state.withLock { value in
      guard !value.stopped else { return (nil, nil) }
      value.stopped = true
      let resources = (value.stream, value.timer)
      value.stream = nil
      value.timer = nil
      return resources
    }
    resources.1?.cancel()
    if let stream = resources.0 {
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
    }
    sink.continuation.finish()
  }

  private func timerFired() {
    let active = state.withLock { value in
      guard !value.stopped else { return false }
      if DispatchTime.now() >= value.nextSafety { value.nextSafety = .now() + 60 }
      if let deadline = value.deadlineUnixMs,
        Double(deadline) / 1000 <= Date().timeIntervalSince1970
      {
        value.deadlineUnixMs = nil
      }
      schedule(&value)
      return true
    }
    if active { sink.wake() }
  }

  private func schedule(_ value: inout State) {
    let now = DispatchTime.now().uptimeNanoseconds
    let safety = value.nextSafety.uptimeNanoseconds
    var delay = safety > now ? Double(safety - now) / 1_000_000_000 : 0
    if let deadline = value.deadlineUnixMs {
      delay = min(delay, max(0, Double(deadline) / 1000 - Date().timeIntervalSince1970))
    }
    value.timer?.schedule(deadline: .now() + delay, leeway: .milliseconds(5))
  }

  private func makeStream() -> FSEventStreamRef? {
    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(sink).toOpaque(),
      retain: { info in
        guard let info else { return nil }
        _ = Unmanaged<OverlayChannelObservationSink>.fromOpaque(info).retain()
        return info
      },
      release: { info in
        guard let info else { return }
        Unmanaged<OverlayChannelObservationSink>.fromOpaque(info).release()
      }, copyDescription: nil)
    // Watch the parent while the bridge is absent so its creation is a wakeup.
    let watched =
      FileManager.default.fileExists(atPath: root.path)
      ? root : root.deletingLastPathComponent()
    let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
      guard let info else { return }
      let sink = Unmanaged<OverlayChannelObservationSink>.fromOpaque(info).takeUnretainedValue()
      let names = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
      var relevant = false
      for index in 0..<count {
        let path = String(cString: names[index])
        let rootEvent =
          flags[index] & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0
        // Dropped/coalesced events can name "/", outside the selected root.
        // They still require the reader's inventory/cursor reconciliation.
        let rescan =
          flags[index]
          & FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
              | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped) != 0
        guard rescan || rootEvent || path == sink.root || path.hasPrefix(sink.root + "/") else {
          continue
        }
        relevant = true
        let replaced = FSEventStreamEventFlags(
          kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
            | kFSEventStreamEventFlagItemRenamed)
        if rootEvent || (path == sink.root && flags[index] & replaced != 0) { sink.changedRoot() }
      }
      if relevant { sink.wake() }
    }
    guard
      let stream = FSEventStreamCreate(
        nil, callback, &context, [watched.path] as CFArray,
        FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.05,
        FSEventStreamCreateFlags(
          kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
            | kFSEventStreamCreateFlagNoDefer))
    else {
      Self.logger.error("Could not create bridge FSEvents observer; safety wakeup remains armed")
      return nil
    }
    FSEventStreamSetDispatchQueue(stream, queue)
    guard FSEventStreamStart(stream) else {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      Self.logger.error("Could not start bridge FSEvents observer; safety wakeup remains armed")
      return nil
    }
    return stream
  }
}

/// Window presentation only; the reducer continues to own the transcript.
enum OverlayPresentationMode: CaseIterable, Hashable {
  case mini, midi, expanded
}

// View model for the dictation overlay, backed by the redesign hotkey/controller
// bridge (`CodescribeHotkeys` / `CsTranscriptionListener`).
//
// The view talks only to the thin `DictationEngine` protocol below, so #Preview
// renders standalone against seeded view models (`OverlayState.previewListening()`).
//
// TRANSCRIPT MODEL (one-throne bridge semantics):
//   on_transcript_projection → complete Rust-reduced document plus acoustic
//                              receipts; the sole Swift text-admission path.
//   raw preview/correction/final/patch events remain IPC diagnostics and never
//   cross the product-facing listener.
//   on_vad_active → speech start/stop → drives the WaveformView pulse.
//   on_audio_level → capture RMS per block → real waveform amplitude (U22;
//                   closes the old AMPLITUDE GAP — ambient eq is now only the
//                   fallback when no live level arrives).
//   on_no_speech → user-facing reason sideband; projection owns the phase.
//   on_error     → recovery detail sideband; projection owns the phase.

// MARK: - Engine seam (orchestrator injects the real adapter in App.swift)

/// Minimal slice of the controller-backed dictation surface the overlay needs.
/// Kept as a protocol so the view-model + preview compile without a live Rust core.
@MainActor
protocol DictationEngine: AnyObject {
  func setListener(_ listener: CsTranscriptionListener)
  func startRecording(assistive: Bool, language: CsLanguage?) async throws
  func startsInAssistiveMode() -> Bool
  func stopRecording() async throws -> String
  func commitUserRevision(
    sessionId: String, sourceRevision: UInt64, renderedText: String
  ) async throws -> CsUserRevisionResult
  func commitRetranscribeRevision(
    sessionId: String, sourceRevision: UInt64, renderedText: String
  ) async throws -> CsUserRevisionResult
  func commitFormatterRevision(
    sessionId: String, sourceRevision: UInt64, level: FormattingPolicyOption?
  ) async throws -> CsUserRevisionResult
  /// The take's accepted versions and the selected one, read from the Rust
  /// reducer that owns them. Swift keeps no copy it could restore from.
  func documentVersions(sessionId: String) async throws -> CsDocumentVersions
  /// Undo, Redo or a version pick: Rust moves the take's cursor to `step`
  /// under the session/revision CAS. Nothing is transcribed or formatted.
  func navigateDocumentVersion(
    sessionId: String, sourceRevision: UInt64, step: UInt64
  ) async throws -> CsUserRevisionResult
  func isRecording() async -> Bool
  func initModel() async throws
  func isModelLoaded() -> Bool
  func currentOverlayPolicy() -> OverlayPolicySnapshot?
  func cloudRetranscribeConfigured() -> Bool
  func overlayExpandedByDefault() -> Bool
  func setOverlayExpandedByDefault(_ enabled: Bool) -> Bool
  func overlayKeepVisibleBetweenTakes() -> Bool
  func setOverlayKeepVisibleBetweenTakes(_ enabled: Bool) -> Bool
  func overlayAutoFoldSeconds() -> UInt32
  func setOverlayAutoFoldSeconds(_ seconds: UInt32) -> Bool
  func pasteText(text: String) async throws -> CsPasteResult
  func deferText(text: String) async throws -> CsPasteResult
  func copyTaggedTranscript(text: String) async throws
  func pasteTargetAppName() async -> String?
  func sendAssistiveTranscript(text: String) async throws -> Bool
  /// Send a transcript reopened from history to Agent. Unlike
  /// `sendAssistiveTranscript` it never takes the live take's pending
  /// assistive context; route and destination are resolved by Rust.
  func sendArchivedTranscript(text: String) async throws -> Bool
  func lastSessionAudioPath() -> String?
  func sessionAudioPath(sessionId: String) -> String?
  /// Export one word's PCM from the retained take audio as a temp WAV clip
  /// with `padMs` of context on both sides. The sample window is pinned to the
  /// physical occurrence (session + capture epoch), never to word text.
  func wordAudioClip(
    sessionId: String, captureEpoch: UInt64, sampleStart: UInt64, sampleEnd: UInt64,
    padMs: UInt32
  ) throws -> String
  /// One-click Teach from a canvas span through the existing quality path.
  func teachSpan(variant: String, canonical: String, kind: String) throws
    -> CsQualityCommitResult
  func transcribeFile(path: String) async throws -> CsTranscription
  func transcribeTake(sessionId: String, path: String) async throws -> CsTranscription
  /// Production formatter over one revision of a transcript reopened from
  /// history. Rust reads the source from that archive's revision chain and
  /// commits an applied result there; the reducer and the Bus are untouched.
  func formatArchivedTranscript(
    archivePath: String, sourceRevision: UInt64, level: FormattingPolicyOption?
  ) async throws -> CsArchivedFormat
  /// Commit an explicit edit or retranscription of one archive against the
  /// revision the canvas shows. The archived text and audio stay untouched.
  /// `detail` names how a retranscription was produced (its pass).
  func commitArchivedRevision(
    archivePath: String, sourceRevision: UInt64, renderedText: String,
    kind: CsArchiveRevisionKind, detail: String?
  ) async throws -> CsArchivedDocument
  /// Undo, Redo or a version pick on one archive: Rust appends a navigation
  /// receipt selecting accepted version `step` of its revision chain.
  func navigateArchivedVersion(
    archivePath: String, sourceRevision: UInt64, step: UInt64
  ) async throws -> CsArchivedDocument
  func channelRosterSnapshot() async -> [CsChannelRosterState]
  func toggleAgentChannel(digit: UInt8) async throws
  func archiveAgent(request: CsAgentArchiveRequest) async throws -> String
}

extension DictationEngine {
  func archiveAgent(request _: CsAgentArchiveRequest) async throws -> String {
    throw CocoaError(.fileWriteUnknown)
  }
  func cloudRetranscribeConfigured() -> Bool { false }
  func documentVersions(sessionId _: String) async throws -> CsDocumentVersions {
    CsDocumentVersions(sourceRevision: 0, cursor: 0, versions: [])
  }
  func navigateDocumentVersion(
    sessionId _: String, sourceRevision _: UInt64, step _: UInt64
  ) async throws -> CsUserRevisionResult {
    throw NSError(domain: "Transcript versions unavailable", code: 1)
  }
  func commitRetranscribeRevision(
    sessionId: String, sourceRevision: UInt64, renderedText: String
  ) async throws -> CsUserRevisionResult {
    try await commitUserRevision(
      sessionId: sessionId, sourceRevision: sourceRevision, renderedText: renderedText)
  }
  func lastSessionAudioPath() -> String? { nil }
  func sessionAudioPath(sessionId: String) -> String? { nil }
  func wordAudioClip(
    sessionId _: String, captureEpoch _: UInt64, sampleStart _: UInt64, sampleEnd _: UInt64,
    padMs _: UInt32
  ) throws -> String {
    throw NSError(domain: "Word audio unavailable", code: 1)
  }
  func teachSpan(variant _: String, canonical _: String, kind _: String) throws
    -> CsQualityCommitResult
  {
    throw NSError(domain: "Teach unavailable", code: 1)
  }
  func transcribeTake(sessionId _: String, path: String) async throws -> CsTranscription {
    try await transcribeFile(path: path)
  }
  func formatArchivedTranscript(
    archivePath _: String, sourceRevision _: UInt64, level _: FormattingPolicyOption?
  ) async throws -> CsArchivedFormat {
    throw NSError(domain: "Archived transcript formatting unavailable", code: 1)
  }
  func commitArchivedRevision(
    archivePath _: String, sourceRevision _: UInt64, renderedText _: String,
    kind _: CsArchiveRevisionKind, detail _: String?
  ) async throws -> CsArchivedDocument {
    throw NSError(domain: "Archived transcript revisions unavailable", code: 1)
  }
  /// No fallback to `sendAssistiveTranscript`: that path consumes the live
  /// take's context, which an archive send must never do.
  func sendArchivedTranscript(text _: String) async throws -> Bool {
    throw NSError(domain: "Archived transcript delivery unavailable", code: 1)
  }
  func navigateArchivedVersion(
    archivePath _: String, sourceRevision _: UInt64, step _: UInt64
  ) async throws -> CsArchivedDocument {
    throw NSError(domain: "Archived transcript revisions unavailable", code: 1)
  }
  func overlayExpandedByDefault() -> Bool { true }
  func setOverlayExpandedByDefault(_ enabled: Bool) -> Bool { false }
  func overlayKeepVisibleBetweenTakes() -> Bool { false }
  func setOverlayKeepVisibleBetweenTakes(_ enabled: Bool) -> Bool { false }
  func overlayAutoFoldSeconds() -> UInt32 { 10 }
  func setOverlayAutoFoldSeconds(_ seconds: UInt32) -> Bool { false }
  func channelRosterSnapshot() async -> [CsChannelRosterState] { [] }
  func toggleAgentChannel(digit _: UInt8) async throws {
    throw NSError(domain: "Agent channel unavailable", code: 1)
  }
}

/// The kind of take the microphone feeds (`OverlayState.liveTakeMode`).
enum OverlayTakeMode: Equatable, Sendable {
  case dictation
  case agent

  /// The mode's colour on the bar: the brand terracotta or the agent indigo,
  /// the same hues the waveform draws.
  var color: Color {
    switch self {
    case .dictation: CSColor.modeDictation
    case .agent: CSColor.modeAgent
    }
  }
}

/// Paste mode is not part of it: Settings › Shortcuts and the tray cycle own
/// `paste_mode`, and the overlay neither shows nor writes it (Founder direction
/// as relayed in the Codex handoff, Annex A2, 2026-09-29).
struct OverlayPolicySnapshot: Equatable {
  let autoFormatLevel: FormattingPolicyOption
}

/// Value-only rendering model for Rust-owned product status. It deliberately
/// contains no command, Settings route, or transcript field.
struct OverlayPresentationStatus: Equatable {
  let schema: String
  let emittedAt: String
  let sessionId: String?
  let kind: String
  let code: String
  let statusLabel: String
  let headline: String
  let message: String
  let isError: Bool
  let terminal: Bool
  let calibrationVersion: String?
}

/// Where an agent's focus button lands. A Frame pane wins whenever it is known
/// and a compatible `vc-frame` is installed; otherwise the agent's iTerm2 or
/// Terminal.app tab, which the follower selects itself (UI-69); otherwise a
/// Codex agent's thread in the Codex app, which the overlay opens itself
/// through `codex://threads/<id>` (UI-70).
enum OverlayAgentPanelFocusTarget: Equatable, Sendable {
  case frame
  case terminal
  case codexThread

  static func resolve(
    _ hud: OverlayChannelHudProjection?, frameFocusAvailable: Bool
  ) -> OverlayAgentPanelFocusTarget? {
    if frameFocusAvailable, hud?.frameDetected == true { return .frame }
    if hud?.terminalDetected == true { return .terminal }
    if hud?.codexThreadUrl != nil, hud?.codexThreadLocal == true { return .codexThread }
    return nil
  }

  /// A Codex Cloud thread and no other destination: the Codex app's local
  /// store cannot open its link ("no rollout found"), so the button rests
  /// greyed and says where the thread lives instead.
  static func isCodexCloudThread(
    _ hud: OverlayChannelHudProjection?, frameFocusAvailable: Bool
  ) -> Bool {
    resolve(hud, frameFocusAvailable: frameFocusAvailable) == nil
      && hud?.codexThreadUrl != nil && hud?.codexThreadLocal == false
  }

  /// Frame and terminal focus are carried out by the agent's follower; the
  /// Codex app opens a thread link with no follower at all.
  var needsLiveFollower: Bool { self != .codexThread }

  var help: String {
    switch self {
    case .frame:
      String(localized: "Focus agent panel in Frame", comment: "Frame focus button help")
    case .terminal:
      String(
        localized: "Show the agent's terminal tab",
        comment: "Terminal focus button help: brings the agent's iTerm2 or Terminal tab to front")
    case .codexThread:
      String(
        localized: "Show the agent's Codex thread",
        comment: "Codex focus button help: opens the agent's thread in the ChatGPT (Codex) app")
    }
  }

  var requestingText: String {
    switch self {
    case .frame:
      String(localized: "Opening panel in Frame…", comment: "Frame focus in flight")
    case .terminal:
      String(localized: "Opening the agent's terminal…", comment: "Terminal focus in flight")
    // Never shown: the overlay opens the link at once and answers directly.
    case .codexThread: help
    }
  }

  var succeededText: String {
    switch self {
    case .frame:
      String(localized: "Focused in Frame")
    case .terminal:
      String(
        localized: "Terminal tab shown",
        comment: "Terminal focus result: the agent's tab is in front")
    case .codexThread:
      String(
        localized: "Codex thread opened",
        comment: "Codex focus result: the ChatGPT (Codex) app opened the agent's thread")
    }
  }

  var timeoutText: String {
    switch self {
    case .frame:
      String(
        localized: "No response from agent panel in Frame.",
        comment: "Frame focus result: timeout")
    case .terminal:
      String(
        localized: "No response from the agent's terminal.",
        comment: "Terminal focus result: timeout")
    // Opening a link waits for nobody, so it cannot time out.
    case .codexThread: failureText
    }
  }

  var failureText: String {
    switch self {
    case .frame:
      String(localized: "Could not focus panel in Frame")
    case .terminal:
      String(
        localized: "Could not show the agent's terminal tab",
        comment: "Terminal focus result: generic failure")
    case .codexThread:
      String(
        localized: "Could not open the agent's Codex thread",
        comment: "Codex focus result: macOS did not open the codex:// link")
    }
  }

  /// Help of the greyed button of a Codex Cloud thread.
  static var codexCloudThreadHelp: String {
    String(
      localized: "Codex Cloud thread: open it in ChatGPT",
      comment: "Codex focus button help: a Codex Cloud thread the desktop app cannot open")
  }
}

/// Immediate (<1 frame) and receipt-reconciled UI state for an agent panel focus
/// request (`codescribe.agent-panel-focus.v1` → `codescribe.agent-panel-focus-result.v1`).
struct OverlayAgentPanelFocusState: Equatable, Sendable {
  enum Phase: Equatable, Sendable {
    case requesting
    case activating
    case succeeded
    case failed
  }

  let requestID: String
  let owner: OverlayConversationOwner
  var phase: Phase
  var statusText: String
  var updatedAt: Date
  /// The destination the request was sent for; the receipt may name a
  /// different one when the follower's knowledge moved meanwhile.
  var target: OverlayAgentPanelFocusTarget = .frame

  var isRequesting: Bool { phase == .requesting || phase == .activating }
  var isSucceeded: Bool { phase == .succeeded }
  var isFailed: Bool { phase == .failed }
}

/// One superseded take, retained as a single identity-associated unit.
///
/// Retention used to be two disconnected slots — a projection and a draft
/// string — with no production reader and no association between them, so a
/// third capture could clear the draft while the projection still described the
/// take that authored it. Identity, document and unsent edit now move together
/// or not at all.
///
/// The identity is Rust's: a take with no observed projection has no session id
/// and is therefore not retained, rather than retained under a minted one.
struct OverlaySupersededTake: Equatable, Identifiable {
  /// Rust's session identity for a projected take; nil for an archive.
  let sessionId: String?
  /// The transcript reopened from history this work belongs to. Its path is
  /// the archive owner's identity and `reducerRevision` is then the archive
  /// revision the draft was written against.
  let archive: OverlaySupersededArchive?
  /// The last authoritative document Rust projected for this session.
  let renderedText: String
  let reducerRevision: UInt64
  /// The user's uncommitted edit at the capture boundary, when it differed from
  /// `renderedText`. `nil` means nothing was unsaved — the document itself is
  /// still ledger-authoritative and reproducible.
  let unsavedDraft: String?
  /// Set when `unsavedDraft` is an archive retranscription the chain did not
  /// accept, byte for byte: a retry keeps its retranscribe provenance.
  let generated: OverlayArchiveGeneratedWork?

  var id: String {
    if let archive { return "archive:\(archive.path)#\(reducerRevision)" }
    return "\(sessionId ?? "")#\(reducerRevision)"
  }
  var hasUnsavedEdits: Bool { unsavedDraft != nil }
  /// What an explicit recovery hands back: the user's own edit when one was
  /// unsaved, otherwise the projected document.
  var recoverableText: String { unsavedDraft ?? renderedText }

  init(sessionId: String, renderedText: String, reducerRevision: UInt64, unsavedDraft: String?) {
    self.sessionId = sessionId
    archive = nil
    self.renderedText = renderedText
    self.reducerRevision = reducerRevision
    self.unsavedDraft = unsavedDraft
    generated = nil
  }

  init(
    archive: OverlaySupersededArchive, renderedText: String, revision: UInt64,
    unsavedDraft: String, generated: OverlayArchiveGeneratedWork? = nil
  ) {
    sessionId = nil
    self.archive = archive
    self.renderedText = renderedText
    reducerRevision = revision
    self.unsavedDraft = unsavedDraft
    self.generated = generated?.text.utf8.elementsEqual(unsavedDraft.utf8) == true ? generated : nil
  }
}

/// Which archived transcript a retained edit was written for.
struct OverlaySupersededArchive: Equatable {
  let path: String
  let recordedAt: Date
  /// The archive as the canvas showed it when the work was set aside, so a
  /// recovery can put the work back on that archive rather than on a
  /// clipboard. Nil only when no canvas source is known.
  var source: OverlayArchivedTranscript? = nil
}

/// Words a retranscription of one archive produced that its chain has not
/// accepted yet. While the draft stays byte-equal to `text`, committing it is
/// still that retranscription; any human change makes it a user edit.
struct OverlayArchiveGeneratedWork: Equatable {
  let text: String
  let sourceRevision: UInt64
  /// How the words were produced, recorded as the revision's detail.
  let detail: String
}

/// How a sibling presentation status addresses the receiver's current capture.
///
/// The producer states this, it is never guessed: `PresentationStatusProjection`
/// carries `session_id: Option<String>` and a typed `kind`
/// (`app/presentation/status_projection.rs`). `admission_refused` is a capture
/// lifecycle verdict — with the refused session when one exists, without it when
/// the refusal happened before a session did. The two calibration outcomes carry
/// no session by construction: they are Settings-owned microphone results, so
/// letting one release a live capture would be minting capture identity for an
/// event that has none.
enum OverlayStatusAddressing: Equatable {
  /// Addressed to the capture the receiver is showing (or to the one it just
  /// optimistically opened). Presents and releases exactly as before.
  case currentCapture
  /// A known retired session's delayed status. It may not touch the successor.
  case retiredSession
  /// A status with no capture identity, arriving while a capture is in flight.
  /// The card is still product truth; the capture is not its to end.
  case foreignToLiveCapture
}

/// Presentation phase supplied by the reducer-owned projection. Swift parses
/// the wire value but never derives a phase from text, callbacks, or seals.
enum OverlayMode: String, Equatable {
  case listening
  case finalizing
  case formatted
  /// The lifecycle settled with usable words whose acoustic coverage the
  /// ledger refused. It is its own terminal outcome, not a dialect of the
  /// other two: `formatted` would claim a seal that was never recorded, and
  /// `error` would claim the words are lost when they are on the canvas.
  /// Producer: `TranscriptProjectionPhase::CoverageRefused`.
  case coverageRefused = "coverage_refused"
  case noSpeech = "no_speech"
  case error
}

/// A user command emitted by the overlay rail. The rail decides only which
/// projected commands to paint; this value crosses the view/state seam without
/// carrying a second copy of reducer or delivery policy.
/// Retranscribe pass picked on the dock. Path prefixes are the bridge contract
/// (`bridge/src/recording.rs` `split_retranscribe_path`).
enum OverlayRetranscribePass: String, CaseIterable, Identifiable {
  case fullHq = "hq"
  case cloud = "cloud"

  var id: String { rawValue }

  var pathPrefix: String { "\(rawValue):" }

  var visibleName: String {
    switch self {
    case .fullHq: String(localized: "Full HQ file pass")
    case .cloud: String(localized: "Cloud pass")
    }
  }

  var help: String {
    switch self {
    case .fullHq:
      String(localized: "Full local Whisper file pass over the last session audio")
    case .cloud: String(localized: "Cloud STT pass over the last session audio")
    }
  }
}

enum OverlayIntent: String, Equatable, Hashable, CaseIterable {
  case startRecording = "start-recording"
  case finish
  case commitRevision = "commit-revision"
  case discardRevision = "discard-revision"
  case copy
  case insertPaste = "insert-paste"
  case retranscribe
  /// Select the version before the current one in Rust's linear history:
  /// format, retranscription and committed edit alike. Saved bytes only.
  case undo
  /// Select the version after the current one, while one exists.
  case redo
  case format
  case sendToAgent = "send-to-agent"
  /// Hand one retained superseded take back to the user, or drop it on an
  /// explicit acknowledgement. These are the only two commands on the rail the
  /// reducer does not project: retained work is presentation-local by
  /// construction, because the bytes it protects are an edit Rust never saw.
  case recoverSuperseded = "recover-superseded"
  case discardSuperseded = "discard-superseded"
  case close
}

/// The sole cross-thread ingress into the overlay. UniFFI callbacks enqueue
/// values here; one main-actor consumer applies them in arrival order.
enum OverlayListenerEvent: Sendable {
  case transcriptProjection(CsTranscriptProjectionEvent)
  case presentationStatus(CsPresentationStatusEvent)
  case compactProjection(CsCompactProjection)
  case recordingPreparing
  case recordingStarted
  case recordingStopped
  case recordingFinalising
  case sessionFinalised
  case vadActive(Bool)
  case audioLevel(Float)
  case noSpeech(String)
  case error(String)
}

/// A value-only callback adapter. Its immutable continuation is Sendable, so
/// the class needs no unchecked promise about actor isolation.
final class DictationListener: CsTranscriptionListener {
  private let continuation: AsyncStream<OverlayListenerEvent>.Continuation

  init(continuation: AsyncStream<OverlayListenerEvent>.Continuation) {
    self.continuation = continuation
  }

  func onTranscriptProjection(event: CsTranscriptProjectionEvent) {
    continuation.yield(.transcriptProjection(event))
  }

  func onPresentationStatus(event: CsPresentationStatusEvent) {
    continuation.yield(.presentationStatus(event))
  }

  func onCompactProjection(event: CsCompactProjection) {
    continuation.yield(.compactProjection(event))
  }

  func onRecordingPreparing() {
    continuation.yield(.recordingPreparing)
  }
  func onRecordingStarted() {
    continuation.yield(.recordingStarted)
  }
  func onRecordingStopped() {
    continuation.yield(.recordingStopped)
  }
  func onRecordingFinalising() {
    continuation.yield(.recordingFinalising)
  }
  func onSessionFinalised(sessionId: String, layerSummary: CsLayerSummary) {
    continuation.yield(.sessionFinalised)
  }
  func onVadActive(active: Bool) {
    continuation.yield(.vadActive(active))
  }
  func onAudioLevel(rms: Float) {
    continuation.yield(.audioLevel(rms))
  }
  func onNoSpeech(reason: String) {
    // Route the reason into the dedicated no-speech OUTCOME (a persistent
    // body + Close), not a transient toast that fades and leaves an empty
    // editable FINAL behind. `applyNoSpeech` maps the reason to a user-facing
    // notice (genuine silence vs. quality-gate rejection).
    continuation.yield(.noSpeech(reason))
  }
  func onError(message: String) {
    continuation.yield(.error(message))
  }
}

@MainActor
@Observable
final class OverlayState {

  // MARK: Published state
  private(set) var transcriptMode = "dictation"
  private(set) var mode: OverlayMode = .listening
  var formattedText: String {
    guard let projection = latestTranscriptProjection else { return "" }
    return projection.reducerAction == "derived_projection"
      ? projection.deliveryText ?? projection.renderedText : projection.renderedText
  }
  /// A6 uncertain-word spans from the reducer projection (UTF-16 ranges into
  /// `formattedText`). The overlay stays a pure projection: classification
  /// happened in Rust; `canvasUncertainWords` maps them onto the canvas.
  var uncertainSpans: [CsUncertainSpan] { latestTranscriptProjection?.uncertainSpans ?? [] }
  /// View-local editor payload. It is never delivery or transcript truth; only
  /// `formattedText`, repainted from the Rust projection, feeds downstream
  /// actions. The canvas paints it while a completed take is under review.
  var revisionDraft = ""
  /// True while the canvas is being edited. Native selection can also hold
  /// keyboard focus without entering an edit.
  private(set) var isEditingTranscript = false
  private(set) var revision: UInt64 = 0
  private(set) var revisionCommitPending = false
  private(set) var revisionCommitError: String?
  private(set) var formatterCommitPending = false
  private(set) var formatterError: String?
  private(set) var maxPreparationError: String?
  private(set) var transcriptStorageError: String?
  /// Rust's linear history of this take as last read, with its session.
  /// Read-only: navigation sends a step, never these bytes.
  private(set) var documentVersions: CsDocumentVersions?
  @ObservationIgnored private var documentVersionsSessionId: String?
  /// Fence for versions reads: only the newest request may land.
  @ObservationIgnored private var documentVersionsReadGeneration: UInt64 = 0
  /// One Undo/Redo/version pick in flight; a second is refused until the
  /// projection that answers it arrives.
  private(set) var pendingNavigation: OverlayPendingNavigation?
  /// One live pass owns its ticket until both the commit ACK and its
  /// authenticated projection arrive. A new take drops the whole ticket.
  private var retranscribeTicket: OverlayRetranscribeTicket?
  @ObservationIgnored private var retranscribeTickets: UInt64 = 0
  var retranscribePending: Bool { retranscribeTicket != nil }
  /// A transcript reopened from history. While set it owns the canvas and
  /// every canvas action; the projected take behind it keeps its own state.
  private(set) var archivedTranscript: OverlayArchivedTranscript?
  /// Editor payload for the archive, the twin of `revisionDraft`.
  private var archiveDraft = ""
  /// The unaccepted retranscription `archiveDraft` was filled with, if any.
  @ObservationIgnored private var archiveGeneratedWork: OverlayArchiveGeneratedWork?
  private(set) var archiveActionPending = false
  private(set) var archiveActionError: String?
  /// Fence for archive presentation: bumped on every open, leave and action,
  /// so a late result can only repaint the archive request that started it.
  /// It fences painting only; Rust's revision chain owns what was accepted.
  @ObservationIgnored private var archiveGeneration: UInt64 = 0
  /// Admission ticket for history opens. A read that finishes after a newer
  /// request, a dismissed list, a close or a new take holds a stale ticket.
  @ObservationIgnored private var historyOpenAdmission: UInt64 = 0
  @ObservationIgnored private var chromeBehindArchive: OverlayProjectedChrome?
  private(set) var userRevisionProvenance: String?
  private(set) var canPaste = false
  private(set) var canInsert = false
  private(set) var canCopy = false
  private(set) var canRetranscribe = false
  private(set) var canFormat = false
  private(set) var canSendToAgent = false
  private(set) var terminal = false
  var vadActive: Bool = false  // drives the WaveformView pulse
  /// Live capture level for the waveform. NOT on purpose — the
  /// waveform's TimelineView reads it every frame; see `AudioLevelMeter`.
  let levelMeter = AudioLevelMeter()
  /// Distinguishes a measured microphone feed from the explicit ambient
  /// fallback used by legacy/disconnected engines before any RMS arrives.
  private(set) var hasMeasuredAudioLevel = false
  var audioReady: Bool = false  // recorder confirmed; STT/VAD may still be warming
  var warmingUp: Bool = false  // true after user intent, before audio/VAD proves life
  /// Stop is in flight. This is a controller/lifecycle guard only; visible phase
  /// and waveform presentation come from the projection's `phase` field.
  var transcribing: Bool = false
  var toast: String?  // transient error notice
  /// Shared with the tray. The footer chip reads it, so the notice stays up
  /// for the whole live take even though take start clears `toast` and
  /// `presentationStatus`.
  let readiness: TranscriptionReadinessStore
  /// The blocker the controller named for the capture now starting. Its
  /// `transcription_unavailable` is published before the capture's `started`
  /// on the same ordered stream, so the first `started` knows whether this
  /// take was admitted under a blocker.
  ///
  /// It lives only from that status to the end of the take it names, and is
  /// cleared at the three places a take is settled or let go:
  /// - `settleTranscriptionReadinessForStartedTake()`, the take's first
  ///   `started`;
  /// - `finishControllerRecording()`, a stop;
  /// - `abortRecordingSession()`, every abandonment (warm-up watchdog, start
  ///   failure, engine error, terminal error, a status or transcript terminal
  ///   that ends the capture), and `close()`.
  /// None of them runs between the status and that take's `started`. Take
  /// start (`preparing`) does not clear it, because the status may land on
  /// either side of `preparing`; nor can it be keyed to the status's session
  /// id, because the lifecycle callbacks carry none.
  @ObservationIgnored private var startingTakeTranscriptionBlocker: String?
  var errorMessage: String?
  /// Engine failure text is secondary detail, never the primary footer copy.
  private(set) var errorDiagnosticDetail: String?
  private(set) var errorFooterSummary = String(localized: "Transcription failed")
  /// History of the controller's started callback for this capture generation.
  /// Preparing is intent only; Stop and abort must not erase a confirmed start.
  private(set) var captureDidStart = false
  private(set) var currentTakeAudioAvailable = false
  private(set) var presentationStatus: OverlayPresentationStatus?
  private(set) var compactProjection: CsCompactProjection?
  private(set) var errorLifecycleDetail =
    String(localized: "No transcript was delivered.")
  /// Standing explanation for a take whose terminal seal the ledger refused,
  /// independently of measured coverage. Non-nil while the terminal projection carried
  /// `coverage_refused`, so the surface cannot outlive the fact it describes.
  ///
  /// It is a notice, never a document: it holds no transcript bytes, cannot
  /// be delivered, and does not touch `formattedText`. The words themselves
  /// stay exactly where the reducer put them — on the canvas.
  private(set) var coverageRefusalNotice: String?
  /// Prompt-free policy snapshot from C02's persisted settings owner. These
  /// values are replaced only by a fresh engine read, never by optimistic UI.
  private(set) var cloudRetranscribeConfigured = false
  private(set) var autoFormatLevel: FormattingPolicyOption = .correction
  /// Serving-engine label latched once per session. Rendering never performs
  /// settings I/O or a UniFFI read.
  private(set) var engineChip = "not yet served"
  /// Lifecycle evidence that the final pass is active. It never selects a
  /// presentation phase; the reducer projection owns that field.
  var isFinalPass: Bool = false
  /// Human-facing notice shown in the `.noSpeech` outcome body. Set when a
  /// session finalizes without usable text; refined by `on_no_speech`'s reason
  /// so VAD silence and quality-gate rejection read differently.
  var noSpeechNotice: String = OverlayState.defaultNoSpeechNotice
  private(set) var indicatorMode: CsIndicatorMode = .hold

  // MARK: Session capture clock (UI_DIVERGENCE_AUDIT pkt 5 — overlay timer)
  /// Monotonic uptime stamp of the moment capture began for the open session.
  /// The overlay's live `00:00` counter derives from this: the user's absolute
  /// reference for audio sync, transcription lag, and stream drift.
  private(set) var captureStartedAtUptime: TimeInterval?
  /// Freeze stamp — set when capture stops (Finish / native release / abort) so
  /// the counter halts at the session's true duration instead of ticking
  /// through the final pass.
  private(set) var captureEndedAtUptime: TimeInterval?
  /// The clock was started by the dictation lifecycle. An agent channel take
  /// runs the same counter without ever entering that lifecycle, so its stamps
  /// must not read as a dictation awaiting its text.
  private(set) var captureClockIsDictation = false

  // MARK: Panel placement (persisted; the window orchestrator repositions live)
  /// Anchored placement: one of six screen anchors, applied on every show().
  /// Picking an anchor exits free motion — the pick's intent is "go there".
  var placementAnchor: OverlayAnchor = OverlayPlacement.anchor {
    didSet {
      guard placementAnchor != oldValue else { return }
      OverlayPlacement.anchor = placementAnchor
      freeMotion = false
      onPlacementChanged?()
    }
  }
  /// Free motion: the panel keeps (and restores) wherever the user dragged it.
  private(set) var freeMotion: Bool = OverlayPlacement.freeMotion {
    didSet {
      guard freeMotion != oldValue else { return }
      OverlayPlacement.freeMotion = freeMotion
    }
  }
  /// Wired by the orchestrator: re-derive the visible panel's origin now.
  var onPlacementChanged: (() -> Void)?

  /// A menu selection is an immediate positioning command, including when the
  /// user chooses the already-selected anchor to leave Free motion.
  func selectPlacementAnchor(_ anchor: OverlayAnchor) {
    if placementAnchor != anchor {
      placementAnchor = anchor
    } else {
      freeMotion = false
      onPlacementChanged?()
    }
  }

  /// Free motion starts from the panel's current/restored origin; subsequent
  /// windowDidMove callbacks persist every user drag.
  func selectFreeMotion() {
    freeMotion = true
    onPlacementChanged?()
  }

  /// The header menu's Free motion switch: on is `selectFreeMotion()`, off
  /// returns the panel to the last chosen anchor.
  func setFreeMotion(_ on: Bool) {
    if on {
      selectFreeMotion()
    } else {
      selectPlacementAnchor(placementAnchor)
    }
  }

  /// The place the header menu checks: the chosen anchor while Free motion
  /// is off, none while it is on, so the menu's seven placement items carry
  /// exactly one checkmark (Monika, 2026-11-07). The anchor itself stays
  /// remembered under Free motion; turning Free motion off returns there.
  func placementChecked(_ anchor: OverlayAnchor) -> Bool {
    !freeMotion && placementAnchor == anchor
  }

  /// The window already reached this point through a user drag. Save its origin
  /// for an explicit Free motion choice while preserving the selected anchor.
  func recordUserDrag(at origin: NSPoint) {
    OverlayPlacement.persistOrigin(origin)
    userDraggedOverlay()
  }

  // MARK: Injected collaborators (all optional so #Preview renders standalone)
  /// The recording core. Injected by the orchestrator. Do NOT instantiate here.
  var engine: DictationEngine?
  /// Handoff to the agent surface — wired by the orchestrator (routes the text
  /// into AgentChat, which streams it through `CodescribeAgent.streamReply`).
  var onSendToAgent: ((String) -> Void)?
  var onContinueMaxConsultation: ((String) -> Bool)?
  /// Dismiss the floating window when the overlay's own lifecycle ends
  /// (auto-hide, warmup watchdog, agent delivery) — wired by the orchestrator,
  /// which keeps an open agent channel on screen against it.
  var onClose: (() -> Void)?
  /// The human Close intent (the brand dot) — wired by the orchestrator to a
  /// dismissal that no automatic visibility rule can veto.
  var onCloseIntent: (() -> Void)?
  /// Window chrome only: folding never ends capture or creates text edits.
  /// Leaving an edited canvas uses its existing commit-on-blur path.
  private(set) var presentationMode: OverlayPresentationMode = .mini
  var isCollapsed: Bool { presentationMode != .expanded }
  var isMini: Bool { presentationMode == .mini }
  private(set) var expandedByDefault = true
  private(set) var keepVisibleBetweenTakes = false
  /// Seconds before an expanded overlay folds. `0` means never. Absence of a
  /// saved choice is 10, the same interval `OverlayAutoCollapse.idleSeconds` names.
  private(set) var autoFoldSeconds: UInt32 = 10
  private(set) var expansionPreferenceError: String?
  @ObservationIgnored var onPresentationModeChanged: ((OverlayPresentationMode) -> Void)?
  /// The window's morph duration for the current change, written by the panel
  /// inside `onPresentationModeChanged` so the header cross-fade matches it.
  @ObservationIgnored var presentationMorphDuration: TimeInterval =
    DictationOverlayWindow.presentationDuration
  /// The automatic return while its morph is still on screen: the compact
  /// form it folds to, the drawer it closed and when the window lands.
  @ObservationIgnored private var automaticFoldInFlight:
    (mode: OverlayPresentationMode, agentMonitor: Bool, landsAt: TimeInterval)?
  /// The preview control opens dictation directly from either compact layout.
  /// Folding leaves capture, transcript and conversation drafts untouched.
  func toggleCollapsed() {
    switch presentationMode {
    case .mini, .midi: showTranscription()
    case .expanded: setPresentationMode(.mini)
    }
  }

  /// A still click on the header's free background. Each layout owns its
  /// answer (`OverlayLayoutContract`), so one layout's decision never
  /// rewrites another's.
  /// Belka (Monika, 2026-11-04, bus brief §12.1): mini opens the bar and the
  /// bar folds back to mini, round and round; the window is never opened
  /// from here, and from the window a header click returns to the bar.
  /// Klasyczny and Fiszki (Maciej, 2026-11-06): a click on the collapsed
  /// overlay opens the window on its last full view, and a click on the
  /// window's header returns to the compact form the window replaced.
  func advancePresentationFromHeader() {
    let contract = layoutContract
    switch presentationMode {
    case .mini, .midi:
      if contract.collapsedClickOpensWindow {
        setPresentationMode(.expanded)
      } else {
        setPresentationMode(presentationMode == .mini ? .midi : .mini)
      }
    case .expanded:
      if contract.windowHeaderClickRestoresCompactForm {
        setPresentationMode(
          windowContentSurface == .agents ? .mini : (autoCollapse.restoreMode ?? .mini))
      } else {
        setPresentationMode(.midi)
      }
    }
  }

  func requestHeaderRecording(_ intent: OverlayIntent) {
    if intent == .startRecording { selectConversation(nil) }
    relayIntent(intent)
  }

  /// The user's choice (controls, resize gesture, explicit window entry).
  /// Choosing expanded remembers the compact form it replaced and arms the
  /// idle return, the same as an automatic expansion. Choosing mini or midi
  /// forgets that return. A fold the user chose is not undone by the pointer.
  func setPresentationMode(_ mode: OverlayPresentationMode) {
    applyPresentationMode(mode, cause: .user)
  }

  /// A titled window of this app became key. Only an expanded panel folds to
  /// midi, through the one presentation write, which also forgets a pending
  /// automatic return. Mini and midi stay as they are.
  func yieldToAppWindow() {
    // Focus entering another app window is an automatic fold, not the human
    // choosing Compact. Never must also exclude this non-timer path.
    guard autoFoldSeconds > 0, presentationMode == .expanded else { return }
    applyPresentationMode(isVerticalIntercom ? .mini : .midi, cause: .automatic)
  }

  /// The one presentation write. Any expansion to `.expanded` remembers the
  /// compact form it replaced — midi, when the panel was already expanded and
  /// had no memo — and receives a fresh idle interval, which also invalidates
  /// any wake armed for its predecessor. A write to mini or midi forgets the
  /// return. Never (`autoFoldSeconds == 0`) records the memo and arms nothing.
  private func applyPresentationMode(
    _ mode: OverlayPresentationMode, cause: OverlayPresentationCause
  ) {
    let expanding = mode == .expanded
    OverlayPresentationTrace.shared.record(
      .modeRequested, from: presentationMode, mode: mode,
      note: (cause == .user ? "user" : "automatic") + (presentationMode == mode ? " same" : ""))
    // Any later presentation write supersedes a fold that could be undone.
    automaticFoldInFlight = nil
    if expanding {
      if windowContentSurface == .agents, selectedConversationID == nil {
        showsAgentMonitor = true
      }
      autoCollapse.noteExpansion(from: presentationMode)
    } else {
      autoCollapse.forget()
    }
    if presentationMode != mode {
      presentationMode = mode
      if mode != .expanded {
        showsAgentMonitor = false
        // A hosted chooser lives on the Intercom, not on this panel's form.
        if agentChooserHost == nil { endAgentChoosing() }
      }
      onPresentationModeChanged?(mode)
    }
    if expanding {
      autoCollapse.suspend()
      noteAutoCollapseActivity()
    } else {
      releaseAutoHideAwaitingCollapse()
    }
  }

  /// An expanded panel still owes its return to the remembered compact form,
  /// and a deadline can still come: the terminal hide must not close the full
  /// panel before it. Never arms nothing, so it must not wait.
  private var autoCollapsePending: Bool {
    autoFoldSeconds > 0 && autoCollapse.restoreMode != nil && presentationMode == .expanded
  }

  /// The return happened, or a manual choice or a lost memo cancelled it. A
  /// hide that waited for it gets an ordinary countdown, with every auto-hide
  /// guard re-checked, unless a successor capture took over meanwhile.
  private func releaseAutoHideAwaitingCollapse() {
    guard let generation = autoHideAwaitingCollapse else { return }
    autoHideAwaitingCollapse = nil
    guard generation == captureGeneration else { return }
    restartAutoHideCountdown()
  }

  /// Native input belongs to the existing idle clock. A key received while an
  /// automatic fold is still moving restores the same expanded surface first.
  func noteOverlayInputActivity() {
    undoAutomaticFoldInFlight()
    noteAutoCollapseActivity()
  }

  /// Fresh transcript, presentation activity or the end of an interaction.
  /// While an interaction holds the panel, the deadline is dropped instead;
  /// the end of that interaction calls here again for a full interval.
  /// Unchanged polls and repaints do not reach this method.
  func noteAutoCollapseActivity() {
    autoCollapse.baseIdleSeconds = TimeInterval(autoFoldSeconds)
    guard autoFoldSeconds > 0 else {
      autoCollapse.suspend()
      return
    }
    guard autoCollapse.restoreMode != nil, presentationMode == .expanded else { return }
    if autoCollapseInteractionHeld {
      autoCollapse.suspend()
    } else {
      autoCollapse.restartDeadline(
        after: selectedReplyReadingSeconds ?? TimeInterval(autoFoldSeconds))
    }
  }

  /// The panel left the screen. A wake armed while it was shown cannot act;
  /// the memo survives, so the next automatic expansion still knows the form.
  func suspendAutoCollapse() {
    autoCollapse.suspend()
  }

  /// The compact form a pending fold returns to, if any.
  var autoCollapseRestoreMode: OverlayPresentationMode? { autoCollapse.restoreMode }
  var autoCollapseDeadline: TimeInterval? { autoCollapse.deadline }

  /// Window-side holds for folding and hiding (hidden panel, resize or drag,
  /// open menu or popover). Standalone states have none.
  @ObservationIgnored var autoCollapseExternalHold: () -> Bool = { false }

  var presentationInteractionHeld: Bool {
    isPointerHovering || autoCollapseExternalHold()
  }

  /// Entering a native menu suspends dismissal; its final close starts the
  /// full interval again, just like leaving the panel with the pointer.
  func presentationInteractionDidChange() {
    restartAutoHideCountdown()
  }

  /// Reading time comes from the canonical text actually selected on screen.
  /// At 180 words/minute a long reply is not folded on the chosen idle base.
  /// The base is the floor: reading time never shortens it. Never has no
  /// interval. No receipt or document is marked read by this estimate.
  private var selectedReplyReadingSeconds: TimeInterval? {
    guard autoFoldSeconds > 0, !showsAgentMonitor,
      let message = selectedConversation?.messages.last, message.kind == .reply
    else { return nil }
    return max(
      TimeInterval(autoFoldSeconds),
      Double(message.text.split(whereSeparator: \.isWhitespace).count) / 3)
  }

  /// Synthesis/waiting and playback are presentation activity until their
  /// canonical ticket becomes terminal. Mirrors and polls add no timer.
  private var selectedReplyPlaybackActive: Bool {
    guard !showsAgentMonitor, let selectedConversation else { return false }
    return selectedConversation.replyPlaybackActive
  }

  /// Editing, an uncommitted draft, the pointer over the panel, the focused
  /// composer, a live capture and reply playback are active interactions.
  private var autoCollapseInteractionHeld: Bool {
    isEditingTranscript || isRevisionDraftDirty || presentationInteractionHeld
      || composerEditorActive || activeCaptureOwnsPresentation || channelAudioCaptureActive
      || selectedReplyPlaybackActive
  }

  private func autoCollapseDeadlineReached() {
    guard presentationMode == .expanded, let restore = autoCollapse.restoreMode else {
      autoCollapse.forget()
      releaseAutoHideAwaitingCollapse()
      return
    }
    guard !autoCollapseInteractionHeld else {
      autoCollapse.suspend()
      return
    }
    let agentMonitor = showsAgentMonitor
    applyPresentationMode(restore, cause: .automatic)
    // The panel wrote this fold's duration while the mode changed.
    automaticFoldInFlight = (restore, agentMonitor, nowProvider() + presentationMorphDuration)
  }

  /// Founder, 2026-10-15: entering the overlay while it folds itself brings
  /// back the form it had before the fold and arms its idle return again. The
  /// expansion is automatic once more, so the hover holds it and leaving
  /// starts a full interval. A fold the user chose is never undone.
  private func undoAutomaticFoldInFlight() {
    guard let fold = automaticFoldInFlight else { return }
    automaticFoldInFlight = nil
    guard presentationMode == fold.mode, nowProvider() < fold.landsAt else { return }
    applyPresentationMode(.expanded, cause: .automatic)
    showsAgentMonitor = fold.agentMonitor && !agentListPinned
  }

  func clearPointerHover() {
    isPointerHovering = false
  }

  /// The menu toggle alone persists the take-start preference.
  func setExpandedByDefault(_ expanded: Bool) {
    guard let engine, engine.setOverlayExpandedByDefault(expanded) else {
      expansionPreferenceError = String(localized: "Couldn't save overlay preference")
      return
    }
    expansionPreferenceError = nil
    applyPreferredExpansion()
  }

  /// The menu toggle is the user's choice; a take start is automatic.
  private func applyPreferredExpansion(forTake: Bool = false) {
    guard let engine else { return }
    expandedByDefault = engine.overlayExpandedByDefault()
    applyPresentationMode(
      expandedByDefault ? .expanded : (forTake && !isVerticalIntercom ? .midi : .mini),
      cause: forTake ? .automatic : .user)
  }

  /// The menu's auto-fold choice. A refused or failed write leaves the interval
  /// alone and surfaces the same preference error as the other overlay toggles.
  /// Success re-arms a running deadline at the new base, or drops it for Never
  /// and releases a terminal hide that was waiting on a fold.
  func setAutoFoldSeconds(_ seconds: UInt32) {
    guard let engine, engine.setOverlayAutoFoldSeconds(seconds) else {
      expansionPreferenceError = String(localized: "Couldn't save overlay preference")
      return
    }
    expansionPreferenceError = nil
    autoFoldSeconds = engine.overlayAutoFoldSeconds()
    autoCollapse.baseIdleSeconds = TimeInterval(autoFoldSeconds)
    autoCollapse.suspend()
    if autoFoldSeconds == 0 {
      releaseAutoHideAwaitingCollapse()
    } else {
      noteAutoCollapseActivity()
    }
  }

  func setKeepVisibleBetweenTakes(_ enabled: Bool) {
    guard let engine, engine.setOverlayKeepVisibleBetweenTakes(enabled) else {
      expansionPreferenceError = String(localized: "Couldn't save overlay preference")
      return
    }
    expansionPreferenceError = nil
    let pinWasHolding = pinKeepsOverlayVisible
    keepVisibleBetweenTakes = engine.overlayKeepVisibleBetweenTakes()
    onPinChanged?()
    if pinKeepsOverlayVisible {
      pinReleaseArmed = false
      cancelAutoHide()
    } else if terminal {
      if pinWasHolding { pinReleaseArmed = true }
      restartAutoHideCountdown()
    }
  }
  @ObservationIgnored var onRecordingPreparing: (() -> Void)?
  @ObservationIgnored var onRecordingStarted: (() -> Void)?
  @ObservationIgnored var onRecordingStopped: (() -> Void)?
  @ObservationIgnored var onPresentationStatus: (() -> Void)?
  /// Presentation-only invalidation seam. The window controller may use the
  /// already-admitted projection to grow its canvas; no transcript bytes leave
  /// this passive overlay boundary.
  @ObservationIgnored var onTranscriptPresentationChanged: (() -> Void)?
  /// Hand the terminal document to the Agent composer and read back what the
  /// receiver did with it.
  ///
  /// The return value is the whole point: the overlay is the postman, and a
  /// postman does not sign for the parcel. Only an `.admitted` or `.parked`
  /// receipt lets this state release the capture destination or record the
  /// delivery as done. A `.retained` receipt keeps the text on screen and
  /// recoverable instead of painting a success the composer never saw.
  @ObservationIgnored var onComposerTranscript: ((String, String) -> ComposerDeliveryReceipt)?
  /// Content-free success seam. No transcript crosses this callback.
  @ObservationIgnored var onSuccessfulDictation: (() -> Void)?

  /// Strong refs for the one ordered Rust-callback ingress.
  @ObservationIgnored private let listener: CsTranscriptionListener
  @ObservationIgnored private var receiverOwnsRecovery: (() -> Bool)?
  @ObservationIgnored private var acceptsCaptureTerminal: ((String) -> Bool)?
  @ObservationIgnored var onCaptureEnded: ((String) -> Void)?
  @ObservationIgnored private var retiredProjectionSessions: Set<String> = []
  @ObservationIgnored private var admittedComposerSessions: Set<String> = []

  func connectComposer(to store: AgentChatStore) {
    otherComposerOwnsCapture = { [weak store] in store?.hasComposerCaptureRequest == true }
    receiverOwnsRecovery = { [weak store] in store != nil }
    onComposerTranscript = { [weak store] text, sessionID in
      store?.receiveDictationTranscript(text, captureID: sessionID) ?? .retained(text)
    }
    acceptsCaptureTerminal = { [weak store] sessionID in
      guard let store else { return true }
      return !store.hasComposerCaptureRequest || store.composerCaptureHandle?.captureId == sessionID
    }
    onCaptureEnded = { [weak store] sessionID in
      store?.finishDictationCapture(sessionID: sessionID)
    }
  }

  @ObservationIgnored private let eventStream: AsyncStream<OverlayListenerEvent>
  @ObservationIgnored private var eventTask: Task<Void, Never>?

  static let defaultNoSpeechNotice = String(localized: "No speech detected")

  /// Display copy distinguishes measured coverage from refused finality.
  /// Absent coverage is unknown; complete coverage does not mint a terminal seal.
  /// The notice is the observation sentence the footer chip also shows.
  private var coverageRefusalCopy: (status: String, notice: String) {
    let coverage = latestTranscriptProjection?.sealCoverage
    let notice = OverlayWarningCopy.sealRefused(
      coverage, sampleRateHz: coverage?.sampleRateHz
    ).sentence
    switch coverage?.status {
    case .incomplete: return (String(localized: "incomplete coverage"), notice)
    case .unavailable: return (String(localized: "measurement unavailable"), notice)
    case .complete: return (String(localized: "unsealed transcript"), notice)
    case .unknown, nil: return (String(localized: "unverified coverage"), notice)
    }
  }

  /// The footer reports seal coverage, a live take that cannot be transcribed,
  /// or measured quiet microphone input. Nil when none applies.
  var footerWarning: OverlayWarningCopy? {
    if mode == .coverageRefused {
      let coverage = latestTranscriptProjection?.sealCoverage
      return .sealRefused(coverage, sampleRateHz: coverage?.sampleRateHz)
    }
    if liveTakeCannotBeTranscribed, let code = readiness.blockedCode {
      return .transcriptionUnavailable(code: code)
    }
    if mode == .listening && levelMeter.hasLowInputSignal { return .quietInput }
    return nil
  }

  /// A take is live while the readiness owner says nothing can be committed.
  var liveTakeCannotBeTranscribed: Bool {
    mode == .listening && (recording || warmingUp || transcribing) && readiness.isBlocked
  }

  /// Admission metadata only; no transcript or acoustic adjudication is stored.
  /// Keep each session's fence when its paint retires so delayed delivery still
  /// addresses that session without comparing its sequence to a successor's.
  private var projectionOrder: [String: (sequence: UInt64, revision: UInt64, epoch: UInt64)] = [:]
  private var endedProjectionSessions: Set<String> = []

  /// A change refits mini to its take (`miniTakeLive`, `noteChannelMapLayout`).
  private(set) var recording = false {
    didSet {
      if recording != oldValue { noteChannelMapLayout() }
    }
  }
  /// Reason from `on_no_speech`, captured before the terminal stop.
  private var pendingNoSpeechMessage: String?
  /// The exact rendered text at the terminal projection.
  private var deliveredText: String = ""
  private var deliveredTextSessionId: String?
  /// Missing/refusing callbacks retain documents by identity across sessions.
  /// This is fallback presentation; the connected store owns recovery actions.
  private var retainedComposerDocuments: [(id: String, text: String)] = []
  var retainedComposerDelivery: String? {
    retainedComposerDocuments.isEmpty
      ? nil
      : retainedComposerDocuments.map(\.text).joined(separator: "\n")
  }
  private var qualityCapturedProvenance: String?
  private var pendingRevisionSessionId: String?
  private var pendingRevisionSource: UInt64?
  /// Request bytes and generation fence acknowledgements, never acoustic identity.
  private var pendingRevisionDraft: String?
  private var revisionRequestGeneration: UInt64 = 0
  private var revisionFocusCommitTask: Task<Void, Never>?
  /// Completion of the admitted capture, independent of document finality.
  /// Only a new capture/session clears it; later document observations cannot.
  private(set) var finalized = false
  /// Latest immutable projection event only; Rust `TranscriptRevision` remains
  /// the document owner and Rust `AcousticSerial` remains evidence authority.
  private(set) var latestTranscriptProjection: CsTranscriptProjectionEvent?
  /// Monotonic, presentation-local capture generation. Every asynchronous UI
  /// job (auto-hide wake, warmup watchdog, panel handoff completion) captures
  /// the generation it was armed under and refuses to act once it moved.
  ///
  /// This is a fence, never an authority: it cannot mint a session, an
  /// occurrence, a seal, a delivery acknowledgement or acoustic evidence. Rust
  /// owns all five, and a UI counter that started naming them would be exactly
  /// the forged transcript authority this overlay is forbidden to invent.
  private(set) var captureGeneration: UInt64 = 0
  /// The ONE owner of superseded work, oldest first.
  ///
  /// Every entry is an identity-associated `OverlaySupersededTake` moved OUT of
  /// the paint path when a new capture is admitted, so a pending capture can
  /// never show a previous take as new speech. This is not a second transcript
  /// history store: delivery recovery still belongs to the composer store and
  /// `retainedComposerDocuments`, and nothing here can be replayed into the
  /// reducer.
  ///
  /// Capacity is asymmetric, and the asymmetry is stated plainly rather than
  /// dressed up as a bound. Clean documents ARE capped at one, because each
  /// stays authoritative in the ledger and is reproducible from it. Unsaved
  /// edits have NO count limit: from a UI-only fence the only two ways to
  /// impose one would be dropping a user's edit (silent loss — forbidden) or
  /// refusing microphone admission (not this layer's call). So this array is
  /// bounded by the user's own unresolved decisions, not by a constant, and
  /// `unacknowledgedSupersededEditCount` reports that count — it does not
  /// enforce anything. That residual capacity boundary is disclosed, not fixed
  /// here; closing it needs an owner outside this fence.
  private(set) var supersededTakes: [OverlaySupersededTake] = []
  @ObservationIgnored private var agentSessionArmed = false
  @ObservationIgnored private var agentFinalTranscriptAppeared = false
  @ObservationIgnored private var agentAutoSendCancelled = false
  @ObservationIgnored private var agentDeliveryStarted = false
  @ObservationIgnored private var toastTask: Task<Void, Never>?
  /// One-shot guard for the in-place Speech Recognition request+retry. macOS
  /// never re-prompts once the scope is determined, so a second attempt in
  /// the same app run could only loop on the terminal error.
  @ObservationIgnored private var speechAuthRequestAttempted = false
  /// Belt-and-suspenders guard against an orphaned optimistic "starting" overlay.
  /// The Rust bridge now guarantees a terminal event for every preparing it shows
  /// (`compensate_orphaned_preparing`); this watchdog is the second layer: if no
  /// started/activity/stopped/finish arrives within `warmupWatchdogNanos`, the
  /// overlay dismisses itself instead of hanging on "starting" forever.
  @ObservationIgnored private var warmupWatchdogTask: Task<Void, Never>?
  private static let warmupWatchdogNanos: UInt64 = 4_000_000_000

  // MARK: Activity-anchored auto-hide for terminal outcomes
  @ObservationIgnored private var autoHideTask: Task<Void, Never>?
  private(set) var autoHideDeadline: TimeInterval?
  /// Whole seconds until an armed, untouched Agent take sends itself. The
  /// footer shows it; `nil` while no such countdown runs (auto-send off, the
  /// take under edit, delivery started). An edit cancels the deadline, so the
  /// countdown disappears with it and returns when the revision is committed.
  private(set) var agentSendCountdownSeconds: Int?
  @ObservationIgnored private var agentCountdownTask: Task<Void, Never>?
  private var isPointerHovering = false
  private let nowProvider: () -> TimeInterval
  private let autoSendEnabled: () -> Bool
  /// `interaction.agent_auto_send_delay_sec`: how long an armed Agent take
  /// waits before it sends.
  private let autoSendDelay: () -> TimeInterval
  private let micAccessProvider: () -> Bool
  /// Terminal countdown for non-Agent outcomes. An armed Agent take waits
  /// `autoSendDelay` instead, which defaults to the same 5 s.
  static let autoHideDelaySeconds: TimeInterval = 5
  /// Unpinning a resting overlay lets it go, never at the click itself: the
  /// panel the pin held stays this long, so a mistaken click can be undone.
  static let pinReleaseDelaySeconds: TimeInterval = 3
  /// Set by the Unpin of a panel the pin was holding; the countdown it arms
  /// ends in `onPinReleased` (a fade) instead of the ordinary `onClose`. The
  /// pointer or native menu holds it until the interaction ends. Re-pinning
  /// or a new take clears it.
  @ObservationIgnored private var pinReleaseArmed = false
  /// The pin's release: the controller fades the resting panel out.
  @ObservationIgnored var onPinReleased: (() -> Void)?
  /// The panel re-resolves its window level: pinned on top, unpinned among windows.
  @ObservationIgnored var onPinChanged: (() -> Void)?

  /// Idle return of an automatic expansion; see `OverlayAutoCollapse`.
  @ObservationIgnored private let autoCollapse: OverlayAutoCollapse
  /// Capture generation whose terminal hide came due while an automatic
  /// expansion still owed its return to mini/midi. The hide waits for that
  /// return, then gets an ordinary countdown. Cleared with the auto-hide.
  @ObservationIgnored private var autoHideAwaitingCollapse: UInt64?

  init(
    nowProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    autoSendEnabled: @escaping () -> Bool = { CodescribeConfig().loadSettings().agentAutoSend },
    autoSendDelay: @escaping () -> TimeInterval = {
      TimeInterval(CodescribeConfig().loadSettings().agentAutoSendDelaySec)
    },
    micAccessProvider: @escaping () -> Bool = { micPermissionGranted() || requestMicPermission() },
    autoCollapseScheduler: @escaping OverlayAutoCollapse.Scheduler = OverlayAutoCollapse
      .liveScheduler,
    readiness: TranscriptionReadinessStore? = nil
  ) {
    let channel = AsyncStream<OverlayListenerEvent>.makeStream()
    eventStream = channel.stream
    listener = DictationListener(continuation: channel.continuation)
    self.readiness = readiness ?? TranscriptionReadinessStore()
    self.nowProvider = nowProvider
    self.autoSendEnabled = autoSendEnabled
    self.autoSendDelay = autoSendDelay
    self.micAccessProvider = micAccessProvider
    autoCollapse = OverlayAutoCollapse(now: nowProvider, schedule: autoCollapseScheduler)
    eventTask = Task { @MainActor [weak self, eventStream] in
      for await event in eventStream {
        guard let self else { return }
        apply(event)
      }
    }
    autoCollapse.onDeadline = { [weak self] in self?.autoCollapseDeadlineReached() }
    // Enter during the send hold publishes nothing: the app keeps the message
    // until its deadline or Send now (Maciej, 2026-11-08 09:13Z).
    publishConversationText = { [weak self] owner, text, reply, alsoSentTo in
      guard let self else { throw CancellationError() }
      return try await self.holdConversationText(
        owner: owner, text: text, reply: reply, alsoSentTo: alsoSentTo)
    }
  }

  func attach() {
    // Attaching loads policy; a new take or an explicit control opens the canvas.
    expandedByDefault = engine?.overlayExpandedByDefault() ?? true
    keepVisibleBetweenTakes = engine?.overlayKeepVisibleBetweenTakes() ?? false
    autoFoldSeconds = engine?.overlayAutoFoldSeconds() ?? 10
    autoCollapse.baseIdleSeconds = TimeInterval(autoFoldSeconds)
    onPinChanged?()
    engine?.setListener(listener)
    if engine is ControllerDictationEngine {
      let root = OverlayChannelDeliveryReader.productionRoot()
      let cacheRoot = URL(fileURLWithPath: CodescribeConfig().churnDir(), isDirectory: true)
      restoreReadState(cacheRoot: cacheRoot)
      restoreComposerDrafts(cacheRoot: cacheRoot)
      restoreAgentsLayout(defaults: .standard)
      observeChannelDelivery(
        using: OverlayChannelDeliveryReader(
          root: root, cacheRoot: cacheRoot,
          sharedBus: URL(fileURLWithPath: agentConversationBusPath())))
    }
  }

  private(set) var channelDelivery: [OverlayChannelDelivery] = []
  private(set) var channelStatusUnavailable = false
  private(set) var channelHudStates: [String: OverlayChannelHudProjection] = [:] {
    didSet {
      refreshCurrentMicrophoneOwners()
      scheduleFollowerStallRefresh()
    }
  }
  /// The one wake for the stall horizon. `isStalled(now:)` reads the clock
  /// when a view draws, and an unchanged roster poll draws nothing, so the
  /// "!" used to wait for another change on the bus. The wake is planned for
  /// the moment the next live follower crosses the horizon, never a poll.
  @ObservationIgnored private var followerStallTask: Task<Void, Never>?
  /// When `followerStallTask` fires; nil while no live follower has a backlog
  /// short of the horizon.
  @ObservationIgnored private(set) var followerStallDeadline: Date?
  /// The horizon's wall clock (`unreadSince` is wall time); tests inject it.
  @ObservationIgnored var followerStallClock: () -> Date = { Date() }
  /// Waits until the deadline; tests replace it to hold the wake.
  @ObservationIgnored var followerStallSleep: @MainActor (Date) async throws -> Void = {
    deadline in
    try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
  }
  private(set) var channelRosterNames: [String: String] = [:]
  @ObservationIgnored var channelMapPreference = OverlayChannelMapPreference.shared
  /// The active layout's contract: the one owner of shared-surface decisions
  /// per layout (Klasyczny / Belka / Fiszki). See `OverlayLayoutContract`.
  var layoutContract: any OverlayLayoutContract { channelMapPreference.mode.contract }
  var channelMapEnabled: Bool { layoutContract.mode != .classic }
  /// Compact's chips: the horizontal strip alone carries them in the header.
  var channelMapInHeader: Bool { layoutContract.mapInHeader }
  /// With the map enabled mini drops the brand word, so the map setting
  /// still shapes mini. The horizontal mini carries no channel counter
  /// (Monika, 2026-11-04: the Agents list replaces it).
  var channelMapInMini: Bool { layoutContract.mapInMini }
  var isVerticalIntercom: Bool { layoutContract.mode == .vertical }
  var channelMapCounterStacked: Bool { layoutContract.counterStacked }

  /// The view observes the same presentation preference as Creator. Refitting
  /// changes chrome only: no channel selection, microphone or document event.
  func channelMapPreferenceChanged() {
    onChannelMapLayoutChanged?()
  }
  /// The Agent channel chord's modifier, named in the compact channel map's
  /// shortcut hints. Settings own it in `settings.json`; no change event
  /// reaches the overlay, so the map re-reads it when it appears and when the
  /// pointer enters it, before any hint is shown.
  private(set) var agentChannelModifier: OverlayChannelChordModifier = .control
  /// The window owner refits mini and compact to the channel map, and mini
  /// to a live take (see `noteChannelMapLayout`).
  @ObservationIgnored var onChannelMapLayoutChanged: (() -> Void)?
  /// The window owner returns compact to its natural width, forgetting a
  /// width the user gave it (see `activateChannelMapCounter`).
  @ObservationIgnored var onRestoreMidiNaturalWidth: (() -> Void)?
  /// The composition root brings the vertical layout's Intercom group forward
  /// (see `activateChannelMapCounter`).
  @ObservationIgnored var onRevealIntercom: (() -> Void)?
  @ObservationIgnored private var channelMapLayoutKey: [String] = []
  /// The shared channel 0's stored display name (`SHARED_CHANNEL_NAME`),
  /// empty for the interface's default (`OverlaySharedChannelName`).
  private(set) var sharedChannelStoredName = ""
  var sharedChannelName: String { OverlaySharedChannelName.display(sharedChannelStoredName) }
  /// Test seam for the stored setting (`SHARED_CHANNEL_NAME`).
  @ObservationIgnored var sharedChannelNameSetting: () -> String = {
    CodescribeConfig().loadSettings().sharedChannelName
  }
  /// Test seam for the stored setting (`AGENT_CHANNEL_MODIFIER`).
  @ObservationIgnored var agentChannelModifierSetting: () -> String = {
    CodescribeConfig().loadSettings().channelModifier
  }
  /// An empty pre-controller response is not evidence of disconnected agents.
  private(set) var hasLoadedChannelRoster = false
  private(set) var channelToggleError: String?
  private(set) var pendingChannelToggles: Set<String> = []
  /// Channels whose microphone was clicked in the open agent list. Their
  /// opening keeps the list instead of following into the conversation
  /// (Maciej, 2026-10-17: broadcast to two agents is two clicks in a row).
  @ObservationIgnored private var agentListHeldOpens: Set<String> = []
  private(set) var conversations: [OverlayConversation] = [] {
    didSet { refreshCurrentMicrophoneOwners() }
  }
  private(set) var archivedAgentOwners: Set<OverlayConversationOwner> = [] {
    didSet { refreshCurrentMicrophoneOwners() }
  }
  // Microphone controls observe membership, not the messages of every agent.
  // This is derived only from the reader's inventory and controller roster.
  private var currentMicrophoneOwners: [String: OverlayConversationOwner] = [:]

  private func refreshCurrentMicrophoneOwners() {
    let current = OverlayChannelStatusView.currentConversations(
      conversations: conversations, archivedOwners: archivedAgentOwners, hudStates: channelHudStates
    )
    var owners: [String: OverlayConversationOwner] = [:]
    for conversation in current {
      if let owner = conversation.owner { owners[conversation.id] = owner }
    }
    if owners != currentMicrophoneOwners { currentMicrophoneOwners = owners }
  }
  private(set) var pendingAgentArchives: Set<OverlayConversationOwner> = []
  private(set) var agentArchiveError: String?
  @ObservationIgnored private var agentArchiveRevision: UInt64 = 0 {
    didSet { channelObservationSource?.wake() }
  }
  /// Test seam for the archive helper: the owner and whether its live reader
  /// is to be stopped first.
  @ObservationIgnored var archiveAgentCommand:
    ((OverlayConversationOwner, Bool) async throws -> Void)?
  private(set) var selectedConversationID: String?
  /// Each viewed main-window draft owns its recipient override.
  struct ComposerContext: Hashable {
    let id: String
    let channel: String
    let ownerID: String?

    init(_ conversation: OverlayConversation) {
      id = conversation.id
      channel = conversation.channel
      ownerID = conversation.owner?.id
    }
  }
  /// A composer destination is pinned to its owner, never to a reusable digit.
  struct ComposerTarget: Equatable {
    let id: String
    let channel: String
    let ownerID: String?
    let title: String

    init(_ conversation: OverlayConversation) {
      id = conversation.id
      channel = conversation.channel
      ownerID = conversation.owner?.id
      title = conversation.displayTitle
    }
  }
  /// Bumped when the set of recipients of the open draft changes (a draft
  /// link made or broken). A held edit that returns under an older revision
  /// appends its words without taking focus.
  var composerTargetRevision = UUID()

  /// The same current owners that text publication accepts, plus broadcast.
  /// The inbox and 0 · All are draft-sync sources, never destinations.
  var availableComposerRecipients: [OverlayConversation] {
    let broadcast = conversations.filter { $0.id == "0" && $0.channel == "0" && $0.owner == nil }
    return broadcast + draftSyncConversations.filter { $0.owner != nil }
  }

  struct ConversationNavigationRequest: Equatable {
    let conversationID: String
    let messageID: String
    let revision: UUID
  }
  private(set) var conversationNavigationRequest: ConversationNavigationRequest?

  func navigateToConversationMessage(_ conversation: OverlayConversation, messageID: String) {
    guard
      conversations.contains(where: {
        $0.id == conversation.id && $0.channel == conversation.channel
          && $0.owner?.id == conversation.owner?.id
      })
    else { return }
    selectConversation(conversation.id)
    conversationNavigationRequest = ConversationNavigationRequest(
      conversationID: conversation.id, messageID: messageID, revision: UUID())
  }

  func heldComposerTarget(
    _ message: OverlayConversationMessage, viewing conversation: OverlayConversation
  ) -> OverlayConversation {
    if message.sourceChannel == "0" {
      return conversations.first { $0.id == "0" && $0.channel == "0" && $0.owner == nil }
        ?? OverlayConversation(id: "0", channel: "0", name: "All", owner: nil, messages: [])
    }
    if message.recipients.count == 1,
      let recipientOwner = message.recipients.first?.owner,
      conversation.owner?.id != recipientOwner.id,
      let match = conversations.first(where: {
        $0.id == recipientOwner.id && $0.owner?.id == recipientOwner.id
      })
    {
      return match
    }
    return conversation
  }

  /// Select at the click, before withdrawal can suspend.
  func prepareHeldComposerEdit(
    _ target: OverlayConversation, selectInMainWindow: Bool = true
  ) -> UUID {
    if selectInMainWindow {
      selectConversation(target.id)
    }
    return composerTargetRevision
  }

  /// Merge a returned message back into the target draft while keeping any
  /// newer prose in front and all attachment pointer lines deduplicated at the end.
  static func mergeReturnedComposerDraft(
    existing: String, returnedText: String, returnedAttachments: [String] = []
  ) -> String {
    let currentParts = ConversationDraft.split(existing)
    let returnedParts = ConversationDraft.split(returnedText)
    let currentTrimmed = currentParts.text.trimmingCharacters(in: .whitespacesAndNewlines)
    let returnedTrimmed = returnedParts.text.trimmingCharacters(in: .whitespacesAndNewlines)
    let mergedProse: String
    if currentTrimmed.isEmpty {
      mergedProse = returnedParts.text
    } else if returnedTrimmed.isEmpty {
      mergedProse = currentParts.text
    } else {
      mergedProse = currentParts.text + "\n\n" + returnedParts.text
    }
    var mergedAttachments = currentParts.attachments
    for path in returnedParts.attachments + returnedAttachments
    where !path.isEmpty && !mergedAttachments.contains(path) {
      mergedAttachments.append(path)
    }
    return ConversationDraft.compose(text: mergedProse, attachments: mergedAttachments)
  }

  /// Append to the frozen draft even if its owner retired. A later explicit
  /// selection wins, including when the user switched away and back again.
  func returnHeldComposerText(
    _ text: String, to target: OverlayConversation, revision: UUID,
    attachments: [String] = [], reply: OverlayUserReplyReference? = nil
  ) -> Bool {
    let old = conversationDraft(for: target.id)
    let merged = Self.mergeReturnedComposerDraft(
      existing: old, returnedText: text, returnedAttachments: attachments)
    setPrivateConversationDraft(merged, for: target.id)
    if conversationReplies[target.id] == nil, let reply {
      conversationReplies[target.id] = reply
    }
    persistComposerDrafts()
    return composerTargetRevision == revision && selectedConversationID == target.id
      && resolvedComposerTarget(viewing: target).map({ ComposerContext($0) })
        == ComposerContext(target)
  }

  func composerTargetIsAvailable(_ target: OverlayConversation) -> Bool {
    availableComposerRecipients.contains {
      $0.id == target.id && $0.channel == target.channel && $0.owner?.id == target.owner?.id
    }
  }

  /// The open conversation is the recipient; nothing routes a message away
  /// from it (Maciej, 2026-10-30 13:58). Further recipients are the agents
  /// whose drafts are linked to it, sent by the sync path. The inbox and a
  /// retired owner resolve to nil: nothing of their own to publish to.
  func resolvedComposerTarget(viewing conversation: OverlayConversation) -> OverlayConversation? {
    composerTargetIsAvailable(conversation) ? conversation : nil
  }

  private func resolveComposerRecipient(_ target: ComposerTarget) -> OverlayConversation? {
    availableComposerRecipients.first {
      $0.id == target.id && $0.channel == target.channel && $0.owner?.id == target.ownerID
    }
  }

  /// Folding hides the roster but retains which canvas will unfold.
  private(set) var windowContentSurface: OverlayContentSurface = .transcription
  /// Whether the current frame can host the roster column. Width never
  /// changes the user's pane choice. Reported by the layout pass.
  private(set) var agentDrawerDocked = false
  /// Bumped when an explicit roster reveal or the name pill asks the list
  /// to focus its selected row.
  private(set) var agentDrawerFocusRevision: UInt64 = 0
  /// The panes the list's corner buttons chose (Maciej, 2026-10-19). Stored
  /// only once `restoreAgentsLayout(defaults:)` ran, so a test state never
  /// writes the app's defaults.
  private(set) var agentsLayout: OverlayAgentsLayout = .split
  @ObservationIgnored private var agentsLayoutDefaults: UserDefaults?
  static let agentsLayoutDefaultsKey = "Overlay.agentsLayout.v1"

  /// The explicit pane choice keeps the roster beside a selected conversation.
  /// A hide must change that choice as well as the transient reveal flag.
  var agentListPinned: Bool {
    OverlayAgentDrawerLayout.listPinned(
      layout: agentsLayout, docked: agentDrawerDocked,
      conversationSelected: selectedConversationID != nil)
  }

  /// The full roster chosen for the Agents canvas. The canvas and the header
  /// hover share this verdict; a folded rail is not the full list.
  var agentListPresented: Bool {
    windowContentSurface == .agents
      && (showsAgentMonitor
        || OverlayAgentDrawerLayout.listPinned(
          layout: agentsLayout, docked: agentDrawerDocked,
          conversationSelected: selectedConversation != nil))
  }

  func setAgentDrawerDocked(_ docked: Bool) {
    agentDrawerDocked = docked
  }

  /// The layout chosen last, read before the panel first shows. A roster
  /// once dragged across the window was stored as an oversized width; it
  /// becomes the agents view, and the width the default again.
  func restoreAgentsLayout(defaults: UserDefaults) {
    agentsLayoutDefaults = defaults
    if let stored = defaults.string(forKey: Self.agentsLayoutDefaultsKey)
      .flatMap(OverlayAgentsLayout.init(rawValue:))
    {
      agentsLayout = stored
    } else if defaults.double(forKey: OverlayAgentDrawerLayout.widthDefaultsKey)
      >= OverlayAgentDrawerLayout.legacyFillsWindowWidth
    {
      defaults.set(300.0, forKey: OverlayAgentDrawerLayout.widthDefaultsKey)
      setAgentsLayout(.agents)
    }
  }

  func setAgentsLayout(_ layout: OverlayAgentsLayout) {
    guard layout != agentsLayout else { return }
    agentsLayout = layout
    agentsLayoutDefaults?.set(layout.rawValue, forKey: Self.agentsLayoutDefaultsKey)
    if layout == .split { onAgentSidebarPresented?() }
    onChannelPresentationChanged?()
  }

  /// The conversation edge reveals its canvas beside the list at any width.
  func showAgentsCanvas() {
    setAgentsLayout(.split)
  }

  /// The conversation edge folds only its own canvas.
  func hideAgentsCanvas() {
    setAgentsLayout(.agents)
  }

  /// The roster's own button folds it, preserving selection and drafts.
  func foldAgentList() {
    hideAgentSidebar()
  }

  /// The roster's rail always requests a side column, never a covering list.
  func unfoldAgentList() {
    setAgentsLayout(.split)
    showAgentMonitor(expand: false)
    focusAgentRoster()
  }

  /// A row chosen in the list, or with the middle-click chooser. In the
  /// agents view the conversation slides out: the list is the switcher
  /// (Maciej, 2026-10-19). A followed reply or the Agents button keeps it.
  func chooseConversation(_ id: String) {
    if agentsLayout == .agents { setAgentsLayout(.split) }
    selectConversation(id)
  }

  /// The agent conversation viewed last. The transcription clears the
  /// selection; this keeps the way back for the Agents button.
  @ObservationIgnored private var lastAgentConversationID: String?
  private(set) var showsAgentMonitor = false
  /// Saved-conversation search in the agent drawer. Owned here because the
  /// drawer value is rebuilt on every overlay body pass and only its
  /// `monitorBody(...)` is installed, so view-local `@State` never persisted
  /// and the query vanished whenever a channel status ticked.
  @ObservationIgnored let savedConversationSearch = OverlayConversationSearchModel()
  @ObservationIgnored var onAgentSidebarPresented: (() -> Void)?
  private(set) var globalPlaybackMuted: Bool?
  private(set) var globalPlaybackPending = false
  private var playbackMutes: [AgentPlaybackIdentity: Bool] = [:]
  /// Read-only paint from the helper's policy receipts; never persisted here.
  private var broadcastPolicies: [AgentPlaybackIdentity: AgentBroadcastPolicy] = [:]
  /// Every reception change goes through this one owner; tests inject their own.
  @ObservationIgnored var broadcastLedger = OverlayBroadcastPolicyLedger.shared
  private var channelPlaybackAgents: [String: AgentPlaybackBinding] = [:]
  private var pendingPlaybackIdentities: Set<AgentPlaybackIdentity> = []
  @ObservationIgnored private var playbackPreferenceRevision: UInt64 = 0
  private(set) var playbackPreferenceError: String?
  private var channelRoster: [CsChannelRosterState] = []
  private var pendingChannelConversation: CsChannelRosterState?
  private(set) var replyControlErrors: [String: String] = [:]
  private(set) var pendingReplyControls: Set<String> = []
  @ObservationIgnored var controlBusReply:
    @MainActor (String, String, String, String, String, Bool) async throws -> Void = {
      replyID, ticket, provider, session, busPath, stop in
      try await RealAgentBridgeInstaller.controlBusReply(
        replyID: replyID, ticket: ticket, provider: provider,
        session: session, busPath: busPath, stop: stop)
    }
  /// Reply ids the user has read. Durable when `restoreReadState(cacheRoot:)` ran:
  /// history survives a launch, so its read marks survive with it.
  private var viewedReplyIDs: Set<String> = []
  @ObservationIgnored private var readStateRoot: URL?
  /// Where unsent drafts are mirrored once `restoreComposerDrafts(cacheRoot:)` ran.
  @ObservationIgnored private var composerDraftRoot: URL?
  /// What the draft file holds, so an unchanged draft keeps its `savedAt`.
  @ObservationIgnored private var storedComposerDrafts: [String: OverlayComposerDraftStore.Entry] =
    [:]
  /// Restored drafts whose exact conversation has not appeared yet. They stay
  /// in the file but out of `conversationDrafts`: an owner that never returns
  /// must not hold `founderComposing`, and with it every idle restart, forever.
  @ObservationIgnored private var unadoptedComposerDrafts:
    [String: OverlayComposerDraftStore.Entry] = [:]
  @ObservationIgnored private var composerDraftPersistTask: Task<Void, Never>?
  /// Typing is coalesced; a crash loses at most this much of it.
  static let composerDraftPersistDelay: Duration = .milliseconds(250)
  /// Typed messages on the send hold. The app owns them until dispatch.
  private(set) var heldSends: [OverlayHeldSend] = []
  @ObservationIgnored private var heldSendClockTask: Task<Void, Never>?
  /// The reader's last inventory, so the hold clock can repaint local rows
  /// without waiting for the bus.
  @ObservationIgnored private var busConversationSource: [OverlayConversation] = []
  /// Seams: hold length, clock, sleep and the real publication (zero hold).
  @ObservationIgnored var heldSendSeconds: () -> UInt32 = {
    CodescribeConfig().loadSettings().agentSendHoldSec
  }
  @ObservationIgnored var heldSendNow: () -> Date = { Date() }
  @ObservationIgnored var heldSendSleep: @MainActor (Duration) async -> Void = { duration in
    try? await Task.sleep(for: duration)
  }
  @TaskLocal static var activeHeldDispatchMessageID: String?
  @ObservationIgnored var dispatchConversationText:
    @MainActor (
      OverlayConversationOwner?, String, OverlayUserReplyReference?, [OverlayConversationOwner]
    ) async throws -> AgentBusTextPublication =
      { owner, text, reply, alsoSentTo in
        let messageID = OverlayState.activeHeldDispatchMessageID
        return try await OverlayState.dispatchHeldText(owner, text, reply, alsoSentTo) {
          try await RealAgentBridgeInstaller.sendBusText(
            owner: $0, text: $1, holdSeconds: $2, userReplyTo: $3, alsoSentTo: $4,
            messageID: messageID)
        }
      }
  /// The app already held the message; the helper must not hold it again.
  static func dispatchHeldText(
    _ owner: OverlayConversationOwner?, _ text: String, _ reply: OverlayUserReplyReference?,
    _ alsoSentTo: [OverlayConversationOwner],
    publisher: (
      OverlayConversationOwner?, String, UInt32, OverlayUserReplyReference?,
      [OverlayConversationOwner]
    ) async throws -> AgentBusTextPublication
  ) async throws -> AgentBusTextPublication {
    try await publisher(owner, text, 0, reply, alsoSentTo)
  }
  /// Settled rows wait this long for the reader before they retire anyway.
  static let heldSendSettleWindow: TimeInterval = 5
  /// No marks were ever stored at `readStateRoot`. The first inventory is
  /// adopted as read once, so an update does not resurface the whole history.
  @ObservationIgnored private var readStateNeedsAdoption = false
  /// Marks are pruned to what is still retained only past this size.
  static let readStateRetentionLimit = 8192
  /// Canonical reply message ids this surface has already loaded or admitted.
  /// The first inventory is history. Later ids are admissions. Membership
  /// survives pruning of the retained snapshot: replacing the set with whatever
  /// is still retained makes a replay of the same id look new. This is
  /// presentation knowledge for the life of this state, not message storage,
  /// and it is not evicted — eviction would admit that replay again.
  private var observedReplyIDs: Set<String> = []
  private var replyInventoryBaselined = false
  /// True only while the presentation callback for one qualified fresh reply
  /// is still in flight. History, an identical snapshot, ACK, playback, and
  /// manual navigation leave it false, so those repaints do not reopen a panel.
  @ObservationIgnored private(set) var freshReplyPresentationRequested = false
  /// The mounted composer is the panel's editor, including a blank field.
  /// A nonempty draft is not this fact.
  @ObservationIgnored private var composerEditorActive = false
  /// Monotonic instant when typing protection ends. Checked when a reply is
  /// admitted. Nothing is scheduled, and expiry does not revisit an id already
  /// stored in `observedReplyIDs`.
  @ObservationIgnored private var composerTypingDeadline: TimeInterval?
  static let composerTypingHorizon: TimeInterval = 15
  private(set) var conversationIsVisible = false
  private(set) var intercomWidgetIsVisible = false

  var isDeliveryObservationActive: Bool {
    conversationIsVisible || intercomWidgetIsVisible || selectedConversationID != nil
  }

  var selectedConversation: OverlayConversation? {
    conversations.first { $0.id == selectedConversationID }
  }
  var showsMyDictation: Bool { selectedConversationID == nil }

  /// A live follower whose oldest unread delivery is older than this is
  /// shown as "not reading": the process heartbeats, the conversation behind
  /// it does not. Ten minutes outlives any tool call a reading agent makes.
  nonisolated static let followerStallHorizon: TimeInterval = 10 * 60

  /// When the next live follower turns stalled: the oldest backlog among
  /// live followers not yet stalled, plus the horizon. Nil when none will.
  static func nextFollowerStall(
    in huds: [String: OverlayChannelHudProjection], now: Date
  ) -> Date? {
    huds.values.compactMap { hud -> Date? in
      guard hud.followerAlive == true, let since = hud.unreadSince, !hud.isStalled(now: now)
      else { return nil }
      return since.addingTimeInterval(followerStallHorizon)
    }.min()
  }

  /// Plans the stall wake for the current roster. An unchanged deadline keeps
  /// the wake it has. When it fires, the same projection is announced again
  /// (`withMutation`), so every reader of `channelHudStates` (the bar's
  /// chips, the list under ✦, the roster, the Bus window) draws the "!"
  /// at the horizon; then the next deadline is planned.
  private func scheduleFollowerStallRefresh() {
    let deadline = Self.nextFollowerStall(in: channelHudStates, now: followerStallClock())
    guard deadline != followerStallDeadline else { return }
    followerStallTask?.cancel()
    followerStallDeadline = deadline
    guard let deadline else {
      followerStallTask = nil
      return
    }
    let sleep = followerStallSleep
    followerStallTask = Task { @MainActor [weak self] in
      do { try await sleep(deadline) } catch { return }
      guard let self, !Task.isCancelled else { return }
      self.followerStallDeadline = nil
      self.withMutation(keyPath: \.channelHudStates) {}
      self.scheduleFollowerStallRefresh()
    }
  }

  /// The owner the drawer's cross acts on. Every bound digit (1–9) whose
  /// owner is known and not yet archived is a candidate — dead, stalled or
  /// alive (Founder, 2026-10-14: the cross is always there). Whether the
  /// click can proceed is decided in `archiveAgent`, with a reason.
  func archiveCandidate(for channel: String) -> OverlayConversationOwner? {
    guard !channelStatusUnavailable, channel.count == 1, "123456789".contains(channel),
      let hud = channelHudStates[channel],
      let provider = hud.provider, !provider.isEmpty,
      let session = hud.providerSessionID, !session.isEmpty,
      let name = channelRosterNames[channel],
      let leaseID = archiveLeaseIdentifier(provider: provider, session: session)
    else { return nil }
    let owner = OverlayConversationOwner(row: [
      "provider": provider, "provider_session_id": session, "channel": channel, "name": name,
      "lease_id": leaseID,
    ])
    guard let owner, !archivedAgentOwners.contains(owner) else { return nil }
    return owner
  }

  /// The lease id is a SHA-256 digest hex-formatted byte by byte. The roster
  /// asks for every visible row on each observation tick, so the digest is
  /// computed once per provider session and then read back.
  private func archiveLeaseIdentifier(provider: String, session: String) -> String? {
    let key = provider + "\u{0}" + session
    if let cached = archiveLeaseIdentifiers[key] { return cached }
    if archiveLeaseIdentifiers.count >= 64 { archiveLeaseIdentifiers.removeAll() }
    guard let lease = AgentPlaybackIdentity.leaseIdentifier(provider: provider, session: session)
    else { return nil }
    archiveLeaseIdentifiers[key] = lease
    return lease
  }
  @ObservationIgnored private var archiveLeaseIdentifiers: [String: String] = [:]

  func archiveAgent(_ owner: OverlayConversationOwner) async {
    guard archiveCandidate(for: owner.channel) == owner,
      !pendingAgentArchives.contains(owner)
    else { return }
    let hud = channelHudStates[owner.channel]
    if hud?.open == true {
      agentArchiveError = String(
        localized:
          "Couldn't archive \(owner.name): its channel is open. Hang up first; the conversation is retained.",
        comment: "Drawer cross pressed while the agent's microphone channel is open")
      return
    }
    // A live reader is stopped by the helper before the digit is released;
    // a dead one is simply released. The lease and its backlog stay either way.
    let releaseReader = hud?.followerAlive == true
    pendingAgentArchives.insert(owner)
    agentArchiveError = nil
    defer { pendingAgentArchives.remove(owner) }
    do {
      if let archiveAgentCommand {
        try await archiveAgentCommand(owner, releaseReader)
      } else {
        guard let engine else { throw CocoaError(.fileWriteUnknown) }
        try await RealAgentBridgeInstaller.archiveBusAgent(
          owner: owner, releaseReader: releaseReader
        ) { request in
          try await engine.archiveAgent(request: request)
        }
      }
      agentArchiveRevision &+= 1
      archivedAgentOwners.insert(owner)
      noteChannelMapLayout()
      onChannelPresentationChanged?()
    } catch {
      agentArchiveError = String(
        localized:
          "Couldn't archive \(owner.name): \(Self.archiveFailureReason(error)). The channel and conversation are retained.",
        comment: "First placeholder is the agent name, second the helper's refusal sentence")
    }
  }

  /// The sentence the drawer shows for a refused archive. The helper's own
  /// refusal ("agent reader is alive; channel retained") comes through the
  /// bridge verbatim; the facade's preflight failures are named here.
  static func archiveFailureReason(_ error: Error) -> String {
    if let error = error as? CsError {
      return error.userFacingMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let error = error as? CocoaError {
      switch error.code {
      case .fileNoSuchFile:
        return String(
          localized: "the x9bus helper is not installed",
          comment: "Archive refusal reason: managed helper missing")
      case .fileReadCorruptFile:
        return String(
          localized: "the agent's lease no longer matches this owner",
          comment: "Archive refusal reason: lease identity mismatch")
      default: break
      }
    }
    return String(
      localized: "the helper returned no valid receipt",
      comment: "Archive refusal reason: unknown failure")
  }

  // MARK: Agent panel focus in Frame (`codescribe.agent-panel-focus.v1`)

  /// Starts false (fail-closed) so the first render never advertises panel
  /// focus before `supportsAgentPanelFocus` confirms a compatible `vc-frame`.
  private(set) var agentPanelFocusAvailable: Bool = false
  private(set) var agentPanelFocusStates: [String: OverlayAgentPanelFocusState] = [:]
  @ObservationIgnored var detectAgentPanelFocusAvailability: @MainActor () async -> Bool = {
    await RealAgentBridgeInstaller.supportsAgentPanelFocus()
  }
  @ObservationIgnored var requestAgentPanelFocusCommand:
    @MainActor (OverlayAgentPanelFocusRequest) async throws -> Void = { request in
      try await RealAgentBridgeInstaller.publishAgentPanelFocus(request)
    }
  @ObservationIgnored var activateTerminalHost: @MainActor (Int32?, String?) async -> Bool = {
    hostPID, hostBundleID in
    await RealAgentBridgeInstaller.activateAgentTerminalHost(
      hostPID: hostPID, hostBundleID: hostBundleID)
  }
  /// Names the application whose Frame client shows a session now; tests
  /// replace it so they never read this machine's processes.
  @ObservationIgnored var resolveFrameViewerHost: @MainActor (String) async -> FrameViewerHost = {
    session in
    await FrameViewerHostResolver.resolveLive(session: session)
  }
  /// Opens a Codex thread link (`codex://threads/<id>`); tests replace it.
  @ObservationIgnored var openCodexThreadLink: @MainActor (URL) -> Bool = { url in
    NSWorkspace.shared.open(url)
  }
  @ObservationIgnored var panelFocusTimeoutDuration: Duration = .seconds(6)
  @ObservationIgnored var panelFocusSuccessHoldDuration: Duration = .seconds(3)

  func setAgentPanelFocusAvailable(_ available: Bool) {
    guard agentPanelFocusAvailable != available else { return }
    agentPanelFocusAvailable = available
    // `vc-frame` gates only the Frame path; a terminal request stays.
    if !available, agentPanelFocusStates.values.contains(where: { $0.target == .frame }) {
      agentPanelFocusStates = agentPanelFocusStates.filter { $0.value.target != .frame }
    }
    onChannelPresentationChanged?()
  }

  /// Where this channel's focus button would land; nil when neither a usable
  /// Frame pane nor a terminal tab is known.
  func agentPanelFocusTarget(for channel: String) -> OverlayAgentPanelFocusTarget? {
    OverlayAgentPanelFocusTarget.resolve(
      channelHudStates[channel], frameFocusAvailable: agentPanelFocusAvailable)
  }

  /// A saved conversation, a dead follower or an unknown destination must
  /// never advertise a focus action. A Codex thread is the exception to the
  /// follower: the app opens its link itself.
  func canFocusAgentPanel(_ owner: OverlayConversationOwner) -> Bool {
    guard !channelStatusUnavailable,
      archiveCandidate(for: owner.channel) == owner,
      let target = agentPanelFocusTarget(for: owner.channel)
    else { return false }
    return !target.needsLiveFollower || channelHudStates[owner.channel]?.followerAlive == true
  }

  /// Help and accessibility hint for the conversation's focus action.
  func agentPanelFocusHelp(_ owner: OverlayConversationOwner) -> String? {
    canFocusAgentPanel(owner) ? agentPanelFocusTarget(for: owner.channel)?.help : nil
  }

  /// Appends a `codescribe.agent-panel-focus.v1` request onto the agent's bus
  /// while immediately (<1 frame) updating the row state with a spinner. A
  /// Codex thread sends no request: the overlay opens its link directly.
  func focusAgentPanel(_ owner: OverlayConversationOwner) {
    guard canFocusAgentPanel(owner),
      let target = agentPanelFocusTarget(for: owner.channel),
      agentPanelFocusStates[owner.channel]?.isRequesting != true
    else { return }
    if target == .codexThread {
      openAgentCodexThread(owner)
      return
    }
    let request = OverlayAgentPanelFocusRequest(owner: owner)
    agentPanelFocusStates[owner.channel] = OverlayAgentPanelFocusState(
      requestID: request.requestID,
      owner: owner,
      phase: .requesting,
      statusText: target.requestingText,
      updatedAt: Date(),
      target: target
    )
    onChannelPresentationChanged?()

    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        try await self.requestAgentPanelFocusCommand(request)
      } catch {
        guard self.agentPanelFocusStates[owner.channel]?.requestID == request.requestID else {
          return
        }
        self.agentPanelFocusStates[owner.channel] = OverlayAgentPanelFocusState(
          requestID: request.requestID,
          owner: owner,
          phase: .failed,
          statusText: Self.panelFocusFailureReason(error, target: target),
          updatedAt: Date(),
          target: target
        )
        self.onChannelPresentationChanged?()
      }
    }

    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        try await Task.sleep(for: self.panelFocusTimeoutDuration)
      } catch {
        return
      }
      guard self.agentPanelFocusStates[owner.channel]?.requestID == request.requestID,
        self.agentPanelFocusStates[owner.channel]?.isRequesting == true
      else { return }
      self.agentPanelFocusStates[owner.channel] = OverlayAgentPanelFocusState(
        requestID: request.requestID,
        owner: owner,
        phase: .failed,
        statusText: target.timeoutText,
        updatedAt: Date(),
        target: target
      )
      self.onChannelPresentationChanged?()
    }
  }

  /// Opens the agent's Codex thread in the Codex app. Opening a URL is not
  /// driving a terminal, so unlike Frame and terminal focus no follower acts
  /// and the row answers at once (UI-70).
  private func openAgentCodexThread(_ owner: OverlayConversationOwner) {
    let target = OverlayAgentPanelFocusTarget.codexThread
    let requestID = OverlayAgentPanelFocusRequest.makeRequestID()
    let opened: Bool
    if let link = channelHudStates[owner.channel]?.codexThreadUrl,
      let url = URL(string: link), url.scheme == "codex"
    {
      opened = openCodexThreadLink(url)
    } else {
      opened = false
    }
    agentPanelFocusStates[owner.channel] = OverlayAgentPanelFocusState(
      requestID: requestID,
      owner: owner,
      phase: opened ? .succeeded : .failed,
      statusText: opened ? target.succeededText : target.failureText,
      updatedAt: Date(),
      target: target
    )
    if opened {
      foldAfterAgentPanelFocus()
    }
    onChannelPresentationChanged?()
    guard opened else { return }
    let channel = owner.channel
    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        try await Task.sleep(for: self.panelFocusSuccessHoldDuration)
      } catch {
        return
      }
      if self.agentPanelFocusStates[channel]?.requestID == requestID,
        self.agentPanelFocusStates[channel]?.phase == .succeeded
      {
        self.agentPanelFocusStates.removeValue(forKey: channel)
        self.onChannelPresentationChanged?()
      }
    }
  }

  private func agentPanelOwnerStillBound(
    _ owner: OverlayConversationOwner, channel: String, binding: AgentPlaybackBinding?
  ) -> Bool {
    canFocusAgentPanel(owner)
      && channelPlaybackAgents[channel]?.frame == binding?.frame
      && channelPlaybackAgents[channel]?.terminal == binding?.terminal
  }

  private func failAgentPanelFocus(
    _ channel: String, request: OverlayAgentPanelFocusState, target: OverlayAgentPanelFocusTarget
  ) {
    agentPanelFocusStates[channel] = OverlayAgentPanelFocusState(
      requestID: request.requestID, owner: request.owner, phase: .failed,
      statusText: target.failureText, updatedAt: Date(), target: target)
    onChannelPresentationChanged?()
  }

  private func reconcileAgentPanelFocusResults(
    _ results: [String: OverlayPanelFocusResult]
  ) {
    guard !results.isEmpty, !agentPanelFocusStates.isEmpty else { return }
    var changed = false
    for (channel, state) in agentPanelFocusStates {
      guard state.phase == .requesting, let result = results[state.requestID],
        result.requestID == state.requestID,
        result.provider == state.owner.provider,
        result.providerSessionID == state.owner.providerSessionID,
        result.leaseID == state.owner.leaseID
      else { continue }
      changed = true
      // The receipt names where the follower aimed; an older follower names
      // nothing and only ever aimed at Frame.
      let target = Self.panelFocusTarget(of: result) ?? state.target
      if result.isSuccess {
        let hostPID: Int32?
        let hostBundleID: String
        let viewerSession: String?
        let binding = channelPlaybackAgents[channel]
        if result.frame == nil, let terminalBundleID = result.terminal?.hostBundleID {
          hostPID = nil
          hostBundleID = terminalBundleID
          viewerSession = nil
        } else {
          hostPID = result.frame?.hostPID ?? binding?.frame?.hostPID
          hostBundleID =
            result.frame?.hostBundleID ?? binding?.frame?.hostBundleID ?? "io.vetcoders.vibecrafted"
          viewerSession = result.frame?.session ?? binding?.frame?.session
        }
        // Consume the pane receipt once. While activation is being observed,
        // another snapshot cannot dispatch the same request a second time.
        agentPanelFocusStates[channel] = OverlayAgentPanelFocusState(
          requestID: state.requestID,
          owner: state.owner,
          phase: .activating,
          statusText: target.requestingText,
          updatedAt: Date(),
          target: target
        )
        Task { @MainActor [weak self] in
          guard let self,
            self.agentPanelFocusStates[channel]?.requestID == state.requestID,
            self.agentPanelFocusStates[channel]?.phase == .activating
          else { return }
          // Owner and binding are read again after every suspension. The
          // roster can replace either while the viewer or the activation is
          // awaited, and the old binding's window must not be raised.
          guard self.agentPanelOwnerStillBound(state.owner, channel: channel, binding: binding)
          else {
            self.failAgentPanelFocus(channel, request: state, target: target)
            return
          }
          var activationPID = hostPID
          var activationBundleID: String? = hostBundleID
          if let viewerSession {
            // The follower's host comes from the environment the agent
            // inherited and outlives the window it named. The window that
            // shows the session is read now; without proof nothing is raised.
            let viewer = await self.resolveFrameViewerHost(viewerSession)
            guard self.agentPanelFocusStates[channel]?.requestID == state.requestID,
              self.agentPanelFocusStates[channel]?.phase == .activating
            else { return }
            guard self.agentPanelOwnerStillBound(state.owner, channel: channel, binding: binding)
            else {
              FrameViewerHostResolver.logger.notice(
                "owner or binding changed while Frame session \(viewerSession, privacy: .public) was read"
              )
              self.failAgentPanelFocus(channel, request: state, target: target)
              return
            }
            guard case .host(let viewerPID) = viewer else {
              FrameViewerHostResolver.logger.notice(
                "no window to raise for Frame session \(viewerSession, privacy: .public): \(String(describing: viewer), privacy: .public)"
              )
              self.failAgentPanelFocus(channel, request: state, target: target)
              return
            }
            if viewerPID != hostPID {
              FrameViewerHostResolver.logger.info(
                "Frame session \(viewerSession, privacy: .public) is shown by \(viewerPID, privacy: .public), not the follower's \(String(describing: hostPID), privacy: .public)"
              )
            }
            activationPID = viewerPID
            // The live registration names its own bundle; the follower's
            // bundle hint may belong to another host.
            activationBundleID = nil
          }
          let activated = await self.activateTerminalHost(activationPID, activationBundleID)
          // A timeout, retry or replacement owner wins over a late completion.
          guard self.agentPanelFocusStates[channel]?.requestID == state.requestID,
            self.agentPanelFocusStates[channel]?.phase == .activating
          else { return }
          let succeeded =
            activated
            && self.agentPanelOwnerStillBound(state.owner, channel: channel, binding: binding)
          self.agentPanelFocusStates[channel] = OverlayAgentPanelFocusState(
            requestID: state.requestID,
            owner: state.owner,
            phase: succeeded ? .succeeded : .failed,
            statusText: succeeded ? target.succeededText : target.failureText,
            updatedAt: Date(),
            target: target
          )
          if succeeded { self.foldAfterAgentPanelFocus() }
          self.onChannelPresentationChanged?()
          guard succeeded else { return }
          do {
            try await Task.sleep(for: self.panelFocusSuccessHoldDuration)
          } catch {
            return
          }
          if self.agentPanelFocusStates[channel]?.requestID == state.requestID,
            self.agentPanelFocusStates[channel]?.phase == .succeeded
          {
            self.agentPanelFocusStates.removeValue(forKey: channel)
            self.onChannelPresentationChanged?()
          }
        }
      } else {
        agentPanelFocusStates[channel] = OverlayAgentPanelFocusState(
          requestID: state.requestID,
          owner: state.owner,
          phase: .failed,
          statusText: Self.panelFocusStatusReason(for: result, requested: state.target),
          updatedAt: Date(),
          target: target
        )
      }
    }
    if changed {
      onChannelPresentationChanged?()
    }
  }

  private func foldAfterAgentPanelFocus() {
    guard presentationMode == .expanded else { return }
    let target = autoCollapse.restoreMode ?? (isVerticalIntercom ? .mini : .midi)
    applyPresentationMode(target, cause: .user)
  }

  private static func panelFocusFailureReason(
    _ error: Error, target: OverlayAgentPanelFocusTarget
  ) -> String {
    if let csError = error as? CsError {
      let trimmed = csError.userFacingMessage.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty { return trimmed }
    }
    let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
    return description.isEmpty ? target.failureText : description
  }

  static func panelFocusTarget(of result: OverlayPanelFocusResult) -> OverlayAgentPanelFocusTarget?
  {
    switch result.target {
    case "frame": .frame
    case "iterm2", "terminal": .terminal
    default: nil
    }
  }

  static func panelFocusStatusReason(
    for result: OverlayPanelFocusResult, requested: OverlayAgentPanelFocusTarget
  ) -> String {
    let target = panelFocusTarget(of: result) ?? requested
    switch result.status {
    case "pane_missing":
      return String(localized: "Panel not found in Frame")
    case "terminal_missing":
      return String(
        localized: "Agent's terminal tab not found",
        comment: "Terminal focus result: no iTerm2 or Terminal tab matches the agent")
    case "automation_denied":
      return String(
        localized:
          "Terminal control not allowed. Allow it in System Settings › Privacy & Security › Automation.",
        comment: "Terminal focus result: macOS refused Automation control of the terminal app")
    case "no_frame":
      // A Frame request answered so lost its pane; a terminal request knew
      // neither destination by the time it landed.
      if requested == .frame {
        return String(localized: "Agent is not running in Frame")
      }
      return String(
        localized: "No terminal known for this agent",
        comment: "Focus result: the follower knows neither a Frame pane nor a terminal tab")
    case "stale":
      return String(localized: "Panel focus request expired")
    default:
      return target.failureText
    }
  }

  private func playbackIdentity(for conversation: OverlayConversation) -> AgentPlaybackIdentity? {
    guard let owner = conversation.owner else { return nil }
    // A conversation merges broadcast mirrors from several buses. Its first
    // message is document provenance, not the playback owner's leased bus.
    return channelPlaybackAgents.values.first {
      $0.identity.provider == owner.provider && $0.identity.session == owner.providerSessionID
    }?.identity
  }

  private func playbackIdentity(for channel: String) -> AgentPlaybackIdentity? {
    guard let hud = channelHudStates[channel],
      let identity = channelPlaybackAgents[channel]?.identity,
      hud.provider == identity.provider, hud.providerSessionID == identity.session
    else { return nil }
    return identity
  }

  var channelAgentDescriptors: [String: String] {
    var descriptors: [String: String] = [:]
    for (channel, binding) in channelPlaybackAgents where playbackIdentity(for: channel) != nil {
      descriptors[channel] = binding.descriptor
    }
    return descriptors
  }

  /// The project (repository) each bound agent works in, from the same
  /// verified lease as its descriptor (L16, 2026-11-06: "Agy · Codescribe"
  /// on the chip's hover card).
  var channelAgentProjects: [String: String] {
    var projects: [String: String] = [:]
    for (channel, binding) in channelPlaybackAgents where playbackIdentity(for: channel) != nil {
      if let project = binding.repositoryName?.trimmingCharacters(in: .whitespacesAndNewlines),
        !project.isEmpty
      {
        projects[channel] = project
      }
    }
    return projects
  }

  /// The existing lease reader supplies this projection. Equality avoids an
  /// Observation invalidation for every unchanged poll.
  func applyBoundAgents(_ bindings: [String: AgentPlaybackBinding]) {
    if channelPlaybackAgents != bindings { channelPlaybackAgents = bindings }
  }

  func conversationAgentBinding(_ conversation: OverlayConversation) -> AgentPlaybackBinding? {
    guard let owner = conversation.owner else { return nil }
    return channelPlaybackAgents.values.first {
      $0.identity.provider == owner.provider
        && $0.identity.session == owner.providerSessionID
        && $0.identity.leaseID == owner.leaseID
    }
  }

  func conversationAgentDescriptor(_ conversation: OverlayConversation) -> String? {
    conversationAgentBinding(conversation)?.descriptor
  }

  func conversationAgentLocation(_ conversation: OverlayConversation) -> String? {
    conversationAgentBinding(conversation)?.location
  }

  /// Effective mute per channel: the global block wins over the agent's own
  /// receipt, the same composition the bus helper reports as `effective_muted`.
  /// The local receipt stays untouched so unmuting globally restores it.
  var channelPlaybackMuted: [String: Bool] {
    var result: [String: Bool] = [:]
    result["0"] = globalPlaybackMuted
    for channel in channelHudStates.keys {
      if let identity = playbackIdentity(for: channel), let muted = playbackMutes[identity] {
        result[channel] = globalPlaybackMuted == true || muted
      }
    }
    return result
  }

  var pendingPlaybackChannels: Set<String> {
    Set(
      channelHudStates.keys.filter {
        playbackIdentity(for: $0).map { pendingPlaybackIdentities.contains($0) } ?? false
      }
    ).union(globalPlaybackPending ? ["0"] : [])
  }

  var pendingPlaybackOwners: Set<String> {
    Set(
      conversations.compactMap { conversation in
        guard let identity = playbackIdentity(for: conversation),
          pendingPlaybackIdentities.contains(identity)
        else { return nil }
        return conversation.owner?.id
      })
  }

  func conversationPlaybackMuted(_ conversation: OverlayConversation) -> Bool? {
    if conversation.channel == "0" { return globalPlaybackMuted }
    return playbackIdentity(for: conversation).flatMap { playbackMutes[$0] }
      .map { globalPlaybackMuted == true || $0 }
  }

  func canToggleConversationMicrophone(_ conversation: OverlayConversation) -> Bool {
    if conversation.channel == "0" {
      return !channelStatusUnavailable && channelHudStates["0"] != nil
    }
    guard !channelStatusUnavailable, let owner = conversation.owner,
      OverlayChannelStatusView.toggleDigit(for: conversation.channel) != nil,
      let current = currentMicrophoneOwners[conversation.id]
    else { return false }
    return current.id == owner.id && current.channel == owner.channel
      && current.channel == conversation.channel
  }

  func conversationMicrophoneOpen(_ conversation: OverlayConversation) -> Bool {
    canToggleConversationMicrophone(conversation)
      && channelHudStates[conversation.channel]?.open == true
  }

  func toggleConversationMicrophone(
    _ conversation: OverlayConversation, keepsAgentList: Bool = false,
    preservesPresentation: Bool = false
  ) async {
    guard canToggleConversationMicrophone(conversation),
      let digit = OverlayChannelStatusView.toggleDigit(for: conversation.channel)
    else { return }
    await toggleAgentChannel(
      digit, keepsAgentList: keepsAgentList, preservesPresentation: preservesPresentation)
  }

  func toggleConversationPlayback(_ conversation: OverlayConversation) async {
    if conversation.channel == "0" {
      await toggleGlobalPlayback()
      return
    }
    guard let identity = playbackIdentity(for: conversation) else { return }
    await togglePlayback(identity)
  }

  func toggleChannelPlayback(_ channel: String) async {
    if channel == "0" {
      await toggleGlobalPlayback()
      return
    }
    guard let identity = playbackIdentity(for: channel) else { return }
    await togglePlayback(identity)
  }

  private func toggleGlobalPlayback() async {
    guard let muted = globalPlaybackMuted, !globalPlaybackPending else { return }
    globalPlaybackPending = true
    playbackPreferenceRevision &+= 1
    defer {
      globalPlaybackPending = false
      playbackPreferenceRevision &+= 1
    }
    do {
      try await RealAgentBridgeInstaller.setGlobalPlaybackMuted(!muted)
      globalPlaybackMuted = await RealAgentBridgeInstaller.globalPlaybackMuteSnapshot()
      playbackPreferenceError =
        globalPlaybackMuted == nil
        ? String(localized: "Playback status unavailable") : nil
    } catch {
      playbackPreferenceError = error.userFacingMessage
    }
  }

  private func togglePlayback(_ identity: AgentPlaybackIdentity) async {
    guard let muted = playbackMutes[identity],
      !pendingPlaybackIdentities.contains(identity)
    else { return }
    pendingPlaybackIdentities.insert(identity)
    playbackPreferenceRevision &+= 1
    defer {
      pendingPlaybackIdentities.remove(identity)
      playbackPreferenceRevision &+= 1
    }
    do {
      try await RealAgentBridgeInstaller.setPlaybackMuted(!muted, for: identity)
      // Show the owner's durable receipt, never an optimistic button state.
      let snapshot = await RealAgentBridgeInstaller.playbackMuteSnapshot(for: [identity])
      playbackMutes[identity] = snapshot[identity]
      playbackPreferenceError =
        snapshot[identity] == nil
        ? String(localized: "Playback status unavailable") : nil
    } catch {
      playbackPreferenceError = error.userFacingMessage
    }
  }

  private func refreshPlaybackMutes() async {
    let revision = playbackPreferenceRevision
    let broadcastRevision = broadcastLedger.revision
    let roster = channelRoster
    var candidates: [String: AgentPlaybackIdentity] = [:]
    for (channel, hud) in channelHudStates {
      guard let provider = hud.provider, let session = hud.providerSessionID,
        !provider.isEmpty, !session.isEmpty
      else { continue }
      // The candidate locates the lease; its bus is replaced by that lease's bus.
      candidates[channel] = AgentPlaybackIdentity(
        provider: provider, session: session, bus: agentConversationBusPath())
    }
    let bound = await RealAgentBridgeInstaller.boundPlaybackAgents(for: candidates)
    let identities = Set(bound.values.map(\.identity))
      .union(conversations.compactMap { playbackIdentity(for: $0) })
    let snapshot = await RealAgentBridgeInstaller.playbackMuteSnapshot(for: identities)
    // Receipts only: the row projection below fails open to `.on`, and the
    // ledger keeps which identities actually had a receipt.
    let broadcastReceipts = await RealAgentBridgeInstaller.broadcastPolicyReceipts(for: identities)
    let globalSnapshot = await RealAgentBridgeInstaller.globalPlaybackMuteSnapshot()
    let panelFocusAvailable = await detectAgentPanelFocusAvailability()
    guard !Task.isCancelled, revision == playbackPreferenceRevision, roster == channelRoster else {
      return
    }
    setAgentPanelFocusAvailable(panelFocusAvailable)
    // This runs every 500 ms. An Observation write invalidates every reader
    // even when the value is equal, and the open conversation reads its
    // playback mute, so an unchanged poll re-evaluated it twice a second
    // (UI-88, hania on Silver 23 X: 37% of a core at rest, 16% in mini).
    applyBoundAgents(bound)
    // A reception change during this poll makes its receipts older than the
    // change's read-back; the next poll paints them instead.
    if broadcastLedger.admitsPoll(startedAt: broadcastRevision) {
      if broadcastPolicies != broadcastReceipts { broadcastPolicies = broadcastReceipts }
      broadcastLedger.noteReceipts(Set(broadcastReceipts.keys))
    }
    if !globalPlaybackPending, globalPlaybackMuted != globalSnapshot {
      globalPlaybackMuted = globalSnapshot
    }
    // A poll started before a click may carry the old receipt for that identity.
    let retained = playbackMutes.filter { pendingPlaybackIdentities.contains($0.key) }
    let mutes = snapshot.filter { !pendingPlaybackIdentities.contains($0.key) }
      .merging(retained, uniquingKeysWith: { _, current in current })
    if playbackMutes != mutes { playbackMutes = mutes }
  }

  /// The conversation's replies not read yet: neither viewed nor heard. A
  /// reply whose playback finished (`spoken`, the state its bubble reads as
  /// "Spoken") was heard to the end, so it counts as read (L14b,
  /// 2026-11-07); an interrupted, failed or refused one stays unread.
  func unreadReplies(in conversation: OverlayConversation) -> Int {
    // Read the observed set once, while preserving the current rule that
    // replies heard to completion are already read.
    let viewed = viewedReplyIDs
    return conversation.messages.filter { message in
      message.kind == .reply && !viewed.contains(message.id)
        && message.playback?.state != "spoken"
    }.count
  }

  /// Viewing only changes presentation metadata. Capture stays controller-owned.
  func selectConversation(_ id: String?, expand: Bool = true) {
    selectConversation(id, expansion: expand ? .user : nil)
  }

  /// `expansion` names who opened the surface: a click is the user's choice,
  /// a followed reply or roster change is automatic. Nil keeps the form.
  private func selectConversation(_ id: String?, expansion: OverlayPresentationCause?) {
    guard id == nil || conversations.contains(where: { $0.id == id }) else { return }
    // Any surface change ends the chooser, so a list no longer shown never
    // keeps the wheel and the left click.
    endAgentChoosing()
    revisionFocusCommitTask?.cancel()
    revisionFocusCommitTask = nil
    selectedConversationID = id
    composerTargetRevision = UUID()
    windowContentSurface = id == nil ? .transcription : .agents
    if let id { lastAgentConversationID = id }
    conversationFocusRevision &+= 1
    showsAgentMonitor = false
    pendingChannelConversation = nil
    if id != nil, let expansion {
      expandAgentSurface(cause: expansion)
    } else {
      onChannelPresentationChanged?()
    }
    markVisibleConversationRead()
  }

  /// Maciej (2026-10-16): clicking an agent's name in its reply bubble opens that agent's chat.
  func openConversation(for owner: OverlayConversationOwner) {
    guard let target = conversations.first(where: { $0.owner?.id == owner.id })?.id else { return }
    selectConversation(target)
  }

  func showTranscription() {
    rememberAgentsView()
    selectConversation(nil)
    expandAgentSurface(cause: .user)
  }

  /// The Agents view the window showed when it last left for the
  /// transcription: an open conversation (`lastAgentConversationID`, with the
  /// panes as they were) or the agents list with no conversation, in the
  /// layout it had. Nil until the window has left an Agents view.
  enum RememberedAgentsView: Equatable {
    case conversation
    case monitor(OverlayAgentsLayout)
  }
  @ObservationIgnored private(set) var rememberedAgentsView: RememberedAgentsView?

  /// Folding keeps the surface, so a fold does not forget the view either.
  private func rememberAgentsView() {
    guard windowContentSurface == .agents else { return }
    if selectedConversationID != nil {
      rememberedAgentsView = .conversation
    } else if showsAgentMonitor || agentsLayout == .agents {
      rememberedAgentsView = .monitor(agentsLayout == .rail ? .agents : agentsLayout)
    }
  }

  /// From the expanded transcription the Agents control and "Show agents"
  /// return to the Agents view the user left. False when there is none.
  private func restoreRememberedAgentsView() -> Bool {
    switch rememberedAgentsView {
    case .conversation:
      guard let last = lastAgentConversationID,
        conversations.contains(where: { $0.id == last })
      else { return false }
      // The panes stay as the user left them, folded list or split.
      selectConversation(last)
      return true
    case .monitor(let layout):
      setAgentsLayout(layout)
      showAgentMonitor()
      return true
    case nil:
      return false
    }
  }

  /// "Show agents" in the header menu.
  func showAgents() {
    if !isCollapsed, windowContentSurface == .transcription, restoreRememberedAgentsView() {
      return
    }
    showAgentMonitor()
  }

  func showAgentMonitor(expand: Bool = true) {
    showAgentMonitor(expansion: expand ? .user : nil)
  }

  private func showAgentMonitor(expansion: OverlayPresentationCause?) {
    windowContentSurface = .agents
    if agentsLayout == .rail { setAgentsLayout(.split) }
    onAgentSidebarPresented?()
    pendingChannelConversation = nil
    if agentListPinned {
      // The explicit pane choice already presents the roster.
      agentDrawerFocusRevision &+= 1
    } else {
      showsAgentMonitor = true
    }
    if let expansion {
      expandAgentSurface(cause: expansion)
    } else {
      onChannelPresentationChanged?()
    }
  }

  /// The Agents button. Founder, 2026-10-15: reaching an agent took mini →
  /// midi → drawer → conversation. One press opens the conversation itself;
  /// in a conversation the press opens the drawer to change agents, and on
  /// the drawer it closes it. The drawer opens first only with nothing to show.
  func toggleAgentSidebar() {
    // Only the folded Fiszki header is the Intercom router. In the expanded
    // window the same control switches the window to its Agents view.
    if isVerticalIntercom && isCollapsed {
      onRevealIntercom?()
      return
    }
    // Maciej, 2026-10-19 08:52: "całe nagrywanie agentowe przenosimy na
    // przycisk fioletowy, który nam rozwija agenta, jeśli jest zwinięty. I
    // jeśli już ma nagranie, to po prostu pulsuje jako mikrofon." While a
    // channel records, the press opens that agent; on it, the press stops it.
    if let recording = recordingAgentConversationID {
      if agentsButtonStopsRecording {
        if let conversation = conversations.first(where: { $0.id == recording }) {
          Task { await toggleConversationMicrophone(conversation) }
        }
      } else {
        selectConversation(recording)
      }
      return
    }
    // From the expanded transcription the press returns to the Agents view
    // the user left, conversation or list, before any automatic destination.
    if !isCollapsed, windowContentSurface == .transcription, restoreRememberedAgentsView() {
      return
    }
    if showsAgentMonitor && !isCollapsed {
      // The next press from the transcription brings this list back.
      rememberAgentsView()
      hideAgentSidebar()
    } else if !isCollapsed && selectedConversationID != nil {
      showAgentMonitor()
    } else if let destination = agentDestinationConversationID {
      selectConversation(destination)
    } else {
      showAgentMonitor()
    }
  }

  /// The conversation whose microphone is open: the one on screen when it
  /// records, else the lowest open channel's.
  var recordingAgentConversationID: String? {
    let recording = conversations.filter { conversationMicrophoneOpen($0) }
    if let selectedConversationID, recording.contains(where: { $0.id == selectedConversationID }) {
      return selectedConversationID
    }
    return recording.min { $0.channel < $1.channel }?.id
  }

  /// The recording agent is on screen, so the Agents press is its stop. In
  /// mini the press is always the stop, whichever channel records (Maciej,
  /// 2026-10-20: "intuicyjnie to jest zatrzymanie nadawania do tego, co
  /// aktualnie jest w nasłuchu"); it never opens another channel or the monitor.
  var agentsButtonStopsRecording: Bool {
    guard let recording = recordingAgentConversationID else { return false }
    if presentationMode == .mini { return true }
    return !isCollapsed && !showsAgentMonitor && selectedConversationID == recording
  }

  /// Where one press on Agents lands: the conversation with the newest unread
  /// reply, else the one viewed last, else the most recent live conversation (or the
  /// only one, even empty).
  var agentDestinationConversationID: String? {
    let live = conversations.filter { conversation in
      guard let owner = conversation.owner else { return true }
      return !archivedAgentOwners.contains { $0.id == owner.id && $0.channel == owner.channel }
    }
    func newest(_ candidates: [OverlayConversation]) -> OverlayConversation? {
      candidates.max {
        $0.maxMessageOrder < $1.maxMessageOrder
      }
    }
    if let unread = newest(live.filter { unreadReplies(in: $0) > 0 }) { return unread.id }
    if let last = lastAgentConversationID, conversations.contains(where: { $0.id == last }) {
      return last
    }
    if live.count == 1 { return live[0].id }
    return newest(live.filter { !$0.messages.isEmpty })?.id
  }

  /// The list now covers the conversation, so its selected row takes the
  /// keyboard the hidden composer gave up (2026-10-19).
  func focusAgentRoster() {
    agentDrawerFocusRevision &+= 1
  }

  func hideAgentSidebar() {
    endAgentChoosing()
    showsAgentMonitor = false
    setAgentsLayout(.rail)
    windowContentSurface = selectedConversationID == nil ? .transcription : .agents
    markVisibleConversationRead()
    onChannelPresentationChanged?()
  }

  // MARK: Middle-click agent chooser

  /// Maciej, 2026-10-17 12:19Z–12:23Z: a middle click opens the agents with
  /// the first row focused and takes the wheel from other apps; the wheel moves
  /// the focus, a left click opens that agent's conversation, and a middle
  /// click opens its microphone until the next middle click, anywhere, which
  /// closes and sends. A microphone clicked in the list disarms that next
  /// click, so nothing is locked. Rust classifies the clicks and holds the
  /// capture lease; this machine owns the targets.
  enum AgentGesturePhase: Equatable {
    case idle
    /// The list is up and holds the wheel, the left click and Escape.
    case choosing(focus: String?)
    /// The gesture opened this channel; the next middle click closes it.
    case talking(channel: String)
  }

  private(set) var agentGesturePhase: AgentGesturePhase = .idle

  /// The vertical Intercom hosts the chooser instead of the big overlay: the
  /// wheel walks its rows and a left click opens that row's conversation
  /// there (Maciej, 2026-10-23 seal: "mieliśmy przenieść … na ten nowy
  /// lewitujący widget, a to nie zostało zrobione"). The middle click and the
  /// capture lease stay this machine's; only the surface changes.
  struct AgentChooserHost {
    /// The rows the widget shows, in its order.
    let targets: () -> [OverlayConversation]
    let open: (String) -> Void
  }
  @ObservationIgnored var agentChooserHost: AgentChooserHost?
  /// Test seam over the Rust capture lease. Each renewal holds it 30 s.
  @ObservationIgnored var agentChooserCapture: (Bool) -> Void = {
    setAgentChooserCapture(active: $0)
  }
  /// Choosing without input this long hands the wheel back.
  @ObservationIgnored var agentChooserIdleSeconds: Double = 20
  @ObservationIgnored private var agentChooserIdleTask: Task<Void, Never>?

  var agentChooserOpen: Bool {
    if case .choosing = agentGesturePhase { return true }
    return false
  }

  var agentGestureFocusID: String? {
    if case .choosing(let focus) = agentGesturePhase { return focus }
    return nil
  }

  /// What the list on screen shows, in its order: 0 · All, then the roster,
  /// the conversation already open included, at every window width. A host
  /// lists its own rows.
  var agentGestureTargets: [OverlayConversation] {
    if let agentChooserHost { return agentChooserHost.targets() }
    let current = OverlayChannelStatusView.currentConversations(
      conversations: conversations, archivedOwners: archivedAgentOwners,
      hudStates: channelHudStates)
    return OverlayChannelStatusView.rosterOrder(
      current: current, channels: visibleChannelRows.filter { $0.channel != "0" }
    ).filter { !$0.isHumanInbox }
  }

  private var agentListOnScreen: Bool {
    !isCollapsed && (showsAgentMonitor || agentListPinned)
  }

  func handleAgentGesture(_ input: CsAgentGestureInput) {
    switch (agentGesturePhase, input) {
    case (.idle, .middleClick):
      beginAgentChoosing()
    case (.choosing(let focus), .middleClick):
      talkToAgent(focus)
    case (.talking(let channel), .middleClick):
      finishAgentTalk(channel)
    case (.choosing(let focus), .scroll(let steps)):
      moveAgentFocus(from: focus, by: Int(steps))
    case (.choosing(let focus), .leftClick):
      endAgentChoosing()
      guard let focus else { break }
      if let agentChooserHost { agentChooserHost.open(focus) } else { chooseConversation(focus) }
    case (.choosing, .cancel):
      // The hosted chooser never opened the big overlay's list.
      if agentChooserHost == nil { hideAgentSidebar() } else { endAgentChoosing() }
    case (_, .scroll), (_, .leftClick), (_, .cancel):
      // A lease that outlived its chooser: hand the input back now.
      agentChooserCapture(false)
    }
  }

  /// The pointer entering a row focuses it while choosing.
  func hoverAgentGestureTarget(_ id: String) {
    guard agentChooserOpen, agentGestureFocusID != id,
      agentGestureTargets.contains(where: { $0.id == id })
    else { return }
    agentGesturePhase = .choosing(focus: id)
    renewAgentChooser()
  }

  private func beginAgentChoosing() {
    if agentChooserHost == nil { showAgentMonitor(expansion: .user) }
    agentGesturePhase = .choosing(focus: agentGestureTargets.first?.id)
    renewAgentChooser()
  }

  private func moveAgentFocus(from focus: String?, by steps: Int) {
    // Something else took the surface while choosing: the wheel brings it back.
    if agentChooserHost == nil, !agentListOnScreen { showAgentMonitor(expansion: .user) }
    let targets = agentGestureTargets
    if !targets.isEmpty {
      let current = focus.flatMap { id in targets.firstIndex { $0.id == id } }
      let next = current.map { min(max($0 + steps, 0), targets.count - 1) } ?? 0
      agentGesturePhase = .choosing(focus: targets[next].id)
    }
    renewAgentChooser()
  }

  /// Every input renews the Rust lease and restarts the idle countdown.
  private func renewAgentChooser() {
    agentChooserCapture(true)
    agentChooserIdleTask?.cancel()
    let seconds = agentChooserIdleSeconds
    agentChooserIdleTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
      self?.endAgentChoosing()
    }
  }

  private func endAgentChoosing() {
    guard agentChooserOpen else { return }
    agentChooserIdleTask?.cancel()
    agentChooserIdleTask = nil
    agentGesturePhase = .idle
    agentChooserCapture(false)
  }

  private func talkToAgent(_ focus: String?) {
    guard let focus else {
      endAgentChoosing()
      return
    }
    guard let conversation = conversations.first(where: { $0.id == focus }),
      canToggleConversationMicrophone(conversation),
      // A dead reader cannot be spoken to; the list disables its microphone too.
      conversation.channel == "0" || channelHudStates[conversation.channel]?.followerAlive != false,
      let digit = OverlayChannelStatusView.toggleDigit(for: conversation.channel)
    else {
      // Nothing to talk to on this row: the chooser stays for another one.
      renewAgentChooser()
      return
    }
    endAgentChoosing()
    let channel = conversation.channel
    agentGesturePhase = .talking(channel: channel)
    // An open microphone stays open; the next middle click closes it.
    guard channelHudStates[channel]?.open != true else { return }
    // A stale error must not end this talk when the toggle below returns early
    // behind one still pending; a failure of this toggle sets a fresh one.
    channelToggleError = nil
    // A hosted take stays on the Intercom row; the big overlay follows nothing.
    let hosted = agentChooserHost != nil
    Task {
      await performAgentChannelToggle(digit, keepsAgentList: false, preservesPresentation: hosted)
      if channelToggleError != nil, agentGesturePhase == .talking(channel: channel) {
        agentGesturePhase = .idle
      }
    }
  }

  private func finishAgentTalk(_ channel: String) {
    // The opening toggle is still in flight; this click must not race it.
    guard !pendingChannelToggles.contains(channel) else { return }
    agentGesturePhase = .idle
    guard channelHudStates[channel]?.open == true,
      let digit = OverlayChannelStatusView.toggleDigit(for: channel)
    else {
      // The microphone closed some other way: this click starts over.
      beginAgentChoosing()
      return
    }
    let hosted = agentChooserHost != nil
    Task {
      await performAgentChannelToggle(digit, keepsAgentList: false, preservesPresentation: hosted)
    }
  }

  private func expandAgentSurface(cause: OverlayPresentationCause) {
    cancelAutoHide()
    applyPresentationMode(.expanded, cause: cause)
    onChannelPresentationChanged?()
  }

  /// Follow controller intent, never a name guessed from transcript text.
  /// A late observer snapshot may supply the matching conversation afterward.
  private func followChannelConversation(_ row: CsChannelRosterState) {
    if isVerticalIntercom {
      // In Fiszki mode, channel recording/presence lives in the intercom cards.
      // The main agents view is strictly opt-in and never automatically opened.
      return
    }
    pendingChannelConversation = row
    resolveChannelConversation()
    if channelOpenExpandsSurface { expandAgentSurface(cause: .automatic) }
  }

  /// Whether a channel the controller just opened unfolds the overlay onto the
  /// Agents canvas. With the channel map on, mini and compact keep their form:
  /// the strip's chip or counter already shows the open digit, and the chord
  /// is meant to be readable without unfolding (bus intercom spec §1, §14 W3).
  /// With the map off, or when the overlay is already expanded, the canvas
  /// follows the open channel as before. Replies, dictation and the preferred
  /// expansion keep their own paths.
  private var channelOpenExpandsSurface: Bool {
    expandedByDefault && !(channelMapEnabled && isCollapsed)
  }

  private func resolveChannelConversation() {
    guard let row = pendingChannelConversation else { return }
    windowContentSurface = .agents
    let matches = conversations.filter { conversation in
      guard conversation.channel == row.channel else { return false }
      if row.channel == "0" { return conversation.owner == nil }
      guard let provider = row.provider, let session = row.providerSessionId,
        let owner = conversation.owner
      else { return false }
      return owner.provider == provider && owner.providerSessionID == session
    }
    guard matches.count == 1 else {
      selectedConversationID = nil
      // No conversation to dock beside: the flag shows the roster, as the
      // column on a wide window or as the full-width list on a narrow one.
      showsAgentMonitor = true
      return
    }
    selectedConversationID = matches[0].id
    conversationFocusRevision &+= 1
    showsAgentMonitor = false
    pendingChannelConversation = nil
    markVisibleConversationRead()
  }

  func setConversationVisible(_ visible: Bool) {
    if conversationIsVisible != visible {
      conversationIsVisible = visible
    }
    markVisibleConversationRead()
  }

  func setIntercomVisible(_ visible: Bool) {
    if intercomWidgetIsVisible != visible {
      intercomWidgetIsVisible = visible
    }
  }

  private func markVisibleConversationRead() {
    guard conversationIsVisible, !isCollapsed, !showsAgentMonitor, let selectedConversation else {
      return
    }
    let unread = Set(selectedConversation.replyIDs).subtracting(viewedReplyIDs)
    guard !unread.isEmpty else { return }
    viewedReplyIDs.formUnion(unread)
    persistReadState()
  }

  /// Read marks live next to the delivery cursor, whose projections restore
  /// the history. Call before the first conversation snapshot.
  func restoreReadState(cacheRoot: URL) {
    readStateRoot = cacheRoot
    if let stored = OverlayReadStateStore.load(cacheRoot: cacheRoot) {
      viewedReplyIDs.formUnion(stored)
      readStateNeedsAdoption = false
    } else {
      readStateNeedsAdoption = !replyInventoryBaselined
    }
  }

  /// Without stored marks, everything already in the first inventory counts
  /// as read. Replies admitted after it stay unread until they are seen.
  private func adoptFirstInventoryAsReadIfUnmarked() {
    guard readStateNeedsAdoption else { return }
    readStateNeedsAdoption = false
    viewedReplyIDs.formUnion(conversations.flatMap(\.replyIDs))
    persistReadState()
  }

  /// A mark outlives its reply leaving the retained snapshot, so a reopened
  /// archive or a replayed id is still read. Past the limit, only marks of
  /// replies still retained are kept.
  private func pruneReadState(retaining retained: Set<String>) {
    guard viewedReplyIDs.count > Self.readStateRetentionLimit else { return }
    viewedReplyIDs.formIntersection(retained)
    persistReadState()
  }

  private func persistReadState() {
    guard let readStateRoot else { return }
    do {
      try OverlayReadStateStore.save(cacheRoot: readStateRoot, readReplyIDs: viewedReplyIDs)
    } catch {
      NSLog("codescribe: overlay read state not saved: \(error)")
    }
  }

  /// Unsent drafts live next to the read marks. Call before the first
  /// conversation snapshot: each draft returns to its exact conversation when
  /// that conversation appears, never to another owner on the same channel.
  func restoreComposerDrafts(cacheRoot: URL, now: Date = Date()) {
    composerDraftRoot = cacheRoot
    let stored = OverlayComposerDraftStore.load(cacheRoot: cacheRoot, now: now) ?? [:]
    storedComposerDrafts = stored
    unadoptedComposerDrafts = stored
    // A message still on the hold when the app died comes back to its
    // composer for review. A relaunch never publishes on its own; one that was
    // being handed to the helper may already have reached the agent.
    let interrupted = OverlayHeldSendStore.load(cacheRoot: cacheRoot).filter {
      $0.phase != .dispatched
    }
    for send in interrupted {
      // The warning does not depend on where the words end up: they may be
      // in the draft file already and still have reached the agent.
      if send.phase == .dispatching {
        textMessageErrors[send.conversationID] = String(
          localized:
            "x9bus quit while this message was being sent. It may already have reached the agent; check before sending it again."
        )
      }
      if let existing = unadoptedComposerDrafts[send.conversationID] {
        guard !existing.text.contains(send.text) else { continue }
        unadoptedComposerDrafts[send.conversationID] = .init(
          text: Self.mergeReturnedComposerDraft(
            existing: existing.text, returnedText: send.text),
          reply: existing.reply ?? send.reply,
          savedAt: now)
      } else {
        unadoptedComposerDrafts[send.conversationID] = .init(
          text: send.text, reply: send.reply, savedAt: now)
      }
    }
    adoptRestoredComposerDrafts(in: conversations)
    guard !interrupted.isEmpty else { return }
    persistComposerDrafts(now: now)
    // Drop the held file only once every message is safe in the draft file.
    if interrupted.allSatisfy({
      storedComposerDrafts[$0.conversationID]?.text.contains($0.text) == true
        || conversationDraft(for: $0.conversationID).contains($0.text)
    }) {
      try? OverlayHeldSendStore.save(cacheRoot: cacheRoot, sends: [])
    }
  }

  private func adoptRestoredComposerDrafts(in available: [OverlayConversation]) {
    guard !unadoptedComposerDrafts.isEmpty else { return }
    for conversation in available {
      guard let entry = unadoptedComposerDrafts.removeValue(forKey: conversation.id) else {
        continue
      }
      // Words typed since launch are newer than the file and stay.
      guard
        conversationDraft(for: conversation.id).trimmingCharacters(in: .whitespacesAndNewlines)
          .isEmpty
      else { continue }
      conversationDrafts[conversation.id] = entry.text
      if conversationReplies[conversation.id] == nil, let reply = entry.reply {
        conversationReplies[conversation.id] = reply
      }
    }
  }

  private func composerDraftsChanged(emptied: Bool) {
    guard composerDraftRoot != nil else { return }
    if emptied {
      // A sent or cleared draft leaves the file at once: a crash right after
      // Send must not bring the sent words back.
      persistComposerDrafts()
      return
    }
    guard composerDraftPersistTask == nil else { return }
    composerDraftPersistTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: OverlayState.composerDraftPersistDelay)
      guard let self, !Task.isCancelled else { return }
      self.persistComposerDrafts()
    }
  }

  /// Mirror every non-blank draft, and every restored draft still waiting for
  /// its conversation, to the private file.
  func persistComposerDrafts(now: Date = Date()) {
    composerDraftPersistTask?.cancel()
    composerDraftPersistTask = nil
    guard let composerDraftRoot else { return }
    var next = unadoptedComposerDrafts
    for (id, text) in conversationDrafts
    where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let reply = conversationReplies[id]
      if let stored = storedComposerDrafts[id], stored.text == text, stored.reply == reply {
        next[id] = stored
      } else {
        next[id] = OverlayComposerDraftStore.Entry(text: text, reply: reply, savedAt: now)
      }
    }
    guard next != storedComposerDrafts else { return }
    do {
      try OverlayComposerDraftStore.save(cacheRoot: composerDraftRoot, drafts: next)
      storedComposerDrafts = next
    } catch {
      NSLog("codescribe: composer drafts not saved: \(error)")
    }
  }

  // MARK: Held sends: the hold belongs to the UI

  /// Enter while a hold is set: freeze the message in the app and return at
  /// once, so the composer frees and the send path clears the draft as before.
  /// Nothing reaches the helper until the deadline or Send now.
  func holdConversationText(
    owner: OverlayConversationOwner?, text: String, reply: OverlayUserReplyReference?,
    alsoSentTo: [OverlayConversationOwner]
  ) async throws -> AgentBusTextPublication {
    let seconds = heldSendSeconds()
    guard seconds > 0 else {
      return try await dispatchConversationText(owner, text, reply, alsoSentTo)
    }
    let now = heldSendNow()
    let send = OverlayHeldSend(
      id: OverlayHeldSend.newID(), conversationID: owner?.id ?? "0", owner: owner, text: text,
      reply: reply, alsoSentTo: alsoSentTo, acceptedAt: now,
      deadline: now.addingTimeInterval(TimeInterval(seconds)), phase: .holding,
      messageID: OverlayHeldSend.newMessageID())
    heldSends.append(send)
    // The caller clears the only other copy (the draft) when this returns.
    do {
      try persistHeldSends()
    } catch {
      heldSends.removeAll { $0.id == send.id }
      throw error
    }
    refreshHeldSendRows(now: now)
    runHeldSendClock()
    return AgentBusTextPublication(
      messageID: send.id, holdUntil: ISO8601DateFormatter().string(from: send.deadline),
      recipients: [owner].compactMap { $0 } + alsoSentTo)
  }

  /// Held-message controls from both conversation surfaces. A local hold is
  /// the app's own; a bus message (a dictated take) stays the helper's.
  func controlDelivery(
    _ control: OverlayDeliveryControl, message: OverlayConversationMessage,
    owner: OverlayConversationOwner?, text: String?
  ) async throws {
    if OverlayHeldSend.isLocal(message.controlIdentity) {
      try await controlHeldSend(control, id: message.controlIdentity ?? message.id)
      return
    }
    guard let identity = message.controlIdentity else { throw CocoaError(.fileReadCorruptFile) }
    try await RealAgentBridgeInstaller.controlBusMessage(
      control, identity: message.captureSessionID ?? identity, owner: owner,
      busPath: message.busPath, text: text)
  }

  /// Cancel/Edit succeeds only while the message is on the clock: removing it
  /// then means zero publications. After that it already belongs to the bus.
  func controlHeldSend(_ control: OverlayDeliveryControl, id: String) async throws {
    switch control {
    case .withdraw:
      guard let index = heldSends.firstIndex(where: { $0.id == id }),
        heldSends[index].phase == .holding
      else { throw OverlayHeldSendError.alreadySending }
      heldSends.remove(at: index)
      do {
        try persistHeldSends()
      } catch {
        NSLog("codescribe: held sends not saved: \(error)")
      }
      refreshHeldSendRows(now: heldSendNow())
    case .release:
      guard let send = beginHeldDispatch(id) else { return }
      await completeHeldDispatch(send)
    case .revise:
      throw OverlayHeldSendError.alreadySending
    }
  }

  /// The deadline and Send now meet here. The phase moves before any await,
  /// so whichever comes first publishes and the other finds nothing to do.
  private func beginHeldDispatch(_ id: String) -> OverlayHeldSend? {
    guard let index = heldSends.firstIndex(where: { $0.id == id }),
      heldSends[index].phase == .holding
    else { return nil }
    heldSends[index].phase = .dispatching
    do {
      try persistHeldSends()
    } catch {
      NSLog("codescribe: held sends not saved: \(error)")
    }
    refreshHeldSendRows(now: heldSendNow())
    return heldSends[index]
  }

  private func completeHeldDispatch(_ send: OverlayHeldSend) async {
    do {
      let publication = try await Self.$activeHeldDispatchMessageID.withValue(send.messageID) {
        try await dispatchConversationText(
          send.owner, send.text, send.reply, send.alsoSentTo)
      }
      if !publication.skipped.isEmpty {
        if !publication.messageID.isEmpty {
          publishedMessageSkips[publication.messageID] = publication.skipped
        }
        textMessageErrors[send.conversationID] = Self.formatSkippedRecipientsNotice(
          publication.skipped)
      }
      if let index = heldSends.firstIndex(where: { $0.id == send.id }) {
        heldSends[index].phase = .dispatched
        if !publication.messageID.isEmpty {
          heldSends[index].messageID = publication.messageID
        }
        heldSends[index].dispatchedAt = heldSendNow()
      }
    } catch {
      // Refused: the words go back to the composer they came from, newer
      // typing kept in front of them, with the helper's reason beside it.
      heldSends.removeAll { $0.id == send.id }
      returnHeldSendToComposer(send)
      textMessageErrors[send.conversationID] = error.userFacingMessage
    }
    let now = heldSendNow()
    retireSettledHeldSends(seenIn: busConversationSource, now: now)
    do {
      try persistHeldSends()
    } catch {
      NSLog("codescribe: held sends not saved: \(error)")
    }
    refreshHeldSendRows(now: now)
    runHeldSendClock()
  }

  private func returnHeldSendToComposer(_ send: OverlayHeldSend) {
    let current = conversationDraft(for: send.conversationID)
    setPrivateConversationDraft(
      Self.mergeReturnedComposerDraft(existing: current, returnedText: send.text),
      for: send.conversationID)
    if conversationReplies[send.conversationID] == nil, let reply = send.reply {
      conversationReplies[send.conversationID] = reply
    }
    persistComposerDrafts()
  }

  /// Only messages the helper has not taken yet are restored after a crash.
  private func persistHeldSends() throws {
    guard let composerDraftRoot else { return }
    try OverlayHeldSendStore.save(
      cacheRoot: composerDraftRoot, sends: heldSends.filter { $0.phase != .dispatched })
  }

  /// One pass of the hold clock: due messages dispatch, settled rows retire,
  /// the countdown repaints. Returns the wait until the next visible change,
  /// or nil once nothing is held.
  @discardableResult
  func tickHeldSends() -> Duration? {
    let now = heldSendNow()
    for send in heldSends where send.phase == .holding && send.deadline <= now {
      if let started = beginHeldDispatch(send.id) {
        Task { @MainActor [weak self] in await self?.completeHeldDispatch(started) }
      }
    }
    retireSettledHeldSends(seenIn: busConversationSource, now: now)
    refreshHeldSendRows(now: now)
    guard !heldSends.isEmpty else { return nil }
    // Wake when a painted second changes or a deadline passes.
    let waits = heldSends.filter { $0.phase == .holding }.map { send -> TimeInterval in
      let remaining = send.deadline.timeIntervalSince(now)
      let fraction = remaining - remaining.rounded(.down)
      return fraction > 0.02 ? fraction : 1
    }
    let wait = min(waits.min() ?? 1, 1)
    return .milliseconds(max(20, Int((wait * 1000).rounded(.up))))
  }

  private func runHeldSendClock() {
    guard heldSendClockTask == nil, !heldSends.isEmpty else { return }
    heldSendClockTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        guard let wait = self?.tickHeldSends(), let sleep = self?.heldSendSleep else { break }
        await sleep(wait)
      }
      self?.heldSendClockTask = nil
    }
  }

  /// A published row gives way to the reader's copy, or after a short window.
  private func retireSettledHeldSends(seenIn conversations: [OverlayConversation], now: Date) {
    guard heldSends.contains(where: { $0.phase != .holding }) else { return }
    let published = Set(
      conversations.flatMap(\.messages).compactMap(\.controlIdentity))
    heldSends.removeAll { send in
      switch send.phase {
      case .holding:
        return false
      case .dispatching:
        guard let messageID = send.messageID else { return false }
        return published.contains(messageID)
      case .dispatched:
        guard let messageID = send.messageID else { return true }
        return published.contains(messageID)
          || now.timeIntervalSince(send.dispatchedAt ?? now) >= Self.heldSendSettleWindow
      }
    }
  }

  private func mergingHeldSends(into conversations: [OverlayConversation], now: Date)
    -> [OverlayConversation]
  {
    guard !heldSends.isEmpty else { return conversations }
    var merged = conversations
    for send in heldSends {
      // Only a conversation in the snapshot can be a composer target
      // (`availableComposerRecipients`), so the held row always has a home.
      guard let index = merged.firstIndex(where: { $0.id == send.conversationID }) else {
        continue
      }
      var messages = merged[index].messages
      messages.append(send.row(order: merged[index].maxMessageOrder + 1, now: now))
      merged[index].messages = messages
    }
    return merged
  }

  private func refreshHeldSendRows(now: Date) {
    retireSettledHeldSends(seenIn: busConversationSource, now: now)
    let next = mergingHeldSends(
      into: busConversationSource.map { $0.projectingDelivery(at: now) }, now: now)
    if conversations != next { conversations = next }
  }

  func applyConversationSnapshot(_ snapshot: OverlayChannelDeliverySnapshot, now: Date = Date()) {
    defer { reconcileDraftSyncOwners() }
    let playbackWasActive = selectedReplyPlaybackActive
    if archivedAgentOwners != snapshot.archivedOwners {
      archivedAgentOwners = snapshot.archivedOwners
      noteChannelMapLayout()
      onChannelPresentationChanged?()
    }
    applyChannelDelivery(snapshot.deliveries)
    reconcileAgentPanelFocusResults(snapshot.panelFocusResults)
    busConversationSource = snapshot.conversations
    retireSettledHeldSends(seenIn: snapshot.conversations, now: now)
    let projected = mergingHeldSends(
      into: snapshot.conversations.map { $0.projectingDelivery(at: now) }, now: now)
    if activeCaptureAttachmentSessions != snapshot.activeCaptureAttachmentSessions {
      activeCaptureAttachmentSessions = snapshot.activeCaptureAttachmentSessions
    }
    resolveWaitingCaptureAttachments(in: projected)
    recoverClosedCaptureAttachments(in: projected)
    adoptRestoredComposerDrafts(in: projected)
    guard conversations != projected else {
      // The first snapshot can already match the stored inventory, including
      // an empty one. That snapshot is still the baseline, so the next genuine
      // reply is an admission. A later identical snapshot is already baselined
      // and stays passive, including a first load that already holds history.
      if !replyInventoryBaselined {
        observedReplyIDs.formUnion(Set(conversations.flatMap(\.replyIDs)))
        replyInventoryBaselined = true
        adoptFirstInventoryAsReadIfUnmarked()
      }
      return
    }
    let controllerPending = pendingChannelConversation != nil
    conversations = projected
    // Loading saved history is an inventory change, not a fresh reply admission.
    // Its mirrored broadcast ids must stay passive as well.
    observedReplyIDs.formUnion(snapshot.historyReplyIDs)
    observedReplyIDs.formUnion(
      conversations.filter { conversation in
        guard let owner = conversation.owner else { return false }
        return archivedAgentOwners.contains { $0.id == owner.id && $0.channel == owner.channel }
      }.flatMap(\.replyIDs))
    if let selectedConversationID,
      !conversations.contains(where: { $0.id == selectedConversationID })
    {
      self.selectedConversationID = nil
      // Inventory can retire an owner, but cannot choose a different canvas.
      // Keep Agents open as its roster until the user picks another owner.
      if windowContentSurface == .agents { showsAgentMonitor = true }
    }
    resolveChannelConversation()
    let retained = Set(conversations.flatMap(\.replyIDs))
    pruneReadState(retaining: retained)
    replyControlErrors = replyControlErrors.filter { retained.contains($0.key) }
    followNewlyReceivedReply(preservingControllerFocus: controllerPending)
    markVisibleConversationRead()
    // Playback never reopens or selects a conversation. It only suspends an
    // existing automatic return; its end starts a full reading interval.
    // ACKs and identical polls leave the deadline alone.
    if playbackWasActive != selectedReplyPlaybackActive {
      restartAutoHideCountdown()
    }
    onChannelPresentationChanged?()
    freshReplyPresentationRequested = false
  }

  /// Live controller capture keeps the canvas, including the moment before a
  /// stale open-channel paint is corrected. A reply that arrives here stays
  /// in the existing unread inventory and must not bump the capture's focus
  /// revision out from under `followDictationCapturePresentation`.
  private var activeCaptureOwnsPresentation: Bool {
    recording || warmingUp || transcribing || channelAudioCaptureActive
  }

  /// The mounted composer reports focus and typing into presentation metadata.
  /// Neither fact is a conversation, a draft, or a document.
  func noteComposerEditorActive(_ active: Bool) {
    composerEditorActive = active
    noteAutoCollapseActivity()
  }

  func noteComposerTypingActivity() {
    composerTypingDeadline = nowProvider() + Self.composerTypingHorizon
    noteAutoCollapseActivity()
  }

  /// Active editor holds without a clock, blank draft included. Typing holds
  /// until the monotonic deadline, using the same `remaining > 0` cut as
  /// auto-hide: the instant at `now == deadline` has elapsed.
  private var composerRetainsAutomaticReplyFocus: Bool {
    if composerEditorActive { return true }
    guard let composerTypingDeadline else { return false }
    return composerTypingDeadline - nowProvider() > 0
  }

  /// Restart uses AppKit's current keyboard recipient when it holds text.
  /// A resting caret in an empty field after the typing horizon is idle
  /// (Founder, 2026-11-05), while recent typing and every unsent draft remain
  /// protected (Maciej, 2026-10-23).
  var founderComposing: Bool {
    OverlayConversationComposer.hasFocusedEditor()
      || (composerTypingDeadline.map { $0 - nowProvider() > 0 } ?? false)
      || conversationDrafts.values.contains {
        !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
      // A held message is the Founder's until it is handed to the helper; a
      // restart would turn an intended send into a draft.
      || heldSends.contains { $0.phase != .dispatched }
  }

  /// Bring the owner of one newly admitted message to the Founder into the
  /// existing surface. Only an agent's reply on its own channel or a message
  /// to her inbox moves the selection; a message between agents and anything
  /// on channel 0 never does and stays unread where it lies (Founder decision
  /// 2026-10-26). History, a repeated id, playback or ACK of a known id, and
  /// an owner that is not unique stay where the user already is. Channel
  /// number, display name and reply text are not identity.
  private func followNewlyReceivedReply(preservingControllerFocus: Bool) {
    let current = Set(conversations.flatMap(\.replyIDs))
    let fresh = replyInventoryBaselined ? current.subtracting(observedReplyIDs) : []
    observedReplyIDs.formUnion(current)
    let establishingInventory = !replyInventoryBaselined
    replyInventoryBaselined = true
    if establishingInventory { adoptFirstInventoryAsReadIfUnmarked() }
    // Inventory is already updated. A retained composer consumes the admission
    // here, so the horizon ending later cannot select that owner.
    guard !establishingInventory, !fresh.isEmpty, !preservingControllerFocus,
      !activeCaptureOwnsPresentation,
      !composerRetainsAutomaticReplyFocus
    else { return }
    let addressed = repliesAddressedToFounder(among: fresh)
    guard !addressed.isEmpty else { return }
    guard let conversation = ownedConversation(forNewReplies: addressed) else {
      traceUnownedAdmission(addressed)
      return
    }
    let note = [
      "reply=\(addressed.sorted().joined(separator: ","))",
      "owner=\(Self.traceOwner(conversation.owner))",
      "source=\(traceSources(of: addressed))",
      "from=\(traceSelectedChannel) to=\(conversation.channel)",
    ].joined(separator: " ")
    OverlayPresentationTrace.shared.record(.conversationAutoSelected, note: note)
    if !isVerticalIntercom {
      if selectedConversationID == conversation.id {
        if isCollapsed && expandedByDefault { expandAgentSurface(cause: .automatic) }
      } else {
        selectConversation(conversation.id, expansion: expandedByDefault ? .automatic : nil)
      }
    }
    // A fresh reply is content activity for an already expanded surface.
    noteAutoCollapseActivity()
    // The selection callback above is an ordinary repaint. The snapshot's
    // own callback, still ahead, is the one that may ask the panel to show.
    freshReplyPresentationRequested = true
  }

  /// Fresh replies the Founder is the reader of: an agent's reply on its own
  /// channel (no peer destination) or a message to her inbox (channel 10).
  /// A peer message to channel 1–9 and any reply that sits in channel 0 are
  /// left out and traced as skipped; they were already added to the observed
  /// inventory, so a later poll cannot admit them again.
  private func repliesAddressedToFounder(among fresh: Set<String>) -> Set<String> {
    let onChannelZero = Set(conversations.filter { $0.channel == "0" }.flatMap(\.replyIDs))
    var addressed = Set<String>()
    for id in fresh.sorted() {
      let message = freshReply(id)
      let source = message?.sourceChannel
      let reason: String
      if onChannelZero.contains(id) {
        reason = "channel-0"
      } else if source == nil || source == "10" {
        addressed.insert(id)
        continue
      } else {
        reason = "agent-to-agent"
      }
      let note = [
        "reply=\(id)",
        "owner=\(Self.traceOwner(message?.owner))",
        "source=\(source ?? "-")",
        "reason=\(reason) stays=\(traceSelectedChannel)",
      ].joined(separator: " ")
      OverlayPresentationTrace.shared.record(.conversationAutoSkipped, note: note)
    }
    return addressed
  }

  /// Replies to the Founder without one owning conversation stay where the
  /// user is: two authors are ambiguous, and an author without its own
  /// conversation has no owner here.
  private func traceUnownedAdmission(_ ids: Set<String>) {
    let authors = Set(ids.compactMap { freshReply($0)?.owner?.id })
    let reason = authors.count > 1 ? "ambiguous_owner" : "no_owner"
    let owners = Set(ids.map { Self.traceOwner(freshReply($0)?.owner) }).sorted()
    let note = [
      "reply=\(ids.sorted().joined(separator: ","))",
      "owner=\(owners.joined(separator: ","))",
      "source=\(traceSources(of: ids))",
      "reason=\(reason) stays=\(traceSelectedChannel)",
    ].joined(separator: " ")
    OverlayPresentationTrace.shared.record(.conversationAutoSkipped, note: note)
  }

  private func freshReply(_ id: String) -> OverlayConversationMessage? {
    for conversation in conversations {
      if let message = conversation.messages.first(where: { $0.kind == .reply && $0.id == id }) {
        return message
      }
    }
    return nil
  }

  /// Owner ids join their parts with NUL; the trace line needs printable
  /// text, and eight characters of the session and the lease suffice.
  private static func traceOwner(_ owner: OverlayConversationOwner?) -> String {
    guard let owner else { return "-" }
    return "\(owner.provider):\(owner.providerSessionID.prefix(8)):\(owner.leaseID.prefix(8))"
  }

  private func traceSources(of ids: Set<String>) -> String {
    Set(ids.map { freshReply($0)?.sourceChannel ?? "-" }).sorted().joined(separator: ",")
  }

  private var traceSelectedChannel: String {
    conversations.first { $0.id == selectedConversationID }?.channel ?? "-"
  }

  /// Focus follows the private owner id (provider, session, lease) of the
  /// replies addressed to the Founder. Channel 0 is not an owner, and two
  /// owners in one snapshot are not a guess.
  private func ownedConversation(forNewReplies fresh: Set<String>) -> OverlayConversation? {
    var match: OverlayConversation?
    for conversation in conversations {
      guard let conversationOwner = conversation.owner else { continue }
      let claimed = Set(
        conversation.messages.compactMap { message -> String? in
          guard message.kind == .reply, fresh.contains(message.id),
            let owner = message.owner,
            owner.id == conversationOwner.id,
            owner.provider == conversationOwner.provider,
            owner.providerSessionID == conversationOwner.providerSessionID
          else { return nil }
          return message.id
        })
      guard !claimed.isEmpty else { continue }
      guard claimed == fresh, match == nil else { return nil }
      match = conversation
    }
    return match
  }

  var conversationDrafts: [String: String] = [:] {
    didSet {
      var changed = false
      var emptied = false
      for id in Set(oldValue.keys).union(conversationDrafts.keys) {
        if !OverlayComposerProseEdit.identical(oldValue[id] ?? "", conversationDrafts[id] ?? "") {
          conversationDraftRevisions[id] = UUID()
          conversationDraftReceipts.removeValue(forKey: id)
          changed = true
          emptied =
            emptied
            || (conversationDrafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
              .isEmpty
        }
      }
      if changed { composerDraftsChanged(emptied: emptied) }
    }
  }
  /// Groups own only membership/epoch metadata; the dictionary is keyed by exact owner.
  var conversationDraftGroups: [OverlayDraftSyncGroup] = []
  var armedDraftSyncConversationID: String?
  @ObservationIgnored var conversationDraftRevisions: [String: UUID] = [:]
  @ObservationIgnored var conversationReplyRevisions: [String: UUID] = [:]
  @ObservationIgnored var conversationDraftReceipts: [String: OverlayComposerDraftPublication] = [:]
  var conversationReplies: [String: OverlayUserReplyReference] = [:] {
    didSet {
      var changed = false
      for id in Set(oldValue.keys).union(conversationReplies.keys) {
        if oldValue[id] != conversationReplies[id] {
          conversationReplyRevisions[id] = UUID()
          conversationDraftReceipts.removeValue(forKey: id)
          changed = true
        }
      }
      if changed { composerDraftsChanged(emptied: false) }
    }
  }
  var draftCapture = OverlayDraftCapture()
  struct CaptureAttachmentDraft {
    var target: OverlayCaptureAttachmentTarget?
    var paths: [String]
    var captureSessionID: String? = nil
    var pastedAt: Date = Date()
  }
  @ObservationIgnored private var activeCaptureAttachmentSessions:
    [OverlayCaptureAttachmentSession] = []
  private(set) var captureAttachmentDrafts: [String: CaptureAttachmentDraft] = [:]
  private(set) var pendingCaptureAttachmentSends: Set<String> = []
  private(set) var captureAttachmentErrors: [String: String] = [:]
  @ObservationIgnored var publishCaptureAttachments:
    @MainActor ([String], OverlayCaptureAttachmentTarget) async throws -> Void = { paths, target in
      try await RealAgentBridgeInstaller.stageCaptureAttachments(paths: paths, target: target)
    }
  @ObservationIgnored private(set) var pendingDraftProjections:
    [String: CsTranscriptProjectionEvent] = [:]
  @ObservationIgnored private var otherComposerOwnsCapture: (() -> Bool)?
  private(set) var pendingTextMessages: Set<String> = []
  private(set) var textMessageErrors: [String: String] = [:]
  var publishedMessageSkips: [String: [AgentBusSkippedRecipient]] = [:]
  private(set) var conversationFocusRevision: UInt64 = 0 {
    didSet { channelObservationSource?.wake() }
  }
  @ObservationIgnored var publishConversationText:
    @MainActor (
      OverlayConversationOwner?, String, OverlayUserReplyReference?, [OverlayConversationOwner]
    ) async throws -> AgentBusTextPublication =
      {
        owner, text, reply, alsoSentTo in
        try await RealAgentBridgeInstaller.sendBusText(
          owner: owner, text: text, userReplyTo: reply, alsoSentTo: alsoSentTo)
      }

  static func formatSkippedRecipientsNotice(_ skipped: [AgentBusSkippedRecipient]) -> String? {
    guard !skipped.isEmpty else { return nil }
    return skipped.map { item in
      String(
        localized: "Skipped \(item.displayName) (channel \(item.channel)): \(item.reasonText)",
        comment: "Line under a conversation after a broadcast skipped an agent: name, channel, why")
    }.joined(separator: "; ")
  }

  func sendConversationText(_ conversation: OverlayConversation) async {
    // The open conversation is the destination. A linked draft goes to every
    // linked agent instead: the inbox has no destination of its own, and
    // 0 · All with a chosen set sends only to that set.
    guard composerTargetIsAvailable(conversation) || conversation.isHumanInbox else { return }
    if hasSynchronizedDraft(conversation.id) {
      await sendSynchronizedDraft(from: conversation)
      return
    }
    guard !conversation.isHumanInbox else { return }
    let destination = conversation
    let draft = conversationDraft(for: conversation.id)
    let hasWaitingCaptureAttachments =
      captureAttachmentDrafts[conversation.id]?.target == nil
      && !(captureAttachmentDrafts[conversation.id]?.paths.isEmpty ?? true)
      && !pendingCaptureAttachmentSends.contains(conversation.id)
    guard conversation.owner != nil || conversation.channel == "0",
      !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || hasWaitingCaptureAttachments,
      !pendingTextMessages.contains(conversation.id)
    else { return }
    pendingTextMessages.insert(conversation.id)
    let reply = conversationReplies[conversation.id]
    let draftRevision = conversationDraftRevisions[conversation.id]
    let replyRevision = conversationReplyRevisions[conversation.id]
    textMessageErrors.removeValue(forKey: conversation.id)
    defer { pendingTextMessages.remove(conversation.id) }
    // Files pasted after the words, while the capture still waited for a
    // segment that never came, ride with the message the Founder sends now
    // instead of waiting for a take that is not coming (Maciej, 2026-10-23:
    // "wyślę załącznik, to już nie trafia nigdy, nawet na Enter").
    let adopted = adoptWaitingCaptureAttachments(in: conversation.id)
    let parts = ConversationDraft.split(draft)
    let outgoing =
      adopted.isEmpty
      ? draft
      : ConversationDraft.compose(text: parts.text, attachments: parts.attachments + adopted)
    guard !outgoing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    do {
      let publication = try await publishConversationText(destination.owner, outgoing, reply, [])
      // A newer draft or reply belongs to the Founder, even if publication finishes late.
      if conversationDraftRevisions[conversation.id] == draftRevision,
        conversationReplyRevisions[conversation.id] == replyRevision,
        conversationDraft(for: conversation.id) == draft
      {
        setConversationDraft("", for: conversation.id)
        if conversationReplies[conversation.id] == reply {
          conversationReplies.removeValue(forKey: conversation.id)
        }
      }
      if !publication.skipped.isEmpty {
        if !publication.messageID.isEmpty {
          publishedMessageSkips[publication.messageID] = publication.skipped
        }
        textMessageErrors[conversation.id] = Self.formatSkippedRecipientsNotice(publication.skipped)
      } else {
        textMessageErrors.removeValue(forKey: conversation.id)
      }
    } catch {
      textMessageErrors[conversation.id] = error.userFacingMessage
    }
  }

  private func draftPublication(
    for conversation: OverlayConversation, recipient: OverlayConversation
  )
    -> OverlayComposerDraftPublication?
  {
    guard let owner = conversation.owner else { return nil }
    return OverlayComposerDraftPublication(
      id: conversation.id, owner: owner, recipient: ComposerTarget(recipient),
      payload: conversationDraft(for: conversation.id),
      reply: conversationReplies[conversation.id],
      draftRevision: conversationDraftRevisions[conversation.id],
      replyRevision: conversationReplyRevisions[conversation.id])
  }

  private func draftPublicationIsCurrent(_ publication: OverlayComposerDraftPublication) -> Bool {
    guard let conversation = draftSyncConversations.first(where: { $0.id == publication.id }),
      let current = draftPublication(for: conversation, recipient: conversation)
    else { return false }
    return current == publication
  }

  private func draftPublicationOwnerIsCurrent(_ publication: OverlayComposerDraftPublication)
    -> Bool
  {
    resolveComposerRecipient(publication.recipient) != nil
      && draftSyncConversations.contains {
        $0.id == publication.id && $0.owner?.id == publication.owner.id
          && $0.channel == publication.owner.channel
          && $0.owner?.channel == publication.owner.channel
      }
  }

  /// Freeze each exact owner's own payload and reply. A late receipt may clear
  /// only that same edit generation; a changed draft, including ABA, survives.
  private func sendSynchronizedDraft(from conversation: OverlayConversation) async {
    reconcileDraftSyncOwners()
    guard let index = draftGroupIndex(for: conversation.id) else { return }
    let group = conversationDraftGroups[index]
    guard group.participants[conversation.id]?.owns(conversation) == true,
      pendingTextMessages.isDisjoint(with: group.members),
      pendingCaptureAttachmentSends.isDisjoint(with: group.members),
      !group.members.contains(where: { captureAttachmentDrafts[$0] != nil })
    else { return }
    let recipients = draftSyncConversations.filter { group.members.contains($0.id) }
    guard Set(recipients.map(\.id)) == group.members,
      recipients.allSatisfy({ group.participants[$0.id]?.owns($0) == true })
    else { return }
    // Each linked agent receives its own draft. The inbox and 0 · All are
    // sources only: no lease to publish to; their draft clears with the agents'.
    let agents = recipients.filter { $0.owner != nil }
    let publications = agents.compactMap { source in
      draftPublication(for: source, recipient: source)
    }
    // A member without a current owner must not silently drop one linked draft.
    guard publications.count == agents.count else { return }
    let frozen = publications.filter {
      !$0.payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    let pending = frozen.filter { conversationDraftReceipts[$0.id] != $0 }
    guard !pending.isEmpty else { return }
    pendingTextMessages.formUnion(group.members)
    defer { pendingTextMessages.subtract(group.members) }
    for recipient in pending { textMessageErrors.removeValue(forKey: recipient.id) }
    for recipient in pending {
      // Send authorized the frozen payload. Subsequent editing does not recall
      // it; only retirement/rebinding can cancel this exact recipient. A group
      // dissolving after another owner retires cannot cancel a surviving owner.
      guard draftPublicationOwnerIsCurrent(recipient),
        let destination = resolveComposerRecipient(recipient.recipient)
      else { continue }
      let id = recipient.id
      do {
        let alsoSentTo = Set(
          frozen.filter {
            $0.id != id && OverlayComposerProseEdit.identical($0.payload, recipient.payload)
              && draftPublicationOwnerIsCurrent($0)
          }.compactMap { resolveComposerRecipient($0.recipient)?.owner }
        )
        .filter { $0.id != destination.owner?.id }.sorted { $0.id < $1.id }
        let publication = try await publishConversationText(
          destination.owner, recipient.payload, recipient.reply, alsoSentTo)
        if !publication.skipped.isEmpty, !publication.messageID.isEmpty {
          publishedMessageSkips[publication.messageID] = publication.skipped
        }
        // Membership can retire while the publication is in flight. Its
        // receipt still belongs to an unchanged, still-current exact owner.
        if draftPublicationIsCurrent(recipient) {
          conversationDraftReceipts[id] = recipient
        }
      } catch {
        if draftPublicationOwnerIsCurrent(recipient) {
          textMessageErrors[id] = error.userFacingMessage
        }
      }
    }
    // Decided before any draft clears: clearing a draft drops its receipt
    // (the `conversationDrafts` observer), so this must be read first.
    let everyAgentHoldsItsReceipt = frozen.allSatisfy {
      conversationDraftReceipts[$0.id] == $0 && draftPublicationIsCurrent($0)
    }
    var cleared = false
    for recipient in frozen {
      guard conversationDraftReceipts[recipient.id] == recipient,
        draftPublicationIsCurrent(recipient)
      else { continue }
      conversationDrafts[recipient.id] = ""
      conversationReplies.removeValue(forKey: recipient.id)
      textMessageErrors.removeValue(forKey: recipient.id)
      cleared = true
    }
    // A source's draft is the same words: it clears once every linked agent
    // holds its receipt, and stays for a retry while any of them failed. The
    // set itself persists, on 0 · All as in the inbox (Maciej, 2026-10-30
    // 14:3x: "wyślij nie jest one shot"); only the chain or the menu changes it.
    if cleared, everyAgentHoldsItsReceipt {
      for source in recipients where source.owner == nil {
        conversationDrafts[source.id] = ""
        conversationReplies.removeValue(forKey: source.id)
        textMessageErrors.removeValue(forKey: source.id)
      }
    }
    // A partial send leaves failed/newer drafts intact. All subsequent input
    // starts at the resulting prose ends, while Sync membership stays enabled.
    if cleared, let current = conversationDraftGroups.firstIndex(where: { $0.id == group.id }) {
      resetDraftSyncEpoch(at: current)
    }
  }

  func toggleDraftMicrophone(in conversation: OverlayConversation) async {
    draftCapture.onStartResolved = { [weak self] in
      guard let self else { return }
      let waiting = Array(pendingDraftProjections.values)
      pendingDraftProjections.removeAll()
      for projection in waiting { admitComposerDelivery(projection, affectsCurrentCapture: false) }
    }
    // The take's audience is frozen at its request: only conversations linked
    // while the words are spoken may receive them (Roman's pre-join leak).
    let audience = draftGroupIndex(for: conversation.id).map { conversationDraftGroups[$0].members }
    await draftCapture.toggle(
      conversationID: conversation.id,
      busy: audioCaptureActive || otherComposerOwnsCapture?() == true,
      audience: audience ?? [conversation.id])
  }

  func draftMicrophoneBusy(in conversation: OverlayConversation) -> Bool {
    draftCapture.transitioning
      || (draftCapture.hasRequest && draftCapture.conversationID != conversation.id)
      || (!draftCapture.hasRequest && (audioCaptureActive || otherComposerOwnsCapture?() == true))
  }

  /// Return true only when the live voice lane takes responsibility for these
  /// paths. Ordinary draft dictation keeps its attachments for manual Send.
  func stageConversationAttachments(_ paths: [String], in conversation: OverlayConversation) -> Bool
  {
    // Sync is an explicit manual draft destination, including pasted files.
    guard !hasSynchronizedDraft(conversation.id) else { return false }
    guard !draftCapture.hasRequest else { return false }
    let existing = captureAttachmentDrafts[conversation.id]
    let target =
      existing?.target
      ?? conversation.messages.reversed().compactMap(\.activeCaptureAttachmentTarget).first
    guard target != nil || existing != nil || conversationMicrophoneOpen(conversation) else {
      return false
    }
    var staged = existing ?? CaptureAttachmentDraft(target: target, paths: [])
    if staged.captureSessionID == nil {
      staged.captureSessionID =
        target?.captureSessionID
        ?? captureSessionForPaste(in: conversation, at: staged.pastedAt)?.id
    }
    for path in paths where !staged.paths.contains(path) { staged.paths.append(path) }
    guard !staged.paths.isEmpty else { return false }
    captureAttachmentDrafts[conversation.id] = staged
    Task { await sendCaptureAttachments(in: conversation.id) }
    return true
  }

  /// A late first projection may resolve a paste only onto a capture already
  /// open at paste time, addressed to this exact conversation. A successor take
  /// cannot inherit pending files just because the same agent number is reused.
  private func captureSessionForPaste(in conversation: OverlayConversation, at pastedAt: Date)
    -> OverlayCaptureAttachmentSession?
  {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let plain = ISO8601DateFormatter()
    let candidates = activeCaptureAttachmentSessions.filter { session in
      guard session.includes(conversation),
        let opened = parser.date(from: session.openedAt) ?? plain.date(from: session.openedAt)
      else { return false }
      return opened <= pastedAt
    }
    let parents = Set(candidates.map { OverlayChannelDelivery.Bus.channelSessionID(of: $0.id) })
    let documents = Set(
      candidates.map(\.id).filter {
        $0 != OverlayChannelDelivery.Bus.channelSessionID(of: $0)
      })
    guard parents.count == 1, documents.count <= 1 else { return nil }
    return candidates.first(where: { documents.contains($0.id) }) ?? candidates.first
  }

  private func resolveWaitingCaptureAttachments(in projected: [OverlayConversation]) {
    for (id, original) in captureAttachmentDrafts where original.target == nil {
      guard let conversation = projected.first(where: { $0.id == id }),
        let session = captureSessionForPaste(in: conversation, at: original.pastedAt),
        original.captureSessionID == nil
          || OverlayChannelDelivery.Bus.sameCaptureSession(
            original.captureSessionID ?? "", session.id),
        let target = conversation.messages.reversed().compactMap(\.activeCaptureAttachmentTarget)
          .first(where: {
            OverlayChannelDelivery.Bus.sameCaptureSession($0.captureSessionID, session.id)
              && (original.captureSessionID == nil
                || OverlayChannelDelivery.Bus.sameCaptureSession(
                  $0.captureSessionID, original.captureSessionID ?? ""))
              && $0.recipientIDs.sorted() == session.recipientIDs
          })
      else { continue }
      var resolved = original
      resolved.captureSessionID = target.captureSessionID
      resolved.target = target
      captureAttachmentDrafts[id] = resolved
      captureAttachmentErrors.removeValue(forKey: id)
      Task { await sendCaptureAttachments(in: id) }
    }
  }

  /// Take the files a capture never claimed. A staged draft with a target is
  /// already on its way to that take and stays; one still waiting for a first
  /// segment hands its paths to the caller and is withdrawn.
  private func adoptWaitingCaptureAttachments(in conversationID: String) -> [String] {
    guard let staged = captureAttachmentDrafts[conversationID], staged.target == nil,
      !pendingCaptureAttachmentSends.contains(conversationID)
    else { return [] }
    captureAttachmentDrafts.removeValue(forKey: conversationID)
    captureAttachmentErrors.removeValue(forKey: conversationID)
    return staged.paths
  }

  /// A refused attachment cannot follow a closed take or its successor.
  /// Return its files to the existing manual draft so Send stays an explicit
  /// choice, instead of capturing every later paste in an unretryable target.
  private func recoverClosedCaptureAttachments(in projected: [OverlayConversation]) {
    for (id, staged) in captureAttachmentDrafts {
      guard !pendingCaptureAttachmentSends.contains(id),
        let conversation = projected.first(where: { $0.id == id })
      else { continue }
      let sessionID = staged.target?.captureSessionID ?? staged.captureSessionID
      let matchesSession: (OverlayConversationMessage) -> Bool = { message in
        guard let sessionID else { return true }
        guard let document = message.captureSessionID else { return false }
        return OverlayChannelDelivery.Bus.sameCaptureSession(document, sessionID)
      }
      let finished =
        sessionID != nil
        && conversation.messages.contains {
          $0.captureState == .finished && matchesSession($0)
        }
      let receiving = conversation.messages.contains {
        $0.captureState == .receiving && matchesSession($0)
      }
      let stillOpen = activeCaptureAttachmentSessions.contains { session in
        session.includes(conversation)
          && (sessionID == nil
            || OverlayChannelDelivery.Bus.sameCaptureSession(session.id, sessionID ?? ""))
      }
      guard finished || (!stillOpen && !receiving && !conversationMicrophoneOpen(conversation))
      else { continue }
      returnCaptureAttachmentsToDraft(in: id)
    }
  }

  /// Hand one staging's files back to the conversation's manual draft. Send
  /// stays an explicit choice; the info line tells the Founder where they went.
  private func returnCaptureAttachmentsToDraft(in id: String) {
    guard let staged = captureAttachmentDrafts[id] else { return }
    let draft = ConversationDraft.split(conversationDraft(for: id))
    let added = staged.paths.filter { !draft.attachments.contains($0) }
    setPrivateConversationDraft(
      ConversationDraft.compose(text: draft.text, attachments: draft.attachments + added), for: id
    )
    captureAttachmentDrafts.removeValue(forKey: id)
    captureAttachmentErrors.removeValue(forKey: id)
    textMessageErrors[id] = String(
      localized:
        "The recording ended. Files are in this conversation's draft; send them when ready.")
  }

  func sendCaptureAttachments(in conversationID: String) async {
    guard let staged = captureAttachmentDrafts[conversationID], !staged.paths.isEmpty,
      !pendingCaptureAttachmentSends.contains(conversationID)
    else { return }
    guard let target = staged.target else {
      // Waiting for the first committed segment is normal, not an I/O failure.
      // The existing snapshot stream will resolve the same capture and drain it.
      return
    }
    pendingCaptureAttachmentSends.insert(conversationID)
    captureAttachmentErrors.removeValue(forKey: conversationID)
    var succeeded = false
    defer {
      pendingCaptureAttachmentSends.remove(conversationID)
      recoverClosedCaptureAttachments(in: conversations)
      if succeeded, captureAttachmentDrafts[conversationID]?.paths.isEmpty == false {
        Task { await sendCaptureAttachments(in: conversationID) }
      }
    }
    do {
      try await publishCaptureAttachments(staged.paths, target)
      succeeded = true
      if var current = captureAttachmentDrafts[conversationID], current.target == staged.target {
        current.paths.removeAll { staged.paths.contains($0) }
        captureAttachmentDrafts[conversationID] = current.paths.isEmpty ? nil : current
      }
    } catch {
      // The helper revalidates under the bus append lock, so its refusal is
      // the authority that this frozen target is gone. A take that never
      // seals keeps projecting `.receiving`, so waiting for a `.finished`
      // row would strand the files behind a retry that cannot succeed
      // (Maciej, 2026-10-28: "to dołączanie nadal nie działa").
      let refusal = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String
      if refusal?.contains("capture attachment refused") == true {
        returnCaptureAttachmentsToDraft(in: conversationID)
      } else {
        captureAttachmentErrors[conversationID] = error.userFacingMessage
      }
    }
  }

  func retryCaptureAttachments(in conversationID: String) async {
    guard captureAttachmentDrafts[conversationID] != nil,
      !pendingCaptureAttachmentSends.contains(conversationID)
    else { return }
    resolveWaitingCaptureAttachments(in: conversations)
    // Preserve an already selected segment. The append owner revalidates its
    // exact historical coordinates even while newer speech advances the bus.
    await sendCaptureAttachments(in: conversationID)
  }

  func removeCaptureAttachment(_ path: String, in conversationID: String) {
    guard !pendingCaptureAttachmentSends.contains(conversationID),
      var staged = captureAttachmentDrafts[conversationID]
    else { return }
    staged.paths.removeAll { $0 == path }
    captureAttachmentDrafts[conversationID] = staged.paths.isEmpty ? nil : staged
    if staged.paths.isEmpty { captureAttachmentErrors.removeValue(forKey: conversationID) }
  }

  func replaceCaptureAttachment(
    _ path: String, with annotated: String, in conversationID: String
  ) {
    func sameFile(_ lhs: String, _ rhs: String) -> Bool {
      lhs == rhs
        || URL(fileURLWithPath: lhs).resolvingSymlinksInPath().standardizedFileURL
          == URL(fileURLWithPath: rhs).resolvingSymlinksInPath().standardizedFileURL
    }
    if var staged = captureAttachmentDrafts[conversationID],
      let index = staged.paths.firstIndex(where: { sameFile($0, path) })
    {
      if staged.paths.contains(where: { sameFile($0, annotated) }) {
        staged.paths.remove(at: index)
      } else {
        staged.paths[index] = annotated
      }
      captureAttachmentDrafts[conversationID] = staged.paths.isEmpty ? nil : staged
    }
    let split = ConversationDraft.split(conversationDraft(for: conversationID))
    if let index = split.attachments.firstIndex(where: { sameFile($0, path) }) {
      var attachments = split.attachments
      if attachments.contains(where: { sameFile($0, annotated) }) {
        attachments.remove(at: index)
      } else {
        attachments[index] = annotated
      }
      setPrivateConversationDraft(
        ConversationDraft.compose(text: split.text, attachments: attachments),
        for: conversationID
      )
    }
    Self.overwriteManagedAttachmentIfPresent(at: path, with: annotated)
  }

  func annotateConversationMessageAttachment(
    originalPath: String, currentPath: String, with annotatedPath: String,
    in conversationID: String
  ) {
    Self.overwriteManagedAttachmentIfPresent(at: originalPath, with: annotatedPath)
    if currentPath != originalPath {
      Self.overwriteManagedAttachmentIfPresent(at: currentPath, with: annotatedPath)
    }
    replaceCaptureAttachment(originalPath, with: annotatedPath, in: conversationID)
  }

  private static func overwriteManagedAttachmentIfPresent(
    at targetPath: String, with sourcePath: String
  ) {
    let targetURL = URL(fileURLWithPath: targetPath).resolvingSymlinksInPath().standardizedFileURL
    let sourceURL = URL(fileURLWithPath: sourcePath).resolvingSymlinksInPath().standardizedFileURL
    guard targetURL != sourceURL else { return }
    let rootURL = ConversationAttachmentPointer.configDirectory.resolvingSymlinksInPath()
      .standardizedFileURL
    let managedRoots = [
      rootURL.appendingPathComponent("assets", isDirectory: true).path + "/",
      rootURL.appendingPathComponent("attachments", isDirectory: true).path + "/",
    ]
    guard managedRoots.contains(where: { targetURL.path.hasPrefix($0) }),
      FileManager.default.fileExists(atPath: targetURL.path),
      let data = try? Data(contentsOf: sourceURL)
    else { return }
    try? data.write(to: targetURL, options: .atomic)
  }

  func controlReply(_ message: OverlayConversationMessage, stop: Bool) async {
    guard message.kind == .reply, message.supportsSpeechPlayback,
      let provider = message.playbackProvider, !provider.isEmpty,
      let session = message.playbackProviderSessionID, !session.isEmpty,
      let replyID = message.replyID
    else { return }
    let active = message.playback.map { ["waiting", "playing"].contains($0.state) } ?? false
    guard stop ? active : !active && !pendingReplyControls.contains(message.id) else { return }
    let ticket: String
    if stop, let playback = message.playback {
      ticket = playback.ticket
    } else {
      ticket = String(
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(24))
    }
    pendingReplyControls.insert(message.id)
    replyControlErrors.removeValue(forKey: message.id)
    defer { pendingReplyControls.remove(message.id) }
    do {
      try await controlBusReply(
        replyID, ticket, provider, session, message.busPath, stop)
    } catch {
      replyControlErrors[message.id] = error.userFacingMessage
    }
  }
  var visibleChannelRows: [OverlayChannelDelivery] {
    let deliveredDigits = Set(channelDelivery.map(\.channel))
    let boundWithoutDelivery = channelRosterNames.keys.sorted().compactMap {
      digit -> OverlayChannelDelivery? in
      guard !deliveredDigits.contains(digit), let audience = channelRosterNames[digit] else {
        return nil
      }
      return OverlayChannelDelivery(
        channel: digit, agent: audience, deliveryID: nil, stage: nil,
        isOpen: channelHudStates[digit]?.open ?? false)
    }
    return (channelDelivery + boundWithoutDelivery).filter { row in
      !archivedAgentOwners.contains { owner in
        let hud = channelHudStates[row.channel]
        return owner.channel == row.channel && owner.provider == hud?.provider
          && owner.providerSessionID == hud?.providerSessionID
      }
    }.map { row in
      var projected = row
      if let identity = playbackIdentity(for: row.channel) {
        projected.broadcastIdentity = identity
        projected.broadcastPolicy = broadcastLedger.policy(
          for: identity, polled: broadcastPolicies[identity] ?? .on)
      }
      return projected
    }.sorted { $0.channel < $1.channel }
  }
  var hasOpenChannel: Bool {
    visibleChannelRows.contains { channel in
      channelHudStates[channel.channel]?.open ?? channel.isOpen
    }
  }
  /// The channel roster projects controller-owned capture without changing
  /// the dictation document's lifecycle or phase.
  var channelAudioCaptureActive: Bool {
    channelHudStates.values.contains(where: \.open)
  }

  /// Both agent destinations share one semantic accent. Viewing saved
  /// conversations alone never turns ordinary dictation into an agent mode.
  var usesAgentAccent: Bool {
    channelAudioCaptureActive || indicatorMode == .assistive
  }

  var audioCaptureActive: Bool {
    channelAudioCaptureActive
      || (recording && !finalized && !transcribing && !isFinalPass && mode == .listening)
  }

  /// The mode of the take the microphone feeds now, or nil at rest: an agent
  /// (an open channel or the assistive take) or a dictation. The bar wears
  /// this mode's colour on its brand dot and its active recording control
  /// (decision D6, 2026-11-06): terracotta for a dictation, the agent indigo
  /// for an agent. Red stays for errors and orange for transcribing.
  var liveTakeMode: OverlayTakeMode? {
    guard audioCaptureActive else { return nil }
    return usesAgentAccent ? .agent : .dictation
  }

  /// The header's Stop while an agent channel records: closes every open
  /// channel through the same toggle the chord and the pills use, one at a
  /// time, re-reading the roster after each, so a channel the controller
  /// already closed is never opened again. A toggle that leaves its channel
  /// open (refused or failed) ends the loop; its error is the toggle's.
  func stopOpenChannels() {
    Task { @MainActor in
      while let digit = channelHudStates.filter(\.value.open).keys
        .compactMap({ UInt8($0) }).sorted().first
      {
        await toggleAgentChannel(digit)
        if channelHudStates[String(digit)]?.open == true { break }
      }
    }
  }

  /// A take is live for mini (Founder, 2026-11-04, bus brief §6, §11D): a
  /// dictation from its start to the controller's stop, or any channel,
  /// channel 0 included, with its microphone open. Mini then shows the
  /// waveform, the clock and the addressees between the brand and its tools,
  /// and folds back to its resting width when the take ends.
  var miniTakeLive: Bool { recording || channelAudioCaptureActive }
  @ObservationIgnored var onChannelPresentationChanged: (() -> Void)?
  @ObservationIgnored private var channelObservationTask: Task<Void, Never>?
  @ObservationIgnored private var channelObservationSource: OverlayChannelObservationSource?
  /// One more pass of the history reader alone, while an observation runs.
  @ObservationIgnored private var wakeChannelHistory: (() -> Void)?

  deinit {
    channelObservationTask?.cancel()
    channelObservationSource?.cancel()
  }

  func observeChannelDelivery(using reader: OverlayChannelDeliveryReader) {
    // Retire native handles before constructing the replacement source.
    stopObservingChannelDelivery()
    observeChannelDelivery(
      source: .fileSystem(root: reader.root)
    ) { selectedOwner in
      try await reader.readSnapshot(selectedOwner: selectedOwner)
    }
  }

  /// The reader remains the document projection owner. Injecting only its read
  /// operation lets a suspended history read falsify roster responsiveness.
  /// One parent owns two event consumers and propagates cancellation to both.
  /// The closure-only seam is explicitly driven; production supplies FSEvents.
  @discardableResult
  func observeChannelDelivery(
    source: OverlayChannelObservationSource = .manual(),
    nextDeadlineUnixMs: @escaping @MainActor @Sendable () -> Int64? = { nil },
    readSnapshot:
      @escaping @MainActor (OverlayConversationOwner?) async throws
      -> OverlayChannelDeliverySnapshot
  ) -> Task<Void, Never> {
    stopObservingChannelDelivery()
    channelObservationSource = source
    let readRoster: @MainActor @Sendable (AsyncStream<Void>) async -> Void = { [weak self] events in
      for await _ in events {
        guard !Task.isCancelled, self != nil else { return }
        if let snapshot = await self?.engine?.channelRosterSnapshot() {
          guard !Task.isCancelled, let self else { return }
          self.applyChannelRoster(snapshot)
        }
        guard !Task.isCancelled else { return }
        source.setDeadline(nextDeadlineUnixMs())
      }
    }
    let readHistory: @MainActor @Sendable (AsyncStream<Void>) async -> Void = {
      [weak self] events in
      for await _ in events {
        guard !Task.isCancelled, self != nil else { return }
        do {
          let archiveRevision = self?.agentArchiveRevision
          let focusRevision = self?.conversationFocusRevision
          let selectedOwner = self?.selectedConversation?.owner
          let archivedOwner = selectedOwner.flatMap { owner in
            self?.archivedAgentOwners.first { $0.id == owner.id && $0.channel == owner.channel }
          }
          let snapshot = try await readSnapshot(archivedOwner)
          guard !Task.isCancelled, self != nil else { return }
          // A focus change can discard this paint, but not turn that archive's
          // first-read history into a fresh admission on the next wakeup.
          self?.observedReplyIDs.formUnion(snapshot.historyReplyIDs)
          if archiveRevision == self?.agentArchiveRevision,
            focusRevision == self?.conversationFocusRevision
          {
            self?.applyConversationSnapshot(snapshot)
          }
        } catch {
          guard !Task.isCancelled, let self else { return }
          if !channelStatusUnavailable {
            channelStatusUnavailable = true
            onChannelPresentationChanged?()
          }
        }
        guard !Task.isCancelled else { return }
        await self?.refreshPlaybackMutes()
        guard !Task.isCancelled else { return }
        source.setDeadline(nextDeadlineUnixMs())
      }
    }
    // Register the native source before bootstrap. Each consumer has one
    // pending wakeup, so slow history never blocks roster updates or loses a
    // change that arrived during its read.
    source.wake()
    let observation = Task { @MainActor [weak self] in
      await withTaskCancellationHandler {
        defer { source.cancel() }
        let roster = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let history = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self?.wakeChannelHistory = { history.continuation.yield(()) }
        await withTaskGroup(of: Void.self) { group in
          group.addTask { await readRoster(roster.stream) }
          group.addTask { await readHistory(history.stream) }
          for await _ in source.events {
            guard !Task.isCancelled, self != nil else { break }
            roster.continuation.yield(())
            history.continuation.yield(())
          }
          roster.continuation.finish()
          history.continuation.finish()
          group.cancelAll()
        }
      } onCancel: {
        source.cancel()
      }
    }
    channelObservationTask = observation
    return observation
  }

  func stopObservingChannelDelivery() {
    wakeChannelHistory = nil
    channelObservationTask?.cancel()
    channelObservationTask = nil
    channelObservationSource?.cancel()
    channelObservationSource = nil
  }

  /// The compact channel map as the window owner sizes it: the projection
  /// the strip renders, without selection, click targets or unread marks,
  /// which do not change the width the window reserves.
  var channelMapLayoutModel: OverlayChannelMapModel {
    OverlayChannelMapModel(
      channels: visibleChannelRows, hudStates: channelHudStates, selectableDigits: [],
      unreadDigits: [], sharedChannelName: sharedChannelStoredName)
  }

  /// Reports a change of the map's agents or names, of its open digits, or
  /// of a live take. Mini grows by the waveform, the clock and the open
  /// channels' circles while a take is live (`miniTakeLive`), so its width
  /// follows the take and the chord; the bar's waveform and clock keep their
  /// width at rest, so a take alone never resizes the bar; channel 0's
  /// circle leads the map at rest too, so a broadcast does not resize it.
  private func noteChannelMapLayout() {
    let map = channelMapLayoutModel
    let key =
      map.chips.map { $0.digit + "\u{1F}" + $0.name }
      + ["\u{1E}" + map.openDigits.joined(separator: ",")]
      + ["\u{1D}" + (miniTakeLive ? "take" : "")]
    guard key != channelMapLayoutKey else { return }
    channelMapLayoutKey = key
    onChannelMapLayoutChanged?()
  }

  /// The channel counter's click (bus intercom spec §13.4). The horizontal
  /// mini has no counter (Founder, 2026-11-04). Compact shows the counter when the user
  /// narrowed it, so there the click returns the strip to its natural width
  /// and the chips come back. In the vertical layout the chips live in the
  /// Intercom group, so the same click brings that group forward (Maciej,
  /// 2026-10-23: "musi zaprowadzić w inne miejsce po prostu"). None selects
  /// a conversation or touches capture.
  func activateChannelMapCounter() {
    if channelMapCounterStacked {
      onRevealIntercom?()
      return
    }
    if presentationMode == .midi { onRestoreMidiNaturalWidth?() }
  }

  /// Re-reads channel 0's name; a new name refits the bar, whose caption
  /// under or beside the 0 it is.
  func refreshSharedChannelName() {
    let stored = sharedChannelNameSetting()
    guard stored != sharedChannelStoredName else { return }
    sharedChannelStoredName = stored
    noteChannelMapLayout()
  }

  func refreshAgentChannelModifier() {
    let modifier = OverlayChannelChordModifier(setting: agentChannelModifierSetting())
    if modifier != agentChannelModifier { agentChannelModifier = modifier }
  }

  func applyChannelRoster(_ snapshot: [CsChannelRosterState]) {
    let names = Dictionary(
      snapshot.map { ($0.channel, $0.audience) }, uniquingKeysWith: { _, latest in latest })
    let projected = Dictionary(
      snapshot.map { row in
        (
          row.channel,
          OverlayChannelHudProjection(
            open: row.open, loud: row.loud,
            autosealDeadline: row.autosealDeadlineUnixMs.map {
              Date(timeIntervalSince1970: Double($0) / 1_000)
            },
            followerAlive: row.followerAlive,
            provider: row.provider, providerSessionID: row.providerSessionId,
            frameDetected: row.frameDetected,
            terminalDetected: row.terminalDetected,
            codexThreadUrl: row.codexThreadUrl,
            codexThreadLocal: row.codexThreadLocal,
            unreadSince: row.unreadSinceUnixMs.map {
              Date(timeIntervalSince1970: Double($0) / 1_000)
            },
            lastHeartbeat: row.lastHeartbeatUnixMs.map {
              Date(timeIntervalSince1970: Double($0) / 1_000)
            })
        )
      }, uniquingKeysWith: { _, latest in latest })
    // The controller always includes channel 0 once it is ready, even when
    // no private digit is bound. History and cache readiness cannot assert this.
    let rosterReady = hasLoadedChannelRoster || snapshot.contains { $0.channel == "0" }
    guard snapshot != channelRoster || rosterReady != hasLoadedChannelRoster else { return }
    let newlyOpened = snapshot.filter { row in
      row.open
        && !channelRoster.contains {
          $0.open && $0.channel == row.channel && $0.provider == row.provider
            && $0.providerSessionId == row.providerSessionId
        }
    }
    let wasOpen = hasOpenChannel
    let wasChannelCapturing = channelAudioCaptureActive
    let wasCapturingAudio = audioCaptureActive
    func bindings(_ rows: [CsChannelRosterState]) -> Set<String> {
      Set(
        rows.map {
          "\($0.channel)|\(String(describing: $0.provider))|\(String(describing: $0.providerSessionId))"
        })
    }
    let rebound = bindings(snapshot) != bindings(channelRoster)
    channelRoster = snapshot
    hasLoadedChannelRoster = rosterReady
    channelHudStates = projected
    channelRosterNames = names
    noteChannelMapLayout()
    // A digit bound to another session changes who owns its descriptor and
    // its mute, and no file need change for that. The history reader wakes
    // on file events only, so ask it for one pass. The roster reader is not
    // asked: it has just delivered this very snapshot.
    if rebound { wakeChannelHistory?() }
    if wasCapturingAudio != audioCaptureActive {
      levelMeter.reset()
      hasMeasuredAudioLevel = false
      // Agent capture has its own controller roster, not the dictation
      // lifecycle. Opening holds the canvas; closing starts a fresh idle interval.
      noteAutoCollapseActivity()
    }
    if let pending = pendingChannelConversation,
      !snapshot.contains(where: {
        $0.open && $0.channel == pending.channel && $0.provider == pending.provider
          && $0.providerSessionId == pending.providerSessionId
      })
    {
      pendingChannelConversation = nil
    }
    let followed = newlyOpened.filter { !agentListHeldOpens.contains($0.channel) }
    if followed.count == 1, let row = followed.first {
      followChannelConversation(row)
    } else if followed.count > 1 {
      if !isVerticalIntercom {
        // Simultaneous recipients belong to the existing aggregate conversation.
        let expansion: OverlayPresentationCause? = channelOpenExpandsSurface ? .automatic : nil
        selectConversation(conversations.first { $0.channel == "0" }?.id, expansion: expansion)
        if selectedConversationID == nil { showAgentMonitor(expansion: expansion) }
      }
    }
    if hasOpenChannel {
      cancelAutoHide()
    } else if wasOpen && terminal {
      restartAutoHideCountdown()
    }
    // A channel take does not set the dictation lifecycle flags. Hold its
    // expansion until the controller closes the last channel, then start a
    // full idle interval. Unchanged roster polls must not extend that interval.
    if wasChannelCapturing != channelAudioCaptureActive {
      noteAutoCollapseActivity()
      // The session counter runs for a channel take as it does for dictation:
      // from the first open channel until the last one closes. An open
      // dictation keeps its own clock.
      if !recording {
        if channelAudioCaptureActive {
          beginCaptureClock(dictation: false)
        } else {
          freezeCaptureClock()
        }
      }
    }
    onChannelPresentationChanged?()
  }

  /// `keepsAgentList`: the click came from the agent list (pills or the
  /// docked roster); while that list is shown, opening stays in it. A click
  /// here is the hand's: it disarms the middle click that would close a
  /// gesture-opened microphone (Maciej, 2026-10-17 12:19Z).
  func toggleAgentChannel(
    _ digit: UInt8, keepsAgentList: Bool = false, preservesPresentation: Bool = false
  ) async {
    if case .talking = agentGesturePhase { agentGesturePhase = .idle }
    await performAgentChannelToggle(
      digit, keepsAgentList: keepsAgentList, preservesPresentation: preservesPresentation)
  }

  private func performAgentChannelToggle(
    _ digit: UInt8, keepsAgentList: Bool, preservesPresentation: Bool = false
  ) async {
    let channel = String(digit)
    guard (0...9).contains(digit), let engine,
      !pendingChannelToggles.contains(channel)
    else { return }
    pendingChannelToggles.insert(channel)
    if preservesPresentation || (keepsAgentList && showsAgentMonitor) {
      agentListHeldOpens.insert(channel)
    }
    defer {
      pendingChannelToggles.remove(channel)
      agentListHeldOpens.remove(channel)
    }
    do {
      try await engine.toggleAgentChannel(digit: digit)
      channelToggleError = nil
      applyChannelRoster(await engine.channelRosterSnapshot())
    } catch {
      channelToggleError = error.userFacingMessage
    }
  }

  func applyChannelDelivery(_ snapshot: [OverlayChannelDelivery]) {
    guard snapshot != channelDelivery || channelStatusUnavailable else { return }
    let wasOpen = hasOpenChannel
    channelDelivery = snapshot
    channelStatusUnavailable = false
    noteChannelMapLayout()
    if hasOpenChannel {
      cancelAutoHide()
    } else if wasOpen && terminal {
      restartAutoHideCountdown()
    }
    onChannelPresentationChanged?()
  }

  private func apply(_ event: OverlayListenerEvent) {
    switch event {
    case .transcriptProjection(let projection): applyTranscriptProjection(projection)
    case .presentationStatus(let status): applyPresentationStatus(status)
    case .compactProjection(let projection): applyCompactProjection(projection)
    case .recordingPreparing: handleRecordingPreparing()
    case .recordingStarted: handleRecordingStarted()
    case .recordingStopped: finishControllerRecording()
    case .recordingFinalising: handleRecordingFinalising()
    case .sessionFinalised: applySessionFinalised()
    case .vadActive(let active): applyVad(active)
    case .audioLevel(let rms): applyAudioLevel(rms)
    case .noSpeech(let reason): applyNoSpeech(reason: reason)
    case .error(let message): handleError(message: message)
    }
  }

  // MARK: Derived display (one source of truth for the view)

  var statusText: String {
    if let presentationStatus { return presentationStatus.statusLabel }
    switch mode {
    case .listening: return String(localized: "listening")
    case .finalizing: return String(localized: "finalizing")
    case .formatted: return String(localized: "formatted")
    // Never "formatted": the pill is the first thing a user reads, and the
    // one word it must not say about a refused take is the word that means
    // sealed.
    case .coverageRefused: return coverageRefusalCopy.status
    case .noSpeech: return String(localized: "no speech")
    case .error: return String(localized: "error", comment: "Overlay status pill: the take failed")
    }
  }

  /// Only a reducer-projected listening phase may ripple.
  var statusRippling: Bool {
    mode == .listening
      && (audioReady || vadActive)
  }

  /// The header microphone's light, or nil when no dictation take is live.
  /// Projection only: phase from the reducer, mode from the tray feed, silence
  /// from measured capture level. An open agent channel never paints it: the
  /// violet "Start dictation" microphone started a dictation where Maciej
  /// expected a stop (2026-10-19 08:50). The header microphone is dictation's
  /// alone; agent capture lives on the Agents button (08:52).
  var recordingLight: OverlayRecordingLight? {
    OverlayRecordingLight.resolve(
      mode: mode, terminal: terminal, recording: recording, transcribing: transcribing,
      indicatorMode: indicatorMode, silent: levelMeter.isSilent)
  }

  private static func displayEngineChip(_ engine: String) -> String {
    let e = engine.lowercased()
    if e.contains("apple") { return "local apple" }
    if e.contains("merged") && e.contains("whisper") { return "merged · whisper fill" }
    if e.contains("streaming") { return "streaming whisper" }
    if e.contains("whisper") { return "local whisper" }
    if e.contains("cloud") { return "cloud stt" }
    return engine
  }

  /// Timer is mandatory for any session that has started, including the
  /// frozen value after stop.
  var showsSessionTimer: Bool {
    captureStartedAtUptime != nil
  }

  /// A dictation clock no terminal projection has closed yet.
  var dictationClockOpen: Bool {
    captureStartedAtUptime != nil && captureClockIsDictation
  }

  /// A dictation take between its stop and its terminal projection: the header
  /// shows a disabled stop and a new start is refused. An agent take used to
  /// leave the header there under its frozen length, with nothing recording,
  /// because the channel clock passed for a stopped dictation (Maciej,
  /// 2026-10-19, div0: stop and 02:07 while idle).
  var isFinalizingDictation: Bool {
    !terminal
      && (transcribing || mode == .finalizing || (!recording && dictationClockOpen))
  }

  /// True while dictation capture or delayed finalization is actively transcribing.
  /// The underscore marks active transcription and disappears when text settles.
  var isTranscribingDictationActive: Bool {
    guard !terminal,
      mode != .error,
      mode != .noSpeech,
      mode != .coverageRefused,
      errorMessage == nil,
      coverageRefusalNotice == nil
    else { return false }
    return recording || warmingUp || transcribing || isFinalizingDictation || isFinalPass
  }

  /// Active transcription marker (underscore): marks active transcription activity
  /// and clears after lifecycle completion (terminal success, no-speech, refusal,
  /// cancellation, or error). It stays false when idle.
  var animatesTranscriptCaret: Bool {
    !isCollapsed && showsMyDictation && !isEditingTranscript && archivedTranscript == nil
      && isTranscribingDictationActive
  }

  /// Explicit pending text spans in UTF-16 coordinates within `canvasText`.
  ///
  /// Text still in progress is slightly dimmed; settled text regains full saturation.
  /// Derived presentations (like live formatted presentations, revision drafts,
  /// or archived transcripts) do not project raw uncommitted ranges.
  var canvasPendingRanges: [NSRange] {
    guard !terminal, !finalized,
      recording || transcribing,
      archivedTranscript == nil,
      !isRevisionDraftDirty,
      !showsLiveFormattedPresentation,
      let compact = compactProjection
    else { return [] }

    let textLength = (compact.text as NSString).length
    return compact.pendingRanges.compactMap { range in
      let start = Int(range.utf16Start)
      let end = Int(range.utf16End)
      guard start >= 0, end > start, start < textLength else { return nil }
      let safeEnd = min(end, textLength)
      let safeRange = NSRange(location: start, length: safeEnd - start)
      guard
        (compact.text as NSString).rangeOfComposedCharacterSequences(for: safeRange) == safeRange
      else { return nil }
      return safeRange
    }
  }

  /// Frozen durations stay readable without scheduling another render tick.
  var sessionTimerPaused: Bool {
    !showsSessionTimer || captureEndedAtUptime != nil
  }

  /// Committed engine text shared by copy and delivery. Live canvas paint
  /// does not grant document or delivery authority.
  var activeText: String {
    archivedTranscript?.text ?? formattedText
  }

  /// Human review depends on capture completion, not the engine's seal,
  /// warning, phase label or a revision request in flight. Typing stays local.
  var isTranscriptEditable: Bool {
    if archivedTranscript != nil {
      return !archiveActionPending && !recording && !warmingUp && !transcribing
    }
    return finalized && latestTranscriptProjection != nil
      && !recording && !warmingUp && !transcribing
  }

  /// Engine state changes cannot hide or discard an unsaved human draft.
  var isRevisionDraftDirty: Bool {
    if let archivedTranscript {
      return !archiveDraft.utf8.elementsEqual(archivedTranscript.text.utf8)
    }
    return isProjectedDraftDirty
  }

  /// The projected take's own unsaved edit, independent of a reopened archive.
  private var isProjectedDraftDirty: Bool {
    latestTranscriptProjection != nil && !revisionDraft.utf8.elementsEqual(formattedText.utf8)
  }

  /// Bytes painted on the canvas: a reviewed draft, capture-bound live paint,
  /// or the committed Rust document. Delivery reads only `activeText`.
  var canvasText: String {
    if let archivedTranscript {
      return isRevisionDraftDirty ? archiveDraft : archivedTranscript.text
    }
    if isRevisionDraftDirty { return revisionDraft }
    if !terminal, !finalized, recording || transcribing, let compactProjection {
      return showsLiveFormattedPresentation ? formattedText : compactProjection.text
    }
    return formattedText
  }

  /// The capture on screen is still recording and its newest accepted
  /// document event is a live formatted presentation: Rust's whole view of
  /// the newest Raw revision, accepted formatted fragments with Raw elsewhere.
  /// The canvas paints that whole projection instead of the raw live paint,
  /// without joining the two. A following Raw revision replaces it until Rust
  /// presents that revision too; capture, delivery and the Raw document are
  /// untouched.
  var showsLiveFormattedPresentation: Bool {
    guard !terminal, !finalized, recording || transcribing, archivedTranscript == nil,
      let projection = latestTranscriptProjection,
      projection.reducerAction == "derived_projection", !projection.terminal,
      projection.deliveryText?.isEmpty == false
    else { return false }
    guard let compactProjection else { return true }
    return compactProjection.sessionId == projection.sessionId
      && (projection.captureEpoch == 0
        || compactProjection.captureEpoch == projection.captureEpoch)
  }

  /// Uncertain words painted on the canvas. The spans index into
  /// `formattedText`, so a dirty local draft (or any canvas text that is not
  /// the projection) invalidates them all — the renderer drops the paint
  /// rather than color the wrong bytes. `coverage_refused` / `degraded` never
  /// create spans upstream, so they can never create color here.
  var canvasUncertainWords: [OverlayUncertainWord] {
    guard archivedTranscript == nil, !isRevisionDraftDirty,
      canvasText.utf8.elementsEqual(formattedText.utf8)
    else { return [] }
    return OverlayUncertainWordProjection.project(spans: uncertainSpans, text: formattedText)
  }

  // MARK: Uncertain word actions (A6-3)

  /// The word clip currently playing; a new Play stops the previous one.
  private var uncertainWordSound: NSSound?

  /// Play the word's own PCM: the span pins the occurrence, the bridge cuts
  /// the clip with ±150 ms of context. Absent retained audio is an honest
  /// footer notice, never silence.
  func playUncertainWord(_ word: OverlayUncertainWord) {
    guard let engine else { return }
    uncertainWordSound?.stop()
    uncertainWordSound = nil
    do {
      let clip = try engine.wordAudioClip(
        sessionId: word.occurrenceSessionId,
        captureEpoch: word.occurrenceCaptureEpoch,
        sampleStart: word.slotSampleStart,
        sampleEnd: word.slotSampleEnd,
        padMs: 150
      )
      guard let sound = NSSound(contentsOfFile: clip, byReference: true) else {
        showFooterNotice(String(localized: "Word audio unavailable"))
        return
      }
      uncertainWordSound = sound
      sound.play()
    } catch {
      showFooterNotice(String(localized: "Word audio unavailable"))
    }
  }

  /// Teach the dictionary through the existing `quality_teach_span` path —
  /// no parallel mechanism. The acknowledgement comes from the quality core.
  func teachUncertainWord(_ word: OverlayUncertainWord, canonical: String) {
    guard let engine else { return }
    let trimmed = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    do {
      let result = try engine.teachSpan(
        variant: word.word, canonical: trimmed, kind: "lexicon_corrected")
      showFooterNotice(result.acknowledgement)
    } catch {
      showFooterNotice(String(localized: "Could not save the correction"))
    }
  }

  /// Post-take review owns the floating panel. The formatted / no-speech
  /// surface must not yield to an Assistive tray tick — that path calls
  /// `hide()` and arms Agent auto-send.
  ///
  /// A refused take keeps its recovery controls on this panel. Agent delivery
  /// has its own untouched-final countdown; a tray tick cannot dismiss it.
  var blocksAssistiveOverlayHide: Bool {
    presentationStatus != nil || mode == .formatted || mode == .coverageRefused
      || mode == .noSpeech
  }

  /// Availability is refreshed at events and action opening, never during paint.
  /// It grants no command: the reducer's action bits still own permission.
  var currentTakeRecoveryDetail: String {
    if currentTakeAudioAvailable {
      if terminal && canRetranscribe && !isRevisionDraftDirty {
        return String(
          localized:
            "Audio for this take is available. Use Transcribe this take again in More actions.")
      }
      return String(
        localized: "Audio for this take is available, but retranscription is not available here.")
    }
    return String(
      localized:
        "Audio availability for this take could not be confirmed here. You can start a new take.")
  }

  var audioLevelAccessibilityValue: String {
    guard let gain = levelMeter.gain else {
      return String(localized: "Waiting for measured level")
    }
    switch gain {
    case ..<0.12: return String(localized: "Very quiet", comment: "Measured microphone level")
    case ..<0.35: return String(localized: "Quiet", comment: "Measured microphone level")
    case ..<0.68: return String(localized: "Good level", comment: "Measured microphone level")
    default: return String(localized: "Strong level", comment: "Measured microphone level")
    }
  }

  // MARK: Recording lifecycle (engine-backed; no-op when engine is absent)

  /// Start through the same controller and current mode snapshot as the tray.
  /// Preparing synchronously reserves this take against a second click.
  func start(language: CsLanguage? = nil) {
    guard let engine, !recording, !isFinalizingDictation else { return }
    let assistive = engine.startsInAssistiveMode()
    prepareForExternalStart()
    Task { @MainActor in await self.runStart(assistive: assistive, language: language) }
  }

  /// Whole seconds of capture for the open session; nil before any capture.
  /// Reads the frozen end stamp once capture stopped, so the final pass does
  /// not keep the clock ticking.
  func elapsedCaptureSeconds() -> Int? {
    guard let started = captureStartedAtUptime else { return nil }
    let end = captureEndedAtUptime ?? nowProvider()
    return max(0, Int(end - started))
  }

  /// `mm:ss` (or `h:mm:ss` past the hour) for the overlay's live counter.
  var sessionTimerText: String {
    let total = elapsedCaptureSeconds() ?? 0
    let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
    return h > 0
      ? String(format: "%d:%02d:%02d", h, m, s)
      : String(format: "%02d:%02d", m, s)
  }

  private func beginCaptureClock(dictation: Bool = true) {
    captureStartedAtUptime = nowProvider()
    captureEndedAtUptime = nil
    captureClockIsDictation = dictation
  }

  private func freezeCaptureClock() {
    guard captureStartedAtUptime != nil, captureEndedAtUptime == nil else { return }
    captureEndedAtUptime = nowProvider()
  }

  private func clearCaptureClock() {
    captureStartedAtUptime = nil
    captureEndedAtUptime = nil
    captureClockIsDictation = false
  }

  /// While a channel is live its take owns the counter. A dictation that was
  /// recording when the channel opened beside it (the roster leaves an open
  /// dictation's clock alone) hands the counter over once it stops, so no
  /// dictation clock outlives it under the channel.
  private func handCaptureClockToLiveChannel() {
    if captureClockIsDictation || captureStartedAtUptime == nil {
      beginCaptureClock(dictation: false)
    }
  }

  /// Stop the mic and flip to the finalized transcript returned by the core.
  /// Ignored while already transcribing so a second Finish tap during the
  /// awaited `stopRecording()` cannot re-enter and hit "no active recording".
  func stop() {
    guard engine != nil, recording, !transcribing else { return }
    Task { @MainActor in await self.runStop() }
  }

  private func runStart(assistive: Bool, language: CsLanguage?) async {
    guard let engine else { return }
    guard micAccessProvider() else {
      presentTerminalError(
        message: String(
          localized:
            "Microphone access is off for x9bus. Enable it in System Settings › Privacy & Security › Microphone."
        ),
        toast: String(localized: "Microphone access denied")
      )
      return
    }
    engine.setListener(listener)
    do {
      // Whisper is optional gap-fill when Apple is live. initModel soft-fails
      // in the bridge for that path; never treat a missing Whisper model as
      // a start refusal — recording must still run (degraded: no final gap fill).
      if !engine.isModelLoaded() {
        do {
          try await engine.initModel()
        } catch {
          // Candle-live still surfaces via startRecording / later final-pass.
          // Apple-live continues; bridge already degrades quietly when it can.
          NSLog("codescribe: optional Whisper warm skipped: \(error)")
        }
      }
      try await engine.startRecording(assistive: assistive, language: language)
    } catch {
      await handleStartFailure(error, assistive: assistive, language: language)
    }
  }

  /// A start failure caused by an undetermined Speech Recognition grant is
  /// recoverable in place: fire the TCC dialog from the main app process (so
  /// the grant lands on the app's identity, which the bridge child inherits)
  /// and retry the start once when authorized. Every other failure — and a
  /// declined dialog — funnels into the terminal error path, where
  /// `speechAuthNotice` rewrites raw `speech_auth_*` markers.
  private func handleStartFailure(_ error: Error, assistive: Bool, language: CsLanguage?) async {
    let described = error.userFacingMessage
    if described.contains("speech_auth_not_determined"), !speechAuthRequestAttempted {
      speechAuthRequestAttempted = true
      abortRecordingSession()
      let state = await SpeechRecognitionPermission.request()
      if state == .granted {
        prepareForExternalStart()
        await runStart(assistive: assistive, language: language)
        return
      }
    }
    presentTerminalError(
      message: String(
        localized: "Couldn't start recording: \(described)",
        comment: "The placeholder is the engine's own failure text"),
      toast: String(localized: "Couldn't start recording")
    )
  }

  private func runStop() async {
    guard let engine else { return }
    let generation = captureGeneration
    // Prevent duplicate stops while Rust emits authoritative finalizing and
    // terminal projections. This flag never paints a phase.
    transcribing = true
    warmingUp = false
    freezeCaptureClock()
    levelMeter.reset()
    do {
      // Stop acknowledges lifecycle; transcript projections own the text.
      _ = try await engine.stopRecording()
      guard generation == captureGeneration else { return }
      finishControllerRecording()
    } catch {
      guard generation == captureGeneration else { return }
      presentTerminalError(
        message: String(
          localized: "Couldn't finalize transcript: \(error.userFacingMessage)",
          comment: "The placeholder is the engine's own failure text"),
        toast: String(localized: "Couldn't finalize transcript")
      )
    }
  }

  // MARK: Action row

  /// Thin relay from overlay controls into the controller routes. Start reserves
  /// capture locally; transcript phase and text still come from Rust projections.
  func relayIntent(_ intent: OverlayIntent) {
    switch intent {
    case .startRecording:
      start()
    case .finish:
      stop()
    case .commitRevision:
      commitRevisionDraft()
    case .discardRevision:
      discardRevisionDraft()
    case .copy:
      relayCopyIntent()
    case .insertPaste:
      relayInsertPasteIntent()
    case .retranscribe:
      // Keyboard / AX path without a menu pick: the local paradigm.
      relayRetranscribeIntent(pass: .fullHq)
    case .undo:
      undoDocumentVersion()
    case .redo:
      redoDocumentVersion()
    case .format:
      relayFormatIntent()
    case .sendToAgent:
      sendToAgent()
    case .recoverSuperseded:
      recoverSupersededTake()
    case .discardSuperseded:
      discardSupersededTake()
    case .close:
      close()
    }
  }

  private func relayCopyIntent() {
    guard let engine else {
      presentActionFailure(
        String(localized: "Copy needs the recording engine"),
        notice: String(localized: "copy unavailable"))
      return
    }
    let text = activeText
    let canvas = canvasText
    let archive = archivedTranscript
    let generation = archiveGeneration
    let capture = captureGeneration
    let admission = historyOpenAdmission
    let projection = latestTranscriptProjection
    let revisionGeneration = revisionRequestGeneration
    Task { @MainActor in
      // The requested copy still runs for its captured bytes. Only its UI
      // acknowledgement belongs to this exact canvas revision.
      let outcome: Result<Void, Error>
      do {
        try await engine.copyTaggedTranscript(text: text)
        outcome = .success(())
      } catch {
        outcome = .failure(error)
      }
      guard self.archiveGeneration == generation, self.captureGeneration == capture,
        self.historyOpenAdmission == admission, self.archivedTranscript == archive,
        self.latestTranscriptProjection?.sessionId == projection?.sessionId,
        self.latestTranscriptProjection?.reducerRevision == projection?.reducerRevision,
        self.latestTranscriptProjection?.captureEpoch == projection?.captureEpoch,
        self.latestTranscriptProjection?.sequence == projection?.sequence,
        self.revisionRequestGeneration == revisionGeneration,
        self.canvasText.utf8.elementsEqual(canvas.utf8)
      else { return }
      switch outcome {
      case .success:
        self.showFooterNotice(String(localized: "copied"))
      case .failure(let error):
        self.presentActionFailure(
          String(
            localized: "Couldn't copy transcript: \(error.userFacingMessage)",
            comment: "The placeholder is the engine's own failure text"),
          notice: String(localized: "copy failed"))
      }
    }
  }

  func relayInsertPasteIntent() {
    if engine == nil {
      presentActionFailure(
        String(localized: "Insert needs the recording engine"),
        notice: String(localized: "insert unavailable"))
    }
    guard let engine else { return }
    captureQualityIfEdited(action: "paste")
    cancelAutoHide()
    showFooterNotice(String(localized: "inserting…"), persists: true)
    let text = activeText
    let canvas = canvasText
    let archive = archivedTranscript
    let generation = archiveGeneration
    let capture = captureGeneration
    let admission = historyOpenAdmission
    let projection = latestTranscriptProjection
    let revisionGeneration = revisionRequestGeneration
    let shouldDefer = insertCaretInCodescribeProbe()
    Task { @MainActor in
      // Preserve the explicit paste request; a later canvas must not inherit
      // its acknowledgement, error or auto-hide countdown.
      let outcome: Result<CsPasteResult, Error>
      do {
        if shouldDefer {
          outcome = .success(try await engine.deferText(text: text))
        } else {
          outcome = .success(try await engine.pasteText(text: text))
        }
      } catch {
        outcome = .failure(error)
      }
      guard self.archiveGeneration == generation, self.captureGeneration == capture,
        self.historyOpenAdmission == admission, self.archivedTranscript == archive,
        self.latestTranscriptProjection?.sessionId == projection?.sessionId,
        self.latestTranscriptProjection?.reducerRevision == projection?.reducerRevision,
        self.latestTranscriptProjection?.captureEpoch == projection?.captureEpoch,
        self.latestTranscriptProjection?.sequence == projection?.sequence,
        self.revisionRequestGeneration == revisionGeneration,
        self.canvasText.utf8.elementsEqual(canvas.utf8)
      else { return }
      defer { self.restartAutoHideCountdown() }
      switch outcome {
      case .success(let result):
        switch result.outcome {
        case .deferredInsertArmed:
          if let failure = result.deferredInsertFailure {
            self.showFooterNotice(failure, persists: true)
          } else if let shortcut = result.deferredInsertShortcut {
            self.showFooterNotice(shortcut, persists: true)
          } else {
            self.showFooterNotice(String(localized: "insert unavailable"), persists: true)
          }
        case .copiedToClipboard:
          self.showFooterNotice(String(localized: "copied"))
        case .accessibilityPermissionNeeded:
          self.showFooterNotice(
            String(localized: "no ax", comment: "Footer notice: no Accessibility permission"))
        case .pasteRequested:
          self.showFooterNotice(String(localized: "Paste requested"))
        case .noop:
          self.showFooterNotice(String(localized: "no insert"))
        }
      case .failure(let error):
        self.presentActionFailure(
          String(
            localized: "Couldn't paste transcript: \(error.userFacingMessage)",
            comment: "The placeholder is the engine's own failure text"),
          notice: String(localized: "no paste"))
      }
    }
  }

  /// Startup diagnostics are projections of the Rust owners, independent of
  /// the current take. Starting a new recording must not hide storage failure.
  func setMaxPreparationError(_ message: String?) {
    maxPreparationError =
      message == nil
      ? nil
      : String(localized: "Max could not prepare its conversation.")
  }

  func setTranscriptStorageError(_ message: String?) {
    transcriptStorageError =
      message == nil
      ? nil
      : String(localized: "Transcript history is unavailable. Your text remains visible.")
  }

  var completedMaxConsultationID: String? {
    guard terminal, let receipt = latestTranscriptProjection?.consultationPresentations.last,
      !receipt.consultationId.isEmpty
    else { return nil }
    return receipt.consultationId
  }

  func continueMaxConsultationInChat() {
    guard let backendID = completedMaxConsultationID else { return }
    if onContinueMaxConsultation?(backendID) != true {
      showFooterNotice(String(localized: "This consultation is unavailable in chat."))
    }
  }

  /// Explicit overlay Retranscribe. The pass is the operator's pick from the
  /// dock menu (grok `0a5e75fa3`, 2026-08-15): Full HQ local Whisper file pass
  /// or Cloud pass over the retained session audio. Never derived from a
  /// settings mode behind the operator's back.
  func retranscribe(pass: OverlayRetranscribePass) {
    relayRetranscribeIntent(pass: pass)
  }

  private struct OverlayRetranscribeTicket {
    let id: UInt64
    let generation: UInt64
    let sessionId: String
    let sourceRevision: UInt64
    let captureEpoch: UInt64
    let engineLabel: String
    var acknowledgment: CsUserRevisionResult?
    var projectedReceipt: CsManualDocumentRevisionReceipt?
  }

  private func relayRetranscribeIntent(pass: OverlayRetranscribePass) {
    if archivedTranscript != nil {
      retranscribeArchivedTranscript(pass: pass)
      return
    }
    // One accepted operation at a time: a second pass, or a pass started
    // under a pending Undo/format, would only race the same CAS.
    guard !documentOperationPending else { return }
    guard let engine else {
      presentActionFailure(
        String(localized: "Retranscription needs the recording engine"),
        notice: String(localized: "retranscribe unavailable"))
      return
    }
    guard let projection = latestTranscriptProjection else {
      presentActionFailure(
        String(localized: "The visible take has no session identity"),
        notice: String(localized: "retranscribe unavailable"))
      return
    }
    guard let path = engine.sessionAudioPath(sessionId: projection.sessionId) else {
      presentActionFailure(
        String(localized: "The visible take's audio is unavailable"),
        notice: String(localized: "take audio unavailable"))
      return
    }
    let prefixedPath = "\(pass.pathPrefix)\(path)"
    let generation = captureGeneration

    cancelAutoHide()
    let passEngine =
      pass == .cloud
      ? String(localized: "cloud", comment: "Retranscribe pass: the cloud engine")
      : String(localized: "local Whisper HQ", comment: "Retranscribe pass: the local engine")
    let previousChip = engineChip
    let running = String(
      localized: "retranscribing · \(passEngine)",
      comment: "The placeholder is the name of the engine running the pass")
    engineChip = running
    engineChipLatched = true
    showFooterNotice(running, persists: true)
    retranscribeTickets &+= 1
    let ticket = retranscribeTickets
    retranscribeTicket = OverlayRetranscribeTicket(
      id: ticket, generation: generation, sessionId: projection.sessionId,
      sourceRevision: projection.reducerRevision, captureEpoch: projection.captureEpoch,
      engineLabel: passEngine)
    Task { @MainActor [weak self] in
      defer {
        if let self, let pending = self.retranscribeTicket,
          pending.id == ticket, pending.acknowledgment == nil
        {
          self.retranscribeTicket = nil
        }
      }
      guard let self, self.ownsRetranscription(ticket) else { return }
      do {
        let result = try await engine.transcribeTake(
          sessionId: projection.sessionId, path: prefixedPath)
        guard self.ownsRetranscription(ticket) else { return }
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
          self.retranscribeTicket = nil
          self.engineChip = previousChip
          self.presentActionFailure(
            String(
              localized: "The \(passEngine) pass returned no text",
              comment: "The placeholder is the name of the engine that ran the pass"),
            notice: String(localized: "retranscribe returned no text"))
          self.restartAutoHideCountdown()
          return
        }
        let receipt = try await engine.commitRetranscribeRevision(
          sessionId: projection.sessionId,
          sourceRevision: projection.reducerRevision,
          renderedText: text)
        guard self.ownsRetranscription(ticket) else { return }
        guard receipt.sessionId == projection.sessionId,
          receipt.sourceRevision == projection.reducerRevision,
          receipt.sourceRevision < UInt64.max,
          receipt.revision == receipt.sourceRevision + 1,
          !receipt.provenanceReceipt.isEmpty
        else {
          self.retranscribeTicket = nil
          self.engineChip = previousChip
          self.presentActionFailure(
            String(localized: "Couldn't apply the new transcription. Try again."),
            notice: String(localized: "Retranscription failed"))
          self.restartAutoHideCountdown()
          return
        }
        self.retranscribeTicket?.acknowledgment = receipt
        self.finishProjectedRetranscription()
      } catch {
        guard self.ownsRetranscription(ticket) else { return }
        self.retranscribeTicket = nil
        self.engineChip = previousChip
        let described = error.userFacingMessage
        self.presentActionFailure(
          String(localized: "Couldn't transcribe this take again"),
          notice: String(localized: "Retranscription failed"))
        self.errorDiagnosticDetail = described
        self.errorFooterSummary = String(localized: "Retranscription failed")
        self.errorLifecycleDetail =
          self.activeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          ? String(localized: "No new transcript was produced for this take.")
          : String(localized: "The existing transcript is still here.")
        self.refreshRetranscriptionAvailability()
        self.restartAutoHideCountdown()
      }
    }
  }

  private func ownsRetranscription(_ ticket: UInt64) -> Bool {
    guard let pending = retranscribeTicket, pending.id == ticket else { return false }
    return pending.generation == captureGeneration
      && latestTranscriptProjection?.sessionId == pending.sessionId
      && latestTranscriptProjection?.captureEpoch == pending.captureEpoch
  }

  /// The listener queues projections independently of the FFI continuation.
  /// Remember the real receipt even when it reaches the canvas before its ACK.
  private func observeRetranscriptionProjection(_ projection: CsTranscriptProjectionEvent) {
    guard let pending = retranscribeTicket else { return }
    guard ownsRetranscription(pending.id) else {
      // This callback runs only after the projection was admitted as the
      // current canvas. Its replacement cannot inherit an obsolete request.
      retranscribeTicket = nil
      return
    }
    guard projection.terminal,
      projection.sessionId == pending.sessionId,
      projection.captureEpoch == pending.captureEpoch,
      let receipt = projection.documentRevisionReceipt,
      receipt.provenance == .retranscribe,
      receipt.sessionId == pending.sessionId,
      receipt.sourceRevision == pending.sourceRevision,
      receipt.sourceRevision < UInt64.max,
      receipt.revision == receipt.sourceRevision + 1,
      receipt.revision == projection.reducerRevision,
      !receipt.receiptId.isEmpty,
      receipt.renderedText.utf8.elementsEqual(projection.renderedText.utf8)
    else { return }
    if let epoch = receipt.captureEpoch {
      guard epoch > 0, epoch == pending.captureEpoch,
        receipt.captureReceiptId?.isEmpty == false
      else { return }
    } else {
      guard !projection.acousticReceipts.isEmpty else { return }
    }
    retranscribeTicket?.projectedReceipt = receipt
    finishProjectedRetranscription()
  }

  private func finishProjectedRetranscription() {
    guard let pending = retranscribeTicket, ownsRetranscription(pending.id),
      let acknowledgment = pending.acknowledgment,
      let receipt = pending.projectedReceipt,
      acknowledgment.sessionId == receipt.sessionId,
      acknowledgment.sourceRevision == receipt.sourceRevision,
      acknowledgment.revision == receipt.revision,
      acknowledgment.provenanceReceipt == receipt.receiptId,
      acknowledgment.renderedText.utf8.elementsEqual(receipt.renderedText.utf8)
    else { return }
    retranscribeTicket = nil
    // A later accepted revision or an archive owns its own chrome. Completing
    // this attempt must not overwrite that successor with an old success.
    guard archivedTranscript == nil,
      latestTranscriptProjection?.reducerRevision == acknowledgment.revision
    else { return }
    noteArchiveRefusal(acknowledgment.archiveRefusal)
    engineChip = pending.engineLabel
    errorMessage = nil
    errorDiagnosticDetail = nil
    showFooterNotice(String(localized: "retranscribed"))
    restartAutoHideCountdown()
  }

  /// Undo/Redo or a version pick waiting for the projection that answers it.
  /// A formatted target answers with its presentation, after the receipt.
  struct OverlayPendingNavigation: Equatable {
    let sessionId: String
    let sourceRevision: UInt64
    let expectsPresentation: Bool
  }

  private func presentActionFailure(_ message: String, notice: String) {
    if archivedTranscript != nil {
      archiveActionError = message
    } else {
      errorMessage = message
    }
    showFooterNotice(notice)
  }

  @discardableResult
  func sendToAgent() -> Task<Void, Never>? {
    // One guard for every entry point: while an accepted operation waits for
    // its answer the selected bytes are not settled, so nothing is sent.
    guard !documentOperationPending else { return nil }
    if archivedTranscript != nil { return sendArchivedTranscriptToAgent() }
    guard terminal, canSendToAgent, !isRevisionDraftDirty else { return nil }
    // P0-D: capture user correction on FINAL for quality loop + lexicon learning.
    captureQualityIfEdited(action: "send")
    return deliverAgentTranscript()
  }

  /// Caret-truth probe for the Insert self-paste guard. The overlay is a
  /// non-activating panel that can become key WITHOUT the app being
  /// frontmost (Spotlight-style), so a synthetic Cmd+V follows OUR key
  /// window whenever a Codescribe text view holds the caret — the frontmost
  /// app check on the Rust side cannot see that. Injectable so tests can
  /// simulate both worlds.
  var insertCaretInCodescribeProbe: () -> Bool = {
    guard let keyWindow = NSApp.keyWindow else { return false }
    return keyWindow.firstResponder is NSTextView
  }

  /// Whisper a short footer chip next to `local apple`. Never a floating pill
  /// over the action row. `persists` keeps the chip until the overlay hides
  /// (Paste Here chord); otherwise it fades after the usual toast window.
  func showFooterNotice(_ message: String, persists: Bool = false) {
    toast = message
    toastTask?.cancel()
    guard !persists else { return }
    toastTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 2_600_000_000)
      guard !Task.isCancelled else { return }
      self?.toast = nil
    }
  }

  func close() {
    invalidateHistoryOpens()
    // An unsaved archive edit is retained for explicit recovery before the
    // canvas lets go of it; closing is not a decision to drop it.
    let wasViewingArchive = archivedTranscript != nil
    leaveArchivedTranscript()
    if !wasViewingArchive { discardRevisionDraft() }
    // P0-D: capture user correction on FINAL for quality loop + lexicon learning.
    captureQualityIfEdited(action: "close")
    cancelWarmupWatchdog()
    cancelAutoHide()
    startingTakeTranscriptionBlocker = nil
    pinReleaseArmed = false
    toastTask?.cancel()
    if recording, let engine {
      recording = false
      Task { @MainActor in _ = try? await engine.stopRecording() }
    }
    vadActive = false
    audioReady = false
    warmingUp = false
    transcribing = false
    isFinalPass = false
    onCloseIntent?()
  }

  func refreshRetranscriptionAvailability() {
    cloudRetranscribeConfigured = engine?.cloudRetranscribeConfigured() ?? false
    currentTakeAudioAvailable =
      latestTranscriptProjection.map {
        engine?.sessionAudioPath(sessionId: $0.sessionId) != nil
      } ?? false
  }

  private func refreshOverlayPolicyTruth() {
    refreshRetranscriptionAvailability()
    guard let truth = engine?.currentOverlayPolicy() else { return }
    autoFormatLevel = truth.autoFormatLevel
  }

  /// A Settings or Quick Settings write reached `settings.json`. An idle
  /// overlay re-reads the canonical policy so it shows the new level now,
  /// not at the next take. A take in flight (warming, recording, tail decode,
  /// final pass) keeps the snapshot latched at its start, and an explicit
  /// one-shot format carries its own level, so neither is touched. Reads
  /// only: transcript, document and presentation state stay as they are.
  func canonicalConfigurationDidChange() {
    // A display name, not a take policy: it follows the write at once.
    refreshSharedChannelName()
    guard !warmingUp, !recording, !transcribing, !isFinalPass else { return }
    refreshOverlayPolicyTruth()
  }

  private var engineChipLatched = false

  private func refreshEngineChip(reset: Bool) {
    if reset { engineChipLatched = false }
    guard !engineChipLatched else { return }
    engineChipLatched = true
    if let serving = currentServingVerdict() {
      let engine = serving.engine.trimmingCharacters(in: .whitespacesAndNewlines)
      if !engine.isEmpty {
        engineChip = Self.displayEngineChip(engine)
        return
      }
    }
    engineChip = "not yet served"
  }

  /// Consume the canonical Rust indicator mode. Agent arm is a one-shot
  /// session latch; the accepted orange processing phase must not disarm it.
  private func publish<Value: Equatable>(
    _ keyPath: ReferenceWritableKeyPath<OverlayState, Value>, _ value: Value
  ) {
    if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
  }

  func applyIndicatorMode(_ mode: CsIndicatorMode) {
    publish(\.indicatorMode, mode)
    if mode == .assistive {
      agentSessionArmed = true
    }
  }

  /// AppKit reports window motion separately from SwiftUI content events.
  /// Position sticks only in Free motion; anchored mode snaps back on next show.
  func userDraggedOverlay() {
    restartAutoHideCountdown()
  }

  /// A live edge-drag resize is activity and therefore receives a fresh window.
  func userResizedOverlay() {
    restartAutoHideCountdown()
  }

  /// Hover pauses dismissal entirely; leaving starts a new full countdown
  /// (five seconds, or the pin release's three).
  func setPointerHovering(_ hovering: Bool) {
    guard hovering != isPointerHovering else { return }
    isPointerHovering = hovering
    if hovering { undoAutomaticFoldInFlight() }
    noteAutoCollapseActivity()
    guard isTerminalMode else { return }
    if hovering {
      cancelAutoHide()
    } else {
      restartAutoHideCountdown()
    }
  }

  // MARK: P0-D quality loop

  private func captureQualityIfEdited(action: String) {
    // An archive has no delivered take to compare against; its text must
    // never be recorded as a correction of the take behind it.
    guard archivedTranscript == nil, mode == .formatted else { return }
    // `commitOverlayQualityRecord` is a free FFI function, not a call on the
    // injected `engine` — so a mocked engine does NOT stop it, and the XCTest
    // suite was appending two synthetic corrections ("original delivered
    // transcript here with user fix") to the FOUNDER'S live
    // ~/.x9bus/quality/corrections.jsonl on every run. 276 of 501 rows
    // in the real store came from test runs, and they surfaced in Settings ›
    // Dictionary as if the user had made them (Founder screenshot
    // 2026-08-09 14:21, three seconds after a suite finished). The keychain
    // test-host gate landed earlier did not cover this path.
    guard !QualityCaptureHost.isRunningTests else { return }
    let delivered = deliveredText.trimmingCharacters(in: .whitespacesAndNewlines)
    let edited = formattedText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !edited.isEmpty else { return }
    let isEdited = delivered != edited
    // Unedited transcripts used to never reach the review queue — but "not
    // corrected on the overlay" means "no time right now", not "perfect"
    // (Founder, 2026-08-09). Capture them once per session, on close, so
    // Settings › Dictionary can serve as the deferred correction desk. The
    // identical delivered/edited pair teaches the lexicon nothing (word-pair
    // extraction over a zero delta yields zero rules), so this fills the
    // queue without poisoning learning.
    guard isEdited || action == "close" else { return }
    // Raw text and formatting level come from accepted Rust provenance of the
    // bytes on the canvas, never from the selected automatic level. When
    // neither the history nor the document names them, no receipt is written:
    // formatted bytes must not be filed as Raw, nor Raw under a level.
    guard let provenance = qualityProvenance else { return }
    let recordedAction = isEdited ? action : "close-unreviewed"
    let editProvenance = userRevisionProvenance
    if isEdited {
      // A string difference is not sufficient evidence of a user edit. Only a
      // reducer-returned user-edit receipt may enter the learning loop.
      guard let editProvenance else { return }
      guard qualityCapturedProvenance != editProvenance else { return }
      qualityCapturedProvenance = editProvenance
    }
    // Bridge FFI (generated by uniffi) appends the quality JSONL and feeds safe
    // candidates to lexicon.custom.jsonl. That is blocking disk I/O, so it runs
    // off the main actor — Copy/Send/Close must never wait on the disk.
    let rawForRecord = provenance.rawText
    let formattingLevel = provenance.formattingLevel.rawValue
    // The admitted projection contract does not currently expose aggregate
    // Whisper confidence. Persist absence honestly instead of maintaining an
    // unwritten Swift confidence shadow.
    let avgLogprob: Float? = nil
    let speechPct: Float? = nil
    let confidenceFlags: [String] = []
    Task.detached(priority: .utility) { [weak self] in
      // Pass action through to meta (over-correct P2-03). try? because FFI throws on err but
      // quality write is best-effort; never block UI action.
      let result = try? commitOverlayQualityRecord(
        input: CsOverlayCorrectionInput(
          rawText: rawForRecord,
          deliveredText: delivered,
          editedText: edited,
          action: recordedAction,
          formattingLevel: formattingLevel,
          editProvenance: editProvenance,
          avgLogprob: avgLogprob,
          speechPct: speechPct,
          confidenceFlags: confidenceFlags
        )
      )
      if let acknowledgement = result?.acknowledgement, !acknowledgement.isEmpty {
        await MainActor.run {
          self?.showToast(acknowledgement)
        }
      }
    }
  }

  /// Provenance of the canvas bytes for the quality receipt. With accepted
  /// operations it is the versions history at this exact revision. Before the
  /// first operation the canvas is the reducer's committed acoustic document,
  /// which is Raw only when no formatter presentation or revision receipt
  /// stands over it. Anything else is unknown.
  private var qualityProvenance: OverlayQualityProvenance? {
    guard let projection = latestTranscriptProjection else { return nil }
    let versions = transcriptVersions
    if !versions.options.isEmpty { return versions.qualityProvenance }
    guard projection.reducerAction != "derived_projection",
      projection.documentRevisionReceipt == nil
    else { return nil }
    return OverlayQualityProvenance(rawText: projection.renderedText, formattingLevel: .off)
  }

  // MARK: Edit as revision (Swift side; Rust ledger mints the revision)

  /// The canvas took keyboard focus. Review stays open while the user types.
  func beginTranscriptEdit() {
    guard isTranscriptEditable, !isEditingTranscript else { return }
    isEditingTranscript = true
    // Taking the final canvas for review requires an explicit Agent send,
    // even after focus leaves or the reducer accepts the revision.
    agentAutoSendCancelled = true
    if archivedTranscript != nil { archiveActionError = nil } else { revisionCommitError = nil }
    cancelAutoHide()
    noteAutoCollapseActivity()
  }

  /// The canvas gave keyboard focus back. A dirty draft commits after a short
  /// grace so an explicit Discard / Close click can still cancel it.
  func endTranscriptEdit() {
    guard isEditingTranscript else { return }
    isEditingTranscript = false
    if isRevisionDraftDirty && showsMyDictation {
      scheduleRevisionCommitAfterFocusExit()
    } else if terminal {
      restartAutoHideCountdown()
    }
    noteAutoCollapseActivity()
  }

  /// Canvas bytes changed under the user's caret.
  func updateRevisionDraft(_ text: String) {
    guard isTranscriptEditable else { return }
    if archivedTranscript != nil {
      archiveDraft = text
      noteRevisionDraftActivity()
      return
    }
    revisionDraft = text
    noteRevisionDraftActivity()
  }

  /// User typing is local draft activity: keep the review panel alive without
  /// mutating projected text or any delivery source.
  func noteRevisionDraftActivity() {
    if archivedTranscript != nil { archiveActionError = nil } else { revisionCommitError = nil }
    if isRevisionDraftDirty || isEditingTranscript {
      cancelAutoHide()
    } else if terminal {
      restartAutoHideCountdown()
    }
    noteAutoCollapseActivity()
  }

  /// Commit on a genuine focus exit, but wait one click's worth so an explicit
  /// Discard or Close can cancel the scheduled commit before it crosses FFI.
  /// (T15 yielded once; a Discard click resigns the canvas on mouse-down and
  /// fires on mouse-up, and a bare yield ran the commit in between.)
  static let focusExitCommitGraceNanoseconds: UInt64 = 300_000_000

  func scheduleRevisionCommitAfterFocusExit() {
    revisionFocusCommitTask?.cancel()
    revisionFocusCommitTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: OverlayState.focusExitCommitGraceNanoseconds)
      guard !Task.isCancelled, self?.showsMyDictation == true else { return }
      self?.commitRevisionDraft()
    }
  }

  func discardRevisionDraft() {
    revisionFocusCommitTask?.cancel()
    revisionFocusCommitTask = nil
    guard !revisionCommitPending, !formatterCommitPending else { return }
    if let archivedTranscript {
      archiveDraft = archivedTranscript.text
      archiveGeneratedWork = nil
      archiveActionError = nil
      if !isEditingTranscript { restartAutoHideCountdown() }
      return
    }
    revisionDraft = formattedText
    revisionCommitError = nil
    if terminal, !isEditingTranscript { restartAutoHideCountdown() }
  }

  /// Send an immutable compare-and-swap request to Rust. This method never
  /// changes `formattedText`; the draft remains pending until the matching
  /// reducer projection returns through `applyTranscriptProjection`.
  func commitRevisionDraft() {
    revisionFocusCommitTask?.cancel()
    revisionFocusCommitTask = nil
    guard isTranscriptEditable, isRevisionDraftDirty, !revisionCommitPending,
      !formatterCommitPending, pendingNavigation == nil, !retranscribePending
    else {
      return
    }
    if archivedTranscript != nil {
      commitArchivedDraft()
      return
    }
    guard terminal, latestTranscriptProjection?.terminal == true else {
      revisionCommitError = "The take has no terminal document revision — your draft is kept"
      return
    }
    let proposed = revisionDraft
    guard !proposed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      revisionCommitError = String(localized: "A transcript revision cannot be empty")
      return
    }
    guard let projection = latestTranscriptProjection, let engine else {
      revisionCommitError = String(localized: "Transcript revision authority is unavailable")
      return
    }
    revisionCommitPending = true
    revisionCommitError = nil
    pendingRevisionSessionId = projection.sessionId
    pendingRevisionSource = projection.reducerRevision
    pendingRevisionDraft = proposed
    revisionRequestGeneration &+= 1
    let requestGeneration = revisionRequestGeneration
    cancelAutoHide()
    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let receipt = try await engine.commitUserRevision(
          sessionId: projection.sessionId,
          sourceRevision: projection.reducerRevision,
          renderedText: proposed
        )
        // The reducer may already have painted and cleared pending. A
        // durable-write refusal still belongs to this session's accepted operation.
        guard revisionRequestGeneration == requestGeneration,
          latestTranscriptProjection?.sessionId == projection.sessionId,
          receipt.sessionId == projection.sessionId,
          receipt.sourceRevision == projection.reducerRevision
        else { return }
        noteArchiveRefusal(receipt.archiveRefusal)
        guard revisionRequestGeneration == requestGeneration, revisionCommitPending,
          pendingRevisionSessionId == projection.sessionId,
          pendingRevisionSource == projection.reducerRevision,
          latestTranscriptProjection?.sessionId == projection.sessionId
        else { return }
        guard receipt.sessionId == projection.sessionId,
          receipt.sourceRevision == projection.reducerRevision,
          receipt.revision > receipt.sourceRevision,
          receipt.renderedText == proposed,
          receipt.provenanceReceipt.hasPrefix("user-edit-")
        else {
          revisionCommitPending = false
          pendingRevisionSessionId = nil
          pendingRevisionSource = nil
          pendingRevisionDraft = nil
          revisionCommitError = String(localized: "Transcript revision receipt was inconsistent")
          return
        }
        // The callback can arrive before this acknowledgement. Either way,
        // projection — never this receipt — owns the visible state transition.
      } catch {
        guard revisionRequestGeneration == requestGeneration, revisionCommitPending,
          pendingRevisionSessionId == projection.sessionId,
          pendingRevisionSource == projection.reducerRevision,
          latestTranscriptProjection?.sessionId == projection.sessionId
        else { return }
        revisionCommitPending = false
        pendingRevisionSessionId = nil
        pendingRevisionSource = nil
        pendingRevisionDraft = nil
        revisionCommitError = String(
          localized: "Couldn't commit transcript revision: \(error.userFacingMessage)",
          comment: "The placeholder is the engine's own failure text")
      }
    }
  }

  func prepareForExternalStart() {
    handleRecordingPreparing()
  }

  /// True once THIS capture proved it is alive: the recorder confirmed, audio
  /// or speech was measured, the final pass began, or Rust admitted text for it.
  /// Warmup is the only state the watchdog is allowed to dismiss, so this is
  /// exactly the predicate that must never regress under a duplicate beat.
  private var captureProvedLife: Bool {
    audioReady || vadActive || hasMeasuredAudioLevel || transcribing
      || latestTranscriptProjection != nil
  }

  func handleRecordingPreparing() {
    // A `preparing` that repeats for a capture which already PROVED it is alive
    // must not un-prove it. The unconditional `warmingUp = true` /
    // `audioReady = false` below, followed by `armWarmupWatchdog()`, re-armed
    // the orphan watchdog against a live take: four seconds later it saw
    // `warmingUp && !finalized` for an UNCHANGED generation, so the generation
    // fence passed, and it aborted the capture the user was still speaking into.
    // The generation guard cannot help here — same capture, same generation.
    //
    // Only the warmup fields and the watchdog are off limits. The route is
    // still re-derived, because the documented mid-hold Fn -> Fn+Shift upgrade
    // is delivered on exactly such a repeated beat (docs/TRANSCRIPT_BUS.md,
    // tray identity boundary), and suppressing it here would trade one silent
    // failure for another.
    if recording, captureProvedLife {
      agentSessionArmed = indicatorMode == .assistive
      refreshOverlayPolicyTruth()
      onRecordingPreparing?()
      return
    }
    agentSessionArmed = indicatorMode == .assistive
    finalized = false
    isFinalPass = false
    warmingUp = true
    audioReady = false
    hasMeasuredAudioLevel = false
    levelMeter.reset()
    if !recording {
      // Duplicate preparing/started for an OPEN capture must never reach this
      // branch: it would re-fence a take whose text was already admitted.
      admitNewCapture()
      resetTranscript()
      errorMessage = nil
      // The dictation clock is evidence of capture and starts at `started`.
      // A preparing the controller never turns into a take (Fn released
      // inside the hold delay, a hold declined beside an open channel) is
      // answered with a bare stop; a clock opened here froze at 00:00 and,
      // with no terminal ever coming, held the header on a disabled stop
      // until the next take (Founder, 2026-10-23). The previous take's frozen
      // clock ends with its document; a live channel keeps the counter, and
      // a dictation clock still standing under it would reopen this reset
      // document as "awaiting text" (the hang-up chord's Fn-down did that).
      if channelAudioCaptureActive {
        handCaptureClockToLiveChannel()
      } else {
        clearCaptureClock()
      }
      // No readiness toast here: preparing comes before the controller's
      // admission for this take, so the stored verdict may be old.
      applyTakeStartPresentation()
    }
    recording = true
    refreshOverlayPolicyTruth()
    refreshEngineChip(reset: true)
    onRecordingPreparing?()
    armWarmupWatchdog()
  }

  func handleRecordingStarted() {
    cancelWarmupWatchdog()
    finalized = false
    isFinalPass = false
    warmingUp = false
    audioReady = true
    if !recording {
      hasMeasuredAudioLevel = false
      levelMeter.reset()
      admitNewCapture()
      resetTranscript()
      errorMessage = nil
      applyTakeStartPresentation()
    }
    recording = true
    if !captureDidStart {
      beginCaptureClock()
      followDictationCapturePresentation()
      settleTranscriptionReadinessForStartedTake()
    }
    captureDidStart = true
    refreshOverlayPolicyTruth()
    refreshEngineChip(reset: false)
    onRecordingStarted?()
  }

  func finishControllerRecording() {
    let shouldNotifyStopped =
      !finalized && (recording || warmingUp || transcribing || audioReady || vadActive)
    cancelWarmupWatchdog()
    startingTakeTranscriptionBlocker = nil
    recording = false
    warmingUp = false
    transcribing = false
    audioReady = false
    vadActive = false
    isFinalPass = false
    // A live channel's clock is frozen by the roster when its last channel
    // closes; an orphaned preparing during that take must not stop it early,
    // and a dictation that stopped beside the channel hands the counter over.
    if channelAudioCaptureActive {
      handCaptureClockToLiveChannel()
    } else {
      freezeCaptureClock()
      levelMeter.reset()
      hasMeasuredAudioLevel = false
    }

    if shouldNotifyStopped {
      finalized = true
      onRecordingStopped?()
    }
    // The live capture hold ended.
    noteAutoCollapseActivity()
  }

  /// Native hold-release / toggle-stop lifecycle evidence. It freezes capture
  /// resources and guards duplicate transitions, but never selects a visible
  /// phase; only a projection can do that.
  func handleRecordingFinalising() {
    guard recording, !finalized, !transcribing else { return }
    cancelWarmupWatchdog()
    warmingUp = false
    transcribing = true
    // Finalising proves a capture ran even when its `started` was lost (a
    // lagged broadcast is repainted from controller truth). That take still
    // owes its terminal text, so it keeps a dictation clock to await it.
    if !captureDidStart { beginCaptureClock() }
    freezeCaptureClock()
    if !channelAudioCaptureActive {
      levelMeter.reset()
      hasMeasuredAudioLevel = false
    }
  }

  // MARK: Warmup watchdog (orphaned "starting" overlay recovery)

  /// Arm (or re-arm) the warmup watchdog. Called every time an optimistic
  /// "preparing" overlay is shown; a re-arm cancels any prior pending fire so
  /// rapid repeated preparing events collapse to a single 4s window.
  private func armWarmupWatchdog() {
    warmupWatchdogTask?.cancel()
    let generation = captureGeneration
    warmupWatchdogTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: OverlayState.warmupWatchdogNanos)
      guard !Task.isCancelled else { return }
      self?.fireWarmupWatchdog(generation: generation)
    }
  }

  /// Cancel the pending watchdog. Called from every path that proves the session
  /// progressed (started / streaming activity / vad) or terminated (stop /
  /// finalize / close), so a genuine session never trips the fallback dismiss.
  private func cancelWarmupWatchdog() {
    warmupWatchdogTask?.cancel()
    warmupWatchdogTask = nil
  }

  /// Fallback dismiss for a stuck optimistic overlay. Only fires if we are STILL
  /// in the "starting" state (`warmingUp`, not finalized) — if any real event
  /// already progressed us, `warmingUp` is false and this is a no-op.
  /// `generation` is the capture this watchdog was armed for. A successor take
  /// that re-armed (or a capture that already ended and was replaced) leaves a
  /// resumed older task here; dismissing on it would close the wrong overlay.
  private func fireWarmupWatchdog(generation: UInt64) {
    guard generation == captureGeneration else { return }
    warmupWatchdogTask = nil
    guard warmingUp, !finalized else { return }
    abortRecordingSession(resetTranscript: true)
    onClose?()
  }

  private var isTerminalMode: Bool {
    terminal
  }

  /// The "Transcription Overlay" preference as the panel's owner last read it
  /// (take start, status card, preference write). A plain value, never a
  /// settings read: the countdown runs on hover-out and every terminal paint.
  /// The pin keeps the transcript overlay between takes; with the preference
  /// off there is no such overlay, so a status card shown despite it leaves on
  /// the ordinary countdown instead of staying until closed by hand.
  @ObservationIgnored var transcriptOverlayEnabled = true

  private var pinKeepsOverlayVisible: Bool {
    keepVisibleBetweenTakes && transcriptOverlayEnabled
  }

  private var mayAutoSendRefusedAgentTake: Bool {
    agentSessionArmed && agentFinalTranscriptAppeared && !agentAutoSendCancelled
      && canSendToAgent
      && !formattedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func restartAutoHideCountdown() {
    // Every auto-hide restart is user or presentation activity (drag, resize,
    // edit end, draft resolution, terminal status, archive action).
    noteAutoCollapseActivity()
    if selectedReplyPlaybackActive {
      cancelAutoHide()
      return
    }
    if hasOpenChannel {
      cancelAutoHide()
      return
    }
    if pinKeepsOverlayVisible && !agentSessionArmed {
      cancelAutoHide()
      return
    }
    // A presentation revision may arrive before the controller's lifecycle
    // terminal. The Agent timer starts only after that terminal is observed.
    if agentSessionArmed && !agentFinalTranscriptAppeared {
      cancelAutoHide()
      return
    }
    if agentSessionArmed && !autoSendEnabled() {
      cancelAutoHide()
      return
    }
    // Refused coverage keeps recovery visible. The one exception is an armed
    // Agent take with untouched final words: its deadline sends through the
    // existing permission gate, without claiming an acoustic seal.
    guard mode != .coverageRefused || mayAutoSendRefusedAgentTake else {
      cancelAutoHide()
      return
    }
    // A take under review (caret in the canvas, or an uncommitted draft) is
    // never auto-hidden out from under the user.
    guard isTerminalMode, !presentationInteractionHeld, !isEditingTranscript,
      !isRevisionDraftDirty
    else {
      cancelAutoHide()
      return
    }
    cancelAutoHide()
    let terminalDelay = agentSessionArmed ? autoSendDelay() : OverlayState.autoHideDelaySeconds
    let delay =
      pinReleaseArmed
      ? OverlayState.pinReleaseDelaySeconds
      : presentationMode == .expanded
        ? max(terminalDelay, selectedReplyReadingSeconds ?? 0)
        : terminalDelay
    autoHideDeadline = nowProvider() + delay
    scheduleAutoHideWake(after: delay, generation: captureGeneration)
  }

  private func scheduleAutoHideWake(after delay: TimeInterval, generation: UInt64) {
    let nanoseconds = UInt64(max(0, delay) * 1_000_000_000)
    autoHideTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: nanoseconds)
      guard !Task.isCancelled else { return }
      self?.evaluateAutoHideDeadline(rescheduleIfEarly: true, generation: generation)
    }
    startAgentSendCountdownIfArmed(generation: generation)
  }

  /// The deadline that sends an armed Agent take is visible, never silent: a
  /// one-second ticker keeps `agentSendCountdownSeconds` honest while the
  /// deadline stands (Maciej, 2026-10-14: "odliczanie musi być jawne").
  private func startAgentSendCountdownIfArmed(generation: UInt64) {
    agentCountdownTask?.cancel()
    agentCountdownTask = nil
    guard agentSessionArmed, agentFinalTranscriptAppeared, !agentAutoSendCancelled,
      !agentDeliveryStarted, autoSendEnabled(), autoHideDeadline != nil
    else {
      agentSendCountdownSeconds = nil
      return
    }
    refreshAgentSendCountdown()
    agentCountdownTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        guard let self, generation == self.captureGeneration, let deadline = self.autoHideDeadline
        else { return }
        let remaining = deadline - self.nowProvider()
        guard remaining > 0 else { return }
        // Wake on the next whole second so the shown value flips on time.
        let fraction = remaining - remaining.rounded(.down)
        let wait = fraction > 0.02 ? fraction : 1
        try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        guard !Task.isCancelled else { return }
        self.refreshAgentSendCountdown()
      }
    }
  }

  /// Recompute the shown countdown from the clock. The ticker calls it every
  /// second; tests call it after advancing their injected clock.
  func refreshAgentSendCountdown() {
    guard let deadline = autoHideDeadline, agentSessionArmed, agentFinalTranscriptAppeared,
      !agentAutoSendCancelled, !agentDeliveryStarted, autoSendEnabled()
    else {
      agentSendCountdownSeconds = nil
      return
    }
    agentSendCountdownSeconds = Self.countdownSeconds(until: deadline, now: nowProvider())
  }

  static func countdownSeconds(until deadline: TimeInterval, now: TimeInterval) -> Int {
    max(0, Int((deadline - now).rounded(.up)))
  }

  private func stopAgentSendCountdown() {
    agentCountdownTask?.cancel()
    agentCountdownTask = nil
    agentSendCountdownSeconds = nil
  }

  /// The terminal outcome of the take named by `generation` may close its own
  /// overlay. A wake that survives into a successor capture is refused here
  /// rather than at the flags: `terminal`/`autoHideDeadline` describe whatever
  /// take is current, so they cannot answer "was this deadline mine?".
  private func evaluateAutoHideDeadline(rescheduleIfEarly: Bool, generation: UInt64) {
    guard generation == captureGeneration else { return }
    autoHideTask = nil
    if selectedReplyPlaybackActive {
      cancelAutoHide()
      return
    }
    if pinKeepsOverlayVisible && !agentSessionArmed {
      cancelAutoHide()
      return
    }
    if agentSessionArmed && !agentFinalTranscriptAppeared {
      cancelAutoHide()
      return
    }
    if agentSessionArmed && !autoSendEnabled() {
      cancelAutoHide()
      return
    }
    // Recheck the current verdict: an older wake cannot dismiss refused
    // recovery. An armed, untouched Agent take may reach its send gate.
    guard mode != .coverageRefused || mayAutoSendRefusedAgentTake else {
      cancelAutoHide()
      return
    }
    // Cancellation and a stale wake can race. Recheck the live interaction,
    // including the pointer that was already on the Unpin button.
    guard !presentationInteractionHeld else {
      cancelAutoHide()
      return
    }
    guard isTerminalMode, let deadline = autoHideDeadline
    else { return }
    let remaining = deadline - nowProvider()
    if remaining > 0 {
      if rescheduleIfEarly {
        scheduleAutoHideWake(after: remaining, generation: generation)
      }
      return
    }
    autoHideDeadline = nil
    if agentSessionArmed, agentFinalTranscriptAppeared {
      if !agentAutoSendCancelled {
        sendToAgent()
      }
      return
    }
    // The terminal hide can come due before an expanded panel's idle return.
    // Closing then would take the full panel off screen, so the hide waits for
    // the return. Never folds nothing, so it does not wait. A deadline dropped
    // without a later signal is re-armed here, otherwise neither timer would
    // ever run.
    if autoCollapsePending {
      autoHideAwaitingCollapse = generation
      if autoCollapse.deadline == nil { noteAutoCollapseActivity() }
      return
    }
    if pinReleaseArmed {
      pinReleaseArmed = false
      onPinReleased?()
      return
    }
    onClose?()
  }

  /// Deterministic XCTest seam: tests inject a monotonic clock, advance it,
  /// and evaluate the same deadline logic without wall-clock sleeps.
  /// Supplying a previously armed deadline models a pending wake independently
  /// of scheduling cancellation, so the deadline's refusal guard is falsifiable.
  func fireAutoHideNowForTests(armedDeadline: TimeInterval? = nil) {
    if let armedDeadline { autoHideDeadline = armedDeadline }
    fireAutoHideForTests(generation: captureGeneration)
  }

  /// The first show is already expanded and owes no compact form. Production
  /// preview helpers reach that by assigning the mode directly; tests cannot,
  /// because `presentationMode` has no writer outside this type.
  func adoptExpandedFirstShowForTests() {
    presentationMode = .expanded
    autoCollapse.forget()
  }

  /// Deterministic negative seam: replay a wake that was armed by an EARLIER
  /// capture (pass its generation) and prove it cannot close the successor.
  func fireAutoHideForTests(generation: UInt64) {
    guard generation == captureGeneration else { return }
    autoHideTask?.cancel()
    autoHideTask = nil
    evaluateAutoHideDeadline(rescheduleIfEarly: false, generation: generation)
  }

  /// Deterministic negative seam for the orphaned-"starting" watchdog. It does
  /// NOT cancel the live task: cancelling the successor's own watchdog would
  /// hide the very refusal the negative test exists to observe.
  func fireWarmupWatchdogForTests(generation: UInt64) {
    fireWarmupWatchdog(generation: generation)
  }

  private func cancelAutoHide() {
    autoHideTask?.cancel()
    autoHideTask = nil
    autoHideDeadline = nil
    autoHideAwaitingCollapse = nil
    stopAgentSendCountdown()
  }

  /// Whether a terminal hide that came due is waiting for the automatic
  /// collapse; see `evaluateAutoHideDeadline`.
  var autoHideAwaitsAutoCollapse: Bool { autoHideAwaitingCollapse != nil }

  @discardableResult
  private func deliverAgentTranscript() -> Task<Void, Never>? {
    let text = latestTranscriptProjection?.renderedText ?? activeText
    // No `agentSessionArmed` here: the explicit Send button is live for
    // every terminal overlay (dictation and formatting included), and the
    // controller falls back to the session trigger context when no
    // assistive context was armed (review P0-03). Auto-send remains gated
    // on the armed latch by its caller.
    guard !agentDeliveryStarted,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let engine
    else { return nil }
    agentDeliveryStarted = true
    let generation = captureGeneration
    cancelAutoHide()
    return Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let delivered = try await engine.sendAssistiveTranscript(text: text)
        // Rust owns the completed send. These callbacks and flags only own
        // this capture's presentation, never a successor's panel or latch.
        guard generation == captureGeneration else { return }
        if delivered {
          onSendToAgent?(text)
          onClose?()
        } else {
          agentDeliveryStarted = false
          showToast(String(localized: "Agent delivery is no longer available"))
        }
      } catch {
        guard generation == captureGeneration else { return }
        agentDeliveryStarted = false
        showToast(String(localized: "Couldn't send to Agent"))
      }
    }
  }

  private func abortRecordingSession(resetTranscript shouldResetTranscript: Bool = false) {
    let shouldNotifyStopped =
      !finalized && (recording || warmingUp || transcribing || audioReady || vadActive)
    cancelWarmupWatchdog()
    cancelAutoHide()
    startingTakeTranscriptionBlocker = nil
    recording = false
    warmingUp = false
    transcribing = false
    audioReady = false
    vadActive = false
    isFinalPass = false
    freezeCaptureClock()
    levelMeter.reset()
    hasMeasuredAudioLevel = false
    if shouldResetTranscript {
      resetTranscript()
    }
    if shouldNotifyStopped {
      finalized = true
      onRecordingStopped?()
    }
  }

  func handleError(message: String) {
    if let projection = latestTranscriptProjection,
      draftCapture.destination(for: projection.sessionId) != nil,
      draftCapture.hasRequest
    {
      Task {
        await draftCapture.failed(sessionID: projection.sessionId, message: message)
        if !draftCapture.hasRequest {
          let retained =
            latestTranscriptProjection?.sessionId == projection.sessionId
            ? latestTranscriptProjection! : projection
          admitComposerDelivery(retained)
        }
      }
      return
    }
    // Since the bridge-side warning split (`warning_is_user_terminal`), quality
    // receipts (`tail_patch_under_commit`, `layer1_lane_degraded`,
    // `apple_final_window_overlap_normalized`, ...) never reach `on_error` —
    // they are log-only in both bridges. What lands here is a user-terminal
    // failure (`transcription_failed`, start failures): the session is over.
    //
    // The content rule survives from the 2026-08-12 incident (a mislabelled
    // warning ran `presentTerminalError` and discarded 282 already-committed
    // characters): whatever the failure, a non-empty draft is sacred. But
    // "sacred" no longer means pretending the take is alive behind an
    // "Engine warning" toast while the engine is gone — that left the overlay
    // in a zombie live-capture UI with no stop parity. A failure with a draft
    // now ENDS the session exactly like a stop: engine released best-effort
    // (the same orphan-mic guard as `ComposerDictation.handleEngineError`),
    // transcript kept on screen with the normal Copy/Format/Send surface.
    //
    // Only an already admitted Rust projection can be preserved. Listener
    // preview/final callbacks are intentionally not a fallback authority.
    if let projection = latestTranscriptProjection,
      !projection.renderedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      if let engine {
        Task { @MainActor in _ = try? await engine.stopRecording() }
      }
      // Assistive hides the overlay. "Transcript kept" on a canvas the user
      // cannot see is a drop. Hand the live projection to the composer join
      // before abort wipes capture identity — same throne as a clean stop.
      admitComposerDelivery(projection)
      abortRecordingSession()
      errorMessage = String(localized: "Transcription interrupted")
      errorDiagnosticDetail = message
      errorFooterSummary = String(localized: "Transcription incomplete")
      errorLifecycleDetail = String(
        localized: "The text received so far is still here. It may be incomplete.")
      refreshRetranscriptionAvailability()
      showToast(errorFooterSummary)
      return
    }
    presentTerminalError(
      message: message, toast: String(localized: "Couldn't start recording"))
  }

  /// User-facing rewrite for Speech Recognition TCC failures. The engine
  /// reports raw bridge markers (`speech_auth_not_determined` / `_denied` /
  /// `_restricted`); surfacing those verbatim reads as a crash, when the fix
  /// is one System Settings toggle. Returns nil for every other error.
  static func speechAuthNotice(from message: String) -> String? {
    guard message.contains("speech_auth_") else { return nil }
    // One sentence per branch: a translation must be free to reorder it.
    if message.contains("speech_auth_not_determined") {
      return String(
        localized:
          "Apple dictation needs Speech Recognition access — grant it in Settings › Dictation or System Settings › Privacy & Security › Speech Recognition"
      )
    }
    if message.contains("speech_auth_denied") || message.contains("speech_auth_restricted") {
      return String(
        localized:
          "Speech Recognition is off for x9bus — enable it in System Settings › Privacy & Security › Speech Recognition"
      )
    }
    return String(
      localized:
        "Speech Recognition access is unavailable — check System Settings › Privacy & Security › Speech Recognition"
    )
  }

  private func presentTerminalError(message: String, toast: String) {
    let captureHadStarted = captureDidStart
    let speechNotice = OverlayState.speechAuthNotice(from: message)
    let headline =
      speechNotice
      ?? (captureHadStarted
        ? String(localized: "Couldn't finish transcription") : toast)
    abortRecordingSession()
    pendingNoSpeechMessage = nil
    noSpeechNotice = OverlayState.defaultNoSpeechNotice
    isFinalPass = false
    errorMessage = headline
    errorDiagnosticDetail = message
    errorFooterSummary =
      captureHadStarted
      ? String(localized: "Transcription failed") : String(localized: "Recording failed")
    errorLifecycleDetail =
      captureHadStarted
      ? String(localized: "Recording started, but transcription did not finish.")
      : String(localized: "Recording did not start.")
    finalized = true
    refreshRetranscriptionAvailability()
    showToast(speechNotice ?? errorFooterSummary)
  }

  // MARK: Listener-driven mutations (called on the main actor by DictationListener)

  /// Classify a status against the current capture using only what the producer
  /// stated. See `OverlayStatusAddressing` for the protocol evidence.
  func statusAddressing(for event: CsPresentationStatusEvent) -> OverlayStatusAddressing {
    // An empty string is not an identity. Normalise it to "no identity" here
    // rather than letting it match nothing and slip through as an unobserved
    // session — that is the difference between an explicit disposition and an
    // accident of set membership.
    let sessionId = event.sessionId.flatMap { $0.isEmpty ? nil : $0 }
    if let sessionId, retiredProjectionSessions.contains(sessionId) {
      return .retiredSession
    }
    // Present and not retired: either the live take or a session this receiver
    // has never observed. The lifecycle callbacks carry no session id, so an
    // unobserved identity cannot be classified as a predecessor — and the sole
    // producer of `admission_refused` emits it from the start path of the take
    // the user just asked for. It is addressed here, and the paired control for
    // that is a current addressed failure still presenting and releasing.
    guard sessionId == nil else { return .currentCapture }
    let carriesNoCaptureIdentity =
      event.kind == "calibration_succeeded" || event.kind == "calibration_failed"
    if carriesNoCaptureIdentity, recording || warmingUp || transcribing {
      return .foreignToLiveCapture
    }
    return .currentCapture
  }

  /// Paint one Rust-owned status card. This sibling projection may close a
  /// failed/preparing capture lifecycle, but it never creates transcript text,
  /// receipts, or product actions in Swift — and it may only close the capture
  /// its own identity addresses.
  func applyPresentationStatus(_ event: CsPresentationStatusEvent) {
    // A retired take's delayed status is old evidence: it may not block the
    // shared readiness verdict after a repair, any more than it may repaint.
    // A refused channel attempt carries a fresh id and is never retired.
    if let sessionID = event.sessionId, !sessionID.isEmpty,
      retiredProjectionSessions.contains(sessionID),
      event.kind == "transcription_unavailable" || event.kind == "admission_refused"
    {
      if event.kind == "transcription_unavailable" { return }
    } else {
      readiness.apply(event)
    }
    if event.kind == "transcription_unavailable" {
      applyTranscriptionUnavailable(event)
      return
    }
    if event.kind == "channel_admission_refused" {
      applyChannelAdmissionRefused(event)
      return
    }
    if event.kind == "formatting_degraded" {
      guard !event.terminal, let sessionID = event.sessionId,
        sessionID == latestTranscriptProjection?.sessionId,
        !retiredProjectionSessions.contains(sessionID)
      else { return }
      let headline = String(
        localized: "Formatting was not applied",
        comment: "Notice when the transcript is retained after formatting fails")
      presentationStatus = OverlayPresentationStatus(
        schema: event.schema,
        emittedAt: event.emittedAt,
        sessionId: sessionID,
        kind: event.kind,
        code: event.code,
        statusLabel: String(
          localized: "formatting not applied",
          comment: "Status of a transcript delivered without the requested formatting"),
        headline: headline,
        message: String(
          localized: "Your transcript is retained without the requested formatting.",
          comment: "Notice that the retained transcript does not use the requested formatting"),
        isError: event.isError,
        terminal: false,
        calibrationVersion: nil
      )
      onPresentationStatus?()
      showToast(headline)
      return
    }
    if event.terminal, let sessionID = event.sessionId,
      draftCapture.destination(for: sessionID) != nil
    {
      if let projection = latestTranscriptProjection, projection.sessionId == sessionID {
        admitComposerDelivery(projection)
      }
      draftCapture.completed(sessionID: sessionID)
    }
    let addressing = statusAddressing(for: event)
    let presentedHeadline = AdmissionRefusalCopy.headline(
      code: event.code, fallback: event.headline)
    switch addressing {
    case .retiredSession:
      // A known retired session's delayed terminal. `applyTranscriptProjection`
      // has fenced this since the donor cut, but this sibling path released the
      // capture BEFORE it ever looked at `event.sessionId`, so a predecessor's
      // late refusal aborted its successor and reset the successor's transcript.
      // The status carries the identity needed to refuse it; nothing else about
      // the current capture, text, mode or countdown may move.
      return
    case .foreignToLiveCapture:
      // A status with no capture identity, arriving mid-capture. It is still
      // product truth, so the card and its notice are painted, but it may not
      // end a take it cannot name.
      presentationStatus = OverlayPresentationStatus(
        schema: event.schema,
        emittedAt: event.emittedAt,
        sessionId: event.sessionId,
        kind: event.kind,
        code: event.code,
        statusLabel: event.statusLabel,
        headline: presentedHeadline,
        message: event.message,
        isError: event.isError,
        terminal: event.terminal,
        calibrationVersion: event.calibrationVersion
      )
      onPresentationStatus?()
      showToast(presentedHeadline)
      return
    case .currentCapture:
      break
    }
    // A sibling status must keep the retained document's draft and capture
    // completion. Reset transient presentation only when no document is held.
    abortRecordingSession(resetTranscript: latestTranscriptProjection == nil)
    let status = OverlayPresentationStatus(
      schema: event.schema,
      emittedAt: event.emittedAt,
      sessionId: event.sessionId,
      kind: event.kind,
      code: event.code,
      statusLabel: event.statusLabel,
      headline: presentedHeadline,
      message: event.message,
      isError: event.isError,
      terminal: event.terminal,
      calibrationVersion: event.calibrationVersion
    )
    presentationStatus = status
    // Status is a sibling message, not a replacement transcript document.
    // Only a subsequent transcript projection may change the displayed bytes.
    canPaste = false
    canInsert = false
    canCopy = false
    canRetranscribe = false
    canFormat = false
    canSendToAgent = false
    mode = event.isError ? .error : .formatted
    terminal = event.terminal
    if event.terminal { finalized = true }
    errorMessage = event.isError ? event.message : nil
    onPresentationStatus?()
    showToast(presentedHeadline)
    if event.terminal { restartAutoHideCountdown() }
  }

  /// The take keeps recording while nothing it says can be committed. Passive
  /// by contract: no abort, no transcript reset, no mode, terminal or
  /// finalized change. The footer chip follows the readiness owner for the
  /// whole live take; this toast names the blocker once. The status lands
  /// before the take's `started`, whose reset can clear the toast, so the
  /// take's first `started` repeats it from this take's own code
  /// (`settleTranscriptionReadinessForStartedTake`).
  private func applyTranscriptionUnavailable(_ event: CsPresentationStatusEvent) {
    startingTakeTranscriptionBlocker = event.code
    showToast(AdmissionRefusalCopy.unavailableHeadline(code: event.code))
  }

  /// A voice message to an agent channel was refused before its microphone
  /// opened. Its session id names that refused attempt and no capture, so a
  /// take that is live or still on the canvas keeps its text, mode, draft,
  /// microphone phase and countdown untouched: it gets a toast and nothing
  /// else. With nothing on the canvas the refusal shows as a status card that
  /// hides itself. The Rust message is diagnostic and is never shown.
  private func applyChannelAdmissionRefused(_ event: CsPresentationStatusEvent) {
    let headline = AdmissionRefusalCopy.messageNotSent()
    let captureLive = recording || warmingUp || transcribing
    if captureLive || latestTranscriptProjection != nil || archivedTranscript != nil {
      showToast(headline)
      if !captureLive { onPresentationStatus?() }
      return
    }
    presentationStatus = OverlayPresentationStatus(
      schema: event.schema,
      emittedAt: event.emittedAt,
      sessionId: event.sessionId,
      kind: event.kind,
      code: event.code,
      statusLabel: String(
        localized: "message not sent",
        comment: "Overlay status pill: a voice message to an agent was refused"),
      headline: headline,
      message: AdmissionRefusalCopy.unavailableHeadline(code: event.code),
      isError: true,
      terminal: true,
      calibrationVersion: nil
    )
    mode = .error
    terminal = true
    finalized = true
    onPresentationStatus?()
    showToast(headline)
    restartAutoHideCountdown()
  }

  /// The first `started` of a capture settles what its toast says about
  /// readiness, from evidence about this take only, never from the stored
  /// verdict:
  /// - the controller named a blocker for this take: the toast names it again
  ///   if the take-start reset cleared it, so no take records in silence;
  /// - it named none while the stored verdict is blocked: the blocker was
  ///   probably repaired outside a calibration (a microphone grant, a device,
  ///   the Seal lane). The verdict is re-read and no toast is shown. A start
  ///   alone does not clear the verdict, because a conversation start and a
  ///   lagged repaint reach `started` without the controller's admission.
  private func settleTranscriptionReadinessForStartedTake() {
    defer { startingTakeTranscriptionBlocker = nil }
    if let code = startingTakeTranscriptionBlocker {
      if toast == nil { showToast(AdmissionRefusalCopy.unavailableHeadline(code: code)) }
    } else if readiness.isBlocked {
      readiness.refresh()
    }
  }

  /// Paint the engine document directly. An unfamiliar chrome phase must not
  /// prevent text delivery; retain the current chrome until a known phase arrives.
  /// Passive paint only. Neither capture admission nor document state is
  /// inferred from compact text. Sequence 1 comes from the opened recorder.
  func applyCompactProjection(_ projection: CsCompactProjection) {
    guard !projection.sessionId.isEmpty, projection.captureEpoch > 0,
      !retiredProjectionSessions.contains(projection.sessionId)
    else { return }
    if let document = latestTranscriptProjection {
      guard document.sessionId == projection.sessionId,
        document.captureEpoch == 0 || document.captureEpoch == projection.captureEpoch
      else { return }
    }
    if let current = compactProjection {
      guard current.sessionId == projection.sessionId,
        current.captureEpoch == projection.captureEpoch,
        projection.sequence > current.sequence
      else { return }
    } else {
      guard projection.sequence == 1 else { return }
    }
    if terminal || endedProjectionSessions.contains(projection.sessionId) {
      // Only the current terminal's capture can update review evidence. An
      // epoch-free lifecycle needs an already bound compact capture; it cannot
      // admit a new one. These snapshots never reopen recording or delivery.
      guard let document = latestTranscriptProjection, document.terminal,
        document.sessionId == projection.sessionId,
        compactProjection != nil || document.captureEpoch == projection.captureEpoch
      else { return }
    } else {
      guard recording || transcribing else { return }
    }
    compactProjection = projection
    noteAutoCollapseActivity()
    onTranscriptPresentationChanged?()
  }

  func applyTranscriptProjection(_ projection: CsTranscriptProjectionEvent) {
    // Retired projections may still carry undelivered words, but cannot paint
    // or finalize the newer capture. Retry the identity-addressed receiver only.
    let foreignComposerTerminal =
      projection.terminal && projection.lifecycleTerminal
      && acceptsCaptureTerminal?(projection.sessionId) == false
    if retiredProjectionSessions.contains(projection.sessionId)
      || foreignComposerTerminal
    {
      defer { onTranscriptPresentationChanged?() }
      if projection.terminal && projection.lifecycleTerminal {
        if projection.delivery == .composerPending {
          admitComposerDelivery(projection, affectsCurrentCapture: false)
        }
        if endedProjectionSessions.insert(projection.sessionId).inserted {
          draftCapture.completed(sessionID: projection.sessionId)
          onCaptureEnded?(projection.sessionId)
        }
      }
      return
    }
    // A live formatted presentation answers a Raw revision of a capture that
    // is still recording. After that capture's lifecycle ended, a late one
    // cannot repaint the reviewed document, its versions or its delivery.
    if projection.reducerAction == "derived_projection", !projection.terminal,
      endedProjectionSessions.contains(projection.sessionId)
    {
      return
    }
    if let accepted = projectionOrder[projection.sessionId] {
      guard projection.sequence > accepted.sequence,
        projection.reducerRevision >= accepted.revision,
        projection.captureEpoch >= accepted.epoch
      else {
        // Re-observing the same authenticated terminal may retry a handover
        // the receiver refused. Only its existing admission receipt consumes
        // delivery; this must not repaint or release capture again.
        if projection.sequence == accepted.sequence,
          projection.reducerRevision == accepted.revision,
          projection.captureEpoch == accepted.epoch,
          projection.terminal, projection.lifecycleTerminal,
          projection.delivery == .composerPending,
          endedProjectionSessions.contains(projection.sessionId)
        {
          admitComposerDelivery(projection, affectsCurrentCapture: false)
        }
        return
      }
    }
    projectionOrder[projection.sessionId] = (
      projection.sequence, projection.reducerRevision, projection.captureEpoch
    )
    // Replayed lifecycle cannot repaint or release capture twice. A later
    // addressed offer can still retry an unacknowledged composer handover.
    let lifecycleTerminal = projection.terminal && projection.lifecycleTerminal
    if lifecycleTerminal && endedProjectionSessions.contains(projection.sessionId) {
      if projection.delivery == .composerPending {
        admitComposerDelivery(projection, affectsCurrentCapture: false)
      }
      return
    }
    if lifecycleTerminal { endedProjectionSessions.insert(projection.sessionId) }
    defer {
      // Runs after capture flags settle, so a terminal arms the idle interval.
      noteAutoCollapseActivity()
      onTranscriptPresentationChanged?()
    }
    // A late revision of the take behind a reopened archive updates that take
    // only; any other projection takes the canvas back.
    let keepsArchive =
      archivedTranscript != nil && !lifecycleTerminal
      && latestTranscriptProjection?.sessionId == projection.sessionId
    if !keepsArchive { leaveArchivedTranscript() }
    defer {
      if keepsArchive {
        chromeBehindArchive = projectedChrome
        paintArchivedChrome()
      }
    }
    let priorProjection = latestTranscriptProjection
    let isNewSession = priorProjection?.sessionId != projection.sessionId
    let draftWasDirty = isProjectedDraftDirty
    // A text snapshot can arrive before its compact snapshot. Keep same-capture
    // evidence through seals and terminals, but never carry foreign capture paint.
    if let paint = compactProjection,
      paint.sessionId != projection.sessionId
        || (projection.captureEpoch > 0 && paint.captureEpoch != projection.captureEpoch)
    {
      if paint.sessionId != projection.sessionId {
        retiredProjectionSessions.insert(paint.sessionId)
      }
      compactProjection = nil
    }
    let documentReceipt: CsManualDocumentRevisionReceipt?
    if let receipt = projection.documentRevisionReceipt {
      let matchesCapture: Bool
      if let epoch = receipt.captureEpoch {
        matchesCapture =
          epoch > 0 && epoch == projection.captureEpoch
          && receipt.captureReceiptId?.isEmpty == false
      } else {
        matchesCapture = !projection.acousticReceipts.isEmpty
      }
      documentReceipt =
        receipt.sessionId == projection.sessionId
          && receipt.sourceRevision < UInt64.max
          && receipt.sourceRevision + 1 == receipt.revision
          && receipt.revision == projection.reducerRevision
          && receipt.renderedText.utf8.elementsEqual(projection.renderedText.utf8)
          && !receipt.receiptId.isEmpty && matchesCapture
        ? receipt : nil
    } else {
      documentReceipt = nil
    }
    let revisionReceipt: String?
    if projection.documentRevisionReceipt != nil {
      revisionReceipt = documentReceipt?.provenance == .userEdit ? documentReceipt?.receiptId : nil
    } else {
      revisionReceipt = projection.acousticReceipts
        .compactMap(\.manualEditReceipt)
        .first(where: { $0.hasPrefix("user-edit-") })
    }
    let formatterReceipt =
      projection.reducerAction == "derived_projection"
        && projection.label.hasPrefix("formatter-") ? projection.label : nil
    let completesPendingRevision =
      revisionCommitPending
      && (projection.reducerAction == "apply_manual_edit"
        || projection.reducerAction == "apply_direct_document_revision")
      && projection.terminal
      && projection.sessionId == pendingRevisionSessionId
      && projection.reducerRevision > (pendingRevisionSource ?? UInt64.max)
      && (projection.documentRevisionReceipt == nil
        || projection.documentRevisionReceipt?.sourceRevision == pendingRevisionSource)
      && revisionReceipt != nil
    // Navigation mints a receipt revision; a formatted target then presents
    // its accepted result over it. Only the last of the two ends the wait.
    let completesPendingNavigation: Bool
    if let pending = pendingNavigation, projection.terminal,
      projection.sessionId == pending.sessionId,
      projection.reducerRevision > pending.sourceRevision
    {
      completesPendingNavigation =
        pending.expectsPresentation
        ? projection.reducerAction == "derived_projection"
        : (projection.reducerAction == "apply_manual_edit"
          || projection.reducerAction == "apply_direct_document_revision")
          && documentReceipt?.provenance == .navigation
          && documentReceipt?.sourceRevision == pending.sourceRevision
    } else {
      completesPendingNavigation = false
    }
    let completesPendingFormatter =
      formatterCommitPending
      && projection.reducerAction == "derived_projection"
      && projection.terminal
      && projection.sessionId == pendingRevisionSessionId
      // Accepting a format mints its own receipt, so the derived projection
      // stands on a revision after the one the request named.
      && pendingRevisionSource.map { projection.reducerRevision > $0 } == true
      && formatterReceipt != nil
    // A successful acoustic terminal has its own callback. Agent auto-send
    // below uses lifecycle completion and nonempty text, not this seal signal.
    let signalsFirstSuccessfulTerminal =
      !terminal && projection.terminal && projection.phase == OverlayMode.formatted.rawValue
    // Initialize before the first event can obtain a receiver receipt or retain
    // refused bytes. The first observed projection may already end this session.
    if isNewSession {
      documentVersions = nil
      documentVersionsSessionId = nil
      documentVersionsReadGeneration &+= 1
      pendingNavigation = nil
      if let priorProjection {
        // An unannounced different session cannot inherit the outgoing
        // capture's completion. Its own lifecycle must prove it ended.
        finalized = false
        retiredProjectionSessions.insert(priorProjection.sessionId)
        retainSupersededTake(priorProjection, draftWasDirty: draftWasDirty)
      }
      deliveredText = ""
      deliveredTextSessionId = nil
      qualityCapturedProvenance = nil
      userRevisionProvenance = nil
      revisionCommitPending = false
      formatterCommitPending = false
      pendingRevisionSessionId = nil
      pendingRevisionSource = nil
      pendingRevisionDraft = nil
      revisionCommitError = nil
      formatterError = nil
      revisionFocusCommitTask?.cancel()
      revisionFocusCommitTask = nil
    }

    // The reducer emits two different terminals. `apply_manual_edit` is a
    // presentation revision — a Light+ mint or a formatter receipt — and it can
    // legitimately arrive BEFORE the controller publishes `session_ended`.
    // Treating it as the lifecycle terminal released the capture and consumed
    // the delivery slot early, so the real delivery event then failed its own
    // dedup check and the take was never handed to the composer. Only the
    // lifecycle line ends the capture.
    // Typed, not parsed: the producer states whether this is the line that ends
    // the session or a revision of its final document.
    let isLifecycleTerminal = projection.terminal && projection.lifecycleTerminal
    if isLifecycleTerminal {
      // Deliver BEFORE releasing capture. `abortRecordingSession` fires the
      // app-level stopped callback, which clears the composer's thread latch —
      // the receiver needs that latch to know which conversation owns the take.
      // Typed destination from the producer; the human-facing `label` is never
      // consulted, because a delivery protocol that reads a display string is
      // one copy-edit away from silently routing a take nowhere.
      if projection.delivery == .composerPending {
        admitComposerDelivery(projection)
      }
      draftCapture.completed(sessionID: projection.sessionId)
      onCaptureEnded?(projection.sessionId)
      // Release capture before flipping `finalized`; abort uses the previous
      // value to decide whether the app-level stopped callback is still owed.
      abortRecordingSession()
    }
    if latestTranscriptProjection != projection { latestTranscriptProjection = projection }
    if projection.reducerAction == "light_plus_tick_deadline" {
      showFooterNotice(projection.label)
    }
    // Mirror this accepted projection; a successor or a later document verdict
    // cannot inherit a notice belonging to its predecessor.
    publish(
      \.coverageRefusalNotice,
      projection.terminal && projection.phase == OverlayMode.coverageRefused.rawValue
        ? coverageRefusalCopy.notice : nil)
    if !projection.terminal, !finalized {
      markTranscriptActivity()
    }
    publish(\.transcriptMode, projection.mode)
    if mode != (OverlayMode(rawValue: projection.phase) ?? mode) {
      mode = OverlayMode(rawValue: projection.phase) ?? mode
    }
    publish(\.revision, projection.reducerRevision)
    publish(\.canPaste, projection.canPaste)
    publish(\.canInsert, projection.canInsert)
    publish(\.canCopy, projection.canCopy)
    publish(\.canRetranscribe, projection.canRetranscribe)
    publish(\.canFormat, projection.canFormat)
    publish(\.canSendToAgent, projection.canSendToAgent)
    if terminal != projection.terminal { terminal = projection.terminal }
    if projection.terminal { refreshRetranscriptionAvailability() }
    // A document observation cannot consume a stopped callback or reopen capture.
    if isLifecycleTerminal { publish(\.finalized, true) }

    userRevisionProvenance = revisionReceipt
    if completesPendingRevision {
      revisionCommitPending = false
      pendingRevisionSessionId = nil
      pendingRevisionSource = nil
      revisionCommitError = nil
      if let pendingRevisionDraft,
        revisionDraft.utf8.elementsEqual(pendingRevisionDraft.utf8)
      {
        revisionDraft = formattedText
      }
      pendingRevisionDraft = nil
    } else if completesPendingNavigation {
      pendingNavigation = nil
      revisionCommitError = nil
      if !draftWasDirty { revisionDraft = formattedText }
    } else if completesPendingFormatter {
      formatterCommitPending = false
      pendingRevisionSessionId = nil
      pendingRevisionSource = nil
      pendingRevisionDraft = nil
      formatterError = nil
      if !draftWasDirty { revisionDraft = formattedText }
      showFooterNotice(String(localized: "formatted"))
    } else if !draftWasDirty || isNewSession {
      revisionDraft = formattedText
    }

    if projection.terminal {
      // Every terminal document projection may carry a new step or a moved
      // cursor (a format answers with a derived projection at the same
      // revision), so the read follows each one; only the newest lands.
      if projection.reducerAction == "apply_manual_edit"
        || projection.reducerAction == "apply_direct_document_revision"
        || projection.reducerAction == "derived_projection" || isLifecycleTerminal
      {
        loadDocumentVersions()
      }
      if deliveredTextSessionId != projection.sessionId {
        deliveredText = projection.renderedText
        deliveredTextSessionId = projection.sessionId
      }
      if isLifecycleTerminal {
        agentFinalTranscriptAppeared =
          !projection.renderedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if projection.delivery == .copiedToClipboard {
          showFooterNotice(String(localized: "copied"))
        }
        // An Agent take that ended without voice is archived on purpose:
        // the opted-in auto-send never sends it. An explicit send still can.
        if projection.delivery == .endedWithoutVoice {
          agentAutoSendCancelled = true
        }
      }
      if signalsFirstSuccessfulTerminal {
        onSuccessfulDictation?()
      }
      if projection.phase == OverlayMode.noSpeech.rawValue {
        noSpeechNotice = pendingNoSpeechMessage ?? OverlayState.defaultNoSpeechNotice
      }
      restartAutoHideCountdown()
      if revisionReceipt != nil {
        captureQualityIfEdited(action: "revision")
      }
    }
    observeRetranscriptionProjection(projection)
  }

  /// Offer one terminal document to the composer and record only what the
  /// receiver actually accepted.
  ///
  /// Every early return is a case where no delivery may be claimed:
  ///
  /// - an empty document is nothing to deliver, so it claims neither success
  ///   nor failure;
  /// - a duplicate lifecycle terminal for a session already handed over must
  ///   not insert a second copy;
  /// - a missing callback means no receiver is wired at all — the text stays
  ///   retained and visible rather than being reported as delivered.
  private func admitComposerDelivery(
    _ projection: CsTranscriptProjectionEvent, affectsCurrentCapture: Bool = true
  ) {
    guard !admittedComposerSessions.contains(projection.sessionId) else { return }
    // This take was routed to the composer, so the overlay's own deadline must
    // never submit it — not on the happy path, and least of all on the path
    // where the handover failed. Auto-sending words the composer never received
    // would be the loudest possible version of the bug this cut closes.
    if affectsCurrentCapture { agentAutoSendCancelled = true }
    // The terminal projection keeps reducer truth clean and carries the
    // controller-rendered delivery envelope separately for this one sink.
    let text = projection.deliveryText ?? projection.renderedText
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    if let destination = draftCapture.destination(for: projection.sessionId) {
      let parts = ConversationDraft.split(conversationDraft(for: destination))
      let appended = parts.text.isEmpty ? text : "\n" + text
      let linked = draftGroupIndex(for: destination).map { conversationDraftGroups[$0].members }
      let audience = draftCapture.audience(for: projection.sessionId)
      guard linked.map({ $0.isSubset(of: audience) }) ?? true else {
        // Someone joined after these words were spoken. They stay private to
        // the destination; the changed prose starts a fresh shared epoch.
        setConversationDraft(
          ConversationDraft.compose(text: parts.text + appended, attachments: parts.attachments),
          for: destination)
        admittedComposerSessions.insert(projection.sessionId)
        retainedComposerDocuments.removeAll { $0.id == projection.sessionId }
        return
      }
      applyConversationProseEdit(
        OverlayComposerProseEdit(
          before: parts.text, after: parts.text + appended,
          replacements: [
            OverlayComposerTextReplacement(
              range: NSRange(location: parts.text.utf16.count, length: 0), replacement: appended)
          ]),
        for: destination)
      admittedComposerSessions.insert(projection.sessionId)
      retainedComposerDocuments.removeAll { $0.id == projection.sessionId }
      return
    }
    if draftCapture.awaitingStart {
      pendingDraftProjections[projection.sessionId] = projection
      return
    }
    guard let onComposerTranscript else {
      retainComposerDelivery(
        text, sessionID: projection.sessionId,
        notice: String(localized: "no composer receiver"),
        showsNotice: affectsCurrentCapture)
      return
    }
    switch onComposerTranscript(text, projection.sessionId) {
    case .admitted, .parked:
      // The receiver holds the bytes. Only now is this session's delivery slot
      // consumed: the text is in a draft the user can edit and send explicitly.
      admittedComposerSessions.insert(projection.sessionId)
      retainedComposerDocuments.removeAll { $0.id == projection.sessionId }
    case .retained(let refused):
      if receiverOwnsRecovery?() == true {
        retainedComposerDocuments.removeAll { $0.id == projection.sessionId }
        if affectsCurrentCapture {
          showFooterNotice(String(localized: "kept in composer recovery"))
        }
        return
      }
      retainComposerDelivery(
        refused, sessionID: projection.sessionId,
        notice: String(localized: "kept for recovery"),
        showsNotice: affectsCurrentCapture)
    case .empty:
      break
    }
  }

  /// Keep a refused delivery accessible. This is not an error state for the
  /// transcript — the words are exactly the bytes the reducer committed, and
  /// what failed is the handover. It says nothing about a seal: a document
  /// reaches this path under `coverage_refused` too, where the ledger
  /// explicitly refused coverage, so claiming these bytes are sealed would
  /// mint the one receipt this whole route exists to avoid faking.
  ///
  /// The notice persists. A handover that came back is standing state, not an
  /// event: a chip that fades after 2.6 s leaves a user with words on screen,
  /// no destination, and nothing saying so. `resetTranscript` clears it when
  /// the next capture starts.
  private func retainComposerDelivery(
    _ text: String, sessionID: String, notice: String, showsNotice: Bool = true
  ) {
    if !retainedComposerDocuments.contains(where: { $0.id == sessionID }) {
      retainedComposerDocuments.append((id: sessionID, text: text))
    }
    if showsNotice {
      errorMessage = nil
      showFooterNotice(notice, persists: true)
    }
  }

  func formatTranscript(at level: FormattingPolicyOption) {
    relayFormatIntent(level: level)
  }

  private func relayFormatIntent(level: FormattingPolicyOption? = nil) {
    if archivedTranscript != nil {
      formatArchivedTranscript(level: level)
      return
    }
    // A quality refusal (coverage, delivery) is a diagnostic over an owned
    // terminal document, not a reason to hide Format: the producer stays the
    // authority throne and the corridor still enforces it. `canFormat` already
    // encodes terminal text presence, so an error phase without a document
    // still refuses here.
    guard mode == .formatted || mode == .coverageRefused || mode == .error, terminal, canFormat,
      !isRevisionDraftDirty, !documentOperationPending
    else { return }
    guard let projection = latestTranscriptProjection, let engine else {
      formatterError = String(localized: "Transcript formatter authority is unavailable")
      showFooterNotice(String(localized: "format unavailable"))
      return
    }
    formatterCommitPending = true
    formatterError = nil
    pendingRevisionSessionId = projection.sessionId
    pendingRevisionSource = projection.reducerRevision
    pendingRevisionDraft = revisionDraft
    revisionRequestGeneration &+= 1
    let requestGeneration = revisionRequestGeneration
    cancelAutoHide()
    showFooterNotice(String(localized: "formatting…"), persists: true)
    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let receipt = try await engine.commitFormatterRevision(
          sessionId: projection.sessionId,
          sourceRevision: projection.reducerRevision,
          level: level
        )
        // The reducer may already have painted and cleared pending. A
        // durable-write refusal still belongs to this session's accepted operation.
        guard revisionRequestGeneration == requestGeneration,
          latestTranscriptProjection?.sessionId == projection.sessionId,
          receipt.sessionId == projection.sessionId,
          receipt.sourceRevision == projection.reducerRevision
        else { return }
        noteArchiveRefusal(receipt.archiveRefusal)
        guard revisionRequestGeneration == requestGeneration, formatterCommitPending,
          pendingRevisionSessionId == projection.sessionId,
          pendingRevisionSource == projection.reducerRevision,
          latestTranscriptProjection?.sessionId == projection.sessionId
        else { return }
        guard receipt.sessionId == projection.sessionId,
          receipt.sourceRevision == projection.reducerRevision,
          receipt.revision > receipt.sourceRevision,
          !receipt.renderedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          receipt.provenanceReceipt.hasPrefix("formatter-")
        else {
          formatterCommitPending = false
          pendingRevisionSessionId = nil
          pendingRevisionSource = nil
          pendingRevisionDraft = nil
          formatterError = String(localized: "Formatter revision receipt was inconsistent")
          showFooterNotice(String(localized: "format failed"))
          restartAutoHideCountdown()
          return
        }
        // Projection can arrive before acknowledgement. It is still the only
        // path that may repaint `formattedText` or the local editor draft.
      } catch {
        guard revisionRequestGeneration == requestGeneration, formatterCommitPending,
          pendingRevisionSessionId == projection.sessionId,
          pendingRevisionSource == projection.reducerRevision,
          latestTranscriptProjection?.sessionId == projection.sessionId
        else { return }
        formatterCommitPending = false
        pendingRevisionSessionId = nil
        pendingRevisionSource = nil
        pendingRevisionDraft = nil
        formatterError = String(
          localized: "Couldn't format transcript: \(error.userFacingMessage)",
          comment: "The placeholder is the engine's own failure text")
        showFooterNotice(String(localized: "format failed"))
        restartAutoHideCountdown()
      }
    }
  }

  /// Versions, Undo and Redo for the transcript on the canvas: an archive's
  /// own revision chain while it owns the canvas, otherwise the projected
  /// take's linear history as Rust last returned it for this exact revision.
  var transcriptVersions: OverlayTranscriptVersionsPresentation {
    let blockedReason: String? =
      documentOperationPending
      ? OverlayTranscriptVersionsPresentation.pendingReason
      : isRevisionDraftDirty ? OverlayTranscriptVersionsPresentation.dirtyReason : nil
    if let archivedTranscript {
      return .make(
        versions: archivedTranscript.versions, cursor: archivedTranscript.cursor,
        blockedReason: blockedReason)
    }
    guard terminal, let projection = latestTranscriptProjection,
      let versions = documentVersions, documentVersionsSessionId == projection.sessionId,
      versions.sourceRevision == projection.reducerRevision
    else { return .empty }
    return .make(versions: versions.versions, cursor: versions.cursor, blockedReason: blockedReason)
  }

  /// Any accepted-operation request still waiting for its answer. A second
  /// one would race the CAS, so every entry point refuses it.
  var documentOperationPending: Bool {
    revisionCommitPending || formatterCommitPending || archiveActionPending
      || pendingNavigation != nil || retranscribePending
  }

  /// Opening the versions control re-reads Rust's history for the canvas.
  func refreshTranscriptVersions() {
    guard archivedTranscript == nil else { return }
    loadDocumentVersions()
  }

  func undoDocumentVersion() {
    guard let step = transcriptVersions.undoStep else {
      showFooterNotice(transcriptVersions.undoTitle)
      return
    }
    selectDocumentVersion(step)
  }

  func redoDocumentVersion() {
    guard let step = transcriptVersions.redoStep else {
      showFooterNotice(transcriptVersions.redoTitle)
      return
    }
    selectDocumentVersion(step)
  }

  /// Undo, Redo and the versions picker all land here: ask Rust to move the
  /// cursor to `step`. Only the projection that answers repaints the canvas.
  func selectDocumentVersion(_ step: UInt64) {
    let versions = transcriptVersions
    guard versions.selectableSteps.contains(step),
      let target = versions.options.first(where: { $0.step == step })
    else { return }
    if archivedTranscript != nil {
      navigateArchivedVersion(step)
      return
    }
    guard terminal, let projection = latestTranscriptProjection,
      let source = documentVersions?.sourceRevision, let engine
    else { return }
    var expectsPresentation = false
    if case .formatted = target.source {
      expectsPresentation = true
    }
    let pending = OverlayPendingNavigation(
      sessionId: projection.sessionId, sourceRevision: source,
      expectsPresentation: expectsPresentation)
    pendingNavigation = pending
    revisionCommitError = nil
    cancelAutoHide()
    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let receipt = try await engine.navigateDocumentVersion(
          sessionId: pending.sessionId, sourceRevision: pending.sourceRevision, step: step)
        guard self.latestTranscriptProjection?.sessionId == pending.sessionId,
          receipt.sessionId == pending.sessionId,
          receipt.sourceRevision == pending.sourceRevision
        else { return }
        self.noteArchiveRefusal(receipt.archiveRefusal)
        guard self.pendingNavigation == pending else { return }
        guard receipt.sessionId == pending.sessionId,
          receipt.sourceRevision == pending.sourceRevision,
          receipt.revision > receipt.sourceRevision
        else {
          self.pendingNavigation = nil
          self.revisionCommitError = String(
            localized: "overlay.versions.error.receipt",
            defaultValue: "The transcript version change was not confirmed.",
            comment: "Undo/Redo/version pick answered with a receipt for another document")
          self.loadDocumentVersions()
          return
        }
        // Only the matching reducer projection repaints and ends the wait.
      } catch {
        guard self.pendingNavigation == pending else { return }
        self.pendingNavigation = nil
        self.revisionCommitError = String(
          localized: "overlay.versions.error.navigate",
          defaultValue: "Couldn't change the transcript version: \(error.userFacingMessage)",
          comment: "Undo/Redo/version pick failed; the placeholder is the engine's own text")
        self.loadDocumentVersions()
      }
      self.restartAutoHideCountdown()
    }
  }

  /// Read the projected take's linear history from Rust. A reply for another
  /// session, or overtaken by a newer read, never lands.
  /// An operation the live take accepted but its archived transcript did
  /// not save. The live versions still work; reopening the take from history
  /// will not show the ones after this point, and the user is told so.
  func noteArchiveRefusal(_ refusal: CsArchiveRefusal?) {
    guard let refusal else { return }
    revisionCommitError = Self.archiveRefusalSentence(refusal)
  }

  /// Rust sends only the code; the sentence is the overlay's.
  static func archiveRefusalSentence(_ refusal: CsArchiveRefusal) -> String {
    switch refusal {
    case .archiveUnreadable:
      return String(
        localized:
          "Versions of this take are no longer saved to history: the archived transcript could not be read.",
        comment:
          "Shown with the versions control after the live history stopped mirroring to the archive")
    case .archiveChangedOutside:
      return String(
        localized:
          "Versions of this take are no longer saved to history: the archived transcript changed outside this take.",
        comment:
          "Shown with the versions control after the live history stopped mirroring to the archive")
    case .archiveHasForeignHistory:
      return String(
        localized:
          "Versions of this take are no longer saved to history: the archived transcript already had a history this take did not write.",
        comment:
          "Shown with the versions control after the live history stopped mirroring to the archive")
    case .stepNotAdmitted:
      return String(
        localized:
          "Versions of this take are no longer saved to history: the archive refused to record a version.",
        comment:
          "Shown with the versions control after the live history stopped mirroring to the archive")
    case .versionNotArchived:
      return String(
        localized:
          "Versions of this take are no longer saved to history: the selected version has no archived copy.",
        comment:
          "Shown with the versions control after the live history stopped mirroring to the archive")
    case .versionNotSelected:
      return String(
        localized:
          "Versions of this take are no longer saved to history: the archive refused to select this version.",
        comment:
          "Shown with the versions control after the live history stopped mirroring to the archive")
    case .mirrorFailed:
      return String(
        localized: "Versions of this take are no longer saved to history.",
        comment:
          "Shown with the versions control after the live history stopped mirroring to the archive")
    }
  }

  func loadDocumentVersions() {
    guard terminal, let projection = latestTranscriptProjection, let engine else { return }
    let sessionId = projection.sessionId
    documentVersionsReadGeneration &+= 1
    let generation = documentVersionsReadGeneration
    Task { @MainActor [weak self] in
      do {
        let versions = try await engine.documentVersions(sessionId: sessionId)
        guard let self, self.documentVersionsReadGeneration == generation,
          self.latestTranscriptProjection?.sessionId == sessionId
        else { return }
        self.documentVersions = versions
        self.documentVersionsSessionId = sessionId
        self.noteArchiveRefusal(versions.archiveRefusal)
      } catch {
        guard let self, self.documentVersionsReadGeneration == generation,
          self.latestTranscriptProjection?.sessionId == sessionId
        else { return }
        self.revisionCommitError = String(
          localized: "Couldn't read transcript history: \(error.userFacingMessage)",
          comment: "The placeholder is the engine's own failure text")
      }
    }
  }

  func applySessionFinalised() {
    guard !finalized else { return }
    markTranscriptActivity()
    // Lifecycle-only evidence that formatting is running. Presentation remains
    // whatever the latest reducer projection says.
    isFinalPass = true
    transcribing = false
  }

  /// `on_no_speech` — the engine adjudicated the session with no usable speech.
  /// Fires BEFORE the terminal `on_recording_stopped`, so we only record the
  /// user-facing reason here. If it arrives after an empty terminal outcome,
  /// upgrade the notice in place.
  func applyNoSpeech(reason: String) {
    let message = OverlayState.noSpeechMessage(for: reason)
    pendingNoSpeechMessage = message
    noSpeechNotice = message
  }

  /// Core sends a code; the sentence is written here. Two namespaces name a
  /// take that ended empty for a reason other than silence:
  /// `no_recognizer:<code>` — nothing listened, and `<code>` is the reason of
  /// the recording-start receipt (`core/asr_session/mod.rs`);
  /// `layer1_lane_lost:<detail>` — a recognizer was armed and then lost
  /// (`core/asr_session/recorder.rs`). A code this build does not know still
  /// says that no recognizer ran. Every other reason is genuine silence.
  static func noSpeechMessage(for reason: String) -> String {
    if reason == "all_speech_rejected_by_quality_gate" {
      return String(localized: "Speech too quiet or short — adjust the mic and try again")
    }
    if let code = noSpeechCode(reason, namespace: "no_recognizer:") {
      switch code {
      case "live_key_missing":
        return String(
          localized:
            "Cloud mode has no live transcription key. Add it in Settings › Providers › Cloud transcription.",
          comment: "Overlay notice: a Cloud mode recording had no live transcription key")
      case "live_endpoint_missing":
        return String(
          localized:
            "Cloud mode has no live transcription address. Set it in Settings › Providers › Cloud transcription.",
          comment: "Overlay notice: a Cloud mode recording had no live transcription address")
      case "live_connection_invalid", "cloud_transport_invalid", "cloud_provider_invalid":
        return String(
          localized:
            "The live transcription address cannot be used. Check it in Settings › Providers › Cloud transcription.",
          comment: "Overlay notice: the configured live transcription address was refused")
      case "consent_required", "consent_missing", "consent_denied":
        return String(
          localized:
            "Cloud mode needs your consent to send audio. Grant it in Settings › Dictation.",
          comment: "Overlay notice: a Cloud mode recording had no audio consent")
      default:
        return String(
          localized:
            "Nothing was listening to this recording — no recognizer is turned on. Check Settings › Dictation.",
          comment: "Overlay notice: a recording ran with no speech recognizer armed")
      }
    }
    if let detail = noSpeechCode(reason, namespace: "layer1_lane_lost:") {
      switch detail {
      case "auth":
        return String(
          localized:
            "Cloud transcription rejected the sign-in. Sign in again or check the key in Settings › Providers › Cloud transcription.",
          comment: "Overlay notice: the live transcription service refused the account or key")
      case "unsupported":
        return String(
          localized:
            "This address does not support live transcription. Change it in Settings › Providers › Cloud transcription.",
          comment: "Overlay notice: the live transcription address has no live protocol")
      default:
        return String(
          localized: "The transcription connection closed before the recording ended.",
          comment: "Overlay notice: the live transcription connection was lost mid-recording")
      }
    }
    return defaultNoSpeechNotice
  }

  /// The code after `namespace`, or nil when `reason` is not in it.
  private static func noSpeechCode(_ reason: String, namespace: String) -> String? {
    reason.hasPrefix(namespace) ? String(reason.dropFirst(namespace.count)) : nil
  }

  /// Move the outgoing take into the single retention owner.
  ///
  /// The counterexample this exists to refuse: edited take A -> capture B
  /// retains A -> B ends clean or empty -> capture C. The old one-slot store
  /// replaced A's draft with `nil` at C's boundary, so an edit no user decision
  /// had ever consumed was gone. Nothing here evicts unsaved work; a capture
  /// boundary is not a user decision.
  ///
  /// `prior` is the outgoing take's own projection. A capture with no observed
  /// projection never reaches here, so nothing is retained under a minted
  /// identity — and, just as importantly, nothing is dropped either: an earlier
  /// unacknowledged take is not this boundary's to discard.
  private func retainSupersededTake(
    _ prior: CsTranscriptProjectionEvent, draftWasDirty: Bool
  ) {
    let unsavedDraft = draftWasDirty ? revisionDraft : nil
    guard unsavedDraft != nil || !prior.renderedText.isEmpty else { return }
    let take = OverlaySupersededTake(
      sessionId: prior.sessionId,
      renderedText: prior.renderedText,
      reducerRevision: prior.reducerRevision,
      unsavedDraft: unsavedDraft
    )
    if !take.hasUnsavedEdits {
      // Clean documents are genuinely capped at one. Unsaved edits are never
      // evicted to make room for this, and are never capped here at all.
      supersededTakes.removeAll { !$0.hasUnsavedEdits }
    }
    supersededTakes.append(take)
    if take.hasUnsavedEdits {
      // Tell the user at the moment the edit is set aside, and how many are now
      // waiting. This is disclosure, not a capacity mechanism.
      showFooterNotice(supersededRecoveryNotice)
    }
  }

  /// The retained take an explicit recovery or discard acts on. Oldest first,
  /// so a queue of unacknowledged edits is walked in the order it was created.
  var pendingSupersededTake: OverlaySupersededTake? { supersededTakes.first }
  var hasRecoverableSupersededWork: Bool { !supersededTakes.isEmpty }
  var unacknowledgedSupersededEditCount: Int {
    supersededTakes.filter(\.hasUnsavedEdits).count
  }
  /// Human-readable retention state. It reports how many decisions are waiting;
  /// it does not cap them. See `supersededTakes` for the disclosed boundary.
  /// One plural key, so the count agreement is the catalog's business and no
  /// branch here can disagree with the translation.
  var supersededRecoveryNotice: String {
    let edits = unacknowledgedSupersededEditCount
    guard edits > 0 else { return String(localized: "previous take retained") }
    return String(
      localized: "\(edits) unsaved edits to recover",
      comment: "The placeholder is how many retained edits are waiting")
  }

  /// The single write the recovery action performs, and its honest outcome.
  ///
  /// Tests can refuse the write without touching the real clipboard. Production
  /// acknowledges success only after Rust has tagged the copy and fenced restore.
  @ObservationIgnored var recoveryClipboardWriter: @MainActor (String) async -> Bool = { text in
    do {
      try await UserTextClipboard.copy(text, preservingWhitespace: true)
      return true
    } catch {
      return false
    }
  }
  @ObservationIgnored private var recoveryCopyPending = false
  /// The in-flight recovery write, so the intent route's caller (and tests)
  /// can await the bridge acknowledgement the UI will follow.
  @ObservationIgnored private(set) var recoveryCopyTask: Task<Void, Never>?

  /// Set when a recovery write failed. The retained item is still present, so
  /// this is a "try again", never a loss report. Cleared by the next successful
  /// recovery or by an explicit discard.
  private(set) var recoveryFailure: String?

  /// Hand one retained take back to the user.
  ///
  /// Recovery is deliberately NOT a reducer path. It commits nothing, mints no
  /// session, forges no seal, submits nothing, and takes no focus: the bytes
  /// leave through `recoveryClipboardWriter`. The current canvas is untouched,
  /// so a pending capture keeps its empty screen while the previous words reach
  /// the clipboard — the retained take is never painted as current speech.
  ///
  /// The item is consumed ONLY on a confirmed write. Dropping it on an
  /// unchecked return value would destroy the only copy of an unsaved edit at
  /// the exact moment the copy did not happen — the silent loss this owner
  /// exists to prevent, reintroduced one line lower.
  @discardableResult
  func recoverSupersededTake() -> Task<Void, Never>? {
    guard !recoveryCopyPending, let take = supersededTakes.first else { return nil }
    if reopenRetainedArchiveWork(take) { return nil }
    recoveryCopyPending = true
    let copy = Task { @MainActor in
      defer { recoveryCopyPending = false }
      let copied = await recoveryClipboardWriter(take.recoverableText)
      // A discard or capture boundary may change the queue while Rust writes.
      // Consume only the exact retained work that was actually copied.
      guard
        let index = supersededTakes.firstIndex(where: {
          $0 == take && $0.recoverableText.utf8.elementsEqual(take.recoverableText.utf8)
        })
      else { return }
      guard copied else {
        recoveryFailure =
          take.hasUnsavedEdits
          ? String(localized: "Couldn't copy the unsaved edit — it is still retained, try again")
          : String(localized: "Couldn't copy the previous take — it is still retained, try again")
        showFooterNotice(String(localized: "recover failed — kept"), persists: true)
        if terminal, !isEditingTranscript { restartAutoHideCountdown() }
        return
      }
      recoveryFailure = nil
      supersededTakes.remove(at: index)
      showFooterNotice(
        take.hasUnsavedEdits
          ? String(localized: "unsaved edit copied")
          : String(localized: "previous take copied"))
      // Interacting with recovery must not close a terminal take under the user.
      if terminal, !isEditingTranscript { restartAutoHideCountdown() }
    }
    recoveryCopyTask = copy
    return copy
  }

  /// The only path that drops retained work. No capture boundary, late event or
  /// watchdog may reach it; the user acknowledges the loss explicitly.
  func discardSupersededTake() {
    guard !supersededTakes.isEmpty else { return }
    let take = supersededTakes.removeFirst()
    recoveryFailure = nil
    showFooterNotice(
      take.hasUnsavedEdits
        ? String(localized: "unsaved edit discarded")
        : String(localized: "previous take discarded"))
    if terminal, !isEditingTranscript { restartAutoHideCountdown() }
  }

  /// One capture boundary.
  ///
  /// Called only from the lifecycle admission the controller already owns
  /// (`preparing` / `started` while nothing is recording). It is deliberately
  /// NOT driven by a Bus row: `docs/TRANSCRIPT_BUS.md` forbids treating
  /// `session_started` as permission to mutate product state, so the overlay
  /// fences on the controller's own callback instead.
  ///
  /// The pending capture gets an empty canvas and no inherited action
  /// capabilities. The superseded take keeps its document and its draft
  /// readable, and its session is retired: a late projection for it can still
  /// finish its addressed delivery, but it can no longer repaint, finalize or
  /// auto-hide the successor.
  private func admitNewCapture() {
    // A new take owns the canvas. Accepted archive revisions are already
    // durable in that archive's chain; an unsaved archive edit moves into the
    // superseded-work owner under the archive's own identity, and any history
    // read still in flight can no longer land.
    invalidateHistoryOpens()
    leaveArchivedTranscript()
    if let compactProjection {
      retiredProjectionSessions.insert(compactProjection.sessionId)
    }
    compactProjection = nil
    // Read the draft's dirtiness against the OUTGOING document, before any
    // field below moves. Computed after the reset it would compare against an
    // empty projection and misclassify a clean draft as unsaved work.
    let draftWasDirty = isRevisionDraftDirty
    captureGeneration &+= 1
    pinReleaseArmed = false
    captureDidStart = false
    currentTakeAudioAvailable = false
    // A scheduled focus-exit commit belongs to the take being superseded.
    // Letting it fire across the boundary would send an FFI revision for a
    // closed session while a new capture is live, so the bytes are preserved
    // for recovery rather than committed behind the user's back.
    revisionFocusCommitTask?.cancel()
    revisionFocusCommitTask = nil
    // Retire and retain in one step, while the outgoing projection is still
    // readable: the identity is passed in rather than re-read, so no later
    // reordering of this method can silently turn retention into a no-op.
    if let prior = latestTranscriptProjection {
      retiredProjectionSessions.insert(prior.sessionId)
      retainSupersededTake(prior, draftWasDirty: draftWasDirty)
    }
    latestTranscriptProjection = nil
    revisionDraft = ""
    documentVersions = nil
    documentVersionsSessionId = nil
    documentVersionsReadGeneration &+= 1
    pendingNavigation = nil
    // Retained chrome is evidence about the previous take, not this one.
    transcriptMode = "dictation"
    mode = .listening
    terminal = false
    revision = 0
    canPaste = false
    canInsert = false
    canCopy = false
    canRetranscribe = false
    canFormat = false
    canSendToAgent = false
    // The canvas is no longer editable, so AppKit will resign it; recording the
    // presentation truth here keeps the caret and the auto-hide hold honest.
    // `endTranscriptEdit` is idempotent, so the later resign cannot double-fire
    // a commit for a draft this boundary already moved to recovery.
    isEditingTranscript = false
    revisionCommitPending = false
    formatterCommitPending = false
    revisionCommitError = nil
    formatterError = nil
    pendingRevisionSessionId = nil
    pendingRevisionSource = nil
    pendingRevisionDraft = nil
    userRevisionProvenance = nil
    followDictationCapturePresentation()
    onTranscriptPresentationChanged?()
  }

  /// A new ordinary capture shows its own canvas in the preferred take-start
  /// form. A take the composer owns starts where its microphone was pressed:
  /// the conversation and its composer stay on screen. The preferred form
  /// used to apply anyway and folded an expanded Agents canvas to the strip
  /// (Maciej, 2026-10-23, take 0250cc19: "zamyka mi widok agenta").
  private func applyTakeStartPresentation() {
    guard !draftCapture.hasRequest else { return }
    selectDictationSurfaceIfNeeded()
    applyPreferredExpansion(forTake: true)
  }

  /// A new ordinary capture shows its own canvas. The controller's roster
  /// resolves a channel snapshot that still describes the preceding capture.
  private func selectDictationSurfaceIfNeeded() {
    guard !draftCapture.hasRequest else { return }
    if isVerticalIntercom || (!hasOpenChannel && indicatorMode != .assistive) {
      if windowContentSurface != .transcription || selectedConversationID != nil
        || showsAgentMonitor
      {
        selectConversation(nil)
        showsAgentMonitor = false
      }
    }
  }

  private func followDictationCapturePresentation() {
    guard !draftCapture.hasRequest else { return }
    selectDictationSurfaceIfNeeded()
    guard let engine else { return }
    let generation = captureGeneration
    let focusRevision = conversationFocusRevision
    Task { @MainActor [weak self] in
      let roster = await engine.channelRosterSnapshot()
      guard let self, captureGeneration == generation,
        conversationFocusRevision == focusRevision, recording, !finalized
      else { return }
      applyChannelRoster(roster)
      guard !roster.contains(where: \.open), indicatorMode != .assistive,
        windowContentSurface != .transcription
      else { return }
      selectConversation(nil)
    }
  }

  private func resetTranscript() {
    deliveredText = ""
    pendingNoSpeechMessage = nil
    retranscribeTicket = nil
    noSpeechNotice = OverlayState.defaultNoSpeechNotice
    coverageRefusalNotice = nil
    // A persisting chip belongs to the take that raised it. Nothing else
    // cleared one, so a retained-delivery or deferred-insert notice used to
    // ride into the next capture and describe the wrong take. Clearing the
    // NOTICE is not clearing the WORK: `retainedComposerDocuments` and
    // `supersededTakes` are keyed by their own session identities and are
    // deliberately untouched here.
    toastTask?.cancel()
    toastTask = nil
    toast = nil
    presentationStatus = nil
    errorDiagnosticDetail = nil
    errorLifecycleDetail = String(localized: "No transcript was delivered.")
    finalized = false
    agentFinalTranscriptAppeared = false
    agentAutoSendCancelled = false
    agentDeliveryStarted = false
    transcribing = false
    isFinalPass = false
    // A hidden panel may not emit a pointer-exit event. Never carry a paused
    // hover latch into the next recording session.
    isPointerHovering = false
    cancelAutoHide()
  }

  private func markTranscriptActivity() {
    cancelWarmupWatchdog()
    warmingUp = false
    audioReady = true
  }

  /// `on_audio_level` — capture RMS per audio block. Only feeds the meter
  /// during controller-owned live dictation or channel capture. Dictation
  /// finalisation cannot suppress another subscriber's still-open microphone.
  func applyAudioLevel(
    _ rms: Float, now: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) {
    guard audioCaptureActive else { return }
    levelMeter.push(rms: rms, speechActive: vadActive, now: now)
    if !hasMeasuredAudioLevel, levelMeter.gain != nil { hasMeasuredAudioLevel = true }
  }

  func applyVad(_ active: Bool) {
    // Drop late VAD toggles after finalize: the waveform is gone in Idle and a
    // stray `vadActive` flip is just another needless invalidation.
    guard !finalized else { return }
    publish(\.vadActive, active)
    if active {
      cancelWarmupWatchdog()
      publish(\.warmingUp, false)
      publish(\.audioReady, true)
    }
  }

  func showToast(_ message: String) {
    toast = message
    toastTask?.cancel()
    toastTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 2_600_000_000)
      guard !Task.isCancelled else { return }
      self?.toast = nil
    }
  }

  // MARK: Preview / mock helpers (no engine required)

  /// Seeded view model for #Preview in the listening state.
  static func previewListening() -> OverlayState {
    let s = OverlayState()
    s.presentationMode = .expanded
    s.applyTranscriptProjection(
      previewProjection(
        "add a rate limiter to the login route and write a test for it",
        phase: .listening,
        terminal: false
      )
    )
    s.vadActive = true
    return s
  }

  /// Seeded view model for #Preview: a live take with a refused Whisper
  /// alternative painted beside the canvas as read-only evidence.
  static func previewListeningWithEvidence() -> OverlayState {
    let s = previewListening()
    s.compactProjection = CsCompactProjection(
      sessionId: "preview", captureEpoch: 1, sequence: 1, text: "write a test for it",
      degraded: false,
      evidence: [
        CsUnanchoredEvidence(
          sampleStart: 16_000, sampleEnd: 48_000, text: "add a rate limit to the log-in route",
          reason: "exclusive_tail_awaiting_whole_span")
      ])
    return s
  }

  /// Seeded view model for #Preview in the post-capture transcribing phase.
  static func previewTranscribing() -> OverlayState {
    let s = OverlayState()
    s.presentationMode = .expanded
    s.applyTranscriptProjection(
      previewProjection(
        "add a rate limiter to the login route and write a test for it",
        phase: .finalizing,
        terminal: false
      )
    )
    s.audioReady = true
    return s
  }

  /// Seeded view model for #Preview in the no-speech outcome (session ended
  /// without any usable text).
  static func previewNoSpeech() -> OverlayState {
    let s = OverlayState()
    s.presentationMode = .expanded
    s.applyTranscriptProjection(previewProjection("", phase: .noSpeech, terminal: true))
    s.noSpeechNotice = OverlayState.defaultNoSpeechNotice
    return s
  }

  /// Seeded view model for #Preview in the finalized state.
  static func previewFormatted() -> OverlayState {
    let s = OverlayState()
    s.presentationMode = .expanded
    s.applyTranscriptProjection(
      previewProjection(
        "Add a rate limiter to the login route and write a test that covers the throttle window. Keep the existing error shape.",
        phase: .formatted,
        terminal: true
      )
    )
    return s
  }

  /// Seeded view model for the terminal error phase.
  static func previewError() -> OverlayState {
    let s = OverlayState()
    s.presentationMode = .expanded
    s.applyTranscriptProjection(
      previewProjection("", phase: .error, terminal: true)
    )
    s.errorMessage = "The transcription engine could not finish this take."
    return s
  }

  private static func previewProjection(
    _ renderedText: String,
    phase: OverlayMode,
    terminal: Bool
  ) -> CsTranscriptProjectionEvent {
    let isFormatted = phase == .formatted
    return CsTranscriptProjectionEvent(
      schema: "preview", sequence: 1, emittedAt: "preview", sessionId: "preview", mode: "dictation",
      reducerRevision: 1, reducerAction: "preview_fixture",
      occurrenceSessionId: "preview",
      captureEpoch: 0, sampleStart: 0, sampleEnd: 0, documentIndex: 0, label: renderedText,
      renderedText: renderedText, deliveryText: nil, phase: phase.rawValue, canPaste: isFormatted,
      canInsert: isFormatted,
      canCopy: !renderedText.isEmpty, canRetranscribe: phase == .noSpeech || isFormatted,
      canFormat: isFormatted,
      canSendToAgent: isFormatted,
      terminal: terminal, lifecycleTerminal: terminal, delivery: .unattempted, acousticReceipts: [],
      sealCoverage: nil, consultationPresentations: [], uncertainSpans: [])
  }
}

/// Adapter for the redesign hotkey/controller path. This is the product path:
/// one `RecordingController`, one event stream, one Swift overlay surface.
@MainActor
final class ControllerDictationEngine: DictationEngine {
  private let hotkeys = CodescribeHotkeys()
  private let config = CodescribeConfig()

  func setListener(_ listener: CsTranscriptionListener) {
    hotkeys.setListener(listener: listener)
  }
  func startRecording(assistive: Bool, language: CsLanguage?) async throws {
    if assistive {
      try await hotkeys.startAssistiveRecording()
    } else {
      try await hotkeys.startRecording()
    }
  }
  func startsInAssistiveMode() -> Bool { config.trayToggles().startAssistive }
  func stopRecording() async throws -> String {
    try await hotkeys.stopRecording()
    return ""
  }
  func commitUserRevision(
    sessionId: String, sourceRevision: UInt64, renderedText: String
  ) async throws -> CsUserRevisionResult {
    try await hotkeys.commitUserRevision(
      sessionId: sessionId,
      sourceRevision: sourceRevision,
      renderedText: renderedText
    )
  }
  func commitFormatterRevision(
    sessionId: String, sourceRevision: UInt64, level: FormattingPolicyOption?
  ) async throws -> CsUserRevisionResult {
    try await hotkeys.commitFormatterRevisionAtLevel(
      sessionId: sessionId,
      sourceRevision: sourceRevision,
      level: level?.rawValue
    )
  }
  func documentVersions(sessionId: String) async throws -> CsDocumentVersions {
    try await hotkeys.documentVersions(sessionId: sessionId)
  }
  func navigateDocumentVersion(
    sessionId: String, sourceRevision: UInt64, step: UInt64
  ) async throws -> CsUserRevisionResult {
    try await hotkeys.navigateDocumentVersion(
      sessionId: sessionId, sourceRevision: sourceRevision, step: step)
  }
  func isRecording() async -> Bool {
    await hotkeys.isRecording()
  }
  func initModel() async throws {}
  func isModelLoaded() -> Bool { true }
  func cloudRetranscribeConfigured() -> Bool { config.cloudFileRetranscriptionAvailable() }
  func currentOverlayPolicy() -> OverlayPolicySnapshot? {
    let toggles = config.trayToggles()
    // A stored Max runs Smart at the core's automatic boundary; the overlay
    // names the level that runs. Max itself is a one-take Format choice.
    guard
      let formatLevel = FormattingPolicyOption(rawValue: toggles.formattingLevel)?.automaticLevel
    else {
      return nil
    }
    return OverlayPolicySnapshot(autoFormatLevel: formatLevel)
  }
  func overlayExpandedByDefault() -> Bool {
    config.overlayExpandedByDefault()
  }
  func setOverlayExpandedByDefault(_ enabled: Bool) -> Bool {
    config.setOverlayExpandedByDefault(enabled: enabled)
  }
  func overlayKeepVisibleBetweenTakes() -> Bool {
    config.overlayKeepVisibleBetweenTakes()
  }
  func setOverlayKeepVisibleBetweenTakes(_ enabled: Bool) -> Bool {
    config.setOverlayKeepVisibleBetweenTakes(enabled: enabled)
  }
  func overlayAutoFoldSeconds() -> UInt32 {
    config.overlayAutoFoldSeconds()
  }
  func setOverlayAutoFoldSeconds(_ seconds: UInt32) -> Bool {
    config.setOverlayAutoFoldSeconds(seconds: seconds)
  }
  func pasteText(text: String) async throws -> CsPasteResult {
    try await hotkeys.pasteText(text: text)
  }
  func deferText(text: String) async throws -> CsPasteResult {
    try await hotkeys.deferText(text: text)
  }
  func copyTaggedTranscript(text: String) async throws {
    try await UserTextClipboard.copy(text)
  }
  func pasteTargetAppName() async -> String? {
    await hotkeys.pasteTargetAppName()
  }
  func sendAssistiveTranscript(text: String) async throws -> Bool {
    try await hotkeys.sendAssistiveTranscript(text: text)
  }
  func sendArchivedTranscript(text: String) async throws -> Bool {
    try await hotkeys.sendArchivedTranscript(text: text)
  }
  func lastSessionAudioPath() -> String? {
    hotkeys.lastSessionAudioPath()
  }
  func sessionAudioPath(sessionId: String) -> String? {
    hotkeys.sessionAudioPath(sessionId: sessionId)
  }
  func wordAudioClip(
    sessionId: String, captureEpoch: UInt64, sampleStart: UInt64, sampleEnd: UInt64,
    padMs: UInt32
  ) throws -> String {
    try hotkeys.wordAudioClip(
      sessionId: sessionId, captureEpoch: captureEpoch, sampleStart: sampleStart,
      sampleEnd: sampleEnd, padMs: padMs)
  }
  func teachSpan(variant: String, canonical: String, kind: String) throws
    -> CsQualityCommitResult
  {
    try qualityTeachSpan(variant: variant, canonical: canonical, kind: kind)
  }
  func commitRetranscribeRevision(
    sessionId: String, sourceRevision: UInt64, renderedText: String
  ) async throws -> CsUserRevisionResult {
    try await hotkeys.commitRetranscribeRevision(
      sessionId: sessionId, sourceRevision: sourceRevision, renderedText: renderedText)
  }
  func transcribeFile(path: String) async throws -> CsTranscription {
    try await hotkeys.transcribeFile(path: path)
  }
  func formatArchivedTranscript(
    archivePath: String, sourceRevision: UInt64, level: FormattingPolicyOption?
  ) async throws -> CsArchivedFormat {
    try await hotkeys.formatArchivedTranscript(
      archivePath: archivePath, sourceRevision: sourceRevision, level: level?.rawValue)
  }
  func commitArchivedRevision(
    archivePath: String, sourceRevision: UInt64, renderedText: String,
    kind: CsArchiveRevisionKind, detail: String?
  ) async throws -> CsArchivedDocument {
    try await Task.detached {
      try CodescribeThreads().commitHistoryRevision(
        path: archivePath, sourceRevision: sourceRevision, renderedText: renderedText,
        kind: kind, detail: detail)
    }.value
  }
  func navigateArchivedVersion(
    archivePath: String, sourceRevision: UInt64, step: UInt64
  ) async throws -> CsArchivedDocument {
    try await Task.detached {
      try CodescribeThreads().navigateHistoryRevision(
        path: archivePath, sourceRevision: sourceRevision, step: step)
    }.value
  }
  func transcribeTake(sessionId: String, path: String) async throws -> CsTranscription {
    try await hotkeys.transcribeTake(sessionId: sessionId, path: path)
  }
  func channelRosterSnapshot() async -> [CsChannelRosterState] {
    await hotkeys.channelRosterSnapshot()
  }
  func toggleAgentChannel(digit: UInt8) async throws {
    try await hotkeys.toggleAgentChannel(digit: digit)
  }
  func archiveAgent(request: CsAgentArchiveRequest) async throws -> String {
    try await hotkeys.archiveAgentChannel(request: request)
  }
}

/// Presentation chrome a projection paints. Kept aside while an archive owns
/// the canvas, so leaving it returns the projected take exactly as it was.
struct OverlayProjectedChrome: Equatable {
  let mode: OverlayMode
  let terminal: Bool
  let canPaste: Bool
  let canInsert: Bool
  let canCopy: Bool
  let canRetranscribe: Bool
  let canFormat: Bool
  let canSendToAgent: Bool
  let coverageRefusalNotice: String?
}

// MARK: - Transcript reopened from history

/// How the canvas answered one history open request.
enum OverlayArchiveOpenOutcome: Equatable {
  case opened
  case refused(String)
  /// A newer request, a dismissed list, a close or a new take took over.
  case superseded
}

extension OverlayState {
  /// Why history cannot take the canvas now. Opening never cancels, stops or
  /// replaces a live capture, and never strands an unsaved edit.
  var archiveOpenRefusal: String? {
    let captureInFlight =
      recording || warmingUp || transcribing
      || (archivedTranscript == nil && !terminal
        && (mode == .listening || mode == .finalizing)
        && (dictationClockOpen || latestTranscriptProjection != nil))
    if captureInFlight {
      return String(
        localized: "Finish the current take before opening a saved transcript.",
        comment: "History is disabled while a take is being recorded or finished")
    }
    if documentOperationPending {
      return String(
        localized: "Wait for the current change to finish before opening a saved transcript.",
        comment: "History is disabled while a revision, format or retranscription runs")
    }
    if isRevisionDraftDirty {
      return String(
        localized: "Commit or discard your edit before opening a saved transcript.",
        comment: "History is disabled while the canvas holds an unsaved edit")
    }
    return nil
  }

  /// Footer line naming where the canvas text came from and, once the
  /// archive has accepted revisions, which version is shown.
  var archivedTranscriptOrigin: String? {
    guard let archivedTranscript else { return nil }
    let date = archivedTranscript.recordedAt.formatted(date: .abbreviated, time: .shortened)
    guard archivedTranscript.revision > 0 else {
      return String(
        localized: "From history · \(date)",
        comment: "Footer under a transcript reopened from history; the placeholder is its date")
    }
    let version = Int(clamping: archivedTranscript.revision)
    return String(
      localized: "From history · \(date) · version \(version)",
      comment:
        "Footer under a revised transcript reopened from history; the placeholders are its date and the version shown"
    )
  }

  /// Retranscription is bound to the archive's own audio. Without it, say so.
  var retranscribeUnavailableReason: String? {
    guard let archivedTranscript, archivedTranscript.audioPath == nil else { return nil }
    return String(
      localized: "The audio for this saved transcript is no longer available.",
      comment: "Transcribe again is impossible: the archived take has no audio file")
  }

  /// Issue the ticket one history open request must present to land.
  func admitHistoryOpen() -> UInt64 {
    historyOpenAdmission &+= 1
    return historyOpenAdmission
  }

  /// Every history open still in flight becomes stale: the list was
  /// dismissed, the overlay closed or a new take took the canvas.
  func invalidateHistoryOpens() {
    historyOpenAdmission &+= 1
  }

  /// Put an archived take on the canvas under its admission ticket. A stale
  /// ticket is superseded silently; a refusal names its reason in the footer.
  func openArchivedTranscript(
    _ archived: OverlayArchivedTranscript, admission: UInt64
  ) -> OverlayArchiveOpenOutcome {
    guard admission == historyOpenAdmission else { return .superseded }
    if let reason = archiveOpenRefusal {
      showFooterNotice(reason)
      return .refused(reason)
    }
    revisionFocusCommitTask?.cancel()
    revisionFocusCommitTask = nil
    if archivedTranscript == nil { chromeBehindArchive = projectedChrome }
    archiveGeneration &+= 1
    archivedTranscript = archived
    archiveDraft = archived.text
    archiveGeneratedWork = nil
    archiveActionPending = false
    archiveActionError = nil
    isEditingTranscript = false
    // Taking the canvas for history is review: the take behind it is no
    // longer auto-sent to Agent, exactly as when the user starts an edit.
    agentAutoSendCancelled = true
    toastTask?.cancel()
    toast = nil
    paintArchivedChrome()
    cloudRetranscribeConfigured = engine?.cloudRetranscribeConfigured() ?? false
    selectConversation(nil)
    setPresentationMode(.expanded)
    restartAutoHideCountdown()
    onTranscriptPresentationChanged?()
    return .opened
  }

  /// Open with a fresh ticket (keyboard and programmatic paths).
  @discardableResult
  func openArchivedTranscript(_ archived: OverlayArchivedTranscript) -> Bool {
    openArchivedTranscript(archived, admission: admitHistoryOpen()) == .opened
  }

  /// Hand the canvas back to the projected take. Accepted revisions are
  /// already durable in the archive's chain; an unsaved archive edit moves to
  /// the superseded-work owner under the archive's identity, never into the
  /// projected take. Pending archive presentation is fenced off.
  func leaveArchivedTranscript() {
    guard let archived = archivedTranscript else { return }
    if isRevisionDraftDirty {
      retainArchivedWork(archived, unsavedDraft: archiveDraft, generated: archiveGeneratedWork)
    }
    archiveGeneration &+= 1
    archivedTranscript = nil
    archiveDraft = ""
    archiveGeneratedWork = nil
    archiveActionPending = false
    archiveActionError = nil
    isEditingTranscript = false
    if let chrome = chromeBehindArchive {
      mode = chrome.mode
      terminal = chrome.terminal
      canPaste = chrome.canPaste
      canInsert = chrome.canInsert
      canCopy = chrome.canCopy
      canRetranscribe = chrome.canRetranscribe
      canFormat = chrome.canFormat
      canSendToAgent = chrome.canSendToAgent
      coverageRefusalNotice = chrome.coverageRefusalNotice
    }
    chromeBehindArchive = nil
  }

  /// Retain archive text the chain did not accept, for explicit recovery or
  /// discard through the one superseded-work owner.
  fileprivate func retainArchivedWork(
    _ archived: OverlayArchivedTranscript, unsavedDraft: String,
    generated: OverlayArchiveGeneratedWork? = nil
  ) {
    guard !unsavedDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    let take = OverlaySupersededTake(
      archive: OverlaySupersededArchive(
        path: archived.path, recordedAt: archived.recordedAt, source: archived),
      renderedText: archived.text,
      revision: archived.revision,
      unsavedDraft: unsavedDraft,
      generated: generated)
    guard !supersededTakes.contains(take) else { return }
    supersededTakes.append(take)
    showFooterNotice(supersededRecoveryNotice)
  }

  /// Whether recovering the oldest retained work reopens it on its own
  /// archive instead of copying it to the clipboard.
  var supersededRecoveryReopensArchive: Bool {
    pendingSupersededTake?.archive?.source != nil && engine != nil && archiveOpenRefusal == nil
  }

  /// Label for the recovery action, naming what it will actually do.
  var supersededRecoveryActionLabel: String {
    supersededRecoveryReopensArchive
      ? String(
        localized: "Reopen unsaved work on its transcript",
        comment: "Recovery puts retained work back on the saved transcript it was written for")
      : OverlayIntent.recoverSuperseded.accessibilityLabel
  }

  /// Put retained archive work back on that archive's canvas, as the same
  /// unsaved draft with the same provenance, so it can be committed against
  /// the revision it was written for (Rust refuses a stale one) or discarded.
  /// Returns false, changing nothing, when the canvas cannot take it now.
  fileprivate func reopenRetainedArchiveWork(_ take: OverlaySupersededTake) -> Bool {
    guard supersededRecoveryReopensArchive, let source = take.archive?.source,
      openArchivedTranscript(source)
    else { return false }
    archiveDraft = take.recoverableText
    archiveGeneratedWork = take.generated
    recoveryFailure = nil
    supersededTakes.removeAll { $0 == take }
    cancelAutoHide()
    showFooterNotice(
      String(
        localized: "unsaved work reopened",
        comment: "Footer after retained work was put back on its saved transcript"))
    return true
  }

  fileprivate var projectedChrome: OverlayProjectedChrome {
    OverlayProjectedChrome(
      mode: mode, terminal: terminal, canPaste: canPaste, canInsert: canInsert,
      canCopy: canCopy, canRetranscribe: canRetranscribe, canFormat: canFormat,
      canSendToAgent: canSendToAgent, coverageRefusalNotice: coverageRefusalNotice)
  }

  /// A finished document with the archive's own capabilities. Insert is
  /// offered because the Rust paste route still verifies the target; Send to
  /// Agent because the Rust send resolves its own route and destination.
  fileprivate func paintArchivedChrome() {
    guard let archivedTranscript else { return }
    mode = .formatted
    terminal = true
    canPaste = true
    canInsert = true
    canCopy = true
    canRetranscribe = archivedTranscript.audioPath != nil
    canFormat = engine != nil
    canSendToAgent = engine != nil
    coverageRefusalNotice = nil
  }

  /// Paint a document Rust returned for an archive. Only the canvas still
  /// showing that same archive moves, only forward, and never over an edit
  /// the user is typing.
  @discardableResult
  fileprivate func acceptArchivedDocument(_ document: CsArchivedDocument) -> Bool {
    guard var archived = archivedTranscript, !isRevisionDraftDirty, archived.accept(document)
    else { return false }
    archivedTranscript = archived
    archiveDraft = archived.text
    return true
  }

  /// Commit the archive edit as a new revision of that archive. The draft
  /// stays on the canvas, dirty and recoverable, until Rust accepts it.
  fileprivate func commitArchivedDraft() {
    guard let source = archivedTranscript, !documentOperationPending else { return }
    let proposed = archiveDraft
    guard !proposed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      archiveActionError = String(localized: "A transcript revision cannot be empty")
      return
    }
    guard let engine else {
      archiveActionError = String(localized: "Transcript revision authority is unavailable")
      return
    }
    // Unchanged bytes of an unaccepted retranscription are still that
    // retranscription; anything the user changed is their edit.
    let generated = archiveGeneratedWork.flatMap {
      $0.sourceRevision == source.revision && $0.text.utf8.elementsEqual(proposed.utf8) ? $0 : nil
    }
    archiveActionPending = true
    archiveActionError = nil
    archiveGeneration &+= 1
    let generation = archiveGeneration
    cancelAutoHide()
    Task { @MainActor [weak self] in
      let outcome: Result<CsArchivedDocument, Error>
      do {
        outcome = .success(
          try await engine.commitArchivedRevision(
            archivePath: source.path, sourceRevision: source.revision, renderedText: proposed,
            kind: generated == nil ? .userEdit : .retranscribe, detail: generated?.detail))
      } catch {
        outcome = .failure(error)
      }
      guard let self else { return }
      if case .success(let document) = outcome {
        // Accepted: a copy of this edit retained at a capture boundary is no
        // longer unsaved work.
        self.supersededTakes.removeAll {
          $0.archive?.path == source.path && $0.unsavedDraft == document.renderedText
        }
      }
      guard self.archiveGeneration == generation, self.archivedTranscript?.path == source.path
      else { return }
      self.archiveActionPending = false
      switch outcome {
      case .success(let document):
        // The draft is the accepted text, so it is clean before painting.
        self.archiveDraft = self.archivedTranscript?.text ?? proposed
        self.archiveGeneratedWork = nil
        self.acceptArchivedDocument(document)
        self.showFooterNotice(
          generated == nil
            ? String(
              localized: "Edit saved to this transcript. The original text is kept.",
              comment: "Footer after an edit of a transcript reopened from history was saved")
            : String(localized: "retranscribed"))
      case .failure(let error):
        // The draft stays dirty on the canvas: commit again or discard.
        self.archiveActionError = String(
          localized: "Couldn't save the edit to this transcript: \(error.userFacingMessage)",
          comment: "The placeholder is the engine's own failure text")
      }
      if !self.isEditingTranscript { self.restartAutoHideCountdown() }
    }
  }

  fileprivate func formatArchivedTranscript(level: FormattingPolicyOption?) {
    guard let source = archivedTranscript, !documentOperationPending, !isRevisionDraftDirty else {
      return
    }
    guard let engine else {
      archiveActionError = String(localized: "Transcript formatter authority is unavailable")
      showFooterNotice(String(localized: "format unavailable"))
      return
    }
    archiveActionPending = true
    archiveActionError = nil
    archiveGeneration &+= 1
    let generation = archiveGeneration
    cancelAutoHide()
    showFooterNotice(String(localized: "formatting…"), persists: true)
    Task { @MainActor [weak self] in
      let outcome: Result<CsArchivedFormat, Error>
      do {
        // Rust reads the source from this archive's chain at this revision
        // and commits an applied result there, whatever the canvas shows by
        // the time it returns.
        outcome = .success(
          try await engine.formatArchivedTranscript(
            archivePath: source.path, sourceRevision: source.revision, level: level))
      } catch {
        outcome = .failure(error)
      }
      guard let self else { return }
      guard self.archiveGeneration == generation, self.archivedTranscript?.path == source.path
      else {
        // Durable in A's chain already; repaint only if A is shown again.
        if case .success(let result) = outcome, let document = result.document {
          self.acceptArchivedDocument(document)
        }
        return
      }
      self.archiveActionPending = false
      self.restartAutoHideCountdown()
      switch outcome {
      case .success(let result) where result.outcome == .applied:
        guard let document = result.document, self.acceptArchivedDocument(document) else {
          self.archiveActionError = String(
            localized: "Formatting failed. The transcript is unchanged.",
            comment: "The formatting provider failed for a transcript reopened from history")
          self.showFooterNotice(String(localized: "format failed"))
          return
        }
        self.showFooterNotice(String(localized: "formatted"))
      case .success(let result) where result.outcome == .unchanged:
        self.showFooterNotice(
          String(
            localized: "Formatting made no changes.",
            comment: "The formatter returned the transcript unchanged"))
      case .success(let result) where result.outcome == .unavailable:
        self.archiveActionError = String(
          localized: "Formatting is not available for this level. The transcript is unchanged.",
          comment: "The formatter skipped the request, for example formatting is off")
        self.showFooterNotice(String(localized: "format failed"))
      case .success:
        self.archiveActionError = String(
          localized: "Formatting failed. The transcript is unchanged.",
          comment: "The formatting provider failed for a transcript reopened from history")
        self.showFooterNotice(String(localized: "format failed"))
      case .failure(let error):
        self.archiveActionError = String(
          localized: "Couldn't format transcript: \(error.userFacingMessage)",
          comment: "The placeholder is the engine's own failure text")
        self.showFooterNotice(String(localized: "format failed"))
      }
    }
  }

  /// Transcribe the archive's own paired audio again and commit the result
  /// as a revision of that archive. Never the last session, never the
  /// projected take: no audio means a stated refusal.
  fileprivate func retranscribeArchivedTranscript(pass: OverlayRetranscribePass) {
    guard let source = archivedTranscript, !documentOperationPending, !isRevisionDraftDirty else {
      return
    }
    guard let engine else {
      presentActionFailure(
        String(localized: "Retranscription needs the recording engine"),
        notice: String(localized: "retranscribe unavailable"))
      return
    }
    guard let audioPath = source.audioPath else {
      archiveActionError = retranscribeUnavailableReason
      showFooterNotice(String(localized: "take audio unavailable"))
      return
    }
    guard pass != .cloud || cloudRetranscribeConfigured else {
      archiveActionError = String(
        localized:
          "Cloud transcription is not set up. Use the local pass or configure it in Settings.",
        comment: "Cloud retranscription requested without a configured cloud provider")
      showFooterNotice(String(localized: "retranscribe unavailable"))
      return
    }
    let passDetail = "pass=\(pass.rawValue)"
    let passEngine =
      pass == .cloud
      ? String(localized: "cloud", comment: "Retranscribe pass: the cloud engine")
      : String(localized: "local Whisper HQ", comment: "Retranscribe pass: the local engine")
    archiveActionPending = true
    archiveActionError = nil
    archiveGeneration &+= 1
    let generation = archiveGeneration
    cancelAutoHide()
    showFooterNotice(
      String(
        localized: "retranscribing · \(passEngine)",
        comment: "The placeholder is the name of the engine running the pass"),
      persists: true)
    Task { @MainActor [weak self] in
      let transcribed: Result<String, Error>
      do {
        let result = try await engine.transcribeFile(path: "\(pass.pathPrefix)\(audioPath)")
        transcribed = .success(result.text.trimmingCharacters(in: .whitespacesAndNewlines))
      } catch {
        transcribed = .failure(error)
      }
      // The new words belong to archive A whatever the canvas shows now, so
      // they are committed to A's chain against the revision they replace.
      var committed: Result<CsArchivedDocument, Error>?
      // Equal words are still one accepted attempt: a new version, never
      // skipped by comparing text.
      if case .success(let text) = transcribed, !text.isEmpty {
        do {
          committed = .success(
            try await engine.commitArchivedRevision(
              archivePath: source.path, sourceRevision: source.revision, renderedText: text,
              kind: .retranscribe, detail: passDetail))
        } catch {
          committed = .failure(error)
        }
      }
      guard let self else { return }
      let current =
        self.archiveGeneration == generation && self.archivedTranscript?.path == source.path
      guard current else {
        switch (transcribed, committed) {
        case (_, .success(let document)?):
          self.acceptArchivedDocument(document)
        case (.success(let text), .failure?):
          // Not accepted and A is no longer on the canvas: keep the words
          // with what produced them.
          self.retainArchivedWork(
            source, unsavedDraft: text,
            generated: OverlayArchiveGeneratedWork(
              text: text, sourceRevision: source.revision, detail: passDetail))
        default:
          break
        }
        return
      }
      self.archiveActionPending = false
      self.restartAutoHideCountdown()
      switch (transcribed, committed) {
      case (.failure(let error), _):
        self.archiveActionError =
          String(localized: "Couldn't transcribe this take again")
          + "\n\(error.userFacingMessage)"
        self.showFooterNotice(String(localized: "Retranscription failed"))
      case (.success(let text), nil) where text.isEmpty:
        self.archiveActionError = String(
          localized: "The \(passEngine) pass returned no text",
          comment: "The placeholder is the name of the engine that ran the pass")
        self.showFooterNotice(String(localized: "retranscribe returned no text"))
      case (.success, nil):
        self.showFooterNotice(String(localized: "retranscribed"))
      case (_, .success(let document)?):
        self.acceptArchivedDocument(document)
        self.showFooterNotice(String(localized: "retranscribed"))
      case (.success(let text), .failure(let error)?):
        // Not accepted: the new words stay on the canvas as an unsaved draft
        // the user can commit again (still a retranscription) or discard.
        self.archiveDraft = text
        self.archiveGeneratedWork = OverlayArchiveGeneratedWork(
          text: text, sourceRevision: source.revision, detail: passDetail)
        self.archiveActionError = String(
          localized: "Couldn't save the new transcription: \(error.userFacingMessage)",
          comment: "The placeholder is the engine's own failure text")
        self.showFooterNotice(String(localized: "Retranscription failed"))
      }
    }
  }

  /// Undo, Redo or a version pick on the archive that owns the canvas: Rust
  /// selects accepted version `step` of its revision chain with one
  /// navigation receipt. The bytes come from the chain, never from Swift.
  private func navigateArchivedVersion(_ step: UInt64) {
    guard let source = archivedTranscript, !documentOperationPending, !isRevisionDraftDirty else {
      return
    }
    guard let engine else {
      presentActionFailure(
        String(localized: "Undo needs the recording engine"),
        notice: String(localized: "undo unavailable"))
      return
    }
    archiveActionPending = true
    archiveActionError = nil
    archiveGeneration &+= 1
    let generation = archiveGeneration
    cancelAutoHide()
    Task { @MainActor [weak self] in
      let outcome: Result<CsArchivedDocument, Error>
      do {
        outcome = .success(
          try await engine.navigateArchivedVersion(
            archivePath: source.path, sourceRevision: source.revision, step: step))
      } catch {
        outcome = .failure(error)
      }
      guard let self else { return }
      guard self.archiveGeneration == generation, self.archivedTranscript?.path == source.path
      else {
        if case .success(let document) = outcome { self.acceptArchivedDocument(document) }
        return
      }
      self.archiveActionPending = false
      self.restartAutoHideCountdown()
      switch outcome {
      case .success(let document):
        self.acceptArchivedDocument(document)
      case .failure(let error):
        self.archiveActionError = String(
          localized: "overlay.versions.error.navigate",
          defaultValue: "Couldn't change the transcript version: \(error.userFacingMessage)",
          comment: "Undo/Redo/version pick failed; the placeholder is the engine's own text")
        self.showFooterNotice(String(localized: "undo failed — kept"))
      }
    }
  }

  /// The same explicit Send to Agent as a fresh take, carrying the archive's
  /// accepted text to the chat the user currently has selected. It never
  /// fires on open, never replays the archive's original delivery and never
  /// touches the projected take's delivery latch.
  fileprivate func sendArchivedTranscriptToAgent() -> Task<Void, Never>? {
    guard let source = archivedTranscript, canSendToAgent, !isRevisionDraftDirty,
      !documentOperationPending, let engine,
      !source.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    archiveActionPending = true
    archiveActionError = nil
    archiveGeneration &+= 1
    let generation = archiveGeneration
    let text = source.text
    cancelAutoHide()
    return Task { @MainActor [weak self] in
      let outcome: Result<Bool, Error>
      do {
        // Never `sendAssistiveTranscript`: that consumes the live take's
        // pending context, which belongs to whatever take is live now.
        outcome = .success(try await engine.sendArchivedTranscript(text: text))
      } catch {
        outcome = .failure(error)
      }
      guard let self, self.archiveGeneration == generation,
        self.archivedTranscript?.path == source.path
      else { return }
      self.archiveActionPending = false
      switch outcome {
      case .success(true):
        self.onSendToAgent?(text)
        self.onClose?()
      case .success(false):
        self.showToast(String(localized: "Agent delivery is no longer available"))
        self.restartAutoHideCountdown()
      case .failure:
        self.showToast(String(localized: "Couldn't send to Agent"))
        self.restartAutoHideCountdown()
      }
    }
  }
}

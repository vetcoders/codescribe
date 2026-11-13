import AppKit
import Combine
import SwiftUI

// Owns the tray's state + action routing. The view is dumb: it observes this.
//
// Runtime reads (recording state, agent readiness, quick-toggle values, latest
// transcript) go through the `TrayEngine` seam. Navigation (open chat / settings)
// is emitted as `TrayIntent` through `onIntent`, which App.swift binds
// to real window opens. Other app-level actions stay as injected closures.
@MainActor
final class TrayViewModel: ObservableObject {
  // Runtime status (drives the pill + dictation row).
  @Published var isRecording: Bool
  @Published var isStartingDictation: Bool = false
  @Published var agentAvailable: Bool = true

  // Quick config toggles (reflected on disk via the engine).
  @Published var showDockIcon: Bool = true
  @Published var overlayEnabled: Bool = true
  @Published var pasteMode: CsPasteMode = .safe
  @Published var autoFormatLevel: FormattingPolicyOption = .correction
  @Published var notesModeEnabled: Bool = false
  @Published var startInAssistive: Bool = false
  @Published var holdBadgeOption: HoldBadgeOption = .twelve

  // Disclosure state for nested groups. Default ALL collapsed — the tray
  // grew into a wall of toggles; open only what the user asks for.
  // (Historical: Notes started expanded for the static mock; that made every
  // cold open feel non-collapsed / "rozrośnięte".)
  @Published var notesExpanded: Bool = false
  @Published var diagnosticsExpanded: Bool = false
  @Published var historyExpanded: Bool = false
  @Published var quickSettingsExpanded: Bool = false

  // Transient result banner for the Notes actions ("Save selection" / "Save
  // last transcript"). Rendered inside the still-open popover so the user gets
  // an unmissable, permission-free confirmation even when the OS notification
  // path is silent (accessory app / not-yet-granted). Auto-clears.
  @Published private(set) var noteStatus: TrayActionStatus?
  private var noteStatusClearTask: Task<Void, Never>?

  // Transient "Copied" confirmation for the copy actions (history item / last
  // transcript). Same permission-free banner pattern as `noteStatus`, kept
  // separate so copy feedback shows next to the copy actions rather than in the
  // Notes group. Auto-clears.
  @Published private(set) var copyStatus: TrayActionStatus?
  private var copyStatusClearTask: Task<Void, Never>?

  // The 5 most recent transcripts, loaded when the History group is expanded
  // (cached so re-renders don't re-hit disk).
  @Published private(set) var historyItems: [TrayTranscript] = []

  private let engine: TrayEngine?
  /// Shared invalidation edges from `AppModel` (nil in tests and previews).
  private let configurationInvalidation: ConfigurationInvalidation?
  private var configurationInvalidationSink: AnyCancellable?

  // Navigation intents — bound by App.swift to the actual window/scene opens.
  var onIntent: (TrayIntent) -> Void = { _ in }
  var onDictationStartRequested: () -> Void = {}
  /// Fired after the "Transcription Overlay" toggle is written, so the overlay's
  /// owner can close a panel that is already on screen.
  var onOverlayPreferenceChanged: () -> Void = {}

  // App-level actions — injected by App.swift. Defaults are best-effort / no-op
  // so the screen is fully interactive in isolation and in #Preview.
  var onHelp: () -> Void = {}
  var onAbout: () -> Void = {}
  var onQuit: () -> Void = { NSApplication.shared.terminate(nil) }

  var onSaveLastTranscript: () -> Void = {}
  var onSaveSelection: () -> Void = {}
  var onOpenNotesFolder: () -> Void = {}
  var onOpenTodayNote: () -> Void = {}

  var onOpenLogFolder: () -> Void = {}
  var onCopyDebugInfo: () -> Void = {}

  /// Shared with the overlay (`AppModel.readiness`); nil in previews.
  let readiness: TranscriptionReadinessStore?

  init(
    engine: TrayEngine? = nil,
    isRecording: Bool = false,
    configurationInvalidation: ConfigurationInvalidation? = nil,
    readiness: TranscriptionReadinessStore? = nil
  ) {
    self.engine = engine
    self.isRecording = isRecording
    self.configurationInvalidation = configurationInvalidation
    self.readiness = readiness
    // Quick Settings follows writes made in Settings by re-reading the same
    // persisted snapshot; recorder edges are not configuration.
    configurationInvalidationSink = configurationInvalidation?.edges(excluding: self)
      .sink { [weak self] edge in
        guard edge == .settingsWritten else { return }
        self?.refreshQuickSettings()
      }
  }

  // MARK: - Navigation intents

  func onShowAgent() { onIntent(.openChat) }
  func onOpenWidget() { onIntent(.openWidget) }

  /// The tray row's start/stop. Its result shows on the overlay, which the
  /// panel sits over, so the tray closes behind the action.
  func toggleDictationFromTray() {
    toggleDictation()
    onIntent(.closeTray)
  }

  /// A popover is a short-lived surface. Do not carry an expanded wall of
  /// history/settings into the operator's next tray visit.
  func collapseDisclosures() {
    notesExpanded = false
    diagnosticsExpanded = false
    historyExpanded = false
    quickSettingsExpanded = false
  }

  // MARK: - Transcription readiness

  /// The persistent tray row while takes cannot be transcribed. Nil when ready.
  var transcriptionNotice: TranscriptionReadinessNotice? {
    readiness?.blockedCode.map { TranscriptionReadinessNotice(code: $0) }
  }

  /// The row's action: Settings › Audio at the readiness section, the same
  /// destination as the overlay chip's calibration button. The view supplies
  /// the Settings window opener; the tray then steps aside for the window.
  func openTranscriptionRepair(presentSettings: () -> Void) {
    SettingsDeepLink.shared.present(.audio, anchor: .audioReadiness)
    presentSettings()
    onIntent(.closeTray)
  }

  // MARK: - Derived status (mock copy + palette)

  /// Olive "Idle" when stopped, terracotta "Recording" when live.
  var statusText: String {
    if isStartingDictation {
      return String(localized: "Starting", comment: "Tray status: a recording start is in flight")
    }
    return isRecording
      ? String(localized: "Recording", comment: "Tray status: a recording is live")
      : String(localized: "Idle", comment: "Tray status: ready, not recording")
  }

  /// Pull prompt-free runtime flags from the engine (call on appear).
  ///
  /// Also the operator's guaranteed un-stick gesture. `isStartingDictation` is
  /// written by the shared recording lifecycle (`onRecordingPreparing`), so a
  /// session that never broadcast a terminal event pinned the pill on "Starting"
  /// AND — because the same flag is this screen's re-entrancy lock — left the
  /// dictation row permanently dead. Reconciling it against the controller here
  /// means opening the tray always recovers. Guarded on `startsInFlight` so a
  /// genuine start still in flight keeps its lock.
  func refreshStatus() {
    readiness?.refresh()
    guard let engine else { return }
    refreshQuickSettings()
    Task { [weak self] in
      guard let self else { return }
      let live = await engine.isRecording()
      self.isRecording = live
      if !live, self.startsInFlight == 0 {
        self.isStartingDictation = false
      }
    }
  }

  /// Re-read only the persisted quick-setting projection. Never writes and
  /// never touches recording state, so an external edge cannot loop.
  func refreshQuickSettings() {
    guard let toggles = engine?.currentToggles() else { return }
    showDockIcon = toggles.showDockIcon
    overlayEnabled = toggles.overlayEnabled
    pasteMode = toggles.pasteMode
    autoFormatLevel = toggles.autoFormatLevel
    notesModeEnabled = toggles.notesMode
    startInAssistive = toggles.startInAssistive
    holdBadgeOption = toggles.holdBadgeOption
  }

  /// A quick-setting write reached the engine; open peers re-read the same
  /// persisted truth (a rejected write re-reads the unchanged value).
  private func publishSettingsWritten() {
    configurationInvalidation?.settingsWritten(by: self)
  }

  /// Count of tray-initiated starts still awaiting the controller. Only these
  /// own the `isStartingDictation` lock; a lifecycle-set flag with no local start
  /// behind it is reconcilable state, not a lock.
  private var startsInFlight = 0

  // MARK: - Dictation toggle

  /// Flip the dictation session, then reconcile against the engine's truth.
  func toggleDictation() {
    // Ignore re-entry while a start is still in flight: a second tap would
    // read the optimistic `isRecording = true` as `wasRecording` and fire a
    // stop before the start's Task resolves, ordering stop before start.
    // `isStartingDictation` is cleared unconditionally once that Task finishes.
    guard !isStartingDictation else { return }
    guard let engine else {
      isRecording.toggle()
      return
    }
    let wasRecording = isRecording
    let shouldStartAssistive = startInAssistive
    if !wasRecording {
      isStartingDictation = true
      isRecording = true
      startsInFlight += 1
      onDictationStartRequested()
    }
    Task { [weak self] in
      guard let self else { return }
      do {
        if wasRecording {
          try await engine.stopRecording()
        } else {
          try await engine.startRecording(assistive: shouldStartAssistive)
        }
      } catch {
        // Swallow: the reconcile below reflects the real session state.
      }
      if !wasRecording { self.startsInFlight = max(0, self.startsInFlight - 1) }
      self.isStartingDictation = false
      self.isRecording = await engine.isRecording()
    }
  }

  // MARK: - Quick config toggles

  func setShowDockIcon(_ enabled: Bool) {
    showDockIcon = enabled
    engine?.setQuickToggle(.showDockIcon, enabled: enabled)
    publishSettingsWritten()
    // Persisting the flag isn't enough: the app launches as an accessory
    // (LSUIElement), so flip the activation policy to actually show/hide the
    // Dock icon at runtime, and with it the minimise button of the windows.
    DockPresence.apply(showDockIcon: enabled)
  }

  func setOverlayEnabled(_ enabled: Bool) {
    guard let engine else {
      overlayEnabled = enabled
      return
    }
    engine.setQuickToggle(.transcriptionOverlay, enabled: enabled)
    refreshStatus()
    publishSettingsWritten()
    onOverlayPreferenceChanged()
  }

  /// Persisted paste mode. Re-read the complete tray snapshot after the
  /// write so a rejected save never leaves an optimistic mode behind.
  func setPasteMode(_ mode: CsPasteMode) {
    guard let engine else {
      pasteMode = mode
      return
    }
    engine.setPasteMode(mode)
    refreshStatus()
    publishSettingsWritten()
  }

  /// Persist one of the three automatic formatting IDs, then reconcile with
  /// prompt-free settings truth even when the bridge rejects the write. Max
  /// is a manual overlay action, never an automatic level, so it is refused
  /// before any write and the shown level stays as it was.
  func setAutoFormatLevel(_ level: FormattingPolicyOption) {
    guard FormattingPolicyOption.automaticCases.contains(level) else { return }
    guard let engine else {
      autoFormatLevel = level
      return
    }
    engine.setAutoFormatLevel(level)
    refreshStatus()
    publishSettingsWritten()
  }

  /// K3: persists immediately; next badge show uses the new size.
  /// Peer surfaces re-read the same persisted snapshot when they appear.
  func setHoldBadgeOption(_ option: HoldBadgeOption) {
    guard let engine else {
      holdBadgeOption = option
      return
    }
    if engine.setHoldBadgeOption(option) {
      holdBadgeOption = option
      publishSettingsWritten()
    } else {
      refreshStatus()
    }
  }

  /// Notes Mode saves a daily note independently of automatic paste. Only
  /// reflect the new state if the setting persisted; otherwise re-sync so
  /// the toggle never shows a state the config doesn't hold.
  func setNotesMode(_ enabled: Bool) {
    guard let engine else {
      notesModeEnabled = enabled
      return
    }
    if engine.setNotesMode(enabled) {
      notesModeEnabled = enabled
      publishSettingsWritten()
    } else {
      refreshStatus()
    }
  }

  /// UI-initiated recording lane. Keyboard shortcuts keep their own bindings.
  func setStartInAssistive(_ enabled: Bool) {
    guard let engine else {
      startInAssistive = enabled
      return
    }
    if engine.setStartInAssistive(enabled) {
      startInAssistive = enabled
      publishSettingsWritten()
    } else {
      refreshStatus()
    }
  }

  // MARK: - History actions (route through the engine seam)

  /// Toggle the "Open history" disclosure, loading the 5 most recent
  /// transcripts from the engine the moment it opens.
  func toggleHistory() {
    historyExpanded.toggle()
    if historyExpanded {
      historyItems = engine?.recentTranscripts(limit: 5) ?? []
    }
  }

  /// Copy a chosen recent transcript's full text to the system pasteboard.
  func copyTranscript(path: String) {
    guard let text = engine?.transcriptText(forPath: path) else { return }
    copyTranscriptText(text)
  }

  /// Reveal the folder holding the most recent transcript in Finder.
  func openHistoryFolder() {
    guard let path = engine?.latestHistoryPath() else { return }
    let dir = (path as NSString).deletingLastPathComponent
    NSWorkspace.shared.open(URL(fileURLWithPath: dir))
  }

  /// Copy the most recent transcript's text to the system pasteboard.
  func copyLastTranscript() {
    guard let text = engine?.latestTranscriptText() else { return }
    copyTranscriptText(text)
  }

  private func copyTranscriptText(_ text: String) {
    Task { @MainActor in
      do {
        try await UserTextClipboard.copy(text)
        showCopyStatus(
          String(localized: "Copied", comment: "Tray banner: the transcript was copied"))
      } catch {
        showCopyStatus(error.userFacingMessage, kind: .failure)
      }
    }
  }

  /// Flash a transient "Copied" banner beside the copy actions, then auto-clear
  /// it (cancelling any in-flight clear so rapid copies keep the newest banner).
  private func showCopyStatus(_ message: String, kind: TrayActionStatus.Kind = .success) {
    copyStatus = TrayActionStatus(kind: kind, message: message)
    copyStatusClearTask?.cancel()
    copyStatusClearTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 4_000_000_000)
      guard !Task.isCancelled else { return }
      self?.copyStatus = nil
    }
  }

  // MARK: - Notes action feedback

  /// Surface the outcome of a Notes action in the popover and auto-clear it a
  /// few seconds later. Cancels any in-flight clear so back-to-back actions
  /// don't wipe the newest banner early.
  func showNoteStatus(_ status: TrayActionStatus) {
    noteStatus = status
    noteStatusClearTask?.cancel()
    noteStatusClearTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 4_000_000_000)
      guard !Task.isCancelled else { return }
      self?.noteStatus = nil
    }
  }
}

/// Outcome of a tray Notes action, shown as a transient banner row.
struct TrayActionStatus: Equatable {
  enum Kind { case success, failure }
  let kind: Kind
  let message: String
}

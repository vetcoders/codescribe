import AppKit
import Combine
import OSLog
import Observation
import SwiftUI

/// Agent-surface performance breadcrumbs (app bootstrap, first agent open,
/// thread index load, selected thread load, tool catalog load). Filter with:
///   log show --predicate 'category == "agent-perf"' --info
enum AgentPerf {
  static let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "app.vetcoders.x9bus",
    category: "agent-perf"
  )

  static func log(_ label: String, since start: Date, detail: String = "") {
    let ms = Int(Date().timeIntervalSince(start) * 1000)
    logger.info(
      "\(label, privacy: .public): \(ms, privacy: .public)ms \(detail, privacy: .public)"
    )
  }
}

/// Owns the app's long-lived view-models + engines so they can reference each
/// other without @StateObject init-order pain.
/// The menu-bar status item itself lives in the AppDelegate (proven reliable).
@MainActor
final class AppModel: ObservableObject {
  static let shared = AppModel()

  let chat: AgentChatStore
  let overlay: OverlayController
  let tray: TrayViewModel
  /// The one acoustic-admission readiness owner (see its header for what it
  /// does not cover): the overlay feeds it presentation
  /// statuses; the overlay chip and the tray row read it.
  let readiness: TranscriptionReadinessStore
  let recordingMedia = RecordingMediaDucker()
  /// The one invalidation scope for already-open configuration projections
  /// (Settings window, tray Quick Settings). Carries edges, never values.
  let configurationInvalidation: ConfigurationInvalidation
  private var recordingEdgeSink: AnyCancellable?
  private var overlayPolicySink: AnyCancellable?
  /// Independent text scale for the agent chat surface (⌘+/-/0 while the chat
  /// window is key). The overlay's scale lives on `OverlayController`.
  let chatTextScale = TextScaleController(key: "AgentChat.textScale.v1")

  init() {
    let bootstrapStart = Date()
    // Shell-first agent bootstrap: the store starts as a light event sink
    // (voice delivery works immediately); the persisted thread index loads
    // asynchronously OFF the main actor and merges in when ready. No disk
    // I/O or thread-history parsing happens on this MainActor init path.
    let chat = AgentChatStore(
      engine: RealChatEngine(),
      threadsProvider: RealThreadsEngine(),
      licenseService: LicenseService.shared,
      loadsThreadIndexEagerly: false
    )
    chat.paletteSource = RealComposerPaletteSource(
      settings: RealSettingsEngine(),
      mcpAdmin: RealMCPAdminEngine()
    )
    self.chat = chat
    let readiness = TranscriptionReadinessStore(probe: {
      try await CodescribeHotkeys().admissionReadiness()
    })
    self.readiness = readiness
    self.overlay = OverlayController(
      state: OverlayState(readiness: readiness), engine: ControllerDictationEngine(),
      composer: chat)
    let configurationInvalidation = ConfigurationInvalidation()
    self.configurationInvalidation = configurationInvalidation
    self.tray = TrayViewModel(
      engine: RealTrayEngine(), configurationInvalidation: configurationInvalidation,
      readiness: readiness)
    // The composer is a gesture-only adapter over RecordingController. Right
    // Option, composer mic, Dictation, and Formatting share one recorder/STT.
    chat.dictation = RealComposerDictation(store: chat)
    // The tray toggle only persists the preference; the panel's owner applies it.
    tray.onOverlayPreferenceChanged = { [overlay] in overlay.overlayPreferenceChanged() }
    // The recorder lifecycle hooks already project start/stop onto the tray;
    // the same edge tells open Settings that resident Whisper may have moved.
    recordingEdgeSink = tray.$isRecording
      .removeDuplicates()
      .dropFirst()
      .sink { [configurationInvalidation] _ in
        configurationInvalidation.recordingLifecycleChanged()
      }
    // The idle overlay projects the same canonical policy; it re-reads it
    // through its own engine when Settings or Quick Settings writes. A write
    // can also move admission (the Seal lane, the input device), so the
    // readiness owner re-reads the controller's verdict on the same edge.
    overlayPolicySink = configurationInvalidation.edges(excluding: self)
      .sink { [overlay, readiness] edge in
        guard edge == .settingsWritten else { return }
        overlay.state.canonicalConfigurationDidChange()
        readiness.refresh()
      }
    // Channel 0's display name, read once here and after every Settings write.
    overlay.state.refreshSharedChannelName()
    overlay.startIntercomPresentation()
    AgentPerf.log("app bootstrap (AppModel init)", since: bootstrapStart)
  }
}

/// Owns the floating dictation NSPanel + its OverlayState.
/// Recording is owned by `CodescribeHotkeys`/`RecordingController`; this panel is
/// only the SwiftUI surface for that single controller.
@MainActor
final class OverlayController: ObservableObject {
  let state: OverlayState
  /// Independent text scale for the dictation overlay (⌘+/-/0 while the panel is
  /// key). Separate from the chat scale so a distance-readable transcript and an
  /// up-close chat can be tuned independently.
  let textScale = TextScaleController(key: "DictationOverlayPanel.textScale.v1")
  /// The Intercom's own scale, ⌘+/-/0 while one of its windows is key. It
  /// shared the overlay's, so a distance-readable overlay made the small
  /// conversation as large with no way to shrink it (Maciej, 2026-10-23: "czy
  /// ten tekst zawsze będzie taki wielki … na małej rozmowie. I w normalnym
  /// rozmiarze"). It starts at the normal size.
  let intercomTextScale = TextScaleController(key: "IntercomPanel.textScale.v1")
  private var panel: NSPanel?
  private var intercomWidget: OverlayIntercomWidgetController?
  private var intercomPresentationStarted = false
  private(set) var intercomDismissed = false
  private let intercomDesktopStore: OverlayIntercomDesktopStore
  private let overlayEnabledProvider: () -> Bool
  private let assistiveStatusProvider: () -> Bool
  private let panelFactory: @MainActor (OverlayState, TextScaleController) -> NSPanel
  private let orderPanelFront: @MainActor (NSPanel) -> Void
  private let orderPanelOut: @MainActor (NSPanel) -> Void
  /// Runs a panel fade of the given length and calls back when it finishes
  /// (agent handoff 0.18 s, pin release `pinReleaseFadeSeconds`). Injected so a
  /// test can fire the completion at an exact moment in the lifecycle instead of
  /// racing a wall-clock animation; the default runs the real fade.
  ///
  /// The completion is `@escaping` because that is the lifetime BOTH consumers
  /// actually take, not a precaution:
  ///
  /// - the default implementation below hands it to
  ///   `NSAnimationContext.runAnimationGroup`'s `completionHandler`, which AppKit
  ///   stores and calls after this call has returned;
  /// - the delayed-completion test stores it in a local `pendingFade` and fires
  ///   it after a successor capture has opened.
  ///
  /// A closure parameter of a function type is non-escaping by default exactly
  /// as it is in a function declaration, so without this attribute neither
  /// consumer may keep the callback past the call — which is the whole point of
  /// a fade completion. `@MainActor @Sendable` stays: the completion runs on the
  /// main actor and its captures are main-actor isolated.
  private let runFade:
    @MainActor (NSPanel, TimeInterval, @escaping @MainActor @Sendable () -> Void) -> Void
  /// The pin's release is a visible goodbye, slower than the handoff blink.
  static let pinReleaseFadeSeconds: TimeInterval = 0.6
  /// A direct edge resize is the user's size decision for the current session.
  /// The next recording may breathe again from that persisted starting point.
  private var automaticTranscriptionSizingEnabled = true
  /// Latched across the session (preparing → started → stopped) because the
  /// Rust controller clears its assistive flag right after the stop pipeline —
  /// a single read at finalize would race it. Mid-hold upgrades (Fn → Fn+Shift)
  /// flip the tray status while recording, so every lifecycle hook re-polls.
  private var sessionWasAssistive = false
  /// The Agent composer's own mic (or a `composerPending` route) owns the take:
  /// its words stream into the composer field, so the floating panel has no
  /// job. Every other Agent take keeps the panel up — the words and the send
  /// countdown must stay visible until the turn opens (Maciej, 2026-10-14).
  private let composerOwnsCapture: () -> Bool
  /// Ordered front by `show`, out by `orderOut` or a completed handoff fade.
  /// A hidden panel holds the automatic collapse; its wake cannot act.
  private var panelPresented = false
  private let transientInteractions = OverlayTransientInteractionMonitor()

  init(
    state: OverlayState? = nil,
    engine: DictationEngine? = nil,
    composer: AgentChatStore? = nil,
    intercomDesktopStore: OverlayIntercomDesktopStore = OverlayIntercomDesktopStore(),
    overlayEnabledProvider: @escaping () -> Bool = {
      DictationOverlayGate.shouldShowOverlay(
        trayEnabled: CodescribeConfig().trayToggles().transcriptionOverlayEnabled
      )
    },
    assistiveStatusProvider: @escaping () -> Bool = {
      CodescribeTrayStatus().currentStatus().assistive
    },
    composerOwnsCaptureProvider: (() -> Bool)? = nil,
    panelFactory: (@MainActor (OverlayState, TextScaleController) -> NSPanel)? = nil,
    orderPanelFront: (@MainActor (NSPanel) -> Void)? = nil,
    orderPanelOut: (@MainActor (NSPanel) -> Void)? = nil,
    runFade: (
      @MainActor (NSPanel, TimeInterval, @escaping @MainActor @Sendable () -> Void) -> Void
    )? = nil
  ) {
    let state = state ?? OverlayState()
    self.state = state
    self.intercomDesktopStore = intercomDesktopStore
    self.overlayEnabledProvider = overlayEnabledProvider
    self.assistiveStatusProvider = assistiveStatusProvider
    self.composerOwnsCapture =
      composerOwnsCaptureProvider ?? { [weak composer] in
        composer?.hasComposerCaptureRequest ?? false
      }
    self.panelFactory =
      panelFactory ?? {
        DictationOverlayWindow.make(state: $0, textScale: $1)
      }
    self.orderPanelFront = orderPanelFront ?? { $0.orderFrontRegardless() }
    self.orderPanelOut = orderPanelOut ?? { $0.orderOut(nil) }
    self.runFade =
      runFade ?? { panel, duration, completed in
        NSAnimationContext.runAnimationGroup { context in
          context.duration = duration
          panel.animator().alphaValue = 0
        } completionHandler: {
          MainActor.assumeIsolated { completed() }
        }
      }
    state.engine = engine
    // Drive the tray status off the SAME authoritative recording lifecycle the
    // overlay already receives. The tray view-model otherwise only polls on
    // appear (and the popover is built once), so it stayed "Recording" after
    // Finish. These hooks fire for every start/stop path (hotkey, tray, auto).
    // The composer's phase is DERIVED from the lane the session turned out to be
    // (`sessionWasAssistive`) — never left to whatever the optimistic gesture set.
    // `.preparing` and `.recording` are both non-actionable in the composer, so a
    // phase that is entered optimistically and only cleared on a latch that read
    // true is a mic that can die permanently. Non-assistive sessions therefore
    // push the composer back to `.idle` (it renders as `.blocked` off
    // `dictationBlocked`, which is the honest "busy elsewhere" state), and every
    // identity-less lifecycle paint cannot revoke an admitted composer request.
    state.onRecordingPreparing = { [weak self] in
      guard let self else { return }
      self.automaticTranscriptionSizingEnabled = true
      self.sessionWasAssistive = false
      self.refreshAssistiveLatch()
      self.showForRecording()
      if !AppModel.shared.chat.hasComposerCaptureRequest {
        AppModel.shared.chat.setDictationPhase(self.sessionWasAssistive ? .preparing : .idle)
      }
      AppModel.shared.tray.isStartingDictation = true
      // Block the composer mic while the shared recorder owns the microphone.
      AppModel.shared.chat.dictationBlocked = true
      Task.detached(priority: .utility) {
        await VoiceLabRuntime.shared.ensureListening()
      }
    }
    state.onRecordingStarted = { [weak self] in
      guard let self else { return }
      self.refreshAssistiveLatch()
      self.showForRecording()
      if !AppModel.shared.chat.hasComposerCaptureRequest {
        AppModel.shared.chat.setDictationPhase(self.sessionWasAssistive ? .recording : .idle)
      }
      AppModel.shared.tray.isRecording = true
      AppModel.shared.tray.isStartingDictation = false
      AppModel.shared.chat.dictationBlocked = true
    }
    // The composition root supplies its existing chat before the listener is
    // attached. Looking up AppModel.shared here re-enters its once initializer.
    // Standalone overlays have no implicit global composer; delivery and
    // ownership release still use connectComposer's authenticated session path.
    if let composer { state.connectComposer(to: composer) }
    state.onRecordingStopped = { [weak self] in
      guard let self else { return }
      // A pending/newer composer request cannot be released by identity-less
      // lifecycle paint. Its matching projection releases it via connectComposer.
      guard !AppModel.shared.chat.hasComposerCaptureRequest else { return }
      self.refreshAssistiveLatch()
      self.markStopped()
      AppModel.shared.tray.isRecording = false
      AppModel.shared.tray.isStartingDictation = false
      AppModel.shared.chat.finishDictationCapture(sessionID: nil)
      Task { await VoiceLabRuntime.shared.stopOwnedProcess() }
    }
    // Admission and calibration outcomes are product feedback even when the
    // transcript overlay preference is off. The typed status is passive; this
    // seam only brings its already-reduced card on screen. With the preference
    // off the card leaves on the ordinary countdown; the pin does not hold it.
    state.onPresentationStatus = { [weak self] in
      guard let self else { return }
      self.readOverlayPreference()
      self.show()
    }
    state.onTranscriptPresentationChanged = { [weak self] in
      self?.resizeForProjectedContent()
    }
    state.onChannelPresentationChanged = { [weak self] in
      guard let self else { return }
      // A channel's live microphone must remain visible even when ordinary
      // dictation is hidden. This only paints evidence; it never opens capture.
      // A qualified fresh reply asks this same cached panel to show. Every
      // other conversation callback only resizes, so a dismissed panel stays
      // dismissed. The overlay preference still decides that reply request.
      let freshReplyRequestsPanel =
        self.state.freshReplyPresentationRequested && self.readOverlayPreference()
      if self.state.hasOpenChannel || freshReplyRequestsPanel {
        if let panel = self.panel, panel.isVisible {
          // Fresh channel evidence still cancels a handoff fade. Repainting an
          // existing surface must not re-anchor its current pointer geometry.
          panel.alphaValue = 1
          self.orderPanelFront(panel)
          self.resizeForProjectedContent()
        } else if !(self.state.channelMapPreference.enabled
          && self.state.channelMapPreference.layout == .vertical)
        {
          // The independent Intercom already presents channel activity. An
          // explicit Show in Agents action still opens the main overlay.
          self.show()
        }
      } else {
        self.resizeForProjectedContent()
      }
    }
    state.onSuccessfulDictation = {
      Task { @MainActor in
        _ = await ActivationPing.shared.recordFirstSuccessfulDictation()
      }
    }
    state.onClose = { [weak self] in self?.hide() }
    state.onPinReleased = { [weak self] in self?.hideAfterPinRelease() }
    state.onCloseIntent = { [weak self] in self?.dismiss() }
    state.onSendToAgent = { [weak self] text in
      guard !text.isEmpty else { return }
      // Rust already persisted and streamed the turn. TurnStarted opened
      // the chat passively; do NOT activate here (focus-steal at Done was
      // the wave10 operator bug). Fallback is also passive in case the
      // delivery listener missed TurnStarted.
      AppModel.shared.tray.onIntent(.revealChat)
      self?.hide()
    }
    state.onContinueMaxConsultation = { [weak self] backendID in
      guard AppModel.shared.chat.openMaxConsultation(backendID: backendID) else { return false }
      AppModel.shared.tray.onIntent(.openChat)
      self?.hide()
      return true
    }
    state.onPlacementChanged = { [weak self] in self?.applyPlacement() }
    state.autoCollapseExternalHold = { [weak self] in self?.windowHoldsAutoCollapse ?? false }
    transientInteractions.onInteractionChanged = { [weak state] in
      state?.presentationInteractionDidChange()
    }
    state.attach()
  }

  /// Only the production composition root starts desktop presentation; state
  /// fixtures and standalone overlay controllers do not create widget windows.
  func startIntercomPresentation() {
    guard !intercomPresentationStarted else { return }
    intercomPresentationStarted = true
    // The explicit entry exists even while the main Agents canvas keeps the
    // floating windows unmaterialized. Visibility must not own the command.
    state.onRevealIntercom = { [weak self] in self?.showIntercom() }
    observeIntercomPresentation()
  }

  func stopIntercomPresentation() {
    intercomPresentationStarted = false
    state.onRevealIntercom = nil
    state.agentChooserHost = nil
    intercomWidget?.invalidate()
    intercomWidget = nil
  }

  private func observeIntercomPresentation() {
    guard intercomPresentationStarted else { return }
    let preference = state.channelMapPreference
    // Keep one observation chain. Preference notifications apply visibility
    // directly without installing another observer for the same layout.
    withObservationTracking {
      _ = preference.enabled
      _ = preference.layout
      _ = state.presentationMode
      _ = state.windowContentSurface
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in self?.observeIntercomPresentation() }
    }
    syncIntercomPresentation(overlayEnabled: readOverlayPreference())
  }

  private func syncIntercomPresentation(overlayEnabled: Bool) {
    guard intercomPresentationStarted else { return }
    let preference = state.channelMapPreference
    let verticalEnabled =
      preference.enabled && preference.layout == .vertical && overlayEnabled
    if !verticalEnabled {
      intercomDismissed = false
    }
    // Coexistence contract (FOUNDER-NAVIGATION-20261110): Fiszki may coexist
    // with the Transcription overlay across mini, midi, and expanded, but
    // never with the Agents overlay (whether expanded or collapsed to mini/midi).
    let showsAgentsOverlay =
      panelPresented && state.windowContentSurface == .agents
    let wantsWidget =
      verticalEnabled && !showsAgentsOverlay && !intercomDismissed
    if wantsWidget, intercomWidget == nil {
      intercomWidget = OverlayIntercomWidgetController(
        state: state, textScale: intercomTextScale,
        revealConversation: { [weak self] in self?.show(preserveVisiblePosition: true) },
        closeIntercom: { [weak self] in self?.dismissIntercom() },
        desktopStore: intercomDesktopStore)
    }
    // The middle-click chooser lives where the agents do: on the Intercom
    // while it stands, on the big overlay's list otherwise.
    state.agentChooserHost =
      wantsWidget
      ? intercomWidget.map { widget in
        OverlayState.AgentChooserHost(
          targets: { [weak widget] in widget?.chooserTargets() ?? [] },
          open: { [weak widget] id in widget?.openChosenConversation(id) })
      } : nil
    intercomWidget?.setVisible(wantsWidget, relativeTo: panel)
    state.channelMapPreferenceChanged()
  }

  /// Explicit entry into floating panels leaves the default widget behind.
  /// Dismissal hides a projection; it never stops capture or closes a draft.
  private func showIntercom() {
    guard intercomPresentationStarted else { return }
    intercomDismissed = false
    readOverlayPreference()
    state.selectConversation(nil, expand: false)
    dismiss()
    intercomWidget?.revealGroup()
  }

  func dismissIntercom() {
    guard intercomPresentationStarted else { return }
    intercomDismissed = true
    syncIntercomPresentation(overlayEnabled: state.transcriptOverlayEnabled)
  }

  /// Window-side interactions the state cannot see: a hidden panel, an edge
  /// resize or window drag in progress, an open menu or popover.
  private var windowHoldsAutoCollapse: Bool {
    let floating = panel as? FloatingOverlayPanel
    return !panelPresented || floating?.isUserResizing == true
      || floating?.isUserDragging == true || transientInteractions.isActive
  }

  func prepareForRecordingStart() {
    state.prepareForExternalStart()
  }

  /// An explicit Tray entry uses the same cached panel and leaves capture,
  /// transcript selection, drafts and recording preferences with their owners.
  func showWidget() {
    intercomDismissed = false
    readOverlayPreference()
    if panel?.isVisible != true {
      if state.isVerticalIntercom, state.windowContentSurface == .agents {
        state.selectConversation(nil, expand: false)
      }
      state.setPresentationMode(.mini)
    }
    show()
  }

  /// The global widget chord (⌃⇧B, `HotkeyEvent::ToggleWidget`): a hidden
  /// panel shows as the Tray entry does; a visible idle panel hides through
  /// the human Close intent; a panel that is recording or holds an open
  /// channel only comes forward, so the chord can never hide live capture.
  func toggleWidget() {
    guard let panel, panel.isVisible else {
      showWidget()
      return
    }
    if state.recording || state.hasOpenChannel {
      show(preserveVisiblePosition: true)
      return
    }
    dismiss()
  }

  /// Show the overlay for a dictation session, honouring the "Transcription
  /// Overlay" toggle. When disabled, dictation runs headless — hold the hotkey,
  /// dictate, and the text lands at the cursor (+ clipboard) with no window.
  /// Delivery is engine-side (LocalFinalPass), independent of this window, so
  /// hiding the overlay never suppresses the paste.
  ///
  /// An Agent take ignores the toggle: until its turn opens in the chat, the
  /// panel is the only place the spoken words and the send countdown exist.
  /// Hiding it ran that countdown in the dark and the words surfaced in the
  /// bubble ten seconds later (Maciej, 2026-10-14). Only a take the composer
  /// itself captures stays headless; its words stream into the composer field.
  func showForRecording() {
    if state.draftCapture.hasRequest {
      let preference = state.channelMapPreference
      if OverlayIntercomPresentation.shouldShowMainOverlayForDraftCapture(
        verticalIntercomActive: preference.enabled && preference.layout == .vertical,
        mainPanelVisible: panel?.isVisible == true,
        conversationPresentedInIntercom:
          intercomWidget?.presentsConversation(state.draftCapture.conversationID) == true)
      {
        show(preserveVisiblePosition: true)
      }
      return
    }
    refreshAssistiveLatch()
    if sessionWasAssistive {
      if composerOwnsCapture() {
        hide()
      } else {
        readOverlayPreference()
        show(preserveVisiblePosition: true)
      }
      return
    }
    guard readOverlayPreference() else {
      DictationOverlayGate.logger.info("overlay suppressed: tray toggle off")
      if panel != nil { hide() }
      return
    }
    show(preserveVisiblePosition: true)
  }

  /// The "Transcription Overlay" preference was written (tray toggle, Settings
  /// preview preset). Off closes an overlay that is already on screen instead
  /// of leaving it up until the next take; the persisted value is re-read, so
  /// a rejected write closes nothing. Intercom windows follow either change;
  /// the main panel returns on the next take or status when enabled.
  ///
  /// A take under review (caret in the canvas, or an uncommitted draft) is not
  /// closed out from under the user. Once the draft is committed or discarded
  /// the ordinary countdown closes the panel, which the pin no longer holds.
  func overlayPreferenceChanged() {
    let enabled = readOverlayPreference()
    if enabled { intercomDismissed = false }
    // Intercom can stand on its own before the main panel has ever existed.
    syncIntercomPresentation(overlayEnabled: enabled)
    guard !enabled, panel != nil else { return }
    guard !state.isEditingTranscript, !state.isRevisionDraftDirty else { return }
    DictationOverlayGate.logger.info("overlay closed: tray toggle off")
    hide()
  }

  /// Reads the persisted preference once and hands the same value to the
  /// state's pin logic. The read loads the settings snapshot, so it happens
  /// only where the preference decides something: a take start, a status card,
  /// a preference write, or a qualified fresh-reply presentation.
  @discardableResult
  private func readOverlayPreference() -> Bool {
    let enabled = overlayEnabledProvider()
    state.transcriptOverlayEnabled = enabled
    return enabled
  }

  func show(preserveVisiblePosition: Bool = false) {
    let panel = panel ?? panelFactory(state, textScale)
    self.panel = panel
    if let floating = panel as? FloatingOverlayPanel {
      floating.startPresence()
      floating.onUserMove = { [weak self] in
        guard let self, !Self.isApplyingFrame, let panel = self.panel else { return }
        if self.state.freeMotion {
          OverlayPlacement.persistOrigin(
            (panel as? FloatingOverlayPanel)?.originForPersistence ?? panel.frame.origin)
        }
        self.state.userDraggedOverlay()
      }
      floating.onUserResize = { [weak self] in
        guard let self, !Self.isApplyingFrame else { return }
        let surface =
          (self.panel as? FloatingOverlayPanel)?.contentSurface
          ?? self.state.windowContentSurface
        if surface == .transcription { self.automaticTranscriptionSizingEnabled = false }
        self.state.userResizedOverlay()
      }
      floating.onUserResizeEnded = { [weak self] in
        guard let self else { return }
        self.state.noteAutoCollapseActivity()
        (self.panel as? FloatingOverlayPanel)?.persistContentSize()
        if self.state.freeMotion, let floating = self.panel as? FloatingOverlayPanel {
          OverlayPlacement.persistOrigin(floating.originForPersistence)
        }
        if self.placementAfterUserResize {
          self.placementAfterUserResize = false
          self.applyPlacement()
        }
        if self.contentSizeAfterUserResize {
          self.contentSizeAfterUserResize = false
          self.resizeForProjectedContent()
        }
      }
      floating.qualifiedExpandedHeight = { [weak self] width in
        self?.qualifiedExpandedContentHeight(for: width)
      }
      floating.onFrameTransitionCompleted = { [weak self] in
        guard let self else { return }
        if self.placementAfterTransition {
          self.placementAfterTransition = false
          self.applyPlacement()
        }
        // The transition already landed on this height. A later projection
        // can still grow the settled panel; an equal height writes nothing.
        self.resizeForProjectedContent()
      }
      if state.windowContentSurface == .agents, state.agentsLayout == .split {
        floating.ensureAgentsSplitWidth(
          OverlayAgentDrawerLayout.minimumSplitWindowWidth(textScale: textScale.scale))
      }
      floating.setContentSurface(state.windowContentSurface)
      floating.setPresentationMode(state.presentationMode)
    }
    // A pending fade-out must not leave a freshly shown panel invisible.
    panel.alphaValue = 1
    if !preserveVisiblePosition || !panel.isVisible { applyPlacement() }
    panelPresented = true
    // Hide floating windows before ordering the main Agents canvas front.
    syncIntercomPresentation(overlayEnabled: state.transcriptOverlayEnabled)
    guard panelPresented else { return }
    orderPanelFront(panel)
    resizeForProjectedContent()
    state.noteAutoCollapseActivity()
  }

  /// True while we `setFrame` from prefs. AppKit still fires `windowDidMove`
  /// for those writes; those must not count as a user drag.
  static var isApplyingFrame = false
  private var placementAfterTransition = false
  private var placementAfterUserResize = false
  private var contentSizeAfterUserResize = false

  /// Derive and apply the panel's frame from the placement prefs: free motion
  /// restores the last dragged origin, anchored derives from the anchor —
  /// in ONE setFrame so there is no transient mismatched frame. Clamping the
  /// size here covers programmatic sizing, which AppKit's minSize does not.
  /// Placement commands land synchronously, including on a visible panel;
  /// all frame writes stay inside the programmatic-move guard.
  private func applyPlacement() {
    guard let panel else { return }
    if (panel as? FloatingOverlayPanel)?.isUserResizing == true {
      placementAfterUserResize = true
      OverlayPresentationTrace.shared.record(
        .placementDeferred, mode: state.presentationMode, frame: panel.frame, note: "user_resize")
      return
    }
    guard (panel as? FloatingOverlayPanel)?.isFrameTransitioning != true else {
      placementAfterTransition = true
      OverlayPresentationTrace.shared.record(
        .placementDeferred, mode: state.presentationMode, frame: panel.frame, note: "transition")
      return
    }
    Self.isApplyingFrame = true
    defer { Self.isApplyingFrame = false }
    (panel as? FloatingOverlayPanel)?.resetPresentationPosition()
    let screen = NSScreen.main
    let clamped = DictationOverlayWindow.clamp(panel.frame.size, to: screen)
    let size: NSSize
    switch state.presentationMode {
    // Anchors and the saved origin describe the resting mini strip; mini is
    // drawn at its natural width at that strip's trailing edge (below).
    case .mini: size = DictationOverlayWindow.miniPlacementSize
    // The bar is as wide and as tall as its measured content (bus brief
    // 2026-11-04 §8): the window owner's size, never a fixed 410 × 46.
    case .midi:
      let measured = (panel as? FloatingOverlayPanel)?.midiSize ?? DictationOverlayWindow.midiSize
      size = NSSize(
        width: min(measured.width, screen?.visibleFrame.width ?? .greatestFiniteMagnitude),
        height: measured.height)
    case .expanded:
      size = NSSize(
        width: clamped.width, height: max(clamped.height, DictationOverlayWindow.minSize.height))
    }
    // The saved origin is the placement strip's. Containment is checked on
    // the frame that is drawn (below), as a drag checks it: clamping the
    // wider strip here moved a mini parked at the screen edge on every show.
    let restored = state.freeMotion ? OverlayPlacement.restoredOrigin(size: size, on: nil) : nil
    let origin: NSPoint?
    if state.freeMotion {
      origin = restored ?? panel.frame.origin
    } else {
      origin = OverlayPlacement.origin(for: state.placementAnchor, size: size, on: screen)
    }
    // Mini is as wide and as tall as its content (bus brief 2026-11-04 §3).
    let drawn =
      state.presentationMode == .mini
      ? (panel as? FloatingOverlayPanel)?.miniSize ?? size : size
    guard let origin else {
      OverlayPresentationTrace.shared.record(
        .placementApplied, mode: state.presentationMode, frame: panel.frame,
        target: NSRect(origin: panel.frame.origin, size: drawn), note: "content_size_only")
      panel.setContentSize(drawn)
      return
    }
    // The placement strip's upper-right corner is the shared pin.
    var frame = NSRect(
      x: origin.x + size.width - drawn.width, y: origin.y + size.height - drawn.height,
      width: drawn.width, height: drawn.height)
    // Only a restored origin is brought on screen; a panel that never saved
    // one stays where its owner put it, as before.
    if restored != nil, let visible = screen?.visibleFrame {
      frame.origin = OverlayPlacement.clampOrigin(frame.origin, size: drawn, in: visible)
    }
    OverlayPresentationTrace.shared.record(
      .placementApplied, mode: state.presentationMode, frame: panel.frame, target: frame,
      note: state.freeMotion ? "free_motion" : "anchor=\(state.placementAnchor)")
    panel.setFrame(frame, display: false)
  }

  /// Grow only: short projections keep the user's/restored resting size, long
  /// projections reveal more lines until 60% of the visible screen, then the
  /// native transcript scroll view takes over. Window-frame writes are direct
  /// and unanimated; content keeps its existing reveal transition instead of
  /// morphing the glass panel or exporting hosting constraints.
  /// Text the expanded panel is showing. An agent conversation scrolls inside
  /// the frame; its height is not the previous transcript.
  private func projectedSizingText() -> String {
    guard state.showsMyDictation, !state.showsAgentMonitor else { return "" }
    let livePaint: CsCompactProjection?
    if !state.terminal, state.mode == .listening || state.mode == .finalizing,
      let paint = state.compactProjection,
      state.latestTranscriptProjection == nil
        || state.latestTranscriptProjection?.sessionId == paint.sessionId
    {
      livePaint = paint
    } else {
      livePaint = nil
    }
    return livePaint?.text ?? state.canvasText
  }

  /// Grow-only expanded height for `width`. Nil keeps the remembered frame
  /// when the user owns the size or the transcript editor is open.
  private func qualifiedExpandedContentHeight(for width: CGFloat) -> CGFloat? {
    guard state.windowContentSurface == .transcription,
      (panel as? FloatingOverlayPanel)?.contentSurface != .agents,
      automaticTranscriptionSizingEnabled, !state.isEditingTranscript,
      !state.isRevisionDraftDirty
    else { return nil }
    let screen = panel?.screen ?? NSScreen.main
    let restingHeight =
      (panel as? FloatingOverlayPanel)?.sizeForPersistence.height
      ?? panel?.frame.height
      ?? DictationOverlayWindow.defaultSize.height
    return OverlayContentSizePolicy.preferredHeight(
      for: projectedSizingText(),
      width: width,
      textScale: textScale.scale,
      screen: screen,
      currentHeight: max(restingHeight, DictationOverlayWindow.minSize.height)
    )
  }

  private func resizeForProjectedContent() {
    syncIntercomPresentation(overlayEnabled: state.transcriptOverlayEnabled)
    guard let panel else { return }
    if (panel as? FloatingOverlayPanel)?.isUserResizing == true {
      contentSizeAfterUserResize = true
      return
    }
    guard (panel as? FloatingOverlayPanel)?.isFrameTransitioning != true else { return }
    if let floating = panel as? FloatingOverlayPanel {
      if state.windowContentSurface == .agents, state.agentsLayout == .split {
        floating.ensureAgentsSplitWidth(
          OverlayAgentDrawerLayout.minimumSplitWindowWidth(textScale: textScale.scale))
      }
      floating.setContentSurface(
        state.windowContentSurface,
        animated: panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
      guard !floating.isFrameTransitioning else { return }
    }
    guard !state.isCollapsed else { return }
    guard let targetHeight = qualifiedExpandedContentHeight(for: panel.frame.width) else { return }
    guard targetHeight > panel.frame.height + 0.5 else { return }
    let screen = panel.screen ?? NSScreen.main

    Self.isApplyingFrame = true
    defer { Self.isApplyingFrame = false }
    let size = NSSize(width: panel.frame.width, height: targetHeight)
    // Placement chooses where a panel first appears. Subsequent growth shares
    // the morph's upper-right anchor, where the fold control is parked.
    var origin = NSPoint(x: panel.frame.maxX - size.width, y: panel.frame.maxY - size.height)
    if let visible = screen?.visibleFrame {
      origin = OverlayPlacement.clampOrigin(origin, size: size, in: visible)
    }
    let grown = NSRect(origin: origin, size: size)
    OverlayPresentationTrace.shared.record(
      .contentResize, mode: state.presentationMode, frame: panel.frame, target: grown,
      note: String(format: "height %.0f→%.0f", panel.frame.height, targetHeight))
    panel.setFrame(grown, display: true)
  }

  func markStopped() {
    state.finishControllerRecording()
  }

  /// The middle-click agent chooser is a summons by hand: it brings the panel
  /// on screen as fresh channel evidence does, without re-anchoring a visible
  /// one. Every other gesture input only moves state. In the vertical layout
  /// the Intercom is summoned instead and the big overlay stays as it was.
  func handleAgentGesture(_ input: CsAgentGestureInput) {
    let wasChoosing = state.agentChooserOpen
    state.handleAgentGesture(input)
    guard state.agentChooserOpen else { return }
    if state.agentChooserHost != nil, let intercomWidget {
      if !wasChoosing { intercomWidget.presentChooser() }
      return
    }
    if let panel, panel.isVisible {
      panel.alphaValue = 1
      orderPanelFront(panel)
      resizeForProjectedContent()
    } else {
      show()
    }
  }

  /// Called by the live TrayStatusStore listener. Assistive uses the shared
  /// controller and keeps the Dictation overlay up: a mid-hold upgrade
  /// (Fn → Fn+Shift) flips the semantics, never the window. Only a take the
  /// Agent composer captures itself closes the panel.
  /// Format / Retranscribe (and the post-take review they run on) own the
  /// panel: an Assistive tray tick must not hide it, steal focus, or arm
  /// Agent auto-send.
  func handleIndicatorModeChange(_ mode: CsIndicatorMode) {
    if mode == .assistive, state.blocksAssistiveOverlayHide {
      return
    }
    if mode == .assistive {
      sessionWasAssistive = true
      if composerOwnsCapture() { hide() }
    }
    state.applyIndicatorMode(mode)
  }

  func handleAssistiveStatusChange(_ assistive: Bool) {
    handleIndicatorModeChange(assistive ? .assistive : .hold)
  }

  private func refreshAssistiveLatch() {
    handleAssistiveStatusChange(assistiveStatusProvider())
  }

  /// Automatic hides — auto-hide, agent handoff, the Assistive lane, the
  /// overlay toggle — yield to an open agent channel: its live microphone
  /// stays on screen.
  func hide() {
    guard !state.hasOpenChannel else { return }
    orderOut()
  }

  /// The human Close intent (brand dot). An open channel keeps the panel up
  /// against every automatic hide, never against this click. Build 1502
  /// swallowed it behind a channel-session `open` row that no `sealed` row or
  /// `session_ended` ever closed (Founder, 2026-09-29: the close button did
  /// not react). New channel evidence may show the panel again.
  func dismiss() {
    intercomDismissed = false
    orderOut()
  }

  private func orderOut() {
    panelPresented = false
    state.suspendAutoCollapse()
    placementAfterTransition = false
    placementAfterUserResize = false
    contentSizeAfterUserResize = false
    state.clearPointerHover()
    // Persist the user's chosen size for next launch (replaces frame autosave,
    // which used to write back the old feedback loop's runaway sizes) — and,
    // in free motion, the dragged origin.
    if let panel {
      if let floating = panel as? FloatingOverlayPanel {
        floating.persistContentSize()
      } else {
        DictationOverlayWindow.persist(size: panel.frame.size, surface: state.windowContentSurface)
      }
      if state.freeMotion {
        OverlayPlacement.persistOrigin(
          (panel as? FloatingOverlayPanel)?.originForPersistence ?? panel.frame.origin)
      }
      (panel as? FloatingOverlayPanel)?.invalidatePresence()
    }
    if let panel { orderPanelOut(panel) }
    syncIntercomPresentation(overlayEnabled: state.transcriptOverlayEnabled)
  }

  /// The dictated transcript was handed to the agent (voice turn opened in the
  /// chat window). The overlay's job is done — fade it out immediately instead
  /// of lingering over the conversation it just fed.
  func hideForAgentHandoff() {
    fadeOut(duration: CSMotion.Tempo.hover) { true }
  }

  /// The pin let go of a resting panel (Unpin, then `pinReleaseDelaySeconds`).
  /// It leaves with a visible fade; a Pin clicked before the fade completes
  /// keeps it on screen.
  func hideAfterPinRelease() {
    fadeOut(duration: Self.pinReleaseFadeSeconds) { [weak self] in
      guard let self else { return false }
      return !self.state.keepVisibleBetweenTakes && !self.state.presentationInteractionHeld
    }
  }

  /// `stillLeaving` is asked again when the fade completes, for the live panel
  /// of the same capture only.
  private func fadeOut(
    duration: TimeInterval, stillLeaving: @escaping @MainActor @Sendable () -> Bool
  ) {
    guard !state.hasOpenChannel else { return }
    guard let panel, panel.isVisible else { return }
    if let floating = panel as? FloatingOverlayPanel {
      floating.persistContentSize()
    } else {
      DictationOverlayWindow.persist(size: panel.frame.size, surface: state.windowContentSurface)
    }
    if state.freeMotion {
      OverlayPlacement.persistOrigin(
        (panel as? FloatingOverlayPanel)?.originForPersistence ?? panel.frame.origin)
    }
    // Bind the completion to the exact panel AND the capture it is fading out.
    // The panel object is cached and reused, so the old completion re-read
    // `self.panel` and ordered out whichever window was current — a take that
    // started inside the 0.18 s fade lost its overlay to its predecessor's
    // handoff. Alpha is always restored: refusing the order-out while leaving a
    // reused window at alpha 0 would trade a hidden panel for an invisible one.
    let fadedPanel = panel
    let generation = state.captureGeneration
    runFade(
      fadedPanel, duration,
      { [weak self] in
        defer { fadedPanel.alphaValue = 1 }
        guard let self else { return }
        guard !self.state.hasOpenChannel else { return }
        // Still the live window, but a successor capture owns it now: this fade
        // has no authority over the take that replaced its own. A panel that is
        // no longer current is an orphan and is ordered out either way.
        if self.panel === fadedPanel, self.state.captureGeneration != generation {
          return
        }
        if self.panel === fadedPanel {
          guard stillLeaving() else { return }
          self.panelPresented = false
          self.state.suspendAutoCollapse()
        }
        // Like `orderOut()`: a faded-out panel stops watching for screenshot
        // chords, or the next ⌘⇧3/4/5 brings the hidden overlay back.
        (fadedPanel as? FloatingOverlayPanel)?.invalidatePresence()
        self.orderPanelOut(fadedPanel)
        self.syncIntercomPresentation(overlayEnabled: self.state.transcriptOverlayEnabled)
      }
    )
  }
}

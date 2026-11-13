import AppKit
import Combine
import OSLog
import SwiftUI

// codescribe redesign — SwiftUI host (Option B), backed by the REAL codescribe engine
// via UniFFI. AppKit owns the menu-bar status item/popover; SwiftUI owns the
// Settings scene and the content hosted inside AppKit windows.
private let appLogger = Logger(
  subsystem: Bundle.main.bundleIdentifier ?? "com.vetcoders.codescribe",
  category: "App"
)

// Breadcrumbs for the tray Notes actions. Inspect with:
//   log show --predicate 'subsystem == "com.vetcoders.codescribe" && category == "notes"' --info
private let notesLog = Logger(
  subsystem: Bundle.main.bundleIdentifier ?? "com.vetcoders.codescribe",
  category: "notes"
)

/// Testable seam for the no-payload Agent command. AppDelegate remains the
/// sole window owner; this action only sequences fronting that window and
/// requesting composer focus on the existing store.
@MainActor
final class AgentSummonAction {
  private let store: AgentChatStore
  private let showAgent: @MainActor () -> Void

  init(
    store: AgentChatStore,
    showAgent: @escaping @MainActor () -> Void
  ) {
    self.store = store
    self.showAgent = showAgent
  }

  func perform() {
    showAgent()
    store.requestComposerFocus()
  }
}

/// Testable seam for an explicit Settings open: the tray row, the Agent chrome
/// button, the license gate and ⌘, all route here through `presentSettings()`.
///
/// Settings is a plain SwiftUI `Window` in an LSUIElement app, and the tray
/// hosts its rows in a non-activating panel. `openWindow` alone therefore put
/// Settings on screen while Codescribe stayed inactive, and the next click
/// beside it left the window under the frontmost app (Founder, 2026-09-29).
/// Settings now arrives the way an explicit Agent open does
/// (`AppDelegate.showAgent`): Codescribe becomes the active app first, then the
/// scene fronts its window as key. Opening the tray menu itself never comes
/// here — only an entry that names Settings does.
@MainActor
struct SettingsOpenAction {
  let activateApp: @MainActor () -> Void
  let openScene: @MainActor () -> Void

  func perform() {
    activateApp()
    openScene()
  }
}

extension OpenWindowAction {
  @MainActor
  func presentSettings() {
    SettingsOpenAction(
      activateApp: { NSApp.activate(ignoringOtherApps: true) },
      openScene: { self(id: SettingsView.windowID) }
    ).perform()
  }
}

/// UniFFI callbacks arrive off-main. This listener performs exactly one hop to
/// the AppDelegate-owned action and carries no recording/model payload.
final class AgentAppActionListener: CsAppActionListener, Sendable {
  private enum Action: Sendable {
    case showAgent, toggleWidget, maxApprovalsChanged, composerDictationRedirected
    case agentGesture(CsAgentGestureInput)
  }
  private let continuation: AsyncStream<Action>.Continuation
  private let consumer: Task<Void, Never>

  @MainActor
  init(
    maxApprovalsChanged: @escaping @MainActor @Sendable () async -> Void = {},
    agentGesture: @escaping @MainActor @Sendable (CsAgentGestureInput) -> Void = { _ in },
    toggleWidget: @escaping @MainActor @Sendable () -> Void = {},
    summonAgent: @escaping @MainActor @Sendable () -> Void
  ) {
    let channel = AsyncStream<Action>.makeStream()
    continuation = channel.continuation
    consumer = Task { @MainActor in
      for await action in channel.stream {
        switch action {
        case .showAgent: summonAgent()
        case .toggleWidget: toggleWidget()
        case .maxApprovalsChanged: await maxApprovalsChanged()
        case .agentGesture(let input): agentGesture(input)
        case .composerDictationRedirected:
          ComposerCaretOwnership.shared.redirectToComposerMicrophone()
        }
      }
    }
  }

  func onShowAgent() {
    continuation.yield(.showAgent)
  }

  func onToggleWidget() {
    continuation.yield(.toggleWidget)
  }

  func onMaxApprovalsChanged() {
    continuation.yield(.maxApprovalsChanged)
  }

  func onAgentGesture(input: CsAgentGestureInput) {
    continuation.yield(.agentGesture(input))
  }

  func onComposerDictationRedirected() {
    continuation.yield(.composerDictationRedirected)
  }

  func invalidate() {
    continuation.finish()
    consumer.cancel()
  }
}

/// AppKit grants one deferred Quit reply. The injected deadline lets XCTest
/// exercise both completion orders without launching or terminating NSApp.
@MainActor
final class AppTerminationCoordinator {
  private let deadline: @Sendable () async -> Void
  private var started = false
  private var replied = false
  private var deadlineTask: Task<Void, Never>?

  init(
    deadline: @escaping @Sendable () async -> Void = {
      try? await Task.sleep(for: .seconds(10))
    }
  ) {
    self.deadline = deadline
  }

  func begin(
    cleanup: @escaping @MainActor () async -> Void,
    reply: @escaping @MainActor () -> Void
  ) {
    guard !started else { return }
    started = true
    deadlineTask = Task { @MainActor in
      await deadline()
      finish(reply: reply)
    }
    Task { @MainActor in
      await cleanup()
      finish(reply: reply)
    }
  }

  private func finish(reply: @MainActor () -> Void) {
    guard !replied else { return }
    replied = true
    deadlineTask?.cancel()
    deadlineTask = nil
    reply()
  }
}

@main
struct CodescribeApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @Environment(\.openWindow) private var openWindow

  init() {
    AppPreferencesMigration.migrateIfNeeded(bundleIdentifier: Bundle.main.bundleIdentifier)
    // Before any engine: a test host must not see the live runtime.
    QualityCaptureHost.isolateFromLiveRuntime()
    if QualityCaptureHost.hidesTestWindows() {
      _ = NSApplication.shared.setActivationPolicy(.prohibited)
    }
    switch AgentBridgeCommandLine.request(arguments: CommandLine.arguments) {
    case .notRequested:
      break
    case .usage(let message):
      print(message)
      Darwin.exit(2)
    case .runtime:
      do {
        print(try RealAgentBridgeInstaller().installRuntime())
        Darwin.exit(0)
      } catch {
        print("Agent bridge installation failed: " + error.localizedDescription)
        Darwin.exit(1)
      }
    case .clients(let selected):
      // The same explicit selection act Settings performs, on a host with no window.
      do {
        print(
          AgentBridgeCommandLine.summary(
            try RealAgentBridgeInstaller().install(selectedClients: selected)))
        Darwin.exit(0)
      } catch {
        print("Agent bridge installation failed: " + error.localizedDescription)
        Darwin.exit(1)
      }
    }
    FontLoader.register()
  }

  var body: some Scene {
    settingsWindow
  }

  /// One Settings model per window presentation. The interface-language row
  /// restarts through the same AppDelegate guard as the setup wizard: bus idle,
  /// no agent turn, no recording.
  private func settingsModel() -> SettingsViewModel {
    let model = SettingsViewModel(
      engine: RealSettingsEngine(),
      agentStatus: RealAgentStatusEngine(),
      mcpAdmin: RealMCPAdminEngine(),
      hotkeys: RealHotkeysEngine(),
      licenseService: LicenseService.shared,
      configurationInvalidation: AppModel.shared.configurationInvalidation
    )
    model.onPermissionsReprobed = { _ = AppModel.shared.readiness.refresh() }
    let delegate = appDelegate
    model.onApplyInterfaceLanguage = { [weak model] beforeTermination in
      let section = model?.section ?? .creator
      try await delegate.restartForInterfaceLanguage(
        relaunch: .reopenSettings(section), beforeTermination: beforeTermination)
    }
    // Appearance applies at once through AppKit. Sheet colours observe their
    // preference directly and do not use the language-restart path.
    model.onApplyAppearance = { AppearancePreference().apply() }
    model.onNewMaxConsultation = {
      AppModel.shared.overlay.state.setMaxPreparationError(nil)
    }
    // Settings › User checks for updates through the app's one Sparkle owner.
    // No updater (the XCTest host) leaves the button disabled.
    if let updater = delegate.updater {
      model.onCheckForUpdates = { [weak updater] in updater?.checkForUpdates() }
      updater.$canCheckForUpdates.assign(to: &model.$canCheckForUpdates)
    }
    model.onOpenSetupWizard = { [weak delegate] in delegate?.presentSetupWizard() }
    return model
  }

  private var settingsWindow: some Scene {
    Window(
      AppBranding.localized(x9bus: "X9Bus Settings", codescribe: "Settings"),
      id: SettingsView.windowID
    ) {
      Group {
        if QualityCaptureHost.isRunningTests {
          TestHostScenePlaceholder()
        } else {
          SettingsView(model: settingsModel())
        }
      }
      .handlesExternalEvents(preferring: [], allowing: [])
    }
    // Lifecycle URLs are handled by AppDelegate. Without an explicit empty
    // match, SwiftUI uses its first scene as the URL fallback and reopens
    // Settings on every idle-restart attempt, including while typing.
    .handlesExternalEvents(matching: [])
    .defaultSize(width: 1000, height: 720)
    .windowResizability(.contentMinSize)
    // One unified header plane, as the Agent window has. The scene owns this
    // value: SwiftUI's toolbar bridging rewrites `NSWindow.toolbarStyle` after
    // `SettingsView.adoptHostWindow` runs, so only the scene modifier holds.
    .windowToolbarStyle(.unified)
    .commands {
      CommandGroup(replacing: .appSettings) {
        Button(AppBranding.localized(x9bus: "X9Bus Settings…", codescribe: "Settings…")) {
          openWindow.presentSettings()
        }
        .keyboardShortcut(",", modifiers: .command)
      }
      // The tray's "Setup Wizard" row went without replacement (Settings
      // already hosts the Creator tab); "Check for Updates…" moved here
      // instead, right after About — the way iTerm2's app menu places it
      // (Founder, 19 Oct 2026 recording).
      CommandGroup(after: .appInfo) {
        Divider()
        CheckForUpdatesCommand(appDelegate: appDelegate)
      }
      // ⌘M hides an adopted window straight away instead of letting AppKit
      // miniaturise it first (`DockPresence`); other windows keep the native
      // Minimize.
      CommandGroup(replacing: .windowSize) {
        Button("Minimize") { DockPresence.minimiseKeyWindow() }
          .keyboardShortcut("m", modifiers: .command)
        Button("Zoom") { NSApp.keyWindow?.performZoom(nil) }
      }
      // Edit › Undo/Redo travel the responder chain, as AppKit's own items do:
      // `-[NSWindow undo:]` asks the focused view for its undo manager. The
      // SwiftUI defaults call the window's manager directly, past every text
      // view that keeps its own history (crash and dead Cmd+Z, 2026-10-23).
      CommandGroup(replacing: .undoRedo) {
        Button("Undo") { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) }
          .keyboardShortcut("z", modifiers: .command)
        Button("Redo") { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
          .keyboardShortcut("z", modifiers: [.command, .shift])
      }
    }
  }
}

/// Reaches the single `UpdaterService` instance `AppDelegate` creates in
/// `applicationDidFinishLaunching` — never a second one. `AppDelegate`
/// publishes `updater` so this command rebuilds once launch populates it;
/// `CheckForUpdatesButton` then tracks `canCheckForUpdates` directly off that
/// instance so the item's enabled state stays live after launch.
private struct CheckForUpdatesCommand: View {
  @ObservedObject var appDelegate: AppDelegate

  var body: some View {
    if let updater = appDelegate.updater {
      CheckForUpdatesButton(updater: updater)
    } else {
      Button(
        String(
          localized: "Check for Updates…",
          comment: "App menu item that triggers a Sparkle update check")
      ) {}
      .disabled(true)
    }
  }
}

private struct CheckForUpdatesButton: View {
  @ObservedObject var updater: UpdaterService

  var body: some View {
    Button(
      String(
        localized: "Check for Updates…",
        comment: "App menu item that triggers a Sparkle update check")
    ) {
      updater.checkForUpdates()
    }
    .disabled(!updater.canCheckForUpdates)
  }
}

/// SwiftUI still creates its Window for empty XCTest content. Configure that
/// exact host window before it is ordered, without touching the live app or
/// changing the production Settings scene. AppKit keeps macOS 14 support.
private struct TestHostScenePlaceholder: NSViewRepresentable {
  func makeNSView(context: Context) -> TestHostSceneView { TestHostSceneView() }
  func updateNSView(_ nsView: TestHostSceneView, context: Context) {}
}

private final class TestHostSceneView: NSView {
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window else { return }
    window.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
    window.isRestorable = false
    window.isExcludedFromWindowsMenu = true
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
    window.orderOut(nil)
  }
}

/// What the relaunched process opens after an idle-guarded restart. The wizard
/// resumes setup where it stopped; a restart pressed in Settings (interface
/// language) reopens Settings on the section the user was in and
/// brings it to the front, so the restart reads as "the app comes back here"
/// rather than as the app vanishing under the previous window (Founder,
/// 2026-10-21). The "clear defaults" actions still relaunch plainly.
enum InterfaceLanguageRelaunch: Equatable {
  case resumeSetup
  case reopenSettings(SettingsSection)
  case plain

  static let openSettingsFlag = "--open-settings"

  /// Extra process arguments for `open --args`; empty means a plain launch.
  var launchArguments: [String] {
    switch self {
    case .resumeSetup: ["--resume-onboarding"]
    case .reopenSettings(let section): [Self.openSettingsFlag, section.rawValue]
    case .plain: []
    }
  }

  /// The section a relaunched process should open Settings on, if the
  /// arguments carry one. An unknown section name opens nothing.
  static func settingsSection(arguments: [String]) -> SettingsSection? {
    guard let flag = arguments.firstIndex(of: openSettingsFlag),
      arguments.indices.contains(flag + 1)
    else { return nil }
    return SettingsSection(rawValue: arguments[flag + 1])
  }
}

enum InterfaceLanguageRestartError: Error, Equatable {
  case busy
  case unavailable

  func message(locale: Locale) -> String {
    switch self {
    case .busy:
      return String(
        localized: LocalizedStringResource(
          "Finish recording or the Agent’s turn, then try again. Your language choice is saved.",
          locale: locale, comment: "Language restart refused while the app is busy"))
    case .unavailable:
      return String(
        localized: LocalizedStringResource(
          "X9Bus could not restart. Your language choice is saved; quit and reopen the app to apply it.",
          locale: locale, comment: "Language restart unavailable; saved preference remains valid"))
    }
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
  private static let showAgentNotification = Notification.Name("com.vetcoders.codescribe.showAgent")
  private static let notificationObject = Bundle.main.bundleIdentifier ?? "com.vetcoders.codescribe"

  private static let helpURL = URL(string: "https://github.com/vetcoders/codescribe#readme")!
  private static let privacyURL = URL(string: "https://codescribe.vetcoders.io/privacy")!
  private static let termsURL = URL(string: "https://codescribe.vetcoders.io/terms")!

  // Every core-touching handle below is `lazy` for correctness, not for launch
  // cost. The XCTest bundle uses this app as its host, so `AppDelegate` is
  // instantiated inside the test process. Stored properties are initialised at
  // *instantiation*, which happens before `applicationWillFinishLaunching` —
  // so the `Self.isRunningTests` guards on the lifecycle methods below are
  // structurally unable to stop them, no matter what they check.
  //
  // Constructed eagerly, they boot a second Rust core beside the test:
  // `AppModel.shared` builds the chat/overlay/tray engines, and
  // `TrayStatusStore.init` goes further and registers a live listener on the
  // core (`TrayStatusStore.swift:56`). That listener answers
  // `ConfigChangeBus.holdBadgeDidChange`, so a pure-logic settings unit test
  // running entirely on a mock engine drove real core work.
  //
  // Measured 2026-08-08 on this host, whole suite (317 tests), same binary
  // except for these keywords:
  //   eager   86.7 s  — of which 82.3 s is one test,
  //                     SettingsTruthTests.testHoldBadgeControlRoundTrips…,
  //                     which costs 0.009 s when run alone
  //   lazy     4.1-4.5 s  (n=4, app running or not)
  // The gap is fan-out: XCTest holds every test-case instance for the whole
  // run, so each view model an earlier test built is still a live observer
  // when this one posts. Removing the app's own core-backed observers from the
  // host is what collapses it.
  //
  // Deferring to first access costs production nothing: the earliest use is
  // `applicationDidFinishLaunching` (line ~179), already behind the guard.
  private lazy var model = AppModel.shared
  private lazy var trayStatus = TrayStatusStore()
  private let dockMenu = DockMenu()
  private lazy var hotkeys = CodescribeHotkeys()
  // Stateless bridge handles backing the tray's app-level actions (notes,
  // config paths, transcript history). Each call reads/writes live on-disk truth.
  private lazy var notes = CodescribeNotes()
  private lazy var config = CodescribeConfig()
  private lazy var threads = CodescribeThreads()
  private var agentWindow: NSWindow?
  // Strong ref to the voice-assistive delivery listener: UniFFI releases the
  // foreign callback the moment Swift drops its reference, which would silently
  // kill live voice-reply rendering. Held for the app's lifetime.
  private var voiceDeliveryListener: VoiceDeliveryListener?
  private var appActionListener: AgentAppActionListener?
  private var onDeviceFormatter: OnDeviceFormatterHost?
  private lazy var maxPermissionModel = SettingsViewModel(engine: RealSettingsEngine())
  private lazy var agentSummonAction = AgentSummonAction(
    store: model.chat,
    showAgent: { [weak self] in self?.showAgent() }
  )
  private var statusItem: NSStatusItem!
  private var statusItemPulse: Task<Void, Never>?
  private var hasUnreadAgentUpdate = false
  // Local key monitor for ⌘+ / ⌘- / ⌘0 text scaling, routed to the key window's
  // surface (overlay panel vs agent window). Held so it can be removed on quit.
  private var textScaleMonitor: Any?
  // NSWorkspace sleep/wake bridge. The observer itself only coalesces one
  // next-tick callback; the async Rust hop happens outside AppKit's callout.
  private var sleepWakeObserver: SystemSleepWakeObserver?
  private lazy var trayPanel = TrayPanel()
  private var shouldExitForDuplicate = false
  private var credentialServicesStarted = false
  private let terminationCoordinator = AppTerminationCoordinator()
  private var idleRestartCoordinator: IdleRestartCoordinator?
  // First-run onboarding wizard host. Presented at launch when the core gate
  // (`shouldShowOnboarding`) reports setup is due, and on demand from
  // Settings › Creator through `presentSetupWizard()`.
  private lazy var onboarding = OnboardingWindowController(
    engine: RealOnboardingEngine(),
    applyInterfaceLanguage: { [weak self] beforeTermination in
      guard let self else { throw InterfaceLanguageRestartError.unavailable }
      try await self.restartForInterfaceLanguage(
        relaunch: .resumeSetup, beforeTermination: beforeTermination)
    }
  )
  private var languageRestartProcess: Process?
  private var languageRestartLease: FileHandle?
  // Sparkle update channel. Created in didFinishLaunching (after the
  // duplicate-instance/test-host guard) so the XCTest host never starts a
  /// Re-open the setup wizard on demand. Unlike `presentIfNeeded()` (launch
  /// gate), `present()` always fronts the window — resume when onboarding is
  /// still due, or re-run from Welcome after completion.
  func presentSetupWizard() {
    onboarding.present()
  }

  // scheduled updater alongside the live app. Published so the app menu's
  // "Check for Updates…" command (CodescribeApp.settingsWindow) rebuilds once
  // launch populates it; Settings › User reads it for its own button. The
  // buttons track the instance's `canCheckForUpdates` directly rather than
  // through this delegate.
  @Published private(set) var updater: UpdaterService?
  private let vocabularyAB = VocabularyABAction()

  /// True when the process is the XCTest host, not a user launch. The unit-test
  /// runner reuses this app as its host: without this gate the duplicate-instance
  /// check would `terminate` the runner whenever the real app is running, and
  /// the host would start hotkeys + engine prewarm alongside the live instance
  /// (fighting it for the CGEventTap and the microphone).
  private static let isRunningTests = QualityCaptureHost.isRunningTests

  func applicationWillFinishLaunching(_ notification: Notification) {
    guard !Self.isRunningTests, Self.isDuplicateInstance else { return }
    shouldExitForDuplicate = true
    DistributedNotificationCenter.default().postNotificationName(
      Self.showAgentNotification,
      object: Self.notificationObject,
      userInfo: nil,
      deliverImmediately: true
    )
    NSApp.terminate(nil)
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    guard !Self.isRunningTests, !shouldExitForDuplicate else { return }
    for url in urls {
      if url.scheme == "codescribe", url.host == "restart-if-idle" {
        Task { @MainActor [weak self] in await self?.idleRestartCoordinator?.handle(url) }
        continue
      }
      vocabularyAB.receive(url, labEnabled: DictationOverlayGate.isLabModeOn())
    }
  }

  func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

  /// A reopen — Dock icon click, `open -a`, a Finder or Spotlight launch of the
  /// already running app — presents nothing. Left unhandled, SwiftUI answers a
  /// reopen by presenting a window scene, and the only one here is the Settings
  /// `Window`: a scratch probe on 2026-09-29 (accessory app, one `Window`
  /// scene, `kAEReopenApplication` sent to itself) got the closed window back
  /// on screen, and returning false kept it closed. Settings opens only from an
  /// explicit entry (`OpenWindowAction.presentSettings`).
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool)
    -> Bool
  {
    false
  }

  /// The Dock menu offers the tray panel's four primary actions above the
  /// Show All Windows / Hide / Quit items AppKit appends (Founder, 2026-10-14:
  /// Agent, the widget, the microphone and Settings straight from the Dock).
  /// AppKit asks on every Dock click, so the dictation wording follows the
  /// state at that moment.
  func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    guard !Self.isRunningTests else { return nil }
    let tray = model.tray
    let state = DockMenuState(
      agentAvailable: tray.agentAvailable,
      isStartingDictation: tray.isStartingDictation,
      isRecording: tray.isRecording,
      assistiveRecording: trayStatus.status.assistive,
      startInAssistive: tray.startInAssistive)
    return dockMenu.menu(
      for: state,
      handlers: [
        .agent: { [weak self] in self?.showAgent() },
        .widget: { [weak self] in self?.model.overlay.showWidget() },
        .dictation: { [weak self] in self?.model.tray.toggleDictation() },
        .settings: { [weak self] in self?.presentSettingsFromDock() },
      ])
  }

  /// Settings is a SwiftUI `Window` scene that opens only through
  /// `OpenWindowAction.presentSettings`, an environment action the Dock menu
  /// cannot reach. The ⌘, command in the main menu performs exactly that
  /// action, so the Dock entry performs the command item instead of growing a
  /// second opening path.
  @discardableResult
  private func presentSettingsFromDock() -> Bool {
    let items = (NSApp.mainMenu?.items ?? []).compactMap(\.submenu).flatMap(\.items)
    guard
      let item = items.first(where: {
        $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == [.command]
      }),
      let menu = item.menu
    else {
      appLogger.error("dock_settings: the ⌘, Settings command is not in the main menu")
      return false
    }
    menu.performActionForItem(at: menu.index(of: item))
    return true
  }

  /// After a restart pressed in Settings, reopen Settings on the same section.
  /// The ⌘, command item appears once SwiftUI has built the main menu, which
  /// can be a tick after launch, so the open retries briefly instead of
  /// assuming the menu is ready.
  private func reopenSettingsAfterRelaunch(_ section: SettingsSection, attempt: Int = 0) {
    SettingsDeepLink.shared.present(section)
    guard !presentSettingsFromDock() else { return }
    guard attempt < 10 else {
      appLogger.error(
        "relaunch_settings: gave up reopening Settings › \(section.rawValue, privacy: .public)")
      return
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
      self?.reopenSettingsAfterRelaunch(section, attempt: attempt + 1)
    }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    guard !shouldExitForDuplicate, !Self.isRunningTests else { return }
    model.recordingMedia.start(observing: model.overlay.state)
    // Light, dark or system, before the first window resolves a colour.
    AppearancePreference().apply()
    // Honour the persisted "Show Dock Icon" toggle at launch. LSUIElement
    // makes us an accessory by default; promote to .regular when enabled so
    // the launch state matches the tray toggle.
    let trayToggles = config.trayToggles()
    DockPresence.apply(showDockIcon: trayToggles.showDockIcon)

    // Diagnostic log beside codescribe.log in the high-churn folder: the
    // presentation ledger persists here because unified-log debug entries do
    // not survive.
    let diagnostic = DiagnosticLog.install(churnDirectory: config.churnDir())
    let launchInfo = Bundle.main.infoDictionary ?? [:]
    let launchCommit = launchInfo["CSBuildCommit"] as? String ?? "dev"
    let launchVersion = launchInfo["CFBundleShortVersionString"] as? String ?? "unknown"
    diagnostic.append(
      category: "launch",
      "build=\(launchCommit) pid=\(ProcessInfo.processInfo.processIdentifier) version=\(launchVersion)"
    )
    OverlayPresentationTrace.shared.diagnosticSink = diagnostic

    do {
      let runtime = try startApplicationRuntime()
      appLogger.info(
        "Application runtime started with \(runtime.workerCount, privacy: .public) workers: \(runtime.workerNames.joined(separator: ","), privacy: .public)"
      )
    } catch {
      appLogger.fault(
        "Application runtime failed to start: \(error.localizedDescription, privacy: .public)")
      NSApp.terminate(nil)
      return
    }

    Task { @MainActor in
      let detail = await Task.detached(priority: .utility) {
        RealAgentBridgeInstaller().synchronizeManagedPayload()
      }.value
      appLogger.info("\(detail, privacy: .public)")
      SettingsViewModel.recordAgentBridgeLaunchSynchronization(detail)
    }

    DistributedNotificationCenter.default().addObserver(
      self,
      selector: #selector(showAgentFromExternalLaunch),
      name: Self.showAgentNotification,
      object: Self.notificationObject,
      suspensionBehavior: .deliverImmediately
    )

    trayPanel.onDismiss = { [weak self] in self?.model.tray.collapseDisclosures() }

    model.tray.onIntent = { intent in
      switch intent {
      case .openChat:
        self.showAgent()
      case .openWidget:
        self.trayPanel.dismiss()
        self.model.overlay.showWidget()
      case .revealChat:
        self.revealAgentForDelivery()
      case .closeTray:
        self.trayPanel.dismiss()
      }
    }
    model.tray.onDictationStartRequested = { [model] in
      model.overlay.prepareForRecordingStart()
      model.overlay.showForRecording()
    }
    updater = UpdaterService()
    wireTrayActions()
    installStatusItem()
    installTextScaleMonitor()
    registerAppActions()
    registerOnDeviceFormatter()
    startHotkeys()
    installSystemSleepWakeObserver()
    registerVoiceDelivery()
    prepareTranscriptHistoryStorage()
    prepareMaxConsultation()
    prewarmRecordingController()
    // The tray row and the overlay chip must be truthful before the first take.
    model.readiness.refresh()
    do {
      idleRestartCoordinator = try IdleRestartCoordinator(
        root: URL(fileURLWithPath: hotkeys.idleRestartDirectory()),
        acquireLease: { try await RealAgentBridgeInstaller.acquireIdleLanguageRestartLease() },
        reserveCapture: { [hotkeys] in try hotkeys.reserveIdleRestart() },
        founderComposing: { [model] in model.overlay.state.founderComposing },
        terminate: {
          // The coordinator already runs its final check and reservation from
          // the run loop, outside the async job. Do not queue another gap.
          NSApp.terminate(nil)
        })
    } catch {
      appLogger.error("Idle restart capability unavailable: \(error.localizedDescription)")
    }
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(onboardingWindowWillClose),
      name: NSWindow.willCloseNotification,
      object: nil
    )
    // Show the first-run wizard on top of the freshly-installed tray when the
    // core reports onboarding is still due (no setup_done marker, or a stale
    // one invalidated because a required permission is missing).
    if CommandLine.arguments.contains("--resume-onboarding") {
      onboarding.present()
    } else if config.shouldShowOnboarding() {
      onboarding.present()
    } else {
      restoreCredentialBackedServices()
      // Completed installs retain their launch permission repair. First-run
      // permission prompts belong to the wizard's explained chapter.
      ensureSpeechRecognitionAtLaunch()
      if let section = InterfaceLanguageRelaunch.settingsSection(arguments: CommandLine.arguments) {
        DispatchQueue.main.async { [weak self] in self?.reopenSettingsAfterRelaunch(section) }
      }
    }
  }

  @objc private func onboardingWindowWillClose(_ notification: Notification) {
    guard let window = notification.object as? NSWindow,
      window.contentViewController is NSHostingController<OnboardingView>
    else { return }
    // Finish writes the core completion marker before closing this window.
    // Closing an unfinished wizard leaves that gate closed to credential I/O.
    restoreCredentialBackedServices()
  }

  private func restoreCredentialBackedServices() {
    guard !Self.isRunningTests, !shouldExitForDuplicate, !credentialServicesStarted,
      !config.shouldShowOnboarding()
    else { return }
    credentialServicesStarted = true
    LicenseService.shared.refresh()
    Task { @MainActor in
      do {
        // Reuse the provider step's credential I/O and canonical loader. Later
        // chat/tray snapshots see this bundle without opening Keychain again.
        _ = try await ProviderCredentialIO.perform {
          try CodescribeConfig().providerAccessSnapshot()
        }
      } catch {
        // The explained provider/auth surface owns errors and explicit retry.
        appLogger.error("Saved provider access could not be restored after setup")
      }
    }
  }

  /// Prompt Speech Recognition while undetermined so Apple live dictation can
  /// start on first hotkey without a Settings detour. Denied/restricted is a
  /// no-op here — Settings › Dictation surfaces the deep link.
  ///
  /// Accessory (LSUIElement) apps often fail to surface TCC dialogs unless the
  /// process is briefly activation-eligible — promote to regular for the
  /// request window, then restore the dock policy.
  private func ensureSpeechRecognitionAtLaunch() {
    let speechRecognition = NativePermissionProbe().speechRecognitionState()
    guard speechRecognition == .notDetermined else {
      appLogger.info(
        "Speech Recognition at launch already \(String(describing: speechRecognition), privacy: .public)"
      )
      return
    }
    let priorPolicy = NSApp.activationPolicy()
    if priorPolicy == .accessory {
      DockPresence.apply(showDockIcon: true)
    }
    NSApp.activate(ignoringOtherApps: true)
    Task { @MainActor [weak self] in
      let state = await SpeechRecognitionPermission.request()
      guard let self else { return }
      if priorPolicy == .accessory {
        // Restore accessory only when the user has not enabled Dock icon.
        if !self.config.trayToggles().showDockIcon {
          DockPresence.apply(showDockIcon: false)
        }
      }
      appLogger.info(
        "Speech Recognition at launch → \(String(describing: state), privacy: .public)")
    }
  }

  /// Bind the tray's app-level action closures (Help / About / Notes /
  /// Diagnostics) to real behaviour. Navigation intents are wired separately via
  /// `onIntent`; these are the non-navigation actions the tray view invokes.
  private func wireTrayActions() {
    model.tray.onAbout = {
      NSApp.activate(ignoringOtherApps: true)
      // Build provenance in the standard About panel (Pensieve-style):
      // version/build come from Info.plist keys stamped by scripts/build-app.sh;
      // commit + built-at land in the credits block below them. Privacy /
      // Terms links open the public trust pages (MoR buyer requirement).
      let info = Bundle.main.infoDictionary ?? [:]
      let commit = info["CSBuildCommit"] as? String ?? "dev"
      let builtAt = info["CSBuiltAt"] as? String ?? "unknown"
      let mono: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
        .foregroundColor: NSColor.secondaryLabelColor,
      ]
      let tagline =
        String(
          localized: "Voice orchestration for your agent fleet.",
          comment: "About panel: the product descriptor under the name X9Bus") + "\n\n"
      let provenance =
        String(
          localized: "Commit: \(commit)",
          comment: "About panel provenance line; %@ is the source commit of this build"
        ) + "\n"
        + String(
          localized: "Built: \(builtAt)",
          comment: "About panel provenance line; %@ is the build timestamp"
        ) + "\n\n"
      let credits = NSMutableAttributedString(
        string: tagline,
        attributes: [
          .font: NSFont.systemFont(ofSize: 12, weight: .medium),
          .foregroundColor: NSColor.labelColor,
        ])
      credits.append(NSAttributedString(string: provenance, attributes: mono))
      let privacy = NSAttributedString(
        string: String(
          localized: "Privacy Policy",
          comment: "About panel link to the public privacy page"),
        attributes: mono.merging([.link: Self.privacyURL]) { _, new in new }
      )
      let terms = NSAttributedString(
        string: String(
          localized: "Terms of Use & EULA",
          comment: "About panel link to the public terms page; EULA = end-user licence agreement"),
        attributes: mono.merging([.link: Self.termsURL]) { _, new in new }
      )
      credits.append(privacy)
      credits.append(NSAttributedString(string: "\n", attributes: mono))
      credits.append(terms)
      var aboutOptions: [NSApplication.AboutPanelOptionKey: Any] = [
        .applicationName: AppBranding.productName(),
        .credits: credits,
        .version: info["CSBuildNumber"] as? String ?? "unknown",
      ]
      let aboutIcon =
        AppBranding.isX9bus()
        ? NSApp.applicationIconImage
        : NSImage(named: "MenuBarIcon")
      if let aboutIcon { aboutOptions[.applicationIcon] = aboutIcon }
      NSApp.orderFrontStandardAboutPanel(options: aboutOptions)
    }
    model.tray.onHelp = {
      NSWorkspace.shared.open(Self.helpURL)
    }
    // ── Notes ──
    model.tray.onOpenNotesFolder = { [notes] in
      NSWorkspace.shared.open(URL(fileURLWithPath: notes.notesDir()))
    }
    model.tray.onOpenTodayNote = { [notes] in
      let path = notes.todayNotePath()
      if FileManager.default.fileExists(atPath: path) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
      } else {
        // No note captured today yet — reveal the notes folder instead.
        NSWorkspace.shared.open(URL(fileURLWithPath: notes.notesDir()))
      }
    }
    // One-shot: append the most recent transcript to the daily note. No paste
    // — Notes is a brain-dump destination. Result is surfaced in the popover
    // (and the bridge's OS toast) so the action is never a silent no-op.
    model.tray.onSaveLastTranscript = { [weak self, notes, threads, model] in
      let text = Self.latestTranscriptText(threads) ?? ""
      let emptyMessage = String(
        localized: "No transcript to save",
        comment: "Tray banner: there is no recent transcript to append to the daily note")
      self?.saveToNote(tray: model.tray, emptyMessage: emptyMessage) {
        try notes.saveText(text: text)
      }
    }
    // One-shot: capture the current selection into the daily note. The tray
    // popover steals key focus and SwiftUI `Text.textSelection` doesn't expose
    // `AXSelectedText`, so the system-wide AX read can't see a selection made
    // in our own agent window — harvest it from that window's responder chain
    // first, then fall back to the AX/clipboard path for other apps.
    model.tray.onSaveSelection = { [weak self, notes, model] in
      guard let self else { return }
      let emptyMessage = String(
        localized: "No text selected",
        comment: "Tray banner: no selection was found to append to the daily note")
      self.saveToNote(tray: model.tray, emptyMessage: emptyMessage) {
        if let own = self.harvestAgentWindowSelection() {
          notesLog.info(
            "save selection: harvested \(own.count, privacy: .public) chars from agent window")
          return try notes.saveText(text: own)
        }
        notesLog.info("save selection: no own-window selection; trying AX/clipboard path")
        return try notes.saveSelection()
      }
    }

    // ── Diagnostics ──
    model.tray.onOpenLogFolder = { [config] in
      // stream.log + .env + notes/transcriptions all live under the data dir.
      NSWorkspace.shared.open(URL(fileURLWithPath: config.configDir()))
    }
    model.tray.onCopyDebugInfo = { [config, notes, hotkeys] in
      Task { @MainActor in
        let recording = await hotkeys.isRecording()
        let settings: CsSettings?
        do {
          settings = try config.loadDiagnosticSettings()
        } catch {
          // Report unavailability, not raw errors or invented default values.
          settings = nil
        }
        let text = codescribeDebugInfo(
          build: .current(), osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
          recording: recording, settings: settings, lastServing: currentServingVerdict(),
          settingsFile: config.settingsFilePath(), dataDirectory: config.configDir(),
          notesDirectory: notes.notesDir()
        )
        // Diagnostic metadata, not user content: copy the report verbatim.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
      }
    }
  }

  /// Text of the most recent transcript artifact, mirroring the tray engine's
  /// `latestTranscriptText` (newest history entry → its file contents).
  private static func latestTranscriptText(_ threads: CodescribeThreads) -> String? {
    // Skip failure / no-speech markers so "Save last transcript" never writes a
    // "failed" placeholder into the daily note (see RealTrayEngine).
    guard
      let path = threads.recentHistory(limit: 32)
        .first(where: { $0.kind.isCopyableTranscript })?.path
    else { return nil }
    return try? threads.readHistoryText(path: path)
  }

  /// Run a Notes save and reflect the outcome in the still-open popover. The
  /// bridge returns the saved payload (non-nil) on success, nil when there was
  /// nothing to save, and throws on a write error — every branch gets a banner
  /// so the action is fail-loud, never a silent no-op.
  private func saveToNote(
    tray: TrayViewModel,
    emptyMessage: String,
    _ perform: () throws -> String?
  ) {
    do {
      let saved = try perform()
      if let saved, !saved.isEmpty {
        notesLog.info("note saved (\(saved.count, privacy: .public) chars)")
        tray.showNoteStatus(
          .init(
            kind: .success,
            message: String(
              localized: "Saved to daily note",
              comment: "Tray banner: the text was appended to today's note")))
      } else {
        notesLog.info("note save: nothing to save")
        tray.showNoteStatus(.init(kind: .failure, message: emptyMessage))
      }
    } catch {
      notesLog.error("note save failed: \(error.localizedDescription, privacy: .public)")
      tray.showNoteStatus(
        .init(
          kind: .failure,
          message: String(
            localized: "Could not save note",
            comment: "Tray banner: writing the daily note failed")))
    }
  }

  /// Best-effort harvest of the live text selection from our own agent window.
  ///
  /// The system-wide AX read used by the bridge can't see it: the tray popover
  /// has stolen key focus and SwiftUI `Text.textSelection` doesn't expose
  /// `AXSelectedText`. Instead we ask the agent window's responder chain to
  /// `copy:`, snapshotting and restoring the real pasteboard so the user's
  /// clipboard is left untouched. Returns nil when the window is absent/hidden
  /// or holds no selection (a `copy:` on an empty selection leaves the
  /// pasteboard `changeCount` unmoved).
  private func harvestAgentWindowSelection() -> String? {
    guard let window = agentWindow, window.isVisible else {
      notesLog.info("harvest: no visible agent window")
      return nil
    }
    let pasteboard = NSPasteboard.general
    let changeCountBefore = pasteboard.changeCount
    // Snapshot the ENTIRE pasteboard (every item, every type) so restoring it
    // can't clobber images/files the user had copied — a string-only snapshot
    // would drop them. Items read from the pasteboard are owned by it, so each
    // is deep-copied into a fresh NSPasteboardItem before we overwrite them.
    let savedItems: [NSPasteboardItem] = (pasteboard.pasteboardItems ?? []).map { item in
      let copy = NSPasteboardItem()
      for type in item.types {
        if let data = item.data(forType: type) {
          copy.setData(data, forType: type)
        }
      }
      return copy
    }

    let handled =
      window.firstResponder?
      .tryToPerform(#selector(NSText.copy(_:)), with: nil) ?? false
    guard handled, pasteboard.changeCount != changeCountBefore else {
      notesLog.info("harvest: responder copy produced no selection")
      return nil
    }

    let harvested = pasteboard.string(forType: .string)?
      .trimmingCharacters(in: .whitespacesAndNewlines)

    // Restore the user's full clipboard — Save selection must not clobber it.
    pasteboard.clearContents()
    if !savedItems.isEmpty { pasteboard.writeObjects(savedItems) }

    guard let harvested, !harvested.isEmpty else { return nil }
    return harvested
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard !shouldExitForDuplicate, !Self.isRunningTests else { return .terminateNow }
    terminationCoordinator.begin(
      cleanup: { [weak self] in await self?.shutdownForTermination() },
      reply: { sender.reply(toApplicationShouldTerminate: true) }
    )
    return .terminateLater
  }

  func restartForInterfaceLanguage(
    relaunch: InterfaceLanguageRelaunch, beforeTermination: @MainActor () -> Void
  ) async throws {
    guard languageRestartProcess == nil else { throw InterfaceLanguageRestartError.unavailable }
    let lease = try await RealAgentBridgeInstaller.acquireIdleLanguageRestartLease()
    guard !(await hotkeys.isRecording()) else { throw InterfaceLanguageRestartError.busy }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    // Values are positional arguments, never interpolated shell source. Wait
    // for normal AppDelegate cleanup and exit before LaunchServices opens us.
    process.arguments =
      [
        "-c", Self.languageRelaunchScript, "codescribe-language-restart",
        String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundleURL.path,
      ] + relaunch.launchArguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    languageRestartProcess = process
    languageRestartLease = lease
    beforeTermination()
    // `terminate:` spins a nested event loop until the deferred Quit reply.
    // This method runs inside a MainActor job (the wizard's advance task), and
    // a nested loop started from a main-queue job cannot run other main-queue
    // jobs, so the cleanup and deadline tasks behind that reply would never
    // execute and the app would sit in `terminate:` forever (2026-10-05).
    // Leave the job first: the run loop itself calls `terminate:` next tick.
    RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
  }

  /// `$1` old PID, `$2` bundle path, `$3…` process arguments for the relaunch
  /// (none for a plain launch). `open` gets `--args` only when there are some.
  static let languageRelaunchScript = """
    count=0
    while /bin/kill -0 "$1" 2>/dev/null; do
      count=$((count + 1))
      [ "$count" -lt 240 ] || exit 1
      /bin/sleep 0.25
    done
    bundle="$2"
    shift 2
    if [ "$#" -gt 0 ]; then
      exec /usr/bin/open "$bundle" --args "$@"
    fi
    exec /usr/bin/open "$bundle"
    """

  private func shutdownForTermination() async {
    // The launch guards in applicationShouldTerminate keep the XCTest host
    // from constructing a bridge here solely to stop it at teardown.
    let voiceStop = Task { await VoiceLabRuntime.shared.stopOwnedProcess() }
    let mediaStop = Task { await model.recordingMedia.stop() }
    idleRestartCoordinator?.invalidate()
    trayPanel.dismiss()
    model.chat.invalidate()
    model.overlay.stopIntercomPresentation()
    appActionListener?.invalidate()
    voiceDeliveryListener?.invalidate()
    trayStatus.invalidate()
    sleepWakeObserver?.invalidate()
    sleepWakeObserver = nil
    if let textScaleMonitor { NSEvent.removeMonitor(textScaleMonitor) }
    DistributedNotificationCenter.default().removeObserver(self)
    // UniFFI stop calls are synchronous. Keep them off the main actor so the
    // ten-second AppKit reply deadline can fire even if a native stop stalls.
    let hotkeyRuntime = hotkeys
    let nativeStop = Task.detached { [hotkeyRuntime] in
      hotkeyRuntime.stop()
      do {
        let runtime = try shutdownApplicationRuntime()
        appLogger.info(
          "Application runtime stopped with \(runtime.activeTasks, privacy: .public) owned tasks and \(runtime.stoppedWorkerNames.count, privacy: .public) stopped workers"
        )
      } catch {
        appLogger.error(
          "Application runtime shutdown failed: \(error.localizedDescription, privacy: .public)"
        )
      }
    }
    await nativeStop.value
    await voiceStop.value
    await mediaStop.value
  }

  /// Bind the active recorder to the real host power lifecycle.
  ///
  /// The observer is object-scoped and coalesced. This closure runs on the
  /// following main-queue tick and only launches the non-creating bridge
  /// query; the provider transition happens in the Rust session loop.
  private func installSystemSleepWakeObserver() {
    let observer = SystemSleepWakeObserver { [weak self] in
      Task { [weak self] in
        guard let self else { return }
        let reachedActiveRecorder = await self.hotkeys.noteSleepWake()
        appLogger.info(
          "Host sleep/wake boundary forwarded to active recorder: \(reachedActiveRecorder, privacy: .public)"
        )
      }
    }
    sleepWakeObserver = observer
    observer.start()
  }

  // MARK: - Text scaling (⌘+ / ⌘- / ⌘0)

  /// Install one local key monitor that routes text-scale shortcuts to the SURFACE
  /// under focus: the key window decides which scale you adjust. Handled events are
  /// swallowed (return nil); anything else passes through untouched.
  private func installTextScaleMonitor() {
    textScaleMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self else { return event }
      let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      // Require ⌘ with no other command modifiers; Shift is allowed because
      // "+" is Shift-"=" on most layouts.
      guard flags.contains(.command),
        !flags.contains(.option), !flags.contains(.control),
        let controller = self.textScaleController(for: NSApp.keyWindow)
      else {
        return event
      }
      switch event.charactersIgnoringModifiers {
      case "+", "=":
        controller.increase()
        return nil
      case "-", "_":
        controller.decrease()
        return nil
      case "0":
        controller.reset()
        return nil
      default: return event
      }
    }
  }

  /// The text-scale controller for a window, or nil when the key window is not a
  /// scalable surface (Settings, tray popover, panels). The overlay is discriminated
  /// by its `FloatingOverlayPanel` type; the chat by identity.
  private func textScaleController(for window: NSWindow?) -> TextScaleController? {
    guard let window else { return nil }
    if window is FloatingOverlayPanel { return model.overlay.textScale }
    if window is OverlayIntercomPanel { return model.overlay.intercomTextScale }
    if window == agentWindow { return model.chatTextScale }
    return nil
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  private func installStatusItem() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    if let button = item.button {
      button.imagePosition = .imageOnly
      button.title = ""
      button.action = #selector(toggleTray)
      button.target = self
    }
    statusItem = item
    model.readiness.onChange = { [weak self] in self?.applyStatusItemStatus() }
    trayStatus.onChange = { [weak self] status in
      guard let self else { return }
      self.model.overlay.handleIndicatorModeChange(status.indicatorMode)
      self.applyStatusItemStatus()
    }
    applyStatusItemStatus()
  }

  private func applyStatusItemStatus() {
    guard let button = statusItem?.button else { return }
    // The glyph never changes with status. Idle and settled states stay a
    // template image, including the corner indicator. Listening and processing
    // color that indicator.
    // Unread replies stay in the tooltip.
    button.imagePosition = .imageOnly
    button.title = ""
    // While takes cannot be transcribed a warning symbol stands beside the
    // mark, also during a recording: that take is the one at risk. It is a
    // monochrome shape, so it cannot be read as the yellow silence dot, and
    // the mark and its dot stay as they are. The tray row names the cause and
    // is the action.
    let activityDot = trayStatus.menuBarDotColor.map(NSColor.init)
    let needsAttention = model.readiness.isBlocked
    if let base = statusItemImage() {
      button.image = MenuBarStatusImage.make(
        base: base,
        dot: activityDot,
        rim: trayStatus.menuBarDotRim.map(NSColor.init),
        warning: needsAttention
      )
    } else {
      button.image = nil
    }
    syncStatusItemPulse()
    button.contentTintColor = nil
    // The tray status owns the tooltip; readiness is one of its inputs, so a
    // hotkey conflict, an error or thermal throttling stays named beside it.
    let tooltip = trayStatus.menuBarTooltip(
      transcriptionBlocker: model.readiness.blockedCode.map {
        AdmissionRefusalCopy.unavailableHeadline(code: $0)
      })
    button.toolTip =
      hasUnreadAgentUpdate
      ? String(
        localized: "\(tooltip) - Agent reply ready",
        comment: "Menu bar tooltip while an unread agent reply waits; %@ is the status tooltip")
      : tooltip
    // The glyph and its dot carry no text; assistive tech reads the same
    // phrase, so the warning is never color alone.
    button.setAccessibilityLabel(button.toolTip)
  }

  /// Owed Agent words pulse the glyph's dot like the pointer dot: opacity
  /// 0.4–1.0 on a ~1.3 s sine, repainted only while the pulse is due.
  private func syncStatusItemPulse() {
    guard trayStatus.menuBarDotPulses else {
      statusItemPulse?.cancel()
      statusItemPulse = nil
      return
    }
    guard statusItemPulse == nil else { return }
    statusItemPulse = Task { @MainActor [weak self] in
      var phase = 0.0
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        guard let self else { return }
        // State can change during the sleep. A loop that ends on its own
        // clears its handle, so the next sync can start a new one.
        guard
          self.trayStatus.menuBarDotPulses,
          let button = self.statusItem?.button,
          let base = self.statusItemImage(),
          let dot = self.trayStatus.menuBarDotColor
        else {
          self.statusItemPulse = nil
          return
        }
        phase += 0.5
        // Each pulse frame keeps the readiness warning beside the mark.
        button.image = MenuBarStatusImage.make(
          base: base,
          dot: NSColor(dot).withAlphaComponent(0.7 + 0.3 * sin(phase)),
          warning: self.model.readiness.isBlocked
        )
      }
    }
  }

  private func statusItemImage() -> NSImage? {
    let image: NSImage?
    if AppBranding.isX9bus() {
      // X9Bus uses the exact bundle icon in both visible locations; keep its
      // colors when the activity dot is composited in the corner.
      image = NSApp.applicationIconImage.copy() as? NSImage
      image?.size = NSSize(width: 18, height: 18)
      image?.isTemplate = false
    } else {
      // Preserve Codescribe's template glyph and native menu-bar tinting.
      image = NSImage(named: "MenuBarIcon")
      image?.isTemplate = true
    }
    return image
  }

  private func ensureAgentWindow() -> NSWindow {
    if let agentWindow { return agentWindow }
    // Wrap in TextScaleRoot so ⌘+/-/0 on the chat window scale the message
    // bodies + composer via `\.csTextScale`, independently of the overlay.
    let root = TextScaleRoot(controller: model.chatTextScale) {
      AgentChatView(store: model.chat, maxPermissions: maxPermissionModel)
    }
    let hosting = NSHostingController(rootView: root)
    hosting.sizingOptions = []
    let window = AgentWindowChrome.makeWindow(content: hosting)
    window.center()
    agentWindow = window
    return window
  }

  /// Show the agent chat window.
  /// - Parameter activating: when true (tray/menu/summon), steal focus. When
  ///   false (voice TurnStarted / end-of-turn fallback), order front without
  ///   `NSApp.activate` so the user's frontmost app stays frontmost.
  private func showAgent(activating: Bool = true) {
    let window = ensureAgentWindow()
    let revealIntent = AgentRevealPolicy.intent(activating: activating)
    let shouldActivate = AgentRevealPolicy.shouldActivate(for: revealIntent)
    // Keep Space-join behavior even if the window was created earlier on an
    // older build of this method before collectionBehavior was set.
    window.collectionBehavior.formUnion([.moveToActiveSpace, .fullScreenAuxiliary])
    if shouldActivate {
      hasUnreadAgentUpdate = false
      applyStatusItemStatus()
      NSApp.activate(ignoringOtherApps: true)
      window.makeKeyAndOrderFront(nil)
      appLogger.info(
        "w10a_agent_show activating=true isVisible=\(window.isVisible, privacy: .public)"
      )
    } else if AgentRevealPolicy.shouldReorderEvenIfVisible(for: revealIntent) {
      // Passive path: always re-order. Early-return on isVisible alone hid
      // windows that were "visible" on another Space or occluded, so live
      // voice turns never painted until the activating end-of-turn open.
      hasUnreadAgentUpdate = true
      applyStatusItemStatus()
      window.orderFrontRegardless()
      appLogger.info(
        "w10a_agent_show activating=false isVisible=\(window.isVisible, privacy: .public) isKey=\(window.isKeyWindow, privacy: .public)"
      )
    }
  }

  /// Passive reveal for voice→agent delivery. Must never call NSApp.activate.
  /// Structured log line is the runtime receipt anchor: reveal_ts < done_ts.
  private func revealAgentForDelivery() {
    appLogger.info("w10a_reveal_begin")
    showAgent(activating: false)
    appLogger.info("w10a_reveal_done")
  }

  private func showTray() {
    guard let button = statusItem.button else { return }
    trayPanel.present(from: button) {
      TrayMenuView(viewModel: model.tray, trayStatus: trayStatus)
    }
  }

  @objc private func toggleTray() {
    if trayPanel.isVisible {
      trayPanel.dismiss()
    } else {
      showTray()
    }
  }

  @objc private func showAgentFromExternalLaunch() {
    showAgent()
  }

  /// Wire the voice-assistive agent reply stream into the chat window. The
  /// hotkey / hands-off send path streams the reply from the core runtime; this
  /// listener renders those events live (opening the chat window on turn start).
  /// Registration is process-global on the bridge side, so it stands independent
  /// of the `hotkeys.start()` Task above.
  private func registerVoiceDelivery() {
    let listener = VoiceDeliveryListener(store: model.chat) { [weak self] in
      self?.revealAgentForDelivery()
    }
    voiceDeliveryListener = listener
    hotkeys.setAgentDeliveryListener(listener: listener)
  }

  private func registerAppActions() {
    let action = agentSummonAction
    let listener = AgentAppActionListener(
      maxApprovalsChanged: { [weak self] in
        guard let self else { return }
        await self.maxPermissionModel.refreshMaxToolApprovals()
        if !self.maxPermissionModel.maxToolApprovals.isEmpty
          || self.maxPermissionModel.maxApprovalError != nil
        {
          self.showAgent(activating: false)
        }
      },
      agentGesture: { [weak self] input in
        self?.model.overlay.handleAgentGesture(input)
      },
      toggleWidget: { [weak self] in
        self?.model.overlay.toggleWidget()
        appLogger.info("Widget toggle command handled")
      },
      summonAgent: { [weak action] in
        action?.perform()
        appLogger.info("Agent summon command handled: window fronted and composer focus requested")
      }
    )
    appActionListener = listener
    hotkeys.setAppActionListener(listener: listener)
  }

  private func registerOnDeviceFormatter() {
    let formatter = OnDeviceFormatterHost()
    onDeviceFormatter = formatter
    hotkeys.setOnDeviceFormatter(formatter: formatter)
  }

  private func startHotkeys() {
    Task { [hotkeys] in
      do {
        try await hotkeys.start()
        appLogger.info("Codescribe hotkeys active: \(hotkeys.isActive(), privacy: .public)")
      } catch {
        appLogger.error(
          "Codescribe hotkeys unavailable: \(String(describing: error), privacy: .public)")
      }
    }
  }

  private func prepareMaxConsultation() {
    // Independent of STT warmup: local consultation recovery must not wait for
    // model loading or for the first formatting request. The Rust owner treats
    // retained instructions only as reference data and offers no tools.
    Task { [hotkeys, model] in
      do {
        let readiness = try await hotkeys.prepareMaxConsultation()
        model.overlay.state.setMaxPreparationError(nil)
        switch readiness {
        case .disabled: break
        case .storedChain: appLogger.info("Codescribe Max startup Responses chain ready")
        case .replayOnly:
          appLogger.info("Codescribe Max provider ready; protocol uses full-history replay")
        }
      } catch {
        model.overlay.state.setMaxPreparationError(error.userFacingMessage)
        appLogger.error(
          "Codescribe Max preparation requires attention: \(String(describing: error), privacy: .public)"
        )
      }
    }
  }

  private func prepareTranscriptHistoryStorage() {
    Task { [model] in
      do {
        let recovered = try await prepareTranscriptStorage()
        model.overlay.state.setTranscriptStorageError(nil)
        appLogger.info("Codescribe transcript storage ready; device recovery: \(recovered)")
      } catch {
        model.overlay.state.setTranscriptStorageError(error.userFacingMessage)
        appLogger.error(
          "Codescribe transcript storage preparation failed: \(String(describing: error), privacy: .public)"
        )
      }
    }
  }

  private func prewarmRecordingController() {
    Task { [hotkeys] in
      do {
        // Start warmup as early as possible after launch so the engine
        // (model load + first-inference kernel compile) is ready before the
        // user's first dictation. A brief settle keeps it off the very first
        // UI frame; the heavy work runs on a background blocking thread.
        try await Task.sleep(nanoseconds: 100_000_000)
        try await hotkeys.prewarmRecording()
        appLogger.info("Codescribe recording controller prewarmed")
      } catch {
        appLogger.error(
          "Codescribe recording prewarm failed: \(String(describing: error), privacy: .public)")
      }
    }
  }

  private static var isDuplicateInstance: Bool {
    guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return false }
    let currentPID = ProcessInfo.processInfo.processIdentifier
    return
      NSRunningApplication
      .runningApplications(withBundleIdentifier: bundleIdentifier)
      .contains { app in
        isOtherInstance(
          bundleIdentifier: bundleIdentifier, currentPID: currentPID,
          candidateBundleIdentifier: app.bundleIdentifier,
          candidatePID: app.processIdentifier, isTerminated: app.isTerminated
        )
      }
  }

  static func isOtherInstance(
    bundleIdentifier: String, currentPID: pid_t,
    candidateBundleIdentifier: String?, candidatePID: pid_t, isTerminated: Bool
  ) -> Bool {
    candidateBundleIdentifier == bundleIdentifier && candidatePID != currentPID && !isTerminated
  }
}

/// A bounded diagnostic projection, not a dump of configuration or credentials.
@MainActor
func codescribeDebugInfo(
  build: AppBuildInfo, osVersion: String, recording: Bool, settings: CsSettings?,
  lastServing: CsLastServingVerdict?, settingsFile: String,
  dataDirectory: String, notesDirectory: String
) -> String {
  var lines = [
    "codescribe debug info",
    "app version: \(build.version) (\(build.build))",
    "source commit: \(build.commit)",
    "built at: \(build.builtAt)",
    "macOS: \(osVersion)",
    "recording: \(recording)",
    "settings file: \(settingsFile)",
    "app data dir: \(dataDirectory)",
    "notes dir: \(notesDirectory)",
  ]
  if let settings {
    lines += [
      "configuration: resolved now; may include loader repairs; not proof of the active capture snapshot",
      "configured ASR mode: \(settings.asrMode ?? "not specified")",
      "configured input device: \(settings.audioInputDevice ?? "system default")",
      "configured formatting policy: \(settings.formattingLevel ?? "not specified")",
      "configured formatting provider: \(settings.llmFormattingProvider ?? "not specified")",
      "configured formatting model: \(settings.llmFormattingModel ?? "not specified")",
      "configured agent provider: \(settings.llmAssistiveProvider ?? "not specified")",
      "configured agent model: \(settings.llmAssistiveModel ?? "not specified")",
    ]
  } else {
    lines.append(
      "configuration: unavailable; loader refused or a configuration refusal was recorded in this process"
    )
  }
  if let lastServing {
    lines.append("last completed serving engine: \(lastServing.engine)")
    lines.append("last serving disposition: \(lastServing.disposition ?? "not reported")")
    lines.append("last serving used alternate engine: \(lastServing.fallbackUsed)")
  } else {
    lines.append("last completed serving engine: not yet observed in this process")
  }
  lines.append("Contains local paths and configuration labels; review before sharing.")
  return lines.joined(separator: "\n")
}

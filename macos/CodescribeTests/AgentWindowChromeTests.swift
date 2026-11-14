import AppKit
import SwiftUI
import XCTest

@testable import Codescribe

/// Mounts the real Agent window composition. Symbols here exist on the
/// baseline, so root can run this file there: hidden title, unified toolbar,
/// full-height sidebar material and clear titlebar are measured on the live
/// window, with toolbar controls still clear of the traffic lights.
@MainActor
final class AgentWindowChromeTests: XCTestCase {
  private let sidebarKey = "AgentChat.sidebarExpanded.v1"

  @MainActor
  private final class FrameMutationProbe: NSObject {
    var events: [String] = []

    @objc func changed(_ notification: Notification) {
      guard let view = notification.object as? NSView else { return }
      events.append("\(view.identifier?.rawValue ?? "unidentified")=\(view.frame)")
    }
  }

  /// Bounds stability only. A pass cannot certify compositor pixels or
  /// pointer-hover drawing; a failure identifies avoidable app-owned churn.
  func testHeaderFramesStayStableAcrossUpdatesAndWindowMoves() throws {
    let previous = UserDefaults.standard.object(forKey: sidebarKey)
    defer { restoreSidebarDefault(previous) }
    var evidence: [String] = []
    for expanded in [true, false] {
      UserDefaults.standard.set(expanded, forKey: sidebarKey)
      let scale = TextScaleController(key: "AgentWindowChromeTests.frameProbeScale")
      let root = TextScaleRoot(controller: scale) {
        AgentChatView(store: AgentChatStore(engine: nil))
          .environment(\.csReduceTransparencyOverride, false)
          .environment(\.csContrastOverride, .standard)
      }
      let hosting = NSHostingController(rootView: root)
      hosting.sizingOptions = []
      let window = AgentWindowChrome.makeWindow(content: hosting)
      defer {
        window.orderOut(nil)
        window.close()
      }
      BackgroundTestWindow.present(window)
      pump(window) {
        let split = self.splitView(in: window)?.delegate as? NSSplitViewController
        return split?.splitViewItems.first?.isCollapsed == !expanded
          && self.rectangularHeaderGlass(in: window) != nil
      }
      let theme = try XCTUnwrap(window.contentView?.superview)
      theme.layoutSubtreeIfNeeded()
      NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: window)
      let probe = FrameMutationProbe()
      let identifiers = [
        "codescribe-header-material-host", "codescribe-header-viewport",
        "codescribe-header-glass", "codescribe-header-content",
        "codescribe-window-top-header",
      ]
      for identifier in identifiers {
        let view = try XCTUnwrap(first(in: theme) { $0.identifier?.rawValue == identifier })
        view.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
          probe, selector: #selector(FrameMutationProbe.changed(_:)),
          name: NSView.frameDidChangeNotification, object: view)
      }
      defer { NotificationCenter.default.removeObserver(probe) }
      for _ in 0..<50 {
        NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: window)
      }
      let idleEvents = probe.events
      probe.events.removeAll()
      let origin = window.frame.origin
      for delta in [0.125, 0.25, 0.5, 1.0, 7.0, 31.0] {
        window.setFrameOrigin(NSPoint(x: origin.x + delta, y: origin.y + delta))
        NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: window)
      }
      evidence.append(
        "expanded=\(expanded) repeatedUpdateEvents=\(idleEvents) moveEvents=\(probe.events)")
      XCTAssertTrue(idleEvents.isEmpty, "stable window updates must not mutate header frames")
      XCTAssertTrue(probe.events.isEmpty, "moving the window preserves local header geometry")
    }
    let attachment = XCTAttachment(string: evidence.joined(separator: "\n"))
    attachment.name = "App-owned header frame mutation probe"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testHeaderAttachmentRetriesWithoutReplacingAnotherOwner() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let coordinator = CSWindowTopHeader<Text>.Coordinator(header: Text(verbatim: "Header probe"))
    defer {
      coordinator.detach()
      window.close()
    }

    coordinator.attach(to: window)
    XCTAssertTrue(window.titlebarAccessoryViewControllers.isEmpty)
    window.styleMask.insert(.fullSizeContentView)
    let otherOwner = NSTitlebarAccessoryViewController()
    otherOwner.layoutAttribute = .top
    otherOwner.view = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 52))
    window.addTitlebarAccessoryViewController(otherOwner)
    coordinator.attach(to: window)
    XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 1)
    XCTAssertTrue(window.titlebarAccessoryViewControllers.first === otherOwner)

    window.removeTitlebarAccessoryViewController(at: 0)
    coordinator.attach(to: window)
    coordinator.attach(to: window)
    XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 1)
    XCTAssertTrue(window.titlebarAccessoryViewControllers.first === coordinator.accessory)
    window.titlebarSeparatorStyle = .automatic
    NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: window)
    XCTAssertEqual(window.titlebarSeparatorStyle, .none, "toolbar adoption cannot restore a seam")
    coordinator.detach()
    XCTAssertTrue(window.titlebarAccessoryViewControllers.isEmpty)
    coordinator.attach(to: window)
    XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 1)
  }

  /// The approved shape is one rectangular real-content glass view across
  /// the entire upper detail region, with the native window controls intact.
  func testTrailingTitlebarOwnerKeepsOneBandAndNativeWindowButtons() throws {
    let previousSidebar = UserDefaults.standard.object(forKey: sidebarKey)
    UserDefaults.standard.set(true, forKey: sidebarKey)
    defer {
      restoreSidebarDefault(previousSidebar)
    }
    let window = mount(contentWidth: 1120)
    defer { window.close() }
    pump(window) {
      guard let glass = self.rectangularHeaderGlass(in: window),
        let sidebar = (self.splitView(in: window)?.delegate as? NSSplitViewController)?
          .splitViewItems.first
      else { return false }
      return !sidebar.isCollapsed
        && abs(self.visibleHeaderFrame(glass).minX - self.frame(sidebar.viewController.view).maxX)
          < 1
        && abs(self.visibleHeaderFrame(glass).maxX - window.frame.width) < 1
    }
    let owners = window.titlebarAccessoryViewControllers.filter { $0.layoutAttribute == .right }
    XCTAssertEqual(owners.count, 1)
    let owner = try XCTUnwrap(owners.first)
    if #available(macOS 26.1, *) {
      XCTAssertEqual(owner.preferredScrollEdgeEffectStyle, .soft)
    }
    let glass = try XCTUnwrap(rectangularHeaderGlass(in: window))
    let rect = visibleHeaderFrame(glass)
    let sidebar = try XCTUnwrap(
      (splitView(in: window)?.delegate as? NSSplitViewController)?.splitViewItems.first)
    let lights = trafficLights(in: window)
    let attachment = XCTAttachment(
      string: "window=\(window.frame) layout=\(window.contentLayoutRect) "
        + "top=\(frame(owner.view)) glass=\(rect) lights=\(lights.map { frame($0) })")
    attachment.name = "Rectangular titlebar owner"
    attachment.lifetime = .keepAlways
    add(attachment)
    let layerEvidence = XCTAttachment(
      string: try headerJoinLayers(
        in: window, boundary: frame(sidebar.viewController.view).maxX))
    layerEvidence.name = "Header join compositing layers"
    layerEvidence.lifetime = .keepAlways
    add(layerEvidence)
    let toolbarEvidence = XCTAttachment(
      string: String(
        decoding: try JSONSerialization.data(
          withJSONObject: window.toolbar?.items.map {
            [
              "identifier": $0.itemIdentifier.rawValue,
              "class": String(describing: type(of: $0)),
              "trackingSeparator": $0 is NSTrackingSeparatorToolbarItem,
            ] as [String: Any]
          } ?? [], options: [.prettyPrinted, .sortedKeys]
        ), as: UTF8.self))
    toolbarEvidence.name = "Public toolbar ownership JSON"
    toolbarEvidence.lifetime = .keepAlways
    add(toolbarEvidence)
    XCTAssertEqual(frame(owner.view).height, 52, accuracy: 1)
    XCTAssertEqual(rect.height, 52, accuracy: 1)
    XCTAssertEqual(rect.maxY, window.frame.height, accuracy: 1)
    XCTAssertEqual(rect.minX, frame(sidebar.viewController.view).maxX, accuracy: 1)
    XCTAssertEqual(rect.maxX, window.frame.width, accuracy: 1)
    XCTAssertEqual(window.contentLayoutRect.maxY, window.frame.height - 52, accuracy: 1)
    XCTAssertEqual(glass.cornerRadius, 0)
    XCTAssertEqual(glass.style, .regular)
    let viewport = try XCTUnwrap(glass.superview)
    XCTAssertTrue(viewport.clipsToBounds)
    XCTAssertLessThan(frame(glass).minY, frame(viewport).minY)
    XCTAssertLessThan(frame(glass).minX, frame(viewport).minX)
    XCTAssertEqual(frame(glass).maxX, frame(viewport).maxX, accuracy: 0.5)
    XCTAssertEqual(frame(glass).maxY, frame(viewport).maxY, accuracy: 0.5)
    let controls = try XCTUnwrap(
      first(in: try XCTUnwrap(window.contentView?.superview)) {
        $0.identifier?.rawValue == "codescribe-header-content"
      })
    XCTAssertEqual(frame(controls).minY, rect.minY, accuracy: 0.5)
    XCTAssertEqual(frame(controls).maxY, rect.maxY, accuracy: 0.5)
    XCTAssertEqual(frame(controls).minX, rect.minX, accuracy: 0.5)
    XCTAssertEqual(frame(controls).maxX, rect.maxX, accuracy: 0.5)
    XCTAssertEqual(window.titlebarSeparatorStyle, .none)
    XCTAssertTrue(controls.isDescendant(of: owner.view), "foreground stays in the native accessory")
    XCTAssertNil(
      first(in: glass) { $0.identifier?.rawValue == "codescribe-header-content" },
      "passive material must not duplicate the real header")
    XCTAssertEqual(lights.count, 3)
    XCTAssertTrue(lights.allSatisfy { !$0.isHiddenOrHasHiddenAncestor })
  }

  func testRectangularHeaderAtMinimumAndNormalWidths() throws {
    let previousSidebar = UserDefaults.standard.object(forKey: sidebarKey)
    defer {
      restoreSidebarDefault(previousSidebar)
    }
    for width in [AgentWindowMetrics.minWidth, 1120 as CGFloat] {
      for expanded in [true, false] {
        UserDefaults.standard.set(expanded, forKey: sidebarKey)
        let store = AgentChatStore(
          engine: nil,
          threads: [
            ChatThread(
              title: String(repeating: "Long conversation title ", count: 6),
              meta: "synthetic", messages: [])
          ])
        let window = mount(contentWidth: width, store: store)
        defer { window.close() }
        pump(window) {
          guard let glass = self.rectangularHeaderGlass(in: window) else { return false }
          return self.visibleHeaderFrame(glass).width > 200
            && self.visibleHeaderFrame(glass).maxX >= width - 1
        }
        let glass = try XCTUnwrap(rectangularHeaderGlass(in: window))
        let rect = visibleHeaderFrame(glass)
        let attachment = XCTAttachment(
          string: "requestedWidth=\(width) expanded=\(expanded) window=\(window.frame) "
            + "layout=\(window.contentLayoutRect) glass=\(rect)")
        attachment.name = "Rectangular header \(width) expanded \(expanded)"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(
          window.titlebarAccessoryViewControllers.filter { $0.layoutAttribute == .right }.count, 1)
        XCTAssertEqual(rect.maxX, window.frame.width, accuracy: 1)
        XCTAssertEqual(rect.minY, window.contentLayoutRect.maxY, accuracy: 1)
        XCTAssertEqual(rect.height, 52, accuracy: 1)
        XCTAssertEqual(glass.cornerRadius, 0)
        let controls = try XCTUnwrap(
          first(in: try XCTUnwrap(window.contentView?.superview)) {
            $0.identifier?.rawValue == "codescribe-header-content"
          })
        if !expanded { XCTAssertEqual(rect.minX, 0, accuracy: 1) }
        for light in trafficLights(in: window) {
          XCTAssertFalse(
            frame(controls).intersects(frame(light)), "foreground covers a native window button")
        }
      }
    }
  }

  private func nativeSidebarGlass(in window: NSWindow) -> NSGlassEffectView? {
    guard let content = window.contentView else { return nil }
    return first(in: content) {
      $0 is NSGlassEffectView && $0.identifier?.rawValue != "codescribe-header-glass"
    } as? NSGlassEffectView
  }

  private func rectangularHeaderGlass(in window: NSWindow) -> NSGlassEffectView? {
    guard let theme = window.contentView?.superview else { return nil }
    return first(in: theme) { $0.identifier?.rawValue == "codescribe-header-glass" }
      as? NSGlassEffectView
  }

  /// Compare the naturally settled resize path with an explicit layout pass.
  /// Neither programmatic path establishes acceptance of a physical drag.
  func testProductionMinimumFrameKeepsComposerActionsInsideWindow() throws {
    let previous = UserDefaults.standard.object(forKey: sidebarKey)
    defer { restoreSidebarDefault(previous) }
    var evidence: [String] = []
    for expanded in [true, false] {
      UserDefaults.standard.set(expanded, forKey: sidebarKey)
      let scale = TextScaleController(key: "AgentWindowChromeTests.minimumFrameScale")
      let root = TextScaleRoot(controller: scale) {
        AgentChatView(store: AgentChatStore(engine: nil))
          .environment(\.csReduceTransparencyOverride, false)
          .environment(\.csContrastOverride, .standard)
      }
      let hosting = NSHostingController(rootView: root)
      hosting.sizingOptions = []
      let window = AgentWindowChrome.makeWindow(content: hosting)
      defer {
        window.orderOut(nil)
        window.close()
      }
      BackgroundTestWindow.present(window)
      pump(window) {
        self.composerInput(in: hosting.view) != nil
          && self.rectangularHeaderGlass(in: window) != nil
      }
      let minimumFrame = hosting.view.fittingSize
      let actionsBelow =
        ComposerControlMetrics.spacing + ComposerControlMetrics.hitTargetSize
        + ComposerControlMetrics.verticalPadding
      let requestedSizes = [
        NSSize(width: 1000, height: 680), NSSize(width: 840, height: 580),
        NSSize(width: 720, height: 500), minimumFrame,
      ]
      defer {
        let attachment = XCTAttachment(string: evidence.joined(separator: "\n"))
        attachment.name = "Natural resize versus explicit layout and composer clearance"
        attachment.lifetime = .keepAlways
        add(attachment)
      }
      for requestedSize in requestedSizes {
        window.setFrame(NSRect(origin: window.frame.origin, size: requestedSize), display: true)
        // Let AppKit and SwiftUI settle without repairing layout from the test.
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        for explicitLayout in [false, true] {
          if explicitLayout {
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
          }
          let input = try XCTUnwrap(composerInput(in: hosting.view) as? NSTextView)
          let scroll = try XCTUnwrap(input.enclosingScrollView)
          let field = frame(scroll)
          let state =
            "expanded=\(expanded) requested=\(requestedSize) explicitLayout=\(explicitLayout) "
            + "fitting=\(minimumFrame) frame=\(window.frame) layout=\(window.contentLayoutRect) "
            + "field=\(field) actionsBelow=\(actionsBelow)"
          evidence.append(state)
          XCTAssertGreaterThanOrEqual(
            window.contentLayoutRect.height, AgentWindowMetrics.minHeight, state)
          XCTAssertGreaterThanOrEqual(field.minY, actionsBelow, state)
        }
      }
      XCTAssertTrue(hosting.sizingOptions.isEmpty)
    }
  }

  /// Match the app's crash-protected host, not only a bare test controller.
  func testProductionHostRetainsFittingMinimumAcrossLayoutUpdates() throws {
    let previous = UserDefaults.standard.object(forKey: sidebarKey)
    defer { restoreSidebarDefault(previous) }
    UserDefaults.standard.set(true, forKey: sidebarKey)

    let scale = TextScaleController(key: "AgentWindowChromeTests.productionHostScale")
    let root = TextScaleRoot(controller: scale) {
      AgentChatView(store: AgentChatStore(engine: nil))
        .environment(\.csReduceTransparencyOverride, false)
        .environment(\.csContrastOverride, .standard)
    }
    let hosting = NSHostingController(rootView: root)
    hosting.sizingOptions = []
    let window = AgentWindowChrome.makeWindow(content: hosting)
    defer {
      window.orderOut(nil)
      window.close()
    }
    BackgroundTestWindow.present(window)
    var evidence: [String] = []
    for (expanded, width) in [
      (true, CGFloat(1120)), (true, AgentWindowMetrics.minWidth),
      (false, AgentWindowMetrics.minWidth), (true, AgentWindowMetrics.minWidth),
    ] {
      UserDefaults.standard.set(expanded, forKey: sidebarKey)
      window.setContentSize(NSSize(width: width, height: AgentWindowMetrics.minHeight))
      pump(window) {
        let split = self.splitView(in: window)?.delegate as? NSSplitViewController
        return split?.splitViewItems.first?.isCollapsed == !expanded
          && self.rectangularHeaderGlass(in: window) != nil
      }
      window.contentView?.superview?.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      let nativeBandHeight = max(0, hosting.view.bounds.height - window.contentLayoutRect.height)
      evidence.append(
        "expanded=\(expanded) width=\(width) frame=\(window.frame) "
          + "min=\(window.minSize) contentMin=\(window.contentMinSize) "
          + "layout=\(window.contentLayoutRect) fitting=\(hosting.view.fittingSize) "
          + "safeArea=\(hosting.view.safeAreaInsets) nativeBandHeight=\(nativeBandHeight)")
      XCTAssertGreaterThanOrEqual(hosting.view.fittingSize.width, AgentWindowMetrics.minWidth)
      XCTAssertGreaterThanOrEqual(
        hosting.view.fittingSize.height, AgentWindowMetrics.minHeight + nativeBandHeight,
        "the native fitting minimum must reserve readable content below the native titlebar")
      XCTAssertTrue(hosting.sizingOptions.isEmpty, "retain the display-cycle crash protection")
    }
    // AppKit ignores the stored window minimum under Auto Layout. Prove the
    // actual fitting minimum depends on our two public, app-owned constraints:
    // removing them reproduces the zero-floor host, restoring them recovers it.
    let floorIDs = ["codescribe-agent-floor-width", "codescribe-agent-floor-height"]
    let floor = hosting.view.constraints.filter { floorIDs.contains($0.identifier ?? "") }
    XCTAssertEqual(floor.count, 2, "one minimum owner per dimension")
    NSLayoutConstraint.deactivate(floor)
    let removed = hosting.view.fittingSize
    NSLayoutConstraint.activate(floor)
    let restored = hosting.view.fittingSize
    evidence.append("removed=\(removed) restored=\(restored)")
    XCTAssertLessThan(removed.width, AgentWindowMetrics.minWidth)
    XCTAssertLessThan(removed.height, AgentWindowMetrics.minHeight)
    XCTAssertGreaterThanOrEqual(restored.width, AgentWindowMetrics.minWidth)
    XCTAssertGreaterThanOrEqual(restored.height, AgentWindowMetrics.minHeight)
    let attachment = XCTAttachment(string: evidence.joined(separator: "\n"))
    attachment.name = "Production Agent fitting minimum and negative control"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testIntegratedHeaderAtMinimumAndNormalWidths() throws {
    let previous = UserDefaults.standard.object(forKey: sidebarKey)
    defer {
      restoreSidebarDefault(previous)
    }

    for width in [AgentWindowMetrics.minWidth, 1120 as CGFloat] {
      for expanded in [true, false] {
        UserDefaults.standard.set(expanded, forKey: sidebarKey)
        let window = mount(contentWidth: width)
        defer {
          window.orderOut(nil)
          window.close()
        }
        let theme = window.contentView?.superview
        XCTAssertNotNil(theme, "width \(width) expanded \(expanded)")

        pump(window) {
          self.rectangularHeaderGlass(in: window) != nil
            && (!expanded || self.nativeSidebarGlass(in: window) != nil)
            && window.title == AgentWindowChrome.title()
            && window.titleVisibility == .hidden
            && window.toolbarStyle == .unified
        }

        XCTAssertEqual(window.title, AgentWindowChrome.title(), "width \(width) expanded \(expanded)")
        XCTAssertEqual(window.titleVisibility, .hidden, "width \(width) expanded \(expanded)")
        XCTAssertTrue(window.titlebarAppearsTransparent, "width \(width) expanded \(expanded)")
        XCTAssertEqual(window.toolbarStyle, .unified, "width \(width) expanded \(expanded)")
        XCTAssertEqual(window.titlebarSeparatorStyle, .none)

        let split = splitView(in: window)
        let controller = split?.delegate as? NSSplitViewController
        let sidebar = controller?.splitViewItems.first { $0.behavior == .sidebar }
        XCTAssertEqual(sidebar?.behavior, .sidebar, "width \(width) expanded \(expanded)")
        XCTAssertEqual(
          sidebar?.minimumThickness, CSSidebarWidth.navigation.minimum,
          "width \(width) expanded \(expanded)")
        XCTAssertEqual(sidebar?.isCollapsed, !expanded, "width \(width) expanded \(expanded)")
        XCTAssertEqual(window.contentMinSize.width, 640)
        if expanded, let sidebar {
          XCTAssertEqual(
            frame(sidebar.viewController.view).maxY, window.frame.height, accuracy: 1,
            "sidebar must extend through the titlebar at \(width)")
          XCTAssertEqual(
            frame(sidebar.viewController.view).minY, 0, accuracy: 1,
            "sidebar must reach the bottom edge at \(width)")
          let search = try XCTUnwrap(first(in: try XCTUnwrap(theme)) { $0 is NSSearchField })
          XCTAssertLessThanOrEqual(
            frame(search).maxY, window.contentLayoutRect.maxY + 1,
            "full-height material must not move search under the toolbar")
        }

        if expanded {
          let material = try XCTUnwrap(nativeSidebarGlass(in: window))
          XCTAssertNil(
            sidebarMaterial(in: window), "no second material inside system sidebar glass")
          XCTAssertEqual(frame(material).maxY, window.frame.height, accuracy: 1)
          XCTAssertEqual(frame(material).minY, 0, accuracy: 1)
        }

        let glass = try XCTUnwrap(rectangularHeaderGlass(in: window))
        let content = try XCTUnwrap(
          first(in: try XCTUnwrap(theme)) {
            $0.identifier?.rawValue == "codescribe-header-content"
          })
        let rect = visibleHeaderFrame(glass)
        XCTAssertEqual(rect.maxX, window.frame.width, accuracy: 1)
        XCTAssertEqual(rect.midY, window.frame.height - 26, accuracy: 1)
        XCTAssertEqual(rect.height, 52, accuracy: 1)
        for light in trafficLights(in: window) {
          XCTAssertFalse(frame(content).intersects(frame(light)), "header overlaps native controls")
        }
        let contentRect = frame(content)
        let point = try XCTUnwrap(content.superview).convert(
          NSPoint(x: contentRect.midX, y: contentRect.midY), from: nil)
        XCTAssertNotNil(content.hitTest(point), "real header content must receive pointer events")
        let toggle = window.toolbar?.items.first {
          $0.itemIdentifier.rawValue.localizedCaseInsensitiveContains("sidebar")
        }
        XCTAssertNotNil(toggle, "native sidebar toggle stays in the toolbar")

      }
    }
  }

  func testSidebarMaterialFollowsReduceTransparencyAndIncreaseContrast() throws {
    for (reduced, contrast) in [(false, false), (true, false), (false, true)] {
      let host = NSHostingView(
        rootView: CSSidebarMaterial(
          reduceTransparency: reduced, contrast: contrast ? .increased : .standard))
      let window = NSWindow(
        contentRect: NSRect(x: 80, y: 80, width: 300, height: 400),
        styleMask: [.titled], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      BackgroundTestWindow.present(window)
      defer { window.close() }
      pump(window) { host.fittingSize.height > 0 }
      if reduced || contrast {
        XCTAssertNil(sidebarMaterial(in: window), "shared policy uses an opaque system canvas")
      } else {
        let effect = try XCTUnwrap(sidebarMaterial(in: window))
        XCTAssertEqual(effect.material, .sidebar)
        XCTAssertEqual(effect.blendingMode, .behindWindow)
        XCTAssertNil(effect.hitTest(NSPoint(x: 10, y: 10)))
      }
    }
  }

  func testMessagesExtendUnderTheFloatingComposer() throws {
    let previous = UserDefaults.standard.object(forKey: sidebarKey)
    UserDefaults.standard.set(true, forKey: sidebarKey)
    defer {
      restoreSidebarDefault(previous)
    }
    let messages = (0..<30).map {
      ChatMessage(
        role: .assistant, timestamp: nil,
        text: "Turn \($0). " + String(repeating: "words ", count: 25))
    }
    let store = AgentChatStore(
      engine: nil, threads: [ChatThread(title: "Scroll fixture", meta: "", messages: messages)])
    let window = mount(contentWidth: 1120, store: store)
    defer { window.close() }
    let root = try XCTUnwrap(window.contentView)
    pump(window) {
      self.first(in: root) {
        ($0 as? NSTextView)?.accessibilityIdentifier() == "agent-composer-text"
      }
        != nil
    }
    let input = try XCTUnwrap(
      first(in: root) { ($0 as? NSTextView)?.accessibilityIdentifier() == "agent-composer-text" })
    let scroll = try XCTUnwrap(
      first(in: root) { view in
        guard let scroll = view as? NSScrollView, scroll.frame.height > 200 else { return false }
        return self.first(in: scroll) { $0 is NSTableView } == nil
      } as? NSScrollView)
    XCTAssertGreaterThan(scroll.documentView?.bounds.height ?? 0, scroll.contentSize.height)
    XCTAssertLessThan(
      frame(scroll).minY, frame(input).maxY,
      "conversation scroll surface must continue beneath the input, not stop above its strip")
    XCTAssertGreaterThanOrEqual(
      frame(scroll).maxY, window.contentLayoutRect.maxY,
      "messages must continue under the native header")
  }

  // MARK: - Context card (replaces the round 4 column, UI-59)

  /// Founders, 2026-11-09: context is a compact card on demand, not a third
  /// column. It starts closed, is never persisted, and never moves the window
  /// floor: the floor is the same constant with the card open or closed.
  func testContextCardStartsClosedAndLeavesTheWindowFloorAlone() throws {
    XCTAssertFalse(AgentContextCardPresenter().isOpen)
    XCTAssertLessThanOrEqual(AgentContextCard.preferredWidth, 290)
    XCTAssertGreaterThanOrEqual(AgentContextCard.preferredWidth, 260)
    XCTAssertGreaterThanOrEqual(
      AgentWindowMetrics.detailMinWidth,
      ChatLayoutPolicy.minimumReadable + 2 * ChatLayoutPolicy.listPadding,
      "the conversation floor fits a readable bubble inside the list padding")

    let previous = UserDefaults.standard.object(forKey: sidebarKey)
    UserDefaults.standard.set(true, forKey: sidebarKey)
    defer { restoreSidebarDefault(previous) }
    let card = AgentContextCardPresenter()
    let window = mount(contentWidth: AgentWindowMetrics.minWidth, contextCard: card)
    defer { window.close() }
    let root = try XCTUnwrap(window.contentView)
    pump(window) { self.conversationScroll(in: root) != nil }
    let closedWidth = window.contentRect(forFrameRect: window.frame).width
    card.open()
    pump(window) { self.cardAnchor(in: root) != nil }
    XCTAssertNotNil(cardAnchor(in: root), "the open card is mounted")
    XCTAssertEqual(window.contentMinSize.width, AgentWindowMetrics.minWidth)
    XCTAssertEqual(
      window.contentRect(forFrameRect: window.frame).width, closedWidth, accuracy: 0.5,
      "opening the card never widens the window")
    let source = try String(
      contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Codescribe/Screens/AgentChat/AgentChatView.swift"),
      encoding: .utf8)
    XCTAssertFalse(source.contains("contextPanelOpen"), "no persisted open flag remains")
    XCTAssertFalse(source.contains("growToFloor"), "no window growth on open remains")
  }

  /// Opening and closing is view state: the conversation keeps its width, and
  /// the thread, the draft, the model, the staged attachments, the recording
  /// and the speech state stay as they were.
  func testTogglingTheContextCardChangesNoConversationState() throws {
    let previous = UserDefaults.standard.object(forKey: sidebarKey)
    UserDefaults.standard.set(true, forKey: sidebarKey)
    defer { restoreSidebarDefault(previous) }
    let messages = [
      ChatMessage(role: .you, timestamp: nil, text: "Plan the project"),
      ChatMessage(role: .assistant, timestamp: nil, text: "Start from the goal."),
    ]
    let store = AgentChatStore(
      engine: nil,
      threads: [
        ChatThread(title: "Project plan", meta: "", messages: messages, model: "grok-4.5")
      ])
    store.draft = "half-written reply"
    let card = AgentContextCardPresenter()
    let window = mount(contentWidth: 1120, store: store, renameTo: nil, contextCard: card)
    defer { window.close() }
    let root = try XCTUnwrap(window.contentView)
    pump(window) { self.conversationScroll(in: root) != nil }
    let closedScroll = frame(try XCTUnwrap(conversationScroll(in: root)))

    func snapshot() -> [String] {
      [
        String(describing: store.selectedThreadID),
        store.draft,
        "\(store.pendingAttachments.count)",
        String(describing: store.dictationPhase),
        String(describing: store.speakingMessageID),
      ]
        + store.threads.map {
          "\($0.id)|\($0.title)|\($0.model ?? "")|\($0.messages.count)|\($0.isFavorite)"
        }
    }
    let before = snapshot()

    card.toggle()
    pump(window) { self.cardAnchor(in: root) != nil }
    let anchor = try XCTUnwrap(cardAnchor(in: root))
    let openScroll = frame(try XCTUnwrap(conversationScroll(in: root)))
    XCTAssertEqual(openScroll.width, closedScroll.width, accuracy: 0.5, "the card takes no width")
    XCTAssertEqual(snapshot(), before, "opening the card must not touch conversation state")

    let cardFrame = frame(anchor)
    XCTAssertLessThanOrEqual(cardFrame.width, AgentContextCard.preferredWidth + 1)
    XCTAssertLessThanOrEqual(
      cardFrame.maxY, window.contentLayoutRect.maxY + 0.5, "the card stays under the header")
    XCTAssertEqual(
      openScroll.maxX - cardFrame.maxX, AgentContextCard.inset, accuracy: 1,
      "the card sits at the conversation's trailing edge")

    card.toggle()
    pump(window) { self.cardAnchor(in: root) == nil }
    XCTAssertNil(cardAnchor(in: root))
    XCTAssertEqual(snapshot(), before, "closing the card must not touch conversation state")
  }

  /// At the window floor with the rail open the column is narrow: the card
  /// narrows to the column instead of overrunning it or widening the window.
  func testContextCardFitsTheNarrowestColumn() throws {
    let previous = UserDefaults.standard.object(forKey: sidebarKey)
    defer { restoreSidebarDefault(previous) }
    for expanded in [true, false] {
      UserDefaults.standard.set(expanded, forKey: sidebarKey)
      let card = AgentContextCardPresenter()
      let window = mount(contentWidth: AgentWindowMetrics.minWidth, contextCard: card)
      defer { window.close() }
      let root = try XCTUnwrap(window.contentView)
      pump(window) { self.conversationScroll(in: root) != nil }
      card.open()
      pump(window) { self.cardAnchor(in: root) != nil }
      let cardFrame = frame(try XCTUnwrap(cardAnchor(in: root)))
      let scroll = frame(try XCTUnwrap(conversationScroll(in: root)))
      XCTAssertGreaterThanOrEqual(
        cardFrame.minX, scroll.minX + AgentContextCard.inset - 1, "expanded \(expanded)")
      XCTAssertLessThanOrEqual(cardFrame.maxX, scroll.maxX, "expanded \(expanded)")
      XCTAssertEqual(
        window.contentRect(forFrameRect: window.frame).width, AgentWindowMetrics.minWidth,
        accuracy: 0.5, "expanded \(expanded)")
    }
  }

  /// Escape closes the card and is consumed; a click outside closes it and
  /// still reaches its target; clicks on the card or on the Context button
  /// (which closes it by its own action) leave it; other windows are ignored.
  func testEscapeAndOutsideClicksCloseTheCard() throws {
    let card = AgentContextCardPresenter()
    let window = mount(contentWidth: 1120, contextCard: card)
    defer { window.close() }
    let root = try XCTUnwrap(window.contentView)
    pump(window) { self.conversationScroll(in: root) != nil }
    let number = window.windowNumber
    func open() throws -> NSRect {
      card.open()
      pump(window) { self.cardAnchor(in: root) != nil }
      return frame(try XCTUnwrap(cardAnchor(in: root)))
    }

    var cardFrame = try open()
    XCTAssertTrue(
      card.handle(
        .init(windowNumber: number, kind: .click(NSPoint(x: cardFrame.midX, y: cardFrame.midY)))))
    XCTAssertTrue(card.isOpen, "a click on the card keeps it")
    XCTAssertTrue(card.handle(.init(windowNumber: number + 1, kind: .escape)))
    XCTAssertTrue(card.isOpen, "another window's Escape is not ours")

    XCTAssertTrue(card.handle(.init(windowNumber: number, kind: .click(NSPoint(x: 300, y: 200)))))
    XCTAssertFalse(card.isOpen, "an outside click closes the card and passes through")

    cardFrame = try open()
    XCTAssertFalse(card.handle(.init(windowNumber: number, kind: .escape)))
    XCTAssertFalse(card.isOpen, "Escape closes the card and is consumed")
    XCTAssertTrue(
      card.handle(.init(windowNumber: number, kind: .escape)), "Escape passes once it is closed")
  }

  /// Showing the Agent window again shows it without the card: closing or
  /// ordering the window out closes it. Re-activating a window that stayed
  /// on screen keeps the card as it was.
  func testHidingTheWindowClosesTheCardAndReactivationKeepsIt() throws {
    let card = AgentContextCardPresenter()
    let window = mount(contentWidth: 1120, contextCard: card)
    defer { window.close() }
    let root = try XCTUnwrap(window.contentView)
    pump(window) { self.conversationScroll(in: root) != nil }
    card.open()
    pump(window) { self.cardAnchor(in: root) != nil }

    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    NotificationCenter.default.post(
      name: NSWindow.didChangeOcclusionStateNotification, object: window)
    XCTAssertTrue(card.isOpen, "a visible window's activation keeps the card")

    window.orderOut(nil)
    pump(window) { !card.isOpen }
    XCTAssertFalse(card.isOpen, "ordering the window out closes the card")

    BackgroundTestWindow.present(window)
    card.open()
    pump(window) { self.cardAnchor(in: root) != nil }
    window.close()
    XCTAssertFalse(card.isOpen, "closing the window closes the card")
  }

  /// One identity plane and one bar: the toolbar holds no principal item, the
  /// leading group carries the wordmark with title and "Agent · model", the
  /// trailing cluster the Voice Lab mark, width, Context, pin and menu, and no
  /// header row sits under the bar (founders, 2026-10-21: one bar, the same
  /// height as Settings).
  func testConversationIdentityHasOneHome() throws {
    let codescribe = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Codescribe")
    func source(_ path: String) throws -> String {
      try String(contentsOf: codescribe.appendingPathComponent(path), encoding: .utf8)
    }
    let agent = try source("Screens/AgentChat/AgentChatView.swift")
    XCTAssertFalse(agent.contains("placement: .principal"))
    XCTAssertFalse(agent.contains("developerPowerCorner"))
    XCTAssertFalse(agent.contains("safeAreaInset(edge: .top"), "no header row under the bar")
    XCTAssertTrue(agent.contains("Wordmark(word: AppBranding.buddyName, size: 16)"))
    XCTAssertEqual(agent.components(separatedBy: "AgentConversationHeader(store: store)").count, 2)
    let cluster = try XCTUnwrap(
      agent.range(of: "private func trailingCluster").map { String(agent[$0.lowerBound...]) })
    XCTAssertFalse(cluster.contains("DeveloperPowerMark()"))
    XCTAssertFalse(cluster.contains("AgentWidthModeButton()"))
    XCTAssertTrue(cluster.contains("AgentContextToggle(presenter: contextCard,"))
    let settings = try source("Screens/Settings/SettingsView.swift")
    XCTAssertFalse(settings.contains("model.appVersion"))
    let header = try source("Screens/AgentChat/AgentContextPanel.swift")
    let row = try XCTUnwrap(
      header.range(of: "struct AgentConversationHeader").map { String(header[$0.lowerBound...]) })
    XCTAssertTrue(row.contains("AgentLiveStatusPill(activity: store.selectedHeaderActivity)"))
    XCTAssertEqual(AgentConversationHeader.maxWidth, 360)
    XCTAssertEqual(AgentConversationHeader.identityLine(model: " grok-4.5 "), "Buddy · grok-4.5")
    XCTAssertEqual(AgentConversationHeader.identityLine(model: nil), "Buddy")
    XCTAssertEqual(AgentConversationHeader.identityLine(model: "  "), "Buddy")
  }

  /// A narrow header sheds whole elements in a fixed order. The title is never
  /// squeezed below its legible minimum: it stays whole or leaves whole.
  func testHeaderShedsElementsInsteadOfClippingTheTitle() {
    // Stand-in widths: wordmark 70, Context 90 or 24 as an icon, other
    // actions 80. Row ideals with 12 pt gaps and a 12 pt spacer:
    // full 420, compact Context 354, no identity 222.
    func settle(width: CGFloat, hasIdentity: Bool = true) -> AgentHeaderLayoutRecorder {
      let recorder = AgentHeaderLayoutRecorder()
      let bar = AgentHeaderBar(
        hasIdentity: hasIdentity,
        wordmark: Color.clear.frame(width: 70, height: 10),
        identity: Color.clear.frame(maxWidth: 360).frame(height: 10)
          .background(
            GeometryReader { proxy in
              Color.clear.preference(
                key: AgentHeaderIdentityWidthKey.self, value: proxy.size.width)
            })
      ) { density in
        HStack(spacing: 12) {
          Color.clear.frame(width: density.compactsContext ? 24 : 90, height: 10)
          Color.clear.frame(width: 80, height: 10)
        }
        .fixedSize()
      }
      .frame(width: width, height: 52)
      .onPreferenceChange(AgentHeaderDensityKey.self) { recorder.density = $0 }
      .onPreferenceChange(AgentHeaderIdentityWidthKey.self) { recorder.identityWidth = $0 }
      let host = NSHostingView(rootView: bar)
      host.sizingOptions = []
      let panel = NSPanel(
        contentRect: CGRect(x: 0, y: 0, width: width, height: 52),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      panel.contentView = host
      BackgroundTestWindow.present(panel)
      defer { panel.orderOut(nil) }
      host.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
      return recorder
    }
    XCTAssertEqual(settle(width: 480).density, .full)
    XCTAssertEqual(settle(width: 380).density, .compactContext)
    XCTAssertEqual(settle(width: 300).density, .withoutIdentity)
    for width in stride(from: CGFloat(230), through: 700, by: 10) {
      let result = settle(width: width)
      if let shown = result.identityWidth {
        XCTAssertGreaterThanOrEqual(
          shown, AgentHeaderDensity.identityMinWidth, "a title sliver at \(width) pt")
      } else {
        XCTAssertEqual(result.density, .withoutIdentity, "the title leaves whole at \(width) pt")
      }
    }
    let untitled = settle(width: 300, hasIdentity: false)
    XCTAssertEqual(untitled.density, .full, "no blank slot is kept for a title")
    XCTAssertNil(untitled.identityWidth)
  }

  /// Round 4 (UI-58): the "· streaming · attach file / image" strip under the
  /// field repeated what the controls already say; their tooltips and
  /// accessibility labels carry it now.
  func testComposerCarriesNoStaticHintStrip() throws {
    let composer = try String(
      contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Codescribe/Screens/AgentChat/Composer.swift"),
      encoding: .utf8)
    XCTAssertFalse(composer.contains("Composer hint"))
    XCTAssertFalse(composer.contains("ForEach(affordances"))
    XCTAssertTrue(composer.contains(".help(\"Attach\")"))
    XCTAssertTrue(
      composer.contains(".accessibilityLabel(Text(\"Attach an image (PNG, JPEG, GIF, WebP)\"))"))
    XCTAssertTrue(composer.contains(".help(micState.accessibilityLabel)"))
    XCTAssertTrue(composer.contains(".help(primaryAction.accessibilityLabel)"))
  }

  private func mount(
    contentWidth: CGFloat, store: AgentChatStore? = nil, renameTo title: String? = "Probe",
    contextCard: AgentContextCardPresenter = AgentContextCardPresenter()
  )
    -> NSWindow
  {
    let store = store ?? AgentChatStore(engine: nil)
    if let title, let thread = store.currentThread {
      store.rename(thread, to: title)
    }
    let window = AgentWindowChrome.makeWindow(
      content: NSHostingController(
        rootView: AgentChatView(store: store, contextCard: contextCard)
          .environment(\.csReduceTransparencyOverride, false)
          .environment(\.csContrastOverride, .standard)
      ))
    window.setContentSize(NSSize(width: contentWidth, height: 720))
    window.setFrameOrigin(NSPoint(x: 80, y: 80))
    BackgroundTestWindow.present(window)
    return window
  }

  private func restoreSidebarDefault(_ previous: Any?) {
    restore(previous, forKey: sidebarKey)
  }

  private func restore(_ previous: Any?, forKey key: String) {
    if let previous {
      UserDefaults.standard.set(previous, forKey: key)
    } else {
      UserDefaults.standard.removeObject(forKey: key)
    }
  }

  private func pump(_ window: NSWindow, until predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(2)
    while Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
      window.displayIfNeeded()
      if predicate() { return }
    }
  }

  private func splitView(in window: NSWindow) -> NSSplitView? {
    guard let content = window.contentView else { return nil }
    return first(in: content) { $0 is NSSplitView } as? NSSplitView
  }

  /// The detail column of the native split view (everything right of the rail).
  private func detailColumn(in window: NSWindow) -> NSView? {
    let controller = splitView(in: window)?.delegate as? NSSplitViewController
    return controller?.splitViewItems.first { $0.behavior != .sidebar }?.viewController.view
  }

  /// The conversation's scroll surface: tall, and not the rail's table.
  private func conversationScroll(in root: NSView) -> NSScrollView? {
    first(in: root) { view in
      guard let scroll = view as? NSScrollView, scroll.frame.height > 200 else { return false }
      return self.first(in: scroll) { $0 is NSTableView } == nil
    } as? NSScrollView
  }

  private func composerInput(in root: NSView) -> NSView? {
    first(in: root) {
      ($0 as? NSTextView)?.accessibilityIdentifier() == "agent-composer-text"
    }
  }

  private func sidebarMaterial(in window: NSWindow) -> NSVisualEffectView? {
    guard let content = window.contentView else { return nil }
    return first(in: content) { view in
      view is CSSidebarVisualEffectNSView
    } as? NSVisualEffectView
  }

  private func trafficLights(in window: NSWindow) -> [NSView] {
    [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap {
      window.standardWindowButton($0)
    }
  }

  /// Visible geometry stays 52 pt; the native optical rim bleeds below it.
  private func visibleHeaderFrame(_ glass: NSGlassEffectView) -> NSRect {
    guard let viewport = glass.superview,
      viewport.identifier?.rawValue == "codescribe-header-viewport"
    else { return .zero }
    return frame(glass).intersection(frame(viewport))
  }

  /// Public view/layer geometry only, around the join shown in the desktop
  /// captures. Runtime class names are evidence, never behavior selectors.
  private func headerJoinLayers(in window: NSWindow, boundary: CGFloat) throws -> String {
    let root = try XCTUnwrap(window.contentView?.superview)
    let join = NSRect(x: boundary - 16, y: window.frame.height - 64, width: 32, height: 64)
    var rows: [[String: Any]] = []
    func visit(_ view: NSView, depth: Int) {
      guard depth < 32, rows.count < 100 else { return }
      let rect = frame(view)
      if rect.intersects(join), !view.isHiddenOrHasHiddenAncestor {
        var row: [String: Any] = [
          "depth": depth, "class": String(describing: type(of: view)),
          "identifier": view.identifier?.rawValue ?? "",
          "frame": NSStringFromRect(rect), "visibleRect": NSStringFromRect(view.visibleRect),
          "clipsToBounds": view.clipsToBounds, "opaque": view.isOpaque,
          "layerMasksToBounds": view.layer?.masksToBounds ?? false,
          "layerCornerRadius": view.layer?.cornerRadius ?? 0,
        ]
        if let glass = view as? NSGlassEffectView {
          row["glassCornerRadius"] = glass.cornerRadius
          row["glassStyle"] = glass.style.rawValue
        }
        if let material = view as? NSVisualEffectView {
          row["visualEffectMaterial"] = material.material.rawValue
          row["blendingMode"] = material.blendingMode.rawValue
        }
        rows.append(row)
      }
      for child in view.subviews { visit(child, depth: depth + 1) }
    }
    visit(root, depth: 0)
    let data = try JSONSerialization.data(
      withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
    return String(decoding: data, as: UTF8.self)
  }

  /// The open card's inert frame anchor; nil while the card is closed.
  private func cardAnchor(in root: NSView) -> NSView? {
    first(in: root) { $0 is AgentContextHitAnchor.AnchorView }
  }

  private func frame(_ view: NSView) -> NSRect {
    view.convert(view.bounds, to: nil)
  }

  private func first(in root: NSView, where matches: (NSView) -> Bool) -> NSView? {
    if matches(root) { return root }
    for child in root.subviews {
      if let found = first(in: child, where: matches) { return found }
    }
    return nil
  }
}

@MainActor
private final class AgentHeaderLayoutRecorder {
  var density: AgentHeaderDensity?
  var identityWidth: CGFloat?
}

private struct AgentHeaderIdentityWidthKey: PreferenceKey {
  static let defaultValue: CGFloat? = nil

  static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
    value = nextValue() ?? value
  }
}

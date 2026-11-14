import AppKit
import SwiftUI

/// Hover over an unchosen header control uses the macOS accent; a chosen
/// control wears its mode's colour (`selectionTint`).
enum OverlayHeaderAccent {
  case agents
  case state

  func color(in palette: OverlayAppearancePalette) -> Color {
    CSColor.chromeAccent
  }

  /// The chosen control wears its mode's colour. Founder, 2026-10-15: the
  /// choice shows as a clear, understated tint of the mode's colour.
  /// Founder, 2026-11-05 (fewer lights on the bar): Agents keeps the agent
  /// indigo, and a window state (pin, transcription, preview) wears no
  /// colour: a neutral wash of primary ink. The transcription left the
  /// listening terracotta on 2026-11-06 (decision D7).
  func selectionTint(in palette: OverlayAppearancePalette) -> Color {
    switch self {
    case .agents: palette.agentAccent.color
    case .state: palette.primaryText.color
    }
  }

  /// The pastel wash under a chosen control, and the deeper one under the pointer.
  static let selectedWash = 0.3
  static let selectedHoverWash = 0.42
}

/// Hover chrome of a header control: stronger rendered ink, a hairline ring
/// in the control's accent and the action pill's hint. In mini and compact
/// form the header is the whole 46 pt window, so a hint cannot sit inside the
/// panel the way the pill's sits above the canvas; it floats just below the
/// control in a click-through child window. A nil accent keeps only the hint
/// (the close dot has its own hover). A selected control
/// sits on a pastel wash of its mode's colour; the pointer deepens the wash
/// and draws the ring in that colour, so a chosen control still answers hover.
struct OverlayHeaderControlChrome: ViewModifier {
  @Environment(\.displayScale) private var displayScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isEnabled) private var isEnabled
  let title: String
  let accent: OverlayHeaderAccent?
  let palette: OverlayAppearancePalette
  var selected = false
  var hintLeading = false
  /// A leading hint ends this much further from the control than the usual
  /// gap: a rail pill's card stops before the rail's divider instead of
  /// covering it (Z3, Monika, 2026-11-07).
  var hintLeadingClearance: CGFloat = 0
  var hintWithinWindow = false
  /// Header controls always hint. A reused anchor passes false while a popover
  /// is open or the control has no title, so the shared panel withdraws.
  var showsHint = true
  var hintContent: AnyView? = nil
  var hintSize: CGSize? = nil
  /// For compact message cards, `hintSize.height` is a ceiling, not empty space.
  var hintFitsContentHeight = false
  /// The content owner invalidates measurement after a carousel step or live edit.
  var hintContentRevision: UInt64 = 0
  var hintDelay: TimeInterval = 0
  var hintInteractive = false
  var onHintOpen: (() -> Void)? = nil
  var onHintClose: (() -> Void)? = nil
  /// A control with its own hover paint observes this same native region.
  var onHoverChanged: ((Bool) -> Void)? = nil
  @State private var hovered = false
  @State private var anchor = OverlayHintAnchor()

  func body(content: Content) -> some View {
    let selection: Color? = selected ? accent?.selectionTint(in: palette) : nil
    let emphasizesInk = isEnabled && hovered && accent != nil
    let hoverTint: Color? =
      emphasizesInk ? (selection ?? accent?.color(in: palette).opacity(0.8)) : nil
    content
      // Glyphs own their semantic tint. Emphasize their rendered pixels so
      // even an explicit inner foregroundStyle responds, without replacing
      // terracotta, violet or status hues with a chrome colour. Nil-accent
      // tooltip anchors remain hint-only, including the disabled recorder.
      .brightness(emphasizesInk ? (palette.appearance == .dark ? 0.12 : -0.12) : 0)
      .background {
        if let selection {
          Circle()
            .fill(
              selection.opacity(
                emphasizesInk
                  ? OverlayHeaderAccent.selectedHoverWash : OverlayHeaderAccent.selectedWash)
            )
            .frame(width: OverlayMicrophoneGlyph.diameter, height: OverlayMicrophoneGlyph.diameter)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .overlay {
        if let hoverTint {
          Circle()
            .strokeBorder(
              hoverTint,
              lineWidth: 1 / max(displayScale, 1)
            )
            .frame(width: OverlayMicrophoneGlyph.diameter, height: OverlayMicrophoneGlyph.diameter)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .background { OverlayHintAnchorView(anchor: anchor) }
      .background {
        OverlayMenuCursorRegion { inside in
          hovered = inside
          onHoverChanged?(inside)
          syncHint(inside: inside)
        }
      }
      .onChange(of: title) { _, _ in syncHint(inside: hovered) }
      .onChange(of: showsHint) { _, _ in syncHint(inside: hovered) }
      .onChange(of: hintLeading) { _, _ in syncHint(inside: hovered) }
      .onChange(of: hintWithinWindow) { _, _ in syncHint(inside: hovered) }
      .onChange(of: hintSize) { _, _ in syncHint(inside: hovered) }
      .onChange(of: hintFitsContentHeight) { _, _ in syncHint(inside: hovered) }
      // The revision re-measures an open card; it never opens one. A card
      // closed because another owner took the panel bumps it too, and
      // answering that with `show` ordered the card straight back.
      .onChange(of: hintContentRevision) { _, _ in
        if anchor.isPresented { syncHint(inside: hovered) }
      }
      .onChange(of: hintInteractive) { _, _ in syncHint(inside: hovered) }
      .onChange(of: palette) { _, _ in syncHint(inside: hovered) }
      .onDisappear {
        onHoverChanged?(false)
        anchor.hide()
      }
      .animation(reduceMotion ? nil : .easeOut(duration: CSMotion.Tempo.hover), value: hovered)
  }

  /// One owner: the shared panel. Leave, a title change, or `showsHint`
  /// becoming false withdraws only this anchor, so a neighbor that has since
  /// taken the panel stays on screen.
  private func syncHint(inside: Bool) {
    // The pointer resting in the interactive card counts as inside: a page
    // turn or a new message then re-measures the open card instead of
    // withdrawing it (Founder, 2026-11-05: the card closed or kept the
    // previous page's height after a click on its pager).
    guard showsHint, inside || anchor.pointerRestsInHint, !title.isEmpty else {
      anchor.hide(allowPointerRetention: showsHint && hintInteractive)
      return
    }
    anchor.show(
      title, palette: palette, leading: hintLeading,
      leadingClearance: hintLeadingClearance, withinWindow: hintWithinWindow,
      content: hintContent, size: hintSize, fitsContentHeight: hintFitsContentHeight,
      interactive: hintInteractive, delay: hintDelay,
      onOpen: onHintOpen, onClose: onHintClose)
  }
}

/// The control's AppKit position for its floating hint.
@MainActor
final class OverlayHintAnchor {
  weak var view: NSView?
  // Scheduling is AppKit presentation bookkeeping, not rendered SwiftUI state.
  private var pendingHint: Task<Void, Never>?

  var isPresented: Bool { OverlayHintPanel.shared.isPresented(owner: self) }

  func show(
    _ title: String, palette: OverlayAppearancePalette, leading: Bool = false,
    leadingClearance: CGFloat = 0,
    withinWindow: Bool = false, content: AnyView? = nil, size: CGSize? = nil,
    fitsContentHeight: Bool = false,
    interactive: Bool = false, delay: TimeInterval = 0,
    onOpen: (() -> Void)? = nil, onClose: (() -> Void)? = nil
  ) {
    pendingHint?.cancel()
    pendingHint = nil
    if delay > 0, !isPresented {
      pendingHint = Task { @MainActor [weak self] in
        do {
          try await Task.sleep(for: .seconds(delay))
        } catch {
          return
        }
        guard !Task.isCancelled, let self else { return }
        self.pendingHint = nil
        self.show(
          title, palette: palette, leading: leading, leadingClearance: leadingClearance,
          withinWindow: withinWindow, content: content, size: size,
          fitsContentHeight: fitsContentHeight, interactive: interactive,
          onOpen: onOpen, onClose: onClose)
      }
    } else if let view {
      OverlayHintPanel.shared.show(
        title, palette: palette, below: view, owner: self, leading: leading,
        leadingClearance: leadingClearance, withinWindow: withinWindow, content: content,
        size: size, fitsContentHeight: fitsContentHeight, interactive: interactive,
        onOpen: onOpen, onClose: onClose)
    }
  }

  /// True while the shared panel shows this anchor's interactive card and the
  /// pointer is inside that card.
  var pointerRestsInHint: Bool { OverlayHintPanel.shared.retainsPointer(owner: self) }

  func hide(allowPointerRetention: Bool = false) {
    pendingHint?.cancel()
    pendingHint = nil
    OverlayHintPanel.shared.hide(owner: self, allowPointerRetention: allowPointerRetention)
  }
}

private struct OverlayHintAnchorView: NSViewRepresentable {
  let anchor: OverlayHintAnchor

  func makeNSView(context: Context) -> OverlayHintAnchorNSView {
    let view = OverlayHintAnchorNSView()
    anchor.view = view
    return view
  }

  func updateNSView(_ nsView: OverlayHintAnchorNSView, context: Context) {
    anchor.view = nsView
  }
}

/// Geometry only: never a click, drag or cursor target.
final class OverlayHintAnchorNSView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func isAccessibilityElement() -> Bool { false }
}

/// One non-key hint window shared by header and rail controls. Ordinary hints
/// are click-through; full-message previews can receive pointer scrolling.
/// As a child window of the overlay panel it moves with a drag and leaves when
/// the panel is ordered out, so no hint outlives its overlay.
@MainActor
final class OverlayHintPanel {
  static let shared = OverlayHintPanel()
  /// Distance between the control and its hint.
  static let gap: CGFloat = 6
  /// Distance kept from the screen's visible edges.
  static let screenInset: CGFloat = 4
  /// How far from its window's leading edge an anchor still counts as
  /// hugging it; a quarter of the window's width when that is larger.
  static let leadingEdgeReach: CGFloat = 60

  private var panel: NSPanel?
  private var controller: NSHostingController<AnyView>?
  private weak var owner: OverlayHintAnchor?
  private var title: String?
  private var interactive = false
  private var pointerInside = false
  private var pendingDismissal: Task<Void, Never>?
  private var closeCallback: (() -> Void)?

  /// Where the pointer is, in screen coordinates. Card retention is decided
  /// by geometry; a test names the pointer instead of inheriting the place
  /// the physical mouse happens to rest.
  var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }

  /// The window currently presenting a hint, for tests and diagnostics.
  var presentedPanel: NSPanel? { panel?.isVisible == true ? panel : nil }

  /// The title the visible hint carries. The chip's hosting view hangs as a
  /// child of the effect view, so a test cannot read it off the panel; the
  /// owner says what it shows (Astra, 2026-10-22).
  var presentedTitle: String? {
    presentedPanel == nil ? nil : title
  }

  func isPresented(owner: OverlayHintAnchor) -> Bool {
    self.owner === owner && presentedPanel != nil
  }

  /// The visible interactive card hanging under `parent` covers this screen
  /// point; the parent's own hover must not resolve there.
  func coversPointer(at screenPoint: NSPoint, under parent: NSWindow) -> Bool {
    guard let panel = presentedPanel, interactive, panel.parent === parent else { return false }
    return panel.frame.contains(screenPoint)
  }

  /// The pointer is inside this owner's interactive card. Geometry decides;
  /// the hover bit from the card's region can trail the pointer by a frame.
  func retainsPointer(owner: OverlayHintAnchor) -> Bool {
    guard self.owner === owner, interactive, let panel = presentedPanel else { return false }
    return pointerInside
      || (panel.alphaValue > 0 && panel.frame.contains(pointerLocation()))
  }

  /// A hint sits at its parent's level, except an Intercom card's hint rises
  /// above open and detached Intercom cards (`OverlayIntercomPanel.hintLevel`)
  /// while the card is not yielding to an application modal.
  static func windowLevel(for parent: NSWindow) -> NSWindow.Level {
    if parent is OverlayIntercomPanel,
      parent.level.rawValue >= OverlayIntercomPanel.passiveLevel.rawValue
    {
      return NSWindow.Level(
        rawValue: max(parent.level.rawValue, OverlayIntercomPanel.hintLevel.rawValue))
    }
    return parent.level
  }

  /// The child takes its parent's level and follows the parent's presence
  /// policy. A hint left at the default normal level sits under a foreground
  /// application while the pinned bar floats above it, so the pointer and the
  /// clicks over a list hanging below the bar reach that application instead.
  func synchronizeLevel(with parent: NSWindow) {
    let target = Self.windowLevel(for: parent)
    guard let panel, panel.parent === parent, panel.level != target else { return }
    panel.level = target
  }

  func show(
    _ title: String, palette: OverlayAppearancePalette, below anchor: NSView,
    owner: OverlayHintAnchor, leading: Bool = false, leadingClearance: CGFloat = 0,
    withinWindow: Bool = false,
    content: AnyView? = nil, size desiredSize: CGSize? = nil,
    fitsContentHeight: Bool = false, interactive: Bool = false,
    onOpen: (() -> Void)? = nil, onClose: (() -> Void)? = nil
  ) {
    guard let parent = anchor.window, parent.isVisible else { return }
    let anchorRect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
    let visible = parent.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? parent.frame
    let bounds = withinWindow ? parent.frame.intersection(visible) : visible
    guard !bounds.isNull, bounds.width > 2 * Self.screenInset,
      bounds.height > 2 * Self.screenInset
    else {
      hide(owner: owner)
      return
    }
    let (panel, controller) = presentation()
    // A hint anchored inside the interactive panel must not replace its own
    // parent or attempt to attach the panel as a child of itself.
    guard parent !== panel else { return }
    // The pointer resting in the open interactive card keeps that card: a
    // control that still believes it is hovered under the card may not take
    // the panel from it. The card's frame decides, not a hover flag that can
    // trail the pointer by a frame, so a pointer that has really left the
    // card for another row hands the panel over as before.
    // `interactive` here is the incoming presentation's; the open card's own
    // mode is `self.interactive` (a plain tooltip arriving under the card is
    // exactly the case).
    if self.owner !== owner, self.interactive, panel.isVisible,
      panel.alphaValue > 0, panel.frame.contains(pointerLocation())
    {
      return
    }
    let opening = self.owner !== owner || !panel.isVisible
    // Ordering follows a real presentation change only: a data refresh of an
    // open list must not raise it again.
    let presenting = opening || panel.parent !== parent
    if opening {
      closeCallback?()
      closeCallback = onClose
      onOpen?()
    }
    pendingDismissal?.cancel()
    pendingDismissal = nil
    if self.owner !== owner { pointerInside = false }
    self.owner = owner
    self.interactive = interactive
    let size: NSSize
    if let content, let desiredSize {
      let maximum = NSSize(
        width: min(desiredSize.width, bounds.width - 2 * Self.screenInset),
        height: min(desiredSize.height, bounds.height - 2 * Self.screenInset))
      if fitsContentHeight {
        // Measure the same rich view at its real width in a controller of its
        // own. Swapping the mounted tree for the measurement unmounted the
        // cursor region below, which reported the pointer gone; a click on
        // the card's pager then closed the card after the retention grace
        // (Founder, 2026-11-05: the popover closed on a click).
        let measurer = NSHostingController(rootView: AnyView(content.frame(width: maximum.width)))
        let fitted = measurer.sizeThatFits(in: maximum)
        size = NSSize(width: maximum.width, height: min(maximum.height, max(1, fitted.height)))
      } else {
        size = maximum
      }
      controller.rootView = AnyView(
        content.frame(width: size.width, height: size.height)
          .background {
            // Synchronous: the card's hover bit must not trail a click.
            OverlayMenuCursorRegion(coalescesHover: false) { [weak self, weak owner] inside in
              guard let owner else { return }
              self?.pointerHover(inside, owner: owner)
            }
          })
    } else {
      controller.rootView = AnyView(
        OverlayTooltipChip(title: title, palette: palette, filled: false))
      size = controller.sizeThatFits(
        in: NSSize(
          width: min(OverlayTooltipLayout.maxHintWidth, bounds.width - 2 * Self.screenInset),
          height: bounds.height - 2 * Self.screenInset))
    }
    panel.hasShadow = content != nil
    panel.ignoresMouseEvents = !interactive
    panel.alphaValue = parent.alphaValue
    if let effect = panel.contentView as? NSVisualEffectView {
      effect.maskImage = Self.roundedMask(radius: content == nil ? CSRadius.chip : CSRadius.card)
    }
    panel.appearance = NSAppearance(named: palette.appearance == .dark ? .darkAqua : .aqua)
    var frame =
      leading
      ? Self.frame(
        size: size, leading: anchorRect, clearance: leadingClearance,
        parentFrame: withinWindow ? nil : parent.frame, within: bounds)
      : Self.frame(size: size, below: anchorRect, within: bounds)
    // A card re-measured while the pointer rests in it keeps its bottom edge,
    // where the pager sits, so a shorter page does not pull the card out from
    // under the pointer (which would read as leaving and close it).
    if !opening, interactive, panel.isVisible,
      pointerInside || (panel.alphaValue > 0 && panel.frame.contains(pointerLocation()))
    {
      frame.origin.y = panel.frame.minY
      let top = bounds.maxY - Self.screenInset
      if frame.maxY > top { frame.origin.y = top - frame.height }
      frame.origin.y = max(frame.origin.y, bounds.minY + Self.screenInset)
    }
    if panel.frame != frame { panel.setFrame(frame, display: true) }
    if panel.parent !== parent {
      panel.parent?.removeChildWindow(panel)
      parent.addChildWindow(panel, ordered: .above)
    }
    synchronizeLevel(with: parent)
    self.title = title
    // The overlay is used while another app is active. Present the child at
    // the front of its level without making it key.
    if presenting { panel.orderFrontRegardless() }
  }

  func hide(owner: OverlayHintAnchor, allowPointerRetention: Bool = false) {
    guard self.owner === owner else { return }
    pendingDismissal?.cancel()
    pendingDismissal = nil
    if allowPointerRetention, interactive {
      pendingDismissal = Task { @MainActor [weak self, weak owner] in
        do {
          try await Task.sleep(for: .milliseconds(220))
        } catch {
          return
        }
        guard let self, let owner, self.owner === owner else { return }
        // The pointer really in the card keeps it, whatever the hover bit says.
        if self.pointerInside { return }
        if let panel = self.panel, panel.isVisible, panel.alphaValue > 0,
          panel.frame.contains(pointerLocation())
        {
          return
        }
        self.hide(owner: owner)
      }
      return
    }
    self.owner = nil
    let closed = closeCallback
    closeCallback = nil
    closed?()
    interactive = false
    pointerInside = false
    title = nil
    controller?.rootView = AnyView(EmptyView())
    guard let panel else { return }
    panel.parent?.removeChildWindow(panel)
    panel.orderOut(nil)
  }

  private func pointerHover(_ inside: Bool, owner: OverlayHintAnchor) {
    guard self.owner === owner, interactive else { return }
    pointerInside = inside
    if inside {
      pendingDismissal?.cancel()
      pendingDismissal = nil
    } else {
      hide(owner: owner, allowPointerRetention: true)
    }
  }

  /// Below the control and centered on it; above it when the screen ends
  /// first; always inside the screen's visible width.
  static func frame(size: CGSize, below anchor: NSRect, within visible: NSRect) -> NSRect {
    var origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.minY - gap - size.height)
    if origin.y < visible.minY + screenInset { origin.y = anchor.maxY + gap }
    origin.x = min(
      max(origin.x, visible.minX + screenInset), visible.maxX - screenInset - size.width)
    return NSRect(origin: origin, size: size)
  }

  /// Sidebar hints sit over the document, outside the rail's scroll clip, and
  /// inside the owning window whenever it is large enough for the card.
  /// For a smaller window the parent's edges stand in for the anchor's when
  /// the anchor hugs the window's leading edge (a fiszka's name), and the
  /// card sits beside the window.
  static func frame(
    size: CGSize, leading anchor: NSRect, clearance: CGFloat = 0, parentFrame: NSRect? = nil,
    within visible: NSRect
  ) -> NSRect {
    // A window that can hold the card keeps it: beside the row, or under it
    // when the row spans the window (Maciej, 2026-11-06: hover cards are
    // fine, "tylko NIE poza oknem"). Only a window too small for the card,
    // a fiszka or a rail, sends it outside.
    if let parentFrame {
      let inside = parentFrame.intersection(visible)
      if !inside.isNull, inside.width >= size.width + 2 * screenInset,
        inside.height >= size.height + 2 * screenInset
      {
        let inWindow = frame(size: size, leading: anchor, clearance: clearance, within: inside)
        if !inWindow.intersects(anchor) {
          return inWindow
        }
      }
    }
    let parent = parentFrame.flatMap { parent in
      anchor.minX - parent.minX <= max(leadingEdgeReach, parent.width / 4) ? parent : nil
    }
    let leadingEdge = min(anchor.minX, parent?.minX ?? anchor.minX)
    let trailingEdge = max(anchor.maxX, parent?.maxX ?? anchor.maxX)
    let left = leadingEdge - clearance - gap - size.width
    let right = trailingEdge + gap
    // A column against the left edge previews on its right. With no room on
    // either side the card goes under the row, above it when the bounds end
    // first: clamping a side candidate onto the row used to cover the very
    // control hovered.
    let fitsLeft = left >= visible.minX + screenInset
    let fitsRight = right + size.width <= visible.maxX - screenInset
    let candidate: NSPoint
    if fitsLeft || fitsRight {
      candidate = NSPoint(x: fitsLeft ? left : right, y: anchor.maxY - size.height)
    } else {
      let below = anchor.minY - gap - size.height
      candidate = NSPoint(
        x: anchor.minX, y: below >= visible.minY + screenInset ? below : anchor.maxY + gap)
    }
    let origin = NSPoint(
      x: min(
        max(candidate.x, visible.minX + screenInset),
        visible.maxX - screenInset - size.width),
      y: min(
        max(candidate.y, visible.minY + screenInset),
        visible.maxY - screenInset - size.height))
    return NSRect(origin: origin, size: size)
  }

  private func presentation() -> (NSPanel, NSHostingController<AnyView>) {
    if let panel, let controller { return (panel, controller) }
    let panel = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: true)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.animationBehavior = .none
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    panel.setAccessibilityElement(false)

    // The overlay's own glass is not behind a separate window; the system
    // tooltip material blurs the desktop under the chip instead.
    let effect = NSVisualEffectView()
    effect.material = .toolTip
    effect.blendingMode = .behindWindow
    effect.state = .active
    effect.maskImage = Self.roundedMask(radius: CSRadius.chip)
    let controller = NSHostingController(
      rootView: AnyView(OverlayTooltipChip(title: "", palette: .light, filled: false)))
    controller.sizingOptions = []
    controller.view.frame = effect.bounds
    controller.view.autoresizingMask = [.width, .height]
    effect.addSubview(controller.view)
    panel.contentView = effect
    self.panel = panel
    self.controller = controller
    return (panel, controller)
  }

  private static func roundedMask(radius: CGFloat) -> NSImage {
    let edge = radius * 2 + 1
    let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      return true
    }
    image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    image.resizingMode = .stretch
    return image
  }
}

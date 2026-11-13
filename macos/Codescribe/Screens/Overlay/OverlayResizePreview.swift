import AppKit
import SwiftUI

/// Measures the live header's flexible region once, before its bitmap is frozen.
/// It paints nothing and never participates in the header's hit testing.
struct OverlayResizeAnchor: NSViewRepresentable {
  func makeNSView(context: Context) -> OverlayResizeAnchorView {
    OverlayResizeAnchorView()
  }
  func updateNSView(_ nsView: OverlayResizeAnchorView, context: Context) {}
}

final class OverlayResizeAnchorView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  static func find(in view: NSView) -> OverlayResizeAnchorView? {
    if let anchor = view as? OverlayResizeAnchorView { return anchor }
    for child in view.subviews {
      if let anchor = find(in: child) { return anchor }
    }
    return nil
  }
}

/// Transient native feedback for a window resize gesture. The windows being
/// resized keep their frames and hide while the gesture lasts; this panel
/// alone follows the pointer, so a window full of Markdown never reflows at
/// pointer frequency. Main-overlay gestures retain one frozen content image;
/// grouped fiszki keep their header-only feedback. The owner commits the final
/// frame on release. It has no
/// document, draft or delivery state and performs no SwiftUI layout work.
///
/// Introduced for fiszki; the main overlay uses the same preview since
/// 2026-11-04 ("ten niskobudżetowy układ w sensie przeciągania i resizingu z
/// … floating przenieść", Maciej, 2026-11-03).
@MainActor
final class OverlayResizePreview {
  private let panel: NSPanel
  private let drawing: OverlayResizePreviewView
  private let sources: [(window: NSWindow, alpha: CGFloat, ignoresMouseEvents: Bool)]
  private let freezesMouse: Bool
  private let restore: (NSWindow) -> Void
  private var finished = false
  private(set) var frame: CGRect?

  /// `freezesMouse` makes the hidden windows click-through, for owners that
  /// keep the gesture alive with their own event monitor. `restore` runs for
  /// each window before it lays out and becomes visible again.
  init(
    windows: [NSWindow], group: Bool, headerHeight: CGFloat,
    palette: OverlayAppearancePalette, cornerRadius: CGFloat = 10,
    capturesContent: Bool = false,
    freezesMouse: Bool = true, restore: @escaping (NSWindow) -> Void = { _ in }
  ) {
    sources = windows.map { ($0, $0.alphaValue, $0.ignoresMouseEvents) }
    self.freezesMouse = freezesMouse
    self.restore = restore
    var backdropConfiguration: OverlayCanvasBackdropView.Configuration?
    var headerChrome: OverlayResizePreviewHeaderChrome?
    let headers: [OverlayResizePreviewView.Header?] = windows.map { window in
      guard let view = window.contentView else { return nil }
      // Read the live header's chrome before anything in the source is hidden
      // for the capture. Its glass effect is absent from that capture; where
      // an expanded header owns chrome, the preview rebuilds it for the band.
      if capturesContent, !group, headerChrome == nil,
        let anchor = OverlayHeaderChromeAnchorView.find(in: view),
        !anchor.isHiddenOrHasHiddenAncestor, let policy = anchor.policy
      {
        headerChrome = OverlayResizePreviewHeaderChrome(
          policy: policy, height: min(headerHeight, view.bounds.height))
      }
      let backdrops = capturesContent ? OverlayCanvasBackdropView.all(in: view) : []
      if backdropConfiguration == nil { backdropConfiguration = backdrops.first?.configuration }
      let visibility = backdrops.map { ($0, $0.isHidden) }
      for backdrop in backdrops { backdrop.isHidden = true }
      defer { for (backdrop, hidden) in visibility { backdrop.isHidden = hidden } }
      let height = min(headerHeight, view.bounds.height)
      let rect = NSRect(
        x: view.bounds.minX,
        y: view.isFlipped ? view.bounds.minY : view.bounds.maxY - height,
        width: view.bounds.width, height: height)
      let captureRect = capturesContent ? view.bounds : rect
      guard !rect.isEmpty,
        let bitmap = view.bitmapImageRepForCachingDisplay(in: captureRect)
      else { return nil }
      // Replaying the layer tree separately for header and body also repeats
      // its CPU blur work. Capture once, then split the frozen pixels.
      view.cacheDisplay(in: captureRect, to: bitmap)
      guard let capturedImage = bitmap.cgImage else { return nil }
      let image: CGImage
      var frozenContent: NSImage?
      if capturesContent {
        let headerPixels = min(
          capturedImage.height,
          max(1, Int((CGFloat(capturedImage.height) * height / captureRect.height).rounded())))
        guard
          let header = capturedImage.cropping(
            to: CGRect(
              x: 0, y: 0, width: CGFloat(capturedImage.width), height: CGFloat(headerPixels)))
        else { return nil }
        image = header
        let bodyHeight = max(0, captureRect.height - height)
        if bodyHeight > 0,
          let body = capturedImage.cropping(
            to: CGRect(
              x: 0, y: CGFloat(headerPixels), width: CGFloat(capturedImage.width),
              height: CGFloat(capturedImage.height - headerPixels)))
        {
          frozenContent = NSImage(
            cgImage: body, size: NSSize(width: captureRect.width, height: bodyHeight))
        }
      } else {
        image = capturedImage
      }
      let anchor = OverlayResizeAnchorView.find(in: view)
      // The one-point cut is in the existing gap after the name/spacer, so
      // only empty chrome stretches; labels and right controls stay 1:1.
      let splitX = anchor.map { $0.convert($0.bounds, to: view).maxX - rect.minX + 1 }
      return OverlayResizePreviewView.Header(
        image: NSImage(cgImage: image, size: rect.size),
        splitX: min(rect.width, max(0, splitX ?? rect.width)), content: frozenContent)
    }
    drawing = OverlayResizePreviewView(
      headers: headers, group: group, headerHeight: headerHeight, palette: palette,
      cornerRadius: cornerRadius, paintsCanvas: !capturesContent || group)
    panel = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.level =
      windows.map(\.level).max(by: { $0.rawValue < $1.rawValue })
      ?? OverlayIntercomPanel.passiveLevel
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    if capturesContent && !group {
      let configuration =
        backdropConfiguration
        ?? .init(
          palette: palette, cornerRadius: cornerRadius, role: .readingCanvas,
          opaque: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
          tintColor: nil)
      panel.contentView = OverlayResizePreviewContainer(
        drawing: drawing, backdrop: OverlayCanvasBackdropView(configuration: configuration),
        headerChrome: headerChrome)
    } else {
      panel.contentView = drawing
    }
    for source in sources {
      if freezesMouse { source.window.ignoresMouseEvents = true }
      source.window.alphaValue = 0
    }
  }

  func update(frame: CGRect) {
    guard !finished else { return }
    self.frame = frame
    // Set both native layers to the new geometry before painting either one.
    panel.setFrame(frame, display: false)
    panel.contentView?.layoutSubtreeIfNeeded()
    drawing.needsDisplay = true
    drawing.displayIfNeeded()
    if !panel.isVisible { panel.orderFrontRegardless() }
  }

  func finish() {
    guard !finished else { return }
    finished = true
    for source in sources {
      restore(source.window)
      source.window.contentView?.layoutSubtreeIfNeeded()
      source.window.alphaValue = source.alpha
      if freezesMouse { source.window.ignoresMouseEvents = source.ignoresMouseEvents }
    }
    // Settlement is atomic. An old fade must never dim the next gesture or
    // leave a second header over newly interactive controls.
    panel.close()
  }
}

/// Only the native background follows pointer geometry. The foreground keeps
/// its captured pixels and the real source window/Markdown keeps its frame.
/// The reading backdrop starts below the header; the header band has its own
/// temporary chrome, so neither reading layer backs it.
private final class OverlayResizePreviewContainer: NSView {
  private let drawing: OverlayResizePreviewView
  private let backdrop: OverlayCanvasBackdropView
  private let headerChrome: OverlayResizePreviewHeaderChrome?

  init(
    drawing: OverlayResizePreviewView, backdrop: OverlayCanvasBackdropView,
    headerChrome: OverlayResizePreviewHeaderChrome?
  ) {
    self.drawing = drawing
    self.backdrop = backdrop
    self.headerChrome = headerChrome
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(backdrop)
    if let headerChrome { addSubview(headerChrome) }
    addSubview(drawing)
  }

  required init?(coder: NSCoder) { nil }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    sizeLayers()
  }

  override func layout() {
    super.layout()
    sizeLayers()
  }

  private func sizeLayers() {
    backdrop.frame = bounds
    drawing.frame = bounds
    if let headerChrome {
      let height = min(bounds.height, headerChrome.bandHeight)
      headerChrome.frame = NSRect(
        x: bounds.minX, y: bounds.maxY - height, width: bounds.width, height: height)
    }
  }
}

/// The expanded header's chrome for the length of one resize gesture: the
/// live header's own surface (`OverlayHeaderChromeSurface`) under the policy
/// it published, following the preview's width. Its lower edge is the join
/// with the reading canvas, as in the live header. An earlier native
/// approximation that reached below the band differed from the resting header
/// near the join; why is unconfirmed. Only this material reflows during the
/// gesture: it holds no content, and the source window and its Markdown are
/// neither laid out nor captured again.
final class OverlayResizePreviewHeaderChrome: NSView {
  let policy: OverlayHeaderChromePolicy
  let bandHeight: CGFloat
  private let material: NSHostingView<OverlayHeaderChromeSurface>

  init(policy: OverlayHeaderChromePolicy, height: CGFloat) {
    self.policy = policy
    bandHeight = height
    material = NSHostingView(rootView: OverlayHeaderChromeSurface(policy: policy))
    // A bare surface: no safe-area inset and no size negotiation with the
    // panel, which the gesture alone resizes.
    material.safeAreaRegions = []
    material.sizingOptions = []
    super.init(frame: .zero)
    identifier = NSUserInterfaceItemIdentifier("overlay-resize-preview-header-chrome")
    // The header's scheme, not the application's: the preview panel inherits
    // the latter, and glass resolves its look from the appearance it sits in.
    appearance = policy.appearance
    wantsLayer = true
    layer?.masksToBounds = true
    addSubview(material)
  }

  required init?(coder: NSCoder) { nil }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    material.frame = bounds
  }

  override func layout() {
    super.layout()
    material.frame = bounds
  }
}

final class OverlayResizePreviewView: NSView {
  struct Header {
    let image: NSImage
    let splitX: CGFloat
    var content: NSImage? = nil
  }
  let headers: [Header?]
  let group: Bool
  let headerHeight: CGFloat
  let palette: OverlayAppearancePalette
  let cornerRadius: CGFloat
  let paintsCanvas: Bool

  init(
    headers: [Header?], group: Bool, headerHeight: CGFloat,
    palette: OverlayAppearancePalette, cornerRadius: CGFloat, paintsCanvas: Bool = true
  ) {
    self.headers = headers
    self.group = group
    self.headerHeight = headerHeight
    self.palette = palette
    self.cornerRadius = cornerRadius
    self.paintsCanvas = paintsCanvas
    super.init(frame: .zero)
    // Clear only this foreground backing store, never the material below it.
    wantsLayer = true
  }
  required init?(coder: NSCoder) { return nil }
  override var isOpaque: Bool { false }
  override func draw(_ dirtyRect: NSRect) {
    // Buffered nonopaque views must replace the old frame, including pixels
    // exposed by a changed corner/clip. Source-over alpha would retain trails.
    NSColor.clear.setFill()
    dirtyRect.fill(using: .copy)
    let count = max(0, headers.count - 1)
    let rowHeight =
      group && count > 0
      ? (bounds.height - headerHeight) / CGFloat(count) - OverlayIntercomWidgetLayout.gap
      : bounds.height
    var top = bounds.maxY
    for (index, header) in headers.enumerated() {
      let height = group && index == 0 ? headerHeight : rowHeight
      let rect = NSRect(x: bounds.minX, y: top - height, width: bounds.width, height: height)
      guard height > 0 else { continue }
      let path = NSBezierPath(
        roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: cornerRadius, yRadius: cornerRadius)
      if paintsCanvas {
        // Header-only detached-card feedback retains its existing canvas.
        palette.desktopBackground.nsColor.withAlphaComponent(0.92).setFill()
        path.fill()
        palette.primaryText.nsColor.withAlphaComponent(0.45).setStroke()
        path.lineWidth = 1
        path.stroke()
      }
      if let header {
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        if let content = header.content {
          NSGraphicsContext.saveGraphicsState()
          let body = NSRect(
            x: rect.minX, y: rect.minY, width: rect.width,
            height: max(0, rect.height - header.image.size.height))
          NSBezierPath(rect: body).addClip()
          // A gesture repaints this bitmap only. Anchor at the top-left and
          // clip at the new edges: never rescale text or relayout Markdown.
          content.draw(
            in: NSRect(
              x: body.minX, y: body.maxY - content.size.height,
              width: content.size.width, height: content.size.height),
            from: .zero, operation: .sourceOver, fraction: 1)
          NSGraphicsContext.restoreGraphicsState()
        }
        let image = header.image
        let rightWidth = image.size.width - header.splitX
        let rightX = rect.maxX - rightWidth
        let y = rect.maxY - image.size.height
        // Extend the empty gutter, not glyphs. The captured trailing fragment
        // includes the original right inset and follows the new frame exactly.
        if rightX > rect.minX + header.splitX, header.splitX >= 1 {
          image.draw(
            in: NSRect(
              x: rect.minX + header.splitX, y: y,
              width: rightX - rect.minX - header.splitX, height: image.size.height),
            from: NSRect(x: header.splitX - 1, y: 0, width: 1, height: image.size.height),
            operation: .sourceOver, fraction: 1)
        }
        let leftWidth = min(header.splitX, max(0, rightX - rect.minX))
        if leftWidth > 0 {
          image.draw(
            in: NSRect(x: rect.minX, y: y, width: leftWidth, height: image.size.height),
            from: NSRect(x: 0, y: 0, width: leftWidth, height: image.size.height),
            operation: .sourceOver, fraction: 1)
        }
        if rightWidth > 0 {
          image.draw(
            in: NSRect(x: rightX, y: y, width: rightWidth, height: image.size.height),
            from: NSRect(x: header.splitX, y: 0, width: rightWidth, height: image.size.height),
            operation: .sourceOver, fraction: 1)
        }
        NSGraphicsContext.restoreGraphicsState()
      }
      top = rect.minY - OverlayIntercomWidgetLayout.gap
    }
  }
}

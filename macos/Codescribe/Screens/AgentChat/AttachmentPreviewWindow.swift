import AppKit
import ImageIO
import Observation
import PaperKit
import PencilKit
import SwiftUI

/// Nightly builds open the attachment preview as its own resizable window with
/// system Markup. Stable keeps the fixed sheet: with the gate off, every
/// presenter takes its original `.sheet` branch unchanged.
enum AttachmentPreviewPresentation {
  static func usesWindow(in bundle: Bundle = .main) -> Bool {
    BuildChannel.isNightly(in: bundle)
  }
}

/// The preview window. Non-activating like the overlay it opens from, so the
/// app the user is working in keeps its activation, but it can become key:
/// Markup text boxes need the keyboard.
@MainActor
final class AttachmentPreviewPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}

/// Owns one preview window per attachment path. A second click on the same
/// attachment brings its window forward instead of opening another one.
@MainActor
final class AttachmentPreviewWindowController: NSObject, NSWindowDelegate {
  static let defaultContentSize = NSSize(width: 560, height: 520)
  static let minimumContentSize = NSSize(width: 460, height: 400)

  private static var openWindows: [String: AttachmentPreviewWindowController] = [:]

  /// Opens (or focuses) the preview window above `parent`.
  /// - Parameters:
  ///   - onRemove: removes the attachment the window currently shows.
  ///   - onAnnotated: repoints the attachment from the shown file to the
  ///     annotated copy. Markup is offered only when this is present, so a
  ///     sent message (nothing left to repoint) previews without it.
  static func present(
    _ attachment: MessageAttachment,
    from parent: NSWindow? = nil,
    onRemove: ((_ current: URL?) -> Void)? = nil,
    onAnnotated: ((_ current: URL, _ annotated: URL) -> Void)? = nil
  ) {
    let key = registryKey(for: attachment)
    if let existing = openWindows[key] {
      existing.panel.makeKeyAndOrderFront(nil)
      return
    }
    let controller = AttachmentPreviewWindowController(
      attachment: attachment, onRemove: onRemove, onAnnotated: onAnnotated)
    openWindows[key] = controller
    // The click that asked for the preview names the chat window it came from.
    controller.show(above: parent ?? NSApp.currentEvent?.window ?? NSApp.keyWindow)
  }

  static func registryKey(for attachment: MessageAttachment) -> String {
    attachment.url?.standardizedFileURL.path ?? "name:\(attachment.name)"
  }

  private let panel: AttachmentPreviewPanel
  private var attachment: MessageAttachment
  private let onRemove: ((URL?) -> Void)?
  private let onAnnotated: ((URL, URL) -> Void)?

  private init(
    attachment: MessageAttachment,
    onRemove: ((URL?) -> Void)?,
    onAnnotated: ((URL, URL) -> Void)?
  ) {
    self.attachment = attachment
    self.onRemove = onRemove
    self.onAnnotated = onAnnotated
    panel = AttachmentPreviewPanel(
      contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .nonactivatingPanel],
      backing: .buffered,
      defer: false)
    super.init()
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.isFloatingPanel = true
    panel.becomesKeyOnlyIfNeeded = false
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.contentMinSize = Self.minimumContentSize
    panel.tabbingMode = .disallowed
    panel.delegate = self
    panel.identifier = NSUserInterfaceItemIdentifier("attachment-preview-window")
    render()
  }

  private func render() {
    panel.title = attachment.name
    panel.representedURL = attachment.url
    var sheet = AttachmentPreviewSheet(attachment: attachment)
    if let onRemove {
      // The sheet closes itself through `onClose` after removing.
      sheet.onRemove = { [weak self] in onRemove(self?.attachment.url) }
    }
    sheet.onClose = { [weak self] in self?.panel.close() }
    if let onAnnotated, let current = attachment.url {
      sheet.onAnnotated = { [weak self] annotated in
        onAnnotated(current, annotated)
        self?.repoint(to: annotated)
      }
    }
    // A new identity per file: the hosted sheet reloads its image and drops
    // the finished Markup session instead of keeping the previous state.
    let root = sheet.id(Self.registryKey(for: attachment))
    if let hosting = panel.contentViewController as? NSHostingController<AnyView> {
      hosting.rootView = AnyView(root)
    } else {
      let hosting = NSHostingController(rootView: AnyView(root))
      hosting.sizingOptions = []
      panel.contentViewController = hosting
      panel.setContentSize(Self.defaultContentSize)
    }
  }

  private func repoint(to annotated: URL) {
    let oldKey = Self.registryKey(for: attachment)
    attachment = MessageAttachment(name: annotated.lastPathComponent, url: annotated)
    Self.openWindows[oldKey] = nil
    Self.openWindows[Self.registryKey(for: attachment)] = self
    render()
  }

  private func show(above parent: NSWindow?) {
    // Above the chat: never below the window it was opened from, and at least
    // floating so the overlay (itself floating) does not cover it.
    let parentLevel = parent?.level ?? .floating
    panel.level = parentLevel.rawValue > NSWindow.Level.floating.rawValue ? parentLevel : .floating
    if let parent, let screen = parent.screen ?? NSScreen.main {
      let visible = screen.visibleFrame.insetBy(dx: 12, dy: 12)
      let size = NSSize(
        width: min(panel.frame.width, max(1, visible.width)),
        height: min(panel.frame.height, max(1, visible.height)))
      let contentSize = panel.contentRect(forFrameRect: NSRect(origin: .zero, size: size)).size
      panel.contentMinSize = NSSize(
        width: min(Self.minimumContentSize.width, max(1, contentSize.width)),
        height: min(Self.minimumContentSize.height, max(1, contentSize.height)))
      var origin = NSPoint(
        x: parent.frame.midX - size.width / 2,
        y: parent.frame.midY - size.height / 2)
      origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
      origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
      panel.setFrame(NSRect(origin: origin, size: size), display: false)
    } else {
      panel.center()
    }
    panel.makeKeyAndOrderFront(nil)
  }

  func windowWillClose(_ notification: Notification) {
    let key = Self.registryKey(for: attachment)
    if Self.openWindows[key] === self { Self.openWindows[key] = nil }
  }
}

// MARK: - Markup

enum AttachmentMarkupGeometry {
  /// Computes the proportional pixel-to-viewport scale that both normalizes
  /// Retina (`2x`/`3x`) captures to their logical point dimensions and fits
  /// images larger than the editor into `viewport`.
  static func fittedScale(
    canvas: CGSize,
    pointSize: CGSize = .zero,
    viewport: CGSize
  ) -> CGFloat {
    let resolvedPointWidth = pointSize.width > 0 ? pointSize.width : canvas.width
    let resolvedPointHeight = pointSize.height > 0 ? pointSize.height : canvas.height
    let naturalScale = min(
      1.0,
      min(
        resolvedPointWidth / max(canvas.width, 1),
        resolvedPointHeight / max(canvas.height, 1)))
    let viewportFit = min(
      viewport.width / max(canvas.width, 1),
      viewport.height / max(canvas.height, 1))
    return max(0.02, min(naturalScale, viewportFit))
  }

  /// Computes the canvas-space visible rectangle that `PaperMarkupViewController`
  /// maps onto `viewport` so the Retina-normalized image fits proportionally and
  /// stays centered with uniform horizontal and vertical scale (`sx == sy`).
  static func fittedVisibleFrame(
    canvas: CGRect,
    pointSize: CGSize = .zero,
    viewport: CGSize
  ) -> CGRect {
    guard viewport.width > 1, viewport.height > 1,
      canvas.width > 0, canvas.height > 0
    else { return canvas }
    let scale = fittedScale(canvas: canvas.size, pointSize: pointSize, viewport: viewport)
    let visibleWidth = viewport.width / scale
    let visibleHeight = viewport.height / scale
    return CGRect(
      x: canvas.midX - visibleWidth / 2,
      y: canvas.midY - visibleHeight / 2,
      width: visibleWidth,
      height: visibleHeight)
  }

  /// Computes a zoom range for `PaperMarkupViewController` that allows fitting
  /// high-DPI pixel canvases inside a point-sized viewport without locking the
  /// minimum zoom to 100% pixel scale.
  static func fittedZoomRange(
    canvas: CGSize,
    pointSize: CGSize = .zero,
    viewport: CGSize
  ) -> ClosedRange<CGFloat> {
    let fit = fittedScale(canvas: canvas, pointSize: pointSize, viewport: viewport)
    return min(0.05, fit * 0.5)...max(4.0, fit * 4.0)
  }

  /// Returns whether `PaperMarkupViewController.contentVisibleFrame` has converged
  /// to the target fitted visible frame within PaperKit's XPC rounding tolerance.
  static func visibleFrameMatches(_ actual: CGRect, target: CGRect) -> Bool {
    guard !actual.isNull, !actual.isEmpty, !actual.isInfinite,
      actual.width > 0, actual.height > 0,
      target.width > 0, target.height > 0
    else { return false }
    let widthError = abs(actual.width - target.width) / target.width
    let heightError = abs(actual.height - target.height) / target.height
    let midXError = abs(actual.midX - target.midX)
    let midYError = abs(actual.midY - target.midY)
    return widthError <= 0.03
      && heightError <= 0.03
      && midXError <= max(2.0, target.width * 0.03)
      && midYError <= max(2.0, target.height * 0.03)
  }

  /// Default stroke width scaled to the pixel canvas so inserted shapes remain
  /// legible on Retina captures without overpowering small images.
  static func defaultShapeLineWidth(canvas: CGSize) -> CGFloat {
    max(4, min(24, round(min(canvas.width, canvas.height) * 0.006)))
  }

  /// Stroke width scaled to the pixel canvas and adjusted by the selected
  /// drawing tool's thickness relative to its ink default.
  static func shapeLineWidth(
    canvas: CGSize,
    inkingTool: PKInkingTool? = nil
  ) -> CGFloat {
    let base = defaultShapeLineWidth(canvas: canvas)
    guard let tool = inkingTool else { return base }
    let defaultW = max(tool.inkType.defaultWidth, 0.1)
    let range = tool.inkType.validWidthRange
    if abs(tool.width - defaultW) <= 0.01 {
      return base
    }
    let factor: CGFloat
    if tool.width < defaultW, defaultW > range.lowerBound {
      let t = max(0, min(1, (tool.width - range.lowerBound) / (defaultW - range.lowerBound)))
      factor = 0.5 + 0.5 * t
    } else if tool.width > defaultW, range.upperBound > defaultW {
      let t = max(0, min(1, (tool.width - defaultW) / (range.upperBound - defaultW)))
      factor = 1.0 + 1.5 * t
    } else {
      factor = tool.width / defaultW
    }
    return max(2, min(48, round(base * factor)))
  }

  /// Resolves the stroke color from the active drawing tool in sRGB, falling
  /// back to high-contrast red when no tool is provided or its alpha is zero.
  static func shapeStrokeColor(from inkingTool: PKInkingTool? = nil) -> CGColor {
    let fallback = CGColor(srgbRed: 0.95, green: 0.23, blue: 0.23, alpha: 1.0)
    guard let toolColor = inkingTool?.color else { return fallback }
    let srgb = toolColor.usingColorSpace(.sRGB) ?? toolColor
    return srgb.alphaComponent > 0.01 ? srgb.cgColor : fallback
  }

  /// Unfilled shape configuration that inherits the active drawing tool's
  /// stroke color and thickness when available, falling back to high-contrast
  /// red so inserting a shape highlights content instead of covering it in black.
  static func defaultShapeConfiguration(
    for type: ShapeConfiguration.Shape,
    canvas: CGSize,
    inkingTool: PKInkingTool? = nil
  ) -> ShapeConfiguration {
    ShapeConfiguration(
      type: type,
      fillColor: nil,
      strokeColor: shapeStrokeColor(from: inkingTool),
      lineWidth: shapeLineWidth(canvas: canvas, inkingTool: inkingTool))
  }

  /// Centers a newly inserted shape inside the currently visible portion of the
  /// canvas, falling back to the full canvas when the visible frame is empty.
  static func defaultShapeFrame(in visibleFrame: CGRect, canvas: CGRect) -> CGRect {
    let intersection = visibleFrame.intersection(canvas)
    let target: CGRect
    if !intersection.isNull, !intersection.isEmpty, !intersection.isInfinite,
      intersection.width > 0, intersection.height > 0
    {
      target = intersection
    } else {
      target = canvas
    }
    let side = min(
      max(48, round(min(target.width, target.height) * 0.28)),
      min(target.width, target.height))
    return CGRect(
      x: target.midX - side / 2,
      y: target.midY - side / 2,
      width: side,
      height: side)
  }

  /// Maps a point in top-left flipped view coordinates onto the pixel canvas.
  static func canvasPoint(
    from viewPoint: CGPoint,
    in viewBounds: CGRect,
    visibleFrame: CGRect,
    canvas: CGRect
  ) -> CGPoint {
    guard viewBounds.width > 1, viewBounds.height > 1,
      visibleFrame.width > 0, visibleFrame.height > 0
    else { return CGPoint(x: canvas.midX, y: canvas.midY) }
    let nx = (viewPoint.x - viewBounds.minX) / viewBounds.width
    let ny = (viewPoint.y - viewBounds.minY) / viewBounds.height
    let cx = min(max(visibleFrame.minX + nx * visibleFrame.width, canvas.minX), canvas.maxX)
    let cy = min(max(visibleFrame.minY + ny * visibleFrame.height, canvas.minY), canvas.maxY)
    return CGPoint(x: cx, y: cy)
  }

  /// Maps a canvas-space rectangle into top-left flipped view coordinates.
  static func viewRect(
    from canvasRect: CGRect,
    in viewBounds: CGRect,
    visibleFrame: CGRect
  ) -> CGRect {
    guard viewBounds.width > 1, viewBounds.height > 1,
      visibleFrame.width > 0, visibleFrame.height > 0
    else { return .zero }
    let vx = viewBounds.minX + ((canvasRect.minX - visibleFrame.minX) / visibleFrame.width) * viewBounds.width
    let vy = viewBounds.minY + ((canvasRect.minY - visibleFrame.minY) / visibleFrame.height) * viewBounds.height
    let vw = (canvasRect.width / visibleFrame.width) * viewBounds.width
    let vh = (canvasRect.height / visibleFrame.height) * viewBounds.height
    return CGRect(x: vx, y: vy, width: vw, height: vh)
  }

  /// Normalizes two drag endpoints in canvas coordinates into a clamped shape
  /// bounding box with at least `minimumSide` width and height.
  static func draggedShapeFrame(
    from start: CGPoint,
    to end: CGPoint,
    in canvas: CGRect,
    minimumSide: CGFloat = 24
  ) -> CGRect {
    let rawMinX = min(start.x, end.x)
    let rawMaxX = max(start.x, end.x)
    let rawMinY = min(start.y, end.y)
    let rawMaxY = max(start.y, end.y)
    let width = max(minimumSide, rawMaxX - rawMinX)
    let height = max(minimumSide, rawMaxY - rawMinY)
    let clampedX = min(max(rawMinX, canvas.minX), max(canvas.minX, canvas.maxX - width))
    let clampedY = min(max(rawMinY, canvas.minY), max(canvas.minY, canvas.maxY - height))
    return CGRect(
      x: clampedX,
      y: clampedY,
      width: min(width, canvas.width),
      height: min(height, canvas.height))
  }

  /// Returns true when `point` sits on the border or resize-handle perimeter
  /// of `viewRect`, leaving the interior and exterior free for rubber-band
  /// drag placement.
  static func isNearShapeHandleRing(
    point: CGPoint,
    in viewRect: CGRect,
    handleMargin: CGFloat = 14
  ) -> Bool {
    guard !viewRect.isNull, !viewRect.isEmpty else { return false }
    let outer = viewRect.insetBy(dx: -handleMargin, dy: -handleMargin)
    guard outer.contains(point) else { return false }
    let innerWidth = viewRect.width - handleMargin * 2
    let innerHeight = viewRect.height - handleMargin * 2
    guard innerWidth > 8, innerHeight > 8 else { return true }
    let inner = viewRect.insetBy(dx: handleMargin, dy: handleMargin)
    return !inner.contains(point)
  }
}

/// One Markup pass over an image: the system PaperKit editor and toolbar over
/// the untouched original, flattened to a PNG on save.
@MainActor
@Observable
final class AttachmentMarkupSession {
  enum PendingShapeKind: Equatable {
    case shape(ShapeConfiguration.Shape)
    case line(startMarker: Bool, endMarker: Bool)
  }

  struct PendingShapePlacement {
    let baseMarkup: PaperMarkup
    let kind: PendingShapeKind
    let configuration: ShapeConfiguration
    let defaultCanvasFrame: CGRect
  }

  let image: CGImage
  /// Image pixels; the markup canvas, the editor's content view and the
  /// flattened PNG all share this coordinate space.
  let canvas: CGRect
  let pointSize: CGSize
  let paper: PaperMarkupViewController
  let toolbar: MarkupToolbarViewController
  private let initialMarkup: PaperMarkup
  private var history: [PaperMarkup]
  private var historyIndex = 0
  private var isMutatingMarkupProgrammatically = false
  private(set) var canUndo = false
  private(set) var canRedo = false
  private var activeInkingTool: PKInkingTool?
  private(set) var pendingShapePlacement: PendingShapePlacement?
  private var pendingSelectionElementData: Data?
  private var lastFittedViewportSize: CGSize = .zero
  private var pendingViewportFit = true
  private var fitAttemptsForViewport = 0

  init?(url: URL) {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      image.width > 0, image.height > 0
    else { return nil }
    let canvas = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    let initialMarkup = PaperMarkup(bounds: canvas)
    let paper = PaperMarkupViewController(markup: initialMarkup, supportedFeatureSet: .latest)
    let toolbar = MarkupToolbarViewController(supportedFeatureSet: .latest)

    // Resolve point size from DPI metadata or NSImage to preserve Retina 2x scale on export.
    var resolvedPointSize =
      NSImage(contentsOf: url)?.size ?? CGSize(width: image.width, height: image.height)
    if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
      let dpiW = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue
      let dpiH = (props[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue
      if let dpiW, let dpiH, dpiW > 0, dpiH > 0 {
        let ptW = CGFloat(image.width) * 72.0 / CGFloat(dpiW)
        let ptH = CGFloat(image.height) * 72.0 / CGFloat(dpiH)
        resolvedPointSize = CGSize(width: ptW, height: ptH)
      }
    }

    self.image = image
    self.canvas = canvas
    self.pointSize = resolvedPointSize
    self.initialMarkup = initialMarkup
    self.history = [initialMarkup]
    self.paper = paper
    self.toolbar = toolbar
    paper.delegate = self
    toolbar.delegate = self

    // The original sits under the markup as content, not as a markup
    // element, so no tool can move or delete the screenshot itself.
    let imageView = NSImageView(frame: canvas)
    imageView.image = NSImage(cgImage: image, size: canvas.size)
    imageView.imageScaling = .scaleAxesIndependently
    paper.contentView = imageView
    paper.zoomRange = 0.05...4.0
    paper.setContentVisibleFrame(canvas, animated: false)
  }

  /// Active inking tool chosen by the user in the toolbar, preserving the last
  /// selected pen/marker color and stroke thickness across selection or eraser
  /// mode switches. Returns `nil` before any drawing tool customization so
  /// untouched sessions keep the high-contrast red shape default.
  var currentInkingTool: PKInkingTool? {
    if let activeInkingTool {
      return activeInkingTool
    }
    if let inking = toolbar.selectedDrawingTool as? PKInkingTool,
      !Self.isUntouchedFactoryToolbarTool(inking)
    {
      return inking
    }
    return nil
  }

  private static func isUntouchedFactoryToolbarTool(_ tool: PKInkingTool) -> Bool {
    guard tool.inkType == .monoline, abs(tool.width - 0.5) < 0.01 else { return false }
    let srgb = tool.color.usingColorSpace(.sRGB) ?? tool.color
    return srgb.redComponent < 0.02 && srgb.greenComponent < 0.02 && srgb.blueComponent < 0.02
  }

  /// Effective visible canvas rectangle, falling back to the fitted viewport
  /// frame when PaperKit has not yet reported a non-empty visible frame.
  var effectiveVisibleFrame: CGRect {
    let live = paper.contentVisibleFrame
    if !live.isNull, !live.isEmpty, !live.isInfinite, live.width > 1, live.height > 1 {
      return live
    }
    if lastFittedViewportSize.width > 1, lastFittedViewportSize.height > 1 {
      return AttachmentMarkupGeometry.fittedVisibleFrame(
        canvas: canvas, pointSize: pointSize, viewport: lastFittedViewportSize)
    }
    return canvas
  }

  func clearPendingShapePlacement() {
    pendingShapePlacement = nil
  }

  func undo() {
    clearPendingShapePlacement()
    guard historyIndex > 0 else { return }
    historyIndex -= 1
    syncHistoryFlags()
    applyHistorySnapshot(history[historyIndex])
  }

  func redo() {
    clearPendingShapePlacement()
    guard historyIndex + 1 < history.count else { return }
    historyIndex += 1
    syncHistoryFlags()
    applyHistorySnapshot(history[historyIndex])
  }

  private func applyHistorySnapshot(_ target: PaperMarkup) {
    isMutatingMarkupProgrammatically = true
    defer { isMutatingMarkupProgrammatically = false }
    if #available(macOS 27.0, *), var current = paper.markup {
      let targetIDs = Set(target.subelements.ids)
      for id in Array(current.subelements.ids) where !targetIDs.contains(id) {
        current.subelements.removeElement(for: id)
      }
      for element in target.subelements {
        current.subelements.updateOrAppend(element)
      }
      paper.markup = current
      history[historyIndex] = paper.markup ?? current
    } else {
      paper.markup = target
    }
  }

  private func syncHistoryFlags() {
    canUndo = historyIndex > 0
    canRedo = historyIndex + 1 < history.count
  }

  private func recordMarkup(_ updated: PaperMarkup, replacingCurrentStep: Bool = false) {
    if replacingCurrentStep, historyIndex > 0 {
      history[historyIndex] = updated
    } else if updated != history[historyIndex] {
      if historyIndex + 1 < history.count {
        history.removeSubrange((historyIndex + 1)...)
      }
      history.append(updated)
      historyIndex = history.count - 1
    }
    syncHistoryFlags()
  }

  private func setPaperMarkupProgrammatically(
    _ updated: PaperMarkup,
    replacingCurrentStep: Bool = false,
    selectingLatestElement: Bool = false
  ) {
    isMutatingMarkupProgrammatically = true
    paper.markup = updated
    if selectingLatestElement {
      activateSelectionForLatestElement(in: paper.markup ?? updated)
    }
    isMutatingMarkupProgrammatically = false
    recordMarkup(paper.markup ?? updated, replacingCurrentStep: replacingCurrentStep)
  }

  private func activateSelectionForLatestElement(in updated: PaperMarkup) {
    toolbar.selectedIndirectPointerTouchMode = .selection
    paper.indirectPointerTouchMode = .selection
    if #available(macOS 27.0, *), let lastID = updated.subelements.ids.last {
      paper.selection = [lastID]
      pendingSelectionElementData = lastID.rawValue
    }
  }

  /// Replaces the just-inserted centered shape or line with a user-dragged
  /// frame on the canvas and keeps the element selected for handle adjustments.
  func commitDraggedShape(from start: CGPoint, to end: CGPoint) {
    guard let pending = pendingShapePlacement else { return }
    pendingShapePlacement = nil
    var updated = paper.markup ?? pending.baseMarkup
    if #available(macOS 27.0, *) {
      switch pending.kind {
      case .shape:
        let frame = AttachmentMarkupGeometry.draggedShapeFrame(
          from: start, to: end, in: canvas)
        if case .shape(let shapeID) = updated.subelements.ids.last,
          updated.subelements[shapeID] != nil
        {
          updated.subelements[shapeID]?.frame = frame
        } else {
          if let lastID = updated.subelements.ids.last {
            updated.subelements.removeElement(for: lastID)
          }
          updated.insertNewShape(configuration: pending.configuration, frame: frame)
        }
      case .line(let startMarker, let endMarker):
        if let lastID = updated.subelements.ids.last {
          updated.subelements.removeElement(for: lastID)
        }
        updated.insertNewLine(
          configuration: pending.configuration,
          from: start,
          to: end,
          startMarker: startMarker,
          endMarker: endMarker)
      }
    } else {
      updated = pending.baseMarkup
      switch pending.kind {
      case .shape:
        let frame = AttachmentMarkupGeometry.draggedShapeFrame(
          from: start, to: end, in: canvas)
        updated.insertNewShape(configuration: pending.configuration, frame: frame)
      case .line(let startMarker, let endMarker):
        updated.insertNewLine(
          configuration: pending.configuration,
          from: start,
          to: end,
          startMarker: startMarker,
          endMarker: endMarker)
      }
    }
    setPaperMarkupProgrammatically(
      updated,
      replacingCurrentStep: true,
      selectingLatestElement: true)
  }

  func fitCanvasToViewport(_ viewportSize: CGSize) {
    guard viewportSize.width > 1, viewportSize.height > 1 else { return }
    if viewportSize != lastFittedViewportSize {
      lastFittedViewportSize = viewportSize
      pendingViewportFit = true
      fitAttemptsForViewport = 0
    }
    applyViewportFit(viewportSize)
  }

  private func applyViewportFit(_ viewportSize: CGSize) {
    guard viewportSize.width > 1, viewportSize.height > 1 else { return }
    let target = AttachmentMarkupGeometry.fittedVisibleFrame(
      canvas: canvas, pointSize: pointSize, viewport: viewportSize)
    paper.zoomRange = AttachmentMarkupGeometry.fittedZoomRange(
      canvas: canvas.size, pointSize: pointSize, viewport: viewportSize)
    // PaperKit's out-of-process LinkedNotesUIService requires a two-step
    // setContentVisibleFrame pass when transitioning zoom scale across zoomRange updates.
    paper.setContentVisibleFrame(target, animated: false)
    paper.setContentVisibleFrame(target, animated: false)
  }

  var hasChanges: Bool {
    guard let current = paper.markup else { return false }
    if #available(macOS 27.0, *) {
      if current.subelements.isEmpty && initialMarkup.subelements.isEmpty {
        return false
      }
    }
    return current != initialMarkup
  }

  /// The original pixels with the markup drawn on top, encoded as PNG.
  func flattenedPNG() async -> Data? {
    let markup = paper.markup ?? initialMarkup
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil,
        width: image.width,
        height: image.height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }

    // 1. Draw the untouched original pixels. In default CGContext coordinate space
    //    (origin at bottom-left), drawing `image` in `canvas` maps the image upright
    //    into bitmap memory (top of image at row 0).
    context.draw(image, in: canvas)

    // 2. PaperMarkup records and renders strokes in top-left-origin coordinates (y=0
    //    at top, y increasing downwards). To render annotations in the exact geometry
    //    where drawn without vertical inversion or offset, flip the graphics context's
    //    CTM so (0,0) is at the top-left of the canvas.
    context.saveGState()
    context.translateBy(x: 0, y: CGFloat(image.height))
    context.scaleBy(x: 1.0, y: -1.0)
    // The canvas is a screenshot, not app chrome: render light-style markup.
    await markup.draw(
      in: context, frame: canvas, options: RenderingOptions(darkUserInterfaceStyle: false))
    context.restoreGState()

    guard let flattened = context.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: flattened)
    rep.size = pointSize
    return rep.representation(using: .png, properties: [:])
  }
}

extension AttachmentMarkupSession: @preconcurrency MarkupToolbarViewController.Delegate {
  func markupToolbarViewController(
    _ markupToolbarViewController: MarkupToolbarViewController,
    insertNewShape type: ShapeConfiguration.Shape
  ) {
    let baseMarkup = paper.markup ?? initialMarkup
    let config = AttachmentMarkupGeometry.defaultShapeConfiguration(
      for: type, canvas: canvas.size, inkingTool: currentInkingTool)
    let frame = AttachmentMarkupGeometry.defaultShapeFrame(
      in: effectiveVisibleFrame, canvas: canvas)
    var updated = baseMarkup
    updated.insertNewShape(configuration: config, frame: frame)
    setPaperMarkupProgrammatically(
      updated,
      replacingCurrentStep: false,
      selectingLatestElement: true)
    pendingShapePlacement = PendingShapePlacement(
      baseMarkup: baseMarkup,
      kind: .shape(type),
      configuration: config,
      defaultCanvasFrame: frame)
  }

  func markupToolbarViewControllerInsertNewTextbox(
    _ markupToolbarViewController: MarkupToolbarViewController
  ) {
    clearPendingShapePlacement()
    toolbar.selectedIndirectPointerTouchMode = .selection
    paper.indirectPointerTouchMode = .selection
    paper.markupToolbarViewControllerInsertNewTextbox(markupToolbarViewController)
    if let current = paper.markup {
      recordMarkup(current)
    }
  }

  func markupToolbarViewController(
    _ markupToolbarViewController: MarkupToolbarViewController,
    insertNewLineWithStartMarker lineStartMarker: Bool,
    endMarker lineEndMarker: Bool
  ) {
    let baseMarkup = paper.markup ?? initialMarkup
    let config = AttachmentMarkupGeometry.defaultShapeConfiguration(
      for: .line, canvas: canvas.size, inkingTool: currentInkingTool)
    let frame = AttachmentMarkupGeometry.defaultShapeFrame(
      in: effectiveVisibleFrame, canvas: canvas)
    let start = CGPoint(x: frame.minX, y: frame.maxY)
    let end = CGPoint(x: frame.maxX, y: frame.minY)
    var updated = baseMarkup
    updated.insertNewLine(
      configuration: config,
      from: start,
      to: end,
      startMarker: lineStartMarker,
      endMarker: lineEndMarker)
    setPaperMarkupProgrammatically(
      updated,
      replacingCurrentStep: false,
      selectingLatestElement: true)
    pendingShapePlacement = PendingShapePlacement(
      baseMarkup: baseMarkup,
      kind: .line(startMarker: lineStartMarker, endMarker: lineEndMarker),
      configuration: config,
      defaultCanvasFrame: frame)
  }

  func markupToolbarViewController(
    _ markupToolbarViewController: MarkupToolbarViewController,
    insertNewContents toInsert: PaperMarkup
  ) {
    clearPendingShapePlacement()
    toolbar.selectedIndirectPointerTouchMode = .selection
    paper.indirectPointerTouchMode = .selection
    paper.markupToolbarViewController(
      markupToolbarViewController,
      insertNewContents: toInsert)
    if let current = paper.markup {
      recordMarkup(current)
    }
  }

  func markupToolbarViewControllerSelectedIndirectPointerTouchModeChanged(
    _ toolbar: MarkupToolbarViewController
  ) {
    clearPendingShapePlacement()
    paper.markupToolbarViewControllerSelectedIndirectPointerTouchModeChanged(toolbar)
  }

  func markupToolbarViewControllerSelectedDrawingToolChanged(
    _ toolbar: MarkupToolbarViewController
  ) {
    if let inking = toolbar.selectedDrawingTool as? PKInkingTool {
      activeInkingTool = inking
      if #available(macOS 27.0, *),
        paper.indirectPointerTouchMode == .selection,
        !paper.selection.isEmpty,
        var updated = paper.markup
      {
        let selectedIDs = paper.selection
        let strokeColor = AttachmentMarkupGeometry.shapeStrokeColor(from: inking)
        let lineWidth = AttachmentMarkupGeometry.shapeLineWidth(
          canvas: canvas.size, inkingTool: inking)
        var modified = false
        for elementID in selectedIDs {
          if case .shape(let shapeID) = elementID, updated.subelements[shapeID] != nil {
            updated.subelements[shapeID]?.strokeColor = strokeColor
            updated.subelements[shapeID]?.lineWidth = lineWidth
            modified = true
          }
        }
        if modified {
          setPaperMarkupProgrammatically(
            updated,
            replacingCurrentStep: false,
            selectingLatestElement: false)
          paper.selection = selectedIDs
        }
      }
    }
    paper.markupToolbarViewControllerSelectedDrawingToolChanged(toolbar)
  }
}

extension AttachmentMarkupSession: @preconcurrency PaperMarkupViewController.Delegate {
  func paperMarkupViewControllerDidChangeMarkup(
    _ paperMarkupViewController: PaperMarkupViewController
  ) {
    if !isMutatingMarkupProgrammatically,
      let current = paperMarkupViewController.markup,
      current != history[historyIndex]
    {
      clearPendingShapePlacement()
      recordMarkup(current)
    }
    if #available(macOS 27.0, *), let rawData = pendingSelectionElementData {
      pendingSelectionElementData = nil
      if paperMarkupViewController.selection.isEmpty,
        let elementID = MarkupOrderedSet.ElementID(rawValue: rawData)
      {
        paperMarkupViewController.selection = [elementID]
      }
    }
  }

  func paperMarkupViewControllerDidChangeSelection(
    _ paperMarkupViewController: PaperMarkupViewController
  ) {}

  func paperMarkupViewControllerDidChangeContentVisibleFrame(
    _ paperMarkupViewController: PaperMarkupViewController
  ) {
    let liveViewport = paperMarkupViewController.view.bounds.size
    if liveViewport.width > 1, liveViewport.height > 1,
      liveViewport != lastFittedViewportSize
    {
      lastFittedViewportSize = liveViewport
      pendingViewportFit = true
      fitAttemptsForViewport = 0
    }
    let viewport = lastFittedViewportSize
    guard pendingViewportFit, viewport.width > 1, viewport.height > 1 else { return }
    let target = AttachmentMarkupGeometry.fittedVisibleFrame(
      canvas: canvas, pointSize: pointSize, viewport: viewport)
    if AttachmentMarkupGeometry.visibleFrameMatches(
      paperMarkupViewController.contentVisibleFrame, target: target)
    {
      pendingViewportFit = false
      return
    }
    guard fitAttemptsForViewport < 8 else {
      pendingViewportFit = false
      return
    }
    fitAttemptsForViewport += 1
    applyViewportFit(viewport)
  }

  func paperMarkupViewControllerDidBeginDrawing(
    _ paperMarkupViewController: PaperMarkupViewController
  ) {
    pendingViewportFit = false
    clearPendingShapePlacement()
  }
}

/// One-shot overlay that lets the user drag-to-draw a newly chosen shape or line
/// directly onto the canvas while passing handle clicks on the default-centered
/// shape straight through to PaperKit.
@MainActor
final class AttachmentMarkupShapePlacementView: NSView {
  private unowned let session: AttachmentMarkupSession
  private var dragStartViewPoint: CGPoint?
  private var dragCurrentViewPoint: CGPoint?

  init(session: AttachmentMarkupSession) {
    self.session = session
    super.init(frame: .zero)
    wantsLayer = true
    layer?.backgroundColor = NSColor.clear.cgColor
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  override func resetCursorRects() {
    super.resetCursorRects()
    if session.pendingShapePlacement != nil {
      addCursorRect(bounds, cursor: .crosshair)
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let localPoint = convert(point, from: superview)
    guard bounds.contains(localPoint),
      let pending = session.pendingShapePlacement
    else { return nil }
    let defaultViewRect = AttachmentMarkupGeometry.viewRect(
      from: pending.defaultCanvasFrame,
      in: bounds,
      visibleFrame: session.effectiveVisibleFrame)
    if AttachmentMarkupGeometry.isNearShapeHandleRing(
      point: localPoint, in: defaultViewRect)
    {
      session.clearPendingShapePlacement()
      return nil
    }
    return self
  }

  override func mouseDown(with event: NSEvent) {
    guard session.pendingShapePlacement != nil else { return }
    let pt = convert(event.locationInWindow, from: nil)
    dragStartViewPoint = pt
    dragCurrentViewPoint = pt
    needsDisplay = true
  }

  override func mouseDragged(with event: NSEvent) {
    guard dragStartViewPoint != nil else { return }
    dragCurrentViewPoint = convert(event.locationInWindow, from: nil)
    needsDisplay = true
  }

  override func mouseUp(with event: NSEvent) {
    defer {
      dragStartViewPoint = nil
      dragCurrentViewPoint = nil
      needsDisplay = true
      window?.invalidateCursorRects(for: self)
    }
    guard let startView = dragStartViewPoint else {
      session.clearPendingShapePlacement()
      return
    }
    let endView = convert(event.locationInWindow, from: nil)
    let distance = hypot(endView.x - startView.x, endView.y - startView.y)
    guard distance >= 6 else {
      session.clearPendingShapePlacement()
      return
    }
    let visible = session.effectiveVisibleFrame
    let startCanvas = AttachmentMarkupGeometry.canvasPoint(
      from: startView, in: bounds, visibleFrame: visible, canvas: session.canvas)
    let endCanvas = AttachmentMarkupGeometry.canvasPoint(
      from: endView, in: bounds, visibleFrame: visible, canvas: session.canvas)
    session.commitDraggedShape(from: startCanvas, to: endCanvas)
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard let pending = session.pendingShapePlacement,
      let start = dragStartViewPoint,
      let current = dragCurrentViewPoint,
      hypot(current.x - start.x, current.y - start.y) >= 4,
      let context = NSGraphicsContext.current?.cgContext
    else { return }

    let visible = session.effectiveVisibleFrame
    let scale = bounds.width > 1 && visible.width > 1 ? bounds.width / visible.width : 1
    let strokeWidth = max(2, pending.configuration.lineWidth * scale)
    let strokeColor =
      pending.configuration.strokeColor
      ?? AttachmentMarkupGeometry.shapeStrokeColor()
    context.saveGState()
    context.setStrokeColor(strokeColor)
    context.setLineWidth(strokeWidth)
    context.setLineCap(.round)
    context.setLineJoin(.round)

    switch pending.kind {
    case .line:
      context.move(to: start)
      context.addLine(to: current)
      context.strokePath()
    case .shape(let shapeType):
      let rect = CGRect(
        x: min(start.x, current.x),
        y: min(start.y, current.y),
        width: max(2, abs(current.x - start.x)),
        height: max(2, abs(current.y - start.y)))
      switch shapeType {
      case .ellipse:
        context.strokeEllipse(in: rect)
      case .roundedRectangle, .chatBubble:
        let radius = min(14, min(rect.width, rect.height) * 0.2)
        let path = CGPath(
          roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.addPath(path)
        context.strokePath()
      default:
        context.stroke(rect)
      }
    }
    context.restoreGState()
  }
}

/// Hosts the system Markup toolbar above the PaperKit editor.
struct AttachmentMarkupEditor: NSViewControllerRepresentable {
  let session: AttachmentMarkupSession

  func makeNSViewController(context: Context) -> AttachmentMarkupContainerController {
    AttachmentMarkupContainerController(session: session)
  }

  func updateNSViewController(
    _ controller: AttachmentMarkupContainerController, context: Context
  ) {}
}

@MainActor
final class AttachmentMarkupContainerController: NSViewController {
  private let session: AttachmentMarkupSession
  private var placementOverlay: AttachmentMarkupShapePlacementView?
  private var lastFittedViewportSize: CGSize = .zero

  init(session: AttachmentMarkupSession) {
    self.session = session
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  @objc func undo(_ sender: Any?) {
    session.undo()
  }

  @objc func redo(_ sender: Any?) {
    session.redo()
  }

  override func loadView() {
    let root = NSView()
    addChild(session.toolbar)
    addChild(session.paper)
    let toolbarView = session.toolbar.view
    let paperView = session.paper.view
    let overlay = AttachmentMarkupShapePlacementView(session: session)
    placementOverlay = overlay
    toolbarView.translatesAutoresizingMaskIntoConstraints = false
    paperView.translatesAutoresizingMaskIntoConstraints = false
    overlay.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(paperView)
    root.addSubview(overlay)
    root.addSubview(toolbarView)
    NSLayoutConstraint.activate([
      toolbarView.topAnchor.constraint(equalTo: root.topAnchor),
      toolbarView.centerXAnchor.constraint(equalTo: root.centerXAnchor),
      toolbarView.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor),
      toolbarView.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor),
      paperView.topAnchor.constraint(equalTo: toolbarView.bottomAnchor, constant: 6),
      paperView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      paperView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      paperView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      overlay.topAnchor.constraint(equalTo: paperView.topAnchor),
      overlay.leadingAnchor.constraint(equalTo: paperView.leadingAnchor),
      overlay.trailingAnchor.constraint(equalTo: paperView.trailingAnchor),
      overlay.bottomAnchor.constraint(equalTo: paperView.bottomAnchor),
    ])
    view = root
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    let viewportSize = session.paper.view.bounds.size
    guard viewportSize.width > 1, viewportSize.height > 1,
      viewportSize != lastFittedViewportSize
    else { return }
    lastFittedViewportSize = viewportSize
    session.fitCanvasToViewport(viewportSize)
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    // PaperKit takes keys on the controller (it overrides
    // `acceptsFirstResponder`), not on its view.
    view.window?.makeFirstResponder(session.paper)
  }
}

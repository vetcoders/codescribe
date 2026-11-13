import AppKit
import QuartzCore
import SwiftUI
import XCTest

@testable import Codescribe

@MainActor
final class OverlayResizePreviewTests: XCTestCase {
  func testSplitBusResizeStopsAtBothPaneFloorsWithoutReflowOrFolding() throws {
    let suite = "OverlayResizePreviewTests.splitFloor.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = OverlayState.previewFormatted()
    state.setAgentsLayout(.split)
    state.showAgentMonitor()
    let panel = try XCTUnwrap(
      DictationOverlayWindow.make(
        state: state, textScale: TextScaleController(key: "ResizePreview.splitFloor"),
        sizeDefaults: defaults)
        as? FloatingOverlayPanel)
    defer {
      panel.invalidatePresence()
      panel.close()
    }
    panel.settleFrameTransition()
    let floor = OverlayAgentDrawerLayout.minimumSplitWindowWidth(textScale: 1)
    if panel.frame.width <= floor {
      panel.setContentSize(NSSize(width: floor + 120, height: panel.frame.height))
    }
    XCTAssertGreaterThanOrEqual(panel.presentationMinimumSize.width, floor)
    let initial = panel.frame
    XCTAssertTrue(panel.beginUserResize(edge: .right, at: .zero))
    XCTAssertTrue(panel.updateUserResize(to: NSPoint(x: -2_000, y: 0)))
    XCTAssertGreaterThanOrEqual(panel.resizeGestureFrame.width, floor)
    XCTAssertEqual(panel.frame, initial, "the renderer's geometry remains frozen")
    XCTAssertEqual(state.agentsLayout, .split, "resizing never folds either pane")
    panel.endUserResize()
    panel.settleFrameTransition()
    XCTAssertGreaterThanOrEqual(panel.frame.width, floor)
    XCTAssertEqual(state.agentsLayout, .split)
    XCTAssertEqual(
      OverlayAgentDrawerLayout.minimumWindowWidth(layout: .split, textScale: 1.5), floor * 1.5)
    XCTAssertLessThan(
      OverlayAgentDrawerLayout.minimumWindowWidth(layout: .agents, textScale: 1), floor)
    XCTAssertLessThan(
      OverlayAgentDrawerLayout.minimumWindowWidth(layout: .rail, textScale: 1), floor)
  }

  private final class SourceView: NSView {
    var paints = 0
    override func draw(_ dirtyRect: NSRect) {
      paints += 1
      NSColor.systemBlue.setFill()
      bounds.fill()
    }
  }

  private final class CapturePatternView: NSView {
    let usesFlippedCoordinates: Bool
    var paints = 0
    var captures = 0
    override var isFlipped: Bool { usesFlippedCoordinates }

    init(flipped: Bool) {
      usesFlippedCoordinates = flipped
      super.init(frame: NSRect(x: 0, y: 0, width: 240, height: 200))
    }

    required init?(coder: NSCoder) { nil }

    override func cacheDisplay(in rect: NSRect, to bitmap: NSBitmapImageRep) {
      captures += 1
      super.cacheDisplay(in: rect, to: bitmap)
    }

    override func draw(_ dirtyRect: NSRect) {
      paints += 1
      NSColor.blue.setFill()
      bounds.fill()
      NSColor.green.setFill()
      NSRect(x: 0, y: usesFlippedCoordinates ? 0 : 160, width: 240, height: 40).fill()
      NSColor.red.setFill()
      NSRect(x: 0, y: usesFlippedCoordinates ? 180 : 0, width: 240, height: 20).fill()
    }
  }

  func testExpandedSnapshotCapturesHeaderAndBodyInOneRender() throws {
    for flipped in [false, true] {
      let window = NSPanel(
        contentRect: NSRect(x: 80, y: 80, width: 240, height: 200),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      let source = CapturePatternView(flipped: flipped)
      window.contentView = source
      let initial = window.frame
      let before = source.captures
      let preview = OverlayResizePreview(
        windows: [window], group: false, headerHeight: 40,
        palette: .resolve(ColorScheme.dark), capturesContent: true)
      defer {
        preview.finish()
        window.close()
      }
      XCTAssertEqual(
        source.captures - before, 1,
        "A gesture must not capture the same source separately for its header and body")
      preview.update(frame: initial.insetBy(dx: -40, dy: -30))
      let header = try XCTUnwrap(previewDrawing().headers.compactMap { $0 }.first)
      let body = try XCTUnwrap(header.content)
      XCTAssertEqual(header.image.size, NSSize(width: 240, height: 40))
      XCTAssertEqual(body.size, NSSize(width: 240, height: 160))
      func colour(_ image: NSImage, yFromTop: CGFloat) throws -> NSColor {
        let bitmap = try XCTUnwrap(
          image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        return try XCTUnwrap(
          bitmap.colorAt(
            x: bitmap.pixelsWide / 2,
            y: Int(yFromTop * CGFloat(bitmap.pixelsHigh) / image.size.height))?
            .usingColorSpace(.deviceRGB))
      }
      XCTAssertGreaterThan(try colour(header.image, yFromTop: 20).greenComponent, 0.9)
      XCTAssertGreaterThan(try colour(body, yFromTop: 10).blueComponent, 0.9)
      XCTAssertGreaterThan(try colour(body, yFromTop: 150).redComponent, 0.9)
      XCTAssertEqual(
        window.frame, initial, "Capturing and preview updates keep source layout fixed")
    }
  }

  func testFrozenContentDoesNotRecaptureOrResizeTheSourceDuringDrag() throws {
    let window = NSPanel(
      contentRect: NSRect(x: 80, y: 80, width: 400, height: 300),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let source = SourceView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    window.contentView = source
    window.alphaValue = 0.8
    let initialFrame = window.frame
    var restorations = 0
    let preview = OverlayResizePreview(
      windows: [window], group: false, headerHeight: 40,
      palette: .resolve(ColorScheme.dark), capturesContent: true,
      restore: { _ in restorations += 1 })
    defer {
      preview.finish()
      window.close()
    }
    let capturedPaints = source.paints
    XCTAssertGreaterThan(capturedPaints, 0)
    XCTAssertEqual(window.alphaValue, 0)
    XCTAssertTrue(window.ignoresMouseEvents)
    for step in 0..<12 {
      preview.update(
        frame: NSRect(
          x: 80, y: 80, width: 400 + CGFloat(step) * 10, height: 300 + CGFloat(step) * 5))
      XCTAssertEqual(window.frame, initialFrame, "Markdown keeps its original layout size")
      XCTAssertEqual(source.paints, capturedPaints, "pointer updates must reuse the capture")
    }
    let drawing = try previewDrawing()
    XCTAssertTrue(
      drawing.headers.contains { $0?.content != nil }, "the body must not become a blank plate")
    preview.finish()
    preview.finish()
    XCTAssertEqual(restorations, 1, "finish/cancel restoration is idempotent")
    XCTAssertEqual(window.alphaValue, 0.8)
    XCTAssertFalse(window.ignoresMouseEvents)
  }

  func testFrozenBodyKeepsPixelSizeAndClipsBelowTheHeader() throws {
    let header = NSImage(size: NSSize(width: 200, height: 40), flipped: false) { rect in
      NSColor.green.setFill()
      rect.fill()
      return true
    }
    let body = NSImage(size: NSSize(width: 200, height: 100), flipped: false) { rect in
      NSColor.red.setFill()
      rect.fill()
      NSColor.blue.setFill()
      NSRect(x: 20, y: 0, width: 10, height: 100).fill()
      return true
    }
    let view = OverlayResizePreviewView(
      headers: [.init(image: header, splitX: 100, content: body)], group: false,
      headerHeight: 40, palette: .resolve(ColorScheme.dark), cornerRadius: 0)
    for width in [160 as CGFloat, 400] {
      view.frame = NSRect(x: 0, y: 0, width: width, height: 180)
      let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
      let sx = CGFloat(bitmap.pixelsWide) / view.bounds.width
      let sy = CGFloat(bitmap.pixelsHigh) / view.bounds.height
      func colour(_ x: CGFloat, _ yFromTop: CGFloat) throws -> NSColor {
        try XCTUnwrap(
          bitmap.colorAt(x: Int(x * sx), y: Int(yFromTop * sy))?.usingColorSpace(.deviceRGB))
      }
      let stripe = try colour(25, 70)
      XCTAssertGreaterThan(stripe.blueComponent, 0.8, "body pixels must not stretch with width")
      let adjacent = try colour(40, 70)
      XCTAssertGreaterThan(adjacent.redComponent, 0.8)
      let top = try colour(25, 20)
      XCTAssertGreaterThan(top.greenComponent, 0.8, "body cannot paint over header controls")
    }
  }

  func testRepeatedPreviewPaintDoesNotAccumulateEarlierFrames() throws {
    let view = OverlayResizePreviewView(
      headers: [nil], group: false, headerHeight: 40,
      palette: .resolve(ColorScheme.light), cornerRadius: 10)
    view.frame = NSRect(x: 0, y: 0, width: 120, height: 100)
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 100,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    NSColor.clear.setFill()
    view.bounds.fill(using: .copy)
    view.draw(view.bounds)
    let firstAlpha = try XCTUnwrap(bitmap.colorAt(x: 30, y: 50)).alphaComponent
    for _ in 0..<5 { view.draw(view.bounds) }
    let repeatedAlpha = try XCTUnwrap(bitmap.colorAt(x: 30, y: 50)).alphaComponent
    XCTAssertEqual(
      repeatedAlpha, firstAlpha, accuracy: 0.01,
      "A buffered preview must replace the previous frame, not composite into it")
  }

  func testFrozenCaptureContainsForegroundWithoutTheOldCanvas() throws {
    let source = NSHostingView(
      rootView:
        OverlayCanvasSurface(palette: .resolve(ColorScheme.light)) {
          Rectangle().fill(Color.red).frame(width: 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .environment(\.csReduceTransparencyOverride, false)
        .environment(\.csContrastOverride, .standard))
    source.sizingOptions = []
    let window = NSPanel(
      contentRect: NSRect(x: 80, y: 80, width: 240, height: 200),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.contentView = source
    source.layoutSubtreeIfNeeded()
    let preview = OverlayResizePreview(
      windows: [window], group: false, headerHeight: 40,
      palette: .resolve(ColorScheme.light), capturesContent: true)
    defer {
      preview.finish()
      window.close()
    }
    preview.update(frame: window.frame)
    let drawing = try previewDrawing()
    let header = try XCTUnwrap(drawing.headers.compactMap { $0 }.first)
    let content = try XCTUnwrap(header.content)
    let bitmap = try XCTUnwrap(content.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
    let xScale = CGFloat(bitmap.pixelsWide) / content.size.width
    let y = bitmap.pixelsHigh / 2
    let foreground = try XCTUnwrap(bitmap.colorAt(x: Int(6 * xScale), y: y))
    let canvas = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: y))
    XCTAssertGreaterThan(foreground.alphaComponent, 0.9, "The frozen text/control layer stays")
    XCTAssertLessThan(
      canvas.alphaComponent, 0.05,
      "Old glass and its veil cannot become a smaller solid canvas inside the new frame")
    for point in [
      NSPoint(x: content.size.width - 0.5, y: content.size.height / 2),
      NSPoint(x: content.size.width / 2, y: content.size.height - 0.5),
      NSPoint(x: content.size.width - 6, y: content.size.height - 6),
    ] {
      let oldEdge = try XCTUnwrap(
        bitmap.colorAt(
          x: min(bitmap.pixelsWide - 1, Int(point.x * xScale)),
          y: min(
            bitmap.pixelsHigh - 1, Int(point.y * CGFloat(bitmap.pixelsHigh) / content.size.height)))
      )
      XCTAssertLessThan(
        oldEdge.alphaComponent, 0.05,
        "The old perimeter must not survive inside the enlarged material")
    }
  }

  func testExpandedPreviewMaterialFollowsTheCurrentFrameWithoutResizingSource() throws {
    let window = NSPanel(
      contentRect: NSRect(x: 80, y: 80, width: 400, height: 300),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.contentView = SourceView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let original = window.frame
    let preview = OverlayResizePreview(
      windows: [window], group: false, headerHeight: 40,
      palette: .resolve(ColorScheme.light), capturesContent: true)
    defer {
      preview.finish()
      window.close()
    }
    for size in [NSSize(width: 600, height: 420), NSSize(width: 300, height: 240)] {
      preview.update(frame: NSRect(origin: original.origin, size: size))
      let drawing = try previewDrawing()
      let root = try XCTUnwrap(drawing.window?.contentView)
      if #available(macOS 26, *) {
        let glass = try XCTUnwrap(
          descendants(root).compactMap { $0 as? OverlayDesktopGlassView }.first)
        XCTAssertEqual(glass.convert(glass.bounds, to: root), root.bounds)
      } else {
        XCTAssertTrue(descendants(root).contains { $0 is OverlayDesktopEffectView })
      }
      XCTAssertEqual(window.frame, original, "No per-pointer source/Markdown layout")
    }
  }

  func testExpandedPreviewRetainsTheSourcesReducedTransparencyPolicy() throws {
    let palette = OverlayAppearancePalette.resolve(ColorScheme.light)
    let source = NSHostingView(
      rootView:
        OverlayCanvasSurface(palette: palette, readingTopInset: 40) { Color.clear }
        .environment(\.csReduceTransparencyOverride, true))
    source.sizingOptions = []
    let window = NSPanel(
      contentRect: NSRect(x: 80, y: 80, width: 240, height: 200),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.contentView = source
    source.layoutSubtreeIfNeeded()
    let backing = try XCTUnwrap(OverlayCanvasBackdropView.all(in: source).first)
    XCTAssertTrue(backing.configuration.opaque)
    let wasHidden = backing.isHidden
    let preview = OverlayResizePreview(
      windows: [window], group: false, headerHeight: 40,
      palette: palette, capturesContent: true)
    defer {
      preview.finish()
      window.close()
    }
    XCTAssertEqual(backing.isHidden, wasHidden, "Capture must restore the source's visibility")
    preview.update(frame: NSRect(x: 80, y: 80, width: 500, height: 360))
    let drawing = try previewDrawing()
    let root = try XCTUnwrap(drawing.window?.contentView)
    let resizedBacking = try XCTUnwrap(OverlayCanvasBackdropView.all(in: root).first)
    XCTAssertEqual(resizedBacking.configuration, backing.configuration)
    XCTAssertEqual(resizedBacking.configuration.topInset, 40)
    let veil = try XCTUnwrap(resizedBacking.subviews.first)
    XCTAssertEqual(veil.frame.height, resizedBacking.bounds.height - 40)
    XCTAssertEqual(veil.frame.maxY, resizedBacking.bounds.maxY - 40)
    XCTAssertTrue(
      resizedBacking.configuration.opaque, "Respect the source override, not desktop defaults")
    if #available(macOS 26, *) {
      XCTAssertFalse(descendants(resizedBacking).contains { $0 is NSGlassEffectView })
    } else {
      XCTAssertFalse(descendants(resizedBacking).contains { $0 is NSVisualEffectView })
    }
    // Verify the complete native backdrop owner. A flattened render of the
    // whole AppKit tree replays foreground drawing into a shared export context;
    // it is not a WindowServer-composition oracle. Foreground alpha/painting
    // has separate regression cases, and the real gesture has GUI acceptance.
    root.window?.displayIfNeeded()
    CATransaction.flush()
    let bitmap = try XCTUnwrap(
      resizedBacking.bitmapImageRepForCachingDisplay(in: resizedBacking.bounds))
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
    let layer = try XCTUnwrap(resizedBacking.layer)
    XCTAssertNotNil(drawing.layer)
    XCTAssertFalse(drawing.layer === layer, "Foreground clearing owns a separate backing store")
    let clip = context.cgContext.boundingBoxOfClipPath
    context.cgContext.scaleBy(
      x: clip.width / resizedBacking.bounds.width, y: clip.height / resizedBacking.bounds.height)
    layer.render(in: context.cgContext)
    context.flushGraphics()
    let addedArea = try XCTUnwrap(
      bitmap.colorAt(
        x: bitmap.pixelsWide * 4 / 5, y: bitmap.pixelsHigh / 2))
    XCTAssertGreaterThan(addedArea.alphaComponent, 0.99)
  }

  /// A source shaped like the expanded overlay: a header that owns its own
  /// chrome over a reading canvas that starts below it.
  private func expandedSource(
    palette: OverlayAppearancePalette, mode: OverlayPresentationMode?, headerHeight: CGFloat,
    scheme: ColorScheme = .light
  ) -> (window: NSPanel, view: NSView) {
    let source = NSHostingView(
      rootView:
        OverlayCanvasSurface(palette: palette, readingTopInset: headerHeight) {
          VStack(spacing: 0) {
            if let mode {
              Color.clear.frame(maxWidth: .infinity).frame(height: headerHeight)
                .modifier(OverlayControlGlass.header(for: mode))
            } else {
              Color.clear.frame(height: headerHeight)
            }
            Color.clear
          }
        }
        .environment(\.colorScheme, scheme))
    source.sizingOptions = []
    let window = NSPanel(
      contentRect: NSRect(x: 80, y: 80, width: 240, height: 200),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    window.contentView = source
    source.layoutSubtreeIfNeeded()
    return (window, source)
  }

  /// The preview's header chrome draws in the header's own scheme, whatever
  /// the application's appearance is: both schemes are forced in turn, so one
  /// of them is always the opposite of the ambient one.
  func testPreviewHeaderChromeKeepsTheHeadersOwnAppearance() throws {
    for scheme in [ColorScheme.dark, .light] {
      let palette = OverlayAppearancePalette.resolve(scheme)
      let (window, source) = expandedSource(
        palette: palette, mode: .expanded, headerHeight: 40, scheme: scheme)
      defer { window.close() }
      let anchor = try XCTUnwrap(
        OverlayHeaderChromeAnchorView.find(in: source), "the live header publishes its chrome")
      XCTAssertEqual(anchor.policy?.dark, scheme == .dark)
      XCTAssertEqual(anchor.policy?.cornerRadius, CSRadius.window)
      let preview = OverlayResizePreview(
        windows: [window], group: false, headerHeight: 40,
        palette: palette, cornerRadius: CSRadius.window, capturesContent: true)
      defer { preview.finish() }
      preview.update(frame: NSRect(x: 80, y: 80, width: 420, height: 300))
      let root = try XCTUnwrap(try previewDrawing().window?.contentView)
      let chrome = try XCTUnwrap(previewHeaderChrome(in: root))
      let expected: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
      XCTAssertEqual(chrome.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), expected)
      let material = try XCTUnwrap(chrome.subviews.first)
      XCTAssertEqual(material.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), expected)
    }
  }

  private func previewHeaderChrome(in root: NSView) -> NSView? {
    descendants(root).first { $0.identifier?.rawValue == "overlay-resize-preview-header-chrome" }
  }

  /// The expanded header's glass is not part of the frozen bitmap and the
  /// reading material starts below the header, so the preview has to carry a
  /// live chrome of its own for the header band, at every size of the gesture.
  func testExpandedPreviewCarriesLiveChromeForTheHeaderBand() throws {
    let palette = OverlayAppearancePalette.resolve(ColorScheme.light)
    let headerHeight: CGFloat = 40
    let (window, source) = expandedSource(
      palette: palette, mode: .expanded, headerHeight: headerHeight)
    let original = window.frame
    let sourceBackdrop = try XCTUnwrap(OverlayCanvasBackdropView.all(in: source).first)
    let wasHidden = sourceBackdrop.isHidden
    let preview = OverlayResizePreview(
      windows: [window], group: false, headerHeight: headerHeight,
      palette: palette, cornerRadius: CSRadius.window, capturesContent: true)
    // A failed expectation must not leave this preview on screen for the
    // tests that follow; finishing twice is part of the contract.
    defer {
      preview.finish()
      window.close()
    }
    XCTAssertEqual(sourceBackdrop.isHidden, wasHidden)

    for size in [
      NSSize(width: 600, height: 420), NSSize(width: 300, height: 240),
      NSSize(width: 520, height: 300),
    ] {
      preview.update(frame: NSRect(origin: original.origin, size: size))
      let drawing = try previewDrawing()
      let root = try XCTUnwrap(drawing.window?.contentView)
      let chrome = try XCTUnwrap(
        previewHeaderChrome(in: root), "the header band has no material at \(size)")
      XCTAssertEqual(
        chrome.convert(chrome.bounds, to: root),
        NSRect(
          x: 0, y: root.bounds.maxY - headerHeight, width: root.bounds.width, height: headerHeight),
        "the chrome covers exactly the header band at \(size)")
      XCTAssertEqual(chrome.layer?.masksToBounds, true, "the band clips its material")
      // The live header's glass ends at the join, and so does the preview's.
      let material = try XCTUnwrap(
        chrome.subviews.first as? NSHostingView<OverlayHeaderChromeSurface>,
        "the band shows the live header's own surface")
      XCTAssertEqual(material.frame, chrome.bounds, "the glass's lower edge is the join")
      XCTAssertEqual(
        material.rootView.policy, OverlayHeaderChromeAnchorView.find(in: source)?.policy)
      let shape = material.rootView.policy.shape
      XCTAssertEqual(shape.cornerRadii.topLeading, CSRadius.window)
      XCTAssertEqual(shape.cornerRadii.topTrailing, CSRadius.window)
      XCTAssertEqual(shape.cornerRadii.bottomLeading, 0, "the join with the canvas stays square")
      XCTAssertEqual(shape.cornerRadii.bottomTrailing, 0)
      // The reading layers still start below the header.
      let backdrop = try XCTUnwrap(OverlayCanvasBackdropView.all(in: root).first)
      XCTAssertFalse(backdrop === chrome)
      let veil = try XCTUnwrap(backdrop.subviews.first)
      XCTAssertEqual(veil.frame.maxY, backdrop.bounds.maxY - headerHeight)
      let order = root.subviews
      let backdropIndex = try XCTUnwrap(order.firstIndex(of: backdrop))
      let chromeIndex = try XCTUnwrap(
        order.firstIndex { $0 === chrome || chrome.isDescendant(of: $0) })
      let drawingIndex = try XCTUnwrap(order.firstIndex(of: drawing))
      XCTAssertLessThan(backdropIndex, chromeIndex)
      XCTAssertLessThan(chromeIndex, drawingIndex, "the frozen foreground stays on top")
      XCTAssertEqual(window.frame, original, "No per-pointer source/Markdown layout")
    }
    preview.finish()
    preview.finish()
    XCTAssertEqual(sourceBackdrop.isHidden, wasHidden)
    XCTAssertEqual(window.alphaValue, 1)
  }

  /// Only a real expanded header owner brings chrome into the preview: a
  /// reading inset alone, a mini header or header-only feedback add none.
  func testPreviewAddsNoHeaderChromeWithoutAnExpandedHeaderOwner() throws {
    let palette = OverlayAppearancePalette.resolve(ColorScheme.light)
    for (mode, capturesContent) in [
      (OverlayPresentationMode?.none, true), (.mini, true), (.midi, true), (.expanded, false),
    ] {
      let (window, _) = expandedSource(palette: palette, mode: mode, headerHeight: 40)
      let preview = OverlayResizePreview(
        windows: [window], group: false, headerHeight: 40,
        palette: palette, cornerRadius: CSRadius.window, capturesContent: capturesContent)
      defer {
        preview.finish()
        window.close()
      }
      preview.update(frame: NSRect(x: 80, y: 80, width: 420, height: 300))
      let previews = NSApp.windows.filter(\.isVisible).compactMap(\.contentView)
        .filter { root in descendants(root).contains { $0 is OverlayResizePreviewView } }
      XCTAssertFalse(previews.isEmpty, "the preview is on screen")
      for root in previews {
        XCTAssertNil(
          previewHeaderChrome(in: root),
          "mode=\(String(describing: mode)) capturesContent=\(capturesContent)")
      }
      preview.finish()
      window.close()
    }
  }

  private func descendants(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap { descendants($0) }
  }

  private func previewDrawing() throws -> OverlayResizePreviewView {
    try XCTUnwrap(
      NSApp.windows.filter(\.isVisible).compactMap(\.contentView)
        .flatMap { descendants($0) }.compactMap { $0 as? OverlayResizePreviewView }
        .first { $0.headers.contains { $0?.content != nil } })
  }
}

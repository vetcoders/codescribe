import AppKit
import SwiftUI

/// Reading surfaces retain their quiet canvas; window chrome exposes the
/// native optical material without an additional opaque backing.
enum OverlayGlassRole: Equatable {
  case readingCanvas
  case chrome
}

/// Appearance-aware physical sheet. Window interaction is owned by explicit
/// inert regions in `DictationOverlayView`, not by a full-sheet AppKit layer.
struct OverlayCanvasSurface<Content: View>: View {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.csReduceTransparencyOverride) private var reduceTransparencyOverride
  @Environment(\.csContrastOverride) private var contrastOverride
  let palette: OverlayAppearancePalette
  var glassRole: OverlayGlassRole = .readingCanvas
  var readingTopInset: CGFloat = 0
  @ViewBuilder let content: Content

  var body: some View {
    content
      .background {
        OverlayCanvasBackdrop(
          palette: palette,
          reduceTransparency: reduceTransparencyOverride ?? reduceTransparency,
          increasedContrast: (contrastOverride ?? contrast) == .increased,
          role: glassRole, showsBorder: glassRole == .readingCanvas,
          topInset: glassRole == .readingCanvas ? readingTopInset : 0)
      }
      .clipShape(RoundedRectangle(cornerRadius: CSRadius.window, style: .continuous))
      .shadow(
        color: .black.opacity(palette.shadowOpacity),
        radius: 20,
        x: 0,
        y: 9
      )
  }

}

struct OverlayCanvasBackdrop: View {
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.csContrastOverride) private var contrastOverride
  @Environment(\.csReduceTransparencyOverride) private var reduceTransparencyOverride
  let palette: OverlayAppearancePalette
  let reduceTransparency: Bool
  var increasedContrast = false
  var cornerRadius: CGFloat = CSRadius.window
  var role: OverlayGlassRole = .readingCanvas
  var showsBorder = false
  var topInset: CGFloat = 0
  var tuningSurface: ChromeGlassSurface = .compactOverlay
  var glassPreferences = ChromeGlassPreferences()

  var body: some View {
    OverlayDesktopMaterial(
      configuration: .init(
        palette: palette, cornerRadius: cornerRadius, role: role,
        opaque: (reduceTransparencyOverride ?? reduceTransparency) || increasedContrast
          || (contrastOverride ?? contrast) == .increased,
        tintColor: role == .chrome && glassPreferences.tint(for: tuningSurface) > 0
          ? palette.desktopBackground.nsColor.withAlphaComponent(
            glassPreferences.tint(for: tuningSurface))
          : nil, showsBorder: showsBorder, topInset: topInset))
  }

  /// The shared sheet colour over the native glass: near-black on ink,
  /// paper on paper, with the desktop left as a faint blurred hint (Maciej,
  /// 2026-10-15: "bardziej czarno", "dark almost black"). The 22 % veil of
  /// 2026-10-14 still took the page's brightness; the macOS Liquid Glass slider
  /// does not darken it.
  ///
  /// The veil is a separate layer owned with the glass, not its `tintColor`:
  /// Liquid Glass drops its tint and brightens when the window is not key, so a
  /// tinted sheet read #09 active and #50 inactive on the same wizard (Maciej's
  /// screenshots, 2026-10-15 17:36). A layer above the glass keeps 84 % of the
  /// sheet constant in both states; only the 16 % of desktop hint still follows
  /// the window.
  static func glassVeil(_ palette: OverlayAppearancePalette) -> NSColor {
    let alpha: CGFloat = palette.appearance == .dark && BuildChannel.isNightly() ? 0.92 : 0.84
    return palette.desktopBackground.nsColor.withAlphaComponent(alpha)
  }
}

/// Sample the desktop behind the non-activating panel, not its empty content.
/// Keep the material active while the user types into another application.
private struct OverlayDesktopMaterial: NSViewRepresentable {
  let configuration: OverlayCanvasBackdropView.Configuration

  func makeNSView(context: Context) -> OverlayCanvasBackdropView {
    OverlayCanvasBackdropView(configuration: configuration)
  }

  func updateNSView(_ view: OverlayCanvasBackdropView, context: Context) {
    view.configure(configuration)
  }
}

/// The canvas material and its reading veil have one native owner. A resize
/// capture temporarily excludes this owner, so a frozen foreground image never
/// carries an old-sized sheet. The preview reuses the same material policy.
final class OverlayCanvasBackdropView: NSView {
  struct Configuration: Equatable {
    let palette: OverlayAppearancePalette
    let cornerRadius: CGFloat
    let role: OverlayGlassRole
    let opaque: Bool
    let tintColor: NSColor?
    var showsBorder = false
    var topInset: CGFloat = 0
  }

  private(set) var configuration: Configuration
  private var material: NSView?
  private let veil = NSView()

  init(configuration: Configuration) {
    self.configuration = configuration
    super.init(frame: .zero)
    identifier = NSUserInterfaceItemIdentifier("overlay-canvas-backdrop")
    wantsLayer = true
    veil.wantsLayer = true
    addSubview(veil)
    applyConfiguration()
  }

  required init?(coder: NSCoder) { nil }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func configure(_ value: Configuration) {
    guard configuration != value else { return }
    configuration = value
    applyConfiguration()
  }

  private func applyConfiguration() {
    let value = configuration
    appearance = NSAppearance(named: value.palette.appearance == .dark ? .darkAqua : .aqua)
    layer?.cornerRadius = value.cornerRadius
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    // Keep the existing window perimeter, without drawing a new border along
    // the reading/header boundary when the reading layers start below it.
    layer?.borderWidth = value.showsBorder ? 1 : 0
    layer?.borderColor = value.palette.border.nsColor.cgColor
    if value.opaque {
      // Opaque accessibility must remove desktop sampling, not just hide it.
      material?.removeFromSuperview()
      material = nil
    } else if material == nil {
      let view: NSView
      if #available(macOS 26, *) {
        view = OverlayDesktopGlassView()
      } else {
        view = OverlayDesktopEffectView()
      }
      material = view
      addSubview(view, positioned: .below, relativeTo: veil)
    }
    material?.appearance = appearance
    veil.isHidden = !value.opaque && value.role == .chrome
    veil.layer?.backgroundColor =
      (value.opaque
      ? value.palette.desktopBackground.nsColor
      : OverlayCanvasBackdrop.glassVeil(value.palette)).cgColor
    if #available(macOS 26, *), let glass = material as? OverlayDesktopGlassView {
      glass.style = .regular
      glass.tintColor = value.tintColor
    } else if let effect = material as? OverlayDesktopEffectView {
      effect.material = .hudWindow
      effect.blendingMode = .behindWindow
      effect.state = .active
    }
    sizeLayers()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    sizeLayers()
  }

  override func layout() {
    super.layout()
    sizeLayers()
  }

  private func sizeLayers() {
    let inset = min(bounds.height, max(0, configuration.topInset))
    let readingBounds = NSRect(
      x: bounds.minX, y: bounds.minY + (isFlipped ? inset : 0),
      width: bounds.width, height: bounds.height - inset)
    material?.frame = readingBounds
    veil.frame = readingBounds
    // The window clip owns the lower corners. Rounding the new top edge
    // would cut notches into the join beneath the independently owned header.
    let radius = inset > 0 ? 0 : configuration.cornerRadius
    veil.layer?.cornerCurve = .continuous
    veil.layer?.cornerRadius = radius
    if #available(macOS 26, *), let glass = material as? OverlayDesktopGlassView {
      glass.cornerRadius = radius
    }
  }

  static func all(in view: NSView) -> [OverlayCanvasBackdropView] {
    if let backdrop = view as? OverlayCanvasBackdropView { return [backdrop] }
    return view.subviews.flatMap { all(in: $0) }
  }
}

/// One stable background, independent of recording, editing, and toolbelt state.
@available(macOS 26, *)
final class OverlayDesktopGlassView: NSGlassEffectView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class OverlayDesktopEffectView: NSVisualEffectView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension EnvironmentValues {
  /// True while the agents divider is dragged, set by the fade both panes
  /// wear. System glass composites outside its parent's opacity and blur, so
  /// the composer, the conversation's navigation label and the pinned card
  /// would stay sharp over a faded pane; under this flag their control glass
  /// gives way to its own veil, which the fade reaches (Maciej, 2026-11-09
  /// 07:32Z: the whole view blurs and freezes while the divider moves).
  @Entry var overlayDividerDragging = false
}

/// Header and composer use the same system-owned control surface.
///
/// A surface flush with the window's own edges must carry the window's corner,
/// not a pill's: the header spans the full width at the very top, so a
/// circular pill corner sat inside the canvas's `CSRadius.window` continuous
/// clip and the two curves read as a cut-off right end (Founder, 2026-10-18).
/// Floating composers pass their dedicated 12 pt corner, so their curve stays
/// the same as the editor grows. Both surfaces use the canvas's continuous style.
struct OverlayControlGlass: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.overlayDividerDragging) private var dividerDragging
  var cornerRadius: CGFloat = CSRadius.window
  var isEnabled = true
  var role: OverlayGlassRole = .readingCanvas
  var showsBorder = true
  var glassPreferences = ChromeGlassPreferences()
  var joinsCanvas = false

  static func header(for mode: OverlayPresentationMode) -> Self {
    Self(
      cornerRadius: CSRadius.window, isEnabled: mode == .expanded, role: .chrome,
      joinsCanvas: mode == .expanded)
  }

  var surfaceShape: UnevenRoundedRectangle {
    // In expanded mode the lower edge meets the reading canvas. Rounding it
    // as a standalone pill cuts two uncovered wedges into that internal join.
    // Only the outer top corners belong to this surface; floating controls
    // keep their independent four-corner shape.
    UnevenRoundedRectangle(
      topLeadingRadius: cornerRadius,
      bottomLeadingRadius: joinsCanvas ? 0 : cornerRadius,
      bottomTrailingRadius: joinsCanvas ? 0 : cornerRadius,
      topTrailingRadius: cornerRadius,
      style: .continuous)
  }

  @ViewBuilder
  func body(content: Content) -> some View {
    let shape = surfaceShape
    let tint = glassPreferences.tint(for: .busHeader)
    // Surface glass stays still under the pointer; controls own interaction.
    let base = Glass.regular
    let chromeTint =
      role == .chrome
      ? OverlayHeaderChromePolicy.tintColor(dark: colorScheme == .dark, amount: tint) : nil
    let material = chromeTint.map { base.tint(Color(nsColor: $0)) } ?? base
    let veilColor =
      colorScheme == .dark
      ? Color(red: 0.08, green: 0.08, blue: 0.09).opacity(0.76)
      : Color(red: 0.97, green: 0.96, blue: 0.94).opacity(0.82)
    // A divider drag freezes the glass into its veil for the drag only: two
    // flips per drag, and no backdrop is re-sampled while the panes resize.
    let frozen = isEnabled && dividerDragging
    let glass = isEnabled && !dividerDragging
    Group {
      if #available(macOS 26.0, *) {
        // Control glass does not dim with the window (Maciej, 2026-11-01).
        // A soft backing veil keeps scrolling rows legible as a hint rather
        // than colliding line-for-line with the foreground labels.
        content
          .background {
            if frozen || (glass && role == .readingCanvas) { shape.fill(veilColor) }
          }
          .glassEffect(glass ? material : .identity, in: shape)
          .environment(\.controlActiveState, .key)
      } else {
        content.background {
          if frozen {
            shape.fill(veilColor)
          } else if glass {
            shape.fill(.regularMaterial)
          }
        }
      }
    }
    .overlay {
      if isEnabled && role == .readingCanvas && showsBorder {
        // A short, soft contour separates glass from passing letters without
        // shadowing the panel's text or spreading across the clear gaps.
        shape.strokeBorder(
          Color.black.opacity(colorScheme == .dark ? 0.28 : 0.14),
          lineWidth: 1
        )
        .blur(radius: 1.2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }
    }
    .background {
      // Only the expanded header that joins the reading canvas publishes its
      // chrome; mini, MIDI and floating controls have nothing to rebuild.
      if glass && role == .chrome && joinsCanvas {
        OverlayHeaderChromeAnchor(
          policy: .init(
            cornerRadius: cornerRadius, dark: colorScheme == .dark, tintColor: chromeTint))
      }
    }
  }
}

/// What the expanded header's chrome is made of. The live header resolves it
/// for its glass effect and publishes it through a marker view. A system glass
/// effect is not part of an AppKit capture, so the resize preview reads the
/// marker and builds the same chrome natively for the header band.
struct OverlayHeaderChromePolicy: Equatable {
  let cornerRadius: CGFloat
  /// The header's own colour scheme. An untinted glass says nothing about it,
  /// and the application's appearance may differ from the overlay's.
  let dark: Bool
  /// Nil is untinted regular glass.
  let tintColor: NSColor?

  var appearance: NSAppearance? { NSAppearance(named: dark ? .darkAqua : .aqua) }

  /// Only the outer top corners round; the lower edge meets the canvas.
  var shape: UnevenRoundedRectangle {
    UnevenRoundedRectangle(
      topLeadingRadius: cornerRadius, bottomLeadingRadius: 0,
      bottomTrailingRadius: 0, topTrailingRadius: cornerRadius, style: .continuous)
  }

  @available(macOS 26.0, *)
  var glass: Glass {
    tintColor.map { Glass.regular.tint(Color(nsColor: $0)) } ?? .regular
  }

  static func tintColor(dark: Bool, amount: Double) -> NSColor? {
    guard amount > 0 else { return nil }
    let sheet =
      dark
      ? NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1)
      : NSColor(srgbRed: 0.97, green: 0.96, blue: 0.94, alpha: 1)
    return sheet.withAlphaComponent(amount)
  }
}

/// The expanded header's chrome with nothing in it, for a surface that shows
/// that chrome where the live header itself is not on screen.
struct OverlayHeaderChromeSurface: View {
  let policy: OverlayHeaderChromePolicy

  var body: some View {
    if #available(macOS 26.0, *) {
      Color.clear
        .glassEffect(policy.glass, in: policy.shape)
        .environment(\.controlActiveState, .key)
    } else {
      policy.shape.fill(.regularMaterial)
    }
  }
}

/// Marks the live expanded header and carries its chrome policy. It paints
/// nothing and never takes part in hit testing.
struct OverlayHeaderChromeAnchor: NSViewRepresentable {
  let policy: OverlayHeaderChromePolicy

  func makeNSView(context: Context) -> OverlayHeaderChromeAnchorView {
    let view = OverlayHeaderChromeAnchorView()
    view.policy = policy
    return view
  }

  func updateNSView(_ view: OverlayHeaderChromeAnchorView, context: Context) {
    view.policy = policy
  }
}

final class OverlayHeaderChromeAnchorView: NSView {
  var policy: OverlayHeaderChromePolicy?

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  static func find(in view: NSView) -> OverlayHeaderChromeAnchorView? {
    if let anchor = view as? OverlayHeaderChromeAnchorView { return anchor }
    for child in view.subviews {
      if let anchor = find(in: child) { return anchor }
    }
    return nil
  }
}

/// The composer's surface for the bars that sit beside it: the same glass and
/// corner, and the same opaque sheet when Reduce Transparency is on. Maciej,
/// 2026-10-30: the composer is the reference and is not modified; the text
/// destination bar and the pinned All card adopt its surface, not the reverse.
/// A modifier, not a call site: `OverlayChannelStatusView` is never installed
/// as a view, so an environment read on it would see the default.
struct OverlayComposerSurface: ViewModifier {
  let palette: OverlayAppearancePalette
  var role: OverlayGlassRole = .readingCanvas
  var showsBorder = true
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.csReduceTransparencyOverride) private var reduceTransparencyOverride

  func body(content: Content) -> some View {
    let opaque = reduceTransparencyOverride ?? reduceTransparency
    return
      content
      .background {
        if opaque {
          RoundedRectangle(cornerRadius: CSRadius.composer, style: .continuous)
            .fill(palette.desktopBackground.color)
        }
      }
      .modifier(
        OverlayControlGlass(
          cornerRadius: CSRadius.composer, isEnabled: !opaque, role: role,
          showsBorder: showsBorder))
  }
}

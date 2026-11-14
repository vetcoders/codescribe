import AppKit
import SwiftUI

/// Renders the status dot onto the circular bowl of the `9` in `MenuBarIcon`
/// (`<circle cx="50" cy="42" r="30"/>` inside the 18×18
/// `x9bus-menubar-template.svg` viewBox) instead of covering the `9`'s tail at
/// the bottom-right corner. The dot is inset inside the `9`'s head (`6.9 / 18`)
/// so a crisp monochrome contour ring of the `9` bowl remains visible around the
/// colored status core, while the `x` and the curved tail of the `9` stay
/// completely uncovered.
enum TrayStatusDotIcon {
  /// Normalized origin of the `9`'s inset circular core in the 18×18 non-flipped
  /// (`flipped: false`, bottom-left origin) menu bar template, centered at
  /// `(13.0952, 10.47148)`.
  static let dotOriginXFraction: CGFloat = (13.0952 - 3.45) / 18.0
  static let dotOriginYFraction: CGFloat = (10.47148 - 3.45) / 18.0
  /// Dot diameter as a fraction of the glyph's smaller dimension (`6.9 / 18`),
  /// leaving an ~0.75 pt monochrome contour rim of the `8.4096 pt` `9` bowl.
  static let dotFraction: CGFloat = 6.9 / 18.0
  /// Colored rim drawn inside the dot's edge, in points.
  static let rimWidth: CGFloat = 1.25

  /// The dot's frame: aligned with the circular head of the `9` in `MenuBarIcon`.
  static func dotRect(in bounds: CGRect) -> CGRect {
    let diameter = min(bounds.width, bounds.height) * dotFraction
    return CGRect(
      x: bounds.minX + bounds.width * dotOriginXFraction,
      y: bounds.minY + bounds.height * dotOriginYFraction,
      width: diameter,
      height: diameter
    )
  }

  static func composite(
    base: NSImage,
    dot: NSColor,
    rim: NSColor? = nil,
    glyphTint: NSColor? = nil
  ) -> NSImage {
    let image = NSImage(size: base.size, flipped: false) { rect in
      base.draw(in: rect)
      // Tint like a template image would; the draw-time handler makes
      // label color follow the destination (menu bar) appearance.
      if let glyphTint {
        glyphTint.set()
        rect.fill(using: .sourceAtop)
      }

      let dotRect = dotRect(in: rect)
      dot.setFill()
      NSBezierPath(ovalIn: dotRect).fill()
      if let rim {
        rim.setStroke()
        let edge = NSBezierPath(ovalIn: dotRect.insetBy(dx: rimWidth / 2, dy: rimWidth / 2))
        edge.lineWidth = rimWidth
        edge.stroke()
      }
      return true
    }
    image.isTemplate = false
    return image
  }
}

/// The readiness warning beside the menu bar mark.
///
/// It owns its symbol, size and tint and treats the mark as a finished
/// picture: the mark is drawn untouched at its own size and the warning takes
/// extra width to its right. Replacing the application's mark therefore needs
/// no change here, and no status logic knows what the mark looks like.
///
/// The warning is one system symbol in the menu bar's own text colour, light
/// or dark. It is read by its shape: colour in the bar stays with the activity
/// dot, where yellow means silence during a recording.
enum MenuBarWarningIndicator {
  static let symbolName = "exclamationmark.triangle.fill"
  /// Symbol box as a fraction of the mark's height.
  static let heightFraction: CGFloat = 0.72
  /// Clear space between the mark and the warning, in points.
  static let gap: CGFloat = 2

  static func appended(to mark: NSImage) -> NSImage {
    let side = (mark.size.height * heightFraction).rounded()
    let configuration = NSImage.SymbolConfiguration(pointSize: side, weight: .semibold)
    guard
      side > 0,
      let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
        .withSymbolConfiguration(configuration),
      symbol.size.width > 0, symbol.size.height > 0
    else { return mark }
    let scale = min(side / symbol.size.width, side / symbol.size.height)
    let drawn = CGSize(
      width: (symbol.size.width * scale).rounded(.up),
      height: (symbol.size.height * scale).rounded(.up))
    let markSize = mark.size
    let template = mark.isTemplate
    let size = NSSize(width: markSize.width + gap + drawn.width, height: markSize.height)
    let image = NSImage(size: size, flipped: false) { rect in
      mark.draw(in: CGRect(origin: .zero, size: markSize))
      let frame = CGRect(
        x: markSize.width + gap, y: (rect.height - drawn.height) / 2,
        width: drawn.width, height: drawn.height)
      symbol.draw(in: frame)
      // A template result is tinted by the menu bar. Beside a coloured mark
      // the symbol takes the label colour at draw time, which resolves against
      // the bar's appearance. `.sourceIn` keeps only the symbol's coverage and
      // replaces its colour whole, so the label colour's own transparency is
      // all that shows through, as on the system icons beside it.
      if !template {
        NSColor.labelColor.set()
        frame.fill(using: .sourceIn)
      }
      return true
    }
    image.isTemplate = template
    return image
  }
}

/// Menu-bar image for one tray status. The template mark adapts to appearance;
/// a non-template base keeps its original color while activity dots update.
enum MenuBarStatusImage {
  /// The mark with its activity dot, and the readiness warning beside it when
  /// `warning` is set. The two are drawn by separate owners.
  static func make(
    base: NSImage, dot: NSColor?, rim: NSColor? = nil, warning: Bool = false
  ) -> NSImage {
    let mark = mark(base: base, dot: dot, rim: rim)
    return warning ? MenuBarWarningIndicator.appended(to: mark) : mark
  }

  private static func mark(base: NSImage, dot: NSColor?, rim: NSColor?) -> NSImage {
    guard base.isTemplate else {
      guard let dot else { return base }
      return TrayStatusDotIcon.composite(base: base, dot: dot, rim: rim)
    }
    guard let dot else {
      let image = TrayStatusDotIcon.composite(base: base, dot: .black, glyphTint: .black)
      image.isTemplate = true
      return image
    }
    return TrayStatusDotIcon.composite(base: base, dot: dot, rim: rim, glyphTint: .labelColor)
  }
}

@MainActor
final class TrayStatusStore: ObservableObject {
  @Published private(set) var status: CsTrayStatusPayload

  var onChange: ((CsTrayStatusPayload) -> Void)?

  private let bridge: CodescribeTrayStatus?
  private var listener: TrayStatusListener?
  private var lastAppliedGeneration: UInt64

  init() {
    let bridge = CodescribeTrayStatus()
    let initialStatus = bridge.currentStatus()
    self.bridge = bridge
    self.status = initialStatus
    self.lastAppliedGeneration = initialStatus.generation

    let listener = TrayStatusListener { [weak self] status in
      self?.apply(status)
    }
    self.listener = listener
    bridge.setListener(listener: listener)
  }

  private init(status: CsTrayStatusPayload) {
    self.bridge = nil
    self.status = status
    self.lastAppliedGeneration = status.generation
  }

  private func apply(_ status: CsTrayStatusPayload) {
    guard status.generation > lastAppliedGeneration else { return }
    lastAppliedGeneration = status.generation
    self.status = status
    onChange?(status)
  }

  func invalidate() {
    listener?.invalidate()
    listener = nil
  }

  /// Short status phrase for the header pill.
  ///
  /// Derived from the payload's machine-readable `kind` plus the `assistive`
  /// lane flag. Rust sends no wording: every `(kind, assistive)` pair maps to
  /// exactly one phrase here.
  var compactLabel: String {
    switch status.kind {
    case .starting:
      return String(localized: "Starting...", comment: "Tray status: the runtime is still booting")
    case .idle:
      return String(localized: "Idle", comment: "Tray status: ready, not recording")
    case .listening:
      return status.assistive
        ? String(
          localized: "Agent listening...",
          comment: "Tray status: the assistive (agent) lane is recording")
        : String(localized: "Recording...", comment: "Tray status: dictation is recording")
    case .processing:
      return String(localized: "Processing...", comment: "Tray status: transcribing")
    case .success:
      return String(localized: "Done!", comment: "Tray status: the last session finished")
    case .error:
      return String(localized: "Error", comment: "Tray status: the backend is unavailable")
    case .thermal:
      return String(
        localized: "Thermal throttling",
        comment: "Tray status: the host is too hot to run speech-to-text at full speed")
    case .hotkeyConflict:
      return String(
        localized: "Hotkey conflict",
        comment: "Tray status: a recording shortcut was detected but blocked")
    }
  }

  /// Full status line for the detail row under the pill.
  var detailLabel: String {
    String(
      localized: "Status: \(compactLabel)",
      comment: "Tray detail row; %@ is a status phrase such as Error or Hotkey conflict"
    )
  }

  /// Menu bar tooltip.
  var tooltip: String { Self.tooltip(phrase: tooltipPhrase) }

  /// The one place the menu bar tooltip is worded.
  private static func tooltip(phrase: String) -> String {
    String(
      localized: "x9bus - \(phrase)",
      comment: "Menu bar tooltip; x9bus is the product name, %@ is a status phrase"
    )
  }

  /// The menu bar tooltip with the transcription-readiness phrase as an input.
  ///
  /// Readiness composes with the tray status instead of replacing it. A
  /// resting phrase ("Ready", "Done!") is withdrawn while takes cannot be
  /// transcribed, because it would read as ready, so the blocker stands
  /// alone, as in the header where the resting pill steps aside. Every other
  /// status is a separate cause (a hotkey conflict, the backend, thermal
  /// throttling, a live take) and keeps its own phrase on the line above the
  /// blocker.
  func menuBarTooltip(transcriptionBlocker: String?) -> String {
    guard let transcriptionBlocker else { return tooltip }
    if isRestingKind { return Self.tooltip(phrase: transcriptionBlocker) }
    return Self.tooltip(phrase: "\(tooltipPhrase)\n\(transcriptionBlocker)")
  }

  /// Whether the header pill shows beside the wordmark. While takes cannot be
  /// transcribed a resting pill ("Idle", "Done!") would read as ready, so it
  /// steps aside for the readiness row. A live pill and the warning kinds
  /// (with their own detail row) name a different cause and keep showing.
  func showsHeaderPill(transcriptionBlocked: Bool) -> Bool {
    !(isRestingKind && transcriptionBlocked)
  }

  /// Idle and success: neither a live pill nor a warning with its own detail
  /// row. The one rule the pill and the tooltip both follow while blocked.
  private var isRestingKind: Bool {
    !(shouldRipple || showsDetailStatusRow)
  }

  /// The tooltip reads differently from the pill for two kinds: it says what the
  /// app can do ("Ready") and what actually broke ("Backend unavailable!").
  private var tooltipPhrase: String {
    switch status.kind {
    case .idle:
      return String(localized: "Ready", comment: "Menu bar tooltip: ready to record")
    case .error:
      return String(
        localized: "Backend unavailable!",
        comment: "Menu bar tooltip: the x9bus core is not running")
    case .starting, .listening, .processing, .success, .thermal, .hotkeyConflict:
      return compactLabel
    }
  }

  /// The status pill's and status row's ink: words on their own 10–12 % tint
  /// over the tray glass, so each hue takes its label rung (contrast audit
  /// 2026-10-24: the base rungs read 2.3–3.0:1 there on paper). The menu-bar
  /// dot keeps the base hues in `menuBarDotColor`.
  var color: Color {
    if status.indicatorMode == .assistive {
      return CSColor.assistiveLight
    }
    switch status.tone {
    case .neutral:
      return CSColor.secondaryInk
    case .active:
      return status.indicatorMode == .processing
        ? Color(nsColor: CSPalette.modeProcessingLight)
        : CSColor.terracotta
    case .success:
      return CSColor.secondaryInk
    case .warning:
      return Color(nsColor: CSPalette.modeProcessingLight)
    case .critical:
      return CSColor.dangerLight
    }
  }

  var icon: CSIcon {
    switch status.kind {
    case .starting:
      return .more
    case .idle:
      return .success
    case .listening, .processing:
      return .mic
    case .success:
      return .success
    case .error:
      return .error
    case .thermal:
      return .warning
    case .hotkeyConflict:
      return .shortcuts
    }
  }

  var shouldRipple: Bool {
    switch status.kind {
    case .starting, .listening, .processing:
      return true
    case .idle, .success, .error, .thermal, .hotkeyConflict:
      return false
    }
  }

  /// Compact extra row under the wordmark + pill. The pill already carries
  /// idle / success / listening / processing (and starting); only
  /// warning / critical kinds keep a detail row.
  var showsDetailStatusRow: Bool {
    switch status.kind {
    case .error, .thermal, .hotkeyConflict:
      return true
    case .starting, .idle, .listening, .processing, .success:
      return false
    }
  }

  /// Nil means a monochrome template indicator, never an absent indicator.
  /// Recording keeps its red and processing stays orange. The Agent dot follows
  /// the voice like the pointer dot: purple while speaking, white between
  /// phrases, pulsing purple while words are owed (Maciej, 2026-10-14; on
  /// 2026-10-17 the owed-words amber went, because orange means processing).
  /// Other status details live in the tooltip and menu row.
  var menuBarDotColor: Color? {
    switch status.kind {
    case .starting, .idle, .success, .error, .thermal, .hotkeyConflict:
      return nil
    case .listening:
      guard status.indicatorMode == .assistive else { return CSColor.indicatorRecording }
      switch status.voice {
      case .quiet: return CSColor.indicatorAgentQuiet
      case .speaking, .unobserved, .lagging: return CSColor.modeAgent
      }
    case .processing:
      return CSColor.modeProcessing
    }
  }

  /// A white dot vanishes on a light menu bar; the quiet Agent dot keeps a purple rim.
  var menuBarDotRim: Color? {
    isAgentListening && status.voice == .quiet ? CSColor.modeAgent : nil
  }

  /// Owed Agent words pulse the glyph's dot, as they pulse the pointer dot.
  var menuBarDotPulses: Bool {
    isAgentListening && status.voice == .lagging
  }

  private var isAgentListening: Bool {
    status.kind == .listening && status.indicatorMode == .assistive
  }

  #if DEBUG
    func testingApply(
      kind: CsTrayStatusKind,
      tone: CsTrayStatusTone,
      indicatorMode: CsIndicatorMode = .hold,
      assistive: Bool = false,
      voice: CsCursorVoice = .unobserved,
      generation: UInt64
    ) {
      apply(
        CsTrayStatusPayload(
          kind: kind,
          tone: tone,
          indicatorMode: indicatorMode,
          assistive: assistive,
          voice: voice,
          generation: generation
        ))
    }

    static func preview(
      kind: CsTrayStatusKind = .idle,
      tone: CsTrayStatusTone = .neutral,
      indicatorMode: CsIndicatorMode = .hold,
      assistive: Bool = false,
      voice: CsCursorVoice = .unobserved
    ) -> TrayStatusStore {
      TrayStatusStore(
        status: CsTrayStatusPayload(
          kind: kind,
          tone: tone,
          indicatorMode: indicatorMode,
          assistive: assistive,
          voice: voice,
          generation: 0
        ))
    }
  #endif
}

final class TrayStatusListener: CsTrayStatusListener, Sendable {
  private let continuation: AsyncStream<CsTrayStatusPayload>.Continuation
  private let consumer: Task<Void, Never>

  @MainActor
  init(onStatus: @escaping @MainActor @Sendable (CsTrayStatusPayload) -> Void) {
    let channel = AsyncStream<CsTrayStatusPayload>.makeStream()
    continuation = channel.continuation
    consumer = Task { @MainActor in
      for await status in channel.stream {
        onStatus(status)
      }
    }
  }

  func onTrayStatus(status: CsTrayStatusPayload) {
    continuation.yield(status)
  }

  func invalidate() {
    continuation.finish()
    consumer.cancel()
  }
}

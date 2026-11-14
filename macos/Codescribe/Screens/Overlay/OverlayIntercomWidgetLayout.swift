import AppKit
import os

enum IntercomContentTier: String, Codable, CaseIterable, Sendable {
  case icon, name, actions
}

/// Content revealed inside the existing group card, independently of whether
/// its full conversation window has been opened. These are presentation gates;
/// drafts, messages and commands remain owned by the shared conversation.
enum IntercomCardContent: Equatable, Sendable {
  case header, context, preview
}

/// Room for the shared rich message renderer after agent identity/context.
struct IntercomCompactPreviewLayout: Equatable {
  let height: CGFloat
  let showsComposer: Bool
  let suppressesHoverPreview: Bool
  let composerEditorHeightLimit: CGFloat
}

struct IntercomHeaderContent: Equatable {
  let showsCount: Bool
  var horizontalInset: CGFloat { 6 }
}

/// The header's actual children, measured independently of agent-row chrome.
/// Audio, mailbox and dock hit regions never yield to optional text.
struct IntercomHeaderMetrics: Equatable {
  static let spacing: CGFloat = 6
  static let clusterSpacing: CGFloat = 2
  static let spacerMinimum: CGFloat = 28
  let groupWidth: CGFloat
  let controlHeight: CGFloat
  let audioWidth: CGFloat
  let closeWidth: CGFloat
  let countWidth: CGFloat
  let pagingControlWidth: CGFloat
  let spacerWidth: CGFloat

  init(agentCount: Int, scale: CGFloat) {
    let mono = CSFont.nsMono(10 * scale)
    func textWidth(_ text: String, font: NSFont) -> CGFloat {
      ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
    controlHeight = OverlayIntercomWidgetLayout.controlHeight(scale: scale)
    groupWidth = round(26 * scale)
    let flatAudioSlot = round(OverlayAgentAudioControls.flatControlWidth * scale)
    audioWidth = 2 * flatAudioSlot + Self.clusterSpacing
    closeWidth = 20 * max(1, scale)
    countWidth = max(
      round(14 * scale),
      textWidth(agentCount.formatted(), font: mono) + round(6 * scale))
    pagingControlWidth = 16 * max(1, scale)
    spacerWidth = Self.spacerMinimum * max(1, scale)
  }

  func width(showsCount: Bool, paging: Bool) -> CGFloat {
    let content = IntercomHeaderContent(showsCount: showsCount)
    let leadingCluster = groupWidth + (showsCount ? Self.clusterSpacing + countWidth : 0)
    let trailingCluster =
      (paging ? 2 * (pagingControlWidth + Self.clusterSpacing) : 0)
      + audioWidth + Self.clusterSpacing + closeWidth
    return ceil(
      leadingCluster + 2 * Self.spacing + spacerWidth + trailingCluster
        + 2 * content.horizontalInset)
  }

  func minimumWidth(paging: Bool) -> CGFloat {
    // The header keeps its agent count alongside the menu and audio controls.
    width(showsCount: true, paging: paging)
  }

  func content(width: CGFloat, paging: Bool) -> IntercomHeaderContent {
    return IntercomHeaderContent(
      showsCount: width >= self.width(showsCount: true, paging: paging))
  }
}

/// What a one-line row shows beside its digit, dot and name, counted from its
/// right edge as on the agents list (Maciej, 2026-10-23 seal: in a narrow row
/// the microphone comes first, then the speaker that mutes an agent talking
/// to us; the antenna and moon stay, "ale dopiero po poszerzaniu"; and later:
/// "od prawej jak w oryginale … może być na jednym miejscu z mikrofonem, ale
/// niech się mieści").
struct IntercomRowControls: Equatable {
  /// 0: none. 1: one place the microphone and speaker share. 2: the speaker
  /// and the microphone. 3: the panel focus too.
  let slots: Int
  let marks: Bool

  static let all = IntercomRowControls(slots: 3, marks: true)
}

/// The text measurements behind `IntercomContentMetrics.compactPreviewLayout`.
/// They depend on the text scale alone, while the gate runs on every card
/// body evaluation; TextKit layout managers and CoreText string measurement
/// are paid once per scale and then read back.
struct IntercomPreviewTypography: Equatable, Sendable {
  /// "Abc…" in the message body font: the narrowest readable preview.
  let readableWordWidth: CGFloat
  /// "Message preview" in the body font: the measure a bubble must keep.
  let readableMessageWidth: CGFloat
  let lineHeight: CGFloat
  let metadataLineHeight: CGFloat
  let editorHeightLimit: CGFloat
  let composerHeight: CGFloat
  let composerWidth: CGFloat
  let minimumReadableConversationHeight: CGFloat

  private static let cache = OSAllocatedUnfairLock(
    initialState: [CGFloat: IntercomPreviewTypography]())

  static func measured(scale: CGFloat) -> IntercomPreviewTypography {
    if let cached = cache.withLock({ $0[scale] }) { return cached }
    let measured = IntercomPreviewTypography(scale: scale)
    cache.withLock { entries in
      // Text scale is a short list of user steps; a long tail means drift.
      if entries.count >= 32 { entries.removeAll() }
      entries[scale] = measured
    }
    return measured
  }

  private init(scale: CGFloat) {
    let font = NSFont.systemFont(ofSize: OverlayConversationMessageContent.bodyFontSize * scale)
    let layout = NSLayoutManager()
    readableWordWidth = ("Abc…" as NSString).size(withAttributes: [.font: font]).width
    readableMessageWidth =
      ("Message preview" as NSString).size(withAttributes: [.font: font]).width
    lineHeight = ceil(layout.defaultLineHeight(for: font))
    metadataLineHeight = ceil(layout.defaultLineHeight(for: .systemFont(ofSize: 10 * scale)))
    editorHeightLimit = 28 * scale
    // The shared corner composer places `+`, editable text and trailing actions
    // on one row; only ConversationView's external insets are added here.
    composerHeight =
      ComposerControlMetrics.intercomComposerHeight(editorHeight: 0, scale: scale) + 6 + 8
    composerWidth = ComposerControlMetrics.intercomComposerMinimumWidth(scale: scale) + 2 * 12
    minimumReadableConversationHeight =
      OverlayIntercomWidgetLayout.minimumReadableConversationHeight(scale: scale)
  }
}

/// Measures the same fonts and slots painted by cardHeader. Resizing selects
/// content; only the text-scale preference changes these typography metrics.
struct IntercomContentMetrics: Equatable, Sendable {
  private struct CacheKey: Hashable, Sendable {
    let names: [String]
    let digits: [String]
    let scale: CGFloat
  }

  private struct DigitKey: Hashable, Sendable {
    let digit: String
    let fontSize: CGFloat
  }

  private static let cache = OSAllocatedUnfairLock(
    initialState: [CacheKey: IntercomContentMetrics]())
  private static let digitWidthCache = OSAllocatedUnfairLock(
    initialState: [DigitKey: CGFloat]())

  let iconSide: CGFloat
  /// The longest name painted whole.
  let nameWidth: CGFloat
  /// The narrowest name row: the digit, marks and dot with a few letters and an
  /// ellipsis. Between this and `nameWidth` names truncate instead of snapping
  /// the whole group to icons (Maciej, 2026-10-23: the breakpoint locked out
  /// every width between the stacked cards and the circles).
  let minimumNameWidth: CGFloat
  let actionsWidth: CGFloat
  let nameFontSize: CGFloat
  let digitFontSize: CGFloat

  init(names: [String], digits: [String], scale: CGFloat) {
    let key = CacheKey(names: names, digits: digits, scale: scale)
    if let cached = Self.cache.withLock({ $0[key] }) {
      self = cached
      return
    }
    nameFontSize = 11 * scale
    digitFontSize = 10 * scale
    let font = NSFont.systemFont(ofSize: nameFontSize, weight: .semibold)
    let digitFont = CSFont.nsMono(digitFontSize)
    let name = names.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
    let digit =
      digits.map { ($0 as NSString).size(withAttributes: [.font: digitFont]).width }.max() ?? 0
    let contentHeight = max(
      font.ascender - font.descender, digitFont.ascender - digitFont.descender)
    iconSide = ceil(
      max(
        OverlayIntercomWidgetLayout.controlHeight(scale: scale), contentHeight + 8,
        digit + 8 + 4 + 8))
    nameWidth = ceil(max(iconSide, name + digit + 36 * scale + 45))
    let shortName = ("Abc…" as NSString).size(withAttributes: [.font: font]).width
    minimumNameWidth = min(nameWidth, ceil(max(iconSide, shortName + digit + 36 * scale + 45)))
    // The focus, speaker and microphone are three row-height slots. Their
    // fixed gaps already belong to the name row's 45pt chrome budget.
    actionsWidth = nameWidth + 3 * OverlayIntercomWidgetLayout.controlHeight(scale: scale)
    let measured = self
    Self.cache.withLock { entries in
      if entries.count >= 64 { entries.removeAll() }
      entries[key] = measured
    }
  }

  /// The antenna and moon: two 14 pt marks 3 pt apart, plus the row's 6 pt
  /// spacing. The name budgets above include them.
  var marksWidth: CGFloat { ceil(31 * nameFontSize / 11 + 6) }

  /// The name truncates before a control drops; the marks drop first and
  /// return only when the whole name, the marks and all three controls fit.
  /// The controls never leave the name row: the microphone is the row's
  /// first slot at every width and height (Maciej, 2026-11-07: "najważniejszy
  /// jest przycisk Voice … niech generalnie pozostawia przycisk w tym samym
  /// rzędzie"), so no card height moves the audio pair under the name.
  func rowControls(width: CGFloat) -> IntercomRowControls {
    if width >= actionsWidth { return .all }
    let slot = OverlayIntercomWidgetLayout.controlHeight(scale: nameFontSize / 11)
    let free = width - (minimumNameWidth - marksWidth)
    return IntercomRowControls(
      slots: min(3, max(0, Int((free / slot).rounded(.down)))), marks: false)
  }

  /// Align execution context with the name, after the grip, digit and status.
  func nameLeadingInset(width: CGFloat, digit: String) -> CGFloat {
    let scale = nameFontSize / 11
    let key = DigitKey(digit: digit, fontSize: digitFontSize)
    let digitWidth: CGFloat
    if let cached = Self.digitWidthCache.withLock({ $0[key] }) {
      digitWidth = cached
    } else {
      let measured = (digit as NSString).size(withAttributes: [.font: CSFont.nsMono(digitFontSize)])
        .width
      Self.digitWidthCache.withLock { entries in
        if entries.count >= 64 { entries.removeAll() }
        entries[key] = measured
      }
      digitWidth = measured
    }
    return 24 * max(1, scale) + 3 + digitWidth + 6 + 12 * scale + 6
      + (rowControls(width: width).marks ? marksWidth : 0)
  }

  func tier(width: CGFloat, cardHeight: CGFloat) -> IntercomContentTier {
    if width >= actionsWidth {
      return .actions
    }
    if width >= minimumNameWidth { return .name }
    return .icon
  }

  func fittedWidth(_ requested: CGFloat, available: CGFloat) -> CGFloat {
    let width = min(requested, available)
    return width < minimumNameWidth ? min(iconSide, available) : width
  }

  func cardContent(width: CGFloat, cardHeight: CGFloat) -> IntercomCardContent {
    let scale = nameFontSize / 11
    if compactPreviewLayout(width: width, cardHeight: cardHeight) != nil { return .preview }
    guard tier(width: width, cardHeight: cardHeight) != .icon else { return .header }
    // Metadata gets a full-width line of its own, outside the name's hit area.
    if cardHeight >= OverlayIntercomWidgetLayout.controlHeight(scale: scale)
      + OverlayIntercomWidgetLayout.contextStripHeight(scale: scale)
    {
      return .context
    }
    return .header
  }

  /// A short preview precedes the input. Mounting the complete conversation
  /// also needs its route, footer, bubble/list insets and readable message text;
  /// a bare line left above the editor cannot accommodate that renderer.
  /// Every card body asks this on each observation tick, so the typography
  /// is measured once per text scale (`IntercomPreviewTypography`) and the
  /// gate itself is arithmetic: no TextKit layout manager per body.
  func compactPreviewLayout(width: CGFloat, cardHeight: CGFloat) -> IntercomCompactPreviewLayout? {
    guard tier(width: width, cardHeight: cardHeight) != .icon else { return nil }
    let scale = nameFontSize / 11
    let type = IntercomPreviewTypography.measured(scale: scale)
    guard width - 24 >= type.readableWordWidth else { return nil }
    let controlHeight = OverlayIntercomWidgetLayout.controlHeight(scale: scale)
    let available =
      cardHeight - controlHeight
      - OverlayIntercomWidgetLayout.contextStripHeight(scale: scale)
    let minimumBodyHeight =
      CGFloat(OverlayIntercomWidgetLayout.minimumCompactPreviewBodyLines)
      * (type.lineHeight + OverlayIntercomWidgetLayout.compactPreviewBodyLineSpacing)
      - OverlayIntercomWidgetLayout.compactPreviewBodyLineSpacing
    let minimum =
      minimumBodyHeight + type.metadataLineHeight
      + 2 * OverlayIntercomWidgetLayout.compactPreviewVerticalPadding
      + OverlayIntercomWidgetLayout.compactPreviewSpacing
    guard available >= minimum else { return nil }
    let hoverSuppressionBodyHeight =
      CGFloat(OverlayIntercomWidgetLayout.hoverSuppressionPreviewBodyLines)
      * (type.lineHeight + OverlayIntercomWidgetLayout.compactPreviewBodyLineSpacing)
      - OverlayIntercomWidgetLayout.compactPreviewBodyLineSpacing
    let hoverSuppressionMinimum =
      hoverSuppressionBodyHeight + type.metadataLineHeight
      + 2 * OverlayIntercomWidgetLayout.compactPreviewVerticalPadding
      + OverlayIntercomWidgetLayout.compactPreviewSpacing
    // The full renderer caps its bubbles more narrowly than the passive preview.
    // Preserve a readable text measure inside the bubble's own 12pt padding too.
    let readableConversationWidth =
      OverlayConversationView.bubbleCap(
        contentWidth: width, textScale: scale, presentation: .intercom) - 2 * 12
    // When the inline composer is active, the descriptor rides the one-row card
    // bar just like an expanded card, returning the context strip to history.
    let conversationAvailable = cardHeight - controlHeight
    let showsComposer =
      width >= type.composerWidth
      && readableConversationWidth >= type.readableMessageWidth
      && conversationAvailable >= type.minimumReadableConversationHeight + type.composerHeight
    return IntercomCompactPreviewLayout(
      height: showsComposer ? conversationAvailable : available,
      showsComposer: showsComposer,
      suppressesHoverPreview: showsComposer || available >= hoverSuppressionMinimum,
      composerEditorHeightLimit: type.editorHeightLimit)
  }

  /// A card stretches with the gesture, from one row up to the space below the
  /// header, revealing context, the shared conversation and then its composer (Maciej,
  /// 2026-10-23: the stretched tiles of Codex's tiers "to było w sumie fajne",
  /// while the one-or-two-row snap that replaced them "nie robi nic"). The
  /// controls remain beside the name and yield slots as the width shrinks.
  func fittedCardHeight(_ requested: CGFloat, count: Int, available: CGFloat) -> CGFloat {
    guard count > 0 else { return iconSide }
    // The whole roster shares the display budget. Growing one row must not
    // push its siblings off screen or page away rows that fit when compact.
    let maximum =
      (available - OverlayIntercomWidgetLayout.controlHeight(scale: nameFontSize / 11))
      / CGFloat(count)
      - OverlayIntercomWidgetLayout.gap
    return max(iconSide, min(requested, maximum))
  }

  func resizedGroupFrame(
    _ frame: CGRect, delta: CGSize, edge: OverlayIntercomWidgetLayout.ResizeEdge,
    count: Int, visibleFrame: CGRect, minimumWidth: CGFloat = 0
  ) -> CGRect {
    var minimum = minimumGroupSize(count: count)
    minimum.width = max(minimum.width, minimumWidth)
    var result = OverlayIntercomWidgetLayout.resizedFrame(
      frame, delta: delta, edge: edge, minimum: minimum,
      visibleFrame: visibleFrame)
    let width = max(
      min(minimumWidth, visibleFrame.width),
      fittedWidth(result.width, available: visibleFrame.width))
    if !edge.anchorsLeft { result.origin.x = result.maxX - width }
    result.size.width = width
    return result
  }

  func minimumGroupSize(count: Int) -> CGSize {
    CGSize(
      width: iconSide,
      height: OverlayIntercomWidgetLayout.controlHeight(scale: nameFontSize / 11)
        + CGFloat(count) * (iconSide + OverlayIntercomWidgetLayout.gap))
  }
}

/// Geometry only. Each card owns a native window; desktop gaps never intercept clicks.
enum OverlayIntercomWidgetLayout {
  static let compactPreviewVerticalPadding: CGFloat = 4
  static let compactPreviewSpacing: CGFloat = 5
  static let compactPreviewBodyLineSpacing: CGFloat = 5
  static let minimumCompactPreviewBodyLines = 1
  static let hoverSuppressionPreviewBodyLines = 3
  static let headerHeight: CGFloat = 30
  static let rowHeight: CGFloat = 30
  /// Tight enough that the stack reads as one list, not a column of buttons.
  static let gap: CGFloat = 4

  static func controlHeight(scale: CGFloat) -> CGFloat { rowHeight * max(1, scale) }

  /// The 10 pt metadata line plus its padding; read from the per-scale
  /// typography so card bodies never build a layout manager for it.
  static func contextStripHeight(scale: CGFloat) -> CGFloat {
    IntercomPreviewTypography.measured(scale: scale).metadataLineHeight + 6
  }

  /// Keep the last-message hover preview until the inline body has room for a
  /// readable three-line excerpt. Expanded cards and detached windows own
  /// their own message surface instead.
  static func showsRosterMessageHint(
    expanded: Bool, detached: Bool, hasInlinePreview: Bool
  ) -> Bool {
    !expanded && !detached && !hasInlinePreview
  }

  /// Below this width a middle-truncated descriptor on the name line stops
  /// reading as provider…repository ("Claude C…codescribe" at 10 pt) and is
  /// dropped instead of squeezing the name.
  static func minimumReadableDescriptorWidth(scale: CGFloat) -> CGFloat { 80 * scale }

  /// OverlayConversationView.messageBubble: route + one prose line, 5pt
  /// between them and 12pt padding on either edge. The list adds 8pt
  /// top/bottom and its 1pt bottom anchor; taller history scrolls beneath the
  /// glass header and composer.
  static func minimumReadableConversationHeight(scale: CGFloat) -> CGFloat {
    let layout = NSLayoutManager()
    let body = ceil(
      layout.defaultLineHeight(
        for: .systemFont(ofSize: OverlayConversationMessageContent.bodyFontSize * scale)))
    let metadata = ceil(layout.defaultLineHeight(for: .systemFont(ofSize: 10 * scale)))
    return body + metadata + 5 + 2 * 12 + 2 * 8 + 1
  }

  /// One corner for the header, every row and a mini fiszka. A radius of half
  /// the row turned a two-line card into a stadium (Maciej, 2026-10-23:
  /// "przaśnie", then "strasznie dupne"); the open conversation keeps 16.
  static func rowCornerRadius(scale: CGFloat) -> CGFloat { 10 * max(1, scale) }
  static let conversationCornerRadius: CGFloat = 16

  static func height(count: Int, scale: CGFloat = 1) -> CGFloat {
    controlHeight(scale: scale) * CGFloat(count + 1) + CGFloat(count) * gap
  }

  /// Full-size controls remain reachable on short displays by paging only the
  /// visible native capsules, rather than shrinking names or covering desktop gaps.
  static func visibleRange(
    count: Int, offset: Int, visibleHeight: CGFloat, scale: CGFloat,
    cardHeight: CGFloat? = nil
  ) -> Range<Int> {
    let header = controlHeight(scale: scale)
    let row = cardHeight ?? header
    // Dividing the shared height among rows can round a fitting roster just
    // below an integer. Do not page away its last row for floating-point dust.
    let capacity = max(
      1, Int((max(0, visibleHeight - header) / (max(header, row) + gap) + 0.000_001).rounded(.down))
    )
    let shown = min(max(0, count), capacity)
    let start = min(max(0, offset), max(0, count - shown))
    return start..<(start + shown)
  }

  /// Agent text is the measured digit and name.
  /// The row adds reception frames (28 scaled + 3 fixed), the 8pt status dot, three 6pt
  /// identity gaps, 12pt leading padding, a focus slot, two audio slots with
  /// their 6pt gap, and two 3pt outer gaps. These match cardHeader exactly.
  static func restingWidth(headerText: CGFloat, agentText: CGFloat, scale: CGFloat) -> CGFloat {
    let unit = max(1, scale)
    return max(headerText + 70 * unit + 68, agentText + 36 * scale + 90 * unit + 45)
  }

  /// The detached mini header has the same three control slots plus its
  /// fixed close slot, six outer 3pt gaps and 12 + 4pt horizontal padding.
  static func minimizedInstanceWidth(text: CGFloat, scale: CGFloat) -> CGFloat {
    text + 36 * scale + 116 * max(1, scale) + 43
  }

  static func clampedHeader(
    _ frame: CGRect, count: Int, visibleFrame: CGRect, scale: CGFloat = 1,
    cardHeight: CGFloat? = nil
  ) -> CGRect {
    var result = frame
    result.size.width = min(frame.width, visibleFrame.width)
    result.size.height = min(controlHeight(scale: scale), visibleFrame.height)
    let bodyHeight = CGFloat(max(0, count)) * ((cardHeight ?? result.height) + gap)
    let stackHeight = min(visibleFrame.height, result.height + bodyHeight)
    result.origin.x = min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - result.width)
    result.origin.y = min(
      max(frame.minY, visibleFrame.minY + stackHeight - result.height),
      visibleFrame.maxY - result.height)
    return result
  }

  /// An explicit detached-window drag keeps its grab strip reachable.
  /// Group placement, expansion and resizing constrain their entire frames.
  static func movedFrame(
    _ frame: CGRect, visibleFrame: CGRect, headerHeight: CGFloat
  ) -> CGRect {
    var result = frame
    let gripHeight = min(max(0, headerHeight), frame.height, visibleFrame.height)
    result.origin.x = min(
      max(frame.minX, visibleFrame.minX), max(visibleFrame.minX, visibleFrame.maxX - frame.width))
    result.origin.y = min(
      max(frame.minY, visibleFrame.minY + gripHeight - frame.height),
      visibleFrame.maxY - frame.height)
    return result
  }

  static func rowFrame(
    index: Int, header: CGRect, count: Int, visibleFrame: CGRect, scale: CGFloat = 1,
    cardHeight: CGFloat? = nil
  ) -> CGRect {
    let row = cardHeight ?? controlHeight(scale: scale)
    let availableGap =
      count > 0
      ? (visibleFrame.height - header.height - CGFloat(count) * row) / CGFloat(count) : gap
    let spacing = min(gap, max(0, availableGap))
    return CGRect(
      x: header.minX, y: header.minY - CGFloat(index + 1) * (row + spacing),
      width: header.width, height: row)
  }

  static func conversationSize(scale: CGFloat) -> CGSize {
    CGSize(width: 380 * max(1, scale), height: 360 * max(1, scale))
  }

  static func minimumConversationSize(scale: CGFloat) -> CGSize {
    CGSize(width: 320 * max(1, scale), height: 240 * max(1, scale))
  }

  static func conversationFrame(
    below row: CGRect, size: CGSize, visibleFrame: CGRect, scale: CGFloat
  ) -> CGRect {
    let minimum = minimumConversationSize(scale: scale)
    return cardFrame(
      below: row,
      size: CGSize(width: max(size.width, minimum.width), height: max(size.height, minimum.height)),
      visibleFrame: visibleFrame)
  }

  static func cardFrame(below row: CGRect, size: CGSize, visibleFrame: CGRect) -> CGRect {
    let width = min(size.width, visibleFrame.width)
    let height = min(size.height, visibleFrame.height)
    return CGRect(
      x: min(max(row.maxX - width, visibleFrame.minX), visibleFrame.maxX - width),
      y: min(max(row.maxY - height, visibleFrame.minY), visibleFrame.maxY - height),
      width: width, height: height)
  }

  enum ResizeEdge: Equatable {
    case left, right, top, bottom, bottomLeft, bottomRight, topRight

    /// The left edge stays put while this edge moves.
    var anchorsLeft: Bool { self == .right || self == .bottomRight || self == .topRight }
    /// The edge changes the height, not only the width.
    var resizesHeight: Bool { self != .left && self != .right }
  }

  static func resizedFrame(
    _ frame: CGRect, delta: CGSize, edge: ResizeEdge, minimum: CGSize, visibleFrame: CGRect
  ) -> CGRect {
    let minWidth = min(minimum.width, visibleFrame.width)
    let minHeight = min(minimum.height, visibleFrame.height)
    // A saved frame may belong to a larger or removed display. Recover it
    // before applying the gesture, preserving the opposite edge whenever it
    // is already reachable on this display.
    let frame = cardFrame(
      below: frame,
      size: CGSize(width: max(frame.width, minWidth), height: max(frame.height, minHeight)),
      visibleFrame: visibleFrame)
    var result = frame
    switch edge {
    case .left, .bottomLeft:
      result.origin.x = min(max(frame.minX + delta.width, visibleFrame.minX), frame.maxX - minWidth)
      result.size.width = frame.maxX - result.minX
    case .right, .bottomRight, .topRight:
      result.size.width = min(
        max(frame.width + delta.width, minWidth), visibleFrame.maxX - frame.minX)
    case .top, .bottom:
      break
    }
    switch edge {
    case .bottom, .bottomLeft, .bottomRight:
      result.origin.y = min(
        max(frame.minY + delta.height, visibleFrame.minY), frame.maxY - minHeight)
      result.size.height = frame.maxY - result.minY
    case .top, .topRight:
      result.size.height = min(
        max(frame.height + delta.height, minHeight), visibleFrame.maxY - frame.minY)
    case .left, .right:
      break
    }
    return result
  }

  /// How far the whole group moves per point a row's edge is dragged, so the
  /// edge under the pointer follows it: dragging the bottom of row `index`
  /// stretches it and every row above it, dragging its top stretches it and
  /// every row below while the group's bottom stays put. Side edges and the
  /// header's edges move one to one.
  static func rowEdgeFactor(edge: ResizeEdge, index: Int?, count: Int) -> CGFloat {
    guard let index, count > 0, (0..<count).contains(index) else { return 1 }
    switch edge {
    case .bottom, .bottomLeft, .bottomRight: return CGFloat(count) / CGFloat(index + 1)
    case .top, .topRight: return CGFloat(count) / CGFloat(count - index)
    case .left, .right: return 1
    }
  }
}

/// Exact conversation identity, including the provider/session/lease owner. A
/// digit-only placeholder can paint a roster entry but cannot open a composer.
struct OverlayIntercomCardIdentity: Hashable {
  let digit: String
  let conversationID: String?
  let ownerID: String?
  let name: String

  init(digit: String, conversation: OverlayConversation?, name: String? = nil) {
    self.digit = digit
    conversationID = conversation?.id
    ownerID = conversation?.owner?.id
    self.name = name ?? conversation?.name ?? digit
  }

  var isHumanInbox: Bool {
    digit == "10" && conversationID == "10" && ownerID == nil
  }
  var displayDigit: String { isHumanInbox ? "" : digit }

  /// Only the two canonical mailboxes may present without an agent owner.
  /// A known digit with a fabricated conversation ID is still a placeholder.
  var canExpand: Bool {
    guard conversationID != nil else { return false }
    return ownerID != nil || isHumanInbox || (digit == "0" && conversationID == "0")
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.digit == rhs.digit && lhs.conversationID == rhs.conversationID && lhs.ownerID == rhs.ownerID
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(digit)
    hasher.combine(conversationID)
    hasher.combine(ownerID)
  }

  func matches(_ conversation: OverlayConversation) -> Bool {
    conversationID == conversation.id && ownerID == conversation.owner?.id
      && digit == conversation.channel
  }
}

/// Which conversation the group opened and whether it is folded. Hover shows
/// the floating message preview without resizing the group window; a click on
/// the row or preview opens the full conversation (Maciej, 2026-10-22 14:19Z
/// and 14:27Z: hover = preview, click = expand/detach).
/// Opening selects no capture destination; durable drafts stay in OverlayState.
struct OverlayIntercomPresentation: Equatable {
  /// A visible card already presents its own draft capture. A main-overlay
  /// composer, or a draft with no visible card, keeps the existing show path.
  static func shouldShowMainOverlayForDraftCapture(
    verticalIntercomActive: Bool, mainPanelVisible: Bool, conversationPresentedInIntercom: Bool
  ) -> Bool {
    !verticalIntercomActive || mainPanelVisible || !conversationPresentedInIntercom
  }

  var expanded: Set<OverlayIntercomCardIdentity> = []
  var folded = false

  func frontOrder(_ identities: [OverlayIntercomCardIdentity]) -> [OverlayIntercomCardIdentity] {
    identities.filter { !expanded.contains($0) } + identities.filter { expanded.contains($0) }
  }

  /// One conversation opens inside the group at a time. A second place for
  /// the same or another agent is a durable detached instance, not a second
  /// group expansion.
  mutating func expand(_ identity: OverlayIntercomCardIdentity) {
    guard identity.canExpand else { return }
    expanded = [identity]
  }

  mutating func close(_ identity: OverlayIntercomCardIdentity) {
    expanded.remove(identity)
  }
}

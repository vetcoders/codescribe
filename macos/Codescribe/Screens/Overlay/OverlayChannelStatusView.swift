import Combine
import SwiftUI

/// The agent channel in one fixed header slot.
///
/// Budget: "to ma być 1 char budżetu" (Founder, quoted in the Codex handoff,
/// Annex A3/A4, 2026-09-29). The state → glyph table below is the Codex root's
/// PROPOSAL, not a Founder decision; it is kept in one place so a different
/// verdict is a one-table change.
///
/// Every state is a pure function of the bus projection
/// (`OverlayChannelDelivery`): no clock, no click, no local counter feeds it.
/// ␆ lights only when a `codescribe.agent-ack.v1` row names the current
/// delivery, channel and agent — the row `app/presentation/agent_ack.rs`
/// appends after the agent ran `bus-demux.py --ack`. A durable marker alone,
/// another channel's ack, or elapsed time never produce it.
enum OverlayAgentGlyph: CaseIterable, Equatable, Sendable {
  /// ❖ bound agent, nothing sealed for it yet.
  case attached
  /// ❖ in the listening hue: the microphone feeds this agent's channel now.
  case open
  /// Roster spinner: a sealed utterance is out and no receipt names it yet.
  case awaitingReceipt
  /// ␆ the agent confirmed receipt of the newest delivery.
  case acknowledged
  /// ⚠︎ the channel status could not be read; last state retained.
  case unavailable

  /// Worst news wins the single slot: an unreadable status, then a delivery
  /// still waiting, then a confirmed one, then plain attachment.
  static func resolve(channels: [OverlayChannelDelivery], unavailable: Bool)
    -> OverlayAgentGlyph?
  {
    if unavailable { return .unavailable }
    guard !channels.isEmpty else { return nil }
    let stages = channels.compactMap(\.stage)
    if stages.contains(where: { $0 != .received }) { return .awaitingReceipt }
    if !stages.isEmpty { return .acknowledged }
    return channels.contains(where: \.isOpen) ? .open : .attached
  }

  var character: String? {
    switch self {
    case .attached, .open: "\u{2756}"
    case .awaitingReceipt: nil
    case .acknowledged: "\u{2406}"
    // U+FE0E pins the text presentation: a monochrome sign, never the emoji.
    case .unavailable: "\u{26A0}\u{FE0E}"
    }
  }

  /// VoiceOver label and tooltip lead; one sentence per state.
  var label: String {
    switch self {
    case .attached: String(localized: "Agent attached")
    case .open: String(localized: "Agent channel open")
    case .awaitingReceipt: String(localized: "Waiting for the agent to confirm receipt")
    case .acknowledged: String(localized: "Agent confirmed receipt")
    case .unavailable: String(localized: "Agent channel status unavailable")
    }
  }

  func tone(in palette: OverlayAppearancePalette) -> OverlayColorToken {
    switch self {
    case .attached: palette.mutedText
    case .open: palette.listeningStatus
    // Waiting for a receipt is not a warning (Founder, 2026-11-04): the
    // message's fate reads in checkmarks and text, never in amber.
    case .awaitingReceipt: palette.mutedText
    // Amber stays with transient technical warnings only.
    case .unavailable: palette.processingStatus
    // A read copy is label ink; the heavier double check says the rest.
    case .acknowledged: palette.primaryText
    }
  }

  /// One fixed slot sized for the widest glyph, so a state change never moves
  /// the recording light, the timer or Stop.
  static let slotSize = CGSize(width: 18, height: 22)
}

/// Display-only projection of the controller's per-digit roster snapshot.
struct OverlayChannelHudProjection: Equatable {
  let open: Bool
  let loud: Bool
  let autosealDeadline: Date?
  /// Nil means the controller made no liveness claim.
  let followerAlive: Bool?
  var provider: String? = nil
  var providerSessionID: String? = nil
  /// Whether the live follower's lease names a vc-frame pane. False means a
  /// focus request has nowhere to land; nil means no claim.
  var frameDetected: Bool? = nil
  /// Whether the live follower's lease names an iTerm2 or Terminal.app tab
  /// the follower can bring to front; nil means no claim.
  var terminalDetected: Bool? = nil
  /// `codex://threads/<id>` of a Codex agent's thread in the Codex app,
  /// known whether or not its follower is alive; nil means no thread.
  var codexThreadUrl: String? = nil
  /// Whether the local Codex store holds that thread, so the link opens;
  /// false is a Codex Cloud thread.
  var codexThreadLocal: Bool? = nil
  /// When the live follower's oldest unacknowledged delivery was emitted.
  /// The second liveness layer: a reader process can heartbeat while the
  /// conversation behind it reads nothing (Founder, 2026-10-14).
  var unreadSince: Date? = nil
  /// When a follower that is no longer alive last heartbeat its lease; nil
  /// for a live follower, without a lease or without a claim. The hover
  /// card's "5 min ago" for a gone agent.
  var lastHeartbeat: Date? = nil

  /// Alive by heartbeat, yet nothing read for longer than the stall horizon.
  func isStalled(now: Date = Date()) -> Bool {
    guard followerAlive == true, let unreadSince else { return false }
    return now.timeIntervalSince(unreadSince) >= OverlayState.followerStallHorizon
  }
}

/// Shared by the header and roster; animation never owns delivery state.
struct OverlayAgentStatusMark: View {
  let reduceMotion: Bool
  let glyph: OverlayAgentGlyph
  let palette: OverlayAppearancePalette
  let animates: Bool
  let fontSize: CGFloat

  var showsSpinner: Bool { glyph == .awaitingReceipt }

  var rotates: Bool {
    showsSpinner && animates && !reduceMotion
  }

  func rotation(at time: TimeInterval) -> Angle {
    .degrees(
      rotates ? time.truncatingRemainder(dividingBy: 1) * 360 : 0)
  }

  var body: some View {
    Group {
      if showsSpinner {
        if rotates {
          // Spun by the render server: one of these per waiting row under a
          // 30 Hz timeline committed the window every frame (2026-11-07).
          OverlayRenderServerArc(
            from: 0.08, to: 0.82, lineWidth: 1.5, color: glyph.tone(in: palette).color,
            period: 1,
            phase: rotation(at: Date().timeIntervalSinceReferenceDate).radians,
            accessibilityIdentifier: "overlay-agent-spinner"
          )
          .frame(width: fontSize, height: fontSize)
        } else {
          spinner
        }
      } else if let character = glyph.character {
        // A status sign, not code: the system face carries it (Founder's mono
        // policy, 2026-10-18). The slot below already fixes its box.
        Text(character)
          .font(.system(size: fontSize, weight: .medium))
          .fixedSize()
      }
    }
    .foregroundStyle(glyph.tone(in: palette).color)
    .frame(width: OverlayAgentGlyph.slotSize.width, height: OverlayAgentGlyph.slotSize.height)
  }

  private var spinner: some View {
    Circle()
      .trim(from: 0.08, to: 0.82)
      .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
      .frame(width: fontSize, height: fontSize)
      .accessibilityIdentifier("overlay-agent-spinner")
  }
}

/// The one horizontal flip the overlay's megaphones share: the header's agent
/// button and the broadcast row both face left (Maciej, 2026-10-20).
struct OverlayHorizontalMirror: ViewModifier {
  let mirrored: Bool

  func body(content: Content) -> some View {
    content.scaleEffect(x: mirrored ? -1 : 1, y: 1)
  }
}

extension View {
  func overlayMirrored(_ mirrored: Bool = true) -> some View {
    modifier(OverlayHorizontalMirror(mirrored: mirrored))
  }
}

/// Compact circular glyph for the widget header; capture stays with its owner.
struct OverlayMicrophoneGlyph: View {
  @Environment(\.displayScale) private var displayScale
  private let mark: Mark
  let tint: Color
  var plateOpacity: Double = 0.12
  /// Leave room for a small, in-bounds accessory without moving the plate.
  var markOffset: CGSize = .zero
  /// Flips a symbol horizontally; only the agent megaphone, which faces left
  /// toward the wordmark (Maciej, 2026-10-20).
  var mirrored = false
  static let diameter: CGFloat = 22

  private enum Mark {
    case symbol(String)
    /// One text sign (`OverlayHeaderGlyph`), sized to sit like the symbols.
    case character(String, pointSize: CGFloat)
  }

  init(
    symbol: String, tint: Color, plateOpacity: Double = 0.12, mirrored: Bool = false,
    markOffset: CGSize = .zero
  ) {
    mark = .symbol(symbol)
    self.tint = tint
    self.plateOpacity = plateOpacity
    self.mirrored = mirrored
    self.markOffset = markOffset
  }

  init(character: String, tint: Color, plateOpacity: Double = 0.12) {
    mark = .character(character, pointSize: OverlayHeaderGlyph.pointSize)
    self.tint = tint
    self.plateOpacity = plateOpacity
  }

  var body: some View {
    markView
      .foregroundStyle(tint)
      .offset(markOffset)
      .frame(width: Self.diameter, height: Self.diameter)
      .background { Circle().fill(tint.opacity(plateOpacity)) }
      .overlay {
        Circle()
          .strokeBorder(tint.opacity(0.42), lineWidth: 1 / max(displayScale, 1))
          .accessibilityHidden(true)
      }
  }

  @ViewBuilder
  private var markView: some View {
    switch mark {
    case .symbol(let symbol):
      Image(systemName: symbol)
        .font(.system(size: 9, weight: .semibold))
        .overlayMirrored(mirrored)
    case .character(let character, let pointSize):
      Text(verbatim: character)
        .font(.system(size: pointSize))
        .fixedSize()
    }
  }
}

/// A bound channel whose reader process is gone keeps its row, greyed and
/// faded, so the roster shows at a glance who cannot hear (Maciej,
/// 2026-10-17: "takie sesje na starcie dawać od razu wyszarzonymi"). The
/// audio pair sleeps; the cross and reception policy remain actionable.
/// The one owner of that dim for the bar's pills, the agents list under ✦
/// and the Bus window's roster. Lighter since L5 (2026-11-06): at 45 % and
/// fully grey a gone agent beside live ones read as the default and the
/// live ones as bold; 65 % with half the colour still reads as gone without
/// looking like the resting state.
struct OverlayDisconnectedRowDim: ViewModifier {
  static let opacity: Double = 0.65
  static let grayscale: Double = 0.5
  let disconnected: Bool

  func body(content: Content) -> some View {
    content
      .opacity(disconnected ? Self.opacity : 1)
      .grayscale(disconnected ? Self.grayscale : 0)
  }
}

/// The list's one fold button (Monika, 2026-11-05: "jeden po prawej stronie
/// to był dokładnie taki układ, jaki chciałam"): a muted glyph blended into
/// the background with the rows' hover wash (Maciej, 2026-10-19: "wtopione w
/// tło"). The same button stands in the list's top corner, above its rows,
/// and under the folded rail's pills. `side` fixes its square where the room
/// around it does not grow with the text; the glyph keeps its proportion.
struct OverlaySidebarToggleButton: View {
  let symbol: String
  let title: String
  let identifier: String
  let palette: OverlayAppearancePalette
  let textScale: CGFloat
  var side: CGFloat? = nil
  let action: () -> Void

  var body: some View {
    let square = side ?? 22 * textScale
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 13 * square / 22))
        .frame(width: square, height: square)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable(false)
    .foregroundStyle(palette.mutedText.color)
    .modifier(OverlayRowHoverHighlight(palette: palette, cornerRadius: 6))
    .accessibilityLabel(Text(verbatim: title))
    .accessibilityHint(Text(verbatim: title))
    .accessibilityIdentifier(identifier)
  }
}

/// The drawer's clickable rows answer the pointer the way the tray's plain
/// rows do: the whole row is the hover target, a raised wash appears on
/// enter, and leave clears it. The wash does not hit-test, so the row's own
/// buttons keep clicks, audio, and selection. Icons keep their resting color.
/// `outset` lets a row without its own padding keep its text clear of the
/// wash's edge.
struct OverlayRowHoverHighlight: ViewModifier {
  let palette: OverlayAppearancePalette
  var cornerRadius: CGFloat = CSRadius.chip
  var outset: CGFloat = 0
  var enabled = true
  @State private var hovered = false

  /// A veil, not a surface: `surfaceRaised` lifts dark glass with 5 % white
  /// but paints paper with 80 % of it, which is the milky blob the Founder
  /// saw in the drawer (2026-10-18). `hairline` keeps the same white veil on
  /// ink and shades paper instead of bleaching it. Half the strength of
  /// `OverlayRosterRowSelection`, so pointing at a row never reads as being
  /// on it. The clear branch still names the row's canvas so a disabled row
  /// stays on its palette.
  private var wash: Color {
    guard hovered, enabled else { return palette.desktopBackground.color.opacity(0) }
    return CSColor.hairline(0.05)
  }

  func body(content: Content) -> some View {
    content
      .background {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
          .fill(wash)
          .padding(.horizontal, -outset)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
      .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
      .background {
        OverlayMenuCursorRegion { hovered = enabled && $0 }
      }
  }
}

/// One mark for "this is the open conversation", worn by every roster row:
/// the shared channel and the agents under it, in the drawer. Before the
/// Founder's 2026-10-18 review the roster carried two — a grey wash on an
/// agent row, an accent wash on "0 · All" — and both read as milky glass.
/// The mark is a slim accent bar on the leading edge, where no other row
/// chrome lives, over a veil only a step deeper than hover: the bar says
/// which row, the veil says the whole row. `OverlayGestureFocusRing` keeps
/// the full accent outline, so the middle-click chooser's focus and the open
/// conversation stay two different marks even on the same row.
struct OverlayRosterRowSelection: ViewModifier {
  let palette: OverlayAppearancePalette
  let selected: Bool
  var cornerRadius: CGFloat = CSRadius.chip

  func body(content: Content) -> some View {
    content
      .background {
        if selected {
          RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(CSColor.hairline(0.09))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .overlay(alignment: .leading) {
        if selected {
          // The open conversation is marked in the text tone, not violet:
          // in the bus violet means your voice and terracotta the
          // microphone (Founder, 2026-11-04, decision 4).
          Capsule()
            .fill(palette.primaryText.color)
            .frame(width: 3)
            .padding(.vertical, 3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
  }
}

/// The middle-click chooser's focus (Maciej, 2026-10-17 12:19Z): an accent
/// ring on the focused row, and the pointer entering a row moves the focus
/// there. Hover rides the same tracking region as the row wash, so it answers
/// while Codescribe is not the active app.
struct OverlayGestureFocusRing<RingShape: InsettableShape>: ViewModifier {
  let focused: Bool
  let shape: RingShape
  let palette: OverlayAppearancePalette
  let targetID: String?
  let onHover: ((String) -> Void)?

  func body(content: Content) -> some View {
    content
      .overlay {
        if focused {
          shape
            .strokeBorder(palette.agentAccent.color, lineWidth: 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .background {
        if let targetID, let onHover {
          // The chooser's input target must be current before a click or chord.
          OverlayMenuCursorRegion(coalescesHover: false) { inside in
            if inside { onHover(targetID) }
          }
        }
      }
  }
}

/// The system owns button material, contrast and pointer feedback alongside the composer.
/// `chrome: false` keeps the hit target and drops the glass: the Intercom paints
/// the same glyphs straight onto its fiszka (Maciej, 2026-10-23: "ta sama
/// kolejność to nie te same okrągłe pile — robisz to prosto na powierzchni").
struct OverlayAgentControlStyle: ViewModifier {
  var diameter: CGFloat? = nil
  var chrome = true

  func body(content: Content) -> some View {
    // Maciej, 2026-11-01: the pills wear one material whether the window is
    // key or not; only the agent's own activity changes them.
    styled(content).environment(\.controlActiveState, .key)
  }

  @ViewBuilder
  private func styled(_ content: Content) -> some View {
    if !chrome {
      content.buttonStyle(OverlayFlatControlButtonStyle(diameter: diameter ?? 22))
    } else if let diameter {
      content.buttonStyle(OverlaySizedAudioButtonStyle(diameter: diameter))
    } else if #available(macOS 26.0, *) {
      content.buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.regular)
    } else {
      content.buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.regular)
    }
  }
}

private struct OverlaySizedAudioButtonStyle: ButtonStyle {
  let diameter: CGFloat
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .frame(width: diameter, height: diameter)
      .contentShape(Circle())
      .modifier(OverlayControlGlass(cornerRadius: diameter / 2))
      .opacity(configuration.isPressed ? 0.7 : 1)
  }
}

/// Sets a glyph's ink only when it has one of its own; nil inherits.
struct OverlayGlyphInk: ViewModifier {
  let ink: AnyShapeStyle?
  @ViewBuilder
  func body(content: Content) -> some View {
    if let ink { content.foregroundStyle(ink) } else { content }
  }
}

/// Audio and reception controls share one disabled-aware native hover owner.
/// Each caller supplies its idle ink; on keeps its canonical accent without motion.
/// The button supplies ink so an inner glyph cannot defeat hover feedback.
private struct OverlayAudioControlInk: ViewModifier {
  @Environment(\.isEnabled) private var isEnabled
  let palette: OverlayAppearancePalette
  let lit: Color?
  var unlitOpacity: Double = 1
  var idleInk: Color? = nil

  func body(content: Content) -> some View {
    // The resolved primary ink darkens a light canvas and brightens a dark
    // one. Keep a lit control's hue while giving it its own hover step.
    let hover =
      lit.map { ink in
        let color = NSColor(ink)
        return Color(
          nsColor: color.blended(withFraction: 0.3, of: palette.primaryText.nsColor) ?? color)
      }
      ?? palette.primaryText.color
    content.conversationActionHover(
      restingColor: isEnabled || idleInk == nil
        ? (lit ?? idleInk ?? palette.mutedText.color.opacity(unlitOpacity))
        : palette.mutedText.color,
      hoverColor: hover)
  }
}

/// The same square hit target without a surface of its own: the host's
/// capsule is the surface.
private struct OverlayFlatControlButtonStyle: ButtonStyle {
  let diameter: CGFloat
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .frame(width: diameter, height: diameter)
      .contentShape(Rectangle())
      .opacity(configuration.isPressed ? 0.6 : 1)
  }
}

/// The header's third control: one press to the agent's panel (Frame pane,
/// terminal tab or Codex thread), drawn in the shape of the audio pair.
struct OverlayAgentPanelControl {
  let symbol: String
  let hint: String
  let enabled: Bool
  let action: () -> Void
}

/// Identical controls in the roster and conversation; neither owns capture or playback.
struct OverlayAgentAudioControls: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var renderVisible = false
  let open: Bool
  let muted: Bool?
  let microphoneEnabled: Bool
  let playbackEnabled: Bool
  let palette: OverlayAppearancePalette
  let onMicrophone: () -> Void
  let onPlayback: () -> Void
  var broadcast = false
  /// Founder, 2026-10-14: "Chciałbym wiedzieć kto gada, żeby był jakiś
  /// indikator na głośniku." The speaker of the agent whose reply is playing
  /// turns violet and animates its waves.
  var speaking = false
  /// All keeps a matched pair, one third more prominent than agent controls;
  /// a surface with one control height (the Intercom bar) opts out.
  var broadcastEmphasis = true
  /// Glass circles on the plain canvas (roster rows). A surface that is
  /// itself glass paints the pair flat on it, as the composer paints its own
  /// controls: the Intercom fiszka, the conversation header card and the
  /// pinned All card (Maciej, 2026-10-30: the composer is the reference).
  var chrome = true
  /// The conversation header supplies its measured base height; All scales
  /// both controls together from that base.
  var diameter: CGFloat? = nil
  /// A narrow Intercom row has one place for the pair (Maciej, 2026-10-23:
  /// "może być na jednym miejscu z mikrofonem"): the microphone, which
  /// yields to the speaker while the agent talks so it can be muted.
  var shared = false
  /// The conversation header's third control; a shared slot has no room for it.
  var panel: OverlayAgentPanelControl? = nil
  /// A disconnected agent keeps the same glass; only its glyphs fade, so the
  /// control reads as the agent's state, never the window's.
  var connected = true

  private var speakingNow: Bool { speaking && muted == false }
  private var glyphOpacity: Double { connected ? 1 : OverlayDisconnectedRowDim.opacity }

  /// An open microphone keeps the shared place: that take is still running.
  nonisolated static func sharedShowsSpeaker(speaking: Bool, muted: Bool?, open: Bool) -> Bool {
    speaking && muted == false && !open
  }

  /// Symbol activity follows the existing open input and this actual host.
  /// Reduced motion and hidden windows retain the colored open-state glyph.
  nonisolated static func microphoneActivityActive(
    open: Bool, renderVisible: Bool, reduceMotion: Bool
  ) -> Bool {
    open && renderVisible && !reduceMotion
  }
  private var showsSpeaker: Bool {
    !shared || Self.sharedShowsSpeaker(speaking: speaking, muted: muted, open: open)
  }
  private var showsMicrophone: Bool {
    !shared || !Self.sharedShowsSpeaker(speaking: speaking, muted: muted, open: open)
  }

  static let broadcastScale: CGFloat = 1.33
  static let controlFrame: CGFloat = 16
  /// Roster circles keep their shape in the composer's glass, matched to
  /// the composer's material, so their glyphs take the same muted ink as the
  /// header's instead of the system button's label.
  static let rosterDiameter: CGFloat = 24
  /// Flat controls sit directly on a bar or card without a circle of their own.
  /// A 22pt hit width centers the 12pt glyph with ~5pt on each side so adjacent
  /// controls share a uniform gap without projecting invisible hit targets into
  /// neighboring drag surfaces.
  nonisolated static let flatControlWidth: CGFloat = 22
  private var controlScale: CGFloat { broadcast && broadcastEmphasis ? Self.broadcastScale : 1 }
  private var glyphSize: CGFloat {
    (diameter.map { min(24, max(12, $0 * 0.42)) } ?? 12) * controlScale
  }
  /// Flat Intercom slots keep the bar's height and a compact centered width.
  /// Glass roster slots stay the small glyph box and let the chrome frame center them.
  private var glyphBox: CGFloat {
    let base = chrome ? Self.controlFrame : (diameter ?? Self.controlFrame)
    return base * controlScale
  }
  private var controlWidth: CGFloat {
    if chrome || shared { return glyphBox }
    let scale = diameter.map { $0 / 30.0 } ?? 1
    return round(Self.flatControlWidth * scale) * controlScale
  }

  /// The broadcast row speaks through a left-facing outline megaphone; agent
  /// rows wear the live-speech glyph, a microphone with a waveform (Maciej,
  /// 2026-10-23: "to jest ewidentnie symbol dyktowania live"). The plain
  /// microphone is the composer's dictation verb. Open state takes the same
  /// violet and native layer activity as a speaker that is playing a reply.
  static let liveSpeechSymbol = "waveform.badge.mic"

  var microphoneSymbol: String {
    broadcast ? "megaphone" : Self.liveSpeechSymbol
  }

  /// Recording shares the appearance-aware active-speaker accent.
  private var recordingAccent: Color { palette.agentAccent.color }
  private var idleControlInk: Color { palette.mutedText.color }

  /// Founder, 2026-10-15: the lit speaker swallowed its glyph, because the
  /// glass took the whole accent and so did the symbol; "Wyraźne, ale nie
  /// wyraziste". A lit control washes its glass with a pastel of the colour
  /// and keeps the glyph in the whole colour.
  static let litGlassOpacity = 0.3

  static func litGlass(_ color: Color?) -> Color? {
    color?.opacity(litGlassOpacity)
  }

  private var microphoneLabel: String {
    if broadcast {
      return open
        ? String(localized: "Stop speaking to everyone (Control–0)")
        : String(localized: "Speak to everyone (Control–0)")
    }
    return open ? String(localized: "Stop speaking to agent") : String(localized: "Speak to agent")
  }
  private var microphoneHint: String {
    microphoneEnabled
      ? microphoneLabel
      : String(localized: "Microphone unavailable", comment: "Disabled agent microphone control")
  }
  private var playbackLabel: String {
    if muted == nil { return String(localized: "Playback status unavailable") }
    if broadcast {
      return muted == true
        ? String(localized: "Unmute replies on all channels")
        : String(localized: "Mute replies on all channels")
    }
    return muted == true
      ? String(localized: "Unmute agent replies") : String(localized: "Mute agent replies")
  }
  /// The sentence the old system tooltip showed, including "Speaking" while a reply plays.
  private var speakerHint: String {
    speakingNow ? String(localized: "Speaking") + ". " + playbackLabel : playbackLabel
  }

  /// Names a speaker that cannot run. A missing mute state keeps the status
  /// sentence; a refused control says the action is unavailable.
  private var speakerAccessibilityHint: String {
    if muted == nil { return String(localized: "Playback status unavailable") }
    if !playbackEnabled {
      return String(
        localized: "Playback unavailable", comment: "Disabled agent speaker control")
    }
    return speakerHint
  }

  private var playbackValue: String {
    if muted == nil { return String(localized: "Playback status unavailable") }
    if broadcast {
      return muted == true
        ? String(localized: "All channels muted")
        : String(localized: "Global playback on")
    }
    if speakingNow { return String(localized: "Speaking") }
    return muted == true
      ? String(localized: "Automatic playback muted")
      : String(localized: "Automatic playback on")
  }

  var body: some View {
    // Glass rows keep 6pt between circles. Flat hit squares stay 2pt apart;
    // the inner glyph insets leave 10pt between the symbols at the base size.
    HStack(spacing: chrome ? 6 : 2) {
      if showsMicrophone {
        Button(action: onMicrophone) {
          Image(systemName: microphoneSymbol)
            .overlayMirrored(broadcast)
            .font(.system(size: glyphSize, weight: .semibold))
            .symbolEffect(
              .pulse,
              isActive: Self.microphoneActivityActive(
                open: open, renderVisible: renderVisible, reduceMotion: reduceMotion)
            )
            .frame(
              width: controlWidth, height: glyphBox,
              alignment: .center
            )
            .contentShape(Rectangle())
            .opacity(glyphOpacity)
        }
        .modifier(
          OverlayAudioControlInk(
            palette: palette, lit: open ? recordingAccent : nil,
            idleInk: idleControlInk)
        )
        .tint(Self.litGlass(open ? recordingAccent : nil))
        .disabled(!microphoneEnabled)
        .overlayFastHint(microphoneHint, palette: palette)
        .accessibilityLabel(Text(verbatim: microphoneLabel))
        .accessibilityValue(
          Text(
            verbatim: open
              ? String(localized: "Microphone active") : String(localized: "Microphone off"))
        )
        .accessibilityHint(Text(verbatim: microphoneHint))
        .accessibilityIdentifier("overlay-agent-microphone")
      }

      if showsSpeaker {
        Button(action: onPlayback) {
          Image(
            systemName: muted == nil
              ? "speaker.badge.exclamationmark"
              : muted == true
                ? "speaker.slash.fill" : speakingNow ? "speaker.wave.3.fill" : "speaker.wave.2"
          )
          .font(.system(size: glyphSize, weight: .semibold))
          .symbolEffect(.variableColor.iterative, isActive: speakingNow && !reduceMotion)
          .frame(
            width: controlWidth, height: glyphBox,
            alignment: .center
          )
          .contentShape(Rectangle())
          .opacity(glyphOpacity)
        }
        // Violet means speech is playing; enabled playback alone rests neutral.
        .modifier(
          OverlayAudioControlInk(
            palette: palette, lit: speakingNow ? palette.agentAccent.color : nil,
            idleInk: idleControlInk)
        )
        .tint(Self.litGlass(speakingNow ? palette.agentAccent.color : nil))
        .disabled(!playbackEnabled || muted == nil)
        .overlayFastHint(
          playbackEnabled ? playbackLabel : speakerAccessibilityHint, palette: palette
        )
        .accessibilityLabel(Text(verbatim: playbackLabel))
        .accessibilityValue(Text(verbatim: playbackValue))
        .accessibilityHint(Text(verbatim: speakerAccessibilityHint))
        .accessibilityIdentifier("overlay-agent-speaker")
      }

      if let panel, !shared {
        Button(action: panel.action) {
          Image(systemName: panel.symbol)
            .font(.system(size: glyphSize, weight: .semibold))
            .frame(
              width: controlWidth, height: glyphBox,
              alignment: .center
            )
            .contentShape(Rectangle())
            .opacity(glyphOpacity)
        }
        .modifier(
          OverlayAudioControlInk(
            palette: palette, lit: nil,
            idleInk: idleControlInk)
        )
        .tint(Self.litGlass(nil))
        .disabled(!panel.enabled)
        .overlayFastHint(panel.hint, palette: palette)
        .accessibilityLabel(Text(verbatim: panel.hint))
        .accessibilityIdentifier("overlay-agent-panel-focus")
      }
    }
    .modifier(
      OverlayAgentControlStyle(diameter: diameter.map { $0 * controlScale }, chrome: chrome)
    )
    // Founder, 2026-10-15: an I-beam showed between and over these buttons.
    // They float above message and transcript text, whose tracking set the
    // text cursor; the pair and its gap claim the arrow like the drawer does.
    .background { OverlayMenuCursorRegion() }
    .background {
      OverlayRenderVisibility(
        onHidden: { renderVisible = false }, onChange: { renderVisible = $0 }
      )
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }
}

/// A rendered command carries its real availability and existing owner callback.
/// It never owns a second conversation, recorder or preference.
struct OverlayAgentPillMenuAction {
  let title: String
  let symbol: String
  let identifier: String
  let enabled: Bool
  let perform: () -> Void
}

struct OverlayAgentPillMenuActions {
  let write: OverlayAgentPillMenuAction
  let microphone: OverlayAgentPillMenuAction?
  let playback: OverlayAgentPillMenuAction?
  let showInAgents: OverlayAgentPillMenuAction?
  let focus: OverlayAgentPillMenuAction?
  let archive: OverlayAgentPillMenuAction?
  var sync: OverlayAgentPillMenuAction? = nil
}

/// The one owner of reception changes (Copilot on #183). The marks, the pill
/// menu and the Intercom each kept their own pending flag and built the next
/// policy from the roster's cached receipt, which the poll refreshes only
/// every 500 ms: the moon and then the antenna inside that window wrote `.off`
/// over the lit moon. A change now starts from the latest read-back, holds
/// every surface for that agent until the helper's new receipt is read back,
/// and a poll that began before the write cannot paint the old receipt over it.
@MainActor
@Observable
final class OverlayBroadcastPolicyLedger {
  static let shared = OverlayBroadcastPolicyLedger()

  private(set) var pending: Set<AgentPlaybackIdentity> = []
  /// Receipts read back after this app's own writes, shown until a poll that
  /// started after the last write reports.
  private(set) var readBacks: [AgentPlaybackIdentity: AgentBroadcastPolicy] = [:]
  /// Identities whose helper receipt the last admitted poll actually read.
  /// The poll's policy fails open to `.on`; this set lets a surface tell
  /// "no receipt" from "on" instead of pretending the agent listens.
  private(set) var receipted: Set<AgentPlaybackIdentity> = []
  @ObservationIgnored private(set) var revision: UInt64 = 0
  @ObservationIgnored private let write:
    @MainActor (AgentBroadcastPolicy, AgentPlaybackIdentity) async throws -> Void
  @ObservationIgnored private let readBack:
    @MainActor (AgentPlaybackIdentity) async -> AgentBroadcastPolicy?

  init(
    write:
      @escaping @MainActor (AgentBroadcastPolicy, AgentPlaybackIdentity) async throws ->
      Void = { policy, identity in
        try await OverlayBroadcastPolicyMenu.setPolicy(policy, for: identity)
      },
    readBack: @escaping @MainActor (AgentPlaybackIdentity) async -> AgentBroadcastPolicy? = {
      identity in
      await RealAgentBridgeInstaller.broadcastPolicySnapshot(for: [identity])[identity]
    }
  ) {
    self.write = write
    self.readBack = readBack
  }

  func policy(for identity: AgentPlaybackIdentity, polled: AgentBroadcastPolicy)
    -> AgentBroadcastPolicy
  {
    readBacks[identity] ?? polled
  }

  func isPending(_ identity: AgentPlaybackIdentity?) -> Bool {
    identity.map { pending.contains($0) } ?? false
  }

  /// A receipt was read for this agent, by a poll or after this app's own
  /// write. False before the first poll and while the helper has none.
  func policyKnown(_ identity: AgentPlaybackIdentity?) -> Bool {
    guard let identity else { return false }
    return readBacks[identity] != nil || receipted.contains(identity)
  }

  /// Called with an admitted poll's receipts, in the same step that paints
  /// its policies. Equal sets write nothing, so a quiet poll invalidates no
  /// reader.
  func noteReceipts(_ identities: Set<AgentPlaybackIdentity>) {
    if receipted != identities { receipted = identities }
  }

  /// Edits one axis of the latest policy. A second change while one is in
  /// flight for the same agent, or an edit that changes nothing, writes
  /// nothing.
  func change(
    _ identity: AgentPlaybackIdentity, polled: AgentBroadcastPolicy,
    _ edit: (inout AgentBroadcastPolicy) -> Void
  ) async throws {
    guard !pending.contains(identity) else { return }
    let base = policy(for: identity, polled: polled)
    var next = base
    edit(&next)
    guard next != base else { return }
    pending.insert(identity)
    revision &+= 1
    defer {
      pending.remove(identity)
      revision &+= 1
    }
    try await write(next, identity)
    // Published before the hold lifts, so the next click starts from it.
    readBacks[identity] = await readBack(identity) ?? next
  }

  /// A poll that started at `revision` may paint its receipts only when no
  /// change began or ended meanwhile; it is then newer than every read-back.
  func admitsPoll(startedAt revision: UInt64) -> Bool {
    guard revision == self.revision, pending.isEmpty else { return false }
    if !readBacks.isEmpty { readBacks = [:] }
    return true
  }
}

/// Wake policy lives on the agent's own row (Maciej, 2026-10-17, "Słowo"):
/// a right-click context menu with a checkmark replaces the disclosure list
/// that used to hang under 0 · All. A single member gives the row its own
/// actions; the 0 · All row carries every member as a submenu, so nine or
/// fifteen agents never need a second column. The command path is unchanged.
struct OverlayBroadcastPolicyMenu: ViewModifier {
  let members: [OverlayChannelDelivery]
  let palette: OverlayAppearancePalette
  let enabled: Bool
  var errorAlignment: HorizontalAlignment = .leading
  var agentActions: OverlayAgentPillMenuActions? = nil
  var showsInlineError = true
  var showsButton = false
  var secondaryActionsOnly = false
  /// Roster rows: sync and the panel jump always live here, and show inline
  /// beside the receipt only when the row is wide enough for the whole name.
  var carriesRowMarks = false
  var isBroadcast = false
  var focusState: OverlayAgentPanelFocusState? = nil
  @State private var commandError: String?
  @State private var exportOutcome: ThreadExportOutcome?

  @MainActor
  static func setPolicy(
    _ policy: AgentBroadcastPolicy, for identity: AgentPlaybackIdentity,
    installer: RealAgentBridgeInstaller = RealAgentBridgeInstaller()
  ) async throws {
    try await RealAgentBridgeInstaller.setBroadcastPolicy(
      policy, for: identity, installer: installer)
  }

  @MainActor
  static func exportHistory(
    channel: String, agentOnly: Bool,
    installer: RealAgentBridgeInstaller = RealAgentBridgeInstaller()
  ) async throws -> String {
    try await RealAgentBridgeInstaller.exportChannelHistory(
      channel: channel, agentOnly: agentOnly, installer: installer)
  }

  func body(content: Content) -> some View {
    if members.isEmpty && !isBroadcast {
      content
    } else {
      VStack(alignment: errorAlignment, spacing: 2) {
        if showsButton {
          Menu {
            menuContents
          } label: {
            Image(systemName: "ellipsis")
              .font(.system(size: 12, weight: .semibold))
              .frame(width: 16, height: 16)
              .overlay(alignment: .topTrailing) {
                if let focusState {
                  if focusState.isRequesting {
                    ProgressView().controlSize(.mini)
                      .scaleEffect(0.6)
                      .offset(x: 7, y: -5)
                  } else {
                    Image(
                      systemName: focusState.isFailed
                        ? "minus.circle.fill" : "checkmark.circle.fill"
                    )
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(
                      focusState.isFailed ? palette.mutedText.color : palette.primaryText.color
                    )
                    .offset(x: 5, y: -4)
                  }
                }
              }
          }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .fixedSize()
          .accessibilityLabel(Text("Agent actions"))
          .accessibilityValue(Text(verbatim: focusState?.statusText ?? ""))
          .overlayFastHint(
            focusState?.statusText ?? String(localized: "Agent actions"), palette: palette)
        } else {
          content.contextMenu { menuContents }
        }
        if let commandError, showsInlineError {
          OverlayStatusNotice(
            text: Text(verbatim: commandError), severity: .error, palette: palette, size: 13
          )
          .accessibilityIdentifier("overlay-broadcast-policy-error")
        }
      }
      .alert(
        exportOutcome?.title ?? Text(verbatim: ""),
        isPresented: Binding(
          get: { exportOutcome != nil },
          set: { if !$0 { exportOutcome = nil } }
        ),
        presenting: exportOutcome
      ) { outcome in
        if case .saved(let path, _) = outcome {
          let url = URL(fileURLWithPath: path)
          Button("Reveal in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([url])
          }
          Button("Open") {
            NSWorkspace.shared.open(url)
          }
        }
        Button("OK", role: .cancel) {}
      } message: { outcome in
        outcome.message
      }
    }
  }

  @ViewBuilder
  private var menuContents: some View {
    if let commandError, !showsInlineError {
      Text(verbatim: commandError)
      Divider()
    }
    if !isBroadcast, members.count == 1, let member = members.first {
      if !secondaryActionsOnly, let agentActions {
        agentCommands(agentActions)
        Divider()
      } else if carriesRowMarks, let agentActions,
        agentActions.sync != nil || agentActions.focus != nil
      {
        if let sync = agentActions.sync { agentCommand(sync) }
        if let focus = agentActions.focus { agentCommand(focus) }
        Divider()
      }
      policyActions(for: member)
      exportSection(channel: member.channel, title: "\(member.channel) · \(member.agent)")
      // The jump to the agent's panel is a button beside the pair (header);
      // roster rows carry it here and show it inline only when it fits.
      if let archive = agentActions?.archive {
        Divider()
        agentCommand(archive, role: .destructive)
      }
    } else {
      ForEach(members) { member in
        Menu {
          policyActions(for: member)
          exportSection(channel: member.channel, title: "\(member.channel) · \(member.agent)")
        } label: {
          Label {
            Text(verbatim: "\(member.channel) · \(member.agent)")
          } icon: {
            Image(systemName: member.broadcastPolicy.statusSymbol)
          }
        }
      }
      exportSection(channel: "0", title: "0 · All")
    }
  }

  @ViewBuilder
  private func exportSection(channel: String, title: String) -> some View {
    Section {
      Button("Export to Markdown") {
        export(channel: channel, title: title, agentOnly: false)
      }
      .disabled(!enabled)
      .accessibilityIdentifier("overlay-agent-menu-export-\(channel)")
      Button("Export Agent replies only") {
        export(channel: channel, title: title, agentOnly: true)
      }
      .disabled(!enabled)
      .accessibilityIdentifier("overlay-agent-menu-export-agent-\(channel)")
    } header: {
      Text(
        "Exports save to the Transcripts folder",
        comment: "Menu section header above the Markdown export actions")
    }
  }

  private func export(channel: String, title: String, agentOnly: Bool) {
    commandError = nil
    Task { @MainActor in
      do {
        let path = try await Self.exportHistory(channel: channel, agentOnly: agentOnly)
        exportOutcome = .saved(path: path, assistantOnly: agentOnly)
      } catch {
        exportOutcome = .failed(threadTitle: title, assistantOnly: agentOnly)
      }
    }
  }

  @ViewBuilder
  private func agentCommands(_ actions: OverlayAgentPillMenuActions) -> some View {
    agentCommand(actions.write)
    if let microphone = actions.microphone { agentCommand(microphone) }
    if let playback = actions.playback { agentCommand(playback) }
    if let showInAgents = actions.showInAgents { agentCommand(showInAgents) }
    if let focus = actions.focus { agentCommand(focus) }
  }

  private func agentCommand(
    _ command: OverlayAgentPillMenuAction, role: ButtonRole? = nil
  ) -> some View {
    Button(role: role, action: command.perform) {
      Label(command.title, systemImage: command.symbol)
    }
    .disabled(!command.enabled)
    .accessibilityIdentifier(command.identifier)
  }

  @ViewBuilder
  private func policyActions(for channel: OverlayChannelDelivery) -> some View {
    // Channel 0 is membership; Do not disturb is the moon. Two axes, each its
    // own box, neither greyed by the other (Maciej, 2026-10-23: the moon must
    // light "w dowolnym momencie, nie tylko jeśli kanał 0 jest wyłączony").
    let locked =
      !enabled || channel.broadcastIdentity == nil
      || OverlayBroadcastPolicyLedger.shared.isPending(channel.broadcastIdentity)
    Toggle(
      isOn: Binding(
        get: { channel.broadcastPolicy.member },
        set: { member in apply(to: channel) { $0.member = member } }
      )
    ) {
      Text("Channel 0", comment: "Pill context menu: membership in channel-zero broadcasts")
    }
    .disabled(locked)
    Toggle(
      isOn: Binding(
        get: { channel.broadcastPolicy.moon },
        set: { moon in apply(to: channel) { $0.moon = moon } }
      )
    ) {
      Text(
        "Do not disturb",
        comment:
          "Agent pill menu: ticked, deliveries wait in the mailbox without waking the agent"
      )
    }
    .disabled(locked)
  }

  private func apply(
    to channel: OverlayChannelDelivery, _ edit: @escaping (inout AgentBroadcastPolicy) -> Void
  ) {
    let ledger = OverlayBroadcastPolicyLedger.shared
    guard let identity = channel.broadcastIdentity, !ledger.isPending(identity) else { return }
    let polled = channel.broadcastPolicy
    commandError = nil
    Task { @MainActor in
      do {
        try await ledger.change(identity, polled: polled, edit)
      } catch {
        commandError = String(localized: "Couldn't change broadcast reception.")
      }
    }
  }
}

/// The agent's two reception marks beside its name, each a one-click switch
/// (Maciej, 2026-10-23: "symbole broadcastu zrób klikalnymi"): the antenna
/// joins or leaves channel 0, the moon lights or clears do-not-disturb. They
/// move independently and neither greys the other. The roster, the Intercom
/// fiszki and the pill menu all issue the same command through the helper.
struct OverlayReceptionMarks: View {
  /// The lit antenna's ink, the one owner for these marks and the agents
  /// list under ✦ (L7, 2026-11-06): the regular ink while the agent hears
  /// channel 0, as the chip's hover card draws it (`primary`). The crossed
  /// antenna takes the muted tone. Violet stays with a voice on the bus (an
  /// agent speaking, your voice to an agent), never with reception.
  static func antennaInk(_ palette: OverlayAppearancePalette) -> OverlayColorToken {
    palette.primaryText
  }

  let channel: OverlayChannelDelivery
  let palette: OverlayAppearancePalette
  let textScale: CGFloat
  var enabled = true

  private var policy: AgentBroadcastPolicy { channel.broadcastPolicy }
  /// Any surface's change in flight holds these marks too.
  private var pending: Bool {
    OverlayBroadcastPolicyLedger.shared.isPending(channel.broadcastIdentity)
  }

  var body: some View {
    HStack(spacing: 3) {
      mark(
        symbol: policy.statusSymbol, lit: policy.member,
        litColor: Self.antennaInk(palette).color,
        hint: policy.member
          ? String(localized: "Leave channel 0") : String(localized: "Join channel 0"),
        help: policy.statusHelp, identifier: "overlay-broadcast-policy-\(channel.channel)"
      ) {
        apply { $0.member.toggle() }
      }
      // The moon speaks through its shape alone: a dimmed outline when clear,
      // a filled moon in the row's own text colour when lit. The amber of
      // `processingStatus` made it a yellow warning beside the name (Maciej,
      // 2026-10-23: "żółty księżyc zamiast kontur ↔ wypełnienie, brzydko").
      mark(
        symbol: policy.quietSymbol, lit: policy.moon, litColor: palette.primaryText.color,
        unlitOpacity: 0.45,
        hint: policy.moon
          ? String(localized: "Turn off do not disturb") : String(localized: "Do not disturb"),
        help: policy.quietHelp, identifier: "overlay-quiet-policy-\(channel.channel)"
      ) {
        apply { $0.moon.toggle() }
      }
    }
    .accessibilityIdentifier("overlay-reception-marks-\(channel.channel)")
  }

  private func mark(
    symbol: String, lit: Bool, litColor: Color, unlitOpacity: Double = 1,
    hint: String, help: String, identifier: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 10 * textScale))
        .frame(width: 14 * textScale, height: 14 * textScale)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .modifier(
      OverlayAudioControlInk(
        palette: palette, lit: lit ? litColor : nil, unlitOpacity: unlitOpacity)
    )
    .disabled(!enabled || pending || channel.broadcastIdentity == nil)
    .overlayFastHint(hint, palette: palette)
    .accessibilityLabel(Text(verbatim: help))
    .accessibilityIdentifier(identifier)
  }

  private func apply(_ edit: @escaping (inout AgentBroadcastPolicy) -> Void) {
    guard let identity = channel.broadcastIdentity, !pending else { return }
    let polled = policy
    Task { @MainActor in
      // A refused command leaves the mark as the receipt still says; the pill
      // menu's inline error is the place that names the refusal.
      try? await OverlayBroadcastPolicyLedger.shared.change(identity, polled: polled, edit)
    }
  }
}

/// One `currentConversations` answer per input set. The roster value is a
/// struct the overlay rebuilds every body pass, but inside that pass each
/// row, pill and menu asked for the filtered list again (Time Profiler,
/// 2026-11-07, 40 s of dictation: 12 % of the main thread in the rebuilds).
/// Copies of the struct share this reference, so one pass computes once; a
/// changed input (tests mutate `archivedOwners` after init) recomputes.
private final class OverlayCurrentConversationsMemo {
  var conversations: [OverlayConversation] = []
  var archivedOwners: Set<OverlayConversationOwner> = []
  var hudStates: [String: OverlayChannelHudProjection] = [:]
  var value: [OverlayConversation]?
}

/// A quiet notification affordance opens the full monitor on the overlay canvas.
struct OverlayChannelStatusView: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// Not `@Environment`: the overlay calls `monitorBody` on this value from its
  /// own body, so the struct is never installed and an environment property
  /// reads its default. ⌘+ grew the docked column and the conversation while
  /// the roster's text stayed at 1.0 (Maciej, 2026-10-19). `monitorBody` sets
  /// the scale read where the column is installed.
  private var textScale: CGFloat = 1

  let channels: [OverlayChannelDelivery]
  let rosterReady: Bool
  let unavailable: Bool
  let palette: OverlayAppearancePalette
  /// False while the panel is hidden or occluded: the waiting spinner must not
  /// keep the render loop awake.
  let animates: Bool
  let hudStates: [String: OverlayChannelHudProjection]
  let agentDescriptors: [String: String]
  let onToggleChannel: ((UInt8) -> Void)?
  let toggleError: String?
  var pendingToggleChannels: Set<String> = []
  let conversations: [OverlayConversation]
  let selectedConversationID: String?
  let unreadCounts: [String: Int]
  let onSelectConversation: ((String?) -> Void)?
  /// Explicit writing opens that conversation; it is its own recipient.
  var onWriteConversation: ((OverlayConversation) -> Void)? = nil
  /// Conversations whose draft is linked to another's: their roster chain is
  /// lit. A press toggles the row's link with the open conversation, the
  /// inbox included (Maciej, 2026-10-30 14:12: the chain is the sync toggle,
  /// as on the fiszki).
  var syncedConversationIDs: Set<String> = []
  /// Set while the open conversation's sync cannot change. The chain and the
  /// row menu say this instead of acting and staying silent.
  var syncLockReason: String? = nil
  /// Live owners of a sync that is not the open conversation's.
  var syncOccupiedElsewhere: Set<String> = []
  var onToggleDraftSync: ((String) -> Void)? = nil
  let onShowMonitor: (() -> Void)?
  /// Explicitly show this agent in the list. Unlike the header toggle, this
  /// callback never closes a panel or stops a recording.
  var onShowAgentInMonitor: ((String) -> Void)? = nil
  /// The pointer over the agents list under ✦. The list is a child window, so
  /// the overlay's own hover ends when the pointer moves onto it; this keeps
  /// mini's auto-hide and the auto-collapse held while the list is in use.
  var onAgentsListHover: ((Bool) -> Void)? = nil
  var headerSelected = false
  var fullListVisible = false
  /// Mini sets this: it has no chips, so the Agents button itself says an
  /// agent speaks (L15, 2026-11-06). The expanded bar leaves it off; its
  /// chips carry the speaking dot.
  var signalsSpeaking = false
  /// The project each bound agent works in (`OverlayState.channelAgentProjects`).
  var agentProjects: [String: String] = [:]
  /// The stored display name of the shared channel 0, empty for the default
  /// (`OverlaySharedChannelName`).
  var sharedChannelStoredName = ""
  var sharedChannelName: String { OverlaySharedChannelName.display(sharedChannelStoredName) }
  /// The recording agent is on screen: a press stops its capture.
  var agentMicrophoneStops = false
  var mutedChannels: [String: Bool] = [:]
  var pendingMuteChannels: Set<String> = []
  var onTogglePlayback: ((String) -> Void)?
  var playbackError: String?
  var archiveCandidates: [String: OverlayConversationOwner] = [:]
  var pendingArchives: Set<OverlayConversationOwner> = []
  var archivedOwners: Set<OverlayConversationOwner> = []
  var onArchiveAgent: ((OverlayConversationOwner) -> Void)?
  var archiveError: String?
  var panelFocusStates: [String: OverlayAgentPanelFocusState] = [:]
  var panelFocusAvailable = false
  var onFocusAgentPanel: ((OverlayConversationOwner) -> Void)?
  /// The row the middle-click chooser has focused, and the hover that moves it.
  var gestureFocusID: String?
  var onGestureHover: ((String) -> Void)?
  /// The list's fold, in the band above its first row, and the rail's
  /// unfold, in the same band above its pills. Nil leaves the column without the button.
  var onFoldList: (() -> Void)?
  var onUnfoldList: (() -> Void)?
  var searchModel: OverlayConversationSearchModel?
  @State private var internalSearchModel = OverlayConversationSearchModel()
  private let currentConversationsMemo = OverlayCurrentConversationsMemo()

  var activeSearchModel: OverlayConversationSearchModel {
    searchModel ?? internalSearchModel
  }

  init(
    channels: [OverlayChannelDelivery], unavailable: Bool,
    palette: OverlayAppearancePalette, animates: Bool,
    hudStates: [String: OverlayChannelHudProjection] = [:],
    agentDescriptors: [String: String] = [:],
    onToggleChannel: ((UInt8) -> Void)? = nil,
    toggleError: String? = nil,
    pendingToggleChannels: Set<String> = [],
    conversations: [OverlayConversation] = [], selectedConversationID: String? = nil,
    unreadCounts: [String: Int] = [:], onSelectConversation: ((String?) -> Void)? = nil,
    onShowMonitor: (() -> Void)? = nil,
    searchModel: OverlayConversationSearchModel? = nil,
    rosterReady: Bool = true
  ) {
    self.channels = channels
    self.rosterReady = rosterReady
    self.unavailable = unavailable
    self.palette = palette
    self.animates = animates
    self.hudStates = hudStates
    self.agentDescriptors = agentDescriptors
    self.onToggleChannel = onToggleChannel
    self.toggleError = toggleError
    self.pendingToggleChannels = pendingToggleChannels
    self.conversations = conversations
    self.selectedConversationID = selectedConversationID
    self.unreadCounts = unreadCounts
    self.onSelectConversation = onSelectConversation
    self.onShowMonitor = onShowMonitor
    self.searchModel = searchModel
  }

  /// Common roster and command projection. A floating card can override only
  /// conversation presentation; the execution and broadcast policy stay shared.
  static func intercomRoster(
    state: OverlayState, palette: OverlayAppearancePalette, animates: Bool,
    includesGestureFocus: Bool = true,
    onRevealConversation: (() -> Void)? = nil,
    onOpenConversation: ((String) -> Void)? = nil
  ) -> OverlayChannelStatusView {
    let ownedConversations = Self.currentConversations(
      conversations: state.conversations, archivedOwners: state.archivedAgentOwners,
      hudStates: state.channelHudStates)
    // Filtered, projected and sorted on every read: take it once per roster.
    let visibleRows = state.visibleChannelRows
    var view = OverlayChannelStatusView(
      channels: visibleRows.filter { $0.channel != "0" },
      unavailable: state.channelStatusUnavailable,
      palette: palette, animates: animates,
      hudStates: state.channelHudStates,
      agentDescriptors: state.channelAgentDescriptors,
      onToggleChannel: { digit in
        guard let conversation = ownedConversations.first(where: { $0.channel == String(digit) })
        else { return }
        Task {
          await state.toggleConversationMicrophone(
            conversation, keepsAgentList: true, preservesPresentation: onOpenConversation != nil)
        }
      },
      toggleError: state.channelToggleError,
      pendingToggleChannels: state.pendingChannelToggles,
      conversations: state.conversations,
      selectedConversationID: state.selectedConversationID,
      unreadCounts: Dictionary(
        uniqueKeysWithValues: state.conversations.map {
          ($0.id, state.unreadReplies(in: $0))
        }),
      // A row or a rail pill: in the agents view the conversation slides out.
      onSelectConversation: { id in
        if let id {
          if let onOpenConversation {
            onOpenConversation(id)
          } else {
            state.chooseConversation(id)
            onRevealConversation?()
          }
        } else {
          state.selectConversation(nil)
        }
      },
      onShowMonitor: state.toggleAgentSidebar,
      // The drawer value is rebuilt on every body pass and only its
      // `monitorBody(...)` is installed, so a `@State` on it never persists:
      // each HUD tick handed the drawer a fresh, empty search model and the
      // query vanished mid-typing. The overlay state owns the model.
      searchModel: state.savedConversationSearch,
      rosterReady: state.hasLoadedChannelRoster
    )
    view.mutedChannels = state.channelPlaybackMuted
    view.agentProjects = state.channelAgentProjects
    view.headerSelected =
      !state.isCollapsed && state.windowContentSurface == .agents
    view.fullListVisible = !state.isCollapsed && state.agentListPresented
    view.sharedChannelStoredName = state.sharedChannelStoredName
    view.agentMicrophoneStops = state.agentsButtonStopsRecording
    view.pendingMuteChannels = state.pendingPlaybackChannels
    view.onTogglePlayback = { channel in
      guard let conversation = ownedConversations.first(where: { $0.channel == channel }) else {
        return
      }
      Task { await state.toggleConversationPlayback(conversation) }
    }
    view.playbackError = state.playbackPreferenceError
    view.archiveCandidates = Dictionary(
      uniqueKeysWithValues: visibleRows.compactMap {
        state.archiveCandidate(for: $0.channel).map { ($0.channel, $0) }
      })
    view.pendingArchives = state.pendingAgentArchives
    view.archivedOwners = state.archivedAgentOwners
    view.syncedConversationIDs = state.draftSyncRosterIDs()
    view.syncOccupiedElsewhere = state.draftSyncOccupiedElsewhereIDs()
    view.syncLockReason = state.selectedConversation.flatMap {
      state.draftSyncLockReason(anchoredAt: $0.id)
    }
    view.onToggleDraftSync = { id in
      // The open conversation anchors the set; on its own row the chain
      // unlinks it. Without an open conversation there is nothing to link to.
      guard let source = state.selectedConversation else { return }
      if source.id == id {
        let wasLinked = state.draftSyncLinkedIDs(anchoredAt: source.id).contains(id)
        state.stopDraftSync(for: id)
        if wasLinked, state.hasSynchronizedDraft(id),
          let reason = state.draftSyncLockReason(anchoredAt: source.id)
        {
          state.showFooterNotice(reason)
        }
      } else if !state.toggleDraftSync(from: source.id, with: id),
        let reason = state.draftSyncLockReason(anchoredAt: source.id)
          ?? state.draftSyncLockReason(anchoredAt: id)
      {
        state.showFooterNotice(reason)
      }
    }
    view.onArchiveAgent = { owner in Task { await state.archiveAgent(owner) } }
    view.archiveError = state.agentArchiveError
    view.panelFocusStates = state.agentPanelFocusStates
    view.panelFocusAvailable = state.agentPanelFocusAvailable
    // The view resolves the destination per row; `vc-frame` gates only Frame.
    view.onFocusAgentPanel = { state.focusAgentPanel($0) }
    // Header/map projections do not render chooser focus. Only the roster's
    // observation scope needs this hover-driven dependency.
    if includesGestureFocus { view.gestureFocusID = state.agentGestureFocusID }
    view.onGestureHover = { state.hoverAgentGestureTarget($0) }
    view.onAgentsListHover = { state.setPointerHovering($0) }
    view.onShowAgentInMonitor = { [view] digit in
      if let channel = view.channels.first(where: { $0.channel == digit }),
        let conversation = view.conversation(for: channel)
      {
        state.chooseConversation(conversation.id)
      }
      state.showAgentMonitor()
      state.focusAgentRoster()
      onRevealConversation?()
    }
    return view
  }

  static func toggleDigit(for channel: String) -> UInt8? {
    guard let digit = UInt8(channel), (0...9).contains(digit) else { return nil }
    return digit
  }

  func toggle(_ channel: OverlayChannelDelivery) {
    guard let digit = Self.toggleDigit(for: channel.channel) else { return }
    onToggleChannel?(digit)
  }

  func isOpen(_ channel: OverlayChannelDelivery) -> Bool {
    hudStates[channel.channel]?.open ?? channel.isOpen
  }

  func hasDeadFollower(_ channel: OverlayChannelDelivery) -> Bool {
    hudStates[channel.channel]?.followerAlive == false
  }

  /// Nobody reads this channel: its follower is gone, or alive with a backlog
  /// unread past the stall horizon.
  func isInactive(_ channel: OverlayChannelDelivery) -> Bool {
    hasDeadFollower(channel) || hasStalledFollower(channel)
  }

  func hasStalledFollower(_ channel: OverlayChannelDelivery) -> Bool {
    hudStates[channel.channel]?.isStalled() == true
  }

  /// Whole minutes since the stalled follower's oldest unread delivery.
  func stalledMinutes(_ channel: OverlayChannelDelivery) -> Int? {
    guard let since = hudStates[channel.channel]?.unreadSince, hasStalledFollower(channel)
    else { return nil }
    return max(1, Int(Date().timeIntervalSince(since) / 60))
  }

  var glyph: OverlayAgentGlyph {
    OverlayAgentGlyph.resolve(channels: channels, unavailable: unavailable) ?? .attached
  }

  func showMonitor() { onShowMonitor?() }

  func notificationTitle(for channel: OverlayChannelDelivery) -> String {
    let title = channel.channel + " · " + channel.agent
    guard let conversation = conversation(for: channel),
      let count = unreadCounts[conversation.id], count > 0
    else { return title }
    return title + " (" + String(count) + ")"
  }

  /// Open agent capture is violet and pulsing. Its glyph distinguishes an
  /// individual microphone from an explicit channel-zero broadcast.
  var agentCaptureOpen: Bool {
    hudStates.values.contains(where: \.open)
  }

  private var headerTitle: String {
    guard agentCaptureOpen else { return String(localized: "Agents") }
    let action =
      agentMicrophoneStops ? String(localized: "Stop recording") : String(localized: "Agents")
    return action + ". " + OverlayRecordingLight.agent.tooltip
  }

  @ViewBuilder
  private var headerGlyph: some View {
    if agentCaptureOpen {
      let broadcasting = hudStates["0"]?.open == true
      OverlayMicrophoneGlyph(
        symbol: broadcasting ? "megaphone" : OverlayAgentAudioControls.liveSpeechSymbol,
        tint: OverlayRecordingLight.agent.color, mirrored: broadcasting
      )
      .symbolEffect(.pulse, isActive: animates && !reduceMotion)
    } else if agentsButtonSpeaking {
      // Mini while an agent's reply plays aloud (L15): the star wears the
      // speaking dot's violet and blinks gently on its beat; Reduce Motion
      // and a hidden panel hold it steady, the colour alone.
      TimelineView(
        .animation(
          minimumInterval: OverlayAgentStatusDot.speakingBeat,
          paused: reduceMotion || !animates)
      ) { context in
        OverlayMicrophoneGlyph(
          character: OverlayHeaderGlyph.agents, tint: palette.agentAccent.color,
          plateOpacity: headerSelected ? 0 : 0.12
        )
        .opacity(
          Self.speakingStarOpacity(
            at: context.date.timeIntervalSinceReferenceDate,
            steady: reduceMotion || !animates))
      }
    } else {
      // The chrome owns the selected wash; the glyph drops its own plate.
      OverlayMicrophoneGlyph(
        character: OverlayHeaderGlyph.agents,
        tint: headerSelected
          ? OverlayHeaderAccent.agents.selectionTint(in: palette) : palette.mutedText.color,
        plateOpacity: headerSelected ? 0 : 0.12
      )
    }
  }

  /// Mini's Agents button signals a speaking agent: one of the agents'
  /// replies plays aloud (`speakingDigits`, the chips' and the list's own
  /// source) and no agent capture owns the button.
  var agentsButtonSpeaking: Bool {
    signalsSpeaking && !agentCaptureOpen && !speakingDigits.isEmpty
  }

  /// The speaking star's faint beat is gentler than the dot's: the star is
  /// a control, not a small mark.
  static let speakingStarFaintOpacity = 0.6

  /// The star's opacity at `time`: full and faint on the speaking dot's
  /// beat, or full when held steady.
  static func speakingStarOpacity(at time: TimeInterval, steady: Bool) -> Double {
    guard !steady else { return 1 }
    return Int(time / OverlayAgentStatusDot.speakingBeat) % 2 == 0 ? 1 : speakingStarFaintOpacity
  }

  /// The quick switcher is useful on every surface except the already-visible
  /// full roster. A selected Agents glyph can also mean a conversation/rail.
  var headerHoverListRows: [OverlayAgentsHoverRow] {
    agentCaptureOpen || fullListVisible ? [] : hoverListRows
  }

  var body: some View {
    Button(action: showMonitor) {
      headerGlyph
        .contentShape(Circle())
        .overlay(alignment: .topTrailing) {
          if attentionUnread {
            Circle()
              .fill(palette.primaryText.color)
              .frame(width: 5, height: 5)
              .offset(x: 2, y: -2)
              .accessibilityLabel("Unread replies")
              .accessibilityIdentifier("overlay-unread-replies")
          }
        }
    }
    .buttonStyle(.plain)
    .csFocusOutline()
    .fixedSize()
    .modifier(
      OverlayAgentsHoverListChrome(
        title: headerTitle, palette: palette, selected: headerSelected,
        rows: headerHoverListRows,
        onOpen: { onSelectConversation?($0) }, onHover: onAgentsListHover)
    )
    .accessibilityLabel(
      agentMicrophoneStops ? String(localized: "Stop recording") : String(localized: "Agents")
    )
    .accessibilityAddTraits(headerSelected ? .isSelected : [])
    .accessibilityValue(agentCaptureOpen ? OverlayRecordingLight.agent.name : glyph.label)
    .accessibilityIdentifier("overlay-agent-glyph")
  }

  var monitorBody: some View {
    monitorBody(maximumHeight: 480)
  }

  /// The Agents button's dot: "you have a message" on channel 0 or in your
  /// inbox (10), never an agent's own channel 1–9 (Founder, 2026-11-04). Those
  /// have their chips, rows and the list; this dot is the shared and the
  /// personal mailbox, the ones mini has no other sign for.
  var attentionUnread: Bool {
    currentConversations.contains { conversation in
      (conversation.channel == "0" || conversation.isHumanInbox)
        && (unreadCounts[conversation.id] ?? 0) > 0
    }
  }

  var broadcastMembers: [OverlayChannelDelivery] {
    channels.filter {
      (1...9).contains(Int($0.channel) ?? 0)
        && hudStates[$0.channel]?.provider != nil
        && hudStates[$0.channel]?.providerSessionID != nil
    }
  }

  var broadcastHeader: String {
    let listening = broadcastMembers.filter { $0.broadcastPolicy.receivesWake }.count
    let bound = broadcastMembers.count
    return String(
      localized: "0 · \(sharedChannelName) (\(listening) of \(bound))",
      comment:
        "Channel zero: its display name, then agents woken by broadcasts out of all bound agents")
  }

  /// The roster body. Wide windows dock it as the right-hand column, so the
  /// header carries the agent count, not a close button; `focusRevision` is the
  /// docked name pill's channel for focusing the selected row. The middle-click
  /// chooser's focus scrolls into view. Below the threshold the same body
  /// covers the whole window.
  func monitorBody(maximumHeight: CGFloat, focusRevision: UInt64 = 0) -> some View {
    OverlayTextScaleReader { scale in
      var installed = self
      installed.textScale = scale
      return installed.scaledMonitorBody(
        maximumHeight: maximumHeight, focusRevision: focusRevision)
    }
  }

  /// The folded list (Maciej, 2026-10-19: "zostawia pigułki"): one pill per
  /// row of the list, channel 0 first, under the `sidebar.right` that unfolds
  /// it; the divider unfolds it too. A pill switches the conversation and the
  /// list stays folded.
  func railBody(maximumHeight: CGFloat) -> some View {
    OverlayTextScaleReader { scale in
      var installed = self
      installed.textScale = scale
      return installed.scaledRailBody(maximumHeight: maximumHeight)
    }
  }

  private func scaledRailBody(maximumHeight: CGFloat) -> some View {
    // The unfold button stands in the top band, as the list's fold does; the
    // pills start just below it.
    let drop = onUnfoldList == nil ? 0 : Self.railFoldDrop
    let viewportHeight = max(0, maximumHeight - 8 - drop)
    let rowCount =
      channels.count
      + (currentConversations.contains(where: { $0.channel == "0" }) ? 1 : 0)
      + (currentConversations.contains(where: \.isHumanInbox) ? 1 : 0)
    let gapCount = max(0, rowCount - 1)
    // The unread capsule rises above a pill's top; the column's top inset
    // keeps the first pill's capsule inside the scroll view.
    let badgeRise = OverlayChannelPill.railBadgeRise * textScale
    let rowSpacing =
      gapCount == 0
      ? 0
      : min(
        Self.railPillGap,
        max(
          0,
          (viewportHeight - CGFloat(rowCount) * 24 * textScale - 2 * badgeRise)
            / CGFloat(gapCount)))
    return VStack(spacing: 8) {
      ScrollView(.vertical, showsIndicators: false) {
        VStack(spacing: rowSpacing) {
          if let broadcast = currentConversations.first(where: { $0.channel == "0" }) {
            railPill(broadcast, channel: nil)
          }
          if let inbox = currentConversations.first(where: \.isHumanInbox) {
            railPill(inbox, channel: nil)
          }
          ForEach(channels) { channel in
            railPill(conversation(for: channel), channel: channel)
          }
        }
        .padding(.vertical, badgeRise)
        // The widest pill starts at the body's leading edge; the unread
        // capsule has the trailing inset beside it
        // (`OverlayAgentDrawerLayout.railWidth`).
        .padding(.trailing, OverlayAgentDrawerLayout.railTrailingInset(textScale: textScale))
        .frame(maxWidth: .infinity, alignment: .leading)
        .csAutohidingScrollers(.verticalHidden)
      }
      .csRailOverflowHints(color: palette.mutedText.color)
      .frame(maxHeight: viewportHeight)
    }
    // The pills start where the list's first row starts, lower by `drop`
    // when the unfold button takes the band above them.
    .padding(.top, 8 + drop)
    .frame(maxWidth: .infinity)
    .overlay(alignment: .topTrailing) { railUnfoldButton }
    // The panel pads the rail by the resize band on both sides; the pills'
    // scroll view and the unfold button reach the rail's trailing edge, so
    // the capsule beside the widest pill is not cut at the band.
    .padding(.trailing, -OverlayResizeHit.band)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("overlay-agent-rail-pills")
  }

  /// Status dot and channel number; the open conversation in the agent
  /// accent, unread replies as the row badge's colour. The pill itself is the
  /// shared `OverlayChannelPill`, the one drawing of a channel's digit.
  private func railPill(
    _ conversation: OverlayConversation?, channel: OverlayChannelDelivery?
  ) -> some View {
    let inbox = conversation?.isHumanInbox == true
    let digit = channel?.channel ?? conversation?.channel ?? "0"
    let title =
      inbox
      ? conversation?.name ?? String(localized: "Your Inbox")
      : channel.map { notificationTitle(for: $0) } ?? broadcastHeader
    let canOpen = conversation != nil && onSelectConversation != nil
    let hint =
      canOpen
      ? title + ". "
        + String(localized: "View conversation without changing the microphone")
      : String(
        localized: "No conversation on this channel",
        comment: "Disabled mini-rail channel pill")
    return OverlayChannelPill(
      form: .rail,
      display: railPillDisplay(conversation, channel: channel),
      hint: hint, accessibilityText: title, identifier: "overlay-agent-rail-\(digit)",
      palette: palette, textScale: textScale,
      showsHint: conversation == nil
    ) {
      if let conversation { onSelectConversation?(conversation.id) }
    }
    .modifier(
      OverlayRosterMessageHint(
        conversation: conversation, palette: palette, textScale: textScale,
        isOpen: conversation.map { $0.id == selectedConversationID } ?? false,
        onOpen: { if let conversation { onSelectConversation?(conversation.id) } },
        dot: channel.map { presenceDotKind(for: $0) },
        // The pills stand a resize band in from the rail's divider; the card
        // ends that far further left, beside the divider rather than over
        // it. Over it, the card held the pointer and the press, and the
        // divider could not be dragged from the folded rail (Z3, Monika,
        // 2026-11-07).
        leadingClearance: OverlayResizeHit.band)
    )
    .accessibilityHint(Text(verbatim: hint))
    .modifier(
      inbox
        ? OverlayBroadcastPolicyMenu(members: [], palette: palette, enabled: false)
        : intercomContextMenu(for: digit))
  }

  func railPillDisplay(
    _ conversation: OverlayConversation?, channel: OverlayChannelDelivery?
  ) -> OverlayChannelPill.Display {
    let inbox = conversation?.isHumanInbox == true
    let unreadCount = conversation.flatMap { unreadCounts[$0.id] } ?? 0
    return OverlayChannelPill.Display(
      figure: inbox ? "" : channel?.channel ?? "0", symbol: inbox ? "envelope" : nil,
      dot: inbox ? nil : channel.map { presenceDotKind(for: $0) } ?? .broadcast,
      disconnected: channel.map { hasDeadFollower($0) } ?? false,
      unread: unreadCount > 0, unreadCount: unreadCount,
      selected: conversation != nil && conversation?.id == selectedConversationID,
      enabled: conversation != nil && onSelectConversation != nil)
  }

  /// The collapsed overlay's channel map: another surface of this roster's
  /// projections. Bound digits come from the roster snapshot (`hudStates`),
  /// names from the same rows the list shows, unread marks from the same
  /// counts, the selected chip from the same selection as a rail pill's, and
  /// a chip is clickable only where a rail pill would be. Each agent's hover
  /// card reads the same projections as its row (`channelChipStatus`).
  var channelMapModel: OverlayChannelMapModel {
    let current = onSelectConversation == nil ? [] : currentConversations
    var statuses: [String: OverlayChannelChipStatus] = [:]
    for channel in channels where channel.channel != "0" {
      statuses[channel.channel] = channelChipStatus(for: channel, current: current)
    }
    return OverlayChannelMapModel(
      channels: channels, hudStates: hudStates,
      selectedDigit: currentConversations.first(where: { $0.id == selectedConversationID })?
        .channel,
      selectableDigits: Set(current.map(\.channel)),
      unreadDigits: Set(current.filter { (unreadCounts[$0.id] ?? 0) > 0 }.map(\.channel)),
      statuses: statuses,
      speakingDigits: speakingDigits,
      sharedChannelName: sharedChannelStoredName)
  }

  /// The digits whose agent's reply plays aloud now: one set for the bar's
  /// chip and its hover card, so both show the speaking dot together.
  var speakingDigits: Set<String> {
    Set(currentConversations.filter(\.agentSpeaking).map(\.channel))
  }

  /// An agent chip's hover-card facts, each from the projection its roster
  /// row reads: presence from the snapshot's `followerAlive` and the stall
  /// (`hasStalledFollower`), never from the delivery dot; reception from
  /// the channel 0 policy as the ledger paints it, two states like the
  /// roster's antenna and the context menu; unread from the same
  /// counts as the chip's dot; the provider from the conversation's owner,
  /// else the roster snapshot; speaking from the chip's own `speakingDigits`;
  /// channel 0 by the display name its own chip shows; when a gone agent
  /// was last there from its lease's heartbeat (`lastHeartbeat`).
  func channelChipStatus(
    for channel: OverlayChannelDelivery, current: [OverlayConversation]
  ) -> OverlayChannelChipStatus {
    let ledger = OverlayBroadcastPolicyLedger.shared
    let policy =
      channel.broadcastIdentity.map { ledger.policy(for: $0, polled: channel.broadcastPolicy) }
      ?? channel.broadcastPolicy
    let conversation = current.first { $0.channel == channel.channel }
    var status = OverlayChannelChipStatus(
      followerAlive: hudStates[channel.channel]?.followerAlive,
      stalled: hasStalledFollower(channel), policy: policy,
      unread: conversation.flatMap { unreadCounts[$0.id] } ?? 0,
      provider: conversation?.owner?.provider ?? hudStates[channel.channel]?.provider,
      speaking: speakingDigits.contains(channel.channel), channelZeroName: sharedChannelName)
    // Variant D (Monika, 2026-11-07): each fact from the roster's own
    // projection: the lease's project and last heartbeat, your last message
    // with the receipt line's reading for that message, the agent's last
    // reply with the row's preview.
    status.project = agentProjects[channel.channel]
    status.lastHeartbeat = hudStates[channel.channel]?.lastHeartbeat
    if let conversation {
      if let sent = OverlayConversationView.lastVisibleMessage(
        in: conversation, where: { $0.kind == .user }
      ) {
        let receipt = deliveryReceiptDisplay(for: channel, conversation: conversation)
        let reading = receipt?.messageID == sent.id ? receipt?.text : nil
        status.lastSent = .init(
          at: MessageTimestamp.date(fromISO8601: sent.emittedAt),
          status: reading.flatMap { $0.isEmpty ? nil : $0 })
      }
      if let reply = OverlayConversationView.lastVisibleMessage(
        in: conversation, where: { $0.kind == .reply }
      ) {
        status.lastReply = .init(
          at: MessageTimestamp.date(fromISO8601: reply.emittedAt),
          preview: Self.drawerPreview(message: reply))
      }
    }
    return status
  }

  /// Channel 0's message carousel for the map's `(0)` chip: the same
  /// `OverlayRosterMessageHint` over the same All conversation, with the
  /// same open action, as the Bus window's pinned All row. Nil without that
  /// conversation or a way to open it.
  ///
  /// The chip's card shows whether or not All is the selected conversation.
  /// The roster withholds the card of the selected conversation because that
  /// conversation is on screen beside it; the bar shows no conversation, and
  /// a click on `(0)` selects All, so that rule hid the card for good after
  /// one click (Monika, 2026-11-07, Z2).
  var channelZeroMessageHint: OverlayRosterMessageHint? {
    guard onSelectConversation != nil,
      let broadcast = currentConversations.first(where: { $0.channel == "0" })
    else { return nil }
    // The card names channel 0 by its display name.
    return OverlayRosterMessageHint(
      conversation: broadcast.renamed(sharedChannelName), palette: palette,
      textScale: textScale,
      emptyHint: String(localized: "View conversation without changing the microphone"),
      onOpen: { onSelectConversation?(broadcast.id) })
  }

  /// A map chip's click: the digit's current conversation, through the same
  /// selection path and the same owner match as its rail pill. A digit with
  /// no current conversation selects nothing; capture is never touched.
  func selectChannelConversation(_ digit: String) {
    guard let conversation = currentConversations.first(where: { $0.channel == digit }) else {
      return
    }
    onSelectConversation?(conversation.id)
  }

  /// Write/Forward opens this owner's existing composer even when its
  /// conversation is already selected; it never turns into panel focus.
  func writeToAgent(_ channel: OverlayChannelDelivery) {
    guard let conversation = conversation(for: channel) else { return }
    if let onWriteConversation {
      onWriteConversation(conversation)
    } else {
      onSelectConversation?(conversation.id)
    }
  }

  func showAgentInMonitor(_ channel: OverlayChannelDelivery) {
    onShowAgentInMonitor?(channel.channel)
  }

  func focusAgentPanel(_ channel: OverlayChannelDelivery) {
    guard showsPanelFocusButton(for: channel), !panelFocusUnreachable(channel),
      panelFocusStates[channel.channel]?.isRequesting != true,
      let owner = archiveCandidates[channel.channel]
    else { return }
    onFocusAgentPanel?(owner)
  }

  func archiveAgent(_ channel: OverlayChannelDelivery) {
    guard !isOpen(channel), let owner = archiveCandidates[channel.channel],
      !pendingArchives.contains(owner)
    else { return }
    onArchiveAgent?(owner)
  }

  /// One menu projection for the header, folded rail, list and floating
  /// intercom. Broadcast policy execution remains in its existing modifier.
  func agentPillMenu(
    for digit: String, showsInlineError: Bool = true, showsButton: Bool = false,
    secondaryActionsOnly: Bool = false, carriesRowMarks: Bool = false
  ) -> OverlayBroadcastPolicyMenu {
    guard let channel = channels.first(where: { $0.channel == digit }), digit != "0",
      let actions = agentPillMenuActions(for: digit, showsFocusState: true)
    else {
      return OverlayBroadcastPolicyMenu(members: [], palette: palette, enabled: false)
    }
    return OverlayBroadcastPolicyMenu(
      members: [channel], palette: palette, enabled: !unavailable,
      agentActions: actions, showsInlineError: showsInlineError, showsButton: showsButton,
      secondaryActionsOnly: secondaryActionsOnly, carriesRowMarks: carriesRowMarks,
      focusState: showsButton ? panelFocusStates[digit] : nil)
  }

  /// More keeps a compact secondary menu beside the inline audio controls.
  /// The roster label's context menu retains the full guarded action set.
  func cardAgentMenu(
    for digit: String, showsButton: Bool = false, carriesRowMarks: Bool = false
  ) -> OverlayBroadcastPolicyMenu {
    agentPillMenu(
      for: digit, showsInlineError: false, showsButton: showsButton, secondaryActionsOnly: true,
      carriesRowMarks: carriesRowMarks)
  }

  /// Both the card controls and the action menu use the same command guards.
  func agentMicrophoneEnabled(for channel: OverlayChannelDelivery) -> Bool {
    !unavailable && onToggleChannel != nil
      && !pendingToggleChannels.contains(channel.channel)
      && Self.toggleDigit(for: channel.channel) != nil
      && (isOpen(channel) || !hasDeadFollower(channel))
  }

  func agentPlaybackEnabled(for channel: OverlayChannelDelivery) -> Bool {
    onTogglePlayback != nil && mutedChannels[channel.channel] != nil
      && !pendingMuteChannels.contains(channel.channel)
  }

  /// The commands behind one agent's pill menu, with their real availability.
  /// The Intercom draws its focus button from the same `focus` action, so a
  /// fiszka and the menu never disagree on where the agent can be reached.
  func agentPillMenuActions(
    for digit: String, showsFocusState: Bool = false
  ) -> OverlayAgentPillMenuActions? {
    guard let channel = channels.first(where: { $0.channel == digit }), digit != "0" else {
      return nil
    }
    let microphoneEnabled = agentMicrophoneEnabled(for: channel)
    let playbackEnabled = agentPlaybackEnabled(for: channel)
    let muted = mutedChannels[digit]
    let focusState = panelFocusStates[digit]
    let owner = archiveCandidates[digit]
    return OverlayAgentPillMenuActions(
      write: OverlayAgentPillMenuAction(
        title: String(localized: "Write / Forward…"), symbol: "square.and.pencil",
        identifier: "overlay-agent-menu-write-\(digit)",
        enabled: conversation(for: channel) != nil && onSelectConversation != nil,
        perform: { writeToAgent(channel) }),
      microphone: onToggleChannel == nil
        ? nil
        : OverlayAgentPillMenuAction(
          title: isOpen(channel)
            ? String(localized: "Stop speaking to agent")
            : String(localized: "Speak to agent"),
          symbol: OverlayAgentAudioControls.liveSpeechSymbol,
          identifier: "overlay-agent-menu-microphone-\(digit)", enabled: microphoneEnabled,
          perform: { if microphoneEnabled { toggle(channel) } }),
      playback: onTogglePlayback == nil
        ? nil
        : OverlayAgentPillMenuAction(
          title: muted == nil
            ? String(localized: "Playback status unavailable")
            : muted == true
              ? String(localized: "Unmute agent replies")
              : String(localized: "Mute agent replies"),
          symbol: muted == true ? "speaker.slash" : "speaker.wave.2",
          identifier: "overlay-agent-menu-playback-\(digit)",
          enabled: playbackEnabled,
          perform: { if playbackEnabled { onTogglePlayback?(digit) } }),
      showInAgents: onShowAgentInMonitor == nil
        ? nil
        : OverlayAgentPillMenuAction(
          title: String(localized: "Show in Agents"), symbol: "person.2",
          identifier: "overlay-agent-menu-show-\(digit)", enabled: true,
          perform: { showAgentInMonitor(channel) }),
      focus: !showsPanelFocusButton(for: channel)
        ? nil
        : OverlayAgentPillMenuAction(
          title: showsFocusState
            ? (focusState?.statusText ?? panelFocusHelp(for: channel, state: nil))
            : (panelFocusTarget(for: channel)?.help ?? panelFocusHelp(for: channel, state: nil)),
          symbol: panelFocusSymbol(
            showsFocusState ? focusState : nil, target: panelFocusTarget(for: channel)),
          identifier: "overlay-agent-menu-focus-\(digit)",
          enabled: !panelFocusUnreachable(channel) && focusState?.isRequesting != true,
          perform: { focusAgentPanel(channel) }),
      archive: owner == nil || onArchiveAgent == nil
        ? nil
        : OverlayAgentPillMenuAction(
          title: hasDeadFollower(channel)
            ? String(localized: "Remove from list and move to archive")
            : String(localized: "Disconnect and archive agent"),
          symbol: "archivebox",
          identifier: "overlay-agent-menu-archive-\(digit)",
          enabled: !isOpen(channel) && owner.map { !pendingArchives.contains($0) } == true,
          perform: { archiveAgent(channel) }),
      sync: syncMenuAction(for: channel, digit: digit))
  }

  /// The row chain's toggle as a menu entry, for rows too narrow to show it.
  private func syncMenuAction(
    for channel: OverlayChannelDelivery, digit: String
  ) -> OverlayAgentPillMenuAction? {
    guard let conversation = conversation(for: channel), let onToggleDraftSync else { return nil }
    let linked = syncedConversationIDs.contains(conversation.id)
    let occupied = syncOccupiedElsewhere.contains(conversation.id)
    return OverlayAgentPillMenuAction(
      title: syncControlTitle(linked: linked, occupied: occupied),
      symbol: "link", identifier: "overlay-agent-menu-sync-\(digit)",
      enabled: syncLockReason == nil,
      perform: { onToggleDraftSync(conversation.id) })
  }

  /// The chain, the row menu and the send chevron name the same fact.
  private func syncControlTitle(linked: Bool, occupied: Bool) -> String {
    if let syncLockReason { return syncLockReason }
    if linked { return String(localized: "Stop syncing") }
    if occupied {
      return String(localized: "Already in another sync. Choosing them joins the two syncs.")
    }
    return String(localized: "Sync draft")
  }

  /// Context menu for an Intercom fiszka row, detached window or rail pill:
  /// channel 0 exposes the broadcast policy and transcript export menu;
  /// channels 1–9 expose the per-agent pill menu.
  func intercomContextMenu(
    for digit: String, showsInlineError: Bool = true
  ) -> OverlayBroadcastPolicyMenu {
    if digit == "0" {
      return OverlayBroadcastPolicyMenu(
        members: broadcastMembers, palette: palette, enabled: !unavailable,
        showsInlineError: showsInlineError, isBroadcast: true)
    }
    return agentPillMenu(for: digit, showsInlineError: showsInlineError)
  }

  /// The gap the Bus window's list column leaves under the window header
  /// (`DictationOverlayView.agentDrawerColumn`), above this body.
  static let listColumnTopGap: CGFloat = 8
  /// The empty band between the window header and the list's first row: the
  /// column's gap, the roster's 8 pt inset and the scroll content's 8 pt
  /// margin. None of them grows with the text, so neither does the band.
  static let listTopBand: CGFloat = listColumnTopGap + 8 + 8
  /// The fold button's square in that band, whatever the text scale: a
  /// 22 pt square at 1.5 or 2 would be taller than the band.
  static let listFoldSide: CGFloat = 22
  /// From the body's trailing edge to the rows' content: the roster's 4 pt
  /// inset and a row's 5 pt padding, where the clocks and the "…" end.
  static let listFoldTrailingInset: CGFloat = 4 + 5

  /// The list's fold in the pane's top corner (Monika, 2026-11-07, from her
  /// screenshot: the empty band above the rows), centred in the band and
  /// flush with the rows' trailing content. It does not scroll and takes no
  /// room from the rows, so no row moves ("to spychanie nie jest
  /// akceptowalne"). It straddles this body's top: the band begins in the
  /// column's gap above it.
  private func listFoldButton(_ action: @escaping () -> Void) -> some View {
    OverlaySidebarToggleButton(
      symbol: "sidebar.right", title: String(localized: "Hide agents list"),
      identifier: "overlay-agent-sidebar-fold", palette: palette, textScale: textScale,
      side: Self.listFoldSide, action: action
    )
    .padding(.trailing, Self.listFoldTrailingInset)
    .offset(y: (Self.listTopBand - Self.listFoldSide) / 2 - Self.listColumnTopGap)
  }

  /// The gap between the folded rail's pills at text scale 1: 24 pt pills on
  /// a 34 pt pitch (Monika, 2026-11-07, from her mock: "a little looser", it
  /// was 6 pt, a 30 pt pitch). A short window narrows it, as before.
  static let railPillGap: CGFloat = 10

  /// How far the folded rail's pills sit lower than they would without the
  /// unfold button, at every text scale. At scale 1 the first pill's frame
  /// begins 1 pt under the button's (the glyph's ink ends 6 pt above it); the
  /// unread capsule's rise, which grows with the text, adds to that.
  static let railFoldDrop: CGFloat = 6

  /// The rail's unfold in the same top band as the list's fold (Monika,
  /// 2026-11-07, on the render of the folded rail and again on her mock): the
  /// same 22 pt `sidebar.right` at the same height, in the top-right corner,
  /// its trailing edge on the widest pill's (`railTrailingInset` from the
  /// rail's edge).
  @ViewBuilder
  private var railUnfoldButton: some View {
    if let onUnfoldList {
      OverlaySidebarToggleButton(
        symbol: "sidebar.right", title: String(localized: "Show agents list"),
        identifier: "overlay-agent-rail-unfold", palette: palette, textScale: textScale,
        side: Self.listFoldSide, action: onUnfoldList
      )
      .padding(.trailing, OverlayAgentDrawerLayout.railTrailingInset(textScale: textScale))
      .offset(y: (Self.listTopBand - Self.listFoldSide) / 2 - Self.listColumnTopGap)
    }
  }

  private func scaledMonitorBody(maximumHeight: CGFloat, focusRevision: UInt64) -> some View {
    OverlayAgentMonitorBody(
      maximumHeight: maximumHeight, palette: palette,
      focusRevision: focusRevision, focusedRowID: selectedConversationID,
      // Mailbox focus never scrolls the agents behind the stationary glass.
      scrollTargetID: gestureFocusID.flatMap { id in
        currentConversations.contains(where: {
          $0.id == id && ($0.channel == "0" || $0.isHumanInbox)
        }) ? nil : id
      },
      showsHeader: false
    ) {
      EmptyView()
    } pinned: { rowFocus in
      if onSelectConversation != nil {
        let broadcast = currentConversations.first(where: { $0.channel == "0" })
        let inbox = currentConversations.first(where: \.isHumanInbox)
        OverlayPinnedMailboxes(
          broadcast: broadcast.map {
            pinnedMailboxRow($0, title: broadcastHeader, symbol: nil, rowFocus: rowFocus)
          },
          inbox: inbox.map {
            pinnedMailboxRow($0, title: $0.displayTitle, symbol: "envelope", rowFocus: rowFocus)
          },
          controls: broadcast.map { broadcast in
            OverlayAgentAudioControls(
              open: hudStates["0"]?.open == true, muted: mutedChannels["0"],
              microphoneEnabled: !unavailable && hudStates["0"] != nil
                && onToggleChannel != nil && !pendingToggleChannels.contains("0"),
              playbackEnabled: onTogglePlayback != nil && !pendingMuteChannels.contains("0"),
              palette: palette, onMicrophone: { onToggleChannel?(0) },
              onPlayback: { onTogglePlayback?("0") }, broadcast: true,
              speaking: broadcast.replySpeaking,
              chrome: true, diameter: OverlayAgentAudioControls.rosterDiameter)
          },
          broadcastPolicy: OverlayBroadcastPolicyMenu(
            members: broadcastMembers, palette: palette, enabled: !unavailable,
            isBroadcast: true),
          palette: palette)
      }
    } content: { rowFocus in
      detailsContent(rowFocus: rowFocus)
        .font(.system(size: 13 * textScale, weight: .medium))
        .foregroundStyle(palette.primaryText.color)
    }
    .font(.system(size: 13 * textScale))
    .accessibilityIdentifier("overlay-agent-monitor")
    .overlay(alignment: .topTrailing) {
      if let onFoldList { listFoldButton(onFoldList) }
    }
  }

  private func pinnedMailboxRow(
    _ conversation: OverlayConversation, title: String, symbol: String?,
    rowFocus: FocusState<String?>.Binding
  ) -> OverlayPinnedMailboxRow {
    OverlayPinnedMailboxRow(
      conversation: conversation, title: title, symbol: symbol,
      unread: unreadCounts[conversation.id] ?? 0,
      selected: selectedConversationID == conversation.id,
      gestureFocused: gestureFocusID == conversation.id,
      palette: palette, textScale: textScale, rowFocus: rowFocus,
      onOpen: { onSelectConversation?(conversation.id) }, onGestureHover: onGestureHover)
  }

  var currentConversations: [OverlayConversation] {
    let memo = currentConversationsMemo
    // Unchanged inputs share storage with the memo's copies, so these
    // comparisons are identity checks, not element walks.
    if let value = memo.value, memo.conversations == conversations,
      memo.archivedOwners == archivedOwners, memo.hudStates == hudStates
    {
      return value
    }
    let value = Self.currentConversations(
      conversations: conversations, archivedOwners: archivedOwners, hudStates: hudStates)
    memo.conversations = conversations
    memo.archivedOwners = archivedOwners
    memo.hudStates = hudStates
    memo.value = value
    return value
  }

  /// Static so the overlay state's middle-click chooser walks the same rows.
  static func currentConversations(
    conversations: [OverlayConversation], archivedOwners: Set<OverlayConversationOwner>,
    hudStates: [String: OverlayChannelHudProjection]
  ) -> [OverlayConversation] {
    // Count matching sessions once, including archived leases: archiving one
    // of two leases must never make the other look like the unique live owner.
    var matchingCounts: [String: Int] = [:]
    for conversation in conversations {
      guard let owner = conversation.owner, let hud = hudStates[conversation.channel],
        hud.provider == owner.provider, hud.providerSessionID == owner.providerSessionID
      else { continue }
      matchingCounts[conversation.channel, default: 0] += 1
    }
    var archivedIDs: [String: Set<String>] = [:]
    for owner in archivedOwners { archivedIDs[owner.channel, default: []].insert(owner.id) }
    return conversations.filter { conversation in
      if conversation.channel == "0" || conversation.isHumanInbox { return true }
      guard let owner = conversation.owner,
        archivedIDs[owner.channel]?.contains(owner.id) != true,
        let hud = hudStates[conversation.channel],
        hud.provider == owner.provider, hud.providerSessionID == owner.providerSessionID
      else { return false }
      return matchingCounts[conversation.channel] == 1
    }
  }

  var rawSavedConversations: [OverlayConversation] {
    let current = Set(currentConversations.map(\.id))
    return conversations.filter { !current.contains($0.id) }
  }

  var savedConversations: [OverlayConversation] {
    activeSearchModel.filterAndSort(rawSavedConversations) { [self] conversation in
      self.lastActivityDate(in: conversation)
    }
  }

  func conversation(for channel: OverlayChannelDelivery) -> OverlayConversation? {
    currentConversations.first { $0.channel == channel.channel }
  }

  /// Where this row's focus button lands: the Frame pane when one is known
  /// and `vc-frame` can reach it, otherwise the agent's terminal tab,
  /// otherwise a Codex agent's thread in the Codex app.
  func panelFocusTarget(for channel: OverlayChannelDelivery) -> OverlayAgentPanelFocusTarget? {
    OverlayAgentPanelFocusTarget.resolve(
      hudStates[channel.channel], frameFocusAvailable: panelFocusAvailable)
  }

  /// The row's only known destination is a Codex Cloud thread.
  func hasCodexCloudThread(_ channel: OverlayChannelDelivery) -> Bool {
    OverlayAgentPanelFocusTarget.isCodexCloudThread(
      hudStates[channel.channel], frameFocusAvailable: panelFocusAvailable)
  }

  /// Frame and terminal destinations need a live follower; a Codex thread
  /// does not, and a Codex Cloud thread shows its button greyed.
  func showsPanelFocusButton(for channel: OverlayChannelDelivery) -> Bool {
    guard archiveCandidates[channel.channel] != nil, onFocusAgentPanel != nil else {
      return false
    }
    if hasCodexCloudThread(channel) { return true }
    guard let target = panelFocusTarget(for: channel) else { return false }
    return !target.needsLiveFollower || hudStates[channel.channel]?.followerAlive == true
  }

  /// The focus button is rendered but cannot act: a disconnected follower
  /// for Frame or a terminal, no destination at all, or a Codex Cloud thread.
  /// A local Codex thread opens with the follower disconnected.
  func panelFocusUnreachable(_ channel: OverlayChannelDelivery) -> Bool {
    if hasCodexCloudThread(channel) { return true }
    if panelFocusTarget(for: channel)?.needsLiveFollower == false { return false }
    return hasDeadFollower(channel) || hasNoTerminalTarget(channel)
  }

  func viewConversation(_ channel: OverlayChannelDelivery) {
    guard let conversation = conversation(for: channel) else { return }
    if selectedConversationID == conversation.id,
      showsPanelFocusButton(for: channel),
      let owner = archiveCandidates[channel.channel],
      !panelFocusUnreachable(channel),
      let onFocusAgentPanel
    {
      onFocusAgentPanel(owner)
      return
    }
    onSelectConversation?(conversation.id)
  }

  private func rowGlassContainer<Content: View>(_ content: Content) -> some View {
    overlayGlassGroup(content)
  }

  func channelRow(
    _ channel: OverlayChannelDelivery, rowFocus: FocusState<String?>.Binding? = nil
  ) -> some View {
    let conversation = conversation(for: channel)
    let receiptText =
      deliveryReceiptDisplay(for: channel, conversation: conversation)?.text
      ?? (conversation == nil && !channel.broadcastSkipped
        ? deliveryReceiptText(for: channel, conversation: nil) : nil)
    let descriptor = agentDescriptor(for: channel)
    let status = statusHelp(for: channel)
    // Keep the full descriptor in the tooltip as well as the visible row.
    var tooltipParts: [String] = []
    if let descriptor, !descriptor.isEmpty { tooltipParts.append(descriptor) }
    if let receiptText { tooltipParts.append(receiptText) }
    tooltipParts.append(status)
    if let conversation, let count = unreadCounts[conversation.id], count > 0 {
      tooltipParts.append(String(localized: "\(count) unread replies"))
    }
    tooltipParts.append(channel.broadcastPolicy.statusHelp)
    let tooltip = tooltipParts.joined(separator: ". ")
    let identityHint =
      conversation == nil
      ? String(localized: "No messages yet")
      : String(localized: "View conversation without changing the microphone")
    return rowGlassContainer(
      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .top, spacing: 4) {
          Group {
            if let conversation, onSelectConversation != nil {
              Button {
                viewConversation(channel)
              } label: {
                rosterRowLabel(
                  title: conversation.name, statusChannel: channel, conversation: conversation,
                  dot: presenceDotKind(for: channel), headerOnly: true)
              }
              .buttonStyle(.plain)
              .modifier(OptionalRowFocus(binding: rowFocus, id: conversation.id))
            } else if showsPanelFocusButton(for: channel),
              let owner = archiveCandidates[channel.channel],
              !panelFocusUnreachable(channel), let onFocusAgentPanel
            {
              Button {
                onFocusAgentPanel(owner)
              } label: {
                rosterRowLabel(
                  title: channel.agent, statusChannel: channel, conversation: conversation,
                  dot: presenceDotKind(for: channel), headerOnly: true)
              }
              .buttonStyle(.plain)
            } else {
              rosterRowLabel(
                title: channel.agent, statusChannel: channel, conversation: conversation,
                dot: presenceDotKind(for: channel), headerOnly: true)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .foregroundStyle(palette.primaryText.color)
          .accessibilityLabel(Text(verbatim: notificationTitle(for: channel)))
          .accessibilityValue(Text(verbatim: tooltip))
          .accessibilityHint(Text(verbatim: identityHint))
          .accessibilityIdentifier(
            "overlay-view-conversation-\(conversation?.id ?? channel.channel)"
          )
          // The hover card carries the whole last message and its carousel;
          // the inline preview is two lines of it (Maciej, 2026-11-06:
          // "hover cards są spoko, tylko NIE poza oknem").
          .modifier(
            OverlayRosterMessageHint(
              conversation: conversation, palette: palette, textScale: textScale,
              isOpen: conversation.map { $0.id == selectedConversationID } ?? false,
              onOpen: { viewConversation(channel) }, dot: presenceDotKind(for: channel)))
          // The agent's "…" sits beside the clock, outside the row's button,
          // so the name gets the line and the pair the right.
          EmptyView().modifier(
            cardAgentMenu(for: channel.channel, showsButton: true, carriesRowMarks: true)
          )
          .fixedSize()
        }
        .modifier(OverlayDisconnectedRowDim(disconnected: hasDeadFollower(channel)))
        // Identity owns the full first line. Under it, the preview spans the
        // full row width while the floating glass audio pills stand in the
        // top-trailing corner over the preview; below the preview sits the
        // delivery state of the last sent message in the bubble's own words
        // (Maciej, 2026-10-30: "mini statusy pod podglądem wiadomości").
        ZStack(alignment: .topTrailing) {
          VStack(alignment: .leading, spacing: 2) {
            Group {
              if let conversation, onSelectConversation != nil {
                Button {
                  viewConversation(channel)
                } label: {
                  rosterRowLabel(
                    title: conversation.name, statusChannel: channel, conversation: conversation,
                    dot: presenceDotKind(for: channel), contentOnly: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: identityHint))
                .modifier(
                  OverlayRosterMessageHint(
                    conversation: conversation, palette: palette, textScale: textScale,
                    isOpen: conversation.id == selectedConversationID,
                    onOpen: { viewConversation(channel) }, dot: presenceDotKind(for: channel)))
              } else {
                rosterRowLabel(
                  title: channel.agent, statusChannel: channel, conversation: conversation,
                  dot: presenceDotKind(for: channel), contentOnly: true)
              }
            }
            rosterRowState(channel, receiptText: receiptText)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .modifier(OverlayDisconnectedRowDim(disconnected: hasDeadFollower(channel)))
          compactAgentActions(for: channel)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    )
    .modifier(agentPillMenu(for: channel.channel, showsInlineError: false))
    .padding(.vertical, 3)
    .padding(.horizontal, 5)
    .modifier(
      OverlayRosterRowSelection(
        palette: palette,
        selected: conversation != nil && selectedConversationID == conversation?.id)
    )
    .modifier(
      OverlayRowHoverHighlight(
        palette: palette, cornerRadius: CSRadius.chip,
        enabled: (conversation != nil && onSelectConversation != nil)
          || (showsPanelFocusButton(for: channel) && !panelFocusUnreachable(channel))
      )
    )
    .modifier(
      OverlayGestureFocusRing(
        focused: conversation != nil && conversation?.id == gestureFocusID,
        shape: RoundedRectangle(cornerRadius: CSRadius.chip), palette: palette,
        targetID: conversation?.id, onHover: onGestureHover)
    )
    .id(conversation?.id ?? "overlay-channel-\(channel.channel)")
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("overlay-agent-row-\(channel.channel)")
  }

  /// Compose display values here; the visual shell never reads state or
  /// executes commands. The header and content are separate so its buttons
  /// remain siblings of the conversation navigation button.
  @ViewBuilder
  private func rosterRowLabel(
    title: String, statusChannel: OverlayChannelDelivery?,
    conversation: OverlayConversation?, dot: OverlayAgentDotKind?, symbol: String? = nil,
    includePreview: Bool = true, titleAccessory: AnyView? = nil,
    headerOnly: Bool = false, contentOnly: Bool = false
  ) -> some View {
    let label = { (marks: AnyView?, showsAccessories: Bool) in
      rosterRowLabelBody(
        title: title, statusChannel: statusChannel, conversation: conversation, dot: dot,
        symbol: symbol, includePreview: includePreview, titleAccessory: titleAccessory,
        headerOnly: headerOnly, contentOnly: contentOnly, trailingMarks: marks,
        showsAccessories: showsAccessories)
    }
    // Name wins (2026-11-01): the chain and panel jump show beside the
    // receipt only when the header fits with the whole name; otherwise they
    // live in the row's "…" alone. When the column is narrower still,
    // passive reception marks and the inline receipt yield before the name.
    if headerOnly {
      let marks = rowMarks(for: statusChannel, conversation: conversation)
      ViewThatFits(in: .horizontal) {
        if let marks {
          label(marks, true)
        }
        label(nil, true)
        label(nil, false)
      }
    } else {
      label(nil, true)
    }
  }

  private func rosterRowLabelBody(
    title: String, statusChannel: OverlayChannelDelivery?,
    conversation: OverlayConversation?, dot: OverlayAgentDotKind?, symbol: String?,
    includePreview: Bool, titleAccessory: AnyView?,
    headerOnly: Bool, contentOnly: Bool, trailingMarks: AnyView?,
    showsAccessories: Bool = true
  ) -> some View {
    let last = conversation.flatMap { OverlayConversationView.lastVisibleMessage(in: $0) }
    return OverlayAgentRosterLabel(
      title: title, channel: statusChannel?.channel, conversationID: conversation?.id,
      descriptor: statusChannel.flatMap { agentDescriptor(for: $0) },
      preview: includePreview ? last.map { Self.drawerPreview(message: $0) } : nil,
      timestamp: last.flatMap { MessageTimestamp.date(fromISO8601: $0.emittedAt) },
      unreadCount: conversation.flatMap { unreadCounts[$0.id] } ?? 0,
      dot: dot, symbol: symbol,
      // Beside the presence dot VoiceOver hears the same presence facts as the
      // chip's hover card; the delivery stage stays with the message.
      statusLabel: statusChannel.map {
        OverlayChannelChipHoverCard.spokenStatus(
          channelChipStatus(for: $0, current: currentConversations)
        ).joined(separator: ". ")
      } ?? "",
      statusDetail: statusChannel.map { detail(for: $0) } ?? "",
      titleAccessory: showsAccessories
        ? (titleAccessory
          ?? statusChannel.map {
            AnyView(compactReceptionIndicators(for: $0))
          }) : nil, palette: palette,
      textScale: textScale, headerOnly: headerOnly, contentOnly: contentOnly,
      receipt: showsAccessories
        ? statusChannel.flatMap {
          deliveryReceiptDisplay(for: $0, conversation: conversation)
        } : nil,
      trailingMarks: trailingMarks
    )
  }

  /// After the receipt: the sync chain, a toggle as on the fiszki, and the
  /// one-press jump to the agent's panel, both out of the "…" menu
  /// (Maciej, 2026-10-30 14:08 and 14:12). Nothing on the All row.
  /// Drawn beside the receipt only when the whole name fits; the row's "…"
  /// always carries both.
  func rowMarks(for channel: OverlayChannelDelivery?, conversation: OverlayConversation?)
    -> AnyView?
  {
    guard let channel, channel.channel != "0" else { return nil }
    let showsChain = conversation != nil && onToggleDraftSync != nil
    let showsFocus = showsPanelFocusButton(for: channel)
    guard showsChain || showsFocus else { return nil }
    let linked = conversation.map { syncedConversationIDs.contains($0.id) } ?? false
    let occupied = conversation.map { syncOccupiedElsewhere.contains($0.id) } ?? false
    let syncTitle = syncControlTitle(linked: linked, occupied: occupied)
    let focusState = panelFocusStates[channel.channel]
    let focusHelp = panelFocusHelp(for: channel, state: focusState)
    let unreachable = panelFocusUnreachable(channel)
    return AnyView(
      HStack(spacing: 4) {
        if showsChain, let conversation {
          Button {
            onToggleDraftSync?(conversation.id)
          } label: {
            OverlayRosterSyncMark(linked: linked, palette: palette, textScale: textScale)
          }
          .buttonStyle(.plain)
          .overlayFastHint(syncTitle, palette: palette)
          .accessibilityLabel(Text(verbatim: syncTitle))
          .accessibilityIdentifier("overlay-agent-sync-\(channel.channel)")
        }
        if showsFocus {
          Button {
            focusAgentPanel(channel)
          } label: {
            Image(
              systemName: panelFocusSymbol(focusState, target: panelFocusTarget(for: channel))
            )
            .font(.system(size: 11 * textScale, weight: .medium))
            .frame(width: 16 * textScale, height: 16 * textScale)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .foregroundStyle(palette.mutedText.color.opacity(unreachable ? 0.5 : 1))
          .disabled(unreachable || focusState?.isRequesting == true)
          .overlayFastHint(focusHelp, palette: palette)
          .accessibilityLabel(Text(verbatim: focusHelp))
          .accessibilityIdentifier("overlay-agent-focus-\(channel.channel)")
        }
      }
      .background { OverlayMenuCursorRegion() }
    )
  }

  /// `chrome: false` for a pair that sits on a glass card (the conversation
  /// header); roster rows on the plain canvas keep circles in the composer's glass.
  /// `panel: true` adds the header's third control, the jump to the agent's
  /// panel in the same shape as the pair (Maciej, 2026-10-30 14:08); roster
  /// rows carry that button beside the receipt instead.
  func compactAgentActions(
    for channel: OverlayChannelDelivery, chrome: Bool = true, panel: Bool = false
  ) -> some View {
    HStack(spacing: 6) {
      OverlayAgentAudioControls(
        open: isOpen(channel), muted: mutedChannels[channel.channel],
        microphoneEnabled: agentMicrophoneEnabled(for: channel),
        playbackEnabled: agentPlaybackEnabled(for: channel),
        palette: palette, onMicrophone: { toggle(channel) },
        onPlayback: { onTogglePlayback?(channel.channel) },
        speaking: conversation(for: channel)?.replySpeaking == true,
        chrome: chrome, diameter: chrome ? OverlayAgentAudioControls.rosterDiameter : nil,
        panel: panel ? panelControl(for: channel) : nil,
        connected: !hasDeadFollower(channel)
      )
      .accessibilityIdentifier("overlay-channel-toggle-\(channel.channel)")
      // Roster rows carry "…" beside the clock; the conversation label keeps it here.
      if !chrome {
        EmptyView().modifier(
          cardAgentMenu(for: channel.channel, showsButton: true))
      }
    }
    .fixedSize()
    .accessibilityIdentifier("overlay-agent-row-controls-\(channel.channel)")
  }

  /// The header's one-press jump to the agent's panel, with the row's real
  /// reachability and its spinner, success and failure glyphs.
  func panelControl(for channel: OverlayChannelDelivery) -> OverlayAgentPanelControl? {
    guard showsPanelFocusButton(for: channel) else { return nil }
    let focusState = panelFocusStates[channel.channel]
    return OverlayAgentPanelControl(
      symbol: panelFocusSymbol(focusState, target: panelFocusTarget(for: channel)),
      hint: panelFocusHelp(for: channel, state: focusState),
      enabled: !panelFocusUnreachable(channel) && focusState?.isRequesting != true,
      action: { focusAgentPanel(channel) })
  }

  func compactReceptionIndicators(for channel: OverlayChannelDelivery) -> some View {
    HStack(spacing: 4) {
      if channel.broadcastPolicy.moon {
        Image(systemName: "moon.fill")
          .foregroundStyle(palette.primaryText.color)
          .help(Text("Do not disturb"))
          .accessibilityLabel(Text("Do not disturb"))
      }
      if !channel.broadcastPolicy.member {
        Image(systemName: "antenna.radiowaves.left.and.right.slash")
          .foregroundStyle(palette.mutedText.color)
          .help(Text("Off channel 0"))
          .accessibilityLabel(Text("Off channel 0"))
      }
    }
    .font(.system(size: 11 * textScale))
  }

  func deliveryReceiptDisplay(
    for channel: OverlayChannelDelivery, conversation: OverlayConversation?
  ) -> OverlayRosterReceipt? {
    guard !unavailable else { return nil }
    if let conversation, let owner = conversation.owner {
      for message in conversation.messages.reversed()
      where message.kind == .user && message.showsDeliveryReceipts
        && !OverlayConversationView.isSkippedBroadcast(message, for: owner)
      {
        guard
          let recipient = message.recipients.first(where: {
            $0.owner.provider == owner.provider
              && $0.owner.providerSessionID == owner.providerSessionID
              && $0.owner.leaseID == owner.leaseID
          })
        else { continue }
        guard message.withdrawn != true else { return nil }
        func display(_ symbol: String, _ text: String, isRead: Bool = false)
          -> OverlayRosterReceipt
        {
          let detail: String
          if let date = MessageTimestamp.date(fromISO8601: message.emittedAt) {
            let timestamp = date.formatted(date: .abbreviated, time: .shortened)
            detail = String(localized: "Last sent message at \(timestamp): \(text)")
          } else {
            detail = String(localized: "Last sent message: \(text)")
          }
          return OverlayRosterReceipt(
            symbol: symbol, text: text, helpText: detail, isRead: isRead, messageID: message.id)
        }
        if message.holdSecondsRemaining != nil {
          // The hold is yours, not the recipient's: the row says "Held" under
          // the preview and wears no mark beside the name until a receipt
          // exists (Founder, 2026-11-04: the pause glyph that appeared after
          // sending and turned into checkmarks read as an intruder).
          return display("", String(localized: "Held"))
        }
        if recipient.acknowledged {
          return display("double-check", String(localized: "Read"), isRead: true)
        }
        if let deliveryID = recipient.deliveryID,
          let state = message.receipt?.deliveries.first(where: { $0.deliveryID == deliveryID })?
            .state
        {
          switch state {
          case .read: return display("double-check", String(localized: "Read"), isRead: true)
          case .delivered: return display("double-check", String(localized: "Delivered"))
          case .skipped: continue
          case .noReceipt: return display("circle.dotted", OverlayConversationView.noReceiptText)
          }
        }
        // The bubble's words for the frozen recipient, one glyph each: an
        // accepted copy is one check, a queued or merely addressed one waits.
        let text = OverlayConversationView.receiptStatusText(for: recipient)
        if recipient.broadcastSkipped == true { continue }
        if recipient.accepted { return display("checkmark", text) }
        return display("clock", text)
      }
    }
    return nil
  }

  private func rosterRowState(
    _ channel: OverlayChannelDelivery, receiptText: String?
  ) -> some View {
    HStack(spacing: 5) {
      if panelFocusStates[channel.channel]?.isRequesting == true {
        ProgressView()
          .controlSize(.mini)
          .accessibilityIdentifier("overlay-agent-focus-spinner-\(channel.channel)")
      }
      Text(verbatim: rowStateText(for: channel, receiptText: receiptText))
        .font(.system(size: 11 * textScale, weight: .medium))
        .foregroundStyle(rowStateColor(for: channel))
        .lineLimit(1)
        .truncationMode(.tail)
        .accessibilityIdentifier("overlay-agent-state-\(channel.channel)")
    }
  }

  /// The receipt of the newest delivery, then the reader's state when there is
  /// no receipt or the reader is gone or stalled: one line, never two.
  ///
  /// A failed Frame focus never takes this line: Maciej, 2026-10-19, "czemu te
  /// errors nie mogą się chować do ładnych mini glifków statusu, tylko straszą
  /// do końca". The failure lives on the focus button's glyph and its help.
  func rowStateText(for channel: OverlayChannelDelivery, receiptText: String?) -> String {
    if let focusState = panelFocusStates[channel.channel], !focusState.isFailed {
      return focusState.statusText
    }
    guard let receiptText else { return shortStatus(for: channel) }
    guard hasDeadFollower(channel) || hasStalledFollower(channel) else { return receiptText }
    return receiptText + " · " + shortStatus(for: channel)
  }

  private func rowStateColor(for channel: OverlayChannelDelivery) -> Color {
    guard let focusState = panelFocusStates[channel.channel] else {
      return palette.roster.secondaryText.color
    }
    // Every row state reads in the text ink (round 5 decision (a),
    // 2026-11-07); the request's spinner beside it says it is pending.
    switch focusState.phase {
    case .requesting, .activating: return palette.roster.secondaryText.color
    case .succeeded: return palette.roster.secondaryText.color
    case .failed: return palette.roster.secondaryText.color
    }
  }

  /// The live follower named neither a vc-frame pane nor a terminal tab, so a
  /// focus request has nowhere to land: the control rests greyed instead of
  /// failing on click (Maciej, 2026-10-19: "przycisków kierowania do frame
  /// brak gdy frame session nie wykryty u agenta - wyszarzony"). No claim at
  /// all is not a refusal.
  func hasNoTerminalTarget(_ channel: OverlayChannelDelivery) -> Bool {
    guard let hud = hudStates[channel.channel] else { return false }
    return hud.frameDetected != true && hud.terminalDetected != true
      && (hud.frameDetected == false || hud.terminalDetected == false)
  }

  func panelFocusSymbol(
    _ state: OverlayAgentPanelFocusState?, target: OverlayAgentPanelFocusTarget? = nil
  ) -> String {
    if state?.isSucceeded == true { return "checkmark" }
    if state?.isFailed == true { return "minus.circle" }
    switch state?.target ?? target {
    case .some(.terminal): return "terminal"
    case .some(.codexThread): return "bubble.left.and.text.bubble.right"
    case .some(.frame), nil: return "macwindow.on.rectangle"
    }
  }

  func panelFocusHelp(
    for channel: OverlayChannelDelivery, state: OverlayAgentPanelFocusState?
  ) -> String {
    if hasCodexCloudThread(channel) {
      return OverlayAgentPanelFocusTarget.codexCloudThreadHelp
    }
    if panelFocusTarget(for: channel) == .codexThread {
      return state?.statusText ?? OverlayAgentPanelFocusTarget.codexThread.help
    }
    if hasDeadFollower(channel) {
      return String(localized: "Agent is disconnected")
    }
    if hasNoTerminalTarget(channel) {
      // A follower older than terminal focus only ever claimed a pane.
      return hudStates[channel.channel]?.terminalDetected == nil
        ? String(
          localized: "Agent is not in a Frame pane",
          comment: "Frame focus help: the follower attached without vc-frame pane coordinates")
        : String(
          localized: "No terminal known for this agent",
          comment: "Focus result: the follower knows neither a Frame pane nor a terminal tab")
    }
    if let state {
      return state.statusText
    }
    return (panelFocusTarget(for: channel) ?? .frame).help
  }

  private func conversationRow(
    _ conversation: OverlayConversation, saved: Bool,
    rowFocus: FocusState<String?>.Binding? = nil
  ) -> some View {
    Button {
      onSelectConversation?(conversation.id)
    } label: {
      HStack(spacing: 6) {
        Image(systemName: conversation.isHumanInbox ? "envelope" : saved ? "clock" : "bubble.left")
          .font(.system(size: 12))
          .foregroundStyle(palette.mutedText.color)
          .frame(width: 16)
        VStack(alignment: .leading, spacing: 2) {
          if conversation.channel == "0" {
            Text(verbatim: broadcastHeader).lineLimit(1)
          } else {
            Text(verbatim: conversation.displayTitle).lineLimit(1)
          }
          if saved, let owner = conversation.owner {
            Text(verbatim: savedConversationDetail(conversation, owner: owner))
              .font(.system(size: 11 * textScale))
              .foregroundStyle(palette.roster.secondaryText.color)
              .lineLimit(1)
          }
        }
        Spacer(minLength: 8)
        if saved, !conversation.historyLoaded, selectedConversationID == conversation.id {
          ProgressView()
            .controlSize(.small)
            .accessibilityIdentifier("overlay-saved-conversation-history-loading")
        }
        if let count = unreadCounts[conversation.id], count > 0 {
          OverlayAgentUnreadBadge(count: count, palette: palette, textScale: textScale)
        }
        Image(systemName: selectedConversationID == conversation.id ? "checkmark" : "chevron.right")
          .font(.system(size: 10, weight: .medium))
          .foregroundStyle(palette.mutedText.color)
      }
      .padding(.vertical, 7)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    // The row claims the arrow, so the cursor stops flipping over its text.
    .background { OverlayMenuCursorRegion() }
    .modifier(OptionalRowFocus(binding: rowFocus, id: conversation.id))
    .modifier(OverlayRowHoverHighlight(palette: palette, cornerRadius: CSRadius.chip, outset: 6))
    .modifier(
      OverlayRosterMessageHint(
        conversation: conversation, palette: palette, textScale: textScale,
        emptyHint: String(localized: "View conversation without changing the microphone"),
        isOpen: conversation.id == selectedConversationID,
        onOpen: { onSelectConversation?(conversation.id) })
    )
    .accessibilityHint(
      Text(verbatim: String(localized: "View conversation without changing the microphone"))
    )
    .accessibilityIdentifier("overlay-view-conversation-\(conversation.id)")
  }

  private func savedConversationDetail(
    _ conversation: OverlayConversation, owner: OverlayConversationOwner
  ) -> String {
    guard let date = lastActivityDate(in: conversation) else { return owner.provider }
    return "\(owner.provider) · \(date.formatted(date: .abbreviated, time: .shortened))"
  }

  private func lastActivityDate(in conversation: OverlayConversation) -> Date? {
    // Messages are in history order. Parse once per row, outside the sort
    // comparator; an unloaded archive has no verified message date yet.
    if let date = conversation.messages.reversed().lazy.compactMap({
      MessageTimestamp.date(fromISO8601: $0.emittedAt)
    }).first {
      return date
    }
    return activeSearchModel.backendLastActivityDates[conversation.id]
  }

  var showsConnectionHint: Bool {
    rosterReady && channels.isEmpty
      && !currentConversations.contains(where: { $0.owner != nil })
  }

  var showsRosterLoading: Bool {
    !rosterReady
  }

  private func detailsContent(rowFocus: FocusState<String?>.Binding?) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      if showsRosterLoading {
        Text("Checking the connection…")
          .foregroundStyle(palette.roster.secondaryText.color)
          .padding(.vertical, 12)
          .accessibilityIdentifier("overlay-agent-roster-loading")
      } else if showsConnectionHint {
        Text(
          "No agents connected. To connect an agent to x9bus, run the `x9bus` skill in its session."
        )
        .foregroundStyle(palette.roster.secondaryText.color)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 12)
        .accessibilityIdentifier("overlay-agent-connection-hint")
      }
      ForEach(channels) { channel in
        channelRow(channel, rowFocus: rowFocus)
      }
      if onSelectConversation != nil {
        // A passive conversation can precede the next roster snapshot.
        // Keep it visible without inventing a microphone binding.
        ForEach(
          currentConversations.filter { conversation in
            conversation.channel != "0" && !conversation.isHumanInbox
              && !channels.contains { $0.channel == conversation.channel }
          }
        ) { conversation in
          conversationRow(conversation, saved: false, rowFocus: rowFocus)
        }
        if !rawSavedConversations.isEmpty {
          Divider().padding(.vertical, 4)
          DisclosureGroup("Saved conversations") {
            savedConversationsContent
          }
          .font(.system(size: 13 * textScale))
        }
      }
      if unavailable {
        OverlayStatusNotice(
          text: Text("Channel status unavailable — last open state retained"),
          severity: .warning, palette: palette, size: 13 * textScale, weight: .medium
        )
        .accessibilityIdentifier("overlay-channel-status-unavailable")
      }
      if let toggleError {
        // A refused toggle is an error, not a pending state (N roster palette).
        OverlayStatusNotice(
          text: Text("Channel toggle failed: \(toggleError)"), severity: .error,
          palette: palette, size: 13 * textScale, weight: .medium
        )
        .accessibilityIdentifier("overlay-channel-toggle-error")
      }
      if let playbackError {
        OverlayStatusNotice(
          text: Text(verbatim: playbackError), severity: .error, palette: palette,
          size: 11 * textScale
        )
        .accessibilityIdentifier("overlay-agent-playback-error")
      }
      if let archiveError {
        OverlayStatusNotice(
          text: Text(verbatim: archiveError), severity: .error, palette: palette,
          size: 11 * textScale
        )
        .accessibilityIdentifier("overlay-agent-archive-error")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private var savedConversationsContent: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        HStack(spacing: 5) {
          Image(systemName: "magnifyingglass")
            .font(.system(size: 11 * textScale))
            .foregroundStyle(palette.mutedText.color)
          TextField(
            "Search conversations…",
            text: Binding(
              get: { activeSearchModel.query },
              set: { activeSearchModel.query = $0 }
            )
          )
          .textFieldStyle(.plain)
          .font(.system(size: 11 * textScale))
          .foregroundStyle(palette.primaryText.color)
          .accessibilityIdentifier("overlay-saved-conversations-search-field")

          if activeSearchModel.isLoading {
            ProgressView()
              .controlSize(.small)
              .accessibilityIdentifier("overlay-saved-conversations-search-loading")
          } else if !activeSearchModel.query.isEmpty {
            Button {
              activeSearchModel.clear()
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 11 * textScale))
                .foregroundStyle(palette.mutedText.color)
            }
            .buttonStyle(.plain)
            .overlayFastHint(String(localized: "Clear search"), palette: palette)
            .accessibilityLabel(Text("Clear search"))
            .accessibilityHint(Text("Clear search"))
            .accessibilityIdentifier("overlay-saved-conversations-search-clear")
          }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
          palette.mutedText.color.opacity(0.08), in: RoundedRectangle(cornerRadius: CSRadius.chip))

        Menu {
          Picker(
            "Sort order",
            selection: Binding(
              get: { activeSearchModel.sortOrder },
              set: { activeSearchModel.sortOrder = $0 }
            )
          ) {
            ForEach(OverlayConversationSortOrder.allCases, id: \.self) { order in
              Text(order.title).tag(order)
            }
          }
        } label: {
          Image(systemName: "line.3.horizontal.decrease.circle")
            .font(.system(size: 12 * textScale))
            .foregroundStyle(palette.mutedText.color)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityIdentifier("overlay-saved-conversations-sort-menu")
      }
      .padding(.vertical, 2)

      if let error = activeSearchModel.effectiveSearchError {
        OverlayStatusNotice(
          text: Text("Search failed"), severity: .error, palette: palette,
          size: 10 * textScale, weight: .medium
        )
        .overlayFastHint(error, palette: palette)
        .accessibilityHint(Text(verbatim: error))
        .accessibilityIdentifier("overlay-saved-conversations-search-error")
      } else if activeSearchModel.isEffectivePartial {
        OverlayStatusNotice(
          text: Text("Partial results"), severity: .warning, palette: palette,
          size: 10 * textScale
        )
        .accessibilityIdentifier("overlay-saved-conversations-search-partial")
      }

      if activeSearchModel.hasExhaustiveNoMatch(in: savedConversations) {
        Text("No matching conversations")
          .font(.system(size: 11 * textScale))
          .foregroundStyle(palette.roster.secondaryText.color)
          .padding(.vertical, 4)
          .accessibilityIdentifier("overlay-saved-conversations-empty-matches")
      } else {
        ForEach(savedConversations) { conversation in
          conversationRow(conversation, saved: true)
        }
      }
    }
    .task(id: rawSavedConversations.map(\.id)) {
      await activeSearchModel.loadArchiveMetadata()
    }
  }

  func archiveHelp(for channel: OverlayChannelDelivery) -> String {
    if isOpen(channel) {
      return String(
        localized: "Hang up the channel first, then remove the agent from the list",
        comment: "Drawer cross on an agent whose microphone channel is open")
    }
    if hasDeadFollower(channel) {
      return String(localized: "Remove from list and move to archive")
    }
    return String(
      localized: "Stop the agent's reader, remove from list and move to archive",
      comment: "Drawer cross on an agent whose reader process is still alive")
  }

  /// The newest completed delivery to this frozen owner, never a reply or another lease.
  /// Liveness and the Founder's unread replies remain separate row metadata.
  func deliveryReceiptText(
    for channel: OverlayChannelDelivery, conversation: OverlayConversation?
  ) -> String? {
    guard !unavailable else { return nil }
    if let conversation, let owner = conversation.owner {
      for message in conversation.messages.reversed()
      where message.kind == .user && message.showsDeliveryReceipts {
        guard
          let recipient = message.recipients.first(where: {
            $0.owner.provider == owner.provider
              && $0.owner.providerSessionID == owner.providerSessionID
              && $0.owner.leaseID == owner.leaseID
          })
        else { continue }
        guard message.withdrawn != true else { return nil }
        if message.holdSecondsRemaining != nil { return String(localized: "Held") }
        // Skipped only on the follower's receipt for this delivery and owner
        // (`receiptStatusText`). Today's channel-0 policy is the row's mark,
        // never this delivery's receipt (Lena's and Olek's review, 2026-10-17).
        return OverlayConversationView.receiptStatusText(for: recipient)
      }
    }
    switch channel.stage {
    case .held: return String(localized: "Held")
    case .sent where channel.broadcastSkipped: return OverlayConversationView.skippedBroadcastText
    case .sent: return String(localized: "Addressed")
    case .queued: return String(localized: "Queued")
    case .received: return String(localized: "Read")
    case nil: return nil
    }
  }

  func shortStatus(for channel: OverlayChannelDelivery) -> String {
    if unavailable { return String(localized: "Status unavailable") }
    if hasDeadFollower(channel) { return String(localized: "Disconnected") }
    if hasStalledFollower(channel) {
      return String(localized: "Not reading", comment: "Agent alive, backlog unread for long")
    }
    if isOpen(channel) { return String(localized: "Listening") }
    if channel.broadcastSkipped { return String(localized: "Ready") }
    switch channel.stage {
    case nil: return String(localized: "Ready")
    case .held: return String(localized: "Held")
    case .sent, .queued: return String(localized: "Awaiting receipt")
    case .received: return String(localized: "Received")
    }
  }

  func agentDescriptor(for channel: OverlayChannelDelivery) -> String? {
    let descriptor = agentDescriptors[channel.channel]?.trimmingCharacters(
      in: .whitespacesAndNewlines)
    if let descriptor, !descriptor.isEmpty { return descriptor }
    let provider = hudStates[channel.channel]?.provider?.trimmingCharacters(
      in: .whitespacesAndNewlines)
    return provider.flatMap { $0.isEmpty ? nil : $0 }
  }

  /// The row's explicit glyph. A stall has none of its own: it is the
  /// presence dot's `stalled` kind (olive with a bold "!"), and "zzz" is the
  /// moon's alone (L6, 2026-11-06: a stall is not sleep).
  func statusSymbol(for channel: OverlayChannelDelivery) -> String {
    if unavailable { return "minus.circle" }
    if hasDeadFollower(channel) { return "xmark.circle" }
    if isOpen(channel) { return OverlayAgentAudioControls.liveSpeechSymbol }
    switch channel.stage {
    case nil: return "circle"
    case .held: return "hourglass"
    case .sent, .queued: return "clock"
    case .received: return "checkmark"
    }
  }

  /// The roster dot shares the row's status predicates: lit while listening or
  /// with delivery progress, a ring for an asleep channel or one with no
  /// deliveries yet (mockup `.dot`).
  /// The one status dot before an agent's name, in the roster, the agents
  /// list under ✦, the Intercom and a fiszka (Founder, 2026-11-04): the
  /// agent's presence alone. The former dot folded in the stage of the last
  /// sealed utterance, so a channel silent for hours stayed green on an old
  /// receipt while a replying agent went amber on a newer one without its
  /// receipt. Now: a live follower is a filled olive dot; an open microphone
  /// to it the agent violet, your voice's colour; "zzz" when the agent sleeps under the moon (do not
  /// disturb: the mailbox keeps every message for when it wakes); a ring for a gone follower; a faint ring without a liveness
  /// claim (a moon without one is no sleeper either). The fate of a
  /// message stays with the message in the window and
  /// on the chip's hover card. Delivery, presence and new replies never
  /// share this dot.
  func presenceDotKind(for channel: OverlayChannelDelivery) -> OverlayAgentDotKind {
    if unavailable { return .idle }
    if hasDeadFollower(channel) { return .sleeping }
    if isOpen(channel) { return .listening }
    // While its reply plays aloud the agent's dot turns violet and blinks;
    // after the playback it is the presence dot again (L1, 2026-11-06).
    if conversation(for: channel)?.agentSpeaking == true { return .speaking }
    // Sleep needs a confirmed live reader behind the moon: with no liveness
    // claim a known moon is still no proof of a mailbox that will wake.
    guard hudStates[channel.channel]?.followerAlive == true else { return .idle }
    if isQuiet(channel) { return .asleep }
    // The moon comes before the stall: a sleeper acknowledges nothing by
    // design. A live reader that has not read past the stall horizon keeps
    // its olive and gains the "!" (Founder, 2026-11-04): no fourth colour,
    // no zzz, no greyed row.
    if hasStalledFollower(channel) { return .stalled }
    return .present
  }

  /// Do not disturb as the ledger paints it: the same policy the roster's
  /// moon, the list's moon and the context menu show, two states and no
  /// unconfirmed third (Founder, 2026-11-04).
  func isQuiet(_ channel: OverlayChannelDelivery) -> Bool {
    let ledger = OverlayBroadcastPolicyLedger.shared
    let policy =
      channel.broadcastIdentity.map { ledger.policy(for: $0, polled: channel.broadcastPolicy) }
      ?? channel.broadcastPolicy
    return policy.moon
  }

  func statusHelp(for channel: OverlayChannelDelivery) -> String {
    shortStatus(for: channel) + ". " + detail(for: channel)
  }

  func detail(for channel: OverlayChannelDelivery) -> String {
    if unavailable { return String(localized: "status unavailable") }
    let delivery: String
    switch channel.stage {
    case nil: delivery = String(localized: "no sealed utterance")
    case .held: delivery = String(localized: "Held")
    case .sent where channel.broadcastSkipped:
      delivery = OverlayConversationView.skippedBroadcastText
    case .sent: delivery = String(localized: "sent · waiting for receipt")
    case .queued: delivery = String(localized: "queued · waiting for receipt")
    case .received: delivery = String(localized: "receipt confirmed by the agent")
    }
    if let minutes = stalledMinutes(channel) {
      return String(
        localized: "\(delivery) · nothing read for \(minutes) min",
        comment:
          "Channel row; first placeholder is the delivery state, second the whole minutes since the oldest unread message"
      )
    }
    guard hasDeadFollower(channel) else { return delivery }
    return String(
      localized: "\(delivery) · nobody listening",
      comment: "Channel row; the placeholder is the delivery state of that channel")
  }

  /// Channel 0 first, the human inbox, then bound channels in roster order,
  /// followed by passive conversations the roster snapshot has not caught up with.
  static func rosterOrder(
    current: [OverlayConversation], channels: [OverlayChannelDelivery]
  ) -> [OverlayConversation] {
    var ordered: [OverlayConversation] = []
    if let zero = current.first(where: { $0.channel == "0" }) {
      ordered.append(zero)
    }
    if let inbox = current.first(where: \.isHumanInbox) {
      ordered.append(inbox)
    }
    for channel in channels where channel.channel != "0" {
      if let conversation = current.first(where: { $0.channel == channel.channel }) {
        ordered.append(conversation)
      }
    }
    for conversation in current
    where conversation.channel != "0" && !ordered.contains(where: { $0.id == conversation.id }) {
      ordered.append(conversation)
    }
    return ordered
  }

  /// Who addressed whom, from the message's own source channel and frozen
  /// recipients. The row or conversation showing the message does not choose
  /// the names. An empty audience means there is no arrow.
  struct MessageRoute: Equatable {
    var speaker: String
    var audience: String?

    var label: String {
      guard let audience, !audience.isEmpty else { return speaker }
      return "\(speaker) → \(audience)"
    }
  }

  static func messageRoute(of message: OverlayConversationMessage) -> MessageRoute {
    let named = recipientNames(of: message)
    if message.kind == .user {
      if message.sourceChannel == "0" {
        return MessageRoute(speaker: String(localized: "You"), audience: String(localized: "All"))
      }
      if let named { return MessageRoute(speaker: String(localized: "You"), audience: named) }
      if let channel = message.sourceChannel {
        return MessageRoute(speaker: String(localized: "You"), audience: channel)
      }
      return MessageRoute(speaker: String(localized: "You"), audience: nil)
    }
    guard let sender = message.owner?.name, !sender.isEmpty else {
      return MessageRoute(speaker: "", audience: nil)
    }
    // A reply without a destination, or one addressed on channel 10, answered
    // the Founder. Channel 0 is the broadcast, whatever the current row is.
    guard let destination = message.sourceChannel, destination != "10" else {
      return MessageRoute(speaker: sender, audience: String(localized: "You"))
    }
    if destination == "0" {
      return MessageRoute(speaker: sender, audience: String(localized: "All"))
    }
    return MessageRoute(speaker: sender, audience: named ?? destination)
  }

  /// The drawer's one-glance preview of the last message, naming who
  /// addressed whom (Maciej, 2026-10-17: "brak informacji jak who addressed
  /// whom"). The route comes from the message itself — its source channel and
  /// frozen recipients — never from the row showing it: a broadcast copied
  /// into an agent's row still reads "→ All". Newlines fold so the two-line
  /// cap holds. Attachment-only messages still carry the route.
  static func drawerPreview(message: OverlayConversationMessage) -> String {
    let body = message.bodyText.replacingOccurrences(of: "\n", with: " ")
    let route = messageRoute(of: message)
    guard !route.speaker.isEmpty else { return body }
    return "\(route.label): \(body)"
  }

  /// The frozen recipients' names in publication order, at most two named.
  private static func recipientNames(of message: OverlayConversationMessage) -> String? {
    var names: [String] = []
    for recipient in message.recipients
    where !recipient.owner.name.isEmpty && !names.contains(recipient.owner.name) {
      names.append(recipient.owner.name)
    }
    guard let first = names.first else { return nil }
    if names.count == 1 { return first }
    let named = names.prefix(2).joined(separator: ", ")
    return names.count == 2 ? named : "\(named) +\(names.count - 2)"
  }
}

/// A preview session freezes identity while open, never message bodies. Live
/// edits and withdrawal evidence continue to update the selected slot.
@MainActor
final class OverlayRosterPreviewSession: ObservableObject {
  static let maxMessages = 5
  @Published var conversation: OverlayConversation?
  @Published var withdrawnIDs: Set<String> = []
  @Published var ids: [String] = []
  @Published var index = 0
  /// Presentation invalidation only; the conversation and selected ID own content.
  @Published private(set) var contentRevision: UInt64 = 0
  private var conversationID: String?
  private var isOpen = false
  private var latestConversation: OverlayConversation?
  private var latestWithdrawnIDs: Set<String> = []

  private static func previewIDs(in conversation: OverlayConversation?) -> [String] {
    guard let conversation else { return [] }
    return Array(
      OverlayConversationView.visibleMessages(in: conversation).suffix(Self.maxMessages).map(\.id))
  }

  init(
    conversation: OverlayConversation? = nil,
    withdrawnIDs: Set<String> = []
  ) {
    latestConversation = conversation
    latestWithdrawnIDs = withdrawnIDs
    if let conversation {
      conversationID = conversation.id
      self.conversation = conversation
      self.withdrawnIDs = withdrawnIDs
      ids = Self.previewIDs(in: conversation)
      index = max(0, ids.count - 1)
    }
  }

  var canStepOlder: Bool { index > 0 }
  var canStepNewer: Bool { index + 1 < ids.count }

  func stepOlder() {
    guard canStepOlder else { return }
    index -= 1
    contentRevision &+= 1
  }

  func stepNewer() {
    guard canStepNewer else { return }
    index += 1
    contentRevision &+= 1
  }

  func openLatest(ownerID: String?) {
    guard let conversation = latestConversation, conversation.id == ownerID else {
      close()
      return
    }
    isOpen = true
    conversationID = conversation.id
    self.conversation = conversation
    self.withdrawnIDs = latestWithdrawnIDs
    ids = Self.previewIDs(in: conversation)
    index = max(0, ids.count - 1)
    contentRevision &+= 1
  }

  func update(_ conversation: OverlayConversation?, withdrawnIDs: Set<String> = []) {
    defer { contentRevision &+= 1 }
    latestConversation = conversation
    latestWithdrawnIDs = withdrawnIDs
    if !isOpen {
      conversationID = conversation?.id
      self.conversation = conversation
      self.withdrawnIDs = withdrawnIDs
      ids = Self.previewIDs(in: conversation)
      index = max(0, ids.count - 1)
      return
    }
    guard let conversationID else { return }
    guard conversation == nil || conversation?.id == conversationID else {
      self.conversation = nil
      self.withdrawnIDs = []
      return
    }
    self.conversation = conversation
    self.withdrawnIDs = withdrawnIDs
  }

  func close() {
    isOpen = false
    conversationID = latestConversation?.id
    conversation = latestConversation
    withdrawnIDs = latestWithdrawnIDs
    ids = Self.previewIDs(in: latestConversation)
    index = max(0, ids.count - 1)
    contentRevision &+= 1
  }

  func isWithdrawn(_ id: String) -> Bool {
    if withdrawnIDs.contains(id) { return true }
    return conversation?.messages.first(where: { $0.id == id })?.withdrawn == true
  }

  func message(for id: String) -> OverlayConversationMessage? {
    guard !isWithdrawn(id), let conversation else { return nil }
    return OverlayConversationView.visibleMessages(in: conversation).first { $0.id == id }
  }
}

/// A full-message hover is confined to navigation regions, leaving each audio
/// control's own hint intact. It observes loaded conversation values only.
struct OverlayRosterMessageHint: ViewModifier {
  let conversation: OverlayConversation?
  let palette: OverlayAppearancePalette
  let textScale: CGFloat
  var withdrawnIDs: Set<String> = []
  var emptyHint = ""
  var isOpen = false
  var onOpen: (() -> Void)? = nil
  /// The agent's presence dot for the card's header
  /// (`OverlayChannelStatusView.presenceDotKind(for:)`); nil for channel 0,
  /// the inbox and a conversation without a live roster row.
  var dot: OverlayAgentDotKind? = nil
  /// How much further left of its control the card ends
  /// (`OverlayHeaderControlChrome.hintLeadingClearance`).
  var leadingClearance: CGFloat = 0
  @StateObject private var session = OverlayRosterPreviewSession()

  static func fullText(in conversation: OverlayConversation) -> String? {
    guard let message = conversation.messages.last else { return nil }
    return [
      conversation.displayTitle,
      OverlayChannelStatusView.messageRoute(of: message).label,
      message.bodyText,
    ].filter { !$0.isEmpty }.joined(separator: "\n\n")
  }

  @ViewBuilder
  func body(content: Content) -> some View {
    // Keep one modifier tree when the first message arrives. Frozen IDs also
    // retain an already open withdrawn slot until the preview closes.
    let preview: AnyView? = conversation.flatMap { _ in
      guard !session.ids.isEmpty else { return nil }
      return AnyView(
        OverlayRosterMessagePreview(session: session, palette: palette, dot: dot, onOpen: onOpen)
          .environment(\.csTextScale, textScale)
          .environment(\.colorScheme, palette.appearance == .dark ? .dark : .light))
    }
    let resolvedTitle =
      conversation.flatMap { Self.fullText(in: $0) }
      ?? (conversation?.displayTitle ?? emptyHint)
    content.modifier(
      OverlayHeaderControlChrome(
        title: resolvedTitle,
        accent: nil, palette: palette, hintLeading: true,
        hintLeadingClearance: leadingClearance, showsHint: !isOpen,
        hintContent: preview,
        hintSize: preview == nil ? nil : CGSize(width: 260 * textScale, height: 180 * textScale),
        hintFitsContentHeight: preview != nil, hintContentRevision: session.contentRevision,
        hintDelay: preview == nil ? 0 : 0.35, hintInteractive: preview != nil,
        onHintOpen: { [session = session, ownerID = conversation?.id] in
          session.openLatest(ownerID: ownerID)
        },
        onHintClose: { [session = session] in
          session.close()
        })
    )
    .onAppear { session.update(conversation, withdrawnIDs: withdrawnIDs) }
    .onChange(of: conversation) { _, current in
      session.update(current, withdrawnIDs: withdrawnIDs)
    }
    .onChange(of: withdrawnIDs) { _, current in
      session.update(conversation, withdrawnIDs: current)
    }
    .id(conversation?.id)
  }
}

/// A bounded carousel over loaded messages. Hover never selects a conversation
/// or publishes read evidence; a body click uses the existing navigation command.
/// Each slot resolves its live message by ID.
struct OverlayRosterMessagePreview: View {
  @Environment(\.csTextScale) private var textScale
  @ObservedObject var session: OverlayRosterPreviewSession
  let palette: OverlayAppearancePalette
  /// The agent's presence dot, drawn between the digit and the name as in
  /// the list under ✦ and the roster's rows (`headerDot`).
  var dot: OverlayAgentDotKind? = nil
  var onOpen: (() -> Void)? = nil

  init(
    session: OverlayRosterPreviewSession,
    palette: OverlayAppearancePalette,
    dot: OverlayAgentDotKind? = nil,
    onOpen: (() -> Void)? = nil
  ) {
    self.session = session
    self.palette = palette
    self.dot = dot
    self.onOpen = onOpen
  }

  init(
    name: String,
    message: OverlayConversationMessage,
    palette: OverlayAppearancePalette,
    dot: OverlayAgentDotKind? = nil,
    onOpen: (() -> Void)? = nil
  ) {
    let conversation = OverlayConversation(
      id: "preview:\(message.id)",
      channel: message.owner?.channel ?? "0",
      name: name,
      owner: message.owner,
      messages: [message]
    )
    self.session = OverlayRosterPreviewSession(conversation: conversation)
    self.palette = palette
    self.dot = dot
    self.onOpen = onOpen
  }

  /// The header's dot: an agent's (channels 1–9) only. Channel 0 and the
  /// inbox have no presence, as in the list under ✦.
  static func headerDot(
    _ dot: OverlayAgentDotKind?, for conversation: OverlayConversation?
  ) -> OverlayAgentDotKind? {
    guard let dot, let conversation, !conversation.isHumanInbox,
      let digit = Int(conversation.channel), (1...9).contains(digit)
    else { return nil }
    return dot
  }

  private var selectedID: String? {
    session.ids.indices.contains(session.index) ? session.ids[session.index] : nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6 * textScale) {
      header(id: selectedID)
        .contentShape(Rectangle())
        .onTapGesture { onOpen?() }
      if let selectedID {
        ViewThatFits(in: .vertical) {
          slot(id: selectedID)
            .fixedSize(horizontal: false, vertical: true)
          ScrollView(.vertical) {
            slot(id: selectedID)
          }
        }
        .id(selectedID)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture { onOpen?() }
        if session.ids.count > 1 { navigation }
      } else {
        Text("No messages yet")
          .font(.system(size: 12 * textScale))
          .foregroundStyle(palette.roster.secondaryText.color)
          .frame(maxWidth: .infinity, alignment: .topLeading)
      }
    }
    .padding(10 * textScale)
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(palette.primaryText.color.opacity(CSAlpha.fill))
    .background(palette.desktopBackground.color)
    .clipShape(RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous)
        .strokeBorder(palette.border.color, lineWidth: 1)
        .allowsHitTesting(false)
    }
    .contentShape(Rectangle())
    .accessibilityAction(named: Text("Open conversation")) { onOpen?() }
    .accessibilityIdentifier("overlay-roster-message-preview")
  }

  private func header(id: String?) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      title
        .font(.system(size: 12 * textScale, weight: .semibold))
        .foregroundStyle(palette.primaryText.color)
        .lineLimit(1)
      Spacer(minLength: 4)
      if let id, let message = session.message(for: id) {
        MessageTimestampLabel(date: MessageTimestamp.date(fromISO8601: message.emittedAt))
          .font(.system(size: 10 * textScale))
          .foregroundStyle(palette.roster.secondaryText.color)
      }
    }
  }

  /// `N · name`, or for an agent with its presence the digit, the dot and
  /// the name (`nr · dot · name`, Tola IV.10a, 2026-11-07).
  @ViewBuilder
  private var title: some View {
    if let conversation = session.conversation,
      let dot = Self.headerDot(dot, for: conversation)
    {
      HStack(spacing: 4 * textScale) {
        Text(verbatim: conversation.channel)
        OverlayAgentStatusDot(kind: dot, palette: palette)
          .fixedSize()
          .accessibilityHidden(true)
          .accessibilityIdentifier("overlay-roster-preview-dot")
        Text(verbatim: conversation.name)
      }
      .accessibilityElement(children: .combine)
    } else {
      Text(verbatim: session.conversation?.displayTitle ?? "")
    }
  }

  private var navigation: some View {
    HStack(spacing: 8) {
      Spacer(minLength: 0)
      Button {
        session.stepOlder()
      } label: {
        Image(systemName: "chevron.left")
          .frame(width: 20, height: 20)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!session.canStepOlder)
      .foregroundStyle(
        session.canStepOlder ? palette.primaryText.color : palette.mutedText.color.opacity(0.45)
      )
      .accessibilityLabel(Text("Older message"))
      .accessibilityIdentifier("overlay-roster-preview-older")
      Text("\(session.index + 1) of \(session.ids.count)")
        .monospacedDigit()
        .foregroundStyle(palette.roster.secondaryText.color)
        .accessibilityIdentifier("overlay-roster-preview-position")
      Button {
        session.stepNewer()
      } label: {
        Image(systemName: "chevron.right")
          .frame(width: 20, height: 20)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!session.canStepNewer)
      .foregroundStyle(
        session.canStepNewer ? palette.primaryText.color : palette.mutedText.color.opacity(0.45)
      )
      .accessibilityLabel(Text("Newer message"))
      .accessibilityIdentifier("overlay-roster-preview-newer")
      Spacer(minLength: 0)
    }
    .font(.system(size: 10 * textScale, weight: .medium))
  }

  @ViewBuilder
  private func slot(id: String) -> some View {
    if session.isWithdrawn(id) {
      Text("Message withdrawn")
        .foregroundStyle(palette.roster.secondaryText.color)
    } else if let message = session.message(for: id) {
      VStack(alignment: .leading, spacing: 8) {
        let route = OverlayChannelStatusView.messageRoute(of: message).label
        if !route.isEmpty {
          Text(verbatim: route)
            .font(.system(size: 10 * textScale, weight: .bold))
            .foregroundStyle(palette.roster.secondaryText.color)
        }
        OverlayConversationMessageContent(message: message, palette: palette)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      Text("Message unavailable")
        .foregroundStyle(palette.roster.secondaryText.color)
    }
  }
}

/// Roster status dot kinds, mapped to palette tones by `OverlayAgentStatusDot`;
/// the shared channel's `broadcast` draws an antenna instead of a dot.
/// The presence dot's looks (Founder, 2026-11-04): `present` olive, `stalled`
/// olive with a bold "!", `asleep` "zzz", `sleeping` an empty ring for a
/// gone follower, `idle` a "?" in a circle when there is no liveness claim,
/// `listening` violet with the microphone open, `speaking` violet and
/// blinking while the agent's reply plays aloud; `broadcast` is channel 0's
/// antenna.
enum OverlayAgentDotKind {
  case broadcast, listening, speaking, present, stalled, asleep, sleeping, idle
}

/// Glass rows and their controls morph as one group on macOS 26; older
/// systems render the content as it is. Main-actor like the views that call
/// it: a nonisolated generic cannot hand a `View` conformance to
/// `GlassEffectContainer` (Swift 6.2 isolated conformances).
@MainActor @ViewBuilder
private func overlayGlassGroup<Content: View>(_ content: Content) -> some View {
  if #available(macOS 26.0, *) {
    GlassEffectContainer(spacing: 6) { content }
  } else {
    content
  }
}

/// The status dot before an agent's name (`presenceDotKind`): filled while
/// the follower lives or the microphone is open, "zzz" under the moon, a ring
/// for a gone follower or one without a liveness claim (mockup `.dot`).
/// The shared channel wears an antenna: it has no reader of its own.
struct OverlayAgentStatusDot: View {
  @Environment(\.csTextScale) private var textScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovered = false
  let kind: OverlayAgentDotKind
  let palette: OverlayAppearancePalette

  /// Compact 5 pt presence dot so rows and chips keep their horizontal budget
  /// for agent names instead of wearing an oversized 8 pt blob.
  static let diameter: CGFloat = 5
  /// Symbol glyphs (`?`, `-`) draw slightly larger than the solid dot so their
  /// inner stroke stays legible inside the compact status slot.
  static let symbolSize: CGFloat = 7.5
  /// Hover lift multiplier for the tactile micro-interaction.
  static let hoverScale: CGFloat = 1.24
  /// Hover halo multiplier around the core dot.
  static let hoverHaloScale: CGFloat = 1.72
  /// The speaking dot blinks on the listening caret's beat (`OverlayCaret`):
  /// full for one beat, faint for the next. Reduce Motion holds it full.
  static let speakingBeat: TimeInterval = 0.6
  static let speakingFaintOpacity = 0.35

  /// The speaking dot's opacity at `time`, or 1 when motion is reduced.
  static func speakingOpacity(at time: TimeInterval, reduceMotion: Bool) -> Double {
    guard !reduceMotion else { return 1 }
    return Int(time / speakingBeat) % 2 == 0 ? 1 : speakingFaintOpacity
  }

  /// Coaxial pulse ring scale for active voice states (`.speaking` / `.listening`).
  static func activePulseRingScale(at time: TimeInterval, reduceMotion: Bool) -> CGFloat {
    guard !reduceMotion else { return 1 }
    let phase = (time / speakingBeat).truncatingRemainder(dividingBy: 1)
    return 1 + 0.75 * CGFloat(phase)
  }

  /// Coaxial pulse ring opacity for active voice states (`.speaking` / `.listening`).
  static func activePulseRingOpacity(at time: TimeInterval, reduceMotion: Bool) -> Double {
    guard !reduceMotion else { return 0 }
    let phase = (time / speakingBeat).truncatingRemainder(dividingBy: 1)
    return 0.55 * (1 - phase)
  }

  /// The sleeping mark is wider than the dot: three rising z's.
  static let sleepWidth: CGFloat = 12

  private var filled: Bool {
    switch kind {
    case .broadcast, .listening, .speaking, .present, .stalled: true
    case .asleep, .sleeping, .idle: false
    }
  }

  private var tone: OverlayColorToken {
    switch kind {
    case .broadcast: palette.agentAccent
    // Your voice to agents is violet, as the waveform and the chip's circle
    // (Founder, 2026-11-04); terracotta stays with dictation outside the bus.
    case .listening: palette.agentAccent
    // The agent's own voice, violet as the tray's speaking state.
    case .speaking: palette.agentAccent
    case .present: palette.successStatus
    case .stalled, .asleep, .sleeping, .idle: palette.mutedText
    }
  }

  @ViewBuilder
  var body: some View {
    dotContent
      .scaleEffect(isHovered && !reduceMotion ? Self.hoverScale : 1.0)
      .animation(
        reduceMotion ? nil : .spring(response: CSMotion.Tempo.hover, dampingFraction: 0.72),
        value: isHovered
      )
      .animation(
        reduceMotion ? nil : .spring(response: CSMotion.Tempo.hover, dampingFraction: 0.74),
        value: kind
      )
      .onHover { isHovered = $0 }
  }

  @ViewBuilder
  private var dotContent: some View {
    if kind == .broadcast {
      Image(systemName: "antenna.radiowaves.left.and.right")
        .font(.system(size: 10 * textScale, weight: .semibold))
        .foregroundStyle(tone.color)
        .frame(width: 12 * textScale, height: 8 * textScale)
        .accessibilityHidden(true)
    } else if kind == .asleep {
      // The sleeping agent: the system's "zzz", three z's rising to the
      // upper right as in the sleeping face, not a flat word (Founder,
      // 2026-11-04 20:04Z: "zbyt literalnie"); the muted tone, no new colour.
      Image(systemName: "zzz")
        .font(.system(size: 9 * textScale, weight: .bold))
        .foregroundStyle(tone.color)
        .frame(width: Self.sleepWidth * textScale, height: Self.diameter * textScale)
        .accessibilityHidden(true)
    } else if kind == .speaking || kind == .listening {
      TimelineView(.animation(minimumInterval: 0.08, paused: reduceMotion)) {
        context in
        let t = context.date.timeIntervalSinceReferenceDate
        let coreOpacity =
          kind == .speaking
          ? Self.speakingOpacity(at: t, reduceMotion: reduceMotion)
          : 1.0
        Circle()
          .fill(tone.color)
          .opacity(coreOpacity)
          .overlay {
            Circle()
              .strokeBorder(tone.color, lineWidth: 1)
              .scaleEffect(Self.activePulseRingScale(at: t, reduceMotion: reduceMotion))
              .opacity(Self.activePulseRingOpacity(at: t, reduceMotion: reduceMotion))
          }
          .frame(width: Self.diameter * textScale, height: Self.diameter * textScale)
          .accessibilityHidden(true)
      }
    } else if kind == .idle {
      // No liveness claim: a "?" in a circle, the dot's size, in the muted
      // tone (Founder, 2026-11-04, decision 7).
      Image(systemName: "questionmark.circle")
        .font(.system(size: Self.symbolSize * textScale, weight: .semibold))
        .foregroundStyle(tone.color)
        .frame(width: Self.diameter * textScale, height: Self.diameter * textScale)
        .accessibilityHidden(true)
    } else if kind == .stalled {
      // A stalled reader wears a calm muted horizontal dash in a circle,
      // never a warning triangle or exclamation mark (Founder, 2026-11-09).
      Image(systemName: "minus.circle")
        .font(.system(size: Self.symbolSize * textScale, weight: .semibold))
        .foregroundStyle(tone.color)
        .frame(width: Self.diameter * textScale, height: Self.diameter * textScale)
        .accessibilityHidden(true)
    } else {
      Circle()
        .fill(filled ? tone.color : .clear)
        .overlay {
          if !filled {
            Circle().strokeBorder(tone.color, lineWidth: 1.25)
          } else if isHovered && !reduceMotion {
            Circle()
              .strokeBorder(tone.color.opacity(0.38), lineWidth: 1)
              .scaleEffect(Self.hoverHaloScale)
          }
        }
        .frame(width: Self.diameter * textScale, height: Self.diameter * textScale)
    }
  }
}

/// Applies `.focused(equals:)` when the docked column handed a binding down;
/// test harnesses and legacy call sites render the row without one.
private struct OptionalRowFocus: ViewModifier {
  let binding: FocusState<String?>.Binding?
  let id: String

  @ViewBuilder
  func body(content: Content) -> some View {
    if let binding {
      content.focused(binding, equals: id)
    } else {
      content
    }
  }
}

/// The embedded monitor shares the overlay's appearance and readable palette.
/// Text to read wears the label ink, secondary text included: the system's
/// secondary label measured 3.6–3.9:1 on the light sheets (L8, 2026-11-06),
/// so hierarchy comes from size and weight, not a fainter ink. Receipt marks
/// beside a name are read like text. Icons at rest keep the secondary ink
/// (`mutedText`), which meets the 3:1 non-text floor.
struct ChannelRosterStyle: Equatable {
  let surface: OverlayColorToken
  let border: OverlayColorToken
  let primaryText: OverlayColorToken
  let bodyText: OverlayColorToken
  /// Timestamps, descriptors, previews, row states and hints.
  let secondaryText: OverlayColorToken
  /// Delivered and read marks beside an agent's name.
  let receipt: OverlayColorToken
  let colorScheme: ColorScheme

  init(palette: OverlayAppearancePalette) {
    surface = palette.desktopBackground
    border = palette.border
    primaryText = palette.primaryText
    bodyText = palette.bodyText
    secondaryText = palette.primaryText
    receipt = palette.primaryText
    colorScheme = palette.appearance == .dark ? .dark : .light
  }
}

extension OverlayAppearancePalette {
  /// The roster's inks in this appearance (`ChannelRosterStyle`).
  var roster: ChannelRosterStyle { ChannelRosterStyle(palette: self) }
}

/// Reads `\.csTextScale` where it is installed and hands it to a builder.
private struct OverlayTextScaleReader<Content: View>: View {
  @Environment(\.csTextScale) private var textScale
  let content: (CGFloat) -> Content

  var body: some View { content(textScale) }
}

struct ChannelRosterContent<Content: View>: View {
  let palette: OverlayAppearancePalette
  @ViewBuilder let content: Content

  var style: ChannelRosterStyle { ChannelRosterStyle(palette: palette) }

  var body: some View {
    content
      .padding(.horizontal, 4)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .preferredColorScheme(style.colorScheme)
  }
}

/// A roster hugs its measured content but never grows past the canvas budget.
/// Both measurements are SwiftUI points; Retina changes pixel density, not layout.
/// The header keeps its layout slot while scrolling rows can paint behind its
/// glass, up to the column's outer clip. The focus state is the docked column's
/// name-pill channel: bumping `focusRevision` moves keyboard focus to the selected row.
/// `scrollTargetID` is the middle-click chooser's focus, kept in view.
/// One stationary glass surface, two equal mailbox rows. The audio pair keeps
/// its position on the right; agents continue scrolling beneath the glass.
/// Founder, 2026-11-08: retain the 73588fe49 sticky interaction, distinguish
/// both destinations and remove the drawn outer border.
private struct OverlayPinnedMailboxes: View {
  let broadcast: OverlayPinnedMailboxRow?
  let inbox: OverlayPinnedMailboxRow?
  let controls: OverlayAgentAudioControls?
  let broadcastPolicy: OverlayBroadcastPolicyMenu
  let palette: OverlayAppearancePalette

  var body: some View {
    if broadcast != nil || inbox != nil {
      overlayGlassGroup(
        HStack(alignment: .center, spacing: 8) {
          VStack(alignment: .leading, spacing: 2) {
            if let broadcast { broadcast.modifier(broadcastPolicy) }
            if broadcast != nil && inbox != nil {
              Rectangle()
                .fill(palette.border.color)
                .frame(height: 0.5)
                .padding(.horizontal, 6)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            if let inbox {
              inbox
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("overlay-inbox-row")
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          if let controls {
            controls
              .fixedSize()
              .accessibilityIdentifier("overlay-channel-toggle-0")
          }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .modifier(OverlayComposerSurface(palette: palette, showsBorder: false))
      )
    }
  }
}

private struct OverlayPinnedMailboxRow: View {
  let conversation: OverlayConversation
  let title: String
  let symbol: String?
  let unread: Int
  let selected: Bool
  let gestureFocused: Bool
  let palette: OverlayAppearancePalette
  let textScale: CGFloat
  let rowFocus: FocusState<String?>.Binding
  let onOpen: () -> Void
  let onGestureHover: ((String) -> Void)?

  var body: some View {
    Button(action: onOpen) {
      HStack(spacing: 4) {
        if let symbol {
          Image(systemName: symbol)
            .font(.system(size: 12 * textScale))
            .accessibilityHidden(true)
        }
        Text(verbatim: title)
          .font(.system(size: 13 * textScale, weight: .semibold))
          .lineLimit(1)
          .truncationMode(.tail)
        if unread > 0 {
          Text(verbatim: String(unread))
            .font(.system(size: 10 * textScale, weight: .semibold))
            .monospacedDigit()
            .padding(.horizontal, 4)
            .background(palette.primaryText.color.opacity(0.12), in: Capsule())
            .fixedSize()
            .accessibilityLabel("\(unread) unread replies")
        }
        Spacer(minLength: 0)
      }
      .foregroundStyle(palette.primaryText.color)
      .padding(.horizontal, 6)
      .padding(.vertical, 1)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .modifier(OptionalRowFocus(binding: rowFocus, id: conversation.id))
    .modifier(OverlayRosterRowSelection(palette: palette, selected: selected))
    .modifier(OverlayRowHoverHighlight(palette: palette))
    .modifier(
      OverlayRosterMessageHint(
        conversation: conversation, palette: palette, textScale: textScale,
        emptyHint: String(localized: "View conversation without changing the microphone"),
        isOpen: selected, onOpen: onOpen)
    )
    .modifier(
      OverlayGestureFocusRing(
        focused: gestureFocused,
        shape: RoundedRectangle(cornerRadius: CSRadius.chip), palette: palette,
        targetID: conversation.id, onHover: onGestureHover)
    )
    .accessibilityHint(
      Text(verbatim: String(localized: "View conversation without changing the microphone"))
    )
    .accessibilityIdentifier("overlay-view-conversation-\(conversation.id)")
  }
}

private struct OverlayAgentMonitorBody<Header: View, Pinned: View, Content: View>: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let maximumHeight: CGFloat
  let palette: OverlayAppearancePalette
  var focusRevision: UInt64 = 0
  var focusedRowID: String? = nil
  var scrollTargetID: String? = nil
  var showsHeader = true
  @State private var headerHeight: CGFloat = 22
  @State private var pinnedHeight: CGFloat = 0
  @State private var contentHeight: CGFloat?
  @FocusState private var rowFocus: String?
  @ViewBuilder let header: Header
  let pinnedBuilder: (FocusState<String?>.Binding) -> Pinned
  let contentBuilder: (FocusState<String?>.Binding) -> Content

  init(
    maximumHeight: CGFloat, palette: OverlayAppearancePalette,
    focusRevision: UInt64 = 0, focusedRowID: String? = nil, scrollTargetID: String? = nil,
    showsHeader: Bool = true,
    @ViewBuilder header: () -> Header,
    @ViewBuilder pinned: @escaping (FocusState<String?>.Binding) -> Pinned,
    @ViewBuilder content: @escaping (FocusState<String?>.Binding) -> Content
  ) {
    self.maximumHeight = maximumHeight
    self.palette = palette
    self.focusRevision = focusRevision
    self.focusedRowID = focusedRowID
    self.scrollTargetID = scrollTargetID
    self.showsHeader = showsHeader
    self.header = header()
    pinnedBuilder = pinned
    contentBuilder = content
  }

  private var viewportHeight: CGFloat {
    OverlayAgentMonitorLayout.viewportHeight(
      maximumHeight: maximumHeight, headerHeight: showsHeader ? headerHeight : 0,
      pinnedHeight: pinnedHeight, contentHeight: contentHeight)
  }

  var body: some View {
    ChannelRosterContent(palette: palette) {
      VStack(alignment: .leading, spacing: 8) {
        if showsHeader {
          header
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              headerHeight = $0
            }
        }
        // The pinned card floats over the list like the conversation's label
        // over its messages: rows scroll under its glass instead of the card
        // sitting on a solid strip.
        ScrollViewReader { proxy in
          ScrollView(.vertical) {
            contentBuilder($rowFocus)
              .fixedSize(horizontal: false, vertical: true)
              .onGeometryChange(for: CGFloat.self) {
                $0.size.height
              } action: {
                contentHeight = $0
              }
              .csAutohidingScrollers()
          }
          // Match the conversation: retain the current geometry while rows
          // pass under the pinned card and window header, and stay sharp in
          // the gaps. The full-height column owns the final clipping boundary.
          .scrollClipDisabled()
          .contentMargins(.top, pinnedHeight + 8, for: .scrollContent)
          .frame(height: viewportHeight + pinnedHeight + 8)
          .accessibilityIdentifier("overlay-agent-monitor-scroll")
          .overlay(alignment: .top) {
            pinnedBuilder($rowFocus)
              .fixedSize(horizontal: false, vertical: true)
              .onGeometryChange(for: CGFloat.self) {
                $0.size.height
              } action: {
                pinnedHeight = $0
              }
              .accessibilityIdentifier("overlay-agent-monitor-pinned-mailboxes")
          }
          .clipped()
          .onChange(of: scrollTargetID) { _, target in
            guard let target else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: CSMotion.Tempo.hover)) {
              proxy.scrollTo(target, anchor: .center)
            }
          }
        }
      }
    }
    // With keyboard navigation on (System Settings › Keyboard) every row is
    // focusable, and the system ring stayed on "0 · All", the first row, while
    // clicks moved the selection bar: two marks naming two rows, and a message
    // typed under the ring went to the bar's agent (Maciej, 2026-10-19, div0).
    // Focus entering the roster lands on the open conversation, and a focused
    // row follows the selection.
    .defaultFocus($rowFocus, focusedRowID)
    .onChange(of: focusRevision) { _, _ in
      rowFocus = focusedRowID
    }
    .onChange(of: focusedRowID) { _, id in
      if rowFocus != nil, let id { rowFocus = id }
    }
  }
}

/// Measured header and pinned mailboxes consume space before the scrolling agents.
enum OverlayAgentMonitorLayout {
  static func viewportHeight(
    maximumHeight: CGFloat, headerHeight: CGFloat, pinnedHeight: CGFloat, contentHeight: CGFloat?
  ) -> CGFloat {
    let available = max(0, maximumHeight - headerHeight - pinnedHeight - 16 - 16)
    return min(contentHeight ?? available, available)
  }
}

/// A status message on the bar and in the agents roster (round 5 decision
/// (a), 2026-11-07): the words in the text ink like every other text, the
/// meaning's colour only on the icon before them. The icon is a filled
/// system symbol in the error red or the warning orange with its mark ("!")
/// in a dark ink, as macOS draws its warnings: the red and the orange alone
/// stay under the 3:1 icon floor on the light sheets (red 2.4:1 on
/// travertine), the dark mark on its fill clears it in both looks.
struct OverlayStatusNotice: View {
  enum Severity: Equatable {
    case error
    case warning

    var symbol: String {
      switch self {
      case .error: "minus.circle.fill"
      case .warning: "minus.circle.fill"
      }
    }
  }

  let text: Text
  let severity: Severity
  let palette: OverlayAppearancePalette
  let size: CGFloat
  var weight: Font.Weight = .regular

  /// The ink of the words, for every severity.
  static func textInk(_ palette: OverlayAppearancePalette) -> OverlayColorToken {
    palette.primaryText
  }

  /// The icon's mark ("!"): the dark one of the palette's inks in both
  /// looks (the text ink in light, the sheet in dark), as the system's
  /// warning draws a dark mark on its bright fill.
  static func markInk(_ palette: OverlayAppearancePalette) -> OverlayColorToken {
    palette.appearance == .dark ? palette.desktopBackground : palette.primaryText
  }

  /// The icon's fill: the meaning's colour.
  static func fill(_ severity: Severity, _ palette: OverlayAppearancePalette) -> OverlayColorToken {
    severity == .error ? palette.errorStatus : palette.processingStatus
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      icon
        .font(.system(size: size * 0.9, weight: .semibold))
        .accessibilityHidden(true)
      text
        .font(.system(size: size, weight: weight))
        .foregroundStyle(Self.textInk(palette).color)
    }
    .accessibilityElement(children: .combine)
  }

  private var icon: some View {
    Image(systemName: severity.symbol)
      .symbolRenderingMode(.palette)
      .foregroundStyle(Self.markInk(palette).color, Self.fill(severity, palette).color)
  }
}

import AppKit
import SwiftUI

enum StreamScrollFollowAction: Equatable {
  case none
  case scrollToLiveEdge
}

/// Operator-facing chat column density. Persisted via `ChatLayoutPolicy.defaultsKey`.
///
/// Plan P0-1: Standard / Wide / Full width with remembered choice. Width still
/// derives from the viewport (not a static pt constant); the mode only changes
/// how aggressively the column fills available space and when the prose cap
/// kicks in so code fences / tables can claim room on wide monitors.
///
/// The raw values are the persisted preference and stay as they are; only the
/// operator-facing labels were renamed (Founder brief, round 18, 2026-10-10).
enum ChatWidthMode: String, CaseIterable, Identifiable {
  case comfortable
  case wide
  case full

  var id: String { rawValue }

  var label: String {
    switch self {
    case .comfortable: return String(localized: "Standard", comment: "Conversation width")
    case .wide: return String(localized: "Wide", comment: "Conversation width")
    case .full:
      return String(localized: "Full width", comment: "Conversation width: the whole column")
    }
  }

  /// You-bubble share of usable width (chat-style trailing bubble).
  var youFraction: CGFloat {
    switch self {
    case .comfortable: return 0.58
    case .wide: return 0.72
    case .full: return 0.88
    }
  }

  /// Soft upper bound for leading (assistant/tool) prose. `nil` = fill usable.
  var proseComfortCap: CGFloat? {
    switch self {
    case .comfortable: return 720
    case .wide: return 920
    case .full: return nil
    }
  }

  static func resolve(_ raw: String) -> ChatWidthMode {
    ChatWidthMode(rawValue: raw) ?? .wide
  }

  /// The mode a quick toggle moves to: Standard → Wide → Full width → Standard.
  var next: ChatWidthMode {
    let all = Self.allCases
    let index = all.firstIndex(of: self) ?? 0
    return all[(index + 1) % all.count]
  }
}

/// Container-relative bubble widths for AgentChat.
///
/// Wave 8ccf141a raised fixed caps (510→760 / ~900) but left a middle column on
/// wide windows. Plan step 1 wants width from the *viewport*, not a static pt
/// constant: You stays a readable bubble; assistant/tool use the full usable
/// column (subject to `ChatWidthMode`) so code fences and tables stop clipping.
enum ChatLayoutPolicy {
  /// `UserDefaults` / `@AppStorage` key for the operator width preference.
  static let defaultsKey = "codescribe.chatWidthMode"
  /// Padding applied by `MessageList` around the LazyVStack, on every edge.
  static let listPadding: CGFloat = 20
  /// Vertical gap between the LazyVStack's children.
  static let turnSpacing: CGFloat = 16
  /// Invisible last child the follow-tail scroll targets.
  static let liveEdgeAnchorHeight: CGFloat = 1
  /// Minimum readable bubble width on a narrow window.
  static let minimumReadable: CGFloat = 280
  /// Default mode when the preference is missing or unknown.
  static let defaultMode: ChatWidthMode = .wide

  /// Usable content width after list padding (both sides).
  static func contentWidth(for containerWidth: CGFloat) -> CGFloat {
    max(0, containerWidth - listPadding * 2)
  }

  /// Max width for a You bubble given the scroll viewport width.
  static func youBubbleMaxWidth(
    containerWidth: CGFloat,
    mode: ChatWidthMode = defaultMode
  ) -> CGFloat {
    let usable = contentWidth(for: containerWidth)
    guard usable > 0 else { return minimumReadable }
    let proportional = usable * mode.youFraction
    return max(minimumReadable, min(usable, proportional))
  }

  /// Max width for assistant / tool turns. Fills the column up to the mode's
  /// prose comfort cap (Full has no cap) so ultrawide windows do not produce
  /// unreadable body lines while still giving code/tables more room than the
  /// old 900pt hard cap on typical laptop widths.
  static func leadingColumnMaxWidth(
    containerWidth: CGFloat,
    mode: ChatWidthMode = defaultMode
  ) -> CGFloat {
    let usable = contentWidth(for: containerWidth)
    guard usable > 0 else { return minimumReadable }
    guard let cap = mode.proseComfortCap else {
      return max(minimumReadable, usable)
    }
    return max(minimumReadable, min(usable, cap))
  }

  /// Hard ceiling for any turn's laid-out width inside the scroll document.
  /// Prevents a single long unbreakable token (or a mis-parsed wire dump)
  /// from growing the ScrollView's content width past the viewport — the
  /// class of bug that floats glyphs like `)"` outside the Agent window.
  static func documentWidth(for containerWidth: CGFloat) -> CGFloat {
    max(minimumReadable, containerWidth > 0 ? containerWidth : minimumReadable)
  }

  /// Height the no-turns block may claim so the scroll document lands exactly
  /// on the viewport height and an empty thread cannot scroll.
  ///
  /// Besides the empty-state block the document also carries the list padding
  /// on both edges, the live-edge anchor and the one stack gap above it.
  /// Reserving `viewportHeight - 2 * listPadding` therefore overshot the
  /// viewport by that gap plus the anchor, which is what painted a scrollbar
  /// on a thread with no messages (Founder brief, round 18, 2026-10-10).
  static func emptyStateHeight(viewportHeight: CGFloat) -> CGFloat {
    max(0, viewportHeight - listPadding * 2 - turnSpacing - liveEdgeAnchorHeight)
  }
}

/// Render disposition for one bubble's text (bolączka #3 residual, hang report
/// 2026-08-04): SwiftUI's shared `SelectionOverlay` livelocks the main thread
/// over unbounded transcript text, so a bubble past `OversizedBubblePolicy
/// .inlineUTF8Cap` must degrade to a head preview whose full text lives in a
/// contained text view with its own selection — never under the list-wide
/// `.textSelection(.enabled)`.
enum BubbleTextDisposition: Equatable {
  /// Full text inline, sharing the list selection surface.
  case inline
  /// Oversized: render only the first `headUTF8` bytes inline; full text
  /// behind an explicit reveal in a selection-contained view.
  case headPreview(headUTF8: Int)

  /// Whether this bubble's text participates in the list-wide selection
  /// overlay — the mechanism the 2026-08-04 hang livelocked on.
  var sharesListSelectionOverlay: Bool {
    switch self {
    case .inline: return true
    case .headPreview: return false
    }
  }
}

enum OversizedBubblePolicy {
  /// UTF-8 length past which a bubble stops rendering inline. 64 KiB: four
  /// times the agent tool-output spill limit, well below the 100k paste that
  /// reproduced the livelock.
  static let inlineUTF8Cap = 65_536
  /// UTF-8 length of the head shown inline for an oversized bubble.
  static let headPreviewUTF8 = 16_384

  static func disposition(utf8Count: Int) -> BubbleTextDisposition {
    utf8Count <= inlineUTF8Cap
      ? .inline
      : .headPreview(headUTF8: headPreviewUTF8)
  }
}

/// Explicit state machine for the message viewport. Content growth is allowed
/// to move the viewport only while the operator is following the live edge.
struct StreamScrollFollowState: Equatable {
  enum Event: Equatable {
    case contentChanged
    case userScrollBegan
    case userViewportChanged(isAtLiveEdge: Bool)
    case userScrollEnded(isAtLiveEdge: Bool)
    case jumpToCurrent
    case threadChanged
    case streamFinished
  }

  private(set) var followingLive = true
  var showsJumpToCurrent: Bool { !followingLive }

  mutating func handle(_ event: Event) -> StreamScrollFollowAction {
    switch event {
    case .contentChanged:
      return followingLive ? .scrollToLiveEdge : .none
    case .userScrollBegan:
      followingLive = false
      return .none
    case .userViewportChanged:
      // Geometry changes during an active gesture may still report the
      // old live-edge position. Never let that stale signal steal the
      // viewport back from the operator.
      return .none
    case .userScrollEnded(let isAtLiveEdge):
      followingLive = isAtLiveEdge
      return .none
    case .jumpToCurrent, .threadChanged:
      followingLive = true
      return .scrollToLiveEdge
    case .streamFinished:
      return .none
    }
  }
}

/// Scrolling turn list: You (terracotta bubble, right) · Tool activity
/// (DisclosureGroup, mono) · Assistant (amber "reasoned · Xs" chip + body,
/// last turn streams with a blink caret). Auto-scrolls to the newest turn.
struct MessageList: View {
  let threadID: UUID
  let messages: [ChatMessage]
  /// Flips a bubble between raw mono and rich markdown. State lives in the
  /// store (per-message `renderMode`), never in this view.
  var speechUnavailableReason: String? = String(localized: "Speech engine is unavailable.")
  var speakingMessageID: UUID?
  var onSpeak: (ChatMessage) -> Void = { _ in }
  var onStopSpeaking: () -> Void = {}
  var onToggleRenderMode: (UUID) -> Void = { _ in }

  /// Follow-tail with pause-on-scroll (the overlay transcript pattern): auto-scroll
  /// to the newest turn only while the user is already at the bottom. Scrolling up
  /// during a stream pauses the follow; returning to the bottom resumes it, so the
  /// view stops fighting the user's manual scroll on a long streamed message.
  @State private var followState = StreamScrollFollowState()
  /// Hang guard (2026-08-04 livelock): LazyVStack pays O(items) layout phases
  /// per view-graph transaction, so an unbounded multi-hour thread eventually
  /// outruns the run loop even with healthy per-item costs. Only the newest
  /// window renders; "Show earlier" pages the history in on demand.
  @State private var visibleTurnBudget = MessageList.turnWindow
  /// Operator width density — shared with the header picker via `@AppStorage`.
  @AppStorage(ChatLayoutPolicy.defaultsKey) private var widthModeRaw = ChatLayoutPolicy.defaultMode
    .rawValue
  private let scrollSpace = "chatMessageScroll"
  private let bottomAnchor = "chatMessageBottom"

  private var widthMode: ChatWidthMode { ChatWidthMode.resolve(widthModeRaw) }

  /// Newest turns per page of the render window (`visibleTurnBudget` grows by
  /// this step on every "Show earlier"). Sized so a normal working session
  /// never sees the affordance while a 49-hour thread stays bounded.
  static let turnWindow = 120

  /// The rendered slice: newest `visibleTurnBudget` turns.
  private var visibleMessages: ArraySlice<ChatMessage> {
    messages.suffix(visibleTurnBudget)
  }

  private var hiddenTurnCount: Int {
    max(0, messages.count - visibleTurnBudget)
  }

  var body: some View {
    GeometryReader { viewport in
      let containerWidth = viewport.size.width
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: ChatLayoutPolicy.turnSpacing) {
            if hiddenTurnCount > 0 {
              ShowEarlierButton(hiddenCount: hiddenTurnCount) {
                visibleTurnBudget += Self.turnWindow
              }
            }
            if messages.isEmpty {
              // Centered in the visible viewport, not pinned under the chrome:
              // the composer below is the only other point of gravity. The
              // height accounts for everything else inside the document, so
              // the empty thread fills the viewport without scrolling it.
              // Horizontally it shares the turns' geometry: the same list
              // padding, centered in the conversation column (beside an open
              // context panel too), wrapping on the Agent turns' measure.
              AgentEmptyThread()
                .frame(
                  maxWidth: ChatLayoutPolicy.leadingColumnMaxWidth(
                    containerWidth: containerWidth, mode: widthMode)
                )
                .frame(
                  maxWidth: .infinity,
                  minHeight: ChatLayoutPolicy.emptyStateHeight(
                    viewportHeight: viewport.size.height),
                  alignment: .center
                )
            }
            let dayBreaks = Self.dayBreaks(in: visibleMessages)
            ForEach(visibleMessages) { message in
              VStack(spacing: ChatLayoutPolicy.turnSpacing) {
                if let day = dayBreaks[message.id] {
                  MessageDaySeparator(date: day)
                }
                turn(message, containerWidth: containerWidth, mode: widthMode)
                  .frame(maxWidth: .infinity, alignment: alignment(message.role))
              }
              .id(message.id)
            }
            Color.clear
              .frame(height: ChatLayoutPolicy.liveEdgeAnchorHeight)
              .id(bottomAnchor)
          }
          // Pin the document to the viewport width so a single
          // long-line bubble cannot widen the scroll content and
          // paint outside the Agent window chrome (R1 collapse).
          .frame(
            maxWidth: ChatLayoutPolicy.documentWidth(for: containerWidth),
            alignment: .topLeading
          )
          .padding(ChatLayoutPolicy.listPadding)
          .clipped()
          .background(
            GeometryReader { content in
              Color.clear.preference(
                key: ChatBottomKey.self,
                value: content.frame(in: .named(scrollSpace)).maxY
              )
            }
          )
          // Lives inside the document view so `enclosingScrollView`
          // resolves to this message list rather than an outer pane.
          .background(
            ChatLiveScrollObserver { event in
              _ = followState.handle(event)
            }
          )
          .csAutohidingScrollers()
        }
        .scrollContentBackground(.hidden)
        // The document height is exact (see `emptyStateHeight`), so this only
        // absorbs sub-point layout rounding: a content height that fits never
        // rubber-bands. It is not the fix for the empty-thread scrollbar.
        .scrollBounceBehavior(.basedOnSize)
        // NO list-wide `.textSelection(.enabled)` here — the shared
        // SelectionOverlay spanning the whole LazyVStack is the exact
        // mechanism the 2026-08-04 livelock spun on (every view-graph
        // flush re-walked the full transcript's selection geometry).
        // Selection lives per body instead: MarkdownText root, RawText,
        // tool rows, reasoning and context chips all enable it locally,
        // so drag-select + Cmd+C keep working inside any bubble.
        .onPreferenceChange(ChatBottomKey.self) { contentBottom in
          let isAtLiveEdge = Self.followTailAfterScroll(
            contentBottom: contentBottom,
            viewportHeight: viewport.size.height
          )
          _ = followState.handle(.userViewportChanged(isAtLiveEdge: isAtLiveEdge))
        }
        .onChange(of: Self.tailSignature(messages)) { _, _ in
          perform(followState.handle(.contentChanged), with: proxy, animated: false)
        }
        .onChange(of: messages.last?.isStreaming == true) { wasStreaming, isStreaming in
          if wasStreaming, !isStreaming {
            _ = followState.handle(.streamFinished)
          }
        }
        .onChange(of: threadID) { _, _ in
          // A fresh thread starts back at the bounded window; an
          // expanded budget must not leak across conversations.
          visibleTurnBudget = Self.turnWindow
          perform(followState.handle(.threadChanged), with: proxy)
        }
        .onAppear {
          perform(.scrollToLiveEdge, with: proxy, animated: false)
        }
        .overlay(alignment: .bottom) {
          let pillVisible = followState.showsJumpToCurrent
          ZStack {
            if pillVisible {
              JumpToCurrentButton {
                perform(followState.handle(.jumpToCurrent), with: proxy)
              }
              .padding(.bottom, 10)
              .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
          }
          .animation(.easeOut(duration: CSMotion.Tempo.hover), value: pillVisible)
        }
      }
    }
    // The visible region names the space, not the scroll view: the scroll
    // view runs beneath the toolbar and the composer bar, while this reader
    // stays inside them. The live edge is then the reader's bottom, and the
    // follow-tail test keeps comparing against `viewport.size.height`.
    .coordinateSpace(name: scrollSpace)
  }

  private func perform(
    _ action: StreamScrollFollowAction,
    with proxy: ScrollViewProxy,
    animated: Bool = true
  ) {
    guard action == .scrollToLiveEdge else { return }
    if animated {
      withAnimation(.easeOut(duration: CSMotion.Tempo.hover)) {
        proxy.scrollTo(bottomAnchor, anchor: .bottom)
      }
    } else {
      proxy.scrollTo(bottomAnchor, anchor: .bottom)
    }
  }

  // MARK: Pure scroll/pill logic (XCTest-covered, see MessageListFollowTailTests)

  /// At-bottom decision: the content's bottom edge sits within `slack` of the
  /// viewport's bottom. Drives follow on/off from the scroll preference.
  static func followTailAfterScroll(
    contentBottom: CGFloat, viewportHeight: CGFloat,
    slack: CGFloat = 40
  ) -> Bool {
    contentBottom <= viewportHeight + slack
  }

  /// Changes whenever a new turn lands or the streaming tail grows — the
  /// auto-scroll trigger. Deliberately cheap for the per-delta hot path:
  /// `utf8.count` is O(1) on native strings (grapheme `count` walks the whole
  /// text — 100k steps per tick on a large pasted turn), only the last two
  /// turns matter (the tool row + the streaming bubble; `messages.count`
  /// catches insertions), and no tool detail strings are concatenated.
  /// `renderMode` is excluded on purpose: a raw↔rich flip must not scroll.
  static func tailSignature(_ messages: [ChatMessage]) -> String {
    var signature = "\(messages.count)"
    for message in messages.suffix(2) {
      let running = message.toolLines.lazy.filter { $0.state == .running }.count
      signature +=
        "|\(message.id)-\(message.text.utf8.count)"
        + "-\(message.reasoning.utf8.count)-\(message.toolLines.count)-\(running)"
    }
    return signature
  }

  /// Turns that open a new calendar day, keyed to that day. The full date
  /// lives in one separator above such a turn instead of in every bubble;
  /// a turn without a time neither starts nor breaks a day.
  nonisolated static func dayBreaks(
    in messages: some Collection<ChatMessage>,
    calendar: Calendar = .autoupdatingCurrent
  ) -> [UUID: Date] {
    var breaks: [UUID: Date] = [:]
    var previous: Date?
    for message in messages {
      guard let current = message.timestamp else { continue }
      if MessageTimestamp.startsNewDay(previous: previous, current: current, calendar: calendar) {
        breaks[message.id] = current
      }
      previous = current
    }
    return breaks
  }

  private func alignment(_ role: ChatRole) -> Alignment {
    role == .you ? .trailing : .leading
  }

  @ViewBuilder
  private func turn(
    _ message: ChatMessage,
    containerWidth: CGFloat,
    mode: ChatWidthMode
  ) -> some View {
    switch message.role {
    case .you:
      YouTurn(message: message, containerWidth: containerWidth, mode: mode)
    case .tool:
      ToolTurn(message: message, containerWidth: containerWidth, mode: mode)
    case .assistant:
      AssistantTurn(
        message: message,
        containerWidth: containerWidth,
        mode: mode,
        onToggleRenderMode: onToggleRenderMode,
        speechUnavailableReason: speechUnavailableReason,
        speakingMessageID: speakingMessageID,
        onSpeak: onSpeak,
        onStopSpeaking: onStopSpeaking
      )
    }
  }
}

private let agentEmptyThreadTitle = String(
  localized: "What are we doing today?",
  comment: "Headline of a conversation with no turns yet")
private let agentEmptyThreadDetail = String(
  localized: "Write or dictate a message to start the conversation.")

/// Quiet first screen for a thread that has no turns yet: one calm voice
/// glyph, one question, one line about typing or dictating. The conversation
/// header already names the thread, so the headline does not repeat the title
/// (Founder brief 2026-10-10). No starter prompts — Codescribe is not an
/// assistant for everything (Founder review, round 4: no starter buttons, no
/// "Summarize conversation", no memory or tool promises).
private struct AgentEmptyThread: View {
  var body: some View {
    VStack(spacing: 10) {
      Image(systemName: "waveform")
        .font(.system(size: 24, weight: .medium))
        .foregroundStyle(CSColor.textTertiary)
      Text(agentEmptyThreadTitle)
        .font(CSFont.ui(16, .semibold))
        .foregroundStyle(Color.primary)
        .padding(.top, 2)
      Text(agentEmptyThreadDetail)
        .font(CSFont.ui(13, .regular))
        .foregroundStyle(CSColor.secondaryInk)
        .fixedSize(horizontal: false, vertical: true)
    }
    .multilineTextAlignment(.center)
    .accessibilityElement(children: .combine)
  }
}

/// Top-of-list pager for the bounded render window: names how much history is
/// folded away and loads one more window per click. Deliberately a plain row,
/// not infinite scroll — paging must stay an explicit operator action so the
/// hang guard cannot be defeated by an idle scroll position.
struct ShowEarlierButton: View {
  let hiddenCount: Int
  /// Turns one click renders; the overlay conversation pages a smaller window.
  let window: Int
  let action: () -> Void
  @State private var hovering = false

  init(hiddenCount: Int, window: Int = MessageList.turnWindow, action: @escaping () -> Void) {
    self.hiddenCount = hiddenCount
    self.window = window
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        CSIconView(
          icon: .chevronRight, size: 8, weight: .semibold,
          color: CSColor.textTertiary)
        Text("Show earlier · \(hiddenCount) turns")
          .font(CSFont.ui(11, .medium))
          .foregroundStyle(hovering ? Color.primary : CSColor.textTertiary)
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 6)
      .background(Color.primary.opacity(CSAlpha.subtle))
      .overlay(
        Capsule(style: .continuous)
          .strokeBorder(Color.primary.opacity(CSAlpha.line), lineWidth: 1)
      )
      .clipShape(Capsule(style: .continuous))
      .contentShape(Rectangle())
    }
    .csFocusRing(cornerRadius: CSRadius.window)
    .onHover { hovering = $0 }
    .accessibilityLabel("Show earlier messages")
    .help("Render the previous \(window) turns")
  }
}

/// Floating return affordance. It remains available after a stream settles:
/// finishing generation never takes the operator's chosen reading position.
struct JumpToCurrentButton: View {
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        CSIconView(
          icon: .chevronDown, size: 9, weight: .semibold,
          color: CSColor.chromeAccent)
        Text("Current")
          .font(CSFont.ui(11, .medium))
          .foregroundStyle(hovering ? Color.primary : CSColor.secondaryInk)
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 6)
      .background(CSColor.controlFill)
      .overlay(
        Capsule(style: .continuous)
          .strokeBorder(Color.primary.opacity(CSAlpha.stroke), lineWidth: 1)
      )
      .clipShape(Capsule(style: .continuous))
    }
    .csFocusRing(cornerRadius: CSRadius.window)
    .onHover { hovering = $0 }
    .accessibilityLabel("Jump to current")
    .help("Jump to the current reply")
  }
}

/// Carries the message list content's bottom-edge Y (in the scroll's coordinate
/// space) up to the follow-tail detector. Mirrors the overlay transcript's key.
private struct ChatBottomKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
    value = nextValue()
  }
}

/// macOS 14-compatible user-intent detector. SwiftUI's geometry preference
/// reports position but cannot distinguish a wheel/trackpad/scrollbar gesture
/// from `ScrollViewProxy.scrollTo`; AppKit live-scroll notifications can.
@MainActor
struct ChatLiveScrollObserver: NSViewRepresentable {
  let onEvent: (StreamScrollFollowState.Event) -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(onEvent: onEvent)
  }

  func makeNSView(context: Context) -> AttachmentView {
    let view = AttachmentView()
    view.onAttach = { [weak coordinator = context.coordinator] scrollView in
      coordinator?.attach(to: scrollView)
    }
    return view
  }

  func updateNSView(_ nsView: AttachmentView, context: Context) {
    context.coordinator.onEvent = onEvent
    nsView.attachWhenReady()
  }

  static func dismantleNSView(_ nsView: AttachmentView, coordinator: Coordinator) {
    coordinator.detach()
  }

  @MainActor
  final class AttachmentView: NSView {
    var onAttach: ((NSScrollView) -> Void)?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      attachWhenReady()
    }

    func attachWhenReady() {
      Task { @MainActor [weak self] in
        await Task.yield()
        guard let self, let scrollView = enclosingScrollView else { return }
        onAttach?(scrollView)
      }
    }
  }

  @MainActor
  final class Coordinator {
    var onEvent: (StreamScrollFollowState.Event) -> Void
    private weak var scrollView: NSScrollView?
    private var scrollObservers: [NSObjectProtocol] = []
    private var liveScrollInProgress = false

    init(onEvent: @escaping (StreamScrollFollowState.Event) -> Void) {
      self.onEvent = onEvent
    }

    func attach(to scrollView: NSScrollView) {
      guard self.scrollView !== scrollView else { return }
      detach()
      self.scrollView = scrollView
      let center = NotificationCenter.default
      scrollObservers = [
        center.addObserver(
          forName: NSScrollView.willStartLiveScrollNotification,
          object: scrollView,
          queue: nil
        ) { [weak self] _ in
          MainActor.assumeIsolated {
            guard let self else { return }
            self.liveScrollInProgress = true
            self.onEvent(.userScrollBegan)
          }
        },
        center.addObserver(
          forName: NSScrollView.didLiveScrollNotification,
          object: scrollView,
          queue: nil
        ) { [weak self] _ in
          MainActor.assumeIsolated {
            guard let self else { return }
            self.reportViewport(asScrollEnd: !self.liveScrollInProgress)
          }
        },
        center.addObserver(
          forName: NSScrollView.didEndLiveScrollNotification,
          object: scrollView,
          queue: nil
        ) { [weak self] _ in
          MainActor.assumeIsolated {
            guard let self else { return }
            self.liveScrollInProgress = false
            self.reportViewport(asScrollEnd: true)
          }
        },
      ]
    }

    func detach() {
      for observer in scrollObservers { NotificationCenter.default.removeObserver(observer) }
      scrollObservers.removeAll()
      scrollView = nil
      liveScrollInProgress = false
    }

    private func reportViewport(asScrollEnd: Bool = false) {
      guard let scrollView, let documentView = scrollView.documentView else { return }
      let visibleBottom = scrollView.contentView.documentVisibleRect.maxY
      let distanceFromLiveEdge = documentView.bounds.maxY - visibleBottom
      let isAtLiveEdge = distanceFromLiveEdge <= 40
      onEvent(
        asScrollEnd
          ? .userScrollEnded(isAtLiveEdge: isAtLiveEdge)
          : .userViewportChanged(isAtLiveEdge: isAtLiveEdge))
    }
  }
}

// MARK: - You

private struct YouTurn: View {
  let message: ChatMessage
  let containerWidth: CGFloat
  let mode: ChatWidthMode

  /// Copies the raw prompt text; for a text-less image turn falls back to the
  /// attachment filenames so the button still does something useful.
  private var copyText: String {
    message.text.isEmpty
      ? message.attachments.map(\.name).joined(separator: "\n")
      : message.text
  }

  private var hasContext: Bool {
    message.contextSelection != nil || message.contextApp != nil
  }

  var body: some View {
    VStack(alignment: .trailing, spacing: 5) {
      VStack(alignment: .leading, spacing: 9) {
        HStack(spacing: 8) {
          Text("You")
          Spacer(minLength: 8)
          MessageTimestampLabel(date: message.timestamp, compact: true)
        }
        .font(CSFont.mono(10, .medium))
        .foregroundStyle(CSColor.secondaryInk)
        if !message.attachments.isEmpty {
          WrapLayout(spacing: 6) {
            ForEach(message.attachments) { AttachmentChip(attachment: $0) }
          }
        }
        if !message.text.isEmpty {
          // Oversized paste (bolączka #3): fold above the display
          // budget so the list's selection overlay never carries the
          // whole payload. Copy above still exports the full text.
          if OversizedBubblePolicy.isOversized(message.text) {
            OversizedMessageBody(fullText: message.text) { head in
              MarkdownText(raw: head, bodyColor: ChatPalette.nameActive)
            }
          } else {
            MarkdownText(raw: message.text, bodyColor: ChatPalette.nameActive)
          }
        }
        if hasContext {
          ContextChip(
            selection: message.contextSelection,
            app: message.contextApp
          )
        }
        // Actions sit in one quiet row at the bubble's bottom-leading edge,
        // the same place as on Agent turns.
        MessageActionRow {
          CopyMessageButton(text: copyText)
        }
      }
      .padding(.horizontal, 15)
      .padding(.vertical, 12)
      // Calm surface, not an alarm plate (U17): the bubble sits on the
      // shared raised surface with a neutral separator edge.
      .background(Color.primary.opacity(CSAlpha.fill))
      .overlay(
        UnevenRoundedRectangle(
          topLeadingRadius: CSRadius.card, bottomLeadingRadius: CSRadius.card,
          bottomTrailingRadius: 4, topTrailingRadius: CSRadius.card,
          style: .continuous
        )
        .strokeBorder(CSColor.hairline(CSAlpha.line), lineWidth: 1)
      )
      .clipShape(
        UnevenRoundedRectangle(
          topLeadingRadius: CSRadius.card, bottomLeadingRadius: CSRadius.card,
          bottomTrailingRadius: 4, topTrailingRadius: CSRadius.card,
          style: .continuous
        )
      )
      .contextMenu {
        CopyButton(text: message.text)
        if let wire = message.wireText {
          // Debug affordance: the exact prompt the model received,
          // skeleton and all.
          Button("Copy full prompt") {
            // Diagnostic payload, not a content copy: preserve it verbatim.
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(wire, forType: .string)
          }
        }
      }
      // Clip the chrome so markdown/code/selection never paints past the
      // rounded bubble into the window chrome (R1 `)"` fragment class).
      .clipped()
    }
    .frame(
      maxWidth: ChatLayoutPolicy.youBubbleMaxWidth(
        containerWidth: containerWidth,
        mode: mode
      ),
      alignment: .trailing
    )
    .clipped()
  }
}

/// Collapsed "context ▸" disclosure inside the You bubble: reveals the selection
/// and frontmost app that rode along with an assistive voice turn. Collapsed by
/// default so the bubble reads as just the spoken instruction.
private struct ContextChip: View {
  let selection: String?
  let app: String?
  @Environment(\.colorScheme) private var colorScheme
  @State private var expanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        withAnimation(.easeOut(duration: CSMotion.Tempo.hover)) { expanded.toggle() }
      } label: {
        HStack(spacing: 4) {
          CSIconView(
            icon: expanded ? .chevronDown : .chevronRight,
            size: 8,
            weight: .semibold
          )
          Text("context")
            .font(CSFont.mono(10, .medium))
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .conversationActionHover(
        restingColor: OverlayAppearancePalette.resolve(colorScheme).mutedText.color,
        hoverColor: OverlayAppearancePalette.resolve(colorScheme).primaryText.color
      )
      .accessibilityHint(Text("Selection and app captured with this voice turn"))

      if expanded {
        VStack(alignment: .leading, spacing: 5) {
          if let app {
            Text("app · \(app)")
              .font(CSFont.mono(11, .medium))
              .foregroundStyle(CSColor.secondaryInk)
          }
          if let selection {
            // Huge pasted selections (legacy assistive wires) must
            // not expand the You bubble unboundedly — fold them
            // through the same oversized policy as message bodies.
            Group {
              if OversizedBubblePolicy.isOversized(selection) {
                OversizedMessageBody(fullText: selection) { head in
                  Text(head)
                    .font(CSFont.mono(11))
                    .foregroundStyle(Color.primary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
              } else {
                Text(selection)
                  .font(CSFont.mono(11))
                  .foregroundStyle(Color.primary)
                  .textSelection(.enabled)
                  .lineSpacing(3)
                  .fixedSize(horizontal: false, vertical: true)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
            }
            .padding(8)
            .background(Color.primary.opacity(CSAlpha.fill))
            .clipShape(RoundedRectangle(cornerRadius: CSRadius.input, style: .continuous))
            .clipped()
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .clipped()
  }
}

/// Attachment chip for a sent You turn — mirrors the composer's staged-chip
/// style (icon/thumbnail + mono filename), minus the remove button. Shows a
/// small inline thumbnail when the source image still loads; otherwise falls
/// back to a photo glyph. Loaded once on appear so scrolling doesn't re-decode.
/// Click opens an in-app preview sheet (metadata + zoom + Reveal/Copy path);
/// restored turns with a nil URL surface an honest missing-asset state.
struct AttachmentChip: View {
  let attachment: MessageAttachment
  var onAnnotated: ((URL, URL) -> Void)? = nil
  @Environment(\.colorScheme) private var colorScheme
  @State private var thumbnail: NSImage?
  @State private var showPreview = false

  var body: some View {
    Button {
      if AttachmentPreviewPresentation.usesWindow() {
        let annotate = onAnnotated
        AttachmentPreviewWindowController.present(
          attachment,
          onAnnotated: annotate.map { handler in
            { current, annotated in
              handler(current, annotated)
              thumbnail = NSImage(contentsOf: annotated) ?? NSImage(contentsOf: current)
            }
          })
      } else {
        showPreview = true
      }
    } label: {
      HStack(spacing: 6) {
        if let thumbnail {
          Image(nsImage: thumbnail)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: 18, height: 18)
            .clipShape(RoundedRectangle(cornerRadius: CSRadius.chip, style: .continuous))
        } else {
          CSIconView(icon: .photo, size: 11)
        }
        Text(attachment.name)
          .font(CSFont.ui(11, .medium))
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(maxWidth: 160)
      }
      .padding(.horizontal, 9)
      .padding(.vertical, 5)
      .background(Color.primary.opacity(CSAlpha.fill))
      .overlay(
        Capsule(style: .continuous)
          .strokeBorder(Color.primary.opacity(CSAlpha.line), lineWidth: 1)
      )
      .clipShape(Capsule(style: .continuous))
    }
    .buttonStyle(.plain)
    .conversationActionHover(
      restingColor: OverlayAppearancePalette.resolve(colorScheme).mutedText.color,
      hoverColor: OverlayAppearancePalette.resolve(colorScheme).primaryText.color
    )
    .accessibilityHint(
      attachment.url == nil
        ? Text("Preview attachment (original file may be missing)")
        : Text("Preview attachment")
    )
    .onAppear {
      if thumbnail == nil, let url = attachment.url {
        thumbnail = NSImage(contentsOf: url)
      }
    }
    .sheet(isPresented: $showPreview) {
      let annotate = onAnnotated
      AttachmentPreviewSheet(
        attachment: attachment,
        onAnnotated: annotate.map { handler in
          { annotated in
            guard let current = attachment.url else { return }
            handler(current, annotated)
            thumbnail = NSImage(contentsOf: annotated) ?? NSImage(contentsOf: current)
          }
        })
    }
  }
}

/// In-app attachment inspector: image zoom when bytes still load, honest
/// fallback when the source path is gone (restored threads), plus Reveal in
/// Finder / Copy path / Open with default app.
struct AttachmentPreviewSheet: View {
  /// Margin between the image and the card's rounded edge. At least the card
  /// radius, so an image's own corners (overlay screenshots carry 22 pt ones)
  /// never meet the card's corner arc and show a wedge of card under them.
  static let imageInset: CGFloat = 14
  /// Upper bound on inline UTF-8 text preview bytes so huge logs stay responsive.
  static let maxTextPreviewBytes = 262_144

  private static let textExtensions: Set<String> = [
    "txt", "md", "markdown", "json", "jsonl", "toml", "yaml", "yml",
    "log", "swift", "rs", "py", "sh", "zsh", "bash", "js", "ts", "tsx",
    "jsx", "html", "css", "xml", "csv", "diff", "patch", "sql", "c",
    "h", "cpp", "hpp", "m", "mm", "go", "rb", "java", "kt", "ini", "conf", "env",
  ]

  let attachment: MessageAttachment
  var onRemove: (() -> Void)? = nil
  /// Set when the preview is its own window; a sheet closes through `dismiss`.
  var onClose: (() -> Void)? = nil
  /// Receives the annotated copy written by Markup. Markup is offered only
  /// when this is set: a staged attachment can be repointed, a sent one not.
  var onAnnotated: ((URL) -> Void)? = nil
  @Environment(\.dismiss) private var dismiss
  @State private var image: NSImage?
  @State private var textPreview: String?
  /// Nil follows the window's available image area; a slider move owns zoom.
  @State private var zoom: CGFloat?
  @State private var magnifyStartZoom: CGFloat?
  @State private var imageViewport: CGSize = .zero
  @State private var showsPath = false
  @State private var markup: AttachmentMarkupSession?
  @State private var markupSaving = false
  @State private var markupError: String?

  private var offersMarkup: Bool {
    onAnnotated != nil && image != nil && AttachmentPreviewPresentation.usesWindow()
  }

  private var isWindow: Bool { onClose != nil }

  /// Fit original image points inside the viewport without enlarging small images.
  static func fittedZoom(imageSize: CGSize, viewportSize: CGSize) -> CGFloat {
    guard imageSize.width > 0, imageSize.height > 0,
      viewportSize.width > 0, viewportSize.height > 0
    else { return 1 }
    return min(
      1,
      min(
        max(1, viewportSize.width - 2 * imageInset) / imageSize.width,
        max(1, viewportSize.height - 2 * imageInset) / imageSize.height))
  }

  /// Loads up to `maxTextPreviewBytes` of UTF-8 text when the file is a known
  /// text/code format or decodes cleanly as UTF-8 without NUL bytes.
  static func loadTextPreview(from url: URL, mediaType: String = "") -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let raw = try? handle.read(upToCount: maxTextPreviewBytes + 1) else { return nil }
    let isTruncated = raw.count > maxTextPreviewBytes
    let slice = isTruncated ? raw.prefix(maxTextPreviewBytes) : raw[...]
    guard !slice.contains(0) else { return nil }
    if slice.isEmpty {
      let ext = url.pathExtension.lowercased()
      let lowerType = mediaType.lowercased()
      return (lowerType.hasPrefix("text/") || textExtensions.contains(ext)) ? "" : nil
    }
    for trim in 0...min(3, slice.count) {
      let candidate = slice.dropLast(trim)
      if let decoded = String(data: Data(candidate), encoding: .utf8) {
        return isTruncated ? decoded + "\n…" : decoded
      }
    }
    return nil
  }

  private func displayedZoom(for image: NSImage, viewport: CGSize) -> CGFloat {
    zoom ?? (isWindow ? Self.fittedZoom(imageSize: image.size, viewportSize: viewport) : 1)
  }

  private var displayedTextZoom: CGFloat {
    zoom ?? 1
  }

  private func close() {
    if let onClose { onClose() } else { dismiss() }
  }

  private var pathText: String {
    attachment.url?.path
      ?? String(localized: "(no source path — restored turn keeps name only)")
  }

  private var fileExists: Bool {
    guard let url = attachment.url else { return false }
    return FileManager.default.fileExists(atPath: url.path)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: isWindow ? 10 : 14) {
      if !isWindow {
        HStack(alignment: .firstTextBaseline) {
          VStack(alignment: .leading, spacing: 4) {
            Text(attachment.name)
              .font(CSFont.ui(13, .semibold))
              .foregroundStyle(Color.primary)
              .textSelection(.enabled)
              .lineLimit(2)
              .truncationMode(.middle)
            Text(attachment.type)
              .font(CSFont.mono(11, .medium))
              .foregroundStyle(CSColor.textTertiary)
          }
          Spacer(minLength: 8)
          Button("Close") { close() }
            .controlSize(.regular)
            // Escape belongs to Markup while it edits (ending a text box,
            // dropping a selection); it must not throw the annotation away.
            .keyboardShortcut(markup == nil ? .cancelAction : nil)
            .accessibilityIdentifier("attachment-preview-close")
        }
        .fixedSize(horizontal: false, vertical: true)
        .layoutPriority(1)
      }

      Group {
        if let markup {
          AttachmentMarkupEditor(session: markup)
            .frame(minHeight: 240, maxHeight: .infinity)
            .layoutPriority(-1)
            .clipShape(.rect(cornerRadius: CSRadius.card, style: .continuous))
            .accessibilityIdentifier("attachment-preview-markup-editor")
        } else if let image {
          GeometryReader { geometry in
            let scale = displayedZoom(for: image, viewport: geometry.size)
            ScrollView([.horizontal, .vertical]) {
              Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(
                  width: max(isWindow ? 1 : 240, image.size.width * scale),
                  height: max(isWindow ? 1 : 160, image.size.height * scale)
                )
                .padding(Self.imageInset)
                .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
                // A zoomed picture scrolls on both axes; only the style is
                // pinned (Founder, 2026-10-18).
                .csAutohidingScrollers(.includesHorizontal)
            }
            .simultaneousGesture(
              MagnifyGesture()
                .onChanged { value in
                  let base = magnifyStartZoom ?? scale
                  if magnifyStartZoom == nil {
                    magnifyStartZoom = base
                  }
                  zoom = min(max(base * value.magnification, 0.25), 3.0)
                }
                .onEnded { _ in
                  magnifyStartZoom = nil
                }
            )
            .onGeometryChange(for: CGSize.self) {
              $0.size
            } action: {
              imageViewport = $0
            }
          }
          // The image yields before the title, Close and file actions. A
          // 280 pt minimum pushed those controls outside small overlay sheets.
          .frame(
            minHeight: 120, idealHeight: isWindow ? 220 : 280,
            maxHeight: isWindow ? .infinity : 480
          )
          .layoutPriority(-1)
          .background(Color.primary.opacity(CSAlpha.subtle))
          .clipShape(RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous))

          HStack(spacing: 10) {
            if isWindow {
              Button(
                String(
                  localized: "Fit",
                  comment: "Attachment preview: zoom back to fit the whole image in the window")
              ) {
                zoom = nil
                magnifyStartZoom = nil
              }
              .controlSize(.small)
              .disabled(zoom == nil)
              .accessibilityIdentifier("attachment-preview-fit")
            }
            Text("Zoom")
              .font(CSFont.mono(11, .medium))
              .foregroundStyle(CSColor.textTertiary)
            Slider(
              value: Binding(
                get: { displayedZoom(for: image, viewport: imageViewport) },
                set: { zoom = $0 }),
              in: (isWindow
                ? min(
                  0.05,
                  min(
                    Self.fittedZoom(imageSize: image.size, viewportSize: imageViewport),
                    zoom ?? 1))
                : 0.5)...3.0,
              step: isWindow ? 0.01 : 0.1)
            Text(String(format: "%.0f%%", displayedZoom(for: image, viewport: imageViewport) * 100))
              .font(CSFont.mono(11, .medium))
              .foregroundStyle(CSColor.secondaryInk)
              .frame(width: 44, alignment: .trailing)
          }
        } else if let textPreview {
          let scale = displayedTextZoom
          ScrollView([.vertical, .horizontal]) {
            Text(verbatim: textPreview)
              .font(CSFont.mono(round(12 * scale)))
              .foregroundStyle(Color.primary)
              .lineSpacing(3)
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
              .padding(Self.imageInset)
              .frame(maxWidth: .infinity, alignment: .topLeading)
              .csAutohidingScrollers(.includesHorizontal)
          }
          .simultaneousGesture(
            MagnifyGesture()
              .onChanged { value in
                let base = magnifyStartZoom ?? scale
                if magnifyStartZoom == nil {
                  magnifyStartZoom = base
                }
                zoom = min(max(base * value.magnification, 0.5), 3.0)
              }
              .onEnded { _ in
                magnifyStartZoom = nil
              }
          )
          .frame(
            minHeight: 120, idealHeight: isWindow ? 220 : 280,
            maxHeight: isWindow ? .infinity : 480
          )
          .layoutPriority(-1)
          .background(Color.primary.opacity(CSAlpha.subtle))
          .clipShape(RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous))
          .accessibilityIdentifier("attachment-preview-text-content")

          HStack(spacing: 10) {
            if isWindow {
              Button(
                String(
                  localized: "Fit",
                  comment: "Attachment preview: zoom back to fit the whole image in the window")
              ) {
                zoom = nil
                magnifyStartZoom = nil
              }
              .controlSize(.small)
              .disabled(zoom == nil)
              .accessibilityIdentifier("attachment-preview-fit")
            }
            Text("Zoom")
              .font(CSFont.mono(11, .medium))
              .foregroundStyle(CSColor.textTertiary)
            Slider(
              value: Binding(
                get: { displayedTextZoom },
                set: { zoom = $0 }),
              in: 0.5...3.0,
              step: isWindow ? 0.05 : 0.1)
            Text(String(format: "%.0f%%", displayedTextZoom * 100))
              .font(CSFont.mono(11, .medium))
              .foregroundStyle(CSColor.secondaryInk)
              .frame(width: 44, alignment: .trailing)
          }
        } else if attachment.url == nil {
          missingBanner(
            title: String(localized: "Original file not available"),
            detail: String(
              localized:
                "This turn was restored from history. x9bus kept the filename but not the bytes or path on disk."
            )
          )
        } else if !fileExists {
          missingBanner(
            title: String(localized: "File missing on disk"),
            detail: pathText
          )
        } else {
          missingBanner(
            title: String(localized: "No inline preview"),
            detail: String(
              localized:
                "This type is not rendered in-app. Use Open to hand it to the system default app."
            )
          )
        }
      }

      if let markupError {
        Text(verbatim: markupError)
          .font(CSFont.mono(11))
          .foregroundStyle(CSColor.dangerLight)
          .accessibilityIdentifier("attachment-preview-markup-error")
      }

      if markup == nil {
        if isWindow {
          DisclosureGroup("Path", isExpanded: $showsPath) {
            pathDetails
              .padding(.top, 4)
          }
          .font(CSFont.mono(10, .medium))
          .foregroundStyle(CSColor.textTertiary)
        } else {
          VStack(alignment: .leading, spacing: 4) {
            Text("Path")
              .font(CSFont.mono(10, .medium))
              .foregroundStyle(CSColor.textTertiary)
            pathDetails
          }
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.primary.opacity(CSAlpha.subtle))
          .clipShape(RoundedRectangle(cornerRadius: CSRadius.input, style: .continuous))
        }
      }

      if markup != nil {
        markupActions
      } else {
        fileActions
      }
    }
    .padding(isWindow ? 12 : 18)
    // AppKit is the only owner of the resizable window's dimensions.
    .frame(
      minWidth: isWindow ? nil : 520, idealWidth: isWindow ? nil : 640,
      minHeight: isWindow ? nil : 420, idealHeight: isWindow ? nil : 640
    )
    .onExitCommand {
      if markup == nil {
        close()
      }
    }
    .onAppear {
      guard image == nil, textPreview == nil, let url = attachment.url, fileExists else { return }
      if let loadedImage = NSImage(contentsOf: url) {
        image = loadedImage
      } else {
        textPreview = Self.loadTextPreview(from: url, mediaType: attachment.type)
      }
    }
  }

  private var pathDetails: some View {
    Text(pathText)
      .font(CSFont.mono(11))
      .foregroundStyle(Color.primary)
      .textSelection(.enabled)
      .lineLimit(3)
      .truncationMode(.middle)
  }

  private var markupActions: some View {
    HStack(spacing: 10) {
      Button("Cancel") {
        markup = nil
        markupError = nil
      }
      .disabled(markupSaving)
      .accessibilityIdentifier("attachment-preview-markup-cancel")

      if let markup {
        HStack(spacing: 6) {
          Button {
            markup.undo()
          } label: {
            Label("Undo", systemImage: "arrow.uturn.backward")
          }
          .keyboardShortcut("z", modifiers: [.command])
          .disabled(!markup.canUndo || markupSaving)
          .help(Text("Undo"))
          .accessibilityIdentifier("attachment-preview-markup-undo")

          Button {
            markup.redo()
          } label: {
            Label("Redo", systemImage: "arrow.uturn.forward")
          }
          .keyboardShortcut("z", modifiers: [.command, .shift])
          .disabled(!markup.canRedo || markupSaving)
          .help(Text("Redo"))
          .accessibilityIdentifier("attachment-preview-markup-redo")
        }
      }

      Spacer(minLength: 0)

      Button("Save Markup") { saveMarkup() }
        .buttonStyle(.glassProminent)
        .keyboardShortcut(.defaultAction)
        .disabled(markupSaving)
        .accessibilityIdentifier("attachment-preview-markup-save")
    }
    .fixedSize(horizontal: false, vertical: true)
    .layoutPriority(1)
  }

  /// Writes the flattened image as a new asset and hands its URL over. The
  /// original file is never written; an untouched canvas saves nothing.
  private func saveMarkup() {
    guard let session = markup, let onAnnotated else { return }
    guard session.hasChanges else {
      markup = nil
      return
    }
    markupSaving = true
    markupError = nil
    Task { @MainActor in
      defer { markupSaving = false }
      guard let png = await session.flattenedPNG() else {
        markupError = String(localized: "Could not save the annotated image")
        return
      }
      do {
        let annotated = URL(fileURLWithPath: try savePastedImage(data: png))
        markup = nil
        onAnnotated(annotated)
      } catch {
        markupError = String(localized: "Could not save the annotated image")
      }
    }
  }

  private var fileActions: some View {
    Group {
      if isWindow {
        ViewThatFits(in: .horizontal) {
          fileActionsRow
          VStack(alignment: .leading, spacing: 8) {
            if onRemove != nil || offersMarkup {
              HStack(spacing: 8) {
                fileMutationActions
                Spacer(minLength: 0)
              }
            }
            HStack(spacing: 8) {
              fileLocationActions
              Spacer(minLength: 0)
            }
          }
        }
        .controlSize(.small)
      } else {
        fileActionsRow
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .layoutPriority(1)
  }

  private var fileActionsRow: some View {
    HStack(spacing: 10) {
      fileMutationActions
      fileLocationActions
      Spacer(minLength: 0)
    }
  }

  @ViewBuilder
  private var fileMutationActions: some View {
    if let onRemove {
      Button("Remove", role: .destructive) {
        onRemove()
        close()
      }
    }

    if offersMarkup, let url = attachment.url {
      Button("Markup", systemImage: "pencil.tip.crop.circle") {
        markupError = nil
        markup = AttachmentMarkupSession(url: url)
        if markup == nil {
          markupError = String(localized: "Could not open this image for Markup")
        }
      }
      .help(Text("Annotate this image with Markup"))
      .accessibilityIdentifier("attachment-preview-markup")
    }
  }

  @ViewBuilder
  private var fileLocationActions: some View {
    if let textPreview {
      Button("Copy") {
        Task { await chatCopy(textPreview) }
      }
      .disabled(textPreview.isEmpty)
      .accessibilityIdentifier("attachment-preview-copy-text")
    }

    Button("Copy path") {
      // Tool metadata, not user content: preserve the literal path.
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(pathText, forType: .string)
    }
    .disabled(attachment.url == nil)

    Button("Reveal in Finder") {
      if let url = attachment.url {
        NSWorkspace.shared.activateFileViewerSelecting([url])
      }
    }
    .disabled(!fileExists)

    Button("Open") {
      if let url = attachment.url {
        NSWorkspace.shared.open(url)
      }
    }
    .disabled(!fileExists)
    .keyboardShortcut(.defaultAction)
    .accessibilityIdentifier("attachment-preview-open")
  }

  private func missingBanner(title: String, detail: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(CSFont.mono(12, .semibold))
        .foregroundStyle(CSColor.dangerLight)
      Text(detail)
        .font(CSFont.mono(11))
        .foregroundStyle(CSColor.secondaryInk)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(CSSpace.card)
    .frame(maxWidth: .infinity, minHeight: 160, alignment: .leading)
    .background(Color.primary.opacity(CSAlpha.subtle))
    .overlay(
      RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous)
        .strokeBorder(CSColor.dangerLight.opacity(0.22), lineWidth: 1)
    )
    .clipShape(RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous))
  }
}

/// Minimal wrapping layout: lays chips left→right, wrapping to a new row when the
/// next would exceed the proposed width. Hugs its content so the You bubble stays
/// tight around 1–N attachment chips instead of overflowing or forcing full width.
struct WrapLayout: Layout {
  var spacing: CGFloat = 6

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
    let maxWidth = proposal.width ?? .infinity
    var rowWidth: CGFloat = 0
    var rowHeight: CGFloat = 0
    var totalWidth: CGFloat = 0
    var totalHeight: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if rowWidth > 0, rowWidth + spacing + size.width > maxWidth {
        totalWidth = max(totalWidth, rowWidth)
        totalHeight += rowHeight + spacing
        rowWidth = size.width
        rowHeight = size.height
      } else {
        rowWidth += (rowWidth > 0 ? spacing : 0) + size.width
        rowHeight = max(rowHeight, size.height)
      }
    }
    totalWidth = max(totalWidth, rowWidth)
    totalHeight += rowHeight
    return CGSize(width: min(totalWidth, maxWidth), height: totalHeight)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void
  ) {
    var x = bounds.minX
    var y = bounds.minY
    var rowHeight: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > bounds.minX, x + size.width - bounds.minX > bounds.width {
        x = bounds.minX
        y += rowHeight + spacing
        rowHeight = 0
      }
      subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
      x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
    }
  }
}

// MARK: - Tool activity

/// One tool-activity line. Settled lines with summary, call id, or duration
/// become a compact disclosure: tappable row → structured inspect panel
/// (status, duration, call id, result/error, copy technical). Collapsed by
/// default so the list stays scannable.
private struct ToolLineRow: View {
  let line: ToolLine
  @State private var showInspect = false

  private var isRunning: Bool { line.state == .running }
  private var isQuiet: Bool { line.state == .unknown || line.state == .cancelled }
  /// The run shown next to the verb: one string, so the running marker is not
  /// a localized suffix glued onto a localized prefix.
  private var detailRun: String {
    isRunning
      ? String(
        localized: "\(line.detail) running...",
        comment: "Tool activity row: the tool name while its call runs")
      : line.detail
  }
  private var canInspect: Bool { line.hasInspectPayload }
  private var rowColor: Color {
    switch line.state {
    case .running:
      return CSColor.amberLight
    case .failed:
      return CSColor.dangerLight
    case .cancelled, .unknown:
      return CSColor.textTertiary
    case .succeeded:
      return CSColor.secondaryInk
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Button {
        if canInspect { showInspect.toggle() }
      } label: {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          if isRunning {
            PulseDot()
          }
          let verb = Text(verbatim: line.verbLabel).foregroundStyle(rowColor)
          let detail = Text(verbatim: " " + detailRun).foregroundStyle(
            isQuiet ? CSColor.textTertiary : ChatPalette.toolBody)
          Text("\(verb)\(detail)")
            .font(CSFont.mono(12, .medium))
            .lineSpacing(4)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
          if let duration = ToolInspectPresentation.durationLabel(ms: line.durationMs), !showInspect
          {
            Text(duration)
              .font(CSFont.mono(10, .medium))
              .foregroundStyle(CSColor.textTertiary)
          }
          if canInspect {
            CSIconView(
              icon: showInspect ? .chevronDown : .chevronRight,
              size: 8,
              weight: .semibold,
              color: rowColor.opacity(0.75)
            )
          }
        }
        .contentShape(Rectangle())
      }
      .csFocusRing()
      .disabled(!canInspect)

      if canInspect, showInspect {
        ToolInspectPanel(line: line)
          .padding(.leading, 10)
      }
    }
  }
}

/// Expanded inspect surface for one tool call (no chain-of-thought — only
/// operator-useful fields already present on the UI line).
private struct ToolInspectPanel: View {
  let line: ToolLine

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      inspectRow(
        label: String(localized: "status", comment: "Tool inspect field"),
        value: ToolInspectPresentation.statusDisplayLabel(for: line.state))
      if let duration = ToolInspectPresentation.durationLabel(ms: line.durationMs) {
        inspectRow(
          label: String(localized: "duration", comment: "Tool inspect field"), value: duration)
      }
      if let callID = line.callID, !callID.isEmpty {
        inspectRow(
          label: String(localized: "call id", comment: "Tool inspect field"), value: callID)
      }
      if let reason = line.reason, !reason.isEmpty {
        VStack(alignment: .leading, spacing: 2) {
          Text(
            line.state == .failed
              ? String(localized: "error", comment: "Tool inspect section")
              : String(localized: "result", comment: "Tool inspect section")
          )
          .font(CSFont.mono(10, .semibold))
          .foregroundStyle(CSColor.textTertiary)
          .textCase(.uppercase)
          Text(reason)
            .font(CSFont.mono(11, .medium))
            .foregroundStyle(line.state == .failed ? CSColor.dangerLight : Color.primary)
            .textSelection(.enabled)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
        }
      } else {
        Text("No result summary was stored for this call.")
          .font(CSFont.mono(10, .medium))
          .foregroundStyle(CSColor.textTertiary)
      }
      // Honest residual: full request/response bodies and artifact store
      // links need bridge event fields beyond the current ToolLine contract.
      HStack(spacing: 10) {
        CopyMessageButton(text: line.technicalCopyText)
        Text("request/response bodies not on this event")
          .font(CSFont.mono(10, .medium))
          .foregroundStyle(CSColor.textTertiary)
          .lineLimit(1)
      }
      .padding(.top, 2)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: CSRadius.chip, style: .continuous)
        .fill(Color.primary.opacity(CSAlpha.subtle))
    )
    .overlay(
      RoundedRectangle(cornerRadius: CSRadius.chip, style: .continuous)
        .strokeBorder(Color.primary.opacity(CSAlpha.fill), lineWidth: 1)
    )
  }

  private func inspectRow(label: String, value: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(label)
        .font(CSFont.mono(10, .semibold))
        .foregroundStyle(CSColor.textTertiary)
        .textCase(.uppercase)
        .frame(width: 64, alignment: .leading)
      Text(value)
        .font(CSFont.mono(11, .medium))
        .foregroundStyle(Color.primary)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

private struct ToolTurn: View {
  let message: ChatMessage
  let containerWidth: CGFloat
  let mode: ChatWidthMode
  @State private var expanded = false

  /// Whole-card plain-text export: one technical block per tool line.
  private var copyText: String {
    message.toolLines.map(\.technicalCopyText).joined(separator: "\n---\n")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 8) {
        Text("Tool activity")
          .font(CSFont.mono(10, .medium))
          .foregroundStyle(CSColor.textTertiary)
        Spacer(minLength: 0)
        MessageTimestampLabel(date: message.timestamp, compact: true)
          .font(CSFont.mono(10, .medium))
          .foregroundStyle(CSColor.textTertiary)
      }

      DisclosureGroup(isExpanded: $expanded) {
        VStack(alignment: .leading, spacing: 3) {
          ForEach(message.toolLines) { line in
            ToolLineRow(line: line)
          }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
      } label: {
        HStack(spacing: 8) {
          let hasRunning = message.toolLines.contains(where: { $0.state == .running })
          let hasCancelled = message.toolLines.contains(where: { $0.state == .cancelled })
          CSIconView(
            icon: hasRunning ? .more : hasCancelled ? .stop : .success,
            size: 11,
            color: hasRunning
              ? CSColor.amberLight : hasCancelled ? CSColor.textTertiary : CSColor.secondaryInk
          )
          Text(message.toolTitle)
            .font(CSFont.mono(11, .semibold))
            .foregroundStyle(ChatPalette.nameInactive)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
      }
      .disclosureGroupStyle(FlatDisclosureStyle())
      .background(Color.primary.opacity(CSAlpha.subtle))
      .overlay(
        RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous)
          .strokeBorder(Color.primary.opacity(CSAlpha.line), lineWidth: 1)
      )
      .clipShape(RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous))
      .clipped()
      MessageActionRow {
        CopyMessageButton(text: copyText)
      }
    }
    .frame(
      maxWidth: ChatLayoutPolicy.leadingColumnMaxWidth(
        containerWidth: containerWidth,
        mode: mode
      ),
      alignment: .leading
    )
    .clipped()
  }
}

/// DisclosureGroup without the default chevron/indent — the label IS the header
/// row, with a hairline divider above the content when expanded.
private struct FlatDisclosureStyle: DisclosureGroupStyle {
  func makeBody(configuration: Configuration) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        withAnimation(.easeOut(duration: CSMotion.Tempo.hover)) {
          configuration.isExpanded.toggle()
        }
      } label: {
        configuration.label
      }
      .csFocusRing()

      if configuration.isExpanded {
        Rectangle().fill(Color.primary.opacity(CSAlpha.fill)).frame(height: 1)
        configuration.content
      }
    }
  }
}

// MARK: - Assistant

private struct AssistantTurn: View {
  let message: ChatMessage
  let containerWidth: CGFloat
  let mode: ChatWidthMode
  let onToggleRenderMode: (UUID) -> Void
  let speechUnavailableReason: String?
  let speakingMessageID: UUID?
  let onSpeak: (ChatMessage) -> Void
  let onStopSpeaking: () -> Void

  private var speechReason: String? {
    speechUnavailableReason
      ?? (message.isThinking || message.isStreaming
        ? String(localized: "Wait for this response to finish.") : nil)
      ?? (message.text.isEmpty
        ? String(localized: "This response has no text to speak.") : nil)
      ?? (speakingMessageID != nil && speakingMessageID != message.id
        ? String(localized: "Another response is being spoken.") : nil)
  }

  private var speechButton: some View {
    AssistantSpeechButton(
      messageID: message.id,
      isSpeaking: speakingMessageID == message.id,
      unavailableReason: speechReason
    ) {
      if speakingMessageID == message.id { onStopSpeaking() } else { onSpeak(message) }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      VStack(alignment: .leading, spacing: 9) {
        // Author and time only: the content comes first, and the actions
        // wait in the quiet row under it.
        HStack(spacing: 8) {
          Text("Agent")
            .font(CSFont.mono(10, .medium))
            .foregroundStyle(CSColor.textTertiary)
          Spacer(minLength: 8)
          MessageTimestampLabel(date: message.timestamp, compact: true)
            .font(CSFont.mono(10, .medium))
            .foregroundStyle(CSColor.textTertiary)
        }
        if !message.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          ReasoningDisclosure(
            text: message.reasoning,
            isLive: message.isThinking || message.isStreaming
          )
        }
        if message.isThinking {
          HStack(spacing: 8) {
            PulseDot()
            Text("thinking…")
              .font(CSFont.mono(12, .medium))
              .foregroundStyle(ChatPalette.thinking)
          }
        } else {
          if let secs = message.reasonedSeconds {
            ReasonedChip(seconds: secs)
          }
          // Stream in the cheap raw view; settled messages render rich
          // by default. The per-bubble toggle remains available when
          // exact source text is more useful than presentation.
          if message.wasStopped, message.text == "Stopped" {
            Text("Stopped")
              .font(CSFont.mono(11, .medium))
              .foregroundStyle(CSColor.textTertiary)
          } else if message.isStreaming {
            // A runaway stream keeps only its live tail in the
            // SwiftUI text stack — bounds both the per-delta
            // re-layout and the shared selection overlay.
            if OversizedBubblePolicy.isOversized(message.text) {
              StreamWindowNote(fullText: message.text)
            }
            RawText(
              raw: OversizedBubblePolicy.streamingWindow(message.text),
              showsCaret: true
            )
          } else if !message.text.isEmpty {
            if OversizedBubblePolicy.isOversized(message.text) {
              OversizedMessageBody(fullText: message.text) { head in
                switch message.renderMode {
                case .raw:
                  RawText(raw: head)
                case .rich:
                  MarkdownText(raw: head)
                }
              }
            } else {
              switch message.renderMode {
              case .raw:
                RawText(raw: message.text)
              case .rich:
                MarkdownText(raw: message.text)
              }
            }
          }
        }
        if !message.isThinking {
          // Copy · Speak · raw/rich. The last one switches how this one
          // message renders (markdown or the exact streamed text); it is not
          // a response mode.
          MessageActionRow {
            CopyMessageButton(text: message.text)
            speechButton
            if !message.text.isEmpty {
              RenderModeButton(mode: message.renderMode) {
                onToggleRenderMode(message.id)
              }
            }
          }
        }
      }
      .padding(.horizontal, 15)
      .padding(.vertical, 13)
      .background(Color.primary.opacity(CSAlpha.subtle))
      .overlay(
        UnevenRoundedRectangle(
          topLeadingRadius: CSRadius.card, bottomLeadingRadius: 4,
          bottomTrailingRadius: CSRadius.card, topTrailingRadius: CSRadius.card,
          style: .continuous
        )
        .strokeBorder(Color.primary.opacity(CSAlpha.line), lineWidth: 1)
      )
      .clipShape(
        UnevenRoundedRectangle(
          topLeadingRadius: CSRadius.card, bottomLeadingRadius: 4,
          bottomTrailingRadius: CSRadius.card, topTrailingRadius: CSRadius.card,
          style: .continuous
        )
      )
      .contextMenu {
        CopyButton(text: message.text)
        speechButton
      }
      .clipped()
    }
    .frame(
      maxWidth: ChatLayoutPolicy.leadingColumnMaxWidth(
        containerWidth: containerWidth,
        mode: mode
      ),
      alignment: .leading
    )
    .clipped()
  }
}

private struct ReasoningDisclosure: View {
  let text: String
  let isLive: Bool
  @State private var expanded: Bool

  init(text: String, isLive: Bool) {
    self.text = text
    self.isLive = isLive
    // A live summary is status, not optional archaeology: show it as soon
    // as the provider emits it. Settled turns remain compact and reopenable.
    _expanded = State(initialValue: isLive)
  }

  var body: some View {
    DisclosureGroup(isExpanded: $expanded) {
      // Reasoning shares the display budget: long chains fold like any
      // other oversized body instead of feeding the selection overlay.
      Group {
        if OversizedBubblePolicy.isOversized(text) {
          OversizedMessageBody(fullText: text) { head in
            reasoningBody(head)
          }
        } else {
          reasoningBody(text)
        }
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 9)
    } label: {
      HStack(spacing: 7) {
        CSIconView(
          icon: expanded ? .chevronDown : .chevronRight,
          size: 8,
          weight: .semibold,
          color: ChatPalette.thinking.opacity(0.75)
        )
        Text(
          isLive
            ? String(localized: "thinking...", comment: "The model is still reasoning")
            : String(localized: "reasoning summary")
        )
        .font(CSFont.mono(11, .semibold))
        .foregroundStyle(ChatPalette.thinking)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 8)
      .contentShape(Rectangle())
    }
    .disclosureGroupStyle(FlatDisclosureStyle())
    .onChange(of: isLive) { _, live in
      if live { expanded = true }
    }
    .background(Color.primary.opacity(CSAlpha.subtle))
    .overlay(
      RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous)
        .strokeBorder(Color.primary.opacity(CSAlpha.fill), lineWidth: 1)
    )
    .clipShape(RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous))
  }

  private func reasoningBody(_ content: String) -> some View {
    Text(content)
      .font(CSFont.mono(11, .medium))
      .foregroundStyle(ChatPalette.thinking.opacity(0.86))
      .textSelection(.enabled)
      .lineSpacing(3)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Plain mono body — the raw render mode. Exactly what streamed in, no markdown
/// pass at all, so a growing turn costs a plain `Text` re-eval per delta and the
/// settled turn is byte-for-byte the same view (no finalize re-render).
private struct RawText: View {
  let raw: String
  var showsCaret: Bool = false
  @Environment(\.csTextScale) private var textScale

  var body: some View {
    // Selection is per-body (the list-wide overlay was the livelock fuel);
    // raw mode must stay copyable like the markdown render.
    let content = Text(raw)
      .font(CSFont.mono(13 * textScale))
      .foregroundStyle(Color.primary)
      .lineSpacing(4)
      .fixedSize(horizontal: false, vertical: true)
      .textSelection(.enabled)
    if showsCaret {
      HStack(alignment: .bottom, spacing: 2) {
        content
        BlinkCaret()
      }
    } else {
      content.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// Inline raw↔rich toggle, the last item of the assistant's action row after
/// "copy" and "Speak". It switches how this one message renders: markdown, or
/// the exact text that streamed in. The label names the mode a click switches
/// TO (mirrors the copy button's action-verb style). Mutation goes through the
/// store via `onToggleRenderMode` — the view holds no render-mode state.
private struct RenderModeButton: View {
  let mode: MessageRenderMode
  let action: () -> Void
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        CSIconView(icon: .setupWizard, size: 9)
        Text(
          mode == .raw
            ? String(localized: "rich", comment: "Button: render the message as markdown")
            : String(localized: "raw", comment: "Button: show the message as plain text")
        )
        .font(CSFont.mono(10, .medium))
      }
    }
    .buttonStyle(.plain)
    .conversationActionHover(
      restingColor: OverlayAppearancePalette.resolve(colorScheme).mutedText.color,
      hoverColor: OverlayAppearancePalette.resolve(colorScheme).primaryText.color
    )
    .accessibilityHint(mode == .raw ? Text("Render as markdown") : Text("Show raw text"))
  }
}

/// One quiet row of message actions at a turn's bottom-leading edge: the same
/// place on You, Agent and tool turns, the same 10 pt faint controls as before.
struct MessageActionRow<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    HStack(spacing: 12) {
      content
      Spacer(minLength: 0)
    }
  }
}

/// Shared by the bubble context menu and inline button. Success is reported
/// only after the existing Rust copy authority has acknowledged the write.
@MainActor
@discardableResult
func chatCopy(_ text: String) async -> Bool {
  do {
    try await UserTextClipboard.copy(text)
    return true
  } catch {
    NSSound.beep()
    return false
  }
}

/// Right-click "Copy" that puts a message's raw text on the pasteboard.
private struct CopyButton: View {
  let text: String
  var body: some View {
    Button("Copy") { Task { await chatCopy(text) } }
  }
}

/// Subtle inline "copy" affordance in a turn's action row (10 pt, faint until
/// hovered). Copies the raw pre-render text via the same `chatCopy` path the
/// context menu uses, then flips to a green "copied" for ~1.5s. Disabled when
/// there is nothing to copy.
struct CopyMessageButton: View {
  let text: String
  var labelFont: Font = CSFont.ui(10, .semibold)
  var restingColor: Color = CSColor.textTertiary
  /// Overlay passes its palette. Agent chat resolves the same tokens from the scheme.
  var palette: OverlayAppearancePalette? = nil
  @Environment(\.colorScheme) private var colorScheme
  @State private var copied = false

  var body: some View {
    Button {
      Task { @MainActor in
        guard await chatCopy(text) else { return }
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
      }
    } label: {
      HStack(spacing: 4) {
        CSIconView(icon: copied ? .check : .copy, size: 9, weight: .semibold)
        Text(
          copied
            ? String(localized: "Copied", comment: "Button state after copying")
            : String(localized: "Copy", comment: "Button: copy this message")
        )
        .font(labelFont)
      }
    }
    .buttonStyle(.plain)
    .conversationActionHover(
      restingColor: copied ? CSColor.secondaryInk : restingColor,
      hoverColor: copied ? CSColor.secondaryInk : actionPalette.primaryText.color
    )
    .disabled(text.isEmpty)
    .accessibilityLabel(Text(verbatim: copyStateLabel))
    .accessibilityHint(Text(verbatim: copyAccessibilityHint))
  }

  private var actionPalette: OverlayAppearancePalette {
    palette ?? OverlayAppearancePalette.resolve(colorScheme)
  }

  /// VoiceOver names the action. An empty message stays disabled and says so.
  private var copyStateLabel: String {
    if text.isEmpty {
      return String(
        localized: "Nothing to copy",
        comment: "Disabled copy control when the message is empty")
    }
    if copied {
      return String(localized: "Copied", comment: "Button state after copying")
    }
    return String(localized: "Copy message")
  }

  private var copyAccessibilityHint: String {
    if text.isEmpty {
      return String(
        localized: "Nothing to copy",
        comment: "Disabled copy control when the message is empty")
    }
    return String(localized: "Copy message")
  }
}

/// Neutral "worked · Xs" metadata pill.
private struct ReasonedChip: View {
  let seconds: Double
  var body: some View {
    Text("worked · \(String(format: "%.1f", seconds))s")
      .font(CSFont.mono(10, .medium))
      .foregroundStyle(CSColor.secondaryInk)
      .padding(.horizontal, 8)
      .padding(.vertical, 3)
      .background(Color.primary.opacity(CSAlpha.subtle))
      .overlay(
        RoundedRectangle(cornerRadius: CSRadius.chip, style: .continuous)
          .strokeBorder(CSColor.hairline(CSAlpha.line), lineWidth: 1)
      )
      .clipShape(RoundedRectangle(cornerRadius: CSRadius.chip, style: .continuous))
  }
}

/// Amber softpulsing dot for the "thinking…" state.
private struct PulseDot: View {
  @State private var pulse = false
  var body: some View {
    Circle()
      .fill(CSColor.amber)
      .frame(width: 6, height: 6)
      .opacity(pulse ? 1 : 0.6)
      .onAppear { withAnimation(CSMotion.softpulse) { pulse = true } }
  }
}

/// Shared by the permanent turn action and its context-menu entry.
struct AssistantSpeechButton: View {
  @Environment(\.colorScheme) private var colorScheme
  let messageID: UUID
  let isSpeaking: Bool
  let unavailableReason: String?
  let action: () -> Void

  var isDisabled: Bool { !isSpeaking && unavailableReason != nil }
  var help: String {
    unavailableReason ?? String(localized: "Speak this response. AI-generated voice.")
  }

  var body: some View {
    Button(
      isSpeaking
        ? String(localized: "Stop speaking") : String(localized: "Speak", comment: "Read aloud"),
      systemImage: isSpeaking ? "stop.fill" : "speaker.wave.2", action: action
    )
    .buttonStyle(.plain)
    .font(CSFont.mono(10, .medium))
    .conversationActionHover(
      restingColor: OverlayAppearancePalette.resolve(colorScheme).mutedText.color,
      hoverColor: OverlayAppearancePalette.resolve(colorScheme).primaryText.color
    )
    .disabled(isDisabled)
    .accessibilityHint(Text(verbatim: help))
    .accessibilityIdentifier("assistant-speak-\(messageID)")
  }
}

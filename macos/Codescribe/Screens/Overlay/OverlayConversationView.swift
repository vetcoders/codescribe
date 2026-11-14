import Observation
import SwiftUI

/// Maciej (2026-10-16): no outline on the bubble's agent name — hovering
/// brightens the color slightly, and nothing more; the click opens the chat.
private struct BubbleOwnerNameButton: View {
  let name: String
  let palette: OverlayAppearancePalette
  let textScale: CGFloat
  let messageID: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(verbatim: name)
        .font(.system(size: 10 * textScale, weight: .bold))
    }
    .buttonStyle(.plain)
    .conversationActionHover(
      restingColor: palette.mutedText.color, hoverColor: palette.primaryText.color
    )
    .accessibilityIdentifier("overlay-message-owner-\(messageID)")
    .accessibilityLabel(Text(verbatim: name))
    .accessibilityHint(Text("Opens this agent's conversation"))
  }
}

/// Maciej (2026-10-17): held controls hover like the owner name and Copy — muted at rest, brighter on hover.
private struct OverlayHeldControlButton: View {
  @Environment(\.csTextScale) private var textScale
  let title: LocalizedStringKey
  let symbol: String
  let hint: String
  let palette: OverlayAppearancePalette
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Label(title, systemImage: symbol)
        .labelStyle(.iconOnly)
        .frame(width: 22 * textScale, height: 22 * textScale)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .conversationActionHover(
      restingColor: palette.mutedText.color, hoverColor: palette.primaryText.color
    )
    .accessibilityLabel(Text(title))
    .accessibilityHint(Text(verbatim: hint))
    .help(Text(title))
  }
}

enum OverlayConversationPresentation: Equatable, Sendable {
  case standard, intercom
}

/// The same rich body and attachment chips on a conversation bubble or a
/// larger Intercom preview. Document and capture state stay in their owners.
struct OverlayConversationMessageContent: View {
  nonisolated static let bodyFontSize: CGFloat = 13
  @Environment(\.csTextScale) private var textScale
  let message: OverlayConversationMessage
  let palette: OverlayAppearancePalette
  var showsActivity = false
  var onAnnotateAttachment:
    ((_ originalPath: String, _ currentPath: String, _ annotatedPath: String) -> Void)? = nil

  var body: some View {
    let hasBodyText =
      !message.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || showsActivity
      || (message.attachments?.isEmpty ?? true)
    VStack(alignment: .leading, spacing: 5) {
      if hasBodyText {
        Group {
          if OversizedBubblePolicy.isOversized(message.bodyText) {
            OversizedMessageBody(fullText: message.bodyText) { head in
              MarkdownText(
                raw: head, size: Self.bodyFontSize, bodyColor: palette.primaryText.color,
                showsUnderlineCaret: showsActivity)
            }
          } else {
            MarkdownText(
              raw: message.bodyText, size: Self.bodyFontSize, bodyColor: palette.primaryText.color,
              showsUnderlineCaret: showsActivity)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(OverlaySelectableTextRegion(copyText: message.text))
        .accessibilityIdentifier("overlay-conversation-text-\(message.id)")
      }
      if let attachments = message.attachments, !attachments.isEmpty {
        WrapLayout(spacing: 6) {
          ForEach(attachments, id: \.self) { pointer in
            HStack(spacing: 4) {
              AttachmentChip(
                attachment: MessageAttachment(
                  name: ConversationAttachmentLabel.display(
                    fileName: pointer.name, bytes: pointer.bytes),
                  url: URL(fileURLWithPath: pointer.path),
                  type: pointer.mediaType.isEmpty ? nil : pointer.mediaType),
                onAnnotated: onAnnotateAttachment.map { annotate in
                  { current, annotated in
                    annotate(pointer.path, current.path, annotated.path)
                  }
                })
              if message.captureState != .receiving, let time = pointer.attachmentTimeLabel {
                Text(verbatim: time)
                  .font(.system(size: 10 * textScale))
                  .monospacedDigit()
                  .foregroundStyle(palette.mutedText.color)
                  .accessibilityIdentifier("overlay-attachment-time-\(message.id)-\(pointer.path)")
              }
            }
          }
        }
        .accessibilityIdentifier("overlay-conversation-attachments-\(message.id)")
      }
    }
  }
}

/// Paints the passive observer's immutable conversation projection.
/// Cuts a transcript off above one line and nowhere else. The scroll view
/// keeps `scrollClipDisabled`, so its rows still reach the pane's own clip on
/// the other three sides; a plain `.clipped()` would bring back the strip.
struct OverlayTranscriptTopClip: Shape {
  /// Points below the view's top edge; `nil` cuts nothing.
  var top: CGFloat?

  func path(in rect: CGRect) -> Path {
    let reach: CGFloat = 4096
    let open = rect.insetBy(dx: -reach, dy: -reach)
    guard let top else { return Path(open) }
    return Path(
      CGRect(
        x: open.minX, y: rect.minY + top, width: open.width,
        height: open.maxY - (rect.minY + top)))
  }
}

private final class OverlayOrderedMessagesMemo {
  var conversation: OverlayConversation?
  var limit: Int?
  var value: [OverlayConversationMessage] = []
}

struct OverlayConversationView: View {
  /// Channel 0's display name for its "0 · <name>" header.
  @Environment(\.overlaySharedChannelName) private var sharedChannelName
  @Environment(\.displayScale) private var displayScale
  @Environment(\.csTextScale) private var textScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  let conversation: OverlayConversation
  let palette: OverlayAppearancePalette
  let topInset: CGFloat
  let bottomInset: CGFloat
  let pendingControls: Set<String>
  let controlErrors: [String: String]
  let onControl: (OverlayConversationMessage, Bool) -> Void
  var focusRevision: UInt64 = 0
  /// An explicit click in another native presentation can request the same
  /// editor without selecting or expanding the main overlay.
  var composerFocusRevision: UInt64 = 0
  var isPresented = true
  /// The agents list covers the conversation. The scroll keeps following it
  /// underneath; only the composer gives the keyboard up.
  var isCovered = false
  @Binding var draft: String
  let sending: Bool
  let sendError: String?
  let onSend: () -> Void
  var microphoneOpen = false
  var microphoneEnabled = false
  var playbackMuted: Bool?
  var playbackEnabled = false
  var onMicrophone: () -> Void = {}
  var onPlayback: () -> Void = {}
  var playbackError: String?
  var agentDescriptor: String? = nil
  /// Only a current owner with a detected Frame pane or terminal tab exposes a
  /// navigation action.
  var onFocusAgentPanel: (() -> Void)? = nil
  /// What that action does, for its accessibility hint.
  var focusAgentPanelHint: String? = nil
  /// Jumps to the sender's own conversation from the agent name in a reply bubble.
  var onOpenOwnerConversation: ((OverlayConversationOwner) -> Void)? = nil
  /// Presentations may hide navigation when their own chrome replaces it.
  var hidesNavigation = false
  /// Supplied only after the caller verifies the current frozen owner.
  var navigationMenu: OverlayBroadcastPolicyMenu? = nil
  /// Optional controls for the horizontal bus window only.
  var navigationActions: AnyView? = nil
  var navigationIndicators: AnyView? = nil
  /// The recipient may differ; draft state always belongs to `conversation`.
  var composerConversation: OverlayConversation? = nil
  var composerAvailable = true
  var composerMicrophoneOpen: Bool? = nil
  var onPrepareHeldEdit: ((OverlayConversationMessage) -> UUID)? = nil
  var onReturnHeldText: ((OverlayConversationMessage, String, UUID) -> Bool)? = nil
  var conversationNavigationRequest: OverlayState.ConversationNavigationRequest? = nil
  /// Intercom only tightens the container and composer insets. Messages keep
  /// the same formatted bubbles in attached, main and detached conversations.
  var presentation: OverlayConversationPresentation = .standard
  var showsComposer = true
  /// Saved-owner windows retain reading and copying, without live commands.
  var allowsLiveActions = true
  /// Group previews bound eager row construction; full presentations retain
  /// the ordinary history window. This slices the projection, never the source.
  var messageWindowLimit: Int? = nil
  var composerEditorHeightLimit: CGFloat? = nil
  var onComposerEditorActive: (Bool) -> Void = { _ in }
  var onComposerTypingActivity: () -> Void = {}

  var replySelection: OverlayUserReplyReference? = nil
  var onClearReply: () -> Void = {}
  var draftMicrophoneRecording = false
  var draftMicrophoneBusy = false
  var onToggleDraftMicrophone: (() -> Void)? = nil
  var onStageCaptureAttachments: (([String]) -> Bool)? = nil
  var pendingCaptureAttachments: [String] = []
  var onRemoveCaptureAttachment: ((String) -> Void)? = nil
  var onReplaceCaptureAttachment: ((String, String) -> Void)? = nil
  var onAnnotateMessageAttachment: ((String, String, String) -> Void)? = nil
  var captureAttachmentError: String? = nil
  var onRetryCaptureAttachments: (() -> Void)? = nil
  var onReply: ((OverlayConversationMessage) -> Void)? = nil
  var draftSyncChoices: [OverlayComposerSyncChoice] = []
  var draftSyncNames: [String] = []
  var draftSyncArmed: Bool = false
  var draftSyncEnabled: Bool = false
  var onActivateDraftSync: (() -> Void)? = nil
  var onProseEdit: ((OverlayComposerProseEdit) -> Void)? = nil
  var onToggleDraftSync: ((String) -> Void)? = nil
  var onStopDraftSync: (() -> Void)? = nil
  @State private var replyNavigationID: String?
  @State private var handledConversationNavigation: UUID?

  @State private var scrollFollow = StreamScrollFollowState()
  /// Conversation and presentation the focus handler last observed. Written
  /// after this turn's handlers, so a mini morph is not read as a re-select.
  @State private var scrollFocusConversationID: String?
  @State private var scrollFocusWasPresented = false
  @State private var composerHeight: CGFloat = 0
  @State private var navigationHeight: CGFloat = 32
  @State private var navigationPillHeight: CGFloat = 28
  /// Bumps the composer's focus after a held message returns to the draft.
  @State private var revisionFocus: UInt64 = 0
  @State private var pendingDeliveryControls: Set<String> = []
  @State private var deliveryControlErrors: [String: String] = [:]
  /// First rendered message. Pinned by id so an arriving reply never drops a
  /// row above someone reading; "Show earlier" moves it back a window.
  @State private var windowStartID: String?
  @State private var windowConversationID: String?
  @State private var sendErrorNotice = ComposerSendErrorNoticeState()

  var onDeliveryControl:
    (OverlayDeliveryControl, OverlayConversationMessage, OverlayConversationOwner?, String?)
      async throws -> Void = { control, message, owner, text in
        guard let identity = message.controlIdentity else { throw CocoaError(.fileReadCorruptFile) }
        try await RealAgentBridgeInstaller.controlBusMessage(
          control, identity: message.captureSessionID ?? identity,
          owner: owner, busPath: message.busPath, text: text)
      }

  static func isSkippedBroadcast(
    _ message: OverlayConversationMessage, for owner: OverlayConversationOwner
  ) -> Bool {
    guard message.kind == .user,
      let recipient = message.recipients.first(where: {
        $0.owner.provider == owner.provider
          && $0.owner.providerSessionID == owner.providerSessionID
          && $0.owner.leaseID == owner.leaseID
      })
    else { return false }
    if recipient.broadcastSkipped == true { return true }
    guard let deliveryID = recipient.deliveryID,
      let state = message.receipt?.deliveries.first(where: { $0.deliveryID == deliveryID })?.state
    else { return false }
    return state == .skipped
  }

  /// The draft a Cancel/Edit hands back: the held row's prose plus the
  /// pointer lines `OverlayHeldSend.row` took out of the frozen draft, encoded
  /// by the composer's own owner so the files come back as pills, not text.
  static func heldDraft(_ message: OverlayConversationMessage) -> String {
    ConversationDraft.compose(
      text: message.text, attachments: (message.attachments ?? []).map(\.path))
  }

  static func visibleMessages(in conversation: OverlayConversation) -> [OverlayConversationMessage]
  {
    guard let owner = conversation.owner else { return conversation.messages }
    return conversation.messages.filter { !isSkippedBroadcast($0, for: owner) }
  }

  /// Backward scan for the newest visible message without allocating a filtered
  /// copy of the full history on every HUD frame.
  static func lastVisibleMessage(
    in conversation: OverlayConversation,
    where predicate: (OverlayConversationMessage) -> Bool = { _ in true }
  ) -> OverlayConversationMessage? {
    guard let owner = conversation.owner else {
      return conversation.messages.last(where: predicate)
    }
    return conversation.messages.last {
      predicate($0) && !isSkippedBroadcast($0, for: owner)
    }
  }

  /// One filter per conversation value. A body pass reads `orderedMessages`
  /// from `.id`, two `onChange`s, the window arithmetic and the rows; each
  /// read walked every message's recipients and receipts again, and the fresh
  /// array made `onChange(of: orderedMessages)` compare element by element
  /// (Time Profiler, 2026-11-07). Copies of the view share this reference.
  private let orderedMessagesMemo = OverlayOrderedMessagesMemo()

  var orderedMessages: [OverlayConversationMessage] {
    let memo = orderedMessagesMemo
    if let cached = memo.conversation, memo.limit == messageWindowLimit,
      cached == conversation
    {
      return memo.value
    }
    let visible = Self.visibleMessages(in: conversation)
    let value = messageWindowLimit.map { Array(visible.suffix(max(0, $0))) } ?? visible
    memo.conversation = conversation
    memo.limit = messageWindowLimit
    memo.value = value
    return value
  }
  private var followsLatest: Bool { scrollFollow.followingLive }
  private var contentInset: CGFloat { presentation == .intercom ? 12 : 20 }
  private var visibleComposerHeight: CGFloat { showsComposer ? composerHeight : 0 }
  private var visibleNavigationHeight: CGFloat { hidesNavigation ? 0 : navigationHeight }

  /// The bubble cap follows ⌘+ text scale until the window's own bound wins.
  /// The absolute 660 pt is a reading measure, not a margin, and does not move.
  /// In the window (`.standard`) the bubbles share the measure of the header
  /// card and the composer: the column inside the same 20 pt insets, never
  /// narrower than 180 pt. The Intercom keeps a margin on the far side so
  /// leading and trailing bubbles stay told apart; at 0.82 that margin was a
  /// sixth of the column and left an empty band beside the docked drawer
  /// (Founder, 2026-10-18). 0.92 of the text column is the same cue at a
  /// tenth of the width.
  nonisolated static func bubbleCap(
    contentWidth: CGFloat, textScale: CGFloat, presentation: OverlayConversationPresentation
  ) -> CGFloat {
    switch presentation {
    case .standard:
      return max(0, min(660 * textScale, max(180, contentWidth - 40)))
    case .intercom:
      return max(0, min(660 * textScale, (contentWidth - 40) * 0.92))
    }
  }

  /// The window's conversation reserves no scrollbar gutter, so the bubbles
  /// keep the header card's 20 pt on both sides; its scroller is inset on its
  /// own instead. The Intercom keeps its gutter beside the tighter card.
  private var scrollbarGutter: CGFloat {
    presentation == .standard ? 0 : OverlayResizeHit.scrollbarInset
  }

  /// The newest receiving user turn owns the activity cue, independently of ACKs.
  var activeCaptureMessageID: String? {
    guard isPresented else { return nil }
    return orderedMessages.last(where: { $0.kind == .user && $0.captureState == .receiving })?.id
  }

  var body: some View {
    GeometryReader { geometry in
      ScrollViewReader { proxy in
        trackedMessages(
          maxBubbleWidth: Self.bubbleCap(
            contentWidth: max(0, geometry.size.width - scrollbarGutter),
            textScale: textScale, presentation: presentation)
        )
        .onChange(of: replyNavigationID) { _, id in
          guard let id else { return }
          proxy.scrollTo(id, anchor: .center)
          replyNavigationID = nil
        }
        // One ScrollView per conversation. `.initialOffset` then starts at the
        // bottom instead of reusing the previous list's offset through the morph.
        // It places a list once, so the list is recreated when the history
        // finishes loading and when a list born empty gets its first rows;
        // otherwise it stayed at the top of everything that came after
        // (Maciej, 2026-10-19). The composer stays put.
        .id([
          conversation.id, conversation.historyLoaded ? "loaded" : "loading",
          orderedMessages.isEmpty ? "empty" : "rows",
        ])

        .padding(.trailing, scrollbarGutter)
        // Nothing above the rows is viewport space: the window's inset and
        // the header card are glass floating over the scrolling text, as the
        // composer is. The rows take both as a content margin and scroll
        // under them (Maciej, 2026-10-30 on build 2981: "nie zrobiliście z
        // tego tafli ponad tekstem tylko położyliście na desce pod spodem";
        // the acceptance tests' "messages must scroll beneath the fixed
        // header and composer, without a clipped middle strip").
        .transaction { transaction in
          // Keep retained message geometry stable during the panel's transition.
          transaction.animation = nil
          transaction.disablesAnimations = true
        }
        .overlay(alignment: .bottom) {
          if showsComposer && presentation == .intercom {
            composer
              .onGeometryChange(for: CGFloat.self) {
                $0.size.height
              } action: {
                composerHeight = $0
              }
          }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
          if showsComposer && presentation == .standard {
            if isCovered {
              // The composer's glass would show through the covering cell, as
              // the header's does; the measured height keeps the inset, so the
              // rows do not reflow.
              Color.clear.frame(height: composerHeight)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            } else {
              composer
                .onGeometryChange(for: CGFloat.self) {
                  $0.size.height
                } action: {
                  composerHeight = $0
                }
            }
          }
        }
        .overlay(alignment: .bottom) {
          ZStack {
            if !followsLatest {
              Button {
                scrollToLatest(proxy)
              } label: {
                Image(systemName: "chevron.down")
                  .font(.system(size: 12, weight: .semibold))
                  .foregroundStyle(palette.primaryText.color)
                  .frame(width: 16, height: 16)
              }
              .modifier(OverlayAgentControlStyle())
              .csFocusOutline()
              .accessibilityLabel("Jump to current")
              .overlayFastHint(
                String(localized: "Jump to the current reply"), palette: palette
              )
              .accessibilityHint(Text("Jump to the current reply"))
              .accessibilityIdentifier("overlay-conversation-jump-to-current")
              // The overlay spans the composer in both presentations: the
              // button rests just above it, never on it.
              .padding(.bottom, visibleComposerHeight + 10)
              .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
          }
          .animation(.easeOut(duration: CSMotion.Tempo.hover), value: followsLatest)
        }
        .overlay(alignment: .top) {
          VStack(spacing: 0) {
            Color.clear.frame(height: topInset)
              .allowsHitTesting(false)
              .accessibilityHidden(true)
            if hidesNavigation {
              // The content margin follows: no phantom gap under the header.
              Color.clear.frame(height: 0)
                .onAppear { navigationHeight = 0 }
            } else if isCovered {
              // The glass header ignores the covering cell's opacity and clip
              // (Founder, 2026-11-05: the sticky bar with the agent's name over
              // the full-width list, at the split width). Off the tree while
              // covered; the measured height keeps the content margin.
              Color.clear.frame(height: navigationHeight)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            } else {
              navigation
                .padding(.horizontal, 20)
                .padding(.top, Self.navigationTopPadding)
                .padding(.bottom, 8)
                .onGeometryChange(for: CGFloat.self) {
                  $0.size.height
                } action: {
                  navigationHeight = $0
                }
            }
          }
        }
        .onAppear {
          settleMessageWindow(reset: true)
          scrollFocusConversationID = conversation.id
          scrollFocusWasPresented = isPresented
          if #available(macOS 15.0, *) {
            // `.initialOffset` places a new list. scrollTo here races the morph's
            // lazy row remeasurement, the same race the geometry handler refuses.
          } else {
            scrollToLatest(proxy)
          }
        }
        .onChange(of: conversation.id) { _, _ in
          settleMessageWindow(reset: true)
          if #available(macOS 15.0, *) {
            // The new `.id` rebuilds the list at the bottom anchor. scrollTo on
            // this frame races that remeasurement.
            _ = scrollFollow.handle(.jumpToCurrent)
          } else {
            scrollToLatest(proxy)
          }
          rememberScrollFocusAnchor()
        }
        .onChange(of: messageWindowLimit) { _, _ in
          // Opening a preview restores the ordinary history window instead of
          // leaving its three-row start pinned inside the complete projection.
          settleMessageWindow(reset: true)
        }
        .onChange(of: focusRevision) { _, _ in
          let reselectingOpenConversation =
            scrollFocusConversationID == conversation.id && scrollFocusWasPresented
          if #available(macOS 15.0, *) {
            if reselectingOpenConversation {
              scrollToLatest(proxy)
            } else {
              // Opening or switching during the morph: keep following, no scrollTo.
              _ = scrollFollow.handle(.jumpToCurrent)
            }
          } else {
            scrollToLatest(proxy)
          }
          rememberScrollFocusAnchor()
        }
        .onChange(of: isPresented) { _, presented in
          if #available(macOS 15.0, *) {
            // The size-change anchor keeps a following list at the bottom through
            // the morph; a list the user scrolled up stays where it was.
          } else if presented, followsLatest {
            scrollToLatest(proxy)
          }
          rememberScrollFocusAnchor()
        }
        .onChange(of: geometry.size) { _, _ in
          // Modern ScrollView owns size-change anchoring. A second scrollTo
          // on every resize frame races its lazy row remeasurement.
          if #available(macOS 15.0, *) {
            return
          } else if isPresented, followsLatest {
            scrollToLatest(proxy)
          }
        }
        .task(id: conversationNavigationRequest?.revision) {
          await Task.yield()
          guard !Task.isCancelled else { return }
          navigateRequestedMessage()
        }
        .onChange(of: orderedMessages.last) { _, _ in
          settleMessageWindow()
          if #available(macOS 15.0, *) {
            // Size-change anchoring keeps the bottom while the morph grows the list.
            // scrollTo on the new last row races the lazy remeasurement.
            _ = scrollFollow.handle(.contentChanged)
          } else if scrollFollow.handle(.contentChanged) == .scrollToLiveEdge {
            scrollToLatest(proxy)
          }
        }
        .onChange(of: orderedMessages) { _, _ in
          navigateRequestedMessage()
        }
      }
      .foregroundStyle(palette.primaryText.color)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("overlay-conversation-body")
  }

  private var composer: some View {
    VStack(spacing: 8) {
      let target = composerConversation ?? conversation
      // The inbox has no owner and no digit; it composes to its linked agents.
      if composerAvailable
        && (target.owner != nil || target.channel == "0" || conversation.isDraftSyncSource)
      {
        OverlayConversationComposer(
          palette: palette, draft: $draft, maximumEditorHeight: composerEditorHeightLimit,
          sending: sending, onSubmit: submit,
          submissionBlocked: !pendingDeliveryControls.isEmpty,
          onEditorActive: onComposerEditorActive, onTypingActivity: onComposerTypingActivity,
          onEmptySubmit: sendHeldNow,
          focusRevision: focusRevision &+ revisionFocus &+ composerFocusRevision,
          isCovered: isCovered || !isPresented,
          placeholder: composerPlaceholder,
          replySelection: replySelection, onClearReply: onClearReply,
          draftMicrophoneRecording: draftMicrophoneRecording,
          draftMicrophoneBusy: draftMicrophoneBusy,
          liveSpeechActive: composerMicrophoneOpen ?? microphoneOpen,
          onToggleDraftMicrophone: onToggleDraftMicrophone,
          onStageCaptureAttachments: onStageCaptureAttachments,
          pendingCaptureAttachments: pendingCaptureAttachments,
          onRemoveCaptureAttachment: onRemoveCaptureAttachment,
          onReplaceCaptureAttachment: onReplaceCaptureAttachment,
          captureAttachmentError: captureAttachmentError,
          onRetryCaptureAttachments: onRetryCaptureAttachments,
          onNavigateReply: { navigateToReply(replySelection?.messageID) },
          draftSyncChoices: draftSyncChoices, draftSyncNames: draftSyncNames,
          draftSyncArmed: draftSyncArmed, draftSyncEnabled: draftSyncEnabled,
          onActivateDraftSync: onActivateDraftSync,
          onProseEdit: onProseEdit,
          onToggleDraftSync: onToggleDraftSync, onStopDraftSync: onStopDraftSync,
          recipientsOnSend: true,
          clearRecipientsTitle: (composerConversation ?? conversation).channel == "0"
            ? String(localized: "Send to everyone") : String(localized: "Stop syncing")
        )
        // A reused native coordinator must never redirect an old owner's
        // proposal or undo history into a different conversation's binding.
        .id([conversation.id, conversation.owner?.id ?? ""])
        if let transientSendError = sendErrorNotice.message {
          composerError(transientSendError)
            .transition(.opacity)
            .accessibilityIdentifier("overlay-conversation-send-error")
        }
        if let playbackError {
          composerError(playbackError)
            .accessibilityIdentifier("overlay-conversation-playback-error")
        }
      }
    }
    .onAppear {
      sendErrorNotice.reconcile(
        sendError: sendError, sending: sending, reduceMotion: reduceMotion)
    }
    .onChange(of: sendError) { _, newValue in
      sendErrorNotice.reconcile(
        sendError: newValue, sending: sending, reduceMotion: reduceMotion)
    }
    .onChange(of: sending) { wasSending, isSending in
      if isSending {
        sendErrorNotice.dismiss(reduceMotion: reduceMotion)
      } else if wasSending {
        sendErrorNotice.reconcile(
          sendError: sendError, sending: false, reduceMotion: reduceMotion)
      }
    }
    .onChange(of: conversation.id) { _, _ in
      sendErrorNotice.reconcile(
        sendError: sendError, sending: sending, reduceMotion: reduceMotion)
    }
    .padding(.horizontal, contentInset)
    .padding(.top, 6)
    .padding(.bottom, bottomInset)
    .frame(maxWidth: .infinity)
  }

  /// A source's placeholder names its set, since the set is sticky and the
  /// send chevron alone does not show it: the inbox alone has no recipient,
  /// 0 · All alone is everyone.
  private var composerPlaceholder: String {
    let names = draftSyncNames.filter { $0 != conversation.name }
    if conversation.isHumanInbox {
      return names.isEmpty
        ? String(localized: "Choose recipients")
        : String(localized: "To:") + " " + names.joined(separator: ", ")
    }
    if (composerConversation ?? conversation).channel == "0" {
      return names.isEmpty
        ? String(localized: "Send to everyone")
        : String(localized: "Only to: \(names.joined(separator: ", "))")
    }
    return String(localized: "Message the Agent")
  }

  private func composerError(_ text: String) -> some View {
    Text(verbatim: text)
      .font(.system(size: 10 * textScale)).foregroundStyle(palette.errorStatus.color)
  }

  @ViewBuilder
  private var navigation: some View {
    if presentation == .intercom {
      navigationGlassContainer(
        HStack(spacing: 0) {
          Spacer(minLength: 0)
          HStack(spacing: 6) {
            if let navigationActions {
              navigationActions
            } else if conversation.owner != nil || conversation.channel == "0" {
              OverlayAgentAudioControls(
                open: microphoneOpen, muted: playbackMuted,
                microphoneEnabled: microphoneEnabled, playbackEnabled: playbackEnabled,
                palette: palette, onMicrophone: onMicrophone, onPlayback: onPlayback,
                broadcast: conversation.channel == "0", speaking: conversation.replySpeaking,
                diameter: navigationPillHeight
              )
              .fixedSize()
            }
            navigationIndicators
            conversationNamePill
              .modifier(navigationLabelMenu)
              .onGeometryChange(for: CGFloat.self) {
                $0.size.height
              } action: {
                navigationPillHeight = max(28, $0)
              }
          }
          .background { OverlayMenuCursorRegion() }
        }
      )
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("overlay-conversation-navigation")
    } else {
      navigationGlassContainer(
        HStack(alignment: .center, spacing: 8) {
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Group {
                if conversation.channel == "0" {
                  Text(verbatim: "0 · " + sharedChannelName)
                } else {
                  Text(verbatim: conversation.displayTitle)
                }
              }
              .font(.system(size: 13 * textScale, weight: .bold))
              .lineLimit(1)
              .truncationMode(.middle)
              .layoutPriority(-1)
              navigationIndicators
                .fixedSize()
            }
            if let descriptor = agentDescriptor ?? conversation.owner?.provider, !descriptor.isEmpty
            {
              Text(verbatim: descriptor)
                .font(.system(size: 11 * textScale))
                .foregroundStyle(palette.mutedText.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityIdentifier("overlay-conversation-agent-descriptor")
            }
          }
          .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
          .foregroundStyle(palette.primaryText.color)
          .help(Text(verbatim: conversation.displayTitle))
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("overlay-conversation-name")
          .modifier(navigationLabelMenu)
          if let navigationActions {
            navigationActions
              .fixedSize()
          } else if conversation.owner != nil || conversation.channel == "0" {
            OverlayAgentAudioControls(
              open: microphoneOpen, muted: playbackMuted,
              microphoneEnabled: microphoneEnabled, playbackEnabled: playbackEnabled,
              palette: palette, onMicrophone: onMicrophone, onPlayback: onPlayback,
              broadcast: conversation.channel == "0", speaking: conversation.replySpeaking,
              // The header is a glass card: flat glyphs on it, as on the composer.
              chrome: false, diameter: navigationPillHeight
            )
            .fixedSize()
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background {
          if reduceTransparency {
            RoundedRectangle(cornerRadius: CSRadius.composer, style: .continuous)
              .fill(palette.desktopBackground.color)
          }
        }
        .modifier(
          OverlayControlGlass(cornerRadius: CSRadius.composer, isEnabled: !reduceTransparency)
        )
      )
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("overlay-conversation-navigation")
    }
  }

  private var navigationLabelMenu: OverlayBroadcastPolicyMenu {
    guard allowsLiveActions, let navigationMenu else {
      return OverlayBroadcastPolicyMenu(members: [], palette: palette, enabled: false)
    }
    return navigationMenu
  }

  @ViewBuilder
  private var conversationNamePill: some View {
    if let onFocusAgentPanel {
      focusedNamePill(onFocusAgentPanel)
    } else {
      namePillLabel
        .overlayFastHint(providerIdentity, palette: palette, enabled: !providerIdentity.isEmpty)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("overlay-conversation-name")
        .modifier(OverlayNamePillGlass(interactive: false))
    }
  }

  private var providerIdentity: String {
    conversation.owner.map { "\($0.provider) · \($0.providerSessionID)" } ?? ""
  }

  /// Interactive glass is the system's own hover and press feedback.
  @ViewBuilder
  private func focusedNamePill(_ action: @escaping () -> Void) -> some View {
    let focusHint = focusAgentPanelHint ?? OverlayAgentPanelFocusTarget.frame.help
    let pill =
      Button(action: action) { namePillLabel }
      .buttonStyle(.plain)
      .csFocusOutline()
      .overlayFastHint(focusHint, palette: palette)
      .accessibilityHint(Text(verbatim: focusHint))
      .accessibilityIdentifier("overlay-conversation-name")
      .modifier(OverlayNamePillGlass(interactive: true))
      .background { OverlayMenuCursorRegion() }
    if providerIdentity.isEmpty {
      pill
    } else {
      pill.accessibilityValue(Text(verbatim: providerIdentity))
    }
  }

  private var namePillLabel: some View {
    VStack(alignment: .leading, spacing: 1) {
      if conversation.channel == "0" {
        Text(verbatim: "0 · " + sharedChannelName)
      } else {
        Text(verbatim: conversation.displayTitle)

        if let descriptor = agentDescriptor ?? conversation.owner?.provider, !descriptor.isEmpty {
          Text(verbatim: descriptor)
            .font(.system(size: 11 * textScale, weight: .regular))
            .foregroundStyle(palette.mutedText.color)
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityIdentifier("overlay-conversation-agent-descriptor")
        }
      }
    }
    .font(.system(size: 13 * textScale, weight: .bold))
    .foregroundStyle(palette.primaryText.color)
    .lineLimit(1)
    .truncationMode(.middle)
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    // Mockup: 224 × scale.
    .frame(
      width: conversation.channel == "0"
        ? nil : OverlayAgentDrawerLayout.pillWidth(textScale: textScale),
      alignment: .leading
    )
    .frame(minHeight: 28)
    .contentShape(Capsule())
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder
  private func navigationGlassContainer<Content: View>(_ content: Content) -> some View {
    if #available(macOS 26.0, *) {
      GlassEffectContainer(spacing: 6) { content }
    } else {
      content
    }
  }

  @ViewBuilder
  private func trackedMessages(maxBubbleWidth: CGFloat) -> some View {
    if #available(macOS 15.0, *) {
      messageList(maxBubbleWidth: maxBubbleWidth)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(followsLatest ? .bottom : nil, for: .sizeChanges)
        .defaultScrollAnchor(.top, for: .alignment)
    } else {
      messageList(maxBubbleWidth: maxBubbleWidth)
    }
  }

  /// Keep the initially measured page small so a thread switch does not lay
  /// out forty rich Markdown bubbles at once. "Show earlier" retains the
  /// larger history page; eager measurement keeps the bottom anchor stable.
  static let initialMessageWindow = 10
  static let messageWindow = 40

  private var windowStart: Int {
    guard windowConversationID == conversation.id, let windowStartID else {
      return max(0, orderedMessages.count - Self.initialMessageWindow)
    }
    // Only the oldest-row trim removes a pinned row, so its window starts at
    // the top that is left rather than jumping to the newest rows.
    return orderedMessages.firstIndex(where: { $0.id == windowStartID }) ?? 0
  }

  /// Pins the window to its current first row, or starts a fresh window at the
  /// newest rows. A list following the live edge drops rows beyond two windows;
  /// the bottom anchor keeps that removal out of sight.
  private func settleMessageWindow(reset: Bool = false) {
    let count = orderedMessages.count
    guard count > 0 else {
      windowStartID = nil
      return
    }
    var start = reset ? max(0, count - Self.initialMessageWindow) : windowStart
    if followsLatest, count - start > 2 * Self.messageWindow {
      start = count - Self.initialMessageWindow
    }
    pinMessageWindow(at: start)
  }

  private func showEarlierMessages() {
    pinMessageWindow(at: max(0, windowStart - Self.messageWindow))
  }

  private func pinMessageWindow(at start: Int) {
    guard orderedMessages.indices.contains(start) else { return }
    let id = orderedMessages[start].id
    if windowStartID != id { windowStartID = id }
    if windowConversationID != conversation.id { windowConversationID = conversation.id }
  }

  private func navigateRequestedMessage() {
    guard let request = conversationNavigationRequest,
      request.conversationID == conversation.id,
      request.revision != handledConversationNavigation,
      orderedMessages.contains(where: { $0.id == request.messageID })
    else { return }
    handledConversationNavigation = request.revision
    navigateToReply(request.messageID)
  }

  private func navigateToReply(_ id: String?) {
    guard let id, let index = orderedMessages.firstIndex(where: { $0.id == id }) else { return }
    pinMessageWindow(at: index)
    replyNavigationID = id
  }

  @ViewBuilder
  private func messageList(maxBubbleWidth: CGFloat) -> some View {
    let start = windowStart
    let list = ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        if !conversation.historyLoaded {
          ProgressView()
            .controlSize(.small)
            .accessibilityIdentifier("overlay-conversation-history-loading")
        } else if orderedMessages.isEmpty {
          Text("No conversation messages yet")
            .font(.system(size: 13 * textScale))
            .foregroundStyle(palette.mutedText.color)
        }
        if start > 0 {
          ShowEarlierButton(hiddenCount: start, window: Self.messageWindow) {
            showEarlierMessages()
          }
          .frame(maxWidth: .infinity)
          .accessibilityIdentifier("overlay-conversation-show-earlier")
        }
        ForEach(orderedMessages[start...]) { message in
          messageRow(message, maxBubbleWidth: maxBubbleWidth)
            .id(message.id)
        }
        Color.clear.frame(height: 1).id("conversation-bottom")
      }
      .padding(.horizontal, contentInset)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background {
        ChatLiveScrollObserver { event in
          guard isPresented else { return }
          _ = scrollFollow.handle(event)
        }
      }
      .csAutohidingScrollers()
    }
    // Keep the existing viewport and resting insets, but let moving rows reach
    // the pane's outer clip behind the header, label and composer. Their glass
    // samples the rows; the gaps between those surfaces stay fully sharp.
    .scrollClipDisabled()
    .contentMargins(
      .bottom,
      presentation == .intercom && showsComposer
        ? (visibleComposerHeight > 0 ? visibleComposerHeight : bottomInset + 54) : bottomInset
    )
    // The window inset and the header card's height: the newest rows rest
    // under them and scroll through the glass, the way they do under the composer.
    .contentMargins(.top, topInset + visibleNavigationHeight)
    // The window's list reaches its trailing edge so the bubbles keep the
    // header card's measure. Only the scroller steps in: inside the window's
    // resize band the pointer resizes and the knob cannot be grabbed.
    .contentMargins(
      .trailing, presentation == .standard ? OverlayResizeHit.scrollbarInset : 0,
      for: .scrollIndicators
    )
    // Both halves of the Agents window end their rows on the same line: the
    // roster stops at the top of its mailbox card, the transcript at the top
    // of its conversation label (Maciej, 2026-11-06: "zrób po prostu po obu
    // stronach tak samo"). Rows still pass under the label's glass; the gap
    // between the bar and the label stays clear. Without the label (a
    // fiszka) nothing is cut and rows keep flowing under the header.
    .clipShape(
      OverlayTranscriptTopClip(top: hidesNavigation ? nil : topInset + Self.navigationTopPadding))
    if #available(macOS 26.0, *) {
      // Only the actual glass surfaces soften the rows. A viewport-wide edge
      // treatment would also blur the clear gaps between floating controls.
      list
        .scrollEdgeEffectHidden(true, for: .top)
        .scrollEdgeEffectHidden(true, for: .bottom)
    } else {
      list
    }
  }

  /// The label card's distance below the window inset.
  static let navigationTopPadding: CGFloat = 4

  /// How far a borderless-button menu sets its label in from its own leading
  /// edge (measured through the accessibility frames, 2026-10-18).
  static let receiptMenuLabelInset: CGFloat = 2

  static func receiptStatusText(for recipient: OverlayConversationRecipient) -> String {
    if recipient.acknowledged { return String(localized: "Read") }
    if recipient.accepted { return String(localized: "Queue accepted") }
    if recipient.queued { return String(localized: "Queued") }
    if recipient.broadcastSkipped == true { return skippedBroadcastText }
    return String(localized: "Addressed")
  }

  /// The follower's receipt for a broadcast it skipped: the agent was off
  /// channel 0 when this delivery reached it. Shown, never counted as unread.
  static var skippedBroadcastText: String {
    String(
      localized: "Skipped: off channel 0",
      comment: "Agent row receipt: a broadcast skipped because the agent is off channel 0")
  }

  /// An agent on the publisher's admitted list with no copy and no receipt
  /// file at all: its reader was not running, or predates receipts. It was
  /// sent to, so it counts, unlike a skipped one.
  static var noReceiptText: String {
    String(
      localized: "No receipt",
      comment: "Agent row receipt: on the admitted list, but no reader recorded the copy")
  }

  private func submit() {
    guard allowsLiveActions else { return }
    _ = scrollFollow.handle(.jumpToCurrent)
    onSend()
  }

  /// Return on an empty composer is the keyboard equivalent of the held
  /// bubble's Send now. A new draft always remains an ordinary new send.
  private func sendHeldNow() {
    guard !sending, pendingDeliveryControls.isEmpty,
      draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      pendingCaptureAttachments.isEmpty, !conversation.isHumanInbox,
      composerConversation == nil || composerConversation?.id == conversation.id,
      let message = conversation.messages.last(where: {
        $0.kind == .user && $0.controlIdentity != nil && $0.holdingSeconds(at: Date()) != nil
          && ($0.sourceChannel == "0") == (conversation.channel == "0")
      })
    else { return }
    performDeliveryControl(.release, message: message)
  }

  /// Pulls a held message off the clock, then returns its text to the ordinary
  /// composer. The draft changes only after withdraw returns; a failure leaves
  /// the typing where it was and names the error on the bubble.
  private func edit(_ message: OverlayConversationMessage) {
    // The painted countdown is a poll-time projection; a tap after the deadline
    // must not pull back text the follower has already handed to the agent.
    guard message.holdingSeconds(at: Date()) != nil, allowsLiveActions,
      !pendingDeliveryControls.contains(message.id),
      message.sourceChannel == "0" || conversation.owner != nil
    else { return }
    let returningAttachments = (message.attachments ?? []).map(\.path)
    let returning = Self.heldDraft(message)
    let selectionRevision = onPrepareHeldEdit?(message)
    performDeliveryControl(.withdraw, message: message) {
      let shouldFocus: Bool
      if let onReturnHeldText, let selectionRevision {
        shouldFocus = onReturnHeldText(message, returning, selectionRevision)
      } else {
        draft = OverlayState.mergeReturnedComposerDraft(
          existing: draft, returnedText: returning, returnedAttachments: returningAttachments)
        shouldFocus = true
      }
      if shouldFocus {
        revisionFocus &+= 1
        onComposerTypingActivity()
      }
    }
  }

  private func performDeliveryControl(
    _ control: OverlayDeliveryControl, message: OverlayConversationMessage,
    then succeeded: @escaping @MainActor () -> Void = {}
  ) {
    guard allowsLiveActions, !pendingDeliveryControls.contains(message.id) else { return }
    // A broadcast mirror is still one broadcast, never a newly private edit.
    let owner = message.sourceChannel == "0" ? nil : conversation.owner
    guard owner != nil || message.sourceChannel == "0" else { return }
    pendingDeliveryControls.insert(message.id)
    deliveryControlErrors.removeValue(forKey: message.id)
    Task { @MainActor in
      defer { pendingDeliveryControls.remove(message.id) }
      do {
        try await onDeliveryControl(control, message, owner, nil)
        succeeded()
      } catch {
        deliveryControlErrors[message.id] = error.userFacingMessage
      }
    }
  }

  /// Records the anchor after this turn's handlers have read the previous one.
  /// A synchronous write would make a mini morph look like a re-select and call
  /// `scrollTo`, which races lazy row remeasurement (see the geometry handler).
  private func rememberScrollFocusAnchor() {
    let id = conversation.id
    let presented = isPresented
    Task { @MainActor in
      scrollFocusConversationID = id
      scrollFocusWasPresented = presented
    }
  }

  private func scrollToLatest(_ proxy: ScrollViewProxy) {
    _ = scrollFollow.handle(.jumpToCurrent)
    guard isPresented else { return }
    var transaction = Transaction(animation: nil)
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      proxy.scrollTo(orderedMessages.last?.id ?? "conversation-bottom", anchor: .bottom)
    }
  }

  @ViewBuilder
  private func messageReceipts(_ message: OverlayConversationMessage) -> some View {
    if message.holdSecondsRemaining != nil {
      Text("Held")
        .font(.system(size: 10 * textScale))
        .foregroundStyle(palette.mutedText.color)
    } else if message.showsDeliveryReceipts
      && (!message.recipients.isEmpty || !(message.sentTo ?? []).isEmpty)
    {
      // X/Y by the receipts contract (`OverlayConversationMessage.readReceipt`):
      // Y is the admitted list plus anyone reached outside it, minus the
      // skipped; a listed agent without any file is "No receipt" and counts.
      let receipt = message.readReceipt
      if message.recipients.count > 1 || receipt.denominator > 1 || !receipt.unreceipted.isEmpty {
        Menu {
          ForEach(message.recipients, id: \.owner.id) { recipient in
            Text(verbatim: "\(recipient.owner.name) · \(Self.receiptStatusText(for: recipient))")
          }
          ForEach(receipt.unreceipted, id: \.self) { reach in
            Text(verbatim: "\(reach.name) · \(Self.noReceiptText)")
          }
        } label: {
          Text("Read \(receipt.read)/\(receipt.denominator)")
            .font(.system(size: 10 * textScale))
            .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .conversationActionHover(
          restingColor: palette.mutedText.color, hoverColor: palette.primaryText.color
        )
        .fixedSize()
        // A borderless-button menu insets its label, so the expandable receipt
        // started right of a plain one and the bubble footers no longer lined
        // up (Founder, 2026-10-18). A plain-styled menu has no inset but leaves
        // the accessibility tree as an unlabelled unknown element, so the
        // native style stays and the frame steps back by its inset instead.
        .padding(.leading, -Self.receiptMenuLabelInset)
        .accessibilityHint(Text("Show details"))
        .accessibilityIdentifier("overlay-message-receipts-\(message.id)")
      } else {
        ForEach(message.recipients, id: \.owner.id) { recipient in
          Text(Self.receiptStatusText(for: recipient))
            .font(.system(size: 10 * textScale))
            .foregroundStyle(
              recipient.acknowledged ? palette.primaryText.color : palette.mutedText.color
            )
            .lineLimit(1)
            .truncationMode(.tail)
            .help(Text(verbatim: Self.receiptStatusText(for: recipient)))
        }
      }
    }
  }

  /// Sender and audience from this delivery, including a message that is only
  /// attachments. A speaker who is not the open conversation stays a button;
  /// the arrow and the audience are text, so the hit target is only the name.
  /// The open conversation does not choose the names.
  @ViewBuilder
  private func messageSpeaker(_ message: OverlayConversationMessage) -> some View {
    let route = OverlayChannelStatusView.messageRoute(of: message)
    let font = Font.system(size: 10 * textScale, weight: .bold)
    if let owner = message.owner, let onOpenOwnerConversation,
      owner.id != conversation.owner?.id, route.speaker == owner.name
    {
      HStack(spacing: 0) {
        BubbleOwnerNameButton(
          name: owner.name, palette: palette, textScale: textScale, messageID: message.id
        ) { onOpenOwnerConversation(owner) }
        if let audience = route.audience, !audience.isEmpty {
          Text(verbatim: " → \(audience)").font(font)
        }
      }
      .lineLimit(1)
      .minimumScaleFactor(0.85)
    } else {
      let fallback = message.owner?.name ?? conversation.name
      Text(verbatim: route.label.isEmpty ? fallback : route.label)
        .font(font)
        .lineLimit(1)
        .minimumScaleFactor(0.85)
    }
  }

  private func messageRow(_ message: OverlayConversationMessage, maxBubbleWidth: CGFloat)
    -> some View
  {
    HStack(alignment: .top, spacing: 0) {
      if message.kind == .user { Spacer(minLength: 0) }
      messageBubble(message)
        .frame(maxWidth: maxBubbleWidth, alignment: .leading)
      if message.kind == .reply { Spacer(minLength: 0) }
    }
    .frame(maxWidth: .infinity)
    .id(message.id)
  }

  func messageBubble(_ message: OverlayConversationMessage) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 0) {
        messageSpeaker(message)
        // Founder, 2026-10-18: whether a reply was asked for is routing truth,
        // not a badge — `unsolicited` keeps steering the channels, unlabelled.
        Spacer(minLength: 8)
        MessageTimestampLabel(date: MessageTimestamp.date(fromISO8601: message.emittedAt))
          .font(.system(size: 10 * textScale))
          .accessibilityIdentifier("overlay-message-time-\(message.id)")
      }
      .foregroundStyle(palette.mutedText.color)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("overlay-message-route-\(message.id)")
      if let parent = message.userReplyTo {
        Button {
          navigateToReply(parent.messageID)
        } label: {
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: parent.author).fontWeight(.semibold)
            Text(verbatim: parent.text).lineLimit(2)
          }
        }
        .buttonStyle(.plain)
        .font(.system(size: 10 * textScale))
        .conversationActionHover(
          restingColor: palette.mutedText.color, hoverColor: palette.primaryText.color
        )
        .accessibilityHint(Text("Show the message this replies to"))
        .accessibilityIdentifier("overlay-message-parent-\(message.id)")
      }
      if let question = addressedQuestion(for: message) {
        Text("In reply to: \(String(question.text.prefix(100)))")
          .font(.system(size: 10 * textScale))
          .foregroundStyle(palette.mutedText.color)
          .lineLimit(2)
      }
      OverlayConversationMessageContent(
        message: message, palette: palette, showsActivity: message.id == activeCaptureMessageID,
        onAnnotateAttachment: allowsLiveActions
          && (message.captureState == .receiving || message.holdSecondsRemaining != nil)
          ? onAnnotateMessageAttachment : nil)
      if allowsLiveActions, let remaining = message.holdSecondsRemaining {
        heldMessageControls(message, seconds: remaining)
      } else {
        ViewThatFits(in: .horizontal) {
          messageActions(message, stacked: false)
          messageActions(message, stacked: true)
        }
        .background { OverlayMenuCursorRegion() }
      }
    }
    .padding(12)
    .background(
      palette.primaryText.color.opacity(0.06),
      in: RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous)
    )
    .overlay {
      RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous)
        .strokeBorder(
          message.kind == .user
            ? CSColor.secondaryInk.opacity(CSAlpha.selectionStroke) : palette.border.color,
          lineWidth: 1 / max(displayScale, 1)
        )
        .allowsHitTesting(false)
    }
  }

  @ViewBuilder
  private func messageActions(_ message: OverlayConversationMessage, stacked: Bool) -> some View {
    if stacked {
      VStack(alignment: .leading, spacing: 6) {
        messageFooter(message, adaptsToWidth: true)
        if hasReplyButton(message) {
          replyButton(message)
        }
      }
    } else {
      HStack {
        messageFooter(message, adaptsToWidth: !hasReplyButton(message))
        if hasReplyButton(message) {
          Spacer(minLength: 8)
          replyButton(message)
            .fixedSize()
        }
      }
    }
  }

  private func hasReplyButton(_ message: OverlayConversationMessage) -> Bool {
    allowsLiveActions && !conversation.isHumanInbox && onReply != nil
      && message.captureState != .receiving && message.withdrawn != true
  }

  @ViewBuilder
  private func replyButton(_ message: OverlayConversationMessage) -> some View {
    if allowsLiveActions, !conversation.isHumanInbox, let onReply,
      message.captureState != .receiving, message.withdrawn != true
    {
      Button("Reply", systemImage: "arrowshape.turn.up.left") {
        onReply(message)
        revisionFocus &+= 1
      }
      .buttonStyle(.plain)
      .font(.system(size: 10 * textScale, weight: .semibold))
      .conversationActionHover(
        restingColor: palette.mutedText.color, hoverColor: palette.primaryText.color
      )
      .accessibilityHint(Text("Reply to this message"))
      .accessibilityIdentifier("overlay-message-reply-\(message.id)")
    }
  }

  private func heldMessageControls(_ message: OverlayConversationMessage, seconds: Int)
    -> some View
  {
    HStack(spacing: 8) {
      let error = deliveryControlErrors[message.id]
      Text(verbatim: error ?? HeldDeliveryCopy.countdown(seconds: seconds))
        .monospacedDigit()
        .lineLimit(1)
        .foregroundStyle(error == nil ? palette.mutedText.color : palette.errorStatus.color)
        .help(Text(verbatim: error ?? HeldDeliveryCopy.countdown(seconds: seconds)))
        .accessibilityIdentifier(
          error == nil
            ? "overlay-message-hold-countdown-\(message.id)"
            : "overlay-message-delivery-error-\(message.id)")
      Spacer(minLength: 0)
      HStack(spacing: 4) {
        // One control takes the message back: it leaves the clock and its text
        // returns to the composer, where deleting it is the plain withdraw.
        OverlayHeldControlButton(
          title: "Cancel/Edit", symbol: "arrow.uturn.backward",
          hint: String(localized: "Cancel/Edit"), palette: palette
        ) { edit(message) }
        .accessibilityIdentifier("overlay-message-cancel-edit-\(message.id)")
        OverlayHeldControlButton(
          title: "Send now", symbol: "paperplane",
          hint: String(localized: "Send now"), palette: palette
        ) {
          performDeliveryControl(.release, message: message)
        }
        .accessibilityIdentifier("overlay-message-release-\(message.id)")
      }
      // Buttons, not text: the bubble's selectable body must not lend them its
      // I-beam, and the gaps between them are not text either.
      .background { OverlayMenuCursorRegion() }
      .disabled(pendingDeliveryControls.contains(message.id) || message.controlIdentity == nil)
    }
    .font(.system(size: 11 * textScale))
    .foregroundStyle(palette.mutedText.color)
  }

  /// Shared production footer, also mounted by the native compactness test.
  func messageFooter(_ message: OverlayConversationMessage, adaptsToWidth: Bool = false)
    -> some View
  {
    let hasExpandableReceipts =
      message.holdSecondsRemaining != nil
      || message.recipients.count > 1
      || message.readReceipt.denominator > 1
      || !message.readReceipt.unreceipted.isEmpty
    return OverlayConversationMessageFooter(
      message: message, palette: palette,
      pending: pendingControls.contains(message.id), error: controlErrors[message.id],
      onControl: { stop in onControl(message, stop) },
      receipts: messageReceipts(message), allowsPlayback: allowsLiveActions,
      adaptsToWidth: adaptsToWidth, hasExpandableReceipts: hasExpandableReceipts)
  }

  private func addressedQuestion(
    for reply: OverlayConversationMessage
  ) -> OverlayConversationMessage? {
    guard reply.kind == .reply, let deliveryID = reply.replyTo, let owner = reply.owner
    else { return nil }
    let matches = conversation.messages.filter { message in
      message.kind == .user
        && message.recipients.contains {
          $0.deliveryID == deliveryID && $0.owner.id == owner.id
        }
    }
    if let occurrenceID = reply.replyToOccurrenceID {
      return matches.first { $0.id == occurrenceID }
    }
    return matches.count == 1 ? matches[0] : nil
  }
}

/// The name pill's capsule of glass; interactive when the pill is a button.
struct OverlayNamePillGlass: ViewModifier {
  let interactive: Bool

  @ViewBuilder
  func body(content: Content) -> some View {
    if #available(macOS 26.0, *) {
      // `interactive` no longer asks for `.interactive()` glass: one pill per
      // row tracking the pointer committed the window on every mouse move
      // (Instruments, 2026-11-07). The button's own style answers a press.
      content.glassEffect(.regular, in: Capsule())
    } else {
      content.background(.regularMaterial, in: Capsule())
    }
  }
}

/// Playback and copy share a single metadata row. Only a diagnostic adds a line.
private struct OverlayConversationMessageFooter<Receipts: View>: View {
  @Environment(\.csTextScale) private var textScale
  let message: OverlayConversationMessage
  let palette: OverlayAppearancePalette
  let pending: Bool
  let error: String?
  let onControl: (Bool) -> Void
  let receipts: Receipts
  var allowsPlayback = true
  var adaptsToWidth = false
  var hasExpandableReceipts = false

  private var supportsPlayback: Bool {
    allowsPlayback && message.kind == .reply && message.supportsSpeechPlayback
  }
  private var active: Bool {
    message.playback.map { ["waiting", "playing"].contains($0.state) } ?? false
  }

  /// The play control's hint follows the same states that enable or refuse it.
  private var playHint: String {
    if active { return String(localized: "Stop") }
    if pending { return String(localized: "Requesting playback") }
    return String(localized: "Play")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Group {
        if adaptsToWidth {
          ViewThatFits(in: .horizontal) {
            footerRow
            VStack(alignment: .leading, spacing: 5) {
              if supportsPlayback {
                HStack(spacing: 4) {
                  playbackControls
                }
              }
              receipts
              copyControl
            }
          }
        } else {
          footerRow
        }
      }
      // Play, receipts and Copy are controls: the arrow, never the I-beam.
      .background { OverlayMenuCursorRegion() }
      .font(.system(size: 10 * textScale))
      .foregroundStyle(palette.mutedText.color)
      // Founder, 2026-10-15: a red warning under a reply he had stopped
      // himself was "nie na miejscu". The status line names the outcome; this
      // line is only for a control that could not run, in the muted voice.
      if supportsPlayback, let error {
        Text(verbatim: error)
          .font(.system(size: 10 * textScale)).foregroundStyle(palette.mutedText.color)
      }
    }
  }

  private var footerRow: some View {
    HStack(spacing: 4) {
      if supportsPlayback {
        playbackControls
      }
      if hasExpandableReceipts {
        receipts
      } else {
        OverlayTruncatableFooterTextLayout(minWidth: 24) {
          receipts
        }
      }
      Spacer(minLength: 8)
      copyControl
    }
  }

  @ViewBuilder
  private var playbackControls: some View {
    Button {
      onControl(active)
    } label: {
      Image(systemName: active ? "stop.fill" : "play.fill")
        .font(.system(size: 10 * textScale))
        .frame(width: 24, alignment: .trailing)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .conversationActionHover(
      restingColor: palette.mutedText.color, hoverColor: palette.primaryText.color
    )
    .disabled(!active && pending)
    .accessibilityLabel(Text(verbatim: playHint))
    .accessibilityHint(Text(verbatim: playHint))
    .accessibilityIdentifier("overlay-reply-\(active ? "stop" : "play")-\(message.id)")
    if let playback = message.playback {
      let label = ReplyPlaybackCopy.label(state: playback.state, reason: playback.reason)
      OverlayTruncatableFooterTextLayout(minWidth: 24) {
        Text(verbatim: label)
          .lineLimit(1)
          .accessibilityHint(Text(verbatim: label))
          .accessibilityIdentifier("overlay-playback-status-\(message.id)")
      }
    } else if pending {
      OverlayTruncatableFooterTextLayout(minWidth: 24) {
        Text("Requesting playback").lineLimit(1)
      }
    }
  }

  private var copyControl: some View {
    CopyMessageButton(
      text: message.text,
      labelFont: .system(size: 10 * textScale, weight: .semibold),
      restingColor: palette.mutedText.color,
      palette: palette
    )
    .fixedSize()
    .accessibilityIdentifier("overlay-message-copy-\(message.id)")
  }
}

private struct OverlayTruncatableFooterTextLayout: Layout {
  var minWidth: CGFloat

  func sizeThatFits(
    proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) -> CGSize {
    guard let subview = subviews.first else { return .zero }
    if proposal.width == nil {
      let ideal = subview.sizeThatFits(.unspecified)
      return CGSize(width: min(ideal.width, minWidth), height: ideal.height)
    }
    return subview.sizeThatFits(proposal)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    guard let subview = subviews.first else { return }
    subview.place(
      at: bounds.origin,
      proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
  }
}

/// One line for a reply's playback: the bus publishes a state and a reason
/// code, and Swift owns the sentence. A stop the Founder caused (Stop, or a
/// take that began) reads as a stop, never as a failure or a raw code.
enum ReplyPlaybackCopy {
  static func label(state: String, reason: String?) -> String {
    switch reason {
    case "muted": return String(localized: "Automatic playback muted")
    case "stopped": return String(localized: "Speech stopped")
    case "take_started":
      return String(localized: "Speech stopped when a take began")
    case "take_live":
      return String(localized: "Not played while a take was live")
    case "history_unread":
      return String(localized: "Not played while the transcript history was being read")
    case "playback_busy":
      return String(localized: "Not played while another reply was speaking")
    case "credential_missing":
      return String(localized: "Speech failed: no voice credential")
    case "credential_rejected":
      return String(localized: "Speech failed: the voice credential was rejected")
    case "quota_exhausted":
      return String(localized: "Speech failed: the voice quota is used up")
    case "network":
      return String(localized: "Speech failed: no connection to the voice service")
    default: break
    }
    return switch state {
    case "waiting": String(localized: "Waiting for speech")
    case "playing": String(localized: "Speaking")
    case "spoken": String(localized: "Spoken")
    case "failed": String(localized: "Speech failed")
    case "refused": String(localized: "Speech refused")
    case "stopped": String(localized: "Speech stopped")
    default: String(localized: "Reply text retained")
    }
  }
}

enum HeldDeliveryCopy {
  static func countdown(seconds: Int, bundle: Bundle = .main) -> String {
    let format = bundle.localizedString(forKey: "Sending in %lld s", value: nil, table: nil)
    return String(format: format, Int64(max(0, seconds)))
  }
}

/// Transient send-error notice under a conversation composer: appears when a
/// send or partial linked send fails, then dismisses itself after a short
/// display window instead of lingering until the next send.
@MainActor @Observable
final class ComposerSendErrorNoticeState {
  static let defaultDuration: Duration = .seconds(4)
  private(set) var message: String?
  @ObservationIgnored private var dismissal: Task<Void, Never>?

  func reconcile(
    sendError: String?, sending: Bool, reduceMotion: Bool = false,
    duration: Duration = ComposerSendErrorNoticeState.defaultDuration
  ) {
    guard !sending, let sendError, !sendError.isEmpty else {
      dismiss(reduceMotion: reduceMotion)
      return
    }
    show(sendError, reduceMotion: reduceMotion, duration: duration)
  }

  func show(
    _ text: String, reduceMotion: Bool = false,
    duration: Duration = ComposerSendErrorNoticeState.defaultDuration
  ) {
    dismissal?.cancel()
    let animation: Animation? = reduceMotion ? nil : .easeOut(duration: CSMotion.Tempo.hover)
    withAnimation(animation) { message = text }
    dismissal = Task { @MainActor [weak self] in
      try? await Task.sleep(for: duration)
      guard !Task.isCancelled else { return }
      withAnimation(animation) { self?.message = nil }
    }
  }

  func dismiss(reduceMotion: Bool = false) {
    dismissal?.cancel()
    dismissal = nil
    guard message != nil else { return }
    let animation: Animation? = reduceMotion ? nil : .easeOut(duration: CSMotion.Tempo.hover)
    withAnimation(animation) { message = nil }
  }
}

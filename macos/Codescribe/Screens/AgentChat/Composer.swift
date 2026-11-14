import AppKit
import OSLog
import SwiftUI
import UniformTypeIdentifiers

/// Diagnostic breadcrumbs for the attachment staging path. Filter with:
///   log show --predicate 'subsystem == "app.vetcoders.x9bus"' --info
private let attachLog = Logger(
  subsystem: Bundle.main.bundleIdentifier ?? "app.vetcoders.x9bus",
  category: "attachments"
)

/// Bottom composer: the 📎 attach button (image picker), staged-attachment chips,
/// the message field, the ripple mic (shares the dictation core later), and the
/// system-idiom send button. The controls explain themselves through their
/// tooltips and accessibility labels; no static hint strip repeats them under
/// the field (Founder review, round 4). Images stage through three converging
/// paths — picker, drag & drop, and ⌘V paste — all landing in
/// `store.addAttachments`.
struct Composer: View {
  @ObservedObject var store: AgentChatStore
  let overlay: OverlayState
  @State private var fieldFocused = false
  /// Chat text scale (⌘+/-/0) — applied to the message field + placeholder so the
  /// composer input tracks the message bodies. Chrome (chips, icons) keeps its
  /// intrinsic size.
  @Environment(\.csTextScale) private var textScale
  @Environment(\.openWindow) private var openWindow
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// A refused long Fn points here: hint line plus a lit microphone.
  @State private var microphoneHint = ComposerMicrophoneHintState()
  @State private var fieldHeight = ComposerTextLayout.minimumHeight(
    fontSize: ComposerControlMetrics.textSize)
  @State private var previewAttachment: PendingAttachment?
  @State private var attachmentPicker = ConversationAttachmentPicker()
  @State private var attachmentScrollController = OverlayAttachmentScrollController()
  @State private var attachmentGeometryOverflow = OverlayAttachmentStripOverflow()

  // ⌘V interception. The native text editor consumes `paste:` before any
  // SwiftUI `.onPasteCommand` gets a look-in, so pasting an image needs a local
  // key monitor (same pattern as the ⌘+/-/0 monitor in App.swift). Scoped hard:
  // only fires when the composer field itself is focused in this view's own
  // window, so ⌘V in the thread-rail search, Settings, or any other field is
  // untouched.
  @State private var pasteMonitor: Any?
  /// Window hosting this composer — resolved via `hostWindowReader` so the
  /// monitor can ignore key events belonging to other windows.
  @State private var hostWindow: NSWindow?

  // Drag-over is tracked by two OR'd targets so it stays stable as the pointer
  // crosses from the composer padding onto the text field. The outer target
  // (whole strip) bootstraps the drag; the inner clear overlay (above the
  // text view) actually intercepts a drop that lands *on* the field, so the
  // field editor never eats it as pasted path text. See `dropCatcher`.
  @State private var overOuter = false
  @State private var overInner = false
  /// True while an image is being dragged anywhere over the composer.
  private var isDragging: Bool { overOuter || overInner }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      agenticGate

      // Palette sits ABOVE the field: the list grows upward from the
      // caret like every other completion popup on the platform, and the
      // field never jumps down as rows appear.
      paletteOverlay

      if !store.pendingAttachments.isEmpty {
        attachmentChips
      }

      liveAgentCapture

      VStack(alignment: .leading, spacing: ComposerControlMetrics.spacing) {
        ComposerTextView(
          text: $store.draft,
          height: $fieldHeight,
          textScale: textScale,
          isFocused: $fieldFocused,
          history: store.selectedThreadID.map { store.composerHistory(in: $0) } ?? [],
          onSend: { store.send(origin: .enter) },
          onMicrophoneRedirect: { microphoneHint.show(reduceMotion: reduceMotion) }
        )
        .frame(maxWidth: .infinity)
        .frame(height: fieldHeight)
        .accessibilityIdentifier(ComposerAccessibility.textViewIdentifier)

        HStack(spacing: ComposerControlMetrics.spacing) {
          // Attach images (NSOpenPanel → staged chips → vision FFI on send).
          Button(action: pickAttachments) {
            CSIconView(
              icon: .attach,
              size: ComposerControlMetrics.glyphSize
            )
            .frame(
              width: ComposerControlMetrics.hitTargetSize,
              height: ComposerControlMetrics.hitTargetSize
            )
          }
          .conversationActionHover(
            restingColor: store.pendingAttachments.isEmpty
              ? CSColor.textTertiary.opacity(ComposerControlMetrics.restingActionOpacity)
              : CSColor.chromeAccent,
            hoverColor: store.pendingAttachments.isEmpty ? Color.primary : CSColor.chromeAccent
          )
          .help("Attach")
          .accessibilityLabel(Text("Attach an image (PNG, JPEG, GIF, WebP)"))

          Spacer(minLength: 0)

          micButton

          Button(action: performPrimaryAction) {
            ZStack {
              Image(systemName: primaryAction.systemImage)
                .font(.system(size: ComposerControlMetrics.glyphSize, weight: .semibold))
              if primaryAction == .stopping {
                ProgressView()
                  .controlSize(.small)
                  .scaleEffect(0.5)
                  .tint(CSColor.chromeAccent)
              }
            }
            .frame(
              width: ComposerControlMetrics.hitTargetSize,
              height: ComposerControlMetrics.hitTargetSize
            )
          }
          .conversationActionHover(
            restingColor: primaryAction.isSend
              ? CSColor.textTertiary.opacity(ComposerControlMetrics.restingActionOpacity)
              : CSColor.chromeAccent,
            hoverColor: primaryAction.isSend ? Color.primary : CSColor.chromeAccent
          )
          .disabled(!primaryActionEnabled)
          .help(primaryAction.accessibilityLabel)
          .accessibilityIdentifier(ComposerActionAccessibility.identifier)
          .accessibilityLabel(Text(primaryAction.accessibilityLabel))
        }
      }
      .buttonStyle(.plain)
      .padding(.horizontal, ComposerControlMetrics.horizontalPadding)
      .padding(.vertical, ComposerControlMetrics.verticalPadding)
      .modifier(OverlayControlGlass(cornerRadius: CSRadius.composer))
      .overlay {
        if isDragging {
          RoundedRectangle(cornerRadius: CSRadius.composer, style: .continuous)
            .strokeBorder(CSColor.chromeAccent, lineWidth: 1.5)
            .allowsHitTesting(false)
        }
      }
      // Sits above the NSTextField and swallows a drop that lands *on* the
      // field, so the field editor never pastes the path as text. Only
      // hit-testable mid-drag (isDragging) so typing/clicks pass through
      // the rest of the time.
      .overlay(dropCatcher)
      .animation(.easeOut(duration: CSMotion.Tempo.hover), value: isDragging)

      if let notice = store.unsentDictationNotice {
        Text(verbatim: notice)
          .font(CSFont.ui(11, .medium))
          .foregroundStyle(CSColor.amberLight)
          .accessibilityIdentifier("composer.dictation.not-sent")
      }
      if microphoneHint.visible {
        Text(verbatim: ComposerCaretOwnership.microphoneHint)
          .font(CSFont.ui(11, .medium))
          .foregroundStyle(CSColor.chromeAccent)
          .transition(.opacity)
          .accessibilityIdentifier("composer.microphone-hint")
      }
      dictationFeedback
      recoveryDocuments
    }
    // No strip of its own: the Agent window floats this stack in a bottom
    // bar over the conversation, and the turns scroll beneath the field's
    // glass rather than stopping at a divider.
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    // Drag an image from Finder onto the composer to stage it (same path as
    // the 📎 picker). The whole bottom strip is the outer drop area — it
    // bootstraps the drag-over state and catches drops that miss the field;
    // `dropCatcher` handles drops on the field itself.
    .onDrop(of: [.fileURL], isTargeted: $overOuter) { providers in
      handleDrop(providers)
    }
    .background(hostWindowReader)
    .onAppear(perform: installPasteMonitor)
    .onDisappear {
      removePasteMonitor()
      attachmentPicker.cancel()
    }
    .task(id: store.composerFocusRequest) {
      guard store.composerFocusRequest > 0 else { return }
      // The first summon can create the window and request focus in the
      // same run-loop turn. Yield once so the native field editor exists.
      await Task.yield()
      focusNativeComposer()
    }
  }

  private var recoveryDocuments: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(store.composerRecoveryDocuments) { document in
        DisclosureGroup("Recovered text — review before using") {
          ScrollView {
            Text(document.text)
              .font(CSFont.mono(12, .regular))
              .foregroundStyle(CSColor.textTertiary)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
              .csAutohidingScrollers()
          }
          .frame(maxHeight: 160)
          .accessibilityIdentifier("composer.recovery.text." + document.id)
          HStack {
            Button("Insert into current draft") {
              if let threadID = store.selectedThreadID {
                store.insertComposerRecovery(document.id, into: threadID)
              }
            }
            .disabled(store.selectedThreadID == nil)
            .accessibilityIdentifier("composer.recovery.insert." + document.id)
            Button("Copy") {
              Task { @MainActor in
                do {
                  try await UserTextClipboard.copy(document.text, preservingWhitespace: true)
                  // Acknowledge only the snapshot Rust successfully copied.
                  // A newer recovery document must remain retained.
                  store.copyComposerRecovery(document.id) { text in
                    text.utf8.elementsEqual(document.text.utf8)
                  }
                } catch {
                  NSSound.beep()
                }
              }
            }
            .accessibilityIdentifier("composer.recovery.copy." + document.id)
            Button("Dismiss", role: .destructive) {
              store.dismissComposerRecovery(document.id)
            }
            .accessibilityIdentifier("composer.recovery.dismiss." + document.id)
          }
          .buttonStyle(.borderless)
        }
        .padding(8)
        .background(Color.primary.opacity(CSAlpha.subtle))
        .clipShape(RoundedRectangle(cornerRadius: CSRadius.composer))
        .accessibilityIdentifier("composer.recovery.inspect." + document.id)
      }
    }
  }

  private var primaryAction: ComposerActionVisualState {
    ComposerActionVisualState.resolve(
      canSend: store.canSend,
      activePhase: store.selectedComposerTurnPhase
    )
  }

  private var primaryActionEnabled: Bool {
    primaryAction.isEnabled && (primaryAction != .stop || store.canStopSelectedTurn)
  }

  @ViewBuilder
  private var agenticGate: some View {
    if let message = store.agenticBlockMessage {
      HStack(spacing: 9) {
        CSIconView(icon: .warning, size: 11, color: CSColor.amberLight)
        Text(message)
          .font(CSFont.ui(12, .medium))
          .foregroundStyle(Color.primary)
        Spacer(minLength: 8)
        Button("Enter license") {
          SettingsDeepLink.shared.present(.user, anchor: .license)
          openWindow.presentSettings()
        }
        .csFocusRing()
        .font(CSFont.mono(11, .semibold))
        .foregroundStyle(Color.primary)
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 8)
      .background(Color.primary.opacity(CSAlpha.subtle))
      .clipShape(RoundedRectangle(cornerRadius: CSRadius.input, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: CSRadius.input, style: .continuous)
          .strokeBorder(CSColor.hairline(CSAlpha.line), lineWidth: 1)
      )
    }
  }

  /// Slash-command palette. Rendered only while the draft parses as a command,
  /// so an ordinary message never sees it.
  @ViewBuilder
  private var paletteOverlay: some View {
    switch ComposerPaletteQuery.parse(store.draft) {
    case .inactive:
      EmptyView()
    case .commands(let prefix):
      let commands = ComposerPaletteCommand.matching(prefix: prefix)
      if !commands.isEmpty {
        paletteList {
          ForEach(commands, id: \.self) { command in
            paletteRow(
              title: "/\(command.keyword)",
              subtitle: command.summary,
              isCurrent: false
            ) {
              store.draft = ComposerPalette.draft(afterPicking: command)
            }
          }
        }
      }
    case .entries(let command, let filter):
      let entries = ComposerPalette.filter(store.paletteEntries(for: command), by: filter)
      paletteList {
        if entries.isEmpty {
          Text("No matches")
            .font(CSFont.ui(12, .regular))
            .foregroundStyle(CSColor.textTertiary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        } else {
          ForEach(entries) { entry in
            paletteRow(
              title: entry.title,
              subtitle: entry.subtitle,
              isCurrent: entry.isCurrent
            ) {
              store.applyPaletteEntry(entry, for: command)
              store.draft = ComposerPalette.draftAfterApplyingEntry
            }
          }
        }
      }
    }
  }

  private func paletteList<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    ViewThatFits(in: .vertical) {
      VStack(alignment: .leading, spacing: 0) { content() }
        .fixedSize(horizontal: false, vertical: true)
      ScrollView {
        VStack(alignment: .leading, spacing: 0) { content() }
          .csAutohidingScrollers()
      }
    }
    .frame(maxHeight: 190)
    .background(Color.primary.opacity(CSAlpha.fill))
    .clipShape(RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous)
        .strokeBorder(CSColor.chromeAccent.opacity(0.28), lineWidth: 1)
    )
  }

  private func paletteRow(
    title: String,
    subtitle: String?,
    isCurrent: Bool,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 1) {
          Text(title)
            .font(CSFont.mono(12, .semibold))
            .foregroundStyle(Color.primary)
          if let subtitle, !subtitle.isEmpty {
            Text(subtitle)
              .font(CSFont.ui(11, .regular))
              .foregroundStyle(CSColor.textTertiary)
          }
        }
        Spacer(minLength: 8)
        if isCurrent {
          Text("active", comment: "Palette row: the entry currently in use")
            .font(CSFont.mono(10, .medium))
            .foregroundStyle(CSColor.chromeAccent)
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 7)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .csFocusRing()
  }

  private func performPrimaryAction() {
    switch primaryAction {
    case .send:
      store.send(origin: .button)
    case .stop:
      store.stopActiveTurn()
    case .stopping:
      break
    }
  }

  /// W1-B moved the composer onto a native `NSTextView`. Keep the SwiftUI
  /// focus binding in sync, then explicitly make that view first responder so
  /// a newly-created Agent window and an already-visible window behave alike.
  @MainActor
  private func focusNativeComposer() {
    fieldFocused = true
    let window = hostWindow
    DispatchQueue.main.async {
      guard let textView = Self.nativeComposer(in: window?.contentView) else { return }
      window?.makeFirstResponder(textView)
    }
  }

  @MainActor
  private static func nativeComposer(in view: NSView?) -> NSTextView? {
    guard let view else { return nil }
    if let textView = view as? NSTextView,
      textView.accessibilityIdentifier() == "agent-composer-text"
    {
      return textView
    }
    for child in view.subviews {
      if let textView = nativeComposer(in: child) { return textView }
    }
    return nil
  }

  // MARK: Voice-note mic

  /// Live spoken text while Agent/assistive capture owns the mic. Overlay is
  /// hidden on that lane, so the chat has to show the growing sentence.
  @ViewBuilder
  private var liveAgentCapture: some View {
    let live = overlay.activeText.trimmingCharacters(in: .whitespacesAndNewlines)
    if store.dictationOwnsSelectedThread,
      store.dictationPhase == .preparing || store.dictationPhase == .recording,
      !live.isEmpty
    {
      Text(live)
        .font(CSFont.ui(13, .regular))
        .foregroundStyle(Color.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(CSAlpha.subtle))
        .clipShape(RoundedRectangle(cornerRadius: CSRadius.card, style: .continuous))
        .accessibilityIdentifier("agent-live-capture")
    }
  }

  /// The composer mic starts/stops the same Agent route as the menu bar. The
  /// ripple follows the shared controller lifecycle; live words render above
  /// the field from the overlay reducer (the overlay window stays closed).
  private var micButton: some View {
    Button(action: { store.toggleDictation() }) {
      micVisual
        .frame(
          width: ComposerControlMetrics.hitTargetSize,
          height: ComposerControlMetrics.hitTargetSize
        )
        .contentShape(Rectangle())
    }
    .conversationActionHover(
      restingColor: microphoneHint.visible ? CSColor.chromeAccent : CSColor.textTertiary,
      hoverColor: microphoneHint.visible ? CSColor.chromeAccent : Color.primary,
      restingOpacity: micState == .recording || microphoneHint.visible
        ? 1 : ComposerControlMetrics.restingActionOpacity
    )
    .scaleEffect(microphoneHint.visible && !reduceMotion ? 1.18 : 1)
    .disabled(!micState.isEnabled)
    .help(micState.accessibilityLabel)
    .accessibilityIdentifier(ComposerAccessibility.micIdentifier)
    .accessibilityLabel(Text(micState.accessibilityLabel))
    .animation(.easeOut(duration: CSMotion.Tempo.hover), value: store.dictationPhase)
  }

  /// One shared recorder ⇒ the live-capture affordances belong to exactly one
  /// thread: the one the rail was on when the mic was pressed. Browsing to any
  /// other thread mid-sentence shows the honest "busy" mic instead of a ripple
  /// for a dictation that is not landing here.
  private var micState: ComposerMicVisualState {
    guard store.dictationOwnsSelectedThread else { return .blocked }
    switch store.dictationPhase {
    case .preparing: return .preparing
    case .recording: return .recording
    case .idle, .failed: return store.dictationBlocked ? .blocked : .idle
    }
  }

  private var micVisual: some View {
    ZStack(alignment: .bottomTrailing) {
      RippleMic(state: micState)
      if micState == .preparing {
        Circle()
          .fill(CSColor.controlFill)
          .frame(width: 10, height: 10)
          .overlay {
            ProgressView()
              .controlSize(.small)
              .scaleEffect(0.42)
          }
          .offset(x: 2, y: 2)
      }
    }
  }

  /// Small non-modal error line under the input box (permission off, no speech,
  /// STT failure). Self-clears via the store after a few seconds.
  @ViewBuilder
  private var dictationFeedback: some View {
    if case .failed(let message) = store.dictationPhase {
      HStack(spacing: 6) {
        CSIconView(icon: .error, size: 11)
        Text(message)
          .font(CSFont.mono(11, .medium))
      }
      .foregroundStyle(CSColor.amberLight)
      .padding(.leading, 2)
      .transition(.opacity)
    }
  }

  /// Transparent drop target layered over the input box. Hit-testable only
  /// while a drag is in progress, so it intercepts a field drop (beating the
  /// native text editor) without blocking clicks/typing at rest. Its own
  /// `isTargeted` binding keeps `isDragging` true while the pointer is over the
  /// field even as the outer target reports false — no highlight flicker.
  private var dropCatcher: some View {
    Color.clear
      .contentShape(Rectangle())
      .onDrop(of: [.fileURL], isTargeted: $overInner) { providers in
        handleDrop(providers)
      }
      .allowsHitTesting(isDragging)
  }

  // MARK: Attachment chips

  private var effectiveAttachmentOverflow: OverlayAttachmentStripOverflow {
    if attachmentScrollController.overflow.measured {
      return attachmentScrollController.overflow
    }
    return attachmentGeometryOverflow
  }

  private var showsLeadingAttachmentArrow: Bool {
    store.pendingAttachments.count > 1 && effectiveAttachmentOverflow.leading
  }

  private var showsTrailingAttachmentArrow: Bool {
    guard store.pendingAttachments.count > 1 else { return false }
    if !effectiveAttachmentOverflow.measured { return true }
    return effectiveAttachmentOverflow.trailing
  }

  private var attachmentChips: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(store.pendingAttachments) { attachment in
          HStack(spacing: 6) {
            Button {
              if AttachmentPreviewPresentation.usesWindow() {
                presentPreviewWindow(for: attachment)
              } else {
                previewAttachment = attachment
              }
            } label: {
              HStack(spacing: 6) {
                CSIconView(icon: .photo, size: 11, color: CSColor.chromeAccent)
                Text(attachment.name)
                  .font(CSFont.mono(11, .medium))
                  .foregroundStyle(Color.primary)
                  .lineLimit(1)
                  .truncationMode(.middle)
                  .frame(maxWidth: 160)
              }
            }
            .csFocusRing()
            .help("Preview attachment")
            Button(action: { store.removeAttachment(attachment.id) }) {
              CSIconView(icon: .close, size: 9, weight: .bold, color: CSColor.textTertiary)
            }
            .csFocusRing()
            .help("Remove attachment")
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
      }
      .padding(.horizontal, 2)
      // The chips keep their own sideways scrolling; the pin only makes sure
      // a scroller the system forces back is the overlay one.
      .csAutohidingScrollers(.includesHorizontal)
      .background(OverlayAttachmentScrollBridge(controller: attachmentScrollController))
    }
    .onScrollGeometryChange(for: OverlayAttachmentStripOverflow.self) { geometry in
      let contentWidth = geometry.contentSize.width
      let visible = geometry.visibleRect
      guard contentWidth > 0, visible.width > 0 else {
        return OverlayAttachmentStripOverflow()
      }
      return OverlayAttachmentStripOverflow(
        measured: true,
        leading: visible.minX > 1,
        trailing: visible.maxX < contentWidth - 1
      )
    } action: { _, updated in
      if attachmentGeometryOverflow != updated {
        attachmentGeometryOverflow = updated
      }
    }
    .frame(maxHeight: 30)
    .overlay(alignment: .leading) {
      if showsLeadingAttachmentArrow {
        attachmentArrowButton(
          symbol: "chevron.left",
          label: String(localized: "Previous"),
          identifier: "composer-attachments-previous",
          action: { attachmentScrollController.scrollBackward() }
        )
      }
    }
    .overlay(alignment: .trailing) {
      if showsTrailingAttachmentArrow {
        attachmentArrowButton(
          symbol: "chevron.right",
          label: String(localized: "Next"),
          identifier: "composer-attachments-next",
          action: { attachmentScrollController.scrollForward() }
        )
      }
    }
    .sheet(item: $previewAttachment) { attachment in
      AttachmentPreviewSheet(
        attachment: attachment.previewAttachment,
        onRemove: {
          store.removeAttachment(attachment.id)
          previewAttachment = nil
        }
      )
    }
  }

  private func attachmentArrowButton(
    symbol: String,
    label: String,
    identifier: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 10, weight: .semibold))
        .frame(width: 24, height: 24)
        .background(
          Circle()
            .fill(CSColor.controlFill)
        )
        .overlay(
          Circle()
            .strokeBorder(Color.primary.opacity(CSAlpha.line), lineWidth: 1)
        )
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .conversationActionHover(
      restingColor: CSColor.textTertiary,
      hoverColor: Color.primary,
      restingOpacity: 0.9
    )
    .help(label)
    .accessibilityLabel(Text(verbatim: label))
    .accessibilityIdentifier(identifier)
  }

  /// Nightly: the preview as its own window above the chat. Markup's
  /// annotated copy takes the staged slot (same id), the original stays on disk.
  private func presentPreviewWindow(for attachment: PendingAttachment) {
    let store = store
    let id = attachment.id
    AttachmentPreviewWindowController.present(
      attachment.previewAttachment,
      onRemove: { _ in store.removeAttachment(id) },
      onAnnotated: { _, annotated in store.replaceAttachment(id, with: annotated) })
  }

  // MARK: Image picker

  private func pickAttachments() {
    attachmentPicker.present { panel in
      panel.allowsMultipleSelection = true
      panel.canChooseDirectories = false
      panel.canChooseFiles = true
      panel.prompt = String(localized: "Attach", comment: "Open panel confirm button")
      panel.message = String(localized: "Attach images to send to the Agent")
      // Restrict to the vision-supported image types the bridge actually loads.
      panel.allowedContentTypes = [.png, .jpeg, .gif, .webP, .bmp, .tiff]
      attachLog.info("pickAttachments: presenting NSOpenPanel (modeless begin)")
    } completion: { response, urls in
      let ok = response == .OK
      let names = urls.map { $0.lastPathComponent }.joined(separator: ", ")
      attachLog.info(
        "pickAttachments completion: response=\(ok ? "OK" : "cancel", privacy: .public) urls=\(urls.count, privacy: .public) files=[\(names, privacy: .public)]"
      )
      guard ok else { return }
      Task { @MainActor in store.addAttachments(urls) }
    }
  }

  // MARK: Drag & drop

  /// Image types accepted by the drop area — mirrors the NSOpenPanel picker so
  /// the two staging paths agree on what counts as an image.
  private static let acceptedImageTypes: [UTType] = [.png, .jpeg, .gif, .webP, .bmp, .tiff]

  /// Handle a batch of dropped file providers. Loads each file URL off-main,
  /// then stages the image ones via the existing `store.addAttachments` path
  /// (chips + send parity). Non-image files are rejected with a breadcrumb.
  /// Returns true when at least one file-URL provider was accepted for loading.
  private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
    let fileProviders = providers.filter {
      $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
    }
    attachLog.info(
      "onDrop: providers=\(providers.count, privacy: .public) fileURL=\(fileProviders.count, privacy: .public)"
    )
    guard !fileProviders.isEmpty else { return false }

    for provider in fileProviders {
      _ = provider.loadObject(ofClass: URL.self) { url, error in
        guard let url else {
          attachLog.error(
            "onDrop: failed to load dropped URL: \(error?.localizedDescription ?? "nil", privacy: .public)"
          )
          return
        }
        Task { @MainActor in ingestFileURL(url, source: "onDrop") }
      }
    }
    return true
  }

  /// Stage a single dropped/pasted file if it is an accepted image type,
  /// otherwise log the rejection. Called on the main actor per resolved URL —
  /// the shared convergence point for the drag & drop and ⌘V staging paths.
  @MainActor
  private func ingestFileURL(_ url: URL, source: String) {
    let type = UTType(filenameExtension: url.pathExtension)
    let isImage =
      type.map { candidate in
        Self.acceptedImageTypes.contains { candidate.conforms(to: $0) }
      } ?? false
    guard isImage else {
      attachLog.info(
        "\(source, privacy: .public): rejected non-image name=\(url.lastPathComponent, privacy: .public) ext=\(url.pathExtension, privacy: .public)"
      )
      return
    }
    if ConversationClipboardAttachment.isTIFFFile(url) {
      do {
        let raw = try Data(contentsOf: url)
        let png = try ConversationClipboardAttachment.pngData(fromTIFF: raw)
        let saved = URL(fileURLWithPath: try savePastedImage(data: png))
        store.addAttachments([saved])
        return
      } catch {
        attachLog.error(
          "\(source, privacy: .public): failed to transcode TIFF name=\(url.lastPathComponent, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
        )
        return
      }
    }
    store.addAttachments([url])
  }

  // MARK: ⌘V paste

  /// Where a ⌘V in the composer should route, decided from what the pasteboard
  /// holds. Pure so the 8-combination matrix is unit-testable.
  enum PasteDisposition: Equatable {
    /// File URLs on the pasteboard (Finder copy) → stage the image ones.
    case stageFiles
    /// An image payload → persist in the app's asset store and stage it.
    case stageImage
    /// Text present (or nothing usable) → let the field editor paste normally.
    case passthroughText
  }

  /// Decision table for a composer paste. File URLs win outright; a pasteboard
  /// image wins over its optional filename/URL text representation.
  static func pasteDisposition(hasFileURLs: Bool, hasImage: Bool, hasText: Bool) -> PasteDisposition
  {
    if hasFileURLs { return .stageFiles }
    if hasImage { return .stageImage }
    return .passthroughText
  }

  /// One local key monitor for ⌘V. Installed while the composer is on screen;
  /// events for other windows or without composer-field focus pass through
  /// untouched, so search fields and Settings keep native paste behaviour.
  private func installPasteMonitor() {
    guard pasteMonitor == nil else { return }
    pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      let characters = event.charactersIgnoringModifiers?.lowercased()
      let modifierFlags = event.modifierFlags
      let windowNumber = event.windowNumber
      // Local key monitors always deliver on the main thread; assume the
      // main actor only after the non-Sendable NSEvent has been reduced to
      // Sendable value fields.
      let consumed = MainActor.assumeIsolated {
        guard
          isComposerPasteEvent(
            characters: characters,
            modifierFlags: modifierFlags,
            windowNumber: windowNumber
          )
        else { return false }
        return handlePaste(NSPasteboard.general)
      }
      return consumed ? nil : event
    }
  }

  private func removePasteMonitor() {
    if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
    pasteMonitor = nil
  }

  /// True only for a plain ⌘V aimed at this composer: field focused, event in
  /// our own window, no other modifiers (⌘⇧V paste-and-match-style passes on).
  @MainActor
  private func isComposerPasteEvent(
    characters: String?,
    modifierFlags: NSEvent.ModifierFlags,
    windowNumber: Int
  ) -> Bool {
    guard fieldFocused, let hostWindow, windowNumber == hostWindow.windowNumber else {
      return false
    }
    let flags = modifierFlags.intersection(.deviceIndependentFlagsMask)
    // ⌘ alone — shift/option/control bail (⌘⇧V stays native), but stray
    // state flags like capsLock must not defeat the match.
    guard flags.contains(.command),
      flags.isDisjoint(with: [.shift, .option, .control])
    else { return false }
    return characters == "v"
  }

  /// Route a composer ⌘V. Returns true when the event was consumed by staging
  /// (the field editor must not also paste), false to pass it through as text.
  @MainActor
  private func handlePaste(_ pasteboard: NSPasteboard) -> Bool {
    let fileURLs =
      (pasteboard.readObjects(
        forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]
      ) as? [URL]) ?? []
    let hasImage = pasteboard.availableType(from: [.png, .tiff]) != nil
    let hasText = pasteboard.availableType(from: [.string]) != nil
    let disposition = Self.pasteDisposition(
      hasFileURLs: !fileURLs.isEmpty, hasImage: hasImage, hasText: hasText
    )
    attachLog.info(
      "paste: fileURLs=\(fileURLs.count, privacy: .public) hasImage=\(hasImage, privacy: .public) hasText=\(hasText, privacy: .public) disposition=\(String(describing: disposition), privacy: .public)"
    )
    switch disposition {
    case .stageFiles:
      for url in fileURLs { ingestFileURL(url, source: "paste") }
      return true
    case .stageImage:
      stagePastedImage(pasteboard)
      return true
    case .passthroughText:
      return false
    }
  }

  /// Persist clipboard bytes in the canonical asset store before staging.
  @MainActor
  private func stagePastedImage(_ pasteboard: NSPasteboard) {
    do {
      guard let pngData = try ConversationClipboardImage.png(from: pasteboard) else { return }
      let url = URL(fileURLWithPath: try savePastedImage(data: pngData))
      attachLog.info(
        "paste: staged clipboard image bytes=\(pngData.count, privacy: .public) file=\(url.lastPathComponent, privacy: .public)"
      )
      store.addAttachments([url])
    } catch {
      attachLog.error(
        "paste: failed to write clipboard image: \(error.localizedDescription, privacy: .public)"
      )
    }
  }

  /// Invisible probe resolving the NSWindow this composer lives in, so the
  /// paste monitor can discriminate our window from Settings / the overlay.
  /// Identity-guarded so re-reporting the same window can't loop view updates.
  private var hostWindowReader: some View {
    WindowReader { window in
      if hostWindow !== window { hostWindow = window }
    }
  }
}

enum ComposerControlMetrics {
  static let glyphSize: CGFloat = 16
  static let hitTargetSize: CGFloat = 28
  static let textSize: CGFloat = 14
  static let textVerticalInset: CGFloat = 5
  static let spacing: CGFloat = 8
  static let horizontalPadding: CGFloat = 12
  static let verticalPadding: CGFloat = 8
  static let restingActionOpacity = 0.75
  static let syncSurfaceTintOpacity = 0.08
  static let syncSurfaceTintReducedTransparencyOpacity = 0.12
  static let syncSurfaceBorderOpacity = 0.28
  static let conversationEditorMaximumLines = 6
  static let conversationEditorMaximumHeight: CGFloat = conversationEditorMaximumHeight(
    lineHeight: ComposerTextLayout.lineHeight(fontSize: textSize))

  static func conversationEditorMaximumHeight(
    lineHeight: CGFloat, actionHeight: CGFloat = hitTargetSize
  ) -> CGFloat {
    CGFloat(conversationEditorMaximumLines) * max(1, lineHeight)
      + ComposerTextLayout.verticalPadding + actionHeight
  }

  // Inline agent cards share the stacked editor and toolbar, with less chrome.
  static let intercomGlyphSize: CGFloat = 14
  static let intercomSpacing: CGFloat = 4
  static let intercomHorizontalPadding: CGFloat = 8
  static let intercomVerticalPadding: CGFloat = 4
  static let intercomMinimumHeight = intercomComposerHeight(editorHeight: 0, scale: 1)

  /// Reserve a bounded supplementary region even before reply/attachment content
  /// arrives. Pasting must not raise admission and unmount the active editor.
  static func intercomSupplementaryHeight(scale: CGFloat) -> CGFloat {
    let line = ceil(NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: 11 * scale)))
    return 3 * line + 4 + 30 + intercomSpacing
  }

  /// Single-row compact corner composer (`+`, editable field, microphone and
  /// Send on one row). Optional reply/attachment trays scroll inside
  /// `intercomSupplementaryHeight(scale:)` once present and do not inflate
  /// resting admission; external conversation insets are additional.
  static func intercomComposerHeight(editorHeight: CGFloat, scale: CGFloat) -> CGFloat {
    let lineHeight = ComposerTextLayout.lineHeight(fontSize: textSize * scale)
    let actionHeight = min(hitTargetSize, 2 * lineHeight)
    let verticalPadding = min(
      intercomVerticalPadding, max(0, (2 * lineHeight - actionHeight) / 2))
    let minimumRowHeight = max(
      actionHeight,
      ComposerTextLayout.resolve(contentHeight: 0, lineHeight: lineHeight).height)
    return max(minimumRowHeight, editorHeight) + 2 * verticalPadding
  }

  /// The editor and toolbar occupy separate rows. Budget all three controls,
  /// including the leading spacer's gap, and a six-em prose viewport at scale.
  static func intercomComposerMinimumWidth(scale: CGFloat) -> CGFloat {
    let toolbarWidth = 3 * hitTargetSize + 3 * intercomSpacing
    let editorWidth = 6 * textSize * scale
    return max(toolbarWidth, editorWidth) + 2 * intercomHorizontalPadding
  }
}

enum ComposerActionAccessibility {
  static let identifier = "agent-composer-primary-action"
}

/// Pure Send/Stop/Stopping projection used by the view and focused tests.
enum ComposerActionVisualState: Equatable {
  case send(enabled: Bool)
  case stop
  case stopping

  static func resolve(canSend: Bool, activePhase: ComposerTurnPhase?) -> ComposerActionVisualState {
    switch activePhase {
    case .thinking?, .streaming?: return .stop
    case .cancelling?: return .stopping
    case nil: return .send(enabled: canSend)
    }
  }

  var isEnabled: Bool {
    switch self {
    case .send(let enabled): return enabled
    case .stop: return true
    case .stopping: return false
    }
  }

  var accessibilityLabel: String {
    switch self {
    case .send: return String(localized: "Send message")
    case .stop: return String(localized: "Stop response")
    case .stopping: return String(localized: "Stopping response")
    }
  }

  var isSend: Bool {
    if case .send = self { return true }
    return false
  }

  var systemImage: String { isSend ? "paperplane.fill" : "stop.fill" }
}

/// Minimal probe reporting the `NSWindow` that hosts a SwiftUI hierarchy. The
/// composer's ⌘V monitor uses it to scope key events to its own window; the
/// resolve callback fires async because `window` is nil until the view lands
/// in a window, and mutating view state mid-update is illegal.
private struct WindowReader: NSViewRepresentable {
  var onResolve: (NSWindow?) -> Void

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    DispatchQueue.main.async { [weak view] in onResolve(view?.window) }
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    DispatchQueue.main.async { [weak nsView] in onResolve(nsView?.window) }
  }
}

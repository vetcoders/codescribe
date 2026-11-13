import SwiftUI

/// How much of the Agent header fits its band. Each step sheds the least
/// important element first, so a narrow window never squeezes the title into
/// slivers of its first letters (Founder, 2026-11-11).
enum AgentHeaderDensity: Int, CaseIterable, Equatable {
  /// Title and model, the developer mode caption and the labelled Context.
  case full
  /// The developer mode caption is decoration and goes first.
  case withoutCaption
  /// Context keeps its action and accessibility name as an icon.
  case compactContext
  /// Last resort: the actions stay, the title leaves whole.
  case withoutIdentity

  /// Below this width a one-line title reads as fragments, not as a title.
  static let identityMinWidth: CGFloat = 120

  var showsCaption: Bool { self == .full }
  var compactsContext: Bool { rawValue >= Self.compactContext.rawValue }
  var showsIdentity: Bool { self != .withoutIdentity }
}

/// Reports the density the header settled on; read by layout tests.
struct AgentHeaderDensityKey: PreferenceKey {
  static let defaultValue: AgentHeaderDensity? = nil

  static func reduce(value: inout AgentHeaderDensity?, nextValue: () -> AgentHeaderDensity?) {
    value = nextValue() ?? value
  }
}

/// The header row of the Agent window: wordmark, conversation identity and the
/// trailing actions. It owns the order in which they give way to width.
struct AgentHeaderBar<Wordmark: View, Identity: View, Trailing: View>: View {
  let hasIdentity: Bool
  let wordmark: Wordmark
  let identity: Identity
  @ViewBuilder let trailing: (AgentHeaderDensity) -> Trailing

  var body: some View {
    // The first row whose ideal width fits is shown. The identity declares
    // its legible minimum as that ideal, then grows into the space it gets.
    ViewThatFits(in: .horizontal) {
      row(.full)
      row(.withoutCaption)
      row(.compactContext)
      row(.withoutIdentity)
    }
  }

  private func row(_ density: AgentHeaderDensity) -> some View {
    HStack(spacing: 12) {
      wordmark
      if hasIdentity && density.showsIdentity {
        identity
          .frame(
            minWidth: AgentHeaderDensity.identityMinWidth,
            idealWidth: AgentHeaderDensity.identityMinWidth,
            alignment: .leading)
      }
      Spacer(minLength: 12)
      trailing(density)
    }
    .preference(key: AgentHeaderDensityKey.self, value: density)
  }
}

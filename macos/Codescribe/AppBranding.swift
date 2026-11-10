import Foundation

/// Product-facing names follow the bundle identity. X9Bus and the legacy
/// Codescribe build share implementation while keeping separate UI branding.
enum AppBranding {
  static let x9busBundleIdentifier = "com.vetcoders.x9bus"

  static func isX9bus(bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> Bool {
    bundleIdentifier == x9busBundleIdentifier
  }

  static func productName(bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> String {
    isX9bus(bundleIdentifier: bundleIdentifier) ? "X9Bus" : "Codescribe"
  }

  static func wordmark(bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> String {
    isX9bus(bundleIdentifier: bundleIdentifier) ? "X9Bus" : "codescribe"
  }

  static func localized(
    bundleIdentifier: String? = Bundle.main.bundleIdentifier,
    x9bus: LocalizedStringResource,
    codescribe: LocalizedStringResource
  ) -> String {
    String(localized: isX9bus(bundleIdentifier: bundleIdentifier) ? x9bus : codescribe)
  }
}

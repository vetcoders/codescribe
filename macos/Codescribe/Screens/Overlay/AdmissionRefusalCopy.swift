import Foundation

/// Interface-language headline for an acoustic admission refusal.
///
/// Rust keeps the English headline and the diagnostic message on the
/// presentation event. A known `code` is painted through the String Catalog.
/// An unknown code keeps the fallback headline.
enum AdmissionRefusalCopy {
  static func headline(code: String, fallback: String) -> String {
    headline(
      code: code,
      fallback: fallback,
      locale: InterfaceLanguage.preferred(from: Bundle.main.preferredLocalizations).locale)
  }

  static func headline(code: String, fallback: String, locale: Locale) -> String {
    switch code {
    case "admission_calibration_missing", "admission_calibration_no_profile":
      return String(
        localized: LocalizedStringResource(
          "Microphone calibration required",
          locale: locale,
          comment: "Admission refusal when microphone calibration is missing"))
    case "admission_calibration_refused", "admission_calibration_unusable":
      return String(
        localized: LocalizedStringResource(
          "Stored microphone calibration cannot be used",
          locale: locale,
          comment: "Admission refusal when stored microphone calibration cannot be used"))
    case "admission_microphone_permission_unavailable":
      return String(
        localized: LocalizedStringResource(
          "Microphone access is unavailable",
          locale: locale,
          comment: "Admission refusal when microphone permission blocks recording"))
    case "admission_speech_recognition_unavailable":
      return String(
        localized: LocalizedStringResource(
          "Speech Recognition is unavailable",
          locale: locale,
          comment: "Admission refusal when Speech Recognition is unavailable"))
    case "admission_capture_device_unavailable":
      return String(
        localized: LocalizedStringResource(
          "No microphone is available",
          locale: locale,
          comment: "Admission refusal when no microphone is available"))
    case "admission_seal_lane_disarmed":
      return String(
        localized: LocalizedStringResource(
          "Recording admission is disabled",
          locale: locale,
          comment: "Admission refusal when recording admission is disabled"))
    case "admission_seal_vad_unavailable":
      return String(
        localized: LocalizedStringResource(
          "Speech detection is unavailable",
          locale: locale,
          comment: "Admission refusal when speech detection is unavailable"))
    default:
      return fallback
    }
  }

  private static var interfaceLocale: Locale {
    InterfaceLanguage.preferred(from: Bundle.main.preferredLocalizations).locale
  }

  /// Short headline for a take that keeps recording while nothing it says can
  /// be committed (`transcription_unavailable`), and for the reason a channel
  /// message was refused. It never says recording failed.
  static func unavailableHeadline(code: String) -> String {
    unavailableHeadline(code: code, locale: interfaceLocale)
  }

  static func unavailableHeadline(code: String, locale: Locale) -> String {
    switch code {
    case "admission_calibration_refused", "admission_calibration_unusable":
      return String(
        localized: LocalizedStringResource(
          "Microphone needs recalibration",
          locale: locale,
          comment:
            "Short notice: the stored microphone calibration cannot be used, for any reason"))
    default:
      return headline(
        code: code, fallback: transcriptionUnavailable(locale: locale), locale: locale)
    }
  }

  static func transcriptionUnavailable(locale: Locale) -> String {
    String(
      localized: LocalizedStringResource(
        "Transcription unavailable",
        locale: locale,
        comment: "Settings health footer, sentence case"))
  }

  /// Headline for a voice message to an agent channel that was refused before
  /// the microphone opened: nothing was recorded and nothing was sent.
  static func messageNotSent() -> String {
    messageNotSent(locale: interfaceLocale)
  }

  static func messageNotSent(locale: Locale) -> String {
    String(
      localized: LocalizedStringResource(
        "Message not sent",
        locale: locale,
        comment: "A voice message to an agent was refused before recording started"))
  }

  /// The repair action for a blocker code. Calibration codes name the action;
  /// every other code opens the same readiness section of Settings › Audio.
  static func repairAction(code: String, locale: Locale) -> String {
    if AdmissionCode.calibration.contains(code) {
      return String(localized: LocalizedStringResource("Calibrate microphone", locale: locale))
    }
    return String(
      localized: LocalizedStringResource(
        "Open Audio settings",
        locale: locale,
        comment: "Open Settings › Audio from setup to repair recording readiness"))
  }
}

/// The tray's persistent notice while transcription is unavailable: one line
/// naming the precise cause, which is itself the repair action.
struct TranscriptionReadinessNotice: Equatable {
  let code: String
  let title: String
  let actionTitle: String

  init(code: String, locale: Locale) {
    self.code = code
    title = AdmissionRefusalCopy.unavailableHeadline(code: code, locale: locale)
    actionTitle = AdmissionRefusalCopy.repairAction(code: code, locale: locale)
  }

  init(code: String) {
    self.init(
      code: code,
      locale: InterfaceLanguage.preferred(from: Bundle.main.preferredLocalizations).locale)
  }
}

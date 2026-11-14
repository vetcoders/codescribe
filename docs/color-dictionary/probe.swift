import AppKit
import Foundation

// The bridge-dependent indicator colors are not consumed by OverlayAppearancePalette.
// Stub exists solely so the unchanged Tokens.swift compiles; these values are never measured.
enum IndicatorState { case recording, agentQuiet }
enum IndicatorPalette {
  static func opaqueColor(_ state: IndicatorState) -> NSColor { fatalError("Indicator palette is outside this probe") }
}

let app = NSApplication.shared
let contrastEnabled = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
let named: [(String, NSColor)] = [
  ("systemIndigo", .systemIndigo), ("systemYellow", .systemYellow),
  ("systemRed", .systemRed), ("systemGreen", .systemGreen),
  ("labelColor", .labelColor), ("secondaryLabelColor", .secondaryLabelColor),
  ("tertiaryLabelColor", .tertiaryLabelColor), ("systemOrange", .systemOrange),
  ("separatorColor", .separatorColor), ("controlAccentColor", .controlAccentColor),
  ("controlBackgroundColor", .controlBackgroundColor), ("windowBackgroundColor", .windowBackgroundColor),
  ("textBackgroundColor", .textBackgroundColor), ("white", .white),
  ("CSPalette.terracotta", CSPalette.terracotta), ("CSPalette.terracottaLight", CSPalette.terracottaLight),
  ("CSPalette.sheet", CSPalette.sheet), ("CSPalette.accentWash", CSPalette.accentWash)
]
let appearances: [(String, NSAppearance.Name)] = [
  ("aqua", .aqua), ("darkAqua", .darkAqua),
  ("accessibilityHighContrastAqua", .accessibilityHighContrastAqua),
  ("accessibilityHighContrastDarkAqua", .accessibilityHighContrastDarkAqua)
]
func sample(_ color: NSColor, _ appearance: NSAppearance) -> [String: Any] {
  var resolved: NSColor?
  appearance.performAsCurrentDrawingAppearance {
    resolved = NSColor(cgColor: color.cgColor)?.usingColorSpace(.sRGB)
  }
  guard let c = resolved else { fatalError("sRGB conversion failed") }
  let rgb = [Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)]
  let bytes = rgb.map { Int(($0 * 255).rounded()) }
  return ["red": rgb[0], "green": rgb[1], "blue": rgb[2], "alpha": Double(c.alphaComponent),
          "approx_hex": String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2])]
}
func token(_ t: OverlayColorToken) -> [String: Any] {
  let c = t.components
  return ["red": c.red, "green": c.green, "blue": c.blue, "alpha": t.alpha,
          "hex": String(format: "#%06X", t.rgb)]
}
func palette(_ p: OverlayAppearancePalette, _ shades: [SheetShade]) -> [String: Any] {
  let roles: [(String, OverlayColorToken)] = [
    ("desktopBackground", p.desktopBackground), ("border", p.border), ("primaryText", p.primaryText),
    ("bodyText", p.bodyText), ("mutedText", p.mutedText), ("listeningStatus", p.listeningStatus),
    ("processingStatus", p.processingStatus), ("microphoneWarning", p.microphoneWarning),
    ("successStatus", p.successStatus), ("errorStatus", p.errorStatus), ("agentAccent", p.agentAccent),
    ("uncertainWord", p.uncertainWord), ("lexiconMarker", p.lexiconMarker)]
  var result = Dictionary(uniqueKeysWithValues: roles.map { ($0.0, token($0.1)) }) as [String: Any]
  result["shadowOpacity"] = p.shadowOpacity
  result["microphoneWarningContrastBySheet"] = Dictionary(uniqueKeysWithValues: shades.map { shade in
    let bg = OverlayColorToken(shade.hex)
    return (shade.rawValue, OverlayColorToken.contrastRatio(foreground: p.microphoneWarning, surface: bg, background: bg))
  })
  return result
}
var samples: [String: Any] = [:]
var matches: [String: Any] = [:]
for (name, appearanceName) in appearances {
  guard let appearance = NSAppearance(named: appearanceName) else { fatalError("Unavailable appearance: \(name)") }
  matches[name] = ["appearance_name": appearance.name.rawValue, "best_match": appearance.bestMatch(from: appearances.map { $0.1 })?.rawValue ?? "none"]
  samples[name] = Dictionary(uniqueKeysWithValues: named.map { ($0.0, sample($0.1, appearance)) })
}
let data: [String: Any] = [
  "accessibility_increase_contrast": contrastEnabled,
  "accessibility_reduce_transparency": reduceTransparency,
  "application_effective_appearance": app.effectiveAppearance.name.rawValue,
  "source_revision": "76ae4127a5d1b03e888104ebd3732fe093c5174e",
  "macos_version": ProcessInfo.processInfo.operatingSystemVersionString,
  "note": "AppKit semantic samples in forced drawing appearances; palette uses its own aqua/darkAqua mapping and isolated probe process defaults.",
  "appearance_matching": matches,
  "appkit": samples,
  "overlay_palette": ["light": palette(.light, SheetShade.lightChoices), "dark": palette(.dark, SheetShade.darkChoices)]
]
let json = try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
FileHandle.standardOutput.write(json)
FileHandle.standardOutput.write(Data("\n".utf8))

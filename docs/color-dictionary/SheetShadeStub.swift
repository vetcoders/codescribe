import Foundation
// Exact shade sets and default choices from AppearancePreference.swift at 76ae4127.
// No persisted app preferences are read by this standalone probe.
enum SheetShade: String {
  case todayDark = "16161C", softGraphite = "1B1B1D", warmCarbon = "201F1E", nightlyDark = "070707"
  case todayLight = "F6F3EE", limestone = "DED9D3", travertine = "D9D3CD", nightlyLight = "F0F0F0"
  var hex: UInt32 { UInt32(rawValue, radix: 16)! }
  static let darkChoices: [SheetShade] = [.todayDark, .softGraphite, .warmCarbon, .nightlyDark]
  static let lightChoices: [SheetShade] = [.todayLight, .limestone, .travertine, .nightlyLight]
}
final class SheetShadePreference {
  static let shared = SheetShadePreference()
  func current(dark: Bool) -> SheetShade { dark ? .todayDark : .todayLight }
}

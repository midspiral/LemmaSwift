import SwiftUI

enum GamePalette {
  static let background = Color(uiColor: .systemGroupedBackground)
  static let surface = Color(uiColor: .secondarySystemGroupedBackground)
  static let elevatedSurface = Color(uiColor: .systemBackground)
  static let keyboardSurface = Color(uiColor: .tertiarySystemFill)
  static let border = Color(uiColor: .separator)
  static let text = Color.primary
  static let secondaryText = Color.secondary

  static let accent = adaptive(light: 0x2563EB, dark: 0x78A6FF)
  static let correct = adaptive(light: 0x2E7D32, dark: 0x7CCB8A)
  static let present = adaptive(light: 0x8A6100, dark: 0xE7C75F)
  static let absent = adaptive(light: 0x5F6368, dark: 0xA3A6AA)

  static let onCorrect = adaptive(light: 0xFFFFFF, dark: 0x102113)
  static let onPresent = adaptive(light: 0xFFFFFF, dark: 0x241E08)
  static let onAbsent = adaptive(light: 0xFFFFFF, dark: 0x17191B)

  private static func adaptive(light: UInt32, dark: UInt32) -> Color {
    Color(
      uiColor: UIColor { traits in
        UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
      }
    )
  }
}

enum GameTypography {
  static let brand = Font.system(.title2, design: .rounded, weight: .black)
  static let tile = Font.system(.title2, design: .rounded, weight: .heavy)
  static let key = Font.system(.callout, design: .rounded, weight: .bold)
  static let sectionTitle = Font.system(.headline, design: .rounded, weight: .bold)
}

extension UIColor {
  fileprivate convenience init(hex: UInt32) {
    let red = CGFloat((hex >> 16) & 0xFF) / 255
    let green = CGFloat((hex >> 8) & 0xFF) / 255
    let blue = CGFloat(hex & 0xFF) / 255
    self.init(red: red, green: green, blue: blue, alpha: 1)
  }
}

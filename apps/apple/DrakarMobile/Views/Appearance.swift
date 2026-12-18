import SwiftUI

/// Light, dark, or as the phone is: Settings › Appearance.
enum Appearance: String, CaseIterable, Identifiable {
  case auto, light, dark

  static let key = "drakar.mobile.appearance"

  var id: Self { self }

  var scheme: ColorScheme? {
    switch self {
    case .auto: nil
    case .light: .light
    case .dark: .dark
    }
  }

  /// For a window made by hand, which no SwiftUI root colours.
  var style: UIUserInterfaceStyle {
    switch self {
    case .auto: .unspecified
    case .light: .light
    case .dark: .dark
    }
  }

  static var stored: Appearance {
    UserDefaults.standard.string(forKey: key).flatMap(Appearance.init(rawValue:)) ?? .auto
  }

  var label: LocalizedStringKey {
    switch self {
    case .auto: "Automatic"
    case .light: "Light"
    case .dark: "Dark"
    }
  }
}

extension View {
  /// Draws the app's root as Settings › Appearance says. The lock cover's window takes it
  /// from `Appearance.stored` (`AppLock.updateWindow`).
  func appearance() -> some View { modifier(AppearanceRoot()) }
}

private struct AppearanceRoot: ViewModifier {
  @AppStorage(Appearance.key) private var appearance = Appearance.auto

  func body(content: Content) -> some View {
    content.preferredColorScheme(appearance.scheme)
  }
}

/// The Mac app's dark greys, read off its windows, in place of the phone's black: the ground
/// its transcript lies on (#282828), a card on it (#303030), and what is set into a card, an
/// output or a diff (#3F3F3F). Light is the system's own, as the Mac's is.
///
/// The Mac names none of these: it draws with the system's window and background styles. The
/// values are pixels of `Screenshots/macos/golden/session~dark.png` (2026-12-18); resolving
/// the styles off screen, in an `ImageRenderer`, gives other greys (#3C3C3C for the ground).
extension Color {
  /// Under a transcript, a plan, the lock cover.
  static let ground = dark(0x28, light: .systemBackground)
  /// Under a list or a form.
  static let listGround = dark(0x28, light: .systemGroupedBackground)
  /// A list's or a form's row.
  static let row = dark(0x30, light: .secondarySystemGroupedBackground)
  /// A tool's card, a code block.
  static let card = dark(0x30, light: .secondarySystemBackground)
  /// Inside a card.
  static let inset = dark(0x3F, light: .tertiarySystemBackground)

  private static func dark(_ grey: Int, light: UIColor) -> Color {
    Color(
      UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: CGFloat(grey) / 255, alpha: 1) : light
      })
  }
}

extension View {
  /// A list or a form on the Mac's ground rather than the system's.
  func grounded() -> some View {
    scrollContentBackground(.hidden).background(Color.listGround)
  }
}

/// A bordered field on the palette: the system's rounded border fills with its own black.
struct InsetTextFieldStyle: TextFieldStyle {
  func _body(configuration: TextField<Self._Label>) -> some View {
    configuration
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(Color.inset, in: .rect(cornerRadius: 8))
      .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
  }
}

extension TextFieldStyle where Self == InsetTextFieldStyle {
  static var inset: InsetTextFieldStyle { .init() }
}

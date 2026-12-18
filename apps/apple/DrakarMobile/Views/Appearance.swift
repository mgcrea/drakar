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

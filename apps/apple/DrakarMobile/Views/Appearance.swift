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

  var label: LocalizedStringKey {
    switch self {
    case .auto: "Automatic"
    case .light: "Light"
    case .dark: "Dark"
    }
  }
}

extension View {
  /// Draws this root as Settings › Appearance says. Each window's root carries it: the lock
  /// cover has a window of its own, which the app's does not speak for.
  func appearance() -> some View { modifier(AppearanceRoot()) }
}

private struct AppearanceRoot: ViewModifier {
  @AppStorage(Appearance.key) private var appearance = Appearance.auto

  func body(content: Content) -> some View {
    content.preferredColorScheme(appearance.scheme)
  }
}

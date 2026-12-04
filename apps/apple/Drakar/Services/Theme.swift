import AppKit
import SupportKit
import SupportKitSettings
import SupportKitUI
import SwiftUI

/// What Settings ▸ Theme changes: the accent colour, for the places Drakar draws with it
/// (folders, the selected row, prominent buttons, the pane handles) and the controls that
/// take a tint.
///
/// Nothing picked is nothing overridden: the asset catalog's `AccentColor` stands, with its
/// own dark variant, so the default can change without anyone who never picked noticing.
enum Theme {
  /// The catalog's light accent, shown as the default swatch.
  static let defaultAccent = SwatchColor.hex(0x007AFF)

  /// Chosen to sit with the icon's blue and violet, and to hold on both a light and a dark
  /// window. The default comes first in the popover on its own.
  static let accentPalette: [SwatchColor] = [
    .hex(0xAF52DE), .hex(0x5E5CE6), .hex(0x1FA79F), .hex(0x30B05E), .hex(0xFFB000),
    .hex(0xFF9F0A), .hex(0xFF453A), .hex(0xFF2D78), .hex(0x8E8E93),
  ]

  /// The colour stored, opaque; nil while nothing valid is.
  static var pickedAccent: SwatchColor? {
    _ = AttentionDefaults.shared.revision
    return ClaudeChoice.defaults.string(forKey: PreferenceKey.accentColor)
      .flatMap(SwatchColor.init(hex:))
      .map { $0.withAlpha(1) }
  }

  /// For `.tint`: nil keeps what the environment already has.
  static var tint: Color? { pickedAccent?.color }

  /// The accent to draw with where a view names one itself.
  static var accent: Color { tint ?? .accentColor }

  /// The same for AppKit drawing.
  static var nsAccent: NSColor {
    guard let picked = pickedAccent else { return .controlAccentColor }
    return NSColor(srgbRed: picked.red, green: picked.green, blue: picked.blue, alpha: 1)
  }
}

/// The composer in each agent's own colour, so a window of Claude Code, Codex, Antigravity
/// and Grok sessions says which one a prompt goes to. Only the composer: the rest of the
/// window keeps the accent, which is the window's, not the session's.
struct AgentTint: Equatable {
  /// The focus ring and the Send and Stop squares.
  var fill: Color
  /// The glyph on those squares, dark on a light fill.
  var glyph: Color
}

extension Theme {
  /// The company's own colour where it has one: Anthropic's orange, OpenAI's green,
  /// Google's blue. xAI's mark is black and white, so Grok takes the window's text colour:
  /// grey would read as the composer's resting outline.
  static func defaultAgentColor(_ agent: AgentKind, dark: Bool) -> SwatchColor {
    switch agent {
    case .claude: .hex(0xD97757)
    case .codex: .hex(0x10A37F)
    case .agy: .hex(0x4285F4)
    case .grok: dark ? .hex(0xF2F2F2) : .hex(0x1C1C1E)
    }
  }

  /// On unless turned off.
  static var tintsComposerByAgent: Bool {
    _ = AttentionDefaults.shared.revision
    return ClaudeChoice.defaults.object(forKey: PreferenceKey.tintsComposerByAgent) as? Bool
      ?? true
  }

  /// The colour Settings picked for `agent`; nil for its default.
  static func pickedAgentColor(_ agent: AgentKind) -> SwatchColor? {
    _ = AttentionDefaults.shared.revision
    return ClaudeChoice.defaults.string(forKey: PreferenceKey.agentColor(agent))
      .flatMap(SwatchColor.init(hex:))
      .map { $0.withAlpha(1) }
  }

  static func agentColor(_ agent: AgentKind, dark: Bool) -> SwatchColor {
    pickedAgentColor(agent) ?? defaultAgentColor(agent, dark: dark)
  }

  /// The composer's colours for `agent`; nil while Settings turned them off, so the accent
  /// stands.
  static func agentTint(_ agent: AgentKind, dark: Bool) -> AgentTint? {
    guard tintsComposerByAgent else { return nil }
    let colour = agentColor(agent, dark: dark)
    return AgentTint(fill: colour.color, glyph: colour.isLight ? .black : .white)
  }
}

extension SwatchColor {
  /// Light enough that white on it would not read: WCAG relative luminance over 0.5, which
  /// keeps white on Anthropic's orange and OpenAI's green and puts black on Grok's white.
  var isLight: Bool {
    func linear(_ c: Double) -> Double {
      c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue) > 0.5
  }
}

extension View {
  /// Tints this window's controls with the accent Settings picked.
  func themed() -> some View { modifier(ThemedRoot()) }
}

/// Not `private`: SwiftUI keys the windows' saved sidebar widths by the content's type
/// name, and a private type's name carries its address ("unknown context at $1006…"),
/// which every build moves, so each update forgot the width.
///
/// Every root carries it, scenes and AppKit-hosted views alike, so it is also where their
/// `@AppStorage` is pointed at `SupportDefaults.store`: a driven copy's own suite, the person's
/// preferences on every other launch.
struct ThemedRoot: ViewModifier {
  func body(content: Content) -> some View {
    content.tint(Theme.tint).supportDefaults()
  }
}

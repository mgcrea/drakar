import Foundation
import SupportKitSettings
import SwiftUI
import Testing

@testable import Drakar

/// The accent colour Settings ▸ Theme stores, and what the app makes of what is stored.
@MainActor
@Suite("Theme")
struct ThemeTests {
  /// A scratch defaults suite as `ClaudeChoice` reads it, never the real one.
  private func withSuite<T>(_ body: (UserDefaults) throws -> T) rethrows -> T {
    let name = ScratchDefaults.name()
    let defaults = UserDefaults(suiteName: name)!
    defer { ScratchDefaults.discard(name) }
    return try ClaudeChoice.$testSuite.withValue(name) { try body(defaults) }
  }

  @Test func keepsTheDefaultAccentWhileNothingIsPicked() {
    withSuite { _ in
      #expect(Theme.pickedAccent == nil)
      #expect(Theme.tint == nil)
    }
  }

  @Test func readsThePickedAccentFromItsKey() {
    withSuite { defaults in
      defaults.set("AF52DEFF", forKey: PreferenceKey.accentColor)
      #expect(Theme.pickedAccent == SwatchColor.hex(0xAF52DE))
      #expect(Theme.tint != nil)
    }
  }

  /// A key written by hand, or by a later version, is not a colour: the default stands.
  @Test func ignoresWhatIsNotAColour() {
    withSuite { defaults in
      for text in ["", "blue", "#AF52DE", "AF52", "ZZZZZZ"] {
        defaults.set(text, forKey: PreferenceKey.accentColor)
        #expect(Theme.pickedAccent == nil, "\(text)")
      }
    }
  }

  /// A tint with opacity would wash out every control it colours.
  @Test func picksAreOpaque() {
    withSuite { defaults in
      defaults.set("AF52DE40", forKey: PreferenceKey.accentColor)
      #expect(Theme.pickedAccent?.alpha == 1)
    }
  }

  @Test func offersEachSwatchOnce() {
    let hexes = ([Theme.defaultAccent] + Theme.accentPalette).map(\.hex)
    #expect(Set(hexes).count == hexes.count)
  }

  /// The asset catalog's light accent is the default, so a picked-then-restored colour and an
  /// untouched one look the same.
  @Test func defaultsToTheCatalogsAccent() {
    #expect(Theme.defaultAccent.hex == "007AFFFF")
  }

  @Test func eachAgentHasItsOwnColourByDefault() {
    withSuite { _ in
      #expect(Theme.agentColor(.claude, dark: false) == .hex(0xD97757))
      for dark in [false, true] {
        let hexes = AgentKind.allCases.map { Theme.agentColor($0, dark: dark).hex }
        #expect(Set(hexes).count == hexes.count)
      }
    }
  }

  @Test func readsAPickedAgentColourFromItsKey() {
    withSuite { defaults in
      defaults.set("AF52DE40", forKey: PreferenceKey.agentColor(.codex))
      #expect(Theme.agentColor(.codex, dark: false) == .hex(0xAF52DE))
      #expect(Theme.agentColor(.claude, dark: false) == .hex(0xD97757))
    }
  }

  /// Off, the composer keeps the accent.
  @Test func agentColoursCanBeTurnedOff() {
    withSuite { defaults in
      #expect(Theme.agentTint(.claude, dark: false) != nil)
      defaults.set(false, forKey: PreferenceKey.tintsComposerByAgent)
      #expect(Theme.agentTint(.claude, dark: false) == nil)
    }
  }

  /// White on the brand colours; on Grok's white in a dark window, a dark glyph.
  @Test func theSendGlyphReadsOnTheAgentColour() {
    withSuite { _ in
      #expect(Theme.agentTint(.claude, dark: true)?.glyph == .white)
      #expect(Theme.agentTint(.codex, dark: true)?.glyph == .white)
      #expect(Theme.agentTint(.grok, dark: false)?.glyph == .white)
      #expect(Theme.agentTint(.grok, dark: true)?.glyph == .black)
    }
  }

  /// SwiftUI saves each window's sidebar width under the name of its content's type. A
  /// private type in it is named by an address every build moves ("unknown context at
  /// $1006…"), and each update then forgot the width.
  @Test func theWindowContentHasAStableTypeName() {
    let name = String(reflecting: ModifiedContent<ContentView, ThemedRoot>.self)
    #expect(!name.contains("unknown context"))
  }
}

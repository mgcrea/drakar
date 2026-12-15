import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing

@testable import Drakar

/// A recorded composer chord: which keys count, how they are shown, and that a key the
/// main menu already owns is left to the menu.
@MainActor
@Suite("Composer keyboard shortcuts")
struct ComposerKeyChordTests {

  private func key(
    _ flags: NSEvent.ModifierFlags, code: UInt16, characters: String
  ) throws -> NSEvent {
    try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: code))
  }

  @Test func onlyHandledShortcutsStopKeyDispatch() throws {
    let monitor = ComposerShortcutMonitor()
    defer { monitor.remove() }
    let event = try key(.option, code: UInt16(kVK_ANSI_K), characters: "k")
    #expect(monitor.dispatch(event) === event)
    monitor.install { $0 }
    #expect(monitor.dispatch(event) === event)
    monitor.install { _ in nil }
    #expect(monitor.dispatch(event) == nil)
  }

  @Test func aLetterNeedsAModifierOtherThanShift() {
    #expect(
      ComposerKeyChord.record(keyCode: UInt16(kVK_ANSI_K), flags: [], characters: "k")
        == .failure(.needsModifier))
    #expect(
      ComposerKeyChord.record(keyCode: UInt16(kVK_ANSI_K), flags: .shift, characters: "K")
        == .failure(.needsModifier))
  }

  @Test func commandShiftKIsShownInMenuOrder() throws {
    guard
      case .success(let recorded) = ComposerKeyChord.record(
        keyCode: UInt16(kVK_ANSI_K), flags: [.command, .shift], characters: "K")
    else {
      Issue.record("⌘⇧K was not recorded")
      return
    }
    #expect(recorded == ComposerKeyChord(key: "k", command: true, shift: true))
    #expect(recorded.display == "⇧⌘K")
    #expect(recorded.keyEquivalent == SwiftUI.KeyEquivalent("k"))
    #expect(
      recorded.matches(
        try key([.command, .shift, .capsLock], code: UInt16(kVK_ANSI_K), characters: "K")))
    #expect(!recorded.matches(try key(.command, code: UInt16(kVK_ANSI_K), characters: "k")))
  }

  /// ⌥ added to a chord is the same chord only when asked: what forks a shortcut bound to
  /// another agent. A chord recorded with ⌥ still needs it.
  @Test func anExtraOptionMatchesOnlyWhenAsked() throws {
    let chord = ComposerKeyChord(key: "k", command: true)
    let optioned = try key([.command, .option], code: UInt16(kVK_ANSI_K), characters: "k")
    #expect(!chord.matches(optioned))
    #expect(chord.matches(optioned, allowingExtraOption: true))
    let requiresOption = ComposerKeyChord(key: "k", command: true, option: true)
    let plain = try key(.command, code: UInt16(kVK_ANSI_K), characters: "k")
    #expect(!requiresOption.matches(plain, allowingExtraOption: true))
  }

  /// Shift added to a chord that does not include it is a different chord, unless the
  /// caller is reading Shift as the close-after-turn switch.
  @Test func anExtraShiftMatchesOnlyWhenAsked() throws {
    let chord = ComposerKeyChord(key: "k", command: true)
    let plain = try key(.command, code: UInt16(kVK_ANSI_K), characters: "k")
    let shifted = try key([.command, .shift], code: UInt16(kVK_ANSI_K), characters: "K")
    #expect(chord.matches(plain))
    #expect(!chord.matches(shifted))
    #expect(chord.matches(shifted, allowingExtraShift: true))
    let requiresShift = ComposerKeyChord(key: "k", command: true, shift: true)
    #expect(!requiresShift.matches(plain, allowingExtraShift: true))
  }

  @Test func aFunctionKeyNeedsNoModifier() throws {
    guard
      case .success(let recorded) = ComposerKeyChord.record(
        keyCode: UInt16(kVK_F5), flags: [], characters: "")
    else {
      Issue.record("F5 was not recorded")
      return
    }
    #expect(recorded == ComposerKeyChord(key: "f5"))
    #expect(recorded.display == "F5")
    #expect(recorded.matches(try key([], code: UInt16(kVK_F5), characters: "")))
  }

  @Test func theMenuKeepsAKeyItAlreadyUses() throws {
    let menu = NSMenu()
    let item = NSMenuItem(title: "New Session", action: nil, keyEquivalent: "n")
    item.keyEquivalentModifierMask = .command
    menu.addItem(item)
    let disabled = NSMenuItem(title: "Hidden", action: nil, keyEquivalent: "h")
    disabled.keyEquivalentModifierMask = .command
    disabled.isEnabled = false
    menu.addItem(disabled)

    let claimed = try key(.command, code: UInt16(kVK_ANSI_N), characters: "n")
    #expect(ComposerKeyChord.menuClaims(claimed, menu: menu))
    let free = try key(.command, code: UInt16(kVK_ANSI_K), characters: "k")
    #expect(!ComposerKeyChord.menuClaims(free, menu: menu))
    let hidden = try key(.command, code: UInt16(kVK_ANSI_H), characters: "h")
    #expect(!ComposerKeyChord.menuClaims(hidden, menu: menu))
    #expect(!ComposerKeyChord.menuClaims(claimed, menu: nil))
  }

  /// Recording a key the main menu has, enabled or not (most are greyed out while Settings
  /// has the keys), names the item: pressed in a project window, the menu would take it.
  @Test func aChordTheMenuHasNamesItsItem() {
    let menu = NSMenu()
    let view = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
    let submenu = NSMenu(title: "View")
    let hide = NSMenuItem(title: "Hide Sidebar", action: nil, keyEquivalent: "b")
    hide.keyEquivalentModifierMask = .command
    hide.isEnabled = false
    submenu.addItem(hide)
    let inspector = NSMenuItem(title: "Hide Inspector", action: nil, keyEquivalent: "b")
    inspector.keyEquivalentModifierMask = [.command, .option]
    submenu.addItem(inspector)
    view.submenu = submenu
    menu.addItem(view)

    #expect(ComposerKeyChord(key: "b", command: true).menuOwner(in: menu) == "Hide Sidebar")
    #expect(
      ComposerKeyChord(key: "b", command: true, option: true).menuOwner(in: menu)
        == "Hide Inspector")
    #expect(ComposerKeyChord(key: "b", control: true).menuOwner(in: menu) == nil)
    #expect(ComposerKeyChord(key: "k", command: true).menuOwner(in: menu) == nil)
    #expect(ComposerKeyChord(key: "b", command: true).menuOwner(in: nil) == nil)
  }
}

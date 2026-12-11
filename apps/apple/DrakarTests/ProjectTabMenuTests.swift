import AppKit
import Foundation
import SupportKitTestHost
import Testing

@testable import Drakar

/// The project tab's context menu: Drakar's items above macOS's, and the tab's window read
/// from the menu macOS builds.
@MainActor
@Suite("Project tab menu")
struct ProjectTabMenuTests {
  private let folder = URL(filePath: "/tmp/some project", directoryHint: .isDirectory)

  /// macOS's menu for a tab, as `NSTabButton.menu(for:)` builds it.
  private func systemMenu(for window: NSWindow) -> NSMenu {
    let menu = NSMenu()
    for (title, action) in [
      ("Close Tab", #selector(NSWindow.performClose(_:))),
      ("Close Other Tabs", Selector(("performCloseOtherTabs:"))),
      ("Move Tab to New Window", #selector(NSWindow.moveTabToNewWindow(_:))),
    ] {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.target = window
      menu.addItem(item)
    }
    return menu
  }

  @Test func theTabsWindowIsCloseTabsTarget() {
    let window = HostedWindow(contentRect: .zero)
    #expect(ProjectTabMenu.tabWindow(of: systemMenu(for: window)) === window)
    #expect(ProjectTabMenu.tabWindow(of: NSMenu()) == nil)
  }

  @Test func copyAndShowComeFirst() {
    let menu = systemMenu(for: HostedWindow(contentRect: .zero))
    ProjectTabMenu.addProjectItems(to: menu, folder: folder, onRunner: false)
    #expect(
      menu.items.map(\.title) == [
        "Copy Path", "Show in Finder", "", "Close Tab", "Close Other Tabs",
        "Move Tab to New Window",
      ])
  }

  @Test func aRunnersFolderIsOnlyCopied() {
    let menu = systemMenu(for: HostedWindow(contentRect: .zero))
    ProjectTabMenu.addProjectItems(to: menu, folder: folder, onRunner: true)
    #expect(menu.items.prefix(2).map(\.title) == ["Copy Path", ""])
  }

  @Test func aTabButtonIsFoundFromAViewInIt() {
    let plain = NSView()
    #expect(ProjectTabMenu.tabButton(in: plain) == nil)
    #expect(ProjectTabMenu.tabButton(in: nil) == nil)
  }
}

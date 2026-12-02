import AppKit
import SupportKitTestHost
import Testing

@testable import Drakar

@MainActor
@Suite("Which window a new tab joins")
struct WindowTabsTests {
  private func window() -> NSWindow {
    HostedWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100))
  }

  /// New Tab with Settings or the Skills window in front joins the frontmost of Drakar's
  /// own windows, never the one in front (seen live, 2026-10-25: it tabbed into Settings).
  @Test func aNewTabJoinsTheFrontmostDrakarWindowNotSettings() {
    let settings = window()
    let project = window()
    let older = window()
    WindowTabs.adopt(project)
    WindowTabs.adopt(older)
    #expect(WindowTabs.host(among: [settings, project, older]) === project)
    #expect(WindowTabs.host(among: [settings]) == nil)
  }

  /// Sort Project Tabs by Name: Finder's order, numbers by value and case aside, Home tabs
  /// last and projects of one name in their order.
  @Test func projectTabsSortAsFinderWithHomeLast() {
    let names: [String?] = ["app 10", nil, "Beta", "app 2", "alpha", nil, "Alpha"]
    let windows = names.map { _ in window() }
    let name = Dictionary(uniqueKeysWithValues: zip(windows.map(ObjectIdentifier.init), names))
    let sorted = WindowTabs.sortedByName(windows) { name[ObjectIdentifier($0)] ?? nil }
    #expect(
      sorted.map { name[ObjectIdentifier($0)] ?? nil } == [
        "alpha", "Alpha", "app 2", "app 10", "Beta", nil, nil,
      ])
    #expect(sorted[5] === windows[1] && sorted[6] === windows[5])
  }
}

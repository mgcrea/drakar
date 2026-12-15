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

  /// The tab bar follows the sort: each tab still names the window it opens. `insertWindow`
  /// on the group's own windows moved them and left the bar as it was (2026-12-15).
  @Test(arguments: ["delta", "alpha", "charlie"])
  func theTabBarFollowsTheSort(shown: String) throws {
    let windows = ["delta", "charlie", "alpha", "bravo"].map { title in
      let window = HostedWindow(
        contentRect: NSRect(x: 0, y: 0, width: 900, height: 300), styleMask: [.titled, .resizable])
      window.title = title
      return window as NSWindow
    }
    for (previous, window) in zip(windows, windows.dropFirst()) {
      previous.addTabbedWindow(window, ordered: .above)
    }
    let group = try #require(windows[0].tabGroup)
    let front = try #require(windows.first { $0.title == shown })
    group.selectedWindow = front
    #expect(barTitles(of: front) == ["delta", "charlie", "alpha", "bravo"])

    WindowTabs.reorder(group, as: WindowTabs.sortedByName(group.windows) { $0.title })

    let sorted = ["alpha", "bravo", "charlie", "delta"]
    #expect(front.tabbedWindows?.map(\.title) == sorted)
    #expect(barTitles(of: front) == sorted)
    #expect(front.tabGroup?.selectedWindow === front)
  }

  /// The tabs `window`'s tab bar shows, from the left.
  private func barTitles(of window: NSWindow) -> [String] {
    var buttons: [NSView] = []
    func walk(_ view: NSView) {
      if ProjectTabMenu.tabButton(in: view) === view {
        buttons.append(view)
      } else {
        view.subviews.forEach(walk)
      }
    }
    if let frame = window.contentView?.superview {
      frame.layoutSubtreeIfNeeded()
      walk(frame)
    }
    return buttons.sorted {
      $0.convert(NSPoint.zero, to: nil).x < $1.convert(NSPoint.zero, to: nil).x
    }
    .map { $0.accessibilityTitle() ?? $0.accessibilityLabel() ?? "?" }
  }
}

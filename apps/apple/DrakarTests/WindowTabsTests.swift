import AppKit
import SupportKitTestHost
import SwiftUI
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

  private func titled(_ title: String) -> NSWindow {
    let window = HostedWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 300), styleMask: [.titled, .resizable])
    window.title = title
    return window
  }

  private func tabs(_ titles: String...) -> [NSWindow] {
    let windows = titles.map(titled)
    for (previous, window) in zip(windows, windows.dropFirst()) {
      previous.addTabbedWindow(window, ordered: .above)
    }
    return windows
  }

  /// A tab moved to another window goes last there, the one shown there stays shown, and
  /// both tab bars say what their windows hold.
  @Test(arguments: [true, false])
  func aTabMovesToAnotherWindow(shown: Bool) throws {
    let apps = tabs("armada", "drakar", "jalon")
    let work = tabs("gateway", "workers")
    apps[0].tabGroup?.selectedWindow = shown ? apps[1] : apps[0]
    work[0].tabGroup?.selectedWindow = work[0]

    WindowTabs.move(apps[1], to: work[0])

    #expect(apps[0].tabbedWindows?.map(\.title) == ["armada", "jalon"])
    #expect(work[0].tabbedWindows?.map(\.title) == ["gateway", "workers", "drakar"])
    #expect(work[0].tabGroup?.selectedWindow === work[0])
    #expect(barTitles(of: work[0]) == ["gateway", "workers", "drakar"])
    let left = try #require(apps[0].tabGroup?.selectedWindow)
    #expect(barTitles(of: left) == ["armada", "jalon"])
  }

  /// A window's only tab joins another, and a tab takes a window of its own.
  @Test func aLoneWindowJoinsAndATabLeaves() {
    let work = tabs("gateway", "workers")
    let lone = titled("drakar")
    WindowTabs.move(lone, to: work[0])
    #expect(work[0].tabbedWindows?.map(\.title) == ["gateway", "workers", "drakar"])
    WindowTabs.move(work[1], to: nil)
    #expect(work[0].tabbedWindows?.map(\.title) == ["gateway", "drakar"])
    #expect(WindowTabs.tabGroup(of: work[1]) == nil)
    // Already there, or itself: nothing moves.
    WindowTabs.move(lone, to: work[0])
    WindowTabs.move(lone, to: lone)
    #expect(work[0].tabbedWindows?.map(\.title) == ["gateway", "drakar"])
  }

  /// Its project's window closing is what stops its sessions (`ContentView.onDisappear`): a
  /// move is no close, for the tab shown, one hidden, or a window's last.
  @Test func aMovedProjectKeepsItsSessions() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-move-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let window = titled("project")
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: ContentView(route: .constant(.project(folder))))
    window.layoutIfNeeded()
    let route = WindowRoute.project(folder)
    let deadline = ContinuousClock.now + .seconds(10)
    while OpenSessions.shared.project(for: route)?.workspace.window == nil,
      ContinuousClock.now < deadline
    {
      try await Task.sleep(for: .milliseconds(20))
    }
    let project = try #require(OpenSessions.shared.project(for: route))
    let (first, second) = (tabs("one", "two"), tabs("three", "four"))

    WindowTabs.move(window, to: first[0])
    for selected in [window, first[0]] {
      first[0].tabGroup?.selectedWindow = selected
      WindowTabs.move(window, to: second[0])
      try await Task.sleep(for: .milliseconds(100))
      WindowTabs.move(window, to: nil)
      try await Task.sleep(for: .milliseconds(100))
      WindowTabs.move(window, to: first[0])
      try await Task.sleep(for: .milliseconds(100))
      #expect(!project.isStopped)
      #expect(OpenSessions.shared.project(for: route) === project)
      #expect(project.workspace.window === window)
    }

    window.close()
    window.contentView = nil
    while !project.isStopped, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(project.isStopped)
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

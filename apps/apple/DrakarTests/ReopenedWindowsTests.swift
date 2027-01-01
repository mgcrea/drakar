import AppKit
import DrakarKit
import Foundation
import SupportKitTestHost
import Testing

@testable import Drakar

@MainActor
@Suite("The windows Drakar reopens itself")
struct ReopenedWindowsTests {

  private let defaults: UserDefaults
  private let suite = ScratchDefaults.name()
  private let first: URL
  private let second: URL

  init() throws {
    defaults = try #require(UserDefaults(suiteName: suite))
    let root = FileManager.default.temporaryDirectory.appending(
      path: "drakar-reopen-\(UUID().uuidString)", directoryHint: .isDirectory)
    first = root.appending(path: "first", directoryHint: .isDirectory)
    second = root.appending(path: "second", directoryHint: .isDirectory)
    for folder in [first, second] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
  }

  private func path(_ url: URL) -> String { ProjectPath.normalize(url) }

  private func window() -> NSWindow {
    HostedWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled, .resizable])
  }

  /// No window restored: the launch's window becomes the first project saved, and each one
  /// arriving opens the next, a folder deleted since left out.
  @Test func theLaunchWindowBecomesTheFirstAndEachOpensTheNext() {
    defer { ScratchDefaults.discard(suite) }
    let reopened = ReopenedWindows(defaults: defaults)
    let model = window()
    model.setFrame(NSRect(x: 40, y: 60, width: 500, height: 400), display: false)
    reopened.save([
      .init(folder: path(first), frame: model.frameDescriptor),
      .init(folder: "/nowhere/\(UUID().uuidString)", joinsPrevious: true),
      .init(folder: path(second), joinsPrevious: true),
    ])

    #expect(reopened.begin(launchRoute: nil, restored: 0) == .project(folder: path(first)))
    #expect(reopened.begin(launchRoute: nil, restored: 0) == nil)  // once a launch

    let one = window()
    #expect(reopened.arrived(one, folder: first) == .project(folder: path(second)))
    #expect(one.frame.size == NSSize(width: 500, height: 400))
    #expect(reopened.arrived(one, folder: first) == nil)  // seen again: nothing more

    let two = window()
    #expect(reopened.arrived(two, folder: second) == nil)
    #expect(one.tabbedWindows?.contains(two) == true)
  }

  /// macOS brought a window back: its restoration wins, and nothing is reopened.
  @Test func aRestoredWindowLeavesTheSavedOnesAlone() {
    defer { ScratchDefaults.discard(suite) }
    let reopened = ReopenedWindows(defaults: defaults)
    reopened.save([.init(folder: path(first))])
    #expect(reopened.begin(launchRoute: .project(folder: path(second)), restored: 0) == nil)
    #expect(reopened.arrived(window(), folder: first) == nil)
  }

  /// A window macOS is restoring has no route until later: that it was restored is enough to
  /// leave the saved ones alone. Three projects opened twice after a restart (2026-12-28).
  @Test func aRestoredWindowWithNoRouteYetLeavesTheSavedOnesAlone() {
    defer { ScratchDefaults.discard(suite) }
    let reopened = ReopenedWindows(defaults: defaults)
    reopened.save([.init(folder: path(first)), .init(folder: path(second), joinsPrevious: true)])
    #expect(reopened.begin(launchRoute: nil, restored: 2) == nil)
    #expect(!reopened.willReopen(path(first)))
    #expect(reopened.arrived(window(), folder: first) == nil)
  }

  /// A project saved twice, by a Drakar that had it in two windows, opens once.
  @Test func aProjectSavedTwiceOpensOnce() {
    defer { ScratchDefaults.discard(suite) }
    var open: Set<String> = []
    let reopened = ReopenedWindows(defaults: defaults) {
      open.contains($0.folder!.lastPathComponent)
    }
    reopened.save([
      .init(folder: path(first)), .init(folder: path(first), joinsPrevious: true),
      .init(folder: path(second), joinsPrevious: true),
      .init(folder: path(first), joinsPrevious: true),
    ])
    #expect(reopened.begin(launchRoute: nil, restored: 0) == .project(folder: path(first)))
    open.insert("first")
    #expect(reopened.arrived(window(), folder: first) == .project(folder: path(second)))
    open.insert("second")
    #expect(reopened.arrived(window(), folder: second) == nil)
  }

  /// A saved window already open by the time it comes up is passed over, so the ones after
  /// it still open: opening it would only bring it forward, and no window would arrive.
  @Test func aWindowAlreadyOpenIsPassedOver() throws {
    defer { ScratchDefaults.discard(suite) }
    let third = first.deletingLastPathComponent().appending(
      path: "third", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: third, withIntermediateDirectories: true)
    let reopened = ReopenedWindows(defaults: defaults) {
      $0 == .project(folder: self.path(self.second))
    }
    reopened.save([
      .init(folder: path(first)), .init(folder: path(second), joinsPrevious: true),
      .init(folder: path(third), joinsPrevious: true),
    ])

    #expect(reopened.begin(launchRoute: nil, restored: 0) == .project(folder: path(first)))
    #expect(reopened.arrived(window(), folder: first) == .project(folder: path(third)))
    #expect(!reopened.willReopen(path(second)))
  }

  /// Quitting before every saved window was back keeps the rest for the next launch, after
  /// the windows on screen; one opened by hand meanwhile is saved once.
  @Test func aQuitMidwayKeepsTheWindowsStillToOpen() throws {
    defer { ScratchDefaults.discard(suite) }
    let third = first.deletingLastPathComponent().appending(
      path: "third", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: third, withIntermediateDirectories: true)
    let reopened = ReopenedWindows(defaults: defaults) { _ in false }
    reopened.save([
      .init(folder: path(first)), .init(folder: path(second), joinsPrevious: true),
      .init(folder: path(third), joinsPrevious: true),
    ])
    _ = reopened.begin(launchRoute: nil, restored: 0)
    let one = window()
    _ = reopened.arrived(one, folder: first)
    // `third` was opened by hand meanwhile; `second` and `third` never arrived.
    let byHand = window()

    let windows = reopened.windows(
      of: [
        .init(window: one, folder: path(first), runner: nil),
        .init(window: byHand, folder: path(third), runner: nil),
      ], ordered: [byHand, one])
    // `second` was a tab of `first`'s window, and stays one.
    #expect(windows.map(\.folder) == [path(first), path(second), path(third)])
    #expect(windows.map(\.joinsPrevious) == [false, true, false])
  }

  /// A window whose first tab is gone keeps the others together, and out of the window saved
  /// before it, which they joined.
  @Test func aWindowWithoutItsFirstTabStaysApart() throws {
    defer { ScratchDefaults.discard(suite) }
    let third = first.deletingLastPathComponent().appending(
      path: "third", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: third, withIntermediateDirectories: true)
    let reopened = ReopenedWindows(defaults: defaults) { _ in false }
    reopened.save([
      .init(folder: path(first)),
      .init(folder: "/nowhere/\(UUID().uuidString)"),
      .init(folder: path(second), joinsPrevious: true),
      .init(folder: path(third), joinsPrevious: true),
    ])
    _ = reopened.begin(launchRoute: nil, restored: 0)
    let windows = [window(), window(), window()]
    _ = reopened.arrived(windows[0], folder: first)
    _ = reopened.arrived(windows[1], folder: second)
    _ = reopened.arrived(windows[2], folder: third)
    #expect(windows[0].tabbedWindows?.contains(windows[1]) != true)
    #expect(windows[1].tabbedWindows == [windows[1], windows[2]])
  }

  /// A tab open already by the time it comes up: the others of its window join it.
  @Test func theTabsOfAWindowAlreadyOpenJoinIt() {
    defer { ScratchDefaults.discard(suite) }
    let open = window()
    let route = WindowRoute.project(folder: path(first))
    let reopened = ReopenedWindows(
      defaults: defaults, isOpen: { $0 == route }, openWindow: { $0 == route ? open : nil })
    reopened.save([.init(folder: path(first)), .init(folder: path(second), joinsPrevious: true)])
    #expect(reopened.begin(launchRoute: nil, restored: 0) == .project(folder: path(second)))
    let one = window()
    #expect(reopened.arrived(one, folder: second) == nil)
    #expect(open.tabbedWindows == [open, one])
  }

  /// A project window the app's ordered list does not hold (another Space's, say) is saved
  /// all the same, after those it holds.
  @Test func aWindowOutOfTheOrderedListIsSavedAllTheSame() {
    defer { ScratchDefaults.discard(suite) }
    let reopened = ReopenedWindows(defaults: defaults) { _ in false }
    let shown = window()
    let elsewhere = window()
    let windows = reopened.windows(
      of: [
        .init(window: elsewhere, folder: path(second), runner: nil),
        .init(window: shown, folder: path(first), runner: nil),
      ], ordered: [shown])
    #expect(windows.map(\.folder) == [path(first), path(second)])
    #expect(windows.map(\.joinsPrevious) == [false, false])
  }

  /// A window in the Dock is in no ordered list, and its tabs are saved together.
  @Test func tabsOutOfTheOrderedListStayTogether() {
    defer { ScratchDefaults.discard(suite) }
    let (one, two) = (window(), window())
    one.addTabbedWindow(two, ordered: .above)
    let windows = ReopenedWindows(defaults: defaults) { _ in false }.windows(
      of: [
        .init(window: two, folder: path(second), runner: nil),
        .init(window: one, folder: path(first), runner: nil),
      ], ordered: [])
    #expect(windows.map(\.folder) == [path(first), path(second)])
    #expect(windows.map(\.joinsPrevious) == [false, true])
  }

  /// Opened by other means before its turn, then a quit: the other tab of its window is saved
  /// beside it.
  @Test func aQuitKeepsATabBesideOneOpenedBeforeItsTurn() throws {
    defer { ScratchDefaults.discard(suite) }
    let third = first.deletingLastPathComponent().appending(
      path: "third", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: third, withIntermediateDirectories: true)
    let reopened = ReopenedWindows(defaults: defaults) { _ in false }
    reopened.save([
      .init(folder: path(first)), .init(folder: path(second)),
      .init(folder: path(third), joinsPrevious: true),
    ])
    _ = reopened.begin(launchRoute: nil, restored: 0)
    let byHand = window()
    let windows = reopened.windows(
      of: [.init(window: byHand, folder: path(second), runner: nil)], ordered: [byHand])
    #expect(windows.map(\.folder) == [path(second), path(third), path(first)])
    #expect(windows.map(\.joinsPrevious) == [false, true, false])
  }

  /// macOS makes tabs of new windows by itself when the person prefers them always: two
  /// windows saved come back as two.
  @Test func aWindowMacOSTabbedLeavesTheOthers() throws {
    defer { ScratchDefaults.discard(suite) }
    let third = first.deletingLastPathComponent().appending(
      path: "third", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: third, withIntermediateDirectories: true)
    let reopened = ReopenedWindows(defaults: defaults) { _ in false }
    reopened.save([
      .init(folder: path(first)), .init(folder: path(second)),
      .init(folder: path(third), joinsPrevious: true),
    ])
    _ = reopened.begin(launchRoute: nil, restored: 0)
    let (one, two, three) = (window(), window(), window())
    _ = reopened.arrived(one, folder: first)
    _ = reopened.arrived(two, folder: second)
    _ = reopened.arrived(three, folder: third)
    // As macOS would, once the window is ordered in: after it arrived.
    WindowTabs.move(two, to: one)
    WindowTabs.move(three, to: one)
    reopened.keepApart(two)
    #expect(one.tabbedWindows?.contains(two) != true)
    #expect(two.tabbedWindows == [two, three])
  }

  /// Tabbed by macOS before it arrives: its saved frame is its own, not the others' too.
  @Test func aWindowMacOSTabbedTakesItsFrameAlone() {
    defer { ScratchDefaults.discard(suite) }
    let (one, two) = (window(), window())
    let wide = window()
    wide.setFrame(NSRect(x: 40, y: 40, width: 700, height: 500), display: false)
    let reopened = ReopenedWindows(defaults: defaults) { _ in false }
    reopened.save([
      .init(folder: path(first)), .init(folder: path(second), frame: wide.frameDescriptor),
    ])
    _ = reopened.begin(launchRoute: nil, restored: 0)
    _ = reopened.arrived(one, folder: first)
    let frame = one.frame
    one.addTabbedWindow(two, ordered: .above)
    _ = reopened.arrived(two, folder: second)
    #expect(one.tabbedWindows?.contains(two) != true)
    #expect(one.frame == frame)
    #expect(two.frame.width == 700)
  }

  @Test func whatIsSavedReadsBack() {
    defer { ScratchDefaults.discard(suite) }
    let windows: [ReopenedWindows.Saved] = [
      .init(folder: path(first), frame: "0 0 10 10 0 0 100 100 "),
      .init(folder: path(second), joinsPrevious: true),
    ]
    ReopenedWindows(defaults: defaults).save(windows)
    #expect(ReopenedWindows(defaults: defaults).saved == windows)
  }

  // MARK: A runner's windows (remote sessions spec §4)

  /// A runner's folder is on the runner: missing here, its window is reopened all the same,
  /// and it is not the local folder at the same path.
  @Test func aRunnerWindowIsReopenedThoughItsFolderIsMissingHere() {
    defer { ScratchDefaults.discard(suite) }
    let reopened = ReopenedWindows(defaults: defaults)
    let runner = UUID().uuidString
    let missing = "/nowhere/\(UUID().uuidString)"
    reopened.save([
      .init(folder: missing, runner: runner),
      .init(folder: missing, joinsPrevious: true),
      .init(folder: path(first), joinsPrevious: true),
    ])

    #expect(
      reopened.begin(launchRoute: nil, restored: 0)
        == .runnerProject(runner: runner, folder: missing))
    #expect(reopened.willReopen(missing, runner: runner))
    #expect(!reopened.willReopen(missing))
    // The local one at the same path is not the runner's.
    #expect(reopened.arrived(window(), folder: URL(filePath: missing)) == nil)
    let one = window()
    #expect(
      reopened.arrived(one, folder: URL(filePath: missing), runner: runner)
        == .project(folder: path(first)))
    let two = window()
    #expect(reopened.arrived(two, folder: first) == nil)
    #expect(one.tabbedWindows?.contains(two) == true)
  }

  /// Windows saved before runners existed name no runner, and read back as local.
  @Test func windowsSavedBeforeRunnersReadBack() throws {
    defer { ScratchDefaults.discard(suite) }
    defaults.set(
      Data(#"[{"folder":"/a","joinsPrevious":false}]"#.utf8), forKey: ReopenedWindows.key)
    #expect(ReopenedWindows(defaults: defaults).saved == [.init(folder: "/a")])
  }

  @Test func aRouteRoundTrips() throws {
    let runner = UUID().uuidString
    let routes: [WindowRoute] = [
      .runnerProject(runner: runner, folder: "/Users/r/x"), .project(folder: "/Users/r/x"),
      .picker(),
    ]
    let back = try JSONDecoder().decode(
      [WindowRoute].self, from: JSONEncoder().encode(routes))
    #expect(back == routes)
    #expect(back[0] != back[1])
    #expect(back[0].runner == runner)
    #expect(back[1].runner == nil)
    #expect(back[0].folder == back[1].folder)
    #expect(
      WindowRoute.project(URL(filePath: "/Users/r/x/"), runner: runner)
        == .runnerProject(runner: runner, folder: "/Users/r/x"))
    #expect(WindowRoute.project(URL(filePath: "/Users/r/x/"), runner: nil) == back[1])
  }

  /// A route macOS stored for a window before runners existed still reopens it.
  @Test func aRouteStoredBeforeRunnersStillDecodes() throws {
    let stored = #"{"project":{"folder":"\/Users\/me\/x"}}"#
    let route = try JSONDecoder().decode(WindowRoute.self, from: Data(stored.utf8))
    #expect(route == .project(folder: "/Users/me/x"))
    #expect(route.runner == nil)
  }
}

import AppKit
import DrakarKit
import Foundation
import SupportKit

/// The project windows open at the last quit, reopened by Drakar itself when macOS restores
/// none: quitting closes windows unless the user turned that off in System Settings, and
/// ⌥⌘Q always does. Each window's sessions and tabs come back through `ProjectMemory`; this
/// brings back the windows, their frames, and which were tabs of which.
///
/// Which of the two ran at a launch: `log show --predicate 'process == "Drakar"'` around it has
/// AppKit's StateRestoration line, `hasPersistentStateToRestore=1` when macOS restored the
/// windows (after a crash, say) and `=0` when this did. There is no folder under
/// `~/Library/Saved Application State` to look at on macOS 27: the state goes through the
/// `com.apple.appkit.restoration_storage` service (seen 2026-12-13).
final class ReopenedWindows {
  struct Saved: Codable, Equatable {
    /// As `WindowRoute.project` holds it.
    var folder: String
    /// The runner the folder is on, nil for this Mac's: absent from what was saved before
    /// runners.
    var runner: String?
    /// `NSWindow.frameDescriptor`.
    var frame: String?
    /// A tab of the window saved before it.
    var joinsPrevious = false

    var route: WindowRoute {
      runner.map { .runnerProject(runner: $0, folder: folder) } ?? .project(folder: folder)
    }
  }

  static let shared = ReopenedWindows()
  static let key = "drakar.openWindows"

  private let defaults: UserDefaults
  /// A saved window still to open, and which of the saved windows its tabs were of.
  private struct Waiting {
    let saved: Saved
    let cluster: Int
  }

  private struct Host {
    weak var window: NSWindow?
  }

  /// The saved windows still to open, the next one first.
  private var queue: [Waiting] = []
  private var hasBegun = false
  /// The last tab back of each saved window, which its next one joins. By window and not only
  /// the last one back: with a window's first tab gone, its next joined another window's.
  private var hosts: [Int: Host] = [:]
  /// Which saved window each one back was a tab of.
  private let clusters = NSMapTable<NSWindow, NSNumber>.weakToStrongObjects()

  /// Whether a window shows a route already: a saved one open by then is not opened again,
  /// which would only bring it forward and never let the next one open.
  private let isOpen: (WindowRoute) -> Bool
  /// The window it is open in, which the other tabs of its saved window join.
  private let openWindow: (WindowRoute) -> NSWindow?

  init(
    defaults: UserDefaults = SupportDefaults.store,
    isOpen: @escaping (WindowRoute) -> Bool = {
      OpenSessions.shared.project(for: $0) != nil
    },
    openWindow: @escaping (WindowRoute) -> NSWindow? = { OpenSessions.shared.window(for: $0) }
  ) {
    self.defaults = defaults
    self.isOpen = isOpen
    self.openWindow = openWindow
  }

  var saved: [Saved] {
    defaults.data(forKey: Self.key).flatMap {
      try? JSONDecoder().decode([Saved].self, from: $0)
    } ?? []
  }

  func save(_ windows: [Saved]) {
    defaults.set(try? JSONEncoder().encode(windows), forKey: Self.key)
  }

  /// At quit: the project windows on screen, back to front so the front one opens last, each
  /// tab group in its tab order, then those saved still waiting to reopen.
  func record() {
    let projects = OpenSessions.shared.projects.values.compactMap { project in
      project.workspace.window.map {
        ProjectWindow(
          window: $0, folder: ProjectPath.normalize(project.folder.path(percentEncoded: false)),
          runner: project.runner)
      }
    }
    save(windows(of: projects))
  }

  struct ProjectWindow {
    let window: NSWindow
    /// As `ProjectPath.normalize` writes it.
    let folder: String
    let runner: String?
  }

  /// `record`'s list: the project windows in `ordered` (front to back), each tab group in its
  /// tab order; then those `ordered` missed, by folder; then `queue`. A window `ordered` does
  /// not hold (another Space's, say) is kept all the same: a quit after the crash of
  /// 2026-12-13 saved two windows of eight. A quit before every saved window was back keeps
  /// the rest for the next launch, where saving only those on screen had lost them: each after
  /// the tabs of its window that are back, or in a window of their own.
  func windows(of projects: [ProjectWindow], ordered: [NSWindow] = NSApp.orderedWindows)
    -> [Saved]
  {
    var byWindow: [ObjectIdentifier: ProjectWindow] = [:]
    for project in projects { byWindow[ObjectIdentifier(project.window)] = project }
    var windows: [Saved] = []
    /// The window each of `windows` is.
    var places: [NSWindow?] = []
    var seen: Set<ObjectIdentifier> = []
    // Those `ordered` missed after it: in the Dock or another Space, tabs together all the same.
    let missed = projects.sorted { ($0.folder, $0.runner ?? "") < ($1.folder, $1.runner ?? "") }
    for window in ordered.reversed() + missed.map(\.window)
    where !seen.contains(ObjectIdentifier(window)) {
      var joins = false
      for member in window.tabbedWindows ?? [window] {
        seen.insert(ObjectIdentifier(member))
        guard let project = byWindow[ObjectIdentifier(member)] else { continue }
        windows.append(
          Saved(
            folder: project.folder, runner: project.runner, frame: member.frameDescriptor,
            joinsPrevious: joins))
        places.append(member)
        joins = true
      }
    }
    func index(of saved: Saved) -> Int? {
      windows.firstIndex { $0.folder == saved.folder && $0.runner == saved.runner }
    }
    // Some may be open by other means, before their turn came.
    var back = hosts.compactMapValues(\.window)
    for waiting in queue where back[waiting.cluster] == nil {
      back[waiting.cluster] = index(of: waiting.saved).flatMap { places[$0] }
    }
    var lastCluster: Int?
    for waiting in queue where index(of: waiting.saved) == nil {
      var saved = waiting.saved
      let tabs = back[waiting.cluster].map { $0.tabbedWindows ?? [$0] } ?? []
      if let place = places.lastIndex(where: { place in tabs.contains { $0 === place } }) {
        saved.joinsPrevious = true
        windows.insert(saved, at: place + 1)
        places.insert(tabs.first, at: place + 1)
      } else {
        saved.joinsPrevious = lastCluster == waiting.cluster
        windows.append(saved)
        places.append(nil)
        lastCluster = waiting.cluster
      }
    }
    return windows
  }

  /// The launch's first window asks, once: with nothing `restored` by macOS
  /// (`LaunchRestoration`) and no route, it becomes the first project saved. A folder deleted since is left out; a runner's is not
  /// looked for here, where it is not, and its window reopens whether the runner answers or
  /// not (remote sessions spec §4).
  func begin(launchRoute: WindowRoute?, restored: Int) -> WindowRoute? {
    guard !hasBegun else { return nil }
    hasBegun = true
    guard restored == 0, launchRoute == nil else { return nil }
    var cluster = 0
    queue = saved.enumerated().compactMap { index, saved in
      // Counted before any is left out: a tab whose window began with one of those is still
      // that window's, not the one's before it.
      if index > 0, !saved.joinsPrevious { cluster += 1 }
      guard saved.runner != nil || FileManager.default.fileExists(atPath: saved.folder) else {
        return nil
      }
      return Waiting(saved: saved, cluster: cluster)
    }
    return nextToOpen()
  }

  /// Whether `folder`, as `ProjectPath.normalize` writes it, on `runner` (nil for this Mac),
  /// is one still to reopen.
  func willReopen(_ folder: String, runner: String? = nil) -> Bool {
    queue.contains { $0.saved.folder == folder && $0.saved.runner == runner }
  }

  /// A project window is on screen: when it is the next one saved, it gets its frame and its
  /// tab group, and the one after it is returned to open. `runner`: the runner its folder is
  /// on, nil for this Mac's.
  func arrived(_ window: NSWindow, folder: URL, runner: String? = nil) -> WindowRoute? {
    guard let waiting = queue.first, case let next = waiting.saved,
      next.folder == ProjectPath.normalize(folder), next.runner == runner
    else { return nil }
    queue.removeFirst()
    // Before its frame: a tab's is its whole tab group's.
    clusters.setObject(NSNumber(value: waiting.cluster), forKey: window)
    keepApart(window)
    if let frame = next.frame { window.setFrame(from: frame) }
    if let previous = hosts[waiting.cluster]?.window, previous !== window {
      // A tab group shows each tab at its own frame, as `WindowTabs.adopt` keeps it.
      window.setFrame(previous.frame, display: false)
      // Not one macOS already made a tab of it: adding it again moves the window and not its
      // tab (`WindowTabs.reorder`).
      if previous.tabbedWindows?.contains(window) != true {
        previous.addTabbedWindow(window, ordered: .above)
      }
    }
    hosts[waiting.cluster] = Host(window: window)
    return nextToOpen()
  }

  /// A window back that macOS put among other tabs, as it does by itself when the person
  /// prefers tabs always, leaves them, those of its own saved window with it.
  func keepApart(_ window: NSWindow) {
    guard let cluster = clusters.object(forKey: window) else { return }
    let tabs = window.tabbedWindows ?? []
    let own = tabs.filter { clusters.object(forKey: $0) == cluster }
    // One it has its own tabs beside, and no other saved window's, may be the person's doing.
    let isAmongAnothers = tabs.contains { tab in
      clusters.object(forKey: tab).map { $0 != cluster } ?? (own.count == 1)
    }
    guard isAmongAnothers, let first = own.first else { return }
    WindowTabs.move(first, to: nil)
    for tab in own.dropFirst() { WindowTabs.move(tab, to: first) }
  }

  /// Once every saved window is back, or has had its time to be.
  func finished(within limit: Duration = .seconds(5)) async {
    let deadline = ContinuousClock.now + limit
    while !queue.isEmpty, ContinuousClock.now < deadline, !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(50))
    }
  }

  /// The first saved route still to open, those already open passed over: opening one would
  /// bring its window forward, no window would arrive, and the rest would never open.
  private func nextToOpen() -> WindowRoute? {
    while let next = queue.first, isOpen(next.saved.route) {
      queue.removeFirst()
      if hosts[next.cluster]?.window == nil, let window = openWindow(next.saved.route) {
        hosts[next.cluster] = Host(window: window)
        clusters.setObject(NSNumber(value: next.cluster), forKey: window)
      }
    }
    return queue.first?.saved.route
  }

  /// Not when the app hosts the tests, whose windows are not the user's: their launch must
  /// not reopen the user's projects, nor their quit forget them. Nor in a driven copy, unless
  /// a check seeded the windows it reopens (`seedDrivenCopy`).
  static var isEnabled: Bool {
    !AppEnvironment.isIsolated || drivenCopyReopens
  }

  #if DEBUG
    /// `reopen-windows.json` in the driven home, put there through the seed folder
    /// (`docs/driving.md`): the projects, under the home's `Projects/`, a driven copy reopens
    /// at launch as one window and its tabs, the way the person's Drakar does after a quit.
    static var drivenCopySeed: URL {
      DrivenHome.home.appending(path: "reopen-windows.json")
    }

    private static let drivenCopyReopens =
      DrivenMode.isEnabled && FileManager.default.fileExists(atPath: drivenCopySeed.path)

    /// Called after the driven copy's preferences are emptied, before any window: the seed's
    /// project names saved as the windows open at the last quit.
    static func seedDrivenCopy() {
      guard drivenCopyReopens, let data = try? Data(contentsOf: drivenCopySeed),
        let names = try? JSONDecoder().decode([String].self, from: data)
      else { return }
      let projects = DrivenHome.home.appending(path: "Projects", directoryHint: .isDirectory)
      shared.save(
        names.enumerated().map { index, name in
          Saved(
            folder: ProjectPath.normalize(
              projects.appending(path: name, directoryHint: .isDirectory)),
            joinsPrevious: index > 0)
        })
    }
  #else
    private static let drivenCopyReopens = false
  #endif
}

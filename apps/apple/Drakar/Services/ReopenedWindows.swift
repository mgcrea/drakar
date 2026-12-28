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
  /// The saved windows still to open, the next one first.
  private var queue: [Saved] = []
  private var hasBegun = false
  /// The window reopened last: the next one joins it when it is a tab.
  private weak var previous: NSWindow?

  /// Whether a window shows a route already: a saved one open by then is not opened again,
  /// which would only bring it forward and never let the next one open.
  private let isOpen: (WindowRoute) -> Bool

  init(
    defaults: UserDefaults = SupportDefaults.store,
    isOpen: @escaping (WindowRoute) -> Bool = {
      OpenSessions.shared.project(for: $0) != nil
    }
  ) {
    self.defaults = defaults
    self.isOpen = isOpen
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
  /// the rest for the next launch, where saving only those on screen had lost them.
  func windows(of projects: [ProjectWindow], ordered: [NSWindow] = NSApp.orderedWindows)
    -> [Saved]
  {
    var byWindow: [ObjectIdentifier: ProjectWindow] = [:]
    for project in projects { byWindow[ObjectIdentifier(project.window)] = project }
    var windows: [Saved] = []
    var seen: Set<ObjectIdentifier> = []
    for window in ordered.reversed() where !seen.contains(ObjectIdentifier(window)) {
      var joins = false
      for member in window.tabbedWindows ?? [window] {
        seen.insert(ObjectIdentifier(member))
        guard let project = byWindow[ObjectIdentifier(member)] else { continue }
        windows.append(
          Saved(
            folder: project.folder, runner: project.runner, frame: member.frameDescriptor,
            joinsPrevious: joins))
        joins = true
      }
    }
    let missed = projects.filter { !seen.contains(ObjectIdentifier($0.window)) }
      .sorted { ($0.folder, $0.runner ?? "") < ($1.folder, $1.runner ?? "") }
    for project in missed {
      windows.append(
        Saved(
          folder: project.folder, runner: project.runner, frame: project.window.frameDescriptor))
    }
    for waiting in queue
    where !windows.contains(where: { $0.folder == waiting.folder && $0.runner == waiting.runner }) {
      windows.append(waiting)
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
    queue = saved.filter { $0.runner != nil || FileManager.default.fileExists(atPath: $0.folder) }
    return nextToOpen()
  }

  /// Whether `folder`, as `ProjectPath.normalize` writes it, on `runner` (nil for this Mac),
  /// is one still to reopen.
  func willReopen(_ folder: String, runner: String? = nil) -> Bool {
    queue.contains { $0.folder == folder && $0.runner == runner }
  }

  /// A project window is on screen: when it is the next one saved, it gets its frame and its
  /// tab group, and the one after it is returned to open. `runner`: the runner its folder is
  /// on, nil for this Mac's.
  func arrived(_ window: NSWindow, folder: URL, runner: String? = nil) -> WindowRoute? {
    guard let next = queue.first,
      next.folder == ProjectPath.normalize(folder), next.runner == runner
    else { return nil }
    queue.removeFirst()
    if let frame = next.frame { window.setFrame(from: frame) }
    if next.joinsPrevious, let previous, previous !== window {
      // A tab group shows each tab at its own frame, as `WindowTabs.adopt` keeps it.
      window.setFrame(previous.frame, display: false)
      // Not one macOS already made a tab of it: adding it again moves the window and not its
      // tab (`WindowTabs.reorder`).
      if previous.tabbedWindows?.contains(window) != true {
        previous.addTabbedWindow(window, ordered: .above)
      }
    }
    previous = window
    return nextToOpen()
  }

  /// The first saved route still to open, those already open passed over: opening one would
  /// bring its window forward, no window would arrive, and the rest would never open.
  private func nextToOpen() -> WindowRoute? {
    while let next = queue.first, isOpen(next.route) { queue.removeFirst() }
    return queue.first?.route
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

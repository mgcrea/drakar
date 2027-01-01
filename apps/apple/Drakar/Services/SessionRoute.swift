import AppKit
import DrakarKit
import Foundation
import Observation

/// What a window shows: a project, or the session picker until one is chosen.
///
/// A window's value, so SwiftUI restores it at launch and `openWindow(value:)` brings
/// forward the window already showing a project instead of opening a second: two windows
/// on one folder would be two editors, and could be two writers on one transcript.
enum WindowRoute: Codable, Hashable {
  case project(folder: String)
  /// `token` keeps two picker windows apart.
  case picker(token: UUID)
  /// A folder on a runner (`RunnerSettings.id`), never the one at the same path here (remote
  /// sessions spec §4). A case of its own, so that the routes macOS stored before runners
  /// still decode.
  case runnerProject(runner: String, folder: String)

  /// `runner`: nil for this Mac's folder.
  static func project(_ url: URL, runner: String? = nil) -> WindowRoute {
    let folder = ProjectPath.normalize(url)
    guard let runner else { return .project(folder: folder) }
    return .runnerProject(runner: runner, folder: folder)
  }

  static func picker() -> WindowRoute { .picker(token: UUID()) }

  /// The project's folder, on the runner for a runner's.
  var folder: URL? {
    switch self {
    case .project(let folder), .runnerProject(_, let folder):
      URL(filePath: folder, directoryHint: .isDirectory)
    case .picker: nil
    }
  }

  /// The runner the project is on, nil for this Mac's or the picker.
  var runner: String? {
    if case .runnerProject(let runner, _) = self { return runner }
    return nil
  }
}

struct ResumeTarget: Codable, Hashable {
  var sessionID: String
  var cwd: String
  var file: String
  var accountDirectory: String
  var accountIsDefault: Bool
  /// Continue a copy under a new id: the session is open in another process. Optional so
  /// that a target stored before the field existed still decodes.
  var forks: Bool?
  /// The message a fork ends at (`--resume-session-at`): it keeps the history through that
  /// one. Nil for a fork of the whole session.
  var resumeAt: String?
  /// The agent that writes it. Optional so that a target stored before Codex arrived still
  /// decodes, as Claude Code's.
  var agent: AgentKind?
  /// The folder the session worked in before Move to Project or Fork into Project took it
  /// here: its next prompt tells the agent (`AgentSession.folderNote`). Never stored, the
  /// session taking it off at once.
  var movedFrom: String?

  init(
    sessionID: String, cwd: String, file: String, accountDirectory: String,
    accountIsDefault: Bool, forks: Bool? = nil, agent: AgentKind? = nil
  ) {
    self.sessionID = sessionID
    self.cwd = cwd
    self.file = file
    self.accountDirectory = accountDirectory
    self.accountIsDefault = accountIsDefault
    self.forks = forks
    self.agent = agent
  }

  init?(_ summary: SessionSummary, forking: Bool = false) {
    let agent = summary.agentKind
    guard let cwd = summary.cwd, !forking || agent.features.forks else { return nil }
    self.init(
      sessionID: summary.sessionID, cwd: cwd, file: summary.file.path(percentEncoded: false),
      accountDirectory: summary.account.directory.path(percentEncoded: false),
      accountIsDefault: summary.account.isDefault, forks: forking ? true : nil,
      agent: agent == .claude ? nil : agent)
  }

  var account: ClaudeAccount {
    ClaudeAccount(
      directory: URL(filePath: accountDirectory, directoryHint: .isDirectory),
      isDefault: accountIsDefault)
  }

  var agentKind: AgentKind { agent ?? .claude }

  var transcriptFile: URL { URL(filePath: file) }
}

/// Every project window Drakar has open, and through them every session it holds: so a
/// window knows a session is open in another, the global list knows where to send a pick,
/// and the bridge knows which folders to claim.
@Observable
final class OpenSessions {
  static let shared = OpenSessions()

  private(set) var projects: [UUID: Project] = [:]
  /// Sessions picked before their project's window existed, by folder.
  @ObservationIgnored private var pending: [String: [ResumeTarget]] = [:]
  /// Runner windows New Session on Runner… opens, each to show a new session once open.
  @ObservationIgnored private var newSessions: Set<WindowRoute> = []

  func register(_ project: Project, window: UUID) {
    projects[window] = project
    // A window restored while a terminal has one of its sessions open locks it at once.
    if SessionMonitor.shared.hasReadRegistries { liveChanged(SessionMonitor.shared.liveIDs) }
    IDEBridge.shared.refreshFolders()
  }

  func unregister(window: UUID) {
    projects[window] = nil
    // What it handed to the session host is no window's now: listed, like another app's.
    SessionMonitor.shared.hostedChanged()
    Attention.shared.refresh()
    IDEBridge.shared.refreshFolders()
  }

  /// The open projects' folders, which Drakar is the editor for by default. As the lock
  /// file lists them: no trailing slash. This Mac's only: a runner's folder is not one here,
  /// whatever its path. Sorted: each Set comes out in its own order, and `Project.groups`
  /// keeps its groups only while these compare equal.
  var folders: [String] {
    Set(projects.values.filter { $0.runner == nil }.map { ProjectPath.normalize($0.folder) })
      .sorted()
  }

  /// Every window's own rows by session id, for looking many up at once as `locate` does
  /// one: one watching a session does not count.
  func ownRows() -> [String: (Project, ProjectSession)] {
    var rows: [String: (Project, ProjectSession)] = [:]
    for project in projects.values {
      for session in project.sessions where !session.isWatching {
        if let id = session.sessionID, rows[id] == nil { rows[id] = (project, session) }
      }
    }
    // A worker another agent took over from goes by its old ids too.
    for project in projects.values {
      for session in project.sessions where !session.isWatching {
        for id in session.continuation.replaced where rows[id] == nil {
          rows[id] = (project, session)
        }
      }
    }
    return rows
  }

  /// The open projects in the order their windows show them, for Next Session Needing You
  /// to go round: each tab group in its tab order, the groups as their windows were made
  /// (window numbers), and a project with no window yet last, by folder.
  var ordered: [Project] {
    func key(_ project: Project) -> (group: Int, tab: Int, folder: String) {
      let folder = ProjectPath.normalize(project.folder.path(percentEncoded: false))
      guard let window = project.workspace.window else { return (.max, 0, folder) }
      let members = window.tabbedWindows ?? [window]
      return (
        members.map(\.windowNumber).min() ?? window.windowNumber,
        members.firstIndex(of: window) ?? 0, folder
      )
    }
    return projects.values.map { (key: key($0), project: $0) }
      .sorted { $0.key < $1.key }.map(\.project)
  }

  /// The project window `step` places from `project`'s in `ordered`, wrapping, for Window >
  /// Show Previous/Next Project (⌃⌘← and ⌃⌘→), among those of its group. Nil with no other
  /// window to go to.
  func project(_ step: Int, from project: Project) -> Project? {
    let slot = project.groupSlot
    let windowed = ordered.filter { $0.workspace.window != nil && $0.groupSlot == slot }
    guard windowed.count > 1, let index = windowed.firstIndex(where: { $0 === project })
    else { return nil }
    return windowed[Self.wrapped(index + step, count: windowed.count)]
  }

  /// `index` brought into `0..<count`, going round either way.
  static func wrapped(_ index: Int, count: Int) -> Int {
    (index % count + count) % count
  }

  /// The window holding `sessionID` as one of its own rows; one only watching it does not
  /// count. An id a team's worker had before another agent took over finds that one.
  func locate(_ sessionID: String) -> (Project, ProjectSession)? {
    for project in projects.values {
      if let session = project.session(withID: sessionID), !session.isWatching {
        return (project, session)
      }
    }
    for project in projects.values {
      if let session = project.sessions.first(where: {
        !$0.isWatching && $0.continuation.replaced.contains(sessionID)
      }) {
        return (project, session)
      }
    }
    return nil
  }

  /// The limits met by workers who went on elsewhere: no tab stopped by one is left to say so.
  @ObservationIgnored private(set) var metLimits: [MetLimit] = []

  func note(_ limit: MetLimit, now: Date = .now) {
    metLimits.removeAll { !$0.holds(at: now) }
    metLimits.append(limit)
  }

  /// The open or tracked project that would own `cwd` (a linked worktree's by its main
  /// checkout), or `cwd` itself for a new window.
  func ownerFolder(forCwd cwd: String) -> String { ownerFolder(forCwd: cwd, among: owners()) }

  /// The same among `owners`, for a loop over many sessions.
  func ownerFolder(forCwd cwd: String, among owners: ProjectPath.Owners) -> String {
    owners.owner(of: SessionMonitor.shared.checkout(of: cwd)) ?? ProjectPath.normalize(cwd)
  }

  /// The open and tracked projects' folders, their links resolved on disk: built once for a
  /// whole list of sessions, never per row.
  func owners() -> ProjectPath.Owners {
    ProjectPath.Owners(folders + ProjectList.shared.tracked.paths)
  }

  /// The open project `route` names: its folder, on its runner or here.
  func project(for route: WindowRoute) -> Project? {
    guard let folder = route.folder.map(ProjectPath.normalize) else { return nil }
    return projects.values.first {
      $0.runner == route.runner && ProjectPath.normalize($0.folder) == folder
    }
  }

  /// The window showing the project `route` names.
  func window(for route: WindowRoute) -> NSWindow? {
    project(for: route)?.workspace.window
  }

  func requestAttach(_ target: ResumeTarget, in folder: String) {
    pending[ProjectPath.normalize(folder), default: []].append(target)
  }

  func takePending(for folder: String) -> [ResumeTarget] {
    pending.removeValue(forKey: ProjectPath.normalize(folder)) ?? []
  }

  func requestNewSession(in route: WindowRoute) {
    newSessions.insert(route)
  }

  /// Whether the window opening on `route` is to show a new session, asked once.
  func takeNewSessionRequest(for route: WindowRoute) -> Bool {
    newSessions.remove(route) != nil
  }

  /// Transcripts changed on disk, one FSEvents batch at a time: a read-only session following
  /// one catches up, and its rows, in every window holding or watching it, take the new summary
  /// (its last activity; its title and gauge until its history is read). Attention is counted
  /// once for the batch.
  func transcriptsWritten(_ summaries: [SessionSummary]) {
    for summary in summaries {
      for project in projects.values {
        guard let item = project.session(withID: summary.sessionID) else { continue }
        item.session.catchUp()
        item.preview = summary
      }
    }
    Attention.shared.refreshSoon()
  }

  /// The ids live in other processes now. A session listed here that another process has
  /// open is read-only: two writers on one transcript must never happen. One running here
  /// gives way, since someone took it up there, typically in an editor's panel after a move,
  /// which resumes the same id without a word. One whose process went away catches up and
  /// can be resumed here. One whose process another Drakar holds stays read-only whatever
  /// the registry says, until that app lets it go.
  func liveChanged(_ live: Set<String>) {
    for project in projects.values {
      for item in project.sessions {
        guard let id = item.sessionID, item.session.heldElsewhere == nil else { continue }
        if live.contains(id) {
          if item.session.isProcessRunning { project.gaveWay(item) }
          item.session.isReadOnly = true
        } else if item.session.isReadOnly {
          item.session.catchUp()
          item.session.isReadOnly = false
        }
      }
    }
    Attention.shared.refresh()
  }

  /// The sessions this app's own rows run in the session host: under the host, those are
  /// this app's, where every other process there is another Drakar's.
  var hostedHere: Set<String> {
    Set(projects.values.flatMap(\.sessions).filter(\.session.isHosted).compactMap(\.sessionID))
  }

  /// Sessions mid-turn across every window that quitting stops, for the quit question.
  var stoppedByQuitting: Int {
    RunningSessions.stoppedByLeaving(projects.values.flatMap { $0.sessions.map(\.session) })
  }
}

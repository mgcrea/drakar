import AppKit
import DrakarKit
import Foundation

/// Move to Project and Fork into Project: a Claude Code session carried on in another
/// folder, in that folder's window. A move takes its files along (`SessionFolderMover`) and
/// closes its tab here; a fork leaves it as it is and continues a copy there, which the
/// CLI writes under the new folder itself (`--fork-session` from there, checked on 2.1.335).
/// Either way the next prompt tells the agent where it came from (`AgentSession.folderNote`).
extension Project {
  /// Whether `item`'s tab offers the two at all: a Claude Code session of this Mac's that
  /// has a transcript.
  func offersFolderMove(_ item: ProjectSession) -> Bool {
    runner == nil && !item.session.isOnRunner && item.session.agent == .claude
      && !item.session.readsOnly
      && (item.session.savedTarget ?? item.session.resuming).map { $0.forks != true } == true
  }

  /// Why `item` cannot move to another folder now, or nil when it can.
  func folderMoveRefusal(for item: ProjectSession) -> String? {
    let session = item.session
    if session.isReadOnly || session.sessionID.map(SessionMonitor.shared.liveIDs.contains) == true {
      return String(localized: "It is open in another app. Close it there first.")
    }
    if session.isMoving { return String(localized: "Moving session…") }
    if session.isReconnecting || session.waitsForHost || session.isOutOfReach {
      return String(localized: "Wait for the session host to reconnect.")
    }
    if session.status.isWaitingOnPerson {
      return String(localized: "Answer the pending request before moving it.")
    }
    if session.status.isRunning {
      return String(localized: "Finish or stop the current turn before moving it.")
    }
    if !session.status.backgroundWork.isEmpty {
      return String(
        localized: "Wait for the background task to finish, or stop it, before moving it.")
    }
    return nil
  }

  /// Why `item` cannot be forked into another folder now, or nil when it can: a fork leaves
  /// the session where it is, so only a turn running holds it back.
  func folderForkRefusal(for item: ProjectSession) -> String? {
    // A move under way deletes the file the fork would resume.
    if item.session.isMoving { return String(localized: "Moving session…") }
    if item.session.status.isRunning {
      return String(localized: "Fork once this turn ends.")
    }
    return forkRefusal(for: item)
  }

  /// Moves `item` to `folder`: its process stopped, its files moved with their `cwd`
  /// rewritten, its tab closed here and opened in `folder`'s window, which opens if none
  /// is. Says why in an alert when it did not move.
  func moveToFolder(_ item: ProjectSession, _ folder: URL) async {
    if let refusal = folderMoveRefusal(for: item) { return FolderMoves.notMoved(refusal) }
    let session = item.session
    guard let target = session.savedTarget ?? session.resuming, target.forks != true else {
      return
    }
    // Every row with the id, the ones elsewhere only watching it too: none may start a
    // process on the old file meanwhile.
    let watchers = OpenSessions.shared.projects.values.compactMap { project in
      project.session(withID: target.sessionID).flatMap {
        $0.isWatching && $0 !== item ? (project, $0) : nil
      }
    }
    let rows = [session] + watchers.map(\.1.session)
    for row in rows { row.isMoving = true }
    var moved = false
    defer { if !moved { for row in rows { row.isMoving = false } } }
    if session.isProcessRunning, await !session.stopAndWait() {
      return FolderMoves.notMoved(String(localized: "Claude Code did not quit in time."))
    }
    guard !isStopped, sessions.contains(where: { $0.id == item.id }) else { return }
    // A terminal may have resumed it while it stopped.
    if SessionMonitor.shared.liveIDs.contains(target.sessionID) {
      return FolderMoves.notMoved(
        String(localized: "It is open in another app. Close it there first."))
    }
    // As the CLI wrote it into the transcript: links resolved (`/tmp` is `/private/tmp`).
    let oldCwd = ProjectPath.resolved(target.cwd)
    let newCwd = ProjectPath.resolved(folder.path(percentEncoded: false))
    let transcript = target.transcriptFile
    let account = target.account
    let outcome = await Task.detached {
      SessionFolderMover.move(transcript: transcript, in: account, from: oldCwd, to: newCwd)
    }.value
    switch outcome {
    case .moved: break
    case .skipped(.alreadyThere):
      return FolderMoves.notMoved(String(localized: "That folder already holds this session."))
    case .skipped: return
    case .failed(let reason): return FolderMoves.notMoved(reason)
    }
    moved = true
    var next = target
    next.cwd = newCwd
    next.file = SessionFolderMover.destination(of: transcript, in: account, cwd: newCwd)
      .path(percentEncoded: false)
    next.movedFrom = oldCwd
    FolderNotes.keep(from: oldCwd, sessionID: target.sessionID)
    let carried = FolderMoves.Carried(item)
    // The rows only watching it read the old file: they go, as the tab here does.
    for (project, watcher) in watchers { project.removeMoved(watcher) }
    removeMoved(item)
    FolderMoves.open(next, in: folder, carrying: carried)
  }

  /// A copy of `item` continued in `folder`'s window; `item` stays as it is.
  func forkIntoFolder(_ item: ProjectSession, _ folder: URL) {
    guard folderForkRefusal(for: item) == nil,
      var target = item.session.savedTarget ?? item.session.resuming
    else { return }
    let oldCwd = target.cwd
    target.forks = true
    target.cwd = ProjectPath.resolved(folder.path(percentEncoded: false))
    target.movedFrom = oldCwd
    var carried = FolderMoves.Carried(item)
    carried.draft = ""
    carried.attachments = []
    FolderMoves.open(target, in: folder, carrying: carried)
  }

  /// A tab whose session moved to another folder: gone from this window, and from Reopen
  /// Closed Tab, which would resume it where it no longer is.
  func removeMoved(_ item: ProjectSession) {
    removeWithoutRemembering(item)
  }
}

@MainActor enum FolderMoves {
  /// Where a session can go from `project`: the other project windows open on this Mac, then
  /// the projects listed on Home, by name.
  static func destinations(from project: Project) -> [URL] {
    let own = ProjectPath.normalize(project.folder)
    var seen: Set<String> = [own]
    var open: [URL] = []
    for other in OpenSessions.shared.ordered where other.runner == nil {
      let path = ProjectPath.normalize(other.folder)
      if seen.insert(path).inserted { open.append(other.folder) }
    }
    let tracked = ProjectList.shared.tracked.paths.map(ProjectPath.normalize)
      .filter { seen.insert($0).inserted && FileManager.default.fileExists(atPath: $0) }
      .map { URL(filePath: $0, directoryHint: .isDirectory) }
    let byName: (URL, URL) -> Bool = {
      $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
    }
    return open.sorted(by: byName) + tracked.sorted(by: byName)
  }

  /// The folder picked in an open panel, nil when cancelled.
  static func chooseFolder(title: String) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = true
    panel.message = title
    panel.prompt = String(localized: "Choose")
    return panel.runModal() == .OK ? panel.url : nil
  }

  /// What the tab had picked and typed, which the one in the other window takes on.
  struct Carried {
    var mode: PermissionMode?
    var model: String?
    var effort: String?
    var draft: String
    var attachments: [Attachment]

    init(_ item: ProjectSession) {
      mode = item.session.modePick
      model = item.session.modelPick
      effort = item.session.effortPick
      draft = item.draft
      attachments = item.attachments
    }

    func apply(to item: ProjectSession) {
      if let mode { item.session.setMode(mode) }
      if let model { item.session.setModel(model) }
      if let effort { item.session.setEffort(effort) }
      if !draft.isEmpty { item.draft = draft }
      if !attachments.isEmpty { item.attachments = attachments }
    }
  }

  /// `target` opened in `folder`'s window, brought forward, or in a window opened for it,
  /// with what the tab had `carried` over.
  static func open(_ target: ResumeTarget, in folder: URL, carrying carried: Carried) {
    let route = WindowRoute.project(folder)
    if let project = OpenSessions.shared.project(for: route) {
      carried.apply(to: project.attach(target))
      project.workspace.window?.makeKeyAndOrderFront(nil)
      return
    }
    // The window attaches it once it is up, and takes what it carries (`takeCarried`).
    pendingCarried[carryKey(target)] = carried
    OpenSessions.shared.requestAttach(target, in: ProjectPath.normalize(folder))
    WindowTabs.open(route, asTab: true)
  }

  /// What the tabs to attach in a window still opening carry, by `carryKey`.
  private static var pendingCarried: [String: Carried] = [:]

  private static func carryKey(_ target: ResumeTarget) -> String {
    "\(target.sessionID)|\(target.forks == true)"
  }

  /// A tab a window just attached for `target`: what it carries, once.
  static func takeCarried(for target: ResumeTarget, into item: ProjectSession) {
    pendingCarried.removeValue(forKey: carryKey(target))?.apply(to: item)
  }

  static func notMoved(_ reason: String) {
    let alert = NSAlert()
    alert.messageText = String(localized: "The session was not moved.")
    alert.informativeText = reason
    alert.runModal()
  }
}

/// The folder a moved session came from, kept by its id until its next prompt tells the
/// agent: a relaunch, or the tab closed and opened again, before then still tells it.
enum FolderNotes {
  private static let key = "drakar.folderMoveNotes"

  static func keep(from oldCwd: String, sessionID: String) {
    var notes = all
    notes[sessionID] = oldCwd
    ClaudeChoice.defaults.set(notes, forKey: key)
  }

  static func from(sessionID: String) -> String? { all[sessionID] }

  static func clear(sessionID: String) {
    var notes = all
    guard notes.removeValue(forKey: sessionID) != nil else { return }
    ClaudeChoice.defaults.set(notes, forKey: key)
  }

  private static var all: [String: String] {
    ClaudeChoice.defaults.dictionary(forKey: key) as? [String: String] ?? [:]
  }
}

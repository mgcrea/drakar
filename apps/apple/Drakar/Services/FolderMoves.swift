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
    session.isMoving = true
    var moved = false
    defer { if !moved { session.isMoving = false } }
    if session.isProcessRunning, await !session.stopAndWait() {
      return FolderMoves.notMoved(String(localized: "Claude Code did not quit in time."))
    }
    guard !isStopped, sessions.contains(where: { $0.id == item.id }) else { return }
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
    let draft = item.draft
    // Rows elsewhere only watching it read the old file: they go, as the tab here does.
    for project in OpenSessions.shared.projects.values {
      if let watcher = project.session(withID: target.sessionID), watcher.isWatching,
        watcher !== item
      {
        project.removeMoved(watcher)
      }
    }
    removeMoved(item)
    FolderMoves.open(next, in: folder, draft: draft)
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
    FolderMoves.open(target, in: folder, draft: "")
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

  /// `target` opened in `folder`'s window, brought forward, or in a window opened for it.
  static func open(_ target: ResumeTarget, in folder: URL, draft: String) {
    let route = WindowRoute.project(folder: folder.path(percentEncoded: false))
    if let project = OpenSessions.shared.project(for: route) {
      let item = project.attach(target)
      if !draft.isEmpty { item.draft = draft }
      project.workspace.window?.makeKeyAndOrderFront(nil)
      return
    }
    OpenSessions.shared.requestAttach(target, in: folder.path(percentEncoded: false))
    WindowTabs.open(route, asTab: true)
  }

  static func notMoved(_ reason: String) {
    let alert = NSAlert()
    alert.messageText = String(localized: "The session was not moved.")
    alert.informativeText = reason
    alert.runModal()
  }
}

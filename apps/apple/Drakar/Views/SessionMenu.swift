import AppKit
import DrakarKit
import SwiftUI

/// A tab's context menu: what can be done to its session, and closing it or the tabs beside
/// it. Right-clicked among several marked tabs, what to do to them all.
struct SessionMenu: View {
  let item: ProjectSession
  let project: Project

  var body: some View {
    if project.sendsToMarked, project.marked.contains(item.id) {
      markedMenu
    } else {
      menu
    }
  }

  @ViewBuilder private var menu: some View {
    if item.closingAsk != nil {
      Button("Dismiss") { project.dismissAsk(item) }
      Divider()
    }
    if !item.isWatching {
      if item.isStarred {
        Button("Unstar Session", systemImage: "star.slash") { item.isStarred = false }
      } else {
        Button("Star Session", systemImage: "star") { item.isStarred = true }
      }
    }
    if item.isChildPinned || project.canPinChild(item) {
      Button(item.isChildPinned ? "Unpin Child Tab" : "Pin Child Tab") {
        item.isChildPinned.toggle()
      }
    }
    Button("Rename…") { RenameSessionPrompt.run(for: item, over: project.workspace.window) }
      .disabled(!project.canRename(item))
    if project.parent(of: item) != nil {
      Button("Show Parent Session") { project.showParent(of: item) }
        .disabled(project.parentTab(of: item) == nil)
    }
    // Hidden for an agent that cannot fork (Codex), disabled while a turn runs.
    if project.offersFork(item), (item.session.resuming ?? item.session.savedTarget) != nil {
      Button("Fork a Copy") { project.fork(item) }
        .disabled(!project.canFork(item))
    }
    Divider()
    if item.session.isProcessRunning {
      Button("End Session") {
        Self.confirmEnding([item], over: project.workspace.window) { project.end(item) }
      }
    }
    Button("Close Tab") { TabClosing.request(item, in: project) }
    let visible = project.visibleTabs
    Button("Close Other Tabs") { project.closeOthers(than: item) }
      .disabled(visible.count < 2 || !visible.contains { $0 === item })
    Button("Close Tabs to the Right") { project.closeToTheRight(of: item) }
      .disabled(visible.last === item || !visible.contains { $0 === item })
    Divider()
    // Not greyed when already sorted: reading every tab's title here would redraw every
    // tab as any title changes.
    Button("Sort Tabs by Name") { project.sortTabsByName() }
      .disabled(visible.count < 2)
    let accountCandidate = SessionMoves.candidate(for: item)
    let accountTargets = accountCandidate.map { SessionMoves.destinations(from: $0.account) } ?? []
    let offersProvider = project.offersProviderMove(for: item)
    let offersFolder = project.offersFolderMove(item)
    if offersProvider || !accountTargets.isEmpty || offersFolder {
      Divider()
      if offersProvider {
        let isStarted = item.session.isStarted
        let refusal = project.providerMoveRefusal(for: item)
        Menu(isStarted ? "Move to Provider" : "Switch Provider") {
          ForEach(AgentKind.allCases.filter { $0 != item.session.agent }, id: \.self) { agent in
            Button(agent.name) {
              Task { await project.moveProvider(item, to: agent) }
            }
            .disabled(refusal != nil)
          }
          if let refusal {
            Divider()
            Text(refusal)
          }
        }
      }
      if offersFolder {
        FolderMenus(item: item, project: project)
      }
      if let candidate = accountCandidate, !accountTargets.isEmpty {
        Menu("Move to") {
          ForEach(accountTargets, id: \.key) { account in
            Button(AccountStore.shared.profile(for: account).name) {
              SessionMoves.moveOne(candidate, to: account)
            }
          }
        }
      }
    }
    Divider()
    Button("Copy Session as Markdown") { SessionExport.copy(item) }
    Button("Export Session…") { SessionExport.save(item) }
    if let id = item.sessionID {
      Button("Copy Session ID") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(id, forType: .string)
      }
    }
    if let file = item.session.savedTarget?.transcriptFile, !item.session.isOnRunner {
      Button("Show Transcript in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }
  }

  /// What a right-click on one of several marked tabs does to them all.
  @ViewBuilder private var markedMenu: some View {
    let marked = project.markedSessions
    if marked.contains(where: \.session.isProcessRunning) {
      Button("End \(marked.count) Sessions") {
        Self.confirmEnding(marked, over: project.workspace.window) { project.stopMarked() }
      }
    }
    // As Close Other Tabs: a tab that would ask stays open, marked.
    Button("Close \(marked.count) Tabs") { project.closeMarked() }
    Divider()
    Button("Unmark All") { project.clearMarks() }
  }

  /// End Session: a runner's sessions are asked about every time, nothing resuming them
  /// once ended; this Mac's only mid-turn, as any stop is.
  static func confirmEnding(
    _ items: [ProjectSession], over window: NSWindow?, then action: @escaping () -> Void
  ) {
    let onRunner = items.filter { $0.session.isOnRunner && $0.session.isProcessRunning }
    guard !onRunner.isEmpty else {
      if items.count == 1 { return confirmIfRunning(items[0], over: window, then: action) }
      return confirmIfRunning(items, over: window, then: action)
    }
    let alert = EndingOnRunner.alert(titles: onRunner.map(\.displayTitle))
    alert.ask(over: window) { if $0 { action() } }
  }

  /// As for one tab, once for the marked tabs still working. A runner's is let go, not
  /// stopped, by any stop but End Session's, so it does not count.
  static func confirmIfRunning(
    _ items: [ProjectSession], over window: NSWindow?, then action: @escaping () -> Void
  ) {
    let working = items.filter { $0.session.status.isWorking && !$0.session.isOnRunner }
      .count
    guard working > 0 else { return action() }
    let alert = NSAlert()
    alert.messageText =
      working == 1
      ? String(localized: "1 session is still working.")
      : String(localized: "\(working) sessions are still working.")
    alert.informativeText = String(localized: "Stopping them now ends their turns part-way.")
    alert.addButton(withTitle: String(localized: "Stop"))
    alert.addButton(withTitle: String(localized: "Cancel"))
    alert.ask(over: window) { if $0 { action() } }
  }

  /// Mid-turn, stopping loses the turn: ask first. A runner's is let go instead, as above.
  static func confirmIfRunning(
    _ item: ProjectSession, over window: NSWindow?, then action: @escaping () -> Void
  ) {
    guard item.session.status.isWorking, !item.session.isOnRunner else { return action() }
    stopsTurnAlert(for: item).ask(over: window) { if $0 { action() } }
  }

  /// "Still working": stopping `item` now would end its turn part-way.
  static func stopsTurnAlert(for item: ProjectSession) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = String(localized: "“\(item.displayTitle)” is still working.")
    alert.informativeText =
      item.session.status.isRunning
      ? String(localized: "Stopping it now ends the turn part-way.")
      : String(localized: "Stopping it now stops what it runs in the background.")
    alert.addButton(withTitle: String(localized: "Stop"))
    alert.addButton(withTitle: String(localized: "Cancel"))
    return alert
  }
}

/// Closing one tab, from its × or Close Tab: at once, unless closing would lose something
/// (`Project.closeAsk(for:)`), which is asked about first. A draft is asked about before a
/// turn, and a tab with both asks both.
@MainActor enum TabClosing {
  static func request(_ item: ProjectSession, in project: Project) {
    switch project.closeAsk(for: item) {
    case .unsentDraft:
      let alert = NSAlert()
      alert.messageText = String(
        localized: "Close “\(item.displayTitle)”? Its unsent message will be lost.")
      alert.addButton(withTitle: String(localized: "Close"))
      alert.addButton(withTitle: String(localized: "Cancel"))
      alert.ask(over: project.workspace.window) { closes in
        guard closes else { return }
        // Asked again once answered: the turn may have ended, or started, meanwhile.
        guard project.closeAsk(for: item, draftConfirmed: true) == .stopsTurn else {
          return project.closeTab(item)
        }
        stopTurn(item, in: project)
      }
    case .stopsTurn: stopTurn(item, in: project)
    case nil: project.closeTab(item)
    }
  }

  private static func stopTurn(_ item: ProjectSession, in project: Project) {
    SessionMenu.stopsTurnAlert(for: item).ask(over: project.workspace.window) {
      if $0 { project.closeTab(item) }
    }
  }
}

/// Move to Project and Fork into Project (`FolderMoves`): the other project windows and
/// Home's projects, then any folder.
private struct FolderMenus: View {
  let item: ProjectSession
  let project: Project

  var body: some View {
    let folders = FolderMoves.destinations(from: project)
    let moveRefusal = project.folderMoveRefusal(for: item)
    Menu("Move to Project") {
      entries(folders, refusal: moveRefusal, choosing: String(localized: "Move the session to:")) {
        folder in
        Task { await project.moveToFolder(item, folder) }
      }
    }
    let forkRefusal = project.folderForkRefusal(for: item)
    Menu("Fork into Project") {
      entries(folders, refusal: forkRefusal, choosing: String(localized: "Fork the session into:"))
      {
        folder in
        project.forkIntoFolder(item, folder)
      }
    }
  }

  @ViewBuilder private func entries(
    _ folders: [URL], refusal: String?, choosing title: String,
    action: @escaping (URL) -> Void
  ) -> some View {
    ForEach(folders, id: \.self) { folder in
      Button(folder.lastPathComponent) { action(folder) }
        .disabled(refusal != nil)
    }
    if !folders.isEmpty { Divider() }
    Button("Other Folder…") {
      if let folder = FolderMoves.chooseFolder(title: title) { action(folder) }
    }
    .disabled(refusal != nil)
    if let refusal {
      Divider()
      Text(refusal)
    }
  }
}

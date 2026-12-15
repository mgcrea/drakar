import DrakarKit
import Foundation
import Testing

@testable import Drakar

@MainActor
@Suite("Previous and Next Session, and the sidebar's arrow keys")
struct SessionStepTests {

  private func project() throws -> Project {
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-step-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return Project(folder: folder)
  }

  @Test func starsLeadTheSidebarWithoutMovingTabs() throws {
    let project = try project()
    let a = project.newSession()
    let b = project.newSession()
    let c = project.newSession()
    c.isStarred = true
    b.isStarred = true
    #expect(project.shownHeld.map(\.id) == [b.id, c.id, a.id])
    #expect(project.held.map(\.id) == [a.id, b.id, c.id])
    b.isStarred = false
    #expect(project.shownHeld.map(\.id) == [c.id, a.id, b.id])
  }

  @Test func starsRestoreWithOpenSessions() throws {
    let folder = try project().folder
    let target = ResumeTarget(
      sessionID: "thr-1", cwd: folder.path(percentEncoded: false), file: "",
      accountDirectory: "/h", accountIsDefault: true, agent: .codex)
    let original = Project(folder: folder, restoring: StoredProject(sessions: [target]))
    let item = try #require(original.held.first)
    #expect(!item.isStarred)
    item.isStarred = true
    let restored = Project(folder: folder, restoring: original.stored)
    #expect(restored.held.first?.isStarred == true)
  }

  @Test func nextAndPreviousWalkTheListAndWrap() throws {
    let project = try project()
    let a = project.newSession()
    let b = project.newSession()
    let c = project.newSession()  // tabs: a, b, c, in the order made
    project.select(a)
    #expect(project.step(1, wrapping: true))
    #expect(project.selectedID == b.id)
    project.step(1, wrapping: true)
    #expect(project.selectedID == c.id)
    project.step(1, wrapping: true)
    #expect(project.selectedID == a.id)
    project.step(-1, wrapping: true)
    #expect(project.selectedID == c.id)
  }

  @Test func theArrowKeysStopAtTheEnds() throws {
    let project = try project()
    let a = project.newSession()
    _ = project.newSession()
    let c = project.newSession()
    project.select(a)
    project.step(-1, wrapping: false)
    #expect(project.selectedID == a.id)
    project.select(c)
    project.step(1, wrapping: false)
    #expect(project.selectedID == c.id)
  }

  /// A step onto another tab leaves the composer to the deck, which gives it the keys once
  /// the session is in the window (`SessionDeckTests`); onto the tab shown, which the deck
  /// does not show again, the composer is asked here. Once either way.
  @Test func theShownSessionsComposerTakesTheKeysOnlyWhenAsked() throws {
    let project = try project()
    let a = project.newSession()
    _ = project.newSession()
    project.select(a)
    project.step(1, wrapping: false, focusingComposer: false)
    #expect(!project.focusesComposer)
    let requests = a.focusRequest
    project.step(-1, wrapping: false)
    #expect(project.focusesComposer)
    #expect(a.focusRequest == requests)
    project.step(-1, wrapping: false)
    #expect(project.selectedID == a.id)
    #expect(a.focusRequest == requests + 1)
    project.step(-1, wrapping: false, focusingComposer: false)
    #expect(a.focusRequest == requests + 1)
  }

  /// A click on a tab asks for its composer the same way: the shown one's here, another's
  /// from the deck.
  @Test func aClickAsksForTheComposerOnce() throws {
    let project = try project()
    let a = project.newSession()
    let b = project.newSession()
    project.select(a)
    let (requestsA, requestsB) = (a.focusRequest, b.focusRequest)
    project.click(b, .plain)
    #expect(project.selectedID == b.id)
    #expect(b.focusRequest == requestsB)
    project.click(b, .plain)
    #expect(b.focusRequest == requestsB + 1)
    project.click(a, .toggle)
    #expect(a.focusRequest == requestsA)
  }

  /// Previous and Next Session go round the tabs only: an ended session listed below them,
  /// though Ended is expanded, is the sidebar's to open.
  @Test func stepStaysInTheTabs() async throws {
    let project = try project()
    let path = ProjectPath.normalize(project.folder)
    let account = ClaudeAccount(
      directory: project.folder.appending(path: "claude-config", directoryHint: .isDirectory),
      isDefault: false)
    let transcripts = account.directory.appending(
      path: "projects/\(ProjectPath.encodedPrefixes(for: path)[0])", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
    try Data(#"{"type":"user","cwd":"\#(path)","message":{"role":"user","content":"go"}}"#.utf8)
      .write(to: transcripts.appending(path: "e1.jsonl"))
    let monitor = SessionMonitor(accounts: [account])
    await monitor.include(folder: path)
    project.monitor = monitor
    let a = project.newSession()
    let b = project.newSession()
    project.showsEnded = true
    try #require(project.groups.ended.map(\.sessionID) == ["e1"])
    #expect(project.selectedID == b.id)
    project.step(1, wrapping: true)
    #expect(project.selectedID == a.id)
    project.step(-1, wrapping: true)
    #expect(project.selectedID == b.id)
    project.step(1, wrapping: false)
    #expect(project.selectedID == b.id)
    #expect(!project.tabs.contains { $0.sessionID == "e1" })
  }

  @Test func anEmptyWindowHasNowhereToGo() throws {
    #expect(!(try project()).step(1, wrapping: true))
  }

  /// `project` listing an ended session for each id, read from a transcript each under an
  /// account of the test's own.
  private func ended(_ ids: [String], in project: Project) async throws {
    let path = ProjectPath.normalize(project.folder)
    let account = ClaudeAccount(
      directory: project.folder.appending(path: "claude-config", directoryHint: .isDirectory),
      isDefault: false)
    let transcripts = account.directory.appending(
      path: "projects/\(ProjectPath.encodedPrefixes(for: path)[0])", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
    for id in ids {
      try Data(#"{"type":"user","cwd":"\#(path)","message":{"role":"user","content":"go"}}"#.utf8)
        .write(to: transcripts.appending(path: "\(id).jsonl"))
    }
    let monitor = SessionMonitor(accounts: [account])
    await monitor.include(folder: path)
    project.monitor = monitor
    try #require(project.groups.ended.count == ids.count)
  }

  private func preview(in project: Project) -> [String?] {
    project.tabs.filter(\.isWatching).map(\.sessionID)
  }

  /// While the Sessions pane's search holds words, the rows it lists, and so ↑ and ↓, are those
  /// that match; folded sections open, and ending the search lists every row again.
  @Test func theSearchNarrowsTheRowsTheArrowKeysGoThrough() throws {
    let project = try project()
    let a = project.newSession()
    let b = project.newSession()
    let c = project.newSession()
    (a.restoredTitle, b.restoredTitle, c.restoredTitle) = (
      "Fix the auth flow", "Docs", "Auth tests"
    )
    project.showsHeld = false
    project.beginSessionSearch()
    project.sessionSearch = "AUTH"
    #expect(project.shownHeld.map(\.id) == [a.id, c.id])
    #expect(project.heldShown && project.endedShown && project.archivedShown)
    project.select(a)
    #expect(project.stepSidebar(1))
    #expect(project.selectedID == c.id)
    #expect(!project.stepSidebar(1))
    project.endSessionSearch()
    #expect(!project.showsSessionSearch)
    #expect(project.shownHeld.count == 3)
    #expect(!project.heldShown)
  }

  /// The sidebar's ↓ walks from This Window's rows into Ended in the preview tab, then the
  /// next in its place, the keys staying in the list; it stops at the ends, and ↑ goes back
  /// into This Window.
  @Test func theSidebarsArrowKeysGoThroughItsRowsInThePreview() async throws {
    let project = try project()
    let a = project.newSession()
    try await ended(["e1", "e2"], in: project)
    project.showsEnded = true
    let rows = project.listedEnded(project.groups).map(\.sessionID)
    #expect(!project.stepSidebar(-1))
    #expect(project.stepSidebar(1))
    #expect(preview(in: project) == [rows[0]])
    #expect(project.selected?.sessionID == rows[0])
    #expect(!project.focusesComposer)
    #expect(project.stepSidebar(1))
    #expect(preview(in: project) == [rows[1]])
    #expect(project.tabs.count == 2)
    #expect(project.tabs.first?.id == a.id)
    #expect(!project.stepSidebar(1))
    #expect(preview(in: project) == [rows[1]])
    #expect(project.stepSidebar(-1))
    #expect(preview(in: project) == [rows[0]])
    #expect(project.stepSidebar(-1))
    #expect(project.selectedID == a.id)
    #expect(!project.stepSidebar(-1))
  }

  @Test func archivingMovesAnEndedRowAndUnarchivingRestoresIt() async throws {
    let project = try project()
    try await ended(["e1", "e2"], in: project)
    let summary = try #require(project.groups.ended.first)
    project.monitor.setArchived([summary], to: true)

    #expect(project.listedGroups.ended.count == 1)
    #expect(project.archivedEnded == [summary])
    #expect(FileManager.default.fileExists(atPath: summary.file.path))
    project.showsArchived = true
    #expect(project.stepSidebar(1))
    #expect(project.selected?.sessionID == summary.sessionID)

    project.monitor.setArchived([summary], to: false)
    #expect(project.listedGroups.ended.count == 2)
    #expect(project.archivedEnded.isEmpty)
  }

  /// A row another Drakar window holds as a tab is that window's to show: ↓ goes past it,
  /// rather than bringing that window forward and landing on the same row again.
  @Test func theSidebarsArrowKeysGoPastASessionAnotherWindowHolds() async throws {
    let project = try project()
    let a = project.newSession()
    try await ended(["e1", "e2", "e3"], in: project)
    let rows = project.listedEnded(project.groups)
    let other = Project(folder: project.folder)
    defer { other.stopAll() }
    other.attach(try #require(ResumeTarget(rows[0])))
    let window = UUID()
    OpenSessions.shared.register(other, window: window)
    defer { OpenSessions.shared.unregister(window: window) }
    try #require(project.listedGroups.elsewhere.map(\.sessionID) == [rows[0].sessionID])
    project.showsEnded = true
    let ended = project.listedEnded(project.groups).map(\.sessionID)
    #expect(project.stepSidebar(1))
    #expect(preview(in: project) == [ended[0]])
    #expect(project.stepSidebar(1))
    #expect(preview(in: project) == [ended[1]])
    #expect(!project.stepSidebar(1))
    #expect(project.stepSidebar(-1))
    #expect(preview(in: project) == [ended[0]])
    #expect(project.stepSidebar(-1))
    #expect(project.selectedID == a.id)
    #expect(!project.stepSidebar(-1))
  }

  /// The sidebar's keys walk This Window's rows and stop at the ends when Ended is folded.
  @Test func theSidebarsArrowKeysWalkThisWindowAndStopWhenEndedIsFolded() async throws {
    let project = try project()
    let a = project.newSession()
    let b = project.newSession(agent: .agy)
    project.select(a)
    try await ended(["e1"], in: project)
    project.showsEnded = false
    #expect(!project.stepSidebar(-1))
    #expect(project.stepSidebar(1))
    #expect(project.selectedID == b.id)
    #expect(!project.focusesComposer)
    #expect(!project.stepSidebar(1))
    #expect(project.selectedID == b.id)
    #expect(project.tabs.count == 2)
    #expect(project.stepSidebar(-1))
    #expect(project.selectedID == a.id)
  }
}

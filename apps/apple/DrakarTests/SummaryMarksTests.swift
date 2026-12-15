import DrakarKit
import Foundation
import Testing

@testable import Drakar

@MainActor
@Suite("Marking ended and archived sessions to archive them together")
struct SummaryMarksTests {

  /// A window over a folder with `ids` ended there, Ended expanded: its rows in list order.
  private func project(ended ids: [String]) async throws -> (Project, [SessionSummary]) {
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-summary-marks-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let project = Project(folder: folder)
    let path = ProjectPath.normalize(folder)
    let account = ClaudeAccount(
      directory: folder.appending(path: "claude-config", directoryHint: .isDirectory),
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
    project.showsEnded = true
    try #require(project.groups.ended.count == ids.count)
    return (project, project.rows(of: .ended))
  }

  private func ids(_ rows: [SessionSummary]) -> [String] { rows.map(\.sessionID) }

  @Test func automaticArchiveSkipsOpenTabsAndIgnoresSearch() async throws {
    let (project, rows) = try await project(ended: ["open", "ended"])
    project.attach(try #require(ResumeTarget(rows[0])))
    project.sessionSearch = "no matching sessions"
    project.autoArchiveEnded(afterDays: 7, now: .now.addingTimeInterval(8 * 86_400))
    #expect(project.monitor.archived == [rows[1].archiveKey])
    project.sessionSearch = "go"
    #expect(ids(project.shownArchived) == [rows[1].sessionID])
  }

  @Test func automaticArchiveRespectsCutoffAndRestores() async throws {
    let (project, rows) = try await project(ended: ["a"])
    let boundary = rows[0].modified.addingTimeInterval(86_400)
    project.autoArchiveEnded(afterDays: 0, now: boundary.addingTimeInterval(1))
    project.autoArchiveEnded(afterDays: 1, now: boundary)
    #expect(project.archivedEnded.isEmpty)
    project.autoArchiveEnded(afterDays: 1, now: boundary.addingTimeInterval(1))
    #expect(ids(project.archivedEnded) == ["a"])
    project.monitor.setArchived(rows, to: false)
    let restored = try #require(project.monitor.unarchivedAt[rows[0].archiveKey])
    project.autoArchiveEnded(afterDays: 1, now: restored.addingTimeInterval(86_399))
    #expect(project.archivedEnded.isEmpty)
    project.autoArchiveEnded(afterDays: 1, now: restored.addingTimeInterval(86_401))
    #expect(ids(project.archivedEnded) == ["a"])
    #expect(project.monitor.unarchivedAt.isEmpty)
  }

  /// ⌘-click marks and unmarks, without opening the row.
  @Test func commandClickTogglesWithoutOpening() async throws {
    let (project, rows) = try await project(ended: ["a", "b", "c"])
    project.click(rows[0], in: .ended, .toggle)
    project.click(rows[2], in: .ended, .toggle)
    #expect(ids(project.markedSummaryRows) == ids([rows[0], rows[2]]))
    #expect(project.tabs.isEmpty)
    project.click(rows[0], in: .ended, .toggle)
    #expect(ids(project.markedSummaryRows) == ids([rows[2]]))
  }

  /// ⇧-click marks the rows from the last clicked to this one, in the list's order.
  @Test func shiftClickMarksTheRange() async throws {
    let (project, rows) = try await project(ended: ["a", "b", "c", "d"])
    project.click(rows[1], in: .ended, .plain)
    project.click(rows[3], in: .ended, .extend)
    #expect(ids(project.markedSummaryRows) == ids(Array(rows[1...3])))
  }

  /// The row in the preview is marked with the first ⌘-click, as the shown tab is.
  @Test func thePreviewedRowIsMarkedWithTheFirst() async throws {
    let (project, rows) = try await project(ended: ["a", "b", "c"])
    project.click(rows[0], in: .ended, .plain)
    project.openEnded(rows[0])
    project.click(rows[2], in: .ended, .toggle)
    #expect(ids(project.markedSummaryRows) == ids([rows[0], rows[2]]))
  }

  /// Archive N Sessions archives the marked rows alone and clears the marks; from Archived,
  /// it unarchives them.
  @Test func archivingTheMarkedRowsAndBack() async throws {
    let (project, rows) = try await project(ended: ["a", "b", "c"])
    project.click(rows[0], in: .ended, .toggle)
    project.click(rows[1], in: .ended, .toggle)
    #expect(project.archiveMarked())
    #expect(ids(project.listedGroups.ended) == ids([rows[2]]))
    #expect(Set(ids(project.archivedEnded)) == Set(ids(Array(rows[0...1]))))
    #expect(project.markedSummaries.isEmpty)
    #expect(!project.archiveMarked())

    project.showsArchived = true
    let archived = project.rows(of: .archived)
    for row in archived { project.click(row, in: .archived, .toggle) }
    #expect(project.archiveMarked())
    #expect(project.archivedEnded.isEmpty)
    #expect(project.listedGroups.ended.count == 3)
  }

  /// Marks stay in one section, and never beside the tabs' marks, which say where the
  /// composer sends.
  @Test func marksStayInOneSectionAndApartFromTabs() async throws {
    let (project, rows) = try await project(ended: ["a", "b", "c"])
    project.monitor.setArchived([rows[2]], to: true)
    project.showsArchived = true
    let ended = project.rows(of: .ended)
    let archived = try #require(project.rows(of: .archived).first)

    project.click(ended[0], in: .ended, .toggle)
    project.click(archived, in: .archived, .toggle)
    #expect(project.markedSection == .archived)
    #expect(ids(project.markedSummaryRows) == [archived.sessionID])

    let a = project.newSession()
    let b = project.newSession()
    project.select(a)
    project.click(b, .toggle)
    #expect(project.markedSummaries.isEmpty)
    #expect(project.marked == [a.id, b.id])

    project.click(ended[1], in: .ended, .toggle)
    #expect(project.marked.isEmpty)
    #expect(ids(project.markedSummaryRows) == [ended[1].sessionID])
    project.clearMarks()
    #expect(!project.hasMarks)
  }

  private func preview(in project: Project) -> [String?] {
    project.tabs.filter(\.isWatching).map(\.sessionID)
  }

  /// ⌘⌫ with nothing marked archives the previewed row of Ended, and the preview moves on to
  /// the next row, then to the one before at the end, and closes once Ended is empty.
  @Test func commandDeleteArchivesThePreviewAndMovesOn() async throws {
    let (project, rows) = try await project(ended: ["a", "b", "c"])
    project.openEnded(rows[1])
    #expect(project.archiveFromKeyboard())
    #expect(ids(project.archivedEnded) == [rows[1].sessionID])
    #expect(preview(in: project) == [rows[2].sessionID])
    #expect(project.archiveFromKeyboard())
    #expect(preview(in: project) == [rows[0].sessionID])
    #expect(project.archiveFromKeyboard())
    #expect(project.listedGroups.ended.isEmpty)
    #expect(project.tabs.isEmpty)
    #expect(!project.archiveFromKeyboard())
  }

  /// ⌘⌫ archives the marked rows of Ended; the preview, among them, moves to the first row
  /// left after it.
  @Test func commandDeleteArchivesTheMarkedRows() async throws {
    let (project, rows) = try await project(ended: ["a", "b", "c", "d"])
    project.openEnded(rows[1])
    project.click(rows[2], in: .ended, .toggle)
    #expect(ids(project.markedSummaryRows) == ids(Array(rows[1...2])))
    #expect(project.archiveFromKeyboard())
    #expect(Set(ids(project.archivedEnded)) == Set(ids(Array(rows[1...2]))))
    #expect(preview(in: project) == [rows[3].sessionID])
    #expect(project.markedSummaries.isEmpty)
  }

  /// ⌘⌫ only puts sessions away: in Archived it does nothing, marked or previewed.
  @Test func commandDeleteNeverUnarchives() async throws {
    let (project, rows) = try await project(ended: ["a", "b"])
    project.monitor.setArchived(rows, to: true)
    project.showsArchived = true
    let archived = project.rows(of: .archived)
    project.openEnded(archived[0])
    #expect(!project.archiveFromKeyboard())
    for row in archived { project.click(row, in: .archived, .toggle) }
    #expect(!project.archiveFromKeyboard())
    #expect(project.archivedEnded.count == 2)
  }

  /// A plain click on an ended row opens it and leaves the tabs' marks, where the composer
  /// sends, as they were.
  @Test func aPlainClickKeepsTheTabsMarks() async throws {
    let (project, rows) = try await project(ended: ["a", "b"])
    let a = project.newSession()
    let b = project.newSession()
    project.select(a)
    project.click(b, .toggle)
    project.click(rows[0], in: .ended, .plain)
    #expect(project.marked == [a.id, b.id])
    #expect(project.markedSummaries.isEmpty)
  }

  /// A folded section's marks act on nothing: no row there can be seen to be marked.
  @Test func aFoldedSectionsMarksActOnNothing() async throws {
    let (project, rows) = try await project(ended: ["a", "b"])
    project.click(rows[0], in: .ended, .toggle)
    project.showsEnded = false
    #expect(project.markedSummaryRows.isEmpty)
    #expect(!project.archiveMarked())
    #expect(!project.hasMarks)
    #expect(project.listedGroups.ended.count == 2)
  }

  /// Archive All Ended takes every ended row, past the 20 listed too.
  @Test func archiveAllEndedTakesEveryRow() async throws {
    let (project, rows) = try await project(ended: (0..<22).map { "s\($0)" })
    project.click(rows[0], in: .ended, .toggle)
    project.archiveAllEnded()
    #expect(project.markedSummaries.isEmpty)
    #expect(project.listedGroups.ended.isEmpty)
    #expect(project.archivedEnded.count == 22)
  }

  /// The archive menu's "older than" picks rows by their last activity, and archiving them
  /// leaves the newer ones in Ended and unmarks only those it took.
  @Test func archiveOlderTakesOnlyStaleRows() async throws {
    let (project, rows) = try await project(ended: ["a", "b", "c"])
    let now = Date.now
    let fresh = try #require(rows.first { $0.sessionID == "b" })
    let stale = rows.filter { $0.sessionID != "b" }.map {
      var row = $0
      row.modified = now.addingTimeInterval(-2 * 24 * 3600)
      return row
    }
    let older = Project.ended(stale + [fresh], olderThan: 24 * 3600, now: now)
    #expect(Set(ids(older)) == ["a", "c"])
    project.click(stale[0], in: .ended, .toggle)
    project.click(fresh, in: .ended, .toggle)
    project.archiveEnded(older)
    #expect(ids(project.listedGroups.ended) == ["b"])
    #expect(project.markedSummaries == [fresh.id])
  }
}

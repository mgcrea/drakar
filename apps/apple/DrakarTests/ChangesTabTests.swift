import DrakarKit
import Foundation
import Testing

@testable import Drakar

@MainActor
@Suite("A changed file's diff tab, opened from the Changes pane")
struct ChangesTabTests {

  private func git(_ arguments: [String], in folder: URL) async throws {
    let environment = [
      "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.com",
      "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.com",
      "HOME": folder.path(percentEncoded: false), "GIT_CONFIG_NOSYSTEM": "1",
    ]
    let output = try await ProcessRunner.run(
      URL(filePath: "/usr/bin/git"), arguments, environment: environment,
      currentDirectory: folder, timeout: .seconds(8))
    try #require(
      output.status == 0, "git \(arguments): \(String(decoding: output.errors, as: UTF8.self))")
  }

  /// A repository with `a.txt` committed, then its second line changed in the working tree.
  private func repository() async throws -> URL {
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "drakar-changes-\(UUID())", directoryHint: .isDirectory)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try await git(["init", "-q", "-b", "main"], in: folder)
    try Data("one\ntwo\nthree\n".utf8).write(to: folder.appending(path: "a.txt"))
    try await git(["add", "a.txt"], in: folder)
    try await git(["commit", "-q", "-m", "one"], in: folder)
    try Data("one\n2\nthree\n".utf8).write(to: folder.appending(path: "a.txt"))
    return folder
  }

  private func file(_ tab: ChangesTab) throws -> CommitPatch.File? {
    guard case .loaded(let file) = tab.state else {
      Issue.record("Expected the diff, got \(tab.state)")
      return nil
    }
    return file
  }

  @Test func aRowOpensTheWholeFileWithItsChangesInPlace() async throws {
    let folder = try await repository()
    defer { try? FileManager.default.removeItem(at: folder) }
    let workspace = Workspace(folder: folder)
    await workspace.refreshGitStatus(in: folder)
    guard case .repository(let status) = workspace.gitStatus,
      let entry = status.sections.first?.entries.first
    else {
      Issue.record("Expected the status")
      return
    }
    let source = ChangesTab.Source(root: status.root, change: entry.change, group: entry.group)
    #expect(source.side == .workingTree)

    workspace.openChanges(source)
    workspace.openChanges(source)
    #expect(workspace.tabs.count == 1)
    #expect(workspace.focusedPane == .editor)
    let tab = try #require(workspace.activeTab?.changes)
    #expect(tab.title == "a.txt (Working Tree)")

    await tab.load()
    let diff = try #require(try file(tab))
    #expect(
      diff.lines == [
        DiffLine(.context, "one"), DiffLine(.removed, "two"), DiffLine(.added, "2"),
        DiffLine(.context, "three"),
      ])
    #expect(
      DiffLineNumbers.number(diff.lines) == [
        DiffLineNumbers(old: 1, new: 1), DiffLineNumbers(old: 2, new: nil),
        DiffLineNumbers(old: nil, new: 2), DiffLineNumbers(old: 3, new: 3),
      ])
    #expect(ChangesTabView.firstChangedLine(diff) == 2)
    #expect(tab.fileURL != nil)

    // Staged, the change leaves the working tree's side and shows on the staged one.
    try await git(["add", "a.txt"], in: folder)
    await tab.load()
    #expect(try file(tab) == nil)
    let staged = ChangesTab(ChangesTab.Source(root: folder, path: "a.txt", side: .staged))
    await staged.load()
    #expect(try file(staged)?.added == 1)
    #expect(try file(staged)?.removed == 1)

    workspace.requestClose(workspace.tabs[0])
    #expect(workspace.tabs.isEmpty)
  }

  @Test func anUntrackedFileIsAllAddedAndADeletedOneAllRemoved() async throws {
    let folder = try await repository()
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data("new\nfile\n".utf8).write(to: folder.appending(path: "b.txt"))

    let untracked = ChangesTab(ChangesTab.Source(root: folder, path: "b.txt", side: .untracked))
    await untracked.load()
    #expect(try file(untracked)?.lines == [DiffLine(.added, "new"), DiffLine(.added, "file")])
    #expect(try file(untracked)?.status == .added)

    try FileManager.default.removeItem(at: folder.appending(path: "a.txt"))
    let deleted = ChangesTab(ChangesTab.Source(root: folder, path: "a.txt", side: .workingTree))
    await deleted.load()
    #expect(try file(deleted)?.lines.allSatisfy { $0.kind == .removed } == true)
    #expect(try file(deleted)?.removed == 3)
    #expect(deleted.fileURL == nil)
  }
}

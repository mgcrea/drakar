import DrakarKit
import Foundation
import Testing

@testable import Drakar

@MainActor
@Suite("The History pane's commits and a commit's tab")
struct GitHistoryTests {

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

  private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "drakar-history-\(UUID())", directoryHint: .isDirectory)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  /// `repo` on main with two commits pushed to `origin.git` and one not, and a worktree on
  /// `tabs` one commit ahead of the first.
  private func repository(in parent: URL) async throws -> (main: URL, tabs: URL) {
    let main = parent.appending(path: "repo", directoryHint: .isDirectory)
    let origin = parent.appending(path: "origin.git", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
    try await git(["init", "--bare", "--initial-branch=main"], in: origin)
    try await git(["init", "--initial-branch=main"], in: main)
    try Data(".claude/\n".utf8).write(to: main.appending(path: ".gitignore"))
    try await git(["add", ".gitignore"], in: main)
    try await git(["commit", "-m", "one"], in: main)
    try await git(["worktree", "add", "-b", "tabs", ".claude/worktrees/tabs"], in: main)
    let tabs = main.appending(path: ".claude/worktrees/tabs", directoryHint: .isDirectory)
    try await git(["commit", "--allow-empty", "-m", "tabs work"], in: tabs)
    try Data("hello\n".utf8).write(to: main.appending(path: "a.txt"))
    try await git(["add", "a.txt"], in: main)
    try await git(["commit", "-m", "two", "-m", "The body."], in: main)
    try await git(["remote", "add", "origin", origin.path(percentEncoded: false)], in: main)
    try await git(["push", "-u", "origin", "main"], in: main)
    try await git(["tag", "v1"], in: main)
    try Data("hello\nworld\n".utf8).write(to: main.appending(path: "a.txt"))
    try await git(["commit", "-am", "three"], in: main)
    return (main, tabs)
  }

  @Test func foldedReadsOnlyWhatIsNotPushedThenOpenTheLog() async throws {
    let parent = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: parent) }
    let (main, _) = try await repository(in: parent)
    let workspace = Workspace(folder: main)

    await workspace.refreshHistory(in: main, withLog: false)
    guard case .repository(let folded) = workspace.history else {
      Issue.record("Expected a repository")
      return
    }
    #expect(folded.commits == nil)
    #expect(folded.unpushed?.count == 1)
    #expect(folded.refs.branch == "main")
    #expect(folded.refs.upstream == "refs/remotes/origin/main")

    await workspace.refreshHistory(in: main, withLog: true)
    guard case .repository(let open) = workspace.history, let commits = open.commits else {
      Issue.record("Expected the log")
      return
    }
    #expect(commits.map(\.subject) == ["three", "two", "one"])
    #expect(open.rows.count == 3)
    #expect(open.unpushed == [commits[0].hash])
    #expect(commits[0].refs.first == GitRefLabel(name: "main", kind: .branch, isHead: true))
    #expect(commits[1].refs.contains(GitRefLabel(name: "origin/main", kind: .remote)))
    #expect(commits[1].refs.contains(GitRefLabel(name: "v1", kind: .tag)))
    #expect(!open.hasMore)
  }

  @Test func aWorktreeShowsItsBranchBesideTheBase() async throws {
    let parent = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: parent) }
    let (_, tabs) = try await repository(in: parent)
    let workspace = Workspace(folder: tabs)

    await workspace.refreshHistory(in: tabs, withLog: true)
    guard case .repository(let read) = workspace.history, let commits = read.commits else {
      Issue.record("Expected the log")
      return
    }
    #expect(read.refs.branch == "tabs")
    #expect(read.refs.upstream == nil)
    #expect(read.unpushed == nil)
    #expect(read.heads == ["HEAD", "refs/heads/main"])
    #expect(Set(commits.map(\.subject)) == ["one", "two", "three", "tabs work"])
    // Two tips, two lanes.
    #expect(read.graphWidth == 2)
  }

  @Test func aSmallLimitSaysThereIsMore() async throws {
    let parent = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: parent) }
    let (main, _) = try await repository(in: parent)
    let workspace = Workspace(folder: main)

    await workspace.refreshHistory(in: main, limit: 2, withLog: true)
    guard case .repository(let read) = workspace.history else {
      Issue.record("Expected a repository")
      return
    }
    #expect(read.commits?.count == 2)
    #expect(read.hasMore)
  }

  @Test func aFolderOutsideAnyRepositoryHasNoHistory() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let workspace = Workspace(folder: folder)
    await workspace.refreshHistory(in: folder, withLog: true)
    guard case .noRepository = workspace.history else {
      Issue.record("Expected no repository, got \(String(describing: workspace.history))")
      return
    }
  }

  @Test func aCommitsTabReadsItsMessageAndFiles() async throws {
    let parent = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: parent) }
    let (main, _) = try await repository(in: parent)
    let workspace = Workspace(folder: main)
    await workspace.refreshHistory(in: main, withLog: true)
    guard case .repository(let read) = workspace.history, let two = read.commits?[1] else {
      Issue.record("Expected the log")
      return
    }

    let source = CommitTab.Source(hash: two.hash, subject: two.subject, folder: main)
    workspace.openCommit(source)
    workspace.openCommit(source)
    #expect(workspace.tabs.count == 1)
    #expect(workspace.focusedPane == .editor)
    let tab = try #require(workspace.activeTab?.commit)

    await tab.load()
    guard case .loaded(let details, let files) = tab.state else {
      Issue.record("Expected the commit, got \(tab.state)")
      return
    }
    #expect(details.commit.subject == "two")
    #expect(details.body == "The body.")
    #expect(files.map(\.path) == ["a.txt"])
    #expect(files.first?.status == .added)
    #expect(files.first?.lines == [DiffLine(.added, "hello")])
    #expect(tab.fileURL("a.txt") != nil)
    #expect(tab.title == "\(two.shortHash) two")

    workspace.requestClose(workspace.tabs[0])
    #expect(workspace.tabs.isEmpty)
  }
}

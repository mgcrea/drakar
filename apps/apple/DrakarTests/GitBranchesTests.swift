import DrakarKit
import Foundation
import Testing

@testable import Drakar

@MainActor
@Suite("The Branches pane's worktrees and branches")
struct GitBranchesTests {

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
      .appending(path: "drakar-branches-\(UUID())", directoryHint: .isDirectory)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  @Test func readsEveryWorktreeAndTheBranchesNoneHasCheckedOut() async throws {
    let parent = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: parent) }
    let main = parent.appending(path: "repo", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
    try await git(["init", "--initial-branch=main"], in: main)
    try Data(".claude/\n".utf8).write(to: main.appending(path: ".gitignore"))
    try await git(["add", ".gitignore"], in: main)
    try await git(["commit", "-m", "one"], in: main)
    // A worktree inside the repository, as Claude Code makes them, ahead of main by one.
    try await git(["worktree", "add", "-b", "tabs", ".claude/worktrees/tabs"], in: main)
    let tabs = main.appending(path: ".claude/worktrees/tabs", directoryHint: .isDirectory)
    try await git(["commit", "--allow-empty", "-m", "tabs"], in: tabs)
    try Data("x".utf8).write(to: tabs.appending(path: "new.txt"))
    // A sibling worktree with nothing of its own: merged.
    try await git(["worktree", "add", "-b", "done", "../repo-done"], in: main)
    // A branch nobody has checked out, ahead of main, and one merged.
    try await git(["branch", "idea", "tabs"], in: main)
    try await git(["branch", "stale"], in: main)
    try await git(["commit", "--allow-empty", "-m", "two"], in: main)

    guard case .repository(let read) = await GitBranches.read(in: main, withChanges: true) else {
      Issue.record("Expected a repository")
      return
    }
    #expect(read.base == "main")
    #expect(read.worktrees.first?.name == "repo")
    #expect(Set(read.worktrees.map(\.name)) == ["repo", "tabs", "repo-done"])
    #expect(read.worktrees.map(\.isMain) == [true, false, false])
    let byName = Dictionary(uniqueKeysWithValues: read.worktrees.map { ($0.name, $0) })
    #expect(byName["tabs"]?.vsBase == Divergence(ahead: 1, behind: 1))
    #expect(byName["tabs"]?.changes == 1)
    #expect(byName["repo"]?.vsBase == nil)
    #expect(byName["repo"]?.changes == 0)
    #expect(byName["repo-done"].map(read.isMerged) == true)
    #expect(byName["tabs"].map(read.isMerged) == false)
    #expect(byName["repo"].map(read.isMerged) == false)
    #expect(read.branches.map(\.ref.name) == ["idea"])
    #expect(read.ongoing == 3)
  }

  @Test func aMergedWorktreeGoesWithItsBranch() async throws {
    let main = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: main) }
    try await git(["init", "--initial-branch=main"], in: main)
    try await git(["commit", "--allow-empty", "-m", "one"], in: main)
    try await git(["worktree", "add", "-b", "done", ".claude/worktrees/done"], in: main)

    guard case .repository(let read) = await GitBranches.read(in: main, withChanges: true),
      let done = read.worktrees.last
    else {
      Issue.record("Expected a repository with a worktree")
      return
    }
    #expect(await read.remove(done, deletingBranch: true) == nil)
    guard case .repository(let after) = await GitBranches.read(in: main, withChanges: false) else {
      Issue.record("Expected a repository")
      return
    }
    #expect(after.worktrees.count == 1)
    #expect(!FileManager.default.fileExists(atPath: done.worktree.path))
    #expect(after.branches.isEmpty)
  }

  @Test func aWorktreeWithChangesIsRefusedByGit() async throws {
    let main = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: main) }
    try await git(["init", "--initial-branch=main"], in: main)
    try await git(["commit", "--allow-empty", "-m", "one"], in: main)
    try await git(["worktree", "add", "-b", "busy", ".claude/worktrees/busy"], in: main)
    let busy = main.appending(path: ".claude/worktrees/busy", directoryHint: .isDirectory)
    try Data("x".utf8).write(to: busy.appending(path: "new.txt"))

    guard case .repository(let read) = await GitBranches.read(in: main, withChanges: true),
      let worktree = read.worktrees.last
    else {
      Issue.record("Expected a repository with a worktree")
      return
    }
    #expect(await read.remove(worktree, deletingBranch: false) != nil)
    #expect(FileManager.default.fileExists(atPath: busy.path(percentEncoded: false)))
  }

  @Test func aWorktreeHoldingAnotherOrAWindowOrSessionsIsKept() {
    let worktree = { (path: String, isMain: Bool, changes: Int?) in
      GitBranches.Worktree(
        worktree: GitWorktree(path: path, branch: "b"), isMain: isMain, changes: changes)
    }
    let main = worktree("/r", true, 0)
    let outer = worktree("/r/.claude/worktrees/outer", false, 0)
    let inner = worktree("/r/.claude/worktrees/outer/.claude/worktrees/inner", false, 0)
    let sibling = worktree("/r-sibling", false, 2)
    let branches = GitBranches(
      base: "main", mainCheckout: URL(filePath: "/r"), worktrees: [main, outer, inner, sibling],
      branches: [])
    let blocker = { (w: GitBranches.Worktree, windows: [String], sessions: Int) in
      branches.blocker(removing: w, windowFolders: windows, sessions: sessions)
    }
    #expect(blocker(main, [], 0) != nil)
    #expect(blocker(outer, [], 0) == String(localized: "Another worktree is inside it"))
    #expect(blocker(inner, [], 0) == nil)
    #expect(blocker(inner, ["/r/.claude/worktrees/outer/.claude/worktrees/inner/apps"], 0) != nil)
    #expect(blocker(inner, ["/r"], 0) == nil)
    #expect(blocker(inner, [], 1) != nil)
    #expect(blocker(sibling, [], 0) == String(localized: "It has uncommitted changes"))
  }

  @Test func aFolderOutsideGitIsNoRepository() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    guard case .noRepository = await GitBranches.read(in: folder, withChanges: false) else {
      Issue.record("Expected no repository")
      return
    }
  }

  @Test func theChangesPaneDropsTheOldFoldersStatusWhenItMoves() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let workspace = Workspace(folder: folder)
    let other = folder.appending(path: "other", directoryHint: .isDirectory)
    let repo = GitStatus(root: folder, output: Data("# branch.head main\0".utf8))

    await workspace.refreshGitStatus { _ in .repository(repo) }
    // The next folder's read fails: the last folder's status is not kept for it.
    await workspace.refreshGitStatus(in: other) { _ in .unavailable }
    guard case .unavailable = workspace.gitStatus else {
      Issue.record("Expected the old folder's status dropped")
      return
    }
  }

  @Test func theChangesPaneShowsThePickedWorktreeThenTheShownSession() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let project = Project(folder: folder)
    #expect(project.changesFolder == folder)
    let worktree = folder.appending(path: ".claude/worktrees/x", directoryHint: .isDirectory)
    project.newSession(folder: worktree)
    #expect(project.changesFolder == worktree)
    let picked = folder.appending(path: "../elsewhere", directoryHint: .isDirectory)
    project.workspace.changesPin = picked
    #expect(project.changesFolder == picked)
  }
}

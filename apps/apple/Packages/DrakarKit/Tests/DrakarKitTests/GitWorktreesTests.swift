import Foundation
import Testing

@testable import DrakarKit

@Suite("Worktrees and branches read from git")
struct GitWorktreesTests {

  @Test func theMainCheckoutComesFirstThenEveryLinkedWorktree() {
    let text = """
      worktree /w/drakar
      HEAD 3310ea613a50bda0005aa9a2bd88f5808905ed55
      branch refs/heads/main

      worktree /w/drakar/.claude/worktrees/tabs
      HEAD 1111111111111111111111111111111111111111
      branch refs/heads/feature/tabs
      locked

      worktree /w/drakar-review
      HEAD 2222222222222222222222222222222222222222
      detached
      prunable gitdir file points to non-existent location

      """
    let worktrees = GitWorktree.parse(porcelain: text)
    #expect(
      worktrees.map(\.path) == [
        "/w/drakar", "/w/drakar/.claude/worktrees/tabs", "/w/drakar-review",
      ])
    #expect(worktrees.map(\.branch) == ["main", "feature/tabs", nil])
    #expect(worktrees[1].isLocked)
    #expect(worktrees[2].isPrunable)
    #expect(worktrees[2].title == "2222222")
  }

  @Test func aFolderBelongsToTheDeepestWorktreeHoldingIt() {
    let worktrees = [
      GitWorktree(path: "/w/drakar"), GitWorktree(path: "/w/drakar/.claude/worktrees/tabs"),
      GitWorktree(path: "/w/drakar-review"),
    ]
    #expect(
      GitWorktree.owner(of: "/w/drakar/.claude/worktrees/tabs/apps", among: worktrees)?.path
        == "/w/drakar/.claude/worktrees/tabs")
    #expect(GitWorktree.owner(of: "/w/drakar/apps", among: worktrees)?.path == "/w/drakar")
    #expect(GitWorktree.owner(of: "/w/drakar-review", among: worktrees)?.path == "/w/drakar-review")
    #expect(GitWorktree.owner(of: "/w/other", among: worktrees) == nil)
  }

  @Test func branchesReadTheirUpstreamAndDate() {
    let text = [
      "refs/heads/main\0aaa\01795868222\0refs/remotes/origin/main\0ahead 9",
      "refs/heads/tabs\0bbb\01795860000\0refs/remotes/origin/tabs\0ahead 2, behind 3",
      "refs/heads/old\0ccc\01795000000\0refs/remotes/origin/old\0gone",
      "refs/heads/local\0ddd\01795000000\0\0",
      "refs/heads/even\0eee\01795000000\0refs/remotes/origin/even\0",
    ].joined(separator: "\n")
    let branches = GitBranchRef.parse(forEachRef: text)
    #expect(branches.map(\.name) == ["main", "tabs", "old", "local", "even"])
    #expect(branches[0].upstream == Divergence(ahead: 9, behind: 0))
    #expect(branches[1].upstream == Divergence(ahead: 2, behind: 3))
    #expect(branches[2].upstream == nil && branches[2].upstreamGone)
    #expect(branches[3].upstream == nil && !branches[3].upstreamGone)
    #expect(branches[4].upstream == Divergence(ahead: 0, behind: 0))
    #expect(branches[0].committed == Date(timeIntervalSince1970: 1_795_868_222))
  }

  @Test func theBaseIsMainThenMasterThenTheMainCheckoutsBranch() {
    let named = { (names: [String]) in names.map { GitBranchRef(name: $0, commit: "") } }
    #expect(
      GitBranchRef.base(among: named(["tabs", "main", "master"]), mainCheckout: "tabs") == "main")
    #expect(GitBranchRef.base(among: named(["tabs", "master"]), mainCheckout: "tabs") == "master")
    #expect(GitBranchRef.base(among: named(["tabs", "trunk"]), mainCheckout: "trunk") == "trunk")
    #expect(GitBranchRef.base(among: named(["tabs"]), mainCheckout: nil) == nil)
  }

  @Test func aheadBehindIsReadPerBranch() {
    let text = "refs/heads/main\00 0\nrefs/heads/tabs\04 1\nrefs/heads/broken\0x\n"
    #expect(
      GitBranchRef.parse(aheadBehind: text) == [
        "main": Divergence(ahead: 0, behind: 0), "tabs": Divergence(ahead: 4, behind: 1),
      ])
  }
}

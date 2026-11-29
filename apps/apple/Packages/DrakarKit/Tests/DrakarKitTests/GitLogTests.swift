import Foundation
import Testing

@testable import DrakarKit

@Suite("Commits, their graph and their patches read from git")
struct GitLogTests {

  // MARK: - Log

  @Test func aLogLineGivesTheCommitItsParentsAuthorDateRefsAndSubject() {
    let text =
      "aaa1111\0bbb2222 ccc3333\0Ada\0ada@example.com\01700000000\0"
      + "HEAD -> refs/heads/main, refs/remotes/origin/main, refs/remotes/origin/HEAD, "
      + "tag: refs/tags/v1.0\0Merge branch 'x'\n"
      + "bbb2222\0\0Bob\0bob@example.com\01600000000\0\0Root\n"
    let commits = GitCommit.parse(log: text)
    #expect(commits.count == 2)
    #expect(commits[0].parents == ["bbb2222", "ccc3333"])
    #expect(commits[0].isMerge)
    #expect(commits[0].author == "Ada")
    #expect(commits[0].date == Date(timeIntervalSince1970: 1_700_000_000))
    #expect(
      commits[0].refs == [
        GitRefLabel(name: "main", kind: .branch, isHead: true),
        GitRefLabel(name: "origin/main", kind: .remote),
        GitRefLabel(name: "v1.0", kind: .tag),
      ])
    #expect(commits[0].subject == "Merge branch 'x'")
    #expect(commits[1].parents.isEmpty)
    #expect(commits[1].refs.isEmpty)
  }

  @Test func aDetachedHeadIsALabelOfItsOwnAndComesFirst() {
    let refs = GitRefLabel.parse(decorations: "refs/heads/feature, HEAD")
    #expect(
      refs == [
        GitRefLabel(name: "HEAD", kind: .head, isHead: true),
        GitRefLabel(name: "feature", kind: .branch),
      ])
  }

  @Test func aStashIsNoLabel() {
    #expect(GitRefLabel.parse(decorations: "refs/stash").isEmpty)
  }

  @Test func aCommitsDetailsKeepItsBodyApartFromItsSubject() {
    let text =
      "aaa1111\0bbb2222\0Ada\0ada@example.com\01700000000\0refs/heads/x\0Bob\01700000100\0"
      + "Fix the thing\n\nIt was broken.\nNow it isn't.\n"
    let details = GitCommitDetails.parse(show: text)
    #expect(details?.commit.subject == "Fix the thing")
    #expect(details?.body == "It was broken.\nNow it isn't.")
    #expect(details?.commit.refs == [GitRefLabel(name: "x", kind: .branch)])
    #expect(details?.committer == "Bob")
    #expect(details?.committed == Date(timeIntervalSince1970: 1_700_000_100))
    #expect(GitCommitDetails.parse(show: "aaa\0Fix")?.body == nil)
  }

  // MARK: - Graph

  private func commit(_ hash: String, _ parents: String...) -> GitCommit {
    GitCommit(hash: hash, parents: parents)
  }

  @Test func aStraightHistoryIsOneLane() {
    let rows = GitGraph.layout([commit("c", "b"), commit("b", "a"), commit("a")])
    #expect(rows.map(\.column) == [0, 0, 0])
    #expect(Set(rows.map(\.color)) == [0])
    #expect(rows.map(\.width) == [1, 1, 1])
    // The tip has no line above it, the root none below.
    #expect(rows[0].segments == [.init(from: (0, .middle), to: (0, .bottom), color: 0)])
    #expect(rows[2].segments == [.init(from: (0, .top), to: (0, .middle), color: 0)])
  }

  @Test func aMergeOpensALaneForItsSecondParentThatJoinsAtTheFork() {
    // m merges f into b; f and b both come from a.
    let rows = GitGraph.layout([
      commit("m", "b", "f"), commit("f", "a"), commit("b", "a"), commit("a"),
    ])
    #expect(rows.map(\.column) == [0, 1, 0, 0])
    #expect(rows[0].segments.contains(.init(from: (0, .middle), to: (1, .bottom), color: 1)))
    #expect(rows[1].color == 1)
    // Lane 0 runs past f.
    #expect(rows[1].segments.contains(.init(from: (0, .top), to: (0, .bottom), color: 0)))
    // At a, both lanes meet.
    #expect(rows[3].segments.contains(.init(from: (1, .top), to: (0, .middle), color: 1)))
    #expect(rows[3].segments.contains(.init(from: (0, .top), to: (0, .middle), color: 0)))
    #expect(rows[3].width == 2)
  }

  @Test func twoTipsTakeTwoLanesAndMeetAtTheirCommonParent() {
    let rows = GitGraph.layout([commit("x", "a"), commit("y", "a"), commit("a")])
    #expect(rows.map(\.column) == [0, 1, 0])
    #expect(rows[0].color != rows[1].color)
    #expect(rows[2].segments.count == 2)
  }

  @Test func aFreedColumnIsTakenByTheNextLaneWithoutMovingTheOthers() {
    // Three tips; the middle one ends first, and the next tip takes its column.
    let rows = GitGraph.layout([
      commit("p", "a"), commit("q", "q0"), commit("r", "a"), commit("q0"), commit("s", "a"),
      commit("a"),
    ])
    #expect(rows.map(\.column) == [0, 1, 2, 1, 1, 0])
  }

  @Test func aParentOutsideTheListKeepsItsLaneOpenToTheBottom() {
    let rows = GitGraph.layout([commit("b", "a")])
    #expect(rows[0].segments == [.init(from: (0, .middle), to: (0, .bottom), color: 0)])
  }

  // MARK: - Patch

  @Test func aPatchIsSplitPerFileWithItsStatusCountsAndHunks() {
    let text = """
      diff --git a/Sources/App.swift b/Sources/App.swift
      index 1111111..2222222 100644
      --- a/Sources/App.swift
      +++ b/Sources/App.swift
      @@ -1,3 +1,3 @@
       import SwiftUI
      -let a = 1
      +let a = 2
       let b = 3
      @@ -20,2 +20,3 @@
       x
      +y
       z
      diff --git a/new file.txt b/new file.txt
      new file mode 100644
      index 0000000..3333333
      --- /dev/null
      +++ b/new file.txt
      @@ -0,0 +1 @@
      +hello
      diff --git a/gone.txt b/gone.txt
      deleted file mode 100644
      index 4444444..0000000
      --- a/gone.txt
      +++ /dev/null
      @@ -1 +0,0 @@
      -bye
      \\ No newline at end of file
      diff --git a/old.txt b/renamed.txt
      similarity index 90%
      rename from old.txt
      rename to renamed.txt
      diff --git a/icon.png b/icon.png
      index 5555555..6666666 100644
      Binary files a/icon.png and b/icon.png differ

      """
    let files = CommitPatch.parse(text)
    #expect(
      files.map(\.path) == [
        "Sources/App.swift", "new file.txt", "gone.txt", "renamed.txt", "icon.png",
      ])
    #expect(files[0].status == .modified)
    #expect(files[0].added == 2)
    #expect(files[0].removed == 1)
    #expect(files[0].lines.contains(DiffLine(.gap(16), "")))
    #expect(files[0].lines.first == DiffLine(.context, "import SwiftUI"))
    #expect(files[1].status == .added)
    #expect(files[1].lines == [DiffLine(.added, "hello")])
    #expect(files[2].status == .deleted)
    #expect(files[2].lines == [DiffLine(.removed, "bye")])
    #expect(files[3].status == .renamed)
    #expect(files[3].oldPath == "old.txt")
    #expect(files[3].lines.isEmpty)
    #expect(files[4].isBinary)
  }

  @Test func aLongFileKeepsItsFirstLinesAndCountsTheRest() {
    let body = (1...10).map { "+line \($0)" }.joined(separator: "\n")
    let text = """
      diff --git a/big.txt b/big.txt
      new file mode 100644
      --- /dev/null
      +++ b/big.txt
      @@ -0,0 +1,10 @@
      \(body)
      """
    let file = CommitPatch.parse(text, maxLines: 4)[0]
    #expect(file.lines.count == 4)
    #expect(file.omittedLines == 6)
    #expect(file.added == 10)
  }
}

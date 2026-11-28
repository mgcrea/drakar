import Foundation
import Testing

@testable import DrakarKit

@Suite("The files a conversation edited, and the work a review is scoped to")
struct SessionFootprintTests {
  private func edit(
    _ id: String, _ path: String, _ edits: [FileEdit], parent: String? = nil, failed: Bool = false
  ) -> AgentEvent {
    .itemCompleted(
      .init(
        id: id, parent: parent,
        kind: .tool(
          Transcript.ToolCall(
            id: id, name: "Edit", input: .object([:]), kind: .fileChange(path: path, edits: edits),
            result: Transcript.ToolResult(content: failed ? "denied" : "ok", isError: failed)))))
  }

  private func transcript(_ events: [AgentEvent]) -> Transcript {
    var transcript = Transcript()
    transcript.addPrompt("Go", context: nil, attachments: [], running: false)
    for event in events { transcript.apply(event) }
    return transcript
  }

  private let replace = FileEdit.Change.replace(old: "a", new: "b")

  @Test func readsEditedFilesInOrderAcrossPartsAndSubagents() {
    let earlier = transcript([
      edit("1", "/repo/A.swift", [.init(path: "/repo/A.swift", change: replace)])
    ])
    let now = transcript([
      edit("2", "B.swift", [.init(path: "B.swift", change: replace)], parent: "agent-1"),
      edit("3", "/repo/C.swift", [.init(path: "/repo/C.swift", change: replace)], failed: true),
      edit(
        "4", "/repo/A.swift",
        [
          .init(path: "/repo/A.swift", change: replace),
          .init(path: "/repo/D.swift", change: .move(to: "/repo/E.swift", patch: "")),
        ]),
      edit("5", "/repo/F.swift", []),
    ])
    let footprint = SessionFootprint(transcripts: [earlier, now], folder: "/repo/")
    #expect(
      footprint.paths == [
        "/repo/A.swift", "/repo/B.swift", "/repo/D.swift", "/repo/E.swift", "/repo/F.swift",
      ])
    #expect(footprint.edits["/repo/A.swift"]?.count == 2)
    #expect(footprint.edits["/repo/E.swift"] == [])
    #expect(footprint.restricted(to: ["/repo/B.swift"]).paths == ["/repo/B.swift"])
    #expect(SessionFootprint.display("/repo/Sub/A.swift", in: "/repo") == "Sub/A.swift")
    #expect(SessionFootprint.display("/elsewhere/A.swift", in: "/repo") == "/elsewhere/A.swift")
  }

  private func footprint(_ paths: [String]) -> SessionFootprint {
    SessionFootprint(
      transcripts: [
        transcript(
          paths.enumerated().map { index, path in
            edit("\(index)", path, [.init(path: path, change: replace)])
          })
      ], folder: "/repo")
  }

  @Test func scopeKeepsTheConversationsUncommittedFilesAndNamesTheOthers() throws {
    let scope = try #require(
      WorkScope.resolve(
        footprint: footprint(["/repo/A.swift", "/repo/B.swift"]),
        others: ["/repo/B.swift", "/repo/C.swift", "/repo/Clean.swift"],
        changed: ["/repo/A.swift", "/repo/C.swift"], folder: "/repo", required: false))
    #expect(scope.files.map(\.path) == ["A.swift"])
    #expect(scope.others == ["C.swift"])
  }

  @Test func committedWorkIsNoGuessButStaysWhenAskedFor() throws {
    let own = footprint(["/repo/A.swift"])
    #expect(
      WorkScope.resolve(
        footprint: own, others: [], changed: ["/repo/Z.swift"], folder: "/repo", required: false)
        == nil)
    let asked = try #require(
      WorkScope.resolve(
        footprint: own, others: [], changed: ["/repo/Z.swift"], folder: "/repo", required: true))
    #expect(asked.files.map(\.path) == ["A.swift"])
  }

  @Test func noEditsSeenTakesTheWholeTreeOnlyWhenSomethingIsUnclaimed() throws {
    let none = SessionFootprint()
    #expect(
      WorkScope.resolve(
        footprint: none, others: ["/repo/C.swift"], changed: ["/repo/C.swift"], folder: "/repo",
        required: false) == nil)
    let whole = try #require(
      WorkScope.resolve(
        footprint: none, others: ["/repo/C.swift"], changed: ["/repo/C.swift", "/repo/D.swift"],
        folder: "/repo", required: false))
    #expect(whole.isWholeTree)
    #expect(whole.others == ["C.swift"])
    #expect(
      WorkScope.resolve(
        footprint: none, others: [], changed: nil, folder: "/repo", required: false) == nil)
    #expect(
      WorkScope.resolve(footprint: none, others: [], changed: nil, folder: "/repo", required: true)
        == .wholeTree)
  }
}

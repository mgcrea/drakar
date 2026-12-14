import Foundation
import Testing

@testable import DrakarKit

@Suite("Find in the transcript")
struct TranscriptSearchTests {
  @Test func searchesARenderedFileAsOneRow() {
    let source = TranscriptSearch.document(
      "# Drakar\n\nRuns agents.\n\n```\nagents here\n```\n\n![agents](a.png)", rowID: "rendered")
    guard case .success(let matches) = TranscriptSearch.search(TextFind("agents"), in: [source])
    else {
      Issue.record("no search")
      return
    }
    // The prose and the code block; an image's alt text draws no marks, so it is not counted.
    #expect(matches.map(\.target.key) == ["md.0", "md.1"])
    #expect(matches.allSatisfy { $0.rowID == "rendered" })
    #expect(matches[0].position < matches[1].position)
  }

  @Test func stopsAtTheLimitInsideOneRow() {
    // One row, five fields, each with a match: a rendered file is searched this way.
    let source = TranscriptSearch.document(
      "a\n\n```\na\n```\n\na\n\n```\na\n```\n\na", rowID: "rendered")
    var cache = TranscriptSearch.FieldCache()
    guard
      case .success(let matches) = TranscriptSearch.search(
        TextFind("a"), in: [source], cache: &cache, limit: 2)
    else {
      Issue.record("no search")
      return
    }
    #expect(matches.map(\.target.key) == ["md.0", "md.1"])

    // Cancelled part way through the row, the rest of its fields are not read.
    var asked = 0
    guard
      case .success(let cut) = TranscriptSearch.search(
        TextFind("a"), in: [source], cache: &cache,
        isCancelled: {
          asked += 1
          return asked > 2
        })
    else {
      Issue.record("no search")
      return
    }
    #expect(cut.count < 5)
  }

  private func entry(
    _ id: String, _ kind: Transcript.Kind, parent: String? = nil
  ) -> Transcript.Entry {
    Transcript.Entry(id: id, kind: kind, parentToolUseID: parent)
  }

  private func call(
    _ id: String, _ name: String, kind: ToolKind = .other, input: JSONValue = .object([:]),
    output: String? = nil
  ) -> Transcript.Entry {
    entry(
      id,
      .tool(
        Transcript.ToolCall(
          id: id, name: name, input: input, kind: kind,
          result: output.map { Transcript.ToolResult(content: $0, isError: false) })))
  }

  private func search(_ query: String, _ entries: [Transcript.Entry]) -> [TranscriptSearch.Match] {
    guard
      case .success(let matches) = TranscriptSearch.search(
        TextFind(query), in: [TranscriptSearch.Source(entries: entries)])
    else { return [] }
    return matches
  }

  @Test func searchesRepliesAsShownWithoutMarkup() {
    let fields = TranscriptSearch.fields(of: entry("r", .text("Some **bold** and `code`")))
    #expect(fields == [TranscriptSearch.Field("md.0", "Some bold and code")])
    #expect(search("bold and code", [entry("r", .text("Some **bold** and `code`"))]).count == 1)
  }

  @Test func aReplyIsSplitAsItIsLaidOut() {
    let markdown = "# Title\n\n- one\n- two\n\n```\nlet x = 1\n```\n\nAfter"
    let fields = TranscriptSearch.fields(of: entry("r", .text(markdown)))
    #expect(fields.map(\.key) == ["md.0", "md.1", "md.2"])
    #expect(fields[0].text == "Title\n• one\n• two")
    #expect(fields[1].text == "let x = 1")
    #expect(fields[2].text == "After")
  }

  @Test func countsEachMatchInEachFieldInOrder() {
    let matches = search(
      "ab", [entry("p", .prompt("ab ab")), entry("t", .thinking("xab")), entry("r", .text("no"))])
    #expect(
      matches.map(\.target) == [
        .init(entryID: "p", key: "prompt", ordinal: 0),
        .init(entryID: "p", key: "prompt", ordinal: 1),
        .init(entryID: "t", key: "thinking", ordinal: 0),
      ])
    #expect(matches[2].thinkingID == "t")
    #expect(matches[0].thinkingID == nil)
  }

  @Test func onlyWhatACardDrawsIsSearched() {
    let todo = call("t", "TodoWrite", kind: .todos, input: .object(["todos": .string("status")]))
    #expect(TranscriptSearch.fields(of: todo).isEmpty)
    let edit = call("e", "Edit", kind: .fileChange(path: "/a.swift", edits: []))
    #expect(TranscriptSearch.fields(of: edit).isEmpty)
    let read = call("r", "Read", kind: .read(path: "/a.swift"), output: "text")
    #expect(TranscriptSearch.fields(of: read).map(\.key) == ["input", "output"])
  }

  @Test func aPlansCardIsSearchedAsItsMarkdown() {
    let plan = call(
      "p", "ExitPlanMode", kind: .planApproval, input: .object(["plan": .string("# Step **one**")]))
    #expect(TranscriptSearch.fields(of: plan) == [TranscriptSearch.Field("md.0", "Step one")])
  }

  @Test func tablesKeepTheirIndexButAreNotSearched() {
    let fields = TranscriptSearch.fields(
      of: entry("r", .text("Intro\n\n| a |\n|---|\n| b |\n\nEnd")))
    #expect(fields.map(\.key) == ["md.0", "md.2"])
  }

  @Test func theCacheKeepsFieldsUntilTheEntryChanges() {
    var cache = TranscriptSearch.FieldCache()
    let first = [TranscriptSearch.Source(entries: [entry("r", .text("one"))])]
    _ = TranscriptSearch.search(TextFind("one"), in: first, cache: &cache)
    let changed = [TranscriptSearch.Source(entries: [entry("r", .text("one two"))])]
    guard
      case .success(let matches) = TranscriptSearch.search(
        TextFind("two"), in: changed, cache: &cache)
    else {
      Issue.record("no matches")
      return
    }
    #expect(matches.count == 1)
  }

  @Test func searchesAClosedCardsContentsAndOpensIt() {
    let shell = call(
      "c", "Bash", kind: .shell(command: "ls -la"), output: "needle.txt\nother")
    let matches = search("needle", [shell])
    #expect(matches.map(\.target.key) == ["output"])
    #expect(matches.first?.opens == ["c"])
    #expect(matches.first?.rowID == "c")
  }

  @Test func aShellCardsInputIsItsCommand() {
    let fields = TranscriptSearch.fields(of: call("c", "Bash", kind: .shell(command: "make test")))
    #expect(fields.map(\.key) == ["input"])
    #expect(fields.first?.text == "make test")
  }

  @Test func aSubagentsEntryOpensTheCardHoldingIt() {
    let card = call("task", "Agent", kind: .subagent(description: "Look around"))
    let inner = entry("inner", .text("found the needle"), parent: "task")
    let matches = search("needle", [card, inner])
    #expect(matches.first?.rowID == "task")
    #expect(matches.first?.opens == ["task"])
    #expect(matches.first?.position == 0)
  }

  @Test func earlierPartsUseTheirRowPrefix() {
    let sources = [
      TranscriptSearch.Source(entries: [entry("p", .prompt("needle"))], rowPrefix: "earlier:x:"),
      TranscriptSearch.Source(entries: [entry("q", .prompt("needle"))]),
    ]
    guard case .success(let matches) = TranscriptSearch.search(TextFind("needle"), in: sources)
    else {
      Issue.record("no matches")
      return
    }
    #expect(matches.map(\.rowID) == ["earlier:x:p", "q"])
  }

  @Test func theCacheNoteIsNotSearched() {
    #expect(search("cache", [entry(Transcript.coldCacheNoteID, .notice("cache expired"))]).isEmpty)
  }

  @Test func positionIsWhereInTheRow() {
    let text = String(repeating: "x", count: 90) + "needle"
    let match = search("needle", [entry("p", .prompt(text))]).first
    #expect(match.map { abs($0.position - 0.9375) < 0.001 } == true)
  }

  @Test func theCurrentMatchStaysPutAsOutputArrives() {
    let before = search("ab", [entry("p", .prompt("ab")), entry("r", .text("ab"))])
    let after = search(
      "ab", [entry("p", .prompt("ab")), entry("r", .text("ab")), entry("s", .text("ab ab"))])
    let index = TranscriptSearch.index(
      of: before[1].target, in: after, visibleRows: [], rowOrder: [])
    #expect(index == 1)
  }

  @Test func aNewSearchStartsFromTheTopOfTheView() {
    let matches = search(
      "ab", [entry("p", .prompt("ab")), entry("q", .prompt("x")), entry("r", .text("ab"))])
    #expect(
      TranscriptSearch.index(of: nil, in: matches, visibleRows: ["q"], rowOrder: ["p", "q", "r"])
        == 1)
    #expect(
      TranscriptSearch.index(of: nil, in: matches, visibleRows: [], rowOrder: ["p", "q", "r"]) == 0)
    // A divider or a label at the top is no row: the first row under it counts.
    #expect(
      TranscriptSearch.index(
        of: nil, in: matches, visibleRows: ["earlier:x:start", "r"], rowOrder: ["p", "q", "r"])
        == 1)
  }

  @Test func aBadPatternFails() {
    let result = TranscriptSearch.search(
      TextFind("[", options: .init(regex: true)),
      in: [TranscriptSearch.Source(entries: [entry("p", .prompt("["))])])
    guard case .failure = result else {
      Issue.record("expected a failure")
      return
    }
  }
}

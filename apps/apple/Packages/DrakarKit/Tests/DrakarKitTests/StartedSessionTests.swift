import Foundation
import Testing

@testable import DrakarKit

/// The sessions a session started through Drakar's MCP server, read back from its own
/// `drakar_start_session` calls (docs/superpowers/specs/2026-11-30-started-sessions-in-agent-map-design.md).
@Suite("Started sessions")
struct StartedSessionTests {

  /// What Claude Code keeps as the result: the structured content alone, serialized
  /// (a real transcript, 2026-11-29).
  private static let claudeResult =
    #"{"session":{"id":"01a2282f-a73a-7343-af9b-34b3cb90e4af","folder":"/Users/me/plumeau","#
    + #""state":"working","heldBy":null,"lastActivity":null,"title":"Implement task 3","#
    + #""waitingFor":null,"where":"window","agent":"grok","readOnly":false,"runner":null,"#
    + #""model":"grok-4.7"}}"#

  private func call(
    _ id: String = "call-1", server: String = "local-drakar",
    tool: String = StartedSession.toolName, input: JSONValue = .object([:]),
    result: Transcript.ToolResult? = nil
  ) -> Transcript.ToolCall {
    Transcript.ToolCall(
      id: id, name: "mcp__\(server)__\(tool)", input: input,
      kind: .mcp(server: server, tool: tool), result: result)
  }

  private func result(_ content: String, isError: Bool = false) -> Transcript.ToolResult {
    Transcript.ToolResult(content: content, isError: isError)
  }

  @Test func teamCallsThroughAgentEnvelopes() {
    let args: JSONValue = .object(["member": .string("tab"), "after": .number(0)])
    let wrapped: JSONValue = .object(["name": .string("drakar_team"), "arguments": args])
    let inputs: [JSONValue] = [
      .object([
        "ServerName": .string("local-drakar"), "ToolName": .string("bastion_call_write_tool"),
        "Arguments": wrapped,
      ]),
      .object([
        "tool_name": .string("local-drakar__bastion_call_write_tool"), "tool_input": wrapped,
      ]),
    ]
    for input in inputs {
      var transcript = Transcript()
      let tool = call("c1", tool: "bastion_call_write_tool", input: input)
      transcript.apply(.itemStarted(.init(id: "c1", parent: nil, kind: .tool(tool))))
      #expect(StartedSession.pendingTeamCalls(in: transcript, arguments: args) == ["c1"])
      #expect(StartedSession.pendingTeamCalls(in: transcript, arguments: .object([:])).isEmpty)
    }
  }

  @Test func reviewMatchesItsModelsAndLinksEachSuccessfulSeat() {
    var transcript = Transcript()
    let args: JSONValue = .object([
      "lead": .string("tab"), "prompt": .string("Check"),
      "models": .array([.string(" claude/opus "), .string("agy/default")]),
    ])
    let tool = call("c1", tool: "drakar_review", input: args)
    transcript.apply(.itemStarted(.init(id: "c1", parent: nil, kind: .tool(tool))))
    #expect(
      StartedSession.pendingReviews(
        in: transcript, lead: "tab", prompt: "Check", models: ["claude/opus", "agy/default"]) == [
          "c1"
        ])
    #expect(
      StartedSession.pendingReviews(
        in: transcript, lead: "tab", prompt: "Check", models: ["claude/opus"]
      ).isEmpty)
    let answer =
      #"{"panel":"p","workers":[{"requested":"claude/opus","session":"a"},{"requested":"agy/default","session":"b"}]}"#
    transcript.apply(.toolResult(callID: "c1", result(answer)))
    #expect(transcript.startedSessions.map(\.sessionID) == ["a", "b"])
    #expect(Set(transcript.startedSessions.map(\.callID)).count == 2)
    #expect(
      StartedSession.pendingReviews(
        in: transcript, lead: "tab", prompt: "Check", models: ["claude/opus", "agy/default"]
      ).isEmpty)
  }

  @Test(arguments: [JSONValue.number(2), .string("2")])
  func aReviewAskedByNumberMatchesThatNumberAlone(_ reviewers: JSONValue) {
    var transcript = Transcript()
    let args: JSONValue = .object([
      "lead": .string("tab"), "prompt": .string("Check"), "reviewers": reviewers,
    ])
    let tool = call("c1", tool: "drakar_review", input: args)
    transcript.apply(.itemStarted(.init(id: "c1", parent: nil, kind: .tool(tool))))
    func pending(_ models: [String], _ count: Int?) -> [String] {
      StartedSession.pendingReviews(
        in: transcript, lead: "tab", prompt: "Check", models: models, count: count)
    }
    #expect(pending([], 2) == ["c1"])
    #expect(pending([], 1).isEmpty)
    #expect(pending(["claude/opus", "agy/default"], nil).isEmpty)
  }

  @Test func delegateThroughGatewayMatchesOnlyItsOwnCallAndLinksTheResult() {
    var transcript = Transcript()
    transcript.addPrompt("Review this")
    let input: JSONValue = .object([
      "name": .string("drakar_delegate"),
      "arguments": .object([
        "lead": .string("tab"), "role": .string("review"), "prompt": .string("Inspect"),
      ]),
    ])
    let tool = call("c1", tool: "bastion_call_write_tool", input: input)
    transcript.apply(.itemStarted(.init(id: "c1", parent: nil, kind: .tool(tool))))
    func matches(_ role: String) -> Bool {
      StartedSession.isDelegating(in: transcript, lead: "tab", role: role, prompt: "Inspect")
    }
    #expect(matches("review"))
    #expect(
      !StartedSession.isDelegating(
        in: transcript, lead: "tab", role: "review", prompt: "Inspect", choice: "codex/default"))
    #expect(!matches("implementation"))
    #expect(!StartedSession.isCalling(in: transcript, prompt: "Inspect"))
    transcript.apply(.toolResult(callID: "c1", result(Self.claudeResult)))
    #expect(!matches("review"))
    #expect(transcript.startedSessions.first?.role == "review")
    #expect(transcript.startedSessions.first?.model == "grok-4.7")
    #expect(transcript.startedSessions.first?.sessionID == "01a2282f-a73a-7343-af9b-34b3cb90e4af")
  }

  @Test func teamCallMustBePendingAndMatchAllArguments() {
    var transcript = Transcript()
    transcript.addPrompt("Check")
    let args: JSONValue = .object(["member": .string("tab"), "text": .string("hello")])
    let tool = call(
      "c1", tool: "bastion_call_write_tool",
      input: .object([
        "name": .string("drakar_team"), "arguments": args,
      ]))
    transcript.apply(.itemStarted(.init(id: "c1", parent: nil, kind: .tool(tool))))
    #expect(StartedSession.pendingTeamCalls(in: transcript, arguments: args) == ["c1"])
    #expect(
      StartedSession.pendingTeamCalls(
        in: transcript, arguments: .object(["member": .string("tab")])
      ).isEmpty)
    transcript.apply(.toolResult(callID: "c1", result("ok")))
    #expect(StartedSession.pendingTeamCalls(in: transcript, arguments: args).isEmpty)
  }

  @Test func readsClaudeCodesStructuredResult() {
    let started = StartedSession.parse(call(result: result(Self.claudeResult)))
    #expect(started?.sessionID == "01a2282f-a73a-7343-af9b-34b3cb90e4af")
    #expect(started?.agent == "grok")
    #expect(started?.role == nil)
    #expect(started?.readOnly == false)
    #expect(started?.title == "Implement task 3")
    #expect(started?.callID == "call-1")
  }

  @Test func readsTheJSONBlockAfterTheLede() {
    let content =
      StartedSession.lede(sessionID: "abc", folder: "/tmp/x") + "\n"
      + #"{"session":{"id":"abc","agent":"codex","readOnly":true,"title":null}}"#
    let started = StartedSession.parse(call(result: result(content)))
    #expect(started?.sessionID == "abc")
    #expect(started?.agent == "codex")
    #expect(started?.readOnly == true)
  }

  @Test func fallsBackToTheLedeAndTheCallsInput() {
    let input: JSONValue = .object([
      "folder": .string("/tmp/x"), "prompt": .string("\n  Review the diff\nthen stop"),
      "agent": .string("agy"), "read_only": .bool(true),
    ])
    let content = StartedSession.lede(sessionID: "sess-9", folder: "/tmp/my folder")
    let started = StartedSession.parse(call(input: input, result: result(content)))
    #expect(started?.sessionID == "sess-9")
    #expect(started?.agent == "agy")
    #expect(started?.readOnly == true)
    #expect(started?.title == "Review the diff")
  }

  @Test func linksNothingForARefusalAnotherToolOrNoResult() {
    #expect(
      StartedSession.parse(call(result: result("Allow writes is off.", isError: true))) == nil)
    #expect(StartedSession.parse(call(tool: "drakar_send_message", result: result("Sent."))) == nil)
    #expect(StartedSession.parse(call()) == nil)
    #expect(StartedSession.parse(call(result: result("Something else"))) == nil)
    var plain = call(result: result(Self.claudeResult))
    plain.kind = .other
    #expect(StartedSession.parse(plain) == nil)
  }

  @Test func countsAnyServerName() {
    for server in ["drakar", "local-drakar", "gateway_drakar"] {
      #expect(StartedSession.parse(call(server: server, result: result(Self.claudeResult))) != nil)
    }
  }

  @Test func theTranscriptKeepsEachStartOnceInOrder() {
    var transcript = Transcript()
    transcript.addPrompt("Hand it off")
    let first = call("c1")
    let second = call("c2")
    transcript.apply(.itemStarted(.init(id: "c1", parent: nil, kind: .tool(first))))
    transcript.apply(.itemStarted(.init(id: "c2", parent: nil, kind: .tool(second))))
    #expect(transcript.status.startedSessions.isEmpty)

    transcript.apply(
      .toolResult(callID: "c2", result(StartedSession.lede(sessionID: "two", folder: "/a"))))
    transcript.apply(.toolResult(callID: "c1", result(Self.claudeResult)))
    #expect(
      transcript.startedSessions.map(\.sessionID) == [
        "two", "01a2282f-a73a-7343-af9b-34b3cb90e4af",
      ])

    // A result landing again (an ACP item completed with it) adds nothing.
    var done = first
    done.result = result(Self.claudeResult)
    transcript.apply(.itemCompleted(.init(id: "c1", parent: nil, kind: .tool(done))))
    #expect(transcript.status.startedSessions.count == 2)
  }

  @Test func anItemCompletedWithItsResultLinks() {
    var transcript = Transcript()
    transcript.addPrompt("Go")
    let done = call("acp-1", result: result(StartedSession.lede(sessionID: "x1", folder: "/a")))
    transcript.apply(.itemCompleted(.init(id: "acp-1", parent: nil, kind: .tool(done))))
    #expect(transcript.startedSessions.map(\.sessionID) == ["x1"])
  }

  @Test func claudeCodesTranscriptLinesLink() throws {
    let use = #"""
      {"type":"assistant","timestamp":"2026-11-29T10:00:00.000Z","message":{"id":"msg_1","role":"assistant","content":[{"type":"tool_use","id":"toolu_1","name":"mcp__local-drakar__drakar_start_session","input":{"folder":"/Users/me/plumeau","prompt":"Implement task 3","agent":"grok"}}]}}
      """#
    let answer = #"""
      {"type":"user","timestamp":"2026-11-29T10:00:05.000Z","message":{"role":"user","content":[{"tool_use_id":"toolu_1","type":"tool_result","content":"{\"session\":{\"id\":\"01a2282f\",\"agent\":\"grok\",\"readOnly\":false,\"title\":\"Implement task 3\"}}"}]}}
      """#
    var feed = ClaudeFeed()
    feed.addPrompt("Hand it off", running: false)
    for line in [use, answer] { feed.applyHistory(try JSONValue.parse(Data(line.utf8))) }
    #expect(feed.startedSessions.map(\.sessionID) == ["01a2282f"])
    #expect(feed.startedSessions.first?.startedAt != nil)
  }

  /// The session calling is the one whose start for this prompt has not been answered yet.
  @Test func aRunningStartForThePromptNamesTheCaller() {
    var transcript = Transcript()
    transcript.addPrompt("Get help")
    let asking = call("c1", input: .object(["prompt": .string("Review the listing")]))
    transcript.apply(.itemStarted(.init(id: "c1", parent: nil, kind: .tool(asking))))
    #expect(StartedSession.isCalling(in: transcript, prompt: "Review the listing"))
    #expect(!StartedSession.isCalling(in: transcript, prompt: "Something else"))

    // Answered, it no longer is.
    transcript.apply(.toolResult(callID: "c1", result(Self.claudeResult)))
    #expect(!StartedSession.isCalling(in: transcript, prompt: "Review the listing"))

    // Another tool with the same input is not a start.
    let other = call(
      "c2", tool: "drakar_send_message", input: .object(["prompt": .string("Review the listing")]))
    transcript.apply(.itemStarted(.init(id: "c2", parent: nil, kind: .tool(other))))
    #expect(!StartedSession.isCalling(in: transcript, prompt: "Review the listing"))
  }

  /// Codex reaches Drakar through Bastion, whose `bastion_call_write_tool` wraps the start:
  /// its item as a Codex parent's thread showed it (2026-12-14), the result its text alone.
  @Test func aCodexStartThroughBastionsWrapperLinks() throws {
    let started =
      #"{"method":"item/started","params":{"item":{"type":"mcpToolCall","id":"m1","server":"local-drakar","tool":"bastion_call_write_tool","status":"inProgress","arguments":{"name":"drakar_start_session","arguments":{"folder":"/Users/me/cupertino","agent":"claude","prompt":"Optimize the tree walk\nin AccessibilityDriver.swift"}}}}}"#
    let completed =
      #"{"method":"item/completed","params":{"item":{"type":"mcpToolCall","id":"m1","server":"local-drakar","tool":"bastion_call_write_tool","status":"completed","arguments":{"name":"drakar_start_session","arguments":{"folder":"/Users/me/cupertino","agent":"claude","prompt":"Optimize the tree walk\nin AccessibilityDriver.swift"}},"result":{"content":[{"type":"text","text":"Started 9b137f87-4d8a-4601-9926-e44d693daa19 in /Users/me/cupertino."}]}}}}"#
    var translator = CodexTranslator()
    var transcript = Transcript()
    transcript.addPrompt("Split the work")
    for event in translator.translate(try JSONValue.parse(Data(started.utf8)), at: nil) {
      transcript.apply(event)
    }
    #expect(
      StartedSession.isCalling(
        in: transcript, prompt: "Optimize the tree walk\nin AccessibilityDriver.swift"))
    #expect(transcript.startedSessions.isEmpty)

    for event in translator.translate(try JSONValue.parse(Data(completed.utf8)), at: nil) {
      transcript.apply(event)
    }
    let child = try #require(transcript.startedSessions.first)
    #expect(child.sessionID == "9b137f87-4d8a-4601-9926-e44d693daa19")
    #expect(child.agent == "claude")
    #expect(child.title == "Optimize the tree walk")
    #expect(child.callID == "m1")
  }

  /// The wrapper running another tool is not a start.
  @Test func theWrapperRunningAnotherToolLinksNothing() {
    let input: JSONValue = .object([
      "name": .string("drakar_send_message"),
      "arguments": .object(["prompt": .string("Go on")]),
    ])
    let wrapped = call(
      tool: "bastion_call_write_tool", input: input,
      result: result(StartedSession.lede(sessionID: "x1", folder: "/a")))
    #expect(StartedSession.parse(wrapped) == nil)
  }
}

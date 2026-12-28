import DrakarKit
import Foundation
import Testing

@Suite("Folding the stream into a transcript")
struct TranscriptTests {

  private func transcript(_ fixture: Fixture, prompt: String = "Run it") throws -> ClaudeFeed {
    var transcript = ClaudeFeed()
    transcript.addPrompt(prompt)
    for message in try fixture.messages { transcript.apply(message) }
    return transcript
  }

  /// Under `--include-partial-messages` every block arrives twice, streamed then whole.
  /// Four blocks must make four entries, not eight, in the order the model wrote them.
  @Test func streamedAndWholeBlocksMakeOneEntryEach() throws {
    let transcript = try transcript(.turnWithTool)
    let kinds = transcript.entries.map(\.kind)
    #expect(kinds.count == 5)
    #expect(kinds.first == .prompt("Run it"))
    guard kinds.count == 5 else { return }
    #expect(kinds[1] == .thinking(""))
    #expect(kinds[3] == .thinking(""))
    #expect(kinds[4] == .text("Amiral."))
    guard case .tool(let call) = kinds[2] else {
      Issue.record("entry 2 is \(kinds[2])")
      return
    }
    #expect(call.name == "Bash")
    #expect(call.input["command"] == .string("echo amiral"))
    #expect(call.result == Transcript.ToolResult(content: "amiral", isError: false))
  }

  /// The same capture with the stream events taken out is what a session without
  /// `--include-partial-messages` sees; it must fold to the same transcript.
  @Test func foldsTheSameWithoutPartialMessages() throws {
    var whole = ClaudeFeed()
    whole.addPrompt("Run it")
    for message in try Fixture.turnWithTool.messages {
      if case .streamEvent = message { continue }
      whole.apply(message)
    }
    #expect(whole.entries.map(\.kind) == (try transcript(.turnWithTool)).entries.map(\.kind))
  }

  @Test func streamsTextBeforeTheWholeBlockLands() throws {
    var transcript = ClaudeFeed()
    let messages = try Fixture.turnWithTool.messages
    // Stop right after the last text delta, before its `assistant` line.
    let lastDelta = try #require(
      messages.lastIndex {
        if case .streamEvent(.blockDelta(_, .text), _) = $0 { return true }
        return false
      })
    for message in messages[...lastDelta] { transcript.apply(message) }
    #expect(transcript.entries.last?.kind == .text("Amiral."))
  }

  @Test func tracksTheSessionAndTheEndOfTheTurn() throws {
    let transcript = try transcript(.turnWithTool)
    #expect(transcript.session?.sessionID == "84e79584-4dcd-48db-b738-57f6d1946155")
    #expect(!transcript.isRunning)
    #expect(transcript.lastTurn?.text == "Amiral.")
  }

  @Test func holdsAPermissionRequestUntilAnswered() throws {
    var transcript = ClaudeFeed()
    transcript.addPrompt("Touch it")
    let messages = try Fixture.permissionRequest.messages
    let request = try #require(
      messages.firstIndex {
        if case .controlRequest = $0 { return true }
        return false
      })
    for message in messages[...request] { transcript.apply(message) }

    #expect(transcript.isRunning)
    let pending = try #require(transcript.pendingPermissions.first)
    #expect(transcript.pendingPermissions.count == 1)
    #expect(pending.request.toolName == "Bash")
    #expect(pending.requestID == "4fad1802-9dc6-4a2b-8406-b35194ce2f30")

    transcript.resolvePermission(requestID: pending.requestID)
    #expect(transcript.pendingPermissions.isEmpty)
    for message in messages[(request + 1)...] { transcript.apply(message) }
    #expect(!transcript.isRunning)
    let tools = transcript.entries.compactMap { entry -> Transcript.ToolCall? in
      if case .tool(let call) = entry.kind { return call }
      return nil
    }
    #expect(tools.count == 1)
    #expect(tools.first?.result?.content == "(Bash completed with no output)")
  }

  @Test func aCancelledRequestLeavesThePendingList() throws {
    var transcript = ClaudeFeed()
    for message in try Fixture.permissionRequest.messages {
      transcript.apply(message)
      if case .controlRequest(let request) = message {
        transcript.apply(.controlCancelRequest(requestID: request.requestID))
        #expect(transcript.pendingPermissions.isEmpty)
        return
      }
    }
    Issue.record("the fixture holds no control request")
  }

  @Test func hasNoLastPromptBeforeTheFirst() {
    #expect(Transcript().lastPrompt == nil)
  }

  /// The turn after a prompt adds thinking, a tool call and text; the prompt stays the last
  /// one sent, and the next prompt takes over with what the editor attached to it.
  @Test func theLastPromptIsTheNewestSent() throws {
    var transcript = try transcript(.turnWithTool)
    #expect(transcript.lastPrompt?.kind == .prompt("Run it"))
    #expect(transcript.lastPrompt?.id != transcript.entries.last?.id)

    transcript.addPrompt("And again", context: "notes.md:3–5")
    #expect(transcript.lastPrompt?.kind == .prompt("And again"))
    #expect(transcript.lastPrompt?.context == "notes.md:3–5")
  }

  @Test func aPromptsHeadlineIsItsFirstLineWithText() {
    var transcript = Transcript()
    transcript.addPrompt("\n  \n  Fix the bar  \nthen the rest")
    #expect(transcript.lastPrompt?.headline == "Fix the bar")
  }

  private func message(_ json: String) throws -> StreamMessage {
    try StreamMessage(line: Data(json.utf8))
  }

  private let asking =
    #"{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"Built. Want me to commit it?"}]}}"#
  private let succeeded =
    #"{"type":"result","subtype":"success","is_error":false,"result":"Built. Want me to commit it?"}"#

  @Test func aTurnThatEndedHasItsClosingText() throws {
    var transcript = ClaudeFeed()
    transcript.addPrompt("Build it")
    transcript.apply(try message(asking))
    #expect(transcript.closingText == nil)  // still running
    transcript.apply(try message(succeeded))
    #expect(transcript.turnEnd == .completed)
    #expect(
      transcript.closingText == ClosingText(messageID: "m1", text: "Built. Want me to commit it?"))
  }

  /// A background task's report starts a turn the person did not: what the turn before it
  /// asked still waits, until the person writes.
  @Test func aBackgroundTasksTurnKeepsTheAskBeforeIt() throws {
    var transcript = ClaudeFeed()
    transcript.addPrompt("Build it")
    transcript.apply(try message(asking))
    transcript.apply(try message(succeeded))
    transcript.apply(
      try message(
        #"{"type":"user","message":{"role":"user","content":"<task-notification>\n<summary>CI passed</summary>\n</task-notification>"}}"#
      ))
    transcript.apply(
      try message(
        #"{"type":"assistant","message":{"id":"m2","content":[{"type":"text","text":"CI passed."}]}}"#
      ))
    transcript.apply(
      try message(#"{"type":"result","subtype":"success","is_error":false,"result":"CI passed."}"#))
    let earlier = ClosingText(messageID: "m1", text: "Built. Want me to commit it?")
    #expect(transcript.closingText == ClosingText(messageID: "m2", text: "CI passed."))
    #expect(transcript.earlierClosingTexts == [earlier])
    #expect(transcript.status.earlierClosingTexts == [earlier])
    transcript.addPrompt("yes")
    #expect(transcript.earlierClosingTexts.isEmpty)
  }

  /// The question the person was asked stays known while the next turn runs, whoever started
  /// it, and only until a turn that asks nothing has run.
  @Test func aRunningTurnKeepsWhatTheOneBeforeItAsked() throws {
    let asked = ClosingText(messageID: "m1", text: "Built. Want me to commit it?")
    var transcript = ClaudeFeed()
    transcript.addPrompt("Build it")
    #expect(transcript.status.closingTextsBeforeTurn.isEmpty)
    transcript.apply(try message(asking))
    transcript.apply(try message(succeeded))
    #expect(transcript.status.closingTextsBeforeTurn.isEmpty)  // between turns: closingText
    transcript.addPrompt("Yes, then push")
    #expect(transcript.status.closingTextsBeforeTurn == [asked])
    #expect(transcript.status.repliedBeforeTurn)
    // A prompt joining the turn changes nothing.
    transcript.addPrompt("On a branch")
    #expect(transcript.status.closingTextsBeforeTurn == [asked])
    transcript.apply(
      try message(
        #"{"type":"assistant","message":{"id":"m2","content":[{"type":"text","text":"Pushed."}]}}"#
      ))
    transcript.apply(
      try message(#"{"type":"result","subtype":"success","is_error":false,"result":"Pushed."}"#))
    transcript.addPrompt("Thanks")
    #expect(transcript.status.closingTextsBeforeTurn.map(\.messageID) == ["m2"])
  }

  /// Events alone, as a background task's turn and Codex's come: the person has not replied.
  @Test func aTurnTheAgentStartedLeavesTheAskUnanswered() {
    var transcript = Transcript()
    transcript.addPrompt("Build it")
    transcript.apply(.turnStarted)
    transcript.apply(
      .itemStarted(.init(id: "m1#0", parent: nil, kind: .text("Path or hash?"))))
    transcript.apply(.turnEnded(.init(outcome: .completed)))
    transcript.apply(.note(.init(text: "CI passed", isBackgroundTask: true)))
    transcript.apply(.turnStarted)
    #expect(transcript.status.closingTextsBeforeTurn.map(\.messageID) == ["m1"])
    #expect(!transcript.status.repliedBeforeTurn)
    transcript.addPrompt("By path")
    #expect(transcript.status.closingTextsBeforeTurn.map(\.messageID) == ["m1"])
    #expect(transcript.status.repliedBeforeTurn)
  }

  /// An idle compaction, or the note that there was none, answers nothing the person was asked.
  @Test func whatTheClientDoesOnItsOwnLeavesTheAskStanding() {
    func turn(_ id: String, _ text: String, in transcript: inout Transcript) {
      transcript.apply(.turnStarted)
      transcript.apply(.itemStarted(.init(id: "\(id)#0", parent: nil, kind: .text(text))))
      transcript.apply(.turnEnded(.init(outcome: .completed)))
    }
    var transcript = Transcript()
    transcript.addPrompt("Build it")
    turn("m1", "Shall I push?", in: &transcript)
    transcript.addClientNote("Not compacted: small")
    #expect(transcript.status.closingText?.messageID == "m1")

    transcript.addPrompt("/distill", byClient: true)
    #expect(!transcript.status.repliedBeforeTurn)
    #expect(transcript.status.closingTextsBeforeTurn.map(\.messageID) == ["m1"])
    turn("m2", "Noted.", in: &transcript)
    transcript.addPrompt("/compact", byClient: true)
    transcript.apply(.turnEnded(.init(outcome: .completed)))
    #expect(
      transcript.status.closingTextsBeforeClientTurns.map(\.messageID) == ["m2", "m1"])
    transcript.addPrompt("Yes")
    #expect(transcript.status.closingTextsBeforeClientTurns.isEmpty)
    #expect(transcript.status.repliedBeforeTurn)
  }

  @Test func theCapturedTurnEndsOnItsText() throws {
    let closing = try #require(try transcript(.turnWithTool).closingText)
    #expect(closing.text == "Amiral.")
    #expect(!closing.messageID.isEmpty)
  }

  @Test func anInterruptedOrFailedTurnHasNone() throws {
    for result in [
      #"{"type":"result","subtype":"error_during_execution","is_error":true,"terminal_reason":"aborted_streaming"}"#,
      #"{"type":"result","subtype":"error_max_turns","is_error":true}"#,
    ] {
      var transcript = ClaudeFeed()
      transcript.addPrompt("Build it")
      transcript.apply(try message(asking))
      transcript.apply(try message(result))
      #expect(transcript.closingText == nil)
    }
  }

  /// A skill's text comes back as a user turn of the CLI's own, marked synthetic on the
  /// stream as the transcript file marks it `isMeta`: what the model reads, not a note. The
  /// interrupt the CLI writes beside it is not marked, and stays one.
  @Test func aSkillsTextIsNotANote() throws {
    var transcript = ClaudeFeed()
    transcript.addPrompt("Run the probe")
    for line in [
      #"{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"toolu_1","name":"Skill","input":{"skill":"probe"}}]}}"#,
      #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"Launching skill: probe"}]},"parent_tool_use_id":null}"#,
      #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"Base directory for this skill: /tmp/probe\n\nPROBE BODY"}]},"parent_tool_use_id":null,"isSynthetic":true}"#,
      #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]},"parent_tool_use_id":null}"#,
    ] {
      transcript.apply(try message(line))
    }
    let notes = transcript.entries.filter {
      if case .notice = $0.kind { return true }
      return false
    }
    #expect(notes.map(\.kind) == [.notice("Request interrupted by user")])
  }

  @Test func aPromptAfterItTakesItAway() throws {
    var transcript = ClaudeFeed()
    transcript.addPrompt("Build it")
    transcript.apply(try message(asking))
    transcript.apply(try message(succeeded))
    transcript.addPrompt("yes")
    #expect(transcript.turnEnd == nil)
    #expect(transcript.closingText == nil)
  }

  @Test func aTurnEndingOnAToolCallHasNone() throws {
    var transcript = ClaudeFeed()
    transcript.addPrompt("Build it")
    transcript.apply(
      try message(
        #"{"type":"assistant","message":{"id":"m2","content":[{"type":"text","text":"Should I run it?"},{"type":"tool_use","id":"t1","name":"Bash","input":{}}]}}"#
      ))
    transcript.apply(try message(succeeded))
    #expect(transcript.closingText == nil)
  }

  /// A subagent's words are its own; the turn closes on the main thread's.
  @Test func aSubagentsQuestionIsNotTheTurns() throws {
    var transcript = ClaudeFeed()
    transcript.addPrompt("Build it")
    transcript.apply(
      try message(
        #"{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"All done."}]}}"#
      ))
    transcript.apply(
      try message(
        #"{"type":"assistant","parent_tool_use_id":"t9","message":{"id":"s1","content":[{"type":"text","text":"Should I continue?"}]}}"#
      ))
    transcript.apply(try message(succeeded))
    #expect(transcript.closingText == ClosingText(messageID: "m1", text: "All done."))
  }

  @Test func joinsTheTextBlocksOfTheLastMessage() throws {
    var transcript = ClaudeFeed()
    transcript.addPrompt("Build it")
    transcript.apply(
      try message(
        #"{"type":"assistant","message":{"id":"m0","content":[{"type":"text","text":"Earlier."}]}}"#
      ))
    transcript.apply(
      try message(
        #"{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"Built."},{"type":"thinking","thinking":"hm"},{"type":"text","text":"Push it?"}]}}"#
      ))
    transcript.apply(try message(succeeded))
    #expect(transcript.closingText == ClosingText(messageID: "m1", text: "Built.\n\nPush it?"))
  }

  /// Thinking streamed live is timed as the extension times it: from its block start to the
  /// whole block landing.
  @Test func timesThinkingStreamedLive() throws {
    let start = Date(timeIntervalSinceReferenceDate: 1000)
    var transcript = ClaudeFeed()
    transcript.addPrompt("Think")
    transcript.apply(
      try message(
        #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"m1"}}}"#),
      at: start)
    transcript.apply(
      try message(
        #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}}"#
      ), at: start)
    transcript.apply(
      try message(
        #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hm"}}}"#
      ), at: start + 1)
    #expect(transcript.entries.last?.thinkingSince == start)
    #expect(transcript.entries.last?.thinkingDuration == nil)
    transcript.apply(
      try message(
        #"{"type":"assistant","message":{"id":"m1","content":[{"type":"thinking","thinking":"hm"}]}}"#
      ), at: start + 3)
    #expect(transcript.entries.last?.thinkingSince == nil)
    #expect(transcript.entries.last?.thinkingDuration == 3)
  }

  /// Without its stream events, from a file or without partial messages, nothing says when
  /// thinking began.
  @Test func thinkingThatLandedWholeHasNoDuration() throws {
    var transcript = ClaudeFeed()
    transcript.addPrompt("Think")
    transcript.apply(
      try message(
        #"{"type":"assistant","message":{"id":"m1","content":[{"type":"thinking","thinking":"hm"}]}}"#
      ))
    #expect(transcript.entries.last?.kind == .thinking("hm"))
    #expect(transcript.entries.last?.thinkingSince == nil)
    #expect(transcript.entries.last?.thinkingDuration == nil)
  }

  /// A turn cut short mid-thought is no longer thinking, and its thinking never finished.
  @Test func anEndedTurnStopsItsThinking() throws {
    for end in [succeeded, nil] {
      var transcript = ClaudeFeed()
      transcript.addPrompt("Think")
      transcript.apply(
        try message(
          #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"m1"}}}"#))
      transcript.apply(
        try message(
          #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}}"#
        ))
      if let end { transcript.apply(try message(end)) } else { transcript.processExited() }
      #expect(transcript.entries.last?.thinkingSince == nil)
      #expect(transcript.entries.last?.thinkingDuration == nil)
    }
  }
}

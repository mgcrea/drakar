import DrakarKit
import Foundation
import Testing

/// Grok Build's background commands and monitors, said in `_x.ai/session/update`s, and the turn
/// it starts by itself to read one's report once it ends (seen with grok 1.0.112).
@Suite("Grok Build's background tasks")
struct GrokBackgroundTaskTests {
  private let call = "call-1"
  private let taskID = "task-1"

  private func json(_ text: String) throws -> JSONValue {
    try JSONValue.parse(Data(text.utf8))
  }

  private func input(_ text: String) -> JSONValue { .array([AgyInput.text(text)]) }

  private func answer(_ session: inout AgySession, _ write: JSONValue, _ result: String) throws
    -> AgySession.Step
  {
    let id = try #require(write["id"])
    return session.receive(
      .object(["jsonrpc": .string("2.0"), "id": id, "result": try json(result)]), at: .now)
  }

  private func update(
    _ session: inout AgySession, _ update: String, method: String = "_x.ai/session/update"
  ) throws -> AgySession.Step {
    session.receive(
      try json(
        #"{"jsonrpc":"2.0","method":"\#(method)","params":{"sessionId":"agy-sess-1","update":\#(update)}}"#
      ), at: .now)
  }

  /// A Grok session opened, its first turn running: returns the `session/prompt` to answer.
  private func running() throws -> (AgySession, JSONValue) {
    var session = AgySession(
      cwd: "/p", resuming: nil, mode: nil, model: nil, effort: nil, version: "1.4.0",
      isGrok: true)
    let start = session.start()
    _ = session.send(.prompt(input: input("Ship it"), uuid: "u-1"))
    let afterInit = try answer(
      &session, start.writes[0],
      #"{"protocolVersion":1,"agentCapabilities":{"loadSession":true}}"#)
    let afterNew = try answer(&session, afterInit.writes[0], #"{"sessionId":"agy-sess-1"}"#)
    return (session, try #require(afterNew.writes.last))
  }

  private var toolCall: String {
    #"{"sessionUpdate":"tool_call","toolCallId":"call-1","title":"monitor","rawInput":{"command":"bash watch.sh"},"_meta":{"promptId":"p-1"}}"#
  }
  private var backgrounded: String {
    #"{"sessionUpdate":"task_backgrounded","tool_call_id":"call-1","task_id":"task-1","command":"bash watch.sh","monitor_description":"Watch the upload","description":"Watch the upload","output_file":"/tmp/monitor.log"}"#
  }
  private func completed(wakes: Bool, exitCode: Int = 0) -> String {
    #"{"sessionUpdate":"task_completed","task_snapshot":{"task_id":"task-1","exit_code":\#(exitCode),"signal":null,"explicitly_killed":false,"kind":"monitor"},"will_wake":\#(wakes)}"#
  }
  private var wokenPrompt: String {
    #"{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"<system-reminder>Background task done</system-reminder>"},"_meta":{"syntheticPrompt":true}}"#
  }

  private func transcript(_ steps: [AgySession.Step]) -> Transcript {
    var transcript = Transcript()
    for step in steps { for event in step.events { transcript.apply(event) } }
    return transcript
  }

  @Test func aBackgroundedMonitorIsWorkTheSessionWaitsOn() throws {
    var (session, prompt) = try running()
    let steps = [
      try update(&session, toolCall, method: "session/update"),
      try update(&session, backgrounded),
      try answer(&session, prompt, #"{"stopReason":"end_turn"}"#),
    ]
    let work = transcript(steps).backgroundWork
    #expect(work.map(\.taskID) == [taskID])
    #expect(work.first?.callID == call)
    #expect(work.first?.taskType == "monitor")
    #expect(work.first?.description == "Watch the upload")
  }

  @Test func itsEndStartsTheTurnThatReadsItBeforeTheWorkEnds() throws {
    var (session, prompt) = try running()
    var steps = [
      try update(&session, toolCall, method: "session/update"),
      try update(&session, backgrounded),
      try answer(&session, prompt, #"{"stopReason":"end_turn"}"#),
    ]
    let ended = try update(&session, completed(wakes: true))
    #expect(ended.events.first == .turnStarted)
    guard case .agentTask(let endedCall, let task)? = ended.events.last else {
      Issue.record("no task update: \(ended.events)")
      return
    }
    #expect(endedCall == call)
    #expect(task.status == "completed")
    steps.append(ended)
    var shown = transcript(steps)
    #expect(shown.isRunning)
    #expect(shown.backgroundWork.isEmpty)

    // The prompt that opens it says nothing more, and a late end of the earlier turn is not its.
    #expect(try update(&session, wokenPrompt, method: "session/update").events.isEmpty)
    let late = try update(
      &session,
      #"{"sessionUpdate":"turn_completed","prompt_id":"p-1","stop_reason":"end_turn"}"#)
    #expect(late.events.isEmpty)
    let woken = try update(
      &session,
      #"{"sessionUpdate":"turn_completed","prompt_id":"task-completed-task-1","stop_reason":"end_turn"}"#
    )
    #expect(woken.events == [.turnEnded(TurnSummary(outcome: .completed))])
    for event in woken.events { shown.apply(event) }
    #expect(!shown.isRunning)
  }

  @Test func aTaskEndingMidTurnIsReadInTheTurnThatFollows() throws {
    var (session, prompt) = try running()
    _ = try update(&session, toolCall, method: "session/update")
    _ = try update(&session, backgrounded)
    let ended = try update(&session, completed(wakes: true, exitCode: 2))
    #expect(!ended.events.contains(.turnStarted))
    let answered = try answer(&session, prompt, #"{"stopReason":"end_turn"}"#)
    #expect(
      answered.events.suffix(2) == [.turnEnded(TurnSummary(outcome: .completed)), .turnStarted])
    // A prompt sent meanwhile waits for it.
    let sent = session.send(.prompt(input: input("And iOS"), uuid: "u-2"))
    #expect(!sent.writes.contains { $0["method"] == .string("session/prompt") })
    let woken = try update(
      &session, #"{"sessionUpdate":"turn_completed","stop_reason":"end_turn"}"#)
    #expect(woken.writes.last?["method"] == .string("session/prompt"))
  }

  @Test func aSyntheticPromptWhileIdleStartsATurn() throws {
    var (session, prompt) = try running()
    _ = try answer(&session, prompt, #"{"stopReason":"end_turn"}"#)
    let woken = try update(&session, wokenPrompt, method: "session/update")
    #expect(woken.events == [.turnStarted])
    // Drakar's own prompt, echoed, is not one.
    var (other, otherPrompt) = try running()
    _ = try answer(&other, otherPrompt, #"{"stopReason":"end_turn"}"#)
    let echoed = try update(
      &other,
      #"{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"Hi"}}"#,
      method: "session/update")
    #expect(echoed.events.isEmpty)
  }

  @Test func stoppingAWokenTurnEndsItAtOnce() throws {
    var (session, prompt) = try running()
    _ = try answer(&session, prompt, #"{"stopReason":"end_turn"}"#)
    _ = try update(&session, wokenPrompt, method: "session/update")
    let stopped = session.send(.interrupt(cancelQueued: true))
    #expect(stopped.writes.contains { $0["method"] == .string("session/cancel") })
    #expect(stopped.events.last == .turnEnded(TurnSummary(outcome: .interrupted)))
  }

  @Test func theListEndsATaskItNoLongerSaysRuns() throws {
    var (session, prompt) = try running()
    let steps = [
      try update(&session, toolCall, method: "session/update"),
      try update(&session, backgrounded),
      try answer(&session, prompt, #"{"stopReason":"end_turn"}"#),
      try update(&session, #"{"sessionUpdate":"background_tasks","tasks":[]}"#),
    ]
    #expect(transcript(steps).backgroundWork.isEmpty)
  }
}

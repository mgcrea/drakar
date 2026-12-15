import Foundation
import Testing

@testable import DrakarKit

/// Codex's own subagents as the agent map lists them, from a parent's connection as codex-cli
/// 0.177.4 sent it on 2026-12-14 (a parent asked to spawn `helper`, which replied "pong"):
/// the child thread's notifications arrive on the parent's connection.
@Suite("Codex subagents")
struct CodexSubagentTests {
  private func json(_ text: String) -> JSONValue {
    (try? JSONValue.parse(Data(text.utf8))) ?? .null
  }

  @Test func nativeMessageIsAnOutgoingAgentCall() throws {
    var translator = CodexTranslator()
    let message = json(
      #"{"method":"item/completed","params":{"item":{"type":"collabAgentToolCall","id":"send","tool":"sendMessage","receiverThreadIds":["child"],"prompt":"Check"}}}"#
    )
    var transcript = Transcript()
    for event in translator.translate(message, at: nil) { transcript.apply(event) }
    let entry = try #require(transcript.entries.first)
    guard case .tool(let call) = entry.kind else {
      Issue.record("Expected an agent tool call")
      return
    }
    #expect(call.isAgentMessage)
    #expect(call.input["prompt"]?.stringValue == "Check")
  }

  /// A session whose thread `t-1` runs turn `turn-1`.
  private func running() throws -> CodexSession {
    var session = CodexSession(
      cwd: "/p", resuming: nil, mode: .ask, model: nil, effort: nil, version: "1.0")
    let start = session.start()
    _ = reply(&session, to: start.writes[0], #"{"codexHome":"/home/.codex"}"#)
    let opening = session.send(.prompt(input: .array([CodexInput.text("one")]), uuid: "p-1"))
    let threadStart = try #require(
      opening.writes.first { $0["method"]?.stringValue == "thread/start" })
    let started = reply(
      &session, to: threadStart,
      #"{"thread":{"id":"t-1","cwd":"/p","model":"gpt-6-astra","cliVersion":"0.177.4"},"model":"gpt-6-astra"}"#
    )
    let turnStart = try #require(
      started.writes.first { $0["method"]?.stringValue == "turn/start" })
    _ = reply(&session, to: turnStart, #"{"turn":{"id":"turn-1"}}"#)
    return session
  }

  private func reply(_ session: inout CodexSession, to write: JSONValue, _ result: String)
    -> CodexSession.Step
  {
    session.receive(json(#"{"id":\#(write["id"]?.intValue ?? -1),"result":\#(result)}"#), at: nil)
  }

  private static let spawned =
    #""type":"subAgentActivity","model":"gpt-6.2-astra","reasoningEffort":"low","id":"call_spawn","kind":"started","agentThreadId":"t-child","agentPath":"/root/helper""#
  private static let ended =
    #""type":"subAgentActivity","model":null,"reasoningEffort":null,"id":"subagent-completed-turn-c","kind":"completed","agentThreadId":"t-child","agentPath":"/root/helper""#

  /// The probe's lines in order, trimmed to the fields that matter.
  private static let stream = [
    #"{"method":"item/started","params":{"threadId":"t-1","turnId":"turn-1","item":{\#(spawned)}}}"#,
    #"{"method":"item/completed","params":{"threadId":"t-1","turnId":"turn-1","item":{\#(spawned)}}}"#,
    #"{"method":"thread/status/changed","params":{"threadId":"t-child","status":{"type":"active","activeFlags":[]}}}"#,
    #"{"method":"turn/started","params":{"threadId":"t-child","turn":{"id":"turn-c","status":"inProgress"}}}"#,
    #"{"method":"item/started","params":{"threadId":"t-child","turnId":"turn-c","item":{"type":"agentMessage","id":"msg-k","text":"","phase":"commentary"}}}"#,
    #"{"method":"item/completed","params":{"threadId":"t-child","turnId":"turn-c","item":{"type":"agentMessage","id":"msg-k","text":"Answering.","phase":"commentary"}}}"#,
    #"{"method":"item/started","params":{"threadId":"t-child","turnId":"turn-c","item":{"type":"agentMessage","id":"msg-c","text":"","phase":"final_answer"}}}"#,
    #"{"method":"item/agentMessage/delta","params":{"threadId":"t-child","turnId":"turn-c","itemId":"msg-c","delta":"pong"}}"#,
    #"{"method":"item/completed","params":{"threadId":"t-child","turnId":"turn-c","item":{"type":"agentMessage","id":"msg-c","text":"pong","phase":"final_answer"}}}"#,
    #"{"method":"thread/tokenUsage/updated","params":{"threadId":"t-child","turnId":"turn-c","tokenUsage":{"total":{"totalTokens":21308,"inputTokens":21303,"cachedInputTokens":20553,"outputTokens":5},"last":{"totalTokens":21308,"inputTokens":21303,"cachedInputTokens":20553,"outputTokens":5},"modelContextWindow":258400}}}"#,
    #"{"method":"item/started","params":{"threadId":"t-1","turnId":"turn-1","item":{\#(ended)}}}"#,
    #"{"method":"turn/completed","params":{"threadId":"t-child","turn":{"id":"turn-c","status":"completed"}}}"#,
    #"{"method":"item/completed","params":{"threadId":"t-1","turnId":"turn-1","item":{\#(ended)}}}"#,
  ]

  @Test func aSubagentIsListedAndItsThreadStaysInItsCard() throws {
    var session = try running()
    var transcript = Transcript()
    transcript.addPrompt("one")
    var turnEnds = 0
    for (index, line) in Self.stream.enumerated() {
      let step = session.receive(json(line), at: nil)
      turnEnds += step.events.count { if case .turnEnded = $0 { true } else { false } }
      for event in step.events { transcript.apply(event) }
      if index == 8 {
        // Running, its commentary nested in its card.
        let agent = try #require(transcript.agentMap.agents.first)
        #expect(agent.callID == "call_spawn")
        #expect(agent.isWorking)
        #expect(agent.task.description == "helper")
        #expect(agent.task.taskID == "t-child")
        #expect(transcript.status.agents.working == 1)
        #expect(transcript.subagentModels["call_spawn"] == "gpt-6.2-astra")
        #expect(transcript.entry(withID: "msg-k")?.parentToolUseID == "call_spawn")
        #expect(transcript.entry(withID: "msg-k")?.kind == .text("Answering."))
      }
    }
    // The child's turn ended nothing of the parent's.
    #expect(turnEnds == 0)
    #expect(transcript.isRunning)
    let agent = try #require(transcript.agentMap.agents.first)
    #expect(!agent.isWorking)
    #expect(agent.task.status == .completed)
    #expect(agent.task.summary == "pong")
    #expect(agent.task.totalTokens == 21308)
    guard case .tool(let card)? = transcript.entry(withID: "call_spawn")?.kind else {
      Issue.record("no card")
      return
    }
    #expect(card.kind == .subagent(description: "helper"))
    #expect(card.result?.content == "pong")
    // The completion's own item draws nothing.
    #expect(transcript.entry(withID: "subagent-completed-turn-c") == nil)
    // Its answer is the report, not a step; its steps are not the session's own entries.
    #expect(transcript.entry(withID: "msg-c") == nil)
    let own = transcript.entries.filter { $0.parentToolUseID == nil }
    #expect(!own.contains { $0.id == "msg-k" })

    let end = session.receive(
      json(
        #"{"method":"turn/completed","params":{"threadId":"t-1","turn":{"id":"turn-1","status":"completed"}}}"#
      ), at: nil)
    #expect(end.events.contains { if case .turnEnded = $0 { true } else { false } })
  }

  @Test func aThreadNoSubagentOwnsSaysNothing() throws {
    var session = try running()
    let step = session.receive(
      json(
        #"{"method":"turn/completed","params":{"threadId":"t-other","turn":{"id":"turn-x","status":"completed"}}}"#
      ), at: nil)
    #expect(step.events.isEmpty)
  }

  @Test func aStoredThreadListsItsSubagentEnded() {
    let entries = [
      json(#"{"turnId":"turn-1","item":{\#(Self.spawned)}}"#),
      json(#"{"turnId":"turn-1","item":{\#(Self.ended)}}"#),
    ]
    var transcript = Transcript()
    for event in CodexTranslator.history(entries) { transcript.apply(event) }
    let agents = transcript.agentMap.agents
    #expect(agents.map(\.callID) == ["call_spawn"])
    #expect(agents.first?.task.status == .completed)
    #expect(transcript.status.agents.hasAgents)
    #expect(transcript.status.agents.working == 0)
  }

  /// `multi_agent` V1: the spawn is a collab call naming the thread, and later calls' states
  /// move its task (from the types).
  @Test func aCollabSpawnIsTheAgentsCard() throws {
    var translator = CodexTranslator()
    var transcript = Transcript()
    transcript.addPrompt("Go")
    let lines = [
      #"{"method":"item/completed","params":{"threadId":"t-1","item":{"type":"collabAgentToolCall","id":"c-spawn","tool":"spawnAgent","status":"completed","senderThreadId":"t-1","receiverThreadIds":["t-child"],"prompt":"Check the build\nthen stop","model":"gpt-6.2-astra","agentsStates":{"t-child":{"status":"running"}}}}}"#,
      #"{"method":"item/completed","params":{"threadId":"t-1","item":{"type":"collabAgentToolCall","id":"c-wait","tool":"wait","status":"completed","senderThreadId":"t-1","receiverThreadIds":["t-child"],"agentsStates":{"t-child":{"status":"completed","message":"Build is green"}}}}}"#,
    ]
    for (index, line) in lines.enumerated() {
      for event in translator.translate(try JSONValue.parse(Data(line.utf8)), at: nil) {
        transcript.apply(event)
      }
      if index == 0 {
        let agent = try #require(transcript.agentMap.agents.first)
        #expect(agent.callID == "c-spawn")
        #expect(agent.isWorking)
        #expect(agent.task.description == "Check the build")
      }
    }
    let agent = try #require(transcript.agentMap.agents.first)
    #expect(agent.task.status == .completed)
    #expect(agent.task.summary == "Build is green")
    guard case .tool(let spawn)? = transcript.entry(withID: "c-spawn")?.kind,
      case .tool(let wait)? = transcript.entry(withID: "c-wait")?.kind
    else {
      Issue.record("no cards")
      return
    }
    #expect(spawn.kind == .subagent(description: "Check the build"))
    #expect(spawn.result?.content == "Build is green")
    #expect(!wait.kind.isSubagent)
    #expect(wait.result != nil)
  }

  /// Codex or Drakar quit while it ran: no end was stored, and nothing will come to end it.
  @Test func aStoredSubagentWithNoEndIsNotWorking() {
    var transcript = Transcript()
    let entries = [json(#"{"turnId":"turn-1","item":{\#(Self.spawned)}}"#)]
    for event in CodexTranslator.history(entries) { transcript.apply(event) }
    #expect(transcript.agentTasks["call_spawn"]?.status == .stopped)
    #expect(transcript.status.agents.working == 0)
    #expect(!transcript.status.isWorking)
  }

  private func collab(_ translator: inout CodexTranslator, _ items: [String]) -> Transcript {
    var transcript = Transcript()
    transcript.addPrompt("Go")
    for item in items {
      let line = #"{"method":"item/completed","params":{"threadId":"t-1","item":\#(item)}}"#
      for event in translator.translate(json(line), at: nil) { transcript.apply(event) }
    }
    return transcript
  }

  @Test func closingAFinishedAgentLeavesItFinished() {
    var translator = CodexTranslator()
    let transcript = collab(
      &translator,
      [
        #"{"type":"collabAgentToolCall","id":"c-spawn","tool":"spawnAgent","status":"completed","senderThreadId":"t-1","receiverThreadIds":["t-child"],"prompt":"Check","agentsStates":{"t-child":{"status":"running"}}}"#,
        #"{"type":"collabAgentToolCall","id":"c-wait","tool":"wait","status":"completed","senderThreadId":"t-1","receiverThreadIds":["t-child"],"agentsStates":{"t-child":{"status":"completed","message":"Done"}}}"#,
        #"{"type":"collabAgentToolCall","id":"c-close","tool":"closeAgent","status":"completed","senderThreadId":"t-1","receiverThreadIds":["t-child"],"agentsStates":{"t-child":{"status":"shutdown"}}}"#,
      ])
    #expect(transcript.agentTasks["c-spawn"]?.status == .completed)
    #expect(transcript.agentTasks["c-spawn"]?.summary == "Done")
  }

  @Test func aFailedSpawnIsAPlainCardWithItsResult() {
    var translator = CodexTranslator()
    let transcript = collab(
      &translator,
      [
        #"{"type":"collabAgentToolCall","id":"c-spawn","tool":"spawnAgent","status":"failed","senderThreadId":"t-1","receiverThreadIds":[],"prompt":"Check","agentsStates":{}}"#
      ])
    guard case .tool(let card)? = transcript.entry(withID: "c-spawn")?.kind else {
      Issue.record("no card")
      return
    }
    #expect(!card.kind.isSubagent)
    #expect(card.result?.isError == true)
    #expect(transcript.agentMap.isEmpty)
  }

  @Test func aChildsErrorIsItsReport() throws {
    var session = try running()
    var transcript = Transcript()
    transcript.addPrompt("one")
    let lines = [
      Self.stream[0], Self.stream[1],
      #"{"method":"error","params":{"threadId":"t-child","turnId":"turn-c","willRetry":false,"error":{"message":"Model refused"}}}"#,
      #"{"method":"turn/completed","params":{"threadId":"t-child","turn":{"id":"turn-c","status":"failed"}}}"#,
    ]
    for line in lines {
      for event in session.receive(json(line), at: nil).events { transcript.apply(event) }
    }
    #expect(transcript.agentTasks["call_spawn"]?.status == .failed)
    #expect(transcript.agentTasks["call_spawn"]?.summary == "Model refused")
    #expect(transcript.isRunning)
  }
}

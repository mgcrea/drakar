import Foundation

/// Codex's app-server (docs/codex-app-server.md) as agent events: live lines through
/// `translate`, a thread's stored items through `history`. Only what was verified against
/// codex-cli 0.160.1 on 2026-10-06 and 2026-10-07, except `error`, from the types.
///
/// Codex is item-based: `item/started`, deltas by item id, `item/completed`. A tool's result
/// is its own item's completion. Approvals are JSON-RPC requests whose id answers them.
public struct CodexTranslator: Sendable {
  /// File changes by item id, which an approval request names without describing.
  private var fileChanges: [String: ToolKind] = [:]
  /// Reasoning items that started empty, placed only once their summary streams: at low
  /// effort they arrive empty and stay so (docs/codex-app-server.md).
  private var unplacedReasoning: Set<String> = []
  /// Reasoning items the transcript has, until they complete.
  private var placedReasoning: Set<String> = []
  /// An `error` said Codex retries: the next line says it is over.
  private var isRetrying = false
  /// The account's newest plan limits (`account/rateLimits/updated` and `/read`), which a
  /// refusal's card takes its window and reset from: Codex's own text names only a clock time.
  public var rateLimits: CodexUsage?
  /// A usage limit was reported in this turn: the failed `turn/completed` after the `error`
  /// says it again, and a token count after it is the refused request's, not a reply.
  private var isLimited = false
  /// Subagents by their thread: the call whose card stands for each (`subAgentActivity`'s
  /// `started`, or a `spawnAgent` collab call). Their own threads' notifications come on
  /// the same connection (`subagent(_:at:)`).
  private var subagents: [String: String] = [:]
  /// Each subagent's newest message and tool count, by its call: its report once it ends.
  private var subagentReports: [String: String] = [:]
  private var subagentToolUses: [String: Int] = [:]
  /// The status each subagent ended with, by its call, until it runs again: a `shutdown`
  /// after its `completed` does not make a finished agent a stopped one.
  private var endedSubagents: [String: String] = [:]

  public init() {}

  public mutating func translate(_ message: JSONValue, at time: Date?) -> [AgentEvent] {
    guard let method = message["method"]?.stringValue else { return [] }
    let params = message["params"] ?? .null
    if method == "error" {
      let text = params["error"]?["message"]?.stringValue ?? String(localized: "Codex failed.")
      guard params["willRetry"]?.boolValue == true else {
        isRetrying = false
        if let limit = limit(in: params["error"], at: time) {
          isLimited = true
          return [.retrying(nil), .note(.init(text: limit.text, isFailure: true, apiError: limit))]
        }
        return [.retrying(nil), .note(.init(text: text, isFailure: true))]
      }
      isRetrying = true
      return [.retrying(APIRetry(attempt: nil, maxRetries: nil, delayMS: nil))]
    }
    var events: [AgentEvent] = []
    if isRetrying {
      isRetrying = false
      events.append(.retrying(nil))
    }
    switch method {
    case "turn/started":
      isLimited = false
    case "thread/started":
      guard let thread = params["thread"], let id = thread["id"]?.stringValue else { break }
      events.append(
        .sessionStarted(
          SessionInfo(
            sessionID: id, cwd: thread["cwd"]?.stringValue, model: thread["model"]?.stringValue,
            agentVersion: thread["cliVersion"]?.stringValue)))
    case "item/started":
      events += item(params["item"], completed: false)
    case "item/completed":
      events += item(params["item"], completed: true)
    case "item/agentMessage/delta":
      guard let id = params["itemId"]?.stringValue, let delta = params["delta"]?.stringValue
      else { break }
      events.append(.itemDelta(id: id, .text(delta)))
    case "item/reasoning/summaryPartAdded":
      guard let id = params["itemId"]?.stringValue, let index = params["summaryIndex"]?.intValue,
        index > 0
      else { break }
      events.append(.itemDelta(id: id, .thinking("\n\n")))
    case "item/reasoning/summaryTextDelta":
      guard let id = params["itemId"]?.stringValue, let delta = params["delta"]?.stringValue
      else { break }
      if unplacedReasoning.remove(id) != nil {
        placedReasoning.insert(id)
        events.append(.itemStarted(AgentEvent.Item(id: id, parent: nil, kind: .thinking(""))))
      }
      events.append(.itemDelta(id: id, .thinking(delta)))
    case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
      events += approval(method: method, id: message["id"], params: params)
    case "item/tool/requestUserInput":
      events += userInput(id: message["id"], params: params)
    case "serverRequest/resolved":
      guard let id = CodexRPC.ID(params["requestId"]) else { break }
      events.append(.permissionWithdrawn(requestID: id.text))
    case "thread/tokenUsage/updated":
      guard !isLimited, let usage = params["tokenUsage"], let last = usage["last"],
        let input = last["inputTokens"]?.intValue, let output = last["outputTokens"]?.intValue
      else { break }
      let cached = last["cachedInputTokens"]?.intValue ?? 0
      events.append(
        .usage(
          .init(
            messageID: params["turnId"]?.stringValue ?? "",
            usage: TokenUsage(
              input: input - cached, cacheCreation: last["cacheWriteInputTokens"]?.intValue ?? 0,
              cacheRead: cached, output: output),
            model: nil, window: usage["modelContextWindow"]?.intValue, at: nil)))
    case "turn/completed":
      let turn = params["turn"] ?? .null
      let outcome: Transcript.TurnEnd =
        switch turn["status"]?.stringValue {
        case "interrupted": .interrupted
        case "failed": .failed
        default: .completed
        }
      var failureText = turn["error"]?["message"]?.stringValue
      if outcome == .failed, let limit = limit(in: turn["error"], at: time) {
        if !isLimited {
          isLimited = true
          events.append(.note(.init(text: limit.text, isFailure: true, apiError: limit)))
        }
        failureText = nil
      }
      events.append(
        .turnEnded(
          TurnSummary(
            outcome: outcome, failureText: failureText, durationMS: turn["durationMs"]?.intValue)))
    default:
      break
    }
    return events
  }

  /// A turn error (`{message, codexErrorInfo}`) that is the plan's usage limit, as the note
  /// Claude's refusals carry, so the session shows the limit card and its Limited state. Its
  /// window and reset are the newest rate limits': the window refused (or full), else the
  /// fuller one still running.
  func limit(in error: JSONValue?, at time: Date?) -> APIErrorNote? {
    guard let error, Self.isUsageLimit(error["codexErrorInfo"]) else { return nil }
    let text = error["message"]?.stringValue ?? String(localized: "You've hit your usage limit.")
    let now = time ?? .now
    let windows: [(UsageWindow, APIErrorNote.Window)] = [
      rateLimits?.usage.fiveHour.map { ($0, .fiveHour) },
      rateLimits?.usage.sevenDay.map { ($0, .sevenDay) },
    ].compactMap { $0 }.filter { window, _ in window.resetsAt.map { $0 > now } ?? true }
    let full = windows.filter { window, _ in window.isRejected || window.percent >= 100 }
    let refused =
      full.max { ($0.0.resetsAt ?? .distantFuture) < ($1.0.resetsAt ?? .distantFuture) }
      ?? windows.max { $0.0.percent < $1.0.percent }
    return APIErrorNote(
      kind: .rateLimit, text: text, resetsAt: refused?.0.resetsAt, window: refused?.1)
  }

  /// `codexErrorInfo` is a string (`"usageLimitExceeded"`) or an object keyed by the kind.
  static func isUsageLimit(_ info: JSONValue?) -> Bool {
    switch info {
    case .string(let kind)?: kind == "usageLimitExceeded" || kind == "usage_limit_exceeded"
    case .object(let fields)?: fields["usageLimitExceeded"] != nil
    default: false
    }
  }

  /// A thread's stored items (`thread/items/list` entries, `{turnId, item, …}`), oldest
  /// first, as a finished conversation: each turn opened by its prompt and closed as
  /// completed, each item dated by its `startedAtMs`. Codex keeps no declined command, which
  /// a notice says once.
  public static func history(_ entries: [JSONValue]) -> [AgentEvent] {
    guard !entries.isEmpty else { return [] }
    var translator = CodexTranslator()
    var events: [AgentEvent] = [
      .note(.init(text: String(localized: "Codex keeps no record of commands that were declined.")))
    ]
    var turn: String?
    for entry in entries {
      let id = entry["turnId"]?.stringValue
      if let turn, id != turn { events.append(.turnOutcome(.completed)) }
      turn = id
      guard let item = entry["item"] else { continue }
      events.append(
        .historyMeta(
          .written(
            entry["startedAtMs"]?.numberValue.map { Date(timeIntervalSince1970: $0 / 1000) })))
      if item["type"] == .string("userMessage") {
        var prompt = prompt(item["content"]?.arrayValue ?? [])
        prompt.uuid = promptID(item)
        events.append(.prompt(prompt, running: false))
      } else {
        events += translator.item(item, completed: true)
      }
    }
    // A finished conversation: an agent whose end was never stored (Codex or Drakar quit
    // under it) is not working, and no later process can tell it otherwise.
    events += translator.endUnfinishedSubagents()
    events.append(.turnOutcome(.completed))
    return events
  }

  /// What names a stored prompt in the transcript: the id its client sent it under, which is
  /// what a prompt sent here carries from the start, else Codex's own for the item (a prompt
  /// typed in Codex's terminal). Both are stored (verified with codex-cli 0.178.0 on
  /// 2026-12-20).
  private static func promptID(_ item: JSONValue) -> String? {
    item["clientId"]?.stringValue ?? item["id"]?.stringValue
  }

  /// The entries through the last of the turn `turnID`; all of them when none is of it.
  public static func entries(_ entries: [JSONValue], throughTurn turnID: String) -> [JSONValue] {
    guard let last = entries.lastIndex(where: { $0["turnId"]?.stringValue == turnID }) else {
      return entries
    }
    return Array(entries[...last])
  }

  /// Where a fork cut before the prompt `promptID` resumes, among a thread's stored items:
  /// after the turn before the one the prompt opened, which `thread/fork` takes as
  /// `lastTurnId`. Nil for a prompt not there, or one that did not open its turn (steered
  /// into it): Codex forks through whole turns only.
  public static func resumePoint(before promptID: String, in entries: [JSONValue])
    -> ResumePoint?
  {
    var previous: String?
    var turn: String?
    for entry in entries {
      let id = entry["turnId"]?.stringValue
      let opensTurn = id != turn
      if opensTurn {
        previous = turn
        turn = id
      }
      guard let item = entry["item"], item["type"] == .string("userMessage"),
        self.promptID(item) == promptID || item["id"]?.stringValue == promptID
      else { continue }
      guard opensTurn else { return nil }
      return previous.map(ResumePoint.after) ?? .start
    }
    return nil
  }

  /// A stored prompt's input read back: the editor's context as its label, `<attachment>`
  /// text and images as previews, the rest as the prompt.
  private static func prompt(_ content: [JSONValue]) -> AgentEvent.Prompt {
    var texts: [String] = []
    var labels: [String] = []
    var attachments: [AttachmentPreview] = []
    for input in content {
      switch input["type"]?.stringValue {
      case "text":
        let text = input["text"]?.stringValue ?? ""
        if let label = EditorSelection.label(context: text) {
          labels.append(label)
        } else if let attachment = AttachmentPreview(inline: text) {
          attachments.append(attachment)
        } else {
          texts.append(text)
        }
      case "image", "localImage":
        attachments.append(AttachmentPreview(kind: .image, name: nil, thumbnail: nil))
      default:
        break
      }
    }
    return AgentEvent.Prompt(
      text: texts.joined(separator: "\n\n"),
      context: labels.isEmpty ? nil : labels.joined(separator: ", "), attachments: attachments)
  }

  /// `parent`: the call of the subagent whose thread the item is from, nil for the session's
  /// own: its card nests it, as Claude Code's subagents' steps.
  private mutating func item(_ item: JSONValue?, completed: Bool, parent: String? = nil)
    -> [AgentEvent]
  {
    guard let item, let id = item["id"]?.stringValue, let type = item["type"]?.stringValue else {
      return []
    }
    func placed(_ kind: AgentEvent.ItemKind) -> AgentEvent {
      let item = AgentEvent.Item(id: id, parent: parent, kind: kind)
      return completed ? .itemCompleted(item) : .itemStarted(item)
    }
    switch type {
    case "userMessage":
      // The session's own prompt is shown already; one it steered into a running turn
      // leaves the queue when Codex takes it, which the echoed id says.
      guard !completed, let client = item["clientId"]?.stringValue else { return [] }
      return [.queue(id: client, .started)]
    case "agentMessage":
      return [placed(.text(item["text"]?.stringValue ?? ""))]
    case "reasoning":
      let summary = (item["summary"]?.arrayValue ?? []).compactMap(\.stringValue)
      let text = summary.joined(separator: "\n\n")
      if completed {
        unplacedReasoning.remove(id)
        // An empty completion still ends one that streamed: the transcript keeps its text.
        guard placedReasoning.remove(id) != nil || !text.isEmpty else { return [] }
      } else if text.isEmpty {
        unplacedReasoning.insert(id)
        return []
      } else {
        placedReasoning.insert(id)
      }
      return [placed(.thinking(text))]
    case "commandExecution":
      let command = item["command"]?.stringValue ?? ""
      let kind = Self.kind(command: command, actions: item["commandActions"]?.arrayValue ?? [])
      var events = [
        placed(
          .tool(
            .init(id: id, name: "Shell", input: .object(["command": .string(command)]), kind: kind))
        )
      ]
      if completed {
        let status = item["status"]?.stringValue
        events.append(
          .toolResult(
            callID: id,
            .init(
              content: item["aggregatedOutput"]?.stringValue
                ?? (status == "completed" ? "" : status ?? ""),
              isError: status != "completed" || (item["exitCode"]?.intValue ?? 0) != 0)))
      }
      return events
    case "fileChange":
      let changes = item["changes"]?.arrayValue ?? []
      let edits = changes.compactMap(Self.edit)
      let kind: ToolKind = edits.first.map { .fileChange(path: $0.path, edits: edits) } ?? .other
      fileChanges[id] = kind
      var events = [
        placed(.tool(.init(id: id, name: "Edit", input: .array(changes), kind: kind)))
      ]
      if completed {
        let status = item["status"]?.stringValue
        events.append(
          .toolResult(callID: id, .init(content: status ?? "", isError: status != "completed")))
      }
      return events
    case "mcpToolCall":
      // Named by the tool it runs, the server under it (`MCPCall`); its input the arguments.
      let server = item["server"]?.stringValue ?? ""
      let tool = item["tool"]?.stringValue ?? ""
      let arguments = item["arguments"] ?? .object([:])
      let name = MCPCall.unwrap(tool: tool, arguments: arguments).tool
      var events = [
        placed(
          .tool(
            .init(
              id: id, name: name.isEmpty ? "MCP" : name, input: arguments,
              kind: .mcp(server: server, tool: tool))))
      ]
      if completed, let result = Self.mcpResult(item) {
        events.append(.toolResult(callID: id, result))
      }
      return events
    case "subAgentActivity":
      return subAgentActivity(item, id: id, completed: completed, parent: parent)
    case "collabAgentToolCall":
      return collabAgentToolCall(item, id: id, completed: completed, parent: parent)
    case "plan":
      // The plan Codex proposes in plan mode, drawn as its reply is.
      let text = item["text"]?.stringValue ?? ""
      return text.isEmpty ? [] : [placed(.text(text))]
    case "contextCompaction":
      return [
        .compaction(
          completed
            ? .finished(note: String(localized: "Conversation compacted"), at: nil) : .started)
      ]
    default:
      guard let card = Self.toolCard(type: type, item: item, completed: completed) else {
        // The rest is unverified.
        return []
      }
      var events = [
        placed(.tool(.init(id: id, name: card.name, input: card.input, kind: card.kind)))
      ]
      if let result = card.result { events.append(.toolResult(callID: id, result)) }
      return events
    }
  }

  /// A subagent's life as its parent's thread reports it (verified with codex-cli 0.177.4 on
  /// 2026-12-14): `started` when `spawn_agent` made it, its id the spawn's call id, with its
  /// thread, path (`/root/helper`) and model; `completed`, `interrupted` and `interacted`
  /// later, under ids of their own. Each comes as `item/started` then `item/completed`.
  /// The start is drawn as an agent card, the task the agent map lists; the others move it.
  private mutating func subAgentActivity(
    _ item: JSONValue, id: String, completed: Bool, parent: String?
  ) -> [AgentEvent] {
    guard let thread = item["agentThreadId"]?.stringValue else { return [] }
    let kind = item["kind"]?.stringValue
    if kind == "started" {
      let name = item["agentPath"]?.stringValue.flatMap(Self.agentName)
      let card = AgentEvent.Item(
        id: id, parent: parent,
        kind: .tool(
          .init(
            id: id, name: "Agent", input: .object(name.map { ["description": .string($0)] } ?? [:]),
            kind: .subagent(description: name))))
      var events: [AgentEvent] = [completed ? .itemCompleted(card) : .itemStarted(card)]
      guard subagents[thread] == nil else { return events }
      subagents[thread] = id
      var update = AgentTaskUpdate()
      update.isStart = true
      update.isSubagent = true
      // Spawning returns at once: the card follows the task, not its call's result.
      update.isBackgrounded = true
      update.taskID = thread
      update.description = name
      update.status = "running"
      events.append(.agentTask(callID: id, update))
      if let model = item["model"]?.stringValue {
        events.append(.subagentModel(callID: id, model: model))
      }
      return events
    }
    guard completed, let call = subagents[thread] else { return [] }
    switch kind {
    case "completed": return subagentEnded(call, status: "completed")
    case "interrupted": return subagentEnded(call, status: "stopped")
    case "interacted": return subagentRunning(call)
    default: return []
    }
  }

  /// A call one agent makes to others (spawn, send input, wait, close), as a card; with
  /// `multi_agent` V1 the spawn is the agent's own card. Each names the threads it reaches,
  /// and on completion their states, which move their tasks.
  private mutating func collabAgentToolCall(
    _ item: JSONValue, id: String, completed: Bool, parent: String?
  ) -> [AgentEvent] {
    guard var card = Self.toolCard(type: "collabAgentToolCall", item: item, completed: completed)
    else { return [] }
    let threads = (item["receiverThreadIds"]?.arrayValue ?? []).compactMap(\.stringValue)
    var tasks: [AgentEvent] = []
    // The agent's card once a thread is named: a spawn that failed made none, and keeps
    // its own result.
    if item["tool"]?.stringValue == "spawnAgent", let thread = threads.first {
      let description = item["prompt"]?.stringValue.flatMap(Self.firstLine)
      card.kind = .subagent(description: description)
      if subagents[thread] == nil {
        subagents[thread] = id
        var update = AgentTaskUpdate()
        update.isStart = true
        update.isSubagent = true
        update.isBackgrounded = true
        update.taskID = thread
        update.description = description
        update.status = "running"
        tasks.append(.agentTask(callID: id, update))
        if let model = item["model"]?.stringValue {
          tasks.append(.subagentModel(callID: id, model: model))
        }
      }
    }
    if completed, case .object(let states)? = item["agentsStates"] {
      for thread in states.keys.sorted() {
        guard let call = subagents[thread],
          let status = Self.collabStatus(states[thread]?["status"]?.stringValue)
        else { continue }
        if status == "running" {
          tasks += subagentRunning(call)
        } else {
          if let said = states[thread]?["message"]?.stringValue, !said.isEmpty {
            subagentReports[call] = said
          }
          tasks += subagentEnded(call, status: status)
        }
      }
    }
    var call = Transcript.ToolCall(id: id, name: card.name, input: card.input, kind: card.kind)
    call.isAgentMessage = ["sendMessage", "sendInput", "followupTask"].contains(
      item["tool"]?.stringValue ?? "")
    let item = AgentEvent.Item(id: id, parent: parent, kind: .tool(call))
    var events: [AgentEvent] = [completed ? .itemCompleted(item) : .itemStarted(item)]
    // The spawn's own result would end its card: its task does.
    if let result = card.result, !card.kind.isSubagent {
      events.append(.toolResult(callID: id, result))
    }
    return events + tasks
  }

  /// A notification from a subagent's own thread, which Codex sends on the parent's
  /// connection: its items nest in its card, its turns move its task, and nothing of it
  /// reaches the session's own turn. One from a thread no subagent here owns says nothing.
  public mutating func subagent(_ message: JSONValue, at time: Date?) -> [AgentEvent] {
    guard let method = message["method"]?.stringValue, let params = message["params"],
      let thread = params["threadId"]?.stringValue, let call = subagents[thread]
    else { return [] }
    switch method {
    case "turn/started":
      return subagentRunning(call)
    case "turn/completed":
      let status: String =
        switch params["turn"]?["status"]?.stringValue {
        case "failed": "failed"
        case "interrupted": "stopped"
        default: "completed"
        }
      return subagentEnded(call, status: status)
    case "item/started", "item/completed":
      let completed = method == "item/completed"
      guard let item = params["item"] else { return [] }
      switch item["type"]?.stringValue {
      // Its prompt, its thinking and its compactions stay out of the card.
      case "userMessage", "reasoning", "contextCompaction", nil: return []
      case "agentMessage":
        if completed, let text = item["text"]?.stringValue, !text.isEmpty {
          subagentReports[call] = text
        }
        // Its answer is its report, drawn under its steps once it ends: not a step too.
        if item["phase"]?.stringValue == "final_answer" { return [] }
      default:
        break
      }
      let events = self.item(item, completed: completed, parent: call)
      guard !completed,
        let name = events.lazy.compactMap({ event -> String? in
          if case .itemStarted(let started) = event, case .tool(let tool) = started.kind {
            return tool.name
          }
          return nil
        }).first
      else { return events }
      subagentToolUses[call, default: 0] += 1
      var update = AgentTaskUpdate()
      update.lastToolName = name
      update.toolUses = subagentToolUses[call]
      return events + [.agentTask(callID: call, update)]
    case "item/agentMessage/delta":
      guard let id = params["itemId"]?.stringValue, let delta = params["delta"]?.stringValue
      else { return [] }
      return [.itemDelta(id: id, .text(delta))]
    case "error":
      // Its reason, shown as its report once its failed turn ends it.
      if params["willRetry"]?.boolValue != true,
        let text = params["error"]?["message"]?.stringValue, !text.isEmpty
      {
        subagentReports[call] = text
      }
      return []
    case "thread/tokenUsage/updated":
      guard let total = params["tokenUsage"]?["total"]?["totalTokens"]?.intValue else { return [] }
      var update = AgentTaskUpdate()
      update.totalTokens = total
      return [.agentTask(callID: call, update)]
    default:
      return []
    }
  }

  private mutating func subagentRunning(_ call: String) -> [AgentEvent] {
    endedSubagents[call] = nil
    return [.agentTask(callID: call, Self.status("running"))]
  }

  /// A subagent's end: its task's status and report, and its card's result. Stopped says
  /// nothing of one that already ended.
  private mutating func subagentEnded(_ call: String, status: String) -> [AgentEvent] {
    if status == "stopped", endedSubagents[call] != nil { return [] }
    endedSubagents[call] = status
    var update = Self.status(status)
    let report = subagentReports[call]
    update.summary = report
    return [
      .agentTask(callID: call, update),
      .toolResult(callID: call, .init(content: report ?? "", isError: status == "failed")),
    ]
  }

  /// Every subagent still running, stopped.
  mutating func endUnfinishedSubagents() -> [AgentEvent] {
    Set(subagents.values).subtracting(endedSubagents.keys).sorted()
      .flatMap { subagentEnded($0, status: "stopped") }
  }

  private static func status(_ status: String) -> AgentTaskUpdate {
    var update = AgentTaskUpdate()
    update.status = status
    return update
  }

  /// A collab agent's state (`CollabAgentStatus`) as a task status; nil for one it lost.
  private static func collabStatus(_ status: String?) -> String? {
    switch status {
    case "pendingInit", "running": "running"
    case "completed": "completed"
    case "errored": "failed"
    case "interrupted", "shutdown": "stopped"
    default: nil
    }
  }

  /// `/root/helper` as `helper`: the name `spawn_agent` gave it.
  static func agentName(_ path: String) -> String? {
    path.split(separator: "/").last.map(String.init)
  }

  private static func firstLine(_ text: String) -> String? {
    text.split(whereSeparator: \.isNewline).lazy
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty }
      .map { String($0.prefix(80)) }
  }

  /// A finished `mcpToolCall`'s result: its text blocks, or its error's message. Nil while
  /// it runs.
  static func mcpResult(_ item: JSONValue) -> Transcript.ToolResult? {
    let status = item["status"]?.stringValue
    guard status != "inProgress" else { return nil }
    if let message = item["error"]?["message"]?.stringValue {
      return .init(content: message, isError: true)
    }
    let blocks = item["result"]?["content"]?.arrayValue ?? []
    let text = blocks.compactMap { block in
      block["type"]?.stringValue == "text" ? block["text"]?.stringValue : nil
    }
    .joined(separator: "\n")
    return .init(content: text, isError: status == "failed")
  }

  /// One file of a patch (verified 2026-10-07): an add's diff is the new content, an
  /// update's header-less hunks, a delete's the old content, a pure rename's the line
  /// "Moved to: <path>" and no hunks.
  static func edit(_ change: JSONValue) -> FileEdit? {
    guard let path = change["path"]?.stringValue, let diff = change["diff"]?.stringValue else {
      return nil
    }
    let kind = change["kind"]
    switch kind?["type"]?.stringValue {
    case "delete":
      return FileEdit(path: path, change: .delete(content: diff))
    case "update":
      if let target = kind?["move_path"]?.stringValue {
        let hunks =
          diff.range(of: "\n\nMoved to: ", options: .backwards).map {
            String(diff[..<$0.lowerBound])
          }
          ?? diff
        return FileEdit(path: path, change: .move(to: target, patch: hunks))
      }
      return FileEdit(path: path, change: .patch(diff))
    default:
      return FileEdit(path: path, change: .patch(diff))
    }
  }

  private func approval(method: String, id: JSONValue?, params: JSONValue) -> [AgentEvent] {
    guard let requestID = CodexRPC.ID(id)?.text else { return [] }
    let itemID = params["itemId"]?.stringValue
    var request: PermissionRequest
    if method == "item/fileChange/requestApproval" {
      request = PermissionRequest(
        toolName: "Edit", input: .object([:]), description: params["reason"]?.stringValue,
        toolUseID: itemID, kind: itemID.flatMap { fileChanges[$0] } ?? .other)
      // File changes take `acceptForSession` (types); requests list none (verified).
      request.suggestions = [CodexPolicy.acceptForSession]
    } else {
      let command = params["command"]?.stringValue ?? ""
      let kind = Self.kind(command: command, actions: params["commandActions"]?.arrayValue ?? [])
      request = PermissionRequest(
        toolName: "Shell", input: .object(["command": .string(command)]),
        description: params["reason"]?.stringValue, toolUseID: itemID, kind: kind)
      if params["availableDecisions"]?.arrayValue?.contains(.string("acceptForSession")) == true {
        request.suggestions = [CodexPolicy.acceptForSession]
      }
    }
    return [.permissionRequested(.init(requestID: requestID, request: request))]
  }

  private func userInput(id: JSONValue?, params: JSONValue) -> [AgentEvent] {
    guard let requestID = CodexRPC.ID(id)?.text else { return [] }
    let input = JSONValue.object(["questions": params["questions"] ?? .array([])])
    var request = PermissionRequest(
      toolName: "Question", displayName: String(localized: "Question"), input: input,
      description: nil, toolUseID: params["itemId"]?.stringValue, kind: .question)
    request.requiresUserInteraction = true
    return [.permissionRequested(.init(requestID: requestID, request: request))]
  }

  /// A single parsed action says what the command is for; anything else is the command,
  /// as it was asked for rather than as the shell wraps it.
  static func kind(command: String, actions: [JSONValue]) -> ToolKind {
    if actions.count == 1, let action = actions.first {
      switch action["type"]?.stringValue {
      case "read":
        if let path = action["path"]?.stringValue { return .read(path: path) }
      case "search", "listFiles":
        if let query = action["query"]?.stringValue ?? action["path"]?.stringValue {
          return .search(pattern: query)
        }
      default: break
      }
      if let asked = action["command"]?.stringValue { return .shell(command: asked) }
    }
    return .shell(command: command)
  }
}

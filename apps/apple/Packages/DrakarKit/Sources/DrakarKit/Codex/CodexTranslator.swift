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
        events.append(.prompt(prompt(item["content"]?.arrayValue ?? []), running: false))
      } else {
        events += translator.item(item, completed: true)
      }
    }
    events.append(.turnOutcome(.completed))
    return events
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

  private mutating func item(_ item: JSONValue?, completed: Bool) -> [AgentEvent] {
    guard let item, let id = item["id"]?.stringValue, let type = item["type"]?.stringValue else {
      return []
    }
    func placed(_ kind: AgentEvent.ItemKind) -> AgentEvent {
      let item = AgentEvent.Item(id: id, parent: nil, kind: kind)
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

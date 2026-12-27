import Foundation

/// A session this one started through Drakar's MCP server (`drakar_start_session`), read
/// from the call and its result in this session's own transcript: nothing on the wire names
/// the caller, and the transcript keeps the link across a relaunch.
/// (docs/superpowers/specs/2026-11-30-started-sessions-in-agent-map-design.md)
public struct StartedSession: Sendable, Equatable, Identifiable {
  public var id: String { callID }
  /// The `drakar_start_session` call.
  public var callID: String
  /// The session it started: its agent's own id.
  public var sessionID: String
  /// Its agent's raw name (`claude`, `codex`, `grok`, `agy`), when the result or the call
  /// said.
  public var agent: String?
  /// Reported at launch, available even after the tab closes.
  public var model: String?
  public var role: String?
  public var readOnly: Bool
  /// The row's title in the result, else the prompt's first line.
  public var title: String?
  /// When the result landed: a moment after the start.
  public var startedAt: Date?

  public init(
    callID: String, sessionID: String, agent: String? = nil, readOnly: Bool = false,
    title: String? = nil, startedAt: Date? = nil
  ) {
    self.callID = callID
    self.sessionID = sessionID
    self.agent = agent
    self.readOnly = readOnly
    self.title = title
    self.startedAt = startedAt
  }

  /// The tool, whatever the server is called in the agent's config (`drakar`, a gateway's
  /// `local-drakar`).
  public static let toolName = "drakar_start_session"

  public static let delegateTool = "drakar_delegate"

  /// The answer's lede, which `drakar_start_session` writes and `parse` reads back from a
  /// client that keeps the text alone.
  public static func lede(sessionID: String, folder: String) -> String {
    "Started \(sessionID) in \(folder)."
  }

  /// The session `call` started, once its result names one; nil for any other call, one
  /// still running, and a refusal.
  public static func parse(_ call: Transcript.ToolCall, at time: Date? = nil) -> StartedSession? {
    guard let start = startCall(call), let result = call.result, !result.isError else {
      return nil
    }
    let input = start.arguments
    let row = Self.row(in: result.content)
    guard let id = row?["id"]?.stringValue ?? Self.ledeID(in: result.content), !id.isEmpty
    else { return nil }
    let prompt = input["prompt"]?.stringValue.flatMap(Self.firstLine)
    var started = StartedSession(
      callID: call.id, sessionID: id,
      agent: row?["agent"]?.stringValue ?? input["agent"]?.stringValue,
      readOnly: row?["readOnly"]?.boolValue ?? input["read_only"]?.boolValue ?? false,
      title: row?["title"]?.stringValue ?? prompt, startedAt: time)
    started.model = row?["model"]?.stringValue
    if start.tool == delegateTool {
      started.role = input["role"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
    }
    return started
  }

  /// Antigravity and Grok keep their transport envelope in the transcript. Only
  /// unwrap one naming the same MCP endpoint the translator identified.
  private static func request(_ call: Transcript.ToolCall, tool: String) -> (
    tool: String, arguments: JSONValue?
  ) {
    if case .mcp(let server, _) = call.kind, let parts = MCPCall.parts(call.input),
      parts.server == server, parts.tool == tool
    {
      return MCPCall.unwrap(tool: tool, arguments: parts.arguments)
    }
    return MCPCall.unwrap(tool: tool, arguments: call.input)
  }

  /// The arguments `call` passed `drakar_start_session`, read through a gateway's call
  /// wrapper (Codex reaches Drakar through Bastion's `bastion_call_write_tool`); nil for a
  /// call to any other tool.
  private static func startCall(_ call: Transcript.ToolCall) -> (
    tool: String, arguments: JSONValue
  )? {
    guard case .mcp(_, let tool) = call.kind else { return nil }
    let inner = request(call, tool: tool)
    guard inner.tool == toolName || inner.tool == delegateTool else { return nil }
    return (inner.tool, inner.arguments ?? .object([:]))
  }

  /// Whether `transcript` holds a `drakar_start_session` call still waiting on its answer
  /// that asks for `prompt`: the session making the call Drakar is answering now, as no
  /// header on the wire names it. Read from the newest entries back, a call being their last.
  public static func isCalling(in transcript: Transcript, prompt: String) -> Bool {
    for entry in transcript.entries.reversed().prefix(Self.callScan) {
      guard case .tool(let call) = entry.kind, call.result == nil,
        case .mcp(_, let tool) = call.kind,
        request(call, tool: tool).tool == toolName,
        let input = startCall(call)?.arguments
      else { continue }
      if input["prompt"]?.stringValue == prompt { return true }
    }
    return false
  }

  /// The open `drakar_review` calls asking for `prompt` to be reviewed by `models`, or by
  /// `count` reviewers of Drakar's choice.
  public static func pendingReviews(
    in transcript: Transcript, lead: String, prompt: String, models: [String], count: Int? = nil
  ) -> [String] {
    transcript.entries.suffix(callScan).compactMap { entry in
      guard case .tool(let call) = entry.kind, call.result == nil,
        case .mcp(_, let tool) = call.kind
      else { return nil }
      let inner = request(call, tool: tool)
      guard inner.tool == "drakar_review", let input = inner.arguments,
        input["lead"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
          == lead.lowercased(),
        input["prompt"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) == prompt,
        (input["reviewers"].flatMap { $0.intValue ?? $0.stringValue.flatMap { Int($0) } }) == count,
        case let choices = input["models"]?.arrayValue ?? [], choices.count == models.count,
        zip(choices, models).allSatisfy({
          $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) == $1
        })
      else { return nil }
      return call.id
    }
  }

  static func panelMembers(_ call: Transcript.ToolCall, at time: Date) -> [StartedSession] {
    guard case .mcp(_, let tool) = call.kind,
      request(call, tool: tool).tool == "drakar_review",
      let result = call.result, !result.isError,
      let json = try? JSONValue.parse(Data(result.content.utf8)),
      let workers = json["workers"]?.arrayValue
    else { return [] }
    return workers.enumerated().compactMap { index, worker in
      guard let id = worker["session"]?.stringValue, !id.isEmpty,
        let requested = worker["requested"]?.stringValue
      else { return nil }
      var member = StartedSession(
        callID: call.id + "#review-\(index)", sessionID: id,
        agent: String(requested.prefix { $0 != "/" }), readOnly: true, startedAt: time)
      member.role = "review"
      member.model = worker["model"]?.stringValue
      return member
    }
  }

  /// Match the exact team request, including through a gateway.
  public static func pendingTeamCalls(
    in transcript: Transcript, arguments: JSONValue, waiting: Bool = false
  ) -> [String] {
    transcript.entries.suffix(callScan).compactMap { entry in
      guard case .tool(let call) = entry.kind, call.result == nil,
        case .mcp(_, let tool) = call.kind
      else { return nil }
      let inner = request(call, tool: tool)
      guard inner.tool == (waiting ? "drakar_wait" : "drakar_team"),
        inner.arguments == arguments
      else { return nil }
      return call.id
    }
  }

  /// Only a still-open structured tool call can identify a possible sender.
  public static func isSending(in transcript: Transcript, to id: String, text: String) -> Bool {
    transcript.entries.suffix(callScan).contains { entry in
      guard case .tool(let call) = entry.kind, call.result == nil,
        case .mcp(_, let tool) = call.kind
      else { return false }
      let inner = request(call, tool: tool)
      guard inner.tool == "drakar_send_message", let input = inner.arguments,
        let target = input["session"]?.stringValue,
        target == id || (target.count >= 8 && id.hasPrefix(target))
      else { return false }
      return input["text"]?.stringValue == text
    }
  }

  /// Match the pending call as well as the tab. A copied lead ID alone is insufficient.
  public static func isDelegating(
    in transcript: Transcript, lead: String, role: String, prompt: String, choice: String? = nil
  ) -> Bool {
    !pendingDelegations(in: transcript, lead: lead, role: role, prompt: prompt, choice: choice)
      .isEmpty
  }

  public static func pendingDelegations(
    in transcript: Transcript, lead: String, role: String, prompt: String, choice: String? = nil
  ) -> [String] {
    transcript.entries.suffix(callScan).compactMap { entry in
      guard case .tool(let call) = entry.kind, call.result == nil,
        case .mcp(_, let tool) = call.kind
      else { return nil }
      let inner = request(call, tool: tool)
      guard inner.tool == delegateTool, let input = inner.arguments else { return nil }
      if input["lead"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        == lead.lowercased(),
        input["role"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
          == role,
        input["choice"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) == choice,
        input["prompt"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) == prompt
      {
        return call.id
      }
      return nil
    }
  }

  /// How far back `isCalling` looks: calls made in parallel sit side by side at the end.
  static let callScan = 200

  /// The `session` object of the answer's data. Claude Code keeps only the structured
  /// content, serialized, as the result; a 2025-06-18 client gets it as a second text block
  /// after the lede.
  private static func row(in content: String) -> JSONValue? {
    var start = content.startIndex
    while let brace = content[start...].firstIndex(of: "{") {
      if let value = try? JSONValue.parse(Data(content[brace...].utf8)),
        let session = value["session"], session["id"] != nil
      {
        return session
      }
      start = content.index(after: brace)
    }
    return nil
  }

  private static func ledeID(in content: String) -> String? {
    let prefix = "Started "
    for line in content.split(whereSeparator: \.isNewline) where line.hasPrefix(prefix) {
      let rest = line.dropFirst(prefix.count)
      guard let space = rest.firstIndex(of: " "), rest[space...].hasPrefix(" in ") else {
        continue
      }
      return String(rest[..<space])
    }
    return nil
  }

  private static func firstLine(_ text: String) -> String? {
    text.split(whereSeparator: \.isNewline).lazy
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty }
      .map { String($0.prefix(80)) }
  }
}

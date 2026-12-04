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

  /// The answer's lede, which `drakar_start_session` writes and `parse` reads back from a
  /// client that keeps the text alone.
  public static func lede(sessionID: String, folder: String) -> String {
    "Started \(sessionID) in \(folder)."
  }

  /// The session `call` started, once its result names one; nil for any other call, one
  /// still running, and a refusal.
  public static func parse(_ call: Transcript.ToolCall, at time: Date? = nil) -> StartedSession? {
    guard case .mcp(_, let tool) = call.kind, tool == toolName, let result = call.result,
      !result.isError
    else { return nil }
    let row = Self.row(in: result.content)
    guard let id = row?["id"]?.stringValue ?? Self.ledeID(in: result.content), !id.isEmpty
    else { return nil }
    let prompt = call.input["prompt"]?.stringValue.flatMap(Self.firstLine)
    return StartedSession(
      callID: call.id, sessionID: id,
      agent: row?["agent"]?.stringValue ?? call.input["agent"]?.stringValue,
      readOnly: row?["readOnly"]?.boolValue ?? call.input["read_only"]?.boolValue ?? false,
      title: row?["title"]?.stringValue ?? prompt, startedAt: time)
  }

  /// Whether `transcript` holds a `drakar_start_session` call still waiting on its answer
  /// that asks for `prompt`: the session making the call Drakar is answering now, as no
  /// header on the wire names it. Read from the newest entries back, a call being their last.
  public static func isCalling(in transcript: Transcript, prompt: String) -> Bool {
    for entry in transcript.entries.reversed().prefix(Self.callScan) {
      guard case .tool(let call) = entry.kind, call.result == nil,
        case .mcp(_, let tool) = call.kind, tool == toolName
      else { continue }
      if call.input["prompt"]?.stringValue == prompt { return true }
    }
    return false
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

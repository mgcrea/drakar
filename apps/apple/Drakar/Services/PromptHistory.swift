import DrakarKit
import Foundation

/// Every prompt the person sent in a session, read from the agent's own files on this Mac:
/// what the Sessions search looks through past a row's title and last prompt.
///
/// - Claude Code: the transcript's main-thread `user` lines, not meta, compact summaries or
///   tool results.
/// - Codex: the rollout's `user` messages (and `user_message` events), less the context
///   Codex puts ahead of them.
/// - Grok Build: `chat_history.jsonl` beside the session's `summary.json`, less the
///   synthetic reminders, the prompt taken out of its `<user_query>`.
/// - Antigravity: the conversation's lines in the CLI's own `history.jsonl`, since its
///   conversation databases hold protobuf.
nonisolated enum PromptHistory {
  /// The file a summary's prompts are read from.
  static func source(of summary: SessionSummary) -> URL {
    switch summary.provider {
    case "grok":
      summary.file.deletingLastPathComponent().appending(path: "chat_history.jsonl")
    case "agy":
      summary.account.directory.appending(path: "history.jsonl")
    default:
      summary.file
    }
  }

  /// The prompts in `data`, read from `source(of: summary)`.
  static func prompts(of summary: SessionSummary, in data: Data) -> [String] {
    switch summary.provider {
    case "codex": codexPrompts(in: data)
    case "grok": grokPrompts(in: data)
    case "agy": antigravityPrompts(in: data, conversationID: summary.sessionID)
    default: claudePrompts(in: data)
    }
  }

  static func claudePrompts(in data: Data) -> [String] {
    objects(in: data, containing: "\"user\"").flatMap { json -> [String] in
      guard json["type"] as? String == "user", json["isSidechain"] as? Bool != true,
        json["isMeta"] as? Bool != true, json["isCompactSummary"] as? Bool != true,
        let message = json["message"] as? [String: Any]
      else { return [] }
      return texts(message["content"]).compactMap(typed)
    }
  }

  static func codexPrompts(in data: Data) -> [String] {
    unique(
      objects(in: data, containing: "\"user\"", "\"user_message\"").flatMap {
        json -> [String] in
        guard let payload = json["payload"] as? [String: Any] else { return [] }
        switch (json["type"] as? String, payload["type"] as? String) {
        case ("response_item", "message"):
          guard payload["role"] as? String == "user" else { return [] }
          return texts(payload["content"]).compactMap(typed)
        case ("event_msg", "user_message"):
          return [payload["message"] as? String].compactMap { $0.flatMap(typed) }
        default:
          return []
        }
      })
  }

  static func grokPrompts(in data: Data) -> [String] {
    objects(in: data, containing: "\"user\"").flatMap { json -> [String] in
      guard json["type"] as? String == "user", json["synthetic_reason"] == nil else { return [] }
      return texts(json["content"]).compactMap(typed)
    }
  }

  static func antigravityPrompts(in data: Data, conversationID: String) -> [String] {
    let id = conversationID.lowercased()
    return objects(in: data, containing: "conversationId").compactMap { json in
      guard (json["conversationId"] as? String)?.lowercased() == id else { return nil }
      return (json["display"] as? String).flatMap(typed)
    }
  }

  /// Context a host or CLI put in a user turn, never typed by the person.
  private static let hiddenPrefixes = [
    "<system-reminder>", "<environment_context>", "<user_instructions>", "<user_info>",
    "<skill>", "<task-notification>", "<local-command-stdout>", "<local-command-caveat>",
    "<ide_opened_file>", "<ide_selection>", "<browser_instruction>", "<turn_aborted>",
    "# AGENTS.md instructions", "[Request interrupted",
  ]

  /// `raw` as the person typed it, or nil when nobody did.
  static func typed(_ raw: String) -> String? {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if let query = element("user_query", in: text) { text = query }
    if let name = element("command-name", in: text) {
      let arguments = element("command-args", in: text) ?? ""
      text = arguments.isEmpty ? name : "\(name) \(arguments)"
    }
    guard !text.isEmpty, !hiddenPrefixes.contains(where: text.hasPrefix) else { return nil }
    return text
  }

  private static func element(_ name: String, in text: String) -> String? {
    guard let open = text.range(of: "<\(name)>"),
      let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex)
    else { return nil }
    return text[open.upperBound..<close.lowerBound]
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// A message's text: a string, or the text of its `text` / `input_text` blocks.
  private static func texts(_ content: Any?) -> [String] {
    if let string = content as? String { return [string] }
    return (content as? [[String: Any]] ?? []).compactMap { block in
      switch block["type"] as? String {
      case "text", "input_text": block["text"] as? String
      default: nil
      }
    }
  }

  /// The JSON objects of the lines holding one of `needles`: a line without it isn't parsed, which
  /// skips the assistant's turns and most tool output.
  private static func objects(in data: Data, containing needles: String...) -> [[String: Any]] {
    let markers = needles.map { Data($0.utf8) }
    var found: [[String: Any]] = []
    var start = data.startIndex
    while start < data.endIndex {
      let end = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
      let line = data[start..<end]
      start = end < data.endIndex ? data.index(after: end) : data.endIndex
      guard markers.contains(where: { line.range(of: $0) != nil }),
        let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
      else { continue }
      found.append(object)
    }
    return found
  }

  private static func unique(_ prompts: [String]) -> [String] {
    var seen = Set<String>()
    return prompts.filter { seen.insert($0).inserted }
  }
}

/// A row the search looks through: its own texts and the session whose prompts it adds.
nonisolated struct PromptSearchItem: Sendable {
  /// What the match is reported under.
  var key: String
  var sessionID: String?
  /// What the row already matches on: title, last prompt, subfolder.
  var texts: [String?]
  var summary: SessionSummary
}

/// Reads sessions' prompts off the main thread, each file once until it changes.
actor PromptHistoryIndex {
  static let shared = PromptHistoryIndex()

  private struct Stamp: Equatable {
    var modified: Date?
    var size: Int?
  }

  private final class CachedPrompts {
    let stamp: Stamp
    let prompts: [String]

    init(_ stamp: Stamp, _ prompts: [String]) {
      self.stamp = stamp
      self.prompts = prompts
    }
  }

  private let kept = NSCache<NSString, CachedPrompts>()

  init() {
    kept.totalCostLimit = 32 * 1024 * 1024
  }

  /// Antigravity's one history file, read once for all its conversations.
  private var keptData: [URL: (stamp: Stamp, data: Data)] = [:]

  /// The keys of `items` whose texts and prompts together hold every word of `filter`.
  /// Stops early, with what it found so far, when the task is cancelled.
  func matches(_ filter: SessionFilter, in items: [PromptSearchItem]) -> Set<String> {
    guard !filter.isEmpty else { return [] }
    var found = Set<String>()
    for item in items {
      if Task.isCancelled { break }
      let texts = item.texts + prompts(of: item.summary).map(Optional.some)
      if filter.matches(texts, sessionID: item.sessionID) { found.insert(item.key) }
    }
    return found
  }

  /// `summary`'s prompts, read again only when its file changed.
  func prompts(of summary: SessionSummary) -> [String] {
    let file = PromptHistory.source(of: summary)
    let stamp = Self.stamp(of: file)
    let key = "\(summary.provider ?? "claude"):\(summary.sessionID):\(file.path)"
    if let entry = kept.object(forKey: key as NSString), entry.stamp == stamp {
      return entry.prompts
    }
    guard let data = data(of: file, stamp: stamp, shared: summary.provider == "agy") else {
      kept.removeObject(forKey: key as NSString)
      return []
    }
    let prompts = PromptHistory.prompts(of: summary, in: data)
    let cost = prompts.reduce(1) { $0 + $1.utf8.count + 32 }
    kept.setObject(CachedPrompts(stamp, prompts), forKey: key as NSString, cost: cost)
    return prompts
  }

  private func data(of file: URL, stamp: Stamp, shared: Bool) -> Data? {
    guard shared else { return try? Data(contentsOf: file, options: .mappedIfSafe) }
    if let entry = keptData[file], entry.stamp == stamp { return entry.data }
    guard let data = try? Data(contentsOf: file) else { return nil }
    keptData[file] = (stamp, data)
    return data
  }

  private static func stamp(of file: URL) -> Stamp {
    // A summary can hold the same URL while its log grows. URL caches resource values.
    let values = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
    return Stamp(modified: values?[.modificationDate] as? Date, size: values?[.size] as? Int)
  }
}

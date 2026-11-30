import DrakarKit
import DrakarMCP
import DrakarRemote
import Foundation

/// The Mac's models as the phone reads them (spec §4.3): rows, attention and transcript
/// entries mapped to `DrakarRemote`'s own types, cut to what a phone shows.
nonisolated enum RemoteMapping {
  static func session(_ row: SessionRow) -> WireSession {
    WireSession(
      id: row.id, title: row.title, agent: WireAgent(rawValue: row.agent.rawValue) ?? .unknown,
      folder: row.folder, runner: row.runner,
      state: WireState(rawValue: row.state.rawValue) ?? .unknown, waitingFor: row.waitingFor,
      model: row.model, contextUsed: row.contextUsed, contextLimit: row.contextLimit,
      lastActivity: row.lastActivity, place: WirePlace(rawValue: row.place.rawValue) ?? .unknown,
      followedOnly: row.followedOnly, readOnly: row.readOnly, heldBy: row.heldBy,
      costUSD: row.costUSD, lastLine: row.lastLine)
  }

  static func attention(_ item: AttentionItem) -> WireAttention {
    let kind: WireAttentionKind =
      switch item.kind {
      case .permission: .permission
      case .question: .question
      case .plan: .plan
      case .elicitation: .elicitation
      case .askedInText: .askedInText
      case .offeredInText: .offeredInText
      }
    return WireAttention(
      session: session(item.session), kind: kind, text: item.text ?? item.pending.map(text(of:)),
      requestID: item.pending?.requestID, answerable: item.answerable)
  }

  /// One line for a request: the tool and what it would act on, or the server's message.
  static func text(of pending: PendingItem) -> String {
    switch pending {
    case .permission(_, let request):
      let name = request.displayName ?? request.toolName
      let target = ToolKind.other.summary(input: request.input)
      return target.isEmpty ? name : "\(name): \(String(target.prefix(200)))"
    case .elicitation(_, let elicitation):
      return "\(elicitation.serverName): \(String(elicitation.message.prefix(200)))"
    }
  }

  // MARK: - Transcripts

  /// Every entry of the main conversation and its subagents', then the queued prompts.
  static func items(of transcript: Transcript) -> [Item] {
    transcript.entries.map { item($0, running: transcript.isRunning) }
      + transcript.queuedPrompts.map {
        Item(id: "queued-\($0.uuid)", kind: .queued, text: cut($0.text))
      }
  }

  static func item(_ entry: Transcript.Entry, running: Bool) -> Item {
    let subagent = entry.parentToolUseID != nil
    switch entry.kind {
    case .prompt(let text):
      return Item(id: entry.id, kind: .prompt, text: cut(text), isSubagent: subagent)
    case .text(let text):
      return Item(id: entry.id, kind: .text, text: cut(text), isSubagent: subagent)
    case .thinking(let text):
      return Item(id: entry.id, kind: .thinking, text: cut(text), isSubagent: subagent)
    case .notice(let text):
      return Item(id: entry.id, kind: .notice, text: cut(text), isSubagent: subagent)
    case .failure(let text):
      return Item(id: entry.id, kind: .failure, text: cut(text), isSubagent: subagent)
    case .tool(let call):
      return Item(
        id: entry.id, kind: .tool, tool: tool(call, running: running), isSubagent: subagent)
    }
  }

  static func tool(_ call: Transcript.ToolCall, running: Bool) -> Tool {
    let status: Tool.Status
    if let result = call.result {
      status =
        ToolOutput.refusal(in: result) != nil ? .denied : result.isError ? .failed : .done
    } else {
      status = running ? .running : .unknown
    }
    let preview = call.result.flatMap { ToolOutput.preview(of: $0.content, lines: 12) }
    let output = preview.map { utf8Prefix($0.text, Tool.outputLimit) }
    var diff: [DrakarRemote.DiffLine]?
    var more = 0
    if case .fileChange(let path, let edits) = call.kind,
      let change = FileChange(path: path, edits: edits)
    {
      let all = change.diffs.enumerated().flatMap { index, hunk in
        (index > 0 ? [DrakarRemote.DiffLine(kind: .gap, text: "")] : []) + hunk.map(line)
      }
      diff = Array(all.prefix(Tool.diffLineLimit))
      more = max(0, all.count - Tool.diffLineLimit)
    }
    return Tool(
      kind: kind(call.kind), name: call.name,
      target: String(call.kind.summary(input: call.input).prefix(500)).nilIfEmpty, status: status,
      output: output,
      outputTruncated: (preview?.isClipped ?? false)
        || (output?.utf8.count ?? 0) < (preview?.text.utf8.count ?? 0),
      diff: diff, moreLines: more)
  }

  static func kind(_ kind: ToolKind) -> Tool.Kind {
    switch kind {
    case .shell: .shell
    case .read: .read
    case .search: .search
    case .fileChange: .fileChange
    case .web: .web
    case .subagent: .subagent
    case .question: .question
    case .planApproval: .planApproval
    case .todos: .todos
    case .mcp: .mcp
    case .other: .other
    }
  }

  static func line(_ line: DrakarRender.DiffLine) -> DrakarRemote.DiffLine {
    switch line.kind {
    case .context: DrakarRemote.DiffLine(kind: .context, text: shortLine(line.text))
    case .added: DrakarRemote.DiffLine(kind: .added, text: shortLine(line.text))
    case .removed: DrakarRemote.DiffLine(kind: .removed, text: shortLine(line.text))
    case .gap(let count): DrakarRemote.DiffLine(kind: .gap, text: "\(count)")
    }
  }

  /// How much of one diff line an item carries: a minified file is one line of megabytes.
  static let diffLineLimit = 500

  static func shortLine(_ text: String) -> String {
    text.utf8.count > diffLineLimit ? utf8Prefix(text, diffLineLimit - 3) + "…" : text
  }

  static func cut(_ text: String) -> String {
    guard text.utf8.count > Item.textLimit else { return text }
    return utf8Prefix(text, Item.textLimit - 64) + "\n\n… cut on the phone; the rest is on the Mac."
  }

  /// At most `limit` bytes of UTF-8, never splitting a character.
  static func utf8Prefix(_ text: String, _ limit: Int) -> String {
    guard text.utf8.count > limit else { return text }
    var count = 0
    var end = text.startIndex
    for index in text.indices {
      let size = text[index].utf8.count
      if count + size > limit { break }
      count += size
      end = text.index(after: index)
    }
    return String(text[..<end])
  }

  /// What moved between two lists of items: the new and changed ones, and the ids gone.
  static func changes(from old: [Item], to new: [Item]) -> (upserted: [Item], removed: [String]) {
    let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let now = Set(new.map(\.id))
    return (new.filter { before[$0.id] != $0 }, old.map(\.id).filter { !now.contains($0) })
  }
}

extension String {
  nonisolated fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}

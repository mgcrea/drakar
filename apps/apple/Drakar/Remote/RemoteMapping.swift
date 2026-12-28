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
      costUSD: row.costUSD, lastLine: row.lastLine, parentID: row.parentID, role: row.role,
      team: row.team.map(RemoteTeams.mark))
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
      // Read on the phone as an ask, never answered there.
      case .heldMessage: .askedInText
      }
    return WireAttention(
      session: session(item.session), kind: kind,
      text: item.kind == .heldMessage
        ? item.text.map { String(localized: "Message from \($0) waiting for your review") }
        : item.text ?? item.pending.map { text(of: $0) },
      // A held message's names it apart on the phone, which never answers it (`answerable`).
      requestID: item.pending.map { RequestID($0).description }
        ?? item.holdID.map { "held:\($0)" },
      noteID: item.noteID?.uuidString,
      askID: item.askID,
      answerable: item.answerable,
      pending: item.pending.map(pending))
  }

  /// The Inbox as one message carries it: each item's request whole, cut to fit `budget`
  /// bytes. Past it, the diffs go first, then the plans' text (the plan says where it is),
  /// then the ends of long commands.
  static func attention(_ items: [AttentionItem], budget: Int) -> [WireAttention] {
    var list = items.map(attention)
    func size() -> Int { (try? JSONEncoder.wire.encode(list).count) ?? 0 }
    guard size() > budget else { return list }
    for index in list.indices.reversed() {
      guard case .permission(var permission)? = list[index].pending, permission.diff != nil else {
        continue
      }
      permission.diffLinesLeft = (permission.diffLinesLeft ?? 0) + (permission.diff?.count ?? 0)
      permission.diff = nil
      list[index].pending = .permission(permission)
      if size() <= budget { return list }
    }
    for index in list.indices.reversed() {
      guard case .permission(var permission)? = list[index].pending, permission.plan != nil else {
        continue
      }
      permission.plan = String(
        localized: "This plan is too long to send with the others: read it on your Mac.")
      list[index].pending = .permission(permission)
      if size() <= budget { return list }
    }
    for index in list.indices.reversed() {
      guard case .permission(var permission)? = list[index].pending,
        let target = permission.target, line(target) != target
      else { continue }
      permission.target = line(target)
      permission.targetCut = true
      list[index].pending = .permission(permission)
      if size() <= budget { return list }
    }
    return list
  }

  /// What a request acts on, where it is one line among others: in characters, and in bytes for
  /// a text whose characters are heavy.
  static let lineLimit = 500
  static let lineByteLimit = 2_000
  static func line(_ text: String) -> String {
    let line = clipped(text, lineLimit)
    return line.utf8.count > lineByteLimit ? utf8Prefix(line, lineByteLimit - 3) + "…" : line
  }

  /// A plan's text in an Inbox item: enough to read and approve, not a whole document.
  static let planLimit = 16 * 1024
  /// A command's in a permission prompt, in bytes: whole but for a file written through the
  /// shell, since the person allows what they can read.
  static let targetLimit = 16 * 1024

  // MARK: - Pending requests

  /// What allowing `request` would let through, as the person reads it before they do: the
  /// command, the files, the URL. Of a tool this app does not know, all its arguments: which
  /// one matters is not known either.
  static func target(of request: PermissionRequest) -> String {
    switch request.kind {
    case .fileChange(let path, let edits):
      return ([path] + edits.map(\.path)).reduce(into: [String]()) { paths, path in
        if !paths.contains(path) { paths.append(path) }
      }.joined(separator: "\n")
    case .shell(let text), .read(let text), .web(let text):
      if !text.isEmpty { return text }
    default: break
    }
    guard case .object(let arguments) = request.input, !arguments.isEmpty else { return "" }
    if arguments.count == 1, let only = arguments.values.first?.stringValue { return only }
    return request.input.prettyPrinted
  }

  /// A pending request whole enough for the phone to answer it, from what MCP's
  /// `drakar_get_session` reads of it.
  static func pending(_ item: PendingItem) -> WirePending {
    switch item {
    case .permission(_, let request):
      if request.isChoice {
        return .question(
          UserQuestion.list(request.input).map { question in
            WireQuestion(
              question: question.question, header: question.header,
              options: question.options.map {
                WireQuestion.Option(label: $0.label, description: $0.description)
              },
              multiSelect: question.multiSelect)
          })
      }
      let target = target(of: request)
      let isCut = target.utf8.count > targetLimit
      var permission = WirePermission(
        tool: request.displayName ?? request.toolName,
        target: (isCut ? utf8Prefix(target, targetLimit - 3) + "…" : target).nilIfEmpty,
        targetCut: isCut,
        suggestions: AlwaysOffer.offered(request).map {
          WirePermission.Suggestion(id: $0.id, label: PermissionSheet.title($0, for: request))
        },
        isPlan: request.isPlan, isFolderTrust: request.isFolderTrust)
      if request.isPlan {
        permission.plan = PlanApproval.plan(request.input).map { plan in
          plan.utf8.count > planLimit
            ? utf8Prefix(plan, planLimit - 64) + "\n\n… the rest of the plan is on your Mac."
            : plan
        }
      }
      if case .fileChange(let path, let edits) = request.kind {
        (permission.diff, permission.diffLinesLeft) = diff(path: path, edits: edits)
      }
      return .permission(permission)
    case .elicitation(_, let elicitation):
      return .form(form(elicitation))
    }
  }

  static func form(_ elicitation: Elicitation) -> WireForm {
    let server = elicitation.serverLabel
    let message = utf8Prefix(elicitation.message, 4096)
    switch elicitation.content {
    case .form(let form):
      let initial = form.initialInputs
      return WireForm(
        server: server, message: message,
        fields: form.fields.map { field($0, initial: initial[$0.key]) })
    case .url(let url):
      return WireForm(server: server, message: message, link: url.absoluteString)
    case .nonWebLink(let link):
      return WireForm(server: server, message: message, link: link)
    case .unsupported:
      return WireForm(server: server, message: message, unsupported: true)
    }
  }

  static func field(_ field: ElicitationField, initial: ElicitationInput?) -> WireFormField {
    let kind: WireFormField.Kind
    var options: [ElicitationField.Option] = []
    switch field.kind {
    case .text: kind = .text
    case .number(let isInteger, _, _): kind = isInteger ? .integer : .number
    case .flag: kind = .flag
    case .choice(let choices):
      kind = .choice
      options = choices
    case .choices(let choices, _, _):
      kind = .choices
      options = choices
    }
    return WireFormField(
      key: field.key, title: field.title, description: field.description, kind: kind,
      options: options.map { WireFormField.Option(value: $0.value, title: $0.title) },
      isRequired: field.isRequired, isSecret: field.isSecret,
      initial: initial.map { value($0, among: options) })
  }

  /// An input as the wire carries it: picks in the options' order.
  static func value(_ input: ElicitationInput, among options: [ElicitationField.Option])
    -> FormValue
  {
    switch input {
    case .text(let text): .text(text)
    case .flag(let flag): .flag(flag)
    case .picks(let picks): .picks(options.map(\.value).filter(picks.contains))
    }
  }

  /// A wire value as the Mac's form card holds it.
  static func input(_ value: FormValue) -> ElicitationInput {
    switch value {
    case .text(let text): .text(text)
    case .flag(let flag): .flag(flag)
    case .picks(let picks): .picks(Set(picks))
    }
  }

  /// One line for a request: the tool and what it would act on, cut short, or the
  /// server's message.
  static func text(of pending: PendingItem) -> String {
    switch pending {
    case .permission(_, let request) where request.isPlan:
      // The plan's first line, its title in Claude's plans.
      let first = PlanApproval.plan(request.input)?.split(separator: "\n").first.map {
        $0.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
      }
      return first.map { clipped($0, 200) } ?? String(localized: "A plan to approve")
    case .permission(_, let request) where request.isChoice:
      // The question asked, not the tool's name, which `summary` would give: it reads no array.
      let questions = UserQuestion.list(request.input)
      guard let first = questions.first else { return String(localized: "A question for you") }
      let text = clipped(first.question, 200)
      return questions.count > 1
        ? String(localized: "\(text) and \(questions.count - 1) more") : text
    case .permission(_, let request):
      let name = request.displayName ?? request.toolName
      let target = request.kind.summary(input: request.input)
      return target.isEmpty ? name : "\(name): \(line(target))"
    case .elicitation(_, let elicitation):
      return "\(elicitation.serverName): \(clipped(elicitation.message, 200))"
    }
  }

  // MARK: - Notifications

  /// The alert `notice` makes for `device` (phase 3 plan, Decisions): what it says, and the
  /// actions this Mac would take from that phone, so the phone offers no button it would
  /// refuse. A background or elsewhere session's item opens the app only.
  static func alert(
    for notice: Notice, device: PairedDevice, inboxCount: Int, sent: Date = Date()
  ) -> PushAlert {
    let row = notice.session
    let project = URL(fileURLWithPath: row.folder).lastPathComponent
    // Sending to it from the phone takes it as the window's own composer would.
    let reachable = row.place == .window && !row.followedOnly
    switch notice {
    case .turnEnd(_, let offer):
      return PushAlert(
        kind: .turnEnd, sessionID: row.id, askID: offer?.askID, project: project,
        title: row.title ?? "",
        body: offer?.text ?? row.lastLine ?? String(localized: "Finished its turn."),
        actions: reachable && device.sendsWork ? [.reply] : [], inboxCount: inboxCount,
        sent: sent)
    case .item(let item):
      var actions: [PushAlert.Action] = []
      var question: String?
      if item.answerable, case .permission(_, let request)? = item.pending {
        switch item.kind {
        case .permission where !request.isChoice && !request.isFolderTrust && !request.isPlan:
          if device.answersPermissions { actions = [.allow, .deny] }
        case .question:
          // A Reply answers one question, as typed text: the question must take it.
          let questions = UserQuestion.list(request.input)
          if questions.count == 1, let only = questions.first, only.allowsOther, !only.isSecret {
            actions = [.reply]
            question = only.question
          }
        default: break
        }
      }
      if item.kind == .askedInText, reachable, device.sendsWork { actions = [.reply] }
      return PushAlert(
        kind: kind(item.kind), sessionID: row.id,
        requestID: item.pending.map { RequestID($0).description }, question: question,
        noteID: item.noteID?.uuidString, askID: item.askID,
        project: project, title: row.title ?? "", body: body(of: item), actions: actions,
        inboxCount: inboxCount, sent: sent)
    }
  }

  static func kind(_ kind: AttentionKind) -> PushAlert.Kind {
    switch kind {
    case .permission: .permission
    case .question: .question
    case .plan: .plan
    case .elicitation: .form
    case .askedInText: .ask
    case .offeredInText: .offer
    case .heldMessage: .ask
    }
  }

  /// An alert's body: the request in one line, the plan's notice, the form's message, the
  /// ask's text; for an item with no request at hand (a background session's), what its row
  /// says it waits for.
  static func body(of item: AttentionItem) -> String {
    switch (item.kind, item.pending) {
    case (.plan, _):
      return String(localized: "Plan ready to review")
    case (_, .elicitation(_, let elicitation)?):
      return elicitation.message
    case (.permission, .permission(_, let request)?) where !request.isChoice:
      // Whole: `PushAlert` cuts it, and takes Allow and Deny off a command it cut.
      let target = target(of: request)
      let name = request.displayName ?? request.toolName
      return target.isEmpty ? name : "\(name): \(target)"
    case (_, let pending?):
      return text(of: pending)
    case (.heldMessage, nil):
      return String(
        localized: "Message from \(item.text ?? "another session") waiting for your review")
    case (_, nil):
      if let text = item.text ?? item.session.waitingFor, !text.isEmpty { return text }
      return switch item.kind {
      case .permission: String(localized: "Wants a permission")
      case .question: String(localized: "Has a question")
      case .plan: String(localized: "Plan ready to review")
      case .elicitation: String(localized: "An MCP server needs an answer")
      case .askedInText: String(localized: "Asked you something")
      case .offeredInText: String(localized: "Offered to do more")
      case .heldMessage: String(localized: "A message from another session waits for your review")
      }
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
    if case .fileChange(let path, let edits) = call.kind {
      (diff, more) = self.diff(path: path, edits: edits)
    }
    return Tool(
      kind: kind(call.kind), name: call.name,
      target: clipped(call.kind.summary(input: call.input), 500).nilIfEmpty, status: status,
      output: output,
      outputTruncated: (preview?.isClipped ?? false)
        || (output?.utf8.count ?? 0) < (preview?.text.utf8.count ?? 0),
      diff: diff, moreLines: more)
  }

  /// An edit's lines, capped at `Tool.diffLineLimit`, and how many the cap left out.
  static func diff(path: String, edits: [FileEdit]) -> ([DrakarRemote.DiffLine]?, Int) {
    guard let change = FileChange(path: path, edits: edits) else { return (nil, 0) }
    let all = change.diffs.enumerated().flatMap { index, hunk in
      (index > 0 ? [DrakarRemote.DiffLine(kind: .gap, text: "")] : []) + hunk.map(line)
    }
    return (Array(all.prefix(Tool.diffLineLimit)), max(0, all.count - Tool.diffLineLimit))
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

  /// At most `limit` characters, ending in "…" when it cut, so the phone shows that the
  /// rest is on the Mac.
  static func clipped(_ text: String, _ limit: Int) -> String {
    text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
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

import DrakarKit
import DrakarMCP
import Foundation

// How each place a session is found in becomes a `SessionRow` and its `AttentionItem`s: a
// window's `ProjectSession`, a process a session host holds with no window (its `SessionMeta`),
// and a summary the monitor read of a transcript. One vocabulary for all of them (spec §3).

@MainActor
extension SessionMCPSource {
  // MARK: - Windows

  /// A window's row. One that only follows a session another process runs (a terminal's,
  /// VS Code's: one of the window's Elsewhere rows) is `elsewhere`, and reads as that
  /// process's registry says, as the session's banner does. One another Drakar holds stays
  /// the window's, read-only. `leads`: `Project.leadsWithWorkers`, read once for many rows.
  func windowRow(
    _ item: ProjectSession, in project: Project, summary: SessionSummary?,
    leads: Set<UUID>? = nil
  ) -> SessionRow {
    let session = item.session
    let id = item.listedID ?? ""
    let gauge = item.gauge(
      accountModel: session.resuming.flatMap { monitor.accountModel(for: $0.account) })
    var row = SessionRow(
      id: id, title: item.knownTitle, agent: Self.mcpAgent(session.agent),
      folder: ProjectPath.normalize(project.folder),
      cwd: Self.cwd(session.folder, apartFrom: project.folder), runner: project.runnerName,
      state: Self.state(of: session),
      waitingFor: item.waitingFor ?? item.teammateAsk ?? item.closingAsk?.text,
      model: session.runningModel ?? item.preview?.modelID, contextUsed: gauge?.used,
      contextLimit: gauge?.window.limit, lastActivity: item.lastActivity, place: .window,
      followedOnly: session.isReadOnly || session.heldElsewhere != nil,
      readOnly: session.readsOnly, costUSD: session.status.costUSD,
      lastLine: Self.lastLine(of: session.transcript))
    if session.heldElsewhere != nil {
      row.heldBy = session.belongsTo ?? "another Drakar window"
    } else if session.isReadOnly {
      row.place = .elsewhere
      row.heldBy = summary.map { monitor.host(of: $0, excluding: project) } ?? "another app"
    }
    // Not under a parent that shares its id with another tab (a fork before its first turn):
    // the list keeps one of the two, and the child would fold under the wrong one.
    if let (parent, role) = project.foldParent(of: item), let parentID = parent.sessionID,
      !project.sessions.contains(where: { $0 !== parent && $0.sessionID == parentID })
    {
      row.parentID = parentID
      row.role = role
    }
    row.team = teamMark(of: item, in: project, leads: leads)
    if item.workerRole != nil {
      // Its process stops and another starts: its task stops for neither. Nor for the moment
      // between its last background task and the turn end that asks who goes on.
      let isLimited = item.turnEndAwaitsTasks && session.status.usageLimit != nil
      if item.isContinuing || isLimited, row.state == .idle || row.state == .ended {
        row.state = .working
      }
      row.replaces = item.continuation.replaced.filter { $0 != id }
      row.continued = item.continuation.steps
      row.notContinued = item.continuation.refusal
    }
    if let followed = Self.followed(item, summary: summary) {
      row.state = Self.state(of: followed.live)
      let dismissed = item.dismissedAsk ?? project.dismissedElsewhere[id]
      row.waitingFor = level(of: followed, dismissed: dismissed)?.wants(of: followed)
    }
    return row
  }

  /// `folder` as a row's cwd: nil when it is the project's own.
  static func cwd(_ folder: URL, apartFrom project: URL) -> String? {
    let path = ProjectPath.normalize(folder)
    return path == ProjectPath.normalize(project) ? nil : path
  }

  /// The first line of the last text the agent wrote in the main conversation, not a
  /// subagent's: what a row shows under its title. A refusal after it (a usage limit) says
  /// why the session stopped instead.
  static func lastLine(of transcript: Transcript) -> String? {
    for entry in transcript.entries.reversed() where entry.parentToolUseID == nil {
      if case .failure(let text) = entry.kind, entry.apiError != nil {
        return SessionRow.lastLine(of: text)
      }
      if case .text(let text) = entry.kind, let line = SessionRow.lastLine(of: text) {
        return line
      }
    }
    return nil
  }

  static func mcpAgent(_ kind: AgentKind) -> Agent {
    switch kind {
    case .claude: .claude
    case .codex: .codex
    case .grok: .grok
    case .agy: .agy
    }
  }

  /// A window's session folded into the one vocabulary: a connection lost or a process out
  /// of reach before what the transcript says, then no process at all, then waiting on the
  /// person, then a turn. Ended is a started session with no process that none is being
  /// taken back for: End Session's tab, or one shown from its history until its next prompt.
  static func state(of session: AgentSession) -> SessionState {
    if session.isReconnecting { return .reconnecting }
    if session.isOutOfReach || session.isGoneOnRunner { return .unreachable }
    if session.isStarted, !session.isProcessRunning, !session.waitsForHost { return .ended }
    if session.status.isWaitingOnPerson { return .waiting }
    if session.status.isWorking { return .working }
    return .idle
  }

  /// The summary of the process a read-only row follows, while the registry has it open.
  /// Not one another Drakar holds (`heldElsewhere`), which no registry lists as another app.
  static func followed(_ item: ProjectSession, summary: SessionSummary?) -> SessionSummary? {
    guard item.session.isReadOnly, item.session.heldElsewhere == nil, let summary,
      summary.live != nil
    else { return nil }
    return summary
  }

  /// What a window's session waits on, permissions before MCP servers' questions, each in
  /// arrival order.
  static func pending(of item: ProjectSession) -> [PendingItem] {
    let status = item.session.status
    return status.pendingPermissions.map {
      PendingItem.permission(requestID: $0.requestID, request: $0.request)
    }
      + status.pendingElicitations.map {
        PendingItem.elicitation(requestID: $0.requestID, elicitation: $0.elicitation)
      }
  }

  /// One item per request a window's session waits on; with none, the ask its turn ended on.
  static func attentionItems(of item: ProjectSession, row: SessionRow) -> [AttentionItem] {
    let waiting = pending(of: item).map {
      AttentionItem(session: row, kind: Self.kind(of: $0), pending: $0)
    }
    // A held message holds up no turn: the ask the turn ended on stands beside it.
    let held = item.session.status.pendingPeerMessages.map {
      AttentionItem(session: row, kind: .heldMessage, text: $0.sender, holdID: $0.holdID)
    }
    if waiting.isEmpty, let ask = item.asksForPerson.first {
      return [AttentionItem(session: row, kind: .askedInText, text: ask.asked, noteID: ask.id)]
        + held
    }
    guard waiting.isEmpty, let ask = item.closingAsk else { return waiting + held }
    let kind: AttentionKind = ask.kind == .question ? .askedInText : .offeredInText
    return [AttentionItem(session: row, kind: kind, text: ask.text, askID: item.closingAskID)]
      + held
  }

  /// An `AskUserQuestion` is a question, `ExitPlanMode` a plan, any other tool a permission.
  static func kind(of pending: PendingItem) -> AttentionKind {
    switch pending {
    case .permission(_, let request):
      request.isChoice ? .question : request.isPlan ? .plan : .permission
    case .elicitation: .elicitation
    }
  }

  // MARK: - The session hosts

  /// A process a session host holds with no window, and what its row was made from.
  @MainActor struct Background {
    var row: SessionRow
    var meta: SessionMeta
    /// The session host's id for the process, which taking it back names.
    var hostID: String
    /// The runner whose host holds it (`RunnerSettings.id`); nil for this Mac's.
    var runnerID: String?

    /// What it resumes or was saved as, which names its transcript and account.
    private var target: ResumeTarget? { meta.savedTarget ?? meta.start.resuming }

    /// Its Claude Code transcript on this Mac, when its meta names one.
    var transcriptFile: URL? {
      guard row.runner == nil, meta.agent == .claude, let target, !target.file.isEmpty else {
        return nil
      }
      return target.transcriptFile
    }

    /// The account it runs under, for this Mac's Claude Code sessions.
    var accountFolder: String? {
      guard row.runner == nil, meta.agent == .claude else { return nil }
      return target?.accountDirectory ?? meta.accountPick?.directory.path(percentEncoded: false)
    }
  }

  /// The processes `held` lists that run with no app attached and are this Mac's to take
  /// (`SessionMeta.mayBeTaken`, as Home counts them), once each by session id, none of
  /// `listed`. A process with no session id yet is none. `runner`: the runner's name for its
  /// host's, nil for this Mac's, whose `live` registry says busy or waiting; a runner's have
  /// no registry here, and read as idle.
  static func backgroundRows(
    _ held: [HeldProcess], runner: String?, live: [LiveSession], excluding listed: Set<String>,
    summary summaryOf: (String) -> SessionSummary? = { _ in nil },
    accountModel: (ClaudeAccount) -> String? = { _ in nil }
  ) -> [Background] {
    let registry = Dictionary(live.map { ($0.sessionID, $0) }, uniquingKeysWith: { a, _ in a })
    var seen = listed
    var rows: [Background] = []
    for process in held where process.running && process.attachedApp == nil {
      guard let meta = try? JSONDecoder().decode(SessionMeta.self, from: process.meta),
        meta.mayBeTaken(by: ThisMac.name, onRunner: runner != nil),
        let id = meta.sessionID, seen.insert(id).inserted
      else { continue }
      let summary = runner == nil ? summaryOf(id) : nil
      let live = runner == nil ? registry[id] : nil
      let gauge = summary.flatMap { Self.gauge(of: $0, accountModel: accountModel($0.account)) }
      let state = Self.state(of: live)
      let row = SessionRow(
        id: id, title: meta.name ?? summary.flatMap(Self.title(of:)),
        agent: Self.mcpAgent(meta.agent),
        folder: ProjectPath.normalize(meta.windowFolder),
        cwd: Self.cwd(meta.start.folder, apartFrom: URL(filePath: meta.windowFolder)),
        runner: runner, state: state,
        waitingFor: state == .waiting ? live?.waitingFor : nil,
        model: meta.modelPick ?? summary?.modelID, contextUsed: gauge?.used,
        contextLimit: gauge?.window.limit,
        lastActivity: live?.updatedAt ?? summary?.modified, place: .background,
        readOnly: meta.start.readsOnly == true,
        lastLine: summary?.closingAsk.flatMap { SessionRow.lastLine(of: $0.text) })
      rows.append(Background(row: row, meta: meta, hostID: process.id))
    }
    return rows
  }

  // MARK: - The monitor

  /// A session live in another process: read-only, where it runs, in the state its registry
  /// says, wanting what its level says.
  func elsewhereRow(
    _ summary: SessionSummary, dismissed: String?, among owners: ProjectPath.Owners
  ) -> SessionRow {
    var row = endedRow(summary, among: owners)
    row.state = Self.state(of: summary.live)
    row.waitingFor = level(of: summary, dismissed: dismissed)?.wants(of: summary)
    row.lastActivity = summary.live?.updatedAt.map { max($0, summary.modified) } ?? summary.modified
    row.followedOnly = true
    row.heldBy = monitor.host(of: summary)
    return row
  }

  /// A session no process has open, from its transcript's summary, under the project that
  /// owns its folder, found among `owners` (`OpenSessions.owners()`).
  func endedRow(_ summary: SessionSummary, among owners: ProjectPath.Owners) -> SessionRow {
    let gauge = Self.gauge(of: summary, accountModel: monitor.accountModel(for: summary.account))
    return SessionRow(
      id: summary.sessionID, title: Self.title(of: summary), agent: .claude,
      folder: summary.cwd.map { openSessions.ownerFolder(forCwd: $0, among: owners) } ?? "",
      state: .ended, model: summary.modelID ?? summary.context?.modelID, contextUsed: gauge?.used,
      contextLimit: gauge?.window.limit, lastActivity: summary.modified, place: .elsewhere,
      lastLine: summary.closingAsk.flatMap { SessionRow.lastLine(of: $0.text) })
  }

  /// How much a session elsewhere wants the person, as its window's sidebar and the Dock say.
  func level(of summary: SessionSummary, dismissed: String?) -> Urgency? {
    Urgency.of(summary, recognisesAsks: AttentionChoice.recognisesAsks, dismissed: dismissed)
  }

  /// The asks dismissed in each open window for the sessions it lists elsewhere.
  func dismissedElsewhere() -> [String: String] {
    openSessions.projects.values.reduce(into: [:]) { all, project in
      all.merge(project.dismissedElsewhere) { first, _ in first }
    }
  }

  /// A session elsewhere at `level`: nothing to answer here, only what it wants.
  static func elsewhereItem(
    _ summary: SessionSummary, level: Urgency?, row: SessionRow
  ) -> AttentionItem? {
    switch level {
    case .permission: AttentionItem(session: row, kind: .permission)
    case .choice: AttentionItem(session: row, kind: .question)
    case .question: AttentionItem(session: row, kind: .askedInText, text: summary.closingAsk?.text)
    case .offer: AttentionItem(session: row, kind: .offeredInText, text: summary.closingAsk?.text)
    case nil: nil
    }
  }

  static func state(of live: LiveSession?) -> SessionState {
    switch live?.status {
    case "busy": .working
    case "waiting": .waiting
    default: .idle
    }
  }

  static func title(of summary: SessionSummary) -> String? {
    summary.title ?? summary.lastPrompt.map { String($0.prefix(80)) }
  }

  static func gauge(of summary: SessionSummary, accountModel: String?) -> ContextGauge? {
    ContextGauge.make(
      usage: summary.context?.usage, reportedLimit: nil, initModelID: nil,
      attachmentModelID: summary.modelID, accountModelID: accountModel,
      messageModelID: summary.context?.modelID)
  }

  // MARK: - Order

  /// Most urgent first, Drakar's `Urgency` order (permission, choice, question, offer); in the
  /// order found within a level.
  static func mostUrgentFirst(_ items: [AttentionItem]) -> [AttentionItem] {
    items.enumerated().sorted { lhs, rhs in
      let (left, right) = (urgency(of: lhs.element.kind), urgency(of: rhs.element.kind))
      return left != right ? left > right : lhs.offset < rhs.offset
    }.map(\.element)
  }

  /// The level each kind stands at: an MCP server's question blocks its tool as a permission
  /// does (`ProjectSession.urgency`), and a plan waits as a choice.
  static func urgency(of kind: AttentionKind) -> Urgency {
    switch kind {
    case .permission, .elicitation: .permission
    case .question, .plan: .choice
    case .askedInText: .question
    case .offeredInText: .offer
    case .heldMessage: .permission
    }
  }
}

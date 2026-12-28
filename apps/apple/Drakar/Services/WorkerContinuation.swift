import DrakarKit
import DrakarMCP
import Foundation

/// How a team's worker went on past the usage limits it met: on another account, or with
/// another of its role's choices in the same tab (`Project.continueLimited`).
struct WorkerContinuation: Equatable {
  /// The session ids it had before others took over, oldest first: its lead goes on waiting
  /// on the first.
  var replaced: [String] = []
  /// What stopped it and who went on, a sentence for each time, for its lead.
  var steps: [String] = []
  enum Phase { case none, switching, working }
  /// `switching`: its task is between two processes, and a prompt from anyone else calls that
  /// off. `working`: in the hands of the one that took it over.
  var phase = Phase.none
  var isRunning: Bool { phase != .none }
  /// The limit already acted on (`usageLimitEntryID`): a transcript shows it until a reply,
  /// so a turn that fails or is interrupted before one would seem to have met it again.
  var handledLimit: String?
  /// Why nobody could go on with it.
  var refusal: String?
  /// Each choice is given a task once, and each account the same conversation once: a choice
  /// of another model may still run on an account whose limit is not its own.
  var triedChoices: Set<String> = []
  var triedAccounts: Set<String> = []

  /// Another task, or this one done: what it met says nothing of the next.
  mutating func startOver() {
    phase = .none
    refusal = nil
    triedChoices = []
    triedAccounts = []
  }
}

/// A usage limit a session met.
struct MetLimit {
  let agent: AgentKind
  var model: String?
  /// `ClaudeAccount.key`, for Claude Code.
  var account: String?
  let note: APIErrorNote
  /// Nil when the tab does not say.
  var date: Date?

  /// One with no reset is believed ten minutes.
  func holds(at now: Date) -> Bool {
    note.isLimit(at: now)
      && (note.resetsAt != nil || date.map { now.timeIntervalSince($0) < 600 } ?? false)
  }

  /// The one `tab`'s newest request was refused by; nil for a session that met none.
  init?(_ tab: ProjectSession, at date: Date? = nil) {
    let session = tab.session
    guard let note = session.status.usageLimit else { return nil }
    // On another account since, with no reply yet: the limit is not that account's.
    if tab.continuation.phase == .working, tab.hasHandledLimit { return nil }
    self.note = note
    self.date = date ?? tab.activityDate
    agent = session.agent
    model = session.runningModel ?? session.pickedModel
    account = session.effectiveAccount?.key
  }
}

extension ProjectSession {
  /// The limit its transcript shows was acted on already (`WorkerContinuation.handledLimit`).
  fileprivate var hasHandledLimit: Bool {
    continuation.handledLimit != nil
      && continuation.handledLimit == session.status.usageLimitEntryID
  }
}

extension TeamWorker {
  /// The choice `name` writes as `agent/model`.
  init?(reviewName name: String) {
    let parts = name.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, let agent = AgentKind(rawValue: String(parts[0])) else { return nil }
    self.init(agent: agent, model: parts[1] == "default" ? "" : String(parts[1]))
  }
}

extension Project {
  /// Goes on with the task of a worker whose turn a usage limit ended, while its lead is still
  /// at work: on another of the Claude accounts Drakar may use, in the same conversation, else
  /// with the next of its role's choices, in the same tab. True when it does: the turn's end is
  /// then not the task's. False leaves the worker to its lead, `continuation.refusal` saying
  /// why nobody could.
  func continueLimited(_ item: ProjectSession) -> Bool {
    guard item.workerRole != nil else { return false }
    let status = item.session.status
    guard let limit = status.usageLimit, limit.isLimit(at: .now) else {
      item.continuation.startOver()
      return false
    }
    item.continuation.phase = .none
    guard item.continuation.refusal == nil, !item.hasHandledLimit,
      status.turnEnd != .interrupted
    else { return false }
    // Tasks it left running end first: this is asked again then.
    guard status.backgroundWork.isEmpty, item.sessionID != nil,
      let role = item.workerRole, let lead = leadAtWork(of: item),
      let team = teamStore.teams.first(where: { $0.id == item.delegatedTeam }),
      team.continuesLimited, let choices = team.worker(for: role)
    else { return false }
    item.continuation.handledLimit = status.usageLimitEntryID
    if let reason = keepsFromContinuing(item, lead: lead) {
      item.continuation.refusal = refusal([reason], limit: limit, item: item)
      return false
    }
    switch nextRoute(for: item, among: choices) {
    case .failure(let blocked):
      item.continuation.refusal = refusal(blocked.reasons, limit: limit, item: item)
      return false
    case .success(let next):
      if let met = MetLimit(item, at: .now) { openSessions.note(met) }
      item.continuation.phase = .switching
      // Said at once: another reviewer out of usage meanwhile must not take the same agent.
      if !next.isSameSession, let (panel, index) = item.panelSeat {
        panel.give(index, to: next.route.worker)
      }
      Task {
        if next.isSameSession {
          await moveAccount(of: item, to: next.route, limit: limit)
        } else {
          await handOver(item, to: next.route, limit: limit)
        }
      }
      return true
    }
  }

  /// The process that took over, or was about to, is gone or never started.
  func continuationFailed(_ item: ProjectSession) {
    guard item.isContinuing else { return }
    item.continuation.phase = .none
    item.continuation.refusal =
      switch item.session.phase {
      case .failed(let reason): "\(item.session.agent.name) could not start: \(reason)"
      default: "\(item.session.agent.name) stopped before it finished."
      }
  }

  private func leadAtWork(of item: ProjectSession) -> ProjectSession? {
    sessions.first { $0.memberID == item.teamLeadTab && $0.session.isAtWork }
  }

  private func keepsFromContinuing(_ item: ProjectSession, lead: ProjectSession) -> String? {
    let session = item.session
    if item.isPersons || item.heldResume != nil { return "The person wrote to this worker." }
    if session.isOnRunner || session.isReadOnly || session.isMoving || session.isReconnecting
      || session.waitsForHost || session.isOutOfReach
    {
      return "Drakar can't stop its process from here."
    }
    if session.status.isWaitingOnPerson || session.status.unansweredQuestion != nil
      || lead.teamActivity.needsWorker(item.memberID)
    {
      return "A question to or from it has no answer yet."
    }
    if !session.transcript.queuedPrompts.isEmpty { return "It has messages queued." }
    if !EntitlementMonitor.allowsWorkNow { return LockedComposerCard.refusal }
    return nil
  }

  /// What the lead reads when it is left with a limited worker: why, when the limit lifts, and
  /// what is half done.
  private func refusal(_ reasons: [String], limit: APIErrorNote, item: ProjectSession) -> String {
    var lines = ["\(limit.title)."] + reasons
    if let reset = limit.resetsAt {
      lines.append("It lifts in \(UsageCountdown.text(from: .now, to: reset)).")
    }
    if !item.session.readsOnly {
      let paths = footprint(of: item).paths
      lines.append(
        paths.isEmpty
          ? "It recorded no file edits, but shell commands may have made some."
          : "Files it edited, maybe not finished: \(Self.listed(paths)).")
    }
    return lines.joined(separator: " ")
  }

  private static func listed(_ paths: [String]) -> String {
    paths.prefix(40).joined(separator: ", ")
      + (paths.count > 40 ? " and \(paths.count - 40) more" : "")
  }

  // MARK: - Who goes on

  private struct Next {
    let route: WorkerRoute
    let isSameSession: Bool
  }

  private struct Blocked: Error {
    var reasons: [String]
  }

  /// The same conversation on another account first, then the role's other choices in their
  /// order. One on pace to run out only when no other is left.
  private func nextRoute(for item: ProjectSession, among role: TeamWorker) -> Result<Next, Blocked>
  {
    let choices = [role] + role.fallbacks
    let agent = item.session.agent
    let current =
      item.workerChoice ?? choices.first { $0.agent == agent }?.reviewName
      ?? TeamWorker(agent: agent).reviewName
    item.continuation.triedChoices.insert(current)
    let router = workerRouter(item.session.folder)
    var sparing: Next?
    var reasons: [String] = []
    func take(_ verdict: WorkerRouter.Verdict, _ name: String, isSameSession: Bool) -> Next? {
      switch verdict {
      case .ready(let route): return Next(route: route, isSameSession: isSameSession)
      case .sparing(let route, _):
        sparing = sparing ?? Next(route: route, isSameSession: isSameSession)
      case .blocked(let why): reasons.append("\(name): \(why)")
      }
      return nil
    }

    if agent == .claude, SessionMoves.candidate(for: item) != nil,
      let account = item.session.effectiveAccount,
      let choice = TeamWorker(reviewName: current)
    {
      item.continuation.triedAccounts.insert(account.key)
      let verdict = router.judge(choice, excluding: item.continuation.triedAccounts)
      // No account of its own: the folder's, which is the one that ran out.
      if verdict.route == nil || verdict.route?.account != nil,
        let next = take(verdict, current, isSameSession: true)
      {
        return .success(next)
      }
    }
    let onPanel = item.panelSeat.map { $0.0.agents(besides: $0.1) } ?? []
    var seen = item.continuation.triedChoices
    for choice in choices where seen.insert(choice.reviewName).inserted {
      if onPanel.contains(choice.agent) {
        reasons.append("\(choice.reviewName): already reviews in this panel.")
      } else if let next = take(router.judge(choice), choice.reviewName, isSameSession: false) {
        return .success(next)
      }
    }
    if let sparing { return .success(sparing) }
    if choices.count == 1 { reasons.append("This role has no other choice.") }
    return .failure(Blocked(reasons: reasons))
  }

  // MARK: - Going on

  /// Whether `item`'s task is still to go on, after a wait: not ended, closed, or left by its
  /// lead meanwhile.
  private func stillContinues(_ item: ProjectSession) -> Bool {
    !isStopped && item.continuation.phase == .switching && sessions.contains { $0 === item }
  }

  /// Its turn's end is its task's after all, or the next choice's turn to try.
  private func resumeTurnEnd(of item: ProjectSession, because reason: String? = nil) {
    if let (panel, index) = item.panelSeat {
      panel.give(index, to: item.workerChoice.flatMap(TeamWorker.init(reviewName:)))
    }
    guard stillContinues(item) else { return }
    item.continuation.phase = .none
    item.continuation.handledLimit = nil
    if let reason, let limit = item.session.status.usageLimit {
      item.continuation.refusal = refusal([reason], limit: limit, item: item)
    }
    turnEnded(item)
  }

  private func moveAccount(of item: ProjectSession, to route: WorkerRoute, limit: APIErrorNote)
    async
  {
    guard let account = route.account else { return resumeTurnEnd(of: item) }
    item.continuation.triedAccounts.insert(account.key)
    let from = Self.name(of: item)
    // Stopped here rather than by the move, whose failure would not say that it runs on.
    guard await stop(item) else { return }
    guard let candidate = SessionMoves.candidate(for: item) else { return resumeTurnEnd(of: item) }
    let outcome = await moveWorker(candidate, account)
    guard stillContinues(item) else { return }
    guard outcome == .moved, item.session.canSend, let lead = leadAtWork(of: item) else {
      return resumeTurnEnd(of: item)
    }
    note(
      "\(from): \(limit.title). The same session goes on with \(route.name).", on: item, lead: lead)
    item.continuation.phase = .working
    forAgent { item.session.send(WorkerContinuation.sameSessionPrompt) }
  }

  /// Ends the process of a worker about to go on elsewhere, unless its task stopped being
  /// Drakar's to pass on before or meanwhile. False when it is not to go on: said already.
  private func stop(_ item: ProjectSession) async -> Bool {
    guard stillContinues(item), let lead = leadAtWork(of: item),
      keepsFromContinuing(item, lead: lead) == nil
    else {
      resumeTurnEnd(of: item)
      return false
    }
    let session = item.session
    // Takes no prompt meanwhile.
    session.isMoving = true
    let hasStopped = await session.stopAndWait()
    session.isMoving = false
    guard hasStopped else {
      resumeTurnEnd(of: item, because: "Its process did not stop.")
      return false
    }
    guard stillContinues(item), leadAtWork(of: item) != nil else {
      resumeTurnEnd(of: item)
      return false
    }
    return true
  }

  private func handOver(_ item: ProjectSession, to route: WorkerRoute, limit: APIErrorNote) async {
    let session = item.session
    let choice = route.worker.reviewName
    item.continuation.triedChoices.insert(choice)
    guard await stop(item) else { return }
    session.isMoving = true
    await loadEarlier(item)
    guard stillContinues(item), let role = item.workerRole, let oldID = item.sessionID,
      let lead = leadAtWork(of: item),
      let opening = opening(for: item, role: role, to: route.worker.agent)
    else {
      session.isMoving = false
      return resumeTurnEnd(of: item)
    }
    let next = AgentSession(
      folder: session.folder, agent: route.worker.agent, account: route.account)
    if let name = session.name.flatMap(SessionTitle.clean) { next.rename(to: name) }
    let replacement = make(next)
    let model = route.worker.model.trimmingCharacters(in: .whitespacesAndNewlines)
    do {
      if !model.isEmpty { next.setModel(try SessionMCPSource.model(named: model, for: next)) }
    } catch {
      session.isMoving = false
      return resumeTurnEnd(of: item)
    }
    replacement.startedBy = item.startedBy
    replacement.carryTeam(from: item)
    if session.readsOnly {
      next.startsReadOnly(readsUnasked: session.reviewerBypass)
    } else if let mode = Self.handedOverMode(from: session, to: next.agent) {
      next.setMode(mode)
    }
    if item.startsAskFirst, !session.readsOnly { next.askFirst() }
    replacement.isStarred = item.isStarred
    replacement.isChildPinned = item.isChildPinned
    replacement.earlier =
      item.earlier
      + [
        EarlierPart(
          agent: session.agent, target: session.transcriptTarget(), transcript: session.transcript)
      ]
    replacement.workerChoice = choice
    replacement.continuation.replaced.append(oldID)
    replacement.continuation.handledLimit = nil
    replacement.continuation.phase = .working
    if let account = route.account { replacement.continuation.triedAccounts.insert(account.key) }
    // The seat is its replacement's: what this one's process says on its way out is no review.
    item.panelSeat = nil
    if let (panel, index) = replacement.panelSeat { panel.tookOver(index) }
    putInPlace(replacement, of: item, focusingComposer: !item.draft.isEmpty)
    note(
      "\(Self.name(of: item)): \(limit.title). \(route.name) "
        + (opening.restarts
          ? "starts this review again."
          : session.readsOnly
            ? "goes on from its conversation."
            : "goes on from its conversation and its edits. Review the whole diff."),
      on: replacement, lead: lead)
    forAgent { next.send(opening.prompt, attachments: opening.attachments) }
  }

  /// The mode a writer's replacement starts in: its own agent's default, as when delegated to
  /// directly, unless the person picked a stricter one for the first (its default is frozen in
  /// its pick at the start). Never a wider one: nobody is there to agree to it.
  static func handedOverMode(from session: AgentSession, to agent: AgentKind) -> PermissionMode? {
    guard let pick = session.modePick, pick != AgentSession.defaultMode(of: session.agent),
      [.plan, .ask, .acceptEdits].contains(pick)
    else { return nil }
    return compatibleMode(from: session, to: agent) ?? .ask
  }

  private static func name(of item: ProjectSession) -> String {
    [item.session.agent.name, item.session.effectiveAccount?.name].compactMap(\.self)
      .joined(separator: " · ")
  }

  private func note(_ step: String, on item: ProjectSession, lead: ProjectSession) {
    item.continuation.steps.append(step)
    item.routingNote = [item.routingNote, step].compactMap(\.self).joined(separator: "\n")
    lead.teamActivity.announce(step, about: item, to: lead)
  }

  private struct Opening {
    var prompt: String
    var attachments: [Attachment] = []
    var restarts = false
  }

  /// What the agent taking over is sent. A review is done again from what was asked, so that it
  /// owes nothing to another's; anything else goes on from the conversation so far.
  private func opening(for item: ProjectSession, role: String, to agent: AgentKind) -> Opening? {
    let transcript = item.session.transcript
    let asked = transcript.entries.compactMap { entry -> String? in
      guard entry.parentToolUseID == nil, case .prompt(let text) = entry.kind,
        text != WorkerContinuation.sameSessionPrompt
      else { return nil }
      return text
    }
    if role == DelegateRole.review.rawValue, asked.count == 1 {
      return Opening(prompt: asked[0], restarts: true)
    }
    guard
      let handover = TranscriptHandover(
        from: transcript,
        earlier: item.earlier.compactMap { part in
          part.transcript.map { (provider: part.agent.name, transcript: $0) }
        },
        title: item.knownTitle.flatMap(SessionTitle.clean), from: item.session.agent.name,
        to: agent.name)
    else { return nil }
    var prompt = WorkerContinuation.handoverPrompt(
      from: item.session.agent.name,
      edits: DelegateRole(rawValue: role)?.readOnly == false
        ? footprint(of: item).paths : nil)
    if item.panelSeat != nil { prompt += ReviewPanel.instructions }
    if let lead = item.teamLeadTab {
      prompt +=
        "\n\n"
        + AgentTeam.workerInstructions(
          role: role, lead: lead, member: item.memberID, inPanel: item.panelSeat != nil)
    }
    if let document = try? Attachment.text(
      handover.document, name: TranscriptHandover.documentName)
    {
      return Opening(prompt: prompt, attachments: [document])
    }
    return Opening(prompt: prompt + "\n\n" + handover.document)
  }
}

extension WorkerContinuation {
  static let sameSessionPrompt =
    "[Drakar] Your last request was refused by a usage limit. This session is on another account "
    + "now. Go on with your task from where it stopped."

  /// `edits`: the files the first agent edited, for a role that edits; nil for one that reads.
  static func handoverPrompt(from agent: String, edits: [String]?) -> String {
    let start = """
      [Drakar] You take over a task from \(agent), which reached its usage limit before it finished. \
      The attached \(TranscriptHandover.documentName) holds its conversation so far, what it was \
      asked included. Go on from where it stops and finish the task: do not start again what is done.
      """
    guard let edits else { return start }
    let files =
      edits.isEmpty
      ? "It recorded no file edits, but its shell commands may have made some."
      : "It edited these files, and its shell commands may have changed others:\n"
        + edits.prefix(200).map { "- \($0)" }.joined(separator: "\n")
        + (edits.count > 200 ? "\n- and \(edits.count - 200) more" : "")
    return start + """


      \(files)
      It was stopped in the middle, so a file may be half edited. Before you edit anything, read \
      the current diff of these files and check it against the conversation. Other workers may be \
      editing this folder: leave their changes alone, and revert nothing you cannot trace to this \
      task. In your reply, say what you found done and what you did.
      """
  }
}

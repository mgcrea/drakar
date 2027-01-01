import DrakarKit
import DrakarMCP
import Foundation
import SupportKit
import os

private nonisolated let callerLog = Logger(subsystem: "io.mgcrea.Drakar", category: "MCP")

/// The MCP tools' `SessionSource`, answered from what the app already holds: its windows'
/// sessions (`OpenSessions`), the processes its session hosts keep with no window (this Mac's
/// and the runner's), and the sessions the monitor follows in other processes and on disk.
///
/// Called from the listener's connections, off the main actor: every read hops to it, where
/// the model lives, and hands back plain values. A session is listed once, by the agent's own
/// id, in the first place it is found: a window, then a host, then the monitor (spec §2).
/// One with no id yet is listed nowhere.
nonisolated final class SessionMCPSource: SessionSource, @unchecked Sendable {
  #if DEBUG
    @MainActor var onCallerMiss: (() throws -> Void)?
  #endif
  @MainActor var reviewDirectory: ((String) -> URL)?
  @MainActor let teamStore: TeamStore
  @MainActor let accountStore: AccountStore
  let routesDelegates: Bool
  let defaults: UserDefaults
  let openSessions: OpenSessions
  let monitor: SessionMonitor
  /// What the session hosts list now, nil for a listing that never came; tests give their
  /// own.
  @MainActor var listHosts: () async -> HostListings = { await HostListings.now() }
  /// Each host's last listing that came, by `HostListings.Key`: a listing that never came
  /// (a host slower than its limit) says nothing of what it holds, so the last one stands
  /// rather than every background row dropping out for that call.
  @MainActor private var lastHeld: [HostListings.Key: [HeldProcess]] = [:]
  /// The runner set up now; tests give their own.
  @MainActor var runnerHost: () -> SessionHost? = { SessionHost.runner }
  /// Tells this Mac's host (runner nil) or the runner's to stop a process and forget it;
  /// false when that host can't be told. Tests give their own.
  @MainActor var terminateHeld: @MainActor (_ hostID: String, _ runner: String?) async -> Bool = {
    hostID, runner in
    let host = runner == nil ? SessionHost.shared : SessionHost.runner
    guard let client = await host?.client() else { return false }
    return (try? client.send(.terminate(id: hostID, forget: true))) != nil
  }
  /// How a project's window is opened when none is (`MCPWindows`): the scene's action, kept
  /// from the File menu at launch (`WindowTabs.adoptAtLaunch`); tests give their own.
  @MainActor var openWindow: () -> ((WindowRoute) -> Void)? = { MCPWindows.openWindow }
  /// Whether work may be sent now (`EntitlementMonitor.allowsWorkNow`); tests give their own,
  /// to change it while a window opens.
  @MainActor var allowsWork: () -> Bool = { EntitlementMonitor.allowsWorkNow }

  /// Tests give a scratch `defaults`, their own windows and a monitor of their own.
  @MainActor
  init(
    defaults: UserDefaults = SupportDefaults.store, openSessions: OpenSessions = .shared,
    monitor: SessionMonitor = .shared, routesDelegates: Bool = false,
    accountStore: AccountStore = .shared, teamStore: TeamStore = .shared
  ) {
    self.teamStore = teamStore
    self.accountStore = accountStore
    self.routesDelegates = routesDelegates
    self.defaults = defaults
    self.openSessions = openSessions
    self.monitor = monitor
  }

  // MARK: - Reads

  func sessions(includeEnded: Bool, endedLimit: Int) async -> [SessionRow] {
    await rows(includeEnded: includeEnded, endedLimit: endedLimit)
  }

  func detail(of id: String) async -> SessionDetail? {
    await detailOnMain(of: id)
  }

  func attention(includeBackground: Bool) async -> [AttentionItem] {
    await attentionOnMain(includeBackground: includeBackground)
  }

  func transcript(of id: String) async throws -> Transcript {
    switch await transcriptSource(of: id) {
    case .live(let transcript): return transcript
    case .file(let file): return try await Self.history(of: file)
    case .refused(let error): throw error
    }
  }

  func projects() async -> [DrakarMCP.ProjectRow] {
    await MainActor.run { projectRows() }
  }

  func runner() async -> RunnerStatus? {
    await MainActor.run { runnerStatus() }
  }

  func workRefusal() async -> String? {
    await MainActor.run { allowsWork() ? nil : LockedComposerCard.refusal }
  }

  func writesAllowed() async -> Bool? {
    await MainActor.run { defaults.bool(forKey: MCPSettingsKey.allowsWrites) }
  }

  func permissionsAllowed() async -> Bool {
    await MainActor.run { defaults.bool(forKey: MCPSettingsKey.allowsPermissions) }
  }

  // MARK: - Writes

  @MainActor func accounts() async -> [[String: JSONValue]] {
    await accountStore.start()
    let now = Date()
    return ClaudeRouting(defaults: defaults, store: accountStore, windows: openSessions).entries.map
    { $0.row(at: now) }
  }

  func start(_ request: StartRequest) async throws -> String {
    try await startOnMain(request)
  }

  func send(to id: String, text: String, from author: PromptAuthor, answering askID: String?)
    async throws -> SendOutcome
  {
    try await sendOnMain(to: id, text: text, from: author, answering: askID)
  }

  func interrupt(_ id: String) async throws {
    try await interruptOnMain(id, keepingQueued: true)
  }

  func stop(_ id: String) async throws {
    try await interruptOnMain(id, keepingQueued: false)
  }

  func changes() -> AsyncStream<SourceChange> {
    SourceChanges.stream(of: self)
  }

  func follow(_ id: String) -> AsyncThrowingStream<Transcript, Error> {
    TranscriptFollow.stream(of: id, in: self)
  }

  func end(_ id: String, closingTab: Bool) async throws {
    try await endOnMain(id, closingTab: closingTab)
  }

  /// A delayed cleanup request must never resume a session or interrupt a new turn.
  @MainActor func endReviewedWorker(_ id: String) async throws {
    guard let (project, item) = openSessions.locate(id) else {
      throw Self.keptWorker("no open tab holds it")
    }
    await item.readRestoredHistory()
    let reason: String? =
      if item.workerRole == nil {
        "it is not a delegated worker"
      } else if item.workerCleanup != .afterReview {
        "your team does not end workers after review"
      } else if item.cleanupLeadID == nil {
        "it is the person's now: they wrote to it, or the turn that delegated it ended"
      } else if let held = heldRefusal(item, in: project) {
        held
      } else {
        project.cleanupRefusal(item)
      }
    if let reason { throw Self.keptWorker(reason) }
    project.closeTab(item)
  }

  /// A refusal that names the check that kept a worker open, so that neither the lead nor
  /// the person reading its transcript has to guess.
  static func keptWorker(_ reason: String) -> SessionError {
    SessionError(
      "Not closed: \(reason). Leave it open. Do not retry without reviewed_worker.")
  }

  func reloadConnectors(_ id: String, message: String?) async throws -> ReloadOutcome {
    try await reloadOnMain(id, message: message)
  }

  func answer(_ id: String, requestID: RequestID, with decision: PermissionDecision)
    async throws
  {
    try await answerOnMain(id, requestID: requestID, with: decision)
  }

  func answer(_ id: String, requestID: RequestID, with answer: ElicitationAnswer) async throws {
    try await answerOnMain(id, requestID: requestID, with: answer)
  }

  func takeIntoWindow(_ id: String) async throws {
    _ = try await target(of: id, resumingEnded: false)
  }
}

// MARK: - Writes

// Each write is the call the window's own control makes (spec Anti-goals), on the main actor
// as the window makes it, and none takes the keyboard: no tab is selected for it, and a window
// it needs is found or opened through `MCPWindows`.
extension SessionMCPSource {
  /// How long a session started has to report its id.
  static let sessionIDLimit = Duration.seconds(30)

  /// A new session sent its first prompt: beside the session calling, in its window, when
  /// one is found; else in the folder's project window, the window's own blank row when the
  /// window was opened for it, else a new tab it does not switch to.
  @MainActor private func startOnMain(_ request: StartRequest) async throws -> String {
    if !allowsWork() { throw SessionError(LockedComposerCard.refusal) }
    if let team = request.team {
      guard request.author != .agent, request.runner == nil, !request.readOnly else {
        throw SessionError(String(localized: "A session started there leads no team."))
      }
      try checkTeam(team)
    }
    let automatic = routesDelegates && defaults.bool(forKey: "drakar.routing.delegates")
    if request.account != nil
      || (automatic && request.runner == nil && (request.agent == nil || request.agent == .claude))
    {
      await accountStore.start()
    }
    let route =
      try request.runner.map { try runnerRoute(request.folder, runner: $0) }
      ?? localRoute(request.folder)
    // The tab goes beside the session asking for it, in that session's window, running in
    // the folder asked for; a call no session in a window here makes gets the folder's own.
    let caller =
      request.runner == nil && request.author == .agent
      ? await caller(asking: request.prompt) : nil
    let wasOpen = caller != nil || openSessions.project(for: route) != nil
    let project: Project
    if let caller {
      project = caller.project
    } else {
      project = try await windowed(route)
    }
    return try await launch(
      request, route: route, project: project, caller: caller, wasOpen: wasOpen,
      automatic: automatic)
  }

  private typealias Caller = (project: Project, index: Int, item: ProjectSession)

  /// Only a live tool call from the selected tab can use its preset. In particular,
  /// a worker cannot delegate again by copying its lead's identifier.
  @MainActor func delegate(
    lead: String, role: String, prompt: String, readsUnasked: Bool, choice: String? = nil
  )
    async throws -> String
  {
    try await delegateRequest(
      lead: lead, role: role, prompt: prompt, readsUnasked: readsUnasked, reviewers: nil,
      choice: choice)
  }

  @MainActor func review(
    lead: String, prompt: String, reviewers: ReviewerPick, readsUnasked: Bool
  ) async throws -> String {
    switch reviewers {
    case .named(let models):
      guard (1...8).contains(models.count), Set(models).count == models.count else {
        throw SessionError("Choose one to eight distinct reviewers.")
      }
    case .count(let count):
      guard (1...8).contains(count) else { throw SessionError("Choose one to eight reviewers.") }
    }
    return try await delegateRequest(
      lead: lead, role: "review", prompt: prompt, readsUnasked: readsUnasked, reviewers: reviewers)
  }

  /// A panel's reviewers as `router` finds them: those to start, and those left out. Named ones
  /// are all kept, a blocked one as the reason it does not start, so that the others go on.
  @MainActor func panel(
    _ pick: ReviewerPick, of role: TeamWorker, router: WorkerRouter,
    reviewing author: AgentKind? = nil
  ) throws -> (seats: [PanelSeat], skipped: [ReviewPanel.Skipped]) {
    switch pick {
    case .count(let count):
      guard role.strategy == .parallel else {
        throw SessionError(
          "A panel needs the Review role set to run workers in parallel. Use drakar_delegate instead."
        )
      }
      let (routes, skipped) = try router.panel(role, count: count, reviewing: author)
      return (
        routes.map { PanelSeat(choice: $0.worker.reviewName, start: .success($0)) },
        skipped.map { ReviewPanel.Skipped(choice: $0.choice, why: $0.why) }
      )
    case .named(let names):
      let seats = try names.map { name in
        let choice = try role.selection(name)
        return switch router.judge(choice) {
        case .ready(let route), .sparing(let route, _):
          PanelSeat(choice: name, start: .success(route))
        case .blocked(let why): PanelSeat(choice: name, start: .failure(SessionError(why)))
        }
      }
      guard seats.contains(where: { $0.route != nil }) else {
        throw SessionError(
          "No reviewer was started. "
            + seats.compactMap { seat in seat.refusal.map { "\(seat.choice): \($0)" } }
            .joined(separator: " ")
            + " Other choices: "
            + ([role] + role.fallbacks).map(\.reviewName).filter { !names.contains($0) }
            .joined(separator: ", ") + ".")
      }
      return (seats, [])
    }
  }

  struct PanelSeat {
    let choice: String
    let start: Result<WorkerRoute, SessionError>
    var route: WorkerRoute? { try? start.get() }
    var refusal: String? {
      if case .failure(let error) = start { error.localizedDescription } else { nil }
    }
  }

  /// The id of the session that took over from the team's worker `id` names.
  @MainActor func successor(of id: String) async -> String? {
    openSessions.projects.values.lazy.flatMap(\.sessions).first {
      $0.continuation.replaced.contains(id) && $0.listedID != id
    }?.listedID
  }

  @MainActor private func delegateRequest(
    lead: String, role: String, prompt: String, readsUnasked: Bool, reviewers: ReviewerPick?,
    choice: String? = nil
  ) async throws -> String {
    guard allowsWork() else { throw SessionError(LockedComposerCard.refusal) }
    guard let tab = UUID(uuidString: lead) else {
      throw SessionError("Use the lead ID from the current team instructions.")
    }
    let automatic = routesDelegates && defaults.bool(forKey: "drakar.routing.delegates")
    if automatic { await accountStore.start() }
    var poll = CallerPoll(reviewers == nil ? "delegate" : "review")
    repeat {
      try Task.checkCancellation()
      for project in openSessions.projects.values where project.runner == nil {
        poll.isAwaited = project.isAwaitingTeam(of: tab)
        if poll.isAwaited { break }
        guard let index = project.sessions.firstIndex(where: { $0.memberID == tab }) else {
          continue
        }
        poll.sawTab = true
        let parent = project.sessions[index]
        guard parent.startedBy == nil, parent.reviewOf == nil, !parent.session.readsOnly,
          !parent.session.isReadOnly, !parent.session.isMoving,
          let team = teamStore.teams.first(where: { $0.id == parent.teamID }),
          let primary = team.worker(for: role)
        else { throw SessionError("This tab cannot delegate that role. Check its selected team.") }
        let calls =
          reviewers.map { pick in
            switch pick {
            case .named(let models):
              StartedSession.pendingReviews(
                in: parent.session.transcript, lead: lead, prompt: prompt, models: models)
            case .count(let count):
              StartedSession.pendingReviews(
                in: parent.session.transcript, lead: lead, prompt: prompt, models: [],
                count: count)
            }
          }
          ?? StartedSession.pendingDelegations(
            in: parent.session.transcript, lead: lead, role: role, prompt: prompt, choice: choice)
        guard let id = parent.sessionID, !calls.isEmpty else { continue }
        let starters = parent.startingIDs
        let active = openSessions.projects.values.flatMap(\.sessions).filter {
          $0.startedBy.map { starters.contains($0.sessionID) } == true
            && ($0.session.isAtWork || $0.session.phase == .starting || $0.isContinuing)
        }
        let working = active.filter { $0.workerRole == role }
        func checkRoom(for count: Int) throws {
          guard active.count + count <= team.limit else {
            throw SessionError(
              "The team is at its limit. Wait for a worker to finish before delegating again.")
          }
          guard working.count + count <= primary.concurrency else {
            throw SessionError("This role allows up to \(primary.concurrency) active workers.")
          }
        }
        // Before anything is judged: a full team is no news about usage.
        try checkRoom(for: 1)
        let folder = parent.session.folder.path(percentEncoded: false)
        let router = WorkerRouter(
          folder: parent.session.folder, store: accountStore, defaults: defaults,
          windows: openSessions, automatic: automatic)
        if let reviewers {
          let (seats, skipped) = try panel(
            reviewers, of: primary, router: router, reviewing: parent.session.agent)
          try checkRoom(for: seats.count { $0.route != nil })
          guard parent.teamInbox.claim(calls) else {
            poll.report(.duplicate)
            throw SessionError("That review call has already been handled.")
          }
          poll.report(.claimed)
          return try await startPanel(
            seats, skipped: skipped, prompt: prompt, readsUnasked: readsUnasked,
            caller: (project, index, parent), leadID: id, cleanup: team.cleanup)
        }
        let decision = try router.route(
          primary.selection(choice), alternatives: primary.alternatives(to: choice),
          busy: primary.strategy == .parallel && choice == nil
            ? Dictionary(working.map { ($0.session.agent, 1) }, uniquingKeysWith: +) : [:],
          reviewing: role == DelegateRole.review.rawValue ? parent.session.agent : nil)
        let worker = decision.worker
        let model = worker.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let readOnly = DelegateRole(rawValue: role)?.readOnly ?? true
        guard let agent = Agent(rawValue: worker.agent.rawValue) else {
          throw SessionError("Unknown worker agent.")
        }
        let request = StartRequest(
          folder: folder, prompt: prompt, agent: agent, model: model.isEmpty ? nil : model,
          readOnly: readOnly, readsUnasked: readOnly && readsUnasked)
        let route = try localRoute(folder)
        guard parent.teamInbox.claim(calls) else {
          poll.report(.duplicate)
          throw SessionError("That delegation call has already been handled.")
        }
        poll.report(.claimed)
        return try await launch(
          request, route: route, project: project,
          caller: (project, index, parent), wasOpen: true, automatic: false, decision: decision,
          role: role, cleanup: team.cleanup)
      }
      #if DEBUG
        try onCallerMiss?()
      #endif
    } while try await poll.retry()
    poll.report(poll.sawTab ? .noMatchingCall : .noEligibleTab)
    if poll.isAwaited { throw SessionError(CallerPoll.awaited) }
    throw SessionError(
      poll.sawTab
        ? "Could not confirm the delegation call yet. Check the lead ID and retry."
        : "No open tab has that lead ID: it was closed, or the ID is an old one. "
          + "Check it against your newest team instructions.")
  }

  @MainActor private func launch(
    _ request: StartRequest, route: WindowRoute, project: Project,
    caller: Caller?, wasOpen: Bool, automatic: Bool, decision: WorkerRoute? = nil,
    role: String? = nil, cleanup: WorkerCleanup? = nil
  ) async throws -> String {
    let item = try begin(
      request, route: route, project: project, caller: caller, wasOpen: wasOpen,
      automatic: automatic, decision: decision, role: role, cleanup: cleanup)
    return try await sessionID(
      of: item, in: project, startedIn: route.folder?.path(percentEncoded: false) ?? request.folder)
  }

  /// Send all prompts on the main actor before suspending for any CLI's session ID.
  @MainActor private func startPanel(
    _ seats: [PanelSeat], skipped: [ReviewPanel.Skipped], prompt: String, readsUnasked: Bool,
    caller: Caller, leadID: String, cleanup: WorkerCleanup
  ) async throws -> String {
    let folder = caller.item.session.folder.path(percentEncoded: false)
    let route = try localRoute(folder)
    let panel = ReviewPanel(
      lead: leadID, prompt: prompt, choices: seats.map(\.choice), skipped: skipped,
      directory: reviewDirectory?(leadID))
    try panel.save()
    caller.item.pendingPanels.append(panel)
    var started: [(Int, ProjectSession)] = []
    for (index, seat) in seats.enumerated() {
      do {
        let decision = try seat.start.get()
        let worker = decision.worker
        guard let agent = Agent(rawValue: worker.agent.rawValue) else {
          throw SessionError("Unknown reviewer.")
        }
        let model = worker.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = StartRequest(
          folder: folder, prompt: prompt + ReviewPanel.instructions, agent: agent,
          model: model.isEmpty ? nil : model, readOnly: true, readsUnasked: readsUnasked)
        let item = try begin(
          request, route: route, project: caller.project, caller: caller, wasOpen: true,
          automatic: false, decision: decision, role: "review", cleanup: cleanup, inPanel: true)
        item.panelSeat = (panel, index)
        started.append((index, item))
      } catch {
        panel.workers[index].error = error.localizedDescription
      }
    }
    let deadline = ContinuousClock.now + Self.sessionIDLimit
    for (index, item) in started {
      do {
        let id = try await sessionID(
          of: item, in: caller.project, startedIn: folder, deadline: deadline)
        // Another agent may have its seat by now, or even be done.
        if panel.workers[index].session == nil { panel.workers[index].session = id }
        if item.panelSeat != nil { panel.workers[index].model = item.session.runningModel }
      } catch {
        panel.workers[index].error = error.localizedDescription
      }
    }
    panel.persist()
    return try panel.launchReport()
  }

  @MainActor private func begin(
    _ request: StartRequest, route: WindowRoute, project: Project,
    caller: Caller?, wasOpen: Bool, automatic: Bool, decision: WorkerRoute?,
    role: String?, cleanup: WorkerCleanup?, inPanel: Bool = false
  ) throws -> ProjectSession {
    try ensureOpen(project)
    // Opening a window can take seconds, in which the trial may have ended: checked again
    // before a row is made for a prompt that would not be sent.
    if !allowsWork() { throw SessionError(LockedComposerCard.refusal) }
    let agent: AgentKind? = request.agent.map {
      switch $0 {
      case .claude: .claude
      case .codex: .codex
      case .grok: .grok
      case .agy: .agy
      }
    }
    let blank = wasOpen ? nil : project.blankRow()
    let target =
      agent ?? blank?.session.agent ?? ClaudeChoice.agent(forNewSessionIn: project.folder)
    var account = decision?.account
    if request.account != nil || (automatic && target == .claude && project.runner == nil) {
      guard project.runner == nil, target == .claude else {
        throw SessionError("Account selection requires local Claude Code.")
      }
      account = try ClaudeRouting(defaults: defaults, store: accountStore, windows: openSessions)
        .resolve(
          request.account ?? StartRequest.automaticAccount,
          preferred: accountStore.windowAccount(for: route.folder ?? project.folder),
          model: request.model)
    }
    let item =
      (account == nil ? blank : nil).flatMap {
        agent == nil || $0.session.agent == agent ? $0 : nil
      }
      ?? project.newSession(
        agent: target, folder: caller.flatMap { _ in route.folder }, account: account,
        select: false,
        at: caller.map { $0.index + 1 }, leadsDefaultTeam: false)
    guard item.session.canSend else { throw SessionError(sendRefusal(item, in: project)) }
    // The window's blank row, taken for it, led the default team: an agent's session leads none.
    item.teamID = nil
    item.routingNote = decision?.note
    item.workerChoice = decision?.worker.reviewName
    item.workerRole = role
    item.workerCleanup = cleanup
    item.closeWithLeadID = cleanup == .manual ? nil : caller?.item.memberID
    if let cleanup, cleanup != .manual { item.cleanupLeadID = caller?.item.memberID }
    // Its tab names the session that started it from the start; a caller not told apart is
    // named once its call answers (`Project.linkStarted`).
    if let caller, let parentID = caller.item.sessionID {
      item.startedBy = StartedBy(sessionID: parentID, title: caller.item.knownTitle)
    }
    if let mode = request.mode {
      let offered = SessionPills.offeredModes(item.session, models: nil)
      guard offered.contains(mode) else {
        // A row made for this start goes with it; the blank one stays as it was.
        if item !== blank { project.remove(item) }
        throw SessionError(
          "\(item.session.agent.name) doesn't offer \(mode.rawValue) here; it offers "
            + offered.map(\.rawValue).joined(separator: ", ") + ".")
      }
    }
    if request.readOnly { item.session.startsReadOnly(readsUnasked: request.readsUnasked) }
    if let model = request.model {
      do {
        item.session.setModel(try Self.model(named: model, for: item.session))
      } catch {
        if item !== blank { project.remove(item) }
        throw error
      }
    }
    // As the composer's mode picker sets it before a first prompt: kept for the start.
    if let mode = request.mode { item.session.setMode(mode) }
    // A lead at work on such a phone's prompt gives it no way round: its workers ask too, in
    // any team. A read-only one changes nothing, and could not read if it asked.
    let inherits = caller?.item.startsAskFirst == true && !request.readOnly
    if request.author.asksFirst || inherits { item.session.askFirst() }
    if inherits { item.startsAskFirst = true }
    if let parent = caller?.item, let role, let kind = DelegateRole(rawValue: role) {
      // Count completed calls and workers still waiting for their launch result once each.
      let recorded = parent.session.status.startedSessions.filter { $0.role == role }
      let ids = Set(recorded.map(\.sessionID))
      let starters = parent.startingIDs
      let pending = openSessions.projects.values.flatMap(\.sessions).filter {
        $0 !== item && $0.startedBy.map { starters.contains($0.sessionID) } == true
          && $0.workerRole == role
          && ids.isDisjoint(with: $0.allIDs)
      }
      let name =
        switch kind {
        case .research: "Researcher"
        case .implementation: "Implementer"
        case .review: "Reviewer"
        case .factResearch: "Fact Researcher"
        case .testing: "Tester"
        }
      item.session.rename(to: "\(name) #\(ids.count + pending.count + 1)")
    }
    var prompt = request.prompt
    if let parent = caller?.item, let role {
      item.teamLeadTab = parent.memberID
      item.delegatedTeam = parent.teamID
      prompt +=
        "\n\n"
        + AgentTeam.workerInstructions(
          role: role, lead: parent.memberID, member: item.memberID, inPanel: inPanel)
    }
    if case .person(let asksFirst) = request.author {
      // As their New Session with this team picked, its instructions with the first prompt.
      item.teamID = request.team
      sendAsPerson(prompt, asksFirst: asksFirst, to: item, in: project)
    } else {
      project.forAgent { item.session.send(prompt) }
    }
    return item
  }

  /// The model `session` runs for `name` as a start asked for it: Codex, Antigravity and Grok
  /// take only a model of their list, so a name in one of its models (`astra`) is that model,
  /// and a name in none or in several is refused with the list. Claude Code also takes pinned
  /// ids its list leaves out, and a list not read yet checks nothing: those pass as given.
  @MainActor static func model(named name: String, for session: AgentSession) throws
    -> String
  {
    try model(named: name, of: session.agent, in: SessionPills.models(for: session, account: nil))
  }

  /// Why a start of `worker` would be refused for its model; nil when it would not be.
  @MainActor static func modelRefusal(of worker: TeamWorker) -> String? {
    let name = worker.model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return nil }
    let models: [ModelOption]? =
      switch worker.agent {
      case .claude: nil
      case .codex: ModelCatalog.shared.codexModels
      case .grok: ModelCatalog.shared.grokModels
      case .agy: ModelCatalog.shared.agyModels
      }
    do {
      _ = try model(named: name, of: worker.agent, in: models)
      return nil
    } catch { return error.localizedDescription }
  }

  @MainActor private static func model(
    named name: String, of kind: AgentKind, in models: [ModelOption]?
  ) throws -> String {
    guard kind != .claude else { return name }
    // Loads a list not read yet, or checks the one known still comes from the binary on disk.
    let load = {
      switch kind {
      case .codex: ModelCatalog.shared.loadCodex()
      case .agy: ModelCatalog.shared.loadAgy()
      case .grok: ModelCatalog.shared.loadGrok()
      case .claude: break
      }
    }
    guard let models, !models.isEmpty else {
      load()
      return name
    }
    let agent = kind.name
    switch ModelOption.match(name, in: models) {
    case .model(let value):
      return value
    case .ambiguous(let values):
      throw SessionError(
        "\"\(name)\" is in several of \(agent)'s models: \(values.joined(separator: ", ")). "
          + "Name one.")
    case .unknown:
      // An update may have added it: the list is read again if its binary was replaced.
      load()
      throw SessionError(
        "\(agent) has no model \"\(name)\"; it offers "
          + models.map(\.value).joined(separator: ", ")
          + ". If \(agent) was just updated, try again in a few seconds.")
    }
  }

  /// How long a start looks for the session making it: its call can reach the server a
  /// moment before the line naming it is read from the agent's output.
  static let callerLimit = Duration.seconds(1)

  /// Always check after waking. If the first sleep spans the deadline, allow one
  /// more interval for transcript updates queued behind us on the main actor.
  struct CallerPoll {
    let deadline: ContinuousClock.Instant
    private var retries = 0

    private let started = ContinuousClock.now
    private let operation: String
    var sawTab = false
    /// The host has not given the whole team back yet, after a relaunch.
    var isAwaited = false
    static let awaited =
      "Drakar has just restarted and is still taking its sessions back. Your ID is valid: "
      + "retry this call in a few seconds."

    init(
      _ operation: String = "team",
      deadline: ContinuousClock.Instant = .now + SessionMCPSource.callerLimit
    ) {
      self.operation = operation
      self.deadline = deadline
    }

    // Log only timing and fixed labels. Arguments may contain private prompts.
    enum Outcome: String { case claimed, duplicate, noMatchingCall, noEligibleTab }

    func report(_ outcome: Outcome) {
      guard outcome != .claimed || retries > 0 else { return }
      let elapsed = started.duration(to: .now)
      callerLog.notice(
        "Caller \(operation, privacy: .public): \(outcome.rawValue, privacy: .public), retries=\(retries), elapsed=\(elapsed.description, privacy: .public)"
      )
    }

    mutating func retry() async throws -> Bool {
      guard retries < 2 || ContinuousClock.now < deadline else { return false }
      retries += 1
      try await Task.sleep(for: .milliseconds(50))
      return true
    }
  }

  /// The local window holding the session whose running `drakar_start_session` call asks
  /// for `prompt`, and that session's tab index; nil when no such session, or more than
  /// one, is found within `callerLimit`.
  @MainActor private func caller(
    asking prompt: String
  ) async -> Caller? {
    let deadline = ContinuousClock.now + Self.callerLimit
    while true {
      let found = openSessions.projects.values.filter { $0.runner == nil }.flatMap { project in
        project.sessions.enumerated().compactMap { index, item in
          StartedSession.isCalling(in: item.session.transcript, prompt: prompt)
            ? (project: project, index: index, item: item) : nil
        }
      }
      if found.count == 1 { return found[0] }
      // Two sessions asking alike: which one called is not known, so neither window is used.
      if found.count > 1 { return nil }
      guard ContinuousClock.now < deadline,
        (try? await Task.sleep(for: .milliseconds(50))) != nil
      else { return nil }
    }
  }

  /// This Mac's folder, `~` being this Mac's home; refused when it is not a folder here.
  @MainActor private func localRoute(_ folder: String) throws -> WindowRoute {
    let path = NSString(string: folder).expandingTildeInPath
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else {
      throw SessionError("There is no folder at \(folder) on this Mac.")
    }
    return .project(URL(filePath: path, directoryHint: .isDirectory))
  }

  /// The runner's folder, `~` being the runner's home as New Session on Runner takes it;
  /// refused unless the runner named is the one set up, and connected.
  @MainActor private func runnerRoute(_ folder: String, runner name: String) throws
    -> WindowRoute
  {
    guard let settings = RunnerSettings.read(from: defaults),
      settings.displayName.caseInsensitiveCompare(name) == .orderedSame
    else {
      throw SessionError("No runner named \(name) is set up.")
    }
    let id = settings.id.uuidString
    let host = runnerHost()
    guard let host, host.reaches(runner: id), host.isAvailable else {
      throw SessionError("\(settings.displayName) can't be reached: \(Self.reason(host)).")
    }
    guard let path = NewRunnerSession.path(from: folder, home: host.facts?.home) else {
      throw SessionError("\(folder) names no folder on \(settings.displayName).")
    }
    return .project(URL(filePath: path, directoryHint: .isDirectory), runner: id)
  }

  /// Why a runner is out of reach, as its last failure says, without a closing period.
  @MainActor private static func reason(_ host: SessionHost?) -> String {
    let message = host?.failure?.message.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    return message.flatMap { $0.isEmpty ? nil : $0 } ?? "it isn't connected"
  }

  /// The project `route` names, its window opened behind the others when none is.
  @MainActor private func windowed(_ route: WindowRoute) async throws -> Project {
    try await MCPWindows.project(for: route, in: openSessions, opening: openWindow()).get()
  }

  /// `item`'s session id once it has one; refused when its start failed, when it or its
  /// window was closed, or once `sessionIDLimit` has gone by.
  @MainActor private func sessionID(
    of item: ProjectSession, in project: Project, startedIn folder: String,
    deadline: ContinuousClock.Instant = .now + SessionMCPSource.sessionIDLimit
  ) async throws -> String {
    while true {
      if let id = item.sessionID { return id }
      try ensureOpen(project, holding: item, title: "The session started in \(folder)")
      switch item.session.phase {
      case .failed(let reason):
        throw SessionError("The session in \(folder) could not start: \(reason)")
      case .exited:
        throw SessionError("The session in \(folder) ended before it had a session id.")
      case .idle, .starting, .ready: break
      }
      guard ContinuousClock.now < deadline else { break }
      do {
        try await Task.sleep(for: .milliseconds(100))
      } catch {
        break
      }
    }
    throw SessionError(
      "Started in \(folder), but it has no session id yet.",
      hint: "drakar_list_sessions will show it once it does.")
  }

  /// Sent as the composer sends: now when the session can take a prompt, queued behind a
  /// running turn. A session in the background is taken back into its window first, and an
  /// ended one resumed there.
  @MainActor private func sendOnMain(
    to id: String, text: String, from author: PromptAuthor, answering askID: String?
  ) async throws -> SendOutcome {
    let (project, item) = try await target(of: id, resumingEnded: true)
    let session = item.session
    // As showing its tab reads it, before the composer could send.
    if !session.hasLoadedHistory {
      await session.loadHistory()
      try ensureOpen(project, holding: item, title: Self.shownTitle(of: item))
    }
    // Nothing waits between this and the send: what it asks now is what the reply reaches.
    if let askID, !item.stillAsks(askID) {
      throw SessionError(
        String(
          localized:
            "Not sent: the session has moved on since it asked that. Open it to see where it stands."
        ))
    }
    let outcome: SendOutcome
    if session.canSend {
      outcome = .sent
    } else if session.canQueue {
      outcome = .queued
    } else {
      throw SessionError(sendRefusal(item, in: project))
    }
    // A mode the session was given is kept, as a running one's is: only a default is refused.
    if author.asksFirst, !session.isProcessRunning, session.modePick == nil {
      session.askFirst()
    }
    if case .person(let asksFirst) = author {
      sendAsPerson(text, asksFirst: asksFirst, to: item, in: project)
      return outcome
    }
    let callers = openSessions.projects.values.flatMap(\.sessions).filter {
      !$0.isWatching && StartedSession.isSending(in: $0.session.transcript, to: id, text: text)
    }
    let sender = callers.count == 1 ? callers.first : nil
    let origin = PromptOrigin(
      sessionID: sender?.sessionID, title: sender?.knownTitle,
      provider: sender?.session.agent.shortName)
    Self.send(text, to: item, in: project, origin: origin)
    return outcome
  }

  /// What the person wrote on their phone, as their composer sends it: a lead's with its team's
  /// instructions, and a worker written to theirs. The Mac's window stays on its tab. Not
  /// async, so that it is the window's `takeOver`, not the handoff's of the same name.
  @MainActor private func sendAsPerson(
    _ text: String, asksFirst: Bool, to item: ProjectSession, in project: Project
  ) {
    project.takeOver(item)
    let instructions = project.teamInstructions(for: item, text: text, store: teamStore)
    project.fromPhone(asksFirst: asksFirst) {
      item.session.send(text, teamInstructions: instructions)
    }
  }

  /// As the composer sends: a watched row becomes one of the window's own first. Not async,
  /// so that it is the window's `takeOver`, not the handoff's of the same name.
  @MainActor private static func send(
    _ text: String, to item: ProjectSession, in project: Project, origin: PromptOrigin
  ) {
    project.takeOver(item)
    project.forAgent { item.session.send(text, origin: origin) }
  }

  /// The running turn's end: Escape's, which keeps what was queued (`keepingQueued`), or the
  /// Stop button's, which drops it.
  @MainActor private func interruptOnMain(_ id: String, keepingQueued: Bool) async throws {
    // A background process this Mac's registry says is idle is not taken back for nothing.
    let (project, item) = try await target(of: id, resumingEnded: false) { row in
      if row.runner == nil, row.state == .idle {
        throw SessionError("\(row.title ?? row.id) has no turn running.")
      }
    }
    if let refusal = heldRefusal(item, in: project) { throw SessionError(refusal) }
    let session = item.session
    let title = Self.shownTitle(of: item)
    // Nothing would reach the process until the connection is back.
    if session.isReconnecting { throw Self.reconnecting(title) }
    guard session.status.isRunning, session.isProcessRunning else {
      throw SessionError("\(title) has no turn running.")
    }
    session.interrupt(keepingQueued: keepingQueued)
  }

  /// End Session: the process stops, the row stays unless `closingTab`.
  @MainActor private func endOnMain(_ id: String, closingTab: Bool) async throws {
    let (project, item) = try await target(of: id, resumingEnded: false)
    if let refusal = heldRefusal(item, in: project) { throw SessionError(refusal) }
    // Checked before anything ends, so a refusal leaves the session as it was. Ended first,
    // nothing else closing would ask about remains: no turn is left to stop.
    if closingTab, project.hasUnsent(item) {
      throw SessionError(
        "\(Self.shownTitle(of: item)) has a message typed and not sent in its tab: close it "
          + "in Drakar, or end it without close_tab.")
    }
    // They go back to the composer as the process ends: a closed tab would lose them.
    if closingTab, item.session.transcript.queuedPrompts.contains(where: { $0.fromAgent != true }) {
      throw SessionError(
        "\(Self.shownTitle(of: item)) has a message of the person's still queued: close it "
          + "in Drakar, or end it without close_tab.")
    }
    project.end(item)
    if closingTab { project.closeTab(item) }
  }

  /// Reload Connectors, as the inspector's button makes it, but also mid-turn: an agent
  /// asking for its own session's is inside that session's turn, so the reload waits for it
  /// to end (`AgentSession.reloadAfterTurn`).
  @MainActor private func reloadOnMain(_ id: String, message: String?) async throws
    -> ReloadOutcome
  {
    let (project, item) = try await target(of: id, resumingEnded: false)
    if let refusal = heldRefusal(item, in: project) { throw SessionError(refusal) }
    let session = item.session
    if session.isReconnecting { throw Self.reconnecting(Self.shownTitle(of: item)) }
    if let refusal = session.agentReloadRefusal {
      throw SessionError("\(Self.shownTitle(of: item)): \(refusal)")
    }
    let midTurn = session.isAtWork || !session.transcript.queuedPrompts.isEmpty
    let reload = AgentSession.AgentReload(
      message: message ?? (midTurn ? Self.reloadedNote : nil),
      send: { [weak project, weak session] text in
        guard let session else { return }
        if let project { project.forAgent { session.send(text) } } else { session.send(text) }
      })
    switch await session.reloadConnectors(forAgent: reload) {
    case .reloaded: return .reloaded
    case .afterTurn: return .afterTurn
    case nil:
      throw SessionError(
        "\(Self.shownTitle(of: item))'s connectors weren't reloaded: "
          + (session.agentReloadRefusal ?? "its process didn't end."))
    }
  }

  /// What a session that asked mid-turn is sent once its connectors are reloaded, so that it
  /// carries on with the servers it now has.
  static let reloadedNote =
    "Drakar reloaded this session's connectors, as drakar_reload_connectors asked: MCP "
    + "servers added or turned on since it started are connected now. Carry on where you "
    + "left off."

  // Each answer reads the request again now, by its raw id and what it asks: the person may
  // have answered it since it was listed, or a process started since (a Codex one numbers its
  // requests from "0" again) may wait on another request under the same id.

  @MainActor private func answerOnMain(
    _ id: String, requestID: RequestID, with decision: PermissionDecision
  ) async throws {
    let (project, session) = try await answering(id, requestID: requestID)
    guard
      let pending = session.status.pendingPermissions.first(where: {
        requestID.names(.permission(requestID: $0.requestID, request: $0.request))
      })
    else { throw SessionError.noLongerWaiting(requestID.description) }
    project.forAgent { session.answer(pending, decision) }
  }

  @MainActor private func answerOnMain(
    _ id: String, requestID: RequestID, with answer: ElicitationAnswer
  ) async throws {
    let (project, session) = try await answering(id, requestID: requestID)
    guard
      let pending = session.status.pendingElicitations.first(where: {
        requestID.names(.elicitation(requestID: $0.requestID, elicitation: $0.elicitation))
      })
    else { throw SessionError.noLongerWaiting(requestID.description) }
    project.forAgent { session.answer(pending, answer) }
  }

  /// The window's session a request is answered in. Only a window's session has requests to
  /// answer; one reconnecting keeps them waiting, as its panel does.
  @MainActor private func answering(_ id: String, requestID: RequestID) async throws
    -> (Project, AgentSession)
  {
    guard case .window(let project, let item, _) = await find(id) else {
      throw SessionError.noLongerWaiting(requestID.description)
    }
    if item.session.isReconnecting { throw Self.reconnecting(Self.shownTitle(of: item)) }
    // With no process, an answer would reach nobody.
    guard item.session.isProcessRunning else {
      throw SessionError.noLongerWaiting(requestID.description)
    }
    return (project, item.session)
  }

  /// The window row a write acts on: a window's as it is; one in the background taken back
  /// into its project's window first, as Home's rows take one back; with `resumingEnded`, an
  /// ended one opened in its project's window to be resumed, as Home's "open" does. One live
  /// in another process is refused, as is one ended for anything but a message. `vetting`
  /// may refuse a background row before it is taken back.
  @MainActor private func target(
    of id: String, resumingEnded: Bool, vetting: (SessionRow) throws -> Void = { _ in }
  ) async throws -> (Project, ProjectSession) {
    switch await find(id) {
    case .window(let project, let item, _):
      return (project, item)
    case .background(let background):
      try vetting(background.row)
      return try await takeBack(background)
    case .monitored(let summary, let row):
      let title = row.title ?? id
      // An ended session is listed elsewhere too: ended is read first.
      guard row.state == .ended else {
        throw SessionError(
          "\(title) runs in \(row.heldBy ?? "another app"); Drakar only follows it.")
      }
      guard resumingEnded else {
        throw SessionError("\(title) has ended.", hint: "drakar_send_message resumes it.")
      }
      return try await resume(summary, row: row)
    case nil:
      throw SessionError("No session \(id).", hint: "drakar_list_sessions lists them.")
    }
  }

  /// An ended session opened in its project's window as one of its tabs, not shown.
  @MainActor private func resume(_ summary: SessionSummary, row: SessionRow) async throws
    -> (Project, ProjectSession)
  {
    let refusal = SessionError(
      "\(row.title ?? row.id) can't be resumed: its transcript names no folder.")
    guard !row.folder.isEmpty else { throw refusal }
    let project = try await windowed(
      .project(URL(filePath: row.folder, directoryHint: .isDirectory)))
    try ensureOpen(project)
    guard let item = project.openEnded(summary, focusingComposer: false, showing: false) else {
      throw refusal
    }
    return (project, item)
  }

  /// A process the session host holds with no window, taken back into its project's window
  /// as Home's runner rows take one back (`RunnerSection.open`), the tab shown staying.
  @MainActor private func takeBack(_ background: Background) async throws
    -> (Project, ProjectSession)
  {
    let row = background.row
    let title = row.title ?? row.id
    if row.state == .unreachable {
      throw SessionError(
        "\(title) is on \(row.runner ?? "the runner"), which can't be reached: "
          + "\(Self.reason(runnerHost())).")
    }
    let project = try await windowed(
      .project(
        URL(filePath: background.meta.windowFolder, directoryHint: .isDirectory),
        runner: background.runnerID))
    try ensureOpen(project)
    let listings = await listHosts()
    try ensureOpen(project)
    let held =
      background.runnerID == nil
      ? listings.local
      : listings.runner.flatMap { $0.id == background.runnerID ? $0.held : nil }
    guard let held else {
      throw SessionError("\(title)'s session host did not answer. Try again in a moment.")
    }
    await project.reopen(background.hostID, among: held, showing: false)
    // A window just opened takes back what it may by itself (`takeBackHeld`), and `reopen`
    // leaves the process to it: the row comes once that is done.
    let deadline = ContinuousClock.now + MCPWindows.registrationLimit
    while true {
      try ensureOpen(project)
      if let item = project.sessions.first(where: {
        $0.session.hostID == background.hostID || (!$0.isWatching && $0.sessionID == row.id)
      }) {
        return (project, item)
      }
      guard ContinuousClock.now < deadline else { break }
      do {
        try await Task.sleep(for: .milliseconds(50))
      } catch {
        break
      }
    }
    throw SessionError("\(title) could not be taken back from the background. Try again.")
  }

  /// Refused when, while a write waited, `project`'s window was closed, or `item` closed in
  /// it: what the write would act on is no window's any more. `title` names the row; left
  /// out, the window is named.
  @MainActor private func ensureOpen(
    _ project: Project, holding item: ProjectSession? = nil, title: String? = nil
  ) throws {
    let registered = openSessions.projects.values.contains { $0 === project }
    let kept = item.map { item in project.sessions.contains { $0 === item } } ?? true
    guard registered, kept else {
      let title = title ?? "The window for \(ProjectPath.normalize(project.folder))"
      throw SessionError("\(title) was closed.")
    }
  }

  /// Why `item` takes no message now, in the order the composer's place says it.
  @MainActor private func sendRefusal(_ item: ProjectSession, in project: Project) -> String {
    if let held = heldRefusal(item, in: project) { return held }
    let session = item.session
    let title = Self.shownTitle(of: item)
    if session.isReconnecting { return Self.reconnecting(title).message }
    if let gone = session.goneOnRunnerText { return gone }
    if session.isOutOfReach {
      return "\(title) can't be reached: its process runs on where this Mac can't send to it."
    }
    if !EntitlementMonitor.allowsWorkNow { return LockedComposerCard.refusal }
    if session.isMoving { return "\(title) is moving to another account. Try again once it has." }
    if session.waitsForHost || session.phase == .starting {
      return "\(title) is starting. Try again in a moment."
    }
    return "\(title) can't take a message now."
  }

  /// Why nothing is sent to `item` from here: another Drakar holds its process, or another
  /// app runs it and this window only follows it. Nil for a row of the window's own.
  @MainActor private func heldRefusal(_ item: ProjectSession, in project: Project) -> String? {
    let row = windowRow(item, in: project, summary: item.sessionID.flatMap { summariesByID()[$0] })
    guard row.followedOnly else { return nil }
    let title = Self.shownTitle(of: item)
    let holder = row.heldBy ?? "another app"
    if item.session.heldElsewhere != nil {
      return "\(title) is held by \(holder); send it from there."
    }
    return "\(title) runs in \(holder); Drakar only follows it."
  }

  @MainActor private static func reconnecting(_ title: String) -> SessionError {
    SessionError("\(title) is reconnecting to its session host. Try again in a moment.")
  }

  @MainActor private static func shownTitle(of item: ProjectSession) -> String {
    item.knownTitle ?? item.sessionID ?? "This session"
  }
}

// MARK: - Finding sessions

extension SessionMCPSource {
  /// A session listed, with what its row was made from, for the reads that need more of it.
  @MainActor enum Found {
    case window(Project, ProjectSession, SessionRow)
    case background(Background)
    /// Live elsewhere, or ended: what the monitor read of its transcript.
    case monitored(SessionSummary, SessionRow)

    var row: SessionRow {
      switch self {
      case .window(_, _, let row), .monitored(_, let row): row
      case .background(let background): background.row
      }
    }
  }

  @MainActor private func rows(includeEnded: Bool, endedLimit: Int) async -> [SessionRow] {
    await found(includeEnded: includeEnded, endedLimit: endedLimit).map(\.row)
  }

  /// Every session listed, windows first, then the hosts' background processes, then those
  /// live in another process; with `includeEnded`, the newest `endedLimit` ended ones last.
  /// The hosts are asked first, so the windows are read after the wait, as they stand.
  @MainActor func found(includeEnded: Bool, endedLimit: Int) async -> [Found] {
    let held = await heldProcesses()
    let summaries = summariesByID()
    let windows = windowEntries(summaries: summaries)
    var listed = Set(windows.map(\.row.id))
    var background: [Background] = []
    let hosts: [(processes: [HeldProcess], runner: String?, runnerID: String?, unreachable: Bool)] =
      [
        (held.local, nil, nil, false),
        (held.runner, held.runnerName, held.runnerID, held.runnerUnreachable),
      ]
    for (processes, runner, runnerID, unreachable) in hosts {
      var rows = Self.backgroundRows(
        processes, runner: runner, live: monitor.liveSessions, excluding: listed,
        summary: { summaries[$0] }, accountModel: { [monitor] in monitor.accountModel(for: $0) })
      for index in rows.indices {
        rows[index].runnerID = runnerID
        // Kept from before the connection dropped: nothing can be sent to them until it is
        // back.
        if unreachable { rows[index].row.state = .unreachable }
      }
      listed.formUnion(rows.map(\.row.id))
      background += rows
    }
    var found = windows.map { Found.window($0.project, $0.item, $0.row) }
    found += background.map(Found.background)
    let unlisted = monitor.all.filter { summary in
      listed.insert(summary.sessionID).inserted
    }
    let dismissed = dismissedElsewhere()
    let owners = openSessions.owners()
    found += unlisted.filter { $0.live != nil }.map {
      .monitored($0, elsewhereRow($0, dismissed: dismissed[$0.sessionID], among: owners))
    }
    if includeEnded {
      found += unlisted.filter { $0.live == nil }.prefix(max(endedLimit, 0))
        .map { .monitored($0, endedRow($0, among: owners)) }
    }
    return found
  }

  /// The one session `id` names, live, else ended however long ago.
  /// A window's row is found without asking a host, which a window takes precedence over.
  @MainActor func find(_ id: String) async -> Found? {
    let windows = windowEntries(summaries: summariesByID())
    if let window = windows.first(where: { $0.row.id == id })
      ?? windows.first(where: { $0.item.continuation.replaced.contains(id) })
    {
      return .window(window.project, window.item, window.row)
    }
    if let found = await found(includeEnded: false, endedLimit: 0).first(where: {
      $0.row.id == id
    }) {
      return found
    }
    return summariesByID()[id].map { .monitored($0, endedRow($0, among: openSessions.owners())) }
  }

  /// Each open window's rows that have an id, once each: a row the window holds before one it
  /// only watches. Windows by folder, then their tabs in order, so the list reads the same
  /// from one call to the next.
  @MainActor func windowEntries(
    summaries: [String: SessionSummary]
  ) -> [(project: Project, item: ProjectSession, row: SessionRow)] {
    let projects = openSessions.projects.values.sorted {
      ($0.runner ?? "", ProjectPath.normalize($0.folder))
        < ($1.runner ?? "", ProjectPath.normalize($1.folder))
    }
    let entries = projects.flatMap { project in
      project.sessions.map { (project: project, item: $0) }
    }
    var chosen: [String: ObjectIdentifier] = [:]
    for entry in entries.filter({ !$0.item.isWatching }) + entries.filter(\.item.isWatching) {
      guard let id = entry.item.listedID, chosen[id] == nil else { continue }
      chosen[id] = ObjectIdentifier(entry.item)
    }
    let leads = projects.reduce(into: Set<UUID>()) { $0.formUnion($1.leadsWithWorkers) }
    return entries.compactMap { entry in
      guard let id = entry.item.listedID, chosen[id] == ObjectIdentifier(entry.item) else {
        return nil
      }
      let row = windowRow(
        entry.item, in: entry.project, summary: summaries[id], leads: leads)
      return (entry.project, entry.item, row)
    }
  }

  /// What this Mac's host and the runner's hold. Neither is started by a read: this Mac's is
  /// asked only when it runs, the runner's only while connected. `runnerUnreachable`: the
  /// runner is not connected, and what it holds is as last listed.
  @MainActor private func heldProcesses() async -> (
    local: [HeldProcess], runner: [HeldProcess], runnerName: String?, runnerID: String?,
    runnerUnreachable: Bool
  ) {
    let listings = await listHosts()
    let local = held(listings.local, by: .thisMac)
    guard let runner = listings.runner else { return (local, [], nil, nil, false) }
    return (
      local, held(runner.held, by: .runner(runner.id)), runner.name, runner.id,
      !runner.isConnected
    )
  }

  /// `listed` when it came, kept for the next call; else the last that came, nothing for a
  /// host that has never answered.
  @MainActor private func held(_ listed: [HeldProcess]?, by key: HostListings.Key)
    -> [HeldProcess]
  {
    guard let listed else { return lastHeld[key] ?? [] }
    lastHeld[key] = listed
    return listed
  }

  /// The monitor's summaries by session id, the newest of an id's transcripts.
  @MainActor func summariesByID() -> [String: SessionSummary] { monitor.byID }

  // MARK: - Detail and attention

  @MainActor private func detailOnMain(of id: String) async -> SessionDetail? {
    switch await find(id) {
    case .window(let project, let item, let row):
      let session = item.session
      return SessionDetail(
        row: row, pending: Self.pending(of: item),
        queued: session.transcript.queuedPrompts.map(\.text),
        permissionMode: session.shownMode,
        accountFolder: project.runner == nil
          ? session.effectiveAccount?.directory.path(percentEncoded: false) : nil)
    case .background(let background):
      return SessionDetail(row: background.row, accountFolder: background.accountFolder)
    case .monitored(let summary, let row):
      return SessionDetail(
        row: row, accountFolder: summary.account.directory.path(percentEncoded: false))
    case nil:
      return nil
    }
  }

  /// Every session Drakar's `Urgency` gives a level, most urgent first: a window's pending
  /// requests, one item each, and its turn's closing ask; a session elsewhere at the level
  /// its registry and transcript give it. A host's background processes have no window to
  /// ask in, and are counted only with `includeBackground`, as Home and the Dock do not count
  /// them: at the level their transcript gives, or, with none read here (the runner's, Codex,
  /// Grok, Antigravity), as waiting on the person when their registry says so.
  @MainActor private func attentionOnMain(includeBackground: Bool) async -> [AttentionItem] {
    let all = await found(includeEnded: false, endedLimit: 0)
    let summaries = summariesByID()
    let dismissed = dismissedElsewhere()
    var items: [AttentionItem] = []
    for found in all {
      switch found {
      case .window(let project, let item, let row):
        if let summary = Self.followed(item, summary: summaries[row.id]) {
          let dismissed = item.dismissedAsk ?? project.dismissedElsewhere[row.id]
          let level = level(of: summary, dismissed: dismissed)
          items += Self.elsewhereItem(summary, level: level, row: row).map { [$0] } ?? []
        } else {
          items += Self.attentionItems(of: item, row: row)
        }
      case .monitored(let summary, let row):
        let level = level(of: summary, dismissed: dismissed[row.id])
        items += Self.elsewhereItem(summary, level: level, row: row).map { [$0] } ?? []
      case .background(let background):
        guard includeBackground else { break }
        let row = background.row
        if row.runner == nil, let summary = summaries[row.id] {
          let level = level(of: summary, dismissed: dismissed[row.id])
          items += Self.elsewhereItem(summary, level: level, row: row).map { [$0] } ?? []
        } else if row.state == .waiting {
          let kind: AttentionKind =
            row.waitingFor?.localizedCaseInsensitiveContains("permission") == true
            ? .permission : .question
          items.append(AttentionItem(session: row, kind: kind, text: row.waitingFor))
        }
      }
    }
    return Self.mostUrgentFirst(items)
  }

  // MARK: - Transcripts

  enum TranscriptSource: Sendable {
    case live(Transcript)
    case file(URL)
    case refused(SessionError)
  }

  /// Where `id`'s transcript is read: its window's own, live; else its file, as Home's
  /// preview reads one. A runner's session with no window has no file here, and a Codex
  /// session's history is read only by a window.
  @MainActor func transcriptSource(of id: String) async -> TranscriptSource {
    switch await find(id) {
    case .window(_, let item, _):
      // A row not shown yet has not read its history: read as its tab would, once.
      if !item.session.hasLoadedHistory { await item.session.loadHistory() }
      // Not `displayedTranscript`: a session out of sight draws nothing until shown.
      return .live(item.session.transcript)
    case .background(let background):
      let title = background.row.title ?? id
      if let runner = background.row.runner {
        return .refused(
          SessionError("Open \(title) in Drakar first: its transcript is on \(runner)."))
      }
      if background.row.agent == .codex {
        return .refused(
          SessionError(
            "Open \(title) in Drakar first: a Codex session's history is read in its window."))
      }
      if background.row.agent == .grok {
        return .refused(SessionError("Open \(title) in Drakar to read its Grok history."))
      }
      if background.row.agent == .agy {
        return .refused(
          SessionError(
            "Open \(title) in Drakar first: an Antigravity session's history is read in its window."
          ))
      }
      if let file = summariesByID()[id]?.file ?? background.transcriptFile { return .file(file) }
      return .refused(
        SessionError("Open \(title) in Drakar first: its transcript was not found on this Mac."))
    case .monitored(let summary, _):
      return .file(summary.file)
    case nil:
      return .refused(SessionError("No session \(id).", hint: "drakar_list_sessions lists them."))
    }
  }

  /// A transcript file, read off the main actor: one runs to megabytes.
  @concurrent static func history(of file: URL) async throws -> Transcript {
    do {
      return try Transcript.history(contentsOf: file)
    } catch {
      throw SessionError("Its transcript could not be read: \(error.localizedDescription)")
    }
  }

  // MARK: - Projects and runner

  /// The tracked projects, this Mac's, each open or not; then the runner's folders open in a
  /// window, the only ones of the runner's this Mac knows as projects.
  @MainActor private func projectRows() -> [DrakarMCP.ProjectRow] {
    let open = openSessions.projects.values
    let openHere = Set(open.filter { $0.runner == nil }.map { ProjectPath.normalize($0.folder) })
    var rows = ProjectList.shared.tracked.paths.map { path in
      DrakarMCP.ProjectRow(
        folder: path, isOpen: openHere.contains(ProjectPath.normalize(path)))
    }
    var seen: Set<String> = []
    for project in open.sorted(by: { $0.folder.path < $1.folder.path }) where project.runner != nil
    {
      let folder = ProjectPath.normalize(project.folder)
      let runner = project.runnerName
      guard seen.insert("\(runner ?? ""):\(folder)").inserted else { continue }
      rows.append(DrakarMCP.ProjectRow(folder: folder, runner: runner, isOpen: true))
    }
    return rows
  }

  /// The runner as Settings › Runner shows it, nil with none set up.
  @MainActor private func runnerStatus() -> RunnerStatus? {
    guard let settings = RunnerSettings.read(from: defaults) else { return nil }
    let host = SessionHost.runner
    return RunnerStatus(
      name: host?.runnerName ?? settings.displayName, isConnected: host?.isAvailable ?? false,
      drakarVersion: host?.facts?.drakar,
      claudeVersion: host?.facts?.claude.first?.version,
      lastError: host?.failure?.message)
  }
}

/// What the session hosts list, as one read of them: nil for a listing that never came, which
/// says nothing of what a host holds.
@MainActor struct HostListings {
  /// The host a listing is kept for: this Mac's, or the runner by its id, so a listing of one
  /// runner never stands for another set up since.
  enum Key: Hashable {
    case thisMac
    case runner(String)
  }

  struct Runner {
    var id: String
    var name: String?
    /// Nil for a listing that did not come, as while not connected.
    var held: [HeldProcess]?
    var isConnected = true
  }

  /// This Mac's host; empty when it is not up, which a read never starts.
  var local: [HeldProcess]?
  /// The runner set up, if any. Asked only while connected, so a read never waits on ssh: not
  /// connected is a listing that did not come.
  var runner: Runner?

  static func now() async -> HostListings {
    let local = await SessionHost.shared.listedIfRunning()
    guard let host = SessionHost.runner, let id = host.runnerID else {
      return HostListings(local: local)
    }
    let held = host.isAvailable ? await host.listed() : nil
    return HostListings(
      local: local,
      runner: Runner(id: id, name: host.runnerName, held: held, isConnected: host.isAvailable))
  }
}

// MARK: - Showing a session

extension SessionMCPSource {
  /// Ends a session a host keeps with no window where it is, without taking it into one
  /// first: the host stops its process and forgets it, as End Idle Sessions does on the
  /// runner; its conversation stays on disk to resume. False when no host keeps it, or the
  /// host could not be told.
  @MainActor func endHeld(_ id: String) async -> Bool {
    guard case .background(let background) = await find(id) else { return false }
    return await terminateHeld(background.hostID, background.runnerID)
  }

  /// The session `id` names, brought forward in its project's window as a click on its row
  /// there would: one in the background taken back into the window first, one another
  /// process runs shown there as one of its Elsewhere rows. False when it could not be: gone
  /// since, on a runner out of reach, or its host or window slow to answer.
  @MainActor func reveal(_ id: String) async -> Bool {
    switch await find(id) {
    case .window(let project, let item, _):
      Project.Destination(project: project, stop: .row(item)).show()
    case .background(let background):
      guard let (project, item) = try? await takeBack(background) else { return false }
      Project.Destination(project: project, stop: .row(item)).show()
    case .monitored(let summary, let row):
      guard row.state != .ended, !row.folder.isEmpty,
        let project = try? await windowed(
          .project(URL(filePath: row.folder, directoryHint: .isDirectory)))
      else { return false }
      Project.Destination(project: project, stop: .elsewhere(summary)).show()
    case nil:
      return false
    }
    return true
  }
}

extension AgentSession {
  /// Has its next launch ask, unless the mode it would take asks already. Read as the launch
  /// reads it: the session's own, else Settings' default for the agent. No default leaves the
  /// agent's own settings to decide, which may be Accept Edits too.
  func askFirst() {
    if startingMode?.decidesForThePerson != false { setMode(.ask) }
  }
}

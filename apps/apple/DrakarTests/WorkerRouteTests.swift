import DrakarKit
import DrakarMCP
import Foundation
import Testing

@testable import Drakar

@MainActor
struct WorkerRouteTests {
  @Test func parallelResearch() throws {
    var team = AgentTeam()
    team.research.fallbacks = [TeamWorker(agent: .codex), TeamWorker(agent: .grok)]
    #expect(team.research.concurrency == 1)
    #expect(throws: SessionError.self) { try team.research.selection("grok/default") }
    team.research.strategy = .parallel
    team.research.maxWorkers = 4
    let restored = try JSONDecoder().decode(AgentTeam.self, from: JSONEncoder().encode(team))
    #expect(restored.research.concurrency == 4)
    #expect(try restored.research.selection("grok/default").agent == .grok)
    #expect(try restored.research.selection("claude/default").fallbacks.isEmpty)
    #expect(throws: SessionError.self) { try restored.research.selection("codex/unlisted") }
    #expect(
      restored.instructions(lead: UUID()).contains(
        "Parallel, max 4, choices: claude/default, codex/default, grok/default"))
  }

  /// Settings orders and removes the first agent like any other; the role keeps its settings.
  @Test func theFirstAgentMovesAndGoesLikeTheOthers() {
    var role = TeamWorker(agent: .claude, model: "opus", mode: .preferred)
    role.strategy = .parallel
    role.maxWorkers = 5
    role.fallbacks = [TeamWorker(agent: .codex, model: "astra"), TeamWorker(agent: .agy)]
    #expect(role.choices.map(\.reviewName) == ["claude/opus", "codex/astra", "agy/default"])

    role.swapChoices(0, 1)
    #expect(role.agent == .codex && role.model == "astra")
    #expect(role.choices.map(\.reviewName) == ["codex/astra", "claude/opus", "agy/default"])

    role.removeChoice(at: 0)
    #expect(role.choices.map(\.reviewName) == ["claude/opus", "agy/default"])
    #expect(role.mode == .preferred && role.strategy == .parallel && role.maxWorkers == 5)
    #expect(role.fallbacks == [TeamWorker(agent: .agy)])

    // Presses that land after the list has shrunk, and an empty list, change nothing.
    role.swapChoices(1, 2)
    role.removeChoice(at: 2)
    role.choices = []
    #expect(role.choices.map(\.reviewName) == ["claude/opus", "agy/default"])
    role.removeChoice(at: 1)
    role.removeChoice(at: 0)
    #expect(role.choices.map(\.reviewName) == ["claude/opus"])
  }

  @Test func roleModesAndPermissions() throws {
    var team = try JSONDecoder().decode(AgentTeam.self, from: Data("{}".utf8))
    #expect(team.research.mode == .optional)
    #expect(team.worker(for: "fact_research") == nil)
    #expect(team.worker(for: "testing") == nil)
    team.research.mode = .disabled
    team.review.mode = .disabled
    team.implementation.mode = .disabled
    #expect(team.roleSummary == "none")
    #expect(team.instructions(lead: UUID()).contains("Do not call drakar_delegate"))
    team.factResearch.mode = .preferred
    team.testing.mode = .optional
    team.testing.fallbacks = [TeamWorker(agent: .claude)]
    team.factResearch.fallbacks = [TeamWorker(agent: .codex)]
    #expect(team.worker(for: "research") == nil)
    #expect(team.worker(for: "fact_research")?.agent == .grok)
    #expect(team.worker(for: "testing")?.agent == .codex)
    #expect(!team.roleSummary.contains("implementation"))
    let prompt = team.instructions(lead: UUID())
    #expect(prompt.contains("fact_research (Always, read-only)"))
    #expect(prompt.contains("timeout_seconds: 50"))
    #expect(prompt.contains("If timedOut is true, check the inbox and wait again"))
    #expect(prompt.contains("testing (Auto, may edit files)"))
    #expect(prompt.contains("must delegate to each Always role"))
    #expect(prompt.contains("For Auto roles, delegate only when"))
    team.proactive = true
    #expect(team.instructions(lead: UUID()).contains("must delegate to each Always role"))
    #expect(prompt.contains("Drakar goes on by itself with a worker"))
    team.continuesLimited = false
    #expect(team.instructions(lead: UUID()).contains("Only for fact_research,"))
    let saved = try JSONEncoder().encode(team)
    #expect(try JSONDecoder().decode(AgentTeam.self, from: saved) == team)
  }

  /// Codex lists only Bastion's own tools, so both prompts say how to reach Drakar's there
  /// before either lets the agent call them unavailable.
  @Test func leadAndWorkerLearnTheGatewayRoute() throws {
    let lead = UUID()
    let member = UUID()
    let worker = AgentTeam.workerInstructions(role: "review", lead: lead, member: member)
    let prompts = [
      (AgentTeam().instructions(lead: lead), "Say delegation is unavailable only if"),
      (worker, "If you still cannot reach drakar_team"),
    ]
    for (prompt, ending) in prompts {
      let route = try #require(prompt.range(of: "bastion_search_tools"))
      let giveUp = try #require(prompt.range(of: ending))
      #expect(route.lowerBound < giveUp.lowerBound)
      #expect(prompt.contains("bastion_call_write_tool"))
    }
    #expect(worker.hasPrefix("[Drakar team worker]\nYou are the review worker."))
    #expect(worker.contains("Your lead is \(lead.uuidString)."))
    #expect(worker.contains("drakar_team with member \"\(member.uuidString)\""))
  }

  /// Limited workers left to the lead, as the setting off says.
  @Test func retriesOnlyReadOnlyRolesWithAlternatives() {
    var team = AgentTeam()
    team.continuesLimited = false
    let lead = UUID()
    #expect(!team.instructions(lead: lead).contains("once more"))
    #expect(team.instructions(lead: lead, automaticAccounts: true).contains("Only for research,"))
    team.implementation.fallbacks = [TeamWorker(agent: .codex)]
    #expect(!team.instructions(lead: lead).contains("once more"))
    team.review.fallbacks = [TeamWorker(agent: .claude)]
    #expect(team.instructions(lead: lead).contains("Only for review,"))
  }

  @Test func legacyWorkersKeepTheirModel() throws {
    let old = Data(#"{"agent":"claude","model":"opus"}"#.utf8)
    let worker = try JSONDecoder().decode(TeamWorker.self, from: old)
    #expect(worker == TeamWorker(agent: .claude, model: "opus"))
    var team = AgentTeam()
    team.review.fallbacks = [worker, TeamWorker(agent: .grok)]
    #expect(try JSONDecoder().decode(AgentTeam.self, from: JSONEncoder().encode(team)) == team)
  }

  @Test func orderedFallbackRespectsAccountEligibilityAndReset() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = AccountStore()
    let now = Date()
    store.recordCodex(
      CodexUsage(
        usage: AccountUsage(
          fiveHour: UsageWindow(
            percent: 100,
            resetsAt: now.addingTimeInterval(60)), sevenDay: nil, readAt: now, source: .live),
        plan: nil))
    var worker = TeamWorker(
      agent: .codex,
      fallbacks: [
        TeamWorker(agent: .claude), TeamWorker(agent: .grok, model: "chosen"),
        TeamWorker(agent: .agy),
      ])
    func choose(at time: Date) throws -> WorkerRoute {
      try WorkerRoute.choose(
        worker, folder: FileManager.default.temporaryDirectory, store: store,
        defaults: defaults, windows: OpenSessions(), automatic: true, now: time)
    }
    let choice = try choose(at: now)
    #expect(choice.worker.model == "chosen")
    #expect(choice.note.contains("Codex"))
    #expect(try choose(at: now.addingTimeInterval(61)).worker.agent == .codex)
    worker.fallbacks = [TeamWorker(agent: .claude)]
    #expect(throws: SessionError.self) { try choose(at: now) }
    // Alone, it is refused rather than started to fail.
    worker.fallbacks = []
    #expect(throws: SessionError.self) { try choose(at: now) }
  }

  // MARK: - Ready, sparing, blocked

  private let now = Date()

  private func week(_ percent: Int, resetsIn days: Double) -> CodexUsage {
    CodexUsage(
      usage: AccountUsage(
        fiveHour: nil,
        sevenDay: UsageWindow(percent: percent, resetsAt: now.addingTimeInterval(days * 86_400)),
        readAt: now, source: .live), plan: nil)
  }

  private func router(_ store: AccountStore, _ defaults: UserDefaults) -> WorkerRouter {
    WorkerRouter(
      folder: FileManager.default.temporaryDirectory, store: store, defaults: defaults,
      windows: OpenSessions(), automatic: false, now: now, modelRefusal: { _ in nil })
  }

  private func role(_ agents: AgentKind...) -> TeamWorker {
    var role = TeamWorker(
      agent: agents[0], fallbacks: agents.dropFirst().map { TeamWorker(agent: $0) })
    role.strategy = .parallel
    return role
  }

  @Test func oneOnPaceToRunOutWorksOnlyWhenNoOtherCan() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = AccountStore()
    // Half the week's usage gone in its first day.
    store.recordCodex(week(50, resetsIn: 6))
    let router = router(store, defaults)
    guard case .sparing = router.judge(TeamWorker(agent: .codex)) else {
      Issue.record("Codex should be spared")
      return
    }
    #expect(try router.route(role(.codex, .grok)).worker.agent == .grok)
    #expect(try router.route(role(.codex)).worker.agent == .codex)
    // Named by the lead, it works.
    #expect(try router.route(role(.codex, .grok).selection("codex/default")).worker.agent == .codex)
    let (routes, skipped) = try router.panel(role(.codex, .grok, .agy), count: 3)
    #expect(routes.map(\.worker.agent) == [.grok, .agy])
    #expect(skipped.map(\.choice) == ["codex/default"])
    let prompt = AgentTeam(review: role(.codex, .grok)).instructions(lead: UUID(), router: router)
    #expect(prompt.contains("codex/default (sparing: "))
  }

  @Test func oneDownToItsReserveIsNeverStarted() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = AccountStore()
    // At the end of its week, so that its pace is no matter.
    store.recordCodex(week(80, resetsIn: 0.1))
    #expect(try router(store, defaults).route(role(.codex)).worker.agent == .codex)
    defaults.set(25, forKey: WorkerCapacity.reserveKey(.codex))
    let router = router(store, defaults)
    #expect(throws: SessionError.self) { try router.route(role(.codex)) }
    #expect(throws: SessionError.self) { try router.panel(role(.codex), count: 1) }
    let prompt = AgentTeam(review: role(.codex, .grok)).instructions(lead: UUID(), router: router)
    #expect(prompt.contains("choices: grok/default."))
    #expect(!prompt.contains("codex/default"))
  }

  /// With automatic choice off, the folder's account keeps the reserve Settings shows for it.
  @Test func theFoldersClaudeAccountKeepsItsReserve() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = AccountStore()
    let account = store.windowAccount(for: FileManager.default.temporaryDirectory)
    // At the end of its week, so that its pace is no matter.
    let reset = Int(now.timeIntervalSince1970) + 8_640
    store.record(
      try JSONValue.parse(
        Data(
          #"{"status":"allowed","rateLimitType":"seven_day","resetsAt":\#(reset),"unifiedWindows":{"seven_day":{"utilization":0.92,"resetsAt":\#(reset)}}}"#
            .utf8)), for: account)
    #expect(try router(store, defaults).route(role(.claude)).worker.agent == .claude)
    defaults.set(true, forKey: "drakar.routing.enabled.\(account.key)")
    #expect(throws: SessionError.self) { try router(store, defaults).route(role(.claude)) }
    defaults.set(5, forKey: "drakar.routing.reserve.\(account.key)")
    #expect(try router(store, defaults).route(role(.claude)).worker.agent == .claude)
  }

  @Test func aNumberOfReviewersNeedsAParallelRole() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try #require(UserDefaults(suiteName: suite))
    let router = router(AccountStore(), defaults)
    let source = SessionMCPSource(
      defaults: defaults, openSessions: OpenSessions(), monitor: SessionMonitor(),
      accountStore: AccountStore(), teamStore: TeamStore(defaults: defaults))
    var role = role(.codex, .grok)
    #expect(try source.panel(.count(2), of: role, router: router).seats.count == 2)
    role.strategy = .fallback
    #expect(throws: SessionError.self) {
      try source.panel(.count(2), of: role, router: router)
    }
  }

  @Test func workLeftToDrakarGoesToTheLeastBusyVendor() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try #require(UserDefaults(suiteName: suite))
    let router = router(AccountStore(), defaults)
    let role = role(.codex, .grok)
    #expect(try router.route(role).worker.agent == .codex)
    #expect(try router.route(role, busy: [.codex: 1]).worker.agent == .grok)
    #expect(try router.route(role, busy: [.codex: 1, .grok: 1]).worker.agent == .codex)
    // A panel takes each vendor once before one twice.
    var twice = role
    twice.fallbacks = [TeamWorker(agent: .codex, model: "other")] + role.fallbacks
    #expect(
      try router.panel(twice, count: 3).routes.map(\.worker.reviewName)
        == ["codex/default", "grok/default", "codex/other"])
  }

  // MARK: - Use Spare Usage

  private func grok(_ percent: Int, resetsIn days: Double, readAgo: Double = 0) -> GrokUsage {
    GrokUsage(
      window: UsageWindow(percent: percent, resetsAt: now.addingTimeInterval(days * 86_400)),
      periodName: "weekly", plan: nil, readAt: now.addingTimeInterval(-readAgo))
  }

  /// A store whose Grok is as `usage` says; Codex's is recorded.
  private func store(grok usage: GrokUsage) async throws -> AccountStore {
    let store = AccountStore(probeGrok: { usage })
    await store.probeGrokIfNeeded(force: true, now: now)?.value
    #expect(store.grokUsage != nil)
    return store
  }

  private func spareDefaults(_ suite: String) throws -> UserDefaults {
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.set(true, forKey: SpareCapacity.key)
    return defaults
  }

  @Test func aPlanWithPlentyLeftTakesTwoMoreWorkers() async throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try spareDefaults(suite)
    // Grok is on pace for 20 % of its week, Codex for 80 %.
    let store = try await store(grok: grok(10, resetsIn: 3.5))
    store.recordCodex(week(40, resetsIn: 3.5))
    let role = role(.codex, .grok)
    let on = router(store, defaults)
    #expect(try on.route(role).worker.agent == .grok)
    #expect(try on.route(role).note.contains("plenty left"))
    #expect(try on.route(role, busy: [.grok: 1]).worker.agent == .grok)
    // Level again: the role's order decides.
    #expect(try on.route(role, busy: [.grok: 2]).worker.agent == .codex)
    #expect(try on.route(role, busy: [.grok: 2, .codex: 1]).worker.agent == .grok)
    // One at a time keeps the person's order, and a named choice is the lead's.
    var ordered = role
    ordered.strategy = .fallback
    #expect(try on.route(ordered).worker.agent == .codex)
    #expect(try on.route(role.selection("codex/default")).worker.agent == .codex)

    defaults.set(false, forKey: SpareCapacity.key)
    let off = router(store, defaults)
    #expect(try off.route(role).worker.agent == .codex)
    #expect(try off.route(role, busy: [.codex: 1]).note.contains("plenty left") == false)
  }

  @Test func reviewersAreOtherVendorsFirstThenPlentyLeft() async throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try spareDefaults(suite)
    let store = try await store(grok: grok(10, resetsIn: 3.5))
    store.recordCodex(week(40, resetsIn: 3.5))
    let role = role(.codex, .agy, .grok)
    func reviewers(_ count: Int, of author: AgentKind?) throws -> [AgentKind] {
      try router(store, defaults).panel(role, count: count, reviewing: author).routes
        .map(\.worker.agent)
    }
    #expect(try reviewers(3, of: .claude) == [.grok, .codex, .agy])
    // Grok's own work: what it has left does not make it its own reviewer.
    #expect(try reviewers(1, of: .grok) == [.codex])
    #expect(try reviewers(3, of: .grok) == [.codex, .agy, .grok])
    #expect(try router(store, defaults).route(role, reviewing: .grok).worker.agent == .codex)
    defaults.set(false, forKey: SpareCapacity.key)
    #expect(try reviewers(3, of: .codex) == [.codex, .agy, .grok])
  }

  @Test func theLeadHearsWhichRolesHaveUsageToSpend() async throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try spareDefaults(suite)
    let store = try await store(grok: grok(10, resetsIn: 3.5))
    store.recordCodex(week(40, resetsIn: 3.5))
    var team = AgentTeam(
      research: role(.codex, .grok), implementation: TeamWorker(agent: .codex),
      review: role(.codex))
    let prompt = team.instructions(lead: UUID(), router: router(store, defaults))
    #expect(prompt.contains("choices: codex/default, grok/default (plenty left)."))
    #expect(prompt.contains("to spend on these roles: research."))
    #expect(prompt.contains("a wide refactor), more only if the person asks. Drakar picks"))
    team.review = role(.codex, .grok)
    let withReview = team.instructions(lead: UUID(), router: router(store, defaults))
    #expect(withReview.contains("a wide refactor), one more than that if it helps"))
    #expect(!withReview.contains("more only if the person asks. Drakar picks"))
    defaults.set(false, forKey: SpareCapacity.key)
    let off = team.instructions(lead: UUID(), router: router(store, defaults))
    #expect(!off.contains("plenty left") && !off.contains("to spend"))
    #expect(off.contains("more only if the person asks. Drakar picks"))
  }

  @Test func plentyLeftEndsLowerThanItBegins() {
    let store = AccountStore()
    func has(_ points: Double, after minutes: Double = 0, looking: Bool = false) -> Bool {
      store.hasPlenty(
        "plan", points: points, at: now.addingTimeInterval(minutes * 60), remembers: !looking)
    }
    #expect(!has(20))
    // Shown in the popover, it is not remembered.
    #expect(has(25, looking: true))
    #expect(!has(20))
    #expect(has(25))
    #expect(has(20))
    #expect(!store.hasPlenty("other", points: 20, at: now))
    #expect(!has(14, looking: true))
    #expect(has(20))
    #expect(!has(14))
    #expect(!has(20))
    // Not judged for an hour, out of usage meanwhile for one, it starts again.
    #expect(has(25))
    #expect(!has(20, after: 61))
  }

  /// Codex's reading is good until its week resets, and says nothing of the next.
  @Test func codexsWeekGoneByIsNotSpare() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try spareDefaults(suite)
    let store = AccountStore()
    store.recordCodex(week(10, resetsIn: 3.5))
    func codex(after days: Double) -> SpareCapacity.Reading? {
      SpareCapacity(
        store: store, defaults: defaults, windows: OpenSessions(),
        now: now.addingTimeInterval(days * 86_400)
      ).other(TeamWorker(agent: .codex))
    }
    #expect(codex(after: 0) == .init(pace: 20, isPlentiful: true))
    #expect(codex(after: 3)?.isPlentiful == true)
    #expect(codex(after: 4) == nil)
  }

  /// Each of Antigravity's pools speaks for itself, and for its vendor in a panel.
  @Test func antigravitysPoolsAreJudgedApart() async throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try spareDefaults(suite)
    func bucket(_ id: String, _ percent: Int) -> AgyUsage.Bucket {
      AgyUsage.Bucket(
        id: id,
        window: UsageWindow(percent: percent, resetsAt: now.addingTimeInterval(3.5 * 86_400)))
    }
    let usage = AgyUsage(
      buckets: [bucket("gemini-weekly", 40), bucket("3p-weekly", 10)], plan: nil, readAt: now)
    let store = AccountStore(probeAgy: { usage })
    await store.probeAgyIfNeeded(force: true, now: now)?.value
    store.recordCodex(week(40, resetsIn: 3.5))
    let spare = SpareCapacity(
      store: store, defaults: defaults, windows: OpenSessions(), now: now)
    #expect(spare.agy(.gemini)?.isPlentiful == false)
    #expect(spare.agy(.partner)?.isPlentiful == true)
    var role = TeamWorker(
      agent: .agy, model: "gemini-pro",
      fallbacks: [TeamWorker(agent: .codex), TeamWorker(agent: .agy, model: "claude-opus")])
    role.strategy = .parallel
    func reviewers() throws -> [String] {
      try router(store, defaults).panel(role, count: 2, reviewing: .claude).routes
        .map(\.worker.reviewName)
    }
    #expect(try reviewers() == ["agy/claude-opus", "codex/default"])
    defaults.set(false, forKey: SpareCapacity.key)
    #expect(try reviewers() == ["agy/gemini-pro", "codex/default"])
  }

  @Test func anOldGrokReadingIsNotSpare() async throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try spareDefaults(suite)
    let old = try await store(grok: grok(10, resetsIn: 3.5, readAgo: 1_200))
    #expect(
      SpareCapacity(store: old, defaults: defaults, windows: OpenSessions(), now: now)
        .other(TeamWorker(agent: .grok)) == nil)
    #expect(try router(old, defaults).route(role(.codex, .grok)).worker.agent == .codex)
  }

  /// A session leading no team hears of its own plan only, and only with the switch on.
  @Test func soloHearsOfItsOwnPlan() async throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try spareDefaults(suite)
    let store = try await store(grok: grok(10, resetsIn: 3.5))
    store.recordCodex(week(40, resetsIn: 3.5))
    let teams = TeamStore(defaults: defaults)
    func told(_ agent: AgentKind, _ text: String = "Work") -> String? {
      ProjectSession(
        session: AgentSession(folder: FileManager.default.temporaryDirectory, agent: agent)
      ).teamInstructions(for: text, store: teams, router: { router(store, defaults) })
    }
    #expect(told(.grok) == AgentTeam.soloSpareNote)
    #expect(told(.grok, "/compact") == nil)
    #expect(told(.codex) == nil)

    // Leaving a team, its notice and the note go together, after a command that takes neither.
    teams.teams = [AgentTeam()]
    let lead = ProjectSession(
      session: AgentSession(folder: FileManager.default.temporaryDirectory, agent: .grok))
    func next(_ text: String) -> String? {
      lead.teamInstructions(for: text, store: teams, router: { router(store, defaults) })
    }
    lead.teamID = teams.teams[0].id
    #expect(next("Work") != nil)
    lead.teamID = nil
    #expect(next("/compact") == nil)
    let left = try #require(next("Work"))
    #expect(left.hasPrefix("[Drakar team change]") && left.hasSuffix(AgentTeam.soloSpareNote))
    #expect(next("More") == AgentTeam.soloSpareNote)
    defaults.set(false, forKey: SpareCapacity.key)
    #expect(told(.grok) == nil)
  }
}

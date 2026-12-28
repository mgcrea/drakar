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
}

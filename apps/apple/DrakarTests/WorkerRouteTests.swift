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
    #expect(prompt.contains("Only for fact_research,"))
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

  @Test func retriesOnlyReadOnlyRolesWithAlternatives() {
    var team = AgentTeam()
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
    worker.fallbacks = []
    #expect(try choose(at: now).worker.agent == .codex)
  }
}

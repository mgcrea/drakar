import DrakarKit
import DrakarMCP
import Foundation
import Testing

@testable import Drakar

@MainActor
struct WorkerRouteTests {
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

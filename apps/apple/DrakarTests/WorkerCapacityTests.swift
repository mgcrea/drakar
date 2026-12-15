import DrakarKit
import Foundation
import Testing

@testable import Drakar

@MainActor
@Suite("A team worker's provider allowance")
struct WorkerCapacityTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func hours(_ count: Double) -> Date { now.addingTimeInterval(count * 3600) }

  /// A store that never discovers, polls or probes anything real.
  private func store(agy: AgyUsage? = nil, grok: GrokUsage? = nil) async -> AccountStore {
    let account = ClaudeAccount(
      directory: FileManager.default.temporaryDirectory.appending(
        path: "drakar-capacity-\(UUID().uuidString)", directoryHint: .isDirectory),
      isDefault: false)
    let store = AccountStore(
      discover: { (accounts: [account], shell: account) },
      discoverCodexHome: { URL(filePath: "/nonexistent/.codex") },
      discoverGrokHome: { URL(filePath: "/nonexistent/.grok") },
      probeAgy: { agy },
      probeGrok: { grok })
    if agy != nil { await store.probeAgyIfNeeded(force: true)?.value }
    if grok != nil { await store.probeGrokIfNeeded(force: true)?.value }
    return store
  }

  private func codexStore(
    fiveHour: UsageWindow? = nil, sevenDay: UsageWindow? = nil, readAt: Date? = nil
  ) async -> AccountStore {
    let store = await store()
    store.recordCodex(
      CodexUsage(
        usage: AccountUsage(
          fiveHour: fiveHour, sevenDay: sevenDay, readAt: readAt ?? now, source: .live),
        plan: nil))
    return store
  }

  private func reason(_ agent: AgentKind, model: String = "", in store: AccountStore) -> String? {
    WorkerCapacity.blockedReason(
      for: TeamWorker(agent: agent, model: model), store: store, now: now, agyDefault: nil)
  }

  private func agyUsage(_ buckets: [String: UsageWindow], readAt: Date? = nil) -> AgyUsage {
    AgyUsage(
      buckets: buckets.map { AgyUsage.Bucket(id: $0.key, window: $0.value) }
        .sorted { $0.id < $1.id },
      plan: nil, readAt: readAt ?? now)
  }

  private func exhausted(_ resetsAt: Date?) -> UsageWindow {
    UsageWindow(percent: 100, resetsAt: resetsAt)
  }

  private let fine = UsageWindow(percent: 40, resetsAt: nil)

  // MARK: - Nothing known

  @Test func claudeIsNeverJudgedHere() async {
    let store = await codexStore(
      fiveHour: UsageWindow(percent: 100, resetsAt: nil, isRejected: true))
    #expect(reason(.claude, in: store) == nil)
  }

  @Test func noReadingBlocksNoProvider() async {
    let store = await store()
    #expect(reason(.codex, in: store) == nil)
    #expect(reason(.grok, in: store) == nil)
    #expect(reason(.agy, in: store) == nil)
  }

  // MARK: - Codex

  @Test func codexRejectedWindowBlocksUntilItsReset() async throws {
    let store = await codexStore(
      fiveHour: UsageWindow(percent: 80, resetsAt: hours(2), isRejected: true),
      sevenDay: UsageWindow(percent: 30, resetsAt: hours(100)))
    let text = try #require(reason(.codex, in: store))
    #expect(text.hasPrefix("Codex 5-hour limit reached, resets in"))
  }

  @Test func codexFullWeeklyWindowBlocks() async throws {
    let store = await codexStore(
      fiveHour: UsageWindow(percent: 10, resetsAt: hours(3)), sevenDay: exhausted(hours(50)))
    let text = try #require(reason(.codex, in: store))
    #expect(text.hasPrefix("Codex weekly limit reached"))
  }

  @Test func codexNamesTheWindowThatBlocksLongest() async throws {
    let store = await codexStore(fiveHour: exhausted(hours(1)), sevenDay: exhausted(hours(40)))
    let text = try #require(reason(.codex, in: store))
    #expect(text.hasPrefix("Codex weekly limit reached"))
  }

  @Test func codexWindowPastItsResetNoLongerBlocks() async {
    let store = await codexStore(
      fiveHour: UsageWindow(percent: 100, resetsAt: hours(-1), isRejected: true),
      readAt: hours(-3))
    #expect(reason(.codex, in: store) == nil)
  }

  @Test func codexOldReadingWithAFutureResetStillBlocks() async {
    let store = await codexStore(sevenDay: exhausted(hours(24)), readAt: hours(-48))
    #expect(reason(.codex, in: store) != nil)
  }

  @Test func codexHighButNotExhaustedDoesNotBlock() async {
    let store = await codexStore(
      fiveHour: UsageWindow(percent: 99, resetsAt: hours(1)),
      sevenDay: UsageWindow(percent: 95, resetsAt: hours(30)))
    #expect(reason(.codex, in: store) == nil)
  }

  @Test func codexUndatedRefusalBlocksOnlyWhileFresh() async {
    let refused = UsageWindow(percent: 100, resetsAt: nil, isRejected: true)
    let fresh = await codexStore(fiveHour: refused, readAt: now.addingTimeInterval(-60))
    #expect(reason(.codex, in: fresh) == "Codex 5-hour limit reached")

    let stale = await codexStore(
      fiveHour: refused, readAt: now.addingTimeInterval(-WorkerCapacity.undatedTrust - 1))
    #expect(reason(.codex, in: stale) == nil)
  }

  @Test func codexPrefersADatedBlockToAnUndatedOne() async throws {
    let store = await codexStore(
      fiveHour: UsageWindow(percent: 100, resetsAt: nil, isRejected: true),
      sevenDay: exhausted(hours(10)))
    let text = try #require(reason(.codex, in: store))
    #expect(text.hasPrefix("Codex weekly limit reached, resets in"))
  }

  // MARK: - Grok Build

  @Test func grokSpentPeriodBlocksUntilItEnds() async throws {
    let usage = GrokUsage(
      window: exhausted(hours(30)), periodName: "weekly", plan: nil, readAt: hours(-5))
    let store = await store(grok: usage)
    let text = try #require(reason(.grok, in: store))
    #expect(text.hasPrefix("Grok weekly limit reached, resets in"))
  }

  @Test func grokEndedPeriodDoesNotBlock() async {
    let usage = GrokUsage(
      window: exhausted(hours(-1)), periodName: "monthly", plan: nil, readAt: hours(-5))
    let store = await store(grok: usage)
    #expect(reason(.grok, in: store) == nil)
  }

  @Test func grokUndatedSpentPeriodBlocksOnlyWhileFresh() async {
    let fresh = await store(
      grok: GrokUsage(window: exhausted(nil), periodName: nil, plan: nil, readAt: now))
    #expect(reason(.grok, in: fresh) == "Grok plan limit reached")

    let stale = await store(
      grok: GrokUsage(window: exhausted(nil), periodName: nil, plan: nil, readAt: hours(-1)))
    #expect(reason(.grok, in: stale) == nil)
  }

  @Test func grokPartlyUsedDoesNotBlock() async {
    let store = await store(
      grok: GrokUsage(
        window: UsageWindow(percent: 60, resetsAt: hours(5)), periodName: "weekly", plan: nil,
        readAt: now))
    #expect(reason(.grok, in: store) == nil)
  }

  // MARK: - Antigravity

  @Test func agyGeminiPoolBlocksGeminiWorkersOnly() async throws {
    let store = await store(
      agy: agyUsage([
        "gemini-5h": exhausted(hours(2)), "gemini-weekly": fine,
        "3p-5h": fine, "3p-weekly": fine,
      ]))
    let text = try #require(reason(.agy, model: "gemini-4-neon", in: store))
    #expect(text.hasPrefix("Antigravity Gemini 5-hour limit reached, resets in"))
    #expect(reason(.agy, model: "gemini-4-neon-high", in: store) != nil)
    #expect(reason(.agy, model: "claude-sonnet-5-5", in: store) == nil)
    #expect(reason(.agy, model: "gpt-6-astra", in: store) == nil)
  }

  @Test func agyDefaultModelUsesTheGeminiPool() async {
    let store = await store(
      agy: agyUsage(["gemini-weekly": exhausted(hours(48)), "3p-weekly": fine]))
    #expect(reason(.agy, in: store) != nil)
    #expect(reason(.agy, model: "  ", in: store) != nil)
    #expect(
      WorkerCapacity.blockedReason(
        for: TeamWorker(agent: .agy), store: store,
        now: now, agyDefault: "claude-opus-5-5") == nil)
    #expect(
      WorkerCapacity.blockedReason(
        for: TeamWorker(agent: .agy, model: "gemini-pro"),
        store: store, now: now, agyDefault: "claude-opus-5-5") != nil)
  }

  @Test func agyPartnerPoolBlocksPartnerWorkersOnly() async throws {
    let store = await store(
      agy: agyUsage([
        "gemini-5h": fine, "3p-5h": fine,
        "3p-weekly": UsageWindow(percent: 90, resetsAt: hours(70), isRejected: true),
      ]))
    let text = try #require(reason(.agy, model: "claude-opus-5-5", in: store))
    #expect(text.hasPrefix("Antigravity partner models weekly limit reached, resets in"))
    #expect(reason(.agy, model: "gpt-6-astra", in: store) != nil)
    #expect(reason(.agy, model: "gemini-3.8-flash", in: store) == nil)
  }

  @Test func agyResetPoolDoesNotBlock() async {
    let store = await store(agy: agyUsage(["gemini-5h": exhausted(hours(-0.5))]))
    #expect(reason(.agy, in: store) == nil)
  }

  @Test func agyUndatedExhaustedPoolBlocksOnlyWhileFresh() async {
    let fresh = await store(agy: agyUsage(["gemini-5h": exhausted(nil)]))
    #expect(reason(.agy, in: fresh) == "Antigravity Gemini 5-hour limit reached")

    let stale = await store(agy: agyUsage(["gemini-5h": exhausted(nil)], readAt: hours(-2)))
    #expect(reason(.agy, in: stale) == nil)
  }
}

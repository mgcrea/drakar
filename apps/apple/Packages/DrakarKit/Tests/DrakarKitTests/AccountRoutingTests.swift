import DrakarKit
import Foundation
import Testing

@Suite("Choosing an account for a new session")
struct AccountRoutingTests {
  private typealias Candidate = AccountRouting.Candidate
  private typealias Strategy = AccountRouting.Strategy

  private let now = Date(timeIntervalSince1970: 1_797_000_000)

  private func hours(_ count: Double) -> Date { now.addingTimeInterval(count * 3600) }

  /// The pace a session was once assumed to spend at, whatever the plan: 4 points of the
  /// 5-hour window an hour, 0.6 of the week.
  private static let assumed: [UsageBurn.Key: Double] = [
    UsageBurn.fiveHour: 4, UsageBurn.sevenDay: 0.6,
  ]

  /// Percent used and hours to the reset for each window, read `age` hours ago. Spent at the
  /// `assumed` pace unless `rates` says otherwise; `[:]` leaves it to the windows' averages.
  private func account(
    _ id: String, fiveHour: Int? = 0, resetsIn fiveHourReset: Double = 4,
    weekly: Int = 0, weeklyResetsIn weeklyReset: Double = 96,
    models: [String: (percent: Int, resetsIn: Double)] = [:], model: String? = nil,
    rates: [UsageBurn.Key: Double] = assumed,
    reserve: Int = 0, active: Int = 0, age: Double = 0
  ) -> Candidate {
    Candidate(
      id: id,
      usage: AccountUsage(
        fiveHour: fiveHour.map { UsageWindow(percent: $0, resetsAt: hours(fiveHourReset)) },
        sevenDay: UsageWindow(percent: weekly, resetsAt: hours(weeklyReset)),
        models: models.mapValues {
          AccountUsage.ModelLimit(
            UsageWindow(percent: $0.percent, resetsAt: hours($0.resetsIn)), readAt: hours(-age))
        },
        readAt: hours(-age), source: .live),
      model: model, rates: rates, reserve: reserve, active: active)
  }

  private func unread(_ id: String, reserve: Int = 0, active: Int = 0) -> Candidate {
    Candidate(id: id, usage: nil, reserve: reserve, active: active)
  }

  private func choose(_ strategy: Strategy, _ candidates: Candidate...) -> String? {
    AccountRouting.choose(candidates, strategy: strategy, now: now)
  }

  // MARK: Blocked accounts

  @Test(arguments: AccountRouting.Strategy.allCases)
  func nothingToChooseFrom(_ strategy: AccountRouting.Strategy) {
    #expect(choose(strategy) == nil)
    #expect(choose(strategy, account("a", fiveHour: 100), account("b", weekly: 100)) == nil)
  }

  @Test(arguments: AccountRouting.Strategy.allCases)
  func eitherFullWindowBlocks(_ strategy: AccountRouting.Strategy) {
    let spare = account("spare", fiveHour: 60, weekly: 60)
    #expect(choose(strategy, account("a", fiveHour: 100), spare) == "spare")
    #expect(choose(strategy, account("a", weekly: 100), spare) == "spare")
  }

  @Test(arguments: AccountRouting.Strategy.allCases)
  func aRejectionBlocksWhateverThePercentage(_ strategy: AccountRouting.Strategy) {
    var refused = account("refused")
    refused.usage?.sevenDay?.isRejected = true
    #expect(choose(strategy, refused, account("spare", fiveHour: 60, weekly: 60)) == "spare")
    #expect(choose(strategy, refused) == nil)
  }

  @Test(arguments: AccountRouting.Strategy.allCases)
  func theReserveIsKeptInBothWindows(_ strategy: AccountRouting.Strategy) {
    #expect(choose(strategy, account("a", fiveHour: 80, reserve: 20)) == nil)
    #expect(choose(strategy, account("a", weekly: 80, reserve: 20)) == nil)
    #expect(choose(strategy, account("a", fiveHour: 79, weekly: 79, reserve: 20)) == "a")
    #expect(choose(strategy, unread("a", reserve: 100)) == nil)
  }

  @Test(arguments: AccountRouting.Strategy.allCases)
  func aStaleFullWindowBlocksUntilItsReset(_ strategy: AccountRouting.Strategy) {
    #expect(choose(strategy, account("a", weekly: 100, weeklyResetsIn: 1, age: 48)) == nil)
    #expect(choose(strategy, account("a", weekly: 100, weeklyResetsIn: -1, age: 48)) == "a")
  }

  @Test func anUndatedRejectionLastsOneWindow() {
    func refused(hoursAgo: Double) -> Candidate {
      Candidate(
        id: "a",
        usage: AccountUsage(
          fiveHour: UsageWindow(percent: 40, resetsAt: nil, isRejected: true), sevenDay: nil,
          readAt: hours(-hoursAgo), source: .live),
        reserve: 0, active: 0)
    }
    #expect(choose(.mostAvailable, refused(hoursAgo: 4)) == nil)
    #expect(choose(.mostAvailable, refused(hoursAgo: 6)) == "a")
  }

  @Test(arguments: AccountRouting.Strategy.allCases)
  func estimatesNeverBlock(_ strategy: AccountRouting.Strategy) {
    #expect(choose(strategy, account("a", fiveHour: 98, weekly: 98, active: 20)) == "a")
  }

  // MARK: Expiring first

  @Test func weeklyQuotaAboutToResetGoesFirst() {
    let later = account("later", weekly: 40, weeklyResetsIn: 120)
    let soon = account("soon", weekly: 40, weeklyResetsIn: 24)
    #expect(choose(.expiringFirst, later, soon) == "soon")
  }

  @Test func aFewPointsLeftAreNotWorthChasing() {
    let scraps = account("scraps", weekly: 95, weeklyResetsIn: 24)
    let plenty = account("plenty", weekly: 10, weeklyResetsIn: 120)
    #expect(choose(.expiringFirst, scraps, plenty) == "plenty")
  }

  /// Two sessions leave most of a day's 60 points unspent; twelve leave less than the next
  /// account would lose.
  @Test func sessionsAtWorkThatWillSpendItSpillOverToTheNextAccount() {
    let later = account("later", weekly: 40, weeklyResetsIn: 48)
    func soon(active: Int) -> Candidate {
      account("soon", weekly: 40, weeklyResetsIn: 24, active: active)
    }
    #expect(choose(.expiringFirst, later, soon(active: 0)) == "soon")
    #expect(choose(.expiringFirst, later, soon(active: 2)) == "soon")
    #expect(choose(.expiringFirst, later, soon(active: 12)) == "later")
  }

  /// 2026-12-20: an Ultra week at 69 % a day before its reset, nine sessions at work on it,
  /// lost a worker to a Team account whose week resets in five days. Nine sessions spending
  /// at the assumed pace would have filled it; at its own pace (69 points in 144.5 hours,
  /// whole account) they leave most of it.
  @Test func theAccountsOwnPaceSaysWhatItsSessionsWillSpend() {
    func personal(_ rates: [UsageBurn.Key: Double]) -> Candidate {
      account(
        "personal", fiveHour: nil, weekly: 69, weeklyResetsIn: 23.5, rates: rates, reserve: 5,
        active: 9)
    }
    let team = account(
      "team", fiveHour: 21, resetsIn: 4, weekly: 40, weeklyResetsIn: 134.5, rates: [:],
      reserve: 5, active: 1)
    #expect(choose(.expiringFirst, team, personal([:])) == "personal")
    #expect(choose(.expiringFirst, team, personal(Self.assumed)) == "team")
  }

  @Test func aLearnedPaceOutranksTheWindowsAverage() {
    func soon(_ rates: [UsageBurn.Key: Double]) -> Candidate {
      account("soon", fiveHour: nil, weekly: 50, weeklyResetsIn: 24, rates: rates, active: 4)
    }
    let later = account("later", fiveHour: nil, weekly: 50, weeklyResetsIn: 72, rates: [:])
    #expect(choose(.expiringFirst, later, soon([:])) == "soon")
    #expect(choose(.expiringFirst, later, soon([UsageBurn.sevenDay: 3])) == "later")
  }

  // MARK: A model's own limit

  /// The same accounts, a Fable session: the week Personal has left is not Fable's.
  @Test func aModelsOwnWeekCountsForThatModelOnly() {
    func personal(model: String) -> Candidate {
      account(
        "personal", fiveHour: nil, weekly: 69, weeklyResetsIn: 23.5,
        models: ["fable": (94, 23.5)], model: model, rates: [:], reserve: 5, active: 9)
    }
    func team(model: String) -> Candidate {
      account(
        "team", fiveHour: 21, resetsIn: 4, weekly: 40, weeklyResetsIn: 134.5,
        models: ["fable": (57, 134.5)], model: model, rates: [:], reserve: 5, active: 1)
    }
    let fable = "claude-fable-5-2"
    #expect(choose(.expiringFirst, team(model: fable), personal(model: fable)) == "team")
    #expect(choose(.mostAvailable, team(model: fable), personal(model: fable)) == "team")
    let opus = "claude-opus-5-5"
    #expect(choose(.expiringFirst, team(model: opus), personal(model: opus)) == "personal")
  }

  @Test(arguments: AccountRouting.Strategy.allCases)
  func aFullModelWeekBlocksThatModel(_ strategy: AccountRouting.Strategy) {
    func full(_ model: String?) -> Candidate {
      account("full", models: ["fable": (100, 24)], model: model)
    }
    #expect(choose(strategy, full("fable[1m]")) == nil)
    #expect(choose(strategy, full("claude-opus-5-5")) == "full")
    #expect(choose(strategy, full(nil)) == "full")
  }

  /// Both are likely to fill: the one whose window gives out for half an hour beats the one
  /// stopped for a day, though the latter has more points left now.
  @Test func amongTightAccountsTheShorterStopWins() {
    let day = account(
      "day", fiveHour: nil, weekly: 90, weeklyResetsIn: 24, rates: [UsageBurn.sevenDay: 3],
      active: 2)
    let halfHour = account("halfHour", fiveHour: 96, resetsIn: 0.5, weekly: 10, active: 2)
    #expect(choose(.expiringFirst, day, halfHour) == "halfHour")
    #expect(choose(.mostAvailable, day, halfHour) == "halfHour")
  }

  @Test func aNearlyFullFiveHourWindowGivesWayUnlessItResetsSoon() {
    let later = account("later", weekly: 40, weeklyResetsIn: 120)
    func soon(fiveHourResetsIn reset: Double) -> Candidate {
      account("soon", fiveHour: 92, resetsIn: reset, weekly: 40, weeklyResetsIn: 24)
    }
    #expect(choose(.expiringFirst, later, soon(fiveHourResetsIn: 4)) == "later")
    #expect(choose(.expiringFirst, later, soon(fiveHourResetsIn: 0.5)) == "soon")
  }

  @Test func imminentShortResetCanOutweighMoreWeeklyCapacity() {
    let later = account("later", fiveHour: 10, resetsIn: 3, weekly: 25, reserve: 10)
    let soon = account("soon", fiveHour: 55, resetsIn: 0.53, weekly: 40, reserve: 10)
    #expect(choose(.expiringFirst, later, soon) == "soon")
    let limited = account("limited", fiveHour: 55, resetsIn: 0.53, weekly: 98, reserve: 10)
    #expect(choose(.expiringFirst, later, limited) == "later")
  }

  @Test func equalWeeksAreSettledByTheFiveHourReset() {
    let later = account("later", fiveHour: 50, resetsIn: 4)
    let soon = account("soon", fiveHour: 50, resetsIn: 2)
    #expect(choose(.expiringFirst, later, soon) == "soon")
  }

  // MARK: Most available and balanced

  @Test func theTightestWindowDecidesWhatIsAvailable() {
    let shortWeek = account("shortWeek", fiveHour: 0, weekly: 70)
    let even = account("even", fiveHour: 50, weekly: 50)
    #expect(choose(.mostAvailable, shortWeek, even) == "even")
    #expect(choose(.balanced, shortWeek, even) == "even")
  }

  @Test func theReserveIsNotAvailable() {
    let reserved = account("reserved", weekly: 20, reserve: 50)
    #expect(choose(.mostAvailable, reserved, account("open", weekly: 40)) == "open")
  }

  @Test func balancedSpreadsSoonerThanMostAvailable() {
    let big = account("big", fiveHour: 10, weekly: 10, active: 2)
    let small = account("small", fiveHour: 60, weekly: 60)
    #expect(choose(.mostAvailable, small, big) == "big")
    #expect(choose(.balanced, big, small) == "small")
  }

  @Test func equalAccountsTakeTurns() {
    for strategy in [Strategy.expiringFirst, .mostAvailable, .balanced] {
      var active = [0, 0, 0]
      for _ in 0..<6 {
        let candidates = active.indices.map { account("\($0)", active: active[$0]) }
        let id = AccountRouting.choose(candidates, strategy: strategy, now: now)
        if let index = id.flatMap({ Int($0) }) { active[index] += 1 }
      }
      #expect(active == [2, 2, 2], "\(strategy)")
    }
  }

  // MARK: Preferred

  @Test func preferredKeepsTheOrderUntilBlocked() {
    let spare = account("spare")
    #expect(choose(.preferred, account("first", fiveHour: 95, active: 5), spare) == "first")
    #expect(choose(.preferred, account("first", age: 48), spare) == "first")
    #expect(choose(.preferred, account("first", fiveHour: 100), spare) == "spare")
  }

  @Test func preferredTakesAnUnreadAccountLast() {
    #expect(choose(.preferred, unread("first"), account("spare", weekly: 80)) == "spare")
    #expect(choose(.preferred, unread("first"), unread("second")) == "first")
  }

  // MARK: Stale and unknown

  @Test func anIdleAccountIsNotPassedOverForAnAgeingReading() {
    let busy = account("busy", fiveHour: 50, weekly: 60)
    #expect(choose(.mostAvailable, busy, account("idle", weekly: 10, age: 1)) == "idle")
    #expect(choose(.mostAvailable, account("old", age: 1), account("fresh")) == "fresh")
  }

  @Test func aReadingDaysOldIsOnlyAFallback() {
    let old = account("old", weekly: 10, weeklyResetsIn: 1, age: 160)
    #expect(choose(.mostAvailable, old, account("fresh", fiveHour: 60, weekly: 80)) == "fresh")
    #expect(choose(.mostAvailable, old, account("full", weekly: 100)) == "old")
  }

  @Test func anUnreadAccountComesAfterRoomAndBeforeNearlyFull() {
    for strategy in [Strategy.expiringFirst, .mostAvailable, .balanced] {
      #expect(choose(strategy, unread("unread"), account("room", weekly: 80)) == "room")
      #expect(choose(strategy, account("tight", fiveHour: 98), unread("unread")) == "unread")
      #expect(choose(strategy, unread("busy", active: 2), unread("quiet", active: 1)) == "quiet")
    }
  }

  @Test func oneWindowIsEnoughToJudgeBy() {
    var weekOnly = account("weekOnly", weekly: 30)
    weekOnly.usage?.fiveHour = nil
    #expect(choose(.mostAvailable, account("a", weekly: 60), weekOnly) == "weekOnly")
  }

  // MARK: Determinism

  @Test(arguments: AccountRouting.Strategy.allCases)
  func tiesGoToTheFirstListed(_ strategy: AccountRouting.Strategy) {
    #expect(choose(strategy, account("z"), account("a")) == "z")
    #expect(choose(strategy, account("a"), account("z")) == "a")
  }
}

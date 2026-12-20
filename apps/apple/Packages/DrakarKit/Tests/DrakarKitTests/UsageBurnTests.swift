import DrakarKit
import Foundation
import Testing

@Suite("Learning how fast an account's sessions spend its windows")
struct UsageBurnTests {
  private let start = Date(timeIntervalSince1970: 1_797_000_000)
  private func hours(_ count: Double) -> Date { start.addingTimeInterval(count * 3600) }

  private func reading(
    week: Int, at time: Double, resetsIn reset: Double = 100, fable: Int? = nil
  ) -> AccountUsage {
    let resetsAt = hours(reset)
    return AccountUsage(
      fiveHour: nil, sevenDay: UsageWindow(percent: week, resetsAt: resetsAt),
      models: fable.map { ["fable": UsageWindow(percent: $0, resetsAt: resetsAt)] } ?? [:],
      readAt: hours(time), source: .live)
  }

  @Test func aRiseSharedAmongTheSessionsAtWork() {
    var burn = UsageBurn()
    let changed1 = burn.observe(reading(week: 10, at: 0, fable: 20), working: 4)
    #expect(!changed1)
    let changed2 = burn.observe(reading(week: 14, at: 1, fable: 28), working: 4)
    #expect(changed2)
    #expect(burn.rates[UsageBurn.sevenDay] == 1)
    #expect(burn.rates[UsageBurn.model("fable")] == 2)
  }

  @Test func eachSampleMovesTheRatePartWay() {
    var burn = UsageBurn(rates: [UsageBurn.sevenDay: 1])
    burn.observe(reading(week: 10, at: 0), working: 1)
    burn.observe(reading(week: 21, at: 1), working: 1)
    #expect(abs((burn.rates[UsageBurn.sevenDay] ?? 0) - 4) < 0.0001)
  }

  /// Whole percents: a point in ten minutes is mostly rounding, and a reading catching up on
  /// a lagging one is no burst.
  @Test func aShortOrSmallRiseWaitsForMore() {
    var burn = UsageBurn()
    burn.observe(reading(week: 10, at: 0), working: 2)
    let changed3 = burn.observe(reading(week: 11, at: 0.5), working: 2)
    #expect(!changed3)
    let changed4 = burn.observe(reading(week: 13, at: 0.1), working: 2)
    #expect(!changed4)
    let changed5 = burn.observe(reading(week: 13, at: 1), working: 2)
    #expect(changed5)
    #expect(burn.rates[UsageBurn.sevenDay] == 1.5)
  }

  @Test func aQuietStretchTeachesASlowPace() {
    var burn = UsageBurn()
    burn.observe(reading(week: 10, at: 0), working: 1)
    let changed6 = burn.observe(reading(week: 10, at: 3), working: 1)
    #expect(changed6)
    #expect(burn.rates[UsageBurn.sevenDay] == 0)
  }

  @Test func nothingWorkingTeachesNothing() {
    var burn = UsageBurn()
    burn.observe(reading(week: 10, at: 0), working: 0)
    let changed7 = burn.observe(reading(week: 20, at: 2), working: 0)
    #expect(!changed7)
    #expect(burn.rates.isEmpty)
  }

  @Test func aNewWindowOrAnOlderReadingStartsNoSample() {
    var burn = UsageBurn()
    burn.observe(reading(week: 60, at: 0), working: 1)
    let changed8 = burn.observe(reading(week: 2, at: 1, resetsIn: 268), working: 1)
    #expect(!changed8)
    let changed9 = burn.observe(reading(week: 1, at: 0.5, resetsIn: 268), working: 1)
    #expect(!changed9)
    let changed10 = burn.observe(reading(week: 6, at: 2, resetsIn: 268), working: 1)
    #expect(changed10)
    #expect(burn.rates[UsageBurn.sevenDay] == 4)
  }
}

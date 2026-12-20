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
      models: fable.map {
        ["fable": .init(UsageWindow(percent: $0, resetsAt: resetsAt), readAt: hours(time))]
      } ?? [:],
      readAt: hours(time), source: .live)
  }

  /// Reads, then has `sessionHours` worked, then reads again; whether a rate changed.
  private func step(
    _ burn: inout UsageBurn, from first: AccountUsage, worked sessionHours: Double,
    to second: AccountUsage
  ) -> Bool {
    burn.observe(first)
    burn.accrue(sessionHours: sessionHours)
    return burn.observe(second)
  }

  @Test func aRiseOverTheSessionHoursWorked() {
    var burn = UsageBurn()
    let changed = step(
      &burn, from: reading(week: 10, at: 0, fable: 20), worked: 4,
      to: reading(week: 14, at: 1, fable: 28))
    #expect(changed)
    #expect(burn.rates[UsageBurn.sevenDay] == 1)
    #expect(burn.rates[UsageBurn.model("fable")] == 2)
  }

  /// A night with nothing working between two readings counts for nothing.
  @Test func idleHoursAreNotWorkedHours() {
    var burn = UsageBurn()
    let changed = step(
      &burn, from: reading(week: 10, at: 0), worked: 1, to: reading(week: 12, at: 14))
    #expect(changed)
    #expect(burn.rates[UsageBurn.sevenDay] == 2)
  }

  @Test func eachSampleMovesTheRatePartWay() {
    var burn = UsageBurn(rates: [UsageBurn.sevenDay: 1])
    _ = step(&burn, from: reading(week: 10, at: 0), worked: 1, to: reading(week: 21, at: 1))
    #expect(abs((burn.rates[UsageBurn.sevenDay] ?? 0) - 4) < 0.0001)
  }

  /// Whole percents: a point in a few minutes of work is mostly rounding.
  @Test func aShortOrSmallRiseWaitsForMore() {
    var burn = UsageBurn()
    var changed = step(
      &burn, from: reading(week: 10, at: 0), worked: 1, to: reading(week: 11, at: 1))
    #expect(!changed)
    burn.accrue(sessionHours: 0.1)
    changed = burn.observe(reading(week: 10, at: 1.5))
    #expect(!changed)
    changed = burn.observe(reading(week: 13, at: 2))
    #expect(changed)
    #expect(abs((burn.rates[UsageBurn.sevenDay] ?? 0) - 3 / 1.1) < 0.0001)
  }

  @Test func aQuietStretchTeachesASlowPace() {
    var burn = UsageBurn()
    let changed = step(
      &burn, from: reading(week: 10, at: 0), worked: 3, to: reading(week: 10, at: 3))
    #expect(changed)
    #expect(burn.rates[UsageBurn.sevenDay] == 0)
  }

  /// Spent by someone else while nothing of Drakar's worked: left out, and not counted
  /// against the sessions that work next.
  @Test func pointsSpentWhileNothingWorkedAreLeftOut() {
    var burn = UsageBurn()
    var changed = step(
      &burn, from: reading(week: 10, at: 0), worked: 0, to: reading(week: 20, at: 2))
    #expect(!changed)
    burn.accrue(sessionHours: 2)
    changed = burn.observe(reading(week: 22, at: 4))
    #expect(changed)
    #expect(burn.rates[UsageBurn.sevenDay] == 1)
  }

  @Test func aNewWindowOrAnOlderReadingStartsNoSample() {
    var burn = UsageBurn()
    var changed = step(
      &burn, from: reading(week: 60, at: 0), worked: 1, to: reading(week: 2, at: 1, resetsIn: 268))
    #expect(!changed)
    burn.accrue(sessionHours: 1)
    changed = burn.observe(reading(week: 1, at: 0.5, resetsIn: 268))
    #expect(!changed)
    changed = burn.observe(reading(week: 6, at: 2, resetsIn: 268))
    #expect(changed)
    #expect(burn.rates[UsageBurn.sevenDay] == 4)
  }
}

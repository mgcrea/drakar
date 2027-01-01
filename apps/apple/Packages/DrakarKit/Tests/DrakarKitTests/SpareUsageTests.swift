import DrakarKit
import Foundation
import Testing

@Suite("What a plan leaves unused at its reset")
struct SpareUsageTests {
  private let now = Date(timeIntervalSince1970: 1_797_000_000)

  private func week(
    _ percent: Int, resetsIn hours: Double?, readAgo: Double = 0, rate: Double? = nil,
    wearsOut: Bool = false
  ) -> SpareUsage.Limit {
    SpareUsage.Limit(
      UsageWindow(percent: percent, resetsAt: hours.map { now.addingTimeInterval($0 * 3600) }),
      hours: 168, readAt: now.addingTimeInterval(-readAgo * 3600), rate: rate, wearsOut: wearsOut)
  }

  private func fiveHours(_ percent: Int, resetsIn hours: Double = 3) -> SpareUsage.Limit {
    SpareUsage.Limit(
      UsageWindow(percent: percent, resetsAt: now.addingTimeInterval(hours * 3600)), hours: 5,
      readAt: now)
  }

  private func points(_ limits: SpareUsage.Limit..., reserve: Int = 10, active: Int = 0) -> Double?
  {
    SpareUsage.points(
      limits.map { limit in
        var limit = limit
        limit.active = active
        return limit
      }, reserve: reserve, now: now)
  }

  @Test func aWeekIsProjectedAtItsPace() throws {
    // Half the week gone: 20 % becomes 40 %, and the reserve is kept.
    #expect(SpareUsage.pace(week(20, resetsIn: 84), now: now) == 40)
    #expect(points(week(20, resetsIn: 84)) == 50)
    // Grok as it was seen: 67 % with three days to go runs out.
    #expect(try #require(points(week(67, resetsIn: 72))) < 0)
  }

  @Test func aWeekJustBegunGoesByWhatIsLeft() throws {
    #expect(SpareUsage.pace(week(2, resetsIn: 160), now: now) == nil)
    #expect(try #require(points(week(2, resetsIn: 160))) >= SpareUsage.plenty)
    #expect(points(week(25, resetsIn: 160)) == SpareUsage.plenty)
    #expect(try #require(points(week(30, resetsIn: 160))) < SpareUsage.plenty)
    // The reserve still counts.
    #expect(points(week(10, resetsIn: 160), reserve: 80) == 10)
    // Not begun, or begun again since the reading.
    #expect(points(week(0, resetsIn: nil)) == 50)
    #expect(points(week(90, resetsIn: -1, readAgo: 2)) == 50)
  }

  @Test func theLimitWithTheLeastToSpareSpeaks() throws {
    #expect(try #require(points(week(10, resetsIn: 84), fiveHours(80))) == 10)
    #expect(points(week(10, resetsIn: 84), fiveHours(20)) == 70)
    #expect(try #require(points(week(10, resetsIn: 84), week(60, resetsIn: 84))) < 0)
  }

  @Test func sessionsAtWorkTakeTheirShare() {
    #expect(points(week(20, resetsIn: 84, rate: 2), active: 3) == 20)
    // No further than the reset.
    #expect(points(week(0, resetsIn: 1, rate: 2), active: 3) == 84)
    #expect(points(week(0, resetsIn: 84, rate: 0), fiveHours(0), active: 2) == 74)
  }

  @Test func anOldReadingWearsOut() {
    #expect(points(week(0, resetsIn: 84, readAgo: 10, rate: 2, wearsOut: true)) == 70)
    #expect(points(week(0, resetsIn: 84, readAgo: 10, rate: 2)) == 90)
    // From the reset on, when it emptied after the reading.
    #expect(points(week(90, resetsIn: -3, readAgo: 10, rate: 2, wearsOut: true)) == 44)
  }

  @Test func whatIsNotKnownIsNotSpare() {
    #expect(points(fiveHours(0)) == nil)
    #expect(points(week(40, resetsIn: nil)) == nil)
    var refused = week(10, resetsIn: 84)
    refused.window.isRejected = true
    #expect(points(refused) == 0)
  }
}

import Foundation

/// How much of a plan would go unused at its reset: what Use Spare Usage goes by.
///
/// A plan's week is projected to its reset at its average pace so far, and what the sessions
/// working now are about to spend is taken off. Its 5-hour window, and a week a model has to
/// itself, must have room too, so the limit with the least to spare speaks for the plan.
///
/// An estimate that only ranks: whether a plan may be used at all is decided elsewhere.
public enum SpareUsage {
  /// Points to spare from which a plan has plenty left, and under which one that had is done:
  /// apart, so that a plan at the edge does not go in and out at every reading.
  public static let plenty: Double = 25
  public static let enough: Double = 15

  /// A window in its first day has no pace to project. It has plenty with this much left.
  static let freshPlenty: Double = 75
  static let settled: Double = 24

  public struct Limit: Sendable, Equatable {
    public var window: UsageWindow
    public var hours: Double
    public var readAt: Date
    /// Points one working session spends in an hour (`UsageBurn`); nil when not learned.
    public var rate: Double?
    /// Nothing reads this plan again while no session runs on it. What may have been spent
    /// since counts as one session's work, so that an old reading wears out.
    public var wearsOut: Bool
    /// Sessions working now that spend from it: a week of Opus's own is none of Sonnet's.
    public var active: Int

    public init(
      _ window: UsageWindow, hours: Double, readAt: Date, rate: Double? = nil,
      wearsOut: Bool = false, active: Int = 0
    ) {
      self.window = window
      self.hours = hours
      self.readAt = readAt
      self.rate = rate
      self.wearsOut = wearsOut
      self.active = max(active, 0)
    }

    var isLong: Bool { hours > 24 }
    /// Until a plan has taught its own: near the highest the accounts measured so far spend
    /// (1.0 and 1.6 points of a week, 8.1 of a 5-hour window).
    var pointsPerHour: Double { rate ?? (isLong ? 1.5 : 8) }
  }

  /// Percent of `limit` used by its reset at the pace so far, which can be over 100. Nil when
  /// it has no pace: no reset known, one passed since the reading, or under a day of use.
  public static func pace(_ limit: Limit, now: Date) -> Double? {
    guard let resetsAt = limit.window.resetsAt, resetsAt > now else { return nil }
    // As it was read: time nobody looked at is not time nothing was spent.
    let ran = limit.hours - resetsAt.timeIntervalSince(limit.readAt) / 3600
    guard ran >= settled else { return nil }
    return Double(limit.window.percent) * limit.hours / ran
  }

  /// Points of the plan left to spare above `reserve`. Nil when its limits do not say: none lasts longer than a day, or one is in use with no
  /// reset known.
  public static func points(_ limits: [Limit], reserve: Int, now: Date) -> Double? {
    guard limits.contains(where: \.isLong) else { return nil }
    var least = Double.infinity
    for limit in limits {
      guard let points = points(limit, reserve: reserve, now: now) else {
        return nil
      }
      least = min(least, points)
    }
    return least
  }

  private static func points(_ limit: Limit, reserve: Int, now: Date) -> Double? {
    let window = limit.window.current(at: now)
    if window.isRejected { return 0 }
    let resetsAt = window.resetsAt
    // In use with no reset known: no telling how long the rest must last.
    if resetsAt == nil, window.percent > 0 { return nil }

    let left = Double(100 - window.percent)
    var points = left - Double(reserve)
    if limit.isLong {
      if let pace = pace(limit, now: now) {
        points = 100 - Double(reserve) - pace
      } else {
        points = min(points, left - freshPlenty + plenty)
      }
    }

    // A 5-hour window is back soon and each start looks again: an hour ahead is enough.
    let ahead = min(
      resetsAt.map { $0.timeIntervalSince(now) / 3600 } ?? limit.hours,
      limit.isLong ? 5 : 1)
    points -= Double(limit.active) * limit.pointsPerHour * ahead
    if limit.wearsOut {
      // Since the reset, when the window emptied after the reading.
      let since = limit.window.resetsAt.flatMap { $0 <= now ? $0 : nil } ?? limit.readAt
      let hours = max(now.timeIntervalSince(max(since, limit.readAt)) / 3600, 0)
      points -= hours * limit.pointsPerHour
    }
    return points
  }
}

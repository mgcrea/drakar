import Foundation

/// How fast one working session spends each of an account's plan windows, learned from the
/// account's own readings, so that routing can tell whether the sessions already on it will
/// use what is left before the reset. Plans differ by far more than any constant could
/// cover: an Ultra week lasts ten sessions all day, a Team one a single session.
///
/// The owner counts the session-hours worked on the account as they pass (`accrue`), so that
/// a night or a lunch with nothing working counts for nothing. Between two readings of the
/// same window (same reset), the rise in its percentage over the session-hours worked between
/// them is one sample; the rate moves part of the way toward each. Points spent while nothing
/// of Drakar's worked (a terminal's session) are left out, and ones spent beside Drakar's
/// count against them, which errs toward caution.
public struct UsageBurn: Sendable, Equatable {
  /// `five_hour`, `seven_day`, or `model:<family>` for a model's own weekly limit.
  public typealias Key = String

  public static let fiveHour: Key = "five_hour"
  public static let sevenDay: Key = "seven_day"
  public static func model(_ family: String) -> Key { "model:" + family }

  /// Points of each window one working session spends in an hour.
  public private(set) var rates: [Key: Double]
  /// Session-hours worked on the account since this value was made; each anchor keeps where
  /// it stood.
  private var worked: Double = 0
  private var anchors: [Key: Anchor] = [:]

  private struct Anchor: Sendable, Equatable {
    var percent: Int
    var resetsAt: Date
    var at: Date
    var worked: Double
  }

  /// A sample spans at least this many points, or `longEnough` session-hours: whole percents
  /// would make a shorter one mostly rounding.
  static let enoughPoints = 2
  static let longEnough: Double = 2
  static let shortest: Double = 0.25
  /// How far one sample moves the rate.
  static let weight = 0.3

  public init(rates: [Key: Double] = [:]) {
    self.rates = rates
  }

  /// Counts `sessionHours` of work on the account: sessions working times the time passed.
  public mutating func accrue(sessionHours: Double) {
    worked += max(sessionHours, 0)
  }

  /// Takes a reading in. Returns whether a rate changed.
  @discardableResult
  public mutating func observe(_ usage: AccountUsage) -> Bool {
    var windows: [(Key, UsageWindow, Date)] = []
    if let window = usage.fiveHour { windows.append((Self.fiveHour, window, usage.readAt)) }
    if let window = usage.sevenDay { windows.append((Self.sevenDay, window, usage.readAt)) }
    for (family, limit) in usage.models {
      windows.append((Self.model(family), limit.window, limit.readAt))
    }
    var changed = false
    for (key, window, readAt) in windows where observe(window, key, at: readAt) {
      changed = true
    }
    return changed
  }

  private mutating func observe(_ window: UsageWindow, _ key: Key, at: Date) -> Bool {
    guard let resetsAt = window.resetsAt, resetsAt > at else {
      anchors[key] = nil
      return false
    }
    let reading = Anchor(percent: window.percent, resetsAt: resetsAt, at: at, worked: worked)
    guard let anchor = anchors[key] else {
      anchors[key] = reading
      return false
    }
    // The same reading again, or an older one arriving late (a cache behind a live event).
    guard at > anchor.at else { return false }
    let points = reading.percent - anchor.percent
    // A new window, or one that went down (a reset the dates missed): start again. A point
    // down is the cache and a live event rounding the same use apart.
    guard abs(anchor.resetsAt.timeIntervalSince(resetsAt)) < 120, points >= -1 else {
      anchors[key] = reading
      return false
    }
    let hours = worked - anchor.worked
    guard hours > 0 else {
      // Spent while nothing of Drakar's worked: whose it was, it does not say.
      if points > 0 { anchors[key] = reading }
      return false
    }
    guard hours >= Self.shortest, points >= Self.enoughPoints || hours >= Self.longEnough else {
      return false
    }
    anchors[key] = reading
    let sample = min(Double(max(points, 0)) / hours, 100)
    rates[key] = rates[key].map { $0 + (sample - $0) * Self.weight } ?? sample
    return true
  }
}

import Foundation

/// How fast one working session spends each of an account's plan windows, learned from the
/// account's own readings, so that routing can tell whether the sessions already on it will
/// use what is left before the reset. Plans differ by far more than any constant could
/// cover: an Ultra week lasts ten sessions all day, a Team one a single session.
///
/// Between two readings of the same window (same reset), the rise in its percentage over the
/// hours between them, shared among the sessions working at either end, is one sample; the
/// rate moves part of the way toward each. Sessions Drakar does not see (a terminal's) count
/// against the ones it does, which errs toward caution.
public struct UsageBurn: Sendable, Equatable {
  /// `five_hour`, `seven_day`, or `model:<family>` for a model's own weekly limit.
  public typealias Key = String

  public static let fiveHour: Key = "five_hour"
  public static let sevenDay: Key = "seven_day"
  public static func model(_ family: String) -> Key { "model:" + family }

  /// Points of each window one working session spends in an hour.
  public private(set) var rates: [Key: Double]
  private var anchors: [Key: Anchor] = [:]

  private struct Anchor: Sendable, Equatable {
    var percent: Int
    var resetsAt: Date
    var at: Date
    var working: Int
  }

  /// A sample spans at least this many points, or `longEnough` hours: whole percents would
  /// make a shorter one mostly rounding.
  static let enoughPoints = 2
  static let longEnough: Double = 2
  /// Never shorter: a reading that catches up on a lagging one is no burst.
  static let shortest: Double = 0.25
  /// How far one sample moves the rate.
  static let weight = 0.3

  public init(rates: [Key: Double] = [:]) {
    self.rates = rates
  }

  /// Takes a reading in; `working` is how many sessions are at work on the account now.
  /// Returns whether a rate changed.
  @discardableResult
  public mutating func observe(_ usage: AccountUsage, working: Int) -> Bool {
    var windows: [(Key, UsageWindow)] = []
    if let window = usage.fiveHour { windows.append((Self.fiveHour, window)) }
    if let window = usage.sevenDay { windows.append((Self.sevenDay, window)) }
    for (family, window) in usage.models { windows.append((Self.model(family), window)) }
    var changed = false
    for (key, window) in windows {
      if observe(window, key, at: usage.readAt, working: max(working, 0)) { changed = true }
    }
    return changed
  }

  private mutating func observe(_ window: UsageWindow, _ key: Key, at: Date, working: Int)
    -> Bool
  {
    guard let resetsAt = window.resetsAt, resetsAt > at else {
      anchors[key] = nil
      return false
    }
    let reading = Anchor(percent: window.percent, resetsAt: resetsAt, at: at, working: working)
    guard let anchor = anchors[key] else {
      anchors[key] = reading
      return false
    }
    // An older reading arriving late (a cache behind a live event) says nothing new.
    guard at > anchor.at else { return false }
    // A new window, or one that went down (a reset the dates missed): start again.
    guard abs(anchor.resetsAt.timeIntervalSince(resetsAt)) < 120, reading.percent >= anchor.percent
    else {
      anchors[key] = reading
      return false
    }
    let hours = at.timeIntervalSince(anchor.at) / 3600
    let points = reading.percent - anchor.percent
    guard hours >= Self.shortest, points >= Self.enoughPoints || hours >= Self.longEnough else {
      return false
    }
    anchors[key] = reading
    let sessions = Double(anchor.working + working) / 2
    // Nothing of Drakar's was working: whoever spent it, it says nothing per session.
    guard sessions > 0 else { return false }
    let sample = min(Double(points) / hours / sessions, 100)
    rates[key] = rates[key].map { $0 + (sample - $0) * Self.weight } ?? sample
    return true
  }
}

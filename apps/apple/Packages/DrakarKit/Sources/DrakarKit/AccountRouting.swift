import Foundation

/// Which Claude account a new session should start on, from what is known of each one's plan
/// windows and the sessions already at work on it.
///
/// Pure and deterministic: the same candidates, strategy and `now` give the same answer, and
/// every tie goes to the candidate listed first.
///
/// **A block is a fact, an estimate only ranks.** An account is left out when a window that has
/// not reset is rejected, full, or down to its reserve. A stale reading can still do that, since
/// use only grows until the reset. What sessions at work will spend, and what may have been
/// spent since a stale reading, are guesses: they move an account down the order and never
/// leave it out.
public enum AccountRouting {
  public enum Strategy: String, Codable, CaseIterable, Sendable {
    /// Prefer unused capacity near either reset, shared among working sessions.
    case expiringFirst
    /// The account whose tightest window has the most left once its sessions are paid for.
    case mostAvailable
    /// The account whose tightest window gives each of its sessions the largest share.
    case balanced
    /// The first account in the caller's order that is not blocked. One whose usage was never
    /// read waits behind those known to have room.
    case preferred
  }

  public struct Candidate: Sendable, Equatable {
    public var id: String
    public var usage: AccountUsage?
    /// Percentage points of each window to leave untouched, 0–100. At 100 the account is
    /// never chosen.
    public var reserve: Int
    /// Sessions at work on the account now.
    public var active: Int

    public init(id: String, usage: AccountUsage?, reserve: Int, active: Int) {
      self.id = id
      self.usage = usage
      self.reserve = min(max(reserve, 0), 100)
      self.active = max(active, 0)
    }
  }

  /// The id to start on, or nil when every candidate is blocked. `candidates` come in order of
  /// preference.
  public static func choose(_ candidates: [Candidate], strategy: Strategy, now: Date) -> String? {
    var best: (id: String, rank: Rank)?
    for candidate in candidates {
      guard let rank = rank(candidate, strategy: strategy, now: now) else { continue }
      // Strictly better only, so that a tie stays with the earlier candidate.
      if let current = best, !current.rank.isWorse(than: rank) { continue }
      best = (candidate.id, rank)
    }
    return best?.id
  }

  // MARK: - Ranking

  private enum Standing: Int {
    /// Not blocked, but the sessions at work and the new one would likely fill a window.
    case tight
    /// Never read, or read too long ago to say.
    case unknown
    case roomy
  }

  private struct Rank {
    var standing: Standing
    /// Compared in order; higher is better.
    var scores: [Double] = []

    func isWorse(than other: Rank) -> Bool {
      if standing != other.standing { return standing.rawValue < other.standing.rawValue }
      return scores.lexicographicallyPrecedes(other.scores)
    }
  }

  private static func rank(_ candidate: Candidate, strategy: Strategy, now: Date) -> Rank? {
    guard candidate.reserve < 100 else { return nil }
    let weekly = candidate.usage.flatMap { usage in
      usage.sevenDay.map { Room($0, .sevenDay, of: usage, reserve: candidate.reserve, now: now) }
    }
    let fiveHour = candidate.usage.flatMap { usage in
      usage.fiveHour.map { Room($0, .fiveHour, of: usage, reserve: candidate.reserve, now: now) }
    }
    let rooms = [weekly, fiveHour].compactMap(\.self)
    guard !rooms.contains(where: \.isBlocked) else { return nil }

    if strategy == .preferred { return Rank(standing: rooms.isEmpty ? .unknown : .roomy) }

    // The new session counts too.
    let sessions = Double(candidate.active) + 1
    let unknown = Rank(standing: .unknown, scores: [-sessions])
    guard let tightest = rooms.map(\.left).min(),
      let afterLoad = rooms.map({ $0.left - sessions * $0.sessionCost }).min()
    else { return unknown }

    if afterLoad < 0 {
      // Tight only because the reading is old: that is not knowing, rather than being full.
      let asRead = rooms.allSatisfy { $0.left + $0.drift - sessions * $0.sessionCost >= 0 }
      return asRead ? unknown : Rank(standing: .tight, scores: [afterLoad])
    }

    let scores =
      switch strategy {
      case .expiringFirst:
        // Scale each rate by its window length so equal fractions of a window
        // remaining have equal weight, even though a week is much longer.
        [rooms.reduce(0.0) { $0 + $1.urgency } / sessions]
      case .mostAvailable: [afterLoad]
      case .balanced: [tightest / sessions]
      case .preferred: [Double]()
      }
    return Rank(standing: .roomy, scores: scores)
  }

  // MARK: - Windows

  private struct Window {
    var hours: Double
    /// Points of the window one working session is assumed to spend in an hour. Rough on
    /// purpose: plans and models differ, and this only orders accounts. Five sessions working
    /// for a whole 5-hour window fill it.
    var burnPerHour: Double

    static let fiveHour = Window(hours: 5, burnPerHour: 4)
    static let sevenDay = Window(hours: 168, burnPerHour: 0.6)
  }

  /// What one window has left above the reserve.
  private struct Room {
    var isBlocked: Bool
    /// Points left above the reserve, less `drift`.
    var left: Double
    /// Points that may have been spent since a stale reading.
    var drift: Double
    /// Points one session is expected to spend before the window resets, looking at most five
    /// hours ahead.
    var sessionCost: Double
    let urgency: Double

    init(
      _ window: UsageWindow, _ kind: Window, of usage: AccountUsage, reserve: Int, now: Date
    ) {
      // A window is never longer than its length, so one read without a reset date has reset
      // by then. Otherwise an old rejection without a date would block its account for good.
      var dated = window
      let resetsAt = window.resetsAt ?? usage.readAt.addingTimeInterval(kind.hours * 3600)
      dated.resetsAt = resetsAt
      let current = dated.current(at: now)
      let hasReset = resetsAt <= now

      let headroom = Double(100 - current.percent - reserve)
      isBlocked = current.isRejected || headroom <= 0

      // Since the reset, when the window emptied after the reading.
      let knownAt = hasReset ? max(resetsAt, usage.readAt) : usage.readAt
      let age = max(now.timeIntervalSince(knownAt) / 3600, 0)
      drift = usage.isStale(at: now) ? min(age, kind.hours) * kind.burnPerHour : 0
      left = headroom - drift

      let hoursToReset =
        hasReset ? kind.hours : min(resetsAt.timeIntervalSince(now) / 3600, kind.hours)
      urgency = left * kind.hours / max(hoursToReset, 0.5)
      sessionCost = min(hoursToReset, 5) * kind.burnPerHour
    }
  }
}

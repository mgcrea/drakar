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
/// leave it out. They come from the account's own pace (`UsageBurn`, else the window's average
/// so far), since one plan's week lasts ten times another's.
public enum AccountRouting {
  public enum Strategy: String, Codable, CaseIterable, Sendable {
    /// Prefer capacity that would go unused before its reset, once the sessions already at
    /// work on the account have spent theirs.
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
    /// The model the session would start on, for the weekly limit some models have to
    /// themselves (`AccountUsage.models`); nil when not known.
    public var model: String?
    /// Learned points per working session per hour, by `UsageBurn.Key`.
    public var rates: [UsageBurn.Key: Double]
    /// Percentage points of each window to leave untouched, 0–100. At 100 the account is
    /// never chosen.
    public var reserve: Int
    /// Sessions working on the account now.
    public var active: Int

    public init(
      id: String, usage: AccountUsage?, model: String? = nil,
      rates: [UsageBurn.Key: Double] = [:], reserve: Int, active: Int
    ) {
      self.id = id
      self.usage = usage
      self.model = model
      self.rates = rates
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
    var rooms: [Room] = []
    if let usage = candidate.usage {
      func add(_ window: UsageWindow?, _ kind: Window, _ key: UsageBurn.Key, readAt: Date) {
        guard let window else { return }
        rooms.append(
          Room(
            window, kind, readAt: readAt,
            isStale: usage.source != .sessionLog && now.timeIntervalSince(readAt) > 600,
            rate: candidate.rates[key], active: candidate.active, reserve: candidate.reserve,
            now: now))
      }
      add(usage.sevenDay, .sevenDay, UsageBurn.sevenDay, readAt: usage.readAt)
      add(usage.fiveHour, .fiveHour, UsageBurn.fiveHour, readAt: usage.readAt)
      if let family = candidate.model.flatMap(AccountUsage.modelFamily),
        let limit = usage.models[family]
      {
        add(limit.window, .sevenDay, UsageBurn.model(family), readAt: limit.readAt)
      }
    }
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
      if asRead { return unknown }
      // A window the load fills stops its sessions until it resets: the sooner, the better.
      let stopped =
        rooms.filter { $0.left - sessions * $0.sessionCost < 0 }
        .map(\.hoursToReset).max() ?? 0
      return Rank(standing: .tight, scores: [-stopped, afterLoad])
    }

    let scores =
      switch strategy {
      case .expiringFirst:
        // What would go unused before each reset once the sessions already at work have
        // spent theirs, weighted by how soon it is lost. A week and a model's own week are
        // spent together, so the tighter one counts.
        [
          (rooms.filter { !$0.kind.isWeekly }.map { $0.unused(by: candidate.active) }
            .reduce(0, +))
            + (rooms.filter(\.kind.isWeekly).map { $0.unused(by: candidate.active) }.min() ?? 0),
          // Then, as with nothing to lose, where the new session has the most room.
          afterLoad,
        ]
      case .mostAvailable: [afterLoad]
      case .balanced: [tightest / sessions]
      case .preferred: [Double]()
      }
    return Rank(standing: .roomy, scores: scores)
  }

  // MARK: - Windows

  private struct Window {
    var hours: Double
    /// Points of the window one working session is assumed to spend in an hour, when the
    /// account has taught nothing better. Rough on purpose: plans and models differ. Five
    /// sessions working for a whole 5-hour window fill it.
    var burnPerHour: Double
    /// How long a window must have run before its average says how fast it is spent.
    var settled: Double

    var isWeekly: Bool { hours > 24 }

    static let fiveHour = Window(hours: 5, burnPerHour: 4, settled: 1)
    static let sevenDay = Window(hours: 168, burnPerHour: 0.6, settled: 24)
  }

  /// What one window has left above the reserve.
  private struct Room {
    let kind: Window
    var isBlocked: Bool
    /// Points left above the reserve, less `drift`.
    var left: Double
    /// Points that may have been spent since a stale reading.
    var drift: Double
    /// Points one session is expected to spend before the window resets, looking at most five
    /// hours ahead.
    var sessionCost: Double
    var hoursToReset: Double

    /// `rate` is the account's learned one; without it, the window's own average so far,
    /// shared among the sessions at work now; failing that, the window's assumed one.
    init(
      _ window: UsageWindow, _ kind: Window, readAt: Date, isStale: Bool, rate learned: Double?,
      active: Int, reserve: Int, now: Date
    ) {
      self.kind = kind
      // A window is never longer than its length, so one read without a reset date has reset
      // by then. Otherwise an old rejection without a date would block its account for good.
      var dated = window
      let resetsAt = window.resetsAt ?? readAt.addingTimeInterval(kind.hours * 3600)
      dated.resetsAt = resetsAt
      let current = dated.current(at: now)
      let hasReset = resetsAt <= now

      let headroom = Double(100 - current.percent - reserve)
      isBlocked = current.isRejected || headroom <= 0

      hoursToReset =
        hasReset ? kind.hours : min(resetsAt.timeIntervalSince(now) / 3600, kind.hours)

      // How long the window had run when it was read, for its average.
      let ran = window.resetsAt.map { kind.hours - $0.timeIntervalSince(readAt) / 3600 }
      let average =
        !hasReset && current.percent > 0 && (ran ?? 0) >= kind.settled
        ? Double(current.percent) / (ran ?? 1) / Double(max(active, 1)) : nil
      let rate = learned ?? average ?? kind.burnPerHour

      // Since the reset, when the window emptied after the reading.
      let knownAt = hasReset ? max(resetsAt, readAt) : readAt
      let age = max(now.timeIntervalSince(knownAt) / 3600, 0)
      drift = isStale ? min(age, kind.hours) * rate : 0
      left = headroom - drift
      sessionCost = min(hoursToReset, 5) * rate
    }

    /// Points left once `active` sessions have spent theirs, weighted so that equal shares of
    /// a window left have equal weight whatever its length, and a sooner reset weighs more.
    func unused(by active: Int) -> Double {
      max(left - Double(active) * sessionCost, 0) * kind.hours / max(hoursToReset, 0.5)
    }
  }
}

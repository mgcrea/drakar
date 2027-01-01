import DrakarKit
import Foundation

/// Whether a team worker's provider still has plan allowance, from the usage `AccountStore`
/// last read, so a lead is not handed a worker its provider will refuse, and so that agents do
/// not spend what the person keeps for themselves.
///
/// A window blocks when it was read exhausted (rejected by the CLI, at 100 %, or down to the
/// agent's reserve) and has not reset since:
/// - **Known reset**: blocks until that reset, however old the reading. Use only grows inside a
///   window, so an exhausted one stays exhausted until it rolls over.
/// - **No known reset**: nothing says when it clears, so it blocks only while the reading is
///   younger than `undatedTrust`. An old undated refusal would otherwise block for ever.
///
/// A long window that is not exhausted but would be before its reset, at the pace so far, only
/// ranks its agent behind the others (`paceWarning`).
///
/// Claude Code is not judged here: its accounts and routing are handled elsewhere.
@MainActor
enum WorkerCapacity {
  /// How long an exhausted window with no known reset is believed.
  static let undatedTrust: TimeInterval = 10 * 60
  /// Percent of a long window used before its pace says anything: a few points spent in its
  /// first hours would read as running out.
  static let paceFloor = 20
  static let defaultReserve = 10

  /// The setting holding the percent of `agent`'s windows no worker is started on. Claude
  /// Code's are per account (`ClaudeRouting`).
  static func reserveKey(_ agent: AgentKind) -> String {
    "drakar.routing.reserve.agent.\(agent.rawValue)"
  }

  static func reserve(for agent: AgentKind, in defaults: UserDefaults) -> Int {
    let saved = defaults.object(forKey: reserveKey(agent)) as? Int ?? defaultReserve
    return min(max(saved, 0), 90)
  }

  /// A short sentence saying why `worker` cannot run now, or nil when nothing known stops it.
  /// `reserve`: the percent of each window to leave untouched.
  static func blockedReason(
    for worker: TeamWorker, store: AccountStore, now: Date, reserve: Int = 0,
    agyDefault: String? = ClaudeChoice.agyDefaultModel
  ) -> String? {
    guard let (limits, readAt) = limits(of: worker, store: store, agyDefault: agyDefault) else {
      return nil
    }
    return reason(
      agent: worker.agent, limits: limits, readAt: readAt, reserve: reserve, now: now)
  }

  /// Why `worker` had better wait for the others: a week or a month of its provider's that
  /// runs out before it resets, should it go on being spent as it was so far.
  static func paceWarning(
    for worker: TeamWorker, store: AccountStore, now: Date,
    agyDefault: String? = ClaudeChoice.agyDefaultModel
  ) -> String? {
    guard let (limits, readAt) = limits(of: worker, store: store, agyDefault: agyDefault) else {
      return nil
    }
    return limits.lazy.compactMap { limit in
      paceWarning(
        [worker.agent.name, limit.name].joined(separator: " "), limit.window,
        length: limit.length, readAt: readAt, now: now)
    }.first
  }

  static func paceWarning(
    _ label: String, _ window: UsageWindow?, length: TimeInterval?, readAt: Date, now: Date
  ) -> String? {
    guard let window, let length, let resetsAt = window.resetsAt, resetsAt > now,
      window.percent >= paceFloor
    else { return nil }
    // Counted when it was read. Read before the window began, it says nothing of this one.
    let ran = length - resetsAt.timeIntervalSince(readAt)
    guard ran > 0, Double(window.percent) * length / ran > 100 else { return nil }
    let countdown = UsageCountdown.text(from: now, to: resetsAt)
    return String(
      localized:
        "\(label) limit \(window.percent)% used, on pace to run out before it resets in \(countdown)"
    )
  }

  static let week: TimeInterval = 7 * 24 * 3600
  private static let month: TimeInterval = 30 * 24 * 3600

  private static func limits(
    of worker: TeamWorker, store: AccountStore, agyDefault: String?
  ) -> (limits: [Limit], readAt: Date)? {
    switch worker.agent {
    case .claude:
      return nil
    case .codex:
      guard let usage = store.codexUsage?.usage else { return nil }
      return (
        [
          Limit(name: fiveHourName, window: usage.fiveHour, isShort: true),
          Limit(name: weeklyName, window: usage.sevenDay, length: week),
        ], usage.readAt
      )
    case .grok:
      guard let usage = store.grokUsage else { return nil }
      let (name, length): (String, TimeInterval?) =
        switch usage.period {
        case .weekly: (weeklyName, week)
        case .monthly: (String(localized: "monthly"), month)
        case nil: (String(localized: "plan"), nil)
        }
      return ([Limit(name: name, window: usage.window, length: length)], usage.readAt)
    case .agy:
      guard let usage = store.agyUsage else { return nil }
      let pool = AgyPool(model: worker.model, defaultModel: agyDefault)
      let limits = usage.buckets.filter { $0.id.hasPrefix(pool.prefix) }.map { bucket in
        let length: String? =
          switch bucket.length {
          case .fiveHour: fiveHourName
          case .sevenDay: weeklyName
          case nil: nil
          }
        return Limit(
          name: [pool.name, length].compactMap(\.self).joined(separator: " "),
          window: bucket.window, length: bucket.length == .sevenDay ? week : nil,
          isShort: bucket.length == .fiveHour)
      }
      return (limits, usage.readAt)
    }
  }

  /// `worker`'s limits for `SpareUsage`; nil when there are none to go by, or when the last
  /// reading of an agent Drakar asks is old. Codex's stays true until its week resets, and says
  /// nothing of the next one.
  static func spareLimits(
    of worker: TeamWorker, store: AccountStore, now: Date,
    agyDefault: String? = ClaudeChoice.agyDefaultModel
  ) -> [SpareUsage.Limit]? {
    let isOld =
      switch worker.agent {
      case .claude: false
      case .codex: store.codexUsage?.usage.sevenDay?.resetsAt.map { $0 <= now } ?? false
      case .grok: store.grokUsage?.isStale(at: now) ?? true
      case .agy: store.agyUsage?.isStale(at: now) ?? true
      }
    guard !isOld, let (limits, readAt) = limits(of: worker, store: store, agyDefault: agyDefault)
    else { return nil }
    return limits.compactMap { limit in
      guard let window = limit.window,
        let length = limit.length ?? (limit.isShort ? 5 * 3600 : nil)
      else { return nil }
      return SpareUsage.Limit(window, hours: length / 3600, readAt: readAt)
    }
  }

  /// Antigravity's model pools, named as its `statusLine` quota keys are: `gemini-5h`,
  /// `gemini-weekly` for Gemini, `3p-5h`, `3p-weekly` for partner models (Claude, GPT…).
  enum AgyPool: Equatable, CaseIterable {
    case gemini
    case partner

    /// Honor the default chosen in Agents before falling back to the CLI default.
    init(model: String, defaultModel: String? = nil) {
      let explicit = model.trimmingCharacters(in: .whitespacesAndNewlines)
      let trimmed = (explicit.isEmpty ? defaultModel ?? "" : explicit).trimmingCharacters(
        in: .whitespacesAndNewlines
      ).lowercased()
      self = trimmed.isEmpty || trimmed.hasPrefix("gemini") ? .gemini : .partner
    }

    var prefix: String {
      switch self {
      case .gemini: "gemini-"
      case .partner: "3p-"
      }
    }

    var name: String {
      switch self {
      case .gemini: String(localized: "Gemini")
      case .partner: String(localized: "partner models")
      }
    }
  }

  private struct Limit {
    var name: String
    var window: UsageWindow?
    /// How long it lasts, for the windows whose pace is judged: a 5-hour one is back too soon
    /// to be worth sparing.
    var length: TimeInterval?
    /// A 5-hour one, which `SpareUsage` looks at all the same.
    var isShort = false
  }

  private static var fiveHourName: String { String(localized: "5-hour") }
  private static var weeklyName: String { String(localized: "weekly") }

  private static func reason(
    agent: AgentKind, limits: [Limit], readAt: Date, reserve: Int, now: Date
  ) -> String? {
    let blocking = limits.compactMap { limit -> (name: String, resetsAt: Date?, isFull: Bool)? in
      guard let window = limit.window, window.isRejected || window.percent >= 100 - reserve
      else { return nil }
      let isFull = window.isRejected || window.percent >= 100
      if let resetsAt = window.resetsAt {
        return resetsAt > now ? (limit.name, resetsAt, isFull) : nil
      }
      return now.timeIntervalSince(readAt) <= undatedTrust ? (limit.name, nil, isFull) : nil
    }
    // The one that blocks longest: the latest known reset, else an undated one.
    let dated = blocking.filter { $0.resetsAt != nil }
      .max { $0.resetsAt! < $1.resetsAt! }
    guard let chosen = dated ?? blocking.first else { return nil }
    let label = [agent.name, chosen.name].filter { !$0.isEmpty }.joined(separator: " ")
    guard let resetsAt = chosen.resetsAt else {
      return chosen.isFull
        ? String(localized: "\(label) limit reached")
        : String(localized: "\(label) limit down to your reserve")
    }
    let countdown = UsageCountdown.text(from: now, to: resetsAt)
    return chosen.isFull
      ? String(localized: "\(label) limit reached, resets in \(countdown)")
      : String(localized: "\(label) limit down to your reserve, resets in \(countdown)")
  }
}

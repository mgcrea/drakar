import DrakarKit
import Foundation

/// Whether a team worker's provider still has plan allowance, from the usage `AccountStore`
/// last read, so a lead is not handed a worker its provider will refuse.
///
/// A window blocks when it was read exhausted (rejected by the CLI, or at 100 %) and has not
/// reset since:
/// - **Known reset**: blocks until that reset, however old the reading. Use only grows inside a
///   window, so an exhausted one stays exhausted until it rolls over.
/// - **No known reset**: nothing says when it clears, so it blocks only while the reading is
///   younger than `undatedTrust`. An old undated refusal would otherwise block for ever.
///
/// Claude Code is not judged here: its accounts and routing are handled elsewhere.
@MainActor
enum WorkerCapacity {
  /// How long an exhausted window with no known reset is believed.
  static let undatedTrust: TimeInterval = 10 * 60

  /// A short sentence saying why `worker` cannot run now, or nil when nothing known stops it.
  static func blockedReason(
    for worker: TeamWorker, store: AccountStore, now: Date,
    agyDefault: String? = ClaudeChoice.agyDefaultModel
  ) -> String? {
    switch worker.agent {
    case .claude:
      return nil
    case .codex:
      guard let usage = store.codexUsage?.usage else { return nil }
      return reason(
        agent: .codex,
        limits: [
          Limit(name: fiveHourName, window: usage.fiveHour),
          Limit(name: weeklyName, window: usage.sevenDay),
        ],
        readAt: usage.readAt, now: now)
    case .grok:
      guard let usage = store.grokUsage else { return nil }
      let name: String =
        switch usage.period {
        case .weekly: weeklyName
        case .monthly: String(localized: "monthly")
        case nil: String(localized: "plan")
        }
      return reason(
        agent: .grok, limits: [Limit(name: name, window: usage.window)],
        readAt: usage.readAt, now: now)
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
          window: bucket.window)
      }
      return reason(agent: .agy, limits: limits, readAt: usage.readAt, now: now)
    }
  }

  /// Antigravity's model pools, named as its `statusLine` quota keys are: `gemini-5h`,
  /// `gemini-weekly` for Gemini, `3p-5h`, `3p-weekly` for partner models (Claude, GPT…).
  enum AgyPool: Equatable {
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
  }

  private static var fiveHourName: String { String(localized: "5-hour") }
  private static var weeklyName: String { String(localized: "weekly") }

  private static func reason(
    agent: AgentKind, limits: [Limit], readAt: Date, now: Date
  ) -> String? {
    let blocking = limits.compactMap { limit -> (name: String, resetsAt: Date?)? in
      guard let window = limit.window, window.isRejected || window.percent >= 100 else {
        return nil
      }
      if let resetsAt = window.resetsAt {
        return resetsAt > now ? (limit.name, resetsAt) : nil
      }
      return now.timeIntervalSince(readAt) <= undatedTrust ? (limit.name, nil) : nil
    }
    // The one that blocks longest: the latest known reset, else an undated one.
    let dated = blocking.filter { $0.resetsAt != nil }
      .max { $0.resetsAt! < $1.resetsAt! }
    guard let chosen = dated ?? blocking.first else { return nil }
    let label = [agent.name, chosen.name].filter { !$0.isEmpty }.joined(separator: " ")
    guard let resetsAt = chosen.resetsAt else {
      return String(localized: "\(label) limit reached")
    }
    let countdown = UsageCountdown.text(from: now, to: resetsAt)
    return String(localized: "\(label) limit reached, resets in \(countdown)")
  }
}

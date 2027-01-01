import CryptoKit
import DrakarKit
import DrakarMCP
import Foundation
import SupportKit

/// Snapshot taken immediately before creating a local tab. Choosing never changes
/// the folder preference or moves an existing session to a different login.
struct ClaudeRouting {
  struct Entry {
    let account: ClaudeAccount
    let usage: AccountUsage?
    let rates: [UsageBurn.Key: Double]
    let reserve: Int
    let active: Int

    var id: String {
      let digest = SHA256.hash(data: Data(account.key.utf8))
      return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    func row(at now: Date) -> [String: JSONValue] {
      func window(_ value: UsageWindow?) -> JSONValue {
        guard let value else { return .null }
        let current = value.current(at: now)
        return .object([
          "remaining": .number(Double(current.isRejected ? 0 : 100 - current.percent)),
          "resetsAt": current.resetsAt.map { .string($0.ISO8601Format()) } ?? .null,
        ])
      }
      return [
        "id": .string(id), "name": .string(account.name),
        "reserve": .number(Double(reserve)), "active": .number(Double(active)),
        "stale": .bool(usage?.isStale(at: now) ?? true),
        "fiveHour": window(usage?.fiveHour), "sevenDay": window(usage?.sevenDay),
        "models": .object((usage?.models ?? [:]).mapValues { window($0.window) }),
      ]
    }

    /// The model a session started with `model` runs on this account: Settings' default, else
    /// the account's own, when none is named.
    func model(_ model: String?) -> String? { ClaudeRouting.model(model, on: account) }
  }

  static func model(_ model: String?, on account: ClaudeAccount) -> String? {
    let named = [model, ClaudeChoice.defaultModel(for: .claude)].lazy.compactMap(\.self)
      .first { !$0.isEmpty && $0 != "default" }
    return named
      ?? ModelCatalog.shared.models(for: account)?.first(where: { $0.value == "default" })?
      .resolvedModel
  }

  /// Percent of `account`'s windows no worker is started on. Set, and shown, only for the
  /// accounts enabled for routing.
  static func reserve(for account: ClaudeAccount, in defaults: UserDefaults) -> Int {
    guard isEnabled(account, in: defaults) else { return 0 }
    return defaults.object(forKey: "drakar.routing.reserve." + account.key) as? Int ?? 10
  }

  static func isEnabled(_ account: ClaudeAccount, in defaults: UserDefaults) -> Bool {
    defaults.bool(forKey: "drakar.routing.enabled." + account.key)
  }

  let entries: [Entry]
  let strategy: AccountRouting.Strategy

  init(
    defaults: UserDefaults = SupportDefaults.store, store: AccountStore = .shared,
    windows: OpenSessions = .shared
  ) {
    strategy =
      AccountRouting.Strategy(rawValue: defaults.string(forKey: "drakar.routing.strategy") ?? "")
      ?? .expiringFirst
    let counts = Self.working(in: windows)
    entries = store.accounts.compactMap { account in
      guard Self.isEnabled(account, in: defaults) else { return nil }
      let reserve = Self.reserve(for: account, in: defaults)
      return Entry(
        account: account, usage: store.usage(for: account), rates: store.burnRates(for: account),
        reserve: reserve, active: counts[account.key, default: 0])
    }
  }

  /// This Mac's sessions working now, by `ClaudeAccount.key`.
  static func working(in windows: OpenSessions) -> [String: Int] {
    var counts: [String: Int] = [:]
    for account in workingSessions(in: windows).compactMap(\.effectiveAccount) {
      counts[account.key, default: 0] += 1
    }
    return counts
  }

  /// This Mac's sessions working now, of every agent: running a turn or a background
  /// subagent, or starting. One waiting on the person, or on background commands only,
  /// spends nothing meanwhile.
  static func workingSessions(in windows: OpenSessions) -> [AgentSession] {
    windows.projects.values.filter { $0.runner == nil }.flatMap(\.sessions).map(\.session)
      .filter { session in
        let status = session.status
        return (status.isRunning && !status.isWaitingOnPerson)
          || status.backgroundWork.contains(where: \.isSubagent) || session.phase == .starting
      }
  }

  /// `model` is the one the session will be started on; nil for the default.
  func resolve(
    _ selection: String, preferred: ClaudeAccount, model: String? = nil, now: Date = .now,
    excluding: Set<String> = []
  ) throws
    -> ClaudeAccount
  {
    let pool = entries.filter { selection == "auto" || $0.id == selection }
    guard !pool.isEmpty else {
      throw SessionError(
        "No matching Claude account. Enable accounts in Settings → Teams and check drakar_list_accounts."
      )
    }
    let ordered =
      pool.filter { $0.account.key == preferred.key }
      + pool.filter { $0.account.key != preferred.key }
    let candidates = ordered.filter { !excluding.contains($0.account.key) }.map {
      AccountRouting.Candidate(
        id: $0.id, usage: $0.usage, model: $0.model(model), rates: $0.rates, reserve: $0.reserve,
        active: $0.active)
    }
    guard let id = AccountRouting.choose(candidates, strategy: strategy, now: now),
      let match = pool.first(where: { $0.id == id })
    else {
      throw SessionError("No eligible Claude account has capacity above its reserve.")
    }
    return match.account
  }
}

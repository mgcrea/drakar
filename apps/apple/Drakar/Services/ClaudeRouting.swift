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
    func model(_ model: String?) -> String? {
      let named = [model, ClaudeChoice.defaultModel(for: .claude)].lazy.compactMap(\.self)
        .first { !$0.isEmpty && $0 != "default" }
      return named
        ?? ModelCatalog.shared.models(for: account)?.first(where: { $0.value == "default" })?
        .resolvedModel
    }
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
      guard defaults.bool(forKey: "drakar.routing.enabled." + account.key) else { return nil }
      let reserve = defaults.object(forKey: "drakar.routing.reserve." + account.key) as? Int ?? 10
      return Entry(
        account: account, usage: store.usage(for: account), rates: store.burnRates(for: account),
        reserve: reserve, active: counts[account.key, default: 0])
    }
  }

  /// This Mac's sessions working now, by `ClaudeAccount.key`: running a turn or a background
  /// subagent, or starting. One waiting on the person, or on background commands only,
  /// spends nothing meanwhile.
  static func working(in windows: OpenSessions) -> [String: Int] {
    var counts: [String: Int] = [:]
    for project in windows.projects.values where project.runner == nil {
      for tab in project.sessions {
        let session = tab.session
        let status = session.status
        guard
          (status.isRunning && !status.isWaitingOnPerson)
            || status.backgroundWork.contains(where: \.isSubagent) || session.phase == .starting,
          let account = session.effectiveAccount
        else { continue }
        counts[account.key, default: 0] += 1
      }
    }
    return counts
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

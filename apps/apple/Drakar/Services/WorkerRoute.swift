import DrakarKit
import DrakarMCP
import Foundation

/// Resolve once before creating a tab. No fallback can replay a prompt after it has started.
struct WorkerRoute {
  let worker: TeamWorker
  let account: ClaudeAccount?
  let note: String

  /// `alternatives`: the role's other choices, when the lead named `primary` among several. One
  /// known to be out of usage is then refused naming them, not started to fail the same way.
  /// `modelRefusal`: why a choice's agent has not its model any more; such a one is passed over.
  static func choose(
    _ primary: TeamWorker, folder: URL, store: AccountStore,
    defaults: UserDefaults, windows: OpenSessions, automatic: Bool,
    alternatives: [String] = [], now: Date = .now,
    modelRefusal: @MainActor (TeamWorker) -> String? = SessionMCPSource.modelRefusal(of:)
  ) throws -> WorkerRoute {
    let checksUsage = !primary.fallbacks.isEmpty || !alternatives.isEmpty
    let preferred = store.windowAccount(for: folder)
    let limited = windows.projects.values.filter { $0.runner == nil }.flatMap(\.sessions).filter {
      guard let error = $0.session.status.usageLimit, error.isLimit(at: now) else { return false }
      return error.resetsAt != nil
        || ($0.activityDate.map { now.timeIntervalSince($0) < 600 } ?? false)
    }
    var skipped: [String] = []
    for candidate in [primary] + primary.fallbacks {
      let limitedAccounts = Set(
        limited.filter { tab in
          tab.session.status.usageLimit.map { Self.limit($0, holds: candidate.model) } == true
        }.compactMap { $0.session.effectiveAccount?.key })
      if let refusal = modelRefusal(candidate) {
        skipped.append(refusal)
        continue
      }
      var account: ClaudeAccount?
      var reason = "First available choice"
      if candidate.agent == .claude {
        if automatic {
          let routing = ClaudeRouting(defaults: defaults, store: store, windows: windows)
          do {
            account = try routing.resolve(
              "auto", preferred: preferred, model: candidate.model, now: now,
              excluding: limitedAccounts)
          } catch {
            skipped.append(error.localizedDescription)
            continue
          }
          reason = routing.strategy.routingLabel
        } else if checksUsage {
          let usage = store.usage(for: preferred)
          let own = usage?.modelLimit(for: candidate.model)?.window
          if limitedAccounts.contains(preferred.key)
            || [usage?.fiveHour, usage?.sevenDay, own].compactMap({ $0 }).contains(where: {
              ($0.isRejected || $0.percent >= 100)
                && ($0.resetsAt.map { $0 > now } ?? (usage?.isStale(at: now) == false))
            })
          {
            skipped.append("Claude Code has reached its limit.")
            continue
          }
          reason = "Folder account"
        }
      } else if checksUsage {
        if let blocked = WorkerCapacity.blockedReason(for: candidate, store: store, now: now) {
          skipped.append(blocked)
          continue
        }
        if limited.contains(where: { tab in
          guard tab.session.agent == candidate.agent else { return false }
          if candidate.agent != .agy { return true }
          return WorkerCapacity.AgyPool(
            model: tab.session.runningModel ?? tab.session.pickedModel ?? "")
            == WorkerCapacity.AgyPool(
              model: candidate.model, defaultModel: ClaudeChoice.agyDefaultModel)
        }) {
          skipped.append("\(candidate.agent.name) reported a usage limit.")
          continue
        }
      }
      let name = [candidate.agent.name, candidate.model, account?.name ?? ""].filter { !$0.isEmpty }
        .joined(separator: " · ")
      return WorkerRoute(
        worker: candidate, account: account,
        note: (skipped + ["\(name) — \(reason)"]).joined(separator: "\n"))
    }
    if !alternatives.isEmpty {
      skipped.append(
        "\(primary.reviewName) was not started. Other choices: "
          + alternatives.joined(separator: ", ") + ".")
    }
    throw SessionError(skipped.joined(separator: " "))
  }
}

extension WorkerRoute {
  /// Whether `limit`, met by a Claude session, holds back one on `model` too: a weekly limit
  /// of Opus's own leaves Sonnet free. A model not named may be any.
  static func limit(_ limit: APIErrorNote, holds model: String) -> Bool {
    guard let family = limit.window?.modelFamily, let own = AccountUsage.modelFamily(model)
    else { return true }
    return family == own
  }
}

extension AccountRouting.Strategy {
  fileprivate var routingLabel: String {
    switch self {
    case .expiringFirst: "Soonest reset"
    case .mostAvailable: "Most capacity left"
    case .balanced: "Balanced across sessions"
    case .preferred: "Folder account preferred"
    }
  }
}

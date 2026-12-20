import DrakarKit
import DrakarMCP
import Foundation

/// Resolve once before creating a tab. No fallback can replay a prompt after it has started.
struct WorkerRoute {
  let worker: TeamWorker
  let account: ClaudeAccount?
  let note: String

  static func choose(
    _ primary: TeamWorker, folder: URL, store: AccountStore,
    defaults: UserDefaults, windows: OpenSessions, automatic: Bool, now: Date = .now
  ) throws -> WorkerRoute {
    let preferred = store.windowAccount(for: folder)
    let limited = windows.projects.values.filter { $0.runner == nil }.flatMap(\.sessions).filter {
      guard let error = $0.session.status.usageLimit, error.isLimit(at: now) else { return false }
      return error.resetsAt != nil
        || ($0.activityDate.map { now.timeIntervalSince($0) < 600 } ?? false)
    }
    var skipped: [String] = []
    for candidate in [primary] + primary.fallbacks {
      var account: ClaudeAccount?
      var reason = "First available choice"
      if candidate.agent == .claude {
        if automatic {
          let routing = ClaudeRouting(defaults: defaults, store: store, windows: windows)
          do {
            account = try routing.resolve(
              "auto", preferred: preferred, model: candidate.model, now: now,
              excluding: Set(limited.compactMap { $0.session.effectiveAccount?.key }))
          } catch {
            skipped.append(error.localizedDescription)
            continue
          }
          reason = routing.strategy.routingLabel
        } else if !primary.fallbacks.isEmpty {
          let usage = store.usage(for: preferred)
          if limited.contains(where: { $0.session.effectiveAccount?.key == preferred.key })
            || [usage?.fiveHour, usage?.sevenDay].compactMap({ $0 }).contains(where: {
              ($0.isRejected || $0.percent >= 100)
                && ($0.resetsAt.map { $0 > now } ?? (usage?.isStale(at: now) == false))
            })
          {
            skipped.append("Claude Code has reached its limit.")
            continue
          }
          reason = "Folder account"
        }
      } else if !primary.fallbacks.isEmpty {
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
    throw SessionError(skipped.joined(separator: " "))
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

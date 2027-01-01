import DrakarKit
import DrakarMCP
import Foundation
import SupportKit

/// Which plans have plenty left: on pace to reset with much of their usage unused
/// (`SpareUsage`). Use Spare Usage has teams prefer them, and tells a session that runs on one.
///
/// Judged for the plan that would really be spent: a Claude account with the week its model may
/// have to itself, one of Antigravity's two pools. It never says that a plan may be used:
/// `WorkerRouter` does, before.
@MainActor
struct SpareCapacity {
  /// The switch, off until the person turns it on.
  static let key = "drakar.routing.spare"

  static func isOn(in defaults: UserDefaults = SupportDefaults.store) -> Bool {
    defaults.bool(forKey: key)
  }

  struct Reading: Equatable {
    /// Percent used by the reset at the pace so far, over 100 when it runs out before; nil for
    /// a week under a day old.
    var pace: Int?
    var isPlentiful: Bool
  }

  private let store: AccountStore
  private let defaults: UserDefaults
  private let now: Date
  private let remembers: Bool
  /// This Mac's sessions working now, whichever team or project they are of.
  private let working: [AgentSession]

  /// `remembers`: false for a view, so that looking changes nothing teams do.
  init(
    store: AccountStore = .shared, defaults: UserDefaults = SupportDefaults.store,
    windows: OpenSessions = .shared, now: Date = .now, remembers: Bool = true
  ) {
    self.store = store
    self.defaults = defaults
    self.now = now
    self.remembers = remembers
    working = ClaudeRouting.workingSessions(in: windows)
  }

  /// `model`: what would run on `account`; nil or empty for its default.
  func claude(_ account: ClaudeAccount, model: String? = nil) -> Reading? {
    guard let usage = store.usage(for: account) else { return nil }
    let rates = store.burnRates(for: account)
    let mine = working.filter { $0.effectiveAccount?.key == account.key }
    var limits: [SpareUsage.Limit] = []
    func add(
      _ window: UsageWindow?, _ hours: Double, _ key: UsageBurn.Key, readAt: Date, active: Int
    ) {
      guard let window else { return }
      // Nobody asks Claude Code for an account's usage: only its own sessions bring it.
      limits.append(
        SpareUsage.Limit(
          window, hours: hours, readAt: readAt, rate: rates[key], wearsOut: true,
          active: active))
    }
    add(usage.sevenDay, Self.week, UsageBurn.sevenDay, readAt: usage.readAt, active: mine.count)
    add(usage.fiveHour, 5, UsageBurn.fiveHour, readAt: usage.readAt, active: mine.count)
    let family = ClaudeRouting.model(model, on: account).flatMap(AccountUsage.modelFamily)
    if let family, let own = usage.models[family] {
      add(
        own.window, Self.week, UsageBurn.model(family), readAt: own.readAt,
        active: mine.count { self.family(of: $0, on: account) == family })
    }
    return reading(
      limits, plan: "claude:\(account.key):\(family ?? "")",
      reserve: ClaudeRouting.reserve(for: account, in: defaults))
  }

  private func family(of session: AgentSession, on account: ClaudeAccount) -> String? {
    ClaudeRouting.model(session.runningModel ?? session.pickedModel, on: account)
      .flatMap(AccountUsage.modelFamily)
  }

  /// Codex, Grok or Antigravity. None while the last reading of one Drakar asks is old: the
  /// asking fails, and use may have gone up since.
  func other(_ worker: TeamWorker) -> Reading? {
    guard var limits = WorkerCapacity.spareLimits(of: worker, store: store, now: now) else {
      return nil
    }
    var plan = worker.agent.rawValue
    var mine = working.filter { $0.agent == worker.agent }
    if worker.agent == .agy {
      let pool = WorkerCapacity.AgyPool(
        model: worker.model, defaultModel: ClaudeChoice.agyDefaultModel)
      plan += ":" + pool.prefix
      mine = mine.filter {
        WorkerCapacity.AgyPool(
          model: $0.runningModel ?? $0.pickedModel ?? "", defaultModel: ClaudeChoice.agyDefaultModel
        ) == pool
      }
    }
    for index in limits.indices { limits[index].active = mine.count }
    return reading(
      limits, plan: plan, reserve: WorkerCapacity.reserve(for: worker.agent, in: defaults))
  }

  /// One of Antigravity's pools, whichever model is its default.
  func agy(_ pool: WorkerCapacity.AgyPool) -> Reading? {
    // Any model of the pool stands for it.
    other(TeamWorker(agent: .agy, model: pool == .gemini ? "gemini" : "partner"))
  }

  /// The plan `session` spends, or will once it starts.
  func of(_ session: AgentSession) -> Reading? {
    let model = session.runningModel ?? session.pickedModel
    guard session.agent == .claude else {
      return other(TeamWorker(agent: session.agent, model: model ?? ""))
    }
    return claude(
      session.effectiveAccount ?? store.windowAccount(for: session.folder), model: model)
  }

  private func reading(_ limits: [SpareUsage.Limit], plan: String, reserve: Int) -> Reading? {
    guard let points = SpareUsage.points(limits, reserve: reserve, now: now) else { return nil }
    let pace = limits.filter { $0.hours > 24 }.compactMap { SpareUsage.pace($0, now: now) }.max()
    return Reading(
      pace: pace.map { Int($0.rounded()) },
      isPlentiful: store.hasPlenty(plan, points: points, at: now, remembers: remembers))
  }

  private static let week: Double = 168
}

extension SpareCapacity.Reading {
  /// For the usage popover, under a plan's meters. Nil when there is nothing to say yet.
  var text: String? {
    switch (pace, isPlentiful) {
    case (let pace?, _) where pace > 100: String(localized: "On pace to run out before it resets")
    case (let pace?, true): String(localized: "On pace to use \(pace)% by its reset · plenty left")
    case (let pace?, false): String(localized: "On pace to use \(pace)% by its reset")
    case (nil, true): String(localized: "Plenty left")
    case (nil, false): nil
    }
  }
}

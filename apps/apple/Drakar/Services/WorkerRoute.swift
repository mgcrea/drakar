import DrakarKit
import DrakarMCP
import Foundation
import SupportKit

/// Which of a role's choices a worker starts on. Resolved once before its tab is made: no
/// fallback replays a prompt after it has started (a worker stopped later by a limit goes on
/// through `Project.continueLimited`).
struct WorkerRoute {
  let worker: TeamWorker
  let account: ClaudeAccount?
  let note: String
  /// Its plan has plenty left, and Use Spare Usage is on.
  var isPlentiful = false

  /// Who works, as the person reads it.
  var name: String {
    [worker.agent.name, worker.model, account?.name ?? ""].filter { !$0.isEmpty }
      .joined(separator: " · ")
  }

  /// `WorkerRouter.route`, for one start.
  static func choose(
    _ primary: TeamWorker, folder: URL, store: AccountStore,
    defaults: UserDefaults, windows: OpenSessions, automatic: Bool,
    alternatives: [String] = [], now: Date = .now,
    modelRefusal: @escaping @MainActor (TeamWorker) -> String? = SessionMCPSource.modelRefusal(
      of:)
  ) throws -> WorkerRoute {
    try WorkerRouter(
      folder: folder, store: store, defaults: defaults, windows: windows, automatic: automatic,
      now: now, modelRefusal: modelRefusal
    ).route(primary, alternatives: alternatives)
  }
}

/// Judges a role's choices by what is left of their plans, as read now.
///
/// **Ready** ones are taken in the role's order. **Sparing** ones, on pace to run out before
/// their week resets, only when no other is ready, or when the lead names one. **Blocked**
/// ones, out of usage or down to their reserve, never. Usage not known is ready: a provider
/// that does not say would otherwise never work.
///
/// With Use Spare Usage on, a ready one whose plan has plenty left (`SpareCapacity`) goes
/// before the others, up to a point (`head`).
struct WorkerRouter {
  enum Verdict {
    case ready(WorkerRoute)
    case sparing(WorkerRoute, why: String)
    case blocked(String)

    /// Ready, and marked when its plan has plenty left.
    static func ready(_ route: WorkerRoute, spare: SpareCapacity.Reading?) -> Verdict {
      guard spare?.isPlentiful == true else { return .ready(route) }
      return .ready(
        WorkerRoute(
          worker: route.worker, account: route.account, note: route.note + ", plenty left",
          isPlentiful: true))
    }

    var route: WorkerRoute? {
      switch self {
      case .ready(let route), .sparing(let route, _): route
      case .blocked: nil
      }
    }
  }

  private let store: AccountStore
  private let defaults: UserDefaults
  private let windows: OpenSessions
  private let automatic: Bool
  private let now: Date
  private let modelRefusal: @MainActor (TeamWorker) -> String?
  private let preferred: ClaudeAccount
  /// The limits this Mac's sessions met that hold still.
  private let limits: [MetLimit]
  /// Nil with Use Spare Usage off.
  private let spare: SpareCapacity?

  /// How many more workers a plan with plenty left takes before the others have their turn:
  /// enough to spend it, not so many that one vendor does everything.
  static let head = 2

  /// `automatic`: Drakar picks among the Claude accounts made eligible.
  /// `modelRefusal`: why a choice's agent has not its model any more.
  init(
    folder: URL, store: AccountStore = .shared, defaults: UserDefaults = SupportDefaults.store,
    windows: OpenSessions = .shared, automatic: Bool, now: Date = .now,
    modelRefusal: @escaping @MainActor (TeamWorker) -> String? = SessionMCPSource.modelRefusal(
      of:)
  ) {
    self.store = store
    self.defaults = defaults
    self.windows = windows
    self.automatic = automatic
    self.now = now
    self.modelRefusal = modelRefusal
    preferred = store.windowAccount(for: folder)
    let tabs = windows.projects.values.filter { $0.runner == nil }.flatMap(\.sessions)
    limits = (windows.metLimits + tabs.compactMap { MetLimit($0) }).filter { $0.holds(at: now) }
    spare =
      SpareCapacity.isOn(in: defaults)
      ? SpareCapacity(store: store, defaults: defaults, windows: windows, now: now) : nil
  }

  // MARK: - One choice

  /// `excluding`: Claude accounts tried already (`ClaudeAccount.key`).
  func judge(_ choice: TeamWorker, excluding tried: Set<String> = []) -> Verdict {
    if let refusal = modelRefusal(choice) { return .blocked(refusal) }
    return choice.agent == .claude ? judgeClaude(choice, tried: tried) : judgeOther(choice)
  }

  private func judgeOther(_ choice: TeamWorker) -> Verdict {
    if let blocked = WorkerCapacity.blockedReason(
      for: choice, store: store, now: now,
      reserve: WorkerCapacity.reserve(for: choice.agent, in: defaults))
    {
      return .blocked(blocked)
    }
    if limits.contains(where: { holds($0, choice) }) {
      return .blocked("\(choice.agent.name) reported a usage limit.")
    }
    let route = route(choice, reason: "First available choice")
    guard let why = WorkerCapacity.paceWarning(for: choice, store: store, now: now) else {
      return .ready(route, spare: spare?.other(choice))
    }
    return .sparing(route, why: why)
  }

  private func holds(_ limit: MetLimit, _ choice: TeamWorker) -> Bool {
    guard limit.agent == choice.agent else { return false }
    if choice.agent != .agy { return true }
    return WorkerCapacity.AgyPool(model: limit.model ?? "")
      == WorkerCapacity.AgyPool(model: choice.model, defaultModel: ClaudeChoice.agyDefaultModel)
  }

  private func judgeClaude(_ choice: TeamWorker, tried: Set<String>) -> Verdict {
    let limitedAccounts = Set(
      limits.filter { $0.agent == .claude && WorkerRoute.limit($0.note, holds: choice.model) }
        .compactMap(\.account)
    ).union(tried)
    let route: WorkerRoute
    let account: ClaudeAccount
    if automatic {
      let routing = ClaudeRouting(defaults: defaults, store: store, windows: windows)
      do {
        account = try routing.resolve(
          "auto", preferred: preferred, model: choice.model, now: now,
          excluding: limitedAccounts)
      } catch {
        return .blocked(error.localizedDescription)
      }
      route = self.route(choice, account: account, reason: routing.strategy.routingLabel)
    } else {
      account = preferred
      let usage = store.usage(for: preferred)
      let own = usage?.modelLimit(for: choice.model)?.window
      let reserve = ClaudeRouting.reserve(for: preferred, in: defaults)
      if limitedAccounts.contains(preferred.key)
        || [usage?.fiveHour, usage?.sevenDay, own].compactMap({ $0 }).contains(where: {
          ($0.isRejected || $0.percent >= 100 - reserve)
            && ($0.resetsAt.map { $0 > now } ?? (usage?.isStale(at: now) == false))
        })
      {
        return .blocked("Claude Code has reached its limit or your reserve.")
      }
      route = self.route(choice, reason: "Folder account")
    }
    let usage = store.usage(for: account)
    let own = usage?.modelLimit(for: choice.model)
    let weeks = [(usage?.sevenDay, usage?.readAt), (own?.window, own?.readAt)]
    let why = weeks.lazy.compactMap { window, readAt in
      readAt.flatMap {
        WorkerCapacity.paceWarning(
          "Claude Code weekly", window, length: WorkerCapacity.week, readAt: $0, now: now)
      }
    }.first
    return why.map { .sparing(route, why: $0) }
      ?? .ready(route, spare: spare?.claude(account, model: choice.model))
  }

  /// Whether `session`'s own plan has plenty left, with Use Spare Usage on.
  func hasPlenty(_ session: AgentSession) -> Bool { spare?.of(session)?.isPlentiful == true }

  private func route(
    _ choice: TeamWorker, account: ClaudeAccount? = nil, reason: String
  ) -> WorkerRoute {
    let name = WorkerRoute(worker: choice, account: account, note: "").name
    return WorkerRoute(worker: choice, account: account, note: "\(name) — \(reason)")
  }

  // MARK: - Among a role's choices

  /// The one to start among `primary` and its fallbacks.
  ///
  /// `alternatives`: the role's other choices, when the lead named `primary` among several. One
  /// that is blocked is then refused naming them, not started to fail the same way.
  /// `busy`: how many workers each agent has in the role now. Work left to Drakar is spread
  /// over the vendors that are ready, the role's order deciding between equals.
  /// `reviewing`: whose work it reviews. Its own vendor gets no preference for it.
  func route(
    _ primary: TeamWorker, alternatives: [String] = [], busy: [AgentKind: Int] = [:],
    excluding tried: Set<String> = [], reviewing author: AgentKind? = nil
  ) throws -> WorkerRoute {
    let judged = ([primary] + primary.fallbacks).map {
      (choice: $0, verdict: judge($0, excluding: tried))
    }
    var passedOver: [String] = []
    var ready: [WorkerRoute] = []
    var sparing: [WorkerRoute] = []
    for (_, verdict) in judged {
      switch verdict {
      case .ready(let route): ready.append(route)
      case .sparing(let route, let why):
        sparing.append(route)
        passedOver.append(why)
      case .blocked(let why): passedOver.append(why)
      }
    }
    // One at a time, the role's order is the person's.
    let prefers = primary.strategy == .parallel
    func load(_ route: WorkerRoute) -> Int {
      let agent = route.worker.agent
      let isAhead = prefers && route.isPlentiful && agent != author
      return busy[agent, default: 0] - (isAhead ? Self.head : 0)
    }
    let least = ready.map(load).min()
    if let route = ready.first(where: { load($0) == least }) ?? sparing.first {
      return WorkerRoute(
        worker: route.worker, account: route.account,
        note: (passedOver + [route.note]).joined(separator: "\n"), isPlentiful: route.isPlentiful)
    }
    if !alternatives.isEmpty {
      passedOver.append(
        "\(primary.reviewName) was not started. Other choices: "
          + alternatives.joined(separator: ", ") + ".")
    }
    throw SessionError(passedOver.joined(separator: " "))
  }

  /// Up to `count` different choices of `role` to work side by side, one of each vendor before
  /// a second of any. Fewer when fewer are ready: a sparing one is not spent to fill a seat,
  /// only taken when it would be the only one.
  /// `author`: whose work it reviews. With Use Spare Usage on, the other vendors come first,
  /// then those with plenty left.
  func panel(_ role: TeamWorker, count: Int, reviewing author: AgentKind? = nil) throws -> (
    routes: [WorkerRoute], skipped: [(choice: String, why: String)]
  ) {
    var ready: [WorkerRoute] = []
    var sparing: [WorkerRoute] = []
    var skipped: [(choice: String, why: String)] = []
    var names: Set<String> = []
    for choice in [role] + role.fallbacks where names.insert(choice.reviewName).inserted {
      switch judge(choice) {
      case .ready(let route): ready.append(route)
      case .sparing(let route, let why):
        sparing.append(route)
        skipped.append((choice.reviewName, why))
      case .blocked(let why): skipped.append((choice.reviewName, why))
      }
    }
    if ready.isEmpty, let only = sparing.first {
      return ([only], skipped.filter { $0.choice != only.worker.reviewName })
    }
    guard !ready.isEmpty else {
      throw SessionError(
        "No reviewer has usage left. "
          + skipped.map { "\($0.choice): \($0.why)" }
          .joined(separator: ". "))
    }
    var vendors: Set<AgentKind> = []
    let once = ready.filter { vendors.insert($0.worker.agent).inserted }
    let again = ready.filter { route in
      !once.contains { $0.worker.reviewName == route.worker.reviewName }
    }
    func preferred(_ routes: [WorkerRoute]) -> [WorkerRoute] {
      guard spare != nil else { return routes }
      func rank(_ route: WorkerRoute) -> Int {
        (route.worker.agent == author ? 2 : 0) + (route.isPlentiful ? 0 : 1)
      }
      return (0...3).flatMap { at in routes.filter { rank($0) == at } }
    }
    let (first, second) = (preferred(once), preferred(again))
    let routes = Array((first + second).prefix(count))
    return (routes, routes.count < count ? skipped : [])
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

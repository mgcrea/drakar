import DrakarMCP
import Foundation

/// What the phones are told about (spec §5.4).
nonisolated enum Notice: Equatable, Sendable {
  /// Something waits on the person: a prompt, a question, a plan, a form, an ask, an offer.
  case item(AttentionItem)
  /// A turn the phone sent ended. `offer` is what it offered, when it ended on an offer while
  /// offers do not notify on their own.
  case turnEnd(SessionRow, offer: String?)

  var session: SessionRow {
    switch self {
    case .item(let item): item.session
    case .turnEnd(let row, _): row
    }
  }
}

/// Settings › iPhone › Notify, read from `UserDefaults` at each look.
nonisolated struct NotifySettings: Equatable, Sendable {
  enum Mode: String, CaseIterable, Sendable, PreferenceStorable {
    /// When the person is away from this Mac: the default.
    case away
    case always
    case never
  }

  var mode = Mode.away
  /// How long without input counts as away.
  var delay: TimeInterval = 2 * 60
  /// Whether a turn that ends offering something notifies on its own.
  var offers = false

  static let modeKey = "drakar.remote.notify"
  /// Minutes, 1 to 15.
  static let delayKey = "drakar.remote.notifyDelay"
  static let offersKey = "drakar.remote.notifyOffers"
  static let delayRange = 1...15

  init(mode: Mode = .away, delay: TimeInterval = 2 * 60, offers: Bool = false) {
    self.mode = mode
    self.delay = delay
    self.offers = offers
  }

  init(defaults: UserDefaults) {
    mode = defaults.string(forKey: Self.modeKey).flatMap(Mode.init(rawValue:)) ?? .away
    let minutes = defaults.object(forKey: Self.delayKey) as? Int ?? 2
    delay =
      TimeInterval(min(max(minutes, Self.delayRange.lowerBound), Self.delayRange.upperBound))
      * 60
    offers = defaults.bool(forKey: Self.offersKey)
  }
}

/// What notifies and when, as plain values: fed the Inbox, the sessions, the settings,
/// whether the person is away and the time, it says what to post. `AwayNotifier` runs it.
nonisolated struct NotifyCore: Sendable {
  /// How long a session's burst of items settles before one alert, its newest, goes.
  static let debounce: TimeInterval = 5

  /// One waiting item: its session, its kind, and its request, its note or its text.
  struct Key: Hashable, Sendable {
    var session: String
    var kind: AttentionKind
    var detail: String

    init(_ item: AttentionItem) {
      session = item.session.id
      kind = item.kind
      detail =
        item.pending?.requestID ?? item.holdID ?? item.noteID?.uuidString ?? item.text ?? ""
    }
  }

  /// The items in the Inbox, and when each was first seen.
  private var firstSeen: [Key: Date] = [:]
  /// Items told already: kept until they leave the Inbox, so one that comes back notifies.
  private var notified: Set<Key> = []
  /// When each session's newest un-notified item appeared: its debounce runs from there.
  private var armed: [String: Date] = [:]
  /// The sessions whose turn the phone sent, with their `lastActivity` when it was sent.
  private(set) var phoneTurns: [String: Date?] = [:]
  /// Phone-sent turns that ended while nothing could notify (the person not yet away): told
  /// once they are, unless the session moves on first.
  private(set) var endedTurns: [String: Notice] = [:]
  /// Phone-sent turns whose session the list did not show, since when: a session the phone
  /// just started may not be listed yet at the first look.
  private var unlisted: [String: Date] = [:]
  /// How long a phone-sent turn waits for its session to be listed before it is dropped.
  static let listingGrace: TimeInterval = 60

  /// The phone sent `sessionID` a prompt, or started it, when its activity was at
  /// `lastActivity`.
  mutating func phoneTurn(_ sessionID: String, lastActivity: Date?) {
    phoneTurns[sessionID] = .some(lastActivity)
  }

  /// Whether an item waits that no alert told yet.
  var hasUnnotified: Bool {
    !endedTurns.isEmpty || firstSeen.keys.contains { !notified.contains($0) }
  }

  /// When the next debounce ends after `now`: the next moment a look may post with nothing
  /// else having moved. One already over waits on the person leaving, which the idle poll
  /// watches.
  func nextDeadline(after now: Date) -> Date? {
    armed.values.map { $0.addingTimeInterval(Self.debounce) }.filter { $0 > now }.min()
  }

  /// Looks at `attention` (every item, background ones too, most urgent first) and
  /// `sessions`, and returns what to post now.
  mutating func step(
    attention: [AttentionItem], sessions: [SessionRow], settings: NotifySettings, away: Bool,
    now: Date
  ) -> [Notice] {
    let listed = attention.filter { $0.kind != .offeredInText || settings.offers }
    var byKey: [Key: AttentionItem] = [:]
    var order: [Key] = []
    for item in listed where byKey[Key(item)] == nil {
      byKey[Key(item)] = item
      order.append(Key(item))
    }
    firstSeen = firstSeen.filter { byKey[$0.key] != nil }
    notified.formIntersection(byKey.keys)
    for key in order where firstSeen[key] == nil {
      firstSeen[key] = now
      armed[key.session] = now
    }
    let waiting = Dictionary(grouping: order.filter { !notified.contains($0) }, by: \.session)
    armed = armed.filter { waiting[$0.key] != nil }

    let allowed = settings.mode == .always || (settings.mode == .away && away)
    var notices: [Notice] = []
    for session in order.map(\.session).uniqued() {
      guard let keys = waiting[session], let since = armed[session],
        now.timeIntervalSince(since) >= Self.debounce, allowed
      else { continue }
      // The newest; among items seen at once, the most urgent.
      let newest = keys.max { firstSeen[$0, default: now] < firstSeen[$1, default: now] }!
      let tied = keys.first { firstSeen[$0] == firstSeen[newest] } ?? newest
      notices.append(.item(byKey[tied]!))
      notified.formUnion(order.filter { $0.session == session })
      armed[session] = nil
    }

    for (id, sent) in phoneTurns {
      guard let row = sessions.first(where: { $0.id == id }) else {
        let since = unlisted[id] ?? now
        unlisted[id] = since
        if now.timeIntervalSince(since) >= Self.listingGrace { phoneTurns[id] = nil }
        continue
      }
      unlisted[id] = nil
      guard [.idle, .waiting, .ended].contains(row.state) else { continue }
      let items = attention.filter { $0.session.id == id }
      let asks = items.contains { $0.kind != .offeredInText }
      // A prompt or question in the middle of the turn notifies as itself, and the turn goes
      // on once it is answered: still followed.
      if row.state == .waiting, asks { continue }
      // A turn that ends on an ask (the row rests with it) notifies as that item.
      if asks {
        phoneTurns[id] = nil
        continue
      }
      // Ended once the row rests and its activity moved past the prompt's: seeing it working
      // is not needed, as the 1 s coalescing can hide a short turn.
      guard let last = row.lastActivity, sent.map({ last > $0 }) ?? true else { continue }
      phoneTurns[id] = nil
      if let offer = items.first {
        if !settings.offers { endedTurns[id] = .turnEnd(row, offer: offer.text) }
      } else {
        endedTurns[id] = .turnEnd(row, offer: nil)
      }
    }
    unlisted = unlisted.filter { phoneTurns[$0.key] != nil }

    // A turn's end waits for the person to leave, as an item does; it goes once the session
    // works again, asks something, or is gone.
    for (id, notice) in endedTurns {
      let row = sessions.first { $0.id == id }
      let asks = attention.contains { $0.session.id == id && $0.kind != .offeredInText }
      if settings.mode == .never || row == nil || row?.state == .working || asks {
        endedTurns[id] = nil
      } else if allowed {
        notices.append(notice)
        endedTurns[id] = nil
      }
    }
    return notices
  }
}

extension Array where Element: Hashable {
  nonisolated fileprivate func uniqued() -> [Element] {
    var seen: Set<Element> = []
    return filter { seen.insert($0).inserted }
  }
}

/// Runs `NotifyCore` on what the source holds: a look at start, then at each change, every
/// 30 s for a host's background sessions (nothing observes them), when the screen locks or
/// unlocks, when a debounce ends, and every 15 s while an item waits for the person to leave.
@MainActor final class AwayNotifier {
  let source: any SessionSource
  let presence: any Presence
  let defaults: UserDefaults
  let post: (Notice, _ inboxCount: Int) -> Void
  let now: () -> Date
  private(set) var core = NotifyCore()

  private var loop: Task<Void, Never>?
  private var feeds: [Task<Void, Never>] = []
  private var timer: Task<Void, Never>?
  private var wake: AsyncStream<Void>.Continuation?

  static let idlePoll: TimeInterval = 15

  init(
    source: any SessionSource, presence: any Presence, defaults: UserDefaults,
    now: @escaping () -> Date = Date.init,
    post: @escaping (Notice, _ inboxCount: Int) -> Void
  ) {
    self.source = source
    self.presence = presence
    self.defaults = defaults
    self.now = now
    self.post = post
  }

  var isRunning: Bool { loop != nil }

  func start() {
    guard loop == nil else { return }
    let (wakes, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    self.wake = wake
    let ticks = Tools.ticks(
      on: source.changes(), every: .seconds(30),
      until: ContinuousClock().now.advanced(by: .seconds(366 * 86_400)))
    let locks = presence.changes()
    feeds = [
      Task<Void, Never> { for await _ in ticks { wake.yield() } },
      Task<Void, Never> { for await _ in locks { wake.yield() } },
    ]
    // `changes()` skips its first read: this look counts what already waits.
    wake.yield()
    loop = Task<Void, Never> { [weak self] in
      for await _ in wakes {
        guard let self, !Task.isCancelled else { return }
        await self.look()
        self.schedule()
      }
    }
  }

  func stop() {
    loop?.cancel()
    loop = nil
    for feed in feeds { feed.cancel() }
    feeds = []
    timer?.cancel()
    wake?.finish()
    wake = nil
  }

  /// The phone sent `sessionID` work: its turn's end notifies.
  func phoneTurn(_ sessionID: String, lastActivity: Date?) {
    core.phoneTurn(sessionID, lastActivity: lastActivity)
    // The turn may have ended while the write ran, its change already seen: look now rather
    // than at the next 30 s tick.
    wake?.yield()
  }

  /// One look: what waits now, and what to post.
  func look() async {
    let attention = await source.attention(includeBackground: true)
    let sessions = await source.sessions(includeEnded: false, endedLimit: 0)
    let settings = NotifySettings(defaults: defaults)
    let away = settings.mode == .away && presence.isAway(after: settings.delay)
    let notices = core.step(
      attention: attention, sessions: sessions, settings: settings, away: away, now: now())
    for notice in notices { post(notice, attention.count) }
  }

  /// The next look nothing else would cause: a debounce's end, or the next idle poll.
  private func schedule() {
    timer?.cancel()
    let settings = NotifySettings(defaults: defaults)
    var next = core.nextDeadline(after: now())
    if settings.mode == .away, core.hasUnnotified {
      let poll = now().addingTimeInterval(Self.idlePoll)
      next = min(next ?? poll, poll)
    }
    guard let next, let wake else { return }
    let wait = max(next.timeIntervalSince(now()), 0.1)
    timer = Task<Void, Never> {
      try? await Task.sleep(for: .seconds(wait))
      guard !Task.isCancelled else { return }
      wake.yield()
    }
  }
}

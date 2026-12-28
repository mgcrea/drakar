import DrakarMCP
import DrakarRemote
import Foundation

/// What the phones are told about (spec §5.4).
nonisolated enum Notice: Equatable, Sendable {
  /// Something waits on the person: a prompt, a question, a plan, a form, an ask, an offer.
  case item(AttentionItem)
  /// A turn the phone sent ended. `offer` is what it offered, when it ended on an offer while
  /// offers do not notify on their own.
  case turnEnd(SessionRow, offer: AttentionItem?)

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

  /// One waiting item: its session, its kind, and its request, its note, its message or its
  /// text.
  struct Key: Hashable, Sendable {
    var session: String
    var kind: AttentionKind
    var detail: String

    init(_ item: AttentionItem) {
      session = item.session.id
      kind = item.kind
      detail =
        item.pending?.requestID ?? item.holdID ?? item.noteID?.uuidString ?? item.askID
        ?? item.text ?? ""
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

  /// The last alert of each session, for as long as what it says holds, and the phones it did
  /// not reach.
  private struct Told: Sendable {
    /// Which news it is: the same when another item it stood for takes its place, so that word
    /// of the first still counts.
    var batch: Int
    var notice: Notice
    var missed: [RemoteID: Miss] = [:]
  }
  /// One phone an alert did not reach: when to try again, and how often it was.
  private struct Miss: Sendable {
    enum Next: Sendable {
      case at(Date)
      /// Once the relay is back: nothing goes meanwhile, and no try is counted.
      case withRelay
      /// On its way again.
      case sent
    }
    var next = Next.withRelay
    var tries = 0
  }
  private var told: [String: Told] = [:]
  private var batches = 0
  /// How long after each failure APNs is asked again; then the Inbox alone has the item.
  static let retryDelays: [TimeInterval] = [15, 60, 300]

  /// The phone sent `sessionID` a prompt, or started it, when its activity was at
  /// `lastActivity`.
  mutating func phoneTurn(_ sessionID: String, lastActivity: Date?) {
    phoneTurns[sessionID] = .some(lastActivity)
  }

  /// Whether an item waits that no alert told yet.
  var hasUnnotified: Bool {
    !endedTurns.isEmpty || firstSeen.keys.contains { !notified.contains($0) }
      || !retryDates.isEmpty
  }

  /// When each alert that did not reach a phone is due again.
  private var retryDates: [Date] {
    told.values.flatMap(\.missed.values).compactMap {
      if case .at(let date) = $0.next { date } else { nil }
    }
  }

  /// When the next debounce ends after `now`, or an alert is due again: the next moment a look
  /// may post with nothing else having moved. One already over waits on the person leaving,
  /// which the idle poll watches.
  func nextDeadline(after now: Date) -> Date? {
    (armed.values.map { $0.addingTimeInterval(Self.debounce) } + retryDates)
      .filter { $0 > now }.min()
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
        if !settings.offers { endedTurns[id] = .turnEnd(row, offer: offer) }
      } else {
        endedTurns[id] = .turnEnd(row, offer: nil)
      }
    }
    unlisted = unlisted.filter { phoneTurns[$0.key] != nil }

    // A turn's end waits for the person to leave, as an item does; it goes once the session
    // works again, asks something, or is gone.
    for (id, notice) in endedTurns {
      let asks = attention.contains { $0.session.id == id && $0.kind != .offeredInText }
      guard settings.mode != .never, !asks, let row = sessions.first(where: { $0.id == id }),
        row.state != .working
      else {
        endedTurns[id] = nil
        continue
      }
      guard allowed else { continue }
      // As the session is now: a title or a cost written since moves its activity on.
      if case .turnEnd(_, let offer) = notice { notices.append(.turnEnd(row, offer: offer)) }
      endedTurns[id] = nil
    }
    // Newer news: it goes to every phone, and what the one before missed goes with it.
    for notice in notices {
      batches += 1
      told[notice.session.id] = Told(batch: batches, notice: notice)
    }
    return notices
  }

  /// The news `sessionID` last had to tell, which `missed` names; nil once it holds no more.
  func batch(of sessionID: String) -> Int? { told[sessionID]?.batch }

  /// `batch`, of session `id`, did not reach `phone`: the relay was out of reach, or APNs could
  /// not take it. Forgotten when the session has newer news, or after the last of `retryDelays`.
  mutating func missed(
    _ batch: Int, of id: String, by phone: RemoteID, relayWasUp: Bool, now: Date
  ) {
    guard told[id]?.batch == batch else { return }
    var miss = told[id]?.missed[phone] ?? Miss()
    if !relayWasUp {
      miss.next = .withRelay
    } else if miss.tries < Self.retryDelays.count {
      miss.next = .at(now.addingTimeInterval(Self.retryDelays[miss.tries]))
      miss.tries += 1
    } else {
      told[id]?.missed[phone] = nil
      return
    }
    told[id]?.missed[phone] = miss
  }

  /// `phone` is no longer paired: nothing is owed to it.
  mutating func forget(_ phone: RemoteID) {
    for id in told.keys { told[id]?.missed[phone] = nil }
  }

  /// The relay is back: what it could not take is due.
  mutating func relayIsBack(at now: Date) {
    for (id, one) in told {
      for (phone, miss) in one.missed {
        if case .withRelay = miss.next { told[id]?.missed[phone]?.next = .at(now) }
      }
    }
  }

  /// The alerts to send again now, and to which phones, as `step` was given it all: those
  /// that still hold, as they are now (a session gone to the background takes no reply). A
  /// prompt answered since is not told late; another of its session's that it stood for, and
  /// that still waits, is told instead. A turn's end is news only while the person stays away:
  /// back at the Mac, they have it there.
  mutating func retries(
    attention: [AttentionItem], sessions: [SessionRow], settings: NotifySettings, away: Bool,
    now: Date
  ) -> [(notice: Notice, phones: Set<RemoteID>)] {
    guard settings.mode != .never else {
      told = [:]
      return []
    }
    let allowed = settings.mode == .always || away
    var due: [(notice: Notice, phones: Set<RemoteID>)] = []
    for (id, one) in told where !one.missed.isEmpty {
      let items = attention.filter {
        $0.session.id == id && ($0.kind != .offeredInText || settings.offers)
      }
      let current: Notice?
      switch one.notice {
      case .item(let item):
        current =
          (items.first { Key($0) == Key(item) } ?? items.first { notified.contains(Key($0)) })
          .map(Notice.item)
      case .turnEnd(let row, let offer):
        if allowed, items.isEmpty, let listed = sessions.first(where: { $0.id == id }),
          listed.state != .working, listed.lastActivity == row.lastActivity
        {
          current = .turnEnd(listed, offer: offer)
        } else {
          current = nil
        }
      }
      guard let current else {
        told[id] = nil
        continue
      }
      told[id]?.notice = current
      guard allowed else { continue }
      let phones = one.missed.filter {
        if case .at(let date) = $0.value.next { date <= now } else { false }
      }
      guard !phones.isEmpty else { continue }
      for phone in phones.keys { told[id]?.missed[phone]?.next = .sent }
      due.append((current, Set(phones.keys)))
    }
    return due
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
  /// One alert to send: `phones` are those to tell, every one when nil. What does not reach
  /// one comes back in `missed`, by its session and `batch`.
  struct Alert {
    var notice: Notice
    var batch: Int
    var inboxCount: Int
    var phones: Set<RemoteID>?
  }
  let post: (Alert) -> Void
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
    post: @escaping (Alert) -> Void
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
    let again = core.retries(
      attention: attention, sessions: sessions, settings: settings, away: away, now: now())
    func send(_ notice: Notice, to phones: Set<RemoteID>?) {
      guard let batch = core.batch(of: notice.session.id) else { return }
      post(Alert(notice: notice, batch: batch, inboxCount: attention.count, phones: phones))
    }
    for notice in notices { send(notice, to: nil) }
    for (notice, phones) in again { send(notice, to: phones) }
  }

  /// `batch`, of `sessionID`, did not reach `phone`: sent again while it holds
  /// (`NotifyCore.missed`).
  func missed(_ batch: Int, of sessionID: String, by phone: RemoteID, relayWasUp: Bool) {
    core.missed(batch, of: sessionID, by: phone, relayWasUp: relayWasUp, now: now())
    schedule()
  }

  func forget(_ phone: RemoteID) {
    core.forget(phone)
    schedule()
  }

  /// The relay took nothing while it was out of reach: looks now at what it missed.
  func relayIsBack() {
    core.relayIsBack(at: now())
    wake?.yield()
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

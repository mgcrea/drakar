import CryptoKit
import DrakarKit
import DrakarMCP
import DrakarRemote
import Foundation
import Testing

@testable import Drakar

/// What notifies the phones and when, and what each alert says and offers (phase 3 plan,
/// Task 3). `NotifyCore` is driven with explicit times, so no test waits on a debounce.
@MainActor
@Suite("Notifications, the Mac's side", .serialized)
struct AwayNotifierTests {
  let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  let away = NotifySettings(mode: .away)

  // MARK: - Fixtures

  static func row(
    _ id: String = "s-1", state: SessionState = .waiting, place: SessionPlace = .window,
    lastActivity: Date? = nil, waitingFor: String? = nil, lastLine: String? = nil
  ) -> SessionRow {
    SessionRow(
      id: id, title: "Fix the build", agent: .claude, folder: "/Users/me/drakar", state: state,
      waitingFor: waitingFor, lastActivity: lastActivity, place: place, lastLine: lastLine)
  }

  static func permission(_ request: String = "r1", session: SessionRow = row()) -> AttentionItem {
    AttentionItem(
      session: session, kind: .permission,
      pending: .permission(requestID: request, request: RemoteLinkTests.bash()))
  }

  static func ask(_ text: String, session: SessionRow = row(), kind: AttentionKind = .askedInText)
    -> AttentionItem
  {
    AttentionItem(session: session, kind: kind, text: text)
  }

  /// An `AskUserQuestion` request with `questions`, each `(text, isOther, isSecret)`.
  static func question(_ questions: [(String, Bool?, Bool?)], session: SessionRow = row())
    -> AttentionItem
  {
    let entries: [DrakarKit.JSONValue] = questions.map { text, other, secret in
      var entry: [String: DrakarKit.JSONValue] = [
        "question": .string(text), "options": .array([.object(["label": .string("Yes")])]),
      ]
      if let other { entry["isOther"] = .bool(other) }
      if let secret { entry["isSecret"] = .bool(secret) }
      return .object(entry)
    }
    let input: DrakarKit.JSONValue = .object(["questions": .array(entries)])
    let request = PermissionRequest(
      toolName: UserQuestion.toolName, input: input, toolUseID: "toolu_q",
      kind: ClaudeTools.kind(name: UserQuestion.toolName, input: input))
    return AttentionItem(
      session: session, kind: .question, pending: .permission(requestID: "q1", request: request))
  }

  static func device(sendsWork: Bool = true, answersPermissions: Bool = true) -> PairedDevice {
    var device = PairedDevice(
      id: .random(), publicKey: StaticPrivateKey().publicKey.rawRepresentation, name: "Phone",
      paired: Date())
    device.sendsWork = sendsWork
    device.answersPermissions = answersPermissions
    return device
  }

  private func after(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

  // MARK: - When

  @Test("Nothing while the person is at the Mac; what waits notifies once they leave")
  func presentThenAway() {
    var core = NotifyCore()
    let items = [Self.permission()]
    #expect(core.step(attention: items, sessions: [], settings: away, away: false, now: t0).isEmpty)
    #expect(
      core.step(attention: items, sessions: [], settings: away, away: false, now: after(30))
        .isEmpty)
    #expect(
      core.step(attention: items, sessions: [], settings: away, away: true, now: after(120))
        == [.item(items[0])])
    // Told once.
    #expect(
      core.step(attention: items, sessions: [], settings: away, away: true, now: after(180))
        .isEmpty)
  }

  @Test("Always notifies at the Mac too; Never does not even away")
  func alwaysAndNever() {
    let items = [Self.permission()]
    var always = NotifyCore()
    let on = NotifySettings(mode: .always)
    _ = always.step(attention: items, sessions: [], settings: on, away: false, now: t0)
    #expect(
      always.step(attention: items, sessions: [], settings: on, away: false, now: after(6))
        == [.item(items[0])])

    var never = NotifyCore()
    let off = NotifySettings(mode: .never)
    _ = never.step(attention: items, sessions: [], settings: off, away: true, now: t0)
    #expect(
      never.step(attention: items, sessions: [], settings: off, away: true, now: after(60))
        .isEmpty)
  }

  @Test("A burst of three prompts in one session is one alert, the newest")
  func burst() {
    var core = NotifyCore()
    let on = NotifySettings(mode: .always)
    let (one, two, three) = (Self.permission("r1"), Self.permission("r2"), Self.permission("r3"))
    _ = core.step(attention: [one], sessions: [], settings: on, away: false, now: t0)
    _ = core.step(attention: [one, two], sessions: [], settings: on, away: false, now: after(2))
    // Still settling: the debounce runs from the newest.
    #expect(
      core.step(
        attention: [one, two, three], sessions: [], settings: on, away: false, now: after(4)
      )
      .isEmpty)
    #expect(core.nextDeadline(after: after(4)) == after(9))
    #expect(
      core.step(
        attention: [one, two, three], sessions: [], settings: on, away: false, now: after(9))
        == [.item(three)])
    #expect(
      core.step(
        attention: [one, two, three], sessions: [], settings: on, away: false, now: after(30)
      ).isEmpty)
    #expect(!core.hasUnnotified)
  }

  @Test("A teammate's next question notifies, though it says the same as the last")
  func sameQuestionTwice() {
    let row = SessionRow(id: "s-1", agent: .claude, folder: "/w", state: .idle, place: .window)
    func ask() -> AttentionItem {
      AttentionItem(session: row, kind: .askedInText, text: "Reviewer asks: Go on?", noteID: UUID())
    }
    let (first, second) = (ask(), ask())
    var core = NotifyCore()
    let on = NotifySettings(mode: .always)
    _ = core.step(attention: [first], sessions: [], settings: on, away: false, now: t0)
    #expect(
      core.step(attention: [first], sessions: [], settings: on, away: false, now: after(6))
        == [.item(first)])
    _ = core.step(attention: [second], sessions: [], settings: on, away: false, now: after(10))
    #expect(
      core.step(attention: [second], sessions: [], settings: on, away: false, now: after(16))
        == [.item(second)])
  }

  @Test("A second session notifies on its own")
  func secondSession() {
    var core = NotifyCore()
    let on = NotifySettings(mode: .always)
    let first = Self.permission("r1")
    let second = Self.permission("r9", session: Self.row("s-2"))
    _ = core.step(attention: [first], sessions: [], settings: on, away: false, now: t0)
    #expect(
      core.step(attention: [first], sessions: [], settings: on, away: false, now: after(5))
        == [.item(first)])
    _ = core.step(
      attention: [first, second], sessions: [], settings: on, away: false, now: after(6))
    #expect(
      core.step(
        attention: [first, second], sessions: [], settings: on, away: false, now: after(11))
        == [.item(second)])
  }

  @Test("An item answered at the Mac that comes back notifies again")
  func comesBack() {
    var core = NotifyCore()
    let on = NotifySettings(mode: .always)
    let ask = Self.ask("Shall I push?")
    _ = core.step(attention: [ask], sessions: [], settings: on, away: false, now: t0)
    #expect(
      core.step(attention: [ask], sessions: [], settings: on, away: false, now: after(5))
        == [.item(ask)])
    _ = core.step(attention: [], sessions: [], settings: on, away: false, now: after(10))
    _ = core.step(attention: [ask], sessions: [], settings: on, away: false, now: after(20))
    #expect(
      core.step(attention: [ask], sessions: [], settings: on, away: false, now: after(25))
        == [.item(ask)])
  }

  @Test("An offer notifies only with offers on")
  func offers() {
    let offer = Self.ask("Want me to add tests?", kind: .offeredInText)
    var off = NotifyCore()
    let quiet = NotifySettings(mode: .always)
    _ = off.step(attention: [offer], sessions: [], settings: quiet, away: false, now: t0)
    #expect(
      off.step(attention: [offer], sessions: [], settings: quiet, away: false, now: after(10))
        .isEmpty)

    var on = NotifyCore()
    let loud = NotifySettings(mode: .always, offers: true)
    _ = on.step(attention: [offer], sessions: [], settings: loud, away: false, now: t0)
    #expect(
      on.step(attention: [offer], sessions: [], settings: loud, away: false, now: after(5))
        == [.item(offer)])
  }

  // MARK: - Turn ends

  @Test("A turn's end notifies for a phone-sent turn only, even one never seen working")
  func turnEnd() {
    let on = NotifySettings(mode: .always)
    let ended = Self.row(state: .idle, lastActivity: after(1), lastLine: "Done: 3 files changed.")
    var mac = NotifyCore()
    #expect(mac.step(attention: [], sessions: [ended], settings: on, away: false, now: t0).isEmpty)

    var phone = NotifyCore()
    phone.phoneTurn("s-1", lastActivity: t0)
    // Not yet: its activity has not moved past the prompt's.
    #expect(
      phone.step(
        attention: [], sessions: [Self.row(state: .idle, lastActivity: t0)], settings: on,
        away: false, now: t0
      ).isEmpty)
    #expect(
      phone.step(attention: [], sessions: [ended], settings: on, away: false, now: after(1))
        == [.turnEnd(ended, offer: nil)])
    #expect(phone.phoneTurns.isEmpty)
    let alert = RemoteMapping.alert(
      for: .turnEnd(ended, offer: nil), device: Self.device(), inboxCount: 0)
    #expect(alert.kind == .turnEnd)
    #expect(alert.body == "Done: 3 files changed.")
    #expect(alert.actions == [.reply])
  }

  @Test("A turn ending on an ask notifies the ask only; on an offer, the turn's end says it")
  func turnEndsAsking() {
    let on = NotifySettings(mode: .always)
    let ended = Self.row(state: .idle, lastActivity: after(1))
    let ask = Self.ask("Which branch?", session: ended)
    var core = NotifyCore()
    core.phoneTurn("s-1", lastActivity: t0)
    #expect(
      core.step(attention: [ask], sessions: [ended], settings: on, away: false, now: after(1))
        .isEmpty)
    #expect(
      core.step(attention: [ask], sessions: [ended], settings: on, away: false, now: after(6))
        == [.item(ask)])

    let offer = Self.ask("Want me to open a PR?", session: ended, kind: .offeredInText)
    var offered = NotifyCore()
    offered.phoneTurn("s-1", lastActivity: t0)
    #expect(
      offered.step(attention: [offer], sessions: [ended], settings: on, away: false, now: after(1))
        == [.turnEnd(ended, offer: "Want me to open a PR?")])
  }

  @Test("A prompt in the middle of a phone-sent turn notifies, and the turn's end still does")
  func promptMidTurn() {
    let on = NotifySettings(mode: .always)
    var core = NotifyCore()
    core.phoneTurn("s-1", lastActivity: t0)
    let asking = Self.row(state: .waiting, lastActivity: after(1))
    let prompt = Self.permission(session: asking)
    _ = core.step(attention: [prompt], sessions: [asking], settings: on, away: false, now: after(1))
    #expect(
      core.step(attention: [prompt], sessions: [asking], settings: on, away: false, now: after(6))
        == [.item(prompt)])
    #expect(core.phoneTurns["s-1"] != nil)
    // Answered, the turn runs on and ends.
    let working = Self.row(state: .working, lastActivity: after(8))
    #expect(
      core.step(attention: [], sessions: [working], settings: on, away: false, now: after(8))
        .isEmpty)
    let ended = Self.row(state: .idle, lastActivity: after(20), lastLine: "Done.")
    #expect(
      core.step(attention: [], sessions: [ended], settings: on, away: false, now: after(20))
        == [.turnEnd(ended, offer: nil)])
  }

  @Test("A turn that ends before the person counts as away is told once they are")
  func turnEndWaitsForAway() {
    let ended = Self.row(state: .idle, lastActivity: after(1))
    var core = NotifyCore()
    core.phoneTurn("s-1", lastActivity: t0)
    #expect(
      core.step(attention: [], sessions: [ended], settings: away, away: false, now: after(1))
        .isEmpty)
    #expect(core.hasUnnotified)
    #expect(
      core.step(attention: [], sessions: [ended], settings: away, away: true, now: after(120))
        == [.turnEnd(ended, offer: nil)])
    #expect(!core.hasUnnotified)

    // Unless the session moved on first.
    var moved = NotifyCore()
    moved.phoneTurn("s-1", lastActivity: t0)
    _ = moved.step(attention: [], sessions: [ended], settings: away, away: false, now: after(1))
    _ = moved.step(
      attention: [], sessions: [Self.row(state: .working, lastActivity: after(30))],
      settings: away, away: false, now: after(30))
    #expect(
      moved.step(attention: [], sessions: [ended], settings: away, away: true, now: after(120))
        .isEmpty)
  }

  // MARK: - What it says and offers

  @Test("Allow and Deny only for an answerable prompt on a phone allowed to answer")
  func permissionActions() throws {
    let item = Self.permission()
    let alert = RemoteMapping.alert(for: .item(item), device: Self.device(), inboxCount: 3)
    #expect(alert.actions == [.allow, .deny])
    #expect(alert.category == .permission)
    #expect(alert.body == "Bash: make test")
    #expect(alert.project == "drakar")
    #expect(alert.title == "Fix the build")
    #expect(alert.inboxCount == 3)
    #expect(alert.requestID == RequestID(try #require(item.pending)).description)

    let off = RemoteMapping.alert(
      for: .item(item), device: Self.device(answersPermissions: false), inboxCount: 0)
    #expect(off.actions.isEmpty)

    let background = Self.permission(session: Self.row(place: .background))
    #expect(
      RemoteMapping.alert(for: .item(background), device: Self.device(), inboxCount: 0).actions
        .isEmpty)

    let trust = AttentionItem(
      session: Self.row(), kind: .permission,
      pending: .permission(requestID: "t", request: .folderTrust(folder: "/w")))
    #expect(
      RemoteMapping.alert(for: .item(trust), device: Self.device(), inboxCount: 0).actions.isEmpty)
  }

  @Test("A background prompt with no request at hand says what it waits for, with Open only")
  func backgroundWithoutRequest() {
    let said = AttentionItem(
      session: Self.row(place: .background, waitingFor: "Bash: npm publish"), kind: .permission)
    let alert = RemoteMapping.alert(for: .item(said), device: Self.device(), inboxCount: 1)
    #expect(alert.body == "Bash: npm publish")
    #expect(alert.actions.isEmpty)
    let bare = AttentionItem(session: Self.row(place: .background), kind: .permission)
    #expect(
      RemoteMapping.alert(for: .item(bare), device: Self.device(), inboxCount: 1).body
        == "Wants a permission")
  }

  @Test("A question's body is its text; Reply only for one that takes typed text, not secret")
  func questions() {
    let one = Self.question([("Which name?", nil, nil)])
    let alert = RemoteMapping.alert(for: .item(one), device: Self.device(), inboxCount: 0)
    #expect(alert.body == "Which name?")
    #expect(alert.actions == [.reply])
    #expect(alert.question == "Which name?")
    #expect(alert.category == .reply)

    let two = Self.question([("Which name?", nil, nil), ("Which folder?", nil, nil)])
    let both = RemoteMapping.alert(for: .item(two), device: Self.device(), inboxCount: 0)
    #expect(both.body == "Which name? and 1 more")
    #expect(both.actions.isEmpty)
    #expect(both.question == nil)

    for (other, secret) in [(false, false), (true, true)] {
      let closed = Self.question([("Token?", other, secret)])
      #expect(
        RemoteMapping.alert(for: .item(closed), device: Self.device(), inboxCount: 0).actions
          .isEmpty)
    }
  }

  @Test("An ask gets Reply on a phone that may send work, in a window's session")
  func askActions() {
    let ask = Self.ask("Shall I push?")
    #expect(
      RemoteMapping.alert(for: .item(ask), device: Self.device(), inboxCount: 0).actions
        == [.reply])
    #expect(
      RemoteMapping.alert(for: .item(ask), device: Self.device(sendsWork: false), inboxCount: 0)
        .actions.isEmpty)
    let background = Self.ask("Shall I push?", session: Self.row(place: .background))
    #expect(
      RemoteMapping.alert(for: .item(background), device: Self.device(), inboxCount: 0).actions
        .isEmpty)
  }

  // MARK: - The notifier on a source

  @Test("Items already waiting at start, and a background session's, notify from the looks")
  func seededAndBackground() async {
    let source = StubSource()
    let defaults = UserDefaults(suiteName: ScratchDefaults.name())!
    defaults.set(NotifySettings.Mode.always.rawValue, forKey: NotifySettings.modeKey)
    var now = t0
    var posted: [(Notice, Int)] = []
    let notifier = AwayNotifier(
      source: source, presence: PresenceStandIn(), defaults: defaults, now: { now },
      post: { posted.append(($0, $1)) })
    let waiting = Self.permission()
    source.items = [waiting]
    await notifier.look()
    now = after(5)
    await notifier.look()
    #expect(posted.map(\.0) == [.item(waiting)])
    #expect(posted.map(\.1) == [1])

    let background = Self.permission("r7", session: Self.row("s-bg", place: .background))
    source.items = [waiting, background]
    now = after(30)
    await notifier.look()
    now = after(35)
    await notifier.look()
    #expect(posted.map(\.0) == [.item(waiting), .item(background)])
  }

  @Test("A phone-sent turn waits a minute for its session to be listed, then is dropped")
  func unlistedTurn() {
    let on = NotifySettings(mode: .always)
    var core = NotifyCore()
    core.phoneTurn("s-new", lastActivity: nil)
    #expect(core.step(attention: [], sessions: [], settings: on, away: true, now: t0).isEmpty)
    #expect(core.phoneTurns["s-new"] != nil)
    let listed = Self.row("s-new", state: .idle, lastActivity: after(30))
    #expect(
      core.step(attention: [], sessions: [listed], settings: on, away: true, now: after(30))
        == [.turnEnd(listed, offer: nil)])

    core.phoneTurn("s-gone", lastActivity: t0)
    _ = core.step(attention: [], sessions: [], settings: on, away: true, now: after(40))
    #expect(core.phoneTurns["s-gone"] != nil)
    _ = core.step(attention: [], sessions: [], settings: on, away: true, now: after(100))
    #expect(core.phoneTurns["s-gone"] == nil)
  }

  @Test("Started, the notifier looks when a phone's turn is recorded, without a source change")
  func startedLoopLooksOnPhoneTurn() async throws {
    let source = StubSource()
    let defaults = UserDefaults(suiteName: ScratchDefaults.name())!
    defaults.set(NotifySettings.Mode.always.rawValue, forKey: NotifySettings.modeKey)
    let ended = Self.row(state: .idle, lastActivity: after(1), lastLine: "Done.")
    source.rows = [ended]
    var posted: [Notice] = []
    let notifier = AwayNotifier(
      source: source, presence: PresenceStandIn(), defaults: defaults,
      now: { [later = after(2)] in later },
      post: { notice, _ in posted.append(notice) })
    notifier.start()
    defer { notifier.stop() }
    // The first look, of what waits at start, finds nothing to post.
    try await Task.sleep(for: .milliseconds(200))
    #expect(posted.isEmpty)
    // The stub's source never changes: only the turn being recorded can wake the loop, well
    // before its 30 s tick.
    notifier.phoneTurn("s-1", lastActivity: t0)
    for _ in 0..<40 where posted.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
    #expect(posted == [.turnEnd(ended, offer: nil)])
  }

  @Test("Away is read from the presence, with the delay from Settings")
  func presenceDelay() async {
    let source = StubSource()
    let defaults = UserDefaults(suiteName: ScratchDefaults.name())!
    defaults.set(5, forKey: NotifySettings.delayKey)
    let presence = PresenceStandIn()
    var now = t0
    var posted: [Notice] = []
    let notifier = AwayNotifier(
      source: source, presence: presence, defaults: defaults, now: { now },
      post: { notice, _ in posted.append(notice) })
    source.items = [Self.permission()]
    await notifier.look()
    now = after(10)
    await notifier.look()
    #expect(posted.isEmpty)
    #expect(presence.asked == [300, 300])
    presence.idle = 400
    await notifier.look()
    #expect(posted.count == 1)
  }

  // MARK: - On the wire

  @Test("The notify frame opens with the phone's key, and a push status lands on its row")
  func wire() async throws {
    let source = StubSource()
    let store = RemoteStore(
      service: "test-\(UUID())",
      directory: FileManager.default.temporaryDirectory.appending(path: "remote-\(UUID())"),
      inMemory: true)
    let relay = RelayStandIn()
    let link = RemoteLink(
      source: source, store: store, defaults: UserDefaults(suiteName: ScratchDefaults.name())!)
    link.makeTransport = { _, _ in relay }
    link.makePresence = { PresenceStandIn() }
    link.beginPairing()
    relay.onStatus?(.connected)
    let code = try #require(link.pairing).code
    let phone = PhoneStandIn(code: code)
    relay.deliver(Frame(kind: .data, peer: phone.id, body: try phone.pairRequest()))
    #expect(link.notifier?.isRunning == true)
    relay.clear()

    let item = Self.permission()
    link.notify(.item(item), inboxCount: 2)
    let frame = try #require(relay.sent.first { $0.kind == .notify })
    #expect(frame.peer == phone.id)
    let request = try JSONDecoder().decode(PushRequest.self, from: frame.body)
    #expect(request.collapse.count == 32)
    let alert = try PushSeal.open(
      try #require(Data(base64URL: request.sealed)), at: phone.key, from: code.macPublicKey,
      macID: code.macID, deviceID: phone.id)
    #expect(alert.body == "Bash: make test")
    #expect(alert.inboxCount == 2)
    #expect(alert.actions == [.allow, .deny])

    relay.deliver(
      Frame(
        kind: .control, peer: .mac,
        body: try JSONEncoder().encode(Control.push(peer: phone.id, status: .noToken))))
    #expect(link.pushes[phone.id]?.status == .noToken)
  }
}

/// A presence the test sets: idle seconds and the lock.
@MainActor final class PresenceStandIn: Presence {
  var idle: TimeInterval = 0
  var locked = false
  private(set) var asked: [TimeInterval] = []

  func isAway(after delay: TimeInterval) -> Bool {
    asked.append(delay)
    return locked || idle >= delay
  }

  func changes() -> AsyncStream<Void> { AsyncStream { _ in } }
}

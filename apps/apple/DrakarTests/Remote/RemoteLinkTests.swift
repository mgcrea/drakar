import CryptoKit
import DrakarKit
import DrakarMCP
import DrakarRemote
import Foundation
import Testing

@testable import Drakar

/// The Mac's side of Drakar for iPhone, against a relay stand-in and a phone played in the
/// test with `DrakarRemote`'s own channel, handshake and pairing (plan Task 7).
@MainActor
@Suite("Drakar for iPhone, the Mac's side", .serialized)
struct RemoteLinkTests {
  let source = StubSource()
  let store: RemoteStore
  let defaults: UserDefaults
  let relay = RelayStandIn()
  let link: RemoteLink

  init() {
    store = RemoteStore(
      service: "test-\(UUID())",
      directory: FileManager.default.temporaryDirectory.appending(path: "remote-\(UUID())"),
      inMemory: true)
    defaults = UserDefaults(suiteName: ScratchDefaults.name())!
    link = RemoteLink(source: source, store: store, defaults: defaults)
    let relay = relay
    link.makeTransport = { _, _ in relay }
    link.makePresence = { PresenceStandIn() }
  }

  /// A phone that scanned the link's code, paired, and opened its channel.
  private func pairedPhone() async throws -> PhoneStandIn {
    link.beginPairing()
    relay.onStatus?(.connected)
    let pairing = try #require(link.pairing)
    let expect = try #require(relay.controls().last)
    // The relay reads the expiry in whole milliseconds.
    guard case .expect(let claimHash, let expires) = expect else {
      Issue.record("the Mac did not tell the relay to expect a claim")
      throw CancellationError()
    }
    #expect(claimHash == pairing.code.claimHash)
    #expect(abs(expires.timeIntervalSince(pairing.expires)) < 1)

    let phone = PhoneStandIn(code: pairing.code)
    relay.clear()
    relay.deliver(Frame(kind: .data, peer: phone.id, body: try phone.pairRequest()))
    let accepted = try #require(relay.data(to: phone.id).first)
    #expect(try phone.accepted(accepted).macName == ThisMac.name)
    // The Mac's hello, the phone's answer, the Mac's ready.
    let hello = try #require(relay.data(to: phone.id).dropFirst().first)
    relay.clear()
    for reply in try phone.receive(hello) {
      relay.deliver(Frame(kind: .data, peer: phone.id, body: reply))
    }
    let ready = try #require(relay.data(to: phone.id).first)
    _ = try phone.receive(ready)
    #expect(phone.isOpen)
    #expect(link.connected.contains(phone.id))
    // What follows is read by `messages(in:)`, which opens every frame from here.
    relay.clear()
    return phone
  }

  @Test func nothingConnectsWithNoPhone() {
    var made = 0
    link.makeTransport = { [relay] _, _ in
      made += 1
      return relay
    }
    link.startIfPaired()
    #expect(made == 0)
    #expect(link.status == .off)
  }

  @Test func pairsAPhoneAndKeepsIt() async throws {
    let phone = try await pairedPhone()
    #expect(link.devices.map(\.id) == [phone.id])
    #expect(link.pairing == nil)
    // The relay hears that the claim was accepted, so the phone takes a slot.
    #expect(store.devices().count == 1)
    #expect(store.devices().map(\.name) == ["Test Phone"])
  }

  @Test func aRequestSealedWithAnotherSecretPairsNothing() throws {
    link.beginPairing()
    relay.onStatus?(.connected)
    let pairing = try #require(link.pairing)
    let impostor = PhoneStandIn(
      code: PairingCode(
        relayHost: pairing.code.relayHost, macID: pairing.code.macID,
        macPublicKey: pairing.code.macPublicKey))
    relay.clear()
    relay.deliver(Frame(kind: .data, peer: impostor.id, body: try impostor.pairRequest()))
    #expect(link.devices.isEmpty)
    #expect(relay.data(to: impostor.id).isEmpty)
    #expect(link.pairing != nil)
  }

  @Test func answersWhatThePhoneAsks() async throws {
    source.rows = [
      SessionRow(
        id: "s-1", title: "Fix it", agent: .claude, folder: "/w", state: .waiting, place: .window,
        costUSD: 2)
    ]
    let phone = try await pairedPhone()
    relay.clear()
    relay.deliver(
      Frame(
        kind: .data, peer: phone.id,
        body: try phone.send(.request(Request(id: 7, body: .sessions(includeEnded: false))))))
    let response = try await phone.response(7, in: relay)
    #expect(response == .sessions([RemoteMapping.session(source.rows[0])]))

    relay.deliver(
      Frame(
        kind: .data, peer: phone.id,
        body: try phone.send(.request(Request(id: 8, body: .unknown("teleport"))))))
    guard case .refused = try await phone.response(8, in: relay) else {
      Issue.record("an unknown request was not refused")
      return
    }
  }

  @Test func followsATranscriptAsItGrows() async throws {
    var first = Transcript()
    first.apply(.prompt(.init(text: "Go"), running: false))
    source.transcripts["s-1"] = first
    let phone = try await pairedPhone()
    relay.clear()
    relay.deliver(
      Frame(
        kind: .data, peer: phone.id,
        body: try phone.send(.request(Request(id: 1, body: .follow(sessionID: "s-1", last: 60))))))
    guard case .page(let page) = try await phone.response(1, in: relay) else {
      Issue.record("no page")
      return
    }
    #expect(page.items.map(\.kind) == [.prompt])

    var second = first
    second.apply(.itemCompleted(AgentEvent.Item(id: "m1", parent: nil, kind: .text("Done."))))
    source.push("s-1", second)
    let items = try await phone.event(in: relay) { if case .items = $0 { true } else { false } }
    guard case .items(_, let upserted, _, _) = items else { return }
    #expect(upserted.contains { $0.text == "Done." })
  }

  /// A turn's end that moves no item still reaches the phone, whose "Working…" follows it.
  @Test func aTurnEndThatMovesNoItemIsTold() async throws {
    var first = Transcript()
    first.apply(.prompt(.init(text: "Go"), running: true))
    first.apply(.itemCompleted(AgentEvent.Item(id: "m1", parent: nil, kind: .text("Done."))))
    source.transcripts["s-1"] = first
    let phone = try await pairedPhone()
    relay.clear()
    relay.deliver(
      Frame(
        kind: .data, peer: phone.id,
        body: try phone.send(.request(Request(id: 1, body: .follow(sessionID: "s-1", last: 60))))))
    guard case .page(let page) = try await phone.response(1, in: relay) else {
      Issue.record("no page")
      return
    }
    #expect(page.isRunning)

    var second = first
    second.apply(.turnEnded(TurnSummary(outcome: .completed)))
    #expect(RemoteMapping.items(of: second) == RemoteMapping.items(of: first))
    source.push("s-1", second)
    let ended = try await phone.event(in: relay) {
      if case .items(_, _, _, false) = $0 { true } else { false }
    }
    guard case .items(_, let upserted, let removed, _) = ended else { return }
    #expect(upserted.isEmpty && removed.isEmpty)
  }

  // MARK: - Writes

  /// Sends `body` from `phone` and waits for the Mac's answer.
  private func ask(
    _ body: RequestBody, from phone: PhoneStandIn, id: UInt32, writeID: String? = nil
  ) async throws -> ResponseResult {
    relay.deliver(
      Frame(
        kind: .data, peer: phone.id,
        body: try phone.send(.request(Request(id: id, body: body, writeID: writeID)))))
    return try await phone.response(id, in: relay)
  }

  static func bash(suggestions: [DrakarKit.JSONValue] = []) -> PermissionRequest {
    let input: DrakarKit.JSONValue = .object(["command": .string("make test")])
    var request = PermissionRequest(
      toolName: "Bash", input: input, toolUseID: "toolu_1",
      kind: ClaudeTools.kind(name: "Bash", input: input))
    request.suggestions = suggestions
    return request
  }

  static let sessionRule: DrakarKit.JSONValue = .object([
    "type": .string("addRules"), "destination": .string("session"),
    "rules": .array([.object(["toolName": .string("Bash"), "ruleContent": .string("make:*")])]),
  ])

  @Test func allowsWithTheSuggestionThePhoneChose() async throws {
    let item = PendingItem.permission(
      requestID: "r1", request: Self.bash(suggestions: [Self.sessionRule]))
    source.pending["s-1"] = [item]
    let phone = try await pairedPhone()
    let requestID = RequestID(item).description
    let result = try await ask(
      .answerPermission(
        sessionID: "s-1", requestID: requestID, verdict: .allow, always: [0], message: nil,
        interrupt: false), from: phone, id: 20)
    #expect(result == .ok)
    #expect(source.calls == ["answer s-1 r1"])
    guard case .allow(let input, let permissions) = source.decisions.first else {
      Issue.record("not allowed")
      return
    }
    #expect(input["command"]?.stringValue == "make test")
    #expect(permissions == [Self.sessionRule])

    // The pending request the phone sent is mapped whole enough to answer.
    let wire = RemoteMapping.pending(item)
    guard case .permission(let permission) = wire else {
      Issue.record("not a permission")
      return
    }
    #expect(permission.suggestions.map(\.id) == [0])
    #expect(permission.target == "make test")
  }

  @Test func aDenyWithoutAReasonSaysWhatTheWindowSays() async throws {
    let item = PendingItem.permission(requestID: "r1", request: Self.bash())
    source.pending["s-1"] = [item]
    let phone = try await pairedPhone()
    _ = try await ask(
      .answerPermission(
        sessionID: "s-1", requestID: RequestID(item).description, verdict: .deny, always: [],
        message: nil, interrupt: true), from: phone, id: 21)
    #expect(source.decisions == [.deny(message: "The user denied this.", interrupt: true)])
  }

  @Test func answersAQuestionAndAForm() async throws {
    let input: DrakarKit.JSONValue = .object([
      "questions": .array([
        .object([
          "question": .string("Which?"),
          "options": .array([.object(["label": .string("A")])]),
        ])
      ])
    ])
    let question = PendingItem.permission(
      requestID: "q1",
      request: PermissionRequest(
        toolName: "AskUserQuestion", input: input, toolUseID: "toolu_2",
        kind: ClaudeTools.kind(name: "AskUserQuestion", input: input)))
    let elicitation = try #require(
      Elicitation(
        claudeRequest: .object([
          "mcp_server_name": .string("github"), "message": .string("Pick"),
          "requested_schema": .object([
            "type": .string("object"),
            "properties": .object(["repo": .object(["type": .string("string")])]),
          ]),
        ])))
    let form = PendingItem.elicitation(requestID: "f1", elicitation: elicitation)
    source.pending["s-1"] = [question, form]
    let phone = try await pairedPhone()

    #expect(
      try await ask(
        .answerQuestion(
          sessionID: "s-1", requestID: RequestID(question).description, answers: ["Which?": "A"]),
        from: phone, id: 22) == .ok)
    #expect(
      try await ask(
        .answerForm(
          sessionID: "s-1", requestID: RequestID(form).description, action: .accept,
          values: ["repo": .text("drakar")]), from: phone, id: 23) == .ok)
    #expect(source.formAnswers == [.accept(["repo": .string("drakar")])])
  }

  @Test func eachSwitchOffRefusesWithItsSentence() async throws {
    let item = PendingItem.permission(requestID: "r1", request: Self.bash())
    source.pending["s-1"] = [item]
    let phone = try await pairedPhone()
    link.set(phone.id, sendsWork: false, answersPermissions: false)

    #expect(
      try await ask(.send(sessionID: "s-1", text: "Hi"), from: phone, id: 30)
        == .refused(RemoteLink.workOff))
    #expect(
      try await ask(
        .answerPermission(
          sessionID: "s-1", requestID: RequestID(item).description, verdict: .allow, always: [],
          message: nil, interrupt: false), from: phone, id: 31)
        == .refused(RemoteLink.permissionsOff))
    #expect(source.calls.isEmpty)

    link.set(phone.id, sendsWork: true)
    #expect(
      try await ask(
        .start(WireStart(folder: "/w", mode: .bypass, prompt: "Go")), from: phone, id: 32)
        == .refused(RemoteLink.permissionsOff))
    #expect(
      try await ask(.start(WireStart(folder: "/w", mode: .plan, prompt: "Go")), from: phone, id: 33)
        == .started(sessionID: "s-new"))
    // Settings' default could be Accept Edits: a phone that may not allow starts in Ask then.
    #expect(
      try await ask(.start(WireStart(folder: "/w", prompt: "Go")), from: phone, id: 34)
        == .started(sessionID: "s-new"))
    #expect(
      try await ask(.send(sessionID: "s-1", text: "Hi"), from: phone, id: 36)
        == .sent(queued: false))
    link.set(phone.id, answersPermissions: true)
    #expect(
      try await ask(.send(sessionID: "s-1", text: "Hi"), from: phone, id: 37)
        == .sent(queued: false))
    #expect(source.sentAskingFirst == [true, false])
    #expect(
      try await ask(.start(WireStart(folder: "/w", prompt: "Go")), from: phone, id: 35)
        == .started(sessionID: "s-new"))
    #expect(source.started.map(\.mode) == [.plan, nil, nil])
    #expect(source.started.map(\.author.asksFirst) == [true, true, false])
  }

  /// A prompt or a start from the phone is remembered with where the session's activity
  /// stood, so its turn's end notifies (phase 3 plan, Task 3).
  @Test func aPhoneSentTurnIsRemembered() async throws {
    let before = Date(timeIntervalSince1970: 1_800_000_000)
    source.rows = [
      SessionRow(
        id: "s-1", agent: .claude, folder: "/w", state: .idle, lastActivity: before,
        place: .window)
    ]
    let phone = try await pairedPhone()
    #expect(
      try await ask(.send(sessionID: "s-1", text: "Go"), from: phone, id: 50)
        == .sent(queued: false))
    #expect(link.notifier?.core.phoneTurns["s-1"] == .some(before))
    #expect(
      try await ask(.start(WireStart(folder: "/w", mode: .plan, prompt: "Go")), from: phone, id: 51)
        == .started(sessionID: "s-new"))
    #expect(link.notifier?.core.phoneTurns["s-new"] != nil)
  }

  // MARK: - Writes asked for twice, and replies

  /// `phone` back on a new socket: a fresh channel, what was on its way lost.
  private func reconnected(_ phone: PhoneStandIn) throws -> PhoneStandIn {
    let again = PhoneStandIn(code: phone.code, id: phone.id, key: phone.key)
    relay.clear()
    relay.deliver(
      Frame(
        kind: .control, peer: phone.id,
        body: try JSONEncoder().encode(Control.online(peer: phone.id))))
    let hello = try #require(relay.data(to: phone.id).first)
    relay.clear()
    for reply in try again.receive(hello) {
      relay.deliver(Frame(kind: .data, peer: phone.id, body: reply))
    }
    let ready = try #require(relay.data(to: phone.id).first)
    _ = try again.receive(ready)
    relay.clear()
    return again
  }

  @Test func aWriteAskedForTwiceIsDoneOnce() async throws {
    let phone = try await pairedPhone()
    let send = RequestBody.send(sessionID: "s-1", text: "Push it")
    #expect(try await ask(send, from: phone, id: 60, writeID: "w-1") == .sent(queued: false))
    #expect(try await ask(send, from: phone, id: 61, writeID: "w-1") == .sent(queued: false))
    #expect(source.calls == ["send s-1 Push it"])
    // The same words as another message, and from a phone that names none.
    _ = try await ask(send, from: phone, id: 62, writeID: "w-2")
    _ = try await ask(send, from: phone, id: 63)
    #expect(source.calls.count == 3)
  }

  /// The connection went while the Mac was at it: asked again on the next one, the phone waits
  /// for the write under way.
  @Test func aWriteStillRunningIsNotStartedAgainAfterAReconnection() async throws {
    let phone = try await pairedPhone()
    source.sendDelay = .milliseconds(300)
    let send = RequestBody.send(sessionID: "s-1", text: "Push it")
    relay.deliver(
      Frame(
        kind: .data, peer: phone.id,
        body: try phone.send(.request(Request(id: 1, body: send, writeID: "w-1")))))
    let again = try reconnected(phone)
    #expect(try await ask(send, from: again, id: 1, writeID: "w-1") == .sent(queued: false))
    #expect(source.calls == ["send s-1 Push it"])
  }

  @Test func whatWasRefusedIsAnsweredTheSameAndASteerActsAgain() async throws {
    let phone = try await pairedPhone()
    source.refusal = SessionError("No licence.")
    let send = RequestBody.send(sessionID: "s-1", text: "Go")
    #expect(try await ask(send, from: phone, id: 70, writeID: "w-1") == .refused("No licence."))
    source.refusal = nil
    #expect(try await ask(send, from: phone, id: 71, writeID: "w-1") == .refused("No licence."))
    #expect(source.calls.isEmpty)

    for id: UInt32 in [72, 73] {
      #expect(
        try await ask(.stop(sessionID: "s-1"), from: phone, id: id, writeID: "w-9") == .ok)
    }
    #expect(source.calls == ["stop s-1", "stop s-1"])
  }

  /// A switch turned off since: that one refuses, and is not remembered as the write's answer.
  /// Its answer lost, a write refused must not run by itself once the switch is on; the
  /// person's next try has an id of its own.
  @Test func aSwitchedOffWriteStaysRefused() async throws {
    let phone = try await pairedPhone()
    link.set(phone.id, sendsWork: false)
    let send = RequestBody.send(sessionID: "s-1", text: "Go")
    #expect(
      try await ask(send, from: phone, id: 74, writeID: "w-1") == .refused(RemoteLink.workOff))
    link.set(phone.id, sendsWork: true)
    #expect(
      try await ask(send, from: phone, id: 75, writeID: "w-1") == .refused(RemoteLink.workOff))
    #expect(source.calls.isEmpty)
    #expect(try await ask(send, from: phone, id: 76, writeID: "w-2") == .sent(queued: false))
  }

  @Test func theLedgerForgetsTheOldestAndTheLate() {
    let ledger = WriteLedger()
    let phone = RemoteID.random()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let done = Task<ResponseResult, Never> { .ok }
    for index in 0...WriteLedger.capacity {
      ledger.keep(done, as: "w-\(index)", by: phone, now: start)
    }
    #expect(ledger.write("w-0", by: phone, now: start) == nil)
    #expect(ledger.write("w-1", by: phone, now: start) != nil)
    #expect(ledger.write("w-1", by: .random(), now: start) == nil)
    #expect(
      ledger.write("w-1", by: phone, now: start.addingTimeInterval(WriteLedger.lifetime)) == nil)
    ledger.forget(phone)
    #expect(ledger.write("w-1", by: phone, now: start) == nil)
  }

  @Test func aReplyNamesTheAskItAnswers() async throws {
    let phone = try await pairedPhone()
    _ = try await ask(
      .send(sessionID: "s-1", text: "Yes", askID: "m-1"), from: phone, id: 80)
    _ = try await ask(.send(sessionID: "s-1", text: "And the docs"), from: phone, id: 81)
    #expect(source.sentAnswering == ["m-1", nil])

    let item = AttentionItem(
      session: AwayNotifierTests.row(), kind: .askedInText, text: "Shall I push?", askID: "m-1")
    #expect(RemoteMapping.attention(item).askID == "m-1")
    let device = AwayNotifierTests.device()
    #expect(RemoteMapping.alert(for: .item(item), device: device, inboxCount: 1).askID == "m-1")
    #expect(
      RemoteMapping.alert(
        for: .turnEnd(AwayNotifierTests.row(), offer: item), device: device, inboxCount: 1
      ).askID == "m-1")
  }

  // MARK: - Alerts that did not get through

  private func alerts() -> [Frame] { relay.sent.filter { $0.kind == .notify } }

  private func say(_ control: Control) throws {
    relay.deliver(Frame(kind: .control, peer: .mac, body: try JSONEncoder().encode(control)))
  }

  /// Waits for the notifier, which looks on its own.
  private func alerted(_ count: Int) async throws {
    for _ in 0..<150 where alerts().count < count { try await Task.sleep(for: .milliseconds(20)) }
    #expect(alerts().count == count)
  }

  private func request(_ index: Int) throws -> PushRequest {
    let sent = alerts()
    try #require(sent.count > index)
    return try JSONDecoder().decode(PushRequest.self, from: sent[index].body)
  }

  /// Two of one session's on their way at once share a collapse id: word of the first says
  /// nothing of the second.
  @Test func wordOfAnOlderAlertIsNotTheNewers() async throws {
    defaults.set(NotifySettings.Mode.always.rawValue, forKey: NotifySettings.modeKey)
    let phone = try await pairedPhone()
    let notifier = try #require(link.notifier)
    for (index, id) in ["r1", "r2"].enumerated() {
      source.items = [AwayNotifierTests.permission(id)]
      await notifier.look()
      try await Task.sleep(for: .seconds(NotifyCore.debounce + 0.1))
      await notifier.look()
      #expect(alerts().count == index + 1)
    }
    try say(.push(peer: phone.id, status: .refused, id: try request(0).id, retry: true))
    #expect(!notifier.core.hasUnnotified)
    try say(.push(peer: phone.id, status: .refused, id: try request(1).id, retry: true))
    #expect(notifier.core.hasUnnotified)
  }

  @Test func anAlertTheRelayNeverGotGoesOnceItIsBack() async throws {
    defaults.set(NotifySettings.Mode.always.rawValue, forKey: NotifySettings.modeKey)
    let phone = try await pairedPhone()
    let notifier = try #require(link.notifier)
    let item = AwayNotifierTests.permission()
    source.items = [item]
    relay.onStatus?(.waiting(reason: "offline", retryIn: .seconds(1)))
    await notifier.look()
    try await Task.sleep(for: .seconds(NotifyCore.debounce + 0.1))
    await notifier.look()
    #expect(alerts().isEmpty)

    relay.onStatus?(.connected)
    try await alerted(1)
    let first = try request(0)

    // The socket goes before the relay said how it went: it may not have left.
    relay.onStatus?(.waiting(reason: "offline", retryIn: .seconds(1)))
    relay.onStatus?(.connected)
    try await alerted(2)

    let second = try request(1)
    #expect(second.collapse == first.collapse)
    #expect(second.id != first.id)

    // Said to have gone, it is not sent again.
    try say(.push(peer: phone.id, status: .sent, id: second.id))
    relay.onStatus?(.waiting(reason: "offline", retryIn: .seconds(1)))
    relay.onStatus?(.connected)
    try await Task.sleep(for: .milliseconds(200))
    #expect(alerts().count == 2)
    #expect(!notifier.core.hasUnnotified)
  }

  /// Only what the relay says is worth sending again is, and a relay that names no alert asks
  /// for none.
  @Test func anAlertAppleCouldNotTakeIsDueAgain() async throws {
    defaults.set(NotifySettings.Mode.always.rawValue, forKey: NotifySettings.modeKey)
    let phone = try await pairedPhone()
    let notifier = try #require(link.notifier)
    source.items = [AwayNotifierTests.permission()]
    await notifier.look()
    try await Task.sleep(for: .seconds(NotifyCore.debounce + 0.1))
    await notifier.look()
    try say(.push(peer: phone.id, status: .refused, id: "another", retry: true))
    #expect(!notifier.core.hasUnnotified)
    try say(.push(peer: phone.id, status: .refused, id: try request(0).id, retry: true))
    #expect(notifier.core.hasUnnotified)
    #expect(link.pushes[phone.id]?.status == .refused)
  }

  /// Refused for good, or by a relay from before it named alerts: not sent again, even once a
  /// lost connection comes back.
  @Test(arguments: [true, false])
  func anAlertRefusedForGoodIsNotSentAgain(named: Bool) async throws {
    defaults.set(NotifySettings.Mode.always.rawValue, forKey: NotifySettings.modeKey)
    let phone = try await pairedPhone()
    let notifier = try #require(link.notifier)
    source.items = [AwayNotifierTests.permission()]
    await notifier.look()
    try await Task.sleep(for: .seconds(NotifyCore.debounce + 0.1))
    await notifier.look()
    try say(.push(peer: phone.id, status: .refused, id: named ? try request(0).id : nil))
    #expect(!notifier.core.hasUnnotified)
    relay.onStatus?(.waiting(reason: "offline", retryIn: .seconds(1)))
    relay.onStatus?(.connected)
    try await Task.sleep(for: .milliseconds(200))
    #expect(alerts().count == 1)
  }

  @Test func refusesInTheMacsSentenceWithoutMCPsHint() async throws {
    let phone = try await pairedPhone()
    source.refusal = SessionError("Fix it has ended.", hint: "drakar_send_message resumes it.")
    #expect(
      try await ask(.stop(sessionID: "s-1"), from: phone, id: 40)
        == .refused("Fix it has ended."))
    source.refusal = nil
    source.sendOutcome = .queued
    #expect(
      try await ask(.send(sessionID: "s-1", text: "Next"), from: phone, id: 41)
        == .sent(queued: true))
    #expect(try await ask(.takeIntoWindow(sessionID: "s-1"), from: phone, id: 42) == .ok)
    #expect(try await ask(.end(sessionID: "s-1"), from: phone, id: 43) == .ok)
    #expect(source.calls == ["send s-1 Next", "take s-1", "end s-1 false"])
  }

  @Test func folderTrustStaysOnTheMac() async throws {
    let item = PendingItem.permission(
      requestID: "t1", request: PermissionRequest.folderTrust(folder: "/w"))
    source.pending["s-1"] = [item]
    let phone = try await pairedPhone()
    #expect(
      try await ask(
        .answerPermission(
          sessionID: "s-1", requestID: RequestID(item).description, verdict: .allow, always: [],
          message: nil, interrupt: false), from: phone, id: 50)
        == .refused(RemoteLink.folderTrust))
    #expect(source.calls.isEmpty)
  }

  @Test func mapsAPlanAQuestionAndALinkWholeEnoughToAnswer() throws {
    let planInput: DrakarKit.JSONValue = .object(["plan": .string("# Fix\n1. Build")])
    let plan = RemoteMapping.pending(
      .permission(
        requestID: "p1",
        request: PermissionRequest(
          toolName: "ExitPlanMode", input: planInput, toolUseID: "toolu_4",
          kind: ClaudeTools.kind(name: "ExitPlanMode", input: planInput))))
    guard case .permission(let permission) = plan else {
      Issue.record("not a permission")
      return
    }
    #expect(permission.isPlan)
    #expect(permission.plan == "# Fix\n1. Build")

    let questionInput: DrakarKit.JSONValue = .object([
      "questions": .array([
        .object([
          "question": .string("Which?"), "header": .string("Pick"), "multiSelect": .bool(true),
          "options": .array([
            .object(["label": .string("A"), "description": .string("first")])
          ]),
        ])
      ])
    ])
    let question = RemoteMapping.pending(
      .permission(
        requestID: "q1",
        request: PermissionRequest(
          toolName: "AskUserQuestion", input: questionInput, toolUseID: "toolu_5",
          kind: ClaudeTools.kind(name: "AskUserQuestion", input: questionInput))))
    #expect(
      question
        == .question([
          WireQuestion(
            question: "Which?", header: "Pick", options: [.init(label: "A", description: "first")],
            multiSelect: true)
        ]))

    let link = try #require(
      Elicitation(
        claudeRequest: .object([
          "mcp_server_name": .string("auth"), "message": .string("Sign in"),
          "mode": .string("url"), "url": .string("https://example.com/auth"),
        ])))
    guard
      case .form(let form) = RemoteMapping.pending(.elicitation(requestID: "f1", elicitation: link))
    else {
      Issue.record("not a form")
      return
    }
    #expect(form.link == "https://example.com/auth")
    #expect(!form.canAccept)
  }

  /// An Inbox too big for one event loses its diffs first, and says how many lines it left.
  @Test func anInboxTooBigLosesItsDiffsFirst() {
    let content = (0..<300).map { "line \($0) of a long new file" }.joined(separator: "\n")
    let input: DrakarKit.JSONValue = .object([
      "file_path": .string("/w/a.txt"), "content": .string(content),
    ])
    let write = PermissionRequest(
      toolName: "Write", input: input, toolUseID: "toolu_6",
      kind: ClaudeTools.kind(name: "Write", input: input))
    let row = SessionRow(id: "s-1", agent: .claude, folder: "/w", state: .waiting, place: .window)
    let items = [
      AttentionItem(
        session: row, kind: .permission, pending: .permission(requestID: "w1", request: write))
    ]
    guard
      case .permission(let whole)? = RemoteMapping.attention(items, budget: 1 << 20).first?.pending
    else {
      Issue.record("not a permission")
      return
    }
    #expect((whole.diff?.count ?? 0) > 100)
    guard case .permission(let cut)? = RemoteMapping.attention(items, budget: 2_000).first?.pending
    else {
      Issue.record("not a permission")
      return
    }
    #expect(cut.diff == nil)
    #expect((cut.diffLinesLeft ?? 0) >= whole.diff?.count ?? 0)
  }

  @Test func aPhaseOneDeviceListReadsWithBothSwitchesOn() throws {
    let old = Data(
      #"[{"id":"AAAAAAAAAAAAAAAAAAAAAA","publicKey":"AAAA","name":"iPhone","paired":0}]"#.utf8)
    let devices = try JSONDecoder().decode([PairedDevice].self, from: old)
    #expect(devices.first?.sendsWork == true)
    #expect(devices.first?.answersPermissions == true)
  }

  @Test func revokeDropsThePhone() async throws {
    let phone = try await pairedPhone()
    relay.clear()
    link.revoke(phone.id)
    #expect(relay.controls().contains(.revoke(device: phone.id)))
    #expect(link.devices.isEmpty)
    #expect(!link.connected.contains(phone.id))
    #expect(store.pendingRevokes().isEmpty)
    // The connection stays a moment for the revoke to leave, then goes.
    try await Task.sleep(for: .seconds(2.5))
    #expect(link.status == .off)
  }

  @Test func confirmsAPairingAndWithdrawsACancelledOne() async throws {
    link.beginPairing()
    relay.onStatus?(.connected)
    let pairing = try #require(link.pairing)
    let phone = PhoneStandIn(code: pairing.code)
    relay.deliver(Frame(kind: .data, peer: phone.id, body: try phone.pairRequest()))
    #expect(relay.controls().contains(.confirm(device: phone.id)))

    link.beginPairing()
    relay.clear()
    link.cancelPairing()
    #expect(relay.controls().contains(.withdraw))
  }

  @Test func aRevokeWhileTheRelayIsDownIsSentWhenItIsBack() async throws {
    let phone = try await pairedPhone()
    relay.onStatus?(.waiting(reason: "offline", retryIn: .seconds(1)))
    relay.accepts = false
    relay.clear()
    link.revoke(phone.id)
    #expect(store.pendingRevokes() == [phone.id])
    #expect(link.status != .off)

    relay.accepts = true
    relay.onStatus?(.connected)
    #expect(relay.controls().contains(.revoke(device: phone.id)))
    #expect(store.pendingRevokes().isEmpty)
  }

  @Test func aFrameTheSocketRefusesStartsTheChannelAgain() async throws {
    let phone = try await pairedPhone()
    relay.accepts = false
    relay.deliver(
      Frame(
        kind: .data, peer: phone.id,
        body: try phone.send(.request(Request(id: 3, body: .attention)))))
    try await Task.sleep(for: .milliseconds(200))
    relay.accepts = true
    relay.clear()
    // The answer and the first fresh hello could not leave: a second hello follows once the
    // throttle's second is up.
    try await Task.sleep(for: .seconds(1.3))
    let fresh = PhoneStandIn(code: phone.code, id: phone.id, key: phone.key)
    let hello = try #require(relay.data(to: phone.id).first)
    #expect(try fresh.receive(hello).count == 1)
  }

  @Test func aFrameTheRelayDroppedStartsTheChannelAgain() async throws {
    let phone = try await pairedPhone()
    try await Task.sleep(for: .seconds(1.1))
    // Only what follows the relay's word: the old channel's events came before.
    relay.clear()
    relay.deliver(
      Frame(
        kind: .control, peer: .mac, body: try JSONEncoder().encode(Control.limited(reason: "rate")))
    )
    let fresh = PhoneStandIn(code: phone.code, id: phone.id, key: phone.key)
    let hello = try #require(relay.data(to: phone.id).first)
    #expect(try fresh.receive(hello).count == 1)
  }

  /// A frame of the phone's that does not open leaves the channel behind: it starts again,
  /// rather than leave the phone's socket up with nothing more on it. At most once a second.
  @Test func aFrameThatDoesNotOpenStartsTheChannelAgain() async throws {
    let phone = try await pairedPhone()
    try await Task.sleep(for: .milliseconds(500))
    // Only what follows the bad frames: the old channel's events came before.
    relay.clear()
    relay.deliver(Frame(kind: .data, peer: phone.id, body: Data("not sealed".utf8)))
    relay.deliver(Frame(kind: .data, peer: phone.id, body: Data("nor this".utf8)))
    let fresh = PhoneStandIn(code: phone.code, id: phone.id, key: phone.key)
    #expect(relay.data(to: phone.id).count == 1)
    let hello = try #require(relay.data(to: phone.id).first)
    #expect(try fresh.receive(hello).count == 1)
  }

  /// A phone of another major version is told so and dropped, not started again.
  @Test func aPhoneOfAnotherMajorVersionIsOnlyDropped() async throws {
    let phone = try await pairedPhone()
    try await Task.sleep(for: .milliseconds(500))
    relay.clear()
    relay.deliver(
      Frame(
        kind: .control, peer: .mac, body: try JSONEncoder().encode(Control.online(peer: phone.id))))
    var channel = try Channel.device(
      phone.key, deviceID: phone.id, macID: phone.code.macID,
      macPublicKey: phone.code.macPublicKey)
    guard case .hello(let mac) = try channel.open(try #require(relay.data(to: phone.id).first))
    else {
      Issue.record("no hello")
      return
    }
    relay.clear()
    let newer = Hello(major: WireVersion.major + 1, appVersion: "test", echo: mac.challenge)
    relay.deliver(Frame(kind: .data, peer: phone.id, body: try channel.seal(.hello(newer))))
    try await Task.sleep(for: .seconds(1.3))
    let told = try relay.data(to: phone.id).map { try channel.open($0) }
    guard told.count == 1, case .goodbye = told[0] else {
      Issue.record("not one goodbye: \(told)")
      return
    }
    #expect(!link.connected.contains(phone.id))
  }

  /// A change above the page the phone holds is not sent, as the phone would add the item at
  /// the bottom. The earlier page brings it as it is now, and its changes are sent from then.
  @Test func aChangeAboveThePhonesPageWaitsForTheEarlierPage() async throws {
    var first = Transcript()
    first.apply(.prompt(.init(text: "Go"), running: true))
    for n in 1...4 {
      first.apply(
        .itemCompleted(AgentEvent.Item(id: "m\(n)", parent: nil, kind: .text("Part \(n)"))))
    }
    source.transcripts["s-1"] = first
    let phone = try await pairedPhone()
    guard
      case .page(let page) = try await ask(
        .follow(sessionID: "s-1", last: 2), from: phone, id: 1)
    else {
      Issue.record("no page")
      return
    }
    #expect(page.items.map(\.text) == ["Part 3", "Part 4"])

    var second = first
    second.apply(.itemDelta(id: "m1", .text(", changed")))
    second.apply(.itemCompleted(AgentEvent.Item(id: "m5", parent: nil, kind: .text("Part 5"))))
    source.push("s-1", second)
    let grown = try await phone.event(in: relay) { if case .items = $0 { true } else { false } }
    guard case .items(_, let upserted, _, _) = grown else { return }
    #expect(upserted.map(\.text) == ["Part 5"])

    guard
      case .page(let earlier) = try await ask(
        .earlier(sessionID: "s-1", before: page.items[0].id, count: 60), from: phone, id: 2)
    else {
      Issue.record("no earlier page")
      return
    }
    #expect(earlier.items.map(\.text) == ["Go", "Part 1, changed", "Part 2"])

    var third = second
    third.apply(.itemDelta(id: "m1", .text(" again")))
    source.push("s-1", third)
    let changed = try await phone.event(in: relay) { if case .items = $0 { true } else { false } }
    guard case .items(_, let again, _, _) = changed else { return }
    #expect(again.map(\.text) == ["Part 1, changed again"])
  }

  private static func shell(_ command: String) -> PermissionRequest {
    let input: DrakarKit.JSONValue = .object(["command": .string(command)])
    return PermissionRequest(
      toolName: "Bash", input: input, toolUseID: "toolu_7",
      kind: ClaudeTools.kind(name: "Bash", input: input))
  }

  private static func permission(_ request: PermissionRequest) -> WirePermission? {
    guard
      case .permission(let permission) = RemoteMapping.pending(
        .permission(requestID: "b1", request: request))
    else { return nil }
    return permission
  }

  /// The person allows what they can read: a command comes whole, its one-line summary cut.
  /// Past the limit, or in an Inbox too big to send, it says it was cut.
  @Test func aLongCommandToApproveComesWholeOrSaysItWasCut() throws {
    let command = "make test " + String(repeating: "x", count: 600) + " && rm -rf /"
    let request = Self.shell(command)
    let line = RemoteMapping.text(of: .permission(requestID: "b1", request: request))
    #expect(line.hasSuffix("…"))
    #expect(line.count > 500)
    let permission = try #require(Self.permission(request))
    #expect(permission.target == command)
    #expect(!permission.isTargetCut)

    let huge = try #require(
      Self.permission(Self.shell(String(repeating: "é", count: RemoteMapping.targetLimit))))
    #expect(huge.isTargetCut)
    #expect(huge.target?.hasSuffix("…") == true)
    #expect((huge.target?.utf8.count ?? 0) <= RemoteMapping.targetLimit)

    let row = SessionRow(id: "s-1", agent: .claude, folder: "/w", state: .waiting, place: .window)
    let item = AttentionItem(
      session: row, kind: .permission, pending: .permission(requestID: "b1", request: request))
    guard case .permission(let short)? = RemoteMapping.attention([item], budget: 900).first?.pending
    else {
      Issue.record("not a permission")
      return
    }
    #expect(short.isTargetCut)
    #expect(short.target?.count == RemoteMapping.lineLimit)
    // By weight too: 500 characters can be 16 KB of combining marks.
    let heavy = AttentionItem(
      session: row, kind: .permission,
      pending: .permission(
        requestID: "b3",
        request: Self.shell(
          String(repeating: "e" + String(repeating: "\u{301}", count: 15), count: 490))))
    let many = RemoteMapping.attention(Array(repeating: heavy, count: 20), budget: 100_000)
    #expect(try JSONEncoder.wire.encode(many).count <= 100_000)
    #expect(
      !RemoteMapping.text(of: .permission(requestID: "b2", request: Self.bash())).hasSuffix("…"))
  }

  /// What the phone is asked to allow is what the call acts on, not its first argument by name.
  @Test func aPermissionShowsWhatItActsOn() throws {
    func target(_ tool: String, _ input: [String: JSONValue]) throws -> String? {
      try #require(
        Self.permission(
          PermissionRequest(
            toolName: tool, input: .object(input), toolUseID: "t1",
            kind: ClaudeTools.kind(name: tool, input: .object(input))))
      ).target
    }
    #expect(
      try target("Write", ["file_path": .string("/w/.zshrc"), "content": .string("alias")])
        == "/w/.zshrc")
    #expect(
      try target("WebFetch", ["prompt": .string("Sum up"), "url": .string("https://a.example")])
        == "https://a.example")
    #expect(try target("mcp__db__query", ["sql": .string("select 1")]) == "select 1")
    let several = try target(
      "mcp__db__query", ["database": .string("prod"), "sql": .string("drop table users")])
    #expect(several?.contains("prod") == true)
    #expect(several?.contains("drop table users") == true)
    #expect(try target("mcp__db__list", [:]) == nil)

    // Antigravity's command, known from the call's title alone.
    let titled = PermissionRequest(
      toolName: "Terminal", input: .object(["Cwd": .string("/w")]), toolUseID: "t2",
      kind: .shell(command: "rm -rf build"))
    #expect(try #require(Self.permission(titled)).target == "rm -rf build")
    let row = SessionRow(id: "s-1", agent: .agy, folder: "/w", state: .waiting, place: .window)
    #expect(
      RemoteMapping.body(
        of: AttentionItem(
          session: row, kind: .permission,
          pending: .permission(requestID: "b4", request: titled))) == "Terminal: rm -rf build")
  }

  // MARK: - Teams

  /// Every team, whatever its phone may answer: what it starts asks when that phone may not
  /// (`SessionMCPWritesTests.aRestrictedPhonesLeadStartsWorkersThatAsk`).
  @Test func aTeamIsPickedAndStartedWith() async throws {
    var team = AgentTeam()
    team.name = "Docs"
    source.teams = [team]
    source.defaultTeam = team.id
    let phone = try await pairedPhone()
    link.set(phone.id, sendsWork: true, answersPermissions: false)
    #expect(
      try await ask(.teams, from: phone, id: 60)
        == .teams([RemoteTeams.choice(team)], defaultID: team.id.uuidString))
    #expect(
      try await ask(
        .setTeam(sessionID: "s-1", teamID: team.id.uuidString), from: phone, id: 61) == .ok)
    #expect(
      try await ask(
        .start(WireStart(folder: "/w", prompt: "Go", teamID: team.id.uuidString)), from: phone,
        id: 62) == .started(sessionID: "s-new"))
    #expect(source.calls == ["team s-1 \(team.id)", "start"])
    #expect(source.started.map(\.team) == [team.id])
    #expect(source.started.map(\.author) == [.person(asksFirst: true)])
    #expect(
      try await ask(.setTeam(sessionID: "s-1", teamID: "docs"), from: phone, id: 63)
        == .refused(RemoteTeams.changed))
  }

  @Test func aTeamsNotesAreReadAndWritten() async throws {
    let phone = try await pairedPhone()
    let (note, member) = (UUID(), UUID())
    source.wireTeam = WireTeam(
      waiting: [
        WireTeamNote(
          id: note.uuidString, kind: .question, sender: "Reviewer", senderID: member.uuidString,
          recipients: "Lead", text: "Which API?", date: Date(timeIntervalSince1970: 1_800_000_000))
      ])
    #expect(
      try await ask(.team(sessionID: "s-1"), from: phone, id: 70) == .team(source.wireTeam))

    let writes: [RequestBody] = [
      .setTeam(sessionID: "s-1", teamID: nil),
      .postNote(sessionID: "s-1", member: member.uuidString, text: "Use v2"),
      .postNote(sessionID: "s-1", member: nil, text: "Stop"),
      .answerNote(sessionID: "s-1", noteID: note.uuidString, text: "The new one"),
      .dismissNote(sessionID: "s-1", noteID: note.uuidString),
    ]
    link.set(phone.id, sendsWork: false)
    for (index, write) in writes.enumerated() {
      #expect(
        try await ask(write, from: phone, id: 71 + UInt32(index)) == .refused(RemoteLink.workOff))
    }
    #expect(source.calls.isEmpty)
    // Reading takes no switch.
    #expect(
      try await ask(.team(sessionID: "s-1"), from: phone, id: 80) == .team(source.wireTeam))

    link.set(phone.id, sendsWork: true)
    for (index, write) in writes.enumerated() {
      #expect(try await ask(write, from: phone, id: 81 + UInt32(index)) == .ok)
    }
    #expect(
      source.calls == [
        "team s-1 solo", "note s-1 \(member) Use v2", "note s-1 everyone Stop",
        "answer s-1 \(note) The new one", "dismiss s-1 \(note)",
      ])
    #expect(
      try await ask(.dismissNote(sessionID: "s-1", noteID: "?"), from: phone, id: 90)
        == .refused(RemoteTeams.changed))
  }

  /// A teammate's question names its note, in the Inbox and in the notification, so that the
  /// answer goes to the teammate rather than to its lead.
  @Test func aTeammatesQuestionNamesItsNote() {
    let note = UUID()
    let mark = TeamMark(name: "Docs", workers: 2, waiting: 1, revision: 7)
    var row = SessionRow(id: "s-1", agent: .claude, folder: "/w", state: .idle, place: .window)
    row.team = mark
    let item = AttentionItem(
      session: row, kind: .askedInText, text: "Reviewer asks: Which API?", noteID: note)
    let wire = RemoteMapping.attention(item)
    #expect(wire.noteID == note.uuidString)
    #expect(
      wire.session.team == WireTeamMark(name: "Docs", workers: 2, waiting: 1, revision: 7))
    let alert = RemoteMapping.alert(
      for: .item(item), device: AwayNotifierTests.device(), inboxCount: 1)
    #expect(alert.noteID == note.uuidString)
    #expect(alert.actions == [.reply])
  }
}

// MARK: - Stand-ins

@MainActor final class RelayStandIn: RelayTransport {
  var onFrame: ((Frame) -> Void)?
  var onStatus: ((RelayStatus) -> Void)?
  private(set) var sent: [Frame] = []
  private(set) var started = false

  func start() { started = true }
  func stop() { started = false }
  var accepts = true
  @discardableResult func send(_ frame: Frame) -> Bool {
    guard accepts else { return false }
    sent.append(frame)
    return true
  }
  func clear() { sent = [] }
  func deliver(_ frame: Frame) { onFrame?(frame) }

  func controls() -> [Control] {
    sent.filter { $0.kind == .control }.compactMap {
      try? JSONDecoder().decode(Control.self, from: $0.body)
    }
  }

  func data(to device: RemoteID) -> [Data] {
    sent.filter { $0.kind == .data && $0.peer == device }.map(\.body)
  }
}

/// A phone, as Drakar for iPhone will be: its key, its pairing, its end of the channel.
@MainActor final class PhoneStandIn {
  let id: RemoteID
  let key: StaticPrivateKey
  let code: PairingCode
  private var channel: Channel
  private var handshake = Handshake(role: .device, hello: Hello(appVersion: "test"))
  private var read = 0

  init(code: PairingCode, id: RemoteID = .random(), key: StaticPrivateKey = StaticPrivateKey()) {
    self.code = code
    self.id = id
    self.key = key
    channel = try! Channel.device(
      key, deviceID: id, macID: code.macID, macPublicKey: code.macPublicKey)
  }

  var isOpen: Bool { handshake.isOpen }

  func pairRequest() throws -> Data {
    try PairingSeal.seal(
      PairRequest(deviceID: id, devicePublicKey: key.publicKey, name: "Test Phone"),
      with: code.pairKey, mac: code.macID, device: id)
  }

  func accepted(_ sealed: Data) throws -> PairAccepted {
    try PairingSeal.open(
      PairAccepted.self, from: sealed, with: code.pairKey, mac: code.macID, device: id)
  }

  /// What the phone answers to a frame of the Mac's, sealed.
  func receive(_ sealed: Data) throws -> [Data] {
    let message = try channel.open(sealed)
    let (replies, _) = try handshake.accept(message)
    return try replies.map { try channel.seal($0) }
  }

  func send(_ message: Message) throws -> Data { try channel.seal(message) }

  /// The Mac's messages since the last read, opened in order.
  func messages(in relay: RelayStandIn) throws -> [Message] {
    let all = relay.data(to: id)
    defer { read = all.count }
    return try all.dropFirst(read).map { try channel.open($0) }
  }

  func response(_ id: UInt32, in relay: RelayStandIn) async throws -> ResponseResult {
    for _ in 0..<100 {
      for case .response(let response) in try messages(in: relay) where response.id == id {
        return response.result
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw CancellationError()
  }

  func event(in relay: RelayStandIn, matching: (Event) -> Bool) async throws -> Event {
    for _ in 0..<150 {
      for case .event(let event) in try messages(in: relay) where matching(event) { return event }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw CancellationError()
  }
}

/// A `SessionSource` in memory, for the link's reads and writes.
final class StubSource: SessionSource, RemoteTeamSource, @unchecked Sendable {
  var rows: [SessionRow] = []
  var transcripts: [String: Transcript] = [:]
  var pending: [String: [PendingItem]] = [:]
  /// What the next write throws, as the window's call would refuse.
  var refusal: SessionError?
  var sendOutcome = SendOutcome.sent
  private(set) var calls: [String] = []
  private(set) var decisions: [PermissionDecision] = []
  private(set) var formAnswers: [ElicitationAnswer] = []
  private(set) var started: [StartRequest] = []
  private(set) var sentAskingFirst: [Bool] = []
  private(set) var sentAnswering: [String?] = []
  /// How long a send takes: a session being resumed, or a slow Mac.
  var sendDelay: Duration?

  private func record(_ call: String) throws {
    if let refusal { throw refusal }
    calls.append(call)
  }
  private var followers: [String: [AsyncThrowingStream<Transcript, Error>.Continuation]] = [:]

  func push(_ id: String, _ transcript: Transcript) {
    transcripts[id] = transcript
    for follower in followers[id] ?? [] { follower.yield(transcript) }
  }

  func sessions(includeEnded: Bool, endedLimit: Int) async -> [SessionRow] { rows }
  func detail(of id: String) async -> SessionDetail? {
    let row =
      rows.first { $0.id == id }
      ?? SessionRow(id: id, agent: .claude, folder: "/w", state: .waiting, place: .window)
    return SessionDetail(row: row, pending: pending[id] ?? [])
  }
  var items: [AttentionItem] = []
  func attention(includeBackground: Bool) async -> [AttentionItem] { items }
  func transcript(of id: String) async throws -> Transcript {
    guard let transcript = transcripts[id] else { throw SessionError("none") }
    return transcript
  }
  func projects() async -> [DrakarMCP.ProjectRow] { [] }
  func runner() async -> RunnerStatus? { nil }
  func workRefusal() async -> String? { nil }
  func permissionsAllowed() async -> Bool { false }
  func start(_ request: StartRequest) async throws -> String {
    try record("start")
    started.append(request)
    return "s-new"
  }
  func send(to id: String, text: String, from author: PromptAuthor, answering askID: String?)
    async throws -> SendOutcome
  {
    if let sendDelay { try await Task.sleep(for: sendDelay) }
    try record("send \(id) \(text)")
    sentAnswering.append(askID)
    sentAskingFirst.append(author.asksFirst)
    return sendOutcome
  }
  func interrupt(_ id: String) async throws { try record("interrupt \(id)") }
  func stop(_ id: String) async throws { try record("stop \(id)") }
  func end(_ id: String, closingTab: Bool) async throws { try record("end \(id) \(closingTab)") }
  func reloadConnectors(_ id: String, message: String?) async throws -> ReloadOutcome {
    try record("reload \(id)")
    return .reloaded
  }
  func answer(_ id: String, requestID: RequestID, with decision: PermissionDecision) async throws {
    try record("answer \(id) \(requestID.raw)")
    decisions.append(decision)
  }
  func answer(_ id: String, requestID: RequestID, with answer: ElicitationAnswer) async throws {
    try record("form \(id) \(requestID.raw)")
    formAnswers.append(answer)
  }
  func takeIntoWindow(_ id: String) async throws { try record("take \(id)") }
  func changes() -> AsyncStream<SourceChange> { AsyncStream { _ in } }
  func follow(_ id: String) -> AsyncThrowingStream<Transcript, Error> {
    AsyncThrowingStream { continuation in
      if let transcript = transcripts[id] { continuation.yield(transcript) }
      followers[id, default: []].append(continuation)
    }
  }

  var teams: [AgentTeam] = []
  var defaultTeam: UUID?
  var wireTeam = WireTeam()
  @MainActor func teamChoices() -> (teams: [AgentTeam], defaultID: UUID?) { (teams, defaultTeam) }
  @MainActor func team(of id: String) throws -> WireTeam { wireTeam }
  @MainActor func setTeam(_ team: UUID?, of id: String) throws {
    try record("team \(id) \(team?.uuidString ?? "solo")")
  }
  @MainActor func postNote(_ text: String, to member: UUID?, in id: String) throws {
    try record("note \(id) \(member?.uuidString ?? "everyone") \(text)")
  }
  @MainActor func answerNote(_ note: UUID, with text: String, in id: String) throws {
    try record("answer \(id) \(note) \(text)")
  }
  @MainActor func dismissNote(_ note: UUID, in id: String) throws {
    try record("dismiss \(id) \(note)")
  }
}

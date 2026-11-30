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

/// A `SessionSource` in memory, for the link's reads.
final class StubSource: SessionSource, @unchecked Sendable {
  var rows: [SessionRow] = []
  var transcripts: [String: Transcript] = [:]
  private var followers: [String: [AsyncThrowingStream<Transcript, Error>.Continuation]] = [:]

  func push(_ id: String, _ transcript: Transcript) {
    transcripts[id] = transcript
    for follower in followers[id] ?? [] { follower.yield(transcript) }
  }

  func sessions(includeEnded: Bool, endedLimit: Int) async -> [SessionRow] { rows }
  func detail(of id: String) async -> SessionDetail? { nil }
  func attention(includeBackground: Bool) async -> [AttentionItem] { [] }
  func transcript(of id: String) async throws -> Transcript {
    guard let transcript = transcripts[id] else { throw SessionError("none") }
    return transcript
  }
  func projects() async -> [DrakarMCP.ProjectRow] { [] }
  func runner() async -> RunnerStatus? { nil }
  func workRefusal() async -> String? { nil }
  func permissionsAllowed() async -> Bool { false }
  func start(_ request: StartRequest) async throws -> String { "" }
  func send(to id: String, text: String) async throws -> SendOutcome { .sent }
  func interrupt(_ id: String) async throws {}
  func stop(_ id: String) async throws {}
  func end(_ id: String, closingTab: Bool) async throws {}
  func answer(_ id: String, requestID: RequestID, with decision: PermissionDecision) async throws {}
  func answer(_ id: String, requestID: RequestID, with answer: ElicitationAnswer) async throws {}
  func takeIntoWindow(_ id: String) async throws {}
  func changes() -> AsyncStream<SourceChange> { AsyncStream { _ in } }
  func follow(_ id: String) -> AsyncThrowingStream<Transcript, Error> {
    AsyncThrowingStream { continuation in
      if let transcript = transcripts[id] { continuation.yield(transcript) }
      followers[id, default: []].append(continuation)
    }
  }
}

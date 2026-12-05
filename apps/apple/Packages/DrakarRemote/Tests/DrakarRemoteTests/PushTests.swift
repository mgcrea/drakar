import CryptoKit
import Foundation
import Testing

@testable import DrakarRemote

/// A notification opens on its one phone only, never as a channel frame nor the reverse, and
/// always fits APNs (spec §7; phase 3 plan, Task 1).
@Suite("Notifications")
struct PushTests {
  let macKey = StaticPrivateKey()
  let deviceKey = StaticPrivateKey()
  let macID = RemoteID.random()
  let deviceID = RemoteID.random()

  private func alert(body: String = "Bash: rm -rf .build", question: String? = nil) -> PushAlert {
    PushAlert(
      kind: question == nil ? .permission : .question, sessionID: "3f2a9c1e-session",
      requestID: "req-1", question: question, project: "drakar", title: "Fix the build",
      body: body, actions: question == nil ? [.allow, .deny] : [.reply], inboxCount: 3,
      sent: Date(timeIntervalSince1970: 1_800_000_000))
  }

  private func seal(_ alert: PushAlert) throws -> Data {
    try PushSeal.seal(
      alert, from: macKey, to: deviceKey.publicKey, macID: macID, deviceID: deviceID)
  }

  private func open(
    _ sealed: Data, deviceKey: StaticPrivateKey? = nil, macPublicKey: StaticPublicKey? = nil,
    macID: RemoteID? = nil, deviceID: RemoteID? = nil
  ) throws -> PushAlert {
    try PushSeal.open(
      sealed, at: deviceKey ?? self.deviceKey, from: macPublicKey ?? macKey.publicKey,
      macID: macID ?? self.macID, deviceID: deviceID ?? self.deviceID)
  }

  @Test("An alert opens on its phone as it was sealed")
  func roundTrip() throws {
    let alert = alert()
    #expect(try open(seal(alert)) == alert)
    #expect(alert.category == .permission)
  }

  @Test("Another phone, another Mac, another id or a flipped byte does not open")
  func refused() throws {
    let sealed = try seal(alert())
    #expect(throws: ChannelError.tampered) { try open(sealed, deviceKey: StaticPrivateKey()) }
    #expect(throws: ChannelError.tampered) {
      try open(sealed, macPublicKey: StaticPrivateKey().publicKey)
    }
    #expect(throws: ChannelError.tampered) { try open(sealed, macID: .random()) }
    #expect(throws: ChannelError.tampered) { try open(sealed, deviceID: .random()) }
    var flipped = sealed
    flipped[flipped.count - 5] ^= 0x01
    #expect(throws: ChannelError.tampered) { try open(flipped) }
    #expect(throws: ChannelError.tampered) { try open(Data()) }
  }

  @Test("A channel frame does not open as an alert, nor an alert on a channel")
  func labelsApart() throws {
    var mac = try Channel.mac(
      macKey, macID: macID, device: deviceID, devicePublicKey: deviceKey.publicKey)
    let frame = try mac.seal(.hello(Hello(appVersion: "1")))
    #expect(throws: ChannelError.tampered) { try open(frame) }

    var device = try Channel.device(
      deviceKey, deviceID: deviceID, macID: macID, macPublicKey: macKey.publicKey)
    #expect(throws: ChannelError.tampered) { try device.open(seal(alert())) }
  }

  @Test("The body is cut to 200 characters with an ellipsis, a short one kept whole")
  func bodyLimit() {
    #expect(alert(body: "short").body == "short")
    let long = alert(body: String(repeating: "a", count: 4_000)).body
    #expect(long.count == PushAlert.bodyLimit)
    #expect(long.hasSuffix("…"))
  }

  @Test("The worst case still fits APNs: a long question loses its Reply, then shortens")
  func fits() throws {
    // Every character escaped by JSON, six bytes each, in every field that can grow.
    let escaped = String(repeating: "\u{1}", count: 1_000)
    var big = alert(body: escaped, question: String(repeating: "\u{2}", count: 2_000))
    big.title = escaped
    big.project = escaped
    let sealed = try seal(big)
    #expect(sealed.count <= PushSeal.maximumSize)
    let opened = try open(sealed)
    #expect(opened.question == nil)
    #expect(!opened.actions.contains(.reply))
    #expect(opened.category == .other)

    // A question that fits keeps its Reply and its exact text.
    let question = String(repeating: "Which one? ", count: 40)
    let kept = try open(seal(alert(question: question)))
    #expect(kept.question == question)
    #expect(kept.category == .reply)

    // What the relay sends APNs: the sealed alert as base64url, inside the placeholder.
    let payload = try JSONSerialization.data(withJSONObject: [
      "aps": [
        "alert": ["title": "Drakar", "body": "A session needs you."], "sound": "default",
        "mutable-content": 1,
      ],
      "d": sealed.base64URL,
    ])
    #expect(payload.count <= 4_096)
  }

  @Test("Fresh for an hour, doubted from too far ahead, never in another version")
  func current() {
    let sent = Date(timeIntervalSince1970: 1_800_000_000)
    let alert = alert()
    #expect(alert.isCurrent(at: sent.addingTimeInterval(59 * 60)))
    #expect(!alert.isCurrent(at: sent.addingTimeInterval(61 * 60)))
    #expect(alert.isCurrent(at: sent.addingTimeInterval(-4 * 60)))
    #expect(!alert.isCurrent(at: sent.addingTimeInterval(-6 * 60)))
    var newer = alert
    newer.version = 2
    #expect(!newer.isCurrent(at: sent))
  }

  @Test("An unknown kind, action or version decodes rather than failing")
  func unknowns() throws {
    let json = Data(
      """
      {"version": 2, "kind": "celebration", "sessionID": "s", "project": "p", "title": "t",
       "body": "b", "actions": ["allow", "snooze", "deny"], "inboxCount": 1,
       "sent": 1800000000, "future": true}
      """.utf8)
    let alert = try JSONDecoder.wire.decode(PushAlert.self, from: json)
    #expect(alert.kind == .unknown)
    #expect(alert.version == 2)
    #expect(alert.actions == [.allow, .deny])
  }

  @Test("The collapse id is stable per session, differs per session and per Mac")
  func collapse() {
    let one = CollapseID.make(sessionID: "a", macKey: macKey)
    #expect(one == CollapseID.make(sessionID: "a", macKey: macKey))
    #expect(one.count == 32)
    #expect(one != CollapseID.make(sessionID: "b", macKey: macKey))
    #expect(one != CollapseID.make(sessionID: "a", macKey: StaticPrivateKey()))
    #expect(Data(base64URL: one) != nil)
  }

  @Test("The push control and the notify request round-trip as the relay writes them")
  func wire() throws {
    let push = Control.push(peer: deviceID, status: .noToken)
    #expect(try JSONDecoder().decode(Control.self, from: JSONEncoder().encode(push)) == push)
    let fromRelay = Data(#"{"type":"push","peer":"\#(deviceID)","status":"sent"}"#.utf8)
    #expect(
      try JSONDecoder().decode(Control.self, from: fromRelay)
        == .push(peer: deviceID, status: .sent))
    let odd = Data(#"{"type":"push","peer":"\#(deviceID)","status":"queued"}"#.utf8)
    #expect(
      try JSONDecoder().decode(Control.self, from: odd)
        == .push(peer: deviceID, status: .unknown("queued")))

    let sealed = try seal(alert())
    let request = PushRequest(collapse: "c", sealed: sealed)
    let decoded = try JSONDecoder().decode(
      PushRequest.self, from: JSONEncoder().encode(request))
    #expect(decoded == request)
    #expect(Data(base64URL: decoded.sealed) == sealed)
  }

  @Test("A pairing opens its own alerts")
  func pairing() throws {
    let pairing = PhonePairing(
      relayHost: "relay.example", macID: macID, macPublicKey: macKey.publicKey.rawRepresentation,
      macName: "Studio", deviceID: deviceID, deviceToken: "t",
      deviceKey: deviceKey.rawRepresentation)
    #expect(try pairing.open(seal(alert())) == alert())
  }
}

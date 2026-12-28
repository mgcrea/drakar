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

  @Test("A body is cut to its kind's limit with an ellipsis, a short one kept whole")
  func bodyLimit() {
    #expect(alert(body: "short").body == "short")
    let text = String(repeating: "a", count: 4_000)
    let question = alert(body: text, question: "Which one?").body
    #expect(question.count == PushAlert.bodyLimit)
    #expect(question.hasSuffix("…"))
    #expect(alert(body: text).body.count == PushAlert.permissionBodyLimit)
  }

  @Test("A command cut short, by the limit or to fit APNs, loses its Allow and Deny")
  func aCutCommandIsNotAllowedFromTheLockScreen() throws {
    let whole = alert(body: String(repeating: "a", count: PushAlert.permissionBodyLimit))
    #expect(try open(seal(whole)).category == .permission)

    let long = alert(body: String(repeating: "a", count: PushAlert.permissionBodyLimit + 1))
    #expect(long.actions.isEmpty)
    #expect(long.category == .other)

    // From a Mac that cut it at 200 characters and left the buttons.
    var old = alert(body: String(repeating: "a", count: 199) + "…")
    old.actions = [.allow, .deny]
    #expect(try open(seal(old)).category == .other)

    // Within the limit in characters, over it once JSON escapes each: shortened in sealing.
    let escaped = alert(body: String(repeating: "\u{1}", count: 900))
    #expect(escaped.category == .permission)
    let opened = try open(seal(escaped))
    #expect(opened.body.hasSuffix("…"))
    #expect(opened.category == .other)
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
    let again = Control.push(peer: deviceID, status: .refused, id: "a-1", retry: true)
    #expect(try JSONDecoder().decode(Control.self, from: JSONEncoder().encode(again)) == again)
    let odd = Data(#"{"type":"push","peer":"\#(deviceID)","status":"queued"}"#.utf8)
    #expect(
      try JSONDecoder().decode(Control.self, from: odd)
        == .push(peer: deviceID, status: .unknown("queued")))

    let sealed = try seal(alert())
    let request = PushRequest(collapse: "c", id: "a-1", sealed: sealed)
    let decoded = try JSONDecoder().decode(
      PushRequest.self, from: JSONEncoder().encode(request))
    #expect(decoded == request)
    #expect(Data(base64URL: decoded.sealed) == sealed)
  }

  @Test("The token goes as lowercase hex; the environment is read from the provision")
  func registration() {
    #expect(PushRegistration.hex(Data([0x00, 0xAB, 0x7F, 0xFF])) == "00ab7fff")
    func provision(_ environment: String?) -> Data {
      let entitlements =
        environment.map {
          "<key>aps-environment</key><string>\($0)</string>"
        } ?? ""
      // Binary on either side, as the CMS envelope is.
      return Data([0x30, 0x82, 0xFF, 0x00])
        + Data(
          """
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyLists-1.0.dtd">
          <plist version="1.0"><dict><key>Entitlements</key><dict>\(entitlements)</dict></dict></plist>
          """.utf8) + Data([0xA0, 0x00, 0xFE])
    }
    #expect(PushRegistration.environment(provision: nil) == "production")
    #expect(PushRegistration.environment(provision: provision("development")) == "development")
    #expect(PushRegistration.environment(provision: provision("production")) == "production")
    #expect(PushRegistration.environment(provision: provision(nil)) == "development")
    #expect(PushRegistration.environment(provision: Data([0x01, 0x02])) == "development")
  }

  @Test("The extension shows a current alert whole, and the placeholder for anything else")
  func content() throws {
    let pairing = PhonePairing(
      relayHost: "relay.example", macID: macID, macPublicKey: macKey.publicKey.rawRepresentation,
      macName: "Studio", deviceID: deviceID, deviceToken: "t",
      deviceKey: deviceKey.rawRepresentation)
    let sent = Date(timeIntervalSince1970: 1_800_000_000)
    let payload: [AnyHashable: Any] = [
      "aps": ["alert": ["title": "Drakar"]], "d": try seal(alert()).base64URL,
    ]
    let shown = try #require(
      PushContent.make(payload: payload, pairing: pairing, now: sent.addingTimeInterval(60)))
    #expect(shown.title == "drakar · Fix the build")
    #expect(shown.body == "Bash: rm -rf .build")
    #expect(shown.category == .permission)
    #expect(shown.thread == "3f2a9c1e-session")
    #expect(shown.badge == 3)
    #expect(
      shown.userInfo == ["session": "3f2a9c1e-session", "kind": "permission", "request": "req-1"])

    var asked = alert(question: "Which one?")
    asked.title = ""
    let reply = PushContent(asked)
    #expect(reply.title == "drakar")
    #expect(reply.userInfo["question"] == "Which one?")

    #expect(PushContent.make(payload: payload, pairing: nil, now: sent) == nil)
    #expect(PushContent.make(payload: ["aps": [:]], pairing: pairing, now: sent) == nil)
    #expect(PushContent.make(payload: ["d": "!!"], pairing: pairing, now: sent) == nil)
    #expect(
      PushContent.make(payload: payload, pairing: pairing, now: sent.addingTimeInterval(7200))
        == nil)
    let other = PhonePairing(
      relayHost: "relay.example", macID: macID, macPublicKey: macKey.publicKey.rawRepresentation,
      macName: "Studio", deviceID: .random(), deviceToken: "t",
      deviceKey: StaticPrivateKey().rawRepresentation)
    #expect(PushContent.make(payload: payload, pairing: other, now: sent) == nil)
  }

  @Test("A pairing opens its own alerts")
  func pairing() throws {
    let pairing = PhonePairing(
      relayHost: "relay.example", macID: macID, macPublicKey: macKey.publicKey.rawRepresentation,
      macName: "Studio", deviceID: deviceID, deviceToken: "t",
      deviceKey: deviceKey.rawRepresentation)
    #expect(try pairing.open(seal(alert())) == alert())
  }

  @Test("Allow and Deny answer the prompt as it stands; Reply answers the question or sends")
  func answers() {
    let permission: [AnyHashable: Any] = ["session": "s1", "request": "r1", "kind": "permission"]
    #expect(
      PushAnswer.request(action: "allow", userInfo: permission)
        == .answerPermission(
          sessionID: "s1", requestID: "r1", verdict: .allow, always: [], message: nil,
          interrupt: false))
    #expect(
      PushAnswer.request(action: "deny", userInfo: permission)
        == .answerPermission(
          sessionID: "s1", requestID: "r1", verdict: .deny, always: [], message: nil,
          interrupt: false))
    let question: [AnyHashable: Any] = [
      "session": "s1", "request": "r2", "question": "Which one?", "kind": "question",
    ]
    #expect(
      PushAnswer.request(action: "reply", userInfo: question, text: " The second \n")
        == .answerQuestion(sessionID: "s1", requestID: "r2", answers: ["Which one?": "The second"]))
    let ask: [AnyHashable: Any] = ["session": "s1", "kind": "turnEnd"]
    #expect(
      PushAnswer.request(action: "reply", userInfo: ask, text: "Go on")
        == .send(sessionID: "s1", text: "Go on"))
    #expect(
      PushAnswer.request(
        action: "reply", userInfo: ["session": "s1", "kind": "ask", "ask": "m1"], text: "Yes")
        == .send(sessionID: "s1", text: "Yes", askID: "m1"))
    #expect(PushAnswer.request(action: "reply", userInfo: ask, text: "  ") == nil)
    #expect(PushAnswer.request(action: "allow", userInfo: ask) == nil)
    #expect(PushAnswer.request(action: "allow", userInfo: [:]) == nil)
    #expect(PushAnswer.request(action: "open", userInfo: permission) == nil)
  }

  @Test("A delivered notification goes once its item leaves the Inbox; a turn's end stays")
  func gone() {
    let session = WireSession(
      id: "s1", agent: .claude, folder: "/p", state: .waiting, place: .window)
    let attention = [
      WireAttention(session: session, kind: .permission, requestID: "r1", answerable: true),
      WireAttention(session: session, kind: .askedInText, answerable: true),
    ]
    let delivered: [(id: String, userInfo: [AnyHashable: Any])] = [
      ("waits", ["session": "s1", "request": "r1", "kind": "permission"]),
      ("answered", ["session": "s1", "request": "r0", "kind": "permission"]),
      ("asks", ["session": "s1", "kind": "ask"]),
      ("offered", ["session": "s1", "kind": "offer"]),
      ("ended", ["session": "s2", "kind": "turnEnd"]),
      ("other session", ["session": "s2", "request": "r1", "kind": "permission"]),
      ("placeholder", [:]),
      ("notice", ["session": "s1"]),
    ]
    #expect(
      PushAnswer.gone(delivered: delivered, attention: attention)
        == ["answered", "offered", "other session"])

    // The session asks something else now: the alert of what it asked before goes.
    let asking = [
      WireAttention(session: session, kind: .askedInText, askID: "m2", answerable: true)
    ]
    let asks: [(id: String, userInfo: [AnyHashable: Any])] = [
      ("before", ["session": "s1", "kind": "ask", "ask": "m1"]),
      ("now", ["session": "s1", "kind": "ask", "ask": "m2"]),
      ("unnamed", ["session": "s1", "kind": "ask"]),
      ("turn", ["session": "s1", "kind": "turnEnd", "ask": "m1"]),
    ]
    #expect(PushAnswer.gone(delivered: asks, attention: asking) == ["before"])

    // A background session's alerts carry no request: each matches its own kind, so an ask
    // left on the session does not keep an answered prompt's alert.
    let background = WireSession(
      id: "bg", agent: .claude, folder: "/p", state: .waiting, place: .background)
    let left = [WireAttention(session: background, kind: .askedInText, answerable: false)]
    let backgroundAlerts: [(id: String, userInfo: [AnyHashable: Any])] = [
      ("prompt", ["session": "bg", "kind": "permission"]),
      ("form", ["session": "bg", "kind": "form"]),
      ("ask", ["session": "bg", "kind": "ask"]),
    ]
    #expect(PushAnswer.gone(delivered: backgroundAlerts, attention: left) == ["prompt", "form"])
  }
}

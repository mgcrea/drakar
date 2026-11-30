import Foundation
import Testing

@testable import DrakarRemote

@Suite("Wire")
struct WireTests {
  private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
    try JSONDecoder.wire.decode(T.self, from: JSONEncoder.wire.encode(value))
  }

  static let session = WireSession(
    id: "s-1", title: "Fix the build", agent: .claude, folder: "/w/app", state: .waiting,
    waitingFor: "permission", lastActivity: Date(timeIntervalSince1970: 1_800_000_000),
    place: .window, costUSD: 1.5, lastLine: "Running the tests.")

  @Test("Every message survives encoding")
  func everyMessage() throws {
    let item = Item(
      id: "e1", kind: .tool,
      tool: Tool(
        kind: .fileChange, name: "Edit", target: "a.swift", status: .done,
        diff: [DiffLine(kind: .added, text: "let x = 1")], moreLines: 3))
    let messages: [Message] = [
      .hello(Hello(appVersion: "1.7.0", macName: "Studio", agentColors: ["claude": "#D97757"])),
      .request(Request(id: 1, body: .sessions(includeEnded: true))),
      .request(Request(id: 2, body: .attention)),
      .request(Request(id: 3, body: .projects)),
      .request(Request(id: 4, body: .follow(sessionID: "s-1", last: 60))),
      .request(Request(id: 5, body: .earlier(sessionID: "s-1", before: "e9", count: 60))),
      .request(Request(id: 6, body: .unfollow(sessionID: "s-1"))),
      .request(Request(id: 7, body: .unpair)),
      .response(Response(id: 1, result: .sessions([Self.session]))),
      .response(
        Response(
          id: 2,
          result: .attention([
            WireAttention(
              session: Self.session, kind: .permission, text: "Bash: make", requestID: "r1",
              answerable: true)
          ]))),
      .response(
        Response(
          id: 3,
          result: .projects(
            [WireProject(folder: "/w/app", isOpen: true)],
            runner: WireRunner(name: "eva", isConnected: false)))),
      .response(
        Response(id: 4, result: .page(Page(items: [item], hasEarlier: true, isRunning: true)))),
      .response(Response(id: 5, result: .ok)),
      .response(Response(id: 6, result: .refused("Open it in Drakar first."))),
      .event(.sessionsChanged([Self.session])),
      .event(.attentionChanged([])),
      .event(.items(sessionID: "s-1", upserted: [item], removed: ["e0"], isRunning: false)),
      .event(.licence(refusal: "Your trial has ended.")),
      .event(.licence(refusal: nil)),
      .goodbye(reason: "Revoked on the Mac."),
    ]
    for message in messages {
      #expect(try roundTrip(message) == message)
    }
  }

  @Test("What a later version says decodes as unknown, never as a failure")
  func lenient() throws {
    let json = #"""
      {"type":"request","request":{"id":9,"body":{"type":"teleport"}}}
      """#
    let message = try JSONDecoder.wire.decode(Message.self, from: Data(json.utf8))
    #expect(message == .request(Request(id: 9, body: .unknown("teleport"))))

    var session = try JSONEncoder.wire.encode(Self.session)
    session = Data(
      String(decoding: session, as: UTF8.self)
        .replacingOccurrences(of: #""agent":"claude""#, with: #""agent":"cursor""#)
        .replacingOccurrences(of: #""state":"waiting""#, with: #""state":"dreaming""#).utf8)
    let decoded = try JSONDecoder.wire.decode(WireSession.self, from: session)
    #expect(decoded.agent == .unknown)
    #expect(decoded.state == .unknown)
  }

  @Test("A frame survives its encoding; one over 1 MiB, or malformed, is refused")
  func frames() throws {
    let device = RemoteID.random()
    let frame = Frame(kind: .data, peer: device, body: Data([1, 2, 3]))
    #expect(try Frame(decoding: frame.encoded()) == frame)
    #expect(
      try Frame(decoding: Frame(kind: .control, peer: .mac, body: Data()).encoded()).peer == .mac)

    let big = Frame(kind: .data, peer: device, body: Data(count: Frame.maximumSize))
    #expect(throws: FrameError.tooLarge) { try big.encoded() }
    #expect(throws: FrameError.malformed) { try Frame(decoding: Data([1, 1, 0])) }
    #expect(throws: FrameError.unknownVersion(9)) {
      try Frame(decoding: Data([9, 1]) + Data(count: 16))
    }
    #expect(RemoteID.random() != .mac)
  }

  @Test("The relay's words survive, dates in milliseconds")
  func controls() throws {
    let expires = Date(timeIntervalSince1970: 1_800_000_000.5)
    let controls: [Control] = [
      .expect(claimHash: "abc", expires: expires),
      .revoke(device: .random()),
      .register(apnsToken: "00ff", environment: "development"),
      .offline(peer: .mac, since: expires),
      .offline(peer: .random(), since: nil),
      .limited(reason: "rate"),
      .claimed(device: .random()),
      .online(peer: .mac),
      .confirm(device: .random()),
      .withdraw,
    ]
    for control in controls {
      #expect(try roundTrip(control) == control)
    }
    let json = String(decoding: try JSONEncoder.wire.encode(controls[0]), as: UTF8.self)
    #expect(json.contains(#""expires":1800000000500"#))
    #expect(
      try JSONDecoder.wire.decode(Control.self, from: Data(#"{"type":"later"}"#.utf8))
        == .unknown("later"))
  }

  @Test("A page keeps the newest items, under its byte budget, never empty")
  func pages() throws {
    let items = (0..<100).map { Item(id: "e\($0)", kind: .text, text: "line \($0)") }
    var page = Page.ending(count: 60, of: items)
    #expect(page.items.map(\.id).first == "e40")
    #expect(page.items.map(\.id).last == "e99")
    #expect(page.hasEarlier)

    page = Page.ending(before: "e40", count: 60, of: items)
    #expect(page.items.first?.id == "e0")
    #expect(page.items.last?.id == "e39")
    #expect(!page.hasEarlier)

    // A transcript of 5 MB: the page is cut under the budget, newest kept.
    let heavy = (0..<50).map {
      Item(id: "h\($0)", kind: .text, text: String(repeating: "x", count: 100_000))
    }
    page = Page.ending(count: 60, of: heavy)
    #expect(try JSONEncoder.wire.encode(page).count <= Page.byteBudget + 4096)
    #expect(page.items.last?.id == "h49")
    #expect(page.hasEarlier)

    // One item heavier than the budget is still sent alone.
    let huge = [Item(id: "big", kind: .text, text: String(repeating: "y", count: 700_000))]
    #expect(Page.ending(count: 60, of: huge).items.count == 1)
  }
}

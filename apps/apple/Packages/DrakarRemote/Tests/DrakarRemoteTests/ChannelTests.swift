import CryptoKit
import Foundation
import Testing

@testable import DrakarRemote

/// The channel and pairing hold against a relay that would read, forge, replay or swap
/// (spec §2, §4.1; plan review focus 1).
@Suite("Channel and pairing")
struct ChannelTests {
  let macKey = StaticPrivateKey()
  let deviceKey = StaticPrivateKey()
  let macID = RemoteID.random()
  let deviceID = RemoteID.random()

  private func pair() throws -> (mac: Channel, device: Channel) {
    (
      try Channel.mac(macKey, macID: macID, device: deviceID, devicePublicKey: deviceKey.publicKey),
      try Channel.device(
        deviceKey, deviceID: deviceID, macID: macID, macPublicKey: macKey.publicKey)
    )
  }

  @Test("Messages cross both ways, many times")
  func roundTrip() throws {
    var (mac, device) = try pair()
    for index in 0..<5 {
      let hello = Message.hello(Hello(appVersion: "1.\(index)", macName: "Studio"))
      #expect(try device.open(mac.seal(hello)) == hello)
      let request = Message.request(Request(id: UInt32(index), body: .attention))
      #expect(try mac.open(device.seal(request)) == request)
    }
  }

  @Test("A flipped byte does not open, and the channel stays dead after")
  func tampered() throws {
    var (mac, device) = try pair()
    var sealed = try mac.seal(.hello(Hello(appVersion: "1")))
    sealed[sealed.count - 3] ^= 0x01
    #expect(throws: ChannelError.tampered) { try device.open(sealed) }
    let next = try mac.seal(.hello(Hello(appVersion: "2")))
    #expect(throws: ChannelError.tampered) { try device.open(next) }
  }

  @Test("A frame replayed, reordered, or carried into a new connection does not open")
  func replayAndReorder() throws {
    var (mac, device) = try pair()
    let first = try mac.seal(.hello(Hello(appVersion: "1")))
    let second = try mac.seal(.event(.licence(refusal: nil)))
    let third = try mac.seal(.event(.licence(refusal: "Trial over")))
    _ = try device.open(first)
    // Reordered: the third before the second.
    var reordered = device
    #expect(throws: ChannelError.tampered) { try reordered.open(third) }
    _ = try device.open(second)
    // Replayed.
    #expect(throws: ChannelError.tampered) { try device.open(second) }
    // A new connection: its channel opens an old connection's first frame once, as its key
    // comes with it, but nothing sealed after it on the old context, and not the same frame
    // twice.
    var reconnected = try Channel.device(
      deviceKey, deviceID: deviceID, macID: macID, macPublicKey: macKey.publicKey)
    _ = try reconnected.open(first)
    #expect(throws: ChannelError.tampered) { try reconnected.open(first) }
    var later = try Channel.device(
      deviceKey, deviceID: deviceID, macID: macID, macPublicKey: macKey.publicKey)
    #expect(throws: ChannelError.tampered) { try later.open(second) }
  }

  @Test("A frame sealed by anyone but the Mac's key does not open as the Mac's")
  func wrongSender() throws {
    let impostor = StaticPrivateKey()
    var forged = try OutboundChannel(
      from: impostor, to: deviceKey.publicKey, mac: macID, device: deviceID,
      direction: .macToDevice)
    var (_, device) = try pair()
    #expect(throws: ChannelError.tampered) {
      try device.inbound.open(forged.seal(Data("hi".utf8)))
    }
  }

  @Test("A frame reflected back the other way does not open")
  func reflected() throws {
    var (mac, _) = try pair()
    let sealed = try mac.seal(.hello(Hello(appVersion: "1")))
    var macAgain = try pair().mac
    #expect(throws: ChannelError.tampered) { try macAgain.open(sealed) }
  }

  @Test("A message this version cannot read opens as unknown, and the channel goes on")
  func unknownMessage() throws {
    var (mac, device) = try pair()
    let future = try mac.outbound.seal(Data(#"{"type":"teleport","to":"Mars"}"#.utf8))
    #expect(try device.open(future) == .unknown("teleport"))
    let hello = Message.hello(Hello(appVersion: "1"))
    #expect(try device.open(mac.seal(hello)) == hello)
  }

  // MARK: - Pairing

  @Test("A pairing code survives its URL, and a damaged one is refused")
  func pairingURL() throws {
    let code = PairingCode(
      relayHost: "relay.drakar.mgcrea.io", macID: macID, macPublicKey: macKey.publicKey)
    #expect(PairingCode(url: code.url) == code)
    #expect(code.url.absoluteString.hasPrefix("drakar://pair?"))
    var damaged = URLComponents(url: code.url, resolvingAgainstBaseURL: false)!
    damaged.queryItems = damaged.queryItems?.map {
      $0.name == "s" ? URLQueryItem(name: "s", value: "short") : $0
    }
    #expect(PairingCode(url: damaged.url!) == nil)
    #expect(PairingCode(url: URL(string: "https://example.com/pair")!) == nil)
    // A relay a URL would refuse, or read as something else, is no pairing code.
    for relay in ["a%20b", "%5Bx", "evil.com%2F..", "user%40host", ""] {
      var bad = URLComponents(url: code.url, resolvingAgainstBaseURL: false)!
      bad.percentEncodedQueryItems = bad.percentEncodedQueryItems?.map {
        $0.name == "relay" ? URLQueryItem(name: "relay", value: relay) : $0
      }
      #expect(PairingCode(url: bad.url!) == nil, "\(relay)")
    }
    #expect(PairingCode.isValidRelayHost("relay.example.com:8443"))
  }

  @Test("The claim token reveals nothing that seals: the relay cannot forge a request")
  func claimTokenIsNotThePairKey() throws {
    let code = PairingCode(relayHost: "r", macID: macID, macPublicKey: macKey.publicKey)
    let request = PairRequest(
      deviceID: deviceID, devicePublicKey: deviceKey.publicKey, name: "Phone")
    let sealed = try PairingSeal.seal(request, with: code.pairKey, mac: macID, device: deviceID)
    #expect(
      try PairingSeal.open(
        PairRequest.self, from: sealed, with: code.pairKey, mac: macID, device: deviceID)
        == request)

    // What the relay holds is the claim token: a key made from it opens nothing, and what it
    // seals with it the Mac refuses.
    let relayKey = SymmetricKey(data: code.claimToken)
    #expect(code.claimToken != code.pairKey.withUnsafeBytes { Data($0) })
    #expect(throws: ChannelError.tampered) {
      try PairingSeal.open(
        PairRequest.self, from: sealed, with: relayKey, mac: macID, device: deviceID)
    }
    let swapped = PairRequest(
      deviceID: deviceID, devicePublicKey: StaticPrivateKey().publicKey, name: "Relay")
    let forged = try PairingSeal.seal(swapped, with: relayKey, mac: macID, device: deviceID)
    #expect(throws: ChannelError.tampered) {
      try PairingSeal.open(
        PairRequest.self, from: forged, with: code.pairKey, mac: macID, device: deviceID)
    }
  }

  @Test("A sealed request is bound to its Mac and its device")
  func pairingBound() throws {
    let code = PairingCode(relayHost: "r", macID: macID, macPublicKey: macKey.publicKey)
    let request = PairRequest(
      deviceID: deviceID, devicePublicKey: deviceKey.publicKey, name: "Phone")
    let sealed = try PairingSeal.seal(request, with: code.pairKey, mac: macID, device: deviceID)
    #expect(throws: ChannelError.tampered) {
      try PairingSeal.open(
        PairRequest.self, from: sealed, with: code.pairKey, mac: macID, device: .random())
    }
  }

  @Test("Another secret derives other keys")
  func secretsDiffer() {
    let a = PairingCode(relayHost: "r", macID: macID, macPublicKey: macKey.publicKey)
    let b = PairingCode(relayHost: "r", macID: macID, macPublicKey: macKey.publicKey)
    #expect(a.claimHash != b.claimHash)
    #expect(a.pairKey != b.pairKey)
  }
}

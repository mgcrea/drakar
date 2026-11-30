import CryptoKit
import Foundation
import Testing

@testable import DrakarRemote

/// A connection recorded by the relay cannot be replayed into a new one (plan review focus 1).
@Suite("Handshake")
struct HandshakeTests {
  let macKey = StaticPrivateKey()
  let deviceKey = StaticPrivateKey()
  let macID = RemoteID.random()
  let deviceID = RemoteID.random()

  private func channels() throws -> (mac: Channel, device: Channel) {
    (
      try Channel.mac(macKey, macID: macID, device: deviceID, devicePublicKey: deviceKey.publicKey),
      try Channel.device(
        deviceKey, deviceID: deviceID, macID: macID, macPublicKey: macKey.publicKey)
    )
  }

  /// One whole connection: the frames the phone sent, as the relay would have recorded them.
  private func recordedConnection() throws -> [Data] {
    var (mac, device) = try channels()
    var macSide = Handshake(role: .mac, hello: Hello(appVersion: "m"))
    var deviceSide = Handshake(role: .device, hello: Hello(appVersion: "d"))
    var fromDevice: [Data] = []
    let macHello = try mac.seal(.hello(macSide.hello))
    let (reply, _) = try deviceSide.accept(try device.open(macHello))
    for message in reply { fromDevice.append(try device.seal(message)) }
    for sealed in fromDevice {
      let (ready, _) = try macSide.accept(try mac.open(sealed))
      for message in ready { _ = try deviceSide.accept(try device.open(mac.seal(message))) }
    }
    #expect(macSide.isOpen && deviceSide.isOpen)
    let request = try device.seal(.request(Request(id: 1, body: .attention)))
    fromDevice.append(request)
    #expect(try macSide.accept(try mac.open(request)).deliver)
    return fromDevice
  }

  @Test("Both sides open, and messages flow after")
  func opens() throws {
    _ = try recordedConnection()
  }

  @Test("A recorded connection replayed to a new one is refused at its hello")
  func replayRefused() throws {
    let recorded = try recordedConnection()
    var (mac, _) = try channels()
    var macSide = Handshake(role: .mac, hello: Hello(appVersion: "m"))
    // The frames open (the relay replays them in order, sealed by the real phone) ...
    let hello = try mac.open(recorded[0])
    // ... but echo the old connection's challenge.
    #expect(throws: Handshake.Failure.stale) { try macSide.accept(hello) }
    #expect(!macSide.isOpen)
  }

  @Test("Nothing before the hello is taken, either way")
  func nothingBeforeHello() throws {
    var macSide = Handshake(role: .mac, hello: Hello(appVersion: "m"))
    #expect(throws: Handshake.Failure.stale) {
      try macSide.accept(.request(Request(id: 1, body: .attention)))
    }
    var deviceSide = Handshake(role: .device, hello: Hello(appVersion: "d"))
    #expect(throws: Handshake.Failure.stale) {
      try deviceSide.accept(.event(.licence(refusal: nil)))
    }
    deviceSide = Handshake(role: .device, hello: Hello(appVersion: "d"))
    _ = try deviceSide.accept(.hello(Hello(appVersion: "m")))
    #expect(throws: Handshake.Failure.stale) {
      try deviceSide.accept(.event(.licence(refusal: nil)))
    }
    #expect(throws: Handshake.Failure.stale) { try deviceSide.accept(.ready(echo: "not mine")) }
  }

  @Test("Another major version is refused with a sentence")
  func incompatible() throws {
    var deviceSide = Handshake(role: .device, hello: Hello(appVersion: "d"))
    #expect(throws: Handshake.Failure.self) {
      try deviceSide.accept(.hello(Hello(major: WireVersion.major + 1, appVersion: "m")))
    }
  }
}

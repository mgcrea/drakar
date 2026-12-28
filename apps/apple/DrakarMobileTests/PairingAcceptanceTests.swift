import CryptoKit
import DrakarRemote
import Foundation
import Synchronization
import Testing

@testable import DrakarMobile

/// A socket that ends as `URLSessionWebSocketTask` does: its `receive` pays no attention to
/// its task being cancelled, and only `end` frees it.
private final class StandInSocket: PairingSocket {
  private struct State {
    var messages: [Data]
    var waiting: CheckedContinuation<URLSessionWebSocketTask.Message, Error>?
    var ended = false
  }
  private let state: Mutex<State>

  init(_ messages: [Data] = []) { state = Mutex(State(messages: messages)) }

  var ended: Bool { state.withLock { $0.ended } }

  func receive() async throws -> URLSessionWebSocketTask.Message {
    try await withCheckedThrowingContinuation { continuation in
      state.withLock { state in
        if state.ended {
          continuation.resume(throwing: URLError(.cancelled))
        } else if state.messages.isEmpty {
          state.waiting = continuation
        } else {
          continuation.resume(returning: .data(state.messages.removeFirst()))
        }
      }
    }
  }

  func end() {
    state.withLock { state in
      state.ended = true
      state.waiting?.resume(throwing: URLError(.cancelled))
      state.waiting = nil
    }
  }
}

@MainActor struct PairingAcceptanceTests {
  private let code = PairingCode(
    relayHost: "relay.example", macID: .random(), macPublicKey: StaticPrivateKey().publicKey)
  private let device = RemoteID.random()

  private func control(_ control: Control) throws -> Data {
    try Frame(kind: .control, peer: .mac, body: JSONEncoder().encode(control)).encoded()
  }

  @Test(.timeLimit(.minutes(1))) func aSilentMacTimesOut() async throws {
    let socket = StandInSocket()
    await #expect(throws: ConnectionError.self) {
      try await RelayMacConnection.acceptance(
        on: socket, code: code, deviceID: device, within: .milliseconds(50))
    }
    #expect(socket.ended)
  }

  @Test(.timeLimit(.minutes(1))) func aMacAwayEndsItAtOnce() async throws {
    let socket = StandInSocket([try control(.offline(peer: .mac, since: nil))])
    let start = ContinuousClock.now
    await #expect(throws: ConnectionError.self) {
      try await RelayMacConnection.acceptance(on: socket, code: code, deviceID: device)
    }
    #expect(ContinuousClock.now - start < .seconds(10))
  }

  @Test(.timeLimit(.minutes(1))) func cancellingEndsTheSocket() async throws {
    let socket = StandInSocket()
    let (code, device) = (code, device)
    let waiting = Task {
      try await RelayMacConnection.acceptance(on: socket, code: code, deviceID: device)
    }
    try await Task.sleep(for: .milliseconds(50))
    waiting.cancel()
    await #expect(throws: (any Error).self) { try await waiting.value }
    #expect(socket.ended)
  }

  /// Past what is not for it: the relay's other words, and what another key sealed.
  @Test(.timeLimit(.minutes(1))) func theMacsAcceptanceIsRead() async throws {
    let accepted = PairAccepted(macName: "Studio")
    func sealed(_ key: SymmetricKey) throws -> Data {
      let body = try PairingSeal.seal(accepted, with: key, mac: code.macID, device: device)
      return try Frame(kind: .data, peer: .mac, body: body).encoded()
    }
    let socket = StandInSocket([
      try control(.online(peer: .mac)), try sealed(SymmetricKey(size: .bits256)),
      try sealed(code.pairKey),
    ])
    #expect(
      try await RelayMacConnection.acceptance(on: socket, code: code, deviceID: device) == accepted)
  }
}

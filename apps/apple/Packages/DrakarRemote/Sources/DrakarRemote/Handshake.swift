import Foundation

/// What makes a connection's frames this connection's (spec §4.1). HPKE in authenticated
/// mode proves who sealed a frame and keeps a context's frames in order, but a context starts
/// with whatever encapsulated key its first frame brings: a relay that recorded a whole
/// connection could replay it, from its first frame, into a new one. So each side's hello
/// carries a fresh challenge, and the other side's first message on its context must echo it:
///
///     Mac → phone   hello(challenge: m)
///     phone → Mac   hello(challenge: p, echo: m)     the phone's context is fresh
///     Mac → phone   ready(echo: p)                   the Mac's context is fresh
///
/// The phone says nothing until the Mac's hello; the Mac takes no request before the phone's
/// hello, and the phone takes nothing but `ready` after the Mac's hello. A recorded
/// connection replayed carries an old echo, and is refused.
public struct Handshake: Sendable {
  public enum Role: Sendable { case mac, device }

  public enum Failure: Error, Equatable {
    /// The other side's first message did not echo this connection's challenge: a replay, or
    /// a side that does not follow the protocol. Close the connection.
    case stale
    /// The other side speaks a major version this one does not: the sentence to show.
    case incompatible(String)
  }

  public static func newChallenge() -> String {
    Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }).base64URL
  }

  public let role: Role
  /// What this side sends first: the Mac's hello at once; the phone's only once it has read
  /// the Mac's (`accept` returns it).
  public private(set) var hello: Hello
  /// The other side's hello, once accepted.
  public private(set) var peer: Hello?
  /// Both contexts are known fresh: every message from here is the other side's, now.
  public private(set) var isOpen = false

  public init(role: Role, hello: Hello) {
    self.role = role
    self.hello = hello
  }

  /// What came, checked against where the handshake stands. Returns the messages this side
  /// must send in answer (the phone's hello, the Mac's ready), and whether `message` is for
  /// the app (true once the handshake is open).
  public mutating func accept(_ message: Message) throws -> (reply: [Message], deliver: Bool) {
    if isOpen { return ([], true) }
    switch (role, message, peer) {
    case (.device, .hello(let mac), nil):
      try Self.compatible(mac)
      peer = mac
      hello.echo = mac.challenge
      return ([.hello(hello)], false)
    case (.device, .ready(let echo), .some):
      guard echo == hello.challenge else { throw Failure.stale }
      isOpen = true
      return ([], false)
    case (.mac, .hello(let device), nil):
      guard device.echo == hello.challenge else { throw Failure.stale }
      try Self.compatible(device)
      peer = device
      isOpen = true
      return ([.ready(echo: device.challenge)], false)
    default:
      throw Failure.stale
    }
  }

  static func compatible(_ other: Hello) throws {
    guard other.major == WireVersion.major else {
      throw Failure.incompatible(
        other.major > WireVersion.major
          ? "This Drakar is older than the one it talks to: update it."
          : "The other Drakar is older than this one: update it.")
    }
  }
}

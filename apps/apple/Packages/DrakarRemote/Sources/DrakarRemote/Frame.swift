import Foundation

/// What the relay routes: a clear header it reads, then a body. A `data` frame's body is the
/// channel's ciphertext, which the relay cannot open; a `control` frame's is the relay's own
/// JSON vocabulary, in clear. Spec §3, §4.
public struct Frame: Equatable, Sendable {
  public static let version: UInt8 = 1
  /// The most a frame may weigh, header included: the relay refuses more.
  public static let maximumSize = 1 << 20
  static let headerSize = 2 + RemoteID.byteCount

  public enum Kind: UInt8, Sendable {
    case data = 1
    /// A phone's notification, from the Mac: a `PushRequest` the relay hands to APNs.
    case notify = 2
    case control = 3
  }

  public var kind: Kind
  /// Who it is for: a device's id, or `RemoteID.mac`. On a frame the relay sends, who it is
  /// from, by the same rule.
  public var peer: RemoteID
  public var body: Data

  public init(kind: Kind, peer: RemoteID, body: Data) {
    self.kind = kind
    self.peer = peer
    self.body = body
  }

  public func encoded() throws -> Data {
    guard Self.headerSize + body.count <= Self.maximumSize else { throw FrameError.tooLarge }
    var data = Data([Self.version, kind.rawValue])
    data.append(peer.bytes)
    data.append(body)
    return data
  }

  public init(decoding data: Data) throws {
    guard data.count <= Self.maximumSize else { throw FrameError.tooLarge }
    guard data.count >= Self.headerSize else { throw FrameError.malformed }
    let bytes = [UInt8](data.prefix(2))
    guard bytes[0] == Self.version else { throw FrameError.unknownVersion(bytes[0]) }
    guard let kind = Kind(rawValue: bytes[1]) else { throw FrameError.malformed }
    let start = data.startIndex
    guard
      let peer = RemoteID(bytes: Data(data[(start + 2)..<(start + Self.headerSize)]))
    else { throw FrameError.malformed }
    self.init(kind: kind, peer: peer, body: Data(data[(start + Self.headerSize)...]))
  }
}

public enum FrameError: Error, Equatable {
  case tooLarge
  case malformed
  case unknownVersion(UInt8)
}

/// The relay's own words, in clear in a `control` frame's body.
public enum Control: Equatable, Sendable {
  /// From the Mac: a phone presenting a claim token whose SHA-256 is `claimHash` may pair,
  /// until `expires`.
  case expect(claimHash: String, expires: Date)
  /// From the Mac: forget this device and close its socket.
  case revoke(device: RemoteID)
  /// From the Mac: the device that claimed is accepted; until then it is pending, counts
  /// toward no limit, and goes with the next `expect` or `withdraw`.
  case confirm(device: RemoteID)
  /// From the Mac: the pairing shown is cancelled; its claim and any device pending go.
  case withdraw
  /// From a phone: where its notifications go.
  case register(apnsToken: String, environment: String)
  /// From the relay: the frame's addressee is not connected, and was last seen then.
  case offline(peer: RemoteID, since: Date?)
  /// From the relay: a frame was dropped, over a limit or not handled.
  case limited(reason: String)
  /// From the relay to the Mac: a device paired through a claim and is connected.
  case claimed(device: RemoteID)
  /// From the relay: `peer`'s socket opened. The Mac starts a fresh channel with that phone,
  /// a phone expects the Mac's fresh hello.
  case online(peer: RemoteID)
  /// From the relay to the Mac: how the notification it sent `peer` as `id` went, and
  /// whether to send it again: APNs was busy or out of reach. A relay from before this names
  /// none and never asks for it.
  case push(peer: RemoteID, status: PushStatus, id: String? = nil, retry: Bool = false)
  /// A word this side does not know: ignored.
  case unknown(String)
}

extension Control: Codable {
  private enum CodingKeys: String, CodingKey {
    case type, claimHash, expires, device, apnsToken, environment, peer, since, reason, status,
      id, retry
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let type = try c.decode(String.self, forKey: .type)
    switch type {
    case "expect":
      self = .expect(
        claimHash: try c.decode(String.self, forKey: .claimHash),
        expires: Date(timeIntervalSince1970: try c.decode(Double.self, forKey: .expires) / 1000))
    case "revoke": self = .revoke(device: try c.decode(RemoteID.self, forKey: .device))
    case "confirm": self = .confirm(device: try c.decode(RemoteID.self, forKey: .device))
    case "withdraw": self = .withdraw
    case "register":
      self = .register(
        apnsToken: try c.decode(String.self, forKey: .apnsToken),
        environment: try c.decode(String.self, forKey: .environment))
    case "offline":
      self = .offline(
        peer: try c.decode(RemoteID.self, forKey: .peer),
        since: try c.decodeIfPresent(Double.self, forKey: .since).map {
          Date(timeIntervalSince1970: $0 / 1000)
        })
    case "limited": self = .limited(reason: try c.decode(String.self, forKey: .reason))
    case "claimed": self = .claimed(device: try c.decode(RemoteID.self, forKey: .device))
    case "online": self = .online(peer: try c.decode(RemoteID.self, forKey: .peer))
    case "push":
      self = .push(
        peer: try c.decode(RemoteID.self, forKey: .peer),
        status: PushStatus(rawValue: try c.decode(String.self, forKey: .status)),
        id: try c.decodeIfPresent(String.self, forKey: .id),
        retry: try c.decodeIfPresent(Bool.self, forKey: .retry) ?? false)
    default: self = .unknown(type)
    }
  }

  /// Dates as JavaScript milliseconds, which the Worker reads with `new Date(ms)`.
  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .expect(let claimHash, let expires):
      try c.encode("expect", forKey: .type)
      try c.encode(claimHash, forKey: .claimHash)
      try c.encode((expires.timeIntervalSince1970 * 1000).rounded(), forKey: .expires)
    case .revoke(let device):
      try c.encode("revoke", forKey: .type)
      try c.encode(device, forKey: .device)
    case .confirm(let device):
      try c.encode("confirm", forKey: .type)
      try c.encode(device, forKey: .device)
    case .withdraw:
      try c.encode("withdraw", forKey: .type)
    case .register(let apnsToken, let environment):
      try c.encode("register", forKey: .type)
      try c.encode(apnsToken, forKey: .apnsToken)
      try c.encode(environment, forKey: .environment)
    case .offline(let peer, let since):
      try c.encode("offline", forKey: .type)
      try c.encode(peer, forKey: .peer)
      try c.encodeIfPresent(
        since.map { ($0.timeIntervalSince1970 * 1000).rounded() }, forKey: .since)
    case .limited(let reason):
      try c.encode("limited", forKey: .type)
      try c.encode(reason, forKey: .reason)
    case .claimed(let device):
      try c.encode("claimed", forKey: .type)
      try c.encode(device, forKey: .device)
    case .online(let peer):
      try c.encode("online", forKey: .type)
      try c.encode(peer, forKey: .peer)
    case .push(let peer, let status, let id, let retry):
      try c.encode("push", forKey: .type)
      try c.encode(peer, forKey: .peer)
      try c.encode(status.rawValue, forKey: .status)
      try c.encodeIfPresent(id, forKey: .id)
      if retry { try c.encode(true, forKey: .retry) }
    case .unknown(let type):
      try c.encode(type, forKey: .type)
    }
  }
}

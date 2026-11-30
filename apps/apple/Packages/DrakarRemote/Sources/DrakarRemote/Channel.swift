import CryptoKit
import Foundation

// The end to end channel (spec §4.1): HPKE, RFC 9180, as CryptoKit ships it, in authenticated
// mode, so each side proves its static key. One context per direction and per connection: the
// first frame each way carries the encapsulated key, every later one is sealed on that
// context, whose nonce counts, so a frame dropped, replayed or reordered does not open.

public typealias StaticPrivateKey = Curve25519.KeyAgreement.PrivateKey
public typealias StaticPublicKey = Curve25519.KeyAgreement.PublicKey

public enum ChannelError: Error, Equatable {
  /// A frame did not open, or the channel already failed: close the connection.
  case tampered
}

/// Which way a channel carries frames, bound into its `info` so that a frame sealed one way
/// cannot be reflected back as the other.
public enum ChannelDirection: UInt8, Sendable {
  case macToDevice = 0
  case deviceToMac = 1
}

enum ChannelInfo {
  static let label = Data("drakar-remote/1".utf8)
  static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly

  static func info(mac: RemoteID, device: RemoteID, direction: ChannelDirection) -> Data {
    label + mac.bytes + device.bytes + Data([direction.rawValue])
  }
}

/// The sending half: seals what this side says.
public struct OutboundChannel: Sendable {
  private var sender: HPKE.Sender
  private var sentKey = false

  public init(
    from local: StaticPrivateKey, to remote: StaticPublicKey, mac: RemoteID, device: RemoteID,
    direction: ChannelDirection
  ) throws {
    sender = try HPKE.Sender(
      recipientKey: remote, ciphersuite: ChannelInfo.suite,
      info: ChannelInfo.info(mac: mac, device: device, direction: direction),
      authenticatedBy: local)
  }

  /// The first sealed frame starts with the encapsulated key, its length first.
  public mutating func seal(_ plaintext: Data) throws -> Data {
    let ciphertext = try sender.seal(plaintext)
    guard !sentKey else { return ciphertext }
    sentKey = true
    let key = sender.encapsulatedKey
    return Data([UInt8(key.count)]) + key + ciphertext
  }
}

/// The receiving half: opens what the other side says, once and in order.
public struct InboundChannel: Sendable {
  private let local: StaticPrivateKey
  private let remote: StaticPublicKey
  private let info: Data
  private var recipient: HPKE.Recipient?
  private var failed = false

  public init(
    at local: StaticPrivateKey, from remote: StaticPublicKey, mac: RemoteID, device: RemoteID,
    direction: ChannelDirection
  ) {
    self.local = local
    self.remote = remote
    info = ChannelInfo.info(mac: mac, device: device, direction: direction)
  }

  public mutating func open(_ sealed: Data) throws -> Data {
    guard !failed else { throw ChannelError.tampered }
    do {
      if var recipient {
        let plaintext = try recipient.open(sealed)
        self.recipient = recipient
        return plaintext
      }
      guard let length = sealed.first.map(Int.init), sealed.count > 1 + length else {
        throw ChannelError.tampered
      }
      let start = sealed.startIndex + 1
      let key = Data(sealed[start..<(start + length)])
      var recipient = try HPKE.Recipient(
        privateKey: local, ciphersuite: ChannelInfo.suite, info: info, encapsulatedKey: key,
        authenticatedBy: remote)
      let plaintext = try recipient.open(Data(sealed[(start + length)...]))
      self.recipient = recipient
      return plaintext
    } catch {
      failed = true
      throw ChannelError.tampered
    }
  }
}

/// Both halves for one side of one connection.
public struct Channel: Sendable {
  public var outbound: OutboundChannel
  public var inbound: InboundChannel

  /// The Mac's end of a connection with `device`.
  public static func mac(
    _ key: StaticPrivateKey, macID: RemoteID, device: RemoteID, devicePublicKey: StaticPublicKey
  ) throws -> Channel {
    Channel(
      outbound: try OutboundChannel(
        from: key, to: devicePublicKey, mac: macID, device: device, direction: .macToDevice),
      inbound: InboundChannel(
        at: key, from: devicePublicKey, mac: macID, device: device, direction: .deviceToMac))
  }

  /// A phone's end of its connection with the Mac.
  public static func device(
    _ key: StaticPrivateKey, deviceID: RemoteID, macID: RemoteID, macPublicKey: StaticPublicKey
  ) throws -> Channel {
    Channel(
      outbound: try OutboundChannel(
        from: key, to: macPublicKey, mac: macID, device: deviceID, direction: .deviceToMac),
      inbound: InboundChannel(
        at: key, from: macPublicKey, mac: macID, device: deviceID, direction: .macToDevice))
  }

  public mutating func seal(_ message: Message) throws -> Data {
    try outbound.seal(try JSONEncoder.wire.encode(message))
  }

  public mutating func open(_ sealed: Data) throws -> Message {
    let plaintext = try inbound.open(sealed)
    do {
      return try JSONDecoder.wire.decode(Message.self, from: plaintext)
    } catch {
      // It opened, so it is the other side's: a message this version cannot read, not an
      // attack. Kept as unknown, and the channel goes on.
      return .unknown("undecodable")
    }
  }
}

extension JSONEncoder {
  /// Dates as seconds since 1970, keys sorted: what both apps write inside the channel.
  public static var wire: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .secondsSince1970
    encoder.outputFormatting = [.sortedKeys]
    return encoder
  }
}

extension JSONDecoder {
  public static var wire: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    return decoder
  }
}

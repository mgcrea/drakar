import CryptoKit
import Foundation

/// A notification sealed for one phone (spec §7): single-shot HPKE in authenticated mode, so
/// only that phone opens it and only its Mac could have sealed it. Bound under a label of its
/// own, `drakar-notify/1`, so neither a channel frame nor an alert opens as the other.
public enum PushSeal {
  /// The most a sealed alert may weigh. APNs takes 4,096 bytes of payload; base64url makes
  /// 2,800 bytes about 3,734 characters, which leaves room for the placeholder around them.
  public static let maximumSize = 2_800
  /// What a sealed alert adds to its plaintext: the key's length byte, the X25519
  /// encapsulated key, the ChaChaPoly tag.
  static let overhead = 1 + 32 + 16

  static let label = Data("drakar-notify/1".utf8)

  static func info(mac: RemoteID, device: RemoteID) -> Data {
    label + mac.bytes + device.bytes
  }

  /// Seals `alert` for `device`, fitted first under `maximumSize`.
  public static func seal(
    _ alert: PushAlert, from macKey: StaticPrivateKey, to devicePublicKey: StaticPublicKey,
    macID: RemoteID, deviceID: RemoteID
  ) throws -> Data {
    var sender = try HPKE.Sender(
      recipientKey: devicePublicKey, ciphersuite: ChannelInfo.suite,
      info: info(mac: macID, device: deviceID), authenticatedBy: macKey)
    let ciphertext = try sender.seal(try fitted(alert))
    let key = sender.encapsulatedKey
    return Data([UInt8(key.count)]) + key + ciphertext
  }

  /// Opens what the Mac sealed for this phone; anything else throws `ChannelError.tampered`.
  public static func open(
    _ sealed: Data, at deviceKey: StaticPrivateKey, from macPublicKey: StaticPublicKey,
    macID: RemoteID, deviceID: RemoteID
  ) throws -> PushAlert {
    do {
      guard let length = sealed.first.map(Int.init), sealed.count > 1 + length else {
        throw ChannelError.tampered
      }
      let start = sealed.startIndex + 1
      var recipient = try HPKE.Recipient(
        privateKey: deviceKey, ciphersuite: ChannelInfo.suite,
        info: info(mac: macID, device: deviceID),
        encapsulatedKey: Data(sealed[start..<(start + length)]), authenticatedBy: macPublicKey)
      let plaintext = try recipient.open(Data(sealed[(start + length)...]))
      return try JSONDecoder.wire.decode(PushAlert.self, from: plaintext)
    } catch {
      throw ChannelError.tampered
    }
  }

  /// The alert's plaintext, made to fit: a question too long to carry whole loses its Reply
  /// (an answer needs the question exactly), then the longest text shortens.
  static func fitted(_ alert: PushAlert) throws -> Data {
    let limit = maximumSize - overhead
    var alert = alert
    var data = try JSONEncoder.wire.encode(alert)
    if data.count > limit, alert.question != nil {
      alert.question = nil
      alert.actions.removeAll { $0 == .reply }
      data = try JSONEncoder.wire.encode(alert)
    }
    // The longest of the body, the title and the project, halved until it fits.
    let fields: [WritableKeyPath<PushAlert, String>] = [\.body, \.title, \.project]
    while data.count > limit,
      let longest = fields.max(by: { alert[keyPath: $0].count < alert[keyPath: $1].count }),
      !alert[keyPath: longest].isEmpty
    {
      let text = alert[keyPath: longest]
      alert[keyPath: longest] = text.count > 1 ? PushAlert.clipped(text, to: text.count / 2) : ""
      if longest == \.body { alert.dropPermissionActions() }
      data = try JSONEncoder.wire.encode(alert)
    }
    guard data.count <= limit else { throw FrameError.tooLarge }
    return data
  }
}

/// The APNs collapse id for a session's notifications (spec §5.4): a newer one replaces the
/// one before. An HMAC under a key only the Mac holds, so the relay cannot tell which
/// session it names, nor link two Macs' sessions.
public enum CollapseID {
  public static func make(sessionID: String, macKey: StaticPrivateKey) -> String {
    let key = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: macKey.rawRepresentation),
      info: Data("drakar-collapse".utf8), outputByteCount: 32)
    let mac = HMAC<SHA256>.authenticationCode(for: Data(sessionID.utf8), using: key)
    return String(Data(mac).base64URL.prefix(32))
  }
}

/// A `notify` frame's body, for the relay to read: which notifications this one replaces,
/// and the sealed alert it passes to APNs untouched.
public struct PushRequest: Codable, Equatable, Sendable {
  public var collapse: String
  /// This one alone, for the relay to name when it says how it went.
  public var id: String?
  /// base64url of `PushSeal.seal`'s output.
  public var sealed: String

  public init(collapse: String, id: String? = nil, sealed: Data) {
    self.collapse = collapse
    self.id = id
    self.sealed = sealed.base64URL
  }
}

/// How the relay says a notification went, in `Control.push`.
public enum PushStatus: Equatable, Sendable {
  /// APNs took it.
  case sent
  /// The phone has not registered for notifications, or APNs said its token is gone.
  case noToken
  /// Over the day's limit for this Mac.
  case limited
  /// APNs refused it, or could not be reached.
  case refused
  /// A relay without Drakar's APNs key: a self-hosted one.
  case unavailable
  case unknown(String)

  public init(rawValue: String) {
    switch rawValue {
    case "sent": self = .sent
    case "noToken": self = .noToken
    case "limited": self = .limited
    case "refused": self = .refused
    case "unavailable": self = .unavailable
    default: self = .unknown(rawValue)
    }
  }

  public var rawValue: String {
    switch self {
    case .sent: "sent"
    case .noToken: "noToken"
    case .limited: "limited"
    case .refused: "refused"
    case .unavailable: "unavailable"
    case .unknown(let value): value
    }
  }
}

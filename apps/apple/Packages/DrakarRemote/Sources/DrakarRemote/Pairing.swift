import CryptoKit
import Foundation

/// What the Mac's QR code carries (spec §2): where the relay is, which Mac, the Mac's public
/// key, and a one-time secret. Reading it off the Mac's screen is the authentication.
public struct PairingCode: Equatable, Sendable {
  public static let scheme = "drakar"
  public static let host = "pair"

  public var relayHost: String
  public var macID: RemoteID
  public var macPublicKey: StaticPublicKey
  public var secret: SymmetricKey

  public init(
    relayHost: String, macID: RemoteID, macPublicKey: StaticPublicKey,
    secret: SymmetricKey = SymmetricKey(size: .bits256)
  ) {
    self.relayHost = relayHost
    self.macID = macID
    self.macPublicKey = macPublicKey
    self.secret = secret
  }

  /// `drakar://pair?relay=…&mac=…&key=…&s=…`, every value base64url but the host.
  public var url: URL {
    var components = URLComponents()
    components.scheme = Self.scheme
    components.host = Self.host
    components.queryItems = [
      URLQueryItem(name: "relay", value: relayHost),
      URLQueryItem(name: "mac", value: macID.description),
      URLQueryItem(name: "key", value: macPublicKey.rawRepresentation.base64URL),
      URLQueryItem(name: "s", value: secret.withUnsafeBytes { Data($0) }.base64URL),
    ]
    return components.url!
  }

  public init?(url: URL) {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme == Self.scheme, components.host == Self.host
    else { return nil }
    let values = Dictionary(
      (components.queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } },
      uniquingKeysWith: { first, _ in first })
    guard let relay = values["relay"], Self.isValidRelayHost(relay),
      let mac = values["mac"].flatMap(RemoteID.init),
      let key = values["key"].flatMap({ Data(base64URL: $0) }),
      let macPublicKey = try? StaticPublicKey(rawRepresentation: key),
      let secret = values["s"].flatMap({ Data(base64URL: $0) }), secret.count == 32
    else { return nil }
    self.init(
      relayHost: relay, macID: mac, macPublicKey: macPublicKey,
      secret: SymmetricKey(data: secret))
  }

  /// A host name, with a port at most: letters, digits, dots, hyphens, a colon. What goes
  /// into `wss://<host>/…`, so nothing a URL would refuse or read as a path or a user.
  public static func isValidRelayHost(_ host: String) -> Bool {
    guard !host.isEmpty, host.count <= 253,
      host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-:".contains($0)) }),
      !host.hasPrefix("."), !host.hasPrefix("-"), !host.hasPrefix(":")
    else { return false }
    return URL(string: "wss://\(host)/v1") != nil
  }

  /// What the phone shows the relay to claim the pairing: derived from the secret, which the
  /// relay never sees, and useless for reading or sealing anything.
  public var claimToken: Data { Self.derive(secret, "drakar-claim").withUnsafeBytes { Data($0) } }

  /// What the Mac tells the relay to expect: the claim token's SHA-256, base64url.
  public var claimHash: String { Data(SHA256.hash(data: claimToken)).base64URL }

  /// The key the phone seals its public key under, which the relay, holding only the claim
  /// token, cannot derive.
  public var pairKey: SymmetricKey { Self.derive(secret, "drakar-pair") }

  static func derive(_ secret: SymmetricKey, _ label: String) -> SymmetricKey {
    HKDF<SHA256>.deriveKey(
      inputKeyMaterial: secret, info: Data(label.utf8), outputByteCount: 32)
  }

  public static func == (lhs: PairingCode, rhs: PairingCode) -> Bool {
    lhs.relayHost == rhs.relayHost && lhs.macID == rhs.macID
      && lhs.macPublicKey.rawRepresentation == rhs.macPublicKey.rawRepresentation
      && lhs.secret == rhs.secret
  }
}

/// The phone's first word to the Mac, sealed under `PairingCode.pairKey`: who it is.
public struct PairRequest: Codable, Equatable, Sendable {
  public var deviceID: RemoteID
  public var devicePublicKey: Data
  public var name: String

  public init(deviceID: RemoteID, devicePublicKey: StaticPublicKey, name: String) {
    self.deviceID = deviceID
    self.devicePublicKey = devicePublicKey.rawRepresentation
    self.name = name
  }

  public var publicKey: StaticPublicKey? {
    try? StaticPublicKey(rawRepresentation: devicePublicKey)
  }
}

/// The Mac's answer, sealed the same way: the pairing took.
public struct PairAccepted: Codable, Equatable, Sendable {
  public var macName: String

  public init(macName: String) { self.macName = macName }
}

/// Sealing and opening what pairing says, bound to the Mac and the device so that a sealed
/// request cannot be replayed for another.
public enum PairingSeal {
  public static func seal<T: Encodable>(
    _ value: T, with key: SymmetricKey, mac: RemoteID, device: RemoteID
  ) throws -> Data {
    try ChaChaPoly.seal(
      try JSONEncoder.wire.encode(value), using: key, authenticating: mac.bytes + device.bytes
    ).combined
  }

  public static func open<T: Decodable>(
    _ type: T.Type, from data: Data, with key: SymmetricKey, mac: RemoteID, device: RemoteID
  ) throws -> T {
    do {
      let box = try ChaChaPoly.SealedBox(combined: data)
      let plaintext = try ChaChaPoly.open(box, using: key, authenticating: mac.bytes + device.bytes)
      return try JSONDecoder.wire.decode(T.self, from: plaintext)
    } catch {
      throw ChannelError.tampered
    }
  }
}

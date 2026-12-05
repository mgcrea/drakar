import CryptoKit
import Foundation
import Security

/// What a phone keeps of its Mac (spec §2): where the relay is, the Mac's id and public key,
/// and this phone's own id, relay token and key. Here rather than in the app so the app and
/// its notification extension read the one Keychain item with the same code.
public struct PhonePairing: Codable, Equatable, Sendable {
  public var relayHost: String
  public var macID: RemoteID
  public var macPublicKey: Data
  public var macName: String
  public var deviceID: RemoteID
  public var deviceToken: String
  public var deviceKey: Data

  public init(
    relayHost: String, macID: RemoteID, macPublicKey: Data, macName: String,
    deviceID: RemoteID, deviceToken: String, deviceKey: Data
  ) {
    self.relayHost = relayHost
    self.macID = macID
    self.macPublicKey = macPublicKey
    self.macName = macName
    self.deviceID = deviceID
    self.deviceToken = deviceToken
    self.deviceKey = deviceKey
  }

  public var macKey: StaticPublicKey? { try? StaticPublicKey(rawRepresentation: macPublicKey) }
  public var privateKey: StaticPrivateKey? {
    try? StaticPrivateKey(rawRepresentation: deviceKey)
  }

  /// Opens a notification's sealed alert with this pairing's keys.
  public func open(_ sealed: Data) throws -> PushAlert {
    guard let privateKey, let macKey else { throw ChannelError.tampered }
    return try PushSeal.open(
      sealed, at: privateKey, from: macKey, macID: macID, deviceID: deviceID)
  }
}

/// The pairing in the Keychain group the app shares with its notification extension,
/// readable after first unlock (the extension opens alerts on a locked phone), never synced.
/// No App Group: the group is the only store the two share.
public enum PairingStore {
  public static let accessGroup = "75QE9PRT3V.io.mgcrea.Drakar.mobile.shared"
  public static let service = "io.mgcrea.Drakar.mobile.pairing"

  private static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: "mac",
      kSecAttrAccessGroup as String: accessGroup,
    ]
  }

  public static func load() -> PhonePairing? {
    var read = query
    read[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(read as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return try? JSONDecoder().decode(PhonePairing.self, from: data)
  }

  public static func save(_ pairing: PhonePairing) throws {
    SecItemDelete(query as CFDictionary)
    var add = query
    add[kSecValueData as String] = try JSONEncoder().encode(pairing)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let status = SecItemAdd(add as CFDictionary, nil)
    guard status == errSecSuccess else { throw PairingStoreError(status: status) }
  }

  public static func forget() {
    SecItemDelete(query as CFDictionary)
  }
}

public struct PairingStoreError: LocalizedError, Equatable {
  public var status: OSStatus
  public var errorDescription: String? {
    String(localized: "The Keychain refused to keep the pairing (\(status)).")
  }
}

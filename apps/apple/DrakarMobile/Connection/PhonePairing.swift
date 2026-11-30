import CryptoKit
import DrakarRemote
import Foundation
import Security

/// What this phone keeps of its Mac (spec §2): where the relay is, the Mac's id and public
/// key, and this phone's own id, relay token and key. In the Keychain group the app shares
/// with its notification extension (phase 3), readable after first unlock, never synced.
struct PhonePairing: Codable, Equatable, Sendable {
  var relayHost: String
  var macID: RemoteID
  var macPublicKey: Data
  var macName: String
  var deviceID: RemoteID
  var deviceToken: String
  var deviceKey: Data

  var macKey: StaticPublicKey? { try? StaticPublicKey(rawRepresentation: macPublicKey) }
  var privateKey: StaticPrivateKey? { try? StaticPrivateKey(rawRepresentation: deviceKey) }
}

enum PairingStore {
  static let accessGroup = "75QE9PRT3V.io.mgcrea.Drakar.mobile.shared"
  static let service = "io.mgcrea.Drakar.mobile.pairing"

  private static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: "mac",
      kSecAttrAccessGroup as String: accessGroup,
    ]
  }

  static func load() -> PhonePairing? {
    var read = query
    read[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(read as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return try? JSONDecoder().decode(PhonePairing.self, from: data)
  }

  static func save(_ pairing: PhonePairing) throws {
    SecItemDelete(query as CFDictionary)
    var add = query
    add[kSecValueData as String] = try JSONEncoder().encode(pairing)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let status = SecItemAdd(add as CFDictionary, nil)
    guard status == errSecSuccess else {
      throw ConnectionError(
        String(localized: "The Keychain refused to keep the pairing (\(status))."))
    }
  }

  static func forget() {
    SecItemDelete(query as CFDictionary)
  }
}

struct ConnectionError: LocalizedError, Equatable {
  var message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

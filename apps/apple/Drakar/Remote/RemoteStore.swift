import CryptoKit
import DrakarRemote
import Foundation
import Security

/// This Mac's identity on the relay (spec §2): its id, its relay token and its X25519 key,
/// kept together in the login Keychain, never synced.
nonisolated struct RemoteIdentity: Codable, Sendable, Equatable {
  var macID: RemoteID
  var token: String
  var key: Data

  static func make() -> RemoteIdentity {
    RemoteIdentity(
      macID: .random(),
      token: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64URL,
      key: StaticPrivateKey().rawRepresentation)
  }

  var privateKey: StaticPrivateKey {
    // Made by `make()` from a valid key; a damaged item is replaced by `RemoteStore`.
    (try? StaticPrivateKey(rawRepresentation: key)) ?? StaticPrivateKey()
  }
}

/// A phone paired with this Mac: its id on the relay, its public key, the name it gave, and
/// what the person lets it do (spec §8), both on by default: a paired phone is the person.
nonisolated struct PairedDevice: Codable, Sendable, Equatable, Identifiable {
  var id: RemoteID
  var publicKey: Data
  var name: String
  var paired: Date
  /// Start, send, stop, send now, end.
  var sendsWork = true
  /// Permission prompts and plans, and a start in a mode that decides for the person.
  var answersPermissions = true

  var key: StaticPublicKey? { try? StaticPublicKey(rawRepresentation: publicKey) }

  init(id: RemoteID, publicKey: Data, name: String, paired: Date) {
    self.id = id
    self.publicKey = publicKey
    self.name = name
    self.paired = paired
  }

  private enum CodingKeys: String, CodingKey {
    case id, publicKey, name, paired, sendsWork, answersPermissions
  }

  /// A phase-1 list has no switches: both read as on.
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(RemoteID.self, forKey: .id)
    publicKey = try c.decode(Data.self, forKey: .publicKey)
    name = try c.decode(String.self, forKey: .name)
    paired = try c.decode(Date.self, forKey: .paired)
    sendsWork = try c.decodeIfPresent(Bool.self, forKey: .sendsWork) ?? true
    answersPermissions = try c.decodeIfPresent(Bool.self, forKey: .answersPermissions) ?? true
  }
}

/// Where the identity and the paired phones are kept. The phones' list holds public keys
/// and names only, in a file of mode 0600 beside the app's other state; it never reaches
/// iCloud settings sync.
@MainActor final class RemoteStore {
  #if DEBUG
    static let keychainService = "io.mgcrea.Drakar.remote-dev"
    static let folderName = "remote-dev"
  #else
    static let keychainService = "io.mgcrea.Drakar.remote"
    static let folderName = "remote"
  #endif

  static let shared = RemoteStore(
    service: keychainService,
    directory: URL.applicationSupportDirectory.appending(
      path: "io.mgcrea.Drakar/\(folderName)", directoryHint: .isDirectory))

  let service: String
  let directory: URL
  /// Tests keep the identity in memory: a hosted test never writes the person's Keychain.
  private let inMemory: Bool
  private var memory: RemoteIdentity?
  private static let account = "identity"

  init(service: String, directory: URL, inMemory: Bool = false) {
    self.service = service
    self.directory = directory
    self.inMemory = inMemory
  }

  private var devicesFile: URL { directory.appending(path: "devices.json") }
  private var revokesFile: URL { directory.appending(path: "revokes.json") }

  /// Phones revoked here that the relay has not heard of yet: sent at the next connection.
  func pendingRevokes() -> [RemoteID] {
    guard let data = try? Data(contentsOf: revokesFile) else { return [] }
    return (try? JSONDecoder().decode([RemoteID].self, from: data)) ?? []
  }

  func savePendingRevokes(_ ids: [RemoteID]) {
    guard !ids.isEmpty else {
      try? FileManager.default.removeItem(at: revokesFile)
      return
    }
    try? FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try? JSONEncoder().encode(ids).write(to: revokesFile, options: [.atomic])
  }

  // MARK: - Identity

  /// The identity kept, made and kept the first time.
  func identity() throws -> RemoteIdentity {
    if let kept = try read() { return kept }
    let made = RemoteIdentity.make()
    try write(made)
    return made
  }

  /// Forgets the identity: a new id and key next time, so a phone that kept anything has
  /// nothing left to reach.
  func forgetIdentity() {
    memory = nil
    if !inMemory { SecItemDelete(baseQuery as CFDictionary) }
  }

  private var baseQuery: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: Self.account,
    ]
  }

  private func read() throws -> RemoteIdentity? {
    if inMemory { return memory }
    var query = baseQuery
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data else {
      throw RemoteStoreError.keychain(status)
    }
    return try? JSONDecoder().decode(RemoteIdentity.self, from: data)
  }

  private func write(_ identity: RemoteIdentity) throws {
    if inMemory {
      memory = identity
      return
    }
    SecItemDelete(baseQuery as CFDictionary)
    var add = baseQuery
    add[kSecValueData as String] = try JSONEncoder().encode(identity)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    add[kSecAttrLabel as String] = "Drakar for iPhone"
    let status = SecItemAdd(add as CFDictionary, nil)
    guard status == errSecSuccess else { throw RemoteStoreError.keychain(status) }
  }

  // MARK: - Paired phones

  func devices() -> [PairedDevice] {
    guard let data = try? Data(contentsOf: devicesFile) else { return [] }
    return (try? JSONDecoder().decode([PairedDevice].self, from: data)) ?? []
  }

  func save(_ devices: [PairedDevice]) throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let data = try JSONEncoder().encode(devices)
    try data.write(to: devicesFile, options: [.atomic])
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: devicesFile.path)
  }
}

enum RemoteStoreError: LocalizedError {
  case keychain(OSStatus)

  var errorDescription: String? {
    switch self {
    case .keychain(let status):
      let message = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
      return String(localized: "The Keychain refused: \(message)")
    }
  }
}

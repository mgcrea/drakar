import Foundation
import SupportKit

/// Where this Mac's licence key lives, and whether it is any good.
///
/// `UserDefaults`, not the Keychain. A licence key is not a secret: it is issued
/// to the user, shown in the licence pane, emailed to them in plain text and
/// re-sendable on demand. Encrypting at rest something the UI displays would be
/// ceremony.
///
/// Nothing is cached. Ed25519 verification is microseconds, and re-checking on
/// every read means entering a key takes effect immediately with no invalidation
/// to get wrong.
///
/// No `demoLicensed` branch, as in armada (bastion and cupertino carry one for their
/// screenshot captures). A capture is answered upstream instead: `EntitlementMonitor` sells
/// nothing under it, fenced `#if DEBUG`, so a shipped binary still answers the licence
/// question from a signature and never from a flag. The only way to a licensed state is a
/// key that verifies.
nonisolated enum LicenseStore {
  private static let defaultsKey = "license"

  /// The stored key as typed, or nil. Kept separate from `check` so the entry
  /// field can show what is there even when it is being refused.
  static var raw: String? {
    SupportDefaults.store.string(forKey: defaultsKey)
  }

  static var check: LicenseCheck { LicenseKey.check(raw) }
  static var current: License? { check.license }
  static var isLicensed: Bool { current != nil }

  /// Store a key only if it verifies, and say why if it does not.
  ///
  /// Refusing to persist a bad key is what keeps `raw` and `check` from
  /// disagreeing in a way the user cannot see — a key that is saved but refused
  /// looks like the app losing it.
  @discardableResult
  static func store(_ key: String) -> LicenseCheck {
    // Stored without the breaks a mail client wrapped it at, the same
    // characters `LicenseKey.check` reads.
    let compact = key.filter { !$0.isWhitespace }
    let result = LicenseKey.check(compact)
    if case .valid = result {
      SupportDefaults.store.set(compact, forKey: defaultsKey)
    }
    return result
  }

  static func clear() {
    SupportDefaults.store.removeObject(forKey: defaultsKey)
  }
}

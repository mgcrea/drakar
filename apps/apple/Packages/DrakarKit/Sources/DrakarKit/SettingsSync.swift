import CoreFoundation
import Foundation

/// One preference as it travels through iCloud's key-value store: the property-list scalars
/// Drakar's settings are made of. A dictionary or an array never travels, so nothing here
/// needs to say how two of them compare.
public enum PreferenceValue: Sendable, Equatable, Codable {
  case bool(Bool)
  case integer(Int)
  case double(Double)
  case string(String)
  case data(Data)

  /// A value as `UserDefaults` or the key-value store hands it back; nil for anything that
  /// does not travel. A Boolean is told from a number by its Core Foundation type, since both
  /// arrive as `NSNumber`, and `true` would otherwise come back as `1`.
  public init?(_ object: Any) {
    switch object {
    case let number as NSNumber:
      if CFGetTypeID(number) == CFBooleanGetTypeID() {
        self = .bool(number.boolValue)
      } else if CFNumberIsFloatType(number) {
        self = .double(number.doubleValue)
      } else {
        self = .integer(number.intValue)
      }
    case let string as String: self = .string(string)
    case let data as Data: self = .data(data)
    default: return nil
    }
  }

  /// The value to hand `UserDefaults` or the key-value store.
  public var object: Any {
    switch self {
    case .bool(let value): value
    case .integer(let value): value
    case .double(let value): value
    case .string(let value): value
    case .data(let value): value
    }
  }
}

/// What one pass of settings sync does: what goes up to iCloud, what comes down to this Mac,
/// and what both now agree on.
///
/// Each key is decided on its own against `agreed`, the values this Mac and iCloud last held
/// in common. A key this Mac changed since goes up, set or removed; one iCloud changed since
/// comes down; one both changed goes up, because what someone did on this Mac is the newest
/// thing this Mac knows of. The key-value store keeps one write per key, so the Mac that loses
/// that race hears the winner as an external change, finds its own value is the agreed one,
/// and takes it: two Macs never keep different values.
///
/// With nothing agreed yet (sync switched on for the first time, or a different iCloud
/// account), what iCloud holds wins and this Mac's own fill in the rest: the second Mac takes
/// the first one's settings rather than overwriting them with its defaults. Nothing is ever
/// removed on a first pass, from either side.
public struct SettingsSyncPlan: Sendable, Equatable {
  /// Values to write to iCloud.
  public var push: [String: PreferenceValue] = [:]
  /// Keys to remove from iCloud.
  public var pushRemovals: Set<String> = []
  /// Values to write to this Mac's defaults.
  public var apply: [String: PreferenceValue] = [:]
  /// Keys to remove from this Mac's defaults.
  public var applyRemovals: Set<String> = []
  /// What both sides hold once the plan is carried out, to pass as `agreed` next time.
  public var agreed: [String: PreferenceValue] = [:]

  public var isEmpty: Bool {
    push.isEmpty && pushRemovals.isEmpty && apply.isEmpty && applyRemovals.isEmpty
  }

  /// How many of this Mac's settings the plan changes.
  public var appliedCount: Int { apply.count + applyRemovals.count }

  /// `local` and `cloud` hold only the keys that travel; `agreed` is nil before the first pass.
  public init(
    local: [String: PreferenceValue], cloud: [String: PreferenceValue],
    agreed: [String: PreferenceValue]?
  ) {
    let keys = Set(local.keys).union(cloud.keys).union(agreed.map { Set($0.keys) } ?? [])
    for key in keys {
      let mine = local[key]
      let theirs = cloud[key]
      let result: PreferenceValue?
      if let agreed {
        let before = agreed[key]
        if mine != before {
          result = mine
          if let mine {
            if theirs != mine { push[key] = mine }
          } else if theirs != nil {
            pushRemovals.insert(key)
          }
        } else if theirs != before {
          result = theirs
          if let theirs { apply[key] = theirs } else { applyRemovals.insert(key) }
        } else {
          result = mine
        }
      } else if let theirs {
        result = theirs
        if mine != theirs { apply[key] = theirs }
      } else {
        result = mine
        if let mine { push[key] = mine }
      }
      if let result { self.agreed[key] = result }
    }
  }
}

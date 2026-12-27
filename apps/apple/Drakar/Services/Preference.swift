import SupportKit
import SwiftUI

/// The preferences as views follow them: each key on its own, and only when its value changed.
///
/// `UserDefaults` is not observable, and SwiftUI's `@AppStorage` follows a key by KVO, which
/// reads a dot in it as a key path. All of Drakar's have one (`drakar.…`), so SwiftUI falls
/// back to running every view that holds one again on any write to any key. The app writes its
/// own state there every few seconds while agents work, and each of those writes redrew every
/// window whole: 0.4 to 1.3 s of main thread with twelve open (`docs/performance.md`).
///
/// One `Preferences` for each store: `SupportDefaults.store`, and a test's scratch suite.
final class Preferences {
  /// One key's value, as last read. Observed alone: a view reading it hears nothing of the
  /// others.
  @Observable fileprivate final class Slot {
    var value: NSObject?
    init(_ value: NSObject?) { self.value = value }
  }

  private static var all: [ObjectIdentifier: Preferences] = [:]
  private static var observer: (any NSObjectProtocol)?

  /// Held, so that its address names it for as long as the app runs.
  private let store: UserDefaults
  private var slots: [String: Slot] = [:]

  private init(_ store: UserDefaults) { self.store = store }

  static func of(_ store: UserDefaults) -> Preferences {
    if let known = all[ObjectIdentifier(store)] { return known }
    if observer == nil {
      // Whichever `UserDefaults` was written to: two of them can share a domain. Heard as the
      // write happens, so a control shows what it wrote in the same update.
      observer = NotificationCenter.default.addObserver(
        forName: UserDefaults.didChangeNotification, object: nil, queue: nil
      ) { _ in
        if Thread.isMainThread {
          MainActor.assumeIsolated { Preferences.readAgain() }
        } else {
          Task { @MainActor in Preferences.readAgain() }
        }
      }
    }
    let made = Preferences(store)
    all[ObjectIdentifier(store)] = made
    return made
  }

  /// `key`'s value, observed: what reads it in a body runs again when that value changes.
  func value(_ key: String) -> NSObject? { slot(key).value }

  fileprivate func slot(_ key: String) -> Slot {
    if let slot = slots[key] { return slot }
    let slot = Slot(read(key))
    slots[key] = slot
    return slot
  }

  private func read(_ key: String) -> NSObject? { store.object(forKey: key) as? NSObject }

  private static func readAgain() {
    for preferences in all.values {
      for (key, slot) in preferences.slots {
        let value = preferences.read(key)
        if slot.value != value { slot.value = value }
      }
    }
  }
}

extension UserDefaults {
  /// `object(forKey:)` for what a view reads: its body runs again when this value changes.
  @MainActor func observed(_ key: String) -> Any? { Preferences.of(self).value(key) }
}

/// A preference a view shows or changes, in place of `@AppStorage`, which must not be used
/// here (`Preferences` says why; `PreferenceTests` checks it).
@propertyWrapper
struct Preference<Value: PreferenceStorable>: DynamicProperty {
  private let key: String
  private let fallback: Value
  private let store: UserDefaults

  init(wrappedValue: Value, _ key: String, store: UserDefaults = SupportDefaults.store) {
    self.key = key
    self.fallback = wrappedValue
    self.store = store
  }

  /// One with no value until it is set.
  init<Wrapped>(_ key: String, store: UserDefaults = SupportDefaults.store)
  where Value == Wrapped? {
    self.init(wrappedValue: nil, key, store: store)
  }

  var wrappedValue: Value {
    get { Preferences.of(store).value(key).flatMap(Value.init(preference:)) ?? fallback }
    nonmutating set {
      if let object = newValue.preferenceObject {
        store.set(object, forKey: key)
      } else {
        store.removeObject(forKey: key)
      }
    }
  }

  /// Follows the value for whoever makes the binding too, as `@AppStorage` does: a body that
  /// hands it to a control without reading it is still run again when it changes.
  var projectedValue: Binding<Value> {
    _ = wrappedValue
    return Binding(get: { wrappedValue }, set: { wrappedValue = $0 })
  }
}

/// What a `Preference` holds, read as `UserDefaults`' own accessors read it: a value given as a
/// launch argument is a string whatever its type.
protocol PreferenceStorable {
  init?(preference object: NSObject)
  /// What is stored; nil removes the key.
  var preferenceObject: Any? { get }
}

extension Bool: PreferenceStorable {
  init?(preference object: NSObject) {
    switch object {
    case let number as NSNumber: self = number.boolValue
    case let text as NSString: self = text.boolValue
    default: return nil
    }
  }
  var preferenceObject: Any? { self }
}

extension Int: PreferenceStorable {
  init?(preference object: NSObject) {
    switch object {
    case let number as NSNumber: self = number.intValue
    case let text as NSString: self = text.integerValue
    default: return nil
    }
  }
  var preferenceObject: Any? { self }
}

extension Double: PreferenceStorable {
  init?(preference object: NSObject) {
    switch object {
    case let number as NSNumber: self = number.doubleValue
    case let text as NSString: self = text.doubleValue
    default: return nil
    }
  }
  var preferenceObject: Any? { self }
}

extension String: PreferenceStorable {
  init?(preference object: NSObject) {
    switch object {
    case let text as NSString: self = text as String
    case let number as NSNumber: self = number.stringValue
    default: return nil
    }
  }
  var preferenceObject: Any? { self }
}

extension Data: PreferenceStorable {
  init?(preference object: NSObject) {
    guard let data = object as? NSData else { return nil }
    self = data as Data
  }
  var preferenceObject: Any? { self }
}

extension Optional: PreferenceStorable where Wrapped: PreferenceStorable {
  init?(preference object: NSObject) {
    guard let value = Wrapped(preference: object) else { return nil }
    self = value
  }
  var preferenceObject: Any? { flatMap(\.preferenceObject) }
}

extension PreferenceStorable where Self: RawRepresentable, RawValue: PreferenceStorable {
  init?(preference object: NSObject) {
    guard let raw = RawValue(preference: object) else { return nil }
    self.init(rawValue: raw)
  }
  var preferenceObject: Any? { rawValue.preferenceObject }
}

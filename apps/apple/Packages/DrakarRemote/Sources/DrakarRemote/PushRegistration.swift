import Foundation

/// What the phone tells the relay so it can be notified (spec §7): its APNs token and which
/// of Apple's push services issued it.
public enum PushRegistration {
  /// The token as the relay takes it: lowercase hex.
  public static func hex(_ token: Data) -> String {
    token.map { String(format: "%02x", $0) }.joined()
  }

  /// The push environment the signed app was given: `aps-environment` from its
  /// `embedded.mobileprovision` when there is one (Xcode and ad hoc builds), `production`
  /// when there is none (TestFlight and the App Store). A `#if DEBUG` would be wrong for a
  /// Release build run from Xcode.
  public static func environment(provision: Data?) -> String {
    guard let provision else { return "production" }
    // A CMS envelope around an XML plist: the plist is read where it sits.
    let text = String(decoding: provision, as: UTF8.self)
    guard let start = text.range(of: "<?xml") ?? text.range(of: "<plist"),
      let end = text.range(of: "</plist>", range: start.lowerBound..<text.endIndex),
      let plist = try? PropertyListSerialization.propertyList(
        from: Data(text[start.lowerBound..<end.upperBound].utf8), format: nil)
        as? [String: Any],
      let entitlements = plist["Entitlements"] as? [String: Any],
      let environment = entitlements["aps-environment"] as? String
    else { return "development" }
    return environment == "production" ? "production" : "development"
  }

  /// This app's, read once.
  public static let current = environment(
    provision: Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
      .flatMap { try? Data(contentsOf: $0) })
}

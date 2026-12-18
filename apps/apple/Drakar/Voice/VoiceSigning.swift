import Foundation
import Security

/// What this build's signature allows voice, read from the running app's own entitlements
/// (docs/voice.md, "What it costs in signing").
///
/// - The microphone: `com.apple.security.device.audio-input`, a hardened-runtime capability.
///   Without it macOS hands a hardened app silence, so voice says so and stays off. A build with
///   no Developer ID certificate is signed with none (the root Makefile's `sign`), and Debug
///   signs with `Drakar-Debug.entitlements`, which grants it.
/// - The shared model store: `com.apple.security.application-groups` naming
///   `group.io.mgcrea.audio-models`, and an embedded provisioning profile, decoded, that grants
///   it and has not expired. On
///   macOS 15 and later touching a group container the app is not authorized for asks the person
///   whether Drakar may read other apps' data, so without both Drakar keeps its models in its
///   own folder and never asks for the group's container.
nonisolated enum VoiceSigning {
  static let audioModelsGroup = "group.io.mgcrea.audio-models"
  private static let audioInputKey = "com.apple.security.device.audio-input"
  static let applicationGroupsKey = "com.apple.security.application-groups"

  static var hasMicrophoneEntitlement: Bool {
    (entitlement(audioInputKey) as? Bool) == true
  }

  /// The group in the signature, and an embedded profile that grants it and has not expired.
  /// Any doubt (no profile, one that does not decode, no grant, a grant that does not cover
  /// the group, no expiry date or a past one) keeps Drakar's own folder.
  static var mayUseSharedModels: Bool {
    guard let groups = entitlement(applicationGroupsKey) as? [String],
      groups.contains(audioModelsGroup)
    else { return false }
    let profile = Bundle.main.bundleURL.appending(path: "Contents/embedded.provisionprofile")
    guard let decoded = decodedProfile(at: profile) else { return false }
    return profileGrantsAudioModels(decoded, now: .now)
  }

  /// Whether a decoded provisioning profile grants the voice models' group and is still in
  /// date. Its grant may be one string or a list, each a pattern as `scripts/profile-check.sh`
  /// reads it (`fnmatch`, case-sensitive: `*` any run, `?` one character, `[...]` a set).
  static func profileGrantsAudioModels(_ profile: [String: Any], now: Date) -> Bool {
    guard let expires = profile["ExpirationDate"] as? Date, expires > now,
      let entitlements = profile["Entitlements"] as? [String: Any]
    else { return false }
    let grant = entitlements[applicationGroupsKey]
    let patterns = (grant as? [String]) ?? (grant as? String).map { [$0] } ?? []
    return patterns.contains { fnmatch($0, audioModelsGroup, 0) == 0 }
  }

  /// The property list inside a provisioning profile, a CMS-signed message; nil when it is
  /// not one.
  static func decodedProfile(at url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
    var made: CMSDecoder?
    guard CMSDecoderCreate(&made) == errSecSuccess, let decoder = made else { return nil }
    let updated = data.withUnsafeBytes { bytes in
      CMSDecoderUpdateMessage(decoder, bytes.baseAddress!, bytes.count)
    }
    guard updated == errSecSuccess, CMSDecoderFinalizeMessage(decoder) == errSecSuccess else {
      return nil
    }
    var content: CFData?
    guard CMSDecoderCopyContent(decoder, &content) == errSecSuccess, let content else {
      return nil
    }
    return try? PropertyListSerialization.propertyList(from: content as Data, format: nil)
      as? [String: Any]
  }

  /// The value the running app's signature gives `key`, nil when it has none.
  private static func entitlement(_ key: String) -> Any? {
    guard let task = SecTaskCreateFromSelf(nil) else { return nil }
    return SecTaskCopyValueForEntitlement(task, key as CFString, nil)
  }
}

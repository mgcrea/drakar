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
///   `group.io.mgcrea.audio-models`, and an embedded provisioning profile authorizing it. On
///   macOS 15 and later touching a group container the app is not authorized for asks the person
///   whether Drakar may read other apps' data, so without both Drakar keeps its models in its
///   own folder and never asks for the group's container.
nonisolated enum VoiceSigning {
  static let audioModelsGroup = "group.io.mgcrea.audio-models"
  private static let audioInputKey = "com.apple.security.device.audio-input"
  private static let applicationGroupsKey = "com.apple.security.application-groups"

  static var hasMicrophoneEntitlement: Bool {
    (entitlement(audioInputKey) as? Bool) == true
  }

  static var mayUseSharedModels: Bool {
    guard let groups = entitlement(applicationGroupsKey) as? [String],
      groups.contains(audioModelsGroup)
    else { return false }
    let profile = Bundle.main.bundleURL.appending(path: "Contents/embedded.provisionprofile")
    return FileManager.default.fileExists(atPath: profile.path(percentEncoded: false))
  }

  /// The value the running app's signature gives `key`, nil when it has none.
  private static func entitlement(_ key: String) -> Any? {
    guard let task = SecTaskCreateFromSelf(nil) else { return nil }
    return SecTaskCopyValueForEntitlement(task, key as CFString, nil)
  }
}

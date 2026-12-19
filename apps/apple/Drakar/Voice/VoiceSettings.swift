import DrakarKit
import Foundation
import SupportKit

extension PreferenceKey {
  /// Whether dictation is on. Off until turned on in Settings › Voice.
  static let voiceEnabled = "drakar.voiceEnabled"
  /// Apple's recognizer even when Parakeet is installed, for the project's hints.
  static let voicePrefersApple = "drakar.voicePrefersApple"
  /// The language Apple's recognizer dictates in (BCP 47); empty for the system's.
  static let voiceAppleLanguage = "drakar.voiceAppleLanguage"
  /// The push-to-talk key, a `ComposerKeyChord` as JSON; empty for ⌥⇧Space.
  static let voicePushToTalkKey = "drakar.voicePushToTalkKey"
}

/// What Settings › Voice stores, read as a dictation starts.
enum VoiceSettings {
  /// ⌥⇧Space: free in Drakar's menus, and none of the keys taken before Drakar sees them on
  /// this person's Mac: Cadence's global ⌥Space, Armada's ⌃⌥Space, and macOS's own ⌃⌥Space
  /// for the next input source.
  static let defaultKey = ComposerKeyChord(key: "space", option: true, shift: true)

  static var isEnabled: Bool {
    SupportDefaults.store.bool(forKey: PreferenceKey.voiceEnabled)
  }

  static var pushToTalkKey: ComposerKeyChord { key(from: keyData) }

  static var keyData: Data {
    SupportDefaults.store.data(forKey: PreferenceKey.voicePushToTalkKey) ?? Data()
  }

  static func key(from data: Data) -> ComposerKeyChord {
    (try? JSONDecoder().decode(ComposerKeyChord.self, from: data)) ?? defaultKey
  }

  static func data(for key: ComposerKeyChord) -> Data {
    key == defaultKey ? Data() : (try? JSONEncoder().encode(key)) ?? Data()
  }

  static var preferences: VoicePreferences {
    let defaults = SupportDefaults.store
    let language = defaults.string(forKey: PreferenceKey.voiceAppleLanguage) ?? ""
    return VoicePreferences(
      isEnabled: defaults.bool(forKey: PreferenceKey.voiceEnabled),
      prefersApple: defaults.bool(forKey: PreferenceKey.voicePrefersApple),
      appleLanguage: language.isEmpty ? nil : language,
      languages: spokenLanguages(appleLanguage: language))
  }

  /// The languages the person speaks, for the filler that is a word in some ("um" in German
  /// and Portuguese): the Mac's preferred languages and Apple's dictation language.
  static func spokenLanguages(appleLanguage: String) -> Set<String> {
    let identifiers = Locale.preferredLanguages + (appleLanguage.isEmpty ? [] : [appleLanguage])
    return Set(identifiers.compactMap { Locale(identifier: $0).language.languageCode?.identifier })
  }
}

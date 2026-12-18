import Foundation
import Testing
import VoiceIO

@testable import DrakarVoice

/// What the kit says with nothing installed, in folders of the test's own: no microphone is
/// opened and nothing is downloaded.
@MainActor
@Suite("VoiceKit with nothing installed")
struct VoiceKitTests {
  private let base: URL

  init() throws {
    base = FileManager.default.temporaryDirectory.appending(
      path: "drakar-voicekit-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
  }

  private func kit(fluidAudio: URL? = nil) -> VoiceKit {
    VoiceKit(
      storage: .folder(base.appending(path: "Models", directoryHint: .isDirectory)),
      hashCacheFile: base.appending(path: "hashes.json"),
      fluidAudioFolder: fluidAudio
        ?? base.appending(path: "FluidAudio", directoryHint: .isDirectory))
  }

  @Test func nothingInstalledReadsAsNotInstalled() async {
    let kit = kit()
    #expect(kit.parakeet == .notInstalled)
    await kit.refresh()
    #expect(kit.parakeet == .notInstalled)
    #expect(kit.removalWarning == nil)
  }

  @Test func anIncompleteFluidAudioCopyIsNotUsed() async throws {
    let fluid = base.appending(path: "FluidAudio", directoryHint: .isDirectory)
    let model = fluid.appending(path: "parakeet-tdt-0.6b-v3-coreml", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: model.appending(path: "config.json"))
    let kit = kit(fluidAudio: fluid)
    await kit.refresh()
    #expect(kit.parakeet == .notInstalled)
  }

  @Test func parakeetWithNothingInstalledAsksForApple() async {
    let kit = kit()
    await kit.refresh()
    await #expect {
      _ = try await kit.startDictation(.parakeet)
    } throws: { error in
      if case .parakeetUnavailable? = error as? VoiceKitError { true } else { false }
    }
    #expect(kit.isPreparingParakeet == false)
  }

  @Test func theKitsErrorsAreSortedForTheApp() {
    #expect(VoiceKit.reported(CancellationError(), recognizer: .apple) == .cancelled)
    #expect(
      VoiceKit.reported(
        UnsupportedAudioConversion(input: "8000 Hz", output: "16000 Hz"), recognizer: .apple)
        == .unsupportedMicrophone("8000 Hz"))
    #expect(
      VoiceKit.reported(VoiceKitError.microphoneDenied, recognizer: .apple) == .microphoneDenied)
    if case .recognition = VoiceKit.reported(CocoaError(.fileReadUnknown), recognizer: .parakeet) {
    } else {
      Issue.record("Any other error is the recognizer's")
    }
  }

  // MARK: - Apple's locale, for the installed-assets check before a warm-up

  private let offered = ["en-US", "en-GB", "fr-FR", "fr-CA", "de-DE"].map(Locale.init(identifier:))

  @Test func theMacsOwnLocaleWhenItSpeaksTheLanguage() {
    let current = Locale(identifier: "en_GB")
    #expect(
      VoiceKit.appleLocale(for: nil, current: current, among: offered)?.identifier == "en-GB")
    #expect(
      VoiceKit.appleLocale(for: "en", current: current, among: offered)?.identifier == "en-GB")
  }

  @Test func anotherLanguageGoesToItsHomeRegion() {
    let current = Locale(identifier: "en_US")
    #expect(
      VoiceKit.appleLocale(for: "fr", current: current, among: offered)?.identifier == "fr-FR")
    #expect(
      VoiceKit.appleLocale(for: "fr-CA", current: current, among: offered)?.identifier == "fr-CA")
  }

  @Test func aLanguageNotOfferedFallsToEnglish() {
    let current = Locale(identifier: "fr_FR")
    #expect(
      VoiceKit.appleLocale(for: "ja", current: current, among: offered)?.identifier == "en-US")
    #expect(VoiceKit.appleLocale(for: "ja", current: current, among: []) == nil)
  }
}

import DrakarKit
import DrakarVoice
import Testing

@testable import Drakar

/// The real provider's words and mapping, without a microphone or a model: a build not signed
/// for the microphone says so, the microphone's failures are Drakar's sentences, and a Parakeet
/// that cannot load reaches the controller as the error it answers with Apple.
@MainActor
@Suite("Voice: the speech kit's provider")
struct SpeechKitProviderTests {
  @Test func aBuildWithoutTheMicrophoneEntitlementHasNoVoice() {
    let provider = SpeechKitProvider(hasMicrophone: false, sharesModels: false)
    #expect(
      provider.availability
        == .unavailable(reason: "This build of Drakar isn't signed for the microphone."))
    #expect(!provider.sharesModels)
  }

  @Test func nothingIsReadBeforeTheFirstRefresh() {
    let provider = SpeechKitProvider(hasMicrophone: true, sharesModels: false)
    #expect(provider.availability == .available)
    #expect(provider.parakeet == .notInstalled)
    #expect(!provider.apple.isAvailable)
    #expect(!provider.isPreparingParakeet)
  }

  @Test func aRefusedMicrophonePointsToSystemSettings() {
    let error = SpeechKitProvider.engineError(.microphoneDenied)
    #expect(error == .microphoneDenied)
    #expect(error.message.contains("System Settings › Privacy & Security › Microphone"))
  }

  @Test func aStartEndedBeforeTheMicrophoneOpenedIsACancelNotAnUnavailableModel() {
    // `.modelUnavailable` is what the controller answers with Apple's microphone.
    #expect(SpeechKitProvider.engineError(.cancelled) == .cancelled)
  }

  @Test func aParakeetThatCannotLoadLetsAppleStandIn() {
    #expect(
      SpeechKitProvider.engineError(.parakeetUnavailable("gone")) == .modelUnavailable("gone"))
    #expect(SpeechKitProvider.engineError(.recognition("bad")) == .recognition("bad"))
  }

  @Test func theOtherMicrophoneFailuresAreSaidInDrakarsWords() {
    for failure in [
      VoiceKitError.noMicrophone, .microphoneBusy, .unsupportedMicrophone("8000 Hz"),
    ] {
      guard case .recognition(let message) = SpeechKitProvider.engineError(failure) else {
        Issue.record("\(failure) should read as a sentence")
        continue
      }
      #expect(!message.isEmpty)
    }
  }
}

import DrakarKit
import DrakarVoice
import Foundation
import Observation

/// DrakarKit's `VoiceEngineProvider` on the DrakarVoice framework, the speech kit Cadence
/// shares. The rules live in `DictationController`; this maps states and errors, and says the
/// microphone's failures in Drakar's words.
@MainActor @Observable
final class SpeechKitProvider: VoiceEngineProvider {
  /// Drakar's Application Support folder: its own models when the shared store is not this
  /// build's, and what the shared store takes over once it is.
  static let supportFolder = "io.mgcrea.Drakar"

  let availability: VoiceAvailability
  let sharesModels: Bool
  @ObservationIgnored private let kit: VoiceKit

  init(
    hasMicrophone: Bool = VoiceSigning.hasMicrophoneEntitlement,
    sharesModels: Bool = VoiceSigning.mayUseSharedModels
  ) {
    availability =
      hasMicrophone
      ? .available
      : .unavailable(
        reason: String(localized: "This build of Drakar isn't signed for the microphone."))
    self.sharesModels = sharesModels
    let storage: VoiceModelStorage =
      sharesModels
      ? .appGroup(
        id: VoiceSigning.audioModelsGroup, appName: "Drakar", legacyFolder: Self.supportFolder)
      : .applicationSupport(folder: Self.supportFolder)
    kit = VoiceKit(
      storage: storage,
      hashCacheFile: URL.applicationSupportDirectory.appending(
        path: "\(Self.supportFolder)/Voice/FluidAudioHashes.json"))
  }

  var parakeet: ParakeetState {
    switch kit.parakeet {
    case .notInstalled: .notInstalled
    case .foundInFluidAudioFolder: .foundInFluidAudioFolder
    case .installed: .installed
    case .downloading(let progress): .downloading(progress: progress)
    case .failed(let message): .failed(message)
    }
  }

  var apple: AppleSpeechState {
    guard let languages = kit.appleLanguages else { return AppleSpeechState(languages: []) }
    return AppleSpeechState(
      languages: languages.map { VoiceLanguage(id: $0.code, name: $0.name) },
      unavailableReason: languages.isEmpty
        ? String(localized: "Apple's dictation offers no language on this Mac.") : nil)
  }

  var isPreparingParakeet: Bool { kit.isPreparingParakeet }

  func refresh() async { await kit.refresh() }

  func keepWarm(_ engine: VoiceEngineKind?, language: String?) {
    kit.keepWarm(engine.map(Self.recognizer), language: language)
  }

  func startDictation(_ request: DictationRequest) async throws -> any DictationHandle {
    if case .unavailable(let reason) = availability { throw VoiceEngineError.unavailable(reason) }
    do {
      let dictation = try await kit.startDictation(
        Self.recognizer(request.engine), hints: request.hints, language: request.language)
      return KitDictationHandle(dictation)
    } catch let error as VoiceKitError {
      throw Self.engineError(error)
    }
  }

  func cancelPendingStart() { kit.cancelPendingStart() }

  func downloadParakeet() async throws { await kit.download() }

  func cancelParakeetDownload() { kit.cancelDownload() }

  func parakeetRemovalWarning() -> String? { kit.removalWarning }

  func removeParakeet() async throws { await kit.remove() }

  nonisolated private static func recognizer(_ engine: VoiceEngineKind) -> VoiceRecognizer {
    switch engine {
    case .parakeet: .parakeet
    case .apple: .apple
    }
  }

  /// The kit's errors in Drakar's words: the microphone's are Drakar's to say.
  nonisolated static func engineError(_ error: VoiceKitError) -> VoiceEngineError {
    switch error {
    case .microphoneDenied:
      .microphoneDenied
    case .noMicrophone:
      .recognition(
        String(
          localized:
            "Drakar found no microphone. Connect one, or choose one in System Settings › Sound › Input."
        ))
    case .microphoneBusy:
      .recognition(
        String(localized: "Another app is holding the microphone. Try again once it lets go."))
    case .unsupportedMicrophone(let format):
      .recognition(
        String(
          localized:
            "Drakar can't read this microphone's audio (\(format)). Choose another input in System Settings › Sound › Input."
        ))
    case .parakeetUnavailable(let reason):
      .modelUnavailable(reason)
    case .recognition(let reason):
      .recognition(reason)
    case .cancelled:
      // Not a failure to show: the controller drops a start it ended, and never answers this
      // one with Apple's microphone.
      .cancelled
    }
  }
}

/// One dictation of the kit's, as `DictationController` holds it.
nonisolated final class KitDictationHandle: DictationHandle {
  let partials: AsyncStream<String>
  let pauses: AsyncStream<Void>
  private let dictation: VoiceDictation

  init(_ dictation: VoiceDictation) {
    self.dictation = dictation
    partials = dictation.partials
    pauses = dictation.pauses
  }

  func stopCapture() async { await dictation.stopCapture() }

  func finish() async throws -> String {
    do {
      return try await dictation.finish()
    } catch let error as VoiceKitError {
      throw SpeechKitProvider.engineError(error)
    }
  }

  func cancel() async { await dictation.cancel() }
}

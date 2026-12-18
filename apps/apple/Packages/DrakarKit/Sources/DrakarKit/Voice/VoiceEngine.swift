import Foundation

// The speech kit as Drakar sees it (docs/voice.md, "In Drakar"). Drakar talks to these
// protocols only: the app implements them on its DrakarVoice framework, a façade over the
// shared kit in swift-audio-models (Drakar/Voice/SpeechKitProvider.swift), and a fake stands in
// for tests. Each piece maps onto one of the kit's:
//
// - `VoiceEngineProvider.startDictation` → `DictationCapture` (its start generation kept) fed
//   into `AppleDictationRecognizer(language:contextualStrings:)` or
//   `ParakeetDictationRecognizer(engine:expectedLanguages:)`, `warmUp()` then `start()`.
// - `DictationHandle` → the kit's `LiveDictation`: `partials`, `finish`, `cancel`, with the
//   microphone's stop (`stopCapture`) apart so the controller can stop it before it awaits the
//   final recognition, never after.
// - `parakeet` / `downloadParakeet` / `cancelParakeetDownload` / `removeParakeet` /
//   `parakeetRemovalWarning` / `refresh` → AudioModels' `ModelStore` (`state(of:)`, `install`,
//   `cancel`, `uninstall`, `removalWarning(for:)`, `refresh`), plus the read-only look into
//   FluidAudio's own folder.

/// The two recognizers Drakar offers.
public enum VoiceEngineKind: String, Sendable, CaseIterable, Codable {
  /// Parakeet TDT v3 through FluidAudio: better, 25 languages detected per dictation, no hints.
  case parakeet
  /// Apple's `DictationTranscriber`: one language chosen up front, takes contextual strings.
  case apple
}

/// Whether this build can dictate at all.
public enum VoiceAvailability: Sendable, Equatable {
  case available
  /// Why not, as Settings › Voice says it ("This build has no microphone entitlement.").
  case unavailable(reason: String)

  public var isAvailable: Bool { self == .available }

  public var reason: String? {
    if case .unavailable(let reason) = self { reason } else { nil }
  }
}

/// Where Parakeet's model is, as Settings › Voice shows it.
public enum ParakeetState: Sendable, Equatable {
  case notInstalled
  /// A copy in `~/Library/Application Support/FluidAudio/Models` whose weights matched the
  /// pinned entry: used, never written or removed.
  case foundInFluidAudioFolder
  /// The pinned revision (`.ready`) in the shared managed store.
  case installed
  /// 0...1.
  case downloading(progress: Double)
  case failed(String)

  /// Whether a dictation can load it.
  public var isUsable: Bool {
    switch self {
    case .foundInFluidAudioFolder, .installed: true
    case .notInstalled, .downloading, .failed: false
    }
  }

  /// Whether Drakar may offer to remove it: only from the managed store.
  public var isRemovable: Bool { self == .installed }
}

/// A language Apple's recognizer dictates in.
public struct VoiceLanguage: Sendable, Hashable, Identifiable {
  /// A BCP 47 identifier ("en-US", "fr-FR").
  public var id: String
  /// As the person reads it ("English (United States)").
  public var name: String

  public init(id: String, name: String) {
    self.id = id
    self.name = name
  }
}

/// What Apple's recognizer offers on this Mac.
public struct AppleSpeechState: Sendable, Equatable {
  public var languages: [VoiceLanguage]
  /// Why it cannot run, when it cannot (no supported locale, the framework missing).
  public var unavailableReason: String?

  public init(languages: [VoiceLanguage], unavailableReason: String? = nil) {
    self.languages = languages
    self.unavailableReason = unavailableReason
  }

  public var isAvailable: Bool { unavailableReason == nil && !languages.isEmpty }
}

/// One dictation asked of the provider.
public struct DictationRequest: Sendable, Equatable {
  public var engine: VoiceEngineKind
  /// Contextual strings for Apple's recognizer; Parakeet takes none and is given none.
  public var hints: [String]
  /// Apple's language (BCP 47); nil for the system's.
  public var language: String?

  public init(engine: VoiceEngineKind, hints: [String] = [], language: String? = nil) {
    self.engine = engine
    self.hints = engine == .apple ? hints : []
    self.language = language
  }
}

/// Why a dictation could not start or finish.
public enum VoiceEngineError: Error, Sendable, Equatable {
  /// Voice is off in this build (`VoiceAvailability.unavailable`).
  case unavailable(String)
  /// The microphone permission was refused.
  case microphoneDenied
  /// Parakeet's folder is gone or failed to load: the controller falls back to Apple.
  case modelUnavailable(String)
  /// Anything the recognizer reported, its text surfaced rather than turned into silence.
  case recognition(String)
  /// The start was ended before the microphone opened (`cancelPendingStart`).
  case cancelled

  public var message: String {
    switch self {
    case .unavailable(let reason): reason
    case .microphoneDenied:
      "Drakar may not use the microphone. Allow it in System Settings › Privacy & Security › Microphone."
    case .modelUnavailable(let reason): reason
    case .recognition(let reason): reason
    case .cancelled: "Dictation stopped before the microphone opened."
    }
  }
}

/// One dictation under way: the microphone running and the recognizer hearing it.
public protocol DictationHandle: AnyObject, Sendable {
  /// The words heard so far, the whole of them each time (each replaces the last). Finishes
  /// once the dictation is finished or cancelled.
  var partials: AsyncStream<String> { get }
  /// A pause after speech, as the kit's `SilenceDetector` hears it: ends a dictation started
  /// from the menu with no key held.
  var pauses: AsyncStream<Void> { get }
  /// Stops the microphone and keeps what was heard. Idempotent.
  func stopCapture() async
  /// The final recognition of what was heard; call after `stopCapture`.
  func finish() async throws -> String
  /// Stops the microphone and drops everything. Idempotent; safe after `finish`.
  func cancel() async
}

/// The speech kit behind Drakar's voice: availability, the engines' state, their models, and
/// dictations. Observable in practice (the implementations are `@Observable`), so Settings
/// redraws as a download moves.
@MainActor public protocol VoiceEngineProvider: AnyObject {
  var availability: VoiceAvailability { get }
  var parakeet: ParakeetState { get }
  var apple: AppleSpeechState { get }

  /// Reads the disk again: another app may have installed or removed Parakeet. Called when
  /// Drakar becomes active and before each dictation.
  func refresh() async

  /// Whether a downloaded model goes to the store other apps share (Cadence's), rather than a
  /// folder of Drakar's own: a build whose signature lacks the app group keeps its own.
  var sharesModels: Bool { get }

  /// Parakeet's engine is loading (its first compile takes about 13 s), as Settings says.
  var isPreparingParakeet: Bool { get }

  /// Keeps `engine` ready while dictation is on, so the key does not wait on a model compile;
  /// Apple's recognizer only when its assets are already on this Mac, never downloading them
  /// before a dictation asks. Nil lets a loaded engine go. `language` is Apple's (BCP 47), nil for the
  /// system's.
  func keepWarm(_ engine: VoiceEngineKind?, language: String?)

  /// Opens the microphone and starts recognizing. Throws `VoiceEngineError.modelUnavailable`
  /// when Parakeet cannot load, which the caller answers by trying Apple.
  func startDictation(_ request: DictationRequest) async throws -> any DictationHandle

  /// A `startDictation` still under way (a permission prompt up, a model loading) opens no
  /// microphone and throws, rather than opening one only for the caller to close it.
  func cancelPendingStart()

  /// Downloads the pinned Parakeet into the managed store; `parakeet` reports the progress.
  func downloadParakeet() async throws
  func cancelParakeetDownload()
  /// What removing Parakeet would take from other apps ("Cadence and Pochette use this
  /// model too."); nil when no other app claims it.
  func parakeetRemovalWarning() -> String?
  /// Removes Parakeet from the managed store, every revision. Never FluidAudio's folder.
  func removeParakeet() async throws
}

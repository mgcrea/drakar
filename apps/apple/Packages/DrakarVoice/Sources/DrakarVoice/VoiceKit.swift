internal import AVFoundation
internal import AppleSpeech
internal import AudioModels
internal import FluidAudioEngines
import Foundation
import Observation
internal import Speech
internal import SpeechTranscription
internal import VoiceIO

/// Where the models Drakar downloads live (docs/voice.md, "Where models live").
public enum VoiceModelStorage: Sendable, Equatable {
  /// `<group container>/Models`, the store Cadence, Pochette and Pupitre share, taking over at
  /// launch what was downloaded into `applicationSupport(legacyFolder)`. Only for a build whose
  /// signature and embedded profile grant the group: on macOS 15 and later, touching a group
  /// container the app is not authorized for asks the person.
  case appGroup(id: String, appName: String, legacyFolder: String)
  /// `~/Library/Application Support/<folder>/Models`, Drakar's own.
  case applicationSupport(folder: String)
  /// `<root>`, Drakar's own: for tests.
  case folder(URL)
}

/// Where Parakeet is, as Settings shows it.
public enum VoiceParakeetStatus: Sendable, Equatable {
  case notInstalled
  /// A copy in FluidAudio's own folder whose files matched the pinned entry: read, never
  /// written or removed.
  case foundInFluidAudioFolder
  /// The pinned revision, ready, in the managed store.
  case installed
  /// 0...1.
  case downloading(progress: Double)
  case failed(String)
}

/// The two recognizers.
public enum VoiceRecognizer: Sendable, Equatable {
  case parakeet
  case apple
}

/// Why a dictation did not start or finish. The microphone's cases carry no words: the app says
/// them. The rest carry the kit's, which name no app.
public enum VoiceKitError: Error, Sendable, Equatable {
  /// The person refused the microphone, now or before.
  case microphoneDenied
  /// No input device, or one with no channels.
  case noMicrophone
  /// Another app or a call holds the microphone.
  case microphoneBusy
  /// The microphone's audio cannot be converted to what the recognizer takes. Its format, as
  /// the kit describes it ("48000 Hz, 2 ch, Float32").
  case unsupportedMicrophone(String)
  /// Parakeet's folder is gone, incomplete, or did not load: Apple can stand in.
  case parakeetUnavailable(String)
  /// The recognizer failed while it listened or on the final pass.
  case recognition(String)
  /// Stopped before it was open (`cancelPendingStart`).
  case cancelled
}

/// A language Apple's dictation offers.
public struct VoiceKitLanguage: Sendable, Hashable {
  /// The base language, lowercase ("en", "fr").
  public let code: String
  /// In the current locale ("French").
  public let name: String
}

/// Drakar's speech kit: Parakeet's model and engine, Apple's languages, and dictations. One per
/// app, on the main actor; nothing touches the disk until the first `refresh`.
@MainActor @Observable
public final class VoiceKit {
  /// The model Drakar dictates with: Parakeet TDT v3, 8-bit encoder.
  nonisolated static var entry: ModelEntry { .parakeetV3 }

  /// Apple's languages, nil until the first `refresh` reads them.
  public private(set) var appleLanguages: [VoiceKitLanguage]?
  /// Parakeet's engine is compiling for the Neural Engine (about 13 s the first time on a Mac).
  public private(set) var isPreparingParakeet = false

  private var store: ModelStore?
  /// FluidAudio's folder, when its Parakeet matched the pinned entry at the last look.
  private var fluidAudioRoot: URL?

  @ObservationIgnored private let storage: VoiceModelStorage
  @ObservationIgnored private let fluidAudioFolder: URL
  @ObservationIgnored private let hashCacheFile: URL
  @ObservationIgnored private var verification: Task<URL?, Never>?
  /// The engine dictation uses, its own (a loaded engine serves one transcription at a time),
  /// the root it was made from, and its load.
  @ObservationIgnored private var engine: ParakeetEngine?
  @ObservationIgnored private var engineRoot: URL?
  @ObservationIgnored private var loading: Task<Void, any Error>?
  /// A root whose Parakeet did not load, and why: not tried again until the root changes, so a
  /// broken copy costs one failed compile rather than one per dictation.
  @ObservationIgnored private var failedLoad: (root: URL, reason: String)?
  @ObservationIgnored private var warm: VoiceRecognizer?
  /// The language Apple's recognizer was warmed for ("" for the system's), so becoming active
  /// again does not warm it twice; cleared when its assets turned out not to be installed.
  @ObservationIgnored private var appleWarmedFor: String?
  @ObservationIgnored private var startGeneration = 0
  @ObservationIgnored private var pendingCapture: DictationCapture?

  /// `hashCacheFile` keeps the SHA-256s of FluidAudio's folder between launches (JSON);
  /// `fluidAudioFolder` is where other FluidAudio tools put their models.
  public init(
    storage: VoiceModelStorage, hashCacheFile: URL,
    fluidAudioFolder: URL = URL.applicationSupportDirectory.appending(
      path: "FluidAudio/Models", directoryHint: .isDirectory)
  ) {
    self.storage = storage
    self.hashCacheFile = hashCacheFile
    self.fluidAudioFolder = fluidAudioFolder
  }

  // MARK: - Parakeet's state

  public var parakeet: VoiceParakeetStatus {
    let state = store?.state(of: Self.entry)
    switch state {
    case .downloading(let received, let total)?:
      return .downloading(progress: total > 0 ? min(1, Double(received) / Double(total)) : 0)
    case .compiling?:
      return .downloading(progress: 1)
    case .ready?:
      return .installed
    default:
      break
    }
    if fluidAudioRoot != nil { return .foundInFluidAudioFolder }
    if case .failed(let message)? = state { return .failed(message) }
    return .notInstalled
  }

  /// The models root Parakeet loads from: the managed store's pinned revision (only `.ready`:
  /// an `.outdated` one another app still claims is not used), else FluidAudio's folder.
  private var parakeetRoot: URL? {
    if case .ready(let url)? = store?.state(of: Self.entry) { return url }
    return fluidAudioRoot
  }

  /// What Remove would take from other apps, in the kit's words; nil when none uses it.
  public var removalWarning: String? {
    modelStore().removalWarning(for: Self.entry)
  }

  /// Reads the disk again (another app may have installed or removed Parakeet), drops an engine
  /// whose folder changed, and reads Apple's languages the first time.
  public func refresh() async {
    let store = modelStore()
    store.refresh()
    if case .ready? = store.state(of: Self.entry) {
      // The managed copy wins; FluidAudio's folder is not looked at.
    } else {
      fluidAudioRoot = await verifiedFluidAudioRoot()
    }
    reconcileEngine()
    if appleLanguages == nil {
      appleLanguages = Self.languages(await AppleDictationRecognizer.supportedLanguages())
    }
  }

  /// Downloads Parakeet into the managed store; `parakeet` reports the progress and any failure.
  public func download() async {
    failedLoad = nil
    await modelStore().install(Self.entry).value
    await refresh()
  }

  public func cancelDownload() {
    store?.cancel(Self.entry)
  }

  /// Removes Parakeet from the managed store, every revision, for every app. Never FluidAudio's
  /// folder.
  public func remove() async {
    modelStore().uninstall(Self.entry)
    failedLoad = nil
    await refresh()
  }

  /// Keeps `recognizer` ready while dictation is on: Parakeet loaded in the background when it
  /// is usable; Apple's recognizer only when its assets for `language` are already on this Mac.
  /// Warming Apple's asks for its assets, and macOS downloads missing ones, which the network
  /// claim allows only when the person dictates with it: so a language whose assets are not
  /// installed waits for the first dictation. Nil lets the engine go.
  public func keepWarm(_ recognizer: VoiceRecognizer?, language: String? = nil) {
    warm = recognizer
    switch recognizer {
    case .parakeet?:
      appleWarmedFor = nil
      if parakeetRoot != nil { _ = try? loadedEngine() }
    case .apple?:
      dropEngine()
      // Once per language: called again each time Drakar becomes active.
      let key = language ?? ""
      guard appleWarmedFor != key else { return }
      appleWarmedFor = key
      Task { [weak self] in
        guard await Self.appleAssetsInstalled(language: language) else {
          // Asked again next time Drakar becomes active: a dictation may have installed them.
          if self?.appleWarmedFor == key { self?.appleWarmedFor = nil }
          return
        }
        try? await AppleDictationRecognizer(language: language.map { LanguageCode($0) }).warmUp()
      }
    case nil:
      appleWarmedFor = nil
      dropEngine()
    }
  }

  /// Whether Apple's dictation assets for `language` (nil for the Mac's) are installed, asked
  /// of `AssetInventory` without requesting anything. The locale is the one
  /// `AppleDictationRecognizer` would dictate in, found the same way (`AppleSpeechEngine`'s
  /// `requestedLocale` and `resolve`, internal to the kit), and the transcriber made with the
  /// same options, so "installed" here means its warm-up downloads nothing. Any doubt answers
  /// false: the cost is a slower first dictation, never a download nobody asked for.
  nonisolated static func appleAssetsInstalled(language: String?) async -> Bool {
    let supported = await DictationTranscriber.supportedLocales
    guard let locale = appleLocale(for: language, current: .current, among: supported) else {
      return false
    }
    let transcriber = DictationTranscriber(
      locale: locale,
      contentHints: [.shortForm],
      transcriptionOptions: [.punctuation],
      reportingOptions: [.volatileResults, .frequentFinalization],
      attributeOptions: []
    )
    return await AssetInventory.status(forModules: [transcriber]) == .installed
  }

  /// The locale Apple's dictation runs in for `language`: the Mac's own when it speaks that
  /// language (or none is given), else the language bare; then the offered locale of the same
  /// variety, else the language in its home region or any of it, else English the same way.
  nonisolated static func appleLocale(
    for language: String?, current: Locale, among supported: [Locale]
  ) -> Locale? {
    let requested: Locale
    if let language, current.language.languageCode?.identifier != language {
      requested = Locale(identifier: language)
    } else {
      requested = current
    }
    func script(_ language: Locale.Language) -> Locale.Script? {
      language.script ?? Locale.Language(identifier: language.maximalIdentifier).script
    }
    if let exact = supported.first(where: {
      $0.language.languageCode == requested.language.languageCode
        && $0.language.region == requested.language.region
        && script($0.language) == script(requested.language)
    }) {
      return exact
    }
    func closest(to language: Locale.Language) -> Locale? {
      guard let code = language.languageCode else { return nil }
      let same = supported.filter { $0.language.languageCode == code }
      let home = Locale.Language(
        identifier: Locale.Language(identifier: code.identifier).maximalIdentifier
      ).region
      return same.first { $0.region == home } ?? same.first
    }
    return closest(to: requested.language) ?? closest(to: Locale.Language(identifier: "en"))
  }

  // MARK: - Dictation

  /// Opens the microphone and starts recognizing. Apple gets `hints` as contextual strings and
  /// dictates in `language` (nil for the system's); Parakeet takes neither and detects the
  /// language. Throws `VoiceKitError`.
  public func startDictation(
    _ recognizer: VoiceRecognizer, hints: [String] = [], language: String? = nil
  ) async throws -> VoiceDictation {
    startGeneration += 1
    let generation = startGeneration
    let dictationRecognizer: any DictationRecognizer
    switch recognizer {
    case .parakeet:
      let (engine, loading) = try loadedEngine()
      if DictationCapture.microphoneStatus.isRefused { throw VoiceKitError.microphoneDenied }
      do {
        try await loading.value
      } catch {
        // A start cancelled while Parakeet loaded says so, rather than "unavailable", which
        // the caller would answer by opening Apple's microphone for nobody.
        guard generation == startGeneration else { throw VoiceKitError.cancelled }
        throw VoiceKitError.parakeetUnavailable(Self.describe(error))
      }
      guard generation == startGeneration else { throw VoiceKitError.cancelled }
      dictationRecognizer = ParakeetDictationRecognizer(engine: engine)
    case .apple:
      if DictationCapture.microphoneStatus.isRefused { throw VoiceKitError.microphoneDenied }
      dictationRecognizer = AppleDictationRecognizer(
        language: language.map { LanguageCode($0) }, contextualStrings: hints)
    }
    let live: LiveDictation
    do {
      live = try await dictationRecognizer.start()
    } catch {
      guard generation == startGeneration else { throw VoiceKitError.cancelled }
      throw Self.reported(error, recognizer: recognizer)
    }
    guard generation == startGeneration else {
      await live.cancel()
      throw VoiceKitError.cancelled
    }
    let capture = DictationCapture()
    pendingCapture = capture
    let dictation = VoiceDictation(live: live, capture: capture)
    defer { if pendingCapture === capture { pendingCapture = nil } }
    do {
      try await capture.start(format: live.format, feed: live.feed) { [weak dictation] level in
        dictation?.heard(level: level)
      }
    } catch {
      await live.cancel()
      throw Self.reported(error, recognizer: recognizer)
    }
    guard generation == startGeneration else {
      await dictation.cancel()
      throw VoiceKitError.cancelled
    }
    return dictation
  }

  /// A start still under way (a permission prompt up, a model loading) opens nothing: the
  /// microphone, if it was about to open, stays shut, and the start throws `.cancelled`.
  public func cancelPendingStart() {
    startGeneration += 1
    pendingCapture?.stop()
    pendingCapture = nil
  }

  // MARK: - The store

  private func modelStore() -> ModelStore {
    if let store { return store }
    let locations: ModelLocations
    switch storage {
    case .appGroup(let id, let appName, let legacyFolder):
      locations = .appGroup(id, appName: appName, migratingFrom: legacyFolder)
    case .applicationSupport(let folder):
      locations = .applicationSupport(folder)
    case .folder(let root):
      locations = ModelLocations(root: root)
    }
    // Parakeet through the kit's own hardened fetcher, never FluidAudio's downloader, and no
    // fallback: no other FluidAudio model is downloadable from Drakar.
    let installer = ModelInstaller(
      locations: locations, sdkFetchers: [FluidAudioFetcher.sdk: ParakeetFileFetcher()])
    let made = ModelStore(
      installer: installer, registry: [Self.entry],
      defaultIDs: [.transcribe: Self.entry.id], defaultsPrefix: "drakar.voiceModel")
    store = made
    return made
  }

  // MARK: - FluidAudio's folder

  /// FluidAudio's folder when its Parakeet matches the pinned entry, checked off the main
  /// actor; the hashes are remembered on disk by size and date, so a check with the files
  /// unchanged reads their attributes alone.
  private func verifiedFluidAudioRoot() async -> URL? {
    if let verification { return await verification.value }
    let folder = fluidAudioFolder
    let cacheFile = hashCacheFile
    let task = Task.detached(priority: .utility) { () -> URL? in
      var cache = Self.loadCache(cacheFile)
      let before = cache
      let root = FluidAudioFolder.verifiedRoot(for: Self.entry, in: folder, cache: &cache)
      if cache != before { Self.save(cache, to: cacheFile) }
      return root
    }
    verification = task
    let root = await task.value
    verification = nil
    return root
  }

  nonisolated private static func loadCache(_ file: URL) -> FileHashCache {
    guard let data = try? Data(contentsOf: file),
      let cache = try? JSONDecoder().decode(FileHashCache.self, from: data)
    else { return FileHashCache() }
    return cache
  }

  nonisolated private static func save(_ cache: FileHashCache, to file: URL) {
    guard let data = try? JSONEncoder().encode(cache) else { return }
    try? FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: file, options: .atomic)
  }

  // MARK: - The engine

  /// The engine for the current root, its load started; throws `.parakeetUnavailable` when
  /// there is no root or it failed to load before.
  private func loadedEngine() throws -> (ParakeetEngine, Task<Void, any Error>) {
    guard let root = parakeetRoot else {
      throw VoiceKitError.parakeetUnavailable(
        "\(Self.entry.displayName) isn't installed, or some of its files are missing.")
    }
    if let failedLoad, failedLoad.root == root {
      throw VoiceKitError.parakeetUnavailable(failedLoad.reason)
    }
    if let engine, let loading, engineRoot == root { return (engine, loading) }
    let made: ParakeetEngine
    do {
      made = try ParakeetEngine(entry: Self.entry, folder: root)
    } catch {
      throw VoiceKitError.parakeetUnavailable(Self.describe(error))
    }
    let load = Task { try await made.prepare() }
    engine = made
    engineRoot = root
    loading = load
    isPreparingParakeet = true
    Task { [weak self] in
      let result = await load.result
      guard let self, self.loading == load else { return }
      self.isPreparingParakeet = false
      if case .failure(let error) = result {
        self.failedLoad = (root, Self.describe(error))
        self.dropEngine()
      }
    }
    return (made, load)
  }

  /// Drops an engine made from a folder that is no longer the one to load, and warms the new
  /// one when dictation is on.
  private func reconcileEngine() {
    let root = parakeetRoot
    if let engineRoot, engineRoot != root { dropEngine() }
    if let failedLoad, failedLoad.root != root { self.failedLoad = nil }
    if warm == .parakeet, engine == nil, root != nil { _ = try? loadedEngine() }
  }

  private func dropEngine() {
    engine = nil
    engineRoot = nil
    loading = nil
    isPreparingParakeet = false
  }

  // MARK: - Words

  nonisolated private static func languages(_ codes: Set<LanguageCode>) -> [VoiceKitLanguage] {
    codes.map { VoiceKitLanguage(code: $0.rawValue, name: $0.displayName) }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  nonisolated static func describe(_ error: any Error) -> String {
    (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
  }

  /// The kit's errors as `VoiceKitError`: the microphone's by case, a Parakeet that cannot load
  /// as `.parakeetUnavailable` so Apple can stand in, the rest in the kit's words.
  nonisolated static func reported(_ error: any Error, recognizer: VoiceRecognizer)
    -> VoiceKitError
  {
    switch error {
    case let error as VoiceKitError: return error
    case is CancellationError: return .cancelled
    case let failure as UnsupportedAudioConversion:
      return .unsupportedMicrophone(failure.input)
    case let failure as DictationCapture.Failure:
      switch failure {
      case .microphoneDenied: return .microphoneDenied
      case .noMicrophone: return .noMicrophone
      case .microphoneBusy, .microphoneInBackground: return .microphoneBusy
      }
    case let failure as DictationError:
      switch failure {
      case .modelMissing, .modelFailedToLoad:
        return recognizer == .parakeet
          ? .parakeetUnavailable(describe(failure)) : .recognition(describe(failure))
      default:
        return .recognition(describe(failure))
      }
    default:
      return .recognition(describe(error))
    }
  }
}

extension AVAuthorizationStatus {
  /// Refused before: asking again shows no prompt.
  fileprivate var isRefused: Bool { self == .denied || self == .restricted }
}

/// One dictation: the microphone open and the recognizer hearing it.
@MainActor
public final class VoiceDictation {
  /// Every revision of the words so far, each replacing the last. Ends once finished or
  /// cancelled.
  public nonisolated let partials: AsyncStream<String>
  /// A pause after speech, heard from the microphone's level (the kit's `SilenceDetector`).
  public nonisolated let pauses: AsyncStream<Void>

  private let live: LiveDictation
  private let capture: DictationCapture
  private let pauseOutput: AsyncStream<Void>.Continuation
  private var detector = SilenceDetector()
  private let began = ContinuousClock.now
  private var paused = false
  private var captureStopped = false
  private var ended = false

  init(live: LiveDictation, capture: DictationCapture) {
    self.live = live
    self.capture = capture
    partials = live.partials
    (pauses, pauseOutput) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  func heard(level: Float) {
    guard !captureStopped else { return }
    let elapsed = ContinuousClock.now - began
    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    switch detector.feed(level: level, at: seconds) {
    case .ended:
      if !paused {
        paused = true
        pauseOutput.yield()
      }
    case .listening:
      paused = false
    case .gaveUp, .limitReached:
      break
    }
  }

  /// Stops the microphone and keeps what was heard. Idempotent.
  public func stopCapture() {
    guard !captureStopped else { return }
    captureStopped = true
    capture.stop()
  }

  /// The final recognition; stops the microphone first if it still runs. Throws `VoiceKitError`.
  public func finish() async throws -> String {
    stopCapture()
    guard !ended else { return "" }
    ended = true
    pauseOutput.finish()
    do {
      return try await live.finish()
    } catch {
      throw VoiceKit.reported(error, recognizer: .apple)
    }
  }

  /// Stops the microphone and drops everything. Idempotent; safe after `finish`.
  public func cancel() async {
    stopCapture()
    guard !ended else { return }
    ended = true
    pauseOutput.finish()
    await live.cancel()
  }
}

import Foundation
import Observation

/// What a fake dictation hears: partials at an interval, then a final text.
public struct FakeDictationScript: Sendable, Equatable {
  public var partials: [String]
  /// What `finish` returns; the last partial when nil.
  public var final: String?
  public var interval: Duration
  /// Whether a pause is heard after the last partial.
  public var pausesAfterSpeech: Bool

  public init(
    partials: [String], final: String? = nil, interval: Duration = .milliseconds(400),
    pausesAfterSpeech: Bool = true
  ) {
    self.partials = partials
    self.final = final
    self.interval = interval
    self.pausesAfterSpeech = pausesAfterSpeech
  }

  /// A few words, for tests that need some.
  public static let sample = FakeDictationScript(
    partials: ["This", "This is", "This is a fake", "This is a fake dictation"])
}

/// The speech kit's stand-in for tests: no microphone, no model, a script for what is heard.
/// The tests read `events` to check the order things happened in (the microphone stopped
/// before the final recognition).
@MainActor @Observable
public final class FakeVoiceEngineProvider: VoiceEngineProvider {
  public enum Event: Sendable, Equatable {
    case refreshed
    case started(VoiceEngineKind, hints: [String])
    case captureStopped
    case finished
    case cancelled
    case warm(VoiceEngineKind?)
    case pendingStartCancelled
  }

  public var availability: VoiceAvailability
  public var parakeet: ParakeetState
  public var apple: AppleSpeechState
  public var script: FakeDictationScript
  /// Parakeet throws `modelUnavailable` on start, as a folder gone since the last refresh does.
  public var parakeetFailsToLoad = false
  public var isPreparingParakeet = false
  public var sharesModels = true
  /// How long `startDictation` takes, as a microphone permission prompt or a model load does.
  public var startDelay: Duration = .zero
  /// The next Parakeet start waits, as a model still compiling does, until
  /// `releaseHeldStart(failing:)`. A cancel does not end the wait: the kit's load runs on.
  public var holdsNextParakeetStart = false
  /// A Parakeet start is waiting on `releaseHeldStart`.
  public var isHoldingStart: Bool { held != nil }
  @ObservationIgnored private var held: CheckedContinuation<Bool, Never>?
  /// The name of another app that claims Parakeet, for the removal warning.
  public var otherClaimants: [String] = []
  /// What happened, in order, written as it happens from any thread.
  public var events: [Event] { log.events }
  @ObservationIgnored private let log = FakeVoiceLog()
  /// The handles given out, newest last.
  @ObservationIgnored public private(set) var handles: [FakeDictationHandle] = []
  @ObservationIgnored private var download: Task<Void, Never>?

  public init(
    availability: VoiceAvailability = .available, parakeet: ParakeetState = .notInstalled,
    apple: AppleSpeechState = AppleSpeechState(languages: [
      VoiceLanguage(id: "en-US", name: "English (United States)"),
      VoiceLanguage(id: "fr-FR", name: "French (France)"),
    ]),
    script: FakeDictationScript = .sample
  ) {
    self.availability = availability
    self.parakeet = parakeet
    self.apple = apple
    self.script = script
  }

  public func refresh() async { log.append(.refreshed) }

  public func keepWarm(_ engine: VoiceEngineKind?, language: String?) {
    log.append(.warm(engine))
  }

  public func cancelPendingStart() { log.append(.pendingStartCancelled) }

  public func startDictation(_ request: DictationRequest) async throws -> any DictationHandle {
    if case .unavailable(let reason) = availability { throw VoiceEngineError.unavailable(reason) }
    if startDelay > .zero { try? await Task.sleep(for: startDelay) }
    if request.engine == .parakeet, holdsNextParakeetStart {
      holdsNextParakeetStart = false
      let fails = await withCheckedContinuation { held = $0 }
      if fails { throw VoiceEngineError.modelUnavailable("Parakeet's model could not be loaded.") }
    }
    if request.engine == .parakeet, parakeetFailsToLoad || !parakeet.isUsable {
      throw VoiceEngineError.modelUnavailable("Parakeet's model could not be loaded.")
    }
    log.append(.started(request.engine, hints: request.hints))
    let log = log
    let handle = FakeDictationHandle(script: script) { log.append($0) }
    handles.append(handle)
    return handle
  }

  /// Ends the held Parakeet start: loaded, or failing as a broken model does.
  public func releaseHeldStart(failing: Bool) {
    let waiting = held
    held = nil
    waiting?.resume(returning: failing)
  }

  public func downloadParakeet() async throws {
    download?.cancel()
    parakeet = .downloading(progress: 0)
    let task = Task { @MainActor [weak self] in
      for step in 1...10 {
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        self?.parakeet = .downloading(progress: Double(step) / 10)
      }
      self?.parakeet = .installed
    }
    download = task
    await task.value
  }

  public func cancelParakeetDownload() {
    download?.cancel()
    download = nil
    if case .downloading = parakeet { parakeet = .notInstalled }
  }

  public func parakeetRemovalWarning() -> String? {
    guard !otherClaimants.isEmpty else { return nil }
    return ListFormatter.localizedString(byJoining: otherClaimants)
      + " also use this model. Removing it removes it for them too."
  }

  public func removeParakeet() async throws {
    guard parakeet.isRemovable else { return }
    parakeet = .notInstalled
  }
}

final class FakeVoiceLog: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [FakeVoiceEngineProvider.Event] = []

  var events: [FakeVoiceEngineProvider.Event] { lock.withLock { stored } }

  func append(_ event: FakeVoiceEngineProvider.Event) { lock.withLock { stored.append(event) } }
}

/// A scripted dictation. The partials play out once `partials` is iterated.
public final class FakeDictationHandle: DictationHandle, @unchecked Sendable {
  public let partials: AsyncStream<String>
  public let pauses: AsyncStream<Void>
  private let partialsContinuation: AsyncStream<String>.Continuation
  private let pausesContinuation: AsyncStream<Void>.Continuation
  private let script: FakeDictationScript
  private let report: @Sendable (FakeVoiceEngineProvider.Event) -> Void
  private let lock = NSLock()
  private var heard = ""
  private var captureStopped = false
  private var ended = false
  private var player: Task<Void, Never>?

  init(
    script: FakeDictationScript,
    report: @escaping @Sendable (FakeVoiceEngineProvider.Event) -> Void
  ) {
    self.script = script
    self.report = report
    (partials, partialsContinuation) = AsyncStream.makeStream()
    (pauses, pausesContinuation) = AsyncStream.makeStream()
    player = Task { [weak self] in await self?.play() }
  }

  /// Whether the microphone was stopped (by `stopCapture` or `cancel`).
  public var isCaptureStopped: Bool { lock.withLock { captureStopped } }
  public var isEnded: Bool { lock.withLock { ended } }

  /// Sends `text` as the next partial now, past the script: for tests that drive it by hand.
  public func hear(_ text: String) {
    lock.withLock { heard = text }
    partialsContinuation.yield(text)
  }

  /// Sends a pause now.
  public func pause() { pausesContinuation.yield() }

  private func play() async {
    for partial in script.partials {
      try? await Task.sleep(for: script.interval)
      guard !Task.isCancelled, !isCaptureStopped else { return }
      hear(partial)
    }
    if script.pausesAfterSpeech, !script.partials.isEmpty, !isCaptureStopped {
      try? await Task.sleep(for: script.interval)
      if !Task.isCancelled { pause() }
    }
  }

  public func stopCapture() async {
    let first = lock.withLock {
      defer { captureStopped = true }
      return !captureStopped
    }
    guard first else { return }
    player?.cancel()
    report(.captureStopped)
  }

  public func finish() async throws -> String {
    await stopCapture()
    let text = lock.withLock {
      ended = true
      return script.final ?? (heard.isEmpty ? script.partials.last ?? "" : heard)
    }
    report(.finished)
    partialsContinuation.finish()
    pausesContinuation.finish()
    return text
  }

  public func cancel() async {
    let wasEnded = lock.withLock {
      defer {
        ended = true
        captureStopped = true
      }
      return ended
    }
    player?.cancel()
    partialsContinuation.finish()
    pausesContinuation.finish()
    if !wasEnded { report(.cancelled) }
  }
}

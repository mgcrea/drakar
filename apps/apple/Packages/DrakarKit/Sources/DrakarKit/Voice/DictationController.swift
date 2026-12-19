import Foundation
import Observation

/// Where one dictation's words go, fixed when talking begins (docs/voice.md, "In Drakar").
public struct DictationTarget: Sendable, Equatable {
  public enum Destination: Sendable, Equatable {
    /// The session's composer draft, at this caret (UTF-16; nil for the end), replacing the
    /// `selected` UTF-16 units after it, as typing replaces a selection.
    case composer(caret: Int?, selected: Int = 0)
    /// A question card: the request waiting (nil for an earlier question, whose process is
    /// gone) and the tool call it is drawn for.
    case question(requestID: String?, callID: String?)
    /// A permission prompt, which voice can only deny.
    case permission(requestID: String)
  }

  /// The tab's session (`ProjectSession.id`).
  public var session: UUID
  public var destination: Destination

  public init(session: UUID, destination: Destination) {
    self.session = session
    self.destination = destination
  }

  public var isComposer: Bool {
    if case .composer = destination { true } else { false }
  }
}

/// How a dictation was started, which decides how it ends.
public enum DictationOrigin: Sendable, Equatable {
  /// The key held: ends on release.
  case pushToTalk
  /// The menu item, no key held: ends at a pause, on the item again, or at the time limit.
  case menu
}

/// Why a dictation was dropped with nothing placed.
public enum DictationCancelReason: Sendable, Equatable {
  case escape
  case appResignedActive
  case targetGone
  case windowClosed
  case sheetOpened
  /// The window the push-to-talk key went down in stopped being key: its key-up goes elsewhere.
  case keyWindowResigned
  /// The draft changed under the live words: the person typed, or another quote went in.
  case draftEdited
  case voiceTurnedOff
}

/// How the last dictation ended.
public enum DictationEnd: Sendable, Equatable {
  /// Its words went where they were bound: the draft, a card, a denial.
  case placed
  /// Words were heard that the target does not take (anything but "deny" on a permission,
  /// unmatched words on a card with no Other), or the card was answered or replaced since.
  case dropped
  case nothingHeard
  case cancelled(DictationCancelReason)
  case failed(String)
}

/// What the app answers for the controller: where the targets are, and how words reach them.
@MainActor public protocol DictationSink: AnyObject {
  /// Whether `target` is still there: its tab open, and for a card or a prompt, still the
  /// request shown when talking began.
  func isAlive(_ target: DictationTarget) -> Bool
  /// The session's composer draft; nil when the session is gone.
  func draft(of session: UUID) -> String?
  /// Writes the draft and puts the caret at `caret` (UTF-16).
  func setDraft(_ text: String, caret: Int, of session: UUID)
  /// Sends the composer's draft as Return would.
  func submit(_ session: UUID)
  /// Fills the card with `words` when it is still the one bound; whether it did.
  func fillCard(_ target: DictationTarget, words: String) -> Bool
  /// Denies the prompt when it is still the one bound; whether it did.
  func deny(_ target: DictationTarget) -> Bool
  /// The final words are in the draft: `original` was the draft when talking began, `placed`
  /// is it now. One change for Undo to take back.
  func didPlace(_ placed: String, replacing original: String, of session: UUID)
}

extension DictationSink {
  public func didPlace(_ placed: String, replacing original: String, of session: UUID) {}
}

/// The settings a dictation reads as it starts.
public struct VoicePreferences: Sendable, Equatable {
  public var isEnabled: Bool
  /// Apple's recognizer even when Parakeet is installed, for its hints.
  public var prefersApple: Bool
  /// Apple's language (BCP 47); nil for the system's.
  public var appleLanguage: String?
  /// The languages spoken (ISO 639-1), for the filler that is a word in some.
  public var languages: Set<String>

  public init(
    isEnabled: Bool = true, prefersApple: Bool = false, appleLanguage: String? = nil,
    languages: Set<String> = []
  ) {
    self.isEnabled = isEnabled
    self.prefersApple = prefersApple
    self.appleLanguage = appleLanguage
    self.languages = languages
  }
}

/// The project's words for one dictation.
public struct DictationContext: Sendable, Equatable {
  /// Apple's contextual strings (`VoiceHints.contextualStrings`).
  public var hints: [String]
  /// The session's slash commands and skills, by name, for `SpokenSlashCommand`.
  public var knownCommands: [String]

  public init(hints: [String] = [], knownCommands: [String] = []) {
    self.hints = hints
    self.knownCommands = knownCommands
  }
}

/// One dictation at a time: its target, its microphone's lifetime, its engine, and where its
/// words land. The rules, from docs/voice.md:
///
/// - The microphone runs only while a dictation does. `cancel` stops it at once; a finish stops
///   it before the final recognition is awaited, never after.
/// - A start that is cancelled while the provider is still opening the microphone (a permission
///   prompt, a model loading) starts nothing: the handle that comes back is cancelled.
/// - A composer dictation writes each partial over the last one's range in the draft; a cancel
///   puts the draft back as it was. A card or a prompt sees only the final words.
/// - A menu-started dictation ends at the first pause after speech, on the menu item again, or
///   at `menuLimit`.
/// - Parakeet when it is installed, Apple otherwise or when preferred; Parakeet failing to load
///   falls back to Apple for that dictation, unless the start was ended while it loaded.
@MainActor @Observable
public final class DictationController {
  public enum Phase: Sendable, Equatable {
    case idle
    /// Opening the microphone and loading the recognizer.
    case starting
    case listening
    /// The microphone stopped; the final recognition awaited.
    case finishing
  }

  public private(set) var phase: Phase = .idle
  public private(set) var target: DictationTarget?
  public private(set) var origin: DictationOrigin?
  public private(set) var engine: VoiceEngineKind?
  /// The words heard so far, fixed up.
  public private(set) var heard = ""
  /// Return was pressed with the key held: the draft is sent once placed.
  public private(set) var sendsOnRelease = false
  public private(set) var lastEnd: DictationEnd?
  /// What went wrong last, as the person reads it; cleared at the next start.
  public private(set) var lastError: String?

  public var isActive: Bool { phase != .idle }

  @ObservationIgnored public let provider: any VoiceEngineProvider
  @ObservationIgnored public weak var sink: (any DictationSink)?
  @ObservationIgnored public var preferences: () -> VoicePreferences
  @ObservationIgnored public let menuLimit: Duration
  @ObservationIgnored private let watchInterval: Duration

  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var handle: (any DictationHandle)?
  @ObservationIgnored private var insertion: LiveInsertion?
  /// The draft as this dictation last wrote it: anything else means someone else wrote.
  @ObservationIgnored private var lastWritten: String?
  @ObservationIgnored private var fixUp = SpokenFixUp(knownCommands: [])
  /// Released (or stopped from the menu) before the microphone was open.
  @ObservationIgnored private var started = ContinuousClock.now
  @ObservationIgnored private var watchers: [Task<Void, Never>] = []
  /// Microphones being closed in the background, each gone from here once closed.
  @ObservationIgnored private var cleanup: [Int: Task<Void, Never>] = [:]
  @ObservationIgnored private var cleanupSerial = 0
  /// Told each time a dictation ends, however it ends.
  @ObservationIgnored public var onEnd: ((DictationEnd) -> Void)?

  public init(
    provider: any VoiceEngineProvider, sink: (any DictationSink)? = nil,
    preferences: @escaping () -> VoicePreferences = { VoicePreferences() },
    menuLimit: Duration = .seconds(60), watchInterval: Duration = .milliseconds(250)
  ) {
    self.provider = provider
    self.sink = sink
    self.preferences = preferences
    self.menuLimit = menuLimit
    self.watchInterval = watchInterval
  }

  // MARK: - Engine

  /// The recognizer a dictation starts with: Parakeet when it is usable and Apple is not
  /// preferred, else Apple, else Parakeet when Apple has no language; nil for neither.
  public static func engine(
    parakeet: ParakeetState, apple: AppleSpeechState, prefersApple: Bool
  ) -> VoiceEngineKind? {
    if parakeet.isUsable, !prefersApple || !apple.isAvailable { return .parakeet }
    if apple.isAvailable { return .apple }
    return nil
  }

  public static let noEngineMessage =
    "No recognizer is ready. Download Parakeet in Settings › Voice, or choose a language Apple dictates in."

  // MARK: - Starting

  /// Starts dictating into `target`; false when it did not (voice off or unavailable, one
  /// already running, the target gone, the microphone refused). Returns once the microphone is
  /// open, or a release during the start has finished it.
  @discardableResult
  public func start(
    _ target: DictationTarget, origin: DictationOrigin, context: DictationContext = .init()
  ) async -> Bool {
    guard let entry = enter(target, origin: origin, context: context) else { return false }
    return await open(entry, context: context)
  }

  /// `start` for a key or a menu item: `.starting` before it returns, so a key-up, a cancel or
  /// the app resigning that arrives before the microphone opens finds the dictation there to
  /// end. Nil when it did not start; else the opening, true once the microphone is open.
  @discardableResult
  public func begin(
    _ target: DictationTarget, origin: DictationOrigin, context: DictationContext = .init()
  ) -> Task<Bool, Never>? {
    guard let entry = enter(target, origin: origin, context: context) else { return nil }
    return Task { await self.open(entry, context: context) }
  }

  /// The start's synchronous half: the checks, and `.starting` with the target bound.
  private func enter(
    _ target: DictationTarget, origin: DictationOrigin, context: DictationContext
  ) -> (generation: Int, preferences: VoicePreferences)? {
    let preferences = preferences()
    guard preferences.isEnabled, !isActive else { return nil }
    if let reason = provider.availability.reason {
      lastError = reason
      lastEnd = .failed(reason)
      return nil
    }
    guard let sink, sink.isAlive(target) else { return nil }

    generation += 1
    phase = .starting
    self.target = target
    self.origin = origin
    engine = nil
    heard = ""
    sendsOnRelease = false
    lastError = nil
    lastEnd = nil
    fixUp = SpokenFixUp(knownCommands: context.knownCommands, languages: preferences.languages)
    if case .composer(let caret, let selected) = target.destination,
      let draft = sink.draft(of: target.session)
    {
      insertion = LiveInsertion(draft: draft, caret: caret, selected: selected)
      lastWritten = draft
    } else {
      insertion = nil
      lastWritten = nil
    }
    return (generation, preferences)
  }

  /// The start's asynchronous half: the models read again, the recognizer chosen, the
  /// microphone opened, unless the start was ended meanwhile.
  private func open(
    _ entry: (generation: Int, preferences: VoicePreferences), context: DictationContext
  ) async -> Bool {
    let (current, preferences) = entry
    await provider.refresh()
    guard current == generation else { return false }
    guard
      let chosen = Self.engine(
        parakeet: provider.parakeet, apple: provider.apple, prefersApple: preferences.prefersApple)
    else {
      fail(Self.noEngineMessage)
      return false
    }

    let opened: any DictationHandle
    do {
      opened = try await open(
        chosen, context: context, language: preferences.appleLanguage, generation: current)
    } catch {
      guard current == generation else { return false }
      fail((error as? VoiceEngineError)?.message ?? error.localizedDescription)
      return false
    }
    // Cancelled while the microphone was opening: nothing starts.
    guard current == generation, phase == .starting else {
      closeInBackground(opened)
      return false
    }
    handle = opened
    phase = .listening
    self.started = .now
    watch(opened, generation: current)
    return true
  }

  /// Opens `engine`, Apple standing in for a Parakeet that cannot load, but only for the start
  /// that asked: one ended while Parakeet loaded (cancelled, or a newer one begun) opens no
  /// microphone, and its stand-in would.
  private func open(
    _ engine: VoiceEngineKind, context: DictationContext, language: String?, generation current: Int
  ) async throws -> any DictationHandle {
    do {
      self.engine = engine
      return try await provider.startDictation(
        DictationRequest(engine: engine, hints: context.hints, language: language))
    } catch VoiceEngineError.modelUnavailable(let reason) where engine == .parakeet {
      guard current == generation else { throw VoiceEngineError.cancelled }
      guard provider.apple.isAvailable else { throw VoiceEngineError.modelUnavailable(reason) }
      self.engine = .apple
      return try await provider.startDictation(
        DictationRequest(engine: .apple, hints: context.hints, language: language))
    }
  }

  // MARK: - Ending

  /// Return pressed with the push-to-talk key still held.
  public func markSendOnRelease() {
    guard isActive, origin == .pushToTalk, target?.isComposer == true else { return }
    sendsOnRelease = true
  }

  /// The push-to-talk key released. Before the microphone opened, nothing could have been
  /// heard: the start is dropped there and then, so the microphone never opens after the key is
  /// up.
  public func release() {
    guard isActive, origin == .pushToTalk else { return }
    if phase == .starting { return abandonStart() }
    finishLater(send: sendsOnRelease)
  }

  /// The menu item chosen again while its dictation runs.
  public func stopFromMenu() {
    guard isActive, origin == .menu else { return }
    if phase == .starting { return abandonStart() }
    finishLater(send: false)
  }

  /// Ends a start whose microphone has not opened: nothing was heard, nothing opens.
  private func abandonStart() {
    provider.cancelPendingStart()
    restoreDraft()
    end(.nothingHeard)
  }

  /// Finishes this dictation from a task, which does nothing if by then it has ended and
  /// another begun: the task must not stop or send the next one.
  private func finishLater(send: Bool) {
    let current = generation
    Task { [weak self] in
      guard let self, current == self.generation else { return }
      await self.finish(send: send)
    }
  }

  /// Stops the microphone, then awaits the final words and places them. Before the microphone
  /// opened, it drops the start: nothing was heard.
  public func finish(send: Bool = false) async {
    switch phase {
    case .idle, .finishing: return
    case .starting: return abandonStart()
    case .listening: break
    }
    guard let handle, let target else { return }
    let current = generation
    phase = .finishing
    stopWatching()
    // The microphone first: never open while the recognizer finishes.
    await handle.stopCapture()
    let text: String
    do {
      text = try await handle.finish()
    } catch {
      guard current == generation else { return }
      restoreDraft()
      fail((error as? VoiceEngineError)?.message ?? error.localizedDescription)
      return
    }
    guard current == generation else { return }
    guard let sink, sink.isAlive(target) else {
      end(.cancelled(.targetGone))
      return
    }
    // A permission prompt is matched on the words as heard: with a filler dropped, or "slash
    // deny" read as /deny, an utterance that was not a denial would become one.
    let words: String
    if case .permission = target.destination {
      words = text.trimmingCharacters(in: .whitespacesAndNewlines)
    } else {
      words = fixUp.apply(text)
    }
    end(place(words, in: target, sink: sink, send: send))
  }

  /// Drops the dictation: the microphone stopped, nothing placed, the draft as it was. Safe to
  /// call at any phase, and again.
  public func cancel(_ reason: DictationCancelReason) {
    guard isActive else { return }
    // A microphone still opening opens nothing.
    if phase == .starting { provider.cancelPendingStart() }
    if reason != .draftEdited { restoreDraft() }
    let dropped = handle
    stopWatching()
    end(.cancelled(reason))
    if let dropped { closeInBackground(dropped) }
  }

  /// Closes `handle` off the caller's path; the task leaves `cleanup` once it has.
  private func closeInBackground(_ handle: any DictationHandle) {
    cleanupSerial += 1
    let key = cleanupSerial
    cleanup[key] = Task { [weak self] in
      await handle.cancel()
      self?.cleanup[key] = nil
    }
  }

  /// How many microphones are still being closed in the background.
  public var closingInBackground: Int { cleanup.count }

  /// Waits for the microphones being closed in the background, for tests.
  public func settle() async {
    while let (key, task) = cleanup.first {
      await task.value
      cleanup[key] = nil
    }
  }

  // MARK: - Placing

  private func place(
    _ words: String, in target: DictationTarget, sink: any DictationSink, send: Bool
  ) -> DictationEnd {
    switch target.destination {
    case .composer:
      guard let insertion, let draft = sink.draft(of: target.session) else { return .dropped }
      guard draft == lastWritten else { return .cancelled(.draftEdited) }
      guard !words.isEmpty else {
        if draft != insertion.original {
          sink.setDraft(insertion.original, caret: insertion.caret, of: target.session)
        }
        return .nothingHeard
      }
      let placed = insertion.applying(words)
      sink.setDraft(placed.text, caret: placed.caret, of: target.session)
      lastWritten = placed.text
      sink.didPlace(placed.text, replacing: insertion.original, of: target.session)
      if send { sink.submit(target.session) }
      return .placed
    case .question:
      guard !words.isEmpty else { return .nothingHeard }
      return sink.fillCard(target, words: words) ? .placed : .dropped
    case .permission:
      guard !words.isEmpty else { return .nothingHeard }
      return VoiceDeny.isDeny(words) && sink.deny(target) ? .placed : .dropped
    }
  }

  /// A partial heard: written over the last one in a composer target.
  private func hear(_ partial: String) {
    guard phase == .listening, let target, let sink else { return }
    heard = fixUp.apply(partial)
    guard case .composer = target.destination, let insertion else { return }
    guard let draft = sink.draft(of: target.session) else { return cancel(.targetGone) }
    guard draft == lastWritten else { return cancel(.draftEdited) }
    let placed = insertion.applying(heard)
    guard placed.text != draft else { return }
    sink.setDraft(placed.text, caret: placed.caret, of: target.session)
    lastWritten = placed.text
  }

  private func restoreDraft() {
    guard let target, case .composer = target.destination, let insertion, let sink,
      let draft = sink.draft(of: target.session), draft == lastWritten,
      draft != insertion.original
    else { return }
    sink.setDraft(insertion.original, caret: insertion.caret, of: target.session)
  }

  private func fail(_ message: String) {
    lastError = message
    end(.failed(message))
  }

  private func end(_ outcome: DictationEnd) {
    generation += 1
    lastEnd = outcome
    phase = .idle
    target = nil
    origin = nil
    handle = nil
    insertion = nil
    lastWritten = nil
    sendsOnRelease = false
    onEnd?(outcome)
  }

  // MARK: - Watching

  private func watch(_ handle: any DictationHandle, generation current: Int) {
    watchers.append(
      Task { [weak self] in
        for await partial in handle.partials {
          guard let self, current == self.generation else { return }
          self.hear(partial)
        }
      })
    if origin == .menu {
      watchers.append(
        Task { [weak self] in
          // The kit yields a pause once per stretch of speech, and the recognizer can be a
          // half-second pass behind it: words not yet heard as a partial are still in the
          // audio, so the pause ends it and the final recognition decides what was said.
          for await _ in handle.pauses {
            guard let self, current == self.generation else { return }
            // Apart: finishing cancels this watcher.
            self.finishLater(send: false)
            return
          }
        })
    }
    watchers.append(
      Task { [weak self] in
        while !Task.isCancelled {
          guard let interval = self?.watchInterval else { return }
          try? await Task.sleep(for: interval)
          guard let self, current == self.generation, self.phase == .listening else { return }
          if let target = self.target, self.sink?.isAlive(target) != true {
            self.cancel(.targetGone)
            return
          }
          if self.origin == .menu, ContinuousClock.now - self.started >= self.menuLimit {
            self.finishLater(send: false)
            return
          }
        }
      })
  }

  private func stopWatching() {
    for task in watchers { task.cancel() }
    watchers = []
  }
}

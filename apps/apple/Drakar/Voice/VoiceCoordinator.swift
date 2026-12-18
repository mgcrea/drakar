import AppKit
import Carbon.HIToolbox
import DrakarKit
import Observation
import SwiftUI

/// Words heard for a question card, waiting for its panel to take them: matched there against
/// the question it shows (`VoiceCardMatch`), so the card's own checks apply as if typed.
struct VoiceCardFillRequest: Equatable {
  let serial: Int
  /// The tab (`ProjectSession.id`).
  let session: UUID
  /// The card's questions, by their text: the panel showing these takes the words.
  let questions: [String]
  let words: String
}

/// Drakar's dictation, app-wide (docs/voice.md, "In Drakar"): the push-to-talk key, local to
/// Drakar's windows; the menu item; where the words go; and what cancels a dictation, the app
/// resigning active, the target's window closing or a sheet opening over it. The rules
/// themselves are `DictationController`'s, in DrakarKit; this is the AppKit around it.
@MainActor @Observable
final class VoiceCoordinator {
  /// The app's, which alone watches the keys and the windows.
  static let shared: VoiceCoordinator = {
    let coordinator = VoiceCoordinator(provider: SpeechKitProvider())
    coordinator.install()
    return coordinator
  }()

  /// The speech kit: the DrakarVoice framework, or a fake in tests.
  @ObservationIgnored let provider: any VoiceEngineProvider
  let controller: DictationController
  /// The push-to-talk key is down.
  private(set) var isKeyHeld = false
  /// Words for a card, until its panel takes them.
  private(set) var cardFill: VoiceCardFillRequest?

  /// A permission sheet's Return presses Allow; while a dictation runs or its key is held, it
  /// does not (docs/voice.md, "Permission prompts take "deny" only").
  var holdsReturn: Bool { controller.isActive || isKeyHeld }

  @ObservationIgnored private let sink = Sink()
  @ObservationIgnored private var composers: [UUID: ComposerHandle] = [:]
  @ObservationIgnored private var monitor: Any?
  @ObservationIgnored private var observers: [NSObjectProtocol] = []
  @ObservationIgnored private var heldKeyCode: UInt16?
  @ObservationIgnored private var heldModifiers: NSEvent.ModifierFlags = []
  @ObservationIgnored private weak var targetWindow: NSWindow?
  @ObservationIgnored private var fillSerial = 0

  init(provider: any VoiceEngineProvider) {
    self.provider = provider
    controller = DictationController(provider: provider, preferences: { VoiceSettings.preferences })
    controller.sink = sink
    sink.coordinator = self
  }

  // MARK: - The composers

  /// What a composer on screen offers the dictation aimed at its session.
  struct ComposerHandle {
    weak var window: NSWindow?
    var isFocused: Bool
    /// The caret (UTF-16) as the field last had it; nil for the end.
    var caret: () -> Int?
    var place: (Int, String) -> Void
    var submit: () -> Void
  }

  func register(_ session: UUID, _ handle: ComposerHandle) { composers[session] = handle }

  func unregister(_ session: UUID) { composers[session] = nil }

  func composerFocusChanged(_ session: UUID, focused: Bool) {
    composers[session]?.isFocused = focused
  }

  /// Taken by the panel that showed it.
  func consume(_ fill: VoiceCardFillRequest) {
    if cardFill?.serial == fill.serial { cardFill = nil }
  }

  // MARK: - Starting

  /// Whether a dictation can start now: voice on and available.
  var canDictate: Bool { VoiceSettings.isEnabled && provider.availability.isAvailable }

  /// The menu item: to ⌘J's pick, else the shown session; or, while its dictation runs, stop.
  func toggleFromMenu(project: Project?, attention: AnyProjectAttention?) {
    if controller.isActive {
      if controller.origin == .menu {
        controller.stopFromMenu()
      } else {
        controller.cancel(.escape)
      }
      return
    }
    guard canDictate else { return }
    let picked = attention?.next()
    picked?.show()
    guard let project = picked?.project ?? project, let item = project.selected else { return }
    begin(item, in: project, origin: .menu)
  }

  /// The key went down in `window`: the focused composer's session, else what the shown
  /// session waits on (a card or a prompt), else ⌘J's pick, else the shown session.
  private func beginPushToTalk(in window: NSWindow?) {
    let project = OpenSessions.shared.projects.values.first { $0.workspace.window === window }
    if let project, let item = project.selected {
      if composers[item.id]?.isFocused == true || Self.waitsOnPerson(item) {
        return begin(item, in: project, origin: .pushToTalk)
      }
    }
    if let picked = Project.attentionInAnyProject(from: project).next {
      picked.show()
      if let item = picked.project.selected {
        return begin(item, in: picked.project, origin: .pushToTalk)
      }
    }
    if let project, let item = project.selected { begin(item, in: project, origin: .pushToTalk) }
  }

  private func begin(_ item: ProjectSession, in project: Project, origin: DictationOrigin) {
    guard let destination = destination(for: item) else { return }
    let target = DictationTarget(session: item.id, destination: destination)
    targetWindow = project.workspace.window
    let context = Self.context(for: item, in: project)
    Task { await controller.start(target, origin: origin, context: context) }
  }

  /// Where words for `item` go: its prompt, its card, else its composer. Nil when it takes no
  /// voice: read-only, a plan or a server's form waiting, a secret question.
  func destination(for item: ProjectSession) -> DictationTarget.Destination? {
    let session = item.session
    guard !session.isReadOnly else { return nil }
    let pending = session.status.pendingPermissions
    if let prompt = pending.first(where: { !$0.request.isChoice && !$0.request.isPlan }) {
      return .permission(requestID: prompt.requestID)
    }
    if let choice = pending.first(where: \.request.isChoice) {
      guard !UserQuestion.list(choice.request.input).contains(where: \.isSecret) else {
        return nil
      }
      return .question(requestID: choice.requestID, callID: choice.request.toolUseID)
    }
    if pending.contains(where: \.request.isPlan) || item.pendingElicitation != nil { return nil }
    if let earlier = session.earlierQuestion {
      guard !UserQuestion.list(earlier.input).contains(where: \.isSecret) else { return nil }
      return .question(requestID: nil, callID: earlier.id)
    }
    return .composer(caret: composers[item.id]?.caret())
  }

  private static func waitsOnPerson(_ item: ProjectSession) -> Bool {
    item.session.status.isWaitingOnPerson || item.session.earlierQuestion != nil
  }

  /// The project's words: the session's commands and skills, the files it touched, and the
  /// window's session titles.
  static func context(for item: ProjectSession, in project: Project) -> DictationContext {
    let commands = project.slashCommands(for: item.session).map(\.name)
    let files = project.footprint(of: item).paths
    let titles = project.sessions.compactMap { $0.knownTitle }
    return DictationContext(
      hints: VoiceHints.contextualStrings(
        commands: commands, files: files, titles: titles,
        extra: [project.folder.lastPathComponent, item.session.agent.name]),
      knownCommands: commands)
  }

  // MARK: - The engine kept ready

  /// Reads the models again and keeps the recognizer a dictation would start with ready, or
  /// lets it go with voice off: at launch, and when Settings › Voice changes or Parakeet is
  /// downloaded or removed. Parakeet's first compile takes about 13 s; this is what keeps it off
  /// the key.
  func voiceSettingsChanged() {
    let preferences = VoiceSettings.preferences
    guard preferences.isEnabled, provider.availability.isAvailable else {
      provider.keepWarm(nil, language: nil)
      return
    }
    let provider = provider
    Task {
      await provider.refresh()
      guard VoiceSettings.isEnabled else { return }
      let engine =
        DictationController.engine(
          parakeet: provider.parakeet, apple: provider.apple,
          prefersApple: preferences.prefersApple) ?? .parakeet
      provider.keepWarm(engine, language: preferences.appleLanguage)
    }
  }

  // MARK: - Keys and lifetime

  private func install() {
    // Hosted tests run in the app: no model is loaded there.
    if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
      voiceSettingsChanged()
    }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) {
      event in
      VoiceCoordinator.shared.handle(event) ? nil : event
    }
    let center = NotificationCenter.default
    observers = [
      center.addObserver(
        forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
      ) { _ in
        MainActor.assumeIsolated {
          let voice = VoiceCoordinator.shared
          voice.releaseKey(finishing: false)
          voice.controller.cancel(.appResignedActive)
        }
      },
      center.addObserver(
        forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { _ in
        MainActor.assumeIsolated {
          // Another app may have downloaded or removed Parakeet meanwhile.
          guard VoiceSettings.isEnabled else { return }
          VoiceCoordinator.shared.voiceSettingsChanged()
        }
      },
      center.addObserver(forName: NSWindow.willBeginSheetNotification, object: nil, queue: .main) {
        note in
        let window = note.object as? NSWindow
        MainActor.assumeIsolated { VoiceCoordinator.shared.windowChanged(window, .sheetOpened) }
      },
      center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) {
        note in
        let window = note.object as? NSWindow
        MainActor.assumeIsolated { VoiceCoordinator.shared.windowChanged(window, .windowClosed) }
      },
    ]
  }

  private func windowChanged(_ window: NSWindow?, _ reason: DictationCancelReason) {
    guard controller.isActive, let window, window === targetWindow else { return }
    // A prompt's own sheet, shown as ⌘J brings its session forward, is the target itself;
    // a prompt answered or replaced since is caught by `Sink.isAlive`.
    if reason == .sheetOpened, case .permission = controller.target?.destination { return }
    controller.cancel(reason)
  }

  /// Whether the event was the dictation's: the push-to-talk key, Return or Esc while it is
  /// held, Esc while a dictation runs.
  private func handle(_ event: NSEvent) -> Bool {
    if ComposerShortcutCapture.isRecording || VoiceKeyCapture.isRecording { return false }
    switch event.type {
    case .keyDown:
      if let held = heldKeyCode {
        if event.keyCode == held { return true }  // its repeats
        if Self.isReturn(event) {
          controller.markSendOnRelease()
          return true
        }
        if event.keyCode == UInt16(kVK_Escape) {
          releaseKey(finishing: false)
          controller.cancel(.escape)
          return true
        }
        return false
      }
      if controller.isActive, event.keyCode == UInt16(kVK_Escape) {
        controller.cancel(.escape)
        return true
      }
      guard canDictate, !controller.isActive, !event.isARepeat,
        VoiceSettings.pushToTalkKey.matches(event)
      else { return false }
      heldKeyCode = event.keyCode
      heldModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
      isKeyHeld = true
      beginPushToTalk(in: event.window ?? NSApp.keyWindow)
      return true
    case .keyUp:
      guard event.keyCode == heldKeyCode else { return false }
      releaseKey(finishing: true)
      return true
    case .flagsChanged:
      // A modifier of the chord let go before the key: that is the release too.
      if heldKeyCode != nil,
        !event.modifierFlags.intersection([.command, .option, .control, .shift])
          .isSuperset(of: heldModifiers)
      {
        releaseKey(finishing: true)
      }
      return false
    default:
      return false
    }
  }

  private func releaseKey(finishing: Bool) {
    guard heldKeyCode != nil else { return }
    heldKeyCode = nil
    heldModifiers = []
    isKeyHeld = false
    if finishing { controller.release() }
  }

  private static func isReturn(_ event: NSEvent) -> Bool {
    event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter)
  }

  // MARK: - The sink

  fileprivate func item(_ session: UUID) -> (Project, ProjectSession)? {
    for project in OpenSessions.shared.projects.values {
      if let item = project.sessions.first(where: { $0.id == session }) { return (project, item) }
    }
    return nil
  }

  fileprivate func publishFill(_ target: DictationTarget, item: ProjectSession, words: String) {
    let questions: [UserQuestion]
    switch target.destination {
    case .question(let requestID?, _):
      let choice = item.session.status.pendingPermissions.first { $0.requestID == requestID }
      questions = choice.map { UserQuestion.list($0.request.input) } ?? []
    case .question(nil, _):
      questions = item.session.earlierQuestion.map { UserQuestion.list($0.input) } ?? []
    case .composer, .permission:
      return
    }
    fillSerial += 1
    let fill = VoiceCardFillRequest(
      serial: fillSerial, session: item.id, questions: questions.map(\.question), words: words)
    cardFill = fill
    // A card not on screen to take them (its tab hidden since) must not take them much later.
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(5))
      self?.consume(fill)
    }
  }

  fileprivate func composer(_ session: UUID) -> ComposerHandle? { composers[session] }

  /// The app's answers for `DictationController`.
  @MainActor private final class Sink: DictationSink {
    weak var coordinator: VoiceCoordinator?

    func isAlive(_ target: DictationTarget) -> Bool {
      guard let (project, item) = coordinator?.item(target.session),
        project.workspace.window != nil
      else { return false }
      let session = item.session
      switch target.destination {
      case .composer:
        return !session.isReadOnly
      case .question(let requestID?, _):
        return session.status.pendingPermissions.first(where: \.request.isChoice)?.requestID
          == requestID
      case .question(nil, let callID):
        return callID != nil && session.earlierQuestion?.id == callID
      case .permission(let requestID):
        return session.status.pendingPermissions.first {
          !$0.request.isChoice && !$0.request.isPlan
        }?.requestID == requestID
      }
    }

    func draft(of session: UUID) -> String? { coordinator?.item(session)?.1.draft }

    func setDraft(_ text: String, caret: Int, of session: UUID) {
      guard let item = coordinator?.item(session)?.1 else { return }
      item.draft = text
      coordinator?.composer(session)?.place(caret, text)
    }

    func submit(_ session: UUID) { coordinator?.composer(session)?.submit() }

    func fillCard(_ target: DictationTarget, words: String) -> Bool {
      guard isAlive(target), let item = coordinator?.item(target.session)?.1 else { return false }
      coordinator?.publishFill(target, item: item, words: words)
      return true
    }

    func deny(_ target: DictationTarget) -> Bool {
      guard isAlive(target), case .permission(let requestID) = target.destination,
        let session = coordinator?.item(target.session)?.1.session,
        let pending = session.status.pendingPermissions.first(where: { $0.requestID == requestID })
      else { return false }
      session.answer(pending, .deny(message: "The user denied this."))
      return true
    }
  }
}

/// Set while Settings › Voice records the key, so the key being saved does not dictate.
enum VoiceKeyCapture {
  static var isRecording = false
}

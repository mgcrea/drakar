import AppKit
import Carbon.HIToolbox
import DrakarKit
import Observation
import SwiftUI

/// A card's identity for dictation: the request waiting (nil for an earlier question, whose
/// process is gone) and the tool call it is drawn for, as `DictationTarget.question` binds it.
struct VoiceCardID: Equatable {
  let requestID: String?
  let callID: String?
}

/// Words heard for a question card, bound to the exact question shown when talking began: the
/// tab, the request and call, and the question's place and text. A panel takes them only when
/// all of these still match what it shows; otherwise they are dropped.
struct VoiceCardFillRequest: Equatable {
  /// The tab (`ProjectSession.id`).
  let session: UUID
  let card: VoiceCardID
  /// The question shown when talking began: its index among the card's and its text.
  let questionIndex: Int
  let question: String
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
  /// A dictation ended, or the key was let go, less than `returnGrace` ago.
  private(set) var isInReturnGrace = false

  /// A default button's Return (a permission sheet's Allow, Review's Accept, a card's Answer)
  /// is not taken while a dictation runs, its key is held, or for `returnGrace` after either
  /// ends: a Return meant for the composer, pressed to send on release or just after a sheet
  /// cancelled the dictation, never allows a tool or answers a card (docs/voice.md,
  /// "Permission prompts take "deny" only").
  var holdsReturn: Bool { controller.isActive || isKeyHeld || isInReturnGrace }

  @ObservationIgnored private let preferences: () -> VoicePreferences
  @ObservationIgnored private let pushToTalkKey: () -> ComposerKeyChord
  @ObservationIgnored private let returnGrace: Duration
  @ObservationIgnored private let sink = Sink()
  @ObservationIgnored private var composers: [UUID: ComposerHandle] = [:]
  /// The question panels on screen, by panel.
  @ObservationIgnored private var cards: [UUID: CardAnchor] = [:]
  /// The permission sheets on screen, by session and request: request ids are per session
  /// (Codex numbers its own), so two sessions' prompts can share one.
  @ObservationIgnored private var permissionSheets: [PermissionSheetKey: WeakWindow] = [:]
  @ObservationIgnored private var monitor: Any?
  @ObservationIgnored private var observers: [NSObjectProtocol] = []
  @ObservationIgnored private var heldKeyCode: UInt16?
  @ObservationIgnored private var heldModifiers: NSEvent.ModifierFlags = []
  /// The window that was key when the key went down: its resigning loses the key-up.
  @ObservationIgnored private weak var heldKeyWindow: NSWindow?
  @ObservationIgnored private weak var targetWindow: NSWindow?
  /// A permission dictation begun before its sheet was up (⌘J bringing its session forward):
  /// the one sheet that may open over the target without cancelling it, checked to be that
  /// prompt's own once it is up.
  @ObservationIgnored private var expectedPermissionSheet: String?
  /// The question shown when a card dictation began.
  @ObservationIgnored private var boundCard:
    (target: DictationTarget, index: Int, question: String)?
  @ObservationIgnored private var graceSerial = 0

  init(
    provider: any VoiceEngineProvider,
    preferences: @escaping () -> VoicePreferences = { VoiceSettings.preferences },
    pushToTalkKey: @escaping () -> ComposerKeyChord = { VoiceSettings.pushToTalkKey },
    returnGrace: Duration = .milliseconds(1500)
  ) {
    self.provider = provider
    self.preferences = preferences
    self.pushToTalkKey = pushToTalkKey
    self.returnGrace = returnGrace
    controller = DictationController(provider: provider, preferences: preferences)
    controller.sink = sink
    sink.coordinator = self
    controller.onEnd = { [weak self] _ in self?.armReturnGrace() }
  }

  // MARK: - The composers

  /// What a composer on screen offers the dictation aimed at its session.
  struct ComposerHandle {
    weak var window: NSWindow?
    var isFocused: Bool
    /// The selection (UTF-16) as the field last had it, a caret when empty; nil for the end.
    var selection: () -> NSRange?
    var place: (Int, String) -> Void
    var submit: () -> Void
    /// Registers the final words as one change Undo takes back: (placed, original).
    var registerUndo: (String, String) -> Void = { _, _ in }
  }

  func register(_ session: UUID, _ handle: ComposerHandle) { composers[session] = handle }

  func unregister(_ session: UUID) { composers[session] = nil }

  func composerFocusChanged(_ session: UUID, focused: Bool) {
    composers[session]?.isFocused = focused
  }

  // MARK: - The cards and the prompts

  /// What a question panel on screen offers the dictation aimed at its card.
  struct CardAnchor {
    let session: UUID
    let card: VoiceCardID
    /// The question it shows now: its index and text.
    var shown: () -> (index: Int, question: String)?
    /// Fills the card with `fill` when it still shows the bound question; whether it did.
    var take: (VoiceCardFillRequest) -> Bool
  }

  func registerCard(_ panel: UUID, _ anchor: CardAnchor) { cards[panel] = anchor }

  func unregisterCard(_ panel: UUID) { cards[panel] = nil }

  /// The permission sheet for `session`'s `requestID` is up in `window`.
  func permissionSheetShown(_ requestID: String, of session: UUID, in window: NSWindow) {
    permissionSheets = permissionSheets.filter { $0.value.window != nil }
    permissionSheets[PermissionSheetKey(session: session, requestID: requestID)] = WeakWindow(
      window: window)
  }

  private func permissionSheet(_ requestID: String, of session: UUID) -> NSWindow? {
    permissionSheets[PermissionSheetKey(session: session, requestID: requestID)]?.window
  }

  /// Hands `fill` to the panel showing its card; whether one took it.
  func deliver(_ fill: VoiceCardFillRequest) -> Bool {
    for anchor in cards.values where anchor.session == fill.session && anchor.card == fill.card {
      if anchor.take(fill) { return true }
    }
    return false
  }

  // MARK: - Starting

  /// Whether a dictation can start now: voice on and available.
  var canDictate: Bool { preferences().isEnabled && provider.availability.isAvailable }

  /// The menu item: to ⌘J's pick, else the shown session; or, while its dictation runs, stop.
  func toggleFromMenu(project: Project?, attention: AnyProjectAttention?) {
    if controller.isActive {
      if controller.origin == .menu {
        controller.stopFromMenu()
      } else {
        cancel(.escape)
      }
      return
    }
    guard canDictate else { return }
    if let picked = attention?.next() {
      // A session listed elsewhere opens in a tab of its own later: nothing to bind now.
      guard case .row(let item) = picked.stop else { return }
      picked.show()
      return begin(item, in: picked.project, origin: .menu)
    }
    guard let project, let item = project.selected else { return }
    begin(item, in: project, origin: .menu)
  }

  /// The key went down in `eventWindow`: the focused composer's session, else what the shown
  /// session waits on (a card or a prompt), else ⌘J's pick, else the shown session. A sheet's
  /// key goes to its parent window's project; under a sheet only its own permission prompt
  /// takes voice, and a sheet over no project window starts nothing anywhere.
  private func beginPushToTalk(in eventWindow: NSWindow?) {
    let window = eventWindow.map { $0.sheetParent ?? $0 }
    let project = window.flatMap { window in
      OpenSessions.shared.projects.values.first { $0.workspace.window === window }
    }
    if eventWindow?.sheetParent != nil || window?.attachedSheet != nil {
      // Never on to the other projects' sessions from under a sheet: `begin` starts only its
      // own permission prompt.
      guard let project, let item = project.selected else { return }
      return begin(item, in: project, origin: .pushToTalk)
    }
    if let project, let item = project.selected,
      composers[item.id]?.isFocused == true || Self.waitsOnPerson(item)
    {
      return begin(item, in: project, origin: .pushToTalk)
    }
    if let picked = Project.attentionInAnyProject(from: project).next {
      // The stop's own row, not whatever its project shows: a session listed elsewhere opens
      // in a tab of its own later, so nothing is bound to it now.
      guard case .row(let item) = picked.stop else { return }
      picked.show()
      return begin(item, in: picked.project, origin: .pushToTalk)
    }
    if let project, let item = project.selected { begin(item, in: project, origin: .pushToTalk) }
  }

  /// Binds a dictation to `item` and starts it: `.starting` before this returns.
  private func begin(_ item: ProjectSession, in project: Project, origin: DictationOrigin) {
    guard let destination = destination(for: item) else { return }
    let window = project.workspace.window
    var expectedSheet: String?
    if case .permission(let requestID) = destination {
      if let attached = window?.attachedSheet {
        // Under a sheet, only the prompt's own takes voice.
        guard attached === permissionSheet(requestID, of: item.id) else { return }
      } else {
        expectedSheet = requestID
      }
    } else if window?.attachedSheet != nil {
      // Whatever the sheet is, it is not this dictation's target.
      return
    }
    let target = DictationTarget(session: item.id, destination: destination)
    boundCard = cardBinding(for: target, item: item)
    targetWindow = window
    expectedPermissionSheet = expectedSheet
    controller.begin(target, origin: origin, context: Self.context(for: item, in: project))
  }

  /// The question a card target's words are bound to: the one its panel shows now, else the
  /// card's first, which a panel shows first.
  func cardBinding(for target: DictationTarget, item: ProjectSession)
    -> (target: DictationTarget, index: Int, question: String)?
  {
    guard case .question(let requestID, let callID) = target.destination else { return nil }
    let card = VoiceCardID(requestID: requestID, callID: callID)
    if let anchor = cards.values.first(where: { $0.session == item.id && $0.card == card }),
      let shown = anchor.shown()
    {
      return (target, shown.index, shown.question)
    }
    guard let first = questions(for: target, item: item).first else { return nil }
    return (target, 0, first.question)
  }

  private func questions(for target: DictationTarget, item: ProjectSession) -> [UserQuestion] {
    switch target.destination {
    case .question(let requestID?, _):
      let choice = item.session.status.pendingPermissions.first { $0.requestID == requestID }
      return choice.map { UserQuestion.list($0.request.input) } ?? []
    case .question(nil, _):
      return item.session.earlierQuestion.map { UserQuestion.list($0.input) } ?? []
    case .composer, .permission:
      return []
    }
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
    let selection = composers[item.id]?.selection()
    return .composer(caret: selection?.location, selected: selection?.length ?? 0)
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
  /// the key. Turning voice off ends a dictation running or starting, and forgets a held key,
  /// before the engine goes.
  func voiceSettingsChanged() {
    let preferences = preferences()
    guard preferences.isEnabled, provider.availability.isAvailable else {
      cancel(.voiceTurnedOff)
      provider.keepWarm(nil, language: nil)
      return
    }
    let provider = provider
    Task {
      await provider.refresh()
      guard self.preferences().isEnabled else { return }
      let engine =
        DictationController.engine(
          parakeet: provider.parakeet, apple: provider.apple,
          prefersApple: preferences.prefersApple) ?? .parakeet
      provider.keepWarm(engine, language: preferences.appleLanguage)
    }
  }

  // MARK: - Ending

  /// Drops the dictation and forgets the key: every cancel goes through here, so no held key
  /// outlives its dictation and keeps Return, or reads the next press as a repeat.
  func cancel(_ reason: DictationCancelReason) {
    releaseKey(finishing: false)
    expectedPermissionSheet = nil
    controller.cancel(reason)
  }

  /// Keeps `holdsReturn` true for `returnGrace` from now.
  private func armReturnGrace() {
    graceSerial += 1
    let serial = graceSerial
    isInReturnGrace = true
    let grace = returnGrace
    Task { [weak self] in
      try? await Task.sleep(for: grace)
      guard let self, self.graceSerial == serial else { return }
      self.isInReturnGrace = false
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
        MainActor.assumeIsolated { VoiceCoordinator.shared.cancel(.appResignedActive) }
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
      center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) {
        note in
        let window = note.object as? NSWindow
        MainActor.assumeIsolated { VoiceCoordinator.shared.windowResignedKey(window) }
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

  /// The window holding the key stopped being key. Into its own sheet or back to its parent
  /// (a permission prompt coming up) the key-up still comes here; anywhere else it may not, so
  /// the key is forgotten and its dictation, which nothing else would end, cancelled. Looked
  /// at once the new key window is set.
  func windowResignedKey(_ window: NSWindow?) {
    guard let window, heldKeyCode != nil, window === heldKeyWindow else { return }
    Task { [weak self, weak window] in self?.keyMoved(from: window) }
  }

  private func keyMoved(from resigned: NSWindow?) {
    guard heldKeyCode != nil, let resigned, heldKeyWindow === resigned else { return }
    if let key = NSApp.keyWindow,
      key === resigned || key === resigned.attachedSheet || key === resigned.sheetParent
    {
      heldKeyWindow = key
      return
    }
    cancel(.keyWindowResigned)
  }

  /// A sheet opening over, or the closing of, the target's window or the one holding the key.
  func windowChanged(_ window: NSWindow?, _ reason: DictationCancelReason) {
    guard let window, window === targetWindow || window === heldKeyWindow else { return }
    if reason == .sheetOpened, window === targetWindow, let expected = expectedPermissionSheet,
      controller.isActive
    {
      // The one sheet a permission dictation begun before its prompt was up may see open: that
      // prompt's own, as ⌘J brings its session forward. Checked once it is attached.
      expectedPermissionSheet = nil
      // Run after `beginSheet` returns, once the sheet is attached.
      Task { [weak self, weak window] in self?.confirmPermissionSheet(expected, on: window) }
      return
    }
    guard controller.isActive || heldKeyCode != nil else { return }
    cancel(reason)
  }

  private func confirmPermissionSheet(_ requestID: String, on window: NSWindow?) {
    guard controller.isActive, let target = controller.target,
      target.destination == .permission(requestID: requestID)
    else { return }
    guard let window, let sheet = window.attachedSheet,
      sheet === permissionSheet(requestID, of: target.session)
    else { return cancel(.sheetOpened) }
  }

  /// Whether the event was the dictation's: the push-to-talk key (every press of it while voice
  /// is on, so it never types into the composer), Return or Esc while it is held, Esc while a
  /// dictation runs.
  func handle(_ event: NSEvent) -> Bool {
    if ComposerShortcutCapture.isRecording || VoiceKeyCapture.isRecording { return false }
    switch event.type {
    case .keyDown:
      if let held = heldKeyCode {
        if event.keyCode == held {
          if event.isARepeat { return true }
          // A fresh press with no key-up between: the key-up was lost. The dictation it held
          // ends as a release would; with none running, this press starts one.
          if controller.isActive {
            releaseKey(finishing: true)
            return true
          }
          releaseKey(finishing: false)
        } else if Self.isReturn(event) {
          controller.markSendOnRelease()
          return true
        } else if event.keyCode == UInt16(kVK_Escape) {
          cancel(.escape)
          return true
        } else {
          return false
        }
      }
      if controller.isActive, event.keyCode == UInt16(kVK_Escape) {
        cancel(.escape)
        return true
      }
      guard preferences().isEnabled, pushToTalkKey().matches(event) else { return false }
      // The key is voice's while voice is on, whether or not this press starts anything: a
      // no-break space typed into the draft would cancel a running dictation as an edit.
      guard provider.availability.isAvailable, !controller.isActive, !event.isARepeat else {
        return true
      }
      heldKeyCode = event.keyCode
      heldModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
      isKeyHeld = true
      // Set after the start: ⌘J's pick brings another window forward, and this one resigning
      // key for it is no lost key-up. The target's window, or its sheet, holds the key then.
      heldKeyWindow = nil
      beginPushToTalk(in: event.window ?? NSApp.keyWindow)
      if heldKeyCode != nil {
        let key = NSApp.keyWindow
        if controller.isActive, let target = targetWindow, key !== target,
          key?.sheetParent !== target
        {
          heldKeyWindow = target
        } else {
          heldKeyWindow = key
        }
      }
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
    guard heldKeyCode != nil || isKeyHeld else { return }
    heldKeyCode = nil
    heldModifiers = []
    heldKeyWindow = nil
    isKeyHeld = false
    armReturnGrace()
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

  /// Fills the card `target` names with `words`, bound to the question shown when talking
  /// began; whether a panel took them. Nothing waits for a panel to appear later.
  fileprivate func fill(_ target: DictationTarget, words: String) -> Bool {
    guard case .question(let requestID, let callID) = target.destination,
      let bound = boundCard, bound.target == target
    else { return false }
    return deliver(
      VoiceCardFillRequest(
        session: target.session, card: VoiceCardID(requestID: requestID, callID: callID),
        questionIndex: bound.index, question: bound.question, words: words))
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

    func didPlace(_ placed: String, replacing original: String, of session: UUID) {
      coordinator?.composer(session)?.registerUndo(placed, original)
    }

    func submit(_ session: UUID) { coordinator?.composer(session)?.submit() }

    func fillCard(_ target: DictationTarget, words: String) -> Bool {
      guard isAlive(target) else { return false }
      return coordinator?.fill(target, words: words) ?? false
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

/// A window held without keeping it.
struct WeakWindow {
  weak var window: NSWindow?
}

/// A permission prompt as voice names it: its session's tab and the request in it.
struct PermissionSheetKey: Hashable {
  let session: UUID
  let requestID: String
}

/// Set while Settings › Voice records the key, so the key being saved does not dictate.
enum VoiceKeyCapture {
  static var isRecording = false
}

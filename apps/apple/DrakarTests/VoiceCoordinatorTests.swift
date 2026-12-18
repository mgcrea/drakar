import AppKit
import Carbon.HIToolbox
import DrakarKit
import Foundation
import Testing

@testable import Drakar

/// Where a dictation aimed at a session goes, read from what the session waits on: a
/// permission prompt first, then a question card, else the composer; nothing for a session that
/// takes no voice. A stand-in `claude` asks with one control request and waits.
@MainActor
@Suite("Voice: where a session's dictation goes")
struct VoiceCoordinatorTests {
  private let folder: URL
  private let voice = VoiceCoordinator(provider: FakeVoiceEngineProvider())

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-voice-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  /// A session whose stand-in sends `request` (a `can_use_tool` request body) and waits.
  private func asking(_ tool: String, input: String) async throws -> ProjectSession {
    let script = folder.appending(path: "claude-\(UUID().uuidString)")
    let request =
      ##"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"\##(tool)","input":\##(input),"tool_use_id":"t1","requires_user_interaction":true}}"##
    try Data("#!/bin/sh\nprintf '%s\\n' '\(request)'\ncat > /dev/null\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let session = AgentSession(folder: folder)
    session.executableOverride = script
    session.send("Go")
    for _ in 0..<50 where session.transcript.pendingPermissions.isEmpty {
      try await Task.sleep(for: .milliseconds(100))
    }
    try #require(!session.transcript.pendingPermissions.isEmpty)
    return ProjectSession(session: session)
  }

  @Test func anIdleSessionTakesWordsInItsComposer() {
    let item = ProjectSession(session: AgentSession(folder: folder))
    #expect(voice.destination(for: item) == .composer(caret: nil))
  }

  @Test func theComposersCaretIsTheOneItLastHad() {
    let item = ProjectSession(session: AgentSession(folder: folder))
    voice.register(
      item.id,
      .init(
        isFocused: true, selection: { NSRange(location: 4, length: 0) }, place: { _, _ in },
        submit: {}))
    #expect(voice.destination(for: item) == .composer(caret: 4))
    voice.unregister(item.id)
    #expect(voice.destination(for: item) == .composer(caret: nil))
  }

  @Test func aSelectionIsWhatTheWordsReplace() {
    let item = ProjectSession(session: AgentSession(folder: folder))
    voice.register(
      item.id,
      .init(
        isFocused: true, selection: { NSRange(location: 4, length: 3) }, place: { _, _ in },
        submit: {}))
    #expect(voice.destination(for: item) == .composer(caret: 4, selected: 3))
  }

  @Test func aReadOnlySessionTakesNoVoice() {
    let session = AgentSession(folder: folder)
    session.isReadOnly = true
    #expect(voice.destination(for: ProjectSession(session: session)) == nil)
  }

  @Test func aPermissionPromptIsBoundByItsRequest() async throws {
    let item = try await asking("Bash", input: #"{"command":"ls"}"#)
    defer { item.session.stop() }
    #expect(voice.destination(for: item) == .permission(requestID: "r1"))
  }

  @Test func aQuestionIsBoundByItsRequestAndCall() async throws {
    let item = try await asking(
      "AskUserQuestion",
      input:
        #"{"questions":[{"question":"Which?","header":"Pick","options":[{"label":"A"},{"label":"B"}],"multiSelect":false}]}"#
    )
    defer { item.session.stop() }
    #expect(voice.destination(for: item) == .question(requestID: "r1", callID: "t1"))
  }

  @Test func aSecretQuestionTakesNoVoice() async throws {
    let item = try await asking(
      "AskUserQuestion",
      input:
        #"{"questions":[{"question":"Token?","header":"Token","options":[],"multiSelect":false,"isSecret":true}]}"#
    )
    defer { item.session.stop() }
    #expect(voice.destination(for: item) == nil)
  }

  @Test func aCardsWordsAreBoundToTheQuestionItsPanelShows() async throws {
    let item = try await asking(
      "AskUserQuestion",
      input:
        #"{"questions":[{"question":"Which?","header":"Pick","options":[{"label":"A"},{"label":"B"}],"multiSelect":false},{"question":"And?","header":"More","options":[{"label":"C"}],"multiSelect":false}]}"#
    )
    defer { item.session.stop() }
    let target = DictationTarget(
      session: item.id, destination: .question(requestID: "r1", callID: "t1"))
    // No panel on screen: the card's first question, which a panel shows first.
    #expect(voice.cardBinding(for: target, item: item)?.index == 0)
    #expect(voice.cardBinding(for: target, item: item)?.question == "Which?")

    var taken: [VoiceCardFillRequest] = []
    let panel = UUID()
    voice.registerCard(
      panel,
      .init(
        session: item.id, card: VoiceCardID(requestID: "r1", callID: "t1"),
        shown: { (1, "And?") },
        take: {
          taken.append($0)
          return true
        }))
    defer { voice.unregisterCard(panel) }
    let bound = try #require(voice.cardBinding(for: target, item: item))
    #expect(bound.index == 1)
    #expect(bound.question == "And?")

    // Only the panel of the same tab, request and call is handed the words.
    let elsewhere = VoiceCardFillRequest(
      session: item.id, card: VoiceCardID(requestID: "r2", callID: "t1"), questionIndex: 1,
      question: "And?", words: "C")
    #expect(!voice.deliver(elsewhere))
    #expect(taken.isEmpty)
  }

  @Test func aPanelTakesOnlyTheQuestionTalkingBeganOn() {
    let session = UUID()
    let card = VoiceCardID(requestID: "r1", callID: "t1")
    let questions = [
      UserQuestion(question: "Which?", header: nil, options: [], multiSelect: false),
      UserQuestion(question: "And?", header: nil, options: [], multiSelect: false),
    ]
    let fill = VoiceCardFillRequest(
      session: session, card: card, questionIndex: 1, question: "And?", words: "this")
    #expect(
      QuestionPanel.takes(fill, session: session, card: card, current: 1, questions: questions))
    // Another question shown since.
    #expect(
      !QuestionPanel.takes(fill, session: session, card: card, current: 0, questions: questions))
    // Another request, or another call, with the same questions.
    #expect(
      !QuestionPanel.takes(
        fill, session: session, card: VoiceCardID(requestID: "r2", callID: "t1"), current: 1,
        questions: questions))
    #expect(
      !QuestionPanel.takes(
        fill, session: session, card: VoiceCardID(requestID: "r1", callID: "t2"), current: 1,
        questions: questions))
    // Another tab.
    #expect(
      !QuestionPanel.takes(fill, session: UUID(), card: card, current: 1, questions: questions))
    // The same place, asking something else.
    let replaced = [
      questions[0], UserQuestion(question: "Or?", header: nil, options: [], multiSelect: false),
    ]
    #expect(
      !QuestionPanel.takes(fill, session: session, card: card, current: 1, questions: replaced))
  }

  @Test func aPlanTakesNoVoice() async throws {
    let item = try await asking("ExitPlanMode", input: ##"{"plan":"# Do it"}"##)
    defer { item.session.stop() }
    #expect(voice.destination(for: item) == nil)
  }

  @Test func theDefaultKeyIsControlOptionSpace() {
    #expect(VoiceSettings.key(from: Data()) == VoiceSettings.defaultKey)
    #expect(VoiceSettings.defaultKey.display == "⌥⇧Space")
    let other = ComposerKeyChord(key: "d", option: true, control: true)
    #expect(VoiceSettings.key(from: VoiceSettings.data(for: other)) == other)
    #expect(VoiceSettings.data(for: VoiceSettings.defaultKey).isEmpty)
  }
}

/// The app's side as a hosted test stands it in: one session, its draft, always there.
@MainActor
private final class StandInSink: DictationSink {
  var draft = "Fix the bug"
  func isAlive(_ target: DictationTarget) -> Bool { true }
  func draft(of session: UUID) -> String? { draft }
  func setDraft(_ text: String, caret: Int, of session: UUID) { draft = text }
  func submit(_ session: UUID) {}
  func fillCard(_ target: DictationTarget, words: String) -> Bool { false }
  func deny(_ target: DictationTarget) -> Bool { false }
}

/// The coordinator's keys and lifetime, with the push-to-talk key's events made by hand and a
/// dictation started on a stand-in sink: every way a dictation ends forgets the held key and
/// keeps Return away from default buttons for a moment; the key never types while voice is
/// on; turning voice off ends what runs.
@MainActor
@Suite("Voice: the key, Return, and turning voice off")
struct VoiceCoordinatorKeyTests {
  private var enabled = Flag(true)
  private let provider = FakeVoiceEngineProvider(
    parakeet: .installed, script: FakeDictationScript(partials: [], pausesAfterSpeech: false))
  private let voice: VoiceCoordinator
  private let sink = StandInSink()
  private let target = DictationTarget(session: UUID(), destination: .composer(caret: nil))

  final class Flag {
    var value: Bool
    init(_ value: Bool) { self.value = value }
  }

  init() {
    let enabled = enabled
    voice = VoiceCoordinator(
      provider: provider, preferences: { VoicePreferences(isEnabled: enabled.value) },
      pushToTalkKey: { VoiceSettings.defaultKey }, returnGrace: .milliseconds(150))
    voice.controller.sink = sink
  }

  private func key(
    _ type: NSEvent.EventType, _ code: Int, _ characters: String = " ",
    modifiers: NSEvent.ModifierFlags = [.option, .shift], isARepeat: Bool = false
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
      context: nil, characters: characters, charactersIgnoringModifiers: characters,
      isARepeat: isARepeat, keyCode: UInt16(code))!
  }

  private var space: NSEvent { key(.keyDown, kVK_Space) }
  private var returnKey: NSEvent { key(.keyDown, kVK_Return, "\r", modifiers: [.option, .shift]) }

  /// Waits for `condition`, up to a second.
  private func eventually(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
  }

  @Test func everyPressOfTheKeyIsVoicesWhileItIsOn() async {
    await voice.controller.start(target, origin: .pushToTalk)
    #expect(voice.controller.isActive)
    // A dictation already running: the press starts nothing, and types nothing either.
    #expect(voice.handle(space))
    #expect(voice.handle(key(.keyDown, kVK_Space, isARepeat: true)))
    #expect(!voice.isKeyHeld)
    voice.cancel(.escape)
    enabled.value = false
    #expect(!voice.handle(space))
  }

  @Test func aCancelForgetsTheHeldKeySoReturnIsNoLongerTaken() {
    #expect(voice.handle(space))
    #expect(voice.isKeyHeld)
    #expect(voice.handle(returnKey))
    voice.cancel(.appResignedActive)
    #expect(!voice.isKeyHeld)
    #expect(!voice.handle(returnKey))
  }

  @Test func aPressAfterALostKeyUpIsANewPressNotARepeat() {
    #expect(voice.handle(space))
    // No key-up came for that one: this press is fresh.
    #expect(voice.handle(space))
    #expect(voice.isKeyHeld)
    #expect(voice.handle(key(.keyUp, kVK_Space)))
    #expect(!voice.isKeyHeld)
  }

  @Test func aPressAfterALostKeyUpEndsTheDictationItHeld() async {
    provider.script.final = "done"
    #expect(voice.handle(space))
    await voice.controller.start(target, origin: .pushToTalk)
    #expect(voice.handle(space))
    #expect(!voice.isKeyHeld)
    await eventually { !voice.controller.isActive }
    #expect(voice.controller.lastEnd == .placed)
  }

  @Test func escapeWhileHeldForgetsTheKey() {
    #expect(voice.handle(space))
    #expect(voice.handle(key(.keyDown, kVK_Escape, "\u{1b}")))
    #expect(!voice.isKeyHeld)
  }

  @Test func turningVoiceOffEndsARunningDictationAndLetsTheEngineGo() async {
    #expect(await voice.controller.start(target, origin: .pushToTalk))
    #expect(voice.handle(key(.keyDown, kVK_Space, isARepeat: true)))
    enabled.value = false
    voice.voiceSettingsChanged()
    #expect(!voice.controller.isActive)
    #expect(voice.controller.lastEnd == .cancelled(.voiceTurnedOff))
    #expect(provider.events.last == .warm(nil))
    await voice.controller.settle()
    #expect(provider.handles.allSatisfy { $0.isCaptureStopped })
  }

  @Test func turningVoiceOffEndsAStartStillOpeningTheMicrophone() async {
    provider.startDelay = .milliseconds(100)
    let opening = voice.controller.begin(target, origin: .pushToTalk)
    #expect(voice.controller.phase == .starting)
    enabled.value = false
    voice.voiceSettingsChanged()
    #expect(provider.events.contains(.pendingStartCancelled))
    #expect(await opening?.value == false)
    await voice.controller.settle()
    #expect(provider.handles.allSatisfy { $0.isCaptureStopped })
    #expect(voice.controller.lastEnd == .cancelled(.voiceTurnedOff))
  }

  @Test func returnStaysHeldForAMomentAfterADictationIsCancelled() async {
    #expect(!voice.holdsReturn)
    await voice.controller.start(target, origin: .pushToTalk)
    #expect(voice.holdsReturn)
    voice.cancel(.sheetOpened)
    #expect(!voice.controller.isActive)
    // The Return meant for the composer arrives now: no default button takes it.
    #expect(voice.holdsReturn)
    await eventually { !voice.holdsReturn }
    #expect(!voice.holdsReturn)
  }

  @Test func returnStaysHeldForAMomentAfterTheKeyIsLetGo() async {
    #expect(voice.handle(space))
    #expect(voice.holdsReturn)
    #expect(voice.handle(key(.keyUp, kVK_Space)))
    #expect(!voice.isKeyHeld)
    #expect(voice.holdsReturn)
    await eventually { !voice.holdsReturn }
    #expect(!voice.holdsReturn)
  }
}

/// The embedded profile's check, on decoded profiles made by hand: the voice models' group
/// granted, as a list or one string, by name or a pattern, and in date.
@Suite("Voice: whether the embedded profile grants the shared models")
struct VoiceSigningTests {
  private let later = Date.now.addingTimeInterval(86_400)
  private let earlier = Date.now.addingTimeInterval(-86_400)

  private func profile(groups: Any?, expires: Date?) -> [String: Any] {
    var entitlements: [String: Any] = ["com.apple.application-identifier": "TEAM.io.mgcrea.Drakar"]
    if let groups { entitlements[VoiceSigning.applicationGroupsKey] = groups }
    var profile: [String: Any] = ["Entitlements": entitlements]
    if let expires { profile["ExpirationDate"] = expires }
    return profile
  }

  @Test func aProfileGrantingTheGroupInDateShares() {
    #expect(
      VoiceSigning.profileGrantsAudioModels(
        profile(groups: ["group.io.mgcrea.audio-models"], expires: later), now: .now))
    #expect(
      VoiceSigning.profileGrantsAudioModels(
        profile(groups: "group.io.mgcrea.audio-models", expires: later), now: .now))
  }

  @Test func aPatternCoveringTheGroupShares() {
    for pattern in ["group.io.mgcrea.*", "*", "group.io.mgcrea.audio-model?"] {
      #expect(
        VoiceSigning.profileGrantsAudioModels(
          profile(groups: [pattern], expires: later), now: .now), "\(pattern)")
    }
  }

  @Test func anythingElseKeepsDrakarsOwnFolder() {
    let cases: [[String: Any]] = [
      profile(groups: ["group.io.mgcrea.audio-models"], expires: earlier),
      profile(groups: ["group.io.mgcrea.audio-models"], expires: nil),
      profile(groups: nil, expires: later),
      profile(groups: [String](), expires: later),
      profile(groups: ["group.io.mgcrea.other"], expires: later),
      profile(groups: ["GROUP.IO.MGCREA.AUDIO-MODELS"], expires: later),
      profile(groups: 42, expires: later),
      ["ExpirationDate": later],
    ]
    for decoded in cases {
      #expect(!VoiceSigning.profileGrantsAudioModels(decoded, now: .now))
    }
  }

  @Test func aFileThatIsNoProfileDecodesToNothing() throws {
    let file = FileManager.default.temporaryDirectory.appending(
      path: "drakar-profile-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(VoiceSigning.decodedProfile(at: file) == nil)
    try Data("<plist>not signed</plist>".utf8).write(to: file)
    #expect(VoiceSigning.decodedProfile(at: file) == nil)
  }
}

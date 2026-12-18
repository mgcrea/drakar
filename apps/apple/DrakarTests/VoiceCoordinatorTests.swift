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
      item.id, .init(isFocused: true, caret: { 4 }, place: { _, _ in }, submit: {}))
    #expect(voice.destination(for: item) == .composer(caret: 4))
    voice.unregister(item.id)
    #expect(voice.destination(for: item) == .composer(caret: nil))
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

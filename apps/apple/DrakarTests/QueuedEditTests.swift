import DrakarKit
import Foundation
import Synchronization
import Testing

import struct DrakarKit.Attachment

@testable import Drakar

/// A `claude` that says only what a test makes it say, and keeps what it was sent.
private nonisolated final class ScriptedTransport: ProcessTransport {
  private let state = Mutex<
    (sent: [String], output: AsyncStream<AgentProcess.Event>.Continuation?)
  >(([], nil))

  var sent: [String] { state.withLock { $0.sent } }
  var isRunning: Bool { true }

  func start() throws -> AsyncStream<AgentProcess.Event> {
    let (stream, continuation) = AsyncStream.makeStream(of: AgentProcess.Event.self)
    state.withLock { $0.output = continuation }
    return stream
  }

  func send(line: Data) throws {
    state.withLock { $0.sent.append(String(decoding: line, as: UTF8.self)) }
  }

  func write(_ line: String) throws {
    let json = try JSONValue.parse(Data(line.utf8))
    _ = state.withLock { $0.output?.yield(.lines([.json(json)], at: .now)) }
  }

  func exit() {
    state.withLock {
      _ = $0.output?.yield(.exited(status: 1, remainder: Data()))
      $0.output?.finish()
    }
  }

  func closeInput() {}
  func terminate() { state.withLock { $0.output?.finish() } }
}

/// The queued card's Edit: the prompt is cancelled in the CLI, and goes back to the composer
/// only once the CLI has let it go.
@MainActor
@Suite("Editing a queued prompt")
struct QueuedEditTests {

  /// A session mid-turn with "second" queued behind it, in a window's row.
  private func queued(attachments: [Attachment] = []) async throws
    -> (ProjectSession, ScriptedTransport, QueuedPrompt)
  {
    let transport = ScriptedTransport()
    let session = AgentSession(folder: FileManager.default.temporaryDirectory, agent: .claude)
    session.executableOverride = URL(filePath: "/usr/bin/true")
    session.accounts = { [] }
    session.makeTransport = { _ in transport }
    await session.spawn()
    session.send("first")
    session.send("second", attachments: attachments)
    let prompt = try #require(session.transcript.queuedPrompts.first)
    return (ProjectSession(session: session), transport, prompt)
  }

  private func settle(until done: () -> Bool) async throws {
    for _ in 0..<50 where !done() { try await Task.sleep(for: .milliseconds(20)) }
  }

  private func cancels(_ transport: ScriptedTransport) -> [JSONValue] {
    transport.sent.compactMap { try? JSONValue.parse(Data($0.utf8)) }
      .filter { $0["request"]?["subtype"]?.stringValue == "cancel_async_message" }
  }

  private func lifecycle(_ prompt: QueuedPrompt, _ state: String) -> String {
    #"{"type":"command_lifecycle","command_uuid":"\#(prompt.uuid)","state":"\#(state)","session_id":"s"}"#
  }

  private func notices(_ item: ProjectSession) -> [String] {
    item.session.transcript.entries.compactMap {
      if case .notice(let text) = $0.kind { text } else { nil }
    }
  }

  @Test func goesBackToTheComposerOnceTheCLILetsItGo() async throws {
    let file = FileManager.default.temporaryDirectory
      .appending(path: "queued-edit-\(UUID().uuidString).txt")
    try Data("notes".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let attachment = try Attachment.file(at: file)
    let (item, transport, prompt) = try await queued(attachments: [attachment])
    defer { item.session.stop() }
    item.draft = "typed since"
    let focus = item.focusRequest

    item.editQueued(prompt)
    item.editQueued(prompt)
    #expect(cancels(transport).count == 1)
    #expect(cancels(transport).first?["request"]?["message_uuid"]?.stringValue == prompt.uuid)
    #expect(item.session.isEditingQueued(prompt))
    // Not before the CLI says so: it may have taken the prompt already.
    #expect(item.draft == "typed since")

    try transport.write(lifecycle(prompt, "cancelled"))
    try await settle { item.draft != "typed since" }
    #expect(item.draft == "second\n\ntyped since")
    // As attached, not as inlined for a prompt sent mid-turn.
    #expect(item.attachments.map(\.block) == [attachment.block])
    #expect(item.focusRequest == focus + 1)
    #expect(item.session.transcript.queuedPrompts.isEmpty)
    #expect(!item.session.isEditingQueued(prompt))
  }

  @Test func aPromptTakenFirstStaysInTheConversation() async throws {
    let (item, transport, prompt) = try await queued()
    defer { item.session.stop() }
    item.editQueued(prompt)
    let id = try #require(cancels(transport).first?["request_id"]?.stringValue)
    try transport.write(
      #"{"type":"control_response","response":{"subtype":"success","request_id":"\#(id)","response":{"cancelled":false}}}"#
    )
    try transport.write(lifecycle(prompt, "started"))
    try await settle { !item.session.isEditingQueued(prompt) }
    #expect(!item.session.isEditingQueued(prompt))
    #expect(item.draft.isEmpty)
    #expect(item.session.transcript.entries.contains { $0.kind == .prompt("second") })
    #expect(notices(item).contains("The message was already taken, so it can't be edited."))
  }

  @Test func aRefusedCancelLeavesItQueuedToTryAgain() async throws {
    let (item, transport, prompt) = try await queued()
    defer { item.session.stop() }
    item.editQueued(prompt)
    let id = try #require(cancels(transport).first?["request_id"]?.stringValue)
    try transport.write(
      #"{"type":"control_response","response":{"subtype":"error","request_id":"\#(id)","error":"no"}}"#
    )
    try await settle { !item.session.isEditingQueued(prompt) }
    #expect(!item.session.isEditingQueued(prompt))
    #expect(item.draft.isEmpty)
    #expect(item.session.transcript.queuedPrompts == [prompt])
    item.editQueued(prompt)
    #expect(cancels(transport).count == 2)
  }

  /// The process went before it answered: what was being edited is not lost.
  @Test func anEndedProcessGivesItBack() async throws {
    let (item, _, prompt) = try await queued()
    item.editQueued(prompt)
    item.session.stop()
    #expect(item.draft == "second")
  }

  /// The CLI died with prompts queued in it: they are the person's to send again, in order.
  @Test func aDeadProcessGivesItsQueueBack() async throws {
    let file = FileManager.default.temporaryDirectory
      .appending(path: "queued-lost-\(UUID().uuidString).txt")
    try Data("notes".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let attachment = try Attachment.file(at: file)
    let (item, transport, _) = try await queued(attachments: [attachment])
    item.session.send("third")
    item.draft = "typed since"

    transport.exit()
    try await settle { item.draft != "typed since" }
    #expect(item.draft == "second\n\nthird\n\ntyped since")
    #expect(item.attachments.map(\.block) == [attachment.block])
    #expect(item.session.transcript.queuedPrompts.isEmpty)
    #expect(
      notices(item).contains("2 queued messages were not sent. They're back in the composer."))
    #expect(item.session.takeUnsentQueued().isEmpty)
  }

  /// One another agent sent is not the person's words.
  @Test func anAgentsQueuedPromptIsNotPutInTheComposer() async throws {
    let (item, transport, _) = try await queued()
    item.session.send(
      "from an agent", origin: PromptOrigin(sessionID: "lead", title: nil, provider: nil))
    transport.exit()
    try await settle { !item.draft.isEmpty }
    #expect(item.draft == "second")
    #expect(notices(item).contains("1 queued message was not sent"))
  }

  /// Gone before the window made its row, as one that ended while the app was away.
  @Test func aRowMadeAfterTheProcessDiedTakesItsQueue() async throws {
    let transport = ScriptedTransport()
    let session = AgentSession(folder: FileManager.default.temporaryDirectory, agent: .claude)
    session.executableOverride = URL(filePath: "/usr/bin/true")
    session.accounts = { [] }
    session.makeTransport = { _ in transport }
    await session.spawn()
    session.send("first")
    session.send("second")
    transport.exit()
    try await settle { session.transcript.queuedPrompts.isEmpty }
    #expect(ProjectSession(session: session).draft == "second")
  }

  /// As the session host's log keeps it, so that a relaunched Drakar still knows.
  @Test func theLogSaysAnAgentSentIt() async throws {
    let (item, transport, person) = try await queued()
    defer { item.session.stop() }
    item.session.send(
      "from an agent", origin: PromptOrigin(sessionID: "lead", title: nil, provider: nil))
    #expect(transport.sent.contains { $0.contains(#""perTaskStopAffordance":true"#) })
    let kept = try JSONDecoder().decode(
      [QueuedPrompt].self, from: JSONEncoder().encode(item.session.transcript.queuedPrompts))
    #expect(kept.map(\.fromAgent) == [nil, true])
    #expect(kept.first == person)
  }

  /// A quit ends a process no host keeps: its queue is on disk for the next launch.
  @Test func aQuitKeepsTheQueueAsADraft() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "queued-quit-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = DraftStore(directory: folder.appending(path: "Drafts"))
    let project = Project(folder: folder, drafts: store)
    let item = project.newSession(agent: .claude, leadsDefaultTeam: false)
    let transport = ScriptedTransport()
    item.session.executableOverride = URL(filePath: "/usr/bin/true")
    item.session.accounts = { [] }
    item.session.makeTransport = { _ in transport }
    await item.session.spawn()
    item.session.send("first")
    item.session.send("second")
    #expect(item.session.transcript.queuedPrompts.count == 1)
    project.stopAll()
    let kept = store.drafts(for: ProjectMemory.path(of: folder, runner: nil))
    #expect(kept.new.map(\.draft.text) == ["second"])
    #expect(Project(folder: folder, drafts: store).sessions.map(\.draft) == ["second"])
  }

  @Test func aPlainCancelPutsNothingBack() async throws {
    let (item, transport, prompt) = try await queued()
    defer { item.session.stop() }
    item.session.cancelQueued(prompt)
    try transport.write(lifecycle(prompt, "cancelled"))
    try await settle { item.session.transcript.queuedPrompts.isEmpty }
    #expect(item.session.transcript.queuedPrompts.isEmpty)
    #expect(item.draft.isEmpty)
  }

  /// Read back from the host's log, the instructions added for the agent and an image's
  /// saved-copy note are not the person's.
  @Test func aReplayedPromptIsReadFromItsCommand() throws {
    let png = try #require(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
      ))
    let image = try Attachment.image(png, name: "dot.png")
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "queued-edit-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sent = Attachment.withSourceNotes([image], savedIn: folder)
    #expect(sent.count == 2)
    let draft = QueuedDraft(
      QueuedPrompt(uuid: "u", text: "second"),
      sentAs: .prompt(
        text: "second\n\nfor the agent", context: [], uuid: "u", attachments: sent))
    #expect(draft.text == "second")
    #expect(draft.attachments.map(\.block) == [image.block])
  }

  /// Only Claude Code's is offered: the card has no Edit elsewhere.
  @Test func isClaudeCodesAlone() {
    #expect(AgentKind.allCases.filter(\.features.editsQueued) == [.claude])
  }
}

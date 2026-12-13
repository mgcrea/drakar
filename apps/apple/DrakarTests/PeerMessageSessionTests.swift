import DrakarKit
import Foundation
import Synchronization
import Testing

@testable import Drakar

/// A process the test writes for: what the session sent it, and lines fed back by hand.
private nonisolated final class ScriptedTransport: ProcessTransport {
  private let state = Mutex<
    (sent: [String], output: AsyncStream<AgentProcess.Event>.Continuation?)
  >(
    ([], nil))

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

  func closeInput() {}
  func terminate() { state.withLock { $0.output?.finish() } }
}

/// The session's side of messages from other sessions that Claude Code held for review: it
/// says at the start that it shows them, answers them only from the person's press, and keeps
/// the always-deliver choice up to date.
@MainActor
@Suite("Held messages in a session")
struct PeerMessageSessionTests {

  static let held =
    #"{"type":"system","subtype":"peer_message_hold","state":"held","hold_id":"h-1","message_uuid":"m-1","from":"drakar (pid 42)","cause":"mode-mismatch","can_deliver":true,"always_scope":"mine","session_class":"asks","preview":{"text":"Run the tests","is_whole":true,"total_chars":13}}"#

  private func session() async -> (AgentSession, ScriptedTransport) {
    let transport = ScriptedTransport()
    let session = AgentSession(folder: FileManager.default.temporaryDirectory, agent: .claude)
    session.executableOverride = URL(filePath: "/usr/bin/true")
    session.accounts = { [] }
    session.makeTransport = { _ in transport }
    await session.spawn()
    return (session, transport)
  }

  private func settle(until done: () -> Bool) async throws {
    for _ in 0..<50 where !done() { try await Task.sleep(for: .milliseconds(20)) }
  }

  private func requests(_ subtype: String, in transport: ScriptedTransport) -> [JSONValue] {
    transport.sent.compactMap { try? JSONValue.parse(Data($0.utf8)) }
      .filter { $0["request"]?["subtype"]?.stringValue == subtype }
  }

  private func reply(
    to request: JSONValue, _ response: String, on transport: ScriptedTransport
  ) throws {
    let id = try #require(request["request_id"]?.stringValue)
    try transport.write(
      #"{"type":"control_response","response":{"subtype":"success","request_id":"\#(id)","response":\#(response)}}"#
    )
  }

  @Test func saysAtTheStartThatItShowsThem() async throws {
    let (session, transport) = await session()
    defer { session.stop() }
    let watching = requests("set_peer_delivery", in: transport)
    #expect(watching.count == 1)
    #expect(watching.first?["request"]?["shows_held_messages"]?.boolValue == true)
  }

  @Test func aHeldMessageWaitsWithoutHoldingUpTheTurnAndIsAnswered() async throws {
    let (session, transport) = await session()
    defer { session.stop() }
    try transport.write(Self.held)
    try await settle { !session.status.pendingPeerMessages.isEmpty }
    let held = try #require(session.status.pendingPeerMessages.first)
    #expect(!session.status.isWaitingOnPerson)

    var replied = 0
    session.onReplied = { replied += 1 }
    session.answer(held, .deliver)
    // Not before the CLI says it took: the hold still waits until then.
    #expect(replied == 0)
    let decide = try #require(requests("decide_held_peer_message", in: transport).first)
    #expect(decide["request"]?["hold_id"]?.stringValue == "h-1")
    #expect(decide["request"]?["decision"]?.stringValue == "deliver")
    try reply(
      to: decide, #"{"outcome":"delivered","always_deliver":{"session":null}}"#, on: transport)
    try await settle { session.status.pendingPeerMessages.isEmpty }
    #expect(session.status.pendingPeerMessages.isEmpty)
    #expect(session.status.alwaysDeliver == nil)
    #expect(replied == 1)
  }

  /// The always choice outlives its process: one started again for the conversation is
  /// given it back with the first `set_peer_delivery`.
  @Test func aRestartedProcessKeepsTheAlwaysChoice() throws {
    let backend = ClaudeBackend()
    let first = ScriptedTransport()
    _ = backend.receive(
      .json(
        try JSONValue.parse(
          Data(
            #"{"type":"control_response","response":{"subtype":"success","request_id":"peers-x","response":{"always_deliver":{"session":{"scope":"mine","made_in":"prompting","session_id":"s-1","paused":false}}}}}"#
              .utf8))), from: first, at: .now)
    let second = ScriptedTransport()
    try backend.started(second, then: nil)
    let watching = try #require(
      second.sent.compactMap { try? JSONValue.parse(Data($0.utf8)) }
        .first { $0["request"]?["subtype"]?.stringValue == "set_peer_delivery" })
    #expect(watching["request"]?["shows_held_messages"]?.boolValue == true)
    #expect(watching["request"]?["session"]?["session_id"]?.stringValue == "s-1")
    #expect(watching["request"]?["session"]?["made_in"]?.stringValue == "prompting")
  }

  @Test func keepsTheAlwaysChoiceUpToDateAndTurnsItOff() async throws {
    let (session, transport) = await session()
    defer { session.stop() }
    // No choice stands: a mode change reads nothing back.
    try transport.write(
      #"{"type":"system","subtype":"status","status":null,"permissionMode":"default"}"#)
    try await Task.sleep(for: .milliseconds(100))
    #expect(requests("set_peer_delivery", in: transport).count == 1)

    try transport.write(Self.held)
    try await settle { !session.status.pendingPeerMessages.isEmpty }
    let held = try #require(session.status.pendingPeerMessages.first)
    session.answer(held, .alwaysInSession(scope: "mine", madeIn: "asks"))
    let decide = try #require(requests("decide_held_peer_message", in: transport).first)
    #expect(decide["request"]?["always"]?["scope"]?.stringValue == "mine")
    try reply(
      to: decide,
      #"{"outcome":"delivered","always_deliver":{"session":{"scope":"mine","paused":false,"session_id":"s","made_in":"asks"}}}"#,
      on: transport)
    try await settle { session.status.alwaysDeliver != nil }
    #expect(session.status.alwaysDeliver == AlwaysDeliver(scope: "mine", paused: false))

    // Bypassing permissions may pause it, which the CLI does not say: it is read again.
    try transport.write(
      #"{"type":"system","subtype":"status","status":null,"permissionMode":"bypassPermissions"}"#)
    try await settle { requests("set_peer_delivery", in: transport).count == 2 }
    let read = try #require(requests("set_peer_delivery", in: transport).last)
    #expect(read["request"]?["shows_held_messages"] == nil)
    #expect(read["request"]?["session"] == nil)
    try reply(
      to: read, #"{"always_deliver":{"session":{"scope":"mine","paused":true}}}"#, on: transport)
    try await settle { session.status.alwaysDeliver?.paused == true }
    #expect(session.status.alwaysDeliver?.paused == true)

    session.stopAlwaysDeliver()
    let off = try #require(requests("set_peer_delivery", in: transport).last)
    #expect(off["request"]?["session"] == .null)
    try reply(to: off, #"{"always_deliver":{"session":null}}"#, on: transport)
    try await settle { session.status.alwaysDeliver == nil }
    #expect(session.status.alwaysDeliver == nil)
  }

  /// The hold an answer is about rides in its request id, which a replay reads back.
  @Test func theHoldRidesInTheRequestID() {
    let id = "held-\(UUID().uuidString)-hold-with-dashes"
    #expect(ClaudeBackend.holdID(inRequestID: id) == "hold-with-dashes")
    #expect(ClaudeBackend.holdID(inRequestID: "held-nope") == nil)
  }
}

import DrakarKit
import Foundation
import Synchronization
import Testing

@testable import Drakar

/// A process the test writes for: what the session sent it, and lines fed back by hand.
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

  func closeInput() {}
  func terminate() { state.withLock { $0.output?.finish() } }
}

/// The session's side of Remote Control: asked for with a click, on once the CLI answers the
/// link, off at once when turned off, and gone with the process or the connection.
@MainActor
@Suite("Remote Control in a session")
struct RemoteControlSessionTests {
  private static let url = "https://claude.ai/code/session_01ABC"

  private func session() async -> (AgentSession, ScriptedTransport) {
    let transport = ScriptedTransport()
    let session = AgentSession(folder: FileManager.default.temporaryDirectory, agent: .claude)
    session.executableOverride = URL(filePath: "/usr/bin/true")
    session.accounts = { [] }
    session.makeTransport = { _ in transport }
    await session.spawn()
    return (session, transport)
  }

  private func requests(_ transport: ScriptedTransport) -> [(id: String, enabled: Bool)] {
    transport.sent.compactMap { line in
      guard let json = try? JSONValue.parse(Data(line.utf8)),
        json["request"]?["subtype"]?.stringValue == "remote_control",
        let id = json["request_id"]?.stringValue,
        let enabled = json["request"]?["enabled"]?.boolValue
      else { return nil }
      return (id, enabled)
    }
  }

  private static func linkReply(_ id: String, epoch: Int = 1) -> String {
    #"{"type":"control_response","response":{"subtype":"success","request_id":"\#(id)","response":{"session_url":"\#(url)","bridge_epoch":\#(epoch),"bridge_session_id":"cse_01ABC"}}}"#
  }

  private func waitFor(_ condition: () -> Bool) async throws {
    for _ in 0..<100 where !condition() {
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  @Test func turnsOnWithTheLinkAndOffAtOnce() async throws {
    let (session, transport) = await session()
    defer { session.stop() }
    #expect(session.offersRemoteControl)
    session.setRemoteControl(true)
    #expect(session.remoteControl == .connecting)
    let on = try #require(requests(transport).first)
    #expect(on.enabled)
    try transport.write(Self.linkReply(on.id))
    try await waitFor { session.remoteControl.link != nil }
    #expect(session.remoteControl.link?.sessionURL.absoluteString == Self.url)
    session.setRemoteControl(false)
    #expect(session.remoteControl == .off)
    #expect(requests(transport).map(\.enabled) == [true, false])
  }

  @Test func aRefusalIsSaidAndLeavesItOff() async throws {
    let (session, transport) = await session()
    defer { session.stop() }
    session.setRemoteControl(true)
    let on = try #require(requests(transport).first)
    try transport.write(
      #"{"type":"control_response","response":{"subtype":"error","request_id":"\#(on.id)","error":"Remote Control cannot be enabled from inside a remote session"}}"#
    )
    try await waitFor { session.remoteControl == .off }
    #expect(session.remoteControl == .off)
    #expect(
      session.transcript.entries.contains {
        if case .notice(let text) = $0.kind {
          text.contains("inside a remote session")
        } else {
          false
        }
      })
  }

  @Test func theAnswerToAnEarlierClickDoesNotUndoALaterOne() async throws {
    let (session, transport) = await session()
    defer { session.stop() }
    session.setRemoteControl(true)
    session.setRemoteControl(false)
    let sent = requests(transport)
    try #require(sent.count == 2)
    // The CLI answered the cancel first, the connection still being made, then the link.
    try transport.write(
      #"{"type":"control_response","response":{"subtype":"success","request_id":"\#(sent[1].id)"}}"#
    )
    try transport.write(Self.linkReply(sent[0].id))
    try await Task.sleep(for: .milliseconds(150))
    #expect(session.remoteControl == .off)
  }

  @Test func isHeldOpenWhileOnSoAQuitOrACloseKeepsTheProcess() async throws {
    let (session, transport) = await session()
    defer { session.stop() }
    #expect(!session.isHeldOpen)
    session.setRemoteControl(true)
    #expect(session.isHeldOpen)
    let on = try #require(requests(transport).first)
    try transport.write(Self.linkReply(on.id))
    try await waitFor { session.remoteControl.link != nil }
    #expect(session.isHeldOpen)
  }

  @Test func theTypedCommandMayNameTheSession() async throws {
    #expect(AgentSession.remoteControlCommandName("/remote-control") == "")
    #expect(
      AgentSession.remoteControlCommandName("  /Remote-Control  Fix the build ") == "Fix the build")
    #expect(AgentSession.remoteControlCommandName("/remote-controls") == nil)
    #expect(AgentSession.remoteControlCommandName("please /remote-control") == nil)
    let (session, transport) = await session()
    defer { session.stop() }
    session.setRemoteControl(true, name: "Fix the build")
    #expect(transport.sent.last?.contains(#""name":"Fix the build""#) == true)
  }

  @Test func aFailedConnectionTurnsItOff() async throws {
    let (session, transport) = await session()
    defer { session.stop() }
    session.setRemoteControl(true)
    let on = try #require(requests(transport).first)
    try transport.write(Self.linkReply(on.id, epoch: 2))
    try await waitFor { session.remoteControl.link != nil }
    // Word about an older connection changes nothing.
    try transport.write(
      #"{"type":"system","subtype":"bridge_state","state":"failed","bridge_epoch":1,"uuid":"u1","session_id":"s"}"#
    )
    try transport.write(
      #"{"type":"system","subtype":"bridge_state","state":"failed","detail":"token expired","bridge_epoch":2,"uuid":"u2","session_id":"s"}"#
    )
    try await waitFor { session.remoteControl == .off }
    #expect(session.remoteControl == .off)
  }

  @Test func asksOnceAProcessStartsWhenThereWasNone() async throws {
    let transport = ScriptedTransport()
    let session = AgentSession(folder: FileManager.default.temporaryDirectory, agent: .claude)
    session.executableOverride = URL(filePath: "/usr/bin/true")
    session.accounts = { [] }
    session.makeTransport = { _ in transport }
    defer { session.stop() }
    session.setRemoteControl(true)
    #expect(session.remoteControl == .connecting)
    try await waitFor { !requests(transport).isEmpty }
    #expect(requests(transport).map(\.enabled) == [true])
    // After `initialize`, so that the process knows its host first.
    #expect(transport.sent.first?.contains(#""initialize""#) == true)
  }

  @Test func theProcessEndingTakesItOff() async throws {
    let (session, transport) = await session()
    session.setRemoteControl(true)
    let on = try #require(requests(transport).first)
    try transport.write(Self.linkReply(on.id))
    try await waitFor { session.remoteControl.link != nil }
    session.stop()
    #expect(session.remoteControl == .off)
  }

  @Test func managedSettingsCanTakeItAwayOrLockIt() async throws {
    let (session, transport) = await session()
    defer { session.stop() }
    try transport.write(
      #"{"type":"control_response","response":{"subtype":"success","request_id":"settings-2","response":{"applied":{},"remote_control_policy_lock_reason":"Your organization turned Remote Control off."}}}"#
    )
    try await waitFor { session.remoteControlLock != nil }
    #expect(session.remoteControlRefusal == "Your organization turned Remote Control off.")
    session.setRemoteControl(true)
    #expect(requests(transport).isEmpty)
    // The typed command has no tooltip to say why.
    #expect(
      session.transcript.entries.contains {
        if case .notice(let text) = $0.kind {
          text == "Your organization turned Remote Control off."
        } else {
          false
        }
      })
    try transport.write(
      #"{"type":"control_response","response":{"subtype":"success","request_id":"init-1","response":{"commands":[],"remote_control_available":false}}}"#
    )
    try await waitFor { !session.offersRemoteControl }
    #expect(!session.offersRemoteControl)
  }

  /// Hidden by default, but never while a session is connected: Turn Off is in it.
  @Test func theButtonShowsWhileOffOnlyWhenAsked() throws {
    let url = try #require(URL(string: "https://claude.ai/code/session_1"))
    let link = RemoteControlLink(sessionURL: url)
    func control(_ state: RemoteControlState) -> RemoteControlControl {
      RemoteControlControl(state: state, refusal: nil, set: { _ in })
    }
    #expect(!control(.off).isShown(whileOff: false))
    #expect(control(.off).isShown(whileOff: true))
    #expect(control(.connecting).isShown(whileOff: false))
    #expect(control(.on(link)).isShown(whileOff: false))
  }

  @Test func aReplayReadsItFromTheLog() async throws {
    let folder = FileManager.default.temporaryDirectory
    let meta = SessionMeta(
      start: AgentStart(
        folder: folder, environment: [:], executableOverride: URL(filePath: "/usr/bin/true"),
        allowsBypass: false),
      windowFolder: folder.path(percentEncoded: false), history: .none)
    let lines = [
      #"{"type":"system","subtype":"init","session_id":"s-1","cwd":"/tmp","model":"claude-haiku-5-5","permissionMode":"default","tools":[]}"#,
      #"{"request":{"enabled":true,"subtype":"remote_control"},"request_id":"remote-on-ABC","type":"control_request"}"#,
      Self.linkReply("remote-on-ABC"),
      #"{"type":"system","subtype":"bridge_state","state":"connected","bridge_epoch":1,"uuid":"u","session_id":"s-1"}"#,
    ]
    let records = lines.enumerated().map { index, line in
      HostRecord(
        offset: UInt64(index * 1000), kind: line.contains("control_request") ? .in : .out,
        time: .now, attached: true, bytes: Data((line + "\n").utf8))
    }
    let replayed = await AgentSession(replaying: records, meta: meta, accounts: { [] })
    #expect(replayed.remoteControl.link?.sessionURL.absoluteString == Self.url)
    // Turned off later in the log: off.
    let offRequest = HostRecord(
      offset: 8000, kind: .in, time: .now, attached: true,
      bytes: Data(
        #"{"request":{"enabled":false,"subtype":"remote_control"},"request_id":"remote-off-DEF","type":"control_request"}"#
          .utf8))
    let off = HostRecord(
      offset: 9000, kind: .out, time: .now, attached: true,
      bytes: Data(
        #"{"type":"control_response","response":{"subtype":"success","request_id":"remote-off-DEF"}}"#
          .utf8))
    let replayedOff = await AgentSession(
      replaying: records + [offRequest, off], meta: meta, accounts: { [] })
    #expect(replayedOff.remoteControl == .off)
  }

  @Test func aReplayFollowsTheSameRuleAsTheLiveSession() async throws {
    let folder = FileManager.default.temporaryDirectory
    let meta = SessionMeta(
      start: AgentStart(
        folder: folder, environment: [:], executableOverride: URL(filePath: "/usr/bin/true"),
        allowsBypass: false),
      windowFolder: folder.path(percentEncoded: false), history: .none)
    func request(_ id: String, _ enabled: Bool) -> String {
      #"{"request":{"enabled":\#(enabled),"subtype":"remote_control"},"request_id":"\#(id)","type":"control_request"}"#
    }
    // On, then cancelled; the cancel answered before the link.
    let log: [(HostRecord.Kind, String)] = [
      (.in, request("remote-on-A", true)),
      (.in, request("remote-off-B", false)),
      (
        .out,
        #"{"type":"control_response","response":{"subtype":"success","request_id":"remote-off-B"}}"#
      ),
      (.out, Self.linkReply("remote-on-A")),
    ]
    let records = log.enumerated().map { index, entry in
      HostRecord(
        offset: UInt64(index * 1000), kind: entry.0, time: .now, attached: true,
        bytes: Data((entry.1 + "\n").utf8))
    }
    let replayed = await AgentSession(replaying: records, meta: meta, accounts: { [] })
    #expect(replayed.remoteControl == .off)
  }
}

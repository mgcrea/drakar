import DrakarKit
import Foundation
import MCPKit
import Testing

@testable import DrakarMCP

/// What `SessionSource` gained for Drakar for iPhone (spec 2026-11-29 §5.1), as the MCP
/// tools show it: cost and last line on a row, whether an attention item can be answered
/// where it is, a start mode behind the permission switch, and a wait that wakes on the
/// source's changes rather than its next look.
@Suite("SessionSource additions")
struct SourceAdditionsTests {
  let source = FakeSessionSource()

  static let id = "aaaaaaaa-1111"

  private static func row(
    _ id: String = id, state: SessionState = .idle, place: SessionPlace = .window,
    costUSD: Double? = nil, lastLine: String? = nil
  ) -> SessionRow {
    SessionRow(
      id: id, agent: .claude, folder: "/Users/me/app", state: state, place: place,
      costUSD: costUSD, lastLine: lastLine)
  }

  private func call(
    _ name: String, _ arguments: MCPKit.JSONValue = [:],
    recheck: Duration = .milliseconds(10)
  ) async -> ToolResult {
    await Tools.table(source: source, recheckInterval: recheck)
      .call(name: name, arguments: arguments, allowWrites: true)
  }

  // MARK: - Rows

  @Test("A row carries its cost and last line, and leaves them out when unknown")
  func costAndLastLine() async {
    source.sessions = [
      Self.row(costUSD: 1.25, lastLine: "Done: the build is green."),
      Self.row("bbbbbbbb-2222"),
    ]
    let rows = await call("drakar_list_sessions").structuredContent?["sessions"]?.arrayValue
    #expect(rows?[0]["costUSD"] == .double(1.25))
    #expect(rows?[0]["lastLine"] == "Done: the build is green.")
    #expect(rows?[1]["costUSD"] == nil)
    #expect(rows?[1]["lastLine"] == nil)
  }

  @Test("The last line is the first line written, trimmed, cut at 140 with an ellipsis")
  func lastLineOf() {
    #expect(SessionRow.lastLine(of: "\n\n  First line.  \nSecond.") == "First line.")
    #expect(SessionRow.lastLine(of: " \n\t\n") == nil)
    let long = String(repeating: "é", count: 300)
    let cut = SessionRow.lastLine(of: long)
    #expect(cut?.count == SessionRow.lastLineLimit)
    #expect(cut?.hasSuffix("…") == true)
  }

  // MARK: - Attention

  @Test("Only a window's session is answerable where it is listed")
  func answerable() async {
    let window = Self.row(state: .waiting)
    let elsewhere = Self.row("bbbbbbbb-2222", state: .waiting, place: .elsewhere)
    var followed = Self.row("cccccccc-3333", state: .waiting)
    followed.followedOnly = true
    source.attentionItems = [
      AttentionItem(session: window, kind: .askedInText, text: "Ship?"),
      AttentionItem(session: elsewhere, kind: .permission),
      AttentionItem(session: followed, kind: .question),
    ]
    let items = await call("drakar_needs_attention").structuredContent?["sessions"]?.arrayValue
    #expect(items?.map { $0["answerable"] } == [true, false, false])
  }

  @Test("A held message is listed by its sender, and no tool answers it")
  func heldMessage() async {
    source.attentionItems = [
      AttentionItem(
        session: Self.row(state: .idle), kind: .heldMessage, text: "drakar (pid 42)", holdID: "h-1")
    ]
    let items = await call("drakar_needs_attention").structuredContent?["sessions"]?.arrayValue
    #expect(items?.first?["kind"] == "held_message")
    #expect(items?.first?["wants"]?["sender"] == "drakar (pid 42)")
    #expect(items?.first?["answerable"] == false)
  }

  @Test("Background sessions are listed only when asked for, after the others")
  func background() async {
    let window = AttentionItem(session: Self.row(state: .waiting), kind: .askedInText)
    let background = AttentionItem(
      session: Self.row("bbbbbbbb-2222", state: .waiting, place: .background), kind: .permission)
    source.attentionItems = [window]
    source.backgroundAttention = [background]

    #expect(await source.attention() == [window])
    #expect(await source.attention(includeBackground: true) == [window, background])
    #expect(!background.answerable)
    // The MCP tool keeps Home's count.
    let listed = await call("drakar_needs_attention").structuredContent?["sessions"]?.arrayValue
    #expect(listed?.count == 1)
  }

  // MARK: - Start mode

  @Test("A start mode is passed on, its name matched whatever its case")
  func startMode() async {
    source.allowsPermissions = true
    for (given, mode) in [("plan", PermissionMode.plan), ("acceptedits", .acceptEdits)] {
      let result = await call(
        "drakar_start_session", ["folder": "/Users/me/app", "prompt": "Go", "mode": .string(given)])
      #expect(!result.isError, "\(given): \(result.text)")
      #expect(source.started?.mode == mode)
    }
    _ = await call("drakar_start_session", ["folder": "/Users/me/app", "prompt": "Go"])
    #expect(source.started?.mode == nil)
  }

  @Test("A mode that decides for the person needs the permission switch; plan does not")
  func startModeGated() async {
    source.allowsPermissions = false
    for mode in ["acceptEdits", "auto", "bypassPermissions"] {
      let result = await call(
        "drakar_start_session", ["folder": "/Users/me/app", "prompt": "Go", "mode": .string(mode)])
      #expect(result.isError, "\(mode)")
      #expect(result.text.contains("Let agents answer permission prompts"), "\(mode)")
    }
    #expect(source.calls.isEmpty)
    for mode in ["default", "plan"] {
      let result = await call(
        "drakar_start_session", ["folder": "/Users/me/app", "prompt": "Go", "mode": .string(mode)])
      #expect(!result.isError, "\(mode): \(result.text)")
    }
  }

  @Test("A mode with read_only, or an unknown mode, is refused before anything starts")
  func startModeRefused() async {
    source.allowsPermissions = true
    var result = await call(
      "drakar_start_session",
      ["folder": "/Users/me/app", "prompt": "Go", "mode": "plan", "read_only": true])
    #expect(result.isError)
    result = await call(
      "drakar_start_session", ["folder": "/Users/me/app", "prompt": "Go", "mode": "yolo"])
    #expect(result.isError)
    #expect(result.text.contains("bypassPermissions"))
    #expect(source.calls.isEmpty)
  }

  // MARK: - Waiting on changes

  @Test("drakar_wait wakes on a change long before its recheck would come")
  func waitWakesOnChange() async throws {
    source.sessions = [Self.row(state: .working)]
    let clock = ContinuousClock()
    let started = clock.now
    async let result = call(
      "drakar_wait", ["until": "turn_end", "timeout_seconds": 20], recheck: .seconds(60))
    // Let the wait take its first look, then move the session and say so.
    while source.changeListenerCount == 0 { try await Task.sleep(for: .milliseconds(5)) }
    try await Task.sleep(for: .milliseconds(20))
    source.sessions = [Self.row(state: .idle)]
    source.emit(.sessions)
    let answer = await result
    #expect(answer.structuredContent?["timedOut"] == false)
    #expect(clock.now - started < .seconds(5))
  }

  @Test("drakar_wait keeps waking on later changes, and lets go of the stream when done")
  func waitWakesAgainAndReleases() async throws {
    source.sessions = [Self.row(state: .working)]
    async let result = call(
      "drakar_wait", ["until": "turn_end", "timeout_seconds": 20], recheck: .seconds(60))
    while source.changeListenerCount == 0 { try await Task.sleep(for: .milliseconds(5)) }
    // A change that moves nothing the wait counts, then one that does.
    try await Task.sleep(for: .milliseconds(20))
    source.emit(.attention)
    try await Task.sleep(for: .milliseconds(50))
    source.sessions = [Self.row(state: .idle)]
    source.emit(.sessions)
    let answer = await result
    #expect(answer.structuredContent?["timedOut"] == false)
    // The tick stream ended with the wait, and with it the reading of `changes()`.
    for _ in 0..<100 where source.changeListenerCount > 0 {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(source.changeListenerCount == 0)
  }

  @Test("A wait with no change still answers at its timeout")
  func waitTimesOutWithoutChanges() async {
    source.sessions = [Self.row(state: .working)]
    let result = await call(
      "drakar_wait", ["until": "turn_end", "timeout_seconds": 1], recheck: .seconds(60))
    #expect(result.structuredContent?["timedOut"] == true)
  }

  // MARK: - Stop and follow, as the fake keeps them

  @Test("Stop and interrupt are different calls")
  func stopIsNotInterrupt() async throws {
    try await source.interrupt(Self.id)
    try await source.stop(Self.id)
    #expect(source.calls == ["interrupt \(Self.id)", "stop \(Self.id)"])
  }
}

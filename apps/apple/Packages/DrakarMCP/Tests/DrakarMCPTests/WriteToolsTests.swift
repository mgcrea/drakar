import DrakarKit
import Foundation
import MCPKit
import Testing

@testable import DrakarMCP

@Suite("Write tools")
struct WriteToolsTests {
  let source = FakeSessionSource()
  var table: ToolTable { Tools.table(source: source, recheckInterval: .milliseconds(5)) }

  static let id = "aaaaaaaa-1111"
  static let names = [
    "drakar_start_session", "drakar_delegate", "drakar_review", "drakar_team",
    "drakar_send_message", "drakar_interrupt",
    "drakar_end_session", "drakar_reload_connectors", "drakar_open_file",
    "drakar_answer_question", "drakar_answer_permission",
  ]

  private func call(_ name: String, _ arguments: MCPKit.JSONValue = [:]) async -> ToolResult {
    await table.call(name: name, arguments: arguments, allowWrites: true)
  }

  private static func row(_ id: String = id, state: SessionState = .idle) -> SessionRow {
    SessionRow(
      id: id, title: "Row", agent: .claude, folder: "/Users/me/app", state: state, place: .window)
  }

  /// One live session, waiting on `pending`.
  private func live(pending: [PendingItem] = []) {
    source.sessions = [Self.row()]
    source.details = [Self.id: SessionDetail(row: Self.row(), pending: pending)]
  }

  /// The id the tools give out for the request `raw` the session waits on, as a caller reads
  /// it; `raw` itself when it waits on none.
  private func requestID(_ raw: String) -> MCPKit.JSONValue {
    .string(shownID(raw))
  }

  private func shownID(_ raw: String) -> String {
    let item = source.details[Self.id]?.pending.first { $0.requestID == raw }
    return item.map { RequestID($0).description } ?? raw
  }

  private static func request(_ toolName: String, _ input: DrakarKit.JSONValue)
    -> PermissionRequest
  {
    PermissionRequest(
      toolName: toolName, input: input, toolUseID: "toolu_1",
      kind: ClaudeTools.kind(name: toolName, input: input))
  }

  static let questionInput: DrakarKit.JSONValue = .object([
    "questions": .array([
      .object([
        "question": .string("Which?"),
        "options": .array([.object(["label": .string("A")]), .object(["label": .string("B")])]),
      ])
    ])
  ])

  private static func elicitation() throws -> Elicitation {
    try #require(
      Elicitation(
        claudeRequest: .object([
          "mcp_server_name": .string("github"),
          "message": .string("Pick a repo"),
          "requested_schema": .object([
            "type": .string("object"),
            "properties": .object(["repo": .object(["type": .string("string")])]),
          ]),
        ])))
  }

  @Test func teamRejectsPartialOrOversizedNotes() async throws {
    let member = MCPKit.JSONValue.string(UUID().uuidString)
    let read = try TeamRequest(["member": member, "after": 3])
    #expect(read.after == 3)
    #expect(read.text == nil)
    #expect(throws: SessionError.self) { try TeamRequest(["member": member, "to": "lead"]) }
    #expect(throws: SessionError.self) { try TeamRequest(["member": member, "after": -1]) }
    #expect(throws: SessionError.self) {
      try TeamRequest([
        "member": member, "to": "lead", "kind": "update",
        "text": .string(String(repeating: "é", count: 1025)),
      ])
    }
    let result = await table.call(
      name: "drakar_team", arguments: ["member": member], allowWrites: false)
    #expect(result.isError)
  }

  // MARK: - The gate

  @Test("Without writes none of the write tools is listed; with writes all are")
  func writesHiddenWithoutGate() {
    let without = table.listing(allowWrites: false).map(\.name)
    #expect(Self.names.allSatisfy { !without.contains($0) })
    let with = table.listing(allowWrites: true).map(\.name)
    #expect(Self.names.allSatisfy { with.contains($0) })
  }

  @Test("writeTools is every tool gated on writes, in table order")
  func writeToolsMatchesGates() {
    let gated = table.listing(allowWrites: true).filter(\.mutates).map(\.name)
    #expect(Tools.writeTools == gated)
    #expect(Set(Self.names).isSubset(of: Set(Tools.writeTools)))
  }

  @Test("Starting and sending are not destructive; interrupting and ending are")
  func annotations() throws {
    for name in [
      "drakar_start_session", "drakar_delegate", "drakar_team", "drakar_send_message",
      "drakar_answer_question",
    ] {
      let tool = try #require(table.tool(named: name))
      #expect(!tool.annotations.readOnlyHint, "\(name)")
      #expect(tool.annotations.destructiveHint == false, "\(name)")
    }
    for name in ["drakar_interrupt", "drakar_end_session"] {
      let tool = try #require(table.tool(named: name))
      #expect(!tool.annotations.readOnlyHint, "\(name)")
      #expect(tool.annotations.destructiveHint == true, "\(name)")
    }
  }

  // MARK: - drakar_start_session

  @Test("A licence that refuses work refuses the start with its own sentence")
  func startRefusedByLicence() async {
    source.refusal = "Your trial has ended."
    let result = await call(
      "drakar_start_session", ["folder": "/Users/me/app", "prompt": "Fix the build"])
    #expect(result.isError)
    #expect(result.text == "Your trial has ended.")
    #expect(source.calls.isEmpty)
  }

  @Test("Codex on the runner is refused")
  func codexOnRunnerRefused() async {
    let result = await call(
      "drakar_start_session",
      ["folder": "/Users/me/app", "runner": "eva", "prompt": "Go", "agent": "codex"])
    #expect(result.isError)
    #expect(
      result.text == "A runner's sessions are Claude Code's: leave agent out or pass \"claude\".")
    #expect(source.calls.isEmpty)
  }

  @Test("A relative folder is refused; ~/ is taken as given")
  func relativeFolderRefused() async {
    var result = await call("drakar_start_session", ["folder": "app", "prompt": "Go"])
    #expect(result.isError)
    #expect(result.text.contains("absolute"))
    #expect(source.calls.isEmpty)

    source.details = ["new-session": SessionDetail(row: Self.row("new-session"))]
    result = await call("drakar_start_session", ["folder": "~/app", "prompt": "Go"])
    #expect(!result.isError)
    #expect(source.started?.folder == "~/app")
  }

  @Test("A start passes what was asked and answers the new session's row")
  func startAnswersRow() async throws {
    source.startedID = "bbbbbbbb-2222"
    source.details = ["bbbbbbbb-2222": SessionDetail(row: Self.row("bbbbbbbb-2222"))]
    let result = await call(
      "drakar_start_session",
      [
        "folder": "/srv/app", "runner": "eva", "prompt": "Fix the build", "agent": "claude",
        "model": "opus",
      ])
    #expect(!result.isError)
    #expect(
      source.started
        == StartRequest(
          folder: "/srv/app", runner: "eva", prompt: "Fix the build", agent: .claude,
          model: "opus"))
    #expect(result.text == "Started bbbbbbbb-2222 in /srv/app.")
    #expect(result.structuredContent?["session"]?["id"] == "bbbbbbbb-2222")
    #expect(result.structuredContent?["session"]?["state"] == "idle")
  }

  @Test("A read-only start reads unasked only while agents may answer permission prompts")
  func startReadOnly() async throws {
    source.startedID = "bbbbbbbb-2222"
    source.allowsPermissions = false
    _ = await call(
      "drakar_start_session",
      ["folder": "/srv/app", "prompt": "Look", "agent": "grok", "read_only": true])
    #expect(source.started?.readOnly == true)
    #expect(source.started?.readsUnasked == false)

    source.allowsPermissions = true
    _ = await call(
      "drakar_start_session",
      ["folder": "/srv/app", "prompt": "Look", "agent": "grok", "read_only": true])
    #expect(source.started?.readsUnasked == true)

    // Not read-only: the switch gives it nothing.
    _ = await call("drakar_start_session", ["folder": "/srv/app", "prompt": "Fix it"])
    #expect(source.started?.readOnly == false)
    #expect(source.started?.readsUnasked == false)
  }

  @Test("A read-only start on the runner is refused before anything starts")
  func startReadOnlyOnRunner() async {
    let result = await call(
      "drakar_start_session",
      ["folder": "/srv/app", "runner": "eva", "prompt": "Look", "read_only": true])
    #expect(result.isError)
    #expect(result.text.contains("can't be read-only"))
    #expect(source.calls.isEmpty)
  }

  @Test(
    "An account is passed on and makes the session Claude Code's, auto whatever its case",
    arguments: [("auto", "auto"), ("AUTO", "auto"), (" a1B2 ", "a1B2")])
  func startOnAccount(given: String, passed: String) async {
    let result = await call(
      "drakar_start_session", ["folder": "/srv/app", "prompt": "Go", "account": .string(given)])
    #expect(!result.isError, "\(result.text)")
    #expect(
      source.started
        == StartRequest(folder: "/srv/app", prompt: "Go", agent: .claude, account: passed))
  }

  @Test("With no account, or a blank one, the start names neither account nor agent")
  func startOnConfiguredAccount() async {
    for arguments: MCPKit.JSONValue in [
      ["folder": "/srv/app", "prompt": "Go"],
      ["folder": "/srv/app", "prompt": "Go", "account": " "],
      ["folder": "/srv/app", "prompt": "Go", "account": nil],
    ] {
      let result = await call("drakar_start_session", arguments)
      #expect(!result.isError, "\(result.text)")
      #expect(source.started == StartRequest(folder: "/srv/app", prompt: "Go"))
    }
  }

  @Test("An account with another agent, on the runner or not a string is refused")
  func startOnAccountRefused() async {
    for agent in ["codex", "agy", "grok"] {
      let result = await call(
        "drakar_start_session",
        ["folder": "/srv/app", "prompt": "Go", "agent": .string(agent), "account": "auto"])
      #expect(result.isError, "\(agent)")
      #expect(result.text.contains("Claude account"), "\(agent)")
    }
    var result = await call(
      "drakar_start_session",
      ["folder": "/srv/app", "prompt": "Go", "runner": "eva", "account": "auto"])
    #expect(result.isError)
    #expect(result.text.contains("runner's own account"))
    result = await call(
      "drakar_start_session", ["folder": "/srv/app", "prompt": "Go", "account": .int(1)])
    #expect(result.isError)
    #expect(source.calls.isEmpty)
  }

  @Test("The source's refusal of an account reaches the caller")
  func startOnUnknownAccount() async {
    source.writeError = SessionError("No matching Claude account.")
    let result = await call(
      "drakar_start_session", ["folder": "/srv/app", "prompt": "Go", "account": "nope"])
    #expect(result.isError)
    #expect(result.text == "No matching Claude account.")
  }

  // MARK: - drakar_send_message

  @Test("A message behind a running turn answers queued")
  func sendQueued() async {
    live()
    source.sendOutcome = .queued
    let result = await call("drakar_send_message", ["session": "aaaaaaaa", "text": "And tests"])
    #expect(!result.isError)
    #expect(result.structuredContent?["outcome"] == "queued")
    #expect(source.calls == ["send \(Self.id) And tests"])
  }

  @Test("An empty message, or a licence that refuses work, sends nothing")
  func sendRefused() async {
    live()
    var result = await call("drakar_send_message", ["session": .string(Self.id), "text": "  "])
    #expect(result.isError)

    source.refusal = "Your trial has ended."
    result = await call("drakar_send_message", ["session": .string(Self.id), "text": "Go"])
    #expect(result.isError)
    #expect(result.text == "Your trial has ended.")
    #expect(source.calls.isEmpty)
  }

  // MARK: - drakar_interrupt, drakar_end_session

  @Test("Interrupt and end pass through, even when the licence refuses work")
  func interruptAndEnd() async {
    live()
    source.refusal = "Your trial has ended."
    var result = await call("drakar_interrupt", ["session": .string(Self.id)])
    #expect(result.structuredContent == ["ok": true])
    result = await call("drakar_end_session", ["session": .string(Self.id)])
    #expect(result.structuredContent == ["ok": true])
    #expect(source.calls == ["interrupt \(Self.id)", "end \(Self.id)"])
  }

  @Test("close_tab reaches the source and the answer says the tab closed")
  func endClosingTab() async {
    live()
    let result = await call(
      "drakar_end_session", ["session": .string(Self.id), "close_tab": .bool(true)])
    #expect(result.structuredContent == ["ok": true])
    #expect(result.text == "Ended \(Self.id) and closed its tab.")
    #expect(source.calls == ["end \(Self.id) closing tab"])
  }

  @Test("reviewed_worker is an optional flag, off by default")
  func reviewedWorkerSchema() throws {
    let tool = try #require(table.tool(named: "drakar_end_session"))
    #expect(tool.properties["reviewed_worker"]?["type"] == "boolean")
    #expect(tool.properties["reviewed_worker"]?["default"] == false)
    #expect(tool.required == ["session"])
  }

  @Test("reviewed_worker goes to the checked end, never the plain one")
  func endReviewedWorker() async {
    live()
    let result = await call(
      "drakar_end_session",
      ["session": .string(Self.id), "close_tab": true, "reviewed_worker": true])
    #expect(result.structuredContent == ["ok": true])
    #expect(result.text == "Ended \(Self.id) and closed its tab.")
    #expect(source.calls == ["end reviewed \(Self.id)"])
  }

  @Test("reviewed_worker false or null ends as before, with close_tab or without")
  func notReviewedWorker() async {
    live()
    for flag in [false, .null] as [MCPKit.JSONValue] {
      _ = await call("drakar_end_session", ["session": .string(Self.id), "reviewed_worker": flag])
      _ = await call(
        "drakar_end_session",
        ["session": .string(Self.id), "close_tab": true, "reviewed_worker": flag])
    }
    let pair = ["end \(Self.id)", "end \(Self.id) closing tab"]
    #expect(source.calls == pair + pair)
  }

  @Test("reviewed_worker without close_tab, or not a boolean, ends nothing")
  func reviewedWorkerRefused() async {
    live()
    for arguments in [
      ["session": .string(Self.id), "reviewed_worker": true],
      ["session": .string(Self.id), "close_tab": false, "reviewed_worker": true],
    ] as [MCPKit.JSONValue] {
      let result = await call("drakar_end_session", arguments)
      #expect(result.isError)
      #expect(result.text == "reviewed_worker needs close_tab true.")
    }
    let result = await call(
      "drakar_end_session",
      ["session": .string(Self.id), "close_tab": true, "reviewed_worker": "yes"])
    #expect(result.isError)
    #expect(result.text == "reviewed_worker must be true or false.")
    #expect(source.calls.isEmpty)
  }

  @Test("The source's refusal to clean up a worker reaches the caller, with no plain end after")
  func reviewedWorkerSourceRefusal() async {
    live()
    source.writeError = SessionError("That worker is still running.")
    let result = await call(
      "drakar_end_session",
      ["session": .string(Self.id), "close_tab": true, "reviewed_worker": true])
    #expect(result.isError)
    #expect(result.text == "That worker is still running.")
    #expect(source.calls == ["end reviewed \(Self.id)"])
  }

  @Test("A source that can't check workers refuses reviewed_worker and ends nothing")
  func reviewedWorkerUnsupported() async {
    live()
    let result = await Tools.table(source: UncheckedSource(base: source)).call(
      name: "drakar_end_session",
      arguments: ["session": .string(Self.id), "close_tab": true, "reviewed_worker": true],
      allowWrites: true)
    #expect(result.isError)
    #expect(result.text == "Drakar can't clean up reviewed workers here.")
    #expect(source.calls.isEmpty)
  }

  @Test("A source's refusal reaches the caller as a tool error")
  func writeErrorSurfaces() async {
    live()
    source.writeError = SessionError("That session is held by another Drakar.")
    let result = await call("drakar_end_session", ["session": .string(Self.id)])
    #expect(result.isError)
    #expect(result.text == "That session is held by another Drakar.")
  }

  // MARK: - drakar_reload_connectors

  @Test("A reload now says so, and passes the message on")
  func reloadNow() async {
    live()
    let result = await call(
      "drakar_reload_connectors", ["session": .string(Self.id), "message": "Go on."])
    #expect(result.structuredContent == ["outcome": "reloaded"])
    #expect(result.text == "Reloaded \(Self.id)'s connectors: it runs in a new process.")
    #expect(source.calls == ["reload \(Self.id) Go on."])
  }

  @Test("A reload mid-turn tells the caller to end its turn")
  func reloadAfterTurn() async {
    live()
    source.reloadOutcome = .afterTurn
    let result = await call("drakar_reload_connectors", ["session": .string(Self.id)])
    #expect(result.structuredContent == ["outcome": "after_turn"])
    #expect(result.text.contains("once its running turn ends"))
    #expect(source.calls == ["reload \(Self.id)"])
  }

  @Test("A reload is refused when the licence refuses work, the source never asked")
  func reloadRefusedByLicence() async {
    live()
    source.refusal = "Your trial has ended."
    let result = await call("drakar_reload_connectors", ["session": .string(Self.id)])
    #expect(result.isError)
    #expect(source.calls.isEmpty)
  }

  // MARK: - drakar_open_file

  @Test("A file opens with its lines selected, ~ expanded")
  func openFileLines() async {
    source.opened = OpenedFile(
      path: "/Users/me/app/a.swift", window: "/Users/me/app", selected: "lines 3–5")
    let result = await call(
      "drakar_open_file",
      ["path": "/Users/me/app/a.swift", "line": .int(3), "end_line": .int(5)])
    #expect(!result.isError)
    #expect(
      result.text
        == "Opened /Users/me/app/a.swift in the editor of the window on /Users/me/app, lines 3–5 selected."
    )
    #expect(
      source.openRequest
        == OpenFileRequest(path: "/Users/me/app/a.swift", selection: .lines(first: 3, last: 5)))
    #expect(result.structuredContent?["selected"] == true)

    _ = await call("drakar_open_file", ["path": "~/notes.md", "bring_forward": false])
    #expect(
      source.openRequest
        == OpenFileRequest(
          path: NSString(string: "~/notes.md").expandingTildeInPath, bringForward: false))
  }

  @Test("A passage is selected by its text, one line alone by line")
  func openFileText() async {
    _ = await call(
      "drakar_open_file", ["path": "/a/b.md", "start_text": "## Plan", "end_text": "## Next"])
    #expect(source.openRequest?.selection == .text(start: "## Plan", end: "## Next"))
    _ = await call("drakar_open_file", ["path": "/a/b.md", "line": .int(7)])
    #expect(source.openRequest?.selection == .lines(first: 7, last: 7))
    // As given: the spaces and line breaks around a passage tell one match from another.
    _ = await call(
      "drakar_open_file", ["path": "/a/b.swift", "start_text": "    return x", "end_text": "\n}"])
    #expect(source.openRequest?.selection == .text(start: "    return x", end: "\n}"))
    let empty = await call("drakar_open_file", ["path": "/a/b.swift", "start_text": ""])
    #expect(!empty.isError)
    #expect(source.openRequest?.selection == nil)
  }

  @Test(
    "Selections that can't be read are refused before the source is asked",
    arguments: [
      ["path": "relative/a.swift"],
      ["path": "/a", "line": .int(2), "start_text": "x"],
      ["path": "/a", "line": .int(5), "end_line": .int(4)],
      ["path": "/a", "line": .int(0)],
      ["path": "/a", "end_line": .int(4)],
      ["path": "/a", "end_text": "x"],
      ["path": "/a", "line": .int(1), "end_text": "x"],
    ] as [MCPKit.JSONValue])
  func openFileRefusals(_ arguments: MCPKit.JSONValue) async {
    let result = await call("drakar_open_file", arguments)
    #expect(result.isError)
    #expect(source.calls.isEmpty)
  }

  @Test("What was not found, and a file shown in its own app, are said")
  func openFileOutcomes() async {
    source.opened = OpenedFile(
      path: "/a/b.swift", window: "/a", notFound: "It has 12 lines: nothing selected.")
    var result = await call("drakar_open_file", ["path": "/a/b.swift", "line": .int(40)])
    #expect(
      result.text
        == "Opened /a/b.swift in the editor of the window on /a. It has 12 lines: nothing selected."
    )
    #expect(result.structuredContent?["selected"] == false)
    source.opened = OpenedFile(path: "/a/shot.png", window: nil)
    result = await call("drakar_open_file", ["path": "/a/shot.png"])
    #expect(result.text == "Opened /a/shot.png in its own app.")
    #expect(result.structuredContent?["window"] == .null)
  }

  // MARK: - drakar_answer_question

  @Test("Answers become the allow's updatedInput, built by Drakar")
  func answerQuestionBuildsInput() async {
    let request = Self.request(UserQuestion.toolName, Self.questionInput)
    live(pending: [.permission(requestID: "q1", request: request)])
    let result = await call(
      "drakar_answer_question",
      ["session": .string(Self.id), "request_id": requestID("q1"), "answers": ["Which?": "B"]])
    #expect(!result.isError)
    #expect(source.calls == ["permission \(Self.id) q1"])
    #expect(
      source.decision
        == .allow(
          updatedInput: UserQuestion.answering(Self.questionInput, with: ["Which?": "B"])))
  }

  @Test("A question needs answers, each one naming a question it asks")
  func answerQuestionNeedsAnswers() async {
    let request = Self.request(UserQuestion.toolName, Self.questionInput)
    live(pending: [.permission(requestID: "q1", request: request)])
    var result = await call(
      "drakar_answer_question", ["session": .string(Self.id), "request_id": requestID("q1")])
    #expect(result.isError)
    result = await call(
      "drakar_answer_question",
      ["session": .string(Self.id), "request_id": requestID("q1"), "answers": ["Where?": "B"]])
    #expect(result.isError)
    #expect(result.text.contains("Where?"))
    result = await call(
      "drakar_answer_question",
      ["session": .string(Self.id), "request_id": requestID("q1"), "answers": [:]])
    #expect(result.text == "Answer every question: \"Which?\" has no answer.")
    #expect(source.calls.isEmpty)
  }

  @Test("A request no longer pending is already answered")
  func answerQuestionAlreadyAnswered() async {
    live()
    let result = await call(
      "drakar_answer_question",
      ["session": .string(Self.id), "request_id": requestID("q1"), "answers": ["Which?": "B"]])
    #expect(result.isError)
    #expect(
      result.text == "Request q1 is no longer waiting: already answered, or the turn ended.")
    #expect(source.calls.isEmpty)
  }

  @Test("A permission prompt is not a question")
  func answerQuestionOnPermissionRefused() async {
    let request = Self.request("Bash", .object(["command": .string("ls")]))
    live(pending: [.permission(requestID: "p1", request: request)])
    let result = await call(
      "drakar_answer_question",
      ["session": .string(Self.id), "request_id": requestID("p1"), "action": "accept"])
    #expect(result.isError)
    #expect(
      result.text
        == "Request \(shownID("p1")) is a permission prompt: use drakar_answer_permission."
    )
    #expect(source.calls.isEmpty)
  }

  @Test("An elicitation declined is declined")
  func elicitationDecline() async throws {
    live(pending: [.elicitation(requestID: "e1", elicitation: try Self.elicitation())])
    let result = await call(
      "drakar_answer_question",
      ["session": .string(Self.id), "request_id": requestID("e1"), "action": "decline"])
    #expect(!result.isError)
    #expect(source.calls == ["elicitation \(Self.id) e1"])
    #expect(source.elicitationAnswer == .decline)
  }

  @Test("An elicitation accepted carries its content across; one with no action is refused")
  func elicitationAccept() async throws {
    live(pending: [.elicitation(requestID: "e1", elicitation: try Self.elicitation())])
    var result = await call(
      "drakar_answer_question", ["session": .string(Self.id), "request_id": requestID("e1")])
    #expect(result.isError)

    result = await call(
      "drakar_answer_question",
      [
        "session": .string(Self.id), "request_id": requestID("e1"), "action": "accept",
        "content": ["repo": "drakar", "stars": 3],
      ])
    #expect(!result.isError)
    #expect(
      source.elicitationAnswer == .accept(["repo": .string("drakar"), "stars": .number(3)]))
  }

  @Test("A form replaced by another server's under the same raw id is no longer waiting")
  func elicitationReplacedUnderTheSameRawID() async throws {
    live(pending: [.elicitation(requestID: "0", elicitation: try Self.elicitation())])
    let read = requestID("0")
    var other = try Self.elicitation()
    other.message = "Delete a repo"
    live(pending: [.elicitation(requestID: "0", elicitation: other)])

    let result = await call(
      "drakar_answer_question",
      ["session": .string(Self.id), "request_id": read, "action": "decline"])
    #expect(result.isError)
    #expect(result.text.hasSuffix("is no longer waiting: already answered, or the turn ended."))
    #expect(source.calls.isEmpty)
    #expect(source.elicitationAnswer == nil)
  }

  @Test("A form accepted needs its values")
  func formAcceptNeedsContent() async throws {
    live(pending: [.elicitation(requestID: "e1", elicitation: try Self.elicitation())])
    let result = await call(
      "drakar_answer_question",
      ["session": .string(Self.id), "request_id": requestID("e1"), "action": "accept"])
    #expect(result.isError)
    #expect(result.text == "Accepting this form needs its values in content.")
    #expect(source.calls.isEmpty)
  }

  @Test("A link can be declined or cancelled, never accepted")
  func linkNotAccepted() async throws {
    for link in ["https://example.com/auth", "vscode://open"] {
      let elicitation = try #require(
        Elicitation(
          claudeRequest: .object([
            "mcp_server_name": .string("github"), "message": .string("Sign in"),
            "mode": .string("url"), "url": .string(link),
          ])))
      live(pending: [.elicitation(requestID: "e1", elicitation: elicitation)])
      let before = source.calls.count
      var result = await call(
        "drakar_answer_question",
        ["session": .string(Self.id), "request_id": requestID("e1"), "action": "accept"])
      #expect(result.isError)
      #expect(
        result.text
          == "This asks the person to open a link; an agent can decline or cancel it, not accept it."
      )
      #expect(source.calls.count == before)

      result = await call(
        "drakar_answer_question",
        ["session": .string(Self.id), "request_id": requestID("e1"), "action": "cancel"])
      #expect(!result.isError)
      #expect(source.elicitationAnswer == .cancel)
    }
  }

  @Test("A form Drakar cannot show can be declined or cancelled, never accepted")
  func unsupportedNotAccepted() async throws {
    let elicitation = try #require(
      Elicitation(
        claudeRequest: .object([
          "mcp_server_name": .string("github"), "message": .string("Pick"),
          "mode": .string("telepathy"),
        ])))
    live(pending: [.elicitation(requestID: "e1", elicitation: elicitation)])
    let result = await call(
      "drakar_answer_question",
      [
        "session": .string(Self.id), "request_id": requestID("e1"), "action": "accept",
        "content": [:],
      ])
    #expect(result.isError)
    #expect(source.calls.isEmpty)
  }
}

/// `base` without `endReviewedWorker`, left to the protocol's default.
private struct UncheckedSource: SessionSource {
  let base: FakeSessionSource

  func sessions(includeEnded: Bool, endedLimit: Int) async -> [SessionRow] {
    await base.sessions(includeEnded: includeEnded, endedLimit: endedLimit)
  }
  func detail(of id: String) async -> SessionDetail? { await base.detail(of: id) }
  func attention(includeBackground: Bool) async -> [AttentionItem] {
    await base.attention(includeBackground: includeBackground)
  }
  func transcript(of id: String) async throws -> Transcript { try await base.transcript(of: id) }
  func projects() async -> [ProjectRow] { await base.projects() }
  func runner() async -> RunnerStatus? { await base.runner() }
  func workRefusal() async -> String? { await base.workRefusal() }
  func permissionsAllowed() async -> Bool { await base.permissionsAllowed() }
  func start(_ request: StartRequest) async throws -> String { try await base.start(request) }
  func send(to id: String, text: String, from author: PromptAuthor, answering askID: String?)
    async throws -> SendOutcome
  {
    try await base.send(to: id, text: text, from: author, answering: askID)
  }
  func interrupt(_ id: String) async throws { try await base.interrupt(id) }
  func stop(_ id: String) async throws { try await base.stop(id) }
  func end(_ id: String, closingTab: Bool) async throws {
    try await base.end(id, closingTab: closingTab)
  }
  func reloadConnectors(_ id: String, message: String?) async throws -> ReloadOutcome {
    try await base.reloadConnectors(id, message: message)
  }
  func answer(_ id: String, requestID: RequestID, with decision: PermissionDecision)
    async throws
  {
    try await base.answer(id, requestID: requestID, with: decision)
  }
  func answer(_ id: String, requestID: RequestID, with answer: ElicitationAnswer) async throws {
    try await base.answer(id, requestID: requestID, with: answer)
  }
  func takeIntoWindow(_ id: String) async throws { try await base.takeIntoWindow(id) }
  func changes() -> AsyncStream<SourceChange> { base.changes() }
  func follow(_ id: String) -> AsyncThrowingStream<Transcript, Error> { base.follow(id) }
}

import DrakarKit
import Foundation
import MCPKit

// The tools that start, steer or answer a session: listed only while Settings › MCP Server ›
// Allow writes is on, each gated `.requiresWrites`.

/// What answering an MCP server's form does, as `drakar_answer_question` takes it.
enum ElicitationAction: String, CaseIterable {
  case accept, decline, cancel
}

extension Tools {

  /// The tools that start, steer or answer a session, which a gateway in front of this server
  /// (Bastion) holds back while its own write switch is off: every tool gated
  /// `.requiresWrites`, in table order. A test keeps the two the same.
  public static let writeTools = [
    "drakar_start_session", "drakar_delegate", "drakar_review", "drakar_team",
    "drakar_send_message", "drakar_interrupt",
    "drakar_end_session", "drakar_reload_connectors", "drakar_open_file",
    "drakar_answer_question", "drakar_answer_permission",
  ]

  /// The write tools, added after the reads in the order `writeTools` lists them.
  static func addWriteTools(to table: inout ToolTable, source: some SessionSource) {
    addStartSession(to: &table, source: source)
    addDelegate(to: &table, source: source)
    addReview(to: &table, source: source)
    addTeam(to: &table, source: source)
    addSendMessage(to: &table, source: source)
    addInterrupt(to: &table, source: source)
    addEndSession(to: &table, source: source)
    addReloadConnectors(to: &table, source: source)
    addOpenFile(to: &table, source: source)
    addAnswerQuestion(to: &table, source: source)
    addAnswerPermission(to: &table, source: source)
  }

  /// `drakar_start_session`'s `read_only`, out of the literal to keep it quick to type-check.
  private static let readOnlyHelp =
    "Start it as a reviewer: it reads the folder and writes nothing in it. Its reads go "
    + "unasked while Let agents answer permission prompts is on, and Claude Code and Codex "
    + "then ask nothing; Grok Build and Antigravity still ask before running a command. "
    + "Left out, it may edit files and asks as the agent's mode says. Not on the runner."

  /// `drakar_start_session`'s `agent`, naming the product behind each value.
  private static let agentHelp =
    "The CLI that runs it: claude (Claude Code), codex (Codex), agy (Antigravity) or grok "
    + "(Grok Build); left out, the one Drakar's Settings pick. A runner session is always "
    + "Claude Code."

  /// `drakar_start_session`'s `mode`.
  private static let modeHelp =
    "The permission mode to start in, as the composer's mode picker sets it; left out, the "
    + "project's. acceptEdits, auto and bypassPermissions let the session do what a prompt "
    + "would ask about, so they need Let agents answer permission prompts on. Not with read_only."

  /// `drakar_start_session`'s `account`.
  private static let accountHelp =
    "The Claude account to run on: auto, for Drakar to pick among the eligible ones, or an id "
    + "from drakar_list_accounts; omit to follow Drakar’s settings. It makes the "
    + "session Claude Code's when agent is left out. Not with another agent, nor on the runner."

  private static func addStartSession(to table: inout ToolTable, source: some SessionSource) {
    table.add(
      MCPTool(
        name: StartedSession.toolName,
        description:
          "Start a session in a project folder and send it its first prompt. It opens "
          + "without taking the keyboard: started by a session in a Drakar window on this Mac, "
          + "as a tab beside that session, in its window, running in the folder given; "
          + "otherwise in the folder's project window, as a tab it does not switch to, a "
          + "window opened for it staying behind. Returns "
          + "once the session has an id, with its row as drakar_list_sessions gives it. "
          + "drakar_list_projects lists the folders and the runner. To hand it work and get "
          + "the answer, call drakar_wait with until turn_end on its id, which gives its reply, "
          + "and end it with drakar_end_session, close_tab true, once you are done with it.",
        properties: [
          "folder": [
            "type": "string",
            "description":
              "The project's folder: an absolute path (~/ is the home folder), the runner's own for a runner session.",
          ],
          "runner": [
            "type": "string",
            "description":
              "The runner's name, to start it on the runner; left out or \"this-mac\", on this Mac.",
          ],
          "prompt": ["type": "string", "description": "The first message."],
          "agent": [
            "type": "string",
            "enum": .array(Agent.allCases.map { .string($0.rawValue) }),
            "description": .string(agentHelp),
          ],
          "model": [
            "type": "string",
            "description":
              "The model to run, as the agent names it (gpt-6.2-astra); left out, the agent's default. For Codex, Antigravity and Grok, a part of only one model's name (luna) is that model, and a name in none or several is refused with the list.",
          ],
          "read_only": ["type": "boolean", "description": .string(readOnlyHelp)],
          "mode": [
            "type": "string",
            "enum": .array(PermissionMode.allCases.map { .string($0.rawValue) }),
            "description": .string(modeHelp),
          ],
          "account": ["type": "string", "description": .string(accountHelp)],
        ],
        required: ["folder", "prompt"],
        gate: .requiresWrites,
        annotations: .mutating(destructive: false, idempotent: false))
    ) { arguments in
      let folder = try Arguments.requiredString(arguments["folder"], name: "folder")
      guard folder.hasPrefix("/") || folder.hasPrefix("~/") || folder == "~" else {
        throw SessionError("folder must be an absolute path, starting with / or ~/.")
      }
      // "this-mac" names this Mac, as drakar_list_sessions's runner filter takes it.
      let runner = try Arguments.string(arguments["runner"], name: "runner")
        .flatMap { matches(nil, runner: $0) ? nil : $0 }
      let prompt = try Arguments.requiredString(arguments["prompt"], name: "prompt")
      var agent = try Arguments.choice(arguments["agent"], name: "agent", as: Agent.self)
      if runner != nil, agent != nil, agent != .claude {
        throw SessionError(
          "A runner's sessions are Claude Code's: leave agent out or pass \"claude\".")
      }
      let account = try Arguments.string(arguments["account"], name: "account").map {
        $0.lowercased() == StartRequest.automaticAccount ? StartRequest.automaticAccount : $0
      }
      if account != nil {
        if runner != nil {
          throw SessionError("A runner's session uses the runner's own account: leave account out.")
        }
        // Drakar's default agent may be another: naming a Claude account asks for Claude Code.
        guard (agent ?? .claude) == .claude else {
          throw SessionError(
            "account picks a Claude account: leave it out, or pass agent \"claude\".")
        }
        agent = .claude
      }
      let model = try Arguments.string(arguments["model"], name: "model")
      let readOnly = try Arguments.bool(arguments["read_only"], name: "read_only") ?? false
      if runner != nil, readOnly {
        throw SessionError("A runner's session can't be read-only: leave read_only out.")
      }
      let mode = try Arguments.choice(arguments["mode"], name: "mode", as: PermissionMode.self)
      if mode != nil, readOnly {
        throw SessionError("A read-only session has its own mode: leave mode out.")
      }
      if let mode, mode.decidesForThePerson, await !source.permissionsAllowed() {
        throw SessionError(
          "mode \(mode.rawValue) lets the session do what a permission prompt would ask about, "
            + "which needs Let agents answer permission prompts in Drakar's Settings › MCP "
            + "Server. Leave mode out, or pass default or plan.")
      }
      if let refusal = await source.workRefusal() { throw SessionError(refusal) }

      // Unasked reads give a caller nothing it could not take by answering the prompts.
      let readsUnasked = readOnly ? await source.permissionsAllowed() : false
      let id = try await source.start(
        StartRequest(
          folder: folder, runner: runner, prompt: prompt, agent: agent, model: model,
          readOnly: readOnly, readsUnasked: readsUnasked, mode: mode, account: account))
      // Started and gone again before it could be read: the id is still the answer.
      let session = await source.detail(of: id).map { Encoding.row($0.row) } ?? ["id": .string(id)]
      return .answer(StartedSession.lede(sessionID: id, folder: folder), ["session": session])
    }
  }

  /// `drakar_delegate`'s arguments, all of them: any other is refused.
  private static let delegateArguments: Set<String> = ["lead", "role", "prompt", "choice"]

  private static func addDelegate(to table: inout ToolTable, source: some SessionSource) {
    table.add(
      MCPTool(
        name: "drakar_delegate",
        description:
          "Hand a piece of work to a new session of your team, when you are the lead of a tab "
          + "with one. For Parallel roles, call once per worker. Leave choice out: Drakar picks "
          + "among the role's agents by the usage each has left. Workers share your project. "
          + "Use only enabled roles. research, fact_research and review are read-only. Implementation and testing may "
          + "edit files. Returns once the session has an id, with its row as "
          + "drakar_list_sessions gives it. Then call drakar_wait with until settled on that "
          + "id, again while it answers timedOut: it gives the session's reply. Then follow your "
          + "team's cleanup instructions. Only when they ask you to end workers after review, "
          + "and you have reviewed this one's work and it succeeded, call drakar_end_session "
          + "with close_tab and reviewed_worker true; otherwise leave the session open. Refused "
          + "when the tab has no team, or the team is at its limit.",
        properties: [
          "lead": [
            "type": "string", "format": "uuid",
            "description":
              "Your own tab's id, the UUID Drakar gave you as the lead; not a session id.",
          ],
          "choice": [
            "type": "string", "minLength": 1,
            "description":
              "Exact agent/model from this Parallel role, e.g. claude/default. Only when the task needs that one.",
          ],
          "role": [
            "type": "string",
            "enum": .array(DelegateRole.allCases.map { .string($0.rawValue) }),
            "description": "The kind of work, which picks who does it.",
          ],
          "prompt": [
            "type": "string",
            "description":
              "The first message. The session sees none of your conversation: say all it needs.",
          ],
        ],
        required: ["lead", "role", "prompt"],
        gate: .requiresWrites,
        annotations: .mutating(destructive: false, idempotent: false))
    ) { arguments in
      // Said rather than ignored: a caller that named a model would think it got it.
      let extra = (arguments.objectValue ?? [:]).keys
        .filter { !delegateArguments.contains($0) }.sorted()
      guard extra.isEmpty else {
        throw SessionError(
          "drakar_delegate takes lead, role, prompt and optional choice. Leave "
            + "out: \(extra.joined(separator: ", ")).")
      }
      let given = try Arguments.requiredString(arguments["lead"], name: "lead")
      guard let lead = UUID(uuidString: given) else {
        throw SessionError("lead must be your tab's id, a UUID.")
      }
      guard
        let role = try Arguments.choice(arguments["role"], name: "role", as: DelegateRole.self)
      else {
        throw SessionError("Give role: research, implementation, review, fact_research or testing.")
      }
      let prompt = try Arguments.requiredString(arguments["prompt"], name: "prompt")
      if let refusal = await source.workRefusal() { throw SessionError(refusal) }

      let choice = try Arguments.string(arguments["choice"], name: "choice")
      let id = try await source.delegate(
        lead: lead.uuidString, role: role.rawValue, prompt: prompt,
        readsUnasked: await source.permissionsAllowed(), choice: choice)
      // The lede and `session` of drakar_start_session, which the agent map reads. Gone again
      // before it could be read, the session's folder is unknown: the id is still the answer.
      let row = await source.detail(of: id)?.row
      let folder = row.map { $0.cwd ?? $0.folder } ?? "the lead's project"
      return .answer(
        StartedSession.lede(sessionID: id, folder: folder),
        ["session": row.map(Encoding.row) ?? ["id": .string(id)]])
    }
  }

  private static func addSendMessage(to table: inout ToolTable, source: some SessionSource) {
    table.add(
      MCPTool(
        name: "drakar_send_message",
        description:
          "Send a session a message, as its composer does: now when it can take one, queued "
          + "behind the running turn when one runs. A session held in the background is taken "
          + "back into its project's window first, and an ended one resumed there, without "
          + "taking the keyboard. Refused when the session is read-only, or held by another "
          + "Drakar or runs elsewhere. Returns outcome: sent or queued.",
        properties: [
          "session": sessionArgument,
          "text": ["type": "string", "description": "The message."],
        ],
        required: ["session", "text"],
        gate: .requiresWrites,
        annotations: .mutating(destructive: false, idempotent: false))
    ) { arguments in
      let id = try await Arguments.session(arguments["session"], in: source)
      let text = try Arguments.requiredString(arguments["text"], name: "text")
      if let refusal = await source.workRefusal() { throw SessionError(refusal) }
      let outcome = try await source.send(to: id, text: text)
      let lede =
        outcome == .queued ? "Queued for \(id), behind its running turn." : "Sent to \(id)."
      return .answer(lede, ["outcome": .string(outcome.rawValue)])
    }
  }

  private static func addInterrupt(to table: inout ToolTable, source: some SessionSource) {
    table.add(
      MCPTool(
        name: "drakar_interrupt",
        description:
          "End a session's running turn, as Escape does. Messages queued behind it stay "
          + "queued.",
        properties: ["session": sessionArgument],
        required: ["session"],
        gate: .requiresWrites,
        annotations: .mutating(destructive: true, idempotent: true))
    ) { arguments in
      let id = try await Arguments.session(arguments["session"], in: source)
      try await source.interrupt(id)
      return .answer("Interrupted \(id).", ["ok": true])
    }
  }

  private static func addEndSession(to table: inout ToolTable, source: some SessionSource) {
    table.add(
      MCPTool(
        name: "drakar_end_session",
        description:
          "End a session, as End Session does: its process stops and its tab stays, listed "
          + "as ended, and a later drakar_send_message resumes it (a runner session starts "
          + "anew). With close_tab its tab closes too, as Close Tab does, and it is listed with "
          + "the ended sessions. A runner session ends on the runner. Refused for a session "
          + "held by another Drakar or running elsewhere, and with close_tab for a tab holding "
          + "a message the person typed and has not sent. With reviewed_worker it ends only a "
          + "worker of your team that Drakar finds safe to clean up, and is refused otherwise.",
        properties: [
          "session": sessionArgument,
          "close_tab": [
            "type": "boolean", "default": false,
            "description":
              "Close its tab too: for a session you started and are done with, out of the person's tabs.",
          ],
          "reviewed_worker": [
            "type": "boolean", "default": false,
            "description":
              "True only for a session drakar_delegate started, whose work succeeded and you have reviewed, when your team's instructions say to end workers after review. Needs close_tab true.",
          ],
        ],
        required: ["session"],
        gate: .requiresWrites,
        annotations: .mutating(destructive: true, idempotent: true))
    ) { arguments in
      let id = try await Arguments.session(arguments["session"], in: source)
      let closeTab = try Arguments.bool(arguments["close_tab"], name: "close_tab") ?? false
      let reviewedWorker =
        try Arguments.bool(arguments["reviewed_worker"], name: "reviewed_worker") ?? false
      if reviewedWorker {
        guard closeTab else { throw SessionError("reviewed_worker needs close_tab true.") }
        // Never falls back to `end`, which checks nothing about the worker.
        try await source.endReviewedWorker(id)
      } else {
        try await source.end(id, closingTab: closeTab)
      }
      return .answer(closeTab ? "Ended \(id) and closed its tab." : "Ended \(id).", ["ok": true])
    }
  }

  private static func addReloadConnectors(to table: inout ToolTable, source: some SessionSource) {
    table.add(
      MCPTool(
        name: "drakar_reload_connectors",
        description:
          "Reload a Claude Code session's MCP servers, as its Reload Connectors does: its "
          + "process ends and the session resumes in a new one, which reads the MCP config "
          + "again, so servers added or turned on since it started connect (one installed "
          + "through Bastion, say). To reload your own session, pass the id that echo "
          + "$CLAUDE_CODE_SESSION_ID prints in your shell. Mid-turn, as your own call is, the "
          + "reload waits for the turn to end, then the session is sent message, by default "
          + "a note that its connectors were reloaded, so it carries on with the new tools: "
          + "end your turn after this call rather than waiting for them in it. Between turns "
          + "it reloads now, and message is sent only when given. Approvals given for the "
          + "session only are lost, as End Session loses them. Claude Code sessions on this "
          + "Mac only; refused under Remote Control, and within a minute of the session's "
          + "last reload. Returns outcome: reloaded or after_turn.",
        properties: [
          "session": sessionArgument,
          "message": [
            "type": "string",
            "description":
              "What the session is sent once reloaded. Left out, a note saying so when it was mid-turn, nothing when it was between turns.",
          ],
        ],
        required: ["session"],
        gate: .requiresWrites,
        annotations: .mutating(destructive: false, idempotent: false))
    ) { arguments in
      let id = try await Arguments.session(arguments["session"], in: source)
      let message = try Arguments.string(arguments["message"], name: "message")
      if let refusal = await source.workRefusal() { throw SessionError(refusal) }
      let outcome = try await source.reloadConnectors(id, message: message)
      let lede =
        outcome == .afterTurn
        ? "\(id)'s connectors reload once its running turn ends; end yours now if it is this "
          + "one."
        : "Reloaded \(id)'s connectors: it runs in a new process."
      return .answer(lede, ["outcome": .string(outcome.rawValue)])
    }
  }

  private static func addOpenFile(to table: inout ToolTable, source: some SessionSource) {
    table.add(
      MCPTool(
        name: "drakar_open_file",
        description:
          "Show the person a file of this Mac in Drakar's editor, as a tab of the window whose "
          + "folder holds it (else the window they used last), and select lines or a passage "
          + "in it: the code a finding is about, the plan you wrote. Its window comes to the "
          + "front without taking the keyboard from the app they are in. A file no text view "
          + "shows (an image, a PDF) opens in its own app. Changes nothing on disk.",
        properties: [
          "path": [
            "type": "string",
            "description": "The file: an absolute path (~/ is the home folder).",
          ],
          "line": [
            "type": "integer", "minimum": 1,
            "description": "The first line to select, 1-based.",
          ],
          "end_line": [
            "type": "integer", "minimum": 1,
            "description": "The last line to select, with line; left out, line alone.",
          ],
          "start_text": [
            "type": "string",
            "description": "Text to select, its first match; instead of line.",
          ],
          "end_text": [
            "type": "string",
            "description":
              "With start_text: the selection runs on through this text's first match after it.",
          ],
          "bring_forward": [
            "type": "boolean", "default": true,
            "description":
              "Bring its window to the front; false opens the tab and leaves windows as they are.",
          ],
        ],
        required: ["path"],
        gate: .requiresWrites,
        annotations: .mutating(destructive: false, idempotent: true))
    ) { arguments in
      let path = try Arguments.requiredString(arguments["path"], name: "path")
      guard path.hasPrefix("/") || path.hasPrefix("~/") else {
        throw SessionError("path must be an absolute path, starting with / or ~/.")
      }
      let line = try Arguments.int(arguments["line"], name: "line")
      let endLine = try Arguments.int(arguments["end_line"], name: "end_line")
      let startText = try Arguments.verbatim(arguments["start_text"], name: "start_text")
      let endText = try Arguments.verbatim(arguments["end_text"], name: "end_text")
      let bringForward =
        try Arguments.bool(arguments["bring_forward"], name: "bring_forward") ?? true
      let selection: OpenFileRequest.Selection?
      switch (line, startText) {
      case (.some, .some):
        throw SessionError("Pass line or start_text, not both.")
      case (.some(let line), nil):
        guard endText == nil else { throw SessionError("end_text goes with start_text.") }
        let last = endLine ?? line
        guard line >= 1, last >= line else {
          throw SessionError("line must be 1 or more, and end_line no less than line.")
        }
        selection = .lines(first: line, last: last)
      case (nil, .some(let start)):
        guard endLine == nil else { throw SessionError("end_line goes with line.") }
        selection = .text(start: start, end: endText)
      case (nil, nil):
        guard endLine == nil else { throw SessionError("end_line goes with line.") }
        guard endText == nil else { throw SessionError("end_text goes with start_text.") }
        selection = nil
      }
      let expanded = NSString(string: path).expandingTildeInPath
      let opened = try await source.openFile(
        OpenFileRequest(path: expanded, selection: selection, bringForward: bringForward))
      var lede =
        opened.window == nil
        ? "Opened \(opened.path) in its own app."
        : "Opened \(opened.path) in the editor of the window on \(opened.window ?? "")"
          + (opened.selected.map { ", \($0) selected." } ?? ".")
      if let notFound = opened.notFound { lede += " \(notFound)" }
      return .answer(
        lede,
        [
          "path": .string(opened.path), "window": Encoding.string(opened.window),
          "selected": .bool(opened.selected != nil),
        ])
    }
  }

  private static func addAnswerQuestion(to table: inout ToolTable, source: some SessionSource) {
    table.add(
      MCPTool(
        name: "drakar_answer_question",
        description:
          "Answer a question a session is waiting on, by its requestId from "
          + "drakar_needs_attention or drakar_get_session. A question (AskUserQuestion) takes "
          + "answers: every question's text to the label chosen, or to text of your own; "
          + "several labels of a multiSelect question joined with \", \". An MCP server's form "
          + "(an elicitation) takes action, and content with the form's values on accept; one "
          + "that asks the person to open a link can be declined or cancelled, not accepted. A "
          + "permission prompt is answered with drakar_answer_permission instead.",
        properties: [
          "session": sessionArgument,
          "request_id": [
            "type": "string", "description": "The request's requestId, passed back as given.",
          ],
          "answers": [
            "type": "object", "additionalProperties": ["type": "string"],
            "description": "For a question: each question's text to its answer.",
          ],
          "action": [
            "type": "string",
            "enum": .array(ElicitationAction.allCases.map { .string($0.rawValue) }),
            "description":
              "For a form: accept with content, decline, or cancel (dismiss without a choice).",
          ],
          "content": [
            "type": "object",
            "description": "For a form accepted: each field's key to its value.",
          ],
        ],
        required: ["session", "request_id"],
        gate: .requiresWrites,
        annotations: .mutating(destructive: false, idempotent: false))
    ) { arguments in
      let id = try await Arguments.session(arguments["session"], in: source)
      let requestID = try Arguments.requiredString(arguments["request_id"], name: "request_id")
      let (item, named) = try await source.pending(requestID, of: id)
      switch item {
      case .permission(_, let permission):
        guard permission.isChoice else {
          throw SessionError(
            "Request \(requestID) is a permission prompt: use drakar_answer_permission.")
        }
        // The input sent back is the request's own with the answers added, never taken from
        // the caller, as the question panel and the phone answer.
        let answers = try questionAnswers(arguments["answers"], to: permission)
        try await source.answer(
          id, requestID: named, with: try QuestionAnswers.decision(answers, for: permission))
      case .elicitation(_, let elicitation):
        let answer = try elicitationAnswer(
          arguments["action"], content: arguments["content"], to: elicitation)
        try await source.answer(id, requestID: named, with: answer)
      }
      return .answer("Answered \(requestID).", ["ok": true])
    }
  }

  /// `value` read as each question's text to its answer. `QuestionAnswers.decision` then
  /// checks them against what `request` asks.
  static func questionAnswers(_ value: MCPKit.JSONValue?, to request: PermissionRequest) throws
    -> [String: String]
  {
    guard let value, !value.isNull else {
      throw SessionError(
        "Give answers: each question's text to its answer. It asks "
          + "\(QuestionAnswers.asked(request)).")
    }
    guard let fields = value.objectValue else {
      throw SessionError("answers must be an object of each question's text to its answer.")
    }
    var answers: [String: String] = [:]
    for (question, answer) in fields {
      // An empty answer reads as none, and is refused as unanswered by `QuestionAnswers`.
      if let text = try Arguments.string(answer, name: "Each answer") { answers[question] = text }
    }
    return answers
  }

  /// An elicitation's answer from `action` and, on accept, `content` (the form's values). Only
  /// a form is accepted, as its card accepts only a form: a link is the person's to open, and
  /// a request Drakar cannot show can only be declined.
  static func elicitationAnswer(
    _ action: MCPKit.JSONValue?, content: MCPKit.JSONValue?, to elicitation: Elicitation
  ) throws -> ElicitationAnswer {
    guard let action = try Arguments.choice(action, name: "action", as: ElicitationAction.self)
    else {
      throw SessionError("Give action: accept, decline or cancel.")
    }
    switch action {
    case .decline: return .decline
    case .cancel: return .cancel
    case .accept:
      switch elicitation.content {
      case .form: break
      case .url, .nonWebLink:
        throw SessionError(
          "This asks the person to open a link; an agent can decline or cancel it, not accept it.")
      case .unsupported:
        throw SessionError(
          "Drakar cannot show this request, so it can be declined or cancelled, not accepted.")
      }
      guard let content, !content.isNull else {
        throw SessionError("Accepting this form needs its values in content.")
      }
      guard let fields = content.objectValue else {
        throw SessionError("content must be an object of the form's field keys to their values.")
      }
      return .accept(fields.mapValues(JSONBridge.drakar))
    }
  }

  // MARK: - Permissions

  private static func addAnswerPermission(to table: inout ToolTable, source: some SessionSource) {
    table.add(
      MCPTool(
        name: "drakar_answer_permission",
        description:
          "Allow or deny a tool call a session is waiting on, by its requestId from "
          + "drakar_needs_attention or drakar_get_session. The call runs with the input it "
          + "asked for. always applies some of the request's own suggestions, by index: only "
          + "those it lists, each lasting no longer than the session. A plan (ExitPlanMode) "
          + "allowed runs with every edit still asking; denied with a message, it keeps "
          + "planning, message being what to change; denied without one, its turn ends. "
          + "interrupt does not apply to a plan. Needs Let agents answer permission prompts in "
          + "Drakar's Settings › MCP Server. A question or an MCP server's form is answered "
          + "with drakar_answer_question instead.",
        properties: [
          "session": sessionArgument,
          "request_id": [
            "type": "string", "description": "The request's requestId, passed back as given.",
          ],
          "decision": [
            "type": "string",
            "enum": .array(PermissionAnswer.Verdict.allCases.map { .string($0.rawValue) }),
          ],
          "message": [
            "type": "string",
            "description": "On deny, the reason the session's model is told.",
          ],
          "interrupt": [
            "type": "boolean", "default": false,
            "description": "On deny, end the session's turn too. Not for a plan.",
          ],
          "always": [
            "type": "array", "items": ["type": "integer", "minimum": 0],
            "description":
              "On allow, the indices of the request's suggestions to apply for the session.",
          ],
        ],
        required: ["session", "request_id", "decision"],
        gate: .requiresWrites,
        annotations: .mutating(destructive: false, idempotent: false))
    ) { arguments in
      guard await source.permissionsAllowed() else {
        throw SessionError(
          "Answering permission prompts is off. The person can turn on \"Let agents answer "
            + "permission prompts\" in Drakar's Settings › MCP Server.")
      }
      let id = try await Arguments.session(arguments["session"], in: source)
      let requestID = try Arguments.requiredString(arguments["request_id"], name: "request_id")
      guard
        let verdict = try Arguments.choice(
          arguments["decision"], name: "decision", as: PermissionAnswer.Verdict.self)
      else {
        throw SessionError("Give decision: allow or deny.")
      }
      let message = try Arguments.string(arguments["message"], name: "message")
      let interrupt = try Arguments.bool(arguments["interrupt"], name: "interrupt") ?? false
      let always = try indices(arguments["always"], name: "always")

      let (item, named) = try await source.pending(requestID, of: id)
      guard case .permission(_, let request) = item else {
        throw SessionError(
          "Request \(requestID) is an MCP server's form: use drakar_answer_question.")
      }
      // Trust lets a folder's hooks and MCP servers run: the person decides it, in Drakar.
      guard !request.isFolderTrust else {
        throw SessionError(
          "Request \(requestID) asks the person to trust a folder for Grok. Only they can "
            + "answer it, in Drakar's window.")
      }
      let decision = try PermissionAnswer.decision(
        for: request, verdict: verdict, message: message, interrupt: interrupt, always: always)
      try await source.answer(id, requestID: named, with: decision)
      return .answer(
        "\(verdict == .allow ? "Allowed" : "Denied") \(requestID).", ["ok": true])
    }
  }

  /// A list of whole numbers; empty when absent or null.
  static func indices(_ value: MCPKit.JSONValue?, name: String) throws -> [Int] {
    guard let value, !value.isNull else { return [] }
    guard let items = value.arrayValue else {
      throw SessionError("\(name) must be a list of suggestion indices.")
    }
    return try items.map { item in
      guard let index = try Arguments.int(item, name: name) else {
        throw SessionError("\(name) must be a list of suggestion indices.")
      }
      return index
    }
  }
}

extension PermissionMode {
  /// A mode in which the session does, unasked, what a permission prompt would otherwise put
  /// to the person: an agent may start one only while it may answer those prompts itself.
  public var decidesForThePerson: Bool {
    switch self {
    case .ask, .plan: false
    case .acceptEdits, .auto, .bypass: true
    }
  }
}

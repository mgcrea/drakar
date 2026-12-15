import Foundation

/// One Antigravity session over `agy acp` (docs/agy-acp.md), with no process: each command
/// given and each line read returns what to write, what the conversation shows, and what the
/// session learns. `AgyBackend` (the app) writes the lines; tests drive this directly.
///
/// One process, one ACP session: `initialize` first, then `session/new` (or `session/resume`
/// when resuming) on the first prompt. Mid-turn prompts are queued client-side so they can be
/// cancelled individually, dropped by Stop, or run next after Esc or turn completion.
public struct AgySession: Sendable {
  public enum Command: Sendable, Equatable {
    case prompt(input: JSONValue, uuid: String)
    /// A prompt that is the agent's own `/compact`, which both agents list: sent as typed, and
    /// shown compacting until its turn ends. Grok says when it compacted; Antigravity says
    /// nothing, so a turn of it that ends normally is taken as done.
    case compact(input: JSONValue, uuid: String)
    case answer(requestID: String, decision: PermissionDecision)
    case answerElicitation(requestID: String, answer: ElicitationAnswer)
    /// Stop: cancels the running turn and drops queued prompts.
    case interrupt(cancelQueued: Bool)
    case cancelQueued(uuid: String)
    case setMode(PermissionMode)
    case setModel(String)
    case setEffort(String)
  }

  public enum Signal: Sendable, Equatable {
    case models([ModelOption])
    case session(id: String)
    case modeAdopted(String)
    case settingsApplied(effort: String?, model: String?)
    case commands([SkillEntry])
    case changeAnswered(requestID: String, refusal: String?)
    case unusable(String)
  }

  public struct Step: Sendable, Equatable {
    public var writes: [JSONValue] = []
    public var events: [AgentEvent] = []
    public var signals: [Signal] = []
    /// The RPC request id for a live `setMode`, `setModel`, or `setEffort` call.
    public var requestID: String?

    public init() {}
  }

  /// `asksFolderTrust` tells Grok that Drakar answers `_x.ai/folder_trust/request`; without
  /// it Grok asks nothing and an untrusted folder's AGENTS.md, skills, hooks and MCP servers
  /// stay unloaded (docs/agy-acp.md, "Grok folder trust").
  public static func initializeParams(version: String, asksFolderTrust: Bool = false) -> JSONValue {
    var capabilities: [String: JSONValue] = [
      "fs": .object(["readTextFile": .bool(false), "writeTextFile": .bool(false)]),
      "terminal": .bool(false),
      "elicitation": .object(["form": .object([:])]),
    ]
    if asksFolderTrust {
      capabilities["_meta"] = .object([
        "x.ai/folderTrust": .object(["interactive": .bool(true)])
      ])
    }
    return .object([
      "protocolVersion": .number(1),
      "clientCapabilities": .object(capabilities),
      "clientInfo": .object([
        "name": .string("drakar"),
        "version": .string(version),
      ]),
    ])
  }

  public static let notSignedIn = String(
    localized: "Antigravity isn't signed in. Run `agy` in a terminal to sign in, then send again.")
  public static let noSession = String(localized: "Antigravity opened no session. Send again.")

  private enum Call: Sendable {
    case initialize
    case openSession
    case prompt
    case setMode(PermissionMode)
    case setConfig
    case initialConfig
    /// Closing the session opened before the folder was trusted; its answer is not read.
    case closeSession
  }

  /// Grok's question whether to trust the folder, and what waits on it.
  private struct TrustQuestion: Sendable {
    var id: AgyRPC.ID
    var folder: String
    /// The `session/new` answer that arrived while the question was open, held with the
    /// prompts behind it: once the folder is trusted, a new session replaces it, since Grok
    /// loads AGENTS.md and skills only when a session opens.
    var heldOpen: JSONValue?
  }

  private struct Waiting: Sendable {
    var input: JSONValue
    var uuid: String
    var compacts = false
  }

  private struct Approval: Sendable {
    var id: AgyRPC.ID
    var options: [AgyPolicy.Option]
  }

  private let isGrok: Bool
  private var name: String { isGrok ? "Grok" : "Antigravity" }
  private let cwd: String
  private let version: String
  private var sessionID: String?
  private let forking: Bool
  private var agentVersion: String?
  private var isInitialized = false
  private var isSessionReady = false
  private var isOpeningSession = false
  private var isTurnRunning = false
  /// The running turn is one Grok Build started itself, to read the report of a background
  /// task that ended: no `session/prompt` answers it, its `turn_completed` ends it.
  private var isWokenTurn = false
  /// A background task ended while a turn ran and Grok Build will start a turn to read its
  /// report (`will_wake`): that turn starts as the running one ends, so nothing takes the
  /// session for done in between.
  private var wakesAfterTurn = false
  /// The `promptId` of the turn Drakar's own prompt ran, whose late `turn_completed` must not
  /// end a woken turn.
  private var promptTurnID: String?
  /// The prompt's turn said `turn_completed`, though its `session/prompt` is not answered yet.
  private var promptTurnCompleted = false
  private var cancelsWhenStarted = false
  /// The running turn is a `/compact`.
  private var isCompacting = false
  /// The agent said the running `/compact` compacted.
  private var compactionReported = false
  private var calls = AgyRPC.Calls<Call>()
  private var translator = AgyTranslator()
  private var knownModels: [ModelOption] = []
  /// Prompts sent before the session opened.
  private var beforeSession: [Waiting] = []
  /// Prompts queued behind a running turn, oldest first.
  private var queued: [Waiting] = []
  /// Pending `session/request_permission` requests by their text id.
  private var approvals: [String: Approval] = [:]
  /// Pending `ask_question` prompts arrived via `elicitation/create`, by their text id.
  private var questionPrompts: [String: AgyQuestionPrompt] = [:]
  /// Pending generic MCP `elicitation/create` requests, by their text id.
  private var elicitations: [String: AgyRPC.ID] = [:]
  private var trustQuestion: TrustQuestion?
  /// The session being opened is a new one, not a resumed one.
  private var opensNew = false
  /// The folder was trusted while a new session was opening: it is replaced once open.
  private var replacesOpening = false
  private var mode: PermissionMode
  private var explicitMode: Bool
  /// A reviewer's: kept in plan mode, and its writes refused unasked.
  private let readsOnly: Bool
  /// A reviewer whose origin was in Bypass: what only reads (ACP's read, search, fetch and
  /// think kinds) runs unasked; a command still asks, since nothing keeps it from writing.
  private let readsUnasked: Bool
  private var model: String?
  private var effort: String?

  public init(
    cwd: String, resuming: String?, forking: Bool = false, mode: PermissionMode?, model: String?,
    effort: String?,
    version: String, isGrok: Bool = false, readsOnly: Bool = false, readsUnasked: Bool = false
  ) {
    self.readsOnly = readsOnly
    self.readsUnasked = readsOnly && readsUnasked
    self.isGrok = isGrok
    self.cwd = cwd
    self.sessionID = resuming
    self.forking = forking
    self.mode = mode ?? .ask
    self.explicitMode = mode != nil
    self.model = model
    self.effort = effort
    self.version = version
  }

  /// Why a reviewer's write was refused, as the agent reads it.
  static let reviewerRefusal = "You are reviewing: do not change any file."

  /// Whether a `session/request_permission` only reads (ACP tool kinds).
  static func onlyReads(_ params: JSONValue) -> Bool {
    switch params["toolCall"]?["kind"]?.stringValue {
    case "read", "search", "fetch", "think": true
    default: false
    }
  }

  /// Whether a `session/request_permission` asks to change files (ACP tool kinds).
  static func writes(_ params: JSONValue) -> Bool {
    switch params["toolCall"]?["kind"]?.stringValue {
    case "edit", "delete", "move": true
    default: false
    }
  }

  public mutating func start() -> Step {
    var step = Step()
    let (_, msg) = calls.make(
      "initialize", Self.initializeParams(version: version, asksFolderTrust: isGrok),
      for: .initialize)
    step.writes.append(msg)
    return step
  }

  public mutating func send(_ command: Command) -> Step {
    var step = Step()
    switch command {
    case .prompt(let input, let uuid):
      take(Waiting(input: input, uuid: uuid), into: &step)
    case .compact(let input, let uuid):
      take(Waiting(input: input, uuid: uuid, compacts: true), into: &step)

    case .answer(let requestID, let decision):
      if let question = trustQuestion, question.id.text == requestID {
        if case .allow = decision { trust(into: &step) } else { declineTrust(into: &step) }
      } else if let prompt = questionPrompts.removeValue(forKey: requestID) {
        let (write, outcome) = prompt.response(for: decision)
        if let callID = prompt.toolCallID {
          translator.recordQuestionOutcome(callID: callID, outcome: outcome)
        }
        step.writes.append(write)
      } else if let approval = approvals.removeValue(forKey: requestID) {
        step.writes.append(
          AgyRPC.answer(approval.id, result: AgyPolicy.result(decision, options: approval.options)))
      }

    case .answerElicitation(let requestID, let answer):
      guard let rpcID = elicitations.removeValue(forKey: requestID) else { break }
      step.writes.append(AgyRPC.answer(rpcID, result: answer.json))

    case .interrupt(let cancelQueued):
      for key in approvals.keys.sorted() {
        if let approval = approvals[key] {
          step.writes.append(AgyRPC.answer(approval.id, result: AgyPolicy.cancelled))
          step.events.append(.permissionWithdrawn(requestID: key))
        }
      }
      approvals.removeAll()
      for key in questionPrompts.keys.sorted() {
        if let prompt = questionPrompts[key] {
          if let callID = prompt.toolCallID {
            translator.recordQuestionOutcome(callID: callID, outcome: .interrupted)
          }
          step.writes.append(
            AgyRPC.answer(prompt.id, result: .object(["action": .string("cancel")])))
          step.events.append(.permissionWithdrawn(requestID: key))
        }
      }
      questionPrompts.removeAll()
      for key in elicitations.keys.sorted() {
        if let rpcID = elicitations[key] {
          step.writes.append(
            AgyRPC.answer(rpcID, result: .object(["action": .string("cancel")])))
          step.events.append(.permissionWithdrawn(requestID: key))
        }
      }
      elicitations.removeAll()
      if cancelQueued {
        for item in queued { step.events.append(.queue(id: item.uuid, .cancelled)) }
        queued.removeAll()
        if !isSessionReady, beforeSession.count > 1 {
          for item in beforeSession.dropFirst() {
            step.events.append(.queue(id: item.uuid, .cancelled))
          }
          beforeSession = Array(beforeSession.prefix(1))
        }
      }
      // Stop is not the moment for a turn to read a task's report.
      wakesAfterTurn = false
      if isTurnRunning, let sid = sessionID {
        step.writes.append(
          AgyRPC.notification("session/cancel", params: .object(["sessionId": .string(sid)])))
        // No `session/prompt` answers a woken turn, and its end may never be said once cancelled.
        if isWokenTurn { endWokenTurn(stopReason: "cancelled", into: &step) }
      } else if !beforeSession.isEmpty {
        cancelsWhenStarted = true
      }
      // Stop declines the folder: the held session then opens and ends the prompt stopped.
      if let question = trustQuestion {
        step.events.append(.permissionWithdrawn(requestID: question.id.text))
        declineTrust(into: &step)
      }

    case .cancelQueued(let uuid):
      if let idx = queued.firstIndex(where: { $0.uuid == uuid }) {
        queued.remove(at: idx)
        step.events.append(.queue(id: uuid, .cancelled))
      } else if let idx = beforeSession.firstIndex(where: { $0.uuid == uuid }), idx > 0 {
        beforeSession.remove(at: idx)
        step.events.append(.queue(id: uuid, .cancelled))
      }

    case .setMode(let newMode):
      mode = newMode
      explicitMode = true
      if AgyPolicy.letsThrough(in: newMode) {
        for key in approvals.keys.sorted() {
          guard let approval = approvals.removeValue(forKey: key) else { continue }
          step.writes.append(
            AgyRPC.answer(approval.id, result: AgyPolicy.allowOnce(options: approval.options)))
          step.events.append(.permissionWithdrawn(requestID: key))
        }
      }
      if isSessionReady, let sid = sessionID {
        let (id, msg) = calls.make(
          "session/set_mode",
          .object(["sessionId": .string(sid), "modeId": .string(modeID(newMode))]),
          for: .setMode(newMode))
        step.writes.append(msg)
        step.requestID = id
      }

    case .setModel(let newModel):
      model = newModel
      if isSessionReady, let sid = sessionID {
        let (id, msg) = calls.make(
          "session/set_config_option",
          .object([
            "sessionId": .string(sid),
            "configId": .string("model"),
            "value": .string(newModel),
          ]),
          for: .setConfig)
        step.writes.append(msg)
        step.requestID = id
      }

    case .setEffort(let newEffort):
      effort = newEffort
      if isSessionReady, let sid = sessionID {
        let (id, msg) = calls.make(
          "session/set_config_option",
          .object([
            "sessionId": .string(sid),
            "configId": .string(isGrok ? "reasoning_effort" : "thought_level"),
            "value": .string(newEffort),
          ]),
          for: .setConfig)
        step.writes.append(msg)
        step.requestID = id
      }
    }
    return step
  }

  /// A prompt now, behind the running turn, or once the session opens.
  private mutating func take(_ prompt: Waiting, into step: inout Step) {
    guard isSessionReady else {
      beforeSession.append(prompt)
      if isInitialized, !isOpeningSession { step.writes.append(openSession()) }
      return
    }
    if isTurnRunning {
      queued.append(prompt)
    } else {
      startPrompt(prompt, into: &step)
    }
  }

  public mutating func receive(_ message: JSONValue, at time: Date?) -> Step {
    var step = Step()
    guard let line = AgyRPC.Line(message) else { return step }
    switch line {
    case .response(let id, let result):
      if let call = calls.take(id) { answered(call, id: id.text, result: result, into: &step) }

    case .failure(let id, _, let text):
      if let call = calls.take(id) { failed(call, id: id.text, message: text, into: &step) }

    case .request(let id, let method, let params):
      if method == "session/request_permission" {
        let options = (params["options"]?.arrayValue ?? []).compactMap(AgyPolicy.Option.init)
        if readsOnly, Self.writes(params) {
          step.writes.append(
            AgyRPC.answer(
              id,
              result: AgyPolicy.result(
                .deny(message: Self.reviewerRefusal, interrupt: false), options: options)))
        } else if AgyPolicy.letsThrough(in: mode) || (readsUnasked && Self.onlyReads(params)) {
          step.writes.append(AgyRPC.answer(id, result: AgyPolicy.allowOnce(options: options)))
        } else {
          approvals[id.text] = Approval(id: id, options: options)
          step.events += translator.permission(id: id, params: params)
        }
      } else if Self.isFolderTrustRequest(method) {
        let folder = params["workspace"]?.stringValue ?? params["cwd"]?.stringValue ?? cwd
        if readsOnly {
          // A reviewer only reads: it is not the one to let the folder run hooks and servers.
          step.writes.append(AgyRPC.answer(id, result: Self.trustOutcome(false)))
        } else {
          // Always the person's to answer, even in Bypass: trust lets the folder's hooks and
          // MCP servers run. One asked again replaces the one before, declined.
          if let earlier = trustQuestion {
            step.writes.append(AgyRPC.answer(earlier.id, result: Self.trustOutcome(false)))
            step.events.append(.permissionWithdrawn(requestID: earlier.id.text))
          }
          trustQuestion = TrustQuestion(
            id: id, folder: folder, heldOpen: trustQuestion?.heldOpen)
          step.events.append(
            .permissionRequested(
              .init(requestID: id.text, request: .folderTrust(folder: folder))))
        }
      } else if method == "elicitation/create" {
        // Questions and elicitations always ask the person, even when Bypass is active.
        if let (event, prompt) = translator.questionElicitation(id: id, params: params) {
          questionPrompts[id.text] = prompt
          step.events.append(event)
        } else {
          elicitations[id.text] = id
          let elicitation =
            Elicitation(acpRequest: params)
            ?? Elicitation(
              serverName: "", displayName: nil, message: "", elicitationID: nil, title: nil,
              description: nil, content: .unsupported)
          step.events.append(
            .elicitationRequested(.init(requestID: id.text, elicitation: elicitation)))
        }
      } else {
        step.writes.append(AgyRPC.refusal(id, message: "Drakar does not answer \(method)."))
        step.events.append(
          .note(
            .init(
              text: String(
                localized:
                  "\(name) asked for something Drakar can't answer yet (\(method)), so it was refused."
              ))))
      }

    case .notification(let method, let params):
      if method == "_x.ai/session_notification",
        params["update"]?["sessionUpdate"] == .string("auto_compact_completed")
      {
        grokCompacted(params["update"] ?? .null, into: &step)
        break
      }
      // Grok Build says what is its own (background tasks, turn ends) as `_x.ai` updates.
      let isUpdate =
        method == "session/update" || method == "_x.ai/session/update"
        || method == "_x.ai/session_notification"
      guard isUpdate, let update = params["update"] else { break }
      // Ignore updates for another session if one ever arrives.
      if let sid = params["sessionId"]?.stringValue, let mine = sessionID, sid != mine { break }
      notified(update: update, at: time, into: &step)
    }
    return step
  }

  private mutating func answered(
    _ call: Call, id requestID: String, result: JSONValue, into step: inout Step
  ) {
    switch call {
    case .initialize:
      isInitialized = true
      agentVersion =
        result["agentInfo"]?["version"]?.stringValue
        ?? result["_meta"]?["agentVersion"]?.stringValue
      if !beforeSession.isEmpty, !isOpeningSession { step.writes.append(openSession()) }

    case .openSession:
      // A new session opened while Grok asks to trust the folder waits for the answer.
      if opensNew, trustQuestion != nil, trustQuestion?.heldOpen == nil {
        trustQuestion?.heldOpen = result
        return
      }
      // Trusted before it opened: it opened without what trust loads, so a new one replaces it.
      if replacesOpening {
        replacesOpening = false
        reopen(replacing: result, into: &step)
        return
      }
      opened(result, into: &step)

    case .closeSession:
      break

    case .prompt:
      isTurnRunning = false
      promptTurnCompleted = false
      approvals.removeAll()
      questionPrompts.removeAll()
      elicitations.removeAll()
      step.events += translator.finishOpenStream()
      let stopReason = result["stopReason"]?.stringValue
      let outcome: Transcript.TurnEnd =
        switch stopReason {
        case "cancelled": .interrupted
        case "refusal": .failed
        default: .completed
        }
      let failureText =
        stopReason == "refusal"
        ? String(localized: "\(name) refused this request.") : nil
      endCompaction(completed: outcome == .completed, into: &step)
      let cachedReadTokens = result["usage"]?["cachedReadTokens"]?.intValue
      step.events.append(
        .turnEnded(
          TurnSummary(
            outcome: outcome, failureText: failureText, cachedReadTokens: cachedReadTokens)))
      wakeOrDrain(into: &step)

    case .setMode(let target):
      step.signals.append(.modeAdopted(target.rawValue))
      step.signals.append(.changeAnswered(requestID: requestID, refusal: nil))

    case .setConfig:
      applyConfigOptions(result["configOptions"]?.arrayValue, into: &step)
      step.signals.append(.changeAnswered(requestID: requestID, refusal: nil))

    case .initialConfig:
      applyConfigOptions(result["configOptions"]?.arrayValue, into: &step)
    }
  }

  /// The session is open: adopt what it reports and send what waited for it.
  private mutating func opened(_ result: JSONValue, into step: inout Step) {
    isOpeningSession = false
    guard let sid = result["sessionId"]?.stringValue ?? sessionID, !sid.isEmpty,
      !forking || sid != sessionID
    else {
      failOpen(isGrok ? "Grok opened no session. Send again." : Self.noSession, into: &step)
      return
    }
    sessionID = sid
    isSessionReady = true

    let snap = AgyModels.snapshot(from: result)
    if !snap.models.isEmpty {
      knownModels = snap.models
      step.signals.append(.models(snap.models))
    }

    let adoptedMode: PermissionMode = explicitMode ? mode : (snap.currentMode ?? mode)
    mode = adoptedMode
    let activeModel = model ?? snap.currentModel
    let activeEffort = effort ?? snap.currentEffort

    step.events.append(
      .sessionStarted(
        SessionInfo(
          sessionID: sid, cwd: cwd, model: activeModel,
          permissionMode: adoptedMode.rawValue, agentVersion: agentVersion)))
    step.signals += [
      .session(id: sid),
      .modeAdopted(adoptedMode.rawValue),
      .settingsApplied(effort: activeEffort, model: activeModel),
    ]

    // Apply any picks chosen before the session opened if they differ from what the server set.
    if let pickedModel = model, pickedModel != snap.currentModel {
      let (_, msg) = calls.make(
        "session/set_config_option",
        .object([
          "sessionId": .string(sid), "configId": .string("model"),
          "value": .string(pickedModel),
        ]),
        for: .initialConfig)
      step.writes.append(msg)
    }
    if let pickedEffort = effort, pickedEffort != snap.currentEffort {
      let (_, msg) = calls.make(
        "session/set_config_option",
        .object([
          "sessionId": .string(sid),
          "configId": .string(isGrok ? "reasoning_effort" : "thought_level"),
          "value": .string(pickedEffort),
        ]),
        for: .initialConfig)
      step.writes.append(msg)
    }
    if explicitMode, modeID(adoptedMode) != snap.currentMode.map(modeID) {
      let (_, msg) = calls.make(
        "session/set_mode",
        .object(["sessionId": .string(sid), "modeId": .string(modeID(adoptedMode))]),
        for: .initialConfig)
      step.writes.append(msg)
    }

    let waiting = beforeSession
    beforeSession = []
    guard let first = waiting.first else { return }
    queued += waiting.dropFirst()
    if cancelsWhenStarted {
      cancelsWhenStarted = false
      step.events.append(.turnEnded(TurnSummary(outcome: .interrupted)))
      drainNextQueued(into: &step)
      return
    }
    startPrompt(first, into: &step)
  }

  private mutating func failed(
    _ call: Call, id requestID: String, message: String, into step: inout Step
  ) {
    switch call {
    case .initialize:
      step.signals.append(.unusable(message))
    case .openSession:
      failOpen(message, into: &step)
    case .prompt:
      isTurnRunning = false
      promptTurnCompleted = false
      wakesAfterTurn = false
      approvals.removeAll()
      questionPrompts.removeAll()
      elicitations.removeAll()
      step.events += translator.finishOpenStream()
      let text = message.isEmpty ? String(localized: "\(name) failed.") : message
      endCompaction(completed: false, into: &step)
      step.events.append(.turnEnded(TurnSummary(outcome: .failed, failureText: text)))
      drainNextQueued(into: &step)
    case .closeSession:
      break
    case .setMode, .setConfig:
      let refusal = message.isEmpty ? String(localized: "\(name) refused the change.") : message
      step.signals.append(.changeAnswered(requestID: requestID, refusal: refusal))
    case .initialConfig:
      break
    }
  }

  private mutating func failOpen(_ message: String, into step: inout Step) {
    isOpeningSession = false
    cancelsWhenStarted = false
    // The session that asked to trust the folder never opened: its question goes with it.
    replacesOpening = false
    if let question = trustQuestion {
      trustQuestion = nil
      step.writes.append(AgyRPC.answer(question.id, result: Self.trustOutcome(false)))
      step.events.append(.permissionWithdrawn(requestID: question.id.text))
    }
    let lower = message.lowercased()
    if lower.contains("auth") || lower.contains("sign in") || lower.contains("login")
      || lower.contains("unauthorized")
    {
      beforeSession = []
      step.signals.append(
        .unusable(isGrok ? "Run grok in a terminal to sign in, then send again." : Self.notSignedIn)
      )
      return
    }
    let waiting = beforeSession
    beforeSession = []
    guard !waiting.isEmpty else { return }
    step.events.append(.turnEnded(TurnSummary(outcome: .failed, failureText: message)))
    step.events += waiting.dropFirst().map {
      AgentEvent.queue(id: $0.uuid, .dropped(agent: name))
    }
  }

  private mutating func notified(update: JSONValue, at time: Date?, into step: inout Step) {
    if isTurnRunning, !isWokenTurn, !promptTurnCompleted,
      let promptID = update["_meta"]?["promptId"]?.stringValue
    {
      promptTurnID = promptID
    }
    switch update["sessionUpdate"]?.stringValue {
    case "user_message_chunk":
      // Grok Build's own prompt, the report of a background task that ended: a turn starts
      // that Drakar did not ask for. Drakar's prompts are echoed too, and are not synthetic.
      guard update["_meta"]?["syntheticPrompt"]?.boolValue == true, !isWokenTurn else { return }
      if !isTurnRunning {
        wakesAfterTurn = false
        startWokenTurn(into: &step)
      } else {
        // Read inside the running turn, or as the next one once it is answered.
        wakesAfterTurn = promptTurnCompleted
      }
    case "task_completed":
      // The turn that reads the report starts before the task ends here: a session whose
      // last task ended is otherwise done, and its tab may close under that turn.
      if update["will_wake"]?.boolValue == true {
        if !isTurnRunning {
          startWokenTurn(into: &step)
        } else if !isWokenTurn {
          wakesAfterTurn = true
        }
      }
      step.events += translator.translate(update: update, at: time)
    case "turn_completed":
      let promptID = update["prompt_id"]?.stringValue
      if isWokenTurn {
        guard promptID == nil || promptID != promptTurnID else { return }
        endWokenTurn(stopReason: update["stop_reason"]?.stringValue, into: &step)
      } else if isTurnRunning {
        promptTurnCompleted = true
      }
    case "available_commands_update":
      if let commands = AgyInput.commands(from: update) {
        step.signals.append(.commands(commands))
      }
    case "config_option_update":
      applyConfigOptions(update["configOptions"]?.arrayValue, into: &step)
    case "current_mode_update":
      if let raw = update["currentModeId"]?.stringValue,
        let parsed = permissionMode(from: raw),
        mode != .bypass
      {
        if readsOnly, parsed != .plan {
          // A reviewer that leaves plan mode is put back: nothing else keeps it read-only.
          if let sid = sessionID {
            step.writes.append(
              calls.make(
                "session/set_mode",
                .object(["sessionId": .string(sid), "modeId": .string(modeID(.plan))]),
                for: .setMode(.plan)
              ).1)
          }
          return
        }
        mode = parsed
        step.signals.append(.modeAdopted(parsed.rawValue))
      }
    default:
      step.events += translator.translate(update: update, at: time)
    }
  }

  private mutating func applyConfigOptions(_ options: [JSONValue]?, into step: inout Step) {
    guard let options, !options.isEmpty else { return }
    let snap = AgyModels.updated(configOptions: options, merging: knownModels)
    if !snap.models.isEmpty {
      knownModels = snap.models
      step.signals.append(.models(snap.models))
    }
    if snap.currentModel != nil || snap.currentEffort != nil {
      step.signals.append(.settingsApplied(effort: snap.currentEffort, model: snap.currentModel))
    }
    if let currentMode = snap.currentMode, mode != .bypass {
      mode = currentMode
      step.signals.append(.modeAdopted(currentMode.rawValue))
    }
  }

  private func modeID(_ mode: PermissionMode) -> String {
    isGrok ? GrokPolicy.modeID(mode) : AgyPolicy.modeID(mode)
  }

  private func permissionMode(from raw: String) -> PermissionMode? {
    isGrok ? GrokPolicy.permissionMode(from: raw) : AgyPolicy.permissionMode(from: raw)
  }

  private mutating func drainNextQueued(into step: inout Step) {
    guard !queued.isEmpty else { return }
    let next = queued.removeFirst()
    step.events.append(.queue(id: next.uuid, .started))
    startPrompt(next, into: &step)
  }

  private mutating func openSession() -> JSONValue {
    isOpeningSession = true
    opensNew = sessionID == nil || forking
    if let sid = sessionID {
      let (_, msg) = calls.make(
        forking ? "session/fork" : "session/resume",
        .object([
          "sessionId": .string(sid),
          "cwd": .string(cwd),
          "mcpServers": .array([]),
        ]),
        for: .openSession)
      return msg
    }
    let (_, msg) = calls.make(
      "session/new",
      .object([
        "cwd": .string(cwd),
        "mcpServers": .array([]),
      ]),
      for: .openSession)
    return msg
  }

  static func isFolderTrustRequest(_ method: String) -> Bool {
    method == "_x.ai/folder_trust/request" || method == "x.ai/folder_trust/request"
  }

  /// Grok's answer shape (verified 2026-11-29 with grok 1.0.92): `trust` trusts the folder
  /// and saves it in `~/.grok/trusted_folders.toml`, as `grok --trust` does; any other
  /// outcome declines.
  static func trustOutcome(_ trusts: Bool) -> JSONValue {
    .object(["outcome": .string(trusts ? "trust" : "decline")])
  }

  /// The person trusted the folder. Grok loads AGENTS.md and skills only when a session opens,
  /// so a new session opening now replaces itself; one already open says the next will.
  private mutating func trust(into step: inout Step) {
    guard let question = trustQuestion else { return }
    trustQuestion = nil
    step.writes.append(AgyRPC.answer(question.id, result: Self.trustOutcome(true)))
    if let held = question.heldOpen {
      reopen(replacing: held, into: &step)
    } else if isOpeningSession, opensNew {
      replacesOpening = true
    } else {
      let folder = URL(filePath: question.folder).lastPathComponent
      step.events.append(
        .note(
          .init(
            text: String(
              localized:
                "Grok now trusts \(folder). Its AGENTS.md, skills, hooks and MCP servers load from the next new Grok session."
            ))))
    }
  }

  /// The person declined the folder: the session opened without it goes on.
  private mutating func declineTrust(into step: inout Step) {
    guard let question = trustQuestion else { return }
    trustQuestion = nil
    step.writes.append(AgyRPC.answer(question.id, result: Self.trustOutcome(false)))
    if let held = question.heldOpen { opened(held, into: &step) }
  }

  /// Closes the session `result` opened and opens a new one in its place, the prompts
  /// waiting for it still waiting.
  private mutating func reopen(replacing result: JSONValue, into step: inout Step) {
    if let sid = result["sessionId"]?.stringValue {
      step.writes.append(
        calls.make("session/close", .object(["sessionId": .string(sid)]), for: .closeSession).1)
    }
    step.writes.append(openSession())
  }

  /// Grok's own word that it compacted (verified 2026-11-28 with `grok agent stdio`):
  /// `{tokens_before, tokens_after, summary_preview}`, for `/compact` and its own alike.
  private mutating func grokCompacted(_ update: JSONValue, into step: inout Step) {
    let trigger = isCompacting ? "manual" : "auto"
    if isCompacting { compactionReported = true }
    step.events.append(
      .compaction(
        .finished(
          note: Transcript.compactionNote(
            trigger: trigger, preTokens: update["tokens_before"]?.intValue),
          at: nil)))
  }

  /// A `/compact` turn ended: done when it ended normally, unless the agent said so already.
  private mutating func endCompaction(completed: Bool, into step: inout Step) {
    guard isCompacting else { return }
    isCompacting = false
    if compactionReported { return }
    step.events.append(
      .compaction(
        completed
          ? .finished(note: Transcript.compactionNote(trigger: "manual", preTokens: nil), at: nil)
          : .stopped))
  }

  private mutating func startWokenTurn(into step: inout Step) {
    isTurnRunning = true
    isWokenTurn = true
    step.events.append(.turnStarted)
  }

  private mutating func endWokenTurn(stopReason: String?, into step: inout Step) {
    isTurnRunning = false
    isWokenTurn = false
    approvals.removeAll()
    questionPrompts.removeAll()
    elicitations.removeAll()
    step.events += translator.finishOpenStream()
    let outcome: Transcript.TurnEnd =
      switch stopReason {
      case "cancelled", "interrupted": .interrupted
      case "refusal": .failed
      default: .completed
      }
    step.events.append(.turnEnded(TurnSummary(outcome: outcome)))
    wakeOrDrain(into: &step)
  }

  /// A turn ended: the one Grok Build said it would wake into starts, or else the next
  /// queued prompt.
  private mutating func wakeOrDrain(into step: inout Step) {
    if wakesAfterTurn {
      wakesAfterTurn = false
      startWokenTurn(into: &step)
    } else {
      drainNextQueued(into: &step)
    }
  }

  private mutating func startPrompt(_ prompt: Waiting, into step: inout Step) {
    if prompt.compacts {
      isCompacting = true
      compactionReported = false
      step.events.append(.compaction(.started))
    }
    step.writes.append(sendPrompt(prompt))
  }

  private mutating func sendPrompt(_ prompt: Waiting) -> JSONValue {
    isTurnRunning = true
    let (_, msg) = calls.make(
      "session/prompt",
      .object([
        "sessionId": .string(sessionID ?? ""),
        "prompt": prompt.input,
      ]),
      for: .prompt)
    return msg
  }
}

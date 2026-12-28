import DrakarKit
import Foundation

/// Claude Code over stream-json (docs/claude-stream-json.md): `ClaudeLaunch` and
/// `ClaudeCommand` for the start, `ClaudeTranslator` for what it writes, `ClientMessage` for
/// what it is sent.
final class ClaudeBackend: AgentBackend {
  /// The arguments the next start runs with (a model for a debug launch).
  var command = ClaudeCommand()
  /// The stream's, so a new one for each process.
  private var translator = ClaudeTranslator()
  /// The process's too: a replay's new backend counts from one, and reads the log's ids as
  /// its own only if they were counted the same way.
  private var requestCount = 0
  /// Task controls sent and not yet answered: request id to the task or call it names. Their
  /// ids are UUIDs, off `requestCount`, since they are never noted for a replay to count.
  private var taskRequests: [String: String] = [:]
  /// Rewinds sent and not yet answered, under ids of the same kind: the message and kind
  /// each was sent for, since a refusal names neither.
  private var rewindRequests: [String: (userMessageID: String, dryRun: Bool)] = [:]
  /// Reads and server reconnects sent and not yet answered, under `rules-`, `plan-`,
  /// `servers-` and `reconnect-` UUID ids, so that a reply to one never sent says nothing.
  private var readRequests: Set<String> = []
  /// The prompts named by the `cancel_async_message` requests not yet answered.
  private var cancelRequests: [String: String] = [:]
  /// The conversation's always-deliver choice as the CLI last answered it, which outlives
  /// the process: a process started again for the same conversation is given it back. Read
  /// off the log by a replay too.
  private var alwaysDeliver: RestoredAlways?

  var notFoundMessage: String { ClaudeLaunch.notFound }
  let features = AgentFeatures.claude

  func launch(_ start: AgentStart) -> AgentLaunch {
    var command = command
    if let model = start.model, model != "default" { command.model = model }
    if start.readsOnly == true {
      // Said outright: left out, a `defaultMode` in settings.json would apply. The sandbox
      // keeps it read-only in either.
      command.permissionMode =
        (start.reviewerBypass == true && start.allowsBypass ? PermissionMode.bypass : .ask)
        .rawValue
      command.settings = ClaudeCommand.reviewerSettings(
        folder: start.folder.path(percentEncoded: false))
    } else if let mode = start.mode {
      // Ask too, when it was picked: a `defaultMode` of Accept Edits would apply otherwise.
      command.permissionMode = mode.rawValue
    }
    command.effort = start.effort
    command.allowsBypass = start.allowsBypass
    if let resuming = start.resuming {
      command.resumeSessionID = resuming.sessionID
      command.forksSession = resuming.forks == true
      command.resumeSessionAt = resuming.resumeAt
    }
    command.name = start.name
    command.disallowedTools = start.readsOnly == true ? ClaudeCommand.writeTools : []
    let launch =
      start.runner != nil
      ? ClaudeLaunch(
        executable: start.executableOverride, environment: start.environment,
        account: start.account)
      : ClaudeLaunch.make(
        folder: start.folder, resuming: start.resuming, account: start.account,
        environment: start.environment, executableOverride: start.executableOverride)
    return AgentLaunch(
      configuration: launch.executable.map {
        .init(
          executable: $0, arguments: command.arguments, environment: launch.environment,
          currentDirectory: start.folder)
      },
      executable: launch.executable, account: launch.account)
  }

  func started(_ process: any ProcessTransport, then first: AgentCommand?) throws {
    translator = ClaudeTranslator()
    requestCount = 0
    taskRequests.removeAll()
    rewindRequests.removeAll()
    readRequests.removeAll()
    cancelRequests.removeAll()
    // The cards and the inspector stop a background task by itself (`TaskControls`), so Stop
    // leaves them running.
    try process.send(
      .initialize(requestID: nextRequestID("init"), promptSuggestions: true, perTaskStop: true))
    askAppliedSettings(process)
    // Held messages from other sessions get a card here, so the CLI holds them until the
    // person answers rather than dropping them after its `dialogExpiry`.
    try process.send(
      .setPeerDelivery(
        requestID: "\(Self.peersPrefix)\(UUID().uuidString)",
        alwaysDeliver.map(PeerDeliveryChange.watchingKeeping) ?? .watching(true)))
    if let first { try send(first, to: process) }
  }

  @discardableResult func send(_ command: AgentCommand, to process: any ProcessTransport) throws
    -> String?
  {
    guard let (message, id) = encode(command) else { return nil }
    try process.send(message)
    return id
  }

  private func encode(_ command: AgentCommand) -> (ClientMessage, String?)? {
    switch command {
    case .prompt(let text, let context, let uuid, let attachments, let reminder):
      let notes = reminder.map { ["<system-reminder>\n\($0)\n</system-reminder>"] } ?? []
      return (
        .prompt(
          text, context: notes + context.map(\.promptContext), uuid: uuid,
          attachments: attachments.map(\.block)), nil
      )
    case .answer(let id, let decision):
      return (.permission(requestID: id, decision), nil)
    case .answerElicitation(let id, let noted):
      return (.answerElicitation(requestID: id, noted.answer), nil)
    case .interrupt(let cancelQueued):
      return (.interrupt(requestID: nextRequestID("interrupt"), cancelQueued: cancelQueued), nil)
    case .cancelQueued(let uuid):
      let id = nextRequestID("cancel")
      cancelRequests[id] = uuid
      return (.cancelQueued(requestID: id, uuid: uuid), nil)
    case .setMode(let mode):
      let id = nextRequestID("mode")
      return (.setPermissionMode(requestID: id, mode: mode), id)
    case .setModel(let model):
      let id = nextRequestID("model")
      return (.setModel(requestID: id, model: model), id)
    case .setServiceTier: return nil
    case .setEffort(let level):
      let id = nextRequestID("effort")
      return (.setEffort(requestID: id, level: level), id)
    case .rename(let title, let sessionID):
      return (
        .renameSession(requestID: nextRequestID("rename"), title: title, sessionID: sessionID), nil
      )
    case .stopTask(let taskID):
      let id = taskRequestID("stop", for: taskID)
      return (.stopTask(requestID: id, taskID: taskID), id)
    case .backgroundCall(let toolUseID):
      let id = taskRequestID("background", for: toolUseID)
      return (.backgroundCall(requestID: id, toolUseID: toolUseID), id)
    case .taskOutput(let taskID):
      let id = taskRequestID("output", for: taskID)
      return (.taskOutput(requestID: id, taskID: taskID), id)
    case .rewindFiles(let userMessageID, let dryRun):
      let id = "rewind-\(UUID().uuidString)"
      rewindRequests[id] = (userMessageID, dryRun)
      return (.rewindFiles(requestID: id, userMessageID: userMessageID, dryRun: dryRun), id)
    case .listPermissionRules:
      let id = "rules-\(UUID().uuidString)"
      readRequests.insert(id)
      return (.listPermissionRules(requestID: id), id)
    case .getPlan:
      let id = "plan-\(UUID().uuidString)"
      readRequests.insert(id)
      return (.getPlan(requestID: id), id)
    case .readServers:
      let id = "servers-\(UUID().uuidString)"
      readRequests.insert(id)
      return (.mcpStatus(requestID: id), id)
    case .reconnectServer(let name):
      let id = "reconnect-\(UUID().uuidString)"
      readRequests.insert(id)
      return (.reconnectServer(requestID: id, name: name), id)
    case .remoteControl(let enabled, let name):
      // Off `requestCount`, never noted. The id says which way it went, so that a replay,
      // which sent nothing, reads the answer as the live session did.
      let id = "\(enabled ? Self.remoteOnPrefix : Self.remoteOffPrefix)\(UUID().uuidString)"
      return (.remoteControl(requestID: id, enabled: enabled, name: name), id)
    case .peerDelivery(let change):
      // Off `requestCount`, never noted: the answer in the log is what a replay reads.
      return (.setPeerDelivery(requestID: "\(Self.peersPrefix)\(UUID().uuidString)", change), nil)
    case .decidePeerMessage(let holdID, let decision):
      // The hold the answer is about rides in the id, which a replay reads back as the live
      // session did: `held-<uuid>-<hold id>`.
      return (
        .decideHeldPeerMessage(
          requestID: "\(Self.heldPrefix)\(UUID().uuidString)-\(holdID)", holdID: holdID, decision),
        nil
      )
    case .generateTitle(let description):
      // Off `requestCount`, never noted, as the pause below.
      return (
        .generateSessionTitle(
          requestID: "\(Self.titlePrefix)\(UUID().uuidString)", description: description,
          persist: true), nil
      )
    case .pauseSuggestions(let paused):
      // Off `requestCount`, as the task controls are: never noted, so never replayed.
      return (
        .setPromptSuggestionsPaused(
          requestID: "suggestions-\(UUID().uuidString)", paused: paused), nil
      )
    }
  }

  func receive(_ line: AgentProcess.Line, from process: any ProcessTransport, at time: Date)
    -> BackendOutput
  {
    let message = StreamMessage(line)
    var output = BackendOutput()
    switch message {
    case .rateLimit(let info):
      output.signals.append(.rateLimit(info))
    case .controlResponse(let response) where response.requestID.hasPrefix("init-"):
      if response.isSuccess {
        if let models = ModelOption.list(fromInitialize: response.response) {
          output.signals.append(.models(models))
        }
        if let mode = response.response?["current_permission_mode"]?.stringValue {
          output.signals.append(.modeAdopted(mode))
        }
        if let available = RemoteControl.isAvailable(fromInitialize: response.response) {
          output.signals.append(.remoteControlAvailable(available))
        }
        output.signals.append(.initialized(response.response))
      }
    case .controlResponse(let response)
    where ["mode-", "model-", "effort-"].contains(where: response.requestID.hasPrefix):
      if response.isSuccess {
        if let mode = response.response?["mode"]?.stringValue {
          output.signals.append(.modeAdopted(mode))
        }
        if !response.requestID.hasPrefix("mode-") { askAppliedSettings(process) }
      }
      output.signals.append(
        .changeAnswered(
          requestID: response.requestID,
          refusal: response.isSuccess
            ? nil : response.error ?? String(localized: "Claude Code refused the change.")))
      return output
    case .controlResponse(let response) where response.requestID.hasPrefix("settings-"):
      if response.isSuccess {
        output.signals.append(
          .settingsApplied(
            effort: EffortLevel.applied(fromSettings: response.response),
            model: ModelName.applied(fromSettings: response.response),
            autoModeDisabled: AutoMode.isDisabled(bySettings: response.response)))
        output.signals.append(
          .remoteControlLock(RemoteControl.lockReason(fromSettings: response.response)))
      }
      return output
    case .controlResponse(let response)
    where response.requestID.hasPrefix(Self.remoteOnPrefix)
      || response.requestID.hasPrefix(Self.remoteOffPrefix):
      let enabled = response.requestID.hasPrefix(Self.remoteOnPrefix)
      output.signals.append(
        .remoteControlAnswered(
          requestID: response.requestID, enabled: enabled,
          link: response.isSuccess && enabled ? RemoteControlLink(response.response) : nil,
          error: response.isSuccess
            ? nil
            : response.error.flatMap { $0.isEmpty ? nil : $0 }
              ?? String(localized: "Claude Code refused it.")))
      return output
    case .controlResponse(let response) where response.requestID.hasPrefix(Self.peersPrefix):
      if response.isSuccess {
        alwaysDeliver = RestoredAlways(reply: response.response)
        output.events.append(.alwaysDeliver(AlwaysDeliver.session(inReply: response.response)))
      }
      return output
    case .controlResponse(let response) where response.requestID.hasPrefix(Self.heldPrefix):
      guard let holdID = Self.holdID(inRequestID: response.requestID) else { return output }
      output.events.append(
        .peerMessageAnswered(
          PeerMessageAnswer(
            holdID: holdID,
            outcome: response.isSuccess ? response.response?["outcome"]?.stringValue ?? "" : nil,
            error: response.isSuccess ? nil : response.error)))
      if response.isSuccess {
        alwaysDeliver = RestoredAlways(reply: response.response)
        output.events.append(.alwaysDeliver(AlwaysDeliver.session(inReply: response.response)))
      }
      return output
    case .controlResponse(let response) where response.requestID.hasPrefix(Self.titlePrefix):
      // Read in a replay too, from the live session's answer. The process has written the
      // same title to the transcript as its `ai-title`, which a name given never yields to.
      if response.isSuccess, let title = response.response?["title"]?.stringValue,
        let clean = SessionTitle.clean(title)
      {
        output.events.append(.title(.ai(clean)))
      }
      return output
    case .controlResponse(let response) where response.requestID.hasPrefix("suggestions-"):
      // Nothing to learn: a CLI that has not enabled the pause yet acknowledges it and keeps
      // guessing (2.1.332 did), which only costs what an unpaused one does.
      return output
    case .controlResponse(let response) where response.requestID.hasPrefix("cancel-"):
      guard let uuid = cancelRequests.removeValue(forKey: response.requestID) else {
        return output
      }
      if !response.isSuccess {
        output.signals.append(.queuedCancelRefused(uuid: uuid, error: response.error ?? ""))
      } else if response.response?["cancelled"]?.boolValue == false {
        output.signals.append(.queuedCancelRefused(uuid: uuid, error: nil))
      }
      return output
    case .controlResponse(let response) where response.requestID.hasPrefix("context-"):
      if response.isSuccess, let reply = ContextUsageReply(response.response) {
        output.signals.append(.contextReported(reply))
      }
      return output
    case .controlResponse(let response)
    where ["stop-", "background-", "output-"].contains(where: response.requestID.hasPrefix):
      // One never sent by this backend, or answered already, says nothing.
      guard let target = taskRequests.removeValue(forKey: response.requestID) else {
        return output
      }
      if response.requestID.hasPrefix("stop-") {
        output.signals.append(
          .taskStopAnswered(
            taskID: target, error: response.isSuccess ? nil : response.error ?? ""))
      } else if response.requestID.hasPrefix("background-") {
        output.signals.append(
          .backgroundAnswered(
            toolUseID: target,
            BackgroundOutcome(
              isSuccess: response.isSuccess, response: response.response, error: response.error)))
      } else {
        output.signals.append(
          .taskOutputAnswered(
            taskID: target, response.isSuccess ? TaskOutput(response.response) : nil))
      }
      return output
    case .controlResponse(let response) where response.requestID.hasPrefix("rewind-"):
      // One never sent by this backend, or answered already, says nothing.
      guard let sent = rewindRequests.removeValue(forKey: response.requestID) else {
        return output
      }
      // A refused dry run is a success with `canRewind` false; a refused rewind is a control
      // error with the same text and no response (docs/claude-stream-json.md, "Rewind").
      let result =
        response.isSuccess
        ? RewindResult(response.response)
        : response.error.flatMap { $0.isEmpty ? nil : RewindResult(refusal: $0) }
      output.signals.append(
        .rewindAnswered(userMessageID: sent.userMessageID, dryRun: sent.dryRun, result))
      return output
    case .controlResponse(let response)
    where ["rules-", "plan-", "servers-", "reconnect-"].contains(
      where: response.requestID.hasPrefix):
      // One never sent by this backend, or answered already, says nothing.
      guard readRequests.remove(response.requestID) != nil else { return output }
      if response.requestID.hasPrefix("servers-") {
        output.signals.append(
          .serversAnswered(
            requestID: response.requestID,
            response.isSuccess
              ? ProjectCapabilities.servers(fromMCPStatus: response.response) : nil))
      } else if response.requestID.hasPrefix("reconnect-") {
        output.signals.append(
          .reconnectAnswered(
            requestID: response.requestID,
            error: response.isSuccess
              ? nil
              : response.error.flatMap { $0.isEmpty ? nil : $0 }
                ?? String(localized: "Claude Code couldn't connect it.")))
      } else if response.requestID.hasPrefix("plan-") {
        output.signals.append(
          .planAnswered(
            requestID: response.requestID,
            response.isSuccess ? PlanReply(response.response) : nil))
      } else {
        output.signals.append(
          .permissionRulesAnswered(
            requestID: response.requestID, PermissionRulesAnswer(response)))
      }
      return output
    case .system(.initialized(let info)):
      if let mode = info.permissionMode { output.signals.append(.modeAdopted(mode)) }
      output.signals.append(.peerDeliveryMayChange)
    case .system(.status(_, let mode?)):
      output.signals.append(.modeAdopted(mode))
      // Bypassing permissions pauses an always-deliver choice, and leaving it resumes it.
      output.signals.append(.peerDeliveryMayChange)
    case .system(.peerMessageHold), .unknown("conversation_reset", _):
      output.signals.append(.peerDeliveryMayChange)
    case .system(.other("bridge_state", let raw)):
      if let state = BridgeState(raw) { output.signals.append(.bridgeState(state)) }
    case .system(.commandsChanged(let commands)):
      output.signals.append(.commandsChanged(commands))
    case .controlRequest(let request):
      // Not `write`: a reply that cannot be written must not mark the session failed.
      if let reply = request.reply { try? process.send(reply) }
    case .commandLifecycle:
      output.signals.append(.queueChanged)
    case .result:
      // Not `write`: a failed context request must not mark the session failed.
      try? process.send(.contextUsage(requestID: nextRequestID("context")))
    default:
      break
    }
    output.events = translator.translate(message, at: time)
    return output
  }

  /// The transcript lands under whichever account the shell selected; look for it in each.
  func locateTarget(sessionID id: String, cwd: String, in accounts: [ClaudeAccount])
    -> ResumeTarget?
  {
    for account in accounts {
      let projects = account.directory.appending(path: "projects")
      let folders =
        (try? FileManager.default.contentsOfDirectory(atPath: projects.path(percentEncoded: false)))
        ?? []
      for name in folders {
        let file = projects.appending(path: "\(name)/\(id).jsonl")
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
          continue
        }
        return ResumeTarget(
          sessionID: id, cwd: cwd, file: file.path(percentEncoded: false),
          accountDirectory: account.directory.path(percentEncoded: false),
          accountIsDefault: account.isDefault)
      }
    }
    return nil
  }

  /// What the process applies now: asked after its start and after each model or effort
  /// change, since a model without effort (Haiku) applies none.
  private func askAppliedSettings(_ process: any ProcessTransport) {
    try? process.send(.getSettings(requestID: nextRequestID("settings")))
  }

  /// The id of a `remote_control` request in a line written to the process; nil for any
  /// other line. A replay reads it off the log's `in` records.
  static func remoteControlRequestID(in line: Data) -> String? {
    guard line.range(of: Data(#""remote_control""#.utf8)) != nil,
      let json = try? JSONValue.parse(line),
      json["type"]?.stringValue == "control_request",
      json["request"]?["subtype"]?.stringValue == "remote_control"
    else { return nil }
    return json["request_id"]?.stringValue
  }

  /// The ids of `remoteControl` requests: which way each went, read back from the answer.
  static let titlePrefix = "title-"
  static let remoteOnPrefix = "remote-on-"
  /// `set_peer_delivery` and `decide_held_peer_message` ids, off `requestCount`.
  static let peersPrefix = "peers-"
  static let heldPrefix = "held-"

  /// The hold a `decide_held_peer_message` id names: what follows its UUID.
  static func holdID(inRequestID id: String) -> String? {
    let rest = id.dropFirst(heldPrefix.count)
    guard id.hasPrefix(heldPrefix), rest.count > 37,
      UUID(uuidString: String(rest.prefix(36))) != nil
    else { return nil }
    return String(rest.dropFirst(37))
  }
  static let remoteOffPrefix = "remote-off-"

  private func taskRequestID(_ prefix: String, for target: String) -> String {
    let id = "\(prefix)-\(UUID().uuidString)"
    taskRequests[id] = target
    return id
  }

  private func nextRequestID(_ prefix: String) -> String {
    requestCount += 1
    return "\(prefix)-\(requestCount)"
  }
}

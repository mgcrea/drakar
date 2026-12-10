import Foundation

/// A subagent's life as the CLI reports it (2.1.288): `task_started`, `task_progress` while it
/// works, `task_updated` with a new status, `task_notification` once it ends, each naming the
/// `Agent` call that started it, except `task_updated`, which names only the task.
public struct TaskEvent: Sendable, Equatable {
  public enum Kind: String, Sendable {
    case started = "task_started"
    case progress = "task_progress"
    case updated = "task_updated"
    case notification = "task_notification"
  }

  public var kind: Kind
  public var taskID: String
  public var toolUseID: String?
  /// `local_agent`, `local_bash`… (2.1.312), as the CLI writes it.
  public var taskType: String?
  public var description: String?
  /// From `patch.is_backgrounded` on `task_updated`, which is how a moved call says so.
  public var isBackgrounded: Bool?
  /// `completed`, `failed`, `stopped`…; from `patch.status` on `task_updated`.
  public var status: String?
  public var summary: String?
  /// Where a shell task's output went, from `task_notification` (2.1.312); none when empty.
  public var outputFile: String?
  public var lastToolName: String?
  public var toolUses: Int?
  public var totalTokens: Int?
  public var durationMS: Int?

  init?(_ json: JSONValue, subtype: String) {
    guard let kind = Kind(rawValue: subtype), let taskID = json["task_id"]?.stringValue else {
      return nil
    }
    self.kind = kind
    self.taskID = taskID
    toolUseID = json["tool_use_id"]?.stringValue
    taskType = json["task_type"]?.stringValue
    description = json["description"]?.stringValue
    isBackgrounded = (json["is_backgrounded"] ?? json["patch"]?["is_backgrounded"])?.boolValue
    status = (json["status"] ?? json["patch"]?["status"])?.stringValue
    summary = json["summary"]?.stringValue
    outputFile = json["output_file"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    lastToolName = json["last_tool_name"]?.stringValue
    toolUses = json["usage"]?["tool_uses"]?.intValue
    totalTokens = json["usage"]?["total_tokens"]?.intValue
    durationMS = json["usage"]?["duration_ms"]?.intValue
  }

  /// The same, in no agent's words.
  var update: AgentTaskUpdate {
    var update = AgentTaskUpdate()
    update.isStart = kind == .started
    update.taskID = taskID
    // Before 2.1.312 only subagents were tasks, and said no type.
    if kind == .started { update.isSubagent = taskType.map(Self.isSubagentType) ?? true }
    update.taskType = taskType
    update.description = description
    update.isBackgrounded = isBackgrounded
    update.status = status
    update.summary = summary
    update.outputFile = outputFile
    update.lastToolName = lastToolName
    update.toolUses = toolUses
    update.totalTokens = totalTokens
    update.durationMS = durationMS
    return update
  }

  /// A type the CLI gives a subagent's task, which the agent map lists as an agent rather
  /// than as a background task.
  static func isSubagentType(_ type: String) -> Bool {
    type == "local_agent" || type == "remote_agent"
  }
}

/// A task running in the background as the CLI lists it (`background_tasks_changed`,
/// 2.1.312): the whole set each time, so a task missing from it has gone.
public struct BackgroundTask: Sendable, Equatable {
  public var taskID: String
  /// `local_bash`, `local_agent`, `local_workflow`…, as the CLI writes it.
  public var taskType: String?
  public var description: String?
  public var isSubagent: Bool

  public init(taskID: String, taskType: String?, description: String?) {
    self.taskID = taskID
    self.taskType = taskType
    self.description = description
    isSubagent = taskType.map(TaskEvent.isSubagentType) ?? false
  }

  init?(_ json: JSONValue) {
    guard let taskID = json["task_id"]?.stringValue else { return nil }
    self.init(
      taskID: taskID, taskType: json["task_type"]?.stringValue,
      description: json["description"]?.stringValue)
  }
}

extension Transcript {
  /// The entries the view lists, and those it draws inside the card of the call they ran
  /// under, by its id. Only a listed call's card holds lines: a line whose call is not in the
  /// transcript, or is itself inside a card (a subagent's subagent), is listed.
  public func grouped() -> (top: [Entry], children: [String: [Entry]]) {
    // Nothing run under a call, as in a session without subagents: the entries themselves,
    // shared rather than copied one by one (450 µs at 5,000 entries, on every update drawn).
    guard entries.contains(where: { $0.parentToolUseID != nil }) else { return (entries, [:]) }
    var top: [Entry] = []
    var children: [String: [Entry]] = [:]
    let calls = Set(
      entries.compactMap { entry -> String? in
        if case .tool(let call) = entry.kind, entry.parentToolUseID == nil { return call.id }
        return nil
      })
    for entry in entries {
      if let parent = entry.parentToolUseID, calls.contains(parent) {
        children[parent, default: []].append(entry)
      } else {
        top.append(entry)
      }
    }
    return (top, children)
  }
}

/// A subagent, or another task the CLI runs for a call (a foreground Bash becomes one after a
/// few seconds), by the call that started it.
public struct AgentTask: Sendable, Equatable {
  public enum Status: Sendable, Equatable {
    case running, completed, failed
    /// Stopped by a `stop_task`: `killed` on `task_updated`, `stopped` on
    /// `task_notification` (2.1.312).
    case stopped
    /// A status this build does not know, or the session ending under it.
    case ended(String)

    init(_ status: String) {
      switch status {
      case "running", "pending": self = .running
      case "completed": self = .completed
      case "failed": self = .failed
      case "stopped", "killed": self = .stopped
      default: self = .ended(status)
      }
    }
  }

  public var status: Status = .running
  /// The stream's `task_id`; for a subagent, its `agentId`.
  public var taskID: String?
  /// `local_agent`, `local_bash`…, as the CLI writes it.
  public var taskType: String?
  public var description: String?
  /// What it was asked, forwarded from inside it while it runs in the foreground.
  public var prompt: String?
  public var isBackgrounded = false
  /// A subagent rather than a shell or other task: what the agent map lists as an agent.
  public var isSubagent = false
  /// When its start arrived, live; nil for one read from history.
  public var startedAt: Date?
  /// When it was first seen ended, live.
  public var endedAt: Date?
  public var lastToolName: String?
  public var toolUses: Int?
  public var totalTokens: Int?
  public var durationMS: Int?
  /// Its report, from the notification that it ended.
  public var summary: String?
  /// Where a shell task's output went, named once it ended.
  public var outputFile: URL?

  public init() {}

  /// "Bash · 3 tools · 34K tokens · 6s": what it has done so far, as far as it is known.
  public var progressLine: String? {
    var parts: [String] = []
    if let lastToolName { parts.append(lastToolName) }
    if let toolUses {
      parts.append(
        toolUses == 1 ? String(localized: "1 tool") : String(localized: "\(toolUses) tools"))
    }
    if let totalTokens {
      parts.append(
        String(localized: "\(totalTokens.formatted(.number.notation(.compactName))) tokens"))
    }
    if let durationMS { parts.append("\(Int((Double(durationMS) / 1000).rounded()))s") }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  mutating func apply(_ update: AgentTaskUpdate) {
    if let description = update.description, update.isStart || self.description == nil {
      self.description = description
    }
    taskID = taskID ?? update.taskID
    taskType = taskType ?? update.taskType
    if let isBackgrounded = update.isBackgrounded { self.isBackgrounded = isBackgrounded }
    if let isSubagent = update.isSubagent { self.isSubagent = isSubagent }
    if let status = update.status { self.status = Status(status) }
    if let summary = update.summary { self.summary = summary }
    if let outputFile = update.outputFile, outputFile.hasPrefix("/") {
      self.outputFile = URL(filePath: outputFile)
    }
    if let prompt = update.prompt { self.prompt = prompt }
    lastToolName = update.lastToolName ?? lastToolName
    toolUses = update.toolUses ?? toolUses
    totalTokens = update.totalTokens ?? totalTokens
    durationMS = update.durationMS ?? durationMS
  }
}

/// The structured result beside an `Agent` call's: its report without the frame the model
/// reads around it, or the note that it went to the background.
public struct AgentReport: Sendable, Equatable {
  /// `completed`, or `async_launched` for one sent to the background.
  public var status: String
  /// The subagent's `agentId`, which is its task's `task_id`.
  public var agentID: String?
  public var text: String?
  public var totalTokens: Int?
  public var toolUses: Int?
  public var durationMS: Int?
  /// The model id it ran on (`resolvedModel`), which a background launch already says.
  public var model: String?

  public var isBackgrounded: Bool { status == "async_launched" }

  init?(_ json: JSONValue?) {
    guard let json, json["agentId"] != nil, let status = json["status"]?.stringValue else {
      return nil
    }
    self.status = status
    agentID = json["agentId"]?.stringValue
    let texts = (json["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }
    text = texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    totalTokens = json["totalTokens"]?.intValue
    toolUses = json["totalToolUseCount"]?.intValue
    durationMS = json["totalDurationMs"]?.intValue
    model = json["resolvedModel"]?.stringValue
  }
}

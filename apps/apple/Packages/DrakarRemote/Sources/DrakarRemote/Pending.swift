import Foundation

/// A request a session waits on, carried whole enough for the phone to answer it (wire minor
/// 1). The phone answers with intent (`RequestBody.answerPermission` and the rest); the Mac
/// builds the reply from the request it holds.
public enum WirePending: Sendable, Equatable {
  case permission(WirePermission)
  case question([WireQuestion])
  case form(WireForm)
  case unknown(String)
}

/// A tool call to allow or deny, or a plan to approve.
public struct WirePermission: Codable, Sendable, Equatable {
  /// One of the request's suggestions that lasts no longer than the session, by the index the
  /// Mac gives it, with the label its permission panel shows.
  public struct Suggestion: Codable, Sendable, Equatable, Identifiable {
    public var id: Int
    public var label: String

    public init(id: Int, label: String) {
      self.id = id
      self.label = label
    }
  }

  /// The tool's name as the session shows it.
  public var tool: String
  /// What it would act on: the command, the path, the URL.
  public var target: String?
  /// `target` is not all of it: the rest is on the Mac. Nil from a Mac that does not say,
  /// whose cut targets end in "…".
  public var targetCut: Bool?
  /// The edit's diff, capped at `Tool.diffLineLimit` lines.
  public var diff: [DiffLine]?
  /// The diff's lines left out by the cap.
  public var diffLinesLeft: Int?
  public var suggestions: [Suggestion]
  /// A plan to approve (ExitPlanMode): Allow approves it, Deny keeps planning.
  public var isPlan: Bool
  /// The plan's markdown, cut at `Item.textLimit`.
  public var plan: String?
  /// Grok's folder trust, which only the Mac answers.
  public var isFolderTrust: Bool

  public init(
    tool: String, target: String? = nil, targetCut: Bool? = nil, diff: [DiffLine]? = nil,
    diffLinesLeft: Int? = nil,
    suggestions: [Suggestion] = [], isPlan: Bool = false, plan: String? = nil,
    isFolderTrust: Bool = false
  ) {
    self.tool = tool
    self.target = target
    self.targetCut = targetCut
    self.diff = diff
    self.diffLinesLeft = diffLinesLeft
    self.suggestions = suggestions
    self.isPlan = isPlan
    self.plan = plan
    self.isFolderTrust = isFolderTrust
  }

  private enum CodingKeys: String, CodingKey {
    case tool, target, targetCut, diff, diffLinesLeft, suggestions, isPlan, plan, isFolderTrust
  }

  /// Whether the phone holds less than what would be allowed.
  public var isTargetCut: Bool { targetCut ?? (target?.hasSuffix("…") == true) }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    tool = try c.decode(String.self, forKey: .tool)
    target = try c.decodeIfPresent(String.self, forKey: .target)
    targetCut = try c.decodeIfPresent(Bool.self, forKey: .targetCut)
    diff = try c.decodeIfPresent([DiffLine].self, forKey: .diff)
    diffLinesLeft = try c.decodeIfPresent(Int.self, forKey: .diffLinesLeft)
    suggestions = try c.decodeIfPresent([Suggestion].self, forKey: .suggestions) ?? []
    isPlan = try c.decodeIfPresent(Bool.self, forKey: .isPlan) ?? false
    plan = try c.decodeIfPresent(String.self, forKey: .plan)
    isFolderTrust = try c.decodeIfPresent(Bool.self, forKey: .isFolderTrust) ?? false
  }
}

/// One question of an AskUserQuestion request.
public struct WireQuestion: Codable, Sendable, Equatable, Identifiable {
  public struct Option: Codable, Sendable, Equatable {
    public var label: String
    public var description: String?

    public init(label: String, description: String? = nil) {
      self.label = label
      self.description = description
    }
  }

  public var id: String { question }
  public var question: String
  public var header: String?
  public var options: [Option]
  public var multiSelect: Bool

  public init(question: String, header: String? = nil, options: [Option], multiSelect: Bool) {
    self.question = question
    self.header = header
    self.options = options
    self.multiSelect = multiSelect
  }

  private enum CodingKeys: String, CodingKey { case question, header, options, multiSelect }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    question = try c.decode(String.self, forKey: .question)
    header = try c.decodeIfPresent(String.self, forKey: .header)
    options = try c.decodeIfPresent([Option].self, forKey: .options) ?? []
    multiSelect = try c.decodeIfPresent(Bool.self, forKey: .multiSelect) ?? false
  }
}

/// An MCP server's form, or its link to open (which only the Mac does).
public struct WireForm: Codable, Sendable, Equatable {
  public var server: String
  public var message: String
  public var fields: [WireFormField]
  /// Set when the server asks the person to open a link: Decline and Cancel only.
  public var link: String?
  /// A request Drakar can't show: Decline and Cancel only.
  public var unsupported: Bool

  public init(
    server: String, message: String, fields: [WireFormField] = [], link: String? = nil,
    unsupported: Bool = false
  ) {
    self.server = server
    self.message = message
    self.fields = fields
    self.link = link
    self.unsupported = unsupported
  }

  /// Whether Submit is offered at all.
  public var canAccept: Bool { link == nil && !unsupported }

  private enum CodingKeys: String, CodingKey { case server, message, fields, link, unsupported }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    server = try c.decode(String.self, forKey: .server)
    message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
    fields = try c.decodeIfPresent([WireFormField].self, forKey: .fields) ?? []
    link = try c.decodeIfPresent(String.self, forKey: .link)
    unsupported = try c.decodeIfPresent(Bool.self, forKey: .unsupported) ?? false
  }
}

public struct WireFormField: Codable, Sendable, Equatable, Identifiable {
  public enum Kind: String, LenientEnum {
    case text, number, integer, flag, choice, choices, unknown
    public static let fallback = Kind.unknown
  }

  public struct Option: Codable, Sendable, Equatable {
    public var value: String
    public var title: String

    public init(value: String, title: String) {
      self.value = value
      self.title = title
    }
  }

  public var id: String { key }
  public var key: String
  public var title: String
  public var description: String?
  public var kind: Kind
  public var options: [Option]
  public var isRequired: Bool
  /// A password, token or key: typed hidden, never kept once sent.
  public var isSecret: Bool
  /// What the field starts with, as the Mac's card fills it.
  public var initial: FormValue?

  public init(
    key: String, title: String, description: String? = nil, kind: Kind, options: [Option] = [],
    isRequired: Bool = false, isSecret: Bool = false, initial: FormValue? = nil
  ) {
    self.key = key
    self.title = title
    self.description = description
    self.kind = kind
    self.options = options
    self.isRequired = isRequired
    self.isSecret = isSecret
    self.initial = initial
  }

  private enum CodingKeys: String, CodingKey {
    case key, title, description, kind, options, isRequired, isSecret, initial
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    key = try c.decode(String.self, forKey: .key)
    title = try c.decodeIfPresent(String.self, forKey: .title) ?? key
    description = try c.decodeIfPresent(String.self, forKey: .description)
    kind = try c.decode(Kind.self, forKey: .kind)
    options = try c.decodeIfPresent([Option].self, forKey: .options) ?? []
    isRequired = try c.decodeIfPresent(Bool.self, forKey: .isRequired) ?? false
    isSecret = try c.decodeIfPresent(Bool.self, forKey: .isSecret) ?? false
    initial = try c.decodeIfPresent(FormValue.self, forKey: .initial)
  }
}

/// A form field's value: what its card holds (`ElicitationInput` on the Mac).
public enum FormValue: Codable, Sendable, Equatable, Hashable {
  /// Text and number fields, as typed.
  case text(String)
  case flag(Bool)
  /// A choice (one) or choices, by option value.
  case picks([String])

  private enum CodingKeys: String, CodingKey { case text, flag, picks }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    if let text = try c.decodeIfPresent(String.self, forKey: .text) {
      self = .text(text)
    } else if let flag = try c.decodeIfPresent(Bool.self, forKey: .flag) {
      self = .flag(flag)
    } else {
      self = .picks(try c.decodeIfPresent([String].self, forKey: .picks) ?? [])
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .text(let text): try c.encode(text, forKey: .text)
    case .flag(let flag): try c.encode(flag, forKey: .flag)
    case .picks(let picks): try c.encode(picks, forKey: .picks)
    }
  }
}

/// How a form is answered.
public enum FormAction: String, LenientEnum {
  case accept, decline, cancel, unknown
  public static let fallback = FormAction.unknown
}

/// What the Mac does with a permission prompt.
public enum Verdict: String, LenientEnum {
  case allow, deny, unknown
  public static let fallback = Verdict.unknown
}

/// A session to start (`RequestBody.start`).
public struct WireStart: Codable, Sendable, Equatable {
  /// The permission modes a session starts in, as the Mac's picker names them.
  public enum Mode: String, LenientEnum {
    case ask, plan, acceptEdits, auto, bypass, unknown
    public static let fallback = Mode.unknown

    /// Does unasked what a permission prompt would put to the person.
    public var decidesForThePerson: Bool {
      switch self {
      case .acceptEdits, .auto, .bypass: true
      case .ask, .plan, .unknown: false
      }
    }
  }

  public var folder: String
  public var runner: String?
  public var agent: WireAgent?
  public var mode: Mode?
  public var prompt: String
  /// The team it leads from its first prompt; nil for Solo.
  public var teamID: String?

  public init(
    folder: String, runner: String? = nil, agent: WireAgent? = nil, mode: Mode? = nil,
    prompt: String, teamID: String? = nil
  ) {
    self.folder = folder
    self.runner = runner
    self.agent = agent
    self.mode = mode
    self.prompt = prompt
    self.teamID = teamID
  }
}

// MARK: - Coding: `{"type": name, …payload}`

private enum PendingKeys: String, CodingKey { case type, permission, questions, form }

extension WirePending: Codable {
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: PendingKeys.self)
    let type = try c.decode(String.self, forKey: .type)
    switch type {
    case "permission": self = .permission(try c.decode(WirePermission.self, forKey: .permission))
    case "question": self = .question(try c.decode([WireQuestion].self, forKey: .questions))
    case "form": self = .form(try c.decode(WireForm.self, forKey: .form))
    default: self = .unknown(type)
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: PendingKeys.self)
    switch self {
    case .permission(let permission):
      try c.encode("permission", forKey: .type)
      try c.encode(permission, forKey: .permission)
    case .question(let questions):
      try c.encode("question", forKey: .type)
      try c.encode(questions, forKey: .questions)
    case .form(let form):
      try c.encode("form", forKey: .type)
      try c.encode(form, forKey: .form)
    case .unknown(let type):
      try c.encode(type, forKey: .type)
    }
  }
}

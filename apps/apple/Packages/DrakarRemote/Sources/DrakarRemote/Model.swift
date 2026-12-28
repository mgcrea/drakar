import Foundation

// The phone's copies of what the Mac's `SessionSource` lists (spec §4.3), its own types so
// that a phone and a Mac some versions apart still talk: every enum decodes a value it does
// not know as `.unknown` rather than failing the message.

/// A string-backed enum whose unknown values decode as `fallback`.
public protocol LenientEnum: RawRepresentable, Codable, Sendable, Equatable
where RawValue == String {
  static var fallback: Self { get }
}

extension LenientEnum {
  public init(from decoder: Decoder) throws {
    let raw = try decoder.singleValueContainer().decode(String.self)
    self = Self(rawValue: raw) ?? .fallback
  }
}

public enum WireAgent: String, LenientEnum {
  case claude, codex, agy, grok, unknown
  public static let fallback = WireAgent.unknown
}

public enum WireState: String, LenientEnum {
  case working, waiting, idle, reconnecting, unreachable, ended, unknown
  public static let fallback = WireState.unknown
}

public enum WirePlace: String, LenientEnum {
  case window, background, elsewhere, unknown
  public static let fallback = WirePlace.unknown
}

public struct WireSession: Codable, Sendable, Equatable, Identifiable {
  public var id: String
  public var title: String?
  public var agent: WireAgent
  public var folder: String
  public var runner: String?
  public var state: WireState
  public var waitingFor: String?
  public var model: String?
  public var contextUsed: Int?
  public var contextLimit: Int?
  public var lastActivity: Date?
  public var place: WirePlace
  public var followedOnly: Bool
  public var readOnly: Bool
  public var heldBy: String?
  public var costUSD: Double?
  public var lastLine: String?
  /// The session it works for, which the list folds it under (`SessionFolding`): a reviewer,
  /// a team worker, a read-only or role-tagged start. Nil from an older Mac, whose list
  /// stays flat.
  public var parentID: String?
  /// What it does for `parentID`: `review`, a team role, or nil.
  public var role: String?
  /// The team it leads, or could lead; nil when it can lead none, and from an older Mac.
  public var team: WireTeamMark?

  public init(
    id: String, title: String? = nil, agent: WireAgent, folder: String, runner: String? = nil,
    state: WireState, waitingFor: String? = nil, model: String? = nil, contextUsed: Int? = nil,
    contextLimit: Int? = nil, lastActivity: Date? = nil, place: WirePlace,
    followedOnly: Bool = false, readOnly: Bool = false, heldBy: String? = nil,
    costUSD: Double? = nil, lastLine: String? = nil, parentID: String? = nil,
    role: String? = nil, team: WireTeamMark? = nil
  ) {
    self.id = id
    self.title = title
    self.agent = agent
    self.folder = folder
    self.runner = runner
    self.state = state
    self.waitingFor = waitingFor
    self.model = model
    self.contextUsed = contextUsed
    self.contextLimit = contextLimit
    self.lastActivity = lastActivity
    self.place = place
    self.followedOnly = followedOnly
    self.readOnly = readOnly
    self.heldBy = heldBy
    self.costUSD = costUSD
    self.lastLine = lastLine
    self.parentID = parentID
    self.role = role
    self.team = team
  }
}

public enum WireAttentionKind: String, LenientEnum {
  case permission, question, plan, elicitation, askedInText, offeredInText, unknown
  public static let fallback = WireAttentionKind.unknown
}

/// One thing a session wants the person for.
public struct WireAttention: Codable, Sendable, Equatable {
  public var session: WireSession
  public var kind: WireAttentionKind
  /// The ask's text, or a one-line account of the request: the tool and what it would run.
  public var text: String?
  /// The request to answer, as the Mac names it (phase 2 answers it).
  public var requestID: String?
  /// The teammate's question it is, which the lead's own reply would not answer (minor 2):
  /// answered with `answerNote`.
  public var noteID: String?
  /// The ask or offer in text it is, one message's (minor 3): a reply names it, so that one
  /// written late does not reach a session that moved on.
  public var askID: String?
  /// It can be answered where it is listed: a window's session.
  public var answerable: Bool
  /// The request whole, to answer it (minor 1); nil from an older Mac, and for an ask in text.
  public var pending: WirePending?

  public init(
    session: WireSession, kind: WireAttentionKind, text: String? = nil, requestID: String? = nil,
    noteID: String? = nil, askID: String? = nil, answerable: Bool, pending: WirePending? = nil
  ) {
    self.session = session
    self.kind = kind
    self.text = text
    self.requestID = requestID
    self.noteID = noteID
    self.askID = askID
    self.answerable = answerable
    self.pending = pending
  }
}

public struct WireProject: Codable, Sendable, Equatable {
  public var folder: String
  public var runner: String?
  public var isOpen: Bool

  public init(folder: String, runner: String? = nil, isOpen: Bool) {
    self.folder = folder
    self.runner = runner
    self.isOpen = isOpen
  }
}

public struct WireRunner: Codable, Sendable, Equatable {
  public var name: String
  public var isConnected: Bool

  public init(name: String, isConnected: Bool) {
    self.name = name
    self.isConnected = isConnected
  }
}

/// A transcript entry as the phone draws it (spec §4.3), keyed by the Mac's entry id.
public struct Item: Codable, Sendable, Equatable, Identifiable {
  public enum Kind: String, LenientEnum {
    case prompt, text, thinking, tool, notice, failure, queued, unknown
    public static let fallback = Kind.unknown
  }

  public var id: String
  public var kind: Kind
  /// What a prompt, text, thinking, notice, failure or queued prompt says; markdown for text.
  public var text: String?
  public var tool: Tool?
  /// Inside a subagent's run.
  public var isSubagent: Bool

  public init(
    id: String, kind: Kind, text: String? = nil, tool: Tool? = nil, isSubagent: Bool = false
  ) {
    self.id = id
    self.kind = kind
    self.text = text
    self.tool = tool
    self.isSubagent = isSubagent
  }
}

/// A tool call, closed by default on the phone: its kind, what it acts on, and how it went.
public struct Tool: Codable, Sendable, Equatable {
  public enum Kind: String, LenientEnum {
    case shell, read, search, fileChange, web, subagent, question, planApproval, todos, mcp, other
    public static let fallback = Kind.other
  }

  public enum Status: String, LenientEnum {
    case running, done, failed, denied, unknown
    public static let fallback = Status.unknown
  }

  /// How many lines of a diff an item carries; the rest is on the Mac.
  public static let diffLineLimit = 400
  /// How much of a tool's output an item carries.
  public static let outputLimit = 2048

  public var kind: Kind
  /// The tool's own name, as the agent called it.
  public var name: String
  /// What it acts on: the command, the path, the pattern.
  public var target: String?
  public var status: Status
  /// The head of what it returned, at most `outputLimit` bytes of UTF-8.
  public var output: String?
  public var outputTruncated: Bool
  public var diff: [DiffLine]?
  /// Lines of the diff left out past `diffLineLimit`.
  public var moreLines: Int

  public init(
    kind: Kind, name: String, target: String? = nil, status: Status, output: String? = nil,
    outputTruncated: Bool = false, diff: [DiffLine]? = nil, moreLines: Int = 0
  ) {
    self.kind = kind
    self.name = name
    self.target = target
    self.status = status
    self.output = output
    self.outputTruncated = outputTruncated
    self.diff = diff
    self.moreLines = moreLines
  }
}

public struct DiffLine: Codable, Sendable, Equatable {
  public enum Kind: String, LenientEnum {
    case context, added, removed, gap, unknown
    public static let fallback = Kind.unknown
  }

  public var kind: Kind
  public var text: String

  public init(kind: Kind, text: String) {
    self.kind = kind
    self.text = text
  }
}

/// Some of a transcript's items, oldest first, and whether more come before them.
public struct Page: Codable, Sendable, Equatable {
  /// What a page aims to weigh at most, encoded: well under a frame's 1 MiB.
  public static let byteBudget = 512 * 1024

  public var items: [Item]
  public var hasEarlier: Bool
  public var isRunning: Bool

  public init(items: [Item], hasEarlier: Bool, isRunning: Bool = false) {
    self.items = items
    self.hasEarlier = hasEarlier
    self.isRunning = isRunning
  }
}

extension Item {
  /// How much text one item carries; a longer one is cut, and says so in its last line.
  public static let textLimit = 64 * 1024
}

extension Page {
  /// The newest items of `items` that end before `before` (all of them when nil), at most
  /// `count`, and fewer if they would weigh more than `byteBudget` encoded: the oldest go
  /// first. One item is always kept, so a page is never empty while items are left.
  public static func ending(
    before: String? = nil, count: Int, of items: [Item], isRunning: Bool = false
  ) -> Page {
    let end = before.flatMap { id in items.firstIndex { $0.id == id } } ?? items.endIndex
    var start = max(items.startIndex, end - max(count, 1))
    let encoder = JSONEncoder.wire
    func weight(_ range: Range<Int>) -> Int {
      (try? encoder.encode(Array(items[range])).count) ?? Int.max
    }
    while end - start > 1, weight(start..<end) > byteBudget {
      // Halve what is over rather than drop one at a time: a transcript can hold thousands.
      start += max(1, (end - start) / 4)
    }
    return Page(
      items: Array(items[start..<end]), hasEarlier: start > items.startIndex, isRunning: isRunning)
  }
}

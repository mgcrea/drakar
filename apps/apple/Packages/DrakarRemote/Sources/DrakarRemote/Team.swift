import Foundation

// A session's team as the phone shows it: the lead's row carries a mark, and the whole of it is
// asked for when its screen opens, then again each time the mark moves.

/// The team of a session that can lead one, on its row (`WireSession.team`).
public struct WireTeamMark: Codable, Sendable, Equatable, Hashable {
  /// The team it leads; nil for Solo.
  public var name: String?
  /// The workers it delegated that are still open, whichever team it led then.
  public var workers: Int
  /// The questions and blockers nobody answered yet.
  public var waiting: Int
  /// Moves whenever the team is worth asking for again. It has no other meaning.
  public var revision: Int

  public init(name: String? = nil, workers: Int = 0, waiting: Int = 0, revision: Int = 0) {
    self.name = name
    self.workers = workers
    self.waiting = waiting
    self.revision = revision
  }

  /// Neither a team nor what is left of one: it works alone.
  public var isSolo: Bool { name == nil && workers == 0 }
}

/// A team set up in the Mac's Settings, for a session to lead.
public struct WireTeamChoice: Codable, Sendable, Equatable, Identifiable {
  public struct Role: Codable, Sendable, Equatable {
    /// `research`, `implementation`, `review`, `fact_research`, `testing`, as the Mac names it.
    public var name: String
    /// The lead must delegate to it, rather than may.
    public var isAlways: Bool
    /// Its agents and models (`claude/opus`), the first one asked first.
    public var workers: [String]

    public init(name: String, isAlways: Bool = false, workers: [String]) {
      self.name = name
      self.isAlways = isAlways
      self.workers = workers
    }
  }

  public var id: String
  public var name: String
  public var roles: [Role]

  public init(id: String, name: String, roles: [Role] = []) {
    self.id = id
    self.name = name
    self.roles = roles
  }
}

/// The team one session leads, now.
public struct WireTeam: Codable, Sendable, Equatable {
  /// Nil for Solo; its workers may be at work still.
  public var teamID: String?
  /// The workers, without the lead.
  public var members: [WireTeamMember]
  /// Every note that waits on an answer, then the latest others, oldest first in each.
  public var waiting: [WireTeamNote]
  public var recent: [WireTeamNote]

  public init(
    teamID: String? = nil, members: [WireTeamMember] = [], waiting: [WireTeamNote] = [],
    recent: [WireTeamNote] = []
  ) {
    self.teamID = teamID
    self.members = members
    self.waiting = waiting
    self.recent = recent
  }
}

public struct WireTeamMember: Codable, Sendable, Equatable, Identifiable {
  /// Its place in the team, which a note names.
  public var id: String
  /// Its session, whose row says how it is doing; nil until it has one.
  public var sessionID: String?
  public var title: String
  public var agent: WireAgent
  public var role: String?

  public init(
    id: String, sessionID: String? = nil, title: String, agent: WireAgent, role: String? = nil
  ) {
    self.id = id
    self.sessionID = sessionID
    self.title = title
    self.agent = agent
    self.role = role
  }
}

public struct WireTeamNote: Codable, Sendable, Equatable, Identifiable {
  public enum Kind: String, LenientEnum {
    case question, blocker, answer, directive, update, ack, unknown
    public static let fallback = Kind.unknown
  }

  /// How one that needed a response stopped needing it.
  public enum Outcome: String, LenientEnum {
    case answered, dismissed, left, unknown
    public static let fallback = Outcome.unknown
  }

  public var id: String
  public var kind: Kind
  /// Who wrote it, in words, and its member when it is one.
  public var sender: String
  public var senderID: String?
  /// Who it went to, in words.
  public var recipients: String
  public var text: String
  public var date: Date
  public var outcome: Outcome?

  public init(
    id: String, kind: Kind, sender: String, senderID: String? = nil, recipients: String,
    text: String, date: Date, outcome: Outcome? = nil
  ) {
    self.id = id
    self.kind = kind
    self.sender = sender
    self.senderID = senderID
    self.recipients = recipients
    self.text = text
    self.date = date
    self.outcome = outcome
  }
}

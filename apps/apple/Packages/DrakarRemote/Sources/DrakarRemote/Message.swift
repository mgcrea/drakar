import Foundation

/// The protocol's version (spec §4.2): a major mismatch closes the channel with a sentence
/// the other side shows; a minor adds messages and fields, each side skipping what it does
/// not know.
public enum WireVersion {
  public static let major = 1
  public static let minor = 0
}

/// The first message each way once the channel opens.
public struct Hello: Codable, Sendable, Equatable {
  public var major: Int
  public var minor: Int
  public var appVersion: String
  /// The Mac's name, as Settings › iPhone and the phone show it; nil from the phone.
  public var macName: String?
  /// Each agent's colour, `#RRGGBB`, as the Mac's Appearance settings give them.
  public var agentColors: [String: String]?
  /// A fresh random value the other side must echo (`Handshake`).
  public var challenge: String
  /// The other side's challenge, echoed: proof this side's context is this connection's.
  public var echo: String?

  public init(
    major: Int = WireVersion.major, minor: Int = WireVersion.minor, appVersion: String,
    macName: String? = nil, agentColors: [String: String]? = nil,
    challenge: String = Handshake.newChallenge(), echo: String? = nil
  ) {
    self.major = major
    self.minor = minor
    self.appVersion = appVersion
    self.macName = macName
    self.agentColors = agentColors
    self.challenge = challenge
    self.echo = echo
  }
}

/// What travels inside the channel.
public enum Message: Sendable, Equatable {
  case hello(Hello)
  /// The Mac's second word, echoing the phone's challenge: from here its frames are fresh.
  case ready(echo: String)
  case request(Request)
  case response(Response)
  case event(Event)
  /// The channel closes, saying why: a major mismatch, a revoke.
  case goodbye(reason: String)
  case unknown(String)
}

public struct Request: Codable, Sendable, Equatable {
  public var id: UInt32
  public var body: RequestBody

  public init(id: UInt32, body: RequestBody) {
    self.id = id
    self.body = body
  }
}

/// What the phone asks. Phase 1 reads; what a later version adds decodes here as `.unknown`
/// and is answered `refused`.
public enum RequestBody: Sendable, Equatable {
  case sessions(includeEnded: Bool)
  case attention
  case projects
  /// The last `last` items of a session's transcript, then `items` events as it moves.
  case follow(sessionID: String, last: Int)
  /// `count` items before `before`.
  case earlier(sessionID: String, before: String, count: Int)
  case unfollow(sessionID: String)
  /// The phone forgets this Mac: the Mac forgets the phone.
  case unpair
  case unknown(String)
}

public struct Response: Codable, Sendable, Equatable {
  public var id: UInt32
  public var result: ResponseResult

  public init(id: UInt32, result: ResponseResult) {
    self.id = id
    self.result = result
  }
}

public enum ResponseResult: Sendable, Equatable {
  case ok
  /// Not done, and why, in the sentence the Mac's own window would show.
  case refused(String)
  case sessions([WireSession])
  case attention([WireAttention])
  case projects([WireProject], runner: WireRunner?)
  case page(Page)
  case unknown(String)
}

/// What the Mac says unasked.
public enum Event: Sendable, Equatable {
  case sessionsChanged([WireSession])
  case attentionChanged([WireAttention])
  /// A followed transcript moved: items new or changed, and items gone.
  case items(sessionID: String, upserted: [Item], removed: [String], isRunning: Bool)
  /// Whether work may be sent now; the composer's sentence when not.
  case licence(refusal: String?)
  case unknown(String)
}

// MARK: - Coding: `{"type": name, …payload}`, unknown names kept, never thrown

private enum TaggedKeys: String, CodingKey {
  case type, hello, request, response, event, reason
  case includeEnded, sessionID, last, before, count
  case sessions, attention, projects, runner, page, message
  case upserted, removed, isRunning, refusal, echo
}

extension Message: Codable {
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: TaggedKeys.self)
    let type = try c.decode(String.self, forKey: .type)
    switch type {
    case "hello": self = .hello(try c.decode(Hello.self, forKey: .hello))
    case "ready": self = .ready(echo: try c.decode(String.self, forKey: .echo))
    case "request": self = .request(try c.decode(Request.self, forKey: .request))
    case "response": self = .response(try c.decode(Response.self, forKey: .response))
    case "event": self = .event(try c.decode(Event.self, forKey: .event))
    case "goodbye": self = .goodbye(reason: try c.decode(String.self, forKey: .reason))
    default: self = .unknown(type)
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: TaggedKeys.self)
    switch self {
    case .hello(let hello):
      try c.encode("hello", forKey: .type)
      try c.encode(hello, forKey: .hello)
    case .ready(let echo):
      try c.encode("ready", forKey: .type)
      try c.encode(echo, forKey: .echo)
    case .request(let request):
      try c.encode("request", forKey: .type)
      try c.encode(request, forKey: .request)
    case .response(let response):
      try c.encode("response", forKey: .type)
      try c.encode(response, forKey: .response)
    case .event(let event):
      try c.encode("event", forKey: .type)
      try c.encode(event, forKey: .event)
    case .goodbye(let reason):
      try c.encode("goodbye", forKey: .type)
      try c.encode(reason, forKey: .reason)
    case .unknown(let type):
      try c.encode(type, forKey: .type)
    }
  }
}

extension RequestBody: Codable {
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: TaggedKeys.self)
    let type = try c.decode(String.self, forKey: .type)
    switch type {
    case "sessions":
      self = .sessions(
        includeEnded: try c.decodeIfPresent(Bool.self, forKey: .includeEnded) ?? false)
    case "attention": self = .attention
    case "projects": self = .projects
    case "follow":
      self = .follow(
        sessionID: try c.decode(String.self, forKey: .sessionID),
        last: try c.decode(Int.self, forKey: .last))
    case "earlier":
      self = .earlier(
        sessionID: try c.decode(String.self, forKey: .sessionID),
        before: try c.decode(String.self, forKey: .before),
        count: try c.decode(Int.self, forKey: .count))
    case "unfollow": self = .unfollow(sessionID: try c.decode(String.self, forKey: .sessionID))
    case "unpair": self = .unpair
    default: self = .unknown(type)
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: TaggedKeys.self)
    switch self {
    case .sessions(let includeEnded):
      try c.encode("sessions", forKey: .type)
      try c.encode(includeEnded, forKey: .includeEnded)
    case .attention: try c.encode("attention", forKey: .type)
    case .projects: try c.encode("projects", forKey: .type)
    case .follow(let sessionID, let last):
      try c.encode("follow", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
      try c.encode(last, forKey: .last)
    case .earlier(let sessionID, let before, let count):
      try c.encode("earlier", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
      try c.encode(before, forKey: .before)
      try c.encode(count, forKey: .count)
    case .unfollow(let sessionID):
      try c.encode("unfollow", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
    case .unpair: try c.encode("unpair", forKey: .type)
    case .unknown(let type): try c.encode(type, forKey: .type)
    }
  }
}

extension ResponseResult: Codable {
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: TaggedKeys.self)
    let type = try c.decode(String.self, forKey: .type)
    switch type {
    case "ok": self = .ok
    case "refused": self = .refused(try c.decode(String.self, forKey: .message))
    case "sessions": self = .sessions(try c.decode([WireSession].self, forKey: .sessions))
    case "attention": self = .attention(try c.decode([WireAttention].self, forKey: .attention))
    case "projects":
      self = .projects(
        try c.decode([WireProject].self, forKey: .projects),
        runner: try c.decodeIfPresent(WireRunner.self, forKey: .runner))
    case "page": self = .page(try c.decode(Page.self, forKey: .page))
    default: self = .unknown(type)
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: TaggedKeys.self)
    switch self {
    case .ok: try c.encode("ok", forKey: .type)
    case .refused(let message):
      try c.encode("refused", forKey: .type)
      try c.encode(message, forKey: .message)
    case .sessions(let sessions):
      try c.encode("sessions", forKey: .type)
      try c.encode(sessions, forKey: .sessions)
    case .attention(let items):
      try c.encode("attention", forKey: .type)
      try c.encode(items, forKey: .attention)
    case .projects(let projects, let runner):
      try c.encode("projects", forKey: .type)
      try c.encode(projects, forKey: .projects)
      try c.encodeIfPresent(runner, forKey: .runner)
    case .page(let page):
      try c.encode("page", forKey: .type)
      try c.encode(page, forKey: .page)
    case .unknown(let type): try c.encode(type, forKey: .type)
    }
  }
}

extension Event: Codable {
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: TaggedKeys.self)
    let type = try c.decode(String.self, forKey: .type)
    switch type {
    case "sessionsChanged":
      self = .sessionsChanged(try c.decode([WireSession].self, forKey: .sessions))
    case "attentionChanged":
      self = .attentionChanged(try c.decode([WireAttention].self, forKey: .attention))
    case "items":
      self = .items(
        sessionID: try c.decode(String.self, forKey: .sessionID),
        upserted: try c.decode([Item].self, forKey: .upserted),
        removed: try c.decode([String].self, forKey: .removed),
        isRunning: try c.decodeIfPresent(Bool.self, forKey: .isRunning) ?? false)
    case "licence":
      self = .licence(refusal: try c.decodeIfPresent(String.self, forKey: .refusal))
    default: self = .unknown(type)
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: TaggedKeys.self)
    switch self {
    case .sessionsChanged(let sessions):
      try c.encode("sessionsChanged", forKey: .type)
      try c.encode(sessions, forKey: .sessions)
    case .attentionChanged(let items):
      try c.encode("attentionChanged", forKey: .type)
      try c.encode(items, forKey: .attention)
    case .items(let sessionID, let upserted, let removed, let isRunning):
      try c.encode("items", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
      try c.encode(upserted, forKey: .upserted)
      try c.encode(removed, forKey: .removed)
      try c.encode(isRunning, forKey: .isRunning)
    case .licence(let refusal):
      try c.encode("licence", forKey: .type)
      try c.encodeIfPresent(refusal, forKey: .refusal)
    case .unknown(let type): try c.encode(type, forKey: .type)
    }
  }
}

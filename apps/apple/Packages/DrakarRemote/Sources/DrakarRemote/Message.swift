import Foundation

/// The protocol's version (spec §4.2): a major mismatch closes the channel with a sentence
/// the other side shows; a minor adds messages and fields, each side skipping what it does
/// not know.
public enum WireVersion {
  public static let major = 1
  /// 1: pending requests in the Inbox, and the writes (phase 2).
  /// 2: teams: the one a session leads, its notes, and the pick of one.
  /// 3: an id on each write that must happen once, and on each ask in text.
  public static let minor = 3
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
  /// This connection's number for it, which its response carries.
  public var id: UInt32
  public var body: RequestBody
  /// Names a write that must happen once (`RequestBody.happensOnce`), the same when the phone
  /// asks again for one it never heard back about: the Mac then answers what it answered, and
  /// does nothing twice (minor 3).
  public var writeID: String?

  public init(id: UInt32, body: RequestBody, writeID: String? = nil) {
    self.id = id
    self.body = body
    self.writeID = writeID
  }
}

/// What the phone asks. What a later version adds decodes here as `.unknown` and is answered
/// `refused`. The writes (minor 1) carry intent: the Mac builds the reply from the request it
/// holds, as its own controls do.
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
  /// Sent now, or queued behind the running turn: answered `sent(queued:)`. `askID`
  /// (`WireAttention.askID`): a reply to that ask, refused once the session has moved on from
  /// it (minor 3); nil for a message of its own.
  case send(sessionID: String, text: String, askID: String? = nil)
  /// Ends the running turn and drops what was queued, as the Stop button does.
  case stop(sessionID: String)
  /// Ends the running turn so the first queued prompt runs now.
  case sendNow(sessionID: String)
  /// A background session reattached in its project window, nothing sent.
  case takeIntoWindow(sessionID: String)
  /// Ends the session; its tab on the Mac stays.
  case end(sessionID: String)
  /// Allow (with suggestions by index) or deny a permission prompt or a plan.
  case answerPermission(
    sessionID: String, requestID: String, verdict: Verdict, always: [Int], message: String?,
    interrupt: Bool)
  /// Each question's text to its answer.
  case answerQuestion(sessionID: String, requestID: String, answers: [String: String])
  case answerForm(
    sessionID: String, requestID: String, action: FormAction, values: [String: FormValue])
  /// Answered `started(sessionID:)`.
  case start(WireStart)
  /// The teams a session can lead: answered `teams`.
  case teams
  /// The team `sessionID` leads, its members and its notes: answered `team`.
  case team(sessionID: String)
  /// The team `sessionID` leads from its next prompt on; nil for Solo.
  case setTeam(sessionID: String, teamID: String?)
  /// A note left in a teammate's mailbox (`member`), or in everyone's. It starts no turn.
  case postNote(sessionID: String, member: String?, text: String)
  /// The person's answer to a teammate's question or blocker.
  case answerNote(sessionID: String, noteID: String, text: String)
  /// The person gives no answer to it: the team is told not to wait.
  case dismissNote(sessionID: String, noteID: String)
  case unknown(String)

  /// Sends work, which the device's Send work switch and the licence gate govern.
  public var sendsWork: Bool {
    switch self {
    case .send, .stop, .sendNow, .end, .start, .setTeam, .postNote, .answerNote, .dismissNote: true
    default: false
    }
  }

  /// Done twice, it would do more than the person asked, or be refused though it was done.
  /// Not what steers a session (stop, send now, end): asked again, it must act again, on the
  /// turn that runs then.
  public var happensOnce: Bool {
    switch self {
    case .send, .start, .answerPermission, .answerQuestion, .answerForm, .postNote, .answerNote,
      .dismissNote:
      true
    default: false
    }
  }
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
  case sent(queued: Bool)
  case started(sessionID: String)
  /// `defaultID`: the one the Mac gives a new session; nil for Solo.
  case teams([WireTeamChoice], defaultID: String?)
  case team(WireTeam)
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
  case text, requestID, verdict, always, interrupt, answers, action, values, start, queued
  case team, teams, teamID, defaultID, member, noteID, askID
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
    case "send":
      self = .send(
        sessionID: try c.decode(String.self, forKey: .sessionID),
        text: try c.decode(String.self, forKey: .text),
        askID: try c.decodeIfPresent(String.self, forKey: .askID))
    case "stop": self = .stop(sessionID: try c.decode(String.self, forKey: .sessionID))
    case "sendNow": self = .sendNow(sessionID: try c.decode(String.self, forKey: .sessionID))
    case "takeIntoWindow":
      self = .takeIntoWindow(sessionID: try c.decode(String.self, forKey: .sessionID))
    case "end": self = .end(sessionID: try c.decode(String.self, forKey: .sessionID))
    case "answerPermission":
      self = .answerPermission(
        sessionID: try c.decode(String.self, forKey: .sessionID),
        requestID: try c.decode(String.self, forKey: .requestID),
        verdict: try c.decode(Verdict.self, forKey: .verdict),
        always: try c.decodeIfPresent([Int].self, forKey: .always) ?? [],
        message: try c.decodeIfPresent(String.self, forKey: .message),
        interrupt: try c.decodeIfPresent(Bool.self, forKey: .interrupt) ?? false)
    case "answerQuestion":
      self = .answerQuestion(
        sessionID: try c.decode(String.self, forKey: .sessionID),
        requestID: try c.decode(String.self, forKey: .requestID),
        answers: try c.decode([String: String].self, forKey: .answers))
    case "answerForm":
      self = .answerForm(
        sessionID: try c.decode(String.self, forKey: .sessionID),
        requestID: try c.decode(String.self, forKey: .requestID),
        action: try c.decode(FormAction.self, forKey: .action),
        values: try c.decodeIfPresent([String: FormValue].self, forKey: .values) ?? [:])
    case "start": self = .start(try c.decode(WireStart.self, forKey: .start))
    case "teams": self = .teams
    case "team": self = .team(sessionID: try c.decode(String.self, forKey: .sessionID))
    case "setTeam":
      self = .setTeam(
        sessionID: try c.decode(String.self, forKey: .sessionID),
        teamID: try c.decodeIfPresent(String.self, forKey: .teamID))
    case "postNote":
      self = .postNote(
        sessionID: try c.decode(String.self, forKey: .sessionID),
        member: try c.decodeIfPresent(String.self, forKey: .member),
        text: try c.decode(String.self, forKey: .text))
    case "answerNote":
      self = .answerNote(
        sessionID: try c.decode(String.self, forKey: .sessionID),
        noteID: try c.decode(String.self, forKey: .noteID),
        text: try c.decode(String.self, forKey: .text))
    case "dismissNote":
      self = .dismissNote(
        sessionID: try c.decode(String.self, forKey: .sessionID),
        noteID: try c.decode(String.self, forKey: .noteID))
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
    case .send(let sessionID, let text, let askID):
      try c.encode("send", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
      try c.encode(text, forKey: .text)
      try c.encodeIfPresent(askID, forKey: .askID)
    case .stop(let sessionID):
      try c.encode("stop", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
    case .sendNow(let sessionID):
      try c.encode("sendNow", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
    case .takeIntoWindow(let sessionID):
      try c.encode("takeIntoWindow", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
    case .end(let sessionID):
      try c.encode("end", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
    case .answerPermission(
      let sessionID, let requestID, let verdict, let always, let message,
      let interrupt):
      try c.encode("answerPermission", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
      try c.encode(requestID, forKey: .requestID)
      try c.encode(verdict, forKey: .verdict)
      try c.encode(always, forKey: .always)
      try c.encodeIfPresent(message, forKey: .message)
      try c.encode(interrupt, forKey: .interrupt)
    case .answerQuestion(let sessionID, let requestID, let answers):
      try c.encode("answerQuestion", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
      try c.encode(requestID, forKey: .requestID)
      try c.encode(answers, forKey: .answers)
    case .answerForm(let sessionID, let requestID, let action, let values):
      try c.encode("answerForm", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
      try c.encode(requestID, forKey: .requestID)
      try c.encode(action, forKey: .action)
      try c.encode(values, forKey: .values)
    case .start(let start):
      try c.encode("start", forKey: .type)
      try c.encode(start, forKey: .start)
    case .teams: try c.encode("teams", forKey: .type)
    case .team(let sessionID):
      try c.encode("team", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
    case .setTeam(let sessionID, let teamID):
      try c.encode("setTeam", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
      try c.encodeIfPresent(teamID, forKey: .teamID)
    case .postNote(let sessionID, let member, let text):
      try c.encode("postNote", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
      try c.encodeIfPresent(member, forKey: .member)
      try c.encode(text, forKey: .text)
    case .answerNote(let sessionID, let noteID, let text):
      try c.encode("answerNote", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
      try c.encode(noteID, forKey: .noteID)
      try c.encode(text, forKey: .text)
    case .dismissNote(let sessionID, let noteID):
      try c.encode("dismissNote", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
      try c.encode(noteID, forKey: .noteID)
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
    case "sent": self = .sent(queued: try c.decodeIfPresent(Bool.self, forKey: .queued) ?? false)
    case "started": self = .started(sessionID: try c.decode(String.self, forKey: .sessionID))
    case "teams":
      self = .teams(
        try c.decode([WireTeamChoice].self, forKey: .teams),
        defaultID: try c.decodeIfPresent(String.self, forKey: .defaultID))
    case "team": self = .team(try c.decode(WireTeam.self, forKey: .team))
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
    case .sent(let queued):
      try c.encode("sent", forKey: .type)
      try c.encode(queued, forKey: .queued)
    case .started(let sessionID):
      try c.encode("started", forKey: .type)
      try c.encode(sessionID, forKey: .sessionID)
    case .teams(let teams, let defaultID):
      try c.encode("teams", forKey: .type)
      try c.encode(teams, forKey: .teams)
      try c.encodeIfPresent(defaultID, forKey: .defaultID)
    case .team(let team):
      try c.encode("team", forKey: .type)
      try c.encode(team, forKey: .team)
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

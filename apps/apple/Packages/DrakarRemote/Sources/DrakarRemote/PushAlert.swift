import Foundation

/// What a notification says (spec §7), sealed by the Mac for one phone and opened by its
/// notification extension. The relay carries it as ciphertext and shows APNs a placeholder.
public struct PushAlert: Codable, Equatable, Sendable {
  /// The version this build writes and reads. An alert of another keeps the placeholder.
  public static let currentVersion = 1
  /// How long an alert stays worth its actions: older, it is shown as the placeholder with
  /// Open only, so a relay replaying an old one cannot put a stale Allow on the lock screen.
  public static let maximumAge: TimeInterval = 60 * 60
  /// How far ahead of the phone's clock the Mac's may run before an alert is doubted.
  public static let allowedSkew: TimeInterval = 5 * 60
  public static let bodyLimit = 200
  /// A permission's body: long enough for most commands whole, since Allow is under it.
  public static let permissionBodyLimit = 1_000
  public static let titleLimit = 120

  public enum Kind: String, Codable, Sendable {
    case permission, question, plan, form, ask, offer, turnEnd, unknown

    public init(from decoder: Decoder) throws {
      self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
  }

  /// What the notification offers beside Open, which is the tap.
  public enum Action: String, Codable, Sendable {
    case allow, deny, reply
  }

  /// The phone's notification categories, which decide the buttons.
  public enum Category: String, Sendable, CaseIterable {
    case permission, reply, other
  }

  public var version: Int
  public var kind: Kind
  public var sessionID: String
  /// The request an Allow, a Deny or a question's Reply answers.
  public var requestID: String?
  /// The question a Reply answers, exactly as asked: the key `answerQuestion` takes.
  public var question: String?
  /// The teammate's question a Reply answers, rather than writing to its lead.
  public var noteID: String?
  /// The ask or offer in text a Reply answers (`WireAttention.askID`).
  public var askID: String?
  public var project: String
  public var title: String
  public var body: String
  public var actions: [Action]
  /// The Inbox's count when the alert was sent: the app's badge.
  public var inboxCount: Int
  public var sent: Date

  public init(
    kind: Kind, sessionID: String, requestID: String? = nil, question: String? = nil,
    noteID: String? = nil, askID: String? = nil, project: String, title: String, body: String,
    actions: [Action] = [],
    inboxCount: Int,
    sent: Date = Date()
  ) {
    version = Self.currentVersion
    self.kind = kind
    self.sessionID = sessionID
    self.requestID = requestID
    self.question = question
    self.noteID = noteID
    self.askID = askID
    self.project = String(project.prefix(Self.titleLimit))
    self.title = String(title.prefix(Self.titleLimit))
    let limit = kind == .permission ? Self.permissionBodyLimit : Self.bodyLimit
    self.body = Self.clipped(body, to: limit)
    self.actions = actions
    self.inboxCount = inboxCount
    self.sent = sent
    if body.count > limit { dropPermissionActions() }
  }

  /// A command cut short is not one to allow from the lock screen: its end may be the part
  /// that matters. The tap opens it whole.
  mutating func dropPermissionActions() {
    actions.removeAll { $0 == .allow || $0 == .deny }
  }

  private enum CodingKeys: String, CodingKey {
    case version, kind, sessionID, requestID, question, noteID, askID, project, title, body, actions
    case inboxCount, sent
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    version = try c.decode(Int.self, forKey: .version)
    kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .unknown
    sessionID = try c.decode(String.self, forKey: .sessionID)
    requestID = try c.decodeIfPresent(String.self, forKey: .requestID)
    question = try c.decodeIfPresent(String.self, forKey: .question)
    noteID = try c.decodeIfPresent(String.self, forKey: .noteID)
    askID = try c.decodeIfPresent(String.self, forKey: .askID)
    project = try c.decodeIfPresent(String.self, forKey: .project) ?? ""
    title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
    body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
    // An action a newer Mac offers and this phone does not know is left out, not fatal.
    actions = (try c.decodeIfPresent([String].self, forKey: .actions) ?? []).compactMap(
      Action.init(rawValue:))
    inboxCount = try c.decodeIfPresent(Int.self, forKey: .inboxCount) ?? 0
    sent = try c.decode(Date.self, forKey: .sent)
    // A Mac from before the rule cut the command and left the buttons.
    if kind == .permission, body.hasSuffix("…") { dropPermissionActions() }
  }

  /// Allow and Deny together make a permission's buttons; Reply a text field; else Open.
  public var category: Category {
    if actions.contains(.allow), actions.contains(.deny) { return .permission }
    if actions.contains(.reply) { return .reply }
    return .other
  }

  /// Whether the extension shows it as it is: this version, sent within the hour, and not
  /// from further ahead than the clocks can disagree.
  public func isCurrent(at now: Date = Date()) -> Bool {
    version == Self.currentVersion && sent <= now.addingTimeInterval(Self.allowedSkew)
      && now.timeIntervalSince(sent) <= Self.maximumAge
  }

  /// The body cut to `limit` characters, an ellipsis last when anything was cut.
  static func clipped(_ text: String, to limit: Int) -> String {
    guard text.count > limit else { return text }
    return String(text.prefix(max(limit - 1, 0))) + "…"
  }
}

import Foundation

/// A request Claude Code sent and the API refused for its login ("Failed to authenticate:
/// this login reached its time limit…"), while nothing has followed it in the session.
public struct SignInFailure: Sendable, Equatable {
  /// The failure's note, whose card offers to sign in.
  public var entryID: String
  /// The prompt it refused, when nothing answered it before the refusal: what Retry sends
  /// again. Nil when the refused request carried on from a reply, which "continue" resumes.
  public var prompt: String?

  public init(entryID: String, prompt: String?) {
    self.entryID = entryID
    self.prompt = prompt
  }
}

/// `claude auth status`'s answer for one account (`CLAUDE_CONFIG_DIR`), JSON by default since
/// 2.1.x: whether it is signed in, as whom, and until when.
///
/// ```json
/// {"loggedIn": true, "authMethod": "claude.ai", "loginExpiresAt": "2027-01-11T09:08:08.061Z",
///  "email": "…", "orgName": "…", "subscriptionType": "team", …}
/// ```
public struct ClaudeAuthStatus: Sendable, Equatable {
  public var loggedIn: Bool
  /// When the login itself ends and cannot be renewed; nil when the CLI names none (an API
  /// key, a long-lived token).
  public var expiresAt: Date?
  public var email: String?
  public var organization: String?

  public init(
    loggedIn: Bool, expiresAt: Date? = nil, email: String? = nil, organization: String? = nil
  ) {
    self.loggedIn = loggedIn
    self.expiresAt = expiresAt
    self.email = email
    self.organization = organization
  }

  /// The arguments that print it.
  public static let arguments = ["auth", "status"]
  /// The arguments that sign the account in, in a terminal: a browser page, else a code to
  /// paste back.
  public static let loginArguments = ["auth", "login"]

  /// From the command's output; nil for anything not its JSON (an older CLI's text).
  public init?(_ data: Data) {
    guard let json = try? JSONValue.parse(data), let loggedIn = json["loggedIn"]?.boolValue
    else { return nil }
    self.loggedIn = loggedIn
    expiresAt = json["loginExpiresAt"]?.stringValue.flatMap(Self.date)
    email = json["email"]?.stringValue
    organization = json["orgName"]?.stringValue
  }

  /// Signed in, with a login not yet past its end.
  public func isSignedIn(at now: Date) -> Bool {
    guard loggedIn else { return false }
    guard let expiresAt else { return true }
    return expiresAt > now
  }

  /// How long before its end a login is worth a warning.
  public static let warningLead: TimeInterval = 7 * 24 * 3600

  /// A login ending within `warningLead`, not yet ended.
  public func endsSoon(at now: Date) -> Bool {
    guard loggedIn, let expiresAt, expiresAt > now else { return false }
    return expiresAt.timeIntervalSince(now) < Self.warningLead
  }

  private static func date(_ text: String) -> Date? {
    (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
      ?? (try? Date.ISO8601FormatStyle().parse(text))
  }
}

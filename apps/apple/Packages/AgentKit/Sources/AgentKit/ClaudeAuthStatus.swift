import Foundation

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
    struct Response: Decodable {
      let loggedIn: Bool
      let loginExpiresAt: String?
      let email: String?
      let orgName: String?
    }
    guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
    loggedIn = response.loggedIn
    expiresAt = response.loginExpiresAt.flatMap(QuotaWindow.timestamp)
    email = response.email
    organization = response.orgName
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
}

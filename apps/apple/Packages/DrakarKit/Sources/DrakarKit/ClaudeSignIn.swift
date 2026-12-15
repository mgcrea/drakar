import AgentKit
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

public typealias ClaudeAuthStatus = AgentKit.ClaudeAuthStatus

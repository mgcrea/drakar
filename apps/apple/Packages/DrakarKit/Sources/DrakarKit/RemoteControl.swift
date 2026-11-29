import Foundation

/// Claude Code's Remote Control: the session, still running here, can be driven from
/// claude.ai/code and the Claude app too (docs/claude-stream-json.md, "Remote Control").
public enum RemoteControl {
  /// Whether `initialize` says Remote Control can be offered at all: false when managed
  /// settings switch it off for good. Nil for a reply that does not say (an older CLI).
  public static func isAvailable(fromInitialize reply: JSONValue?) -> Bool? {
    reply?["remote_control_available"]?.boolValue
  }

  /// Why an organisation's policy keeps Remote Control off, from `get_settings`; nil when
  /// nothing does.
  public static func lockReason(fromSettings reply: JSONValue?) -> String? {
    guard let reason = reply?["remote_control_policy_lock_reason"]?.stringValue else {
      return nil
    }
    let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}

/// What turning Remote Control on answered: where the session is on claude.ai, and which
/// connection of the process's it is (`bridgeEpoch`), so that word about an older one is
/// not taken for this one.
public struct RemoteControlLink: Sendable, Equatable, Codable {
  /// The session on claude.ai/code, which the Claude app opens too.
  public var sessionURL: URL
  public var bridgeEpoch: Int?
  public var bridgeSessionID: String?

  public init(sessionURL: URL, bridgeEpoch: Int? = nil, bridgeSessionID: String? = nil) {
    self.sessionURL = sessionURL
    self.bridgeEpoch = bridgeEpoch
    self.bridgeSessionID = bridgeSessionID
  }

  /// A `remote_control` reply's; nil for one with no session URL, which an empty success
  /// (turning it off) is.
  public init?(_ reply: JSONValue?) {
    guard let text = reply?["session_url"]?.stringValue, !text.isEmpty,
      let url = URL(string: text), url.scheme == "https"
    else { return nil }
    sessionURL = url
    bridgeEpoch = reply?["bridge_epoch"]?.intValue
    bridgeSessionID = reply?["bridge_session_id"]?.stringValue
  }
}

/// A `system` `bridge_state` line: how the process's connection to claude.ai is doing.
/// 2.1.332 writes `ready` at start, before anything was asked, `connected` once turned on,
/// and `failed` or `policy_disabled` when the connection ends on its own.
public struct BridgeState: Sendable, Equatable {
  public var state: String
  public var detail: String?
  public var bridgeEpoch: Int?

  public init(state: String, detail: String? = nil, bridgeEpoch: Int? = nil) {
    self.state = state
    self.detail = detail
    self.bridgeEpoch = bridgeEpoch
  }

  /// From the line's whole JSON; nil for one with no state.
  public init?(_ json: JSONValue) {
    guard let state = json["state"]?.stringValue else { return nil }
    self.state = state
    let detail = json["detail"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.detail = detail?.isEmpty == false ? detail : nil
    bridgeEpoch = json["bridge_epoch"]?.intValue
  }

  /// The connection ended without being asked to: the process no longer answers claude.ai.
  public var hasEnded: Bool { state == "failed" || state == "policy_disabled" }

  /// Whether this is word about `link`'s connection: one with no epoch is taken for the
  /// current one, as the extension takes it.
  public func concerns(_ link: RemoteControlLink) -> Bool {
    bridgeEpoch == nil || link.bridgeEpoch == nil || bridgeEpoch == link.bridgeEpoch
  }
}

/// Where a session's Remote Control is, as its process last said.
public enum RemoteControlState: Sendable, Equatable {
  case off
  /// Asked to turn on, or to be turned on once the process starts; not answered yet.
  case connecting
  case on(RemoteControlLink)

  public var link: RemoteControlLink? {
    if case .on(let link) = self { link } else { nil }
  }
}

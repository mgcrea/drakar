import Foundation

/// A message another session sent this one, which Claude Code held back from the model:
/// `system/peer_message_hold` (2.1.341, docs/claude-stream-json.md, "Messages from other
/// sessions").
///
/// Claude Code holds such a message when this session or the sender bypasses permission
/// prompts and the other does not, or when a `crossSessionInbound` setting says to. Once the
/// host has said it shows held messages (`set_peer_delivery` with `shows_held_messages`), a
/// held frame carries a preview and the hold lasts until the person answers it
/// (`decide_held_peer_message`); without that, the CLI drops it after its `dialogExpiry`.
///
/// Every field but `state` is optional on the wire. The preview is the sender's words:
/// untrusted, shown to the person and never to a model until they deliver it.
public struct PeerMessageHold: Sendable, Equatable, Identifiable {
  public enum State: String, Sendable {
    case held, released, dropped
  }

  /// The sender's words as the CLI previews them.
  public struct Preview: Sendable, Equatable {
    public var text: String
    /// False when `text` was cut, had hidden characters removed or leaves blocks out.
    public var isWhole: Bool
    /// The whole message's length in UTF-16 code units.
    public var totalChars: Int

    public init(text: String, isWhole: Bool, totalChars: Int) {
      self.text = text
      self.isWhole = isWhole
      self.totalChars = totalChars
    }
  }

  public var state: State
  /// The handle `decide_held_peer_message` takes, the same on every frame of one message.
  public var holdID: String?
  /// The same on every frame of one message: what a notice keeps track of.
  public var messageUUID: String?
  /// Who sent it, as the CLI names the sender. A claim, like `fromName`.
  public var from: String?
  /// The name the sender gave itself.
  public var fromName: String?
  /// The pid the kernel reported for a sender over the local socket.
  public var verifiedPID: Int?
  /// Why it is held: `mode-mismatch`, `no-mode-asserted`, `mode-unknown`,
  /// `explicit-setting`, `repo-setting`, `managed-setting`, `invalid-setting`; nil when it
  /// only waits for room in the queue.
  public var cause: String?
  /// Whether a person may deliver it now (held frames only).
  public var canDeliver: Bool
  /// The narrowest "always" that covers its sender: `mine` or `any`.
  public var alwaysScope: String?
  /// What kind of session this one is, as the person is shown its risk; `made_in` of an
  /// always choice.
  public var sessionClass: String?
  /// Only once the host said it shows held messages.
  public var preview: Preview?
  /// On a dropped frame: what discarded it (`expired`, `refused`, `denied`, `discarded`,
  /// `dropped`).
  public var outcome: String?

  public var id: String { holdID ?? messageUUID ?? "" }

  public init(
    state: State, holdID: String? = nil, messageUUID: String? = nil, from: String? = nil,
    fromName: String? = nil, verifiedPID: Int? = nil, cause: String? = nil,
    canDeliver: Bool = false, alwaysScope: String? = nil, sessionClass: String? = nil,
    preview: Preview? = nil, outcome: String? = nil
  ) {
    self.state = state
    self.holdID = holdID
    self.messageUUID = messageUUID
    self.from = from
    self.fromName = fromName
    self.verifiedPID = verifiedPID
    self.cause = cause
    self.canDeliver = canDeliver
    self.alwaysScope = alwaysScope
    self.sessionClass = sessionClass
    self.preview = preview
    self.outcome = outcome
  }

  init?(_ json: JSONValue) {
    guard let state = json["state"]?.stringValue.flatMap(State.init(rawValue:)) else {
      return nil
    }
    func text(_ key: String) -> String? {
      json[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    }
    self.init(
      state: state, holdID: text("hold_id"), messageUUID: text("message_uuid"),
      from: text("from"), fromName: text("from_name"), verifiedPID: json["verified_pid"]?.intValue,
      cause: text("cause"), canDeliver: json["can_deliver"]?.boolValue == true,
      alwaysScope: text("always_scope"), sessionClass: text("session_class"),
      preview: json["preview"].flatMap { preview in
        preview["text"]?.stringValue.map {
          Preview(
            text: $0, isWhole: preview["is_whole"]?.boolValue ?? false,
            totalChars: preview["total_chars"]?.intValue ?? $0.utf16.count)
        }
      },
      outcome: text("outcome"))
  }

  /// A card can answer it: held, deliverable, with its words to show and a handle to answer.
  public var isAnswerable: Bool {
    state == .held && canDeliver && holdID != nil && preview != nil
  }

  /// "the sender (calls itself @name)", as the extension names it.
  public var sender: String {
    let named = from ?? String(localized: "an unidentified session")
    guard let name = fromName.map(Self.scrubbed), !name.isEmpty else { return named }
    return String(localized: "\(named) (calls itself @\(name))")
  }

  /// Whether "Always deliver in this session" can be offered: the CLI's `always` names both
  /// the scope and the kind of session it was chosen in.
  public var offersAlways: Bool { alwaysScope != nil && sessionClass != nil }

  /// The senders an always choice of `scope` covers, as the card words it.
  public static func senders(ofScope scope: String) -> String {
    scope == "mine"
      ? String(localized: "any program running as you on this computer")
      : String(localized: "any sender")
  }

  /// One line of at most 40 characters, with nothing that is not printed.
  private static func scrubbed(_ name: String) -> String {
    let printed = name.unicodeScalars.filter {
      !CharacterSet.controlCharacters.contains($0) && !CharacterSet.illegalCharacters.contains($0)
        && $0.properties.generalCategory != .format
    }
    return String(String.UnicodeScalarView(printed)).trimmingCharacters(in: .whitespaces)
      .prefix(40).description
  }
}

/// The person's standing choice to deliver messages from other sessions without review, for
/// this conversation: `set_peer_delivery`'s and `decide_held_peer_message`'s
/// `always_deliver.session`.
public struct AlwaysDeliver: Sendable, Equatable {
  /// `mine` or `any`.
  public var scope: String
  /// True while this session bypasses permissions, which pauses the choice.
  public var paused: Bool

  public init(scope: String, paused: Bool) {
    self.scope = scope
    self.paused = paused
  }

  /// The reply's `always_deliver.session`: nil for none, or for a reply with nothing to say.
  public static func session(inReply response: JSONValue?) -> AlwaysDeliver? {
    guard let session = response?["always_deliver"]?["session"],
      let scope = session["scope"]?.stringValue
    else { return nil }
    return AlwaysDeliver(scope: scope, paused: session["paused"]?.boolValue == true)
  }
}

/// What the person did with a held message, sent as `decide_held_peer_message`.
public enum PeerMessageDecision: Sendable, Equatable, Codable {
  case deliver
  case drop
  /// Deliver it, and every later message of `scope` for the rest of this conversation.
  case alwaysInSession(scope: String, madeIn: String)
}

/// A change to `set_peer_delivery`.
public enum PeerDeliveryChange: Sendable, Equatable, Codable {
  /// Whether the host lets a person answer held messages.
  case watching(Bool)
  /// Watching, in a process started again for a conversation whose always-deliver choice
  /// stood: the choice goes on, as the extension carries it over. The CLI applies it only
  /// to the conversation `sessionID` names.
  case watchingKeeping(RestoredAlways)
  /// Ends this conversation's always-deliver choice.
  case endAlways
  /// Changes nothing: reads back the always-deliver choice.
  case read
}

/// An always-deliver choice as `set_peer_delivery`'s `session` takes it back.
public struct RestoredAlways: Sendable, Equatable, Codable {
  public var scope: String
  public var madeIn: String
  public var sessionID: String

  public init(scope: String, madeIn: String, sessionID: String) {
    self.scope = scope
    self.madeIn = madeIn
    self.sessionID = sessionID
  }

  /// The reply's `always_deliver.session`, whole: nil for none, or one missing a part.
  public init?(reply response: JSONValue?) {
    guard let session = response?["always_deliver"]?["session"],
      let scope = session["scope"]?.stringValue, let madeIn = session["made_in"]?.stringValue,
      let sessionID = session["session_id"]?.stringValue
    else { return nil }
    self.init(scope: scope, madeIn: madeIn, sessionID: sessionID)
  }
}

/// What became of a `decide_held_peer_message`.
public struct PeerMessageAnswer: Sendable, Equatable {
  public var holdID: String
  /// `delivered`, `waiting`, `dropped`, `denied`, `refused`, `not-decidable`, `gone`; nil
  /// when the CLI refused the request itself.
  public var outcome: String?
  public var error: String?

  public init(holdID: String, outcome: String?, error: String? = nil) {
    self.holdID = holdID
    self.outcome = outcome
    self.error = error
  }

  /// The answer took: the message is delivered, waits for room, or was dropped.
  public var took: Bool {
    ["delivered", "waiting", "dropped", "denied"].contains(outcome ?? "")
  }
}

extension PeerMessageHold {
  /// The notice a frame leaves in the transcript, as the extension words it
  /// (`webview/index.js`, its held-message notices). `shown` holds the messages announced
  /// held, so that a release is said only of one that was; `hasCard` whether this frame is
  /// answered in a card.
  func notice(shown: inout Set<String>, hasCard: Bool) -> String? {
    let sender = sender
    switch state {
    case .held:
      if cause == "mode-unknown" { return nil }
      let again = messageUUID.map { shown.contains($0) } ?? false
      if let messageUUID { shown.insert(messageUUID) }
      let opening =
        again
        ? String(localized: "Still holding the message from \(sender)")
        : String(localized: "Held a message from \(sender)")
      if hasCard { return String(localized: "\(opening) for your review.") }
      if cause == nil, holdID != nil {
        return String(
          localized:
            "\(opening). It will be delivered when Claude has worked through the messages ahead of it."
        )
      }
      return "\(opening). \(Self.heldBecause(cause))"
    case .released:
      guard messageUUID.map({ shown.remove($0) != nil }) ?? true else { return nil }
      return String(localized: "Released the held message from \(sender) to Claude.")
    case .dropped:
      if let messageUUID { shown.remove(messageUUID) }
      return switch outcome {
      case "expired":
        String(
          localized:
            "Dropped the held message from \(sender) without delivering it: it waited too long, or too many messages were held. Ask the sender to send it again."
        )
      case "refused":
        String(
          localized:
            "Dropped the held message from \(sender) without delivering it: this session no longer accepts messages from other sessions."
        )
      case "denied":
        String(
          localized: "Dropped the held message from \(sender) without delivering it: you denied it."
        )
      case "discarded":
        String(
          localized:
            "Dropped the held message from \(sender) without delivering it: the session ended.")
      case "dropped":
        String(
          localized:
            "Dropped the held message from \(sender) without delivering it: the limits on messages from other sessions stopped it."
        )
      default:
        String(localized: "Dropped the held message from \(sender) without delivering it.")
      }
    }
  }

  private static func heldBecause(_ cause: String?) -> String {
    let settings = String(
      localized:
        "To deliver messages without review, set \"crossSessionInbound\" to \"accept\" in ~/.claude/settings.json. Claude may then act on messages before you have read them."
    )
    return switch cause {
    case "mode-mismatch":
      String(
        localized:
          "This session or the sender bypasses permission prompts and the other does not, so Claude hasn't seen it. \(settings)"
      )
    case "no-mode-asserted":
      String(
        localized:
          "This session bypasses permission prompts and the sender did not state its permission mode, so Claude hasn't seen it. \(settings)"
      )
    case "explicit-setting":
      String(
        localized:
          "Your \"crossSessionInbound\" setting is \"hold\", so Claude hasn't seen it. \(settings)")
    case "repo-setting":
      String(
        localized:
          "This project sets \"crossSessionInbound\" to \"hold\" in .claude/settings.json or .claude/settings.local.json, so Claude hasn't seen it. A project can be stricter than your own setting."
      )
    case "managed-setting":
      String(
        localized:
          "Your organization set \"crossSessionInbound\" to \"hold\", so Claude hasn't seen it. Ask your admin to change that setting."
      )
    case "invalid-setting":
      String(
        localized:
          "A settings file has an unrecognized \"crossSessionInbound\" value, so Claude hasn't seen it. Set it to \"accept\", \"hold\", or \"refuse\"."
      )
    default:
      String(
        localized:
          "Claude hasn't seen it. The \"crossSessionInbound\" setting controls which messages are held."
      )
    }
  }
}

import Foundation

/// What a notification's buttons send, and which delivered notifications the Inbox has left
/// behind (spec §7). Read from the `userInfo` the extension kept (`PushContent.Key`); a
/// placeholder keeps none, so it sends nothing and is never removed.
public enum PushAnswer {
  /// The request an action sends: Allow and Deny answer the permission prompt as it stands
  /// (no rule kept, no message, the turn running on); Reply answers a one-question request
  /// with its text, or a teammate's question, or sends the text to the session for an ask or a
  /// turn's end. Nil for anything else, an empty reply among them.
  public static func request(
    action: String, userInfo: [AnyHashable: Any], text: String? = nil
  ) -> RequestBody? {
    guard let sessionID = userInfo[PushContent.Key.session] as? String,
      let action = PushAlert.Action(rawValue: action)
    else { return nil }
    let requestID = userInfo[PushContent.Key.request] as? String
    switch action {
    case .allow, .deny:
      guard let requestID else { return nil }
      return .answerPermission(
        sessionID: sessionID, requestID: requestID, verdict: action == .allow ? .allow : .deny,
        always: [], message: nil, interrupt: false)
    case .reply:
      guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
      else { return nil }
      if let requestID, let question = userInfo[PushContent.Key.question] as? String {
        return .answerQuestion(
          sessionID: sessionID, requestID: requestID, answers: [question: text])
      }
      if let noteID = userInfo[PushContent.Key.note] as? String {
        return .answerNote(sessionID: sessionID, noteID: noteID, text: text)
      }
      return .send(
        sessionID: sessionID, text: text, askID: userInfo[PushContent.Key.ask] as? String)
    }
  }

  /// The delivered notifications, by identifier, whose item has left the Inbox: a request
  /// no longer listed for its session, or an ask or offer its session no longer makes. A
  /// turn's end is news rather than a request, and stays until the person clears it.
  public static func gone(
    delivered: [(id: String, userInfo: [AnyHashable: Any])], attention: [WireAttention]
  ) -> [String] {
    delivered.compactMap { notification in
      let info = notification.userInfo
      guard let sessionID = info[PushContent.Key.session] as? String,
        let kind = (info[PushContent.Key.kind] as? String).flatMap(PushAlert.Kind.init)
      else { return nil }
      let items = attention.filter { $0.session.id == sessionID }
      let waits: Bool
      if let requestID = info[PushContent.Key.request] as? String {
        waits = items.contains { $0.requestID == requestID }
      } else if let noteID = info[PushContent.Key.note] as? String {
        waits = items.contains { $0.noteID == noteID }
      } else if let listed = kind.attentionKind {
        // A background session's request carries no id: matched by its kind. So is an ask
        // that names none, from an older Mac.
        let askID = info[PushContent.Key.ask] as? String
        waits = items.contains {
          $0.kind == listed && (askID == nil || $0.askID == nil || $0.askID == askID)
        }
      } else {
        waits = true
      }
      return waits ? nil : notification.id
    }
  }
}

extension PushAlert.Kind {
  /// The Inbox's name for this kind of item; nil for a turn's end, never listed there.
  var attentionKind: WireAttentionKind? {
    switch self {
    case .permission: .permission
    case .question: .question
    case .plan: .plan
    case .form: .elicitation
    case .ask: .askedInText
    case .offer: .offeredInText
    case .turnEnd, .unknown: nil
    }
  }
}

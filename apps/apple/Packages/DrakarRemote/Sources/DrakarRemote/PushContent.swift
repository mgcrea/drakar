import Foundation

/// What a notification shows once the phone's extension opens its alert (spec §7), and what
/// it keeps for an action to answer with. Nil, in `make`, keeps the placeholder APNs brought,
/// with Open only.
public struct PushContent: Equatable, Sendable {
  /// The keys an action reads back from the notification's `userInfo`.
  public enum Key {
    public static let sealed = "d"
    public static let session = "session"
    public static let request = "request"
    public static let question = "question"
    public static let note = "note"
    public static let ask = "ask"
    public static let kind = "kind"
  }

  public var title: String
  public var body: String
  public var category: PushAlert.Category
  /// The session: its notifications group together.
  public var thread: String
  public var badge: Int
  public var userInfo: [String: String]

  public init(_ alert: PushAlert) {
    title = alert.title.isEmpty ? alert.project : "\(alert.project) · \(alert.title)"
    body = alert.body
    category = alert.category
    thread = alert.sessionID
    badge = alert.inboxCount
    var info = [Key.session: alert.sessionID, Key.kind: alert.kind.rawValue]
    info[Key.request] = alert.requestID
    info[Key.question] = alert.question
    info[Key.note] = alert.noteID
    info[Key.ask] = alert.askID
    userInfo = info
  }

  /// The content for APNs' `payload`, opened with `pairing`; nil for anything this phone
  /// should not show as it is: no pairing, no sealed alert, one that does not open, one of
  /// another version, or one too old (a relay replaying it cannot put a stale Allow on the
  /// lock screen).
  public static func make(
    payload: [AnyHashable: Any], pairing: PhonePairing?, now: Date = Date()
  ) -> PushContent? {
    guard let pairing, let text = payload[Key.sealed] as? String,
      let sealed = Data(base64URL: text),
      let alert = try? pairing.open(sealed), alert.isCurrent(at: now)
    else { return nil }
    return PushContent(alert)
  }
}

import Foundation

/// A turn the API refused, which Claude Code writes as its own `<synthetic>` assistant turn
/// ("You've hit your weekly limit · resets Dec 5 at 6am (Europe/Paris)"): what refused it,
/// and for a usage limit, which window and when it lifts.
///
/// Both the transcript line and the stream line name the kind in a top-level `error`
/// (`rate_limit`, `authentication_failed`, `billing_error`, `server_error`,
/// `invalid_request`). The transcript line adds `apiErrorParams.rate_limit_info`, with
/// `resetsAt` in epoch seconds and `rateLimitType`; a stream line that leaves them out takes
/// them from the session's last rejected `rate_limit_event`, else from the CLI's own text.
public struct APIErrorNote: Sendable, Equatable {
  public enum Kind: String, Sendable, Equatable {
    case rateLimit = "rate_limit"
    case authentication = "authentication_failed"
    case billing = "billing_error"
    case server = "server_error"
    case invalidRequest = "invalid_request"
    case other
  }

  /// The plan window a usage limit refused against (`rateLimitType`).
  public enum Window: Sendable, Equatable {
    case fiveHour, sevenDay, sevenDayOpus, sevenDaySonnet, overage
    case other(String)

    init(_ raw: String) {
      self =
        switch raw {
        case "five_hour": .fiveHour
        case "seven_day": .sevenDay
        case "seven_day_opus": .sevenDayOpus
        case "seven_day_sonnet": .sevenDaySonnet
        case "overage": .overage
        default: .other(raw)
        }
    }

    /// The one family of models it holds back, as `AccountUsage.modelFamily` names it; nil
    /// for a window every model spends from.
    public var modelFamily: String? {
      switch self {
      case .sevenDayOpus: "opus"
      case .sevenDaySonnet: "sonnet"
      case .fiveHour, .sevenDay, .overage, .other: nil
      }
    }
  }

  public var kind: Kind
  /// What the CLI wrote, as it wrote it.
  public var text: String
  /// For a usage limit: when the window lifts. Nil for a limit that names no reset (a
  /// monthly spend limit, credits run out).
  public var resetsAt: Date?
  public var window: Window?

  public init(kind: Kind, text: String, resetsAt: Date? = nil, window: Window? = nil) {
    self.kind = kind
    self.text = text
    self.resetsAt = resetsAt
    self.window = window
  }

  /// A usage limit still holding at `now`: one with no reset holds until a reply comes.
  public func isLimit(at now: Date) -> Bool {
    guard kind == .rateLimit else { return false }
    guard let resetsAt else { return true }
    return resetsAt > now
  }

  /// The card's headline.
  public var title: String {
    switch kind {
    case .rateLimit:
      switch window {
      case .fiveHour: String(localized: "5-hour limit reached")
      case .sevenDay: String(localized: "Weekly limit reached")
      case .sevenDayOpus: String(localized: "Weekly Opus limit reached")
      case .sevenDaySonnet: String(localized: "Weekly Sonnet limit reached")
      case .overage, .other, nil: String(localized: "Usage limit reached")
      }
    case .authentication: String(localized: "Not signed in")
    case .billing: String(localized: "Billing problem")
    case .server: String(localized: "Anthropic's servers failed")
    case .invalidRequest: String(localized: "Request refused")
    case .other: String(localized: "API error")
    }
  }

  /// For a row's second line: `Weekly limit`, `5-hour limit`.
  public var shortTitle: String {
    switch window {
    case .fiveHour: String(localized: "5-hour limit")
    case .sevenDay: String(localized: "Weekly limit")
    case .sevenDayOpus: String(localized: "Weekly Opus limit")
    case .sevenDaySonnet: String(localized: "Weekly Sonnet limit")
    case .overage, .other, nil: String(localized: "Usage limit")
    }
  }

  /// Whether the login it ran under is what failed: Claude Code's own "sign in again".
  public var needsSignIn: Bool { kind == .authentication }

  /// A failure whose text is one of Claude Code's sign-in messages, typed as the
  /// `authentication_failed` the CLI's synthetic line would have carried: a turn's `result`
  /// says it with no `error` beside it. Nil for any other text.
  ///
  /// "Failed to authenticate: this login reached its time limit and cannot be renewed. Run
  /// `claude auth login` to sign in again…" (2.1.346, 2026-12-14); "Not logged in · Please
  /// run /login".
  public static func signIn(from text: String) -> APIErrorNote? {
    let lower = text.lowercased()
    let says = [
      "failed to authenticate", "not logged in", "please run /login", "claude auth login",
      "oauth token has expired",
    ]
    guard says.contains(where: lower.contains) else { return nil }
    return APIErrorNote(kind: .authentication, text: text)
  }

  // MARK: - Reading

  /// From a `<synthetic>` assistant line, stream or transcript; nil for any other line.
  init?(line json: JSONValue, text: String) {
    guard let error = json["error"]?.stringValue, !error.isEmpty,
      json["message"]?["model"]?.stringValue == TranscriptTail.syntheticModel
        || json["isApiErrorMessage"]?.boolValue == true
    else { return nil }
    self.init(kind: Kind(rawValue: error) ?? .other, text: text)
    let params = json["apiErrorParams"] ?? json["api_error_params"]
    if let info = params?["rate_limit_info"] { fill(from: info) }
  }

  /// Takes the window and the reset from a `rate_limit_info`, where this has none: its own
  /// `resetsAt`, else the refused window's in `unifiedWindows`.
  mutating func fill(from info: JSONValue) {
    let type = info["rateLimitType"]?.stringValue
    if window == nil, let type { window = Window(type) }
    guard resetsAt == nil else { return }
    let seconds =
      info["resetsAt"]?.numberValue
      ?? type.flatMap { info["unifiedWindows"]?[$0]?["resetsAt"]?.numberValue }
    if let seconds { resetsAt = Date(timeIntervalSince1970: seconds) }
  }

  /// The window and the reset from the CLI's own words, where nothing structured said them:
  /// `You've hit your weekly limit · resets Dec 5 at 6am (Europe/Paris)`. `now` is when it
  /// was written: a time alone is its next one, a day without a year its next one.
  mutating func fillFromText(at now: Date) {
    let lower = text.lowercased()
    if window == nil {
      if lower.contains("5-hour") || lower.contains("session limit") {
        window = .fiveHour
      } else if lower.contains("opus") && lower.contains("week") {
        window = .sevenDayOpus
      } else if lower.contains("sonnet") && lower.contains("week") {
        window = .sevenDaySonnet
      } else if lower.contains("weekly") {
        window = .sevenDay
      }
    }
    if resetsAt == nil { resetsAt = Self.reset(in: text, at: now) }
  }

  /// `resets 1:10pm (Europe/Paris)`, `resets Dec 5 at 6am (Europe/Paris)`.
  static func reset(in text: String, at now: Date) -> Date? {
    guard
      let match = text.firstMatch(
        of: #/resets\s+(?<when>[^()·]+?)\s*\((?<zone>[A-Za-z_]+(?:/[A-Za-z_+\-0-9]+)*)\)/#),
      let zone = TimeZone(identifier: String(match.zone))
    else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let when = match.when.replacingOccurrences(of: ",", with: "").lowercased()
    let parts = when.split(separator: " ").filter { $0 != "at" }
    guard let clock = parts.last.flatMap({ Self.clock(String($0)) }) else { return nil }
    var components = calendar.dateComponents([.year, .month, .day], from: now)
    components.hour = clock.hour
    components.minute = clock.minute
    if parts.count >= 3 {
      // `dec 5 6am`
      let months = [
        "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec",
      ]
      guard let month = months.firstIndex(of: String(parts[0].prefix(3))),
        let day = Int(parts[1])
      else { return nil }
      components.month = month + 1
      components.day = day
      guard var date = calendar.date(from: components) else { return nil }
      if date < now.addingTimeInterval(-3600),
        let next = calendar.date(byAdding: .year, value: 1, to: date)
      {
        date = next
      }
      return date
    }
    guard var date = calendar.date(from: components) else { return nil }
    if date < now.addingTimeInterval(-60),
      let next = calendar.date(byAdding: .day, value: 1, to: date)
    {
      date = next
    }
    return date
  }

  /// `1:10pm`, `6am`, `13:10`.
  private static func clock(_ text: String) -> (hour: Int, minute: Int)? {
    guard
      let match = text.wholeMatch(of: #/(?<hour>\d{1,2})(?::(?<minute>\d{2}))?(?<half>am|pm)?/#),
      var hour = Int(match.hour)
    else { return nil }
    let minute = match.minute.flatMap { Int($0) } ?? 0
    switch match.half {
    case "am": if hour == 12 { hour = 0 }
    case "pm": if hour != 12 { hour += 12 }
    default: break
    }
    guard (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
    return (hour, minute)
  }
}

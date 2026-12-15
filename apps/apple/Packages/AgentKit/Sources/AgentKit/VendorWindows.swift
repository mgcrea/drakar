import Foundation

extension QuotaWindow {
  public enum CodexPeriod: String, Sendable {
    case fiveHour = "five_hour"
    case sevenDay = "seven_day"

    public init?(minutes: Int) {
      switch minutes {
      case ...600: self = .fiveHour
      case ...20160: self = .sevenDay
      default: return nil
      }
    }
  }

  /// Codex reports epoch seconds in both app-server and rollout records.
  public static func codex(
    percent: Double, resetEpoch: Double?, key: String, reached: String?, minutes: Int
  ) -> Self? {
    guard percent.isFinite else { return nil }
    let rejected =
      reached == key || (reached != nil && reached == CodexPeriod(minutes: minutes)?.rawValue)
    return Self(
      percent: Int(min(100, max(0, percent)).rounded()),
      resetsAt: resetEpoch.map { Date(timeIntervalSince1970: $0) }, isRejected: rejected)
  }

  /// Untouched pools use epoch zero or a zero countdown as a sentinel.
  public static func antigravity(
    remaining: Double?, reset: String?, seconds: Double?, disabled: Bool
  ) -> Self? {
    guard !disabled, let remaining, remaining.isFinite else { return nil }
    let used = 1 - min(max(remaining, 0), 1)
    let date = reset.flatMap(timestamp)
    let untouched = (seconds ?? 1) <= 0 || (date?.timeIntervalSince1970 ?? 0) <= 1
    return Self(percent: Int((used * 100).rounded()), resetsAt: untouched ? nil : date)
  }
}

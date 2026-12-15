import Foundation

/// How much of one plan window (5 hours, 7 days) an account has used.
public struct QuotaWindow: Sendable, Hashable {
  /// 0–100.
  public var percent: Int
  public var resetsAt: Date?
  /// The CLI refused a request against this window: the limit is reached, whatever the
  /// percentage says.
  private var refused: Bool
  public private(set) var rejectedAt: Date?
  public var isRejected: Bool {
    get { refused }
    set {
      refused = newValue
      if !newValue { rejectedAt = nil }
    }
  }

  public enum Level: Sendable, Hashable {
    /// Below 70 %.
    case normal
    /// From 70 %.
    case high
    /// From 90 %, or rejected.
    case critical
  }

  public init(percent: Int, resetsAt: Date?, isRejected: Bool = false) {
    self.percent = min(max(percent, 0), 100)
    self.resetsAt = resetsAt
    self.refused = isRejected
  }

  public init(utilization: Int, resetsAt: Date?, rejectedAt: Date? = nil) {
    self.init(percent: utilization, resetsAt: resetsAt, isRejected: rejectedAt != nil)
    self.rejectedAt = rejectedAt
  }

  public var utilization: Int { percent }

  public func hasRolled(asOf now: Date) -> Bool {
    resetsAt.map { $0 <= now } ?? false
  }

  public static func timestamp(_ text: String) -> Date? {
    (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
      ?? (try? Date.ISO8601FormatStyle().parse(text))
  }

  /// Claude's cache stores percentages, unlike its live fractional utilization.
  public static func claudeCache(percent: Double?, reset: String?) -> Self? {
    guard let percent, percent.isFinite else { return nil }
    return Self(
      percent: Int(min(100, max(0, percent)).rounded()), resetsAt: reset.flatMap(timestamp))
  }

  public var level: Level {
    if isRejected || percent >= 90 { return .critical }
    return percent >= 70 ? .high : .normal
  }

  /// As it stands at `now`: a window past its reset has been emptied, whatever was read
  /// before.
  public func current(at now: Date) -> QuotaWindow {
    guard hasRolled(asOf: now) else { return self }
    return QuotaWindow(percent: 0, resetsAt: nil)
  }
}

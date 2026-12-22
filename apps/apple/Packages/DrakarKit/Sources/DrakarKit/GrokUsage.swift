import AgentKit
import Foundation

/// A Grok Build account's plan allowance and tier, from `grok agent stdio`'s
/// `_x.ai/account/usage` or `_x.ai/billing` extension response. `GrokBilling` reads the response and has the sample.
public struct GrokUsage: Sendable, Equatable {
  public enum Period: String, Sendable, Equatable {
    case weekly
    case monthly

    public var shortLabel: String {
      switch self {
      case .weekly: "7d"
      case .monthly: "mo"
      }
    }
  }

  public var window: UsageWindow
  /// `"weekly"`, `"monthly"`, or another raw lowercase suffix if xAI adds a new period type.
  public var periodName: String?
  /// `"X Premium"`, `"SuperGrok"`, … from `plan` or `subscription_tier` when non-empty.
  public var plan: String?
  public var readAt: Date

  public init(window: UsageWindow, periodName: String?, plan: String?, readAt: Date) {
    self.window = window
    self.periodName = periodName
    self.plan = plan
    self.readAt = readAt
  }

  public var period: Period? {
    periodName.flatMap(Period.init(rawValue:))
  }

  public var shortLabel: String? {
    period?.shortLabel
  }

  public init?(billingData data: Data, at now: Date = .now) {
    guard let billing = GrokBilling(data: data) else { return nil }
    self.init(billing: billing, at: now)
  }

  public init?(billingResult json: JSONValue, at now: Date = .now) {
    guard let data = try? JSONEncoder().encode(json) else { return nil }
    self.init(billingData: data, at: now)
  }

  private init(billing: GrokBilling, at now: Date) {
    self.init(
      window: billing.window,
      periodName: billing.periodName,
      plan: billing.tier,
      readAt: now)
  }

  /// Read more than ten minutes before `now`.
  public func isStale(at now: Date) -> Bool {
    now.timeIntervalSince(readAt) > 600
  }

  /// The newer reading wins; if the winner lacks `plan` or `periodName`, the older one's is
  /// kept.
  public func merged(_ other: GrokUsage?) -> GrokUsage {
    guard let other else { return self }
    if other.readAt > readAt {
      return GrokUsage(
        window: other.window, periodName: other.periodName ?? periodName,
        plan: other.plan ?? plan, readAt: other.readAt)
    }
    return GrokUsage(
      window: window, periodName: periodName ?? other.periodName, plan: plan ?? other.plan,
      readAt: readAt)
  }
}

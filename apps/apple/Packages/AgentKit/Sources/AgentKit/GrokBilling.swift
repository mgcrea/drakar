import Foundation

/// A Grok Build account's plan allowance and tier, as `grok agent stdio` answers the
/// `_x.ai/billing` request.
///
/// Measured on grok 1.0.34 (2026-09-17): `{"config": {"creditUsagePercent": 13.0,
/// "currentPeriod": {"type": "USAGE_PERIOD_TYPE_WEEKLY", "start": "…", "end": "…"},
/// "billingPeriodEnd": "…"}, "subscription_tier": "X Premium"}`. The money fields beside them
/// (`onDemandCap`, `onDemandUsed`, `prepaidBalance`) are not read.
public struct GrokBilling: Sendable, Hashable {
  public let window: QuotaWindow
  /// `weekly`, `monthly`, or whatever else follows `USAGE_PERIOD_TYPE_`, lowercased.
  public let periodName: String?
  /// `X Premium`, `SuperGrok`: `subscription_tier`, trimmed, nil when blank.
  public let tier: String?

  /// Reads the `result` object of the JSON-RPC answer, from its JSON.
  public init?(data: Data) {
    guard let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return nil
    }
    self.init(result: result)
  }

  /// Reads the `result` object of the JSON-RPC answer, as `JSONSerialization` gives it.
  public init?(result: [String: Any]) {
    guard let config = result["config"] as? [String: Any] else { return nil }
    // `grok` omits unset fields, and the backend reports a fresh period's 0 % as no
    // `creditUsagePercent` at all. A config that still names its period is a reading of 0 %.
    let current = config["currentPeriod"] as? [String: Any]
    let end = current?["end"] as? String ?? config["billingPeriodEnd"] as? String
    let percent: Double
    if let raw = config["creditUsagePercent"] {
      guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
        number.doubleValue.isFinite
      else { return nil }
      percent = number.doubleValue
    } else {
      guard Self.text(current?["type"] as? String) != nil || Self.text(end) != nil else {
        return nil
      }
      percent = 0
    }
    window = QuotaWindow(
      percent: Int(min(max(percent, 0), 100).rounded()),
      resetsAt: end.flatMap(QuotaWindow.timestamp))
    periodName = Self.text(
      (current?["type"] as? String)?
        .replacingOccurrences(of: "USAGE_PERIOD_TYPE_", with: "").lowercased())
    tier = Self.text(result["subscription_tier"] as? String)
  }

  private static func text(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else { return nil }
    return trimmed
  }
}

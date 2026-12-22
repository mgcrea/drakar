import Foundation

/// A Grok Build account's plan allowance and tier, as `grok agent stdio` answers
/// `_x.ai/account/usage` (grok 2) or `_x.ai/billing` (grok 1). Each version refuses the
/// other's method.
///
/// `_x.ai/account/usage`, measured on grok 2.0.21 and 2.0.25 (2026-12-22):
/// `{"kind": "planUsage", "plan": "Premium", "period": "weekly", "usedPercent": 6.67,
/// "resetsAtMs": 1798493789463, "onDemand": {…}, "partialFailure": null}`. The other kinds
/// (`managedByTeam`, `apiKey`, `modelEndpoint`, `noBillingData`) carry no allowance.
///
/// `_x.ai/billing`, measured on grok 1.0.34 (2026-09-17): `{"config": {"creditUsagePercent": 13.0,
/// "currentPeriod": {"type": "USAGE_PERIOD_TYPE_WEEKLY", "start": "…", "end": "…"},
/// "billingPeriodEnd": "…"}, "subscription_tier": "X Premium"}`. The money fields beside them
/// (`onDemandCap`, `onDemandUsed`, `prepaidBalance`) are not read.
public struct GrokBilling: Sendable, Hashable {
  public let window: QuotaWindow
  /// `weekly`, `monthly`, or whatever else follows `USAGE_PERIOD_TYPE_`, lowercased.
  public let periodName: String?
  /// `X Premium`, `SuperGrok`: `plan` or `subscription_tier`, trimmed, nil when blank.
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
    if result["kind"] != nil {
      guard let usage = Self.accountUsage(result) else { return nil }
      self = usage
      return
    }
    guard let config = result["config"] as? [String: Any] else { return nil }
    // `grok` omits unset fields, and the backend reports a fresh period's 0 % as no
    // `creditUsagePercent` at all. A config that still names its period is a reading of 0 %.
    let current = config["currentPeriod"] as? [String: Any]
    let end = current?["end"] as? String ?? config["billingPeriodEnd"] as? String
    let percent: Double
    if let raw = config["creditUsagePercent"] {
      guard let number = Self.number(raw) else { return nil }
      percent = number
    } else {
      guard Self.text(current?["type"] as? String) != nil || Self.text(end) != nil else {
        return nil
      }
      percent = 0
    }
    self.init(
      window: QuotaWindow(
        percent: Int(min(max(percent, 0), 100).rounded()),
        resetsAt: end.flatMap(QuotaWindow.timestamp)),
      periodName: Self.text(
        (current?["type"] as? String)?
          .replacingOccurrences(of: "USAGE_PERIOD_TYPE_", with: "").lowercased()),
      tier: Self.text(result["subscription_tier"] as? String))
  }

  private init(window: QuotaWindow, periodName: String?, tier: String?) {
    self.window = window
    self.periodName = periodName
    self.tier = tier
  }

  private static func accountUsage(_ result: [String: Any]) -> GrokBilling? {
    guard result["kind"] as? String == "planUsage" else { return nil }
    let period = text(result["period"] as? String)
    let resetsAt = number(result["resetsAtMs"]).map {
      Date(timeIntervalSince1970: $0 / 1000)
    }
    let percent: Double
    if let used = number(result["usedPercent"]) {
      percent = used
    } else {
      // As with `_x.ai/billing`, a named period with no share is a fresh one, unless `grok` says
      // part of the reading failed.
      let isWhole = result["partialFailure"].map { $0 is NSNull } ?? true
      guard isWhole, period != nil || resetsAt != nil else { return nil }
      percent = 0
    }
    return GrokBilling(
      window: QuotaWindow(
        percent: Int(min(max(percent, 0), 100).rounded()), resetsAt: resetsAt),
      periodName: period?.lowercased(),
      tier: text(result["plan"] as? String))
  }

  private static func number(_ value: Any?) -> Double? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
      number.doubleValue.isFinite
    else { return nil }
    return number.doubleValue
  }

  private static func text(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else { return nil }
    return trimmed
  }
}

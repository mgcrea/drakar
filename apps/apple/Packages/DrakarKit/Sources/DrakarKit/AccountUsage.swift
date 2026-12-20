// Preserve access to members of the public UsageWindow and ClaudeAuthStatus aliases.
@_exported import AgentKit
import Foundation

public typealias UsageWindow = AgentKit.QuotaWindow

/// An account's plan windows, from whichever source read them last.
public struct AccountUsage: Sendable, Equatable {
  public enum Source: Sendable, Equatable {
    /// A `rate_limit_event` or `account/rateLimits/updated` from a running session.
    case live
    /// `cachedUsageUtilization` in the account's `.claude.json`.
    case cache
    /// A `token_count` event inside a Codex rollout log. Ages by window rollover rather than
    /// by clock staleness: nothing refreshes it between turns.
    case sessionLog
    /// A direct CLI probe (such as Antigravity's `statusLine` payload).
    case probe
  }

  public var fiveHour: UsageWindow?
  public var sevenDay: UsageWindow?
  /// The weekly limits some models have to themselves (Fable's), by `modelFamily`. They count
  /// on top of `sevenDay`: a Fable request spends from both.
  public var models: [String: UsageWindow]
  public var readAt: Date
  public var source: Source

  public init(
    fiveHour: UsageWindow?, sevenDay: UsageWindow?, models: [String: UsageWindow] = [:],
    readAt: Date, source: Source
  ) {
    self.fiveHour = fiveHour
    self.sevenDay = sevenDay
    self.models = models
    self.readAt = readAt
    self.source = source
  }

  /// The weekly limit of its own that `model` spends from, if it has one.
  public func modelWindow(for model: String?) -> UsageWindow? {
    model.flatMap(Self.modelFamily).flatMap { models[$0] }
  }

  /// A model's family as Claude's per-model limits name it: `fable` for `claude-fable-5-2`,
  /// `fable[1m]`, `fable` or `Fable`. Nil for an empty name.
  public static func modelFamily(_ model: String) -> String? {
    var name = model.lowercased().trimmingCharacters(in: .whitespaces)
    if let bracket = name.firstIndex(of: "[") { name = String(name[..<bracket]) }
    if name.hasPrefix("claude-") { name.removeFirst("claude-".count) }
    let family = name.split(whereSeparator: { $0 == "-" || $0 == " " }).first.map(String.init)
    return family?.isEmpty == false ? family : nil
  }

  /// `cachedUsageUtilization`: `fetchedAtMs`, and `utilization.five_hour` / `seven_day` with a
  /// whole `utilization` and an ISO-8601 `resets_at`. A model's own weekly limit is a
  /// `weekly_scoped` row of `utilization.limits`, named by its `scope_key` (Claude Code
  /// 2.1.353).
  public init?(cache json: JSONValue) {
    guard let milliseconds = json["fetchedAtMs"]?.numberValue, let windows = json["utilization"]
    else { return nil }
    let fiveHour = Self.cacheWindow(windows["five_hour"])
    let sevenDay = Self.cacheWindow(windows["seven_day"])
    guard fiveHour != nil || sevenDay != nil else { return nil }
    var models: [String: UsageWindow] = [:]
    for row in windows["limits"]?.arrayValue ?? [] where row["kind"]?.stringValue == "weekly_scoped"
    {
      guard
        let name = row["scope_key"]?.stringValue
          ?? row["scope"]?["model"]?["display_name"]?.stringValue,
        let family = Self.modelFamily(name),
        let window = UsageWindow.claudeCache(
          percent: row["percent_precise"]?.numberValue ?? row["percent"]?.numberValue,
          reset: row["resets_at"]?.stringValue)
      else { continue }
      models[family] = window
    }
    self.init(
      fiveHour: fiveHour, sevenDay: sevenDay, models: models,
      readAt: Date(timeIntervalSince1970: milliseconds / 1000), source: .cache)
  }

  /// `rate_limit_info`: `unifiedWindows.five_hour` / `seven_day` with a fractional
  /// `utilization` and `resetsAt` in epoch seconds. `status: rejected` names the refused
  /// window in `rateLimitType`. `usageScopes.claimed` is the model's own limit the request
  /// counted toward, if any: it is `model`'s, the model the session runs. The others are
  /// keyed by an opaque scope id, and are left to the cache.
  public init?(live info: JSONValue, model: String? = nil, at now: Date = .now) {
    guard let windows = info["unifiedWindows"] else { return nil }
    let rejected =
      info["status"]?.stringValue == "rejected" ? info["rateLimitType"]?.stringValue : nil
    let fiveHour = Self.liveWindow(windows["five_hour"], rejected: rejected == "five_hour")
    let sevenDay = Self.liveWindow(windows["seven_day"], rejected: rejected == "seven_day")
    guard fiveHour != nil || sevenDay != nil else { return nil }
    var models: [String: UsageWindow] = [:]
    if let family = model.flatMap(Self.modelFamily),
      let claimed = info["usageScopes"]?["claimed"],
      let value = claimed["utilization"]?.numberValue
    {
      models[family] = UsageWindow(
        percent: Int((value * 100).rounded()),
        resetsAt: claimed["resets_at"]?.numberValue.map { Date(timeIntervalSince1970: $0) },
        isRejected: claimed["at_limit"]?.boolValue == true)
    }
    self.init(
      fiveHour: fiveHour, sevenDay: sevenDay, models: models, readAt: now, source: .live)
  }

  /// The newer of the two: a stale cache never replaces a fresher live reading. A model's
  /// limit the newer one does not mention is kept from the older: a live event names only
  /// the one its request counted toward.
  public func merged(_ other: AccountUsage?) -> AccountUsage {
    guard let other else { return self }
    var newer = other.readAt > readAt ? other : self
    newer.models.merge(other.readAt > readAt ? models : other.models) { kept, _ in kept }
    return newer
  }

  /// Read more than ten minutes before `now`. A Codex `sessionLog` figure stays true until
  /// its window rolls over (`UsageWindow.current(at:)`), so it is never dimmed for age.
  public func isStale(at now: Date) -> Bool {
    guard source != .sessionLog else { return false }
    return now.timeIntervalSince(readAt) > 600
  }

  private static func cacheWindow(_ json: JSONValue?) -> UsageWindow? {
    UsageWindow.claudeCache(
      percent: json?["utilization"]?.numberValue, reset: json?["resets_at"]?.stringValue)
  }

  private static func liveWindow(_ json: JSONValue?, rejected: Bool) -> UsageWindow? {
    guard let value = json?["utilization"]?.numberValue else { return nil }
    let resets = json?["resetsAt"]?.numberValue.map { Date(timeIntervalSince1970: $0) }
    return UsageWindow(
      percent: Int((value * 100).rounded()), resetsAt: resets, isRejected: rejected)
  }

  /// Parses an ISO-8601 timestamp with or without fractional seconds (one to nine digits,
  /// `Z` or numeric offset). `Date.ISO8601FormatStyle` is `Sendable` under Swift 6.
  public static func parseISO8601(_ text: String) -> Date? {
    UsageWindow.timestamp(text)
  }
}

/// How long until a window resets, narrow (`2h 14m`, `6d 14h`), for the popover's meters.
///
/// **Days, never weeks, and the fields floor.** A relative date style rounds to one unit and
/// steps up to weeks, so 4 hours 40 minutes reads "in 5h" and 6 days 14 hours reads "in 1w":
/// a window then sits on its own length for its first stretch. Two components keep the
/// remainder. The popover ticks once a minute, so the last minute reads `1m` rather than a
/// seconds count that would freeze between ticks.
public enum UsageCountdown {
  public static func text(from now: Date, to resetsAt: Date, locale: Locale = .autoupdatingCurrent)
    -> String
  {
    let remaining = resetsAt.timeIntervalSince(now)
    let fields: Set<Date.ComponentsFormatStyle.Field> =
      switch remaining {
      case 86400...: [.day, .hour]
      case 3600...: [.hour, .minute]
      default: [.minute]
      }
    // `now..<end` traps on a reversed range, and under a minute the floor would be empty.
    let end = max(resetsAt, now.addingTimeInterval(60))
    var style = Date.ComponentsFormatStyle(style: .narrow, fields: fields)
    style.locale = locale
    return (now..<end).formatted(style)
  }
}

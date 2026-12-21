import Foundation

/// How big a session's context window is, and where that answer came from.
///
/// Nothing on disk states it. A process Drakar owns says it exactly (`get_context_usage`);
/// for the rest, the best model id available answers (`limit(forModelID:)`) and carries its
/// provenance for the tooltip.
public struct ContextWindow: Sendable, Equatable {
  public enum Source: Sendable, Equatable {
    /// `maxTokens` from the process's own `get_context_usage`. Exact.
    case reported
    /// The session's `system/init` model or its `attachment`/`model` entry. Exact.
    case sessionModel(String)
    /// The account's configured model: right until the session runs `/model`.
    case accountDefault(String)
    /// `message.model`, which never carries the variant.
    case assumed(String)
    case unknown
    /// The session already used more than the other sources allowed.
    case observed

    public var explanation: String {
      switch self {
      case .reported: String(localized: "Reported by the session.")
      case .sessionModel(let id): String(localized: "This session runs \(id).")
      case .accountDefault(let id):
        String(
          localized:
            "Assumed from this account's model, \(id). A session that changed model with /model may have another window."
        )
      case .assumed(let id):
        String(
          localized:
            "Assumed from \(id). Claude Code does not record the window size, so a session running now may report another."
        )
      case .unknown: String(localized: "No model recorded; the usual window size.")
      case .observed:
        String(
          localized:
            "This session has used more than its model's usual window, so its window is larger.")
      }
    }
  }

  public var limit: Int
  public var source: Source

  public init(limit: Int, source: Source) {
    self.limit = limit
    self.source = source
  }

  public static let standardLimit = 200_000
  public static let extendedLimit = 1_000_000

  /// The first version of each family whose window is 1M with no `[1m]`, as Claude Code
  /// 2.1.354 reports it (`get_context_usage`): Opus 4.6, Sonnet 4.6 and Haiku 4.5 say 200k.
  private static let extendedSince: [String: (major: Int, minor: Int)] = [
    "opus": (4, 7), "sonnet": (5, 0), "haiku": (5, 5), "fable": (5, 0),
  ]
  /// What `/model` and `settings.json` name without a version: each family's latest, or a
  /// choice between them. All report 1M.
  private static let extendedAliases: Set<String> = [
    "opus", "sonnet", "haiku", "fable", "best", "default", "opusplan",
  ]

  /// `[1m]` always says 1M. Otherwise the family and version do, from `extendedSince`, so that
  /// a version to come is taken as wide as the last. Anything else, a gateway's own id for a
  /// model among them, is the usual 200k: `observed` widens one that turns out larger.
  public static func limit(forModelID id: String) -> Int {
    if id.contains("[1m]") || extendedAliases.contains(id) { return extendedLimit }
    // `claude-opus-5-6`, `claude-haiku-4-5-20251001`; before Claude 4, `claude-3-opus-…`.
    let parts = id.split(separator: "-")
    guard parts.count >= 3, parts[0] == "claude", let since = extendedSince[String(parts[1])],
      let major = Int(parts[2])
    else { return standardLimit }
    // A date is no minor version: `claude-opus-4-20250514` is 4.0.
    let minor = parts.count > 3 && parts[3].count < 8 ? Int(parts[3]) ?? 0 : 0
    return (major, minor) >= (since.major, since.minor) ? extendedLimit : standardLimit
  }

  public static func resolve(
    sessionModelID: String?, accountModelID: String?, messageModelID: String?, observedTotal: Int
  ) -> ContextWindow {
    let window: ContextWindow =
      if let id = sessionModelID {
        ContextWindow(limit: limit(forModelID: id), source: .sessionModel(id))
      } else if let id = accountModelID {
        ContextWindow(limit: limit(forModelID: id), source: .accountDefault(id))
      } else if let id = messageModelID {
        ContextWindow(limit: limit(forModelID: id), source: .assumed(id))
      } else {
        ContextWindow(limit: standardLimit, source: .unknown)
      }
    guard observedTotal > window.limit else { return window }
    return ContextWindow(limit: max(extendedLimit, observedTotal), source: .observed)
  }

  /// The `model` in an account's `settings.json` (`opus[1m]`), or nil.
  public static func accountModelID(_ account: ClaudeAccount) -> String? {
    let file = account.directory.appending(path: "settings.json")
    guard let data = try? Data(contentsOf: file), let json = try? JSONValue.parse(data),
      let model = json["model"]?.stringValue, !model.isEmpty
    else { return nil }
    return model
  }
}

/// What the sidebar's gauge draws: how much of the window a session's context fills.
public struct ContextGauge: Sendable, Equatable {
  public enum Level: Sendable, Equatable {
    case normal
    /// From the share the person chose in Settings › Appearance, 50 % unless they changed it.
    case high
    /// From 90 %.
    case critical
  }

  /// The shares Settings › Appearance offers to highlight from, in percent, and the default.
  public static let highlightChoices = [50, 60, 70, 75, 80]
  public static let defaultHighlight = 50

  public var used: Int
  public var window: ContextWindow

  public init(used: Int, window: ContextWindow) {
    self.used = used
    self.window = window
  }

  public var fraction: Double { min(Double(used) / Double(max(window.limit, 1)), 1) }

  /// Amber from `highlightFrom` percent, red from 90 % whatever that is.
  public func level(highlightingFrom highlightFrom: Int = defaultHighlight) -> Level {
    fraction >= 0.9 ? .critical : fraction >= Double(highlightFrom) / 100 ? .high : .normal
  }

  /// A gauge from whatever is known, best source first: a reported limit, the session's own
  /// model (`system/init`, then its attachment), the account's, the message's.
  public static func make(
    usage: TokenUsage?, reportedLimit: Int?, initModelID: String?, attachmentModelID: String?,
    accountModelID: String?, messageModelID: String?
  ) -> ContextGauge? {
    guard let usage else { return nil }
    let window =
      reportedLimit.map { ContextWindow(limit: $0, source: .reported) }
      ?? ContextWindow.resolve(
        sessionModelID: initModelID ?? attachmentModelID, accountModelID: accountModelID,
        messageModelID: messageModelID, observedTotal: usage.total)
    return ContextGauge(used: usage.total, window: window)
  }
}

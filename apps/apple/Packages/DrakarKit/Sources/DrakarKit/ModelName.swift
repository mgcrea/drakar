import Foundation

/// A Claude model id as a person reads it: `claude-opus-5[1m]` is "Opus 5 · 1M".
public enum ModelName {
  private static let extendedSuffix = "[1m]"

  /// The family and version of a `claude-` id, with " · 1M" for the extended context
  /// window; any other id as it is. A trailing release date is dropped, and the old order
  /// (`claude-3-5-sonnet-…`) reads like the new.
  /// What a subagent runs on, as its card says it: the model its result names, else the one
  /// its call asked for (`sonnet`, until a foreground run reports), with the effort the call
  /// set. Nil when the call left both to the session and no result says yet.
  public static func subagent(resolved: String?, requested: String?, effort: String?) -> String? {
    let model: String? =
      if let resolved, !resolved.isEmpty {
        display(resolved)
      } else if let requested, !requested.isEmpty, requested != "inherit" {
        requested.hasPrefix("claude-")
          ? display(requested) : requested.prefix(1).uppercased() + requested.dropFirst()
      } else {
        nil
      }
    let effort = effort.flatMap { $0.isEmpty ? nil : $0 }
    switch (model, effort) {
    case (let model?, let effort?): return "\(model) · \(effort)"
    case (let model?, nil): return model
    case (nil, let effort?): return String(localized: "\(effort) effort")
    case (nil, nil): return nil
    }
  }

  public static func display(_ id: String) -> String {
    let extended = id.hasSuffix(extendedSuffix)
    let base = extended ? String(id.dropLast(extendedSuffix.count)) : id
    guard base.hasPrefix("claude-") else { return id }
    var family: String?
    var version: [Substring] = []
    for part in base.dropFirst("claude-".count).split(separator: "-") {
      if part.allSatisfy(\.isNumber) {
        // A release date, `20250929`, is not part of the version.
        if part.count < 8 { version.append(part) }
      } else if family == nil {
        family = part.prefix(1).uppercased() + part.dropFirst()
      }
    }
    guard let family else { return id }
    let name = ([family] + (version.isEmpty ? [] : [version.joined(separator: ".")]))
      .joined(separator: " ")
    return extended ? "\(name) · 1M" : name
  }

  /// The session's model id: its process's report (`system/init`), else its newest message's
  /// (which never carries `[1m]`, so the session's own attachment lends it when it names the
  /// same model), else the attachment. A turn the CLI wrote itself names no model.
  public static func current(
    initModel: String?, messageModel: String?, attachmentModel: String?
  ) -> String? {
    if let initModel { return initModel }
    let message = messageModel == TranscriptTail.syntheticModel ? nil : messageModel
    guard let message else { return attachmentModel }
    if let attachmentModel, attachmentModel == message + extendedSuffix { return attachmentModel }
    return message
  }

  /// The model a `get_settings` reply says the process runs (`applied.model`), whatever
  /// `--model` or `set_model` asked of it. Never carries `[1m]`.
  public static func applied(fromSettings reply: JSONValue?) -> String? {
    reply?["applied"]?["model"]?.stringValue
  }
}

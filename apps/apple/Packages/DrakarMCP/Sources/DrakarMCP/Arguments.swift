import Foundation
import MCPKit

/// Reading what an agent passed. Every refusal is a `SessionError` whose sentence names what
/// was wrong, so the agent's next call can be right.
enum Arguments {

  /// Nil when absent, null or blank; refused when it is anything but a string.
  static func string(_ value: MCPKit.JSONValue?, name: String) throws -> String? {
    guard let value, !value.isNull else { return nil }
    guard let text = value.stringValue else { throw SessionError("\(name) must be a string.") }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  /// The same, as given: text to find in a file, where the spaces and line breaks around it
  /// are part of what is looked for. Nil when absent, null or empty.
  static func verbatim(_ value: MCPKit.JSONValue?, name: String) throws -> String? {
    guard let value, !value.isNull else { return nil }
    guard let text = value.stringValue else { throw SessionError("\(name) must be a string.") }
    return text.isEmpty ? nil : text
  }

  static func requiredString(_ value: MCPKit.JSONValue?, name: String) throws -> String {
    guard let text = try string(value, name: name) else { throw SessionError("Give \(name).") }
    return text
  }

  static func bool(_ value: MCPKit.JSONValue?, name: String) throws -> Bool? {
    guard let value, !value.isNull else { return nil }
    guard let flag = value.boolValue else { throw SessionError("\(name) must be true or false.") }
    return flag
  }

  /// Nil when absent or null; refused when it is not a whole number. A whole number passed
  /// as a string is taken.
  static func int(_ value: MCPKit.JSONValue?, name: String) throws -> Int? {
    guard let value, !value.isNull else { return nil }
    guard let number = value.intValue ?? value.stringValue.flatMap({ Int($0) }) else {
      throw SessionError("\(name) must be a whole number.")
    }
    return number
  }

  /// `fallback` when absent; otherwise held to `range`, a number outside it taken as the
  /// nearest end rather than refused. A whole number passed as a string is taken.
  static func clampedInt(
    _ value: MCPKit.JSONValue?, name: String, in range: ClosedRange<Int>, default fallback: Int
  ) throws -> Int {
    guard let number = try int(value, name: name) else { return fallback }
    return min(max(number, range.lowerBound), range.upperBound)
  }

  /// One of `E`'s raw values, or nil when absent; anything else is refused with the list.
  static func choice<E: RawRepresentable & CaseIterable>(
    _ value: MCPKit.JSONValue?, name: String, as _: E.Type
  ) throws -> E? where E.RawValue == String {
    guard let text = try string(value, name: name) else { return nil }
    // Case-insensitive both ways: a raw value may be camelCase (`acceptEdits`).
    guard let found = E.allCases.first(where: { $0.rawValue.lowercased() == text.lowercased() })
    else {
      let allowed = E.allCases.map(\.rawValue).joined(separator: ", ")
      throw SessionError("\(name) must be one of: \(allowed).")
    }
    return found
  }

  /// The session `value` names: a prefix resolved among the sessions `drakar_list_sessions`
  /// with `include_ended` would list, an exact id among those or any other the source knows
  /// (an ended session however long ago, as `drakar_send_message` resumes one).
  static func session(_ value: MCPKit.JSONValue?, in source: some SessionSource) async throws
    -> String
  {
    let given = try requiredString(value, name: "session")
    return try await resolve(given, among: knownIDs(in: source), in: source)
  }

  /// The sessions `value` names, a list of ids each resolved as `session` resolves one; nil
  /// when absent, null or empty, which means every session. One id alone is taken too.
  static func sessions(_ value: MCPKit.JSONValue?, in source: some SessionSource) async throws
    -> Set<String>?
  {
    guard let value, !value.isNull else { return nil }
    let given: [String]
    if let items = value.arrayValue {
      given = try items.compactMap { item in
        guard !item.isNull, item.stringValue != nil else {
          throw SessionError("sessions must be a list of session ids.")
        }
        return try string(item, name: "sessions")
      }
    } else if value.stringValue != nil {
      given = try string(value, name: "sessions").map { [$0] } ?? []
    } else {
      throw SessionError("sessions must be a list of session ids.")
    }
    guard !given.isEmpty else { return nil }
    let known = await knownIDs(in: source)
    var resolved: Set<String> = []
    for id in given { resolved.insert(try await resolve(id, among: known, in: source)) }
    return resolved
  }

  /// `given` as `SessionIDs.resolve` takes it among `known`, or as it is when it is not
  /// listed there but the source knows a session of that exact id.
  private static func resolve(_ given: String, among known: [String], in source: some SessionSource)
    async throws -> String
  {
    // Asked first: the session a worker was before stays listed among the ended ones.
    if let now = await source.successor(of: given) { return now }
    if !known.contains(given), await source.detail(of: given) != nil { return given }
    let id = try SessionIDs.resolve(given, among: known)
    return await source.successor(of: id) ?? id
  }

  private static func knownIDs(in source: some SessionSource) async -> [String] {
    await source.sessions(includeEnded: true, endedLimit: Tools.endedMaximum).map(\.id)
  }
}

/// Naming a session by the agent's own id, or a prefix of it (spec §2).
enum SessionIDs {
  /// The shortest prefix taken: a UUID's first group, as the siblings take id prefixes.
  static let minimumPrefix = 8

  /// Exact id, or a unique prefix of ≥ 8 characters among `known`.
  static func resolve(_ given: String, among known: [String]) throws -> String {
    if known.contains(given) { return given }
    guard given.count >= minimumPrefix else {
      throw SessionError(
        "\"\(given)\" is too short to name a session: give \(minimumPrefix) characters or more.")
    }
    let prefix = given.lowercased()
    var matches: [String] = []
    for id in known where id.lowercased().hasPrefix(prefix) && !matches.contains(id) {
      matches.append(id)
    }
    switch matches.count {
    case 0: throw unknown(given)
    case 1: return matches[0]
    default:
      throw SessionError(
        "\"\(given)\" names \(matches.count) sessions: \(matches.joined(separator: ", ")). "
          + "Give more of the id.")
    }
  }

  /// The refusal for an id no session has, which also serves a session gone between calls.
  static func unknown(_ given: String) -> SessionError {
    SessionError("No session \(given).", hint: "drakar_list_sessions lists them.")
  }
}

import Foundation

/// `/mcp reconnect <server>`, the CLI's own syntax. Its `mcp` command takes
/// `reconnect|enable|disable` in a terminal, but over stream-json it answers them "Reconnect,
/// enable, and disable aren't available in this session." (2.1.335), so Drakar runs
/// `reconnect` itself, as the `mcp_reconnect` control request the Connectors tab sends.
/// Bare `/mcp` is left to the CLI, which answers it with a count of its servers.
public enum MCPCommand {
  /// What the composer's menu completes in a draft that is the command being written.
  public enum Completion: Equatable, Sendable {
    /// `/mcp re`: the subcommand, typed so far.
    case subcommand(String)
    /// `/mcp reconnect gi`: the server's name, typed so far.
    case server(String)
  }

  /// The one subcommand Drakar runs; `enable` and `disable` (`mcp_toggle`) change the
  /// person's settings, and are left out.
  public static let reconnect = "reconnect"

  /// Nil once the draft holds anything past the server's name, or is not the command.
  public static func completion(in draft: String) -> Completion? {
    guard let rest = argument(of: draft) else { return nil }
    guard let space = rest.firstIndex(where: \.isWhitespace) else {
      return .subcommand(String(rest))
    }
    guard rest[..<space].lowercased() == reconnect else { return nil }
    let name = rest[space...].drop(while: \.isWhitespace)
    guard !name.contains(where: \.isWhitespace) else { return nil }
    return .server(String(name))
  }

  /// The server a sent `/mcp reconnect <name>` names; nil for any other text, a bare
  /// `/mcp reconnect` among them, which goes to the CLI as typed.
  public static func reconnectName(in text: String) -> String? {
    let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let rest = argument(of: typed) else { return nil }
    let words = rest.split(whereSeparator: \.isWhitespace)
    guard words.count == 2, words[0].lowercased() == reconnect else { return nil }
    return String(words[1])
  }

  /// The subcommands whose name starts with `query`.
  public static func subcommands(matching query: String) -> [String] {
    [reconnect].filter { $0.hasPrefix(query.lowercased()) }
  }

  /// The servers named by `query`: the one it names exactly, then those whose name starts
  /// with it, then those containing it. Within each, the ones wanting a reconnect first
  /// (failed, then needing sign-in, then still connecting), each in the list's own order.
  public static func servers(matching query: String, in servers: [MCPServerEntry])
    -> [MCPServerEntry]
  {
    let needle = query.lowercased()
    let ordered = servers.enumerated().sorted { a, b in
      (rank(a.element.status), a.offset) < (rank(b.element.status), b.offset)
    }.map(\.element)
    guard !needle.isEmpty else { return ordered }
    let exact = ordered.filter { $0.name.lowercased() == needle }
    let starts = ordered.filter {
      $0.name.lowercased() != needle && $0.name.lowercased().hasPrefix(needle)
    }
    let contains = ordered.filter {
      !$0.name.lowercased().hasPrefix(needle) && $0.name.lowercased().contains(needle)
    }
    return exact + starts + contains
  }

  private static func rank(_ status: MCPServerStatus) -> Int {
    switch status {
    case .failed: 0
    case .needsAuth: 1
    case .pending: 2
    case .other: 3
    case .connected: 4
    }
  }

  /// What follows `/mcp ` at the start of `draft`; nil without the space.
  private static func argument(of draft: String) -> Substring? {
    let command = "/mcp"
    guard draft.lowercased().hasPrefix(command) else { return nil }
    let rest = draft.dropFirst(command.count)
    guard rest.first?.isWhitespace == true else { return nil }
    return rest.drop(while: \.isWhitespace)
  }
}

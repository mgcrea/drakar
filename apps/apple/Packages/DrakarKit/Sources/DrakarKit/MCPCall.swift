import Foundation

/// An MCP call as Antigravity, Grok Build and Codex send it, read through to the tool it runs.
///
/// Claude Code names a call `mcp__server__tool` and its input is the tool's arguments. The
/// others send something else: Antigravity a `call_mcp_tool` with `{ServerName, ToolName,
/// Arguments}`, Grok Build a `use_tool` with `{tool_name: "server__tool", tool_input}`, Codex
/// an `mcpToolCall` item with its server and tool beside the arguments. Through a gateway the
/// tool is often its call wrapper (Bastion's `bastion_call_tool` and `bastion_call_write_tool`,
/// whose own arguments are `{name, arguments}`), which would name every card alike. Their cards
/// are named by the tool run, with the server and what it acts on under it.
enum MCPCall {
  /// The wrappers whose `name` argument is the tool they run.
  private static let callWrappers: Set<String> = ["bastion_call_tool", "bastion_call_write_tool"]

  /// The server, tool and arguments of an Antigravity or Grok Build call's input, as sent.
  static func parts(_ input: JSONValue) -> (server: String, tool: String, arguments: JSONValue?)? {
    if let server = input["ServerName"]?.stringValue, let tool = input["ToolName"]?.stringValue,
      !server.isEmpty, !tool.isEmpty
    {
      return (server, tool, input["Arguments"])
    }
    if let name = input["tool_name"]?.stringValue, let split = name.range(of: "__"),
      split.lowerBound != name.startIndex, split.upperBound != name.endIndex
    {
      return (
        String(name[..<split.lowerBound]), String(name[split.upperBound...]), input["tool_input"]
      )
    }
    return nil
  }

  /// `tool` and `arguments` read through a call wrapper to the tool it runs and what it gets.
  static func unwrap(tool: String, arguments: JSONValue?) -> (tool: String, arguments: JSONValue?) {
    guard callWrappers.contains(tool), let inner = arguments?["name"]?.stringValue, !inner.isEmpty
    else { return (tool, arguments) }
    return (inner, arguments?["arguments"])
  }

  /// "server · first string argument", keys sorted as the other cards pick theirs; the server
  /// alone when no argument is a string. `input` is the call's whole input, in any of the
  /// shapes above.
  static func summary(server: String, tool: String, input: JSONValue) -> String {
    let arguments = unwrap(tool: tool, arguments: parts(input)?.arguments ?? input).arguments
    var first: String?
    if case .object(let object)? = arguments {
      first = object.keys.sorted().lazy.compactMap { object[$0]?.stringValue }.first
    }
    return [server.isEmpty ? nil : server, first].compactMap { $0 }.joined(separator: " · ")
  }
}

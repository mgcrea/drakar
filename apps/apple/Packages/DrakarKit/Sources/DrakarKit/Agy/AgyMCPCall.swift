import Foundation

/// What an Antigravity `call_mcp_tool` call's input says: `{ServerName, ToolName, Arguments}`,
/// read through a gateway's call wrapper (Bastion's `bastion_call_tool` and
/// `bastion_call_write_tool`, whose own arguments are `{name, arguments}`) to the tool it runs.
/// Its card is named by that tool, not "MCP Tool", which every one of them would read.
enum AgyMCPCall {
  /// The wrappers whose `name` argument is the tool they run.
  private static let callWrappers: Set<String> = ["bastion_call_tool", "bastion_call_write_tool"]

  /// Whether `input` is a `call_mcp_tool` call's.
  static func isCall(_ input: JSONValue) -> Bool {
    input["ServerName"]?.stringValue != nil && input["ToolName"]?.stringValue != nil
  }

  static func server(_ input: JSONValue) -> String? {
    input["ServerName"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
  }

  /// The tool run, through a call wrapper; nil when the input names none.
  static func tool(_ input: JSONValue) -> String? {
    guard let tool = input["ToolName"]?.stringValue, !tool.isEmpty else { return nil }
    if callWrappers.contains(tool), let inner = input["Arguments"]?["name"]?.stringValue,
      !inner.isEmpty
    {
      return inner
    }
    return tool
  }

  /// The arguments the tool run gets, through a call wrapper.
  static func arguments(_ input: JSONValue) -> JSONValue? {
    let arguments = input["Arguments"]
    if let tool = input["ToolName"]?.stringValue, callWrappers.contains(tool),
      let inner = arguments?["arguments"]
    {
      return inner
    }
    return arguments
  }

  /// "server · first string argument", keys sorted as the other cards pick theirs; the server
  /// alone when no argument is a string.
  static func summary(_ input: JSONValue) -> String {
    var first: String?
    if case .object(let object)? = arguments(input) {
      first = object.keys.sorted().lazy.compactMap { object[$0]?.stringValue }.first
    }
    return [server(input), first].compactMap { $0 }.joined(separator: " · ")
  }
}

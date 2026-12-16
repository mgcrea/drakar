import DrakarKit
import Foundation
import MCPKit

extension Tools {
  /// The tools that also need Let agents answer permission prompts, whatever they are asked.
  private static let permissionTools: Set<String> = ["drakar_answer_permission"]

  static func addCapabilities(to table: inout ToolTable, source: some SessionSource) {
    table.add(
      MCPTool(
        name: "drakar_capabilities",
        description:
          "What this server offers now. tools: every tool it has, those hidden by a switch "
          + "too, each with name, writes (it needs Allow writes) and available (the switches "
          + "let it be called; null when Drakar can't tell; a licence, a session or a team "
          + "can still refuse the call). switches: allowWrites (null when Drakar can't tell) "
          + "and answerPermissions, as the person set them in Settings › MCP Server. "
          + "protocol: the MCP revisions it speaks, latest and supported, newest first; not "
          + "the one your client negotiated. A tool listed here and missing from your own "
          + "list is hidden by a switch or by a gateway in front of Drakar, or your client's "
          + "list is old.",
        annotations: .readOnly)
    ) { _ in
      let writes = await source.writesAllowed()
      let permissions = await source.permissionsAllowed()
      // The table as it is served, so a tool added there is never missing here.
      let tools = Tools.table(source: source).listing(allowWrites: true)
      let rows = tools.map { tool -> MCPKit.JSONValue in
        var available: Bool? = tool.mutates ? writes : true
        if permissionTools.contains(tool.name), !permissions { available = false }
        return [
          "name": .string(tool.name), "writes": .bool(tool.mutates),
          "available": available.map { .bool($0) } ?? .null,
        ]
      }
      let state = writes.map { $0 ? "on" : "off" } ?? "not known"
      return .answer(
        "\(tools.count) tools. Allow writes is \(state).",
        [
          "tools": .array(rows),
          "switches": [
            "allowWrites": writes.map { .bool($0) } ?? .null,
            "answerPermissions": .bool(permissions),
          ],
          "protocol": [
            "latest": .string(MCPVersion.latest.rawValue),
            "supported": .array(MCPVersion.supported.map { .string($0.rawValue) }),
          ],
        ])
    }
  }
}

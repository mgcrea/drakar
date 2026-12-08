import DrakarKit
import Testing

/// `/mcp reconnect <server>`: what the composer completes, and what it runs itself.
@Suite("The /mcp command")
struct MCPCommandTests {

  @Test func completesTheSubcommandThenTheServer() {
    #expect(MCPCommand.completion(in: "/mcp") == nil)
    #expect(MCPCommand.completion(in: "/mcpx") == nil)
    #expect(MCPCommand.completion(in: "/mcp ") == .subcommand(""))
    #expect(MCPCommand.completion(in: "/mcp re") == .subcommand("re"))
    #expect(MCPCommand.completion(in: "/mcp reconnect ") == .server(""))
    #expect(MCPCommand.completion(in: "/MCP Reconnect  gi") == .server("gi"))
    // Past the name, or another subcommand: nothing to complete.
    #expect(MCPCommand.completion(in: "/mcp reconnect github now") == nil)
    #expect(MCPCommand.completion(in: "/mcp enable gi") == nil)
    #expect(MCPCommand.completion(in: "say /mcp reconnect") == nil)
  }

  @Test func runsReconnectWithOneServerOnly() {
    #expect(MCPCommand.reconnectName(in: "/mcp reconnect github") == "github")
    #expect(MCPCommand.reconnectName(in: "  /mcp  reconnect  github \n") == "github")
    // Left to the CLI: the count, the panel's other verbs, and a bare reconnect.
    #expect(MCPCommand.reconnectName(in: "/mcp") == nil)
    #expect(MCPCommand.reconnectName(in: "/mcp reconnect") == nil)
    #expect(MCPCommand.reconnectName(in: "/mcp disable github") == nil)
    #expect(MCPCommand.reconnectName(in: "/mcp reconnect github please") == nil)
    #expect(MCPCommand.reconnectName(in: "/mcpreconnect github") == nil)
  }

  @Test func offersReconnectAsTyped() {
    #expect(MCPCommand.subcommands(matching: "") == ["reconnect"])
    #expect(MCPCommand.subcommands(matching: "RE") == ["reconnect"])
    #expect(MCPCommand.subcommands(matching: "dis").isEmpty)
  }

  @Test func listsServersWantingAReconnectFirst() {
    let servers = [
      MCPServerEntry(name: "armada", status: .connected),
      MCPServerEntry(name: "github", status: .pending),
      MCPServerEntry(name: "sentry", status: .needsAuth),
      MCPServerEntry(name: "bobine-dev", status: .failed),
      MCPServerEntry(name: "plumeau-dev", status: .failed),
    ]
    #expect(
      MCPCommand.servers(matching: "", in: servers).map(\.name)
        == ["bobine-dev", "plumeau-dev", "sentry", "github", "armada"])
    #expect(
      MCPCommand.servers(matching: "dev", in: servers).map(\.name)
        == ["bobine-dev", "plumeau-dev"])
    // A name starting with it before one containing it, whatever their status.
    #expect(
      MCPCommand.servers(
        matching: "Ar",
        in: servers + [
          MCPServerEntry(name: "radar", status: .failed)
        ]
      ).map(\.name) == ["armada", "radar"])
    // The name typed out is the one Return runs, before a longer one failing.
    let pair = [
      MCPServerEntry(name: "github-enterprise", status: .failed),
      MCPServerEntry(name: "github", status: .connected),
    ]
    #expect(
      MCPCommand.servers(matching: "GitHub", in: pair).map(\.name)
        == ["github", "github-enterprise"])
  }
}

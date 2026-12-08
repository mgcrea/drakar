import DrakarKit
import SwiftUI

/// A row of the composer's `/` menu once a command's name is typed and what it takes is
/// being written: `/mcp reconnect gi` lists the servers.
struct CommandCompletion: Identifiable {
  let id: String
  let title: String
  var detail: String = ""
  /// The dot before the title; nil for none.
  var dot: Color? = nil
  /// Written into the draft by Tab, and by Return when the row runs nothing.
  var fill: String? = nil
  /// Return or a click: done at once, and the draft cleared.
  var run: (() -> Void)? = nil
  /// Return writes `fill` in; false leaves Return to send the draft as typed, Tab alone
  /// writing it in.
  var returnFills = true
  /// Says something, and takes no key: Return sends the draft as typed.
  var isEnabled: Bool { fill != nil || run != nil }
}

/// The completions' list, laid out as the commands' one.
struct CompletionMenu: View {
  let rows: [CommandCompletion]
  let highlighted: Int
  let pick: (CommandCompletion) -> Void

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            self.row(row, isHighlighted: index == highlighted && row.isEnabled)
              .id(row.id)
          }
        }
      }
      .frame(maxHeight: 240)
      .fixedSize(horizontal: false, vertical: true)
      .onChange(of: highlighted) { _, index in
        guard rows.indices.contains(index) else { return }
        proxy.scrollTo(rows[index].id)
      }
    }
    .accessibilityIdentifier("composer.completions")
  }

  private func row(_ row: CommandCompletion, isHighlighted: Bool) -> some View {
    HStack(spacing: 6) {
      if let dot = row.dot {
        Circle().fill(dot).frame(width: 7, height: 7)
      }
      Text(row.title)
        .font(row.isEnabled ? .callout.monospaced().weight(.medium) : .callout)
        .foregroundStyle(row.isEnabled ? .primary : .secondary)
      if !row.detail.isEmpty {
        Text(row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      isHighlighted ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.clear),
      in: RoundedRectangle(cornerRadius: 6)
    )
    .contentShape(Rectangle())
    .onTapGesture { if row.isEnabled { pick(row) } }
    .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    .accessibilityIdentifier("composer.completion.\(row.id)")
  }
}

/// `/mcp reconnect <server>` (`MCPCommand`): the subcommand, then the running process's
/// servers, those wanting a reconnect first.
enum MCPCompletions {
  /// Nil for a draft that is not the command, or a Claude Code session's.
  static func rows(for draft: String, session: AgentSession) -> [CommandCompletion]? {
    guard session.agent == .claude, let completion = MCPCommand.completion(in: draft) else {
      return nil
    }
    switch completion {
    case .subcommand(let typed):
      // `/mcp ` and Return is the CLI's count of its servers, as `/mcp` is: Tab writes the
      // subcommand in until some of it is typed.
      let rows = MCPCommand.subcommands(matching: typed).map { name in
        CommandCompletion(
          id: "mcp.\(name)", title: name,
          detail: String(localized: "Connect a server again in this session"),
          fill: "/mcp \(name) ", returnFills: !typed.isEmpty)
      }
      return rows.isEmpty ? nil : rows
    case .server(let typed):
      guard session.hasLiveRules else {
        return [
          CommandCompletion(
            id: "mcp.notRunning",
            title: String(localized: "Reconnects in a running session only"))
        ]
      }
      guard let list = session.servers.list else {
        return [
          CommandCompletion(
            id: "mcp.reading", title: String(localized: "Reading this session's servers…"))
        ]
      }
      var rows: [CommandCompletion] = []
      let failed = list.filter { $0.status == .failed }.map(\.name)
      if typed.isEmpty, failed.count >= 2 {
        rows.append(
          CommandCompletion(
            id: "mcp.allFailed",
            title: String(localized: "Reconnect all failed (\(failed.count))"),
            detail: failed.joined(separator: ", "), dot: MCPServerStatus.failed.tint,
            run: { for name in failed { session.reconnectServer(name) } }))
      }
      let reconnecting = session.servers.reconnecting
      for server in MCPCommand.servers(matching: typed, in: list) {
        let detail =
          reconnecting.contains(server.name)
          ? String(localized: "Reconnecting…")
          : [server.status.label, server.error].compactMap { $0 }.joined(separator: " · ")
        rows.append(
          CommandCompletion(
            id: "mcp.server.\(server.name)", title: server.name, detail: detail,
            dot: server.status.tint, fill: "/mcp reconnect \(server.name)",
            run: { session.reconnectServer(server.name) }))
      }
      if rows.isEmpty {
        rows.append(
          CommandCompletion(
            id: "mcp.none", title: String(localized: "No server of this session matches")))
      }
      return rows
    }
  }

  /// Reads the process's servers while the draft lists them, so a status is not stale.
  static func prepare(for draft: String, session: AgentSession) {
    guard session.agent == .claude, session.hasLiveRules,
      case .server? = MCPCommand.completion(in: draft)
    else { return }
    session.servers.readIfStale()
  }
}

extension MCPServerStatus {
  /// The dot a server's row shows.
  var tint: Color {
    switch self {
    case .connected: .green
    case .needsAuth: .blue
    case .failed: .red
    case .pending, .other: .secondary
    }
  }
}

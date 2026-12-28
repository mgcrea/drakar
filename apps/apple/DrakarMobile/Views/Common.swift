import DrakarRemote
import SwiftUI

/// Where the connection stands, above a list, when it is not simply open.
struct ConnectionBanner: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    switch model.status {
    case .open:
      EmptyView()
    case .connecting:
      Label("Connecting to \(model.macName)…", systemImage: "antenna.radiowaves.left.and.right")
        .banner(.secondary)
    case .macOffline(let since):
      Label(offline(since ?? model.updated), systemImage: "moon.zzz")
        .banner(.orange)
    case .relayUnreachable:
      HStack {
        Label("Can't reach the relay", systemImage: "wifi.exclamationmark")
        Spacer()
        // In a List row, the button alone takes the tap.
        Button("Retry") { Task { await model.retry() } }.buttonStyle(.borderless)
      }
      .banner(.orange)
    case .unpaired(let reason):
      Label(reason, systemImage: "xmark.octagon")
        .banner(.red)
    }
  }

  private func offline(_ since: Date?) -> String {
    guard let since else { return String(localized: "\(model.macName) is offline") }
    return String(
      localized:
        "\(model.macName) offline since \(since.formatted(date: .omitted, time: .shortened))")
  }
}

extension View {
  fileprivate func banner(_ color: Color) -> some View {
    font(.footnote)
      .foregroundStyle(color)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 6)
  }
}

extension WireAgent {
  var name: String {
    switch self {
    case .claude: "Claude Code"
    case .codex: "Codex"
    case .agy: "Antigravity"
    case .grok: "Grok Build"
    case .unknown: "Agent"
    }
  }

  /// As on the Mac: the company's own colour where it has one. xAI's mark is black and white,
  /// so Grok takes the text colour.
  var color: Color {
    switch self {
    case .claude: Color(red: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255)
    case .codex: Color(red: 0x10 / 255, green: 0xA3 / 255, blue: 0x7F / 255)
    case .agy: Color(red: 0x42 / 255, green: 0x85 / 255, blue: 0xF4 / 255)
    case .grok: .primary
    case .unknown: .accentColor
    }
  }

  /// What reads on `color`: white, or the background on Grok's text colour.
  var glyph: Color {
    switch self {
    case .grok: Color(.systemBackground)
    default: .white
    }
  }

  /// The agent's mark in the asset catalogue; nil for one this build does not know.
  var mark: String? {
    switch self {
    case .claude: "agent-claude"
    case .codex: "agent-codex"
    case .agy: "agent-agy"
    case .grok: "agent-grok"
    case .unknown: nil
    }
  }
}

/// The agent's own mark, in the colour around it; a dot for an agent without one.
struct AgentMark: View {
  let agent: WireAgent
  @ScaledMetric(relativeTo: .caption) private var size = 16.0

  var body: some View {
    Group {
      if let mark = agent.mark {
        Image(mark).renderingMode(.template).resizable().scaledToFit()
      } else {
        Circle().padding(4)
      }
    }
    .frame(width: size, height: size)
    .accessibilityLabel(agent.name)
  }
}

extension WireSession {
  var shownTitle: String { title ?? lastLine ?? String(localized: "Untitled session") }
  var project: String { URL(fileURLWithPath: folder).lastPathComponent }

  var stateLabel: String {
    switch state {
    case .working: String(localized: "Working")
    case .waiting: String(localized: "Waiting")
    case .idle: waitingFor == nil ? String(localized: "Idle") : String(localized: "Asks")
    case .reconnecting: String(localized: "Reconnecting")
    case .unreachable: String(localized: "Out of reach")
    case .ended: String(localized: "Ended")
    case .unknown: ""
    }
  }

  var stateColor: Color {
    switch state {
    case .working: .blue
    case .waiting: .orange
    case .idle: waitingFor == nil ? .secondary : .orange
    default: .secondary
    }
  }
}

/// A session's row: agent, title, state, cost, what it said last.
struct SessionRowView: View {
  let session: WireSession

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        AgentMark(agent: session.agent).foregroundStyle(session.agent.color)
        if session.parentID != nil {
          // Works for another session, as the Mac marks a child's tab.
          Image(systemName: "arrow.turn.down.right")
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityLabel(session.role == "review" ? "Reviewer" : "Child session")
        }
        Text(session.shownTitle).font(.headline).lineLimit(1)
        Spacer()
        if let activity = session.lastActivity {
          Text(activity, style: .relative).font(.caption).foregroundStyle(.secondary)
        }
      }
      HStack(spacing: 6) {
        Text(session.stateLabel).foregroundStyle(session.stateColor)
        if session.place == .background { Text("· in the background") }
        if session.place == .elsewhere {
          Text("· \(session.heldBy ?? String(localized: "elsewhere"))")
        }
        if let runner = session.runner { Text("· on \(runner)") }
        if let team = session.team { TeamMarkView(mark: team) }
        Spacer()
        if let cost = session.costUSD {
          Text(cost, format: .currency(code: "USD")).monospacedDigit()
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      if let line = session.waitingFor ?? session.lastLine {
        Text(line).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
      }
    }
    .padding(.vertical, 2)
  }
}

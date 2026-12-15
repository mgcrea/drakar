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
      Label("Can't reach the relay", systemImage: "wifi.exclamationmark")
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

  var color: Color {
    switch self {
    case .claude: Color(red: 0.85, green: 0.47, blue: 0.34)
    case .codex: .primary
    case .agy: .blue
    case .grok: .gray
    case .unknown: .secondary
    }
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
        Circle().fill(session.agent.color).frame(width: 8, height: 8)
          .accessibilityLabel(session.agent.name)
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

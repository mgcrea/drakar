import DrakarKit
import SwiftUI

/// The tab compares just what the badge shows. The popover reads its own live rows.
@MainActor
struct ChildTabGroup: Equatable {
  let project: Project
  let parent: ProjectSession
  let summary: AgentMap.Summary

  let native: Bool

  init?(nativeAgentsOf parent: ProjectSession, in project: Project) {
    let agents = parent.session.status.agents
    guard agents.hasAgents else { return nil }
    self.parent = parent
    self.project = project
    summary = agents
    native = true
  }

  init?(project: Project, parent: ProjectSession) {
    guard !parent.session.status.startedSessions.isEmpty || !parent.reviews.isEmpty else {
      return nil
    }
    let children = project.children(of: parent).current
    guard !children.isEmpty else { return nil }
    self.project = project
    self.parent = parent
    native = false
    summary = AgentMap.Summary().adding(children)
  }

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.native == rhs.native && lhs.parent === rhs.parent && lhs.project === rhs.project
      && lhs.summary == rhs.summary
  }

  var help: String {
    var parts = [
      summary.total == 1
        ? String(localized: "1 child session")
        : String(localized: "\(summary.total) child sessions")
    ]
    if native {
      parts = [
        summary.total == 1
          ? String(localized: "1 subagent") : String(localized: "\(summary.total) subagents")
      ]
    }
    if summary.working > 0 { parts.append(String(localized: "\(summary.working) active")) }
    if summary.state == .waiting { parts.append(String(localized: "Waiting for you")) }
    if summary.hasFailure { parts.append(String(localized: "Failed")) }
    return parts.joined(separator: " · ")
  }

  var badge: some View {
    HStack(spacing: 3) {
      Image(systemName: native ? "arrow.triangle.branch" : "person.2.fill")
        .foregroundStyle(summary.state.tint)
      if summary.state == .waiting {
        Image(systemName: "hand.raised.fill").foregroundStyle(.blue)
      }
      if summary.hasFailure {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
      }
      Text(summary.total, format: .number).monospacedDigit()
    }
    .font(.caption2.weight(.medium))
    .padding(.horizontal, 5).frame(height: 17)
    .background(.quaternary, in: Capsule())
    .fixedSize()
  }
}

struct ChildTabPopover: View {
  let project: Project
  let parent: ProjectSession
  @Environment(\.dismiss) private var dismiss
  @State private var showsPast = false

  var body: some View {
    let children = project.children(of: parent)
    let actions = project.childActions(of: parent)
    VStack(alignment: .leading, spacing: 0) {
      Text("Child Sessions").font(.headline).padding(12)
      Divider()
      ScrollView {
        VStack(spacing: 0) {
          ForEach(children.current) { child in entry(child, actions: actions) }
          let past = children.past
          if !past.isEmpty {
            FoldedRowsHeader(
              title: String(localized: "\(past.count) ended"), isExpanded: $showsPast
            )
            .padding(.horizontal, 12).padding(.vertical, 8)
            .accessibilityIdentifier("childSessions.ended")
            if showsPast {
              ForEach(past) { child in entry(child, actions: actions) }
            }
          }
        }
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(maxHeight: 360)
      .fixedSize(horizontal: false, vertical: true)
    }
    .frame(width: 330)
  }

  private func entry(_ child: ChildSession, actions: ChildSessionActions) -> some View {
    HStack(spacing: 8) {
      Button {
        dismiss()
        actions.open(child)
      } label: {
        row(child)
      }
      .buttonStyle(.plain)
      .disabled(!actions.canOpen(child))
      if child.readOnly || child.role != nil, let tab = project.childTab(child, of: parent) {
        Button {
          tab.isChildPinned.toggle()
        } label: {
          Image(systemName: tab.isChildPinned ? "pin.fill" : "pin")
            .frame(width: 22, height: 22)
        }
        .buttonStyle(.borderless)
        .help(tab.isChildPinned ? "Unpin Child Tab" : "Pin Child Tab")
        .accessibilityLabel(tab.isChildPinned ? "Unpin Child Tab" : "Pin Child Tab")
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
  }

  private func row(_ child: ChildSession) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack {
        if let agent = child.agent { AgentIcon(agent: agent).help(agent.name) }
        Text(child.title).fontWeight(.medium).lineLimit(2)
      }
      HStack(spacing: 5) {
        Circle().fill(child.agentStatus.tint).frame(width: 6, height: 6)
        Text(child.agentStatus.label)
        if child.readOnly { Text("· Read-only") }
      }
      .font(.caption)
      if !child.detailLines.isEmpty {
        Text(child.detailLines.joined(separator: "\n"))
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .multilineTextAlignment(.leading)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
  }
}

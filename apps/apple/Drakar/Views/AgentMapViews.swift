import DrakarKit
import SwiftUI

/// A call the agent map asked the transcript to scroll to and open.
struct RevealRequest: Equatable {
  let callID: String
  let serial: Int
  let at: Date
}

/// What the transcript hands its cards when a reveal arrives: the call and the calls whose
/// cards hold it, all to open, and when, so a card the lazy stack makes a moment later still
/// opens and one made long after does not.
struct TranscriptReveal: Equatable {
  var callIDs: Set<String>
  var at: Date

  /// Asked for just now: a card made while the scroll lands still answers.
  var isFresh: Bool { at.timeIntervalSinceNow > -2 }
}

extension EnvironmentValues {
  @Entry var transcriptReveal: TranscriptReveal? = nil
}

/// Opens a call's card when the transcript reveals it (the agent map, a find stepping to a
/// match inside it), also when the lazy stack makes the card as the scroll lands.
struct OpensOnReveal: ViewModifier {
  let callID: String
  @Binding var isExpanded: Bool
  @Environment(\.transcriptReveal) private var reveal

  func body(content: Content) -> some View {
    content
      .onChange(of: reveal) { _, reveal in open(reveal) }
      .onAppear { if reveal?.isFresh == true { open(reveal) } }
  }

  private func open(_ reveal: TranscriptReveal?) {
    guard let reveal, reveal.callIDs.contains(callID), !isExpanded else { return }
    withAnimation(.snappy) { isExpanded = true }
  }
}

extension AgentMap.State {
  /// The sidebar's colours: green at work, blue waiting on the person, red for a failure.
  var tint: Color {
    switch self {
    case .waiting: .blue
    case .running: .green
    case .failed: .red
    case .idle: .secondary
    }
  }

  /// The extension's words.
  var help: String {
    switch self {
    case .waiting:
      String(localized: "An agent is waiting for your permission · Click to open the agent map")
    case .running: String(localized: "Agents are working · Click to open the agent map")
    case .failed: String(localized: "An agent failed · Click to open the agent map")
    case .idle: String(localized: "Click to open the agent map")
    }
  }
}

/// The extension's agents pill, left of the model: once the session started a subagent or
/// another session, how many are working, with a dot for the most urgent of them, and the
/// agent map on a click. It stays at 0 once they are done, as the extension's does. The count
/// is shown alone; VoiceOver still says "0 agents".
struct AgentsPill: View {
  let session: AgentSession
  /// The sessions this one set going, read here so that a child's change redraws the pill
  /// alone.
  var children: (() -> [ChildSession])?
  var childActions: ChildSessionActions?
  /// Scrolls the transcript to a call and opens its card.
  var reveal: ((String) -> Void)?
  @State private var isShown = false

  static func label(_ working: Int) -> String {
    working == 1 ? String(localized: "1 agent") : String(localized: "\(working) agents")
  }

  /// What the dot says: of the subagents and the children together, naming a child when it
  /// alone waits on the person.
  static func help(own: AgentMap.Summary, children: [ChildSession]) -> String {
    own.childWaits(children)
      ? String(
        localized: "A session this one started is waiting for you · Click to open the agent map")
      : own.adding(children).state.help
  }

  var body: some View {
    let own = session.status.agents
    let children = children?() ?? []
    if own.hasAgents || !children.isEmpty {
      pill(own.adding(children), help: Self.help(own: own, children: children))
    }
  }

  private func pill(_ map: AgentMap.Summary, help: String) -> some View {
    Button {
      isShown.toggle()
    } label: {
      HStack(spacing: 4) {
        Image(systemName: "person.2")
        Circle().fill(map.state.tint).frame(width: 6, height: 6)
        Text(map.working, format: .number).monospacedDigit()
      }
      .font(.callout)
      .foregroundStyle(.secondary)
    }
    .buttonStyle(PillButtonStyle())
    .fixedSize()
    .help(help)
    .accessibilityLabel("\(Self.label(map.working)) · \(help)")
    .accessibilityIdentifier("composer.agents")
    .popover(isPresented: $isShown, arrowEdge: .top) {
      AgentMapPanel(
        session: session, children: children,
        childActions: childActions.map { actions in
          var actions = actions
          let open = actions.open
          actions.open = { child in
            isShown = false
            open(child)
          }
          return actions
        },
        reveal: reveal.map { reveal in
          { call in
            isShown = false
            reveal(call)
          }
        })
    }
  }
}

/// The agent map: the session, the agents under the call that started each, and the other
/// tasks in the background. A row opens its card in the transcript, where its transcript,
/// output and Stop already are; a working one can be stopped from here too.
struct AgentMapPanel: View {
  let session: AgentSession
  var children: (() -> [ChildSession])?
  var childActions: ChildSessionActions?
  var reveal: ((String) -> Void)?
  /// A few finished agents show, many fold: settled as the panel opens, so that one more
  /// finishing does not fold the list being read.
  @State private var showsFinished: Bool?
  @State private var showsPast = false

  static let finishedShown = 5

  var body: some View {
    // The transcript, not `status`: only while the panel is up, at the transcript view's pace.
    let map = session.displayedTranscript.agentMap
    let children = children?() ?? []
    VStack(alignment: .leading, spacing: 0) {
      Text("Agent map").font(.headline)
        .padding(.horizontal, 14).padding(.top, 12)
      let current = children.current
      let past = children.past
      let finished = map.finishedAgents
      Text(subtitle(map, sessions: current.count))
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 14).padding(.bottom, 8)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 2) {
          sessionRow
          agentRows(map, map.currentAgents)
          if !current.isEmpty {
            sectionHeader(
              current.count == 1
                ? String(localized: "1 session started")
                : String(localized: "\(current.count) sessions started"))
            childRows(current)
          }
          if !map.tasks.isEmpty {
            Text(
              map.tasks.count == 1
                ? String(localized: "1 background task")
                : String(localized: "\(map.tasks.count) background tasks")
            )
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 2)
            ForEach(map.tasks) { task in
              BackgroundTaskRow(
                task: task, controls: session.tasks,
                open: task.callID.flatMap { call in reveal.map { reveal in { reveal(call) } } })
            }
          }
          // What is over, under everything still going.
          if !finished.isEmpty {
            let isExpanded = showsFinished ?? (finished.count <= Self.finishedShown)
            foldedHeader(
              finished.count == 1
                ? String(localized: "1 agent finished")
                : String(localized: "\(finished.count) agents finished"),
              isExpanded: Binding(get: { isExpanded }, set: { showsFinished = $0 })
            )
            .accessibilityIdentifier("agentMap.finished")
            if isExpanded { agentRows(map, finished) }
          }
          if !past.isEmpty {
            foldedHeader(
              past.count == 1
                ? String(localized: "1 session ended")
                : String(localized: "\(past.count) sessions ended"), isExpanded: $showsPast
            )
            .accessibilityIdentifier("agentMap.ended")
            if showsPast { childRows(past) }
          }
        }
        .padding(6)
      }
      .frame(maxHeight: 420)
      .fixedSize(horizontal: false, vertical: true)
    }
    .frame(width: 380)
    .onAppear {
      if showsFinished == nil { showsFinished = map.finishedAgents.count <= Self.finishedShown }
    }
    .accessibilityIdentifier("agentMap")
  }

  private func subtitle(_ map: AgentMap, sessions: Int) -> String {
    let count = map.allAgents.count + sessions
    let agents = count == 1 ? String(localized: "1 agent") : String(localized: "\(count) agents")
    return reveal == nil ? agents : String(localized: "\(agents) · click one to open it")
  }

  private func agentRows(_ map: AgentMap, _ agents: [AgentMap.Agent]) -> some View {
    ForEach(map.rows(agents, depth: 1), id: \.agent.id) { row in
      AgentRow(
        agent: row.agent, depth: row.depth, controls: session.tasks,
        open: reveal.map { reveal in { reveal(row.agent.callID) } })
    }
  }

  private func childRows(_ children: [ChildSession]) -> some View {
    ForEach(children) { child in
      ChildSessionRow(
        child: child, actions: childActions,
        showCall: child.callID.flatMap { call in reveal.map { reveal in { reveal(call) } } })
    }
  }

  private func foldedHeader(_ title: String, isExpanded: Binding<Bool>) -> some View {
    FoldedRowsHeader(title: title, isExpanded: isExpanded)
      .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 2)
  }

  private func sectionHeader(_ title: String) -> some View {
    Text(title)
      .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 2)
  }

  private var sessionRow: some View {
    let status = session.status
    let title = status.title ?? status.firstPrompt ?? String(localized: "This session")
    return HStack(spacing: 8) {
      Circle().fill(status.isRunning ? Color.green : Color.secondary).frame(width: 7, height: 7)
      Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
      Spacer(minLength: 8)
      Text(status.isRunning ? String(localized: "Working") : String(localized: "Idle"))
        .font(.caption).foregroundStyle(.secondary)
    }
    .padding(.horizontal, 8).padding(.vertical, 5)
  }

}

/// The line that folds what is over, in the agent map and a tab's child sessions.
struct FoldedRowsHeader: View {
  let title: String
  @Binding var isExpanded: Bool

  var body: some View {
    Button {
      isExpanded.toggle()
    } label: {
      HStack(spacing: 5) {
        Image(systemName: isExpanded ? "chevron.down" : "chevron.right").frame(width: 10)
        Text(title)
      }
      .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
  }
}

extension AgentMap {
  struct Row {
    let agent: AgentMap.Agent
    let depth: Int
  }

  func rows(_ agents: [AgentMap.Agent], depth: Int) -> [Row] {
    agents.flatMap { [Row(agent: $0, depth: depth)] + rows($0.children, depth: depth + 1) }
  }
}

/// How long a task has run, or ran: ticking each second while it works.
private struct ElapsedText: View {
  let startedAt: Date?
  let endedAt: Date?
  let durationMS: Int?
  let isRunning: Bool

  var body: some View {
    if isRunning, let startedAt {
      TimelineView(.periodic(from: startedAt, by: 1)) { context in
        Text(Self.format(context.date.timeIntervalSince(startedAt)))
      }
    } else if let seconds {
      Text(Self.format(seconds))
    }
  }

  private var seconds: TimeInterval? {
    if let durationMS, durationMS > 0 { return Double(durationMS) / 1000 }
    if let startedAt, let endedAt, endedAt > startedAt {
      return endedAt.timeIntervalSince(startedAt)
    }
    return nil
  }

  static func format(_ seconds: TimeInterval) -> String {
    Duration.seconds(max(0, seconds.rounded()))
      .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
  }
}

private struct AgentRow: View {
  let agent: AgentMap.Agent
  let depth: Int
  let controls: TaskControls?
  let open: (() -> Void)?

  private var state: (tint: Color, label: String) { agent.agentStatus }

  var body: some View {
    let task = agent.task
    HStack(spacing: 8) {
      Circle().fill(state.tint).frame(width: 7, height: 7).help(state.label)
      Text(task.description ?? String(localized: "Agent"))
        .lineLimit(1).truncationMode(.tail)
      Spacer(minLength: 8)
      HStack(spacing: 4) {
        ElapsedText(
          startedAt: task.startedAt, endedAt: task.endedAt, durationMS: task.durationMS,
          isRunning: agent.isWorking)
        if let tokens = task.totalTokens, tokens > 0 {
          Text("· \(tokens.formatted(.number.notation(.compactName))) tokens")
        }
      }
      .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      if agent.isWorking, let taskID = task.taskID, let controls, controls.isAvailable {
        StopButton(taskID: taskID, controls: controls)
      }
    }
    .padding(.leading, 8 + CGFloat(depth - 1) * 14).padding(.trailing, 8).padding(.vertical, 5)
    .modifier(RowAction(open: open, help: task.description))
    .accessibilityIdentifier("agentMap.agent.\(agent.callID)")
  }
}

/// A session this one set going: its agent, title and state; a click shows its tab, Stop
/// ends its turn, and the menu reveals the call that started it or ends it.
struct ChildSessionRow: View {
  let child: ChildSession
  let actions: ChildSessionActions?
  /// Reveals the `drakar_start_session` card in this session's transcript.
  let showCall: (() -> Void)?

  private var state: (tint: Color, label: String) { child.agentStatus }

  var body: some View {
    let canOpen = actions?.canOpen(child) ?? false
    // A child the host keeps with no tab ends there too, without being opened first.
    let isOpen = child.state != .ended
    HStack(spacing: 8) {
      Circle().fill(state.tint).frame(width: 7, height: 7).help(state.label)
      if let agent = child.agent {
        AgentIcon(agent: agent).foregroundStyle(.secondary).help(agent.name)
      }
      if let role = child.role {
        Text(role.capitalized).font(.caption.weight(.medium)).foregroundStyle(.secondary)
      }
      Text(child.title).lineLimit(1).truncationMode(.tail)
      if let note = child.routingNote {
        Image(systemName: "arrow.triangle.branch")
          .foregroundStyle(.secondary).help(note).accessibilityLabel(note)
      }
      if let name = child.accountName {
        Text(verbatim: name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          .help(name)
      }
      if child.origin == .review {
        Image(systemName: "checkmark.seal").foregroundStyle(.secondary)
          .help(String(localized: "Review"))
      } else if child.readOnly {
        Image(systemName: "eye").foregroundStyle(.secondary)
          .help(String(localized: "Read-only"))
      }
      Spacer(minLength: 8)
      // No time beside it: what the start answered is all that dates it, and a history read
      // without the lines' times (Codex's, Antigravity's) dates it at the reading.
      Text(state.label).font(.caption).foregroundStyle(.secondary)
      if child.isWorking, let actions {
        Button(String(localized: "Stop")) { actions.stop(child) }
          .controlSize(.small)
      }
    }
    .padding(.horizontal, 8).padding(.vertical, 5)
    .modifier(
      RowAction(
        open: canOpen ? actions.map { actions in { actions.open(child) } } : nil,
        help: child.title)
    )
    .contextMenu {
      if canOpen, let actions {
        Button("Show Session") { actions.open(child) }
      }
      if let showCall {
        Button("Show Call") { showCall() }
      }
      if isOpen, let actions {
        Divider()
        Button("End Session") { actions.end(child) }
      }
    }
    .accessibilityIdentifier("agentMap.session.\(child.id)")
  }
}

private struct BackgroundTaskRow: View {
  let task: AgentMap.Task
  let controls: TaskControls?
  let open: (() -> Void)?

  var body: some View {
    HStack(spacing: 8) {
      Circle().fill(Color.green).frame(width: 7, height: 7)
      Text(task.description ?? task.taskType ?? String(localized: "Task"))
        .lineLimit(1).truncationMode(.tail)
      Spacer(minLength: 8)
      ElapsedText(startedAt: task.startedAt, endedAt: nil, durationMS: nil, isRunning: true)
        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      if let controls, controls.isAvailable {
        StopButton(taskID: task.taskID, controls: controls)
      }
    }
    .padding(.horizontal, 8).padding(.vertical, 5)
    .modifier(RowAction(open: open, help: task.description))
    .accessibilityIdentifier("agentMap.task.\(task.taskID)")
  }
}

private struct StopButton: View {
  let taskID: String
  let controls: TaskControls

  var body: some View {
    let isStopping = controls.stopping.contains(taskID)
    Button(isStopping ? String(localized: "Stopping…") : String(localized: "Stop")) {
      controls.stop(taskID: taskID)
    }
    .controlSize(.small)
    .disabled(isStopping)
  }
}

/// A row that opens its card on a click, highlighted under the pointer.
private struct RowAction: ViewModifier {
  let open: (() -> Void)?
  let help: String?
  @State private var isHovered = false

  func body(content: Content) -> some View {
    content
      .background(
        isHovered && open != nil ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
        in: RoundedRectangle(cornerRadius: 6)
      )
      .contentShape(Rectangle())
      .hoverTracked { isHovered = $0 }
      .onTapGesture { open?() }
      .help(help ?? "")
  }
}

extension AgentMap.Agent {
  var agentStatus: (tint: Color, label: String) {
    if isWorking && isWaiting {
      return (.blue, String(localized: "Waiting for your permission"))
    }
    switch task.status {
    case .running: return (.green, String(localized: "Working"))
    case .completed: return (.secondary, String(localized: "Finished"))
    case .failed: return (.red, String(localized: "Failed"))
    case .stopped, .ended: return (.secondary, String(localized: "Stopped"))
    }
  }
}

extension ChildSession {
  var agentStatus: (tint: Color, label: String) {
    switch state {
    case .waiting: (.blue, String(localized: "Waiting for you"))
    case .working: (.green, String(localized: "Working"))
    case .failed: (.red, String(localized: "Failed"))
    case .idle: (.secondary, String(localized: "Idle"))
    case .background: (.secondary, String(localized: "In the background"))
    case .ended: (.secondary, String(localized: "Ended"))
    }
  }
}

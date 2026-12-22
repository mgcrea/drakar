import AppKit
import Combine
import DrakarKit
import SwiftUI

/// The cards of the tools the extension draws its own way: a subagent, a todo list, a plan.
/// Each keeps `ToolCallView`'s frame so the transcript reads as one list.
private struct CardFrame: ViewModifier {
  let id: String

  func body(content: Content) -> some View {
    content
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
      // A container, so the controls inside keep their own identifiers.
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("tool.\(id)")
  }
}

/// A subagent: what it was asked and how far it has got while it works, its tool calls inside
/// the card rather than among the session's, and its report once it ends. One sent to the
/// background reads so until the notification that it ended, which may come a turn later.
///
/// Open, the card reads the subagent's own file when there is one, which holds its whole
/// conversation (text and thinking a foreground subagent never streams, and all of it after a
/// reload), in place of the lines streamed under its call.
///
/// It draws only the last `tail` steps: inside the card, every step is part of one row of
/// the session's lazy stack, built and measured at once, and a subagent of a hundred steps
/// froze the window on opening. The whole of it opens in an editor tab of its own.
struct AgentCallView: View {
  /// The steps an open card draws, from the end.
  static let tail = 8

  let call: Transcript.ToolCall
  let task: AgentTask?
  let children: [Transcript.Entry]
  /// What the CLI reported of the tasks its calls run as (a long Bash of its own), by call.
  var childTasks: [String: AgentTask] = [:]
  /// The model its newest streamed request ran on, in a session this app runs.
  var streamedModel: String?
  @Environment(\.cardDisclosure) private var cards
  private var card: CardOpen { CardOpen(id: call.id, cards: cards) }
  private var isExpanded: Bool {
    get { card.isOpen }
    nonmutating set { card.binding.wrappedValue = newValue }
  }
  /// Made when the card is first opened, never for one kept closed.
  @State private var feed: SubagentFeed?
  /// The window the card is in, by identity, and whether any of it is on screen.
  @State private var window: ObjectIdentifier?
  @State private var isWindowVisible = false
  @Environment(\.taskControls) private var controls
  @Environment(\.openInEditor) private var openInEditor
  @Environment(\.sessionFolder) private var sessionFolder

  /// What the file is named by: the task's id while it is reported, its report's after a
  /// reload. Neither, while it runs in a session read from its file: the feed finds it by the
  /// call's id.
  private var agentID: String? { task?.taskID ?? report?.agentID }

  private var report: AgentReport? { call.result?.agentReport }

  private var isBackground: Bool { report?.isBackgrounded == true || task?.isBackgrounded == true }

  private var state: TaskCardState {
    TaskCardState.of(result: call.result, task: task, isBackground: isBackground)
  }

  /// Under the description: the model it runs on, then its progress while it runs, else what
  /// it used.
  ///
  /// The model is its result's; before that, what its streamed requests or its open card's
  /// file ran on (a request names the model it ran on, not its alias); else what its call
  /// asked for.
  private var detail: String? {
    let ran = report?.model ?? streamedModel ?? feed?.transcript?.contextModelID
    let model = ModelName.subagent(
      resolved: ran, requested: call.input["model"]?.stringValue,
      effort: call.input["effort"]?.stringValue)
    let parts = [model, progress].compactMap(\.self)
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private var progress: String? {
    if state == .stopped { return String(localized: "Stopped") }
    if state == .running, isBackground, task?.progressLine == nil {
      return String(localized: "Running in the background")
    }
    if let line = task?.progressLine {
      // Its progress says more than the note, but not that it went to the background.
      if state == .running, isBackground { return String(localized: "In the background · \(line)") }
      return line
    }
    guard let report else { return nil }
    var finished = AgentTask()
    finished.toolUses = report.toolUses
    finished.totalTokens = report.totalTokens
    finished.durationMS = report.durationMS
    return finished.progressLine
  }

  /// The report itself, without the frame the model reads around it.
  private var reportText: String? {
    if let text = report?.text, !(report?.isBackgrounded ?? false) { return text }
    if let summary = task?.summary { return summary }
    guard let result = call.result, report == nil else { return nil }
    return result.content.isEmpty ? nil : result.content
  }

  var body: some View {
    let offer = TaskOffer.of(call: call, task: task, controls: controls)
    DisclosureGroup(isExpanded: card.binding) {
      VStack(alignment: .leading, spacing: 10) {
        // Not the file's, which it opens with: that one is not drawn among its entries.
        if let prompt = task?.prompt ?? call.input["prompt"]?.stringValue {
          Text(prompt)
            .font(.callout)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .lineLimit(8)
        }
        if let runner = controls?.runner() {
          // Its own file is on the runner: the lines streamed under its call are all there is.
          Text(SubagentFeed.onRunner(runner))
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("agent.onRunner")
        }
        if let own = feed?.transcript, let drawn = feed?.drawn {
          let shown = drawn.top.suffix(Self.tail)
          earlierSteps(drawn.top.count - shown.count)
          ForEach(shown) { entry in
            EntryView(
              entry: entry, children: drawn.children[entry.id] ?? [],
              task: own.agentTasks[entry.id] ?? childTasks[entry.id],
              subagentModel: own.subagentModels[entry.id]
            )
            .equatable()
          }
        } else {
          let shown = children.suffix(Self.tail)
          earlierSteps(children.count - shown.count)
          ForEach(shown) { child in
            EntryView(entry: child, task: childTasks[child.id]).equatable()
          }
        }
        if let reportText {
          Divider()
          MarkdownView(text: reportText)
            .copyOnHover(reportText)
        }
      }
      .padding(.top, 6)
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          TaskStatusIcon(state: state)
          Text(call.name).fontWeight(.semibold)
          VStack(alignment: .leading, spacing: 1) {
            Text(call.summary)
              .lineLimit(1)
              .truncationMode(.tail)
            if let detail {
              Text(detail)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
          }
          if canOpenTranscript || offer.stop { Spacer(minLength: 8) }
          if canOpenTranscript {
            Button(action: openTranscript) {
              Image(systemName: "arrow.up.forward.square")
            }
            .buttonStyle(.borderless)
            .help("Open Transcript in a Tab")
            .accessibilityLabel("Open Transcript")
            .accessibilityIdentifier("agent.openTranscript")
          }
          if offer.stop, let taskID = task?.taskID {
            StopTaskButton(taskID: taskID)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy) { isExpanded.toggle() } }
        if offer.runInBackground { RunInBackgroundLine(toolUseID: call.id) }
        if let taskID = task?.taskID { StopFailureNote(taskID: taskID) }
      }
    }
    .modifier(CardFrame(id: call.id))
    // Opened by the agent map or a find, also when the lazy stack makes it as the scroll
    // lands.
    .modifier(OpensOnReveal(callID: call.id, isExpanded: card.binding))
    .background(
      WindowReader { found in
        // Not during the update that put the view in its window.
        Task { @MainActor in
          window = ObjectIdentifier(found)
          isWindowVisible = found.isInSight
        }
      }
    )
    .onReceive(
      NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)
    ) { notification in
      guard let changed = notification.object as? NSWindow, ObjectIdentifier(changed) == window
      else { return }
      isWindowVisible = changed.isInSight
    }
    .task(
      id: FeedTrigger(
        isOpen: isExpanded, agentID: agentID, transcriptFile: controls?.transcriptFile,
        isRunning: state == .running, isWindowVisible: isWindowVisible)
    ) {
      await follow()
    }
  }

  /// Its file is on this Mac and there is an editor to open it in. A Codex session has no
  /// subagent files, and its controls no transcript.
  private var canOpenTranscript: Bool {
    guard let controls, openInEditor != nil, controls.runner() == nil else { return false }
    return controls.transcriptFile != nil || feed != nil
  }

  private func openTranscript() {
    guard let openInEditor, let transcriptFile = controls?.resolvedTranscriptFile() else { return }
    openInEditor.workspace.openSubagent(
      SubagentTab.Source(
        toolUseID: call.id, agentID: agentID ?? feed?.agentID, title: call.summary,
        transcriptFile: transcriptFile, folder: sessionFolder))
  }

  /// Above the last steps, what came before them, and where to read it.
  @ViewBuilder private func earlierSteps(_ count: Int) -> some View {
    if count > 0 {
      HStack(spacing: 8) {
        Text(count == 1 ? "1 earlier step" : "\(count) earlier steps")
          .font(.caption)
          .foregroundStyle(.secondary)
        if canOpenTranscript {
          Button("Open Transcript", action: openTranscript)
            .buttonStyle(.link)
            .font(.caption)
            .accessibilityIdentifier("agent.openTranscript.earlier")
        }
      }
      .accessibilityIdentifier("agent.earlierSteps")
    }
  }

  /// What starts, restarts or stops following the file: a card closed, a task that ended,
  /// or its window hidden cancels the loop, and the run that replaces it reads once more.
  private struct FeedTrigger: Equatable {
    let isOpen: Bool
    let agentID: String?
    let transcriptFile: URL?
    let isRunning: Bool
    let isWindowVisible: Bool
  }

  /// Reads the file once, then every second while the task runs and its window is visible.
  /// A new session's first turn saved no transcript yet: it is looked for until found.
  private func follow() async {
    guard isExpanded, controls?.runner() == nil else { return }
    guard let transcriptFile = controls?.resolvedTranscriptFile() else {
      self.feed = nil
      guard state == .running, isWindowVisible else { return }
      // Found, it changes the trigger, and the run that replaces this one reads it.
      while !Task.isCancelled, controls?.resolvedTranscriptFile() == nil {
        try? await Task.sleep(for: .seconds(1))
      }
      return
    }
    let feed: SubagentFeed
    if let current = self.feed, current.transcriptFile == transcriptFile,
      agentID == nil || current.agentID == agentID
    {
      feed = current
    } else {
      feed = SubagentFeed(agentID: agentID, toolUseID: call.id, transcriptFile: transcriptFile)
      self.feed = feed
    }
    await feed.refresh()
    guard state == .running, isWindowVisible else { return }
    while !Task.isCancelled {
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled else { return }
      await feed.refresh()
    }
  }
}

/// A `TodoWrite`: its list, open, as the extension shows it.
struct TodoCallView: View {
  let call: Transcript.ToolCall

  var body: some View {
    let todos = TodoList.todos(call.input)
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Image(systemName: "checklist").foregroundStyle(.secondary)
        Text("Todos").fontWeight(.semibold)
        Text("\(TodoList.progress(todos)) done")
          .font(.callout.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      TodoRows(todos: todos)
    }
    .modifier(CardFrame(id: call.id))
  }
}

struct TodoRows: View {
  let todos: [Todo]

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      ForEach(Array(todos.enumerated()), id: \.offset) { _, todo in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Image(systemName: Self.symbol(todo.status))
            .foregroundStyle(
              todo.status == .inProgress ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
          Text(todo.status == .inProgress ? todo.activeForm ?? todo.content : todo.content)
            .strikethrough(todo.status == .completed)
            .foregroundStyle(todo.status == .completed ? .secondary : .primary)
            .fontWeight(todo.status == .inProgress ? .medium : .regular)
        }
        .font(.callout)
      }
    }
  }

  static func symbol(_ status: Todo.Status) -> String {
    switch status {
    case .pending: "circle"
    case .inProgress: "circle.lefthalf.filled"
    case .completed: "checkmark.circle"
    }
  }
}

/// An `ExitPlanMode`: the plan by its title, what became of it, and the plan itself inside.
struct PlanCallView: View {
  let call: Transcript.ToolCall
  /// Its panel is up; otherwise a plan without a result was never answered, its process gone.
  let isAsked: Bool
  @Environment(\.cardDisclosure) private var cards
  private var card: CardOpen { CardOpen(id: call.id, cards: cards) }
  private var isExpanded: Bool {
    get { card.isOpen }
    nonmutating set { card.binding.wrappedValue = newValue }
  }

  var body: some View {
    DisclosureGroup(isExpanded: card.binding) {
      VStack(alignment: .leading, spacing: 8) {
        if let plan = PlanApproval.plan(call.input) {
          MarkdownView(text: plan).copyOnHover(plan)
        }
        if case .keptPlanning(let feedback?) = call.planOutcome {
          Label(feedback, systemImage: "arrowshape.turn.up.left")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
      }
      .padding(.top, 6)
    } label: {
      HStack(spacing: 8) {
        Image(systemName: "list.bullet.clipboard").foregroundStyle(.secondary)
        Text("Plan").fontWeight(.semibold)
        Text(call.summary).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 8)
        outcome
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .onTapGesture { withAnimation(.snappy) { isExpanded.toggle() } }
    }
    .modifier(CardFrame(id: call.id))
    .modifier(OpensOnReveal(callID: call.id, isExpanded: card.binding))
  }

  @ViewBuilder private var outcome: some View {
    switch call.planOutcome {
    case .approved?:
      Label("Approved", systemImage: "checkmark.circle.fill")
        .foregroundStyle(.green)
        .font(.callout)
    case .keptPlanning?:
      Label("Kept planning", systemImage: "arrow.uturn.backward.circle")
        .foregroundStyle(.secondary)
        .font(.callout)
    case .waiting?, nil:
      Text(isAsked ? "Waiting for you" : "No answer").font(.callout).foregroundStyle(.secondary)
    }
  }
}

/// Above the composer while a turn runs: the newest list's current item and how far along
/// it is, opening to the whole list, as the extension pins its todos.
struct TodoStrip: View {
  let todos: [Todo]
  @State private var isExpanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        withAnimation(.snappy) { isExpanded.toggle() }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "circle.lefthalf.filled").foregroundStyle(.tint)
          Text(current).lineLimit(1).truncationMode(.tail)
          Text(TodoList.progress(todos))
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
          Spacer(minLength: 4)
          Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if isExpanded { TodoRows(todos: todos) }
    }
    .font(.callout)
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .accessibilityIdentifier("todos.strip")
  }

  private var current: String {
    guard let todo = TodoList.current(todos) else { return String(localized: "Todos") }
    return todo.activeForm ?? todo.content
  }
}

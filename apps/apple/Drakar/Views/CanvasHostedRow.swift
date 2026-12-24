import AppKit
import DrakarKit
import RenderKitScroll
import SupportKitUI
import SwiftUI

/// What the canvas draws below the conversation's own entries.
enum CanvasItem: Equatable {
  case entry(Transcript.Entry)
  case background([AgentMap.Task])
  case queued(QueuedPrompt, isFirst: Bool)
}

/// What a hosted row shows. Equal inputs leave the row alone.
struct CanvasRowInputs: Equatable {
  var item: CanvasItem
  var children: [Transcript.Entry] = []
  var task: AgentTask?
  var childTasks: [String: AgentTask] = [:]
  var subagentModel: String?
  var isAsked = false
  var showsTime = false
  var startsDay = false
  var agentName = "Claude"
}

/// The callbacks the rows below the conversation need. Not part of a row's inputs: closures
/// don't compare.
@Observable final class CanvasRowActions {
  @ObservationIgnored var cancelQueued: ((QueuedPrompt) -> Void)?
  @ObservationIgnored var sendQueuedNow: (() -> Void)?
  @ObservationIgnored var show: (String) -> Void = { _ in }
  /// Whether the queue's buttons show at all, which rows do have to redraw for.
  var canCancel = false
  var canSendNow = false
  var thinking = ThinkingDisclosure()
  var revealed: TranscriptReveal?

  func set(cancelQueued: ((QueuedPrompt) -> Void)?, sendQueuedNow: (() -> Void)?) {
    self.cancelQueued = cancelQueued
    self.sendQueuedNow = sendQueuedNow
    if canCancel != (cancelQueued != nil) { canCancel = cancelQueued != nil }
    if canSendNow != (sendQueuedNow != nil) { canSendNow = sendQueuedNow != nil }
  }
}

/// The standard transcript's own view of an entry, for a row the canvas does not draw itself.
struct CanvasRowView: View {
  let inputs: CanvasRowInputs
  let actions: CanvasRowActions

  var body: some View {
    row
      .environment(\.thinkingDisclosure, actions.thinking)
      .environment(\.transcriptReveal, actions.revealed)
      .environment(\.agentName, inputs.agentName)
      .supportDefaults()
  }

  @ViewBuilder private var row: some View {
    switch inputs.item {
    case .entry(let entry):
      EntryView(
        entry: entry, children: inputs.children, task: inputs.task,
        childTasks: inputs.childTasks, subagentModel: inputs.subagentModel,
        isAsked: inputs.isAsked, showsTime: inputs.showsTime, startsDay: inputs.startsDay
      )
      .equatable()
      .padding(.top, isPrompt(entry) ? 12 : 0)
    case .background(let tasks):
      BackgroundTasksIndicator(tasks: tasks) { actions.show($0) }
    case .queued(let prompt, let isFirst):
      QueuedPromptView(
        prompt: prompt,
        cancel: actions.canCancel ? { actions.cancelQueued?(prompt) } : nil,
        sendNow: actions.canSendNow && isFirst ? { actions.sendQueuedNow?() } : nil)
    }
  }

  private func isPrompt(_ entry: Transcript.Entry) -> Bool {
    if case .prompt = entry.kind { return true }
    return false
  }
}

/// The hosted rows of one transcript, with what they all share.
@MainActor final class CanvasHostedRows {
  let actions = CanvasRowActions()
  let rows: HostedRows<CanvasRowInputs, CanvasRowView>

  init() {
    rows = HostedRows { [actions] in CanvasRowView(inputs: $0, actions: actions) }
    if let limit = Self.benchmark("DRAKAR_HOST_LIMIT") { rows.limit = limit }
  }

  private static func benchmark(_ name: String) -> Int? {
    let values = ProcessInfo.processInfo.environment
    return values["DRAKAR_BENCH"] == nil ? nil : values[name].flatMap(Int.init)
  }
}

/// Where the reader is, for what floats over the canvas. Written after layout, never in it.
@MainActor @Observable final class CanvasPosition {
  private(set) var showsFollow = false
  private(set) var leftAt: Int?
  @ObservationIgnored weak var canvas: CanvasScrollView?
  @ObservationIgnored var revision = 0
  @ObservationIgnored private var update: Task<Void, Never>?

  func moved() {
    guard update == nil, let canvas, next(canvas) != (showsFollow, leftAt == nil) else { return }
    update = Task { [weak self] in
      guard let self else { return }
      self.update = nil
      guard let canvas = self.canvas else { return }
      let (shows, following) = self.next(canvas)
      if self.showsFollow != shows { self.showsFollow = shows }
      if (self.leftAt == nil) != following { self.leftAt = following ? nil : self.revision }
    }
  }

  private func next(_ canvas: CanvasScrollView) -> (Bool, Bool) {
    (Self.showsFollow(canvas), canvas.isFollowing)
  }

  static func showsFollow(_ canvas: CanvasScrollView) -> Bool {
    !canvas.isFollowing && !canvas.isNearEnd
  }
}

struct CanvasFollowOverlay: View {
  private static let margin: CGFloat = 12
  /// What the button takes from the pane's bottom, its margin and a gap above it included.
  static let room: CGFloat = 48

  let position: CanvasPosition
  let isRunning: Bool
  let revision: Int

  var body: some View {
    ZStack {
      if position.showsFollow {
        FollowButton(
          isRunning: isRunning, hasUnseenOutput: position.leftAt.map { revision > $0 } ?? false
        ) { position.canvas?.followEnd() }
        .padding(Self.margin)
        .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.15), value: position.showsFollow)
  }
}

/// Which replies the canvas can draw as they are: prose alone. Code, tables, images, rules and
/// directives have layouts and buttons of their own, and the canvas draws neither a quote's bar
/// nor a strike, without which struck text reads as current. Past the last tab stop a text view
/// starts a new line, and Core Text does not.
struct CanvasProse {
  private var known: [String: (text: String, isProse: Bool)] = [:]

  mutating func isProse(_ id: String, _ text: String) -> Bool {
    if let hit = known[id], hit.text == text { return hit.isProse }
    let result = Self.isProse(text)
    known[id] = (text, result)
    return result
  }

  mutating func keep(listed: (String) -> Bool) {
    known = known.filter { listed($0.key) }
  }

  static func isProse(_ text: String) -> Bool {
    !text.contains("~~") && !text.contains("\t")
      && MarkdownBlock.parse(text).allSatisfy {
        switch $0 {
        case .code, .table, .image, .directive, .rule, .quote: false
        default: true
        }
      }
  }
}

import AppKit
import DrakarCanvas
import DrakarKit
import SupportKitUI
import SwiftUI

/// What the canvas draws below the conversation's own entries.
enum CanvasItem: Equatable {
  case entry(Transcript.Entry)
  case background([AgentMap.Task])
  case queued(QueuedPrompt, isFirst: Bool)
}

/// The SwiftUI environment around the canvas, handed to the rows it hosts: a hosting view
/// starts from an empty one.
@Observable final class CanvasEnvironment {
  var values = EnvironmentValues()
  @ObservationIgnored fileprivate(set) var isSet = false
  /// Counts the changes, so a height measured under older values is measured again.
  @ObservationIgnored fileprivate(set) var serial = 0

  func seed(_ values: EnvironmentValues) {
    if !isSet { set(values) }
  }

  func set(_ values: EnvironmentValues) {
    isSet = true
    serial += 1
    self.values = values
  }
}

/// Follows the environment without following the transcript. The canvas is updated for every
/// token; this view has no input that changes, so SwiftUI updates it for the environment only.
struct CanvasEnvironmentRelay: NSViewRepresentable, Equatable {
  let environment: CanvasEnvironment
  nonisolated static func == (a: Self, b: Self) -> Bool { a.environment === b.environment }

  final class Marker: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
  func makeNSView(context: Context) -> Marker { Marker() }
  func updateNSView(_ view: Marker, context: Context) { environment.set(context.environment) }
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

  /// Rows of one kind have the same views in them, so one off screen can be given another's
  /// inputs for about half of what a new one costs. Nil for a row whose views hold something of
  /// their own: images, a subagent's feed, a question.
  var reuseKind: String? {
    guard case .entry(let entry) = item, children.isEmpty, task == nil else { return nil }
    switch entry.kind {
    case .prompt: return entry.attachments.isEmpty ? "prompt" : nil
    case .thinking: return entry.thinkingSince == nil ? "thinking" : nil
    case .text(let text):
      if text.contains("![") { return nil }
      return text.contains("|---") ? "table" : text.contains("```") ? "code" : "text"
    case .tool(let call):
      guard let result = call.result, result.images.isEmpty, !call.kind.isSubagent else {
        return nil
      }
      switch call.kind {
      case .question, .planApproval, .todos: return nil
      case .mcp: return "mcp"
      default: return "tool:" + call.name
      }
    case .notice, .failure: return nil
    }
  }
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

/// Fills the height it is given with its content at the top. The canvas learns a row's new
/// height a moment after the row has it; centered, the content would jump in between.
private struct TopAligned: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let size = natural(proposal.width, subviews)
    guard let height = proposal.height, height > 0, height < CanvasHostedRow.unbounded else {
      return size
    }
    return CGSize(width: size.width, height: height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(
      at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
  }

  private func natural(_ width: CGFloat?, _ subviews: Subviews) -> CGSize {
    let size = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
    return CGSize(width: width ?? size.width, height: size.height)
  }
}

struct CanvasHostedContent: View {
  let inputs: CanvasRowInputs
  let agentName: String
  let environment: CanvasEnvironment
  let actions: CanvasRowActions
  /// The environment's serial this was made for. A new one makes SwiftUI read the values again
  /// before a row off screen is measured.
  let serial: Int
  let resized: (CGFloat) -> Void

  var body: some View {
    TopAligned {
      row
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          resized($0)
        }
    }
    .environment(\.thinkingDisclosure, actions.thinking)
    .environment(\.transcriptReveal, actions.revealed)
    .environment(\.agentName, agentName)
    .supportDefaults()
    .environment(\.self, environment.values)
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

/// A row the canvas does not draw itself: the standard transcript's own view, in a hosting
/// view the canvas places. Its buttons, menus, selection and accessibility are SwiftUI's.
@MainActor final class CanvasHostedRow {
  /// Asks for a row's own height. Anything lower is a frame to fill.
  nonisolated static let unbounded: CGFloat = 1_000_000
  let controller: NSHostingController<CanvasHostedContent>
  var view: NSView { controller.view }
  private(set) var inputs: CanvasRowInputs
  private(set) var height: CGFloat = 0
  private var width: CGFloat = 0
  /// Asks the canvas to lay out again. Set while the row is in it.
  var needsTiling: () -> Void = {}

  init(
    _ inputs: CanvasRowInputs, agentName: String, environment: CanvasEnvironment,
    actions: CanvasRowActions
  ) {
    self.inputs = inputs
    controller = NSHostingController(
      rootView: CanvasHostedContent(
        inputs: inputs, agentName: agentName, environment: environment, actions: actions,
        serial: environment.serial, resized: { _ in }))
    // The canvas sets the frame. Without these the host adds constraints to the window, and
    // insets its content under the toolbar.
    controller.sizingOptions = []
    controller.safeAreaRegions = []
    controller.rootView = content(agentName, environment, actions)
  }

  private func content(
    _ agentName: String, _ environment: CanvasEnvironment, _ actions: CanvasRowActions
  ) -> CanvasHostedContent {
    CanvasHostedContent(
      inputs: inputs, agentName: agentName, environment: environment, actions: actions,
      serial: environment.serial, resized: { [weak self] in self?.resized($0) })
  }

  /// Returns the height at `width`, measuring only when something that could change it did.
  func update(_ next: CanvasRowInputs, width: CGFloat) -> CGFloat {
    let old = controller.rootView
    let changed = next != inputs || old.serial != old.environment.serial
    if changed {
      inputs = next
      controller.rootView = content(old.agentName, old.environment, old.actions)
    }
    if changed || width != self.width || height == 0
      // Coming back: what the whole transcript shares, thinking opened or closed, may differ.
      || view.superview == nil
    {
      self.width = width
      height = ceil(
        controller.sizeThatFits(in: CGSize(width: width, height: Self.unbounded)).height)
    }
    return height
  }

  private func resized(_ next: CGFloat) {
    let next = ceil(next)
    // Laid out at another width, before the canvas placed it.
    guard next > 0, abs(view.frame.width - width) < 0.5, abs(next - height) > 0.5 else { return }
    height = next
    // Reported from inside the row's own layout, which must finish first.
    RunLoop.main.perform(inModes: [.common]) { [weak self] in
      MainActor.assumeIsolated { self?.needsTiling() }
    }
  }
}

/// The hosted rows of one canvas, on screen and recently off it.
@MainActor final class CanvasHostedRows {
  var limit = benchmark("DRAKAR_HOST_LIMIT") ?? 64
  var reuses = benchmark("DRAKAR_HOST_REUSE") == 1
  private static func benchmark(_ name: String) -> Int? {
    let values = ProcessInfo.processInfo.environment
    return values["DRAKAR_BENCH"] == nil ? nil : values[name].flatMap(Int.init)
  }
  /// Shared with the relay beside the canvas. Set before the first row.
  var environment = CanvasEnvironment()
  let actions = CanvasRowActions()
  private var rows: [String: CanvasHostedRow] = [:]
  /// Oldest first.
  private var used: [String] = []
  private(set) var made = 0
  private(set) var reused = 0
  var needsTiling: () -> Void = {}
  var count: Int { rows.count }
  /// A call still without a result may be a question with an answer half written, which only
  /// its view holds. Asked at each eviction: a row off screen is not told of its result.
  var isUnanswered: (String) -> Bool = { _ in false }

  func row(_ id: String, _ inputs: CanvasRowInputs, agentName: String) -> CanvasHostedRow {
    if let slot = used.lastIndex(of: id) { used.remove(at: slot) }
    used.append(id)
    if let row = rows[id] { return row }
    if reuses, rows.count >= limit, let old = spare(for: inputs) {
      reused += 1
      let row = rows.removeValue(forKey: old)
      used.removeAll { $0 == old }
      rows[id] = row
      return row!
    }
    made += 1
    let row = CanvasHostedRow(
      inputs, agentName: agentName, environment: environment, actions: actions)
    row.needsTiling = { [weak self] in self?.needsTiling() }
    rows[id] = row
    evict(keeping: id)
    return row
  }

  /// The least recently shown row of the same kind that is off screen and has nothing open.
  private func spare(for inputs: CanvasRowInputs) -> String? {
    guard let kind = inputs.reuseKind else { return nil }
    let cards = environment.values.cardDisclosure ?? .shared
    return used.first {
      guard let row = rows[$0], row.view.superview == nil, row.inputs.reuseKind == kind,
        case .entry(let entry) = row.inputs.item
      else { return false }
      return !cards.isOpen(entry.id) && !actions.thinking.isExpanded(entry.id)
    }
  }

  /// Drops the rows no longer listed.
  func keep(listed: (String) -> Bool) {
    for id in used where !listed(id) { drop(id) }
  }

  /// Drops the least recently shown past the limit. Rows on screen stay. What the reader
  /// opened is the session's to remember (`CardDisclosure`), not the row's.
  private func evict(keeping new: String) {
    for id in used where id != new {
      guard rows.count > limit else { return }
      guard let row = rows[id], row.view.superview == nil, !isUnanswered(id) else { continue }
      drop(id)
    }
  }

  private func drop(_ id: String) {
    rows.removeValue(forKey: id)
    used.removeAll { $0 == id }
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
    (!canvas.isFollowing && !canvas.isNearEnd, canvas.isFollowing)
  }
}

struct CanvasFollowOverlay: View {
  let position: CanvasPosition
  let isRunning: Bool
  let revision: Int

  var body: some View {
    ZStack {
      if position.showsFollow {
        FollowButton(
          isRunning: isRunning, hasUnseenOutput: position.leftAt.map { revision > $0 } ?? false
        ) { position.canvas?.followEnd() }
        .padding(12)
        .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.15), value: position.showsFollow)
  }
}

/// Which replies the canvas can draw as they are: prose alone. Code, tables, images, rules and
/// directives have layouts and buttons of their own.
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
    MarkdownBlock.parse(text).allSatisfy {
      switch $0 {
      case .code, .table, .image, .directive, .rule: false
      default: true
      }
    }
  }
}

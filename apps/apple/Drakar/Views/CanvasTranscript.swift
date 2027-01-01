import AppKit
import DrakarKit
import RenderKitScroll
import RenderKitText
import SwiftUI

/// Only the rail observes the visible range. Publish outside AppKit layout and
/// coalesce live text deltas without delaying structural changes or the final turn.
@MainActor @Observable final class CanvasRail {
  private(set) var timeline = TranscriptTimeline()
  private(set) var onScreen: ClosedRange<Int>?
  private(set) var shown = false
  /// The prompt of the turn being read, for the bar, and whether its row is out of sight.
  struct Reading: Equatable {
    var id: String?
    var isAway = false
  }
  private(set) var reading = Reading()
  @ObservationIgnored private var newest: String?
  @ObservationIgnored weak var view: CanvasScrollView?
  @ObservationIgnored weak var coordinator: CanvasTranscript.Coordinator?
  @ObservationIgnored private var pending: Transcript?
  @ObservationIgnored private var refresh: Task<Void, Never>?
  @ObservationIgnored private var visibility: Task<Void, Never>?
  @ObservationIgnored private var visible: [String] = []
  @ObservationIgnored private var isLaidOut = false
  @ObservationIgnored private var rowCount = -1
  @ObservationIgnored private weak var source: ProjectSession.ScrollMemory?
  @ObservationIgnored private var serial: UInt64 = 0

  func flushUpdates() async {
    await refresh?.value
    await visibility?.value
  }

  /// Scroll, navigation and inset changes can reapply the same displayed snapshot.
  /// Avoid scheduling or retaining another copy of it while a refresh is pending.
  @discardableResult
  func request(
    _ transcript: Transcript?, source: ProjectSession.ScrollMemory, serial: UInt64,
    newest: String? = nil
  ) -> Bool {
    guard self.source !== source || self.serial != serial else { return false }
    if self.newest != newest {
      self.newest = newest
      moved()
    }
    if self.source !== source { rowCount = -1 }
    self.source = source
    self.serial = serial
    update(transcript)
    return true
  }

  func update(_ transcript: Transcript?) {
    if transcript == nil && rowCount == 0 { return }
    pending = transcript
    let count = transcript?.entries.count ?? 0
    let throttle = count == rowCount && transcript?.isRunning == true
    if throttle && refresh != nil { return }
    refresh?.cancel()
    rowCount = count
    refresh = Task { [weak self] in
      if throttle { try? await Task.sleep(for: .milliseconds(125)) }
      guard !Task.isCancelled, let self else { return }
      self.refresh = nil
      var next = TranscriptTimeline()
      if let pending = self.pending {
        _ = next.appendCurrent(pending)
        next.settle(pending)
      }
      self.pending = nil
      self.timeline = next
      let active = next.promptCount >= 2
      if self.shown != active { self.shown = active }
      self.publishRange()
    }
  }

  /// `isLaidOut` tells a view showing only what is below the conversation (queued prompts, the
  /// working line) from one that shows nothing yet.
  func moved(_ ids: [String], isLaidOut: Bool) {
    guard visible != ids || self.isLaidOut != isLaidOut else { return }
    visible = ids
    self.isLaidOut = isLaidOut
    moved()
  }

  private func moved() {
    guard visibility == nil else { return }
    visibility = Task { [weak self] in
      self?.visibility = nil
      self?.publishRange()
    }
  }

  private func publishRange() {
    let rows = Set(visible)
    let range = timeline.turns(onScreen: rows)
    if onScreen != range { onScreen = range }
    // As the standard transcript's `barPrompt`: below two prompts there is no other turn to
    // name, and nothing on screen is a view not laid out yet.
    var next = Reading(id: newest)
    if isLaidOut {
      if shown, let turn = timeline.readingTurn(onScreen: rows) {
        next.id = timeline.turns[turn].hasPrompt ? timeline.turns[turn].id : nil
      }
      next.isAway = next.id.map { !rows.contains($0) } ?? false
    }
    if reading != next { reading = next }
  }

  func jump(_ id: String) {
    coordinator?.promptCursor = nil
    _ = view?.jump(to: "row:" + id)
  }
}

struct CanvasRailOverlay: View {
  let rail: CanvasRail
  var body: some View {
    TimelineRail(timeline: rail.timeline, onScreen: rail.onScreen, jump: rail.jump)
      .equatable()
      // Under the bar and above the follow button, as in the standard transcript.
      .padding(.top, LastPromptBar.room + 4)
      .padding(.bottom, 52)
      .padding(.trailing, TimelineRail.room - 14)
  }
}

/// The standard transcript's bar over the canvas. Alone in following what is read, so a scroll
/// updates it and not the canvas.
struct CanvasPromptBar: View {
  let rail: CanvasRail
  let transcript: Transcript
  let isPinned: Bool
  let inset: CGFloat

  private var prompt: BarPrompt? {
    let reading = rail.reading
    let newest = transcript.lastPrompt?.id
    let id = isPinned ? reading.id ?? newest : reading.isAway ? reading.id : nil
    guard let id, let entry = transcript.entry(withID: id) else { return nil }
    return BarPrompt(entry: entry, rowID: id, isNewest: id == newest)
  }

  var body: some View {
    let prompt = prompt
    ZStack {
      if let prompt, let headline = prompt.entry.headline {
        LastPromptBar(prompt: prompt, headline: headline) { rail.jump(prompt.rowID) }
          .equatable()
          .padding(.horizontal, inset)
          .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.15), value: prompt != nil)
  }
}

/// The canvas mode drawing the pane's transcript, for the footer. Nil for the standard one.
struct DrawnCanvasMode: SwiftUI.PreferenceKey {
  static let defaultValue: CanvasTranscript.Mode? = nil
  static func reduce(
    value: inout CanvasTranscript.Mode?, nextValue: () -> CanvasTranscript.Mode?
  ) {
    value = value ?? nextValue()
  }
}

/// The transcript people see unless they turn Metal off: prose drawn with Metal, every other
/// row a standard view (`.mixed`). `TranscriptView` takes over for a search, VoiceOver and a
/// session moved from another provider. The other modes are for benchmarks, by `DRAKAR_CANVAS`.
struct CanvasTranscript: NSViewRepresentable {
  enum Mode: String {
    case cpu, metal, atlas, retained, hybrid, mixed
    var usesAtlasLayout: Bool { self != .cpu && self != .metal }
    /// All text in one Metal surface over the viewport.
    var usesViewport: Bool { self == .atlas || self == .mixed }
    /// What Metal draws, for the footer's mark. Nil where Core Graphics draws everything.
    var metalUse: String? {
      switch self {
      case .cpu, .retained: nil
      case .hybrid:
        String(
          localized:
            "Hybrid. Metal draws the reply being written; the rest is cached images."
        )
      case .metal, .atlas:
        String(
          localized:
            "Metal viewport. Metal draws the visible messages.")
      case .mixed:
        String(
          localized:
            "Metal draws the text of replies. Turn it off in Settings › Appearance."
        )
      }
    }
  }
  static let launchMode = ProcessInfo.processInfo.environment["DRAKAR_CANVAS"].flatMap {
    Mode(rawValue: $0)
  }
  private static let benchmarking = ProcessInfo.processInfo.environment["DRAKAR_BENCH"] != nil
  /// Without a device the canvas would draw on the processor, for nothing gained.
  private static let hasMetal = MTLCreateSystemDefaultDevice() != nil

  /// `voiceOver` for any assistive technology that needs the standard transcript's elements.
  static func resolvedMode(
    enabled: Bool, voiceOver: Bool, override: Mode? = launchMode,
    benchmark: Bool = benchmarking, hasMetal: Bool = hasMetal
  ) -> Mode? {
    guard !voiceOver else { return nil }
    // A baseline benchmark must stay on the standard transcript.
    if let override { return override }
    return enabled && !benchmark && hasMetal ? .mixed : nil
  }

  /// Benchmark arms choose their own placement: the viewport people run is `wheelFlat`.
  static func drawsAhead(_ mode: Mode, benchmark: Bool = benchmarking) -> Bool {
    mode == .mixed || (mode == .atlas && !benchmark)
  }

  private static let rebuildIndicator =
    ProcessInfo.processInfo.environment["DRAKAR_BENCH"] != nil
    && ProcessInfo.processInfo.environment["DRAKAR_PRESENT"] == "rebuild"
  private static let hostedIndicator =
    rebuildIndicator
    || (ProcessInfo.processInfo.environment["DRAKAR_BENCH"] != nil
      && ProcessInfo.processInfo.environment["DRAKAR_PRESENT"] == "hosted")
  private static let wheelExperiment =
    benchmarking
    && [
      "wheelFast", "wheelTxn", "wheelDirect", "wheelTxnFree", "wheelDirectFree", "wheelDirect4Free",
      "wheelDirect8Free",
      "wheelDirectTargetFree", "wheelDirectEarlyFree", "wheelTxn2", "wheelTxn3", "wheelDirect2",
      "wheelDirect3",
    ]
    .contains(ProcessInfo.processInfo.environment["DRAKAR_PRESENT"] ?? "")
  @Preference(PreferenceKey.showsMessageTimes) private var showsTimes = true
  let transcript: Transcript
  let mode: Mode
  let reveal: RevealRequest?
  let find: TranscriptFind?
  let promptStep: TranscriptFind.PromptStep?
  let rail: CanvasRail?
  let railInset: CGFloat
  let agent: AgentKind
  let scrollMemory: ProjectSession.ScrollMemory
  let displaySerial: UInt64
  /// Room kept over the first row for a bar that is always up.
  var topInset: CGFloat = 0
  var environment = HostedRowEnvironment()
  var position: CanvasPosition?
  var cancelQueued: ((QueuedPrompt) -> Void)?
  var sendQueuedNow: (() -> Void)?

  /// Whether a row's card may hold an answer half written. A question whose process ended
  /// before the answer is asked again, though it has a result.
  static func isUnanswered(row id: String, in transcript: Transcript) -> Bool {
    guard case .tool(let call)? = transcript.entry(withID: String(id.dropFirst(4)))?.kind
    else { return false }
    return call.result == nil || transcript.unansweredQuestion?.id == call.id
  }

  static func supports(_ transcript: Transcript, mode: Mode = .atlas) -> Bool {
    // Rows the canvas can't draw are hosted, so only an empty transcript is left out.
    if mode == .mixed { return !transcript.entries.isEmpty }
    guard !transcript.entries.isEmpty, transcript.queuedPrompts.isEmpty,
      !transcript.isWaitingOnPerson
    else { return false }
    return transcript.entries.allSatisfy {
      switch $0.kind {
      case .text: return true
      case .prompt: return $0.attachments.isEmpty && $0.context == nil
      default: return false
      }
    }
  }

  @MainActor final class Coordinator: NSObject {
    let selection = CanvasSelection()
    let hosted = CanvasHostedRows()
    var prose = CanvasProse()
    var listed: [String] = []
    weak var scroll: CanvasScrollView?
    /// Lets the canvas's drawables go while its window is a tab nobody sees.
    var tabRest: HiddenTabRest?
    private var tracking = false
    private var button: NSButton?
    private weak var hovered: CanvasRow?

    // Named as AppKit sends them: this is no `NSResponder`, so Swift would name them its own way.
    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    @objc(mouseMoved:) func mouseMoved(with event: NSEvent) {
      tracking = true
      positionCopy(at: event.locationInWindow)
      point(at: event.locationInWindow)
    }

    /// The pointer over drawn text, as a text view shows it. Cards set their own. One for every
    /// canvas, as the pointer is: one taken away under it leaves the next to give the arrow back.
    private static var pointed = false
    private func point(at location: NSPoint) {
      let hit = hit(at: location)
      if let cursor = textCursor(at: location, hit: hit) {
        cursor.set()
        Self.pointed = true
      } else if Self.pointed {
        Self.pointed = false
        // A text view or a link in a card has set its own by now or will on this event.
        if !(hit is NSTextView) { NSCursor.arrow.set() }
      }
    }

    func hit(at location: NSPoint) -> NSView? {
      scroll?.window?.contentView.flatMap { content in
        content.hitTest(content.superview?.convert(location, from: nil) ?? location)
      }
    }

    /// Nil off the drawn text. The canvas keeps a row out of the view tree until it is clicked,
    /// so over most of them the view hit is the document: the row is found by its place.
    func textCursor(at location: NSPoint, hit: NSView?) -> NSCursor? {
      guard let scroll, let page = scroll.documentView, hit === page || hit is CanvasRow
      else { return nil }
      let point = page.convert(location, from: nil)
      guard let row = scroll.mountedRow(atDocumentY: point.y) as? CanvasRow,
        row.frame.contains(point), point.x <= row.frame.maxX - row.copyRoom
      else { return nil }
      // The page counts down from its top, a row's text up from its bottom.
      return row.cursor(at: CGPoint(x: point.x - row.frame.minX, y: row.frame.maxY - point.y))
    }

    @objc(mouseExited:) func mouseExited(with event: NSEvent) {
      pointerLeft()
    }

    private func pointerLeft() {
      // Only the canvas the pointer was over gives the arrow back, not one behind it.
      if tracking, Self.pointed {
        NSCursor.arrow.set()
        Self.pointed = false
      }
      tracking = false
      hideCopy()
    }

    @objc func lostKey(_ note: Notification) {
      guard let window = scroll?.window, note.object as? NSWindow === window else { return }
      pointerLeft()
    }

    private func hideCopy() {
      hovered = nil
      button?.isHidden = true
    }

    func refreshCopy() {
      if tracking, let window = scroll?.window {
        positionCopy(at: window.mouseLocationOutsideOfEventStream)
      }
    }

    func positionCopy(at location: NSPoint) {
      guard let scroll, let page = scroll.documentView else { return }
      let point = page.convert(location, from: nil)
      let viewport = scroll.contentView.bounds
      guard viewport.contains(point),
        let row = scroll.mountedRow(atDocumentY: point.y) as? CanvasRow,
        row.copyRoom > 0 || row.frame.minX >= 24, row.frame.maxY > viewport.minY,
        row.frame.minY < viewport.maxY
      else {
        hideCopy()
        return
      }
      // A one-line row can be shorter than its button. Only the button itself
      // remains interactive below the text, never the gap across the column.
      if point.y >= row.frame.maxY && !(hovered === row && button?.frame.contains(point) == true) {
        hideCopy()
        return
      }
      let control: NSButton
      if let button {
        control = button
      } else {
        control = NSButton(
          image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy message")!,
          target: self, action: #selector(copyHovered))
        control.isBordered = false
        control.refusesFirstResponder = true
        control.toolTip = "Copy message"
        control.setAccessibilityIdentifier("canvas.copy")
        page.addSubview(control)
        button = control
      }
      hovered = row
      let side = CopyPlacement.side
      var origin = CGPoint(x: row.frame.minX - 24, y: row.frame.minY)
      if row.copyRoom > 0 {
        // Where the standard transcript and the hosted replies have it: right of the text, by
        // its last line, or the last one in sight of a reply taller than the pane.
        origin.x = row.frame.maxX - side
        // Latest floats over that corner while the reader is away from the end.
        let covered =
          CanvasPosition.showsFollow(scroll) ? CanvasFollowOverlay.room : CopyPlacement.bottom
        origin.y = max(
          origin.y,
          min(row.frame.maxY - CopyPlacement.bottom, viewport.maxY - covered) - side)
      }
      origin.y = max(origin.y, viewport.minY)
      let frame = CGRect(origin: origin, size: CGSize(width: side, height: side))
      if control.frame != frame { control.frame = frame }
      if control.isHidden { control.isHidden = false }
    }

    @objc private func copyHovered() {
      guard let row = hovered, scroll?.mountedRow(atDocumentY: row.frame.midY) === row else {
        return
      }
      row.copyMessage(nil)
    }
    var reveal: RevealRequest?
    var initial = true
    private var lastStep: TranscriptFind.PromptStep?
    var promptCursor: String?
    private(set) var hasTurns = false
    private var dated: [(String, Date)] = []
    private var days = Set<String>()
    private var calendar: Calendar?

    // Compare only prompt IDs and dates while building the required row keys.
    // Text deltas do not need another calendar pass.
    func snapshot(_ rows: [Transcript.Entry], showsTimes: Bool) -> (
      ids: [String], days: Set<String>
    ) {
      var prompts = 0
      var count = 0
      var changed = false
      let ids = rows.map { row in
        if case .prompt = row.kind { prompts += 1 }
        if showsTimes, case .prompt = row.kind, let date = row.at {
          if count == dated.count {
            dated.append((row.id, date))
            changed = true
          } else if dated[count] != (row.id, date) {
            dated[count] = (row.id, date)
            changed = true
          }
          count += 1
        }
        return "row:" + row.id
      }
      hasTurns = prompts >= 2
      if dated.count > count {
        dated.removeLast(dated.count - count)
        changed = true
      }
      let current = Calendar.current
      if changed || calendar != current {
        calendar = current
        var previous: Date?
        days = count == 0 ? [] : Transcript.dayStarts(in: rows, after: &previous, calendar: current)
      }
      return (ids, days)
    }

    func destination(
      _ step: TranscriptFind.PromptStep?, transcript: Transcript,
      visible: [String], following: Bool, reveal next: RevealRequest?, top: String?
    ) -> String? {
      defer {
        initial = false
        lastStep = step
        reveal = next
      }
      // Shown again later (a search closed), it must not go back to an old request.
      if initial {
        return next.flatMap { $0.at.timeIntervalSinceNow > -2 ? $0.callID : nil } ?? top
      }
      if reveal != next {
        promptCursor = nil
        if let next { return next.callID }
      }
      guard let step, step != lastStep else { return nil }
      var timeline = TranscriptTimeline()
      _ = timeline.appendCurrent(transcript)
      timeline.settle(transcript)
      guard
        let target = timeline.promptDestination(
          forward: step.forward, cursor: promptCursor,
          visible: Set(visible), following: following)
      else { return nil }
      promptCursor = target
      return target
    }

    @objc func beganScroll(_ note: Notification) { promptCursor = nil }
    /// Other text is under a pointer that has not moved. Once, not on every step of the scroll.
    @objc func endedScroll(_ note: Notification) {
      if tracking, let window = scroll?.window {
        point(at: window.mouseLocationOutsideOfEventStream)
      }
    }
    var indicator: NSHostingView<HostedIndicator>?
    var nativeIndicator: CanvasWorkingIndicator?
    private(set) var expiry: Task<Void, Never>?

    func clearIndicator() {
      expiry?.cancel()
      expiry = nil
      indicator = nil
      nativeIndicator?.inViewport = false
      nativeIndicator = nil
    }

    // Reuse across rapid jumps and when an append moves the working row.
    // Repeated layout passes must not extend the lifetime of a detached host.
    func didTile() {
      guard let indicator else { return }
      if indicator.superview != nil {
        expiry?.cancel()
        expiry = nil
      } else if expiry == nil {
        expiry = Task { [weak self, weak indicator] in
          do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
          guard let self, self.indicator === indicator else { return }
          self.expiry = nil
          if indicator?.superview == nil { self.indicator = nil }
        }
      }
    }
  }
  static func dismantleNSView(_ view: CanvasScrollView, coordinator: Coordinator) {
    coordinator.clearIndicator()
  }

  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> CanvasScrollView {
    let view = CanvasScrollView.make(
      acceleratingStart: mode.usesViewport && Self.wheelExperiment)
    NotificationCenter.default.addObserver(
      context.coordinator, selector: #selector(Coordinator.beganScroll(_:)),
      name: NSScrollView.willStartLiveScrollNotification, object: view)
    if mode.usesAtlasLayout {
      NotificationCenter.default.addObserver(
        context.coordinator, selector: #selector(Coordinator.lostKey(_:)),
        name: NSWindow.didResignKeyNotification, object: nil)
      NotificationCenter.default.addObserver(
        context.coordinator, selector: #selector(Coordinator.endedScroll(_:)),
        name: NSScrollView.didEndLiveScrollNotification, object: view)
      context.coordinator.scroll = view
      view.addTrackingArea(
        NSTrackingArea(
          rect: .zero,
          options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved],
          owner: context.coordinator, userInfo: nil))
    }
    // Out of its window, as a session the deck hides is, the canvas lets them go by itself.
    let tabRest = HiddenTabRest(
      mayRest: { true },
      rest: { [weak view] in view?.releaseDrawables() },
      wake: { [weak view] in view?.drawBeforeShown() })
    context.coordinator.tabRest = tabRest
    view.windowChanged = { [weak tabRest] in tabRest?.follow($0) }
    view.setAccessibilityIdentifier("transcript")
    #if DEBUG
      CanvasScrollView.takesFirstMouse = DrivenHome.isEnabled
    #endif
    view.usesRetainedStrips = mode == .retained || mode == .hybrid
    if Self.drawsAhead(mode) {
      view.drawsAhead = true
      view.detachesRows = true
    }
    if mode == .mixed {
      let hosted = context.coordinator.hosted
      view.spreadsMounts = true
      hosted.rows.environment = environment
      environment.seed(context.environment)
      hosted.rows.needsTiling = { [weak view] in view?.needsLayout = true }
      hosted.actions.show = { [weak view] in _ = view?.jump(to: "row:" + $0) }
    }
    return view
  }

  private static let automaticSizing =
    ProcessInfo.processInfo.environment["DRAKAR_BENCH"] != nil
    && ProcessInfo.processInfo.environment["DRAKAR_PRESENT"] == "automatic"

  // The pane sets the viewport. Avoid fitting the mounted AppKit subtree
  // each time the visible rows change, just as SessionDeck does.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: CanvasScrollView, context: Context)
    -> CGSize?
  {
    if Self.automaticSizing { return nil }
    return proposal.replacingUnspecifiedDimensions()
  }

  func updateNSView(_ view: CanvasScrollView, context: Context) {
    view.horizontalMargin = mode.usesAtlasLayout ? 28 + railInset : 16
    view.topInset = topInset
    find?.canvas = view
    let mixed = mode == .mixed
    find?.canvasHostsCards = mixed
    position?.canvas = view
    position?.revision = transcript.revision
    let groups = mixed ? transcript.grouped() : nil
    let rows = groups?.top ?? transcript.entries
    find?.setSource { [transcript] in TranscriptView.findSource(earlier: [], transcript: transcript)
    }
    let coordinator = context.coordinator
    if !transcript.isRunning
      || (coordinator.nativeIndicator?.agent ?? coordinator.indicator?.rootView.agent) != agent
    {
      coordinator.clearIndicator()
    }
    let revealed = mixed ? reveal.flatMap { revealTarget($0, coordinator) } : nil
    let jump = coordinator.destination(
      promptStep, transcript: transcript, visible: find?.visibleRows ?? [],
      following: scrollMemory.top == nil, reveal: mixed ? revealed : reveal, top: scrollMemory.top)
    var ids: [String]
    let dayStarts: Set<String>
    (ids, dayStarts) = coordinator.snapshot(rows, showsTimes: showsTimes)
    rail?.view = view
    rail?.coordinator = coordinator
    rail?.request(
      coordinator.hasTurns ? transcript : nil, source: scrollMemory, serial: displaySerial,
      newest: transcript.lastPrompt?.id)
    // Text entries have no per-block completion flag. Route only the running
    // turn's final text through Metal and promote it on append or turn end.
    if mode == .hybrid, transcript.isRunning, let tail = rows.last, case .text = tail.kind {
      view.liveAtlasID = ids.last
    } else {
      view.liveAtlasID = nil
    }
    var extras: [CanvasItem] = []
    if transcript.isRunning && !(mixed && transcript.isWaitingOnPerson) {
      ids.append("working")
    } else if mixed, !transcript.isRunning, !transcript.backgroundWork.isEmpty {
      ids.append("background")
      extras.append(.background(transcript.backgroundWork))
    }
    let indicated = ids.count > rows.count && extras.isEmpty
    if mixed {
      let first = transcript.queuedPrompts.first?.id
      for prompt in transcript.queuedPrompts {
        ids.append("queued:\(prompt.id)")
        extras.append(.queued(prompt, isFirst: prompt.id == first))
      }
    }
    let asked = Set(mixed ? transcript.pendingPermissions.compactMap(\.request.toolUseID) : [])
    let hosted = coordinator.hosted
    if mixed {
      hosted.actions.set(cancelQueued: cancelQueued, sendQueuedNow: sendQueuedNow)
      if hosted.actions.thinking !== scrollMemory.thinking {
        hosted.actions.thinking = scrollMemory.thinking
      }
      hosted.rows.isKept = { [transcript] in Self.isUnanswered(row: $0, in: transcript) }
      hosted.actions.thinking.setOrder { [transcript] in
        TranscriptView.thinkingOrder(earlier: [], transcript: transcript)
      }
      if coordinator.listed != ids {
        coordinator.listed = ids
        let listed = Set(ids)
        hosted.rows.keep { listed.contains($0) }
        coordinator.prose.keep { listed.contains("row:" + $0) }
      }
    }
    func host(_ id: String, _ inputs: CanvasRowInputs, _ width: CGFloat) -> (NSView, CGFloat) {
      var inputs = inputs
      inputs.agentName = agent.shortName
      let row = hosted.rows.row(id, inputs)
      return (row.view, row.update(inputs, width: width))
    }
    let openURL = context.environment.openURL
    let localFolder =
      context.environment.runnerName == nil ? context.environment.sessionFolder : nil
    let selection = coordinator.selection
    let displayTimes = showsTimes
    // Mounted rows reconcile their rendered selection synchronously in apply.
    // Invalidate any remaining stale snapshot (including offscreen edits) afterward.
    defer { selection.validate(rows, session: scrollMemory) }
    view.apply(ids: ids, jump: jump.map { "row:" + $0 }) { i, width, old in
      if i >= rows.count + (indicated ? 1 : 0) {
        let item = extras[i - rows.count - (indicated ? 1 : 0)]
        return host(ids[i], CanvasRowInputs(item: item), width)
      }
      guard i < rows.count else {
        if mode.usesAtlasLayout && !Self.hostedIndicator {
          let row = coordinator.nativeIndicator ?? CanvasWorkingIndicator(agent: agent)
          row.status = transcript.workingStatus
          coordinator.nativeIndicator = row
          return (row, 28)
        }
        let status = transcript.workingStatus
        if let host = old as? NSHostingView<HostedIndicator> ?? coordinator.indicator,
          host.rootView.agent == agent
        {
          if host.rootView.status != status {
            host.rootView = HostedIndicator(agent: agent, status: status)
          }
          return (host, 28)
        }
        let host = NSHostingView(rootView: HostedIndicator(agent: agent, status: status))
        if !Self.rebuildIndicator {
          host.sizingOptions = []
          coordinator.indicator = host
        }
        return (host, 28)
      }
      if mixed {
        let entry = rows[i]
        var drawn = false
        if case .text(let text) = entry.kind, entry.parentToolUseID == nil {
          drawn = coordinator.prose.isProse(entry.id, text)
        }
        if !drawn {
          let children = groups?.children[entry.id] ?? []
          let inputs = CanvasRowInputs(
            item: .entry(entry), children: children, task: transcript.agentTasks[entry.id],
            childTasks: EntryView.tasks(of: children, in: transcript.agentTasks),
            subagentModel: transcript.subagentModels[entry.id],
            isAsked: asked.contains(entry.id), showsTime: displayTimes,
            startsDay: dayStarts.contains(entry.id))
          return host(ids[i], inputs, width)
        }
      }
      let row = old as? CanvasRow ?? CanvasRow()
      row.openURL = openURL
      row.selection = selection
      row.position = i
      row.copyRoom = mixed ? CopyPlacement.room : 0
      return (
        row,
        row.update(
          rows[i], width: width - row.copyRoom, mode: mode, localFolder: localFolder,
          showsTimes: displayTimes,
          startsDay: dayStarts.contains(rows[i].id))
      )
    } visible: { [weak find, weak view, weak coordinator] ids in
      let visible = ids.filter { $0.hasPrefix("row:") }.map { String($0.dropFirst(4)) }
      find?.visibleRows = visible
      rail?.moved(visible, isLaidOut: !ids.isEmpty)
      if let cursor = coordinator?.promptCursor, !visible.contains(cursor) {
        coordinator?.promptCursor = nil
      }
      guard let view, let coordinator else { return }
      coordinator.nativeIndicator?.inViewport = ids.contains("working")
      coordinator.didTile()
      coordinator.refreshCopy()
      // Too short to show a row under the bar, it keeps the place it had.
      scrollMemory.top = view.isFollowing ? nil : visible.first ?? scrollMemory.top
      position?.moved()
    }
  }
}

extension CanvasTranscript {
  /// The row that shows a call: its own, or the card it sits in when that card is itself a
  /// row. Opens both, as the standard transcript does.
  fileprivate func revealTarget(_ request: RevealRequest, _ coordinator: Coordinator)
    -> RevealRequest?
  {
    guard let entry = transcript.entry(withID: request.callID) else { return nil }
    var calls: Set<String> = [request.callID]
    var target = request
    if let parent = entry.parentToolUseID, let card = transcript.entry(withID: parent),
      card.parentToolUseID == nil, case .tool = card.kind
    {
      calls.insert(parent)
      target.callID = parent
    }
    let revealed = TranscriptReveal(callIDs: calls, at: request.at)
    let actions = coordinator.hosted.actions
    if actions.revealed != revealed { actions.revealed = revealed }
    return target
  }
}

/// The working line, hosted from AppKit: it starts an environment of its own.
struct HostedIndicator: View {
  var agent: AgentKind = .claude
  var status: String?
  var body: some View { WorkingIndicator(agent: agent, status: status).themed() }
}

/// A single, zero-size responder on the document keeps Copy available after eviction.
/// Retain only the message clicked or selected in, never its layout or row.
final class CanvasSelection: NSView, NSUserInterfaceValidations {
  private struct Saved {
    var index: Int
    var entry: Transcript.Entry
    /// Nil once the message has grown past what was drawn when it was clicked.
    var text: String?
    /// In the message's own text. Empty after a click: where Shift-click extends from.
    var range: NSRange
  }
  private weak var session: ProjectSession.ScrollMemory?
  weak var owner: CanvasRow?
  private var saved: Saved?

  func validate(_ rows: [Transcript.Entry], session: ProjectSession.ScrollMemory) {
    defer { self.session = session }
    guard let saved else { return }
    guard self.session === session, rows.indices.contains(saved.index) else { return clear() }
    let entry = rows[saved.index]
    guard entry != saved.entry else { return }
    // A message clicked while it streams stays the one Select All takes.
    guard entry.id == saved.entry.id, saved.range.length == 0 else { return clear() }
    self.saved?.entry = entry
    self.saved?.text = nil
  }

  func clear() {
    saved = nil
    owner?.clearInteraction()
    owner = nil
  }

  func save(_ row: CanvasRow, entry: Transcript.Entry, text: String, range: NSRange) {
    owner = row
    saved = Saved(index: row.position, entry: entry, text: text, range: range)
  }

  /// The selection in this message, or the caret a click left; nil in any other.
  func range(at index: Int, entry: Transcript.Entry) -> NSRange? {
    guard let saved, saved.index == index, saved.entry == entry else { return nil }
    return saved.range
  }

  var selectedText: String? {
    guard let saved, saved.range.length > 0, let text = saved.text else { return nil }
    return (text as NSString).substring(with: saved.range)
  }

  override var acceptsFirstResponder: Bool { true }
  override func resignFirstResponder() -> Bool {
    clear()
    return true
  }

  func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
    switch item.action {
    case #selector(copy(_:)): selectedText != nil
    case #selector(selectAll(_:)): saved != nil
    default: true
    }
  }

  /// The whole of the message last clicked, as in the standard transcript, wherever its row is.
  override func selectAll(_ sender: Any?) {
    guard let entry = saved?.entry else { return }
    let text = saved?.text ?? CanvasRow.bodyText(of: entry)
    let range = NSRange(location: 0, length: (text as NSString).length)
    saved?.text = text
    saved?.range = range
    owner?.show(range, of: entry)
    // A row out of the view tree takes its highlight, and joins it, at the next pass.
    enclosingScrollView?.needsLayout = true
  }

  @objc func copy(_ sender: Any?) {
    guard let selectedText else {
      nextResponder?.tryToPerform(#selector(copy(_:)), with: sender)
      return
    }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(selectedText, forType: .string)
  }
}

final class CanvasRow: AtlasRow, PreparedCanvasRow, NSUserInterfaceValidations {
  private(set) var preparedCost = 0
  /// Kept free at the trailing edge for the copy button, which would otherwise be under the
  /// row: a row mounted after it is above it.
  var copyRoom: CGFloat = 0
  override func hitTest(_ point: NSPoint) -> NSView? {
    if copyRoom > 0, convert(point, from: superview).x > bounds.maxX - copyRoom { return nil }
    return super.hitTest(point)
  }
  /// A press or a menu asked for there reaches a row outside the view tree without `hitTest`.
  private func isCopyRoom(_ event: NSEvent) -> Bool {
    copyRoom > 0 && convert(event.locationInWindow, from: nil).x > bounds.maxX - copyRoom
  }
  private lazy var label = MetalTextView(frame: .zero)
  private var previous: Transcript.Entry?
  private var styled = NSAttributedString()
  /// `styled` with room above it, where it is shorter than its copy button.
  private var raised: NSAttributedString?
  private var blocks: [MarkdownText.RenderedBlock] = []

  var openURL: OpenURLAction?
  weak var selection: CanvasSelection?
  var position = 0
  private var localFolder: URL?
  private var showsPromptTime = false
  private var bodyLength = 0
  private var headingDay: DateInterval?
  private var bodyOffset = 0
  private var bodyText: String {
    if case .prompt(let text) = previous?.kind { return text }
    return styled.string
  }
  private var anchor: Int?
  /// What the press took: nothing for one click, a word for two, a paragraph for three. A drag
  /// goes on by as much.
  private var pressed = NSRange()
  private var clicks = 1
  private var pressedLink: URL?
  private var highlight: Highlight?
  private var selectedRange: NSRange?

  private final class Highlight: NSView {
    var rects: [CGRect] = []
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
      NSColor.selectedTextBackgroundColor.setFill()
      for rect in rects where rect.intersects(dirtyRect) { rect.fill() }
    }
  }

  var selectedText: String? {
    selectedRange.map { (bodyText as NSString).substring(with: $0) }
  }

  var messageText: String? {
    switch previous?.kind {
    case .text(let text), .prompt(let text): CopyText.of(text)
    default: nil
    }
  }

  func link(at point: CGPoint) -> URL? {
    guard let index = textLayout?.characterIndexOfGlyph(at: point), index < styled.length,
      let url = styled.attribute(.link, at: index, effectiveRange: nil) as? URL,
      allowsLink(url)
    else { return nil }
    return url
  }

  /// Any link the standard transcript opens. A runner's file is not this Mac's: `file.swift:12`
  /// reads as a scheme with a dot in it.
  private func allowsLink(_ url: URL) -> Bool {
    if let localFolder, FileLink(url, relativeTo: localFolder) != nil { return true }
    guard let scheme = url.scheme?.lowercased(), scheme != "file", !scheme.contains(".")
    else { return false }
    return (scheme != "https" && scheme != "http") || url.host?.isEmpty == false
  }

  func cursor(at point: CGPoint) -> NSCursor { link(at: point) == nil ? .iBeam : .pointingHand }

  fileprivate func clearInteraction() {
    anchor = nil
    pressedLink = nil
    selectedRange = nil
    highlight?.removeFromSuperview()
    highlight = nil
  }

  override var acceptsFirstResponder: Bool { textLayout != nil }
  override func resignFirstResponder() -> Bool {
    clearInteraction()
    return true
  }

  override func viewWillMove(toSuperview newSuperview: NSView?) {
    if newSuperview == nil {
      if selection?.owner === self { selection?.owner = nil }
      clearInteraction()
    }
    super.viewWillMove(toSuperview: newSuperview)
  }

  func beginSelection(at point: CGPoint, clicks: Int = 1, extending: Bool = false) {
    // A caret outlives edits to its message, which can leave it past the end: markup that
    // closes as a reply streams is drawn no longer.
    let old = (extending ? previous.flatMap { selection?.range(at: position, entry: $0) } : nil)
      .map {
        let start = min($0.location, bodyLength)
        return NSRange(location: start, length: min($0.length, bodyLength - start))
      }
    selection?.clear()
    clearInteraction()
    self.clicks = min(max(clicks, 1), 3)
    guard let index = bodyIndex(at: point) else { return }
    if let old {
      // From the end further from the click, which moves the nearer one.
      let far = abs(index - old.location) < abs(index - NSMaxRange(old))
      anchor = far ? NSMaxRange(old) : old.location
      self.clicks = 1
      pressed = NSRange(location: anchor ?? 0, length: 0)
      return extendSelection(to: point)
    }
    anchor = index
    pressed = unit(at: point) ?? NSRange(location: index, length: 0)
    select(pressed)
    if pressed.length == 0 { pressedLink = link(at: point) }
  }

  private func bodyIndex(at point: CGPoint) -> Int? {
    textLayout.map { min(bodyLength, max(0, $0.characterIndex(at: point) - bodyOffset)) }
  }

  /// The word or paragraph at `point`, for a double or triple click; nil for a single one.
  private func unit(at point: CGPoint) -> NSRange? {
    guard clicks > 1, bodyLength > 0, let caret = bodyIndex(at: point) else { return nil }
    // The character under the pointer, not the caret place nearest to it.
    let glyph = textLayout?.characterIndexOfGlyph(at: point).map { $0 - bodyOffset }
    let index = min(max(glyph ?? caret, 0), bodyLength - 1)
    var range: NSRange
    if clicks == 2 {
      range = styled.doubleClick(at: index + bodyOffset)
      range.location = max(0, range.location - bodyOffset)
    } else {
      range = (bodyText as NSString).paragraphRange(for: NSRange(location: index, length: 0))
    }
    return NSIntersectionRange(range, NSRange(location: 0, length: bodyLength))
  }

  /// An empty range is the caret of a click: remembered, not drawn.
  private func select(_ range: NSRange) {
    if let previous { selection?.save(self, entry: previous, text: bodyText, range: range) }
    if range.length > 0 {
      show(range)
    } else {
      selectedRange = nil
      highlight?.removeFromSuperview()
      highlight = nil
    }
  }

  fileprivate func show(_ range: NSRange, of entry: Transcript.Entry) {
    if previous == entry, range.length > 0 { show(range) }
  }

  /// A message's text as selections count it, without a row of its own on screen.
  fileprivate static func bodyText(of entry: Transcript.Entry) -> String {
    let row = CanvasRow()
    _ = row.update(entry, width: 600, mode: .atlas)
    return row.bodyText
  }

  func extendSelection(to point: CGPoint) {
    guard let anchor, let end = bodyIndex(at: point) else { return }
    if clicks > 1 {
      let range = NSUnionRange(pressed, unit(at: point) ?? pressed)
      if range != selectedRange { select(range) }
      return
    }
    guard end != anchor else {
      select(NSRange(location: anchor, length: 0))
      return
    }
    pressedLink = nil
    let expanded = (bodyText as NSString).rangeOfComposedCharacterSequences(
      for: NSRange(location: min(anchor, end), length: abs(end - anchor)))
    // A final CR can form a single cluster with the clock separator.
    let range = NSIntersectionRange(expanded, NSRange(location: 0, length: bodyLength))
    if range != selectedRange { select(range) }
  }

  private func show(_ range: NSRange) {
    guard let textLayout else { return }
    selectedRange = range
    let view = highlight ?? Highlight()
    view.frame = CGRect(origin: .zero, size: textLayout.size)
    view.rects = textLayout.selectionRects(
      for: NSRange(location: range.location + bodyOffset, length: range.length))
    if highlight == nil {
      addSubview(view)
      highlight = view
    }
    view.needsDisplay = true
  }

  func endSelection(at point: CGPoint) {
    defer {
      pressedLink = nil
      anchor = nil
    }
    if let pressedLink, pressedLink == link(at: point) { openURL?(pressedLink) }
  }

  override func mouseDown(with event: NSEvent) {
    if isCopyRoom(event) { return }
    if let selection, let superview {
      if selection.superview !== superview { superview.addSubview(selection) }
      window?.makeFirstResponder(selection)
    } else {
      window?.makeFirstResponder(self)
    }
    beginSelection(
      at: convert(event.locationInWindow, from: nil), clicks: event.clickCount,
      extending: event.modifierFlags.contains(.shift))
  }
  override func mouseDragged(with event: NSEvent) {
    extendSelection(to: convert(event.locationInWindow, from: nil))
    dragged = event
    guard dragScroll == nil, scrollsDrag(event) else { return }
    // No event comes while the pointer rests past the edge.
    dragScroll = Task { [weak self] in
      while !Task.isCancelled, let self, let event = dragged, anchor != nil, scrollsDrag(event) {
        _ = autoscroll(with: event)
        extendSelection(to: convert(event.locationInWindow, from: nil))
        try? await Task.sleep(for: .milliseconds(33))
      }
      if !Task.isCancelled { self?.dragScroll = nil }
    }
  }

  private var dragged: NSEvent?
  private var dragScroll: Task<Void, Never>?

  /// Past an edge of the pane, with more of this message beyond it. A selection stays in one
  /// message, so scrolling on would only lose its row.
  private func scrollsDrag(_ event: NSEvent) -> Bool {
    guard let clip = enclosingScrollView?.contentView else { return false }
    return Self.scrollsDrag(
      to: clip.convert(event.locationInWindow, from: nil).y, visible: clip.bounds,
      row: clip.convert(bounds, from: self))
  }

  static func scrollsDrag(to y: CGFloat, visible: CGRect, row: CGRect) -> Bool {
    (y < visible.minY && row.minY < visible.minY) || (y > visible.maxY && row.maxY > visible.maxY)
  }

  override func mouseUp(with event: NSEvent) {
    dragScroll?.cancel()
    dragScroll = nil
    dragged = nil
    endSelection(at: convert(event.locationInWindow, from: nil))
  }

  func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
    item.action != #selector(copy(_:)) || selectedRange != nil
  }

  @objc func copy(_ sender: Any?) {
    if let selectedText {
      write(selectedText)
    } else {
      nextResponder?.tryToPerform(#selector(copy(_:)), with: sender)
    }
  }

  @objc fileprivate func copyMessage(_ sender: Any?) {
    if let messageText { write(messageText) }
  }

  private func write(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    if isCopyRoom(event) { return nil }
    let menu = NSMenu()
    menuPoint = convert(event.locationInWindow, from: nil)
    menuLink = link(at: menuPoint)
    if menuLink != nil {
      menu.addItem(withTitle: "Open Link", action: #selector(openMenuLink(_:)), keyEquivalent: "")
        .target = self
      menu.addItem(withTitle: "Copy Link", action: #selector(copyMenuLink(_:)), keyEquivalent: "")
        .target = self
      menu.addItem(.separator())
    }
    if let selectedText {
      menu.addItem(
        withTitle: "Look Up “\(selectedText.prefix(30))\(selectedText.count > 30 ? "…" : "")”",
        action: #selector(lookUp(_:)), keyEquivalent: ""
      ).target = self
      menu.addItem(.separator())
    }
    if selectedRange != nil {
      menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "c").target = self
      // Replies only, as in the standard transcript.
      if let selectedText, case .text = previous?.kind {
        ReplyQuoteRouter.shared.addItem(to: menu, quoting: selectedText, from: self)
      }
      if let selectedText {
        menu.addItem(NSSharingServicePicker(items: [selectedText]).standardShareMenuItem)
      }
    }
    if messageText != nil {
      menu.addItem(withTitle: "Copy Message", action: #selector(copyMessage(_:)), keyEquivalent: "")
        .target = self
    }
    if showsPromptTime, let at = previous?.at {
      if !menu.items.isEmpty { menu.addItem(.separator()) }
      menu.addItem(
        withTitle: at.formatted(date: .complete, time: .standard), action: nil, keyEquivalent: "")
    }
    return menu.items.isEmpty ? nil : menu
  }

  private var menuPoint = CGPoint.zero
  private var menuLink: URL?

  @objc private func openMenuLink(_ sender: Any?) {
    if let menuLink { openURL?(menuLink) }
  }

  @objc private func copyMenuLink(_ sender: Any?) {
    if let menuLink { write(menuLink.absoluteString) }
  }

  @objc private func lookUp(_ sender: Any?) {
    guard let selectedRange else { return }
    let text = (styled.string as NSString).substring(
      with: NSRange(location: selectedRange.location + bodyOffset, length: selectedRange.length))
    showDefinition(for: NSAttributedString(string: text), at: menuPoint)
  }

  /// For Voice Control and Full Keyboard Access, which cannot reach a button shown on hover.
  override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
    guard messageText != nil else { return nil }
    return [
      NSAccessibilityCustomAction(name: String(localized: "Copy message")) { [weak self] in
        self?.copyMessage(nil)
        return self != nil
      }
    ]
  }

  override func exchangeContent(with other: AtlasRow) -> Bool {
    guard let other = other as? CanvasRow, other !== self, anchor == nil, other.anchor == nil,
      subviews.isEmpty, other.subviews.isEmpty
    else { return false }
    exchangeLayout(with: other)
    swap(&previous, &other.previous)
    swap(&position, &other.position)
    swap(&localFolder, &other.localFolder)
    swap(&headingDay, &other.headingDay)
    swap(&bodyOffset, &other.bodyOffset)
    swap(&bodyLength, &other.bodyLength)
    swap(&showsPromptTime, &other.showsPromptTime)
    swap(&openURL, &other.openURL)
    swap(&styled, &other.styled)
    swap(&raised, &other.raised)
    swap(&blocks, &other.blocks)
    swap(&preparedCost, &other.preparedCost)
    setAccessibilityLabel(styled.string)
    other.setAccessibilityLabel(other.styled.string)
    return true
  }

  /// The standard transcript stands a one-line reply at the foot of its copy button's height.
  /// Core Text puts all that a multiple adds above the line, and half of what a minimum does.
  private static func raised(_ text: NSAttributedString, from height: CGFloat)
    -> NSAttributedString
  {
    let raised = NSMutableAttributedString(attributedString: text)
    let all = NSRange(location: 0, length: text.length)
    text.enumerateAttribute(.paragraphStyle, in: all) { value, range, _ in
      let old = value as? NSParagraphStyle ?? .default
      guard let style = old.mutableCopy() as? NSMutableParagraphStyle else { return }
      style.lineHeightMultiple = CopyPlacement.height / height
      raised.addAttribute(.paragraphStyle, value: style, range: range)
    }
    return raised
  }

  /// The standard transcript's sizes: a conversation moves to it for a search, and text that
  /// changed size there would jump.
  static let textSize = NSFont.systemFontSize
  static let codeSize = NSFont.preferredFont(forTextStyle: .callout).pointSize

  func update(
    _ entry: Transcript.Entry, width: CGFloat, mode: CanvasTranscript.Mode, localFolder: URL? = nil,
    showsTimes: Bool = false, startsDay: Bool = false, now: Date? = nil
  ) -> CGFloat {
    if !mode.usesAtlasLayout && label.superview == nil { addSubview(label) }
    var timed = false
    if showsTimes, entry.at != nil, case .prompt = entry.kind { timed = true }
    let headingDate = timed && startsDay ? (now ?? Date.now) : nil
    let changed =
      previous != entry || self.localFolder != localFolder || timed != showsPromptTime
      || (headingDate != nil) != (bodyOffset > 0)
      || (headingDate.map { date in
        guard let headingDay else { return true }
        return date < headingDay.start || date >= headingDay.end
      } ?? false)
    showsPromptTime = timed
    self.localFolder = localFolder
    let reflow = changed || textLayout?.width != width
    let interacting = reflow && (anchor != nil || highlight != nil)
    let oldText = interacting && previous?.id == entry.id ? bodyText : nil
    if changed {
      previous = entry
      switch entry.kind {
      case .prompt(let text):
        styled = NSAttributedString(
          string: text,
          attributes: [
            .font: NSFont.boldSystemFont(ofSize: Self.textSize),
            .foregroundColor: NSColor.labelColor,
          ])
      case .text(let text):
        let parsed = MarkdownBlock.parse(text)
        if parsed.contains(where: {
          switch $0 {
          case .code, .table, .image, .directive, .rule: true
          default: false
          }
        }) {
          let output = NSMutableAttributedString()
          for block in parsed {
            if output.length > 0 { output.append(NSAttributedString(string: "\n")) }
            switch block {
            case .code(_, let code):
              output.append(
                NSAttributedString(
                  string: code,
                  attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: Self.codeSize, weight: .regular),
                    .foregroundColor: NSColor.labelColor,
                  ]))
            case .table, .image, .directive, .rule:
              output.setAttributedString(
                NSAttributedString(
                  string: text,
                  attributes: [
                    .font: NSFont.systemFont(ofSize: Self.textSize),
                    .foregroundColor: NSColor.labelColor,
                  ]))
            default: output.append(MarkdownText.attributedString(for: [block]))
            }
            if output.string == text { break }
          }
          styled = output
        } else {
          styled =
            MarkdownText.attributedString(
              for: parsed, stripFileLinks: false, folder: nil,
              reusing: &blocks
            ).string
        }
      default: break
      }
      if mode.usesAtlasLayout {
        var linked: NSMutableAttributedString?
        styled.enumerateAttribute(.link, in: NSRange(location: 0, length: styled.length)) {
          value, range, _ in
          guard let url = value as? URL, allowsLink(url) else { return }
          if linked == nil { linked = NSMutableAttributedString(attributedString: styled) }
          linked?.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: range)
        }
        if let linked { styled = linked }
      }
      headingDay = nil
      bodyOffset = 0
      bodyLength = styled.length
      if timed, let at = entry.at {
        let prompt = NSMutableAttributedString(attributedString: styled)
        if let headingDate {
          headingDay = Calendar.current.dateInterval(of: .day, for: headingDate)
          let paragraph = NSMutableParagraphStyle()
          paragraph.alignment = .center
          paragraph.paragraphSpacing = 8
          let heading = NSAttributedString(
            string: MessageTime.day(at, now: headingDate) + "\n",
            attributes: [
              .font: NSFont.systemFont(ofSize: 11, weight: .medium),
              .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
            ])
          bodyOffset = heading.length
          prompt.insert(heading, at: 0)
        }
        prompt.append(
          NSAttributedString(
            string: "\n" + MessageTime.clock(at, launch: ScreenshotMode.fixedNow),
            attributes: [
              .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        styled = prompt
      }
      // Bound the retained text, layout and backing store. Per-row Metal owns
      // additional drawable resources and deliberately stays out of this cache.
      preparedCost = mode == .metal ? 0 : 4096 + styled.length * 128
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      setAccessibilityLabel(styled.string)
    }
    if mode.usesAtlasLayout {
      if reflow { raised = nil }
      var height = configureAtlas(raised ?? styled, width: width)
      if reflow, mode == .mixed, height > 0, height < CopyPlacement.height {
        let text = Self.raised(styled, from: height)
        raised = text
        height = configureAtlas(text, width: width)
      }
      if interacting {
        let end = selectedRange.map { NSMaxRange($0) } ?? anchor ?? 0
        // A closing Markdown delimiter can rewrite earlier glyphs. Compare exact UTF-16
        // offsets, including the boundary where a newly appended combining mark can join.
        if let oldText, end <= bodyLength,
          oldText.utf16.prefix(end).elementsEqual(bodyText.utf16.prefix(end)),
          end == 0 || end == bodyLength
            || NSMaxRange((bodyText as NSString).rangeOfComposedCharacterSequence(at: end - 1))
              == end
        {
          if let selectedRange {
            selection?.save(self, entry: entry, text: bodyText, range: selectedRange)
            show(selectedRange)
          }
        } else {
          if selection?.owner === self { selection?.clear() }
          clearInteraction()
        }
      }
      if highlight == nil, let selection, let range = selection.range(at: position, entry: entry),
        range.length > 0
      {
        selection.owner = self
        show(range)
      }
      return height
    }
    if mode == .cpu { label.forceCPU = true }
    return label.configure(styled, width: width)
  }
}

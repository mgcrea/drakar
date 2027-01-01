#if os(macOS)
import AppKit
import RenderKitList

/// Only opt in for rows whose measure closure validates content and width on reuse.
/// Cost is an estimate in bytes. Zero opts out (for example rows with GPU textures).
@MainActor public protocol PreparedCanvasRow: AnyObject {
  var preparedCost: Int { get }
}

private final class Document: NSView {
  override var isFlipped: Bool { true }
  weak var canvas: CanvasScrollView?

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { CanvasScrollView.takesFirstMouse }

  private var pressed: NSView?

  /// A row kept out of the view tree joins it when a click or a menu needs it. AppKit found
  /// the document under the pointer, so it sends the rest of this press here too.
  private func press(_ event: NSEvent) -> NSView? {
    pressed = canvas?.attachRow(at: convert(event.locationInWindow, from: nil))
    return pressed
  }

  override func mouseDown(with event: NSEvent) {
    if let row = press(event) { row.mouseDown(with: event) } else { super.mouseDown(with: event) }
  }
  override func mouseDragged(with event: NSEvent) {
    if let pressed { pressed.mouseDragged(with: event) } else { super.mouseDragged(with: event) }
  }
  override func mouseUp(with event: NSEvent) {
    defer { pressed = nil }
    if let pressed { pressed.mouseUp(with: event) } else { super.mouseUp(with: event) }
  }
  /// A scroll view inside a hosted row (a strip of images) keeps the moves of its own axis and
  /// hands on the rest, but only to a responder that says it wants them. Without this, a scroll
  /// stops dead wherever the pointer is over one.
  override func wantsForwardedScrollEvents(for axis: NSEvent.GestureAxis) -> Bool {
    axis == .vertical
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    let row = canvas?.attachRow(at: convert(event.locationInWindow, from: nil))
    return row?.menu(for: event) ?? super.menu(for: event)
  }

  override func accessibilityChildren() -> [Any]? {
    canvas?.attachRowsForAccessibility()
    // Rows join in the order they were needed. Read them from top to bottom.
    func top(_ child: Any) -> CGFloat { (child as? NSView)?.frame.minY ?? 0 }
    return super.accessibilityChildren()?.sorted { top($0) < top($1) }
  }

  override func accessibilityHitTest(_ point: NSPoint) -> Any? {
    canvas?.attachRowsForAccessibility()
    return super.accessibilityHitTest(point)
  }
}

// A trackpad gesture includes its momentum tail. Phase-less mice get a
// new budget after an idle gap. Only actual vertical movement spends it.
struct ScrollStart {
  private var last: TimeInterval?
  private var remaining = 0

  mutating func take(
    at time: TimeInterval, phase: NSEvent.Phase, momentum: NSEvent.Phase,
    moved: Bool
  ) -> Bool {
    guard momentum.isEmpty else {
      remaining = 0
      last = time
      return false
    }
    if phase.contains(.began) || (phase.isEmpty && (last.map { time - $0 > 0.15 } ?? true)) {
      remaining = 2
    }
    last = time
    if !phase.intersection([.ended, .cancelled]).isEmpty { remaining = 0 }
    guard moved, remaining > 0 else { return false }
    remaining -= 1
    return true
  }
}

/// Owns geometry and mounted views. The client supplies content only for the viewport
/// and a small margin. IDs must be unique.
public class CanvasScrollView: NSScrollView {
  /// The row at an index, at a width, given the view that showed it before if one is left.
  /// Returns its view and height, finite and without the spacing.
  public typealias Measure = (Int, CGFloat, NSView?) -> (NSView, CGFloat)
  private var surface: AtlasSurface?

  /// Draw row text into retained strips (CALayers holding CGImages, placed in the document)
  /// instead of the Metal overlay. Set before `apply`; changing it later switches on the next
  /// tile pass and drops the other path's content.
  public var usesRetainedStrips = false {
    didSet { if oldValue != usesRetainedStrips { needsLayout = true } }
  }
  /// Set before apply. The selected row stays on the atlas until it settles.
  /// Only used with retained strips. The row still participates in normal layout.
  public var liveAtlasID: String?
  private var liveCounts: CanvasFrameCounts?
  public var liveSubmissions: Int { liveCounts?.submitted ?? 0 }

  /// Keep one counter across overlay removal and recreation during a stream.
  public func beginLiveMeasurement() -> CanvasFrameCounts {
    let counts = CanvasFrameCounts()
    liveCounts = counts
    if liveAtlasID != nil { surface?.frameCounts = counts }
    return counts
  }

  public func endLiveMeasurement() {
    if surface?.frameCounts === liveCounts { surface?.frameCounts = nil }
    liveCounts = nil
  }

  /// Strips drawn since this view was made.
  public var retainedDraws: Int { retained?.draws ?? 0 }
  /// Strips put on a layer from the cache rather than drawn, since this view was made.
  /// A strip that stays on its layer from one pass to the next counts neither.
  public var retainedHits: Int { retained?.hits ?? 0 }
  /// Bytes of strip images held now, on screen and cached.
  public var retainedBytes: Int { retained?.bytes ?? 0 }
  private var retained: RetainedSurface?
  /// Images kept past those on screen. On-screen strips are never evicted.
  private static let retainedBudget = 8 * 1024 * 1024
  /// Strips are drawn once one within `retainedNeed` of the viewport is missing, and then
  /// every strip within `retainedMargin` is drawn, among the rows already mounted (160 pt).
  private static let retainedNeed: CGFloat = 64
  private static let retainedMargin: CGFloat = 320

  private func retainedHost() -> RetainedSurface {
    let host = retained ?? RetainedSurface(budget: Self.retainedBudget)
    if retained == nil {
      retained = host
      host.onInvalidate = { [weak self] in self?.needsLayout = true }
    }
    if host.superview !== page { page.addSubview(host, positioned: .above, relativeTo: nil) }
    return host
  }

  public func beginFrameCount() -> CanvasFrameCounts? {
    guard Self.benchmarking, let surface, !surface.cpu else { return nil }
    let counts = CanvasFrameCounts()
    surface.frameCounts = counts
    return counts
  }

  /// Exercise the ordinary update path while AppKit is suppressing display callbacks.
  public func benchmarkOccludedUpdate() -> Bool {
    guard Self.benchmarking, let surface, let window,
      !window.occlusionState.contains(.visible), !surface.cpu
    else { return false }
    surface.updateLayer()
    return surface.suspended && !surface.cpu
  }

  // AppKit checks for a scrollWheel override when deciding responsive scrolling
  // eligibility. Keep the ordinary view class untouched unless explicitly enabled.
  public static func make(acceleratingStart: Bool) -> CanvasScrollView {
    if variant == "wheelLazy" { return LazyScrollView(frame: .zero) }
    return acceleratingStart ? EarlyScrollView(frame: .zero) : CanvasScrollView(frame: .zero)
  }

  private var scrollStart = ScrollStart()
  public private(set) var benchmarkStartTicks: [Int] = []

  fileprivate func notePhase(_ event: NSEvent) {
    pendingWheel = nil
    _ = scrollStart.take(
      at: event.timestamp, phase: event.phase, momentum: event.momentumPhase, moved: false)
  }

  fileprivate var pendingWheel:
    (
      time: TimeInterval, phase: NSEvent.Phase,
      momentum: NSEvent.Phase, y: CGFloat, delta: CGFloat, deadline: CFTimeInterval
    )?

  // AppKit may move the clip after scrollWheel returns. Consume the event
  // once after tileRows finishes, before AppKit coalesces the next move.
  private func scheduleStartIfNeeded() {
    guard let event = pendingWheel, event.y != contentView.bounds.minY else { return }
    pendingWheel = nil
    guard (contentView.bounds.minY - event.y) * event.delta < 0,
      CACurrentMediaTime() <= event.deadline,
      scrollStart.take(at: event.time, phase: event.phase, momentum: event.momentum, moved: true)
    else { return }
    displayScrollStart()
  }

  private func displayScrollStart() {
    guard !usesRetainedStrips, !busy, let surface, !surface.cpu, !surface.suspended,
      !surface.isHiddenOrHasHiddenAncestor, window?.occlusionState.contains(.visible) == true
    else { return }
    if Self.benchmarking, let counts = surface.frameCounts {
      benchmarkStartTicks.append(counts.tick)
    }
    surface.displayIfNeeded()
    CATransaction.flush()
  }

  /// Called after the clip and its scroller have both moved, outside layout.
  public func benchmarkScrollBoundary(display: Bool, flush: Bool) -> (display: Int, flush: Int)? {
    guard Self.benchmarking, let surface, let counts = surface.frameCounts else { return nil }
    let before = counts.submitted
    if display { surface.displayIfNeeded() }
    let middle = counts.submitted
    if flush { CATransaction.flush() }
    return (middle - before, counts.submitted - middle)
  }

  /// A replaced viewport would silently truncate a whole-surface sample.
  public func isCountingFrames(_ counts: CanvasFrameCounts) -> Bool {
    surface?.frameCounts === counts
  }

  public func reportWheelProbe() {
    if Self.benchmarking { surface?.reportWheelProbe() }
  }

  public func endFrameCount() {
    surface?.frameCounts = nil
  }

  /// Configure before the first apply. Keep room for controls outside the text.
  public var horizontalMargin: CGFloat = 16
  /// Rows are centered past this width. Configure before the first apply, as the two below.
  public var maximumRowWidth: CGFloat = 928
  /// Between a row and the next.
  public var rowSpacing: CGFloat = 14
  /// Over the first row and under the last.
  public var verticalMargin: CGFloat = 16

  /// Room over the first row, for a bar floating at the top. A jump stops below it.
  public var topInset: CGFloat = 0 {
    didSet { if topInset != oldValue { needsLayout = true } }
  }
  /// Where the first row starts.
  private var top: CGFloat { verticalMargin + topInset }

  /// The rows laid out now, for a benchmark to name what a slow frame mounted.
  public var mountedIDs: Set<String> { Set(mounted.keys.map { ids[$0] }) }

  /// The space under a row counts as that row's, as it does for `visible`. Check the view's
  /// frame where that matters.
  public func mountedRow(atDocumentY y: CGFloat) -> NSView? {
    guard let i = index.index(at: y - top) else { return nil }
    return mounted[i]
  }

  private let page = Document()
  private var index = ListIndex<String>()
  private var ids: [String] = []
  private var mounted: [Int: NSView] = [:]
  private var recent: [(id: String, view: NSView, cost: Int)] = []
  private var retainedCost = 0
  private let budget = 4 * 1024 * 1024

  private func recycle(_ i: Int) {
    guard let view = mounted.removeValue(forKey: i) else { return }
    release(view, id: ids[i])
  }

  private func release(_ view: NSView, id: String) {
    view.removeFromSuperview()
    guard !Self.baseline, let cost = (view as? PreparedCanvasRow)?.preparedCost, cost > 0,
      cost <= budget
    else { return }
    while recent.count >= 48 || retainedCost + cost > budget {
      retainedCost -= recent.removeFirst().cost
    }
    recent.append((id, view, cost))
    retainedCost += cost
  }

  private func take(_ id: String) -> NSView? {
    guard let slot = recent.firstIndex(where: { $0.id == id }) else { return nil }
    let item = recent.remove(at: slot)
    retainedCost -= item.cost
    return item.view
  }

  private var measure: Measure?
  private var visible: (([String]) -> Void)?
  private var pendingJump: String?
  private var busy = false
  private var lastWidth: CGFloat = 0

  public override init(frame: NSRect) {
    super.init(frame: frame)
    drawsBackground = false
    hasVerticalScroller = true
    automaticallyAdjustsContentInsets = false
    documentView = page
    page.canvas = self
    contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(
      self, selector: #selector(clipMoved),
      name: NSView.boundsDidChangeNotification, object: contentView)
    NotificationCenter.default.addObserver(
      self, selector: #selector(beganLiveScroll),
      name: NSScrollView.willStartLiveScrollNotification, object: self)
    NotificationCenter.default.addObserver(
      self, selector: #selector(endedLiveScroll),
      name: NSScrollView.didEndLiveScrollNotification, object: self)
  }

  /// For a copy of the app driven from behind the person's, whose window is never key: a press
  /// in it selects rather than only bringing the window forward.
  public static var takesFirstMouse = false

  required init?(coder: NSCoder) { nil }

  public func apply(
    ids next: [String], jump: String?, measure: @escaping Measure,
    visible: @escaping ([String]) -> Void
  ) {
    self.measure = measure
    self.visible = visible
    dropEvictedHead(next)
    var known: [String: CGFloat] = [:]
    var reading: (row: String, inset: CGFloat)?
    if next.count < ids.count || !next.starts(with: ids) {
      let prefix = zip(ids, next).prefix { $0 == $1 }.count
      if jump == nil, !isFollowing { reading = survivor(of: next, past: prefix) }
      for i in prefix..<index.count {
        known[ids[i]] = index.offset(of: i + 1) - index.offset(of: i)
      }
      for i in mounted.keys where i >= prefix {
        mounted.removeValue(forKey: i)?.removeFromSuperview()
      }
      for view in prepared.values { view.removeFromSuperview() }
      prepared.removeAll()
      recent.removeAll { item in
        if let position = index.index(of: item.id), position < prefix { return false }
        retainedCost -= item.cost
        return true
      }
      index.truncate(to: prefix)
    }
    ids = next
    for id in ids.dropFirst(index.count) { index.append(id: id, height: known[id] ?? 128) }
    if let reading, let i = index.index(of: reading.row) {
      moveClip(to: index.offset(of: i) + top + reading.inset)
    }
    if let jump {
      pendingWheel = nil
      pendingJump = jump
    }
    refresh()
  }

  /// A bounded log loses its oldest rows as it grows. The others keep their views and heights,
  /// and what is being read stays where it is.
  private func dropEvictedHead(_ next: [String]) {
    guard let first = next.first, let evicted = index.index(of: first), evicted > 0,
      next.starts(with: ids[evicted...])
    else { return }
    let gone = Set(ids[..<evicted])
    let above = index.offset(of: evicted)
    var kept: [Int: NSView] = [:]
    for (i, view) in mounted {
      if i < evicted { view.removeFromSuperview() } else { kept[i - evicted] = view }
    }
    mounted = kept
    for id in gone { prepared.removeValue(forKey: id)?.removeFromSuperview() }
    recent.removeAll { item in
      guard gone.contains(item.id) else { return false }
      retainedCost -= item.cost
      return true
    }
    index.removeFirst(evicted)
    ids.removeFirst(evicted)
    // Everything below moved up by as much.
    moveClip(to: contentView.bounds.minY - above)
  }

  /// The first row in sight that `next` still has, when a row before it came or went. Rows
  /// before `prefix` don't move, so what is read there needs nothing.
  private func survivor(of next: [String], past prefix: Int) -> (row: String, inset: CGFloat)? {
    let clip = contentView.bounds
    guard let first = index.index(at: max(0, clip.minY - top)), first >= prefix else { return nil }
    let listed = Set(next)
    for i in first..<index.count where index.offset(of: i) + top < clip.maxY {
      if listed.contains(ids[i]) { return (ids[i], clip.minY - index.offset(of: i) - top) }
    }
    return nil
  }

  /// Follow the content where it went. Nobody scrolled: `busy` keeps this from being read as a
  /// move, and the tile pass that comes next corrects a place past either end.
  private func moveClip(to y: CGFloat) {
    let old = contentView.bounds.minY
    // Pulled past the top, it springs back by itself.
    let next = old < 0 ? old : max(0, y)
    guard next != old else { return }
    let wasBusy = busy
    busy = true
    contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: next))
    // The page may keep its height, and nothing else would move the scroller.
    reflectScrolledClipView(contentView)
    busy = wasBusy
    pendingWheel?.y += next - old
  }

  /// Navigate the installed snapshot synchronously. Missing rows use the normal reveal path.
  @discardableResult
  public func jump(to id: String) -> Bool {
    guard !busy, measure != nil, !contentView.bounds.isEmpty, index.index(of: id) != nil else {
      return false
    }
    pendingWheel = nil
    tileRows(jump: id)
    surface?.markJumpForReuse()
    // Benchmark only. Avoid forcing display during layout or sustained key repeat.
    if Self.benchmarking, ["flush", "whole", "eager", "split"].contains(Self.variant ?? ""),
      let surface, let window, window.occlusionState.contains(.visible)
    {
      let now = CACurrentMediaTime()
      if now - lastJump > 0.080 {
        if Self.variant == "whole" { window.displayIfNeeded() }
        if Self.variant == "split" {
          surface.benchmarkSubmit()
        } else if Self.variant == "eager" {
          surface.benchmarkEagerDisplay()
        } else {
          surface.displayIfNeeded()
          CATransaction.flush()
        }
      }
      lastJump = now
    }
    return true
  }

  private var lastJump: CFTimeInterval = 0
  private static let variant =
    benchmarking ? ScrollBenchmark["PRESENT"] : nil

  // Keep the text surface stationary above the clip view outside the placement benchmark.
  private static let directional = [
    "wheelDirectional", "wheelEdge", "wheelQuiet",
    "wheelUnchecked", "wheelBare", "wheelLazy", "wheelCovered", "wheelFlat",
  ].contains(variant ?? "")
  private static let overscan = directional || variant == "wheelOverscan"
  private static let moving = variant == "moving"

  /// Draw past the viewport into a surface that scrolls with the document, further ahead than
  /// behind, and answer clip moves inside it without tiling. Set before the first `apply`.
  /// Retained strips place their own live row and ignore it.
  public var drawsAhead = CanvasScrollView.skipsCoveredMoves
  private var overscans: Bool { !usesRetainedStrips && (drawsAhead || Self.overscan) }
  private var leads: Bool { drawsAhead || Self.directional }
  private var fixesOverlay: Bool { !Self.moving && !overscans }

  public var benchmarkOverscanCovered: Bool {
    // The layer must really have moved: the offset alone would count a scroll nobody saw.
    guard overscans, let surface, surface.superview === page,
      abs((page.layer?.transform.m42 ?? 0) + layerOffset) < 0.01
    else { return false }
    return surface.frame.contains(contentView.bounds.offsetBy(dx: 0, dy: layerOffset))
  }

  /// Benchmark only: how far the document layer has moved past the clip's bounds.
  public fileprivate(set) var layerOffset: CGFloat = 0
  /// Clip synchronizations since this view was made. Zero outside the lazy variant.
  public fileprivate(set) var benchmarkClipSyncs = 0

  /// Move the drawn document without telling AppKit, as long as cached pixels cover the
  /// clip. Returns false when the clip has to move for real.
  func moveLayer(by delta: CGFloat) -> Bool {
    guard let surface, surface.superview === page, let layer = page.layer else { return false }
    let limit = max(0, page.frame.height - contentView.bounds.height)
    let offset = layerOffset + delta
    let target = contentView.bounds.offsetBy(dx: 0, dy: offset)
    guard target.minY >= 0, target.minY <= limit, surface.frame.contains(target) else {
      return false
    }
    layerOffset = offset
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.transform = CATransform3DMakeTranslation(0, -offset, 0)
    CATransaction.commit()
    return true
  }

  fileprivate func synchronizeClip(adding delta: CGFloat) {
    let limit = max(0, page.frame.height - contentView.bounds.height)
    let y = min(limit, max(0, contentView.bounds.minY + layerOffset + delta))
    layerOffset = 0
    benchmarkClipSyncs += 1
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    page.layer?.transform = CATransform3DIdentity
    CATransaction.commit()
    contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: y))
    reflectScrolledClipView(contentView)
  }

  // At most 128 pt behind the clip, inside the 160 pt mounted range.
  static func overscanFrame(
    clip: CGRect, previous: CGRect, directional: Bool = false, scale: CGFloat = 2
  ) -> CGRect {
    let expanded = clip.insetBy(dx: 0, dy: -64)
    guard previous.size == expanded.size, aligned(previous, to: clip, scale: scale) else {
      return expanded
    }
    if previous.contains(clip) { return previous }
    guard directional, previous.intersects(clip) else { return expanded }
    // Preserve 16 points for reversals and put 112 ahead of the clip.
    return expanded.offsetBy(dx: 0, dy: clip.midY > previous.midY ? 48 : -48)
  }

  /// Drawn glyphs stay sharp only a whole number of pixels away from the clip. AppKit snaps
  /// a wheel or trackpad move to pixels, but keeps the fraction of a programmatic scroll.
  static func aligned(_ frame: CGRect, to clip: CGRect, scale: CGFloat) -> Bool {
    let pixels = (clip.minY - frame.minY) * scale
    return abs(pixels - pixels.rounded()) < 0.01
  }

  private var pixelScale: CGFloat { window?.backingScaleFactor ?? 2 }

  public static let baseline =
    benchmarking && ScrollBenchmark["JUMP_BASELINE"] == "1"
  public var benchmarkPresentation: CFTimeInterval { surface?.lastJumpPresentation ?? 0 }
  public var benchmarkRequestTime: CFTimeInterval?
  private static let benchmarking = ScrollBenchmark["BENCH"] != nil

  private func dropRetained() {
    guard let retained, retained.superview != nil else { return }
    retained.clear()
    retained.removeFromSuperview()
  }

  public override func layout() {
    super.layout()
    refresh()
  }

  /// Keep text rows out of the view tree until something needs one, which spares AppKit
  /// walking them on every scroll tick. The surface draws their text either way. Only with
  /// `drawsAhead`. Set before the first `apply`.
  public var detachesRows = CanvasScrollView.flat
  private var accessibilityAsked = false
  private var keepsRowsDetached: Bool { detachesRows && overscans && !accessibilityAsked }

  /// The rows around the viewport, top to bottom, in the view tree or not.
  var mountedRows: [AtlasRow] {
    mounted.sorted { $0.key < $1.key }.compactMap { $0.value as? AtlasRow }
  }

  private func attach(_ view: NSView) {
    if let host = retained, host.superview === page {
      // Rows stay under the retained strips.
      page.addSubview(view, positioned: .below, relativeTo: host)
    } else if let surface, surface.superview === page {
      // A row draws its selection highlight. Text goes over it.
      page.addSubview(view, positioned: .below, relativeTo: surface)
    } else {
      page.addSubview(view)
    }
  }

  fileprivate func attachRow(at point: NSPoint) -> NSView? {
    guard keepsRowsDetached, !busy,
      let row = mountedRow(atDocumentY: point.y) as? AtlasRow, row.superview == nil,
      row.frame.contains(point)
    else { return nil }
    attach(row)
    return row
  }

  /// Something reads the window through accessibility. Rows are ordinary views from now on.
  fileprivate func attachRowsForAccessibility() {
    guard keepsRowsDetached else { return }
    accessibilityAsked = true
    needsLayout = true
    // Asked during a tile pass, the next one attaches them.
    guard !busy else { return }
    for row in mountedRows where row.superview == nil { attach(row) }
  }

  /// Called with the window the view is in now, nil when it is in none.
  public var windowChanged: ((NSWindow?) -> Void)?

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    windowChanged?(window)
  }

  /// Lets the text surface's drawables go, about 70 MB for a large pane, while its window is
  /// one nobody sees. Does nothing while it can be seen. Out of any window it happens by
  /// itself, after two seconds. A view in a window that is a hidden tab has to be told, and
  /// told again with `drawBeforeShown()` in the turn its tab is selected, or it shows an
  /// empty frame first. Leave a window that is merely covered alone: AppKit says it is
  /// visible once some of it already is.
  public func releaseDrawables() {
    surface?.releaseDrawables()
  }

  /// Draws what `releaseDrawables()` let go before the window counts as visible.
  public func drawBeforeShown() {
    layoutSubtreeIfNeeded()
    surface?.drawBeforeShown()
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    // A detached row inherits nothing. `tileRows` hands it the new appearance.
    if keepsRowsDetached { needsLayout = true }
  }

  public override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    // Pixels that lined up at the old scale may fall between pixels at the new one.
    if overscans { needsLayout = true }
  }

  @objc private func refresh() {
    // A follow or height correction inside tileRows is not user input.
    let moved = pendingWheel.map { $0.y != contentView.bounds.minY } ?? false
    tileRows(jump: pendingJump)
    if moved && !busy { scheduleStartIfNeeded() }
  }

  /// Whether new output scrolls into view. Leaving the end stops it and coming back resumes
  /// it; a jump stops it even when it lands at the end. Kept rather than read off the clip,
  /// which a shorter viewport leaves above the end without anyone having scrolled.
  public private(set) var isFollowing = true
  /// Whether the canvas opens at its end and follows it, as a conversation does. Off, it opens
  /// at the first row and new rows never move it. Set before the first apply.
  public var followsEnd = true {
    didSet { if !followsEnd { isFollowing = false } }
  }
  /// Near enough to the end to count as there once a scroll rests, as in the standard view.
  public static let restingDistance: CGFloat = 40
  public var isNearEnd: Bool {
    contentView.bounds.maxY >= page.frame.height - Self.restingDistance
  }
  private var isLiveScrolling = false
  private var lastClip = CGRect.zero

  public func followEnd() {
    pendingWheel = nil
    pendingJump = nil
    isFollowing = true
    tileRows(jump: nil)
    if !followsEnd { isFollowing = false }
  }

  private func noteMove() {
    let clip = contentView.bounds
    defer { lastClip = clip }
    // A resize moves the clip too, and nobody asked to leave the end.
    guard !busy, clip.size == tiledSize else { return }
    if clip.minY != lastClip.minY {
      headsDown = clip.minY > lastClip.minY
      // Still waiting for its row: the reader has gone elsewhere since.
      pendingJump = nil
    }
    if clip.maxY >= page.frame.height - 2 {
      isFollowing = followsEnd
    } else if clip.minY < lastClip.minY {
      isFollowing = false
    } else if clip.minY > lastClip.minY, !isLiveScrolling, isNearEnd {
      isFollowing = followsEnd
    }
  }

  @objc private func beganLiveScroll() { isLiveScrolling = true }

  @objc private func endedLiveScroll() {
    isLiveScrolling = false
    // Leaving the end already stopped it. Output that arrived during the scroll was held back,
    // and may have put the end further away than the reader ever went.
    if isNearEnd { isFollowing = followsEnd }
    if isFollowing { needsLayout = true }
  }

  @objc private func clipMoved() {
    noteMove()
    let moved = pendingWheel.map { $0.y != contentView.bounds.minY } ?? false
    guard drawsAhead, moveWithinDrawnRows() else { return refresh() }
    if moved { scheduleStartIfNeeded() }
  }

  private static let skipsCoveredMoves =
    variant == "wheelCovered" || variant == "fixed-ahead" || flat
  private static let flat = variant == "wheelFlat" || variant == "fixed-detached"
  private var tiledSize = NSSize.zero
  /// What the last tile pass drew ahead to. The surface's frame while it shows text; it
  /// still counts where only client views are in sight and there is no text to draw.
  private var drawn = CGRect.zero

  /// A clip that moved inside the drawn overscan needs no measuring, mounting or drawing:
  /// every row the surface shows was mounted when it was drawn. Content, width and height
  /// changes come through `apply` and `layout`, which always tile.
  private func moveWithinDrawnRows() -> Bool {
    let clip = contentView.bounds
    // Past either end, tiling puts the clip back.
    guard overscans, !busy, pendingJump == nil, clip.minY >= 0, clip.maxY <= page.frame.height,
      clip.size == tiledSize,
      surface.map({ $0.superview === page }) ?? true, drawn.contains(clip),
      Self.aligned(drawn, to: clip, scale: pixelScale)
    else { return false }
    coveredMoves += 1
    notifyVisible(clip)
    if spreadsMounts { prepareRow() }
    return true
  }

  /// Mount rows the client draws itself one at a time, on the moves that need nothing else,
  /// rather than all those of the next tile pass in one frame.
  public var spreadsMounts = false
  /// Rows past the mounted ones, by ID: in the tree and measured, out of sight, and not yet in
  /// the index. A height learned above the viewport moves everything, which takes a tile pass.
  private var prepared: [String: NSView] = [:]
  /// A prepared row that took this long to measure, in seconds, goes into the tree on the next
  /// move instead of this one: its layout there takes about as long again.
  public var splitsMountsOver: Double = 0.002
  /// Measured, and waiting to go into the tree.
  private var unattached: String?
  private var headsDown = true
  private static let preparedLimit = 4
  public var preparedIDs: Set<String> { Set(prepared.keys) }

  private func prepareRow() {
    if let id = unattached {
      unattached = nil
      if let view = prepared[id], view.superview !== page {
        busy = true
        defer { busy = false }
        return attach(view)
      }
    }
    guard let measure, lastWidth > 0,
      let edge = headsDown ? mounted.keys.max() : mounted.keys.min()
    else { return }
    let step = headsDown ? 1 : -1
    let next = (1...Self.preparedLimit).map { edge + step * $0 }
      .first { !ids.indices.contains($0) || prepared[ids[$0]] == nil }
    guard let next, ids.indices.contains(next) else { return }
    busy = true
    defer { busy = false }
    let reused = take(ids[next])
    if keepsRowsDetached, let row = reused as? AtlasRow { row.appearance = effectiveAppearance }
    let start = CACurrentMediaTime()
    let (view, height) = measure(next, lastWidth, reused)
    let isSlow = CACurrentMediaTime() - start > splitsMountsOver
    if reused !== view { reused?.removeFromSuperview() }
    view.frame.size = NSSize(width: lastWidth, height: max(1, ceil(height)))
    prepared[ids[next]] = view
    placePrepared()
    if let row = view as? AtlasRow, keepsRowsDetached {
      if row.appearance !== effectiveAppearance { row.appearance = effectiveAppearance }
    } else if view.superview !== page {
      if isSlow { unattached = ids[next] } else { attach(view) }
    }
  }

  /// Stack the prepared rows by their own heights from the mounted ones outward, which keeps
  /// them past the 160 pt mounted around the viewport whatever the rows between have grown to.
  /// By the index's estimates, a row could land on screen over a taller one. One with a gap
  /// before it has no known place, and goes.
  private func placePrepared() {
    guard !prepared.isEmpty else { return }
    var kept = Set<String>()
    let x = floor((contentView.bounds.width - lastWidth) / 2)
    if let last = mounted.keys.max() {
      var y = index.offset(of: last + 1) + top
      for i in (last + 1)..<(last + 1 + Self.preparedLimit) {
        guard ids.indices.contains(i), let view = prepared[ids[i]] else { break }
        view.setFrameOrigin(NSPoint(x: x, y: y))
        y += view.frame.height + rowSpacing
        kept.insert(ids[i])
      }
    }
    if let first = mounted.keys.min() {
      var y = index.offset(of: first) + top
      for i in (first - Self.preparedLimit..<first).reversed() {
        guard ids.indices.contains(i), let view = prepared[ids[i]] else { break }
        y -= view.frame.height + rowSpacing
        view.setFrameOrigin(NSPoint(x: x, y: y))
        kept.insert(ids[i])
      }
    }
    dropPrepared { !kept.contains($0) }
  }

  private func dropPrepared(where drops: (String) -> Bool = { _ in true }) {
    for (id, view) in prepared where drops(id) {
      prepared.removeValue(forKey: id)
      release(view, id: id)
    }
  }

  /// Made for the first row that asks about the pointer.
  private var hoverTracker: HoverTracker?
  var hover: HoverTracker {
    if let hoverTracker { return hoverTracker }
    let made = HoverTracker(self)
    hoverTracker = made
    return made
  }

  /// Clip moves answered without tiling since this view was made. Benchmark evidence.
  public private(set) var coveredMoves = 0

  private func notifyVisible(_ clip: CGRect) {
    hoverTracker?.rowsMoved()
    // Measure the entire visibility pipeline, including range lookup and ID mapping.
    let sample =
      Self.benchmarking && Self.directional && CanvasFrameCounts.profileCPU
      ? surface?.frameCounts : nil
    let before = sample == nil ? 0 : clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    // Shorter than the room over the first row, the view shows none.
    let from = clip.minY - verticalMargin
    let to = clip.maxY - top
    visible?(to > from ? index.range(in: from..<to).map { ids[$0] } : [])
    if let sample {
      sample.visibleNS += clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - before
      sample.visibleCalls += 1
    }
  }

  private func tileRows(jump: String?) {
    let rect = contentView.bounds
    guard !busy, let measure, rect.width > 0, rect.height > 0 else { return }
    busy = true
    let sample = Self.directional ? surface?.frameCounts : nil
    let startCPU = sample == nil ? 0 : clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    defer {
      if let sample {
        sample.tileNS += clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - startCPU
        sample.tileCalls += 1
      }
      busy = false
      hoverTracker?.rowsMoved()
    }
    let target = jump.flatMap { index.index(of: $0) }
    let start =
      target != nil && Self.benchmarking ? (benchmarkRequestTime ?? CACurrentMediaTime()) : nil
    if target != nil { benchmarkRequestTime = nil }
    if target != nil { pendingJump = nil }
    if target != nil { isFollowing = false }
    let follow = target == nil && isFollowing && !isLiveScrolling
    let top = index.index(at: max(0, rect.minY - verticalMargin)) ?? 0
    // A large wheel step can land inside a row that only has an estimated height. Hold the
    // first measured row still in view instead, so the text already on screen doesn't jump.
    let row =
      mounted[top] != nil
      ? top
      : mounted.keys.filter { $0 > top && index.offset(of: $0) + self.top < rect.maxY }.min() ?? top
    var inset = rect.minY - index.offset(of: row)
    let width = min(maximumRowWidth, max(1, rect.width - 2 * horizontalMargin))
    // The height of the row the top of the view is inside, when the width changes. The old
    // heights stand in for the new ones until each row is measured, so that row stays in range.
    var outgrown: CGFloat?
    if lastWidth != width {
      if lastWidth > 0, inset > 0, index.count > row {
        outgrown = index.offset(of: row + 1) - index.offset(of: row)
      }
      lastWidth = width
      // Measured at the old width.
      dropPrepared()
    }
    func origin() -> CGFloat {
      let bottom = max(0, index.height + 2 * verticalMargin + topInset - rect.height)
      if let target { return min(bottom, index.offset(of: target) + verticalMargin) }
      return follow ? bottom : min(bottom, max(0, index.offset(of: row) + inset))
    }
    // Into the tree before the pass asks for rows: out of it, one is measured again when its
    // turn comes, and may be dropped to make another.
    if let id = unattached {
      unattached = nil
      if let view = prepared[id], view.superview !== page { attach(view) }
    }
    // Measuring short rows can expose more rows. Each pass measures only new indices.
    let begin = start.map { _ in CACurrentMediaTime() }
    var swaps = 0
    var measured = Set<Int>()
    var range = 0..<0
    repeat {
      let y = origin()
      range = index.range(in: (y - 160 - topInset)..<(y + rect.height + 160))
      var donors =
        Self.variant == "reuseRows" && target != nil
        ? mounted.keys.filter {
          !range.contains($0) && !measured.contains($0) && mounted[$0] is AtlasRow
        }
        : []
      var added = false
      for i in range where measured.insert(i).inserted {
        let reused = mounted[i] ?? prepared.removeValue(forKey: ids[i]) ?? take(ids[i])
        // Before measuring, or a theme change lays the text out twice.
        if keepsRowsDetached, let row = reused as? AtlasRow, row.appearance !== effectiveAppearance
        {
          row.appearance = effectiveAppearance
        }
        let (view, height) = measure(i, width, reused)
        // The row changed renderer since it was made: nothing else would take the old view out.
        if let reused, reused !== view, reused !== mounted[i] { reused.removeFromSuperview() }
        if mounted[i] == nil, let incoming = view as? AtlasRow, incoming.superview == nil,
          let donor = donors.popLast(), let attached = mounted[donor] as? AtlasRow,
          attached.exchangeContent(with: incoming)
        {
          mounted[i] = attached
          mounted[donor] = incoming
          recycle(donor)
          swaps += 1
        } else if mounted[i] !== view {
          mounted[i]?.removeFromSuperview()
          mounted[i] = view
        }
        if let row = view as? AtlasRow, keepsRowsDetached {
          // Colors follow the window, which a detached view cannot see.
          if row.appearance !== effectiveAppearance { row.appearance = effectiveAppearance }
          // A restored selection draws in a subview.
          if row.superview == nil, !row.subviews.isEmpty { attach(row) }
        } else {
          if view.superview !== page { attach(view) }
          // In the tree again for good: inherit, rather than keep what it had while detached.
          if detachesRows, let row = view as? AtlasRow, row.appearance != nil {
            row.appearance = nil
          }
        }
        index.update(at: i, height: max(1, ceil(height)) + rowSpacing)
        if i == row, let old = outgrown {
          // As far through the row as before, now that its text wraps elsewhere.
          inset *= (index.offset(of: row + 1) - index.offset(of: row)) / old
          outgrown = nil
        }
        added = true
      }
      if !added { break }
    } while true
    for i in mounted.keys where !range.contains(i) {
      recycle(i)
    }
    let mountedAt = begin.map { _ in CACurrentMediaTime() }
    let size = NSSize(width: rect.width, height: max(rect.height, index.height + 2 * verticalMargin + topInset))
    if page.frame.size != size { page.setFrameSize(size) }
    for i in range {
      let y = index.offset(of: i)
      let frame = NSRect(
        x: floor((rect.width - width) / 2), y: y + self.top, width: width,
        height: index.offset(of: i + 1) - y - rowSpacing)
      if mounted[i]?.frame != frame { mounted[i]?.frame = frame }
    }
    placePrepared()
    let y = origin()
    if abs(contentView.bounds.minY - y) > 0.5 {
      pendingWheel = nil
      contentView.scroll(to: NSPoint(x: 0, y: y))
      reflectScrolledClipView(contentView)
    }
    let labels = range.compactMap { mounted[$0] as? AtlasRow }.filter { $0.hasText }
    var overlayRows = labels
    if usesRetainedStrips, retained?.failed != true {
      let live = liveAtlasID.flatMap { index.index(of: $0) }.flatMap { mounted[$0] as? AtlasRow }
      let history = live == nil ? labels : labels.filter { $0 !== live }
      let host = retainedHost()
      host.show(
        history, viewport: contentView.bounds, need: Self.retainedNeed,
        margin: Self.retainedMargin, documentSize: page.bounds.size)
      if !host.failed {
        // Remove the atlas when the live row is outside the viewport. Otherwise even
        // a scroll entirely through static history can submit transparent frames.
        if let live, live.hasText, live.frame.intersects(contentView.bounds) {
          overlayRows = [live]
        } else {
          overlayRows = []
        }
      }
    }
    let fallback = !usesRetainedStrips || retained?.failed == true
    if fallback { dropRetained() }
    if !overlayRows.isEmpty {
      // A mode change moves the text between the document and the scroll view.
      if let placed = surface, placed.superview !== (fixesOverlay ? self : page) {
        placed.removeFromSuperview()
        surface = nil
      }
      let overlay = surface ?? AtlasSurface(frame: .zero)
      if surface == nil {
        if Self.benchmarking { overlay.configureWheelProbe(Self.variant) }
        surface = overlay
        if fixesOverlay {
          addSubview(overlay, positioned: .above, relativeTo: contentView)
        } else {
          page.addSubview(overlay, positioned: .above, relativeTo: nil)
        }
      }
      if !fallback && Self.benchmarking {
        if liveCounts == nil { liveCounts = CanvasFrameCounts() }
        overlay.frameCounts = liveCounts
      }
      let viewport =
        overscans
        ? Self.overscanFrame(
          clip: contentView.bounds, previous: drawn, directional: leads,
          scale: pixelScale)
        : contentView.bounds
      drawn = viewport
      if overlay.isHidden { overlay.isHidden = false }
      overlay.show(
        overlayRows, viewport: viewport,
        placement: fixesOverlay ? contentView.frame : viewport,
        jumpStart: start)
    } else if overscans {
      drawn = Self.overscanFrame(
        clip: contentView.bounds, previous: drawn, directional: leads, scale: pixelScale)
      // Text is likely to come back within a few rows. Keep the layer and its drawables.
      surface?.isHidden = true
    } else {
      surface?.removeFromSuperview()
      surface = nil
    }
    tiledSize = contentView.bounds.size
    lastClip = contentView.bounds
    let placed = begin.map { _ in CACurrentMediaTime() }
    if sample == nil || !CanvasFrameCounts.profileCPU || Self.variant != "wheelQuiet" {
      notifyVisible(CGRect(x: rect.minX, y: y, width: rect.width, height: rect.height))
    }
    if let start, let begin, let mountedAt, let placed {
      let end = CACurrentMediaTime()
      if Self.variant == "profile" {
        surface?.profileAfterTiling(start)
        return
      }
      print(
        String(
          format: "BENCH tile %.6f mount=%.3f layout=%.3f notify=%.3f total=%.3f rows=%d swaps=%d",
          start, (mountedAt - begin) * 1000, (placed - mountedAt) * 1000, (end - placed) * 1000,
          (end - start) * 1000, range.count, swaps))
    }
  }
}

private final class EarlyScrollView: CanvasScrollView {
  // The wheel override only records intent. AppKit still owns clip movement.
  override class var isCompatibleWithResponsiveScrolling: Bool { true }

  override func scrollWheel(with event: NSEvent) {
    if event.phase.contains(.began) || !event.momentumPhase.isEmpty
      || !event.phase.intersection([.ended, .cancelled]).isEmpty
    {
      notePhase(event)
    }
    let delta = event.scrollingDeltaY
    let clip = contentView.bounds
    let canMove = delta > 0 ? clip.minY > 0 : clip.maxY < (documentView?.bounds.height ?? 0)
    if delta != 0 && canMove && event.momentumPhase.isEmpty {
      pendingWheel = (
        event.timestamp, event.phase, event.momentumPhase,
        clip.minY, delta, CACurrentMediaTime() + 0.1
      )
    } else {
      pendingWheel = nil
    }
    super.scrollWheel(with: event)
  }
}

/// Benchmark only. Between atlas refills the clip stays where AppKit last saw it and only
/// the document's layer moves, which bounds what a scroll tick can cost. Hit testing, hover,
/// accessibility and the scroller are stale in between, and there is no elasticity.
private final class LazyScrollView: CanvasScrollView {
  override func scrollWheel(with event: NSEvent) {
    let delta = -event.scrollingDeltaY
    if !moveLayer(by: delta) { synchronizeClip(adding: delta) }
  }
}
#endif

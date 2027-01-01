#if os(macOS)
import AppKit
import CoreText
import Metal
import os
import QuartzCore
@_spi(CanvasBench) import RenderKitMetal
import RenderKitText
import RenderKitDiagnostics

/// A logical row in a flipped document. Its viewport owns the drawable.
open class AtlasRow: NSView {
  private var source: NSAttributedString?
  private var resolved: [(NSColor, CGColor)] = []
  private static let trackColors = ScrollBenchmark["BENCH"] != nil
    && ScrollBenchmark["PRESENT"] == "reuseRows"
  public private(set) var textLayout: TextLayout?
  open override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    CanvasScrollView.takesFirstMouse
  }
  var hasText: Bool { source != nil }

  // Benchmark only. Subclasses must also exchange all app-specific content.
  open func exchangeContent(with other: AtlasRow) -> Bool { false }

  public final func exchangeLayout(with other: AtlasRow) {
    swap(&source, &other.source)
    swap(&textLayout, &other.textLayout)
    swap(&resolved, &other.resolved)
    guard let width = textLayout?.width else { return }
    var matches = false
    effectiveAppearance.performAsCurrentDrawingAppearance {
      matches = !resolved.isEmpty && resolved.allSatisfy { $0.0.cgColor == $0.1 }
    }
    if !matches { rebuild(width) }
  }

  public func configureAtlas(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
    if source != text || textLayout?.width != width {
      source = text.copy() as? NSAttributedString
      rebuild(width)
    }
    return textLayout?.size.height ?? 0
  }

  private func rebuild(_ width: CGFloat) {
    guard let source else { return }
    if Self.trackColors { resolved.removeAll(keepingCapacity: true) }
    let copy = NSMutableAttributedString(attributedString: source)
    effectiveAppearance.performAsCurrentDrawingAppearance {
      source.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: source.length)) {
        value, range, _ in
        let input = value as? NSColor ?? NSColor.labelColor
        let color = input.cgColor
        if Self.trackColors { resolved.append((input, color)) }
        copy.addAttribute(
          NSAttributedString.Key(kCTForegroundColorAttributeName as String),
          value: color, range: range)
      }
    }
    // Attaching a row can trigger an appearance callback even when its resolved
    // colours are unchanged. Preserve layout identity for scene comparison.
    if let textLayout, textLayout.width == width, textLayout.attributedString.isEqual(to: copy) {
      return
    }
    textLayout = TextLayout(copy, width: width)
  }

  open override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    if let old = textLayout {
      rebuild(old.width)
      guard old !== textLayout else { return }
      if let label = superview as? AtlasLabel { label.needsLayout = true }
      else { superview?.enclosingScrollView?.needsLayout = true }
    }
  }
}

/// A small, independently animated line. Reuse the glyph atlas without invalidating
/// the scroll view or submitting a new viewport drawable on every animation tick.
public final class AtlasLabel: NSView {
  private let surface = AtlasSurface(frame: .zero)
  private let icon = AtlasRow(frame: .zero)
  private let title = AtlasRow(frame: .zero)

  public override init(frame: CGRect) {
    super.init(frame: frame)
    surface.isLabel = true
    addSubview(icon)
    addSubview(title)
    addSubview(surface)
    setAccessibilityElement(false)
  }

  required init?(coder: NSCoder) { nil }
  public override var isFlipped: Bool { true }

  public func update(icon glyph: NSAttributedString?, text: NSAttributedString) {
    if let glyph { _ = icon.configureAtlas(glyph, width: 0) }
    _ = title.configureAtlas(text, width: 0)
    icon.isHidden = glyph == nil
    positionText()
  }

  public override func layout() {
    super.layout()
    positionText()
  }

  private func positionText() {
    guard !bounds.isEmpty, let size = title.textLayout?.size else { return }
    let glyph = icon.textLayout?.size ?? .zero
    icon.frame = CGRect(x: floor((24 - glyph.width) / 2),
      y: floor((bounds.height - glyph.height) / 2), width: glyph.width, height: glyph.height)
    title.frame = CGRect(x: 28, y: floor((bounds.height - size.height) / 2),
      width: size.width, height: size.height)
    surface.show(icon.isHidden ? [title] : [icon, title], viewport: bounds, placement: bounds)
  }

  public var iconRect: CGRect {
    CGRect(x: title.frame.minX - 28, y: 0, width: 24, height: bounds.height)
  }
}

/// One measurement window. Late presentations stay with their original window.
public final class CanvasFrameCounts: Sendable {
  @MainActor public fileprivate(set) var submitted = 0
  @MainActor public var tick = 0
  static let profileCPU = ScrollBenchmark["WHEEL_CPU"] == "1"
  @MainActor var visibleNS: UInt64 = 0
  @MainActor var visibleCalls = 0
  @MainActor var updateNS: UInt64 = 0
  @MainActor var tileNS: UInt64 = 0
  @MainActor var tileCalls = 0
  @MainActor fileprivate var edge: GlyphRenderer.EdgeCache?
  @MainActor public var presentationTime: CFTimeInterval?
  @MainActor fileprivate var requests: [Double] = []
  @MainActor public fileprivate(set) var bufferHits = 0
  @MainActor fileprivate var rowHits = 0
  @MainActor fileprivate var rowTotal = 0
  @MainActor fileprivate var frames: [RenderFrame] = []
  @MainActor public var settled: Bool { frames.allSatisfy { $0.sample.settled } }

  @MainActor public func reportFrames(intervals: [Double]) throws {
    guard !frames.isEmpty else { return }
    if tileCalls > 0 {
      if Self.profileCPU {
        print("BENCH components visible=\(visibleCalls) ns=\(visibleNS) update=\(updateNS)")
      }
      print("BENCH tiling calls=\(tileCalls) ns=\(tileNS) refills=\(edge?.refills ?? 0)")
    }
    if !requests.isEmpty {
      print("BENCH requests " + String(decoding: try JSONEncoder().encode(requests), as: UTF8.self))
    }
    print("BENCH row-cache enabled=\(AtlasSurface.rowReuse) hits=\(rowHits) total=\(rowTotal)")
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    print("BENCH intervals " + String(decoding: try encoder.encode(intervals), as: UTF8.self))
    for frame in frames {
      let data = try encoder.encode(frame.sample)
      print("BENCH render " + String(decoding: data, as: UTF8.self))
    }
  }

  fileprivate let totals = OSAllocatedUnfairLock(initialState: (shown: 0, dropped: 0))
  public var shown: Int { totals.withLock { $0.shown } }
  public var dropped: Int { totals.withLock { $0.dropped } }
}

// Keep drawing a failed indicator on CPU through rapid animation ticks.
// Reprobe Metal on the next content change after a second, without a timer.
struct IndicatorBackoff {
  private var until: CFTimeInterval = 0
  mutating func exhausted(at now: CFTimeInterval) { until = now + 1 }
  func active(at now: CFTimeInterval) -> Bool { now < until }
}

final class AtlasSurface: NSView {
  private var indicatorBackoff = IndicatorBackoff()
  var frameCounts: CanvasFrameCounts?
  fileprivate var isLabel = false
  private static var reportedLabel = false
  private static let device = MTLCreateSystemDefaultDevice()
  fileprivate static let rowReuse =
    !benchmarking || ScrollBenchmark["PRESENT"] != "uncachedRows"
  private static let translate = benchmarking && ScrollBenchmark["PRESENT"] == "translated"
  private static let renderer = device.flatMap { device in
    let renderer = GlyphRenderer(device: device)
    renderer?.reusesRowGeometry = rowReuse
    renderer?.translatesViewport = translate
    renderer?.reusesGeometry = benchmarking && ScrollBenchmark["PRESENT"] == "geometry"
    return renderer
  }
  /// Replaced by a fresh one to let its drawables go (`releaseDrawables`).
  private var surface = AtlasSurface.makeLayer()
  private(set) var rows: [(TextLayout, CGPoint)] = []
  private var generation: UInt64 = 0
  private var retries = 0
  private var retryDeadline: CFTimeInterval = 0
  private var retryJump: AtlasJumpFrame?
  private var needsFrame = true

  /// Why the latest scene waits instead of drawing: "detached", "hidden" or "occluded".
  /// A drawable dropped while nobody can see the surface is not a GPU failure, so the
  /// surface keeps Metal, stops acquiring drawables, and redraws the latest scene once
  /// it can be seen again. Real failures still fall back to CPU drawing.
  private var suspension: String?
  var suspended: Bool { suspension != nil }
  private weak var observedWindow: NSWindow?
  private var observingOcclusion = false

  override func viewDidHide() {
    super.viewDidHide()
    staged = nil
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    if suspension != nil, resumeIfVisible(trigger: "unhidden") { needsDisplay = true }
  }

  private var visibilityBlock: String? {
    guard let window else { return "detached" }
    if isHiddenOrHasHiddenAncestor { return "hidden" }
    if !window.occlusionState.contains(.visible) { return "occluded" }
    return nil
  }

  private func suspend(_ reason: String) {
    staged = nil
    retryJump?.report(presented: 0)
    retryJump = nil
    retries = 0
    needsFrame = true
    if Self.tracing, suspension != reason {
      print("BENCH suspended reason=\(reason) surface=\(surfaceName) measured=\((frameCounts?.tick ?? 0) > 0)")
    }
    suspension = reason
    observeOcclusion()
  }

  /// Returns true when the surface left suspension and should draw the latest scene.
  /// Callers outside `updateLayer` set `needsDisplay`; it draws at most once per call.
  private func resumeIfVisible(trigger: String) -> Bool {
    guard let reason = suspension else { return false }
    if let block = visibilityBlock {
      if block != reason { suspend(block) } else { observeOcclusion() }
      return false
    }
    suspension = nil
    observeOcclusion()
    retries = 0
    needsFrame = true
    if Self.tracing {
      print("BENCH resumed reason=\(reason) trigger=\(trigger) surface=\(surfaceName) measured=\((frameCounts?.tick ?? 0) > 0)")
    }
    return true
  }

  /// One occlusion observation at most, on the current window, and only while suspended.
  /// Selector observers are also removed by NotificationCenter when the view deallocates.
  private func observeOcclusion() {
    let target = suspension == nil ? nil : window
    guard target !== observedWindow || observingOcclusion != (target != nil) else { return }
    let name = NSWindow.didChangeOcclusionStateNotification
    if observingOcclusion {
      NotificationCenter.default.removeObserver(self, name: name, object: nil)
      observingOcclusion = false
    }
    observedWindow = target
    if let target {
      NotificationCenter.default.addObserver(
        self, selector: #selector(occlusionChanged(_:)), name: name, object: target)
      observingOcclusion = true
    }
  }

  @objc private func occlusionChanged(_ notification: Notification) {
    guard suspension != nil, notification.object as? NSWindow === window else { return }
    if resumeIfVisible(trigger: "occlusion") { needsDisplay = true }
  }

  private var surfaceName: String { isLabel ? "indicator" : "transcript" }

  // Only direct jumps revisit exact viewports regularly. Continuous scrolling,
  // streamed edits and indicator ticks should not evict these entries.
  private var cacheableJump = false

  func markJumpForReuse() {
    if needsFrame { cacheableJump = true }
  }

  private func invalidateScene() {
    cacheableJump = false
    staged = nil
    generation &+= 1
    retryJump?.report(presented: 0)
    retryJump = nil
    retries = 0
    needsFrame = true
  }
  private(set) var cpu = false
  private static let tracing = benchmarking && ScrollBenchmark["FRAMES"] == "1"
  private func beginFallback(_ reason: String) {
    if isLabel { indicatorBackoff.exhausted(at: CACurrentMediaTime()) }
    guard Self.benchmarking else { return }
    if Self.tracing {
      print("BENCH failure reason=\(reason) surface=\(surfaceName) measured=\((frameCounts?.tick ?? 0) > 0)")
    }
    if frameCounts == nil && ScrollBenchmark["SCROLL"] == "1" {
      print("BENCH unmeasured surface fallback")
    } else {
      print("BENCH atlas fallback surface=\(surfaceName) reason=\(reason)")
    }
  }
  private static var reported = false
  private static let benchmarking = ScrollBenchmark["BENCH"] != nil
  private static let countingSubmissions = ScrollBenchmark["JUMPS_ONLY"] == "1"
  /// Benchmark only: the earliest jump request not yet drawn, and how many requests it absorbed.
  private var insideEagerDisplay = false

  func benchmarkEagerDisplay() {
    insideEagerDisplay = true
    defer { insideEagerDisplay = false }
    displayIfNeeded()
  }

  private(set) var lastJumpPresentation: CFTimeInterval = 0
  private var pendingJump: (start: CFTimeInterval, coalesced: Int)?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    layer?.addSublayer(surface)
    cpu = Self.renderer == nil
    surface.isHidden = cpu
  }

  private static func makeLayer() -> CAMetalLayer {
    let layer = CAMetalLayer()
    layer.device = device
    layer.presentsWithTransaction = true
    layer.pixelFormat = .bgra8Unorm
    layer.isOpaque = false
    layer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
    return layer
  }

  /// How long a surface is out of any window before its drawables go: going back and forth
  /// between two views costs nothing. Changed by tests alone.
  static var releaseDelay = Duration.seconds(2)
  private var release: Task<Void, Never>?
  /// Whether the layer has been asked for a drawable since it was made.
  private(set) var holdsDrawables = false
  /// A wheel probe set its layer up by hand: a fresh one would measure something else.
  private var isProbed = false

  /// Lets the drawables go while nobody can see them: about 70 MB for a pane of 1450×990
  /// points at 2x. A layer out of its window, or in a hidden one, keeps all three for good,
  /// and one is left at a drawable size of 1×1; only the layer's own end frees them. The
  /// latest scene is drawn again once it can be seen.
  func releaseDrawables() {
    guard holdsDrawables, !isProbed, let reason = visibilityBlock else { return }
    invalidateScene()
    suspend(reason)
    let fresh = Self.makeLayer()
    fresh.isHidden = surface.isHidden
    layer?.replaceSublayer(surface, with: fresh)
    surface = fresh
    holdsDrawables = false
  }

  private func releaseIfLeftOut() {
    release?.cancel()
    release = nil
    guard window == nil, holdsDrawables else { return }
    release = Task { [weak self] in
      try? await Task.sleep(for: Self.releaseDelay)
      guard !Task.isCancelled, let self, self.window == nil else { return }
      self.release = nil
      self.releaseDrawables()
    }
  }

  /// Draws a waiting scene although the window still counts as occluded: one whose tab has
  /// just been selected is told it is visible only once it is on screen, blank.
  func drawBeforeShown() {
    guard visibilityBlock == "occluded", needsFrame, !cpu else { return }
    suspension = nil
    observeOcclusion()
    drawsOccluded = true
    defer { drawsOccluded = false }
    updateLayer()
  }
  /// Lets one draw begin while the window counts as occluded. Everything after that, no
  /// drawable or a dropped one, waits for the window to be visible as any other draw does.
  private var drawsOccluded = false

  // Only the transcript overlay participates. Indicator layers and normal
  // launches keep their transaction and display synchronization defaults.
  private var usesEdgeCache = false

  func configureWheelProbe(_ mode: String?) {
    usesEdgeCache = Self.benchmarking && mode == "wheelEdge"
    isProbed = Self.benchmarking && mode?.hasPrefix("wheel") == true
    if usesEdgeCache { surface.framebufferOnly = false }
    guard Self.benchmarking, let mode,
      ["wheelTxn", "wheelDirect", "wheelTxnFree", "wheelDirectFree", "wheelDirect4Free", "wheelDirect8Free",
       "wheelDirectTargetFree", "wheelDirectEarlyFree", "wheelTxn2", "wheelTxn3", "wheelDirect2", "wheelDirect3"].contains(mode)
    else { return }
    if mode.hasSuffix("2") { surface.maximumDrawableCount = 2 }
    if mode.hasSuffix("3") { surface.maximumDrawableCount = 3 }
    surface.presentsWithTransaction = !mode.hasPrefix("wheelDirect")
    surface.displaySyncEnabled = !mode.hasSuffix("Free")
  }

  func reportWheelProbe() {
    print("BENCH drawableLimit \(surface.maximumDrawableCount)")
    print("BENCH layer transaction=\(surface.presentsWithTransaction) sync=\(surface.displaySyncEnabled)")
  }

  required init?(coder: NSCoder) { nil }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override var wantsUpdateLayer: Bool { !cpu }

  func show(_ labels: [AtlasRow], viewport: CGRect, placement: CGRect, jumpStart: CFTimeInterval? = nil) {
    let next: [(TextLayout, CGPoint)] = labels.compactMap { row in
      guard row.frame.intersects(viewport), let layout = row.textLayout else { return nil }
      return (layout, CGPoint(x: row.frame.minX - viewport.minX, y: row.frame.minY - viewport.minY))
    }
    let changed =
      frame != placement || !rows.elementsEqual(next, by: { $0.0 === $1.0 && $0.1 == $1.1 })
    if Self.benchmarking, let jumpStart { noteJump(jumpStart, changed: changed) }
    guard changed else { return }
    invalidateScene()
    rows = next
    if frame != placement { frame = placement }
    let useCPU = Self.renderer == nil || (isLabel && indicatorBackoff.active(at: CACurrentMediaTime()))
    if cpu && !useCPU { layer?.contents = nil }
    cpu = useCPU
    surface.isHidden = cpu
    needsDisplay = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    invalidateScene()
    needsDisplay = true
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    invalidateScene()
    releaseIfLeftOut()
    // Still blocked (removed, or moved into a hidden or occluded window): retarget the
    // occlusion observer and keep waiting. updateLayer will not acquire a drawable.
    if suspension != nil { _ = resumeIfVisible(trigger: "window") }
    needsDisplay = true
  }

  private static let profileLog = OSLog(subsystem: "io.mgcrea.RenderKit", category: .pointsOfInterest)
  private var tileEnd: (request: CFTimeInterval, wall: CFTimeInterval, cpu: UInt64)?

  func profileAfterTiling(_ request: CFTimeInterval) {
    guard needsFrame, !cpu, suspension == nil, tileEnd == nil else { return }
    os_signpost(.begin, log: Self.profileLog, name: "CanvasWait")
    tileEnd = (request, CACurrentMediaTime(), clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))
  }

  private struct Submission {
    let drawable: any CAMetalDrawable
    let command: any MTLCommandBuffer
    let bounds: CGRect
    let scale, start, acquire, encode: Double
  }
  private var staged: Submission?

  private func nextDrawable() -> (any CAMetalDrawable)? {
    holdsDrawables = true
    return surface.nextDrawable()
  }

  private func configureSurface(_ scale: CGFloat) {
    surface.frame = bounds
    surface.contentsScale = scale
    surface.drawableSize = CGSize(
      width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
  }

  // At most one unpresented drawable. Scene changes discard it before reuse.
  func benchmarkSubmit() {
    guard Self.benchmarking, staged == nil, !cpu, suspension == nil, visibilityBlock == nil,
      needsFrame, pendingJump != nil,
      retries == 0, let renderer = Self.renderer, let window, !bounds.isEmpty else { return }
    let scale = window.backingScaleFactor
    configureSurface(scale)
    let start = CACurrentMediaTime()
    guard let drawable = nextDrawable() else { return }
    let acquired = CACurrentMediaTime()
    guard let command = renderer.submit(rows, on: drawable, scale: scale) else { return }
    staged = Submission(drawable: drawable, command: command, bounds: bounds, scale: scale,
      start: start, acquire: acquired - start, encode: CACurrentMediaTime() - acquired)
  }

  override func updateLayer() {
    let measured = Self.benchmarking && CanvasFrameCounts.profileCPU ? frameCounts : nil
    let began = measured == nil ? 0 : clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    defer {
      if let measured { measured.updateNS += clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began }
    }
    if let start = tileEnd {
      let elapsed = (CACurrentMediaTime() - start.wall) * 1000
      let active = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start.cpu) / 1e6
      os_signpost(.end, log: Self.profileLog, name: "CanvasWait")
      tileEnd = nil
      print(String(format: "BENCH gap %.6f elapsed=%.3f cpu=%.3f", start.request, elapsed, active))
    }
    guard needsFrame else { return }
    // Suspended surfaces acquire nothing until visible, so a scene change while hidden
    // or occluded cannot start a drop/suspend cycle. needsFrame keeps the latest scene.
    if let reason = visibilityBlock, !(drawsOccluded && reason == "occluded") {
      suspend(reason)
      return
    }
    if suspension != nil { _ = resumeIfVisible(trigger: "display") }
    guard let renderer = Self.renderer, let window, !bounds.isEmpty else { return }
    let scale = window.backingScaleFactor
    if let staged, staged.bounds != bounds || staged.scale != scale { self.staged = nil }
    let prepared = staged
    staged = nil
    if prepared == nil { configureSurface(scale) }
    let jump = retryJump ?? (Self.benchmarking ? takeJump() : nil)
    retryJump = nil
    let token = generation
    if retries == 0 { jump?.eager = insideEagerDisplay }
    if retries == 0 { retryDeadline = CACurrentMediaTime() + 0.090 }
    let acquireStart = jump == nil ? 0 : CACurrentMediaTime()
    if let jump, retries == 0 { jump.draw = (prepared?.start ?? acquireStart) - jump.start }
    let frame: RenderFrame?
    if Self.tracing, prepared == nil {
      let trace = RenderFrame(id: (frameCounts?.frames.count ?? 0) + 1,
        tick: frameCounts?.tick ?? 0, retry: retries)
      frameCounts?.frames.append(trace)
      frame = trace
    } else {
      frame = nil
    }
    let next = prepared?.drawable ?? nextDrawable()
    frame?.acquired()
    if next == nil { frame?.fail("noDrawable") }
    if next != nil { jump?.acquire += prepared?.acquire ?? (CACurrentMediaTime() - acquireStart) }
    let counts = frameCounts
    let label = isLabel
    let early = drawsOccluded
    let onPresented: @Sendable (CFTimeInterval) -> Void = { [weak self] presented in
      if presented > 0 { counts?.totals.withLock { $0.shown += 1 } }
      guard presented == 0 || jump != nil else { return }
      DispatchQueue.main.async { [weak self] in
        var disposition = "superseded"
        // A drop is drained only after the retry/fallback decision.
        defer {
          if presented == 0 {
            if Self.benchmarking {
              print("BENCH drawable drop surface=\(label ? "indicator" : "transcript") reason=\(disposition)")
            }
            counts?.totals.withLock { $0.dropped += 1 }
          }
        }
        // Retry only the latest scene. A superseded frame must never
        // redraw over newer content or trigger a loop in a hidden window.
        if self == nil { disposition = "released" }
        else if self?.cpu == true { disposition = "cpu" }
        guard presented == 0, let self, self.generation == token, !self.cpu else {
          if let self, jump != nil, presented > self.lastJumpPresentation {
            self.lastJumpPresentation = presented
          }
          jump?.report(presented: presented)
          return
        }
        // Nobody can see a detached, hidden or occluded surface: wait without retrying
        // and redraw the latest scene when it is visible. The drop stays a plain drop.
        if let reason = self.visibilityBlock {
          jump?.report(presented: 0)
          disposition = reason
          self.suspend(reason)
          return
        }
        // Sent before the window was visible, which it is by now: no failure of Metal's, and the
        // time it took counts for nothing. The next one is drawn like any other.
        if early {
          jump?.report(presented: 0)
          disposition = "early"
          self.retries = 0
          self.needsFrame = true
          self.needsDisplay = true
          return
        }
        let blocked: String?
        if self.retries >= 3 {
          blocked = "retryLimit"
        } else if CACurrentMediaTime() >= self.retryDeadline {
          blocked = "retryDeadline"
        } else {
          blocked = nil
        }
        if let blocked {
          // Keep the latest text readable even if no drawable ever presented.
          jump?.report(presented: 0)
          self.staged = nil
          frame?.fail(blocked)
          disposition = blocked
          self.beginFallback(blocked)
          self.cpu = true
          self.surface.isHidden = true
          self.needsDisplay = true
          return
        }
        if Self.benchmarking { print("BENCH atlas retry \(jump?.id ?? "untracked")") }
        disposition = "retry"
        self.retries += 1
        self.retryJump = jump
        self.needsFrame = true
        self.needsDisplay = true
      }
    }
    let submitStart = jump == nil ? 0 : CACurrentMediaTime()
    if let prepared {
      prepared.command.waitUntilScheduled()
      guard prepared.command.status != .error else {
        beginFallback("preparedCommand")
        jump?.report(presented: 0)
        cpu = true
        surface.isHidden = true
        needsDisplay = true
        return
      }
      prepared.drawable.addPresentedHandler { @Sendable in onPresented($0.presentedTime) }
      prepared.drawable.present()
      jump?.split = true
      jump?.submit += prepared.encode
    } else if next.map({
      let requested = retries == 0 ? frameCounts?.presentationTime : nil
      frameCounts?.presentationTime = nil
      if let requested { frameCounts?.requests.append(requested) }
      // Only the frozen wheel fixture owns a cache, scoped to this sweep.
      if usesEdgeCache, let counts = frameCounts {
        if counts.edge == nil { counts.edge = GlyphRenderer.EdgeCache() }
        counts.edge?.originY = self.frame.minY
        renderer.edgeCache = counts.edge
      }
      defer { renderer.edgeCache = nil }
      return renderer.present(rows, on: $0, scale: scale, cacheable: Self.translate ? !isLabel : cacheableJump, frame: frame,
        presentationTime: requested, onPresented: onPresented)
    }) != true {
      // A drawable that never came while the surface cannot be seen (an occluded window
      // can hold every drawable) waits for visibility rather than leaving Metal.
      if next == nil, let reason = visibilityBlock {
        jump?.report(presented: 0)
        suspend(reason)
        return
      }
      beginFallback(next == nil ? "noDrawable" : (frame?.sample.failure ?? "renderer"))
      if let jump {
        print("BENCH atlas frame \(jump.id) fallback coalesced=\(jump.coalesced)")
        jump.reported = true
      }
      cpu = true
      surface.isHidden = true
      needsDisplay = true
      return
    }
    frameCounts?.submitted += 1
    if prepared == nil {
      if renderer.reusedGeometry { frameCounts?.bufferHits += 1 }
      frameCounts?.rowHits += renderer.reusedRowCount
      frameCounts?.rowTotal += rows.count
    }
    if retries == 0, prepared == nil { jump?.geometry = renderer.reusedGeometry }
    cacheableJump = false
    needsFrame = false
    jump?.submit += CACurrentMediaTime() - submitStart
    jump?.submitted = CACurrentMediaTime()
    if isLabel {
      if Self.benchmarking && !Self.reportedLabel && !rows.isEmpty {
        Self.reportedLabel = true
        print("BENCH indicator submitted")
      }
      return
    }
    if Self.benchmarking, jump == nil, frameCounts == nil, Self.countingSubmissions {
      print("BENCH atlas extra submission")
    }
    if !Self.reported && !rows.isEmpty && Self.benchmarking {
      Self.reported = true
      print("BENCH atlas submitted")
    }
  }

  /// Benchmark only. Coalesced requests keep the earliest start, the one the user waited longest on.
  private func noteJump(_ start: CFTimeInterval, changed: Bool) {
    if let pending = pendingJump {
      pendingJump = (min(pending.start, start), pending.coalesced + 1)
    } else if changed {
      pendingJump = (start, 1)
    } else {
      // Nothing new to draw: the frame on screen already answers this request.
      print("BENCH atlas frame \(AtlasJumpFrame.identifier(start)) unchanged")
    }
  }

  private func takeJump() -> AtlasJumpFrame? {
    guard let pending = pendingJump else { return nil }
    pendingJump = nil
    return AtlasJumpFrame(start: pending.start, coalesced: pending.coalesced)
  }

  override func draw(_ dirtyRect: NSRect) {
    guard cpu, let context = NSGraphicsContext.current?.cgContext else { return }
    context.clear(dirtyRect)
    for (layout, origin) in rows {
      context.saveGState()
      context.translateBy(x: origin.x, y: bounds.height - origin.y - layout.size.height)
      layout.draw(in: context)
      context.restoreGState()
    }
  }
}

/// Benchmark only: one drawn frame answering one or more jump requests. Written on the main
/// thread; the presented handler only reads it after hopping back to main.
private final class AtlasJumpFrame: @unchecked Sendable {
  let start: CFTimeInterval
  let coalesced: Int
  var geometry = false
  var split = false
  var eager = false
  var draw: CFTimeInterval = 0
  var submitted: CFTimeInterval = 0
  var acquire: CFTimeInterval = 0
  var submit: CFTimeInterval = 0
  var reported = false

  init(start: CFTimeInterval, coalesced: Int) {
    self.start = start
    self.coalesced = coalesced
  }

  var id: String { Self.identifier(start) }

  static func identifier(_ start: CFTimeInterval) -> String { String(format: "%.6f", start) }

  func report(presented: CFTimeInterval) {
    guard !reported else { return }
    reported = true
    // presentedTime is 0 when the drawable was dropped rather than shown.
    let shown = presented > 0 ? ms(presented - start) : "dropped"
    print(
      "BENCH atlas frame \(id) draw=\(ms(draw)) post=\(ms(presented > 0 ? presented - submitted : 0)) acquire=\(ms(acquire)) submit=\(ms(submit)) present=\(shown) coalesced=\(coalesced) eager=\(eager ? 1 : 0) split=\(split ? 1 : 0) geometry=\(geometry ? 1 : 0)"
    )
  }

  private func ms(_ seconds: CFTimeInterval) -> String { String(format: "%.3fms", seconds * 1000) }
}
#endif

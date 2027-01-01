#if os(macOS)
import AppKit
import RenderKitText
import Testing

@testable import RenderKitScroll

@MainActor
@Suite(.serialized)
struct ViewportTests {
  @Test func overscanReusesCoveredMovesAndRecentersAfterResizeOrJump() {
    var clip = CGRect(x: 0, y: 120, width: 900, height: 760)
    let initial = CanvasScrollView.overscanFrame(clip: clip, previous: .zero)
    #expect(initial == clip.insetBy(dx: 0, dy: -64))
    for delta in [-64, -12, 12, 64] {
      let moved = clip.offsetBy(dx: 0, dy: CGFloat(delta))
      #expect(CanvasScrollView.overscanFrame(clip: moved, previous: initial) == initial)
    }
    clip.size.width -= 10
    let resized = CanvasScrollView.overscanFrame(clip: clip, previous: initial)
    #expect(resized == clip.insetBy(dx: 0, dy: -64))
    clip.origin.y += 65
    #expect(
      CanvasScrollView.overscanFrame(clip: clip, previous: resized) == clip.insetBy(dx: 0, dy: -64))
  }

  @Test func onlyFirstTwoVerticalMovementsAccelerate() {
    var start = ScrollStart()
    func take(at time: TimeInterval, phase: NSEvent.Phase, momentum: NSEvent.Phase, moved: Bool)
      -> Bool
    {
      start.take(at: time, phase: phase, momentum: momentum, moved: moved)
    }
    #expect(!take(at: 1, phase: .began, momentum: [], moved: false))
    #expect(take(at: 1.01, phase: .changed, momentum: [], moved: true))
    #expect(take(at: 1.02, phase: .changed, momentum: [], moved: true))
    #expect(!take(at: 1.03, phase: .changed, momentum: [], moved: true))
    #expect(!take(at: 2, phase: .changed, momentum: [], moved: true))
    #expect(take(at: 3, phase: .began, momentum: [], moved: true))
    #expect(!take(at: 3.01, phase: [], momentum: .began, moved: true))
    #expect(!take(at: 3.02, phase: [], momentum: .changed, moved: true))
  }

  @Test func wheelOverrideIsOptIn() {
    #expect(type(of: CanvasScrollView.make(acceleratingStart: false)) == CanvasScrollView.self)
    #expect(type(of: CanvasScrollView.make(acceleratingStart: true)) != CanvasScrollView.self)
  }

  @Test func mouseResetsOnlyAfterIdle() {
    var start = ScrollStart()
    for (time, expected) in [(0.0, true), (0.05, true), (0.1, false), (0.2, false), (0.4, true)] {
      let active = start.take(at: time, phase: [], momentum: [], moved: true)
      #expect(active == expected)
    }
  }

  @Test func jumpFollowAndVirtualization() throws {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    var visible: [String] = []
    var heights: [Int: CGFloat] = [:]
    func show(_ count: Int, jump: String? = nil) {
      scroll.apply(ids: (0..<count).map(String.init), jump: jump) { i, oldWidth, old in
        (old ?? NSView(), heights[i] ?? 54)
      } visible: {
        visible = $0
      }
    }
    show(10000)
    #expect(visible.last == "9999")
    let page = try #require(scroll.documentView)
    #expect(page.subviews.count < 25)
    show(10001)
    #expect(visible.last == "10000")
    show(10001, jump: "5000")
    #expect(visible.first == "5000")
    let y = scroll.contentView.bounds.minY
    heights[4999] = 100
    show(10002)
    #expect(visible.first == "5000")
    #expect(scroll.contentView.bounds.minY == y + 46)
    show(10001)
    #expect(visible.first == "5000")
    #expect(scroll.contentView.bounds.minY == y + 46)
    show(10002, jump: "0")
    #expect(visible.first == "0")
    #expect(page.subviews.count < 25)
    show(10, jump: "25")
    show(50)
    #expect(visible.first == "25")
    show(0)
    #expect(visible.isEmpty)
    #expect(page.subviews.isEmpty)
  }

  @Test func drawingModesShareLineBreaks() {
    let text = NSAttributedString(
      string: String(repeating: "Swift 👩🏽‍💻 العربية café ", count: 40),
      attributes: [.font: NSFont.systemFont(ofSize: 14)])
    let cpu = MetalTextView(frame: .zero)
    cpu.forceCPU = true
    let gpu = MetalTextView(frame: .zero)
    let height = cpu.configure(text, width: 280)
    #expect(height == gpu.configure(text, width: 280))
    #expect(height > cpu.configure(text, width: 560))
    #expect(!cpu.usesMetal)
  }
}

@MainActor private final class Prepared: NSView, PreparedCanvasRow {
  var preparedCost = 4096
}

extension ViewportTests {
  @Test func directJumpsReuseOnlyBoundedRows() {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    var visible: [String] = []
    var builds = 0
    var cost = 4096
    func install(_ count: Int) {
      scroll.apply(ids: (0..<count).map(String.init), jump: nil) { _, _, old in
        if old == nil { builds += 1 }
        let row = old as? Prepared ?? Prepared()
        row.preparedCost = cost
        return (row, 72)
      } visible: {
        visible = $0
      }
    }
    #expect(!scroll.jump(to: "0"))
    install(1000)
    #expect(visible.last == "999")
    #expect(scroll.jump(to: "0"))
    let cold = builds
    for _ in 0..<4 {
      #expect(scroll.jump(to: "999"))
      #expect(visible.last == "999")
      #expect(scroll.jump(to: "0"))
      #expect(visible.first == "0")
    }
    #expect(builds == cold)
    #expect(!scroll.jump(to: "missing"))
    #expect(visible.first == "0")
    scroll.setFrameSize(NSSize(width: 440, height: 300))
    scroll.layoutSubtreeIfNeeded()
    #expect(scroll.jump(to: "500"))
    #expect(visible.first == "500")
    install(50)
    #expect(!scroll.jump(to: "999"))
    cost = 5 * 1024 * 1024
    #expect(scroll.jump(to: "0"))
    #expect(scroll.jump(to: "49"))
    let before = builds
    #expect(scroll.jump(to: "0"))
    #expect(builds > before)
  }
}

extension ViewportTests {
  @Test func atlasReusesOnlyEquivalentLayouts() throws {
    let row = AtlasRow(frame: .zero)
    let text = NSAttributedString(string: "Jump", attributes: [.foregroundColor: NSColor.red])
    _ = row.configureAtlas(text, width: 240)
    let first = try #require(row.textLayout)
    row.viewDidChangeEffectiveAppearance()
    #expect(row.textLayout === first)
    _ = row.configureAtlas(text, width: 120)
    let narrow = try #require(row.textLayout)
    #expect(narrow !== first)
    let blue = NSAttributedString(string: "Jump", attributes: [.foregroundColor: NSColor.blue])
    _ = row.configureAtlas(blue, width: 120)
    #expect(row.textLayout !== narrow)
  }

  @Test func atlasRechecksResolvedColorsWhenReparented() throws {
    let light = NSView()
    light.appearance = NSAppearance(named: .aqua)
    let dark = NSView()
    dark.appearance = NSAppearance(named: .darkAqua)
    let row = AtlasRow(frame: .zero)
    let text = NSMutableAttributedString(string: "Default and custom")
    text.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 12, length: 6))
    light.addSubview(row)
    _ = row.configureAtlas(text, width: 240)
    let initial = try #require(row.textLayout)
    row.viewDidChangeEffectiveAppearance()
    #expect(row.textLayout === initial)
    row.removeFromSuperview()
    dark.addSubview(row)
    row.viewDidChangeEffectiveAppearance()
    let changed = try #require(row.textLayout)
    #expect(changed !== initial)
    row.removeFromSuperview()
    light.addSubview(row)
    row.viewDidChangeEffectiveAppearance()
    #expect(row.textLayout?.attributedString == initial.attributedString)
  }

  @Test func unresolvedJumpKeepsRequestTime() {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    scroll.benchmarkRequestTime = 42
    for ids in [["a"], ["a", "b"]] {
      scroll.apply(ids: ids, jump: ids.count == 1 ? "b" : nil) { _, _, old in
        (old ?? NSView(), 60)
      } visible: { _ in
      }
      #expect(scroll.benchmarkRequestTime == (ids.count == 1 ? 42 : nil))
    }
  }
}

extension ViewportTests {
  @Test func atlasStaysAboveClipViewAcrossJumpsAndResize() throws {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    scroll.layoutSubtreeIfNeeded()
    scroll.apply(ids: (0..<100).map(String.init), jump: "0") { i, width, old in
      let row = old as? AtlasRow ?? AtlasRow()
      _ = row.configureAtlas(NSAttributedString(string: "Line \(i)"), width: width)
      return (row, 60)
    } visible: { _ in
    }
    let overlay = try #require(scroll.subviews.compactMap { $0 as? AtlasSurface }.first)
    let placement = scroll.contentView.frame
    #expect(overlay.frame == placement)
    #expect(overlay.hitTest(.zero) == nil)
    #expect(scroll.jump(to: "90"))
    #expect(scroll.contentView.bounds.minY > placement.height)
    #expect(overlay.frame == placement)
    scroll.setFrameSize(NSSize(width: 720, height: 540))
    scroll.layoutSubtreeIfNeeded()
    #expect(overlay.frame == scroll.contentView.frame)
    #expect(overlay.frame.size != placement.size)
    scroll.apply(ids: [], jump: nil) { _, _, _ in
      (NSView(), 0)
    } visible: { _ in
    }
    #expect(overlay.superview == nil)
  }
}

extension ViewportTests {
  /// A new width keeps the reader in the row they are in, as far through it as they were.
  @Test func resizingInsideATallRowStaysInIt() throws {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 632, height: 400))
    scroll.layoutSubtreeIfNeeded()
    // Text's area is kept: twice as wide is half as tall.
    func height(_ i: Int, _ width: CGFloat) -> CGFloat { (i == 20 ? 1_200_000 : 60_000) / width }
    var tall: NSView?
    scroll.apply(ids: (0..<60).map(String.init), jump: "20") { i, width, old in
      let view = old ?? NSView()
      if i == 20 { tall = view }
      return (view, height(i, width))
    } visible: { _ in
    }
    func through() throws -> CGFloat {
      let row = try #require(tall)
      try #require(row.superview === scroll.documentView, "the row left the canvas")
      return (scroll.contentView.bounds.minY - row.frame.minY) / row.frame.height
    }
    let y = scroll.contentView.bounds.minY
    scroll.contentView.scroll(to: NSPoint(x: 0, y: y + 1000))
    scroll.layoutSubtreeIfNeeded()
    let before = try through()
    #expect(before > 0.4 && before < 0.6)
    for width in [832.0, 532, 432, 632] {
      scroll.setFrameSize(NSSize(width: width, height: 400))
      scroll.needsLayout = true
      scroll.layoutSubtreeIfNeeded()
      #expect(abs(try through() - before) < 0.01, "at \(width)")
    }
  }
}

extension ViewportTests {
  /// A jump to a row not listed yet waits for it, but not once the reader has scrolled.
  @Test(arguments: [false, true]) func aWaitingJumpGivesWayToAScroll(scrolls: Bool) {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 632, height: 400))
    scroll.layoutSubtreeIfNeeded()
    func apply(_ count: Int, jump: String?) {
      scroll.apply(ids: (0..<count).map(String.init), jump: jump) { _, _, old in
        (old ?? NSView(), 60)
      } visible: { _ in
      }
    }
    apply(60, jump: "80")
    scroll.layoutSubtreeIfNeeded()
    if scrolls {
      scroll.contentView.scroll(to: NSPoint(x: 0, y: 500))
      scroll.layoutSubtreeIfNeeded()
    }
    let before = scroll.contentView.bounds.minY
    apply(120, jump: nil)
    #expect((scroll.contentView.bounds.minY == before) == scrolls)
  }
}

extension ViewportTests {
  @Test func indicatorBackoffExpiresWithoutExtendingOnTicks() {
    var backoff = IndicatorBackoff()
    #expect(!backoff.active(at: 0))
    backoff.exhausted(at: 10)
    #expect(backoff.active(at: 10.1))
    #expect(backoff.active(at: 10.99))
    #expect(!backoff.active(at: 11))
    backoff.exhausted(at: 12)
    #expect(backoff.active(at: 12.01))
  }

  @Test func atlasLabelKeepsGlyphAndTitleAnchored() throws {
    let label = AtlasLabel(frame: NSRect(x: 0, y: 0, width: 240, height: 28))
    let icon = NSAttributedString(string: "✢", attributes: [.font: NSFont.systemFont(ofSize: 18)])
    label.update(icon: icon, text: NSAttributedString(string: "▌"))
    let rows = label.subviews.compactMap { $0 as? AtlasRow }
    let glyph = try #require(rows.first)
    let title = try #require(rows.last)
    let initial = glyph.frame
    #expect(initial.width > 0)
    #expect(title.frame.minX == 28)
    label.update(icon: icon, text: NSAttributedString(string: "Discombobulating..."))
    #expect(glyph.frame == initial)
    #expect(title.frame.minX == 28)
    label.update(icon: nil, text: NSAttributedString(string: "Compacting..."))
    #expect(glyph.isHidden)
    #expect(label.iconRect == CGRect(x: 0, y: 0, width: 24, height: 28))
    #expect(title.frame.minX == 28)
    #expect(label.subviews.compactMap { $0 as? AtlasSurface }.count == 1)
  }
}

extension ViewportTests {
  @Test func hybridDoesNotCompositeTheLiveRowTwice() throws {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    scroll.layoutSubtreeIfNeeded()
    scroll.usesRetainedStrips = true
    func install(_ active: String?, _ text: String) {
      scroll.liveAtlasID = active
      scroll.apply(ids: ["history", "reply"], jump: nil) { i, width, old in
        let row = old as? AtlasRow ?? AtlasRow()
        let value = NSAttributedString(string: i == 0 ? "fixed" : text)
        return (row, row.configureAtlas(value, width: width))
      } visible: { _ in
      }
    }
    install("reply", "a")
    let page = try #require(scroll.documentView)
    let host = try #require(page.subviews.compactMap { $0 as? RetainedSurface }.first)
    func images() -> [CALayer] { host.layer?.sublayers?.filter { $0.contents != nil } ?? [] }
    let history = try #require(images().first)
    let overlay = try #require(scroll.subviews.compactMap { $0 as? AtlasSurface }.first)
    let draws = scroll.retainedDraws
    for value in ["ab", "abc", "complete"] {
      install("reply", value)
      #expect(images().count == 1)
      #expect(images().first === history)
      #expect(overlay.superview === scroll)
      #expect(scroll.retainedDraws == draws)
    }
    install(nil, "complete")
    #expect(images().count == 2)
    #expect(overlay.superview == nil)
    #expect(scroll.retainedDraws == draws + 1)
    install("reply", "resuming")
    #expect(images().count == 1)
    #expect(images().first === history)
  }
}

extension ViewportTests {
  @Test func hybridScrollAwayAndReturnDuringUpdates() throws {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    scroll.layoutSubtreeIfNeeded()
    scroll.usesRetainedStrips = true
    scroll.liveAtlasID = "99"
    func apply(_ value: String, jump: String? = nil) {
      scroll.apply(ids: (0..<100).map(String.init), jump: jump) { i, width, old in
        let row = old as? AtlasRow ?? AtlasRow()
        let text = NSAttributedString(string: i == 99 ? value : "History \(i)")
        return (row, row.configureAtlas(text, width: width))
      } visible: { _ in
      }
    }
    func overlays() -> [AtlasSurface] { scroll.subviews.compactMap { $0 as? AtlasSurface } }
    apply("start", jump: "99")
    let first = try #require(overlays().first)
    #expect(scroll.retainedBytes > 0)
    #expect(scroll.jump(to: "0"))
    #expect(first.superview == nil)
    let draws = scroll.retainedDraws
    apply("more text")
    #expect(overlays().isEmpty)
    #expect(scroll.retainedDraws == draws)
    #expect(scroll.jump(to: "99"))
    #expect(overlays().count == 1)
    #expect(scroll.retainedHits > 0)
    scroll.liveAtlasID = nil
    apply("done")
    #expect(overlays().isEmpty)
  }
}

/// A document drawn ahead of the viewport, and what a person sees of it.
private final class PressedRow: AtlasRow {
  var received: [String] = []
  override func mouseDown(with event: NSEvent) { received.append("down") }
  override func mouseDragged(with event: NSEvent) { received.append("dragged") }
  override func mouseUp(with event: NSEvent) { received.append("up") }
  override func menu(for event: NSEvent) -> NSMenu? { NSMenu(title: "Row") }
}

@MainActor private final class Ahead {
  let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
  var visible: [String] = []
  var texts = (0..<120).map { "Row \($0) " + String(repeating: "word ", count: ($0 * 37) % 160) }
  var clip: NSClipView { scroll.contentView }
  /// A row that draws something of its own when measured, as a restored selection does.
  var highlighted: Int?

  init() { scroll.drawsAhead = true }

  func apply(jump: String? = nil) {
    scroll.apply(ids: texts.indices.map(String.init), jump: jump) {
      [texts, highlighted] i, width, old in
      let row = old as? AtlasRow ?? PressedRow(frame: .zero)
      row.setAccessibilityElement(true)
      row.setAccessibilityRole(.staticText)
      row.setAccessibilityLabel(texts[i])
      if i == highlighted, row.subviews.isEmpty { row.addSubview(NSView()) }
      let text = NSAttributedString(
        string: texts[i], attributes: [.font: NSFont.systemFont(ofSize: 14)])
      return (row, row.configureAtlas(text, width: width))
    } visible: { [weak self] in
      self?.visible = $0
    }
  }

  func move(by delta: CGFloat) {
    let limit = max(0, scroll.documentView!.frame.height - clip.bounds.height)
    clip.scroll(to: NSPoint(x: 0, y: min(limit, max(0, clip.bounds.minY + delta))))
    scroll.reflectScrolledClipView(clip)
  }

  var surface: AtlasSurface? {
    scroll.documentView!.subviews.compactMap { $0 as? AtlasSurface }.first
  }

  /// Each line block the surface draws in the viewport, and where it sits in the window.
  var drawn: [String] {
    guard let surface else { return [] }
    return onScreen(surface.rows.map { ($0.0, $0.1.y + surface.frame.minY) })
  }

  /// The same for the rows that take clicks and speak to accessibility.
  var mounted: [String] {
    let rows = scroll.mountedRows
    return onScreen(
      rows.compactMap { row in row.textLayout.map { ($0, row.frame.minY) } }
        .sorted { $0.1 < $1.1 })
  }

  private func onScreen(_ rows: [(TextLayout, CGFloat)]) -> [String] {
    rows.compactMap { layout, y in
      let y = y - clip.bounds.minY
      guard y < clip.bounds.height, y + layout.size.height > 0 else { return nil }
      return "\(layout.attributedString.string)@\((y * 100).rounded() / 100)"
    }
  }
}

extension ViewportTests {
  /// Tiling again must never change the picture, or a skipped tile showed something stale.
  @Test(arguments: [false, true], [0, 46]) func drawingAheadIsNeverStale(
    detached: Bool, topInset: CGFloat
  ) {
    let view = Ahead()
    view.scroll.topInset = topInset
    view.scroll.detachesRows = detached
    view.apply(jump: "60")
    var seed: UInt64 = 7
    func random(_ count: Int) -> Int {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int(seed >> 33) % count
    }
    for step in 0..<1500 {
      switch random(24) {
      case 0:
        view.texts[random(view.texts.count)] += " edited \(step)"
        view.apply()
      case 1:
        // The reply being read grows, as it does while it streams.
        if let id = view.visible.last, let i = Int(id) { view.texts[i] += " streamed \(step)" }
        view.apply()
      case 2:
        view.texts.append("Appended \(step)")
        view.apply()
      case 3: view.apply(jump: String(random(view.texts.count)))
      case 4:
        view.scroll.setFrameSize(NSSize(width: 560 + random(5) * 20, height: 400 + random(5) * 20))
        view.scroll.layoutSubtreeIfNeeded()
      case 5: view.move(by: CGFloat(random(400)) / 100 - 2)
      default: view.move(by: CGFloat(random(90) - 45) * (random(8) == 0 ? 20 : 1))
      }
      #expect(!view.drawn.isEmpty && view.drawn == view.mounted, "step \(step)")
      #expect(view.surface?.frame.contains(view.clip.bounds) == true, "step \(step)")
      // Clicks, links and selection start from the row whose text is drawn under the pointer.
      for y in stride(from: view.clip.bounds.minY + 5, to: view.clip.bounds.maxY, by: 90) {
        let point = NSPoint(x: view.clip.bounds.midX, y: y)
        let inside = view.surface?.rows.first {
          let top = $0.1.y + (view.surface?.frame.minY ?? 0)
          return y >= top && y < top + $0.0.size.height
        }
        let hit = view.clip.hitTest(view.clip.convert(point, to: view.scroll))
        // The document forwards a press to a detached row.
        let row = detached ? view.scroll.mountedRow(atDocumentY: y) : hit
        if let inside {
          #expect((row as? AtlasRow)?.textLayout === inside.0, "step \(step)")
          #expect(!detached || hit === view.scroll.documentView, "step \(step)")
        }
      }
      // Near the end counts as following, and a pass then goes the rest of the way.
      let snaps =
        view.scroll.isFollowing
        && view.clip.bounds.maxY < view.scroll.documentView!.frame.height - 0.5
      if random(6) == 0, !snaps {
        let (drawn, visible) = (view.drawn, view.visible)
        view.scroll.needsLayout = true
        view.scroll.layoutSubtreeIfNeeded()
        #expect(view.drawn == drawn && view.visible == visible, "step \(step)")
      }
    }
    #expect(view.scroll.coveredMoves > 500)
  }

  /// Back up inside what is drawn after a pass at its far end: the rows there must have been
  /// mounted for that pass, however far down the bar pushes them.
  @Test func theRoomForABarIsMountedToo() {
    let view = Ahead()
    view.scroll.topInset = 120
    view.texts = (0..<120).map { "Row \($0)" }
    view.apply(jump: "60")
    for down in stride(from: 40, through: 64, by: 4) {
      view.apply(jump: "60")
      view.move(by: CGFloat(down))
      view.scroll.needsLayout = true
      view.scroll.layoutSubtreeIfNeeded()
      view.move(by: CGFloat(-down - 60))
      let drawn = view.drawn
      view.scroll.needsLayout = true
      view.scroll.layoutSubtreeIfNeeded()
      #expect(view.drawn == drawn, "\(down)")
    }
  }

  @Test func drawingAheadKeepsTextOverRowHighlights() throws {
    let view = Ahead()
    view.apply(jump: "60")
    view.move(by: 900)
    let page = try #require(view.scroll.documentView)
    let surface = try #require(view.surface)
    let position = try #require(page.subviews.firstIndex(of: surface))
    let rows = page.subviews.indices.filter { page.subviews[$0] is AtlasRow }
    #expect(!rows.isEmpty && rows.allSatisfy { $0 < position })
  }

  @Test func drawingAheadRedrawsRatherThanBlur() throws {
    let view = Ahead()
    view.apply(jump: "60")
    func offset() throws -> CGFloat {
      (view.clip.bounds.minY - (try #require(view.surface)).frame.minY) * 2
    }
    for delta in [0.24, 0.26, 3.5, -7.74, 12, 0.5, -0.3] {
      view.move(by: delta)
      let pixels = try offset()
      #expect(abs(pixels - pixels.rounded()) < 0.02, "moved by \(delta)")
    }
    // Whole pixels still reuse what is drawn.
    let before = view.scroll.coveredMoves
    view.move(by: 0.5)
    view.move(by: -1.5)
    #expect(view.scroll.coveredMoves == before + 2)
  }

  @Test func drawingAheadStaysInsideTheDocument() throws {
    let view = Ahead()
    for (jump, past) in [("0", -10.0), ("119", 10.0)] {
      view.apply(jump: jump)
      view.move(by: jump == "0" ? -1e6 : 1e6)
      let edge = view.clip.bounds.minY
      view.clip.scroll(to: NSPoint(x: 0, y: edge + past))
      #expect(view.surface?.frame.contains(view.clip.bounds.offsetBy(dx: 0, dy: past)) == true)
      #expect(view.clip.bounds.minY == edge, "past row \(jump)")
      #expect(view.drawn == view.mounted)
    }
  }

  @Test func switchingModesMovesTheTextToItsNewParent() throws {
    let view = Ahead()
    view.apply(jump: "60")
    view.scroll.liveAtlasID = view.visible.first
    view.scroll.usesRetainedStrips = true
    view.scroll.layoutSubtreeIfNeeded()
    #expect(view.surface == nil)
    let overlay = try #require(view.scroll.subviews.compactMap { $0 as? AtlasSurface }.first)
    #expect(overlay.frame == view.clip.frame)
    view.scroll.usesRetainedStrips = false
    view.scroll.layoutSubtreeIfNeeded()
    #expect(!view.scroll.subviews.contains { $0 is AtlasSurface })
    #expect(!view.drawn.isEmpty && view.drawn == view.mounted)
  }

  @Test func drawingAheadChecksItsPixelsAfterAScaleChange() {
    let view = Ahead()
    view.apply(jump: "60")
    view.scroll.layoutSubtreeIfNeeded()
    view.scroll.needsLayout = false
    view.scroll.viewDidChangeBackingProperties()
    #expect(view.scroll.needsLayout)
  }

  /// The benchmark's ceiling arm moves only a layer. It must put the text exactly where a
  /// real scroll does, or it measures a scroll nobody sees.
  @Test func movingTheLayerMatchesARealScroll() throws {
    let view = Ahead()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view.scroll
    view.scroll.wantsLayer = true
    view.apply(jump: "60")
    window.displayIfNeeded()
    let page = try #require(view.scroll.documentView?.layer)
    let clip = try #require(view.clip.layer)
    let scroll = try #require(view.scroll.layer)
    let point = CGPoint(x: 0, y: view.clip.bounds.minY + 100)
    let start = page.convert(point, to: scroll).y
    #expect(view.scroll.moveLayer(by: 12))
    #expect(view.scroll.benchmarkOverscanCovered)
    let moved = page.convert(point, to: scroll).y - start
    page.transform = CATransform3DIdentity
    #expect(!view.scroll.benchmarkOverscanCovered)
    view.clip.scroll(to: NSPoint(x: 0, y: view.clip.bounds.minY + 12))
    window.displayIfNeeded()
    #expect(clip.bounds.minY == view.clip.bounds.minY)
    #expect(abs(moved) == 12 && moved == page.convert(point, to: scroll).y - start)
  }

  @Test func aBarKeepsRoomOverTheFirstRow() throws {
    let scroll = CanvasScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
    var shown: [String] = []
    func apply(_ jump: String?) {
      scroll.apply(ids: (0..<40).map { "\($0)" }, jump: jump) { _, _, old in
        (old ?? NSView(), 36)
      } visible: {
        shown = $0
      }
      scroll.layoutSubtreeIfNeeded()
    }
    func top(_ y: CGFloat) -> CGFloat? {
      scroll.mountedRow(atDocumentY: y).map { $0.frame.minY - scroll.contentView.bounds.minY }
    }
    apply("0")
    let plain = try #require(scroll.documentView).frame.height
    scroll.topInset = 46
    apply("0")
    #expect(scroll.documentView?.frame.height == plain + 46)
    #expect(scroll.mountedRow(atDocumentY: 62)?.frame.minY == 62)
    #expect(scroll.mountedRow(atDocumentY: 61) == nil)
    // A jump stops under the bar, and names the row it stopped at first.
    apply("20")
    #expect(top(scroll.contentView.bounds.minY + 50) == 46)
    #expect(shown.first == "20")
    // The end stays the end.
    scroll.followEnd()
    apply(nil)
    #expect(scroll.contentView.bounds.maxY == scroll.documentView?.frame.height)
    #expect(shown.last == "39")
    for (height, isEmpty) in [(40.0, true), (46.0, true), (90.0, false)] {
      scroll.setFrameSize(NSSize(width: 400, height: height))
      apply("20")
      #expect(shown.isEmpty == isEmpty, "\(height)")
    }
  }

  @Test func detachedRowsJoinTheTreeWhenPressed() throws {
    let view = Ahead()
    view.scroll.detachesRows = true
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view.scroll
    view.apply(jump: "60")
    let page = try #require(view.scroll.documentView)
    func attached() -> [AtlasRow] { page.subviews.compactMap { $0 as? AtlasRow } }
    func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: type, location: page.convert(CGPoint(x: x, y: y), to: nil),
          modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
          eventNumber: 1, clickCount: 1, pressure: 1))
    }
    let row = try #require(view.scroll.mountedRows[2] as? PressedRow)
    let (x, y) = (row.frame.midX, row.frame.midY)
    // Looking for a view, as AppKit does for scrolling and pointer moves, attaches nothing.
    let hit = try #require(view.clip.hitTest(view.scroll.convert(NSPoint(x: x, y: y), from: page)))
    #expect(hit === page && attached().isEmpty && view.scroll.mountedRows.count > 3)
    hit.mouseDown(with: try event(.leftMouseDown, 1, y))
    hit.mouseUp(with: try event(.leftMouseUp, 1, y))
    #expect(attached().isEmpty, "The margin belongs to the document")
    hit.mouseDown(with: try event(.leftMouseDown, x, y))
    #expect(attached() == [row])
    hit.mouseDragged(with: try event(.leftMouseDragged, x + 20, y + 400))
    hit.mouseUp(with: try event(.leftMouseUp, x + 20, y + 400))
    #expect(row.received == ["down", "dragged", "up"])
    let surface = try #require(view.surface)
    #expect(page.subviews.firstIndex(of: row)! < page.subviews.firstIndex(of: surface)!)
    // Now it answers for itself.
    #expect(view.clip.hitTest(view.scroll.convert(NSPoint(x: x, y: y), from: page)) === row)
    let next = view.scroll.mountedRows[1]
    let menu = page.menu(for: try event(.rightMouseDown, next.frame.midX, next.frame.midY))
    #expect(menu?.title == "Row" && next.superview === page)
    // It leaves with its row, like any other.
    view.apply(jump: "0")
    #expect(attached().isEmpty && row.superview == nil)
  }

  @Test func aRestoredHighlightAttachesItsRow() throws {
    let view = Ahead()
    view.scroll.detachesRows = true
    view.highlighted = 61
    view.apply(jump: "60")
    let page = try #require(view.scroll.documentView)
    let attached = page.subviews.compactMap { $0 as? AtlasRow }
    #expect(attached.count == 1)
    #expect(attached.first?.textLayout?.attributedString.string.hasPrefix("Row 61 ") == true)
  }

  @Test func accessibilityFindsDetachedRows() throws {
    let view = Ahead()
    view.scroll.detachesRows = true
    view.apply(jump: "60")
    let page = try #require(view.scroll.documentView)
    // One row is there already, as after a click.
    let clicked = view.scroll.mountedRows[2]
    page.addSubview(clicked)
    let labels = {
      page.accessibilityChildren()?.compactMap { ($0 as? AtlasRow)?.accessibilityLabel() }
    }
    #expect(labels()?.count == view.scroll.mountedRows.count && (labels()?.count ?? 0) > 3)
    #expect(labels() == view.scroll.mountedRows.compactMap { $0.accessibilityLabel() })
    #expect(view.scroll.mountedRows.allSatisfy { $0.superview === page })
    // Rows that come later are ordinary views too.
    view.move(by: 2000)
    #expect(view.scroll.mountedRows.allSatisfy { $0.superview === page })
    #expect(labels()?.count == view.scroll.mountedRows.count)
  }

  @Test(arguments: [false, true]) func detachedRowsFollowTheWindowsAppearance(read: Bool) throws {
    let view = Ahead()
    view.scroll.detachesRows = true
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view.scroll
    // What the surface draws, not what the rows hold.
    func colors() throws -> Set<CGColor> {
      let key = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
      return Set(
        try #require(view.surface).rows.map {
          $0.0.attributedString.attribute(key, at: 0, effectiveRange: nil) as! CGColor
        })
    }
    window.appearance = NSAppearance(named: .aqua)
    view.apply(jump: "60")
    // Rows an accessibility client attached inherit again, rows it never saw included.
    if read { _ = view.scroll.documentView?.accessibilityChildren() }
    for name in [NSAppearance.Name.darkAqua, .aqua, .darkAqua] {
      let appearance = try #require(NSAppearance(named: name))
      window.appearance = appearance
      view.scroll.layoutSubtreeIfNeeded()
      var expected: CGColor?
      appearance.performAsCurrentDrawingAppearance { expected = NSColor.labelColor.cgColor }
      #expect(try colors() == [try #require(expected)])
      view.move(by: 700)
      #expect(try colors() == [try #require(expected)])
      #expect(view.drawn == view.mounted)
    }
    #expect(view.scroll.mountedRows.allSatisfy { ($0.superview == nil) == !read })
  }

  @Test func pixelsAlignToEachDisplaysScale() {
    let drawn = CGRect(x: 0, y: 100, width: 640, height: 608)
    let half = CGRect(x: 0, y: 164.5, width: 640, height: 480)
    #expect(CanvasScrollView.aligned(drawn, to: half, scale: 2))
    #expect(!CanvasScrollView.aligned(drawn, to: half, scale: 1))
    #expect(CanvasScrollView.aligned(drawn, to: half.offsetBy(dx: 0, dy: 0.5), scale: 1))
  }

  @Test func drawingAheadIsOffUnlessAsked() {
    #expect(!CanvasScrollView(frame: .zero).drawsAhead)
  }
}

extension ViewportTests {
  /// Rows above are measured as they come near. What is on screen must move by the wheel's
  /// distance and nothing else while that happens.
  @Test(arguments: [false, true]) func scrollingUpIntoUnmeasuredRowsNeverJumps(ahead: Bool) throws {
    let view = Ahead()
    view.scroll.drawsAhead = ahead
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view.scroll
    view.apply(jump: "100")
    func positions() -> [String: CGFloat] {
      var found: [String: CGFloat] = [:]
      for row in view.scroll.documentView!.subviews.compactMap({ $0 as? AtlasRow }) {
        if let text = row.textLayout?.attributedString.string {
          found[text] = row.frame.minY - view.clip.bounds.minY
        }
      }
      return found
    }
    var before = positions()
    // Several events can arrive before AppKit applies the first, or between its passes.
    let gestures: [[Int32]] = [
      [30], [30, 30, 30], [37, 41, 63, 9, -13, -110, -27], [120, -60, 90], [-20, 200],
    ]
    for tick in 0..<30 {
      let gesture = gestures[tick % gestures.count]
      for (n, delta) in gesture.enumerated() {
        let cg = try #require(
          CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel,
            wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
        view.scroll.scrollWheel(with: try #require(NSEvent(cgEvent: cg)))
        if (tick + n) % 3 != 0 { RunLoop.main.run(until: Date().addingTimeInterval(0.003)) }
      }
      RunLoop.main.run(until: Date().addingTimeInterval(0.03))
      let expected = CGFloat(gesture.reduce(0, +))
      let after = positions()
      let shifts = Set(after.compactMap { text, y in before[text].map { y - $0 } })
      #expect(shifts == [expected], "tick \(tick)")
      before = after
    }
  }
}

extension ViewportTests {
  /// A long run of client views has no text to draw. Its small moves skip tiling all the same,
  /// and text that comes back is drawn again.
  @Test func movesStayCoveredWhereThereIsNoText() throws {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    scroll.drawsAhead = true
    scroll.detachesRows = true
    var visible: [String] = []
    scroll.apply(ids: (0..<60).map(String.init), jump: "0") { i, width, old in
      guard i < 10 else { return (old ?? NSView(), 60) }
      let row = old as? AtlasRow ?? AtlasRow(frame: .zero)
      return (row, row.configureAtlas(NSAttributedString(string: "row \(i)"), width: width))
    } visible: {
      visible = $0
    }
    let page = try #require(scroll.documentView)
    let surface = try #require(page.subviews.compactMap { $0 as? AtlasSurface }.first)
    func move(to y: CGFloat) {
      scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
      scroll.reflectScrolledClipView(scroll.contentView)
    }
    move(to: 1500)
    #expect(surface.isHidden)
    let covered = scroll.coveredMoves
    let first = visible.first
    // Rows measured on the way moved the clip, so step from where it is.
    for _ in 1...5 { move(to: scroll.contentView.bounds.minY + 12) }
    #expect(scroll.coveredMoves == covered + 5)
    #expect(visible.first != first)
    move(to: 0)
    #expect(!surface.isHidden && surface.superview === page)
    #expect(surface.rows.contains { $0.0.attributedString.string == "row 0" })
  }

  /// Rows taller than the index's estimate, a row that grows, a new width and a row that
  /// changes renderer: none may leave a prepared view on screen, or in the tree unowned.
  @Test(arguments: [0, Double.infinity]) func preparedRowsStayOutOfSight(split: Double) throws {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    scroll.drawsAhead = true
    scroll.detachesRows = true
    scroll.spreadsMounts = true
    scroll.splitsMountsOver = split
    var heights: [Int: CGFloat] = [:]
    var views: [Int: NSView] = [:]
    let ids = (0..<120).map(String.init)
    func apply(jump: String? = nil) {
      scroll.apply(ids: ids, jump: jump) { i, _, _ in
        let view = views[i] ?? NSView()
        views[i] = view
        return (view, heights[i] ?? (i % 3 == 0 ? 500 : 60))
      } visible: { _ in
      }
    }
    let page = try #require(scroll.documentView)
    func check(_ line: Int = #line) {
      let shown = scroll.contentView.bounds
      let known = scroll.mountedIDs.union(scroll.preparedIDs).compactMap { views[Int($0)!] }
      for id in scroll.preparedIDs {
        #expect(!views[Int(id)!]!.frame.intersects(shown), "row \(id), line \(line)")
      }
      for view in page.subviews where !(view is AtlasSurface) {
        #expect(known.contains { $0 === view }, "unowned view, line \(line)")
      }
    }
    apply(jump: "40")
    for step in [24.0, -24] {
      for _ in 0..<80 {
        let y = scroll.contentView.bounds.minY + step
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        check()
      }
      // As many rows ready as there may be: the next moves prepare, and so place, none.
      for _ in 0..<8 {
        let y = scroll.contentView.bounds.minY + (step > 0 ? 1 : -1)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
      }
      check()
      #expect(!scroll.preparedIDs.isEmpty)
      // A card on screen opens, then closes again.
      let on = try #require(
        // The set's own order changes from run to run.
        scroll.mountedIDs.compactMap(Int.init).sorted().first {
          views[$0]!.frame.intersects(scroll.contentView.bounds)
        })
      let old = heights[on]
      for height in [900, 30, old] {
        heights[on] = height
        apply()
        check()
        // The rows beside it are where they will be shown, not where they were.
        let ready = scroll.preparedIDs.compactMap(Int.init).filter { $0 > on }.sorted()
        let below = try #require(scroll.mountedIDs.compactMap(Int.init).max())
        for (i, id) in ready.enumerated() {
          let above = views[i == 0 ? below : ready[i - 1]]!.frame.maxY
          #expect(views[id]!.frame.minY == above + 14)
        }
      }
    }
    // Another renderer takes over a prepared row.
    for _ in 0..<8 {
      let y = scroll.contentView.bounds.minY - 1
      scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
    }
    let ready = try #require(scroll.preparedIDs.compactMap(Int.init).min())
    let replaced = try #require(views[ready])
    views[ready] = NSView()
    apply(jump: "\(ready)")
    #expect(replaced.superview == nil)
    check()
    scroll.setFrameSize(NSSize(width: 500, height: 480))
    scroll.layoutSubtreeIfNeeded()
    check()
  }

  /// Output that arrives with a finger resting on the trackpad, at the end, is still followed.
  @Test func aLiveScrollThatNeverLeftTheEndKeepsFollowing() {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    scroll.drawsAhead = true
    func apply(_ count: Int) {
      scroll.apply(ids: (0..<count).map(String.init), jump: nil) { _, _, old in
        (old ?? NSView(), 60)
      } visible: { _ in
      }
    }
    func post(_ name: Notification.Name) {
      NotificationCenter.default.post(name: name, object: scroll)
    }
    apply(40)
    post(NSScrollView.willStartLiveScrollNotification)
    apply(45)
    #expect(!scroll.isNearEnd, "Held back while the scroll lasts")
    post(NSScrollView.didEndLiveScrollNotification)
    #expect(scroll.isFollowing)
    scroll.layoutSubtreeIfNeeded()
    #expect(scroll.isNearEnd)
    // Scrolled away during the gesture, it stays away.
    post(NSScrollView.willStartLiveScrollNotification)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY - 300))
    apply(50)
    post(NSScrollView.didEndLiveScrollNotification)
    #expect(!scroll.isFollowing)
  }

  /// A row slow to measure goes into the tree on the move after, which measures nothing, and
  /// a pass that needs it first takes it as it is.
  @Test func aSlowRowIsMeasuredAndMountedOnDifferentMoves() throws {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    scroll.drawsAhead = true
    scroll.detachesRows = true
    scroll.spreadsMounts = true
    scroll.splitsMountsOver = 0
    var asked: [Int] = []
    var views: [Int: NSView] = [:]
    let ids = (0..<200).map(String.init)
    var attachedWhenAsked: Bool?
    scroll.apply(ids: ids, jump: "100") { i, _, _ in
      asked.append(i)
      let view = views[i] ?? NSView()
      views[i] = view
      if view.identifier != nil, attachedWhenAsked == nil {
        attachedWhenAsked = view.superview != nil
      }
      return (view, 46)
    } visible: { _ in
    }
    func move(by y: CGFloat) {
      scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY + y))
    }
    move(by: 200)
    let edge = try #require(scroll.mountedIDs.compactMap(Int.init).max())
    asked = []
    let covered = scroll.coveredMoves
    move(by: 1)
    #expect(asked == [edge + 1] && views[edge + 1]?.superview == nil)
    move(by: 1)
    #expect(asked == [edge + 1] && views[edge + 1]?.superview === scroll.documentView)
    move(by: 1)
    #expect(asked == [edge + 1, edge + 2] && views[edge + 2]?.superview == nil)
    #expect(scroll.coveredMoves == covered + 3)
    // A pass shows it before its turn came, in the tree by the time it is asked for again.
    views[edge + 2]?.identifier = .init("waiting")
    move(by: 200)
    #expect(attachedWhenAsked == true)
    #expect(scroll.mountedIDs.contains("\(edge + 2)"))
    #expect(views[edge + 2]?.superview === scroll.documentView)
    // Its turn, when it comes, is another row's.
    asked = []
    move(by: 1)
    #expect(asked.count == 1)
  }

  /// Each move that needs no tiling mounts one row the next pass will want, out of sight, and
  /// changes nothing about where the rows on screen are.
  @Test func coveredMovesPrepareTheRowsAhead() throws {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    scroll.drawsAhead = true
    scroll.detachesRows = true
    scroll.spreadsMounts = true
    var asked: [Int] = []
    var views: [Int: NSView] = [:]
    func apply(_ ids: [String], jump: String?) {
      scroll.apply(ids: ids, jump: jump) { i, _, _ in
        asked.append(i)
        let view = views[i] ?? NSView()
        views[i] = view
        return (view, 46)
      } visible: { _ in
      }
    }
    let ids = (0..<200).map(String.init)
    apply(ids, jump: "100")
    func move(by y: CGFloat) {
      scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY + y))
    }
    for heading in [1, -1] {
      // Settle on a fresh pass, then step inside what it drew.
      move(by: CGFloat(heading) * 200)
      let mounted = scroll.mountedIDs
      let numbers = mounted.compactMap(Int.init)
      let edge = try #require(heading > 0 ? numbers.max() : numbers.min())
      let on = try #require(scroll.mountedRow(atDocumentY: scroll.contentView.bounds.midY))
      let frame = on.frame
      asked = []
      let covered = scroll.coveredMoves
      move(by: CGFloat(heading) * 4)
      move(by: CGFloat(heading) * 4)
      #expect(scroll.coveredMoves == covered + 2)
      #expect(asked == [edge + heading, edge + 2 * heading])
      #expect(scroll.mountedIDs == mounted && on.frame == frame)
      for i in asked {
        let view = try #require(views[i])
        #expect(view.superview === scroll.documentView)
        #expect(!view.frame.intersects(scroll.contentView.bounds))
        #expect(scroll.preparedIDs.contains("\(i)"))
      }
      // The pass that needs them takes them as they are.
      let ready = asked
      move(by: CGFloat(heading) * 200)
      #expect(ready.allSatisfy { scroll.mountedIDs.contains("\($0)") })
      #expect(scroll.preparedIDs.isDisjoint(with: scroll.mountedIDs))
    }
    // No more than a few, and none kept once the reader is elsewhere.
    for _ in 0..<12 { move(by: -1) }
    #expect(scroll.preparedIDs.count <= 4)
    let left = scroll.preparedIDs.compactMap { views[Int($0)!] }
    apply(ids, jump: "20")
    #expect(scroll.preparedIDs.isEmpty)
    #expect(left.allSatisfy { $0.superview == nil })
    // Rows that go away take their prepared views with them.
    move(by: 4)
    #expect(!scroll.preparedIDs.isEmpty)
    apply(["0"], jump: nil)
    #expect(scroll.preparedIDs.isEmpty)
  }
}

extension ViewportTests {
  @Test func followingIsKeptNotReadOffTheClip() {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    let clip = scroll.contentView
    func show(_ count: Int, jump: String? = nil) {
      scroll.apply(ids: (0..<count).map(String.init), jump: jump) { _, _, old in
        (old ?? NSView(), 46)
      } visible: { _ in
      }
    }
    func end() -> CGFloat { scroll.documentView!.frame.height }
    func post(_ name: Notification.Name) {
      NotificationCenter.default.post(name: name, object: scroll)
    }
    show(100)
    #expect(scroll.isFollowing && clip.bounds.maxY == end())
    // A composer that grows takes height from the bottom. Nobody scrolled.
    scroll.setFrameSize(NSSize(width: 640, height: 400))
    scroll.layoutSubtreeIfNeeded()
    show(101)
    #expect(scroll.isFollowing && clip.bounds.maxY == end())
    // A jump to a late row lands at the end without following it.
    show(101, jump: "100")
    let landed = clip.bounds.minY
    #expect(clip.bounds.maxY == end() && !scroll.isFollowing)
    show(110)
    #expect(clip.bounds.minY == landed)
    scroll.followEnd()
    #expect(scroll.isFollowing && clip.bounds.maxY == end())
    // A slow scroll away is not pulled back while the fingers are down.
    post(NSScrollView.willStartLiveScrollNotification)
    clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY - 1))
    let held = clip.bounds.minY
    show(111)
    #expect(clip.bounds.minY == held)
    clip.scroll(to: NSPoint(x: 0, y: held - 200))
    post(NSScrollView.didEndLiveScrollNotification)
    #expect(!scroll.isFollowing)
    // Resting near the end follows it again.
    post(NSScrollView.willStartLiveScrollNotification)
    clip.scroll(to: NSPoint(x: 0, y: end() - clip.bounds.height - 20))
    #expect(!scroll.isFollowing)
    post(NSScrollView.didEndLiveScrollNotification)
    scroll.layoutSubtreeIfNeeded()
    #expect(scroll.isFollowing && clip.bounds.maxY == end())
  }

  /// A log or a list rather than a conversation: rows edge to edge, opened at the top.
  @Test func aListFillsTheWidthAndDoesNotFollow() throws {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 1200, height: 400))
    scroll.horizontalMargin = 0
    scroll.verticalMargin = 0
    scroll.maximumRowWidth = .infinity
    scroll.rowSpacing = 0
    scroll.followsEnd = false
    let clip = scroll.contentView
    var visible: [String] = []
    var asked: Set<CGFloat> = []
    func show(_ count: Int, jump: String? = nil) {
      scroll.apply(ids: (0..<count).map(String.init), jump: jump) { _, width, old in
        asked.insert(width)
        return (old ?? NSView(), 20)
      } visible: {
        visible = $0
      }
    }
    func end() -> CGFloat { scroll.documentView!.frame.height }
    show(100)
    #expect(asked == [clip.bounds.width])
    #expect(clip.bounds.minY == 0 && visible.first == "0" && visible.count == 20)
    #expect(
      try #require(scroll.mountedRow(atDocumentY: 45)).frame
        == NSRect(x: 0, y: 40, width: clip.bounds.width, height: 20))
    show(100, jump: "50")
    #expect(visible.first == "50")
    #expect(scroll.mountedRow(atDocumentY: clip.bounds.minY)?.frame.minY == clip.bounds.minY)
    // At the end, by hand or by request, new rows leave the reader there.
    clip.scroll(to: NSPoint(x: 0, y: end() - 400))
    #expect(visible.last == "99" && !scroll.isFollowing)
    var last = visible
    show(110)
    #expect(visible == last)
    scroll.followEnd()
    #expect(clip.bounds.maxY == end() && !scroll.isFollowing)
    #expect(visible.last == "109")
    last = visible
    show(120)
    #expect(visible == last)
  }

  /// A full log drops its oldest rows on every append.
  @Test(arguments: [false, true]) func evictedHeadKeepsViewsHeightsAndPlace(ahead: Bool) throws {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    scroll.drawsAhead = ahead
    scroll.spreadsMounts = ahead
    let clip = scroll.contentView
    var made = 0
    var visible: [String] = []
    func show(_ range: Range<Int>) {
      let numbers = Array(range)
      scroll.apply(ids: numbers.map(String.init), jump: nil) { i, _, old in
        if old == nil { made += 1 }
        return (old ?? NSView(), CGFloat(20 + numbers[i] % 5 * 10))
      } visible: {
        visible = $0
      }
    }
    func end() -> CGFloat { scroll.documentView!.frame.height }
    show(0..<200)
    let last = made
    // Following: only the new rows are made.
    show(8..<208)
    #expect(scroll.isFollowing && clip.bounds.maxY == end() && visible.last == "207")
    #expect(made == last + 8)
    // Reading in the middle: the same rows stay at the same place, to the point.
    clip.scroll(to: NSPoint(x: 0, y: end() / 2 + 7))
    let before = visible
    let row = try #require(scroll.mountedRow(atDocumentY: clip.bounds.midY))
    let place = row.frame.minY - clip.bounds.minY
    made = 0
    for step in 2..<6 {
      show(step * 8..<200 + step * 8)
      #expect(visible == before && !scroll.isFollowing)
      #expect(scroll.mountedRow(atDocumentY: clip.bounds.midY) === row)
      #expect(row.frame.minY - clip.bounds.minY == place)
    }
    #expect(made == 0)
    let bar = try #require(scroll.verticalScroller).doubleValue
    #expect(abs(bar - clip.bounds.minY / (end() - clip.bounds.height)) < 0.001)
    // What was being read is evicted in the end: the oldest row left is shown.
    show(190..<390)
    #expect(clip.bounds.minY == 0 && visible.first == "190")
    #expect(!scroll.isFollowing && row.superview == nil)
  }

  /// Older history loaded above, or a filter that lets a row in: the text being read stays.
  @Test func rowsInsertedAboveLeaveTheReaderInPlace() throws {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    scroll.drawsAhead = true
    scroll.spreadsMounts = true
    let clip = scroll.contentView
    var ids = (100..<300).map { $0 }
    var visible: [String] = []
    func show() {
      let numbers = ids
      scroll.apply(ids: numbers.map(String.init), jump: nil) { i, _, old in
        (old ?? NSView(), CGFloat(20 + numbers[i] % 5 * 10))
      } visible: {
        visible = $0
      }
    }
    func place(_ id: Int) throws -> CGFloat {
      let slot = try #require(visible.firstIndex(of: String(id)))
      var row = try #require(scroll.mountedRow(atDocumentY: clip.bounds.minY))
      for _ in 0..<slot {
        row = try #require(scroll.mountedRow(atDocumentY: row.frame.maxY + scroll.rowSpacing + 1))
      }
      return row.frame.minY - clip.bounds.minY
    }
    show()
    // Every row has been measured once.
    while clip.bounds.minY > 0 {
      clip.scroll(to: NSPoint(x: 0, y: max(0, clip.bounds.minY - 300)))
    }
    clip.scroll(to: NSPoint(x: 0, y: 3_007))
    let before = visible
    let read = try #require(before.dropFirst(2).first.flatMap(Int.init))
    let at = try place(read)
    // One row in the middle, above; then fifty older ones; then a few of those above gone.
    ids.insert(999, at: 3)
    show()
    #expect(try visible == before && abs(place(read) - at) < 0.01)
    ids.insert(contentsOf: 50..<100, at: 0)
    show()
    #expect(try visible == before && abs(place(read) - at) < 0.01)
    ids.removeSubrange(10..<20)
    show()
    #expect(try visible == before && abs(place(read) - at) < 0.01)
    // The first row in sight goes: the next one holds the place.
    ids.removeAll { $0 == Int(before[0]) }
    show()
    #expect(try abs(place(read) - at) < 0.01)
    // Following is not reading: a change above leaves the end in sight.
    scroll.followEnd()
    ids.insert(998, at: 5)
    show()
    #expect(scroll.isFollowing && clip.bounds.maxY == scroll.documentView!.frame.height)
  }
}
#endif

/// What a canvas keeps while nobody can see it.
@MainActor
@Suite("Hidden surfaces", .serialized, .enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct HiddenSurfaceTests {
  private func canvas() throws -> (CanvasScrollView, AtlasSurface) {
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    scroll.layoutSubtreeIfNeeded()
    scroll.apply(ids: ["a"], jump: nil) { _, width, old in
      let row = old as? AtlasRow ?? AtlasRow()
      return (row, row.configureAtlas(NSAttributedString(string: "text"), width: width))
    } visible: { _ in
    }
    return (scroll, try #require(scroll.subviews.compactMap { $0 as? AtlasSurface }.first))
  }

  /// Off every screen: never visible, so nothing appears over the person's work.
  private func window(_ view: NSView) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: -5000, y: -5000, width: 400, height: 300), styleMask: [],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(view)
    return window
  }

  private func metalLayer(_ surface: AtlasSurface) -> CAMetalLayer? {
    surface.layer?.sublayers?.compactMap { $0 as? CAMetalLayer }.first
  }

  @Test func aHiddenWindowsDrawablesGoAndAreDrawnAgainBeforeItIsShown() throws {
    let (scroll, surface) = try canvas()
    let window = window(scroll)
    defer { window.close() }
    surface.updateLayer()
    #expect(surface.suspended && !surface.holdsDrawables)
    scroll.drawBeforeShown()
    #expect(!surface.cpu && surface.holdsDrawables)
    let first = try #require(metalLayer(surface))
    scroll.releaseDrawables()
    let second = try #require(metalLayer(surface))
    #expect(second !== first && first.superlayer == nil)
    #expect(surface.layer?.sublayers?.count == 1)
    #expect(!surface.holdsDrawables && surface.suspended)
    #expect(second.pixelFormat == first.pixelFormat && second.device === first.device)
    #expect(second.presentsWithTransaction && !second.isOpaque)
    // Nothing held: the layer stays.
    scroll.releaseDrawables()
    #expect(metalLayer(surface) === second)
    scroll.drawBeforeShown()
    #expect(!surface.cpu && surface.holdsDrawables)
    #expect(second.drawableSize.width > 1)
  }

  @Test func aViewLeftOutOfItsWindowLetsItsDrawablesGo() async throws {
    let delay = AtlasSurface.releaseDelay
    AtlasSurface.releaseDelay = .milliseconds(40)
    defer { AtlasSurface.releaseDelay = delay }
    let (scroll, surface) = try canvas()
    var windows: [NSWindow?] = []
    scroll.windowChanged = { windows.append($0) }
    let window = window(scroll)
    defer { window.close() }
    scroll.drawBeforeShown()
    #expect(surface.holdsDrawables)
    let first = try #require(metalLayer(surface))
    // Back before the delay: kept.
    scroll.removeFromSuperview()
    window.contentView?.addSubview(scroll)
    try await Task.sleep(for: .milliseconds(150))
    #expect(metalLayer(surface) === first)
    scroll.removeFromSuperview()
    let deadline = ContinuousClock.now + .seconds(5)
    while surface.holdsDrawables, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(!surface.holdsDrawables && metalLayer(surface) !== first)
    #expect(windows.map { $0 === window } == [true, false, true, false])
  }
}

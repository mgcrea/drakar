import AppKit
@testable import DrakarCanvas
import Testing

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
    #expect(CanvasScrollView.overscanFrame(clip: clip, previous: resized) == clip.insetBy(dx: 0, dy: -64))
  }

  @Test func onlyFirstTwoVerticalMovementsAccelerate() {
    var start = ScrollStart()
    func take(at time: TimeInterval, phase: NSEvent.Phase, momentum: NSEvent.Phase, moved: Bool) -> Bool {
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
      } visible: { _ in }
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
    } visible: { _ in }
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
    scroll.apply(ids: [], jump: nil) { _, _, _ in (NSView(), 0) } visible: { _ in }
    #expect(overlay.superview == nil)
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
      } visible: { _ in }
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
      } visible: { _ in }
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

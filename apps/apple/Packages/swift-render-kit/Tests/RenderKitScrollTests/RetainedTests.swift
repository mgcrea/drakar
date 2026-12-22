#if os(macOS)
import AppKit
@testable import RenderKitScroll
import Testing

// Retained strips: CanvasScrollView keeps each AtlasRow's drawn text so an unchanged row
// is not drawn again. The counter tests never open a window:
// retainedDraws counts strips drawn, retainedHits counts strips reattached from the
// cache (not a row reused in place), and retainedBytes is what the cache holds now,
// which may stay above zero until eviction.
//
// Content the scroll view has never seen (new text, new width) must always be drawn,
// however the cache is keyed, so the invalidation tests check that and nothing stricter.

/// Kept by CanvasScrollView after it scrolls off, so a jump back hands the same row back.
@MainActor private final class RetainedRow: AtlasRow, PreparedCanvasRow {
  var preparedCost = 4096
}

@MainActor
private final class Harness {
  let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
  var texts: [String: String] = [:]
  var visible: [String] = []
  var ids: [String] = []
  var widths: Set<CGFloat> = []
  var prepared = false

  init(retained: Bool = true) {
    scroll.usesRetainedStrips = retained
    scroll.layoutSubtreeIfNeeded()
  }

  func apply(_ ids: [String], jump: String? = nil) {
    self.ids = ids
    let texts = texts
    let prepared = prepared
    scroll.apply(ids: ids, jump: jump) { [unowned self] i, width, old in
      self.widths.insert(width)
      let row = old as? AtlasRow ?? (prepared ? RetainedRow(frame: .zero) : AtlasRow(frame: .zero))
      let string = texts[ids[i]] ?? "Row \(ids[i])"
      let text = NSAttributedString(
        string: string, attributes: [.font: NSFont.systemFont(ofSize: 13)])
      return (row, row.configureAtlas(text, width: width))
    } visible: { [unowned self] in
      self.visible = $0
    }
  }

  var draws: Int { scroll.retainedDraws }
  var hits: Int { scroll.retainedHits }
  var bytes: Int { scroll.retainedBytes }
}

private func rows(_ count: Int, prefix: String = "") -> [String] {
  (0..<count).map { "\(prefix)\($0)" }
}

@MainActor
@Suite(.serialized)
struct RetainedTests {
  @Test func firstShowDrawsEveryVisibleRow() {
    let h = Harness()
    #expect(h.draws == 0)
    #expect(h.bytes == 0)
    h.apply(rows(200), jump: "0")
    #expect(h.visible.first == "0")
    #expect(!h.visible.isEmpty)
    #expect(h.draws >= h.visible.count)
    #expect(h.bytes > 0)
  }

  @Test func repeatedIdenticalApplyReusesStrips() {
    let h = Harness()
    h.apply(rows(200), jump: "0")
    let draws = h.draws
    let bytes = h.bytes
    for _ in 0..<3 {
      h.apply(rows(200))
      #expect(h.draws == draws)
      #expect(h.bytes == bytes)
    }
  }

  @Test func smallScrollReusesMountedStrips() {
    let h = Harness()
    h.apply(rows(200), jump: "0")
    // The preload margin moves too. Warm the far edge before reversing.
    func move(to y: CGFloat) {
      h.scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
      h.scroll.reflectScrolledClipView(h.scroll.contentView)
      h.scroll.layoutSubtreeIfNeeded()
      #expect(h.scroll.contentView.bounds.minY == y)
    }
    move(to: 36)
    let draws = h.draws
    for y in [24.0, 12, 0, 12, 24, 36] { move(to: y) }
    #expect(h.draws == draws)
  }

  @Test func jumpBackToKeptRowsDrawsNothing() {
    let h = Harness()
    h.prepared = true
    h.apply(rows(1000), jump: "0")
    #expect(h.visible.first == "0")
    #expect(h.scroll.jump(to: "999"))
    #expect(h.visible.last == "999")
    // Both ends have been drawn once. Going back and forth only reuses them.
    #expect(h.scroll.jump(to: "0"))
    let draws = h.draws
    let hits = h.hits
    for _ in 0..<3 {
      #expect(h.scroll.jump(to: "999"))
      #expect(h.scroll.jump(to: "0"))
    }
    #expect(h.visible.first == "0")
    #expect(h.draws == draws)
    #expect(h.hits > hits)
  }

  @Test func changedTextIsDrawnAgain() throws {
    let h = Harness()
    h.apply(rows(200), jump: "0")
    let target = try #require(h.visible.dropFirst().first)
    var draws = h.draws
    h.texts[target] = "Changed text that this view has never shown"
    h.apply(rows(200))
    #expect(h.visible.contains(target))
    #expect(h.draws > draws)
    // The new text is now retained: the same snapshot again draws nothing.
    draws = h.draws
    h.apply(rows(200))
    #expect(h.draws == draws)
    // A second, different edit is drawn too, not served from the first.
    h.texts[target] = "Another text, also never shown"
    h.apply(rows(200))
    #expect(h.draws > draws)
  }

  @Test func newWidthRedrawsEveryVisibleRow() {
    let h = Harness()
    h.apply(rows(200), jump: "0")
    let before = h.widths
    var draws = h.draws
    h.scroll.setFrameSize(NSSize(width: 520, height: 480))
    h.scroll.layoutSubtreeIfNeeded()
    #expect(h.widths.count > before.count)
    #expect(!h.visible.isEmpty)
    #expect(h.draws - draws >= h.visible.count)
    // Settled at the new width: nothing more to draw.
    draws = h.draws
    h.apply(h.ids)
    #expect(h.draws == draws)
  }

  @Test func replacedSnapshotNeverShowsOldStrips() {
    let h = Harness()
    h.apply(rows(200, prefix: "a"), jump: "a0")
    let draws = h.draws
    // Same positions, other ids and other text: every visible row is new content.
    for id in rows(200, prefix: "b") { h.texts[id] = "Replacement \(id)" }
    h.apply(rows(200, prefix: "b"), jump: "b0")
    #expect(h.visible.first == "b0")
    #expect(h.draws - draws >= h.visible.count)
  }

  @Test func sameIdNewTextAfterTruncationIsDrawn() {
    let h = Harness()
    h.apply(rows(20), jump: "0")
    let draws = h.draws
    // Drop every row, then bring the same ids back with other text: a strip kept for
    // "3" must not stand in for the new "3".
    h.apply([])
    for id in rows(20) { h.texts[id] = "Second life of \(id)" }
    h.apply(rows(20), jump: "0")
    #expect(h.draws - draws >= h.visible.count)
  }

  @Test func emptySnapshotDrawsNothingAndHoldsNoMore() {
    let h = Harness()
    h.apply(rows(200), jump: "0")
    let draws = h.draws
    let bytes = h.bytes
    #expect(bytes > 0)
    h.apply([])
    #expect(h.visible.isEmpty)
    #expect(h.draws == draws)
    // Strips may stay cached until eviction, but emptying never adds any.
    #expect(h.bytes >= 0)
    #expect(h.bytes <= bytes)
  }

  @Test func longRowStaysBounded() throws {
    let h = Harness()
    let lines = (0..<3000).map { "Line \($0) of a very long tool output" }
    h.texts["long"] = lines.joined(separator: "\n")
    let ids = ["before", "long", "after"]
    h.apply(ids, jump: "long")
    #expect(h.visible.contains("long"))
    let width = try #require(h.widths.max())
    let page = try #require(h.scroll.documentView)
    // A single bitmap of the whole row at 1x would be width × height × 4 bytes.
    let whole = Int(width * page.frame.height * 4)
    #expect(page.frame.height > 20_000)
    #expect(h.draws > 0)
    #expect(h.bytes > 0)
    #expect(h.bytes < whole / 4)
    // Read through the row. Bytes stay bounded at every step; an unchanged view of it
    // draws nothing.
    var y = h.scroll.contentView.bounds.minY
    var peak = h.bytes
    for _ in 0..<12 {
      y += 2000
      h.scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
      h.scroll.reflectScrolledClipView(h.scroll.contentView)
      h.scroll.layoutSubtreeIfNeeded()
      peak = max(peak, h.bytes)
    }
    #expect(peak < whole / 4)
    let draws = h.draws
    h.apply(ids)
    #expect(h.draws == draws)
  }

  @Test func offByDefaultCountsNothing() {
    let h = Harness(retained: false)
    h.apply(rows(200), jump: "0")
    h.apply(rows(200))
    #expect(h.draws == 0)
    #expect(h.hits == 0)
    #expect(h.bytes == 0)
  }
}

/// Check actual pixels across the 256-point seams, including the tall-row
/// fast path and reuse after appending to the same logical row.
@Test @MainActor func retainedPixelsMatchFullLayout() throws {
  let h = Harness()
  let lines = (0..<90).map { "Ågjpqy — line \($0) 🟣" }
  for count in [89, 90] {
    h.texts["text"] = lines.prefix(count).joined(separator: "\n")
    h.apply(["text"], jump: "text")
    let page = try #require(h.scroll.documentView)
    let row = try #require(page.subviews.compactMap { $0 as? AtlasRow }.first)
    let layout = try #require(row.textLayout)
    let host = try #require(page.subviews.compactMap { $0 as? RetainedSurface }.first)
    let strips = try #require(host.layer?.sublayers)
    #expect(strips.count >= 2)
    if count == 90 { #expect(h.hits > 0) }
    for strip in strips {
      let image = (try #require(strip.contents)) as! CGImage
      let scale = strip.contentsScale
      let width = Int(strip.frame.width * scale)
      let height = Int(strip.frame.height * scale)
      #expect(image.width == width && image.height == height)
      func bitmap() throws -> CGContext {
        try #require(CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
      }
      let reference = try bitmap()
      reference.scaleBy(x: scale, y: scale)
      reference.translateBy(x: row.frame.minX - strip.frame.minX,
                            y: strip.frame.maxY - row.frame.minY - layout.size.height)
      layout.draw(in: reference)
      let actual = try bitmap()
      actual.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      let size = width * height * 4
      let a = UnsafeBufferPointer(start: actual.data!.assumingMemoryBound(to: UInt8.self), count: size)
      let b = UnsafeBufferPointer(start: reference.data!.assumingMemoryBound(to: UInt8.self), count: size)
      let matches = withExtendedLifetime((actual, reference)) {
        zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 2 }
      }
      #expect(matches)
    }
  }
}
#endif

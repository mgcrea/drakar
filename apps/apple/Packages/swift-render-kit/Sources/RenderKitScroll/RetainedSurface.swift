#if os(macOS)
import AppKit
import CoreText
import QuartzCore
import RenderKitText

/// Retained text for the canvas. The text of each row is cut into horizontal strips at most
/// `stripHeight` points tall, each drawn once with Core Text into a CGImage, and shown by a
/// CALayer placed in document space. Scrolling moves nothing: the strips scroll with the
/// document like the rows do, and only strips that come into the margin are drawn.
///
/// A strip's image is cached by what it shows rather than by row: the scale, the sub-pixel
/// phase of its origin, and the lines it holds (their characters and attributes, resolved
/// colours included, and their positions in the strip). A row moved by whole pixels keeps its
/// layers and moves them. A new layout (streamed text, new width, new appearance) reuses the
/// strips whose lines did not change and draws the rest. Images not on screen are evicted
/// oldest first past `budget` bytes; images on screen are never evicted.
///
/// The view is flipped and lives in the flipped document, so its coordinates are the
/// document's. AppKit sets `isGeometryFlipped` on a flipped view's layer, so the strip layers'
/// frames run top-down too; their images are drawn y-up and show upright.
final class RetainedSurface: NSView {
  /// Points. Times any backing scale (1, 1.5, 2, 3) this is a whole number of pixels, so
  /// every strip of a row starts at the same sub-pixel phase.
  nonisolated static let stripHeight: CGFloat = 256
  /// Lines whose boxes come this close to a strip are measured for ink reaching into it.
  nonisolated static let reach: CGFloat = 32
  /// Antialiasing past the glyph outlines.
  nonisolated static let inkPad: CGFloat = 1
  /// Past this many lines a row is drawn line by line, only the lines a strip holds, rather
  /// than through `TextLayout.draw`, which walks every line of the frame for every strip.
  nonisolated static let tallLineCount = 64
  nonisolated static let maxPixels = 16_384

  let budget: Int
  private(set) var failed = false
  private(set) var draws = 0
  private(set) var hits = 0
  private(set) var bytes = 0
  /// Called when the backing scale or window changes, so the owner tiles again.
  var onInvalidate: (() -> Void)?

  private var tick: UInt64 = 0
  private var cache: [StripKey: Entry] = [:]
  private var live: [LiveID: Live] = [:]
  private var bands: [ObjectIdentifier: LayoutBands] = [:]
  private var pool: [CALayer] = []
  private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

  init(budget: Int) {
    self.budget = budget
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .never
  }

  required init?(coder: NSCoder) { nil }

  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() {}
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    onInvalidate?()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { onInvalidate?() }
  }

  /// Shows the text of `rows` near `viewport`, in the document's coordinates.
  ///
  /// Drawing has hysteresis. Nothing is drawn while every strip within `need` points of the
  /// viewport is on screen or cached; once one is missing, every strip within `margin`
  /// points is drawn in the same pass, so a slow scroll draws in batches rather than a strip
  /// on most frames. Strips on screen within `margin` stay; the rest leave the layer tree.
  func show(
    _ rows: [AtlasRow], viewport: CGRect, need: CGFloat, margin: CGFloat, documentSize: CGSize
  ) {
    let size = CGRect(origin: .zero, size: documentSize)
    if frame != size { frame = size }
    // Headless (no window) draws at 1x; a window arriving calls onInvalidate to redraw.
    let scale = window?.backingScaleFactor ?? 1
    guard let host = layer, scale > 0 else { return }
    tick &+= 1
    var seen: [ObjectIdentifier: LayoutBands] = [:]
    let placed = rows.compactMap { row -> Placement? in
      guard let layout = row.textLayout, layout.size.height > 0, !layout.lines.isEmpty else {
        return nil
      }
      let id = ObjectIdentifier(layout)
      let memo = seen[id] ?? bands[id] ?? LayoutBands(layout)
      seen[id] = memo
      return Placement(memo: memo, origin: row.frame.origin, scale: scale)
    }
    bands = seen

    // Pass 1: is anything near the viewport neither on screen nor cached?
    var mustDraw = false
    search: for item in placed {
      for band in item.bands(viewport.minY - need, viewport.maxY + need) {
        if let current = live[item.id(band)], current.matches(item) { continue }
        guard let key = item.key(band, viewport.minY - need, viewport.maxY + need) else {
          continue
        }
        if cache[key] == nil {
          mustDraw = true
          break search
        }
      }
    }

    // Pass 2: place everything within the margin; draw only when pass 1 asked for it.
    let low = viewport.minY - margin
    let high = viewport.maxY + margin
    var next: [LiveID: Live] = [:]
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    for item in placed {
      for band in item.bands(low, high) {
        let id = item.id(band)
        if let current = live[id], current.matches(item) {
          if current.baseX != item.baseX || current.baseY != item.baseY {
            current.layer.frame = current.entry.frame(
              baseX: item.baseX, baseY: item.baseY, scale: scale)
          }
          current.entry.lastUse = tick
          next[id] = Live(
            layer: current.layer, layout: item.memo.layout, key: current.key,
            entry: current.entry, baseX: item.baseX, baseY: item.baseY)
          live[id] = nil
          continue
        }
        guard let key = item.key(band, low, high) else { continue }
        let entry: Entry
        if let cached = cache[key] {
          entry = cached
          hits += 1
        } else if mustDraw, let descriptor = item.memo.descriptor(band, count: item.count),
          let drawn = Self.rasterize(item.memo.layout, descriptor, key)
        {
          entry = drawn
          cache[key] = drawn
          bytes += drawn.bytes
          draws += 1
        } else {
          // A missing prefetched strip is fine. Never leave a required strip blank.
          if mustDraw { failed = true }
          continue
        }
        entry.lastUse = tick
        let strip = live.removeValue(forKey: id)?.layer ?? pool.popLast() ?? Self.makeLayer()
        strip.contents = entry.image
        strip.contentsScale = scale
        strip.frame = entry.frame(baseX: item.baseX, baseY: item.baseY, scale: scale)
        if strip.superlayer !== host { host.addSublayer(strip) }
        next[id] = Live(
          layer: strip, layout: item.memo.layout, key: key, entry: entry, baseX: item.baseX,
          baseY: item.baseY)
      }
    }
    for (_, gone) in live { recycle(gone.layer) }
    live = next
    evict()
  }

  /// Drops every layer and image. Counters keep counting.
  func clear() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (_, item) in live { item.layer.removeFromSuperlayer() }
    for strip in pool { strip.removeFromSuperlayer() }
    CATransaction.commit()
    live.removeAll()
    pool.removeAll()
    cache.removeAll()
    bands.removeAll()
    bytes = 0
  }

  private func recycle(_ strip: CALayer) {
    strip.removeFromSuperlayer()
    strip.contents = nil
    if pool.count < 32 { pool.append(strip) }
  }

  private func evict() {
    guard bytes > budget else { return }
    let idle = cache.filter { $0.value.lastUse != tick }.sorted {
      $0.value.lastUse < $1.value.lastUse
    }
    for (key, entry) in idle {
      guard bytes > budget else { break }
      cache[key] = nil
      bytes -= entry.bytes
    }
  }

  private static func makeLayer() -> CALayer {
    let strip = CALayer()
    strip.actions = [
      "contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull(),
      "onOrderIn": NSNull(), "onOrderOut": NSNull(), "sublayers": NSNull(),
    ]
    strip.contentsGravity = .resize
    strip.isOpaque = false
    strip.needsDisplayOnBoundsChange = false
    return strip
  }

  /// Draws one strip. Pixels are counted from the text's pixel base (the whole-pixel corner
  /// at or above-left of its top-left), y down; the bitmap itself is y up.
  private static func rasterize(_ layout: TextLayout, _ descriptor: Descriptor, _ key: StripKey)
    -> Entry?
  {
    let scale = key.scale
    let fx = CGFloat(key.phaseX) / 64
    let fy = CGFloat(key.phaseY) / 64
    let left = Int((fx + descriptor.left * scale).rounded(.down))
    let right = Int((fx + descriptor.right * scale).rounded(.up))
    let top = Int((fy + descriptor.top * scale).rounded())
    let bottom = Int((fy + descriptor.bottom * scale).rounded())
    let width = right - left
    let height = bottom - top
    guard width > 0, height > 0, width <= maxPixels, height <= maxPixels,
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
          | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    // Pixel y (down) maps to bitmap y (up) as `bottom - y`; the layout's own origin is the
    // bottom-left of its box, `fy + size.height * scale` pixels below the base.
    context.translateBy(
      x: fx - CGFloat(left), y: CGFloat(bottom) - fy - layout.size.height * scale)
    context.scaleBy(x: scale, y: scale)
    if layout.lines.count <= tallLineCount {
      layout.draw(in: context)
    } else {
      // What CTFrameDraw does, for the lines this strip holds only.
      context.textMatrix = .identity
      for index in descriptor.lines {
        let line = layout.lines[index]
        context.textPosition = line.origin
        CTLineDraw(line.line, context)
      }
    }
    guard let image = context.makeImage() else { return nil }
    return Entry(
      image: image, bytes: context.bytesPerRow * height, left: left, top: top, width: width,
      height: height)
  }
}

// MARK: - Bookkeeping

/// One row's text this pass: where it sits and the strips it splits into.
private struct Placement {
  let memo: LayoutBands
  let origin: CGPoint
  let scale: CGFloat
  let count: Int
  /// The whole-pixel corner at or above-left of the text's top-left, and how far past it
  /// the text starts, in 1/64 px.
  let baseX, baseY: CGFloat
  let phaseX, phaseY: Int

  init(memo: LayoutBands, origin: CGPoint, scale: CGFloat) {
    self.memo = memo
    self.origin = origin
    self.scale = scale
    count = max(1, Int((memo.layout.size.height / RetainedSurface.stripHeight).rounded(.up)))
    let ox = origin.x * scale
    let oy = origin.y * scale
    var baseX = ox.rounded(.down)
    var baseY = oy.rounded(.down)
    var phaseX = Int(((ox - baseX) * 64).rounded())
    var phaseY = Int(((oy - baseY) * 64).rounded())
    if phaseX == 64 {
      phaseX = 0
      baseX += 1
    }
    if phaseY == 64 {
      phaseY = 0
      baseY += 1
    }
    self.baseX = baseX
    self.baseY = baseY
    self.phaseX = phaseX
    self.phaseY = phaseY
  }

  func id(_ band: Int) -> LiveID { LiveID(layout: ObjectIdentifier(memo.layout), band: band) }

  /// The strips whose nominal band, widened by the ink reach, meets `low..<high`.
  func bands(_ low: CGFloat, _ high: CGFloat) -> Range<Int> {
    let reach = RetainedSurface.reach
    let step = RetainedSurface.stripHeight
    let height = memo.layout.size.height
    guard origin.y + height + reach >= low, origin.y - reach <= high else { return 0..<0 }
    let first = min(count - 1, max(0, Int(((low - reach - origin.y) / step).rounded(.down))))
    let last = max(0, min(count - 1, Int(((high + reach - origin.y) / step).rounded(.down))))
    return first <= last ? first..<(last + 1) : 0..<0
  }

  /// Nil for a strip with no lines or whose ink stays outside `low..<high`.
  func key(_ band: Int, _ low: CGFloat, _ high: CGFloat) -> StripKey? {
    guard let descriptor = memo.descriptor(band, count: count),
      origin.y + descriptor.bottom >= low, origin.y + descriptor.top <= high
    else { return nil }
    return StripKey(content: descriptor.content, scale: scale, phaseX: phaseX, phaseY: phaseY)
  }
}

private struct LiveID: Hashable {
  let layout: ObjectIdentifier
  let band: Int
}

/// A strip on screen. Holding the layout keeps its ObjectIdentifier from being reused.
private struct Live {
  let layer: CALayer
  let layout: TextLayout
  let key: StripKey
  let entry: Entry
  let baseX: CGFloat
  let baseY: CGFloat

  /// Same layout, scale and phase: the image still holds, at most the layer moves.
  func matches(_ item: Placement) -> Bool {
    layout === item.memo.layout && key.scale == item.scale && key.phaseX == item.phaseX
      && key.phaseY == item.phaseY
  }
}

private final class Entry {
  let image: CGImage
  let bytes: Int
  /// Pixels from the text's pixel base.
  let left, top, width, height: Int
  var lastUse: UInt64 = 0

  init(image: CGImage, bytes: Int, left: Int, top: Int, width: Int, height: Int) {
    self.image = image
    self.bytes = bytes
    self.left = left
    self.top = top
    self.width = width
    self.height = height
  }

  func frame(baseX: CGFloat, baseY: CGFloat, scale: CGFloat) -> CGRect {
    CGRect(
      x: (baseX + CGFloat(left)) / scale, y: (baseY + CGFloat(top)) / scale,
      width: CGFloat(width) / scale, height: CGFloat(height) / scale)
  }
}

private struct StripKey: Hashable {
  let content: Content
  let scale: CGFloat
  /// Sub-pixel phase of the text's top-left corner, in 1/64 px.
  let phaseX: Int
  let phaseY: Int
}

/// Everything a strip's pixels depend on besides scale and phase. Positions are in points,
/// relative to the text's left edge and to the strip's top.
private struct Content: Hashable {
  let text: NSAttributedString
  let marks: [LineMark]
  let layoutWidth: CGFloat
  let height: CGFloat
  let left: CGFloat
  let right: CGFloat
  /// The strip's top, relative to the text's top. Kept for its fraction of a pixel.
  let top: CGFloat
  /// Whether the whole layout is drawn (short rows) or only these lines (tall rows).
  let whole: Bool

  /// Compares the characters and attributes only once everything cheap matches.
  static func == (a: Content, b: Content) -> Bool {
    a.marks == b.marks && a.layoutWidth == b.layoutWidth && a.height == b.height
      && a.left == b.left && a.right == b.right && a.top == b.top && a.whole == b.whole
      && a.text.length == b.text.length && a.text.isEqual(to: b.text)
  }

  /// Geometry only: the text is never hashed. Two strips with the same line lengths and
  /// positions but different characters share a bucket and are told apart by `==`.
  func hash(into hasher: inout Hasher) {
    hasher.combine(text.length)
    hasher.combine(marks)
    hasher.combine(height)
    hasher.combine(top)
  }
}

private struct LineMark: Hashable {
  let length: Int
  let x: CGFloat
  /// Baseline, below the strip's top.
  let baseline: CGFloat
  let width: CGFloat
}

private struct Descriptor {
  let content: Content
  /// The lines drawn into the strip, top to bottom.
  let lines: [Int]
  /// Points from the text's top-left corner, y down.
  let left, right, top, bottom: CGFloat
}

/// The strips of one layout, worked out once per layout as they are needed.
private final class LayoutBands {
  let layout: TextLayout
  private var known: [Int: Descriptor?] = [:]

  init(_ layout: TextLayout) { self.layout = layout }

  func descriptor(_ band: Int, count: Int) -> Descriptor? {
    if let done = known[band] { return done }
    let made = make(band, count: count)
    known[band] = made
    return made
  }

  /// A strip holds every line whose box or ink reaches into its band. The first strip grows
  /// up and the last grows down to hold all ink past the text's box, and every strip is as
  /// wide as the ink of its lines, so no glyph overhang is cut.
  private func make(_ band: Int, count: Int) -> Descriptor? {
    let step = RetainedSurface.stripHeight
    let reach = RetainedSurface.reach
    let pad = RetainedSurface.inkPad
    let total = layout.size.height
    let nominalTop = band == 0 ? -CGFloat.infinity : CGFloat(band) * step
    let nominalBottom = band == count - 1 ? CGFloat.infinity : CGFloat(band + 1) * step
    let lines = layout.lines
    // Lines run top to bottom; y down, a line's baseline is at total - origin.y.
    var low = 0
    var high = lines.count
    while low < high {
      let mid = (low + high) / 2
      let line = lines[mid]
      if total - line.origin.y + line.descent < nominalTop - reach {
        low = mid + 1
      } else {
        high = mid
      }
    }
    var members: [Int] = []
    var top = band == 0 ? CGFloat(0) : nominalTop
    var bottom = band == count - 1 ? total : nominalBottom
    var minX = CGFloat.infinity
    var maxX = -CGFloat.infinity
    var index = low
    while index < lines.count {
      let line = lines[index]
      let baseline = total - line.origin.y
      if baseline - line.ascent > nominalBottom + reach { break }
      index += 1
      var lineTop = baseline - line.ascent
      var lineBottom = baseline + line.descent
      var lineLeft = line.origin.x
      var lineRight = line.origin.x + line.width
      let ink = CTLineGetBoundsWithOptions(line.line, .useGlyphPathBounds)
      if !ink.isNull, !ink.isEmpty {
        lineTop = min(lineTop, baseline - ink.maxY)
        lineBottom = max(lineBottom, baseline - ink.minY)
        lineLeft = min(lineLeft, line.origin.x + ink.minX)
        lineRight = max(lineRight, line.origin.x + ink.maxX)
      }
      lineTop -= pad
      lineBottom += pad
      guard lineBottom > nominalTop, lineTop < nominalBottom else { continue }
      members.append(index - 1)
      minX = min(minX, lineLeft - pad)
      maxX = max(maxX, lineRight + pad)
      if band == 0 { top = min(top, lineTop) }
      if band == count - 1 { bottom = max(bottom, lineBottom) }
    }
    guard let firstLine = members.first, let lastLine = members.last, maxX > minX else {
      return nil
    }
    top = top.rounded(.down)
    bottom = bottom.rounded(.up)
    let left = minX.rounded(.down)
    let right = maxX.rounded(.up)
    let marks = members.map { index in
      let line = lines[index]
      return LineMark(
        length: line.range.length, x: line.origin.x, baseline: total - line.origin.y - top,
        width: line.width)
    }
    let source = layout.attributedString
    let start = min(lines[firstLine].range.location, source.length)
    let stop = min(NSMaxRange(lines[lastLine].range), source.length)
    let text = source.attributedSubstring(
      from: NSRange(location: start, length: max(0, stop - start)))
    let content = Content(
      text: text, marks: marks, layoutWidth: layout.width, height: bottom - top, left: left,
      right: right, top: top, whole: lines.count <= RetainedSurface.tallLineCount)
    return Descriptor(
      content: content, lines: members, left: left, right: right, top: top, bottom: bottom)
  }
}
#endif

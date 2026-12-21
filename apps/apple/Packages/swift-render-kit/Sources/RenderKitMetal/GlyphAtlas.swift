import CoreGraphics
import CoreText
import Foundation
import Metal

/// Why a glyph or a frame was refused. Raw values are stable diagnostics keys, passed to
/// `RenderFrame.fail`; rename none of them.
enum RenderRefusal: String, Sendable {
  // The scale or the destination texture.
  case invalidScale
  case targetDevice
  case targetPixelFormat
  case targetSampleCount
  case targetTextureType
  case targetUsage
  // Text the glyph pass cannot place.
  case glyphRunsUnavailable
  case runMissingFont
  case runTextMatrix
  case runColorUnsupported
  case glyphPositionNonFinite
  // Glyphs the atlas cannot cache.
  case colorFontUnsupported
  case glyphTooLarge
  case glyphBoundsNonFinite
  case glyphRasterContext
  case colorPageAllocation
  /// The page has no room for a glyph not yet cached. The renderer then repacks into a
  /// fresh page, so a frame reports `oversizedScene` rather than this.
  case atlasFull
  /// The visible glyphs do not fit one fresh page.
  case oversizedScene
  /// The same rows at the same scale were found oversized before, so they were not retried.
  case oversizedSceneSkipped
  // Metal objects.
  case atlasAllocation
  case instanceBufferAllocation
  case commandBufferUnavailable
  case encoderUnavailable
}

/// A persistent atlas of rasterized glyphs, with two independent pages:
/// an r8Unorm coverage page (`texture`) for ordinary glyphs, and an rgba8Unorm page of
/// premultiplied sRGB colour (`colorTexture`) for colour glyphs such as emoji, made on
/// the first colour glyph.
///
/// Glyphs are rasterized by Core Text at the device pixel size (font size × scale),
/// with grayscale antialiasing and no font smoothing, then copied into a fresh region
/// of their page. Regions are only ever appended by each page's own shelf packer, never
/// reused or evicted, so an upload can never overwrite a cell a command buffer may still
/// sample. When either page is full, `isFull` turns true and `lookup` answers nil for
/// every glyph not yet cached, and the caller draws another way.
///
/// Horizontal subpixel positioning uses three phases: phase `p` rasterizes the glyph
/// shifted right by `p / 3` pixel. A caller with a pen at pixel x uses
/// `phase = min(2, Int((x - x.rounded(.down)) * 3))` and places the cell at
/// `x.rounded(.down) + offset.x`. Bitmap emoji use one phase and a rounded pen.
@MainActor
final class GlyphAtlas {
  struct Cell: Equatable {
    /// Pixels in the page, y down. Empty for glyphs that draw nothing (spaces).
    let rect: CGRect
    /// Top-left of `rect` relative to the baseline origin, in pixels, y down.
    let offset: CGPoint
    /// The cell is in `colorTexture`, premultiplied RGBA to draw as is, rather than
    /// coverage in `texture` to tint with the text colour.
    let isColor: Bool

    init(rect: CGRect, offset: CGPoint, isColor: Bool = false) {
      self.rect = rect
      self.offset = offset
      self.isColor = isColor
    }
  }

  /// A cell, or why there is none.
  enum Lookup {
    case cell(Cell)
    case refused(RenderRefusal)
  }

  static let phaseCount = 3
  /// Transparent pixels kept around each glyph so bilinear sampling never bleeds.
  private static let padding = 1
  /// Glyphs larger than this, in pixels on either side, are not cached.
  private static let maxGlyphSide = 256

  /// The coverage page, r8Unorm.
  private(set) var texture: any MTLTexture
  /// The colour page, rgba8Unorm holding premultiplied sRGB, capped at 4 MiB.
  /// nil until the first colour glyph is cached.
  private(set) var colorTexture: (any MTLTexture)?
  /// The side of the coverage page, in pixels.
  let size: Int
  /// True once a glyph found no room on its page. Stays true: no region is reclaimed.
  private(set) var isFull = false

  private struct FontKey: Hashable {
    let font: CTFont
    let scale: CGFloat
    static func == (a: FontKey, b: FontKey) -> Bool {
      a.scale == b.scale && CFEqual(a.font, b.font)
    }
    func hash(into hasher: inout Hasher) {
      hasher.combine(CFHash(font))
      hasher.combine(scale)
    }
  }

  private struct GlyphKey: Hashable {
    let font: FontKey
    let glyph: CGGlyph
    let phase: Int
  }

  /// Refusals remember glyphs that cannot be cached (too large, no colour page), so
  /// they are not rasterized again on every frame.
  private var cells: [GlyphKey: Lookup] = [:]
  private var scaledFonts: [FontKey: (font: CTFont, isColor: Bool, supported: Bool)] = [:]
  private var coveragePacker: ShelfPacker
  private var colorPacker: ShelfPacker
  /// Set when the colour page could not be made, so it is not tried on every glyph.
  private var colorPageFailed = false
  private let device: any MTLDevice
  private let grayColorSpace = CGColorSpaceCreateDeviceGray()
  private let rgbSpace = CGColorSpace(name: CGColorSpace.sRGB)!

  init?(device: any MTLDevice, size requested: Int = 2048) {
    let side = max(256, min(requested, 8192))
    guard
      let texture = Self.makePage(
        device: device, format: .r8Unorm, side: side, bytesPerPixel: 1,
        label: "RenderKit glyph atlas")
    else { return nil }
    self.device = device
    self.texture = texture
    self.size = side
    self.coveragePacker = ShelfPacker(size: side)
    self.colorPacker = ShelfPacker(size: min(1024, side))
  }

  /// The cell for a glyph at a scale and phase, rasterizing it on first use.
  /// nil when the atlas is full or the glyph cannot be cached. A glyph of a colour
  /// font (`.traitColorGlyphs`) answers a cell with `isColor` set, in `colorTexture`.
  func lookup(font: CTFont, glyph: CGGlyph, scale: CGFloat, phase: Int) -> Cell? {
    if case .cell(let cell) = resolve(font: font, glyph: glyph, scale: scale, phase: phase) {
      return cell
    }
    return nil
  }

  /// As `lookup`, saying why a glyph has no cell.
  func resolve(font: CTFont, glyph: CGGlyph, scale: CGFloat, phase: Int) -> Lookup {
    guard scale > 0, scale.isFinite else { return .refused(.invalidScale) }
    let fontKey = FontKey(font: font, scale: scale)
    let phase = min(max(phase, 0), Self.phaseCount - 1)
    let key = GlyphKey(font: fontKey, glyph: glyph, phase: phase)
    if let cached = cells[key] { return cached }
    if isFull { return .refused(.atlasFull) }

    let scaled = scaledFont(fontKey)
    // Other color fonts may mix foreground-dependent outlines and intrinsic color.
    if scaled.isColor && !scaled.supported {
      cells[key] = .refused(.colorFontUnsupported)
      return .refused(.colorFontUnsupported)
    }
    let result =
      scaled.isColor
      ? rasterizeColor(font: scaled.font, glyph: glyph)
      : rasterize(font: scaled.font, glyph: glyph, phase: phase)
    switch result {
    case .cell(let cell):
      cells[key] = .cell(cell)
      return .cell(cell)
    case .refused(let reason):
      cells[key] = .refused(reason)
      return .refused(reason)
    case .full:
      isFull = true
      return .refused(.atlasFull)
    }
  }

  // MARK: - Rasterizing

  private enum Outcome {
    case cell(Cell)
    case refused(RenderRefusal)
    case full
  }

  /// A glyph's pixel box, in y-up glyph space relative to the integer pen origin,
  /// padding included.
  private struct Box {
    let left: Int
    let bottom: Int
    let width: Int
    let height: Int
    var top: Int { bottom + height }
  }

  private enum Measure {
    case box(Box)
    case empty
    case refused(RenderRefusal)
  }

  private func scaledFont(_ key: FontKey) -> (font: CTFont, isColor: Bool, supported: Bool) {
    if let found = scaledFonts[key] { return found }
    let font = CTFontCreateCopyWithAttributes(
      key.font, CTFontGetSize(key.font) * key.scale, nil, nil)
    let isColor = CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)
    let supported = !isColor || CTFontCopyPostScriptName(font) as String == "AppleColorEmoji"
    let entry = (font: font, isColor: isColor, supported: supported)
    scaledFonts[key] = entry
    return entry
  }

  private func measure(font: CTFont, glyph: CGGlyph, shift: CGFloat) -> Measure {
    var glyph = glyph
    var bounds = CGRect.zero
    CTFontGetBoundingRectsForGlyphs(font, .default, &glyph, &bounds, 1)
    if bounds.isNull || bounds.isEmpty || bounds.width <= 0 || bounds.height <= 0 {
      return .empty
    }
    guard bounds.minX.isFinite, bounds.maxX.isFinite, bounds.minY.isFinite, bounds.maxY.isFinite
    else { return .refused(.glyphBoundsNonFinite) }

    let pad = Self.padding
    let left = Int((bounds.minX + shift).rounded(.down)) - pad
    let right = Int((bounds.maxX + shift).rounded(.up)) + pad
    let bottom = Int(bounds.minY.rounded(.down)) - pad
    let top = Int(bounds.maxY.rounded(.up)) + pad
    let width = right - left
    let height = top - bottom
    guard width > 0, height > 0 else { return .empty }
    guard width - 2 * pad <= Self.maxGlyphSide, height - 2 * pad <= Self.maxGlyphSide,
      width <= size, height <= size
    else { return .refused(.glyphTooLarge) }
    return .box(Box(left: left, bottom: bottom, width: width, height: height))
  }

  private func configure(_ context: CGContext) {
    context.setShouldAntialias(true)
    context.setAllowsAntialiasing(true)
    context.setShouldSmoothFonts(false)
    context.setAllowsFontSmoothing(false)
    context.setAllowsFontSubpixelPositioning(true)
    context.setShouldSubpixelPositionFonts(true)
    context.setAllowsFontSubpixelQuantization(false)
    context.setShouldSubpixelQuantizeFonts(false)
  }

  private func rasterize(font: CTFont, glyph: CGGlyph, phase: Int) -> Outcome {
    let shift = CGFloat(phase) / CGFloat(Self.phaseCount)
    let box: Box
    switch measure(font: font, glyph: glyph, shift: shift) {
    case .box(let found): box = found
    case .empty: return .cell(Cell(rect: .zero, offset: .zero))
    case .refused(let reason): return .refused(reason)
    }
    let width = box.width
    let height = box.height

    guard let origin = coveragePacker.allocate(width: width, height: height) else {
      return .full
    }

    var pixels = [UInt8](repeating: 0, count: width * height)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width, space: grayColorSpace,
          bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return false }
      configure(context)
      context.setFillColor(gray: 1, alpha: 1)
      var glyph = glyph
      var position = CGPoint(x: shift - CGFloat(box.left), y: -CGFloat(box.bottom))
      CTFontDrawGlyphs(font, &glyph, &position, 1, context)
      context.flush()
      return true
    }
    // The region stays allocated but unused: it is transparent and never sampled.
    guard drawn else { return .refused(.glyphRasterContext) }

    // A bitmap context's first row in memory is its top row: y down, as the atlas.
    pixels.withUnsafeBytes { bytes in
      texture.replace(
        region: MTLRegionMake2D(origin.x, origin.y, width, height), mipmapLevel: 0,
        withBytes: bytes.baseAddress!, bytesPerRow: width)
    }
    return .cell(
      Cell(
        rect: CGRect(x: origin.x, y: origin.y, width: width, height: height),
        offset: CGPoint(x: box.left, y: -box.top)))
  }

  /// Rasterizes a colour glyph as premultiplied sRGB RGBA.
  ///
  /// Core Text answers one font-wide box for every glyph of an sbix font such as Apple
  /// Color Emoji (at 13 pt: 0.37, -3.25 to 16.62, 13 for 😀 and 🇫🇷 alike), while the
  /// bitmap it draws lies inside that box, often well inside (a flag is 11 px tall
  /// there). So the glyph is drawn into the box, then cropped to the pixels it inked
  /// plus the padding, and only that crop is packed and uploaded. A glyph that inks
  /// nothing (a space) answers an empty cell and takes no room.
  private func rasterizeColor(font: CTFont, glyph: CGGlyph) -> Outcome {
    let shift: CGFloat = 0
    let box: Box
    switch measure(font: font, glyph: glyph, shift: shift) {
    case .box(let found): box = found
    case .empty: return .cell(Cell(rect: .zero, offset: .zero, isColor: true))
    case .refused(let reason): return .refused(reason)
    }
    let width = box.width
    let height = box.height
    let rowBytes = width * 4

    var pixels = [UInt8](repeating: 0, count: rowBytes * height)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: rowBytes, space: rgbSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.byteOrder32Big.rawValue)
      else { return false }
      configure(context)
      context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
      var glyph = glyph
      var position = CGPoint(x: shift - CGFloat(box.left), y: -CGFloat(box.bottom))
      CTFontDrawGlyphs(font, &glyph, &position, 1, context)
      context.flush()
      return true
    }
    guard drawn else { return .refused(.glyphRasterContext) }

    // The inked pixels, rows y down from the box's top row.
    var minX = width
    var maxX = -1
    var minY = height
    var maxY = -1
    pixels.withUnsafeBytes { bytes in
      for row in 0..<height {
        let base = row * rowBytes
        var inked = false
        for column in 0..<width where bytes[base + column * 4 + 3] != 0 {
          inked = true
          if column < minX { minX = column }
          if column > maxX { maxX = column }
        }
        if inked {
          if row < minY { minY = row }
          maxY = row
        }
      }
    }
    if maxX < 0 { return .cell(Cell(rect: .zero, offset: .zero, isColor: true)) }

    // The ink, copied into a buffer with its own transparent padding, so the border
    // holds even when the ink reaches the edge of the font's box.
    let pad = Self.padding
    let inkWidth = maxX - minX + 1
    let inkHeight = maxY - minY + 1
    let cellWidth = inkWidth + 2 * pad
    let cellHeight = inkHeight + 2 * pad
    let cellRowBytes = cellWidth * 4
    var cropped = [UInt8](repeating: 0, count: cellRowBytes * cellHeight)
    pixels.withUnsafeBytes { source in
      cropped.withUnsafeMutableBytes { target in
        for row in 0..<inkHeight {
          let from = (minY + row) * rowBytes + minX * 4
          let to = (pad + row) * cellRowBytes + pad * 4
          target.baseAddress!.advanced(by: to).copyMemory(
            from: source.baseAddress!.advanced(by: from), byteCount: inkWidth * 4)
        }
      }
    }

    guard let page = colorPage() else { return .refused(.colorPageAllocation) }
    guard let origin = colorPacker.allocate(width: cellWidth, height: cellHeight) else {
      return .full
    }
    cropped.withUnsafeBytes { bytes in
      page.replace(
        region: MTLRegionMake2D(origin.x, origin.y, cellWidth, cellHeight), mipmapLevel: 0,
        withBytes: bytes.baseAddress!, bytesPerRow: cellRowBytes)
    }
    // Rows of `pixels` run down from the box's top edge, which is `-box.top` y down.
    return .cell(
      Cell(
        rect: CGRect(x: origin.x, y: origin.y, width: cellWidth, height: cellHeight),
        offset: CGPoint(x: box.left + minX - pad, y: -box.top + minY - pad),
        isColor: true))
  }

  // MARK: - Pages

  private func colorPage() -> (any MTLTexture)? {
    if let colorTexture { return colorTexture }
    if colorPageFailed { return nil }
    guard
      let page = Self.makePage(
        device: device, format: .rgba8Unorm, side: colorPacker.size, bytesPerPixel: 4,
        label: "RenderKit colour glyph atlas")
    else {
      colorPageFailed = true
      return nil
    }
    colorTexture = page
    return page
  }

  /// A cleared page, so nothing undefined can ever be sampled.
  private static func makePage(
    device: any MTLDevice, format: MTLPixelFormat, side: Int, bytesPerPixel: Int,
    label: String
  ) -> (any MTLTexture)? {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: format, width: side, height: side, mipmapped: false)
    descriptor.usage = .shaderRead
    #if os(macOS)
      descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
    #else
      descriptor.storageMode = .shared
    #endif
    guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
    texture.label = label
    // Cleared in bands, so a colour page does not need a whole page of zeros at once.
    let rowBytes = side * bytesPerPixel
    let band = min(side, max(1, (1 << 20) / rowBytes))
    let zeros = [UInt8](repeating: 0, count: rowBytes * band)
    zeros.withUnsafeBytes { bytes in
      var y = 0
      while y < side {
        let rows = min(band, side - y)
        texture.replace(
          region: MTLRegionMake2D(0, y, side, rows), mipmapLevel: 0,
          withBytes: bytes.baseAddress!, bytesPerRow: rowBytes)
        y += rows
      }
    }
    return texture
  }
}

// MARK: - Packing

/// Appends regions to one square page in shelves; never hands a region out twice.
private struct ShelfPacker {
  private struct Shelf {
    let y: Int
    let height: Int
    var x: Int
  }

  let size: Int
  private var shelves: [Shelf] = []
  private var nextShelfY = 0

  init(size: Int) { self.size = size }

  /// A fresh region, never handed out before; nil when none is left.
  mutating func allocate(width: Int, height: Int) -> (x: Int, y: Int)? {
    guard width > 0, height > 0, width <= size, height <= size else { return nil }
    // Best fit among shelves tall enough and not much taller.
    var best: Int?
    for index in shelves.indices {
      let shelf = shelves[index]
      guard shelf.height >= height, shelf.height <= height + max(2, height / 4),
        shelf.x + width <= size
      else { continue }
      if let current = best, shelves[current].height <= shelf.height { continue }
      best = index
    }
    if let index = best {
      let x = shelves[index].x
      shelves[index].x += width
      return (x, shelves[index].y)
    }
    // Round shelf heights up a little so near sizes share one.
    let shelfHeight = min(size, height + min(4, height / 8))
    guard nextShelfY + shelfHeight <= size else {
      // Last resort: any shelf with room, however tall.
      for index in shelves.indices
      where shelves[index].height >= height && shelves[index].x + width <= size {
        let x = shelves[index].x
        shelves[index].x += width
        return (x, shelves[index].y)
      }
      return nil
    }
    shelves.append(Shelf(y: nextShelfY, height: shelfHeight, x: width))
    nextShelfY += shelfHeight
    return (0, shelves[shelves.count - 1].y)
  }
}

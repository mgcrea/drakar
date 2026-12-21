import CoreGraphics
import CoreText
import Foundation
import Metal
import RenderKitText
import Testing

@_spi(CanvasBench) @testable import RenderKitMetal

// MARK: - Fixtures

private let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
private let blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)

private func font(_ size: CGFloat = 24) -> CTFont {
  CTFontCreateWithName("Helvetica" as CFString, size, nil)
}

private func attributed(_ string: String, color: CGColor = red, size: CGFloat = 24)
  -> NSAttributedString
{
  NSAttributedString(
    string: string,
    attributes: [
      NSAttributedString.Key(kCTFontAttributeName as String): font(size),
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
    ])
}

private func glyph(_ character: Character, in font: CTFont) -> CGGlyph {
  var chars = Array(String(character).utf16)
  var glyphs = [CGGlyph](repeating: 0, count: chars.count)
  _ = CTFontGetGlyphsForCharacters(font, &chars, &glyphs, chars.count)
  return glyphs[0]
}

/// BGRA8 premultiplied pixels, row 0 = top, as produced by CoreGraphics through `TextLayout.draw`.
private struct Image {
  let width: Int
  let height: Int
  var pixels: [UInt8]

  func b(_ x: Int, _ y: Int) -> Int { Int(pixels[(y * width + x) * 4 + 0]) }
  func g(_ x: Int, _ y: Int) -> Int { Int(pixels[(y * width + x) * 4 + 1]) }
  func r(_ x: Int, _ y: Int) -> Int { Int(pixels[(y * width + x) * 4 + 2]) }
  func a(_ x: Int, _ y: Int) -> Int { Int(pixels[(y * width + x) * 4 + 3]) }

  /// Sum of alpha over a rectangle (x0..<x1, y0..<y1), y down.
  func mass(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Int {
    var total = 0
    for y in max(0, y0)..<min(height, y1) {
      for x in max(0, x0)..<min(width, x1) { total += a(x, y) }
    }
    return total
  }

  var totalMass: Int { mass(0, 0, width, height) }

  /// Bounding box of pixels whose alpha exceeds `threshold`.
  func inkBounds(threshold: Int = 64) -> (minX: Int, minY: Int, maxX: Int, maxY: Int)? {
    var minX = Int.max
    var minY = Int.max
    var maxX = Int.min
    var maxY = Int.min
    for y in 0..<height {
      for x in 0..<width where a(x, y) > threshold {
        minX = min(minX, x)
        maxX = max(maxX, x)
        minY = min(minY, y)
        maxY = max(maxY, y)
      }
    }
    return minX == .max ? nil : (minX, minY, maxX, maxY)
  }

  /// Alpha-weighted centroid in pixels, y down.
  var centroid: CGPoint {
    var sx = 0.0
    var sy = 0.0
    var sw = 0.0
    for y in 0..<height {
      for x in 0..<width {
        let w = Double(a(x, y))
        sx += w * (Double(x) + 0.5)
        sy += w * (Double(y) + 0.5)
        sw += w
      }
    }
    return sw == 0 ? .zero : CGPoint(x: sx / sw, y: sy / sw)
  }

  func meanAbsoluteAlphaDifference(_ other: Image) -> Double {
    precondition(width == other.width && height == other.height)
    var total = 0
    for i in stride(from: 3, to: pixels.count, by: 4) {
      total += abs(Int(pixels[i]) - Int(other.pixels[i]))
    }
    return Double(total) / Double(width * height)
  }
}

private func pixelSize(_ layout: TextLayout, scale: CGFloat) -> (Int, Int) {
  (Int((layout.size.width * scale).rounded(.up)), Int((layout.size.height * scale).rounded(.up)))
}

private func reference(_ layout: TextLayout, scale: CGFloat) throws -> Image {
  let (width, height) = pixelSize(layout, scale: scale)
  var pixels = [UInt8](repeating: 0, count: width * height * 4)
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  try pixels.withUnsafeMutableBytes { raw in
    let context = try #require(
      CGContext(
        data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
          | CGBitmapInfo.byteOrder32Little.rawValue))
    context.scaleBy(x: scale, y: scale)
    layout.draw(in: context)
  }
  return Image(width: width, height: height, pixels: pixels)
}

// MARK: - GPU helpers

@MainActor
private enum GPU {
  static let device: (any MTLDevice)? = MTLCreateSystemDefaultDevice()

  static var rendererAvailable: Bool {
    guard let device else { return false }
    return GlyphRenderer(device: device) != nil
  }

  static func makeTexture(
    width: Int, height: Int, format: MTLPixelFormat = .bgra8Unorm,
    storage: MTLStorageMode = .private
  ) throws -> any MTLTexture {
    let device = try #require(device)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: format, width: width, height: height, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = storage
    return try #require(device.makeTexture(descriptor: descriptor))
  }

  private static func blit(_ body: (any MTLBlitCommandEncoder) -> Void) throws {
    let device = try #require(device)
    let queue = try #require(device.makeCommandQueue())
    let commands = try #require(queue.makeCommandBuffer())
    let encoder = try #require(commands.makeBlitCommandEncoder())
    body(encoder)
    encoder.endEncoding()
    commands.commit()
    commands.waitUntilCompleted()
    #expect(commands.status == .completed)
  }

  /// Fills the texture with opaque green so a missing clear is visible.
  static func poison(_ texture: any MTLTexture) throws {
    let device = try #require(device)
    let bytesPerRow = texture.width * 4
    let length = bytesPerRow * texture.height
    let buffer = try #require(device.makeBuffer(length: length, options: .storageModeShared))
    let p = buffer.contents().assumingMemoryBound(to: UInt8.self)
    for i in stride(from: 0, to: length, by: 4) {
      p[i] = 0
      p[i + 1] = 255
      p[i + 2] = 0
      p[i + 3] = 255
    }
    try blit {
      $0.copy(
        from: buffer, sourceOffset: 0, sourceBytesPerRow: bytesPerRow, sourceBytesPerImage: length,
        sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
        to: texture, destinationSlice: 0, destinationLevel: 0,
        destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
    }
  }

  static func read(_ texture: any MTLTexture) throws -> Image {
    let device = try #require(device)
    let bytesPerRow = texture.width * 4
    let length = bytesPerRow * texture.height
    let buffer = try #require(device.makeBuffer(length: length, options: .storageModeShared))
    try blit {
      $0.copy(
        from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
        sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
        to: buffer, destinationOffset: 0, destinationBytesPerRow: bytesPerRow,
        destinationBytesPerImage: length)
    }
    let p = buffer.contents().assumingMemoryBound(to: UInt8.self)
    return Image(
      width: texture.width, height: texture.height,
      pixels: Array(UnsafeBufferPointer(start: p, count: length)))
  }

  /// Renders on the GPU into a poisoned texture of the layout's pixel size and reads it back.
  static func render(_ layout: TextLayout, scale: CGFloat, storage: MTLStorageMode = .private)
    throws -> Image
  {
    let device = try #require(device)
    let renderer = try #require(GlyphRenderer(device: device))
    let (width, height) = pixelSize(layout, scale: scale)
    let texture = try makeTexture(width: width, height: height, storage: storage)
    try poison(texture)
    #expect(renderer.render(layout, into: texture, scale: scale))
    return try read(texture)
  }
}

private let gpuAvailable = ConditionTrait.enabled("Metal device or GlyphRenderer unavailable") {
  await MainActor.run { GPU.rendererAvailable }
}

// MARK: - TextLayout geometry

@Suite("TextLayout geometry")
struct TextLayoutGeometryTests {
  @Test func singleLineFitsWithinWidth() {
    let layout = TextLayout(attributed("Hello"), width: 300)
    #expect(layout.size.width > 0)
    #expect(layout.size.width <= 300 + 0.5)
    #expect(layout.size.height > 0)
    #expect(CFArrayGetCount(CTFrameGetLines(layout.frame)) == 1)
  }

  @Test func heightCoversTheFont() {
    let f = font(24)
    let layout = TextLayout(attributed("Hg"), width: 300)
    let lineHeight = CTFontGetAscent(f) + CTFontGetDescent(f)
    #expect(layout.size.height >= lineHeight - 1)
    #expect(layout.size.height <= lineHeight * 2)
  }

  @Test func narrowWidthWrapsAndGrowsTaller() {
    let text = attributed("The quick brown fox jumps over the lazy dog again and again")
    let wide = TextLayout(text, width: 2000)
    let narrow = TextLayout(text, width: 120)
    #expect(CFArrayGetCount(CTFrameGetLines(wide.frame)) == 1)
    #expect(CFArrayGetCount(CTFrameGetLines(narrow.frame)) >= 3)
    #expect(narrow.size.height > wide.size.height * 2)
    #expect(narrow.size.width <= 120 + 0.5)
  }

  @Test func lineOriginsDescendInYUpSpace() {
    let layout = TextLayout(attributed("one\ntwo\nthree"), width: 300)
    let count = CFArrayGetCount(CTFrameGetLines(layout.frame))
    #expect(count == 3)
    var origins = [CGPoint](repeating: .zero, count: count)
    CTFrameGetLineOrigins(layout.frame, CFRange(location: 0, length: 0), &origins)
    for (upper, lower) in zip(origins, origins.dropFirst()) { #expect(upper.y > lower.y) }
    let pathBox = CTFrameGetPath(layout.frame).boundingBox
    for origin in origins {
      #expect(origin.y >= 0)
      #expect(origin.y <= pathBox.height)
    }
  }

  @Test func emptyStringIsFiniteAndDrawable() throws {
    let layout = TextLayout(NSAttributedString(string: ""), width: 100)
    #expect(layout.size.width >= 0 && layout.size.width.isFinite)
    #expect(layout.size.height >= 0 && layout.size.height.isFinite)
    let context = try #require(
      CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    layout.draw(in: context)
  }

  @Test func drawIsYUpWithFirstLineAtTop() throws {
    // Wide first line, single glyph on the second: ink must be heavy at the top and absent bottom-right.
    let layout = TextLayout(attributed("MMMMMMMMMM\nM"), width: 1000)
    let image = try reference(layout, scale: 2)
    let midY = image.height / 2
    let midX = image.width / 2
    #expect(
      image.mass(0, 0, image.width, midY) > image.mass(0, midY, image.width, image.height) * 3)
    #expect(image.mass(midX, midY, image.width, image.height) == 0)
    #expect(image.mass(0, midY, midX, image.height) > 0)
  }

  @Test func drawUsesTheForegroundColor() throws {
    let image = try reference(TextLayout(attributed("MMM", color: red), width: 400), scale: 2)
    var solid = 0
    for y in 0..<image.height {
      for x in 0..<image.width where image.a(x, y) > 200 {
        solid += 1
        #expect(image.r(x, y) > 180 && image.g(x, y) < 40 && image.b(x, y) < 40)
      }
    }
    #expect(solid > 50)
  }
}

// MARK: - GlyphAtlas

@MainActor
@Suite("GlyphAtlas", gpuAvailable)
struct GlyphAtlasTests {
  let atlas: GlyphAtlas
  let f = font(24)

  init() throws {
    let device = try #require(GPU.device)
    atlas = try #require(GlyphAtlas(device: device))
  }

  private func inBounds(_ rect: CGRect) -> Bool {
    rect.minX >= 0 && rect.minY >= 0
      && rect.maxX <= CGFloat(atlas.texture.width) && rect.maxY <= CGFloat(atlas.texture.height)
  }

  @Test func lazyColorStorage() throws {
    let plain = font()
    let letter = glyph("A", in: plain)
    _ = try #require(atlas.lookup(font: plain, glyph: letter, scale: 2, phase: 0))
    #expect(atlas.colorTexture == nil)
    let emoji = CTFontCreateWithName("AppleColorEmoji" as CFString, 24, nil)
    let face = glyph("😀", in: emoji)
    let cell = try #require(atlas.lookup(font: emoji, glyph: face, scale: 2, phase: 0))
    #expect(cell.isColor && !cell.rect.isEmpty)
    let page = try #require(atlas.colorTexture)
    #expect(page.pixelFormat == .rgba8Unorm)
    #expect(page.width == 1024 && page.height == 1024)
  }

  @Test func letterHasInkAboveBaseline() throws {
    let cell = try #require(atlas.lookup(font: f, glyph: glyph("A", in: f), scale: 1, phase: 0))
    #expect(!cell.rect.isEmpty)
    #expect(inBounds(cell.rect))
    #expect(cell.offset.y < 0, "top-left of 'A' is above the baseline in y-down pixels")
    let capHeight = CTFontGetCapHeight(f)
    #expect(cell.rect.height >= capHeight * 0.8)
    #expect(cell.rect.height <= capHeight * 2)
    // The cell's bottom edge should sit near the baseline for a glyph without descender.
    #expect(abs(cell.offset.y + cell.rect.height) <= 3)
  }

  @Test func descenderExtendsBelowBaseline() throws {
    let cell = try #require(atlas.lookup(font: f, glyph: glyph("g", in: f), scale: 1, phase: 0))
    #expect(cell.offset.y + cell.rect.height > 2)
  }

  @Test func spaceHasEmptyRect() throws {
    let cell = try #require(atlas.lookup(font: f, glyph: glyph(" ", in: f), scale: 1, phase: 0))
    #expect(cell.rect.isEmpty)
  }

  @Test func lookupIsStable() throws {
    let g = glyph("B", in: f)
    let first = try #require(atlas.lookup(font: f, glyph: g, scale: 2, phase: 1))
    let second = try #require(atlas.lookup(font: f, glyph: g, scale: 2, phase: 1))
    #expect(first.rect == second.rect)
    #expect(first.offset == second.offset)
  }

  @Test func scaleMultipliesPixelSize() throws {
    let g = glyph("W", in: f)
    let one = try #require(atlas.lookup(font: f, glyph: g, scale: 1, phase: 0))
    let two = try #require(atlas.lookup(font: f, glyph: g, scale: 2, phase: 0))
    #expect(abs(two.rect.width - one.rect.width * 2) <= 4)
    #expect(abs(two.rect.height - one.rect.height * 2) <= 4)
    #expect(abs(two.offset.y - one.offset.y * 2) <= 4)
    #expect(inBounds(two.rect))
  }

  @Test func phasesAreDistinctCells() throws {
    let g = glyph("o", in: f)
    let cells = try (0..<3).map {
      try #require(atlas.lookup(font: f, glyph: g, scale: 1, phase: $0))
    }
    for cell in cells {
      #expect(!cell.rect.isEmpty)
      #expect(inBounds(cell.rect))
      #expect(abs(cell.rect.height - cells[0].rect.height) <= 1)
      #expect(abs(cell.rect.width - cells[0].rect.width) <= 2)
    }
    for i in 0..<3 {
      for j in (i + 1)..<3 { #expect(!cells[i].rect.intersects(cells[j].rect)) }
    }
  }

  @Test func differentGlyphsDoNotOverlap() throws {
    let rects = try "ABCDEFGHIJ".map {
      try #require(atlas.lookup(font: f, glyph: glyph($0, in: f), scale: 2, phase: 0)).rect
    }
    for i in rects.indices {
      for j in rects.indices where j > i { #expect(!rects[i].intersects(rects[j])) }
    }
  }
}

// MARK: - GlyphRenderer pixels

@MainActor
@Suite("GlyphRenderer pixels", gpuAvailable)
struct GlyphRendererTests {
  @Test(arguments: [1.0, 2.0])
  func mixedEmojiPreservesColorAndPlacement(scale: Double) throws {
    let device = try #require(GPU.device)
    let renderer = try #require(GlyphRenderer(device: device))
    renderer.reusesGeometry = true
    let layout = TextLayout(attributed("A😀👩🏽‍💻B", size: 36), width: 400)
    let s = CGFloat(scale)
    let expected = try reference(layout, scale: s)
    let target = try GPU.makeTexture(width: expected.width, height: expected.height)
    try #require(renderer.render(layout, into: target, scale: s))
    let actual = try GPU.read(target)
    var yellow = 0
    var letters = 0
    for y in 0..<actual.height {
      for x in 0..<actual.width {
        let r = actual.r(x, y), g = actual.g(x, y), b = actual.b(x, y)
        if r > 180 && g > 120 && b < 100 { yellow += 1 }
        if r > 180 && g < 10 && b < 10 { letters += 1 }
      }
    }
    #expect(yellow > 40)
    #expect(letters > 40)
    #expect(actual.meanAbsoluteAlphaDifference(expected) < 14)
    try GPU.poison(target)
    try #require(renderer.render(layout, into: target, scale: s))
    #expect(renderer.reusedGeometry)
    #expect(try GPU.read(target).pixels == actual.pixels)
  }

  @Test func colorPageRolloverRetainsCorrectPixels() throws {
    let device = try #require(GPU.device)
    let renderer = try #require(GlyphRenderer(device: device, atlasSize: 256))
    renderer.reusesGeometry = true
    let texture = try GPU.makeTexture(width: 512, height: 128)
    let original = TextLayout(attributed("A😀B", size: 60), width: 512)
    try #require(renderer.render(original, into: texture, scale: 1))
    let expected = try GPU.read(texture)
    // Hold an encoded frame across rollover. Its textures must remain valid
    // even if the corresponding geometry and pages have since been discarded.
    let pending = try GPU.makeTexture(width: 512, height: 128)
    let buffer = try #require(renderer.encode([(original, .zero)], pending, 1))
    for group in ["😇🥶😅", "🤠🤣🥳", "😎😘😋", "🐱🐶🐹", "🍏🍇🍓", "⚽️🎾🏀"] {
      let layout = TextLayout(attributed(group, size: 60), width: 512)
      try #require(renderer.renderRows([(layout, .zero)], into: texture, scale: 1, cacheable: false))
    }
    try #require(renderer.render(original, into: texture, scale: 1))
    #expect(!renderer.reusedGeometry)
    #expect(try GPU.read(texture).pixels == expected.pixels)
    buffer.commit()
    buffer.waitUntilCompleted()
    try #require(buffer.status == .completed)
    #expect(try GPU.read(pending).pixels == expected.pixels)
  }

  @Test func emojiRespectsForegroundOpacity() throws {
    let tint = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 0.5)
    let layout = TextLayout(attributed("😀", color: tint, size: 40), width: 100)
    let image = try GPU.render(layout, scale: 2)
    let alpha = stride(from: 3, to: image.pixels.count, by: 4).map { image.pixels[$0] }
    #expect((126...129).contains(alpha.max() ?? 0))
    #expect(image.pixels.max() ?? 0 <= 129)
  }

  @Test(arguments: [MTLStorageMode.private, .shared], [1.0, 2.0])
  func matchesCoreGraphicsReference(storage: MTLStorageMode, scale: Double) throws {
    let device = try #require(GPU.device)
    if storage == .shared && !device.hasUnifiedMemory { return }  // shared render targets need unified memory
    let s = CGFloat(scale)
    let layout = TextLayout(
      attributed("Hamburgefonstiv 0123\nWrapped second line, gjpqy!"), width: 260)
    let expected = try reference(layout, scale: s)
    let actual = try GPU.render(layout, scale: s, storage: storage)
    #expect(actual.width == expected.width && actual.height == expected.height)

    let tolerance = 2 * s
    let e = try #require(expected.inkBounds())
    let a = try #require(actual.inkBounds(), "GPU output has no ink")
    #expect(abs(CGFloat(a.minX - e.minX)) <= tolerance)
    #expect(abs(CGFloat(a.maxX - e.maxX)) <= tolerance)
    #expect(abs(CGFloat(a.minY - e.minY)) <= tolerance, "vertical placement/orientation differs")
    #expect(abs(CGFloat(a.maxY - e.maxY)) <= tolerance, "vertical placement/orientation differs")

    #expect(abs(actual.centroid.x - expected.centroid.x) <= s)
    #expect(abs(actual.centroid.y - expected.centroid.y) <= s)

    let ratio = Double(actual.totalMass) / Double(max(1, expected.totalMass))
    #expect(ratio > 0.8 && ratio < 1.25, "coverage ratio \(ratio)")
    let diff = actual.meanAbsoluteAlphaDifference(expected)
    #expect(diff < 12, "mean alpha difference \(diff)")
  }

  @Test func orientationIsNotFlipped() throws {
    let layout = TextLayout(attributed("MMMMMMMMMM\nM"), width: 1000)
    let image = try GPU.render(layout, scale: 2)
    let midY = image.height / 2
    let midX = image.width / 2
    #expect(
      image.mass(0, 0, image.width, midY) > image.mass(0, midY, image.width, image.height) * 3,
      "vertically flipped")
    #expect(image.mass(0, midY, midX, image.height) > 0, "second line missing or mirrored")
    #expect(
      image.mass(midX, midY, image.width, image.height) < image.mass(0, midY, midX, image.height)
        / 10, "horizontally mirrored")
  }

  @Test func colorsArePerRunAndInBGRAOrder() throws {
    let text = NSMutableAttributedString(attributedString: attributed("MMMMMM\n", color: red))
    text.append(attributed("MMMMMM", color: blue))
    let layout = TextLayout(text, width: 1000)
    let image = try GPU.render(layout, scale: 2)
    let midY = image.height / 2
    var redSolid = 0
    var blueSolid = 0
    for y in 0..<image.height {
      for x in 0..<image.width where image.a(x, y) > 200 {
        if y < midY {
          redSolid += 1
          #expect(image.r(x, y) > 180 && image.g(x, y) < 40 && image.b(x, y) < 40)
        } else {
          blueSolid += 1
          #expect(image.b(x, y) > 180 && image.g(x, y) < 40 && image.r(x, y) < 40)
        }
      }
    }
    #expect(redSolid > 50)
    #expect(blueSolid > 50)
  }

  @Test func clearsToTransparentAndPremultiplies() throws {
    let image = try GPU.render(TextLayout(attributed("Hi there", color: red), width: 400), scale: 2)
    var transparent = 0
    for y in 0..<image.height {
      for x in 0..<image.width {
        #expect(image.g(x, y) < 16, "poison green left at (\(x), \(y))")
        // Premultiplied: no channel exceeds alpha.
        #expect(image.r(x, y) <= image.a(x, y) + 2 && image.b(x, y) <= image.a(x, y) + 2)
        if image.a(x, y) == 0 { transparent += 1 }
      }
    }
    #expect(transparent > image.width * image.height / 4)
    #expect(image.a(0, 0) == 0 && image.a(image.width - 1, image.height - 1) == 0)
  }

  @Test func emptyLayoutLeavesTextureTransparent() throws {
    let device = try #require(GPU.device)
    let renderer = try #require(GlyphRenderer(device: device))
    let texture = try GPU.makeTexture(width: 32, height: 32)
    try GPU.poison(texture)
    #expect(renderer.render(TextLayout(attributed("   "), width: 100), into: texture, scale: 2))
    #expect(try GPU.read(texture).totalMass == 0)
  }

  @Test func rejectsUnsupportedPixelFormat() throws {
    let device = try #require(GPU.device)
    let renderer = try #require(GlyphRenderer(device: device))
    let texture = try GPU.makeTexture(width: 64, height: 64, format: .rgba8Unorm)
    #expect(!renderer.render(TextLayout(attributed("Hi"), width: 100), into: texture, scale: 1))
  }

  @Test func repeatedGeometryMatchesUncachedPixels() throws {
    let device = try #require(GPU.device)
    let renderer = try #require(GlyphRenderer(device: device))
    let texture = try GPU.makeTexture(width: 600, height: 100)
    let layout = TextLayout(attributed("Stable output 42"), width: 300)
    #expect(renderer.render(layout, into: texture, scale: 2))
    let reference = try GPU.read(texture)
    renderer.reusesGeometry = true
    for (scale, hit) in [(2.0, false), (1.0, false), (2.0, true)] {
      try GPU.poison(texture)
      #expect(renderer.render(layout, into: texture, scale: CGFloat(scale)))
      #expect(renderer.reusedGeometry == hit)
    }
    #expect(try GPU.read(texture).pixels == reference.pixels)
    renderer.reusesGeometry = false
    renderer.reusesGeometry = true
    #expect(renderer.render(layout, into: texture, scale: 2))
    #expect(!renderer.reusedGeometry)
  }

  @Test func viewportGeometryKeysAndEviction() throws {
    let device = try #require(GPU.device)
    let renderer = try #require(GlyphRenderer(device: device))
    renderer.reusesGeometry = true
    let texture = try GPU.makeTexture(width: 300, height: 100)
    let a = TextLayout(attributed("First"), width: 140)
    let b = TextLayout(attributed("Second", color: blue), width: 140)
    let rows = [(a, CGPoint.zero), (b, CGPoint(x: 0.25, y: 8))]
    func draw(_ scene: [(TextLayout, CGPoint)], hit: Bool, cacheable: Bool = true) throws {
      #expect(renderer.renderRows(scene, into: texture, scale: 2, cacheable: cacheable))
      #expect(renderer.reusedGeometry == hit)
    }
    try draw(rows, hit: false)
    let reference = try GPU.read(texture)
    try draw(Array(rows.reversed()), hit: false)
    #expect(try GPU.read(texture).pixels != reference.pixels)
    try draw(rows, hit: false, cacheable: false)
    try draw(rows, hit: true)
    #expect(try GPU.read(texture).pixels == reference.pixels)
    let wide = try GPU.makeTexture(width: 450, height: 120)
    #expect(renderer.renderRows(rows, into: wide, scale: 2))
    #expect(renderer.reusedGeometry)
    let resized = try GPU.read(wide)
    #expect(renderer.renderRows(rows, into: wide, scale: 2, cacheable: false))
    #expect(try GPU.read(wide).pixels == resized.pixels)
    for x in 1...8 {
      try draw([(a, CGPoint(x: CGFloat(x) / 3, y: 0)), rows[1]], hit: false)
    }
    try draw(rows, hit: false)
    weak var released: TextLayout?
    do {
      let transient = TextLayout(attributed("Transient"), width: 140)
      released = transient
      try draw([(transient, .zero)], hit: false)
    }
    #expect(released == nil)
  }

  @Test func repeatedRendersAreDeterministic() throws {
    let layout = TextLayout(attributed("Stable output 42"), width: 300)
    let first = try GPU.render(layout, scale: 2)
    let second = try GPU.render(layout, scale: 2)
    #expect(first.pixels == second.pixels)
  }
}

// MARK: - Row geometry reuse

/// Pixels whose four channels differ, so a failure reports a count rather than two buffers.
private func differingPixels(_ a: Image, _ b: Image) -> Int {
  precondition(a.width == b.width && a.height == b.height)
  var count = 0
  for i in stride(from: 0, to: a.pixels.count, by: 4)
  where a.pixels[i] != b.pixels[i] || a.pixels[i + 1] != b.pixels[i + 1]
    || a.pixels[i + 2] != b.pixels[i + 2] || a.pixels[i + 3] != b.pixels[i + 3]
  {
    count += 1
  }
  return count
}

private func moved(_ rows: [(TextLayout, CGPoint)], x: CGFloat = 0, y: CGFloat = 0)
  -> [(TextLayout, CGPoint)]
{
  rows.map { ($0.0, CGPoint(x: $0.1.x + x, y: $0.1.y + y)) }
}

/// Draws every scene with two renderers, one building all geometry each frame and one reusing
/// rows, and requires the same pixels from both. Neither reuses whole scenes.
@MainActor
private final class RowPair {
  let uncached: GlyphRenderer
  let incremental: GlyphRenderer
  private let plain: any MTLTexture
  private let reused: any MTLTexture

  init(width: Int = 400, height: Int = 320, atlasSize: Int = 2048, reuse: Bool = true) throws {
    let device = try #require(GPU.device)
    uncached = try #require(GlyphRenderer(device: device, atlasSize: atlasSize))
    incremental = try #require(GlyphRenderer(device: device, atlasSize: atlasSize))
    incremental.reusesRowGeometry = reuse
    plain = try GPU.makeTexture(width: width, height: height)
    reused = try GPU.makeTexture(width: width, height: height)
  }

  /// The rows the incremental renderer reused for this scene.
  @discardableResult
  func draw(
    _ rows: [(TextLayout, CGPoint)], scale: CGFloat = 2, cacheable: Bool = true,
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws -> Int {
    try GPU.poison(plain)
    try GPU.poison(reused)
    try #require(
      uncached.renderRows(rows, into: plain, scale: scale, cacheable: cacheable),
      sourceLocation: sourceLocation)
    #expect(uncached.reusedRowCount == 0, sourceLocation: sourceLocation)
    #expect(!uncached.reusedGeometry, sourceLocation: sourceLocation)
    try #require(
      incremental.renderRows(rows, into: reused, scale: scale, cacheable: cacheable),
      sourceLocation: sourceLocation)
    #expect(!incremental.reusedGeometry, sourceLocation: sourceLocation)
    let expected = try GPU.read(plain)
    let actual = try GPU.read(reused)
    #expect(expected.totalMass > 0, "scene drew nothing", sourceLocation: sourceLocation)
    #expect(
      differingPixels(actual, expected) == 0, "incremental geometry differs from uncached",
      sourceLocation: sourceLocation)
    return incremental.reusedRowCount
  }
}

@MainActor
@Suite("GlyphRenderer row geometry", gpuAvailable)
struct RowGeometryTests {
  let a = TextLayout(attributed("First row, gjpqy"), width: 180)
  let b = TextLayout(attributed("Second row 0123", color: blue), width: 180)
  let c = TextLayout(attributed("Third row Hamburgefonstiv"), width: 180)

  /// Starts partly above the top edge, as a scrolled transcript does.
  var scene: [(TextLayout, CGPoint)] {
    [(a, CGPoint(x: 4, y: -10)), (b, CGPoint(x: 4, y: 30)), (c, CGPoint(x: 0.25, y: 70))]
  }

  @Test func translatedViewportMatchesFreshPixels() throws {
    let device = try #require(GPU.device)
    let renderer = try #require(GlyphRenderer(device: device))
    let fresh = try #require(GlyphRenderer(device: device))
    let target = try GPU.makeTexture(width: 420, height: 240)
    renderer.reusesRowGeometry = true
    renderer.translatesViewport = true
    let blank = TextLayout(attributed("   "), width: 180)
    let scene = self.scene + [(blank, CGPoint(x: 0, y: 100))]
    for (x, y, hit) in [(0.0, 0.0, false), (0, 0, false), (0, 12, true), (0, -6, true),
                        (0, 0.25, false), (1, 0.25, false)] {
      let rows = scene.map { ($0.0, CGPoint(x: $0.1.x + x, y: $0.1.y + y)) }
      try #require(fresh.renderRows(rows, into: target, scale: 2))
      let expected = try GPU.read(target)
      try #require(renderer.renderRows(rows, into: target, scale: 2))
      #expect(renderer.reusedGeometry == hit)
      if hit { #expect(renderer.reusedRowCount == 0) }
      #expect(try GPU.read(target).pixels == expected.pixels)
    }
  }

  @Test func defaultsToNoRowReuse() throws {
    let device = try #require(GPU.device)
    let renderer = try #require(GlyphRenderer(device: device))
    #expect(!renderer.reusesRowGeometry)
    #expect(renderer.reusedRowCount == 0)
  }

  @Test func scrollingByWholeDevicePixelsReusesEveryRow() throws {
    let pair = try RowPair()
    #expect(try pair.draw(scene) == 0)
    #expect(try pair.draw(moved(scene, y: 12)) == 3, "12 pt at 2x is 24 device pixels")
    #expect(try pair.draw(moved(scene, y: 12)) == 3, "an unchanged frame reuses too")
    #expect(try pair.draw(moved(scene, y: 11.5)) == 3, "0.5 pt at 2x is one device pixel")
    #expect(try pair.draw(moved(scene, y: -14)) == 3, "upward moves reuse")
    #expect(try pair.draw(moved(scene, y: -13.75)) == 3, "0.25 pt at 2x is half a pixel")
    #expect(try pair.draw(moved(scene, y: -1.75)) == 3, "vertical phase is recomputed")
  }

  @Test func fractionalMovesRecomputeBaselineAtEveryScale() throws {
    for scale: CGFloat in [1, 1.5, 2, 3] {
      let pair = try RowPair(width: 640, height: 480)
      #expect(try pair.draw(scene, scale: scale) == 0)
      for dy: CGFloat in [12, 0.125, -0.5, 0.333] {
        #expect(try pair.draw(moved(scene, y: dy), scale: scale) == 3)
      }
    }
  }

  @Test func pressureKeepsHotRows() throws {
    let pair = try RowPair()
    let rows = (0..<270).map { (TextLayout(attributed("A"), width: 40), CGPoint(x: 0, y: CGFloat($0))) }
    #expect(try pair.draw(rows) == 0)
    #expect(try pair.draw(moved(rows, y: 1)) == 256)
    #expect(try pair.draw(moved(rows, y: 2)) == 256)
  }

  @Test func changedRowsAreRebuiltAndTheRestReused() throws {
    let pair = try RowPair()
    try pair.draw(scene)
    // Same text, new layout: only identity counts.
    let twin = TextLayout(attributed("Second row 0123", color: blue), width: 180)
    var rows = moved(scene, y: 12)
    rows[1].0 = twin
    #expect(try pair.draw(rows) == 2)
    #expect(try pair.draw(moved(rows, y: 12)) == 3, "the replacement is cached once built")
    // A row inserted above the others pushes them down by whole pixels.
    let inserted = TextLayout(attributed("Inserted 😀 row"), width: 180)
    rows = [(inserted, CGPoint(x: 4, y: -10))] + moved(rows, y: 40)
    #expect(try pair.draw(rows) == 3)
    // Removing a row and reordering the rest still finds each by its layout.
    rows = [rows[3], rows[1], rows[0]]
    #expect(try pair.draw(rows) == 3)
    rows.remove(at: 1)
    #expect(try pair.draw(moved(rows, y: -6)) == 2)
  }

  @Test func scaleAndHorizontalPhaseChangesRebuild() throws {
    let pair = try RowPair(width: 640, height: 480)
    try pair.draw(scene, scale: 2)
    #expect(try pair.draw(scene, scale: 1) == 0, "scale change")
    #expect(try pair.draw(scene, scale: 3) == 0, "scale change")
    try pair.draw(scene, scale: 2)
    #expect(try pair.draw(moved(scene, x: 1.0 / 3), scale: 2) == 0, "subpixel phase change")
    #expect(try pair.draw(moved(scene, x: 0.5), scale: 2) == 0, "x moves need the same x")
    #expect(try pair.draw(moved(scene, x: 12), scale: 2) == 0, "x moves need the same x")
    #expect(try pair.draw(moved(scene, x: 12, y: 12), scale: 2) == 3)
    // One row moved sideways, the others only down.
    var rows = moved(scene, x: 12, y: 24)
    rows[2].1.x += 1.0 / 3
    #expect(try pair.draw(rows, scale: 2) == 2)
  }

  @Test(arguments: [1.0, 2.0])
  func emojiRowsMatchUncachedPixels(scale: Double) throws {
    let s = CGFloat(scale)
    let pair = try RowPair(width: 640, height: 480)
    let mixed = TextLayout(attributed("A😀👩🏽‍💻B", size: 36), width: 300)
    let flags = TextLayout(attributed("🇫🇷🇯🇵 done ✅", color: blue, size: 28), width: 300)
    let rows = [
      (mixed, CGPoint(x: 2, y: 4)), (a, CGPoint(x: 2, y: 60)), (flags, CGPoint(x: 2, y: 100)),
    ]
    #expect(try pair.draw(rows, scale: s) == 0)
    #expect(try pair.draw(moved(rows, y: 12), scale: s) == 3)
    #expect(try pair.draw(moved(rows, y: 30), scale: s) == 3)
    var tinted = moved(rows, y: 30)
    tinted[0].0 = TextLayout(
      attributed("A😀👩🏽‍💻B", color: CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 0.5), size: 36),
      width: 300)
    #expect(try pair.draw(tinted, scale: s) == 2, "a new tint is a new layout")
    #expect(try pair.draw(moved(tinted, x: 1.0 / 3), scale: s) == 0, "subpixel phase change")
  }

  @Test func transientDrawsFillAndUseTheRowCache() throws {
    let pair = try RowPair()
    #expect(try pair.draw(scene, cacheable: false) == 0)
    #expect(try pair.draw(moved(scene, y: 12), cacheable: false) == 3)
    #expect(try pair.draw(moved(scene, y: 24), cacheable: true) == 3)
    #expect(try pair.draw(moved(scene, y: 36), cacheable: false) == 3)
    // The scene cache stays off for these renderers whatever the draws were.
    #expect(!pair.incremental.reusedGeometry)
  }

  @Test func disabledRendererNeverReusesRows() throws {
    let pair = try RowPair(reuse: false)
    for dy in [0.0, 12, 12, 24, -12] {
      #expect(try pair.draw(moved(scene, y: CGFloat(dy))) == 0)
    }
    pair.incremental.reusesRowGeometry = true
    #expect(try pair.draw(scene) == 0, "enabling starts with an empty cache")
    #expect(try pair.draw(moved(scene, y: 12)) == 3)
    pair.incremental.reusesRowGeometry = false
    #expect(try pair.draw(moved(scene, y: 24)) == 0)
    pair.incremental.reusesRowGeometry = true
    #expect(try pair.draw(moved(scene, y: 36)) == 0, "disabling empties the cache")
  }

  @Test func rowCacheDoesNotRetainLayouts() throws {
    let pair = try RowPair()
    weak var released: TextLayout?
    do {
      let transient = TextLayout(attributed("Transient"), width: 140)
      released = transient
      try pair.draw([(transient, .zero), (a, CGPoint(x: 0, y: 40))])
      try pair.draw([(transient, CGPoint(x: 0, y: 12)), (a, CGPoint(x: 0, y: 52))])
    }
    #expect(released == nil)
    #expect(try pair.draw([(a, CGPoint(x: 0, y: 64))]) == 1)
  }

  @Test func sameLayoutTwiceInOneScene() throws {
    let pair = try RowPair()
    let rows = [(a, CGPoint(x: 0, y: 0)), (a, CGPoint(x: 0, y: 40)), (b, CGPoint(x: 0, y: 80))]
    try pair.draw(rows)
    try pair.draw(moved(rows, y: 12))
    try pair.draw([(a, CGPoint(x: 0, y: 100)), (b, CGPoint(x: 0, y: 4)), (a, CGPoint(x: 0, y: 52))])
  }

  @Test func atlasRolloverDropsCachedRows() throws {
    let pair = try RowPair(width: 512, height: 160, atlasSize: 256)
    let original = TextLayout(attributed("A😀B", size: 60), width: 512)
    try pair.draw([(original, .zero)], scale: 1)
    for group in ["😇🥶😅", "🤠🤣🥳", "😎😘😋", "🐱🐶🐹", "🍏🍇🍓", "⚽️🎾🏀"] {
      let layout = TextLayout(attributed(group, size: 60), width: 512)
      try pair.draw([(layout, CGPoint(x: 0, y: 6))], scale: 1, cacheable: false)
    }
    // Cells from the first atlas page are gone: reuse here must not sample them. Rows built
    // while the atlas is repacked are not cached, so one more frame may build again.
    try pair.draw([(original, CGPoint(x: 0, y: 12))], scale: 1)
    try pair.draw([(original, CGPoint(x: 0, y: 24))], scale: 1)
    #expect(try pair.draw([(original, CGPoint(x: 0, y: 36))], scale: 1) == 1)
  }

  /// A baseline at an exact half pixel rounds away from zero, so it lands one pixel apart on
  /// either side of the top edge: translating the rounded quads would be off by one.
  @Test func halfPixelBaselineCrossingTheTopEdge() throws {
    let pair = try RowPair()
    let layout = TextLayout(attributed("Edge row 😀 gjpqy"), width: 180)
    let line = try #require(layout.lines.first)
    let base = layout.size.height - line.origin.y
    // At 2x the first baseline sits at -0.5 device pixels.
    let rows = [(layout, CGPoint(x: 0, y: -base - 0.25)), (a, CGPoint(x: 0, y: 60))]
    pair.incremental.translatesViewport = true
    #expect(try pair.draw(rows) == 0)
    #expect(try pair.draw(moved(rows, y: 12)) == 2)
    pair.incremental.translatesViewport = false
    #expect(try pair.draw(moved(rows, y: 0.5)) == 2)
    #expect(try pair.draw(moved(rows, y: -12)) == 2)
  }
}

@Test func partialLigatureSelection() {
  let text = NSAttributedString(
    string: "fi",
    attributes: [
      NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(
        "Times-Roman" as CFString, 24, nil),
      NSAttributedString.Key(kCTLigatureAttributeName as String): 1,
    ])
  let layout = TextLayout(text, width: 120)
  #expect(layout.selectionRects(for: NSRange(location: 1, length: 1)).contains { $0.width > 0 })
  #expect(layout.selectionRects(for: NSRange(location: NSNotFound, length: 1)).isEmpty)
}

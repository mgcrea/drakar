#if os(macOS)
import AppKit
@testable import RenderKitScroll
import Metal
@_spi(CanvasBench) @testable import RenderKitMetal
import Testing

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
func overscanPixels() throws {
  let device = try #require(MTLCreateSystemDefaultDevice())
  let renderer = try #require(GlyphRenderer(device: device))
  let emoji = try #require(NSFont(name: "AppleColorEmoji", size: 14))
  let labels = (0..<32).map { i in
    let row = AtlasRow(frame: CGRect(x: 4, y: 22 * i, width: 184, height: 22))
    let line = NSMutableAttributedString(string: "Edge \(i) gy É ",
      attributes: [.font: NSFont.systemFont(ofSize: 14)])
    line.append(NSAttributedString(string: "🐟", attributes: [.font: emoji]))
    _ = row.configureAtlas(line, width: 184)
    return row
  }
  for scale in [1, 2] {
    let stride = 192 * scale * 4
    func pixels(_ surface: AtlasSurface) throws -> [UInt8] {
      let height = Int(surface.frame.height) * scale
      let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: stride / 4, height: height, mipmapped: false)
      desc.storageMode = .shared
      desc.usage = .renderTarget
      let texture = try #require(device.makeTexture(descriptor: desc))
      try #require(renderer.renderRows(surface.rows, into: texture, scale: CGFloat(scale)))
      var bytes = [UInt8](repeating: 0, count: stride * height)
      texture.getBytes(&bytes, bytesPerRow: stride,
        from: MTLRegionMake2D(0, 0, stride / 4, height), mipmapLevel: 0)
      return bytes
    }
    let gpuCache = GlyphRenderer.EdgeCache()
    let reference = AtlasSurface(frame: .zero)
    let cached = AtlasSurface(frame: .zero)
    let edge = AtlasSurface(frame: .zero)
    var bitmap: [UInt8] = []
    for y in [160, 172, 224, 225, 300, 337, 338, 320, 208, 96, 95, 160] {
      let clip = CGRect(x: 0, y: CGFloat(y) + 1 / CGFloat(scale), width: 192, height: 92)
      let frame = CanvasScrollView.overscanFrame(clip: clip, previous: cached.frame, directional: true)
      if y == 225 || y == 320 {
        #expect(clip.minY - frame.minY == (y == 225 ? 16 : 112))
        #expect(frame.maxY - clip.maxY == (y == 225 ? 112 : 16))
      }
      if cached.frame != frame {
        let old = cached.frame
        cached.show(labels, viewport: frame, placement: frame)
        gpuCache.originY = frame.minY
        renderer.edgeCache = gpuCache
        let gpu = try pixels(cached)
        renderer.edgeCache = nil
        let expected = try pixels(cached)
        #expect(gpu.elementsEqual(expected), "GPU refill at scale \(scale) y \(y)")
        if old.intersects(frame) {
          // Model an edge-only refill using readback bytes to check the seam.
          let delta = frame.minY - old.minY
          let strip = CGRect(x: 0, y: delta > 0 ? old.maxY : frame.minY,
            width: frame.width, height: abs(delta))
          edge.show(labels, viewport: strip, placement: strip)
          let fresh = try pixels(edge)
          if delta > 0 {
            bitmap.removeFirst(fresh.count)
            bitmap.append(contentsOf: fresh)
          } else {
            bitmap.removeLast(fresh.count)
            bitmap.insert(contentsOf: fresh, at: 0)
          }
          let full = try pixels(cached)
          #expect(bitmap.elementsEqual(full), "edge seam at scale \(scale) y \(y)")
        } else {
          bitmap = try pixels(cached)
        }
      }
      reference.show(labels, viewport: clip, placement: clip)
      let direct = try pixels(reference)
      try #require(direct.contains { $0 != 0 })
      let start = Int(clip.minY - frame.minY) * stride * scale
      let crop = bitmap[start..<(start + direct.count)]
      #expect(crop.elementsEqual(direct), "scale \(scale) y \(y)")
    }
    #expect(gpuCache.refills > 0)
  }
}
#endif

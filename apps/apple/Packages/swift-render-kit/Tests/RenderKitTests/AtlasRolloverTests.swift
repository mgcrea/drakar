import CoreGraphics
import CoreText
import Foundation
import Metal
import RenderKitText
import RenderKitDiagnostics
import Testing

@testable import RenderKitMetal

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
func rolloverInvalidatesGeometryEvenForTransientFrames() throws {
  let device = try #require(MTLCreateSystemDefaultDevice())
  let renderer = try #require(GlyphRenderer(device: device, atlasSize: 256))
  renderer.reusesGeometry = true
  renderer.reusesRowGeometry = true
  let descriptor = MTLTextureDescriptor.texture2DDescriptor(
    pixelFormat: .bgra8Unorm, width: 512, height: 128, mipmapped: false)
  descriptor.usage = .renderTarget
  let texture = try #require(device.makeTexture(descriptor: descriptor))
  func layout(_ text: String) -> TextLayout {
    let font = CTFontCreateWithName("Helvetica" as CFString, 80, nil)
    return TextLayout(
      NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font
      ]), width: 512)
  }
  let original = layout("ABC")
  try #require(renderer.render(original, into: texture, scale: 1))
  try #require(renderer.render(original, into: texture, scale: 1))
  try #require(renderer.reusedGeometry)
  // Each group fits separately but all groups cannot occupy one 256 px page.
  for text in ["DEF", "GHI", "JKL", "MNO", "PQR", "STU", "VWX", "YZ0", "123", "456", "789"] {
    let rows = [(layout(text), CGPoint.zero)]
    try #require(renderer.renderRows(rows, into: texture, scale: 1, cacheable: false))
  }
  try #require(renderer.render(original, into: texture, scale: 1))
  #expect(!renderer.reusedGeometry)
  #expect(renderer.reusedRowCount == 0)
  try #require(renderer.render(original, into: texture, scale: 1))
  #expect(renderer.reusedGeometry)
  // A viewport larger than a fresh page must fail cleanly and leave the renderer usable.
  let crowded = layout("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
  for reason in ["oversizedScene", "oversizedSceneSkipped"] {
    let frame = RenderFrame(id: 1, tick: 1)
    let origin = CGPoint(x: 0, y: reason == "oversizedScene" ? 0 : -12)
    let command = renderer.encode([(crowded, origin)], texture, 1, frame: frame)
    #expect(command == nil)
    #expect(frame.sample.failure == reason)
  }
  try #require(renderer.render(original, into: texture, scale: 1))
  #expect(renderer.reusedGeometry)
}

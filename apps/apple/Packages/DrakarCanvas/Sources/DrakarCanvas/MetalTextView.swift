import AppKit
import CoreText
import Metal
import QuartzCore

/// Draws an attributed string with Core Text, rasterised once into a texture at the
/// window's backing scale and put on screen by Metal. Unchanged text (same string, width
/// and scale) is never laid out or rasterised again. The view is transparent.
///
/// When no Metal device is available, or `forceCPU` is set before `configure`, the same
/// Core Text frame is drawn with Core Graphics in `draw(_:)` instead, so the two paths
/// share one layout and can be compared.
@MainActor
public final class MetalTextView: NSView {
  /// Draw with Core Graphics even when Metal is available. Set before `configure`.
  public var forceCPU = false {
    didSet {
      guard forceCPU != oldValue else { return }
      modeChanged()
    }
  }

  /// Whether the text currently reaches the screen through Metal.
  public var usesMetal: Bool { renderer != nil && !forceCPU }

  private static let shared = MTLCreateSystemDefaultDevice().flatMap { Renderer(device: $0) }
  private let renderer: Renderer?
  private let metalLayer = CAMetalLayer()

  // Layout cache.
  private var text: NSAttributedString?
  private var layoutWidth: CGFloat = 0
  private var layoutHeight: CGFloat = 0
  private var frameRef: CTFrame?

  // Raster cache.
  private var texture: MTLTexture?
  private var textureScale: CGFloat = 0
  private var textureDirty = true

  public override init(frame frameRect: NSRect) {
    renderer = Self.shared
    super.init(frame: frameRect)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    layer?.isOpaque = false
    layer?.backgroundColor = .clear
    if let renderer {
      metalLayer.device = renderer.device
      metalLayer.pixelFormat = .bgra8Unorm
      metalLayer.framebufferOnly = true
      metalLayer.isOpaque = false
      metalLayer.backgroundColor = .clear
      metalLayer.presentsWithTransaction = false
      metalLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(metalLayer)
    }
    modeChanged()
  }

  public convenience init() {
    self.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  public override var isOpaque: Bool { false }
  public override var wantsUpdateLayer: Bool { usesMetal }

  /// Lays `text` out at `width` and returns the height it needs. The view resizes itself
  /// to that size; nothing is laid out again while the text and width stay the same.
  @discardableResult
  public func configure(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
    let width = max(0, width)
    if let current = self.text, current.isEqual(to: text), layoutWidth == width, frameRef != nil {
      if frame.size != NSSize(width: width, height: layoutHeight) {
        setFrameSize(NSSize(width: width, height: layoutHeight))
      }
      return layoutHeight
    }
    self.text = text.copy() as? NSAttributedString ?? text
    layoutWidth = width

    let framesetter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
    let fit = CTFramesetterSuggestFrameSizeWithConstraints(
      framesetter, CFRange(location: 0, length: 0), nil,
      CGSize(width: width, height: .greatestFiniteMagnitude), nil)
    layoutHeight = ceil(fit.height)
    let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: layoutHeight), transform: nil)
    frameRef = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)

    textureDirty = true
    setFrameSize(NSSize(width: width, height: layoutHeight))
    needsDisplay = true
    return layoutHeight
  }

  // MARK: - Layout and scale

  public override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    metalLayer.frame = bounds
    CATransaction.commit()
  }

  public override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsLayout = true
    needsDisplay = true
  }

  public override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    metalLayer.contentsScale = backingScale
    needsDisplay = true
  }

  private var backingScale: CGFloat {
    window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
  }

  private func modeChanged() {
    metalLayer.isHidden = !usesMetal
    if !usesMetal { texture = nil }
    textureDirty = true
    needsDisplay = true
  }

  // MARK: - Core Graphics path

  public override func draw(_ dirtyRect: NSRect) {
    guard !usesMetal, let frameRef, let context = NSGraphicsContext.current?.cgContext else {
      return
    }
    context.saveGState()
    context.textMatrix = .identity
    if isFlipped {
      context.translateBy(x: 0, y: bounds.height)
      context.scaleBy(x: 1, y: -1)
    }
    CTFrameDraw(frameRef, context)
    context.restoreGState()
  }

  // MARK: - Metal path

  public override func updateLayer() {
    guard usesMetal, let renderer else { return }
    let scale = backingScale
    let pixelWidth = Int(ceil(bounds.width * scale))
    let pixelHeight = Int(ceil(bounds.height * scale))
    guard pixelWidth > 0, pixelHeight > 0, let frameRef else {
      metalLayer.isHidden = true
      return
    }
    guard pixelHeight <= 8192, pixelWidth <= 8192, pixelHeight * pixelWidth <= 8_000_000 else {
      forceCPU = true
      return
    }
    metalLayer.isHidden = false
    metalLayer.frame = bounds
    metalLayer.contentsScale = scale
    let drawableSize = CGSize(width: pixelWidth, height: pixelHeight)
    if metalLayer.drawableSize != drawableSize { metalLayer.drawableSize = drawableSize }

    if textureDirty || texture == nil || textureScale != scale
      || texture?.width != pixelWidth || texture?.height != pixelHeight
    {
      texture = rasterize(
        frameRef, scale: scale, width: pixelWidth, height: pixelHeight, device: renderer.device)
      textureScale = scale
      textureDirty = false
    }
    guard let texture else {
      forceCPU = true
      return
    }
    if !renderer.draw(texture, into: metalLayer) { forceCPU = true }
  }

  private func rasterize(
    _ frame: CTFrame, scale: CGFloat, width: Int, height: Int, device: MTLDevice
  ) -> MTLTexture? {
    let bytesPerRow = width * 4
    let info =
      CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
        space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: info),
      let data = context.data
    else { return nil }
    context.clear(CGRect(x: 0, y: 0, width: width, height: height))
    context.setShouldSmoothFonts(false)
    context.setAllowsFontSmoothing(false)
    context.setShouldAntialias(true)
    context.scaleBy(x: scale, y: scale)
    context.textMatrix = .identity
    // Resolve dynamic colours (labelColor) against this view's appearance.
    effectiveAppearance.performAsCurrentDrawingAppearance {
      CTFrameDraw(frame, context)
    }

    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    descriptor.usage = .shaderRead
    descriptor.storageMode = .shared
    guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
    // CGBitmapContext memory is top row first, which is texture row 0.
    texture.replace(
      region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data,
      bytesPerRow: bytesPerRow)
    return texture
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    textureDirty = true
    needsDisplay = true
  }
}

// MARK: - Renderer

@MainActor
private final class Renderer {
  let device: MTLDevice
  private var reported = false
  private let queue: MTLCommandQueue
  private let pipeline: MTLRenderPipelineState

  private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct VOut { float4 position [[position]]; float2 uv; };
    vertex VOut text_vertex(uint vid [[vertex_id]]) {
      float2 p = float2((vid << 1) & 2, vid & 2);
      VOut o;
      o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
      o.uv = float2(p.x, 1.0 - p.y);
      return o;
    }
    fragment float4 text_fragment(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
      constexpr sampler s(coord::normalized, filter::nearest, address::clamp_to_edge);
      return tex.sample(s, in.uv);
    }
    """

  init?(device: MTLDevice) {
    guard let queue = device.makeCommandQueue(),
      let library = try? device.makeLibrary(source: Self.source, options: nil),
      let vertex = library.makeFunction(name: "text_vertex"),
      let fragment = library.makeFunction(name: "text_fragment")
    else { return nil }
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = vertex
    descriptor.fragmentFunction = fragment
    descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
    guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else {
      return nil
    }
    self.device = device
    self.queue = queue
    self.pipeline = pipeline
  }

  /// Copies the premultiplied texture 1:1 onto a cleared, transparent drawable.
  func draw(_ texture: MTLTexture, into layer: CAMetalLayer) -> Bool {
    guard let drawable = layer.nextDrawable(), let buffer = queue.makeCommandBuffer() else {
      return false
    }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    pass.colorAttachments[0].storeAction = .store
    guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
    encoder.setRenderPipelineState(pipeline)
    encoder.setFragmentTexture(texture, index: 0)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    encoder.endEncoding()
    // Enqueue presentation without synchronously waiting on the UI thread.
    buffer.present(drawable)
    buffer.commit()
    if !reported && ProcessInfo.processInfo.environment["DRAKAR_BENCH"] != nil {
      reported = true
      print("BENCH canvas metal submitted")
    }
    return true
  }
}

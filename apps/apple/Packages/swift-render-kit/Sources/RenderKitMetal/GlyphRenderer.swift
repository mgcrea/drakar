import CoreGraphics
import CoreText
import Foundation
import Metal
import QuartzCore
import RenderKitDiagnostics
import RenderKitText

/// One instance per shaped glyph. Positions are top-left device pixels.
@MainActor
public final class GlyphRenderer {
  /// One per immutable scrolling scene. Reset on content or appearance changes.
  /// Only use with a single renderer queue, in submission order, on blit-capable targets.
  @_spi(CanvasBench) @MainActor public final class EdgeCache {
    public init() {}
    public var originY: CGFloat = 0
    public fileprivate(set) var refills = 0
    fileprivate var previousY: CGFloat = 0
    fileprivate var previousScale: CGFloat = 0
    fileprivate var texture: (any MTLTexture)?
  }

  @_spi(CanvasBench) public var edgeCache: EdgeCache?

  private struct Quad {
    var bounds: SIMD4<Float>
    // A negative width selects the premultiplied color page without growing each instance.
    var uv: SIMD4<Float>
    var color: SIMD4<Float>
  }

  // Atlas cells never move within one generation. Reuse an immutable instance buffer only for the
  // same ordered layouts at the same origins and scale. The vertex shader
  // gets the destination size separately, so a resize needs no new buffer.
  private struct Row {
    weak var layout: TextLayout?
    let origin: CGPoint
  }

  // Keep the original baseline operands. Translating an already rounded quad
  // is off by one at half pixels when a line scrolls across the viewport edge.
  private struct RowGlyph {
    let quad: Quad
    let lineY: CGFloat
    let pointY: CGFloat
    let offsetY: CGFloat
  }

  private struct RowGeometry {
    let row: Row
    let scale: CGFloat
    let glyphs: [RowGlyph]
    var lastUse: UInt64
    var cost: Int { glyphs.capacity * MemoryLayout<RowGlyph>.stride }
  }

  private var rowCache: [ObjectIdentifier: RowGeometry] = [:]
  private var rowBytes = 0
  private var passNumber: UInt64 = 0
  private var sweptAt: UInt64?
  private static let rowBudget = 2 * 1024 * 1024

  /// Reuse shaped glyphs across vertically translated rows, including transient draws.
  public var reusesRowGeometry = false {
    didSet { if !reusesRowGeometry { clearRows() } }
  }
  public private(set) var reusedRowCount = 0

  private func clearRows() {
    rowCache.removeAll(keepingCapacity: true)
    rowBytes = 0
  }

  private struct Geometry {
    let rows: [Row]
    let scale: CGFloat
    let instances: any MTLBuffer
    let count: Int

    func matches(_ scene: [(TextLayout, CGPoint)], scale: CGFloat) -> Bool {
      self.scale == scale && rows.elementsEqual(scene) {
        $0.layout === $1.0 && $0.origin == $1.1
      }
    }
  }

  // Weak keys avoid retaining a rejected transcript while Core Graphics draws it.
  private var oversized: (rows: [Row], scale: CGFloat)?
  private var recent: [Geometry] = []
  /// Opt in for repeated viewports. Disabling releases cached buffers.
  public var reusesGeometry = false {
    didSet { if !reusesGeometry { recent.removeAll() } }
  }
  public private(set) var reusedGeometry = false

  /// Benchmark only. Hold one immutable viewport for vertical scrolling.
  @_spi(CanvasBench) public var translatesViewport = false {
    didSet { if !translatesViewport { viewport = nil } }
  }
  private struct Viewport {
    let geometry: Geometry
    let baselines: [[CGPoint]]
  }
  private var viewport: Viewport?

  // Only collect metadata on a buffer miss. Store the two operands separately:
  // preadding them can change rounding near a half pixel. Empty rows contribute
  // no quads, but their layout identity and order still participate in the key.
  private func baselines(_ layout: TextLayout, _ origin: CGPoint, _ scale: CGFloat,
    count: Int) -> [CGPoint]? {
    if count == 0 { return [] }
    guard let cached = rowCache[ObjectIdentifier(layout)], cached.row.layout === layout,
      cached.scale == scale, cached.row.origin.x == origin.x,
      cached.glyphs.count == count else { return nil }
    var result: [CGPoint] = []
    for glyph in cached.glyphs {
      // Integral offsets plus bounded integer baselines are exact in Float.
      guard abs(glyph.offsetY) < 65536, glyph.offsetY.rounded() == glyph.offsetY else { return nil }
      let operands = CGPoint(x: glyph.lineY, y: glyph.pointY)
      if result.last != operands { result.append(operands) }
    }
    return result
  }

  private func translation(_ candidate: Viewport, _ rows: [(TextLayout, CGPoint)], _ scale: CGFloat) -> Float? {
    let old = candidate.geometry
    guard old.scale == scale, old.rows.count == rows.count, let first = rows.first else { return nil }
    let delta = (first.1.y - old.rows[0].origin.y) * scale
    guard delta != 0, abs(delta) < 65536, delta == delta.rounded() else { return nil }
    for i in rows.indices {
      let prior = old.rows[i]
      let (layout, point) = rows[i]
      guard prior.layout === layout, prior.origin.x == point.x,
        (point.y - prior.origin.y) * scale == delta else { return nil }
      let from = prior.origin.y + layout.size.height
      let to = point.y + layout.size.height
      for operands in candidate.baselines[i] {
        let y = ((from - operands.x - operands.y) * scale).rounded()
        let next = ((to - operands.x - operands.y) * scale).rounded()
        guard abs(y) < 8_000_000, y + delta == next else { return nil }
      }
      rowCache[ObjectIdentifier(layout)]?.lastUse = passNumber
    }
    return Float(delta)
  }

  private let device: any MTLDevice
  private let queue: any MTLCommandQueue
  private let pipeline: any MTLRenderPipelineState
  private var atlas: GlyphAtlas

  private static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    struct Quad { float4 bounds, uv, color; };
    struct Pixel { float4 position [[position]]; float2 uv; float4 color; uint rgba [[flat]]; };
    vertex Pixel glyphVertex(uint vertexID [[vertex_id]], uint i [[instance_id]],
        const device Quad *instances [[buffer(0)]], constant float4 &viewport [[buffer(1)]]) {
      Quad q = instances[i];
      float2 corner = float2(vertexID & 1, vertexID >> 1);
      q.bounds.y += viewport.z;
      float2 p = (q.bounds.xy + corner * q.bounds.zw) / viewport.xy;
      return {float4(p.x * 2 - 1, 1 - p.y * 2, 0, 1), q.uv.xy + corner * abs(q.uv.zw), q.color, uint(q.uv.z < 0)};
    }
    fragment float4 glyphFragment(Pixel in [[stage_in]], texture2d<float> atlas [[texture(0)]],
        texture2d<float> colors [[texture(1)]]) {
      constexpr sampler s(coord::pixel, filter::nearest, address::clamp_to_edge);
      if (in.rgba != 0) return colors.sample(s, in.uv) * in.color.a;
      float alpha = atlas.sample(s, in.uv).r * in.color.a;
      return float4(in.color.rgb * alpha, alpha);
    }
    """

  public convenience init?(device: any MTLDevice) {
    self.init(device: device, atlasSize: 2048)
  }

  init?(device: any MTLDevice, atlasSize: Int) {
    guard let atlas = GlyphAtlas(device: device, size: atlasSize), let queue = device.makeCommandQueue(),
      let library = try? device.makeLibrary(source: Self.shaders, options: nil)
    else { return nil }
    let desc = MTLRenderPipelineDescriptor()
    desc.vertexFunction = library.makeFunction(name: "glyphVertex")
    desc.fragmentFunction = library.makeFunction(name: "glyphFragment")
    let target = desc.colorAttachments[0]!
    target.pixelFormat = .bgra8Unorm
    target.isBlendingEnabled = true
    target.sourceRGBBlendFactor = .one
    target.sourceAlphaBlendFactor = .one
    target.destinationRGBBlendFactor = .oneMinusSourceAlpha
    target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    guard let pipeline = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
    self.pipeline = pipeline
    self.atlas = atlas
    self.queue = queue
    self.device = device
  }

  /// Synchronous offscreen reference for testing and export.
  public func render(_ layout: TextLayout, into texture: any MTLTexture, scale: CGFloat) -> Bool {
    renderRows([(layout, .zero)], into: texture, scale: scale)
  }

  func renderRows(_ rows: [(TextLayout, CGPoint)], into texture: any MTLTexture, scale: CGFloat,
    cacheable: Bool = true) -> Bool {
    guard let buffer = encode(rows, texture, scale, cacheable: cacheable) else { return false }
    buffer.commit()
    buffer.waitUntilCompleted()
    return buffer.status == .completed
  }

  /// Origins in points from the top left. One draw call for all visible layouts.
  /// A `frame` records the encoding, scheduling and GPU times, or why nothing was
  /// encoded. The simulator lacks presentation timestamps, so presentation
  /// metrics stay unset and onPresented is never called there.
  public func present(
    _ rows: [(TextLayout, CGPoint)], on drawable: any CAMetalDrawable,
    scale: CGFloat, cacheable: Bool = true, frame: RenderFrame? = nil,
    presentationTime: CFTimeInterval? = nil,
    onPresented: (@Sendable (CFTimeInterval) -> Void)? = nil
  ) -> Bool {
    frame?.beginEncoding()
    guard let buffer = encode(rows, drawable.texture, scale, cacheable: cacheable, frame: frame)
    else { return false }
    if let frame {
      buffer.addCompletedHandler { @Sendable buffer in
        frame.completed(
          gpuStart: buffer.gpuStartTime, gpuEnd: buffer.gpuEndTime, failed: buffer.status == .error)
      }
    }
    #if targetEnvironment(simulator)
    let expectsPresentation = false
    func observePresentation() {}
    #else
    let expectsPresentation = true
    func observePresentation() {
      guard frame != nil || onPresented != nil else { return }
      drawable.addPresentedHandler { @Sendable drawable in
        let time = drawable.presentedTime
        frame?.presented(at: time)
        onPresented?(time)
      }
    }
    #endif
    if drawable.layer.presentsWithTransaction {
      // Present on the calling thread inside its active Core Animation transaction.
      frame?.submitted(expectsPresentation: expectsPresentation)
      buffer.commit()
      buffer.waitUntilScheduled()
      frame?.scheduled()
      guard buffer.status != .error else {
        frame?.fail("gpuCommand")
        return false
      }
      observePresentation()
      drawable.present()
    } else {
      observePresentation()
      if let presentationTime {
        buffer.present(drawable, atTime: presentationTime)
      } else {
        buffer.present(drawable)
      }
      frame?.submitted(expectsPresentation: expectsPresentation)
      buffer.commit()
    }
    return true
  }

  /// Benchmark only. The caller retains the drawable and waits for scheduling
  /// before presenting it from the display transaction.
  @_spi(CanvasBench) public func submit(
    _ rows: [(TextLayout, CGPoint)], on drawable: any CAMetalDrawable, scale: CGFloat
  ) -> (any MTLCommandBuffer)? {
    guard drawable.layer.presentsWithTransaction,
      let buffer = encode(rows, drawable.texture, scale)
    else { return nil }
    buffer.commit()
    return buffer
  }

  /// Clear the target and draw the supplied rows. The caller can append passes
  /// to the returned command buffer and is responsible for committing it.
  public func encodeRows(
    _ rows: [(TextLayout, CGPoint)], into texture: any MTLTexture, scale: CGFloat
  ) -> (any MTLCommandBuffer)? {
    encode(rows, texture, scale)
  }

  /// nil when nothing was encoded, after telling `frame` why.
  func encode(
    _ rows: [(TextLayout, CGPoint)], _ texture: any MTLTexture,
    _ scale: CGFloat, cacheable: Bool = true, frame: RenderFrame? = nil
  ) -> (any MTLCommandBuffer)? {
    func refuse(_ reason: RenderRefusal) -> (any MTLCommandBuffer)? {
      frame?.fail(reason.rawValue)
      return nil
    }
    reusedGeometry = false
    reusedRowCount = 0
    passNumber &+= 1
    guard scale.isFinite, scale > 0 else { return refuse(.invalidScale) }
    guard texture.device.registryID == device.registryID else { return refuse(.targetDevice) }
    guard texture.pixelFormat == .bgra8Unorm else { return refuse(.targetPixelFormat) }
    guard texture.sampleCount == 1 else { return refuse(.targetSampleCount) }
    guard texture.textureType == .type2D else { return refuse(.targetTextureType) }
    guard texture.usage.isEmpty || texture.usage.contains(.renderTarget) else {
      return refuse(.targetUsage)
    }
    if let oversized, oversized.scale == scale,
      // Vertical translation cannot change the glyphs or their horizontal phases.
      oversized.rows.elementsEqual(rows, by: { $0.layout === $1.0 && $0.origin.x == $1.1.x })
    { return refuse(.oversizedSceneSkipped) }
    let reuse = reusesGeometry && cacheable
    var instances: (any MTLBuffer)?
    var count = 0
    var shift: Float = 0
    if translatesViewport, cacheable, let viewport, let delta = translation(viewport, rows, scale) {
      shift = delta
      instances = viewport.geometry.instances
      count = viewport.geometry.count
      reusedGeometry = true
    } else if reuse, let index = recent.firstIndex(where: { $0.matches(rows, scale: scale) }) {
      let hit = recent.remove(at: index)
      recent.append(hit)
      instances = hit.instances
      count = hit.count
      reusedGeometry = true
    } else {
      var quads = [Quad]()
      var lines: [[CGPoint]]?
      // nil when every glyph was placed.
      func build(in page: GlyphAtlas) -> RenderRefusal? {
        lines = translatesViewport && cacheable && rows.count <= 256 && page === atlas ? [] : nil
        for (layout, origin) in rows {
          let start = quads.count
          if let refusal = appendRow(layout, origin, scale, &quads, atlas: page) { return refusal }
          if lines != nil {
            if let row = baselines(layout, origin, scale, count: quads.count - start) {
              lines?.append(row)
            } else {
              lines = nil
            }
          }
        }
        return nil
      }
      if let refusal = build(in: atlas) {
        // Repack only the visible working set, at most once per frame. Normal
        // Metal command buffers retain the old textures through completion.
        // A repack that succeeds is not a failure.
        guard atlas.isFull else { return refuse(refusal) }
        guard let fresh = GlyphAtlas(device: device, size: atlas.size) else {
          return refuse(.atlasAllocation)
        }
        // Old UVs belong to the previous texture generation. Never publish
        // fresh entries until the entire replacement succeeds.
        reusedRowCount = 0
        quads.removeAll(keepingCapacity: true)
        if let refusal = build(in: fresh) {
          if fresh.isFull {
            oversized = (rows.map { Row(layout: $0.0, origin: $0.1) }, scale)
            return refuse(.oversizedScene)
          }
          return refuse(refusal)
        }
        recent.removeAll()
        viewport = nil
        clearRows()
        atlas = fresh
      }
      count = quads.count
      if count > 0 {
        guard let storage = quads.withUnsafeBytes({ bytes in
          device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
        }) else { return refuse(.instanceBufferAllocation) }
        instances = storage
        let budget = 4 * 1024 * 1024
        if let lines, storage.allocatedSize <= budget {
          let geometry = Geometry(rows: rows.map { Row(layout: $0.0, origin: $0.1) },
            scale: scale, instances: storage, count: count)
          viewport = Viewport(geometry: geometry, baselines: lines)
        }
        if reuse, rows.count <= 256, storage.allocatedSize <= budget {
          recent.removeAll { $0.rows.contains { $0.layout == nil } }
          while !recent.isEmpty && (recent.count >= 8 ||
            recent.reduce(storage.allocatedSize, { $0 + $1.instances.allocatedSize }) > budget)
          {
            recent.removeFirst()
          }
          recent.append(Geometry(rows: rows.map { Row(layout: $0.0, origin: $0.1) },
            scale: scale, instances: storage, count: count))
        }
      }
    }
    frame?.geometryReady()
    guard let buffer = queue.makeCommandBuffer() else { return refuse(.commandBufferUnavailable) }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
    pass.colorAttachments[0].storeAction = .store
    guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
      return refuse(.encoderUnavailable)
    }
    var shiftPixels = 0
    if let cache = edgeCache {
      let delta = (cache.originY - cache.previousY) * scale
      if let old = cache.texture, old.width == texture.width, old.height == texture.height,
        cache.previousScale == scale {
        if delta != 0, delta.rounded() == delta, abs(delta) < CGFloat(texture.height) {
          shiftPixels = Int(delta)
          let height = abs(shiftPixels)
          encoder.setScissorRect(MTLScissorRect(x: 0, y: delta > 0 ? texture.height - height : 0,
            width: texture.width, height: height))
        }
      } else {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: texture.pixelFormat,
          width: texture.width, height: texture.height, mipmapped: false)
        desc.storageMode = .private
        cache.texture = device.makeTexture(descriptor: desc)
      }
    }
    if let instances {
      var size = SIMD4<Float>(Float(texture.width), Float(texture.height), shift, 0)
      encoder.setRenderPipelineState(pipeline)
      encoder.setVertexBuffer(instances, offset: 0, index: 0)
      encoder.setVertexBytes(&size, length: MemoryLayout.size(ofValue: size), index: 1)
      encoder.setFragmentTexture(atlas.texture, index: 0)
      encoder.setFragmentTexture(atlas.colorTexture ?? atlas.texture, index: 1)
      encoder.drawPrimitives(
        type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }
    encoder.endEncoding()
    if let cache = edgeCache, let old = cache.texture {
      guard let blit = buffer.makeBlitCommandEncoder() else { return refuse(.encoderUnavailable) }
      if shiftPixels != 0 {
        blit.copy(from: old, sourceSlice: 0, sourceLevel: 0,
          sourceOrigin: MTLOrigin(x: 0, y: max(0, shiftPixels), z: 0),
          sourceSize: MTLSize(width: texture.width, height: texture.height - abs(shiftPixels), depth: 1),
          to: texture, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: MTLOrigin(x: 0, y: max(0, -shiftPixels), z: 0))
        cache.refills += 1
      }
      blit.copy(from: texture, to: old)
      blit.endEncoding()
      cache.previousY = cache.originY
      cache.previousScale = scale
    }
    frame?.encoded()
    return buffer
  }

  /// nil when every glyph of the layout was placed, else why one was not.
  private func appendRow(
    _ layout: TextLayout, _ origin: CGPoint, _ scale: CGFloat,
    _ quads: inout [Quad], atlas: GlyphAtlas
  ) -> RenderRefusal? {
    let enabled = reusesRowGeometry && atlas === self.atlas
    let key = ObjectIdentifier(layout)
    if enabled, let hit = rowCache[key], hit.row.layout === layout,
      hit.scale == scale, hit.row.origin.x == origin.x
    {
      rowCache[key]?.lastUse = passNumber
      for glyph in hit.glyphs {
        let y = (origin.y + layout.size.height - glyph.lineY - glyph.pointY) * scale
        guard y.isFinite else { return .glyphPositionNonFinite }
        var quad = glyph.quad
        quad.bounds.y = Float(y.rounded() + glyph.offsetY)
        quads.append(quad)
      }
      reusedRowCount += 1
      return nil
    }

    var glyphs: [RowGlyph]?
    if enabled {
      if let old = rowCache.removeValue(forKey: key) { rowBytes -= old.cost }
      let count = layout.lines.reduce(0) { $0 + CTLineGetGlyphCount($1.line) }
      let maxCount = Self.rowBudget / MemoryLayout<RowGlyph>.stride
      if count > 0, count <= maxCount {
        let bytes = count * MemoryLayout<RowGlyph>.stride
        // At most one pressure sweep per pass. Do not evict the previous
        // viewport before we know which rows the new viewport will use.
        if (rowCache.count >= 256 || rowBytes + bytes > Self.rowBudget), sweptAt != passNumber {
          sweptAt = passNumber
          rowCache = rowCache.filter {
            passNumber &- $0.value.lastUse <= 1 && $0.value.row.layout != nil
          }
          rowBytes = rowCache.values.reduce(0) { $0 + $1.cost }
        }
        if rowCache.count < 256, rowBytes + bytes <= Self.rowBudget {
          glyphs = []
          glyphs?.reserveCapacity(count)
        }
      }
    }
    if let reason = append(layout, origin, scale, &quads, atlas: atlas, capture: &glyphs) {
      return reason
    }
    if let glyphs, !glyphs.isEmpty {
      let entry = RowGeometry(row: Row(layout: layout, origin: origin), scale: scale,
        glyphs: glyphs, lastUse: passNumber)
      if rowBytes + entry.cost <= Self.rowBudget {
        rowCache[key] = entry
        rowBytes += entry.cost
      }
    }
    return nil
  }

  private func append(
    _ layout: TextLayout, _ origin: CGPoint, _ scale: CGFloat,
    _ quads: inout [Quad], atlas: GlyphAtlas, capture: inout [RowGlyph]?
  ) -> RenderRefusal? {
    for item in layout.lines {
      let line = item.line
      let start = item.origin
      guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return .glyphRunsUnavailable }
      for run in runs {
        let attrs = CTRunGetAttributes(run) as NSDictionary
        guard let value = attrs[kCTFontAttributeName] else { return .runMissingFont }
        let font = value as! CTFont
        guard CTRunGetTextMatrix(run).isIdentity else { return .runTextMatrix }
        let bitmap = CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)
        var color = SIMD4<Float>(0, 0, 0, 1)
        if let raw = attrs[kCTForegroundColorAttributeName] {
          guard CFGetTypeID(raw as CFTypeRef) == CGColor.typeID,
            let rgba = (raw as! CGColor).converted(
              to: CGColorSpace(name: CGColorSpace.sRGB)!,
              intent: .defaultIntent, options: nil)?.components, rgba.count == 4
          else { return .runColorUnsupported }
          color = SIMD4(Float(rgba[0]), Float(rgba[1]), Float(rgba[2]), Float(rgba[3]))
        }
        let count = CTRunGetGlyphCount(run)
        if count == 0 { continue }
        var glyphs = Array(repeating: CGGlyph(), count: count)
        var points = Array(repeating: CGPoint.zero, count: count)
        CTRunGetGlyphs(run, CFRange(), &glyphs)
        CTRunGetPositions(run, CFRange(), &points)
        for (glyph, point) in zip(glyphs, points) {
          let x = (origin.x + start.x + point.x) * scale
          let y = (origin.y + layout.size.height - start.y - point.y) * scale
          guard x.isFinite, y.isFinite else { return .glyphPositionNonFinite }
          let phase = bitmap ? 0 : min(2, Int((x - floor(x)) * 3))
          let cell: GlyphAtlas.Cell
          switch atlas.resolve(font: font, glyph: glyph, scale: scale, phase: phase) {
          case .cell(let found): cell = found
          case .refused(let refusal): return refusal
          }
          let r = cell.rect
          if r.isEmpty { continue }
          let penX = cell.isColor ? x.rounded() : floor(x)
          let signedWidth = cell.isColor ? -r.width : r.width
          let quad = Quad(
            bounds: SIMD4(
              Float(penX + cell.offset.x), Float(y.rounded() + cell.offset.y),
              Float(r.width), Float(r.height)),
            uv: SIMD4(Float(r.minX), Float(r.minY), Float(signedWidth), Float(r.height)), color: color
          )
          quads.append(quad)
          capture?.append(RowGlyph(quad: quad, lineY: start.y, pointY: point.y, offsetY: cell.offset.y))
        }
      }
    }
    return nil
  }
}

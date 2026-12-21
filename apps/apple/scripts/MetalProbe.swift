// Standalone clear-only comparison for the hosted transcript benchmark.
import AppKit
import Metal
import QuartzCore

@MainActor
final class Probe: NSView {
  private let metal = CAMetalLayer()
  private let queue: any MTLCommandQueue
  private let immediate: Bool
  private let transactional: Bool
  private var pending: CFTimeInterval?
  private var light = false
  private var completed = 0
  private var stream: [Sample] = []
  private var link: CADisplayLink?
  private var sustained = false
  private var lateSample = false
  private var scheduled = false
  private var ticks = 0

  init(size: CGSize, mode: String) {
    let device = MTLCreateSystemDefaultDevice()!
    queue = device.makeCommandQueue()!
    lateSample = mode == "stream-late-early"
    sustained = mode.hasPrefix("stream-")
    immediate = mode.hasSuffix("early") || mode.hasSuffix("immediate")
    transactional = mode.hasSuffix("native") || mode.hasSuffix("early")
    super.init(frame: CGRect(origin: .zero, size: size))
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    metal.device = device
    if mode == "stream-double-native" {
      metal.maximumDrawableCount = 2
      guard metal.maximumDrawableCount == 2 else { exit(14) }
    }
    metal.pixelFormat = .bgra8Unorm
    metal.isOpaque = false
    metal.presentsWithTransaction = transactional
    metal.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
    layer?.addSublayer(metal)
  }

  required init?(coder: NSCoder) { nil }
  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    guard let request = pending, let window else { return }
    pending = nil
    let scale = window.backingScaleFactor
    metal.frame = bounds
    metal.contentsScale = scale
    metal.drawableSize = CGSize(width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
    let draw = CACurrentMediaTime()
    guard let drawable = metal.nextDrawable() else { exit(2) }
    let acquired = CACurrentMediaTime()
    guard let buffer = queue.makeCommandBuffer() else { exit(2) }
    let pass = MTLRenderPassDescriptor()
    let color = pass.colorAttachments[0]!
    color.texture = drawable.texture
    color.loadAction = .clear
    color.storeAction = .store
    light.toggle()
    color.clearColor = MTLClearColorMake(light ? 0.20 : 0.16, 0.2, 0.24, 0.95)
    guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { exit(2) }
    encoder.endEncoding()
    let sample = Sample()
    if sustained {
      sample.draw = draw
      sample.request = request
      sample.acquired = acquired
      stream.append(sample)
      buffer.addCompletedHandler { command in
        let start = command.gpuStartTime
        let end = command.gpuEndTime
        guard command.status == .completed else { exit(10) }
        DispatchQueue.main.async {
          sample.start = start
          sample.end = end
        }
      }
    }
    drawable.addPresentedHandler { @Sendable [weak self] item in
      let time = item.presentedTime
      DispatchQueue.main.async {
        guard let self else { exit(3) }
        if self.sustained {
          sample.shown = time
          self.completed += 1
          return
        }
        if time == 0 {
          print("BENCH atlas frame \(String(format: "%.6f", request)) present=dropped coalesced=1")
          self.completed += 1
          return
        }
        guard time >= sample.submitted, sample.submitted > 0 else { exit(3) }
        print(String(format: "BENCH atlas frame %.6f draw=%.3fms post=%.3fms acquire=%.3fms submit=%.3fms present=%.3fms coalesced=1",
          request, (draw-request)*1000, (time-sample.submitted)*1000, (acquired-draw)*1000,
          (sample.submitted-acquired)*1000, (time-request)*1000))
        self.completed += 1
      }
    }
    if sustained { sample.commit = CACurrentMediaTime() }
    if !transactional {
      buffer.present(drawable)
      buffer.commit()
    } else {
      buffer.commit()
      buffer.waitUntilScheduled()
      drawable.present()
    }
    sample.submitted = CACurrentMediaTime()
  }

  @MainActor private final class Sample {
    var draw = 0.0
    var request = 0.0, acquired = 0.0, commit = 0.0, submitted = 0.0
    var start = 0.0, end = 0.0, shown = -1.0
  }

  @objc private func tick(_ sender: CADisplayLink) {
    guard window?.occlusionState.contains(.visible) == true else { exit(4) }
    guard pending == nil, !scheduled else { exit(11) }
    ticks += 1
    let request = CACurrentMediaTime()
    if lateSample {
      scheduled = true
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(8)) { [weak self] in
        guard let self else { return }
        self.scheduled = false
        self.pending = request
        self.needsDisplay = true
        self.displayIfNeeded()
      }
    } else {
      pending = request
      needsDisplay = true
      if immediate { displayIfNeeded() }
    }
    if ticks >= 210 {
      sender.invalidate()
      link = nil
    }
  }

  private func runStream() async throws {
    let driver = displayLink(target: self, selector: #selector(tick(_:)))
    link = driver
    driver.add(to: .main, forMode: .common)
    let deadline = CACurrentMediaTime() + 15
    while link != nil || completed < 210 || stream.last?.end == 0 {
      guard CACurrentMediaTime() < deadline else { exit(12) }
      try await Task.sleep(for: .milliseconds(100))
    }
    guard stream.count == 210, completed == 210 else { exit(13) }
    for (i, s) in stream.enumerated() {
      print(String(format: "FRAME %d %.9f %.9f %.9f %.9f %.9f %.9f %.9f %.9f", i,
        s.request, s.acquired, s.commit, s.submitted, s.start, s.end, s.shown, s.draw))
    }
    exit(0)
  }

  func run() async throws {
    try await Task.sleep(for: .milliseconds(500))
    if sustained { try await runStream(); return }
    for i in -5..<20 {
      guard pending == nil, window?.occlusionState.contains(.visible) == true else { exit(4) }
      if i == 0 {
        guard completed == 5 else { exit(5) }
        print("BENCH paced begin")
      }
      let request = CACurrentMediaTime()
      pending = request
      needsDisplay = true
      if immediate { displayIfNeeded() }
      print(String(format: "BENCH paced request %.6f", request))
      try await Task.sleep(for: .milliseconds(120 + max(0, i) * 7 % 17))
    }
    try await Task.sleep(for: .milliseconds(200))
    guard completed == 25 else { exit(6) }
    print("BENCH paced end")
    exit(0)
  }
}

@main
struct MetalProbe {
  @MainActor static func main() {
    let args = CommandLine.arguments
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 900, height: 900),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let size = CGSize(width: Double(args[2])!, height: Double(args[3])!)
    guard size.width > 0, size.height > 0, size.width <= 900, size.height <= 900 else { exit(9) }
    let view = Probe(size: size, mode: args[1])
    window.contentView?.addSubview(view)
    window.orderFrontRegardless()
    window.level = .floating
    guard window.backingScaleFactor == Double(args[4])! else { exit(7) }
    print("BENCH native \(args[1])")
    print("BENCH viewport \(size.width) \(size.height) \(window.backingScaleFactor) \(window.screen?.maximumFramesPerSecond ?? 0)")
    Task { do { try await view.run() } catch { exit(8) } }
    app.run()
  }
}

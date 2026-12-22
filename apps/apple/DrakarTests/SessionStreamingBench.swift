import AppKit
import DrakarKit
import Foundation
import RenderKitScroll
import SwiftUI
import Testing
import os

@testable import Drakar

/// What a session streaming into the pane on screen costs the main thread. Not a test: it
/// asserts nothing about time (loaded runs make wall-clock budgets noise) and runs only when
/// asked, `make bench`, which prints the figures to compare before and after a change.
@MainActor
@Suite(
  "Streaming benchmark",
  .enabled(if: ProcessInfo.processInfo.environment["DRAKAR_BENCH"] != nil),
  .serialized)
struct SessionStreamingBench {
  @MainActor private final class ScrollDriver: NSObject {
    var step: (Int) -> Void = { _ in }
    private(set) var intervals: [Double] = []
    var targetLead: Double?
    var pending: Int?
    var overruns = 0
    var leads: [Double] = []
    var leadIn = 0
    var gapLog: OSLog?
    var traceSchedule = false {
      didSet {
        if traceSchedule {
          callbacks.reserveCapacity(241)
          targets.reserveCapacity(241)
        }
      }
    }
    private(set) var callbacks: [Double] = []
    private(set) var targets: [Double] = []
    private var last: Double?
    private var main = Duration.zero
    private var cpu: UInt64 = 0
    private(set) var mainMS = 0.0
    private(set) var cpuMS = 0.0

    @objc func tick(_ link: CADisplayLink) {
      if leadIn > 0 {
        leadIn -= 1
        return
      }
      if let gapLog, last != nil { os_signpost(.end, log: gapLog, name: "WheelGap") }
      let now = CACurrentMediaTime()
      if traceSchedule {
        callbacks.append(now)
        targets.append(link.targetTimestamp)
      }
      if let last {
        intervals.append((now - last) * 1000)
      } else {
        cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        main = Bench.mainThreadCPU()
      }
      last = now
      if intervals.count == 240 {
        mainMS = Bench.ms(Bench.mainThreadCPU() - main)
        cpuMS = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e6
        link.invalidate()
      }
      if let pending {
        overruns += 1
        self.pending = nil
        step(pending)
      }
      let index = intervals.count
      guard let targetLead, index < 240 else {
        step(index)
        if let gapLog, index < 240 { os_signpost(.begin, log: gapLog, name: "WheelGap") }
        return
      }
      let target = link.targetTimestamp
      pending = index
      DispatchQueue.main.asyncAfter(
        deadline: .now() + max(0, target - CACurrentMediaTime() - targetLead)
      ) { [weak self] in
        guard let self, self.pending == index else { return }
        self.pending = nil
        self.leads.append((target - CACurrentMediaTime()) * 1000)
        self.step(index)
      }
    }
  }

  private let folder: URL
  private let fake: URL
  private static let producer = ProcessInfo.processInfo.environment["DRAKAR_PRODUCER"]
  /// Replies already in the transcript when the streaming one starts.
  private static let historyRoute =
    ProcessInfo.processInfo.environment["DRAKAR_HISTORY_ROUTE"] == "1"
  private static let history = historyRoute ? 240 : 60

  private static func resources() throws -> (footprint: UInt64, gpu: UInt64) {
    func read<T>(_ flavor: task_flavor_t, _ info: inout T) throws {
      let capacity = MemoryLayout<T>.size / MemoryLayout<integer_t>.size
      var count = mach_msg_type_number_t(capacity)
      let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
          task_info(mach_task_self_, flavor, $0, &count)
        }
      }
      try #require(status == KERN_SUCCESS && Int(count) == capacity)
    }
    var vm = task_vm_info_data_t()
    var power = task_power_info_v2_data_t()
    try read(task_flavor_t(TASK_VM_INFO), &vm)
    try read(task_flavor_t(TASK_POWER_INFO_V2), &power)
    return (vm.phys_footprint, power.gpu_energy.task_gpu_utilisation)
  }
  /// Tokens the streamed reply comes in, at `pace` seconds apart.
  private static let tokens = 1_000
  private static let pace = "0.01"

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    fake = folder.appending(path: "claude")
    try Bench.writeStandIn(at: fake, history: Self.history, tokens: Self.tokens, pace: Self.pace)
  }

  @Test func aSessionStreamingOnScreen() async throws {
    if ProcessInfo.processInfo.environment["DRAKAR_JUMPS_ONLY"] == "1" { return }
    defer { try? FileManager.default.removeItem(at: folder) }
    let project = Project(folder: folder)
    let item = streaming(in: project)
    defer { item.session.stop() }

    let window = Self.window(NSHostingView(rootView: SessionView(item: item, project: project)))
    defer { window.close() }
    try await measure(item, as: "streaming")
    if ProcessInfo.processInfo.environment["DRAKAR_STRIP_COMPARE"] == "1" {
      if ProcessInfo.processInfo.environment["DRAKAR_CANVAS"] == "standard" {
        try #require(item.find.canvas == nil)
        try #require(Self.visibleTranscript(in: window) != nil)
        return
      }
      let canvas = try #require(item.find.canvas)
      try #require(canvas === Self.visibleTranscript(in: window))
      if canvas.usesRetainedStrips { try #require(canvas.retainedDraws > 0) }
    }
  }

  /// Where the streaming session is: shown by the deck as a tab, kept built in the deck behind
  /// an idle tab shown in its place, or never shown, the control for what the stream costs
  /// with no view at all.
  enum DeckCase: String, CaseIterable {
    case shown, hidden, neverShown
  }

  /// The same stream through the window's session pane (`SelectedSessionPane`). The hidden
  /// tab's figure, between the shown one's and the never shown one's, is what a session the
  /// deck keeps built costs while it streams out of the window.
  @Test(arguments: DeckCase.allCases)
  func aSessionStreamingInTheDeck(_ place: DeckCase) async throws {
    if Self.producer != nil { return }
    if ProcessInfo.processInfo.environment["DRAKAR_STRIP_COMPARE"] == "1" { return }
    if ProcessInfo.processInfo.environment["DRAKAR_JUMPS_ONLY"] == "1" { return }
    defer { try? FileManager.default.removeItem(at: folder) }
    let project = Project(folder: folder)
    let item = streaming(in: project, shown: place != .neverShown)
    defer { item.session.stop() }
    let window = Self.window(NSHostingView(rootView: SelectedSessionPane(project: project)))
    // Above the windows of whoever is using the Mac: SwiftUI holds back the updates of a
    // window nothing of shows, which would make the stream look free.
    window.level = .floating
    defer { window.close() }
    if place != .shown {
      // Built and drawn first when it is to be hidden, then an idle tab in its place.
      try await Task.sleep(for: .milliseconds(500))
      project.newSession(agent: .claude)
    }
    try await measure(item, as: "deck \(place.rawValue)")
  }

  private final class JumpResponder: NSView {
    override var acceptsFirstResponder: Bool { true }
    var action: (() -> Void)?
    override func keyDown(with event: NSEvent) {
      guard event.keyCode == 126 || event.keyCode == 125, let action else {
        super.keyDown(with: event)
        return
      }
      self.action = nil
      action()
    }
  }

  /// Switching between two deck tabs that each hold the long history, then scrolling the
  /// shown transcript's `NSScrollView` end to end. Each switch is timed from setting the
  /// selection to the other tab's transcript being the visible one; each scroll from setting
  /// a reveal request to the destination row reporting visibility.
  @Test func navigation() async throws {
    if Self.producer != nil { return }
    defer { try? FileManager.default.removeItem(at: folder) }
    let project = Project(folder: folder)
    let fakeB = folder.appending(path: "claude-b")
    try Bench.writeStandIn(at: fakeB, history: Self.history, tokens: 1, pace: "0")
    let first = streaming(in: project)
    let second = streaming(in: project, fake: fakeB)
    defer {
      first.session.stop()
      second.session.stop()
    }
    let window = Self.window(NSHostingView(rootView: SelectedSessionPane(project: project)))
    window.level = .floating
    defer { window.close() }

    // Each tab shown once, its history in, so both are built before anything is timed.
    for (item, fake) in [(first, fake), (second, fakeB)] {
      project.selectedID = item.id
      item.session.send("go")
      try await Bench.wait(for: fake.appendingPathExtension("ready"))
      // The ready file only confirms the writer finished. Wait for the reader too.
      let loadedBy = ContinuousClock.now + .seconds(10)
      while item.session.transcript.entries.count <= Self.history && ContinuousClock.now < loadedBy
      {
        try await Task.sleep(for: .milliseconds(50))
      }
      try #require(item.session.transcript.entries.count > Self.history)
      try await Task.sleep(for: .seconds(1))
    }
    try await Task.sleep(for: .seconds(1))

    let clock = ContinuousClock()
    let ms = Bench.ms

    let compareStrips = ProcessInfo.processInfo.environment["DRAKAR_STRIP_COMPARE"] == "1"
    if ProcessInfo.processInfo.environment["DRAKAR_SCROLL"] == "1" {
      let scroll = try #require(Self.visibleTranscript(in: window))
      let canvas = second.find.canvas
      let atlas = ProcessInfo.processInfo.environment["DRAKAR_CANVAS"] == "atlas"
      let hybrid = ProcessInfo.processInfo.environment["DRAKAR_CANVAS"] == "hybrid"
      let retained = hybrid || ProcessInfo.processInfo.environment["DRAKAR_CANVAS"] == "retained"
      try #require((atlas || retained) ? canvas === scroll : canvas == nil)
      if retained { try #require(canvas?.usesRetainedStrips == true) }
      let screen = try #require(window.screen)
      let hz = screen.maximumFramesPerSecond
      let clip = scroll.contentView
      // SwiftUI extends behind the composer. Match the actual clip workload.
      let desiredHeight: CGFloat = 760
      let size = try #require(window.contentView).bounds.size
      window.setContentSize(
        NSSize(width: size.width, height: size.height + desiredHeight - clip.bounds.height))
      try await Task.sleep(for: .milliseconds(500))
      try #require(clip.bounds.height == desiredHeight)
      func move(_ delta: CGFloat) {
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + delta))
        scroll.reflectScrolledClipView(clip)
      }
      let rows = second.session.transcript.grouped().top.filter { entry in
        if case .text = entry.kind { return true }
        return false
      }
      print("BENCH rows \(rows.count) clip \(clip.bounds)")
      try #require(rows.count == Self.history)
      second.reveal(call: rows[rows.count / 2].id)
      try await Task.sleep(for: .milliseconds(500))
      // Resolve row-height estimates along the entire route in both renderers.
      for direction in [-1, 1] {
        for _ in 0..<18 {
          move(CGFloat(direction * 96))
          try await Task.sleep(for: .milliseconds(40))
        }
      }
      try await Task.sleep(for: .milliseconds(500))
      let origin = clip.bounds.minY
      try #require(origin >= 1440)
      let liveStart = canvas?.liveSubmissions
      let draws = canvas?.retainedDraws ?? 0
      let hits = canvas?.retainedHits ?? 0
      var cachedTicks = 0
      let driver = ScrollDriver()
      let env = ProcessInfo.processInfo.environment
      let schedule = env["DRAKAR_SCHEDULE"] == "1" ? env["DRAKAR_PRESENT"] : nil
      let leadIn = schedule == "leadIn" ? 8 : 0
      driver.leadIn = leadIn
      if schedule == "wheelDirect4Free" { driver.targetLead = 0.004 }
      if schedule == "wheelDirect8Free" { driver.targetLead = 0.008 }
      driver.traceSchedule = schedule != nil
      let boundary = env["DRAKAR_BOUNDARY"] == "1"
      let wheel = schedule?.hasPrefix("wheel") == true
      let isolated = ["wheelUnchecked", "wheelBare", "wheelLazy", "wheelCovered", "wheelFlat"]
        .contains(schedule ?? "")
      let overscan =
        isolated || schedule == "wheelOverscan" || schedule == "wheelDirectional"
        || schedule == "wheelEdge" || schedule == "wheelQuiet"
      // Same scroll view, rows and pixels, without SwiftUI above it.
      let host = schedule == "wheelBare" ? Self.window(NSView()) : window
      defer { if host !== window { host.close() } }
      if host !== window {
        host.level = .floating
        host.setContentSize(clip.bounds.size)
        scroll.removeFromSuperview()
        scroll.translatesAutoresizingMaskIntoConstraints = true
        scroll.autoresizingMask = [.width, .height]
        scroll.frame = try #require(host.contentView).bounds
        host.contentView?.addSubview(scroll)
        window.orderOut(nil)
        try await Task.sleep(for: .milliseconds(500))
        try #require(scroll.window === host && clip.bounds.height == desiredHeight)
        try #require(abs(clip.bounds.minY - origin) < 0.5)
      }
      if overscan { Self.census(host) }
      let syncs = canvas?.benchmarkClipSyncs ?? 0
      let skipped = canvas?.coveredMoves ?? 0
      let profileCPU = env["DRAKAR_WHEEL_CPU"] == "1"
      var stepNS: UInt64 = 0
      var eventNS: UInt64 = 0
      var wheelNS: UInt64 = 0
      var wheelMoves = 0
      var covered = 0
      var previousY = origin
      var stages: [[Int]] = []
      var flushes = 0
      var synchronousSubmissions = 0
      var counts: CanvasFrameCounts?
      var distance = 0.0
      var midpoint = origin
      var visible = true
      driver.step = { [weak driver] index in
        let start = profileCPU ? clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) : 0
        defer {
          if profileCPU && index < 240 {
            stepNS += clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
          }
        }
        if index == 0 { counts = canvas?.beginFrameCount() }
        let y = clip.bounds.minY + (canvas?.layerOffset ?? 0)
        visible =
          visible && host.occlusionState.contains(.visible) && host.screen === screen
          && scroll.window === host
          && !scroll.isHiddenOrHasHiddenAncestor
        if wheel && index > 0 {
          if overscan, canvas?.benchmarkOverscanCovered == true { covered += 1 }
          let movement = y - previousY
          if abs(movement - (index <= 120 ? -12 : 12)) < 0.01 { wheelMoves += 1 }
          distance += abs(movement)
          previousY = y
        }
        if index == 120 { midpoint = y }
        if index == 240 {
          if wheel, let counts, canvas?.isCountingFrames(counts) == true {
            canvas?.reportWheelProbe()
          }
          canvas?.endFrameCount()
          return
        }
        counts?.tick = index + 1
        if let target = driver?.targets.last {
          if schedule == "wheelDirectTargetFree" { counts?.presentationTime = target }
          if schedule == "wheelDirectEarlyFree" { counts?.presentationTime = target - 0.004 }
        }
        let before = clip.bounds.minY
        let beforeDraws = canvas?.retainedDraws
        if wheel {
          let eventStart = profileCPU ? clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) : 0
          let delta: Int32 = index < 120 ? 12 : -12
          guard
            let cg = CGEvent(
              scrollWheelEvent2Source: nil, units: .pixel,
              wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0),
            let event = NSEvent(cgEvent: cg), event.hasPreciseScrollingDeltas,
            event.scrollingDeltaY == CGFloat(delta)
          else { return }
          let prior = counts?.submitted
          let wheelStart = profileCPU ? clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) : 0
          scroll.scrollWheel(with: event)
          if profileCPU {
            wheelNS += clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - wheelStart
            eventNS += wheelStart - eventStart
          }
          if counts?.submitted != prior { synchronousSubmissions += 1 }
        } else {
          move(index < 120 ? -12 : 12)
        }
        if retained && beforeDraws == canvas?.retainedDraws { cachedTicks += 1 }
        let both =
          schedule == "scrollFlush" || (schedule == "firstFlush" && index == 0)
          || (schedule == "twoFlush" && index < 2)
        let display = both || (schedule == "displayOnly" && index < 2)
        let flush = both || (schedule == "flushOnly" && index < 2)
        if both || (boundary && index < 2),
          let submitted = canvas?.benchmarkScrollBoundary(display: display, flush: flush)
        {
          if submitted.display + submitted.flush > 0 { synchronousSubmissions += 1 }
          if flush { flushes += 1 }
          if boundary {
            stages.append([
              index + 1, display ? 1 : 0, flush ? 1 : 0, submitted.display, submitted.flush,
            ])
          }
        }
        if !wheel { distance += abs(clip.bounds.minY - before) }
      }
      let link = scroll.displayLink(target: driver, selector: #selector(ScrollDriver.tick(_:)))
      defer {
        link.invalidate()
        canvas?.endFrameCount()
      }
      let rate = Float(hz)
      link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
      let beforeSweep = Self.historyRoute ? try Self.resources() : nil
      if let path = env["DRAKAR_PROFILE_PID"], schedule == "wheelDirectional" {
        driver.gapLog = OSLog(subsystem: "io.mgcrea.Drakar", category: .pointsOfInterest)
        try String(getpid()).write(toFile: path, atomically: true, encoding: .utf8)
        try await Task.sleep(for: .seconds(7))
      }
      let linkStart = CACurrentMediaTime()
      link.add(to: .main, forMode: .common)
      let deadline = clock.now + .seconds(15)
      while driver.intervals.count < 240 && clock.now < deadline {
        try await Task.sleep(for: .milliseconds(50))
      }
      try #require(driver.intervals.count == 240)
      if let lead = driver.targetLead {
        let sorted = driver.leads.sorted()
        print(
          "BENCH pacing lead=\(Int(lead * 1000)) samples=\(sorted.count) overruns=\(driver.overruns) median=\(sorted.isEmpty ? 0 : sorted[sorted.count / 2])"
        )
      }
      try #require(visible)
      let end = clip.bounds.minY + (canvas?.layerOffset ?? 0)
      print("BENCH travel \(origin) \(midpoint) \(end) distance \(distance)")
      try #require(origin - midpoint > 1350 && end - midpoint > 1350)
      var usage = rusage()
      try #require(getrusage(RUSAGE_SELF, &usage) == 0)
      if atlas {
        let frames = try #require(counts)
        let drain = clock.now + .seconds(1)
        while (frames.shown + frames.dropped < frames.submitted || !frames.settled)
          && clock.now < drain
        {
          try await Task.sleep(for: .milliseconds(10))
        }
        if let schedule {
          if wheel {
            let ticks = try #require(canvas?.benchmarkStartTicks)
            if profileCPU { print("BENCH cpu step=\(stepNS) event=\(eventNS) wheel=\(wheelNS)") }
            if overscan {
              print("BENCH covered \(covered)")
              let rows = scroll.documentView?.subviews.count { $0 is AtlasRow } ?? 0
              print(
                "BENCH isolation bare=\(scroll.window !== window ? 1 : 0) syncs=\((canvas?.benchmarkClipSyncs ?? 0) - syncs) covered=\((canvas?.coveredMoves ?? 0) - skipped) rows=\(rows)"
              )
            }
            print("BENCH wheel moves=\(wheelMoves) ticks=\(ticks)")
            // Keep the remaining rounds if one fails. The report validates all 240 moves and exact ticks.
            flushes = ticks.count
          }
          print("BENCH schedule \(schedule) lead=\(leadIn) flushes=\(flushes)")
          print("BENCH driver start=\(linkStart) synchronous=\(synchronousSubmissions)")
          let encoder = JSONEncoder()
          if boundary {
            print("BENCH boundary " + String(decoding: try encoder.encode(stages), as: UTF8.self))
          }
          print(
            "BENCH callbacks "
              + String(decoding: try encoder.encode(driver.callbacks), as: UTF8.self))
          print(
            "BENCH targets " + String(decoding: try encoder.encode(driver.targets), as: UTF8.self))
        }
        if Self.historyRoute {
          print("BENCH buffers hits=\(frames.bufferHits) submitted=\(frames.submitted)")
        }
        try frames.reportFrames(intervals: driver.intervals)
        try #require(frames.settled)
        try #require(frames.submitted > 0 && frames.shown + frames.dropped == frames.submitted)
      }
      if let beforeSweep {
        let after = try Self.resources()
        try #require(after.gpu >= beforeSweep.gpu)
        print(
          "BENCH resources before=\(beforeSweep.footprint) after=\(after.footprint) gpuDelta=\(after.gpu - beforeSweep.gpu)"
        )
      }
      if retained, let canvas {
        try #require(canvas.retainedBytes > 0 && canvas.retainedDraws > 0)
        if hybrid { try #require(canvas.liveSubmissions == liveStart) }
        print(
          "BENCH strips draws=\(canvas.retainedDraws - draws) hits=\(canvas.retainedHits - hits) bytes=\(canvas.retainedBytes) cachedTicks=\(cachedTicks)"
        )
      }
      let intervals = driver.intervals
      let result: [String: Any] = [
        "renderer": hybrid ? "hybrid" : (atlas ? "atlas" : (retained ? "retained" : "standard")),
        "ticks": intervals.count, "hz": hz,
        "width": clip.bounds.width, "height": clip.bounds.height,
        "scale": window.backingScaleFactor,
        "history": second.session.transcript.entries.count, "distance": distance,
        "elapsed": intervals.reduce(0, +) / 1000, "mainMS": driver.mainMS, "cpuMS": driver.cpuMS,
        "peakMiB": Double(usage.ru_maxrss) / 1_048_576,
        "longTicks": intervals.filter { $0 > 1500 / Double(hz) }.count,
        "p90MS": intervals.sorted()[215], "submitted": counts?.submitted ?? 0,
        "shown": counts?.shown ?? 0, "dropped": counts?.dropped ?? 0,
      ]
      let data = try JSONSerialization.data(withJSONObject: result, options: .sortedKeys)
      print("BENCH scroll " + String(decoding: data, as: UTF8.self))
      if driver.gapLog != nil { try await Task.sleep(for: .seconds(16)) }
      if let canvas, ProcessInfo.processInfo.environment["DRAKAR_CHECK_RESUME"] == "1" {
        // Outside the timed sweep, change the scene while the window is ordered out.
        window.orderOut(nil)
        let hideBy = clock.now + .seconds(2)
        while window.occlusionState.contains(.visible) && clock.now < hideBy {
          try await Task.sleep(for: .milliseconds(20))
        }
        move(-12)
        try #require(canvas.benchmarkOccludedUpdate())
        move(-12)
        try #require(canvas.benchmarkOccludedUpdate())
        let recovery = try #require(canvas.beginFrameCount())
        window.orderFrontRegardless()
        let showBy = clock.now + .seconds(3)
        while recovery.shown == 0 && clock.now < showBy {
          try await Task.sleep(for: .milliseconds(20))
        }
        canvas.endFrameCount()
        try #require(recovery.shown > 0)
        print("BENCH recovery presented")
      }
      if !compareStrips { return }
      // Idle recovery measures synchronous work only. CALayer commits do not
      // expose drawable presentation times for the retained path.
      try await Task.sleep(for: .milliseconds(400))
      let start = clock.now
      move(-12)
      window.displayIfNeeded()
      print("BENCH idleMoveMS \(ms(clock.now - start))")
    }

    // Tab switches.
    let switches = 20
    var switchTimes: [Double] = []
    var previous = try #require(Self.visibleTranscript(in: window))
    let switchCPUStart = Bench.mainThreadCPU()
    for index in 0..<switches {
      // The second tab is shown after the warm-up, so the first switch goes to the first.
      let expected = index.isMultiple(of: 2) ? first : second
      let start = clock.now
      project.selectedID = expected.id
      var shown: NSScrollView?
      while clock.now - start < .seconds(3) {
        window.displayIfNeeded()
        if let visible = Self.visibleTranscript(in: window), visible !== previous {
          window.displayIfNeeded()
          shown = visible
          break
        }
        try await Task.sleep(for: .milliseconds(1))
      }
      let elapsed = clock.now - start
      #expect(project.selectedID == expected.id, "selection did not land on switch \(index)")
      let visible = try #require(shown, "the shown transcript never changed on switch \(index)")
      previous = visible
      switchTimes.append(ms(elapsed))
    }
    let switchCPU = Bench.mainThreadCPU() - switchCPUStart

    // Scrolls of the shown transcript, alternately to the top and the bottom.
    let scrollView = try #require(Self.visibleTranscript(in: window))
    let clip = scrollView.contentView
    let documentHeight = try #require(scrollView.documentView).frame.height
    let maxY = max(0, documentHeight - clip.bounds.height)
    try #require(maxY > clip.bounds.height, "history too short to scroll: \(documentHeight)")
    let scrolls = Self.historyRoute ? 40 : 20
    var scrollTimes: [Double] = []
    var distance: CGFloat = 0
    let rows = second.session.transcript.grouped().top.filter { entry in
      if case .text = entry.kind { return true }
      return false
    }
    let firstID = try #require(rows.first?.id)
    let lastID = try #require(rows.last?.id)
    try await Task.sleep(for: .milliseconds(300))
    let scrollCPUStart = Bench.mainThreadCPU()
    for index in 0..<scrolls {
      let from = clip.bounds.origin.y
      // Reproducible, widely separated destinations for the strip comparison.
      // Ten targets on each side, away from the warmed midpoint and initial tail.
      let offset =
        Self.historyRoute ? 10 + (index % 20 / 2) * 9 : (index * 17 + 3) % max(1, rows.count / 3)
      let target =
        compareStrips
        ? rows[index.isMultiple(of: 2) ? offset : rows.count - 1 - offset].id
        : (index.isMultiple(of: 2) ? firstID : lastID)
      try #require(!second.find.visibleRows.contains(target))
      let start = clock.now
      second.find.canvas?.benchmarkRequestTime = CACurrentMediaTime()
      second.reveal(call: target)
      while !second.find.visibleRows.contains(target), clock.now - start < .seconds(3) {
        try await Task.sleep(for: .milliseconds(1))
      }
      window.displayIfNeeded()
      let elapsed = clock.now - start
      try #require(
        second.find.visibleRows.contains(target), "jump did not reach row on step \(index)")
      let moved = abs(clip.bounds.origin.y - from)
      #expect(moved > clip.bounds.height, "scroll \(index) moved only \(moved) pt")
      distance += moved
      scrollTimes.append(ms(elapsed))
    }
    let scrollCPU = Bench.mainThreadCPU() - scrollCPUStart

    func summary(_ times: [Double]) -> String {
      let sorted = times.sorted()
      let median = (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
      let p90 = sorted[Int(ceil(Double(sorted.count) * 0.9)) - 1]
      return String(
        format: "median %.1f ms, p90 %.1f ms, max %.1f ms", median, p90, sorted.last ?? 0)
    }
    if Self.historyRoute {
      try #require(window.occlusionState.contains(.visible))
      print("BENCH route " + String(decoding: try JSONEncoder().encode(scrollTimes), as: UTF8.self))
    }
    let line = String(
      format:
        "BENCH navigation: %d tab switches %@, main thread %.0f ms; %d scrolls over %.0f pt of a %.0f pt transcript %@, main thread %.0f ms",
      switches, summary(switchTimes), ms(switchCPU), scrolls, distance, documentHeight,
      summary(scrollTimes), ms(scrollCPU))
    print(line)
    if compareStrips { return }
    // Let each drawable reach the screen before issuing the next request.
    if ProcessInfo.processInfo.environment["DRAKAR_CANVAS"] == "atlas" {
      try await Task.sleep(for: .milliseconds(200))
      try #require(window.occlusionState.contains(.visible))
      print(
        "BENCH viewport \(clip.bounds.width) \(clip.bounds.height) \(window.backingScaleFactor) \(window.screen?.maximumFramesPerSecond ?? 0)"
      )
      let pidFile = ProcessInfo.processInfo.environment["DRAKAR_PROFILE_PID"]
      let environment = ProcessInfo.processInfo.environment
      let stagger =
        pidFile != nil || environment["DRAKAR_NATIVE"] == "1"
        || environment["DRAKAR_STAGGER"] == "1"
      if let pidFile {
        try String(getpid()).write(toFile: pidFile, atomically: true, encoding: .utf8)
        try await Task.sleep(for: .seconds(7))
      }
      let dispatch = environment["DRAKAR_DISPATCH"] == "1"
      let responder = JumpResponder(frame: .zero)
      if dispatch {
        window.contentView?.addSubview(responder)
        try #require(window.makeFirstResponder(responder))
      }
      // Burst requests can coalesce before both destinations have drawn.
      // Give each viewport its own display pass in both geometry arms.
      if environment["DRAKAR_WARM_VIEWPORTS"] == "1" {
        for target in [firstID, lastID] {
          try #require(!second.find.visibleRows.contains(target))
          second.reveal(call: target)
          try await Task.sleep(for: .milliseconds(200))
          try #require(second.find.visibleRows.contains(target))
        }
      }
      let hz = max(1, window.screen?.maximumFramesPerSecond ?? 0)
      let count = dispatch ? 40 : (pidFile == nil ? 20 : 100)
      print("BENCH paced begin")
      for index in 0..<count {
        try #require(window.occlusionState.contains(.visible))
        let target = index.isMultiple(of: 2) ? firstID : lastID
        let canvas = try #require(second.find.canvas)
        try #require(!second.find.visibleRows.contains(target))
        let request: CFTimeInterval
        var received = 0.0
        let anchor = canvas.benchmarkPresentation
        if dispatch {
          // Shift the second sweep one step to reverse direction at every
          // target phase. Record actual phase, including any late wakeup.
          let rate = Double(hz)
          let offset = Double((index * 7 + index / 20) % 20) / 20
          let now = CACurrentMediaTime()
          try #require(anchor > 0 && now - anchor < 0.3)
          let tick = ceil((now - anchor) * rate) + 1
          try await Task.sleep(for: .seconds(anchor + (tick + offset) / rate - now))
          try #require(window.firstResponder === responder)
          let up = index.isMultiple(of: 2)
          let key = up ? "\u{F700}" : "\u{F701}"
          let event = try #require(
            NSEvent.keyEvent(
              with: .keyDown, location: .zero,
              modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
              windowNumber: window.windowNumber, context: nil, characters: key,
              charactersIgnoringModifiers: key, isARepeat: false, keyCode: up ? 126 : 125))
          responder.action = {
            received = CACurrentMediaTime()
            second.reveal(call: target)
          }
          request = CACurrentMediaTime()
          canvas.benchmarkRequestTime = request
          window.sendEvent(event)
          try #require(received >= request)
        } else {
          request = CACurrentMediaTime()
          canvas.benchmarkRequestTime = request
          second.reveal(call: target)
        }
        let deadline = clock.now + .seconds(3)
        try await Task.sleep(for: .milliseconds(120 + (stagger ? index * 7 % 17 : 0)))
        if dispatch {
          try #require(canvas.benchmarkPresentation > request)
          print(String(format: "BENCH dispatch %.6f %.6f %.6f %d", request, received, anchor, hz))
        }
        print(String(format: "BENCH paced request %.6f", request))
        while !second.find.visibleRows.contains(target), clock.now < deadline {
          try await Task.sleep(for: .milliseconds(5))
        }
        try #require(second.find.visibleRows.contains(target))
        let atBottom = clip.bounds.maxY >= (clip.documentView?.frame.height ?? 0) - 2
        #expect(second.scrollMemory.top == (atBottom ? nil : second.find.visibleRows.first))
      }
      try await Task.sleep(for: .milliseconds(200))
      print("BENCH paced end")
    }
  }

  /// The transcript the window shows: the tallest scrolling document not inside a hidden view
  /// (the deck hides the tabs it keeps built).
  private static func visibleTranscript(in window: NSWindow) -> NSScrollView? {
    var found: [NSScrollView] = []
    func walk(_ view: NSView) {
      if view.isHidden { return }
      if let scroll = view as? NSScrollView, let document = scroll.documentView,
        document.frame.height > scroll.contentView.bounds.height * 2
      {
        found.append(scroll)
      }
      view.subviews.forEach(walk)
    }
    if let content = window.contentView { walk(content) }
    return found.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
  }

  /// What AppKit's per-commit passes have to walk, and which diagnostics are loaded.
  private static func census(_ window: NSWindow) {
    var views = 0
    var hidden = 0
    var hosting = 0
    var areas = 0
    var hiddenAreas = 0
    func walk(_ view: NSView, _ concealed: Bool) {
      let concealed = concealed || view.isHidden
      views += 1
      areas += view.trackingAreas.count
      if concealed {
        hidden += 1
        hiddenAreas += view.trackingAreas.count
      }
      if String(describing: type(of: view)).contains("HostingView") { hosting += 1 }
      for child in view.subviews { walk(child, concealed) }
    }
    if let content = window.contentView { walk(content, false) }
    let images = (0..<_dyld_image_count()).compactMap {
      _dyld_get_image_name($0).map { String(cString: $0) }
    }
    let main = images.contains { $0.contains("libMainThreadChecker") }
    let performance = images.contains { $0.contains("libRPAC") }
    print(
      "BENCH census mainChecker=\(main ? 1 : 0) performanceChecker=\(performance ? 1 : 0) views=\(views) hidden=\(hidden) hosting=\(hosting) areas=\(areas) hiddenAreas=\(hiddenAreas)"
    )
  }

  private func streaming(in project: Project, shown: Bool = true, fake: URL? = nil)
    -> ProjectSession
  {
    let item = project.newSession(agent: .claude, select: shown)
    item.session.executableOverride = fake ?? self.fake
    item.session.accounts = { [] }
    item.session.makeTransport = { AgentProcess($0) }
    return item
  }

  private static func window(_ content: NSView) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 80, y: 80, width: 900, height: 900),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = content
    window.orderFrontRegardless()
    return window
  }

  /// Sends the prompt, lets the history land, then times the stream against an idle span.
  private func measure(_ item: ProjectSession, as label: String) async throws {
    let turns = Self.producer == "multi" ? 6 : 1
    for turn in 1..<turns {
      item.session.send("History turn \(turn)")
      let deadline = ContinuousClock.now + .seconds(15)
      while !item.session.canSend
        || item.session.transcript.entries.count < turn * (1 + Self.history / turns)
      {
        try #require(ContinuousClock.now < deadline, "history turn stalled")
        try await Task.sleep(for: .milliseconds(20))
      }
    }
    item.session.send("go")
    try await Bench.wait(for: fake.appendingPathExtension("ready"))
    // Let the history land and draw before anything is measured.
    try await Task.sleep(for: .seconds(2))

    let span =
      Self.producer != nil
      ? Duration.seconds(2)
      : Duration.seconds(Double(Self.tokens) * (Double(Self.pace) ?? 0.01) * 1.2)
    if Self.producer != nil {
      try #require(item.session.displayedTranscript.entries.count == Self.history + turns)
      let prompts = item.session.displayedTranscript.entries.filter {
        if case .prompt = $0.kind { return true }
        return false
      }.count
      try #require(prompts == turns)
      try #require(
        UserDefaults.standard.object(forKey: PreferenceKey.showsTimeline) as? Bool != false)
    }
    let idleStart = Bench.mainThreadCPU()
    try await Task.sleep(for: span)
    let idle = Bench.mainThreadCPU() - idleStart

    let expected = (0..<Self.tokens).map { index in
      switch index % 40 {
      case 0: "\n\n**Point** "
      case 20: "\n- `item` "
      default: "word "
      }
    }.joined()
    let clock = ContinuousClock()
    let start = clock.now
    let hybrid = ProcessInfo.processInfo.environment["DRAKAR_CANVAS"] == "hybrid"
    let viewport =
      Self.producer != nil && ProcessInfo.processInfo.environment["DRAKAR_CANVAS"] == "atlas"
    let measuredCanvas = hybrid || viewport ? item.find.canvas : nil
    let measured =
      viewport ? measuredCanvas?.beginFrameCount() : measuredCanvas?.beginLiveMeasurement()
    let cpuStart = Bench.mainThreadCPU()
    let wallStart = Date.now
    try Data().write(to: fake.appendingPathExtension("go"))
    if ProcessInfo.processInfo.environment["DRAKAR_MIXED"] == "1" {
      let canvas = try #require(measuredCanvas)
      let counts = try #require(measured)
      let clip = canvas.contentView
      let page = try #require(canvas.documentView)
      func tail() -> String {
        if let entry = item.session.transcript.entries.last, case .text(let text) = entry.kind {
          return text
        }
        return ""
      }
      func sweep(toBottom: Bool) async throws {
        let startY = clip.bounds.minY
        for step in 1...30 {
          let target = toBottom ? max(0, page.frame.height - clip.bounds.height) : 0
          let y = startY + (target - startY) * CGFloat(step) / 30
          clip.scroll(to: NSPoint(x: 0, y: y))
          canvas.reflectScrolledClipView(clip)
          try await Task.sleep(for: .milliseconds(17))
        }
      }
      try await Task.sleep(for: .seconds(2))
      let before = counts.shown
      try #require(before > 0)
      let hits = canvas.retainedHits
      try await sweep(toBottom: false)
      try await Task.sleep(for: .milliseconds(150))
      let away = counts.submitted
      let oldText = tail()
      try await Task.sleep(for: .milliseconds(600))
      try #require(tail().count > oldText.count)
      try #require(clip.bounds.minY < 2 && counts.submitted == away)
      try await sweep(toBottom: true)
      let back = counts.shown
      let returnedText = tail()
      try await Task.sleep(for: .milliseconds(800))
      let resumed = counts.shown - back
      let reused = canvas.retainedHits - hits
      try #require(resumed > 0 && reused > 0 && tail().count > returnedText.count)
      try #require(clip.bounds.maxY >= page.frame.height - 2)
      print("BENCH mixed before=\(before) away=0 resumed=\(resumed) reused=\(reused)")
    }
    if let producer = Self.producer {
      let done = fake.appendingPathExtension("done")
      // Sample independently of the marker. Delivery can precede the final sleep.
      let deadline = start + .seconds(60)
      while true {
        if case .text(let text) = item.session.displayedTranscript.entries.last?.kind,
          text == expected
        {
          break
        }
        if clock.now >= deadline { throw CancellationError() }
        try await Task.sleep(for: .milliseconds(5))
      }
      let observed = Date.now
      try await Bench.wait(for: done)
      let values = try done.resourceValues(forKeys: [.contentModificationDateKey])
      let written = try #require(values.contentModificationDate)
      print(
        "BENCH producer mode=\(producer) turns=\(turns) writerMS=\(written.timeIntervalSince(wallStart) * 1000) observedMS=\(observed.timeIntervalSince(wallStart) * 1000)"
      )
    } else {
      try await Bench.wait(for: fake.appendingPathExtension("done"))
    }
    // The last lines are read and drawn shortly after the stand-in says it is done.
    try await Task.sleep(for: .milliseconds(500))
    let streaming = Bench.mainThreadCPU() - cpuStart
    let wall = clock.now - start
    if viewport, let canvas = measuredCanvas {
      let rows = canvas.documentView?.subviews.count { $0 is AtlasRow } ?? 0
      print("BENCH placement ahead=\(canvas.drawsAhead ? 1 : 0) rows=\(rows)")
    }
    if hybrid || viewport {
      let live = try #require(measured)
      try #require(item.find.canvas === measuredCanvas)
      if viewport {
        try #require(measuredCanvas?.isCountingFrames(live) == true)
        measuredCanvas?.endFrameCount()
      } else {
        measuredCanvas?.endLiveMeasurement()
      }
      let deadline = clock.now + .seconds(1)
      while live.shown + live.dropped < live.submitted && clock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      try #require(live.shown > 1 && live.shown + live.dropped == live.submitted)
      print(
        "BENCH \(viewport ? "atlas" : "hybrid") live=\(live.submitted) shown=\(live.shown) dropped=\(live.dropped)"
      )
    }

    let entries = item.session.transcript.entries.count
    let ms = Bench.ms
    print(
      String(
        format:
          "BENCH %@: %d tokens over %.1f s, %d entries; main thread %.0f ms (%.1f%% of a core, %.2f ms a token); idle control %.0f ms over %.1f s",
        label, Self.tokens, ms(wall) / 1000, entries, ms(streaming),
        100 * ms(streaming) / ms(wall), ms(streaming) / Double(Self.tokens), ms(idle),
        ms(span) / 1000))
    #expect(entries > Self.history)
    #expect(
      item.session.transcript.entries.contains { entry in
        if case .text(let text) = entry.kind { return text == expected }
        return false
      })
  }
}

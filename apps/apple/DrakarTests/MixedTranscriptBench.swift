import AppKit
import DrakarKit
import Foundation
import RenderKitScroll
import SwiftUI
import Testing
import os

@testable import Drakar

/// Sessions shaped like real ones (tool cards, thinking, prose, a few tables and images),
/// scrolled in the pane on screen. Not a test: it prints figures and asserts only that the
/// run measured what it says. `scripts/bench-mixed.py` runs it.
@MainActor
@Suite(
  "Mixed transcript benchmark",
  .enabled(if: ProcessInfo.processInfo.environment["DRAKAR_BENCH_MIXED"] != nil),
  .serialized)
struct MixedTranscriptBench {
  private static let environment = ProcessInfo.processInfo.environment
  /// What the session is made of: the usual mix, `tools` (calls and thinking alone), `images`
  /// (a picture in one call of four) or `long` (the usual mix, four times over).
  private static let shape = environment["DRAKAR_SHAPE"] ?? "usual"
  private static let turns = shape == "long" ? 48 : 12

  private let folder: URL
  private var fake: URL { folder.appending(path: "claude") }

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-mixed-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  // MARK: Fixture

  private static func line(_ object: [String: Any]) throws -> String {
    String(
      decoding: try JSONSerialization.data(withJSONObject: object, options: .sortedKeys),
      as: UTF8.self)
  }

  private static func assistant(_ id: String, _ content: [String: Any]) throws -> String {
    try line([
      "type": "assistant", "parent_tool_use_id": NSNull(), "session_id": "s-mixed",
      "message": [
        "id": id, "type": "message", "role": "assistant", "model": "m", "content": [content],
        "stop_reason": NSNull(),
      ],
    ])
  }

  private static func result(_ id: String, _ content: Any) throws -> String {
    try line([
      "type": "user", "parent_tool_use_id": NSNull(), "session_id": "s-mixed",
      "message": [
        "role": "user",
        "content": [["type": "tool_result", "tool_use_id": id, "content": content]],
      ],
    ])
  }

  private static func picture(_ seed: Int) throws -> String {
    let context = CGContext(
      data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for i in 0..<60 {
      context.setFillColor(
        CGColor(
          srgbRed: CGFloat((i * 37 + seed * 11) % 100) / 100, green: CGFloat(i % 10) / 10,
          blue: 0.5, alpha: 1))
      context.fill(CGRect(x: i * 20, y: (i * 53) % 700, width: 120, height: 100))
    }
    let image = NSBitmapImageRep(cgImage: context.makeImage()!)
    return try #require(image.representation(using: .png, properties: [:])).base64EncodedString()
  }

  /// One turn's lines after its prompt: 10 tool calls, 6 blocks of thinking and 3 replies,
  /// the mix of 60 real sessions read on 2026-12-22 (49 % calls, 31 % thinking, 14 % replies,
  /// 96 % of those prose alone).
  private static func turn(_ t: Int) throws -> [String] {
    var lines: [String] = []
    func prose(_ n: Int) -> String {
      "The change in `Sources/Module\(n).swift` keeps the **old order** and reads each entry once, so a later pass has nothing left to redo. It is the same path the first version took, without the copy.\n\n- the index is built where the rows are made\n- a row that did not change is left alone\n- turn \(t), reply \(n)\n\nThe next step is to run it against the longer file and compare both passes."
    }
    func add(_ kind: Int, _ n: Int) throws {
      let id = "t\(t)-\(n)"
      switch kind {
      case 0:
        let text =
          n % 3 == 0
          ? "" : "Weighing whether item \(n) needs the second pass, and what it would cost."
        lines.append(
          try assistant("m-" + id, ["type": "thinking", "thinking": text, "signature": "s"]))
      case 1:
        var text = prose(n)
        if t % 4 == 1, n == 19 {
          text +=
            "\n\n| File | Before | After |\n|---|---:|---:|\n| one.swift | 12 | 9 |\n| two.swift | 40 | 31 |\n"
        }
        lines.append(try assistant("m-" + id, ["type": "text", "text": text]))
      default:
        let name = ["Bash", "Read", "Edit", "Grep"][n % 4]
        let input: [String: Any] =
          switch name {
          case "Bash":
            ["command": "swift test --filter Module\(n) | tail -20", "description": "Run"]
          case "Read":
            ["file_path": "/tmp/project/Sources/Module\(n).swift", "offset": 10, "limit": 40]
          case "Edit":
            [
              "file_path": "/tmp/project/Sources/Module\(n).swift",
              "old_string": "let a = \(n)\nlet b = 2\nreturn a + b",
              "new_string": "let a = \(n)\nreturn a + 2",
            ]
          default: ["pattern": "Module\(n)", "path": "/tmp/project/Sources"]
          }
        lines.append(
          try assistant("m-" + id, ["type": "tool_use", "id": id, "name": name, "input": input]))
        let output = (0..<12).map {
          "Sources/Module\(n).swift:\($0 * 7): checked item \($0) of \(t)"
        }
        .joined(separator: "\n")
        if shape == "images" ? n % 4 == 0 : t % 3 == 0 && n == 4 {
          lines.append(
            try result(
              id,
              [
                [
                  "type": "image",
                  "source": ["type": "base64", "media_type": "image/png", "data": try picture(t)],
                ]
              ]))
        } else {
          lines.append(try result(id, output))
        }
      }
    }
    for (n, kind) in [0, 2, 2, 0, 2, 1, 2, 0, 2, 2, 0, 2, 1, 0, 2, 2, 0, 2, 2, 1].enumerated() {
      // The last block stays a reply, as a turn ends.
      try add(shape == "tools" && kind == 1 && n < 19 ? 2 : kind, n)
    }
    lines.append(
      try line([
        "type": "result", "subtype": "success", "is_error": false, "session_id": "s-mixed",
      ]))
    return lines
  }

  /// Rows of a turn: its prompt, and one for each block above.
  private static let rowsPerTurn = 21

  private func writeStandIn() throws {
    for t in 0..<Self.turns {
      try Data((try Self.turn(t).joined(separator: "\n") + "\n").utf8)
        .write(to: folder.appending(path: "turn\(t)"))
    }
    let script = """
      #!/bin/sh
      dir=$(dirname "$0")
      read -r line
      printf '%s\\n' '{"type":"system","subtype":"init","cwd":"/tmp","session_id":"s-mixed","model":"m","permissionMode":"default"}'
      t=0
      while read -r line; do
        case "$line" in *'"type":"user"'*) ;; *) continue;; esac
        cat "$dir/turn$t"
        t=$((t + 1))
      done
      """
    try Data(script.utf8).write(to: fake)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: fake.path(percentEncoded: false))
  }

  // MARK: Window

  private static func window(_ content: NSView) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 80, y: 80, width: 900, height: 900),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = content
    window.level = .floating
    window.orderFrontRegardless()
    return window
  }

  private static func transcript(in window: NSWindow) -> NSScrollView? {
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

  private static func hosts(in view: NSView) -> Int {
    (String(describing: type(of: view)).contains("HostingView") ? 1 : 0)
      + view.subviews.reduce(0) { $0 + hosts(in: $1) }
  }

  private static func checkers() -> Int {
    (0..<_dyld_image_count()).count { index in
      guard let name = _dyld_get_image_name(index).map({ String(cString: $0) }) else {
        return false
      }
      return name.contains("libMainThreadChecker") || name.contains("libRPAC")
    }
  }

  private static func footprint() throws -> Double {
    var info = task_vm_info_data_t()
    let capacity = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
    var count = mach_msg_type_number_t(capacity)
    let status = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    try #require(status == KERN_SUCCESS)
    return Double(info.phys_footprint) / 1_048_576
  }

  private static func wheel(_ delta: Int32) throws -> NSEvent {
    guard
      let cg = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0,
        wheel3: 0)
    else { throw CocoaError(.featureUnsupported) }
    // Not `#require`: it formats its message each time, 0.2 ms of every tick measured.
    guard let event = NSEvent(cgEvent: cg), event.hasPreciseScrollingDeltas,
      event.scrollingDeltaY == CGFloat(delta)
    else { throw CocoaError(.featureUnsupported) }
    return event
  }

  /// A session with the whole history in, on screen.
  private func open() async throws -> (Project, ProjectSession, NSWindow, NSScrollView) {
    try writeStandIn()
    let project = Project(folder: folder)
    let item = project.newSession(agent: .claude, select: true)
    item.session.executableOverride = fake
    item.session.accounts = { [] }
    item.session.makeTransport = { AgentProcess($0) }
    let window = Self.window(NSHostingView(rootView: SelectedSessionPane(project: project)))
    for turn in 0..<Self.turns {
      item.session.send("Please look at part \(turn) next, and keep the other parts as they are.")
      let deadline = ContinuousClock.now + .seconds(20)
      while !item.session.canSend
        || item.session.transcript.grouped().top.count < (turn + 1) * Self.rowsPerTurn
      {
        try #require(ContinuousClock.now < deadline, "turn \(turn) stalled")
        try await Task.sleep(for: .milliseconds(20))
      }
    }
    try await Task.sleep(for: .seconds(2))
    let scroll = try #require(Self.transcript(in: window))
    let size = try #require(window.contentView).bounds.size
    window.setContentSize(
      NSSize(width: size.width, height: size.height + 760 - scroll.contentView.bounds.height))
    try await Task.sleep(for: .milliseconds(700))
    try #require(scroll.contentView.bounds.height == 760)
    let canvas = Self.environment["DRAKAR_CANVAS"] == "mixed"
    try #require((item.find.canvas === scroll) == canvas)
    try #require(window.screen?.backingScaleFactor != nil)
    return (project, item, window, scroll)
  }

  // MARK: Sweep

  @MainActor private final class Sweep: NSObject {
    let count: Int
    let step: (Int) -> Void
    private(set) var intervals: [Double] = []
    /// Main-thread CPU of each interval.
    private(set) var work: [Double] = []
    private var lastWork = Duration.zero
    private(set) var mainMS = 0.0
    private(set) var cpuMS = 0.0
    var done: Bool { intervals.count >= count }
    private var last: Double?
    private var main = Duration.zero
    private var cpu: UInt64 = 0

    /// Marks each interval in an Instruments trace, for `bench-mixed.py trace`.
    private let log =
      environment["DRAKAR_TRACE"] == nil
      ? nil : OSLog(subsystem: "io.mgcrea.drakar.bench", category: .pointsOfInterest)

    init(count: Int, step: @escaping (Int) -> Void) {
      self.count = count
      self.step = step
    }

    @objc func tick(_ link: CADisplayLink) {
      let now = CACurrentMediaTime()
      let used = Bench.mainThreadCPU()
      if let log, last != nil { os_signpost(.end, log: log, name: "WheelGap") }
      if let last {
        intervals.append((now - last) * 1000)
        work.append(Bench.ms(used - lastWork))
      } else {
        cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        main = used
      }
      last = now
      lastWork = used
      if done {
        mainMS = Bench.ms(Bench.mainThreadCPU() - main)
        cpuMS = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e6
        link.invalidate()
        return
      }
      if let log { os_signpost(.begin, log: log, name: "WheelGap") }
      step(intervals.count)
    }
  }

  /// Up through rows not yet seen, back down the same way, then both again.
  @Test func scrolling() async throws {
    guard Self.environment["DRAKAR_BENCH_MIXED"] == "scroll" else { return }
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, item, window, scroll) = try await open()
    defer {
      item.session.stop()
      window.close()
    }
    let clip = scroll.contentView
    let hz = try #require(window.screen).maximumFramesPerSecond
    print(
      "BENCH mixed-open rows=\(item.session.transcript.grouped().top.count) checkers=\(Self.checkers()) hz=\(hz) mib=\(try Self.footprint())"
    )
    if let file = Self.environment["DRAKAR_TRACE"] {
      // The recorder attaches to this process and takes a few seconds to start.
      try Data("\(getpid())".utf8).write(to: URL(filePath: file))
      try await Task.sleep(for: .seconds(8))
    }
    var kinds: [String: String] = [:]
    for entry in item.session.transcript.entries {
      kinds["row:" + entry.id] =
        switch entry.kind {
        case .prompt: "prompt"
        case .thinking: "thinking"
        case .tool(let call): call.result?.images.isEmpty == false ? "image" : call.name
        case .text(let text): text.contains("|---") ? "table" : "prose"
        default: "other"
        }
    }
    for (name, direction, delta) in [
      ("coldUp", 1, 36), ("warmDown", -1, 36), ("warmUp", 1, 36), ("slowDown", -1, 12),
    ] {
      let event = Int32(direction * delta)
      var bad = 0
      let from = clip.bounds.minY
      var travel = 0.0
      var hosts = 0
      // What each interval mounted, by kind. The standard transcript has no canvas to ask.
      // A row counts when it is built, which may be ahead of the pass that shows it.
      func built() -> Set<String>? {
        item.find.canvas.map { $0.mountedIDs.union($0.preparedIDs) }
      }
      var mounted = built() ?? []
      var arrivals: [[String]] = []
      func arrive() {
        guard let now = built() else { return }
        arrivals.append(now.subtracting(mounted).map { kinds[$0] ?? $0 }.sorted())
        mounted = now
      }
      let sweep = Sweep(count: 240) { index in
        arrive()
        guard let wheel = try? Self.wheel(event) else {
          bad += 1
          return
        }
        let before = clip.bounds.minY
        scroll.scrollWheel(with: wheel)
        travel += abs(clip.bounds.minY - before)
        if index == 120 { hosts = Self.hosts(in: scroll) }
      }
      let link = scroll.displayLink(target: sweep, selector: #selector(Sweep.tick(_:)))
      link.add(to: .main, forMode: .common)
      let deadline = ContinuousClock.now + .seconds(20)
      while !sweep.done, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(50))
      }
      link.invalidate()
      arrive()
      try #require(sweep.done && bad == 0)
      try #require(window.occlusionState.contains(.visible))
      // A renderer that drops the wheel, or a sweep stopped at an end, would look cheap.
      try #require(abs(clip.bounds.minY - from) >= 0.9 * 240 * Double(delta), "it barely moved")
      let sorted = sweep.intervals.sorted()
      // Interval n runs from step n to step n + 1, whose arrivals it mounted.
      let slowest = sweep.work.indices.sorted { sweep.work[$0] > sweep.work[$1] }.prefix(8).map {
        i -> [String: Any] in
        [
          "tick": i, "ms": sweep.intervals[i], "mainMS": sweep.work[i],
          "mounted": arrivals.indices.contains(i + 1) ? arrivals[i + 1] : [],
        ]
      }
      let row: [String: Any] = [
        "sweep": name, "mainMS": sweep.mainMS, "cpuMS": sweep.cpuMS,
        "elapsed": sweep.intervals.reduce(0, +),
        "long": sorted.count { $0 > 1500 / Double(hz) }, "p99": sorted[237], "max": sorted[239],
        // Ticks whose work would not fit a frame at 120 Hz.
        "over8": sweep.work.count { $0 > 1000.0 / 120 }, "slowest": slowest, "travel": travel,
        "moved": abs(clip.bounds.minY - from), "hosts": hosts,
        "mib": try Self.footprint(),
      ]
      print(
        "BENCH mixed-scroll "
          + String(
            decoding: try JSONSerialization.data(withJSONObject: row, options: .sortedKeys),
            as: UTF8.self))
      try await Task.sleep(for: .milliseconds(600))
    }
  }

  // MARK: By hand

  /// A window to scroll by hand, which no event made here can stand in for: fingers, then
  /// momentum. Measured from the first scroll, over the display intervals the text moved in.
  @Test func byHand() async throws {
    guard Self.environment["DRAKAR_BENCH_MIXED"] == "hand" else { return }
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, item, window, scroll) = try await open()
    defer {
      item.session.stop()
      window.close()
    }
    let name = Self.environment["DRAKAR_HAND_TITLE"] ?? "Transcript"
    window.title = "\(name): scroll here with the trackpad"
    // What the events said they were. AppKit may take some of a gesture out of the queue itself,
    // so these say that there was momentum, not how much.
    var fingers = 0
    var momentum = 0
    let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
      if event.momentumPhase != [] { momentum += 1 } else if event.phase != [] { fingers += 1 }
      return event
    }
    defer { monitor.map(NSEvent.removeMonitor) }
    let clip = scroll.contentView
    var y = clip.bounds.minY
    var wasMoving = false
    var moving: [Int] = []
    var travel = 0.0
    let sweep = Sweep(count: .max) { index in
      let now = clip.bounds.minY
      let moves = abs(now - y) > 0.01
      // The interval that just ended, if the text moved both in it and in the one before: the
      // wait between two gestures is not a slow frame.
      if moves, wasMoving, index > 0 { moving.append(index - 1) }
      wasMoving = moves
      travel += abs(now - y)
      y = now
    }
    let link = scroll.displayLink(target: sweep, selector: #selector(Sweep.tick(_:)))
    // Checks this harness with nobody there. Not a measurement of the trackpad.
    let check =
      Self.environment["DRAKAR_HAND_CHECK"] == nil
      ? nil
      : Task {
        for i in 0..<2000 where !Task.isCancelled {
          if let wheel = try? Self.wheel(i % 600 < 300 ? 12 : -12) {
            scroll.scrollWheel(with: wheel)
          }
          try? await Task.sleep(for: .milliseconds(8))
        }
      }
    defer { check?.cancel() }
    let waits = ContinuousClock.now + .seconds(900)
    let start = clip.bounds.minY
    while abs(clip.bounds.minY - start) < 1 {
      try #require(ContinuousClock.now < waits, "nobody scrolled")
      try await Task.sleep(for: .milliseconds(50))
    }
    link.add(to: .main, forMode: .common)
    let end = ContinuousClock.now + .seconds(40)
    while ContinuousClock.now < end {
      window.title = "\(name): \((end - ContinuousClock.now).components.seconds) s left"
      try await Task.sleep(for: .milliseconds(500))
    }
    link.invalidate()
    let hz = try #require(window.screen).maximumFramesPerSecond
    let sorted = moving.map { sweep.intervals[$0] }.sorted()
    try #require(sorted.count > 200, "too little scrolling")
    let row: [String: Any] = [
      "hz": hz, "fingers": fingers, "momentum": momentum, "frames": sorted.count,
      "long": sorted.count { $0 > 1500 / Double(hz) },
      "p50": sorted[sorted.count / 2], "p99": sorted[sorted.count * 99 / 100],
      "max": sorted[sorted.count - 1], "travel": travel,
      "mainPerFrame": moving.reduce(0) { $0 + sweep.work[$1] } / Double(moving.count),
      "checkers": Self.checkers(),
    ]
    print(
      "BENCH mixed-hand "
        + String(
          decoding: try JSONSerialization.data(withJSONObject: row, options: .sortedKeys),
          as: UTF8.self))
  }

  // MARK: Mounting

  /// What one hosted row costs the main thread, by what it takes to put it on screen: made,
  /// measured, placed and laid out, drawn. The session's own rows, then a card built up one
  /// piece at a time.
  @Test func mounting() async throws {
    guard Self.environment["DRAKAR_BENCH_MIXED"] == "mount" else { return }
    defer { try? FileManager.default.removeItem(at: folder) }
    let (project, item, window, scroll) = try await open()
    defer {
      item.session.stop()
      window.close()
    }
    // The environment the pane gives its rows, which holds far more than the one made here.
    func rowEnvironment(_ view: NSView) -> HostedRowEnvironment? {
      if let row = view as? NSHostingView<HostedRowContent<CanvasRowView>> {
        return Mirror(reflecting: row.rootView).descendant("environment") as? HostedRowEnvironment
      }
      return view.subviews.lazy.compactMap(rowEnvironment).first
    }
    let pane = try #require(rowEnvironment(scroll))
    let page = FlippedPage(frame: NSRect(x: 0, y: 0, width: 900, height: 900))
    window.contentView = page
    let environment = HostedRowEnvironment()
    var values = EnvironmentValues()
    values.sessionFolder = URL(filePath: "/tmp/project")
    values.openInEditor = OpenInEditorAction(workspace: project.workspace)
    values.cardDisclosure = CardDisclosure()
    values.transcriptFindMarks = nil
    environment.seed(values)
    var phases: [String: [[Double]]] = [:]
    var names: [String] = []
    func mount<Content: View>(
      _ name: String, _ round: Int, in environment: HostedRowEnvironment = environment,
      _ content: @escaping (Int) -> Content
    ) {
      if phases[name] == nil {
        phases[name] = []
        names.append(name)
      }
      for n in 0..<12 {
        autoreleasepool {
          let rows = HostedRows<Int, Content>(content: content)
          rows.environment = environment
          var marks = [Bench.mainThreadCPU()]
          let row = rows.row("\(n)", n)
          marks.append(Bench.mainThreadCPU())
          let height = row.update(n, width: 760)
          marks.append(Bench.mainThreadCPU())
          row.view.frame = NSRect(x: 20, y: 20, width: 760, height: height)
          page.addSubview(row.view)
          window.layoutIfNeeded()
          marks.append(Bench.mainThreadCPU())
          window.displayIfNeeded()
          CATransaction.flush()
          marks.append(Bench.mainThreadCPU())
          row.view.removeFromSuperview()
          window.displayIfNeeded()
          CATransaction.flush()
          if round > 0 {
            phases[name]?.append(zip(marks.dropFirst(), marks).map { Bench.ms($0 - $1) })
          }
        }
      }
    }
    var real: [String: [Transcript.Entry]] = [:]
    for entry in item.session.transcript.grouped().top {
      let kind =
        switch entry.kind {
        case .prompt: "prompt"
        case .thinking(let text): text.isEmpty ? "thought" : "thinking"
        case .tool(let call): call.result?.images.isEmpty == false ? "image" : call.name
        case .text(let text): text.contains("|---") ? "table" : "prose"
        default: "other"
        }
      real[kind, default: []].append(entry)
    }
    let actions = CanvasRowActions()
    for round in 0..<4 {
      for (kind, entries) in real.sorted(by: { $0.key < $1.key }) {
        mount(kind, round, in: pane) {
          CanvasRowView(
            inputs: CanvasRowInputs(item: .entry(entries[$0 % entries.count])), actions: actions)
        }
      }
      func header(_ n: Int) -> some View {
        HStack(spacing: 8) {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
          VStack(alignment: .leading, spacing: 2) {
            Text("Bash").fontWeight(.semibold).lineLimit(1)
            Text("swift test --filter Module\(n) | tail -20").font(.callout.monospaced())
              .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      func lines(_ n: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(0..<3, id: \.self) { line in
            Text(verbatim: "Sources/Module\(n).swift:\(line * 7): checked item \(line)")
              .lineLimit(1).truncationMode(.tail)
          }
        }
        .font(.callout.monospaced()).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      func framed(_ content: some View) -> some View {
        content.padding(10)
          .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
          .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
      }
      func group(_ n: Int) -> some View {
        DisclosureGroup(isExpanded: .constant(false)) {
          Text("inside")
        } label: {
          header(n)
        }
      }
      mount("+text", round) { Text(verbatim: "Row \($0)") }
      mount("+header", round) { header($0) }
      mount("+header.help", round) { header($0).help("Module \($0)") }
      mount("+header.tap", round) { header($0).contentShape(Rectangle()).onTapGesture {} }
      mount("+header.hover", round) { header($0).onHover { _ in } }
      mount("+header.pointer", round) { header($0).pointerStyle(.link) }
      mount("+header.menu", round) { header($0).contextMenu { Button("Open") {} } }
      mount("+header.a11y", round) {
        header($0).accessibilityElement(children: .contain).accessibilityIdentifier("a\($0)")
      }
      mount("+header.select", round) { header($0).textSelection(.enabled) }
      mount("+header.button", round) { n in
        Button {
        } label: {
          header(n)
        }.buttonStyle(.plain)
      }
      mount("+header.framed", round) { framed(header($0)) }
      mount("+group", round) { group($0) }
      mount("+group.framed", round) { framed(group($0)) }
      mount("+lines", round) { lines($0) }
      mount("+lines.mask", round) {
        lines($0).mask {
          LinearGradient(
            colors: [.black, .black.opacity(0.2)], startPoint: .top, endPoint: .bottom)
        }
      }
      mount("+card", round) { n in
        framed(
          VStack(alignment: .leading, spacing: 6) {
            group(n)
            lines(n)
          })
      }
    }
    func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
    for name in names {
      let runs = phases[name] ?? []
      let total = runs.map { $0.reduce(0, +) }
      print(
        String(
          format:
            "BENCH mixed-mount %@ make=%.2f measure=%.2f place=%.2f draw=%.2f total=%.2f max=%.2f",
          name.padding(toLength: 17, withPad: " ", startingAt: 0), median(runs.map { $0[0] }),
          median(runs.map { $0[1] }), median(runs.map { $0[2] }), median(runs.map { $0[3] }),
          median(total), total.max() ?? 0))
    }
  }

  /// What hosted rows that only move cost, a scroll tick: a page of the same row, carried past
  /// with nothing mounted, by what the row holds.
  @Test func moving() async throws {
    guard Self.environment["DRAKAR_BENCH_MIXED"] == "move" else { return }
    defer { try? FileManager.default.removeItem(at: folder) }
    let (project, item, window, _) = try await open()
    defer {
      item.session.stop()
      window.close()
    }
    let bash = item.session.transcript.grouped().top.filter {
      if case .tool(let call) = $0.kind {
        call.name == "Bash" && call.result?.images.isEmpty == true
      } else {
        false
      }
    }
    let read = item.session.transcript.grouped().top.filter {
      if case .tool(let call) = $0.kind { call.name == "Read" } else { false }
    }
    let prompt = item.session.transcript.grouped().top.filter {
      if case .prompt = $0.kind { true } else { false }
    }
    let table = item.session.transcript.grouped().top.filter {
      if case .text(let text) = $0.kind { text.contains("|---") } else { false }
    }
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 900))
    scroll.drawsBackground = false
    window.contentView = scroll
    let environment = HostedRowEnvironment()
    var values = EnvironmentValues()
    values.sessionFolder = URL(filePath: "/tmp/project")
    values.openInEditor = OpenInEditorAction(workspace: project.workspace)
    values.cardDisclosure = CardDisclosure()
    environment.seed(values)
    let actions = CanvasRowActions()
    var results: [String: [Double]] = [:]
    var names: [String] = []
    func move(_ name: String, _ make: (Int) -> NSView) async throws {
      let page = FlippedPage(frame: NSRect(x: 0, y: 0, width: 900, height: 3000))
      for n in 0..<14 {
        let view = make(n)
        view.frame = NSRect(x: 20, y: 400 + CGFloat(n) * 60, width: 760, height: 56)
        page.addSubview(view)
      }
      scroll.documentView = page
      try await Task.sleep(for: .milliseconds(150))
      let clip = scroll.contentView
      let sweep = Sweep(count: 50) { index in
        clip.scroll(to: NSPoint(x: 0, y: CGFloat(index * 6)))
        scroll.reflectScrolledClipView(clip)
      }
      let link = scroll.displayLink(target: sweep, selector: #selector(Sweep.tick(_:)))
      link.add(to: .main, forMode: .common)
      while !sweep.done { try await Task.sleep(for: .milliseconds(20)) }
      try #require(window.occlusionState.contains(.visible))
      if results[name] == nil { names.append(name) }
      results[name, default: []].append(sweep.mainMS / 50)
    }
    func raw(_ content: some View) -> NSView {
      let host = NSHostingView(rootView: content)
      host.sizingOptions = []
      host.safeAreaRegions = []
      return host
    }
    func hosted<Content: View>(_ n: Int, _ content: Content) -> NSView {
      let rows = HostedRows<Int, Content> { _ in content }
      rows.environment = environment
      let row = rows.row("\(n)", n)
      _ = row.update(n, width: 760)
      return row.view
    }
    func entry(_ list: [Transcript.Entry], _ n: Int) -> some View {
      CanvasRowView(inputs: CanvasRowInputs(item: .entry(list[n % list.count])), actions: actions)
        .environment(\.self, values)
    }
    func label(_ n: Int) -> some View { Text(verbatim: "Row \(n) of the page") }
    for _ in 0..<3 {
      try await move("none") { _ in NSView() }
      try await move("raw text") { raw(label($0)) }
      try await move("raw geometry") {
        raw(
          label($0).onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: { _ in
          })
      }
      try await move("raw help") { raw(label($0).help("Row \($0)")) }
      try await move("raw hover") { raw(label($0).onHover { _ in }) }
      try await move("raw markdown") {
        raw(MarkdownText(blocks: MarkdownBlock.parse("One **line** of prose, row \($0).")))
      }
      try await move("raw tap") { raw(label($0).onTapGesture {}) }
      try await move("raw pointer") { raw(label($0).pointerStyle(.link)) }
      try await move("raw menu") { raw(label($0).contextMenu { Button("Open") {} }) }
      try await move("raw select") { raw(label($0).textSelection(.enabled)) }
      try await move("raw button") { n in
        raw(
          Button {
          } label: {
            label(n)
          }.buttonStyle(.plain))
      }
      try await move("raw a11y") {
        raw(label($0).accessibilityElement(children: .contain).accessibilityIdentifier("a\($0)"))
      }
      try await move("raw group") { n in
        raw(
          DisclosureGroup(isExpanded: .constant(false)) {
            label(n)
          } label: {
            label(n)
          })
      }
      try await move("raw bash") { raw(entry(bash, $0)) }
      try await move("raw read") { raw(entry(read, $0)) }
      try await move("raw prompt") { raw(entry(prompt, $0)) }
      try await move("raw table") { raw(entry(table, $0)) }
      try await move("hosted text") { hosted($0, label($0)) }
      try await move("hosted bash") { hosted($0, entry(bash, $0)) }
    }
    for name in names {
      let runs = (results[name] ?? []).sorted()
      print(
        "BENCH mixed-move \(name.padding(toLength: 14, withPad: " ", startingAt: 0)) msPerTick="
          + runs.map { String(format: "%.2f", $0) }.joined(separator: " "))
    }
  }

  private final class FlippedPage: NSView {
    override var isFlipped: Bool { true }
  }

  // MARK: Memory

  /// Lays out and draws inside a pool of its own. The one around a test empties only at its
  /// end, and keeps every row that left the canvas until then.
  private static func turnRunLoop(for seconds: Double) {
    autoreleasepool {
      let end = Date(timeIntervalSinceNow: seconds)
      while end.timeIntervalSinceNow > 0, RunLoop.main.run(mode: .default, before: end) {}
    }
  }

  /// The same rows gone over again and again. What is allocated should settle, whatever the
  /// number of rows made. `DRAKAR_HEAP` names a prefix for a `heap` listing before and after.
  @Test func memory() async throws {
    guard Self.environment["DRAKAR_BENCH_MIXED"] == "memory" else { return }
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, item, window, scroll) = try await open()
    defer {
      item.session.stop()
      window.close()
    }
    func run(_ tool: String, _ arguments: [String], to name: String) async throws {
      guard let prefix = Self.environment["DRAKAR_HEAP"] else { return }
      let process = Process()
      process.executableURL = URL(filePath: "/usr/bin/" + tool)
      process.arguments = arguments + ["\(getpid())"]
      let file = URL(filePath: prefix + name)
      FileManager.default.createFile(atPath: file.path, contents: nil)
      process.standardOutput = try FileHandle(forWritingTo: file)
      try process.run()
      while process.isRunning { Self.turnRunLoop(for: 0.05) }
    }
    func heap(_ name: String) async throws { try await run("heap", ["-s"], to: name) }
    // Every row view seen, held weakly, with the pass that first showed it.
    let seen = NSMapTable<NSView, NSString>.weakToStrongObjects()
    func note(_ view: NSView, _ sweep: Int) {
      if let row = view as? NSHostingView<HostedRowContent<CanvasRowView>>,
        seen.object(forKey: row) == nil
      {
        var name = "other"
        if case .entry(let entry) = row.rootView.row.inputs.item {
          switch entry.kind {
          case .tool(let call): name = call.result?.images.isEmpty == false ? "image" : call.name
          case .thinking(let text): name = text.isEmpty ? "thought" : "thinking"
          case .text: name = "text"
          case .prompt: name = "prompt"
          default: break
          }
        }
        seen.setObject("\(sweep) \(name)" as NSString, forKey: row)
      }
      for child in view.subviews { note(child, sweep) }
    }
    let clip = scroll.contentView
    let sweeps = Self.environment["DRAKAR_SWEEPS"].flatMap(Int.init) ?? 10
    try #require(Self.checkers() == 0)
    for sweep in 0..<sweeps {
      let from = clip.bounds.minY
      for _ in 0..<100 {
        autoreleasepool {
          let y = clip.bounds.minY + (sweep % 2 == 0 ? -90 : 90)
          clip.scroll(to: NSPoint(x: 0, y: max(0, y)))
          scroll.reflectScrolledClipView(clip)
          note(scroll, sweep)
        }
        Self.turnRunLoop(for: 0.016)
      }
      Self.turnRunLoop(for: 0.4)
      try #require(window.occlusionState.contains(.visible))
      try #require(abs(clip.bounds.minY - from) >= 0.9 * 9000, "it barely moved")
      var stats = malloc_statistics_t()
      malloc_zone_statistics(nil, &stats)
      print(
        "BENCH mixed-memory sweep=\(sweep) hosts=\(Self.hosts(in: scroll)) mib=\(try Self.footprint()) used=\(Double(stats.size_in_use) / 1_048_576) held=\(Double(stats.size_allocated) / 1_048_576)"
      )
      if sweep == 1 { try await heap("-first.txt") }
      if sweep == sweeps - 1 { try await heap("-last.txt") }
    }
    var kinds: [String: Int] = [:]
    var old: [UnsafeMutableRawPointer] = []
    for case let row as NSView in seen.keyEnumerator().allObjects where row.superview == nil {
      let name = seen.object(forKey: row)! as String
      kinds[name, default: 0] += 1
      // Not one of the rows kept: those are from the last passes.
      if name.first == "1" { old.append(Unmanaged.passUnretained(row).toOpaque()) }
    }
    print("BENCH mixed-alive \(kinds.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })")
    for (i, row) in old.prefix(2).enumerated() {
      try await run("leaks", ["--traceTree=\(row)"], to: "-trace\(i).txt")
    }
  }

  // MARK: Streaming

  /// A reply streamed below the whole history.
  @Test func streaming() async throws {
    guard Self.environment["DRAKAR_BENCH_MIXED"] == "scroll" else { return }
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, item, window, scroll) = try await open()
    defer {
      item.session.stop()
      window.close()
    }
    let tokens = 400
    let done = folder.appending(path: "claude.done")
    let script = """
      import json, pathlib, sys, time
      def out(e): print(json.dumps({"type": "stream_event", "event": e}), flush=True)
      out({"type": "message_start", "message": {"id": "live"}})
      out({"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}})
      start = time.monotonic()
      for i in range(\(tokens)):
          word = "\\n\\n**Point** " if i % 40 == 0 else "word "
          out({"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": word}})
          time.sleep(max(0, start + (i + 1) * 0.01 - time.monotonic()))
      pathlib.Path(sys.argv[1]).touch()
      """
    try Data(script.utf8).write(to: folder.appending(path: "live.py"))
    // The next prompt reads its turn from a pipe the live reply is written to.
    let runner = folder.appending(path: "turn\(Self.turns)")
    _ = mkfifo(runner.path(percentEncoded: false), 0o600)
    let process = Process()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments = [
      "-c", "/usr/bin/python3 -I -u \"$1\" \"$2\" > \"$3\"", "sh",
      folder.appending(path: "live.py").path(percentEncoded: false),
      done.path(percentEncoded: false), runner.path(percentEncoded: false),
    ]
    let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    let main = Bench.mainThreadCPU()
    item.session.send("go")
    try process.run()
    try await Bench.wait(for: done)
    try await Task.sleep(for: .milliseconds(300))
    let clip = scroll.contentView
    let height = try #require(scroll.documentView).frame.height
    guard case .text(let text)? = item.session.displayedTranscript.entries.last?.kind else {
      Issue.record("no streamed reply")
      return
    }
    try #require(text.count > tokens * 4)
    print(
      "BENCH mixed-stream mainPerToken=\(Bench.ms(Bench.mainThreadCPU() - main) / Double(tokens)) cpuPerToken=\(Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e6 / Double(tokens)) following=\(clip.bounds.maxY >= height - 60)"
    )
  }
}

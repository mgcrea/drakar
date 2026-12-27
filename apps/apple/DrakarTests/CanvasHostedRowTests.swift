import AppKit
import RenderKitScroll
import SupportKitTestHost
import SwiftUI
import Testing

@testable import Drakar
@testable import DrakarKit

@MainActor
struct CanvasHostedRowTests {
  @Test func onlyProseIsDrawnByTheCanvas() {
    #expect(CanvasProse.isProse("Plain **bold** text.\n\n- one\n- two"))
    for rich in [
      "a\n\n```swift\nlet x = 1\n```", "| a | b |\n|---|---|\n| 1 | 2 |", "![shot](/tmp/a.png)",
      "a\n\n---\n\nb", "a\n\n> quoted", "~~Delete it~~ Keep it",
    ] {
      #expect(!CanvasProse.isProse(rich), "\(rich)")
    }
    // A reply that grows a table while it streams stops being prose.
    var prose = CanvasProse()
    let before = prose.isProse("a", "text")
    let after = prose.isProse("a", "text\n\n| a | b |\n|---|---|\n| 1 | 2 |")
    #expect(before && !after)
  }

  @Test func aHostedRowMeasuresAtItsWidthAndOnlyWhenItChanges() {
    var transcript = Transcript()
    transcript.addPrompt(String(repeating: "a long prompt that has to wrap ", count: 20))
    let hosted = CanvasHostedRows()
    let rows = hosted.rows
    let inputs = CanvasRowInputs(item: .entry(transcript.entries[0]))
    let row = rows.row("row:a", inputs)
    let wide = row.update(inputs, width: 800)
    let narrow = row.update(inputs, width: 300)
    #expect(wide > 20 && wide < 2000)
    #expect(narrow > wide * 1.5)
    #expect(row.update(inputs, width: 800) == wide)
    #expect(row.view.constraints.isEmpty)
    // In the canvas, only a change measures again.
    let canvas = NSView()
    canvas.addSubview(row.view)
    let before = row.measurements
    for _ in 0..<3 { _ = row.update(inputs, width: 800) }
    #expect(row.measurements == before)
    _ = row.update(inputs, width: 700)
    #expect(row.measurements == before + 1)
    var timed = inputs
    timed.showsTime = true
    _ = row.update(timed, width: 700)
    #expect(row.measurements == before + 2)
  }

  /// Every card built reads its own state in its body: opening one must not redraw the others.
  @Test func openingACardLeavesTheOthersAlone() {
    let cards = CardDisclosure()
    var redrawn: [String] = []
    for id in ["a", "b"] {
      withObservationTracking {
        _ = cards.isOpen(id)
      } onChange: {
        MainActor.assumeIsolated { redrawn.append(id) }
      }
    }
    cards.set("a", open: true)
    #expect(redrawn == ["a"])
    #expect(cards.isOpen("a") && !cards.isOpen("b"))
  }

  @Test func rowsComeBackAsTheyWereUntilTheLimit() {
    var transcript = Transcript()
    transcript.addPrompt("one")
    let inputs = CanvasRowInputs(item: .entry(transcript.entries[0]))
    let hosted = CanvasHostedRows()
    let rows = hosted.rows
    let first = rows.row("0", inputs)
    #expect(rows.row("0", inputs) === first)
    for i in 1...rows.limit { _ = rows.row("\(i)", inputs) }
    #expect(rows.count == rows.limit)
    #expect(rows.row("0", inputs) !== first)
    rows.keep { $0 == "5" }
    #expect(rows.count == 1)
  }

  /// A row that opens moves what is below it, keeps its place, and survives eviction.
  @Test func aRowThatGrowsMovesTheRowsBelow() async throws {
    let window = HostedWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500))
    defer { window.close() }
    let scroll = CanvasScrollView(frame: CGRect(x: 0, y: 0, width: 600, height: 500))
    scroll.drawsAhead = true
    scroll.detachesRows = true
    window.contentView?.addSubview(scroll)
    var transcript = Transcript()
    transcript.apply(
      .itemStarted(
        .init(id: "t", parent: nil, kind: .thinking("line one\nline two\nline three\nline four"))))
    transcript.addPrompt("below")
    try #require(transcript.entries.count == 2)
    let hosted = CanvasHostedRows()
    let rows = hosted.rows
    hosted.actions.thinking.setOrder { [transcript] in [transcript.entries[0].id] }
    rows.needsTiling = { [weak scroll] in scroll?.needsLayout = true }
    let entries = transcript.entries
    scroll.apply(ids: entries.map { "row:" + $0.id }, jump: nil) { i, width, _ in
      let inputs = CanvasRowInputs(item: .entry(entries[i]))
      let row = rows.row("row:" + entries[i].id, inputs)
      return (row.view, row.update(inputs, width: width))
    } visible: { _ in
    }
    let top = rows.row("row:" + entries[0].id, .init(item: .entry(entries[0])))
    let below = rows.row(
      "row:" + entries[1].id, .init(item: .entry(entries[1])))
    window.contentView?.layoutSubtreeIfNeeded()
    let closed = top.height
    let before = below.view.frame.minY
    #expect(top.view.superview === scroll.documentView)
    hosted.actions.thinking.setAll(expanded: true)
    let deadline = ContinuousClock.now + .seconds(30)
    while top.height <= closed || below.view.frame.minY <= before {
      try #require(ContinuousClock.now < deadline, "the row never grew")
      try await Task.sleep(for: .milliseconds(20))
      window.contentView?.layoutSubtreeIfNeeded()
    }
    #expect(below.view.frame.minY - before == top.height - closed)
    // Closed again, it is a row like any other.
    hosted.actions.thinking.setAll(expanded: false)
    while top.height > closed {
      try #require(ContinuousClock.now < deadline, "the row never closed")
      try await Task.sleep(for: .milliseconds(20))
      window.contentView?.layoutSubtreeIfNeeded()
    }
  }

  @Test func aNewEnvironmentMeasuresTheRowAgain() {
    var transcript = Transcript()
    transcript.addPrompt(String(repeating: "a prompt that wraps ", count: 30))
    let inputs = CanvasRowInputs(item: .entry(transcript.entries[0]))
    let hosted = CanvasHostedRows()
    let rows = hosted.rows
    let row = rows.row("a", inputs)
    let before = row.update(inputs, width: 600)
    var values = EnvironmentValues()
    values.lineSpacing = 20
    rows.environment.set(values)
    #expect(row.update(inputs, width: 600) > before)
  }

  @Test func onlyAFreshRevealMovesACanvasShownAgain() {
    var transcript = Transcript()
    transcript.addPrompt("one")
    let id = transcript.entries[0].id
    func opened(_ at: Date, top: String? = nil) -> String? {
      CanvasTranscript.Coordinator().destination(
        nil, transcript: transcript, visible: [], following: true,
        reveal: RevealRequest(callID: id, serial: 1, at: at), top: top)
    }
    #expect(opened(.now) == id)
    #expect(opened(.now.addingTimeInterval(-60)) == nil)
    // Asked for in a session left scrolled up, it comes before the saved place.
    #expect(opened(.now, top: "saved") == id)
    #expect(opened(.now.addingTimeInterval(-60), top: "saved") == "saved")
  }

  /// A canvas that hosts cards has to be asked to open one, not only to scroll to it.
  @Test func revealingACallGoesThroughTheTranscript() throws {
    let project = Project(folder: FileManager.default.temporaryDirectory)
    let item = project.newSession(agent: .claude, select: false)
    let window = HostedWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300))
    defer { window.close() }
    let canvas = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    window.contentView?.addSubview(canvas)
    canvas.apply(ids: ["row:call"], jump: nil) { _, _, old in
      (old ?? NSView(), 40)
    } visible: { _ in
    }
    item.find.canvas = canvas
    item.reveal(call: "call")
    #expect(item.revealRequest == nil)
    item.find.canvasHostsCards = true
    item.reveal(call: "call")
    #expect(item.revealRequest?.callID == "call")
  }

  @Test func anUnansweredCallIsNotEvicted() {
    var transcript = Transcript()
    transcript.apply(
      .itemStarted(
        .init(
          id: "q", parent: nil,
          kind: .tool(.init(id: "q", name: "AskUserQuestion", input: .object([:]), kind: .question))
        )))
    transcript.addPrompt("one")
    let asked = CanvasRowInputs(item: .entry(transcript.entries[0]))
    let other = CanvasRowInputs(item: .entry(transcript.entries[1]))
    let hosted = CanvasHostedRows()
    let rows = hosted.rows
    var isWaiting = true
    rows.isKept = { $0 == "q" && isWaiting }
    let first = rows.row("q", asked)
    func fill(_ name: String) {
      for i in 0...rows.limit {
        _ = rows.row("\(name)\(i)", other)
      }
    }
    fill("a")
    #expect(rows.row("q", asked) === first)
    // Its result came while it was off screen, where nothing updates the row.
    isWaiting = false
    fill("b")
    #expect(rows.count == rows.limit)
    #expect(rows.row("q", asked) !== first)
  }

  /// A question asked again after its process ended has a result, and still takes an answer.
  @Test func aQuestionAskedAgainKeepsItsRow() throws {
    var transcript = Transcript()
    transcript.apply(
      .itemStarted(
        .init(
          id: "q", parent: nil,
          kind: .tool(.init(id: "q", name: "AskUserQuestion", input: .object([:]), kind: .question))
        )))
    #expect(CanvasTranscript.isUnanswered(row: "row:q", in: transcript))
    let ended = try #require(Transcript.ToolCall.sessionEndedPrefixes.first)
    transcript.apply(.toolResult(callID: "q", .init(content: ended, isError: true)))
    #expect(transcript.unansweredQuestion?.id == "q")
    #expect(CanvasTranscript.isUnanswered(row: "row:q", in: transcript))
    transcript.addPrompt("something else")
    #expect(!CanvasTranscript.isUnanswered(row: "row:q", in: transcript))
  }

  private func calls(_ count: Int) throws -> [Transcript.Entry] {
    let pixel = try #require(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9"
          + "awAAAABJRU5ErkJggg=="))
    let image = ToolResultImage(
      thumbnail: pixel, pixelWidth: 800, pixelHeight: 455, mediaType: "image/png", file: nil,
      data: pixel)
    let input = JSONValue.object(["command": .string("shot")])
    return (0..<count).map {
      .init(
        id: "\($0)",
        kind: .tool(
          .init(
            id: "\($0)", name: "Bash", input: input,
            kind: ClaudeTools.kind(name: "Bash", input: input),
            result: .init(content: "a\nb", isError: false, images: [image]))))
    }
  }

  /// What the reader opened is the session's: a row made anew shows it, and has its height.
  @Test func anOpenCardOutlivesItsRow() throws {
    let inputs = CanvasRowInputs(item: .entry(try calls(1)[0]))
    let cards = CardDisclosure()
    func height() -> CGFloat {
      let hosted = CanvasHostedRows()
      let rows = hosted.rows
      var values = EnvironmentValues()
      values.cardDisclosure = cards
      rows.environment.set(values)
      return rows.row("0", inputs).update(inputs, width: 600)
    }
    let closed = height()
    cards.set("0", open: true)
    let open = height()
    #expect(open != closed)
    cards.set("0", open: false)
    #expect(height() == closed)
  }

  /// A strip of images scrolls sideways. A vertical scroll with the pointer over it is the
  /// transcript's.
  @Test func aScrollOverACardsImagesMovesTheTranscript() async throws {
    let window = HostedWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500))
    defer { window.close() }
    let scroll = CanvasScrollView(frame: CGRect(x: 0, y: 0, width: 700, height: 500))
    scroll.drawsAhead = true
    window.contentView = scroll
    let entries = try calls(20)
    let hosted = CanvasHostedRows()
    let rows = hosted.rows
    scroll.apply(ids: entries.map(\.id), jump: "5") { i, width, _ in
      let inputs = CanvasRowInputs(item: .entry(entries[i]))
      let row = rows.row(entries[i].id, inputs)
      return (row.view, row.update(inputs, width: width))
    } visible: { _ in
    }
    func strip(in view: NSView) -> NSScrollView? {
      if let found = view as? NSScrollView, found !== scroll { return found }
      return view.subviews.lazy.compactMap { strip(in: $0) }.first
    }
    let deadline = ContinuousClock.now + .seconds(30)
    while strip(in: scroll) == nil {
      try #require(ContinuousClock.now < deadline, "no strip of images")
      window.layoutIfNeeded()
      try await Task.sleep(for: .milliseconds(20))
    }
    let images = try #require(strip(in: scroll))
    let before = scroll.contentView.bounds.minY
    let wheel = try #require(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -40, wheel2: 0,
        wheel3: 0))
    let event = try #require(NSEvent(cgEvent: wheel))
    // A strip SwiftUI has just built can drop its first event (3 runs in 14, 2026-12-23) and
    // takes the next. A scroll is many events, so send them until one moves the transcript.
    while scroll.contentView.bounds.minY == before {
      try #require(ContinuousClock.now < deadline, "the scroll was swallowed")
      images.scrollWheel(with: event)
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(scroll.contentView.bounds.minY > before)
  }

  /// A row mounted ahead, above the first one shown, grows upward, not over what is read.
  @Test func aRowPreparedAboveGrowsAwayFromTheReader() async throws {
    let window = HostedWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300))
    defer { window.close() }
    let scroll = CanvasScrollView(frame: CGRect(x: 0, y: 0, width: 600, height: 300))
    scroll.drawsAhead = true
    scroll.detachesRows = true
    scroll.spreadsMounts = true
    window.contentView = scroll
    var transcript = Transcript()
    let long = (0..<30).map { "line \($0)" }.joined(separator: "\n")
    transcript.apply(.itemStarted(.init(id: "t", parent: nil, kind: .thinking(long))))
    for i in 0..<40 { transcript.addPrompt("prompt \(i)") }
    let entries = transcript.entries
    let hosted = CanvasHostedRows()
    let rows = hosted.rows
    hosted.actions.thinking.setOrder { [entries[0].id] }
    rows.needsTiling = { [weak scroll] in scroll?.needsLayout = true }
    scroll.apply(ids: entries.map(\.id), jump: nil) { i, width, _ in
      let inputs = CanvasRowInputs(item: .entry(entries[i]))
      let row = rows.row(entries[i].id, inputs)
      return (row.view, row.update(inputs, width: width))
    } visible: { _ in
    }
    let clip = scroll.contentView
    for _ in 0..<2000 where !scroll.preparedIDs.contains(entries[0].id) {
      clip.scroll(to: NSPoint(x: 0, y: max(0, clip.bounds.minY - 4)))
      window.layoutIfNeeded()
    }
    try #require(scroll.preparedIDs.contains(entries[0].id))
    let row = rows.row(entries[0].id, .init(item: .entry(entries[0])))
    let next = rows.row(entries[1].id, .init(item: .entry(entries[1])))
    let closed = row.height
    hosted.actions.thinking.setAll(expanded: true)
    let deadline = ContinuousClock.now + .seconds(30)
    while row.height <= closed || scroll.needsLayout {
      try #require(ContinuousClock.now < deadline, "the row never grew")
      try await Task.sleep(for: .milliseconds(20))
      window.layoutIfNeeded()
    }
    #expect(row.view.frame.height == row.height)
    #expect(row.view.frame.maxY <= next.view.frame.minY)
  }

  /// Rows past the limit are freed, not only forgotten. The run loop turns in a pool of its own:
  /// the one around a test empties only when the test ends, and holds every view until then.
  @Test func evictedRowsAreFreed() throws {
    var views: [() -> NSView?] = []
    let window = HostedWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300))
    defer { window.close() }
    let scroll = CanvasScrollView(frame: CGRect(x: 0, y: 0, width: 600, height: 300))
    scroll.drawsAhead = true
    scroll.detachesRows = true
    window.contentView = scroll
    let entries = try calls(60)
    let hosted = CanvasHostedRows()
    let rows = hosted.rows
    rows.limit = 8
    func turn() {
      autoreleasepool {
        window.layoutIfNeeded()
        RunLoop.main.run(until: .now + 0.02)
      }
    }
    autoreleasepool {
      scroll.apply(ids: entries.map(\.id), jump: nil) { i, width, _ in
        let inputs = CanvasRowInputs(item: .entry(entries[i]))
        let before = rows.made
        let row = rows.row(entries[i].id, inputs)
        if rows.made > before { views.append { [weak view = row.view] in view } }
        return (row.view, row.update(inputs, width: width))
      } visible: { _ in
      }
    }
    for entry in entries {
      autoreleasepool { _ = scroll.jump(to: entry.id) }
      turn()
    }
    func alive() -> Int { autoreleasepool { views.filter { $0() != nil }.count } }
    #expect(rows.made > 40)
    let deadline = ContinuousClock.now + .seconds(30)
    while alive() > rows.count, ContinuousClock.now < deadline { turn() }
    #expect(alive() <= rows.count, "\(alive()) views alive for \(rows.count) kept")
  }

  @Test func theMixedModeTakesAnyTranscriptAndDrawsAhead() throws {
    var transcript = Transcript()
    #expect(!CanvasTranscript.supports(transcript, mode: .mixed))
    transcript.addPrompt("p")
    transcript.addNotice("n")
    #expect(CanvasTranscript.supports(transcript, mode: .mixed))
    #expect(!CanvasTranscript.supports(transcript, mode: .atlas))
    #expect(CanvasTranscript.drawsAhead(.mixed, benchmark: true))
    #expect(
      CanvasTranscript.resolvedMode(
        enabled: true, voiceOver: false, override: nil, benchmark: false)
        == .mixed)
  }
}

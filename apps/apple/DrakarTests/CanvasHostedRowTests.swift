import AppKit
import DrakarCanvas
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
      "a\n\n---\n\nb",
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
    let rows = CanvasHostedRows()
    let inputs = CanvasRowInputs(item: .entry(transcript.entries[0]))
    let row = rows.row("row:a", inputs, agentName: "Claude")
    let wide = row.update(inputs, width: 800)
    let narrow = row.update(inputs, width: 300)
    #expect(wide > 20 && wide < 2000)
    #expect(narrow > wide * 1.5)
    #expect(row.update(inputs, width: 800) == wide)
    #expect(row.view.constraints.isEmpty)
  }

  @Test func rowsComeBackAsTheyWereUntilTheLimit() {
    var transcript = Transcript()
    transcript.addPrompt("one")
    let inputs = CanvasRowInputs(item: .entry(transcript.entries[0]))
    let rows = CanvasHostedRows()
    let first = rows.row("0", inputs, agentName: "Claude")
    #expect(rows.row("0", inputs, agentName: "Claude") === first)
    for i in 1...rows.limit { _ = rows.row("\(i)", inputs, agentName: "Claude") }
    #expect(rows.count == rows.limit)
    #expect(rows.row("0", inputs, agentName: "Claude") !== first)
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
    let rows = CanvasHostedRows()
    rows.actions.thinking.setOrder { [transcript] in [transcript.entries[0].id] }
    rows.needsTiling = { [weak scroll] in scroll?.needsLayout = true }
    let entries = transcript.entries
    scroll.apply(ids: entries.map { "row:" + $0.id }, jump: nil) { i, width, _ in
      let inputs = CanvasRowInputs(item: .entry(entries[i]))
      let row = rows.row("row:" + entries[i].id, inputs, agentName: "Claude")
      return (row.view, row.update(inputs, width: width))
    } visible: { _ in
    }
    let top = rows.row("row:" + entries[0].id, .init(item: .entry(entries[0])), agentName: "Claude")
    let below = rows.row(
      "row:" + entries[1].id, .init(item: .entry(entries[1])), agentName: "Claude")
    window.contentView?.layoutSubtreeIfNeeded()
    let closed = top.height
    let before = below.view.frame.minY
    #expect(top.view.superview === scroll.documentView)
    rows.actions.thinking.setAll(expanded: true)
    let deadline = ContinuousClock.now + .seconds(5)
    while top.height <= closed || below.view.frame.minY <= before {
      try #require(ContinuousClock.now < deadline, "the row never grew")
      try await Task.sleep(for: .milliseconds(20))
      window.contentView?.layoutSubtreeIfNeeded()
    }
    #expect(below.view.frame.minY - before == top.height - closed)
    // Closed again, it is a row like any other.
    rows.actions.thinking.setAll(expanded: false)
    while top.height > closed {
      try #require(ContinuousClock.now < deadline, "the row never closed")
      try await Task.sleep(for: .milliseconds(20))
      window.contentView?.layoutSubtreeIfNeeded()
    }
  }

  /// A row given another's inputs is as high as one made for them, whichever way it goes.
  @Test func aReusedRowIsLikeANewOne() throws {
    func call(_ id: String, _ output: String, images: Bool = false) throws -> CanvasRowInputs {
      var entry = try calls(1)[0]
      guard case .tool(var call) = entry.kind else { throw CancellationError() }
      call.id = id
      call.result?.content = output
      if !images { call.result?.images = [] }
      entry = .init(id: id, kind: .tool(call))
      return CanvasRowInputs(item: .entry(entry))
    }
    let long = try call("long", (0..<30).map { "line \($0)" }.joined(separator: "\n"))
    let short = try call("short", "one")
    let other = try call("other", "one\ntwo")
    let image = try call("image", "one", images: true)
    func fresh(_ inputs: CanvasRowInputs) -> CGFloat {
      CanvasHostedRows().row("x", inputs, agentName: "Claude").update(inputs, width: 600)
    }
    let cards = CardDisclosure()
    let rows = CanvasHostedRows()
    var values = EnvironmentValues()
    values.cardDisclosure = cards
    rows.environment.set(values)
    rows.reuses = true
    rows.limit = 1
    #expect(rows.row("a", long, agentName: "Claude").update(long, width: 600) == fresh(long))
    let first = rows.row("a", long, agentName: "Claude")
    for (id, inputs) in [("b", short), ("c", other), ("d", long)] {
      let row = rows.row(id, inputs, agentName: "Claude")
      #expect(row === first)
      #expect(row.update(inputs, width: 600) == fresh(inputs))
      #expect(rows.count == 1)
    }
    // On screen, it is not up for reuse.
    let parent = NSView()
    parent.addSubview(first.view)
    #expect(rows.row("e", short, agentName: "Claude") !== first)
    first.view.removeFromSuperview()
    // Nor is an open card, or one that holds images.
    let before = rows.reused
    rows.keep { _ in false }
    cards.set("long", open: true)
    _ = rows.row("f", long, agentName: "Claude").update(long, width: 600)
    _ = rows.row("g", short, agentName: "Claude")
    _ = rows.row("h", image, agentName: "Claude")
    _ = rows.row("i", image, agentName: "Claude")
    #expect(rows.reused == before)
  }

  @Test func aNewEnvironmentMeasuresTheRowAgain() {
    var transcript = Transcript()
    transcript.addPrompt(String(repeating: "a prompt that wraps ", count: 30))
    let inputs = CanvasRowInputs(item: .entry(transcript.entries[0]))
    let rows = CanvasHostedRows()
    let row = rows.row("a", inputs, agentName: "Claude")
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
    canvas.clientReveals = true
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
    let rows = CanvasHostedRows()
    var isWaiting = true
    rows.isUnanswered = { $0 == "q" && isWaiting }
    let first = rows.row("q", asked, agentName: "Claude")
    func fill(_ name: String) {
      for i in 0...rows.limit {
        _ = rows.row("\(name)\(i)", other, agentName: "Claude")
      }
    }
    fill("a")
    #expect(rows.row("q", asked, agentName: "Claude") === first)
    // Its result came while it was off screen, where nothing updates the row.
    isWaiting = false
    fill("b")
    #expect(rows.count == rows.limit)
    #expect(rows.row("q", asked, agentName: "Claude") !== first)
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
      let rows = CanvasHostedRows()
      var values = EnvironmentValues()
      values.cardDisclosure = cards
      rows.environment.set(values)
      return rows.row("0", inputs, agentName: "Claude").update(inputs, width: 600)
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
    let rows = CanvasHostedRows()
    scroll.apply(ids: entries.map(\.id), jump: "5") { i, width, _ in
      let inputs = CanvasRowInputs(item: .entry(entries[i]))
      let row = rows.row(entries[i].id, inputs, agentName: "Claude")
      return (row.view, row.update(inputs, width: width))
    } visible: { _ in
    }
    func strip(in view: NSView) -> NSScrollView? {
      if let found = view as? NSScrollView, found !== scroll { return found }
      return view.subviews.lazy.compactMap { strip(in: $0) }.first
    }
    let deadline = ContinuousClock.now + .seconds(5)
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
    images.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
    while scroll.contentView.bounds.minY == before {
      try #require(ContinuousClock.now < deadline, "the scroll was swallowed")
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(scroll.contentView.bounds.minY > before)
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
        enabled: true, voiceOver: false, renderer: .mixed, override: nil, benchmark: false)
        == .mixed)
  }
}

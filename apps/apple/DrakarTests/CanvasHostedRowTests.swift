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
    for i in 1...CanvasHostedRows.limit { _ = rows.row("\(i)", inputs, agentName: "Claude") }
    #expect(rows.count == CanvasHostedRows.limit)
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
    #expect(top.keepsState)
    #expect(below.view.frame.minY - before == top.height - closed)
    // Closed again, it is a row like any other.
    rows.actions.thinking.setAll(expanded: false)
    while top.height > closed {
      try #require(ContinuousClock.now < deadline, "the row never closed")
      try await Task.sleep(for: .milliseconds(20))
      window.contentView?.layoutSubtreeIfNeeded()
    }
    #expect(!top.keepsState)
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
    #expect(!row.keepsState)
  }

  @Test func onlyAFreshRevealMovesACanvasShownAgain() {
    var transcript = Transcript()
    transcript.addPrompt("one")
    let id = transcript.entries[0].id
    func opened(_ at: Date) -> String? {
      CanvasTranscript.Coordinator().destination(
        nil, transcript: transcript, visible: [], following: true,
        reveal: RevealRequest(callID: id, serial: 1, at: at), top: nil)
    }
    #expect(opened(.now) == id)
    #expect(opened(.now.addingTimeInterval(-60)) == nil)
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
    let first = rows.row("q", asked, agentName: "Claude")
    for i in 0...CanvasHostedRows.limit { _ = rows.row("\(i)", other, agentName: "Claude") }
    #expect(rows.row("q", asked, agentName: "Claude") === first)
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

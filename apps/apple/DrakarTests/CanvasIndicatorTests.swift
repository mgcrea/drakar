import AppKit
import RenderKitText
import SupportKitTestHost
import SwiftUI
import Testing

@testable import Drakar
@testable import DrakarKit
@testable import RenderKitScroll

@MainActor
struct CanvasIndicatorTests {
  @Test func railSkipsRepeatedSnapshotsButAcceptsSessionChanges() async {
    let rail = CanvasRail()
    let source = ProjectSession.ScrollMemory()
    let other = ProjectSession.ScrollMemory()
    var transcript = Transcript()
    transcript.addPrompt("first")
    transcript.addPrompt("second")
    #expect(rail.request(transcript, source: source, serial: 1))
    #expect(!rail.request(transcript, source: source, serial: 1))
    await rail.flushUpdates()
    #expect(rail.shown)
    #expect(!rail.request(transcript, source: source, serial: 1))
    transcript.addPrompt("third")
    #expect(rail.request(transcript, source: source, serial: 2))
    await rail.flushUpdates()
    #expect(rail.timeline.promptCount == 3)
    #expect(rail.request(nil, source: other, serial: 2))
    await rail.flushUpdates()
    #expect(!rail.shown)
  }

  @Test func railJumpsAndReusesOneHoverControl() async throws {
    let scroll = CanvasScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 140))
    scroll.horizontalMargin = 28
    let page = try #require(scroll.documentView)
    let coordinator = CanvasTranscript.Coordinator()
    coordinator.scroll = scroll
    let rail = CanvasRail()
    rail.view = scroll
    rail.coordinator = coordinator
    var transcript = Transcript()
    for i in 0..<12 { transcript.addPrompt("prompt \(i)") }
    let ids = transcript.entries.map(\.id)
    rail.update(transcript)
    scroll.apply(ids: ids.map { "row:" + $0 }, jump: "row:" + ids[0]) { _, _, old in
      (old ?? CanvasRow(), 40)
    } visible: { rows in
      rail.moved(rows.map { String($0.dropFirst(4)) }, isLaidOut: true)
    }
    await rail.flushUpdates()
    #expect(rail.shown)
    #expect(rail.onScreen?.lowerBound == 0)
    let first = try #require(scroll.mountedRow(atDocumentY: 20))
    coordinator.positionCopy(at: page.convert(CGPoint(x: 60, y: 20), to: nil))
    let button = try #require(page.subviews.compactMap { $0 as? NSButton }.first)
    #expect(button.frame.maxX <= first.frame.minX)
    let y = button.frame.minY
    coordinator.positionCopy(at: page.convert(CGPoint(x: 60, y: 60), to: nil))
    #expect(button.isHidden)
    coordinator.positionCopy(at: page.convert(CGPoint(x: 60, y: 75), to: nil))
    #expect(!button.isHidden)
    #expect(button.frame.minY > y)
    #expect(page.subviews.compactMap { $0 as? NSButton }.count == 1)
    coordinator.promptCursor = ids[0]
    rail.jump(ids[6])
    await rail.flushUpdates()
    #expect(coordinator.promptCursor == nil)
    #expect(rail.onScreen?.lowerBound == 6)
    rail.update(nil)
    await rail.flushUpdates()
    #expect(!rail.shown)
  }

  /// The Metal transcript draws plain replies itself and hosts the others: both wrap at the same
  /// words, and the copy button is on the same side.
  @Test func aDrawnReplyWrapsAndCopiesLikeAHostedOne() throws {
    let width: CGFloat = 928
    var transcript = Transcript()
    transcript.addPrompt("prompt")
    var entry = try #require(transcript.entries.first)
    // One word longer each time, so that some of them wrap in the copy button's column.
    for count in stride(from: 150, through: 180, by: 3) {
      entry.kind = .text(Array(repeating: "word", count: count).joined(separator: " "))
      let hosted = CanvasHostedRows().rows.row(entry.id, CanvasRowInputs(item: .entry(entry)))
      let expected = hosted.update(CanvasRowInputs(item: .entry(entry)), width: width)
      let drawn = CanvasRow().update(entry, width: width - CopyPlacement.room, mode: .mixed)
      #expect(abs(drawn - expected) < 2, "\(count) words: \(drawn) drawn, \(expected) hosted")
    }

    let scroll = CanvasScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 140))
    scroll.horizontalMargin = 28
    let page = try #require(scroll.documentView)
    let coordinator = CanvasTranscript.Coordinator()
    coordinator.scroll = scroll
    scroll.apply(ids: ["row:tall"], jump: "row:tall") { _, _, _ in
      let row = CanvasRow()
      row.copyRoom = CopyPlacement.room
      return (row, 600)
    } visible: { _ in
    }
    let row = try #require(scroll.mountedRow(atDocumentY: 20) as? CanvasRow)
    coordinator.positionCopy(at: page.convert(CGPoint(x: 60, y: 20), to: nil))
    let button = try #require(page.subviews.compactMap { $0 as? NSButton }.first)
    #expect(button.frame.maxX == row.frame.maxX)
    // In sight, though the reply ends below the pane.
    #expect(scroll.contentView.bounds.contains(button.frame))
    // Clear of Latest, which floats over the pane's corner: a click on Copy must not jump.
    #expect(CanvasPosition.showsFollow(scroll))
    let latest = NSHostingView(rootView: FollowButton(isRunning: true, hasUnseenOutput: true) {})
    #expect(latest.fittingSize.height > 20)
    let latestTop = scroll.contentView.bounds.maxY - 12 - latest.fittingSize.height
    #expect(button.frame.maxY <= latestTop)
    // The row leaves the button's column alone, even mounted over it.
    let over = CGPoint(x: button.frame.midX, y: button.frame.midY)
    #expect(row.hitTest(over) == nil)
    #expect(row.hitTest(CGPoint(x: row.frame.minX + 10, y: over.y)) === row)
  }

  @Test func promptCommandsAreConsumedOnce() throws {
    var transcript = Transcript()
    transcript.addPrompt("one")
    transcript.addPrompt("two")
    let ids = transcript.entries.map(\.id)
    let coordinator = CanvasTranscript.Coordinator()
    func destination(_ step: TranscriptFind.PromptStep?) -> String? {
      coordinator.destination(
        step, transcript: transcript, visible: ids, following: true, reveal: nil, top: nil)
    }
    #expect(destination(.init(forward: false)) == nil)
    let back = TranscriptFind.PromptStep(forward: false)
    #expect(destination(back) == ids.last)
    #expect(destination(back) == nil)
    #expect(destination(.init(forward: false)) == ids.first)
    #expect(destination(.init(forward: true)) == ids.last)
    coordinator.beganScroll(Notification(name: NSScrollView.willStartLiveScrollNotification))
    #expect(coordinator.promptCursor == nil)
  }

  @Test func dayHeadingsFollowPromptDatesAndStayOutOfSelection() throws {
    var transcript = Transcript()
    let now = Date()
    transcript.addPrompt("one", at: now)
    transcript.addPrompt("two", at: now)
    var rows = transcript.entries
    let coordinator = CanvasTranscript.Coordinator()
    #expect(coordinator.snapshot(rows, showsTimes: true).days == [rows[0].id])
    rows[1].at = now.addingTimeInterval(172800)
    #expect(coordinator.snapshot(rows, showsTimes: true).days == Set(rows.map(\.id)))
    #expect(coordinator.snapshot(rows, showsTimes: false).days.isEmpty)
    let row = CanvasRow()
    let height = row.update(rows[0], width: 320, mode: .hybrid, showsTimes: true, startsDay: true)
    #expect(row.accessibilityLabel()?.hasPrefix(MessageTime.day(now)) == true)
    row.beginSelection(at: CGPoint(x: -1, y: height))
    row.extendSelection(to: CGPoint(x: 310, y: 0))
    #expect(row.selectedText == "one")
    let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: now))
    _ = row.update(
      rows[0], width: 320, mode: .hybrid, showsTimes: true, startsDay: true, now: tomorrow)
    #expect(row.accessibilityLabel()?.hasPrefix(MessageTime.day(now, now: tomorrow)) == true)
    #expect(row.selectedText == "one")
    let short = row.update(rows[0], width: 320, mode: .hybrid, showsTimes: true)
    #expect(short < height)
    #expect(row.selectedText == "one")
  }

  @Test func streamingSelectionChecksRenderedPrefix() throws {
    let row = CanvasRow()
    let selection = CanvasSelection()
    let session = ProjectSession.ScrollMemory()
    row.selection = selection
    var entry = Transcript.Entry(
      id: "a", kind: .text("hello"),
      parentToolUseID: nil, context: nil, messageID: nil, thinkingSince: nil, thinkingDuration: nil)
    func render(_ text: String) {
      entry.kind = .text(text)
      _ = row.update(entry, width: 320, mode: .hybrid)
      selection.validate([entry], session: session)
    }
    render("hello")
    let start = CGPoint(x: -1, y: 5)
    let end = CGPoint(x: 310, y: 5)
    row.beginSelection(at: start)
    row.extendSelection(to: end)
    render("hello world")
    #expect(selection.selectedText == "hello")
    row.extendSelection(to: end)
    row.endSelection(at: end)
    #expect(selection.selectedText == "hello world")
    render("hello world\u{301}")
    #expect(selection.selectedText == nil)
    render("**hello")
    row.beginSelection(at: start)
    row.extendSelection(to: end)
    row.endSelection(at: end)
    #expect(selection.selectedText == "**hello")
    render("**hello**")
    #expect(row.selectedText == nil)
    #expect(selection.selectedText == nil)
    // A caret past the end of what the text became, its markup now closed.
    render("**hello")
    row.beginSelection(at: end)
    row.endSelection(at: end)
    render("**hello**")
    row.beginSelection(at: start, extending: true)
    #expect(selection.selectedText == "hello")
  }

  /// A conversation moves to the standard transcript at its first tool call or thinking: text
  /// of another size would jump there.
  @Test func textHasTheStandardTranscriptsSizes() throws {
    func sizes(_ kind: Transcript.Kind) throws -> Set<CGFloat> {
      let row = CanvasRow()
      let entry = Transcript.Entry(
        id: "a", kind: kind, parentToolUseID: nil, context: nil, messageID: nil,
        thinkingSince: nil, thinkingDuration: nil)
      _ = row.update(entry, width: 320, mode: .hybrid)
      let text = try #require(row.textLayout?.attributedString)
      var found = Set<CGFloat>()
      text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { font, _, _ in
        if let font = font as? NSFont { found.insert(font.pointSize) }
      }
      return found
    }
    let body = NSFont.systemFontSize
    let code = NSFont.preferredFont(forTextStyle: .callout).pointSize
    #expect(try sizes(.prompt("hello")) == [body])
    #expect(try sizes(.text("hello")) == [body])
    #expect(try sizes(.text("hello\n\n```\nlet a = 1\n```")) == [body, code])
    #expect(try sizes(.text("| a | b |\n| --- | --- |\n| 1 | 2 |")) == [body])
  }

  @Test func onlyModesThatUseMetalAreMarked() {
    #expect(CanvasTranscript.Mode.hybrid.metalUse != nil)
    #expect(CanvasTranscript.Mode.atlas.metalUse != nil)
    #expect(CanvasTranscript.Mode.mixed.metalUse != nil)
    #expect(CanvasTranscript.Mode.retained.metalUse == nil)
    #expect(CanvasTranscript.Mode.cpu.metalUse == nil)
    #expect(DrawnCanvasMode.defaultValue == nil)
  }

  @Test func promptTimeIsExcludedFromCopy() throws {
    let row = CanvasRow()
    let selection = CanvasSelection()
    row.selection = selection
    var entry = Transcript.Entry(
      id: "a", kind: .prompt("hello"),
      parentToolUseID: nil, context: nil, messageID: nil, thinkingSince: nil, thinkingDuration: nil)
    let plain = row.update(entry, width: 320, mode: .hybrid, showsTimes: true)
    entry.at = Date()
    let height = row.update(entry, width: 320, mode: .hybrid, showsTimes: true)
    #expect(height > plain)
    let layout = try #require(row.textLayout)
    _ = row.update(entry, width: 320, mode: .hybrid, showsTimes: true)
    #expect(row.textLayout === layout)
    row.beginSelection(at: CGPoint(x: -1, y: height))
    row.extendSelection(to: CGPoint(x: 310, y: 0))
    #expect(row.selectedText == "hello")
    #expect(row.messageText == "hello")
    #expect(selection.selectedText == "hello")
    let hidden = row.update(entry, width: 320, mode: .hybrid, showsTimes: false)
    #expect(hidden == plain)
    #expect(row.selectedText == "hello")
    entry.kind = .prompt("hello\r")
    let timed = row.update(entry, width: 320, mode: .hybrid, showsTimes: true)
    row.beginSelection(at: CGPoint(x: -1, y: timed))
    row.extendSelection(to: CGPoint(x: 310, y: 0))
    #expect(row.selectedText == "hello\r")
    #expect(selection.selectedText == "hello\r")
    row.beginSelection(at: CGPoint(x: 0, y: 1))
    row.extendSelection(to: CGPoint(x: 100, y: 1))
    #expect(selection.selectedText == nil)
  }

  @Test func clicksSelectWordsAndParagraphs() throws {
    let row = CanvasRow()
    let selection = CanvasSelection()
    row.selection = selection
    let entry = Transcript.Entry(
      id: "a", kind: .text("alpha beta gamma\n\nsecond paragraph"),
      parentToolUseID: nil, context: nil, messageID: nil, thinkingSince: nil, thinkingDuration: nil)
    let height = row.update(entry, width: 320, mode: .hybrid)
    let layout = try #require(row.textLayout)
    let text = try #require(row.accessibilityLabel()) as NSString
    func middle(_ word: String) -> CGPoint {
      let rect = layout.selectionRects(for: text.range(of: word))[0]
      return CGPoint(x: rect.midX, y: rect.midY)
    }
    row.beginSelection(at: middle("beta"), clicks: 2)
    #expect(selection.selectedText == "beta")
    // Going on by whole words, either way, without losing the first.
    row.extendSelection(to: middle("gamma"))
    #expect(selection.selectedText == "beta gamma")
    row.extendSelection(to: middle("alpha"))
    #expect(selection.selectedText == "alpha beta")
    row.endSelection(at: middle("alpha"))
    row.beginSelection(at: middle("beta"), clicks: 3)
    #expect(selection.selectedText?.trimmingCharacters(in: .newlines) == "alpha beta gamma")
    row.endSelection(at: middle("beta"))
    // Shift moves the nearer end.
    row.beginSelection(at: middle("beta"), clicks: 2)
    row.endSelection(at: middle("beta"))
    row.beginSelection(at: CGPoint(x: 319, y: middle("gamma").y), extending: true)
    #expect(selection.selectedText == "beta gamma")
    row.endSelection(at: middle("gamma"))
    row.beginSelection(at: CGPoint(x: -1, y: middle("gamma").y), extending: true)
    #expect(selection.selectedText == "alpha beta gamma")
    row.endSelection(at: .zero)
    // Select All takes the message clicked, with nothing selected in it.
    row.beginSelection(at: middle("beta"))
    row.endSelection(at: middle("beta"))
    #expect(selection.selectedText == nil)
    let all = NSMenuItem(title: "", action: #selector(NSText.selectAll(_:)), keyEquivalent: "")
    #expect(selection.validateUserInterfaceItem(all))
    selection.selectAll(nil)
    #expect(selection.selectedText == text as String)
    #expect(height > 0)
    // From a click alone, Shift goes on from where it was.
    let from = layout.selectionRects(for: text.range(of: "beta"))[0]
    row.beginSelection(at: CGPoint(x: from.minX, y: from.midY))
    row.endSelection(at: CGPoint(x: from.minX, y: from.midY))
    row.beginSelection(at: CGPoint(x: 319, y: from.midY), extending: true)
    #expect(selection.selectedText == "beta gamma")
  }

  /// A click is remembered with its message, not its row: Select All after a scroll away, and
  /// after more of the reply came, takes all of it.
  @Test func selectAllOutlivesTheRowClicked() {
    let selection = CanvasSelection()
    let session = ProjectSession.ScrollMemory()
    var entry = Transcript.Entry(
      id: "a", kind: .text("one **two**"),
      parentToolUseID: nil, context: nil, messageID: nil, thinkingSince: nil, thinkingDuration: nil)
    selection.validate([entry], session: session)
    do {
      let row = CanvasRow()
      row.selection = selection
      _ = row.update(entry, width: 320, mode: .atlas)
      row.beginSelection(at: CGPoint(x: 4, y: 6))
      row.endSelection(at: CGPoint(x: 4, y: 6))
    }
    entry.kind = .text("one **two** three")
    selection.validate([entry], session: session)
    #expect(selection.selectedText == nil)
    selection.selectAll(nil)
    #expect(selection.selectedText == "one two three")
    let back = CanvasRow()
    back.selection = selection
    _ = back.update(entry, width: 320, mode: .atlas)
    #expect(back.selectedText == "one two three")
    selection.validate([entry], session: ProjectSession.ScrollMemory())
    #expect(selection.selectedText == nil)
  }

  @Test func aSelectionInAReplyIsQuotedAndSearched() throws {
    let window = HostedWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200))
    defer { window.close() }
    let content = try #require(window.contentView)
    let anchor = NSView()
    var taken: [String] = []
    ReplyQuoteRouter.shared.register(anchor) { taken.append($0) }
    defer { ReplyQuoteRouter.shared.unregister(anchor) }
    let row = CanvasRow()
    let selection = CanvasSelection()
    row.selection = selection
    content.addSubview(anchor)
    content.addSubview(row)
    content.addSubview(selection)
    let event = try #require(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
    )
    func quote(_ kind: Transcript.Kind) -> NSMenuItem? {
      let entry = Transcript.Entry(
        id: "a", kind: kind, parentToolUseID: nil, context: nil, messageID: nil,
        thinkingSince: nil, thinkingDuration: nil)
      _ = row.update(entry, width: 320, mode: .hybrid)
      row.beginSelection(at: CGPoint(x: 4, y: 6), clicks: 2)
      row.endSelection(at: CGPoint(x: 4, y: 6))
      return row.menu(for: event)?.items.first { $0.title == ReplyQuote.menuTitle }
    }
    #expect(quote(.prompt("hello there")) == nil)
    let item = try #require(quote(.text("hello there")))
    _ = (item.target as? NSObject)?.perform(item.action, with: item)
    #expect(taken == ["> hello"])
    window.makeFirstResponder(selection)
    #expect(FindRouting.selectedText(in: window) == "hello")
  }

  /// The bar names what the standard transcript's does: the turn being read, once its prompt
  /// is out of sight.
  @Test func theRailNamesTheTurnBeingRead() async throws {
    let rail = CanvasRail()
    let source = ProjectSession.ScrollMemory()
    var transcript = Transcript()
    transcript.addPrompt("first")
    transcript.addNotice("a")
    let first = transcript.entries[0].id
    let a = transcript.entries[1].id
    rail.request(nil, source: source, serial: 1, newest: first)
    await rail.flushUpdates()
    // Not laid out yet: nothing is away.
    #expect(rail.reading == .init(id: first, isAway: false))
    rail.moved([a], isLaidOut: true)
    await rail.flushUpdates()
    #expect(rail.reading == .init(id: first, isAway: true))
    rail.moved([first, a], isLaidOut: true)
    await rail.flushUpdates()
    #expect(rail.reading == .init(id: first, isAway: false))
    // Only queued prompts in view.
    rail.moved([], isLaidOut: true)
    await rail.flushUpdates()
    #expect(rail.reading == .init(id: first, isAway: true))
    transcript.addPrompt("second")
    transcript.addNotice("b")
    let second = transcript.entries[2].id
    let b = transcript.entries[3].id
    rail.request(transcript, source: source, serial: 2, newest: second)
    rail.moved([a], isLaidOut: true)
    await rail.flushUpdates()
    #expect(rail.reading == .init(id: first, isAway: true))
    rail.moved([b], isLaidOut: true)
    await rail.flushUpdates()
    #expect(rail.reading == .init(id: second, isAway: true))
  }

  /// The viewport keeps its rows out of the view tree. Selecting, copying, following a link and
  /// hovering must work as if they were in it.
  @Test func detachedRowsSelectLinkAndCopy() throws {
    let entries = (0..<60).map { i in
      Transcript.Entry(
        id: "\(i)", kind: .text(i == 31 ? "[Site](https://example.com)" : "Reply \(i) hello"),
        parentToolUseID: nil, context: nil, messageID: nil, thinkingSince: nil,
        thinkingDuration: nil)
    }
    let coordinator = CanvasTranscript.Coordinator()
    let selection = coordinator.selection
    selection.validate(entries, session: ProjectSession.ScrollMemory())
    let view = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 300))
    view.horizontalMargin = 28
    view.drawsAhead = true
    view.detachesRows = true
    coordinator.scroll = view
    let window = HostedWindow(contentRect: view.frame)
    window.contentView = view
    var opened: URL?
    func show(_ jump: String) {
      view.apply(ids: entries.map(\.id), jump: jump) { i, width, old in
        let row = old as? CanvasRow ?? CanvasRow()
        row.selection = selection
        row.position = i
        row.openURL = OpenURLAction {
          opened = $0
          return .handled
        }
        return (row, row.update(entries[i], width: width, mode: .atlas))
      } visible: { _ in
      }
    }
    show("30")
    let page = try #require(view.documentView)
    func row(_ text: String) throws -> CanvasRow {
      let rows = stride(from: view.contentView.bounds.minY, to: view.contentView.bounds.maxY, by: 4)
        .compactMap { view.mountedRow(atDocumentY: $0) as? CanvasRow }
      return try #require(rows.first { $0.messageText?.contains(text) == true })
    }
    var target: NSView?
    func send(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) throws {
      let location = page.convert(point, to: nil)
      let event = try #require(
        NSEvent.mouseEvent(
          with: type, location: location, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: clicks,
          pressure: 1))
      // As a window does: the rest of a press goes where it began.
      if type == .leftMouseDown { target = view.hitTest(location) }
      let target = try #require(target)
      switch type {
      case .leftMouseDown: target.mouseDown(with: event)
      case .leftMouseDragged: target.mouseDragged(with: event)
      default: target.mouseUp(with: event)
      }
    }
    let first = try row("Reply 30")
    #expect(first.superview == nil)
    // Hovering offers Copy without attaching the row.
    coordinator.positionCopy(
      at: page.convert(CGPoint(x: first.frame.midX, y: first.frame.midY), to: nil))
    let button = try #require(page.subviews.compactMap { $0 as? NSButton }.first)
    #expect(!button.isHidden && first.superview == nil)
    // So is the pointer's shape, over the text and beside it.
    func cursor(x: CGFloat) -> NSCursor? {
      let at = page.convert(CGPoint(x: x, y: first.frame.midY), to: nil)
      return coordinator.textCursor(at: at, hit: coordinator.hit(at: at))
    }
    #expect(cursor(x: first.frame.minX + 10) == .iBeam)
    #expect(cursor(x: first.frame.maxX + 5) == nil)
    #expect(first.superview == nil)
    // Drag across the line.
    let y = first.frame.minY + 6
    try send(.leftMouseDown, CGPoint(x: first.frame.minX, y: y))
    try send(.leftMouseDragged, CGPoint(x: first.frame.maxX - 1, y: y))
    try send(.leftMouseUp, CGPoint(x: first.frame.maxX - 1, y: y))
    #expect(selection.selectedText == "Reply 30 hello")
    #expect(window.firstResponder === selection)
    #expect(first.superview === page && !first.subviews.isEmpty)
    // The selection leaves with its row and is drawn again when the row comes back.
    show("0")
    #expect(first.superview == nil)
    show("30")
    let again = try row("Reply 30")
    #expect(again.selectedText == "Reply 30 hello")
    #expect(again.superview === page && !again.subviews.isEmpty)
    // A double click, whose first press attached the row and left it to be detached.
    let word = try row("Reply 32")
    let spot = CGPoint(x: word.frame.minX + 6, y: word.frame.minY + 6)
    for clicks in 1...2 {
      try send(.leftMouseDown, spot, clicks: clicks)
      view.needsLayout = true
      window.layoutIfNeeded()
      try send(.leftMouseUp, spot, clicks: clicks)
      window.layoutIfNeeded()
    }
    #expect(selection.selectedText == "Reply")
    #expect(word.superview === page && !word.subviews.isEmpty)
    // One click on a detached row follows its link.
    let link = try row("Site")
    #expect(link.superview == nil)
    let point = CGPoint(x: link.frame.minX + 6, y: link.frame.minY + 6)
    try send(.leftMouseDown, point)
    try send(.leftMouseUp, point)
    #expect(opened?.absoluteString == "https://example.com")
    #expect(selection.selectedText == nil)
  }

  @Test func selectionSurvivesEvictionAndReflow() throws {
    let entry = Transcript.Entry(
      id: "a", kind: .text("[Source](src/main.swift#L8)"),
      parentToolUseID: nil, context: nil, messageID: nil, thinkingSince: nil, thinkingDuration: nil)
    let session = ProjectSession.ScrollMemory()
    let selection = CanvasSelection()
    selection.validate([entry], session: session)
    let window = HostedWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 100))
    let page = try #require(window.contentView)
    let row = CanvasRow()
    row.selection = selection
    page.addSubview(row)
    let folder = URL(filePath: "/tmp")
    _ = row.update(entry, width: 300, mode: .hybrid, localFolder: folder)
    let rect = try #require(
      row.textLayout?.selectionRects(for: NSRange(location: 0, length: 1)).first)
    let point = CGPoint(x: rect.midX, y: rect.midY)
    var opened: URL?
    row.openURL = OpenURLAction {
      opened = $0
      return .handled
    }
    row.beginSelection(at: point)
    row.endSelection(at: point)
    #expect(opened?.absoluteString == "src/main.swift#L8")
    opened = nil
    _ = row.update(entry, width: 300, mode: .hybrid)
    row.beginSelection(at: point)
    row.endSelection(at: point)
    #expect(opened == nil)
    row.frame.size = CGSize(width: 300, height: 50)
    let event = try #require(
      NSEvent.mouseEvent(
        with: .leftMouseDown,
        location: row.convert(CGPoint(x: 0, y: point.y), to: nil), modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
        clickCount: 1, pressure: 1))
    row.mouseDown(with: event)
    let end = CGPoint(x: 290, y: point.y)
    row.extendSelection(to: end)
    row.endSelection(at: end)
    row.removeFromSuperview()
    let copyItem = NSMenuItem(
      title: "Copy", action: #selector(CanvasSelection.copy(_:)), keyEquivalent: "c")
    #expect(selection.validateUserInterfaceItem(copyItem))
    #expect(window.firstResponder === selection)
    #expect(window.firstResponder?.responds(to: #selector(CanvasSelection.copy(_:))) == true)
    #expect(selection.selectedText == "Source")
    let replacement = CanvasRow()
    replacement.selection = selection
    _ = replacement.update(entry, width: 210, mode: .hybrid)
    #expect(replacement.selectedText == "Source")
    _ = replacement.update(entry, width: 180, mode: .hybrid)
    #expect(replacement.selectedText == "Source")
    selection.validate([entry], session: ProjectSession.ScrollMemory())
    #expect(selection.selectedText == nil)
    #expect(!selection.validateUserInterfaceItem(copyItem))
    #expect(replacement.subviews.isEmpty)
  }

  /// Links as the standard transcript opens them, with the pointer and the menu saying so.
  @Test func everyKindOfLinkWorks() throws {
    func row(_ source: String) throws -> (CanvasRow, CGPoint) {
      let row = CanvasRow()
      let entry = Transcript.Entry(
        id: "a", kind: .text(source), parentToolUseID: nil, context: nil,
        messageID: nil, thinkingSince: nil, thinkingDuration: nil)
      row.frame.size = CGSize(
        width: 320, height: row.update(entry, width: 320, mode: .mixed))
      let rect = try #require(
        row.textLayout?.selectionRects(for: NSRange(location: 0, length: 1)).first)
      return (row, CGPoint(x: rect.midX, y: rect.midY))
    }
    for url in ["https://example.com/a", "mailto:a@example.com", "vscode://file/a"] {
      let (row, point) = try row("[hello](\(url)) there")
      #expect(row.link(at: point)?.absoluteString == url)
      #expect(row.cursor(at: point) == .pointingHand)
      #expect(row.cursor(at: CGPoint(x: 300, y: point.y)) == .iBeam)
    }
    // A file with no folder to find it in: a runner's.
    for url in ["file:///tmp/a.swift", "a.swift:12", "https:///a"] {
      let (row, point) = try row("[hello](\(url)) there")
      #expect(row.link(at: point) == nil, "\(url)")
    }
    let (linked, point) = try row("[hello](mailto:a@example.com) there")
    let event = try #require(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: linked.convert(point, to: nil), modifierFlags: [],
        timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    #expect(linked.menu(for: event)?.items.prefix(2).map(\.title) == ["Open Link", "Copy Link"])
  }

  @Test func aDragScrollsOnlyWhereItsMessageGoesOn() {
    let pane = CGRect(x: 0, y: 100, width: 300, height: 200)
    let tall = CGRect(x: 0, y: 50, width: 300, height: 400)
    let short = CGRect(x: 0, y: 150, width: 300, height: 50)
    #expect(CanvasRow.scrollsDrag(to: 310, visible: pane, row: tall))
    #expect(CanvasRow.scrollsDrag(to: 90, visible: pane, row: tall))
    #expect(!CanvasRow.scrollsDrag(to: 200, visible: pane, row: tall))
    #expect(!CanvasRow.scrollsDrag(to: 310, visible: pane, row: short))
  }

  @Test func canvasInteractionsReuseLayout() throws {
    let source = "[hello](https://example.com) 🌍"
    let entry = Transcript.Entry(
      id: "a", kind: .text(source), parentToolUseID: nil, context: nil,
      messageID: nil, thinkingSince: nil, thinkingDuration: nil)
    let page = NSView()
    let row = CanvasRow()
    page.addSubview(row)
    let height = row.update(entry, width: 320, mode: .hybrid)
    row.frame.size = CGSize(width: 320, height: height)
    let layout = try #require(row.textLayout)
    let rect = try #require(layout.selectionRects(for: NSRange(location: 0, length: 1)).first)
    let start = CGPoint(x: rect.midX, y: rect.midY)
    let end = CGPoint(x: 310, y: rect.midY)
    var opened: [URL] = []
    row.openURL = OpenURLAction {
      opened.append($0)
      return .handled
    }
    #expect(row.link(at: end) == nil)
    row.beginSelection(at: start)
    row.extendSelection(to: start)
    row.endSelection(at: start)
    #expect(opened.map(\.absoluteString) == ["https://example.com"])
    #expect(row.subviews.isEmpty)
    row.beginSelection(at: end)
    row.extendSelection(to: CGPoint(x: -1, y: start.y))
    row.endSelection(at: start)
    #expect(row.selectedText == "hello 🌍")
    #expect(row.messageText == source)
    #expect(row.textLayout === layout)
    #expect(row.subviews.count == 1)
    row.removeFromSuperview()
    #expect(row.selectedText == nil)
    #expect(row.subviews.isEmpty)
    row.beginSelection(at: start)
    row.extendSelection(to: end)
    row.endSelection(at: start)
    #expect(opened.count == 1)
    let before = row.selectedText
    _ = row.update(entry, width: 260, mode: .hybrid)
    #expect(row.selectedText == before)
  }

  @Test func mountedRowExchangePreservesContent() throws {
    let page = NSView()
    let attached = CanvasRow()
    let incoming = CanvasRow()
    page.addSubview(attached)
    func entry(_ text: String) -> Transcript.Entry {
      Transcript.Entry(
        id: text, kind: .text(text), parentToolUseID: nil, context: nil,
        messageID: nil, thinkingSince: nil, thinkingDuration: nil)
    }
    _ = attached.update(entry("First"), width: 320, mode: .atlas)
    _ = incoming.update(entry("Second reply"), width: 320, mode: .atlas)
    let costs = [attached.preparedCost, incoming.preparedCost]
    let layouts = [try #require(attached.textLayout), try #require(incoming.textLayout)]
    for turn in 1...4 {
      #expect(attached.exchangeContent(with: incoming))
      #expect(attached.superview === page)
      #expect(incoming.superview == nil)
      for (offset, row) in [attached, incoming].enumerated() {
        let index = (turn + offset) % 2
        #expect(row.textLayout === layouts[index])
        #expect(row.preparedCost == costs[index])
        #expect(row.accessibilityLabel() == layouts[index].attributedString.string)
      }
    }
  }

  @Test func detachedIndicatorExpiresAndReattachmentCancelsExpiry() async throws {
    let coordinator = CanvasTranscript.Coordinator()
    let host = NSHostingView(rootView: HostedIndicator())
    let page = NSView()
    coordinator.indicator = host
    coordinator.didTile()
    let cancelled = try #require(coordinator.expiry)
    page.addSubview(host)
    coordinator.didTile()
    await cancelled.value
    #expect(coordinator.indicator === host)
    host.removeFromSuperview()
    coordinator.didTile()
    let expiry = try #require(coordinator.expiry)
    await expiry.value
    #expect(coordinator.indicator == nil)
  }

  @Test func clearingAnOldTurnDoesNotExpireTheNextIndicator() async throws {
    let coordinator = CanvasTranscript.Coordinator()
    coordinator.indicator = NSHostingView(rootView: HostedIndicator())
    coordinator.didTile()
    let old = try #require(coordinator.expiry)
    coordinator.clearIndicator()
    #expect(coordinator.indicator == nil)
    let replacement = NSHostingView(rootView: HostedIndicator())
    coordinator.indicator = replacement
    await old.value
    #expect(coordinator.indicator === replacement)
  }
}

extension CanvasIndicatorTests {
  @Test func typewriterSettlesAndClearsPreviousVerb() {
    var shown = "Flibbertigibbeting..."
    for cursor in 0..<(WorkingIndicator.width + 3) {
      shown = WorkingIndicator.step(shown: shown, target: "Working...", cursor: cursor)
      if cursor == 0 { #expect(shown.first == "▌") }
    }
    #expect(shown.trimmingCharacters(in: .whitespaces) == "Working...")
  }

  @Test func nativeAnimationFollowsViewportAndAttachment() {
    let window = HostedWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100))
    for agent in [AgentKind.claude, .codex, .grok, .agy] {
      let row = CanvasWorkingIndicator(agent: agent)
      row.frame = NSRect(x: 0, y: 0, width: 400, height: 28)
      window.contentView?.addSubview(row)
      #expect(!row.isAnimating)
      row.inViewport = true
      row.setWindowVisible(false)
      #expect(!row.isAnimating)
      row.setWindowVisible(true)
      row.layoutSubtreeIfNeeded()
      #expect(row.isAnimating)
      #expect(row.accessibilityLabel() == "Working")
      #expect(row.accessibilityRole() == .staticText)
      row.status = "Retrying (2/10)"
      #expect(row.accessibilityLabel() == "Retrying (2/10)")
      row.status = nil
      #expect(row.accessibilityLabel() == "Working")
      row.inViewport = false
      #expect(!row.isAnimating)
      row.inViewport = true
      row.isHidden = true
      #expect(!row.isAnimating)
      row.isHidden = false
      #expect(row.isAnimating)
      row.removeFromSuperview()
      #expect(!row.isAnimating)
    }
  }

  /// The canvas's tracking area sends its owner these by name, and the owner is no
  /// `NSResponder`: Swift's own names for them (`mouseMovedWith:`) threw at every move.
  @Test(arguments: [
    #selector(NSResponder.mouseEntered(with:)), #selector(NSResponder.mouseMoved(with:)),
    #selector(NSResponder.mouseExited(with:)),
  ])
  func thePointerTrackerAnswersAppKit(_ message: Selector) {
    #expect(CanvasTranscript.Coordinator().responds(to: message))
  }
}

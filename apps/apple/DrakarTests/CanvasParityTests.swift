import AppKit
import RenderKitScroll
import RenderKitText
import SupportKitTestHost
import SwiftUI
import Testing

@testable import Drakar
@testable import DrakarKit

/// The Metal transcript draws plain replies itself; the standard one, and the cards Metal hosts,
/// use a text view. A conversation goes from one to the other for a search, so every line has to
/// break at the same word and sit at the same place.
@MainActor
struct CanvasParityTests {
  struct Line: Equatable, CustomStringConvertible {
    var text: String
    var x: CGFloat
    var baseline: CGFloat
    var description: String { "\(text.debugDescription) x \(x) baseline \(baseline)" }
  }

  static let filler = "The quick brown fox jumps over the lazy dog while several agents work. "
  static let prose: [(name: String, text: String)] = [
    ("one line", "Done."),
    ("paragraph", String(repeating: filler, count: 6)),
    ("paragraphs", "First.\n\n" + String(repeating: filler, count: 3) + "\n\nLast."),
    ("soft line breaks", "one\ntwo\n" + String(repeating: filler, count: 2) + "\nthree"),
    ("hard line breaks", "one  \ntwo\\\nthree"),
    (
      "headings",
      (1...6).map { "\(String(repeating: "#", count: $0)) Level \($0) \(filler)\n\nBody \(filler)" }
        .joined(separator: "\n\n")
    ),
    ("a heading alone", "# Title"),
    ("a heading last", "Body\n\n## Title"),
    ("bold, italic, both", "**\(filler)** *\(filler)* ***\(filler)***"),
    ("code spans", String(repeating: "Run `make test-app` then `swift build` again. ", count: 5)),
    ("code in a heading", "## The `CanvasRow` and **bold** \(filler)"),
    ("links", "See [the site](https://example.com) and [a file](Sources/A.swift:12). \(filler)"),
    ("bare link", "https://example.com/a/very/long/path/that/goes/on/and/on/and/on/and/on/and/on"),
    ("an image in a line", "Before ![the shot](/tmp/a.png) after. \(filler)"),
    ("bullets", "- one\n- \(filler)\(filler)\n- three"),
    ("nested bullets", "- one\n  - \(filler)\(filler)\n    - \(filler)\(filler)\n- four"),
    (
      "numbers",
      (8...11).map { "\($0). \(filler)\(filler)" }.joined(separator: "\n")
    ),
    ("a list between paragraphs", "Before:\n\n- one\n- two\n\nAfter."),
    ("a list right after its line", "Before:\n- one\n- two\nAfter."),
    ("task list", "- [ ] open \(filler)\n- [x] done"),
    ("emoji", String(repeating: "Ship it 🚀 👩‍👩‍👧‍👦 🇫🇷 now. ", count: 8)),
    ("accents", String(repeating: "Déjà vu à l’été, cœur naïf. ", count: 8)),
    ("Chinese and Japanese", String(repeating: "修复滚动错误。スクロールの不具合を直す。", count: 8)),
    ("Arabic", String(repeating: "تم إصلاح الخطأ في التمرير. ", count: 10)),
    ("one line of Arabic", "تم إصلاح الخطأ."),
    ("Hebrew with Latin", String(repeating: "תיקון של CanvasRow בגלילה. ", count: 10)),
    ("Hindi and Thai", String(repeating: "स्क्रॉल ठीक किया। แก้ไขการเลื่อนแล้ว ", count: 6)),
    ("a word wider than the pane", String(repeating: "unbroken", count: 40)),
    (
      "a long path",
      "Edited `/Users/me/Projects/" + String(repeating: "folder/", count: 30) + "a.swift`"
    ),
    ("symbols", String(repeating: "a → b ≠ c … “quoted” — dash ✓ ✗ ½ ", count: 6)),
    ("no-break spaces", String(repeating: "10\u{a0}000\u{202f}€ par an ", count: 12)),
    ("HTML", "<b>bold</b> <br> &amp; \(filler)"),
    ("escapes", "\\*not italic\\* 1\\. \(filler)"),
  ]

  static let fallback: Set = [
    "Hindi and Thai", "Arabic", "Hebrew with Latin", "one line of Arabic",
  ]

  /// One of each kind the canvas leaves to a hosted card, which is the standard transcript's own
  /// view. A new kind of block fails to compile here: decide which of the two it is.
  static func isDrawn(_ block: MarkdownBlock) -> Bool {
    switch block {
    case .heading, .paragraph, .listItem: true
    case .code, .quote, .table, .rule, .directive, .image: false
    }
  }

  @Test func everyOtherKindIsHosted() {
    let kinds = [
      "```swift\nlet x = 1\n```", "```\nopen fence", "> quoted", "| a |\n|---|\n| 1 |", "---",
      "::browser-complete{title=\"Done\"}", "![shot](/tmp/a.png)",
    ]
    for text in kinds {
      #expect(MarkdownBlock.parse(text).contains { !Self.isDrawn($0) }, "\(text)")
      for mixed in [text, "Before.\n\n" + text, text + "\n\nAfter."] {
        #expect(
          CanvasProse.isProse(mixed) == MarkdownBlock.parse(mixed).allSatisfy(Self.isDrawn),
          "\(mixed)")
      }
    }
    for text in ["~~struck~~", "a\tb"] { #expect(!CanvasProse.isProse(text), "\(text)") }
  }

  @Test(arguments: [320, 501, 928] as [CGFloat])
  func proseLooksTheSameInBoth(width: CGFloat) throws {
    let window = HostedWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 3000))
    defer { window.close() }
    for (name, text) in Self.prose {
      #expect(CanvasProse.isProse(text), "\(name) is not drawn")
      let entry = Transcript.Entry(
        id: name, kind: .text(text), parentToolUseID: nil, context: nil, messageID: nil,
        thinkingSince: nil, thinkingDuration: nil)
      let row = CanvasRow()
      let drawnHeight = row.update(
        entry, width: width - CopyPlacement.room, mode: .mixed, localFolder: URL(filePath: "/tmp"))
      let layout = try #require(row.textLayout)

      let inputs = CanvasRowInputs(item: .entry(entry))
      let hosted = CanvasHostedRows().rows.row(entry.id, inputs)
      let height = hosted.update(inputs, width: width)
      window.contentView?.addSubview(hosted.view)
      hosted.view.frame = NSRect(x: 0, y: 0, width: width, height: height)
      hosted.view.layoutSubtreeIfNeeded()
      defer { hosted.view.removeFromSuperview() }
      let view = try #require(textView(in: hosted.view))

      #expect(layout.attributedString.string == view.string, "\(name): text")
      let drawn = lines(of: layout)
      let standard = lines(of: view)
      // Core Text rounds a line in a fallback font up where the text view rounds it down.
      let perLine: CGFloat = Self.fallback.contains(name) ? 1 : 0
      // A title's font has a leading, which a text view keeps under its last line.
      let title: CGFloat = name == "a heading alone" ? 1.5 : 0
      #expect(
        abs(drawnHeight - height) <= 1 + perLine * CGFloat(standard.count),
        "\(name): \(drawnHeight), \(height)")
      #expect(drawn.map(\.text) == standard.map(\.text), "\(name): line breaks")
      // The hosted text can stand lower in its row than the top, beside the copy button.
      let top = view.convert(view.bounds, to: hosted.view).minY
      for (i, (a, b)) in zip(drawn, standard).enumerated() {
        let slack = 1 + title + perLine * CGFloat(i + 1)
        #expect(abs(a.x - b.x) < 1, "\(name): \(a), \(b)")
        #expect(abs(a.baseline - b.baseline - top) < slack, "\(name): \(a), \(b) + \(top)")
      }
      checkStyle(of: layout.attributedString, against: view, name)
    }
  }

  /// The glyphs' fonts and colours, and that nothing asks for ink the canvas does not draw.
  private func checkStyle(of drawn: NSAttributedString, against view: NSTextView, _ name: String) {
    guard let storage = view.textStorage, storage.length == drawn.length else { return }
    let all = NSRange(location: 0, length: drawn.length)
    drawn.enumerateAttributes(in: all) { attributes, range, _ in
      // The line ends between blocks carry no font and no ink.
      if drawn.attributedSubstring(from: range).string.allSatisfy(\.isWhitespace) { return }
      storage.enumerateAttributes(in: range) { standard, _, _ in
        compare(attributes, standard, view, name)
      }
    }
  }

  private func compare(
    _ attributes: [NSAttributedString.Key: Any], _ standard: [NSAttributedString.Key: Any],
    _ view: NSTextView, _ name: String
  ) {
    // A text view writes the fallback font it chose over the one asked for: compare the style.
    if let a = attributes[.font] as? NSFont, let b = standard[.font] as? NSFont {
      let traits: NSFontDescriptor.SymbolicTraits = [.bold, .italic, .monoSpace]
      #expect(a.pointSize == b.pointSize, "\(name): \(a), \(b)")
      #expect(
        a.fontDescriptor.symbolicTraits.intersection(traits)
          == b.fontDescriptor.symbolicTraits.intersection(traits), "\(name): \(a), \(b)")
    } else {
      Issue.record("\(name): no font")
    }
    let isLink = standard[.link] != nil
    let color = (isLink ? view.linkTextAttributes?[.foregroundColor] : standard[.foregroundColor])
    #expect(attributes[.foregroundColor] as? NSColor == color as? NSColor, "\(name): colour")
    for ink in [
      NSAttributedString.Key.backgroundColor, .underlineStyle, .strikethroughStyle, .attachment,
    ] {
      #expect(attributes[ink] == nil, "\(name): \(ink.rawValue)")
    }
  }

  /// A reply of several lines: the hand belongs over the link's own line, not its mirror image.
  @Test func thePointerFindsALinkInAnyLine() throws {
    let scroll = CanvasScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
    scroll.horizontalMargin = 28
    scroll.drawsAhead = true
    scroll.detachesRows = true
    let window = HostedWindow(contentRect: scroll.frame)
    defer { window.close() }
    window.contentView = scroll
    let coordinator = CanvasTranscript.Coordinator()
    coordinator.scroll = scroll
    let entry = Transcript.Entry(
      id: "a", kind: .text("[Site](https://example.com)\n\nmiddle\n\nlast"), parentToolUseID: nil,
      context: nil, messageID: nil, thinkingSince: nil, thinkingDuration: nil)
    scroll.apply(ids: ["row:a"], jump: "row:a") { _, width, old in
      let row = old as? CanvasRow ?? CanvasRow()
      row.copyRoom = CopyPlacement.room
      return (row, row.update(entry, width: width - row.copyRoom, mode: .mixed))
    } visible: { _ in
    }
    let page = try #require(scroll.documentView)
    let row = try #require(scroll.mountedRow(atDocumentY: 20) as? CanvasRow)
    func cursor(y: CGFloat) -> NSCursor? {
      let at = page.convert(CGPoint(x: row.frame.minX + 8, y: y), to: nil)
      return coordinator.textCursor(at: at, hit: page)
    }
    #expect(cursor(y: row.frame.minY + 8) == .pointingHand)
    #expect(cursor(y: row.frame.maxY - 8) == .iBeam)

    // The copy button's column takes no press, clicked before or not.
    func press(x: CGFloat) throws -> NSEvent {
      let at = page.convert(CGPoint(x: x, y: row.frame.maxY - 8), to: nil)
      return try #require(
        NSEvent.mouseEvent(
          with: .leftMouseDown, location: at, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 2,
          pressure: 1))
    }
    let beside = try press(x: row.frame.maxX - 10)
    page.mouseDown(with: beside)
    #expect(row.selectedText == nil)
    #expect(page.menu(for: beside) == nil)
    row.mouseDown(with: try press(x: row.frame.minX + 8))
    #expect(row.selectedText == "last")
  }

  /// One line stands at the foot of its copy button's height, and only while it is one line.
  @Test func aShortReplyKeepsItsPlaceAsItChanges() throws {
    let row = CanvasRow()
    func update(_ text: String, width: CGFloat = 400) -> CGFloat {
      let entry = Transcript.Entry(
        id: "a", kind: .text(text), parentToolUseID: nil, context: nil, messageID: nil,
        thinkingSince: nil, thinkingDuration: nil)
      return row.update(entry, width: width, mode: .mixed)
    }
    let link = "[Site](https://example.com) and more"
    #expect(update(link) == CopyPlacement.height)
    let layout = row.textLayout
    #expect(update(link) == CopyPlacement.height)
    #expect(row.textLayout === layout, "laid out again for nothing")
    // Its link and its selection are where the text is, at the foot.
    #expect(row.link(at: CGPoint(x: 8, y: 6)) != nil)
    let selection = try #require(
      row.textLayout?.selectionRects(for: NSRange(location: 0, length: 4)).first)
    #expect(selection.minY >= 0 && selection.maxY <= 17)

    #expect(update(link, width: 60) == 32)
    #expect(update(link) == CopyPlacement.height)
    #expect(update(link + "\n\nsecond") == 40)
    #expect(update("Done.") == CopyPlacement.height)
  }

  private func textView(in view: NSView) -> MarkdownNSTextView? {
    if let view = view as? MarkdownNSTextView { return view }
    for child in view.subviews { if let found = textView(in: child) { return found } }
    return nil
  }

  private func lines(of layout: TextLayout) -> [Line] {
    let text = layout.attributedString.string as NSString
    return layout.lines.map {
      Line(
        text: text.substring(with: $0.range), x: $0.origin.x,
        baseline: layout.size.height - $0.origin.y)
    }
  }

  private func lines(of view: NSTextView) -> [Line] {
    guard let layout = view.layoutManager, let container = view.textContainer else { return [] }
    let text = view.string as NSString
    var lines: [Line] = []
    layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) {
      fragment, used, _, glyphs, _ in
      let range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
      lines.append(
        Line(
          text: text.substring(with: range), x: used.minX,
          baseline: fragment.minY + layout.location(forGlyphAt: glyphs.location).y))
    }
    return lines
  }
}

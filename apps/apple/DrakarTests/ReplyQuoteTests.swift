import AppKit
import SupportKitTestHost
import Testing

@testable import Drakar

/// Quote in Reply: a reply's selection as a block quote, put in the draft without losing it,
/// and routed to the composer of the session the text is in.
@MainActor
@Suite("Quoting a reply into the composer")
struct ReplyQuoteTests {

  @Test("Each line is quoted, blank lines kept inside and dropped around")
  func block() {
    #expect(ReplyQuote.block("One\n\nTwo  \n") == "> One\n>\n> Two")
    #expect(ReplyQuote.block("\n\n  a\r\nb\n\n") == ">   a\n> b")
    #expect(ReplyQuote.block(" \n\t\n") == nil)
    #expect(ReplyQuote.block("") == nil)
  }

  @Test("An empty draft becomes the quote, the caret under it")
  func emptyDraft() {
    let result = ReplyQuote.insert("> Hi", into: "", caret: nil)
    #expect(result.text == "> Hi\n\n")
    #expect(result.caret == result.text.utf16.count)
  }

  @Test("A draft is kept, the quote after it past a blank line")
  func appends() {
    let result = ReplyQuote.insert("> Hi", into: "My notes", caret: nil)
    #expect(result.text == "My notes\n\n> Hi\n\n")
    #expect(result.caret == result.text.utf16.count)

    let trailing = ReplyQuote.insert("> Hi", into: "My notes\n", caret: nil)
    #expect(trailing.text == "My notes\n\n> Hi\n\n")
    let blank = ReplyQuote.insert("> Hi", into: "My notes\n\n", caret: nil)
    #expect(blank.text == "My notes\n\n> Hi\n\n")
  }

  @Test("A caret mid-draft puts the quote after its line, what follows kept after it")
  func midDraft() {
    let draft = "First line\nSecond line"
    // Inside "First".
    let result = ReplyQuote.insert("> Q", into: draft, caret: 3)
    #expect(result.text == "First line\n\n> Q\n\nSecond line")
    let caretIndex = result.text.utf16.index(result.text.utf16.startIndex, offsetBy: result.caret)
    #expect(String(result.text[caretIndex...]) == "Second line")
  }

  @Test("Two quotes in a row stack, both kept")
  func twice() {
    let first = ReplyQuote.insert("> A", into: "", caret: nil)
    let second = ReplyQuote.insert("> B", into: first.text, caret: first.caret)
    #expect(second.text == "> A\n\n> B\n\n")
  }

  @Test("A caret past the end or inside an emoji is taken safely")
  func outOfRange() {
    #expect(ReplyQuote.insert("> Q", into: "ab", caret: 99).text == "ab\n\n> Q\n\n")
    #expect(ReplyQuote.insert("> Q", into: "a👍b", caret: 2).text == "a👍b\n\n> Q\n\n")
    #expect(ReplyQuote.insert("> Q", into: "ab", caret: -3).text == "ab\n\n> Q\n\n")
  }

  @Test("The selection of several ranges is joined by lines")
  func selection() {
    let view = NSTextView()
    view.string = "Hello world, again"
    view.selectedRanges = [NSValue(range: NSRange(location: 0, length: 5))]
    #expect(ReplyQuote.selection(in: view) == "Hello")
    view.selectedRanges = [
      NSValue(range: NSRange(location: 0, length: 5)),
      NSValue(range: NSRange(location: 13, length: 5)),
    ]
    #expect(ReplyQuote.selection(in: view) == "Hello\nagain")
    view.setSelectedRange(NSRange(location: 3, length: 0))
    #expect(ReplyQuote.selection(in: view) == nil)
  }

  @Test("The quote goes to the shown composer of the text's own session")
  func routing() {
    let window = HostedWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [])
    let root = NSView()
    window.contentView = root
    // Two sessions' hosts, as `SessionDeck` holds them; the second hidden.
    let shown = NSView()
    let hidden = NSView()
    root.addSubview(shown)
    root.addSubview(hidden)
    let transcript = NSView()
    let text = NSTextView()
    transcript.addSubview(text)
    shown.addSubview(transcript)

    let shownAnchor = NSView()
    let hiddenAnchor = NSView()
    shown.addSubview(shownAnchor)
    hidden.addSubview(hiddenAnchor)
    hidden.isHidden = true

    let router = ReplyQuoteRouter()
    var took: [String] = []
    router.register(hiddenAnchor) { took.append("hidden:" + $0) }
    router.register(shownAnchor) { took.append("shown:" + $0) }

    text.string = "Quote me please"
    text.setSelectedRange(NSRange(location: 0, length: 8))
    #expect(router.quote(from: text))
    #expect(took == ["shown:> Quote me"])

    // Nothing selected: nothing sent.
    text.setSelectedRange(NSRange(location: 0, length: 0))
    #expect(!router.quote(from: text))

    // No shown composer: no target, and no menu item.
    router.unregister(shownAnchor)
    text.setSelectedRange(NSRange(location: 0, length: 5))
    #expect(router.target(for: text) == nil)
    let menu = router.addItem(to: NSMenu(), for: text)
    #expect(menu.items.isEmpty)

    router.register(shownAnchor) { _ in }
    let offered = router.addItem(to: NSMenu(), for: text)
    #expect(offered.items.first?.title == ReplyQuote.menuTitle)
  }
}

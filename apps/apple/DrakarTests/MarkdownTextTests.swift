import AppKit
import DrakarKit
import SupportKitTestHost
import SwiftUI
import Testing

@testable import Drakar

@MainActor
@Suite("Unified prose Markdown surface")
struct MarkdownTextTests {
  @Test func groupsContiguousProseBlocksAndSeparatesCodeAndTables() {
    let markdown = """
      # Title

      First paragraph.

      - Item one
      - Item two

      > Quote

      ---

      ```swift
      let x = 1
      ```

      After code.

      | A | B |
      |---|---|
      | 1 | 2 |

      Final paragraph.
      """
    let sections = MarkdownSection.group(MarkdownBlock.parse(markdown))
    #expect(sections.count == 5)
    guard case .prose(let head) = sections[0] else {
      Issue.record("Expected leading prose section")
      return
    }
    #expect(head.count == 6)
    guard case .code(let code) = sections[1] else {
      Issue.record("Expected code section")
      return
    }
    #expect(code == "let x = 1")
    guard case .prose(let mid) = sections[2] else {
      Issue.record("Expected middle prose section")
      return
    }
    #expect(mid == [.paragraph("After code.")])
    guard case .table = sections[3] else {
      Issue.record("Expected table section")
      return
    }
    guard case .prose(let tail) = sections[4] else {
      Issue.record("Expected trailing prose section")
      return
    }
    #expect(tail == [.paragraph("Final paragraph.")])
  }

  @Test func attributedStringPreservesStylesLinksAndBlockSpacing() {
    let blocks = MarkdownBlock.parse(
      """
      # Heading

      First `code` and **bold** and [site](https://example.com) and [file](src/Main.swift).

      1. Numbered item
        - Nested bullet

      > Quoted note
      """)
    let folder = URL(filePath: "/tmp/project")
    let full = MarkdownText.attributedString(for: blocks, stripFileLinks: false, folder: folder)
    let text = full.string as NSString

    // All blocks live in one attributed string, so selection can span paragraphs.
    #expect(text.contains("Heading\nFirst code and bold"))
    #expect(text.contains("1. Numbered item\n• Nested bullet\nQuoted note"))

    // Heading font is bold and larger than body.
    let headingRange = text.range(of: "Heading")
    let headingFont =
      full.attribute(.font, at: headingRange.location, effectiveRange: nil) as? NSFont
    #expect(headingFont != nil)
    #expect(headingFont!.pointSize > NSFont.systemFontSize)
    #expect(NSFontManager.shared.traits(of: headingFont!).contains(.boldFontMask))

    // Inline code uses monospaced font.
    let codeRange = text.range(of: "code")
    let codeFont = full.attribute(.font, at: codeRange.location, effectiveRange: nil) as? NSFont
    #expect(codeFont?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true)

    // Both web and file links are preserved when not a runner session.
    let webRange = text.range(of: "site")
    let fileRange = text.range(of: "file")
    #expect(full.attribute(.link, at: webRange.location, effectiveRange: nil) != nil)
    #expect(full.attribute(.link, at: fileRange.location, effectiveRange: nil) != nil)

    // Runner sessions strip file links while keeping web links.
    let stripped = MarkdownText.attributedString(for: blocks, stripFileLinks: true, folder: folder)
    #expect(stripped.attribute(.link, at: webRange.location, effectiveRange: nil) != nil)
    #expect(stripped.attribute(.link, at: fileRange.location, effectiveRange: nil) == nil)

    // Nested bullet is indented beyond top-level list item, and quote is indented by 10pt.
    let numRange = text.range(of: "Numbered item")
    let nestedRange = text.range(of: "Nested bullet")
    let quoteRange = text.range(of: "Quoted note")
    let numStyle =
      full.attribute(.paragraphStyle, at: numRange.location, effectiveRange: nil)
      as? NSParagraphStyle
    let nestedStyle =
      full.attribute(.paragraphStyle, at: nestedRange.location, effectiveRange: nil)
      as? NSParagraphStyle
    let quoteStyle =
      full.attribute(.paragraphStyle, at: quoteRange.location, effectiveRange: nil)
      as? NSParagraphStyle
    #expect(numStyle!.firstLineHeadIndent == 0)
    #expect(numStyle!.headIndent > 0)
    #expect(nestedStyle!.firstLineHeadIndent == 18)
    #expect(nestedStyle!.headIndent > 18)
    #expect(quoteStyle!.firstLineHeadIndent == 10)
    #expect(quoteStyle!.paragraphSpacing == 0)
  }

  @Test func streamingUpdatePreservesActiveSelectionAcrossParagraphs() {
    let view = MarkdownNSTextView(usingTextLayoutManager: false)
    let initial = MarkdownText.attributedString(
      for: MarkdownBlock.parse("First paragraph.\n\nSecond paragraph."))
    view.textStorage?.setAttributedString(initial)

    // Select across the boundary from "paragraph." in first block into "Second" in second block.
    let full = view.string as NSString
    let start = full.range(of: "paragraph.").location
    let secondEnd = NSMaxRange(full.range(of: "Second"))
    let selected = NSRange(location: start, length: secondEnd - start)
    view.setSelectedRange(selected)

    let streamed = MarkdownText.attributedString(
      for: MarkdownBlock.parse(
        "First paragraph.\n\nSecond paragraph.\n\nThird paragraph arriving."))
    MarkdownText.updateStorage(view.textStorage!, in: view, with: streamed)

    #expect(view.selectedRange() == selected)
    #expect((view.string as NSString).substring(with: view.selectedRange()) == "paragraph.\nSecond")
  }

  /// Blocks taken from the last render, and the prefix they say is unchanged, leave the view
  /// holding what rendering every block again does: as a reply grows, when a block before the
  /// end changes, when the last block stops being last (its spacing changes), and when the
  /// text shrinks.
  @Test func reusedBlocksRenderAsAFreshRenderDoes() throws {
    let view = MarkdownNSTextView(usingTextLayoutManager: false)
    let storage = try #require(view.textStorage)
    let fresh = MarkdownNSTextView(usingTextLayoutManager: false)
    let freshStorage = try #require(fresh.textStorage)
    var rendered: [MarkdownText.RenderedBlock] = []
    for text in [
      "# Title\n\nFirst **bold**", "# Title\n\nFirst **bold** paragraph.",
      "# Title\n\nFirst **bold** paragraph.\n\n- one\n- two",
      "# Title\n\nFirst *edited* paragraph.\n\n- one\n- two\n\n> quoted",
      "# Title\n\nFirst *edited* paragraph.\n\n---\n\nAfter the rule.", "# Title",
    ] {
      let blocks = MarkdownBlock.parse(text)
      let (string, unchanged) = MarkdownText.attributedString(
        for: blocks, stripFileLinks: false, folder: nil, reusing: &rendered)
      MarkdownText.updateStorage(storage, in: view, with: string, unchanged: unchanged)
      MarkdownText.updateStorage(
        freshStorage, in: fresh, with: MarkdownText.attributedString(for: blocks))
      #expect(storage.isEqual(to: freshStorage), "\(text)")
    }
  }

  /// A size measured is kept for its width until the text changes, and the container is left
  /// at the width last asked for, as measuring leaves it.
  @Test func aMeasuredSizeIsKeptUntilTheTextChanges() throws {
    let view = MarkdownNSTextView(usingTextLayoutManager: false)
    let coordinator = MarkdownText.Coordinator()
    LinkText.configureTextView(view, delegate: coordinator)
    let storage = try #require(view.textStorage)
    storage.setAttributedString(
      MarkdownText.attributedString(for: MarkdownBlock.parse("A short line.")))
    func size(_ width: CGFloat) -> CGSize? {
      coordinator.size(
        proposal: ProposedViewSize(width: width, height: nil), in: view, fillProposedWidth: false)
    }
    let short = try #require(size(300))
    #expect(size(300) == short)
    _ = size(80)
    #expect(size(300) == short)
    #expect(view.textContainer?.size.width == 300)

    storage.setAttributedString(
      MarkdownText.attributedString(
        for: MarkdownBlock.parse(String(repeating: "A longer paragraph now. ", count: 20))))
    coordinator.textChanged()
    let long = try #require(size(300))
    #expect(long.height > short.height)
    #expect(
      long
        == LinkText.measureSize(
          proposal: ProposedViewSize(width: 300, height: nil), in: view, fillProposedWidth: false))

    // Its ideal size and its size at zero are measured beside the view's own layout, which
    // stays at the width it was last given, and agree with measuring them in it.
    let ideal = coordinator.size(
      proposal: ProposedViewSize(width: nil, height: nil), in: view, fillProposedWidth: false)
    let zero = coordinator.size(
      proposal: ProposedViewSize(width: 0, height: nil), in: view, fillProposedWidth: false)
    #expect(view.textContainer?.size.width == 300)
    #expect(
      ideal
        == LinkText.measureSize(
          proposal: ProposedViewSize(width: nil, height: nil), in: view, fillProposedWidth: false))
    #expect(
      zero
        == LinkText.measureSize(
          proposal: ProposedViewSize(width: 0, height: nil), in: view, fillProposedWidth: false))
    // And they follow the text as it grows.
    storage.append(NSAttributedString(string: "\nOne more line."))
    coordinator.textChanged()
    let grown = coordinator.size(
      proposal: ProposedViewSize(width: nil, height: nil), in: view, fillProposedWidth: false)
    #expect(grown.map(\.height) ?? 0 > ideal.map(\.height) ?? 0)
  }

  @Test func completingAStreamedLinkKeepsItsSelectedText() throws {
    let view = MarkdownNSTextView(usingTextLayoutManager: false)
    let storage = try #require(view.textStorage)
    storage.setAttributedString(
      MarkdownText.attributedString(for: MarkdownBlock.parse("First paragraph.\n\nSee [this")))
    view.setSelectedRange((view.string as NSString).range(of: "this"))

    let completed = MarkdownText.attributedString(
      for: MarkdownBlock.parse("First paragraph.\n\nSee [this link](https://example.com)."))
    MarkdownText.updateStorage(storage, in: view, with: completed)

    #expect((view.string as NSString).substring(with: view.selectedRange()) == "this")
  }

  @Test func hostedMarkdownViewUsesOneSelectableTextViewAcrossParagraphsAndClicksLinks()
    async throws
  {
    var opened: [URL] = []
    let markdown = """
      First paragraph with [a link](https://example.com).

      Second paragraph below it.
      """
    let root = MarkdownView(text: markdown)
      .environment(
        \.openURL,
        OpenURLAction { url in
          opened.append(url)
          return .handled
        }
      )
      .padding(16)
      .frame(width: 420, alignment: .leading)

    let controller = NSHostingController(rootView: root)
    let window = HostedWindow(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 240),
      styleMask: [.titled, .resizable])
    window.contentViewController = controller
    defer { window.contentViewController = nil }
    window.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(100))

    let textViews = descendants(of: controller.view, as: MarkdownNSTextView.self)
    #expect(textViews.count == 1)
    let textView = try #require(textViews.first)
    #expect(textView.isSelectable)
    #expect(!textView.isEditable)
    #expect(textView.string.contains("First paragraph"))
    #expect(textView.string.contains("Second paragraph"))

    let linkIndex = (textView.string as NSString).range(of: "a link").location
    let link = try #require(
      textView.textStorage?.attribute(.link, at: linkIndex, effectiveRange: nil))
    let handled = textView.delegate?.textView?(textView, clickedOnLink: link, at: linkIndex)
    #expect(handled == true)
    #expect(opened == [URL(string: "https://example.com")!])
  }

  @Test func shortReplyStaysCompactForCopyButtonWhileRuleSpansWidth() async throws {
    let shortView = MarkdownNSTextView(usingTextLayoutManager: false)
    let coordinator = MarkdownText.Coordinator()
    LinkText.configureTextView(shortView, delegate: coordinator)
    shortView.textStorage?.setAttributedString(
      MarkdownText.attributedString(for: MarkdownBlock.parse("Done.")))
    let compact = LinkText.measureSize(
      proposal: ProposedViewSize(width: 400, height: nil), in: shortView, fillProposedWidth: false)
    #expect(compact != nil)
    #expect(compact!.width < 120)

    let ruleView = MarkdownNSTextView(usingTextLayoutManager: false)
    LinkText.configureTextView(ruleView, delegate: coordinator)
    ruleView.textStorage?.setAttributedString(
      MarkdownText.attributedString(for: MarkdownBlock.parse("---")))
    let ruleSize = LinkText.measureSize(
      proposal: ProposedViewSize(width: 400, height: nil), in: ruleView, fillProposedWidth: true)
    #expect(ruleSize?.width == 400)

    let shortRoot = HStack(alignment: .bottom, spacing: 6) {
      MarkdownView(text: "Done.")
      Text("B").frame(width: 22, height: 22)
    }
    .frame(width: 400, alignment: .leading)
    let shortController = NSHostingController(rootView: shortRoot)
    let shortWindow = HostedWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 120),
      styleMask: [.titled])
    shortWindow.contentViewController = shortController
    defer { shortWindow.contentViewController = nil }
    shortWindow.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(100))

    let hosted = try #require(
      descendants(of: shortController.view, as: MarkdownNSTextView.self).first)
    #expect(hosted.bounds.width < 120)
  }

  /// Not a test: what each step of drawing a streaming reply costs per update, on the
  /// reply `SessionStreamingBench` streams, taken 3 tokens at a time (60 a second, drawn
  /// every 50 ms). Run in Release, `TEST_RUNNER_DRAKAR_BENCH=1`.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["DRAKAR_BENCH"] != nil))
  func streamingUpdateCost() {
    var text = ""
    var texts: [String] = []
    for i in 0..<1_000 {
      text += i % 40 == 0 ? "\n\n**Point** " : i % 40 == 20 ? "\n- `item` " : "word "
      if i % 3 == 2 { texts.append(text) }
    }
    let view = MarkdownNSTextView(usingTextLayoutManager: false)
    var parse = Duration.zero
    var group = Duration.zero
    var attributed = Duration.zero
    var reusing = Duration.zero
    var rendered: [MarkdownText.RenderedBlock] = []
    var storage = Duration.zero
    let clock = ContinuousClock()
    for text in texts {
      var blocks: [MarkdownBlock] = []
      parse += clock.measure { blocks = MarkdownBlock.parse(text) }
      var sections: [MarkdownSection] = []
      group += clock.measure { sections = MarkdownSection.group(blocks) }
      guard case .prose(let prose) = sections.last else { continue }
      var string = NSAttributedString()
      attributed += clock.measure { string = MarkdownText.attributedString(for: prose) }
      var unchanged = 0
      reusing += clock.measure {
        (string, unchanged) = MarkdownText.attributedString(
          for: prose, stripFileLinks: false, folder: nil, reusing: &rendered)
      }
      storage += clock.measure {
        if let store = view.textStorage {
          MarkdownText.updateStorage(store, in: view, with: string, unchanged: unchanged)
        }
      }
    }
    func perUpdate(_ d: Duration) -> String {
      String(
        format: "%.0f µs",
        Double(d.components.attoseconds) / 1e12 / Double(texts.count)
          + Double(d.components.seconds) * 1e6 / Double(texts.count))
    }
    print(
      "BENCH markdown: \(texts.count) updates to \(text.utf8.count) bytes; per update parse \(perUpdate(parse)), group \(perUpdate(group)), attributed \(perUpdate(attributed)), reusing blocks \(perUpdate(reusing)), storage \(perUpdate(storage))"
    )
  }

  private func descendants<T: NSView>(of root: NSView, as type: T.Type) -> [T] {
    var found: [T] = []
    if let match = root as? T { found.append(match) }
    for child in root.subviews {
      found.append(contentsOf: descendants(of: child, as: type))
    }
    return found
  }
}

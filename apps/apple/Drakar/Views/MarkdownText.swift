import AppKit
import DrakarKit
import SwiftUI

/// A contiguous run of prose Markdown blocks (headings, paragraphs, lists, quotes, rules)
/// rendered in one `NSTextView`, so drag selection crosses block boundaries while keeping
/// inline styling and clickable links.
struct MarkdownText: NSViewRepresentable {
  let blocks: [MarkdownBlock]
  /// The field of the transcript's find this text is (`TranscriptSearch.Field`), to draw its
  /// matches; nil outside the transcript.
  var findKey: String? = nil
  @Environment(\.runnerName) private var runner
  @Environment(\.sessionFolder) private var folder
  @Environment(\.transcriptFindMarks) private var findMarks
  @Environment(\.findEntryID) private var findEntryID

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> MarkdownNSTextView {
    let view = MarkdownNSTextView(usingTextLayoutManager: false)
    LinkText.configureTextView(view, delegate: context.coordinator)
    return view
  }

  func updateNSView(_ view: MarkdownNSTextView, context: Context) {
    context.coordinator.openURL = context.environment.openURL
    context.coordinator.canQuote = context.environment.canQuoteReply
    let stripLinks = runner != nil
    let key = RenderKey(
      blocks: blocks, stripFileLinks: stripLinks, folder: stripLinks ? folder : nil)
    if context.coordinator.lastKey != key {
      if context.coordinator.lastKey?.stripFileLinks != key.stripFileLinks
        || context.coordinator.lastKey?.folder != key.folder
      {
        context.coordinator.rendered = []
      }
      context.coordinator.lastKey = key
      let (string, unchanged) = Self.attributedString(
        for: blocks, stripFileLinks: stripLinks, folder: folder,
        reusing: &context.coordinator.rendered)
      if let storage = view.textStorage {
        Self.updateStorage(storage, in: view, with: string, unchanged: unchanged)
      }
      context.coordinator.textChanged()
      // A rewrite of the storage drops the temporary attributes past where it starts.
      context.coordinator.findWasWiped()
    }
    context.coordinator.drawFind(
      findKey.flatMap { key in findMarks?.ranges(in: view.string, entryID: findEntryID, key: key) },
      in: view)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: MarkdownNSTextView, context: Context)
    -> CGSize?
  {
    let containsRule = blocks.contains { if case .rule = $0 { true } else { false } }
    return context.coordinator.size(
      proposal: proposal, in: nsView, fillProposedWidth: containsRule)
  }

  /// Replaces only the differing suffix of `storage` so streaming updates do not invalidate
  /// earlier paragraphs or clear an active text selection. `unchanged` is how many UTF-16
  /// units at the start are known to be the same, text and attributes, so not compared again.
  static func updateStorage(
    _ storage: NSTextStorage, in textView: NSTextView, with target: NSAttributedString,
    unchanged: Int = 0
  ) {
    let current = storage.string as NSString
    let next = target.string as NSString
    let minLength = min(current.length, next.length)
    var commonChars = min(unchanged, minLength)
    while commonChars < minLength,
      current.character(at: commonChars) == next.character(at: commonChars)
    {
      commonChars += 1
    }

    var prefix = min(unchanged, minLength)
    while prefix < commonChars {
      var curRange = NSRange()
      var nxtRange = NSRange()
      let curAttrs = storage.attributes(at: prefix, effectiveRange: &curRange)
      let nxtAttrs = target.attributes(at: prefix, effectiveRange: &nxtRange)
      let stepEnd = min(commonChars, min(NSMaxRange(curRange), NSMaxRange(nxtRange)))
      guard stepEnd > prefix, NSDictionary(dictionary: curAttrs).isEqual(to: nxtAttrs) else {
        break
      }
      prefix = stepEnd
    }
    guard prefix < current.length || prefix < next.length else { return }

    let savedRanges = textView.selectedRanges
    let restoredRanges =
      savedRanges.contains { $0.rangeValue.length > 0 }
      ? remapSelection(savedRanges, from: current, to: next, after: commonChars)
      : nil

    let replaceRange = NSRange(location: prefix, length: current.length - prefix)
    let tail = target.attributedSubstring(
      from: NSRange(location: prefix, length: next.length - prefix))
    storage.beginEditing()
    storage.replaceCharacters(in: replaceRange, with: tail)
    storage.endEditing()

    if let restoredRanges, textView.selectedRanges != restoredRanges {
      textView.selectedRanges = restoredRanges
    }
  }

  private static func remapSelection(
    _ ranges: [NSValue], from current: NSString, to next: NSString, after prefix: Int
  ) -> [NSValue] {
    guard ranges.contains(where: { NSMaxRange($0.rangeValue) > prefix }) else { return ranges }

    // Markdown can remove delimiters inside the changed tail while leaving selected words
    // intact. Diff the displayed UTF-16 text, independently of its attributes.
    let oldTail = (prefix..<current.length).map { current.character(at: $0) }
    let newTail = (prefix..<next.length).map { next.character(at: $0) }
    let changes = newTail.difference(from: oldTail)

    func mapOffset(_ offset: Int, includingInsertionAtBoundary: Bool) -> Int {
      guard offset >= prefix else { return offset }
      let original = offset - prefix
      var mapped = original
      for removal in changes.removals {
        if case .remove(let index, _, _) = removal, index < original { mapped -= 1 }
      }
      for insertion in changes.insertions {
        if case .insert(let index, _, _) = insertion,
          index < mapped || (index == mapped && includingInsertionAtBoundary)
        {
          mapped += 1
        }
      }
      return min(prefix + mapped, next.length)
    }

    return ranges.map { value in
      let range = value.rangeValue
      // Keep inserted text immediately outside either edge out of the selection.
      let start = mapOffset(range.location, includingInsertionAtBoundary: true)
      let end = mapOffset(NSMaxRange(range), includingInsertionAtBoundary: false)
      return NSValue(range: NSRange(location: start, length: max(0, end - start)))
    }
  }

  static func attributedString(
    for blocks: [MarkdownBlock], stripFileLinks: Bool = false, folder: URL? = nil
  ) -> NSAttributedString {
    var rendered: [RenderedBlock] = []
    return attributedString(
      for: blocks, stripFileLinks: stripFileLinks, folder: folder, reusing: &rendered
    ).string
  }

  /// One block as last rendered, where it stood: its spacing depends on being first or last.
  struct RenderedBlock {
    let block: MarkdownBlock
    let isFirst: Bool
    let isLast: Bool
    let string: NSAttributedString
  }

  /// The blocks' text, taking each block unchanged since `rendered` from there, and how many
  /// UTF-16 units at its start are the leading blocks taken so. A streaming reply grows at its
  /// end, so an update styles its last block or two, not all of them: `AttributedString(
  /// markdown:)` on every block was most of an update's cost (784 µs against 46 at 5 KB).
  static func attributedString(
    for blocks: [MarkdownBlock], stripFileLinks: Bool, folder: URL?,
    reusing rendered: inout [RenderedBlock]
  ) -> (string: NSAttributedString, unchanged: Int) {
    let result = NSMutableAttributedString()
    var unchanged = 0
    var leading = true
    let lastIndex = blocks.count - 1
    var next: [RenderedBlock] = []
    next.reserveCapacity(blocks.count)
    for (index, block) in blocks.enumerated() {
      let isFirst = index == 0
      let isLast = index == lastIndex
      if !isFirst {
        result.append(NSAttributedString(string: "\n"))
      }
      let string: NSAttributedString
      if index < rendered.count, rendered[index].isFirst == isFirst,
        rendered[index].isLast == isLast, rendered[index].block == block
      {
        string = rendered[index].string
      } else {
        string = render(
          block, isFirst: isFirst, isLast: isLast, stripFileLinks: stripFileLinks,
          folder: folder)
        leading = false
      }
      result.append(string)
      if leading { unchanged = result.length }
      next.append(RenderedBlock(block: block, isFirst: isFirst, isLast: isLast, string: string))
    }
    rendered = next
    return (result, unchanged)
  }

  private static func render(
    _ block: MarkdownBlock, isFirst: Bool, isLast: Bool, stripFileLinks: Bool, folder: URL?
  ) -> NSAttributedString {
    let result = NSMutableAttributedString()
    switch block {
    case .heading(let level, let text):
      let paragraph = paragraphStyle()
      paragraph.paragraphSpacingBefore = isFirst ? 0 : 4
      paragraph.paragraphSpacing = isLast ? 0 : 8
      let font = headingFont(level: level)
      let inline = parseInline(text, stripFileLinks: stripFileLinks, folder: folder)
      result.append(
        LinkText.styled(
          inline, color: .labelColor, baseFont: font, paragraphStyle: paragraph))

    case .paragraph(let text):
      let paragraph = paragraphStyle()
      paragraph.paragraphSpacing = isLast ? 0 : 8
      let inline = parseInline(text, stripFileLinks: stripFileLinks, folder: folder)
      result.append(
        LinkText.styled(inline, color: .labelColor, paragraphStyle: paragraph))

    case .listItem(let marker, let indent, let text):
      let markerText = marker ?? "•"
      let baseFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
      let markerFont: NSFont =
        marker != nil
        ? .monospacedDigitSystemFont(ofSize: baseFont.pointSize, weight: .regular)
        : baseFont
      let markerPrefix = NSMutableAttributedString(
        string: markerText,
        attributes: [.font: markerFont, .foregroundColor: NSColor.secondaryLabelColor])
      // A regular ASCII space keeps clipboard copy clean; kerning widens it to 6pt.
      let spaceWidth = (" " as NSString).size(withAttributes: [.font: baseFont]).width
      let gapKern = max(0, 6 - spaceWidth)
      let spacer = NSAttributedString(
        string: " ",
        attributes: [
          .font: baseFont, .foregroundColor: NSColor.secondaryLabelColor, .kern: gapKern,
        ]
      )
      markerPrefix.append(spacer)

      let prefixWidth = ceil(markerPrefix.size().width)
      let baseIndent = CGFloat(indent) * 18
      let paragraph = paragraphStyle()
      paragraph.firstLineHeadIndent = baseIndent
      paragraph.headIndent = baseIndent + prefixWidth
      paragraph.paragraphSpacing = isLast ? 0 : 8
      markerPrefix.addAttribute(
        .paragraphStyle, value: paragraph,
        range: NSRange(location: 0, length: markerPrefix.length))

      let inline = parseInline(text, stripFileLinks: stripFileLinks, folder: folder)
      result.append(markerPrefix)
      result.append(
        LinkText.styled(inline, color: .labelColor, paragraphStyle: paragraph))

    case .quote(let text):
      let paragraph = paragraphStyle()
      paragraph.firstLineHeadIndent = 10
      paragraph.headIndent = 10
      paragraph.paragraphSpacing = isLast ? 0 : 8
      let inline = parseInline(text, stripFileLinks: stripFileLinks, folder: folder)
      let styled = NSMutableAttributedString(
        attributedString: LinkText.styled(
          inline, color: .secondaryLabelColor, paragraphStyle: paragraph))
      styled.addAttribute(
        .drakarQuote, value: true, range: NSRange(location: 0, length: styled.length))
      result.append(styled)

    case .rule:
      let paragraph = paragraphStyle()
      paragraph.minimumLineHeight = 1
      paragraph.maximumLineHeight = 1
      paragraph.paragraphSpacing = isLast ? 0 : 8
      let rule = NSAttributedString(
        string: " ",
        attributes: [
          .font: NSFont.systemFont(ofSize: 1),
          .foregroundColor: NSColor.clear,
          .paragraphStyle: paragraph,
          .drakarRule: true,
        ])
      result.append(rule)

    case .code, .table, .directive, .image:
      break
    }
    return result
  }

  /// A text view puts natural text on the left, whatever its script; Core Text, which draws the
  /// same string in the Metal transcript, puts Arabic and Hebrew on the right.
  private static func paragraphStyle() -> NSMutableParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.alignment = .left
    return style
  }

  private static func headingFont(level: Int) -> NSFont {
    let style: NSFont.TextStyle =
      level == 1 ? .title2 : level == 2 ? .title3 : .headline
    let preferred = NSFont.preferredFont(forTextStyle: style)
    // The headline style is the bold body font with a leading that only Core Text adds.
    if style == .headline { return .boldSystemFont(ofSize: preferred.pointSize) }
    return NSFontManager.shared.convert(preferred, toHaveTrait: .boldFontMask)
  }

  private static func parseInline(
    _ text: String, stripFileLinks: Bool, folder: URL?
  ) -> AttributedString {
    let attributed =
      (try? AttributedString(
        markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
    return stripFileLinks ? LinkText.withoutFileLinks(attributed, relativeTo: folder) : attributed
  }

  fileprivate struct RenderKey: Equatable {
    let blocks: [MarkdownBlock]
    let stripFileLinks: Bool
    let folder: URL?
  }

  final class Coordinator: LinkText.Coordinator {
    var canQuote = false

    /// Quote in Reply on a selection, where a composer is there to take it.
    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int)
      -> NSMenu?
    {
      canQuote ? ReplyQuoteRouter.shared.addItem(to: menu, for: view) : menu
    }

    fileprivate var lastKey: RenderKey?
    /// The blocks as last rendered, so an update styles only those that changed.
    var rendered: [RenderedBlock] = []
    /// The find matches drawn now, to leave the layout alone when they did not change.
    private var drawnFind: [NSRange] = []
    private var drawnCurrent: NSRange?

    /// The transcript's find matches in this text, as temporary attributes: nothing changes
    /// in the text, its selection or its size.
    func findWasWiped() {
      drawnFind = []
      drawnCurrent = nil
    }

    func drawFind(_ found: (all: [NSRange], current: NSRange?)?, in view: NSTextView) {
      let all = found?.all ?? []
      let current = found?.current
      guard all != drawnFind || current != drawnCurrent,
        let layoutManager = view.layoutManager
      else { return }
      let length = view.textStorage?.length ?? 0
      layoutManager.removeTemporaryAttribute(
        .backgroundColor, forCharacterRange: NSRange(location: 0, length: length))
      for range in all where NSMaxRange(range) <= length {
        layoutManager.addTemporaryAttribute(
          .backgroundColor, value: range == current ? FindColors.current : FindColors.match,
          forCharacterRange: range)
      }
      drawnFind = all
      drawnCurrent = current
    }
  }
}

extension NSAttributedString.Key {
  fileprivate static let drakarQuote = NSAttributedString.Key("DrakarMarkdownQuote")
  fileprivate static let drakarRule = NSAttributedString.Key("DrakarMarkdownRule")
}

/// Draws block decorations (blockquote vertical bars and horizontal rules) alongside the
/// text inside a unified prose `NSTextView`.
final class MarkdownNSTextView: NSTextView {
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard let storage = textStorage, let layout = layoutManager, let container = textContainer
    else {
      return
    }
    let fullRange = NSRange(location: 0, length: storage.length)
    guard fullRange.length > 0 else { return }
    let origin = textContainerOrigin

    storage.enumerateAttribute(.drakarQuote, in: fullRange) { value, range, _ in
      guard value != nil else { return }
      let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
      guard glyphs.length > 0 else { return }
      var minY = CGFloat.greatestFiniteMagnitude
      var maxY = CGFloat.leastNormalMagnitude
      layout.enumerateLineFragments(forGlyphRange: glyphs) { _, usedRect, _, _, _ in
        minY = min(minY, usedRect.minY)
        maxY = max(maxY, usedRect.maxY)
      }
      guard minY < maxY else { return }
      let bar = NSRect(x: origin.x, y: origin.y + minY, width: 3, height: maxY - minY)
      guard dirtyRect.intersects(bar) else { return }
      NSColor.tertiaryLabelColor.setFill()
      bar.fill()
    }

    storage.enumerateAttribute(.drakarRule, in: fullRange) { value, range, _ in
      guard value != nil else { return }
      let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
      guard glyphs.length > 0 else { return }
      let used = layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
      let line = NSRect(
        x: origin.x, y: origin.y + floor(used.midY), width: container.containerSize.width, height: 1
      )
      guard dirtyRect.intersects(line) else { return }
      NSColor.separatorColor.setFill()
      line.fill()
    }
  }
}

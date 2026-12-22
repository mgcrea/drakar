import AppKit
import SwiftUI

/// Text selected in a reply, quoted into the composer as a Markdown block quote: right-click
/// the selection, Quote in Reply. The draft is kept: the quote goes in after the line the
/// caret is on (the end of the draft when the composer has not had the keys), set apart by a
/// blank line, and the caret lands under it, ready for the answer.
enum ReplyQuote {
  /// `selected` as a block quote, each line behind `> ` (a blank line behind `>` alone);
  /// nil when nothing but whitespace was selected. Blank lines around it are dropped, and
  /// trailing spaces on each line.
  static func block(_ selected: String) -> String? {
    var lines = selected.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .replacingOccurrences(of: "\u{2028}", with: "\n")
      .replacingOccurrences(of: "\u{2029}", with: "\n")
      .split(separator: "\n", omittingEmptySubsequences: false)
      .map { line in
        String(line.reversed().drop { $0 == " " || $0 == "\t" }.reversed())
      }
    while let first = lines.first, first.isEmpty { lines.removeFirst() }
    while let last = lines.last, last.isEmpty { lines.removeLast() }
    guard !lines.isEmpty else { return nil }
    return lines.map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
  }

  /// `draft` with `block` put in after the line holding `caret` (UTF-16; nil for the end),
  /// and the caret's new place, under the quote past a blank line. Nothing of the draft is
  /// dropped: what followed the caret's line follows the quote, after a blank line.
  static func insert(_ block: String, into draft: String, caret: Int?) -> (text: String, caret: Int)
  {
    let utf16 = draft.utf16
    let offset = min(max(caret ?? utf16.count, 0), utf16.count)
    var split = utf16.index(utf16.startIndex, offsetBy: offset)
    // Past the rest of the caret's line: a quote does not cut a line in two.
    while split < utf16.endIndex, utf16[split] != 0x0A { split = utf16.index(after: split) }
    // On a UTF-16 boundary that is not a Character boundary, round to the next one.
    let index = split.samePosition(in: draft) ?? draft.endIndex
    let before = String(draft[..<index])
    let after = String(draft[index...].drop { $0 == "\n" })

    let lead: String
    if before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      lead = ""
    } else if before.hasSuffix("\n\n") {
      lead = before
    } else if before.hasSuffix("\n") {
      lead = before + "\n"
    } else {
      lead = before + "\n\n"
    }
    let head = lead + block + "\n\n"
    let text = after.isEmpty ? head : head + after
    return (text, head.utf16.count)
  }

  /// The selected text of `view`, its ranges joined by line breaks; nil when none.
  static func selection(in view: NSTextView) -> String? {
    let string = view.string as NSString
    let parts = view.selectedRanges.map(\.rangeValue)
      .filter { $0.length > 0 && NSMaxRange($0) <= string.length }
      .map { string.substring(with: $0) }
    guard !parts.isEmpty else { return nil }
    return parts.joined(separator: "\n")
  }

  /// The title of the menu item.
  static let menuTitle = "Quote in Reply"
}

/// The composers on screen, each by a view of its own in its session's view, so that a
/// quote taken from a transcript goes to the composer of that session: the one nearest the
/// text in the view hierarchy, among those not hidden (`SessionDeck` hides the sessions it
/// keeps built beside the shown one).
@MainActor final class ReplyQuoteRouter {
  static let shared = ReplyQuoteRouter()

  private struct Entry {
    weak var anchor: NSView?
    let take: (String) -> Void
  }

  private var entries: [ObjectIdentifier: Entry] = [:]

  func register(_ anchor: NSView, take: @escaping (String) -> Void) {
    entries[ObjectIdentifier(anchor)] = Entry(anchor: anchor, take: take)
  }

  func unregister(_ anchor: NSView) {
    entries.removeValue(forKey: ObjectIdentifier(anchor))
  }

  /// The handler of the composer `source` quotes into: walking up from `source`, the first
  /// ancestor holding a shown composer; nil where none is in its window.
  func target(for source: NSView) -> ((String) -> Void)? {
    entries = entries.filter { $0.value.anchor != nil }
    guard let window = source.window else { return nil }
    let shown = entries.values.compactMap { entry -> (NSView, (String) -> Void)? in
      guard let anchor = entry.anchor, anchor.window === window,
        !anchor.isHiddenOrHasHiddenAncestor
      else { return nil }
      return (anchor, entry.take)
    }
    var ancestor: NSView? = source.superview
    while let view = ancestor {
      if let found = shown.first(where: { $0.0.isDescendant(of: view) }) { return found.1 }
      ancestor = view.superview
    }
    return nil
  }

  /// Quotes `view`'s selection into its composer. False when there is nothing to quote or
  /// no composer to take it.
  @discardableResult
  func quote(from view: NSTextView) -> Bool {
    guard let selected = ReplyQuote.selection(in: view), let block = ReplyQuote.block(selected),
      let take = target(for: view)
    else { return false }
    take(block)
    return true
  }

  /// Adds Quote in Reply at the top of `menu`, for a text view with a selection and a
  /// composer to send it to.
  func addItem(to menu: NSMenu, for view: NSTextView) -> NSMenu {
    guard let selected = ReplyQuote.selection(in: view) else { return menu }
    addItem(to: menu, quoting: selected, from: view)
    return menu
  }

  /// The same for text `source` draws itself.
  func addItem(to menu: NSMenu, quoting selected: String, from source: NSView) {
    guard let block = ReplyQuote.block(selected), let take = target(for: source) else { return }
    let item = NSMenuItem(
      title: ReplyQuote.menuTitle, action: #selector(QuoteMenuTarget.quote(_:)),
      keyEquivalent: "")
    let target = QuoteMenuTarget(block: block, take: take)
    item.target = target
    item.representedObject = target  // NSMenuItem holds its target weakly.
    item.image = NSImage(systemSymbolName: "text.quote", accessibilityDescription: nil)
    menu.insertItem(item, at: 0)
    menu.insertItem(.separator(), at: 1)
  }
}

@MainActor private final class QuoteMenuTarget: NSObject {
  let block: String
  /// Found when the menu opened: a streaming reply can push the row off the canvas while
  /// the menu is up, and a row out of its window leads to no composer.
  let take: (String) -> Void

  init(block: String, take: @escaping (String) -> Void) {
    self.block = block
    self.take = take
  }

  @objc func quote(_ sender: Any?) { take(block) }
}

/// A view in the composer that tells `ReplyQuoteRouter` where it is, and hands it `take`.
struct ReplyQuoteAnchor: NSViewRepresentable {
  let take: (String) -> Void

  func makeNSView(context: Context) -> AnchorView {
    let view = AnchorView()
    view.take = take
    return view
  }

  func updateNSView(_ view: AnchorView, context: Context) {
    view.take = take
    view.registerIfInWindow()
  }

  static func dismantleNSView(_ view: AnchorView, coordinator: ()) {
    ReplyQuoteRouter.shared.unregister(view)
  }

  final class AnchorView: NSView {
    var take: ((String) -> Void)?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      registerIfInWindow()
    }

    func registerIfInWindow() {
      if window != nil {
        ReplyQuoteRouter.shared.register(self) { [weak self] text in self?.take?(text) }
      } else {
        ReplyQuoteRouter.shared.unregister(self)
      }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
}

extension EnvironmentValues {
  @Entry var canQuoteReply = false
}

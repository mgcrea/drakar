import AppKit
import DrakarKit
import Observation

/// ⌘F in the editor: the active tab's text searched as the query is typed, every match
/// highlighted, the current one strongly, and replaced one by one or all at once. One per
/// window: switching tabs keeps the box open and searches the new file, as VS Code does.
@Observable final class EditorFind: FindController {
  let state: FindState

  init(options: FindOptions = .shared) {
    state = FindState(canReplace: true, options: options)
  }
  /// The matches' places down the file, 0 at the top, for the strip at the editor's edge.
  private(set) var marks: [Double] = []
  private(set) var currentMark: Double?

  @ObservationIgnored private(set) var matches: [NSRange] = []
  @ObservationIgnored private var lineFractions: [Double] = []
  @ObservationIgnored private weak var textView: NSTextView?
  @ObservationIgnored private weak var document: EditorDocument?
  @ObservationIgnored private var search: Task<Void, Never>?
  /// The ranges drawn as matches, to take back exactly those.
  @ObservationIgnored private var drawn: [NSRange] = []

  /// The box hides this much of the top of the editor: a match is never left under it.
  static let obstruction: CGFloat = 40

  // MARK: The text view

  /// The active tab's text view, made for `document`: it searches there from now on.
  func attach(_ textView: NSTextView, document: EditorDocument) {
    self.textView = textView
    self.document = document
    drawn = []
    matches = []
    if state.isPresented { run(selectFirst: false, delay: .zero) }
  }

  func detach(_ textView: NSTextView) {
    guard self.textView === textView else { return }
    search?.cancel()
    self.textView = nil
    document = nil
    matches = []
    drawn = []
    state.setResult(count: 0, current: nil)
    setMarks([], current: nil)
  }

  /// The text changed, typed or reloaded from disk: the matches are found again.
  func textChanged() {
    guard state.isPresented, !state.query.isEmpty else { return }
    run(selectFirst: false, delay: .milliseconds(150))
  }

  var hasTextView: Bool { textView != nil }

  // MARK: Showing

  /// ⌘F, ⌥⌘F: the box, its query the selection when that is one line, else what it had,
  /// else the find pasteboard's.
  func show(replace: Bool) {
    if let selected = selectedLine() {
      state.query = selected
    } else if state.query.isEmpty, let shared = state.options.findPasteboardString,
      !shared.contains("\n")
    {
      state.query = shared
    }
    let wasPresented = state.isPresented
    state.show(replace: replace && textView?.isEditable != false)
    if !wasPresented || matches.isEmpty { run(selectFirst: true, delay: .zero) }
  }

  /// ⌘E: the selection becomes the query, here and on the find pasteboard.
  func useSelection() {
    guard let textView else { return }
    let range = textView.selectedRange()
    guard range.length > 0 else { return }
    let selected = (textView.string as NSString).substring(with: range)
    state.query = selected
    state.options.setFindPasteboard(selected)
    if state.isPresented { run(selectFirst: true, delay: .zero) }
  }

  /// Esc. From the box the current match is left selected, as VS Code leaves it; from the
  /// text, where the person may have put the caret since, the selection stays theirs.
  func close() {
    guard state.isPresented else { return }
    let fromBox = state.focusedField != nil
    state.isPresented = false
    search?.cancel()
    if let textView {
      if fromBox, let range = currentRange(in: textView) {
        textView.setSelectedRange(range)
      }
      undraw(in: textView)
      textView.window?.makeFirstResponder(textView)
    }
    setMarks([], current: nil)
  }

  // MARK: Searching

  func queryChanged() {
    guard state.isPresented else { return }
    state.options.setFindPasteboard(state.query)
    run(selectFirst: true, delay: .milliseconds(60))
  }

  /// Searches the text off the main thread. `selectFirst` puts the current match at the
  /// first one from the selection on, as typing a query does; otherwise the current match
  /// keeps its place as near as it can.
  private func run(selectFirst: Bool, delay: Duration) {
    search?.cancel()
    guard let textView else { return }
    let find = state.find
    guard !find.isEmpty else {
      matches = []
      undraw(in: textView)
      state.setResult(count: 0, current: nil)
      setMarks([], current: nil)
      return
    }
    let text = textView.string
    let previous = state.current.flatMap { $0 < matches.count ? matches[$0] : nil }
    let cursor = textView.selectedRange().location
    search = Task { [weak self] in
      if delay > .zero { try? await Task.sleep(for: delay) }
      guard !Task.isCancelled else { return }
      // A file of ordinary size is searched here, in a few milliseconds; only a large one
      // goes to the thread pool, where a busy moment could hold it back.
      let result =
        (text as NSString).length < Self.searchedInPlace
        ? Self.search(find, in: text)
        : await Task.detached { Self.search(find, in: text) }.value
      guard !Task.isCancelled, let self, let textView = self.textView, textView.string == text
      else { return }
      switch result.0 {
      case .failure(.badPattern(let message)):
        self.apply([], fractions: [], current: nil, failure: message)
      case .success(let ranges):
        let current: Int?
        if selectFirst {
          current = TextFind.index(in: ranges, atOrAfter: cursor)
        } else if let previous {
          current = TextFind.index(in: ranges, atOrAfter: previous.location)
        } else {
          current = TextFind.index(in: ranges, atOrAfter: cursor)
        }
        self.apply(ranges, fractions: result.1, current: current, failure: nil)
        if selectFirst, let current { self.reveal(ranges[current]) }
      }
    }
  }

  private func apply(_ ranges: [NSRange], fractions: [Double], current: Int?, failure: String?) {
    matches = ranges
    lineFractions = fractions
    state.setResult(count: ranges.count, current: current, failure: failure)
    if let textView { draw(in: textView) }
    setMarks(fractions, current: current.flatMap { $0 < fractions.count ? fractions[$0] : nil })
  }

  /// Files shorter than this, in UTF-16 units, are searched on the main thread.
  nonisolated static let searchedInPlace = 200_000

  /// The matches in `text`, and each one's place down it, 0 at the top.
  nonisolated static func search(_ find: TextFind, in text: String) -> (
    Result<[NSRange], TextFind.Failure>, [Double]
  ) {
    let found = find.matches(in: text)
    guard case .success(let ranges) = found, !ranges.isEmpty else { return (found, []) }
    let lines = LineIndex(text)
    let count = Double(max(lines.count, 1))
    return (found, ranges.map { Double(lines.line(containing: $0.location)) / count })
  }

  // MARK: Stepping

  func next() { step(forward: true) }
  func previous() { step(forward: false) }

  /// ⌘G, ⇧⌘G, Return and ⇧Return. From the text view the match is selected as well, as
  /// the system's Find Next does; from the box it is only marked, the box keeping the keys.
  private func step(forward: Bool) {
    guard let textView else { return }
    if !state.isPresented {
      state.isPresented = true
      run(selectFirst: true, delay: .zero)
      return
    }
    guard let index = TextFind.step(state.current, count: matches.count, forward: forward)
    else { return }
    state.setResult(count: matches.count, current: index)
    draw(in: textView)
    setMarks(lineFractions, current: index < lineFractions.count ? lineFractions[index] : nil)
    guard let range = currentRange(in: textView) else {
      // The text changed since the search: find again, from here.
      run(selectFirst: false, delay: .zero)
      return
    }
    if textView.window?.firstResponder === textView {
      textView.setSelectedRange(range)
    }
    reveal(range)
  }

  /// The current match, while it still lies inside the text: the matches are found again a
  /// moment after the text changes, and until then they may run past its end.
  private func currentRange(in textView: NSTextView) -> NSRange? {
    guard let index = state.current, index < matches.count else { return nil }
    let range = matches[index]
    return NSMaxRange(range) <= (textView.textStorage?.length ?? 0) ? range : nil
  }

  // MARK: Replacing

  /// Replaces the current match and moves to the next.
  func replace() {
    guard let textView, textView.isEditable, let range = currentRange(in: textView) else { return }
    let text = textView.string
    guard
      let replacement = state.find.replacement(
        at: range, in: text, template: state.replacement)
    else {
      run(selectFirst: false, delay: .zero)
      return
    }
    guard textView.shouldChangeText(in: range, replacementString: replacement) else { return }
    textView.textStorage?.replaceCharacters(
      in: range,
      with: NSAttributedString(string: replacement, attributes: EditorDocument.attributes))
    textView.didChangeText()
    textView.undoManager?.setActionName(String(localized: "Replace"))
    // The next match is the first after what was put in.
    let after = range.location + (replacement as NSString).length
    search?.cancel()
    let find = state.find
    let updated = textView.string
    if case .success(let ranges) = find.matches(in: updated) {
      let lines = LineIndex(updated)
      let count = Double(max(lines.count, 1))
      let fractions = ranges.map { Double(lines.line(containing: $0.location)) / count }
      let current = TextFind.index(in: ranges, atOrAfter: after)
      apply(ranges, fractions: fractions, current: current, failure: nil)
      if let current { reveal(ranges[current]) }
    }
  }

  /// Replaces every match, as one step of Undo.
  func replaceAll() {
    guard let textView, textView.isEditable, let storage = textView.textStorage else { return }
    guard
      case .success(let edits) = state.find.replacements(
        in: textView.string, template: state.replacement), !edits.isEmpty
    else { return }
    // Ascending, as the text view records them for Undo; applied last first, so that each
    // edit leaves the ranges before it where they were.
    let ascending = edits.reversed()
    guard
      textView.shouldChangeText(
        inRanges: ascending.map { NSValue(range: $0.range) },
        replacementStrings: ascending.map(\.text))
    else { return }
    storage.beginEditing()
    for edit in edits {
      storage.replaceCharacters(
        in: edit.range,
        with: NSAttributedString(string: edit.text, attributes: EditorDocument.attributes))
    }
    storage.endEditing()
    textView.didChangeText()
    textView.undoManager?.setActionName(String(localized: "Replace All"))
    // Nothing of the old matches holds now; until the search lands, there are none.
    matches = []
    state.setResult(count: 0, current: nil)
    undraw(in: textView)
    run(selectFirst: false, delay: .zero)
  }

  // MARK: Drawing

  /// As temporary attributes, as the syntax colours are: no undo step, no unsaved dot.
  private func draw(in textView: NSTextView) {
    guard let layoutManager = textView.layoutManager else { return }
    undraw(in: textView)
    let length = textView.textStorage?.length ?? 0
    for (index, range) in matches.enumerated() where NSMaxRange(range) <= length {
      layoutManager.addTemporaryAttribute(
        .backgroundColor, value: index == state.current ? FindColors.current : FindColors.match,
        forCharacterRange: range)
    }
    drawn = matches
  }

  private func undraw(in textView: NSTextView) {
    guard let layoutManager = textView.layoutManager, !drawn.isEmpty else { return }
    let length = textView.textStorage?.length ?? 0
    let all = NSRange(location: 0, length: length)
    layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
    drawn = []
  }

  private func setMarks(_ fractions: [Double], current: Double?) {
    // At most one tick per pixel or so: a file with thousands of matches draws a few hundred.
    var seen = Set<Int>()
    let thinned = fractions.filter { seen.insert(Int($0 * 600)).inserted }
    if marks != thinned { marks = thinned }
    if currentMark != current { currentMark = current }
  }

  /// Scrolls `range` into view when it is not, centred, and clear of the box.
  private func reveal(_ range: NSRange) {
    guard let textView, let layoutManager = textView.layoutManager,
      let container = textView.textContainer,
      NSMaxRange(range) <= (textView.textStorage?.length ?? 0)
    else { return }
    layoutManager.ensureLayout(forCharacterRange: range)
    let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
    let origin = textView.textContainerOrigin
    let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
      .offsetBy(dx: origin.x, dy: origin.y)
    let visible = textView.visibleRect
    let obstruction = state.isPresented ? Self.obstruction + (state.showsReplace ? 28 : 0) : 0
    var usable = visible
    usable.origin.y += obstruction
    usable.size.height -= obstruction
    guard !usable.contains(rect) else { return }
    var point = visible.origin
    if rect.minY < usable.minY || rect.maxY > usable.maxY {
      point.y = rect.midY - (visible.height + obstruction) / 2
    }
    if rect.minX < visible.minX || rect.maxX > visible.maxX {
      point.x = max(0, rect.midX - visible.width / 2)
    }
    point.y = max(0, min(point.y, textView.frame.height - visible.height))
    textView.scroll(point)
  }

  /// The selection, when it is a short line of text: what ⌘F starts with.
  private func selectedLine() -> String? {
    guard let textView else { return nil }
    let range = textView.selectedRange()
    guard range.length > 0, range.length <= 200 else { return nil }
    let selected = (textView.string as NSString).substring(with: range)
    return selected.contains(where: \.isNewline) ? nil : selected
  }
}

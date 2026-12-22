import AppKit
import DrakarKit
import Observation
import RenderKitScroll
import SwiftUI

/// ⌘F in a session's transcript (`TranscriptSearch`): its entries searched, closed cards and
/// collapsed thinking too, the matches drawn by the rows that show them, and a step to one
/// scrolling the transcript there and opening what holds it. One per session tab: each keeps
/// its own query and place, as each VS Code editor does.
@Observable final class TranscriptFind: FindController {
  /// A match the transcript is asked to scroll to; `serial` tells one step from the next to
  /// the same match. `opens` is false while a query is being typed: what holds a match is
  /// opened on a step (Return, ⌘G), not for each letter on the way to the query.
  struct Step: Equatable {
    var match: TranscriptSearch.Match
    var serial: Int
    var opens: Bool
  }

  struct PromptStep: Equatable {
    let forward: Bool
    let id = UUID()
  }

  private(set) var promptStep: PromptStep?

  func stepPrompt(forward: Bool) {
    promptStep = PromptStep(forward: forward)
  }

  let state: FindState

  init(options: FindOptions = .shared) {
    state = FindState(canReplace: false, options: options)
  }
  /// What the rows draw: the query, the entries holding a match, and the current one.
  private(set) var marks: TranscriptFindMarks?
  private(set) var step: Step?
  /// The rows holding a match, for the timeline rail's ticks.
  private(set) var rowsWithMatches: Set<String> = []

  @ObservationIgnored private(set) var matches: [TranscriptSearch.Match] = []
  /// The entries to search, and the rows in order, as the transcript lists them; set by the
  /// transcript as it draws.
  @ObservationIgnored private var source:
    () -> (sources: [TranscriptSearch.Source], rows: [String]) = {
      ([], [])
    }
  /// The rows in view, top first, as the transcript last saw them: a new search starts there.
  @ObservationIgnored weak var canvas: CanvasScrollView?
  /// The canvas hosts cards, which a jump has to open: it goes through the transcript.
  @ObservationIgnored var canvasHostsCards = false
  @ObservationIgnored var visibleRows: [String] = []
  @ObservationIgnored private var search: Task<Void, Never>?
  /// Which search `search` is, so that a finished one forgets itself and not its successor.
  @ObservationIgnored private var searchSerial = 0
  /// The query `matches` were found with: the marks are drawn with it, not with a query typed
  /// since whose search has not landed.
  @ObservationIgnored private var matchedFind: TextFind?
  @ObservationIgnored private var cache = TranscriptSearch.FieldCache()
  @ObservationIgnored private var serial = 0

  func setSource(
    _ source: @escaping () -> (sources: [TranscriptSearch.Source], rows: [String])
  ) {
    self.source = source
  }

  /// ⌘F: the box, starting from `seed` (the transcript's selection) when there is one, else
  /// what it had, else the find pasteboard's.
  func show(seed: String?) {
    if let seed, !seed.isEmpty, !seed.contains(where: \.isNewline), seed.count <= 200 {
      state.query = seed
    } else if state.query.isEmpty, let shared = state.options.findPasteboardString,
      !shared.contains("\n")
    {
      state.query = shared
    }
    let wasPresented = state.isPresented
    state.show(replace: false)
    if !wasPresented || matches.isEmpty { run(keepCurrent: false, delay: .zero) }
  }

  /// ⌘E with the transcript's text selected.
  func useSelection(_ selected: String) {
    guard !selected.isEmpty else { return }
    state.query = selected
    state.options.setFindPasteboard(selected)
    if state.isPresented { run(keepCurrent: false, delay: .zero) }
  }

  func close() {
    guard state.isPresented else { return }
    state.isPresented = false
    search?.cancel()
    search = nil
    matches = []
    matchedFind = nil
    if marks != nil { marks = nil }
    if !rowsWithMatches.isEmpty { rowsWithMatches = [] }
    state.setResult(count: 0, current: nil)
  }

  func queryChanged() {
    guard state.isPresented else { return }
    state.options.setFindPasteboard(state.query)
    run(keepCurrent: false, delay: .milliseconds(80))
  }

  /// Output arrived: the matches are found again, the current one kept.
  func transcriptChanged() {
    guard state.isPresented, !state.query.isEmpty else { return }
    run(keepCurrent: true, delay: .milliseconds(300))
  }

  func next() { stepBy(forward: true) }
  func previous() { stepBy(forward: false) }
  func replace() {}
  func replaceAll() {}

  private func stepBy(forward: Bool) {
    if !state.isPresented {
      state.isPresented = true
      run(keepCurrent: false, delay: .zero)
      return
    }
    guard let index = TextFind.step(state.current, count: matches.count, forward: forward)
    else { return }
    select(index, scroll: true, opens: true)
  }

  /// Searches off the main thread. A new query replaces a search on its way; output arriving
  /// does not, the search on its way reading the entries as they are when it starts, so that a
  /// turn streaming faster than the delay never holds a query's results back.
  private func run(keepCurrent: Bool, delay: Duration) {
    if keepCurrent, search != nil { return }
    search?.cancel()
    let find = state.find
    guard !find.isEmpty else {
      search = nil
      apply([], find: nil, current: nil, failure: nil, scroll: false)
      return
    }
    searchSerial += 1
    let ticket = searchSerial
    let previous =
      keepCurrent ? state.current.flatMap { $0 < matches.count ? matches[$0] : nil } : nil
    search = Task { [weak self] in
      if delay > .zero { try? await Task.sleep(for: delay) }
      guard !Task.isCancelled, let self else { return }
      let (sources, rows) = self.source()
      let visibleRows = self.visibleRows
      let cache = self.cache
      let work = Task.detached {
        () -> (Result<[TranscriptSearch.Match], TextFind.Failure>, TranscriptSearch.FieldCache) in
        var cache = cache
        let result = TranscriptSearch.search(
          find, in: sources, cache: &cache, isCancelled: { Task.isCancelled })
        return (result, cache)
      }
      // The detached search stops when this task is cancelled: typing on abandons it.
      let (result, updated) = await withTaskCancellationHandler {
        await work.value
      } onCancel: {
        work.cancel()
      }
      guard !Task.isCancelled, self.searchSerial == ticket else { return }
      self.search = nil
      self.cache = updated
      switch result {
      case .failure(.badPattern(let message)):
        self.apply([], find: nil, current: nil, failure: message, scroll: false)
      case .success(let found):
        let current = TranscriptSearch.index(
          of: previous?.target, in: found, visibleRows: visibleRows, rowOrder: rows)
        self.apply(found, find: find, current: current, failure: nil, scroll: !keepCurrent)
      }
    }
  }

  private func apply(
    _ found: [TranscriptSearch.Match], find: TextFind?, current: Int?, failure: String?,
    scroll: Bool
  ) {
    matches = found
    matchedFind = find
    let rows = Set(found.map(\.rowID))
    if rowsWithMatches != rows { rowsWithMatches = rows }
    state.setResult(count: found.count, current: current, failure: failure)
    if let current {
      select(current, scroll: scroll, opens: false)
    } else {
      setMarks(current: nil)
    }
  }

  private func select(_ index: Int, scroll: Bool, opens: Bool) {
    state.setResult(count: matches.count, current: index)
    setMarks(current: matches[index].target)
    if scroll {
      serial += 1
      step = Step(match: matches[index], serial: serial, opens: opens)
    }
  }

  private func setMarks(current: TranscriptSearch.Target?) {
    guard let matchedFind else {
      if marks != nil { marks = nil }
      return
    }
    let next = TranscriptFindMarks(
      query: matchedFind,
      fields: Set(matches.map { TranscriptFindMarks.FieldID($0.target.entryID, $0.target.key) }),
      current: current)
    if marks != next { marks = next }
  }
}

/// What a transcript row needs to draw the matches in its text: the query, which fields of
/// which entries hold one (the others draw nothing and search nothing), and the current match.
struct TranscriptFindMarks: Equatable {
  struct FieldID: Hashable {
    var entryID: String
    var key: String

    init(_ entryID: String, _ key: String) {
      self.entryID = entryID
      self.key = key
    }
  }

  var query: TextFind
  var fields: Set<FieldID>
  var current: TranscriptSearch.Target?

  /// The matches in `text`, field `key` of entry `entryID`, and the current one among them.
  func ranges(in text: String, entryID: String?, key: String) -> (
    all: [NSRange], current: NSRange?
  )? {
    guard let entryID, fields.contains(FieldID(entryID, key)),
      case .success(let all) = query.matches(in: text), !all.isEmpty
    else { return nil }
    var current: NSRange?
    if let target = self.current, target.entryID == entryID, target.key == key,
      target.ordinal < all.count
    {
      current = all[target.ordinal]
    }
    return (all, current)
  }

  /// `text` with its matches drawn, for a `Text`.
  func highlighted(_ text: String, entryID: String?, key: String) -> AttributedString? {
    guard let found = ranges(in: text, entryID: entryID, key: key) else { return nil }
    var attributed = AttributedString(text)
    for range in found.all {
      guard let span = Range(range, in: attributed) else { continue }
      attributed[span].backgroundColor = Color(
        nsColor: range == found.current ? FindColors.current : FindColors.match)
    }
    return attributed
  }
}

extension EnvironmentValues {
  /// The transcript's find marks, while its box is open.
  @Entry var transcriptFindMarks: TranscriptFindMarks? = nil
  /// The entry a row draws, for the text views in it to find their marks by.
  @Entry var findEntryID: String? = nil
}

/// A `Text` of `text` with the transcript's matches in it, when there are any.
struct FindableText: View {
  let text: String
  let key: String
  @Environment(\.transcriptFindMarks) private var marks
  @Environment(\.findEntryID) private var entryID

  init(_ text: String, key: String) {
    self.text = text
    self.key = key
  }

  var body: some View {
    if !key.isEmpty, let highlighted = marks?.highlighted(text, entryID: entryID, key: key) {
      Text(highlighted)
    } else {
      Text(text)
    }
  }
}

extension TranscriptTimeline {
  /// Keep stepping from the last jump even when several short turns fit at the bottom.
  func promptDestination(forward: Bool, cursor: String?, visible: Set<String>, following: Bool)
    -> String?
  {
    let current = cursor.flatMap { id in turns.firstIndex { $0.id == id } }
    if current == nil && following {
      return forward ? nil : turns.last(where: \.hasPrompt)?.id
    }
    guard let index = current ?? turns(onScreen: visible)?.lowerBound else { return nil }
    if forward { return turns.dropFirst(index + 1).first(where: \.hasPrompt)?.id }
    if current == nil, turns[index].hasPrompt, !visible.contains(turns[index].id) {
      return turns[index].id
    }
    return turns.prefix(index).last(where: \.hasPrompt)?.id
  }
}

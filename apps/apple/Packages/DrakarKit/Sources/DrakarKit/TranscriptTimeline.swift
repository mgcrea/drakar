import Foundation

/// The conversation as a column of turns, for the rail beside the transcript: each prompt and
/// what the agent did about it, sized by about how much room its rows take.
///
/// Sized from the rows, not measured: the transcript is lazy, so the height of a row never
/// drawn is unknown. The rail and the bracket marking what is on screen both read this one
/// model, so they agree with each other even where they do not agree with the scroller.
public struct TranscriptTimeline: Sendable, Equatable {
  public struct Turn: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable {
      case done, running, waiting, failed
    }

    public enum MarkKind: Sendable, Equatable {
      /// A file changed.
      case edit
      /// A failure the CLI reported.
      case failure
      /// A question or a plan put to the person.
      case question
    }

    public struct Mark: Sendable, Equatable {
      public var kind: MarkKind
      /// Where in the turn, in the same units as `weight`, from its top.
      public var at: Double
    }

    /// The row a click scrolls to: the prompt's, or the turn's first.
    public var id: String
    /// Whether it starts with a prompt, rather than being what came before any.
    public var hasPrompt: Bool
    /// The prompt's first line; nil without a prompt, or for one sent with attachments only.
    public var headline: String?
    /// Who ran an earlier part this session continues; nil for the session's own turns.
    public var earlierAgent: String?
    /// About how tall its rows are, in points.
    public var weight: Double
    /// How much of `weight` is the prompt.
    public var promptWeight: Double
    public var marks: [Mark] = []
    /// When its prompt, or its first dated row, was written; nil when none says.
    public var startedAt: Date?
    /// When its last dated row was written.
    public var lastAt: Date?
    /// It opens a calendar day: the first dated turn, or one on a later day than the dated
    /// turn before it. What the rail draws a line above.
    public var startsDay = false
    public var tools = 0
    public var edits = 0
    public var state = State.done

    public var isEarlier: Bool { earlierAgent != nil }
  }

  public private(set) var turns: [Turn] = []
  /// The calendar `startsDay` is reckoned in.
  public var calendar: Calendar {
    get { sameDay.calendar }
    set { sameDay = SameDay(calendar: newValue) }
  }
  private var sameDay = SameDay()
  /// When the newest dated turn so far started, across parts.
  private var lastStart: Date?
  /// Every listed row, by the turn it belongs to, so that what is on screen names turns.
  private var turnByRow: [String: Int] = [:]
  // For a single flat transcript, share its id index and write only consecutive integers.
  // Streaming changes weights and marks even when every row keeps its place.
  private var entryByRow: [String: Int] = [:]
  private var turnByEntry: [Int] = []

  private func turnIndex(_ row: String) -> Int? {
    turnByRow[row] ?? entryByRow[row].map { turnByEntry[$0] }
  }

  /// Group once for the view and the rail. Only an unfiltered first part has exactly the
  /// transcript's offsets. Later appends take precedence if they reuse a row id.
  public mutating func appendCurrent(_ transcript: Transcript)
    -> (top: [Transcript.Entry], children: [String: [Transcript.Entry]])
  {
    let groups = transcript.grouped()
    if turns.isEmpty && groups.children.isEmpty {
      entryByRow = transcript.indexByID
      turnByEntry.reserveCapacity(groups.top.count)
      appendRows(groups.top, idPrefix: "", earlierAgent: nil, indexed: true)
    } else {
      append(groups.top)
    }
    return groups
  }

  public init() {}

  /// Turns with a prompt: what makes the rail worth showing.
  public var promptCount: Int { turns.count(where: \.hasPrompt) }

  /// Adds the rows of a transcript the view lists (`Transcript.grouped().top`), under the ids
  /// the view gives them: `idPrefix` and the entry's own.
  public mutating func append(
    _ entries: [Transcript.Entry], idPrefix: String = "", earlierAgent: String? = nil
  ) {
    turnByRow.reserveCapacity(turnByRow.count + entries.count)
    appendRows(entries, idPrefix: idPrefix, earlierAgent: earlierAgent, indexed: false)
  }

  private mutating func appendRows(
    _ entries: [Transcript.Entry], idPrefix: String, earlierAgent: String?, indexed: Bool
  ) {
    // Each part starts a turn of its own: an earlier part's last turn is not this one's.
    var isFirst = true
    for entry in entries {
      let row = idPrefix.isEmpty ? entry.id : idPrefix + entry.id
      let isPrompt = if case .prompt = entry.kind { true } else { false }
      if isPrompt || isFirst {
        isFirst = false
        let prompt = isPrompt ? Self.weight(of: entry) : 0
        turns.append(
          Turn(
            id: row, hasPrompt: isPrompt, headline: entry.headline, earlierAgent: earlierAgent,
            weight: 0,
            promptWeight: prompt))
      }
      let index = turns.count - 1
      if indexed {
        turnByEntry.append(index)
      } else {
        turnByRow[row] = index
      }
      add(entry, to: index)
      if let at = entry.at {
        if turns[index].startedAt == nil {
          turns[index].startedAt = at
          turns[index].startsDay = lastStart.map { !sameDay.check(at, as: $0) } ?? true
          lastStart = at
        }
        turns[index].lastAt = at
      }
    }
  }

  /// The newest turn as the live transcript stands: running, waiting on the person, or failed.
  public mutating func settle(_ transcript: Transcript) {
    guard let index = turns.indices.last, !turns[index].isEarlier else { return }
    turns[index].state =
      if transcript.isWaitingOnPerson { .waiting } else if transcript.isRunning {
        .running
      } else if transcript.turnEnd == .failed { .failed } else { .done }
  }

  /// The turns with a row on screen, first to last; nil when none is.
  public func turns(onScreen rows: Set<String>) -> ClosedRange<Int>? {
    let indices = rows.compactMap { turnIndex($0) }
    guard let first = indices.min(), let last = indices.max() else { return nil }
    return first...last
  }

  /// The turn being read, for the bar over the transcript: the topmost with a row on screen,
  /// as a section header sticks; but the newest once its prompt is in sight, which is the live
  /// turn even while the tail of the one before it still fills the top. Nil when no row is.
  public func readingTurn(onScreen rows: Set<String>) -> Int? {
    if let last = turns.indices.last, turns[last].hasPrompt, !turns[last].isEarlier,
      rows.contains(turns[last].id)
    {
      return last
    }
    return turns(onScreen: rows)?.lowerBound
  }

  /// The turns holding any of `rows`: those with a find match, for the rail to mark.
  public func turns(containing rows: Set<String>) -> Set<Int> {
    Set(rows.compactMap { turnIndex($0) })
  }

  /// Each turn's span down a column `height` tall, top to bottom: `minimum` each, and what is
  /// left shared by weight. Too many turns for their minimum share the column equally.
  public func layout(height: Double, minimum: Double) -> [Range<Double>] {
    guard !turns.isEmpty, height > 0 else { return [] }
    let count = Double(turns.count)
    let floor = min(minimum, height / count)
    let total = turns.reduce(0) { $0 + $1.weight }
    let spare = height - floor * count
    var top = 0.0
    return turns.map { turn in
      let share = total > 0 ? spare * turn.weight / total : spare / count
      defer { top += floor + share }
      return top..<(top + floor + share)
    }
  }

  /// The turn at `y` in a `layout`, the nearest end past either.
  public static func turn(at y: Double, in spans: [Range<Double>]) -> Int? {
    guard !spans.isEmpty else { return nil }
    var low = 0
    var high = spans.count - 1
    while low < high {
      let middle = (low + high) / 2
      if spans[middle].upperBound <= y { low = middle + 1 } else { high = middle }
    }
    return low
  }

  private mutating func add(_ entry: Transcript.Entry, to index: Int) {
    let top = turns[index].weight
    turns[index].weight += Self.weight(of: entry)
    switch entry.kind {
    case .tool(let call):
      turns[index].tools += 1
      switch call.kind {
      case .fileChange:
        turns[index].edits += 1
        turns[index].marks.append(.init(kind: .edit, at: top))
      case .question, .planApproval:
        turns[index].marks.append(.init(kind: .question, at: top))
      default: break
      }
    case .failure:
      turns[index].marks.append(.init(kind: .failure, at: top))
    case .prompt, .text, .thinking, .notice: break
    }
  }

  /// About the height of a row, spacing included, at the transcript's width: a line of
  /// text holds about a hundred characters. `utf8.count`, which a native string knows without
  /// walking it: this runs on every delta.
  static func weight(of entry: Transcript.Entry) -> Double {
    let spacing = 14.0
    func lines(_ text: String) -> Double { (Double(text.utf8.count) / 100).rounded(.up) }
    let row: Double =
      switch entry.kind {
      case .prompt(let text): 28 + 18 * min(lines(text), 12)
      case .text(let text): 20 * max(lines(text), 1)
      case .thinking: 22
      case .tool(let call) where call.kind.isSubagent: 48
      case .tool: 34
      case .notice, .failure: 22
      }
    return spacing + row
  }
}

/// Where VoiceOver last stepped on the rail, kept apart from a pointer drag.
///
/// A step remembers its turn until that jump has landed, so a run of adjustments is not
/// thrown back by the turns the scroll passes through. Once it has landed, the next change
/// of what is on screen is the person scrolling, and the following step starts from the
/// turn VoiceOver reports.
public struct TimelineCursor: Equatable, Sendable {
  public enum Direction: Sendable {
    case increment, decrement
  }

  /// The turn VoiceOver last stepped to. Nil once the person has scrolled on from it.
  public private(set) var spoken: Int?
  /// The turn the latest step asked to show. Set until that turn is on screen.
  public private(set) var awaiting: Int?

  public init() {}

  /// The turn a step moves to, or nil when the rail has none.
  public mutating func adjust(
    _ direction: Direction, onScreen: ClosedRange<Int>?, count: Int
  ) -> Int? {
    guard count > 0 else { return nil }
    let current = min(spoken ?? onScreen?.lowerBound ?? count - 1, count - 1)
    let next =
      switch direction {
      case .increment: min(current + 1, count - 1)
      case .decrement: max(current - 1, 0)
      }
    spoken = next
    awaiting = next
    return next
  }

  /// What is on screen changed. The jump landing keeps the stepped turn; a later move drops it.
  public mutating func scrolled(to onScreen: ClosedRange<Int>?) {
    if let awaiting {
      if onScreen?.contains(awaiting) == true { self.awaiting = nil }
      return
    }
    spoken = nil
  }
}

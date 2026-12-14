import Foundation

/// ⌘F in a session's transcript. The transcript draws its rows lazily, so the search reads
/// the entries, not the views: each entry's text as its row shows it, in pieces (`Field`)
/// that the row's text views highlight by the same key. A closed card's contents and a
/// collapsed thinking block are searched too; stepping to a match in one opens it.
public enum TranscriptSearch {
  /// A piece of an entry's text, searched and highlighted on its own.
  public struct Field: Sendable, Equatable {
    /// Which piece: `prompt`, `md.2` (a reply's third section), `thinking`, `title`,
    /// `summary`, `input`, `output`, `diff.<path>`, `notice`.
    public var key: String
    public var text: String

    public init(_ key: String, _ text: String) {
      self.key = key
      self.text = text
    }
  }

  /// One match, as the rows know it: the `ordinal`th match of the query in field `key` of
  /// entry `entryID`. Kept by this rather than by its index, so that output arriving as a turn
  /// streams leaves the current match where it is.
  public struct Target: Sendable, Hashable {
    public var entryID: String
    public var key: String
    public var ordinal: Int

    public init(entryID: String, key: String, ordinal: Int) {
      self.entryID = entryID
      self.key = key
      self.ordinal = ordinal
    }
  }

  public struct Match: Sendable, Equatable {
    public var target: Target
    /// The row the transcript lists it under, by the id it scrolls to: the entry's own, the
    /// card it sits in, an earlier part's under that part's prefix.
    public var rowID: String
    /// The cards to open: the entry's own when it is a call, and the card holding it.
    public var opens: Set<String>
    /// The thinking block to open.
    public var thinkingID: String?
    /// Roughly where in its row, 0 at the top and 1 at the bottom, for a long row to scroll
    /// to the match rather than to its middle.
    public var position: Double
  }

  /// Entries listed under one prefix: a session's own (`""`), or an earlier part's
  /// (`earlier:<id>:`), as the transcript gives their rows ids.
  public struct Source: Sendable {
    public var entries: [Transcript.Entry]
    public var rowPrefix: String

    public init(entries: [Transcript.Entry], rowPrefix: String = "") {
      self.entries = entries
      self.rowPrefix = rowPrefix
    }
  }

  /// The entry's text as its row shows it and highlights it, piece by piece, top to bottom.
  /// Only what a row draws with marks is here, so the count is what can be seen: a card's
  /// header, a diff, a table or a directive are not searched.
  public static func fields(of entry: Transcript.Entry) -> [Field] {
    switch entry.kind {
    case .prompt(let text):
      return [Field("prompt", text)]
    case .text(let markdown):
      return markdownFields(markdown)
    case .thinking(let text):
      return [Field("thinking", text)]
    case .tool(let call):
      return fields(of: call)
    case .notice(let text):
      return [Field("notice", text.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))]
    case .failure(let text):
      return [Field("failure", text)]
    }
  }

  /// A reply's sections as `MarkdownView` draws them, `md.<index>`: prose and code, which
  /// draw marks; tables and directives keep their index but are not searched.
  /// A Markdown file the editor renders, searched as one reply under `rowID`: its sections
  /// are the fields `MarkdownView` draws its marks in.
  public static func document(_ markdown: String, rowID: String) -> Source {
    Source(entries: [Transcript.Entry(id: rowID, kind: .text(markdown))])
  }

  static func markdownFields(_ markdown: String) -> [Field] {
    MarkdownSection.group(MarkdownBlock.parse(markdown)).enumerated().compactMap {
      switch $0.element {
      case .prose, .code: Field("md.\($0.offset)", $0.element.displayedText)
      case .table, .directive, .image: nil
      }
    }
  }

  /// A card's, as opening it shows them (`ToolCallView`): the command or the input, and the
  /// output. A plan's card shows the plan; the question, todo, subagent and file-change cards
  /// draw neither, so none of theirs is searched. A subagent's own entries are, inside its card.
  static func fields(of call: Transcript.ToolCall) -> [Field] {
    switch call.kind {
    case .planApproval:
      return PlanApproval.plan(call.input).map(markdownFields) ?? []
    case .question, .todos, .subagent, .fileChange:
      return []
    case .shell where !call.summary.isEmpty:
      return [Field("input", call.summary)] + outputField(of: call)
    default:
      return [Field("input", call.input.prettyPrinted)] + outputField(of: call)
    }
  }

  private static func outputField(of call: Transcript.ToolCall) -> [Field] {
    guard let result = call.result else { return [] }
    let content = ToolOutput.cleaned(result.content)
    return content.isEmpty ? [] : [Field("output", content)]
  }

  /// An entry's fields as last read, kept while the entry stays the same: a reply's Markdown
  /// is parsed once, not at every keystroke.
  public struct FieldCache: Sendable {
    var fields: [String: (entry: Transcript.Entry, fields: [Field])] = [:]

    public init() {}

    mutating func fields(of entry: Transcript.Entry, key: String) -> [Field] {
      if let cached = fields[key], cached.entry == entry { return cached.fields }
      let read = TranscriptSearch.fields(of: entry)
      fields[key] = (entry, read)
      return read
    }
  }

  /// Every match of `query` in `sources`, top to bottom, at most `limit`.
  public static func search(
    _ query: TextFind, in sources: [Source], cache: inout FieldCache,
    limit: Int = TextFind.limit, isCancelled: () -> Bool = { false }
  ) -> Result<[Match], TextFind.Failure> {
    guard !query.isEmpty else { return .success([]) }
    let expression: NSRegularExpression
    switch query.expression() {
    case .success(let compiled): expression = compiled
    case .failure(let failure): return .failure(failure)
    }
    var matches: [Match] = []
    for source in sources {
      var byID: [String: Transcript.Entry] = [:]
      for entry in source.entries { byID[entry.id] = entry }
      for entry in source.entries where entry.id != Transcript.coldCacheNoteID {
        if matches.count >= limit || isCancelled() { return .success(matches) }
        let fields = cache.fields(of: entry, key: source.rowPrefix + entry.id)
        guard !fields.isEmpty else { continue }
        let total = fields.reduce(0) { $0 + ($1.text as NSString).length }
        let place = Self.place(of: entry, among: byID, prefix: source.rowPrefix)
        var offset = 0
        for (index, field) in fields.enumerated() {
          // A rendered file is one row of many fields: the limit and a cancel hold inside it.
          if index > 0, matches.count >= limit || isCancelled() { return .success(matches) }
          let ranges = TextFind.matches(
            of: expression, in: field.text, limit: limit - matches.count)
          for (ordinal, range) in ranges.enumerated() {
            matches.append(
              Match(
                target: Target(entryID: entry.id, key: field.key, ordinal: ordinal),
                rowID: place.rowID, opens: place.opens,
                thinkingID: entry.isThinking ? entry.id : nil,
                position: place.isNested || total == 0
                  ? 0 : Double(offset + range.location) / Double(total)))
          }
          offset += (field.text as NSString).length
        }
      }
    }
    return .success(matches)
  }

  /// The same, without keeping what was read.
  public static func search(
    _ query: TextFind, in sources: [Source], limit: Int = TextFind.limit
  ) -> Result<[Match], TextFind.Failure> {
    var cache = FieldCache()
    return search(query, in: sources, cache: &cache, limit: limit)
  }

  /// The row an entry is listed under and the cards to open to show it. A subagent's entry
  /// sits inside its call's card when that card is a row (`Transcript.grouped()`); one deeper
  /// than that is listed as a row of its own, as the agent map's reveal has it.
  static func place(
    of entry: Transcript.Entry, among byID: [String: Transcript.Entry], prefix: String
  ) -> (rowID: String, opens: Set<String>, isNested: Bool) {
    var opens: Set<String> = []
    if case .tool = entry.kind { opens.insert(entry.id) }
    if let parent = entry.parentToolUseID, let card = byID[parent], card.parentToolUseID == nil,
      case .tool = card.kind
    {
      opens.insert(parent)
      return (prefix + parent, opens, true)
    }
    return (prefix + entry.id, opens, false)
  }

  /// Where to put the current match after a new search: the one it was if it is still
  /// there, else the first at or after the first of `visibleRows` that is a row (the view's
  /// top), else the first.
  public static func index(
    of target: Target?, in matches: [Match], visibleRows: [String], rowOrder: [String]
  ) -> Int? {
    guard !matches.isEmpty else { return nil }
    if let target, let same = matches.firstIndex(where: { $0.target == target }) { return same }
    let rank = Dictionary(rowOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
    guard let top = visibleRows.lazy.compactMap({ rank[$0] }).first else { return 0 }
    return matches.firstIndex { (rank[$0.rowID] ?? Int.max) >= top } ?? 0
  }
}

extension Transcript.Entry {
  fileprivate var isThinking: Bool {
    if case .thinking = kind { true } else { false }
  }
}

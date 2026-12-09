import Foundation

/// The composer's `/` menu: what is being typed, and the commands it matches.
public enum SlashCommand {
  /// A `/name` being typed: where it sits in the draft, the name so far, and whether it
  /// starts the draft.
  public struct Token: Equatable, Sendable {
    /// From the `/` to the caret.
    public var range: Range<String.Index>
    public var query: String
    /// Only there does the CLI run a command itself. Further in, Claude Code leaves the
    /// text as typed and the model runs a skill it names with its Skill tool (probed on
    /// 2.1.340, 2026-12-09); the CLI's own commands (`/compact`, `/mcp`) do nothing there.
    public var atStart: Bool
  }

  /// The `/name` being typed at the caret: a `/` at the draft's start or after whitespace,
  /// then no whitespace up to the caret. `foo/ba` is a path, not a command. The word may go
  /// on past the caret: `/di|fix the bug` is a name typed back at the start of a prompt.
  /// `caret` is the end of the draft when nil.
  public static func token(in draft: String, caret: String.Index? = nil) -> Token? {
    let caret = caret ?? draft.endIndex
    guard caret <= draft.endIndex else { return nil }
    let before = draft[..<caret]
    guard let slash = before.lastIndex(where: { $0.isWhitespace || $0 == "/" }),
      draft[slash] == "/"
    else { return nil }
    if slash > draft.startIndex, !draft[draft.index(before: slash)].isWhitespace {
      return nil
    }
    return Token(
      range: slash..<caret, query: String(draft[draft.index(after: slash)..<caret]),
      atStart: slash == draft.startIndex)
  }

  /// The name typed so far when the whole draft is a command's name being written: a `/`
  /// at its very start and no space yet. Nil otherwise.
  public static func query(in draft: String) -> String? {
    guard let token = token(in: draft), token.atStart else { return nil }
    return token.query
  }

  /// `draft` with `token` replaced by `/name `, and the caret after it, past the space. The
  /// rest of the word past the caret goes too when it carries on the name (`/si|m` picking
  /// `simplify`), and stays when it is the prompt's own (`/di|fix`). No space is added when
  /// one already follows; a line break following still gets one, the caret staying on the
  /// name's line.
  public static func replacing(_ token: Token, in draft: String, with name: String) -> (
    text: String, caret: String.Index
  ) {
    var range = token.range
    let wordEnd = draft[range.upperBound...].firstIndex(where: \.isWhitespace) ?? draft.endIndex
    let rest = draft[range.upperBound..<wordEnd]
    if !rest.isEmpty, name.lowercased().hasPrefix((token.query + rest).lowercased()) {
      range = range.lowerBound..<wordEnd
    }
    let follows =
      range.upperBound < draft.endIndex
      && (draft[range.upperBound] == " " || draft[range.upperBound] == "\t")
    let inserted = follows ? "/\(name)" : "/\(name) "
    var text = draft
    text.replaceSubrange(range, with: inserted)
    let offset = draft.distance(from: draft.startIndex, to: range.lowerBound)
    let caret = text.index(text.startIndex, offsetBy: offset + inserted.count + (follows ? 1 : 0))
    return (text, caret)
  }

  /// The `/name`s in `text` that are whole words: after its start or whitespace, before
  /// whitespace or its end, a sentence's punctuation after it left out (`/deploy.`). Each
  /// once, in the order first written.
  public static func mentions(in text: String) -> [String] {
    var names: [String] = []
    var seen: Set<String> = []
    for word in text.split(whereSeparator: \.isWhitespace) where word.hasPrefix("/") {
      var name = word.dropFirst()
      while let last = name.last, ".,;:!?)".contains(last) { name = name.dropLast() }
      guard !name.isEmpty, !name.contains("/"), seen.insert(String(name)).inserted else {
        continue
      }
      names.append(String(name))
    }
    return names
  }

  /// Whether `draft` may name a command: a `/` starting it, or one starting a word in it.
  /// Read as the draft is typed, so it scans without building anything.
  public static func mayName(in draft: String) -> Bool {
    var previous: Character? = nil
    for character in draft {
      if character == "/", previous?.isWhitespace ?? true { return true }
      previous = character
    }
    return false
  }

  /// The commands whose name starts with `query`, or whose part after a namespace does
  /// (`brain` finds `superpowers:brainstorming`), then those containing it anywhere; each
  /// group in the list's own order. An empty query matches them all.
  public static func matches(_ query: String, in commands: [SkillEntry]) -> [SkillEntry] {
    guard !query.isEmpty else { return commands }
    let needle = query.lowercased()
    var starts: [SkillEntry] = []
    var contains: [SkillEntry] = []
    for command in commands {
      let name = command.name.lowercased()
      if name.hasPrefix(needle) || command.shortName.lowercased().hasPrefix(needle) {
        starts.append(command)
      } else if name.contains(needle) {
        contains.append(command)
      }
    }
    return starts + contains
  }
}

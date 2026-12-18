import Foundation

/// The project's own words, given to Apple's recognizer as contextual strings: the session's
/// slash commands and skills, the files it touched, and session titles. At most 100 strings of
/// 60 characters, as Armada gives them (`VoiceCapture.swift:218-222`).
public enum VoiceHints {
  public static let maximumCount = 100
  public static let maximumLength = 60

  /// In priority order, commands first: a name the recognizer has never heard is the one it
  /// gets wrong. Duplicates (ignoring case) and blanks go; a string past `maximumLength` is cut
  /// at the last word that fits.
  public static func contextualStrings(
    commands: [String], files: [String], titles: [String], extra: [String] = []
  ) -> [String] {
    let spokenCommands = commands.map(spokenCommand)
    let fileNames = files.map(spokenFile)
    var seen = Set<String>()
    var hints: [String] = []
    for candidate in extra + spokenCommands + fileNames + titles {
      guard hints.count < maximumCount else { break }
      guard let hint = trimmed(candidate), seen.insert(hint.lowercased()).inserted else {
        continue
      }
      hints.append(hint)
    }
    return hints
  }

  /// A command as it is said: `code-review` → "code review", `superpowers:brainstorm` →
  /// "superpowers brainstorm".
  static func spokenCommand(_ name: String) -> String {
    let bare = name.hasPrefix("/") ? String(name.dropFirst()) : name
    return bare.map { "-_:".contains($0) ? " " : String($0) }.joined()
  }

  /// A file as it is said: its name without the folder or the extension.
  static func spokenFile(_ path: String) -> String {
    let name = (path as NSString).lastPathComponent
    let stem = (name as NSString).deletingPathExtension
    return stem.isEmpty ? name : stem
  }

  /// `text` on one line, cut to `maximumLength` at a word; nil when nothing is left.
  static func trimmed(_ text: String) -> String? {
    let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    let clean = line.trimmingCharacters(in: .whitespaces)
    guard !clean.isEmpty else { return nil }
    guard clean.count > maximumLength else { return clean }
    let head = String(clean.prefix(maximumLength))
    if let space = head.lastIndex(of: " "), space > head.startIndex {
      return String(head[..<space]).trimmingCharacters(in: .whitespaces)
    }
    return head
  }
}

/// The live words placed in a draft at the caret: each partial replaces the last one's range,
/// and the draft as it was comes back on cancel. Offsets are UTF-16, as the field editor's.
public struct LiveInsertion: Sendable, Equatable {
  /// The draft when talking began.
  public let original: String
  /// Where the words go, rounded to a character boundary.
  public let caret: Int

  public init(draft: String, caret: Int?) {
    original = draft
    let utf16 = draft.utf16
    let offset = min(max(caret ?? utf16.count, 0), utf16.count)
    var index = utf16.index(utf16.startIndex, offsetBy: offset)
    // Inside a character (a surrogate pair, an emoji's sequence): on to its end.
    while index < utf16.endIndex, index.samePosition(in: draft) == nil {
      index = utf16.index(after: index)
    }
    self.caret = draft.utf16.distance(from: utf16.startIndex, to: index)
  }

  /// The draft with `words` at the caret, a space put between them and the text either side
  /// where none is, and where the caret goes: after the words.
  public func applying(_ words: String) -> (text: String, caret: Int) {
    let spoken = words.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !spoken.isEmpty else { return (original, caret) }
    let index = String.Index(utf16Offset: caret, in: original)
    let before = original[..<index]
    let after = original[index...]
    let lead = before.last.map { $0.isWhitespace ? "" : " " } ?? ""
    let trail = after.first.map { $0.isWhitespace ? "" : " " } ?? ""
    let head = before + lead + spoken
    return (head + trail + after, head.utf16.count)
  }
}

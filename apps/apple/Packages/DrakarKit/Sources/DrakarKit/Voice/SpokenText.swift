import Foundation

/// Turns a dictation that starts with "slash" into a slash command, so saying "slash commit"
/// writes `/commit` rather than "Slash commit.". Ported from Cadence's `SpokenSlashCommand`
/// (Cadence/Dictation/SpokenSlashCommand.swift), not linked: Drakar matches against the
/// session's own commands and skills (`Project.slashCommands(for:)`).
///
/// **Only at the start.** A "slash" further in is left alone: "and slash or" is a sentence.
///
/// **Known names first.** The words after "slash" are matched against the names given,
/// longest first, ignoring case and anything but letters and digits, so "slash code review"
/// writes `/code-review`. What follows the name is kept as said, as its arguments.
///
/// **Otherwise one word.** With no known name matching, only the word after "slash" is taken,
/// plus any "dash" and the word after it.
///
/// **Mishearings count only for a known name.** Parakeet hears "slash" as "flash" or "splash"
/// often enough, but "Flash sale is on" must stay a sentence.
public struct SpokenSlashCommand: Sendable {
  private let known: [String: String]
  private let longestKnown: Int

  private static let trigger = "slash"
  private static let misheardTriggers: Set<String> = ["flash", "splash", "slush"]
  private static let dashes: Set<String> = ["dash", "hyphen", "tiret"]
  private static let maximumWords = 5

  public init(knownCommands: [String]) {
    var known: [String: String] = [:]
    var longest = 0
    for command in knownCommands {
      let name = command.trimmingCharacters(in: CharacterSet(charactersIn: "/").union(.whitespaces))
      let key = Self.key(name)
      guard !key.isEmpty else { continue }
      known[key] = known[key] ?? name
      longest = max(longest, name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).count)
    }
    self.known = known
    longestKnown = min(max(longest, 1), Self.maximumWords)
  }

  public func rewrite(_ text: String) -> String {
    let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
    guard tokens.count > 1 else { return text }
    let heard = Self.key(tokens[0])
    guard heard == Self.trigger || Self.misheardTriggers.contains(heard) else { return text }

    let rest = Array(tokens.dropFirst())
    let match = knownName(in: rest) ?? (heard == Self.trigger ? spelledName(in: rest) : nil)
    guard let (name, used) = match else { return text }
    let arguments = rest.dropFirst(used).joined(separator: " ")
    return arguments.isEmpty ? "/\(name)" : "/\(name) \(arguments)"
  }

  private func knownName(in words: [String]) -> (String, Int)? {
    guard !known.isEmpty else { return nil }
    for count in stride(from: min(longestKnown, words.count), through: 1, by: -1) {
      let candidate = words.prefix(count)
      guard !candidate.dropLast().contains(where: Self.endsClause) else { continue }
      if let name = known[Self.key(candidate.joined())] { return (name, count) }
    }
    return nil
  }

  private func spelledName(in words: [String]) -> (String, Int)? {
    var name = Self.word(words[0])
    guard !name.isEmpty else { return nil }
    var used = 1
    while !Self.endsClause(words[used - 1]), used + 1 < words.count,
      Self.dashes.contains(Self.key(words[used]))
    {
      let next = Self.word(words[used + 1])
      guard !next.isEmpty else { break }
      name += "-" + next
      used += 2
    }
    return (name, used)
  }

  private static func key(_ text: some StringProtocol) -> String {
    String(text.lowercased().filter { $0.isLetter || $0.isNumber })
  }

  private static func word(_ token: String) -> String {
    token.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.symbols))
  }

  private static func endsClause(_ token: String) -> Bool {
    guard let last = token.last else { return false }
    return ".,;:!?".contains(last)
  }
}

/// Drops the noises speech is padded with ("uh", "um", "euh", "ähm"), ported from Cadence's
/// `SpokenFiller`: tokens only, never filler words; "um" kept when German or Portuguese is
/// among the languages spoken; a dictation that was nothing but filler comes back unchanged.
public struct SpokenFiller: Sendable {
  private static let universal: Set<String> = [
    "uh", "uhh", "uhhh", "uhm", "umm", "ummm",
    "erm", "ermm", "hm", "hmm", "hmmm", "mm", "mmm",
    "euh", "heu",  // fr
    "äh", "ähm", "öhm",  // de
    "ehm",  // it
    "øh",  // da
    "öh",  // sv
  ]

  /// Filler that is also a word in these languages (ISO 639-1).
  private static let collisions: [String: Set<String>] = ["um": ["pt", "de"]]

  private let fillers: Set<String>

  /// - Parameter languages: the language codes spoken ("en", "fr"); empty for none named.
  public init(languages: Set<String> = []) {
    var fillers = Self.universal
    for (token, spokenIn) in Self.collisions where spokenIn.isDisjoint(with: languages) {
      fillers.insert(token)
    }
    self.fillers = fillers
  }

  public func rewrite(_ text: String) -> String {
    let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
    var kept: [String] = []
    var capitalizeNext = false

    for token in tokens {
      guard fillers.contains(Self.key(token)) else {
        kept.append(capitalizeNext ? Self.capitalized(token) : token)
        capitalizeNext = false
        continue
      }
      guard let last = kept.indices.last else {
        capitalizeNext = true
        continue
      }
      if Self.endsSentence(kept[last]) { capitalizeNext = true }
      if let terminal = Self.terminal(token) {
        if !Self.endsSentence(kept[last]) {
          kept[last] = Self.withoutTrailingComma(kept[last]) + terminal
        }
      } else if token.last == "," {
        kept[last] = Self.withoutTrailingComma(kept[last])
      }
    }

    guard !kept.isEmpty else { return text }
    return kept.joined(separator: " ")
  }

  private static func key(_ token: String) -> String { token.lowercased().filter(\.isLetter) }

  private static func terminal(_ token: String) -> String? {
    guard let last = token.last, ".!?…".contains(last) else { return nil }
    return String(last)
  }

  private static func endsSentence(_ token: String) -> Bool { terminal(token) != nil }

  private static func withoutTrailingComma(_ token: String) -> String {
    token.last == "," ? String(token.dropLast()) : token
  }

  private static func capitalized(_ token: String) -> String {
    guard let first = token.first, first.isLowercase else { return token }
    return first.uppercased() + token.dropFirst()
  }
}

/// What dictation does to the words before they reach the draft: filler dropped, then a spoken
/// command name written as one (`SpokenSlashCommand`), for both engines: Apple's contextual
/// strings help it hear the name, not write the slash.
public struct SpokenFixUp: Sendable {
  private let filler: SpokenFiller
  private let slash: SpokenSlashCommand

  public init(knownCommands: [String], languages: Set<String> = []) {
    filler = SpokenFiller(languages: languages)
    slash = SpokenSlashCommand(knownCommands: knownCommands)
  }

  public func apply(_ text: String) -> String {
    slash.rewrite(filler.rewrite(text.trimmingCharacters(in: .whitespacesAndNewlines)))
  }
}

/// Words as voice matching compares them: lower-cased, accents folded, apostrophes dropped
/// ("don't" → "dont"), every other mark a space, runs of spaces one.
enum SpokenWords {
  static func normalized(_ text: String) -> String {
    let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      .lowercased()
    var out = ""
    for character in folded {
      if character == "'" || character == "’" { continue }
      out.append(character.isLetter || character.isNumber ? character : " ")
    }
    return out.split(separator: " ").joined(separator: " ")
  }

  static func words(_ text: String) -> [String] {
    normalized(text).split(separator: " ").map(String.init)
  }
}

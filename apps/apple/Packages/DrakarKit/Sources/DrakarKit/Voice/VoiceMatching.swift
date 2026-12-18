import Foundation

/// What spoken words do to one question of a card (docs/voice.md, "Question cards"). Voice
/// fills the card and never answers it: sending stays the card's own button or key.
public enum VoiceCardFill: Sendable, Equatable {
  /// These options picked, by index in `options` (several only on a multi-select question).
  case pick([Int])
  /// The words typed into Other's field (the answer field when the question has no options).
  case other(String)
  /// Nothing changes: a secret question, or words that match no option where no Other is
  /// offered.
  case nothing
}

public enum VoiceCardMatch {
  /// How `words` fill `question`. An option is picked by its number ("option two", "the
  /// second one", "2", "option deux", "la deuxième") or by its label said whole, or a run of
  /// its words that no other label shares; several numbers ("one and three") on a
  /// multi-select question. Anything else goes to Other when the question offers it.
  public static func fill(_ words: String, question: UserQuestion) -> VoiceCardFill {
    guard !question.isSecret else { return .nothing }
    let spoken = words.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !spoken.isEmpty else { return .nothing }
    if !question.options.isEmpty, let picked = pick(spoken, in: question) {
      return picked.isEmpty ? .nothing : .pick(picked)
    }
    return question.allowsOther ? .other(spoken) : .nothing
  }

  /// The options `spoken` names; nil when it names none, empty when it named numbers out of
  /// range or several on a single choice (which change nothing, rather than land in Other).
  static func pick(_ spoken: String, in question: UserQuestion) -> [Int]? {
    let words = stripped(SpokenWords.words(spoken))
    guard !words.isEmpty else { return nil }
    let labels = question.options.map { SpokenWords.words($0.label) }

    // A label said whole wins over a number: an option called "Two".
    let phrase = words.joined(separator: " ")
    let withoutLead = stripLead(words).joined(separator: " ")
    if let exact = labels.firstIndex(where: {
      let label = $0.joined(separator: " ")
      return !label.isEmpty && (label == phrase || label == withoutLead)
    }) {
      return [exact]
    }

    if var numbers = numbers(in: words) {
      let count = question.options.count
      numbers = numbers.map { $0 == -1 ? count : $0 }
      let inRange = numbers.allSatisfy { (1...count).contains($0) }
      guard inRange, question.multiSelect || numbers.count == 1 else { return [] }
      var seen = Set<Int>()
      return numbers.map { $0 - 1 }.filter { seen.insert($0).inserted }
    }

    // A run of one label's words, said alone: "postgres" for "Use Postgres (recommended)".
    let run = stripLead(words)
    guard run.joined().count >= 3 else { return nil }
    let holders = labels.indices.filter { contains(labels[$0], run) }
    return holders.count == 1 ? holders : nil
  }

  // MARK: - Numbers

  private static let cardinals: [String: Int] = [
    "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
    "nine": 9, "ten": 10,
    "un": 1, "une": 1, "deux": 2, "trois": 3, "quatre": 4, "cinq": 5, "sept": 7,
    "huit": 8, "neuf": 9, "dix": 10,
  ]

  private static let ordinals: [String: Int] = [
    "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7,
    "eighth": 8, "ninth": 9, "tenth": 10, "last": -1,
    "premier": 1, "premiere": 1, "deuxieme": 2, "seconde": 2, "troisieme": 3,
    "quatrieme": 4, "cinquieme": 5, "sixieme": 6, "septieme": 7, "huitieme": 8,
    "neuvieme": 9, "dixieme": 10, "dernier": -1, "derniere": -1,
  ]

  /// Words that may lead a number: "option two", "number 2", "choix trois".
  private static let leads: Set<String> = [
    "option", "number", "choice", "answer", "pick", "choose", "numero", "choix", "reponse",
    "prends", "choisis",
  ]

  /// Words dropped around what is said: articles, "please", the "one" of "the second one".
  private static let articles: Set<String> = ["the", "a", "la", "le", "l"]
  private static let politeness: Set<String> = [
    "please", "thanks", "thank", "you", "svp", "stp", "merci", "plait", "s", "il", "te", "vous",
  ]
  private static let joiners: Set<String> = ["and", "et", "plus", "also", "aussi"]

  /// The numbers `words` say and nothing else; nil when they say anything else.
  private static func numbers(in words: [String]) -> [Int]? {
    var found: [Int] = []
    var index = 0
    var sawNumber = false
    while index < words.count {
      let word = words[index]
      if leads.contains(word) || articles.contains(word) || joiners.contains(word) {
        index += 1
        continue
      }
      if word == "one" || word == "option", sawNumber, index == words.count - 1 { break }
      if let value = number(word) {
        found.append(value)
        sawNumber = true
        // "the second one", "la deuxième option"
        if index + 1 < words.count, ["one", "option", "choice"].contains(words[index + 1]),
          ordinals[word] != nil || index + 2 == words.count
        {
          index += 2
          continue
        }
        index += 1
        continue
      }
      return nil
    }
    return found.isEmpty ? nil : found
  }

  private static func number(_ word: String) -> Int? {
    if let value = Int(word) { return value }
    if let value = cardinals[word] { return value }
    if let value = ordinals[word] { return value }
    // "2nd", "3rd", "1st", "4th", "1er", "1re", "2e", "2eme"
    let digits = word.prefix { $0.isNumber }
    guard !digits.isEmpty, let value = Int(digits) else { return nil }
    let suffix = word.dropFirst(digits.count)
    return ["st", "nd", "rd", "th", "er", "re", "e", "eme", "ere"].contains(String(suffix))
      ? value : nil
  }

  /// `words` without politeness at either end.
  private static func stripped(_ words: [String]) -> [String] {
    var words = words
    while let last = words.last, politeness.contains(last) { words.removeLast() }
    while let first = words.first, ["please", "uh", "um", "euh"].contains(first) {
      words.removeFirst()
    }
    return words
  }

  /// `words` without a leading article or "option".
  private static func stripLead(_ words: [String]) -> [String] {
    var words = words
    while let first = words.first, articles.contains(first) || leads.contains(first) {
      words.removeFirst()
    }
    return words
  }

  private static func contains(_ label: [String], _ run: [String]) -> Bool {
    guard !run.isEmpty, run.count <= label.count else { return false }
    return (0...(label.count - run.count)).contains { Array(label[$0..<($0 + run.count)]) == run }
  }
}

/// What spoken words do to a permission prompt: they can deny it, and nothing else (docs/voice.md,
/// "Permission prompts take "deny" only"). Allow, always allow, Trust and plan approval stay
/// clicks or keys, so no late recognition or stray Return runs a tool.
public enum VoiceDeny {
  /// The whole utterance must be one of these, politeness and filler aside: "no, deny it" is,
  /// "don't deny it" is not, and neither is anything with "allow" in it but "don't allow".
  static let phrases: Set<String> = [
    "deny", "deny it", "deny that", "deny this", "deny the request", "denied",
    "no", "nope", "no way", "no thanks", "no deny", "no deny it",
    "refuse", "refuse it", "refuse that", "reject", "reject it", "reject that", "decline",
    "dont", "dont allow", "dont allow it", "do not allow", "do not allow it", "dont do it",
    "do not", "stop", "cancel",
    "non", "refuser", "refuse ca", "rejeter", "rejette", "non merci", "non refuse",
    "ne pas autoriser", "pas autorise", "interdire", "annuler", "non non",
  ]

  public static func isDeny(_ words: String) -> Bool {
    var spoken = SpokenWords.words(words)
    let padding: Set<String> = [
      "please", "thanks", "thank", "you", "uh", "um", "euh", "svp", "stp", "merci", "ok", "okay",
    ]
    while let first = spoken.first, padding.contains(first) { spoken.removeFirst() }
    while let last = spoken.last, padding.contains(last) { spoken.removeLast() }
    return phrases.contains(spoken.joined(separator: " "))
  }
}

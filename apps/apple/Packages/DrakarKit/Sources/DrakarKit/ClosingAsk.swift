import Foundation

/// The text a turn ended on: its last assistant message's text blocks, joined.
public struct ClosingText: Sendable, Equatable {
  /// `message.id` of that assistant message: what a dismissal remembers.
  public var messageID: String
  public var text: String

  public init(messageID: String, text: String) {
    self.messageID = messageID
    self.text = text
  }
}

/// What a turn ended on, when it wants the person: a question ("Want me to build it that
/// way?") or an offer ("Say the word and I'll add it").
///
/// A model often asks for a go-ahead in prose rather than through `AskUserQuestion`, and
/// such a turn waits for the person as surely as a permission request does. Rules, not a
/// model: Drakar makes no outgoing connection. Measured on a hundred labelled endings
/// (`closing-endings.jsonl`): most asks explain themselves after the question, so any
/// question in the closing paragraphs counts, the last one shown.
public struct ClosingAsk: Codable, Sendable, Hashable {
  public enum Kind: String, Codable, Sendable {
    case question, offer
  }

  public var kind: Kind
  /// The sentence a row and a notification show.
  public var text: String
  /// A bare "Yes" answers it ("Does this section look right?"): the only question in the
  /// closing paragraphs, neither a choice nor followed by an open one.
  public var isYesOrNo: Bool

  public init(kind: Kind, text: String, isYesOrNo: Bool = false) {
    self.kind = kind
    self.text = text
    self.isYesOrNo = isYesOrNo
  }

  /// Asks without a question mark, at the start of a sentence, folded.
  public static let asks = [
    "want me to", "should i ", "shall i ", "would you like", "do you want",
    "ready to proceed", "go ahead with", "which one do you", "which option do you",
    "which approach do you",
  ]
  /// The person is asked to act, anywhere in a sentence, folded. A go-ahead asked for
  /// without a question ("If you're good with that, I'll start on step 1.") waits as surely.
  public static let requests = [
    "tell me when", ", tell me,", "your go-ahead", "needs your ok", "if you're good with",
    "if that works for you", "once you confirm",
  ]
  /// Sign-offs: never a question, even with a question mark.
  public static let signOffs = ["let me know if", "feel free to", "happy to"]
  /// Offers without asking, anywhere in a sentence, folded.
  public static let offers = [
    "let me know if", "feel free to", "if you want", "if you'd like", "if you like", "say the word",
    "say if you want", "happy to",
  ]
  /// How a question a bare "Yes" answers opens, folded.
  public static let yesOrNoOpenings = [
    "should ", "shall ", "want me to", "do ", "does ", "is ", "are ", "would ", "can i ",
    "may i ", "ok to", "okay to", "ready to",
  ]
  /// Tags that make a sentence one, folded: "Sound good?".
  public static let yesOrNoTags = [
    "sound good?", "look good?", "look right?", "make sense?", " ok?", " okay?",
  ]
  /// What a row and a notification show at most.
  public static let maxLength = 140

  public static func detect(_ text: String) -> ClosingAsk? {
    let sentences = paragraphs(of: stripped(text)).suffix(2).flatMap(sentences(of:))
    let questions = sentences.filter(isQuestion)
    if let sentence = questions.last {
      return ClosingAsk(
        kind: .question, text: shortened(sentence),
        isYesOrNo: questions.count == 1 && isYesOrNo(sentence))
    }
    if let sentence = sentences.last(where: isOffer) {
      return ClosingAsk(kind: .offer, text: shortened(sentence))
    }
    return nil
  }

  /// The closing paragraphs an ask is read from, as written: what to quote the question as,
  /// its code and its reasons kept, where `text` is shortened for a row.
  public static func askingParagraphs(of text: String) -> String {
    // A blank line inside a fence is the code's own, not the end of a paragraph: the code a
    // question is followed by would otherwise count as two, and push the question out.
    var paragraphs: [[Substring]] = [[]]
    var isInFence = false
    let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
      .split(separator: "\n", omittingEmptySubsequences: false)
    for line in lines {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { isInFence.toggle() }
      if trimmed.isEmpty, !isInFence {
        paragraphs.append([])
      } else {
        paragraphs[paragraphs.count - 1].append(line)
      }
    }
    return
      paragraphs
      .map { $0.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }.suffix(2).joined(separator: "\n\n")
  }

  /// Code, quotes and links taken out: a `?` in a regex, a URL or a quoted message is not
  /// the model asking.
  static func stripped(_ text: String) -> String {
    var text = text.replacingOccurrences(of: "\r\n", with: "\n")
    // An unclosed fence runs to the end: a reply cut off mid-block is code from there on.
    text = text.replacing(#/(?:```|~~~)[\s\S]*?(?:```|~~~|\z)/#, with: "\n\n")
    text = text.split(separator: "\n", omittingEmptySubsequences: false)
      .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(">") }
      .joined(separator: "\n")
    text = text.replacing(#/`[^`\n]*`/#, with: "")
    return text.replacing(#/https?://\S+/#, with: "")
  }

  static func paragraphs(of text: String) -> [String] {
    text.split(separator: #/\n[ \t]*\n/#)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }

  /// Every line break ends a sentence, and so does `.`, `?`, `!` (or their full-width
  /// forms) before a space or the end of the line, closing quotes and emphasis included.
  static func sentences(of paragraph: String) -> [String] {
    var sentences: [String] = []
    func add(_ raw: String) {
      let sentence = raw.trimmingCharacters(in: decoration)
      if !sentence.isEmpty { sentences.append(sentence) }
    }
    for line in paragraph.split(separator: "\n") {
      let characters = Array(line)
      var current = ""
      var index = 0
      while index < characters.count {
        let character = characters[index]
        current.append(character)
        index += 1
        guard ".?!？！。".contains(character) else { continue }
        var next = index
        while next < characters.count, closers.contains(characters[next]) { next += 1 }
        if next == characters.count || characters[next].isWhitespace {
          current.append(contentsOf: characters[index..<next])
          index = next
          add(current)
          current = ""
        }
      }
      add(current)
    }
    return sentences
  }

  static let closers: Set<Character> = ["\"", "”", "'", "’", ")", "]", "*", "_"]

  /// Markdown emphasis, headings, list bullets and brackets around a sentence.
  static let decoration = CharacterSet.whitespacesAndNewlines.union(
    CharacterSet(charactersIn: "*_#-()[]\"“”"))

  static func isQuestion(_ sentence: String) -> Bool {
    let folded = folded(sentence)
    if signOffs.contains(where: folded.hasPrefix) { return false }
    if let last = sentence.last, last == "?" || last == "？" { return true }
    return asks.contains(where: folded.hasPrefix) || requests.contains(where: folded.contains)
  }

  /// A choice ("…, or remove it first?") or a second, open question ("…, and which approach
  /// should we use?") needs words; after a semicolon, the clause that asks is the last.
  static func isYesOrNo(_ sentence: String) -> Bool {
    let folded = folded(sentence)
    if folded.contains(" or ")
      || folded.contains(#/,\s*(and\s+)?(which|what|how|where|when|who|why)\b/#)
    {
      return false
    }
    let clause = folded.split(separator: ";").last?.trimmingCharacters(in: .whitespaces) ?? folded
    return yesOrNoOpenings.contains(where: clause.hasPrefix)
      || yesOrNoTags.contains(where: folded.hasSuffix)
  }

  static func isOffer(_ sentence: String) -> Bool {
    let folded = folded(sentence)
    return offers.contains(where: folded.contains)
  }

  /// Lowercased, with typographic apostrophes straight: models write "I’d" as often as "I'd".
  static func folded(_ sentence: String) -> String {
    sentence.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
  }

  static func shortened(_ sentence: String) -> String {
    let words = sentence.split(whereSeparator: \.isWhitespace)
    let collapsed = words.joined(separator: " ")
    guard collapsed.count > maxLength else { return collapsed }
    var shown = ""
    for word in words {
      let next = shown.isEmpty ? String(word) : shown + " " + word
      if next.count > maxLength - 1 { break }
      shown = next
    }
    return shown + "…"
  }
}

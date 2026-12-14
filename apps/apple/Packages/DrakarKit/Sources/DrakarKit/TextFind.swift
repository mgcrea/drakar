import Foundation

/// What ⌘F looks for, in the editor and in the transcript alike, as VS Code's find widget
/// does: the text, case ignored unless Match Case is on, optionally only as a whole word, and
/// optionally as a regular expression whose `^` and `$` stand at each line. Ranges are UTF-16
/// offsets, as `NSString` and the text views count.
public struct TextFind: Sendable, Equatable {
  public struct Options: Sendable, Equatable, Hashable {
    public var matchCase: Bool
    public var wholeWord: Bool
    public var regex: Bool

    public init(matchCase: Bool = false, wholeWord: Bool = false, regex: Bool = false) {
      self.matchCase = matchCase
      self.wholeWord = wholeWord
      self.regex = regex
    }
  }

  public enum Failure: Error, Equatable, Sendable {
    /// The regular expression does not compile; what ICU said of it.
    case badPattern(String)
  }

  public var text: String
  public var options: Options

  /// Past this many the search stops, and the count reads "20000+": a list for reading.
  public static let limit = 20_000

  public init(_ text: String, options: Options = Options()) {
    self.text = text
    self.options = options
  }

  public var isEmpty: Bool { text.isEmpty }

  /// The expression the query stands for, or why it is not one.
  public func expression() -> Result<NSRegularExpression, Failure> {
    var pattern = options.regex ? text : NSRegularExpression.escapedPattern(for: text)
    if options.wholeWord {
      // Not `\b`: a query that starts or ends with punctuation (`foo(`) has no word boundary
      // there, and would never match. A word character is a letter, a digit or `_`, as in
      // VS Code's default word separators.
      pattern = "(?<![\\p{L}\\p{N}_])(?:\(pattern))(?![\\p{L}\\p{N}_])"
    }
    var flags: NSRegularExpression.Options = [.anchorsMatchLines]
    if !options.matchCase { flags.insert(.caseInsensitive) }
    do {
      return .success(try NSRegularExpression(pattern: pattern, options: flags))
    } catch {
      return .failure(.badPattern(Self.describe(error)))
    }
  }

  /// Every match in `string`, in order, at most `limit`. Empty matches (`^`, `a*`) are left
  /// out: nothing to show or step to.
  public func matches(in string: String, limit: Int = TextFind.limit) -> Result<
    [NSRange], Failure
  > {
    guard !text.isEmpty else { return .success([]) }
    return expression().map { Self.matches(of: $0, in: string, limit: limit) }
  }

  static func matches(of expression: NSRegularExpression, in string: String, limit: Int)
    -> [NSRange]
  {
    guard limit > 0 else { return [] }
    var found: [NSRange] = []
    let whole = NSRange(location: 0, length: (string as NSString).length)
    expression.enumerateMatches(in: string, options: [], range: whole) { result, _, stop in
      guard let range = result?.range, range.length > 0 else { return }
      found.append(range)
      if found.count >= limit { stop.pointee = true }
    }
    return found
  }

  /// What `range`, a match, becomes: `template` as written, or with `$1` and `$&` (`$0`)
  /// filled in from the match when the query is a regular expression. Nil when `range` is no
  /// longer a match, the text having changed under it.
  public func replacement(at range: NSRange, in string: String, template: String) -> String? {
    guard range.location >= 0, NSMaxRange(range) <= (string as NSString).length,
      case .success(let expression) = expression(),
      let result = expression.firstMatch(
        in: string, options: [.withTransparentBounds, .withoutAnchoringBounds], range: range),
      result.range == range
    else { return nil }
    return expression.replacementString(
      for: result, in: string, offset: 0, template: Self.template(template, regex: options.regex))
  }

  /// Every match and what it becomes, last first, so that applying them in order leaves the
  /// earlier ranges where they were.
  public func replacements(in string: String, template: String) -> Result<
    [(range: NSRange, text: String)], Failure
  > {
    guard !text.isEmpty else { return .success([]) }
    return expression().map { expression in
      let template = Self.template(template, regex: options.regex)
      var edits: [(range: NSRange, text: String)] = []
      let whole = NSRange(location: 0, length: (string as NSString).length)
      expression.enumerateMatches(in: string, options: [], range: whole) { result, _, _ in
        guard let result, result.range.length > 0 else { return }
        edits.append(
          (
            result.range,
            expression.replacementString(for: result, in: string, offset: 0, template: template)
          ))
      }
      return edits.reversed()
    }
  }

  /// VS Code's `$&` is ICU's `$0`; outside a regular expression the template is literal.
  static func template(_ template: String, regex: Bool) -> String {
    guard regex else { return NSRegularExpression.escapedTemplate(for: template) }
    return template.replacingOccurrences(of: "$&", with: "$0")
  }

  /// The match to show first: the first one starting at or after `location`, wrapping round
  /// to the first. Nil without matches.
  public static func index(in matches: [NSRange], atOrAfter location: Int) -> Int? {
    guard !matches.isEmpty else { return nil }
    return matches.firstIndex { $0.location >= location } ?? 0
  }

  /// The match after (or before) `index`, wrapping round at either end.
  public static func step(_ index: Int?, count: Int, forward: Bool) -> Int? {
    guard count > 0 else { return nil }
    guard let index else { return forward ? 0 : count - 1 }
    return (index + (forward ? 1 : count - 1)) % count
  }

  /// "3 of 12", "No results", or "?" of a count that reached the limit, as VS Code says it.
  public static func countLabel(current: Int?, count: Int, limit: Int = TextFind.limit)
    -> String
  {
    guard count > 0 else { return String(localized: "No results") }
    let total = count >= limit ? "\(limit)+" : "\(count)"
    guard let current else { return String(localized: "\(total) results") }
    return String(localized: "\(current + 1) of \(total)")
  }

  /// ICU's complaint, without Foundation's wrapping around it.
  private static func describe(_ error: Error) -> String {
    let nsError = error as NSError
    if let pattern = nsError.userInfo["NSInvalidValue"] as? String {
      return String(localized: "Invalid regular expression: \(pattern)")
    }
    return nsError.localizedDescription
  }
}

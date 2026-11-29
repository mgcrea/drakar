import Foundation
import Testing

@testable import DrakarKit

@Suite("Find in text")
struct TextFindTests {
  private func found(
    _ query: String, in text: String, _ options: TextFind.Options = .init()
  ) -> [String] {
    guard case .success(let ranges) = TextFind(query, options: options).matches(in: text) else {
      return ["<failed>"]
    }
    return ranges.map { (text as NSString).substring(with: $0) }
  }

  @Test func ignoresCaseUnlessAsked() {
    #expect(found("foo", in: "Foo foo FOO") == ["Foo", "foo", "FOO"])
    #expect(found("foo", in: "Foo foo FOO", .init(matchCase: true)) == ["foo"])
  }

  @Test func plainTextIsNotAPattern() {
    #expect(found("a.c", in: "abc a.c") == ["a.c"])
    #expect(found("(x)", in: "f(x) (x)") == ["(x)", "(x)"])
  }

  @Test func wholeWordStopsAtLettersDigitsAndUnderscores() {
    let text = "foo food _foo foo_ é foo2 (foo) fooé"
    #expect(found("foo", in: text, .init(wholeWord: true)).count == 2)
    #expect(found("café", in: "café cafés", .init(wholeWord: true)) == ["café"])
  }

  @Test func wholeWordAcceptsQueriesEndingInPunctuation() {
    #expect(found("foo(", in: "foo( xfoo(", .init(wholeWord: true)) == ["foo("])
  }

  @Test func regularExpressionsAnchorAtEachLine() {
    #expect(found("^b\\w+", in: "abc\nbar\nbaz", .init(regex: true)) == ["bar", "baz"])
    #expect(found("o$", in: "foo\nboo\nbox", .init(regex: true)).count == 2)
  }

  @Test func regularExpressionsSpanLines() {
    #expect(found("a\\nb", in: "a\nb", .init(regex: true)) == ["a\nb"])
  }

  @Test func emptyMatchesAreLeftOut() {
    #expect(found("x*", in: "axxb", .init(regex: true)) == ["xx"])
    #expect(found("^", in: "a\nb", .init(regex: true)).isEmpty)
  }

  @Test func aBadPatternSaysSo() {
    let result = TextFind("(", options: .init(regex: true)).matches(in: "(")
    guard case .failure(.badPattern) = result else {
      Issue.record("expected a bad pattern, got \(result)")
      return
    }
  }

  @Test func countsInUTF16() {
    guard case .success(let ranges) = TextFind("b").matches(in: "😀b") else {
      Issue.record("no match")
      return
    }
    #expect(ranges == [NSRange(location: 2, length: 1)])
  }

  @Test func stopsAtTheLimit() {
    guard case .success(let ranges) = TextFind("a").matches(in: "aaaaa", limit: 3) else {
      Issue.record("no match")
      return
    }
    #expect(ranges.count == 3)
  }

  @Test func replacementIsLiteralOutsideRegularExpressions() {
    let find = TextFind("a")
    #expect(
      find.replacement(at: NSRange(location: 1, length: 1), in: "bab", template: "$1\\") == "$1\\")
  }

  @Test func replacementFillsInGroups() {
    let find = TextFind("(\\w+)@(\\w+)", options: .init(regex: true))
    let text = "mail bob@host now"
    let range = NSRange(location: 5, length: 8)
    #expect(find.replacement(at: range, in: text, template: "$2 for $1") == "host for bob")
    #expect(find.replacement(at: range, in: text, template: "<$&>") == "<bob@host>")
  }

  @Test func replacementRefusesARangeNoLongerMatching() {
    #expect(
      TextFind("abc").replacement(at: NSRange(location: 0, length: 3), in: "abd", template: "x")
        == nil)
  }

  @Test func replacementsComeLastFirst() {
    let text = "a1 a22 a333"
    guard
      case .success(let edits) = TextFind("a(\\d+)", options: .init(regex: true))
        .replacements(in: text, template: "[$1]")
    else {
      Issue.record("no edits")
      return
    }
    #expect(edits.map(\.text) == ["[333]", "[22]", "[1]"])
    let result = NSMutableString(string: text)
    for edit in edits { result.replaceCharacters(in: edit.range, with: edit.text) }
    #expect(result as String == "[1] [22] [333]")
  }

  @Test func firstShownIsAtOrAfterTheCursorWrapping() {
    let matches = [NSRange(location: 2, length: 1), NSRange(location: 8, length: 1)]
    #expect(TextFind.index(in: matches, atOrAfter: 0) == 0)
    #expect(TextFind.index(in: matches, atOrAfter: 3) == 1)
    #expect(TextFind.index(in: matches, atOrAfter: 9) == 0)
    #expect(TextFind.index(in: [], atOrAfter: 0) == nil)
  }

  @Test func stepsWrapRound() {
    #expect(TextFind.step(2, count: 3, forward: true) == 0)
    #expect(TextFind.step(0, count: 3, forward: false) == 2)
    #expect(TextFind.step(nil, count: 3, forward: false) == 2)
    #expect(TextFind.step(nil, count: 0, forward: true) == nil)
  }

  @Test func countLabel() {
    #expect(TextFind.countLabel(current: nil, count: 0) == "No results")
    #expect(TextFind.countLabel(current: 2, count: 12) == "3 of 12")
    #expect(TextFind.countLabel(current: 0, count: 5, limit: 5) == "1 of 5+")
  }
}

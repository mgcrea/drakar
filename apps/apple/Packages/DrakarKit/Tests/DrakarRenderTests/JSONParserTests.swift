import Foundation
import Testing

@testable import DrakarRender

/// `JSONValue.parse` reads bytes directly; `JSONDecoder` is the reference it must agree with,
/// on what it accepts and what it refuses.
@Suite("JSON parser")
struct JSONParserTests {
  private func reference(_ text: String) -> JSONValue? {
    try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
  }

  private func parsed(_ text: String) -> JSONValue? {
    try? JSONValue.parse(Data(text.utf8))
  }

  /// Bit for bit, so `-0` and `0` are told apart where `==` would not.
  private func same(_ lhs: JSONValue?, _ rhs: JSONValue?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): return true
    case (.number(let a)?, .number(let b)?): return a.bitPattern == b.bitPattern
    case (.array(let a)?, .array(let b)?):
      return a.count == b.count && zip(a, b).allSatisfy { same($0, $1) }
    case (.object(let a)?, .object(let b)?):
      return a.count == b.count && a.allSatisfy { key, value in same(value, b[key]) }
    default: return lhs == rhs
    }
  }

  @Test(arguments: [
    #"{"type":"assistant","message":{"content":[{"type":"text","text":"hi"}],"stop_reason":null}}"#,
    #"  {"a" : [1, 2.5, -3, 0, -0, 1e3, 1E-2, 2.5e+10, 123456789012345, 1234567890123456789]}  "#,
    #"{"big":12345678901234567890123,"small":0.000000000000001,"neg":-12.75}"#,
    #"{"s":"tab\tnew\nquote\"slash\/back\\uni\u00e9\u4E2D emoji\ud83d\ude00 bell\u0007 nul\u0000"}"#,
    #"{"plain":"é中😀 raw utf8","empty":"","k":true,"f":false,"n":null}"#,
    #"[]"#, #"{}"#, #"[[[]]]"#, "[1,]", #"{"a":1,}"#, "[1 , ]", #"[{"a":[1,],},]"#,
    #"[{}, {"a": {}}]"#,
    #""just a string""#, "42", "true", "null", "-0.0",
    #"{"dup":1,"dup":2}"#,
    "\u{FEFF}{\"bom\":1}",
    // Refused alike.
    "", " ", "{", "}", "[,]", "{,}", "[1,,]", "[,1]", "[01]", "[-]", "[1.]", "[.5]", "[1e]", "[+1]",
    "[1e400]", "[-1e400]", "[NaN]", "[Infinity]", "tru", "nul", "[true false]",
    #"{"a" 1}"#, #"{a:1}"#, #"{"a":1} x"#, "[\"a\u{01}b\"]", #"["\x"]"#, #"["\u12"]"#,
    #"["\ud83d"]"#, #"["\ude00"]"#, #"["\ud83d\u0041"]"#, #"["unterminated]"#, "// c\n{}",
    "{'a':1}",
  ])
  func agreesWithJSONDecoder(_ text: String) {
    let expected = reference(text)
    let actual = parsed(text)
    #expect(
      same(actual, expected),
      "\(String(reflecting: text)): \(String(describing: actual)) vs \(String(describing: expected))"
    )
  }

  @Test func refusesInvalidUTF8() {
    var bytes = Data(#"{"a":""#.utf8)
    bytes.append(contentsOf: [0xC3, 0x28])
    bytes.append(contentsOf: Data(#""}"#.utf8))
    #expect(throws: (any Error).self) { try JSONValue.parse(bytes) }
    #expect(throws: (any Error).self) { try JSONDecoder().decode(JSONValue.self, from: bytes) }
  }

  @Test func refusesNestingPastTheLimitWithoutCrashing() {
    let deep = String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000)
    #expect(throws: (any Error).self) { try JSONValue.parse(Data(deep.utf8)) }
    let limit = JSONParser.maxDepth
    let fine = String(repeating: "[", count: limit) + String(repeating: "]", count: limit)
    #expect((try? JSONValue.parse(Data(fine.utf8))) != nil)
    let over = "[" + fine + "]"
    #expect(throws: (any Error).self) { try JSONValue.parse(Data(over.utf8)) }
  }

  @Test func roundTripsThroughLine() throws {
    let text = #"{"limit":5,"nested":{"list":[1,"two",null,false]},"ratio":0.25}"#
    let value = try JSONValue.parse(Data(text.utf8))
    #expect(try JSONValue.parse(value.line()) == value)
  }

  /// Every line of every `.jsonl` under `DRAKAR_JSON_CORPUS` (a `~/.claude/projects`, say)
  /// read both ways: what real agents wrote, which no list above can cover. Opt-in, as it
  /// reads the Mac's own transcripts.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["DRAKAR_JSON_CORPUS"] != nil))
  func agreesOnARealCorpus() throws {
    let root = URL(
      filePath: ProcessInfo.processInfo.environment["DRAKAR_JSON_CORPUS"]!,
      directoryHint: .isDirectory)
    let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
      .compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }
    var lines = 0
    var mismatches = 0
    for file in files {
      let data = try Data(contentsOf: file, options: .alwaysMapped)
      for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
        let line = Data(line)
        lines += 1
        let expected = try? JSONDecoder().decode(JSONValue.self, from: line)
        let actual = try? JSONValue.parse(line)
        if !same(actual, expected) {
          mismatches += 1
          if mismatches <= 5 {
            Issue.record("\(file.lastPathComponent): \(line.count) bytes differ")
          }
        }
      }
    }
    print("BENCH json corpus: \(files.count) files, \(lines) lines, \(mismatches) differ")
    #expect(mismatches == 0)
  }

  /// Not a test: what one 2 KB assistant line costs each way, `DRAKAR_BENCH=1 swift test -c
  /// release --filter JSONParserTests`.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["DRAKAR_BENCH"] != nil))
  func speed() throws {
    let text = String(repeating: "All work and no play makes Jack a dull boy. ", count: 12)
    let line = Data(
      #"{"type":"assistant","message":{"id":"m-1","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"\#(text)"},{"type":"tool_use","id":"t","name":"Bash","input":{"command":"ls -la","timeout":120000}}],"stop_reason":null,"usage":{"input_tokens":12,"output_tokens":345,"cache_read_input_tokens":67890}},"parent_tool_use_id":null,"session_id":"s-long"}"#
        .utf8)
    let count = 20_000
    let clock = ContinuousClock()
    let old = clock.measure {
      for _ in 0..<count { _ = try? JSONDecoder().decode(JSONValue.self, from: line) }
    }
    let new = clock.measure {
      for _ in 0..<count { _ = try? JSONValue.parse(line) }
    }
    print("BENCH json: \(count) lines, JSONDecoder \(old), direct \(new)")
  }
}

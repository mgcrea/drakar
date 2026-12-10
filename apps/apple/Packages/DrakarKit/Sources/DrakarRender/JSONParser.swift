import Foundation

/// Reads JSON bytes straight into a `JSONValue`.
///
/// `JSONDecoder` reaches a `JSONValue` by trying each case in turn, and every case that does
/// not match throws a `DecodingError` it then discards: an object costs four throws, an array
/// three, a string two, at every level of every line. Every line Drakar reads (a live stream,
/// a host log replayed after a relaunch, a transcript loaded from disk, the sidebar's scans)
/// goes through here, so the parse is a plain recursive descent over the bytes instead.
///
/// It accepts what `JSONDecoder` accepts and refuses what it refuses: RFC 8259 (no comments,
/// no leading zeros, no control characters inside a string, no lone surrogate, valid UTF-8)
/// with Foundation's two leniencies, a trailing comma before `]` or `}`, and a repeated key
/// keeping its first value.
struct JSONParser {
  struct Failure: Error, CustomStringConvertible {
    let offset: Int
    let reason: String
    var description: String { "JSON: \(reason) at byte \(offset)" }
  }

  /// Deeper than any line the agents write. Each level is a recursion, and lines are parsed
  /// on the cooperative pool's threads, whose stacks are small: a Debug build overflowed
  /// one at a few hundred levels.
  static let maxDepth = 128

  private let bytes: UnsafeBufferPointer<UInt8>
  private var index = 0
  private var depth = 0
  /// Reused for strings that hold an escape.
  private var scratch: [UInt8] = []

  private init(_ bytes: UnsafeBufferPointer<UInt8>) {
    self.bytes = bytes
  }

  static func parse(_ data: Data) throws -> JSONValue {
    try data.withUnsafeBytes { raw in
      var parser = JSONParser(raw.bindMemory(to: UInt8.self))
      // A UTF-8 byte order mark, which Foundation skips too.
      if parser.bytes.count >= 3, parser.bytes[0] == 0xEF, parser.bytes[1] == 0xBB,
        parser.bytes[2] == 0xBF
      {
        parser.index = 3
      }
      parser.skipWhitespace()
      let value = try parser.value()
      parser.skipWhitespace()
      guard parser.index == parser.bytes.count else {
        throw parser.failure("unexpected data after the value")
      }
      return value
    }
  }

  // MARK: - Values

  private mutating func value() throws -> JSONValue {
    guard index < bytes.count else { throw failure("unexpected end") }
    switch bytes[index] {
    case UInt8(ascii: "{"): return try object()
    case UInt8(ascii: "["): return try array()
    case UInt8(ascii: "\""): return .string(try string())
    case UInt8(ascii: "t"):
      try literal("true")
      return .bool(true)
    case UInt8(ascii: "f"):
      try literal("false")
      return .bool(false)
    case UInt8(ascii: "n"):
      try literal("null")
      return .null
    case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return .number(try number())
    default: throw failure("unexpected character")
    }
  }

  private mutating func object() throws -> JSONValue {
    try enter()
    defer { depth -= 1 }
    index += 1
    var object: [String: JSONValue] = [:]
    skipWhitespace()
    if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
      index += 1
      return .object(object)
    }
    while true {
      skipWhitespace()
      // A trailing comma, which Foundation lets through.
      if index < bytes.count, bytes[index] == UInt8(ascii: "}"), !object.isEmpty {
        index += 1
        return .object(object)
      }
      guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else {
        throw failure("expected a key")
      }
      let key = try string()
      skipWhitespace()
      try expect(UInt8(ascii: ":"))
      skipWhitespace()
      let member = try value()
      if object[key] == nil { object[key] = member }
      skipWhitespace()
      guard index < bytes.count else { throw failure("unexpected end in an object") }
      let next = bytes[index]
      index += 1
      if next == UInt8(ascii: ",") { continue }
      if next == UInt8(ascii: "}") { return .object(object) }
      throw failure("expected , or }")
    }
  }

  private mutating func array() throws -> JSONValue {
    try enter()
    defer { depth -= 1 }
    index += 1
    var array: [JSONValue] = []
    skipWhitespace()
    if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
      index += 1
      return .array(array)
    }
    while true {
      skipWhitespace()
      if index < bytes.count, bytes[index] == UInt8(ascii: "]"), !array.isEmpty {
        index += 1
        return .array(array)
      }
      array.append(try value())
      skipWhitespace()
      guard index < bytes.count else { throw failure("unexpected end in an array") }
      let next = bytes[index]
      index += 1
      if next == UInt8(ascii: ",") { continue }
      if next == UInt8(ascii: "]") { return .array(array) }
      throw failure("expected , or ]")
    }
  }

  // MARK: - Strings

  /// At the opening quote; ends past the closing one.
  private mutating func string() throws -> String {
    index += 1
    let start = index
    // The common case: no escape, so the bytes between the quotes are the string.
    while index < bytes.count {
      let byte = bytes[index]
      if byte == UInt8(ascii: "\"") {
        let text = try decoded(UnsafeBufferPointer(rebasing: bytes[start..<index]), at: start)
        index += 1
        return text
      }
      if byte == UInt8(ascii: "\\") { break }
      if byte < 0x20 { throw failure("control character in a string") }
      index += 1
    }
    guard index < bytes.count else { throw failure("unterminated string") }
    return try escapedString(from: start)
  }

  /// The slow path, from the string's first byte, `index` at its first backslash.
  private mutating func escapedString(from start: Int) throws -> String {
    scratch.removeAll(keepingCapacity: true)
    scratch.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[start..<index]))
    while index < bytes.count {
      let byte = bytes[index]
      if byte == UInt8(ascii: "\"") {
        index += 1
        return try scratch.withUnsafeBufferPointer { try decoded($0, at: start) }
      }
      if byte < 0x20 { throw failure("control character in a string") }
      guard byte == UInt8(ascii: "\\") else {
        scratch.append(byte)
        index += 1
        continue
      }
      index += 1
      guard index < bytes.count else { break }
      let escape = bytes[index]
      index += 1
      switch escape {
      case UInt8(ascii: "\""): scratch.append(UInt8(ascii: "\""))
      case UInt8(ascii: "\\"): scratch.append(UInt8(ascii: "\\"))
      case UInt8(ascii: "/"): scratch.append(UInt8(ascii: "/"))
      case UInt8(ascii: "b"): scratch.append(0x08)
      case UInt8(ascii: "f"): scratch.append(0x0C)
      case UInt8(ascii: "n"): scratch.append(0x0A)
      case UInt8(ascii: "r"): scratch.append(0x0D)
      case UInt8(ascii: "t"): scratch.append(0x09)
      case UInt8(ascii: "u"): try unicodeEscape()
      default: throw failure("invalid escape")
      }
    }
    throw failure("unterminated string")
  }

  /// Past `\u`: four hex digits, and for a high surrogate the `\uXXXX` of its low half.
  private mutating func unicodeEscape() throws {
    let unit = try hex4()
    let scalar: Unicode.Scalar?
    switch unit {
    case 0xD800...0xDBFF:
      guard index + 1 < bytes.count, bytes[index] == UInt8(ascii: "\\"),
        bytes[index + 1] == UInt8(ascii: "u")
      else { throw failure("lone high surrogate") }
      index += 2
      let low = try hex4()
      guard (0xDC00...0xDFFF).contains(low) else { throw failure("lone high surrogate") }
      scalar = Unicode.Scalar(0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00))
    case 0xDC00...0xDFFF:
      throw failure("lone low surrogate")
    default:
      scalar = Unicode.Scalar(unit)
    }
    guard let scalar else { throw failure("invalid unicode escape") }
    scratch.append(contentsOf: UTF8.encode(scalar)!)
  }

  private mutating func hex4() throws -> UInt32 {
    guard index + 4 <= bytes.count else { throw failure("short unicode escape") }
    var value: UInt32 = 0
    for _ in 0..<4 {
      let byte = bytes[index]
      let digit: UInt8
      switch byte {
      case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - UInt8(ascii: "0")
      case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - UInt8(ascii: "a") + 10
      case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = byte - UInt8(ascii: "A") + 10
      default: throw failure("invalid unicode escape")
      }
      value = value << 4 | UInt32(digit)
      index += 1
    }
    return value
  }

  private func decoded(_ utf8: UnsafeBufferPointer<UInt8>, at offset: Int) throws -> String {
    guard let text = String(validating: utf8, as: UTF8.self) else {
      throw failure("invalid UTF-8", at: offset)
    }
    return text
  }

  // MARK: - Numbers and literals

  private mutating func number() throws -> Double {
    let start = index
    var negative = false
    if bytes[index] == UInt8(ascii: "-") {
      negative = true
      index += 1
    }
    guard index < bytes.count, isDigit(bytes[index]) else { throw failure("expected a digit") }
    // Whole numbers of up to 15 digits are exact in a Double: tokens, sizes, line numbers.
    var whole: Int64 = 0
    var digits = 0
    if bytes[index] == UInt8(ascii: "0") {
      index += 1
      if index < bytes.count, isDigit(bytes[index]) { throw failure("leading zero") }
      digits = 1
    } else {
      while index < bytes.count, isDigit(bytes[index]) {
        if digits < 18 { whole = whole * 10 + Int64(bytes[index] - UInt8(ascii: "0")) }
        digits += 1
        index += 1
      }
    }
    var simple = digits <= 15
    if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
      simple = false
      index += 1
      guard index < bytes.count, isDigit(bytes[index]) else { throw failure("expected a digit") }
      while index < bytes.count, isDigit(bytes[index]) { index += 1 }
    }
    if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
      simple = false
      index += 1
      if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-")
      {
        index += 1
      }
      guard index < bytes.count, isDigit(bytes[index]) else { throw failure("expected a digit") }
      while index < bytes.count, isDigit(bytes[index]) { index += 1 }
    }
    if simple {
      // -0 stays -0.0, as Foundation reads it.
      return negative ? -Double(whole) : Double(whole)
    }
    let text = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<index]), as: UTF8.self)
    guard let value = Double(text), value.isFinite else {
      throw failure("number out of range", at: start)
    }
    return value
  }

  private mutating func literal(_ word: StaticString) throws {
    let count = word.utf8CodeUnitCount
    guard index + count <= bytes.count else { throw failure("unexpected end") }
    let expected = UnsafeBufferPointer(start: word.utf8Start, count: count)
    for offset in 0..<count where bytes[index + offset] != expected[offset] {
      throw failure("unexpected character")
    }
    index += count
  }

  // MARK: - Helpers

  private mutating func enter() throws {
    depth += 1
    if depth > Self.maxDepth { throw failure("nested too deep") }
  }

  private mutating func expect(_ byte: UInt8) throws {
    guard index < bytes.count, bytes[index] == byte else { throw failure("unexpected character") }
    index += 1
  }

  private mutating func skipWhitespace() {
    while index < bytes.count {
      switch bytes[index] {
      case 0x20, 0x0A, 0x0D, 0x09: index += 1
      default: return
      }
    }
  }

  private func isDigit(_ byte: UInt8) -> Bool {
    byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
  }

  private func failure(_ reason: String, at offset: Int? = nil) -> Failure {
    Failure(offset: offset ?? index, reason: reason)
  }
}

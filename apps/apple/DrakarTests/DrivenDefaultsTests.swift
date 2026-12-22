import Foundation
import SupportKit
import Testing

@testable import Drakar

/// A driven copy shares the person's bundle id, so every preference the app reads or writes
/// goes through `SupportDefaults.store`, which is their domain on every launch but a driven
/// one (`docs/driving.md`). A line that names the standard defaults again writes into the
/// person's live copy from a driven one, silently: these read the app's source for one.
@Suite("Driven copy's preferences")
struct DrivenDefaultsTests {
  /// The app target's sources, by path relative to its folder, without the screenshot mode,
  /// which runs under a bundle id of its own and means `.standard` where it says it.
  private static func sources() throws -> [(path: String, lines: [String])] {
    let folder = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appending(path: "Drakar", directoryHint: .isDirectory)
    let root = folder.path(percentEncoded: false)
    guard let walk = FileManager.default.enumerator(atPath: root) else { return [] }
    var files: [(String, [String])] = []
    for case let path as String in walk
    where path.hasSuffix(".swift") && !path.hasPrefix("Screenshots/") {
      let text = try String(contentsOfFile: root + path, encoding: .utf8)
      files.append((path, text.components(separatedBy: "\n")))
    }
    #expect(files.count > 100, "the sources were not found at \(root)")
    return files
  }

  /// The code of a line: nothing of a comment, nor of a string literal's text.
  private static func code(_ line: String) -> String {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.hasPrefix("//") { return "" }
    var code = line.replacing(#/"([^"\\]|\\.)*"/#, with: "\"\"")
    if let comment = code.range(of: "//") { code = String(code[..<comment.lowerBound]) }
    return code
  }

  @Test("no code names the standard defaults")
  func noStandardDefaults() throws {
    var found: [String] = []
    for (path, lines) in try Self.sources() {
      for (index, line) in lines.enumerated() {
        let code = Self.code(line)
        guard code.contains(#/\.standard\b/#) else { continue }
        // The launch arguments themselves, which every `UserDefaults` shares anyway.
        if code.contains("argumentDomain") { continue }
        // A date's or a time's style, not a store.
        if code.contains(#/(date|time): \.standard\b/#) { continue }
        found.append("\(path):\(index + 1): \(line.trimmingCharacters(in: .whitespaces))")
      }
    }
    #expect(found.isEmpty, "Use SupportDefaults.store:\n\(found.joined(separator: "\n"))")
  }

  /// The App and a command menu's views get no scene's environment, so `themed()`'s store
  /// does not reach them: theirs is named.
  @Test("every @AppStorage on the App and its commands names its store")
  func appAndCommandsNameTheirStore() throws {
    let app = try #require(try Self.sources().first { $0.path == "DrakarApp.swift" })
    let unnamed = app.lines.enumerated()
      .filter { Self.code($0.element).contains("@AppStorage(") }
      .filter { !Self.code($0.element).contains("store: SupportDefaults.store") }
      .map { "DrakarApp.swift:\($0.offset + 1)" }
    #expect(unnamed.isEmpty, "\(unnamed)")
  }

  /// A view hosted from AppKit starts an environment of its own: its root is `themed()`,
  /// which points `@AppStorage` at the store, or names it.
  @Test("every AppKit-hosted root takes the store")
  func hostedRootsTakeTheStore() throws {
    var found: [String] = []
    var hostsRows = false
    let hosting = #/NSHosting(View|Controller)\(|\bHostedRows\s*(<[^>]*>\s*)?[({]/#
    for (path, lines) in try Self.sources() {
      for (index, line) in lines.enumerated() {
        // The render kit's `HostedRows` makes a hosting controller of each row.
        guard Self.code(line).contains(hosting) else { continue }
        // The call, which swift-format may have wrapped over the next lines.
        let code = lines[index..<min(index + 4, lines.count)].map(Self.code).joined()
        if code.contains("CanvasRowView(") { hostsRows = true }
        let rooted =
          code.contains(".themed()") || code.contains(".supportDefaults()")
          // Themed where it is built.
          || code.contains("SessionDeck.root(")
          || code.contains("HostedIndicator(")
          || code.contains("CanvasRowView(")
        if !rooted { found.append("\(path):\(index + 1)") }
      }
    }
    #expect(found.isEmpty, "\(found)")
    #expect(hostsRows, "The transcript's hosted rows were not found.")
  }

  @Test("themed() points a root's @AppStorage at the store")
  func themedTakesTheStore() throws {
    let theme = try #require(try Self.sources().first { $0.path == "Services/Theme.swift" })
    #expect(theme.lines.contains { Self.code($0).contains(".supportDefaults()") })
  }

  /// A hosted test run is not a driven copy: its preferences are the app's own domain, as
  /// they always were, and it reaches none of the driven home.
  @Test("the test host is not driven")
  func testHostIsNotDriven() {
    #expect(!DrivenMode.isEnabled)
    #expect(!SupportDefaults.isSeparate)
    #expect(AppEnvironment.isIsolated)
    #expect(!AppEnvironment.isSecondCopy)
  }
}

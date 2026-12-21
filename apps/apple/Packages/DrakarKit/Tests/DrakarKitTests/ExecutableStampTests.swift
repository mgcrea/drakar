import Foundation
import Testing

@testable import DrakarKit

@Suite("Which build a CLI path stands for")
struct ExecutableStampTests {

  private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(
      path: "stamp-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  /// The native installer relinks `~/.local/bin/claude` to the new version's file.
  @Test func aRelinkedPathIsAnotherBuild() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appending(path: "2.1.353")
    let second = root.appending(path: "2.1.354")
    try Data("a".utf8).write(to: first)
    try Data("a".utf8).write(to: second)
    let link = root.appending(path: "claude")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
    let before = try #require(ExecutableStamp(of: link))
    #expect(before.path.hasSuffix("/2.1.353"))
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: second)
    #expect(ExecutableStamp(of: link) != before)
  }

  /// npm and Homebrew rewrite the file the link ends at.
  @Test func aFileRewrittenInPlaceIsAnotherBuild() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "cli.js")
    try Data("old".utf8).write(to: file)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: file.path)
    let before = try #require(ExecutableStamp(of: file))
    try Data("newer".utf8).write(to: file)
    #expect(ExecutableStamp(of: file) != before)
    #expect(ExecutableStamp(of: file) == ExecutableStamp(of: file))
  }

  @Test func nothingAtThePathIsNoStamp() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let link = root.appending(path: "claude")
    try FileManager.default.createSymbolicLink(
      at: link, withDestinationURL: root.appending(path: "gone"))
    #expect(ExecutableStamp(of: link) == nil)
  }
}

import AppKit
import DrakarKit
import DrakarMCP
import Foundation
import Testing

@testable import Drakar

/// `drakar_open_file` against a real window's workspace, with no window drawn: the file opens
/// in the workspace whose folder holds it, with what was asked for selected.
@MainActor
@Suite("An agent opening a file")
struct MCPOpenFileTests {
  private let folder: URL
  private let workspace: Workspace
  private let source = SessionMCPSource(defaults: UserDefaults(suiteName: ScratchDefaults.name())!)

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-open-file-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    workspace = Workspace(folder: folder)
    workspace.openExternally = { _ in }
  }

  private func file(_ name: String, _ text: String) throws -> String {
    let url = folder.appending(path: name)
    try text.write(to: url, atomically: false, encoding: .utf8)
    return url.path(percentEncoded: false)
  }

  private func selected() -> String? {
    guard let document = workspace.active, document.selectedRange.length > 0 else {
      return nil
    }
    return (document.storage.string as NSString).substring(with: document.selectedRange)
  }

  @Test func opensInTheWindowHoldingItWithItsLinesSelected() async throws {
    let path = try file("a.swift", "one\ntwo\nthree\nfour\n")
    let opened = try await source.openFile(
      OpenFileRequest(path: path, selection: .lines(first: 2, last: 3), bringForward: false))
    #expect(opened.window == workspace.tree.root)
    #expect(opened.selected == "lines 2–3")
    #expect(opened.notFound == nil)
    #expect(workspace.active?.path.hasSuffix("/a.swift") == true)
    #expect(selected() == "two\nthree")
  }

  @Test func selectsAPassageByItsText() async throws {
    let path = try file("plan.md", "# Plan\n\n## Steps\n1. a\n## Next\n")
    let opened = try await source.openFile(
      OpenFileRequest(path: path, selection: .text(start: "## Steps", end: "1. a")))
    #expect(opened.selected == "from \"## Steps\" through \"1. a\"")
    #expect(selected() == "## Steps\n1. a")
  }

  @Test func saysWhatItCouldNotFind() async throws {
    let path = try file("b.txt", "only\nthis\n")
    var opened = try await source.openFile(
      OpenFileRequest(path: path, selection: .lines(first: 9, last: 9), bringForward: false))
    #expect(opened.selected == nil)
    #expect(opened.notFound == "It has 2 lines: nothing selected.")
    opened = try await source.openFile(
      OpenFileRequest(path: path, selection: .text(start: "absent", end: nil)))
    #expect(opened.notFound == "\"absent\" is not in it: nothing selected.")
  }

  @Test func refusesWhatIsNotAFile() async throws {
    await #expect(throws: SessionError.self) {
      try await source.openFile(OpenFileRequest(path: folder.appending(path: "none").path))
    }
    await #expect(throws: SessionError.self) {
      try await source.openFile(OpenFileRequest(path: folder.path(percentEncoded: false)))
    }
  }

  @Test func handsAFileNoTextViewShowsToItsApp() async throws {
    let url = folder.appending(path: "shot.png")
    try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x00, 0x00, 0x0D, 0x00]).write(to: url)
    let opened = try await source.openFile(
      OpenFileRequest(path: url.path(percentEncoded: false), bringForward: false))
    #expect(opened.window == nil)
  }
}

import AppKit
import DrakarKit
import Foundation
import SupportKitTestHost
import Testing

@testable import Drakar

/// A Markdown file in the editor: rendered until asked for its source, turned to its source
/// when a line of it is asked for or it conflicts with the disk, following the disk while
/// rendered, and searched, closed and linked as the editor's own.
@MainActor
@Suite("Rendered Markdown in the editor")
struct RenderedMarkdownTests {

  private let folder: URL

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-rendered-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  private func file(_ name: String, _ text: String) throws -> URL {
    let url = folder.appending(path: name)
    try text.write(to: url, atomically: true, encoding: .utf8)
    return url
  }

  @Test func opensMarkdownRenderedAndOtherFilesAsText() throws {
    let readme = EditorDocument(url: try file("README.md", "# Hi\n"), text: "# Hi\n")
    #expect(readme.isMarkdown)
    #expect(readme.showsRendered)
    let code = EditorDocument(url: try file("main.swift", "let a = 1\n"), text: "let a = 1\n")
    #expect(!code.isMarkdown)
    #expect(code.showsSource)
    code.toggleSource()
    #expect(code.showsSource)
  }

  @Test func aLineAskedForTurnsToTheSource() throws {
    let document = EditorDocument(url: try file("a.md", "one\ntwo\n"), text: "one\ntwo\n")
    document.select(NSRange(location: 4, length: 0))
    #expect(document.showsSource)
  }

  @Test func followsTheDiskWhileRendered() throws {
    let url = try file("a.md", "one\n")
    let document = EditorDocument(url: url, text: "one\n")
    try "two\n".write(to: url, atomically: true, encoding: .utf8)
    document.diskChanged()
    #expect(document.revision == 1)
    #expect(document.showsRendered)
    #expect(document.storage.string == "two\n")
  }

  @Test func unsavedEditsCanBeRenderedButAConflictHoldsTheSource() throws {
    let url = try file("a.md", "one\n")
    let document = EditorDocument(url: url, text: "one\n")
    document.toggleSource()
    document.storage.replaceCharacters(
      in: NSRange(location: document.storage.length, length: 0), with: "mine\n")
    document.edited()
    document.toggleSource()
    #expect(document.showsRendered)

    try "theirs\n".write(to: url, atomically: true, encoding: .utf8)
    document.diskChanged()
    #expect(document.conflict != nil)
    #expect(document.showsSource)
    document.toggleSource()
    #expect(document.showsSource)
  }

  /// ⌘W closes the rendered file, which has no text view to take the keys.
  @Test func theEditorHasTheKeysOverARenderedFile() throws {
    let workspace = Workspace(folder: folder)
    let readme = try #require(workspace.open(try file("README.md", "# Hi\n")))
    let code = try #require(workspace.open(try file("main.swift", "let a = 1\n")))
    workspace.focusedPane = .composer
    workspace.choose(.file(code))
    #expect(workspace.focusedPane == .composer)
    workspace.choose(.file(readme))
    #expect(workspace.focusedPane == .editor)
    #expect(
      CloseTarget.resolve(
        focusedPane: workspace.focusedPane, hasActiveDocument: workspace.active != nil,
        hasSelectedTab: true) == .document)

    workspace.focusedPane = .composer
    workspace.toggleSource()
    #expect(readme.showsSource)
    workspace.toggleSource()
    #expect(readme.showsRendered)
    #expect(workspace.focusedPane == .editor)
  }

  @Test func findSearchesTheRenderedFile() throws {
    let workspace = Workspace(folder: folder)
    try #require(workspace.open(try file("README.md", "# Hi\n")))
    workspace.focusedPane = .editor
    let window = HostedWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300))
    #expect(FindRouting.pane(in: workspace, window: window) == .rendered)
    // The rendering's keys are held by a SwiftUI hosting view, not a text view.
    let hosting = KeyTakingView()
    window.contentView?.addSubview(hosting)
    #expect(window.makeFirstResponder(hosting))
    #expect(FindRouting.pane(in: workspace, window: window) == .rendered)
    #expect(FindRouting.perform(.show, in: workspace, window: window))
    #expect(workspace.renderedFind.state.isPresented)
    #expect(!workspace.editorFind.state.isPresented)

    // The transcript's canvas has the keys: its selection is no text view, and the editor
    // stays the focused pane.
    workspace.toggleSource()
    #expect(!workspace.renderedFind.state.isPresented)
    workspace.toggleSource()
    workspace.focusedPane = .editor
    let selection = CanvasSelection()
    window.contentView?.addSubview(selection)
    #expect(window.makeFirstResponder(selection))
    #expect(FindRouting.pane(in: workspace, window: window) != .rendered)
  }

  @Test func headingAnchorsAreGitHubs() throws {
    #expect(MarkdownHeadings.slug("Getting Started!") == "getting-started")
    #expect(MarkdownHeadings.slug("`make run` & co") == "make-run--co")
    let text = "# Top\n\n```\n# not a heading\n```\n\n## Usage\n\ntext\n\n## Usage\n"
    #expect(MarkdownHeadings.position(of: "top", in: text) == 0)
    #expect(MarkdownHeadings.position(of: "not-a-heading", in: text) == nil)
    let first = try #require(MarkdownHeadings.position(of: "usage", in: text))
    let second = try #require(MarkdownHeadings.position(of: "usage-1", in: text))
    #expect(first < second)
    #expect(MarkdownHeadings.position(of: "missing", in: text) == nil)
  }

  @Test func imagesResolveBesideTheFile() {
    let base = URL(filePath: "/repo/docs/", directoryHint: .isDirectory)
    #expect(
      MarkdownImageSource.resolve("shot.png", relativeTo: base)?.path == "/repo/docs/shot.png")
    #expect(
      MarkdownImageSource.resolve("../art/my%20icon.png", relativeTo: base)?.path
        == "/repo/art/my icon.png")
    #expect(MarkdownImageSource.resolve("/abs/a.png", relativeTo: base)?.path == "/abs/a.png")
    #expect(
      MarkdownImageSource.resolve("https://example.com/a.png", relativeTo: nil)?.absoluteString
        == "https://example.com/a.png")
    // A runner's session: no file of this Mac's.
    #expect(MarkdownImageSource.resolve("shot.png", relativeTo: nil) == nil)
    #expect(MarkdownImageSource.resolve("data:image/png;base64,AAAA", relativeTo: base) == nil)
  }

  /// A thumbnail reads a file inside the project, never one a text names elsewhere.
  @Test func thumbnailsStayInsideTheProject() throws {
    let root = URL(filePath: "/repo", directoryHint: .isDirectory)
    let inside = MarkdownImageSource.resolve(
      "../art/a.png", relativeTo: root.appending(path: "docs/"))
    #expect(MarkdownImageSource.isReadable(try #require(inside), inside: root))
    for outside in ["../../etc/a.png", "/net/host/a.png", "/repository/a.png"] {
      let url = MarkdownImageSource.resolve(outside, relativeTo: root.appending(path: "docs/"))
      #expect(url.map { !MarkdownImageSource.isReadable($0, inside: root) } ?? true, "\(outside)")
    }
    #expect(
      !MarkdownImageSource.isReadable(URL(string: "https://example.com/a.png")!, inside: root))
  }

  @Test func aRenderedFileTellsTheAgentNothingIsSelected() throws {
    let document = EditorDocument(url: try file("a.md", "one two\n"), text: "one two\n")
    document.selectionDidChange(NSRange(location: 0, length: 3))
    #expect(document.selection.isEmpty)
    document.toggleSource()
    #expect(document.selection.text == "one")
  }
}

private final class KeyTakingView: NSView {
  override var acceptsFirstResponder: Bool { true }
}

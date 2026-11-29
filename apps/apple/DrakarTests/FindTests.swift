import AppKit
import DrakarKit
import Foundation
import Testing

@testable import Drakar

/// ⌘F: the editor's find over a real text view, kept off screen, and which keys are find's.
/// Typing into the box is not simulated: the query is set as the box's binding sets it.
@MainActor
@Suite("Find")
struct FindTests {
  private let folder: URL
  private let suite = ScratchDefaults.name()
  private let options: FindOptions

  init() throws {
    options = FindOptions(defaults: UserDefaults(suiteName: suite)!)
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-find-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  // Swift Testing makes a value per test; nothing ends it, so the suite is discarded at the
  // next run's sweep (`ScratchDefaults`).

  /// A document in a text view as `CodeTextView` builds it, with its coordinator as delegate:
  /// the document's undo manager, and its unsaved dot on a change.
  private func editor(_ text: String) -> (
    EditorDocument, NSTextView, EditorFind, CodeTextView.Coordinator
  ) {
    let document = EditorDocument(url: folder.appending(path: "a.txt"), text: text)
    let layoutManager = NSLayoutManager()
    document.storage.addLayoutManager(layoutManager)
    let container = NSTextContainer(size: NSSize(width: 1000, height: 1_000_000))
    layoutManager.addTextContainer(container)
    let textView = CodeNSTextView(
      frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: container)
    textView.allowsUndo = true
    let find = EditorFind(options: options)
    let coordinator = CodeTextView.Coordinator(document: document, find: find) {}
    textView.delegate = coordinator
    textView.find = find
    find.attach(textView, document: document)
    return (document, textView, find, coordinator)
  }

  /// Up to 10 s: under the whole suite the main actor is busy, and a search lands late.
  private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
  }

  private func search(_ query: String, in find: EditorFind) async throws {
    find.show(replace: true)
    find.state.query = query
    find.queryChanged()
    try await waitUntil { find.state.count > 0 || find.state.failure != nil }
  }

  @Test func countsAndStepsThroughMatches() async throws {
    let (_, textView, find, coordinator) = editor("foo bar foo\nfoo")
    // Alive to the end: the find holds the text view weakly, as the app's scroll view owns it.
    defer { withExtendedLifetime((textView, coordinator)) {} }
    try await search("foo", in: find)
    #expect(find.state.count == 3)
    #expect(find.state.current == 0)
    find.next()
    #expect(find.state.current == 1)
    find.previous()
    find.previous()
    #expect(find.state.current == 2)
    #expect(find.state.label == "3 of 3")
  }

  @Test func replacesTheCurrentMatchAndMovesOn() async throws {
    let (document, textView, find, coordinator) = editor("foo foo foo")
    // Alive to the end: the find holds the text view weakly, as the app's scroll view owns it.
    defer { withExtendedLifetime((textView, coordinator)) {} }
    try await search("foo", in: find)
    find.next()
    find.state.replacement = "x"
    find.replace()
    #expect(textView.string == "foo x foo")
    #expect(document.isDirty)
    #expect(find.state.count == 2)
    // The next after what was put in: the last foo.
    #expect(find.state.current.map { find.matches[$0] } == NSRange(location: 6, length: 3))
  }

  @Test func replaceAllIsOneUndo() async throws {
    let (document, textView, find, coordinator) = editor("a1 a22 a333\nend a4")
    // Alive to the end: the find holds the text view weakly, as the app's scroll view owns it.
    defer { withExtendedLifetime((textView, coordinator)) {} }
    options.regex = true
    try await search("a(\\d+)", in: find)
    #expect(find.state.count == 4)
    find.state.replacement = "<$1>"
    find.replaceAll()
    #expect(textView.string == "<1> <22> <333>\nend <4>")
    #expect(document.isDirty)
    document.undoManager.undo()
    #expect(textView.string == "a1 a22 a333\nend a4")
  }

  @Test func closingSelectsTheCurrentMatch() async throws {
    let (_, textView, find, coordinator) = editor("one two one")
    // Alive to the end: the find holds the text view weakly, as the app's scroll view owns it.
    defer { withExtendedLifetime((textView, coordinator)) {} }
    try await search("one", in: find)
    find.next()
    find.state.focusedField = .query
    find.close()
    #expect(!find.state.isPresented)
    #expect(textView.selectedRange() == NSRange(location: 8, length: 3))
  }

  /// Esc from the text, where the caret may have been put since the last step, leaves it.
  @Test func closingFromTheTextKeepsTheCaret() async throws {
    let (_, textView, find, coordinator) = editor("one two one")
    // Alive to the end: the find holds the text view weakly, as the app's scroll view owns it.
    defer { withExtendedLifetime((textView, coordinator)) {} }
    try await search("one", in: find)
    find.next()
    textView.setSelectedRange(NSRange(location: 4, length: 0))
    find.close()
    #expect(textView.selectedRange() == NSRange(location: 4, length: 0))
  }

  /// A match left from before the text shrank is never replaced: the text has moved under it.
  @Test func aStaleMatchIsNotReplaced() async throws {
    let (_, textView, find, coordinator) = editor("aaa bbb aaa")
    // Alive to the end: the find holds the text view weakly, as the app's scroll view owns it.
    defer { withExtendedLifetime((textView, coordinator)) {} }
    try await search("aaa", in: find)
    find.next()
    textView.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 11), with: "x")
    find.state.replacement = "z"
    find.replace()
    #expect(textView.string == "x")
  }

  @Test func aBadPatternSaysSo() async throws {
    let (_, textView, find, coordinator) = editor("(")
    // Alive to the end: the find holds the text view weakly, as the app's scroll view owns it.
    defer { withExtendedLifetime((textView, coordinator)) {} }
    options.regex = true
    try await search("(", in: find)
    try await waitUntil { find.state.failure != nil }
    #expect(find.state.failure != nil)
    #expect(find.state.count == 0)
  }

  @Test func menuTagsAreFindActions() {
    #expect(FindRouting.Action(tag: 1) == .show)
    #expect(FindRouting.Action(tag: 2) == .next)
    #expect(FindRouting.Action(tag: 3) == .previous)
    #expect(FindRouting.Action(tag: 7) == .useSelection)
    #expect(FindRouting.Action(tag: 12) == .showReplace)
    #expect(FindRouting.Action(tag: 9) == nil)
  }

  private func key(_ characters: String, keyCode: UInt16 = 0, _ flags: NSEvent.ModifierFlags)
    -> NSEvent
  {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
      context: nil, characters: characters, charactersIgnoringModifiers: characters,
      isARepeat: false, keyCode: keyCode)!
  }

  @Test func findKeys() {
    let workspace = Workspace(folder: folder)
    #expect(FindRouting.action(for: key("f", [.command]), in: workspace) == .show)
    // ⌥⌘F is Find and Replace only in the editor, and Find Session elsewhere: with no window
    // to say the editor has the keys, it is not find's.
    #expect(FindRouting.action(for: key("f", [.command, .option]), in: workspace) == nil)
    #expect(FindRouting.action(for: key("g", [.command]), in: workspace) == .next)
    #expect(FindRouting.action(for: key("G", [.command, .shift]), in: workspace) == .previous)
    #expect(FindRouting.action(for: key("e", [.command]), in: workspace) == .useSelection)
    #expect(FindRouting.action(for: key("f", [.command, .shift]), in: workspace) == nil)
  }

  /// ⌥⌘W closes every window and Return sends a prompt: they are find's only while a find
  /// box has the keys.
  @Test func theBoxsOwnKeysWaitForTheBox() {
    let workspace = Workspace(folder: folder)
    let returnKey = key("\r", keyCode: 0x24, [])
    #expect(FindRouting.action(for: key("w", [.command, .option]), in: workspace) == nil)
    #expect(FindRouting.action(for: returnKey, in: workspace) == nil)
    workspace.editorFind.state.isPresented = true
    workspace.editorFind.state.focusedField = .query
    #expect(
      FindRouting.action(for: key("w", [.command, .option]), in: workspace) == .toggleWholeWord)
    #expect(FindRouting.action(for: returnKey, in: workspace) == .next)
    #expect(FindRouting.action(for: key("\r", keyCode: 0x24, [.shift]), in: workspace) == .previous)
    workspace.editorFind.state.focusedField = .replacement
    #expect(FindRouting.action(for: returnKey, in: workspace) == .replace)
  }

  /// The transcript searches a reply's prose as `MarkdownText` lays it out, character for
  /// character, so that a match's range is the text view's.
  @Test func theTranscriptSearchesProseAsItIsLaidOut() {
    let markdown = """
      # A **bold** title

      Some `code`, a [link](https://example.com) and *emphasis*.

      - one
      - two
        - nested
      1. first

      > quoted

      ---

      After.
      """
    for section in MarkdownSection.group(MarkdownBlock.parse(markdown)) {
      guard case .prose(let blocks) = section else { continue }
      #expect(MarkdownText.attributedString(for: blocks).string == section.displayedText)
    }
  }
}

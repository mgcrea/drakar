import AppKit
import Observation
import SupportKitTestHost
import SwiftUI
import Testing

@testable import Drakar

/// A project window that is a tab nobody sees keeps its panes out of it: nothing there is
/// updated, and all of it is back, caught up, by the time its tab is selected.
@MainActor
@Suite("Panes of a hidden tab", .serialized, .timeLimit(.minutes(1)))
struct HiddenTabRestTests {
  @Observable final class Model { var number = 0 }
  @MainActor final class Seen {
    var bodies = 0
    var number = -1
    var tokens: Set<UUID> = []
  }

  private struct Reader: View {
    let model: Model
    let seen: Seen
    @State private var token = UUID()
    var body: some View {
      let _ = note()
      Text("\(model.number)")
    }
    private func note() {
      seen.bodies += 1
      seen.number = model.number
      seen.tokens.insert(token)
    }
  }

  private let first = HiddenTabRestTests.window()
  private let second = HiddenTabRestTests.window()

  init() { HiddenTabRest.delay = .milliseconds(30) }

  private static func window() -> NSWindow {
    HostedWindow(
      contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled, .resizable])
  }

  private func close() {
    first.close()
    second.close()
    HiddenTabRest.delay = .seconds(2)
  }

  private func find<Found: NSView>(_ type: Found.Type, in window: NSWindow) -> Found? {
    func look(_ view: NSView) -> Found? {
      (view as? Found) ?? view.subviews.lazy.compactMap(look).first
    }
    return window.contentView.flatMap(look)
  }

  private func wait(until condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
  }

  /// `first` and `second` as tabs, `first` shown and showing a reader of `model`.
  private func tabs(_ model: Model, _ seen: Seen) throws -> (NSWindowTabGroup, RestingView) {
    first.contentView = NSHostingView(
      rootView: RestingPane { Reader(model: model, seen: seen) })
    first.contentView?.layoutSubtreeIfNeeded()
    first.addTabbedWindow(second, ordered: .above)
    let group = try #require(first.tabGroup)
    group.selectedWindow = first
    return (group, try #require(find(RestingView.self, in: first)))
  }

  @Test func aHiddenTabIsNotUpdatedAndIsCaughtUpAsItIsSelected() async throws {
    defer { close() }
    let (model, seen) = (Model(), Seen())
    let (group, pane) = try tabs(model, seen)
    model.number = 1
    await wait { seen.number == 1 }
    #expect(seen.number == 1)

    group.selectedWindow = second
    await wait { pane.host.window == nil }
    #expect(pane.host.window == nil)
    let bodies = seen.bodies
    for number in 2...6 {
      model.number = number
      try await Task.sleep(for: .milliseconds(30))
      first.contentView?.layoutSubtreeIfNeeded()
    }
    #expect(seen.bodies == bodies)

    group.selectedWindow = first
    // At once, not a turn later: before the window is drawn.
    #expect(pane.host.window === first)
    #expect(seen.number == 6)
    // The view it was, not one built again.
    #expect(seen.tokens.count == 1)
  }

  @Test func aTabTakenOutOfTheGroupIsNoLongerHidden() async throws {
    defer { close() }
    let (group, pane) = try tabs(Model(), Seen())
    group.selectedWindow = second
    await wait { pane.host.window == nil }
    #expect(pane.host.window == nil)
    group.removeWindow(first)
    await wait { pane.host.window === first }
    #expect(pane.host.window === first)
  }

  @Test func aQuickSwitchThereAndBackTakesNothingOut() async throws {
    defer { close() }
    HiddenTabRest.delay = .milliseconds(400)
    let (group, pane) = try tabs(Model(), Seen())
    group.selectedWindow = second
    try await Task.sleep(for: .milliseconds(60))
    group.selectedWindow = first
    try await Task.sleep(for: .milliseconds(600))
    #expect(!pane.tabRest.isResting)
    #expect(pane.host.window === first)
  }

  private struct Field: NSViewRepresentable {
    func makeNSView(context: Context) -> NSTextField { NSTextField(string: "find me") }
    func updateNSView(_ view: NSTextField, context: Context) {}
  }

  /// It could not have them back: the pane waits until they are elsewhere.
  @Test func aPaneWithTheKeysStays() async throws {
    defer { close() }
    first.contentView = NSHostingView(rootView: RestingPane { Field() })
    first.contentView?.layoutSubtreeIfNeeded()
    first.addTabbedWindow(second, ordered: .above)
    let group = try #require(first.tabGroup)
    group.selectedWindow = first
    let pane = try #require(find(RestingView.self, in: first))
    let field = try #require(find(NSTextField.self, in: first))
    #expect(first.makeFirstResponder(field))
    let editor = try #require(first.firstResponder as? NSTextView)
    editor.setSelectedRange(NSRange(location: 4, length: 0))
    group.selectedWindow = second
    try await Task.sleep(for: .milliseconds(300))
    #expect(pane.host.window === first)
    #expect(first.firstResponder === editor)
    #expect(editor.selectedRange() == NSRange(location: 4, length: 0))
    first.makeFirstResponder(nil)
    await wait { pane.host.window == nil }
    #expect(pane.host.window == nil)
  }

  /// A plan or a question takes the keys as its view appears: the session's pane stays.
  @Test func theSessionsPaneIsNotTakenOut() async throws {
    defer { close() }
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-rest-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let project = Project(folder: folder)
    first.contentView = NSHostingView(rootView: SelectedSessionPane(project: project))
    first.addTabbedWindow(second, ordered: .above)
    let group = try #require(first.tabGroup)
    group.selectedWindow = first
    let item = project.newSession()
    func host() -> NSView? {
      find(SessionDeck.DeckView.self, in: first)?.coordinator?.built[item.id]
    }
    await wait { host()?.window != nil }
    group.selectedWindow = second
    try await Task.sleep(for: .milliseconds(300))
    #expect(host()?.window === first)
  }
}

import SupportKitTestHost
import SwiftUI
import Testing

@testable import Drakar

/// The composer's way of holding the draft: followed by observation, and by nothing else.
@MainActor struct SessionValueTests {
  private final class Counter {
    var bodies = 0
    func count() { bodies += 1 }
  }

  private struct ByBinding: View {
    @Binding var text: String
    let counter: Counter
    @Environment(\.colorScheme) private var scheme
    var body: some View {
      let _ = counter.count()
      Text(text).foregroundStyle(scheme == .dark ? .white : .black)
    }
  }

  private struct ByValue: View {
    @SessionValue var text: String
    let counter: Counter
    @Environment(\.colorScheme) private var scheme
    var body: some View {
      let _ = counter.count()
      Text(text).foregroundStyle(scheme == .dark ? .white : .black)
    }
  }

  @Observable final class Around { var spacing: CGFloat = 0 }

  /// Something else in the environment changes, as it does when a row mounts.
  fileprivate struct Pane<Content: View>: View {
    let around: Around
    let content: Content
    var body: some View { content.environment(\.lineSpacing, around.spacing) }
  }

  private func host(_ content: some View, _ around: Around) -> NSView {
    let host = NSHostingView(rootView: Pane(around: around, content: content))
    host.frame = NSRect(x: 0, y: 0, width: 200, height: 50)
    host.layoutSubtreeIfNeeded()
    return host
  }

  private func settle(_ view: NSView) async {
    for _ in 0..<5 {
      await Task.yield()
      view.layoutSubtreeIfNeeded()
    }
  }

  @Test func theBodyRunsForItsValueAlone() async throws {
    let item = ProjectSession(session: AgentSession(folder: URL(filePath: "/tmp")))
    let around = Around()
    let counter = Counter()
    let view = host(ByValue(text: SessionValue(item, \.draft), counter: counter), around)
    let opened = counter.bodies
    for step in 1...5 {
      around.spacing = CGFloat(step)
      await settle(view)
    }
    #expect(counter.bodies == opened)
    item.draft = "typed"
    await settle(view)
    #expect(counter.bodies == opened + 1)
  }

  @Test func aControlWritesThroughIt() {
    let item = ProjectSession(session: AgentSession(folder: URL(filePath: "/tmp")))
    let value = SessionValue(item, \.draft)
    value.projectedValue.wrappedValue = "from a field"
    #expect(item.draft == "from a field" && value.wrappedValue == "from a field")
    value.wrappedValue = "from code"
    #expect(value.projectedValue.wrappedValue == "from code")
  }

  @Observable final class Shown {
    var item: ProjectSession
    init(_ item: ProjectSession) { self.item = item }
  }
  private struct Field: View {
    @SessionValue var text: String
    var body: some View { TextField("", text: $text) }
  }
  private struct Switcher: View {
    let shown: Shown
    var body: some View { Field(text: SessionValue(shown.item, \.draft)) }
  }

  /// The pane shows another session in the same view: what is typed goes to the new one, though
  /// both drafts were equal at the switch.
  @Test func aMountedFieldFollowsTheSession() async throws {
    let items = (0..<2).map { _ in
      ProjectSession(session: AgentSession(folder: URL(filePath: "/tmp")))
    }
    let shown = Shown(items[0])
    let view = NSHostingView(rootView: Switcher(shown: shown))
    view.frame = NSRect(x: 0, y: 0, width: 200, height: 80)
    let window = HostedWindow(contentRect: view.frame)
    window.isReleasedWhenClosed = false
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
    let field = try #require(all(view).compactMap { $0 as? NSTextField }.first)
    shown.item = items[1]
    await settle(view)
    #expect(all(view).contains { $0 === field })
    items[1].draft = "of the second"
    await settle(view)
    #expect(field.stringValue == "of the second")
    items[0].draft = "of the first"
    await settle(view)
    #expect(field.stringValue == "of the second")
    #expect(window.makeFirstResponder(field))
    let editor = try #require(field.currentEditor() as? NSTextView)
    editor.selectAll(nil)
    editor.insertText("typed", replacementRange: editor.selectedRange())
    await settle(view)
    #expect(items[1].draft == "typed" && items[0].draft == "of the first")
  }

  /// Why it exists. If this fails, SwiftUI compares bindings now and a plain one will do.
  @Test func aBindingRunsTheBodyForAnythingAround() async throws {
    let item = ProjectSession(session: AgentSession(folder: URL(filePath: "/tmp")))
    let around = Around()
    let counter = Counter()
    let view = host(ByBinding(text: Bindable(item).draft, counter: counter), around)
    let opened = counter.bodies
    for step in 1...5 {
      around.spacing = CGFloat(step)
      await settle(view)
    }
    #expect(counter.bodies > opened)
  }
}

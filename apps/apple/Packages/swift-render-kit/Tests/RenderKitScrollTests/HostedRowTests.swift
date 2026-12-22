#if os(macOS)
import AppKit
import RenderKitScroll
import SwiftUI
import Testing

/// Rows hosted in a canvas. Nothing here knows an app: the content is a plain SwiftUI view.
@MainActor struct HostedRowTests {
  private struct Inputs: Equatable {
    var text = "row"
    var height: CGFloat = 60
  }
  @Observable @MainActor final class Shared { var extra: CGFloat = 0 }
  private struct Card: View {
    let inputs: Inputs
    let shared: Shared
    @Environment(\.lineSpacing) private var spacing
    var body: some View {
      Text(inputs.text).frame(height: inputs.height + shared.extra + spacing)
    }
  }

  private func rows(_ shared: Shared = Shared()) -> HostedRows<Inputs, some View> {
    HostedRows<Inputs, Card> { Card(inputs: $0, shared: shared) }
  }

  @Test func aRowIsMeasuredOnlyWhenSomethingChanged() {
    let rows = rows()
    let row = rows.row("a", Inputs())
    #expect(row.update(Inputs(), width: 300) == 60)
    let canvas = NSView()
    canvas.addSubview(row.view)
    let before = row.measurements
    for _ in 0..<3 { _ = row.update(Inputs(), width: 300) }
    #expect(row.measurements == before)
    #expect(row.update(Inputs(height: 90), width: 300) == 90)
    _ = row.update(Inputs(height: 90), width: 200)
    #expect(row.measurements == before + 2)
    var values = EnvironmentValues()
    values.lineSpacing = 7
    rows.environment.set(values)
    #expect(row.update(Inputs(height: 90), width: 200) == 97)
    #expect(row.view.constraints.isEmpty)
  }

  @Test func theFirstEnvironmentIsNotSeededOver() {
    let environment = HostedRowEnvironment()
    var values = EnvironmentValues()
    values.lineSpacing = 3
    environment.seed(values)
    values.lineSpacing = 5
    environment.seed(values)
    #expect(environment.values.lineSpacing == 3)
  }

  @Test func theLimitDropsTheLeastRecentAndSparesWhatIsKept() {
    let rows = rows()
    rows.limit = 4
    rows.isKept = { $0 == "kept" }
    let first = rows.row("first", Inputs())
    let kept = rows.row("kept", Inputs())
    for i in 0..<6 { _ = rows.row("\(i)", Inputs()) }
    #expect(rows.count == 4)
    #expect(rows.row("kept", Inputs()) === kept)
    #expect(rows.row("first", Inputs()) !== first)
    rows.keep { $0 == "5" }
    #expect(rows.count == 1)
  }

  /// A row that grows by itself moves what is below it, whether it is shown or mounted ahead.
  @Test func aRowThatGrowsMovesTheOthers() async throws {
    // Never ordered in: nothing shows on the Mac someone is using.
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    window.contentView = scroll
    let shared = Shared()
    let rows = rows(shared)
    rows.needsTiling = { [weak scroll] in scroll?.needsLayout = true }
    scroll.apply(ids: ["a", "b"], jump: nil) { i, width, _ in
      let row = rows.row(["a", "b"][i], Inputs())
      return (row.view, row.update(Inputs(), width: width))
    } visible: { _ in
    }
    window.layoutIfNeeded()
    let a = rows.row("a", Inputs())
    let b = rows.row("b", Inputs())
    let before = b.view.frame.minY
    shared.extra = 40
    let deadline = ContinuousClock.now + .seconds(5)
    while b.view.frame.minY < before + 40 {
      try #require(ContinuousClock.now < deadline, "the row below never moved")
      try await Task.sleep(for: .milliseconds(10))
      window.layoutIfNeeded()
    }
    #expect(a.view.frame.height == 100 && b.view.frame.minY == before + 40)
  }
}
#endif

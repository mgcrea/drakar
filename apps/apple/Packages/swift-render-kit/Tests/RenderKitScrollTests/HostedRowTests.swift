#if os(macOS)
import AppKit
@testable import RenderKitScroll
import SwiftUI
import Testing

/// Rows hosted in a canvas. Nothing here knows an app: the content is a plain SwiftUI view.
@MainActor @Suite(.serialized) struct HostedRowTests {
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

  private struct HoverCard: View {
    var isPlain = false
    let changed: (Bool) -> Void
    var body: some View {
      let row = Text("row").frame(width: 80, height: 30)
      if isPlain {
        row.onHover(perform: changed).padding(10)
      } else {
        row.onRowHover(perform: changed).padding(10)
      }
    }
  }

  private struct FoldingCard: View {
    let shared: Shared
    let changed: (Bool) -> Void
    var body: some View {
      if shared.extra == 0 {
        Text("row").frame(width: 80, height: 30).onRowHover(perform: changed).padding(10)
      } else {
        Text("folded")
      }
    }
  }

  /// The canvas watches the pointer for its rows, which each hear of it once: when it comes,
  /// when they scroll out from under it, and when they go.
  @Test func aHostedRowIsToldOfThePointerWithoutSwiftUI() async throws {
    let (pointer, isCovered) = (HoverTracker.pointer, HoverTracker.isCovered)
    defer { (HoverTracker.pointer, HoverTracker.isCovered) = (pointer, isCovered) }
    var place = NSPoint(x: -1, y: -1)
    var covered = false
    HoverTracker.pointer = { _ in place }
    HoverTracker.isCovered = { _, _ in covered }
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.borderless],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
    window.contentView = scroll
    let shared = Shared()
    var seen: [String] = []
    let rows = HostedRows<Int, FoldingCard> { i in
      FoldingCard(shared: shared) { seen.append("\(i)\($0 ? "+" : "-")") }
    }
    func apply(_ ids: [Int]) {
      scroll.apply(ids: ids.map(String.init), jump: nil) { i, width, _ in
        let row = rows.row("\(ids[i])", ids[i])
        return (row.view, row.update(ids[i], width: width))
      } visible: { _ in
      }
      window.layoutIfNeeded()
    }
    func settle() async throws { try await Task.sleep(for: .milliseconds(120)) }
    func areas(_ view: NSView) -> [HoverAreaView] {
      ((view as? HoverAreaView).map { [$0] } ?? []) + view.subviews.flatMap(areas)
    }
    func put(on row: Int) {
      place = rows.row("\(row)", row).view.convert(NSPoint(x: 15, y: 15), to: nil)
    }
    apply(Array(0..<40))
    scroll.contentView.scroll(to: .zero)
    window.layoutIfNeeded()
    let area = try #require(areas(rows.row("1", 1).view).first)
    #expect(area.bounds.size == CGSize(width: 80, height: 30) && area.hitTest(.zero) == nil)
    let tracking = scroll.trackingAreas.filter { $0.owner is HoverTracker }
    #expect(
      tracking.map(\.options) == [
        [.inVisibleRect, .activeAlways, .mouseEnteredAndExited, .mouseMoved]
      ])
    try await settle()
    #expect(seen.isEmpty)
    let tracker = try #require(tracking.first?.owner as? HoverTracker)
    let event = try #require(
      NSEvent.enterExitEvent(
        with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0,
        userData: nil))
    put(on: 1)
    tracker.mouseMoved(with: event)
    tracker.mouseMoved(with: event)
    #expect(seen == ["1+"])
    tracker.mouseExited(with: event)
    #expect(seen == ["1+", "1-"])
    // Scrolled under a pointer that stays where it is.
    seen = []
    put(on: 3)
    tracker.mouseMoved(with: event)
    let height = rows.row("2", 2).view.frame.minY - rows.row("1", 1).view.frame.minY
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 2 * height))
    #expect(seen == ["3+"])
    try await settle()
    #expect(seen.count == 3 && Set(seen) == ["3+", "3-", "5+"])
    // A row put in above moves them all.
    seen = []
    apply([100] + Array(0..<40))
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 2 * height))
    try await settle()
    #expect(Set(seen) == ["5-", "4+"] && seen.count == 2)
    // Another window over the pointer.
    seen = []
    covered = true
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 3 * height))
    try await settle()
    #expect(seen == ["4-"])
    covered = false
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 2 * height))
    try await settle()
    #expect(seen == ["4-", "4+"])
    // SwiftUI lets the tracked view go: the state outside it still hears of the exit.
    seen = []
    shared.extra = 1
    for _ in 0..<20 where seen.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
      window.contentView?.layoutSubtreeIfNeeded()
    }
    #expect(seen == ["4-"])
    // Outside a canvas it is SwiftUI's own.
    let plain = NSHostingView(rootView: HoverCard { _ in })
    plain.frame = NSRect(x: 0, y: 0, width: 300, height: 50)
    window.contentView?.addSubview(plain)
    plain.layoutSubtreeIfNeeded()
    #expect(areas(plain).isEmpty && !plain.trackingAreas.isEmpty)
  }

  /// The events come from the window server, so this takes the cursor and puts a window on
  /// screen: `RENDERKIT_LIVE_HOVER=1`, on a Mac nobody is using. `plain` runs SwiftUI's own
  /// `onHover` for comparison, and holds it to nothing.
  @Test(
    .enabled(if: ProcessInfo.processInfo.environment["RENDERKIT_LIVE_HOVER"] != nil))
  func aRealPointerIsFollowedThroughAScroll() throws {
    let isPlain = ProcessInfo.processInfo.environment["RENDERKIT_LIVE_HOVER"] == "plain"
    // Without it nobody hears of the warps, SwiftUI included: only the scrolling is checked.
    let mayPost = CGPreflightPostEventAccess()
    print("LIVE may post events", mayPost)
    NSApplication.shared.setActivationPolicy(.accessory)
    let window = NSWindow(
      contentRect: NSRect(x: 200, y: 200, width: 400, height: 300), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.level = .floating
    defer { window.orderOut(nil) }
    let scroll = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    window.contentView = scroll
    var hovered = Set<Int>()
    let rows = HostedRows<Int, HoverCard> { i in
      HoverCard(isPlain: isPlain) { if $0 { hovered.insert(i) } else { hovered.remove(i) } }
    }
    var ids = (0..<60).map(String.init)
    func apply() {
      let shown = ids
      scroll.apply(ids: shown, jump: nil) { i, width, _ in
        let row = rows.row(shown[i], Int(shown[i])!)
        return (row.view, row.update(Int(shown[i])!, width: width))
      } visible: { _ in
      }
    }
    /// Hands out the events, as an app's own loop does.
    func pump(_ seconds: Double) {
      let end = Date(timeIntervalSinceNow: seconds)
      while let event = NSApp.nextEvent(
        matching: .any, until: end, inMode: .default, dequeue: true)
      { NSApp.sendEvent(event) }
    }
    apply()
    window.orderFrontRegardless()
    window.layoutIfNeeded()
    // Off the end it follows.
    scroll.contentView.scroll(to: .zero)
    window.layoutIfNeeded()
    let top = NSScreen.screens[0].frame.maxY
    func warp(_ x: CGFloat, _ y: CGFloat) {
      let point = window.convertPoint(toScreen: NSPoint(x: x, y: y))
      let place = CGPoint(x: point.x, y: top - point.y)
      CGWarpMouseCursorPosition(place)
      // A warp moves the cursor and tells nobody.
      CGEvent(
        mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: place,
        mouseButton: .left)?.post(tap: .cghidEventTap)
      pump(0.2)
    }
    /// The rows whose tracked view is under the pointer.
    func under() -> Set<Int> {
      let point = window.mouseLocationOutsideOfEventStream
      return Set(
        ids.compactMap(Int.init).filter { i in
          let view = rows.row("\(i)", i).view
          return view.window != nil
            && view.bounds.insetBy(dx: 10, dy: 10).intersection(
              CGRect(x: 10, y: 10, width: 80, height: 30)
            ).contains(view.convert(point, from: nil))
        })
    }
    let place = rows.row("2", 2).view.convert(NSPoint(x: 30, y: 25), to: nil)
    warp(390, 5)
    #expect(hovered.isEmpty)
    warp(place.x, place.y)
    print("LIVE plain", isPlain, "over", hovered, under())
    if !isPlain, mayPost { #expect(!hovered.isEmpty && hovered == under()) }
    var wrong = 0
    for step in 0..<40 {
      scroll.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(step) * 13))
      scroll.reflectScrolledClipView(scroll.contentView)
      pump(0.016)
      if hovered != under() { wrong += 1 }
    }
    pump(0.3)
    print("LIVE scrolled", hovered, under(), "wrong while moving", wrong)
    if !isPlain { #expect(hovered == under()) }
    for lead in [100, 101, 102] {
      ids.insert("\(lead)", at: 0)
      apply()
      window.layoutIfNeeded()
      pump(0.3)
      print("LIVE inserted", hovered, under())
      if !isPlain { #expect(hovered == under()) }
    }
    // A sibling drawn over the rows does not hide them from either.
    let cover = NSView(frame: scroll.frame)
    warp(390, 5)
    scroll.addSubview(cover)
    scroll.contentView.scroll(to: .zero)
    window.layoutIfNeeded()
    let again = rows.row(ids[2], Int(ids[2])!).view.convert(NSPoint(x: 30, y: 25), to: nil)
    warp(again.x, again.y)
    print("LIVE under a sibling", hovered, under())
    if !isPlain { #expect(hovered == under()) }
    warp(390, 5)
    print("LIVE away", hovered, under())
    if !isPlain, mayPost { #expect(hovered.isEmpty) }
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

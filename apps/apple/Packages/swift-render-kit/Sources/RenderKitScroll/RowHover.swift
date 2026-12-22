#if os(macOS)
import AppKit
import SwiftUI

extension EnvironmentValues {
  /// Set in the rows `HostedRows` makes.
  @Entry public internal(set) var isHostedRow = false
}

extension View {
  /// `onHover`, for a view that may be in a hosted row.
  ///
  /// Each hosted row is a hosting view of its own, and one that holds an `onHover` updates its
  /// graph whenever it moves in the window: every such row on screen, at every scroll tick
  /// (0.13 ms each on an M2, where the rest of a card costs next to nothing to move). There the
  /// canvas watches the pointer for all its rows instead. Anywhere else this is `onHover`.
  public func onRowHover(perform action: @escaping (Bool) -> Void) -> some View {
    modifier(RowHover(action: action))
  }
}

private struct RowHover: ViewModifier {
  let action: (Bool) -> Void
  @Environment(\.isHostedRow) private var isHostedRow

  func body(content: Content) -> some View {
    // The same for a row's whole life, so the branch never remakes the content.
    if isHostedRow {
      content.background(HoverArea(action: action))
    } else {
      content.onHover(perform: action)
    }
  }
}

/// Tells when the pointer is over its frame. It takes no clicks.
struct HoverArea: NSViewRepresentable {
  let action: (Bool) -> Void

  func makeNSView(context: Context) -> HoverAreaView { HoverAreaView() }
  func updateNSView(_ view: HoverAreaView, context: Context) { view.action = action }
}

final class HoverAreaView: NSView {
  var action: (Bool) -> Void = { _ in }
  private(set) var isInside = false
  private weak var tracker: HoverTracker?

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    tracker?.remove(self)
    tracker = window == nil ? nil : (enclosingScrollView as? CanvasScrollView)?.hover
    tracker?.add(self)
    guard tracker == nil, isInside else { return }
    // Later: this can be in the middle of a SwiftUI update, where the action may not write
    // state, and a row taken out may be back by its end. The block keeps the view until then:
    // one SwiftUI has let go still owes its exit.
    RunLoop.main.perform(inModes: [.common]) {
      MainActor.assumeIsolated { if self.tracker == nil { self.report(false) } }
    }
  }

  func report(_ inside: Bool) {
    guard inside != isInside else { return }
    isInside = inside
    action(inside)
  }
}

/// Watches the pointer for the hover areas of one canvas.
///
/// One tracking area for the canvas, not one for each view: rows that move under a still pointer
/// have to be looked for anyway, and moving them then costs nothing here.
@MainActor final class HoverTracker: NSResponder {
  /// Where the pointer is in a window, and whether another window covers it there. A test
  /// stands in for both.
  static var pointer: (NSWindow) -> NSPoint = { $0.mouseLocationOutsideOfEventStream }
  static var isCovered: (NSWindow, NSPoint) -> Bool = { window, point in
    NSWindow.windowNumber(
      at: window.convertPoint(toScreen: point), belowWindowWithWindowNumber: 0)
      != window.windowNumber
  }
  /// How long rows may move before the pointer is looked for again, in seconds. Each row that
  /// passes under it costs that row two updates.
  static let interval = 0.05

  private weak var scroll: NSScrollView?
  private let areas = NSHashTable<HoverAreaView>.weakObjects()
  private var isScheduled = false

  init(_ scroll: NSScrollView) {
    self.scroll = scroll
    super.init()
    scroll.addTrackingArea(
      NSTrackingArea(
        // Always, as SwiftUI's own is.
        rect: .zero,
        options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited, .mouseMoved],
        owner: self, userInfo: nil))
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  func add(_ area: HoverAreaView) {
    areas.add(area)
    rowsMoved()
  }
  func remove(_ area: HoverAreaView) { areas.remove(area) }

  override func mouseEntered(with event: NSEvent) { check() }
  override func mouseMoved(with event: NSEvent) { check() }
  override func mouseExited(with event: NSEvent) {
    for area in areas.allObjects { area.report(false) }
  }

  /// The events tell of a pointer that moves. When the rows do, look for it, once in a while.
  func rowsMoved() {
    guard !isScheduled, areas.count > 0 else { return }
    isScheduled = true
    let timer = Timer(timeInterval: Self.interval, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.isScheduled = false
        self?.check()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
  }

  private func check() {
    guard let scroll, let window = scroll.window else { return }
    let point = Self.pointer(window)
    let clip = scroll.contentView
    let isOver = clip.bounds.contains(clip.convert(point, from: nil))
    var isCovered: Bool?
    for area in areas.allObjects {
      // Its bounds, not its `visibleRect`: a view that does not clip has one larger than itself.
      var inside = isOver && area.bounds.contains(area.convert(point, from: nil))
      if inside, !area.isInside {
        // A round trip to the window server: only once it matters.
        let covered = isCovered ?? Self.isCovered(window, point)
        isCovered = covered
        inside = !covered
      }
      area.report(inside)
    }
  }
}
#endif

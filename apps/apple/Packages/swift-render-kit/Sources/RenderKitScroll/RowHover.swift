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
  /// (0.13 ms each on an M2, where the rest of a card costs next to nothing to move). There an
  /// AppKit tracking area watches the view's frame instead. Anywhere else this is `onHover`.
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
  private var isInside = false

  init() {
    super.init(frame: .zero)
    addTrackingArea(
      NSTrackingArea(
        // Always, not in a key window only: one that stopped being key would get no exit.
        rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
        owner: self, userInfo: nil))
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func mouseEntered(with event: NSEvent) { report(true) }
  override func mouseExited(with event: NSEvent) { report(false) }

  /// A row scrolled out from under the pointer leaves the window, and gets no exit.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { report(false) }
  }

  private func report(_ inside: Bool) {
    guard inside != isInside else { return }
    isInside = inside
    action(inside)
  }
}
#endif

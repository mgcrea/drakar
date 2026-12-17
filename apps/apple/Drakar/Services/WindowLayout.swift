import AppKit
import SwiftUI

/// The columns around a window's page, which a new tab takes from the tab it opens beside:
/// each is kept per window, so a tab opened with its own moved everything on screen.
struct WindowLayout: Equatable {
  var sidebarShown = true
  var inspectorShown = false
  /// As wide as they are on screen; nil for a hidden one.
  var sidebarWidth: CGFloat?
  var inspectorWidth: CGFloat?
  /// The window's own: its columns take their widths once the new tab is as wide.
  var windowWidth: CGFloat?
}

/// A window's columns: which it shows, as its content last said, and how wide they are, read
/// off the columns themselves.
final class WindowColumns {
  weak var window: NSWindow?
  var sidebarShown = true
  var inspectorShown = false
  weak var sidebar: NSView?
  weak var inspector: NSView?
  /// The widths the window opens with, each used once: what the person changes afterwards
  /// stays. Not observed: taking one redraws nothing.
  private var inherited: WindowLayout?
  private var hasOpened = false

  init(inheriting layout: WindowLayout? = nil) { inherited = layout }

  var layout: WindowLayout {
    WindowLayout(
      sidebarShown: sidebarShown, inspectorShown: inspectorShown,
      sidebarWidth: sidebarShown ? Self.width(of: sidebar) : nil,
      inspectorWidth: inspectorShown ? Self.width(of: inspector) : nil,
      windowWidth: window?.frame.width)
  }

  /// Whether the sidebar and the inspector show, as in the tab this one opened beside, until
  /// the window keeps it as its own (`opened`). Read from the window's first pass: an inspector
  /// turned on after it opened at its narrowest.
  var opening: (sidebar: Bool, inspector: Bool)? {
    guard !hasOpened, let inherited else { return nil }
    return (inherited.sidebarShown, inherited.inspectorShown)
  }

  func opened() { hasOpened = true }

  /// `marker`'s column moved to the width it takes, if there is still one to take.
  func applyWidth(to marker: NSView, edge: HorizontalEdge) {
    let key: WritableKeyPath<WindowLayout, CGFloat?> =
      edge == .leading ? \.sidebarWidth : \.inspectorWidth
    guard let width = inherited?[keyPath: key], let (split, column) = marker.enclosingColumn,
      let index = split.arrangedSubviews.firstIndex(of: column),
      !split.isSubviewCollapsed(column), split.bounds.width > width,
      let window = marker.window, window.frame.width >= inherited?.windowWidth ?? 0
    else { return }
    // The sidebar's divider is the one after it, the inspector's the one before.
    let divider = edge == .leading ? index : index - 1
    guard split.arrangedSubviews.indices.dropLast().contains(divider) else { return }
    inherited?[keyPath: key] = nil
    split.setPosition(
      edge == .leading ? column.frame.minX + width : split.bounds.maxX - width,
      ofDividerAt: divider)
  }

  private static func width(of marker: NSView?) -> CGFloat? {
    guard let (split, column) = marker?.enclosingColumn, !column.isHidden,
      !split.isSubviewCollapsed(column), column.frame.width > 1
    else { return nil }
    return column.frame.width
  }
}

extension NSView {
  /// The nearest side-by-side split view around this view, and its column holding it. The
  /// nearest: the inspector's split view holds the sidebar's.
  var enclosingColumn: (NSSplitView, NSView)? {
    var view = superview
    while let current = view {
      if let split = current as? NSSplitView, split.isVertical,
        let column = split.arrangedSubviews.first(where: isDescendant(of:))
      {
        return (split, column)
      }
      view = current.superview
    }
    return nil
  }
}

/// Set in the background of the column on `edge`, names it to `columns` and opens it as wide
/// as the tab this one opened beside had it. The divider is moved itself: SwiftUI gives a new
/// window the width it last kept under that window's number (`AppWindow-3`), which wins over
/// the column's ideal one.
struct ColumnMarker: NSViewRepresentable {
  let columns: WindowColumns
  let edge: HorizontalEdge

  func makeNSView(context: Context) -> NSView {
    let marker = Marker(columns: columns, edge: edge)
    switch edge {
    case .leading: columns.sidebar = marker
    case .trailing: columns.inspector = marker
    }
    return marker
  }

  func updateNSView(_ view: NSView, context: Context) {}

  private final class Marker: NSView {
    private let columns: WindowColumns
    private let edge: HorizontalEdge

    init(columns: WindowColumns, edge: HorizontalEdge) {
      self.columns = columns
      self.edge = edge
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil { columns.applyWidth(to: self, edge: edge) }
    }

    /// Again once the split view has its columns and its size.
    override func layout() {
      super.layout()
      if window != nil { columns.applyWidth(to: self, edge: edge) }
    }
  }
}

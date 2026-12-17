import AppKit
import SupportKitTestHost
import Testing

@testable import Drakar

/// A new tab opens with the columns of the tab beside it.
@MainActor
@Suite("The columns a new tab takes")
struct WindowColumnsTests {
  /// Sidebar, page and inspector as SwiftUI nests them: the inspector's split view holds the
  /// sidebar's.
  @MainActor private struct Columns {
    let window: NSWindow
    let sidebar = NSView()
    let inspector = NSView()

    init(width: CGFloat, sidebarWidth: CGFloat, inspectorWidth: CGFloat) {
      window = HostedWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 300))
      let inner = Self.split(width: width - inspectorWidth, sidebar, NSView())
      let outer = Self.split(width: width, inner, inspector)
      window.contentView?.addSubview(outer)
      inner.setPosition(sidebarWidth, ofDividerAt: 0)
      outer.setPosition(width - inspectorWidth, ofDividerAt: 0)
      inner.setPosition(sidebarWidth, ofDividerAt: 0)
    }

    /// Inside `column`, as the marker is.
    func marker(in column: NSView) -> NSView {
      let marker = NSView()
      column.addSubview(marker)
      return marker
    }

    private static func split(width: CGFloat, _ views: NSView...) -> NSSplitView {
      let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: width, height: 300))
      split.isVertical = true
      split.dividerStyle = .thin
      for view in views { split.addArrangedSubview(view) }
      split.adjustSubviews()
      return split
    }
  }

  @Test func aLayoutIsReadOffTheColumnsThemselves() {
    let shown = Columns(width: 1200, sidebarWidth: 300, inspectorWidth: 350)
    let columns = WindowColumns()
    columns.window = shown.window
    columns.sidebar = shown.marker(in: shown.sidebar)
    let inspector = shown.marker(in: shown.inspector)
    columns.inspector = inspector
    columns.inspectorShown = true
    let layout = columns.layout
    #expect(layout.sidebarWidth == shown.sidebar.frame.width)
    #expect(abs((layout.sidebarWidth ?? 0) - 300) < 2)
    #expect(abs((layout.inspectorWidth ?? 0) - 350) < 2)
    #expect(layout.windowWidth == shown.window.frame.width)

    columns.sidebarShown = false
    #expect(columns.layout.sidebarWidth == nil)
  }

  @Test func theWidthsAreTakenOnce() {
    let tab = Columns(width: 1200, sidebarWidth: 240, inspectorWidth: 320)
    let columns = WindowColumns(
      inheriting: WindowLayout(
        inspectorShown: true, sidebarWidth: 400, inspectorWidth: 250,
        windowWidth: tab.window.frame.width))
    let sidebar = tab.marker(in: tab.sidebar)
    let inspector = tab.marker(in: tab.inspector)
    columns.applyWidth(to: inspector, edge: .trailing)
    columns.applyWidth(to: sidebar, edge: .leading)
    #expect(abs(tab.sidebar.frame.width - 400) < 2)
    #expect(abs(tab.inspector.frame.width - 250) < 2)

    // What the person drags it to afterwards stays.
    (tab.sidebar.superview as? NSSplitView)?.setPosition(200, ofDividerAt: 0)
    columns.applyWidth(to: sidebar, edge: .leading)
    #expect(abs(tab.sidebar.frame.width - 200) < 2)
  }

  /// SwiftUI makes the tab's window at a size of its own first.
  @Test func theWidthsWaitForTheWindowToHaveItsSize() {
    let tab = Columns(width: 900, sidebarWidth: 240, inspectorWidth: 320)
    let columns = WindowColumns(
      inheriting: WindowLayout(sidebarWidth: 400, windowWidth: 1200))
    columns.applyWidth(to: tab.marker(in: tab.sidebar), edge: .leading)
    #expect(abs(tab.sidebar.frame.width - 240) < 2)
  }

  @Test func theOpeningColumnsHoldUntilTheWindowKeepsThem() throws {
    let columns = WindowColumns(
      inheriting: WindowLayout(sidebarShown: false, inspectorShown: true))
    let opening = try #require(columns.opening)
    #expect(opening == (sidebar: false, inspector: true))
    columns.opened()
    #expect(columns.opening == nil)
    #expect(WindowColumns().opening == nil)
  }
}

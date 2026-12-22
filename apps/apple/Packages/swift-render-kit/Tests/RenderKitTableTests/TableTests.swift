#if os(macOS)
  import AppKit
  import RenderKitTable
  import Testing

  @Test @MainActor func scrollingAndReloadStayBounded() {
    let columns = [
      RenderColumn("Account", width: 160), RenderColumn("Amount", width: 90, trailing: true),
    ]
    var seen = Set<Int>()
    let view = RenderTableView(rowCount: 1_000_000, columns: columns) { row, col in
      seen.insert(row)
      return col == 0 ? "Écriture \(row)" : "12,34 €"
    }
    view.frame = NSRect(x: 0, y: 0, width: 300, height: 400)
    view.layoutSubtreeIfNeeded()
    #expect(seen.contains(0))
    view.scroll.contentView.scroll(
      to: NSPoint(x: 0, y: 26_000_000 - view.scroll.contentView.bounds.height))
    #expect(seen.contains(999_999))
    #expect(seen.count < 50)
    view.select(999_999)
    #expect(view.selectedRow == 999_999)
    view.reload(rowCount: 0, columns: columns) { _, _ in
      Issue.record("empty table requested a cell")
      return ""
    }
    view.layoutSubtreeIfNeeded()
    #expect(view.selectedRow == nil)
    #expect(view.layoutCount == 0)
  }
#endif

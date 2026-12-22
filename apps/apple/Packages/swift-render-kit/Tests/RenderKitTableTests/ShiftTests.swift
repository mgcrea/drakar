#if os(macOS)
  import AppKit
  import RenderKitTable
  import Testing

  @Test @MainActor func shiftedRowsValidateSurvivorsAndMoveSelection() {
    let columns = [RenderColumn("Message", width: 130)]
    let table = RenderTableView(rowCount: 6, columns: columns) { row, _ in "old \(row)" }
    table.frame = NSRect(x: 0, y: 0, width: 240, height: 360)
    table.layoutSubtreeIfNeeded()
    #expect(table.layoutCount == 6)
    table.select(4)
    var requests: [Int] = []
    table.shiftRows(by: 2, keep: { old, new in
      #expect(old == new + 2)
      return old != 3
    }) { row, _ in
      requests.append(row)
      return "new \(row)"
    }
    #expect(requests == [1, 4, 5])
    #expect(table.selectedRow == 2)
    requests.removeAll()
    table.shiftRows(by: 0, keep: { _, new in new != 2 }) { row, _ in
      requests.append(row)
      return "changed"
    }
    #expect(requests == [2])
    requests.removeAll()
    table.shiftRows(by: 6, keep: { _, _ in
      Issue.record("No old row survived")
      return true
    }) { row, _ in
      requests.append(row)
      return "replacement"
    }
    #expect(requests == Array(0..<6))
    #expect(table.selectedRow == nil)
  }
#endif

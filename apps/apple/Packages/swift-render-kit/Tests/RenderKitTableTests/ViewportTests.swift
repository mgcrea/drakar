import CoreGraphics
import RenderKitTable
import Testing

// TableViewport lays rows top to bottom (flipped, no header) and columns left to right.
// Row i covers [i * rowHeight, (i + 1) * rowHeight); column j covers [x_j, x_j + widths[j]).
// A rect covers [minX, maxX) × [minY, maxY). Every rect here spans the content on the other
// axis, so the expectations hold whether or not an implementation intersects both axes.

private func band(_ viewport: TableViewport, y: CGFloat, height: CGFloat) -> CGRect {
  CGRect(x: 0, y: y, width: viewport.size.width, height: height)
}

private func strip(_ viewport: TableViewport, x: CGFloat, width: CGFloat) -> CGRect {
  CGRect(x: x, y: 0, width: width, height: viewport.size.height)
}

/// Deterministic generator (64-bit LCG) so the large-table samples are the same on every run.
private struct LCG {
  var state: UInt64
  mutating func next(below bound: Int) -> Int {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Int((state >> 33) % UInt64(bound))
  }
}

// MARK: - Size

@Test func sizeIsTheSumOfWidthsByTheRowsHeight() {
  let viewport = TableViewport(rowCount: 7, rowHeight: 20, widths: [100, 50.5, 0.25])
  #expect(viewport.size == CGSize(width: 150.75, height: 140))
}

@Test func zeroRowsHaveNoHeightAndNoRows() {
  let viewport = TableViewport(rowCount: 0, rowHeight: 20, widths: [100, 40])
  #expect(viewport.size == CGSize(width: 140, height: 0))
  #expect(viewport.rows(in: CGRect(x: 0, y: 0, width: 140, height: 500)).isEmpty)
  #expect(viewport.rows(in: CGRect(x: 0, y: -50, width: 140, height: 100)).isEmpty)
  #expect(viewport.row(at: 0) == nil)
  #expect(viewport.row(at: 10) == nil)
}

@Test func zeroColumnsHaveNoWidthAndNoColumns() {
  let viewport = TableViewport(rowCount: 3, rowHeight: 20, widths: [])
  #expect(viewport.size == CGSize(width: 0, height: 60))
  #expect(viewport.columns(in: CGRect(x: 0, y: 0, width: 500, height: 60)).isEmpty)
  #expect(viewport.columns(in: CGRect(x: -50, y: 0, width: 100, height: 60)).isEmpty)
}

// MARK: - row(at:)

@Test func rowAtUsesHalfOpenBounds() {
  let viewport = TableViewport(rowCount: 3, rowHeight: 20, widths: [100])
  #expect(viewport.row(at: 0) == 0)
  #expect(viewport.row(at: -0.0) == 0)
  #expect(viewport.row(at: 10) == 0)
  #expect(viewport.row(at: CGFloat(20).nextDown) == 0)
  #expect(viewport.row(at: 20) == 1)
  #expect(viewport.row(at: 40) == 2)
  #expect(viewport.row(at: CGFloat(60).nextDown) == 2)
}

@Test func rowAtOutsideTheContentIsNil() {
  let viewport = TableViewport(rowCount: 3, rowHeight: 20, widths: [100])
  #expect(viewport.row(at: 60) == nil)
  #expect(viewport.row(at: 1_000) == nil)
  #expect(viewport.row(at: -0.25) == nil)
  #expect(viewport.row(at: CGFloat(0).nextDown) == nil)
  #expect(viewport.row(at: -1_000) == nil)
}

// MARK: - rows(in:)

@Test func rowsUseHalfOpenEdges() {
  let viewport = TableViewport(rowCount: 10, rowHeight: 20, widths: [100])
  // Ending exactly on a boundary leaves the next row out.
  #expect(viewport.rows(in: band(viewport, y: 0, height: 40)) == 0..<2)
  // Starting exactly on a boundary leaves the previous row out.
  #expect(viewport.rows(in: band(viewport, y: 40, height: 1)) == 2..<3)
  #expect(viewport.rows(in: band(viewport, y: 40, height: 20)) == 2..<3)
  // A sliver just before a boundary belongs to the row above it.
  #expect(viewport.rows(in: band(viewport, y: 39.75, height: 0.25)) == 1..<2)
  // Straddling one boundary touches both rows.
  #expect(viewport.rows(in: band(viewport, y: 39.75, height: 0.5)) == 1..<3)
  #expect(viewport.rows(in: band(viewport, y: 5, height: 40)) == 0..<3)
}

@Test func rowsClampToTheContent() {
  let viewport = TableViewport(rowCount: 10, rowHeight: 20, widths: [100])
  #expect(viewport.rows(in: band(viewport, y: -100, height: 400)) == 0..<10)
  #expect(viewport.rows(in: band(viewport, y: -100, height: 125)) == 0..<2)
  #expect(viewport.rows(in: band(viewport, y: 195, height: 100)) == 9..<10)
  #expect(viewport.rows(in: band(viewport, y: 0, height: 200)) == 0..<10)
}

@Test func rowsOutsideOrEmptyAreEmpty() {
  let viewport = TableViewport(rowCount: 10, rowHeight: 20, widths: [100])
  // Touching the content only at an edge is no intersection.
  #expect(viewport.rows(in: band(viewport, y: 200, height: 50)).isEmpty)
  #expect(viewport.rows(in: band(viewport, y: -50, height: 50)).isEmpty)
  #expect(viewport.rows(in: band(viewport, y: 500, height: 50)).isEmpty)
  #expect(viewport.rows(in: band(viewport, y: -500, height: 50)).isEmpty)
  // A rect of zero height covers no pixel.
  #expect(viewport.rows(in: band(viewport, y: 50, height: 0)).isEmpty)
  #expect(viewport.rows(in: band(viewport, y: 40, height: 0)).isEmpty)
}

// MARK: - columns(in:)

@Test func columnsUseHalfOpenEdgesOverUnevenWidths() {
  // Boundaries at 0, 100, 150.5, 150.75, 350.75.
  let viewport = TableViewport(rowCount: 2, rowHeight: 20, widths: [100, 50.5, 0.25, 200])
  #expect(viewport.columns(in: strip(viewport, x: 0, width: 100)) == 0..<1)
  #expect(viewport.columns(in: strip(viewport, x: 100, width: 1)) == 1..<2)
  #expect(viewport.columns(in: strip(viewport, x: CGFloat(100).nextDown, width: 0.5)) == 0..<2)
  #expect(viewport.columns(in: strip(viewport, x: 150.5, width: 0.25)) == 2..<3)
  #expect(viewport.columns(in: strip(viewport, x: 150.6, width: 0.05)) == 2..<3)
  #expect(viewport.columns(in: strip(viewport, x: 150, width: 1)) == 1..<4)
  #expect(viewport.columns(in: strip(viewport, x: 120, width: 300)) == 1..<4)
}

@Test func columnsClampAndRejectMisses() {
  let viewport = TableViewport(rowCount: 2, rowHeight: 20, widths: [100, 50.5, 0.25, 200])
  #expect(viewport.columns(in: strip(viewport, x: -1_000, width: 5_000)) == 0..<4)
  #expect(viewport.columns(in: strip(viewport, x: -10, width: 20)) == 0..<1)
  #expect(viewport.columns(in: strip(viewport, x: 350, width: 100)) == 3..<4)
  #expect(viewport.columns(in: strip(viewport, x: 350.75, width: 100)).isEmpty)
  #expect(viewport.columns(in: strip(viewport, x: -100, width: 100)).isEmpty)
  #expect(viewport.columns(in: strip(viewport, x: 2_000, width: 10)).isEmpty)
  #expect(viewport.columns(in: strip(viewport, x: 120, width: 0)).isEmpty)
}

@Test func singleColumnAndSingleRow() {
  let viewport = TableViewport(rowCount: 1, rowHeight: 0.5, widths: [0.5])
  #expect(viewport.size == CGSize(width: 0.5, height: 0.5))
  #expect(viewport.rows(in: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)) == 0..<1)
  #expect(viewport.columns(in: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)) == 0..<1)
  #expect(viewport.row(at: 0.25) == 0)
  #expect(viewport.row(at: 0.5) == nil)
}

// MARK: - A million rows

@Test func millionRowsMapPointsToRows() {
  let count = 1_000_000
  let viewport = TableViewport(rowCount: count, rowHeight: 20, widths: [120, 80])
  #expect(viewport.size == CGSize(width: 200, height: 20_000_000))
  #expect(viewport.row(at: 19_999_999.75) == count - 1)
  #expect(viewport.row(at: 19_999_980) == count - 1)
  #expect(viewport.row(at: CGFloat(19_999_980).nextDown) == count - 2)
  #expect(viewport.row(at: 20_000_000) == nil)

  var random = LCG(state: 0x5EED)
  for _ in 0..<20_000 {
    let row = random.next(below: count)
    let top = CGFloat(row) * 20
    #expect(viewport.row(at: top) == row)
    #expect(viewport.row(at: top + 10) == row)
    #expect(viewport.row(at: top + 19.75) == row)
    // A 600-point viewport starting on a row edge, and one offset into it.
    #expect(viewport.rows(in: band(viewport, y: top, height: 600)) == row..<min(row + 30, count))
    #expect(
      viewport.rows(in: band(viewport, y: top + 5, height: 600)) == row..<min(row + 31, count))
  }
}

@Test func millionRowsTileWithoutGapsOrOverlap() {
  let count = 1_000_000
  let viewport = TableViewport(rowCount: count, rowHeight: 20, widths: [120])
  let page: CGFloat = 600
  var expectedLower = 0
  var y: CGFloat = 0
  while y < viewport.size.height {
    let rows = viewport.rows(in: band(viewport, y: y, height: page))
    #expect(rows.lowerBound == expectedLower)
    #expect(!rows.isEmpty)
    expectedLower = rows.upperBound
    y += page
  }
  #expect(expectedLower == count)
  #expect(viewport.rows(in: band(viewport, y: y, height: page)).isEmpty)
}

@Test func millionRowsWithFractionalHeight() {
  let count = 1_000_000
  let viewport = TableViewport(rowCount: count, rowHeight: 17.5, widths: [64])
  #expect(viewport.size.height == 17_500_000)
  var random = LCG(state: 42)
  for _ in 0..<20_000 {
    let row = random.next(below: count)
    let top = CGFloat(row) * 17.5
    #expect(viewport.row(at: top + 8.75) == row)
    #expect(viewport.rows(in: band(viewport, y: top + 1, height: 15.5)) == row..<(row + 1))
  }
  #expect(viewport.rows(in: band(viewport, y: 0, height: viewport.size.height)) == 0..<count)
}

@Test func nonBinaryRowHeightRespectsRoundedEdges() {
  let v = TableViewport(rowCount: 100, rowHeight: 26.1, widths: [100])
  for i in 1..<100 {
    let edge = CGFloat(i) * v.rowHeight
    #expect(v.row(at: edge) == i)
    #expect(v.row(at: edge.nextDown) == i - 1)
  }
}

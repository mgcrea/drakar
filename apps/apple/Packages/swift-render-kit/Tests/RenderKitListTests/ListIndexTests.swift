import CoreGraphics
import Testing

import RenderKitList

/// Plain arrays and linear scans: what `ListIndex` must agree with.
private struct NaiveList {
  var ids: [Int] = []
  var heights: [CGFloat] = []

  var count: Int { heights.count }
  var height: CGFloat { heights.reduce(0, +) }

  func offset(of index: Int) -> CGFloat { heights[..<index].reduce(0, +) }

  /// The row whose half-open span `[top, top + height)` holds `y`.
  func index(at y: CGFloat) -> Int? {
    var top: CGFloat = 0
    for (row, rowHeight) in heights.enumerated() {
      if y >= top && y < top + rowHeight { return row }
      top += rowHeight
    }
    return nil
  }

  /// Rows whose top is above the viewport's bottom and whose bottom is below its
  /// top; an empty viewport inside the content is the empty range at its row.
  func range(in viewport: Range<CGFloat>) -> Range<Int> {
    if heights.isEmpty { return 0..<0 }
    if viewport.lowerBound >= height { return count..<count }
    if viewport.upperBound <= 0 { return 0..<0 }
    let start = index(at: max(viewport.lowerBound, 0)) ?? 0
    if viewport.isEmpty { return start..<start }
    var end = start
    var top = offset(of: start)
    while end < count && top < viewport.upperBound {
      top += heights[end]
      end += 1
    }
    return start..<end
  }
}

/// SplitMix64, so a failing seed replays.
private struct SeededGenerator: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}

/// Quarter-point heights: sums stay exact in binary floating point, so every
/// comparison below can be exact, edges included.
private func randomHeight(_ rng: inout SeededGenerator) -> CGFloat {
  CGFloat(Int.random(in: 1...160, using: &rng)) / 4
}

private func expectMatches(
  _ index: ListIndex<Int>, _ naive: NaiveList, _ rng: inout SeededGenerator,
  sourceLocation: SourceLocation = #_sourceLocation
) {
  #expect(index.count == naive.count, sourceLocation: sourceLocation)
  #expect(index.height == naive.height, sourceLocation: sourceLocation)
  #expect(index.offset(of: naive.count) == naive.height, sourceLocation: sourceLocation)

  var probes: [CGFloat] = [-1, -0.25, 0, naive.height, naive.height + 0.25, naive.height.nextDown]
  for row in 0..<naive.count {
    let id = naive.ids[row]
    #expect(index.id(at: row) == id, sourceLocation: sourceLocation)
    #expect(index.index(of: id) == row, sourceLocation: sourceLocation)

    let top = naive.offset(of: row)
    let bottom = top + naive.heights[row]
    #expect(index.offset(of: row) == top, sourceLocation: sourceLocation)
    // Offset roundtrip: a row's own top lands in it, its bottom does not.
    #expect(index.index(at: index.offset(of: row)) == row, sourceLocation: sourceLocation)
    #expect(index.index(at: index.offset(of: row + 1).nextDown) == row, sourceLocation: sourceLocation)
    if row + 1 < naive.count {
      #expect(index.index(at: index.offset(of: row + 1)) == row + 1, sourceLocation: sourceLocation)
    }
    probes += [top, top.nextDown, top.nextUp, (top + bottom) / 2, bottom.nextDown, bottom]
  }
  for y in probes {
    #expect(index.index(at: y) == naive.index(at: y), "y = \(y)", sourceLocation: sourceLocation)
  }

  // Viewports with bounds on row edges, just off them, between them and past
  // both ends, empty ones included.
  for _ in 0..<24 {
    let a = probes.randomElement(using: &rng)! + CGFloat(Int.random(in: -2...2, using: &rng)) / 8
    let b = probes.randomElement(using: &rng)! + CGFloat(Int.random(in: -2...2, using: &rng)) / 8
    let viewport = min(a, b)..<max(a, b)
    #expect(
      index.range(in: viewport) == naive.range(in: viewport), "viewport \(viewport)",
      sourceLocation: sourceLocation)
  }
}

@Suite struct ListIndexTests {
  @Test func emptyIndex() {
    let index = ListIndex<Int>()
    #expect(index.count == 0)
    #expect(index.height == 0)
    #expect(index.offset(of: 0) == 0)
    #expect(index.index(at: 0) == nil)
    #expect(index.index(at: -1) == nil)
    #expect(index.index(of: 0) == nil)
    #expect(index.range(in: 0..<100) == 0..<0)
    #expect(index.range(in: -10..<10) == 0..<0)
  }

  @Test func halfOpenFractionalEdges() {
    var index = ListIndex<Int>()
    index.append(id: 7, height: 10.5)
    index.append(id: 3, height: 0.25)
    index.append(id: 9, height: 3.75)
    #expect(index.height == 14.5)
    #expect([0, 1, 2, 3].map { index.offset(of: $0) } == [0, 10.5, 10.75, 14.5])
    #expect([0, 1, 2].map { index.id(at: $0) } == [7, 3, 9])

    // Each row owns its top and not its bottom.
    #expect(index.index(at: 0) == 0)
    #expect(index.index(at: -0.0) == 0)
    #expect(index.index(at: -CGFloat.leastNonzeroMagnitude) == nil)
    #expect(index.index(at: CGFloat(10.5).nextDown) == 0)
    #expect(index.index(at: 10.5) == 1)
    #expect(index.index(at: 10.625) == 1)
    #expect(index.index(at: CGFloat(10.75).nextDown) == 1)
    #expect(index.index(at: 10.75) == 2)
    #expect(index.index(at: CGFloat(14.5).nextDown) == 2)
    #expect(index.index(at: 14.5) == nil)

    // A viewport's bottom edge is exclusive: a row starting there is out.
    #expect(index.range(in: 10.25..<10.5) == 0..<1)
    #expect(index.range(in: 10.25..<CGFloat(10.5).nextUp) == 0..<2)
    #expect(index.range(in: 10.5..<10.75) == 1..<2)
    #expect(index.range(in: CGFloat(10.5).nextDown..<10.75) == 0..<2)
    #expect(index.range(in: 10.5..<10.5) == 1..<1)
    #expect(index.range(in: 0..<14.5) == 0..<3)
    #expect(index.range(in: -5..<0) == 0..<0)
    #expect(index.range(in: -5..<0.25) == 0..<1)
    #expect(index.range(in: 14.5..<20) == 3..<3)
    #expect(index.range(in: CGFloat(14.5).nextDown..<20) == 2..<3)
    #expect(index.range(in: -100..<100) == 0..<3)
  }

  @Test func updateMovesLaterOffsets() {
    var index = ListIndex<Int>()
    for id in 0..<5 { index.append(id: id, height: 1.5) }
    index.update(at: 1, height: 0.25)
    #expect(index.height == 6.25)
    #expect((0...5).map { index.offset(of: $0) } == [0, 1.5, 1.75, 3.25, 4.75, 6.25])
    #expect(index.index(at: 1.75) == 2)
    #expect(index.index(at: CGFloat(1.75).nextDown) == 1)
    index.update(at: 1, height: 0.25)  // unchanged height
    #expect(index.height == 6.25)
  }

  @Test func truncateDropsIDsAndAllowsThemBack() {
    var index = ListIndex<Int>()
    for id in 0..<6 { index.append(id: id, height: CGFloat(id + 1) / 2) }
    index.truncate(to: 2)
    #expect(index.count == 2)
    #expect(index.height == 1.5)
    #expect(index.index(of: 1) == 1)
    #expect(index.index(of: 2) == nil)
    #expect(index.index(of: 5) == nil)
    #expect(index.index(at: 1.5) == nil)

    index.append(id: 5, height: 0.75)
    #expect(index.index(of: 5) == 2)
    #expect(index.id(at: 2) == 5)
    #expect(index.offset(of: 2) == 1.5)
    #expect(index.height == 2.25)

    index.truncate(to: 3)  // no-op
    #expect(index.count == 3)
    index.truncate(to: 0)
    #expect(index.count == 0)
    #expect(index.height == 0)
    #expect(index.index(at: 0) == nil)
  }

  @Test(arguments: [1, 2, 3, 42, 2026, 0xDEAD_BEEF] as [UInt64])
  func randomizedAgainstNaive(seed: UInt64) {
    var rng = SeededGenerator(state: seed)
    var index = ListIndex<Int>()
    var naive = NaiveList()
    var nextID = 0

    for _ in 0..<400 {
      switch Int.random(in: 0..<10, using: &rng) {
      case 0..<5:
        // Appends sometimes come in bursts so the tree crosses powers of two.
        for _ in 0..<Int.random(in: 1...9, using: &rng) {
          let rowHeight = randomHeight(&rng)
          index.append(id: nextID, height: rowHeight)
          naive.ids.append(nextID)
          naive.heights.append(rowHeight)
          nextID += 1
        }
      case 5..<8 where naive.count > 0:
        let row = Int.random(in: 0..<naive.count, using: &rng)
        let rowHeight = randomHeight(&rng)
        index.update(at: row, height: rowHeight)
        naive.heights[row] = rowHeight
      case 8..<10:
        let n = Int.random(in: 0...naive.count, using: &rng)
        let dropped = naive.ids[n...]
        index.truncate(to: n)
        naive.ids.removeSubrange(n...)
        naive.heights.removeSubrange(n...)
        for id in dropped { #expect(index.index(of: id) == nil) }
        // Reuse dropped ids so a stale position would show.
        nextID = (naive.ids.last ?? -1) + 1
      default:
        continue
      }
      expectMatches(index, naive, &rng)
    }
  }
}

@Test func shrinkingLargeRowsPreservesSmallNeighbors() {
  var rows = ListIndex<Int>()
  rows.append(id: 1, height: 1e16)
  rows.append(id: 2, height: 1)
  rows.update(at: 0, height: 1)
  #expect(rows.height == 2)
  #expect(rows.index(at: 1) == 1)
}

@Test func droppingTheHeadKeepsTheOtherRows() {
  var index = ListIndex<Int>()
  var heights: [Int: CGFloat] = [:]
  var ids: [Int] = []
  var next = 0
  func add(_ n: Int) {
    for _ in 0..<n {
      let height = CGFloat(10 + next * 7 % 31)
      index.append(id: next, height: height)
      heights[next] = height
      ids.append(next)
      next += 1
    }
  }
  add(40)
  for n in [1, 0, 3, 16, 5, 30] {
    index.removeFirst(n)
    ids.removeFirst(n)
    add(9)
    index.update(at: 2, height: 99)
    heights[ids[2]] = 99
    var y: CGFloat = 0
    for (i, id) in ids.enumerated() {
      #expect(index.index(of: id) == i && index.id(at: i) == id)
      #expect(index.offset(of: i) == y)
      #expect(index.index(at: y) == i)
      y += heights[id]!
    }
    #expect(index.height == y && index.count == ids.count)
    #expect(index.index(of: ids[0] - 1) == nil)
  }
  index.removeFirst(index.count)
  #expect(index.height == 0 && index.count == 0)
  index.append(id: 0, height: 5)
  #expect(index.index(of: 0) == 0 && index.height == 5)
}

import CoreGraphics
import RenderKitList
import Testing

// MARK: - Deterministic randomness

/// SplitMix64: small, fast and fully deterministic across runs and platforms.
private struct SplitMix64: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}

// MARK: - Linear oracle

/// Reference model: every query is a straightforward linear scan.
/// Heights are integer-valued so every sum is exact in Double and
/// results can be compared with `==`.
private struct Oracle {
  var ids: [String] = []
  var heights: [CGFloat] = []

  var count: Int { heights.count }
  var height: CGFloat { heights.reduce(0, +) }

  mutating func append(id: String, height: CGFloat) {
    ids.append(id)
    heights.append(height)
  }

  mutating func update(at index: Int, height: CGFloat) {
    heights[index] = height
  }

  func offset(of index: Int) -> CGFloat {
    heights[0..<index].reduce(0, +)
  }

  func index(at y: CGFloat) -> Int? {
    var top: CGFloat = 0
    for (i, h) in heights.enumerated() {
      if y >= top && y < top + h { return i }
      top += h
    }
    return nil
  }

  func index(of id: String) -> Int? {
    ids.firstIndex(of: id)
  }

  /// Rows whose half-open span `[top, top + h)` intersects the viewport.
  /// `nil` means no row intersects.
  func range(in viewport: Range<CGFloat>) -> Range<Int>? {
    var lo: Int?
    var hi = 0
    var top: CGFloat = 0
    for (i, h) in heights.enumerated() {
      if top < viewport.upperBound && top + h > viewport.lowerBound {
        if lo == nil { lo = i }
        hi = i + 1
      }
      top += h
    }
    return lo.map { $0..<hi }
  }
}

// MARK: - Helpers

private func makeIndex(_ heights: [CGFloat]) -> ListIndex<String> {
  var index = ListIndex<String>()
  for (i, h) in heights.enumerated() {
    index.append(id: "row-\(i)", height: h)
  }
  return index
}

private func randomHeight(_ rng: inout SplitMix64) -> CGFloat {
  CGFloat(Int.random(in: 1...200, using: &rng))
}

/// Full comparison of every query against the oracle.
private func expectMatches(
  _ index: ListIndex<String>,
  _ oracle: Oracle,
  rng: inout SplitMix64,
  sourceLocation: SourceLocation = #_sourceLocation
) {
  #expect(index.count == oracle.count, sourceLocation: sourceLocation)
  #expect(index.height == oracle.height, sourceLocation: sourceLocation)

  // offset(of:) for every index, including `count`.
  for i in 0...oracle.count {
    #expect(
      index.offset(of: i) == oracle.offset(of: i), "offset(of: \(i))",
      sourceLocation: sourceLocation)
  }

  // index(of:) for every id plus a few missing ones.
  for (i, id) in oracle.ids.enumerated() {
    #expect(index.index(of: id) == i, "index(of: \(id))", sourceLocation: sourceLocation)
  }
  #expect(index.index(of: "missing") == nil, sourceLocation: sourceLocation)
  #expect(index.index(of: "row-\(oracle.count + 1000)") == nil, sourceLocation: sourceLocation)

  // index(at:) at every boundary, just around it, and at random points.
  let total = oracle.height
  var probes: [CGFloat] = [-1000, -1, -0.5, 0, total - 0.5, total, total + 0.5, total + 1000]
  for i in 0...oracle.count {
    let top = oracle.offset(of: i)
    probes += [top, top - 0.25, top + 0.25]
  }
  for _ in 0..<32 {
    probes.append(CGFloat(Double.random(in: -10...(Double(total) + 10), using: &rng)))
  }
  for y in probes {
    #expect(
      index.index(at: y) == oracle.index(at: y), "index(at: \(y))", sourceLocation: sourceLocation)
  }

  // range(in:) for random non-empty viewports, some hanging off either end.
  for _ in 0..<32 {
    let a = Double.random(in: -50...(Double(total) + 50), using: &rng)
    let length = Double.random(in: 0.5...max(1, Double(total) / 3), using: &rng)
    let viewport = CGFloat(a)..<CGFloat(a + length)
    expectRange(index, oracle, viewport, sourceLocation: sourceLocation)
  }
  // Viewports aligned exactly on row boundaries.
  if oracle.count > 0 {
    for _ in 0..<16 {
      let i = Int.random(in: 0..<oracle.count, using: &rng)
      let j = Int.random(in: (i + 1)...oracle.count, using: &rng)
      let viewport = oracle.offset(of: i)..<oracle.offset(of: j)
      expectRange(index, oracle, viewport, sourceLocation: sourceLocation)
    }
  }
}

private func expectRange(
  _ index: ListIndex<String>,
  _ oracle: Oracle,
  _ viewport: Range<CGFloat>,
  sourceLocation: SourceLocation = #_sourceLocation
) {
  let actual = index.range(in: viewport)
  if let expected = oracle.range(in: viewport) {
    #expect(actual == expected, "range(in: \(viewport))", sourceLocation: sourceLocation)
  } else {
    #expect(
      actual.isEmpty, "range(in: \(viewport)) should be empty, got \(actual)",
      sourceLocation: sourceLocation)
  }
}

// MARK: - Tests

@Suite("ListIndex<String>")
struct StringIndexTests {

  // MARK: Empty

  @Test func emptyIndex() {
    let index = ListIndex<String>()
    #expect(index.count == 0)
    #expect(index.height == 0)
    #expect(index.offset(of: 0) == 0)
    #expect(index.index(at: 0) == nil)
    #expect(index.index(at: -1) == nil)
    #expect(index.index(at: 10) == nil)
    #expect(index.index(of: "anything") == nil)
    #expect(index.range(in: 0..<100).isEmpty)
    #expect(index.range(in: -100..<100).isEmpty)
  }

  // MARK: Append

  @Test func appendAccumulatesCountAndHeight() {
    var index = ListIndex<String>()
    index.append(id: "a", height: 10)
    #expect(index.count == 1)
    #expect(index.height == 10)
    index.append(id: "b", height: 20)
    index.append(id: "c", height: 30)
    #expect(index.count == 3)
    #expect(index.height == 60)
  }

  @Test func offsetsArePrefixSums() {
    let index = makeIndex([10, 20, 30, 40])
    #expect(index.offset(of: 0) == 0)
    #expect(index.offset(of: 1) == 10)
    #expect(index.offset(of: 2) == 30)
    #expect(index.offset(of: 3) == 60)
    #expect(index.offset(of: 4) == 100)  // offset(of: count) == height
    #expect(index.offset(of: index.count) == index.height)
  }

  @Test func fractionalHeights() {
    let index = makeIndex([0.5, 1.25, 2.25])
    #expect(index.height == 4)
    #expect(index.offset(of: 1) == 0.5)
    #expect(index.offset(of: 2) == 1.75)
    #expect(index.index(at: 0.49) == 0)
    #expect(index.index(at: 0.5) == 1)
    #expect(index.index(at: 1.75) == 2)
    #expect(index.index(at: 4) == nil)
  }

  // MARK: index(at:)

  @Test func indexAtIsHalfOpen() {
    let index = makeIndex([10, 20, 30])
    #expect(index.index(at: 0) == 0)
    #expect(index.index(at: 9.999) == 0)
    #expect(index.index(at: 10) == 1)  // top of a row belongs to that row
    #expect(index.index(at: 29.5) == 1)
    #expect(index.index(at: 30) == 2)
    #expect(index.index(at: 59.999) == 2)
    #expect(index.index(at: 60) == nil)  // height itself is outside
  }

  @Test func indexAtOutsideIsNil() {
    let index = makeIndex([10, 20, 30])
    #expect(index.index(at: -0.001) == nil)
    #expect(index.index(at: -100) == nil)
    #expect(index.index(at: 60.001) == nil)
    #expect(index.index(at: 1_000_000) == nil)
    #expect(index.index(at: -.infinity) == nil)
    #expect(index.index(at: .infinity) == nil)
  }

  @Test func singleRow() {
    let index = makeIndex([42])
    #expect(index.index(at: 0) == 0)
    #expect(index.index(at: 41.9) == 0)
    #expect(index.index(at: 42) == nil)
    #expect(index.range(in: 0..<1) == 0..<1)
    #expect(index.range(in: -10..<100) == 0..<1)
    #expect(index.range(in: 42..<50).isEmpty)
  }

  // MARK: index(of:)

  @Test func indexOfFindsIds() {
    var index = ListIndex<String>()
    index.append(id: "zeta", height: 5)
    index.append(id: "alpha", height: 5)
    index.append(id: "mid", height: 5)
    #expect(index.index(of: "zeta") == 0)
    #expect(index.index(of: "alpha") == 1)
    #expect(index.index(of: "mid") == 2)
    #expect(index.index(of: "nope") == nil)
    #expect(index.index(of: "") == nil)
  }

  @Test func indexOfSurvivesUpdates() {
    var index = makeIndex([10, 20, 30])
    index.update(at: 1, height: 99)
    #expect(index.index(of: "row-0") == 0)
    #expect(index.index(of: "row-1") == 1)
    #expect(index.index(of: "row-2") == 2)
  }

  // MARK: update(at:height:)

  @Test func updateShiftsLaterOffsets() {
    var index = makeIndex([10, 20, 30, 40])
    index.update(at: 1, height: 5)
    #expect(index.count == 4)
    #expect(index.height == 85)
    #expect(index.offset(of: 0) == 0)
    #expect(index.offset(of: 1) == 10)
    #expect(index.offset(of: 2) == 15)
    #expect(index.offset(of: 3) == 45)
    #expect(index.offset(of: 4) == 85)
    #expect(index.index(at: 14.9) == 1)
    #expect(index.index(at: 15) == 2)
  }

  @Test func updateFirstAndLast() {
    var index = makeIndex([10, 20, 30])
    index.update(at: 0, height: 100)
    #expect(index.offset(of: 1) == 100)
    #expect(index.height == 150)
    index.update(at: 2, height: 1)
    #expect(index.offset(of: 2) == 120)
    #expect(index.height == 121)
    #expect(index.index(at: 120.5) == 2)
    #expect(index.index(at: 121) == nil)
  }

  @Test func updateToSameHeightIsNoOp() {
    var index = makeIndex([10, 20, 30])
    index.update(at: 1, height: 20)
    #expect(index.height == 60)
    #expect(index.offset(of: 2) == 30)
  }

  @Test func appendAfterUpdate() {
    var index = makeIndex([10, 20])
    index.update(at: 0, height: 50)
    index.append(id: "late", height: 5)
    #expect(index.count == 3)
    #expect(index.offset(of: 2) == 70)
    #expect(index.height == 75)
    #expect(index.index(of: "late") == 2)
    #expect(index.index(at: 72) == 2)
  }

  // MARK: range(in:)

  @Test func rangeCoversIntersectingRows() {
    let index = makeIndex([10, 20, 30, 40])  // tops: 0, 10, 30, 60; height 100
    #expect(index.range(in: 0..<100) == 0..<4)
    #expect(index.range(in: 0..<10) == 0..<1)  // upper bound is exclusive
    #expect(index.range(in: 0..<10.5) == 0..<2)
    #expect(index.range(in: 10..<30) == 1..<2)
    #expect(index.range(in: 9.5..<30.5) == 0..<3)
    #expect(index.range(in: 35..<36) == 2..<3)
    #expect(index.range(in: 60..<100) == 3..<4)
  }

  @Test func rangeClampsToContent() {
    let index = makeIndex([10, 20, 30, 40])
    #expect(index.range(in: -50..<5) == 0..<1)
    #expect(index.range(in: 95..<500) == 3..<4)
    #expect(index.range(in: -1000..<1000) == 0..<4)
  }

  @Test func rangeOutsideContentIsEmpty() {
    let index = makeIndex([10, 20, 30, 40])
    #expect(index.range(in: -50..<0).isEmpty)
    #expect(index.range(in: -50..<(-1)).isEmpty)
    #expect(index.range(in: 100..<200).isEmpty)
    #expect(index.range(in: 150..<200).isEmpty)
  }

  @Test func rangeIsWithinBounds() {
    let index = makeIndex([10, 20, 30, 40])
    for viewport in [-50.0..<0, 100..<200, 0..<0, 50..<50, -10..<1000] as [Range<CGFloat>] {
      let r = index.range(in: viewport)
      #expect(r.lowerBound >= 0)
      #expect(r.upperBound <= index.count)
    }
  }

  // MARK: Value semantics

  @Test func copiesAreIndependent() {
    var a = makeIndex([10, 20, 30])
    let b = a
    a.update(at: 0, height: 100)
    a.append(id: "extra", height: 1)
    #expect(b.count == 3)
    #expect(b.height == 60)
    #expect(b.offset(of: 1) == 10)
    #expect(b.index(of: "extra") == nil)
    #expect(a.count == 4)
    #expect(a.height == 151)
  }

  @Test func isSendable() async {
    let index = makeIndex([10, 20, 30])
    let height = await Task.detached { index.height }.value
    #expect(height == 60)
  }

  // MARK: Randomized comparison against the linear oracle

  @Test(arguments: [UInt64(1), 2, 3, 42, 0xD5A4_CAFE, 0xFEED_FACE_DEAD_BEEF])
  func randomizedAppendsMatchOracle(seed: UInt64) {
    var rng = SplitMix64(seed: seed)
    var index = ListIndex<String>()
    var oracle = Oracle()
    let n = Int.random(in: 1...300, using: &rng)
    for i in 0..<n {
      let h = randomHeight(&rng)
      index.append(id: "row-\(i)", height: h)
      oracle.append(id: "row-\(i)", height: h)
      // Check cheap invariants every step, full comparison periodically.
      #expect(index.count == oracle.count)
      #expect(index.height == oracle.height)
      if i % 37 == 0 { expectMatches(index, oracle, rng: &rng) }
    }
    expectMatches(index, oracle, rng: &rng)
  }

  @Test(arguments: [UInt64(7), 11, 99, 1234, 0xBAD_C0DE, 0x0123_4567_89AB_CDEF])
  func randomizedMixedOperationsMatchOracle(seed: UInt64) {
    var rng = SplitMix64(seed: seed)
    var index = ListIndex<String>()
    var oracle = Oracle()
    var nextID = 0
    for step in 0..<600 {
      if oracle.count == 0 || Int.random(in: 0..<3, using: &rng) == 0 {
        let h = randomHeight(&rng)
        let id = "id-\(nextID)-\(UInt32.random(in: .min ... .max, using: &rng))"
        nextID += 1
        index.append(id: id, height: h)
        oracle.append(id: id, height: h)
      } else {
        let i = Int.random(in: 0..<oracle.count, using: &rng)
        let h = randomHeight(&rng)
        index.update(at: i, height: h)
        oracle.update(at: i, height: h)
      }
      #expect(index.count == oracle.count)
      #expect(index.height == oracle.height)
      if step % 50 == 0 { expectMatches(index, oracle, rng: &rng) }
    }
    expectMatches(index, oracle, rng: &rng)
  }

  @Test(arguments: [UInt64(5), 17, 2026])
  func randomizedUniformHeightsMatchOracle(seed: UInt64) {
    // Many equal heights stress tie handling in binary searches.
    var rng = SplitMix64(seed: seed)
    let n = Int.random(in: 1...200, using: &rng)
    var index = ListIndex<String>()
    var oracle = Oracle()
    for i in 0..<n {
      index.append(id: "row-\(i)", height: 24)
      oracle.append(id: "row-\(i)", height: 24)
    }
    expectMatches(index, oracle, rng: &rng)
    for _ in 0..<50 {
      let i = Int.random(in: 0..<n, using: &rng)
      index.update(at: i, height: 1)
      oracle.update(at: i, height: 1)
    }
    expectMatches(index, oracle, rng: &rng)
  }

  @Test func largeIndexMatchesOracleAtSampledPoints() {
    var rng = SplitMix64(seed: 0x5EED)
    var index = ListIndex<String>()
    var oracle = Oracle()
    for i in 0..<5_000 {
      let h = randomHeight(&rng)
      index.append(id: "row-\(i)", height: h)
      oracle.append(id: "row-\(i)", height: h)
    }
    for _ in 0..<200 {
      let i = Int.random(in: 0..<oracle.count, using: &rng)
      let h = randomHeight(&rng)
      index.update(at: i, height: h)
      oracle.update(at: i, height: h)
    }
    // Precompute oracle prefix sums once to keep this test fast.
    var prefix: [CGFloat] = [0]
    for h in oracle.heights { prefix.append(prefix.last! + h) }
    #expect(index.count == oracle.count)
    #expect(index.height == prefix.last!)
    for _ in 0..<500 {
      let i = Int.random(in: 0...oracle.count, using: &rng)
      #expect(index.offset(of: i) == prefix[i])
      if i < oracle.count {
        let y = prefix[i] + CGFloat(Double.random(in: 0..<Double(oracle.heights[i]), using: &rng))
        #expect(index.index(at: y) == i)
        #expect(index.index(at: prefix[i]) == i)
        #expect(index.index(of: "row-\(i)") == i)
      }
    }
  }
}

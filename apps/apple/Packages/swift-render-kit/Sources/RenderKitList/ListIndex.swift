import CoreGraphics

/// Rows stacked top to bottom, each with an id and a positive height, indexed
/// by a Fenwick (binary indexed) tree so offsets and hit tests cost O(log n).
/// Height changes recompute affected sums in O(log² n) to avoid drift.
public struct ListIndex<ID: Hashable & Sendable>: Sendable {
  /// Each row's own height, 0-based.
  private var heights: [CGFloat] = []
  /// Fenwick tree, 1-based: `tree[i]` sums `heights[i - lowbit(i) ..< i]`.
  private var tree: [CGFloat] = [0]
  private var ids: [ID] = []
  /// Counted from the first row ever appended, so dropping the head leaves them alone.
  private var positions: [ID: Int] = [:]
  private var dropped = 0

  public private(set) var height: CGFloat = 0

  public init() {}

  public var count: Int { heights.count }

  public mutating func append(id: ID, height rowHeight: CGFloat) {
    precondition(rowHeight.isFinite && rowHeight > 0, "ListIndex heights must be positive")
    precondition(positions[id] == nil, "ListIndex ids must be unique: \(id)")
    let index = heights.count
    let node = index + 1
    // The new node covers rows node - lowbit(node) + 1 ... node, so it is the
    // new height plus the rows before it inside its span.
    heights.append(rowHeight)
    tree.append(nodeSum(node))
    ids.append(id)
    positions[id] = index + dropped
    height = prefix(count)
  }

  /// Keep the first n rows and their measurements. Removed IDs can be reused.
  public mutating func truncate(to n: Int) {
    precondition((0...count).contains(n))
    while heights.count > n {
      positions.removeValue(forKey: ids.removeLast())
      tree.removeLast()
      heights.removeLast()
    }
    height = prefix(n)
  }

  /// Drop the first n rows, as a bounded log does. The others keep their measurements.
  public mutating func removeFirst(_ n: Int) {
    precondition((0...count).contains(n))
    guard n > 0 else { return }
    for id in ids[..<n] { positions.removeValue(forKey: id) }
    ids.removeFirst(n)
    heights.removeFirst(n)
    dropped += n
    tree.removeLast(n)
    for node in tree.indices.dropFirst() { tree[node] = nodeSum(node) }
    height = prefix(count)
  }

  public mutating func update(at index: Int, height rowHeight: CGFloat) {
    precondition(heights.indices.contains(index), "ListIndex index out of range")
    precondition(rowHeight.isFinite && rowHeight > 0, "ListIndex heights must be positive")
    guard rowHeight != heights[index] else { return }
    heights[index] = rowHeight
    var node = index + 1
    while node < tree.count {
      tree[node] = nodeSum(node)
      node += node & -node
    }
    height = prefix(count)
  }

  /// The top of row `index`; `offset(of: count)` is the total height.
  public func offset(of index: Int) -> CGFloat {
    precondition(index >= 0 && index <= count, "ListIndex offset out of range")
    if index == count { return height }
    return prefix(index)
  }

  /// The row whose half-open span `[offset, offset + height)` holds `y`, or nil
  /// above the first row or at and below the end.
  public func index(at y: CGFloat) -> Int? {
    guard y >= 0, y < height, !heights.isEmpty else { return nil }
    // Rows whose top is at or above y: the last of them holds y.
    return min(rowsEnding(atOrBefore: y), count - 1)
  }

  public func id(at index: Int) -> ID { ids[index] }

  public func index(of id: ID) -> Int? { positions[id].map { $0 - dropped } }

  /// The rows that intersect `viewport`, clamped to the content.
  public func range(in viewport: Range<CGFloat>) -> Range<Int> {
    guard !heights.isEmpty else { return 0..<0 }
    if viewport.lowerBound >= height { return count..<count }
    if viewport.upperBound <= 0 { return 0..<0 }
    let start = index(at: max(viewport.lowerBound, 0)) ?? 0
    if viewport.isEmpty { return start..<start }
    // Rows whose top lies strictly above the viewport's bottom edge.
    let end = min(rowsStarting(before: viewport.upperBound) + 1, count)
    return start..<max(end, start)
  }

  // MARK: - Fenwick

  // Sum disjoint children directly. Subtracting large prefixes or adding
  // a nearly cancelling delta can erase the replacement height.
  private func nodeSum(_ node: Int) -> CGFloat {
    let start = node & (node - 1)
    var child = node - 1
    var sum = heights[child]
    while child > start {
      sum += tree[child]
      child &= child - 1
    }
    precondition(sum.isFinite)
    return sum
  }

  /// Sum of the first `n` rows' heights.
  private func prefix(_ n: Int) -> CGFloat {
    // Accumulate in the same order as the search so exact edges round identically.
    guard n > 0 else { return 0 }
    return prefix(n & (n - 1)) + tree[n]
  }

  private func rowsEnding(atOrBefore y: CGFloat) -> Int { descend(y, <=) }
  private func rowsStarting(before y: CGFloat) -> Int { descend(y, <) }

  private func descend(_ y: CGFloat, _ fits: (CGFloat, CGFloat) -> Bool) -> Int {
    var position = 0
    var sum: CGFloat = 0
    var step = 1
    while step << 1 <= count { step <<= 1 }
    while step > 0 {
      let next = position + step
      if next <= count, fits(sum + tree[next], y) {
        position = next
        sum += tree[next]
      }
      step >>= 1
    }
    return position
  }
}

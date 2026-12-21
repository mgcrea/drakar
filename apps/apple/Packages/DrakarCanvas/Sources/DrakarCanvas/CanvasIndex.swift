import CoreGraphics

/// Rows stacked top to bottom, each with an id and a positive height, indexed
/// by a Fenwick (binary indexed) tree so offsets, hit tests and height changes
/// cost O(log n).
public struct CanvasIndex: Sendable {
  /// Each row's own height, 0-based.
  private var heights: [CGFloat] = []
  /// Fenwick tree, 1-based: `tree[i]` sums `heights[i - lowbit(i) ..< i]`.
  private var tree: [CGFloat] = [0]
  private var ids: [String] = []
  private var positions: [String: Int] = [:]

  public private(set) var height: CGFloat = 0

  public init() {}

  public var count: Int { heights.count }

  public mutating func append(id: String, height rowHeight: CGFloat) {
    precondition(rowHeight > 0, "CanvasIndex heights must be positive")
    precondition(positions[id] == nil, "CanvasIndex ids must be unique: \(id)")
    let index = heights.count
    let node = index + 1
    // The new node covers rows node - lowbit(node) + 1 ... node, so it is the
    // new height plus the rows before it inside its span.
    let spanStart = node - (node & -node)
    tree.append(rowHeight + prefix(index) - prefix(spanStart))
    heights.append(rowHeight)
    ids.append(id)
    positions[id] = index
    height += rowHeight
  }

  mutating func truncate(to n: Int) {
    while heights.count > n {
      positions.removeValue(forKey: ids.removeLast())
      tree.removeLast()
      heights.removeLast()
    }
    height = prefix(n)
  }

  public mutating func update(at index: Int, height rowHeight: CGFloat) {
    precondition(heights.indices.contains(index), "CanvasIndex index out of range")
    precondition(rowHeight > 0, "CanvasIndex heights must be positive")
    let delta = rowHeight - heights[index]
    guard delta != 0 else { return }
    heights[index] = rowHeight
    height += delta
    var node = index + 1
    while node < tree.count {
      tree[node] += delta
      node += node & -node
    }
  }

  /// The top of row `index`; `offset(of: count)` is the total height.
  public func offset(of index: Int) -> CGFloat {
    precondition(index >= 0 && index <= count, "CanvasIndex offset out of range")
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

  public func index(of id: String) -> Int? { positions[id] }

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

  /// Sum of the first `n` rows' heights.
  private func prefix(_ n: Int) -> CGFloat {
    var sum: CGFloat = 0
    var node = n
    while node > 0 {
      sum += tree[node]
      node -= node & -node
    }
    return sum
  }

  /// The largest p with prefix(p) <= y.
  private func rowsEnding(atOrBefore y: CGFloat) -> Int {
    descend { $0 <= $1 }(y)
  }

  /// The largest p with prefix(p) < y.
  private func rowsStarting(before y: CGFloat) -> Int {
    descend { $0 < $1 }(y)
  }

  private func descend(_ fits: @escaping (CGFloat, CGFloat) -> Bool) -> (CGFloat) -> Int {
    { y in
      let n = heights.count
      var position = 0
      var remaining = y
      var step = 1
      while step << 1 <= n { step <<= 1 }
      while step > 0 {
        let next = position + step
        if next <= n, fits(tree[next], remaining) {
          position = next
          remaining -= tree[next]
        }
        step >>= 1
      }
      return position
    }
  }
}

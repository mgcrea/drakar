import CoreGraphics

/// Fixed-height body in document points, with the origin at top left.
public struct TableViewport: Sendable {
  public let rowCount: Int
  public let rowHeight: CGFloat
  public let size: CGSize
  let edges: [CGFloat]

  public init(rowCount: Int, rowHeight: CGFloat, widths: [CGFloat]) {
    precondition(rowCount >= 0 && rowHeight.isFinite && rowHeight > 0)
    var edges: [CGFloat] = [0]
    for width in widths {
      precondition(width.isFinite && width > 0)
      edges.append(edges.last! + width)
    }
    self.edges = edges
    self.rowCount = rowCount
    self.rowHeight = rowHeight
    size = CGSize(width: edges.last!, height: CGFloat(rowCount) * rowHeight)
  }

  public func row(at y: CGFloat) -> Int? {
    guard y >= 0, y < size.height else { return nil }
    let candidate = min(rowCount - 1, Int(floor(y / rowHeight)))
    if CGFloat(candidate) * rowHeight > y { return candidate - 1 }
    if CGFloat(candidate + 1) * rowHeight <= y { return candidate + 1 }
    return candidate
  }

  public func rows(in rect: CGRect) -> Range<Int> {
    let start = max(0, rect.minY)
    let end = min(size.height, rect.maxY)
    guard !rect.isEmpty, start < end else { return 0..<0 }
    guard let first = row(at: start), let last = row(at: end.nextDown) else { return 0..<0 }
    return first..<(last + 1)
  }

  public func columns(in rect: CGRect) -> Range<Int> {
    let start = max(0, rect.minX)
    let end = min(size.width, rect.maxX)
    guard !rect.isEmpty, start < end else { return 0..<0 }
    func first(_ predicate: (CGFloat) -> Bool) -> Int {
      var low = 0
      var high = edges.count
      while low < high {
        let mid = low + (high - low) / 2
        if predicate(edges[mid]) { high = mid } else { low = mid + 1 }
      }
      return low
    }
    return (first { $0 > start } - 1)..<first { $0 >= end }
  }
}

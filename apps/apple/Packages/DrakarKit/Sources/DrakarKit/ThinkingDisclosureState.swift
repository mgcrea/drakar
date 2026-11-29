import Foundation

/// Which of a transcript's thinking blocks are open. Opening or closing one block does it from
/// there down, to the blocks below it and the ones still to come, and leaves the blocks above
/// it as they were: reading one block deep in the history doesn't open every block above it,
/// which would shift the transcript under the reader. Expand All and Collapse All do it to
/// every block.
public struct ThinkingDisclosureState: Sendable, Equatable {
  /// For a block nobody set on its own: what the last toggle or Expand All said.
  public private(set) var fallback: Bool
  /// The blocks above a toggle, kept as they were shown when it happened.
  public private(set) var pinned: [String: Bool] = [:]

  public init(expanded: Bool = false) {
    fallback = expanded
  }

  public func isExpanded(_ id: String) -> Bool { pinned[id] ?? fallback }

  /// Toggles block `id` and every block after it in `order`, the transcript's thinking blocks
  /// top to bottom. A block missing from `order` is toggled alone.
  public mutating func toggle(_ id: String, order: [String]) {
    let expanded = !isExpanded(id)
    guard let at = order.firstIndex(of: id) else {
      pinned[id] = expanded
      return
    }
    for above in order[..<at] where pinned[above] == nil {
      pinned[above] = fallback
    }
    for below in order[at...] {
      pinned[below] = nil
    }
    fallback = expanded
  }

  /// Opens block `id` alone, as a find stepping to a match in it does: the blocks below stay
  /// as they were.
  public mutating func open(_ id: String) {
    guard !isExpanded(id) else { return }
    pinned[id] = true
  }

  public mutating func setAll(expanded: Bool) {
    pinned = [:]
    fallback = expanded
  }
}

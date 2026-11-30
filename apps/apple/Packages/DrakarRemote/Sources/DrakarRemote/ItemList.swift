import Foundation

/// A followed transcript as far as the phone has it: the page `follow` answered, earlier pages
/// above it, and the `items` events merged in. The Mac sends the transcript's entries in order
/// and its queued prompts after them; the merge keeps that shape.
public struct ItemList: Sendable, Equatable {
  public private(set) var items: [Item]
  public var hasEarlier: Bool
  public var isRunning: Bool

  public init(items: [Item] = [], hasEarlier: Bool = false, isRunning: Bool = false) {
    self.items = items
    self.hasEarlier = hasEarlier
    self.isRunning = isRunning
  }

  public init(page: Page) {
    self.init(items: page.items, hasEarlier: page.hasEarlier, isRunning: page.isRunning)
  }

  /// An `items` event: the items gone, then each upserted one in place, or, new, after the
  /// last entry and before the queued prompts (a new queued prompt goes last).
  public mutating func apply(upserted: [Item], removed: [String], isRunning: Bool) {
    let gone = Set(removed)
    items.removeAll { gone.contains($0.id) }
    for item in upserted {
      if let index = items.firstIndex(where: { $0.id == item.id }) {
        items[index] = item
      } else if item.kind == .queued {
        items.append(item)
      } else {
        let firstQueued = items.firstIndex { $0.kind == .queued } ?? items.endIndex
        items.insert(item, at: firstQueued)
      }
    }
    self.isRunning = isRunning
  }

  /// An `earlier` page, above what is here; an item already here is not repeated.
  public mutating func prepend(_ page: Page) {
    let here = Set(items.map(\.id))
    items.insert(contentsOf: page.items.filter { !here.contains($0.id) }, at: 0)
    hasEarlier = page.hasEarlier
  }

  /// The queued prompts, in the order they will run.
  public var queued: [Item] { items.filter { $0.kind == .queued } }
}

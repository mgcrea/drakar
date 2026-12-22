import SwiftUI

/// Which cards of a transcript the reader opened or closed, by call. Kept with the session
/// rather than in each card, so a card keeps it when its row is dropped far off screen, and
/// when a search or VoiceOver changes which view draws the transcript.
@MainActor @Observable final class CardDisclosure {
  private var changed: [String: Bool] = [:]

  /// For a card outside any session's transcript. Call IDs are unique across sessions.
  static let shared = CardDisclosure()

  func isOpen(_ id: String, initially: Bool = false) -> Bool { changed[id] ?? initially }

  func set(_ id: String, open: Bool) {
    if changed[id] != open { changed[id] = open }
  }

  func binding(_ id: String, initially: Bool = false) -> Binding<Bool> {
    Binding(
      get: { self.isOpen(id, initially: initially) },
      set: { self.set(id, open: $0) })
  }
}

extension EnvironmentValues {
  @Entry var cardDisclosure: CardDisclosure?
}

/// A card's own open state, read and set by the ID it is given.
@MainActor struct CardOpen {
  let id: String
  var initially = false
  let cards: CardDisclosure?

  private var store: CardDisclosure { cards ?? .shared }
  var isOpen: Bool { store.isOpen(id, initially: initially) }
  var binding: Binding<Bool> { store.binding(id, initially: initially) }
}

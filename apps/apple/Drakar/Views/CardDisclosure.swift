import DrakarKit
import SwiftUI

/// Which cards of a transcript the reader opened or closed, by call. Kept with the session
/// rather than in each card, so a card keeps it when its row is dropped far off screen, and
/// when a search or VoiceOver changes which view draws the transcript.
@MainActor final class CardDisclosure {
  /// Observed one by one: opening a card redraws that card, not every one built.
  @Observable final class Card {
    fileprivate(set) var open: Bool?
  }
  private var cards: [String: Card] = [:]

  private func card(_ id: String) -> Card {
    if let card = cards[id] { return card }
    let card = Card()
    cards[id] = card
    return card
  }

  private var drafts: [String: QuestionDraft] = [:]

  /// The answer being written in a question's card, by call. Made once, so the card finds it
  /// again when another view draws the transcript.
  func draft(_ id: String) -> QuestionDraft {
    if let draft = drafts[id] { return draft }
    let draft = QuestionDraft()
    drafts[id] = draft
    return draft
  }

  private var forms: [String: ElicitationDraft] = [:]

  /// The same for an MCP server's form, by request.
  func form(_ requestID: String, _ content: Elicitation.Content) -> ElicitationDraft {
    if let form = forms[requestID] { return form }
    let form = ElicitationDraft(content)
    forms[requestID] = form
    return form
  }

  private var plans: [String: PlanDraft] = [:]

  /// The same for what to change in a plan, by request.
  func plan(_ requestID: String) -> PlanDraft {
    if let plan = plans[requestID] { return plan }
    let plan = PlanDraft()
    plans[requestID] = plan
    return plan
  }

  /// Forgets what was typed for a question no longer waiting: it can be a secret.
  func keepDrafts(question: String?, forms requests: [String], plan: String? = nil) {
    plans = plans.filter { $0.key == plan }
    drafts = drafts.filter { $0.key == question }
    forms = forms.filter { requests.contains($0.key) }
  }

  /// For a card outside any session's transcript. Call IDs are unique across sessions.
  static let shared = CardDisclosure()

  func isOpen(_ id: String, initially: Bool = false) -> Bool { card(id).open ?? initially }

  func set(_ id: String, open: Bool) {
    let card = card(id)
    if card.open != open { card.open = open }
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

import DrakarKit
import Testing

@Suite("Thinking disclosure")
struct ThinkingDisclosureStateTests {
  private let order = ["a", "b", "c", "d"]

  private func shown(_ state: ThinkingDisclosureState, _ ids: [String]) -> [Bool] {
    ids.map(state.isExpanded)
  }

  @Test func startsClosed() {
    #expect(
      shown(ThinkingDisclosureState(), order + ["new"]) == [false, false, false, false, false])
  }

  @Test func openingOneOpensItAndEverythingBelowButNotAbove() {
    var state = ThinkingDisclosureState()
    state.toggle("c", order: order)
    #expect(shown(state, order) == [false, false, true, true])
    // A block that arrives later follows the click.
    #expect(state.isExpanded("e"))
  }

  @Test func closingOneLeavesTheOpenOnesAboveOpen() {
    var state = ThinkingDisclosureState()
    state.toggle("a", order: order)
    state.toggle("c", order: order)
    #expect(shown(state, order) == [true, true, false, false])
    #expect(!state.isExpanded("e"))
  }

  @Test func aToggleAboveOverridesTheOnesBelow() {
    var state = ThinkingDisclosureState()
    state.toggle("c", order: order)
    state.toggle("d", order: order)
    #expect(shown(state, order) == [false, false, true, false])
    state.toggle("b", order: order)
    #expect(shown(state, order) == [false, true, true, true])
  }

  @Test func expandAllAndCollapseAllReachEveryBlock() {
    var state = ThinkingDisclosureState()
    state.toggle("c", order: order)
    state.setAll(expanded: true)
    #expect(shown(state, order + ["e"]) == [true, true, true, true, true])
    state.toggle("b", order: order)
    state.setAll(expanded: false)
    #expect(shown(state, order + ["e"]) == [false, false, false, false, false])
  }

  @Test func aBlockOutsideTheOrderTogglesAlone() {
    var state = ThinkingDisclosureState()
    state.toggle("stray", order: order)
    #expect(state.isExpanded("stray"))
    #expect(shown(state, order) == [false, false, false, false])
  }
}

import CoreGraphics
import Testing

@testable import Drakar

/// Where the rail's hover label sits: beside its turn, never off the rail.
@Suite("Timeline rail label")
struct TimelineRailLabelTests {
  @Test func aTurnInTheMiddleIsCentredOn() {
    #expect(TimelineRail.labelTop(span: 200..<240, height: 40, railHeight: 600) == 200)
  }

  @Test func aTurnNearTheTopKeepsTheLabelOnTheRail() {
    #expect(TimelineRail.labelTop(span: 0..<10, height: 40, railHeight: 600) == 0)
  }

  @Test func aTurnNearTheBottomKeepsTheLabelOnTheRail() {
    #expect(TimelineRail.labelTop(span: 590..<600, height: 40, railHeight: 600) == 560)
  }

  @Test func aLabelTallerThanTheRailStartsAtItsTop() {
    #expect(TimelineRail.labelTop(span: 10..<20, height: 80, railHeight: 50) == 0)
  }
}

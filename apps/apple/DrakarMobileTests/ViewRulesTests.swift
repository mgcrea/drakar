import DrakarRemote
import Foundation
import SwiftUI
import Testing

@testable import DrakarMobile

@MainActor struct ViewRulesTests {
  @Test func aLongCommandIsFolded() {
    #expect(!TargetView.isLong("make test"))
    #expect(!TargetView.isLong(Array(repeating: "x", count: 8).joined(separator: "\n")))
    #expect(TargetView.isLong(Array(repeating: "x", count: 9).joined(separator: "\n")))
    #expect(TargetView.isLong(String(repeating: "x", count: 321)))
  }

  /// The row above the controls does not show a command cut short beside the whole one.
  @Test func theHeadlineLeavesTheCommandToTheControls() {
    let session = DemoMacConnection.sessions[0]
    func item(_ permission: WirePermission, answerable: Bool = true) -> WireAttention {
      WireAttention(
        session: session, kind: .permission, text: "Bash: make te…", requestID: "r",
        answerable: answerable, pending: .permission(permission))
    }
    #expect(item(WirePermission(tool: "Bash", target: "make test")).headline == "Bash")
    #expect(
      item(WirePermission(tool: "Bash", target: "make test"), answerable: false).headline
        == "Bash: make te…")
    #expect(item(WirePermission(tool: "Bash")).headline == "Bash: make te…")
    #expect(
      item(WirePermission(tool: "Trust", target: "/tmp", isFolderTrust: true)).headline
        == "Bash: make te…")
  }

  private func viewport(
    content: CGFloat = 2_000, offset: CGFloat, height: CGFloat = 600
  ) -> Viewport {
    Viewport(height: height, content: content, offset: offset, toEnd: content - offset - height)
  }

  @Test func scrollingUpByHandLeavesTheEnd() {
    let end = viewport(offset: 1_400)
    #expect(viewport(offset: 1_390).readsEnd(after: end, in: .interacting) == true)
    #expect(viewport(offset: 1_300).readsEnd(after: end, in: .interacting) == false)
    #expect(viewport(offset: 1_300).readsEnd(after: end, in: .decelerating) == false)
    // Slowly, half a point a frame, and while text streams in.
    let near = viewport(offset: 1_350)
    #expect(viewport(offset: 1_349.5).readsEnd(after: near, in: .interacting) == false)
    #expect(
      viewport(content: 2_300, offset: 1_349.5).readsEnd(after: near, in: .interacting) == false)
    // Down again, short of the end, then there.
    #expect(
      viewport(offset: 1_350).readsEnd(after: viewport(offset: 1_300), in: .interacting) == nil)
    #expect(
      viewport(offset: 1_400).readsEnd(after: viewport(offset: 1_300), in: .interacting) == true)
  }

  @Test func whatNobodyScrolledLeavesItAsItWas() {
    let end = viewport(offset: 1_400)
    // Text that streams in, a layout, the keyboard, the end followed.
    #expect(viewport(content: 2_300, offset: 1_400).readsEnd(after: end, in: .idle) == nil)
    #expect(viewport(offset: 1_300).readsEnd(after: end, in: .idle) == nil)
    #expect(viewport(offset: 1_300, height: 300).readsEnd(after: end, in: .animating) == nil)
    #expect(viewport(offset: 1_330).readsEnd(after: end, in: .animating) == nil)
    // The status bar tapped: to the top, animated.
    #expect(viewport(offset: 900).readsEnd(after: end, in: .animating) == false)
  }
}

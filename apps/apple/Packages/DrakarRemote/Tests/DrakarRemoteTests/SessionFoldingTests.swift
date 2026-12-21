import Foundation
import Testing

@testable import DrakarRemote

@Suite("Session folding")
struct SessionFoldingTests {
  private func session(
    _ id: String, parent: String? = nil, state: WireState = .working
  ) -> WireSession {
    WireSession(
      id: id, agent: .claude, folder: "/w/app", state: state, place: .window, parentID: parent,
      role: parent == nil ? nil : "review")
  }

  @Test("Children fold under their parent, in list order")
  func folds() {
    let folding = SessionFolding([
      session("lead"), session("w1", parent: "lead"), session("solo"),
      session("w2", parent: "lead"),
    ])
    #expect(folding.roots.map(\.id) == ["lead", "solo"])
    #expect(folding.children["lead"]?.map(\.id) == ["w1", "w2"])
  }

  @Test("A child waiting on the person stands on its own")
  func waitingStaysOut() {
    let folding = SessionFolding([
      session("lead"), session("w1", parent: "lead", state: .waiting),
    ])
    #expect(folding.roots.map(\.id) == ["lead", "w1"])
    #expect(folding.children.isEmpty)
  }

  @Test("A child that asks, or holds a message for review, stands on its own")
  func askingStaysOut() {
    var asking = session("w1", parent: "lead", state: .idle)
    asking.waitingFor = "Shall I also fix the docs?"
    let folding = SessionFolding([session("lead"), asking])
    #expect(folding.roots.map(\.id) == ["lead", "w1"])
  }

  @Test("A child hanging off a loop stays under the loop, cut where it is reached")
  func childOfLoop() {
    let folding = SessionFolding([
      session("x", parent: "b"), session("b", parent: "c"), session("c", parent: "b"),
    ])
    #expect(folding.roots.map(\.id) == ["b"])
    #expect(folding.children["b"]?.map(\.id) == ["x", "c"])
  }

  @Test("A child whose parent is not listed stands on its own")
  func orphan() {
    let folding = SessionFolding([session("w1", parent: "gone")])
    #expect(folding.roots.map(\.id) == ["w1"])
  }

  @Test("Nested children fold under their own parent, and count under the root")
  func nested() {
    let folding = SessionFolding([
      session("lead"), session("w1", parent: "lead"), session("r1", parent: "w1"),
    ])
    #expect(folding.roots.map(\.id) == ["lead"])
    #expect(folding.children["w1"]?.map(\.id) == ["r1"])
    #expect(folding.descendants(of: "lead").map(\.id) == ["w1", "r1"])
  }

  @Test("A loop of parents still shows every session")
  func loop() {
    let folding = SessionFolding([
      session("a", parent: "b"), session("b", parent: "a"), session("c", parent: "c"),
    ])
    #expect(folding.roots.map(\.id) == ["a", "c"])
    #expect(folding.children["a"]?.map(\.id) == ["b"])
    #expect(folding.descendants(of: "a").map(\.id) == ["b"])
  }

  @Test("A session from an older Mac, with no parent, decodes")
  func olderMac() throws {
    let json =
      #"{"id":"s","agent":"claude","folder":"/w","state":"idle","place":"window","#
      + #""followedOnly":false,"readOnly":false}"#
    let session = try JSONDecoder.wire.decode(WireSession.self, from: Data(json.utf8))
    #expect(session.parentID == nil)
    #expect(session.role == nil)
  }
}

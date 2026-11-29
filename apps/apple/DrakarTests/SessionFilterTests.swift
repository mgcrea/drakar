import Foundation
import Testing

@testable import Drakar

@MainActor
@Suite("How the sidebar's search matches a session")
struct SessionFilterTests {

  @Test("Nothing typed, or only spaces, lists every row")
  func empty() {
    #expect(SessionFilter("").isEmpty)
    #expect(SessionFilter("  \t").isEmpty)
    #expect(SessionFilter("").matches([nil], sessionID: nil))
  }

  @Test("Every word has to be found, in any field and any order")
  func everyWord() {
    let filter = SessionFilter("auth fix")
    #expect(filter.matches(["Fix the auth flow"], sessionID: nil))
    #expect(filter.matches(["Fix the login", "auth.swift crashes"], sessionID: nil))
    #expect(!filter.matches(["Fix the login"], sessionID: nil))
  }

  @Test("Case and accents aside")
  func caseAndAccents() {
    #expect(SessionFilter("PREFERENCES").matches(["Les préférences"], sessionID: nil))
    #expect(SessionFilter("Préf").matches(["pref pane"], sessionID: nil))
  }

  @Test("A word matches the start of the session id, not its middle")
  func sessionID() {
    let id = "4f2a9c10-77d1-4e1b-9a0e-3c5d2b8f6e11"
    #expect(SessionFilter("4F2A9C").matches([], sessionID: id))
    #expect(!SessionFilter("77d1").matches([], sessionID: id))
  }
}

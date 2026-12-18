import DrakarKit
import Testing

@Suite("Voice on question cards and permission prompts")
struct VoiceMatchingTests {
  private let database = UserQuestion(
    question: "Which database?", header: nil,
    options: [
      .init(label: "Postgres (recommended)", description: nil),
      .init(label: "SQLite", description: nil),
      .init(label: "Redis", description: nil),
    ], multiSelect: false)

  @Test(arguments: [
    ("option two", 1), ("Option 2.", 1), ("two", 1), ("2", 1), ("the second one", 1),
    ("second", 1), ("2nd", 1), ("number three", 2), ("option one please", 0),
    ("option deux", 1), ("la deuxième", 1), ("deuxième option", 1), ("la troisième", 2),
    ("1er", 0), ("the last one", 2), ("premier", 0),
  ])
  func picksAnOptionByItsNumber(spoken: String, index: Int) {
    #expect(VoiceCardMatch.fill(spoken, question: database) == .pick([index]))
  }

  @Test(arguments: [
    ("SQLite", 1), ("sqlite.", 1), ("option redis", 2), ("Postgres (recommended)", 0),
    ("postgres", 0), ("the redis", 2),
  ])
  func picksAnOptionByItsLabel(spoken: String, index: Int) {
    #expect(VoiceCardMatch.fill(spoken, question: database) == .pick([index]))
  }

  @Test func aLabelSaidWholeWinsOverANumber() {
    let question = UserQuestion(
      question: "How many?", header: nil,
      options: [.init(label: "One", description: nil), .init(label: "Two", description: nil)],
      multiSelect: false)
    #expect(VoiceCardMatch.fill("two", question: question) == .pick([1]))
    #expect(VoiceCardMatch.fill("option one", question: question) == .pick([0]))
  }

  @Test func unmatchedWordsGoToOther() {
    #expect(
      VoiceCardMatch.fill("MongoDB, because we already run it", question: database)
        == .other("MongoDB, because we already run it"))
    // A run two labels share is no pick either.
    let shared = UserQuestion(
      question: "?", header: nil,
      options: [
        .init(label: "Use cache", description: nil), .init(label: "Skip cache", description: nil),
      ],
      multiSelect: false)
    #expect(VoiceCardMatch.fill("cache", question: shared) == .other("cache"))
  }

  @Test func withoutOtherUnmatchedWordsChangeNothing() {
    var question = database
    question.allowsOther = false
    #expect(VoiceCardMatch.fill("MongoDB", question: question) == .nothing)
    #expect(VoiceCardMatch.fill("option two", question: question) == .pick([1]))
  }

  @Test func numbersOutOfRangeOrSeveralOnASingleChoiceChangeNothing() {
    #expect(VoiceCardMatch.fill("option five", question: database) == .nothing)
    #expect(VoiceCardMatch.fill("one and three", question: database) == .nothing)
  }

  @Test func severalNumbersOnAMultiSelect() {
    var question = database
    question.multiSelect = true
    #expect(VoiceCardMatch.fill("one and three", question: question) == .pick([0, 2]))
    #expect(VoiceCardMatch.fill("option un et deux", question: question) == .pick([0, 1]))
  }

  @Test func aSecretQuestionTakesNoVoice() {
    var question = database
    question.isSecret = true
    #expect(VoiceCardMatch.fill("option two", question: question) == .nothing)
    #expect(VoiceCardMatch.fill("hunter2", question: question) == .nothing)
  }

  @Test func aQuestionWithoutOptionsTakesTheWordsAsItsAnswer() {
    let question = UserQuestion(
      question: "Name?", header: nil, options: [], multiSelect: false)
    #expect(
      VoiceCardMatch.fill("call it lighthouse", question: question) == .other("call it lighthouse"))
    #expect(VoiceCardMatch.fill("   ", question: question) == .nothing)
  }

  @Test(arguments: [
    "deny", "Deny.", "DENY!", "deny it", "Deny it.", "refuse", "Refuse.", "refuser", "Refusé",
  ])
  func deniesOnlyOnADenyPhraseSaidAlone(spoken: String) {
    #expect(VoiceDeny.isDeny(spoken))
  }

  @Test(arguments: [
    "allow", "yes", "allow it", "don't deny it", "no, allow it", "deny and then allow",
    "oui", "always allow", "I don't know", "",
    // Said to abandon the dictation, not to refuse the tool.
    "cancel", "Cancel.", "stop", "no", "No.", "denied", "don't do that", "no deny", "nope",
    "deny it please", "uh, deny", "non", "annuler",
  ])
  func leavesThePromptOnAnythingElse(spoken: String) {
    #expect(!VoiceDeny.isDeny(spoken))
  }
}

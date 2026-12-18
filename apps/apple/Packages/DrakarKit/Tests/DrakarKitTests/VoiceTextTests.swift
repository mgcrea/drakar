import DrakarKit
import Testing

@Suite("Dictated words fixed up, hints and the live words in the draft")
struct VoiceTextTests {
  private let commands = SpokenSlashCommand(knownCommands: [
    "commit", "code-review", "superpowers:brainstorming", "/compact",
  ])

  @Test(arguments: [
    ("slash commit", "/commit"),
    ("Slash commit.", "/commit"),
    ("slash code review the last change", "/code-review the last change"),
    ("slash superpowers brainstorming", "/superpowers:brainstorming"),
    ("flash commit", "/commit"),
    ("slash compact", "/compact"),
    ("slash deploy now", "/deploy now"),
    ("slash run dash tests", "/run-tests"),
  ])
  func writesASpokenCommand(spoken: String, written: String) {
    #expect(commands.rewrite(spoken) == written)
  }

  @Test(arguments: ["Flash sale is on", "and slash or", "slash", "commit the change"])
  func leavesASentenceAlone(spoken: String) {
    #expect(commands.rewrite(spoken) == spoken)
  }

  @Test func dropsFillerTokens() {
    let filler = SpokenFiller()
    #expect(filler.rewrite("Uh, fix the build, um, please.") == "Fix the build please.")
    #expect(filler.rewrite("euh corrige le test") == "Corrige le test")
    #expect(filler.rewrite("um") == "um")
    #expect(SpokenFiller(languages: ["de"]).rewrite("um 5 Uhr") == "um 5 Uhr")
  }

  @Test func fixUpDropsFillerThenWritesTheCommand() {
    let fixUp = SpokenFixUp(knownCommands: ["commit"])
    #expect(
      fixUp.apply("  uh slash commit with a short message ") == "/commit with a short message")
  }

  @Test func hintsPutCommandsFirstAsSaid() {
    let hints = VoiceHints.contextualStrings(
      commands: ["code-review", "superpowers:brainstorm"],
      files: ["/Users/me/app/Sources/SessionView.swift", "README.md"],
      titles: ["Fix the composer", "fix the composer"])
    #expect(
      hints == [
        "code review", "superpowers brainstorm", "SessionView", "README", "Fix the composer",
      ])
  }

  @Test func hintsAreCappedAndCut() {
    let long = String(repeating: "word ", count: 30)
    let hints = VoiceHints.contextualStrings(
      commands: (0..<150).map { "command\($0)" }, files: [], titles: [long])
    #expect(hints.count == VoiceHints.maximumCount)
    #expect(hints.allSatisfy { $0.count <= VoiceHints.maximumLength })
    let cut = VoiceHints.contextualStrings(commands: [], files: [], titles: [long])
    #expect(cut.first?.count ?? 0 <= 60)
    #expect(cut.first?.hasSuffix("word") == true)
  }

  @Test func blankAndMultilineHintsAreTidied() {
    let hints = VoiceHints.contextualStrings(
      commands: [], files: [], titles: ["", "   ", "First line\nsecond line"])
    #expect(hints == ["First line"])
  }

  @Test func liveWordsGoAtTheCaret() {
    let insertion = LiveInsertion(draft: "Fix the bug", caret: 3)
    #expect(insertion.applying("all").text == "Fix all the bug")
    #expect(insertion.applying("all").caret == 7)
    #expect(insertion.applying("").text == "Fix the bug")
    // Each partial replaces the last: applied to the original, never to the last result.
    #expect(insertion.applying("all of").text == "Fix all of the bug")
  }

  @Test func liveWordsAtTheEndOrInAnEmptyDraft() {
    #expect(LiveInsertion(draft: "", caret: nil).applying("hello").text == "hello")
    #expect(LiveInsertion(draft: "Note: ", caret: nil).applying("hello") == ("Note: hello", 11))
    #expect(LiveInsertion(draft: "Note:", caret: 99).applying("hello").text == "Note: hello")
  }

  @Test func aCaretInsideACharacterRoundsToItsEnd() {
    let insertion = LiveInsertion(draft: "a👍b", caret: 2)
    #expect(insertion.caret == 3)
    #expect(insertion.applying("x").text == "a👍 x b")
  }

  @Test func wordsReplaceASelectionAsTypingDoes() {
    // "the" selected in "Fix the bug".
    let insertion = LiveInsertion(draft: "Fix the bug", caret: 4, selected: 3)
    #expect(insertion.applying("this").text == "Fix this bug")
    #expect(insertion.applying("this").caret == 8)
    // Nothing heard leaves the selection's text as it was.
    #expect(insertion.applying("").text == "Fix the bug")
    // A whole-draft selection is replaced whole.
    #expect(
      LiveInsertion(draft: "old words", caret: 0, selected: 9).applying("new").text == "new")
  }

  @Test func aSelectionEndingInsideACharacterTakesAllOfIt() {
    let insertion = LiveInsertion(draft: "a👍b", caret: 1, selected: 1)
    #expect(insertion.selected == 2)
    #expect(insertion.applying("x").text == "a x b")
  }
}

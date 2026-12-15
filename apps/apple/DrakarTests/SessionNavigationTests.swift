import DrakarKit
import Testing

@testable import Drakar

@MainActor
struct SessionNavigationTests {
  @Test func stepAcrossProviders() {
    var earlier = Transcript()
    earlier.addPrompt("First")
    var current = Transcript()
    current.addPrompt("Second")
    current.addPrompt("Third")
    var rail = TranscriptTimeline()
    rail.append(earlier.entries, idPrefix: "prior:", earlierAgent: "Claude")
    rail.append(current.entries)
    let visible = Set(rail.turns.map(\.id))
    func step(_ forward: Bool, _ cursor: String?) -> String? {
      rail.promptDestination(
        forward: forward, cursor: cursor, visible: visible, following: cursor == nil)
    }
    let last = step(false, nil)
    #expect(last == "prompt#2")
    #expect(step(true, last) == nil)
    let middle = step(false, last)
    #expect(middle == "prompt#1")
    let first = step(false, middle)
    #expect(first == "prior:prompt#1")
    #expect(step(false, first) == nil)
    #expect(step(true, first) == middle)
  }

  @Test func previousFromInsideLongTurn() {
    var transcript = Transcript()
    transcript.addPrompt("First")
    transcript.apply(.itemStarted(.init(id: "answer", parent: nil, kind: .text("Long reply"))))
    var rail = TranscriptTimeline()
    rail.append(transcript.entries)
    let visible: Set<String> = ["answer"]
    #expect(
      rail.promptDestination(
        forward: false, cursor: nil, visible: visible, following: false) == "prompt#1")
    #expect(
      rail.promptDestination(
        forward: true, cursor: nil, visible: visible, following: false) == nil)
  }

  @Test func exportAllPartsBeyondHandoverLimit() {
    var earlier = Transcript()
    earlier.addPrompt("Original")
    var current = Transcript()
    current.addPrompt(String(repeating: "a", count: 100_001))
    current.apply(.itemStarted(.init(id: "reply", parent: nil, kind: .text("Finished"))))
    let text = SessionExport.markdown(
      title: "Work", agent: .codex, transcript: current,
      earlier: [EarlierPart(agent: .claude, target: nil, transcript: earlier)])
    #expect(text?.hasPrefix("# Work\n\n## User\nOriginal") == true)
    #expect(text?.contains(String(repeating: "a", count: 100_001)) == true)
    #expect(text?.hasSuffix("## Assistant\n\nFinished\n") == true)
  }
}

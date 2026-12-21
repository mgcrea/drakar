import Foundation
import Testing

@testable import DrakarKit

/// The rail beside the transcript: turns sized by their rows, marks where files changed or a
/// failure landed, the newest turn's state, and the bracket over what is on screen.
@Suite("Transcript timeline")
struct TranscriptTimelineTests {

  private func call(_ id: String, _ kind: ToolKind) -> AgentEvent {
    .itemStarted(
      .init(
        id: id, parent: nil, kind: .tool(.init(id: id, name: "T", input: .object([:]), kind: kind)))
    )
  }

  private func text(_ id: String, _ text: String) -> AgentEvent {
    .itemStarted(.init(id: id, parent: nil, kind: .text(text)))
  }

  private func timeline(_ transcript: Transcript) -> TranscriptTimeline {
    var timeline = TranscriptTimeline()
    timeline.append(transcript.grouped().top)
    timeline.settle(transcript)
    return timeline
  }

  @Test func eachPromptStartsATurn() {
    var transcript = Transcript()
    transcript.addPrompt("Fix the build\nIt fails on CI")
    transcript.apply(call("a", .shell(command: "make")))
    transcript.apply(call("b", .fileChange(path: "x.swift", edits: [])))
    transcript.apply(text("c", "Done."))
    transcript.apply(.turnEnded(TurnSummary(outcome: .completed)))
    transcript.addPrompt("Now the tests")
    transcript.apply(call("d", .read(path: "y.swift")))

    let timeline = timeline(transcript)
    #expect(timeline.turns.map(\.id) == ["prompt#1", "prompt#2"])
    #expect(timeline.turns.map(\.headline) == ["Fix the build", "Now the tests"])
    #expect(timeline.turns.map(\.tools) == [2, 1])
    #expect(timeline.turns.map(\.edits) == [1, 0])
    #expect(timeline.turns[0].marks.map(\.kind) == [.edit])
    #expect(timeline.turns.map(\.state) == [.done, .running])
    #expect(timeline.promptCount == 2)
  }

  /// A mark sits where its row does: after the prompt and the rows before it.
  @Test func aMarkSitsAtItsRow() {
    var transcript = Transcript()
    transcript.addPrompt("Go")
    transcript.apply(call("a", .shell(command: "ls")))
    transcript.apply(call("b", .fileChange(path: "x", edits: [])))
    let turn = timeline(transcript).turns[0]
    #expect(turn.marks.first?.at == turn.promptWeight + 14 + 34)
    #expect(turn.weight == turn.promptWeight + 2 * (14 + 34))
  }

  @Test func theNewestTurnSaysWhatItIsHeldBy() {
    var transcript = Transcript()
    transcript.addPrompt("Go")
    transcript.apply(.turnEnded(TurnSummary(outcome: .failed, failureText: "Overloaded")))
    let failed = timeline(transcript).turns[0]
    #expect(failed.state == .failed)
    #expect(failed.marks.map(\.kind) == [.failure])
  }

  /// Rows before any prompt (a resumed session's notes) are a turn of their own, without a
  /// headline; an earlier part's turns keep their prefixed ids and never run into the
  /// session's own.
  @Test func earlierPartsAndLeadingRowsAreTurnsOfTheirOwn() {
    var earlier = Transcript()
    earlier.addPrompt("Start", running: false)
    earlier.apply(text("e1", "Hi"))
    var transcript = Transcript()
    transcript.addNotice("Resumed")
    transcript.addPrompt("Carry on")

    var timeline = TranscriptTimeline()
    timeline.append(earlier.grouped().top, idPrefix: "earlier:X:", earlierAgent: "Codex")
    timeline.append(transcript.grouped().top)
    #expect(timeline.turns.count == 3)
    #expect(timeline.turns[0].id == "earlier:X:prompt#1")
    #expect(timeline.turns[0].isEarlier)
    #expect(timeline.turns[1].headline == nil)
    #expect(!timeline.turns[1].isEarlier)
    #expect(timeline.turns[2].headline == "Carry on")
    #expect(timeline.promptCount == 2)
    #expect(timeline.turns(onScreen: ["earlier:X:e1", timeline.turns[1].id]) == 0...1)
    #expect(timeline.turns(onScreen: ["unknown"]) == nil)
  }

  @Test func layoutGivesEachTurnItsMinimumAndSharesTheRestByWeight() {
    var transcript = Transcript()
    transcript.addPrompt("Short", running: false)
    transcript.addPrompt("Long", running: false)
    for index in 0..<10 { transcript.apply(call("c\(index)", .shell(command: "x"))) }
    let timeline = timeline(transcript)
    let spans = timeline.layout(height: 200, minimum: 10)
    #expect(spans.count == 2)
    #expect(spans[0].lowerBound == 0)
    #expect(abs(spans[1].upperBound - 200) < 0.001)
    #expect(spans[0].upperBound == spans[1].lowerBound)
    let short = spans[0].upperBound - spans[0].lowerBound
    #expect(short > 10 && short < 100)
    #expect(TranscriptTimeline.turn(at: 5, in: spans) == 0)
    #expect(TranscriptTimeline.turn(at: 199, in: spans) == 1)
    #expect(TranscriptTimeline.turn(at: 500, in: spans) == 1)
    #expect(TranscriptTimeline.turn(at: -5, in: spans) == 0)
  }

  @Test func tooManyTurnsShareTheColumnEqually() {
    var transcript = Transcript()
    for index in 0..<50 { transcript.addPrompt("P\(index)", running: false) }
    let spans = timeline(transcript).layout(height: 100, minimum: 4)
    #expect(spans.allSatisfy { abs(($0.upperBound - $0.lowerBound) - 2) < 0.001 })
  }

  @Test func aPermissionWaitingMakesTheNewestTurnWait() {
    var transcript = Transcript()
    transcript.addPrompt("Go")
    transcript.apply(call("a", .shell(command: "rm x")))
    let request = PermissionRequest(
      toolName: "Bash", input: .object([:]), toolUseID: "a", kind: .other)
    transcript.apply(.permissionRequested(.init(requestID: "r", request: request)))
    #expect(timeline(transcript).turns[0].state == .waiting)
  }

  /// Settling names the session's own newest turn; a timeline ending on an earlier part's
  /// turn leaves it as it was.
  @Test func settlingLeavesAnEarlierPartAlone() {
    var earlier = Transcript()
    earlier.addPrompt("Start")
    var running = Transcript()
    running.addPrompt("Now")
    var timeline = TranscriptTimeline()
    timeline.append(earlier.grouped().top, idPrefix: "earlier:X:", earlierAgent: "Codex")
    timeline.settle(running)
    #expect(timeline.turns[0].state == .done)
  }

  @Test func questionsAndPlansAreMarked() {
    var transcript = Transcript()
    transcript.addPrompt("Go")
    transcript.apply(call("q", .question))
    transcript.apply(call("p", .planApproval))
    let turn = timeline(transcript).turns[0]
    #expect(turn.marks.map(\.kind) == [.question, .question])
    #expect(turn.tools == 2)
  }

  /// A prompt sent with attachments only has no headline, and is still a prompt.
  @Test func anAttachmentOnlyPromptIsAPrompt() {
    var transcript = Transcript()
    transcript.addPrompt("", running: false)
    transcript.addPrompt("Second", running: false)
    let timeline = timeline(transcript)
    #expect(timeline.turns.map(\.hasPrompt) == [true, true])
    #expect(timeline.turns[0].headline == nil)
    #expect(timeline.promptCount == 2)
  }

  /// VoiceOver steps on from the turn it reports. A scroll the person makes after the jump
  /// has landed drops the old step, even when that turn is still somewhere on screen.
  @Test func voiceOverStepsOnFromTheTurnOnScreenAfterAScroll() {
    var cursor = TimelineCursor()
    #expect(cursor.adjust(.increment, onScreen: 0...0, count: 8) == 1)
    cursor.scrolled(to: 1...1)
    #expect(cursor.spoken == 1)
    cursor.scrolled(to: 4...6)
    #expect(cursor.spoken == nil)
    #expect(cursor.adjust(.increment, onScreen: 4...6, count: 8) == 5)
  }

  /// Steps that arrive before the scroll does keep walking. A turn passed through on the way
  /// is not a scroll the person made.
  @Test func stepsBeforeTheJumpLandsKeepWalking() {
    var cursor = TimelineCursor()
    #expect(cursor.adjust(.increment, onScreen: 0...0, count: 8) == 1)
    #expect(cursor.adjust(.increment, onScreen: 0...0, count: 8) == 2)
    cursor.scrolled(to: 1...1)
    #expect(cursor.spoken == 2)
    cursor.scrolled(to: 2...2)
    #expect(cursor.spoken == 2)
    #expect(cursor.adjust(.increment, onScreen: 2...2, count: 8) == 3)
  }

  @Test func aStepStopsAtEitherEnd() {
    var down = TimelineCursor()
    #expect(down.adjust(.decrement, onScreen: 0...0, count: 4) == 0)
    var up = TimelineCursor()
    #expect(up.adjust(.increment, onScreen: 3...3, count: 4) == 3)
    var empty = TimelineCursor()
    #expect(empty.adjust(.increment, onScreen: nil, count: 0) == nil)
  }

  /// A rewind can take the stepped turn away. The next step stays inside what is left.
  @Test func aStepStaysInsideAShorterRail() {
    var cursor = TimelineCursor()
    #expect(cursor.adjust(.increment, onScreen: 5...5, count: 8) == 6)
    #expect(cursor.adjust(.increment, onScreen: 5...5, count: 3) == 2)
  }

  @Test func anEmptyTimelineLaysOutNothing() {
    let timeline = TranscriptTimeline()
    #expect(timeline.layout(height: 100, minimum: 4).isEmpty)
    #expect(TranscriptTimeline.turn(at: 10, in: []) == nil)
    #expect(timeline.turns(onScreen: ["a"]) == nil)
  }
  /// The bar names the turn at the top of the view, as a section header sticks, until the
  /// newest prompt comes into sight: then the live turn, though the one before it fills the top.
  @Test func theTurnBeingReadIsTheTopmostUntilTheNewestPromptShows() {
    var transcript = Transcript()
    transcript.addPrompt("One", running: false)
    transcript.apply(text("a", "First answer"))
    transcript.addPrompt("Two", running: false)
    transcript.apply(text("b", "Second answer"))
    transcript.addPrompt("Three")
    transcript.apply(text("c", "Third answer"))
    let timeline = timeline(transcript)
    let ids = timeline.turns.map(\.id)

    #expect(timeline.readingTurn(onScreen: ["a", ids[1], "b"]) == 0)
    #expect(timeline.readingTurn(onScreen: ["b"]) == 1)
    #expect(timeline.readingTurn(onScreen: ["b", ids[2], "c"]) == 2)
    #expect(timeline.readingTurn(onScreen: ["c"]) == 2)
    #expect(timeline.readingTurn(onScreen: []) == nil)
  }

  /// An earlier part's last turn is not the live one, even with its prompt in sight.
  @Test func anEarlierPartsLastTurnIsNotTheLiveOne() {
    var earlier = Transcript()
    earlier.addPrompt("Start", running: false)
    earlier.apply(text("e1", "Hi"))
    var transcript = Transcript()
    transcript.addNotice("Resumed")
    var timeline = TranscriptTimeline()
    timeline.append(earlier.grouped().top, idPrefix: "earlier:X:", earlierAgent: "Codex")
    timeline.append(transcript.grouped().top)
    #expect(timeline.readingTurn(onScreen: ["earlier:X:e1", timeline.turns[1].id]) == 0)
  }

  @Test(arguments: [false, true])
  func currentRowsMatchExplicitGrouping(withChild: Bool) {
    var transcript = Transcript()
    transcript.addPrompt("First")
    transcript.apply(call("a1", .shell(command: "ls")))
    if withChild {
      transcript.apply(.itemStarted(.init(id: "c1", parent: "a1", kind: .text("inside"))))
    }
    transcript.apply(.turnEnded(TurnSummary(outcome: .completed)))
    transcript.addPrompt("Second")
    transcript.apply(text("r2", "Done"))
    var expected = TranscriptTimeline()
    expected.append(transcript.grouped().top)
    var actual = TranscriptTimeline()
    let groups = actual.appendCurrent(transcript)
    #expect(groups.top.map(\.id) == transcript.grouped().top.map(\.id))
    #expect(groups.children["a1"]?.first?.id == (withChild ? "c1" : nil))
    #expect(actual.turns == expected.turns)
    let probes: [Set<String>] = [[], ["a1"], ["c1", "unknown"], ["a1", "r2"], ["prompt#2"]]
    for rows in probes {
      #expect(actual.turns(onScreen: rows) == expected.turns(onScreen: rows))
      #expect(actual.readingTurn(onScreen: rows) == expected.readingTurn(onScreen: rows))
      #expect(actual.turns(containing: rows) == expected.turns(containing: rows))
    }
    let snapshot = actual
    actual.append(transcript.grouped().top, idPrefix: "next:")
    #expect(actual.turns(containing: ["a1", "next:r2"]) == [0, 3])
    #expect(snapshot.turns(containing: ["a1", "next:r2"]) == [0])
  }

  /// Not a test: what `TranscriptView.body` works out from the whole transcript on every
  /// update it draws (20 a second while a reply streams), on a long session: 500 turns of a
  /// prompt, 8 tool calls and a reply, 5,000 rows. `DRAKAR_BENCH=1 swift test -c release
  /// --filter TranscriptTimelineTests`.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["DRAKAR_BENCH"] != nil))
  func bodyDerivationCost() {
    var transcript = Transcript()
    for turn in 0..<500 {
      transcript.addPrompt("Turn \(turn): fix the next thing, then run the tests again")
      for step in 0..<8 {
        transcript.apply(call("t\(turn).\(step)", .shell(command: "make test")))
      }
      transcript.apply(text("r\(turn)", String(repeating: "word ", count: 120)))
      transcript.apply(.turnEnded(TurnSummary(outcome: .completed)))
    }
    let rounds = 50
    let clock = ContinuousClock()
    var groups = transcript.grouped()
    let grouped = clock.measure { for _ in 0..<rounds { groups = transcript.grouped() } }
    var lookups = 0
    let rows: [Set<String>] = stride(from: 0, to: groups.top.count, by: 97).map {
      [groups.top[$0].id]
    }
    // Both variants assign `groups`, as the view does, so neither is charged for work the
    // other skips. DRAKAR_BENCH_REVERSE=1 runs the candidate first, to rule out order effects.
    func measureBaseline() -> Duration {
      clock.measure {
        for _ in 0..<rounds {
          var timeline = TranscriptTimeline()
          groups = transcript.grouped()
          timeline.append(groups.top)
          timeline.settle(transcript)
          for r in rows { lookups &+= timeline.turns(containing: r).count }
        }
      }
    }
    func measureCandidate() -> Duration {
      clock.measure {
        for _ in 0..<rounds {
          var timeline = TranscriptTimeline()
          groups = timeline.appendCurrent(transcript)
          timeline.settle(transcript)
          for r in rows { lookups &+= timeline.turns(containing: r).count }
        }
      }
    }
    let timeline: Duration
    let current: Duration
    if ProcessInfo.processInfo.environment["DRAKAR_BENCH_REVERSE"] == "1" {
      current = measureCandidate()
      timeline = measureBaseline()
    } else {
      timeline = measureBaseline()
      current = measureCandidate()
    }
    var a = TranscriptTimeline()
    a.append(transcript.grouped().top)
    a.settle(transcript)
    var b = TranscriptTimeline()
    _ = b.appendCurrent(transcript)
    b.settle(transcript)
    #expect(a.turns == b.turns)
    for r in rows { #expect(a.turns(containing: r) == b.turns(containing: r)) }
    let days = clock.measure {
      for _ in 0..<rounds {
        var previous: Date?
        _ = Transcript.dayStarts(in: groups.top, after: &previous)
      }
    }
    func each(_ d: Duration) -> String {
      String(
        format: "%.0f µs",
        (Double(d.components.seconds) * 1e6 + Double(d.components.attoseconds) / 1e12)
          / Double(rounds))
    }
    print(
      "BENCH body: \(transcript.entries.count) entries; per update grouped \(each(grouped)), grouped + append + lookups \(each(timeline)), appendCurrent + lookups \(each(current)) (\(lookups) hits), day starts \(each(days))"
    )
  }
}

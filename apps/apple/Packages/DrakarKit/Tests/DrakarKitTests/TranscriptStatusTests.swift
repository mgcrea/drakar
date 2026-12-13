import DrakarKit
import Foundation
import Testing

/// The status is what other windows read about a session, so it must say what the transcript
/// says about the things they show.
@Suite("A transcript's status")
struct TranscriptStatusTests {
  private func history(_ lines: [String]) -> Transcript {
    Transcript.history(lines: lines.map { Data($0.utf8) })
  }

  /// The edit count moves with a file-change call and its answer, and with nothing a reply
  /// streams, so that a count of the files edited kept by it is read again only then.
  @Test func theEditCountMovesWithFileChangesOnly() {
    var transcript = Transcript()
    transcript.addPrompt("Edit it")
    func call(_ id: String, _ kind: ToolKind) -> AgentEvent {
      .itemStarted(
        .init(
          id: id, parent: nil,
          kind: .tool(.init(id: id, name: "T", input: .object([:]), kind: kind))))
    }
    transcript.apply(call("read", .read(path: "a.swift")))
    transcript.apply(.toolResult(callID: "read", .init(content: "", isError: false)))
    #expect(transcript.status.editCount == 0)
    transcript.apply(call("edit", .fileChange(path: "a.swift", edits: [])))
    let added = transcript.status.editCount
    #expect(added > 0)
    transcript.apply(.itemStarted(.init(id: "r", parent: nil, kind: .text("Done"))))
    transcript.apply(.itemDelta(id: "r", .text(" now.")))
    #expect(transcript.status.editCount == added)
    transcript.apply(.toolResult(callID: "edit", .init(content: "", isError: true)))
    #expect(transcript.status.editCount > added)
  }

  /// A session skips taking the status for an event `keepsStatus` names, so the status
  /// taken after one must be the one before: text growing while a turn runs. Once the turn
  /// has ended the closing text reads it, and the status is taken again.
  @Test func textGrowingInARunningTurnKeepsTheStatus() {
    var transcript = Transcript()
    transcript.addPrompt("Explain")
    transcript.apply(.turnStarted)
    transcript.apply(.itemStarted(.init(id: "t", parent: nil, kind: .thinking("Hm"))))
    transcript.apply(.itemStarted(.init(id: "r", parent: nil, kind: .text("It"))))
    for delta in [
      AgentEvent.itemDelta(id: "r", .text(" works")), .itemDelta(id: "t", .thinking("m")),
    ] {
      #expect(transcript.keepsStatus(delta))
      let before = transcript.status
      transcript.apply(delta)
      #expect(transcript.status == before)
    }
    transcript.apply(.turnEnded(.init(outcome: .completed)))
    let delta = AgentEvent.itemDelta(id: "r", .text("."))
    #expect(!transcript.keepsStatus(delta))
    #expect(!transcript.keepsStatus(.turnStarted))
  }

  @Test func anEmptyTranscriptHasTheEmptyStatus() {
    #expect(Transcript().status == Transcript.Status())
  }

  @Test func itNamesTheFirstPromptByItsOpening() {
    let long = String(repeating: "word ", count: 40)
    let status = history([
      #"{"type":"user","message":{"role":"user","content":""# + long + #""}}"#,
      #"{"type":"user","message":{"role":"user","content":"second"}}"#,
    ]).status
    #expect(status.hasEntries)
    #expect(status.firstPrompt == String(long.prefix(80)))
  }

  /// A history cut to its tail can start mid-reply: the first prompt is wherever it lands,
  /// and there may be none.
  @Test func theFirstPromptNeedNotBeTheFirstEntry() {
    let reply =
      #"{"type":"assistant","message":{"id":"m0","stop_reason":null,"content":[{"type":"text","text":"…and done."}]}}"#
    #expect(history([reply]).status.firstPrompt == nil)
    let status = history([
      reply, #"{"type":"user","message":{"role":"user","content":"Next one"}}"#,
      #"{"type":"user","message":{"role":"user","content":"And another"}}"#,
    ]).status
    #expect(status.firstPrompt == "Next one")
  }

  @Test func itCarriesTheClosingTextATurnEndedOn() {
    let transcript = history([
      #"{"type":"user","message":{"role":"user","content":"Build it"}}"#,
      #"{"type":"assistant","message":{"id":"m1","stop_reason":"end_turn","content":[{"type":"text","text":"Want me to commit it?"}]}}"#,
      #"{"type":"system","subtype":"turn_duration"}"#,
    ])
    #expect(transcript.status.closingText == transcript.closingText)
    #expect(transcript.status.closingText?.text == "Want me to commit it?")
    #expect(!transcript.status.isRunning)
  }
}

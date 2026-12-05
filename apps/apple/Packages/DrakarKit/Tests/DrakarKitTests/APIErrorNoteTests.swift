import DrakarKit
import Foundation
import Testing

@Suite("A turn the API refused")
struct APIErrorNoteTests {
  /// The 5-hour limit as a transcript file keeps it (Claude Code 2.1.334), trimmed.
  private static let historyLine = #"""
    {"type":"assistant","isSidechain":false,"uuid":"u1","timestamp":"2026-11-30T10:36:25.026Z","message":{"id":"33057c05","model":"<synthetic>","role":"assistant","stop_reason":"stop_sequence","usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0},"content":[{"type":"text","text":"You've hit your 5-hour limit · resets 1:10pm (Europe/Paris)"}]},"apiError":"usage_limit_reached","apiErrorParams":{"rate_limit_info":{"status":"rejected","resetsAt":1796040600,"rateLimitType":"five_hour"}},"error":"rate_limit","isApiErrorMessage":true,"apiErrorStatus":429}
    """#

  /// `json` translated as written `at`; nil is now.
  private func events(_ json: String..., at written: Date? = nil) throws -> [AgentEvent] {
    var translator = ClaudeTranslator()
    return try json.flatMap {
      translator.translate(try StreamMessage(line: Data($0.utf8)), at: written)
    }
  }

  private func notes(_ events: [AgentEvent]) -> [AgentEvent.Note] {
    events.compactMap { if case .note(let note) = $0 { note } else { nil } }
  }

  @Test func aHistoryLineIsANoteWithItsWindowAndReset() throws {
    var translator = ClaudeTranslator()
    let events = translator.history(try JSONValue.parse(Data(Self.historyLine.utf8)))
    let note = try #require(notes(events).first)
    #expect(note.isFailure)
    #expect(note.text == "You've hit your 5-hour limit · resets 1:10pm (Europe/Paris)")
    #expect(note.apiError?.kind == .rateLimit)
    #expect(note.apiError?.window == .fiveHour)
    #expect(note.apiError?.resetsAt == Date(timeIntervalSince1970: 1_796_040_600))
    #expect(note.apiError?.title == "5-hour limit reached")
    // Not a reply: no text item, and its zero usage is no context reading.
    #expect(!events.contains { if case .itemCompleted = $0 { true } else { false } })
    #expect(!events.contains { if case .usage = $0 { true } else { false } })
  }

  /// A stream line names the kind only: the rejected `rate_limit_event` before it gives the
  /// window and the reset.
  @Test func aStreamLineTakesItsResetFromTheRejection() throws {
    let events = try events(
      #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"seven_day","unifiedWindows":{"seven_day":{"utilization":1,"resetsAt":1796450400}}}}"#,
      #"{"type":"assistant","error":"rate_limit","message":{"id":"m","model":"<synthetic>","content":[{"type":"text","text":"You've hit your weekly limit · resets Dec 5 at 6am (Europe/Paris)"}]}}"#,
      // Before the reset: written now, once it passed, the rejection reads as stale.
      at: Date(timeIntervalSince1970: 1_796_198_400)  // 2026-12-02 07:00 in Paris
    )
    let error = try #require(notes(events).first?.apiError)
    #expect(error.window == .sevenDay)
    #expect(error.resetsAt == Date(timeIntervalSince1970: 1_796_450_400))
  }

  /// A rejection whose reset passed before this line is an older limit's: the text wins.
  @Test func aStaleRejectionGivesWayToTheText() throws {
    var translator = ClaudeTranslator()
    let written = Date(timeIntervalSince1970: 1_796_198_400)  // 2026-12-02 07:00 in Paris
    _ = translator.translate(
      try StreamMessage(
        line: Data(
          #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour","resetsAt":1796000000}}"#
            .utf8)), at: written)
    let message = try StreamMessage(
      line: Data(
        #"{"type":"assistant","error":"rate_limit","message":{"id":"m","model":"<synthetic>","content":[{"type":"text","text":"You've hit your weekly limit · resets Dec 5 at 6am (Europe/Paris)"}]}}"#
          .utf8))
    let error = try #require(notes(translator.translate(message, at: written)).first?.apiError)
    #expect(error.window == .sevenDay)
    #expect(error.resetsAt == Date(timeIntervalSince1970: 1_796_446_800))
  }

  /// Nothing structured: the CLI's own words say it.
  @Test func theTextGivesTheResetWhenNothingElseDoes() throws {
    var translator = ClaudeTranslator()
    let written = Date(timeIntervalSince1970: 1_796_198_400)  // 2026-12-02 06:00 UTC
    let message = try StreamMessage(
      line: Data(
        #"{"type":"assistant","error":"rate_limit","message":{"id":"m","model":"<synthetic>","content":[{"type":"text","text":"You've hit your weekly limit · resets Dec 5 at 6am (Europe/Paris)"}]}}"#
          .utf8))
    let error = try #require(notes(translator.translate(message, at: written)).first?.apiError)
    #expect(error.window == .sevenDay)
    // 6:00 in Paris on 5 December is 5:00 UTC.
    #expect(error.resetsAt == Date(timeIntervalSince1970: 1_796_446_800))
  }

  @Test func aTimeAloneIsItsNextOne() throws {
    var translator = ClaudeTranslator()
    let written = Date(timeIntervalSince1970: 1_796_198_400)  // 07:00 in Paris
    let message = try StreamMessage(
      line: Data(
        #"{"type":"assistant","error":"rate_limit","message":{"id":"m","model":"<synthetic>","content":[{"type":"text","text":"You've hit your 5-hour limit · resets 1:10am (Europe/Paris)"}]}}"#
          .utf8))
    let error = try #require(notes(translator.translate(message, at: written)).first?.apiError)
    // 01:10 in Paris the next day, 00:10 UTC on 3 December.
    #expect(error.resetsAt == Date(timeIntervalSince1970: 1_796_256_600))
  }

  @Test func anAssistantReplyIsNoError() throws {
    let events = try events(
      #"{"type":"assistant","message":{"id":"m","model":"claude-opus-5-5","content":[{"type":"text","text":"You've hit your limit of patience"}]}}"#
    )
    #expect(notes(events).isEmpty)
  }

  @Test func anotherKindIsAFailureWithoutALimit() throws {
    let events = try events(
      #"{"type":"assistant","error":"authentication_failed","message":{"id":"m","model":"<synthetic>","content":[{"type":"text","text":"Not logged in · Please run /login"}]}}"#
    )
    let error = try #require(notes(events).first?.apiError)
    #expect(error.kind == .authentication)
    #expect(!error.isLimit(at: .now))
  }

  /// The transcript holds the limit as the session's until a reply comes, and the `result`
  /// repeating the text adds nothing.
  @Test func theTranscriptHoldsTheLimitUntilAReply() throws {
    var translator = ClaudeTranslator()
    var transcript = Transcript()
    for event in translator.history(try JSONValue.parse(Data(Self.historyLine.utf8))) {
      transcript.apply(event)
    }
    transcript.apply(
      .turnEnded(
        TurnSummary(
          outcome: .failed,
          failureText: "You've hit your 5-hour limit · resets 1:10pm (Europe/Paris)")))
    #expect(transcript.entries.count == 1)
    #expect(transcript.entries.first?.apiError?.window == .fiveHour)
    #expect(transcript.status.usageLimit?.window == .fiveHour)
    #expect(transcript.status.closingText == nil)

    transcript.apply(
      .usage(
        .init(
          messageID: "r", usage: TokenUsage(input: 10, cacheCreation: 0, cacheRead: 0, output: 5),
          model: nil, at: nil)))
    #expect(transcript.status.usageLimit == nil)
  }

  @Test func aLimitHoldsUntilItsReset() {
    let reset = Date(timeIntervalSince1970: 1000)
    let error = APIErrorNote(kind: .rateLimit, text: "", resetsAt: reset, window: .fiveHour)
    #expect(error.isLimit(at: reset.addingTimeInterval(-1)))
    #expect(!error.isLimit(at: reset))
    #expect(APIErrorNote(kind: .rateLimit, text: "").isLimit(at: .now))
  }
}

import Foundation
import Testing

@testable import DrakarKit

/// When each message was written: live by its arrival, in a history by the line's own time,
/// and nothing where a history says none. What the transcript's times and day dividers, and
/// the rail's hover label, read.
@Suite("Transcript dates")
struct TranscriptDatesTests {
  private static let utc = TimeZone(identifier: "UTC")!
  private static var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    return calendar
  }

  private func date(_ text: String) -> Date {
    try! Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
  }

  private func line(_ json: String) throws -> JSONValue { try JSONValue.parse(Data(json.utf8)) }

  /// Asked once per day met, it answers as `isDate(_:inSameDayAs:)` does: on the day, across
  /// midnight both ways, and for a pair on another day than the one it last looked up.
  @Test func sameDayAgreesWithTheCalendar() {
    var sameDay = SameDay(calendar: Self.calendar)
    let dates = [
      "2026-11-28T09:00:00.000Z", "2026-11-28T23:59:59.000Z", "2026-11-29T00:00:00.000Z",
      "2026-11-28T12:00:00.000Z", "2026-12-03T08:00:00.000Z", "2026-12-03T22:00:00.000Z",
    ].map(date)
    for earlier in dates {
      for later in dates {
        #expect(
          sameDay.check(later, as: earlier)
            == Self.calendar.isDate(earlier, inSameDayAs: later), "\(earlier) \(later)")
      }
    }
  }

  /// A prompt's headline is its first line with text, trimmed, however long the rest.
  @Test func aHeadlineIsTheFirstLineWithText() {
    var transcript = Transcript()
    transcript.addPrompt(
      "\n  \n\t  Fix the build  \nIt fails on CI\n" + String(repeating: "log\n", count: 1000))
    transcript.addPrompt("One line")
    transcript.addPrompt(" \n\n ")
    #expect(transcript.entries.map(\.headline) == ["Fix the build", "One line", nil])
  }

  @Test func aHistoryDatesItsEntriesByTheirLines() throws {
    var feed = ClaudeFeed()
    for json in [
      #"{"type":"user","uuid":"u1","timestamp":"2026-11-28T09:15:00.000Z","message":{"role":"user","content":"Fix the build"}}"#,
      #"{"type":"assistant","timestamp":"2026-11-28T09:16:30.000Z","message":{"id":"m1","role":"assistant","content":[{"type":"text","text":"Done."}]}}"#,
      #"{"type":"user","uuid":"u2","message":{"role":"user","content":"Undated"}}"#,
    ] {
      feed.applyHistory(try line(json))
    }
    #expect(
      feed.entries.map(\.at) == [
        date("2026-11-28T09:15:00.000Z"), date("2026-11-28T09:16:30.000Z"), nil,
      ])
  }

  /// Read, the history leaves live prompts dated by their arrival, not by its last line.
  @Test func whatFollowsAHistoryIsDatedLive() throws {
    var transcript = Transcript.history(lines: [
      Data(
        #"{"type":"user","uuid":"u1","timestamp":"2026-11-28T09:15:00.000Z","message":{"role":"user","content":"Old"}}"#
          .utf8)
    ])
    let now = date("2026-11-30T18:00:00.000Z")
    transcript.addPrompt("New", at: now)
    #expect(transcript.entries.last?.at == now)
  }

  @Test func streamingKeepsWhenAnItemBegan() {
    var transcript = Transcript()
    let start = date("2026-11-30T10:00:00.000Z")
    transcript.apply(.itemStarted(.init(id: "t", parent: nil, kind: .text(""))), at: start)
    transcript.apply(
      .itemCompleted(.init(id: "t", parent: nil, kind: .text("Hello"))),
      at: start.addingTimeInterval(20))
    #expect(transcript.entries.map(\.at) == [start])
  }

  @Test func aCodexHistoryIsDatedByItsItems() throws {
    let items = try JSONValue.parse(
      Data(
        #"""
        [{"turnId":"t1","startedAtMs":1764320100000,"item":{"type":"userMessage","id":"u1","content":[{"type":"text","text":"one"}]}},
         {"turnId":"t1","item":{"type":"agentMessage","id":"a1","text":"Hi"}}]
        """#.utf8))
    var transcript = Transcript()
    for event in CodexTranslator.history(items.arrayValue ?? []) { transcript.apply(event) }
    let prompt = transcript.entries.first { $0.kind == .prompt("one") }
    #expect(prompt?.at == Date(timeIntervalSince1970: 1_764_320_100))
    #expect(transcript.entries.first { $0.kind == .text("Hi") }?.at == nil)
  }

  @Test func anAntigravityHistoryIsNotDated() {
    let updates: [JSONValue] = [
      .object([
        "sessionUpdate": .string("user_message_chunk"),
        "content": .object(["type": .string("text"), "text": .string("Hello")]),
      ])
    ]
    var transcript = Transcript()
    for event in AgyTranslator.history(updates) { transcript.apply(event) }
    #expect(!transcript.entries.isEmpty)
    #expect(transcript.entries.allSatisfy { $0.at == nil })
  }

  @Test func theFirstPromptOfEachDayStartsOne() {
    var transcript = Transcript()
    transcript.addPrompt("a", running: false, at: date("2026-11-28T09:00:00.000Z"))
    transcript.addPrompt("b", running: false, at: date("2026-11-28T17:00:00.000Z"))
    transcript.addPrompt("c", running: false, at: date("2026-11-30T08:00:00.000Z"))
    var previous: Date?
    let starts = Transcript.dayStarts(
      in: transcript.entries, after: &previous, calendar: Self.calendar)
    #expect(starts == ["prompt#1", "prompt#3"])

    // The next part carries on from the last prompt's day.
    var next = Transcript()
    next.addPrompt("d", running: false, at: date("2026-11-30T09:00:00.000Z"))
    #expect(
      Transcript.dayStarts(in: next.entries, after: &previous, calendar: Self.calendar).isEmpty)
  }

  @Test func aTurnKnowsWhenItRanAndWhetherItStartsADay() {
    var transcript = Transcript()
    transcript.addPrompt("a", running: false, at: date("2026-11-28T09:00:00.000Z"))
    transcript.apply(
      .itemStarted(.init(id: "x", parent: nil, kind: .text("ok"))),
      at: date("2026-11-28T09:06:00.000Z"))
    transcript.addPrompt("b", running: false, at: date("2026-11-28T10:00:00.000Z"))
    transcript.addPrompt("c", running: false, at: date("2026-11-29T10:00:00.000Z"))
    var timeline = TranscriptTimeline()
    timeline.calendar = Self.calendar
    timeline.append(transcript.grouped().top)
    #expect(timeline.turns.map(\.startsDay) == [true, false, true])
    #expect(timeline.turns[0].startedAt == date("2026-11-28T09:00:00.000Z"))
    #expect(timeline.turns[0].lastAt == date("2026-11-28T09:06:00.000Z"))
  }

  @Test func daysAreNamedFromToday() {
    let now = date("2026-11-30T15:00:00.000Z")
    let locale = Locale(identifier: "en_GB")
    func day(_ text: String) -> String {
      MessageTime.day(date(text), now: now, calendar: Self.calendar, locale: locale)
    }
    #expect(day("2026-11-30T01:00:00.000Z") == "Today")
    #expect(day("2026-11-29T23:00:00.000Z") == "Yesterday")
    #expect(day("2026-11-26T12:00:00.000Z") == "Thursday")
    #expect(day("2026-11-02T12:00:00.000Z") == "Monday 2 November")
    // The year only when it is not this one, wherever the locale puts it.
    #expect(day("2025-11-02T12:00:00.000Z").contains("2025"))
    #expect(!day("2026-11-02T12:00:00.000Z").contains("2026"))
  }

  @Test func aStampSaysItsDayOnlyBeforeToday() {
    let now = date("2026-11-30T15:00:00.000Z")
    let locale = Locale(identifier: "en_GB")
    func stamp(_ text: String) -> String {
      MessageTime.stamp(date(text), now: now, calendar: Self.calendar, locale: locale)
    }
    #expect(stamp("2026-11-30T14:32:00.000Z") == "14:32")
    #expect(stamp("2026-11-29T14:32:00.000Z") == "Yesterday 14:32")
    #expect(stamp("2026-11-20T14:32:00.000Z") == "20 Nov 14:32")
  }

  @Test func aCaptureClockIgnoresTheWallClock() {
    let launch = date("2026-12-04T12:46:00.000Z")
    let sent = launch.addingTimeInterval(-11 * 60)
    let clock = MessageTime.clock(sent, launch: launch)
    // The formatter puts a narrow no-break space before PM, so match the pieces.
    #expect(clock.contains("1:49"))
    #expect(clock.contains("PM"))
    let later = date("2026-08-01T03:15:00.000Z")
    #expect(MessageTime.clock(later.addingTimeInterval(-11 * 60), launch: later) == clock)
    #expect(MessageTime.clock(sent) == sent.formatted(.dateTime.hour().minute()))
  }

  @Test func aSpanIsRoundedForAGlance() {
    #expect(MessageTime.span(0.4) == nil)
    #expect(MessageTime.span(360) != nil)
    #expect(MessageTime.span(360)?.contains("6") == true)
  }
}

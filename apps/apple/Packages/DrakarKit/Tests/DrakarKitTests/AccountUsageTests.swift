import DrakarKit
import Foundation
import Testing

@Suite("An account's plan usage")
struct AccountUsageTests {

  private func json(_ text: String) throws -> JSONValue { try JSONValue.parse(Data(text.utf8)) }

  /// `cachedUsageUtilization` as Claude Code 2.1.288 wrote it on 2026-10-04: whole percents,
  /// ISO-8601 resets with six fractional digits.
  private let cache = #"""
    {"accountUuid":"a","fetchedAtMs":1791023000000,"utilization":{
      "five_hour":{"utilization":37,"resets_at":"2026-10-03T10:30:00.633102+00:00","limit_dollars":null},
      "seven_day":{"utilization":83,"resets_at":"2026-10-05T13:59:59.633120+00:00"},
      "seven_day_oauth_apps":null}}
    """#

  /// `rate_limit_info` from the turn-with-tool capture: fractions, epoch seconds.
  private let live = #"""
    {"status":"allowed","resetsAt":1791023400,"rateLimitType":"five_hour","overageStatus":"rejected",
     "isUsingOverage":false,"unifiedWindows":{"five_hour":{"utilization":0.32,"resetsAt":1791023400},
     "seven_day":{"utilization":0.54,"resetsAt":1791208800}}}
    """#

  @Test func readsTheCache() throws {
    let usage = try #require(AccountUsage(cache: json(cache)))
    #expect(usage.source == .cache)
    #expect(usage.readAt == Date(timeIntervalSince1970: 1_791_023_000))
    #expect(usage.fiveHour?.percent == 37)
    #expect(usage.fiveHour?.resetsAt.map { Int($0.timeIntervalSince1970) } == 1_791_023_400)
    #expect(usage.sevenDay?.percent == 83)
  }

  @Test func readsALiveEvent() throws {
    let now = Date(timeIntervalSince1970: 1_791_023_100)
    let usage = try #require(AccountUsage(live: json(live), at: now))
    #expect(usage.source == .live)
    #expect(usage.readAt == now)
    #expect(
      usage.fiveHour
        == UsageWindow(percent: 32, resetsAt: Date(timeIntervalSince1970: 1_791_023_400)))
    #expect(usage.sevenDay?.percent == 54)
    #expect(usage.fiveHour?.isRejected == false)
  }

  /// The two shapes differ in units, not in meaning.
  @Test func bothShapesMeanTheSame() throws {
    let fromCache = try #require(
      AccountUsage(
        cache: json(
          #"{"fetchedAtMs":0,"utilization":{"five_hour":{"utilization":32,"resets_at":"2026-10-03T10:30:00+00:00"}}}"#
        )))
    let fromLive = try #require(
      AccountUsage(
        live: json(#"{"unifiedWindows":{"five_hour":{"utilization":0.32,"resetsAt":1791023400}}}"#))
    )
    #expect(fromCache.fiveHour == fromLive.fiveHour)
  }

  @Test func aRejectedEventMarksTheWindowItNames() throws {
    let usage = try #require(
      AccountUsage(
        live: json(
          #"{"status":"rejected","rateLimitType":"seven_day","unifiedWindows":{"five_hour":{"utilization":0.4,"resetsAt":1},"seven_day":{"utilization":0.97,"resetsAt":2}}}"#
        )))
    #expect(usage.sevenDay?.isRejected == true)
    #expect(usage.fiveHour?.isRejected == false)
    #expect(usage.sevenDay?.level == .critical)
  }

  /// `cachedUsageUtilization` as Claude Code 2.1.353 wrote it on 2026-12-20: a model's own
  /// week is a `weekly_scoped` row of `limits`.
  @Test func readsAModelsOwnWeekFromTheCache() throws {
    let usage = try #require(
      AccountUsage(
        cache: json(
          #"""
          {"fetchedAtMs":1797778122508,"utilization":{"five_hour":null,
           "seven_day":{"utilization":70,"utilization_precise":69.2,"resets_at":"2026-12-21T14:00:00+00:00"},
           "limits":[
            {"kind":"weekly_all","group":"weekly","percent":70,"resets_at":"2026-12-21T14:00:00+00:00","scope":null},
            {"kind":"weekly_scoped","group":"weekly","percent":94,"percent_precise":93.9,
             "resets_at":"2026-12-21T14:00:00+00:00",
             "scope":{"model":{"id":null,"display_name":"Fable"},"surface":null},"scope_key":"fable"}]}}
          """#)))
    #expect(usage.models.keys.sorted() == ["fable"])
    #expect(usage.models["fable"]?.window.percent == 94)
    #expect(usage.models["fable"]?.readAt == usage.readAt)
    #expect(usage.modelLimit(for: "claude-fable-5-2")?.window.percent == 94)
    #expect(usage.modelLimit(for: "fable[1m]")?.window.percent == 94)
    #expect(usage.modelLimit(for: "claude-opus-5-5") == nil)
    // `utilization_precise`, rounded as a live event's 0.69 is.
    #expect(usage.sevenDay?.percent == 69)
  }

  /// `rate_limit_event` from Claude Code 2.1.353: `usageScopes` by an opaque id, and a
  /// `claimed` one that may be a subagent's model. The cache names them; a live event leaves
  /// them alone.
  @Test func aLiveEventLeavesModelLimitsToTheCache() throws {
    let info = try json(
      #"""
      {"status":"allowed","unifiedWindows":{"seven_day":{"utilization":0.69,"resetsAt":1797861600}},
       "usageScopes":{"claimed":{"utilization":0.95,"resets_at":1797861600,"at_limit":true},
        "others":{"264d05e766ec":{"utilization":0.94,"resets_at":1797861600,"at_limit":false}}}}
      """#)
    let usage = try #require(AccountUsage(live: info))
    #expect(usage.models.isEmpty)
    #expect(usage.sevenDay?.percent == 69)
  }

  /// A live event newer than the cache keeps the cache's model limits, read when the cache
  /// was, so that an old one does not pass for fresh; the newer of two readings of one wins.
  @Test func eachModelLimitKeepsItsOwnReadingTime() {
    func limit(_ percent: Int, at seconds: Double) -> AccountUsage.ModelLimit {
      .init(
        UsageWindow(percent: percent, resetsAt: nil), readAt: Date(timeIntervalSince1970: seconds))
    }
    let cache = AccountUsage(
      fiveHour: nil, sevenDay: UsageWindow(percent: 50, resetsAt: nil),
      models: ["fable": limit(90, at: 1)], readAt: Date(timeIntervalSince1970: 1), source: .cache)
    let live = AccountUsage(
      fiveHour: nil, sevenDay: UsageWindow(percent: 51, resetsAt: nil),
      readAt: Date(timeIntervalSince1970: 2), source: .live)
    for merged in [live.merged(cache), cache.merged(live)] {
      #expect(merged.sevenDay?.percent == 51)
      #expect(merged.models["fable"] == limit(90, at: 1))
    }
    let newerCache = AccountUsage(
      fiveHour: nil, sevenDay: nil, models: ["fable": limit(99, at: 3)],
      readAt: Date(timeIntervalSince1970: 3), source: .cache)
    let older = AccountUsage(
      fiveHour: nil, sevenDay: nil, models: ["fable": limit(90, at: 1)],
      readAt: Date(timeIntervalSince1970: 4), source: .live)
    #expect(older.merged(newerCache).models["fable"] == limit(99, at: 3))
  }

  @Test(arguments: [
    ("claude-fable-5-2", "fable"), ("fable[1m]", "fable"), ("Fable", "fable"),
    ("claude-opus-5-5[1m]", "opus"), ("sonnet", "sonnet"),
  ])
  func namesAModelsFamily(_ model: String, _ family: String) {
    #expect(AccountUsage.modelFamily(model) == family)
  }

  /// A shape change drops the reading; it must not read as an empty plan.
  @Test func aLiveEventWithoutWindowsIsNoReading() throws {
    #expect(AccountUsage(live: try json(#"{"status":"allowed","resetsAt":1791023400}"#)) == nil)
    #expect(AccountUsage(live: .null) == nil)
  }

  @Test func aCacheWithoutWindowsIsNoReading() throws {
    #expect(AccountUsage(cache: try json(#"{"fetchedAtMs":1,"utilization":{}}"#)) == nil)
  }

  @Test func theNewerReadingWins() {
    let old = AccountUsage(
      fiveHour: UsageWindow(percent: 10, resetsAt: nil), sevenDay: nil,
      readAt: Date(timeIntervalSince1970: 100), source: .cache)
    let new = AccountUsage(
      fiveHour: UsageWindow(percent: 20, resetsAt: nil), sevenDay: nil,
      readAt: Date(timeIntervalSince1970: 200), source: .live)
    #expect(old.merged(new) == new)
    #expect(new.merged(old) == new)
    #expect(new.merged(nil) == new)
  }

  /// A cache read before the window reset describes a window that has since been emptied.
  @Test func aWindowPastItsResetIsEmpty() {
    let window = UsageWindow(
      percent: 83, resetsAt: Date(timeIntervalSince1970: 1000), isRejected: true)
    #expect(window.current(at: Date(timeIntervalSince1970: 999)) == window)
    #expect(window.current(at: Date(timeIntervalSince1970: 1000)).percent == 0)
    #expect(window.current(at: Date(timeIntervalSince1970: 1000)).isRejected == false)
  }

  @Test(arguments: [
    (0, UsageWindow.Level.normal), (69, .normal), (70, .high), (89, .high), (90, .critical),
    (100, .critical),
  ])
  func tintsByThreshold(_ percent: Int, _ level: UsageWindow.Level) {
    #expect(UsageWindow(percent: percent, resetsAt: nil).level == level)
  }

  @Test func isStaleAfterTenMinutes() {
    let usage = AccountUsage(
      fiveHour: nil, sevenDay: nil, readAt: Date(timeIntervalSince1970: 0), source: .cache)
    #expect(!usage.isStale(at: Date(timeIntervalSince1970: 600)))
    #expect(usage.isStale(at: Date(timeIntervalSince1970: 601)))

    let probed = AccountUsage(
      fiveHour: nil, sevenDay: nil, readAt: Date(timeIntervalSince1970: 0), source: .probe)
    #expect(!probed.isStale(at: Date(timeIntervalSince1970: 600)))
    #expect(probed.isStale(at: Date(timeIntervalSince1970: 601)))

    // A Codex session log reading ages by window rollover, never by clock staleness.
    let sessionLog = AccountUsage(
      fiveHour: nil, sevenDay: nil, readAt: Date(timeIntervalSince1970: 0), source: .sessionLog)
    #expect(!sessionLog.isStale(at: Date(timeIntervalSince1970: 36_000)))
  }

  @Test func clampsPercentages() throws {
    let usage = try #require(
      AccountUsage(
        live: json(#"{"unifiedWindows":{"five_hour":{"utilization":1.4,"resetsAt":1}}}"#)))
    #expect(usage.fiveHour?.percent == 100)
  }
}

@Suite("A window's reset countdown")
struct UsageCountdownTests {
  private let now = Date(timeIntervalSince1970: 1_791_000_000)
  private let english = Locale(identifier: "en_US")

  private func text(_ seconds: TimeInterval) -> String {
    UsageCountdown.text(from: now, to: now.addingTimeInterval(seconds), locale: english)
  }

  @Test func daysAndHoursNeverWeeks() {
    #expect(text(6 * 86400 + 14 * 3600 + 59 * 60) == "6d 14h")
  }

  @Test func hoursAndMinutesFloor() {
    #expect(text(4 * 3600 + 40 * 60 + 59) == "4h 40m")
  }

  @Test func aZeroFieldIsDropped() {
    #expect(text(2 * 3600 + 30) == "2h")
  }

  @Test func theLastMinuteReadsOneMinute() {
    #expect(text(45) == "1m")
    #expect(text(-5) == "1m")
  }
}

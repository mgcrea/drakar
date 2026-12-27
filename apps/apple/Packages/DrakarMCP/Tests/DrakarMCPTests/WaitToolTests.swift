import DrakarKit
import Foundation
import MCPKit
import Testing

@testable import DrakarMCP

// Real time, polled every 10 ms: a wait that sees its move returns at once, and one that times
// out takes the 1 s the shortest timeout is held to.
@Suite("drakar_wait")
struct WaitToolTests {
  let source = FakeSessionSource()
  var table: ToolTable { Tools.table(source: source, recheckInterval: .milliseconds(10)) }

  static let a = "aaaaaaaa-1111"
  static let b = "bbbbbbbb-2222"

  private func wait(_ arguments: MCPKit.JSONValue) async -> ToolResult {
    await table.call(name: "drakar_wait", arguments: arguments, allowWrites: false)
  }

  private static func row(_ id: String, _ state: SessionState) -> SessionRow {
    SessionRow(id: id, agent: .claude, folder: "/Users/me/app", state: state, place: .window)
  }

  private static func movedIDs(_ result: ToolResult) -> [MCPKit.JSONValue]? {
    result.structuredContent?["moved"]?.arrayValue?.map { $0["id"] ?? .null }
  }

  @Test("attention returns the session that newly wants the person")
  func waitAttention() async throws {
    let waiting = Self.row(Self.a, .waiting)
    source.sessions = [waiting, Self.row(Self.b, .working)]
    source.attentionThen = [[AttentionItem(session: waiting, kind: .askedInText, text: "Ship?")]]

    let result = await wait(["timeout_seconds": 5])
    #expect(!result.isError)
    #expect(Self.movedIDs(result) == [.string(Self.a)])
    #expect(result.structuredContent?["timedOut"] == false)
    #expect(result.structuredContent?["moved"]?[0]?["state"] == "waiting")
    #expect(result.text == "1 session moved.")
  }

  @Test("turn_end returns a session that stopped working; attention does not")
  func waitTurnEnd() async throws {
    source.sessions = [Self.row(Self.a, .working)]
    source.liveThen = [[Self.row(Self.a, .idle)]]
    var result = await wait(["until": "turn_end", "timeout_seconds": 5])
    #expect(Self.movedIDs(result) == [.string(Self.a)])
    #expect(result.structuredContent?["moved"]?[0]?["state"] == "idle")

    source.sessions = [Self.row(Self.a, .working)]
    source.liveThen = [[Self.row(Self.a, .idle)]]
    result = await wait(["until": "attention", "timeout_seconds": 1])
    #expect(result.structuredContent?["timedOut"] == true)
  }

  @Test("turn_end gives what the turn said last; a transcript that can't be read, null")
  func waitTurnEndReply() async throws {
    source.transcripts = [
      Self.a: Transcript.history(
        lines: [
          #"{"type":"user","message":{"role":"user","content":"Old"}}"#,
          #"{"type":"assistant","message":{"id":"m0","content":[{"type":"text","text":"Old answer."}]}}"#,
          #"{"type":"user","message":{"role":"user","content":"Check it"}}"#,
          #"{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"Reading."}]}}"#,
          #"{"type":"assistant","message":{"id":"m2","stop_reason":"end_turn","content":[{"type":"text","text":"It holds."}]}}"#,
        ].map { Data($0.utf8) })
    ]
    source.sessions = [Self.row(Self.a, .working), Self.row(Self.b, .working)]
    source.liveThen = [[Self.row(Self.a, .idle), Self.row(Self.b, .idle)]]
    let result = await wait(["until": "turn_end", "timeout_seconds": 5])
    #expect(result.structuredContent?["moved"]?[0]?["reply"] == "It holds.")
    #expect(result.structuredContent?["moved"]?[0]?["replyTruncated"] == nil)
    #expect(result.structuredContent?["moved"]?[1]?["reply"] == .null)
  }

  @Test func reportsCurrentUsageLimitOnTurnEnd() async {
    let line = #"""
      {"type":"assistant","uuid":"u1","message":{"id":"m1","model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"Limit reached"}]},"apiErrorParams":{"rate_limit_info":{"status":"rejected","resetsAt":4070908800,"rateLimitType":"five_hour"}},"error":"rate_limit","isApiErrorMessage":true}
      """#
    source.transcripts = [Self.a: Transcript.history(lines: [Data(line.utf8)])]
    source.sessions = [Self.row(Self.a, .working)]
    source.liveThen = [[Self.row(Self.a, .idle)]]
    let result = await wait(["until": "turn_end", "timeout_seconds": 5])
    #expect(result.structuredContent?["moved"]?[0]?["usageLimited"] == .bool(true))
  }

  @Test(
    "A worker another agent took over is waited for under its old id, until that agent is done",
    arguments: ["settled", "turn_end"])
  func replacedWhileWaiting(_ until: String) async {
    var working = Self.row(Self.b, .working)
    working.replaces = [Self.a]
    working.continued = ["Codex took over."]
    var done = working
    done.state = .idle
    source.sessions = [Self.row(Self.a, .working)]
    source.liveThen = [[working], [working], [done]]
    let result = await wait([
      "until": .string(until), "sessions": [.string(Self.a)], "timeout_seconds": 5,
    ])
    #expect(Self.movedIDs(result) == [.string(Self.b)])
    #expect(result.structuredContent?["moved"]?[0]?["state"] == "idle")
    #expect(result.structuredContent?["moved"]?[0]?["replaces"] == [.string(Self.a)])
    #expect(result.structuredContent?["moved"]?[0]?["continued"] == ["Codex took over."])
  }

  @Test("A wait begun once it was taken over finds it, though its old session is listed as ended")
  func replacedBeforeWaiting() async {
    var working = Self.row(Self.b, .working)
    working.replaces = [Self.a]
    source.sessions = [working]
    source.ended = [Self.row(Self.a, .ended)]
    source.successors = [Self.a: Self.b]
    let result = await wait([
      "until": "settled", "sessions": [.string(Self.a)], "timeout_seconds": 1,
    ])
    #expect(result.structuredContent?["timedOut"] == true)
  }

  @Test("A limited worker nobody took over says why")
  func notContinued() async {
    var row = Self.row(Self.a, .idle)
    row.notContinued = "No other choice has usage left."
    source.sessions = [row]
    let result = await wait(["until": "settled", "sessions": [.string(Self.a)]])
    #expect(
      result.structuredContent?["moved"]?[0]?["notContinued"] == "No other choice has usage left.")
  }

  @Test("A turn that said nothing since its prompt has no reply")
  func replyNeedsTextSincePrompt() {
    let transcript = Transcript.history(
      lines: [
        #"{"type":"user","message":{"role":"user","content":"Old"}}"#,
        #"{"type":"assistant","message":{"id":"m0","content":[{"type":"text","text":"Old answer."}]}}"#,
        #"{"type":"user","message":{"role":"user","content":"Again"}}"#,
      ].map { Data($0.utf8) })
    #expect(TranscriptEncoding.reply(transcript) == nil)
    #expect(TranscriptEncoding.reply(Transcript()) == nil)
  }

  @Test("change and attention carry no reply")
  func onlyTurnEndReplies() async throws {
    source.sessions = [Self.row(Self.a, .working)]
    source.liveThen = [[Self.row(Self.a, .idle)]]
    let result = await wait(["until": "change", "timeout_seconds": 5])
    #expect(result.structuredContent?["moved"]?[0]?["reply"] == nil)
  }

  @Test("With nothing moving, the wait times out")
  func waitTimesOut() async throws {
    source.sessions = [Self.row(Self.a, .working)]
    let clock = ContinuousClock()
    let started = clock.now
    let result = await wait(["until": "change", "timeout_seconds": 0])
    #expect(clock.now - started >= .seconds(1))
    #expect(result.structuredContent == ["moved": [], "timedOut": true])
    #expect(result.text == "Nothing moved in 1 s.")
  }

  @Test("Only the named sessions are watched")
  func waitWatchesOnlyNamed() async throws {
    let before = [Self.row(Self.a, .idle), Self.row(Self.b, .working)]
    let after = [Self.row(Self.a, .idle), Self.row(Self.b, .idle)]
    source.sessions = before
    source.liveThen = [after]
    var result = await wait(["sessions": ["aaaaaaaa"], "until": "change", "timeout_seconds": 1])
    #expect(result.structuredContent?["timedOut"] == true)

    source.sessions = before
    source.liveThen = [after]
    result = await wait(["until": "change", "timeout_seconds": 1])
    #expect(Self.movedIDs(result) == [.string(Self.b)])
  }

  @Test("An unknown session to watch is refused")
  func unknownWatchedSession() async {
    let result = await wait(["sessions": ["cccccccc"]])
    #expect(result.isError)
    #expect(result.text == "No session cccccccc. drakar_list_sessions lists them.")
  }

  // MARK: - Settled

  private static func saying(_ text: String) -> Transcript {
    Transcript.history(
      lines: [
        #"{"type":"user","message":{"role":"user","content":"Check it"}}"#,
        #"{"type":"assistant","message":{"id":"m1","stop_reason":"end_turn","content":[{"type":"text","text":"\#(text)"}]}}"#,
      ].map { Data($0.utf8) })
  }

  @Test(
    "settled needs sessions named: left out, null, empty or blank is refused",
    arguments: [
      ["until": "settled"], ["until": "settled", "sessions": .null],
      ["until": "settled", "sessions": []], ["until": "settled", "sessions": [" "]],
      ["until": "settled", "sessions": ""],
    ] as [MCPKit.JSONValue])
  func settledNeedsSessions(_ arguments: MCPKit.JSONValue) async {
    source.sessions = [Self.row(Self.a, .idle)]
    let result = await wait(arguments)
    #expect(result.isError)
    #expect(result.text == "Give sessions: until settled needs at least one session id.")
  }

  @Test("settled returns an idle session at once with its reply; turn_end waits on it")
  func settledAlreadyIdle() async {
    source.sessions = [Self.row(Self.a, .idle), Self.row(Self.b, .working)]
    source.transcripts = [Self.a: Self.saying("It holds.")]
    let clock = ContinuousClock()
    let started = clock.now
    var result = await wait([
      "sessions": [.string(Self.a), .string(Self.b)], "until": "settled", "timeout_seconds": 20,
    ])
    #expect(clock.now - started < .seconds(5))
    #expect(Self.movedIDs(result) == [.string(Self.a)])
    #expect(result.structuredContent?["moved"]?[0]?["state"] == "idle")
    #expect(result.structuredContent?["moved"]?[0]?["reply"] == "It holds.")
    #expect(result.structuredContent?["timedOut"] == false)
    #expect(result.text == "1 session settled.")

    result = await wait([
      "sessions": [.string(Self.a)], "until": "turn_end", "timeout_seconds": 1,
    ])
    #expect(result.structuredContent?["timedOut"] == true)
  }

  @Test("settled returns ended sessions at once: a tab's, a listed one, one past the list")
  func settledAlreadyEnded() async {
    let old = "dddddddd-4444"
    source.sessions = [Self.row(Self.a, .ended)]
    source.ended = [Self.row(Self.b, .ended)]
    source.details = [old: SessionDetail(row: Self.row(old, .ended))]
    source.transcripts = [Self.b: Self.saying("Done.")]
    let result = await wait([
      "sessions": [.string(Self.a), "bbbbbbbb", .string(old)], "until": "settled",
      "timeout_seconds": 5,
    ])
    #expect(Self.movedIDs(result) == [.string(Self.a), .string(Self.b), .string(old)])
    #expect(result.structuredContent?["moved"]?[0]?["reply"] == .null)
    #expect(result.structuredContent?["moved"]?[1]?["reply"] == "Done.")
    #expect(result.structuredContent?["moved"]?[1]?["state"] == "ended")
  }

  @Test("settled waits out a running turn and a question it knew of, then gives the reply")
  func settledWaitsForTurnEnd() async {
    source.sessions = [Self.row(Self.a, .waiting), Self.row(Self.b, .idle)]
    source.liveThen = [
      [Self.row(Self.a, .waiting), Self.row(Self.b, .idle)],
      [Self.row(Self.a, .working), Self.row(Self.b, .idle)],
      [Self.row(Self.a, .idle), Self.row(Self.b, .idle)],
    ]
    source.transcripts = [Self.a: Self.saying("It holds.")]
    let result = await wait([
      "sessions": [.string(Self.a)], "until": "settled", "timeout_seconds": 5,
    ])
    #expect(Self.movedIDs(result) == [.string(Self.a)])
    #expect(result.structuredContent?["moved"]?[0]?["state"] == "idle")
    #expect(result.structuredContent?["moved"]?[0]?["reply"] == "It holds.")
  }

  @Test(
    "settled times out on a session in its turn or out of reach, whatever others do",
    arguments: [SessionState.working, .reconnecting, .unreachable])
  func settledTimesOut(_ state: SessionState) async {
    source.sessions = [Self.row(Self.a, state), Self.row(Self.b, .idle)]
    let result = await wait([
      "sessions": [.string(Self.a)], "until": "settled", "timeout_seconds": 1,
    ])
    #expect(result.structuredContent == ["moved": [], "timedOut": true])
    #expect(result.text == "Nothing settled in 1 s.")
  }

  @Test("settled says once that a session stopped on the person, then lists it as it waits on")
  func settledNamesStuckSessions() async {
    var stuck = Self.row(Self.a, .waiting)
    stuck.waitingFor = "Bash: make test"
    source.sessions = [Self.row(Self.a, .working), Self.row(Self.b, .working)]
    source.liveThen = [[stuck, Self.row(Self.b, .waiting)]]
    let arguments: MCPKit.JSONValue = [
      "sessions": [.string(Self.a)], "until": "settled", "timeout_seconds": 1,
    ]
    let clock = ContinuousClock()
    let started = clock.now
    var result = await wait(arguments)
    #expect(clock.now - started < .milliseconds(900))
    #expect(Self.movedIDs(result) == [])
    #expect(result.structuredContent?["timedOut"] == false)
    #expect(result.structuredContent?["waiting"]?.arrayValue?.count == 1)
    #expect(result.structuredContent?["waiting"]?[0]?["id"] == .string(Self.a))
    #expect(result.structuredContent?["waiting"]?[0]?["waitingFor"] == "Bash: make test")
    #expect(result.text == "0 sessions settled. 1 session is stopped, waiting on the person.")

    // Known by now: a lead waiting again does not spin.
    source.sessions = [stuck]
    result = await wait(arguments)
    #expect(result.structuredContent?["timedOut"] == true)
    #expect(result.structuredContent?["waiting"]?[0]?["id"] == .string(Self.a))
  }

  @Test("A session stopped on something else is news; one still stopped, or answered, is not")
  func whatIsNewsOfAStuckSession() {
    var first = Self.row(Self.a, .waiting)
    first.waitingFor = "Bash: make"
    var second = first
    second.waitingFor = "Bash: git push"
    #expect(Waiting.isNews([first], since: []))
    #expect(!Waiting.isNews([first], since: [first]))
    #expect(Waiting.isNews([second], since: [first]))
    #expect(!Waiting.isNews([], since: [first]))
    #expect(Waiting.stuck(in: [first], watched: [Self.a], until: .turnEnd).isEmpty)
    #expect(Waiting.stuck(in: [first], watched: [Self.b], until: .settled).isEmpty)
  }

  @Test func inboxAndCompletionTogether() async {
    source.sessions = [Self.row(Self.a, .idle)]
    source.postNote("question")
    let result = await wait([
      "member": .string(UUID().uuidString), "after": 0, "until": "settled",
      "sessions": [.string(Self.a)],
    ])
    #expect(result.structuredContent?["inbox"] == "question")
    #expect(Self.movedIDs(result) == [.string(Self.a)])
    let again = await wait([
      "member": .string(UUID().uuidString), "after": 1, "until": "settled",
      "sessions": [.string(Self.a)],
    ])
    #expect(again.structuredContent?["inbox"] == nil)
  }

  @Test func inboxWakesWithoutSessionChange() async throws {
    let table = Tools.table(source: source, recheckInterval: .seconds(20))
    async let result = table.call(
      name: "drakar_wait", arguments: ["member": .string(UUID().uuidString), "timeout_seconds": 2],
      allowWrites: false)
    try await Task.sleep(for: .milliseconds(80))
    source.postNote("answer")
    let reply = await result
    #expect(reply.structuredContent?["inbox"] == "answer")
    #expect(Self.movedIDs(reply) == [])
    #expect(reply.structuredContent?["timedOut"] == false)
  }

  // MARK: - What moved

  @Test("settled waits through connection loss and accepts an idle tab on return")
  func settledMoves() {
    let c = "cccccccc-3333"
    let moved = Waiting.moved(
      from: [
        Self.row(Self.a, .working), Self.row(Self.b, .reconnecting), Self.row(c, .unreachable),
      ], attention: [],
      to: [Self.row(Self.a, .reconnecting), Self.row(Self.b, .idle)], attention: [],
      until: .settled, watched: [Self.a, Self.b, c])
    #expect(moved.map(\.id) == [Self.b, c])
    #expect(moved.map(\.state) == [.idle, .ended])
    var background = Self.row(Self.a, .idle)
    background.place = .background
    #expect(
      Waiting.moved(
        from: [], attention: [], to: [background], attention: [], until: .settled,
        watched: [Self.a]
      ).isEmpty)
  }

  @Test("change counts a state change, a session appearing and one going")
  func changeSeesAppearingAndGoing() {
    let moved = Waiting.moved(
      from: [Self.row(Self.a, .working), Self.row(Self.b, .idle)], attention: [],
      to: [Self.row(Self.a, .waiting), Self.row("cccccccc-3333", .working)], attention: [],
      until: .change, watched: nil)
    #expect(moved.map(\.id) == [Self.a, "cccccccc-3333", Self.b])
    #expect(moved.map(\.state) == [.waiting, .working, .ended])
  }

  @Test("turn_end: stopping to wait on the person is not an end; leaving that wait idle is")
  func turnEndSkipsWaiting() {
    let paused = Waiting.moved(
      from: [Self.row(Self.a, .working)], attention: [],
      to: [Self.row(Self.a, .waiting)], attention: [Self.a], until: .turnEnd, watched: nil)
    #expect(paused.isEmpty)

    let resumed = Waiting.moved(
      from: [Self.row(Self.a, .waiting)], attention: [Self.a],
      to: [Self.row(Self.a, .working)], attention: [], until: .turnEnd, watched: nil)
    #expect(resumed.isEmpty)

    let ended = Waiting.moved(
      from: [Self.row(Self.a, .waiting), Self.row(Self.b, .working)], attention: [Self.a],
      to: [Self.row(Self.a, .idle), Self.row(Self.b, .reconnecting)], attention: [],
      until: .turnEnd, watched: nil)
    #expect(ended.map(\.id) == [Self.a, Self.b])
    #expect(ended.map(\.state) == [.idle, .reconnecting])
  }

  @Test("turn_end counts a working session that went; attention only a newcomer to the set")
  func turnEndAndAttention() {
    let gone = Waiting.moved(
      from: [Self.row(Self.a, .working)], attention: [], to: [], attention: [],
      until: .turnEnd, watched: nil)
    #expect(gone.map(\.state) == [.ended])

    let still = Waiting.moved(
      from: [Self.row(Self.a, .waiting)], attention: [Self.a],
      to: [Self.row(Self.a, .waiting)], attention: [Self.a], until: .attention, watched: nil)
    #expect(still.isEmpty)
  }

  // MARK: The deadline

  @Test("a wait whose look hangs past cancellation still answers timedOut near its limit")
  func aHungLookIsAnsweredFor() async throws {
    source.sessions = [Self.row(Self.a, .working)]
    source.lookStall = .seconds(30)
    let start = ContinuousClock.now
    let result = await wait(["until": "turn_end", "timeout_seconds": 1])
    let took = start.duration(to: .now)
    #expect(!result.isError)
    #expect(result.structuredContent?["timedOut"] == true)
    #expect(result.structuredContent?["moved"] == [])
    #expect(took >= .seconds(1))
    #expect(took < .seconds(1) + WaitDeadline.grace + .seconds(3))
  }

  @Test("the limit counts naming the sessions too, which once came before it")
  func namingCountsAgainstTheLimit() async throws {
    source.sessions = [Self.row(Self.a, .working)]
    source.lookStall = .seconds(30)
    let start = ContinuousClock.now
    // A prefix is resolved by a look at the sessions, which hangs here.
    let result = await wait(["until": "settled", "sessions": ["aaaaaaaa"], "timeout_seconds": 1])
    #expect(result.structuredContent?["timedOut"] == true)
    #expect(start.duration(to: .now) < .seconds(1) + WaitDeadline.grace + .seconds(3))
  }

  @Test("a body's answer within the limit is the answer, and its error is the error")
  func deadlinePassesThrough() async throws {
    let answer = try await WaitDeadline.answer(
      within: .seconds(5), { 1 }, late: { 2 })
    #expect(answer == 1)
    await #expect(throws: SessionError.self) {
      _ = try await WaitDeadline.answer(
        within: .seconds(5), { () async throws -> Int in throw SessionError("no") },
        late: { 2 })
    }
  }

  @Test("past the limit the late answer is given, and the body's later answer dropped")
  func deadlineAnswersForAStuckBody() async throws {
    let abandoned = AsyncStream.makeStream(of: Void.self)
    let start = ContinuousClock.now
    let answer = try await WaitDeadline.answer(
      within: .milliseconds(200),
      {
        // Ignores cancellation, as a look behind a busy main thread does.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
          DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(800)) {
            done.resume()
          }
        }
        return 1
      },
      late: { 2 },
      abandoned: { abandoned.continuation.yield() })
    #expect(answer == 2)
    #expect(start.duration(to: .now) < .milliseconds(700))
    var finished = false
    for await _ in abandoned.stream {
      finished = true
      break
    }
    #expect(finished)
  }
}

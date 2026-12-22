import DrakarKit
import DrakarMCP
import Foundation
import Testing

@testable import Drakar

/// A session host in this process, on a short directory of its own under `/tmp`
/// (`sun_path` holds 104 bytes): its core holds the stand-ins. `stop()` drops every app's
/// connection, as a host that lost them would, and `start()` takes new ones on the same core.
final class LocalHost {
  let directory: URL
  let core: HostCore
  private var server: HostServer?

  /// `minor`: what its `welcome` says; nil stands in for a host older than minor 3.
  init(minor: Int? = HostWire.minor) throws {
    let name = String(UUID().uuidString.prefix(6))
    directory = URL(fileURLWithPath: "/tmp/dh-\(name)", isDirectory: true)
    core = HostCore(directory: directory, hostVersion: "test", minor: minor)
    try start()
  }

  /// A child another test spawns that moment can hold the lock's descriptor until it execs,
  /// so a server started again waits for it.
  func start() throws {
    for _ in 0..<100 where server == nil {
      server = try HostServer.start(directory: directory, core: core, peerCheck: { _ in true })
      if server == nil { usleep(10_000) }
    }
  }

  func stop() {
    server?.stop()
    server = nil
  }

  /// Ends every stand-in it still holds, and its socket.
  func close() {
    server?.stop()
    let client = core.connected(pid: 0)
    if case .listed(let held) = core.handle(.list, from: client).first {
      for process in held { _ = core.handle(.terminate(id: process.id), from: client) }
    }
    core.disconnected(client)
    try? FileManager.default.removeItem(at: directory)
  }
}

/// A relaunched app picking its sessions back up from the session host (spec §3 Relaunch,
/// §5): the app's side of a session is dropped as a quit drops it, its process carrying on
/// in a host of the test's own, then a new window adopts what the host holds. The stand-in
/// `claude` streams a turn a step at a time, each step waiting for a file the test writes,
/// and logs what it is sent. Serialized: `SessionHost.testDirectory` is one for the app.
@MainActor
@Suite("Coming back after a relaunch", .serialized, .timeLimit(.minutes(2)))
struct ReattachTests {
  private let host: LocalHost
  private let folder: URL
  private let bin: URL
  private let fake: URL
  private var received: URL { fake.appendingPathExtension("stdin") }

  init() throws {
    host = try LocalHost()
    let scratch = FileManager.default.temporaryDirectory.appending(
      path: "drakar-reattach-\(UUID().uuidString)", directoryHint: .isDirectory)
    folder = scratch.appending(path: "project", directoryHint: .isDirectory)
    bin = scratch.appending(path: "bin", directoryHint: .isDirectory)
    for directory in [folder, bin] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    fake = bin.appending(path: "claude")
    try Data(Self.script.utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
  }

  /// What the prompt names it plays, after `system/init`: `go-stream` says one, then two
  /// and three a step apart; `go-ask` asks to run a tool; `go-elicit` says one, then an MCP
  /// server asks a question; `go-exit` says one, then exits 3; `go-idle` ends its turn;
  /// `go-review` says one, then a verdict a step later, and ends its turn; `go-lead` says one,
  /// then calls `drakar_team` as the member the file `.member` names, a step later.
  private static let script = """
    #!/bin/sh
    sid="s-$$"
    log() { printf '%s\\n' "$1" >> "$0.stdin"; }
    step() { while [ ! -f "$0.$1" ]; do sleep 0.02; done; }
    say() { printf '%s\\n' '{"type":"assistant","message":{"id":"m-'"$1"'","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"'"$1"'"}],"stop_reason":null},"parent_tool_use_id":null,"session_id":"'"$sid"'"}'; }
    while read -r line; do
      log "$line"
      case "$line" in *'"type":"user"'*) break;; esac
    done
    printf '%s\\n' '{"type":"system","subtype":"init","cwd":"/tmp","session_id":"'"$sid"'","model":"m","permissionMode":"default"}'
    case "$line" in
      *go-stream*) say one; step a; say two; step b; say three;;
      *go-ask*)
        printf '%s\\n' '{"type":"assistant","message":{"id":"m-ls","type":"message","role":"assistant","model":"m","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"ls"}}],"stop_reason":null},"parent_tool_use_id":null,"session_id":"'"$sid"'"}'
        printf '%s\\n' '{"type":"control_request","request_id":"req-1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"ls"},"tool_use_id":"toolu_1"}}';;
      *go-elicit*)
        say one; step a
        printf '%s\\n' '{"type":"control_request","request_id":"el-1","request":{"subtype":"elicitation","mcp_server_name":"srv","message":"Pick one"}}';;
      *go-exit*) say one; step a; exit 3;;
      *go-review*)
        say one; step a; say 'Verdict: sound.'
        printf '%s\\n' '{"type":"result","subtype":"success","is_error":false,"result":"Verdict: sound.","stop_reason":"end_turn","session_id":"'"$sid"'"}';;
      *go-lead*)
        say one; step a
        printf '%s\\n' '{"type":"assistant","message":{"id":"m-team","type":"message","role":"assistant","model":"m","content":[{"type":"tool_use","id":"toolu_team","name":"mcp__drakar__drakar_team","input":{"member":"'"$(cat "$0.member")"'"}}],"stop_reason":null},"parent_tool_use_id":null,"session_id":"'"$sid"'"}'
        step b
        printf '%s\\n' '{"type":"result","subtype":"success","is_error":false,"result":"Done.","stop_reason":"end_turn","session_id":"'"$sid"'"}';;
      *go-idle*)
        printf '%s\\n' '{"type":"result","subtype":"success","is_error":false,"result":"Done.","stop_reason":"end_turn","session_id":"'"$sid"'"}';;
    esac
    while read -r line; do log "$line"; done

    """

  private func cleanUp() {
    host.close()
    SessionHost.testDirectory = nil
    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  /// An app's way to the test's host. Its helper starts nothing: a reconnect waits for the
  /// host to take connections again.
  private func app() -> SessionHost {
    SessionHost.testDirectory = host.directory
    return SessionHost(cooldown: .milliseconds(100), helper: URL(filePath: "/usr/bin/true"))
  }

  private func window(on app: SessionHost) -> Project {
    let project = Project(folder: folder)
    project.executableOverride = fake
    project.sessionHost = app
    return project
  }

  /// The first start of the run waits on the login shell's environment, which takes a
  /// while when the whole suite starts at once: waited for here, not in the test's limits.
  private func start(_ prompt: String, in project: Project) async -> AgentSession {
    _ = await AgentSession.environment.value
    let session = project.newSession(agent: .claude).session
    session.accounts = { [] }
    session.send(prompt)
    return session
  }

  /// The app's side let go, as a quit lets a session at work go: its process carries on.
  private func drop(_ session: AgentSession) {
    (session.process as? HostedProcess)?.detach()
  }

  /// A Claude Code session the window kept, with an empty transcript: one it can resume.
  private func target(_ id: String) -> ResumeTarget {
    let file = bin.appending(path: "\(id).jsonl")
    FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: Data())
    return ResumeTarget(
      sessionID: id, cwd: folder.path(percentEncoded: false),
      file: file.path(percentEncoded: false), accountDirectory: bin.path(percentEncoded: false),
      accountIsDefault: true)
  }

  /// The stand-in's next step.
  private func step(_ name: String) throws {
    try Data().write(to: fake.appendingPathExtension(name))
  }

  private func eventually(
    within limit: Duration = .seconds(60), _ condition: () async -> Bool
  ) async -> Bool {
    let deadline = ContinuousClock.now + limit
    while ContinuousClock.now < deadline {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
  }

  /// The host logged more of the process than `length`: what it wrote while away.
  private func grew(past length: UInt64, on app: SessionHost) async -> Bool {
    await eventually { (await app.held().first?.logLength ?? 0) > length }
  }

  private func says(_ session: AgentSession, _ text: String) -> Bool {
    session.transcript.entries.contains { $0.kind == .text(text) }
  }

  /// The lines the stand-ins were sent that hold `text`.
  private func sent(_ text: String) -> Int {
    let log = (try? String(contentsOf: received, encoding: .utf8)) ?? ""
    // A title request repeats the prompt's text: only the prompt counts.
    return log.split(separator: "\n").count {
      $0.contains(text) && !$0.contains("generate_session_title")
    }
  }

  /// Mid-turn when dropped: back with what it said before, what it said while away, each
  /// once, and the turn still streaming to it.
  @Test func aSessionAtWorkComesBackLive() async throws {
    defer { cleanUp() }
    let app = app()
    let live = await start("go-stream", in: window(on: app))
    #expect(await eventually { says(live, "one") })
    let before = live.transcript.entries
    let length = try #require(await app.held().first?.logLength)
    drop(live)
    try step("a")
    #expect(await grew(past: length, on: app))

    let back = window(on: app)
    defer { back.stopAll() }
    await back.adoptHeld(await app.held())
    let row = try #require(back.sessions.first)
    let session = row.session
    #expect(back.sessions.count == 1)
    #expect(session.isHosted)
    #expect(Array(session.transcript.entries.prefix(before.count)).undated == before.undated)
    #expect(session.transcript.entries.map(\.kind) == before.map(\.kind) + [.text("two")])
    #expect(session.transcript.isRunning)
    #expect(session.phase == .ready)

    try step("b")
    #expect(await eventually { says(session, "three") })
    #expect(session.transcript.entries.count { $0.kind == .text("three") } == 1)
    #expect(session.transcript.entries.count { $0.kind == .text("two") } == 1)
  }

  /// A window closed mid-turn while the app runs hands its session to the host, and the
  /// project's next window takes it back live, with what it said meanwhile.
  @Test func aWindowClosedMidTurnComesBackWhenTheProjectReopens() async throws {
    defer { cleanUp() }
    let app = app()
    let closed = window(on: app)
    let live = await start("go-stream", in: closed)
    #expect(await eventually { says(live, "one") })
    #expect(closed.stoppedByClosing == 0)
    closed.stopAll(handingOver: true)
    #expect(await eventually { await app.held().first?.attachedApp == nil })
    try step("a")

    let back = window(on: app)
    defer { back.stopAll() }
    await back.adoptHeld(await app.held())
    let session = try #require(back.sessions.first?.session)
    #expect(session.isHosted)
    #expect(session.transcript.isRunning)
    #expect(await eventually { says(session, "two") })
    try step("b")
    #expect(await eventually { says(session, "three") })
  }

  /// The row the window kept for the session, from its stored project, is the one that
  /// comes back live, not a second row beside it; so is the blank row a window opens with.
  @Test func theRowsTheWindowOpenedWithGiveWay() async throws {
    defer { cleanUp() }
    let app = app()
    let live = await start("go-stream", in: window(on: app))
    #expect(await eventually { says(live, "one") })
    let id = try #require(live.sessionID)
    drop(live)

    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let teams = TeamStore(defaults: UserDefaults(suiteName: suite)!)
    let team = AgentTeam()
    teams.teams = [team]
    var stored = StoredProject(sessions: [target(id)], selected: id)
    stored.teamSelections = [id: StoredTeamSelection(teamID: team.id)]
    let kept = Project(folder: folder, restoring: stored, teamStore: teams)
    kept.executableOverride = fake
    kept.sessionHost = app
    defer { kept.stopAll() }
    try #require(kept.sessions.count == 1)
    kept.sessions[0].draft = "half typed"
    await kept.adoptHeld(await app.held())
    #expect(kept.sessions.count == 1)
    let row = try #require(kept.sessions.first)
    #expect(row.session.isHosted)
    #expect(says(row.session, "one"))
    #expect(row.draft == "half typed")
    #expect(row.teamID == team.id)
    #expect(kept.selectedID == row.id)

    drop(row.session)
    let blank = window(on: app)
    defer { blank.stopAll() }
    blank.newSession()
    await blank.adoptHeld(await app.held())
    #expect(blank.sessions.count == 1)
    #expect(blank.sessions.first?.session.isHosted == true)
    #expect(blank.selectedID == blank.sessions.first?.id)
  }

  /// A window quit while `live`, in its first turn, reviews a session done with its own, and
  /// one reviewer, when `settled`, is done already: what the next launch restores it from.
  private func quitMidReview(on app: SessionHost, settled: Bool) async throws -> StoredProject {
    let quit = window(on: app)
    let origin = await start("go-idle", in: quit)
    #expect(await eventually { origin.transcript.turnEnd != nil })
    let live = await start("go-review", in: quit)
    live.readsOnly = true
    #expect(await eventually { says(live, "one") })
    var reviewers = [live]
    if settled {
      let done = target("done")
      try Data(Self.review.utf8).write(to: URL(filePath: done.file))
      let session = quit.attach(done, showing: false).session
      session.readsOnly = true
      reviewers.insert(session, at: 0)
    }
    let item = try #require(quit.sessions.first { $0.session === origin })
    for reviewer in reviewers {
      let tab = try #require(quit.sessions.first { $0.session === reviewer })
      tab.reviewOf = item.id
      item.reviews.append(ReviewLink(reviewerID: tab.id, agent: .claude, subject: .work))
    }
    let stored = quit.stored
    #expect(stored.reviews?.map(\.origin) == reviewers.map { _ in origin.sessionID })
    for session in [origin, live] { drop(session) }
    return stored
  }

  private static let review = """
    {"type":"user","uuid":"u1","parentUuid":null,"sessionId":"done","message":{"role":"user","content":"Review it"}}
    {"type":"assistant","uuid":"a1","parentUuid":"u1","sessionId":"done","message":{"id":"m1","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"Verdict: needs rework."}],"stop_reason":"end_turn"}}

    """

  /// A reviewer still in its first turn at the quit has no saved target, and no row until the
  /// host gives it back: it is linked again then, and its review goes back once it is done.
  @Test func aReviewerAtWorkAtTheQuitStillSendsItsReviewBack() async throws {
    defer { cleanUp() }
    let app = app()
    let stored = try await quitMidReview(on: app, settled: false)

    let back = Project(folder: folder, restoring: stored)
    back.executableOverride = fake
    back.sessionHost = app
    defer { back.stopAll() }
    // Written meanwhile, the window keeps the link it has no row for yet.
    #expect(back.stored.reviews == stored.reviews)
    await back.takeBackHeld().value
    let origin = try #require(
      back.sessions.first { $0.sessionID == stored.reviews?.first?.origin })
    #expect(back.reviewers(of: origin).map(\.session.isHosted) == [true])
    #expect(back.stored.reviews == stored.reviews)
    #expect(sent("reviewed the work") == 0)

    try step("a")
    #expect(await eventually { sent("reviewed the work") == 1 })
    #expect(origin.reviews.isEmpty)
    #expect(!back.sessions.contains { $0.session.readsOnly })
  }

  /// The last reviewer of a round done while no app ran: no turn end is told of a replay, so
  /// the round goes back once the window has its sessions again, the other's review with it.
  @Test func aRoundThatSettledWhileAwayGoesBack() async throws {
    defer { cleanUp() }
    let app = app()
    let stored = try await quitMidReview(on: app, settled: true)
    let length = await app.held().map(\.logLength).max() ?? 0
    try step("a")
    #expect(await eventually { (await app.held().map(\.logLength).max() ?? 0) > length })
    // The turn's end is the last of what it writes.
    try await Task.sleep(for: .milliseconds(200))

    let back = Project(folder: folder, restoring: stored)
    back.executableOverride = fake
    back.sessionHost = app
    defer { back.stopAll() }
    await back.takeBackHeld().value
    #expect(await eventually { sent("reviewed the work") == 1 })
    #expect(sent("needs rework") == 1)
    #expect(sent("Verdict: sound.") == 1)
  }

  /// A lead and its worker, both in their first turn, as a window quit with them kept them.
  private struct TeamAtWork {
    var stored: StoredProject
    var teams: TeamStore
    var lead: UUID
    var worker: UUID
    var note: UUID
  }

  /// `worker` runs `prompt` as a reviewer in a panel, having asked its lead something.
  private func quitWithTeam(
    on app: SessionHost, worker prompt: String, in suite: String,
    lead leadPrompt: String = "go-lead"
  ) async throws -> TeamAtWork {
    let teams = TeamStore(defaults: UserDefaults(suiteName: suite)!)
    let team = AgentTeam()
    teams.teams = [team]
    let quit = window(on: app)
    let lead = try #require(
      await {
        let session = await start(leadPrompt, in: quit)
        return quit.sessions.first { $0.session === session }
      }())
    #expect(await eventually { says(lead.session, "one") })
    let worker = try #require(
      await {
        let session = await start(prompt, in: quit)
        return quit.sessions.first { $0.session === session }
      }())
    #expect(await eventually { says(worker.session, "one") })
    lead.teamID = team.id
    worker.workerRole = "review"
    worker.workerCleanup = .afterReview
    worker.teamLeadTab = lead.memberID
    worker.delegatedTeam = team.id
    worker.cleanupLeadID = lead.memberID
    worker.closeWithLeadID = lead.memberID
    worker.startedBy = StartedBy(sessionID: try #require(lead.sessionID))
    let panel = ReviewPanel(
      lead: "lead", prompt: "Review", choices: ["claude/opus"],
      directory: bin.appending(path: "panels", directoryHint: .isDirectory))
    try panel.save()
    worker.panelSeat = (panel, 0)
    lead.pendingPanels = [panel]
    let note = try lead.teamActivity.post(
      sender: worker, targets: [lead], kind: "question", text: "Which API?", replyTo: nil)
    try Data(lead.memberID.uuidString.utf8).write(to: fake.appendingPathExtension("member"))
    // As it is written and read back. Neither has a row of its own there.
    let stored = try JSONDecoder().decode(
      StoredProject.self, from: JSONEncoder().encode(quit.stored))
    #expect(stored.sessions.isEmpty)
    #expect(stored.teamSeats?.count == 2)
    for session in [lead.session, worker.session] { drop(session) }
    return TeamAtWork(
      stored: stored, teams: teams, lead: lead.memberID, worker: worker.memberID, note: note)
  }

  private func reopened(_ quit: TeamAtWork, on app: SessionHost) -> Project {
    let back = Project(folder: folder, restoring: quit.stored, teamStore: quit.teams)
    back.executableOverride = fake
    back.sessionHost = app
    return back
  }

  /// Agents at work across a relaunch go on calling with the IDs they were given: the tabs
  /// that come back answer to them, as the team they were, with what was asked and unanswered.
  @Test func aTeamAtWorkComesBackAsItWas() async throws {
    defer { cleanUp() }
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let app = app()
    let quit = try await quitWithTeam(on: app, worker: "go-stream", in: suite)

    let back = reopened(quit, on: app)
    defer { back.stopAll() }
    // A window opens with a blank row, which leads the default team and must not hand it over.
    back.newSession()
    // Written before the host gave anything back, the window keeps the seats.
    #expect(back.stored.teamSeats == quit.stored.teamSeats)
    let taking = back.takeBackHeld()
    // Asked meanwhile, neither lead nor worker is told that its ID is no longer good.
    #expect(back.isAwaitingTeam(of: quit.lead) && back.isAwaitingTeam(of: quit.worker))
    #expect(!back.isAwaitingTeam(of: UUID()))
    await taking.value
    #expect(!back.isAwaitingTeam(of: quit.lead))
    let lead = try #require(back.sessions.first { $0.memberID == quit.lead })
    let worker = try #require(back.sessions.first { $0.memberID == quit.worker })
    #expect(lead.session.isHosted && worker.session.isHosted)
    #expect(back.teamMembers(for: lead).count == 2)
    #expect(worker.workerCleanup == .afterReview)
    #expect(worker.cleanupLeadID == quit.lead)
    #expect(worker.closeWithLeadID == quit.lead)
    #expect(worker.panelSeat?.0 === lead.pendingPanels.first)
    #expect(lead.teamActivity.pending.map(\.id) == [quit.note])
    #expect(lead.teamInbox.read(after: 1).hasPrefix("Cursor 1 of 1."))

    let open = OpenSessions()
    let window = UUID()
    open.register(back, window: window)
    defer { open.unregister(window: window) }
    let source = SessionMCPSource(
      defaults: UserDefaults(suiteName: suite)!, openSessions: open, monitor: SessionMonitor(),
      accountStore: AccountStore(), teamStore: quit.teams)
    try step("a")
    let answer = try await source.team(TeamRequest(["member": .string(quit.lead.uuidString)]))
    #expect(answer.contains("review \(quit.worker.uuidString)"))
    #expect(answer.contains("question \(quit.note.uuidString)"))
    // Its answer reaches the worker that asked before the relaunch.
    try back.postTeamNote(from: lead, to: quit.worker, text: "v2", replyingTo: quit.note)
    #expect(worker.teamInbox.read(after: 0).contains("v2"))
    #expect(lead.teamActivity.pending.isEmpty)
  }

  /// The turns that ended while no app ran settle what waited on them.
  @Test func aTeamThatFinishedWhileAwayIsSettled() async throws {
    defer { cleanUp() }
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let app = app()
    let quit = try await quitWithTeam(on: app, worker: "go-review", in: suite)
    let length = await app.held().map(\.logLength).reduce(0, +)
    try step("a")
    try step("b")
    #expect(await eventually { (await app.held().map(\.logLength).reduce(0, +)) > length })
    // The turns' ends are the last of what they write.
    try await Task.sleep(for: .milliseconds(300))

    let back = reopened(quit, on: app)
    defer { back.stopAll() }
    await back.takeBackHeld().value
    let lead = try #require(back.sessions.first { $0.memberID == quit.lead })
    #expect(await eventually { lead.pendingPanels.isEmpty })
    let folder = bin.appending(path: "panels", directoryHint: .isDirectory)
    let file = try #require(
      try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first
    )
    let record = try JSONDecoder().decode(ReviewPanel.Record.self, from: Data(contentsOf: file))
    #expect(record.workers.first?.reply == "Verdict: sound.")
    // Its question has no answer, so it stays open, the person's now as after any turn.
    let worker = try #require(back.sessions.first { $0.memberID == quit.worker })
    #expect(worker.cleanupLeadID == nil)
    #expect(worker.panelSeat == nil)
  }

  /// A host that does not answer the listing is not one that holds nothing.
  @Test func aHostThatDoesNotAnswerKeepsTheSeats() async throws {
    defer { cleanUp() }
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let app = app()
    let quit = try await quitWithTeam(on: app, worker: "go-stream", in: suite)
    app.unansweredListings = 1
    let back = reopened(quit, on: app)
    defer { back.stopAll() }
    await back.takeBackHeld().value
    #expect(back.sessions.isEmpty)
    #expect(back.stored.teamSeats == quit.stored.teamSeats)
  }

  /// A worker done before the quit is closed by the end of its lead's turn after it.
  @Test func aDoneWorkerClosesWithItsLeadsTurnAfterARelaunch() async throws {
    defer { cleanUp() }
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let app = app()
    var quit = try await quitWithTeam(on: app, worker: "go-stream", in: suite)
    let done = target("done")
    try Data(Self.review.utf8).write(to: URL(filePath: done.file))
    var seat = try #require(quit.stored.teamSeats?.first { $0.member == quit.worker })
    seat.member = UUID()
    seat.session = "done"
    seat.process = nil
    seat.panel = nil
    seat.cleanup = WorkerCleanup.afterLead.rawValue
    quit.stored.sessions = [done]
    quit.stored.teamSeats?.append(seat)

    let back = reopened(quit, on: app)
    defer { back.stopAll() }
    await back.takeBackHeld().value
    let lead = try #require(back.sessions.first { $0.memberID == quit.lead })
    back.select(lead)
    #expect(await eventually { !back.isTakingTeamsBack })
    #expect(back.sessions.contains { $0.memberID == seat.member })
    try step("a")
    try step("b")
    #expect(await eventually { lead.session.transcript.turnEnd == .completed })
    #expect(await eventually { !back.sessions.contains { $0.memberID == seat.member } })
  }

  /// An idle read-only worker ends with the app and comes back as a row with no process: as
  /// read-only as it was, and its lead, at work still, can end it once reviewed.
  @Test func aDoneWorkerComesBackReadOnlyAndCanBeEnded() async throws {
    defer { cleanUp() }
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let app = app()
    var quit = try await quitWithTeam(on: app, worker: "go-stream", in: suite)
    let done = target("done")
    try Data(Self.review.utf8).write(to: URL(filePath: done.file))
    var seat = try #require(quit.stored.teamSeats?.first { $0.member == quit.worker })
    seat.member = UUID()
    seat.session = "done"
    seat.process = nil
    seat.readsOnly = true
    seat.panel = nil
    quit.stored.sessions = [done]
    quit.stored.teamSeats?.append(seat)

    let back = reopened(quit, on: app)
    defer { back.stopAll() }
    let row = try #require(back.sessions.first { $0.memberID == seat.member })
    #expect(row.session.readsOnly)
    await back.takeBackHeld().value
    #expect(row.cleanupLeadID == quit.lead)
    let lead = try #require(back.sessions.first { $0.memberID == quit.lead })
    back.select(lead)
    let open = OpenSessions()
    let window = UUID()
    open.register(back, window: window)
    defer { open.unregister(window: window) }
    let source = SessionMCPSource(
      defaults: UserDefaults(suiteName: suite)!, openSessions: open, monitor: SessionMonitor(),
      accountStore: AccountStore(), teamStore: quit.teams)
    try await source.endReviewedWorker("done")
    #expect(!back.sessions.contains { $0 === row })
  }

  /// A prompt to the row the window kept, sent while the window is still taking the session
  /// back, starts no second process beside the host's: it waits in the composer, which the
  /// row taking its place keeps, and the hosted row is the one that sends.
  @Test func aRowSentToWhileItIsTakenBackStartsNoOtherProcess() async throws {
    defer { cleanUp() }
    let app = app()
    let live = await start("go-idle", in: window(on: app))
    #expect(await eventually { live.transcript.turnEnd != nil })
    let id = try #require(live.sessionID)
    drop(live)

    let kept = Project(
      folder: folder, restoring: StoredProject(sessions: [target(id)], selected: id))
    kept.executableOverride = fake
    kept.sessionHost = app
    defer { kept.stopAll() }
    let adoption = kept.takeBackHeld()
    let row = try #require(kept.sessions.first)
    #expect(!row.session.canSend && !row.session.canQueue)
    row.draft = "typed meanwhile"
    row.session.send("typed meanwhile")
    await adoption.value
    #expect(await app.held().count == 1)
    #expect(sent("typed meanwhile") == 0)

    #expect(kept.sessions.count == 1)
    let back = try #require(kept.sessions.first)
    #expect(back.session.isHosted)
    #expect(back.draft == "typed meanwhile")
    #expect(back.session.canSend)
    back.session.send("typed meanwhile")
    #expect(await eventually { sent("typed meanwhile") == 1 })
    #expect(await app.held().count == 1)
  }

  /// A Codex row waits the same way, though nothing tells Codex's sessions live elsewhere
  /// apart; with nothing held for it, it can send once the window has asked.
  @Test func aCodexRowWaitsWhileTheWindowTakesBackItsSessions() async throws {
    defer { cleanUp() }
    let app = app()
    let thread = ResumeTarget(
      sessionID: "thr-1", cwd: folder.path(percentEncoded: false), file: "",
      accountDirectory: bin.path(percentEncoded: false), accountIsDefault: true, agent: .codex)
    let kept = Project(
      folder: folder, restoring: StoredProject(sessions: [thread], selected: "thr-1"))
    // Its history is read from a CLI that fails at once.
    kept.executableOverride = URL(filePath: "/usr/bin/false")
    kept.sessionHost = app
    defer { kept.stopAll() }
    let adoption = kept.takeBackHeld()
    let row = try #require(kept.sessions.first)
    #expect(!row.session.canSend)
    await adoption.value
    await row.session.loadHistory()
    #expect(row.session.canSend)
  }

  /// A held process that could not be taken back runs on in the host: its row says so, and
  /// can neither send nor start another process for the session.
  @Test func aProcessNotTakenBackLeavesARowThatCannotSend() async throws {
    defer { cleanUp() }
    let app = app()
    let client = try #require(await app.client())
    let meta = SessionMeta(
      start: AgentStart(
        folder: folder, environment: [:], executableOverride: fake, allowsBypass: false),
      windowFolder: folder.path(percentEncoded: false), history: .none)
    let held = HeldProcess(
      id: "nope", meta: try JSONEncoder().encode(meta), running: true, logLength: 0)
    let session = try #require(await AgentSession(reattaching: held, client: client))
    #expect(session.isOutOfReach)
    guard case .failed = session.phase else {
      Issue.record("phase is \(session.phase)")
      return
    }
    #expect(!session.canSend && !session.canQueue)
    session.send("again")
    await session.spawn()
    #expect(!session.isProcessRunning)
    #expect(await app.held().isEmpty)
  }

  /// Spawned, but the quit came before the host answered: the start, `initialize` with it,
  /// never reached the log. Taken back, the process is started before its first prompt,
  /// and once: a later replay reads the start in the log.
  @Test func aProcessWhoseStartWasLostIsStartedOnce() async throws {
    defer { cleanUp() }
    let app = app()
    let client = try #require(await app.client())
    let meta = SessionMeta(
      start: AgentStart(
        folder: folder, environment: [:], executableOverride: fake, allowsBypass: false),
      windowFolder: folder.path(percentEncoded: false), history: .none)
    _ = try await client.spawn(
      AgentProcess.Configuration(
        executable: fake, arguments: [], environment: [:], currentDirectory: folder),
      meta: try JSONEncoder().encode(meta))
    let held = try #require(await app.held().first)
    let session = try #require(await AgentSession(reattaching: held, client: client))
    session.accounts = { [] }
    session.send("go-idle")
    #expect(await eventually { sent("go-idle") == 1 })
    let log = try String(contentsOf: received, encoding: .utf8).split(separator: "\n")
    let initialize = log.firstIndex { $0.contains(#""subtype":"initialize""#) }
    let prompt = log.firstIndex { $0.contains("go-idle") }
    #expect(initialize != nil && initialize! < prompt!, "sent \(log)")
    #expect(await eventually { !session.transcript.isRunning })
    drop(session)

    let again = try #require(await app.held().first)
    let back = try #require(await AgentSession(reattaching: again, client: client))
    defer { back.stop() }
    try await Task.sleep(for: .milliseconds(300))
    #expect(sent(#""subtype":"initialize""#) == 1)
  }

  /// A closed window ends its sessions' processes, which the host lists until they have
  /// exited, attached to this app still. A window opened on the folder meanwhile shows none
  /// of them as another app's: no `released` would ever come to free the row.
  @Test func aProcessThisAppEndedIsNotAnotherAppsSession() async throws {
    defer { cleanUp() }
    let app = app()
    let closed = window(on: app)
    let live = await start("go-idle", in: closed)
    #expect(await eventually { live.transcript.turnEnd != nil })
    let held = await app.held()
    #expect(held.count == 1 && held.first?.attachedApp != nil)
    closed.stopAll()

    let reopened = window(on: app)
    defer { reopened.stopAll() }
    await reopened.adoptHeld(held)
    #expect(reopened.sessions.isEmpty)
  }

  /// Waiting on the person when dropped: still waiting, and answered once.
  @Test func aPermissionWaitingIsAnsweredOnce() async throws {
    defer { cleanUp() }
    let app = app()
    let live = await start("go-ask", in: window(on: app))
    #expect(await eventually { !live.transcript.pendingPermissions.isEmpty })
    drop(live)

    let back = window(on: app)
    defer { back.stopAll() }
    await back.adoptHeld(await app.held())
    let session = try #require(back.sessions.first?.session)
    #expect(session.transcript.pendingPermissions.map(\.requestID) == ["req-1"])
    let pending = try #require(session.transcript.pendingPermissions.first)
    session.answer(pending, .allow(updatedInput: pending.request.input))
    #expect(session.transcript.pendingPermissions.isEmpty)
    #expect(await eventually { sent("req-1") == 1 })
    try await Task.sleep(for: .milliseconds(300))
    #expect(sent("req-1") == 1)
  }

  /// Asked while nobody was attached: it waits for the person when an app comes back, with
  /// nothing sent for it on its own; answered once, and neither asked nor answered again by
  /// the next app to come back to it.
  @Test func anElicitationThatArrivedWhileAwayWaitsAndIsAnsweredOnce() async throws {
    defer { cleanUp() }
    let app = app()
    let live = await start("go-elicit", in: window(on: app))
    #expect(await eventually { says(live, "one") })
    let length = try #require(await app.held().first?.logLength)
    drop(live)
    try step("a")
    #expect(await grew(past: length, on: app))

    let back = window(on: app)
    await back.adoptHeld(await app.held())
    let session = try #require(back.sessions.first?.session)
    #expect(session.transcript.pendingElicitations.map(\.requestID) == ["el-1"])
    try await Task.sleep(for: .milliseconds(300))
    #expect(sent("el-1") == 0)

    let pending = try #require(session.transcript.pendingElicitations.first)
    session.answer(pending, .decline)
    #expect(session.transcript.pendingElicitations.isEmpty)
    #expect(await eventually { sent("el-1") == 1 })
    try await Task.sleep(for: .milliseconds(300))
    #expect(sent("el-1") == 1)

    drop(session)
    let again = window(on: app)
    defer { again.stopAll() }
    await again.adoptHeld(await app.held())
    let adopted = try #require(again.sessions.first?.session)
    #expect(adopted.isHosted)
    #expect(adopted.transcript.pendingElicitations.isEmpty)
    try await Task.sleep(for: .milliseconds(300))
    #expect(sent("el-1") == 1)
  }

  /// An accepted form's values reach the CLI, and the host's log keeps its keys alone; the
  /// next app to come back to it has the question answered, and answers it no more.
  @Test func anAnsweredFormReachesTheCLIButNotTheLog() async throws {
    defer { cleanUp() }
    let app = app()
    let live = await start("go-elicit", in: window(on: app))
    #expect(await eventually { says(live, "one") })
    try step("a")
    #expect(await eventually { !live.transcript.pendingElicitations.isEmpty })
    let pending = try #require(live.transcript.pendingElicitations.first)
    live.answer(pending, .accept(["team": .string("SECRET-XYZ")]))
    #expect(await eventually { sent("SECRET-XYZ") == 1 })

    let id = try #require(await app.held().first?.id)
    let log = host.directory.appending(path: "\(id).log")
    let records = { () -> [HostRecord] in
      let data = (try? Data(contentsOf: log)) ?? Data()
      return data.split(separator: 0x0A).compactMap {
        try? JSONDecoder().decode(HostRecord.self, from: Data($0))
      }
    }
    let redacted = #"{"action":"accept","content":{"team":"<redacted>"}}"#
    #expect(
      await eventually {
        records().contains {
          $0.kind == .in && String(decoding: $0.bytes, as: UTF8.self).contains(redacted)
        }
      })
    // A record's bytes are base64 in the file, so each is read back too. Booleans, so that a
    // failure does not print what it found.
    let fileLeaks =
      ((try? Data(contentsOf: log)) ?? Data()).range(of: Data("SECRET-XYZ".utf8)) != nil
    let recordLeaks = records().contains { $0.bytes.range(of: Data("SECRET-XYZ".utf8)) != nil }
    #expect(!fileLeaks)
    #expect(!recordLeaks)

    drop(live)
    let back = window(on: app)
    defer { back.stopAll() }
    await back.adoptHeld(await app.held())
    let session = try #require(back.sessions.first?.session)
    #expect(session.isHosted)
    #expect(session.transcript.pendingElicitations.isEmpty)
    #expect(says(session, "one"))
    #expect(
      session.transcript.entries.contains {
        $0.kind == .notice("Answered srv's question: Pick one")
      })
    try await Task.sleep(for: .milliseconds(300))
    #expect(sent("el-1") == 1)
  }

  /// A host older than minor 3 names no minor in its `welcome`, and logs an answer whole,
  /// what was typed among it: a session it holds says so, for its card to. One on ours does
  /// not.
  @Test func aSessionKnowsAnOlderHostLogsAnswersInFull() async throws {
    defer { cleanUp() }
    let current = await start("go-idle", in: window(on: app()))
    #expect(await eventually { current.transcript.turnEnd != nil })
    #expect(current.isHosted)
    #expect(!current.hostLogsAnswersInFull)

    let older = try LocalHost(minor: nil)
    defer { older.close() }
    SessionHost.testDirectory = older.directory
    let app = SessionHost(cooldown: .milliseconds(100), helper: URL(filePath: "/usr/bin/true"))
    let session = await start("go-idle", in: window(on: app))
    #expect(await eventually { session.transcript.turnEnd != nil })
    #expect(session.isHosted)
    #expect(session.hostLogsAnswersInFull)
  }

  /// Exited while nobody was attached: shown ended, as an exit seen live is, and then the
  /// host forgets it.
  @Test func anEndedSessionIsShownAndForgotten() async throws {
    defer { cleanUp() }
    let app = app()
    let live = await start("go-exit", in: window(on: app))
    #expect(await eventually { says(live, "one") })
    drop(live)
    try step("a")
    #expect(await eventually { await app.held().first?.running == false })

    let back = window(on: app)
    await back.adoptHeld(await app.held())
    let row = try #require(back.sessions.first)
    #expect(await eventually { row.session.phase == .exited(status: 3) })
    #expect(says(row.session, "one"))
    #expect(row.stopReason != nil)
    #expect(await eventually { await app.held().isEmpty })
  }

  /// The same, its folder gone meanwhile: it comes back ended all the same, and nothing is
  /// started there.
  @Test func anEndedSessionWhoseFolderIsGoneComesBackEnded() async throws {
    defer { cleanUp() }
    let app = app()
    let live = await start("go-exit", in: window(on: app))
    #expect(await eventually { says(live, "one") })
    drop(live)
    try step("a")
    #expect(await eventually { await app.held().first?.running == false })
    try FileManager.default.removeItem(at: folder)

    let back = window(on: app)
    await back.adoptHeld(await app.held())
    let row = try #require(back.sessions.first)
    #expect(await eventually { row.session.phase == .exited(status: 3) })
    #expect(await eventually { await app.held().isEmpty })
    try await Task.sleep(for: .milliseconds(300))
    #expect(await app.held().isEmpty)
    #expect(!row.session.isProcessRunning)
  }

  /// An app that dies hands nothing over: every session it had is left to the next, the
  /// idle one idle and the one at work still at work.
  @Test func aKilledAppLeavesEverySessionToReattach() async throws {
    defer { cleanUp() }
    let killed = app()
    weak var idle: AgentSession?
    weak var busy: AgentSession?
    do {
      let first = window(on: killed)
      let quiet = await start("go-idle", in: first)
      #expect(await eventually { quiet.transcript.turnEnd != nil })
      let working = await start("go-stream", in: first)
      #expect(await eventually { says(working, "one") })
      #expect(quiet.isHosted && working.isHosted)
      (idle, busy) = (quiet, working)
    }
    // Nothing of the dead app's is left to reconnect.
    #expect(await eventually { idle == nil && busy == nil })
    await killed.client()?.close()

    let relaunched = app()
    #expect(
      await eventually {
        let held = await relaunched.held()
        return held.count == 2 && held.allSatisfy { $0.attachedApp == nil }
      })
    let back = window(on: relaunched)
    defer { back.stopAll() }
    await back.adoptHeld(await relaunched.held())
    #expect(back.sessions.count == 2)
    let sessions = back.sessions.map(\.session)
    #expect(sessions.allSatisfy { $0.isHosted })
    let working = try #require(sessions.first { says($0, "one") })
    let quiet = try #require(sessions.first { !says($0, "one") })
    #expect(working.transcript.isRunning)
    #expect(!quiet.transcript.isRunning)
    #expect(quiet.transcript.turnEnd == .completed)
    #expect(quiet.phase == .ready)
  }

  /// 50,000 lines the CLI wrote, ≈30 MB, come back in seconds, and the main actor is never
  /// held long enough to show: parsing them is done off it, and taking them is sliced.
  @Test func aLongLogReplaysQuickly() async throws {
    defer { cleanUp() }
    let app = app()
    let text = String(repeating: "All work and no play makes Jack a dull boy. ", count: 12)
    var fixture = Data()
    for index in 0..<50_000 {
      fixture.append(
        Data(
          #"{"type":"assistant","message":{"id":"m-\#(index)","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"\#(text)"}],"stop_reason":null},"parent_tool_use_id":null,"session_id":"s-long"}"#
            .utf8))
      fixture.append(0x0A)
    }
    #expect(fixture.count > 30_000_000)
    let lines = bin.appending(path: "long.jsonl")
    try fixture.write(to: lines)
    let meta = SessionMeta(
      start: AgentStart(
        folder: folder, environment: [:], executableOverride: fake, allowsBypass: false),
      windowFolder: folder.path(percentEncoded: false), history: .none)
    let client = try #require(await app.client())
    _ = try await client.spawn(
      AgentProcess.Configuration(
        executable: URL(filePath: "/bin/sh"),
        arguments: ["-c", "cat \"$0\"; exec cat > /dev/null", lines.path(percentEncoded: false)],
        environment: [:], currentDirectory: folder),
      meta: try JSONEncoder().encode(meta))
    var length: UInt64 = 0
    #expect(
      await eventually(within: .seconds(30)) {
        let now = await app.held().first?.logLength ?? 0
        defer { length = now }
        return now > 30_000_000 && now == length
      })
    let held = try #require(await app.held().first)

    let ticker = Ticker()
    let ticking = Task { await ticker.run() }
    let began = ContinuousClock.now
    let session = try #require(await AgentSession(reattaching: held, client: client))
    let took = ContinuousClock.now - began
    ticker.stop()
    await ticking.value
    defer { session.stop() }
    print(
      "BENCH replay: 50000 lines in \(took); longest main-actor hold \(session.longestReplayHold), longest tick gap \(ticker.longest)"
    )
    #expect(session.transcript.entries.count == 50_000)
    #expect(took < .seconds(5), "took \(took)")
    #expect(
      session.longestReplayHold < .milliseconds(100),
      "the replay held the main actor for \(session.longestReplayHold)")
    // The main actor is the other suites' too, and the machine's load shows in it: a replay
    // taken in one go would hold it for seconds.
    #expect(ticker.longest < .milliseconds(500), "the main actor was held for \(ticker.longest)")
  }

  /// The window closes while it takes a session back: no row comes of the replay, and its
  /// process is ended and forgotten as a closed window's sessions are, not left attached to
  /// this app with no row to show it.
  @Test func aWindowClosedDuringATakeBackAdoptsNothing() async throws {
    defer { cleanUp() }
    let app = app()
    let text = String(repeating: "All work and no play makes Jack a dull boy. ", count: 12)
    var fixture = Data()
    for index in 0..<20_000 {
      fixture.append(
        Data(
          #"{"type":"assistant","message":{"id":"m-\#(index)","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"\#(text)"}],"stop_reason":null},"parent_tool_use_id":null,"session_id":"s-closed"}"#
            .utf8))
      fixture.append(0x0A)
    }
    let lines = bin.appending(path: "closed.jsonl")
    try fixture.write(to: lines)
    let size = UInt64(fixture.count)
    let meta = SessionMeta(
      start: AgentStart(
        folder: folder, environment: [:], executableOverride: fake, allowsBypass: false),
      windowFolder: folder.path(percentEncoded: false), history: .none)
    let client = try #require(await app.client())
    _ = try await client.spawn(
      AgentProcess.Configuration(
        executable: URL(filePath: "/bin/sh"),
        arguments: ["-c", "cat \"$0\"; exec cat > /dev/null", lines.path(percentEncoded: false)],
        environment: [:], currentDirectory: folder),
      meta: try JSONEncoder().encode(meta))
    var length: UInt64 = 0
    #expect(
      await eventually(within: .seconds(30)) {
        let now = await app.held().first?.logLength ?? 0
        defer { length = now }
        return now > size && now == length
      })

    let closing = window(on: app)
    let adoption = Task { await closing.adoptHeld(await app.held()) }
    #expect(await eventually { await app.held().first?.attachedApp != nil })
    closing.stopAll()
    await adoption.value
    #expect(!closing.sessions.contains { $0.session.isHosted })
    #expect(await eventually { await app.held().isEmpty })
  }

  /// The connection lost mid-turn: nothing is sent and the footer says so until a new one is
  /// up, then the session carries on from where it was, each entry once.
  @Test func aLostConnectionReattachesFromWhereItWas() async throws {
    defer { cleanUp() }
    let app = app()
    let project = window(on: app)
    defer { project.stopAll() }
    let session = await start("go-stream", in: project)
    #expect(await eventually { says(session, "one") })

    host.stop()
    #expect(await eventually { session.isReconnecting })
    #expect(!session.canSend && !session.canQueue)
    session.send("go-lost")
    try host.start()
    #expect(await eventually { !session.isReconnecting })
    #expect(session.isHosted)
    try step("a")
    #expect(await eventually { says(session, "two") })
    try step("b")
    #expect(await eventually { says(session, "three") })
    for text in ["one", "two", "three"] {
      #expect(session.transcript.entries.count { $0.kind == .text(text) } == 1)
    }
    #expect(session.transcript.entries.count { $0.kind == .prompt("go-stream") } == 1)
    #expect(session.transcript.isRunning)
    #expect(sent("go-lost") == 0)
  }

  /// The session host gone for good mid-turn: the session fails, and what its process said
  /// it ran with goes with the process, as an exit or a stop clears it, so the pills do not
  /// show a dead process's mode as the next start's.
  @Test func aLostHostForgetsWhatItsProcessApplied() async throws {
    defer { cleanUp() }
    let app = app()
    let project = window(on: app)
    defer { project.stopAll() }
    let session = await start("go-stream", in: project)
    #expect(await eventually { says(session, "one") })
    #expect(session.permissionMode == "default")

    app.close()
    #expect(
      await eventually {
        if case .failed = session.phase { return true }
        return false
      })
    #expect(session.process == nil)
    #expect(session.permissionMode == nil)
  }

  /// At launch, a window for each folder whose processes no app holds: one each, however
  /// many processes it has, and none for a process another app is attached to.
  @Test func windowsOpenForHeldSessions() async throws {
    defer { cleanUp() }
    let app = app()
    let client = try #require(await app.client())
    let other = folder.deletingLastPathComponent().appending(
      path: "other", directoryHint: .isDirectory)
    let taken = folder.deletingLastPathComponent().appending(
      path: "taken", directoryHint: .isDirectory)
    var ids: [String] = []
    for window in [folder, other, folder, taken] {
      let meta = SessionMeta(
        start: AgentStart(
          folder: window, environment: [:], executableOverride: fake, allowsBypass: false),
        windowFolder: window.path(percentEncoded: false), history: .none)
      ids += [
        try await client.spawn(
          AgentProcess.Configuration(
            executable: URL(filePath: "/bin/cat"), arguments: [], environment: [:],
            currentDirectory: bin),
          meta: try JSONEncoder().encode(meta))
      ]
    }
    // An app holds the last one.
    _ = client.attach(try #require(ids.last), from: 0)
    #expect(await eventually { await app.held().contains { $0.attachedApp != nil } })

    var opened: [WindowRoute] = []
    let windows = HeldWindows(open: { opened.append($0) })
    await windows.list(from: app)
    #expect(opened.isEmpty)
    windows.windowAppeared()
    #expect(opened.count == 2)
    #expect(Set(opened) == [.project(folder), .project(other)])
    windows.windowAppeared()
    #expect(opened.count == 2)
  }

  /// A runner session's process as the Mac that owns it left it on the runner's host (this
  /// test's, standing for it), and a connection of that Mac's attached to it, which lets it
  /// go by closing. Attached once the host has said so.
  private func heldByAMac(owner: String?) async throws -> (mac: HostClient, id: String) {
    let mac = try HostClient.connect(socket: try HostWire.socket(in: host.directory))
    let meta = SessionMeta(
      start: AgentStart(
        folder: folder, environment: [:], allowsBypass: false, runner: "runner-id"),
      windowFolder: folder.path(percentEncoded: false), history: .none, runner: "runner-id",
      origin: owner, owner: owner)
    let id = try await mac.spawn(
      AgentProcess.Configuration(
        executable: URL(filePath: "/bin/cat"), arguments: [], environment: [:],
        currentDirectory: bin),
      meta: try JSONEncoder().encode(meta))
    for await event in mac.attach(id, from: 0) {
      if case .caughtUp = event { break }
    }
    return (mac, id)
  }

  /// On the runner's own Drakar, a session a Mac owns stays read-only when that Mac lets it
  /// go, as it does when the Mac sleeps: the Mac takes it back when it reconnects (remote
  /// sessions spec §5).
  @Test func aReleasedProcessAnotherMacOwnsIsNotTaken() async throws {
    defer { cleanUp() }
    let app = app()
    let (mac, id) = try await heldByAMac(owner: "Other Mac")
    let window = window(on: app)
    defer { window.stopAll() }
    await window.adoptHeld(await app.held())
    let row = try #require(window.sessions.first)
    #expect(row.session.heldElsewhere == id)
    #expect(row.session.belongsTo == "Other Mac")
    #expect(window.canTakeOver(row))

    mac.close()
    #expect(await eventually { await app.held().first?.attachedApp == nil })
    // Long enough for the `released` and the listing it asks for.
    try await Task.sleep(for: .milliseconds(500))
    #expect(window.sessions.first?.session.heldElsewhere == id)
    #expect(await app.held().first?.attachedApp == nil)

    // Nor at a launch: free, it is still shown read-only, and not attached.
    let launched = self.window(on: app)
    defer { launched.stopAll() }
    await launched.adoptHeld(await app.held())
    #expect(launched.sessions.first?.session.heldElsewhere == id)
    #expect(await app.held().first?.attachedApp == nil)
  }

  /// Take Over Here: refused while the Mac that owns the session holds it, then taken once it
  /// lets go, and no Mac's from then on.
  @Test func takeOverHereTakesItOnceTheMacLetsGo() async throws {
    defer { cleanUp() }
    let app = app()
    let (mac, id) = try await heldByAMac(owner: "Other Mac")
    let window = window(on: app)
    defer { window.stopAll() }
    await window.adoptHeld(await app.held())
    let row = try #require(window.sessions.first)

    #expect(await window.takeOver(row) == "In use on Other Mac")
    #expect(window.sessions.first?.session.heldElsewhere == id)

    mac.close()
    #expect(await eventually { await app.held().first?.attachedApp == nil })
    #expect(await window.takeOver(row) == nil)
    let taken = try #require(window.sessions.first?.session)
    #expect(taken.heldElsewhere == nil)
    #expect(taken.hostID == id)
    #expect(!taken.isOnRunner)
    #expect(await app.held().first?.attachedApp == getpid())
    #expect(
      await eventually {
        guard let meta = await app.held().first?.meta,
          let kept = try? JSONDecoder().decode(SessionMeta.self, from: meta)
        else { return false }
        return kept.owner == nil && kept.origin == "Other Mac" && kept.runner == "runner-id"
      })
  }

  /// Take Over Here says why when the host is not there to give the process, rather than
  /// that the Mac holds it.
  @Test func takeOverHereSaysWhenTheHostIsGone() async throws {
    defer { cleanUp() }
    let app = app()
    let (mac, _) = try await heldByAMac(owner: "Other Mac")
    defer { mac.close() }
    let window = window(on: app)
    defer { window.stopAll() }
    await window.adoptHeld(await app.held())
    let row = try #require(window.sessions.first)

    host.stop()
    #expect(await window.takeOver(row) == "Drakar can't reach the session host.")
    #expect(window.sessions.first?.session.heldElsewhere != nil)
  }
}

/// A task on the main actor every 10 ms, timing the longest gap between two of its turns:
/// how long anything else held the main actor.
@MainActor
private final class Ticker {
  private(set) var longest = Duration.zero
  private var ticking = true

  func run() async {
    var last = ContinuousClock.now
    while ticking {
      try? await Task.sleep(for: .milliseconds(10))
      let now = ContinuousClock.now
      longest = max(longest, now - last)
      last = now
    }
  }

  func stop() { ticking = false }
}

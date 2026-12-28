import AppKit
import DrakarKit
import DrakarMCP
import Foundation
import Testing

@testable import Drakar

/// What the MCP server's writes do in the app: each goes through the call the window's own
/// control makes, to sessions run by a stand-in `claude`, in windows registered in an
/// `OpenSessions` of the test's own. No window is opened: the source's opener is none, so a
/// write that would open one is refused, as before any window has appeared.
@MainActor
@Suite("The MCP server's writes", .serialized)
struct SessionMCPWritesTests {
  private let defaults: UserDefaults

  init() {
    defaults = UserDefaults(suiteName: ScratchDefaults.name())!
    AttentionChoice.defaults = UserDefaults(suiteName: ScratchDefaults.name())!
  }

  private static func initLine(_ id: String, mode: String? = "default") -> String {
    #"{"type":"system","subtype":"init","cwd":"/tmp","session_id":""#
      + id + #"","model":"m""# + (mode.map { #","permissionMode":"\#($0)""# } ?? "") + "}"
  }

  private static let done = [
    #"{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"Done."}]}}"#,
    #"{"type":"result","subtype":"success","is_error":false,"result":"Done."}"#,
  ]
  private static let permission =
    #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","display_name":"Bash","input":{"command":"touch a.txt"},"tool_use_id":"toolu_1"}}"#

  private func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-mcp-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  /// A stand-in `claude` that says these lines once started, then keeps what it is sent in
  /// `<itself>.stdin`. Its `/bin/sh` `echo` turns a `\n` inside a line into a real newline,
  /// which splits the JSON: keep each line's strings free of escaped newlines.
  private func fake(_ lines: [String]) throws -> URL {
    let fake = try folder().appending(path: "claude")
    let script =
      "#!/bin/sh\n" + lines.map { "echo '\($0)'" }.joined(separator: "\n")
      + "\ncat >> \"$0.stdin\"\n"
    try Data(script.utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    return fake
  }

  /// A window's session, prompted, once its stand-in has said `lines` after its init and
  /// `until` holds.
  private func session(
    _ id: String, _ lines: [String], in project: Project, mode: String? = "default",
    until: (AgentSession) -> Bool = { _ in true }
  ) async throws -> (ProjectSession, stdin: URL) {
    let item = project.newSession(agent: .claude)
    let fake = try fake([Self.initLine(id, mode: mode)] + lines)
    item.session.executableOverride = fake
    item.session.send("Build it")
    for _ in 0..<100 where item.sessionID == nil || !until(item.session) {
      try await Task.sleep(for: .milliseconds(50))
    }
    return (item, fake.appendingPathExtension("stdin"))
  }

  /// The control responses the stand-in has received for `requestID`, once at least one has.
  private func responses(to requestID: String, in stdin: URL) async throws -> [String] {
    for _ in 0..<50 {
      let lines = ((try? String(contentsOf: stdin, encoding: .utf8)) ?? "")
        .split(separator: "\n").map(String.init)
        .filter {
          $0.contains(#""type":"control_response""#)
            && $0.contains(#""request_id":"\#(requestID)""#)
        }
      if !lines.isEmpty { return lines }
      try await Task.sleep(for: .milliseconds(100))
    }
    Issue.record("no answer reached the stand-in")
    return []
  }

  /// The id the MCP tools give out for `pending`.
  private static func requestID(_ pending: Transcript.PendingPermission) -> RequestID {
    RequestID(.permission(requestID: pending.requestID, request: pending.request))
  }

  /// One window, registered in an `OpenSessions` of the test's own.
  private func window() throws -> (Project, OpenSessions, UUID) {
    let project = Project(folder: try folder())
    let open = OpenSessions()
    let window = UUID()
    open.register(project, window: window)
    return (project, open, window)
  }

  private func source(
    _ open: OpenSessions, monitor: SessionMonitor = SessionMonitor()
  ) -> SessionMCPSource {
    let source = SessionMCPSource(defaults: defaults, openSessions: open, monitor: monitor)
    source.listHosts = { HostListings() }
    source.runnerHost = { nil }
    source.openWindow = { nil }
    return source
  }

  @Test func callerPollAllowsQueuedTranscriptAfterStallButStillStops() async throws {
    // Model a stalled main actor without blocking the host app's event loop.
    var poll = SessionMCPSource.CallerPoll(deadline: .now + .milliseconds(10))
    let wokeAfterDeadline = try await poll.retry()
    #expect(wokeAfterDeadline)
    #expect(ContinuousClock.now >= poll.deadline)
    let allowedTranscriptUpdate = try await poll.retry()
    #expect(allowedTranscriptUpdate)
    let keptPolling = try await poll.retry()
    #expect(!keptPolling)
  }

  @Test func teamInboxRetainsRecentNotesAcrossReadsAndClearsOnSwitch() {
    var inbox = TeamInbox()
    for _ in 0..<65 { inbox.post("old") }
    #expect(inbox.read(after: 0).contains("Earlier notes unavailable"))
    #expect(inbox.read(after: 1).contains("Cursor 9 of 65"))
    inbox.clear()
    inbox.post("new")
    #expect(inbox.read(after: 2).contains("#66 new"))
    #expect(!inbox.read(after: 2).contains("old"))
  }

  @Test func humanNoteWakesWorkerWaitOnce() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (lead, _) = try await session("s-team-live", [], in: project)
    lead.teamID = UUID()
    let child = project.newSession(agent: .claude)
    child.teamLeadTab = lead.id
    child.delegatedTeam = lead.teamID
    child.startedBy = StartedBy(sessionID: "s-team-live", title: nil)
    child.workerRole = "review"
    let token = child.id.uuidString
    let use =
      #"{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"toolu_wait","name":"mcp__drakar__drakar_wait","input":{"member":"\#(token)","timeout_seconds":6}}]}}"#
    child.session.executableOverride = try fake([Self.initLine("s-team-worker"), use])
    child.session.send("Review")
    let table = DrakarMCP.Tools.table(source: source(open), recheckInterval: .seconds(20))
    let start = ContinuousClock.now
    async let response = table.call(
      name: "drakar_wait", arguments: ["member": .string(token), "timeout_seconds": 6],
      allowWrites: true)
    try await Task.sleep(for: .milliseconds(500))
    try project.postTeamNote(from: lead, to: child.id, text: "Use v2", replyingTo: nil)
    let result = await response
    #expect(result.structuredContent?["inbox"]?.stringValue?.contains("Use v2") == true)
    #expect(ContinuousClock.now - start < .seconds(5))
    let replay = await table.call(
      name: "drakar_wait", arguments: ["member": .string(token), "timeout_seconds": 6],
      allowWrites: true)
    #expect(replay.isError)
  }

  #if DEBUG
    /// Release the CLI's tool line only after the server has missed it at least once.
    private func gatedFake(_ id: String, call: String, source: SessionMCPSource) throws -> URL {
      let fake = try folder().appending(path: "claude")
      let script = """
        #!/bin/sh
        echo '\(Self.initLine(id))'
        while [ ! -f "$0.ready" ]; do sleep 0.02; done
        echo '\(call)'
        cat >> "$0.stdin"
        """
      try Data(script.utf8).write(to: fake)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
      source.onCallerMiss = { [weak source] in
        try Data().write(to: fake.appendingPathExtension("ready"))
        source?.onCallerMiss = nil
      }
      return fake
    }

  #endif
  private func delegationTeam(limit: Int = 2) -> (TeamStore, AgentTeam) {
    let teams = TeamStore(defaults: defaults)
    var team = AgentTeam()
    team.limit = limit
    team.review = TeamWorker(agent: .claude, model: "opus")
    team.review.strategy = .parallel
    team.review.maxWorkers = limit
    teams.teams = [team]
    return (teams, team)
  }

  private static func delegateUse(_ token: String) -> String {
    #"{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"toolu_once","#
      + #""name":"mcp__drakar__drakar_delegate","input":{"lead":"\#(token)","role":"review","prompt":"Check tests"}}]}}"#
  }

  /// A worker started before its lead moved to another provider names the lead's old session,
  /// and takes one of the team's places still.
  @Test func workersFromBeforeAMoveCountTowardTheLimit() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (teams, team) = delegationTeam(limit: 1)
    let source = SessionMCPSource(
      defaults: defaults, openSessions: open, monitor: SessionMonitor(),
      accountStore: AccountStore(), teamStore: teams)
    let (worker, _) = try await session("s-early-worker", [], in: project)
    try #require(worker.session.isAtWork)
    let lead = project.newSession(agent: .claude, folder: try folder())
    lead.teamID = team.id
    lead.earlier = [
      EarlierPart(
        agent: .codex,
        target: ResumeTarget(
          sessionID: "s-before", cwd: "/tmp", file: "/tmp/s-before.jsonl",
          accountDirectory: "/tmp", accountIsDefault: false))
    ]
    worker.startedBy = StartedBy(sessionID: "s-before", title: nil)
    worker.workerRole = "review"
    worker.teamLeadTab = lead.memberID
    worker.delegatedTeam = team.id
    let token = lead.id.uuidString
    lead.session.executableOverride = try fake([Self.initLine("s-after"), Self.delegateUse(token)])
    lead.session.send("Check this", teamInstructions: team.instructions(lead: lead.id))
    for _ in 0..<100 where lead.sessionID == nil { try await Task.sleep(for: .milliseconds(50)) }
    project.executableOverride = try fake([Self.initLine("s-late-worker")])
    await #expect(
      throws: SessionError(
        "The team is at its limit. Wait for a worker to finish before delegating again.")
    ) {
      try await source.delegate(
        lead: token, role: "review", prompt: "Check tests", readsUnasked: false)
    }
    #expect(project.sessions.count == 2)
  }

  @Test func replayedSingleDelegationIsRefusedWithCapacityLeft() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (teams, team) = delegationTeam()
    let source = SessionMCPSource(
      defaults: defaults, openSessions: open, monitor: SessionMonitor(),
      accountStore: AccountStore(), teamStore: teams)
    let lead = project.newSession(agent: .claude, folder: try folder())
    lead.teamID = team.id
    let token = lead.id.uuidString
    lead.session.executableOverride = try fake([Self.initLine("s-replay"), Self.delegateUse(token)])
    lead.session.send("Check this", teamInstructions: team.instructions(lead: lead.id))
    for _ in 0..<100 where lead.sessionID == nil { try await Task.sleep(for: .milliseconds(50)) }
    func delegate() async throws -> String {
      try await source.delegate(
        lead: token, role: "review", prompt: "Check tests", readsUnasked: false)
    }
    project.executableOverride = try fake([Self.initLine("s-replay-worker")])
    let id = try await delegate()
    #expect(project.sessions.contains { $0.sessionID == id })
    // One worker of two is running: capacity is left, so only the claim can refuse.
    await #expect(throws: SessionError("That delegation call has already been handled.")) {
      try await delegate()
    }
    #expect(project.sessions.count == 2)
  }

  #if DEBUG
    @Test func delegationWaitsForDelayedTranscript() async throws {
      let (project, open, window) = try window()
      defer {
        project.stopAll()
        open.unregister(window: window)
      }
      let (teams, team) = delegationTeam()
      let source = SessionMCPSource(
        defaults: defaults, openSessions: open, monitor: SessionMonitor(),
        accountStore: AccountStore(), teamStore: teams)
      let lead = project.newSession(agent: .claude, folder: try folder())
      lead.teamID = team.id
      let token = lead.id.uuidString
      lead.session.executableOverride = try gatedFake(
        "s-late", call: Self.delegateUse(token), source: source)
      lead.session.send("Check this", teamInstructions: team.instructions(lead: lead.id))
      for _ in 0..<100 where lead.sessionID == nil { try await Task.sleep(for: .milliseconds(20)) }
      #expect(
        !StartedSession.isDelegating(
          in: lead.session.transcript, lead: token, role: "review", prompt: "Check tests",
          choice: nil))
      project.executableOverride = try fake([Self.initLine("s-late-worker")])
      let id = try await source.delegate(
        lead: token, role: "review", prompt: "Check tests", readsUnasked: false)
      let child = try #require(project.sessions.first { $0.sessionID == id })
      #expect(child.startedBy?.sessionID == "s-late")
      #expect(child.workerRole == "review")
    }

    @Test func teamWaitWaitsForDelayedTranscript() async throws {
      let (project, open, window) = try window()
      defer {
        project.stopAll()
        open.unregister(window: window)
      }
      let (lead, _) = try await session("s-team-late", [], in: project)
      lead.teamID = UUID()
      let child = project.newSession(agent: .claude)
      child.teamLeadTab = lead.id
      child.delegatedTeam = lead.teamID
      child.startedBy = StartedBy(sessionID: "s-team-late", title: nil)
      child.workerRole = "review"
      let token = child.id.uuidString
      let use =
        #"{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"toolu_late_wait","name":"mcp__drakar__drakar_wait","input":{"member":"\#(token)","timeout_seconds":6}}]}}"#
      let server = source(open)
      child.session.executableOverride = try gatedFake(
        "s-team-late-worker", call: use, source: server)
      child.session.send("Review")
      for _ in 0..<100 where child.sessionID == nil { try await Task.sleep(for: .milliseconds(20)) }
      try project.postTeamNote(from: lead, to: child.id, text: "Late but found", replyingTo: nil)
      let table = DrakarMCP.Tools.table(source: server, recheckInterval: .seconds(20))
      let result = await table.call(
        name: "drakar_wait", arguments: ["member": .string(token), "timeout_seconds": 6],
        allowWrites: true)
      #expect(!result.isError)
      #expect(result.structuredContent?["inbox"]?.stringValue?.contains("Late but found") == true)
    }

  #endif
  @Test func parallelResearchRespectsRoleLimit() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let teams = TeamStore(defaults: defaults)
    var team = AgentTeam()
    team.research = TeamWorker(
      agent: .codex,
      fallbacks: [
        TeamWorker(agent: .claude, model: "opus"), TeamWorker(agent: .claude, model: "sonnet"),
      ])
    team.research.strategy = .parallel
    team.research.maxWorkers = 2
    teams.teams = [team]
    let source = SessionMCPSource(
      defaults: defaults, openSessions: open, monitor: SessionMonitor(),
      accountStore: AccountStore(),
      teamStore: teams)
    let lead = project.newSession(agent: .claude, folder: try folder())
    lead.teamID = team.id
    let token = lead.id.uuidString
    let choices = ["claude/opus", "claude/sonnet", "codex/default"]
    let calls = choices.enumerated().map { index, choice in
      #"{"type":"tool_use","id":"toolu_\#(index)","name":"mcp__drakar__drakar_delegate","input":{"lead":"\#(token)","role":"research","choice":"\#(choice)","prompt":"Explore"}}"#
    }.joined(separator: ",")
    let use = #"{"type":"assistant","message":{"id":"m1","content":[\#(calls)]}}"#
    lead.session.executableOverride = try fake([Self.initLine("s-lead"), use])
    lead.session.send("Investigate", teamInstructions: team.instructions(lead: lead.id))
    func start(_ choice: String) async throws -> String {
      try await source.delegate(
        lead: token, role: "research", prompt: "Explore", readsUnasked: false, choice: choice)
    }
    for (index, choice) in choices.prefix(2).enumerated() {
      project.executableOverride = try fake([Self.initLine("s-research-\(index)")])
      let id = try await start(choice)
      let child = try #require(project.sessions.first { $0.sessionID == id })
      #expect(child.session.readsOnly)
      #expect(child.workerRole == "research")
      #expect(child.routingNote?.contains(String(choice.dropFirst(7))) == true)
    }
    await #expect(throws: SessionError("This role allows up to 2 active workers.")) {
      try await start("codex/default")
    }
    #expect(project.sessions.count == 3)
  }

  @Test func teamDelegationUsesLeadFolderAndReadOnlyWorker() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let teams = TeamStore(defaults: defaults)
    var team = AgentTeam()
    team.limit = 1
    team.review = TeamWorker(agent: .codex, fallbacks: [TeamWorker(agent: .claude, model: "opus")])
    let accounts = AccountStore()
    accounts.recordCodex(
      CodexUsage(
        usage: AccountUsage(
          fiveHour: UsageWindow(percent: 100, resetsAt: Date().addingTimeInterval(3600)),
          sevenDay: nil, readAt: .now, source: .live), plan: nil))
    teams.teams = [team]
    #expect(TeamStore(defaults: defaults).teams == [team])
    let source = SessionMCPSource(
      defaults: defaults, openSessions: open, monitor: SessionMonitor(), accountStore: accounts,
      teamStore: teams)
    let folder = try folder()
    let lead = project.newSession(agent: .claude, folder: folder)
    let token = lead.id.uuidString
    let use =
      #"{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"toolu_team","#
      + #""name":"mcp__drakar__drakar_delegate","input":{"lead":"\#(token)","role":"review","prompt":"Check tests"}}]}}"#
    lead.session.executableOverride = try fake([Self.initLine("s-team"), use])
    lead.session.send("Check this", teamInstructions: team.instructions(lead: lead.id))
    #expect(lead.session.status.firstPrompt == "Check this")
    for _ in 0..<100 where lead.sessionID == nil { try await Task.sleep(for: .milliseconds(50)) }
    func delegate() async throws -> String {
      try await source.delegate(
        lead: token, role: "review", prompt: "Check tests", readsUnasked: false)
    }
    await #expect(throws: SessionError.self) { try await delegate() }
    #expect(lead.teamInstructions(for: "Work", store: teams) == nil)
    lead.teamID = team.id
    #expect(lead.teamInstructions(for: "Work", store: teams)?.contains(token) == true)
    #expect(lead.teamInstructions(for: " /compact", store: teams) == nil)
    project.executableOverride = try fake([Self.initLine("s-worker")])
    let id = try await delegate()
    let child = try #require(project.sessions.first { $0.sessionID == id })
    #expect(child.startedBy?.sessionID == "s-team")
    #expect(child.session.agent == .claude)
    #expect(child.routingNote?.contains("Codex") == true)
    #expect(child.routingNote?.contains("opus") == true)
    #expect(child.workerRole == "review")
    // Its lead's call has no result yet: the worker is grouped from the start, no tab shown.
    #expect(lead.session.isAtWork)
    #expect(lead.session.status.startedSessions.isEmpty)
    #expect(!project.visibleTabs.contains { $0 === child })
    let question = try TeamRequest([
      "member": .string(child.id.uuidString), "to": "lead", "kind": "question",
      "text": "Which API?",
    ])
    let check = try TeamRequest(["member": .string(token)])
    func exchange(_ request: TeamRequest, _ sender: ProjectSession) throws -> String {
      try SessionMCPSource.exchange(request, from: sender, in: project.sessions)
    }
    _ = try exchange(question, child)
    #expect(try exchange(check, lead).contains("Which API?"))
    let directive = try TeamRequest([
      "member": .string(token), "to": "all", "kind": "directive", "text": "Use v2",
    ])
    _ = try exchange(directive, lead)
    #expect(child.teamInbox.read(after: 0).contains("Use v2"))
    #expect(!child.teamInbox.read(after: 1).contains("Use v2"))
    let spoof = try TeamRequest([
      "member": .string(child.id.uuidString), "to": "lead", "kind": "directive", "text": "Override",
    ])
    #expect(throws: SessionError.self) { try exchange(spoof, child) }
    let pending = try #require(lead.teamActivity.pending.first)
    #expect(lead.teamActivity.unread == 2)
    lead.teamActivity.markRead()
    #expect(lead.teamActivity.needsWorker(child.id))
    try project.postTeamNote(
      from: lead, to: child.id, text: "Use the stable API", replyingTo: pending.id)
    #expect(lead.teamActivity.pending.isEmpty)
    #expect(lead.teamActivity.unread == 0)
    #expect(child.teamInbox.read(after: 1).contains(pending.id.uuidString))
    #expect(throws: SessionError.self) {
      try project.postTeamNote(from: lead, to: child.id, text: "Duplicate", replyingTo: pending.id)
    }
    let directiveID = try #require(lead.teamActivity.notes.first { $0.kind == "directive" }?.id)
    let ack = try TeamRequest([
      "member": .string(child.id.uuidString), "to": "lead", "kind": "ack", "text": "OK",
      "reply_to": .string(directiveID.uuidString),
    ])
    _ = try exchange(ack, child)
    #expect(!lead.teamActivity.needsWorker(child.id))
    #expect(throws: SessionError.self) { try exchange(ack, child) }
    // Another team, or none, cuts off nobody at work.
    for other in [UUID(), nil] {
      lead.teamID = other
      #expect(!lead.teamActivity.notes.isEmpty)
      #expect(try exchange(check, lead).contains(child.memberID.uuidString))
      _ = try exchange(question, child)
    }
    lead.teamID = team.id
    #expect(child.knownTitle == "Reviewer #1")
    #expect(child.workerCleanup == .afterReview)
    #expect(child.cleanupLeadID == lead.id)
    #expect(child.closeWithLeadID == lead.id)
    await #expect(throws: SessionError.self) { try await source.endReviewedWorker(id) }
    #expect(child.session.readsOnly)
    #expect(child.session.folder.standardizedFileURL == folder.standardizedFileURL)
    #expect(child.teamID == nil)
    child.teamID = team.id
    #expect(child.teamInstructions(for: "Work", store: teams) == nil)
    #expect(project.selectedID == lead.id)
    await #expect(throws: SessionError.self) { try await delegate() }
    #expect(project.sessions.count == 2)
  }

  @Test func closingLeadClosesOwnedWorkersAndProtectsKeptChildren() async throws {
    let (project, open, window) = try window()
    defer {
      open.unregister(window: window)
      project.stopAll()
    }
    let (lead, _) = try await session("lead", [], in: project)
    func child(_ id: String) async throws -> ProjectSession {
      let (item, _) = try await session(id, Self.done, in: project) {
        $0.transcript.turnEnd == .completed
      }
      item.closeWithLeadID = lead.id
      return item
    }
    let team = try await child("team")
    team.teamLeadTab = lead.id
    team.workerRole = "review"
    let delegated = try await child("delegated")
    let pinned = try await child("pinned")
    pinned.isChildPinned = true
    let draft = try await child("draft")
    draft.draft = "Keep this"
    let claimed = try await child("claimed")
    claimed.session.onPromptSent?(true)
    // Idle compaction's prompts are Drakar's: the worker stays its lead's.
    let compacted = try await child("compacted")
    compacted.session.onPromptSent?(false)
    #expect(compacted.closeWithLeadID == lead.id)
    project.select(lead)
    project.closeTab(lead)
    #expect(
      !project.sessions.contains {
        $0 === lead || $0 === team || $0 === delegated || $0 === compacted
      })
    for kept in [pinned, draft, claimed] {
      #expect(project.sessions.contains { $0 === kept })
    }
    #expect(project.closedTabs.last?.sessionID == "lead")
  }

  /// Idle compaction, an hour after a worker's turn, sends `/compact` as Drakar's own prompt:
  /// the worker stays its lead's, and still closes with it and is cleaned up after review.
  @Test func compactionKeepsAWorkerItsLeads() async throws {
    let (project, open, window) = try window()
    defer {
      open.unregister(window: window)
      project.stopAll()
    }
    let (lead, _) = try await session("lead", [], in: project)
    let (worker, _) = try await session("worker", Self.done, in: project) {
      $0.transcript.turnEnd == .completed
    }
    worker.closeWithLeadID = lead.id
    worker.cleanupLeadID = lead.id
    #expect(worker.session.canCompact)
    worker.session.compact(runsFirst: false)
    #expect(worker.session.isAtWork)
    #expect(worker.closeWithLeadID == lead.id)
    #expect(worker.cleanupLeadID == lead.id)
    worker.session.send("Something else")
    #expect(worker.closeWithLeadID == nil)
    #expect(worker.cleanupLeadID == nil)
  }

  @Test func cleanupHonorsLaunchPolicyAndProtectsKeptWorkers() async throws {
    let (project, open, window) = try window()
    defer {
      open.unregister(window: window)
      project.stopAll()
    }
    let source = source(open)
    let (lead, _) = try await session("lead", [], in: project)
    func worker(_ id: String, _ policy: WorkerCleanup) async throws -> ProjectSession {
      let (item, _) = try await session(id, Self.done, in: project) {
        $0.transcript.turnEnd == .completed
      }
      item.startedBy = StartedBy(sessionID: "lead", title: nil)
      item.workerRole = "implementation"
      item.workerCleanup = policy
      item.cleanupLeadID = lead.id
      project.select(lead)
      return item
    }
    let reviewed = try await worker("reviewed", .afterReview)
    let deferred = try await worker("deferred", .afterLead)
    let kept = try await worker("kept", .manual)
    let forgotten = try await worker("forgotten", .afterReview)
    let draft = try await worker("draft", .afterReview)
    draft.draft = "Keep this"
    let refusals = [
      "lead": "it is not a delegated worker",
      "deferred": "your team does not end workers after review",
      "kept": "your team does not end workers after review",
      "draft": "its tab holds a message the person has not sent",
    ]
    for (id, reason) in refusals {
      let error = await #expect(throws: SessionError.self) {
        try await source.endReviewedWorker(id)
      }
      #expect(error?.message.contains("Not closed: \(reason).") == true, "\(id)")
    }
    try await source.endReviewedWorker("reviewed")
    #expect(!project.sessions.contains { $0 === reviewed })
    #expect(project.sessions.contains { $0 === deferred })
    project.finishDelegations(of: lead, successful: true)
    #expect(!project.sessions.contains { $0 === deferred || $0 === forgotten })
    #expect(project.sessions.contains { $0 === kept })
    draft.draft = ""
    project.finishDelegations(of: lead, successful: true)
    #expect(project.sessions.contains { $0 === draft })
    let interrupted = try await worker("interrupted", .afterLead)
    project.finishDelegations(of: lead, successful: false)
    project.finishDelegations(of: lead, successful: true)
    #expect(project.sessions.contains { $0 === interrupted })
  }

  // MARK: - Start

  @Test func routesOnlyThroughEnabledAccounts() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let personal = ClaudeAccount(directory: try folder(), isDefault: false)
    let worker = ClaudeAccount(directory: try folder(), isDefault: false)
    let store = AccountStore(discover: { ([personal, worker], personal) })
    defer { store.stopPolling() }
    let source = SessionMCPSource(
      defaults: defaults, openSessions: open, monitor: SessionMonitor(),
      routesDelegates: true, accountStore: store)
    defaults.set(true, forKey: "drakar.routing.delegates")
    let shown = project.newSession(agent: .claude)
    project.executableOverride = try fake([Self.initLine("s-routed")])
    var request = StartRequest(
      folder: project.folder.path(percentEncoded: false),
      prompt: "Inspect this", agent: .claude)
    #expect(await source.accounts().isEmpty)
    await #expect(throws: SessionError.self) { try await source.start(request) }
    defaults.set(true, forKey: "drakar.routing.enabled." + worker.key)
    let rows = await source.accounts()
    #expect(rows.count == 1)
    #expect(rows.first?["name"] == .string(worker.name))
    request.account = personal.key
    await #expect(throws: SessionError.self) { try await source.start(request) }
    #expect(project.sessions.count == 1)
    request.account = nil
    let id = try await source.start(request)
    let started = try #require(project.sessions.first { $0.sessionID == id })
    #expect(started.session.effectiveAccount?.key == worker.key)
    #expect(project.selectedID == shown.id)
    #expect(shown.session.accountPick == nil)
  }

  /// The project's window is open: the session is a new tab, the tab shown stays shown, and
  /// the call returns the session's id once it has one.
  @Test func startInOpenProjectDoesNotSwitchTab() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let shown = project.newSession(agent: .claude)
    project.executableOverride = try fake([Self.initLine("s-new")])

    let id = try await source(open).start(
      StartRequest(
        folder: project.folder.path(percentEncoded: false), prompt: "Write the tests",
        agent: .claude))

    #expect(id == "s-new")
    #expect(project.selectedID == shown.id)
    #expect(project.sessions.count == 2)
    let started = try #require(project.sessions.first { $0.sessionID == "s-new" })
    #expect(started.session.status.firstPrompt == "Write the tests")
  }

  /// Started by a session in a window, the new tab goes right of that session, in its
  /// window, running in the folder asked for, which has no window of its own.
  @Test func startGoesBesideTheSessionCalling() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let elsewhere = try folder()
    let use =
      #"{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"toolu_9","#
      + #""name":"mcp__local-drakar__drakar_start_session","input":{"folder":""#
      + elsewhere.path(percentEncoded: false) + #"","prompt":"Review both listings"}}]}}"#
    let (caller, _) = try await session("s-caller", [use], in: project) {
      StartedSession.isCalling(in: $0.transcript, prompt: "Review both listings")
    }
    let last = project.newSession(agent: .claude)
    project.executableOverride = try fake([Self.initLine("s-child")])

    let id = try await source(open).start(
      StartRequest(
        folder: elsewhere.path(percentEncoded: false), prompt: "Review both listings",
        agent: .claude))

    #expect(id == "s-child")
    let ids = project.sessions.map(\.id)
    let child = try #require(project.sessions.first { $0.sessionID == "s-child" })
    #expect(ids.firstIndex(of: child.id) == ids.firstIndex(of: caller.id).map { $0 + 1 })
    #expect(ids.last == last.id)
    #expect(
      ProjectPath.normalize(child.session.folder) == ProjectPath.normalize(elsewhere))
    #expect(project.selectedID == last.id)
    // Its tab names the session that started it.
    #expect(child.startedBy?.sessionID == "s-caller")
    #expect(child.closeWithLeadID == caller.id)
    // Its row names the project it is listed under and the folder it runs in.
    let rows = await source(open).sessions(includeEnded: false, endedLimit: 1)
    let row = try #require(rows.first { $0.id == "s-child" })
    #expect(row.folder == ProjectPath.normalize(project.folder))
    #expect(row.cwd == ProjectPath.normalize(elsewhere))
  }

  /// A read-only start sets the new session up as a reviewer is, its reads unasked only when
  /// the request says so.
  @Test func startReadOnlyIsAReviewersFooting() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    project.newSession(agent: .claude)
    project.executableOverride = try fake([Self.initLine("s-ro")])

    _ = try await source(open).start(
      StartRequest(
        folder: project.folder.path(percentEncoded: false), prompt: "Look", agent: .claude,
        readOnly: true, readsUnasked: true))

    let started = try #require(project.sessions.first { $0.sessionID == "s-ro" })
    #expect(started.session.readsOnly)
    #expect(started.session.reviewerBypass)
    let row = try #require(
      await source(open).sessions(includeEnded: false, endedLimit: 0).first { $0.id == "s-ro" })
    #expect(row.readOnly)
    #expect(!row.followedOnly)
  }

  /// A runner out of reach, or none by that name: refused before any window or row is made.
  @Test func startUnreachableRunnerLeavesNoRow() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let shown = project.newSession(agent: .claude)
    let settings = RunnerSettings(name: "eva", destination: "eva.local")
    RunnerSettings.write(settings, to: defaults)
    let source = source(open)
    let host = SessionHost(endpoint: .runner(settings), keptIn: defaults)
    defer { host.close() }
    source.runnerHost = { host }

    await #expect(throws: SessionError("eva can't be reached: it isn't connected.")) {
      try await source.start(StartRequest(folder: "~/Projects/x", runner: "Eva", prompt: "Hi"))
    }
    await #expect(throws: SessionError("No runner named ada is set up.")) {
      try await source.start(StartRequest(folder: "/w/x", runner: "ada", prompt: "Hi"))
    }
    #expect(project.sessions.map(\.id) == [shown.id])
    #expect(open.projects.count == 1)
  }

  /// This Mac's folder must be one.
  @Test func startInAMissingFolderRefused() async throws {
    let missing = "/nonexistent-\(UUID().uuidString)"
    await #expect(throws: SessionError("There is no folder at \(missing) on this Mac.")) {
      try await source(OpenSessions()).start(StartRequest(folder: missing, prompt: "Hi"))
    }
  }

  /// Work stopped being allowed while the project's window was opening: refused with the
  /// composer's sentence, and no row is made for a prompt that is never sent.
  @Test func startRefusedWhenWorkStopsWhileTheWindowOpens() async throws {
    /// Never on screen: `MCPWindows` orders the window it opened behind the others.
    final class OffscreenWindow: NSWindow {
      override var isVisible: Bool { false }
      override func orderBack(_ sender: Any?) {}
    }
    let project = Project(folder: try folder())
    project.executableOverride = try fake([Self.initLine("s-late")])
    let open = OpenSessions()
    let window = UUID()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let source = source(open)
    var allowed = true
    source.allowsWork = { allowed }
    source.openWindow = {
      { _ in
        open.register(project, window: window)
        project.workspace.window = OffscreenWindow(
          contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        allowed = false
      }
    }

    await #expect(throws: SessionError(LockedComposerCard.refusal)) {
      try await source.start(
        StartRequest(folder: project.folder.path(percentEncoded: false), prompt: "Hi"))
    }
    #expect(project.sessions.isEmpty)
  }

  // MARK: - Send

  @Test func agentOriginSurvivesQueueAndCodexHistory() throws {
    let id = UUID().uuidString
    defer { ClaudeChoice.defaults.removeObject(forKey: "drakar.promptOrigins." + id) }
    let sender = PromptOrigin(sessionID: "lead", title: "Teams", provider: "Codex")
    var origins = PromptOrigins()
    var transcript = Transcript()
    transcript.queue(.init(uuid: "one", text: "Done"))
    origins.pending["one"] = sender
    origins.refresh(id, transcript: transcript)
    let time = Date()
    transcript.apply(.queue(id: "one", .started), at: time)
    origins.refresh(id, transcript: transcript)
    #expect(origins.pending.isEmpty)
    let live = try #require(transcript.lastPrompt)
    #expect(origins.origin(for: live) == sender)

    var history = Transcript()
    history.apply(.historyMeta(.written(time)))
    history.apply(.prompt(.init(text: "Done"), running: false))
    var reopened = PromptOrigins()
    reopened.refresh(id, transcript: history)
    let first = try #require(history.lastPrompt)
    #expect(reopened.origin(for: first) == sender)
    history.addPrompt("Done")
    let second = try #require(history.lastPrompt)
    #expect(reopened.origin(for: second) == nil)
    var changed = first
    changed.kind = .prompt("Different")
    #expect(reopened.origin(for: changed) == nil)
  }

  @Test func sendQueuesMidTurn() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (item, _) = try await session("s-busy", [], in: project) { $0.status.isRunning }
    #expect(item.session.status.isRunning)

    let outcome = try await source(open).send(to: "s-busy", text: "Next")
    #expect(outcome == .queued)
    #expect(item.session.transcript.queuedPrompts.map(\.text) == ["Next"])
    let queued = try #require(item.session.transcript.queuedPrompts.first)
    #expect(item.session.promptOrigins.pending[queued.uuid] != nil)
  }

  @Test func sendSendsWhenIdle() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (item, stdin) = try await session("s-idle", Self.done, in: project) {
      $0.transcript.turnEnd != nil
    }

    let use =
      #"{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"toolu_9","#
      + #""name":"mcp__local-drakar__drakar_send_message","input":{"session":"s-idle","text":"And the docs"}}]}}"#
    _ = try await session("s-writer", [use], in: project) {
      StartedSession.isSending(in: $0.transcript, to: "s-idle", text: "And the docs")
    }
    let outcome = try await source(open).send(to: "s-idle", text: "And the docs")
    let entry = try #require(item.session.transcript.lastPrompt)
    #expect(item.session.promptOrigins.origin(for: entry)?.sessionID == "s-writer")
    #expect(outcome == .sent)
    #expect(item.session.status.isRunning)
    for _ in 0..<50
    where !((try? String(contentsOf: stdin, encoding: .utf8)) ?? "").contains("And the docs") {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(((try? String(contentsOf: stdin, encoding: .utf8)) ?? "").contains("And the docs"))
  }

  /// A message that launches a session again, in no mode of its own, asks when its sender may
  /// not allow; the mode the session was given is kept, as a running one's is.
  @Test(
    arguments: [
      (nil, true, .ask), (nil, false, nil), (.acceptEdits, true, .acceptEdits),
    ] as [(PermissionMode?, Bool, PermissionMode?)])
  func sendRelaunchesAskingFirst(
    own: PermissionMode?, asksFirst: Bool, expected: PermissionMode?
  ) async throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let (project, open, window) = try window()
      defer {
        project.stopAll()
        open.unregister(window: window)
      }
      let (item, _) = try await session("s-over", Self.done, in: project, mode: nil) {
        $0.transcript.turnEnd != nil
      }
      item.session.stop()
      for _ in 0..<50 where item.session.isProcessRunning {
        try await Task.sleep(for: .milliseconds(100))
      }
      #expect(item.session.modePick == nil)
      if let own { item.session.setMode(own) }

      _ = try await source(open).send(
        to: "s-over", text: "Again", from: .person(asksFirst: asksFirst))
      #expect(item.session.modePick == expected)
    }
  }

  /// A runner's row kept from before its connection dropped is refused with the runner's
  /// reason; no take-back is tried.
  @Test func sendToAnUnreachableRunnerRowRefused() async throws {
    var meta = SessionMeta(
      start: AgentStart(
        folder: URL(filePath: "/w/drakar"), environment: [:], executableOverride: nil,
        allowsBypass: false),
      windowFolder: "/w/drakar", history: .none)
    meta.sessionID = "s-runner"
    meta.owner = ThisMac.name
    let held = HeldProcess(
      id: "h1", meta: try JSONEncoder().encode(meta), running: true, logLength: 0)
    let source = source(OpenSessions())
    source.listHosts = {
      HostListings(
        local: [], runner: .init(id: "r1", name: "eva", held: [held], isConnected: false))
    }

    await #expect(
      throws: SessionError("s-runner is on eva, which can't be reached: it isn't connected.")
    ) {
      try await source.send(to: "s-runner", text: "Hi")
    }
  }

  /// A session this Mac's host keeps with no window ends there, by its host id, and no
  /// window is opened for it; one no host keeps is not ended.
  @Test func endHeldEndsItWhereItIs() async throws {
    var meta = SessionMeta(
      start: AgentStart(
        folder: URL(filePath: "/w/drakar"), environment: [:], executableOverride: nil,
        allowsBypass: false),
      windowFolder: "/w/drakar", history: .none)
    meta.sessionID = "s-held"
    let held = HeldProcess(
      id: "h7", meta: try JSONEncoder().encode(meta), running: true, logLength: 0)
    let open = OpenSessions()
    let source = source(open)
    source.listHosts = { HostListings(local: [held], runner: nil) }
    var terminated: [String] = []
    source.terminateHeld = { hostID, runner in
      #expect(runner == nil)
      terminated.append(hostID)
      return true
    }

    #expect(await source.endHeld("s-held"))
    #expect(terminated == ["h7"])
    #expect(open.projects.isEmpty)
    #expect(await !source.endHeld("s-nowhere"))
    #expect(terminated == ["h7"])
  }

  /// Taking a session into its window refuses what a write to it refuses: here, a runner
  /// that can't be reached.
  @Test func takeIntoWindowRefusesAnUnreachableRunner() async throws {
    var meta = SessionMeta(
      start: AgentStart(
        folder: URL(filePath: "/w/drakar"), environment: [:], executableOverride: nil,
        allowsBypass: false),
      windowFolder: "/w/drakar", history: .none)
    meta.sessionID = "s-runner"
    meta.owner = ThisMac.name
    let held = HeldProcess(
      id: "h1", meta: try JSONEncoder().encode(meta), running: true, logLength: 0)
    let source = source(OpenSessions())
    source.listHosts = {
      HostListings(
        local: [], runner: .init(id: "r1", name: "eva", held: [held], isConnected: false))
    }

    await #expect(
      throws: SessionError("s-runner is on eva, which can't be reached: it isn't connected.")
    ) {
      try await source.takeIntoWindow("s-runner")
    }
  }

  /// The window a background session would be taken back into closes while the write asks
  /// the host for it: refused, rather than reopening the process into a window no one has.
  @Test func sendRefusedWhenTheWindowClosesDuringTakeBack() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let folder = ProjectPath.normalize(project.folder)
    var meta = SessionMeta(
      start: AgentStart(
        folder: project.folder, environment: [:], executableOverride: nil, allowsBypass: false),
      windowFolder: folder, history: .none)
    meta.sessionID = "s-bg"
    let held = HeldProcess(
      id: "h1", meta: try JSONEncoder().encode(meta), running: true, logLength: 0)
    let source = source(open)
    var asked = 0
    source.listHosts = {
      asked += 1
      // The first listing finds the row; the window closes before the second comes back.
      if asked == 2 { open.unregister(window: window) }
      return HostListings(local: [held])
    }

    await #expect(throws: SessionError("The window for \(folder) was closed.")) {
      _ = try await source.send(to: "s-bg", text: "Hi")
    }
    #expect(asked == 2)
    #expect(project.sessions.isEmpty)
  }

  // MARK: - Ended and elsewhere

  /// An ended session is resumed by a message (here, refused only for want of a window to
  /// open), and refused an interrupt or an end; one live in a terminal is only followed. A
  /// refusal names each by its title, its first prompt.
  @Test func endedAndElsewhereSessions() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: "mcp-writes-\(UUID())")
    defer { try? FileManager.default.removeItem(at: home) }
    let account = ClaudeAccount(directory: home.appending(path: ".claude"), isDefault: true)
    let projects = account.directory.appending(path: "projects/-w-drakar")
    let registry = account.directory.appending(path: "sessions")
    try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
    for id in ["s-else", "s-old"] {
      let lines = [
        #"{"type":"user","cwd":"/w/drakar","message":{"role":"user","content":"go"}}"#,
        #"{"type":"assistant","message":{"id":"m-\#(id)","role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"Gone."}]}}"#,
      ]
      try Data(lines.joined(separator: "\n").appending("\n").utf8)
        .write(to: projects.appending(path: "\(id).jsonl"))
    }
    let json =
      #"{"pid":\#(getpid()),"sessionId":"s-else","cwd":"/w/drakar","entrypoint":"cli","status":"busy"}"#
    try Data(json.utf8).write(to: registry.appending(path: "\(getpid()).json"))
    let monitor = SessionMonitor(accounts: [account])
    await monitor.start()
    defer { monitor.stop() }
    for _ in 0..<40 where monitor.liveIDs.isEmpty || monitor.all.count < 2 {
      try await Task.sleep(for: .milliseconds(100))
    }
    let source = source(OpenSessions(), monitor: monitor)

    await #expect(throws: SessionError("go has ended.", hint: "drakar_send_message resumes it.")) {
      try await source.interrupt("s-old")
    }
    await #expect(throws: SessionError("go has ended.", hint: "drakar_send_message resumes it.")) {
      try await source.end("s-old", closingTab: false)
    }
    await #expect(throws: SessionError("Open a Drakar window once, then try again.")) {
      _ = try await source.send(to: "s-old", text: "Again")
    }
    await #expect(throws: SessionError("go runs in a terminal; Drakar only follows it.")) {
      _ = try await source.send(to: "s-else", text: "Hi")
    }
    await #expect(throws: SessionError("go runs in a terminal; Drakar only follows it.")) {
      try await source.end("s-else", closingTab: false)
    }
  }

  // MARK: - Answers, interrupt, end

  @Test func answerPermissionReachesSession() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (item, stdin) = try await session("s-perm", [Self.permission], in: project) {
      !$0.status.pendingPermissions.isEmpty
    }
    let pending = try #require(item.session.status.pendingPermissions.first)

    try await source(open).answer(
      "s-perm", requestID: Self.requestID(pending),
      with: .allow(updatedInput: pending.request.input))

    let lines = try await responses(to: "r1", in: stdin)
    #expect(lines.count == 1)
    #expect(lines.first?.contains(#""behavior":"allow""#) == true)
    #expect(item.session.status.pendingPermissions.isEmpty)
  }

  /// The person, or another call, answered first: the second answer is refused, and only one
  /// reaches the session.
  @Test func answerAlreadyAnswered() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (item, stdin) = try await session("s-twice", [Self.permission], in: project) {
      !$0.status.pendingPermissions.isEmpty
    }
    let pending = try #require(item.session.status.pendingPermissions.first)
    let source = source(open)

    let requestID = Self.requestID(pending)
    try await source.answer(
      "s-twice", requestID: requestID, with: .allow(updatedInput: pending.request.input))
    await #expect(throws: SessionError.noLongerWaiting(requestID.description)) {
      try await source.answer(
        "s-twice", requestID: requestID, with: .deny(message: "No", interrupt: false))
    }

    #expect(try await responses(to: "r1", in: stdin).count == 1)
    try await Task.sleep(for: .milliseconds(200))
    #expect(try await responses(to: "r1", in: stdin).count == 1)
  }

  /// The request waiting under the raw id asks something else than the one the caller read,
  /// as a Codex id reused by a later process does: refused, and nothing reaches the session.
  @Test func answerToAReplacedRequestRefused() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (item, stdin) = try await session("s-reused", [Self.permission], in: project) {
      !$0.status.pendingPermissions.isEmpty
    }
    let pending = try #require(item.session.status.pendingPermissions.first)
    let read = RequestID(
      .permission(
        requestID: pending.requestID,
        request: PermissionRequest(
          toolName: "Bash", input: .object(["command": .string("git push --force")]),
          toolUseID: "toolu_0", kind: .other)))
    #expect(read.raw == "r1")

    await #expect(throws: SessionError.noLongerWaiting(read.description)) {
      try await source(open).answer(
        "s-reused", requestID: read, with: .allow(updatedInput: pending.request.input))
    }
    try await Task.sleep(for: .milliseconds(300))
    let sent = (try? String(contentsOf: stdin, encoding: .utf8)) ?? ""
    #expect(!sent.contains(#""type":"control_response""#))
    #expect(item.session.status.pendingPermissions.count == 1)
  }

  /// With After Replying moving on, the person's reply to the tab shown moves the window on;
  /// an agent's, through the MCP server, leaves the tab shown where it is.
  @Test func anAgentsReplyDoesNotMoveTheWindowOn() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    project.afterReply = .nextInWindow
    let (other, _) = try await session("s-other", UrgencyTests.asking, in: project) {
      $0.transcript.turnEnd != nil
    }
    let (shown, _) = try await session("s-shown", [Self.permission], in: project) {
      !$0.status.pendingPermissions.isEmpty
    }
    project.select(shown)
    #expect(other.urgency == .question)
    let pending = try #require(shown.session.status.pendingPermissions.first)

    try await source(open).answer(
      "s-shown", requestID: Self.requestID(pending),
      with: .allow(updatedInput: pending.request.input))
    try await Task.sleep(for: .milliseconds(200))
    #expect(project.selectedID == shown.id)
  }

  @Test func interruptKeepsTheQueue() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (_, stdin) = try await session("s-stop", [], in: project) { $0.status.isRunning }
    let source = source(open)

    try await source.interrupt("s-stop")

    var sent = ""
    for _ in 0..<50 where !sent.contains(#""subtype":"interrupt""#) {
      try await Task.sleep(for: .milliseconds(100))
      sent = (try? String(contentsOf: stdin, encoding: .utf8)) ?? ""
    }
    let line = sent.split(separator: "\n").first { $0.contains(#""subtype":"interrupt""#) }
    #expect(line != nil)
    #expect(line?.contains("cancel") != true)
  }

  @Test func endKeepsRow() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (item, _) = try await session("s-end", Self.done, in: project) {
      $0.transcript.turnEnd != nil
    }

    try await source(open).end("s-end", closingTab: false)

    #expect(project.sessions.contains { $0 === item })
    #expect(item.session.isProcessRunning == false)
    let row = await source(open).sessions(includeEnded: false, endedLimit: 0)
      .first { $0.id == "s-end" }
    #expect(row?.place == .window)
    #expect(row?.state == .ended)
    await #expect(throws: SessionError("Build it has no turn running.")) {
      try await source(open).interrupt("s-end")
    }
  }

  // MARK: - Reload connectors

  /// An agent asking mid-turn, as one asking for its own session is: the reload waits for
  /// the turn to end, then the session resumes in a new process and is told why, and a
  /// second ask within the minute is refused.
  @Test func reloadMidTurnWaitsForTheTurnThenCarriesOn() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    // The first launch ends its turn a moment after starting; the resumed one only listens.
    let fake = try folder().appending(path: "claude")
    let done = Self.done.map { "echo '\($0)'" }.joined(separator: "; ")
    let script = """
      #!/bin/sh
      echo x >> "$0.launches"
      echo '\(Self.initLine("s-reload"))'
      if [ ! -f "$0.held" ]; then touch "$0.held"; (sleep 2; \(done)) & fi
      cat >> "$0.stdin"

      """
    try Data(script.utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    let item = project.newSession(agent: .claude)
    item.session.executableOverride = fake
    item.session.send("Install the server")
    for _ in 0..<100 where item.sessionID == nil || !item.session.status.isRunning {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(item.session.status.isRunning)

    let outcome = try await source(open).reloadConnectors("s-reload", message: nil)
    #expect(outcome == .afterTurn)
    #expect(item.session.reloadAfterTurn != nil)

    let launches = URL(filePath: fake.path + ".launches")
    let stdin = URL(filePath: fake.path + ".stdin")
    func read(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    for _ in 0..<100 where !read(stdin).contains("reloaded this session's connectors") {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(read(launches).split(separator: "\n").count == 2)
    #expect(read(stdin).contains("reloaded this session's connectors"))
    #expect(item.session.reloadAfterTurn == nil)

    await #expect(throws: SessionError.self) {
      try await source(open).reloadConnectors("s-reload", message: nil)
    }
  }

  /// Between turns the reload is made at once, and nothing is sent unless asked.
  @Test func reloadBetweenTurnsIsMadeNow() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (item, stdin) = try await session("s-idle-reload", Self.done, in: project) {
      $0.transcript.turnEnd != nil
    }
    let outcome = try await source(open).reloadConnectors("s-idle-reload", message: nil)
    #expect(outcome == .reloaded)
    #expect(item.session.isProcessRunning)
    #expect(item.session.status.isRunning == false)
    let sent = ((try? String(contentsOf: stdin, encoding: .utf8)) ?? "")
    #expect(!sent.contains("reloaded this session's connectors"))
  }

  /// With `closingTab` the row goes too, as Close Tab takes it, and ⇧⌘T can bring it back.
  @Test func endClosingTabClosesIt() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (item, _) = try await session("s-close", Self.done, in: project) {
      $0.transcript.turnEnd != nil
    }

    try await source(open).end("s-close", closingTab: true)

    #expect(!project.sessions.contains { $0 === item })
    #expect(item.session.isProcessRunning == false)
    #expect(project.closedTabs.map(\.sessionID) == ["s-close"])
  }

  /// A tab holding a message the person typed is not closed from here, nor its session
  /// ended: the call is refused whole.
  @Test func endClosingTabRefusedOverADraft() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (item, _) = try await session("s-draft", Self.done, in: project) {
      $0.transcript.turnEnd != nil
    }
    item.draft = "Half a thought"

    await #expect(
      throws: SessionError(
        "Build it has a message typed and not sent in its tab: close it in Drakar, or end it "
          + "without close_tab.")
    ) {
      try await source(open).end("s-draft", closingTab: true)
    }
    #expect(project.sessions.contains { $0 === item })
    #expect(item.session.isProcessRunning)
  }

  /// A message the person queued behind the turn goes back to the composer as the process
  /// ends: closing the tab would lose it.
  @Test func endClosingTabRefusedOverAQueuedMessage() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (item, _) = try await session("s-queued", Self.done, in: project) {
      $0.transcript.turnEnd != nil
    }
    item.session.send("first")
    item.session.send("second")
    #expect(item.session.transcript.queuedPrompts.map(\.text) == ["second"])

    await #expect(throws: SessionError.self) {
      try await source(open).end("s-queued", closingTab: true)
    }
    #expect(project.sessions.contains { $0 === item })
    #expect(item.session.isProcessRunning)
    try await source(open).end("s-queued", closingTab: false)
    #expect(item.draft == "second")
  }

  // MARK: - Drakar for iPhone: stop, start mode, row fields, changes, follow

  /// Stop is the Stop button's: the turn ends and what was queued goes with it.
  @Test func stopDropsTheQueue() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (_, stdin) = try await session("s-halt", [], in: project) { $0.status.isRunning }

    try await source(open).stop("s-halt")

    var sent = ""
    for _ in 0..<50 where !sent.contains(#""subtype":"interrupt""#) {
      try await Task.sleep(for: .milliseconds(100))
      sent = (try? String(contentsOf: stdin, encoding: .utf8)) ?? ""
    }
    let line = sent.split(separator: "\n").first { $0.contains(#""subtype":"interrupt""#) }
    #expect(line?.contains("cancel") == true)
  }

  /// A start mode is set as the composer's mode picker sets it, before the first prompt.
  @Test func startInPlanMode() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    // A stand-in that keeps the arguments it was started with beside itself.
    let fake = try folder().appending(path: "claude")
    let script =
      "#!/bin/sh\necho \"$@\" > \"$0.args\"\necho '\(Self.initLine("s-plan"))'\ncat > /dev/null\n"
    try Data(script.utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    project.executableOverride = fake

    _ = try await source(open).start(
      StartRequest(
        folder: project.folder.path(percentEncoded: false), prompt: "Plan it", agent: .claude,
        mode: .plan))

    let arguments = try String(
      contentsOf: fake.appendingPathExtension("args"), encoding: .utf8)
    #expect(arguments.contains("--permission-mode plan"))
  }

  /// A start that must not act unasked goes in Ask when Settings' default, or none at all
  /// (Claude Code's own settings then decide), would let it; a default that asks is kept.
  @Test(arguments: [
    ("acceptEdits", true, "default"), ("bypassPermissions", true, "default"),
    ("", true, "default"), ("plan", true, "plan"), ("acceptEdits", false, "acceptEdits"),
  ])
  func startAskingFirst(stored: String, asksFirst: Bool, expected: String) async throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      ClaudeChoice.defaults.set(stored, forKey: PreferenceKey.defaultMode)
      let (project, open, window) = try window()
      defer {
        project.stopAll()
        open.unregister(window: window)
      }
      let fake = try folder().appending(path: "claude")
      let script =
        "#!/bin/sh\necho \"$@\" > \"$0.args\"\necho '\(Self.initLine("s-ask"))'\ncat > /dev/null\n"
      try Data(script.utf8).write(to: fake)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
      project.executableOverride = fake

      _ = try await source(open).start(
        StartRequest(
          folder: project.folder.path(percentEncoded: false), prompt: "Go", agent: .claude,
          author: .person(asksFirst: asksFirst)))

      let arguments = try String(
        contentsOf: fake.appendingPathExtension("args"), encoding: .utf8)
      #expect(arguments.contains("--permission-mode \(expected)"))
    }
  }

  // MARK: - The phone's side of teams

  private func source(_ open: OpenSessions, teams: TeamStore) -> SessionMCPSource {
    let source = SessionMCPSource(
      defaults: defaults, openSessions: open, monitor: SessionMonitor(),
      accountStore: AccountStore(), teamStore: teams)
    source.listHosts = { HostListings() }
    source.runnerHost = { nil }
    source.openWindow = { nil }
    return source
  }

  /// `lead`'s worker, as `drakar_delegate` leaves one.
  private func worker(
    _ id: String, of lead: ProjectSession, team: AgentTeam, in project: Project
  ) async throws -> ProjectSession {
    let (worker, _) = try await session(id, Self.done, in: project) {
      $0.transcript.turnEnd == .completed
    }
    worker.startedBy = StartedBy(sessionID: try #require(lead.sessionID), title: nil)
    worker.teamLeadTab = lead.memberID
    worker.delegatedTeam = team.id
    worker.workerRole = "review"
    worker.closeWithLeadID = lead.id
    return worker
  }

  /// What the person writes on their phone is theirs: their lead hears of its team as from
  /// the composer, and nothing calls it another session's message.
  @Test func thePersonsPromptFromThePhoneCarriesTheirTeam() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (teams, team) = delegationTeam()
    let source = source(open, teams: teams)
    let (lead, stdin) = try await session("s-phone-lead", Self.done, in: project) {
      $0.transcript.turnEnd == .completed
    }
    func sent(_ text: String) async throws -> String {
      for _ in 0..<50 {
        let lines = ((try? String(contentsOf: stdin, encoding: .utf8)) ?? "").split(separator: "\n")
        if let line = lines.first(where: { $0.contains(text) }) { return String(line) }
        try await Task.sleep(for: .milliseconds(100))
      }
      Issue.record("\(text) did not reach the stand-in")
      return ""
    }

    try source.setTeam(team.id, of: "s-phone-lead")
    #expect(lead.teamID == team.id)
    _ = try await source.send(
      to: "s-phone-lead", text: "From my phone", from: .person(asksFirst: true))
    #expect(try await sent("From my phone").contains("Drakar team change"))
    #expect(lead.lastPromptTeam == team)

    // The lead's worker, written to by the person, is no longer its lead's to close; by an
    // agent, it is.
    let child = try await worker("s-phone-worker", of: lead, team: team, in: project)
    _ = try await source.send(to: "s-phone-worker", text: "An agent's", from: .agent)
    #expect(child.closeWithLeadID == lead.id)
    let other = try await worker("s-phone-other", of: lead, team: team, in: project)
    _ = try await source.send(
      to: "s-phone-other", text: "The person's", from: .person(asksFirst: true))
    #expect(other.closeWithLeadID == nil)
  }

  /// A reply written on the phone reaches the ask it was written to, or nothing.
  @Test func aReplyToAnAskTheSessionMovedOnFromIsRefused() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (item, stdin) = try await session(
      "s-asks",
      [
        #"{"type":"assistant","message":{"id":"m-ask","content":[{"type":"text","text":"Built. Want me to commit it?"}]}}"#,
        #"{"type":"result","subtype":"success","is_error":false,"result":"Built."}"#,
      ], in: project
    ) { $0.transcript.turnEnd == .completed }
    let source = source(open)
    let ask = try #require(await source.attention().first { $0.session.id == "s-asks" })
    let askID = try #require(ask.askID)
    let phone = PromptAuthor.person(asksFirst: false)

    await #expect(throws: SessionError.self) {
      try await source.send(to: "s-asks", text: "To another", from: phone, answering: "m-old")
    }
    // Dismissed at the Mac, it can still be answered.
    item.dismissAsk()
    #expect(item.closingAskID == nil)
    #expect(
      try await source.send(to: "s-asks", text: "Yes", from: phone, answering: askID) == .sent)
    // Answered: the session is at something else.
    await #expect(throws: SessionError.self) {
      try await source.send(to: "s-asks", text: "Yes again", from: phone, answering: askID)
    }
    // A message of its own goes whatever the session is at.
    #expect(
      try await source.send(to: "s-asks", text: "And the docs", from: phone, answering: nil)
        == .queued)
    for _ in 0..<50 {
      if ((try? String(contentsOf: stdin, encoding: .utf8)) ?? "").contains("Yes") { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    let sent = try String(contentsOf: stdin, encoding: .utf8)
    #expect(!sent.contains("To another"))
    #expect(!sent.contains("Yes again"))
  }

  /// A background task's report runs a turn the person did not start: what the one before
  /// asked still waits for them, and their reply is queued behind it, once.
  @Test func aReplyToAnAskGoesDuringABackgroundTasksTurn() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (item, _) = try await session(
      "s-report",
      [
        #"{"type":"assistant","message":{"id":"m-ask","content":[{"type":"text","text":"Built. Want me to commit it?"}]}}"#,
        #"{"type":"result","subtype":"success","is_error":false,"result":"Built."}"#,
        #"{"type":"user","message":{"role":"user","content":"<task-notification>\n<task-id>b1</task-id>\n<status>completed</status>\n<summary>CI passed</summary>\n</task-notification>"}}"#,
        Self.initLine("s-report"),
      ], in: project
    ) { $0.status.isRunning && !$0.status.closingTextsBeforeTurn.isEmpty }
    #expect(item.closingAskID == nil)
    let source = source(open)
    let phone = PromptAuthor.person(asksFirst: false)
    #expect(
      try await source.send(to: "s-report", text: "Yes", from: phone, answering: "m-ask")
        == .queued)
    await #expect(throws: SessionError.self) {
      try await source.send(to: "s-report", text: "Yes again", from: phone, answering: "m-ask")
    }
  }

  @Test func aStartFromThePhoneLeadsItsTeam() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (teams, team) = delegationTeam()
    let source = source(open, teams: teams)
    project.executableOverride = try fake([Self.initLine("s-phone-start")])
    let folder = project.folder.path(percentEncoded: false)
    let id = try await source.start(
      StartRequest(
        folder: folder, prompt: "Go", agent: .claude, author: .person(asksFirst: true),
        team: team.id))
    let item = try #require(project.sessions.first { $0.sessionID == id })
    #expect(item.teamID == team.id)
    #expect(item.lastPromptTeam == team)

    let before = project.sessions.count
    await #expect(throws: SessionError(RemoteTeams.changed)) {
      try await source.start(
        StartRequest(
          folder: folder, prompt: "Go", agent: .claude, author: .person(asksFirst: true),
          team: UUID()))
    }
    #expect(project.sessions.count == before)
  }

  /// A phone that may not answer permission prompts writes to a lead whose team changes files:
  /// the workers it then starts ask, though Settings' default would not, until the person's
  /// own next prompt here.
  @Test func aRestrictedPhonesLeadStartsWorkersThatAsk() async throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      ClaudeChoice.defaults.set("acceptEdits", forKey: PreferenceKey.defaultMode)
      let (project, open, window) = try window()
      defer {
        project.stopAll()
        open.unregister(window: window)
      }
      let (teams, team) = delegationTeam()
      let source = source(open, teams: teams)
      let lead = project.newSession(agent: .claude)
      lead.teamID = team.id
      let token = lead.id.uuidString
      let use =
        #"{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"toolu_write","#
        + #""name":"mcp__drakar__drakar_delegate","input":{"lead":"\#(token)","role":"implementation","prompt":"Fix it"}}]}}"#
      lead.session.executableOverride = try fake([Self.initLine("s-restricted"), use])
      project.fromPhone(asksFirst: true) { lead.session.send("Fix it") }
      #expect(lead.startsAskFirst)
      for _ in 0..<100 where lead.sessionID == nil { try await Task.sleep(for: .milliseconds(50)) }

      project.executableOverride = try fake([Self.initLine("s-restricted-worker")])
      let id = try await source.delegate(
        lead: token, role: "implementation", prompt: "Fix it", readsUnasked: false)
      let worker = try #require(project.sessions.first { $0.sessionID == id })
      #expect(!worker.session.readsOnly)
      #expect(worker.session.modePick == .ask)
      #expect(worker.startsAskFirst)

      // Queued behind that turn, the person's prompt here leaves it as it is; the next clears it.
      let (other, _) = try await session("s-restricted-idle", Self.done, in: project) {
        $0.transcript.turnEnd == .completed
      }
      project.fromPhone(asksFirst: true) { other.session.send("Go on") }
      #expect(other.startsAskFirst)
      other.session.send("And then this")
      #expect(other.startsAskFirst)
      let (idle, _) = try await session("s-restricted-done", Self.done, in: project) {
        $0.transcript.turnEnd == .completed
      }
      idle.startsAskFirst = true
      project.fromPhone(asksFirst: false) { idle.session.send("Go on") }
      #expect(!idle.startsAskFirst)
    }
  }

  @Test func theTeamThePhoneShowsIsTheInboxs() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let (teams, team) = delegationTeam()
    let source = source(open, teams: teams)
    let (lead, _) = try await session("s-inbox-lead", Self.done, in: project) {
      $0.transcript.turnEnd == .completed
    }
    let solo = try #require(source.teamMark(of: lead, in: project))
    #expect(solo.name == nil && solo.workers == 0 && solo.waiting == 0)

    try source.setTeam(team.id, of: "s-inbox-lead")
    let child = try await worker("s-inbox-worker", of: lead, team: team, in: project)
    #expect(source.teamMark(of: child, in: project) == nil)
    let led = try #require(source.teamMark(of: lead, in: project))
    #expect(led.name == team.name && led.workers == 1 && led.waiting == 0)
    #expect(led.revision != solo.revision)
    // Asked again with nothing moved, it is the same: the phone does not ask for the team.
    #expect(source.teamMark(of: lead, in: project) == led)

    func ask(_ text: String) throws -> UUID {
      try lead.teamActivity.post(
        sender: child, targets: [lead], kind: "question", text: text, replyTo: nil)
    }
    let first = try ask("Which API?")
    let asked = try #require(source.teamMark(of: lead, in: project))
    #expect(asked.waiting == 1 && asked.revision != led.revision)
    var shown = try source.team(of: "s-inbox-lead")
    #expect(shown.teamID == team.id.uuidString)
    #expect(shown.members.map(\.sessionID) == ["s-inbox-worker"])
    #expect(shown.members.first?.role == "review")
    #expect(shown.waiting.map(\.id) == [first.uuidString])
    #expect(shown.waiting.first?.senderID == child.memberID.uuidString)
    #expect(shown.waiting.first?.recipients == "Lead")

    // Solo from its next prompt on, its worker is still there to be read and answered.
    try source.setTeam(nil, of: "s-inbox-lead")
    lead.needsSoloNotice = false
    lead.lastPromptTeam = nil
    #expect(source.teamMark(of: lead, in: project)?.workers == 1)
    try source.setTeam(team.id, of: "s-inbox-lead")

    try source.answerNote(first, with: "The new one", in: "s-inbox-lead")
    #expect(child.teamInbox.read(after: 0).contains("The new one"))
    let second = try ask("Which test?")
    try source.dismissNote(second, in: "s-inbox-lead")
    #expect(lead.teamActivity.pending.isEmpty)
    shown = try source.team(of: "s-inbox-lead")
    #expect(shown.waiting.isEmpty)
    #expect(shown.recent.map(\.outcome) == [.answered, nil, .dismissed])

    // Settled meanwhile: neither is taken twice.
    #expect(throws: SessionError.self) {
      try source.answerNote(first, with: "Again", in: "s-inbox-lead")
    }
    #expect(throws: SessionError(RemoteTeams.settled)) {
      try source.dismissNote(second, in: "s-inbox-lead")
    }
    #expect(throws: SessionError(RemoteTeams.settled)) {
      try source.answerNote(UUID(), with: "What?", in: "s-inbox-lead")
    }

    try source.postNote("Use v2", to: child.memberID, in: "s-inbox-lead")
    #expect(child.teamInbox.read(after: 0).contains("Use v2"))
    #expect(throws: SessionError.self) { try source.team(of: "s-inbox-worker") }
    #expect(throws: SessionError(RemoteTeams.changed)) {
      try source.setTeam(UUID(), of: "s-inbox-lead")
    }
    #expect(lead.teamID == team.id)
  }

  /// A mode the agent does not offer here is refused, and the row made for it goes.
  @Test func startInAModeNotOfferedLeavesNoRow() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let shown = project.newSession(agent: .claude)
    shown.draft = "Keep me"
    let before = project.sessions.count

    await #expect(throws: SessionError.self) {
      // Auto needs a model that takes it, which a session not started yet has not reported.
      _ = try await source(open).start(
        StartRequest(
          folder: project.folder.path(percentEncoded: false), prompt: "Go", agent: .claude,
          mode: .auto))
    }
    #expect(project.sessions.count == before)
  }

  /// A Codex model named by a part several models share, or by none, is refused with the
  /// list before anything starts, and the row made for it goes.
  @Test func startWithAModelCodexLacksLeavesNoRow() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    ModelCatalog.shared.recordCodex([
      ModelOption(value: "gpt-6.2-astra", displayName: "GPT-6.2-Astra"),
      ModelOption(value: "gpt-6-astra", displayName: "GPT-6-Astra"),
    ])
    let before = project.sessions.count
    for name in ["astra", "sol"] {
      let error = await #expect(throws: SessionError.self) {
        _ = try await source(open).start(
          StartRequest(
            folder: project.folder.path(percentEncoded: false), prompt: "Go", agent: .codex,
            model: name))
      }
      #expect(error?.message.contains("gpt-6.2-astra, gpt-6-astra") == true)
    }
    #expect(project.sessions.count == before)
  }

  /// A window's row carries the conversation's cost and the agent's last line.
  @Test func aRowCarriesCostAndLastLine() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    // One line of text: the stand-in's `echo` would turn a `\n` in its JSON into a newline.
    let lines = [
      #"{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"All green, details follow."}]}}"#,
      #"{"type":"result","subtype":"success","is_error":false,"result":"All green.","total_cost_usd":0.42}"#,
    ]
    _ = try await session("s-cost", lines, in: project) { $0.status.costUSD != nil }

    // The transcript a window shows is published on a beat: read the row once it has it.
    let source = source(open)
    var found: SessionRow?
    for _ in 0..<50 {
      found = await source.sessions(includeEnded: false, endedLimit: 0).first { $0.id == "s-cost" }
      if found?.lastLine != nil { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    let row = try #require(found)
    #expect(row.costUSD == 0.42)
    #expect(row.lastLine == "All green, details follow.")
  }

  /// `changes()` tells of a session's turn moving, once its burst settles.
  @Test func changesTellOfATurn() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let source = source(open)
    let changes = source.changes()
    // The stream reads now; a session started after it is a change.
    try await Task.sleep(for: .milliseconds(100))
    _ = try await session("s-moves", Self.done, in: project)

    let told = await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        for await _ in changes { return true }
        return false
      }
      group.addTask {
        try? await Task.sleep(for: .seconds(10))
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
    #expect(told)
  }

  /// `follow` gives the transcript now, then again as the turn writes more.
  @Test func followGivesTheTranscriptAsItGrows() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    // Says its init, waits, then answers: the answer lands after the follow began.
    let item = project.newSession(agent: .claude)
    let fake = try folder().appending(path: "claude")
    let script =
      "#!/bin/sh\necho '\(Self.initLine("s-grows"))'\nsleep 1\n"
      + Self.done.map { "echo '\($0)'" }.joined(separator: "\n") + "\ncat > /dev/null\n"
    try Data(script.utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    item.session.executableOverride = fake
    item.session.send("Build it")
    for _ in 0..<100 where item.sessionID == nil { try await Task.sleep(for: .milliseconds(20)) }

    var seen: [Int] = []
    var said = false
    for try await transcript in source(open).follow("s-grows") {
      seen.append(transcript.entries.count)
      if transcript.entries.contains(where: { $0.kind == .text("Done.") }) {
        said = true
        break
      }
      if seen.count > 20 { break }
    }
    #expect(said)
    #expect(seen.count >= 2)
  }

  /// A session whose pane is out of sight draws nothing (`displayedTranscript` stays as it
  /// was), and is followed all the same: a phone reads it while nobody looks at the Mac.
  @Test func followGivesATranscriptOutOfSight() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let item = project.newSession(agent: .claude)
    item.session.setComposerOnScreen(false)
    let fake = try folder().appending(path: "claude")
    let script =
      "#!/bin/sh\necho '\(Self.initLine("s-hidden"))'\nsleep 1\n"
      + Self.done.map { "echo '\($0)'" }.joined(separator: "\n") + "\ncat > /dev/null\n"
    try Data(script.utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    item.session.executableOverride = fake
    item.session.send("Build it")
    for _ in 0..<100 where item.sessionID == nil { try await Task.sleep(for: .milliseconds(20)) }

    // Bounded by the clock: a follow that stays on the drawn copy says nothing more.
    let transcripts = source(open).follow("s-hidden")
    let reading = Task<Bool, Error> {
      for try await transcript in transcripts
      where transcript.entries.contains(where: { $0.kind == .text("Done.") }) {
        return true
      }
      return false
    }
    let limit = Task<Void, Never> {
      try? await Task.sleep(for: .seconds(15))
      reading.cancel()
    }
    let said = try await reading.value
    limit.cancel()
    #expect(said)
    #expect(item.session.displayedTranscript.entries.isEmpty)
    #expect(source(open).windowRow(item, in: project, summary: nil).lastLine == "Done.")
  }

  /// `follow` refuses what `transcript(of:)` refuses.
  @Test func followAnUnknownSessionThrows() async throws {
    let (_, open, window) = try window()
    defer { open.unregister(window: window) }
    await #expect(throws: SessionError.self) {
      for try await _ in source(open).follow("s-nobody") {}
    }
  }
}

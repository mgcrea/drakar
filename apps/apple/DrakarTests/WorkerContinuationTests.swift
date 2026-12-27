import DrakarKit
import DrakarMCP
import Foundation
import Testing

@testable import Drakar

/// A team's worker its usage limit stops, going on while its lead works: with its role's next
/// choice in the same tab, or on another account. Both agents are one stand-in `claude`, whose
/// Opus has run out and whose Sonnet has not.
@MainActor
@Suite("Limited workers go on", .serialized)
struct WorkerContinuationTests {
  private let folder: URL
  private let defaults: UserDefaults

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-continue-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defaults = UserDefaults(suiteName: ScratchDefaults.name())!
  }

  /// 2100-01-01: a reset that is always ahead.
  private static let reset = 4_102_444_800

  private static func initLine(_ id: String) -> String {
    #"{"type":"system","subtype":"init","cwd":"/tmp","session_id":"\#(id)","model":"m","permissionMode":"default"}"#
  }

  private static let edited = [
    #"{"type":"assistant","message":{"id":"m-0","content":[{"type":"tool_use","id":"toolu_1","name":"Write","input":{"file_path":"/tmp/half.swift","content":"let a"}}]},"parent_tool_use_id":null,"session_id":"s-opus"}"#,
    #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"ok"}]},"parent_tool_use_id":null,"session_id":"s-opus"}"#,
  ]

  private static let refused = [
    #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"seven_day_opus","resetsAt":\#(reset)},"session_id":"s-opus"}"#,
    #"{"type":"assistant","error":"rate_limit","message":{"id":"m-1","type":"message","role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"You have hit your Opus limit"}],"stop_reason":"stop_sequence","usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}},"parent_tool_use_id":null,"session_id":"s-opus"}"#,
    #"{"type":"result","subtype":"success","is_error":true,"result":"You have hit your Opus limit","session_id":"s-opus"}"#,
  ]

  private static func answered(_ id: String) -> [String] {
    [
      #"{"type":"assistant","message":{"id":"m-2","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"Done by \#(id)."}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":3,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}},"parent_tool_use_id":null,"session_id":"\#(id)"}"#,
      #"{"type":"result","subtype":"success","is_error":false,"result":"Done","session_id":"\#(id)"}"#,
    ]
  }

  private func script(_ name: String, _ body: String) throws -> URL {
    let script = folder.appending(path: name)
    let prompt =
      #"prompt() { while read -r line; do case "$line" in *'"type":"user"'*) return;; esac; done; }"#
    try Data("#!/bin/sh\n\(prompt)\n\(body)\ncat > /dev/null\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script
  }

  private func say(_ lines: [String]) -> String {
    lines.map { "printf '%s\\n' '\($0)'" }.joined(separator: "\n")
  }

  /// Opus is refused its first prompt, once it has edited a file, and answers in a new process.
  private func worker() throws -> URL {
    try script(
      "claude",
      """
      case "$*" in
      *sonnet*)
      \(say([Self.initLine("s-sonnet")]))
      prompt
      \(say(Self.answered("s-sonnet")))
      ;;
      *)
      \(say([Self.initLine("s-opus")]))
      prompt
      if [ -f "$0.refused" ]; then
      \(say(Self.answered("s-opus")))
      else
      touch "$0.refused"
      \(say(Self.edited + Self.refused))
      fi
      ;;
      esac
      """)
  }

  private func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(100)) }
  }

  @MainActor private struct Team {
    let project: Project
    let open: OpenSessions
    let window: UUID
    let lead: ProjectSession
    let worker: ProjectSession
    let source: SessionMCPSource

    func close() {
      project.stopAll()
      open.unregister(window: window)
    }

    /// The worker's tab, whoever holds it now.
    var tab: ProjectSession? { project.sessions.first { $0.memberID == worker.memberID } }
  }

  /// A lead mid-turn and its worker on `claude/opus`, not prompted yet.
  private func team(
    role: String = "review", others: [String] = ["sonnet"], continues: Bool = true,
    automatic: Bool = false, store: AccountStore = AccountStore(), account: ClaudeAccount? = nil
  ) async throws -> Team {
    _ = await AgentSession.environment.value
    let teams = TeamStore(defaults: defaults)
    var preset = AgentTeam()
    let choices = TeamWorker(
      agent: .claude, model: "opus",
      fallbacks: others.map { TeamWorker(agent: .claude, model: $0) })
    preset.review = choices
    preset.implementation = choices
    preset.continuesLimited = continues
    teams.teams = [preset]
    let project = Project(folder: folder, teamStore: teams)
    let open = OpenSessions()
    let window = UUID()
    open.register(project, window: window)
    project.openSessions = open
    project.moveLinks = defaults
    project.workerRouter = { [defaults] folder in
      WorkerRouter(
        folder: folder, store: store, defaults: defaults, windows: open, automatic: automatic,
        modelRefusal: { _ in nil })
    }
    let source = SessionMCPSource(
      defaults: defaults, openSessions: open, monitor: SessionMonitor(), accountStore: store,
      teamStore: teams)
    source.listHosts = { HostListings() }
    source.runnerHost = { nil }

    let lead = project.newSession(agent: .claude, leadsDefaultTeam: false)
    lead.teamID = preset.id
    lead.session.executableOverride = try script("lead", say([Self.initLine("s-lead")]))
    lead.session.send("Lead this")
    try await eventually { lead.sessionID != nil }

    project.executableOverride = try self.worker()
    let worker = project.newSession(
      agent: .claude, account: account, select: false, leadsDefaultTeam: false)
    worker.workerRole = role
    worker.workerChoice = "claude/opus"
    worker.teamLeadTab = lead.memberID
    worker.delegatedTeam = preset.id
    worker.workerCleanup = .afterReview
    worker.cleanupLeadID = lead.memberID
    worker.closeWithLeadID = lead.memberID
    worker.startedBy = StartedBy(sessionID: "s-lead", title: nil)
    if role == "review" { worker.session.startsReadOnly(readsUnasked: true) }
    worker.session.setModel("opus")
    return Team(
      project: project, open: open, window: window, lead: lead, worker: worker, source: source)
  }

  private func prompts(_ item: ProjectSession) -> [String] {
    item.session.transcript.entries.compactMap {
      if case .prompt(let text) = $0.kind { text } else { nil }
    }
  }

  @Test func aReviewStartsAgainWithTheNextChoice() async throws {
    let team = try await team()
    defer { team.close() }
    let panel = ReviewPanel(
      lead: "s-lead", prompt: "Review it", choices: ["claude/opus", "codex/default"],
      directory: folder.appending(path: "panels"))
    team.worker.panelSeat = (panel, 0)
    // The other seat, so that the panel rules are met: Codex is on it, Claude is not.
    panel.workers[1].session = "s-codex"
    team.project.forAgent { team.worker.session.send("Review the diff") }
    try await eventually { team.tab !== team.worker && team.tab?.session.status.turnEnd != nil }

    let next = try #require(team.tab)
    #expect(next !== team.worker)
    #expect(next.sessionID == "s-sonnet")
    #expect(next.session.readsOnly)
    #expect(next.session.reviewerBypass)
    #expect(next.session.modelPick == "sonnet")
    #expect(next.workerChoice == "claude/sonnet")
    #expect(next.startedBy?.sessionID == "s-lead")
    #expect(next.cleanupLeadID == team.lead.memberID)
    #expect(next.closeWithLeadID == team.lead.memberID)
    #expect(prompts(next) == ["Review the diff"])
    #expect(!next.isContinuing)
    #expect(next.continuation.replaced == ["s-opus"])
    #expect(next.continuation.steps.count == 1)
    #expect(team.project.sessions.count == 2)

    // The panel has the review of the one who did it.
    #expect(panel.workers[0].ranAs == "claude/sonnet")
    #expect(panel.workers[0].session == "s-sonnet")
    #expect(panel.workers[0].reply == "Done by s-sonnet.")
    #expect(panel.workers[0].error == nil)

    // The lead is told, and its old id still finds the worker.
    #expect(team.lead.teamActivity.notes.last?.senderName == "Drakar")
    #expect(team.lead.teamInbox.read(after: 0).contains("update from Drakar about review"))
    #expect(team.open.locate("s-opus")?.1 === next)
    #expect(await team.source.successor(of: "s-opus") == "s-sonnet")
    let row = try #require(
      await team.source.sessions(includeEnded: false, endedLimit: 0).first { $0.id == "s-sonnet" })
    #expect(row.replaces == ["s-opus"])
    #expect(row.continued == next.continuation.steps)
    #expect(row.notContinued == nil)
    // Reviewed under the id the lead was given, it goes as any other.
    try await team.source.endReviewedWorker("s-opus")
    #expect(team.project.sessions.count == 1)
  }

  @Test func aWritersEditsAreHandedOver() async throws {
    let team = try await team(role: "implementation")
    defer { team.close() }
    team.project.forAgent { team.worker.session.send("Write it") }
    try await eventually { team.tab !== team.worker && team.tab?.session.status.turnEnd != nil }

    let next = try #require(team.tab)
    #expect(next !== team.worker)
    #expect(!next.session.readsOnly)
    let prompt = try #require(prompts(next).first)
    #expect(prompt.contains("/tmp/half.swift"))
    #expect(prompt.contains("a file may be half edited"))
    #expect(prompt.contains("You are the implementation worker."))
    #expect(prompt.contains(team.worker.memberID.uuidString))
    let attached = next.session.transcript.entries.first { !$0.attachments.isEmpty }?.attachments
    #expect(attached?.map(\.name) == [TranscriptHandover.documentName])
    #expect(next.continuation.steps.first?.contains("Review the whole diff") == true)
    #expect(next.earlier.count == 1)
  }

  /// Mid-switch, whoever waits on the worker goes on waiting.
  @Test func aWorkerBetweenTwoAgentsReadsAsWorking() async throws {
    let team = try await team()
    defer { team.close() }
    team.worker.continuation.phase = .switching
    team.worker.continuation.replaced = ["s-before"]
    let row = try #require(
      await team.source.sessions(includeEnded: false, endedLimit: 0).first { $0.id == "s-before" })
    #expect(row.state == .working)
    #expect(row.replaces.isEmpty)
    #expect(await team.source.successor(of: "s-before") == nil)
  }

  /// A worker on an account Opus has run out on, beside another with room. `isMovable`: its
  /// conversation is on disk, which a move needs.
  private func teamOnTwoAccounts(isMovable: Bool = true) async throws -> (
    team: Team, other: ClaudeAccount
  ) {
    let other = ClaudeAccount(
      directory: folder.appending(path: "other", directoryHint: .isDirectory), isDefault: false)
    let own = ClaudeAccount(
      directory: folder.appending(path: "own", directoryHint: .isDirectory), isDefault: false)
    let store = AccountStore(
      discover: { (accounts: [own, other], shell: own) },
      discoverCodexHome: { URL(filePath: "/nonexistent/.codex") },
      discoverGrokHome: { URL(filePath: "/nonexistent/.grok") }, probeAgy: { nil },
      probeGrok: { nil })
    await store.start()
    for account in [own, other] {
      defaults.set(true, forKey: "drakar.routing.enabled.\(account.key)")
      let week = Int(Date.now.timeIntervalSince1970) + 86_400
      store.record(
        try JSONValue.parse(
          Data(
            #"{"status":"allowed","rateLimitType":"seven_day","resetsAt":\#(week),"unifiedWindows":{"five_hour":{"utilization":0.1,"resetsAt":\#(week)},"seven_day":{"utilization":0.1,"resetsAt":\#(week)}}}"#
              .utf8)), for: account)
    }
    let team = try await team(automatic: true, store: store, account: own)
    guard isMovable else { return (team, other) }
    // Its conversation, in the account that ran out.
    let history = own.directory.appending(path: "projects/-tmp", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
    try Data(#"{"type":"user","message":{"role":"user","content":"one"}}"#.appending("\n").utf8)
      .write(to: history.appending(path: "s-opus.jsonl"))
    team.worker.session.accounts = { [own] }
    return (team, other)
  }

  @Test func theSameSessionGoesOnOnAnotherAccount() async throws {
    let (team, other) = try await teamOnTwoAccounts()
    defer { team.close() }
    var moves: [ClaudeAccount] = []
    team.project.moveWorker = { _, account in
      moves.append(account)
      return .moved
    }
    team.project.forAgent { team.worker.session.send("Review the diff") }
    try await eventually {
      prompts(team.worker).count == 2 && team.worker.session.status.turnEnd != nil
        && !team.worker.session.status.isRunning && !team.worker.isContinuing
    }
    #expect(moves.map(\.key) == [other.key])
    #expect(team.tab === team.worker)
    #expect(team.worker.sessionID == "s-opus")
    #expect(prompts(team.worker).last == WorkerContinuation.sameSessionPrompt)
    #expect(team.worker.continuation.replaced.isEmpty)
    #expect(team.worker.continuation.steps.count == 1)
    #expect(!team.worker.isPersons)
    #expect(team.worker.session.status.usageLimit == nil)
  }

  @Test func withNoOtherChoiceTheLeadIsToldWhy() async throws {
    let team = try await team(role: "implementation", others: [])
    defer { team.close() }
    team.project.forAgent { team.worker.session.send("Write it") }
    try await eventually { team.worker.continuation.refusal != nil }
    #expect(team.tab === team.worker)
    let why = try #require(team.worker.continuation.refusal)
    #expect(why.contains("This role has no other choice."))
    #expect(why.contains("It lifts in"))
    #expect(why.contains("/tmp/half.swift"))
    let row = try #require(
      await team.source.sessions(includeEnded: false, endedLimit: 0).first { $0.id == "s-opus" })
    #expect(row.notContinued == why)
    #expect(row.state != .working)
  }

  @Test(arguments: ["off", "lead done", "person's"])
  func theWorkerStaysWithItsLead(_ why: String) async throws {
    let team = try await team(continues: why != "off")
    defer { team.close() }
    if why == "lead done" { team.lead.session.stop() }
    if why == "person's" {
      team.worker.session.send("Review the diff")
    } else {
      team.project.forAgent { team.worker.session.send("Review the diff") }
    }
    try await eventually { team.worker.usageLimit != nil }
    try await Task.sleep(for: .milliseconds(300))
    #expect(team.tab === team.worker)
    #expect(!team.worker.isContinuing)
    #expect((team.worker.continuation.refusal != nil) == (why == "person's"))
  }

  /// A move that fails, or can't be tried, is not tried again: the role's next choice goes on.
  @Test(arguments: [true, false])
  func anAccountMoveThatFailsGoesToTheNextChoice(_ isMovable: Bool) async throws {
    let (team, _) = try await teamOnTwoAccounts(isMovable: isMovable)
    defer { team.close() }
    var moves = 0
    team.project.moveWorker = { _, _ in
      moves += 1
      return nil
    }
    team.project.forAgent { team.worker.session.send("Review the diff") }
    try await eventually { team.tab !== team.worker && team.tab?.session.status.turnEnd != nil }
    #expect(moves == (isMovable ? 1 : 0))
    #expect(team.tab?.sessionID == "s-sonnet")
  }

  /// Ended, or written to, before its process stopped: nothing takes over.
  @Test(arguments: [true, false])
  func aWorkerEndedMeanwhileStaysEnded(_ ends: Bool) async throws {
    let team = try await team()
    defer { team.close() }
    let observed = team.worker.session.onTurnEnded
    team.worker.session.onTurnEnded = {
      observed?()
      #expect(team.worker.isContinuing)
      if ends { team.project.end(team.worker) } else { team.project.closeTab(team.worker) }
    }
    team.project.forAgent { team.worker.session.send("Review the diff") }
    try await eventually { team.worker.session.status.usageLimit != nil }
    try await Task.sleep(for: .milliseconds(500))
    #expect(!team.worker.isContinuing || !ends)
    #expect(team.project.sessions.count == (ends ? 2 : 1))
    #expect(!team.project.sessions.contains { $0.workerChoice == "claude/sonnet" })
  }

  @Test func aReplacementNeverStartsInAWiderMode() {
    let session = AgentSession(folder: folder, agent: .claude)
    session.setMode(.bypass)
    #expect(Project.handedOverMode(from: session, to: .codex) == nil)
    if ClaudeChoice.defaultMode != .plan {
      session.setMode(.plan)
      // Codex has no plan mode: it asks for everything instead.
      #expect(Project.handedOverMode(from: session, to: .codex) == .ask)
      #expect(Project.handedOverMode(from: session, to: .agy) == .plan)
    }
  }

  @Test func aSeatGivenBackIsWhoeverHadIt() {
    let panel = ReviewPanel(
      lead: "s", prompt: "p", choices: ["claude/opus", "codex/default"], directory: folder)
    panel.give(0, to: TeamWorker(agent: .agy))
    // Taken as soon as it is promised.
    #expect(panel.agents(besides: 1) == [.agy])
    panel.give(0, to: TeamWorker(reviewName: "claude/opus"))
    #expect(panel.workers[0].ranAs == nil)
    #expect(panel.agents(besides: 1) == [.claude])
  }

  @Test func aPanelKeepsItsOtherAgents() {
    let panel = ReviewPanel(
      lead: "s", prompt: "p", choices: ["claude/opus", "codex/default", "agy/default"],
      directory: folder)
    panel.workers[2].error = "Not started"
    #expect(panel.agents(besides: 0) == [.codex])
    #expect(panel.agents(besides: 1) == [.claude])
  }

  @Test func itsPlaceComesBackAfterARelaunch() throws {
    let seat = StoredTeamSeat(
      member: UUID(), session: "s", role: "review", choice: "codex/default", replaced: ["s-1"],
      continued: ["Codex took over."])
    let read = try JSONDecoder().decode(StoredTeamSeat.self, from: JSONEncoder().encode(seat))
    #expect(read == seat)
    let old = Data(#"{"member":"\#(UUID().uuidString)"}"#.utf8)
    #expect(try JSONDecoder().decode(StoredTeamSeat.self, from: old).replaced == nil)
  }
}

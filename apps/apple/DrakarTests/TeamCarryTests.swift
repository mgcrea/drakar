import DrakarKit
import DrakarMCP
import Foundation
import Testing

@testable import Drakar

/// A team outlives what happens to its lead's tab: moved to another provider, forked, closed
/// and opened again. And what another version saved of teams costs no more than itself.
@MainActor
@Suite("Teams carried along")
struct TeamCarryTests {
  private let folder: URL
  private let store: TeamStore
  private let project: Project
  private let team: AgentTeam

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-team-carry-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    store = TeamStore(defaults: UserDefaults(suiteName: ScratchDefaults.name())!)
    var team = AgentTeam()
    team.name = "Alpha"
    self.team = team
    store.teams = [team]
    project = Project(folder: folder, teamStore: store)
  }

  private func target(_ id: String) throws -> ResumeTarget {
    let file = folder.appending(path: "\(id).jsonl")
    try Data(
      [
        #"{"type":"user","cwd":"/tmp","message":{"role":"user","content":"Hello"}}"#,
        #"{"type":"assistant","message":{"id":"m1","type":"message","role":"assistant","model":"claude-opus-5-5","content":[{"type":"text","text":"Hi."}],"stop_reason":"end_turn"}}"#,
      ].joined(separator: "\n").appending("\n").utf8
    ).write(to: file)
    return ResumeTarget(
      sessionID: id, cwd: folder.path(percentEncoded: false),
      file: file.path(percentEncoded: false),
      accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false)
  }

  private func lead(_ id: String = "s-lead") throws -> ProjectSession {
    let lead = project.attach(try target(id))
    lead.teamID = team.id
    return lead
  }

  private func worker(_ id: String, of lead: ProjectSession) throws -> ProjectSession {
    let item = project.attach(try target(id))
    item.startedBy = StartedBy(sessionID: try #require(lead.sessionID), title: nil)
    item.workerRole = "research"
    item.teamLeadTab = lead.memberID
    item.delegatedTeam = team.id
    item.closeWithLeadID = lead.memberID
    item.session.readsOnly = true
    return item
  }

  @Test func aMovedLeadKeepsItsTeamAndWorkers() async throws {
    defer { project.stopAll() }
    let script = folder.appending(path: "codex")
    try Data("#!/bin/sh\ncat > /dev/null\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    project.executableOverride = script
    let lead = try lead()
    let worker = try worker("s-worker", of: lead)
    try project.postTeamNote(
      from: lead, to: worker.id, text: "Start with the parser", replyingTo: nil)
    let member = lead.memberID
    let panel = ReviewPanel(
      lead: "s-lead", prompt: "Review", choices: ["codex"], directory: folder)
    lead.pendingPanels = [panel]
    #expect(await project.moveProvider(lead, to: .codex))
    let moved = try #require(project.sessions.first { $0.session.agent == .codex })
    #expect(moved !== lead)
    #expect(moved.teamID == team.id)
    #expect(moved.memberID == member)
    // Before the new session has an id its workers could name.
    #expect(project.teamMembers(for: moved).map(\.id) == [moved.id, worker.id].sorted(by: order))
    #expect(!moved.teamActivity.notes.isEmpty)
    // Its reply to the handover is not its verdict on the reviews.
    moved.session.onTurnEnded?()
    #expect(moved.pendingPanels.map(\.id) == [panel.id])
    moved.session.onTurnEnded?()
    #expect(moved.pendingPanels.isEmpty)
  }

  /// `teamMembers` goes by the tabs' order.
  private func order(_ a: UUID, _ b: UUID) -> Bool {
    let ids = project.sessions.map(\.id)
    return (ids.firstIndex(of: a) ?? 0) < (ids.firstIndex(of: b) ?? 0)
  }

  @Test func aMovedWorkerLeavesItsTeam() async throws {
    defer { project.stopAll() }
    let lead = try lead()
    let worker = try worker("s-worker", of: lead)
    worker.session.readsOnly = false
    guard project.canMoveProvider(worker) else { return }
    #expect(await project.moveProvider(worker, to: .codex))
    #expect(project.teamMembers(for: lead).map(\.id) == [lead.id])
  }

  @Test func aForkLeadsTheSameTeamAsItself() throws {
    let lead = try lead()
    _ = lead.teamInstructions(for: "Work", store: store)
    let fork = project.fork(lead)
    #expect(fork !== lead)
    #expect(fork.teamID == team.id)
    #expect(fork.memberID != lead.memberID)
    let told = try #require(fork.teamInstructions(for: "Work", store: store))
    #expect(told.contains(#"Team "Alpha" is now active"#))
    #expect(told.contains(fork.memberID.uuidString))
    #expect(!told.contains(lead.memberID.uuidString))
  }

  /// Its conversation holds the original's instructions, so Solo has to be said.
  @Test func aForkSwitchedToSoloIsTold() throws {
    let lead = try lead()
    _ = lead.teamInstructions(for: "Work", store: store)
    let fork = project.fork(lead)
    fork.teamID = nil
    #expect(fork.teamInstructions(for: "Work", store: store)?.contains("Solo now") == true)
    #expect(fork.teamInstructions(for: "Work", store: store) == nil)
  }

  @Test func aForkOfASoloSessionStaysSolo() throws {
    store.defaultTeamID = team.id
    let solo = project.attach(try target("s-solo"))
    let fork = project.fork(solo)
    #expect(fork.teamID == nil)
    #expect(fork.teamInstructions(for: "Work", store: store) == nil)
  }

  @Test func aReopenedTeamComesBackAsItWas() throws {
    let lead = try lead()
    let worker = try worker("s-worker", of: lead)
    let ids = (lead.memberID, worker.memberID)
    try project.postTeamNote(
      from: lead, to: worker.id, text: "Start with the parser", replyingTo: nil)
    let cursor = worker.teamInbox.cursor
    #expect(cursor > 0)
    project.closeTab(worker)
    project.closeTab(lead)
    #expect(project.sessions.isEmpty)

    project.reopenClosedTab()
    let back = try #require(project.sessions.first)
    #expect(back.sessionID == "s-lead")
    #expect(back.teamID == team.id)
    #expect(back.memberID == ids.0)
    project.reopenClosedTab()
    let child = try #require(project.sessions.first { $0.sessionID == "s-worker" })
    #expect(child.memberID == ids.1)
    #expect(child.workerRole == "research")
    #expect(child.session.readsOnly)
    #expect(child.teamInbox.cursor == cursor)
    #expect(child.closeWithLeadID == ids.0)
    #expect(project.teamMembers(for: back).count == 2)
  }

  /// The seat of the tab as it closed last, not as it closed first.
  @Test func aTeamDroppedAfterAReopenStaysDropped() throws {
    let lead = try lead()
    project.closeTab(lead)
    project.reopenClosedTab()
    let back = try #require(project.sessions.first)
    back.teamID = nil
    _ = back.teamInstructions(for: "Work", store: store)
    project.closeTab(back)
    project.reopenClosedTab()
    #expect(try #require(project.sessions.first).teamID == nil)
  }

  @Test func aForkOfAClosedLeadTakesNoSeat() throws {
    let lead = try lead()
    let member = lead.memberID
    var copy = try #require(lead.session.savedTarget ?? lead.session.resuming)
    project.closeTab(lead)
    copy.forks = true
    #expect(project.attach(copy).memberID != member)
    project.reopenClosedTab()
    #expect(project.sessions.contains { $0.memberID == member && $0.teamID == team.id })
  }

  @Test func aReviewerThatStopsIsNotAwaited() throws {
    let lead = try lead()
    let reviewer = try worker("s-reviewer", of: lead)
    let panel = ReviewPanel(
      lead: "s-lead", prompt: "Review", choices: ["claude/default", "codex/default"],
      directory: folder.appending(path: "panels"))
    reviewer.panelSeat = (panel, 0)
    reviewer.session.onStopped?()
    #expect(panel.workers[0].error != nil)
    #expect(panel.workers[0].reply == nil)
    #expect(panel.workers[0].finished != nil)
    #expect(panel.workers[1].error == nil)
    // Resumed, its reply is recorded over it.
    #expect(reviewer.panelSeat != nil)

    let failed = try worker("s-failed", of: lead)
    failed.panelSeat = (panel, 1)
    failed.session.onFailed?()
    #expect(panel.workers[1].error != nil)
  }

  /// Closed at work it may go on in the session host, and reply once it is opened again.
  @Test func aReopenedReviewerKeepsItsPlaceInTheRound() throws {
    let lead = try lead()
    let reviewer = try worker("s-reviewer", of: lead)
    let panel = ReviewPanel(
      lead: "s-lead", prompt: "Review", choices: ["claude/default"],
      directory: folder.appending(path: "panels"))
    reviewer.panelSeat = (panel, 0)
    project.closeTab(reviewer)
    #expect(panel.workers[0].error?.contains("closed") == true)
    project.reopenClosedTab()
    let back = try #require(project.sessions.first { $0.sessionID == "s-reviewer" })
    // The round's own panel, not another read from its file.
    #expect(back.panelSeat?.0 === panel)
  }

  @Test func aReviewerStoppedAfterItsReplyIsRecorded() async throws {
    let lead = try lead()
    let reviewer = try worker("s-reviewer", of: lead)
    await reviewer.session.loadHistory()
    try #require(reviewer.hasReplied)
    let panel = ReviewPanel(
      lead: "s-lead", prompt: "Review", choices: ["claude/default"],
      directory: folder.appending(path: "panels"))
    reviewer.panelSeat = (panel, 0)
    reviewer.session.onStopped?()
    #expect(panel.workers[0].reply == "Hi.")
    #expect(panel.workers[0].error == nil)
    #expect(reviewer.panelSeat == nil)
  }

  /// To another project and back: what it was here before is not taken up again.
  @Test func aTabThatLeftComesBackWithNoSeat() throws {
    let lead = try lead()
    let worker = try worker("s-worker", of: lead)
    let member = worker.memberID
    project.remove(worker)
    let back = project.attach(try target("s-worker"))
    #expect(back.memberID != member)
    #expect(back.workerRole == nil)
    #expect(back.closeWithLeadID == nil)
    project.remove(lead)
    #expect(project.attach(try target("s-lead")).teamID == nil)
  }

  @Test func aClosedPreviewOfALeadClosesNoWorker() async throws {
    let lead = try lead()
    let worker = try worker("s-worker", of: lead)
    await worker.session.loadHistory()
    worker.isChildPinned = true
    project.closeTab(lead)
    worker.isChildPinned = false
    let preview = project.attach(try target("s-lead"), watching: true)
    #expect(preview.teamID == team.id)
    #expect(project.canCloseWithLead(worker))
    project.closeTab(preview)
    #expect(project.sessions.contains { $0 === worker })
  }

  /// Looking at a closed lead leaves what its team asked it for the tab opened again.
  @Test func aPreviewLeavesTheSeatItShows() throws {
    let lead = try lead()
    let worker = try worker("s-worker", of: lead)
    let member = lead.memberID
    let ask = try lead.teamActivity.post(
      sender: worker, targets: [lead], kind: "question", text: "Which parser?", replyTo: nil)
    worker.isChildPinned = true
    project.closeTab(lead)
    let preview = project.attach(try target("s-lead"), watching: true)
    #expect(preview.teamID == team.id)
    #expect(preview.memberID != member)
    project.closeTab(preview)
    let again = project.attach(try target("s-lead"), watching: true)
    project.takeOver(again)
    #expect(again.memberID == member)
    #expect(again.teamID == team.id)
    #expect(again.teamActivity.notes.map(\.id) == [ask])
    #expect(project.closedSeats["s-lead"] == nil)
  }

  @Test func soloPickedOnAPreviewStays() throws {
    let lead = try lead()
    _ = project.teamInstructions(for: lead, text: "Work", store: store)
    project.closeTab(lead)
    let preview = project.attach(try target("s-lead"), watching: true)
    preview.teamID = nil
    project.takeOver(preview)
    #expect(preview.teamID == nil)
    #expect(preview.teamInstructions(for: "Work", store: store)?.contains("Solo") == true)
  }

  @Test func whyAReviewerNeverStartedIsKept() throws {
    let lead = try lead()
    let reviewer = try worker("s-review", of: lead)
    let panel = ReviewPanel(lead: "s-lead", prompt: "Review", choices: ["codex"], directory: folder)
    panel.workers[0].error = "Not signed in"
    reviewer.panelSeat = (panel, 0)
    project.closeTab(reviewer)
    #expect(panel.workers[0].error == "Not signed in")
  }

  @Test func theNotesOfTheTeamBeforeGoWithItAfterAReopen() throws {
    var beta = AgentTeam()
    beta.name = "Beta"
    store.teams.append(beta)
    let lead = try lead()
    _ = project.teamInstructions(for: lead, text: "Work", store: store)
    let worker = try worker("s-worker", of: lead)
    try project.postTeamNote(from: lead, to: worker.id, text: "Alpha's", replyingTo: nil)
    project.closeTab(worker)
    lead.teamID = beta.id
    project.closeTab(lead)
    project.reopenClosedTab()
    let back = try #require(project.sessions.first)
    #expect(back.teamID == beta.id)
    #expect(back.notesTeam == team.id)
  }

  @Test func aForkNeverToldOfATeamIsNotToldOfSolo() throws {
    let fork = project.fork(try lead())
    #expect(fork.teamID == team.id)
    fork.teamID = nil
    #expect(fork.teamInstructions(for: "Work", store: store) == nil)
  }

  @Test func aModelNoLongerOfferedIsPassedOver() throws {
    let gone: @MainActor @Sendable (TeamWorker) -> String? = {
      $0.model == "old" ? "Codex has no model \"old\"" : nil
    }
    let accounts = AccountStore()
    let defaults = UserDefaults(suiteName: ScratchDefaults.name())!
    func choose(_ worker: TeamWorker, _ alternatives: [String] = []) throws -> WorkerRoute {
      try WorkerRoute.choose(
        worker, folder: folder, store: accounts, defaults: defaults, windows: OpenSessions(),
        automatic: false, alternatives: alternatives, modelRefusal: gone)
    }
    let route = try choose(
      TeamWorker(agent: .codex, model: "old", fallbacks: [TeamWorker(agent: .grok)]))
    #expect(route.worker.agent == .grok)
    #expect(route.note.contains("no model \"old\""))
    let error = #expect(throws: SessionError.self) {
      try choose(TeamWorker(agent: .codex, model: "old"), ["grok/default"])
    }
    #expect(error?.errorDescription?.contains("Other choices: grok/default.") == true)
  }

  // MARK: What another version saved

  private func reread(_ change: (inout [String: Any]) -> Void) throws -> [AgentTeam] {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try #require(UserDefaults(suiteName: suite))
    var first = team
    first.research = TeamWorker(
      agent: .claude, model: "opus", fallbacks: [TeamWorker(agent: .grok, model: "grok-4")])
    var second = AgentTeam()
    second.name = "Beta"
    var list = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode([first, second])) as? [[String: Any]])
    change(&list[0])
    defaults.set(try JSONSerialization.data(withJSONObject: list), forKey: "drakar.teams")
    return TeamStore(defaults: defaults).teams
  }

  private func research(_ team: inout [String: Any], _ key: String, _ value: Any) {
    var role = team["research"] as? [String: Any] ?? [:]
    role[key] = value
    team["research"] = role
  }

  @Test(arguments: ["mode", "strategy", "maxWorkers", "model", "fallbacks", "agent"])
  func anUnknownValueLosesNoTeam(key: String) throws {
    let teams = try reread { research(&$0, key, ["from": "tomorrow"]) }
    #expect(teams.map(\.name) == ["Alpha", "Beta"])
    #expect(teams.first?.id == team.id)
    #expect(teams.first?.review == team.review)
  }

  @Test func anUnknownAgentLeavesTheRoleToTheNext() throws {
    let next = try #require(try reread { research(&$0, "agent", "gemini") }.first)
    #expect(next.research.agent == .grok)
    #expect(next.research.model == "grok-4")
    #expect(next.research.fallbacks.isEmpty)
    #expect(next.worker(for: "research") != nil)

    let alone = try #require(
      try reread {
        research(&$0, "agent", "gemini")
        research(&$0, "fallbacks", [])
      }.first)
    // Off, rather than another agent the person did not pick.
    #expect(alone.worker(for: "research") == nil)

    let fallback = try #require(
      try reread {
        research(
          &$0, "fallbacks",
          [["agent": "gemini", "model": ""], ["agent": "codex", "model": "astra"]])
      }.first)
    #expect(fallback.research.agent == .claude)
    #expect(fallback.research.fallbacks.map(\.agent) == [.codex])
  }

  @Test func aTeamThatCantBeReadLosesOnlyItself() throws {
    #expect(try reread { $0["limit"] = "many" }.map(\.limit) == [3, 3])
    #expect(try reread { $0["research"] = "none" }.map(\.name) == ["Alpha", "Beta"])
  }
}

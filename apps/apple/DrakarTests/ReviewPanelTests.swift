import AppKit
import DrakarKit
import DrakarMCP
import Foundation
import Testing

@testable import Drakar

/// `drakar_review` in the app: a lead tab with a team asks for one read-only reviewer per
/// exact `agent/model` its team's review role offers, run by a stand-in `claude`, in a window
/// registered in an `OpenSessions` of the test's own. No window is opened.
@MainActor
@Suite("The MCP server's review panel", .serialized)
struct ReviewPanelTests {
  private let defaults: UserDefaults

  init() {
    defaults = UserDefaults(suiteName: ScratchDefaults.name())!
    AttentionChoice.defaults = UserDefaults(suiteName: ScratchDefaults.name())!
  }

  private static func initLine(_ id: String) -> String {
    #"{"type":"system","subtype":"init","cwd":"/tmp","session_id":""#
      + id + #"","model":"m","permissionMode":"default"}"#
  }

  private func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-review-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  private func executable(_ script: String) throws -> URL {
    let fake = try folder().appending(path: "claude")
    try Data(script.utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    return fake
  }

  /// A stand-in `claude` that says these lines once started, then keeps what it is sent.
  /// Keep each line free of single quotes and escaped newlines.
  private func fake(_ lines: [String]) throws -> URL {
    try executable(
      "#!/bin/sh\n" + lines.map { "echo '\($0)'" }.joined(separator: "\n")
        + "\ncat >> \"$0.stdin\"\n")
  }

  /// A stand-in `claude` each run of which reports its own session id, so that the workers
  /// of one panel are told apart.
  private func workerFake() throws -> URL {
    let finish = """
      while [ ! -f "$0.finish" ]; do sleep 0.05; done
      echo '{"type":"assistant","message":{"id":"m2","content":[{"type":"text","text":"[]"}]}}'
      echo '{"type":"result","subtype":"success","is_error":false,"result":"[]","total_cost_usd":0.42}'
      """
    return try executable(
      "#!/bin/sh\n"
        + #"echo "{\"type\":\"system\",\"subtype\":\"init\",\"cwd\":\"/tmp\",\"session_id\":\"s-reviewer-$$\",\"model\":\"m\",\"permissionMode\":\"default\"}""#
        + "\n" + finish + "\ncat >> \"$0.stdin\"\n")
  }

  /// One window, registered in an `OpenSessions` of the test's own.
  private func window() throws -> (Project, OpenSessions, UUID) {
    let project = Project(folder: try folder())
    let open = OpenSessions()
    let window = UUID()
    open.register(project, window: window)
    return (project, open, window)
  }

  /// A pending `drakar_review` call, as Claude Code reports it.
  private static func reviewUse(
    _ id: String, lead: String, prompt: String, models: [String]
  ) -> String {
    let list = models.map { "\"\($0)\"" }.joined(separator: ",")
    return #"{"type":"tool_use","id":"toolu_\#(id)","name":"mcp__drakar__drakar_review","#
      + #""input":{"lead":"\#(lead)","prompt":"\#(prompt)","models":[\#(list)]}}"#
  }

  private static let panel = ["claude/opus", "claude/sonnet"]

  /// The workers of a review's answer, `session` to `requested`.
  private static func workers(_ response: String) throws -> [String: String] {
    let object = try #require(
      try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
    let rows = try #require(object["workers"] as? [[String: Any]])
    var workers: [String: String] = [:]
    for row in rows {
      let session = try #require(row["session"] as? String)
      workers[session] = try #require(row["requested"] as? String)
    }
    #expect(workers.count == rows.count)
    return workers
  }

  @Test func reviewRefusesWhatItMayNotStartAndStartsReadOnlyPanel() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let teams = TeamStore(defaults: defaults)
    var team = AgentTeam()
    team.limit = 1
    team.review = TeamWorker(
      agent: .claude, model: "opus",
      fallbacks: [TeamWorker(agent: .claude, model: "sonnet"), TeamWorker(agent: .codex)])
    teams.teams = [team]
    let source = SessionMCPSource(
      defaults: defaults, openSessions: open, monitor: SessionMonitor(),
      accountStore: AccountStore(), teamStore: teams)
    source.listHosts = { HostListings() }
    source.runnerHost = { nil }
    source.openWindow = { nil }

    let folder = try folder()
    source.reviewDirectory = { _ in folder.appending(path: "panels") }
    let lead = project.newSession(agent: .claude, folder: folder)
    let token = lead.id.uuidString
    let uses = [
      Self.reviewUse("panel", lead: token, prompt: "Review the diff", models: Self.panel),
      Self.reviewUse(
        "twice", lead: token, prompt: "Review twice", models: ["claude/opus", "claude/opus"]),
      Self.reviewUse("unlisted", lead: token, prompt: "Review unlisted", models: ["claude/haiku"]),
      Self.reviewUse("inexact", lead: token, prompt: "Review inexact", models: ["codex"]),
      Self.reviewUse(
        "nodefault", lead: token, prompt: "Review default", models: ["claude/default"]),
    ]
    let calls =
      #"{"type":"assistant","message":{"id":"m1","content":["# + uses.joined(separator: ",")
      + "]}}"
    lead.session.executableOverride = try fake([Self.initLine("s-review-lead"), calls])
    lead.session.send("Review this", teamInstructions: team.instructions(lead: lead.id))
    for _ in 0..<100 where lead.sessionID == nil { try await Task.sleep(for: .milliseconds(50)) }
    let executable = try workerFake()
    project.executableOverride = executable
    let finish = executable.appendingPathExtension("finish")
    defer { try? Data().write(to: finish) }

    func review(
      lead: String? = nil, _ prompt: String, _ models: [String], readsUnasked: Bool = false
    ) async throws -> String {
      try await source.review(
        lead: lead ?? token, prompt: prompt, reviewers: .named(models), readsUnasked: readsUnasked)
    }
    func refused(
      lead: String? = nil, _ prompt: String, _ models: [String],
      sourceLocation: SourceLocation = #_sourceLocation
    ) async {
      await #expect(throws: SessionError.self, sourceLocation: sourceLocation) {
        try await review(lead: lead, prompt, models)
      }
      #expect(project.sessions.count == 1, sourceLocation: sourceLocation)
    }

    // Unauthorized: a tab with no team, an identifier that is no tab, a malformed one.
    await refused("Review the diff", Self.panel)
    lead.teamID = team.id
    await refused(lead: UUID().uuidString, "Review the diff", Self.panel)
    await refused(lead: "not-a-lead", "Review the diff", Self.panel)

    // Unauthorized choices: only the exact `agent/model`s the team's review role offers,
    // with `default` for a worker with no model.
    await refused("Review unlisted", ["claude/haiku"])
    await refused("Review inexact", ["codex"])
    await refused("Review default", ["claude/default"])

    // Duplicates, even when the pending call asks for them.
    await refused("Review twice", ["claude/opus", "claude/opus"])

    // A call that does not match the pending one: another prompt, fewer models, other
    // choices the team offers.
    await refused("Review the code", Self.panel)
    await refused("Review the diff", ["claude/opus"])
    await refused("Review the diff", ["claude/sonnet", "codex/default"])

    // Not enough free worker slots for two reviewers.
    await refused("Review the diff", Self.panel)

    team.limit = 2
    teams.teams = [team]
    await refused("Review the diff", Self.panel)
    team.review.strategy = .parallel
    team.review.maxWorkers = 1
    teams.teams = [team]
    await refused("Review the diff", Self.panel)
    team.review.maxWorkers = 2
    teams.teams = [team]
    let response = try await review("Review the diff", Self.panel, readsUnasked: true)
    let workers = try Self.workers(response)
    #expect(Set(workers.values) == Set(Self.panel))
    #expect(project.sessions.count == 3)
    for (id, requested) in workers {
      let child = try #require(project.sessions.first { $0.sessionID == id })
      #expect(child !== lead)
      #expect(child.session.agent == .claude)
      #expect(child.session.readsOnly)
      #expect(child.session.reviewerBypass)
      #expect(child.startedBy?.sessionID == "s-review-lead")
      #expect(child.session.folder.standardizedFileURL == folder.standardizedFileURL)
      #expect("claude/" + (child.session.modelPick ?? "") == requested)
    }
    #expect(project.selectedID == lead.id)

    // Both slots are taken by the panel still at work.
    await #expect(throws: SessionError.self) { try await review("Review the diff", Self.panel) }
    #expect(project.sessions.count == 3)

    let panel = try #require(lead.pendingPanels.first)
    try Data().write(to: finish)
    for _ in 0..<100 where panel.workers.contains(where: { $0.finished == nil }) {
      try await Task.sleep(for: .milliseconds(50))
    }
    for child in project.sessions where child !== lead { project.closeTab(child) }
    #expect(project.sessions.count == 1)
    let file = panel.directory.appending(path: panel.id.uuidString + ".json")
    let saved = try JSONDecoder().decode(ReviewPanel.Record.self, from: Data(contentsOf: file))
    #expect(saved.workers.count == 2)
    for seat in saved.workers {
      #expect(seat.reply == "[]")
      #expect(seat.findings?.isEmpty == true)
      #expect(seat.costUSD == 0.42)
    }
  }

  @Test func reviewFromAWorkerTabRefused() async throws {
    let (project, open, window) = try window()
    defer {
      project.stopAll()
      open.unregister(window: window)
    }
    let teams = TeamStore(defaults: defaults)
    var team = AgentTeam()
    team.review = TeamWorker(agent: .claude, model: "opus")
    teams.teams = [team]
    let source = SessionMCPSource(
      defaults: defaults, openSessions: open, monitor: SessionMonitor(),
      accountStore: AccountStore(), teamStore: teams)
    source.listHosts = { HostListings() }
    source.runnerHost = { nil }
    source.openWindow = { nil }

    let worker = project.newSession(agent: .claude)
    worker.teamID = team.id
    worker.startedBy = StartedBy(sessionID: "s-some-lead", title: nil)
    worker.workerRole = "review"
    let token = worker.id.uuidString
    let use =
      #"{"type":"assistant","message":{"id":"m1","content":["#
      + Self.reviewUse("worker", lead: token, prompt: "Review again", models: ["claude/opus"])
      + "]}}"
    worker.session.executableOverride = try fake([Self.initLine("s-review-worker"), use])
    worker.session.send("Review")
    for _ in 0..<100 where worker.sessionID == nil {
      try await Task.sleep(for: .milliseconds(50))
    }
    project.executableOverride = try workerFake()
    await #expect(throws: SessionError.self) {
      try await source.review(
        lead: token, prompt: "Review again", reviewers: .named(["claude/opus"]),
        readsUnasked: false)
    }
    #expect(project.sessions.count == 1)
  }
}

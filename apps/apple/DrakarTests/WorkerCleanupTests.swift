import DrakarKit
import Foundation
import Synchronization
import Testing

@testable import Drakar

/// A process the test writes for: lines fed back by hand.
private nonisolated final class ScriptedTransport: ProcessTransport {
  private let output = Mutex<AsyncStream<AgentProcess.Event>.Continuation?>(nil)

  var isRunning: Bool { true }

  func start() throws -> AsyncStream<AgentProcess.Event> {
    let (stream, continuation) = AsyncStream.makeStream(of: AgentProcess.Event.self)
    output.withLock { $0 = continuation }
    return stream
  }

  func send(line: Data) throws {}

  func write(_ line: String) throws {
    let json = try JSONValue.parse(Data(line.utf8))
    _ = output.withLock { $0?.yield(.lines([.json(json)], at: .now)) }
  }

  func closeInput() {}
  func terminate() { output.withLock { $0?.finish() } }
}

/// Which workers a team's cleanup may close on its own (`Project.canCleanUpWorker`).
@MainActor
@Suite("Worker cleanup")
struct WorkerCleanupTests {
  private let folder: URL
  private let suite = ScratchDefaults.name()

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-cleanup-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  /// A window showing a lead, so that the workers beside it are not the tab shown.
  private func withWindow(
    _ body: @MainActor (_ project: Project, _ lead: ProjectSession) async throws -> Void
  ) async throws {
    defer {
      try? FileManager.default.removeItem(at: folder)
      ScratchDefaults.discard(suite)
    }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      let lead = project.attach(try target("lead", reply: "Handed off."))
      project.select(lead)
      try await body(project, lead)
    }
  }

  private func target(_ id: String, reply: String, ended: Bool = true) throws -> ResumeTarget {
    var lines = [#"{"type":"user","cwd":"/tmp","message":{"role":"user","content":"Part one"}}"#]
    if ended {
      lines.append(
        #"{"type":"assistant","message":{"id":"a-\#(id)","type":"message","role":"assistant","model":"claude-opus-5-5","content":[{"type":"text","text":"\#(reply)"}],"stop_reason":"end_turn"}}"#
      )
    }
    let file = folder.appending(path: "\(id).jsonl")
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
    return ResumeTarget(
      sessionID: id, cwd: folder.path(percentEncoded: false),
      file: file.path(percentEncoded: false),
      accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false)
  }

  /// A worker whose finished conversation is read from its file.
  private func worker(
    _ id: String = "worker", in project: Project, reply: String = "Done.", ended: Bool = true
  ) async throws -> ProjectSession {
    let item = project.attach(try target(id, reply: reply, ended: ended), showing: false)
    item.workerRole = "implementation"
    await item.session.loadHistory()
    return item
  }

  // MARK: - A live worker

  /// A worker mid-turn, its process played by the test.
  private func live(_ id: String = "s-1", in project: Project) async throws
    -> (item: ProjectSession, transport: ScriptedTransport)
  {
    let transport = ScriptedTransport()
    let item = project.newSession(agent: .claude, select: false)
    item.workerRole = "implementation"
    item.session.executableOverride = URL(filePath: "/usr/bin/true")
    item.session.accounts = { [] }
    item.session.makeTransport = { _ in transport }
    await item.session.spawn()
    item.session.send("Part one")
    try transport.write(
      #"{"type":"system","subtype":"init","cwd":"/tmp","session_id":"\#(id)","model":"m","permissionMode":"default"}"#
    )
    try await settle { item.sessionID == id }
    try #require(item.sessionID == id)
    try #require(item.session.status.isRunning)
    return (item, transport)
  }

  private static let reply =
    #"{"type":"assistant","message":{"id":"m-1","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"Done."}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":3,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}},"parent_tool_use_id":null}"#
  private static let success =
    #"{"type":"result","subtype":"success","is_error":false,"result":"Done."}"#

  private func settle(until done: () -> Bool) async throws {
    for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(20)) }
  }

  private func finish(_ item: ProjectSession, _ transport: ScriptedTransport) async throws {
    try transport.write(Self.reply)
    try transport.write(Self.success)
    try await settle { !item.session.status.isRunning }
    try #require(!item.session.status.isRunning)
  }

  // MARK: - Who it is

  @Test func successfulLeadTurnClosesOnlyItsOwnFinishedWorkers() async throws {
    try await withWindow { project, other in
      let (lead, transport) = try await live("lead-running", in: project)
      lead.workerRole = nil
      project.select(lead)
      let (owned, first) = try await live("first", in: project)
      let (unrelated, second) = try await live("second", in: project)
      owned.workerCleanup = .afterLead
      owned.cleanupLeadID = lead.id
      unrelated.workerCleanup = .afterLead
      unrelated.cleanupLeadID = other.id
      try await finish(owned, first)
      try await finish(unrelated, second)
      #expect(project.sessions.contains { $0 === owned })
      try await finish(lead, transport)
      try await settle { !project.sessions.contains { $0 === owned } }
      #expect(!project.sessions.contains { $0 === owned })
      #expect(project.sessions.contains { $0 === unrelated })
    }
  }

  @Test func aFinishedWorkerMayGo() async throws {
    try await withWindow { project, _ in
      let item = try await worker(in: project)
      #expect(project.canCleanUpWorker(item))
    }
  }

  @Test func onlyADelegatedWorkerOfThisWindowMayGo() async throws {
    try await withWindow { project, lead in
      await lead.session.loadHistory()
      let item = try await worker(in: project)
      item.workerRole = nil
      #expect(!project.canCleanUpWorker(item))
      item.workerRole = "research"
      #expect(project.canCleanUpWorker(item))
      project.closeTab(item)
      #expect(!project.canCleanUpWorker(item))
    }
  }

  @Test func theTabThePersonHoldsStays() async throws {
    try await withWindow { project, lead in
      let item = try await worker(in: project)
      project.select(item)
      #expect(!project.canCleanUpWorker(item))
      project.select(lead)
      #expect(project.canCleanUpWorker(item))

      item.isChildPinned = true
      #expect(!project.canCleanUpWorker(item))
      item.isChildPinned = false

      item.isWatching = true
      #expect(!project.canCleanUpWorker(item))
      item.isWatching = false

      project.click(item, .toggle)
      #expect(project.marked.contains(item.id))
      #expect(project.selectedID == lead.id)
      #expect(!project.canCleanUpWorker(item))
      project.clearMarks()
      #expect(project.canCleanUpWorker(item))
    }
  }

  @Test func aSessionOutOfReachStays() async throws {
    try await withWindow { project, _ in
      let item = try await worker(in: project)
      item.session.isReadOnly = true
      #expect(!project.canCleanUpWorker(item))
      item.session.isReadOnly = false
      item.session.isMoving = true
      #expect(!project.canCleanUpWorker(item))
      item.session.isMoving = false
      item.session.waitsForHost = true
      #expect(!project.canCleanUpWorker(item))
      item.session.waitsForHost = false
      item.session.runner = "eva"
      #expect(!project.canCleanUpWorker(item))
      item.session.runner = nil
      #expect(project.canCleanUpWorker(item))
    }
  }

  // MARK: - What the person would lose

  @Test func anythingUnsentStays() async throws {
    try await withWindow { project, _ in
      let item = try await worker(in: project)
      item.draft = "one more thing"
      #expect(!project.canCleanUpWorker(item))
      item.draft = " \n"
      #expect(project.canCleanUpWorker(item))
      item.attachments = [try Attachment.text("notes", name: "notes.md")]
      #expect(!project.canCleanUpWorker(item))
      item.attachments = []
      #expect(project.canCleanUpWorker(item))
    }
  }

  @Test func aQuestionStaysEvenDismissed() async throws {
    try await withWindow { project, _ in
      let item = try await worker(in: project, reply: "Both work. Which one should I keep?")
      try #require(item.lastQuestion != nil)
      #expect(!project.canCleanUpWorker(item))
      item.dismissAsk()
      #expect(!project.canCleanUpWorker(item))
    }
  }

  /// A reviewer's report goes back to the lead: code it quotes is not a question to the person.
  @Test func aReviewersReportIsNoQuestion() async throws {
    try await withWindow { project, _ in
      let report = #"[{\"source\":\"case 1: return failed ? \\\"Failed\\\" : level\"}]"#
      let item = try await worker(in: project, reply: report)
      try #require(item.lastQuestion != nil)
      #expect(project.cleanupRefusal(item) == "it ended asking the person a question")
      for mark in [{ item.workerRole = "review" }, { item.reviewOf = UUID() }] {
        item.workerRole = "implementation"
        item.reviewOf = nil
        mark()
        #expect(item.isReviewer)
        #expect(item.lastQuestion == nil)
        #expect(item.closingAsk == nil)
        #expect(project.canCleanUpWorker(item))
      }
    }
  }

  @Test func whatIsStillToComeStays() async throws {
    try await withWindow { project, lead in
      let item = try await worker(in: project)
      item.turnEndAwaitsTasks = true
      #expect(!project.canCleanUpWorker(item))
      item.turnEndAwaitsTasks = false

      item.holdResume("continue", until: .now.addingTimeInterval(3_600)) {}
      #expect(!project.canCleanUpWorker(item))
      item.cancelHeldResume()

      item.isStartingReview = true
      #expect(!project.canCleanUpWorker(item))
      item.isStartingReview = false

      item.reviews = [ReviewLink(reviewerID: lead.id, agent: .claude, subject: .work)]
      #expect(!project.canCleanUpWorker(item))
      item.reviews = []
      #expect(project.canCleanUpWorker(item))
    }
  }

  // MARK: - How its turn went

  @Test func aTurnWithNoEndStays() async throws {
    try await withWindow { project, _ in
      let cut = try await worker("cut", in: project, ended: false)
      #expect(!project.canCleanUpWorker(cut))
      let blank = project.newSession(agent: .claude, select: false)
      blank.workerRole = "research"
      #expect(!project.canCleanUpWorker(blank))
    }
  }

  @Test func aLiveWorkerGoesOnceItsTurnSucceeds() async throws {
    try await withWindow { project, _ in
      let (item, transport) = try await live(in: project)
      #expect(!project.canCleanUpWorker(item))
      try await finish(item, transport)
      #expect(project.canCleanUpWorker(item))
      // A new turn, on the same session.
      item.session.send("Part two")
      #expect(!project.canCleanUpWorker(item))
    }
  }

  @Test func aFailedTurnStays() async throws {
    try await withWindow { project, _ in
      let (item, transport) = try await live(in: project)
      try transport.write(
        #"{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["boom"]}"#)
      try await settle { !item.session.status.isRunning }
      #expect(item.session.status.turnEnd == .failed)
      #expect(!project.canCleanUpWorker(item))
    }
  }

  /// One reset long ago protects the worker still: what it refused was never done.
  @Test(arguments: [1_000_000_000, 4_102_444_800])
  func aTurnAUsageLimitRefusedStays(resetsAt: Int) async throws {
    try await withWindow { project, _ in
      let (item, transport) = try await live(in: project)
      try transport.write(
        #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"seven_day","resetsAt":\#(resetsAt),"unifiedWindows":{"seven_day":{"utilization":1,"resetsAt":\#(resetsAt)}}}}"#
      )
      try transport.write(
        #"{"type":"assistant","error":"rate_limit","message":{"id":"m-1","type":"message","role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"You've hit your weekly limit"}],"stop_reason":"stop_sequence","usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}},"parent_tool_use_id":null}"#
      )
      try transport.write(Self.success)
      try await settle { !item.session.status.isRunning }
      try #require(item.session.status.usageLimit != nil)
      #expect(!project.canCleanUpWorker(item))
    }
  }

  // MARK: - What still runs or waits

  @Test func aPermissionWaitingStays() async throws {
    try await withWindow { project, _ in
      let (item, transport) = try await live(in: project)
      try transport.write(
        #"{"type":"control_request","request_id":"p1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"ls"},"tool_use_id":"t1"}}"#
      )
      try await settle { item.session.status.isWaitingOnPerson }
      try #require(item.session.status.isWaitingOnPerson)
      #expect(!project.canCleanUpWorker(item))
    }
  }

  @Test func aPromptQueuedBehindTheTurnStays() async throws {
    try await withWindow { project, _ in
      let (item, transport) = try await live(in: project)
      item.session.send("And part two")
      try #require(item.session.transcript.queuedPrompts.count == 1)
      try await finish(item, transport)
      try #require(item.session.transcript.queuedPrompts.count == 1)
      #expect(!project.canCleanUpWorker(item))
    }
  }

  @Test func aCommandLeftInTheBackgroundStays() async throws {
    try await withWindow { project, _ in
      let (item, transport) = try await live(in: project)
      try transport.write(
        #"{"type":"assistant","message":{"id":"m-0","type":"message","role":"assistant","model":"m","content":[{"type":"tool_use","id":"gate","name":"Bash","input":{"command":"make test-all","run_in_background":true}}],"stop_reason":null},"parent_tool_use_id":null}"#
      )
      try transport.write(
        #"{"type":"system","subtype":"task_started","task_id":"b1","tool_use_id":"gate","description":"Run every suite","is_backgrounded":true,"task_type":"local_bash"}"#
      )
      try transport.write(
        #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"gate","type":"tool_result","content":"Command running in background with ID: b1."}]},"parent_tool_use_id":null}"#
      )
      try await finish(item, transport)
      try #require(!item.session.status.backgroundWork.isEmpty)
      #expect(!project.canCleanUpWorker(item))
    }
  }

  @Test func aHeldMessageStays() async throws {
    try await withWindow { project, _ in
      let (item, transport) = try await live(in: project)
      try await finish(item, transport)
      #expect(project.canCleanUpWorker(item))
      try transport.write(
        #"{"type":"system","subtype":"peer_message_hold","state":"held","hold_id":"h-1","message_uuid":"u-1","from":"drakar (pid 42)","cause":"mode-mismatch","can_deliver":true,"always_scope":"mine","session_class":"asks","preview":{"text":"Run the tests","is_whole":true,"total_chars":13}}"#
      )
      try await settle { !item.session.status.pendingPeerMessages.isEmpty }
      try #require(!item.session.status.pendingPeerMessages.isEmpty)
      #expect(!project.canCleanUpWorker(item))
    }
  }

  @Test func aWorkerUnderRemoteControlStays() async throws {
    try await withWindow { project, _ in
      let (item, transport) = try await live(in: project)
      try await finish(item, transport)
      #expect(project.canCleanUpWorker(item))
      item.session.setRemoteControl(true)
      try #require(item.session.remoteControl != .off)
      #expect(!project.canCleanUpWorker(item))
    }
  }
}

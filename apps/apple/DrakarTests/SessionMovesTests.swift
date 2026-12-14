import DrakarKit
import Foundation
import Testing

@testable import Drakar

@MainActor
@Suite("Which sessions move, and what came of it")
struct SessionMovesTests {

  private let a = ClaudeAccount(
    directory: URL(filePath: "/u/.claude-a/", directoryHint: .isDirectory), isDefault: false)
  private let b = ClaudeAccount(
    directory: URL(filePath: "/u/.claude-b/", directoryHint: .isDirectory), isDefault: false)

  private func held(_ id: String, on account: ClaudeAccount, title: String = "T")
    -> (target: ResumeTarget, title: String)
  {
    (
      target: ResumeTarget(
        sessionID: id, cwd: "/p",
        file: account.directory.appending(path: "projects/-p/\(id).jsonl")
          .path(percentEncoded: false),
        accountDirectory: account.key, accountIsDefault: false),
      title: title
    )
  }

  /// Only the open sessions count, never the folder's history: those not already on the target.
  @Test func onlyOpenSessionsOnAnotherAccount() {
    let candidates = SessionMoves.candidates(
      held: [held("s1", on: a), held("s2", on: b)], notOn: b)
    #expect(candidates.map(\.sessionID) == ["s1"])
  }

  /// Two windows holding one session move it once.
  @Test func oneCandidatePerSession() {
    let candidates = SessionMoves.candidates(
      held: [
        held("s1", on: a, title: "First"), held("s1", on: a, title: "Again"), held("s3", on: a),
      ],
      notOn: b)
    #expect(candidates.map(\.sessionID) == ["s1", "s3"])
    #expect(candidates.first?.title == "First")
  }

  /// Return moves only when an account the sessions are on is out of its plan.
  @Test func movingIsTheDefaultOnlyAtTheLimit() {
    let now = Date.now
    let later = now.addingTimeInterval(3600)
    func usage(_ percent: Int, rejected: Bool = false, resets: Date? = nil) -> AccountUsage {
      AccountUsage(
        fiveHour: UsageWindow(percent: percent, resetsAt: resets ?? later, isRejected: rejected),
        sevenDay: UsageWindow(percent: 10, resetsAt: later), readAt: now, source: .live)
    }
    #expect(!SessionMoves.prefersMoving([usage(40)], now: now))
    #expect(!SessionMoves.prefersMoving([nil], now: now))
    #expect(SessionMoves.prefersMoving([usage(100)], now: now))
    #expect(SessionMoves.prefersMoving([usage(40), usage(60, rejected: true)], now: now))
    // A window past its reset is empty again.
    #expect(
      !SessionMoves.prefersMoving(
        [usage(100, resets: now.addingTimeInterval(-1))], now: now))
  }

  /// A Codex session's account is its Codex home, never a Claude account: it is not moved.
  @Test func aCodexSessionIsNeverACandidate() {
    let codex = ResumeTarget(
      sessionID: "c1", cwd: "/p", file: "/u/.codex/sessions/2026/10/07/rollout-c1.jsonl",
      accountDirectory: "/u/.codex/", accountIsDefault: true, agent: .codex)
    let claude = ResumeTarget(
      sessionID: "s1", cwd: "/p", file: "/u/.claude-a/projects/-p/s1.jsonl",
      accountDirectory: a.key, accountIsDefault: false, agent: .claude)
    let candidates = SessionMoves.candidates(
      held: [(target: codex, title: "Codex"), (target: claude, title: "Claude")],
      notOn: b)
    #expect(candidates.map(\.sessionID) == ["s1"])
    #expect(candidates.first?.agent == .claude)
  }

  @Test func classifies() {
    let idle = SessionMoves.Held(hasProcess: true, isBusy: false)
    let busy = SessionMoves.Held(hasProcess: true, isBusy: true)
    let stopped = SessionMoves.Held(hasProcess: false, isBusy: false)
    #expect(
      SessionMoves.classify(sessionID: "s", held: nil, liveIDs: [], host: "x")
        == .move(stopping: false))
    #expect(
      SessionMoves.classify(sessionID: "s", held: stopped, liveIDs: [], host: "x")
        == .move(stopping: false))
    // `liveIDs` leaves out Drakar's own children: the window's process is not "live".
    #expect(
      SessionMoves.classify(sessionID: "s", held: idle, liveIDs: [], host: "x")
        == .move(stopping: true))
    // A row the window holds that a terminal resumed (read-only): the terminal is writing it.
    #expect(
      SessionMoves.classify(sessionID: "s", held: stopped, liveIDs: ["s"], host: "a terminal")
        == .skip(.runningElsewhere("a terminal")))
    #expect(
      SessionMoves.classify(sessionID: "s", held: busy, liveIDs: [], host: "x") == .skip(.busy))
    // Watched read-only in a window, open in a terminal: not held.
    #expect(
      SessionMoves.classify(sessionID: "s", held: nil, liveIDs: ["s"], host: "VS Code")
        == .skip(.runningElsewhere("VS Code")))
  }

  @Test func summarises() {
    func report(_ outcome: MoveOutcome, _ title: String = "T") -> SessionMoves.Report {
      SessionMoves.Report(title: title, outcome: outcome)
    }
    #expect(
      SessionMoves.summary([report(.moved)], to: "Skitrust") == "Moved 1 session to Skitrust.")
    #expect(
      SessionMoves.summary(
        [
          report(.moved), report(.moved), report(.skipped(.runningElsewhere("VS Code"))),
          report(.skipped(.runningElsewhere("VS Code"))), report(.skipped(.alreadyThere)),
        ],
        to: "Skitrust")
        == "Moved 2 sessions to Skitrust. Not moved: 2 running in VS Code, 1 already on Skitrust.")
    #expect(
      SessionMoves.summary(
        [report(.skipped(.busy)), report(.failed("disk full"), "Fix it")], to: "Skitrust")
        == "Moved no session to Skitrust. Not moved: 1 busy. Failed: “Fix it”: disk full.")
  }
}

/// The run against real files and a stand-in `claude`.
@MainActor
@Suite("Moving sessions for real")
struct SessionMovesRunTests {

  private let root: URL
  private let a: ClaudeAccount
  private let b: ClaudeAccount
  private let fake: URL

  init() throws {
    root = FileManager.default.temporaryDirectory.appending(
      path: "drakar-moves-\(UUID().uuidString)", directoryHint: .isDirectory)
    a = ClaudeAccount(
      directory: root.appending(path: ".claude-a", directoryHint: .isDirectory), isDefault: false)
    b = ClaudeAccount(
      directory: root.appending(path: ".claude-b", directoryHint: .isDirectory), isDefault: false)
    for account in [a, b] {
      try FileManager.default.createDirectory(
        at: account.directory, withIntermediateDirectories: true)
    }
    fake = root.appending(path: "claude")
    try Data("#!/bin/sh\ncat > /dev/null\n".utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
  }

  private func heldSession(_ id: String) throws -> (AgentSession, SessionMoves.Candidate) {
    let folder = a.directory.appending(path: "projects/-p", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: "\(id).jsonl")
    try Data(#"{"type":"user","message":{"role":"user","content":"hi"}}"#.appending("\n").utf8)
      .write(to: file)
    let target = ResumeTarget(
      sessionID: id, cwd: root.path(percentEncoded: false), file: file.path(percentEncoded: false),
      accountDirectory: a.key, accountIsDefault: false)
    let session = AgentSession(folder: root, resuming: target)
    session.executableOverride = fake
    let candidate = SessionMoves.Candidate(
      sessionID: id, title: id, transcript: file, account: a, cwd: target.cwd)
    return (session, candidate)
  }

  @Test func aSessionAlreadyMovingIsBusy() throws {
    let (session, _) = try heldSession("s0")
    #expect(!SessionMoves.held(session).isBusy)
    // A second switch asked for while the first still moves its files leaves it alone.
    session.isMoving = true
    #expect(SessionMoves.held(session).isBusy)
  }

  @Test func anIdleSessionIsStoppedMovedAndRelocated() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let (session, candidate) = try heldSession("s1")
    await session.spawn()
    #expect(session.isProcessRunning)

    let reports = await SessionMoves.run(
      [candidate], to: b, locate: { $0 == "s1" ? session : nil }, liveIDs: { [] },
      host: { _ in "x" })
    #expect(reports == [SessionMoves.Report(title: "s1", outcome: .moved)])
    #expect(!session.isProcessRunning)
    #expect(session.savedTarget?.accountDirectory == b.key)
    #expect(
      session.savedTarget?.file
        == SessionMover.destination(of: candidate.transcript, to: b).path(percentEncoded: false))
    #expect(
      !FileManager.default.fileExists(atPath: candidate.transcript.path(percentEncoded: false)))
  }

  /// Prompted between the question and the move: left alone.
  @Test func aBusySessionIsSkipped() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let (session, candidate) = try heldSession("s2")
    session.send("keep going")
    defer { session.stop() }
    #expect(session.transcript.isRunning)

    let reports = await SessionMoves.run(
      [candidate], to: b, locate: { $0 == "s2" ? session : nil }, liveIDs: { [] },
      host: { _ in "x" })
    #expect(reports == [SessionMoves.Report(title: "s2", outcome: .skipped(.busy))])
    #expect(
      FileManager.default.fileExists(atPath: candidate.transcript.path(percentEncoded: false)))
  }

  /// A stopped `claude` may still be writing as it quits: the files wait for it.
  @Test func theStoppedProcessHasQuitBeforeTheFilesMove() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let slow = root.appending(path: "slow-claude")
    try Data(
      "#!/bin/sh\ntrap '' TERM\ntouch \"$0.ready\"\ncat > /dev/null\nsleep 0.5\ntouch \"$0.quit\"\n"
        .utf8
    )
    .write(to: slow)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slow.path)
    let (session, candidate) = try heldSession("s3")
    session.executableOverride = slow
    await session.spawn()
    #expect(session.isProcessRunning)
    // Signals before the trap would kill it; the test is about one that ignores them.
    let ready = slow.appendingPathExtension("ready").path
    for _ in 0..<100 where !FileManager.default.fileExists(atPath: ready) {
      try await Task.sleep(for: .milliseconds(10))
    }

    let reports = await SessionMoves.run(
      [candidate], to: b, locate: { $0 == "s3" ? session : nil }, liveIDs: { [] },
      host: { _ in "x" })
    #expect(reports == [SessionMoves.Report(title: "s3", outcome: .moved)])
    #expect(FileManager.default.fileExists(atPath: slow.appendingPathExtension("quit").path))
  }

  /// Typing in the session while its files move would resume it on the old account.
  @Test func aSessionCannotBePromptedWhileItsFilesMove() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let (session, candidate) = try heldSession("s4")
    let b = b
    let running = Task {
      await SessionMoves.run(
        [candidate], to: b, locate: { $0 == "s4" ? session : nil }, liveIDs: { [] },
        host: { _ in "x" },
        mover: { transcript, source, target in
          Thread.sleep(forTimeInterval: 0.4)
          return SessionMover.move(transcript: transcript, from: source, to: target)
        })
    }
    for _ in 0..<100 where !session.isMoving { try await Task.sleep(for: .milliseconds(10)) }
    #expect(session.isMoving)
    #expect(!session.canSend)
    session.send("too soon")
    await session.spawn()
    #expect(!session.isProcessRunning)

    #expect(await running.value == [SessionMoves.Report(title: "s4", outcome: .moved)])
    #expect(!session.isMoving)
    #expect(session.savedTarget?.accountDirectory == b.key)
  }

  /// The relocated target names the agent the candidate had.
  @Test func theRelocatedTargetKeepsItsAgent() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let (held, candidate) = try heldSession("s6")
    var claude = candidate
    claude.agent = .claude
    let reports = await SessionMoves.run(
      [claude], to: b, locate: { _ in held }, liveIDs: { [] }, host: { _ in "x" },
      mover: { _, _, _ in .moved })
    #expect(reports == [SessionMoves.Report(title: "s6", outcome: .moved)])
    #expect(held.savedTarget?.agent == .claude)
  }

  /// A row only watching the session, in this window or another, follows the files too.
  @Test func aWatchingRowFollowsTheMove() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let (held, candidate) = try heldSession("s5")
    let watcher = AgentSession(folder: root, resuming: held.savedTarget)
    let reports = await SessionMoves.run(
      [candidate], to: b, locate: { _ in nil }, liveIDs: { [] }, host: { _ in "x" },
      watchers: { $0 == "s5" ? [watcher] : [] })
    #expect(reports == [SessionMoves.Report(title: "s5", outcome: .moved)])
    #expect(watcher.savedTarget?.accountDirectory == b.key)
  }

  /// A runner session never moves between accounts: its account and its files are the
  /// runner's. Its row offers no move, and a move that finds it, by the id a transcript of
  /// this Mac's shares, leaves both where they are.
  @Test func movingARunnerSessionIsRefused() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let (session, candidate) = try heldSession("s6")
    session.runner = UUID().uuidString
    #expect(SessionMoves.candidate(for: ProjectSession(session: session)) == nil)

    let reports = await SessionMoves.run(
      [candidate], to: b, locate: { $0 == "s6" ? session : nil }, liveIDs: { [] },
      host: { _ in "x" })
    let name = try #require(session.runnerName)
    #expect(
      reports == [SessionMoves.Report(title: "s6", outcome: .failed(SessionMoves.onRunner(name)))])
    #expect(reports.first.map { SessionMoves.summary([$0], to: "B") }?.contains(name) == true)
    #expect(session.savedTarget?.accountDirectory == a.key)
    #expect(
      FileManager.default.fileExists(atPath: candidate.transcript.path(percentEncoded: false)))
  }
}

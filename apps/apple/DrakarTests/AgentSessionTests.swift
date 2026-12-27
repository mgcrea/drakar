import DrakarKit
import Foundation
import Testing

@testable import Drakar

/// A session against a stand-in `claude`: a script that writes whatever it is sent to a
/// file beside itself, so the order of the lines can be read back.
@MainActor
@Suite("A session started on demand")
struct AgentSessionTests {

  private let folder: URL
  private let fake: URL
  private var received: URL { fake.appendingPathExtension("stdin") }

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-session-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    fake = folder.appending(path: "claude")
    try Data("#!/bin/sh\ncat >> \"$0.stdin\"\n".utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
  }

  private func lines(count: Int) async throws -> [String] {
    for _ in 0..<50 {
      let text = (try? String(contentsOf: received, encoding: .utf8)) ?? ""
      let lines = text.split(separator: "\n").map(String.init)
      if lines.count >= count { return lines }
      try await Task.sleep(for: .milliseconds(100))
    }
    Issue.record("the stand-in received fewer than \(count) lines")
    return []
  }

  @Test func nothingRunsUntilTheFirstPrompt() {
    let session = AgentSession(folder: folder)
    #expect(session.phase == .idle)
    #expect(session.canSend)
    #expect(!session.isProcessRunning)
  }

  /// The prompt typed before the process exists goes out after `initialize`, never before.
  @Test func theFirstPromptFollowsInitialize() async throws {
    let session = AgentSession(folder: folder)
    session.executableOverride = fake
    session.send("hello")
    #expect(session.transcript.isRunning)
    let lines = try await lines(count: 2)
    session.stop()
    #expect(lines.first?.contains(#""subtype":"initialize""#) == true)
    // Followed by the request for a title from it.
    let prompt = lines.firstIndex { $0.contains(#""type":"user""#) }
    #expect(prompt.map { $0 > 0 && lines[$0].contains("hello") } == true)
  }

  /// The `initialize` reply reaches whoever keeps the project's skills.
  @Test func handsOnTheInitializeReply() async throws {
    let reply =
      #"{"type":"control_response","response":{"subtype":"success","request_id":"init-1","response":{"commands":[{"name":"check","description":"Fix it","argumentHint":""}]}}}"#
    let replying = folder.appending(path: "replying-claude")
    try Data("#!/bin/sh\nread line\necho '\(reply)'\ncat > /dev/null\n".utf8).write(to: replying)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: replying.path)

    let session = AgentSession(folder: folder)
    session.executableOverride = replying
    var received: JSONValue?
    session.onInitialized = { received = $0 }
    await session.spawn()
    defer { session.stop() }
    for _ in 0..<50 where received == nil {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(ProjectCapabilities.skills(fromInitialize: received)?.map(\.name) == ["check"])
  }

  /// What Settings › Agents picks reaches the process: the `claude` it runs and the
  /// account it runs under. Nothing else fails if the spawn stops reading them.
  @Test func runsTheClaudeAndAccountPickedInSettings() async throws {
    let picked = folder.appending(path: "picked-claude")
    try Data(
      "#!/bin/sh\nprintf '%s' \"$CLAUDE_CONFIG_DIR\" > \"$0.account\"\ncat > /dev/null\n".utf8
    )
    .write(to: picked)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: picked.path)
    let account = folder.appending(path: ".claude-picked", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)

    let suite = ScratchDefaults.name()
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.set(picked.path(percentEncoded: false), forKey: PreferenceKey.claudePath)
    defaults.set(account.path(percentEncoded: false), forKey: PreferenceKey.newSessionAccount)
    defer { ScratchDefaults.discard(suite) }

    let session = AgentSession(folder: folder)
    await ClaudeChoice.$testSuite.withValue(suite) { await session.spawn() }
    defer { session.stop() }
    #expect(session.executable == picked)
    #expect(session.account?.name == "picked")

    let written = picked.appendingPathExtension("account")
    var configDirectory: String?
    for _ in 0..<50 {
      configDirectory = try? String(contentsOf: written, encoding: .utf8)
      if configDirectory != nil { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    // No trailing slash: with one, the CLI reads the account as signed out.
    #expect(configDirectory == String(account.path(percentEncoded: false).dropLast()))
  }

  /// A restored window whose transcript is gone still opens, and says why it cannot resume.
  @Test func aMissingTranscriptStopsWithAReason() async {
    let target = ResumeTarget(
      sessionID: "gone", cwd: folder.path(percentEncoded: false),
      file: folder.appending(path: "gone.jsonl").path(percentEncoded: false),
      accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false)
    let session = AgentSession(folder: folder, resuming: target)
    await session.loadHistory()
    guard case .failed(let reason) = session.phase else {
      Issue.record("phase is \(session.phase)")
      return
    }
    #expect(reason.contains("transcript"))
  }

  @Test func historyLoadsWithoutAProcess() async throws {
    let file = folder.appending(path: "s1.jsonl")
    try Data(
      [
        #"{"type":"user","message":{"role":"user","content":"Make it so"}}"#,
        #"{"type":"ai-title","aiTitle":"Make it so"}"#,
      ].joined(separator: "\n").appending("\n").utf8
    ).write(to: file)
    let target = ResumeTarget(
      sessionID: "s1", cwd: folder.path(percentEncoded: false),
      file: file.path(percentEncoded: false),
      accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false)
    let session = AgentSession(folder: folder, resuming: target)
    await session.loadHistory()
    #expect(session.title == "Make it so")
    #expect(session.phase == .idle)
    #expect(session.savedTarget == target)
  }

  /// Resuming a session idle past its cache says the next message re-caches it; a session
  /// another process runs sends nothing from here, so says nothing.
  @Test func aColdHistoryIsNotedWhereTheNextMessageGoesFrom() async throws {
    let file = folder.appending(path: "cold.jsonl")
    try Data(
      [
        #"{"type":"user","timestamp":"2026-01-01T10:00:00.000Z","message":{"role":"user","content":"Hi"}}"#,
        #"{"type":"assistant","timestamp":"2026-01-01T10:00:04.000Z","message":{"id":"m1","model":"claude-opus-5-5","content":[{"type":"text","text":"Hello"}],"usage":{"input_tokens":3,"cache_creation_input_tokens":20000,"cache_read_input_tokens":0,"output_tokens":9,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":20000}}}}"#,
      ].joined(separator: "\n").appending("\n").utf8
    ).write(to: file)
    let target = ResumeTarget(
      sessionID: "cold", cwd: folder.path(percentEncoded: false),
      file: file.path(percentEncoded: false),
      accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false)

    let session = AgentSession(folder: folder, resuming: target)
    await session.loadHistory()
    guard case .notice(let note)? = session.transcript.entries.last?.kind else {
      Issue.record("last entry is \(String(describing: session.transcript.entries.last))")
      return
    }
    #expect(note.hasPrefix("Idle "))
    #expect(note.hasSuffix("re-cache about 20k tokens."))

    let elsewhere = AgentSession(folder: folder, resuming: target)
    elsewhere.isReadOnly = true
    await elsewhere.loadHistory()
    #expect(elsewhere.transcript.entries.last?.kind == .text("Hello"))
  }

  @Test func aReadOnlySessionSendsNothing() {
    let session = AgentSession(folder: folder)
    session.isReadOnly = true
    #expect(!session.canSend)
    session.send("hello")
    #expect(session.transcript.entries.isEmpty)
  }

  /// A prompt typed while the history is still being read is kept, after that history.
  @Test func aPromptDuringTheHistoryLoadIsKept() async throws {
    let file = folder.appending(path: "s2.jsonl")
    try Data(
      #"{"type":"user","message":{"role":"user","content":"Earlier"}}"#.appending("\n").utf8
    ).write(to: file)
    let target = ResumeTarget(
      sessionID: "s2", cwd: folder.path(percentEncoded: false),
      file: file.path(percentEncoded: false),
      accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false)
    let session = AgentSession(folder: folder, resuming: target)
    session.executableOverride = fake
    async let load: Void = session.loadHistory()
    session.send("hello")
    await load
    let lines = try await lines(count: 2)
    session.stop()
    #expect(session.transcript.entries.count == 2)
    #expect(lines.first?.contains(#""subtype":"initialize""#) == true)
    #expect(lines.last?.contains("hello") == true)
  }

  /// A session reopened on a question its process never got the answer to.
  private func sessionAskingEarlier(_ id: String) throws -> AgentSession {
    let file = folder.appending(path: "\(id).jsonl")
    try Data(
      #"{"type":"assistant","message":{"id":"m","content":[{"type":"tool_use","id":"t","name":"AskUserQuestion","input":{"questions":[{"question":"Which file?","options":[{"label":"a.txt"},{"label":"b.txt"}],"multiSelect":false}]}}],"stop_reason":"tool_use"}}"#
        .appending("\n").utf8
    ).write(to: file)
    let target = ResumeTarget(
      sessionID: id, cwd: folder.path(percentEncoded: false),
      file: file.path(percentEncoded: false),
      accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false)
    return AgentSession(folder: folder, resuming: target)
  }

  /// The question is offered again, as the extension offers it, and answered by a prompt the
  /// resumed process reads as the answer; the question then reads as answered.
  @Test func anEarlierQuestionIsAnsweredByAPrompt() async throws {
    let session = try sessionAskingEarlier("s3")
    session.executableOverride = fake
    await session.loadHistory()
    #expect(session.earlierQuestion?.id == "t")
    session.answerEarlierQuestion(["Which file?": "b.txt"])
    let lines = try await lines(count: 2)
    session.stop()
    #expect(
      lines.last?.contains(#"Answering your earlier question \"Which file?\": b.txt"#) == true)
    #expect(session.earlierQuestion == nil)
    #expect(session.transcript.unansweredQuestion == nil)
  }

  @Test func aDismissedEarlierQuestionIsNotOfferedAgain() async throws {
    let session = try sessionAskingEarlier("s4")
    await session.loadHistory()
    session.dismissEarlierQuestion()
    #expect(session.earlierQuestion == nil)
    #expect(session.transcript.unansweredQuestion?.id == "t")
  }

  /// Another process has the session: the question is its to answer.
  @Test func aReadOnlySessionOffersNoEarlierQuestion() async throws {
    let session = try sessionAskingEarlier("s5")
    await session.loadHistory()
    session.isReadOnly = true
    #expect(session.earlierQuestion == nil)
  }

  /// An ended session starts again on the next prompt.
  @Test func anEndedSessionStartsAgain() async throws {
    let session = AgentSession(folder: folder)
    session.executableOverride = fake
    // Each start writes `initialize`, `get_settings`, `set_peer_delivery`, then the prompt.
    session.send("one")
    _ = try await lines(count: 4)
    session.stop()
    #expect(!session.isProcessRunning)
    #expect(session.canSend)
    session.send("two")
    let lines = try await lines(count: 8)
    session.stop()
    #expect(lines.filter { $0.contains(#""subtype":"initialize""#) }.count == 2)
  }

  /// Sends a first prompt and holds its spawn in the last of its awaits, until the closure
  /// given back is called.
  private func startHeld(_ session: AgentSession) async -> () -> Void {
    let (reached, reach) = AsyncStream.makeStream(of: Void.self)
    let (opened, open) = AsyncStream.makeStream(of: Void.self)
    session.makeTransport = { configuration in
      reach.finish()
      for await _ in opened {}
      return AgentProcess(configuration)
    }
    session.send("hello")
    for await _ in reached {}
    #expect(session.phase == .starting)
    return { open.finish() }
  }

  /// Nothing reached the stand-in: no process was started, or none was written to.
  private func expectNothingStarted(_ session: AgentSession) async throws {
    try await Task.sleep(for: .seconds(1))
    #expect(!session.isProcessRunning)
    #expect(!FileManager.default.fileExists(atPath: received.path(percentEncoded: false)))
  }

  /// A window closed right after its first prompt leaves no `claude` behind.
  @Test func aStopBeforeTheSpawnRunsStartsNothing() async throws {
    let session = AgentSession(folder: folder)
    session.executableOverride = fake
    // Warm the shared shell environment so the start's awaits don't count against the 1 s window.
    _ = await AgentSession.environment.value
    session.send("hello")
    session.stop()
    try await expectNothingStarted(session)
  }

  /// Closed while the spawn waited on the history or the shell's environment.
  @Test func aStopDuringTheStartStartsNothing() async throws {
    let session = AgentSession(folder: folder)
    session.executableOverride = fake
    let goOn = await startHeld(session)
    session.stop()
    goOn()
    try await expectNothingStarted(session)
    #expect(session.phase == .exited(status: 0))
  }

  /// Another process opened the session while this one was starting: it is followed, never
  /// written to.
  @Test func aSessionOpenedElsewhereDuringTheStartIsNotWritten() async throws {
    let session = AgentSession(folder: folder)
    session.executableOverride = fake
    let goOn = await startHeld(session)
    session.isReadOnly = true
    goOn()
    try await expectNothingStarted(session)
    #expect(session.phase == .idle)
    #expect(!session.transcript.isRunning)
  }

  /// A restored row live in a terminal, prompted before the monitor read the registries:
  /// the account's own registry refuses the resume.
  @Test func aSessionLiveInAnotherProcessIsNotResumed() async throws {
    let account = folder.appending(path: ".claude-other", directoryHint: .isDirectory)
    let sessions = account.appending(path: "sessions", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    let pid = getpid()
    try Data(#"{"pid":\#(pid),"sessionId":"s-live","entrypoint":"cli","status":"idle"}"#.utf8)
      .write(to: sessions.appending(path: "\(pid).json"))
    let file = folder.appending(path: "s-live.jsonl")
    try Data(
      #"{"type":"user","message":{"role":"user","content":"Earlier"}}"#.appending("\n").utf8
    ).write(to: file)
    let target = ResumeTarget(
      sessionID: "s-live", cwd: folder.path(percentEncoded: false),
      file: file.path(percentEncoded: false),
      accountDirectory: account.path(percentEncoded: false), accountIsDefault: false)
    let session = AgentSession(folder: folder, resuming: target)
    session.executableOverride = fake
    await session.loadHistory()
    // Warm the shared shell environment so the start's awaits don't count against the 1 s window.
    _ = await AgentSession.environment.value
    session.send("hello")
    try await expectNothingStarted(session)
    #expect(session.isReadOnly)
    #expect(!session.canSend)
  }

  /// A new session ended during its first turn has no saved target yet; its next prompt
  /// resumes it by the id `system/init` gave, rather than starting another.
  @Test func aFirstTurnThatNeverFinishedResumesItsOwnSession() async throws {
    let script = folder.appending(path: "claude-init")
    let initLine =
      #"{"type":"system","subtype":"init","cwd":"/tmp","session_id":"s-new","model":"m"}"#
    try Data(
      "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"$0.args\"\nprintf '%s\\n' '\(initLine)'\ncat > /dev/null\n"
        .utf8
    ).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let account = folder.appending(path: ".claude-new", directoryHint: .isDirectory)
    let project = account.appending(path: "projects/-tmp", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try Data(
      #"{"type":"user","message":{"role":"user","content":"one"}}"#.appending("\n").utf8
    ).write(to: project.appending(path: "s-new.jsonl"))

    let session = AgentSession(folder: folder)
    session.executableOverride = script
    session.accounts = { [ClaudeAccount(directory: account, isDefault: false)] }
    session.send("one")
    for _ in 0..<50 where session.sessionID != "s-new" {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(session.sessionID == "s-new")
    session.stop()
    #expect(session.savedTarget == nil)
    session.send("two")
    let args = script.appendingPathExtension("args")
    var runs: [String] = []
    for _ in 0..<50 {
      runs = ((try? String(contentsOf: args, encoding: .utf8)) ?? "").split(separator: "\n")
        .map(String.init)
      if runs.count >= 2 { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    session.stop()
    #expect(runs.count == 2)
    #expect(runs.first?.contains("--resume") == false)
    #expect(runs.last?.contains("--resume=s-new") == true)
    #expect(runs.last?.contains("--fork-session") == false)
  }

  /// A session started here has no target to resume: its cards find its subagents' files
  /// by the transcript its process writes, located by the id `system/init` gave while the
  /// first turn runs, and saved once it ends.
  @Test func aNewSessionsCardsFindItsTranscript() async throws {
    let script = folder.appending(path: "claude-turn")
    let initLine =
      #"{"type":"system","subtype":"init","cwd":"/tmp","session_id":"s-new","model":"m"}"#
    let resultLine =
      #"{"type":"result","subtype":"success","is_error":false,"result":"ok","session_id":"s-new"}"#
    // The turn ends once the test says so, with a file beside the script.
    let go = script.appendingPathExtension("go")
    try Data(
      "#!/bin/sh\nprintf '%s\\n' '\(initLine)'\nwhile [ ! -f \"$0.go\" ]; do sleep 0.1; done\nprintf '%s\\n' '\(resultLine)'\ncat > /dev/null\n"
        .utf8
    ).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let account = folder.appending(path: ".claude-new", directoryHint: .isDirectory)
    let project = account.appending(path: "projects/-tmp", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let file = project.appending(path: "s-new.jsonl")
    try Data(
      #"{"type":"user","message":{"role":"user","content":"one"}}"#.appending("\n").utf8
    ).write(to: file)

    let session = AgentSession(folder: folder)
    session.executableOverride = script
    session.accounts = { [ClaudeAccount(directory: account, isDefault: false)] }
    #expect(session.tasks.resolvedTranscriptFile() == nil)
    session.send("one")
    for _ in 0..<50 where session.sessionID != "s-new" {
      try await Task.sleep(for: .milliseconds(100))
    }
    defer { session.stop() }
    // Found without being kept, so what follows shows the session set it.
    #expect(session.tasks.locateTranscript()?.standardizedFileURL == file.standardizedFileURL)
    #expect(session.tasks.transcriptFile == nil)
    try Data().write(to: go)
    for _ in 0..<50 where session.transcript.turnEnd == nil {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(session.transcript.turnEnd == .completed)
    #expect(session.savedTarget != nil)
    // Set by the session itself once saved, not only found by a card that asked.
    #expect(session.tasks.transcriptFile?.standardizedFileURL == file.standardizedFileURL)
  }

  /// A Codex session has no subagent files to look for: its cards list no folder.
  @Test func aCodexSessionsCardsLookForNoFile() {
    let target = ResumeTarget(
      sessionID: "t-1", cwd: folder.path(percentEncoded: false),
      file: folder.appending(path: "t-1.jsonl").path(percentEncoded: false),
      accountDirectory: "/h", accountIsDefault: true, agent: .codex)
    let session = AgentSession(folder: folder, resuming: target)
    #expect(session.tasks.transcriptFile == nil)
    #expect(session.tasks.resolvedTranscriptFile() == nil)
  }

  /// A session started here and resumed by another process follows what that one writes,
  /// from where this window's process stopped: its own turns, already shown, aren't read
  /// again.
  @Test func aSessionStartedHereFollowsTheProcessThatResumedIt() async throws {
    let script = folder.appending(path: "claude-init")
    let initLine =
      #"{"type":"system","subtype":"init","cwd":"/tmp","session_id":"s-new","model":"m"}"#
    try Data("#!/bin/sh\nprintf '%s\\n' '\(initLine)'\ncat > /dev/null\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let account = folder.appending(path: ".claude-new", directoryHint: .isDirectory)
    let project = account.appending(path: "projects/-tmp", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let file = project.appending(path: "s-new.jsonl")
    try Data(
      #"{"type":"user","message":{"role":"user","content":"one"}}"#.appending("\n").utf8
    ).write(to: file)

    let session = AgentSession(folder: folder)
    session.executableOverride = script
    session.accounts = { [ClaudeAccount(directory: account, isDefault: false)] }
    session.send("one")
    for _ in 0..<50 where session.sessionID != "s-new" {
      try await Task.sleep(for: .milliseconds(100))
    }
    session.stop()
    session.isReadOnly = true
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(
      contentsOf: Data(
        (#"{"type":"user","message":{"role":"user","content":"from the terminal"}}"# + "\n").utf8)
    )
    try handle.close()
    session.catchUp()
    let prompts = session.transcript.entries.compactMap {
      if case .prompt(let text) = $0.kind { text } else { nil }
    }
    #expect(prompts == ["one", "from the terminal"])
  }

  /// With no process, the name goes into the transcript, where every list reads it.
  @Test func renamingAnIdleSessionWritesItsTranscript() async throws {
    let file = folder.appending(path: "s1.jsonl")
    try Data(
      [
        #"{"type":"user","message":{"role":"user","content":"Make it so"}}"#,
        #"{"type":"ai-title","aiTitle":"Make it so"}"#,
      ].joined(separator: "\n").appending("\n").utf8
    ).write(to: file)
    let target = ResumeTarget(
      sessionID: "s1", cwd: folder.path(percentEncoded: false),
      file: file.path(percentEncoded: false),
      accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false)
    let session = AgentSession(folder: folder, resuming: target)
    await session.loadHistory()

    #expect(session.rename(to: "  Mine "))
    #expect(session.title == "Mine")
    let account = ClaudeAccount(directory: folder, isDefault: false)
    #expect(SessionIndex.summary(of: file, account: account)?.title == "Mine")
  }

  /// A running process is told, by the id it gave, and writes the name itself.
  @Test func renamingARunningSessionTellsTheProcess() async throws {
    let script = folder.appending(path: "claude-init")
    let initLine =
      #"{"type":"system","subtype":"init","cwd":"/tmp","session_id":"s-run","model":"m"}"#
    try Data(
      "#!/bin/sh\nprintf '%s\\n' '\(initLine)'\ncat >> \"$0.stdin\"\n".utf8
    ).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let session = AgentSession(folder: folder)
    session.executableOverride = script
    session.send("hello")
    defer { session.stop() }
    for _ in 0..<50 where session.sessionID != "s-run" {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(session.rename(to: "Mine"))
    #expect(session.title == "Mine")
    let stdin = script.appendingPathExtension("stdin")
    var rename: String?
    for _ in 0..<50 where rename == nil {
      let text = (try? String(contentsOf: stdin, encoding: .utf8)) ?? ""
      rename = text.split(separator: "\n").map(String.init).first { $0.contains("rename_session") }
      if rename == nil { try await Task.sleep(for: .milliseconds(100)) }
    }
    #expect(rename?.contains(#""session_id":"s-run""#) == true)
    #expect(rename?.contains(#""title":"Mine""#) == true)
  }

  /// The person's first prompt asks the process for a title from it, as the extension asks;
  /// a session given a name asks for none.
  @Test func aFirstPromptAsksForATitle() async throws {
    func requests(named name: String?) async throws -> [String] {
      let script = folder.appending(path: "claude-title-\(name ?? "none")")
      let initLine =
        #"{"type":"system","subtype":"init","cwd":"/tmp","session_id":"s-title","model":"m"}"#
      try Data(
        "#!/bin/sh\nprintf '%s\\n' '\(initLine)'\ncat >> \"$0.stdin\"\n".utf8
      ).write(to: script)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
      let session = AgentSession(folder: folder)
      session.executableOverride = script
      if let name { #expect(session.rename(to: name)) }
      session.send("Fix the sidebar's sort")
      defer { session.stop() }
      let stdin = script.appendingPathExtension("stdin")
      var lines: [String] = []
      for _ in 0..<50 where !lines.contains(where: { $0.contains(#""type":"user""#) }) {
        try await Task.sleep(for: .milliseconds(100))
        lines =
          ((try? String(contentsOf: stdin, encoding: .utf8)) ?? "").split(separator: "\n")
          .map(String.init)
      }
      // The request follows the prompt, written by the same call.
      try await Task.sleep(for: .milliseconds(200))
      lines =
        ((try? String(contentsOf: stdin, encoding: .utf8)) ?? "").split(separator: "\n")
        .map(String.init)
      return lines.filter { $0.contains("generate_session_title") }
    }
    let asked = try await requests(named: nil)
    #expect(asked.count == 1)
    #expect(asked.first?.contains(#""description":"Fix the sidebar's sort""#) == true)
    #expect(asked.first?.contains(#""persist":true"#) == true)
    #expect(try await requests(named: "Mine").isEmpty)
  }

  /// A session with no transcript yet takes the name when it starts, once.
  @Test func aNameBeforeTheFirstPromptGoesOnTheCommandLine() async throws {
    let script = folder.appending(path: "claude-args")
    try Data("#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"$0.args\"\ncat > /dev/null\n".utf8)
      .write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let session = AgentSession(folder: folder)
    session.executableOverride = script
    #expect(session.rename(to: "Mine"))
    #expect(session.title == "Mine")
    var runs: [String] = []
    // Each run is read before it is stopped: the script may not have written it yet.
    for count in 1...2 {
      await session.spawn()
      for _ in 0..<50 {
        runs =
          ((try? String(contentsOf: script.appendingPathExtension("args"), encoding: .utf8))
          ?? "").split(separator: "\n").map(String.init)
        if runs.count >= count { break }
        try await Task.sleep(for: .milliseconds(100))
      }
      session.stop()
    }
    #expect(runs.count == 2)
    #expect(runs.first?.contains("--name=Mine") == true)
    #expect(runs.last?.contains("--name") == false)
  }

  @Test func aReadOnlySessionKeepsItsName() {
    let session = AgentSession(folder: folder)
    session.isReadOnly = true
    #expect(!session.rename(to: "Mine"))
    #expect(session.title == nil)
  }

  @Test func aMissingTranscriptDisablesTheComposer() async {
    let target = ResumeTarget(
      sessionID: "gone", cwd: folder.path(percentEncoded: false),
      file: folder.appending(path: "gone.jsonl").path(percentEncoded: false),
      accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false)
    let session = AgentSession(folder: folder, resuming: target)
    await session.loadHistory()
    #expect(!session.canSend)
  }
}

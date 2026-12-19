import DrakarKit
import Foundation
import Testing

@testable import Drakar

/// A Codex-featured backend over a `cat`: what the process echoes is read as `.unusable`,
/// once `fire()` writes a line to it.
@MainActor
private final class UnusableBackend: AgentBackend {
  let notFoundMessage = "not found"
  var features: AgentFeatures { .codex }
  private var process: (any ProcessTransport)?

  func launch(_ start: AgentStart) -> AgentLaunch {
    AgentLaunch(
      configuration: .init(
        executable: URL(filePath: "/bin/cat"), arguments: [], environment: [:],
        currentDirectory: start.folder),
      executable: URL(filePath: "/bin/cat"), account: nil)
  }

  func started(_ process: any ProcessTransport, then first: AgentCommand?) throws {
    self.process = process
  }

  func receive(_ line: AgentProcess.Line, from process: any ProcessTransport, at time: Date)
    -> BackendOutput
  {
    BackendOutput(signals: [.unusable("Not signed in")])
  }

  func send(_ command: AgentCommand, to process: any ProcessTransport) throws -> String? { nil }

  func locateTarget(sessionID: String, cwd: String, in accounts: [ClaudeAccount])
    -> ResumeTarget?
  { nil }

  func fire() throws { try process?.send(.object(["ping": .bool(true)])) }
}

@MainActor
@Suite("Codex sessions in a project")
struct CodexSessionsTests {
  /// A folder of its own, never the temporary folder itself: a project lists its folder's
  /// files on the main actor, and the temporary folder holds every test run's leftovers, which
  /// took seconds and stalled the suites running beside it.
  private let folder = FileManager.default.temporaryDirectory.appending(
    path: "drakar-codex-sessions-\(UUID().uuidString)", directoryHint: .isDirectory)

  init() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  @Test func aSessionTakesItsAgentFromItsTarget() {
    let target = ResumeTarget(
      sessionID: "t-1", cwd: folder.path(percentEncoded: false), file: "", accountDirectory: "/h",
      accountIsDefault: true, agent: .codex)
    #expect(AgentSession(folder: folder, resuming: target).agent == .codex)
    #expect(AgentSession(folder: folder).agent == .claude)
    #expect(AgentSession(folder: folder, agent: .codex).backend is CodexBackend)
  }

  /// Codex compacts itself without saying where: its context says so with no figure, and no
  /// mark on the bar. Claude Code's point comes only from its process's answer.
  @Test func codexCompactsNearTheLimitWithNoFigure() {
    let codex = AgentSession(folder: folder, agent: .codex).autoCompaction
    #expect(codex == .nearLimit)
    #expect(codex?.tokens == nil)
    #expect(
      codex?.sentence(formatting: String.init) == "Compacts itself near the end of the window")
    #expect(AgentSession(folder: folder).autoCompaction == nil)
    #expect(
      AutoCompaction.at(167_000).sentence(formatting: String.init) == "Compacts itself at 167000")
  }

  @Test func newSessionStartsTheAgentAsked() {
    let project = Project(folder: folder)
    #expect(project.newSession(agent: .codex).session.agent == .codex)
    #expect(project.newSession(agent: .claude).session.agent == .claude)
  }

  @Test func settingsDefaultsAreClaudesOnly() {
    ClaudeChoice.$testSuite.withValue(ScratchDefaults.name()) {
      ClaudeChoice.defaults.set("claude-opus-5-5", forKey: PreferenceKey.defaultModel)
      ClaudeChoice.defaults.set("high", forKey: PreferenceKey.defaultEffort)
      ClaudeChoice.defaults.set("acceptEdits", forKey: PreferenceKey.defaultMode)
      let codex = AgentSession(folder: folder, agent: .codex)
      #expect(codex.pickedModel == nil)
      #expect(codex.shownEffort == nil)
      #expect(codex.startingMode == nil)
      let claude = AgentSession(folder: folder, agent: .claude)
      #expect(claude.pickedModel == "claude-opus-5-5")
    }
  }

  @Test func codexHasADefaultModelOfItsOwn() {
    ClaudeChoice.$testSuite.withValue(ScratchDefaults.name()) {
      ClaudeChoice.defaults.set("claude-opus-5-5", forKey: PreferenceKey.defaultModel)
      ClaudeChoice.defaults.set("gpt-6.2-astra", forKey: PreferenceKey.codexDefaultModel)
      let codex = AgentSession(folder: folder, agent: .codex)
      let claude = AgentSession(folder: folder, agent: .claude)
      let agy = AgentSession(folder: folder, agent: .agy)
      #expect(codex.pickedModel == "gpt-6.2-astra")
      #expect(claude.pickedModel == "claude-opus-5-5")
      #expect(agy.pickedModel == nil)
      codex.setModel("gpt-6.1-sol")
      #expect(codex.pickedModel == "gpt-6.1-sol")
      #expect(ClaudeChoice.codexDefaultModel == "gpt-6.2-astra")
    }
  }

  @Test func codexHasADefaultModeOfItsOwn() {
    ClaudeChoice.$testSuite.withValue(ScratchDefaults.name()) {
      ClaudeChoice.defaults.set("plan", forKey: PreferenceKey.defaultMode)
      ClaudeChoice.defaults.set("bypassPermissions", forKey: PreferenceKey.codexDefaultMode)
      #expect(AgentSession(folder: folder, agent: .codex).startingMode == .bypass)
      #expect(AgentSession(folder: folder, agent: .claude).startingMode == .plan)
      // Bypass only while Settings allows it.
      ClaudeChoice.defaults.set(false, forKey: PreferenceKey.allowsBypass)
      #expect(AgentSession(folder: folder, agent: .codex).startingMode == nil)
      // A mode Codex doesn't offer is none.
      ClaudeChoice.defaults.set("plan", forKey: PreferenceKey.codexDefaultMode)
      #expect(ClaudeChoice.codexDefaultMode == nil)
    }
  }

  @Test func aCodexSessionForksUnderANewIdentity() {
    let project = Project(folder: folder)
    let item = project.newSession(agent: .codex)
    item.session.relocate(
      to: ResumeTarget(
        sessionID: "t-1", cwd: folder.path(percentEncoded: false), file: "",
        accountDirectory: "/h", accountIsDefault: true, agent: .codex))
    #expect(project.canFork(item))
    let copy = project.fork(item)
    #expect(copy !== item)
    #expect(copy.session.agent == .codex)
    #expect(copy.session.resuming?.sessionID == "t-1")
    #expect(copy.session.resuming?.forks == true)
    #expect(copy.session.savedTarget == nil)
    #expect(item.session.savedTarget?.forks != true)
  }

  /// A Codex target's account is a placeholder, never a Claude account to look up.
  @Test func aCodexSessionHasNoClaudeAccount() {
    let target = ResumeTarget(
      sessionID: "t-1", cwd: folder.path(percentEncoded: false), file: "", accountDirectory: "/h",
      accountIsDefault: true, agent: .codex)
    #expect(AgentSession(folder: folder, resuming: target).effectiveAccount == nil)
    var claude = target
    claude.agent = nil
    #expect(AgentSession(folder: folder, resuming: claude).effectiveAccount != nil)
  }

  /// Review Focus 5, the history half: a restored Codex session whose history cannot be read
  /// opens with a note and stays sendable.
  @Test func anUnreadableHistoryLeavesANoteAndTheSessionUsable() async {
    let target = ResumeTarget(
      sessionID: "t-1", cwd: folder.path(percentEncoded: false), file: "", accountDirectory: "/h",
      accountIsDefault: true, agent: .codex)
    let session = AgentSession(folder: folder, resuming: target)
    session.executableOverride = URL(filePath: "/nonexistent/codex")
    await session.loadHistory()
    #expect(session.hasLoadedHistory)
    #expect(session.canSend)
    #expect(
      session.transcript.entries.contains {
        if case .notice(let text) = $0.kind { text.contains("history") } else { false }
      })
  }

  /// A stand-in `codex app-server` that answers `thread/read` with `threadRead` (a result, or
  /// an error when it has one) and `thread/items/list` with `items`, then reads a restored
  /// session's history from it.
  private func restored(threadRead: String, items: String) async throws -> AgentSession {
    let script = folder.appending(path: "drakar-codex-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: script) }
    func reply(_ body: String) -> String { #"echo '{"id":'"$id"',\#(body)}'"# }
    let read = threadRead.hasPrefix(#""error""#) ? threadRead : #""result":\#(threadRead)"#
    try Data(
      """
      #!/bin/sh
      while read -r line; do
        id=$(printf '%s' "$line" | /usr/bin/sed -n 's/.*"id":\\([0-9.]*\\).*/\\1/p')
        case "$line" in
          *'"initialize"'*) \(reply(#""result":{}"#)) ;;
          *'"thread/read"'*) \(reply(read)) ;;
          *'"thread/items/list"'*) \(reply(#""result":\#(items)"#)) ;;
        esac
      done
      """.utf8
    ).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let target = ResumeTarget(
      sessionID: "t-1", cwd: folder.path(percentEncoded: false), file: "", accountDirectory: "/h",
      accountIsDefault: true, agent: .codex)
    let session = AgentSession(folder: folder, resuming: target)
    session.executableOverride = script
    await session.loadHistory()
    return session
  }

  private let oneTurn =
    #"{"data":[{"turnId":"turn-1","item":{"type":"userMessage","id":"u1","content":[{"type":"text","text":"hello"}]}}],"nextCursor":null}"#

  /// A restored Codex session is titled with its thread's name, as Codex stores it.
  @Test func aRestoredSessionTakesItsThreadsName() async throws {
    let session = try await restored(
      threadRead: #"{"thread":{"id":"t-1","name":"Pineapple"}}"#, items: oneTurn)
    #expect(session.transcript.customTitle == "Pineapple")
    #expect(session.transcript.entries.contains { $0.kind == .prompt("hello") })
  }

  /// The name is extra: a `thread/read` that fails still leaves the history, untitled.
  @Test func aHistoryLoadsWhenItsNameCannotBeRead() async throws {
    let session = try await restored(
      threadRead: #""error":{"code":-32600,"message":"no such thread"}"#, items: oneTurn)
    #expect(session.transcript.customTitle == nil)
    #expect(session.transcript.entries.contains { $0.kind == .prompt("hello") })
    #expect(
      !session.transcript.entries.contains {
        if case .notice(let text) = $0.kind { text.contains("could not be read") } else { false }
      })
  }

  /// An `.unusable` signal ends the session as an exit does: the process gone, the queue
  /// emptied, the reason in `phase`, and the window told it stopped.
  @Test func anUnusableSignalStopsTheSessionAndSaysSo() async throws {
    let backend = UnusableBackend()
    let session = AgentSession(folder: folder, agent: .codex, backend: backend)
    var stopped = 0
    session.onStopped = { stopped += 1 }
    session.send("first")
    for _ in 0..<50 where !session.isProcessRunning {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(session.isProcessRunning)
    // The first prompt is in the conversation once; only one sent mid-turn is queued.
    #expect(session.transcript.entries.filter { $0.kind == .prompt("first") }.count == 1)
    #expect(session.transcript.queuedPrompts.isEmpty)
    session.send("second")
    #expect(session.transcript.queuedPrompts.map(\.text) == ["second"])
    #expect(!session.transcript.entries.contains { $0.kind == .prompt("second") })

    try backend.fire()
    for _ in 0..<50 where session.phase != .failed("Not signed in") {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(session.phase == .failed("Not signed in"))
    #expect(!session.isProcessRunning)
    #expect(session.transcript.queuedPrompts.isEmpty)
    #expect(stopped == 1)
  }

  @Test func aCodexPillOffersCodexsModes() {
    let session = AgentSession(folder: folder, agent: .codex)
    let modes = SessionPills.offeredModes(session, models: nil)
    #expect(!modes.contains(.plan) && !modes.contains(.auto))
    #expect(modes.prefix(2) == [.ask, .acceptEdits])
  }

  @Test func aCodexPillNamesTheModelByItsListedName() {
    let session = AgentSession(folder: folder, agent: .codex)
    session.setModel("gpt-6.1-sol")
    let models = [
      ModelOption(value: "gpt-6.1-sol", resolvedModel: "gpt-6.1-sol", displayName: "GPT-6.1-Sol")
    ]
    #expect(SessionPills.modelLabel(for: session, in: models) == "GPT-6.1-Sol")
  }

  @Test func theOtherAgentIsTheOneNotDefault() {
    ClaudeChoice.$testSuite.withValue(ScratchDefaults.name()) {
      #expect(ClaudeChoice.defaultAgent == .claude)
      #expect(ClaudeChoice.defaultAgent.other == .codex)
      ClaudeChoice.defaults.set("codex", forKey: PreferenceKey.defaultAgent)
      #expect(ClaudeChoice.defaultAgent == .codex)
      #expect(ClaudeChoice.defaultAgent.other == .claude)
    }
  }
}

import DrakarKit
import Foundation
import SQLite3
import Testing

@testable import Drakar

@MainActor
@Suite("A project window's sessions")
struct ProjectTests {

  private let folder: URL

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-project-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  private func target(_ id: String, cwd: String? = nil) -> ResumeTarget {
    ResumeTarget(
      sessionID: id, cwd: cwd ?? folder.path(percentEncoded: false),
      file: folder.appending(path: "\(id).jsonl").path(percentEncoded: false),
      accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false)
  }

  @Test func attachingOpensTheSessionRightOfTheShownOneAndSelectsIt() {
    let project = Project(folder: folder)
    let first = project.attach(target("a"))
    let second = project.attach(target("b"))
    #expect(project.sessions.map(\.id) == [first.id, second.id])
    #expect(project.selectedID == second.id)
  }

  /// One writer per transcript: attaching what is already here selects it.
  @Test func attachingTwiceSelectsTheOneAlreadyHere() {
    let project = Project(folder: folder)
    let first = project.attach(target("a"))
    _ = project.attach(target("b"))
    let again = project.attach(target("a"))
    #expect(again.id == first.id)
    #expect(project.sessions.count == 2)
    #expect(project.selectedID == first.id)
  }

  @Test func theAttachedListSurvivesARelaunch() throws {
    let project = Project(folder: folder)
    _ = project.attach(target("a"))
    _ = project.attach(target("b"))
    _ = project.newSession()  // no id yet: not restorable, and not stored
    project.select(project.sessions[1])  // b
    let stored = try JSONDecoder().decode(
      StoredProject.self, from: JSONEncoder().encode(project.stored))
    let restored = Project(folder: folder, restoring: stored)
    #expect(restored.sessions.map(\.sessionID) == ["a", "b"])
    #expect(restored.selected?.sessionID == "b")
    #expect(restored.sessions.allSatisfy { !$0.session.isProcessRunning })
  }

  @Test func aForkIsANewRowBesideTheOriginal() {
    let project = Project(folder: folder)
    let original = project.attach(target("a"), watching: true, readOnly: true)
    let fork = project.fork(original)
    #expect(project.sessions.count == 2)
    #expect(fork.session.resuming?.forks == true)
    #expect(!fork.session.isReadOnly)
    #expect(original.session.isReadOnly)
  }

  /// Each copy is numbered after its original's title, a copy of a copy as the next one.
  @Test func forksAreNumberedAfterTheirOriginal() async throws {
    try Data(
      [
        #"{"type":"user","cwd":"/w","message":{"role":"user","content":"go"}}"#,
        #"{"type":"ai-title","aiTitle":"Pineapple"}"#,
      ].joined(separator: "\n").appending("\n").utf8
    ).write(to: folder.appending(path: "a.jsonl"))
    let project = Project(folder: folder)
    let original = project.attach(target("a"))
    await original.session.loadHistory()

    let first = project.fork(original)
    let second = project.fork(original)
    let third = project.fork(first)
    #expect(first.displayTitle == "Pineapple (fork)")
    #expect(second.displayTitle == "Pineapple (fork #2)")
    #expect(third.displayTitle == "Pineapple (fork #3)")
    #expect(original.displayTitle == "Pineapple")
  }

  /// A row whose title is not known yet has nothing to number: the CLI keeps the copied one.
  @Test func aForkOfAnUntitledRowTakesNoName() {
    let project = Project(folder: folder)
    let fork = project.fork(project.attach(target("a")))
    #expect(fork.session.title == nil)
  }

  /// A session opened from Elsewhere or Ended is looked at there, not made the window's
  /// own, until it is taken over: prompted, or attached.
  @Test func aWatchedSessionStaysOutOfTheWindowUntilTakenOver() {
    let project = Project(folder: folder)
    let own = project.attach(target("a"))
    let watched = project.attach(target("b"), watching: true)
    #expect(watched.isWatching && !watched.session.isReadOnly)
    #expect(project.held.map(\.id) == [own.id])
    #expect(project.stored.sessions.map(\.sessionID) == ["a"])
    #expect(project.stored.selected == nil)
    let window = UUID()
    OpenSessions.shared.register(project, window: window)
    defer { OpenSessions.shared.unregister(window: window) }
    #expect(OpenSessions.shared.locate("b") == nil)
    #expect(project.attach(target("b"), watching: true).isWatching)
    project.select(own)
    project.attach(target("b"))
    #expect(!watched.isWatching)
    #expect(project.held.map(\.id) == [own.id, watched.id])
    #expect(project.stored.sessions.map(\.sessionID) == ["a", "b"])
  }

  /// Nothing to copy before the first finished turn, and nothing whole during one.
  @Test func onlyASessionWithATranscriptAndNoTurnRunningForks() throws {
    let project = Project(folder: folder)
    let fresh = project.newSession(agent: .claude)
    #expect(!project.canFork(fresh))
    #expect(!project.canForkSelected)
    #expect(project.offersFork(fresh))
    #expect(project.forkRefusal(for: fresh) == "Nothing to fork until the first turn ends")
    project.forkSelected()
    #expect(project.sessions.count == 1)

    let script = folder.appending(path: "claude")
    try Data("#!/bin/sh\ncat > /dev/null\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    project.executableOverride = script
    let attached = project.attach(target("a"))
    defer { project.stopAll() }
    #expect(project.canForkSelected)
    #expect(project.forkRefusal(for: attached) == nil)
    attached.session.send("hello")
    #expect(attached.session.transcript.isRunning)
    #expect(!project.canForkSelected)
    #expect(project.forkRefusal(for: attached) == "Fork once this turn ends (⇧⌘D)")
  }

  @Test func restoresTeamsWithTheirLeadIDsAndIndependentForks() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let store = TeamStore(defaults: UserDefaults(suiteName: suite)!)
    var alpha = AgentTeam()
    alpha.research = TeamWorker(agent: .codex)
    let beta = AgentTeam()
    store.teams = [alpha, beta]
    let project = Project(folder: folder)
    let lead = project.attach(target("a"))
    lead.teamID = alpha.id
    // Told of its team, so it is owed the notice once the team is gone.
    #expect(lead.teamInstructions(for: "Start", store: store) != nil)
    project.forkSelected()
    project.selected?.teamID = beta.id
    project.attach(target("b")).teamID = nil
    let data = try JSONEncoder().encode(project.stored)
    let saved = try JSONDecoder().decode(StoredProject.self, from: data)
    let restored = Project(folder: folder, restoring: saved, teamStore: store)
    let tab = try #require(restored.sessions.first)
    #expect(tab.teamID == alpha.id)
    #expect(restored.sessions.last?.teamID == beta.id)
    #expect(restored.selected?.teamID == nil)
    let prompt = try #require(tab.teamInstructions(for: "Work", store: store))
    #expect(prompt.contains(lead.memberID.uuidString))
    #expect(restored.sessions.last?.memberID != lead.memberID)
    store.teams = [beta]
    let deleted = Project(folder: folder, restoring: saved, teamStore: store)
    let solo = try #require(deleted.sessions.first)
    #expect(solo.teamID == nil)
    #expect(solo.teamInstructions(for: "/help", store: store) == nil)
    #expect(solo.teamInstructions(for: "Work", store: store)?.contains("Solo") == true)
    #expect(solo.teamInstructions(for: "More", store: store) == nil)
    #expect(deleted.stored.teamSelections == nil)
  }

  @Test func restoredWorkersAndRunnerTabsCannotInheritTeams() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let store = TeamStore(defaults: UserDefaults(suiteName: suite)!)
    let team = AgentTeam()
    store.teams = [team]
    var saved = StoredProject(sessions: [target("a")], selected: "a")
    saved.teamSelections = ["a": StoredTeamSelection(teamID: team.id)]
    let remote = Project(folder: folder, runner: "remote", restoring: saved, teamStore: store)
    #expect(try #require(remote.selected).teamID == nil)
    saved.startedBy = ["a": StartedBy(sessionID: "parent")]
    let local = Project(folder: folder, restoring: saved, teamStore: store)
    #expect(try #require(local.selected).teamID == nil)
    #expect(local.stored.teamSelections == nil)
  }

  @Test func newSessionsLeadTheDefaultTeam() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = UserDefaults(suiteName: suite)!
    let store = TeamStore(defaults: defaults)
    let team = AgentTeam()
    store.teams = [team]
    #expect(Project(folder: folder, teamStore: store).newSession().teamID == nil)
    store.defaultTeamID = team.id
    #expect(TeamStore(defaults: defaults).defaultTeamID == team.id)
    let project = Project(folder: folder, teamStore: store)
    #expect(project.newSession().teamID == team.id)
    #expect(project.newSession(leadsDefaultTeam: false).teamID == nil)
    let remote = Project(folder: folder, runner: "remote", teamStore: store)
    #expect(remote.newSession().teamID == nil)
    store.teams = []
    #expect(project.newSession().teamID == nil)
  }

  @Test func keepsPendingSoloNoticeAcrossRestart() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let store = TeamStore(defaults: UserDefaults(suiteName: suite)!)
    let team = AgentTeam()
    store.teams = [team]
    let project = Project(folder: folder)
    let tab = project.attach(target("a"))
    tab.teamID = team.id
    _ = tab.teamInstructions(for: "Work", store: store)
    tab.teamID = nil
    let restored = Project(folder: folder, restoring: project.stored, teamStore: store)
    let solo = try #require(restored.selected)
    #expect(solo.teamID == nil)
    #expect(solo.teamInstructions(for: "Work", store: store)?.contains("Solo") == true)
    #expect(restored.stored.teamSelections == nil)
  }

  @Test func forkingTheSelectedSessionShowsTheCopy() {
    let project = Project(folder: folder)
    let original = project.attach(target("a"))
    project.forkSelected()
    #expect(project.sessions.count == 2)
    #expect(project.selectedID != original.id)
    #expect(project.selected?.session.resuming?.forks == true)
  }

  /// A session attached with `ask` as what its file's newest turn ended on, and a `claude`
  /// that takes prompts and says nothing.
  private func asking(_ ask: ClosingAsk, in project: Project) throws -> ProjectSession {
    let script = folder.appending(path: "claude")
    try Data("#!/bin/sh\ncat > /dev/null\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    project.executableOverride = script
    let item = project.attach(target("a"))
    var summary = SessionSummary(
      sessionID: "a", account: ClaudeAccount(directory: folder, isDefault: false),
      file: folder.appending(path: "a.jsonl"), modified: .now, size: 1)
    summary.closingAsk = ask
    summary.closingMessageID = "m1"
    item.preview = summary
    return item
  }

  /// A question dismissed while its session was live elsewhere stays dismissed once that
  /// process exits and the watched row can send again: whether it was dismissed before the
  /// row was opened here or while it was watched.
  @Test func aQuestionDismissedElsewhereStaysDismissedOnceItsProcessExits() throws {
    var elsewhere = SessionSummary(
      sessionID: "a", account: ClaudeAccount(directory: folder, isDefault: false),
      file: folder.appending(path: "a.jsonl"), modified: .now, size: 1)
    elsewhere.closingAsk = ClosingAsk(kind: .question, text: "Want me to push?")
    elsewhere.closingMessageID = "m1"
    for dismissedFirst in [true, false] {
      let project = Project(folder: folder)
      if dismissedFirst { project.dismissAsk(elsewhere) }
      let item = project.attach(target("a"), watching: true, readOnly: true)
      item.preview = elsewhere
      if !dismissedFirst { project.dismissAsk(elsewhere) }
      item.session.isReadOnly = false
      #expect(item.closingAsk == nil, "dismissed first: \(dismissedFirst)")
    }
  }

  @Test func yesAnswersAYesOrNoQuestion() throws {
    let project = Project(folder: folder)
    let item = try asking(
      ClosingAsk(kind: .question, text: "Does this look right?", isYesOrNo: true), in: project)
    defer { project.stopAll() }
    item.draft = "half a thought"
    #expect(project.yesOrNoSelected?.text == "Does this look right?")
    project.answerYesSelected()
    #expect(item.session.transcript.entries.last?.headline == "Yes")
    #expect(item.draft == "half a thought")
    #expect(project.yesOrNoSelected == nil)
  }

  /// A "No" mostly comes with what to do instead: it starts the reply.
  @Test func noStartsTheReply() throws {
    let project = Project(folder: folder)
    let item = try asking(
      ClosingAsk(kind: .question, text: "Want me to push?", isYesOrNo: true), in: project)
    defer { project.stopAll() }
    project.answerNoSelected()
    #expect(item.draft == "No, ")
    #expect(item.focusRequest == 1)
    #expect(item.session.transcript.entries.isEmpty)
    project.answerNoSelected(bare: true)
    #expect(item.session.transcript.entries.last?.headline == "No")
  }

  @Test func aQuestionThatNeedsWordsHasNoYesOrNo() throws {
    let project = Project(folder: folder)
    let item = try asking(ClosingAsk(kind: .question, text: "Which option?"), in: project)
    defer { project.stopAll() }
    #expect(project.yesOrNoSelected == nil)
    project.answerYesSelected()
    project.answerNoSelected()
    #expect(item.session.transcript.entries.isEmpty)
    #expect(item.draft.isEmpty)
  }

  @Test func aForkOfAWatchedSessionIsTheWindowsOwn() {
    let project = Project(folder: folder)
    let watched = project.attach(target("a"), watching: true, readOnly: true)
    let fork = project.fork(watched)
    #expect(project.held.map(\.id) == [fork.id])
    #expect(watched.isWatching)
  }

  /// `id`'s transcript: two prompts and their replies, as Claude Code writes them.
  private func writeTwoPrompts(_ id: String) throws {
    let lines = [
      #"{"type":"user","uuid":"p-1","parentUuid":null,"message":{"role":"user","content":"First"}}"#,
      #"{"type":"assistant","uuid":"r-1","parentUuid":"p-1","message":{"id":"m-1","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"One."}],"stop_reason":"end_turn"}}"#,
      #"{"type":"user","uuid":"p-2","parentUuid":"r-1","message":{"role":"user","content":"Second"}}"#,
      #"{"type":"assistant","uuid":"r-2","parentUuid":"p-2","message":{"id":"m-2","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"Two."}],"stop_reason":"end_turn"}}"#,
    ]
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(
      to: folder.appending(path: "\(id).jsonl"))
  }

  /// A fork from a prompt resumes at the message before it, shows the history up to there,
  /// and has the prompt's text waiting in its composer.
  @Test func forkFromAPromptEndsBeforeIt() async throws {
    try writeTwoPrompts("a")
    let project = Project(folder: folder)
    let original = project.attach(target("a"))
    let fork = try #require(await project.fork(original, from: "p-2", text: "Second"))
    #expect(fork.id != original.id)
    #expect(project.selectedID == fork.id)
    #expect(fork.session.resuming?.forks == true)
    #expect(fork.session.resuming?.sessionID == "a")
    #expect(fork.session.resuming?.resumeAt == "r-1")
    #expect(fork.draft == "Second")
    await fork.session.loadHistory()
    #expect(fork.session.transcript.entries.map(\.kind) == [.prompt("First"), .text("One.")])
    let launch = ClaudeBackend().launch(
      AgentStart(
        folder: folder, resuming: fork.session.resuming, environment: [:],
        executableOverride: URL(filePath: "/bin/echo"), allowsBypass: false))
    #expect(launch.configuration?.arguments.contains("--resume-session-at=r-1") == true)
  }

  /// A fork writes no transcript until its first turn: kept by its target and draft, it comes
  /// back after a relaunch beside its original, still forking at the same message.
  @Test func anUnsentForkSurvivesARelaunch() async throws {
    try writeTwoPrompts("a")
    let project = Project(folder: folder)
    let original = project.attach(target("a"))
    let fork = try #require(await project.fork(original, from: "p-2", text: "Second"))
    let whole = project.fork(original)
    whole.draft = ""
    let stored = try JSONDecoder().decode(
      StoredProject.self, from: JSONEncoder().encode(project.stored))
    let restored = Project(folder: folder, restoring: stored)
    #expect(restored.sessions.count == 3)
    let forks = restored.sessions.filter { $0.session.resuming?.forks == true }
    #expect(forks.count == 2)
    let fromPrompt = try #require(forks.first { $0.session.resuming?.resumeAt == "r-1" })
    #expect(fromPrompt.session.resuming?.sessionID == "a")
    #expect(fromPrompt.draft == fork.draft)
    #expect(forks.contains { $0.session.resuming?.resumeAt == nil && $0.draft.isEmpty })
  }

  /// Nothing comes before the first prompt: a new session in the same folder, picked as the
  /// original was, with the prompt's text in its composer.
  @Test func forkFromTheFirstPromptIsANewSession() async throws {
    try writeTwoPrompts("a")
    let project = Project(folder: folder)
    let original = project.attach(target("a"))
    original.session.setMode(.plan)
    original.session.setModel("opus")
    let fork = try #require(await project.fork(original, from: "p-1", text: "First"))
    #expect(fork.id != original.id)
    #expect(project.selectedID == fork.id)
    #expect(fork.session.resuming == nil)
    #expect(fork.session.agent == .claude)
    #expect(fork.session.folder == original.session.folder)
    #expect(fork.draft == "First")
    #expect(fork.session.modePick == .plan)
    #expect(fork.session.modelPick == "opus")
  }

  /// During a turn a prompt's fork still cuts before finished turns only: from an earlier
  /// prompt it is made as with no turn running, its text in the copy's composer, the
  /// original's turn going on.
  @Test func aForkFromAnEarlierPromptDuringATurn() async throws {
    try writeTwoPrompts("a")
    let script = folder.appending(path: "claude")
    try Data("#!/bin/sh\ncat > /dev/null\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let project = Project(folder: folder)
    project.executableOverride = script
    let attached = project.attach(target("a"))
    defer { project.stopAll() }
    await attached.session.loadHistory()
    attached.session.send("Third")
    #expect(attached.session.transcript.isRunning)
    let third = try #require(attached.session.transcript.lastPrompt?.messageID)
    #expect(attached.session.promptsTakenDuringTurn.isEmpty)
    #expect(project.canForkFrom(attached, at: "p-2"))
    #expect(project.canForkFrom(attached, at: third))
    let fork = try #require(await project.fork(attached, from: "p-2", text: "Second"))
    #expect(fork.id != attached.id)
    #expect(fork.session.resuming?.forks == true)
    #expect(fork.session.resuming?.resumeAt == "r-1")
    #expect(fork.draft == "Second")
    #expect(attached.session.transcript.isRunning)
    // Before the first prompt: a new session with its text, as with no turn running.
    let fresh = try #require(await project.fork(attached, from: "p-1", text: "First"))
    #expect(fresh.session.resuming == nil)
    #expect(fresh.draft == "First")
    #expect(project.sessions.count == 3)
  }

  /// A prompt taken during a turn is not forked from: the cut before it would end mid-turn.
  /// Every other is, whatever opened the turn and whenever the history is read.
  @Test func noForkFromAPromptTakenDuringTheTurn() async throws {
    try writeTwoPrompts("a")
    // Takes a prompt holding "steer" into its turn, which never ends.
    let script = folder.appending(path: "claude")
    let body = #"""
      #!/bin/sh
      while IFS= read -r line; do
        case "$line" in
          *steer*)
            uuid=$(printf '%s' "$line" | sed -n 's/.*"uuid":"\([^"]*\)".*/\1/p')
            printf '{"type":"command_lifecycle","command_uuid":"%s","state":"started"}\n' "$uuid"
            ;;
        esac
      done

      """#
    try Data(body.utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let project = Project(folder: folder)
    project.executableOverride = script
    let attached = project.attach(target("a"))
    defer { project.stopAll() }
    // Sent before the history is read: its prompts are forked from all the same.
    attached.session.send("hello")
    #expect(attached.session.transcript.isRunning)
    #expect(project.canForkFrom(attached, at: "p-2"))
    for _ in 0..<50 where !attached.session.canQueue {
      try await Task.sleep(for: .milliseconds(100))
    }
    attached.session.send("steer")
    let queued = try #require(attached.session.transcript.queuedPrompts.first?.uuid)
    for _ in 0..<50 where !attached.session.promptsTakenDuringTurn.contains(queued) {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(attached.session.promptsTakenDuringTurn == [queued])
    #expect(!project.canForkFrom(attached, at: queued))
    #expect(project.canForkFrom(attached, at: "p-2"))
    // Still offered, for the prompt's menu to show it disabled.
    #expect(project.offersForkFrom(attached))
    #expect(await project.fork(attached, from: queued, text: "steer") == nil)
    #expect(project.sessions.count == 1)
  }

  /// A fork taken during a turn copies the session as it was before it: resumed at the
  /// message before the prompt that opened the turn, its composer empty.
  @Test func aForkDuringATurnEndsBeforeIt() async throws {
    try writeTwoPrompts("a")
    let script = folder.appending(path: "claude")
    try Data("#!/bin/sh\ncat > /dev/null\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let project = Project(folder: folder)
    project.executableOverride = script
    let attached = project.attach(target("a"))
    defer { project.stopAll() }
    await attached.session.loadHistory()
    attached.session.send("Third")
    #expect(attached.session.transcript.isRunning)
    let prompt = try #require(attached.session.transcript.lastPrompt?.messageID)
    #expect(project.midTurnForkPrompt(attached) == prompt)
    #expect(project.canFork(attached))
    #expect(project.forkRefusal(for: attached) == nil)
    // The CLI writes the prompt's line as the turn opens.
    let file = folder.appending(path: "a.jsonl")
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(
      contentsOf: Data(
        (#"{"type":"user","uuid":"\#(prompt)","parentUuid":"r-2","message":{"role":"user","content":"Third"}}"#
          + "\n").utf8))
    try handle.close()
    let fork = try #require(await project.fork(attached, before: prompt))
    #expect(fork.id != attached.id)
    #expect(fork.session.resuming?.forks == true)
    #expect(fork.session.resuming?.resumeAt == "r-2")
    #expect(fork.draft.isEmpty)
    #expect(attached.session.transcript.isRunning)
  }

  /// The first turn has nothing before it to copy: the fork waits for it to end.
  @Test func noForkDuringTheFirstTurn() throws {
    let script = folder.appending(path: "claude")
    try Data("#!/bin/sh\ncat > /dev/null\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let project = Project(folder: folder)
    project.executableOverride = script
    let first = project.attach(target("a"))
    defer { project.stopAll() }
    first.session.send("hello")
    #expect(project.midTurnForkPrompt(first) == nil)
    #expect(!project.canFork(first))
    #expect(project.forkRefusal(for: first) == "Fork once this turn ends (⇧⌘D)")
    project.forkSelected()
    #expect(project.sessions.count == 1)
  }

  /// A message id the transcript does not hold has no point to fork at.
  @Test func noForkFromAPromptNotInTheFile() async throws {
    try writeTwoPrompts("a")
    let project = Project(folder: folder)
    let original = project.attach(target("a"))
    #expect(await project.fork(original, from: "not-a-prompt", text: "Lost") == nil)
    #expect(project.sessions.count == 1)
    #expect(project.selectedID == original.id)
  }

  /// A fork that can't be made says so in the session it was asked of, rather than nothing.
  @Test func aForkNotMadeLeavesANotice() async throws {
    try writeTwoPrompts("a")
    let project = Project(folder: folder)
    let original = project.attach(target("a"))
    #expect(await project.fork(original, from: "not-a-prompt", text: "Lost") == nil)
    #expect(original.session.transcript.entries.map(\.kind) == [.notice(RewindCopy.notForked)])
  }

  /// After a rewind that took, the fork's failure is said in the rewind's own note: one
  /// note, which still says the code was rewound.
  @Test func aForkNotMadeAfterARewindSaysTheCodeWasRewound() async throws {
    try writeTwoPrompts("a")
    let project = Project(folder: folder)
    let original = project.attach(target("a"))
    original.session.noteRewound()
    #expect(
      await project.fork(original, from: "not-a-prompt", text: "Lost", afterRewind: true) == nil)
    #expect(
      original.session.transcript.entries.map(\.kind) == [.notice(RewindCopy.rewoundNotForked)])
    // With no rewind note to amend (it was never written), it is added.
    try writeTwoPrompts("b")
    let other = project.attach(target("b"))
    #expect(
      await project.fork(other, from: "not-a-prompt", text: "Lost", afterRewind: true) == nil)
    #expect(other.session.transcript.entries.map(\.kind) == [.notice(RewindCopy.rewoundNotForked)])
  }

  /// A turn that starts while the transcript is read opens after the prompt: the fork,
  /// cutting before finished turns, is still made.
  @Test func aTurnStartedDuringTheReadStillForks() async throws {
    try writeTwoPrompts("a")
    let script = folder.appending(path: "claude")
    try Data("#!/bin/sh\ncat > /dev/null\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let project = Project(folder: folder)
    project.executableOverride = script
    let attached = project.attach(target("a"))
    defer { project.stopAll() }
    await attached.session.loadHistory()
    let read = project.readResumePoint
    project.readResumePoint = { target, messageID in
      // The stand-in never ends the turn.
      attached.session.send("hello")
      return await read(target, messageID)
    }
    #expect(project.canForkFrom(attached, at: "p-2"))
    let fork = try #require(await project.fork(attached, from: "p-2", text: "Second"))
    #expect(attached.session.transcript.isRunning)
    #expect(fork.session.resuming?.resumeAt == "r-1")
    #expect(project.selectedID == fork.id)
  }

  /// A Codex session forks from a prompt through the turn before it, which its thread's
  /// stored items name; before the first, a new Codex session takes the text.
  @Test func aCodexSessionForksThroughTheTurnBeforeThePrompt() async throws {
    var codex = target("a")
    codex.agent = .codex
    let project = Project(folder: folder)
    let item = project.attach(codex)
    #expect(project.offersForkFrom(item))
    #expect(project.canForkFrom(item, at: "c-2"))
    var asked: [String] = []
    project.readResumePoint = { target, messageID in
      asked.append("\(target.sessionID) \(messageID)")
      return messageID == "c-1" ? .start : messageID == "c-2" ? .after("turn-1") : nil
    }
    let fork = try #require(await project.fork(item, from: "c-2", text: "Second"))
    #expect(fork.session.agent == .codex)
    #expect(fork.session.resuming?.sessionID == "a")
    #expect(fork.session.resuming?.forks == true)
    #expect(fork.session.resuming?.resumeAt == "turn-1")
    #expect(fork.draft == "Second")
    let fresh = try #require(await project.fork(item, from: "c-1", text: "First"))
    #expect(fresh.session.agent == .codex)
    #expect(fresh.session.resuming == nil)
    #expect(fresh.draft == "First")
    // A prompt steered into its turn: no cut, said in the conversation.
    #expect(await project.fork(item, from: "c-3", text: "Steered") == nil)
    #expect(item.session.transcript.entries.last?.kind == .notice(RewindCopy.notForked))
    #expect(asked == ["a c-2", "a c-1", "a c-3"])
  }

  /// Antigravity forks a whole session, never from a prompt.
  @Test func noForkFromAnAntigravityPrompt() {
    var agy = target("a")
    agy.agent = .agy
    let project = Project(folder: folder)
    let item = project.attach(agy)
    #expect(!project.canForkFrom(item, at: "p-1"))
    #expect(!project.offersForkFrom(item))
  }

  @Test func theWindowIndexFindsASessionAndItsOwner() {
    let project = Project(folder: folder)
    let attached = project.attach(target("a"))
    let window = UUID()
    OpenSessions.shared.register(project, window: window)
    defer { OpenSessions.shared.unregister(window: window) }
    #expect(OpenSessions.shared.locate("a")?.1.id == attached.id)
    let sub = folder.appending(path: "sub").path(percentEncoded: false)
    #expect(
      OpenSessions.shared.ownerFolder(forCwd: sub)
        == ProjectPath.normalize(folder))
    #expect(OpenSessions.shared.ownerFolder(forCwd: "/elsewhere/x") == "/elsewhere/x")
  }

  @Test func pendingAttachmentsWaitForTheirWindow() {
    let path = ProjectPath.normalize(folder)
    OpenSessions.shared.requestAttach(target("a"), in: path)
    #expect(OpenSessions.shared.takePending(for: path).map(\.sessionID) == ["a"])
    #expect(OpenSessions.shared.takePending(for: path).isEmpty)
  }

  @Test func aSessionLiveElsewhereIsReadOnlyAndWritableAgain() {
    let project = Project(folder: folder)
    let item = project.attach(target("a"))
    let window = UUID()
    OpenSessions.shared.register(project, window: window)
    defer { OpenSessions.shared.unregister(window: window) }
    OpenSessions.shared.liveChanged(["a"])
    #expect(item.session.isReadOnly)
    OpenSessions.shared.liveChanged([])
    #expect(!item.session.isReadOnly)
  }

  @Test func aRestoredRowLiveElsewhereIsReadOnly() {
    let stored = StoredProject(sessions: [target("a"), target("a"), target("b")], selected: "a")
    let project = Project(folder: folder, restoring: stored)
    #expect(project.sessions.map(\.sessionID) == ["a", "b"])
    let window = UUID()
    OpenSessions.shared.register(project, window: window)
    defer { OpenSessions.shared.unregister(window: window) }
    OpenSessions.shared.liveChanged(["b"])
    #expect(project.sessions.map(\.session.isReadOnly) == [false, true])
  }

  /// Every restored row has its title and gauge before it is shown, not only the selected
  /// one: they come from the transcript's end, read at restore.
  @Test func restoredRowsShowTheirTitleAndGaugeBeforeTheyAreShown() async throws {
    for (id, title) in [("a", "Title A"), ("b", "Title B")] {
      try Data(
        [
          #"{"type":"user","cwd":"/w","message":{"role":"user","content":"go"}}"#,
          #"{"type":"assistant","message":{"id":"m","model":"claude-opus-5-5","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":2,"cache_creation_input_tokens":10,"cache_read_input_tokens":40000,"output_tokens":5}}}"#,
          #"{"type":"ai-title","aiTitle":"\#(title)"}"#,
        ].joined(separator: "\n").appending("\n").utf8
      ).write(to: folder.appending(path: "\(id).jsonl"))
    }
    let project = Project(
      folder: folder, restoring: StoredProject(sessions: [target("a"), target("b")], selected: "a"))
    let unshown = project.sessions[1]
    for _ in 0..<50 where unshown.displayTitle != "Title B" {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(project.sessions.map(\.displayTitle) == ["Title A", "Title B"])
    #expect(!unshown.session.hasLoadedHistory)
    #expect(unshown.gauge(accountModel: nil)?.used == 40_012)
    #expect(unshown.lastActivity != nil)
  }

  private func standIn(_ name: String, _ body: String) throws -> URL {
    let script = folder.appending(path: name)
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script
  }

  /// A row waiting on a permission counts in the group's header.
  @Test func aWaitingRowCountsInTheHeader() async throws {
    let request =
      #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","display_name":"Bash","input":{"command":"make test"},"tool_use_id":"toolu_1"}}"#
    let project = Project(folder: folder)
    _ = project.newSession()
    let item = project.newSession(agent: .claude)
    item.session.executableOverride = try standIn("claude", "echo '\(request)'\ncat > /dev/null")
    #expect(project.waitingCount == 0)
    item.session.send("go")
    for _ in 0..<50 where project.waitingCount == 0 {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(project.waitingCount == 1)
    item.session.stop()
    #expect(project.waitingCount == 0)
  }

  /// A process that exits on an error says so in its row: "Stopped, exit 3".
  @Test func aFailedExitSaysItsStatus() async throws {
    let project = Project(folder: folder)
    let item = project.newSession()
    item.session.executableOverride = try standIn("claude", "read line\nexit 3")
    item.session.send("go")
    for _ in 0..<50 where !item.hasStopped {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(item.session.phase == .exited(status: 3))
    #expect(item.stopReason == "Stopped, exit 3")
  }

  /// A session running here gives way when another process opens it: an editor's panel
  /// typed in after a move resumes the same id, and two writers must never meet.
  @Test func aRowWithItsOwnProcessGivesWayToAnother() async throws {
    let fake = folder.appending(path: "claude")
    try Data("#!/bin/sh\ncat >> \"$0.stdin\"\n".utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    let file = folder.appending(path: "a.jsonl")
    try Data(
      #"{"type":"user","message":{"role":"user","content":"Earlier"}}"#.appending("\n").utf8
    ).write(to: file)
    let project = Project(folder: folder)
    let item = project.attach(target("a"))
    item.session.executableOverride = fake
    await item.session.loadHistory()
    item.session.send("hello")
    for _ in 0..<50 where !item.session.isProcessRunning {
      try await Task.sleep(for: .milliseconds(100))
    }
    defer { item.session.stop() }
    #expect(item.session.isProcessRunning)
    let window = UUID()
    OpenSessions.shared.register(project, window: window)
    defer { OpenSessions.shared.unregister(window: window) }
    OpenSessions.shared.liveChanged(["a"])
    #expect(item.session.isReadOnly)
    #expect(!item.session.isProcessRunning)
  }

  /// Another app's session between turns: its process is ended, and the session becomes
  /// one of the window's rows, read-only until the registry lets it go.
  @Test func movingASessionHereEndsItsProcess() async throws {
    let sleeper = Process()
    sleeper.executableURL = URL(filePath: "/bin/sleep")
    sleeper.arguments = ["30"]
    try sleeper.run()
    defer { if sleeper.isRunning { sleeper.terminate() } }
    let pid = sleeper.processIdentifier
    let sessions = folder.appending(path: "sessions")
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    try Data(#"{"pid":\#(pid),"sessionId":"a","status":"idle"}"#.utf8)
      .write(to: sessions.appending(path: "\(pid).json"))
    var summary = SessionSummary(
      sessionID: "a", account: ClaudeAccount(directory: folder, isDefault: false),
      file: folder.appending(path: "a.jsonl"), modified: .now, size: 1)
    summary.cwd = folder.path(percentEncoded: false)
    summary.live = LiveSession(pid: pid, sessionID: "a", status: "busy")
    let project = Project(folder: folder)
    #expect(!project.moveHere(summary))
    #expect(project.sessions.isEmpty)
    summary.live?.status = "idle"
    #expect(project.moveHere(summary))
    for _ in 0..<50 where sleeper.isRunning { try await Task.sleep(for: .milliseconds(100)) }
    #expect(!sleeper.isRunning)
    let item = try #require(project.selected)
    #expect(item.sessionID == "a" && !item.isWatching && item.session.isReadOnly)
  }

  /// A window opened after a relaunch gets its folder's rows back, never another folder's;
  /// one left with none forgets the folder.
  @Test func theAppRemembersEachFoldersSessions() throws {
    let suite = ScratchDefaults.name()
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { ScratchDefaults.discard(suite) }
    let stored = StoredProject(sessions: [target("a"), target("b")], selected: "b")
    ProjectMemory.remember(stored, for: folder, in: defaults)
    let other = folder.appending(path: "other", directoryHint: .isDirectory)
    #expect(ProjectMemory.stored(for: folder.appending(path: "."), in: defaults) == stored)
    #expect(ProjectMemory.stored(for: other, in: defaults) == nil)

    let project = Project(
      folder: folder, restoring: ProjectMemory.stored(for: folder, in: defaults))
    #expect(project.sessions.map(\.sessionID) == ["a", "b"])
    #expect(project.selected?.sessionID == "b")

    ProjectMemory.remember(StoredProject(), for: folder, in: defaults)
    #expect(ProjectMemory.stored(for: folder, in: defaults) == nil)
  }

  /// The editor's tabs come back with the window, the active one active; a file deleted
  /// since is left out without a word.
  @Test func theOpenTabsSurviveARelaunch() throws {
    let names = ["a.txt", "b.txt", "c.txt"]
    for name in names {
      try name.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
    }
    let project = Project(folder: folder)
    for name in names { project.workspace.open(folder.appending(path: name)) }
    project.workspace.activate(
      try #require(project.workspace.documents.first { $0.name == "b.txt" }))
    let stored = try JSONDecoder().decode(
      StoredProject.self, from: JSONEncoder().encode(project.stored))
    try FileManager.default.removeItem(at: folder.appending(path: "c.txt"))

    let restored = Project(folder: folder, restoring: stored)
    #expect(restored.workspace.documents.map(\.name) == ["a.txt", "b.txt"])
    #expect(restored.workspace.active?.name == "b.txt")
    #expect(restored.workspace.problem == nil)
  }

  /// A window stored before tabs were kept still decodes, with its sessions.
  @Test func aWindowStoredWithoutTabsStillDecodes() throws {
    let json = #"{"sessions":[],"selected":"a"}"#
    let stored = try JSONDecoder().decode(StoredProject.self, from: Data(json.utf8))
    #expect(stored.selected == "a")
    #expect(stored.documents == nil)
  }

  /// A folder left with tabs open and no session is still worth remembering.
  @Test func theAppRemembersAFolderWithOnlyTabs() throws {
    let suite = ScratchDefaults.name()
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { ScratchDefaults.discard(suite) }
    let stored = StoredProject(documents: [
      folder.appending(path: "a.txt").path(percentEncoded: false)
    ])
    ProjectMemory.remember(stored, for: folder, in: defaults)
    #expect(ProjectMemory.stored(for: folder, in: defaults) == stored)
  }

  private func relaunched(_ project: Project) throws -> Project {
    let stored = try JSONDecoder().decode(
      StoredProject.self, from: JSONEncoder().encode(project.stored))
    return Project(folder: folder, restoring: stored)
  }

  /// Closing the marked tabs reads no transcript of a tab about to go: only the tab shown
  /// once they are gone loads its history.
  @Test func closingTheMarkedTabsLoadsOnlyTheTabLeft() async throws {
    let project = Project(folder: folder)
    for id in ["d", "c", "b", "a"] {
      try Data(#"{"type":"user","message":{"role":"user","content":"go"}}"#.appending("\n").utf8)
        .write(to: folder.appending(path: "\(id).jsonl"))
      project.attach(target(id))
    }
    let restored = try relaunched(project)
    let rows = Dictionary(
      uniqueKeysWithValues: restored.sessions.compactMap { item in
        item.sessionID.map { ($0, item) }
      })
    let (a, b, c, d) = (rows["a"]!, rows["b"]!, rows["c"]!, rows["d"]!)
    restored.select(a)
    restored.click(b, .toggle)
    restored.click(c, .toggle)
    try #require(restored.marked == [a.id, b.id, c.id])
    restored.closeMarked()
    #expect(restored.selectedID == d.id)
    for _ in 0..<50 where !d.session.hasLoadedHistory {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(d.session.hasLoadedHistory)
    #expect(!b.session.hasLoadedHistory)
    #expect(!c.session.hasLoadedHistory)
  }

  /// A relaunch leaves a worker's history unread, and with it whether its turn succeeded:
  /// closing its lead reads it first. One that ended on a question stays.
  @Test func closingARestoredLeadClosesTheWorkersItsHistoryShowsDone() async throws {
    let project = Project(folder: folder)
    for (id, reply) in [("done", "Done."), ("asks", "Should I push this commit?"), ("lead", "Ok.")]
    {
      let lines = [
        #"{"type":"user","message":{"role":"user","content":"go"}}"#,
        #"{"type":"assistant","message":{"id":"m","role":"assistant","content":[{"type":"text","text":"\#(reply)"}],"stop_reason":"end_turn"}}"#,
      ]
      try Data(lines.joined(separator: "\n").appending("\n").utf8)
        .write(to: folder.appending(path: "\(id).jsonl"))
      project.attach(target(id))
    }
    let lead = try #require(project.sessions.first { $0.sessionID == "lead" })
    for worker in project.sessions where worker !== lead { worker.closeWithLeadID = lead.memberID }

    let restored = try relaunched(project)
    let rows = Dictionary(
      uniqueKeysWithValues: restored.sessions.compactMap { item in
        item.sessionID.map { ($0, item) }
      })
    let (shown, done, asks) = (rows["lead"]!, rows["done"]!, rows["asks"]!)
    restored.select(shown)
    try #require(!done.session.hasLoadedHistory)
    restored.closeTab(shown)
    // Shown last of all, once every worker is judged.
    for _ in 0..<250 where restored.selectedID != asks.id {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(restored.sessions.map(\.sessionID) == ["asks"])
    // The lead comes back first, as when the workers close with it at once.
    #expect(restored.closedTabs.map(\.sessionID) == ["done", "lead"])
    #expect(restored.selectedID == asks.id)
  }

  /// Two marked leads closed at once while the host is still asked what it holds, one with a
  /// worker of its worker: none of them is shown in a lead's place, which would keep it.
  @Test func closingRestoredLeadsShowsNoneOfTheirWorkers() async throws {
    let project = Project(folder: folder)
    let closesWith = ["w1": "l1", "g1": "w1", "w2": "l2"]
    for id in ["l1", "w1", "g1", "l2", "w2", "other"] {
      try Data(
        #"{"type":"assistant","message":{"id":"m","role":"assistant","content":[{"type":"text","text":"Done."}],"stop_reason":"end_turn"}}"#
          .appending("\n").utf8
      ).write(to: folder.appending(path: "\(id).jsonl"))
      project.attach(target(id))
    }
    func rows(_ project: Project) -> [String: ProjectSession] {
      Dictionary(
        uniqueKeysWithValues: project.sessions.compactMap { item in
          item.sessionID.map { ($0, item) }
        })
    }
    let first = rows(project)
    for (child, lead) in closesWith { first[child]!.closeWithLeadID = first[lead]!.memberID }

    let restored = try relaunched(project)
    let tabs = rows(restored)
    restored.select(tabs["l1"]!)
    restored.click(tabs["l2"]!, .toggle)
    restored.takeBackHeld()
    try #require(tabs["w1"]!.session.waitsForHost)
    restored.closeMarked()
    #expect(restored.selectedID == tabs["other"]!.id)
    for _ in 0..<250 where restored.sessions.count > 1 {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(restored.sessions.map(\.sessionID) == ["other"])
  }

  /// Codex's history reads as completed whatever happened, so a worker closes with its lead
  /// only when its turn was seen to succeed before the relaunch.
  @Test func aRestoredCodexWorkerClosesOnlyWhenKnownToHaveSucceeded() async throws {
    let codex = folder.appending(path: "codex-history")
    let items =
      #"{"data":[{"turnId":"t","item":{"type":"userMessage","id":"u","content":[{"type":"text","text":"go"}]}}],"nextCursor":null}"#
    try Data(
      """
      #!/bin/sh
      while read -r line; do
        id=$(printf '%s' "$line" | /usr/bin/sed -n 's/.*"id":\\([0-9.]*\\).*/\\1/p')
        case "$line" in
          *'"initialize"'*) echo '{"id":'"$id"',"result":{}}' ;;
          *'"thread/read"'*) echo '{"id":'"$id"',"result":{"thread":{"id":"t"}}}' ;;
          *'"thread/items/list"'*) echo '{"id":'"$id"',"result":\(items)}' ;;
        esac
      done
      """.utf8
    ).write(to: codex)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex.path)
    let project = Project(folder: folder)
    let lead = project.attach(target("lead"))
    for id in ["done", "failed"] {
      var target = target(id)
      target.agent = .codex
      let worker = project.attach(target)
      worker.closeWithLeadID = lead.memberID
      worker.isOutcomeUnknown = id == "failed"
    }
    let restored = try relaunched(project)
    for item in restored.sessions { item.session.executableOverride = codex }
    let shown = try #require(restored.sessions.first { $0.sessionID == "lead" })
    let failed = try #require(restored.sessions.first { $0.sessionID == "failed" })
    restored.select(shown)
    restored.closeTab(shown)
    for _ in 0..<500 where restored.selectedID != failed.id {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(failed.session.status.turnEnd == .completed)
    #expect(restored.sessions.map(\.sessionID) == ["failed"])
  }

  /// A Codex row's last activity is its rollout file's date, as a Claude row's is its
  /// transcript's: read when the window comes back, and again when a turn ends.
  @Test func aCodexRowsLastActivityIsItsRolloutsDate() async throws {
    let rollout = folder.appending(path: "rollout-t1.jsonl")
    try Data("{}\n".utf8).write(to: rollout)
    func written(_ date: Date) throws {
      try FileManager.default.setAttributes(
        [.modificationDate: date], ofItemAtPath: rollout.path(percentEncoded: false))
    }
    func activity(becomes date: Date, of item: ProjectSession) async throws {
      for _ in 0..<100 where item.lastActivity != date {
        try await Task.sleep(for: .milliseconds(20))
      }
      #expect(item.lastActivity == date)
    }
    let earlier = Date(timeIntervalSince1970: 1_800_000_000)
    let later = earlier.addingTimeInterval(600)
    try written(earlier)
    let project = Project(folder: folder)
    project.attach(
      ResumeTarget(
        sessionID: "t1", cwd: folder.path(percentEncoded: false),
        file: rollout.path(percentEncoded: false), accountDirectory: "/home/.codex",
        accountIsDefault: true, agent: .codex))
    let restored = try relaunched(project)
    let item = try #require(restored.sessions.first)
    try await activity(becomes: earlier, of: item)
    try written(later)
    item.session.onTurnEnded?()
    try await activity(becomes: later, of: item)
  }

  /// The pane the keys were in comes back with the window: the editor's restored tab does
  /// not take them from the composer, and takes them when it had them.
  @Test func theFocusedPaneSurvivesARelaunch() throws {
    let file = folder.appending(path: "a.txt")
    try "a".write(to: file, atomically: true, encoding: .utf8)
    let project = Project(folder: folder)
    project.workspace.open(file)

    project.workspace.focusedPane = .composer
    let typing = try relaunched(project)
    #expect(typing.workspace.focusedPane == .composer)
    #expect(typing.focusesComposer)
    #expect(typing.workspace.holdsEditorFocus)

    project.workspace.focusedPane = .editor
    let editing = try relaunched(project)
    #expect(!editing.focusesComposer)
    #expect(!editing.workspace.holdsEditorFocus)

    project.workspace.focusedPane = .sessions
    let browsing = try relaunched(project)
    #expect(!browsing.focusesComposer)
    #expect(browsing.claimsRestoredFocus(.sessions))
    #expect(!browsing.claimsRestoredFocus(.sessions))  // once

    // The sidebar's list is not the strip, though stored as `.sessions` for an older Drakar.
    project.workspace.sidebarTookKeys()
    #expect(project.stored.focusedPane == .sessions)
    #expect(project.stored.sidebarHasKeys == true)
    let listing = try relaunched(project)
    #expect(!listing.focusesComposer)
    #expect(!listing.claimsRestoredFocus(.sessions))
    #expect(listing.claimsRestoredSidebarFocus(shown: true))
    #expect(!listing.claimsRestoredSidebarFocus(shown: true))  // once
    #expect(listing.workspace.sidebarHasKeys)

    // Another pane taking the keys is the list no longer having them.
    project.workspace.focusedPane = .sessions
    #expect(project.stored.sidebarHasKeys == nil)
  }

  /// The sidebar had the keys, but it is folded: the shown session's composer takes them.
  @Test func aFoldedSidebarLeavesTheKeysToTheComposer() throws {
    let project = Project(folder: folder)
    project.attach(target("a"))
    project.workspace.sidebarTookKeys()
    let restored = try relaunched(project)
    let item = try #require(restored.selected)
    let requests = item.focusRequest
    #expect(!restored.focusesComposer)
    #expect(!restored.claimsRestoredSidebarFocus(shown: false))
    #expect(restored.focusesComposer)
    #expect(item.focusRequest == requests + 1)
    #expect(!restored.claimsRestoredSidebarFocus(shown: true))
  }

  /// 1.2.0's `StoredProject`, as it decodes a window: its panes are these three, and one
  /// value it does not know fails the whole memory (`ProjectMemory.all`).
  private struct StoredProject120: Decodable {
    enum Pane: String, Decodable { case composer, editor, sessions }
    var sessions: [ResumeTarget]
    var selected: String?
    var dismissedQuestions: [String: String]?
    var documents: [String]?
    var activeDocument: String?
    var focusedPane: Pane?
    var sessionOrder: SessionOrder?
    var movesOnAfterReply: Bool?
    var fanOuts: [StoredFanOut]?
    var pendingForks: [StoredFork]?
  }

  /// A window stored with any pane having the keys, the sidebar's list among them, is one
  /// 1.2.0 still reads, as a map of them, as `ProjectMemory` stores them.
  @Test func aPaneStoredNowStillDecodesIn120() throws {
    let file = folder.appending(path: "a.txt")
    try "a".write(to: file, atomically: true, encoding: .utf8)
    let project = Project(folder: folder)
    project.attach(target("a"))
    project.workspace.open(file)
    var memory: [String: StoredProject] = [:]
    for pane in [FocusedPane.composer, .editor, .sessions] {
      project.workspace.focusedPane = pane
      memory[pane.rawValue] = project.stored
    }
    project.workspace.sidebarTookKeys()
    memory["sidebar"] = project.stored
    let decoded = try JSONDecoder().decode(
      [String: StoredProject120].self, from: JSONEncoder().encode(memory))
    #expect(decoded["sidebar"]?.focusedPane == .sessions)
    #expect(decoded["editor"]?.focusedPane == .editor)
    #expect(decoded["sidebar"]?.sessions.map(\.sessionID) == ["a"])
    // The stand-in fails as 1.2.0 does on a pane it does not know.
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(
        StoredProject120.self, from: Data(#"{"sessions":[],"focusedPane":"sidebar"}"#.utf8))
    }
  }

  /// A window stored before the sidebar's keys were kept still decodes, its pane with it.
  @Test func aPaneStoredBeforeTheSidebarsStillDecodes() throws {
    let json = #"{"sessions":[],"focusedPane":"sessions"}"#
    let stored = try JSONDecoder().decode(StoredProject.self, from: Data(json.utf8))
    #expect(stored.focusedPane == .sessions)
    #expect(stored.sidebarHasKeys == nil)
  }

  /// The editor had the keys but its file is gone: the composer takes them, not nobody.
  @Test func anEditorFocusWithNoTabLeftFallsBackToTheComposer() throws {
    let file = folder.appending(path: "a.txt")
    try "a".write(to: file, atomically: true, encoding: .utf8)
    let project = Project(folder: folder)
    project.workspace.open(file)
    project.workspace.focusedPane = .editor
    let stored = try JSONDecoder().decode(
      StoredProject.self, from: JSONEncoder().encode(project.stored))
    try FileManager.default.removeItem(at: file)
    let restored = Project(folder: folder, restoring: stored)
    #expect(restored.focusesComposer)
  }

  /// Choosing a tab is the user's doing: its text view takes the keys again.
  @Test func activatingATabLetsTheEditorTakeTheKeys() throws {
    let file = folder.appending(path: "a.txt")
    try "a".write(to: file, atomically: true, encoding: .utf8)
    let project = Project(folder: folder)
    project.workspace.open(file)
    project.workspace.focusedPane = .composer
    let restored = try relaunched(project)
    #expect(restored.workspace.holdsEditorFocus)
    restored.workspace.activate(try #require(restored.workspace.active))
    #expect(!restored.workspace.holdsEditorFocus)
  }

  // MARK: A runner's project (remote sessions spec §4)

  /// The same path on a runner is another project: its own window, none of this Mac's
  /// folders, none of the sessions this Mac's transcripts list there.
  /// The open folders come out in one order however often they are asked: `Project.groups`
  /// keeps its groups only while the other windows' folders compare equal, and each Set of
  /// them iterates in an order of its own.
  @Test func theOpenFoldersKeepOneOrder() {
    let open = OpenSessions()
    let projects = (0..<6).map { index in
      Project(folder: folder.appending(path: "p\(index)", directoryHint: .isDirectory))
    }
    for project in projects { open.register(project, window: UUID()) }
    let first = open.folders
    #expect(first.count == 6)
    #expect(first == first.sorted())
    for _ in 0..<20 { #expect(open.folders == first) }
  }

  @Test func aRunnerProjectIsNotTheLocalOneAtTheSamePath() async throws {
    let path = ProjectPath.normalize(folder)
    let runner = UUID().uuidString
    let account = ClaudeAccount(
      directory: folder.appending(path: "claude-config", directoryHint: .isDirectory),
      isDefault: false)
    let transcripts = account.directory.appending(
      path: "projects/\(ProjectPath.encodedPrefixes(for: path)[0])", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
    try Data(#"{"type":"user","cwd":"\#(path)","message":{"role":"user","content":"go"}}"#.utf8)
      .write(to: transcripts.appending(path: "e1.jsonl"))
    let monitor = SessionMonitor(accounts: [account])
    await monitor.include(folder: path)

    let local = Project(folder: folder)
    let remote = Project(folder: folder, runner: runner)
    #expect(local.runner == nil)
    #expect(remote.runner == runner)
    for project in [local, remote] {
      project.monitor = monitor
      project.showsEnded = true
    }
    let (here, there) = (UUID(), UUID())
    OpenSessions.shared.register(local, window: here)
    OpenSessions.shared.register(remote, window: there)
    defer {
      OpenSessions.shared.unregister(window: here)
      OpenSessions.shared.unregister(window: there)
    }

    #expect(OpenSessions.shared.project(for: .project(folder: path)) === local)
    #expect(
      OpenSessions.shared.project(for: .runnerProject(runner: runner, folder: path)) === remote)
    #expect(
      OpenSessions.shared.project(for: .runnerProject(runner: UUID().uuidString, folder: path))
        == nil)
    // This Mac's folders, for the editor bridge and a session's owner, are the local one's.
    #expect(OpenSessions.shared.folders.filter { $0 == path } == [path])
    #expect(local.groups.ended.map(\.sessionID) == ["e1"])
    #expect(remote.groups.ended.isEmpty)

    OpenSessions.shared.unregister(window: here)
    #expect(!OpenSessions.shared.folders.contains(path))
    #expect(OpenSessions.shared.project(for: .project(folder: path)) == nil)
    let sub = folder.appending(path: "sub").path(percentEncoded: false)
    #expect(OpenSessions.shared.ownerFolder(forCwd: sub) == ProjectPath.normalize(sub))
  }

  /// What a window keeps of its project, kept apart from what the local one at the same path
  /// keeps.
  @Test func aRunnerProjectIsRememberedApart() throws {
    let suite = ScratchDefaults.name()
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { ScratchDefaults.discard(suite) }
    let runner = UUID().uuidString
    ProjectMemory.remember(
      StoredProject(sessions: [target("a")], selected: "a"), for: folder, in: defaults)
    ProjectMemory.remember(
      StoredProject(sessions: [target("b")], selected: "b"), for: folder, runner: runner,
      in: defaults)
    #expect(ProjectMemory.stored(for: folder, in: defaults)?.selected == "a")
    #expect(ProjectMemory.stored(for: folder, runner: runner, in: defaults)?.selected == "b")
    #expect(
      ProjectMemory.stored(for: folder, runner: UUID().uuidString, in: defaults) == nil)
  }

  /// A runner project's host is the runner's, read when it is used, and only while it is the
  /// runner the project names; a local project's is this Mac's.
  @Test func aRunnerProjectReachesOnlyItsOwnRunner() {
    let settings = RunnerSettings(name: "Studio", destination: "studio.local")
    let host = SessionHost(endpoint: .runner(settings))
    defer { host.close() }
    let local = Project(folder: folder)
    local.runnerHost = { host }
    #expect(local.sessionHost === SessionHost.shared)

    let remote = Project(folder: folder, runner: settings.id.uuidString)
    remote.runnerHost = { nil }
    #expect(remote.sessionHost == nil)
    #expect(remote.runnerName == "a runner no longer set up")
    remote.runnerHost = { host }
    #expect(remote.sessionHost === host)
    #expect(remote.runnerName == "Studio")
    // Renamed in place: the same runner.
    var renamed = settings
    renamed.name = "Studio upstairs"
    host.retarget(renamed)
    #expect(remote.sessionHost === host)
    #expect(remote.runnerName == "Studio upstairs")

    // Another runner set up since.
    let other = SessionHost(endpoint: .runner(RunnerSettings(name: "Studio", destination: "x")))
    defer { other.close() }
    remote.runnerHost = { other }
    #expect(remote.sessionHost == nil)
    #expect(remote.runnerName == "a runner no longer set up")
    // Cleared: closed for good.
    host.close()
    remote.runnerHost = { host }
    #expect(remote.sessionHost == nil)
  }

  /// A runner project's sessions say so.
  @Test func aRunnerProjectsSessionsAreOnTheRunner() {
    let runner = UUID().uuidString
    let remote = Project(folder: folder, runner: runner)
    let item = remote.newSession()
    #expect(item.session.runner == runner)
    #expect(item.session.isOnRunner)
    let local = Project(folder: folder).newSession()
    #expect(local.session.runner == nil)
    #expect(!local.session.isOnRunner)
  }

  /// A runner session's `/` menu is what its own process lists, and empty until it has: no
  /// probe of this Mac's `claude` runs for it, and it never speaks for this Mac's lists of the
  /// folder. Its sessions are Claude Code's, whatever agent is asked for.
  @Test func aRunnerSessionsCommandsAreItsOwn() {
    let remote = Project(folder: folder, runner: UUID().uuidString)
    remote.capabilities.probe = { _, _ in ProbeOutcome() }
    defer { remote.capabilities.cancel() }
    let session = remote.newSession(agent: .codex).session
    #expect(session.agent == .claude)
    remote.loadSlashCommands(for: session)
    #expect(!remote.capabilities.isLoading)
    #expect(remote.slashCommands(for: session).isEmpty)
    #expect(!remote.speaksForProject(session))
  }

  /// The window's account changing, as the inspector's toggle says it at every launch, moves
  /// a runner window to no lists of this Mac's and starts no probe.
  @Test func aRunnerWindowFollowsNoAccountOfThisMacs() throws {
    let other = folder.appending(path: ".claude-other", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    let suite = ScratchDefaults.name()
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { ScratchDefaults.discard(suite) }
    ClaudeChoice.$testSuite.withValue(suite) {
      let remote = Project(folder: folder, runner: UUID().uuidString)
      let before = remote.capabilities
      let account = ClaudeChoice.account(at: other.path(percentEncoded: false))
      let entry = CapabilityStore.shared.capabilities(for: folder, account: account)
      // Slow, so that a probe started would still be running when looked at.
      entry.probe = { _, _ in
        try? await Task.sleep(for: .seconds(5))
        return ProbeOutcome()
      }
      defer { entry.cancel() }
      ClaudeChoice.pick(account, for: folder)
      remote.accountMayHaveChanged()
      #expect(remote.capabilities === before)
      #expect(!entry.isLoading)
      #expect(!before.isLoading)
    }
  }

  // MARK: What a runner session does not offer (remote sessions spec §4)

  /// A runner's window builds nothing of this Mac's for its path: no file tree, watcher or
  /// editor read the folder here, though a folder of this Mac's is there, and no other window
  /// or the editor bridge takes its workspace for an editor; its lists are none of this Mac's
  /// store's, never probed; and the blank row it opens with takes no account picked here.
  @Test func aRunnerProjectBuildsNoWorkspace() throws {
    try Data("local\n".utf8).write(to: folder.appending(path: "here.txt"))
    let suite = ScratchDefaults.name()
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { ScratchDefaults.discard(suite) }
    ClaudeChoice.$testSuite.withValue(suite) {
      let picked = ClaudeChoice.account(
        at: folder.appending(path: ".claude-picked").path(percentEncoded: false))
      ClaudeChoice.pick(picked, for: folder)
      let remote = Project(
        folder: folder, runner: UUID().uuidString,
        restoring: StoredProject(
          sessions: [], selected: nil,
          documents: [folder.appending(path: "here.txt").path(percentEncoded: false)]))
      let workspace = remote.workspace
      #expect(workspace.tree.rows.isEmpty)
      #expect(workspace.documents.isEmpty)
      #expect(workspace.open(folder.appending(path: "here.txt")) == nil)
      #expect(!Workspace.all.contains { $0 === workspace })
      workspace.showQuickOpen()
      workspace.showSearch()
      #expect(!workspace.isQuickOpenShown && !workspace.isSearchShown)
      // This Mac's window on the same path has its files.
      let local = Project(folder: folder)
      #expect(local.workspace.tree.rows.contains { $0.node.name == "here.txt" })

      // Its lists: not the store's entry for the path, and a refresh runs no probe here.
      let entry = CapabilityStore.shared.capabilities(for: folder, account: picked)
      #expect(remote.capabilities !== entry)
      #expect(remote.capabilities.account == nil)
      remote.loadFanOutSkills()
      #expect(!remote.capabilities.isLoading)

      // Its blank row, and one made for a picked account, start under the runner's own.
      let blank = remote.newSession()
      #expect(blank.session.accountPick == nil)
      #expect(blank.session.effectiveAccount == nil)
      let handed = remote.newSession(account: picked)
      #expect(handed.session.accountPick == nil)
    }
  }

  /// A runner window's lists say why they are empty, and nothing of this Mac's ran.
  @Test func aRunnerWindowsListsSayWhy() async throws {
    let remote = Project(folder: folder, runner: UUID().uuidString)
    remote.capabilities.refresh()
    for _ in 0..<100 where remote.capabilities.isLoading {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(!remote.capabilities.isLoading)
    #expect(remote.capabilities.skillsProblem == Capabilities.notListedOnRunner)
    #expect(remote.capabilities.lists.skills == nil)
  }

  /// A runner session is never forked, whatever it was made to resume: its transcript is
  /// on the runner.
  @Test func noForkOnARunnerSession() {
    let remote = Project(folder: folder, runner: UUID().uuidString)
    let item = remote.attach(target("a"))
    #expect(item.session.isOnRunner)
    #expect(!remote.canFork(item))
    #expect(!remote.canForkFrom(item, at: "p-1"))
    #expect(!remote.offersForkFrom(item))
    #expect(!remote.canForkSelected)
    let count = remote.sessions.count
    #expect(remote.fork(item) === item)
    remote.forkSelected()
    #expect(remote.sessions.count == count)
    // This Mac's session of the same transcript forks.
    let local = Project(folder: folder)
    #expect(local.canFork(local.attach(target("a"))))
  }

  /// A runner session takes a name only from its live process, which records it there: with
  /// none, nothing here could write its transcript.
  @Test func renameWithoutAProcessIsUnavailableOnARunner() {
    let remote = Project(folder: folder, runner: UUID().uuidString)
    let item = remote.newSession()
    #expect(!remote.canRename(item))
    #expect(!remote.canRenameSelected)
    #expect(!item.session.rename(to: "Pineapple"))
    #expect(item.session.name == nil)
    let local = Project(folder: folder).newSession()
    #expect(local.session.rename(to: "Pineapple"))
  }

  /// Starting an idle resumed session promotes a preview tab, focuses the composer, and spawns
  /// its process so skills from `initialize` populate without waiting for a prompt.
  @Test func startingAnIdleResumedSessionSpawnsAndLoadsSkills() async throws {
    try Data(
      #"{"type":"user","cwd":"/w","message":{"role":"user","content":"hi"}}"#
        .appending("\n").utf8
    ).write(to: folder.appending(path: "a.jsonl"))
    let reply =
      #"{"type":"control_response","response":{"subtype":"success","request_id":"init-1","response":{"commands":[{"name":"deploy","description":"Ship it","argumentHint":""}]}}}"#
    let replying = try standIn("replying-claude", "read line\necho '\(reply)'\ncat > /dev/null")

    let project = Project(folder: folder)
    project.executableOverride = replying
    defer { project.stopAll() }
    let account = AccountStore.shared.windowAccount(for: folder)
    let resumed = ResumeTarget(
      sessionID: "a", cwd: folder.path(percentEncoded: false),
      file: folder.appending(path: "a.jsonl").path(percentEncoded: false),
      accountDirectory: account.directory.path(percentEncoded: false),
      accountIsDefault: account.isDefault)
    let preview = project.attach(resumed, watching: true)

    #expect(preview.isWatching)
    #expect(preview.session.phase == .idle)
    let beforeFocus = preview.focusRequest

    project.start(preview)

    #expect(!preview.isWatching)
    #expect(preview.focusRequest == beforeFocus + 1)
    for _ in 0..<50 where project.slashCommands(for: preview.session).isEmpty {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(preview.session.phase == .ready)
    #expect(project.slashCommands(for: preview.session).map(\.name) == ["deploy"])
  }

  /// Starting ignores sessions that are read-only or unable to send.
  @Test func startIgnoresReadOnlyAndMovingSessions() {
    let project = Project(folder: folder)
    let readOnly = project.attach(target("ro"), watching: true, readOnly: true)
    let beforeReadOnlyFocus = readOnly.focusRequest
    project.start(readOnly)
    #expect(readOnly.isWatching)
    #expect(readOnly.session.phase == .idle)
    #expect(readOnly.focusRequest == beforeReadOnlyFocus)

    let moving = project.attach(target("mv"), watching: true)
    moving.session.isMoving = true
    let beforeMovingFocus = moving.focusRequest
    project.start(moving)
    #expect(moving.isWatching)
    #expect(moving.session.phase == .idle)
    #expect(moving.focusRequest == beforeMovingFocus)
  }

  /// Restored tabs carry their last known title right away (even before previews finish),
  /// and background previews load titles for Codex, Grok, Antigravity, and prompt-only
  /// Claude sessions without needing to focus those tabs first.
  @Test func restoredProviderAndPromptOnlyTabsShowTheirTitlesBeforeFocus() async throws {
    let codexID = UUID().uuidString.lowercased()
    let grokID = UUID().uuidString.lowercased()
    let agyID = UUID().uuidString.lowercased()
    let claudeID = UUID().uuidString.lowercased()

    // Claude transcript with only a user prompt (no ai-title, custom-title, or last-prompt).
    let claudeFile = folder.appending(path: "\(claudeID).jsonl")
    try Data(
      #"{"type":"user","cwd":"\#(folder.path(percentEncoded: false))","message":{"role":"user","content":"Audit the auth middleware"}}"#
        .appending("\n").utf8
    ).write(to: claudeFile)

    // Codex state SQLite database.
    let codexHome = folder.appending(path: "codex-home", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
    try writeSQLite(
      at: codexHome.appending(path: "state_1.sqlite"),
      statements: [
        "CREATE TABLE threads (id TEXT PRIMARY KEY, cwd TEXT, rollout_path TEXT, name TEXT, title TEXT, updated_at REAL, archived INTEGER, source TEXT);",
        "INSERT INTO threads VALUES ('\(codexID)', '\(folder.path(percentEncoded: false))', '', 'Codex Fix', 'Fallback prompt', 1700000000, 0, 'cli');",
      ])

    // Grok summary.json.
    let grokHome = folder.appending(path: "grok-home", directoryHint: .isDirectory)
    let grokDir = grokHome.appending(path: "sessions/proj/\(grokID)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: grokDir, withIntermediateDirectories: true)
    try Data(
      #"{"info":{"id":"\#(grokID)","cwd":"\#(folder.path(percentEncoded: false))"},"generated_title":"Grok Refactor","updated_at":"2026-11-27T20:00:00Z"}"#
        .utf8
    ).write(to: grokDir.appending(path: "summary.json"))

    // Antigravity conversation_summaries.db.
    let agyHome = folder.appending(path: "agy-home", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: agyHome, withIntermediateDirectories: true)
    try writeSQLite(
      at: agyHome.appending(path: "conversation_summaries.db"),
      statements: [
        "CREATE TABLE conversation_summaries (conversation_id TEXT PRIMARY KEY, workspace_uris TEXT, title TEXT, preview TEXT, last_modified_time TEXT);",
        "INSERT INTO conversation_summaries VALUES ('\(agyID)', '[]', 'Agy Investigation', 'Preview text', '2026-11-27T20:00:00Z');",
      ])

    let claudeTarget = target(claudeID)
    let codexTarget = ResumeTarget(
      sessionID: codexID, cwd: folder.path(percentEncoded: false), file: "",
      accountDirectory: codexHome.path(percentEncoded: false), accountIsDefault: true, agent: .codex
    )
    let grokTarget = ResumeTarget(
      sessionID: grokID, cwd: folder.path(percentEncoded: false), file: "",
      accountDirectory: grokHome.path(percentEncoded: false), accountIsDefault: true, agent: .grok)
    let agyTarget = ResumeTarget(
      sessionID: agyID, cwd: folder.path(percentEncoded: false), file: "",
      accountDirectory: agyHome.path(percentEncoded: false), accountIsDefault: true, agent: .agy)

    // Restore from StoredProject without stored titles: readPreview populates every tab.
    let stored = StoredProject(
      sessions: [claudeTarget, codexTarget, grokTarget, agyTarget], selected: claudeID)
    let project = Project(folder: folder, restoring: stored)
    let expected = [
      "Audit the auth middleware",
      "Codex Fix",
      "Grok Refactor",
      "Agy Investigation",
    ]
    for _ in 0..<50 where project.sessions.map(\.displayTitle) != expected {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(project.sessions.map(\.displayTitle) == expected)
    #expect(project.sessions.dropFirst().allSatisfy { !$0.session.hasLoadedHistory })

    // Re-encoding and restoring StoredProject carries titles immediately on init.
    let encoded = try JSONDecoder().decode(
      StoredProject.self, from: JSONEncoder().encode(project.stored))
    #expect(encoded.titles?[codexID] == "Codex Fix")
    let immediate = Project(folder: folder, restoring: encoded)
    #expect(immediate.sessions.map(\.displayTitle) == expected)
  }

  @Test func antigravityHistoryOmitsPlaceholderSummaries() throws {
    let home = FileManager.default.temporaryDirectory.appending(path: "agy-index-\(UUID())")
    let conversations = home.appending(path: "conversations")
    try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let placeholder = UUID().uuidString.lowercased()
    let session = UUID().uuidString.lowercased()
    for id in [placeholder, session] {
      try Data().write(to: conversations.appending(path: "\(id).db"))
    }
    try writeSQLite(
      at: home.appending(path: "conversation_summaries.db"),
      statements: [
        """
        CREATE TABLE conversation_summaries (
          conversation_id TEXT, workspace_uris TEXT, title TEXT, preview TEXT, last_modified_time TEXT
        )
        """,
        """
        INSERT INTO conversation_summaries VALUES
          ('\(placeholder)', '["file:///workspace"]', '', '', '0001-01-01 00:00:00+00:00'),
          ('\(session)', '["file:///workspace"]', '', '', '2026-11-27 07:56:39.575551+00:00')
        """,
      ])
    let summaries = ProviderSessionIndex.list(codex: home, grok: home, antigravity: home)
    #expect(summaries.map(\.sessionID) == [session])
  }

  private func writeSQLite(at url: URL, statements: [String]) throws {
    var db: OpaquePointer?
    try #require(sqlite3_open(url.path(percentEncoded: false), &db) == SQLITE_OK)
    defer { sqlite3_close(db) }
    for sql in statements {
      try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
  }
}

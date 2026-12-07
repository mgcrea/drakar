import DrakarKit
import Foundation
import Testing

@testable import Drakar

@MainActor
@Suite("Asking another agent to review a session")
struct ReviewTests {
  private let folder: URL
  private let suite = ScratchDefaults.name()

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-review-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  private func cleanUp() {
    try? FileManager.default.removeItem(at: folder)
    ScratchDefaults.discard(suite)
  }

  private func standIn(_ name: String, _ body: String) throws -> URL {
    let script = folder.appending(path: name)
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script
  }

  /// A finished Claude Code session on disk, `answer` its one reply, after an Edit of each
  /// of `edits` (paths below the folder).
  private func transcript(
    _ id: String, prompt: String, answer: String, title: String? = nil, edits: [String] = []
  ) throws -> ResumeTarget {
    let file = folder.appending(path: "\(id).jsonl")
    var lines = [
      #"{"type":"user","cwd":"/tmp","message":{"role":"user","content":"\#(prompt)"}}"#
    ]
    for (index, edit) in edits.enumerated() {
      let path = folder.appending(path: edit).path(percentEncoded: false)
      lines += [
        #"{"type":"assistant","message":{"id":"e-\#(id)-\#(index)","type":"message","role":"assistant","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"t-\#(id)-\#(index)","name":"Edit","input":{"file_path":"\#(path)","old_string":"a","new_string":"b"}}],"stop_reason":"tool_use"}}"#,
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t-\#(id)-\#(index)","content":"ok"}]}}"#,
      ]
    }
    lines += [
      #"{"type":"assistant","message":{"id":"m-\#(id)","type":"message","role":"assistant","model":"claude-opus-5-5","content":[{"type":"text","text":"\#(answer)"}],"stop_reason":"end_turn"}}"#
    ]
    if let title {
      lines.append(#"{"type":"custom-title","customTitle":"\#(title)","sessionId":"\#(id)"}"#)
    }
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
    return ResumeTarget(
      sessionID: id, cwd: folder.path(percentEncoded: false),
      file: file.path(percentEncoded: false),
      accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false)
  }

  @Test func opensAReadOnlyReviewerBesideTheSessionAndSendsTheBrief() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      project.executableOverride = try standIn("claude", "cat > /dev/null")
      let item = project.attach(
        try transcript("s1", prompt: "Audit the auth layer", answer: "Two issues.", title: "Auth"))
      let other = project.newSession(agent: .claude, select: false)
      project.select(item)
      await item.session.loadHistory()

      let reviewer = try #require(
        await project.review(item, with: .codex, changedFiles: { _ in [] }))
      #expect(project.tabs.map(\.id) == [item.id, reviewer.id, other.id])
      #expect(project.selected?.id == item.id)
      #expect(reviewer.session.agent == .codex)
      #expect(reviewer.session.readsOnly)
      #expect(reviewer.session.modePick == .ask)
      #expect(reviewer.session.name == "Review · Auth")
      #expect(reviewer.reviewOf == item.id)
      #expect(item.review == ReviewLink(reviewerID: reviewer.id, agent: .codex, subject: .answer))
      let sent = try #require(reviewer.session.transcript.lastPrompt)
      guard case .prompt(let text) = sent.kind else {
        Issue.record("No brief sent")
        return
      }
      #expect(text.contains("Review the last answer"))
      #expect(sent.attachments.map(\.name) == [ReviewBrief.documentName])
      #expect(ReviewerChoice.agent(for: .claude) == .codex)

      // One at a time; a reviewer is not reviewed, nor moved to another provider.
      #expect(project.reviewRefusal(for: item) != nil)
      #expect(!project.offersReview(for: reviewer))
      #expect(!project.offersProviderMove(for: reviewer))
      #expect(project.providerMoveRefusal(for: reviewer) != nil)
    }
  }

  @Test func uncommittedChangesMakeItAReviewOfTheWork() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      project.executableOverride = try standIn("claude", "cat > /dev/null")
      let item = project.attach(try transcript("s2", prompt: "Add logout", answer: "Done."))
      await item.session.loadHistory()
      let reviewer = try #require(
        await project.review(
          item, with: .claude, changedFiles: { _ in ["/elsewhere/Unclaimed.swift"] }))
      #expect(item.review?.subject == .work)
      #expect(reviewer.session.modePick == .ask)
      guard case .prompt(let text)? = reviewer.session.transcript.lastPrompt?.kind else {
        Issue.record("No brief sent")
        return
      }
      #expect(text.contains("git diff"))
    }
  }

  @Test func aReviewOfTheWorkIsScopedToTheConversationsFiles() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      project.executableOverride = try standIn("claude", "cat > /dev/null")
      let item = project.attach(
        try transcript(
          "w1", prompt: "Add logout", answer: "Done.", edits: ["Logout.swift", "Done.swift"]))
      let other = project.attach(
        try transcript("w2", prompt: "Fix tabs", answer: "Done.", edits: ["Tabs.swift"]),
        showing: false)
      await item.session.loadHistory()
      await other.session.loadHistory()
      let root = ProjectPath.normalize(folder)
      let reviewer = try #require(
        await project.review(
          item, with: .codex,
          changedFiles: { _ in [root + "/Logout.swift", root + "/Tabs.swift"] }))
      #expect(item.review?.subject == .work)
      guard case .prompt(let text)? = reviewer.session.transcript.lastPrompt?.kind else {
        Issue.record("No brief sent")
        return
      }
      #expect(text.contains("Files this conversation changed:\n- `Logout.swift`\n\n"))
      #expect(!text.contains("Done.swift"))
      #expect(text.contains("not part of this review:\n- `Tabs.swift`"))

      // Only another session's changes in the tree: the last answer, not the work.
      project.dismissReview(item)
      _ = try #require(
        await project.review(item, with: .codex, changedFiles: { _ in [root + "/Tabs.swift"] }))
      #expect(item.review?.subject == .answer)
    }
  }

  @Test func refusesWhatThereIsNothingToReviewOrThatIsBusy() async throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    defer { project.stopAll() }
    project.executableOverride = try standIn("claude", "cat > /dev/null")

    let fresh = project.newSession(agent: .claude)
    #expect(project.offersReview(for: fresh))
    #expect(project.reviewRefusal(for: fresh) != nil)
    #expect(await project.review(fresh, with: .codex) == nil)

    fresh.session.send("working")
    #expect(project.reviewRefusal(for: fresh, subject: .answer) != nil)
    #expect(project.reviewRefusal(for: fresh, subject: .plan) != nil)

    let runnerProject = Project(folder: folder, runner: "remote-1")
    #expect(!runnerProject.offersReview(for: runnerProject.newSession()))
  }

  @Test func aRunningTurnsWorkIsReviewedAsUnfinished() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      project.executableOverride = try standIn("claude", "cat > /dev/null")
      let item = project.attach(
        try transcript("r1", prompt: "Add logout", answer: "Done.", edits: ["Logout.swift"]))
      await item.session.loadHistory()
      item.session.send("Now add a test")
      #expect(item.session.status.isRunning)
      #expect(project.reviewRefusal(for: item) == nil)
      #expect(project.reviewRefusal(for: item, subject: .work) == nil)
      #expect(project.reviewRefusal(for: item, subject: .answer) != nil)

      // Nothing uncommitted of its own: the guess refuses rather than review an old answer.
      #expect(await project.review(item, with: .codex, changedFiles: { _ in [] }) == nil)
      #expect(item.review == nil)

      let root = ProjectPath.normalize(folder)
      let reviewer = try #require(
        await project.review(
          item, with: .codex, changedFiles: { _ in [root + "/Logout.swift"] }))
      #expect(item.review?.subject == .work)
      guard case .prompt(let text)? = reviewer.session.transcript.lastPrompt?.kind else {
        Issue.record("No brief sent")
        return
      }
      #expect(text.contains(ReviewBrief.inProgressNote))
    }
  }

  @Test func aFinishedReviewGoesToTheComposerAndItsTabCloses() async throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let item = project.attach(try transcript("o1", prompt: "Add logout", answer: "Done."))
    let reviewer = project.attach(
      try transcript(
        "r1", prompt: "Review it", answer: "Verdict: needs rework.\\n\\n1. [high] Crash."),
      showing: false)
    await reviewer.session.loadHistory()
    reviewer.reviewOf = item.id
    item.review = ReviewLink(reviewerID: reviewer.id, agent: .codex, subject: .work)

    guard case .ready(let result)? = project.reviewState(of: item) else {
      Issue.record("Expected a finished review")
      return
    }
    #expect(result.verdict == "needs rework.")
    #expect(result.findingCount == 1)

    item.draft = "Also"
    project.useReview(item)
    #expect(item.draft.hasPrefix("Also\n\nCodex reviewed the work."))
    #expect(item.attachments.map(\.preview.name) == [ReviewResult.documentName])
    #expect(item.review == nil)
    #expect(!project.tabs.contains { $0.id == reviewer.id })
  }

  @Test func aFinishedReviewGoesBackToTheSessionByItself() async throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    defer { project.stopAll() }
    project.executableOverride = try standIn("claude", "cat > /dev/null")
    let item = project.attach(try transcript("o4", prompt: "Add logout", answer: "Done."))
    let reviewer = project.attach(
      try transcript(
        "r4", prompt: "Review it", answer: "Verdict: needs rework.\\n\\n1. [high] Crash."),
      showing: false)
    await item.session.loadHistory()
    await reviewer.session.loadHistory()
    reviewer.reviewOf = item.id
    item.review = ReviewLink(reviewerID: reviewer.id, agent: .codex, subject: .work)

    // Turned off, the card waits for Use.
    #expect(!project.reviewerTurnEnded(reviewer, sendsBack: false))
    #expect(item.review != nil)

    #expect(project.reviewerTurnEnded(reviewer, sendsBack: true))
    let sent = try #require(item.session.transcript.lastPrompt)
    guard case .prompt(let text) = sent.kind else {
      Issue.record("No review sent back")
      return
    }
    #expect(text.hasPrefix("Codex reviewed the work."))
    #expect(sent.attachments.map(\.name) == [ReviewResult.documentName])
    #expect(item.draft.isEmpty)
    #expect(item.review == nil)
    #expect(!project.tabs.contains { $0.id == reviewer.id })
  }

  @Test func aReviewerTakesBypassFromItsOrigin() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      ClaudeChoice.defaults.set(true, forKey: PreferenceKey.allowsBypass)
      let project = Project(folder: folder)
      defer { project.stopAll() }
      project.executableOverride = try standIn("claude", "cat > /dev/null")
      let item = project.attach(try transcript("s5", prompt: "Add logout", answer: "Done."))
      await item.session.loadHistory()
      item.session.setMode(.bypass)
      let reviewer = try #require(
        await project.review(item, with: .claude, changedFiles: { _ in [] }))
      #expect(reviewer.session.reviewerBypass)
      // Its own pill still cannot take it out of its read-only footing.
      #expect(reviewer.session.startingMode == .ask)
      #expect(!reviewer.session.offersBypass)
    }
  }

  @Test func aReviewOutlivesARelaunch() async throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let item = project.attach(try transcript("o2", prompt: "Plan it", answer: "Plan."))
    let reviewer = project.attach(
      try transcript("r2", prompt: "Review it", answer: "Verdict: sound."), showing: false)
    reviewer.session.readsOnly = true
    reviewer.reviewOf = item.id
    item.review = ReviewLink(reviewerID: reviewer.id, agent: .claude, subject: .answer)

    reviewer.session.reviewerBypass = true
    let stored = project.stored
    #expect(
      stored.reviews == [
        StoredReview(reviewer: "r2", origin: "o2", subject: "answer", bypass: true)
      ])
    let restored = Project(folder: folder, restoring: stored)
    defer { restored.stopAll() }
    let origin = try #require(restored.tabs.first { $0.sessionID == "o2" })
    let again = try #require(restored.tabs.first { $0.sessionID == "r2" })
    #expect(again.session.readsOnly)
    #expect(again.session.reviewerBypass)
    #expect(again.reviewOf == origin.id)
    #expect(origin.review == ReviewLink(reviewerID: again.id, agent: .claude, subject: .answer))
  }

  @Test func aReviewerWhoseOriginWentStaysReadOnlyAcrossARelaunch() async throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let item = project.attach(try transcript("o3", prompt: "Plan it", answer: "Plan."))
    let reviewer = project.attach(
      try transcript("r3", prompt: "Review it", answer: "Verdict: sound."), showing: false)
    reviewer.session.readsOnly = true
    reviewer.reviewOf = item.id
    item.review = ReviewLink(reviewerID: reviewer.id, agent: .claude, subject: .work)
    project.closeTab(item)

    let stored = project.stored
    #expect(stored.reviews == [StoredReview(reviewer: "r3", origin: nil, subject: nil)])
    let restored = Project(folder: folder, restoring: stored)
    defer { restored.stopAll() }
    let again = try #require(restored.tabs.first { $0.sessionID == "r3" })
    #expect(again.session.readsOnly)
    // Whatever Settings' default or a pick says, a reviewer starts on its read-only footing.
    again.session.setMode(.bypass)
    #expect(again.session.startingMode == .ask)
  }

  @Test func aProviderMoveOfTheOriginKeepsItsReview() async throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let item = project.newSession(agent: .claude)
    let reviewer = project.newSession(agent: .codex, select: false)
    reviewer.session.readsOnly = true
    reviewer.reviewOf = item.id
    item.review = ReviewLink(reviewerID: reviewer.id, agent: .codex, subject: .work)
    #expect(await project.moveProvider(item, to: .grok))
    let moved = try #require(project.tabs.first { $0.session.agent == .grok })
    #expect(moved.review?.reviewerID == reviewer.id)
    #expect(reviewer.reviewOf == moved.id)
    #expect(project.reviewer(of: moved)?.id == reviewer.id)
  }

  @Test func aReviewerStartsWithoutWriteTools() throws {
    let start = AgentStart(
      folder: folder, environment: [:], executableOverride: URL(filePath: "/bin/echo"),
      allowsBypass: false, readsOnly: true)
    let arguments = try #require(ClaudeBackend().launch(start).configuration?.arguments)
    #expect(arguments.contains("--disallowedTools=Edit,Write,MultiEdit,NotebookEdit"))
    // Its Bash commands run in Claude Code's sandbox, which writes nothing in the folder.
    let settings = try #require(arguments.firstIndex(of: "--settings").map { arguments[$0 + 1] })
    #expect(settings.contains(#""denyWrite":["\#(folder.path(percentEncoded: false))"]"#))
    // Its mode said outright, so that no `defaultMode` in settings.json applies, and never a
    // picked one.
    var picked = start
    picked.mode = .bypass
    let forced = try #require(ClaudeBackend().launch(picked).configuration?.arguments)
    #expect(forced.joined(separator: " ").contains("--permission-mode default"))
    #expect(!forced.contains("bypassPermissions"))
    // From an origin in Bypass, Bypass, Settings still allowing it; the sandbox holds.
    var inherited = start
    inherited.reviewerBypass = true
    inherited.allowsBypass = true
    let bypass = try #require(ClaudeBackend().launch(inherited).configuration?.arguments)
    #expect(bypass.joined(separator: " ").contains("--permission-mode bypassPermissions"))
    #expect(bypass.contains("--settings"))
    inherited.allowsBypass = false
    let refused = try #require(ClaudeBackend().launch(inherited).configuration?.arguments)
    #expect(refused.joined(separator: " ").contains("--permission-mode default"))
    var plain = start
    plain.readsOnly = nil
    let others = try #require(ClaudeBackend().launch(plain).configuration?.arguments)
    #expect(!others.contains { $0.hasPrefix("--disallowedTools") })
    #expect(!others.contains("--settings"))
    cleanUp()
  }
}

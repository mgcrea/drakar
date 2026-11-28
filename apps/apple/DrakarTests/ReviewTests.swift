import DrakarKit
import Foundation
import Testing

@testable import Drakar

@MainActor
@Suite("Asking another agent to review a session")
struct ReviewTests {
  private let folder: URL
  private let suite = "drakar-review-\(UUID().uuidString)"

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-review-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  private func cleanUp() {
    try? FileManager.default.removeItem(at: folder)
    UserDefaults.standard.removePersistentDomain(forName: suite)
  }

  private func standIn(_ name: String, _ body: String) throws -> URL {
    let script = folder.appending(path: name)
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script
  }

  /// A finished Claude Code session on disk, `answer` its one reply.
  private func transcript(_ id: String, prompt: String, answer: String, title: String? = nil)
    throws -> ResumeTarget
  {
    let file = folder.appending(path: "\(id).jsonl")
    var lines = [
      #"{"type":"user","cwd":"/tmp","message":{"role":"user","content":"\#(prompt)"}}"#,
      #"{"type":"assistant","message":{"id":"m-\#(id)","type":"message","role":"assistant","model":"claude-opus-5-5","content":[{"type":"text","text":"\#(answer)"}],"stop_reason":"end_turn"}}"#,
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
        await project.review(item, with: .codex, hasChanges: { _ in false }))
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
        await project.review(item, with: .claude, hasChanges: { _ in true }))
      #expect(item.review?.subject == .work)
      #expect(reviewer.session.modePick == .ask)
      guard case .prompt(let text)? = reviewer.session.transcript.lastPrompt?.kind else {
        Issue.record("No brief sent")
        return
      }
      #expect(text.contains("git diff"))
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
    #expect(project.reviewRefusal(for: fresh) != nil)
    #expect(project.reviewRefusal(for: fresh, subject: .plan) != nil)

    let runnerProject = Project(folder: folder, runner: "remote-1")
    #expect(!runnerProject.offersReview(for: runnerProject.newSession()))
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

    let stored = project.stored
    #expect(stored.reviews == [StoredReview(reviewer: "r2", origin: "o2", subject: "answer")])
    let restored = Project(folder: folder, restoring: stored)
    defer { restored.stopAll() }
    let origin = try #require(restored.tabs.first { $0.sessionID == "o2" })
    let again = try #require(restored.tabs.first { $0.sessionID == "r2" })
    #expect(again.session.readsOnly)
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
    // Its mode said outright, so that no `defaultMode` in settings.json applies, and never a
    // picked one.
    var picked = start
    picked.mode = .bypass
    let forced = try #require(ClaudeBackend().launch(picked).configuration?.arguments)
    #expect(forced.joined(separator: " ").contains("--permission-mode default"))
    #expect(!forced.contains("bypassPermissions"))
    var plain = start
    plain.readsOnly = nil
    let others = try #require(ClaudeBackend().launch(plain).configuration?.arguments)
    #expect(!others.contains { $0.hasPrefix("--disallowedTools") })
    cleanUp()
  }
}

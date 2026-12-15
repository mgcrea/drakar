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
      #expect(
        item.reviews == [ReviewLink(reviewerID: reviewer.id, agent: .codex, subject: .answer)])
      let sent = try #require(reviewer.session.transcript.lastPrompt)
      guard case .prompt(let text) = sent.kind else {
        Issue.record("No brief sent")
        return
      }
      #expect(text.contains("Review the last answer"))
      #expect(sent.attachments.map(\.name) == [ReviewBrief.documentName])
      #expect(ReviewerChoice.agent(for: .claude) == .codex)

      // Another agent may join the round, on its subject; a reviewer is not reviewed, nor
      // moved to another provider.
      #expect(project.reviewRefusal(for: item) == nil)
      #expect(project.reviewRefusal(for: item, agent: .codex) != nil)
      #expect(project.reviewRefusal(for: item, subject: .work) != nil)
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
      #expect(item.reviews.first?.subject == .work)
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
      #expect(item.reviews.first?.subject == .work)
      guard case .prompt(let text)? = reviewer.session.transcript.lastPrompt?.kind else {
        Issue.record("No brief sent")
        return
      }
      #expect(text.contains("Files this conversation changed:\n- `Logout.swift`\n\n"))
      #expect(!text.contains("Done.swift"))
      #expect(text.contains("not part of this review:\n- `Tabs.swift`"))

      // Only another session's changes in the tree: the last answer, not the work.
      project.dismissReviews(item)
      _ = try #require(
        await project.review(item, with: .codex, changedFiles: { _ in [root + "/Tabs.swift"] }))
      #expect(item.reviews.first?.subject == .answer)
    }
  }

  /// Review Work's count of files is kept until an edit lands or a history is read, so that
  /// the composer drawing it does not read the transcript on every token; a history read in
  /// place of an empty transcript is counted again.
  @Test func theWorkFileCountIsKeptUntilTheEditsChange() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      project.executableOverride = try standIn("claude", "cat > /dev/null")
      let item = project.attach(
        try transcript(
          "k1", prompt: "Add logout", answer: "Done.", edits: ["Logout.swift", "Done.swift"]))
      #expect(project.workFileCount(of: item) == 0)
      await item.session.loadHistory()
      #expect(project.workFileCount(of: item) == 2)
      // Kept: told 7, as if counted before, it answers 7 without reading the transcript.
      item.workFiles = item.workFiles.map { ($0.key, 7) }
      #expect(project.workFileCount(of: item) == 7)

      // Followed from another app, its file rewritten shorter with as many edits, of one file:
      // read again from the start, it is counted again.
      item.session.isReadOnly = true
      _ = try transcript("k1", prompt: "Add logout", answer: "Ok.", edits: ["A.swift", "A.swift"])
      item.session.catchUp()
      #expect(project.workFileCount(of: item) == 1)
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
      #expect(item.reviews.isEmpty)

      let root = ProjectPath.normalize(folder)
      let reviewer = try #require(
        await project.review(
          item, with: .codex, changedFiles: { _ in [root + "/Logout.swift"] }))
      #expect(item.reviews.first?.subject == .work)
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
    item.reviews = [ReviewLink(reviewerID: reviewer.id, agent: .codex, subject: .work)]

    guard case .ready(let result)? = project.reviewState(of: item.reviews[0]) else {
      Issue.record("Expected a finished review")
      return
    }
    #expect(result.verdict == "needs rework.")
    #expect(result.findingCount == 1)

    item.draft = "Also"
    project.useReviews(item)
    #expect(item.draft.hasPrefix("Also\n\nCodex reviewed the work."))
    #expect(item.attachments.map(\.preview.name) == [ReviewResult.documentName])
    #expect(item.reviews.isEmpty)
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
    item.reviews = [ReviewLink(reviewerID: reviewer.id, agent: .codex, subject: .work)]

    // Turned off, the card waits for Use.
    #expect(!project.reviewerTurnEnded(reviewer, sendsBack: false))
    #expect(!item.reviews.isEmpty)

    #expect(project.reviewerTurnEnded(reviewer, sendsBack: true))
    let sent = try #require(item.session.transcript.lastPrompt)
    guard case .prompt(let text) = sent.kind else {
      Issue.record("No review sent back")
      return
    }
    #expect(text.hasPrefix("Codex reviewed the work."))
    #expect(sent.attachments.map(\.name) == [ReviewResult.documentName])
    #expect(item.draft.isEmpty)
    #expect(item.reviews.isEmpty)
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
    item.reviews = [ReviewLink(reviewerID: reviewer.id, agent: .claude, subject: .answer)]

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
    #expect(origin.reviews == [ReviewLink(reviewerID: again.id, agent: .claude, subject: .answer)])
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
    item.reviews = [ReviewLink(reviewerID: reviewer.id, agent: .claude, subject: .work)]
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
    item.reviews = [ReviewLink(reviewerID: reviewer.id, agent: .codex, subject: .work)]
    #expect(await project.moveProvider(item, to: .grok))
    let moved = try #require(project.tabs.first { $0.session.agent == .grok })
    #expect(moved.reviews.map(\.reviewerID) == [reviewer.id])
    #expect(reviewer.reviewOf == moved.id)
    #expect(project.reviewers(of: moved).map(\.id) == [reviewer.id])
  }

  @Test func severalAgentsReviewAtOnceAndOthersJoinTheRound() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      project.executableOverride = try standIn("claude", "cat > /dev/null")
      let item = project.attach(
        try transcript("p1", prompt: "Audit the auth layer", answer: "Two issues.", title: "Auth"))
      let other = project.newSession(agent: .claude, select: false)
      project.select(item)
      await item.session.loadHistory()

      let both = await project.review(item, with: [.agy, .grok], changedFiles: { _ in [] })
      #expect(both.map(\.session.agent) == [.agy, .grok])
      #expect(item.reviews.map(\.agent) == [.agy, .grok])
      #expect(item.reviews.allSatisfy { $0.subject == .answer })
      let batch: [ProjectSession.ID] = [item.id] + both.map(\.id) + [other.id]
      #expect(project.tabs.map(\.id) == batch)
      // A batch picks no agent for the next review.
      #expect(ReviewerChoice.agent(for: .claude) == .codex)

      // While they work: another agent joins, on the round's subject; the same agent, or
      // another subject, waits.
      #expect(project.reviewRefusal(for: item, agent: .grok) != nil)
      #expect(project.reviewRefusal(for: item, subject: .work, agent: .codex) != nil)
      let joined = try #require(
        await project.review(item, with: .codex, changedFiles: { _ in [] }))
      #expect(item.reviews.map(\.agent) == [.agy, .grok, .codex])
      #expect(item.reviews.last?.subject == .answer)
      let round: [ProjectSession.ID] = [item.id] + both.map(\.id) + [joined.id, other.id]
      #expect(project.tabs.map(\.id) == round)
      #expect(await project.review(item, with: [.grok]).isEmpty)
      #expect(item.reviews.count == 3)

      // Dismissed, each goes alone; the round ends with the last.
      project.dismissReviews(item, [item.reviews[0]])
      #expect(item.reviews.map(\.agent) == [.grok, .codex])
      #expect(!project.tabs.contains { $0.id == both[0].id })
      project.dismissReviews(item)
      #expect(item.reviews.isEmpty)
      #expect(project.tabs.map(\.id) == [item.id, other.id])
    }
  }

  @Test func aRoundGoesBackInOneMessageOnceItsLastReviewIsDone() async throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    defer { project.stopAll() }
    project.executableOverride = try standIn("claude", "cat > /dev/null")
    let item = project.attach(try transcript("o5", prompt: "Add logout", answer: "Done."))
    let first = project.attach(
      try transcript("r5", prompt: "Review it", answer: "Verdict: sound.\\n\\n1. [low] Name."),
      showing: false)
    let second = project.attach(
      try transcript("r6", prompt: "Review it", answer: "Verdict: needs rework."),
      showing: false)
    // Never started: still working, as far as its round knows.
    let third = project.newSession(agent: .grok, select: false)
    await item.session.loadHistory()
    await first.session.loadHistory()
    await second.session.loadHistory()
    for reviewer in [first, second, third] { reviewer.reviewOf = item.id }
    item.reviews = [
      ReviewLink(reviewerID: first.id, agent: .codex, subject: .work),
      ReviewLink(reviewerID: second.id, agent: .claude, subject: .work),
      ReviewLink(reviewerID: third.id, agent: .grok, subject: .work),
    ]
    #expect(project.roundSubject(of: item) == .work)

    // Held for the rest of its round: nothing goes, and its turn end is no news.
    #expect(project.reviewerTurnEnded(first, sendsBack: true))
    #expect(project.reviewerTurnEnded(second, sendsBack: true))
    #expect(item.session.transcript.lastPrompt?.kind == .prompt("Add logout"))
    #expect(item.reviews.count == 3)

    // The last one cancelled: the two finished go back together.
    project.dismissReviews(item, [item.reviews[2]])
    let sent = try #require(item.session.transcript.lastPrompt)
    guard case .prompt(let text) = sent.kind else {
      Issue.record("No review sent back")
      return
    }
    #expect(text.hasPrefix("Codex and Claude Code reviewed the work."))
    #expect(
      sent.attachments.map(\.name) == ["review-codex.md", "review-claude-code.md"])
    #expect(item.reviews.isEmpty)
    #expect(!project.tabs.contains { $0.id == first.id || $0.id == second.id })
  }

  @Test func aFailedReviewerDoesNotHoldItsRound() async throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    defer { project.stopAll() }
    project.executableOverride = try standIn("claude", "cat > /dev/null")
    let item = project.attach(try transcript("o7", prompt: "Add logout", answer: "Done."))
    let good = project.attach(
      try transcript("r7", prompt: "Review it", answer: "Verdict: sound."), showing: false)
    let silent = project.attach(
      try transcript("r8", prompt: "Review it", answer: ""), showing: false)
    await item.session.loadHistory()
    await good.session.loadHistory()
    await silent.session.loadHistory()
    for reviewer in [good, silent] { reviewer.reviewOf = item.id }
    let goodLink = ReviewLink(reviewerID: good.id, agent: .codex, subject: .answer)
    let silentLink = ReviewLink(reviewerID: silent.id, agent: .grok, subject: .answer)

    // Nothing ready: nothing goes, the cards stay to say why.
    item.reviews = [silentLink]
    #expect(!project.reviewerTurnEnded(silent, sendsBack: true))
    #expect(item.reviews == [silentLink])

    item.reviews = [goodLink, silentLink]
    #expect(project.reviewerTurnEnded(good, sendsBack: true))
    guard case .prompt(let text)? = item.session.transcript.lastPrompt?.kind else {
      Issue.record("No review sent back")
      return
    }
    #expect(text.hasPrefix("Codex reviewed your last answer."))
    #expect(text.contains("Grok's review failed, so it is not included."))
    #expect(item.reviews.isEmpty)
  }

  @Test func aReviewerWhoseTabClosedLeavesItsRoundWhateverGoesBack() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      ClaudeChoice.defaults.set(false, forKey: PreferenceKey.reviewSendsBack)
      let project = Project(folder: folder)
      defer { project.stopAll() }
      project.executableOverride = try standIn("claude", "cat > /dev/null")
      let item = project.attach(
        try transcript("p1", prompt: "Audit the auth layer", answer: "Two issues.", title: "Auth"))
      project.select(item)
      await item.session.loadHistory()

      let both = await project.review(item, with: [.agy, .grok], changedFiles: { _ in [] })
      #expect(item.reviews.map(\.agent) == [.agy, .grok])
      project.closeTab(both[0])
      #expect(item.reviews.map(\.agent) == [.grok])
      #expect(project.reviewRefusal(for: item, agent: .agy) == nil)
    }
  }

  @Test func aReviewerWhoseProcessWentSettlesItsRound() async throws {
    defer { cleanUp() }
    let session = AgentSession(folder: folder)
    #expect(Project.state(of: session) == .running)
    session.executableOverride = try standIn("claude", "exit 0")
    session.send("Review it")
    for _ in 0..<50
    where session.phase == .starting || session.phase == .ready
      || session.phase == .idle
    {
      try await Task.sleep(for: .milliseconds(100))
    }
    if case .failed = Project.state(of: session) {
    } else {
      Issue.record("A reviewer whose process went still counts as working")
    }
  }

  @Test func plansReviewsAddUpInItsFeedback() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      // Used by hand: the rest of the round is not sent back by itself meanwhile.
      ClaudeChoice.defaults.set(false, forKey: PreferenceKey.reviewSendsBack)
      try await plansReviewsAddUp()
    }
  }

  private func plansReviewsAddUp() async throws {
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let request =
      ##"{"type":"control_request","request_id":"p1","request":{"subtype":"can_use_tool","tool_name":"ExitPlanMode","input":{"plan":"# Add hello.txt"},"tool_use_id":"t1","requires_user_interaction":true}}"##
    project.executableOverride = try standIn(
      "claude", "printf '%s\\n' '\(request)'\ncat > /dev/null")
    let item = project.newSession(agent: .claude)
    item.session.send("Plan it")
    for _ in 0..<50 where project.pendingPlan(of: item) == nil {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(project.pendingPlan(of: item) == "# Add hello.txt")
    let first = project.attach(
      try transcript("r9", prompt: "Review it", answer: "Verdict: sound."), showing: false)
    let second = project.attach(
      try transcript("r10", prompt: "Review it", answer: "Verdict: risky."), showing: false)
    await first.session.loadHistory()
    await second.session.loadHistory()
    for reviewer in [first, second] { reviewer.reviewOf = item.id }
    item.reviews = [
      ReviewLink(reviewerID: first.id, agent: .codex, subject: .plan),
      ReviewLink(reviewerID: second.id, agent: .grok, subject: .plan),
    ]

    project.useReviews(item, [item.reviews[0]])
    let once = try #require(item.planFeedback)
    #expect(once.text.hasPrefix("Codex reviewed the plan:"))
    #expect(once.latest == once.text)
    project.useReviews(item)
    let twice = try #require(item.planFeedback)
    #expect(twice.text.hasPrefix(once.text + "\n\nGrok reviewed the plan:"))
    #expect(twice.latest.hasPrefix("Grok reviewed the plan:"))
    #expect(twice.serial == once.serial + 1)
    #expect(item.reviews.isEmpty)
  }

  @Test func aRoundOfPlanReviewsKeepsPlanningOnce() async throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let request =
      ##"{"type":"control_request","request_id":"p1","request":{"subtype":"can_use_tool","tool_name":"ExitPlanMode","input":{"plan":"# Add hello.txt"},"tool_use_id":"t1","requires_user_interaction":true}}"##
    project.executableOverride = try standIn(
      "claude", "printf '%s\\n' '\(request)'\ncat >> \"$0.stdin\"")
    let item = project.newSession(agent: .claude)
    item.session.send("Plan it")
    for _ in 0..<50 where project.pendingPlan(of: item) == nil {
      try await Task.sleep(for: .milliseconds(100))
    }
    let first = project.attach(
      try transcript("r11", prompt: "Review it", answer: "Verdict: sound."), showing: false)
    let second = project.attach(
      try transcript("r12", prompt: "Review it", answer: "Verdict: risky."), showing: false)
    await first.session.loadHistory()
    await second.session.loadHistory()
    for reviewer in [first, second] { reviewer.reviewOf = item.id }
    item.reviews = [
      ReviewLink(reviewerID: first.id, agent: .codex, subject: .plan),
      ReviewLink(reviewerID: second.id, agent: .grok, subject: .plan),
    ]
    // A review of the plan used by hand meanwhile goes with the round.
    let planID = try #require(item.session.status.pendingPermissions.first?.id)
    item.planFeedback = PlanFeedbackFill(
      text: "Earlier review", latest: "Earlier review", serial: 1, planID: planID)
    #expect(project.sendBackIfSettled(item, sendsBack: true))
    #expect(project.pendingPlan(of: item) == nil)
    let stdin = folder.appending(path: "claude.stdin")
    var answer = ""
    for _ in 0..<50 where !answer.contains("Keep planning") && !answer.contains("p1") {
      try await Task.sleep(for: .milliseconds(100))
      answer = (try? String(contentsOf: stdin, encoding: .utf8)) ?? ""
    }
    let line = try #require(
      answer.split(separator: "\n").first { $0.contains(#""request_id":"p1""#) })
    #expect(line.contains("Codex and Grok reviewed the plan"))
    #expect(line.contains("## Codex"))
    #expect(line.contains("## Grok"))
    #expect(line.contains("Earlier review"))
  }

  @Test func aRoundThatSettlesWhileAnotherJoinsIsKept() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      project.executableOverride = try standIn("claude", "cat > /dev/null")
      let item = project.attach(try transcript("o13", prompt: "Add logout", answer: "Done."))
      let done = project.attach(
        try transcript("r13", prompt: "Review it", answer: "Verdict: sound."), showing: false)
      let working = project.newSession(agent: .codex, select: false)
      await item.session.loadHistory()
      await done.session.loadHistory()
      for reviewer in [done, working] { reviewer.reviewOf = item.id }
      let doneLink = ReviewLink(reviewerID: done.id, agent: .claude, subject: .work)
      let workingLink = ReviewLink(reviewerID: working.id, agent: .codex, subject: .work)
      item.reviews = [doneLink, workingLink]

      // The last one at work is cancelled while Grok's start reads the folder.
      let joined = try #require(
        await project.review(
          item, with: .grok,
          changedFiles: { _ in
            project.dismissReviews(item, [workingLink])
            return []
          }))
      #expect(item.reviews.map(\.agent) == [.claude, .grok])
      #expect(item.reviews.last?.subject == .work)
      #expect(project.tabs.contains { $0.id == done.id })
      #expect(joined.session.agent == .grok)
      #expect(item.session.transcript.lastPrompt?.kind == .prompt("Add logout"))
    }
  }

  @Test func aQuestionTheTurnEndedOnGoesToOtherAgentsForIdeas() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      project.executableOverride = try standIn("claude", "cat > /dev/null")
      let plain = project.attach(try transcript("q0", prompt: "Add logout", answer: "Done."))
      let item = project.attach(
        try transcript(
          "q1", prompt: "Plan the cache", answer: "Two routes. Should we key it by path or by hash?"
        ))
      await plain.session.loadHistory()
      await item.session.loadHistory()
      #expect(project.reviewRefusal(for: plain, subject: .question) != nil)
      #expect(project.reviewRefusal(for: item, subject: .question) == nil)

      // An open question wins the guess over uncommitted work.
      let reviewer = try #require(
        await project.review(
          item, with: .codex, changedFiles: { _ in ["/elsewhere/Unclaimed.swift"] }))
      #expect(item.reviews.first?.subject == .question)
      // Quoted as written, not as the row shortens it.
      #expect(item.reviews.first?.idea == "Two routes. Should we key it by path or by hash?")
      #expect(item.reviews.first?.askID == "m-q1")
      #expect(reviewer.session.name?.hasPrefix("Ideas · ") == true)
      let sent = try #require(reviewer.session.transcript.lastPrompt)
      guard case .prompt(let text) = sent.kind else {
        Issue.record("No brief sent")
        return
      }
      #expect(text.contains("> Two routes. Should we key it by path or by hash?"))
      #expect(text.contains("Recommendation:"))
      #expect(sent.attachments.map(\.name) == [ReviewBrief.documentName])
    }
  }

  /// Mid-turn, even after the person replied, the question before the turn is the one asked.
  @Test func theLastQuestionIsAnsweredWhileATurnRuns() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      project.executableOverride = try standIn("claude", "cat > /dev/null")
      let plain = project.attach(try transcript("q2", prompt: "Add logout", answer: "Done."))
      let item = project.attach(
        try transcript("q3", prompt: "Plan the cache", answer: "Key it by path or by hash?"))
      await plain.session.loadHistory()
      await item.session.loadHistory()
      plain.session.send("Now add a test")
      item.session.send("By path")
      #expect(item.session.status.isRunning)
      #expect(project.reviewRefusal(for: plain, subject: .question) != nil)
      #expect(project.reviewRefusal(for: item, subject: .question) == nil)
      // Asked for nothing in particular, the work is still what a running turn offers.
      #expect(await project.review(item, with: .codex, changedFiles: { _ in [] }) == nil)

      let advisor = try #require(await project.review(item, with: .codex, subject: .question))
      #expect(item.reviews.first?.idea == "Key it by path or by hash?")
      #expect(item.reviews.first?.askID == nil)
      guard case .prompt(let text)? = advisor.session.transcript.lastPrompt?.kind else {
        Issue.record("No brief sent")
        return
      }
      #expect(text.contains("> Key it by path or by hash?"))
      #expect(text.contains(ReviewBrief.questionInProgressNote))
      #expect(!text.contains(ReviewBrief.inProgressNote))
    }
  }

  @Test func answersAskedForAfterTheReplyGoBackUnlessTheTurnAsksAnew() async throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    defer { project.stopAll() }
    project.executableOverride = try standIn("claude", "cat > /dev/null")
    let done = project.attach(try transcript("o12", prompt: "By path", answer: "Done."))
    let asking = project.attach(try transcript("o13", prompt: "By path", answer: "Push it?"))
    let advisor = project.attach(
      try transcript("r12", prompt: "Ideas", answer: "Recommendation: hash."), showing: false)
    for item in [done, asking, advisor] { await item.session.loadHistory() }
    let link = ReviewLink(
      reviewerID: advisor.id, agent: .codex, subject: .question, idea: "Path or hash?")

    advisor.reviewOf = asking.id
    asking.reviews = [link]
    #expect(!project.sendBackIfSettled(asking, sendsBack: true))
    #expect(asking.reviews.count == 1)
    asking.reviews = []

    advisor.reviewOf = done.id
    done.reviews = [link]
    #expect(project.sendBackIfSettled(done, sendsBack: true))
    guard case .prompt(let text)? = done.session.transcript.lastPrompt?.kind else {
      Issue.record("No ideas sent back")
      return
    }
    #expect(
      text.hasPrefix(
        "Codex was given a question you asked earlier for ideas:\n\n> Path or hash?\n\n"))
    #expect(text.contains("do not act on it yet"))
  }

  @Test func aBrainstormTakesTheDraftBeforeAnyConversation() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      project.executableOverride = try standIn("claude", "cat > /dev/null")
      let fresh = project.newSession(agent: .claude)
      #expect(project.reviewRefusal(for: fresh, subject: .brainstorm) != nil)
      fresh.draft = "  Should the index live in SQLite?  "
      let notes = try Attachment.text("Read-heavy, 40k rows.", name: "notes.md")
      fresh.attachments = [notes]
      #expect(project.reviewRefusal(for: fresh, subject: .brainstorm) == nil)

      let advisors = await project.review(fresh, with: [.agy, .grok], subject: .brainstorm)
      #expect(advisors.map(\.session.agent) == [.agy, .grok])
      #expect(fresh.reviews.allSatisfy { $0.subject == .brainstorm })
      #expect(fresh.reviews.first?.idea == "Should the index live in SQLite?")
      #expect(fresh.draft.isEmpty)
      #expect(fresh.attachments.isEmpty)
      let sent = try #require(advisors.first?.session.transcript.lastPrompt)
      guard case .prompt(let text) = sent.kind else {
        Issue.record("No brief sent")
        return
      }
      #expect(text.contains("> Should the index live in SQLite?"))
      #expect(!text.contains(ReviewBrief.documentName))
      #expect(sent.attachments.map(\.name) == ["notes.md"])

      // Another agent joins on the round's idea, the composer empty.
      #expect(project.reviewRefusal(for: fresh, subject: .brainstorm, agent: .codex) == nil)
      let joined = try #require(await project.review(fresh, with: .codex, subject: .brainstorm))
      guard case .prompt(let joinedText)? = joined.session.transcript.lastPrompt?.kind else {
        Issue.record("No brief sent")
        return
      }
      #expect(joinedText.contains("> Should the index live in SQLite?"))
    }
  }

  @Test func ideasGoBackToBeWeighedNotActedOn() async throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    defer { project.stopAll() }
    project.executableOverride = try standIn("claude", "cat > /dev/null")
    let item = project.attach(try transcript("o9", prompt: "Plan the cache", answer: "Done."))
    let first = project.attach(
      try transcript("r9", prompt: "Ideas", answer: "Recommendation: SQLite.\\n\\nWhy: queries."),
      showing: false)
    let second = project.attach(
      try transcript("r10", prompt: "Ideas", answer: "Recommendation: a flat file."),
      showing: false)
    await item.session.loadHistory()
    await first.session.loadHistory()
    await second.session.loadHistory()
    for reviewer in [first, second] { reviewer.reviewOf = item.id }
    item.reviews = [
      ReviewLink(reviewerID: first.id, agent: .codex, subject: .brainstorm, idea: "Use SQLite?"),
      ReviewLink(reviewerID: second.id, agent: .grok, subject: .brainstorm, idea: "Use SQLite?"),
    ]
    guard case .ready(let result)? = project.reviewState(of: item.reviews[0]) else {
      Issue.record("No answer read")
      return
    }
    #expect(result.summary == "SQLite.")

    // Both settled already: the first turn end sends the round.
    #expect(project.reviewerTurnEnded(first, sendsBack: true))
    let sent = try #require(item.session.transcript.lastPrompt)
    guard case .prompt(let text) = sent.kind else {
      Issue.record("No ideas sent back")
      return
    }
    #expect(text.hasPrefix("The person asked Codex and Grok for ideas on this:\n\n> Use SQLite?"))
    #expect(text.contains("do not act on it yet"))
    #expect(sent.attachments.map(\.name) == ["review-codex.md", "review-grok.md"])
    #expect(item.reviews.isEmpty)
  }

  @Test func answersToAQuestionAnsweredMeanwhileStayOnTheirCards() async throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    defer { project.stopAll() }
    project.executableOverride = try standIn("claude", "cat > /dev/null")
    let item = project.attach(
      try transcript("o11", prompt: "Plan the cache", answer: "Path or hash?"))
    let advisor = project.attach(
      try transcript("r11", prompt: "Ideas", answer: "Recommendation: hash."), showing: false)
    await item.session.loadHistory()
    await advisor.session.loadHistory()
    advisor.reviewOf = item.id
    item.reviews = [
      ReviewLink(
        reviewerID: advisor.id, agent: .codex, subject: .question, idea: "Path or hash?",
        askID: "an-earlier-message")
    ]
    #expect(!project.sendBackIfSettled(item, sendsBack: true))
    #expect(item.reviews.count == 1)
    #expect(item.session.transcript.lastPrompt?.kind == .prompt("Plan the cache"))

    // Held while a turn runs: ideas are weighed between turns.
    let running = project.newSession(agent: .claude, select: false)
    running.session.send("working")
    #expect(running.session.status.isRunning)
    advisor.reviewOf = running.id
    running.reviews = item.reviews
    item.reviews = []
    #expect(!project.sendBackIfSettled(running, sendsBack: true))
    #expect(running.reviews.count == 1)
    advisor.reviewOf = item.id
    item.reviews = running.reviews
    running.reviews = []

    item.reviews[0].askID = "m-o11"
    #expect(project.sendBackIfSettled(item, sendsBack: true))
    guard case .prompt(let text)? = item.session.transcript.lastPrompt?.kind else {
      Issue.record("No ideas sent back")
      return
    }
    #expect(text.hasPrefix("Codex was given your last question for ideas."))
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

import Foundation
import Testing

@testable import DrakarKit

@Suite("A review's brief, and what the reviewer answered")
struct ReviewBriefTests {
  private func conversation() -> Transcript {
    var transcript = Transcript()
    transcript.addPrompt("Add a logout button", context: nil, attachments: [], running: false)
    transcript.apply(
      .itemCompleted(.init(id: "m1", parent: nil, kind: .text("Done: Logout.swift"))))
    return transcript
  }

  @Test func guessPrefersAWaitingPlanThenChanges() {
    #expect(
      ReviewSubject.guess(pendingPlan: "1. Do it", work: .wholeTree) == .plan("1. Do it"))
    #expect(ReviewSubject.guess(pendingPlan: "  ", work: .wholeTree) == .work(.wholeTree))
    #expect(ReviewSubject.guess(pendingPlan: nil, work: nil) == .answer)
  }

  @Test func guessTakesAnOpenQuestionBeforeTheWorkAndAYesOrNoOneAfter() {
    let open = ClosingAsk(kind: .question, text: "Path or hash?")
    let yesOrNo = ClosingAsk(kind: .question, text: "Want me to build it?", isYesOrNo: true)
    let offer = ClosingAsk(kind: .offer, text: "Say the word.")
    #expect(
      ReviewSubject.guess(pendingPlan: "1. Do it", question: open, work: nil) == .plan("1. Do it"))
    #expect(
      ReviewSubject.guess(pendingPlan: nil, question: open, work: .wholeTree)
        == .question("Path or hash?"))
    #expect(
      ReviewSubject.guess(pendingPlan: nil, question: yesOrNo, work: .wholeTree)
        == .work(.wholeTree))
    #expect(
      ReviewSubject.guess(pendingPlan: nil, question: yesOrNo, work: nil)
        == .question("Want me to build it?"))
    #expect(ReviewSubject.guess(pendingPlan: nil, question: offer, work: nil) == .answer)
  }

  @Test func aQuestionBriefQuotesItAndAsksForARecommendation() throws {
    let brief = try #require(
      ReviewBrief(
        subject: .question("Path or hash?"), transcript: conversation(), from: "Claude Code"))
    #expect(brief.prompt.contains("> Path or hash?"))
    #expect(brief.prompt.contains("must not answer for them"))
    #expect(brief.prompt.contains("Recommendation:"))
    #expect(!brief.prompt.contains("Verdict:"))
    #expect(brief.document != nil)
  }

  @Test func aBrainstormNeedsNoConversation() throws {
    let brief = try #require(
      ReviewBrief(
        subject: .brainstorm("Cache it?\n\nIn SQLite."), transcript: Transcript(),
        from: "Claude Code"))
    #expect(brief.document == nil)
    #expect(brief.prompt.contains("> Cache it?\n>\n> In SQLite."))
    #expect(!brief.prompt.contains(ReviewBrief.documentName))
    let withContext = try #require(
      ReviewBrief(subject: .brainstorm("Cache it?"), transcript: conversation(), from: "Codex"))
    #expect(withContext.prompt.contains(ReviewBrief.documentName))
    #expect(withContext.document != nil)
  }

  @Test func ideasReadTheRecommendationAndGoBackToBeWeighed() {
    let result = ReviewResult(text: "**Recommendation:** Key it by hash.\n\nWhy: renames.")
    #expect(result.recommendation == "Key it by hash.")
    #expect(result.summary == "Key it by hash.")
    #expect(result.verdict == nil)

    let one = ReviewResult.prompt(by: "Codex", of: .question)
    #expect(one.hasPrefix("Codex was given your last question for ideas."))
    #expect(one.contains("review.md"))
    #expect(one.hasSuffix("do not act on it yet."))
    let round = ReviewResult.prompt(
      by: [
        (reviewer: "Codex", document: "review-codex.md"),
        (reviewer: "Grok", document: "review-grok.md"),
      ],
      of: .brainstorm, idea: "Cache it?", failed: ["Antigravity"])
    #expect(
      round.hasPrefix("The person asked Codex and Grok for ideas on this:\n\n> Cache it?\n\n"))
    #expect(round.contains("Say where they agree and where they differ"))
    #expect(round.hasSuffix("Antigravity's answer failed, so it is not included."))
  }

  @Test func aBriefMidTurnSaysTheWorkIsUnfinished() throws {
    let running = try #require(
      ReviewBrief(
        subject: .work(.wholeTree), transcript: conversation(), from: "Claude Code",
        inProgress: true))
    #expect(running.prompt.contains(ReviewBrief.inProgressNote))
    #expect(running.prompt.hasSuffix("None is a fine answer."))
    let ended = try #require(
      ReviewBrief(subject: .work(.wholeTree), transcript: conversation(), from: "Claude Code"))
    #expect(!ended.prompt.contains("still working"))
  }

  @Test func noConversationNoBrief() {
    #expect(
      ReviewBrief(subject: .work(.wholeTree), transcript: Transcript(), from: "Claude Code")
        == nil)
  }

  @Test func scopedWorkBriefListsItsFilesAndCarriesItsEdits() throws {
    let scope = WorkScope(
      files: [
        .init(
          path: "Logout.swift",
          edits: [.init(path: "/repo/Logout.swift", change: .replace(old: "a\n", new: "b\n```\n"))]),
        .init(
          path: "New.swift", edits: [.init(path: "/repo/New.swift", change: .write(content: "x"))]),
      ], others: ["Other.swift"])
    let brief = try #require(
      ReviewBrief(subject: .work(scope), transcript: conversation(), from: "Claude Code"))
    #expect(brief.prompt.contains("review only the files listed below"))
    #expect(
      brief.prompt.contains("Files this conversation changed:\n- `Logout.swift`\n- `New.swift`"))
    #expect(brief.prompt.contains("not part of this review:\n- `Other.swift`"))
    #expect(brief.document!.contains("## Changes made in this conversation\n\n### `Logout.swift`"))
    #expect(brief.document!.contains("````diff\n-a\n+b\n+```\n````"))
    #expect(brief.document!.contains("Written whole"))
    // The edits come before the conversation, and a whole-tree brief carries none.
    let edits = try #require(brief.document!.range(of: "## Changes made"))
    let talk = try #require(brief.document!.range(of: "## Conversation"))
    #expect(edits.lowerBound < talk.lowerBound)
    let whole = try #require(
      ReviewBrief(
        subject: .work(WorkScope(files: [], others: ["Other.swift"])), transcript: conversation(),
        from: "Claude Code"))
    #expect(!whole.document!.contains("## Changes made"))
    #expect(whole.prompt.contains("No edit by this conversation's own tools was seen"))
    #expect(whole.prompt.contains("- `Other.swift`"))
  }

  @Test func scopedWorkBriefNamesWhatItLeavesOutForLength() {
    let big = String(repeating: "line\n", count: 600)
    let files = (1...3).map { index in
      WorkScope.File(
        path: "F\(index).swift",
        edits: [.init(path: "F\(index).swift", change: .replace(old: "", new: big))])
    }
    let text = ReviewBrief.changes(files, maxCharacters: 5_000)
    #expect(text.contains("### `F1.swift`"))
    #expect(!text.contains("### `F2.swift`"))
    #expect(
      text.contains("Left out for length, read them with `git diff`: `F2.swift`, `F3.swift`."))
  }

  @Test func workBriefAsksForTheDiffAndAShape() throws {
    let brief = try #require(
      ReviewBrief(
        subject: .work(.wholeTree), transcript: conversation(), title: "Logout",
        from: "Claude Code"))
    #expect(brief.prompt.contains("git diff"))
    #expect(brief.prompt.contains(ReviewBrief.documentName))
    #expect(brief.prompt.contains("Do not edit any file."))
    #expect(brief.prompt.contains("Verdict:"))
    #expect(brief.document!.hasPrefix("# Logout\n"))
    #expect(brief.document!.contains("held with Claude Code, sent to you for review"))
    #expect(brief.document!.contains("Add a logout button"))
    #expect(!brief.document!.contains("## The plan to review"))
  }

  @Test func planBriefCarriesThePlan() throws {
    let brief = try #require(
      ReviewBrief(subject: .plan("1. Add the button\n"), transcript: conversation(), from: "Codex"))
    #expect(
      brief.document!.contains("## The plan to review\n\n1. Add the button\n\n## Conversation"))
    #expect(brief.prompt.contains("before it is carried out"))
  }

  @Test func aBriefPromptStaysOutOfAHandover() throws {
    let brief = try #require(
      ReviewBrief(subject: .answer, transcript: conversation(), from: "Claude Code"))
    var reviewer = Transcript()
    reviewer.addPrompt(
      brief.prompt, context: nil,
      attachments: [AttachmentPreview(kind: .text, name: ReviewBrief.documentName, thumbnail: nil)],
      running: false)
    reviewer.apply(.itemCompleted(.init(id: "r1", parent: nil, kind: .text("Verdict: sound"))))
    let handover = try #require(TranscriptHandover(from: reviewer, from: "Codex", to: "Grok"))
    #expect(!handover.document.contains("Do not edit any file."))
    #expect(handover.document.contains("Verdict: sound"))
  }

  @Test func resultReadsTheVerdictAndCountsFindings() {
    let result = ReviewResult(
      text: """
        **Verdict:** sound with changes, one bug.

        1. [high] Crash on nil, at `A.swift:3`. Fix: guard.
        2) [low] Naming. Fix: rename.
        2026 was a year.
        """)
    #expect(result.verdict == "sound with changes, one bug.")
    #expect(result.findingCount == 2)
    #expect(result.summary == "sound with changes, one bug. (2 findings)")
    #expect(ReviewResult(text: "Looks fine.").summary == "No findings")
  }

  @Test func resultReadsAVerdictHeadingAndCountsOnlyTopLevelFindings() {
    let result = ReviewResult(
      text: """
        ## Verdict
        Needs rework.

        **1.** [high] Leak. Fix:
           1. Close it.
           2. Test it.
        > 3. A quoted step.
        ```
        4. In code.
        ```
        2. [low] Typo.
        """)
    #expect(result.verdict == "Needs rework.")
    #expect(result.findingCount == 2)
  }

  @Test func resultTakesTheLastTurnsLastText() throws {
    var transcript = conversation()
    transcript.addPrompt("Again", context: nil, attachments: [], running: false)
    transcript.apply(.itemCompleted(.init(id: "m2", parent: nil, kind: .text("Reading…"))))
    transcript.apply(.itemCompleted(.init(id: "s1", parent: "x", kind: .text("Subagent"))))
    transcript.apply(.itemCompleted(.init(id: "m3", parent: nil, kind: .text("Verdict: ok"))))
    #expect(try #require(ReviewResult(transcript: transcript)).text == "Verdict: ok")

    transcript.addPrompt("Silent", context: nil, attachments: [], running: false)
    #expect(ReviewResult(transcript: transcript) == nil)
  }

  @Test func returnPromptAndPlanFeedback() {
    #expect(ReviewResult.prompt(by: "Codex", of: .work).contains("Codex reviewed the work"))
    #expect(ReviewResult.prompt(by: "Codex", of: .work).contains(ReviewResult.documentName))
    let feedback = ReviewResult(text: "Verdict: ok").planFeedback(by: "Grok Build")
    #expect(feedback.hasPrefix("Grok Build reviewed the plan:\n\nVerdict: ok\n\n"))
  }

  @Test func aRoundOfReviewsGoesBackAsOneMessage() {
    #expect(ReviewResult.documentName(for: "Claude Code") == "review-claude-code.md")
    // One review alone: the prompt as before.
    #expect(
      ReviewResult.prompt(by: [(reviewer: "Codex", document: ReviewResult.documentName)], of: .work)
        == ReviewResult.prompt(by: "Codex", of: .work))
    let two = ReviewResult.prompt(
      by: [
        (reviewer: "Codex", document: "review-codex.md"),
        (reviewer: "Grok", document: "review-grok.md"),
      ], of: .answer, failed: ["Antigravity"])
    #expect(two.hasPrefix("Codex and Grok reviewed your last answer."))
    #expect(two.contains("review-codex.md and review-grok.md, one each"))
    #expect(two.contains("weigh them yourself"))
    #expect(two.hasSuffix("Antigravity's review failed, so it is not included."))

    let plan = ReviewResult.planFeedback([
      (reviewer: "Codex", result: ReviewResult(text: "Verdict: ok")),
      (reviewer: "Grok", result: ReviewResult(text: "Verdict: risky")),
    ])
    #expect(
      plan.hasPrefix("Codex and Grok reviewed the plan:\n\n## Codex\n\nVerdict: ok\n\n## Grok"))
    let alone = ReviewResult(text: "Verdict: ok")
    #expect(
      ReviewResult.planFeedback([(reviewer: "Codex", result: alone)])
        == alone.planFeedback(by: "Codex"))
  }
}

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
    #expect(ReviewSubject.guess(pendingPlan: "1. Do it", hasChanges: true) == .plan("1. Do it"))
    #expect(ReviewSubject.guess(pendingPlan: "  ", hasChanges: true) == .work)
    #expect(ReviewSubject.guess(pendingPlan: nil, hasChanges: false) == .answer)
  }

  @Test func noConversationNoBrief() {
    #expect(ReviewBrief(subject: .work, transcript: Transcript(), from: "Claude Code") == nil)
  }

  @Test func workBriefAsksForTheDiffAndAShape() throws {
    let brief = try #require(
      ReviewBrief(
        subject: .work, transcript: conversation(), title: "Logout", from: "Claude Code"))
    #expect(brief.prompt.contains("git diff"))
    #expect(brief.prompt.contains(ReviewBrief.documentName))
    #expect(brief.prompt.contains("Do not edit any file."))
    #expect(brief.prompt.contains("Verdict:"))
    #expect(brief.document.hasPrefix("# Logout\n"))
    #expect(brief.document.contains("held with Claude Code, sent to you for review"))
    #expect(brief.document.contains("Add a logout button"))
    #expect(!brief.document.contains("## The plan to review"))
  }

  @Test func planBriefCarriesThePlan() throws {
    let brief = try #require(
      ReviewBrief(subject: .plan("1. Add the button\n"), transcript: conversation(), from: "Codex"))
    #expect(
      brief.document.contains("## The plan to review\n\n1. Add the button\n\n## Conversation"))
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
}

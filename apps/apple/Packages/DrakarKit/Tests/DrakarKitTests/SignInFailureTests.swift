import DrakarKit
import Foundation
import Testing

@Suite("A request refused for its login")
struct SignInFailureTests {
  /// What Claude Code 2.1.346 wrote to a transcript file on 2026-12-14, trimmed.
  private static let expiredLine = #"""
    {"type":"assistant","uuid":"u2","timestamp":"2026-12-14T14:03:40.000Z","message":{"id":"m2","model":"<synthetic>","role":"assistant","usage":{"input_tokens":0,"output_tokens":0},"content":[{"type":"text","text":"Failed to authenticate: this login reached its time limit and cannot be renewed. Run `claude auth login` to sign in again, or use `claude setup-token` and set CLAUDE_CODE_OAUTH_TOKEN for unattended jobs"}]},"error":"authentication_failed","isApiErrorMessage":true}
    """#
  private static let promptLine = #"""
    {"type":"user","uuid":"u1","timestamp":"2026-12-14T14:03:39.000Z","message":{"role":"user","content":"land it"}}
    """#
  private static let expiredText =
    "Failed to authenticate: this login reached its time limit and cannot be renewed. Run `claude auth login` to sign in again, or use `claude setup-token` and set CLAUDE_CODE_OAUTH_TOKEN for unattended jobs"

  private func replayed(_ lines: String...) throws -> Transcript {
    var translator = ClaudeTranslator()
    var transcript = Transcript()
    for line in lines {
      for event in translator.history(try JSONValue.parse(Data(line.utf8))) {
        transcript.apply(event)
      }
    }
    return transcript
  }

  @Test func aTranscriptLineIsTheFailureWithItsPrompt() throws {
    let transcript = try replayed(Self.promptLine, Self.expiredLine)
    let failure = try #require(transcript.signInFailure)
    #expect(failure.prompt == "land it")
    let entry = try #require(transcript.entries.first { $0.id == failure.entryID })
    #expect(entry.apiError?.needsSignIn == true)
    #expect(entry.apiError?.title == "Not signed in")
    // The `result` repeating it adds nothing.
    var repeated = transcript
    repeated.apply(.turnEnded(TurnSummary(outcome: .failed, failureText: Self.expiredText)))
    #expect(repeated.entries.count == transcript.entries.count)
    #expect(repeated.signInFailure == failure)
  }

  /// A turn's `result` alone, with no typed line before it: the same card.
  @Test func aPlainFailureIsTypedByItsText() throws {
    var transcript = try replayed(Self.promptLine)
    transcript.apply(.turnStarted)
    transcript.apply(.turnEnded(TurnSummary(outcome: .failed, failureText: Self.expiredText)))
    let failure = try #require(transcript.signInFailure)
    #expect(failure.prompt == "land it")
    let entry = try #require(transcript.entries.last)
    #expect(entry.id == failure.entryID)
    #expect(entry.apiError?.kind == .authentication)
    #expect(entry.kind == .failure(Self.expiredText))
  }

  /// Refused after a reply: a turn cut off partway, or one a background task's report
  /// started. Sending the prompt again would redo what was answered.
  @Test func aRefusalAfterAReplyNamesNoPrompt() throws {
    let reply = #"""
      {"type":"assistant","uuid":"u3","timestamp":"2026-12-14T14:03:39.500Z","message":{"id":"m1","model":"claude-opus-5-5","role":"assistant","usage":{"input_tokens":1,"output_tokens":1},"content":[{"type":"text","text":"Started the tests in the background."}]}}
      """#
    let transcript = try replayed(Self.promptLine, reply, Self.expiredLine)
    let failure = try #require(transcript.signInFailure)
    #expect(failure.prompt == nil)
  }

  @Test func otherFailuresStayPlain() {
    var transcript = Transcript()
    transcript.apply(
      .turnEnded(TurnSummary(outcome: .failed, failureText: "Reached maximum number of turns (3)")))
    #expect(transcript.signInFailure == nil)
    #expect(transcript.entries.last?.apiError == nil)
  }

  @Test func theCLIsSignInWordsAreRecognised() {
    #expect(APIErrorNote.signIn(from: "Not logged in · Please run /login")?.kind == .authentication)
    #expect(APIErrorNote.signIn(from: Self.expiredText) != nil)
    #expect(APIErrorNote.signIn(from: "OAuth token has expired. Please obtain a new token") != nil)
    #expect(APIErrorNote.signIn(from: "The turn failed (error_max_turns).") == nil)
  }

  /// Anything after it settles it: the person moved on, so Retry would send out of turn.
  @Test func aPromptATurnOrAReplyEndsIt() throws {
    let base = try replayed(Self.promptLine, Self.expiredLine)
    #expect(base.signInFailure != nil)

    var prompted = base
    prompted.apply(.prompt(AgentEvent.Prompt(text: "again"), running: false))
    #expect(prompted.signInFailure == nil)

    var started = base
    started.apply(.turnStarted)
    #expect(started.signInFailure == nil)

    var replied = base
    let usage = TokenUsage(input: 1, cacheCreation: 0, cacheRead: 0, output: 1)
    let sample = AgentEvent.ContextSample(messageID: "m3", usage: usage, model: nil, at: nil)
    replied.apply(.usage(sample))
    #expect(replied.signInFailure == nil)
  }

  @Test func theStatusReadsItsJSON() throws {
    let json = #"""
      {"loggedIn": true, "authMethod": "claude.ai", "loginExpiresAt": "2027-01-11T09:08:08.061Z",
       "email": "someone@example.com", "orgName": "Example", "subscriptionType": "team"}
      """#
    let status = try #require(ClaudeAuthStatus(Data(json.utf8)))
    #expect(status.loggedIn)
    #expect(status.email == "someone@example.com")
    #expect(status.organization == "Example")
    let expiry = try #require(status.expiresAt)
    #expect(abs(expiry.timeIntervalSince1970 - 1_799_658_488.061) < 0.01)

    #expect(status.isSignedIn(at: expiry.addingTimeInterval(-60)))
    #expect(!status.isSignedIn(at: expiry.addingTimeInterval(60)))
    #expect(status.endsSoon(at: expiry.addingTimeInterval(-3 * 24 * 3600)))
    #expect(!status.endsSoon(at: expiry.addingTimeInterval(-8 * 24 * 3600)))
    #expect(!status.endsSoon(at: expiry.addingTimeInterval(60)))

    let out = try #require(ClaudeAuthStatus(Data(#"{"loggedIn": false}"#.utf8)))
    #expect(!out.isSignedIn(at: .now))
    #expect(ClaudeAuthStatus(Data("Logged in as someone".utf8)) == nil)
  }
}

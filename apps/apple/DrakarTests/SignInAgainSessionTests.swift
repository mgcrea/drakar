import DrakarKit
import Foundation
import Testing

@testable import Drakar

/// A request refused for its login: the card offers to sign in, and once the account is
/// signed in, to send again in a new process, which reads the new login.
@MainActor
@Suite("Signing in again")
struct SignInAgainSessionTests {

  private let folder: URL

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-signin-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  private static let refusalText =
    "Failed to authenticate: this login reached its time limit and cannot be renewed. Run `claude auth login` to sign in again"

  private static let refused = [
    #"{"type":"system","subtype":"init","cwd":"/tmp","session_id":"s-1","model":"m","permissionMode":"default"}"#,
    #"{"type":"assistant","error":"authentication_failed","message":{"id":"m-1","type":"message","role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"\#(refusalText)"}],"stop_reason":"stop_sequence","usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}},"parent_tool_use_id":null,"session_id":"s-1"}"#,
    #"{"type":"result","subtype":"success","is_error":true,"result":"\#(refusalText)","session_id":"s-1"}"#,
  ]

  private static let answered = [
    #"{"type":"system","subtype":"init","cwd":"/tmp","session_id":"s-1","model":"m","permissionMode":"default"}"#,
    #"{"type":"assistant","message":{"id":"m-2","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"Carrying on."}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":3,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}},"parent_tool_use_id":null,"session_id":"s-1"}"#,
    #"{"type":"result","subtype":"success","is_error":false,"result":"Carrying on.","session_id":"s-1"}"#,
  ]

  /// A stand-in `claude` whose first process refuses its first prompt for its login, as one
  /// holding a dead login would, and whose later processes answer: what a sign-in fixes
  /// only for a process started after it. Each launch adds a line to `<script>.launches`,
  /// each prompt to `<script>.prompts`.
  private func standIn() throws -> URL {
    let script = folder.appending(path: "claude")
    let quoted = { (line: String) in line.replacingOccurrences(of: "'", with: #"'\''"#) }
    let print = { (lines: [String]) in
      lines.map { "printf '%s\\n' '\(quoted($0))'\n" }.joined()
    }
    try Data(
      """
      #!/bin/sh
      echo x >> "$0.launches"
      prompt() {
        while read -r line; do
          case "$line" in *'"type":"user"'*) printf '%s\\n' "$line" >> "$0.prompts"; return;; esac
        done
      }
      prompt
      if [ "$(wc -l < "$0.launches")" -eq 1 ]; then
      \(print(Self.refused))else
      \(print(Self.answered))fi
      cat > /dev/null

      """.utf8
    ).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script
  }

  private func lines(_ script: URL, _ suffix: String) -> [String] {
    ((try? String(contentsOfFile: script.path + suffix, encoding: .utf8)) ?? "")
      .split(separator: "\n").map(String.init)
  }

  private func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<100 where !condition() {
      try await Task.sleep(for: .milliseconds(100))
    }
  }

  private func refusedSession(in project: Project) async throws -> (ProjectSession, URL) {
    _ = await AgentSession.environment.value
    let item = project.newSession(agent: .claude)
    let script = try standIn()
    item.session.executableOverride = script
    item.session.settleInterval = .milliseconds(200)
    item.session.send("land it")
    try await eventually {
      item.session.status.signInFailure != nil && !item.session.status.isRunning
    }
    return (item, script)
  }

  private func store(signedIn: Bool) -> SignInStore {
    SignInStore { _ in
      ClaudeAuthStatus(loggedIn: signedIn, expiresAt: .now.addingTimeInterval(28 * 24 * 3600))
    }
  }

  @Test func aRefusedLoginIsOneCardWithItsPrompt() async throws {
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let (item, _) = try await refusedSession(in: project)

    let failure = try #require(item.session.status.signInFailure)
    #expect(failure.prompt == "land it")
    let failures = item.session.transcript.entries.filter {
      if case .failure = $0.kind { true } else { false }
    }
    #expect(failures.count == 1)
    #expect(failures.first?.id == failure.entryID)
    #expect(failures.first?.apiError?.needsSignIn == true)
  }

  @Test func retryResumesInANewProcessAndSendsTheRefusedPrompt() async throws {
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let (item, script) = try await refusedSession(in: project)
    #expect(item.session.isProcessRunning)

    await item.retryAfterSignIn(store: store(signedIn: true))
    try await eventually {
      item.session.transcript.entries.last?.kind == .text("Carrying on.")
        && !item.session.status.isRunning
    }

    #expect(item.session.transcript.entries.last?.kind == .text("Carrying on."))
    #expect(lines(script, ".launches").count == 2)
    let prompts = lines(script, ".prompts")
    #expect(prompts.count == 2)
    #expect(prompts.last?.contains("land it") == true)
    #expect(item.session.status.signInFailure == nil)
    #expect(
      item.session.transcript.entries.contains {
        $0.kind == .notice("Signed in again: resuming in a new process.")
      })
  }

  @Test func retrySendsNothingWhileTheAccountIsSignedOut() async throws {
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let (item, script) = try await refusedSession(in: project)
    item.draft = "something else"

    await item.retryAfterSignIn(store: store(signedIn: false))
    try await Task.sleep(for: .milliseconds(300))

    #expect(lines(script, ".launches").count == 1)
    #expect(item.session.status.signInFailure != nil)
    #expect(item.draft == "something else")
  }

  @Test func theComposersTextGoesInsteadOfTheRefusedPrompt() async throws {
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let (item, script) = try await refusedSession(in: project)
    item.draft = "  commit it instead  "

    await item.retryAfterSignIn(store: store(signedIn: true))
    try await eventually {
      item.session.transcript.entries.last?.kind == .text("Carrying on.")
        && !item.session.status.isRunning
    }

    #expect(item.draft.isEmpty)
    #expect(lines(script, ".prompts").last?.contains("commit it instead") == true)
    #expect(lines(script, ".prompts").last?.contains("land it") == false)
  }

  /// A second click while the first Retry waits on the status read or the old process
  /// sends nothing more.
  @Test func aSecondRetryWhileOneRunsSendsNothing() async throws {
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let (item, script) = try await refusedSession(in: project)
    let store = store(signedIn: true)

    async let first: Void = item.retryAfterSignIn(store: store)
    async let second: Void = item.retryAfterSignIn(store: store)
    _ = await (first, second)
    try await eventually {
      item.session.transcript.entries.last?.kind == .text("Carrying on.")
        && !item.session.status.isRunning
    }

    #expect(lines(script, ".launches").count == 2)
    #expect(lines(script, ".prompts").count == 2)
    #expect(!item.isRetryingAfterSignIn)
  }

  @Test func whatRetrySendsFallsBackToContinue() async throws {
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let item = project.newSession(agent: .claude)
    let answered = SignInFailure(entryID: "notice#1", prompt: nil)
    #expect(item.retryText(for: answered) == ProjectSession.resumeText)
    #expect(item.retryText(for: SignInFailure(entryID: "notice#1", prompt: "land it")) == "land it")
    item.draft = " typed \n"
    #expect(item.retryText(for: answered) == "typed")
  }

  @Test func aStatusReadRecentlyIsNotReadAgainUnlessForced() async throws {
    var reads = 0
    let store = SignInStore { _ in
      reads += 1
      return ClaudeAuthStatus(loggedIn: true)
    }
    let account = ClaudeAccount(directory: folder, isDefault: false)
    #expect(await store.refresh(account)?.loggedIn == true)
    #expect(await store.refresh(account)?.loggedIn == true)
    #expect(reads == 1)
    await store.refresh(account, force: true)
    #expect(reads == 2)
    #expect(store.status(of: account)?.loggedIn == true)
  }
}

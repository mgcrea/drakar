import DrakarKit
import Foundation
import Testing

@testable import Drakar

/// A turn a usage limit refused: the session reads as limited until the reset rather than
/// idle, its card offers to go on by itself, and a held prompt goes once the limit lifts.
@MainActor
@Suite("Usage limits")
struct UsageLimitSessionTests {

  private let folder: URL

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-limit-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  /// 2100-01-01: a reset that is always ahead.
  private static let reset: Double = 4_102_444_800

  private static let refused = [
    #"{"type":"system","subtype":"init","cwd":"/tmp","session_id":"s-1","model":"m","permissionMode":"default"}"#,
    #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"seven_day","resetsAt":\#(Int(reset)),"unifiedWindows":{"seven_day":{"utilization":1,"resetsAt":\#(Int(reset))}}},"session_id":"s-1"}"#,
    #"{"type":"assistant","error":"rate_limit","message":{"id":"m-1","type":"message","role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"You've hit your weekly limit · resets Jan 1 at 1am (Europe/Paris)"}],"stop_reason":"stop_sequence","usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}},"parent_tool_use_id":null,"session_id":"s-1"}"#,
    #"{"type":"result","subtype":"success","is_error":true,"result":"You've hit your weekly limit · resets Jan 1 at 1am (Europe/Paris)","session_id":"s-1"}"#,
  ]

  private static let answered = [
    #"{"type":"system","subtype":"init","cwd":"/tmp","session_id":"s-1","model":"m","permissionMode":"default"}"#,
    #"{"type":"assistant","message":{"id":"m-2","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"Carrying on."}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":3,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}},"parent_tool_use_id":null,"session_id":"s-1"}"#,
    #"{"type":"result","subtype":"success","is_error":false,"result":"Carrying on.","session_id":"s-1"}"#,
  ]

  /// A stand-in `claude` refused on its first prompt and answering its second; the control
  /// requests Drakar sends between them are no prompt.
  private func standIn() throws -> URL {
    let script = folder.appending(path: "claude")
    // Each line in single quotes, its own (You've) closed, escaped and reopened.
    let quoted = { (line: String) in line.replacingOccurrences(of: "'", with: #"'\''"#) }
    let print = { (lines: [String]) in
      lines.map { "printf '%s\\n' '\(quoted($0))'\n" }.joined()
    }
    try Data(
      """
      #!/bin/sh
      prompt() { while read -r line; do case "$line" in *'"type":"user"'*) return;; esac; done; }
      prompt
      \(print(Self.refused))prompt
      \(print(Self.answered))cat > /dev/null

      """.utf8
    ).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script
  }

  private func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<100 where !condition() {
      try await Task.sleep(for: .milliseconds(100))
    }
  }

  private func refusedSession(in project: Project) async throws -> ProjectSession {
    _ = await AgentSession.environment.value
    let item = project.newSession(agent: .claude)
    item.session.executableOverride = try standIn()
    item.session.settleInterval = .milliseconds(200)
    item.session.send("start")
    try await eventually { item.usageLimit != nil && !item.session.status.isRunning }
    return item
  }

  @Test func aRefusedTurnReadsAsLimitedUntilTheReset() async throws {
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let item = try await refusedSession(in: project)

    let limit = try #require(item.usageLimit)
    #expect(limit.window == .sevenDay)
    #expect(limit.resetsAt == Date(timeIntervalSince1970: Self.reset))
    #expect(RowState(item) == .limited)
    #expect(TabStatus.of(item) == .limited)
    #expect(item.urgency == nil)
    #expect(item.limitLine?.hasPrefix("Weekly limit · resets ") == true)
    // One card, not a reply and then the same words again in red.
    let failures = item.session.transcript.entries.filter {
      if case .failure = $0.kind { true } else { false }
    }
    #expect(failures.count == 1)
    #expect(failures.first?.apiError?.kind == .rateLimit)
    #expect(item.session.status.usageLimitEntryID == failures.first?.id)
    // Past the reset, it is only idle.
    #expect(item.usageLimit(at: Date(timeIntervalSince1970: Self.reset + 1)) == nil)
  }

  @Test func aHeldPromptGoesOnceTheLimitLifts() async throws {
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let item = try await refusedSession(in: project)

    var sent = false
    // A reset already past: the hold goes at once.
    item.holdResume("continue", until: .now.addingTimeInterval(-60)) { sent = true }
    #expect(item.heldResume?.text == "continue")
    try await eventually { sent && item.usageLimit == nil && !item.session.status.isRunning }

    #expect(sent)
    #expect(item.heldResume == nil)
    #expect(item.session.status.usageLimit == nil)
    #expect(RowState(item) != .limited)
    #expect(item.session.transcript.entries.last?.kind == .text("Carrying on."))
  }

  @Test func aCancelledHoldSendsNothing() async throws {
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let item = try await refusedSession(in: project)

    var sent = false
    item.holdResume("continue", until: .now.addingTimeInterval(1)) { sent = true }
    item.cancelHeldResume()
    try await Task.sleep(for: .seconds(2))
    #expect(!sent)
    #expect(item.heldResume == nil)
    #expect(item.usageLimit != nil)
  }

  /// The window's own entry point takes the composer's text, which the hold then owns.
  @Test func holdingTakesTheDraft() async throws {
    let project = Project(folder: folder)
    defer { project.stopAll() }
    let item = try await refusedSession(in: project)

    item.draft = "  pick up where you left off  "
    project.holdResume(item)
    #expect(item.heldResume?.text == "pick up where you left off")
    #expect(item.heldResume?.at == Date(timeIntervalSince1970: Self.reset + 60))
    #expect(item.draft.isEmpty)
    #expect(item.limitLine?.hasPrefix("Weekly limit · continues ") == true)
    // Cancelled from the card, the words go back before what was typed since.
    item.draft = "also this"
    item.cancelHeldResume(restoring: true)
    #expect(item.draft == "pick up where you left off\n\nalso this")

    item.draft = ""
    project.holdResume(item)
    #expect(item.heldResume?.text == ProjectSession.resumeText)
    item.cancelHeldResume(restoring: true)
    #expect(item.draft.isEmpty)
  }
}

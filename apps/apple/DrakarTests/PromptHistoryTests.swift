import DrakarKit
import Foundation
import Testing

@testable import Drakar

/// The Sessions search past a row's title and last prompt: every prompt the session was sent,
/// read from each agent's own files.
@Suite("Prompt history search")
struct PromptHistoryTests {

  private static func lines(_ objects: [[String: Any]]) -> Data {
    let text = objects.map { object in
      String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }
    return Data((text.joined(separator: "\n") + "\n").utf8)
  }

  @Test func claudeReadsTypedPromptsOnly() {
    let data = Self.lines([
      ["type": "user", "message": ["role": "user", "content": "Fix the login flow"]],
      [
        "type": "user",
        "message": [
          "role": "user",
          "content": [
            ["type": "text", "text": "<system-reminder>skills</system-reminder>"],
            ["type": "text", "text": "Then add a retry"],
          ],
        ],
      ],
      ["type": "user", "isMeta": true, "message": ["role": "user", "content": "skill body"]],
      ["type": "user", "isSidechain": true, "message": ["role": "user", "content": "subagent"]],
      [
        "type": "user",
        "message": [
          "role": "user",
          "content": [["type": "tool_result", "tool_use_id": "t1", "content": "output"]],
        ],
      ],
      [
        "type": "user",
        "message": [
          "role": "user",
          "content": "<command-name>/review</command-name><command-args>auth</command-args>",
        ],
      ],
      ["type": "assistant", "message": ["role": "assistant", "content": "user said"]],
    ])
    #expect(
      PromptHistory.claudePrompts(in: data) == [
        "Fix the login flow", "Then add a retry", "/review auth",
      ])
  }

  @Test func codexDropsContextAndDuplicates() {
    let data = Self.lines([
      [
        "type": "response_item",
        "payload": [
          "type": "message", "role": "user",
          "content": [
            ["type": "input_text", "text": "<environment_context>cwd</environment_context>"]
          ],
        ],
      ],
      [
        "type": "response_item",
        "payload": [
          "type": "message", "role": "user",
          "content": [["type": "input_text", "text": "Rename the parser"]],
        ],
      ],
      ["type": "event_msg", "payload": ["type": "user_message", "message": "Rename the parser"]],
      ["type": "event_msg", "payload": ["type": "user_message", "message": "Now the tests"]],
      [
        "type": "response_item",
        "payload": [
          "type": "message", "role": "assistant",
          "content": [["type": "output_text", "text": "Done"]],
        ],
      ],
    ])
    #expect(PromptHistory.codexPrompts(in: data) == ["Rename the parser", "Now the tests"])
  }

  @Test func grokUnwrapsQueriesAndSkipsReminders() {
    let data = Self.lines([
      ["type": "system", "content": "You are Grok"],
      ["type": "user", "content": [["type": "text", "text": "<user_info>OS</user_info>"]]],
      [
        "type": "user", "synthetic_reason": "system_reminder",
        "content": [["type": "text", "text": "reminder"]],
      ],
      [
        "type": "user",
        "content": [["type": "text", "text": "<user_query>\nMove the sidebar\n</user_query>"]],
      ],
    ])
    #expect(PromptHistory.grokPrompts(in: data) == ["Move the sidebar"])
  }

  @Test func antigravityKeepsItsConversationsLines() {
    let data = Self.lines([
      ["display": "first", "conversationId": "ABC-1"],
      ["display": "other", "conversationId": "def-2"],
      ["display": "/usage", "type": "slash_command"],
      ["display": "second", "conversationId": "abc-1"],
    ])
    #expect(
      PromptHistory.antigravityPrompts(in: data, conversationID: "abc-1") == ["first", "second"])
  }

  @Test func typedKeepsLongPrompts() {
    let long = String(repeating: "a", count: 25_000)
    #expect(PromptHistory.typed(long) == long)
    #expect(PromptHistory.typed("  \n ") == nil)
    #expect(PromptHistory.typed("[Request interrupted by user]") == nil)
  }

  @Test func sourceFollowsTheProvider() {
    let home = URL(filePath: "/tmp/agy-home", directoryHint: .isDirectory)
    var agy = SessionSummary(
      sessionID: "abc", account: ClaudeAccount(directory: home, isDefault: true),
      file: home.appending(path: "conversations/abc.db"), modified: .now, size: 0)
    agy.provider = "agy"
    #expect(PromptHistory.source(of: agy).path == "/tmp/agy-home/history.jsonl")

    var grok = agy
    grok.provider = "grok"
    grok.file = URL(filePath: "/tmp/grok/sessions/p/abc/summary.json")
    #expect(PromptHistory.source(of: grok).path == "/tmp/grok/sessions/p/abc/chat_history.jsonl")
  }

  @Test func indexMatchesWordsAcrossTextsAndPromptsAndRereadsChangedFiles() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "PromptHistoryTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "s1.jsonl")
    try Self.lines([
      ["type": "user", "message": ["role": "user", "content": "Rework the keychain access"]]
    ]).write(to: file)
    let summary = SessionSummary(
      sessionID: "s1", account: ClaudeAccount(directory: folder, isDefault: true), file: file,
      modified: .now, size: 0)
    let item = PromptSearchItem(
      key: "row", sessionID: "s1", texts: ["Sidebar polish", nil], summary: summary)
    let index = PromptHistoryIndex()

    // One word in the title, one in an older prompt.
    #expect(await index.matches(SessionFilter("sidebar KEYCHAIN"), in: [item]) == ["row"])
    #expect(await index.matches(SessionFilter("keychain notarize"), in: [item]).isEmpty)
    #expect(await index.matches(SessionFilter(""), in: [item]).isEmpty)

    // A file that grew is read again.
    try Self.lines([
      ["type": "user", "message": ["role": "user", "content": "Rework the keychain access"]],
      ["type": "user", "message": ["role": "user", "content": "Then notarize the build"]],
    ]).write(to: file)
    #expect(await index.matches(SessionFilter("keychain notarize"), in: [item]) == ["row"])
  }

  @Test func missingFileMatchesOnTextsAlone() async {
    let summary = SessionSummary(
      sessionID: "gone",
      account: ClaudeAccount(directory: URL(filePath: "/nonexistent"), isDefault: true),
      file: URL(filePath: "/nonexistent/gone.jsonl"), modified: .now, size: 0)
    let item = PromptSearchItem(key: "k", sessionID: "gone", texts: ["Title"], summary: summary)
    let index = PromptHistoryIndex()
    #expect(await index.matches(SessionFilter("title"), in: [item]) == ["k"])
    #expect(await index.matches(SessionFilter("gon"), in: [item]) == ["k"])
    #expect(await index.matches(SessionFilter("other"), in: [item]).isEmpty)
  }
}

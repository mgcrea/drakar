import DrakarKit
import Foundation
import Testing

/// Where a Codex fork cut before a prompt resumes, from the thread's stored items.
@Suite("Codex fork from a prompt")
struct CodexForkPointTests {
  private func prompt(_ turn: String, id: String, client: String?, _ text: String) -> JSONValue {
    .object([
      "turnId": .string(turn),
      "item": .object([
        "type": .string("userMessage"), "id": .string(id),
        "clientId": client.map(JSONValue.string) ?? .null,
        "content": .array([CodexInput.text(text)]),
      ]),
    ])
  }

  private func answer(_ turn: String, id: String) -> JSONValue {
    .object([
      "turnId": .string(turn),
      "item": .object([
        "type": .string("agentMessage"), "id": .string(id), "text": .string("Done."),
      ]),
    ])
  }

  /// Three turns: the second took a steered prompt, the third was typed in Codex's terminal.
  private var entries: [JSONValue] {
    [
      prompt("turn-1", id: "i-1", client: "c-1", "One"), answer("turn-1", id: "a-1"),
      prompt("turn-2", id: "i-2", client: "c-2", "Two"), answer("turn-2", id: "a-2"),
      prompt("turn-2", id: "i-3", client: "c-3", "Steered"), answer("turn-2", id: "a-3"),
      prompt("turn-3", id: "i-4", client: nil, "Three"), answer("turn-3", id: "a-4"),
    ]
  }

  /// A history prompt is named as a prompt sent here is: by the id its client gave it,
  /// else by Codex's own for the item.
  @Test func historyPromptsCarryTheirID() {
    var transcript = Transcript()
    for event in CodexTranslator.history(entries) { transcript.apply(event) }
    let prompts = transcript.entries.filter { if case .prompt = $0.kind { true } else { false } }
    #expect(prompts.map(\.messageID) == ["c-1", "c-2", "c-3", "i-4"])
  }

  @Test func theCutIsTheTurnBeforeThePrompts() {
    #expect(CodexTranslator.resumePoint(before: "c-2", in: entries) == .after("turn-1"))
    #expect(CodexTranslator.resumePoint(before: "i-4", in: entries) == .after("turn-2"))
    // By Codex's item id too, whatever the client called it.
    #expect(CodexTranslator.resumePoint(before: "i-2", in: entries) == .after("turn-1"))
  }

  @Test func beforeTheFirstPromptThereIsNothingToKeep() {
    #expect(CodexTranslator.resumePoint(before: "c-1", in: entries) == .start)
  }

  /// Codex forks through whole turns: a prompt steered into one has no cut before it.
  @Test func noCutBeforeASteeredPrompt() {
    #expect(CodexTranslator.resumePoint(before: "c-3", in: entries) == nil)
    #expect(CodexTranslator.resumePoint(before: "not-there", in: entries) == nil)
  }

  /// A fork's history ends with the turn it was cut at.
  @Test func historyThroughATurn() {
    #expect(CodexTranslator.entries(entries, throughTurn: "turn-2").count == 6)
    #expect(CodexTranslator.entries(entries, throughTurn: "turn-1").count == 2)
    #expect(CodexTranslator.entries(entries, throughTurn: "gone").count == entries.count)
  }
}

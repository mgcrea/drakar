import DrakarKit
import Foundation
import MCPKit
import Testing

@testable import DrakarMCP

@Suite("drakar_review")
struct ReviewToolTests {
  let source = FakeSessionSource()

  static let lead = "6F9619FF-8B86-4011-B42D-00C04FC964FF"

  private func call(_ arguments: MCPKit.JSONValue, allowWrites: Bool = true) async -> ToolResult {
    await Tools.table(source: source)
      .call(name: "drakar_review", arguments: arguments, allowWrites: allowWrites)
  }

  private static func arguments(
    lead: String = lead, prompt: String = "Review the parser",
    models: MCPKit.JSONValue = ["codex/gpt-6.2-astra"]
  ) -> MCPKit.JSONValue {
    ["lead": .string(lead), "prompt": .string(prompt), "models": models]
  }

  private static func names(_ count: Int) -> MCPKit.JSONValue {
    .array((0..<count).map { .string("codex/model-\($0)") })
  }

  @Test("It takes lead, prompt, and models or reviewers, and nothing else")
  func schema() throws {
    let tool = try #require(Tools.table(source: source).tool(named: "drakar_review"))
    #expect(Set(tool.properties.keys) == ["lead", "prompt", "models", "reviewers"])
    #expect(Set(tool.required) == ["lead", "prompt"])
    #expect(tool.properties["models"]?["minItems"] == 1)
    #expect(tool.properties["models"]?["maxItems"] == 8)
    #expect(tool.properties["models"]?["uniqueItems"] == true)
    #expect(tool.mutates)
    #expect(tool.annotations.destructiveHint == false)
  }

  @Test("One reviewer or several reach the source in one call, in order", arguments: [1, 2, 8])
  func passesModels(_ count: Int) async {
    let result = await call(
      Self.arguments(lead: Self.lead.lowercased(), models: Self.names(count)))
    #expect(!result.isError, "\(result.text)")
    #expect(
      source.reviewed
        == .init(
          lead: Self.lead, prompt: "Review the parser",
          reviewers: .named((0..<count).map { "codex/model-\($0)" }), readsUnasked: false))
    #expect(source.calls == ["review Review the parser"])
  }

  @Test("A number of reviewers is the source's to pick", arguments: [2, "2"] as [MCPKit.JSONValue])
  func passesCount(_ count: MCPKit.JSONValue) async {
    let result = await call(["lead": .string(Self.lead), "prompt": "Go", "reviewers": count])
    #expect(!result.isError, "\(result.text)")
    #expect(source.reviewed?.reviewers == .count(2))
  }

  @Test("Reads go unasked only while agents may answer permission prompts")
  func readsUnasked() async {
    for allowed in [false, true] {
      source.allowsPermissions = allowed
      _ = await call(Self.arguments())
      #expect(source.reviewed?.readsUnasked == allowed)
    }
  }

  @Test(
    "The source's JSON is forwarded as written, in one text block for every protocol revision",
    arguments: MCPVersion.supported)
  func forwardsVerbatim(_ version: MCPVersion) async {
    source.reviewReport = "{ \"workers\": [{\"session\": \"s1\"}],\n  \"panel\": \"p1\" }"
    let result = await call(Self.arguments())
    #expect(
      result.json(for: version)["content"]
        == [["type": "text", "text": .string(source.reviewReport)]])
  }

  @Test(
    "A missing or unreadable argument is refused before the source is asked",
    arguments: [
      ["prompt": "Go", "models": ["codex/a"]],
      ["lead": .string(lead), "models": ["codex/a"]],
      ["lead": .string(lead), "prompt": "Go"],
      arguments(lead: "aaaaaaaa"),
      arguments(prompt: "  "),
      arguments(models: []),
      arguments(models: "codex/a"),
      arguments(models: names(9)),
      arguments(models: ["codex/a", " "]),
      arguments(models: ["codex/a", nil]),
      arguments(models: ["codex/a", 1]),
      arguments(models: ["codex/a", "claude/b", " codex/a "]),
      ["lead": .string(lead), "prompt": "Go", "reviewers": 0],
      ["lead": .string(lead), "prompt": "Go", "reviewers": 9],
      ["lead": .string(lead), "prompt": "Go", "reviewers": 1, "models": ["codex/a"]],
    ] as [MCPKit.JSONValue])
  func refusals(_ arguments: MCPKit.JSONValue) async {
    let result = await call(arguments)
    #expect(result.isError)
    #expect(source.calls.isEmpty)
  }

  @Test(
    "An extra argument is refused by name, not ignored", arguments: ["role", "model", "folder"])
  func extraRefused(_ name: String) async {
    let result = await call([
      "lead": .string(Self.lead), "prompt": "Go", "models": ["codex/a"], name: "x",
    ])
    #expect(result.isError)
    #expect(result.text.contains("Leave out: \(name)."))
    #expect(source.calls.isEmpty)
  }

  @Test("With writes off, or a licence that refuses work, nothing is reviewed")
  func notAllowed() async {
    var result = await call(Self.arguments(), allowWrites: false)
    #expect(result.isError)
    source.refusal = "Your trial has ended."
    result = await call(Self.arguments())
    #expect(result.isError)
    #expect(result.text == "Your trial has ended.")
    #expect(source.calls.isEmpty)
  }

  @Test("The source's refusal reaches the caller")
  func sourceRefusal() async {
    source.writeError = SessionError("No model named codex/a.")
    let result = await call(Self.arguments())
    #expect(result.isError)
    #expect(result.text == "No model named codex/a.")
  }
}

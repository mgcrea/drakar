import DrakarKit
import Foundation
import MCPKit
import Testing

@testable import DrakarMCP

@Suite("drakar_delegate")
struct DelegateToolTests {
  let source = FakeSessionSource()

  static let lead = "6F9619FF-8B86-4011-B42D-00C04FC964FF"
  static let id = "bbbbbbbb-2222"

  private func call(_ arguments: MCPKit.JSONValue, allowWrites: Bool = true) async -> ToolResult {
    await Tools.table(source: source)
      .call(name: "drakar_delegate", arguments: arguments, allowWrites: allowWrites)
  }

  private static func arguments(
    lead: String = lead, role: String = "research", prompt: String = "Map the parser"
  ) -> MCPKit.JSONValue {
    ["lead": .string(lead), "role": .string(role), "prompt": .string(prompt)]
  }

  private func startable(cwd: String? = nil) {
    source.startedID = Self.id
    source.details = [
      Self.id: SessionDetail(
        row: SessionRow(
          id: Self.id, agent: .codex, folder: "/srv/app", cwd: cwd, state: .working,
          place: .window, readOnly: true))
    ]
  }

  @Test("It takes lead, role and prompt, and an optional choice")
  func schema() throws {
    let tool = try #require(Tools.table(source: source).tool(named: "drakar_delegate"))
    #expect(Set(tool.properties.keys) == ["lead", "role", "prompt", "choice"])
    #expect(Set(tool.required) == ["lead", "role", "prompt"])
    #expect(
      tool.properties["role"]?["enum"] == [
        "research", "implementation", "review", "fact_research", "testing",
      ])
    #expect(tool.description.contains("drakar_wait with until settled"))
  }

  @Test("Ending the worker is left to the team's cleanup instructions, never told outright")
  func cleanupDescription() throws {
    let tool = try #require(Tools.table(source: source).tool(named: "drakar_delegate"))
    #expect(tool.description.contains("follow your team's cleanup instructions"))
    #expect(tool.description.contains("Only when they ask you to end workers after review"))
    #expect(tool.description.contains("close_tab and reviewed_worker true"))
    #expect(tool.description.contains("otherwise leave the session open"))
    #expect(!tool.description.contains("Once you are done with the session, end it"))
  }

  @Test(
    "Each role reaches the source with the lead and the prompt", arguments: DelegateRole.allCases)
  func passesRole(_ role: DelegateRole) async {
    startable()
    let result = await call(Self.arguments(role: role.rawValue))
    #expect(!result.isError, "\(result.text)")
    #expect(
      source.delegated
        == .init(
          lead: Self.lead, role: role.rawValue, prompt: "Map the parser", readsUnasked: false))
    #expect(source.calls == ["delegate \(role.rawValue) Map the parser"])
  }

  @Test func parallelChoice() async {
    startable()
    let result = await call([
      "lead": .string(Self.lead), "role": "research", "prompt": "Map", "choice": "codex/default",
    ])
    #expect(!result.isError)
    #expect(source.delegated?.choice == "codex/default")
  }

  @Test("The lead and the role are handed on in one spelling, whatever their case")
  func normalizes() async {
    startable()
    let result = await call(Self.arguments(lead: Self.lead.lowercased(), role: "Review"))
    #expect(!result.isError, "\(result.text)")
    #expect(source.delegated?.lead == Self.lead)
    #expect(source.delegated?.role == "review")
  }

  @Test("Reads go unasked only while agents may answer permission prompts")
  func readsUnasked() async {
    startable()
    for allowed in [false, true] {
      source.allowsPermissions = allowed
      _ = await call(Self.arguments())
      #expect(source.delegated?.readsUnasked == allowed)
    }
  }

  @Test("It answers as drakar_start_session does: the lede, naming where it runs, and the row")
  func answersLikeStart() async {
    startable()
    var result = await call(Self.arguments())
    #expect(result.text == StartedSession.lede(sessionID: Self.id, folder: "/srv/app"))
    #expect(result.structuredContent?["session"]?["id"] == .string(Self.id))
    #expect(result.structuredContent?["session"]?["agent"] == "codex")
    #expect(result.structuredContent?["session"]?["readOnly"] == true)

    startable(cwd: "/srv/app-worktree")
    result = await call(Self.arguments())
    #expect(result.text == StartedSession.lede(sessionID: Self.id, folder: "/srv/app-worktree"))
  }

  @Test("A session gone before it could be read is still answered by its id")
  func answersGone() async {
    source.startedID = Self.id
    let result = await call(Self.arguments())
    #expect(!result.isError)
    #expect(result.text.hasPrefix("Started \(Self.id) in "))
    #expect(result.structuredContent?["session"] == ["id": .string(Self.id)])
  }

  @Test(
    "A missing or unreadable argument is refused before the source is asked",
    arguments: [
      ["role": "research", "prompt": "Go"],
      ["lead": .string(lead), "prompt": "Go"],
      ["lead": .string(lead), "role": "research"],
      arguments(lead: "aaaaaaaa"),
      arguments(role: "deploy"),
      arguments(prompt: "  "),
      ["lead": .int(1), "role": "research", "prompt": "Go"],
    ] as [MCPKit.JSONValue])
  func refusals(_ arguments: MCPKit.JSONValue) async {
    let result = await call(arguments)
    #expect(result.isError)
    #expect(source.calls.isEmpty)
  }

  @Test(
    "An override is refused by name, not ignored",
    arguments: ["folder", "agent", "model", "account", "mode", "read_only"])
  func overrideRefused(_ name: String) async {
    let result = await call([
      "lead": .string(Self.lead), "role": "research", "prompt": "Go", name: "x",
    ])
    #expect(result.isError)
    #expect(result.text.contains("Leave out: \(name)."))
    #expect(source.calls.isEmpty)
  }

  @Test("With writes off, or a licence that refuses work, nothing is delegated")
  func notAllowed() async {
    startable()
    var result = await call(Self.arguments(), allowWrites: false)
    #expect(result.isError)
    source.refusal = "Your trial has ended."
    result = await call(Self.arguments())
    #expect(result.isError)
    #expect(result.text == "Your trial has ended.")
    #expect(source.calls.isEmpty)
  }

  @Test("The source's refusal, a team at its cap, reaches the caller")
  func sourceRefusal() async {
    source.writeError = SessionError("This team already has 3 sessions at work.")
    let result = await call(Self.arguments())
    #expect(result.isError)
    #expect(result.text == "This team already has 3 sessions at work.")
  }
}

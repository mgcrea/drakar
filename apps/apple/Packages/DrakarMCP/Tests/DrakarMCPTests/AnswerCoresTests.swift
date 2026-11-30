import DrakarKit
import Testing

@testable import DrakarMCP

/// The answer rules the MCP tools and the phone share (`QuestionAnswers`, `FormAnswer`).
@Suite("Answers by intent")
struct AnswerCoresTests {
  static let questions = PermissionRequest(
    toolName: "AskUserQuestion",
    input: .object([
      "questions": .array([
        .object([
          "question": .string("Which?"),
          "options": .array([.object(["label": .string("A")]), .object(["label": .string("B")])]),
        ]),
        .object(["question": .string("Why?"), "options": .array([])]),
      ])
    ]), toolUseID: "toolu_1",
    kind: ClaudeTools.kind(name: "AskUserQuestion", input: .null))

  @Test func everyQuestionAnswered() throws {
    let decision = try QuestionAnswers.decision(
      ["Which?": "A", "Why?": "Speed"], for: Self.questions)
    guard case .allow(let input, _) = decision else {
      Issue.record("not an allow")
      return
    }
    #expect(input["answers"]?["Which?"]?.stringValue == "A")
    #expect(input["questions"] != nil)
  }

  @Test func anUnansweredQuestionRefused() {
    #expect(throws: SessionError("Answer every question: \"Why?\" has no answer.")) {
      _ = try QuestionAnswers.decision(["Which?": "A", "Why?": ""], for: Self.questions)
    }
  }

  @Test func aQuestionNotAskedRefused() {
    #expect(
      throws: SessionError("The request does not ask \"Who?\". It asks \"Which?\", \"Why?\".")
    ) {
      _ = try QuestionAnswers.decision(["Who?": "me"], for: Self.questions)
    }
  }

  @Test func aPermissionPromptIsNotAQuestion() {
    let bash = PermissionRequest(
      toolName: "Bash", input: .object(["command": .string("ls")]), toolUseID: "toolu_2",
      kind: ClaudeTools.kind(name: "Bash", input: .object(["command": .string("ls")])))
    #expect(throws: SessionError.self) { _ = try QuestionAnswers.decision([:], for: bash) }
  }

  static func form(required: Bool) throws -> Elicitation {
    try #require(
      Elicitation(
        claudeRequest: .object([
          "mcp_server_name": .string("github"),
          "message": .string("Pick a repo"),
          "requested_schema": .object([
            "type": .string("object"),
            "properties": .object([
              "repo": .object(["type": .string("string"), "title": .string("Repository")])
            ]),
            "required": .array(required ? [.string("repo")] : []),
          ]),
        ])))
  }

  @Test func aFormAcceptedWithItsValues() throws {
    let answer = try FormAnswer.accept(
      ["repo": .text("drakar")], for: try Self.form(required: true))
    #expect(answer == .accept(["repo": .string("drakar")]))
  }

  @Test func aRequiredFieldLeftEmptyRefusedByItsTitle() throws {
    let form = try Self.form(required: true)
    #expect {
      _ = try FormAnswer.accept([:], for: form)
    } throws: { error in
      (error as? SessionError)?.message.hasPrefix("Repository: ") == true
    }
  }

  @Test func aLinkIsNotAccepted() throws {
    let link = try #require(
      Elicitation(
        claudeRequest: .object([
          "mcp_server_name": .string("github"), "message": .string("Sign in"),
          "mode": .string("url"), "url": .string("https://example.com/auth"),
        ])))
    #expect(throws: SessionError("This asks you to open a link, which only the Mac can do.")) {
      _ = try FormAnswer.accept([:], for: link)
    }
  }
}

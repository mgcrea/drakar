import DrakarKit
import Foundation
import MCPKit

extension Tools {
  /// The most reviewers one `drakar_review` starts.
  static let reviewersMaximum = 8

  /// `drakar_review`'s arguments, all of them: any other is refused.
  private static let reviewArguments: Set<String> = ["lead", "prompt", "models"]

  static func addReview(to table: inout ToolTable, source: some SessionSource) {
    table.add(
      MCPTool(
        name: "drakar_review",
        description:
          "Have your work reviewed by the models you name, when you are the lead of a tab with "
          + "a team: one for a targeted review, or several that review at the same time, each "
          + "on its own and without seeing the others. Only models the person configured for "
          + "your team's Parallel review role can be named. Every reviewer is read-only and works in "
          + "your tab's project. Returns JSON with the panel's id and its workers once they "
          + "have started, not their reviews: call drakar_wait with until settled on their "
          + "sessions, again while it answers timedOut. Refused when the panel would take the "
          + "team past its limit. To let the team pick one reviewer, call drakar_delegate with "
          + "role review.",
        properties: [
          "lead": [
            "type": "string", "format": "uuid",
            "description":
              "Your own tab's id, the UUID Drakar gave you as the lead; not a session id.",
          ],
          "prompt": [
            "type": "string", "minLength": 1,
            "description":
              "What to review, sent to every reviewer. Drakar asks them for a JSON array of findings: ask for no other format. They see none of your conversation: say all they need.",
          ],
          "models": [
            "type": "array",
            "items": ["type": "string", "minLength": 1],
            "minItems": 1, "maxItems": .int(reviewersMaximum), "uniqueItems": true,
            "description":
              "The reviewers, one for each agent/model (codex/gpt-6.2-astra), as your team's review role has them, none twice.",
          ],
        ],
        required: ["lead", "prompt", "models"],
        gate: .requiresWrites,
        annotations: .mutating(destructive: false, idempotent: false))
    ) { arguments in
      let extra = (arguments.objectValue ?? [:]).keys
        .filter { !reviewArguments.contains($0) }.sorted()
      guard extra.isEmpty else {
        throw SessionError(
          "drakar_review takes lead, prompt and models only. Leave out: "
            + "\(extra.joined(separator: ", ")).")
      }
      let given = try Arguments.requiredString(arguments["lead"], name: "lead")
      guard let lead = UUID(uuidString: given) else {
        throw SessionError("lead must be your tab's id, a UUID.")
      }
      let prompt = try Arguments.requiredString(arguments["prompt"], name: "prompt")
      let models = try reviewModels(arguments["models"])
      if let refusal = await source.workRefusal() { throw SessionError(refusal) }

      // The source's JSON as it wrote it, and once: structured content would reach a client of
      // 2025-06-18 as a second text block, and the app reads the result back as one document.
      return .text(
        try await source.review(
          lead: lead.uuidString, prompt: prompt, models: models,
          readsUnasked: await source.permissionsAllowed()))
    }
  }

  /// The models asked for, in order. A repeat is refused rather than dropped: the caller
  /// counted on that many reviewers.
  private static func reviewModels(_ value: MCPKit.JSONValue?) throws -> [String] {
    guard let items = value?.arrayValue, (1...reviewersMaximum).contains(items.count) else {
      throw SessionError("models must be a list of 1 to \(reviewersMaximum) agent/model names.")
    }
    var models: [String] = []
    for item in items {
      guard let model = try Arguments.string(item, name: "Each of models") else {
        throw SessionError("Each of models must name an agent/model, not be empty.")
      }
      guard !models.contains(model) else {
        throw SessionError("models names \(model) twice: give each once.")
      }
      models.append(model)
    }
    return models
  }
}

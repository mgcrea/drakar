import DrakarKit
import Foundation
import MCPKit

extension Tools {
  /// The most reviewers one `drakar_review` starts.
  static let reviewersMaximum = 8

  /// `drakar_review`'s arguments, all of them: any other is refused.
  private static let reviewArguments: Set<String> = ["lead", "prompt", "models", "reviewers"]

  static func addReview(to table: inout ToolTable, source: some SessionSource) {
    table.add(
      MCPTool(
        name: "drakar_review",
        description:
          "Have your work reviewed, when you are the lead of a tab with a team: by one reviewer, "
          + "or several that review at the same time, each on its own and without seeing the "
          + "others. Give reviewers, how many you want, and Drakar picks them from your team's "
          + "Parallel review role by the usage each has left; or models, to name them yourself "
          + "among those the person configured. Not both. Every reviewer is read-only and works "
          + "in your tab's project. Returns JSON with the panel's id and its workers once they "
          + "have started, not their reviews: call drakar_wait with until settled on their "
          + "sessions, again while it answers timedOut. A worker with an error has not started, "
          + "and skipped says who was left out and why when fewer than you asked for have usage "
          + "left: go on with the others. Refused when the panel would take the team past its "
          + "limit, or when nobody can review.",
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
              "The reviewers, one for each agent/model (codex/gpt-6.2-astra), as your team's review role has them, none twice. Only when the task needs these: otherwise give reviewers.",
          ],
          "reviewers": [
            "type": "integer", "minimum": 1, "maximum": .int(reviewersMaximum),
            "description":
              "How many reviewers, for Drakar to pick: of different vendors first, leaving out those out of usage. May start fewer.",
          ],
        ],
        required: ["lead", "prompt"],
        gate: .requiresWrites,
        annotations: .mutating(destructive: false, idempotent: false))
    ) { arguments in
      let extra = (arguments.objectValue ?? [:]).keys
        .filter { !reviewArguments.contains($0) }.sorted()
      guard extra.isEmpty else {
        throw SessionError(
          "drakar_review takes lead, prompt and either reviewers or models. Leave out: "
            + "\(extra.joined(separator: ", ")).")
      }
      let given = try Arguments.requiredString(arguments["lead"], name: "lead")
      guard let lead = UUID(uuidString: given) else {
        throw SessionError("lead must be your tab's id, a UUID.")
      }
      let prompt = try Arguments.requiredString(arguments["prompt"], name: "prompt")
      let pick = try reviewerPick(arguments)
      if let refusal = await source.workRefusal() { throw SessionError(refusal) }

      // The source's JSON as it wrote it, and once: structured content would reach a client of
      // 2025-06-18 as a second text block, and the app reads the result back as one document.
      return .text(
        try await source.review(
          lead: lead.uuidString, prompt: prompt, reviewers: pick,
          readsUnasked: await source.permissionsAllowed()))
    }
  }

  private static func reviewerPick(_ arguments: MCPKit.JSONValue) throws -> ReviewerPick {
    let count = try Arguments.int(arguments["reviewers"], name: "reviewers")
    let names = arguments["models"].flatMap { $0.isNull ? nil : $0 }
    switch (count, names) {
    case (let count?, nil):
      guard (1...reviewersMaximum).contains(count) else {
        throw SessionError("reviewers must be 1 to \(reviewersMaximum).")
      }
      return .count(count)
    case (nil, let names?): return .named(try reviewModels(names))
    case (nil, nil):
      throw SessionError("Give reviewers, how many you want, or models, to name them.")
    case (_?, _?):
      throw SessionError("Give reviewers or models, not both.")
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

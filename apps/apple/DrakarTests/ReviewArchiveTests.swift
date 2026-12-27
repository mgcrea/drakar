import Foundation
import Testing

@testable import Drakar

@MainActor
struct ReviewArchiveTests {
  @Test func archivePreservesOriginalsAndConsolidation() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let panel = ReviewPanel(
      lead: "test", prompt: "Check", choices: ["claude/opus", "agy/default"], directory: folder)
    try panel.save()
    let reply =
      #"[{"severity":"high","file":"a.pdf","page":4,"observation":"Missing","justification":"See page 4","sources":["p4"],"correction":"Add","confidence":"medium"}]"#
    panel.workers[0].reply = "```json\n" + reply + "\n```"
    panel.workers[1].reply = "Unstructured answer"
    panel.consolidation = "Investigate"
    try panel.save()
    let file = folder.appending(path: panel.id.uuidString + ".json")
    let record = try JSONDecoder().decode(ReviewPanel.Record.self, from: Data(contentsOf: file))
    #expect(record.workers[0].findings?.first?.page == 4)
    #expect(record.workers[1].findings == nil)
    #expect(record.workers[1].reply == "Unstructured answer")
    #expect(record.consolidation == "Investigate")
    #expect(try !panel.launchReport().contains("Missing"))
  }

  @Test func oldPresetsKeepFallback() throws {
    var team = try JSONDecoder().decode(AgentTeam.self, from: Data("{}".utf8))
    #expect(team.review.strategy == .fallback)
    team = try JSONDecoder().decode(
      AgentTeam.self, from: Data(#"{"reviewPanel":true,"limit":5}"#.utf8))
    #expect(team.review.strategy == .parallel)
    #expect(team.review.maxWorkers == 5)
    let restored = try JSONDecoder().decode(AgentTeam.self, from: JSONEncoder().encode(team))
    #expect(restored.instructions(lead: UUID()).contains("Use drakar_review with the same lead ID"))
  }
}

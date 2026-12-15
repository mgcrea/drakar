import Foundation
import Observation
import SupportKit

struct TeamWorker: Codable, Equatable {
  var agent: AgentKind
  var model = ""
}

/// A preset selects workers. The session in which it is picked remains the lead.
struct AgentTeam: Identifiable, Codable, Equatable {
  var id = UUID()
  var name = "New Team"
  var limit = 3
  var proactive = false
  var research = TeamWorker(agent: .claude)
  var implementation = TeamWorker(agent: .claude)
  var review = TeamWorker(agent: .codex)

  func worker(for role: String) -> TeamWorker? {
    switch role {
    case "research": research
    case "implementation": implementation
    case "review": review
    default: nil
    }
  }

  func instructions(lead: UUID) -> String {
    let approach =
      proactive
      ? "Actively look for independent work to delegate in parallel."
      : "Delegate only when a separate worker would improve the result."
    return """
      [Drakar team for this turn]
      You are the lead. \(approach) Keep planning, integration and final verification yourself.
      Use drakar_delegate with lead "\(lead.uuidString)", role and a self-contained prompt.
      Roles: research and review are read-only. Implementation may edit the same checkout.
      Assign disjoint files and avoid concurrent edits to the same files. No more than \(limit) workers at once.
      Use drakar_wait with until "turn_end" on returned session IDs and review each reply and diff.
      If delegation is unavailable, explain why and continue locally. Do not bypass the team with other launch tools.
      """
  }
}

@Observable
final class TeamStore {
  static let shared = TeamStore()
  private static let key = "drakar.teams"
  private let defaults: UserDefaults
  var teams: [AgentTeam] {
    didSet {
      if let data = try? JSONEncoder().encode(teams) {
        defaults.set(data, forKey: Self.key)
      }
    }
  }

  func nameAvailable(_ name: String, excluding id: UUID? = nil) -> Bool {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmed.isEmpty
      && !teams.contains {
        $0.id != id
          && $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
            .localizedCaseInsensitiveCompare(trimmed) == .orderedSame
      }
  }

  func add(copying original: AgentTeam? = nil) -> UUID {
    var team = original ?? AgentTeam()
    team.id = UUID()
    let base =
      original.map { String(localized: "\($0.name) Copy") } ?? String(localized: "New Team")
    team.name = base
    var number = 2
    while !nameAvailable(team.name) {
      team.name = "\(base) \(number)"
      number += 1
    }
    teams.append(team)
    return team.id
  }

  init(defaults: UserDefaults = SupportDefaults.store) {
    self.defaults = defaults
    teams =
      defaults.data(forKey: Self.key).flatMap {
        try? JSONDecoder().decode([AgentTeam].self, from: $0)
      } ?? []
  }
}

extension ProjectSession {
  func teamInstructions(for text: String, store: TeamStore = .shared) -> String? {
    guard !session.isOnRunner, !session.isReadOnly, !session.readsOnly,
      startedBy == nil, reviewOf == nil,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/"),
      let team = store.teams.first(where: { $0.id == teamID })
    else { return nil }
    return team.instructions(lead: id)
  }
}

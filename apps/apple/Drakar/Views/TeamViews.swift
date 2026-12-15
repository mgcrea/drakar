import SwiftUI

/// The team the session leads, on the composer's toolbar after the model: Solo, or one of the
/// teams set up in Settings. Nothing while no team is set up. A team deleted since it was
/// picked reads as Solo.
struct TeamPill: View {
  @Binding var teamID: UUID?

  var body: some View {
    let teams = TeamStore.shared.teams
    if !teams.isEmpty {
      let selected = teams.first { $0.id == teamID }
      let name = selected.map(Self.name(of:)) ?? String(localized: "Solo")
      Menu {
        Picker("Team", selection: Binding(get: { selected?.id }, set: { teamID = $0 })) {
          Text("Solo").tag(UUID?.none)
          ForEach(teams) { team in
            Text(Self.name(of: team)).tag(UUID?.some(team.id))
          }
        }
        .pickerStyle(.inline)
      } label: {
        // The pill keeps its full width (`pillMenu`), so a long name is cut here; the
        // tooltip has it whole.
        Label(
          name.count > 20 ? "\(name.prefix(19))…" : name,
          systemImage: selected == nil ? "person" : "person.3"
        )
        .pill(filled: false)
      }
      .pillMenu()
      .help(
        selected == nil
          ? String(localized: "Solo: this session works alone. Pick a team for it to lead.")
          : String(localized: "Team: \(name). This session leads it and can delegate work.")
      )
      .accessibilityLabel("Team")
      .accessibilityValue(name)
      .accessibilityIdentifier("composer.team")
    }
  }

  private static func name(of team: AgentTeam) -> String {
    let name = team.name.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? String(localized: "Untitled Team") : name
  }
}

import DrakarKit
import SwiftUI

struct TeamsSettingsPane: View {
  private let store = TeamStore.shared
  @State private var selection: UUID?
  @State private var routing = false
  @State private var deleting: AgentTeam?

  private var current: AgentTeam? {
    store.teams.first { $0.id == selection } ?? store.teams.first
  }

  var body: some View {
    GeometryReader { bounds in
      // Leave at least 375 points for the form beside the team list.
      if bounds.size.width >= 538 {
        HStack(spacing: 0) {
          VStack(spacing: 0) {
            List(selection: selected) {
              ForEach(store.teams) { team in
                Text(verbatim: team.name).lineLimit(1).help(team.name).tag(team.id)
              }
            }
            .listStyle(.inset)
            .accessibilityLabel("Teams")
            Divider()
            actions.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            routingButton.padding(10)
          }
          .frame(width: 162)
          .padding(.top, 8)
          Divider()
          detail
        }
      } else {
        VStack(spacing: 0) {
          HStack {
            if current != nil {
              Picker("Team", selection: selected) {
                if routing { Text("Account Routing").tag(UUID?.none) }
                ForEach(store.teams) { team in
                  Text(verbatim: team.name).tag(Optional(team.id))
                }
              }
              .labelsHidden()
              .frame(maxWidth: 170)
            }
            actions
            Spacer()
            routingButton
          }.padding(10)
          Divider()
          detail
        }
      }
    }
    .confirmationDialog(
      "Delete “\(deleting?.name ?? "")”?",
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
      titleVisibility: .visible, presenting: deleting
    ) { team in
      Button("Delete Team", role: .destructive) {
        store.teams.removeAll { $0.id == team.id }
        selection = store.teams.first?.id
      }
    } message: { _ in
      Text("Sessions using this team will continue solo.")
    }
  }

  private var selected: Binding<UUID?> {
    Binding(
      get: { routing ? nil : current?.id },
      set: { id in
        if let id {
          selection = id
          routing = false
        }
      })
  }

  private var routingButton: some View {
    Button("Account Routing", systemImage: "arrow.triangle.branch") {
      routing.toggle()
    }
    .buttonStyle(.borderless)
    .foregroundStyle(routing ? Color.accentColor : Color.primary)
    .accessibilityAddTraits(routing ? .isSelected : [])
    .accessibilityIdentifier("settings.teams.routing")
  }

  private var actions: some View {
    HStack(spacing: 12) {
      Button("Add Team", systemImage: "plus") {
        selection = store.add()
        routing = false
      }
      .help("Add Team")
      .accessibilityIdentifier("settings.teams.add")
      Button("Delete Team", systemImage: "minus") { deleting = current }
        .disabled(current == nil || routing)
        .help("Delete Team")
        .accessibilityIdentifier("settings.teams.delete")
      Button("Duplicate Team", systemImage: "plus.square.on.square") {
        guard let current else { return }
        selection = store.add(copying: current)
        routing = false
      }
      .disabled(current == nil || routing)
      .help("Duplicate Team")
      .accessibilityIdentifier("settings.teams.duplicate")
    }
    .buttonStyle(.borderless)
    .labelStyle(.iconOnly)
  }

  @ViewBuilder private var detail: some View {
    if routing {
      Form { ClaudeRoutingSection() }.formStyle(.grouped)
    } else if let current {
      TeamEditor(
        team: Binding(
          get: {
            store.teams.first { $0.id == current.id } ?? current
          },
          set: { updated in
            if let index = store.teams.firstIndex(where: { $0.id == updated.id }) {
              store.teams[index] = updated
            }
          })
      ).id(current.id)
    } else {
      ContentUnavailableView {
        Label("No Teams", systemImage: "person.3")
      } description: {
        Text(
          "Choose who handles research, implementation and review. Select a team in the composer to lead it."
        )
      } actions: {
        Button("Add Team") { selection = store.add() }
      }
    }
  }
}

private struct TeamEditor: View {
  @Binding var team: AgentTeam
  @State private var draft: String?
  private var name: String { draft ?? team.name }

  var body: some View {
    Form {
      Section {
        TextField(
          "Name",
          text: Binding(
            get: { name },
            set: { value in
              draft = value
              if TeamStore.shared.nameAvailable(value, excluding: team.id) {
                team.name = value.trimmingCharacters(in: .whitespacesAndNewlines)
              }
            })
        )
        .accessibilityIdentifier("settings.team.name")
      } footer: {
        if !TeamStore.shared.nameAvailable(name, excluding: team.id) {
          Text("Enter a unique name. This team is still saved as “\(team.name)”.")
            .foregroundStyle(.red)
        }
      }
      Section {
        WorkerRow(
          title: "Research", access: "Reads only", role: "research", worker: $team.research)
        WorkerRow(
          title: "Implementation", access: "Edits files", role: "implementation",
          worker: $team.implementation)
        WorkerRow(title: "Review", access: "Reads only", role: "review", worker: $team.review)
      } header: {
        Text("Workers")
      } footer: {
        Text(
          "Choose this team from Solo in the composer. The lead needs access to Drakar’s MCP server with Allow writes turned on."
        )
      }
      Section {
        Stepper(value: $team.limit, in: 1...6) {
          LabeledContent("Workers at once", value: "\(team.limit)")
        }
        .accessibilityIdentifier("settings.team.limit")
        Toggle(isOn: $team.proactive) {
          Text("Delegate proactively")
          Text(
            "Ask the lead to look for independent tasks it can run in parallel."
          )
        }
        .accessibilityIdentifier("settings.team.proactive")
      }
    }
    .formStyle(.grouped)
    .task { loadModels() }
  }

  /// Every agent's list, since any may be picked; one already read is not asked for again.
  private func loadModels() {
    let catalog = ModelCatalog.shared
    catalog.load(
      folder: FileManager.default.homeDirectoryForCurrentUser, account: WorkerRow.claudeAccount)
    catalog.loadCodex()
    catalog.loadAgy()
    catalog.loadGrok()
  }
}

/// A role, what it may do to the files, and the agent and model that fill it.
private struct WorkerRow: View {
  let title: LocalizedStringKey
  let access: LocalizedStringKey
  /// For the pickers' identifiers.
  let role: String
  @Binding var worker: TeamWorker

  /// The account new Claude Code sessions take, whose models are listed.
  static var claudeAccount: ClaudeAccount {
    ClaudeChoice.newSessionAccount ?? AccountStore.shared.shellAccount
  }

  /// Picking another agent drops the model, which only the agent it was picked for has.
  private var agent: Binding<AgentKind> {
    Binding {
      worker.agent
    } set: { agent in
      guard agent != worker.agent else { return }
      worker = TeamWorker(agent: agent)
    }
  }

  private var models: [ModelOption]? {
    switch worker.agent {
    case .claude:
      ModelCatalog.shared.models(for: Self.claudeAccount).map { models in
        // "Default (recommended)" is the first choice already.
        ClaudeChoice.offered(models, keeping: worker.model).filter { $0.value != "default" }
      }
    case .codex: ModelCatalog.shared.codexModels
    case .agy: ModelCatalog.shared.agyModels
    case .grok: ModelCatalog.shared.grokModels
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(title)
        Spacer()
        Text(access).font(.caption).foregroundStyle(.secondary)
      }
      HStack(spacing: 8) {
        Picker("Agent", selection: agent) {
          ForEach(AgentKind.allCases, id: \.self) { agent in
            Text(agent.name).tag(agent)
          }
        }
        .frame(width: 130)
        .accessibilityIdentifier("settings.team.\(role).agent")
        AgentModelPicker(
          title: "Model", defaultLabel: "Default model", selection: $worker.model,
          models: models, identifier: "settings.team.\(role).model"
        )
        .frame(maxWidth: .infinity)
      }.labelsHidden()
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(title))
  }
}

#Preview {
  TeamsSettingsPane()
}

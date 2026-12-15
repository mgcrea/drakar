import DrakarKit
import SwiftUI

/// What the Teams section has open: a team's editor, or the question before a delete. Held by
/// the pane, which presents both (`teamPresentations`): a form's row may go while it shows one.
struct TeamEditing {
  struct Draft: Identifiable {
    var team: AgentTeam
    var isNew: Bool
    var id: UUID { team.id }
  }

  var draft: Draft?
  var deleting: AgentTeam?
}

/// Settings › Agents › Teams: the saved teams, one row each. A team is edited in a sheet, so
/// the pane stays short however many there are.
struct TeamsSection: View {
  @Binding var editing: TeamEditing

  private var store: TeamStore { .shared }

  var body: some View {
    Section {
      ForEach(store.teams) { team in
        TeamRow(team: team) {
          editing.draft = TeamEditing.Draft(team: team, isNew: false)
        } delete: {
          editing.deleting = team
        }
      }
      Button("Add Team…", systemImage: "plus") {
        var team = AgentTeam()
        team.name = Self.freeName(team.name, among: store.teams.map(\.name))
        editing.draft = TeamEditing.Draft(team: team, isNew: true)
      }
      .buttonStyle(.borderless)
      .accessibilityIdentifier("settings.teams.add")
    } header: {
      Text("Teams")
    } footer: {
      Text(
        "Choose a team from Solo in the composer. The current session leads it and needs access to Drakar’s MCP server with Allow writes turned on."
      )
    }
  }

  /// `name`, else with the first number that makes it one of its own: "New Team 2".
  static func freeName(_ name: String, among taken: [String]) -> String {
    var candidate = name
    var number = 2
    while taken.contains(where: { isSameName($0, candidate) }) {
      candidate = "\(name) \(number)"
      number += 1
    }
    return candidate
  }

  static func isSameName(_ one: String, _ other: String) -> Bool {
    one.trimmingCharacters(in: .whitespacesAndNewlines)
      .localizedCaseInsensitiveCompare(other.trimmingCharacters(in: .whitespacesAndNewlines))
      == .orderedSame
  }
}

private struct TeamRow: View {
  let team: AgentTeam
  let edit: () -> Void
  let delete: () -> Void

  var body: some View {
    LabeledContent {
      HStack(spacing: 8) {
        Button("Edit…", action: edit)
          .controlSize(.small)
          .accessibilityLabel("Edit \(team.name)")
          .accessibilityIdentifier("settings.teams.edit")
        Button("Delete", systemImage: "minus.circle", action: delete)
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .foregroundStyle(.secondary)
          .help("Delete this team")
          .accessibilityLabel("Delete \(team.name)")
          .accessibilityIdentifier("settings.teams.delete")
      }
    } label: {
      Text(verbatim: team.name)
        .lineLimit(1)
      Text(
        "Research: \(team.research.agent.shortName) · Implementation: \(team.implementation.agent.shortName) · Review: \(team.review.agent.shortName)"
      )
    }
  }
}

extension View {
  /// The Teams section's editor sheet and delete question.
  func teamPresentations(_ editing: Binding<TeamEditing>) -> some View {
    modifier(TeamPresentations(editing: editing))
  }
}

private struct TeamPresentations: ViewModifier {
  @Binding var editing: TeamEditing

  func body(content: Content) -> some View {
    content
      .sheet(item: $editing.draft) { draft in
        TeamEditor(team: draft.team, isNew: draft.isNew)
      }
      .confirmationDialog(
        "Delete “\(editing.deleting?.name ?? "")”?",
        isPresented: Binding(
          get: { editing.deleting != nil },
          set: { if !$0 { editing.deleting = nil } }),
        titleVisibility: .visible, presenting: editing.deleting
      ) { team in
        Button("Delete Team", role: .destructive) {
          TeamStore.shared.teams.removeAll { $0.id == team.id }
        }
      } message: { _ in
        Text("Sessions using this team go on without it.")
      }
  }
}

/// One team's name, workers and limits. Edits a copy, stored by Save, so Cancel leaves the
/// team as it was.
private struct TeamEditor: View {
  @State var team: AgentTeam
  let isNew: Bool

  @Environment(\.dismiss) private var dismiss
  @FocusState private var isNameFocused: Bool

  private var name: String { team.name.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// Another team has the name, which is all a menu shows of one.
  private var isNameTaken: Bool {
    TeamStore.shared.teams.contains {
      $0.id != team.id && TeamsSection.isSameName($0.name, name)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      Text(isNew ? "New Team" : "Edit Team")
        .font(.headline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 16)
      Form {
        Section {
          TextField("Name", text: $team.name)
            .focused($isNameFocused)
            .accessibilityIdentifier("settings.team.name")
        } footer: {
          if isNameTaken {
            Text("Another team has this name.")
              .foregroundStyle(.red)
              .accessibilityIdentifier("settings.team.nameTaken")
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
      Divider()
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("settings.team.cancel")
        Button(isNew ? "Add" : "Save", action: save)
          .keyboardShortcut(.defaultAction)
          .disabled(name.isEmpty || isNameTaken)
          .accessibilityIdentifier("settings.team.save")
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 12)
    }
    .frame(width: 540, height: 480)
    .onAppear { isNameFocused = isNew }
    .task { loadModels() }
  }

  private func save() {
    guard !name.isEmpty, !isNameTaken else { return }
    var saved = team
    saved.name = name
    let store = TeamStore.shared
    if let index = store.teams.firstIndex(where: { $0.id == saved.id }) {
      store.teams[index] = saved
    } else {
      store.teams.append(saved)
    }
    dismiss()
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
    LabeledContent {
      HStack(spacing: 8) {
        Picker("Agent", selection: agent) {
          ForEach(AgentKind.allCases, id: \.self) { agent in
            Text(agent.name).tag(agent)
          }
        }
        .frame(width: 130)
        .accessibilityIdentifier("settings.team.\(role).agent")
        AgentModelPicker(
          title: "Model",
          defaultLabel: "Default model",
          selection: $worker.model,
          models: models,
          identifier: "settings.team.\(role).model"
        )
        .frame(width: 190)
      }
      .labelsHidden()
    } label: {
      Text(title)
      Text(access)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(title))
  }
}

#Preview("Editor") {
  TeamEditor(team: AgentTeam(), isNew: true)
}

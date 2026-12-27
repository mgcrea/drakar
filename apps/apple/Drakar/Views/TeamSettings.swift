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
        if store.defaultTeamID == team.id { store.defaultTeamID = nil }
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
      Button("Delete Team", systemImage: "minus") {
        store.saveName()
        deleting = current
      }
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
  private let store = TeamStore.shared

  var body: some View {
    Form {
      TeamNameSection(id: team.id, saved: team.name)
      Section {
        Toggle(
          isOn: Binding(
            get: { store.defaultTeamID == team.id },
            set: { store.defaultTeamID = $0 ? team.id : nil })
        ) {
          Text("Lead with this team by default")
          Text("New sessions on this Mac start with this team instead of Solo.")
        }
        .accessibilityIdentifier("settings.team.default")
      }
      Section {
        WorkerRow(
          title: "Code Research", access: "Reads only", role: "research", worker: $team.research)
        WorkerRow(
          title: "Fact Research", access: "Reads only", role: "fact_research",
          worker: $team.factResearch)
        WorkerRow(
          title: "Implementation", access: "Edits files", role: "implementation",
          worker: $team.implementation)
        WorkerRow(title: "Testing", access: "Edits files", role: "testing", worker: $team.testing)
        WorkerRow(title: "Review", access: "Reads only", role: "review", worker: $team.review)
      } header: {
        Text("Workers")
      } footer: {
        Text(
          """
          Off keeps the role’s settings but skips it. Auto lets the lead decide. Always tells the lead to delegate whenever the role applies.
          Choose this team from Solo in the composer. The lead needs access to Drakar’s MCP server with Allow writes turned on.
          Fallback tries agents in order and runs one at a time. Parallel lets the lead choose multiple agents within the role and team limits.
          """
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
        Toggle(isOn: $team.continuesLimited) {
          Text("Continue limited workers with another agent")
          Text(
            "A worker stopped by a usage limit goes on with another of your Claude accounts, or with its role’s next choice, half-finished edits included."
          )
        }
        .accessibilityIdentifier("settings.team.continuesLimited")
        Picker(selection: $team.cleanup) {
          Text("After the lead reviews it").tag(WorkerCleanup.afterReview)
          Text("When the lead’s turn ends").tag(WorkerCleanup.afterLead)
          Text("Manually").tag(WorkerCleanup.manual)
        } label: {
          Text("Close workers")
          Text(cleanupDetail)
        }
        .accessibilityIdentifier("settings.team.cleanup")
      }
    }
    .formStyle(.grouped)
    .task { loadModels() }
  }

  private var cleanupDetail: LocalizedStringKey {
    switch team.cleanup {
    case .afterReview:
      "The lead ends each worker that succeeded once it has reviewed it. Workers that failed, hit a limit or asked a question stay open."
    case .afterLead: "Workers stay open until the lead’s turn is over."
    case .manual: "Workers stay open until you close them."
    }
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

/// The team's name, kept here while it is typed and saved once the typing pauses: each save
/// writes the defaults, and any write to them redraws every open project window
/// (`docs/performance.md`).
private struct TeamNameSection: View {
  let id: UUID
  let saved: String
  @State private var draft: String?
  private var name: String { draft ?? saved }

  var body: some View {
    Section {
      TextField("Name", text: Binding(get: { name }, set: { edit($0) }))
        .onSubmit(TeamStore.shared.saveName)
        // Another team picked, Settings closed or Drakar quit before the pause is over.
        .onDisappear(perform: TeamStore.shared.saveName)
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
        ) { _ in TeamStore.shared.saveName() }
        .task(id: draft) {
          try? await Task.sleep(for: .seconds(1))
          if !Task.isCancelled { TeamStore.shared.saveName() }
        }
        .accessibilityIdentifier("settings.team.name")
    } footer: {
      if !TeamStore.shared.nameAvailable(name, excluding: id) {
        Text("Enter a unique name. This team is still saved as “\(saved)”.")
          .foregroundStyle(.red)
      }
    }
  }

  private func edit(_ name: String) {
    draft = name
    TeamStore.shared.unsavedName = (id, name)
  }
}

/// A role, what it may do to the files, the agent and model that fill it, and the alternates
/// tried in order when that agent has no capacity left.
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

  /// Picking another primary agent drops its model but keeps the alternates.
  private var primary: Binding<TeamWorker> {
    Binding {
      worker
    } set: { picked in
      var next = picked
      next.strategy = worker.strategy
      next.maxWorkers = worker.maxWorkers
      next.mode = worker.mode
      next.fallbacks = worker.fallbacks
      worker = next
    }
  }

  /// A binding that reads nothing once the alternate is gone, so a row removed mid-update
  /// does not index past the end.
  private func fallback(at index: Int) -> Binding<TeamWorker> {
    Binding {
      worker.fallbacks.indices.contains(index)
        ? worker.fallbacks[index] : TeamWorker(agent: worker.agent)
    } set: { value in
      guard worker.fallbacks.indices.contains(index) else { return }
      worker.fallbacks[index] = value
    }
  }

  /// The first agent not already in the chain, so a new alternate is a real alternative.
  private var nextAgent: AgentKind {
    let used = Set([worker.agent] + worker.fallbacks.map(\.agent))
    return AgentKind.allCases.first { !used.contains($0) } ?? worker.agent
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(title)
        Text(access).font(.caption).foregroundStyle(.secondary)
        Spacer()
        Picker(title, selection: $worker.mode) {
          Text(RoleMode.disabled.label).tag(RoleMode.disabled)
          Text(RoleMode.optional.label).tag(RoleMode.optional)
          Text(RoleMode.preferred.label).tag(RoleMode.preferred)
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityIdentifier("settings.team.\(role).mode")
      }
      if worker.mode != .disabled {
        // A grouped form stretches a labelled control to a row of its own, some 430 points that
        // `fixedSize` then holds: two of them pushed the whole form past the window's edges.
        HStack {
          Picker("Strategy", selection: $worker.strategy) {
            Text("Fallback").tag(WorkerStrategy.fallback)
            Text("Parallel").tag(WorkerStrategy.parallel)
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .fixedSize()
          .accessibilityIdentifier("settings.team.\(role).strategy")
          Spacer()
          if worker.strategy == .parallel {
            Text("Max workers: \(worker.maxWorkers)").accessibilityHidden(true)
            Stepper("Max workers: \(worker.maxWorkers)", value: $worker.maxWorkers, in: 1...6)
              .labelsHidden()
              .fixedSize()
              .accessibilityIdentifier("settings.team.\(role).maxWorkers")
          }
        }
        WorkerPickers(worker: primary, identifier: "settings.team.\(role)")
        ForEach(Array(worker.fallbacks.indices), id: \.self) { index in
          HStack(spacing: 6) {
            Text(worker.strategy == .parallel ? "or" : "then")
              .font(.caption)
              .foregroundStyle(.secondary)
              .frame(width: 30, alignment: .trailing)
            WorkerPickers(
              worker: fallback(at: index), identifier: "settings.team.\(role).fallback\(index)")
            fallbackControls(index)
          }
        }
        Button("Add Agent", systemImage: "plus") {
          worker.fallbacks.append(TeamWorker(agent: nextAgent))
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .help("Add an agent and model for this role")
        .accessibilityIdentifier("settings.team.\(role).fallback.add")
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(title))
  }

  private func fallbackControls(_ index: Int) -> some View {
    HStack(spacing: 4) {
      Button("Move Up", systemImage: "chevron.up") {
        worker.fallbacks.swapAt(index, index - 1)
      }
      .disabled(index == 0)
      .help("Try earlier")
      .accessibilityIdentifier("settings.team.\(role).fallback\(index).up")
      Button("Move Down", systemImage: "chevron.down") {
        worker.fallbacks.swapAt(index, index + 1)
      }
      .disabled(index == worker.fallbacks.count - 1)
      .help("Try later")
      .accessibilityIdentifier("settings.team.\(role).fallback\(index).down")
      Button("Remove Agent", systemImage: "minus.circle") {
        worker.fallbacks.remove(at: index)
      }
      .help("Remove Agent")
      .accessibilityIdentifier("settings.team.\(role).fallback\(index).remove")
    }
    .buttonStyle(.borderless)
    .labelStyle(.iconOnly)
  }
}

/// An agent picker and the model picker for that agent's models.
private struct WorkerPickers: View {
  @Binding var worker: TeamWorker
  /// Prefix of the pickers' identifiers.
  let identifier: String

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
      ModelCatalog.shared.models(for: WorkerRow.claudeAccount).map { models in
        // "Default (recommended)" is the first choice already.
        ClaudeChoice.offered(models, keeping: worker.model).filter { $0.value != "default" }
      }
    case .codex: ModelCatalog.shared.codexModels
    case .agy: ModelCatalog.shared.agyModels
    case .grok: ModelCatalog.shared.grokModels
    }
  }

  var body: some View {
    HStack(spacing: 8) {
      Picker("Agent", selection: agent) {
        ForEach(AgentKind.allCases, id: \.self) { agent in
          Text(agent.name).tag(agent)
        }
      }
      .frame(width: 130)
      .accessibilityIdentifier("\(identifier).agent")
      AgentModelPicker(
        title: "Model", defaultLabel: "Default model", selection: $worker.model,
        models: models, identifier: "\(identifier).model"
      )
      .frame(maxWidth: .infinity)
    }.labelsHidden()
  }
}

#Preview {
  TeamsSettingsPane()
}

import DrakarRemote
import SwiftUI

/// A session started from the phone (spec §6.1): a project of this Mac's or the runner's, an
/// agent, a mode, the first prompt. The Mac refuses what its own New Session would.
struct NewSessionView: View {
  /// Called with the new session's id once the Mac has started it.
  let started: (String) -> Void
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @AppStorage("drakar.mobile.lastFolder") private var lastFolder = ""
  @State private var projects: [WireProject] = []
  @State private var runner: WireRunner?
  @State private var loaded = false
  @State private var folder = ""
  /// Nil: what Drakar's Settings pick, and the project's own mode, as the Mac's New Session.
  @State private var agent: WireAgent?
  @State private var mode: WireStart.Mode?
  @State private var teams: [WireTeamChoice] = []
  /// Nil for Solo. The Mac's own pick for a new session until the person makes one.
  @State private var team: String?
  @State private var hasTeams = false
  @State private var cancelled = false
  @State private var prompt = ""

  /// This prompt's own: what another sheet starts, or this one once its prompt was written
  /// again, is another session even in the same words.
  @State private var key = Self.newKey()
  private static func newKey() -> String { "new-session/\(UUID().uuidString)" }

  private var chosen: WireProject? { projects.first { id($0) == folder } }

  var body: some View {
    NavigationStack {
      Form {
        Group {
          if let refusal = model.workRefusal {
            Text(refusal).foregroundStyle(.secondary)
          }
          Section("Project") {
            if !loaded {
              ProgressView()
            } else if projects.isEmpty {
              Text("Open a project in Drakar on your Mac first.").foregroundStyle(.secondary)
            } else {
              Picker("Project", selection: $folder) {
                ForEach(projects, id: \.choiceID) { project in
                  Text(label(project)).tag(id(project))
                }
              }
              .pickerStyle(.navigationLink)
            }
          }
          Section {
            // The runner runs Claude Code only.
            if chosen?.runner == nil {
              Picker("Agent", selection: $agent) {
                Text("Default").tag(WireAgent?.none)
                Text("Claude Code").tag(WireAgent?.some(.claude))
                Text("Codex").tag(WireAgent?.some(.codex))
                Text("Grok").tag(WireAgent?.some(.grok))
                Text("Antigravity").tag(WireAgent?.some(.agy))
              }
            }
            Picker("Mode", selection: $mode) {
              Text("The project's").tag(WireStart.Mode?.none)
              Text("Ask before edits").tag(WireStart.Mode?.some(.ask))
              Text("Plan").tag(WireStart.Mode?.some(.plan))
              Text("Accept edits").tag(WireStart.Mode?.some(.acceptEdits))
              Text("Auto").tag(WireStart.Mode?.some(.auto))
              Text("Bypass permissions").tag(WireStart.Mode?.some(.bypass))
            }
          } header: {
            Text("Agent")
          } footer: {
            if mode?.decidesForThePerson == true {
              Text("In this mode the session does without asking what it would otherwise ask you.")
            }
          }
          // A runner's sessions lead none.
          if !teams.isEmpty, chosen?.runner == nil {
            Section {
              Picker("Team", selection: $team) {
                Text("Solo").tag(String?.none)
                ForEach(teams) { team in Text(team.name).tag(String?.some(team.id)) }
              }
            } footer: {
              if let picked = teams.first(where: { $0.id == team }) {
                Text(
                  "It leads the team and can hand work to its workers: \(picked.roles.map { WireTeamChoice.Role.title($0.name) }.formatted(.list(type: .and)))."
                )
              }
            }
          }
          Section("Prompt") {
            TextField("What should it do?", text: $prompt, axis: .vertical)
              .lineLimit(3...10)
              .onChange(of: prompt) { key = Self.newKey() }
          }
          if let refusal = model.refusals[key] {
            Text(refusal).foregroundStyle(.red)
          }
        }
        .listRowBackground(Color.row)
      }
      .grounded()
      .disabled(model.inFlight.contains(key))
      .navigationTitle("New Session")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            cancelled = true
            dismiss()
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Start") { start() }
            .disabled(
              chosen == nil || model.workRefusal != nil
                || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .task {
        model.clearRefusal(key)
        async let teams = model.teamChoices()
        await load()
        if let teams = await teams {
          self.teams = teams.teams
          // Back from picking a project, this runs again: the person's pick stands.
          if !hasTeams || !teams.teams.contains(where: { $0.id == team }) {
            team = hasTeams ? nil : teams.defaultID
          }
          hasTeams = true
        }
      }
    }
  }

  private func id(_ project: WireProject) -> String { project.choiceID }

  private func label(_ project: WireProject) -> String {
    let name = URL(filePath: project.folder).lastPathComponent
    return project.runner.map { "\(name) · \($0)" } ?? name
  }

  private func load() async {
    let (projects, runner) = await model.projects()
    // This Mac's first, then the runner's; the last used on top.
    self.projects = projects.sorted {
      ($0.runner == nil ? 0 : 1, id($0) == lastFolder ? 0 : 1, $0.folder)
        < ($1.runner == nil ? 0 : 1, id($1) == lastFolder ? 0 : 1, $1.folder)
    }
    self.runner = runner
    if folder.isEmpty {
      folder =
        projects.contains { id($0) == lastFolder } ? lastFolder : self.projects.first.map(id) ?? ""
    }
    loaded = true
  }

  private func start() {
    guard let project = chosen else { return }
    let request = WireStart(
      folder: project.folder, runner: project.runner,
      agent: project.runner == nil ? agent : nil, mode: mode, prompt: prompt,
      teamID: project.runner == nil ? team : nil)
    Task {
      if case .started(let id)? = await model.perform(.start(request), key: key) {
        lastFolder = self.id(project)
        // Cancelled while it started: it runs on the Mac, and the phone stays where it is.
        guard !cancelled else { return }
        dismiss()
        started(id)
      }
    }
  }
}

extension WireProject {
  /// A project's identity in the picker: a runner's folder apart from this Mac's same path.
  var choiceID: String { runner.map { "\($0):\(folder)" } ?? folder }
}

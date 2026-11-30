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
  @State private var agent = WireAgent.claude
  @State private var mode = WireStart.Mode.ask
  @State private var prompt = ""

  private static let key = "new-session"

  private var chosen: WireProject? { projects.first { id($0) == folder } }

  var body: some View {
    NavigationStack {
      Form {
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
              ForEach(projects, id: \.folder) { project in
                Text(label(project)).tag(id(project))
              }
            }
            .pickerStyle(.navigationLink)
          }
        }
        Section {
          Picker("Agent", selection: $agent) {
            Text("Claude Code").tag(WireAgent.claude)
            Text("Codex").tag(WireAgent.codex)
            Text("Grok").tag(WireAgent.grok)
            Text("Antigravity").tag(WireAgent.agy)
          }
          Picker("Mode", selection: $mode) {
            Text("Ask before edits").tag(WireStart.Mode.ask)
            Text("Plan").tag(WireStart.Mode.plan)
            Text("Accept edits").tag(WireStart.Mode.acceptEdits)
            Text("Auto").tag(WireStart.Mode.auto)
            Text("Bypass permissions").tag(WireStart.Mode.bypass)
          }
        } header: {
          Text("Agent")
        } footer: {
          if mode.decidesForThePerson {
            Text("In this mode the session does without asking what it would otherwise ask you.")
          }
        }
        Section("Prompt") {
          TextField("What should it do?", text: $prompt, axis: .vertical)
            .lineLimit(3...10)
        }
        if let refusal = model.refusals[Self.key] {
          Text(refusal).foregroundStyle(.red)
        }
      }
      .disabled(model.inFlight.contains(Self.key))
      .navigationTitle("New Session")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Start") { start() }
            .disabled(
              chosen == nil || model.workRefusal != nil
                || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .task { await load() }
    }
  }

  private func id(_ project: WireProject) -> String {
    project.runner.map { "\($0):\(project.folder)" } ?? project.folder
  }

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
      folder: project.folder, runner: project.runner, agent: agent, mode: mode, prompt: prompt)
    Task {
      if case .started(let id)? = await model.perform(.start(request), key: Self.key) {
        lastFolder = self.id(project)
        dismiss()
        started(id)
      }
    }
  }
}

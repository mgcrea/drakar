import AppKit
import DrakarKit
import SwiftUI

/// The inspector's tabs: the selected session, and the skills and the connectors (MCP
/// servers) the project's agent would load. Raw values are kept per window: an old one
/// ("capabilities", "permissions") reads as nothing, and the window opens on Session.
enum InspectorTab: String {
  case session, skills, connectors
}

/// The window's right-hand column, in three tabs: the selected session's context and
/// details, the project's skills, and its connectors. The tabs sit in the toolbar over the
/// column, so they never scroll with it. The tab is kept per window; one opened while its
/// lists changed shows them, since that is what the toolbar's dot pointed at. The session's
/// permission rules are a sheet, Session › Permission Rules….
struct InspectorView: View {
  let project: Project
  /// SwiftUI keeps a hidden inspector's toolbar items, so the tabs leave with the column here.
  let isShown: Bool
  @SceneStorage("drakar.inspectorTab") private var tab = InspectorTab.session
  /// A tab asked for while the column was hidden, which its showing keeps.
  @State private var keepsRequestedTab = false

  var body: some View {
    // Out of the window while it is a hidden tab; the toolbar below stays with the window.
    RestingPane {
      switch tab {
      case .session: SessionInspector(project: project)
      case .skills, .connectors:
        if project.runner != nil {
          // No probe of this Mac's lists a runner's folder, nor a Refresh one (spec §4).
          ContentUnavailableView(
            "Not Listed on a Runner", systemImage: tab == .skills ? "sparkles" : "server.rack",
            description: Text(Capabilities.notListedOnRunner))
        } else if tab == .skills {
          SkillsPane(project: project)
        } else {
          ServersPane(project: project, isShown: isShown)
        }
      }
    }
    // Under the toolbar, as the sidebar's is: short of it, its first heading was drawn faded.
    .ignoresSafeArea()
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .toolbar {
      // Declared inside the inspector, so it lands over the inspector's column.
      if isShown {
        ToolbarItem { InspectorTabPicker(tab: $tab) }
      }
    }
    // SwiftUI keeps a hidden inspector's views, so each showing picks the tab, not only the
    // first: Skills for new skills, else Connectors for servers that went wrong.
    .onChange(of: isShown, initial: true) { was, now in
      if now {
        if keepsRequestedTab { keepsRequestedTab = false } else { showMarkedTab() }
        return
      }
      // Hidden on the tab that shows some marks: those were seen. The other tab's were not,
      // and the toolbar's dot shows them now.
      guard was else { return }
      switch tab {
      case .skills: project.clearSkillMarks()
      case .connectors: project.clearServerMarks()
      case .session: break
      }
    }
    // A tab asked for wins over the marks' own.
    .onChange(of: project.inspectorRequest, initial: true) { _, request in
      guard let request else { return }
      tab = request
      if !isShown { keepsRequestedTab = true }
      project.inspectorRequest = nil
    }
  }

  private func showMarkedTab() {
    let marks = project.capabilityMarks
    if !marks.skills.isEmpty {
      tab = .skills
    } else if !marks.servers.isEmpty {
      tab = .connectors
    }
  }
}

/// The inspector's tabs, over its column in the toolbar; greyed out on Home.
struct InspectorTabPicker: View {
  @Binding var tab: InspectorTab

  var body: some View {
    Picker("Inspector", selection: $tab) {
      Text("Session").tag(InspectorTab.session)
      Text("Skills").tag(InspectorTab.skills)
      Text("Connectors").tag(InspectorTab.connectors)
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .accessibilityIdentifier("inspector.tabs")
  }
}

/// A tab's row over its list: the filter field, then the count and the buttons.
private struct ListHeader<Trailing: View>: View {
  @Binding var filter: String
  let prompt: String
  let identifier: String
  @ViewBuilder let trailing: Trailing

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        TextField("Filter", text: $filter, prompt: Text(prompt))
          .textFieldStyle(.roundedBorder)
          .accessibilityIdentifier(identifier)
        trailing
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      Divider()
    }
  }
}

/// What the project's `claude` would load as skills; Codex's, Antigravity's or Grok's
/// while one of their sessions is shown.
private struct SkillsPane: View {
  let project: Project
  @State private var filter = ""
  /// The last skill a click ran, so a double-click runs it once.
  @State private var lastRun: SkillClick?

  private var capabilities: Capabilities { project.capabilities }
  /// Codex's list while a Codex session is shown; nil otherwise.
  private var codex: CodexSkills? {
    project.skillsAgent == .codex ? project.codexSkills(for: project.selected?.session) : nil
  }
  /// Antigravity's or Grok's list while one of those sessions is shown; nil otherwise.
  private var agy: AgySkills? {
    let agent = project.skillsAgent
    guard agent == .agy || agent == .grok else { return nil }
    return project.agySkills(for: project.selected?.session, agent: agent)
  }

  var body: some View {
    let codex = codex
    let agy = agy
    let all: [SkillEntry]? =
      if let codex {
        codex.skills
      } else if let agy {
        agy.skills
      } else {
        capabilities.lists.skills
      }
    let reading =
      if let codex {
        PaneReading(
          isLoading: codex.isLoading, problem: codex.problem, agent: .codex,
          refresh: { codex.refresh(force: true) })
      } else if let agy {
        PaneReading(
          isLoading: agy.isLoading, problem: agy.problem, agent: agy.agent,
          refresh: { agy.refresh() })
      } else {
        PaneReading(
          isLoading: capabilities.isLoading, problem: capabilities.skillsProblem,
          diagnostics: capabilities.diagnostics, agent: .claude,
          refresh: { capabilities.refresh() })
      }
    // Only Claude Code's list marks new skills.
    let marks = codex == nil && agy == nil ? project.capabilityMarks.skills : []
    let shown = (all ?? []).filter { $0.matches(filter) }
    VStack(spacing: 0) {
      ListHeader(
        filter: $filter, prompt: String(localized: "Filter skills"),
        identifier: "inspector.skills.filter"
      ) {
        if let all { CountLabel(count: all.count) }
        ManageSkillsButton(folder: project.folder)
        RefreshButton(
          reading: reading, problem: all == nil ? nil : reading.problem,
          identifier: "inspector.skills.refresh")
      }
      Group {
        if all == nil {
          PaneStatus(reading: reading)
        } else {
          List {
            ForEach(shown) { skill in
              SkillRow(skill: skill, isMarked: marks.contains(skill.name), refused: refusedHelp)
                .pressableRow { clicked(skill) }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { clicked(skill) }
                .accessibilityIdentifier("inspector.skill.\(skill.name)")
                .contextMenu { menu(for: skill) }
            }
          }
          .listStyle(.sidebar)
          .overlay {
            if shown.isEmpty {
              Text(filter.isEmpty ? "No skills" : "No match")
                .foregroundStyle(.secondary)
            }
          }
          .accessibilityIdentifier("inspector.skills")
        }
      }
    }
    // Claude Code's lists are read with the window; Codex's and Antigravity's once shown.
    .task(id: codex.map(ObjectIdentifier.init)) { codex?.loadIfNeeded() }
    .task(id: agy.map(ObjectIdentifier.init)) { agy?.loadIfNeeded() }
  }

  /// What a skill's row says while the licence gate refuses work, which a click on it would
  /// otherwise do nothing about; nil otherwise.
  private var refusedHelp: String? {
    project.canRun(in: .newSession)
      ? nil : String(localized: "Running a skill needs a licence or a trial (Settings › Licence)")
  }

  /// A click runs the skill in a new session, but not again as the second click of a
  /// double-click: that would make two sessions and send it in both. Nothing while the
  /// licence gate refuses work.
  private func clicked(_ skill: SkillEntry) {
    guard project.canRun(in: .newSession) else { return }
    let click = SkillClick(name: skill.name, time: ProcessInfo.processInfo.systemUptime)
    guard click.runs(after: lastRun, within: NSEvent.doubleClickInterval) else { return }
    lastRun = click
    project.run(skill, in: .newSession)
  }

  @ViewBuilder private func menu(for skill: SkillEntry) -> some View {
    Button("Run in Current Session") { project.run(skill, in: .current) }
      .disabled(!project.canRun(in: .current))
    Button("Run in New Session") { project.run(skill, in: .newSession) }
      .disabled(!project.canRun(in: .newSession))
    Button("Run in Each Subfolder…") { project.fanOutRequest = FanOutRequest(skill: skill) }
    Divider()
    Button("Copy Name") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(skill.name, forType: .string)
    }
  }
}

/// Opens the Skills window on this window's project.
private struct ManageSkillsButton: View {
  let folder: URL
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    Button("Manage…", systemImage: "slider.horizontal.3") {
      SkillsManager.shared.show(project: folder) { openWindow(id: $0) }
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
    .foregroundStyle(.secondary)
    .help(String(localized: "Manage Skills…"))
    .accessibilityIdentifier("inspector.skills.manage")
  }
}

/// A click on a skill row, by the skill's name and the system uptime it came at.
struct SkillClick: Equatable {
  let name: String
  let time: TimeInterval

  /// Whether this click runs its skill after `last`, the click that last did: not the same
  /// skill again within `interval` (the double-click interval). Another skill always runs.
  func runs(after last: SkillClick?, within interval: TimeInterval) -> Bool {
    guard let last, last.name == name else { return true }
    return time - last.time >= interval
  }
}

/// A skill: its name, the namespace quieter, and one line of what it does.
private struct SkillRow: View {
  let skill: SkillEntry
  let isMarked: Bool
  /// Why a click runs nothing now, said in place of the description's tooltip.
  var refused: String? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 4) {
        Text(
          "\(Text(skill.namespace.map { "\($0):" } ?? "").foregroundStyle(.secondary))\(skill.shortName)"
        )
        .lineLimit(1)
        if isMarked { NewDot() }
      }
      if !skill.displayDescription.isEmpty {
        Text(skill.displayDescription)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    // The whole row takes the click, as a session row does, not only its text.
    .frame(maxWidth: .infinity, alignment: .leading)
    .modifier(Tooltip(text: refused ?? help))
    .accessibilityElement(children: .combine)
  }

  /// The description, then the name with what it takes; nil when there is neither.
  private var help: String? {
    let parts = [
      skill.description,
      skill.takesArguments ? "/\(skill.name) \(skill.argumentHint)" : "",
    ].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
  }
}

/// `.help` only when there is something to say: an empty one still attaches a tooltip.
struct Tooltip: ViewModifier {
  let text: String?

  func body(content: Content) -> some View {
    if let text { content.help(text) } else { content }
  }
}

/// The connectors (MCP servers): the selected session's while its process answers for them,
/// else what a new session would connect.
private struct ServersPane: View {
  let project: Project
  /// Whether the inspector's column is on screen: hidden, the process is asked nothing.
  let isShown: Bool
  @State private var filter = ""
  @State private var isReloading = false

  private var capabilities: Capabilities { project.capabilities }
  /// The selected session's servers while its process answers for them, else nil: a server
  /// that failed as it started stays failed there, whatever the probe lists now.
  private var live: SessionServers? {
    guard let session = project.selected?.session, session.hasLiveRules else { return nil }
    return session.servers
  }

  var body: some View {
    let live = live
    let liveList = live?.list
    let all = liveList ?? capabilities.lists.mcpServers
    let reading = PaneReading(
      isLoading: capabilities.isLoading, problem: capabilities.serversProblem,
      diagnostics: capabilities.diagnostics, agent: .claude,
      refresh: {
        capabilities.refresh()
        if let live { Task { await live.read() } }
      })
    let shown = (all ?? []).filter { $0.matches(filter) }
    VStack(spacing: 0) {
      ListHeader(
        filter: $filter, prompt: String(localized: "Filter connectors"),
        identifier: "inspector.servers.filter"
      ) {
        if let all { CountLabel(count: all.count) }
        if liveList != nil || isReloading, let session = project.selected?.session {
          ReloadConnectorsButton(session: session, isReloading: $isReloading) {
            capabilities.refresh()
          }
        }
        RefreshButton(
          reading: reading, problem: all == nil ? nil : reading.problem,
          identifier: "inspector.servers.refresh")
      }
      Group {
        if all == nil {
          PaneStatus(reading: reading)
        } else {
          Text(
            liveList != nil
              ? "This session's connectors" : "What a new session would connect"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 10)
          .padding(.top, 4)
          .accessibilityIdentifier("inspector.servers.source")
          List {
            ForEach(shown) { server in
              ServerRow(
                server: server, isMarked: project.capabilityMarks.servers.contains(server.name),
                reconnect: reconnect(server, live: liveList == nil ? nil : live)
              ) { project.unmarkServer(server.name) }
              .accessibilityIdentifier("inspector.server.\(server.name)")
            }
          }
          .listStyle(.sidebar)
          .overlay {
            if shown.isEmpty {
              Text(filter.isEmpty ? "No connectors" : "No match")
                .foregroundStyle(.secondary)
                .modifier(
                  Tooltip(
                    text: filter.isEmpty
                      ? String(localized: "Connectors are the MCP servers the agent connects to.")
                      : nil))
            }
          }
          .accessibilityIdentifier("inspector.servers")
        }
      }
    }
    // Read when the session or its process changes, and after each turn, which may have
    // lost a server; never while the column is hidden.
    .task(
      id: LiveRead(
        session: live.map(ObjectIdentifier.init), isRunning: isRunning, isShown: isShown)
    ) {
      guard let live, isShown else { return }
      await live.read()
    }
  }

  private var isRunning: Bool { project.selected?.session.status.isRunning ?? false }

  /// A running process's server connects again in it; on the probe's list, which no process
  /// holds, the button asks again what a new session would connect.
  private func reconnect(_ server: MCPServerEntry, live: SessionServers?) -> ServerReconnect {
    if let live {
      return ServerReconnect(
        title: String(localized: "Reconnect"),
        help: String(localized: "Reconnect \(server.name) in this session"),
        isRunning: live.reconnecting.contains(server.name),
        failure: live.failures[server.name],
        start: { Task { await live.reconnect(server.name) } })
    }
    return ServerReconnect(
      title: String(localized: "Check Again"),
      help: String(localized: "Check \(server.name) again, as a new session would connect it"),
      // The header's spinner shows the probe, which asks for every server at once.
      isRunning: false, failure: nil,
      start: { capabilities.refresh() })
  }
}

/// Ends the selected session's process and resumes it in a new one, which reads the MCP
/// config again: a server added since the process started is only connected so. Refresh
/// and Reconnect ask the running process, which knows only the servers it started with.
private struct ReloadConnectorsButton: View {
  let session: AgentSession
  @Binding var isReloading: Bool
  /// What a new session would connect changed too: the probe reads it again.
  let reloaded: () -> Void

  var body: some View {
    if isReloading {
      ProgressView().controlSize(.small)
    } else {
      let refusal = session.reloadConnectorsRefusal
      Button("Reload Connectors", systemImage: "arrow.triangle.2.circlepath") {
        isReloading = true
        Task {
          await session.reloadConnectors()
          isReloading = false
          reloaded()
        }
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .foregroundStyle(.secondary)
      .disabled(refusal != nil)
      .help(
        refusal
          ?? String(
            localized:
              "Resume this session in a new process, which connects servers added since it started"
          )
      )
      .accessibilityIdentifier("inspector.servers.reload")
    }
  }
}

/// What reading the selected session's servers again hangs on.
private struct LiveRead: Equatable {
  var session: ObjectIdentifier?
  var isRunning: Bool
  var isShown: Bool
}

/// Reconnect on a row of a running process's list: whether one is under way, and why the
/// last one failed.
private struct ServerReconnect {
  /// "Reconnect" on a running process's list, "Check Again" on the probe's.
  var title: String
  var help: String
  var isRunning: Bool
  var failure: String?
  var start: () -> Void
}

/// A server: its status, its name, where it is configured and what it offers, or why it
/// failed. Its tools fold out. The row's button, shown while it is failed or under the
/// pointer, and its menu connect it again: in the running process, or as a new session
/// would.
private struct ServerRow: View {
  let server: MCPServerEntry
  let isMarked: Bool
  /// Reconnect on a running process's list, Check Again on the probe's.
  let reconnect: ServerReconnect
  let opened: () -> Void
  @State private var isExpanded = false
  @State private var isHovered = false

  var body: some View {
    content
      .contextMenu {
        Button(reconnect.title, action: reconnect.start).disabled(reconnect.isRunning)
      }
  }

  @ViewBuilder private var content: some View {
    if server.tools.isEmpty {
      row
    } else {
      DisclosureGroup(isExpanded: $isExpanded) {
        ForEach(server.tools, id: \.name) { tool in
          HStack(spacing: 4) {
            Text(tool.name).font(.caption.monospaced()).lineLimit(1)
            Spacer(minLength: 4)
            if tool.isDestructive {
              Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .help("Destructive")
            } else if tool.isReadOnly {
              Image(systemName: "eye")
                .foregroundStyle(.secondary)
                .help("Read-only")
            }
          }
        }
      } label: {
        row
      }
      .onChange(of: isExpanded) { _, expanded in if expanded { opened() } }
    }
  }

  /// The label, then Reconnect while the server is failed or the pointer is over the row, or
  /// its spinner while one runs.
  private var row: some View {
    HStack(spacing: 4) {
      label
      Spacer(minLength: 0)
      if reconnect.isRunning {
        ProgressView().controlSize(.mini)
          .help(String(localized: "Connecting…"))
      } else if server.status == .failed || isHovered {
        Button(reconnect.title, systemImage: "arrow.clockwise", action: reconnect.start)
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .foregroundStyle(.secondary)
          .help(reconnect.help)
          .accessibilityIdentifier("inspector.server.\(server.name).reconnect")
      }
    }
    // The whole row's width, so the pointer anywhere on it shows the button.
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
  }

  private var label: some View {
    HStack(alignment: .firstTextBaseline, spacing: 7) {
      Circle()
        .fill(tint)
        .frame(width: 7, height: 7)
        .help(server.status.label)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 4) {
          Text(
            "\(Text(server.namespace.map { "\($0):" } ?? "").foregroundStyle(.secondary))\(server.shortName)"
          )
          .lineLimit(1)
          if isMarked { NewDot() }
        }
        Text(detail)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .help(failure ?? server.status.label)
    .accessibilityElement(children: .combine)
    .accessibilityValue(server.status.label)
  }

  private var tint: Color { server.status.tint }

  /// Why it failed: the last reconnect's error while it is still failed, else the list's.
  private var failure: String? {
    guard server.status == .failed else { return server.error }
    return reconnect.failure ?? server.error
  }

  /// "User · 11 tools", "Plugin · Needs authentication", or the failure.
  private var detail: String {
    if server.status == .failed, let failure { return failure }
    var parts = [MCPSourceLabel.text(server.source)].compactMap { $0 }
    if server.status == .connected {
      parts.append(
        server.tools.count == 1
          ? String(localized: "1 tool") : String(localized: "\(server.tools.count) tools"))
    } else {
      parts.append(server.status.label)
    }
    return parts.joined(separator: " · ")
  }
}

private struct CountLabel: View {
  let count: Int

  var body: some View {
    Text(count, format: .number)
      .font(.caption.monospacedDigit())
      .foregroundStyle(.secondary)
  }
}

/// The blue dot of an unread session row, on a row that is new or went wrong.
private struct NewDot: View {
  var body: some View {
    Circle().fill(.blue).frame(width: 5, height: 5).accessibilityLabel("New")
  }
}

/// How a pane's list is being read, from Claude Code's probe or Codex's `skills/list`.
private struct PaneReading {
  var isLoading: Bool
  /// Why the last reading has no list.
  var problem: String?
  var diagnostics = ""
  /// Who is asked.
  var agent: AgentKind
  /// Reads the list again; Retry and the refresh button.
  var refresh: () -> Void
}

/// Reads the lists again; a spinner while a probe runs, a warning while the lists shown are
/// older than a reload that failed.
private struct RefreshButton: View {
  let reading: PaneReading
  let problem: String?
  let identifier: String

  var body: some View {
    if reading.isLoading {
      ProgressView().controlSize(.small)
    } else {
      Button(
        "Refresh", systemImage: problem == nil ? "arrow.clockwise" : "exclamationmark.triangle"
      ) { reading.refresh() }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .foregroundStyle(problem == nil ? Color.secondary : Color.orange)
      .help(problem ?? String(localized: "Read the lists again"))
      .accessibilityIdentifier(identifier)
    }
  }
}

/// A pane with no list yet: asking, or why it could not, with Retry.
private struct PaneStatus: View {
  let reading: PaneReading

  var body: some View {
    VStack(spacing: 8) {
      if let problem = reading.problem, !reading.isLoading {
        Label(problem, systemImage: "exclamationmark.triangle.fill")
          .foregroundStyle(.orange)
          .font(.callout)
        if !reading.diagnostics.isEmpty {
          DisclosureGroup("Details") {
            Text(reading.diagnostics.suffix(600))
              .font(.caption.monospaced())
              .foregroundStyle(.secondary)
              .textSelection(.enabled)
          }
        }
        Button("Retry") { reading.refresh() }
      } else {
        ProgressView().controlSize(.small)
        Text("Asking \(reading.agent.name)…").font(.caption).foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(12)
  }
}

/// Shows or hides the inspector. While it is hidden and its lists changed, a dot says so
/// and the tooltip says what. It also follows the window's account, the one view always on
/// screen in a project window that sees it change.
struct InspectorToggle: View {
  /// Nil on Home, whose inspector has nothing to mark.
  let project: Project?
  @Binding var isShown: Bool
  /// Read only to notice a pick or the Settings default changing; the shell's account is
  /// watched too, which is `~/.claude` until the login shell has been read at launch.
  @Preference(PreferenceKey.accountForFolder) private var picks = ""
  @Preference(PreferenceKey.newSessionAccount) private var settingsAccount = ""

  var body: some View {
    let marks = project?.capabilityMarks ?? CapabilityMarks()
    let showsDot = !isShown && !marks.isEmpty
    Toggle(isOn: $isShown) {
      Label("Inspector", systemImage: "sidebar.right")
    }
    .toggleStyle(.button)
    .overlay(alignment: .topTrailing) {
      if showsDot {
        Circle().fill(.blue).frame(width: 6, height: 6).offset(x: 2, y: -1)
          .accessibilityHidden(true)
      }
    }
    .help(help(marks, showsDot: showsDot))
    .accessibilityValue(
      showsDot ? summary(marks) : ""
    )
    .accessibilityIdentifier("window.inspector")
    // The project too: the toggle stays while the window goes from Home to one.
    .onChange(
      of: [
        picks, settingsAccount, AccountStore.shared.shellAccount.key,
        project.map { "\(ObjectIdentifier($0))" } ?? "",
      ],
      initial: true
    ) {
      project?.accountMayHaveChanged()
    }
  }

  private func summary(_ marks: CapabilityMarks) -> String {
    marks.summary(servers: project?.capabilities.lists.mcpServers ?? [])
  }

  private func help(_ marks: CapabilityMarks, showsDot: Bool) -> String {
    let action =
      isShown
      ? String(localized: "Hide the inspector (⌥⌘0)")
      : String(localized: "Show the session's context, skills and connectors (⌥⌘0)")
    guard showsDot else { return action }
    return summary(marks) + "\n" + action
  }
}

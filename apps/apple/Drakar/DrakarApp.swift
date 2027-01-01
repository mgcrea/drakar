import AppKit
import DrakarKit
import RenderKitScroll
import SupportKit
import SupportKitDriving
import SupportKitTestHost
import SupportKitUI
import SwiftUI
import UserNotifications

/// The app, started by `DrakarMain` when the binary is not a relay.
struct DrakarApp: App {
  @NSApplicationDelegateAdaptor private var delegate: AppDelegate
  // Settings › MCP Server, watched here so the server follows them with no window open.
  @Preference(MCPSettingsKey.enabled) private var isEnabled = false
  @Preference(MCPSettingsKey.allowsWrites) private var allowsWrites = false
  @Preference(MCPSettingsKey.port) private var port = MCPServerController.defaultPort

  /// A driven copy (`docs/driving.md`) reopens none of the windows the person's saved: the
  /// two share the bundle id. Before AppKit restores anything; nothing on any other launch.
  init() {
    // Read once, by the first canvas.
    ScrollBenchmark.prefix = "DRAKAR_"
    DrivenLaunch.prepare()
    LaunchRestoration.shared.watch()
  }

  private var mcpConfiguration: MCPServerController.Configuration {
    .init(isEnabled: isEnabled, allowsWrites: allowsWrites, port: port)
  }

  var body: some Scene {
    // One window per project, keyed by its route: a window opened without one shows the
    // session picker, and SwiftUI reopens each project's window at the next launch.
    WindowGroup(for: WindowRoute.self) { $route in
      ContentView(route: $route)
        .themed()
        .modifier(ScreenshotStaging())
    }
    // A test host opens no window at launch (SupportKitTestHost): it would sit over the work
    // of whoever is at the Mac for the whole run.
    .defaultLaunchBehavior(TestHost.launchBehavior)
    .commands {
      SupportCommands(app: Support.app, preferIssueTracker: Support.preferIssueTracker)
      CommandGroup(after: .help) { CheckForUpdatesCommand() }
      CommandGroup(replacing: .newItem) { NewWindowCommand() }
      CommandMenu("Session") { SessionCommands() }
      // Replacing the save group takes File > Close with it, so both closes come back here.
      CommandGroup(replacing: .saveItem) {
        CloseCommands()
        SaveCommand()
      }
      CommandGroup(after: .textEditing) { MentionCommands() }
      // Replaced so that ⌘B, VS Code's key, sits beside the Mac's ⌃⌘S.
      CommandGroup(replacing: .sidebar) { SidebarCommands() }
      CommandGroup(after: .sidebar) {
        InspectorCommand()
        TerminalCommand()
        EditorSideCommand()
        MarkdownSourceCommand()
        TimelineCommand()
      }
      // ⌘P, as in VS Code and Zed: Drakar prints nothing.
      CommandGroup(replacing: .printItem) { QuickOpenCommand() }
      CommandGroup(before: .windowList) {
        ProjectWindowCommands()
        SkillsCommand()
      }
    }
    // The MCP server follows Settings from the app itself, not from a window: it serves with
    // every window closed. `initial` runs it once at launch; `sync` refuses under a test host.
    .onChange(of: mcpConfiguration, initial: true) { _, configuration in
      MCPServerController.shared.sync(configuration)
    }

    // A real Settings scene: Drakar is a windowed app with a Dock icon and menus, unlike
    // the fleet's three other Developer ID apps, which are LSUIElement agents and have to
    // open their settings through HostedWindow instead.
    Settings {
      SettingsView()
        .themed()
    }

    // The Skills window: one for the app, opened from the toolbar, Window › Skills or the
    // inspector's Manage…, on the project of the window it came from. Its own menu item is
    // replaced by `SkillsCommand`, which knows that project; it is not reopened at launch.
    Window("Skills", id: SkillsManager.windowID) {
      SkillsWindow(manager: .shared)
        .themed()
    }
    .defaultSize(width: 1040, height: 640)
    .restorationBehavior(.disabled)
    .defaultLaunchBehavior(TestHost.launchBehavior)
    .commandsRemoved()
  }
}

/// File > New Project Tab (⌥⌘T) and New Window (⇧⌘N) open home. Reopen Closed Tab (⇧⌘T,
/// VS Code's and the browsers' key) brings back the session tab closed last in this window.
/// Open Folder… (⌘O) opens a folder as a project in a new tab, putting it on home's list; New Session on Runner…
/// starts one in a folder of the runner set up; Close Project (⇧⌘H) goes back to home in
/// this window.
private struct NewWindowCommand: View {
  @Environment(\.openWindow) private var openWindow
  @FocusedValue(\.closeProject) private var closeProject
  @FocusedValue(\.project) private var project
  /// The runner Settings › Runner keeps, read here only so the menu follows it.
  @Preference(RunnerSettings.key) private var runner: Data?

  var body: some View {
    // The menu is built at launch, before any window: the scene's action is handed over
    // here, so a window can be opened for an agent or a phone with none open yet.
    let _ = WindowTabs.adoptAtLaunch(openWindow)
    Button("New Project Tab") {
      WindowTabs.openWindow = WindowTabs.openWindow ?? openWindow
      WindowTabs.open(.picker(), as: .tab)
    }
    .keyboardShortcut("t", modifiers: [.command, .option])
    Button("New Window") { openWindow(value: WindowRoute.picker()) }
      .keyboardShortcut("n", modifiers: [.command, .shift])
    Button("Reopen Closed Tab") { project?.reopenClosedTab() }
      .keyboardShortcut("t", modifiers: [.command, .shift])
      .disabled(project?.closedTabs.isEmpty != false)
    Divider()
    Button("Open Folder…") { openFolder() }
      .keyboardShortcut("o")
    Button("New Session on Runner…") {
      WindowTabs.openWindow = WindowTabs.openWindow ?? openWindow
      NewRunnerSession.ask()
    }
    .disabled(runner == nil)
    Button("Close Project") { closeProject?() }
      .keyboardShortcut("h", modifiers: [.command, .shift])
      .disabled(closeProject == nil)
  }

  private func openFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.prompt = String(localized: "Open")
    guard panel.runModal() == .OK, let folder = panel.url else { return }
    ProjectList.shared.track(folder)
    WindowTabs.openWindow = WindowTabs.openWindow ?? openWindow
    WindowTabs.open(.project(folder), as: NSApp.keyWindow != nil ? .tab : .held)
  }
}

/// View › Hide Sidebar (⌘B, as in VS Code, and ⌃⌘S, the Mac's key), then a pane's own keys:
/// ⇧⌘E for Files and ⌃⇧G for Changes, VS Code's Explorer and Source Control keys, and under
/// Sidebar Panes ⌥⌘1 to ⌥⌘5 for each pane from the top, as Xcode's ⌘1 picks a navigator
/// (⌘1 is a tab here). A menu item has one shortcut, so a second key is a second item.
private struct SidebarCommands: View {
  @FocusedBinding(\.sidebarShown) private var sidebarShown

  var body: some View {
    let title = sidebarShown == false ? "Show Sidebar" : "Hide Sidebar"
    Button(title) { toggleSidebar() }
      .keyboardShortcut("b")
      .disabled(sidebarShown == nil)
    Button(title) { toggleSidebar() }
      .keyboardShortcut("s", modifiers: [.command, .control])
      .disabled(sidebarShown == nil)
    Divider()
    SidebarPaneCommand(
      name: "Changes", pane: \.changesCollapsed, key: "g", modifiers: [.control, .shift])
    SidebarPaneCommand(
      name: "Files", pane: \.filesCollapsed, key: "e", modifiers: [.command, .shift])
    Menu("Sidebar Panes") {
      SidebarPaneCommand(name: "Sessions", pane: \.sessionsCollapsed, key: "1")
      SidebarPaneCommand(name: "Branches", pane: \.branchesCollapsed, key: "2")
      SidebarPaneCommand(name: "Changes", pane: \.changesCollapsed, key: "3")
      SidebarPaneCommand(name: "History", pane: \.historyCollapsed, key: "4")
      SidebarPaneCommand(name: "Files", pane: \.filesCollapsed, key: "5")
    }
  }

  private func toggleSidebar() {
    withAnimation(.snappy(duration: 0.2)) { sidebarShown?.toggle() }
  }
}

/// Folds one of the focused window's sidebar panes away, or brings it back. Brought back into
/// a hidden sidebar, it shows the sidebar too: the key would otherwise seem to do nothing.
private struct SidebarPaneCommand: View {
  let name: String
  let key: KeyEquivalent
  let modifiers: EventModifiers
  @FocusedBinding private var collapsed: Bool?
  @FocusedBinding(\.sidebarShown) private var sidebarShown

  init(
    name: String, pane: KeyPath<FocusedValues, Binding<Bool>?>, key: KeyEquivalent,
    modifiers: EventModifiers = [.command, .option]
  ) {
    self.name = name
    self.key = key
    self.modifiers = modifiers
    _collapsed = FocusedBinding(pane)
  }

  var body: some View {
    // Folded, or in a hidden sidebar, the pane is out of sight: the item shows it.
    let hidden = collapsed == true || sidebarShown == false
    Button(hidden ? "Show \(name)" : "Hide \(name)") {
      withAnimation(.snappy(duration: 0.2)) {
        if hidden {
          collapsed = false
          sidebarShown = true
        } else {
          collapsed = true
        }
      }
    }
    .keyboardShortcut(key, modifiers: modifiers)
    .disabled(collapsed == nil)
  }
}

/// View › Move Editor to the Left (⌥⌘E): the editor's side of the session, in every window,
/// as Settings › Appearance › Files open sets it.
private struct EditorSideCommand: View {
  @Preference(PreferenceKey.editorLeads) private var editorLeads =
    false

  var body: some View {
    Button(editorLeads ? "Move Editor to the Right" : "Move Editor to the Left") {
      editorLeads.toggle()
    }
    .keyboardShortcut("e", modifiers: [.command, .option])
  }
}

/// View › Show Markdown Source (⇧⌘V, VS Code's preview key): the active Markdown file between
/// its rendering and its text, or an HTML file between its page and its text.
private struct MarkdownSourceCommand: View {
  @FocusedValue(\.workspace) private var workspace

  var body: some View {
    let document = workspace?.active
    Button(title(document)) {
      workspace?.toggleSource()
    }
    .keyboardShortcut("v", modifiers: [.command, .shift])
    .disabled(document == nil || document?.preview == PreviewKind.none || document?.conflict != nil)
  }

  private func title(_ document: EditorDocument?) -> LocalizedStringKey {
    switch (document?.isHTML == true, document?.showsPreview == true) {
    case (true, true): "Show HTML Source"
    case (true, false): "Show HTML Preview"
    case (false, true): "Show Markdown Source"
    case (false, false): "Show Rendered Markdown"
    }
  }
}

/// View › Show Timeline: the rail beside every transcript, as Settings › Appearance sets it.
private struct TimelineCommand: View {
  @Preference(PreferenceKey.showsTimeline) private var showsTimeline =
    true

  var body: some View {
    Button(showsTimeline ? "Hide Timeline" : "Show Timeline") { showsTimeline.toggle() }
  }
}

/// View › Show Inspector (⌥⌘0, the inspector key of Xcode and Finder, and ⌥⌘B, VS Code's
/// secondary side bar key): the focused window's skills and MCP servers.
private struct InspectorCommand: View {
  @FocusedBinding(\.inspectorShown) private var inspectorShown

  var body: some View {
    let title = inspectorShown == true ? "Hide Inspector" : "Show Inspector"
    Button(title) { inspectorShown?.toggle() }
      .keyboardShortcut("0", modifiers: [.command, .option])
      .disabled(inspectorShown == nil)
    Button(title) { inspectorShown?.toggle() }
      .keyboardShortcut("b", modifiers: [.command, .option])
      .disabled(inspectorShown == nil)
  }
}

private struct TerminalCommand: View {
  @FocusedBinding(\.terminalShown) private var terminalShown

  var body: some View {
    Button(terminalShown == true ? "Hide Terminal" : "Show Terminal") {
      terminalShown?.toggle()
    }
    .keyboardShortcut("`", modifiers: .control)
    .disabled(terminalShown == nil)
  }
}

/// The Session menu: what acts on the focused project's sessions.
private struct SessionCommands: View {
  @FocusedValue(\.project) private var project
  @Preference(PreferenceKey.defaultAgent) private
    var defaultAgentRaw = AgentKind.claude.rawValue
  private var defaultAgent: AgentKind { AgentKind(rawValue: defaultAgentRaw) ?? .claude }
  private var otherAgent: AgentKind { defaultAgent.other }
  private var extraAgents: [AgentKind] {
    AgentKind.allCases.filter { $0 != defaultAgent && $0 != otherAgent }
  }

  var body: some View {
    Button("New Session") { project?.newSession() }
      .keyboardShortcut("t")
      .disabled(project == nil)
    Button("New \(otherAgent.name) Session") {
      project?.newSession(agent: otherAgent)
    }
    .keyboardShortcut("n", modifiers: [.command, .control])
    // A runner's sessions are Claude Code's alone.
    .disabled(project == nil || project?.runner != nil)
    ForEach(extraAgents, id: \.self) { agent in
      Button("New \(agent.name) Session") {
        project?.newSession(agent: agent)
      }
      .disabled(project == nil || project?.runner != nil)
    }
    ForkSessionCommand(project: project)
    OpenPlanCommand(project: project)
    SelectedSessionCommands(project: project)
    TabCommands(project: project)
    // From anywhere in the window, the composer included, which keeps the arrow keys.
    Button("Previous Session") { project?.step(-1, wrapping: true) }
      .keyboardShortcut(.upArrow, modifiers: [.command, .option])
      .disabled(project == nil)
    Button("Next Session") { project?.step(1, wrapping: true) }
      .keyboardShortcut(.downArrow, modifiers: [.command, .option])
      .disabled(project == nil)
    Button("Previous Prompt") { project?.selected?.find.stepPrompt(forward: false) }
      .keyboardShortcut(.upArrow, modifiers: [.command, .option, .shift])
      .disabled(project?.selected == nil)
    Button("Next Prompt") { project?.selected?.find.stepPrompt(forward: true) }
      .keyboardShortcut(.downArrow, modifiers: [.command, .option, .shift])
      .disabled(project?.selected == nil)
    NextNeedingYouCommand(project: project)
    VoiceMenuCommand(project: project)
    // A reply to the shown session goes on to the next one wanting the person, or stays.
    Picker(
      "After Replying",
      selection: Binding(
        get: { project?.afterReply ?? .stays },
        set: { project?.afterReply = $0 })
    ) {
      ForEach(AfterReply.allCases) { Text($0.label).tag($0) }
    }
    .disabled(project == nil)
    // The sidebar's own ⌘A needs the list focused, and a click on a row gives the composer the
    // keys, where ⌘A selects the draft: this one reaches the marks from anywhere.
    Button("Mark All Sessions") { project?.markAll() }
      .keyboardShortcut("a", modifiers: [.command, .option])
      .disabled(project == nil)
    DismissCommand(project: project)
    AnswerCommands(project: project)
    HandoffCommand(project: project)
  }
}

/// Session > Select Tab 1 to 8 (⌘1 to ⌘8), Select Last Tab (⌘9), and Show Next and Previous
/// Tab, wrapping as Next and Previous Session do: ⌃Tab and ⌃⇧Tab, as in Safari, ⇧⌘] and ⇧⌘[,
/// as in Xcode, and ⌥⌘→ and ⌥⌘←, as in Chrome, along the strip as ⌥⌘↓ and ⌥⌘↑ go down the
/// sidebar. A menu item has one shortcut, so each has three items. Apart so that only
/// they redraw as the tabs come and go.
private struct TabCommands: View {
  let project: Project?

  /// ⌃⇧Tab as AppKit hands it over: the back tab character, which a tab with ⇧ never matches.
  private static let backTab = KeyEquivalent("\u{19}")

  var body: some View {
    let count = project?.visibleTabs.count ?? 0
    Divider()
    ForEach(0..<8, id: \.self) { index in
      Button("Select Tab \(index + 1)") { project?.selectTab(at: index) }
        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
        .disabled(index >= count)
    }
    Button("Select Last Tab") { project?.selectTab(at: 8) }
      .keyboardShortcut("9")
      .disabled(count == 0)
    Button("Show Next Tab") { project?.step(1, wrapping: true) }
      .keyboardShortcut(.tab, modifiers: .control)
      .disabled(count == 0)
    Button("Show Previous Tab") { project?.step(-1, wrapping: true) }
      .keyboardShortcut(Self.backTab, modifiers: [.control, .shift])
      .disabled(count == 0)
    Button("Show Next Tab") { project?.step(1, wrapping: true) }
      .keyboardShortcut("]", modifiers: [.command, .shift])
      .disabled(count == 0)
    Button("Show Previous Tab") { project?.step(-1, wrapping: true) }
      .keyboardShortcut("[", modifiers: [.command, .shift])
      .disabled(count == 0)
    Button("Show Next Tab") { project?.step(1, wrapping: true) }
      .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
      .disabled(count == 0)
    Button("Show Previous Tab") { project?.step(-1, wrapping: true) }
      .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
      .disabled(count == 0)
    Divider()
  }
}

/// The Session menu's items about the shown session, apart so that only they redraw as it
/// changes. Commands are part of the app's own graph: one of them redrawing updates every
/// window's toolbar.
private struct SelectedSessionCommands: View {
  let project: Project?

  var body: some View {
    if let project, let item = project.selected, project.offersProviderMove(for: item) {
      let canMove = project.canMoveProvider(item)
      Menu(item.session.isStarted ? "Move to Provider" : "Switch Provider") {
        ForEach(Array(AgentKind.allCases.enumerated()), id: \.element) { index, agent in
          Button(agent.name) {
            Task { await project.moveProvider(item, to: agent) }
          }
          .keyboardShortcut(
            KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .control]
          )
          .disabled(!canMove || item.session.agent == agent)
        }
      }
    }
    // Claude Code's alone: the other agents have no rules to list.
    Button("Permission Rules…") { project?.permissionRulesSession = project?.selected }
      .disabled(project?.selected?.session.agent != .claude)
    // A process reads its MCP config as it starts: one added since needs a new process.
    Button("Reload Connectors") {
      if let session = project?.selected?.session { Task { await session.reloadConnectors() } }
    }
    .disabled(project?.selected?.session.reloadConnectorsRefusal != nil)
    Button("Run Skill in Subfolders…") { project?.fanOutRequest = FanOutRequest() }
      .disabled(project?.offersFanOut != true)
    Button("Rename Session…") {
      if let selected = project?.selected { RenameSessionPrompt.run(for: selected) }
    }
    .disabled(project?.canRenameSelected != true)
  }
}

/// Session > Next Session Needing You (⌘J, for jump), apart: whether there is one comes from
/// every row's state in every project window, the sessions elsewhere included, which change
/// as they stream (`Project.anyProjectAttention`). This window's come first at a level; past
/// them, another window comes forward.
private struct NextNeedingYouCommand: View {
  let project: Project?
  @FocusedValue(\.homeAttention) private var homeAttention

  var body: some View {
    let attention = project?.anyProjectAttention ?? homeAttention
    Button("Next Session Needing You") { attention?.next()?.show() }
      .keyboardShortcut("j")
      .disabled(attention?.hasNext != true)
  }
}

/// Session > Dismiss (⌥⇧⌘D), apart: it reads the sessions listed elsewhere.
private struct DismissCommand: View {
  let project: Project?

  var body: some View {
    Button("Dismiss") { project?.dismissSelected() }
      .keyboardShortcut("d", modifiers: [.command, .option, .shift])
      .disabled(project?.canDismissSelected != true)
  }
}

/// Session > Answer Yes (⌥⌘Y) and Answer No (⌥⌘N), apart so that only they redraw as the
/// shown session's transcript streams.
private struct AnswerCommands: View {
  let project: Project?

  var body: some View {
    let answerable = project?.yesOrNoSelected != nil
    Button("Answer Yes") { project?.answerYesSelected() }
      .keyboardShortcut("y", modifiers: [.command, .option])
      .disabled(!answerable)
    Button("Answer No") { project?.answerNoSelected() }
      .keyboardShortcut("n", modifiers: [.command, .option])
      .disabled(!answerable)
  }
}

/// Session > Fork Session (⇧⌘D), apart so that only it redraws as the shown session's
/// transcript streams.
private struct ForkSessionCommand: View {
  let project: Project?

  var body: some View {
    Button("Fork Session") { project?.forkSelected() }
      .keyboardShortcut("d", modifiers: [.command, .shift])
      .disabled(project?.canForkSelected != true)
  }
}

/// Session > Open Plan (⌥⌘P), apart for `ForkSessionCommand`'s reason.
private struct OpenPlanCommand: View {
  let project: Project?

  var body: some View {
    Button("Open Plan") {
      guard let project else { return }
      Task { await project.openPlanSelected() }
    }
    .keyboardShortcut("p", modifiers: [.command, .option])
    .disabled(project?.canOpenPlanSelected != true)
  }
}

/// Starts the editor bridge at launch, through the licence gate, and takes its lock files
/// down at quit: a lock left behind beside a live one stops `claude --ide` from connecting
/// to either.
final class AppDelegate: NSObject, NSApplicationDelegate {
  /// Under a test host, an accessory app whose windows stay off every display, so a hosted
  /// run takes neither the screen nor the keyboard of whoever is at the Mac; else nothing.
  func applicationWillFinishLaunching(_ notification: Notification) {
    TestHost.stayInBackground()
    // A driven copy's windows save no state over the person's.
    DrivenLaunch.keepWindowsFromSaving()
  }

  /// The driving channel, open for the life of the process on a launch that asked for it
  /// (`-DrivingChannel YES`); nil on any other, and in every Release build.
  private var driving: Driving?

  func applicationDidFinishLaunching(_ notification: Notification) {
    driving = Driving.startIfRequested()
    #if DEBUG
      DemoSeed.launched()
      DrivenHome.launched()
    #endif
    // Before any view reads `Changelog.hasUnseen`, or a fresh install draws the
    // What's New count on its very first launch.
    Changelog.markSeenIfUnset()
    // ⌘F and its keys, to whichever pane of the key window has the keys.
    FindRouting.install()
    // Copy Path and Show in Finder on a project tab's context menu.
    ProjectTabMenu.install()
    // Starts the editor bridge when entitled, as armada starts its watchers here; while
    // nothing is sold that is always, exactly as before the gate.
    EntitlementMonitor.shared.apply()
    // Set at launch, not at the first post: a click on a notification delivered before a
    // relaunch must still land. Setting it does not prompt.
    UNUserNotificationCenter.current().delegate = Attention.shared
    Task { await SessionMonitor.shared.start() }
    AccountStore.shared.working = { account in
      ClaudeRouting.working(in: .shared)[account.key, default: 0]
    }
    Task { await AccountStore.shared.start() }
    Task { await SignInStore.shared.start() }
    Task { await HeldWindows.shared.list(from: .shared) }
    // Builds nothing unless the person has said yes, and nothing at all in a development
    // build (`UpdateController.isDevelopmentBuild`). DIVERGES from armada, which has no
    // hosted tests: the test host runs under the app's bundle id, and so would find the
    // owner's own yes and start checking from inside a test run.
    if !AppEnvironment.isIsolated {
      UpdateController.shared.startIfConsented()
      // A test's sessions take no assertion, and mark nothing with a test's host.
      KeepAwake.shared.start()
      // Drakar for iPhone: connects to the relay only when a phone is paired (spec §9).
      RemoteLink.shared.startIfPaired()
      // Settings from iCloud, when sync was left on; never from a test run, whose host runs
      // under the app's bundle id and would sync the owner's own settings.
      SettingsSync.shared.start()
      // A runner keeps its host up and writes its environment (spec §2); never from a test
      // run, which the owner's own yes would otherwise reach.
      RunnerRole.shared.apply()
      // The runner this Mac uses, connected for Home to list (spec §3); never from a test run.
      SessionHost.keepRunnerConnected()
      // Not a development build either: every `make run` from a worktree would point the
      // person's `drakar` at that build.
      if !UpdateController.compiledAsDevelopmentBuild { Task { await Self.linkCommand() } }
    }
  }

  /// The `drakar` command, linked unasked where that needs no password
  /// (`CommandLineTool.linkAtLaunch`); Settings › General links it anywhere else.
  private static func linkCommand() async {
    guard let script = CommandLineTool.bundledScript else { return }
    let path = (await AgentSession.environment.value)["PATH"]
    let defaults = SupportDefaults.store
    let outcome = CommandLineTool.linkAtLaunch(
      script: script, path: path, home: FileManager.default.homeDirectoryForCurrentUser,
      offeredBefore: defaults.bool(forKey: PreferenceKey.commandLinked))
    if outcome == .linked || outcome == .alreadyLinked {
      defaults.set(true, forKey: PreferenceKey.commandLinked)
    }
  }

  /// Folders from the `drakar` command, `open -a Drakar <folder>`, or the Dock icon: each
  /// opens as a project, as a tab of the frontmost window; held for the first window when
  /// none is up yet.
  func application(_ application: NSApplication, open urls: [URL]) {
    let open: ((URL) -> Void)? =
      FolderIntake.shared.isReady ? { WindowTabs.open(.project($0), as: .tab) } : nil
    FolderIntake.shared.receive(urls, open: open)
  }

  /// Every window's sessions are stopped, not left to the windows closing: a `claude` must
  /// not outlive the app that was working with it, unless the session host keeps it at work
  /// for the next launch.
  func applicationWillTerminate(_ notification: Notification) {
    AppLifecycle.isTerminating = true
    // Before the sessions stop: the windows on screen, for a launch macOS restores none.
    if ReopenedWindows.isEnabled { ReopenedWindows.shared.record() }
    // What the windows keep, written before their sessions stop, as it was last seen.
    StoredProjectTracker.flushAll()
    for project in OpenSessions.shared.projects.values { project.stopAll() }
    // What the stops asked of the host goes before the app does, the runner's as well.
    SessionHost.shared.flush()
    SessionHost.runner?.flush()
    IDEBridge.shared.stop()
  }

  /// Quitting with unsaved tabs in any window asks first, once for all of them.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    // Not when the app hosts the tests: their tabs are not the user's, and the quit that
    // reaches the host is usually `make run` relaunching Drakar from another checkout.
    guard !AppEnvironment.isIsolated else {
      return .terminateNow
    }
    let workspaces = Workspace.all.filter { !$0.unsavedDocuments.isEmpty }
    // The session host keeps its sessions working: only the app's own children stop.
    let running = OpenSessions.shared.stoppedByQuitting
    if workspaces.isEmpty {
      guard running > 0 else { return .terminateNow }
      return RunningSessions.alert(count: running, action: .quit).runModal()
        == .alertFirstButtonReturn
        ? .terminateNow : .terminateCancel
    }
    let alert = UnsavedChanges.alert(for: workspaces.flatMap(\.unsavedDocuments))
    if running > 0 {
      alert.informativeText += "\n\n" + RunningSessions.note(count: running, action: .quit)
    }
    switch UnsavedChanges.choice(alert.runModal())
    {
    case .save:
      for workspace in workspaces { workspace.saveAll() }
      return workspaces.allSatisfy { $0.unsavedDocuments.isEmpty }
        ? .terminateNow : .terminateCancel
    case .discard: return .terminateNow
    case .cancel: return .terminateCancel
    }
  }
}

/// File > Save: the focused window's active tab.
private struct SaveCommand: View {
  @FocusedValue(\.workspace) private var workspace

  var body: some View {
    Button("Save") {
      if let workspace, let document = workspace.active { workspace.save(document) }
    }
    .keyboardShortcut("s")
    .disabled(workspace?.active?.isDirty != true)
  }
}

/// File > Open Quickly: a file of the focused window's folder, by name; Find Session: the
/// sidebar's session search.
private struct QuickOpenCommand: View {
  @FocusedValue(\.workspace) private var workspace
  @FocusedValue(\.project) private var project

  var body: some View {
    Button("Open Quickly…") { workspace?.showQuickOpen() }
      .keyboardShortcut("p")
      .disabled(workspace == nil)
    Button("Search in Folder…") { workspace?.showSearch() }
      .keyboardShortcut("f", modifiers: [.command, .shift])
      .disabled(workspace == nil)
    Button("Find Session…") { project?.beginSessionSearch() }
      .keyboardShortcut("f", modifiers: [.command, .option])
      .disabled(project == nil)
  }
}

/// Window › Skills: the Skills window, on the focused window's project.
/// Window > Show Previous Project (⌃⌘←) and Show Next Project (⌃⌘→): the project windows
/// in the order Next Session Needing You goes round them (`OpenSessions.ordered`), wrapping.
/// ⇧⌘←/→ would take selecting to the line's ends from the composer.
private struct ProjectWindowCommands: View {
  @FocusedValue(\.project) private var project

  var body: some View {
    let previous = project.flatMap { OpenSessions.shared.project(-1, from: $0) }
    let next = project.flatMap { OpenSessions.shared.project(1, from: $0) }
    Button("Show Previous Project") { previous?.workspace.window?.makeKeyAndOrderFront(nil) }
      .keyboardShortcut(.leftArrow, modifiers: [.command, .control])
      .disabled(previous == nil)
    Button("Show Next Project") { next?.workspace.window?.makeKeyAndOrderFront(nil) }
      .keyboardShortcut(.rightArrow, modifiers: [.command, .control])
      .disabled(next == nil)
    if GroupWindows.isOn {
      let isAlone = GroupWindows.open.count < 2
      Button("Show Previous Group") { GroupWindows.show(-1) }
        .keyboardShortcut(.upArrow, modifiers: [.command, .control])
        .disabled(isAlone)
      Button("Show Next Group") { GroupWindows.show(1) }
        .keyboardShortcut(.downArrow, modifiers: [.command, .control])
        .disabled(isAlone)
    }
    if let project { MoveToGroupMenu(member: project.groupMember) }
    // macOS's own tab context menu takes no items: the Window menu is where its Merge All
    // Windows and Move Tab to New Window live too. Never greyed: a window's tabs are not
    // observable, so a body reading them would grey it stale; with one tab it does nothing.
    Button("Sort Project Tabs by Name") { WindowTabs.sortTabsByName(of: NSApp.keyWindow) }
    Divider()
  }
}

private struct SkillsCommand: View {
  @Environment(\.openWindow) private var openWindow
  @FocusedValue(\.project) private var project

  var body: some View {
    Button("Skills") {
      // A runner's window opens it on no project: its skills are the runner's.
      SkillsManager.shared.show(project: SkillsManager.folder(of: project)) { openWindow(id: $0) }
    }
    Divider()
  }
}

/// ⌘W closes the editor's file while the editor has the keys, else the session tab shown,
/// then the window once no tab is left, as in Xcode and VS Code (`CloseTarget`); ⇧⌘W closes
/// the window whatever it holds. All go through the questions about unsaved work: the
/// file's, the tab's (`TabClosing`), and the window's guard.
private struct CloseCommands: View {
  @FocusedValue(\.workspace) private var workspace
  @FocusedValue(\.project) private var project

  private var target: CloseTarget {
    CloseTarget.resolve(
      focusedPane: workspace?.paneWithKeys, hasActiveDocument: workspace?.activeTab != nil,
      hasSelectedTab: project?.selected != nil)
  }

  var body: some View {
    Button(target == .window ? "Close" : "Close Tab") {
      switch target {
      case .document:
        if let workspace, let tab = workspace.activeTab { workspace.requestClose(tab) }
      case .tab:
        if let project, let selected = project.selected {
          TabClosing.request(selected, in: project)
        }
      case .window:
        NSApp.keyWindow?.performClose(nil)
      }
    }
    .keyboardShortcut("w")
    Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
      .keyboardShortcut("w", modifiers: [.command, .shift])
  }
}

/// ⌥K keeps the selection for the next prompt here, beside the live one; ⌘⌥K, as in the
/// extension, puts a reference to it into a terminal `claude`'s prompt.
private struct MentionCommands: View {
  @FocusedValue(\.workspace) private var workspace

  private var title: String {
    guard let workspace else { return String(localized: "Mention in Terminal Session") }
    let connected = IDEBridge.shared.connectedPIDs
    // Asked only when its answer can show: it follows every transcript under the folder, and
    // a command redrawn rebuilds every window's toolbar.
    guard connected.count == 1 else { return MentionTitle.make(connected: connected, session: nil) }
    let summary = SessionMonitor.shared.connectedSession(
      under: workspace.folder.path(percentEncoded: false))
    return MentionTitle.make(connected: connected, session: summary)
  }

  var body: some View {
    Divider()
    Button("Pin Selection to Prompt") { workspace?.pinSelection() }
      .keyboardShortcut("k", modifiers: .option)
      .disabled(workspace?.active == nil)
    Button(title) {
      guard let workspace, !workspace.mentionInTerminal() else { return }
      workspace.problem = String(
        localized:
          "No Claude Code in a terminal is connected to Drakar. Run claude --ide in \(workspace.folder.lastPathComponent), or /ide in a running session, then try again."
      )
    }
    .keyboardShortcut("k", modifiers: [.command, .option])
    .disabled(workspace?.active == nil)
  }
}

/// Helper to compute the ⌘⌥K menu item title.
struct MentionTitle {
  /// Shows session name only when exactly one terminal is connected and it's this session's.
  nonisolated static func make(connected: Set<Int32>, session: SessionSummary?) -> String {
    guard let session else { return String(localized: "Mention in Terminal Session") }
    // Show session name only when exactly one terminal is connected and it's this session's
    guard connected.count == 1, let pid = session.live?.pid, connected.contains(pid) else {
      return String(localized: "Mention in Terminal Session")
    }
    return String(localized: "Mention in \u{201C}\(session.displayTitle)\u{201D}")
  }
}

/// The project windows of the processes the session host holds for no app (those a quit
/// handed over at work, an idle one being forgotten once it ends), opened at launch
/// whether or not windows reopen (spec §3 Relaunch): each window then takes its processes
/// back (`Project.adoptHeld`). Opened once a first window is up, so that it is the one
/// `ReopenedWindows` begins with, and none of those it reopens is opened twice.
@MainActor final class HeldWindows {
  static let shared = HeldWindows()
  private let open: (WindowRoute) -> Void
  /// Listed, and not opened yet.
  private var folders: [String]?
  private var hasWindow = false
  private var isDone = false

  init(open: @escaping (WindowRoute) -> Void = { WindowTabs.open($0, as: .held) }) {
    self.open = open
  }

  /// Asks the host what it holds, once at launch, without starting one.
  func list(from host: SessionHost) async {
    folders = Self.folders(of: await host.heldIfRunning())
    openIfReady()
  }

  /// A window is up, and has asked for the windows to reopen.
  func windowAppeared() {
    hasWindow = true
    openIfReady()
  }

  private func openIfReady() {
    guard hasWindow, !isDone, let folders else { return }
    isDone = true
    let shown = OpenSessions.shared.folders
    for folder in folders
    where !shown.contains(folder) && !ReopenedWindows.shared.willReopen(folder) {
      open(.project(folder: folder))
    }
  }

  /// The windows the processes no app is attached to belong to, each once; none for a
  /// process a Mac owns, which this Mac's host holds only as a runner (spec §5), nor for one
  /// whose tab was closed at work, which stays closed (`SessionMeta.closedAtWork`).
  static func folders(of held: [HeldProcess]) -> [String] {
    var seen: Set<String> = []
    return held.compactMap { process in
      guard process.attachedApp == nil,
        let meta = try? JSONDecoder().decode(SessionMeta.self, from: process.meta),
        meta.mayBeTaken(by: ThisMac.name, onRunner: false), meta.closedAtWork != true
      else { return nil }
      let folder = ProjectPath.normalize(meta.windowFolder)
      return seen.insert(folder).inserted ? folder : nil
    }
  }
}

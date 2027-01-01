import AppKit
import DrakarKit
import SupportKit
import SwiftUI

/// A window: Home until a project is chosen, then the project's sessions over its files in the
/// sidebar, the selected session, and the editor beside it. The columns and the toolbar are the
/// same ones for both, only what is in them changes: Home is a page, not a window of its own.
struct ContentView: View {
  @Binding var route: WindowRoute?
  @State private var project: Project?
  @State private var terminalShown = false
  @State private var terminal = ProjectTerminal()
  @State private var terminalHeight: CGFloat = 160
  @State private var terminalDragStart: CGFloat?
  /// Names this window to `OpenSessions`.
  @State private var windowID = UUID()
  /// The project was picked on Home here: once it is up, it goes to its group's window.
  @State private var settlesInGroup = false
  /// Another window shows this one's project: this one closes.
  @State private var isGivingWay = false
  /// This window and its columns, which open as those of the tab it opens beside: read as the
  /// window is made, inside `WindowTabs.open`, since only the first value is kept.
  @State private var shell = WindowColumns(inheriting: WindowTabs.layoutToInherit)
  /// What Next Session Needing You shows while the window is on Home.
  @State private var homeAttention: AnyProjectAttention?
  @Environment(\.appearsActive) private var appearsActive
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openWindow) private var openWindow
  /// The editor's share of the window beside the session, kept per window.
  @SceneStorage("drakar.editorFraction") private var editorFraction = 0.5
  /// The editor left of the session rather than right (Settings).
  @Preference(PreferenceKey.editorLeads) private var editorLeads = false
  /// Whether this window floats above other apps' windows, kept per window.
  @SceneStorage("drakar.keepsOnTop") private var keepsOnTop = false
  /// Whether the inspector column is shown, kept per window.
  @SceneStorage("drakar.inspectorShown") private var inspectorShown = false
  /// Whether the sidebar column is shown, kept per window: View › Hide Sidebar (⌘B, ⌃⌘S).
  @SceneStorage("drakar.sidebarShown") private var sidebarShown = true

  /// `claude auth login` for an account, in a new tab of this window's terminal, shown.
  private var signInAction: SignInAction? {
    guard let project, project.runner == nil else { return nil }
    let folder = project.folder
    let terminal = terminal
    return SignInAction { account in
      terminalShown = true
      Task { await SignInStore.shared.signIn(account, in: terminal, folder: folder) }
    }
  }

  var body: some View {
    columns
      .frame(minWidth: 680, minHeight: 440)
      .toolbar { toolbar }
      // Outside the toolbar, which reads it too: the account popover signs in from here.
      .environment(\.signInToClaude, signInAction)
      .background(WindowLevel(floats: keepsOnTop))
      .background(
        WindowReader {
          shell.window = $0
          WindowTabs.adopt($0, columns: shell)
        }
      )
      .background(ProjectTabAccessory(project: project))
      .onAppear {
        WindowTabs.openWindow = openWindow
      }
      .onChange(of: [sidebarShown, inspectorShown], initial: true) {
        shell.sidebarShown = sidebarShown
        shell.inspectorShown = inspectorShown
        keepOpeningColumns()
      }
      .onChange(of: project == nil, initial: true) { _, isHome in
        homeAttention = isHome ? AnyProjectAttention(project: nil) : nil
      }
      // The folder's name over its path, as the Files pane writes it. The path is shortened
      // because the title bar does not truncate: a long subtitle widened the detail column
      // past the window and pushed the sidebar off its leading edge.
      .navigationTitle(project?.folder.lastPathComponent ?? String(localized: "Projects"))
      .navigationSubtitle(project.map(Self.subtitle) ?? "")
      .onChange(of: route, initial: true) { open(route) }
      .onDisappear {
        // The window is gone: its sessions at work carry on in the session host, for the
        // project's next window; the others stop.
        terminal.stop()
        // What the window keeps, while its sessions still have their processes to be found by.
        StoredProjectTracker.flushAll()
        project?.stopAll(handingOver: true)
        OpenSessions.shared.unregister(window: windowID)
      }
      .task { await windowAppeared() }
  }

  /// The split view's columns as `sidebarShown` says: the sidebar's own toolbar button and
  /// View › Hide Sidebar both go through it.
  private var sidebarVisibility: Binding<NavigationSplitViewVisibility> {
    Binding(
      get: { shell.opening?.sidebar ?? sidebarShown ? .all : .detailOnly },
      set: { if shell.opening == nil { sidebarShown = $0 != .detailOnly } })
  }

  private var inspectorPresented: Binding<Bool> {
    Binding(
      get: { shell.opening?.inspector ?? inspectorShown },
      set: { if shell.opening == nil { inspectorShown = $0 } })
  }

  /// The columns the window opened with become its own, once the scene's storage reads back
  /// what is written here, a pass later: read before, an inspector folded and opened again.
  private func keepOpeningColumns() {
    guard let opening = shell.opening else { return }
    if opening == (sidebarShown, inspectorShown) {
      shell.opened()
    } else {
      (sidebarShown, inspectorShown) = opening
    }
  }

  /// The sidebar, the page and the inspector. One split view for Home and a project: two made
  /// the window drop its columns and build them again on every way to Home and back.
  private var columns: some View {
    NavigationSplitView(columnVisibility: sidebarVisibility) {
      Group {
        if let project {
          ProjectSidebar(project: project)
        } else {
          HomeSidebar()
        }
      }
      // A ceiling, so the sidebar can never be dragged (or restored) over the whole
      // window, where its divider sits on the window's edge and cannot be grabbed back.
      .navigationSplitViewColumnWidth(min: 200, ideal: 280, max: 560)
      // The split view's own edge is half a point to aim at.
      .background(ColumnSash(edge: .trailing))
      .background(ColumnMarker(columns: shell, edge: .leading))
    } detail: {
      if let project {
        projectPage(project)
      } else {
        HomeView(pick: pick, enter: enter)
          .focusedSceneValue(\.homeAttention, homeAttention)
      }
    }
    .inspector(isPresented: inspectorPresented) {
      Group {
        if let project {
          InspectorView(project: project, isShown: inspectorPresented.wrappedValue)
        } else {
          HomeInspector(isShown: inspectorPresented.wrappedValue)
        }
      }
      // Wide enough for the toolbar's three tabs beside its two toggles: at 280 the tab
      // picker fell into the toolbar's overflow menu.
      .inspectorColumnWidth(min: 220, ideal: 320, max: 420)
      .background(ColumnSash(edge: .leading))
      .background(ColumnMarker(columns: shell, edge: .trailing))
    }
    .focusedSceneValue(\.inspectorShown, $inspectorShown)
    .focusedSceneValue(\.sidebarShown, $sidebarShown)
  }

  /// The selected session and the editor beside it, over the terminal.
  private func projectPage(_ project: Project) -> some View {
    let workspace = project.workspace
    return GeometryReader { geometry in
      let mainMinimum: CGFloat = 240
      let dividerHeight: CGFloat = 1
      let maximum = max(0, geometry.size.height - mainMinimum - dividerHeight)
      let minimum = min(120, maximum)
      let height = min(max(terminalHeight, minimum), maximum)
      VStack(spacing: 0) {
        SplitPanes(
          fraction: $editorFraction, showsSide: !workspace.tabs.isEmpty,
          edge: editorLeads ? .leading : .trailing
        ) {
          EditorView(workspace: workspace)
        } main: {
          VStack(spacing: 0) {
            SessionTabStrip(project: project)
            SelectedSessionPane(project: project)
          }
        }
        if terminalShown, project.runner == nil {
          Divider()
            .frame(height: dividerHeight)
            .overlay {
              ResizeHandle(axis: .vertical) { travel in
                guard let travel else {
                  terminalDragStart = nil
                  return
                }
                let start = terminalDragStart ?? height
                terminalDragStart = start
                terminalHeight = min(max(start - travel, minimum), maximum)
              }
            }
            .zIndex(1)
          ProjectTerminalPane(terminal: terminal, folder: project.folder) {
            terminalShown = false
          }
          .frame(height: height)
        }
      }
    }
    // The first window on the folder reads its lists, shown or not, so a change shows on
    // the toolbar button. Never a runner's folder, which this Mac's `claude` cannot list.
    .task(id: ObjectIdentifier(project)) {
      if project.runner == nil { project.capabilities.loadIfNeeded() }
    }
    // Here rather than on the editor, which is not in the window until a file is open: a
    // file link that cannot open must say so with no tab open too.
    .alert(
      "Drakar could not do that",
      isPresented: Binding(
        get: { workspace.problem != nil }, set: { if !$0 { workspace.problem = nil } }),
      presenting: workspace.problem
    ) { _ in
      Button("OK") {}
    } message: { problem in
      Text(problem)
    }
    .onChange(of: project.inspectorRequest) { _, tab in
      if tab != nil { inspectorShown = true }
    }
    .focusedSceneValue(\.terminalShown, project.runner == nil ? $terminalShown : nil)
    .onChange(of: terminalShown) {
      if !terminalShown { terminalDragStart = nil }
    }
    .background {
      if project.runner == nil {
        TerminalShortcut { terminalShown.toggle() }
      }
    }
    // The window's closing, not this view's disappearing, stops the sessions: the editor
    // appearing with the first open file must not take the running ones with it.
    .background(WindowReader { window in found(window, for: project) })
    // The dot in the close button, as in every document window.
    .onChange(of: workspace.unsavedDocuments.isEmpty, initial: true) { _, clean in
      workspace.window?.isDocumentEdited = !clean
    }
    // A runner's window has no editor: Save, Open Quickly and Find in Project have none
    // of its to act on.
    .focusedSceneValue(\.workspace, project.runner == nil ? workspace : nil)
    .focusedSceneValue(\.project, project)
    .focusedSceneValue(\.closeProject, closeProject)
    .sheet(isPresented: quickOpenShown(workspace)) { QuickOpenView(workspace: workspace) }
    .sheet(isPresented: searchShown(workspace)) { ProjectSearchView(workspace: workspace) }
    .sheet(item: fanOutRequest(project)) { request in
      SkillFanOutSheet(project: project, request: request)
    }
    .sheet(item: permissionRulesSession(project)) { PermissionRulesSheet(item: $0) }
    .onChange(of: appearsActive, initial: true) { _, active in
      if active { workspace.becameActive() }
    }
    .background(
      StoredProjectWriter(project: project) { remember($0, of: project) }
        .id(ObjectIdentifier(project)))
  }

  /// The project's window, once it has one.
  private func found(_ window: NSWindow, for project: Project) {
    let workspace = project.workspace
    workspace.window = window
    WindowCloseGuard.install(
      on: window, for: workspace,
      running: { [weak project] in project?.stoppedByClosing ?? 0 })
    if let next = ReopenedWindows.shared.arrived(
      window, folder: project.folder, runner: project.runner)
    {
      WindowTabs.open(next, as: .restored)
    }
    if settlesInGroup {
      settlesInGroup = false
      // Once the window is done taking the page in, which a move would do in the middle of.
      Task { GroupWindows.settle(window, following: true) }
    }
  }

  private func remember(_ stored: StoredProject, of project: Project) {
    // A write the tracker had waiting when the window left the project: the window may show
    // Home or another project now, which must not restore this one's sessions.
    guard self.project === project else { return }
    ProjectMemory.remember(stored, for: project.folder, runner: project.runner)
  }

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    sharedToolbar
    // Beside Keep on Top, which stays the corner control. A runner's window opens the
    // Skills window on no project: its skills are the runner's, as Window › Skills does.
    ToolbarItem(placement: .primaryAction) {
      Button("Skills", systemImage: "sparkles") {
        SkillsManager.shared.show(project: SkillsManager.folder(of: project)) { openWindow(id: $0) }
      }
      .help("Open the Skills window")
      .accessibilityIdentifier("window.skills")
    }
    ToolbarItem(placement: .primaryAction) {
      Toggle(isOn: $keepsOnTop) {
        Label("Keep on Top", systemImage: keepsOnTop ? "pin.fill" : "pin")
      }
      .toggleStyle(.button)
      .help(keepsOnTop ? "Stop keeping this window on top" : "Keep this window on top")
      .accessibilityIdentifier("window.keepOnTop")
    }
  }

  /// What a project's window and Home both show, in one place on both. What needs a project is
  /// greyed out on Home rather than missing; what belongs to the shown session is not there.
  @ToolbarContentBuilder private var sharedToolbar: some ToolbarContent {
    ToolbarItem(placement: .navigation) {
      Button("Tab Overview", systemImage: "square.grid.2x2") {
        shell.window?.toggleTabOverview(nil)
      }
      .help("Show or hide the tab overview")
      .accessibilityIdentifier("window.tabOverview")
    }
    if GroupWindows.isOn {
      ToolbarItem(placement: .navigation) {
        ProjectGroupMenu(
          project: project, attention: project?.anyProjectAttention ?? homeAttention)
      }
    }
    ToolbarItem(placement: .primaryAction) {
      NextNeedingYouToolbarItem(project: project, homeAttention: homeAttention)
    }
    if let project { sessionToolbar(project) }
    ToolbarItem(placement: .primaryAction) {
      // A runner session runs under the runner shell's own account, which no picker here
      // chooses (Ruling 11): the runner and its usage instead, as its sessions report it.
      if let project, let name = project.runnerName {
        RunnerToolbarItem(name: name, session: project.selected?.session)
      } else {
        AccountToolbarItem(folder: project?.folder ?? AccountToolbarItem.noFolder) { agent in
          project?.switchUnstartedAgent(to: agent)
        }
        .disabled(project == nil)
      }
    }
    if project?.runner == nil {
      ToolbarItem(placement: .primaryAction) {
        Button {
          terminalShown.toggle()
        } label: {
          Label("Terminal", systemImage: "terminal")
            .foregroundStyle(terminalTint)
        }
        .help(terminalShown ? "Hide Terminal" : "Show Terminal")
        .accessibilityAddTraits(terminalShown ? .isSelected : [])
        .accessibilityIdentifier("window.terminal")
        .disabled(project == nil)
      }
    }
    ToolbarItem(placement: .primaryAction) {
      InspectorToggle(project: project, isShown: inspectorPresented)
    }
  }

  /// Greyed out by hand on Home: a colour of its own does not dim with the button.
  private var terminalTint: Color {
    if project == nil { return Color(nsColor: .disabledControlTextColor) }
    return terminalShown ? Theme.accent : .primary
  }

  /// What acts on the project's shown session.
  @ToolbarContentBuilder private func sessionToolbar(_ project: Project) -> some ToolbarContent {
    ToolbarItem(placement: .primaryAction) {
      YesNoToolbarItem(project: project)
    }
    // A runner's window hands its sessions over; a local one only on the runner's own
    // Drakar, for a session a Mac started there or owns. No empty slot in any other.
    if project.runner != nil || project.selected.flatMap({ Handoff($0, in: project) }) != nil {
      ToolbarItem(placement: .primaryAction) {
        HandoffToolbarItem(project: project)
      }
    }
    if let session = project.selected?.session,
      let label = FolderToolbarItem.label(for: session, in: project.folder)
    {
      ToolbarItem(placement: .primaryAction) {
        FolderToolbarItem(folder: session.folder, label: label, runner: project.runnerName)
      }
    }
  }

  /// The window appeared: what reopens at launch, the debug arguments, and the folders
  /// handed over before it.
  private func windowAppeared() async {
    WindowTabs.openWindow = WindowTabs.openWindow ?? openWindow
    guard let restored = await LaunchRestoration.shared.finished(), !Task.isCancelled else {
      return
    }
    if ReopenedWindows.isEnabled, !Self.isDebugLaunch,
      let first = ReopenedWindows.shared.begin(launchRoute: route, restored: restored)
    {
      route = first
    }
    // What opens below looks for its project among those open, the restored ones included.
    await LaunchRestoration.shared.settled()
    // And for its group's window, once those of the last quit are back.
    if GroupWindows.isOn { await ReopenedWindows.shared.finished() }
    guard !Task.isCancelled, !isGivingWay else { return }
    HeldWindows.shared.windowAppeared()
    openFromLaunchArguments()
    // Folders handed over before any window was up (`drakar <folder>` launching Drakar):
    // a home window becomes the first, and the rest open beside it.
    if project == nil, route?.folder == nil, let folder = FolderIntake.shared.takeFirst() {
      enter(.project(folder))
    }
    FolderIntake.shared.flush { WindowTabs.open(.project($0), as: .tab) }
    FolderIntake.shared.isReady = true
  }

  /// Launched with a debug argument that opens its own project: nothing is reopened.
  private static var isDebugLaunch: Bool {
    #if DEBUG
      ["drakar.debugFolder", "drakar.debugResume"].contains {
        SupportDefaults.store.string(forKey: $0) != nil
      }
    #else
      false
    #endif
  }

  private func quickOpenShown(_ workspace: Workspace) -> Binding<Bool> {
    Binding(get: { workspace.isQuickOpenShown }, set: { workspace.isQuickOpenShown = $0 })
  }

  private func fanOutRequest(_ project: Project) -> Binding<FanOutRequest?> {
    Binding(get: { project.fanOutRequest }, set: { project.fanOutRequest = $0 })
  }

  private func permissionRulesSession(_ project: Project) -> Binding<ProjectSession?> {
    Binding(
      get: { project.permissionRulesSession }, set: { project.permissionRulesSession = $0 })
  }

  private func searchShown(_ workspace: Workspace) -> Binding<Bool> {
    Binding(get: { workspace.isSearchShown }, set: { workspace.isSearchShown = $0 })
  }

  /// The project for `route`, restored the first time from what the app remembers of its
  /// folder (`ProjectMemory`). A runner's folder is none of the projects home lists, which
  /// are this Mac's.
  private func open(_ route: WindowRoute?) {
    if route != nil { LaunchRestoration.shared.gotRoute(windowID) }
    guard let route, let folder = route.folder else { return }
    let runner = route.runner
    if let owner = OpenSessions.shared.project(for: route), owner !== project {
      return giveWay(to: owner, showing: route)
    }
    if runner == nil { ProjectList.shared.track(folder) }
    var takingBack: Task<Void, Never>?
    if project?.folder.standardizedFileURL != folder.standardizedFileURL
      || project?.runner != runner
    {
      // Only what is remembered under the folder and runner: a window's own scene storage
      // came back paired with another window's route after a crash, and its sessions showed
      // under the wrong project.
      let stored = ProjectMemory.stored(for: folder, runner: runner)
      let project = Project(
        folder: folder, runner: runner, restoring: stored, drafts: .shared)
      resetTerminal()
      self.project = project
      OpenSessions.shared.register(project, window: windowID)
      // What the session host kept of the window's sessions since the last launch.
      takingBack = project.takeBackHeld()
    }
    guard let project else { return }
    takeRequests(for: route, into: project, after: takingBack)
  }

  /// What was asked of `route`'s window before it opened, given to `project`.
  private func takeRequests(
    for route: WindowRoute, into project: Project, after takingBack: Task<Void, Never>? = nil
  ) {
    // What the session picker sent is this Mac's.
    if route.runner == nil {
      let folder = project.folder.path(percentEncoded: false)
      for target in OpenSessions.shared.takePending(for: folder) {
        FolderMoves.takeCarried(for: target, into: project.attach(target))
      }
    }
    if project.sessions.isEmpty { project.newSession() }
    // New Session on Runner…: shown once what the runner holds for the window is in, which
    // may have taken the blank row's place.
    if OpenSessions.shared.takeNewSessionRequest(for: route) {
      Task {
        await takingBack?.value
        project.showNewSession()
      }
    }
  }

  /// `owner`'s window shows `route` already: this one closes without a project of its own.
  /// Two would each hold the folder's sessions, and write over what the other remembers
  /// (`ProjectMemory`). Whatever opened it, a window macOS restored included.
  private func giveWay(to owner: Project, showing route: WindowRoute) {
    takeRequests(for: route, into: owner)
    guard !isGivingWay else { return }
    isGivingWay = true
    let shell = shell
    Task {
      // Never while macOS is still restoring it, nor before it is in its window.
      _ = await LaunchRestoration.shared.finished()
      let deadline = ContinuousClock.now + .seconds(2)
      while shell.window == nil, ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(20))
      }
      isGivingWay = false
      // The wait was long enough for this window to be sent to another project, or for the
      // owner's to close: it is no duplicate then.
      guard project == nil, self.route == route else { return }
      guard OpenSessions.shared.project(for: route) === owner else { return open(route) }
      guard let window = shell.window else { return }
      isGivingWay = true
      let wasKey = window.isKeyWindow
      window.close()
      if wasKey { owner.workspace.window?.makeKeyAndOrderFront(nil) }
    }
  }

  /// Back to home in this window: the questions a close asks (unsaved tabs, sessions mid-turn),
  /// then the project's sessions stop, those at work left to the session host, and the
  /// window shows the projects. Nothing reopens it but a click on home.
  private func closeProject() {
    guard let project else { return }
    let workspace = project.workspace
    let unsaved = workspace.unsavedDocuments
    let running = project.stoppedByClosing
    guard let window = workspace.window, !unsaved.isEmpty || running > 0 else {
      return leaveProject()
    }
    if unsaved.isEmpty {
      RunningSessions.alert(count: running, action: .closeProject).beginSheetModal(for: window) {
        if $0 == .alertFirstButtonReturn { leaveProject() }
      }
      return
    }
    let alert = UnsavedChanges.alert(for: unsaved)
    if running > 0 {
      alert.informativeText += "\n\n" + RunningSessions.note(count: running)
    }
    alert.beginSheetModal(for: window) { response in
      switch UnsavedChanges.choice(response) {
      case .save:
        workspace.saveAll()
        if workspace.unsavedDocuments.isEmpty { leaveProject() }
      case .discard: leaveProject()
      case .cancel: break
      }
    }
  }

  private func resetTerminal() {
    terminalShown = false
    terminal.stop()
  }

  private func leaveProject() {
    resetTerminal()
    StoredProjectTracker.flushAll()
    project?.stopAll(handingOver: true)
    project?.workspace.window?.isDocumentEdited = false
    // The window shows Home now: nothing of the project's answers for it, ⌘F among them.
    project?.workspace.window = nil
    OpenSessions.shared.unregister(window: windowID)
    project = nil
    route = .picker()
  }

  /// A project clicked on home, this Mac's or a runner's: its open window comes forward, or
  /// this one becomes it.
  private func enter(_ next: WindowRoute) {
    if let window = OpenSessions.shared.window(for: next) {
      window.makeKeyAndOrderFront(nil)
      return
    }
    become(next)
  }

  /// This window, on Home, shows `next`, and goes to its group's window.
  private func become(_ next: WindowRoute) {
    settlesInGroup = GroupWindows.isOn
    route = next
  }

  /// A session picked in this picker window: shown where it already is, or in the project
  /// window that owns its folder, this one becoming it when none is open.
  private func pick(_ summary: SessionSummary, forking: Bool) {
    if !forking, let (owner, item) = OpenSessions.shared.locate(summary.sessionID) {
      owner.select(item)
      owner.workspace.window?.makeKeyAndOrderFront(nil)
      return
    }
    guard let cwd = summary.cwd, let target = ResumeTarget(summary, forking: forking) else {
      return
    }
    let folder = OpenSessions.shared.ownerFolder(forCwd: cwd)
    show(.project(folder: folder), attaching: [target])
  }

  /// The project window for `next`: the one already open on that folder, brought forward
  /// with the sessions attached, this picker window closing; or this window becoming it.
  private func show(_ next: WindowRoute, attaching targets: [ResumeTarget]) {
    guard case .project(let folder) = next else { return }
    if let owner = OpenSessions.shared.project(for: next) {
      for target in targets { owner.attach(target) }
      owner.workspace.window?.makeKeyAndOrderFront(nil)
      dismiss()  // this picker window, with or without a route
      return
    }
    for target in targets { OpenSessions.shared.requestAttach(target, in: folder) }
    become(next)
  }

  /// The folder's path, shortened; for a runner's project, followed by the runner it is on,
  /// and not written against this Mac's home, which is not the runner's.
  static func subtitle(_ project: Project) -> String {
    guard let name = project.runnerName else { return shortened(project.folder) }
    return String(localized: "\(shortened(project.folder, abbreviating: false)) on \(name)")
  }

  /// The folder's path as `abbreviated` writes it, or only its last two folders when
  /// that is long: `…/scratchpad/editor-probe`.
  static func shortened(_ url: URL, abbreviating: Bool = true) -> String {
    let path = abbreviating ? abbreviated(url) : url.path(percentEncoded: false)
    guard path.count > 40 else { return path }
    return "…/" + url.pathComponents.suffix(2).joined(separator: "/")
  }

  /// `~/Projects` rather than `/Users/me/Projects`, as the Finder and the shell write it.
  static func abbreviated(_ url: URL) -> String {
    let path = url.path(percentEncoded: false)
    let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    return path.hasPrefix(home) ? "~/" + path.dropFirst(home.count) : path
  }

  /// Inside `folder`, the path from there; elsewhere, from home.
  static func abbreviated(_ path: String, relativeTo folder: URL?) -> String {
    if let folder {
      let base = ProjectPath.normalize(folder)
      let prefix = base == "/" ? "/" : base + "/"
      if path.hasPrefix(prefix) { return String(path.dropFirst(prefix.count)) }
    }
    guard path.hasPrefix("/") else { return path }
    return abbreviated(URL(filePath: path))
  }

  /// Replaces embedded `folder` or home path prefixes in a summary line.
  static func abbreviatingPaths(in text: String, relativeTo folder: URL?) -> String {
    var result = text
    if let folder {
      let base = ProjectPath.normalize(folder)
      let prefix = base == "/" ? "/" : base + "/"
      result = result.replacingOccurrences(of: prefix, with: "")
    }
    let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    let homePrefix = home.hasSuffix("/") ? home : home + "/"
    return result.replacingOccurrences(of: homePrefix, with: "~/")
  }

  /// `make run ARGS='-drakar.debugFolder <path> -drakar.debugPrompt <text>'` opens a
  /// project with a new session and sends it a first prompt with no clicks.
  /// `-drakar.debugResume <session id>` attaches one from the index instead.
  /// `-drakar.debugModel <id>` picks a cheap model for the new session,
  /// `-drakar.debugAgent codex` starts a Codex session instead of Claude Code's, and
  /// `-drakar.debugSettingSources project` keeps the user's own permission rules and hooks
  /// out of one that needs a permission prompt to appear. `-drakar.debugOpen <path>`,
  /// `-drakar.debugQuickOpen <query>` and `-drakar.debugSearch <query>` drive the editor.
  /// Values, not flags: UserDefaults reads a value starting with `-` as the next key.
  /// Debug builds only.
  private func openFromLaunchArguments() {
    #if DEBUG
      let defaults = SupportDefaults.store
      guard project == nil, route?.folder == nil else { return }
      // A screenshot stage's project, its tabs opened by the stage.
      if DemoSeed.isEnabled {
        guard let folder = DemoSeed.stageFolder else { return }
        route = .project(folder)
        open(route)  // now, not on the next update: the stage needs the project
        if let project { DemoSeed.stage(project) }
        return
      }
      let prompt = defaults.string(forKey: "drakar.debugPrompt")
      if let id = defaults.string(forKey: "drakar.debugResume") {
        Task {
          let summaries = await Task.detached {
            SessionIndex.list(accounts: ClaudeAccount.discover())
          }.value
          guard let summary = summaries.first(where: { $0.sessionID == id }) else { return }
          pick(summary, forking: false)
          open(route)  // now, not on the next update: the prompt needs the project
          if let prompt { project?.selected?.session.send(prompt) }
        }
        return
      }
      guard let path = defaults.string(forKey: "drakar.debugFolder") else { return }
      route = .project(URL(filePath: path, directoryHint: .isDirectory))
      open(route)  // now, not on the next update: the rest needs the project
      let debugAgent = defaults.string(forKey: "drakar.debugAgent").flatMap(
        AgentKind.init(rawValue:))
      guard let project else { return }
      let item =
        if let debugAgent, debugAgent != .claude {
          project.newSession(agent: debugAgent)
        } else {
          project.selected
        }
      guard let item else { return }
      if debugAgent != nil && debugAgent != .claude,
        let model = defaults.string(forKey: "drakar.debugModel")
      {
        item.session.setModel(model)
      }
      (item.session.backend as? ClaudeBackend)?.command = ClaudeCommand(
        model: defaults.string(forKey: "drakar.debugModel"),
        extraArguments: defaults.string(forKey: "drakar.debugSettingSources").map {
          ["--setting-sources", $0]
        } ?? [])
      let workspace = project.workspace
      if let file = defaults.string(forKey: "drakar.debugOpen") {
        workspace.open(URL(filePath: file, relativeTo: project.folder))
      }
      if let query = defaults.string(forKey: "drakar.debugQuickOpen") {
        workspace.showQuickOpen(query: query)
      }
      if let query = defaults.string(forKey: "drakar.debugSearch") {
        workspace.showSearch(query: query)
      }
      if let prompt {
        item.session.send(prompt, context: workspace.active.map { [$0.selection] } ?? [])
      }
    #endif
  }
}

/// The selected session, or the way to start one. Its own view, so that a switch redraws
/// this pane alone and not the window's body. The session is shown at once, from the deck
/// when it was shown lately, its history read in behind when it was not.
struct SelectedSessionPane: View {
  let project: Project

  var body: some View {
    if let item = project.selected {
      SessionDeck(
        project: project, selectedID: item.id, tabIDs: Set(project.sessions.map(\.id)))
    } else {
      ContentUnavailableView {
        Label("No session", systemImage: "bubble.left.and.text.bubble.right")
      } actions: {
        Button("New Session") { project.newSession() }
      }
    }
  }
}

/// Hands over what the window keeps of its project each time it changes, as
/// `StoredProjectTracker` works it out.
private struct StoredProjectWriter: View {
  let project: Project
  let write: (StoredProject) -> Void
  @State private var tracker: StoredProjectTracker?

  var body: some View {
    Color.clear
      .onAppear {
        guard tracker == nil else { return }
        tracker = StoredProjectTracker(project: project, write: write)
      }
      // A change not yet written goes with the window, as one made while it closed did.
      .onDisappear {
        tracker?.stop()
        tracker = nil
      }
  }
}

/// `Project.stored`, worked out away from SwiftUI's updates and written at most every
/// `delay`: it reads every row of the window, and what it reads changes as the sessions
/// stream. A body reading it worked it out again on each of those changes, in every window.
@MainActor final class StoredProjectTracker {
  static let delay: Duration = .milliseconds(250)

  private let project: Project
  private let write: (StoredProject) -> Void
  private var written: StoredProject?
  private var pending: Task<Void, Never>?
  private var isStopped = false
  /// Every window's, for `flushAll`.
  private static var all: [ObjectIdentifier: StoredProjectTracker] = [:]

  init(project: Project, write: @escaping (StoredProject) -> Void) {
    self.project = project
    self.write = write
    follow()
    Self.all[ObjectIdentifier(self)] = self
  }

  /// Quitting writes what the delay still held, before the sessions stop.
  static func flushAll() {
    for tracker in all.values { tracker.flush() }
  }

  /// Works `stored` out, written if it changed, and asks to hear of the next change.
  private func follow() {
    guard !isStopped else { return }
    let stored = withObservationTracking {
      project.stored
    } onChange: { [weak self] in
      Task { @MainActor in self?.schedule() }
    }
    guard stored != written else { return }
    written = stored
    write(stored)
  }

  private func schedule() {
    guard pending == nil, !isStopped else { return }
    pending = Task { [weak self] in
      try? await Task.sleep(for: Self.delay)
      guard !Task.isCancelled else { return }
      self?.flush()
    }
  }

  /// What changed, written now rather than at the end of the delay.
  func flush() {
    guard pending != nil else { return }
    pending?.cancel()
    pending = nil
    follow()
  }

  func stop() {
    flush()
    isStopped = true
    pending?.cancel()
    pending = nil
    Self.all[ObjectIdentifier(self)] = nil
  }
}

/// Floats the window a view is in above other apps' windows, or puts it back among them.
/// Applied again once the view lands in a window, since a restored window has its level
/// asked for before it has one.
private struct WindowLevel: NSViewRepresentable {
  let floats: Bool

  func makeNSView(context: Context) -> LevelView { LevelView() }
  func updateNSView(_ view: LevelView, context: Context) { view.floats = floats }

  final class LevelView: NSView {
    /// Set on every update of the view: the level is only touched when it changes, since
    /// setting it orders the window again.
    var floats = false {
      didSet { if floats != oldValue { apply() } }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      apply()
    }

    private func apply() { window?.level = floats ? .floating : .normal }
  }
}

/// Windows opened as tabs of the frontmost project or picker window.
@MainActor enum WindowTabs {
  /// The scene's action, handed over when the menu is first built (`adoptAtLaunch`), or by
  /// the first window to appear: menus and rows open windows through it.
  static var openWindow: OpenWindowAction?

  /// Keeps the scene's action from the File menu, built at launch with no window open yet.
  /// The first one handed over stands. Returns nothing: called from a view's body.
  static func adoptAtLaunch(_ action: OpenWindowAction) {
    if openWindow == nil { openWindow = action }
  }
  /// The window the one being opened joins as a tab.
  private static weak var tabHost: NSWindow?
  /// The window `openWindow` built, handed over by `adopt`.
  private static weak var opened: NSWindow?
  /// `openWindow` is building one.
  private static var isOpening = false
  /// Every project and picker window, as each appeared (`adopt`): what a new tab may join,
  /// unlike Settings or the Skills window.
  private static let drakarWindows = NSHashTable<NSWindow>.weakObjects()
  /// A closed window can outlive its closing: nothing joins it any more.
  private static let closing = NotificationCenter.default.addObserver(
    forName: NSWindow.willCloseNotification, object: nil, queue: nil
  ) { note in
    let window = note.object as? NSWindow
    MainActor.assumeIsolated { drakarWindows.remove(window) }
  }
  /// The columns of each, for the tabs opened beside it.
  private static let columns = NSMapTable<NSWindow, WindowColumns>.weakToWeakObjects()

  /// While `open` makes a tab, the columns of the window it joins; nil otherwise.
  static var layoutToInherit: WindowLayout? {
    tabHost.flatMap { columns.object(forKey: $0)?.layout }
  }

  /// Where a window being opened goes.
  enum Placement {
    /// Among the tabs of its project's group, or of the frontmost window when there are no
    /// groups (`GroupWindows`).
    case tab
    /// A window of its own, as the person asked.
    case window
    /// One of the last quit's: `ReopenedWindows` puts it back where it was.
    case restored
    /// A window of its own, unless its project's group has one.
    case held
  }

  /// A window for `route`. A project already open comes forward instead: one window per
  /// folder, a runner's apart.
  static func open(_ route: WindowRoute, as placement: Placement) {
    if let window = OpenSessions.shared.window(for: route) {
      window.makeKeyAndOrderFront(nil)
      return
    }
    let front = host(among: NSApp.orderedWindows)
    let host: NSWindow? =
      switch placement {
      case .tab: GroupWindows.isOn ? groupHost(for: route, front: front) : front
      case .held: GroupWindows.isOn ? groupHost(for: route, front: nil) : nil
      case .window, .restored: nil
      }
    // A window back from the last quit opens the next as it arrives, inside `openWindow`.
    let outer = (tabHost, opened, isOpening)
    defer { (tabHost, opened, isOpening) = outer }
    // A group's first window opens where the one in front is, with its columns.
    (tabHost, opened, isOpening) = (host ?? (placement == .tab ? front : nil), nil, true)
    openWindow?(value: route)
    guard let window = opened else { return }
    // Joined only now: SwiftUI sizes the new window and cascades it from the key window
    // after its content is in it, still inside `openWindow`, and a window already in the
    // group takes the whole group to that size and place.
    if let host {
      join(window, to: host)
    } else if placement == .restored {
      ReopenedWindows.shared.keepApart(window)
    } else if GroupWindows.isOn {
      // macOS makes a tab of it by itself when the person set it to (Prefer tabs: Always).
      move(window, to: nil)
      if let beside = tabHost, !beside.styleMask.contains(.fullScreen) {
        window.setFrame(beside.frame, display: false)
      }
      window.makeKeyAndOrderFront(nil)
    }
  }

  /// With groups, the window `route`'s project joins: its group's, or `front` when it shows
  /// nothing but Home, or is to have another Home.
  private static func groupHost(for route: WindowRoute, front: NSWindow?) -> NSWindow? {
    guard let member = route.groupMember else { return front }
    let slot = ProjectGroupStore.shared.groups.slot(of: member)
    guard let front else {
      // Of no group: a window of its own, as without groups.
      return slot == .ungrouped ? nil : GroupWindows.host(for: slot)
    }
    return GroupWindows.host(for: slot) ?? (GroupWindows.isHome(front) ? front : nil)
  }

  /// Every project and Home window, the frontmost first, then those not on screen: a tab
  /// behind another, or one in the Dock.
  static var frontToBack: [NSWindow] {
    let ordered = NSApp.orderedWindows.filter { drakarWindows.contains($0) }
    let seen = Set(ordered.map(ObjectIdentifier.init))
    return ordered
      + drakarWindows.allObjects.filter { !seen.contains(ObjectIdentifier($0)) }
      .sorted { $0.windowNumber < $1.windowNumber }
  }

  /// A Drakar window appeared: when `open` is building it as a tab, it is the one to join.
  static func adopt(_ window: NSWindow, columns: WindowColumns? = nil) {
    _ = closing
    drakarWindows.add(window)
    if let columns { Self.columns.setObject(columns, forKey: window) }
    guard isOpening, tabHost !== window else { return }
    opened = window
    if let tabHost { window.setFrame(tabHost.frame, display: false) }
  }

  /// The window a new tab joins: the frontmost of `ordered` that is a project or picker
  /// window, even with Settings or the Skills window in front of it; nil when there is none.
  static func host(among ordered: [NSWindow]) -> NSWindow? {
    ordered.first { drakarWindows.contains($0) }
  }

  /// `windows` as Sort Project Tabs by Name leaves them: by `name` as Finder sorts names
  /// ("app 2" before "app 10", case and accents aside), the nameless ones (Home) last,
  /// windows of one name in their order.
  static func sortedByName(_ windows: [NSWindow], name: (NSWindow) -> String?) -> [NSWindow] {
    windows.enumerated().map { (offset: $0.offset, window: $0.element, name: name($0.element)) }
      .sorted { lhs, rhs in
        switch (lhs.name, rhs.name) {
        case (let l?, let r?):
          let order = l.localizedStandardCompare(r)
          return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
        case (.some, nil): return true
        case (nil, .some): return false
        case (nil, nil): return lhs.offset < rhs.offset
        }
      }.map(\.window)
  }

  /// The tab group of `window` with more than one tab, nil otherwise.
  static func tabGroup(of window: NSWindow?) -> NSWindowTabGroup? {
    guard let group = window?.tabGroup, group.windows.count > 1 else { return nil }
    return group
  }

  /// Window › Sort Project Tabs by Name: `window`'s tab group reordered once, by project
  /// folder name, Home tabs last. The tab shown stays shown.
  static func sortTabsByName(of window: NSWindow?) {
    guard let group = tabGroup(of: window), let shown = group.selectedWindow else { return }
    let names = Dictionary(
      OpenSessions.shared.projects.values.compactMap { project in
        project.workspace.window.map { (ObjectIdentifier($0), project.folder.lastPathComponent) }
      }, uniquingKeysWith: { first, _ in first })
    reorder(group, as: sortedByName(group.windows) { names[ObjectIdentifier($0)] })
    shown.makeKeyAndOrderFront(nil)
  }

  /// `group`'s tabs put in the order of `sorted`, its own windows; the tab shown stays shown.
  ///
  /// Every other tab is taken out and added back around it. `insertWindow` and
  /// `addTabbedWindow` on a window already in the group move it in `group.windows` only: the
  /// tab bar keeps its old order, so each tab opens another project's window, and the next
  /// tab added can throw in `NSTabBar` (seen 2026-12-15, macOS 27.2).
  static func reorder(_ group: NSWindowTabGroup, as sorted: [NSWindow]) {
    guard sorted != group.windows, let shown = group.selectedWindow,
      let place = sorted.firstIndex(of: shown)
    else { return }
    for window in sorted where window !== shown { group.removeWindow(window) }
    for window in sorted[..<place] { shown.addTabbedWindow(window, ordered: .below) }
    for window in sorted[(place + 1)...].reversed() {
      shown.addTabbedWindow(window, ordered: .above)
    }
    shown.tabGroup?.selectedWindow = shown
  }

  /// Moves `window`, with all it shows, out of its tab group and into `host`'s as its last
  /// tab, or to a window of its own when `host` is nil. The tab `host`'s group shows stays
  /// shown, and nothing is made key or brought forward: the caller says what comes next.
  static func move(_ window: NSWindow, to host: NSWindow?) {
    if let host, host === window || host.tabbedWindows?.contains(window) == true { return }
    tabGroup(of: window)?.removeWindow(window)
    guard let host else { return }
    window.setFrame(host.frame, display: false)
    (host.tabbedWindows?.last ?? host).addTabbedWindow(window, ordered: .above)
  }

  private static func join(_ window: NSWindow, to host: NSWindow) {
    if host.tabbedWindows?.contains(window) != true {
      // macOS may have made it a tab of the key window, which would take its frame too.
      tabGroup(of: window)?.removeWindow(window)
      // A tab group shows each tab at its own frame: a new window's default size would
      // resize the window the moment its tab is selected.
      window.setFrame(host.frame, display: false)
      host.addTabbedWindow(window, ordered: .above)
    }
    window.makeKeyAndOrderFront(nil)
  }
}

/// Hands over the window a view is in, once it is in one.
struct WindowReader: NSViewRepresentable {
  let found: (NSWindow) -> Void

  func makeNSView(context: Context) -> NSView { WindowView(found: found) }
  func updateNSView(_ view: NSView, context: Context) {}

  private final class WindowView: NSView {
    let found: (NSWindow) -> Void

    init(found: @escaping (NSWindow) -> Void) {
      self.found = found
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let window { found(window) }
    }
  }
}

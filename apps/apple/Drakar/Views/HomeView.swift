import DrakarKit
import SwiftUI
import UniformTypeIdentifiers

/// Home: the projects the person has opened, how busy each is, and folders with recent
/// sessions to open. Searching also finds sessions, across every account and folder.
struct HomeView: View {
  private enum Sort: String {
    case lastUsed
    case activeSessions
  }

  /// A session picked: `forking` when it is open in another process.
  let pick: (SessionSummary, Bool) -> Void
  /// A project entered, this Mac's or a runner's: this window becomes it, or its open window
  /// comes forward.
  let enter: (WindowRoute) -> Void

  @State private var query = ""
  @FocusState private var searchFocused: Bool
  /// The result Return opens, moved by the arrows and Tab; nil, or gone from the list, is
  /// the first one.
  @State private var highlightedID: String?
  @State private var choosingFolder = false
  @State private var showsAllSuggestions = false
  @AppStorage("home.projectSort") private var sort: Sort = .lastUsed
  @Environment(\.appearsActive) private var appearsActive
  /// The order rows were last sorted in: kept while the list is on screen, so a row never
  /// moves under the pointer when a session writes.
  @State private var order: [String] = []
  /// A session open in another process, waiting for the choice to fork it.
  @State private var openElsewhere: SessionSummary?
  /// What the session host holds, read again whenever the registry changes: a window
  /// handing its sessions over, or one ending, changes it.
  @State private var held: [HeldProcess] = []
  /// The runner set up, if any, and what its host holds.
  @State private var runner = RunnerSectionModel()
  /// The runner Settings › Runner keeps, read here only to know when one is set up.
  @AppStorage(RunnerSettings.key) private var runnerSettings: Data?

  private var monitor: SessionMonitor { .shared }
  private var list: ProjectList { .shared }
  private var counts: HomeCounts { .shared }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      // In a release, until the update question is answered, either way; then it is gone
      // for good. Never in a development build.
      UpdateConsentCard()
      if !monitor.isLoaded {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if isEmpty {
        ContentUnavailableView {
          Label("Open a folder to start", systemImage: "folder.badge.plus")
        } actions: {
          Button("Open Folder…") { choosingFolder = true }
        }
      } else {
        content
      }
    }
    .fileImporter(
      isPresented: $choosingFolder, allowedContentTypes: [.folder],
      allowsMultipleSelection: true
    ) { result in
      if case .success(let folders) = result { open(folders) }
    }
    .dropDestination(for: URL.self) { urls, _ in
      let folders = urls.filter(\.hasDirectoryPath)
      open(folders)
      return !folders.isEmpty
    }
    .onAppear {
      counts.show()
      resort()
    }
    .onDisappear { counts.hide() }
    .task(id: monitor.liveSessions) { held = await SessionHost.shared.heldIfRunning() }
    // Nothing tells the Mac what the runner's host holds as it changes: it is asked while home
    // is on screen, and only while a runner is set up.
    .task(id: runnerSettings) {
      await runner.refresh()
      while runnerSettings != nil, !Task.isCancelled {
        try? await Task.sleep(for: .seconds(3))
        await runner.refresh()
      }
    }
    .onChange(of: query) {
      highlightedID = nil
      resort()
    }
    .onChange(of: list.tracked.paths) { resort() }
    .onChange(of: monitor.isLoaded) { resort() }
    // The first count after launch, when the folders were not read yet at the first sort.
    .onChange(of: counts.hasFolders) { resort() }
    .onChange(of: sort) { resort() }
    .onChange(of: appearsActive) {
      guard appearsActive else { return }
      counts.refresh()
      resort()
    }
    .confirmationDialog(
      "This session is open in \(openElsewhere.map { monitor.host(of: $0) } ?? "")",
      isPresented: Binding(get: { openElsewhere != nil }, set: { if !$0 { openElsewhere = nil } }),
      presenting: openElsewhere
    ) { summary in
      Button("Fork a Copy") { pick(summary, true) }
        .accessibilityIdentifier("sessions.fork")
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text(
        "Two apps writing to one session would interleave its history. Drakar can continue a copy under a new id, leaving the original where it is."
      )
    }
  }

  /// Folders picked in the panel or dropped: each goes on the list, and a single one opens in
  /// this window, as File › Open Folder does. Several stay on home, none of them the obvious
  /// one to enter.
  private func open(_ folders: [URL]) {
    folders.forEach(list.track)
    if folders.count == 1, let folder = folders.first { enter(.project(folder)) }
  }

  private var header: some View {
    HStack(spacing: 12) {
      Image(systemName: "sailboat")
        .font(.title2)
        .foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 2) {
        Text("Projects").font(.title3.weight(.semibold))
          .fixedSize()
        // Beside the sidebar there may be no room for it: the field and the button keep theirs.
        ViewThatFits(in: .horizontal) {
          Text("Click a project to open it, or open any folder.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
          Color.clear.frame(width: 0, height: 0)
        }
      }
      .layoutPriority(-1)
      Spacer(minLength: 0)
      if !isEmpty { searchField }
      if !list.tracked.projects.isEmpty {
        Menu {
          Picker("Sort Projects", selection: $sort) {
            Text("Last Used").tag(Sort.lastUsed)
            Text("Active Sessions").tag(Sort.activeSessions)
          }
          .pickerStyle(.inline)
        } label: {
          Image(systemName: "arrow.up.arrow.down")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sort projects")
        .accessibilityLabel("Sort Projects")
        .accessibilityIdentifier("home.sortProjects")
      }
      Button("Open Folder…") { choosingFolder = true }
        .fixedSize()
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("home.openFolder")
    }
    .padding(16)
  }

  /// Nothing to list and nothing searched: the call to add a first project instead.
  private var isEmpty: Bool {
    list.tracked.projects.isEmpty && suggestions.isEmpty && query.isEmpty && runner.name == nil
  }

  /// Narrows projects, runner projects and recent folders by path, and lists the sessions
  /// whose title or folder match, across every account. ⌘F takes the keys. While it holds
  /// them, the first result is highlighted: ↓ or Tab and ↑ or ⇧Tab move the highlight, Return
  /// opens it, and Escape clears the field, then gives up the keys.
  private var searchField: some View {
    HStack(spacing: 4) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      TextField("Search projects and sessions", text: $query)
        .textFieldStyle(.plain)
        .focused($searchFocused)
        .onSubmit(openHighlighted)
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
        // ⇧Tab arrives as backtab.
        .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")]) { press in
          let back = press.modifiers.contains(.shift) || press.key == KeyEquivalent("\u{19}")
          return move(back ? -1 : 1)
        }
        .onExitCommand {
          if query.isEmpty { searchFocused = false } else { query = "" }
        }
        .accessibilityIdentifier("home.search")
      if !query.isEmpty {
        Button("Clear Search", systemImage: "xmark.circle.fill") {
          query = ""
          searchFocused = true
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("home.search.clear")
      }
    }
    .font(.callout)
    .padding(.horizontal, 6)
    .padding(.vertical, 5)
    .frame(minWidth: 120, maxWidth: 240)
    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    .help("Search projects and sessions (⌘F)")
    // ⌘F: no menu item claims it on home.
    .background {
      Button("Search") { searchFocused = true }
        .keyboardShortcut("f")
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
  }

  private var content: some View {
    // Once a pass, not once a row: the rows' closures run again whenever the list updates.
    let (stats, own, background, openFolders, missing) = (
      counts.stats, self.own, self.background, self.openFolders, counts.missing
    )
    let filteredSuggestions = self.filteredSuggestions
    let shownSuggestions =
      showsAllSuggestions ? filteredSuggestions : Array(filteredSuggestions.prefix(8))
    // Each walks every session read, so once a pass, and only while searching.
    let matchingSessions = query.isEmpty ? [] : Array(self.matchingSessions.prefix(100))
    let showsAccounts = query.isEmpty ? false : self.showsAccounts
    let projects = self.projects
    let highlighted =
      searchFocused
      ? Self.highlighted(
        highlightedID,
        in: Self.results(projects: projects, folders: shownSuggestions, sessions: matchingSessions))
      : nil
    return ScrollViewReader { proxy in
      resultList(
        projects: projects, stats: stats, own: own, background: background,
        openFolders: openFolders, missing: missing, filteredSuggestions: filteredSuggestions,
        shownSuggestions: shownSuggestions, matchingSessions: matchingSessions,
        showsAccounts: showsAccounts, highlighted: highlighted?.id
      )
      .onChange(of: highlightedID) {
        if let highlightedID { proxy.scrollTo(highlightedID) }
      }
    }
  }

  private func resultList(
    projects: [TrackedProjects.Entry], stats: [String: ProjectStats],
    own: [String: (waiting: Int, running: Int)], background: [String: Int],
    openFolders: Set<String>, missing: Set<String>, filteredSuggestions: [FolderSuggestion],
    shownSuggestions: [FolderSuggestion], matchingSessions: [SessionSummary],
    showsAccounts: Bool, highlighted: String?
  ) -> some View {
    List {
      if !projects.isEmpty {
        Section("Projects") {
          ForEach(projects) { entry in
            Button {
              enter(.project(entry.url))
            } label: {
              ProjectRow(
                entry: entry, stats: stats[entry.path] ?? ProjectStats(),
                own: own[entry.path] ?? (0, 0), background: background[entry.path] ?? 0,
                isOpen: openFolders.contains(entry.path),
                exists: !missing.contains(entry.path))
            }
            .buttonStyle(.plain)
            .contextMenu { menu(for: entry) }
            .listRowBackground(highlight(Result.project(entry).id, highlighted))
            .id(Result.project(entry).id)
            .accessibilityIdentifier("home.project.\(entry.path)")
          }
        }
      } else if !query.isEmpty {
        Text("No matching projects").foregroundStyle(.secondary)
      }
      RunnerSectionView(model: runner, query: query, enter: enter)
      if !shownSuggestions.isEmpty {
        Section("Recent Folders") {
          ForEach(shownSuggestions) { suggestion in
            SuggestionRow(suggestion: suggestion) {
              open([URL(filePath: suggestion.path, directoryHint: .isDirectory)])
            } hide: {
              list.hide(suggestion.path)
            }
            .listRowBackground(highlight(Result.folder(suggestion).id, highlighted))
            .id(Result.folder(suggestion).id)
          }
          if filteredSuggestions.count > 8 && !showsAllSuggestions {
            Button("Show All (\(filteredSuggestions.count))") { showsAllSuggestions = true }
              .buttonStyle(.link)
          }
        }
      }
      if !query.isEmpty {
        Section("Sessions") {
          if matchingSessions.isEmpty {
            Text("No matching sessions").foregroundStyle(.secondary)
          }
          ForEach(matchingSessions) { summary in
            PickerRow(
              summary: summary, showsAccount: showsAccounts,
              isOpenHere: OpenSessions.shared.locate(summary.sessionID) != nil
            )
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { resume(summary) }
            .contextMenu { menu(for: summary) }
            .accessibilityElement(children: .combine)
            .accessibilityAction { resume(summary) }
            .accessibilityAddTraits(.isButton)
            .listRowBackground(highlight(Result.session(summary).id, highlighted))
            .id(Result.session(summary).id)
            .accessibilityIdentifier("sessions.row.\(summary.sessionID)")
          }
        }
      }
    }
    .listStyle(.inset)
    .accessibilityIdentifier("home.list")
  }

  // MARK: Keys

  /// What the search field's keys move through, in the list's order. The runner's rows are
  /// left out: they are opened with the pointer.
  private enum Result: Identifiable {
    case project(TrackedProjects.Entry)
    case folder(FolderSuggestion)
    case session(SessionSummary)

    var id: String {
      switch self {
      case .project(let entry): "project:\(entry.path)"
      case .folder(let suggestion): "folder:\(suggestion.path)"
      case .session(let summary): "session:\(summary.sessionID)"
      }
    }
  }

  private static func results(
    projects: [TrackedProjects.Entry], folders: [FolderSuggestion], sessions: [SessionSummary]
  ) -> [Result] {
    projects.map(Result.project) + folders.map(Result.folder) + sessions.map(Result.session)
  }

  /// The one picked with the keys while it is still listed, else the first.
  private static func highlighted(_ id: String?, in results: [Result]) -> Result? {
    results.first { $0.id == id } ?? results.first
  }

  /// The results as the list shows them, read again at each key: the list may have changed
  /// since the last.
  private var results: [Result] {
    let folders = filteredSuggestions
    return Self.results(
      projects: projects, folders: showsAllSuggestions ? folders : Array(folders.prefix(8)),
      sessions: query.isEmpty ? [] : Array(matchingSessions.prefix(100)))
  }

  private func move(_ step: Int) -> KeyPress.Result {
    let ids = results.map(\.id)
    guard !ids.isEmpty else { return .ignored }
    let current = highlightedID.flatMap(ids.firstIndex(of:)) ?? 0
    highlightedID = ids[min(max(current + step, 0), ids.count - 1)]
    return .handled
  }

  private func openHighlighted() {
    switch Self.highlighted(highlightedID, in: results) {
    case .project(let entry): enter(.project(entry.url))
    case .folder(let suggestion):
      open([URL(filePath: suggestion.path, directoryHint: .isDirectory)])
    case .session(let summary): resume(summary)
    case nil: break
    }
  }

  @ViewBuilder private func highlight(_ id: String, _ highlighted: String?) -> some View {
    if id == highlighted {
      RoundedRectangle(cornerRadius: 6)
        .fill(Theme.accent.opacity(0.2))
        .padding(.horizontal, 6)
    }
  }

  // MARK: Projects

  /// Drakar's own sessions waiting and running, by tracked project: the registry leaves
  /// Drakar's children out, so these come from its windows.
  private var own: [String: (waiting: Int, running: Int)] {
    let owners = ProjectPath.Owners(list.tracked.paths)
    var counts: [String: (waiting: Int, running: Int)] = [:]
    // A runner's project is none of these, whatever its path.
    for project in OpenSessions.shared.projects.values where project.runner == nil {
      guard let owner = owners.owner(of: project.folder.path(percentEncoded: false)) else {
        continue
      }
      counts[owner, default: (0, 0)].waiting += project.waitingCount
      counts[owner, default: (0, 0)].running += project.runningCount
    }
    return counts
  }

  private var background: [String: Int] {
    BackgroundSessions.count(
      held: held, live: monitor.liveSessions, owners: ProjectPath.Owners(list.tracked.paths))
  }

  private var openFolders: Set<String> { Set(OpenSessions.shared.folders) }

  /// In the order last sorted; a project added since goes on top until the next sort.
  private var projects: [TrackedProjects.Entry] {
    let entries = list.tracked.projects.filter(matches)
    let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
    return entries.sorted { (rank[$0.path] ?? -1, $0.path) < (rank[$1.path] ?? -1, $1.path) }
  }

  private func matches(_ entry: TrackedProjects.Entry) -> Bool {
    query.isEmpty || entry.path.localizedCaseInsensitiveContains(query)
  }

  private func resort() {
    let stats = counts.stats
    let recent = list.tracked.ordered(by: stats).map(\.path)
    guard sort == .activeSessions else {
      order = recent
      return
    }

    let own = self.own
    func activeCount(_ path: String) -> Int {
      let registered = stats[path] ?? ProjectStats()
      let local = own[path] ?? (0, 0)
      return registered.running + registered.waiting + local.running + local.waiting
    }
    // The stable sort keeps the most recently used project first when counts tie.
    order = recent.sorted { activeCount($0) > activeCount($1) }
  }

  @ViewBuilder private func menu(for entry: TrackedProjects.Entry) -> some View {
    Button("Open") { enter(.project(entry.url)) }
    Button("Open in New Tab") { WindowTabs.open(.project(entry.url), asTab: true) }
    Button("Open in New Window") { WindowTabs.open(.project(entry.url), asTab: false) }
    Divider()
    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
    Button("Copy Path") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(entry.path, forType: .string)
    }
    Divider()
    Button("Remove from Projects") { list.remove(entry.path) }
  }

  // MARK: Suggestions

  private var suggestions: [FolderSuggestion] { counts.suggestions }

  private var filteredSuggestions: [FolderSuggestion] {
    suggestions.filter { query.isEmpty || $0.path.localizedCaseInsensitiveContains(query) }
  }

  // MARK: Sessions

  private var matchingSessions: [SessionSummary] {
    monitor.all.filter {
      $0.displayTitle.localizedCaseInsensitiveContains(query)
        || ($0.cwd?.localizedCaseInsensitiveContains(query) ?? false)
    }
  }

  private var showsAccounts: Bool { Set(monitor.all.map(\.account)).count > 1 }

  @ViewBuilder private func menu(for summary: SessionSummary) -> some View {
    Button("Resume") { resume(summary) }
    if summary.live != nil, OpenSessions.shared.locate(summary.sessionID) == nil {
      Button("Fork a Copy") { pick(summary, true) }
    }
    Divider()
    Button("Show Transcript in Finder") {
      NSWorkspace.shared.activateFileViewerSelecting([summary.file])
    }
  }

  /// In this window, unless it is open already: in another Drakar window, that window
  /// comes forward; anywhere else, the choice is a fork or nothing.
  private func resume(_ summary: SessionSummary) {
    if OpenSessions.shared.locate(summary.sessionID) != nil || summary.live == nil {
      pick(summary, false)
    } else {
      openElsewhere = summary
    }
  }
}

extension TrackedProjects.Entry {
  var url: URL { URL(filePath: path, directoryHint: .isDirectory) }
}

/// A tracked project: its name and path, what wants the person, how many sessions it
/// has, and when it was last worked in.
private struct ProjectRow: View {
  let entry: TrackedProjects.Entry
  let stats: ProjectStats
  let own: (waiting: Int, running: Int)
  /// Kept by the session host between turns, with no window showing them.
  let background: Int
  let isOpen: Bool
  let exists: Bool

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: exists ? "folder.fill" : "questionmark.folder")
        .foregroundStyle(exists ? Theme.accent : .secondary)
        .font(.title3)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(entry.url.lastPathComponent).fontWeight(.medium)
          if isOpen {
            Text("Open")
              .font(.caption2)
              .padding(.horizontal, 5)
              .background(.quaternary, in: Capsule())
              .help("Open in a window: clicking brings it forward")
          }
        }
        Text(exists ? ContentView.abbreviated(entry.url) : String(localized: "Folder not found"))
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      Spacer()
      HStack(spacing: 12) {
        HStack(spacing: 4) {
          if waiting > 0 {
            count(
              waiting, symbol: "hand.raised.fill", tint: .blue,
              help: "Waiting for you: \(waiting)")
          }
          if running > 0 {
            count(
              running, symbol: "arrow.triangle.2.circlepath", tint: .green,
              help: "Running: \(running)")
          }
          if background > 0 {
            count(
              background, symbol: "tray.fill", tint: .gray,
              help:
                "In the background, no window showing them: \(background). Open the project to bring them back."
            )
          }
        }
        Text(sessionCount(stats.sessionCount))
          .foregroundStyle(.secondary)
        if let date = stats.lastActivity {
          Text(date, format: .relative(presentation: .named))
            .foregroundStyle(.secondary)
            .frame(minWidth: 70, alignment: .trailing)
        }
      }
      .font(.callout.monospacedDigit())
    }
    .padding(.vertical, 4)
    .contentShape(Rectangle())
    .opacity(exists ? 1 : 0.55)
  }

  private var waiting: Int { stats.waiting + own.waiting }
  private var running: Int { stats.running + own.running }

  private func count(
    _ value: Int, symbol: String, tint: Color, help: LocalizedStringKey
  ) -> some View {
    HStack(spacing: 3) {
      Image(systemName: symbol).imageScale(.small)
      Text(value, format: .number)
    }
    .font(.caption.monospacedDigit().weight(.semibold))
    .foregroundStyle(.white)
    .padding(.horizontal, 6)
    .background(tint, in: Capsule())
    .help(help)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(help))
  }
}

/// A folder with recent sessions nobody tracks yet.
private struct SuggestionRow: View {
  let suggestion: FolderSuggestion
  let open: () -> Void
  let hide: () -> Void

  var body: some View {
    let url = URL(filePath: suggestion.path, directoryHint: .isDirectory)
    HStack(spacing: 10) {
      Image(systemName: "folder")
        .foregroundStyle(.secondary)
        .font(.title3)
      VStack(alignment: .leading, spacing: 2) {
        Text(url.lastPathComponent)
        Text(ContentView.abbreviated(url))
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      Spacer()
      Text(sessionCount(suggestion.sessionCount))
        .foregroundStyle(.secondary)
      Text(suggestion.lastActivity, format: .relative(presentation: .named))
        .foregroundStyle(.secondary)
        .frame(minWidth: 70, alignment: .trailing)
      Button("Open", action: open)
        .accessibilityIdentifier("home.suggestion.open.\(suggestion.path)")
      Button("Hide", systemImage: "xmark", action: hide)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("Stop suggesting this folder until a new session starts in it")
    }
    .font(.callout.monospacedDigit())
    .padding(.vertical, 2)
  }
}

private struct PickerRow: View {
  let summary: SessionSummary
  let showsAccount: Bool
  let isOpenHere: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(summary.displayTitle)
        .lineLimit(1)
        .foregroundStyle(summary.title == nil ? .secondary : .primary)
      HStack(spacing: 6) {
        if let cwd = summary.cwd {
          Label(URL(filePath: cwd).lastPathComponent, systemImage: "folder")
            .help(ContentView.abbreviated(URL(filePath: cwd)))
        } else {
          Label("Unknown folder", systemImage: "questionmark.folder")
        }
        Text(summary.modified, format: .relative(presentation: .named))
        if isOpenHere {
          Label("Open in Drakar", systemImage: "macwindow")
            .foregroundStyle(.blue)
        } else if summary.live != nil {
          Label("Live in \(SessionMonitor.shared.host(of: summary))", systemImage: "circle.fill")
            .foregroundStyle(.green)
        }
        if showsAccount {
          Text(summary.account.name)
            .padding(.horizontal, 5)
            .background(.quaternary, in: Capsule())
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
    .padding(.vertical, 3)
  }
}

/// "No sessions", "1 session", "12 sessions". There is no string catalog to carry a plural
/// rule, so the singular is spelled out.
private func sessionCount(_ count: Int) -> String {
  switch count {
  case 0: String(localized: "No sessions")
  case 1: String(localized: "1 session")
  default: String(localized: "\(count) sessions")
  }
}

import AppKit
import DrakarKit
import SupportKitSettings
import SwiftUI

/// The project's sessions over Branches, Changes, History and Files, with split sizes and
/// collapse state per window. Out of the window while it is a hidden tab (`RestingPane`), so
/// what must go on there, and what the menus read, is out here.
struct ProjectSidebar: View {
  let project: Project
  @SceneStorage("drakar.sessionsFraction") private var fraction = 0.38
  @SceneStorage("drakar.sessionsCollapsed") private var sessionsCollapsed = false
  @SceneStorage("drakar.branchesFraction") private var branchesFraction = 0.35
  @SceneStorage("drakar.branchesCollapsed") private var branchesCollapsed = true
  // The Changes pane's keys keep the names it had as the Git pane, so a window keeps its state.
  @SceneStorage("drakar.gitFraction") private var changesFraction = 0.45
  @SceneStorage("drakar.gitCollapsed") private var changesCollapsed = !ScreenshotMode.opensChanges
  @SceneStorage("drakar.historyFraction") private var historyFraction = 0.5
  @SceneStorage("drakar.historyCollapsed") private var historyCollapsed = true
  @SceneStorage("drakar.filesCollapsed") private var filesCollapsed = true
  @Preference(PreferenceKey.autoArchiveDays) private var autoArchiveDays = 0
  private var monitor: SessionMonitor { project.monitor }

  private var lowerCollapsed: Bool {
    branchesCollapsed && changesCollapsed && historyCollapsed && filesCollapsed
  }

  var body: some View {
    lists
      .focusedSceneValue(\.sessionsCollapsed, $sessionsCollapsed)
      .task(id: monitor.isLoaded ? autoArchiveDays : 0) {
        guard monitor.isLoaded, project.runner == nil, autoArchiveDays > 0 else { return }
        while !Task.isCancelled {
          project.autoArchiveEnded(afterDays: autoArchiveDays)
          do {
            try await Task.sleep(for: .seconds(300))
          } catch { return }
        }
      }
      // This Mac's transcripts under the path are none of a runner's folder's.
      .task {
        if project.runner == nil {
          await monitor.include(folder: project.folder.path(percentEncoded: false))
        }
      }
  }

  @ViewBuilder private var lists: some View {
    let pane = RestingPane { panes }.ignoresSafeArea()
    if project.runner != nil {
      pane
    } else {
      pane
        .focusedSceneValue(\.branchesCollapsed, $branchesCollapsed)
        .focusedSceneValue(\.changesCollapsed, $changesCollapsed)
        .focusedSceneValue(\.historyCollapsed, $historyCollapsed)
        .focusedSceneValue(\.filesCollapsed, $filesCollapsed)
    }
  }

  @ViewBuilder private var panes: some View {
    if project.runner != nil {
      // A runner's folder has no files here (remote sessions spec §4): its sessions alone.
      SessionListView(project: project, isCollapsed: $sessionsCollapsed)
    } else {
      VerticalSplit(
        fraction: $fraction, collapsesTop: sessionsCollapsed, collapsesBottom: lowerCollapsed
      ) {
        SessionListView(project: project, isCollapsed: $sessionsCollapsed)
      } bottom: {
        if lowerCollapsed {
          VStack(spacing: 0) {
            branches
            Divider()
            changesAndFiles
          }
        } else {
          VerticalSplit(
            fraction: $branchesFraction, collapsesTop: branchesCollapsed,
            collapsesBottom: changesCollapsed && historyCollapsed && filesCollapsed
          ) {
            branches
          } bottom: {
            changesAndFiles
          }
        }
      }
    }
  }

  private var branches: some View {
    BranchesPane(
      project: project, isCollapsed: $branchesCollapsed, changesCollapsed: $changesCollapsed)
  }

  @ViewBuilder private var changesAndFiles: some View {
    if changesCollapsed && historyCollapsed && filesCollapsed {
      VStack(spacing: 0) {
        ChangesPane(project: project, isCollapsed: $changesCollapsed)
        Divider()
        historyAndFiles
      }
    } else {
      VerticalSplit(
        fraction: $changesFraction, collapsesTop: changesCollapsed,
        collapsesBottom: historyCollapsed && filesCollapsed
      ) {
        ChangesPane(project: project, isCollapsed: $changesCollapsed)
      } bottom: {
        historyAndFiles
      }
    }
  }

  @ViewBuilder private var historyAndFiles: some View {
    if historyCollapsed && filesCollapsed {
      VStack(spacing: 0) {
        HistoryPane(project: project, isCollapsed: $historyCollapsed)
        Divider()
        FileTreeView(workspace: project.workspace, isCollapsed: $filesCollapsed)
      }
    } else {
      VerticalSplit(
        fraction: $historyFraction, collapsesTop: historyCollapsed, collapsesBottom: filesCollapsed
      ) {
        HistoryPane(project: project, isCollapsed: $historyCollapsed)
      } bottom: {
        FileTreeView(workspace: project.workspace, isCollapsed: $filesCollapsed)
      }
    }
  }
}

/// The project's sessions: those open in this window, those live elsewhere, and those ended.
/// Starred sessions lead Open, with the chosen sort applied within each group. Elsewhere
/// and Ended open in the preview tab. A skill running in each subfolder shows progress on top.
struct SessionListView: View {
  let project: Project
  @Binding var isCollapsed: Bool
  /// Read only to redraw the account badges when a pick or the Settings default changes.
  @Preference(PreferenceKey.accountForFolder) private var picks = ""
  @Preference(PreferenceKey.newSessionAccount) private var settingsAccount = ""
  /// The default agent, observed so the New Session button's labels follow Settings and the
  /// folder's toolbar pick.
  @Preference(PreferenceKey.defaultAgent) private var defaultAgentRaw = AgentKind.claude.rawValue
  @Preference(PreferenceKey.agentForFolder) private var agentPicks = ""
  private var defaultAgent: AgentKind {
    let _ = (defaultAgentRaw, agentPicks)
    return ClaudeChoice.agent(forNewSessionIn: project.folder)
  }
  /// The list keeps ↑ and ↓ while they move through its rows; a click hands the keys to the
  /// composer.
  @FocusState private var isFocused: Bool
  @FocusState private var searchFocused: Bool
  /// Files are over the header: dropped, they open a new session.
  @State private var expandedAgents: Set<UUID> = []
  @State private var isDropTargeted = false
  private var monitor: SessionMonitor { project.monitor }

  var body: some View {
    let _ = (picks, settingsAccount)
    // Once a redraw: the header and every section read from it. Folded, only the count.
    let lists = isCollapsed ? nil : project.sidebarLists
    VStack(spacing: 0) {
      header(waiting: lists?.waiting ?? project.waitingCount)
      if let lists {
        if project.showsSessionSearch { searchField }
        list(lists)
      }
    }
    // Find Session, or the header's button: the pane unfolds and the field takes the keys.
    .onChange(of: project.sessionSearchRequests) {
      isCollapsed = false
      // The field is drawn on the next pass.
      Task { @MainActor in searchFocused = true }
    }
    // Folded, the list can't take back the keys it had at the last quit: the composer does.
    .onAppear { if isCollapsed { _ = project.claimsRestoredSidebarFocus(shown: false) } }
  }

  private func header(waiting: Int) -> some View {
    PaneHeader(
      title: String(localized: "Sessions"), systemImage: "bubble.left.and.bubble.right",
      isCollapsed: $isCollapsed,
      help: isCollapsed
        ? String(localized: "Show sessions (⌥⌘1)") : String(localized: "Hide sessions (⌥⌘1)"),
      identifier: "sessions.header", isFirst: true
    ) {
      if waiting > 0 {
        Text(waiting, format: .number)
          .font(.caption.monospacedDigit())
          .foregroundStyle(.white)
          .padding(.horizontal, 5)
          .background(.blue, in: Capsule())
          .help("Wants you: \(waiting)")
          .accessibilityLabel("\(waiting) waiting for you")
          .accessibilityIdentifier("sessions.waiting")
      }
      Button("Search Sessions", systemImage: "magnifyingglass") {
        if project.showsSessionSearch, !isCollapsed {
          project.endSessionSearch()
        } else {
          project.beginSessionSearch()
        }
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .foregroundStyle(project.isSearchingSessions ? Color.accentColor : .secondary)
      .help(project.showsSessionSearch ? "Hide search (⌥⌘F)" : "Search sessions (⌥⌘F)")
      .accessibilityIdentifier("sessions.search.toggle")
      Menu {
        Picker("Sort Sessions", selection: Bindable(project).sessionOrder) {
          ForEach(SessionOrder.allCases) { order in
            Text(order.label).tag(order)
          }
        }
        .pickerStyle(.inline)
        Divider()
        Picker("After Replying", selection: Bindable(project).afterReply) {
          ForEach(AfterReply.allCases) { Text($0.label).tag($0) }
        }
      } label: {
        Image(systemName: "arrow.up.arrow.down")
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .help("Sort sessions: \(project.sessionOrder.label)")
      .accessibilityLabel("Sort Sessions")
      .accessibilityIdentifier("sessions.order")
      Button("New Session", systemImage: "plus") {
        // ⌥-click starts the agent that is not the default.
        let other = NSEvent.modifierFlags.contains(.option)
        project.newSession(agent: other ? defaultAgent.other : nil)
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .help(
        "New \(defaultAgent.name) session (⌘T); ⌥-click for \(defaultAgent.other.name) (⌃⌘N)"
      )
      .contextMenu {
        ForEach(AgentKind.allCases, id: \.self) { agent in
          Button("New \(agent.name) Session") { project.newSession(agent: agent) }
        }
      }
      .accessibilityIdentifier("sessions.new")
    }
    // The whole row, not the "+" alone: files dropped on it open a new session.
    .onDrop(
      of: AttachmentIntake.dropTypes,
      delegate: NewSessionDropDelegate(
        project: project, isTargeted: $isDropTargeted)
    )
    .overlay { NewSessionDropHighlight(isTargeted: isDropTargeted).padding(.vertical, 2) }
  }

  /// The search field under the header: the list narrows as the person types. ↑ and ↓ move
  /// through the rows that match with the keys kept here, Return opens the selected match (else
  /// the first), and Escape clears the field, then hides it.
  private var searchField: some View {
    HStack(spacing: 4) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      TextField("Search", text: Bindable(project).sessionSearch)
        .textFieldStyle(.plain)
        .focused($searchFocused)
        .onSubmit { project.stepSidebar(0) }
        .onKeyPress(.downArrow) { project.stepSidebar(1) ? .handled : .ignored }
        .onKeyPress(.upArrow) { project.stepSidebar(-1) ? .handled : .ignored }
        .onExitCommand {
          if project.sessionSearch.isEmpty {
            project.endSessionSearch()
            isFocused = true
          } else {
            project.sessionSearch = ""
          }
        }
        .accessibilityIdentifier("sessions.search")
      // Older prompts are still being read: more rows may join the list.
      if project.isSearchingPromptHistory {
        ProgressView()
          .controlSize(.mini)
          .help("Searching every prompt…")
          .accessibilityLabel("Searching every prompt")
          .accessibilityIdentifier("sessions.search.progress")
      }
      if !project.sessionSearch.isEmpty {
        Button("Clear Search", systemImage: "xmark.circle.fill") {
          project.sessionSearch = ""
          searchFocused = true
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("sessions.search.clear")
      }
    }
    .font(.callout)
    .padding(.horizontal, 6)
    .padding(.vertical, 4)
    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
  }

  /// A section's fold, held open while a search lists its matches.
  private func expansion(_ key: ReferenceWritableKeyPath<Project, Bool>) -> Binding<Bool> {
    project.isSearchingSessions
      ? .constant(true)
      : Binding(get: { project[keyPath: key] }, set: { project[keyPath: key] = $0 })
  }

  private func list(_ lists: Project.SidebarLists) -> some View {
    let held = project.shownHeld
    let groups = lists.groups
    // Once a pass, not once a marked row: each row's menu asks whether it is one of several.
    let markedRows = project.markedSummaryRows
    return List {
      if !project.fanOuts.isEmpty || !held.isEmpty {
        Section(isExpanded: expansion(\.showsHeld)) {
          ForEach(project.fanOuts) { batch in
            FanOutBanner(batch: batch) { project.cancelFanOut(batch) }
          }
          ForEach(held) { item in
            OpenSessionRow(
              item: item,
              windowAccount: project.runner == nil
                ? AccountStore.shared.windowAccount(for: project.folder)
                : nil,
              subfolder: ProjectPath.child(
                of: item.session.folder.path(percentEncoded: false),
                below: project.folder.path(percentEncoded: false)),
              parent: project.parent(of: item)
            )
            .pressableRow(
              isSelected: item.id == project.selectedID,
              isMarked: project.marked.contains(item.id)
            ) {
              let click = SessionTabStrip.click(NSEvent.modifierFlags)
              project.click(item, click)
            }
            .contextMenu { SessionMenu(item: item, project: project) }
            .accessibilityIdentifier("sessions.attached.\(item.sessionID ?? item.id.uuidString)")
            SidebarAgents(project: project, item: item, expanded: $expandedAgents)

          }
        } header: {
          // The sessions open in this window, as against those running elsewhere or ended.
          Text(project.heldShown ? "Open" : "Open (\(held.count))")
            .padding(.top, 6)
        }
      }
      if !groups.elsewhere.isEmpty {
        Section("Elsewhere") {
          ForEach(groups.elsewhere) { summary in
            SummaryRow(
              summary: summary, host: monitor.host(of: summary),
              urgency: project.urgency(of: summary), monitor: monitor
            )
            .pressableRow(isSelected: project.isWatched(summary)) {
              open(summary) { project.openElsewhere(summary) }
            }
            .contextMenu { menu(for: summary, ended: false) }
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("sessions.elsewhere.\(summary.sessionID)")
          }
        }
      }
      if !groups.ended.isEmpty {
        Section(isExpanded: expansion(\.showsEnded)) {
          ForEach(project.listedEnded(groups)) { summary in
            endedRow(summary, in: .ended, markedRows: markedRows)
          }
          if groups.ended.count > 20, !project.showsAllEnded, !project.isSearchingSessions {
            Button("Show All \(groups.ended.count)") { project.showsAllEnded = true }
              .buttonStyle(.link)
          }
        } header: {
          EndedHeader(project: project, ended: groups.ended)
        }
      }
      let archived = lists.archived
      if !archived.isEmpty {
        Section(isExpanded: expansion(\.showsArchived)) {
          ForEach(archived) { summary in endedRow(summary, in: .archived, markedRows: markedRows) }
        } header: {
          Text("Archived (\(archived.count))")
        }
      }
      if project.isSearchingSessions, held.isEmpty, groups.elsewhere.isEmpty,
        groups.ended.isEmpty, archived.isEmpty
      {
        Group {
          // Older prompts may still hold a match.
          if project.isSearchingPromptHistory {
            Text("Searching prompts for “\(project.sessionSearch)”…")
          } else {
            Text("No sessions match “\(project.sessionSearch)”")
          }
        }
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("sessions.search.empty")
      }
    }
    .listStyle(.sidebar)
    // A row that moves slides to its place, where the eye can follow it.
    .animation(.snappy, value: held.map(\.id))
    .animation(.snappy, value: groups.elsewhere.map(\.sessionID))
    .focusable()
    .focused($isFocused)
    .focusEffectDisabled()
    // The list had the keys at the last quit: it takes them back.
    .onAppear { if project.claimsRestoredSidebarFocus(shown: true) { isFocused = true } }
    .onChange(of: isFocused) { _, focused in
      if focused { project.workspace.sidebarTookKeys() }
    }
    .onKeyPress(.downArrow) { project.stepSidebar(1) ? .handled : .ignored }
    .onKeyPress(.upArrow) { project.stepSidebar(-1) ? .handled : .ignored }
    // Escape takes the marks off, else ends the search.
    .onKeyPress(.escape) {
      if project.hasMarks {
        project.clearMarks()
      } else if project.showsSessionSearch {
        project.endSessionSearch()
      } else {
        return .ignored
      }
      return .handled
    }
    // ⌘⌫ archives the marked rows of Ended, else the one in the preview; never unarchives.
    // ⌫ arrives as U+007F, which `.delete` (U+0008) may not match.
    .onKeyPress(keys: [.delete, KeyEquivalent("\u{7F}")]) { press in
      guard press.modifiers.subtracting(.capsLock) == .command else { return .ignored }
      return project.archiveFromKeyboard() ? .handled : .ignored
    }
    .onKeyPress(characters: ["a"]) { press in
      guard press.modifiers == .command else { return .ignored }
      project.markAll()
      return .handled
    }
    .accessibilityIdentifier("sessions")
  }

  /// A row of Ended or Archived: a click opens it in the preview, ⌘- and ⇧-clicks mark it.
  private func endedRow(
    _ summary: SessionSummary, in section: Project.SummarySection, markedRows: [SessionSummary]
  ) -> some View {
    let archived = section == .archived
    return SummaryRow(summary: summary, host: nil, urgency: nil, monitor: monitor)
      .pressableRow(
        isSelected: project.isWatched(summary),
        isMarked: project.isMarked(summary, in: section)
      ) {
        let click = SessionTabStrip.click(NSEvent.modifierFlags)
        project.click(summary, in: section, click)
        if click == .plain { open(summary) { project.openEnded(summary) } }
      }
      .contextMenu {
        if project.isMarked(summary, in: section), markedRows.count >= 2 {
          markedMenu(markedRows, archived: archived)
        } else {
          menu(for: summary, ended: true, archived: archived)
        }
      }
      .accessibilityAddTraits(.isButton)
      .accessibilityIdentifier("sessions.\(archived ? "archived" : "ended").\(summary.sessionID)")
  }

  /// What a right-click on one of several marked rows of Ended or Archived does to them all.
  @ViewBuilder private func markedMenu(_ rows: [SessionSummary], archived: Bool) -> some View {
    if archived {
      Button("Unarchive \(rows.count) Sessions") { project.archiveMarked() }
    } else {
      Button("Archive \(rows.count) Sessions") { project.archiveMarked() }
        .keyboardShortcut(.delete, modifiers: .command)
    }
    Button("Unmark All") { project.clearMarks() }
    Divider()
    Button("Copy \(rows.count) Session IDs") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(
        rows.map(\.sessionID).joined(separator: "\n"), forType: .string)
    }
  }

  /// A row opened in the window's preview tab; the second click of a double click keeps it
  /// there as a tab of the window's own, as a double click on the preview tab does.
  private func open(_ summary: SessionSummary, with action: () -> Void) {
    action()
    guard (NSApp.currentEvent?.clickCount ?? 1) >= 2,
      let item = project.session(withID: summary.sessionID), item.isWatching
    else { return }
    project.promote(item)
  }

  /// An elsewhere row running in another process cannot move; the menu says where it runs.
  @ViewBuilder private func moveMenu(for summary: SessionSummary, host: String?) -> some View {
    let others = SessionMoves.destinations(from: summary.account)
    if !others.isEmpty {
      Menu("Move to") {
        ForEach(others, id: \.key) { account in
          Button(AccountStore.shared.profile(for: account).name) {
            SessionMoves.moveOne(SessionMoves.candidate(for: summary), to: account)
          }
          .disabled(host != nil)
        }
        if let host {
          Text("Running in \(host)")
        }
      }
    }
  }

  /// A row of Elsewhere or Ended. Resuming one live elsewhere would interleave two writers:
  /// it forks, or moves here once the app running it has been told to let it go.
  @ViewBuilder private func menu(
    for summary: SessionSummary, ended: Bool, archived: Bool = false
  ) -> some View {
    let showable = !ended && ShowInVSCode.canShow(summary)
    let dismissable = !ended && [.question, .offer].contains(project.urgency(of: summary))
    if showable {
      Button("Show in VS Code") { ShowInVSCode.show(summary) }
    }
    if dismissable {
      Button("Dismiss") { project.dismissAsk(summary) }
    }
    if showable || dismissable {
      Divider()
    }
    if ended, let target = ResumeTarget(summary) {
      Button("Resume in This Window") { project.attach(target) }
    }
    if !ended, summary.live != nil {
      Button("Move to This Window…") { MoveHere.confirm(summary, into: project) }
        .disabled(!Project.canMoveHere(summary))
    }
    if let target = ResumeTarget(summary, forking: true) {
      Button("Fork a Copy") { project.attach(target) }
    }
    if let watched = project.session(withID: summary.sessionID), watched.isWatching {
      Button("Close") { project.remove(watched) }
    }
    if ended {
      if archived {
        Button("Unarchive") { monitor.setArchived([summary], to: false) }
      } else {
        Button("Archive") { monitor.setArchived([summary], to: true) }
      }
    }
    if summary.agentKind.features.moves {
      moveMenu(for: summary, host: ended ? nil : monitor.host(of: summary))
    }
    Divider()
    copyIDButton(summary.sessionID)
    Button(
      summary.agentKind == .grok ? "Show Session Folder in Finder" : "Show Transcript in Finder"
    ) {
      let file =
        summary.agentKind == .grok ? summary.file.deletingLastPathComponent() : summary.file
      NSWorkspace.shared.activateFileViewerSelecting([file])
    }
  }

  private func copyIDButton(_ sessionID: String) -> some View {
    Button("Copy Session ID") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(sessionID, forType: .string)
    }
  }
}

/// One session open in this window: its state, title, agent glyph (for non-Claude agents),
/// detail line, and context gauge. Reads only `session.status` so streaming tokens never
/// redraw the sidebar.
struct OpenSessionRow: View {
  let item: ProjectSession
  /// The account new sessions in this window start under; none in a runner's window.
  let windowAccount: ClaudeAccount?
  /// The project's subfolder it runs in, when not the project's own.
  var subfolder: String? = nil
  /// The session that set it going, a reviewer's origin or the one whose
  /// `drakar_start_session` call started it, marked as its tab marks it.
  var parent: SessionParent? = nil

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 7) {
      StateDot(state: state)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 4) {
          if let parent {
            Image(systemName: "arrow.turn.down.right")
              .font(.system(size: 9, weight: .semibold))
              .foregroundStyle(.tertiary)
              .help(parent.line)
              .accessibilityLabel(parent.line)
              .accessibilityIdentifier("sessions.parent")
          }
          SidebarProviderIcon(agent: item.session.agent, isStarred: item.isStarred)
          Text(item.displayTitle)
            .lineLimit(1)
            .fontWeight(item.isUnread ? .semibold : .regular)
          if item.isUnread {
            Circle().fill(.blue).frame(width: 5, height: 5).accessibilityLabel("Unread")
          }
          if let other = otherAccount {
            Text(AccountStore.shared.profile(for: other).name)
              .font(.caption2)
              .padding(.horizontal, 5)
              .padding(.vertical, 1)
              .background(Capsule().fill(.quaternary))
              .help("Runs under the account in \(ContentView.abbreviated(other.directory))")
          }
        }
        detail.font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer(minLength: 4)
      if let gauge = item.gauge(
        accountModel: item.session.resuming.flatMap {
          SessionMonitor.shared.accountModel(for: $0.account)
        })
      {
        ContextGaugeView(gauge: gauge)
      }
    }
    .accessibilityElement(children: .combine)
  }

  private var state: RowState { RowState(item) }

  /// The session's account when it is not the window's. None for a runner's: every one there
  /// runs under the runner shell's own (Ruling 11).
  private var otherAccount: ClaudeAccount? {
    guard item.session.features.showsAccount, !item.session.isOnRunner,
      let account = item.session.effectiveAccount, account.key != windowAccount?.key
    else { return nil }
    return account
  }

  @ViewBuilder private var detail: some View {
    let (before, after) = (detailBeforeAge, detailAfterAge)
    if let when = item.lastActivity {
      AgeText(date: when) { (before + [$0] + after).joined(separator: " · ") }
    } else if !before.isEmpty || !after.isEmpty {
      Text((before + after).joined(separator: " · "))
    }
  }

  private var detailBeforeAge: [String] {
    var parts: [String] = []
    if let lead = item.wants ?? item.limitLine ?? item.stopReason { parts.append(lead) }
    // After what it wants, which matters more when the line is cut.
    if let name = parent?.name { parts.append("↳ \(name)") }
    return parts
  }

  private var detailAfterAge: [String] {
    var parts: [String] = []
    if let subfolder { parts.append(subfolder) }
    if let worktreeName { parts.append(worktreeName) }
    if let cost = item.session.status.costUSD {
      let amount = cost.formatted(.currency(code: "USD").precision(.fractionLength(2)))
      let billing = Billing(apiKeySource: item.session.status.session?.apiKeySource)
      parts.append(billing == .subscription ? "≈ \(amount)" : amount)
    }
    return parts
  }

  /// The worktree's folder name, for a session running below the project root.
  private var worktreeName: String? {
    let path = item.session.folder.path(percentEncoded: false)
    guard let range = path.range(of: "/.claude/worktrees/") else { return nil }
    return String(path[range.upperBound...].prefix { $0 != "/" })
  }
}

/// A skill running in each subfolder: how far it has got, and Cancel for those still waiting.
private struct FanOutBanner: View {
  let batch: FanOutBatch
  let cancel: () -> Void

  var body: some View {
    HStack {
      Text("/\(batch.skillName) · \(batch.queue.summary)")
        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
      Spacer()
      if batch.queue.count(.waiting) > 0 {
        Button("Cancel", action: cancel).buttonStyle(.link).font(.caption)
      }
    }
    .accessibilityIdentifier("sessions.fanout.\(batch.skillName)")
  }
}

/// Ended's header, with an archive menu shown while the pointer is over it: the rows older
/// than a day, older than a week, or all of them. Its own view, so the hover redraws the
/// header alone and not the session list. `ended` is the list's own rows (those matching
/// the search while searching), so the counts cost a date comparison per row.
private struct EndedHeader: View {
  let project: Project
  let ended: [SessionSummary]
  @State private var isHovered = false

  private var count: Int { ended.count }

  private static let ages: [(title: String, age: TimeInterval)] = [
    (String(localized: "Older Than 24 Hours"), 24 * 3600),
    (String(localized: "Older Than a Week"), 7 * 24 * 3600),
  ]

  var body: some View {
    HStack {
      Text("Ended (\(count))")
      Spacer()
      Menu {
        menuItems
      } label: {
        Label("Archive", systemImage: "archivebox")
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .labelStyle(.iconOnly)
      .fixedSize()
      .foregroundStyle(.secondary)
      .help(
        project.isSearchingSessions ? "Archive matching ended sessions" : "Archive ended sessions"
      )
      .opacity(isHovered ? 1 : 0)
      .accessibilityIdentifier("sessions.ended.archive")
    }
    // The whole header's width, so the pointer anywhere on it shows the button.
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .contextMenu { menuItems }
  }

  @ViewBuilder private var menuItems: some View {
    let now = Date.now
    ForEach(Self.ages, id: \.age) { choice in
      let rows = Project.ended(ended, olderThan: choice.age, now: now)
      Button("\(choice.title) (\(rows.count))") { project.archiveEnded(rows) }
        .disabled(rows.isEmpty)
    }
    Divider()
    Button(project.isSearchingSessions ? "All \(count) Matching" : "All \(count)") {
      project.archiveAllEnded()
    }
  }
}

/// A session this window does not hold: live elsewhere, or ended.
struct SummaryRow: View {
  let summary: SessionSummary
  /// Where it is live, or nil for an ended one.
  let host: String?
  /// How much it wants the person, from outside Drakar; nil for an ended one.
  let urgency: Urgency?
  let monitor: SessionMonitor

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 7) {
      if host != nil {
        StateDot(state: state)
      }
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 4) {
          SidebarProviderIcon(agent: summary.agentKind)
          Text(summary.displayTitle).lineLimit(1)
        }
        detail.font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer(minLength: 4)
      if let gauge {
        ContextGaugeView(gauge: gauge)
      }
    }
    .accessibilityElement(children: .combine)
  }

  private var state: RowState {
    guard host != nil else { return .idle }
    return RowState(elsewhere: summary, urgency: urgency)
  }

  private var detail: some View {
    let wants =
      OpenSessions.shared.locate(summary.sessionID)?.1.wants
      ?? urgency?.wants(of: summary) ?? summary.live?.waitingFor
    let after = detailAfterAge
    return AgeText(date: summary.live?.updatedAt ?? summary.modified) {
      ([wants, $0].compactMap(\.self) + after).joined(separator: " · ")
    }
  }

  private var detailAfterAge: [String] {
    var parts: [String] = []
    if let host { parts.append(host) }
    if summary.live.map({ IDEBridge.shared.connectedPIDs.contains($0.pid) }) == true {
      parts.append(String(localized: "connected"))
    }
    return parts
  }

  private var gauge: ContextGauge? {
    ContextGauge.make(
      usage: summary.context?.usage, reportedLimit: nil, initModelID: nil,
      attachmentModelID: summary.modelID,
      accountModelID: monitor.accountModel(for: summary.account),
      messageModelID: summary.context?.modelID)
  }
}

private struct SidebarProviderIcon: View {
  let agent: AgentKind
  var isStarred = false
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let label = isStarred ? String(localized: "\(agent.name), starred") : agent.name
    AgentIcon(agent: agent)
      .font(.caption)
      .overlay(alignment: .bottomTrailing) {
        if isStarred {
          Image(systemName: "star.fill")
            .font(.system(size: 8, weight: .bold))
            .background(Circle().fill(.background).padding(-1))
            .offset(x: 2, y: 1)
        }
      }
      .foregroundStyle(
        isStarred ? Theme.agentColor(agent, dark: colorScheme == .dark).color : Color.secondary
      )
      .help(label)
      .accessibilityLabel(label)
      .accessibilityIdentifier("sessions.agent.\(agent.rawValue)")
  }
}

/// A row's state, in Claude Code's words and Armada's colours.
enum RowState {
  case working, runningTool, waiting, choosing, asked, offered, idle, notStarted, stopped, ended,
    elsewhere
  /// No turn running, but a task the session started runs in the background: its report
  /// starts the next turn on its own.
  case background
  /// No turn running: a usage limit refused its last request, until it resets.
  case limited

  /// What a session that wants the person shows.
  init(_ urgency: Urgency) {
    self =
      switch urgency {
      case .permission: .waiting
      case .choice: .choosing
      case .question: .asked
      case .offer: .offered
      }
  }

  /// What an attached session is doing.
  init(_ item: ProjectSession) {
    let session = item.session
    if let urgency = item.urgency {
      self.init(urgency)
    } else if session.status.isRunning {
      self = .working
    } else if item.usageLimit != nil {
      self = .limited
    } else if !session.status.backgroundWork.isEmpty {
      self = .background
    } else if item.hasStopped {
      self = .stopped
    } else if session.isReadOnly {
      self = .elsewhere
    } else if session.isProcessRunning {
      self = .idle
    } else if case .exited = session.phase {
      self = .ended
    } else {
      self = .notStarted
    }
  }

  /// What a session live elsewhere is doing, `urgency` being how much it wants the person.
  init(elsewhere summary: SessionSummary, urgency: Urgency?) {
    // Another window's own child has no registry entry: its row knows.
    if let (_, item) = OpenSessions.shared.locate(summary.sessionID) {
      let state = RowState(item)
      self = state == .elsewhere ? .idle : state
    } else if let urgency {
      self.init(urgency)
    } else {
      self =
        switch summary.live?.status {
        case "busy": summary.awaitsToolResult ? .runningTool : .working
        case "waiting": .waiting
        default: .idle
        }
    }
  }

  /// How much a row in this state needs the person, most first: Needs Me First's levels.
  var need: Int {
    switch self {
    case .waiting: 0
    case .choosing: 1
    case .asked: 2
    case .offered: 3
    case .idle: 4
    case .stopped, .limited: 5
    case .working, .runningTool, .background: 6
    case .notStarted, .ended, .elsewhere: 7
    }
  }

  var label: String {
    switch self {
    case .working: String(localized: "Working")
    case .runningTool: String(localized: "Probably running a tool")
    case .background: String(localized: "Waiting on a background task")
    case .limited: String(localized: "Usage limit reached")
    case .waiting: String(localized: "Waiting for you")
    case .choosing: String(localized: "Asks you to choose")
    case .asked: String(localized: "Asked you")
    case .offered: String(localized: "Offered")
    case .idle: String(localized: "Idle")
    case .notStarted: String(localized: "Not started")
    case .stopped: String(localized: "Stopped")
    case .ended: String(localized: "Stopped")
    case .elsewhere: String(localized: "Open elsewhere")
    }
  }

  var tint: Color {
    switch self {
    case .working, .background: .green
    case .runningTool: .orange
    case .waiting, .choosing, .asked: .blue
    case .stopped: .red
    case .limited: .orange
    case .offered, .idle, .notStarted, .ended, .elsewhere: .secondary
    }
  }
}

/// A row's state as a dot: filled, or a ring for what a finished turn asked or a task in the
/// background, so that a blocked tool and a question, a turn and its wait, read apart at a
/// glance. Same size either way.
struct StateDot: View {
  let state: RowState

  var body: some View {
    Group {
      if state == .asked || state == .offered || state == .background || state == .limited {
        Circle().strokeBorder(state.tint, lineWidth: 1.5)
      } else {
        Circle().fill(state.tint)
      }
    }
    .frame(width: 7, height: 7)
    .help(state.label)
  }
}

/// Only expanded groups observe the full transcript. The disclosure follows the same
/// lightweight status as the agent map pill.
private struct SidebarAgents: View {
  let project: Project
  let item: ProjectSession
  @Binding var expanded: Set<UUID>
  @State private var showsFinished = false

  var body: some View {
    // What is over stays in the agent map: here it would be rows nothing opens.
    let children = project.children(of: item).current
    let summary = item.session.status.agents.adding(children)
    if summary.hasAgents {
      let isOpen = expanded.contains(item.id)
      Button {
        if isOpen { expanded.remove(item.id) } else { expanded.insert(item.id) }
      } label: {
        HStack(spacing: 5) {
          Image(systemName: isOpen ? "chevron.down" : "chevron.right")
            .frame(width: 10)
          Circle().fill(summary.state.tint).frame(width: 6, height: 6)
          Text(summary.total == 1 ? "1 agent" : "\(summary.total) agents")
          if summary.working > 0 { Text("· \(summary.working) active") }
          if summary.state == .waiting {
            Image(systemName: "hand.raised.fill").foregroundStyle(.blue)
              .accessibilityLabel("Waiting for you")
          }
          if summary.hasFailure {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
              .accessibilityLabel("Agent failed")
          }
        }
        .font(.caption).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .padding(.leading, 14)
      .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
      .accessibilityIdentifier("sessions.agents.\(item.id)")
      if isOpen {
        // Hidden tabs pause displayedTranscript while their sidebar rows stay visible.
        let map = item.session.transcript.agentMap
        agentRows(map, map.currentAgents)
        let actions = project.childActions(of: item)
        ForEach(children) { child in
          entry(
            child.title, provider: child.agent, status: child.agentStatus,
            details: child.detailLines
          ) {
            actions.open(child)
          }
          .disabled(!actions.canOpen(child))
        }
        let finished = map.finishedAgents
        if finished.count > AgentMapPanel.finishedShown {
          FoldedRowsHeader(
            title: String(localized: "\(finished.count) agents finished"),
            isExpanded: $showsFinished
          )
          .padding(.leading, 29)
          if showsFinished { agentRows(map, finished) }
        } else {
          agentRows(map, finished)
        }
      }
    }
  }

  private func agentRows(_ map: AgentMap, _ agents: [AgentMap.Agent]) -> some View {
    ForEach(map.rows(agents, depth: 1), id: \.agent.id) { row in
      let agent = row.agent
      let title = agent.task.description ?? String(localized: "Agent")
      entry(title, provider: item.session.agent, status: agent.agentStatus, depth: row.depth) {
        if let file = item.session.tasks.resolvedTranscriptFile() {
          project.workspace.openSubagent(
            .init(
              toolUseID: agent.callID, agentID: agent.task.taskID, title: title,
              transcriptFile: file, folder: item.session.folder))
        } else {
          project.click(item, .plain)
          item.reveal(call: agent.callID)
        }
      }
    }
  }

  private func entry(
    _ title: String, provider: AgentKind?, status: (tint: Color, label: String), depth: Int = 1,
    details: [String] = [], open: @escaping () -> Void
  ) -> some View {
    Button(action: open) {
      HStack(spacing: 6) {
        Circle().fill(status.tint).frame(width: 6, height: 6)
        if let provider { SidebarProviderIcon(agent: provider) }
        Text(title).lineLimit(1)
      }
      .font(.caption)
      .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.leading, 29 + CGFloat(min(depth - 1, 4)) * 10)
    .accessibilityValue(status.label)
    .help((["\(title) · \(status.label)"] + details).joined(separator: "\n"))
  }
}

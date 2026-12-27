import AppKit
import DrakarKit
import SwiftUI

/// The work going on in the project's repository, whichever agent does it: each worktree
/// (the main checkout first) with its branch, how far it is from the base branch, its changed
/// files and the sessions running in it, then the branches with commits of their own that no
/// worktree has checked out. A worktree picked here is what the Changes pane shows.
struct BranchesPane: View {
  let project: Project
  @Binding var isCollapsed: Bool
  /// Unfolded when a worktree is picked, so that the pick shows.
  @Binding var changesCollapsed: Bool
  @State private var removal: Removal?
  @State private var failure: String?
  /// Worktrees being removed: a big one takes a while.
  @State private var removing: Set<String> = []

  private var workspace: Workspace { project.workspace }

  private struct RefreshID: Equatable {
    let folder: URL
    let isCollapsed: Bool
  }

  /// A removal waiting on the person's go-ahead.
  private struct Removal: Identifiable {
    let worktree: GitBranches.Worktree
    let branches: GitBranches
    let deletesBranch: Bool
    var id: String { worktree.id + (deletesBranch ? "+branch" : "") }
  }

  var body: some View {
    VStack(spacing: 0) {
      PaneHeader(
        title: String(localized: "Branches"),
        systemImage: "arrow.triangle.branch",
        isCollapsed: $isCollapsed,
        help: isCollapsed
          ? String(localized: "Show Branches (⌥⌘2)") : String(localized: "Hide Branches (⌥⌘2)"),
        identifier: "branches.header"
      ) {
        if isCollapsed, case .repository(let branches) = workspace.branches, branches.ongoing > 0 {
          Text(branches.ongoing, format: .number)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .background(Capsule().fill(.quaternary))
            .fixedSize()
            .help("Linked worktrees and unmerged branches")
            .accessibilityLabel("Linked worktrees and unmerged branches")
            .accessibilityValue(branches.ongoing.formatted())
            .accessibilityIdentifier("branches.ongoing")
        }
      }
      if !isCollapsed {
        contents
          .accessibilityIdentifier("branches")
      }
    }
    .task(id: RefreshID(folder: workspace.folder, isCollapsed: isCollapsed)) {
      // Folded, only the count shows: no worktree's status is read.
      let interval: Duration = isCollapsed ? .seconds(15) : .seconds(8)
      while !Task.isCancelled {
        await workspace.refreshBranches(withChanges: !isCollapsed)
        try? await Task.sleep(for: interval)
      }
    }
    .confirmationDialog(
      removal.map(confirmationTitle) ?? "", isPresented: isConfirming, presenting: removal
    ) { removal in
      Button(
        removal.deletesBranch ? "Remove Worktree and Branch" : "Remove Worktree", role: .destructive
      ) {
        remove(removal)
      }
    } message: { removal in
      Text(confirmationMessage(removal))
    }
    .alert(
      "Couldn’t finish removing the worktree", isPresented: isFailing, presenting: failure
    ) { _ in
      Button("OK") {}
    } message: { failure in
      Text(failure)
    }
  }

  /// One list whatever the state, the state drawn over it when it has no rows, so a
  /// refresh never tears the outline view down (see `ChangesPane.contents`).
  private var contents: some View {
    List {
      if case .repository(let branches) = workspace.branches {
        let sessions = WorktreeSessions(
          project: project, worktrees: branches.worktrees.map(\.worktree))
        // Git names folders with their links resolved; the window keeps the spelling it was
        // opened with.
        let shown = GitWorktree.owner(
          of: ProjectPath.resolved(ProjectPath.normalize(project.changesFolder)),
          among: branches.worktrees.map(\.worktree))?.path
        Section("Worktrees") {
          ForEach(branches.worktrees) { worktree in
            worktreeRow(
              worktree, in: branches, sessions: sessions[worktree.id],
              isShown: worktree.id == shown)
          }
        }
        if !branches.branches.isEmpty {
          Section("Not Checked Out") {
            ForEach(branches.branches) { branch in
              BranchRow(branch: branch, base: branches.base)
            }
          }
        }
      }
    }
    .listStyle(.sidebar)
    .overlay { status }
  }

  @ViewBuilder private var status: some View {
    switch workspace.branches {
    case .none:
      ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
    case .noRepository:
      message("No Git repository")
    case .unavailable:
      message("Branches unavailable")
    case .repository:
      EmptyView()
    }
  }

  private func worktreeRow(
    _ worktree: GitBranches.Worktree, in branches: GitBranches, sessions: [WorktreeSession],
    isShown: Bool
  ) -> some View {
    let isMerged = branches.isMerged(worktree)
    let isRemoving = removing.contains(worktree.id)
    let removable = removability(worktree, in: branches, sessions: sessions)
    // A tap rather than a button: the session dots inside are buttons of their own.
    return WorktreeRow(
      worktree: worktree, base: branches.base, isMerged: isMerged, sessions: sessions,
      isRemoving: isRemoving
    )
    .onTapGesture { pick(worktree) }
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { pick(worktree) }
    .listRowBackground(
      isShown && workspace.changesPin != nil
        ? RoundedRectangle(cornerRadius: 5).fill(.selection).padding(.horizontal, 8)
        : nil
    )
    .contextMenu {
      if !worktree.worktree.isPrunable {
        Button("New Session Here") { project.newSession(folder: worktree.url) }
        Button("Show in Finder") {
          NSWorkspace.shared.activateFileViewerSelecting([worktree.url])
        }
      }
      if let branch = worktree.worktree.branch {
        Button("Copy Branch Name") { copy(branch) }
      }
      Button("Copy Path") { copy(worktree.worktree.path) }
      if !worktree.isMain {
        Divider()
        Button(worktree.worktree.isPrunable ? "Forget Missing Worktree…" : "Remove Worktree…") {
          removal = Removal(worktree: worktree, branches: branches, deletesBranch: false)
        }
        .disabled(removable != nil || isRemoving)
        if isMerged, !worktree.worktree.isPrunable {
          Button("Remove Worktree and Branch…") {
            removal = Removal(worktree: worktree, branches: branches, deletesBranch: true)
          }
          .disabled(removable != nil || isRemoving)
        }
        if let removable {
          Text(removable)
        }
      }
    }
    .help(worktree.worktree.path)
    .accessibilityIdentifier("branches.worktree.\(worktree.name)")
  }

  private func removability(
    _ worktree: GitBranches.Worktree, in branches: GitBranches, sessions: [WorktreeSession]
  ) -> String? {
    let windows = OpenSessions.shared.projects.values.map(\.folder) + [project.folder]
    return branches.blocker(
      removing: worktree,
      windowFolders: windows.map { ProjectPath.resolved(ProjectPath.normalize($0)) },
      sessions: sessions.count)
  }

  /// The Changes pane shows `worktree`; a second click hands it back to the shown session.
  private func pick(_ worktree: GitBranches.Worktree) {
    let isPinned =
      workspace.changesPin.map {
        ProjectPath.normalize($0) == worktree.id
      } ?? false
    workspace.changesPin = isPinned ? nil : worktree.url
    if !isPinned, changesCollapsed {
      withAnimation(.snappy(duration: 0.2)) { changesCollapsed = false }
    }
  }

  private func remove(_ removal: Removal) {
    removing.insert(removal.worktree.id)
    Task {
      defer { removing.remove(removal.worktree.id) }
      if let problem = await removal.branches.remove(
        removal.worktree, deletingBranch: removal.deletesBranch)
      {
        failure = problem
      }
      if workspace.changesPin.map({ ProjectPath.normalize($0) == removal.worktree.id }) == true {
        workspace.changesPin = nil
      }
      await workspace.refreshBranches(withChanges: !isCollapsed)
    }
  }

  private func confirmationTitle(_ removal: Removal) -> String {
    removal.worktree.worktree.isPrunable
      ? String(localized: "Forget the missing worktree “\(removal.worktree.name)”?")
      : String(localized: "Remove the worktree “\(removal.worktree.name)”?")
  }

  private func confirmationMessage(_ removal: Removal) -> String {
    let worktree = removal.worktree.worktree
    if worktree.isPrunable {
      return String(localized: "Its folder is already gone. Git forgets it; the branch stays.")
    }
    let ignored = String(
      localized: "Files Git ignores there, such as build products or a .env, go with it.")
    if removal.deletesBranch, let branch = worktree.branch {
      return String(
        localized:
          "Its folder \(worktree.path) is deleted, and the branch “\(branch)”, which has nothing the base lacks. \(ignored)"
      )
    }
    return String(localized: "Its folder \(worktree.path) is deleted. The branch stays. \(ignored)")
  }

  private var isConfirming: Binding<Bool> {
    Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })
  }

  private var isFailing: Binding<Bool> {
    Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
  }

  private func copy(_ string: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
  }

  private func message(_ title: LocalizedStringKey) -> some View {
    Text(title)
      .font(.callout)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// A session working in a worktree: one of the window's tabs, or one live elsewhere.
struct WorktreeSession: Identifiable {
  let id: String
  let title: String
  let state: RowState
  let open: () -> Void
}

/// The window's tabs and the sessions live elsewhere, by the worktree each runs in.
private struct WorktreeSessions {
  private var byWorktree: [String: [WorktreeSession]] = [:]

  init(project: Project, worktrees: [GitWorktree]) {
    let owners = ProjectPath.Owners(worktrees.map(\.path))
    for item in project.sessions {
      // A tab keeps its folder as opened; git and a session's `cwd` have the links resolved.
      let folder = ProjectPath.resolved(ProjectPath.normalize(item.session.folder))
      guard let path = owners.owner(of: folder) else { continue }
      byWorktree[path, default: []].append(
        WorktreeSession(
          id: item.id.uuidString, title: item.displayTitle, state: RowState(item),
          open: { [weak project] in project?.select(item) }))
    }
    for summary in project.listedGroups.elsewhere {
      guard let cwd = summary.cwd, let path = owners.owner(of: cwd) else { continue }
      byWorktree[path, default: []].append(
        WorktreeSession(
          id: summary.id, title: summary.displayTitle,
          state: RowState(elsewhere: summary, urgency: project.urgency(of: summary)),
          open: { [weak project] in project?.openElsewhere(summary) }))
    }
  }

  subscript(_ path: String) -> [WorktreeSession] { byWorktree[path] ?? [] }
}

/// A worktree: a folder (a house for the main checkout), its branch, then its folder,
/// changes and last commit; its distance from the base and its sessions at the end.
private struct WorktreeRow: View {
  let worktree: GitBranches.Worktree
  let base: String?
  let isMerged: Bool
  let sessions: [WorktreeSession]
  let isRemoving: Bool

  /// Dots shown before the rest is counted.
  private static let shownSessions = 4

  var body: some View {
    HStack(spacing: 6) {
      RowIcon(systemImage: icon)
        .help(
          worktree.isMain ? String(localized: "Main checkout") : String(localized: "Worktree"))
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 4) {
          Text(worktree.worktree.title)
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(worktree.worktree.isPrunable ? .secondary : .primary)
          if isMerged {
            Text("merged")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          if worktree.worktree.isLocked {
            Image(systemName: "lock.fill")
              .font(.caption2)
              .foregroundStyle(.secondary)
              .help("Locked")
          }
        }
        detail
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      .layoutPriority(1)
      Spacer(minLength: 4)
      DivergenceText(
        divergence: worktree.vsBase ?? (worktree.worktree.branch == base ? worktree.upstream : nil),
        against: worktree.vsBase != nil ? base : String(localized: "its upstream"))
      if !sessions.isEmpty {
        HStack(spacing: 3) {
          ForEach(sessions.prefix(Self.shownSessions)) { session in
            Button(action: session.open) {
              StateDot(state: session.state)
                .padding(2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("\(session.title) — \(session.state.label)")
            .accessibilityLabel(session.title)
            .accessibilityValue(session.state.label)
          }
          if sessions.count > Self.shownSessions {
            Text("+\(sessions.count - Self.shownSessions)")
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
        .fixedSize()
      }
    }
    .contentShape(Rectangle())
  }

  private var icon: String {
    if worktree.isMain { return "house" }
    return worktree.worktree.isPrunable ? "questionmark.folder" : "folder"
  }

  @ViewBuilder private var detail: some View {
    let line = parts.joined(separator: " · ")
    if let committed = worktree.committed {
      AgeText(date: committed) { "\(line) · \($0)" }
    } else {
      Text(line)
    }
  }

  private var parts: [String] {
    var parts: [String] = []
    if isRemoving {
      parts.append(String(localized: "Removing…"))
    } else if worktree.worktree.isPrunable {
      parts.append(String(localized: "Folder missing"))
    } else {
      parts.append(worktree.isMain ? String(localized: "Main checkout") : worktree.name)
    }
    if let changes = worktree.changes, changes > 0 {
      parts.append(String(localized: "\(changes) changed"))
    }
    return parts
  }
}

/// A branch no worktree has checked out.
private struct BranchRow: View {
  let branch: GitBranches.Branch
  let base: String?

  var body: some View {
    HStack(spacing: 6) {
      RowIcon(systemImage: "arrow.triangle.branch")
        .help(String(localized: "Branch, not checked out"))
      VStack(alignment: .leading, spacing: 1) {
        Text(branch.ref.name)
          .lineLimit(1)
          .truncationMode(.middle)
        if let committed = branch.ref.committed {
          AgeText(date: committed)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      .layoutPriority(1)
      Spacer(minLength: 4)
      DivergenceText(divergence: branch.vsBase, against: base)
    }
    .contentShape(Rectangle())
    .contextMenu {
      Button("Copy Branch Name") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(branch.ref.name, forType: .string)
      }
    }
    .accessibilityIdentifier("branches.branch.\(branch.ref.name)")
  }
}

/// What a row is, a worktree or a bare branch, at the head of its first line.
private struct RowIcon: View {
  let systemImage: String

  var body: some View {
    Image(systemName: systemImage)
      .font(.callout)
      .foregroundStyle(.secondary)
      .frame(width: 16)
      .accessibilityHidden(true)
  }
}

/// `↑4 ↓1`: commits ahead of and behind `against`. Nothing when even, or unknown.
private struct DivergenceText: View {
  let divergence: Divergence?
  let against: String?

  var body: some View {
    if let divergence, !divergence.isEven {
      HStack(spacing: 3) {
        if divergence.ahead > 0 { Text("↑\(divergence.ahead)") }
        if divergence.behind > 0 { Text("↓\(divergence.behind)") }
      }
      .font(.caption.monospacedDigit())
      .foregroundStyle(.secondary)
      .fixedSize()
      .help(help(divergence))
    }
  }

  private func help(_ divergence: Divergence) -> String {
    let name = against ?? String(localized: "the base")
    return String(
      localized: "\(divergence.ahead) commits ahead of \(name), \(divergence.behind) behind")
  }
}

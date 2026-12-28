import AppKit
import DrakarKit
import SwiftUI

/// The commits of the folder the Changes pane shows, as VS Code's Source Control graph lists
/// them: the branch checked out there, its upstream and the base branch, newest first, their
/// lanes drawn beside them. A commit opens in an editor tab. The header's sync button is
/// the one thing that changes the repository: it pulls and pushes the branch, or publishes it.
struct HistoryPane: View {
  let project: Project
  @Binding var isCollapsed: Bool
  /// Commits asked for: Show More adds a page.
  @State private var limit = GitHistory.page
  /// A pull, push or publish under way.
  @State private var isSyncing = false
  /// What git said when the last one failed.
  @State private var syncError: String?

  private var workspace: Workspace { project.workspace }

  private struct RefreshID: Equatable {
    let folder: URL
    let isCollapsed: Bool
    let limit: Int
  }

  /// Rows are this tall, lines meeting from one to the next.
  static let rowHeight: CGFloat = 22
  /// A lane's width in the graph.
  static let laneWidth: CGFloat = 11
  /// Lanes drawn at most; a wider graph is cut at the right.
  static let maxLanes = 8

  var body: some View {
    VStack(spacing: 0) {
      PaneHeader(
        title: String(localized: "History"), caption: caption,
        systemImage: "clock.arrow.circlepath",
        isCollapsed: $isCollapsed,
        help: isCollapsed
          ? String(localized: "Show History (⌥⌘4)") : String(localized: "Hide History (⌥⌘4)"),
        identifier: "history.header"
      ) {
        syncButton
      }
      if !isCollapsed {
        contents
          .accessibilityIdentifier("history")
      }
    }
    .task(id: RefreshID(folder: project.changesFolder, isCollapsed: isCollapsed, limit: limit)) {
      // Each tick asks git only where the branches are; the log is read when one moved.
      let interval: Duration = isCollapsed ? .seconds(15) : .seconds(4)
      let folder = project.changesFolder
      while !Task.isCancelled {
        await workspace.refreshHistory(in: folder, limit: limit, withLog: !isCollapsed)
        try? await Task.sleep(for: interval)
      }
    }
    // Another worktree's history starts again from its first page.
    .onChange(of: project.changesFolder) { limit = GitHistory.page }
    .alert(
      "Couldn\u{2019}t Sync",
      isPresented: Binding(get: { syncError != nil }, set: { if !$0 { syncError = nil } })
    ) {
      Button("OK") { syncError = nil }
    } message: {
      Text(syncError ?? "")
    }
  }

  private var history: GitHistory? {
    if case .repository(let history) = workspace.history { history } else { nil }
  }

  private var caption: String? {
    guard let refs = history?.refs else { return nil }
    return refs.branch ?? refs.head.map { String($0.prefix(7)) }
  }

  private var syncAction: GitSync.Action? { history.flatMap(GitSync.action(for:)) }

  /// `↓2 ↑3`: the commits to pull and to push, a click away; a cloud for a branch to publish.
  @ViewBuilder private var syncButton: some View {
    if isSyncing {
      ProgressView()
        .controlSize(.mini)
        .help(String(localized: "Syncing\u{2026}"))
        .accessibilityLabel("Syncing")
        .accessibilityIdentifier("history.syncing")
    } else if let action = syncAction {
      Button {
        sync(action)
      } label: {
        HStack(spacing: 4) {
          switch action {
          case .sync(let ahead, let behind):
            if behind > 0 { count(behind, systemImage: "arrow.down") }
            if ahead > 0 { count(ahead, systemImage: "arrow.up") }
          case .publish:
            Image(systemName: "icloud.and.arrow.up")
              .font(.system(size: 10, weight: .semibold))
          }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, 5)
        .background(Capsule().fill(.quaternary))
        .contentShape(Capsule())
        .fixedSize()
      }
      .buttonStyle(.plain)
      .help(Self.help(for: action))
      .accessibilityLabel(Self.help(for: action))
      .accessibilityIdentifier("history.sync")
    }
  }

  private func count(_ value: Int, systemImage: String) -> some View {
    HStack(spacing: 2) {
      Image(systemName: systemImage)
        .font(.system(size: 8, weight: .bold))
      Text(value, format: .number)
    }
  }

  static func help(for action: GitSync.Action) -> String {
    switch action {
    case .publish(let branch, let remote):
      return String(localized: "Publish \(branch) to \(remote)")
    case .sync(let ahead, 0):
      return ahead == 1
        ? String(localized: "Push 1 commit") : String(localized: "Push \(ahead) commits")
    case .sync(0, let behind):
      return behind == 1
        ? String(localized: "Pull 1 commit") : String(localized: "Pull \(behind) commits")
    case .sync(let ahead, let behind):
      return String(localized: "Sync: pull \(behind), then push \(ahead)")
    }
  }

  private func sync(_ action: GitSync.Action) {
    let folder = project.changesFolder
    isSyncing = true
    Task {
      let error = await GitSync.run(action, in: folder)
      await workspace.refreshHistory(in: folder, limit: limit, withLog: !isCollapsed)
      isSyncing = false
      syncError = error
    }
  }

  @ViewBuilder private var contents: some View {
    switch workspace.history {
    case .none:
      ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
    case .noRepository:
      message("No Git repository")
    case .unavailable:
      message("History unavailable")
    case .repository(let history):
      if let commits = history.commits {
        if commits.isEmpty {
          message("No commits yet")
        } else {
          list(history)
        }
      } else {
        ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  private func list(_ history: GitHistory) -> some View {
    let lanes = min(history.graphWidth, Self.maxLanes)
    let graphWidth = CGFloat(lanes) * Self.laneWidth
    let openHash = workspace.activeTab?.commit?.source.hash
    return ScrollView(.vertical) {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(history.entries, id: \.commit.hash) { entry in
          HistoryRow(
            commit: entry.commit, row: entry.row, graphWidth: graphWidth,
            isUnpushed: history.unpushed?.contains(entry.commit.hash) == true,
            isHead: entry.commit.hash == history.refs.head,
            isOpen: entry.commit.hash == openHash
          )
          .onTapGesture { open(entry.commit) }
          .accessibilityAction { open(entry.commit) }
          .contextMenu { menu(entry.commit) }
        }
        if history.hasMore {
          Button("Show More") { limit = history.limit + GitHistory.page }
            .buttonStyle(.link)
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .accessibilityIdentifier("history.more")
        }
      }
      .padding(.vertical, 4)
    }
  }

  @ViewBuilder private func menu(_ commit: GitCommit) -> some View {
    Button("Open Commit") { open(commit) }
    Divider()
    Button("Copy Hash") { copy(commit.hash) }
    Button("Copy Short Hash") { copy(commit.shortHash) }
    Button("Copy Message") { copy(commit.subject) }
    if let item = project.selected {
      Divider()
      Button("Insert in Composer") { insert(commit, into: item) }
    }
  }

  private func open(_ commit: GitCommit) {
    workspace.openCommit(
      CommitTab.Source(hash: commit.hash, subject: commit.subject, folder: project.changesFolder))
  }

  /// The commit's short hash and subject, after what the draft holds.
  private func insert(_ commit: GitCommit, into item: ProjectSession) {
    let mention = "\(commit.shortHash) (\u{201C}\(commit.subject)\u{201D})"
    let draft = item.draft
    if draft.isEmpty || draft.hasSuffix(" ") || draft.hasSuffix("\n") {
      item.draft = draft + mention
    } else {
      item.draft = draft + " " + mention
    }
    item.focusRequest += 1
  }

  private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  private func message(_ text: LocalizedStringKey) -> some View {
    Text(text)
      .font(.callout)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// A commit's row: its lanes, its subject, the branches and tags on it, and how long ago.
private struct HistoryRow: View {
  let commit: GitCommit
  let row: GitGraph.Row
  let graphWidth: CGFloat
  let isUnpushed: Bool
  let isHead: Bool
  let isOpen: Bool

  /// Labels shown before the rest are counted.
  private static let shownRefs = 2

  var body: some View {
    HStack(spacing: 6) {
      CommitGraphCell(row: row, isUnpushed: isUnpushed, isHead: isHead, isMerge: commit.isMerge)
        .frame(width: graphWidth, height: HistoryPane.rowHeight)
        .clipped()
      Text(commit.subject)
        .lineLimit(1)
        .truncationMode(.tail)
      ForEach(commit.refs.prefix(Self.shownRefs), id: \.self) { ref in
        RefBadge(ref: ref, compact: true)
      }
      if commit.refs.count > Self.shownRefs {
        Text("+\(commit.refs.count - Self.shownRefs)")
          .font(.caption2)
          .foregroundStyle(.secondary)
          .help(commit.refs.dropFirst(Self.shownRefs).map(\.name).joined(separator: ", "))
      }
      Spacer(minLength: 4)
      if isUnpushed {
        Image(systemName: "arrow.up")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(.secondary)
          .help("Not pushed")
          .accessibilityLabel("Not pushed")
      }
      TimelineView(.everyMinute) { _ in Text(Self.age(of: commit.date)) }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .fixedSize()
    }
    .font(.callout)
    .padding(.leading, 10)
    .padding(.trailing, 10)
    .frame(height: HistoryPane.rowHeight)
    .background(
      isOpen ? RoundedRectangle(cornerRadius: 5).fill(.selection).padding(.horizontal, 4) : nil
    )
    .contentShape(Rectangle())
    .help(tooltip)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
    .accessibilityIdentifier("history.commit.\(commit.shortHash)")
  }

  private var tooltip: String {
    let date = commit.date.formatted(date: .abbreviated, time: .shortened)
    var lines = [commit.subject, "\(commit.author) · \(date)", commit.hash]
    if isUnpushed { lines.append(String(localized: "Not pushed")) }
    return lines.joined(separator: "\n")
  }

  /// `now`, `5m`, `3h`, `2d`, `6w`, then the date: a column of short ages reads at a glance.
  static func age(of date: Date, now: Date = .now) -> String {
    let seconds = max(0, now.timeIntervalSince(date))
    switch seconds {
    case ..<60: return String(localized: "now")
    case ..<3_600: return String(localized: "\(Int(seconds / 60))m")
    case ..<86_400: return String(localized: "\(Int(seconds / 3_600))h")
    case ..<(86_400 * 14): return String(localized: "\(Int(seconds / 86_400))d")
    case ..<(86_400 * 90): return String(localized: "\(Int(seconds / (86_400 * 7)))w")
    default: return date.formatted(.dateTime.day().month(.abbreviated).year(.twoDigits))
    }
  }
}

/// A row's lanes: lines from the row above and to the row below, and the commit's dot. A
/// commit not pushed is a ring, HEAD a larger one; a merge's dot is smaller.
struct CommitGraphCell: View {
  let row: GitGraph.Row
  var isUnpushed = false
  var isHead = false
  var isMerge = false

  static let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .green, .indigo, .yellow]

  static func color(_ index: Int) -> Color { palette[index % palette.count] }

  var body: some View {
    Canvas { context, size in
      let lane = HistoryPane.laneWidth
      func point(_ column: Int, _ end: GitGraph.Segment.End) -> CGPoint {
        let x = (CGFloat(column) + 0.5) * lane
        switch end {
        case .top: return CGPoint(x: x, y: 0)
        case .middle: return CGPoint(x: x, y: size.height / 2)
        case .bottom: return CGPoint(x: x, y: size.height)
        }
      }
      for segment in row.segments {
        let from = point(segment.from.column, segment.from.end)
        let to = point(segment.to.column, segment.to.end)
        var path = Path()
        path.move(to: from)
        if from.x == to.x {
          path.addLine(to: to)
        } else {
          // Leaving or joining another lane: a curve that starts and ends upright.
          let middle = (from.y + to.y) / 2
          path.addCurve(
            to: to, control1: CGPoint(x: from.x, y: middle), control2: CGPoint(x: to.x, y: middle))
        }
        context.stroke(
          path, with: .color(Self.color(segment.color)),
          style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
      }
      let center = point(row.column, .middle)
      let color = Self.color(row.color)
      let radius: CGFloat = isHead ? 4.5 : isMerge ? 2.5 : 3.5
      let dot = Path(
        ellipseIn: CGRect(
          x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
      if isUnpushed || isHead {
        context.fill(dot, with: .color(Color(nsColor: .windowBackgroundColor)))
        context.stroke(dot, with: .color(color), lineWidth: 1.5)
        if isHead {
          let inner = radius - 2.5
          context.fill(
            Path(
              ellipseIn: CGRect(
                x: center.x - inner, y: center.y - inner, width: inner * 2, height: inner * 2)),
            with: .color(color))
        }
      } else {
        context.fill(dot, with: .color(color))
      }
    }
    .accessibilityHidden(true)
  }
}

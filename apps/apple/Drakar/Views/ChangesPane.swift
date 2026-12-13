import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The files changed in the folder `Project.changesFolder` names: the worktree picked in
/// Branches, or the shown session's.
struct ChangesPane: View {
  let project: Project
  @Binding var isCollapsed: Bool
  @State private var collapsedGroups: Set<GitStatus.Group> = []
  private var workspace: Workspace { project.workspace }

  private struct RefreshID: Equatable {
    let folder: URL
    let isCollapsed: Bool
  }

  var body: some View {
    VStack(spacing: 0) {
      PaneHeader(
        title: String(localized: "Changes"), caption: branch,
        systemImage: "plus.forwardslash.minus",
        isCollapsed: $isCollapsed,
        help: isCollapsed
          ? String(localized: "Show Changes (⌃⇧G)") : String(localized: "Hide Changes (⌃⇧G)"),
        identifier: "changes.header"
      ) {
        if isCollapsed, case .repository(let repository) = workspace.gitStatus,
          !repository.changes.isEmpty
        {
          let count = Set(repository.changes.map(\.path)).count
          CountBadge(count: count)
            .help("Changed files")
            .accessibilityLabel("Changed files")
            .accessibilityValue(count.formatted())
            .accessibilityIdentifier("changes.changedFiles")
        }
      }
      if !isCollapsed {
        contents
          .accessibilityIdentifier("changes")
      }
    }
    .task(id: RefreshID(folder: project.changesFolder, isCollapsed: isCollapsed)) {
      let interval: Duration = isCollapsed ? .seconds(10) : .seconds(3)
      let folder = project.changesFolder
      while !Task.isCancelled {
        await workspace.refreshGitStatus(in: folder)
        try? await Task.sleep(for: interval)
      }
    }
  }

  private var branch: String? {
    if case .repository(let repository) = workspace.gitStatus { repository.branch } else { nil }
  }

  /// One list whatever the status, the status drawn over it when it has no rows. Swapping
  /// the list for a message tore its outline view down as a commit cleaned the tree, and
  /// SwiftUI could trap doing that (TableViewListCore_Mac2, Drakar 1.19.0, 2026-12-13).
  private var contents: some View {
    let repository: GitStatus? =
      if case .repository(let repository) = workspace.gitStatus { repository } else { nil }
    return List {
      if let repository {
        ForEach(repository.sections, id: \.group) { section in
          Section(isExpanded: expansion(of: section.group)) {
            ForEach(section.entries) { entry in
              row(entry, in: repository)
            }
          } header: {
            HStack {
              Text(section.group.title)
              Spacer(minLength: 4)
              CountBadge(count: section.entries.count)
                .help("\(section.entries.count) files")
            }
            .accessibilityIdentifier("changes.section.\(section.group.rawValue)")
          }
        }
      }
    }
    .listStyle(.sidebar)
    .overlay { status }
  }

  @ViewBuilder private var status: some View {
    switch workspace.gitStatus {
    case .none:
      ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
    case .noRepository:
      message("No Git repository")
    case .unavailable:
      message("Git status unavailable")
    case .repository(let repository):
      if repository.changes.isEmpty { message("No changes") }
    }
  }

  private func expansion(of group: GitStatus.Group) -> Binding<Bool> {
    Binding(
      get: { !collapsedGroups.contains(group) },
      set: { expanded in
        if expanded { collapsedGroups.remove(group) } else { collapsedGroups.insert(group) }
      })
  }

  /// A click opens the file's diff, on the side its section shows, as VS Code's Source
  /// Control does; Open File in its menu opens the file itself.
  private func row(_ entry: GitStatus.Entry, in repository: GitStatus) -> some View {
    let change = entry.change
    let fileURL = repository.root.appending(path: change.path)
    let source = ChangesTab.Source(root: repository.root, change: change, group: entry.group)
    let isOpen = workspace.activeTab?.changes?.source.isSame(as: source) == true
    return Button {
      workspace.openChanges(source)
    } label: {
      GitChangeRow(entry: entry)
    }
    .buttonStyle(.plain)
    .disabled(!change.hasDiff)
    .listRowBackground(
      isOpen
        ? RoundedRectangle(cornerRadius: 5).fill(.selection).padding(.horizontal, 8)
        : nil
    )
    .contextMenu {
      if change.canOpen {
        Button("Open File") { workspace.open(fileURL) }
        Divider()
      }
      if change.existsOnDisk {
        Button("Show in Finder") {
          NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        }
      }
      Button("Copy Path") { copy(fileURL.path(percentEncoded: false)) }
      Button("Copy Relative Path") { copy(change.path) }
    }
    .help(helpText(for: change, at: fileURL))
    .accessibilityLabel(change.path)
    .accessibilityValue(change.description)
  }

  private func copy(_ string: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
  }

  /// As VS Code's: the full path, abbreviated from home, then what changed.
  private func helpText(for change: GitStatus.Change, at fileURL: URL) -> String {
    let path = ContentView.abbreviated(fileURL)
    let title = change.originalPath.map { "\($0) → \(path)" } ?? path
    return change.description.isEmpty ? title : "\(title)\n\(change.description)"
  }

  private func message(_ title: LocalizedStringKey) -> some View {
    Text(title)
      .font(.callout)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// A number in a capsule, as VS Code counts a section's files.
private struct CountBadge: View {
  let count: Int

  var body: some View {
    Text(count, format: .number)
      .font(.caption.monospacedDigit())
      .foregroundStyle(.secondary)
      .padding(.horizontal, 5)
      .background(Capsule().fill(.quaternary))
      .fixedSize()
  }
}

/// A changed file as VS Code's Source Control lists it: the file's icon, its name in the
/// colour of its change, the folder it sits in quieter beside it, and the change's letter
/// at the end.
private struct GitChangeRow: View {
  let entry: GitStatus.Entry

  var body: some View {
    let tint = GitDecoration.color(for: entry.letter)
    HStack(spacing: 6) {
      Image(nsImage: FileTypeIcon.image(for: entry.change))
        .resizable()
        .frame(width: 16, height: 16)
      Text(entry.name)
        .foregroundStyle(tint)
        .strikethrough(entry.letter == "D", color: tint)
        .lineLimit(1)
        .truncationMode(.middle)
        .layoutPriority(1)
      if let directory = entry.directory {
        Text(directory)
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.head)
      }
      Spacer(minLength: 4)
      Text(String(entry.letter))
        .font(.callout.monospaced().weight(.semibold))
        .foregroundStyle(tint)
        .frame(minWidth: 12)
    }
    .contentShape(Rectangle())
  }
}

/// VS Code's Git decoration colours, its Dark Modern values in dark mode and its Light
/// Modern ones in light.
enum GitDecoration {
  static func color(for letter: Character) -> Color {
    switch letter {
    case "M", "T": adaptive(light: 0x895503, dark: 0xE2C08D)
    case "A", "R", "C": adaptive(light: 0x587C0C, dark: 0x81B88B)
    case "U": adaptive(light: 0x007100, dark: 0x73C991)
    case "D": adaptive(light: 0xAD0707, dark: 0xC74E39)
    case "!": adaptive(light: 0xAD0707, dark: 0xE4676B)
    default: .secondary
    }
  }

  private static func adaptive(light: Int, dark: Int) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        return NSColor(
          srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
          blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
      })
  }
}

/// The Finder's icon for a file's type, one per extension, so a list of changes looks up
/// each type once.
@MainActor
enum FileTypeIcon {
  private static var cache: [String: NSImage] = [:]

  static func image(for change: GitStatus.Change) -> NSImage {
    if change.isSubmodule || change.path.hasSuffix("/") {
      return NSWorkspace.shared.icon(for: .folder)
    }
    let ext = (change.path as NSString).pathExtension.lowercased()
    if let cached = cache[ext] { return cached }
    let type = ext.isEmpty ? nil : UTType(filenameExtension: ext)
    let icon = NSWorkspace.shared.icon(for: type ?? .data)
    cache[ext] = icon
    return icon
  }
}

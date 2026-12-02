import DrakarKit
import SwiftUI

/// A changed file's tab: a bar naming the file and the side compared, then the whole file
/// with its removed and added lines in place. A click on a line's new number opens the file
/// there; Open File opens it at the first change.
///
/// One lazy stack for the file's lines, so a long file builds only those on screen. It reads
/// the diff again every few seconds while it shows, as the Changes pane reads the status.
struct ChangesTabView: View {
  let tab: ChangesTab
  let workspace: Workspace

  var body: some View {
    VStack(spacing: 0) {
      ChangesTabBar(tab: tab, file: file, open: open)
      Divider()
      content
    }
    .accessibilityIdentifier("changesTab")
    .task(id: tab.id) {
      while !Task.isCancelled {
        await tab.load()
        try? await Task.sleep(for: .seconds(3))
      }
    }
  }

  private var file: CommitPatch.File? {
    if case .loaded(let file) = tab.state { file } else { nil }
  }

  @ViewBuilder private var content: some View {
    switch tab.state {
    case .loading:
      ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
    case .failed(let message):
      ContentUnavailableView(
        "Changes Unavailable", systemImage: "exclamationmark.triangle",
        description: Text(message))
    case .loaded(nil):
      ContentUnavailableView(
        "No Changes", systemImage: "checkmark.circle",
        description: Text(noChanges))
    case .loaded(let file?):
      if file.isBinary {
        ContentUnavailableView("Binary File Not Shown", systemImage: "doc")
      } else if file.lines.isEmpty {
        ContentUnavailableView(
          file.status == .renamed ? "Renamed Without Changes" : "No Changed Lines",
          systemImage: "doc.text")
      } else {
        lines(file)
      }
    }
  }

  private var noChanges: String {
    switch tab.source.side {
    case .staged: String(localized: "Nothing of \(tab.source.name) is staged now.")
    default: String(localized: "\(tab.source.name) has no changes left on this side.")
    }
  }

  private func lines(_ file: CommitPatch.File) -> some View {
    let numbers = DiffLineNumbers.number(file.lines)
    let width = String(numbers.reduce(0) { max($0, $1.old ?? 0, $1.new ?? 0) }).count
    return ScrollView(.vertical) {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(file.lines.indices, id: \.self) { index in
          DiffLineRow(
            line: file.lines[index], numbers: numbers[index], numberWidth: width,
            openLine: { open(at: $0) })
        }
        if file.omittedLines > 0 {
          Text("\(file.omittedLines) more lines not shown")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
      }
      .padding(.vertical, 4)
    }
  }

  /// The file in the editor, at the first change's line when there is one.
  private func open() {
    open(at: file.flatMap(Self.firstChangedLine))
  }

  /// The new file's line at the first change: a removal's is the line after it, or the last
  /// one when the file ends with it.
  static func firstChangedLine(_ file: CommitPatch.File) -> Int? {
    let numbers = DiffLineNumbers.number(file.lines)
    guard
      let first = file.lines.firstIndex(where: { $0.kind == .added || $0.kind == .removed })
    else { return nil }
    return numbers[first...].lazy.compactMap(\.new).first
      ?? numbers[..<first].lazy.compactMap(\.new).last
  }

  private func open(at line: Int?) {
    guard let url = tab.fileURL, let document = workspace.open(url) else { return }
    guard let line, line > 1,
      let offset = FileLink(path: document.path, line: line).offset(in: document.storage.string)
    else { return }
    document.select(NSRange(location: offset, length: 0))
  }
}

/// The file's path, the side compared, its counts, and Open File.
private struct ChangesTabBar: View {
  let tab: ChangesTab
  let file: CommitPatch.File?
  let open: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "plus.forwardslash.minus")
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(tab.source.path)
        .font(.callout.monospaced())
        .lineLimit(1)
        .truncationMode(.head)
        .help(tab.source.path)
      if let oldPath = file?.oldPath ?? tab.source.originalPath {
        Text("← \(oldPath)")
          .font(.callout.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.head)
      }
      Text(tab.source.side.title)
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(Capsule().fill(.quaternary))
        .fixedSize()
      Spacer(minLength: 8)
      if let file, !file.isBinary {
        DiffCountsView(added: file.added, removed: file.removed)
      }
      Button("Open File", systemImage: "arrow.up.forward.square", action: open)
        .labelStyle(.titleAndIcon)
        .buttonStyle(.borderless)
        .disabled(tab.fileURL == nil)
        .help(
          tab.fileURL == nil
            ? String(localized: "\(tab.source.name) is not on disk")
            : String(localized: "Open \(tab.source.name) in the editor")
        )
        .accessibilityIdentifier("changesTab.openFile")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .background(.background.secondary)
  }
}

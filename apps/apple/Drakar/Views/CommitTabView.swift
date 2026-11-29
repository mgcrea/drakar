import AppKit
import DrakarKit
import SwiftUI

/// A commit's tab: its message and who made it, then each file it changed with its diff, a
/// file folding to its header on a click. Read only.
///
/// One lazy stack for every line of every file: a commit of thousands of lines builds only
/// those on screen.
struct CommitTabView: View {
  @Bindable var tab: CommitTab
  let workspace: Workspace

  var body: some View {
    Group {
      switch tab.state {
      case .loading:
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      case .failed(let message):
        ContentUnavailableView(
          "Commit Unavailable", systemImage: "exclamationmark.triangle",
          description: Text(message))
      case .loaded(let details, let files):
        ScrollView(.vertical) {
          LazyVStack(alignment: .leading, spacing: 0) {
            CommitHeader(details: details, files: files, workspace: workspace, tab: tab)
              .padding(16)
            ForEach(files) { file in
              fileSection(file)
            }
          }
          .padding(.bottom, 16)
        }
      }
    }
    .accessibilityIdentifier("commitTab")
    .task(id: tab.id) { await tab.load() }
  }

  @ViewBuilder private func fileSection(_ file: CommitPatch.File) -> some View {
    let isFolded = tab.folded.contains(file.path)
    CommitFileHeader(
      file: file, isFolded: isFolded, url: tab.fileURL(file.path),
      toggle: {
        if isFolded { tab.folded.remove(file.path) } else { tab.folded.insert(file.path) }
      },
      open: { url in workspace.open(url) })
    if !isFolded {
      if file.isBinary {
        note("Binary file not shown")
      } else if file.lines.isEmpty {
        note(file.status == .renamed ? "Renamed without changes" : "No changed lines")
      } else {
        ForEach(Array(file.lines.enumerated()), id: \.offset) { _, line in
          DiffLineRow(line: line)
        }
        if file.omittedLines > 0 {
          note("\(file.omittedLines) more lines not shown")
        }
      }
    }
  }

  private func note(_ text: LocalizedStringKey) -> some View {
    Text(text)
      .font(.caption)
      .foregroundStyle(.secondary)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
  }
}

private struct CommitHeader: View {
  let details: GitCommitDetails
  let files: [CommitPatch.File]
  let workspace: Workspace
  let tab: CommitTab

  private var commit: GitCommit { details.commit }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(commit.subject)
        .font(.title3.weight(.semibold))
        .textSelection(.enabled)
      if !details.body.isEmpty {
        Text(details.body)
          .font(.callout)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      if !commit.refs.isEmpty {
        HStack(spacing: 4) {
          ForEach(commit.refs, id: \.self) { RefBadge(ref: $0) }
        }
      }
      VStack(alignment: .leading, spacing: 4) {
        LabeledContent("Author") {
          Text(
            "\(commit.author) · \(commit.date.formatted(date: .abbreviated, time: .shortened))"
          )
          .help(commit.authorEmail)
        }
        if details.committer != commit.author {
          LabeledContent("Committed by") {
            Text(
              "\(details.committer) · \(details.committed.formatted(date: .abbreviated, time: .shortened))"
            )
          }
        }
        LabeledContent("Commit") {
          HStack(spacing: 4) {
            Text(commit.hash).font(.callout.monospaced()).textSelection(.enabled)
            Button("Copy Hash", systemImage: "doc.on.doc") { copy(commit.hash) }
              .labelStyle(.iconOnly)
              .buttonStyle(.borderless)
              .help("Copy the commit’s hash")
          }
        }
        if !commit.parents.isEmpty {
          LabeledContent(commit.isMerge ? "Parents" : "Parent") {
            HStack(spacing: 8) {
              ForEach(commit.parents, id: \.self) { parent in
                Button(String(parent.prefix(7))) {
                  workspace.openCommit(
                    CommitTab.Source(hash: parent, subject: "", folder: tab.source.folder))
                }
                .buttonStyle(.link)
                .font(.callout.monospaced())
                .help("Open commit \(String(parent.prefix(7)))")
              }
            }
          }
        }
      }
      .font(.callout)
      .foregroundStyle(.secondary)
      HStack(spacing: 8) {
        Text(
          files.count == 1
            ? String(localized: "1 file changed")
            : String(localized: "\(files.count) files changed"))
        DiffCountsView(
          added: files.reduce(0) { $0 + $1.added }, removed: files.reduce(0) { $0 + $1.removed })
        if commit.isMerge {
          Text("against its first parent")
            .foregroundStyle(.secondary)
        }
      }
      .font(.callout)
    }
  }

  private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
}

/// A changed file's line in a commit's tab: a click folds or unfolds its diff.
private struct CommitFileHeader: View {
  let file: CommitPatch.File
  let isFolded: Bool
  /// The file in the checkout now, if it is there.
  let url: URL?
  let toggle: () -> Void
  let open: (URL) -> Void

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "chevron.right")
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.secondary)
        .rotationEffect(.degrees(isFolded ? 0 : 90))
        .frame(width: 10)
      Text(letter)
        .font(.callout.monospaced().weight(.semibold))
        .foregroundStyle(color)
        .frame(width: 12)
      Text(file.path)
        .font(.callout.monospaced())
        .lineLimit(1)
        .truncationMode(.head)
      if let oldPath = file.oldPath {
        Text("← \(oldPath)")
          .font(.callout.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.head)
      }
      Spacer(minLength: 8)
      if !file.isBinary {
        DiffCountsView(added: file.added, removed: file.removed)
      }
      if let url {
        Button("Open", systemImage: "arrow.up.forward.square") { open(url) }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .help("Open the file as it is now")
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .background(.background.secondary)
    .overlay(alignment: .top) { Divider() }
    .contentShape(Rectangle())
    .onTapGesture(perform: toggle)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { toggle() }
    .accessibilityIdentifier("commitTab.file")
  }

  private var letter: String {
    switch file.status {
    case .added: "A"
    case .deleted: "D"
    case .renamed: "R"
    case .modified: "M"
    }
  }

  private var color: Color {
    switch file.status {
    case .added: .green
    case .deleted: .red
    case .renamed: .blue
    case .modified: .orange
    }
  }
}

/// A branch, remote branch, tag or HEAD on a commit, as the History pane and a commit's tab
/// label one.
struct RefBadge: View {
  let ref: GitRefLabel
  var compact = false

  var body: some View {
    HStack(spacing: 3) {
      Image(systemName: symbol)
        .font(.system(size: compact ? 8 : 9, weight: .semibold))
      Text(compact ? Self.shortened(ref.name) : ref.name)
        .lineLimit(1)
    }
    .font(compact ? .caption2 : .caption)
    .padding(.horizontal, 5)
    .padding(.vertical, 1)
    .foregroundStyle(ref.isHead ? Color.white : tint)
    .background(
      Capsule().fill(ref.isHead ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.15)))
    )
    // Whole, as the subject beside it gives way: a badge cut to its first letter says
    // nothing.
    .fixedSize()
    .help(help)
  }

  /// A long name cut in its middle, to keep a row's badges narrow.
  static func shortened(_ name: String, to length: Int = 18) -> String {
    guard name.count > length else { return name }
    let half = (length - 1) / 2
    return name.prefix(half) + "…" + name.suffix(length - 1 - half)
  }

  private var symbol: String {
    switch ref.kind {
    case .branch: "arrow.triangle.branch"
    case .remote: "cloud"
    case .tag: "tag"
    case .head: "smallcircle.filled.circle"
    }
  }

  private var tint: Color {
    switch ref.kind {
    case .branch, .head: .accentColor
    case .remote: .purple
    case .tag: .orange
    }
  }

  private var help: String {
    switch ref.kind {
    case .branch:
      ref.isHead
        ? String(localized: "\(ref.name), checked out") : String(localized: "Branch \(ref.name)")
    case .remote: String(localized: "Remote branch \(ref.name)")
    case .tag: String(localized: "Tag \(ref.name)")
    case .head: String(localized: "HEAD, detached")
    }
  }
}

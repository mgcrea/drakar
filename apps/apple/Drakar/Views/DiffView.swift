import DrakarKit
import SwiftUI

/// A file change as the extension shows one: removed lines red, added lines green,
/// unchanged runs folded.
struct FileChangeView: View {
  let change: FileChange
  @Environment(\.sessionFolder) private var sessionFolder
  @Environment(\.openInEditor) private var openInEditor

  /// Inside the session's folder, the path from there; elsewhere, from home.
  private var displayedPath: String {
    ContentView.abbreviated(change.path, relativeTo: sessionFolder)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Image(
          systemName: change.isDeleted ? "trash" : change.isNewFile ? "doc.badge.plus" : "doc.text")
        Text(displayedPath)
          .font(.callout.monospaced())
          .lineLimit(1)
          .truncationMode(.head)
        if let movedTo = change.movedTo {
          Text("→ \(URL(filePath: movedTo).lastPathComponent)")
            .font(.callout.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer()
        DiffCountsView(added: change.addedCount, removed: change.removedCount)
        if let openInEditor {
          Button("Open", systemImage: "arrow.up.forward.square") {
            openInEditor(URL(filePath: change.path))
          }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .help("Open in the editor")
        }
      }
      .font(.callout)
      ForEach(Array(change.diffs.enumerated()), id: \.offset) { _, lines in
        DiffLinesView(lines: lines)
      }
    }
  }
}

/// Added and removed line counts (`+N −M`), shared between a collapsed tool card and its diff.
struct DiffCountsView: View {
  let added: Int
  let removed: Int

  var body: some View {
    HStack(spacing: 6) {
      Text(verbatim: "+\(added)").foregroundStyle(.green)
      Text(verbatim: "\u{2212}\(removed)").foregroundStyle(.red)
    }
    .font(.callout.monospacedDigit())
    .fixedSize()
    .accessibilityElement(children: .combine)
  }
}

struct DiffLinesView: View {
  let lines: [DiffLine]

  var body: some View {
    // Vertical only, with long lines wrapping: in a horizontal scroll view every row
    // shrinks to its text and the added and removed tints stop short of the edge.
    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
          DiffLineRow(line: line)
        }
      }
      .padding(.vertical, 4)
    }
    .frame(maxHeight: 320)
    .fixedSize(horizontal: false, vertical: true)
    .background(.background.tertiary, in: RoundedRectangle(cornerRadius: 6))
  }
}

/// One line of a diff: its marker, its text, and the tint of an added or removed line; in a
/// changed file's tab, its numbers in the old and the new file first.
struct DiffLineRow: View {
  let line: DiffLine
  var numbers: DiffLineNumbers? = nil
  /// Digits each number is given room for, so the columns line up down the file.
  var numberWidth = 0
  /// A click on the new number: the file opened at that line.
  var openLine: ((Int) -> Void)? = nil

  var body: some View {
    switch line.kind {
    case .gap(let count):
      Text("⋯ \(count) unchanged lines")
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
    case .context, .added, .removed:
      HStack(spacing: 0) {
        if let numbers {
          number(numbers.old)
          number(numbers.new)
            .onTapGesture {
              if let line = numbers.new { openLine?(line) }
            }
            .help(numbers.new.map { String(localized: "Open the file at line \($0)") } ?? "")
        }
        Text(Self.marker(line.kind))
          .frame(width: 18)
          .foregroundStyle(.secondary)
        Text(line.text.isEmpty ? " " : line.text)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .font(.callout.monospaced())
      .padding(.trailing, 8)
      .background(Self.background(line.kind))
    }
  }

  private func number(_ value: Int?) -> some View {
    Text(value.map(String.init) ?? "")
      .foregroundStyle(.tertiary)
      .frame(width: CGFloat(numberWidth) * 7.5 + 12, alignment: .trailing)
      .accessibilityHidden(true)
  }

  private static func marker(_ kind: DiffLine.Kind) -> String {
    switch kind {
    case .added: "+"
    case .removed: "−"
    case .context, .gap: ""
    }
  }

  private static func background(_ kind: DiffLine.Kind) -> Color {
    switch kind {
    case .added: .green.opacity(0.15)
    case .removed: .red.opacity(0.15)
    case .context, .gap: .clear
    }
  }
}

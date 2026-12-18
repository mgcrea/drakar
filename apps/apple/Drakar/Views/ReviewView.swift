import DrakarKit
import SwiftUI

/// The edits terminal sessions are waiting on, oldest first, each to accept or reject.
struct ReviewView: View {
  let bridge: IDEBridge

  var body: some View {
    Group {
      if bridge.pending.isEmpty {
        ContentUnavailableView(
          "Nothing to review", systemImage: "checkmark.circle",
          description: Text("Edits from Claude Code in a terminal appear here."))
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            ForEach(bridge.pending) { pendingDiff in
              PendingDiffCard(pendingDiff: pendingDiff, bridge: bridge)
            }
          }
          .padding(16)
        }
      }
    }
    .frame(minWidth: 520, minHeight: 320)
  }
}

private struct PendingDiffCard: View {
  let pendingDiff: IDEBridge.PendingDiff
  let bridge: IDEBridge
  @State private var isEditing = false
  /// The change as last shown, recomputed when editing ends.
  @State private var change: FileChange?

  private var fileURL: URL { URL(filePath: pendingDiff.diff.newFilePath) }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 2) {
          Text(
            pendingDiff.change.isNewFile
              ? "Create \(fileURL.lastPathComponent)?" : "Change \(fileURL.lastPathComponent)?"
          )
          .font(.headline)
          Text(source)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer()
        if pendingDiff.proposal.isDirty, !isEditing {
          Text("Edited").font(.caption).foregroundStyle(.secondary)
        }
        Button(isEditing ? "Show Changes" : "Edit") {
          if isEditing { change = pendingDiff.change }
          isEditing.toggle()
        }
        .help(
          isEditing
            ? "Back to the diff, with your edits" : "Change the proposal before accepting it"
        )
        .accessibilityIdentifier("review.edit")
        Button("Reject") { bridge.reject(pendingDiff) }
          .accessibilityIdentifier("review.reject")
        Button("Accept") { bridge.accept(pendingDiff) }
          .buttonStyle(.borderedProminent)
          // Not while a dictation runs or just ended: a Return meant for the composer never
          // accepts a change.
          .keyboardShortcut(
            pendingDiff.id == bridge.pending.first?.id && !VoiceCoordinator.shared.holdsReturn
              ? .defaultAction : nil
          )
          .accessibilityIdentifier("review.accept")
      }
      if isEditing {
        CodeTextView(document: pendingDiff.proposal) {}
          .frame(minHeight: 220, maxHeight: 420)
          .clipShape(RoundedRectangle(cornerRadius: 6))
      } else {
        FileChangeView(change: change ?? pendingDiff.change)
          .environment(\.sessionFolder, fileURL.deletingLastPathComponent())
      }
    }
    .padding(14)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
  }

  private var source: String {
    let folder = ContentView.abbreviated(fileURL.deletingLastPathComponent())
    if let pid = pendingDiff.claudePID {
      // String(pid): interpolating the number would group its digits ("17 591").
      return String(localized: "Claude Code in a terminal (pid \(String(pid))) · \(folder)")
    }
    return String(localized: "Claude Code in a terminal · \(folder)")
  }
}

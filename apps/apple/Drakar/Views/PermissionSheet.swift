import DrakarKit
import SwiftUI

/// "May Claude run this?" with the CLI's own "always allow" suggestions as extra buttons,
/// which is how the extension's "don't ask again" works.
struct PermissionSheet: View {
  let pending: Transcript.PendingPermission
  /// The runner the session runs on, by name; nil for this Mac's. A Write there is shown
  /// whole, for the file it replaces is there.
  var runner: String? = nil
  /// The tab the prompt belongs to, which voice binds a denial to with the request: two
  /// sessions' requests can share an id. Nil leaves the sheet out of voice's reach.
  var session: UUID? = nil
  let answer: (PermissionDecision) -> Void

  private var request: PermissionRequest { pending.request }

  /// An edit shown as the diffs it would make, one per file; a Write is diffed against the
  /// file as it is now, read once when the sheet appears.
  @State private var changes: [FileChange] = []

  private var isEdit: Bool { !changes.isEmpty }

  var body: some View {
    if let folder = request.trustedFolder {
      folderTrust(folder)
    } else {
      toolPermission
    }
  }

  /// Grok asking to trust the session's folder, which it remembers for every later session.
  private func folderTrust(_ folder: String) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Trust \(URL(filePath: folder).lastPathComponent) for Grok?")
        .font(.title3.weight(.semibold))
      Text(
        "Grok loads this folder's AGENTS.md, skills, hooks and MCP servers only once you trust it. Hooks and MCP servers run commands, so trust only a folder whose files you know. Grok remembers the trust for later sessions."
      )
      .fixedSize(horizontal: false, vertical: true)
      Label(folder, systemImage: "folder")
        .font(.callout)
        .foregroundStyle(.secondary)
      HStack {
        Spacer()
        Button("Don’t Trust") { answer(.deny(message: "The user did not trust this folder.")) }
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("permission.deny")
        Button("Trust") { answer(.allow(updatedInput: request.input)) }
          .accessibilityIdentifier("permission.allow")
      }
    }
    .padding(20)
    .frame(width: 460)
    .interactiveDismissDisabled()
  }

  private var toolPermission: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(
        isEdit
          ? "Apply this change?" : "Allow \(request.displayName ?? request.toolName)?"
      )
      .font(.title3.weight(.semibold))
      if let description = request.description, !description.isEmpty {
        Text(description)
      }
      if isEdit {
        ForEach(changes, id: \.path) { change in
          FileChangeView(change: change)
        }
        if let runner, let note = Self.runnerNote(for: request, on: runner) {
          Text(note)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("permission.onRunner")
        }
      } else {
        CodeBlock(text: request.summary.isEmpty ? request.input.prettyPrinted : request.summary)
      }
      if !isEdit, let path = request.blockedPath {
        Label(path, systemImage: "folder")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      if !request.parsedSuggestions.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(request.parsedSuggestions) { suggestion in
            Button(Self.title(suggestion, for: request)) {
              answer(.allow(updatedInput: request.input, updatedPermissions: [suggestion.raw]))
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("permission.suggestion.\(suggestion.id)")
          }
        }
      }
      HStack {
        Spacer()
        Button(isEdit ? "Reject" : "Deny") { answer(.deny(message: "The user denied this.")) }
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("permission.deny")
        Button(isEdit ? "Accept" : "Allow") { answer(.allow(updatedInput: request.input)) }
          // Not while a dictation runs or its key is held, nor for a moment after either
          // ends: a Return meant for the composer, or pressed to send on release, never allows
          // a tool.
          .keyboardShortcut(VoiceCoordinator.shared.holdsReturn ? nil : .defaultAction)
          .accessibilityIdentifier("permission.allow")
      }
    }
    .padding(20)
    .frame(width: isEdit ? 680 : 460)
    // Dictation that may say "deny" here is bound to this very sheet (`VoiceCoordinator`).
    .background(
      WindowReader { window in
        if let session {
          VoiceCoordinator.shared.permissionSheetShown(pending.requestID, of: session, in: window)
        }
      }
    )
    .interactiveDismissDisabled()
    .task(id: pending.requestID) { changes = Self.changes(for: request, onRunner: runner != nil) }
  }

  /// One change per file: a Codex patch can touch several. Claude's calls touch one, and a
  /// Write is diffed against the file on disk. On a runner the file is there: a Write shows
  /// its new content whole, neither a diff against this Mac's file at the same path nor said
  /// to be new (remote sessions spec §4). An Edit's own old and new strings still diff.
  static func changes(for request: PermissionRequest, onRunner: Bool = false) -> [FileChange] {
    guard case .fileChange(let path, let edits) = request.kind else { return [] }
    guard Set(edits.map(\.path)).count <= 1 else { return FileChange.each(edits: edits) }
    let writes = edits.contains { if case .write = $0.change { true } else { false } }
    if onRunner {
      guard var change = FileChange(path: path, edits: edits) else { return [] }
      if writes { change.isNewFile = false }
      return [change]
    }
    var existing: String?
    if writes {
      let url = URL(filePath: path)
      // A diff against a huge file is unreadable anyway; past 1 MB it shows as a new file.
      if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1_000_000 {
        existing = try? String(contentsOf: url, encoding: .utf8)
      }
    }
    return [FileChange(path: path, edits: edits, existing: existing)].compactMap { $0 }
  }

  /// Under a Write's content on `runner`: where it is written, and why there is no diff.
  static func runnerNote(for request: PermissionRequest, on runner: String) -> String? {
    guard case .fileChange(_, let edits) = request.kind,
      edits.contains(where: { if case .write = $0.change { true } else { false } })
    else { return nil }
    return String(
      localized:
        "Written on \(runner). The file there is not read from this Mac, so its whole new content shows, with no diff."
    )
  }

  /// A suggestion's button label. Codex's own wording names what its session-long yes covers.
  nonisolated static func title(_ suggestion: PermissionSuggestion, for request: PermissionRequest)
    -> String
  {
    let scope =
      suggestion.isPersistent
      ? String(localized: "from now on") : String(localized: "for this session")
    switch suggestion.kind {
    case .addRules(let rules):
      return String(localized: "Always allow \(rules.joined(separator: ", ")) \(scope)")
    case .addDirectories(let directories):
      let names = directories.map { URL(filePath: $0).lastPathComponent }.joined(separator: ", ")
      return String(localized: "Allow access to \(names) \(scope)")
    case .setMode("acceptEdits"):
      return String(localized: "Accept all edits \(scope)")
    case .setMode(let mode):
      return String(localized: "Switch to \(mode) mode \(scope)")
    case .codexDecision:
      return request.toolName == "Shell"
        ? String(localized: "Allow, and don't ask again for this command")
        : String(localized: "Allow, and don't ask again for these files")
    case .agyOption(_, let name):
      return name.isEmpty ? String(localized: "Always allow") : name
    case .other(let type):
      return String(localized: "Allow (\(type)) \(scope)")
    }
  }
}

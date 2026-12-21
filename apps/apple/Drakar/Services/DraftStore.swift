import CryptoKit
import DrakarKit
import Foundation

import struct DrakarKit.Attachment

/// What was typed and attached in a tab and not sent.
nonisolated struct StoredDraft: Codable, Equatable, Sendable {
  var text: String
  var attachments: [Attachment] = []
  /// Since when no tab has shown it, its session having none.
  var waitingSince: Date?

  /// How long one waits for its session's tab: nothing shows it meanwhile.
  static let longestWait: TimeInterval = 30 * 24 * 3600

  var isEmpty: Bool {
    text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty
  }
}

/// A tab never started, kept only for its draft: no session id names it, and
/// `StoredProject` holds nothing of it.
nonisolated struct StoredNewSession: Codable, Equatable, Sendable {
  var id: UUID
  var agent: AgentKind
  var folder: String
  var account: ClaudeAccount?
  var name: String?
  var mode: PermissionMode?
  var model: String?
  var effort: String?
  var serviceTier: String?
  var isStarred: Bool?
  var isSelected: Bool?
  /// Nil for a tab with no team: a new one would take the default team.
  var team: UUID?
  var draft: StoredDraft
}

/// The unsent text and attachments of one project's tabs.
nonisolated struct StoredDrafts: Codable, Equatable, Sendable {
  /// By session id, or by `forkKey` for a fork that ran no turn.
  var sessions: [String: StoredDraft] = [:]
  var new: [StoredNewSession] = []

  var isEmpty: Bool { sessions.isEmpty && new.isEmpty }

  /// Forks share their original's id until their first turn, so `StoredFork.draftID` names one.
  static func forkKey(_ id: UUID) -> String { "fork:\(id.uuidString)" }
}

/// The drafts of each project, in files of the app's own: a crash or a quit keeps them.
/// Not in `StoredProject`: every project's is one value in `UserDefaults`, written again at
/// each change, and an attachment can be 30 MB. A project's attachments have their own file,
/// so that typing rewrites the text alone.
nonisolated final class DraftStore: Sendable {
  /// None under tests, which would write among the person's own.
  static let shared: DraftStore? =
    AppEnvironment.isHostingTests
    ? nil
    : DraftStore(
      directory: URL.applicationSupportDirectory.appending(
        path: "io.mgcrea.Drakar/\(folderName)", directoryHint: .isDirectory))

  #if DEBUG
    private static let folderName = "Drafts-dev"
  #else
    private static let folderName = "Drafts"
  #endif

  private let directory: URL
  /// Files are written off the main actor, in the order they were asked.
  private let queue = DispatchQueue(label: "io.mgcrea.Drakar.drafts", qos: .utility)

  init(directory: URL) { self.directory = directory }

  private func files(_ project: String) -> (text: URL, attachments: URL) {
    let name = SHA256.hash(data: Data(project.utf8)).map { String(format: "%02x", $0) }.joined()
    return (
      directory.appending(path: "\(name).json"),
      directory.appending(path: "\(name).attachments.json")
    )
  }

  /// What was kept for `project` (`ProjectMemory.path`), once what was asked before is written.
  func drafts(for project: String) -> StoredDrafts {
    let files = files(project)
    return queue.sync {
      guard let data = try? Data(contentsOf: files.text),
        var drafts = try? JSONDecoder().decode(StoredDrafts.self, from: data)
      else { return StoredDrafts() }
      guard let data = try? Data(contentsOf: files.attachments),
        let attachments = try? JSONDecoder().decode([String: [Attachment]].self, from: data)
      else { return drafts }
      for key in drafts.sessions.keys {
        drafts.sessions[key]?.attachments = attachments[key] ?? []
      }
      for index in drafts.new.indices {
        drafts.new[index].draft.attachments = attachments[drafts.new[index].id.uuidString] ?? []
      }
      return drafts
    }
  }

  /// `withAttachments` false when they are as last written.
  func save(_ drafts: StoredDrafts, for project: String, withAttachments: Bool) {
    let files = files(project)
    queue.async { [directory] in
      try? FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      var text = drafts
      var attachments: [String: [Attachment]] = [:]
      for (key, draft) in drafts.sessions where !draft.attachments.isEmpty {
        attachments[key] = draft.attachments
        text.sessions[key]?.attachments = []
      }
      for (index, new) in drafts.new.enumerated() where !new.draft.attachments.isEmpty {
        attachments[new.id.uuidString] = new.draft.attachments
        text.new[index].draft.attachments = []
      }
      // First, so that no text is ever kept without what was attached to it.
      if withAttachments {
        Self.write(attachments.isEmpty ? nil : attachments, to: files.attachments)
      }
      Self.write(text.isEmpty ? nil : text, to: files.text)
    }
  }

  /// Returns once everything asked is on disk.
  func flush() { queue.sync {} }

  private static func write(_ value: (some Encodable)?, to file: URL) {
    guard let value else {
      try? FileManager.default.removeItem(at: file)
      return
    }
    guard let data = try? JSONEncoder().encode(value),
      (try? data.write(to: file, options: .atomic)) != nil
    else { return }
    try? FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: file.path(percentEncoded: false))
  }
}

/// Writes a project's drafts as they change, at most every `delay`: apart from
/// `StoredProjectTracker`, so that typing does not work the whole window out again.
@MainActor final class DraftKeeper {
  static let delay: Duration = .milliseconds(500)

  private weak var project: Project?
  private let store: DraftStore
  private let key: String
  private var written: StoredDrafts
  private var pending: Task<Void, Never>?
  private var isClosed = false

  /// `kept`: what the store has now.
  init(project: Project, store: DraftStore, key: String, kept: StoredDrafts) {
    self.project = project
    self.store = store
    self.key = key
    written = kept
    follow()
  }

  /// The window goes: what it holds is on disk once this returns, and nothing after is.
  func close() {
    guard !isClosed else { return }
    pending?.cancel()
    pending = nil
    follow()
    isClosed = true
    store.flush()
  }

  private func follow() {
    guard !isClosed, let project else { return }
    let drafts = withObservationTracking {
      project.draftsToKeep
    } onChange: { [weak self] in
      Task { @MainActor in self?.schedule() }
    }
    guard drafts != written else { return }
    let attachmentsChanged = Self.attachments(of: drafts) != Self.attachments(of: written)
    written = drafts
    store.save(drafts, for: key, withAttachments: attachmentsChanged)
  }

  private func schedule() {
    guard pending == nil, !isClosed else { return }
    pending = Task { [weak self] in
      try? await Task.sleep(for: Self.delay)
      guard !Task.isCancelled, let self else { return }
      pending = nil
      follow()
    }
  }

  /// By id: an attachment never changes.
  private static func attachments(of drafts: StoredDrafts) -> [String: [UUID]] {
    var ids = drafts.sessions.mapValues { $0.attachments.map(\.id) }
    for new in drafts.new { ids[new.id.uuidString] = new.draft.attachments.map(\.id) }
    return ids.filter { !$0.value.isEmpty }
  }
}

extension Project {
  /// What the window's tabs have unsent, and what waits for its session's tab.
  var draftsToKeep: StoredDrafts {
    var kept = StoredDrafts(sessions: unclaimedDrafts)
    for item in sessions {
      let session = item.session
      let draft = StoredDraft(text: item.unsentText, attachments: item.attachments)
      if let id = item.sessionID {
        if !draft.isEmpty { kept.sessions[id] = draft }
      } else if session.resuming != nil {
        // A fork: its text is in `StoredFork`.
        if !item.attachments.isEmpty {
          kept.sessions[StoredDrafts.forkKey(item.draftID)] = StoredDraft(
            text: "", attachments: item.attachments)
        }
      } else if !draft.isEmpty, !session.isReadOnly, !session.readsOnly {
        kept.new.append(
          StoredNewSession(
            id: item.draftID, agent: session.agent,
            folder: session.folder.path(percentEncoded: false),
            account: session.accountPick, name: session.name, mode: session.modePick,
            model: session.modelPick, effort: session.effortPick,
            serviceTier: session.serviceTierPick, isStarred: item.isStarred ? true : nil,
            isSelected: item.id == selectedID ? true : nil, team: item.teamID, draft: draft))
      }
    }
    return kept
  }

  /// `new`'s tab again, as it was picked and typed.
  func restored(_ new: StoredNewSession) -> ProjectSession {
    let session = AgentSession(
      folder: URL(filePath: new.folder, directoryHint: .isDirectory),
      agent: runner == nil ? new.agent : .claude, account: runner == nil ? new.account : nil)
    if let name = new.name { session.rename(to: name) }
    if let mode = new.mode { session.setMode(mode) }
    if let model = new.model { session.setModel(model) }
    if let effort = new.effort { session.setEffort(effort) }
    if let tier = new.serviceTier { session.setServiceTier(tier) }
    let item = make(session)
    item.draftID = new.id
    item.isStarred = new.isStarred == true
    if runner == nil, let team = new.team {
      // Not `restoreTeam`: with its team gone, a tab that never ran has none to be told of.
      item.teamID = teamStore.teams.first { $0.id == team }?.id
    }
    item.draft = new.draft.text
    item.attachments = new.draft.attachments
    return item
  }

  /// A draft kept for a session whose tab was not back yet (one still in its first turn, or
  /// only watched), once a tab opens on it.
  func claimDraft(for item: ProjectSession) {
    guard let id = item.sessionID, let kept = unclaimedDrafts.removeValue(forKey: id) else {
      return
    }
    item.draft = QueuedDraft(text: item.draft).text(before: kept.text)
    item.attachments += kept.attachments
  }
}

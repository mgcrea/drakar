import DrakarKit
import Foundation
import Testing

import struct DrakarKit.Attachment

@testable import Drakar

/// What is typed and not sent comes back with its window, after a quit or a crash.
@MainActor
@Suite("Kept drafts")
struct DraftStoreTests {
  private let folder = FileManager.default.temporaryDirectory
    .appending(path: "drafts-\(UUID().uuidString)", directoryHint: .isDirectory)
  private var store: DraftStore { DraftStore(directory: folder.appending(path: "Drafts")) }

  private func attachment(_ text: String = "notes") throws -> Attachment {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: "\(UUID().uuidString).txt")
    try Data(text.utf8).write(to: file)
    return try Attachment.file(at: file)
  }

  private func target(_ id: String, forks: Bool? = nil) -> ResumeTarget {
    ResumeTarget(
      sessionID: id, cwd: folder.path(percentEncoded: false),
      file: folder.appending(path: "\(id).jsonl").path(percentEncoded: false),
      accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false, forks: forks)
  }

  private func project(_ stored: StoredProject? = nil) -> Project {
    Project(folder: folder, restoring: stored, drafts: store)
  }

  private var files: [String] {
    (try? FileManager.default.contentsOfDirectory(
      atPath: folder.appending(path: "Drafts").path(percentEncoded: false))) ?? []
  }

  @Test func aStartedSessionsDraftComesBack() throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let stored = StoredProject(sessions: [target("a"), target("b")])
    let first = project(stored)
    let attached = try attachment()
    first.sessions[1].draft = "half a thought"
    first.sessions[1].attachments = [attached]
    first.stopAll()

    let second = project(stored)
    #expect(second.sessions.map(\.draft) == ["", "half a thought"])
    #expect(second.sessions[1].attachments.map(\.block) == [attached.block])
    // Sent, or emptied: nothing stays on disk.
    second.sessions[1].draft = ""
    second.sessions[1].attachments = []
    second.stopAll()
    #expect(files.isEmpty)
  }

  /// A crash runs no `stopAll`: what was typed is on disk shortly after.
  @Test func typingIsWrittenWithoutAQuit() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let stored = StoredProject(sessions: [target("a")])
    let first = project(stored)
    defer { first.stopAll() }
    first.sessions[0].draft = "typed"
    for _ in 0..<100 where files.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
    let key = ProjectMemory.path(of: folder, runner: nil)
    #expect(store.drafts(for: key).sessions == ["a": StoredDraft(text: "typed")])
    let mode =
      try FileManager.default.attributesOfItem(
        atPath: folder.appending(path: "Drafts/\(files[0])").path(percentEncoded: false))[
        .posixPermissions] as? Int
    #expect(mode == 0o600)
  }

  @Test func aTabNeverStartedComesBackAsPicked() throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = project(StoredProject(sessions: [target("a")]))
    let attached = try attachment()
    let new = first.newSession(agent: .codex, leadsDefaultTeam: false)
    new.session.setMode(.plan)
    new.session.setModel("gpt-x")
    new.draft = "a new idea"
    new.attachments = [attached]
    // Nothing typed, nothing kept.
    first.newSession(select: false)
    first.stopAll()

    let second = project(StoredProject(sessions: [target("a")]))
    #expect(second.sessions.count == 2)
    let back = try #require(second.sessions.last)
    #expect(back.draft == "a new idea")
    #expect(back.attachments.map(\.block) == [attached.block])
    #expect(back.session.agent == .codex)
    #expect(back.session.modePick == .plan)
    #expect(back.session.modelPick == "gpt-x")
    #expect(second.selectedID == back.id)
    second.stopAll()
  }

  /// Forks share their original's id: each takes its own back.
  @Test func anUnsentForksAttachmentsComeBack() throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let fork = target("a", forks: true)
    var stored = StoredProject(
      sessions: [target("a")],
      pendingForks: [
        StoredFork(target: fork, name: "one", draft: ""),
        StoredFork(target: fork, name: "two", draft: "old"),
      ])
    let first = project(stored)
    let attached = try attachment()
    first.sessions[0].draft = "original"
    first.sessions[2].draft = "fork"
    first.sessions[2].attachments = [attached]
    stored = first.stored
    // The first fork closed, and a crash before the drafts were written again.
    stored.pendingForks?.removeFirst()
    first.stopAll()

    let second = project(stored)
    #expect(second.sessions.map(\.draft) == ["original", "fork"])
    #expect(second.sessions.map(\.attachments.count) == [0, 1])
    second.stopAll()
  }

  /// A session with no tab at the launch keeps its draft until one opens on it.
  @Test func aDraftWaitsForItsSessionsTab() throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = project(StoredProject(sessions: [target("a")]))
    first.sessions[0].draft = "wait for me"
    first.stopAll()

    let without = project()
    without.stopAll()
    let second = project()
    #expect(second.attach(target("a")).draft == "wait for me")
    #expect(second.unclaimedDrafts.isEmpty)
    second.stopAll()
  }

  @Test func aDraftWaitsAMonthAtMost() {
    defer { try? FileManager.default.removeItem(at: folder) }
    let key = ProjectMemory.path(of: folder, runner: nil)
    // One store: `flush` waits for its own writes alone.
    let store = store
    let days: (Double) -> Date = { .now.addingTimeInterval(-$0 * 24 * 3600) }
    store.save(
      StoredDrafts(sessions: [
        "old": StoredDraft(text: "gone", waitingSince: days(31)),
        "recent": StoredDraft(text: "kept", waitingSince: days(29)),
      ]), for: key, withAttachments: true)
    store.flush()
    let project = project()
    #expect(project.unclaimedDrafts.keys.sorted() == ["recent"])
    project.stopAll()
    #expect(store.drafts(for: key).sessions.keys.sorted() == ["recent"])
  }

  /// Closing a tab is agreeing to lose its draft.
  @Test func aClosedTabsDraftGoes() {
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = project(StoredProject(sessions: [target("a"), target("b")]))
    first.sessions[0].draft = "not worth keeping"
    first.closeTab(first.sessions[0])
    first.stopAll()
    #expect(files.isEmpty)
  }

  /// Words waiting for a usage limit to reset are the person's draft again.
  @Test func aHeldResumesWordsAreKept() {
    defer { try? FileManager.default.removeItem(at: folder) }
    let stored = StoredProject(sessions: [target("a"), target("b")])
    let first = project(stored)
    first.sessions[0].holdResume("then do this", until: .now.addingTimeInterval(3600)) {}
    // Closing the tab asks first, as for any draft.
    #expect(first.hasUnsent(first.sessions[0]))
    first.sessions[1].holdResume(
      ProjectSession.resumeText, until: .now.addingTimeInterval(3600)
    ) {}
    first.stopAll()
    #expect(project(stored).sessions.map(\.draft) == ["then do this", ""])
  }
}

import DrakarKit
import Foundation
import Testing

@testable import Drakar

@MainActor
@Suite("A session moved or forked into another folder")
struct FolderMovesTests {

  private let root: URL

  init() throws {
    root = FileManager.default.temporaryDirectory.appending(
      path: "drakar-folder-moves-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  private func target(movedFrom: String?) -> ResumeTarget {
    var target = ResumeTarget(
      sessionID: "s1", cwd: root.path(percentEncoded: false),
      file: root.appending(path: "s1.jsonl").path(percentEncoded: false),
      accountDirectory: root.path(percentEncoded: false), accountIsDefault: false)
    target.movedFrom = movedFrom
    return target
  }

  /// The note goes to the agent; the target kept for the window never holds it, so a
  /// relaunch does not say it again.
  @Test func theMoveIsNotedOnceAndNeverStored() {
    ClaudeChoice.$testSuite.withValue(ScratchDefaults.name()) {
      let session = AgentSession(folder: root, resuming: target(movedFrom: "/work/old"))
      #expect(session.folderNote?.contains("/work/old") == true)
      #expect(session.folderNote?.contains(root.path(percentEncoded: false)) == true)
      #expect(session.savedTarget?.movedFrom == nil)
      #expect(session.resuming?.movedFrom == nil)
      #expect(AgentSession(folder: root, resuming: target(movedFrom: nil)).folderNote == nil)
    }
  }

  /// A relaunch before the next prompt still tells the agent: the note is kept by id. A
  /// fork of it is a session of its own, told only of its own move.
  @Test func aKeptNoteOutlivesTheTab() {
    ClaudeChoice.$testSuite.withValue(ScratchDefaults.name()) {
      FolderNotes.keep(from: "/work/old", sessionID: "s1")
      #expect(
        AgentSession(folder: root, resuming: target(movedFrom: nil)).folderNote?
          .contains("/work/old") == true)
      var fork = target(movedFrom: nil)
      fork.forks = true
      #expect(AgentSession(folder: root, resuming: fork).folderNote == nil)
      FolderNotes.clear(sessionID: "s1")
      #expect(AgentSession(folder: root, resuming: target(movedFrom: nil)).folderNote == nil)
    }
  }

  /// The first prompt carries it ahead of the text as a `<system-reminder>`, which the
  /// transcript reads back as no part of the person's message.
  @Test func theFirstPromptCarriesTheNote() async throws {
    try await ClaudeChoice.$testSuite.withValue(ScratchDefaults.name()) {
      try await firstPromptCarriesTheNote()
    }
  }

  private func firstPromptCarriesTheNote() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    FolderNotes.keep(from: "/work/old", sessionID: "s1")
    let fake = root.appending(path: "claude")
    try Data("#!/bin/sh\ncat > \"$0.stdin\"\n".utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    try Data(
      (#"{"type":"user","cwd":"/work/old","message":{"role":"user","content":"Begin"}}"# + "\n")
        .utf8
    ).write(to: root.appending(path: "s1.jsonl"))
    let session = AgentSession(folder: root, resuming: target(movedFrom: "/work/old"))
    session.executableOverride = fake
    await session.loadHistory()
    session.send("Carry on")
    defer { session.stop() }
    #expect(session.folderNote == nil)
    #expect(FolderNotes.from(sessionID: "s1") == nil)
    let written = fake.appendingPathExtension("stdin")
    var prompt: String?
    for _ in 0..<50 {
      let text = (try? String(contentsOf: written, encoding: .utf8)) ?? ""
      prompt = text.split(separator: "\n").map(String.init).first { $0.contains("Carry on") }
      if prompt != nil { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    let line = try #require(prompt)
    #expect(line.contains("<system-reminder>"))
    #expect(line.contains("/work/old"))
    #expect(
      line.range(of: "<system-reminder>")!.lowerBound < line.range(of: "Carry on")!.lowerBound)
  }

  /// A fork into another folder not yet prompted, then a relaunch: the restored fork still
  /// tells the agent where it came from.
  @Test func aPendingForkKeepsItsNoteAcrossARelaunch() {
    ClaudeChoice.$testSuite.withValue(ScratchDefaults.name()) {
      var fork = target(movedFrom: "/work/old")
      fork.forks = true
      let project = Project(folder: root)
      project.attach(fork)
      let stored = project.stored
      #expect(stored.pendingForks?.count == 1)
      let restored = Project(folder: root, restoring: stored)
      let note = restored.sessions.first?.session.folderNote
      #expect(note?.contains("/work/old") == true)
    }
  }

  /// A first prompt whose process never started gives its note back: to the next prompt,
  /// and by id for a relaunch.
  @Test func aFailedStartKeepsTheNote() async throws {
    try await ClaudeChoice.$testSuite.withValue(ScratchDefaults.name()) {
      defer { try? FileManager.default.removeItem(at: root) }
      FolderNotes.keep(from: "/work/old", sessionID: "s1")
      let session = AgentSession(folder: root, resuming: target(movedFrom: nil))
      session.executableOverride = root.appending(path: "no-such-claude")
      session.send("Carry on")
      #expect(session.folderNote == nil)
      // The start fails a few steps after the phase says so (history, then the launch).
      for _ in 0..<50 where session.folderNote == nil {
        try await Task.sleep(for: .milliseconds(50))
      }
      guard case .failed = session.phase else {
        Issue.record("The start did not fail: \(session.phase)")
        return
      }
      #expect(session.folderNote?.contains("/work/old") == true)
      #expect(FolderNotes.from(sessionID: "s1") == "/work/old")
    }
  }

  /// A tab stopped while its first prompt waits for the process keeps the note too.
  @Test func aStopBeforeTheProcessKeepsTheNote() {
    ClaudeChoice.$testSuite.withValue(ScratchDefaults.name()) {
      FolderNotes.keep(from: "/work/old", sessionID: "s1")
      let session = AgentSession(folder: root, resuming: target(movedFrom: nil))
      session.executableOverride = root.appending(path: "no-such-claude")
      session.send("Carry on")
      session.stop()
      #expect(session.folderNote?.contains("/work/old") == true)
      #expect(FolderNotes.from(sessionID: "s1") == "/work/old")
    }
  }
}

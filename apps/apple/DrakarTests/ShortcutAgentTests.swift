import DrakarKit
import Foundation
import Testing

@testable import Drakar

/// A composer shortcut bound to another agent: where it runs, and what each route leaves.
@MainActor
@Suite("Shortcuts bound to an agent")
struct ShortcutAgentTests {

  private let folder: URL

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-shortcut-agent-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  private func cleanUp() {
    try? FileManager.default.removeItem(at: folder)
  }

  private func standIn(_ name: String, _ body: String) throws -> URL {
    let script = folder.appending(path: name)
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script
  }

  private func route(
    _ agent: AgentKind?, unstarted: Bool = false, option: Bool = false, runsHere: Bool = true,
    canLeave: Bool = true
  ) -> ShortcutRoute {
    ShortcutRoute.of(
      ComposerShortcut(kind: .skill, skill: "commit-task", agent: agent), sessionAgent: .claude,
      isUnstarted: unstarted, optionHeld: option, runsHere: runsHere, canLeave: canLeave)
  }

  @Test func theRouteFollowsTheBindingTheTabAndOption() {
    // Unbound, or bound to the session's own agent: here, whatever is held.
    #expect(route(nil, unstarted: true, option: true) == .here)
    #expect(route(.claude, unstarted: true, option: true) == .here)
    // A fresh tab becomes the agent's, ⌥ or not.
    #expect(route(.grok, unstarted: true) == .switchTab(.grok))
    #expect(route(.grok, unstarted: true, option: true) == .switchTab(.grok))
    // A started one runs it itself, and forks with ⌥ or when it cannot.
    #expect(route(.grok) == .here)
    #expect(route(.grok, option: true) == .fork(.grok))
    #expect(route(.grok, runsHere: false) == .fork(.grok))
    // Where nothing may leave (a runner, marked sessions): here.
    #expect(route(.grok, unstarted: true, option: true, canLeave: false) == .here)
  }

  @Test func anOlderShortcutReadsAsUnboundAndAnUnknownAgentToo() throws {
    let stored = """
      [{"label":"Commit","kind":"skill","skill":"commit-task"},
       {"label":"Later","kind":"prompt","prompt":"hi","agent":"someday"},
       {"label":"Grok","kind":"prompt","prompt":"hi","agent":"grok"}]
      """
    let shortcuts = ComposerShortcut.read(Data(stored.utf8))
    #expect(shortcuts.map(\.label) == ["Commit", "Later", "Grok"])
    #expect(shortcuts.map(\.agent) == [nil, nil, .grok])
    let again = ComposerShortcut.read(try JSONEncoder().encode(shortcuts))
    #expect(again.map(\.agent) == [nil, nil, .grok])
  }

  @Test func aFreshTabBecomesTheAgentsAndHoldsTheShortcut() async throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    let item = project.newSession(agent: .claude)
    let run = ShortcutRun(
      agent: .grok, text: "/commit-task ",
      prefill: SkillPrefill(text: "/commit-task ", hint: "[msg]"),
      sends: false, closes: true, title: "Commit")

    await project.runShortcut(run, from: item, route: .switchTab(.grok))

    #expect(project.tabs.count == 1)
    let replacement = try #require(project.selected)
    #expect(replacement.id != item.id)
    #expect(replacement.session.agent == .grok)
    #expect(replacement.draft == "/commit-task ")
    #expect(replacement.prefill?.hint == "[msg]")
    #expect(replacement.armedAutoClose)
    #expect(!replacement.session.status.hasEntries)
  }

  @Test func aForkTakesTheConversationBesideAndLeavesTheSessionAsItWas() async throws {
    defer { cleanUp() }
    _ = await AgentSession.environment.value
    let project = Project(folder: folder)
    defer { project.stopAll() }
    project.executableOverride = try standIn("claude", "cat > /dev/null")

    let transcriptFile = folder.appending(path: "s1.jsonl")
    try Data(
      [
        #"{"type":"user","cwd":"/tmp","message":{"role":"user","content":"Fix the login bug"}}"#,
        #"{"type":"assistant","message":{"id":"m1","type":"message","role":"assistant","model":"claude-opus-5-5","content":[{"type":"text","text":"Fixed in Auth.swift."}],"stop_reason":"end_turn"}}"#,
        #"{"type":"custom-title","customTitle":"Login bug","sessionId":"s1"}"#,
      ].joined(separator: "\n").appending("\n").utf8
    ).write(to: transcriptFile)
    let target = ResumeTarget(
      sessionID: "s1", cwd: folder.path(percentEncoded: false),
      file: transcriptFile.path(percentEncoded: false),
      accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false)
    let item = project.attach(target)
    await item.session.loadHistory()
    await item.session.spawn()
    try #require(item.session.isProcessRunning)

    let run = ShortcutRun(
      agent: .codex, text: "/commit-task", prefill: nil, sends: true, closes: true,
      title: "Commit")
    await project.runShortcut(run, from: item, route: .fork(.codex))

    #expect(item.session.isProcessRunning)
    #expect(item.session.agent == .claude)
    #expect(project.tabs.map(\.id).first == item.id)
    let child = try #require(project.selected)
    #expect(project.tabs.count == 2)
    #expect(project.tabs.last?.id == child.id)
    #expect(child.session.agent == .codex)
    #expect(child.session.name == "Commit · Login bug")
    #expect(child.startedBy?.sessionID == "s1")
    #expect(child.followUp?.text == "/commit-task")
    #expect(child.earlier.isEmpty)
    let sent = try #require(child.session.transcript.lastPrompt)
    guard case .prompt(let text) = sent.kind else {
      Issue.record("Expected the handover prompt")
      return
    }
    #expect(text.contains("held with Claude Code"))
    #expect(sent.attachments.map(\.name) == ["handover.md"])
  }

  /// A handover turn that did not end cleanly leaves the shortcut in the composer, unsent.
  @Test func aFollowUpAfterAnUncleanTurnWaitsInTheComposer() throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    let item = project.newSession(agent: .codex)
    item.followUp = ShortcutRun(
      agent: .codex, text: "/commit-task", prefill: nil, sends: true, closes: true,
      title: "Commit")

    #expect(!project.followUpTurnEnded(item))
    #expect(item.followUp == nil)
    #expect(item.draft == "/commit-task")
    #expect(item.armedAutoClose)
    #expect(!item.session.status.hasEntries)
    #expect(!project.followUpTurnEnded(item))
  }

  @Test func aForkRefusedIsSaidWhereItWasAsked() async throws {
    defer { cleanUp() }
    let project = Project(folder: folder)
    let item = project.newSession(agent: .claude)
    item.session.isReadOnly = true
    let run = ShortcutRun(
      agent: .grok, text: "/commit-task", prefill: nil, sends: true, closes: false,
      title: "Commit")

    let forked = await project.forkShortcut(run, from: item)

    #expect(forked == nil)
    #expect(project.tabs.count == 1)
    let notice = item.session.transcript.entries.last.flatMap { entry -> String? in
      if case .notice(let text) = entry.kind { text } else { nil }
    }
    #expect(notice?.contains("Couldn't run the shortcut with Grok") == true)
  }
}

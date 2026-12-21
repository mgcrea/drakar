import DrakarKit
import DrakarMCP
import Foundation
import SwiftUI
import Testing

@testable import Drakar

/// The sessions a session set going, as its agents pill counts them and its agent map lists
/// them (docs/superpowers/specs/2026-11-30-started-sessions-in-agent-map-design.md).
@MainActor
@Suite("Sessions a session started")
struct ChildSessionsTests {
  private let folder: URL
  private let suite = ScratchDefaults.name()

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-children-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  private func cleanUp() {
    try? FileManager.default.removeItem(at: folder)
    ScratchDefaults.discard(suite)
  }

  private func target(_ id: String, lines: [String]) throws -> ResumeTarget {
    let file = folder.appending(path: "\(id).jsonl")
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
    return ResumeTarget(
      sessionID: id, cwd: folder.path(percentEncoded: false),
      file: file.path(percentEncoded: false),
      accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false)
  }

  /// A finished session that started `children` through `drakar_start_session`, Claude Code's
  /// way: the structured content alone as each result.
  private func parent(
    _ id: String, starting children: [String], readOnly: Bool = true, delegated: Bool = false
  ) throws
    -> ResumeTarget
  {
    var lines = [#"{"type":"user","cwd":"/tmp","message":{"role":"user","content":"Hand it off"}}"#]
    let tool = delegated ? "drakar_delegate" : "drakar_start_session"
    let role = delegated ? #""role":"implementation","# : ""
    for (index, child) in children.enumerated() {
      lines += [
        #"{"type":"assistant","message":{"id":"m-\#(index)","type":"message","role":"assistant","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"t-\#(index)","name":"mcp__local-drakar__\#(tool)","input":{\#(role)"folder":"/tmp","prompt":"Do part \#(index)","agent":"codex"}}],"stop_reason":"tool_use"}}"#,
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t-\#(index)","content":"{\"session\":{\"id\":\"\#(child)\",\"agent\":\"codex\",\"readOnly\":\#(readOnly),\"title\":\"Part \#(index)\"}}"}]}}"#,
      ]
    }
    lines.append(
      #"{"type":"assistant","message":{"id":"m-end","type":"message","role":"assistant","model":"claude-opus-5-5","content":[{"type":"text","text":"Started them."}],"stop_reason":"end_turn"}}"#
    )
    return try target(id, lines: lines)
  }

  private func finished(_ id: String, prompt: String) throws -> ResumeTarget {
    try target(
      id,
      lines: [
        #"{"type":"user","cwd":"/tmp","message":{"role":"user","content":"\#(prompt)"}}"#,
        #"{"type":"assistant","message":{"id":"a-\#(id)","type":"message","role":"assistant","model":"claude-opus-5-5","content":[{"type":"text","text":"Done."}],"stop_reason":"end_turn"}}"#,
      ])
  }

  @Test func writableDelegateGroupsUntilSelectedOrPinned() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      let window = UUID()
      OpenSessions.shared.register(project, window: window)
      defer { OpenSessions.shared.unregister(window: window) }
      let lead = project.attach(
        try parent("lead", starting: ["delegate"], readOnly: false, delegated: true))
      let worker = project.attach(try finished("delegate", prompt: "Edit"))
      await lead.session.loadHistory()
      project.select(lead)
      #expect(project.visibleTabs.map(\.id) == [lead.id])
      #expect(project.children(of: lead).first?.role == "implementation")
      #expect(project.canPinChild(worker))
      // The phone folds the same child under the same row.
      #expect(project.foldParent(of: worker)?.tab === lead)
      #expect(project.foldParent(of: worker)?.role == "implementation")
      #expect(project.foldParent(of: lead) == nil)
      #expect(ChildTabGroup(project: project, parent: lead)?.summary.total == 1)
      #expect(ChildTabGroup(nativeAgentsOf: lead, in: project) == nil)
      project.select(worker)
      #expect(project.visibleTabs.count == 2)
      worker.isChildPinned = true
      project.select(lead)
      #expect(project.visibleTabs.count == 2)
      worker.isChildPinned = false
      #expect(project.visibleTabs.map(\.id) == [lead.id])
      project.remove(lead)
      #expect(project.visibleTabs.map(\.id) == [worker.id])
    }
  }

  @Test func stripGroupsReadOnlyStartsAndUsesVisibleOrder() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      let lead = project.attach(try parent("lead", starting: ["worker"]))
      let worker = project.attach(try finished("worker", prompt: "Inspect"))
      let next = project.attach(try parent("next", starting: ["writer"], readOnly: false))
      let writer = project.attach(try finished("writer", prompt: "Edit"))
      await lead.session.loadHistory()
      await next.session.loadHistory()
      project.select(lead)
      #expect(project.tabs.map(\.id) == [lead.id, worker.id, next.id, writer.id])
      #expect(project.visibleTabs.map(\.id) == [lead.id, next.id, writer.id])
      #expect(project.canPinChild(worker))
      #expect(!project.canPinChild(writer))
      #expect(project.foldParent(of: worker)?.tab === lead)
      #expect(project.foldParent(of: worker).map { $0.role == nil } == true)
      #expect(project.foldParent(of: writer) == nil)
      #expect(project.neighbour(of: lead) === next)
      project.selectTab(at: 1)
      #expect(project.selected === next)
      project.selectTab(at: 8)
      #expect(project.selected === writer)
      project.select(worker)
      #expect(project.visibleTabs.count == 4)
      project.step(1, wrapping: true)
      #expect(project.selected === next)
      #expect(project.visibleTabs.count == 3)
      worker.isChildPinned = true
      #expect(project.visibleTabs.count == 4)
      worker.isChildPinned = false
      project.click(lead, .plain, inStrip: true)
      project.click(next, .extend, inStrip: true)
      #expect(project.marked == [lead.id, next.id])
      project.markAll(inStrip: true)
      #expect(!project.marked.contains(worker.id))
      project.clearMarks()
      SessionTabStrip.drop([writer.id.uuidString], onto: next, in: project)
      #expect(project.visibleTabs.map(\.id) == [lead.id, writer.id, next.id])
      project.closeToTheRight(of: lead)
      #expect(project.tabs.contains { $0 === worker })
      project.closeTab(lead)
      #expect(project.visibleTabs.contains { $0 === worker })
    }
  }

  @Test func popoverFitsOneChildAndBoundsLongLists() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      let window = UUID()
      OpenSessions.shared.register(project, window: window)
      defer { OpenSessions.shared.unregister(window: window) }
      let one = project.attach(try parent("one", starting: ["sized-0"]))
      let many = project.attach(try parent("many", starting: (1...20).map { "sized-\($0)" }))
      for id in ["sized-0"] + (1...20).map({ "sized-\($0)" }) {
        _ = project.attach(try finished(id, prompt: "Inspect"), showing: false)
      }
      await one.session.loadHistory()
      await many.session.loadHistory()
      #expect(ChildTabGroup(project: project, parent: one)?.summary.total == 1)
      #expect(ChildTabGroup(project: project, parent: many)?.summary.total == 20)
      let small = NSHostingView(rootView: ChildTabPopover(project: project, parent: one))
        .fittingSize
      let large = NSHostingView(rootView: ChildTabPopover(project: project, parent: many))
        .fittingSize
      #expect(small.width == large.width)
      #expect(small.height > 60)
      #expect(small.height < large.height)
      #expect(large.height < 450)
    }
  }

  /// Workers their lead closed leave the badge and fold in the popover; one whose tab is
  /// still open counts, whatever became of its process.
  @Test func endedWorkersLeaveTheBadge() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      let window = UUID()
      OpenSessions.shared.register(project, window: window)
      defer { OpenSessions.shared.unregister(window: window) }
      let gone = (1...200).map { "gone-\($0)" }
      let lead = project.attach(try parent("lead", starting: gone + ["kept"]))
      await lead.session.loadHistory()
      #expect(project.children(of: lead).count == 201)
      #expect(ChildTabGroup(project: project, parent: lead) == nil)

      _ = project.attach(try finished("kept", prompt: "Inspect"), showing: false)
      #expect(ChildTabGroup(project: project, parent: lead)?.summary.total == 1)
      let children = project.children(of: lead)
      #expect(children.current.map(\.id) == ["kept"])
      #expect(children.past.count == 200)
      #expect(children.past.first?.id == "gone-200")
      let height = NSHostingView(rootView: ChildTabPopover(project: project, parent: lead))
        .fittingSize.height
      #expect(height < 200)
    }
  }

  @Test func childrenToLookAtComeFirst() {
    var endedTab = child(.ended)
    endedTab.hasTab = true
    let children = [
      child(.ended), child(.idle), endedTab, child(.working), child(.background), child(.failed),
      child(.waiting), child(.working),
    ]
    #expect(
      children.current.map(\.state)
        == [.waiting, .working, .working, .failed, .idle, .background, .ended])
    #expect(children.current.last == endedTab)
    #expect(children.current[1] == children[3])
    #expect(children.past == [children[0]])
    #expect(AgentMap.Summary().adding(children).total == 7)
    #expect(!AgentMap.Summary().adding([child(.ended)]).hasAgents)
  }

  @Test func childDetailsOmitBlankFields() {
    var value = child(.waiting)
    value.role = "research"
    value.model = "  "
    value.accountName = "Work"
    value.routingNote = "Alternate route"
    #expect(value.detailLines.count == 3)
    #expect(value.detailLines.last == value.routingNote)
  }

  @Test func listsWhatTheTranscriptStartedResolvedAgainstTheWindows() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      let item = project.attach(try parent("p1", starting: ["open-child", "gone-child"]))
      let tab = project.attach(try finished("open-child", prompt: "Part zero, as its tab says"))
      await item.session.loadHistory()
      await tab.session.loadHistory()
      tab.workerRole = "research"
      let open = OpenSessions()
      open.register(project, window: UUID())

      let children = project.children(of: item, in: open)
      #expect(children.map(\.id) == ["open-child", "gone-child"])
      #expect(children.map(\.callID) == ["t-0", "t-1"])
      // In a tab: its own title and agent, and where its session stands.
      #expect(children[0].title == "Part zero, as its tab says")
      #expect(children[0].agent == .claude)
      #expect(children[0].state == ChildSession.State(tab.session))
      // Its delegated role and the model its session runs, read from its tab.
      #expect(children[0].role == "research")
      #expect(children[0].model == tab.session.runningModel)
      // In no window: what the start answered, ended.
      #expect(children[1].title == "Part 1")
      #expect(children[1].agent == .codex)
      #expect(children[1].readOnly)
      #expect(children[1].state == .ended)
      // This start supplied neither role nor model.
      #expect(children[1].role == nil)
      #expect(children[1].model == nil)
    }
  }

  /// A child a session host keeps with no tab (its tab closed mid-turn, or started in a
  /// folder with no window) is Background, or Waiting when it waits on the person, under the
  /// title its row has: never Ended while its process runs.
  @Test func aChildTheHostKeepsIsInTheBackground() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      let item = project.attach(try parent("p1", starting: ["held-a", "held-b", "gone"]))
      await item.session.loadHistory()
      let open = OpenSessions()
      open.register(project, window: UUID())
      func held(_ id: String, _ state: SessionState) -> Fleet.Entry {
        Fleet.Entry(
          bucket: state == .waiting ? .needsYou : .sleeping,
          row: SessionRow(
            id: id, title: "Row \(id)", agent: .grok, folder: "/tmp", state: state,
            place: .background))
      }

      let children = project.children(
        of: item, in: open, held: [held("held-a", .idle), held("held-b", .waiting)])
      #expect(children.map(\.state) == [.background, .waiting, .ended])
      #expect(children.map(\.title) == ["Row held-a", "Row held-b", "Part 2"])

      // Running in a terminal, in a folder no window has open: not over.
      let live = project.children(
        of: item, in: open, held: [],
        live: [LiveSession(pid: 1, sessionID: "gone", status: "busy", waitingFor: nil)])
      #expect(live.map(\.state) == [.ended, .ended, .background])
      #expect(live.current.map(\.id) == ["gone"])
    }
  }

  @Test func listsTheReviewersToo() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      let item = project.attach(try finished("s1", prompt: "Audit"))
      let reviewer = project.attach(try finished("r1", prompt: "Review it"), showing: false)
      await item.session.loadHistory()
      await reviewer.session.loadHistory()
      reviewer.reviewOf = item.id
      item.reviews = [ReviewLink(reviewerID: reviewer.id, agent: .claude, subject: .work)]

      let children = project.children(of: item, in: OpenSessions())
      #expect(children.map(\.id) == ["r1"])
      #expect(project.visibleTabs.map(\.id) == [item.id])
      #expect(project.childTab(children[0], of: item) === reviewer)
      #expect(project.canPinChild(reviewer))
      #expect(project.foldParent(of: reviewer)?.tab === item)
      #expect(project.foldParent(of: reviewer)?.role == "review")
      #expect(children.first?.origin == .review)
      #expect(children.first?.readOnly == true)
      // A reviewer is no team worker, but says the model it runs.
      #expect(children.first?.role == nil)
      #expect(children.first?.model == reviewer.session.runningModel)
      #expect(project.children(of: reviewer, in: OpenSessions()).isEmpty)

      // An earlier reviewer kept open (a draft in it) still says `reviewOf`: not listed.
      let earlier = project.attach(try finished("r0", prompt: "Review it"), showing: false)
      earlier.reviewOf = item.id
      #expect(project.children(of: item, in: OpenSessions()).map(\.id) == ["r1"])
      #expect(project.foldParent(of: earlier) == nil)
    }
  }

  /// A child's tab names its parent: a reviewer its origin, a started session the one whose
  /// call answered with its id, linked once the parent's history is read.
  @Test func aChildsTabNamesItsParent() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      let item = project.attach(try parent("p1", starting: ["open-child"]))
      let tab = project.attach(try finished("open-child", prompt: "Part zero"))
      let reviewer = project.attach(try finished("r1", prompt: "Review it"), showing: false)
      await item.session.loadHistory()
      await tab.session.loadHistory()
      let open = OpenSessions()
      open.register(project, window: UUID())
      #expect(project.parent(of: tab) == nil)
      #expect(project.parent(of: item) == nil)

      project.linkStarted(by: item, in: open)
      #expect(tab.startedBy == StartedBy(sessionID: "p1", title: "Hand it off"))
      let started = try #require(project.parent(of: tab))
      #expect(started == SessionParent(kind: .started, title: "Hand it off"))
      #expect(started.line == "Started by “Hand it off”")
      #expect(project.parentTab(of: tab, in: open)?.tab === item)
      // The parent names itself no parent; a link to it takes its title again, and a link
      // to another session is left alone.
      #expect(item.startedBy == nil)
      tab.startedBy = StartedBy(sessionID: "p1", title: "Older title")
      project.linkStarted(by: item, in: open)
      #expect(tab.startedBy?.title == "Hand it off")
      tab.startedBy = StartedBy(sessionID: "other", title: "Kept")
      project.linkStarted(by: item, in: open)
      #expect(tab.startedBy == StartedBy(sessionID: "other", title: "Kept"))

      reviewer.reviewOf = item.id
      #expect(
        project.parent(of: reviewer) == SessionParent(kind: .review, title: "Hand it off")
      )
      #expect(project.parentTab(of: reviewer, in: open)?.tab === item)
    }
  }

  /// A parent closed: its tab is gone, so the title kept with the link names it, and the
  /// link goes with the window, by the child's session id.
  @Test func aChildKeepsItsParentOnceItsTabCloses() async throws {
    defer { cleanUp() }
    try await ClaudeChoice.$testSuite.withValue(suite) {
      let project = Project(folder: folder)
      defer { project.stopAll() }
      let tab = project.attach(try finished("open-child", prompt: "Part zero"))
      await tab.session.loadHistory()
      tab.startedBy = StartedBy(sessionID: "gone-parent", title: "Hand it off")
      let open = OpenSessions()
      open.register(project, window: UUID())

      #expect(
        project.parent(of: tab) == SessionParent(kind: .started, title: "Hand it off"))
      #expect(project.parentTab(of: tab, in: open) == nil)
      #expect(
        project.storedStartedBy
          == ["open-child": StartedBy(sessionID: "gone-parent", title: "Hand it off")])
      #expect(SessionParent(kind: .started, title: nil).line == "Started by another session")

      let restored = Project(folder: folder, restoring: project.stored)
      defer { restored.stopAll() }
      let again = try #require(restored.sessions.first { $0.sessionID == "open-child" })
      #expect(again.startedBy == StartedBy(sessionID: "gone-parent", title: "Hand it off"))

      // Closed and opened again in the window, it names its parent again.
      project.closeTab(tab)
      project.reopenClosedTab()
      let reopened = try #require(project.sessions.first { $0.sessionID == "open-child" })
      #expect(reopened !== tab)
      #expect(reopened.startedBy == StartedBy(sessionID: "gone-parent", title: "Hand it off"))
    }
  }

  private func child(_ state: ChildSession.State) -> ChildSession {
    ChildSession(
      id: UUID().uuidString, origin: .review, title: "x", agent: nil, readOnly: false, state: state)
  }

  @Test func thePillCountsChildrenBesideSubagents() {
    let none = AgentMap.Summary()
    #expect(none.adding([]) == none)
    #expect(!none.adding([]).hasAgents)

    let ended = none.adding([child(.ended), child(.idle)])
    #expect(ended.hasAgents)
    #expect(ended.working == 0)
    #expect(ended.state == .idle)

    let working = AgentMap.Summary(total: 1, working: 1, state: .running)
      .adding([child(.working), child(.waiting)])
    #expect(working.total == 3)
    #expect(working.working == 3)
    #expect(working.state == .waiting)

    #expect(none.adding([child(.failed)]).state == .failed)
    let mixed = none.adding([child(.failed), child(.working)])
    #expect(mixed.state == .running)
    #expect(mixed.hasFailure)
  }

  @Test func thePillsHelpSaysWhatItsDotSays() {
    let idle = AgentMap.Summary()
    #expect(AgentsPill.help(own: idle, children: [child(.working)]) == AgentMap.State.running.help)
    let failedEarlier = AgentMap.Summary(total: 1, working: 0, state: .failed)
    #expect(
      AgentsPill.help(own: failedEarlier, children: [child(.working)])
        == AgentMap.State.running.help)
    #expect(AgentsPill.help(own: idle, children: [child(.waiting)]).hasPrefix("A session this one"))
    #expect(AgentsPill.help(own: idle, children: []) == AgentMap.State.idle.help)
  }

  @Test func theHelpNamesAWaitingChildOnlyWhenNoSubagentWaits() {
    let waitingSubagent = AgentMap.Summary(total: 1, working: 1, state: .waiting)
    #expect(!waitingSubagent.childWaits([child(.waiting)]))
    #expect(AgentMap.Summary().childWaits([child(.waiting)]))
    #expect(!AgentMap.Summary().childWaits([child(.working)]))
  }
}

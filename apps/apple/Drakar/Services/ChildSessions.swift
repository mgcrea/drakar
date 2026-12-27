import AppKit
import DrakarKit
import DrakarMCP

/// A session another one set going: one its agent started through Drakar's MCP server
/// (`StartedSession`, read from its transcript), or its Review's reviewer. Its agents pill
/// counts it and its agent map lists it beside the subagents
/// (docs/superpowers/specs/2026-11-30-started-sessions-in-agent-map-design.md).
struct ChildSession: Identifiable, Equatable {
  enum Origin: Equatable {
    /// Started by the `drakar_start_session` call with this id.
    case started(callID: String)
    case review
  }

  /// Where it stands, read from the session itself each time it is asked.
  enum State: Equatable {
    /// A permission, a question or a form waits on the person.
    case waiting
    case working
    /// Its last turn failed.
    case failed
    /// Open, its turn over: its reply waits for the session that started it.
    case idle
    /// Running with no window of Drakar's holding it as a tab: in the session host, or in
    /// another app.
    case background
    /// Ended, or never open in a window here.
    case ended
  }

  /// The child's session id; a reviewer without one yet goes by its tab's.
  let id: String
  var origin: Origin
  var title: String
  var agent: AgentKind?
  var readOnly: Bool
  var state: State
  var accountName: String? = nil
  var routingNote: String? = nil
  /// The team role a lead delegated it (`drakar_delegate`); nil for any other start.
  var role: String? = nil
  /// The live model when known, otherwise the one reported at launch.
  var model: String? = nil

  /// A window holds it as a tab, so it can be shown even once its process ended.
  var hasTab = false

  /// Over, with no tab left to show: a worker its lead closed. The parent's transcript names
  /// it for good, so the lists fold these and the counts leave them out.
  var isPast: Bool { state == .ended && !hasTab }

  /// What the pill counts: working, or waiting on the person mid-turn.
  var isWorking: Bool { state == .working || state == .waiting }

  /// The started call whose card the parent's transcript shows.
  var callID: String? {
    if case .started(let call) = origin { call } else { nil }
  }
}

extension [ChildSession] {
  /// Those not over yet, the ones to look at first: waiting on the person, at work, failed,
  /// then the rest, oldest first in each.
  var current: [ChildSession] {
    let open = filter { !$0.isPast }
    return ChildSession.State.byUrgency.flatMap { state in open.filter { $0.state == state } }
  }

  /// Those that are over, the newest first.
  var past: [ChildSession] { filter(\.isPast).reversed() }
}

extension ChildSession.State {
  fileprivate static let byUrgency: [Self] = [
    .waiting, .working, .failed, .idle, .background, .ended,
  ]

  /// A tab's session, as `SessionMCPSource.state(of:)` folds it: no process first, then
  /// waiting on the person, then a turn.
  @MainActor init(_ session: AgentSession) {
    if session.isStarted, !session.isProcessRunning, !session.waitsForHost {
      self = .ended
    } else if session.status.isWaitingOnPerson {
      self = .waiting
    } else if session.status.isWorking {
      self = .working
    } else if session.status.lastTurn?.outcome == .failed {
      self = .failed
    } else {
      self = .idle
    }
  }
}

extension AgentMap.Summary {
  /// The pill's summary with the sessions `children` counted in: a child waiting on the
  /// person turns the dot blue as a subagent's permission does. One that is over counts for
  /// nothing: a long-lived lead names hundreds.
  func adding(_ children: [ChildSession]) -> AgentMap.Summary {
    let children = children.filter { !$0.isPast }
    guard !children.isEmpty else { return self }
    let waiting = state == .waiting || children.contains { $0.state == .waiting }
    let working = self.working > 0 || children.contains(where: \.isWorking)
    let failed = hasFailure || children.contains { $0.state == .failed }
    return AgentMap.Summary(
      total: total + children.count, working: self.working + children.count(where: \.isWorking),
      state: AgentMap.state(waiting: waiting, working: working, failed: failed), hasFailure: failed)
  }

  /// Only a child, no subagent, waits on the person: the pill's help says so.
  func childWaits(_ children: [ChildSession]) -> Bool {
    state != .waiting && children.contains { $0.state == .waiting }
  }
}

/// What a row of the agent map does with a child.
struct ChildSessionActions {
  var open: (ChildSession) -> Void
  /// Nil for a child it can't open: ended and in no window.
  var canOpen: (ChildSession) -> Bool
  var stop: (ChildSession) -> Void
  var end: (ChildSession) -> Void
}

extension Project {
  /// The sessions `item` set going, oldest first: those its agent started, then its
  /// reviewers.
  /// `held`: what the toolbar's fleet last read, the sessions a host keeps with no window.
  func children(
    of item: ProjectSession, in open: OpenSessions = .shared,
    held: [Fleet.Entry]? = nil, live: [LiveSession]? = nil
  ) -> [ChildSession] {
    let startedSessions = item.session.status.startedSessions
    // Read only for a session that started some: whoever asks follows them from then on.
    let held = startedSessions.isEmpty ? [] : held ?? Fleet.shared.entries
    let live = startedSessions.isEmpty ? [] : live ?? SessionMonitor.shared.liveSessions
    // Looked up once for all: a lead's children times every window's tabs was the pill's
    // whole cost on each redraw.
    let rows = startedSessions.isEmpty ? [:] : open.ownRows()
    let liveIDs = Set(live.map(\.sessionID))
    let started = startedSessions.map { started in
      let place = Self.place(of: started.sessionID, in: open, held: held, rows: rows)
      var child = ChildSession(
        id: started.sessionID, origin: .started(callID: started.callID),
        title: started.title ?? String(localized: "Session"),
        agent: started.agent.flatMap(AgentKind.init(rawValue:)), readOnly: started.readOnly,
        state: .ended, role: started.role, model: started.model)
      switch place {
      case .window(_, let tab):
        child.state = ChildSession.State(tab.session)
        if tab.isContinuing, child.state == .ended || child.state == .idle {
          child.state = .working
        }
        child.hasTab = true
        if let title = tab.knownTitle { child.title = title }
        child.agent = tab.session.agent
        child.accountName = tab.session.effectiveAccount?.name
        child.routingNote = tab.routingNote
        child.role = tab.workerRole ?? started.role
        child.model = tab.session.runningModel ?? started.model
      case .elsewhere(_, let summary):
        child.state = .background
        if let title = summary.title { child.title = title }
      case .held(let entry):
        child.state = entry.row.state == .waiting ? .waiting : .background
        if let title = entry.row.title { child.title = title }
      case nil:
        // Running in a terminal or VS Code, in a folder no window here has open: not over,
        // though nothing here can show it.
        if liveIDs.contains(started.sessionID) { child.state = .background }
      }
      return child
    }
    // The round's reviewers: an earlier one kept open (a draft in it) still says
    // `reviewOf`, as `origin(of:)` knows.
    let reviewers = reviewers(of: item).filter { $0.reviewOf == item.id }
      .map { reviewer in
        ChildSession(
          id: reviewer.sessionID ?? reviewer.id.uuidString, origin: .review,
          title: reviewer.knownTitle ?? String(localized: "Review"), agent: reviewer.session.agent,
          readOnly: true, state: ChildSession.State(reviewer.session),
          accountName: reviewer.session.effectiveAccount?.name,
          model: reviewer.session.runningModel, hasTab: true)
      }
    return started + reviewers
  }

  /// The row's actions, on `item`'s children.
  func childActions(of item: ProjectSession) -> ChildSessionActions {
    ChildSessionActions(
      open: { [weak self] child in self?.open(child, of: item) },
      canOpen: { [weak self] child in self?.canOpen(child, of: item) ?? false },
      stop: { [weak self] child in
        self?.tab(of: child, from: item)?.tab.session.interrupt()
      },
      end: { [weak self] child in
        if let (owner, tab) = self?.tab(of: child, from: item) {
          owner.end(tab)
        } else if case .held? = Self.place(of: child.id) {
          Task {
            if await !SessionMCPSource().endHeld(child.id) { NSSound.beep() }
            await Fleet.shared.read()
          }
        }
      })
  }

  private enum Place {
    case window(Project, ProjectSession)
    /// Kept by this Mac's or the runner's session host with no window: a tab closed while
    /// it worked, or a start in a folder with no window open.
    case held(Fleet.Entry)
    case elsewhere(Project, SessionSummary)
  }

  /// A window's own row first; else one a session host keeps with no window, as the
  /// toolbar's fleet last read it (every few seconds, and on any change a window shows);
  /// else a project listing it live elsewhere, which can open it.
  /// Only a session a process holds is listed live (`SessionSummary.live`), so the windows'
  /// groups, dear to work out, are looked through for those alone: an ended child, the usual
  /// end of a hand-off, costs a redraw of the pill no more than its id's lookup.
  private static func place(
    of sessionID: String, in open: OpenSessions = .shared,
    held: [Fleet.Entry] = Fleet.shared.entries, rows: [String: (Project, ProjectSession)]? = nil
  ) -> Place? {
    if let (owner, tab) = rows.map({ $0[sessionID] }) ?? open.locate(sessionID) {
      return .window(owner, tab)
    }
    if let entry = held.first(where: {
      $0.id == sessionID && $0.row.place == .background
    }) {
      return .held(entry)
    }
    guard SessionMonitor.shared.liveSessions.contains(where: { $0.sessionID == sessionID })
    else { return nil }
    for project in open.projects.values {
      if let summary = project.groups.elsewhere.first(where: {
        $0.sessionID == sessionID && $0.live != nil
      }) {
        return .elsewhere(project, summary)
      }
    }
    return nil
  }

  /// The tab holding `child`: a reviewer in this window, else wherever a window holds it.
  private func tab(of child: ChildSession, from item: ProjectSession) -> (
    owner: Project, tab: ProjectSession
  )? {
    if child.origin == .review {
      return reviewers(of: item).first { reviewer in
        reviewer.reviewOf == item.id && (reviewer.sessionID ?? reviewer.id.uuidString) == child.id
      }.map { (self, $0) }
    }
    return OpenSessions.shared.locate(child.id).map { ($0.0, $0.1) }
  }

  private func canOpen(_ child: ChildSession, of item: ProjectSession) -> Bool {
    // Already looked for when it was listed: hundreds of ended rows need no second search.
    if child.isPast { return false }
    if tab(of: child, from: item) != nil { return true }
    switch Self.place(of: child.id) {
    case .elsewhere?, .held?: return true
    case .window?, nil: return false
    }
  }

  /// Its tab shown and its window brought forward, as a notification's click does; one
  /// running elsewhere opened there as its sidebar row would.
  private func open(_ child: ChildSession, of item: ProjectSession) {
    let project: Project
    if let (owner, tab) = tab(of: child, from: item) {
      owner.select(tab)
      project = owner
    } else if case .elsewhere(let owner, let summary)? = Self.place(of: child.id) {
      owner.openElsewhere(summary)
      project = owner
    } else if case .held(let entry)? = Self.place(of: child.id) {
      // Taken back into its project's window and brought forward, as the fleet's list does.
      Fleet.shared.show(entry)
      return
    } else {
      return
    }
    NSApp.activate()
    project.workspace.window?.makeKeyAndOrderFront(nil)
  }
}

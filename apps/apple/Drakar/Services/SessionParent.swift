import AppKit
import DrakarKit

/// The session that started this one through Drakar's MCP server (`drakar_start_session`),
/// kept on the child's tab and with its window, so that the tab still says so once the
/// parent's tab is closed. Its title is the parent's when last seen: the tab reads it alone,
/// as looking the parent up would read every session's status and redraw the tab with any.
struct StartedBy: Codable, Equatable {
  var sessionID: String
  var title: String?
}

/// What a child's tab says of the session that set it going: its reviewer's origin, or the
/// session whose `drakar_start_session` call started it.
struct SessionParent: Equatable {
  enum Kind: Equatable {
    case review
    case started
  }

  var kind: Kind
  /// The parent's title; nil when it is closed and its title was never seen.
  var title: String?

  /// The tab's tooltip line, and its accessibility label's.
  var line: String {
    switch (kind, title) {
    case (.review, let title?): String(localized: "Review of “\(title)”")
    case (.review, nil): String(localized: "Review")
    case (.started, let title?): String(localized: "Started by “\(title)”")
    case (.started, nil): String(localized: "Started by another session")
    }
  }

  /// The parent as a sidebar row's detail line names it, behind an arrow.
  var name: String {
    switch (kind, title) {
    case (_, let title?): title
    case (.review, nil): String(localized: "Review")
    case (.started, nil): String(localized: "Another session")
    }
  }
}

extension Project {
  /// The session that set `item` going, as its tab names it; nil for one the person started.
  func parent(of item: ProjectSession) -> SessionParent? {
    if let originID = item.reviewOf {
      let origin = sessions.first { $0.id == originID }
      return SessionParent(kind: .review, title: origin?.knownTitle)
    }
    return item.startedBy.map { SessionParent(kind: .started, title: $0.title) }
  }

  /// The tab holding `item`'s parent, in this window or another.
  func parentTab(
    of item: ProjectSession, in open: OpenSessions = .shared
  ) -> (owner: Project, tab: ProjectSession)? {
    if let originID = item.reviewOf, let origin = sessions.first(where: { $0.id == originID }) {
      return (self, origin)
    }
    guard let startedBy = item.startedBy, let (owner, tab) = open.locate(startedBy.sessionID)
    else { return nil }
    return (owner, tab)
  }

  /// Shows `item`'s parent's tab and brings its window forward.
  func showParent(of item: ProjectSession) {
    guard let (owner, tab) = parentTab(of: item) else { return }
    owner.select(tab)
    NSApp.activate()
    owner.workspace.window?.makeKeyAndOrderFront(nil)
  }

  /// Names `parent` on the tabs of the sessions it started, its title as now: a child not
  /// linked yet (a start whose caller was not told apart, two asking alike) gets the link,
  /// and one linked to it takes its title again. Run as its started sessions change, its
  /// history read included, and as its turns end.
  func linkStarted(by parent: ProjectSession, in open: OpenSessions = .shared) {
    guard let parentID = parent.sessionID else { return }
    let link = StartedBy(sessionID: parentID, title: parent.knownTitle)
    for started in parent.session.status.startedSessions {
      guard let (_, child) = open.locate(started.sessionID), child !== parent,
        child.startedBy == nil || child.startedBy?.sessionID == parentID,
        child.startedBy != link
      else { continue }
      child.startedBy = link
    }
  }

  /// Points the children of what `item` continues (a provider move's earlier sessions) at
  /// `item`'s own id, once it has one.
  func relinkChildren(to item: ProjectSession, in open: OpenSessions = .shared) {
    guard let id = item.sessionID else { return }
    let earlier = Set(item.earlier.compactMap { $0.target?.sessionID })
    guard !earlier.isEmpty else { return }
    for project in open.projects.values {
      for child in project.sessions {
        guard let link = child.startedBy, earlier.contains(link.sessionID) else { continue }
        child.startedBy = StartedBy(sessionID: id, title: item.knownTitle ?? link.title)
      }
    }
  }

  /// The links to keep between launches, by the child's session id.
  var storedStartedBy: [String: StartedBy] {
    var links: [String: StartedBy] = [:]
    for item in held {
      guard let id = item.session.savedTarget?.sessionID, let link = item.startedBy else {
        continue
      }
      links[id] = link
    }
    return links
  }
}

extension Project {
  /// The tab of this window `item` folds under on the tab strip (`visibleTabs`), and the role
  /// it plays there: a reviewer under the session it reviews (`review`), a read-only or
  /// role-tagged start under the session that started it (its role, nil for a plain
  /// read-only one), a team worker under its lead before the lead's start lists it, while
  /// that lead is at work. Nil for a session the person started, for one started writable
  /// with no role, which stands on its own, and for one followed from another app here
  /// (`isWatching`). The phone folds the same children under their parent's row.
  func foldParent(of item: ProjectSession) -> (tab: ProjectSession, role: String?)? {
    guard !item.isWatching else { return nil }
    if let origin = origin(of: item) { return (origin, "review") }
    let ids = item.allIDs
    if !ids.isEmpty {
      for parent in sessions where parent !== item {
        if let start = parent.session.status.startedSessions.first(where: {
          ids.contains($0.sessionID) && ($0.readOnly || $0.role != nil)
        }) {
          return (parent, start.role)
        }
      }
    }
    if let role = item.workerRole, let leadID = item.teamLeadTab,
      let lead = sessions.first(where: { $0.memberID == leadID }), lead !== item,
      lead.session.isAtWork
    {
      return (lead, role)
    }
    return nil
  }

  func canPinChild(_ item: ProjectSession) -> Bool {
    foldParent(of: item) != nil
  }

  /// Pinning applies to this window. A child in another window already has a tab there.
  func childTab(_ child: ChildSession, of parent: ProjectSession) -> ProjectSession? {
    switch child.origin {
    case .review:
      return reviewers(of: parent).first {
        $0.reviewOf == parent.id && ($0.sessionID ?? $0.id.uuidString) == child.id
      }
    case .started:
      return sessions.first { $0.sessionID == child.id }
        ?? sessions.first { $0.continuation.replaced.contains(child.id) }
    }
  }
}

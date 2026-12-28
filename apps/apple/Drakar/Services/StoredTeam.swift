import DrakarKit
import Foundation

/// A tab's place in a team, kept between launches: agents still mid-turn in the session host
/// go on calling with the member IDs they were given (`ProjectSession.memberID`), so the rows
/// that come back must answer to them, with the same links between lead and workers.
///
/// Every field but `member` is optional, and what another version may name differently is a
/// plain string: a value that failed to decode would lose every project's memory
/// (`ProjectMemory`).
struct StoredTeamSeat: Codable, Equatable {
  var member: UUID
  /// The tab is found by its process in the session host first, which a session that has not
  /// said its id yet has, then by its session.
  var process: String?
  var session: String?

  /// The team it leads. `StoredProject.teamSelections` leaves out a lead in its first turn.
  var selection: StoredTeamSelection?
  var pendingPanels: [StoredReviewPanel]?
  /// The notes still open, with their ids: an answer names one.
  var openNotes: [TeamNote]?
  /// The team its notes are from, when another was picked since.
  var notesTeam: UUID?

  var role: String?
  var lead: UUID?
  var delegatedTeam: UUID?
  var cleanup: String?
  var cleanupLead: UUID?
  var closeWithLead: UUID?
  var startsAskFirst: Bool?
  /// `ProjectSession.storedSuccess`.
  var succeeded: Bool?
  var startedBy: StartedBy?
  var panel: StoredReviewPanel?
  /// Its role's footing: a read-only worker resumed after a relaunch could write otherwise.
  var readsOnly: Bool?
  var reviewerBypass: Bool?
  /// `ProjectSession.workerChoice`, and what its `continuation` tells the lead.
  var choice: String?
  var replaced: [String]?
  var continued: [String]?
  var isPersons: Bool?

  var inbox: TeamInbox.Stored?
}

/// The seat of a tab closed in a window still open, with its panels themselves: each writes its
/// whole file, so a second one read back from it would undo what the first is told.
struct ClosedSeat {
  var seat: StoredTeamSeat
  var panel: (ReviewPanel, Int)?
  var pendingPanels: [ReviewPanel]
}

/// A panel's file, and the reviewer's place in it.
struct StoredReviewPanel: Codable, Equatable {
  var id: UUID
  var directory: String
  var index: Int?

  init(_ panel: ReviewPanel, index: Int? = nil) {
    id = panel.id
    directory = panel.directory.path(percentEncoded: false)
    self.index = index
  }
}

extension ProjectSession {
  /// `isNamed`: another tab's seat names this one, as a lead without a team is by the
  /// sessions that close with it.
  func storedTeamSeat(isNamed: Bool) -> StoredTeamSeat? {
    let selection = storedTeamSelection
    guard isNamed || selection != nil || workerRole != nil || closeWithLeadID != nil else {
      return nil
    }
    let process = session.hostID ?? session.heldElsewhere
    let sessionID = session.sessionID
    guard process != nil || sessionID != nil else { return nil }
    let panels = pendingPanels.map { StoredReviewPanel($0) }
    let notes = teamActivity.outstanding
    return StoredTeamSeat(
      member: memberID, process: process, session: sessionID, selection: selection,
      pendingPanels: panels.isEmpty ? nil : panels, openNotes: notes.isEmpty ? nil : notes,
      notesTeam: notesTeam,
      role: workerRole, lead: teamLeadTab, delegatedTeam: delegatedTeam,
      cleanup: workerCleanup?.rawValue, cleanupLead: cleanupLeadID,
      closeWithLead: closeWithLeadID, startsAskFirst: startsAskFirst ? true : nil,
      succeeded: storedSuccess, startedBy: startedBy,
      panel: panelSeat.map { StoredReviewPanel($0.0, index: $0.1) },
      readsOnly: workerRole != nil && session.readsOnly ? true : nil,
      reviewerBypass: workerRole != nil && session.reviewerBypass ? true : nil,
      choice: workerChoice,
      replaced: continuation.replaced.isEmpty ? nil : continuation.replaced,
      continued: continuation.steps.isEmpty ? nil : continuation.steps,
      isPersons: isPersons ? true : nil,
      inbox: teamInbox.stored)
  }

  /// Its newest turn ended on a reply, though tasks it started may run on.
  var hasReplied: Bool {
    let transcript = session.transcript
    return !session.status.isRunning && transcript.turnEnd == .completed
      && transcript.closingText != nil
  }

  /// A row back from a relaunch with no process says how its last turn ended only by its
  /// history, not read until it is shown. Any other's transcript is live.
  var hasUnreadHistory: Bool {
    session.phase == .idle && session.resuming != nil && !session.hasLoadedHistory
  }

  func readRestoredHistory() async {
    guard hasUnreadHistory else { return }
    await session.loadHistory()
  }

  /// Takes `row`'s place in its team, on the row that takes its place in the window
  /// (`Project.adopt`): a session the host held comes back as a new row.
  func carryTeam(from row: ProjectSession) {
    memberID = row.memberID
    teamID = row.teamID
    notesTeam = row.notesTeam
    needsSoloNotice = row.needsSoloNotice
    lastPromptTeam = row.lastPromptTeam
    workerRole = row.workerRole
    teamLeadTab = row.teamLeadTab
    delegatedTeam = row.delegatedTeam
    workerCleanup = row.workerCleanup
    cleanupLeadID = row.cleanupLeadID
    closeWithLeadID = row.closeWithLeadID
    startsAskFirst = row.startsAskFirst
    panelSeat = row.panelSeat
    pendingPanels = row.pendingPanels
    routingNote = row.routingNote
    workerChoice = row.workerChoice
    continuation = row.continuation
    isPersons = row.isPersons
    if row.workerRole != nil {
      if row.session.readsOnly { session.readsOnly = true }
      if row.session.reviewerBypass { session.reviewerBypass = true }
    }
    teamInbox = row.teamInbox
    teamActivity = row.teamActivity
  }
}

extension Project {
  /// The seats to keep between launches: the members of the window's teams, the tabs those
  /// name, and the seats whose tabs are not back yet.
  var storedTeamSeats: [StoredTeamSeat] {
    guard runner == nil else { return [] }
    let held = held
    var named = Set(waitingSeats.flatMap { [$0.lead, $0.closeWithLead].compactMap(\.self) })
    for item in held {
      named.formUnion([item.teamLeadTab, item.closeWithLeadID].compactMap(\.self))
    }
    return held.compactMap { $0.storedTeamSeat(isNamed: named.contains($0.memberID)) }
      + waitingSeats
  }

  /// Gives `item` its seat back, if one waits for its process or its session.
  func claimTeamSeat(for item: ProjectSession) {
    guard !waitingSeats.isEmpty else { return }
    let process = item.session.hostID ?? item.session.heldElsewhere
    let sessionID = item.session.sessionID
    guard
      let index = waitingSeats.firstIndex(where: { $0.process != nil && $0.process == process })
        ?? waitingSeats.firstIndex(where: { $0.session != nil && $0.session == sessionID })
    else { return }
    take(waitingSeats.remove(at: index), for: item)
  }

  /// A tab going from this window, for one opened on its session again. Not its end with the
  /// lead's turn: the person who opens it again wants it open.
  func keepSeat(of item: ProjectSession) {
    // A preview never took its session's seat.
    guard runner == nil, !item.isWatching, let id = item.session.sessionID else { return }
    let member = item.memberID
    let isNamed =
      sessions.contains { $0.teamLeadTab == member || $0.closeWithLeadID == member }
      || closedSeats.values.contains { $0.seat.lead == member || $0.seat.closeWithLead == member }
    var seat = item.storedTeamSeat(isNamed: isNamed)
    seat?.process = nil
    seat?.panel = nil
    seat?.pendingPanels = nil
    seat?.cleanupLead = nil
    closedSeats[id] = seat.map {
      ClosedSeat(
        seat: $0, panel: item.hasReplied ? nil : item.panelSeat, pendingPanels: item.pendingPanels)
    }
  }

  /// A preview of a session whose tab closed here says which team it led. The seat waits for
  /// `takeOver`: looking at a session must not end what its team still asks.
  func showClosedSeat(on item: ProjectSession) {
    guard let id = item.sessionID, let closed = closedSeats[id] else { return }
    item.restoreTeam(closed.seat.selection, store: teamStore)
  }

  /// Gives `item`, opened on a session whose tab closed in this window, that tab's seat.
  func claimClosedSeat(for item: ProjectSession) {
    guard let id = item.sessionID,
      let closed = closedSeats.removeValue(forKey: id)
    else { return }
    take(closed.seat, for: item)
    item.panelSeat = closed.panel
    item.pendingPanels = closed.pendingPanels
    // Those that left meanwhile answer no more.
    let present = sessions + [item]
    item.teamActivity.know(present)
    item.teamActivity.keepMembers(Set(present.map(\.memberID)))
  }

  private func take(_ seat: StoredTeamSeat, for item: ProjectSession) {
    item.memberID = seat.member
    item.startedBy = item.startedBy ?? seat.startedBy
    item.workerRole = seat.role
    item.teamLeadTab = seat.lead
    item.delegatedTeam = seat.delegatedTeam
    item.workerCleanup = seat.cleanup.flatMap(WorkerCleanup.init(rawValue:))
    item.cleanupLeadID = seat.cleanupLead
    item.closeWithLeadID = seat.closeWithLead
    item.startsAskFirst = seat.startsAskFirst == true
    // One whose process the host kept has its log, which says.
    item.isOutcomeUnknown =
      item.session.agent != .claude && seat.succeeded != true && !item.session.isProcessRunning
      && item.session.hostID == nil
    if seat.readsOnly == true { item.session.readsOnly = true }
    if seat.reviewerBypass == true { item.session.reviewerBypass = true }
    item.workerChoice = seat.choice
    item.continuation.replaced = seat.replaced ?? []
    item.continuation.steps = seat.continued ?? []
    item.isPersons = seat.isPersons == true
    item.restoreTeam(seat.selection, store: teamStore)
    if let panel = seat.panel, let index = panel.index, let restored = reviewPanel(panel),
      restored.workers.indices.contains(index)
    {
      item.panelSeat = (restored, index)
    }
    item.pendingPanels = (seat.pendingPanels ?? []).compactMap(reviewPanel)
    // Its team deleted meanwhile, its workers may be at work still: `keepMembers` closes what
    // those gone asked.
    item.teamInbox = TeamInbox(seat.inbox)
    item.teamActivity.restore(seat.openNotes ?? [])
    item.notesTeam = seat.notesTeam ?? seat.selection?.teamID
  }

  /// One instance for the lead and its reviewers, as at the start: each writes the whole file.
  private func reviewPanel(_ stored: StoredReviewPanel) -> ReviewPanel? {
    if let known = restoredPanels[stored.id] { return known }
    let panel = ReviewPanel(stored)
    restoredPanels[stored.id] = panel
    return panel
  }

  /// The host gave back what it held. A member whose tab did not come back is gone, and a turn
  /// that ended while no app ran had nobody to hear it: its panel and its lead's workers are
  /// settled now, once the histories they are judged from are in.
  @discardableResult func settleTeamsTakenBack() -> Task<Void, Never>? {
    waitingSeats = []
    restoredPanels = [:]
    let present = Set(sessions.map(\.memberID))
    for lead in sessions {
      lead.teamActivity.know(sessions)
      lead.teamActivity.keepMembers(present)
    }
    for item in sessions {
      if let lead = item.cleanupLeadID, !present.contains(lead) { item.cleanupLeadID = nil }
    }
    // The workers' too when their lead is at work still: its turn's end judges them.
    let unread = sessions.filter {
      $0.cleanupLeadID != nil || $0.panelSeat != nil || !$0.pendingPanels.isEmpty
    }
    let leads = Set(sessions.compactMap(\.cleanupLeadID))
    let missed = { (item: ProjectSession) in
      self.hasSettled(item)
        && (item.panelSeat != nil || !item.pendingPanels.isEmpty || leads.contains(item.memberID))
    }
    guard !unread.isEmpty else {
      isTakingTeamsBack = false
      tellAsksTakenBack()
      return nil
    }
    return Task {
      for item in unread + sessions.filter(missed) { await item.readRestoredHistory() }
      isTakingTeamsBack = false
      guard !isStopped else { return }
      // Asked now: a lead's turn may have ended during the reads, and one that started ends as
      // any other. Reviewers first: closing one loses its reply.
      let ended = sessions.filter(missed)
      for item in ended { settlePanels(of: item) }
      for item in ended { finishDelegations(of: item) }
      tellAsksTakenBack()
    }
  }

  /// A lead's turn that ended while no app ran left its workers' questions to the person.
  private func tellAsksTakenBack() {
    for lead in sessions where !lead.teamActivity.pending.isEmpty { teamAskChanged(by: lead) }
  }

  /// Whether part of the team `member` leads or works in is still to come back from the host,
  /// so that what an agent asks of it now would be refused for want of a tab about to be there.
  func isAwaitingTeam(of member: UUID) -> Bool {
    guard isTakingTeamsBack else { return false }
    let lead = sessions.first { $0.memberID == member }?.teamLeadTab ?? member
    return waitingSeats.contains {
      $0.member == member || $0.member == lead || $0.lead == lead
    }
  }

  /// Its turn is over, and no other app's to end.
  private func hasSettled(_ item: ProjectSession) -> Bool {
    let session = item.session
    return !session.isAtWork && session.phase != .starting && !session.isReadOnly
      && !session.isOutOfReach && session.status.backgroundWork.isEmpty
  }

  /// `item`'s turn ended: its review goes in its panel, and its reply as a lead in the panels
  /// it asked for.
  func settlePanels(of item: ProjectSession) {
    if let (panel, index) = item.panelSeat {
      panel.finish(item, index: index)
      item.panelSeat = nil
    }
    for panel in item.pendingPanels {
      panel.consolidation = item.session.transcript.closingText?.text
      panel.persist()
    }
    item.pendingPanels.removeAll()
  }

  func finishDelegations(of lead: ProjectSession) {
    let status = lead.session.status
    finishDelegations(
      of: lead,
      successful: status.turnEnd == .completed && status.usageLimit == nil
        && status.signInFailure == nil)
  }
}

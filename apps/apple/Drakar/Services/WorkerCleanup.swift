import DrakarKit

extension Project {
  /// Whether closing `item`'s tab on its own loses nothing and takes nothing from the person:
  /// a delegated worker whose newest turn succeeded, with nothing left to run, answer or send.
  /// Any doubt keeps the tab open. When it may go is its policy's (`WorkerCleanup`), which
  /// the caller checks.
  ///
  /// Read when a close is due, not from a view: it observes the transcript.
  @MainActor func canCleanUpWorker(_ item: ProjectSession) -> Bool {
    cleanupRefusal(item) == nil
  }

  /// Why `canCleanUpWorker(_:)` keeps `item` open, said to the lead asking to close it; nil
  /// when it may go.
  @MainActor func cleanupRefusal(_ item: ProjectSession) -> String? {
    guard !isStopped, sessions.contains(where: { $0 === item }) else {
      return "its window is closing"
    }
    guard item.workerRole != nil else { return "it is not a delegated worker" }
    return closeWithLeadRefusal(item)
  }

  /// Also applies to sessions started without a team role.
  @MainActor func canCloseWithLead(_ item: ProjectSession) -> Bool {
    closeWithLeadRefusal(item) == nil
  }

  /// The first thing that keeps `item` open, in words for the lead.
  private func closeWithLeadRefusal(_ item: ProjectSession) -> String? {
    if let lead = sessions.first(where: { $0.memberID == item.teamLeadTab }),
      lead.teamActivity.needsWorker(item.memberID)
    {
      return "a question to or from it has no answer yet"
    }
    if isInPersonsHands(item) {
      return "the person has it shown, marked or pinned"
    }
    if !isReachable(item.session) {
      return "Drakar can't end its process from here: it is starting, on the runner, "
        + "followed only, moving or reconnecting"
    }
    if let reason = item.turnFailure { return reason }
    if hasMoreToDo(item) {
      return "it still has work running, queued or waiting on the person"
    }
    switch closeAsk(for: item) {
    case .unsentDraft: return "its tab holds a message the person has not sent"
    case .stopsTurn: return "its turn is still running"
    case nil: return nil
    }
  }

  /// Shown, marked for a prompt to several, kept on the strip, or opened to look at.
  func isInPersonsHands(_ item: ProjectSession) -> Bool {
    item.id == selectedID || marked.contains(item.id) || item.isChildPinned || item.isWatching
  }

  /// Closing it ends it, and Reopen Closed Tab brings it back: its id is known, and its
  /// process is this app's to end now. A runner's session would only be let go, to run on
  /// there with no tab.
  private func isReachable(_ session: AgentSession) -> Bool {
    session.sessionID != nil && !session.isOnRunner && !session.isReadOnly && !session.isMoving
      && !session.isReconnecting && !session.waitsForHost && !session.isOutOfReach
  }

  /// Work running or about to, its own or that of sessions it set going, or something waiting
  /// on the person.
  private func hasMoreToDo(_ item: ProjectSession) -> Bool {
    let session = item.session
    let status = session.status
    // Working, waiting on the person, or kept open by Remote Control.
    if session.isHeldOpen || !status.pendingPeerMessages.isEmpty { return true }
    if status.agents.working > 0 || !session.transcript.backgroundTasks.isEmpty
      || item.turnEndAwaitsTasks
    {
      return true
    }
    if !session.transcript.queuedPrompts.isEmpty || session.transcript.isCompacting { return true }
    if item.heldResume != nil || item.followUp != nil || item.isRetryingAfterSignIn
      || session.reloadAfterTurn != nil
    {
      return true
    }
    if item.isStartingReview || !item.reviews.isEmpty { return true }
    return children(of: item).contains { $0.isWorking || $0.state == .background }
  }
}

extension ProjectSession {
  /// Why its newest turn does not count as done: it did not complete, a limit or a login
  /// refused it, or it asked something. A limit whose reset has passed counts still: the
  /// work it refused was not done. Nil when it succeeded.
  var turnFailure: String? {
    let status = session.status
    if status.usageLimit != nil { return "it hit a usage limit" }
    if status.signInFailure != nil { return "it needs to sign in again" }
    guard !hasStopped, session.phase != .starting, status.turnEnd == .completed else {
      return "its newest turn did not complete"
    }
    if isOutcomeUnknown { return "Drakar can't tell how its turn ended before the relaunch" }
    // Not `closingAsk` nor `earlierQuestion`: a question dismissed, or not marked because
    // Settings says so, was not answered.
    if status.unansweredQuestion != nil || lastQuestion != nil {
      return "it ended asking the person a question"
    }
    return nil
  }

  /// Whether its newest turn is known to have succeeded, for its seat (`isOutcomeUnknown`).
  /// Only for an agent whose history does not say; not read yet, as its seat said before.
  var storedSuccess: Bool? {
    guard session.agent != .claude, closeWithLeadID != nil || cleanupLeadID != nil else {
      return nil
    }
    let succeeded = hasUnreadHistory ? !isOutcomeUnknown : turnFailure == nil
    return succeeded ? true : nil
  }
}

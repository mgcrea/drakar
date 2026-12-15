import DrakarKit

extension Project {
  /// Whether closing `item`'s tab on its own loses nothing and takes nothing from the person:
  /// a delegated worker whose newest turn succeeded, with nothing left to run, answer or send.
  /// Any doubt keeps the tab open. When it may go is its policy's (`WorkerCleanup`), which
  /// the caller checks.
  ///
  /// Read when a close is due, not from a view: it observes the transcript.
  @MainActor func canCleanUpWorker(_ item: ProjectSession) -> Bool {
    guard !isStopped, item.workerRole != nil, sessions.contains(where: { $0 === item }) else {
      return false
    }
    return canCloseWithLead(item)
  }

  /// Also applies to sessions started without a team role.
  @MainActor func canCloseWithLead(_ item: ProjectSession) -> Bool {
    if let lead = sessions.first(where: { $0.id == item.teamLeadTab }),
      lead.teamActivity.needsWorker(item.id)
    {
      return false
    }
    return !isInPersonsHands(item) && isReachable(item.session) && hasSucceeded(item)
      && !hasMoreToDo(item) && closeAsk(for: item) == nil
  }

  /// Shown, marked for a prompt to several, kept on the strip, or opened to look at.
  private func isInPersonsHands(_ item: ProjectSession) -> Bool {
    item.id == selectedID || marked.contains(item.id) || item.isChildPinned || item.isWatching
  }

  /// Closing it ends it, and Reopen Closed Tab brings it back: its id is known, and its
  /// process is this app's to end now. A runner's session would only be let go, to run on
  /// there with no tab.
  private func isReachable(_ session: AgentSession) -> Bool {
    session.sessionID != nil && !session.isOnRunner && !session.isReadOnly && !session.isMoving
      && !session.isReconnecting && !session.waitsForHost && !session.isOutOfReach
  }

  /// Its newest turn completed, refused by no limit nor login, and asked nothing. A limit
  /// whose reset has passed counts still: the work it refused was not done.
  private func hasSucceeded(_ item: ProjectSession) -> Bool {
    let status = item.session.status
    guard !item.hasStopped, item.session.phase != .starting, status.turnEnd == .completed,
      status.usageLimit == nil, status.signInFailure == nil
    else { return false }
    // Not `closingAsk` nor `earlierQuestion`: a question dismissed, or not marked because
    // Settings says so, was not answered.
    return status.unansweredQuestion == nil && item.lastQuestion == nil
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

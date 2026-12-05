import DrakarKit
import Foundation

/// A composer shortcut handed to another agent (`ShortcutRoute`): what to put in its tab.
struct ShortcutRun {
  var agent: AgentKind
  /// The prompt, or `/skill` (with a trailing space when it waits for arguments).
  var text: String
  /// The skill's hint while it waits for its arguments.
  var prefill: SkillPrefill?
  /// Sent at once; otherwise left in the composer.
  var sends: Bool
  /// Arms "closes tab after turn" on the tab that runs it.
  var closes: Bool
  /// The shortcut's name, for a forked tab's title.
  var title: String
}

/// What the composer needs to send a bound shortcut elsewhere (`ComposerView.shortcutAgents`).
struct ShortcutAgents {
  var sessionAgent: AgentKind
  /// The session has not started: a bound shortcut switches its tab.
  var isUnstarted: Bool
  /// Another agent's skills in the session's folder.
  var commands: (AgentKind) -> [SkillEntry]
  var load: (AgentKind) -> Void
  var run: (ShortcutRun, ShortcutRoute) -> Void
}

extension Project {
  /// The composer's hook for `item`'s bound shortcuts; nil where they all run in `item`: on
  /// a runner, in a reviewer or a session open elsewhere.
  func shortcutAgents(for item: ProjectSession) -> ShortcutAgents? {
    guard offersProviderMove(for: item) else { return nil }
    let folder = item.session.folder
    return ShortcutAgents(
      sessionAgent: item.session.agent, isUnstarted: isUnstarted(item),
      commands: { [weak self] agent in self?.slashCommands(of: agent, in: folder) ?? [] },
      load: { [weak self] agent in self?.loadSlashCommands(of: agent, in: folder) },
      run: { [weak self, weak item] run, route in
        guard let self, let item else { return }
        Task { await self.runShortcut(run, from: item, route: route) }
      })
  }

  /// Runs `run` in `item` as `route` says. Unbound routes (`here`) are the composer's own.
  func runShortcut(_ run: ShortcutRun, from item: ProjectSession, route: ShortcutRoute) async {
    switch route {
    case .here:
      return
    case .switchTab:
      guard runner == nil, isUnstarted(item), !item.session.isReadOnly,
        let index = sessions.firstIndex(where: { $0.id == item.id }),
        replaceTab(item, with: run.agent, handover: nil, earlier: item.earlier)
      else { return }
      apply(run, to: sessions[index])
    case .fork:
      await forkShortcut(run, from: item)
    }
  }

  /// A new tab of `run.agent` right of `item`, shown, holding `item`'s conversation as the
  /// handover a provider move sends, then `run`. `item` stays as it was. Refused for what a
  /// move refuses, said in `item`'s conversation.
  @discardableResult func forkShortcut(_ run: ShortcutRun, from item: ProjectSession) async
    -> ProjectSession?
  {
    let session = item.session
    // The handover would stop mid-answer: it waits for the turn, which a move says as a move.
    if session.status.isRunning {
      session.noteNotForked(
        to: run.agent.name, reason: String(localized: "wait for the turn to end, or stop it."))
      return nil
    }
    if let refusal = providerMoveRefusal(for: item) {
      session.noteNotForked(to: run.agent.name, reason: refusal)
      return nil
    }
    if !session.hasLoadedHistory, session.resuming != nil {
      await session.loadHistory()
    }
    await loadEarlier(item)
    guard !isStopped, sessions.contains(where: { $0.id == item.id }) else { return nil }
    let title = item.knownTitle.flatMap(SessionTitle.clean)
    let handover = TranscriptHandover(
      from: session.transcript,
      earlier: item.earlier.compactMap { part in
        part.transcript.map { (provider: part.agent.name, transcript: $0) }
      },
      title: title, from: session.agent.name, to: run.agent.name)
    let forked = AgentSession(folder: session.folder, agent: run.agent)
    forked.rename(to: title.map { "\(run.title) · \($0)" } ?? run.title)
    if let mode = Self.compatibleMode(from: session, to: run.agent) { forked.setMode(mode) }
    let child = make(forked)
    if let parentID = item.sessionID {
      child.startedBy = StartedBy(sessionID: parentID, title: item.knownTitle)
    }
    let index = sessions.firstIndex { $0.id == item.id }.map { $0 + 1 } ?? sessions.count
    insertSession(child, at: index)
    select(child)
    guard let handover else {
      // Nothing said yet to carry: the shortcut opens the conversation.
      apply(run, to: child)
      return child
    }
    child.followUp = run
    let prompt = Self.forkPrompt(from: session.agent.name)
    if let document = try? Attachment.text(
      handover.document, name: TranscriptHandover.documentName)
    {
      forked.send(prompt, attachments: [document])
    } else {
      forked.send(prompt + "\n\n" + handover.document)
    }
    return child
  }

  /// The handover's own prompt asks the new agent to take up where the conversation ended;
  /// here the shortcut says what to do next, so the first turn only reads.
  static func forkPrompt(from providerName: String) -> String {
    """
    This conversation was held with \(providerName) so far. The attached \
    \(TranscriptHandover.documentName) holds its transcript. Read it and reply only that you \
    have the context: what to do comes in the next message.
    """
  }

  /// Sends `run` in `item`, or leaves it in its composer for the person to finish.
  func apply(_ run: ShortcutRun, to item: ProjectSession) {
    guard run.sends else {
      item.draft = run.text
      item.prefill = run.prefill
      item.armedAutoClose = run.closes
      item.focusRequest += 1
      return
    }
    let canAccept = item.session.canSend || item.session.canQueue
    item.session.send(run.text)
    if run.closes, canAccept, !item.session.isReadOnly { item.closesAfterTurn = true }
  }

  /// `item`'s turn ended with a forked shortcut waiting: true when that started a turn of
  /// its own. A handover turn that did not end cleanly, or that asks something, leaves the
  /// shortcut in the composer instead.
  func followUpTurnEnded(_ item: ProjectSession) -> Bool {
    guard var run = item.followUp else { return false }
    item.followUp = nil
    let clean =
      item.session.transcript.turnEnd == .completed && !item.session.status.isWaitingOnPerson
    if !clean { run.sends = false }
    apply(run, to: item)
    return run.sends
  }
}

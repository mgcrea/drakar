import DrakarKit
import Foundation

/// A session's review in progress or done: the reviewer tab it opened, at which agent, and
/// what it was asked to look at (docs/superpowers/specs/2026-11-28-review-design.md).
struct ReviewLink: Equatable {
  var reviewerID: ProjectSession.ID
  var agent: AgentKind
  var subject: ReviewSubject.Kind
}

/// Where a review stands, read from its reviewer tab each time it is asked.
enum ReviewState: Equatable {
  /// Starting, or its turn running.
  case running
  /// The reviewer asks a permission or a question.
  case needsYou
  case ready(ReviewResult)
  case failed(String)
}

/// A reviewer kept between launches by session id: resumed after a relaunch it is still
/// read-only, whether or not the session it reviewed is still open; and that one, when it is,
/// still shows its card.
struct StoredReview: Codable, Equatable {
  var reviewer: String
  /// Nil once the link went (the origin closed or moved on): the reviewer stays read-only.
  var origin: String?
  var subject: String?
  /// It took Bypass from its origin (`AgentSession.reviewerBypass`). Optional so that a
  /// review stored before it still decodes.
  var bypass: Bool?
}

/// A plan's feedback field, filled by a review: `serial` so that the same text twice fills
/// it twice.
struct PlanFeedbackFill: Equatable {
  var text: String
  var serial: Int
  /// The plan's request: a later plan's panel starts empty.
  var planID: String
}

/// The agent reviews go to, app-wide: the last one picked, else another than the session's,
/// for a second opinion.
enum ReviewerChoice {
  static func agent(for session: AgentKind, in defaults: UserDefaults = ClaudeChoice.defaults)
    -> AgentKind
  {
    if let raw = defaults.string(forKey: PreferenceKey.reviewerAgent),
      let picked = AgentKind(rawValue: raw)
    {
      return picked
    }
    return session == .claude ? .codex : .claude
  }

  static func remember(_ agent: AgentKind, in defaults: UserDefaults = ClaudeChoice.defaults) {
    defaults.set(agent.rawValue, forKey: PreferenceKey.reviewerAgent)
  }

  /// Whether a finished review goes back to the session that asked by itself, app-wide; on
  /// unless turned off in the Review menu.
  static func sendsBack(in defaults: UserDefaults = ClaudeChoice.defaults) -> Bool {
    defaults.object(forKey: PreferenceKey.reviewSendsBack) as? Bool ?? true
  }
}

extension Project {
  /// Whether `item` shows the Review button at all: a local session of this Mac's that is
  /// not itself a reviewer.
  func offersReview(for item: ProjectSession) -> Bool {
    runner == nil && !item.session.isOnRunner && !item.session.isReadOnly
      && !item.session.readsOnly
  }

  /// Why `item` cannot be reviewed right now, or nil when it can. A plan waiting for approval
  /// is no obstacle to reviewing that plan (`subject` `.plan`, or nil, the guess), nor a
  /// running turn to reviewing the work.
  func reviewRefusal(for item: ProjectSession, subject: ReviewSubject.Kind? = nil) -> String? {
    let session = item.session
    if runner != nil || session.isOnRunner {
      return String(localized: "Runner sessions can't be reviewed yet.")
    }
    if session.isReadOnly { return String(localized: "Move or close it in the other app first.") }
    if session.readsOnly { return String(localized: "A reviewer is not reviewed in turn.") }
    if item.isStartingReview
      || reviewState(of: item).map({ $0 == .running || $0 == .needsYou })
        == true
    {
      return String(localized: "A review is already running.")
    }
    if session.isMoving { return String(localized: "Moving session…") }
    if session.isReconnecting || session.waitsForHost || session.isOutOfReach {
      return String(localized: "Wait for the session host to reconnect.")
    }
    let plan = pendingPlan(of: item)
    let reviewsPlan = plan != nil && (subject == nil || subject == .plan)
    if session.status.isWaitingOnPerson, !reviewsPlan {
      return String(localized: "Answer the pending request before asking for a review.")
    }
    if subject == .plan, plan == nil { return String(localized: "No plan is waiting.") }
    // Mid-turn the work can be reviewed as it stands, the reviewer told it is unfinished;
    // the answer is still being written. A guess takes the work, or refuses in `review`.
    if session.status.isRunning, !reviewsPlan, subject == .answer {
      return String(localized: "The answer is still being written. Review the work instead.")
    }
    if !session.isStarted { return String(localized: "Nothing to review yet.") }
    if !EntitlementMonitor.allowsWorkNow {
      return String(localized: "Start a trial or enter a licence key to ask for a review.")
    }
    return nil
  }

  /// The plan `item` waits on the person's approval of, as its agent wrote it.
  func pendingPlan(of item: ProjectSession) -> String? {
    pendingPlanRequest(of: item).flatMap { PlanApproval.plan($0.request.input) }
      .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
  }

  private func pendingPlanRequest(of item: ProjectSession) -> Transcript.PendingPermission? {
    item.session.status.pendingPermissions.first { $0.request.isPlan }
  }

  /// Opens a reviewer of `item` at `agent`, right of it and not shown, read-only, and sends
  /// it the brief: the conversation, and what to look at. `subject` nil guesses: a plan
  /// waiting, else the conversation's uncommitted changes, else the last answer. Nil when
  /// the review could not start, said in `item`'s conversation. `changedFiles` stands in
  /// for `Self.changedFiles` in tests.
  @discardableResult func review(
    _ item: ProjectSession, with agent: AgentKind, subject kind: ReviewSubject.Kind? = nil,
    changedFiles: ((URL) async -> Set<String>?)? = nil
  ) async -> ProjectSession? {
    guard sessions.contains(where: { $0.id == item.id }) else { return nil }
    if let refusal = reviewRefusal(for: item, subject: kind) {
      // A click refused says why where it was made, not only in a tooltip; never in a
      // session with nothing in it yet, which a note would make look started.
      if item.session.isStarted { item.session.noteNotReviewed(refusal) }
      return nil
    }
    ReviewerChoice.remember(agent)
    item.isStartingReview = true
    defer { item.isStartingReview = false }
    let session = item.session
    if !session.hasLoadedHistory, session.resuming != nil {
      await session.loadHistory()
    }
    await loadEarlier(item)
    guard !isStopped, sessions.contains(where: { $0.id == item.id }) else { return nil }
    let subject: ReviewSubject
    let plan = kind == nil || kind == .plan ? pendingPlan(of: item) : nil
    switch kind {
    case .plan:
      guard let plan else { return nil }
      subject = .plan(plan)
    case .answer: subject = .answer
    case .work, nil:
      var work: WorkScope?
      if plan == nil {
        let changed = await (changedFiles ?? Self.changedFiles)(session.folder)
        guard !isStopped, sessions.contains(where: { $0.id == item.id }) else { return nil }
        work = WorkScope.resolve(
          footprint: footprint(of: item), others: othersFootprint(besides: item),
          changed: changed, folder: ProjectPath.normalize(session.folder),
          required: kind == .work)
      }
      if kind == nil, plan == nil, work == nil, session.status.isRunning {
        session.noteNotReviewed(
          String(
            localized:
              "Nothing of this conversation's is uncommitted yet. Review the work once it has changed files."
          ))
        return nil
      }
      subject =
        kind == .work ? .work(work ?? .wholeTree) : .guess(pendingPlan: plan, work: work)
    }
    let title = item.knownTitle.flatMap(SessionTitle.clean)
    guard
      let brief = ReviewBrief(
        subject: subject, transcript: session.transcript,
        earlier: item.earlier.compactMap { part in
          part.transcript.map { (provider: part.agent.name, transcript: $0) }
        },
        title: title, from: session.agent.name,
        inProgress: session.status.isRunning && subject.kind == .work)
    else {
      session.noteNotReviewed(String(localized: "There is no conversation to review yet."))
      return nil
    }
    // The previous review's tab goes, unless closing it would lose something.
    if let previous = reviewer(of: item), closeAsk(for: previous) == nil { closeTab(previous) }
    let reviewerSession = AgentSession(folder: session.folder, agent: agent)
    // It asks no more than the session it reviews.
    reviewerSession.startsReadOnly(
      readsUnasked: PermissionMode(rawValue: session.shownMode) == .bypass)
    reviewerSession.rename(
      to: String(localized: "Review · \(title ?? String(localized: "New session"))"))
    let reviewer = make(reviewerSession)
    reviewer.reviewOf = item.id
    let index = sessions.firstIndex { $0.id == item.id }.map { $0 + 1 } ?? sessions.count
    insertSession(reviewer, at: index)
    item.review = ReviewLink(reviewerID: reviewer.id, agent: agent, subject: subject.kind)
    if let document = try? Attachment.text(brief.document, name: ReviewBrief.documentName) {
      reviewerSession.send(brief.prompt, attachments: [document])
    } else {
      reviewerSession.send(brief.prompt + "\n\n" + brief.document)
    }
    return reviewer
  }

  /// The tab reviewing `item`, while it is open.
  func reviewer(of item: ProjectSession) -> ProjectSession? {
    guard let link = item.review else { return nil }
    return sessions.first { $0.id == link.reviewerID }
  }

  /// The tab `item` reviews, while it is open.
  func origin(of reviewer: ProjectSession) -> ProjectSession? {
    guard let id = reviewer.reviewOf else { return nil }
    return sessions.first { $0.id == id && $0.review?.reviewerID == reviewer.id }
  }

  /// Where `item`'s review stands; nil without one, or once its tab closed.
  func reviewState(of item: ProjectSession) -> ReviewState? {
    guard let reviewer = reviewer(of: item) else { return nil }
    return Self.state(of: reviewer.session)
  }

  static func state(of reviewer: AgentSession) -> ReviewState {
    if reviewer.status.isWaitingOnPerson { return .needsYou }
    if case .failed(let message) = reviewer.phase { return .failed(message) }
    switch reviewer.transcript.turnEnd {
    case nil:
      return .running
    case .completed:
      guard let result = ReviewResult(transcript: reviewer.transcript) else {
        return .failed(String(localized: "The reviewer gave no answer."))
      }
      return .ready(result)
    case .failed:
      return .failed(String(localized: "The review failed. Open it to see why."))
    case .interrupted:
      return .failed(String(localized: "The review was stopped."))
    }
  }

  /// A reviewer's turn ended: when its review is ready and reviews go back by themselves
  /// (`ReviewerChoice.sendsBack`), its origin acts on it at once. A plan still waiting gets
  /// it as Keep Planning's feedback; else it is sent, the review attached, queued behind a
  /// turn that runs. An origin waiting on the person for something else, or that cannot be
  /// sent to, keeps the card, for Use. True when the reviewer's tab closed.
  @discardableResult func reviewerTurnEnded(
    _ reviewer: ProjectSession, sendsBack: Bool = ReviewerChoice.sendsBack()
  ) -> Bool {
    guard sendsBack, let origin = origin(of: reviewer), let link = origin.review,
      case .ready(let result)? = reviewState(of: origin)
    else { return false }
    let session = origin.session
    let name = link.agent.name
    if link.subject == .plan, let plan = pendingPlanRequest(of: origin) {
      session.answer(plan, PlanApproval.keepPlanning(feedback: result.planFeedback(by: name)))
    } else {
      guard !session.status.isWaitingOnPerson, session.canSend || session.canQueue else {
        return false
      }
      let prompt = ReviewResult.prompt(by: name, of: link.subject)
      if let document = try? Attachment.text(
        result.document(by: name), name: ReviewResult.documentName)
      {
        session.send(prompt, attachments: [document])
      } else {
        session.send(prompt + "\n\n" + result.text)
      }
    }
    dismissReview(origin)
    return !sessions.contains { $0.id == reviewer.id }
  }

  /// Hands a finished review to `item`: into the plan's feedback field when the plan it
  /// reviewed still waits, else into the composer, the review attached, for the person to
  /// trim and send. The reviewer's tab then goes, as Dismiss.
  func useReview(_ item: ProjectSession) {
    guard let link = item.review, case .ready(let result)? = reviewState(of: item) else { return }
    let name = link.agent.name
    if link.subject == .plan, let plan = pendingPlanRequest(of: item) {
      item.planFeedback = PlanFeedbackFill(
        text: result.planFeedback(by: name), serial: (item.planFeedback?.serial ?? 0) + 1,
        planID: plan.id)
    } else {
      let prompt = ReviewResult.prompt(by: name, of: link.subject)
      let draft = item.draft.trimmingCharacters(in: .whitespacesAndNewlines)
      item.draft = draft.isEmpty ? prompt : item.draft + "\n\n" + prompt
      if let document = try? Attachment.text(
        result.document(by: name), name: ReviewResult.documentName)
      {
        item.attachments.append(document)
      } else {
        item.draft += "\n\n" + result.text
      }
      item.focusRequest += 1
    }
    dismissReview(item)
  }

  /// Lets `item`'s review go: its tab closes, stopped first if it still works, unless the
  /// person typed something there.
  func dismissReview(_ item: ProjectSession) {
    defer { item.review = nil }
    guard let reviewer = reviewer(of: item) else { return }
    if reviewer.session.isProcessRunning { reviewer.session.stop() }
    if !hasUnsent(reviewer) { closeTab(reviewer) }
  }

  /// `row`'s review link, onto `item` taking its place (a provider move, a tab taken back
  /// from the host), the other side pointed at `item`.
  func carryReview(from row: ProjectSession, to item: ProjectSession) {
    item.planFeedback = row.planFeedback
    item.startedBy = row.startedBy
    if let link = row.review {
      item.review = link
      sessions.first { $0.id == link.reviewerID }?.reviewOf = item.id
    }
    if let originID = row.reviewOf {
      item.reviewOf = originID
      if row.session.readsOnly { item.session.readsOnly = true }
      if row.session.reviewerBypass { item.session.reviewerBypass = true }
      if let origin = sessions.first(where: { $0.id == originID }),
        origin.review?.reviewerID == row.id
      {
        origin.review?.reviewerID = item.id
      }
    }
  }

  /// Shows `item`'s reviewer tab.
  func openReview(_ item: ProjectSession) {
    if let reviewer = reviewer(of: item) { select(reviewer) }
  }

  /// The files `item`'s conversation edited, its earlier parts' (before a provider move)
  /// included.
  func footprint(of item: ProjectSession) -> SessionFootprint {
    SessionFootprint(
      transcripts: item.earlier.compactMap(\.transcript) + [item.session.transcript],
      folder: item.session.folder.path(percentEncoded: false))
  }

  /// The files the window's other sessions edited, reviewers aside: what a review of
  /// `item`'s work leaves alone. Only histories already read count; a tab restored and
  /// never shown is not read for this.
  func othersFootprint(besides item: ProjectSession) -> [String] {
    sessions.filter { $0.id != item.id && !$0.session.readsOnly }
      .flatMap { footprint(of: $0).paths }
  }

  /// The uncommitted files of `folder`'s repository, untracked ones included, as absolute
  /// paths spelled from `folder` where they are below it (so that they meet the paths its
  /// agents wrote); nil when it is no repository or Git could not be read.
  static func changedFiles(in folder: URL) async -> Set<String>? {
    guard case .repository(let status) = await GitStatus.read(in: folder) else { return nil }
    let spelled = ProjectPath.normalize(folder)
    let real = ProjectPath.resolved(spelled)
    let root = ProjectPath.normalize(status.root)
    var files = Set<String>()
    for change in status.changes {
      for path in [change.path, change.originalPath].compactMap({ $0 }) {
        var absolute = ProjectPath.normalize(root + "/" + path)
        if real != spelled, ProjectPath.contains(real, absolute) {
          absolute = spelled + absolute.dropFirst(real.count)
        }
        files.insert(absolute)
      }
    }
    return files
  }

  /// The reviews to keep between launches, by session id.
  var storedReviews: [StoredReview] {
    held.compactMap { reviewer in
      guard reviewer.session.readsOnly, let reviewerID = reviewer.session.savedTarget?.sessionID
      else { return nil }
      let origin = origin(of: reviewer)
      return StoredReview(
        reviewer: reviewerID, origin: origin?.session.savedTarget?.sessionID,
        subject: origin?.review?.subject.rawValue,
        bypass: reviewer.session.reviewerBypass ? true : nil)
    }
  }

  /// Links the restored tabs `reviews` names again: each reviewer read-only, and its origin
  /// showing its card, the reviewer's history read for it.
  func restoreReviews(_ reviews: [StoredReview]) {
    for stored in reviews {
      guard let reviewer = sessions.first(where: { $0.sessionID == stored.reviewer }) else {
        continue
      }
      reviewer.session.readsOnly = true
      if stored.bypass == true { reviewer.session.reviewerBypass = true }
      guard let originID = stored.origin,
        let origin = sessions.first(where: { $0.sessionID == originID }),
        let subject = stored.subject.flatMap(ReviewSubject.Kind.init(rawValue:))
      else { continue }
      reviewer.reviewOf = origin.id
      origin.review = ReviewLink(
        reviewerID: reviewer.id, agent: reviewer.session.agent, subject: subject)
      if !reviewer.session.hasLoadedHistory {
        Task { await reviewer.session.loadHistory() }
      }
    }
  }
}

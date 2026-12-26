import DrakarKit
import Foundation
import SupportKit

/// One of a session's reviews in progress or done: the reviewer tab it opened, at which
/// agent, and what it was asked to look at (docs/superpowers/specs/2026-11-28-review-design.md).
/// A session's links are one round: the last round's go when the next starts.
struct ReviewLink: Equatable {
  var reviewerID: ProjectSession.ID
  var agent: AgentKind
  var subject: ReviewSubject.Kind
  /// The question or idea a round asking for ideas is about, which an agent joining it is
  /// asked too and which goes back with the answers.
  var idea: String? = nil
  /// The closing message a question round answers: once the session has moved past it, the
  /// answers stay on their cards rather than go back. Nil for a question the person had
  /// written since when they asked for answers, mid-turn: those go back once the turn ends,
  /// unless it asks something new.
  var askID: String? = nil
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
  /// `ReviewLink.idea`.
  var idea: String?
  /// `ReviewLink.askID`.
  var askID: String?
}

/// A plan's feedback field, filled by reviews: `serial` so that the same text twice fills
/// it twice.
struct PlanFeedbackFill: Equatable {
  /// Every review used on this plan so far, for a panel shown afresh.
  var text: String
  /// What the last Use added, which a panel already shown appends to its field.
  var latest: String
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

extension ReviewState {
  /// Its reviewer still works on it, or waits on the person to go on.
  var isUnsettled: Bool { self == .running || self == .needsYou }
}

extension Project {
  /// Whether `item` shows the Review button at all: a local session of this Mac's that is
  /// not itself a reviewer.
  func offersReview(for item: ProjectSession) -> Bool {
    runner == nil && !item.session.isOnRunner && !item.session.isReadOnly
      && !item.session.readsOnly
  }

  /// Why `item` cannot be reviewed right now, or nil when it can; with `agent`, why that agent
  /// cannot join (it reviews it already). A plan waiting for approval is no obstacle to
  /// reviewing that plan (`subject` `.plan`, or nil, the guess), nor a running turn to
  /// reviewing the work or answering the question asked before it. While a round runs,
  /// another review joins it on its subject: a nil `subject` takes it, and another is refused.
  func reviewRefusal(
    for item: ProjectSession, subject: ReviewSubject.Kind? = nil, agent: AgentKind? = nil
  ) -> String? {
    let session = item.session
    if runner != nil || session.isOnRunner {
      return String(localized: "Runner sessions can't be reviewed yet.")
    }
    if session.isReadOnly { return String(localized: "Move or close it in the other app first.") }
    if session.readsOnly { return String(localized: "A reviewer is not reviewed in turn.") }
    if item.isStartingReview { return String(localized: "A review is starting…") }
    let round = roundSubject(of: item)
    if let round, let subject, subject != round {
      return switch round {
      case .work: String(localized: "Wait for the review of the work to finish.")
      case .plan: String(localized: "Wait for the review of the plan to finish.")
      case .answer: String(localized: "Wait for the review of the last answer to finish.")
      case .question: String(localized: "Wait for the answers to the last question to finish.")
      case .brainstorm: String(localized: "Wait for the brainstorm to finish.")
      }
    }
    if round != nil, let agent, item.reviews.contains(where: { $0.agent == agent }) {
      return String(localized: "\(agent.name) is already reviewing this.")
    }
    if session.isMoving { return String(localized: "Moving session…") }
    if session.isReconnecting || session.waitsForHost || session.isOutOfReach {
      return String(localized: "Wait for the session host to reconnect.")
    }
    let subject = subject ?? round
    // A brainstorm needs no conversation and waits on nothing: its question is the draft's,
    // or the round's when joining one, and its answers go back when the session can take them.
    if subject == .brainstorm {
      if round != .brainstorm, item.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return String(localized: "Type the question or idea to brainstorm in the composer first.")
      }
      if !EntitlementMonitor.allowsWorkNow {
        return String(localized: "Start a trial or enter a licence key to ask for a review.")
      }
      return nil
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
    // Mid-turn, the question is the one the turn before asked.
    if subject == .question, round != .question, item.lastQuestion == nil {
      return String(localized: "The last turn didn't end on a question.")
    }
    if !session.isStarted { return String(localized: "Nothing to review yet.") }
    if !EntitlementMonitor.allowsWorkNow {
      return String(localized: "Start a trial or enter a licence key to ask for a review.")
    }
    return nil
  }

  /// The subject of `item`'s round while one of its reviews still works or waits on the
  /// person; nil when none does, and the next review starts a round of its own.
  func roundSubject(of item: ProjectSession) -> ReviewSubject.Kind? {
    item.reviews.contains { reviewState(of: $0)?.isUnsettled == true }
      ? item.reviews.first?.subject : nil
  }

  /// What Review with All Agents asks: every agent installed on this Mac but `item`'s own.
  func agentsForAllReview(of item: ProjectSession) -> [AgentKind] {
    AgentKind.allCases.filter { $0 != item.session.agent && InstalledAgents.shared.has($0) }
  }

  /// The plan `item` waits on the person's approval of, as its agent wrote it.
  func pendingPlan(of item: ProjectSession) -> String? {
    pendingPlanRequest(of: item).flatMap { PlanApproval.plan($0.request.input) }
      .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
  }

  private func pendingPlanRequest(of item: ProjectSession) -> Transcript.PendingPermission? {
    item.session.status.pendingPermissions.first { $0.request.isPlan }
  }

  /// Opens a reviewer of `item` at `agent`, as `review(_:with:subject:)` with one agent, and
  /// remembers it as the one reviews go to.
  @discardableResult func review(
    _ item: ProjectSession, with agent: AgentKind, subject kind: ReviewSubject.Kind? = nil,
    changedFiles: ((URL) async -> Set<String>?)? = nil
  ) async -> ProjectSession? {
    if reviewRefusal(for: item, subject: kind, agent: agent) == nil {
      ReviewerChoice.remember(agent)
    }
    return await review(item, with: [agent], subject: kind, changedFiles: changedFiles).first
  }

  /// Opens a reviewer of `item` at each of `agents`, right of it and not shown, read-only,
  /// and sends each the brief: the conversation, and what to look at. With no round running,
  /// they start one, the last round's reviews let go; while one runs, they join it on its
  /// subject, an agent already in it left out. `subject` nil guesses (`ReviewSubject.guess`).
  /// A brainstorm takes the composer's draft and attachments, which then leave it. Empty when
  /// no review could start, said in `item`'s conversation. `changedFiles` stands in for
  /// `Self.changedFiles` in tests.
  @discardableResult func review(
    _ item: ProjectSession, with agents: [AgentKind], subject kind: ReviewSubject.Kind? = nil,
    changedFiles: ((URL) async -> Set<String>?)? = nil
  ) async -> [ProjectSession] {
    guard sessions.contains(where: { $0.id == item.id }) else { return [] }
    var agents = agents.reduce(into: [AgentKind]()) { if !$0.contains($1) { $0.append($1) } }
    // A click refused says why where it was made, not only in a tooltip; never in a session
    // with nothing in it yet, which a note would make look started.
    func refuse(_ refusal: String) -> [ProjectSession] {
      if item.session.isStarted { item.session.noteNotReviewed(refusal) }
      return []
    }
    if let refusal = reviewRefusal(for: item, subject: kind) { return refuse(refusal) }
    // As clicked: the draft may change while the history is read.
    let draft = item.draft
    let draftAttachments = item.attachments
    // And the turn may end, on a question of its own or on none.
    let questionMidTurn = item.session.status.isRunning ? item.lastQuestion : nil
    let joining = agents.filter { reviewRefusal(for: item, subject: kind, agent: $0) == nil }
    guard !joining.isEmpty else {
      return agents.first.flatMap { reviewRefusal(for: item, subject: kind, agent: $0) }
        .map(refuse) ?? []
    }
    agents = joining
    // The round as clicked: one that settles while this one reads still takes it, rather than
    // being let go for a round of its own.
    let roundAtClick = roundSubject(of: item)
    item.isStartingReview = true
    defer {
      item.isStartingReview = false
      // A round that settled meanwhile, and that no new reviewer joined, goes back now.
      sendBackIfSettled(item)
    }
    let session = item.session
    if !session.hasLoadedHistory, session.resuming != nil {
      await session.loadHistory()
    }
    await loadEarlier(item)
    guard !isStopped, sessions.contains(where: { $0.id == item.id }) else { return [] }
    let round = roundAtClick ?? roundSubject(of: item)
    let kind = kind ?? round
    var subject: ReviewSubject
    let plan = kind == nil || kind == .plan ? pendingPlan(of: item) : nil
    // Joining a round asking for ideas, the agent is asked what the round was.
    let joins = round != nil && round == kind
    let roundIdea = joins ? item.reviews.first?.idea : nil
    var askID = joins ? item.reviews.first?.askID : nil
    var takesDraft = false
    switch kind {
    case .plan:
      guard let plan else { return refuse(String(localized: "No plan is waiting.")) }
      subject = .plan(plan)
    case .answer: subject = .answer
    case .question:
      let last = questionMidTurn ?? item.lastQuestion
      guard let question = roundIdea ?? last?.asked else {
        return refuse(String(localized: "The last turn didn't end on a question."))
      }
      if roundIdea == nil { askID = last.flatMap { $0.replied ? nil : $0.messageID } }
      subject = .question(question)
    case .brainstorm:
      let idea = roundIdea ?? draft.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !idea.isEmpty else {
        return refuse(
          String(localized: "Type the question or idea to brainstorm in the composer first."))
      }
      subject = .brainstorm(idea)
      takesDraft = roundIdea == nil
    case .work, nil:
      var work: WorkScope?
      if plan == nil {
        let changed = await (changedFiles ?? Self.changedFiles)(session.folder)
        guard !isStopped, sessions.contains(where: { $0.id == item.id }) else { return [] }
        work = WorkScope.resolve(
          footprint: footprint(of: item), others: othersFootprint(besides: item),
          changed: changed, folder: ProjectPath.normalize(session.folder),
          required: kind == .work)
      }
      if kind == nil, plan == nil, work == nil, session.status.isRunning {
        return refuse(
          String(
            localized:
              "Nothing of this conversation's is uncommitted yet. Review the work once it has changed files."
          ))
      }
      // The guess takes a question only between turns; mid-turn, the work.
      let last = session.status.isRunning ? nil : item.lastQuestion
      subject =
        kind == .work
        ? .work(work ?? .wholeTree)
        : .guess(pendingPlan: plan, question: last?.ask, work: work)
      // Quoted as the agent wrote it, not as a row shortens it.
      if case .question = subject, let last {
        subject = .question(last.asked)
        askID = last.messageID
      }
    }
    let title = item.knownTitle.flatMap(SessionTitle.clean)
    guard
      let brief = ReviewBrief(
        subject: subject, transcript: session.transcript,
        earlier: item.earlier.compactMap { part in
          part.transcript.map { (provider: part.agent.name, transcript: $0) }
        },
        title: title, from: session.agent.name,
        inProgress: subject.kind == .question
          ? session.status.isRunning || questionMidTurn != nil
          : session.status.isRunning && subject.kind == .work)
    else {
      return refuse(String(localized: "There is no conversation to review yet."))
    }
    var reviewAccount: ClaudeAccount?
    if runner == nil, agents.contains(.claude),
      SupportDefaults.store.bool(forKey: "drakar.routing.reviews")
    {
      do {
        reviewAccount = try ClaudeRouting().resolve(
          "auto", preferred: AccountStore.shared.windowAccount(for: session.folder))
      } catch {
        return refuse(error.localizedDescription)
      }
    }
    if round == nil {
      // A round of its own: the last one's reviews go, their tabs too unless closing one
      // would lose something. Unlinked first, so that no closing tab sends them back.
      let previous = reviewers(of: item)
      item.reviews = []
      for reviewer in previous where closeAsk(for: reviewer) == nil { closeTab(reviewer) }
    }
    var opened: [ProjectSession] = []
    var attachments = takesDraft ? draftAttachments : []
    var prompt = brief.prompt
    if let document = brief.document {
      if let attached = try? Attachment.text(document, name: ReviewBrief.documentName) {
        attachments.insert(attached, at: 0)
      } else {
        prompt += "\n\n" + document
      }
    }
    for agent in agents where !item.reviews.contains(where: { $0.agent == agent }) {
      let reviewerSession = AgentSession(
        folder: session.folder, agent: agent, account: agent == .claude ? reviewAccount : nil)
      // It asks no more than the session it reviews.
      reviewerSession.startsReadOnly(
        readsUnasked: PermissionMode(rawValue: session.shownMode) == .bypass)
      let named = title ?? String(localized: "New session")
      reviewerSession.rename(
        to: subject.asksForIdeas
          ? String(localized: "Ideas · \(named)") : String(localized: "Review · \(named)"))
      let reviewer = make(reviewerSession)
      reviewer.reviewOf = item.id
      // Right of the session, after the reviewers it has already.
      let after = reviewers(of: item).compactMap { tab in sessions.firstIndex { $0.id == tab.id } }
      let index =
        (after.max() ?? sessions.firstIndex { $0.id == item.id }).map { $0 + 1 } ?? sessions.count
      insertSession(reviewer, at: index)
      item.reviews.append(
        ReviewLink(
          reviewerID: reviewer.id, agent: agent, subject: subject.kind, idea: subject.idea,
          askID: askID))
      // A PDF goes only to an agent that reads one; the others are told it was left out.
      let pdfs = agent.features.acceptsPDF ? [] : attachments.filter { $0.kind == .pdf }
      var agentPrompt = prompt
      if !pdfs.isEmpty {
        let names = pdfs.map { "`\($0.preview.name ?? "document.pdf")`" }.joined(separator: ", ")
        agentPrompt +=
          "\n\nThe person also attached \(names), a PDF that could not be passed on to you here."
      }
      reviewerSession.send(agentPrompt, attachments: attachments.filter { !pdfs.contains($0) })
      opened.append(reviewer)
    }
    // The draft went to the agents, as a prompt sent leaves the composer; text typed since
    // stays.
    if takesDraft, !opened.isEmpty {
      if item.draft == draft { item.draft = "" }
      item.attachments.removeAll { attachment in draftAttachments.contains(attachment) }
    }
    return opened
  }

  /// The open tabs reviewing `item`, in the order they were asked.
  func reviewers(of item: ProjectSession) -> [ProjectSession] {
    item.reviews.compactMap(reviewer(of:))
  }

  /// The tab of `link`, while it is open.
  func reviewer(of link: ReviewLink) -> ProjectSession? {
    sessions.first { $0.id == link.reviewerID }
  }

  /// The tab `item` reviews, while it is open.
  func origin(of reviewer: ProjectSession) -> ProjectSession? {
    guard let id = reviewer.reviewOf else { return nil }
    return sessions.first { origin in
      origin.id == id && origin.reviews.contains { $0.reviewerID == reviewer.id }
    }
  }

  /// Where `link`'s review stands; nil once its tab closed.
  func reviewState(of link: ReviewLink) -> ReviewState? {
    reviewer(of: link).map { Self.state(of: $0.session) }
  }

  static func state(of reviewer: AgentSession) -> ReviewState {
    if reviewer.status.isWaitingOnPerson { return .needsYou }
    if case .failed(let message) = reviewer.phase { return .failed(message) }
    // From the status, which changes with the turn: the transcript changes with every line
    // the reviewer writes, and what reads this (the origin's pane, its Review button) would
    // redraw as often.
    switch reviewer.status.turnEnd {
    case nil:
      // Its process went with no turn ended: nothing more will come.
      if case .exited = reviewer.phase {
        return .failed(String(localized: "The reviewer stopped before it answered."))
      }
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

  /// A reviewer's turn ended. Its review goes back by itself (`ReviewerChoice.sendsBack`)
  /// once the rest of its round has settled too (`sendBackIfSettled`). True when that turn
  /// end is no news of its own: its tab closed, or its review is held for the round.
  @discardableResult func reviewerTurnEnded(
    _ reviewer: ProjectSession, sendsBack: Bool = ReviewerChoice.sendsBack()
  ) -> Bool {
    guard sendsBack, let origin = origin(of: reviewer),
      let link = origin.reviews.first(where: { $0.reviewerID == reviewer.id })
    else { return false }
    // Read before the round goes back, which closes its tab.
    let state = reviewState(of: link)
    // A failed or stopped one settles its round as well as a finished one.
    if sendBackIfSettled(origin, sendsBack: true) {
      return !sessions.contains { $0.id == reviewer.id }
    }
    guard case .ready? = state else { return false }
    return roundSubject(of: origin) != nil || origin.isStartingReview
  }

  /// A reviewer's process failed, stopped or went: the rest of its round may have been
  /// waiting on it alone.
  func reviewerStopped(_ reviewer: ProjectSession) {
    guard !isStopped else { return }
    reviewer.isReadingHandover = false
    if let (panel, index) = reviewer.panelSeat {
      if reviewer.hasReplied {
        // Its turn's end waited on tasks that went with its process.
        panel.finish(reviewer, index: index)
        reviewer.panelSeat = nil
      } else {
        panel.stopped(
          reviewer, index: index, closed: !sessions.contains { $0 === reviewer })
      }
    }
    guard let id = reviewer.reviewOf,
      let origin = sessions.first(where: { origin in
        origin.id == id && origin.reviews.contains { $0.reviewerID == reviewer.id }
      })
    else { return }
    // A reviewer whose tab closed is no part of the round any more, whether or not reviews
    // go back by themselves: its agent can be asked again.
    origin.reviews.removeAll { self.reviewer(of: $0) == nil }
    sendBackIfSettled(origin)
  }

  /// Once none of `item`'s reviews still works, and reviews go back by themselves, its
  /// origin acts on the round's: a plan still waiting gets them as Keep Planning's feedback;
  /// else they are sent, one document each, queued behind a turn that runs, those that failed
  /// named. A round with no review ready, or an origin waiting on the person for something
  /// else or that cannot be sent to, keeps its cards, for Use. True when it went back.
  @discardableResult func sendBackIfSettled(
    _ item: ProjectSession, sendsBack: Bool = ReviewerChoice.sendsBack()
  ) -> Bool {
    guard sendsBack, !isStopped, !item.isStartingReview, let subject = item.reviews.first?.subject
    else { return false }
    // A reviewer whose tab closed is no part of the round any more.
    item.reviews.removeAll { reviewer(of: $0) == nil }
    let states = item.reviews.compactMap { link in reviewState(of: link).map { (link, $0) } }
    guard !states.isEmpty, !states.contains(where: { $0.1.isUnsettled }) else { return false }
    let ready = states.compactMap { link, state -> (ReviewLink, ReviewResult)? in
      if case .ready(let result) = state { (link, result) } else { nil }
    }
    guard !ready.isEmpty else { return false }
    if subject.asksForIdeas {
      // Ideas are weighed between turns: a running one gets them once it ends (`turnEnded`),
      // and a question the person answered meanwhile keeps them on their cards, as does a
      // newer one when they had answered already (`askID` nil).
      if item.session.status.isRunning { return false }
      if subject == .question, item.lastQuestion?.messageID != item.reviews.first?.askID {
        return false
      }
    }
    let failed = states.filter { if case .failed = $0.1 { true } else { false } }
      .map(\.0.agent.name)
    let session = item.session
    if subject == .plan, let plan = pendingPlanRequest(of: item) {
      var feedback = ReviewResult.planFeedback(
        ready.map { (reviewer: $0.0.agent.name, result: $0.1) }, failed: failed)
      // Reviews of this plan used already, by hand, go with the rest.
      if let used = item.planFeedback, used.planID == plan.id {
        feedback = used.text + "\n\n" + feedback
      }
      session.answer(plan, PlanApproval.keepPlanning(feedback: feedback))
    } else {
      guard !session.status.isWaitingOnPerson, session.canSend || session.canQueue else {
        return false
      }
      let documents = reviewDocuments(ready, among: item.reviews.count)
      let prompt = ReviewResult.prompt(
        by: documents.map { (reviewer: $0.reviewer, document: $0.name) }, of: subject,
        idea: item.reviews.first?.idea,
        movedOn: item.reviews.first.map { hasMovedOn(item, from: $0) } ?? false, failed: failed)
      let attachments = documents.compactMap { try? Attachment.text($0.text, name: $0.name) }
      if attachments.count == documents.count {
        session.send(prompt, attachments: attachments)
      } else {
        session.send(([prompt] + documents.map(\.text)).joined(separator: "\n\n"))
      }
    }
    dismissReviews(item)
    return true
  }

  /// Whether the question `link` answers is no longer the one `item` waits on.
  private func hasMovedOn(_ item: ProjectSession, from link: ReviewLink) -> Bool {
    guard link.subject == .question else { return false }
    guard let askID = link.askID, let last = item.lastQuestion else { return true }
    return last.messageID != askID || last.replied
  }

  /// The documents `ready` goes back as: `review.md` alone in its round, else one named for
  /// each reviewer.
  private func reviewDocuments(_ ready: [(ReviewLink, ReviewResult)], among count: Int)
    -> [(reviewer: String, name: String, text: String)]
  {
    ready.map { link, result in
      let name = link.agent.name
      return (
        reviewer: name,
        name: count == 1 ? ReviewResult.documentName : ReviewResult.documentName(for: name),
        text: result.document(by: name)
      )
    }
  }

  /// Hands the finished reviews of `links` (every ready one of `item`'s, nil) to `item`: into
  /// the plan's feedback field when the plan they reviewed still waits, added to what is
  /// there, else into the composer, each review attached, for the person to trim and send.
  /// Their tabs then go, as Dismiss.
  func useReviews(_ item: ProjectSession, _ links: [ReviewLink]? = nil) {
    let ready = (links ?? item.reviews).compactMap { link -> (ReviewLink, ReviewResult)? in
      guard item.reviews.contains(link), case .ready(let result)? = reviewState(of: link)
      else { return nil }
      return (link, result)
    }
    guard let subject = ready.first?.0.subject else { return }
    let idea = ready.first?.0.idea
    if subject == .plan, let plan = pendingPlanRequest(of: item) {
      let text = ReviewResult.planFeedback(ready.map { (reviewer: $0.0.agent.name, result: $0.1) })
      let earlier = item.planFeedback.flatMap { $0.planID == plan.id ? $0.text : nil }
      item.planFeedback = PlanFeedbackFill(
        text: earlier.map { $0 + "\n\n" + text } ?? text, latest: text,
        serial: (item.planFeedback?.serial ?? 0) + 1, planID: plan.id)
    } else {
      let documents = reviewDocuments(ready, among: item.reviews.count)
      let prompt = ReviewResult.prompt(
        by: documents.map { (reviewer: $0.reviewer, document: $0.name) }, of: subject,
        idea: idea, movedOn: ready.first.map { hasMovedOn(item, from: $0.0) } ?? false)
      let draft = item.draft.trimmingCharacters(in: .whitespacesAndNewlines)
      item.draft = draft.isEmpty ? prompt : item.draft + "\n\n" + prompt
      for document in documents {
        if let attachment = try? Attachment.text(document.text, name: document.name) {
          item.attachments.append(attachment)
        } else {
          item.draft += "\n\n" + document.text
        }
      }
      item.focusRequest += 1
    }
    dismissReviews(item, ready.map(\.0))
  }

  /// Lets `links` (all of `item`'s, nil) go: their tabs close, stopped first if they still
  /// work, unless the person typed something there. The rest of the round, done by now, may
  /// go back by itself.
  func dismissReviews(_ item: ProjectSession, _ links: [ReviewLink]? = nil) {
    let going = links ?? item.reviews
    let tabs = going.compactMap(reviewer(of:))
    item.reviews.removeAll { going.contains($0) }
    for reviewer in tabs {
      if reviewer.session.isProcessRunning { reviewer.session.stop() }
      if !hasUnsent(reviewer) { closeTab(reviewer) }
    }
    if links != nil, !item.reviews.isEmpty { sendBackIfSettled(item) }
  }

  /// `row`'s review links, onto `item` taking its place (a provider move, a tab taken back
  /// from the host), the other side pointed at `item`.
  func carryReview(from row: ProjectSession, to item: ProjectSession) {
    item.planFeedback = row.planFeedback
    item.startedBy = row.startedBy
    item.reviews = row.reviews
    for link in row.reviews {
      sessions.first { $0.id == link.reviewerID }?.reviewOf = item.id
    }
    if let originID = row.reviewOf {
      item.reviewOf = originID
      if row.session.readsOnly { item.session.readsOnly = true }
      if row.session.reviewerBypass { item.session.reviewerBypass = true }
      if let origin = sessions.first(where: { $0.id == originID }),
        let index = origin.reviews.firstIndex(where: { $0.reviewerID == row.id })
      {
        origin.reviews[index].reviewerID = item.id
        origin.reviews[index].agent = item.session.agent
      }
    }
  }

  /// Shows the tab of `link`.
  func openReview(_ link: ReviewLink) {
    if let reviewer = reviewer(of: link) { select(reviewer) }
  }

  /// The files `item`'s conversation edited, its earlier parts' (before a provider move)
  /// included.
  func footprint(of item: ProjectSession) -> SessionFootprint {
    SessionFootprint(
      transcripts: item.earlier.compactMap(\.transcript) + [item.session.transcript],
      folder: item.session.folder.path(percentEncoded: false))
  }

  /// How many files `item`'s conversation edited, for Review Work's title. Counted again only
  /// once an edit landed or a history was read: the composer asks while it draws, and reading
  /// the transcript there drew it again on every token, walking every entry each time.
  func workFileCount(of item: ProjectSession) -> Int {
    let key = ProjectSession.WorkFilesKey(
      edits: item.session.status.editCount, generation: item.session.transcriptGeneration,
      earlier: item.earlier.map { $0.transcript?.editCount })
    if let cached = item.workFiles, cached.key == key { return cached.count }
    let count = footprint(of: item).paths.count
    item.workFiles = (key, count)
    return count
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

  /// The reviews to keep between launches, by session id: a session still in its first turn
  /// has no saved target, but has its id, under which the host gives it back. Those whose
  /// tabs are not back yet are kept as they were stored.
  var storedReviews: [StoredReview] {
    let waiting = Set(waitingReviews.map(\.reviewer))
    return held.compactMap { reviewer in
      guard reviewer.session.readsOnly, let reviewerID = Self.storedID(of: reviewer),
        !waiting.contains(reviewerID)
      else { return nil }
      let origin = origin(of: reviewer)
      let link = origin?.reviews.first { $0.reviewerID == reviewer.id }
      return StoredReview(
        reviewer: reviewerID, origin: origin.flatMap(Self.storedID(of:)),
        subject: link?.subject.rawValue, bypass: reviewer.session.reviewerBypass ? true : nil,
        idea: link?.idea, askID: link?.askID)
    } + waitingReviews
  }

  private static func storedID(of item: ProjectSession) -> String? {
    item.session.savedTarget?.sessionID ?? item.sessionID
  }

  /// Links the tabs `waitingReviews` names again: each reviewer read-only, and its origin
  /// showing its card, the reviewer's history read for it. An origin's reviewers make one
  /// round again. One whose tab, or whose origin's, is not there waits on: the session host
  /// may hold it, a session quit in its first turn having no other row (`adopt`).
  func linkWaitingReviews() {
    waitingReviews.removeAll { stored in
      guard let reviewer = sessions.first(where: { $0.sessionID == stored.reviewer }) else {
        return false
      }
      reviewer.session.readsOnly = true
      if stored.bypass == true { reviewer.session.reviewerBypass = true }
      guard let originID = stored.origin,
        let subject = stored.subject.flatMap(ReviewSubject.Kind.init(rawValue:))
      else { return true }
      guard let origin = sessions.first(where: { $0.sessionID == originID }) else { return false }
      reviewer.reviewOf = origin.id
      if !origin.reviews.contains(where: { $0.reviewerID == reviewer.id }) {
        origin.reviews.append(
          ReviewLink(
            reviewerID: reviewer.id, agent: reviewer.session.agent, subject: subject,
            idea: stored.idea, askID: stored.askID))
      }
      if !reviewer.session.hasLoadedHistory {
        Task { await reviewer.session.loadHistory() }
      }
      return true
    }
  }

  /// The host gave back what it held: a review still waiting for a tab has none to come. A
  /// round with a reviewer it held may have settled while no app ran, or while its origin
  /// waited for the host, with no turn end to say so: it goes back now, once the histories
  /// its other reviews are read from are in.
  func settleReviewsTakenBack() {
    waitingReviews = []
    for item in sessions where reviewers(of: item).contains(where: { $0.session.isHosted }) {
      Task {
        await item.session.loadHistory()
        for reviewer in reviewers(of: item) { await reviewer.session.loadHistory() }
        guard sessions.contains(where: { $0.id == item.id }) else { return }
        sendBackIfSettled(item)
      }
    }
  }
}

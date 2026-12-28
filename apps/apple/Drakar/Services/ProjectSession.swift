import AppKit
import CryptoKit
import DrakarKit
import Foundation
import Observation
import RenderKitScroll
import SupportKit
import os

/// A skill put in the composer rather than sent: the text it put there, and what it takes.
struct SkillPrefill: Equatable {
  var text: String
  var hint: String
}

/// Where the inspector runs a skill.
enum SkillTarget {
  case newSession
  case current
}

/// A skill run in each of several folders: its sessions, and what is left to send them
/// (docs/superpowers/specs/2026-10-12-skill-fanout-design.md).
@Observable
final class FanOutBatch: Identifiable {
  /// What its sessions' metas name it by, and what a stored window names it by.
  let id: UUID
  let skillName: String
  let prompt: String
  let agent: AgentKind
  let limit: Int?
  var queue: FanOut<UUID>
  /// What each of `queue.ids` was started with, in their order: what a window stored later
  /// rebuilds a session that never started from, and names one closed since by.
  let plan: [StoredFanOut.Entry]

  init(
    id: UUID = UUID(), skillName: String, prompt: String, agent: AgentKind = .claude,
    limit: Int?, plan: [StoredFanOut.Entry], queue: FanOut<UUID>
  ) {
    self.id = id
    self.skillName = skillName
    self.prompt = prompt
    self.agent = agent
    self.limit = limit
    self.plan = plan
    self.queue = queue
  }
}

/// A batch as a window stores it (spec §3 Fan-out batches): enough to carry on sending after
/// a relaunch, to the rows the session host still holds and to the sessions that never
/// started.
struct StoredFanOut: Codable, Equatable {
  struct Entry: Codable, Equatable {
    var folder: String
    var name: String
    var accountDirectory: String?
    var accountIsDefault: Bool?
    var mode: PermissionMode?
    var state: FanOut<UUID>.State
    /// The session host's id for its process, once the spawn was answered; the entry's mark
    /// in the process's meta finds it before.
    var hostID: String?
  }
  var batch: UUID
  var skillName: String
  var prompt: String
  var limit: Int?
  var entries: [Entry]
  /// Nil for Claude Code's, which older stored batches never named.
  var agent: AgentKind?
}

/// What one prompt to the marked sessions did: how many took it, and how many could not.
struct BroadcastResult: Equatable {
  var sent: Int
  var skipped: Int
}

/// What closing a tab would lose, the one case it asks about (session tabs spec, Closing).
enum CloseAsk: Equatable {
  /// Text or attachments in its composer, never sent.
  case unsentDraft
  /// A session at work, its turn running or waiting on the person, as the app's own child:
  /// there is no session host to hand it to.
  case stopsTurn
}

/// The Run in Each Subfolder sheet, on a skill, or with none yet to pick one.
struct FanOutRequest: Identifiable {
  let id = UUID()
  var skill: SkillEntry?
}

/// One session as a project window holds it: the session, and what the window keeps for it
/// while another is shown.
@Observable
final class ProjectSession: Identifiable {
  let id = UUID()
  /// Names this session to the agents of its team, as their lead or teammate. Unlike `id`, it
  /// is the same after a relaunch and on a row taking this one's place (`StoredTeamSeat`): an
  /// agent mid-turn meanwhile goes on calling with it.
  @ObservationIgnored var memberID: UUID
  let session: AgentSession
  /// The composer's text, kept across switches.
  var draft = ""
  /// Armed in the composer by a shortcut with Auto-close; consumed when sent.
  var armedAutoClose = false
  /// Closes this tab once its running turn ends cleanly.
  var closesAfterTurn = false
  /// A shortcut forked to this tab, run once the turn reading the handover ends.
  var followUp: ShortcutRun?
  /// Its last turn ended with tasks still running in the background: the session is done
  /// only once they are.
  var turnEndAwaitsTasks = false
  /// The images and files going with the next prompt, kept as the draft is.
  var attachments: [Attachment] = []
  /// Why the last things offered were not all attached, until the next are.
  var attachmentNote: String?
  /// The skill the inspector put in the draft, while it waits for its arguments.
  var prefill: SkillPrefill?
  /// Bumped to ask the composer for the focus.
  var focusRequest = 0
  /// Bumped to ask the question card in the transcript for the focus.
  var questionFocusRequest = 0
  /// A call the agent map asked the transcript to scroll to and open.
  var revealRequest: RevealRequest?
  /// ⌘F in this session's transcript, its query and place kept while another is shown.
  let find = TranscriptFind()
  /// How many files the conversation edited, and what it was counted at
  /// (`Project.workFileCount(of:)`).
  @ObservationIgnored var workFiles: (key: WorkFilesKey, count: Int)?

  struct WorkFilesKey: Equatable {
    var edits: Int
    var generation: Int
    var earlier: [Int?]
  }
  /// The reviews this session asked for (`Project.review`), until each is used or dismissed:
  /// one round, started together or joined while it ran, every one on the same subject.
  var reviews: [ReviewLink] = []
  /// The session this one reviews, when it is a reviewer.
  var reviewOf: ProjectSession.ID?
  /// Reviews another session: from its Review button (`reviewOf`), or for a team's lead
  /// through drakar_review or the review role (`panelSeat`, `workerRole`).
  var isReviewer: Bool { reviewOf != nil || panelSeat != nil || workerRole == "review" }
  /// The session whose `drakar_start_session` call started this one (`SessionParent`).
  var startedBy: StartedBy?
  var isStarred = false
  /// Keep this child on the strip for the lifetime of its tab.
  var isChildPinned = false
  /// Restored for local leads only. Workers start solo.
  var needsSoloNotice = false
  /// The team it leads. Its inbox outlives a change: workers already started still write there
  /// (`Project.teamInstructions(for:text:)`).
  var teamID: UUID?
  /// The team the notes in its inbox are from.
  @ObservationIgnored var notesTeam: UUID?
  /// Snapshot sent with the last eligible composer prompt, including preset edits.
  var lastPromptTeam: AgentTeam?
  /// Delegation role at launch, independent of later changes to the lead's preset.
  var workerRole: String?
  @ObservationIgnored var teamLeadTab: UUID?
  @ObservationIgnored var delegatedTeam: UUID?
  var teamInbox = TeamInbox()
  var teamActivity = TeamActivity()

  /// Captured at launch. A later preset change cannot claim a worker from another turn.
  var panelSeat: (ReviewPanel, Int)?
  var pendingPanels: [ReviewPanel] = []
  /// Moved from another provider, its first turn only says that it has the context.
  @ObservationIgnored var isReadingHandover = false
  var workerCleanup: WorkerCleanup?
  /// Live ownership survives turn cleanup, but ends when the person writes to the child.
  @ObservationIgnored var closeWithLeadID: UUID?
  /// Its prompt came from a phone that may not answer permission prompts, or from a session
  /// whose prompt did: what it starts asks before it edits, as itself does (`askFirst`).
  @ObservationIgnored var startsAskFirst = false
  var cleanupLeadID: ProjectSession.ID?
  /// Back from a relaunch, its last turn not known to have succeeded. Only Claude Code's
  /// history says how a turn ended: another agent's reads as completed whatever happened.
  /// Until a turn ends here.
  var isOutcomeUnknown = false
  /// Decision at launch, retained while this tab is open.
  var routingNote: String?
  /// The role's choice at work here (`TeamWorker.reviewName`).
  var workerChoice: String?
  /// How this worker went on past the usage limits it met.
  var continuation = WorkerContinuation()
  /// The person wrote to this worker: what comes of it is theirs to decide.
  var isPersons = false
  /// Stopped by a limit, its task going on elsewhere (`Project.continueLimited`).
  var isContinuing: Bool { continuation.isRunning }
  /// The id agents know it by: until who took over has its own, that of who it took over from.
  var listedID: String? { sessionID ?? continuation.replaced.last }
  /// Every id it answers to.
  var allIDs: Set<String> { Set(continuation.replaced + [sessionID].compactMap(\.self)) }
  /// Reviews are being prepared: its history read, its folder's changes looked at. Starts
  /// wait for each other, a batch (Review with All Agents) being one.
  var isStartingReview = false
  /// What a review put in the waiting plan's feedback field.
  var planFeedback: PlanFeedbackFill?

  func reveal(call: String) {
    if let canvas = find.canvas, canvas.window != nil, !canvas.isHiddenOrHasHiddenAncestor,
      !CanvasScrollView.baseline, !find.canvasHostsCards, canvas.jump(to: "row:" + call)
    {
      if revealRequest != nil { revealRequest = nil }
      return
    }
    revealRequest = RevealRequest(
      callID: call, serial: (revealRequest?.serial ?? 0) + 1, at: .now)
  }

  /// Reads `sources` into attachments, off the main thread, and says what could not be.
  func attach(_ sources: [AttachmentSource]) {
    guard !sources.isEmpty else { return }
    Task {
      var (attachments, notes) = await AttachmentIntake.load(sources)
      if !session.features.acceptsPDF {
        let refused = attachments.filter { $0.kind == .pdf }
        attachments.removeAll { $0.kind == .pdf }
        notes += refused.map {
          String(
            localized: "\(session.features.name) can't read PDFs here: \($0.preview.name ?? "PDF")")
        }
      }
      self.attachments += attachments
      attachmentNote = notes.isEmpty ? nil : notes.joined(separator: "\n")
      focusRequest += 1
    }
  }

  /// What the prefilled skill takes, while the draft still starts with its name.
  var composerHint: String? {
    guard let prefill, draft.hasPrefix(prefill.text) else { return nil }
    return prefill.hint
  }
  /// A turn ended, or the process stopped, while another session was shown.
  var isUnread = false
  /// The entry at the top of the transcript when it was last shown; nil while it followed
  /// the bottom.
  /// Both renderers read this on mount. Saving it must not invalidate the session pane.
  @MainActor final class ScrollMemory {
    var top: String?
    /// The cards and blocks of thinking the reader opened, whichever renderer draws them.
    let cards = CardDisclosure()
    let thinking = ThinkingDisclosure()
  }
  let scrollMemory = ScrollMemory()
  /// The transcript's summary, read at restore and kept current as the file changes: a row
  /// not shown yet has its title and gauge without its whole history being read, and every
  /// row its last activity.
  var preview: SessionSummary?
  /// Last known title carried over from `StoredProject` until the transcript or preview is
  /// read, so reopened tabs never flash "New session" on launch.
  var restoredTitle: String?
  /// Opened from Elsewhere or Ended to look at: listed there, not with the window's own rows,
  /// and not kept between launches, until it is taken over.
  var isWatching = false
  /// The message id of the ask the person dismissed: that one stays quiet, the next one
  /// does not.
  var dismissedAsk: String?
  /// The conversations this one continues, oldest first, when it was moved here from other
  /// providers: shown above its own transcript, read-only.
  var earlier: [EarlierPart] = []
  /// The session id `earlier` was last linked under (`Project.linkEarlier`).
  @ObservationIgnored var earlierLinkedID: String?
  /// `ClosingAsk.detect` of the closing texts read last, kept until a text changes: a row
  /// asks on every draw, and a reply can be long.
  @ObservationIgnored private var detected: [String: ClosingAsk?] = [:]

  /// Names the draft of a tab with no session id of its own, an unsent fork
  /// (`StoredFork.draftID`) or a new session, the same after a relaunch.
  @ObservationIgnored var draftID = UUID()

  init(session: AgentSession) {
    self.session = session
    memberID = id
    session.onQueuedLost = { [weak self] in self?.takeBackUnsentQueued() }
    // A process that died while the app was away said so before the row was made.
    takeBackUnsentQueued()
  }

  var sessionID: String? { session.sessionID }

  /// What stands for the history until it is read.
  private var unloadedPreview: SessionSummary? { session.hasLoadedHistory ? nil : preview }

  var displayTitle: String { knownTitle ?? String(localized: "New session") }

  /// The name, title or first prompt; nil before there is any, where the row says "New
  /// session".
  var knownTitle: String? {
    if let title = session.title { return title }
    if let prompt = session.status.firstPrompt { return prompt }
    if let preview = unloadedPreview, let title = preview.title ?? preview.lastPrompt {
      return String(title.prefix(80))
    }
    if !session.hasLoadedHistory, let restoredTitle { return restoredTitle }
    return nil
  }

  /// The first MCP server's question waiting on the person.
  var pendingElicitation: Transcript.PendingElicitation? {
    session.status.pendingElicitations.first
  }

  /// The first message from another session held for the person's review.
  var heldPeerMessage: PeerMessageHold? {
    session.status.pendingPeerMessages.first
  }

  /// What the first waiting permission request wants, "Bash: make test", else what the
  /// first waiting question asks, "linear: Which team?", else whose held message waits. Never
  /// a held message's words, which are the sender's.
  var waitingFor: String? {
    if let pending = session.status.pendingPermissions.first {
      let name = pending.request.displayName ?? pending.request.toolName
      let summary = pending.request.summary
      return summary.isEmpty ? name : "\(name): \(summary)"
    }
    guard let elicitation = pendingElicitation?.elicitation else {
      return heldPeerMessage.map {
        String(localized: "Message from \($0.sender) waiting for your review")
      }
    }
    let server =
      elicitation.serverLabel.isEmpty
      ? String(localized: "An MCP server") : elicitation.serverLabel
    let message = elicitation.message
    return message.isEmpty ? server : "\(server): \(message)"
  }

  /// How much this session wants the person, from the most urgent thing it waits on. A
  /// question blocks its tool mid-turn as a permission does, so beside a plan or a choice it
  /// is the question's level that shows.
  var urgency: Urgency? {
    let permission = session.status.pendingPermissions.first.map { pending in
      pending.request.isChoice || pending.request.isPlan ? Urgency.choice : .permission
    }
    let question: Urgency? = pendingElicitation == nil ? nil : .permission
    // A held message holds up no turn, but nothing reaches Claude until the person answers.
    let held: Urgency? = heldPeerMessage == nil ? nil : .permission
    let unanswered: Urgency? =
      session.phase == .ready && session.earlierQuestion != nil ? .choice : nil
    if let waiting = [permission, question, held, unanswered].compactMap(\.self).max() {
      return waiting
    }
    if !asksForPerson.isEmpty { return .question }
    switch closingAsk?.kind {
    case .question: return .question
    case .offer: return .offer
    case nil: return nil
    }
  }

  /// What it wants, for the row's second line and the notification.
  var wants: String? {
    if let pending = session.status.pendingPermissions.first, pending.request.isChoice {
      return UserQuestion.list(pending.request.input).first?.question ?? waitingFor
    }
    if let pending = session.status.pendingPermissions.first, pending.request.isPlan {
      return String(localized: "Claude has finished a plan and is waiting for your review.")
    }
    // A held message alone holds up nothing: the turn's own ask goes first.
    let onlyHeld =
      session.status.pendingPermissions.isEmpty && pendingElicitation == nil
      && heldPeerMessage != nil
    if !onlyHeld, let waitingFor { return waitingFor }
    if session.phase == .ready, let unanswered = session.earlierQuestion {
      return UserQuestion.list(unanswered.input).first?.question ?? closingAsk?.text
    }
    return teammateAsk ?? closingAsk?.text ?? waitingFor
  }

  /// The question or offer the newest turn ended on, while it waits: nil once a prompt
  /// went, after Dismiss, once the process ended, and for a row held read-only.
  var closingAsk: ClosingAsk? { asked?.ask }

  /// What a reply names `closingAsk` by, wherever it was read from.
  var closingAskID: String? { asked.map { askID($0.messageID, $0.ask) } }

  /// Whether the ask `id` names is still the newest, with nothing written since: a reply to it
  /// can go. Dismissed here, it still is: Dismiss only quiets it. It is too while a background
  /// task's report runs a turn, and after a compaction Drakar started.
  func stillAsks(_ id: String) -> Bool {
    let status = session.status
    let standing: (messageID: String, ask: ClosingAsk, text: String?)?
    if status.isRunning {
      let wrote =
        status.repliedBeforeTurn
        || session.transcript.queuedPrompts.contains { $0.fromAgent != true }
      standing =
        wrote
        ? nil
        : newestAsk(in: status.closingTextsBeforeTurn + status.closingTextsBeforeClientTurns)
    } else {
      standing = newestAsk ?? newestAsk(in: status.closingTextsBeforeClientTurns)
    }
    return standing.map { askID($0.messageID, $0.ask) } == id
  }

  /// The message an ask ends, by its id where that lasts: Claude's is the API's. The others
  /// number theirs again when the history is loaded, so theirs goes by its words.
  private func askID(_ messageID: String, _ ask: ClosingAsk) -> String {
    guard session.agent != .claude else { return messageID }
    let digest = SHA256.hash(data: Data(ask.text.utf8))
    return "text-" + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
  }

  /// Quiets `closingAsk` until a newer one.
  func dismissAsk() {
    dismissedAsk = asked?.messageID
  }

  private var asked: (messageID: String, ask: ClosingAsk)? {
    guard AttentionChoice.recognisesAsks, !session.isReadOnly else { return nil }
    switch session.phase {
    case .exited, .failed: return nil
    case .idle, .starting, .ready: break
    }
    guard let found = newestAsk, found.messageID != dismissedAsk else { return nil }
    return (found.messageID, found.ask)
  }

  /// The question the newest turn ended asking, for other agents to answer
  /// (`ReviewSubject.question`): whether or not the person dismissed it or has asks marked,
  /// and after the process ended. While a turn runs, the one the turn before it ended asking,
  /// `replied` when the person wrote since. Nil for an offer. `asked` is the paragraphs that
  /// ask it as the agent wrote them; the ask's own text where only the file's summary is
  /// known.
  var lastQuestion: (messageID: String, ask: ClosingAsk, asked: String, replied: Bool)? {
    let status = session.status
    let newest =
      status.isRunning ? newestAsk(in: status.closingTextsBeforeTurn) : newestAsk
    guard let found = newest, found.ask.kind == .question else { return nil }
    let asked = found.text.map(ClosingAsk.askingParagraphs(of:)) ?? ""
    return (
      found.messageID, found.ask, asked.isEmpty ? found.ask.text : asked,
      status.isRunning && status.repliedBeforeTurn
    )
  }

  /// The newest ask since the person last wrote, and the text it was read from when that is
  /// in memory.
  private var newestAsk: (messageID: String, ask: ClosingAsk, text: String?)? {
    // A reviewer's last reply is its report, read by the session or lead that asked for it,
    // not a question to the person, even when it quotes code like `failed ? a : b`.
    guard !isReviewer else { return nil }
    // The file's summary stands in only while nothing is in memory: a session started here
    // has no history to read, and the summary of its file lags the live turn.
    if !session.status.hasEntries, let preview {
      return preview.closingMessageID.flatMap { id in preview.closingAsk.map { (id, $0, nil) } }
    }
    // The newest ask since the person last wrote: a turn a background task started does
    // not answer what the turn before it asked.
    let status = session.status
    return newestAsk(
      in: (status.closingText.map { [$0] } ?? []) + status.earlierClosingTexts)
  }

  /// The first of `closings`, newest first, that asks something.
  private func newestAsk(in closings: [ClosingText])
    -> (messageID: String, ask: ClosingAsk, text: String?)?
  {
    for closing in closings {
      if let ask = detect(closing) { return (closing.messageID, ask, closing.text) }
    }
    return nil
  }

  private func detect(_ closing: ClosingText) -> ClosingAsk? {
    let key = "\(closing.messageID)#\(closing.text.utf8.count)"
    if let cached = detected[key] { return cached }
    let ask = ClosingAsk.detect(closing.text)
    if detected.count > Transcript.maxEarlierClosingTexts * 2 { detected.removeAll() }
    detected[key] = ask
    return ask
  }

  /// The gauge from what this session knows: its process's report (Claude Code's
  /// `get_context_usage`, or the window Codex and Antigravity send with their usage), its own
  /// model, the account's, the newest message's.
  func gauge(accountModel: String?) -> ContextGauge? {
    let status = session.status
    if status.contextUsage == nil, let preview = unloadedPreview {
      return ContextGauge.make(
        usage: preview.context?.usage, reportedLimit: nil, initModelID: nil,
        attachmentModelID: preview.modelID, accountModelID: accountModel,
        messageModelID: preview.context?.modelID)
    }
    return ContextGauge.make(
      usage: status.contextUsage,
      reportedLimit: session.reportedContext?.maxTokens ?? status.contextWindow,
      initModelID: status.session?.model, attachmentModelID: nil,
      accountModelID: accountModel, messageModelID: status.contextModelID)
  }

  /// The last activity this window saw itself, for an agent whose files nothing watches: a
  /// Codex rollout file's date, or when a Grok Build or Antigravity turn ended.
  var activityDate: Date?

  /// The session's last activity: the newer of its summary's date (Claude Code's watched
  /// transcript, or what a restored row read once) and `activityDate`.
  var lastActivity: Date? { [preview?.modified, activityDate].compactMap { $0 }.max() }

  /// Why the row stopped, for its second line: the failure, or "Stopped, exit 1".
  var stopReason: String? {
    switch session.phase {
    case .failed(let reason): reason
    case .exited(let status) where status != 0: String(localized: "Stopped, exit \(status)")
    case .idle, .starting, .ready, .exited: nil
    }
  }

  var hasStopped: Bool {
    switch session.phase {
    case .failed: true
    case .exited(let status): status != 0
    case .idle, .starting, .ready: false
    }
  }

  // MARK: - Sign in again

  /// A Retry after a sign-in is under way: its button is off until it has sent or given up.
  private(set) var isRetryingAfterSignIn = false

  /// What Retry sends: the composer's text when it holds some, else the refused prompt,
  /// else `resumeText` for a request refused after a reply, which carries on from there.
  func retryText(for failure: SignInFailure) -> String {
    let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    return typed.isEmpty ? (failure.prompt ?? Self.resumeText) : typed
  }

  /// Sends again once the account is signed in (`retryText`). Checked again here, after the
  /// click: the failure must still be the session's newest, its account signed in, and the
  /// session able to take it. The composer is read once the check is done, so text typed
  /// meanwhile is what goes; it goes back on a refusal.
  func retryAfterSignIn(store: SignInStore = .shared) async {
    guard !isRetryingAfterSignIn, let failure = session.status.signInFailure,
      let account = session.effectiveAccount
    else { return }
    isRetryingAfterSignIn = true
    defer { isRetryingAfterSignIn = false }
    guard await store.refresh(account, force: true)?.isSignedIn(at: .now) == true,
      session.status.signInFailure == failure
    else { return }
    let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    let text = retryText(for: failure)
    if !typed.isEmpty { draft = "" }
    if await !session.retryAfterSignIn(text), !typed.isEmpty {
      draft = draft.isEmpty ? typed : "\(typed)\n\n\(draft)"
    }
  }

  // MARK: - Usage limit

  /// The usage limit the newest request was refused by, while it holds, its process runs
  /// and no turn does. An ended session is ended, whatever its last request met.
  func usageLimit(at now: Date) -> APIErrorNote? {
    _ = limitLifted
    guard session.isProcessRunning, !session.status.isRunning,
      let limit = session.status.usageLimit, limit.isLimit(at: now)
    else { return nil }
    watchReset(of: limit)
    return limit
  }

  /// Bumped when a limit's reset passes: what reads `usageLimit` redraws then, with
  /// nothing else changing.
  private var limitLifted = 0
  @ObservationIgnored private var watchedReset: Date?

  private func watchReset(of limit: APIErrorNote) {
    guard let reset = limit.resetsAt, reset != watchedReset else { return }
    watchedReset = reset
    Task { @MainActor [weak self] in
      // Only while its session is there and this is still the reset it waits for: a closed
      // tab would otherwise keep waking the main actor every minute until the reset, days on.
      while Date.now < reset {
        guard let self, self.watchedReset == reset else { return }
        try? await Task.sleep(for: .seconds(min(max(reset.timeIntervalSinceNow, 1), 60)))
      }
      guard let self, self.watchedReset == reset else { return }
      self.limitLifted += 1
      Attention.shared.refresh()
    }
  }

  var usageLimit: APIErrorNote? { usageLimit(at: .now) }

  /// For the row's second line: `Weekly limit · resets Fri 06:00`.
  var limitLine: String? {
    guard let limit = usageLimit else { return nil }
    if let held = heldResume {
      return String(localized: "\(limit.shortTitle) · continues \(Self.moment(held.at))")
    }
    guard let reset = limit.resetsAt else { return limit.shortTitle }
    return String(localized: "\(limit.shortTitle) · resets \(Self.moment(reset))")
  }

  /// `13:10` today, `Fri 06:00` on another day.
  static func moment(_ date: Date) -> String {
    Calendar.current.isDateInToday(date)
      ? date.formatted(date: .omitted, time: .shortened)
      : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
  }

  /// A prompt held until a usage limit lifts: "Continue when it resets".
  struct HeldResume: Equatable {
    var text: String
    /// When it goes: a minute after the reset, which the API counts by its own clock.
    var at: Date
  }

  private(set) var heldResume: HeldResume?
  @ObservationIgnored private var heldResumeTask: Task<Void, Never>?

  /// What a held resume sends when the composer is empty.
  static let resumeText = "continue"

  /// Holds `text` until a minute after `reset`, then sends it, unless the session moved on
  /// meanwhile: a reply came, a turn runs, or it can no longer take a prompt. `sent` is
  /// told it went. Not kept across launches, where the person's own words come back as a draft
  /// (`unsentText`).
  func holdResume(_ text: String, until reset: Date, sent: @escaping @MainActor () -> Void) {
    cancelHeldResume()
    let held = HeldResume(text: text, at: reset.addingTimeInterval(60))
    heldResume = held
    heldResumeTask = Task { @MainActor [weak self] in
      // Short sleeps, so that a Mac asleep through the reset sends soon after it wakes.
      while !Task.isCancelled, Date.now < held.at {
        let left = held.at.timeIntervalSinceNow
        try? await Task.sleep(for: .seconds(min(max(left, 1), 30)))
      }
      guard !Task.isCancelled, let self, self.heldResume == held else { return }
      // A turn running or a session that cannot take it: the person's words go back to the
      // composer rather than nowhere.
      guard self.session.status.usageLimit != nil, self.session.canSend else {
        return self.cancelHeldResume(restoring: true)
      }
      self.heldResume = nil
      self.heldResumeTask = nil
      self.session.send(held.text)
      sent()
    }
  }

  /// `restoring` puts held text the person wrote back in the composer, before what they
  /// have typed since.
  func cancelHeldResume(restoring: Bool = false) {
    heldResumeTask?.cancel()
    heldResumeTask = nil
    if restoring { draft = unsentText }
    heldResume = nil
  }

  /// The draft, after the person's own words a held resume waits to send.
  var unsentText: String {
    guard let text = heldResume?.text, text != Self.resumeText else { return draft }
    return draft.isEmpty ? text : "\(text)\n\n\(draft)"
  }
}

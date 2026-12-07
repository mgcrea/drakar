import AppKit
import DrakarKit
import Foundation
import Observation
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
  /// The review this session asked for (`Project.review`), until it is used or dismissed.
  var review: ReviewLink?
  /// The session this one reviews, when it is a reviewer.
  var reviewOf: ProjectSession.ID?
  /// The session whose `drakar_start_session` call started this one (`SessionParent`).
  var startedBy: StartedBy?
  /// A review is being prepared: its history read, its folder's changes looked at.
  var isStartingReview = false
  /// What a review put in the waiting plan's feedback field.
  var planFeedback: PlanFeedbackFill?

  func reveal(call: String) {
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
  var scrollAnchor: String?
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

  init(session: AgentSession) {
    self.session = session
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

  /// What the first waiting permission request wants, "Bash: make test", else what the
  /// first waiting question asks, "linear: Which team?".
  var waitingFor: String? {
    if let pending = session.status.pendingPermissions.first {
      let name = pending.request.displayName ?? pending.request.toolName
      let summary = pending.request.summary
      return summary.isEmpty ? name : "\(name): \(summary)"
    }
    guard let elicitation = pendingElicitation?.elicitation else { return nil }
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
    let unanswered: Urgency? =
      session.phase == .ready && session.earlierQuestion != nil ? .choice : nil
    if let waiting = [permission, question, unanswered].compactMap(\.self).max() {
      return waiting
    }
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
    if let waitingFor { return waitingFor }
    if session.phase == .ready, let unanswered = session.earlierQuestion {
      return UserQuestion.list(unanswered.input).first?.question ?? closingAsk?.text
    }
    return closingAsk?.text
  }

  /// The question or offer the newest turn ended on, while it waits: nil once a prompt
  /// went, after Dismiss, once the process ended, and for a row held read-only.
  var closingAsk: ClosingAsk? { asked?.ask }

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
    let found: (messageID: String, ask: ClosingAsk)?
    // The file's summary stands in only while nothing is in memory: a session started here
    // has no history to read, and the summary of its file lags the live turn.
    if !session.status.hasEntries, let preview {
      found = preview.closingMessageID.flatMap { id in preview.closingAsk.map { (id, $0) } }
    } else {
      // The newest ask since the person last wrote: a turn a background task started does
      // not answer what the turn before it asked.
      let status = session.status
      let closings = (status.closingText.map { [$0] } ?? []) + status.earlierClosingTexts
      found =
        closings.lazy.compactMap { closing in
          self.detect(closing).map { (closing.messageID, $0) }
        }.first
    }
    guard let found, found.messageID != dismissedAsk else { return nil }
    return found
  }

  private func detect(_ closing: ClosingText) -> ClosingAsk? {
    let key = "\(closing.messageID)#\(closing.text.utf8.count)"
    if let cached = detected[key] { return cached }
    let ask = ClosingAsk.detect(closing.text)
    if detected.count > Transcript.maxEarlierClosingTexts * 2 { detected.removeAll() }
    detected[key] = ask
    return ask
  }

  /// The gauge from what this session knows: its process's report, its own model, the
  /// account's, the newest message's.
  func gauge(accountModel: String?) -> ContextGauge? {
    let status = session.status
    if status.contextUsage == nil, let preview = unloadedPreview {
      return ContextGauge.make(
        usage: preview.context?.usage, reportedLimit: nil, initModelID: nil,
        attachmentModelID: preview.modelID, accountModelID: accountModel,
        messageModelID: preview.context?.modelID)
    }
    return ContextGauge.make(
      usage: status.contextUsage, reportedLimit: session.reportedContext?.maxTokens,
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
      while Date.now < reset {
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
  /// told it went. Not kept across launches.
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
    if restoring, let text = heldResume?.text, text != Self.resumeText {
      draft = draft.isEmpty ? text : "\(text)\n\n\(draft)"
    }
    heldResume = nil
  }
}

/// The pane of a project window the keys go to, stored by name. No case is to be added: an
/// older Drakar decodes every project's memory at once (`ProjectMemory`), and one value it
/// does not know makes it read none, then write back only the windows it has open, losing
/// the rest. A pane added later is stored beside it, as the sidebar is
/// (`StoredProject.sidebarHasKeys`).
enum FocusedPane: String, Codable {
  case composer, editor
  /// The tab strip; before the tabs, the sidebar's list, which is what an older Drakar reads
  /// it as.
  case sessions
}

/// What a project window keeps between launches: the sessions it held and the one shown,
/// the editor's tabs and the active one, and the pane the keys were in.
struct StoredProject: Codable, Equatable {
  var sessions: [ResumeTarget] = []
  var selected: String?
  /// Per session id, the message id of the ask dismissed. Optional so that a window stored
  /// before the field existed still decodes.
  var dismissedQuestions: [String: String]?
  /// The open tabs' paths, in order. Optional for the same reason.
  var documents: [String]?
  var activeDocument: String?
  var focusedPane: FocusedPane?
  /// The sidebar's list had the keys, `focusedPane` saying `.sessions`: apart, since a pane
  /// value an older Drakar does not know loses it every project's memory (`FocusedPane`).
  /// Nil for false, so that the window stored is otherwise as before.
  var sidebarHasKeys: Bool?
  /// How the sidebar sorts; nil for `.opened`, and for a window stored before sorting.
  var sessionOrder: SessionOrder?
  /// After Replying moves on; nil for off (`AfterReply.stays`).
  var movesOnAfterReply: Bool?
  /// With `movesOnAfterReply`, it moves on in any project window (`AfterReply.nextInAnyProject`);
  /// nil for this window's own. Apart, so that an older Drakar still reads the window's
  /// as moving on.
  var movesOnAfterReplyAcrossProjects: Bool? = nil
  /// The batches still sending or running. Optional so that a window stored before they were
  /// kept still decodes.
  var fanOuts: [StoredFanOut]?
  /// Forks that ran no turn, so have no transcript of their own to resume. Optional so that a
  /// window stored before they were kept still decodes.
  var pendingForks: [StoredFork]?
  /// Last known title per session id, so reopened tabs show their title immediately before
  /// background previews or history finish loading. Optional so that a window stored before
  /// it existed still decodes.
  var titles: [String: String]? = nil
  /// The reviews open between restored tabs (`StoredReview`). Optional so that a window
  /// stored before reviews still decodes.
  var reviews: [StoredReview]? = nil
  /// Each started session's parent, by the child's session id (`StartedBy`). Optional so
  /// that a window stored before it existed still decodes.
  var startedBy: [String: StartedBy]? = nil

  /// Nothing worth bringing back: no session, no tab, no batch, and no sort or switch chosen.
  var isEmpty: Bool {
    sessions.isEmpty && documents?.isEmpty != false && sessionOrder == nil
      && movesOnAfterReply == nil && fanOuts?.isEmpty != false
      && pendingForks?.isEmpty != false
  }
}

/// A fork not yet sent: what it forks and where, its name, and its composer's draft (a fork
/// from a prompt holds that prompt's text).
struct StoredFork: Codable, Equatable {
  var target: ResumeTarget
  var name: String?
  var draft: String
}

/// Each project's `StoredProject`, app-wide in `UserDefaults` by folder. A window's scene
/// storage comes back only when macOS restores windows at launch, which quitting closes by
/// default: without this, a window opened after a relaunch lost its sessions to Ended.
/// Removing a row from the window is what lets it go.
enum ProjectMemory {
  static let key = "drakar.projectSessions"

  /// `runner`: the runner the folder is on, nil for this Mac's.
  static func stored(
    for folder: URL, runner: String? = nil, in defaults: UserDefaults = SupportDefaults.store
  ) -> StoredProject? {
    all(in: defaults)[path(of: folder, runner: runner)]
  }

  static func remember(
    _ stored: StoredProject, for folder: URL, runner: String? = nil,
    in defaults: UserDefaults = SupportDefaults.store
  ) {
    var all = all(in: defaults)
    all[path(of: folder, runner: runner)] = stored.isEmpty ? nil : stored
    defaults.set(try? JSONEncoder().encode(all), forKey: key)
  }

  private static func all(in defaults: UserDefaults) -> [String: StoredProject] {
    defaults.data(forKey: key).flatMap {
      try? JSONDecoder().decode([String: StoredProject].self, from: $0)
    } ?? [:]
  }

  /// A runner's folder under its runner's id, which no path of this Mac's starts with.
  private static func path(of folder: URL, runner: String?) -> String {
    let path = ProjectPath.normalize(folder)
    return runner.map { "\($0):\(path)" } ?? path
  }
}

/// A project window: a folder, its editor, and the sessions attached to it.
@Observable
final class Project {
  let folder: URL
  /// The runner the folder is on (`RunnerSettings.id`), nil for this Mac's. A runner's
  /// project is never the local one at the same path (remote sessions spec §4).
  let runner: String?
  let workspace: Workspace
  private(set) var sessions: [ProjectSession] = []
  var selectedID: ProjectSession.ID? {
    // Another session shown is what the person looks at now: Changes follows it.
    didSet { if selectedID != oldValue { workspace.changesPin = nil } }
  }
  /// How the sidebar lists Elsewhere. The tabs keep their own order, which only a drag changes.
  var sessionOrder: SessionOrder = .opened
  /// After Replying: whether a reply to the shown session shows the next one wanting the
  /// person, and where it looks for it.
  var afterReply: AfterReply = .stays
  /// Per session live elsewhere, the message id of the ask dismissed, kept with the window's
  /// own in `StoredProject.dismissedQuestions`.
  private(set) var dismissedElsewhere: [String: String] = [:]
  /// Whether the shown session's composer takes the focus when it appears: not when the
  /// strip's or the sidebar's arrow keys chose it, so the keys stay where they are. Watched:
  /// a session the deck kept built appears again without being built again, and reads it
  /// afresh only when told it changed. Set only when it does, so a click after a click
  /// redraws nothing.
  private(set) var focusesComposer = true
  /// A tab of the inspector asked for from outside it (the composer's context popover): the
  /// window shows its inspector, which opens on the tab and clears this.
  var inspectorRequest: InspectorTab?
  /// The session whose permission rules Session › Permission Rules… shows in a sheet.
  var permissionRulesSession: ProjectSession?
  /// The tab switch `select` began, until the deck has drawn its session
  /// (`TabSignposts.switchDrawn`).
  @ObservationIgnored var pendingSwitch: (id: ProjectSession.ID, state: OSSignpostIntervalState)?
  /// While `broadcast` sends: a prompt to the marked rows doesn't move on.
  @ObservationIgnored private var isBroadcasting = false
  /// While `forAgent` runs: what an agent sends or answers through the MCP server is not the
  /// person's reply, and moves the window on to no other session.
  @ObservationIgnored private var isWritingForAgent = false
  /// Stands in for the located binary in every session this window makes, in tests.
  @ObservationIgnored var executableOverride: URL?
  /// Where `ProviderMoveLinks` are kept; tests use their own.
  @ObservationIgnored var moveLinks: UserDefaults = SupportDefaults.store
  /// Where the sessions this window doesn't hold are listed from; tests give it their own.
  @ObservationIgnored var monitor = SessionMonitor.shared
  /// Where the window's sessions run and come back from: this Mac's host, or a runner
  /// project's runner's while it is the runner the project names, read each time rather
  /// than kept. None for a runner project whose runner is no longer the one set up: the
  /// window cannot reach it. Tests give their own.
  var sessionHost: SessionHost? {
    get {
      if let givenHost { return givenHost }
      guard let runner else { return .shared }
      return runnerHost().flatMap { $0.reaches(runner: runner) ? $0 : nil }
    }
    set { givenHost = newValue }
  }
  @ObservationIgnored private var givenHost: SessionHost?
  /// The runner set up now (`SessionHost.runner`); tests give their own.
  @ObservationIgnored var runnerHost: () -> SessionHost? = { SessionHost.runner }
  /// Says that a tab closed on a session taken over on its runner, and where; tests give
  /// their own.
  @ObservationIgnored var noticeTakenOver: (ProjectSession, String) -> Void = {
    Attention.shared.takenOver($0, on: $1)
  }
  /// The session host's processes being taken back, so that two calls take each once.
  @ObservationIgnored private var adopting: Set<String> = []
  /// The session host's processes `reopen(_:among:)` is taking back, so that a second open
  /// meanwhile leaves it to the first.
  @ObservationIgnored private var reopening: Set<String> = []
  /// The session host's ids for the processes another app holds that rows here showed
  /// read-only, which `released` or a new connection settles.
  @ObservationIgnored private var shownHeldElsewhere: Set<String> = []
  /// A runner's processes whose rows were closed here while this Mac still owned them and was
  /// reconnecting: such a one stays with its stale relay, and the host says `released` once
  /// that relay goes, as it does of a process brought back. Not taken then, for it was closed
  /// here; Home lists it, and opens it again (`reopen`).
  @ObservationIgnored private var closedHere: Set<String> = []
  /// The window's sessions whose tabs were closed at work, by session id, with the session
  /// host's id for each process (session tabs spec, After a tab at work is closed): listed
  /// under Elsewhere until the process ends, and opened from there by taking it back
  /// (`reopen`), never watched. Learnt when the tab closes, and from what a reopened window or
  /// a launch passes over (`adoptHeld`); dropped once the host lets the process go, or once
  /// `reopen` has taken it back.
  private var closedAtWork: [String: String] = [:]
  /// A runner window's take-back found its runner out of reach (`takeBackHeld`): no listing
  /// came, which says nothing of what the runner holds for it. Taken back on the first new
  /// connection a listing comes on, as the take-back would have.
  @ObservationIgnored private var takeBackMissed = false
  /// The accounts a session rebuilt here, from a process the host holds, finds its picked
  /// account and its transcript in; tests give their own.
  @ObservationIgnored var accounts: () -> [ClaudeAccount] = { ClaudeAccount.discover() }
  /// The batches still sending or running, one banner each.
  private(set) var fanOuts: [FanOutBatch] = []
  /// The window closed or went home: nothing it takes back or restores starts after that.
  @ObservationIgnored private(set) var isStopped = false
  /// The batches the window was stored with, until `takeBackHeld` has the rows they need.
  @ObservationIgnored private var storedFanOuts: [StoredFanOut] = []
  /// The Run in Each Subfolder sheet, while shown.
  var fanOutRequest: FanOutRequest?
  /// Rows marked with ⌘- or ⇧-click: the composer's prompt goes to each of them.
  private(set) var marked: Set<ProjectSession.ID> = []
  /// What the last prompt to the marked rows did, until the next click.
  private(set) var lastBroadcast: BroadcastResult?
  /// The last row clicked without ⇧: where a ⇧-click's range starts.
  @ObservationIgnored private var markAnchor: ProjectSession.ID?
  /// Ended or Archived rows marked with ⌘- or ⇧-click, by `SessionSummary.id`, all in
  /// `markedSection`: what Archive or Unarchive N Sessions acts on. Never beside `marked`.
  private(set) var markedSummaries: Set<SessionSummary.ID> = []
  private(set) var markedSection: SummarySection = .ended
  /// The last summary row clicked without ⇧: where a ⇧-click's range starts.
  @ObservationIgnored private var summaryAnchor: SessionSummary.ID?
  /// The lists the inspector shows: this folder's under the window's account.
  private(set) var capabilities: Capabilities
  /// What the lists brought since the inspector was last seen.
  private(set) var capabilityMarks = CapabilityMarks()
  /// How long file changes settle before the lists are read again; tests shorten it.
  @ObservationIgnored var capabilityDebounce: Duration = .seconds(2)
  @ObservationIgnored private var capabilityObserver: UUID?
  @ObservationIgnored private var capabilityRefresh: Task<Void, Never>?
  @ObservationIgnored private var codexSkillRefresh: Task<Void, Never>?
  /// Who hears the project's skill files change as it happens: the Skills window.
  @ObservationIgnored private var skillFileObservers: [UUID: () -> Void] = [:]
  /// The pane that had the keys at the last quit, until it takes them back.
  @ObservationIgnored private var restoredFocus: FocusedPane?
  /// The sidebar's list had the keys at the last quit, until it takes them back.
  @ObservationIgnored private var restoresSidebarFocus = false

  init(folder: URL, runner: String? = nil, restoring stored: StoredProject? = nil) {
    self.folder = folder
    self.runner = runner
    // A runner's folder is none of this Mac's: no tree, watcher or editor read it here, and no
    // account of this Mac's lists it (remote sessions spec §4).
    workspace = Workspace(folder: folder, runner: runner)
    capabilities =
      runner == nil
      ? CapabilityStore.shared.capabilities(
        for: folder, account: AccountStore.shared.windowAccount(for: folder))
      : Capabilities.onRunner(folder: folder)
    for target in stored?.sessions ?? [] {
      guard !sessions.contains(where: { $0.sessionID == target.sessionID }) else { continue }
      let folder = URL(filePath: target.cwd, directoryHint: .isDirectory)
      let item = make(AgentSession(folder: folder, resuming: target))
      item.dismissedAsk = stored?.dismissedQuestions?[target.sessionID]
      item.restoredTitle = stored?.titles?[target.sessionID]
      item.startedBy = stored?.startedBy?[target.sessionID]
      sessions.append(item)
    }
    // Each its own row, though it shares its original's session id until its first turn.
    for fork in stored?.pendingForks ?? [] {
      let folder = URL(filePath: fork.target.cwd, directoryHint: .isDirectory)
      let session = AgentSession(folder: folder, resuming: fork.target)
      if let name = fork.name { session.rename(to: name) }
      let item = make(session)
      item.draft = fork.draft
      if fork.name == nil { item.restoredTitle = stored?.titles?[fork.target.sessionID] }
      sessions.append(item)
    }
    // No fan-out runs on a runner's folder (remote sessions spec §4).
    storedFanOuts = runner == nil ? stored?.fanOuts ?? [] : []
    sessionOrder = stored?.sessionOrder ?? .opened
    afterReply = AfterReply(stored: stored)
    let own = Set(sessions.compactMap(\.sessionID))
    dismissedElsewhere = (stored?.dismissedQuestions ?? [:]).filter { !own.contains($0.key) }
    selectedID =
      sessions.first { $0.sessionID == stored?.selected }?.id ?? sessions.first?.id
    if let selected { load(selected) }
    for item in sessions { readPreview(item) }
    restoreReviews(stored?.reviews ?? [])
    let sidebarHasKeys = stored?.sidebarHasKeys == true
    workspace.restore(
      stored?.documents ?? [], active: stored?.activeDocument, focus: stored?.focusedPane,
      sidebarHasKeys: sidebarHasKeys)
    // The editor's file may be gone since: the composer takes the keys rather than nobody.
    var focus = stored?.focusedPane ?? .composer
    if focus == .editor, workspace.documents.isEmpty { focus = .composer }
    focusesComposer = focus == .composer && !sidebarHasKeys
    restoredFocus = sidebarHasKeys ? nil : focus
    restoresSidebarFocus = sidebarHasKeys
    observeCapabilities()
    workspace.onCapabilityFilesChanged = { [weak self] in self?.capabilityFilesChanged() }
    workspace.onCodexSkillFilesChanged = { [weak self] in self?.codexSkillFilesChanged() }
    workspace.shownTranscriptFind = { [weak self] in self?.selected?.find }
  }

  /// What to call a runner project's runner: its name as set up now, or that it is no longer
  /// set up. Nil for this Mac's.
  var runnerName: String? {
    runner.map { SessionHost.name(ofRunner: $0, on: runnerHost()) }
  }

  /// Whether `pane` is the one to take the keys back after a relaunch; true once.
  func claimsRestoredFocus(_ pane: FocusedPane) -> Bool {
    guard restoredFocus == pane else { return false }
    restoredFocus = nil
    return true
  }

  /// Whether the sidebar's list takes the keys back after a relaunch; true once. Folded
  /// (`shown` false), it can't: the shown session's composer takes them, rather than nobody.
  func claimsRestoredSidebarFocus(shown: Bool) -> Bool {
    guard restoresSidebarFocus else { return false }
    restoresSidebarFocus = false
    guard shown else {
      focusesComposer = true
      selected?.focusRequest += 1
      return false
    }
    return true
  }

  var selected: ProjectSession? { sessions.first { $0.id == selectedID } }

  /// The folder the Changes pane reads: the worktree picked in Branches, else the shown
  /// session's (a worktree's, for one running in it), else the window's.
  var changesFolder: URL { workspace.changesPin ?? selected?.session.folder ?? folder }

  func session(withID sessionID: String) -> ProjectSession? {
    sessions.first { $0.sessionID == sessionID }
  }

  /// The sessions below the window's own rows: live elsewhere, and ended. Kept until what
  /// it is made from changes: the sidebar, its badge, the menus and the window's storage
  /// each ask, and grouping looks at every session under the folder.
  var groups: ProjectGroups {
    let folder = ProjectPath.normalize(self.folder)
    let others = OpenSessions.shared.folders.filter { $0 != folder }
    let attached = Set(held.compactMap(\.sessionID))
    // A tab closed at work is elsewhere too, whether or not the registry was read since.
    let inOtherWindows = Set(
      OpenSessions.shared.projects.values.filter { $0 !== self }
        .flatMap { $0.held.compactMap(\.sessionID) }
    ).union(closedAtWork.keys)
    // Asked even when the groups are kept, so that a view reading them redraws on a change.
    // This Mac's transcripts are none of a runner's folder's.
    let summaries = runner == nil ? monitor.summaries(under: folder) : []
    let key = GroupsKey(
      generation: runner == nil ? monitor.generation(under: folder) : 0, others: others,
      attached: attached,
      inOtherWindows: inOtherWindows)
    if let keptGroups, keptGroups.key == key { return keptGroups.groups }
    // Kept apart from the groups: every line a session here writes regroups, the open
    // folders seldom change, and building the owners resolves each one's links on disk.
    let folders = [folder] + others
    let owners =
      if let keptOwners, keptOwners.folders == folders {
        keptOwners.owners
      } else {
        ProjectSessions.owners(folder: folder, otherFolders: others)
      }
    keptOwners = (folders, owners)
    let groups = ProjectSessions.group(
      summaries, folder: folder, owners: owners,
      attached: attached, inOtherWindows: inOtherWindows, checkout: monitor.checkout(of:))
    keptGroups = (key, groups)
    return groups
  }

  @ObservationIgnored private var keptOwners: (folders: [String], owners: ProjectPath.Owners)?

  /// What `groups` is made from.
  private struct GroupsKey: Equatable {
    var generation: Int
    var others: [String]
    var attached: Set<String>
    var inOtherWindows: Set<String>
  }

  @ObservationIgnored private var keptGroups: (key: GroupsKey, groups: ProjectGroups)?

  /// The window's own rows as the sidebar lists them: in tab order by default, or sorted by
  /// `sessionOrder` when chosen in the sidebar menu.
  var listedHeld: [ProjectSession] {
    sessionOrder.sorted(held) { item in
      SessionOrder.Key(
        state: RowState(item), activity: item.lastActivity,
        folder: item.session.folder.path(percentEncoded: false))
    }
  }

  /// `groups`, Elsewhere as the sidebar lists it.
  var listedGroups: ProjectGroups { listed(groups) }

  /// `groups` as the sidebar lists them: Elsewhere sorted, Ended without the archived.
  private func listed(_ groups: ProjectGroups) -> ProjectGroups {
    var groups = groups
    let archived = monitor.archived
    groups.ended.removeAll { archived.contains($0.archiveKey) }
    groups.elsewhere = sessionOrder.sorted(groups.elsewhere) { summary in
      SessionOrder.Key(
        state: RowState(elsewhere: summary, urgency: urgency(of: summary)),
        activity: summary.live?.updatedAt ?? summary.modified, folder: summary.cwd ?? "")
    }
    return groups
  }

  /// How much a session listed elsewhere wants the person.
  func urgency(of summary: SessionSummary) -> Urgency? {
    Urgency.of(
      summary, recognisesAsks: AttentionChoice.recognisesAsks,
      dismissed: dismissedElsewhere[summary.sessionID])
  }

  /// Quiets the question or offer a session elsewhere ended on, until it asks another. On
  /// the session the window shows, from Session › Dismiss or the row's menu, it is a reply.
  func dismissAsk(_ summary: SessionSummary) {
    dismissedElsewhere[summary.sessionID] = summary.closingMessageID
    // A row watching it here asks again once that process exits, unless it knows too.
    let watching = session(withID: summary.sessionID)
    watching?.dismissedAsk = summary.closingMessageID
    Attention.shared.refresh()
    if let watching, watching.id == selectedID { replied(watching) }
  }

  /// A session listed elsewhere, shown: in the Drakar window that holds it, taken back as a
  /// live tab when its tab here was closed at work, or watched here.
  func openElsewhere(_ summary: SessionSummary, focusingComposer: Bool = true) {
    if let (owner, item) = OpenSessions.shared.locate(summary.sessionID) {
      owner.select(item)
      owner.workspace.window?.makeKeyAndOrderFront(nil)
    } else if let hostID = closedAtWork[summary.sessionID] {
      Task { await reopenClosed(hostID, summary, focusingComposer: focusingComposer) }
    } else if let target = ResumeTarget(summary) {
      attach(target, watching: true, readOnly: true, focusingComposer: focusingComposer)
    }
  }

  /// A tab closed at work opened again from Elsewhere: taken back while the host still holds
  /// its process; once that is gone, it is shown as any session elsewhere.
  private func reopenClosed(
    _ hostID: String, _ summary: SessionSummary, focusingComposer: Bool
  ) async {
    guard let held = await sessionHost?.listed(), !isStopped else { return }
    if held.contains(where: { $0.id == hostID }) {
      await reopen(hostID, among: held)
    } else {
      closedAtWork = closedAtWork.filter { $0.value != hostID }
      openElsewhere(summary, focusingComposer: focusingComposer)
    }
  }

  /// The session elsewhere the selected row watches, while it is listed there.
  private var watchedElsewhere: SessionSummary? {
    guard let selected, selected.isWatching, let id = selected.sessionID else { return nil }
    return groups.elsewhere.first { $0.sessionID == id }
  }

  /// Whether the shown session ended on a question or an offer Dismiss can quiet.
  var canDismissSelected: Bool {
    if selected?.closingAsk != nil { return true }
    guard let summary = watchedElsewhere else { return false }
    return [.question, .offer].contains(urgency(of: summary))
  }

  func dismissSelected() {
    if let selected, selected.closingAsk != nil {
      dismissAsk(selected)
    } else if let summary = watchedElsewhere {
      dismissAsk(summary)
    }
  }

  /// The question the shown session ended on, when a bare "Yes" answers it and its composer
  /// could send one: the toolbar's Yes and No, Session > Answer Yes and Answer No. Never for
  /// a session live elsewhere, which Drakar only watches.
  var yesOrNoSelected: ClosingAsk? {
    guard let selected, selected.session.canSend,
      !selected.session.status.isWaitingOnPerson,
      let ask = selected.closingAsk, ask.isYesOrNo
    else { return nil }
    return ask
  }

  /// Sends "Yes" to the shown session, as its composer would, leaving the draft as it is.
  func answerYesSelected() {
    guard yesOrNoSelected != nil, let selected else { return }
    takeOver(selected)
    selected.session.send("Yes")
  }

  /// Starts the shown session's reply with "No, " and focuses it, since a bare "No" mostly
  /// earns a "What would you like instead?"; `bare` sends just that. A draft already
  /// written is kept.
  func answerNoSelected(bare: Bool = false) {
    guard yesOrNoSelected != nil, let selected else { return }
    if bare {
      takeOver(selected)
      selected.session.send("No")
      return
    }
    if selected.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      selected.draft = "No, "
    }
    selected.focusRequest += 1
  }

  /// A new session in `folder` (the project's when nil), opened right of the shown tab or at
  /// `index` in the tabs, running `agent` (Settings' default when nil) under `account` (the
  /// folder's when nil), and shown unless `shows` is false. No process until it is prompted.
  @discardableResult func newSession(
    agent: AgentKind? = nil, folder: URL? = nil, account: ClaudeAccount? = nil,
    select shows: Bool = true, at index: Int? = nil
  ) -> ProjectSession {
    // A runner's sessions are Claude Code's (remote sessions spec, Goals), under the runner
    // shell's own account: none picked here reaches it (Ruling 11).
    let item = make(
      AgentSession(
        folder: folder ?? self.folder,
        agent: runner == nil ? agent ?? ClaudeChoice.agent(forNewSessionIn: self.folder) : .claude,
        account: runner == nil ? account : nil))
    sessions.insert(item, at: index.map { min(max($0, 0), sessions.count) } ?? opensAt)
    if shows { select(item) }
    return item
  }

  /// A new session, shown, with `sources` attached and its composer taking the keys: files
  /// dropped on a "+". `otherAgent` starts the agent that is not the folder's default.
  func newSession(attaching sources: [AttachmentSource], otherAgent: Bool, at index: Int?) {
    guard !sources.isEmpty else { return }
    let agent = otherAgent ? ClaudeChoice.agent(forNewSessionIn: folder).other : nil
    newSession(agent: agent, at: index).attach(sources)
  }

  /// `item`, made by `make`, as a tab at `index`, not shown.
  func insertSession(_ item: ProjectSession, at index: Int) {
    sessions.insert(item, at: min(max(index, 0), sessions.count))
  }

  /// Switches the selected session's agent in place when it has not started yet (no history,
  /// no process), carrying over any unsent draft so switching agents in the toolbar takes
  /// effect immediately on a fresh tab. Sessions that have already run keep their own agent.
  func switchUnstartedAgent(to agent: AgentKind) {
    guard runner == nil,
      let current = selected,
      current.session.agent != agent,
      isUnstarted(current),
      !current.session.isReadOnly
    else { return }
    replaceTab(current, with: agent, handover: nil)
  }

  /// Whether `item` has not started a conversation or process yet.
  func isUnstarted(_ item: ProjectSession) -> Bool {
    !item.session.isStarted
  }

  /// Whether `item` may offer moving between providers: local project windows only, never a
  /// runner's session or one open in another process.
  func offersProviderMove(for item: ProjectSession) -> Bool {
    runner == nil && !item.session.isOnRunner && !item.session.isReadOnly
      && !item.session.readsOnly
  }

  /// Why `item` cannot move to another provider right now, or nil when it can.
  func providerMoveRefusal(for item: ProjectSession) -> String? {
    if runner != nil || item.session.isOnRunner {
      return String(localized: "Runner sessions stay on Claude Code.")
    }
    if item.session.isReadOnly {
      return String(localized: "Move or close it in the other app first.")
    }
    if item.session.readsOnly {
      return String(localized: "A reviewer stays with its agent.")
    }
    if item.session.isMoving {
      return String(localized: "Moving session…")
    }
    if item.session.isReconnecting || item.session.waitsForHost || item.session.isOutOfReach {
      return String(localized: "Wait for the session host to reconnect.")
    }
    if item.session.status.isWaitingOnPerson {
      return String(localized: "Answer the pending request before moving to another provider.")
    }
    if item.session.status.isRunning {
      return String(localized: "Finish or stop the current turn before moving to another provider.")
    }
    if !item.session.status.backgroundWork.isEmpty {
      return String(
        localized:
          "Wait for the background task to finish, or stop it, before moving to another provider.")
    }
    if !isUnstarted(item), !EntitlementMonitor.allowsWorkNow {
      return String(
        localized: "Start a trial or enter a licence key to continue in another provider.")
    }
    return nil
  }

  func canMoveProvider(_ item: ProjectSession) -> Bool {
    providerMoveRefusal(for: item) == nil
  }

  /// Moves `item` in place to `agent`, replacing its tab. For an unstarted session, switches
  /// immediately carrying over any draft and attachments; for a started session, loads its
  /// transcript if needed, stops its running process if idle, and sends the new provider a
  /// short prompt with the transcript attached as `handover.md`.
  @discardableResult func moveProvider(_ item: ProjectSession, to agent: AgentKind) async -> Bool {
    guard canMoveProvider(item), item.session.agent != agent,
      sessions.contains(where: { $0.id == item.id })
    else { return false }
    if isUnstarted(item) {
      return replaceTab(item, with: agent, handover: nil, earlier: item.earlier)
    }
    let session = item.session
    session.isMoving = true
    var moved = false
    defer {
      if !moved { session.isMoving = false }
    }
    if !session.hasLoadedHistory, session.resuming != nil {
      await session.loadHistory()
      guard !isStopped, !session.isReadOnly, !session.status.isRunning,
        !session.status.isWaitingOnPerson, !session.isReconnecting, !session.waitsForHost,
        !session.isOutOfReach, sessions.contains(where: { $0.id == item.id })
      else { return false }
    }
    if session.isProcessRunning {
      guard await session.stopAndWait() else {
        session.noteNotMoved(to: agent.name)
        return false
      }
      guard !isStopped, sessions.contains(where: { $0.id == item.id }) else { return false }
    }
    // What it continues goes along, read first if a relaunch left it unread.
    await loadEarlier(item)
    guard !isStopped, sessions.contains(where: { $0.id == item.id }) else { return false }
    let title = item.knownTitle.flatMap(SessionTitle.clean)
    let handover = TranscriptHandover(
      from: session.transcript,
      earlier: item.earlier.compactMap { part in
        part.transcript.map { (provider: part.agent.name, transcript: $0) }
      },
      title: title, from: session.agent.name, to: agent.name)
    let earlier =
      item.earlier
      + [
        EarlierPart(
          agent: session.agent, target: session.transcriptTarget(),
          transcript: session.transcript)
      ]
    moved = replaceTab(item, with: agent, handover: handover, earlier: earlier, title: title)
    return moved
  }

  @discardableResult func replaceTab(
    _ item: ProjectSession, with agent: AgentKind, handover: TranscriptHandover?,
    earlier: [EarlierPart] = [], title: String? = nil
  ) -> Bool {
    guard let index = sessions.firstIndex(where: { $0.id == item.id }) else { return false }
    let newSession = AgentSession(folder: item.session.folder, agent: agent)
    if let name = title ?? item.session.name.flatMap(SessionTitle.clean) {
      newSession.rename(to: name)
    }
    if let mode = Self.compatibleMode(from: item.session, to: agent) {
      newSession.setMode(mode)
    }
    let replacement = make(newSession)
    carryReview(from: item, to: replacement)
    replacement.earlier = earlier
    replacement.draft = item.draft
    replacement.prefill = item.prefill
    if agent.features.acceptsPDF {
      replacement.attachments = item.attachments
      replacement.attachmentNote = item.attachmentNote
    } else {
      let droppedPDFs = item.attachments.filter { $0.kind == .pdf }
      replacement.attachments = item.attachments.filter { $0.kind != .pdf }
      if droppedPDFs.isEmpty {
        replacement.attachmentNote = item.attachmentNote
      } else {
        let notes = droppedPDFs.map {
          String(localized: "\(agent.name) can't read PDFs here: \($0.preview.name ?? "PDF")")
        }
        replacement.attachmentNote = ([item.attachmentNote].compactMap(\.self) + notes)
          .joined(separator: "\n")
      }
    }
    let wasSelected = selectedID == item.id
    let wasMarked = marked.remove(item.id) != nil
    sessions[index] = replacement
    if wasMarked { marked.insert(replacement.id) }
    if wasSelected { select(replacement) }
    fanOutFinished(item)
    Attention.shared.refresh()
    if let handover {
      // The document as an attachment, so the new transcript shows a chip; inline only if
      // it could not be one.
      if let document = try? Attachment.text(
        handover.document, name: TranscriptHandover.documentName)
      {
        replacement.session.send(handover.prompt, attachments: [document])
      } else {
        replacement.session.send(handover.prompt + "\n\n" + handover.document)
      }
    }
    return true
  }

  /// Remembers what `item` continues under its session id once it has one, or, for a tab
  /// that holds none yet (a relaunch, a reopen), takes what was remembered under it.
  func linkEarlier(_ item: ProjectSession) {
    guard let id = item.sessionID, item.earlierLinkedID != id else { return }
    item.earlierLinkedID = id
    if item.earlier.isEmpty {
      item.earlier = ProviderMoveLinks.earlier(of: id, in: moveLinks).map(EarlierPart.init(target:))
    } else {
      ProviderMoveLinks.remember(item.earlier.compactMap(\.target), for: id, in: moveLinks)
    }
    relinkChildren(to: item)
  }

  /// `linkEarlier`, then the histories of what `item` continues that are not held yet, each
  /// read as its own session's would be, by a session that never starts.
  func loadEarlier(_ item: ProjectSession) async {
    linkEarlier(item)
    for part in item.earlier where part.transcript == nil && !part.isMissing {
      guard let target = part.target else { continue }
      let reader = AgentSession(folder: folder, resuming: target)
      if let executableOverride { reader.executableOverride = executableOverride }
      // Read only: no note that the next message goes uncached.
      reader.isReadOnly = true
      await reader.loadHistory()
      guard let index = item.earlier.firstIndex(where: { $0.id == part.id }) else { return }
      if reader.hasLoadedHistory {
        item.earlier[index].transcript = reader.transcript
      } else {
        item.earlier[index].isMissing = true
      }
    }
  }

  static func compatibleMode(from session: AgentSession, to agent: AgentKind)
    -> PermissionMode?
  {
    guard let mode = session.modePick else { return nil }
    let offered: [PermissionMode] =
      switch agent {
      case .claude:
        PermissionMode.allCases.filter { $0 != .bypass || ClaudeChoice.allowsBypass }
      case .codex:
        CodexPolicy.offeredModes(allowsBypass: ClaudeChoice.allowsBypass)
      case .agy:
        AgyPolicy.offeredModes(allowsBypass: ClaudeChoice.allowsBypass)
      case .grok:
        GrokPolicy.offeredModes(allowsBypass: ClaudeChoice.allowsBypass)
      }
    return offered.contains(mode) ? mode : nil
  }

  /// New Session on Runner…: the window's blank row shown, or a new one made.
  func showNewSession() {
    if let blank = sessions.first(where: isBlank) { select(blank) } else { newSession() }
  }

  /// Whether a skill can go to `target`: a new session whenever work may be sent (the
  /// licence gate, checked here too so a refused prompt leaves no row made for nothing);
  /// the shown one only when it takes slash commands and could take a prompt now (not
  /// read-only, not mid-turn).
  func canRun(in target: SkillTarget) -> Bool {
    switch target {
    case .newSession: EntitlementMonitor.allowsWorkNow
    case .current:
      selected?.session.features.slashCommands == true && selected?.session.canSend == true
    }
  }

  /// The agent whose skills the inspector lists and a new session runs them in: the shown
  /// session's, Claude Code's when none is shown.
  var skillsAgent: AgentKind { selected?.session.agent ?? .claude }

  /// What Run Skill in Subfolders… offers: the inspector's list for `skillsAgent`, the CLI's
  /// own left out.
  var fanOutSkills: [SkillEntry] {
    let all: [SkillEntry] =
      switch skillsAgent {
      case .claude: capabilities.lists.skills ?? []
      case .codex: codexSkills(for: selected?.session).skills ?? []
      case .agy, .grok: agySkills(for: selected?.session, agent: skillsAgent).skills ?? []
      }
    return all.filter { !$0.isBuiltin }
  }

  /// Whether Run in Each Subfolder is offered: not on a runner's folder, whose subfolders
  /// this Mac cannot list (remote sessions spec §4).
  var offersFanOut: Bool { runner == nil }

  /// Reads the list `fanOutSkills` gives; none for a runner's folder, which no probe of this
  /// Mac's lists.
  func loadFanOutSkills() {
    guard offersFanOut else { return }
    switch skillsAgent {
    case .claude: capabilities.loadIfNeeded()
    case .codex: codexSkills(for: selected?.session).loadIfNeeded()
    case .agy, .grok: agySkills(for: selected?.session, agent: skillsAgent).loadIfNeeded()
    }
  }

  /// Codex's skills for `session`'s folder, the project's own without a session: what its
  /// `/` menu lists and its prompts can name.
  func codexSkills(for session: AgentSession?) -> CodexSkills {
    CodexSkillStore.shared.skills(for: session?.folder ?? folder)
  }

  /// Antigravity's or Grok's commands and skills for `session`'s folder.
  func agySkills(for session: AgentSession?, agent: AgentKind? = nil) -> AgySkills {
    AgySkillStore.shared.skills(
      for: session?.folder ?? folder, agent: agent ?? session?.agent ?? .agy)
  }

  /// What `session`'s `/` menu offers: Codex's skills for a Codex session, Antigravity's or
  /// Grok's commands and skills for their sessions, Claude Code's otherwise.
  func slashCommands(for session: AgentSession) -> [SkillEntry] {
    guard session.features.slashCommands else { return [] }
    // A runner session's are what its own process listed: none before it has.
    if session.isOnRunner { return session.reportedCommands ?? [] }
    return slashCommands(of: session.agent, in: session.folder)
  }

  /// What `agent`'s `/` menu offers in `folder`, before any session of it runs there: a
  /// shortcut bound to another agent than the shown session's looks its skill up here.
  func slashCommands(of agent: AgentKind, in folder: URL) -> [SkillEntry] {
    guard agent.features.slashCommands else { return [] }
    switch agent {
    case .claude: return capabilities.lists.commands ?? capabilities.lists.skills ?? []
    case .codex: return CodexSkillStore.shared.skills(for: folder).skills ?? []
    case .agy, .grok: return AgySkillStore.shared.skills(for: folder, agent: agent).skills ?? []
    }
  }

  /// Reads `agent`'s list for `folder`, once.
  func loadSlashCommands(of agent: AgentKind, in folder: URL) {
    guard runner == nil, agent.features.slashCommands else { return }
    switch agent {
    case .claude: capabilities.loadIfNeeded()
    case .codex: CodexSkillStore.shared.skills(for: folder).loadIfNeeded()
    case .agy, .grok: AgySkillStore.shared.skills(for: folder, agent: agent).loadIfNeeded()
    }
  }

  /// The first `/` typed in `session` reads its agent's list.
  func loadSlashCommands(for session: AgentSession) {
    // No probe of this Mac's `claude` lists a runner's folder.
    guard session.features.slashCommands, !session.isOnRunner else { return }
    switch session.agent {
    case .claude: capabilities.loadIfNeeded()
    case .codex: codexSkills(for: session).loadIfNeeded()
    case .agy, .grok: agySkills(for: session, agent: session.agent).loadIfNeeded()
    }
  }

  /// A skill from the inspector: sent at once when it takes nothing, otherwise put at the
  /// start of the composer with what it takes shown, the focus there.
  func run(_ skill: SkillEntry, in target: SkillTarget) {
    guard canRun(in: target) else { return }
    let agent = skillsAgent
    // The dots are Claude Code's: a Codex skill of the same name leaves its dot.
    if agent == .claude { capabilityMarks.skills.remove(skill.name) }
    let item: ProjectSession
    switch target {
    case .newSession:
      // Codex's and Antigravity's lists are the shown session's folder's: run there.
      item = newSession(agent: agent, folder: agent != .claude ? selected?.session.folder : nil)
    case .current:
      guard let selected else { return }
      item = selected
    }
    if skill.takesArguments {
      let text = "/\(skill.name) "
      // The skill the inspector put there before, or this one already, gives way: what was
      // typed after it is kept, under the new name.
      var rest = Substring(item.draft)
      if let prefill = item.prefill, rest.hasPrefix(prefill.text) {
        rest = rest.dropFirst(prefill.text.count)
      } else if rest.hasPrefix(text) {
        rest = rest.dropFirst(text.count)
      }
      item.draft = text + rest
      item.prefill = SkillPrefill(text: text, hint: skill.argumentHint)
      item.focusRequest += 1
    } else {
      takeOver(item)
      item.session.send("/\(skill.name)")
    }
  }

  /// `skill` in a new session in each of `folders`, opened right of the shown tab in their
  /// order, the first shown: named after the skill and the folder, in `mode` and under
  /// `account` when given, and sent the skill all at once or `limit` at a time.
  func runInSubfolders(
    _ skill: SkillEntry, folders: [URL], arguments: String, mode: PermissionMode?, limit: Int?,
    account: ClaudeAccount? = nil
  ) {
    // Before any row is made: each `send` below would be refused anyway, and a batch whose
    // sessions never start would wait for ever.
    guard offersFanOut, !folders.isEmpty, EntitlementMonitor.allowsWorkNow else { return }
    let agent = skillsAgent
    if agent == .claude { capabilityMarks.skills.remove(skill.name) }
    let id = UUID()
    // Each right of the one before, where a new session would open.
    let start = opensAt
    let items = folders.enumerated().map { index, folder in
      let item = newSession(
        agent: agent, folder: folder, account: account, select: false, at: start + index)
      item.session.rename(to: "/\(skill.name) · \(folder.lastPathComponent)")
      if let mode { item.session.setMode(mode) }
      item.session.fanOut = FanOutMark(batch: id, index: index)
      return item
    }
    if let first = items.first { select(first) }
    let arguments = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
    let batch = FanOutBatch(
      id: id, skillName: skill.name,
      prompt: arguments.isEmpty ? "/\(skill.name)" : "/\(skill.name) \(arguments)",
      agent: agent, limit: limit,
      plan: items.map { storedEntry(of: $0.session, state: .waiting) },
      queue: FanOut(ids: items.map(\.id), limit: limit))
    fanOuts.append(batch)
    send(batch.queue.start(), in: batch)
    fanOuts.removeAll { $0.queue.isDone }
  }

  /// The waiting sessions of `batch` are not sent; those running go on.
  func cancelFanOut(_ batch: FanOutBatch) {
    _ = batch.queue.cancel()
    fanOuts.removeAll { $0.queue.isDone }
  }

  /// How a row was clicked: plainly, with ⌘, or with ⇧.
  enum RowClick {
    case plain, toggle, extend
  }

  /// A click on a tab. Plain shows it, its composer taking the keys, and clears the marks; ⌘
  /// marks or unmarks it (the shown tab is marked with the first); ⇧ marks the tabs from the
  /// last clicked to it, in the tabs' order, passing over the preview. Neither ⌘ nor ⇧
  /// changes the tab shown, and on the preview, which is not the window's own to mark,
  /// neither does anything.
  func click(_ item: ProjectSession, _ kind: RowClick) {
    lastBroadcast = nil
    markedSummaries = []
    switch kind {
    case .plain:
      marked = []
      markAnchor = item.id
      showTab(item)
    case .toggle:
      // The preview is not one to mark, nor to start a range from.
      guard !item.isWatching else { return }
      // The shown row, if it is one of the window's own: a watched one can't be marked.
      if marked.isEmpty, let selected, !selected.isWatching, selected.id != item.id {
        marked = [selected.id]
      }
      if marked.remove(item.id) == nil { marked.insert(item.id) }
      markAnchor = item.id
    case .extend:
      // The window's own tabs: the preview is not one to mark.
      guard !item.isWatching else { return }
      let rows = matching(held).map(\.id)
      guard let end = rows.firstIndex(of: item.id) else { return }
      // The last clicked row, else the one shown when that one was removed since.
      let start =
        markAnchor.flatMap { rows.firstIndex(of: $0) }
        ?? selectedID.flatMap { rows.firstIndex(of: $0) } ?? end
      marked.formUnion(rows[min(start, end)...max(start, end)])
    }
  }

  func markAll() {
    lastBroadcast = nil
    markedSummaries = []
    marked = Set(matching(held).map(\.id))
  }

  /// Takes the marks off every row, tabs and summaries alike.
  func clearMarks() {
    lastBroadcast = nil
    marked = []
    markedSummaries = []
  }

  /// Whether a row is marked where it can be seen, of the window's own or of Ended or
  /// Archived.
  var hasMarks: Bool { !marked.isEmpty || !markedSummaryRows.isEmpty }

  /// The sidebar's sections of ended sessions, whose rows can be marked to archive or
  /// unarchive together.
  enum SummarySection {
    case ended, archived
  }

  /// The rows of `section` as the sidebar lists them; none while it is folded, where no row
  /// can be seen to be marked.
  func rows(of section: SummarySection) -> [SessionSummary] {
    switch section {
    case .ended: endedShown ? listedEnded(shownGroups) : []
    case .archived: archivedShown ? shownArchived : []
    }
  }

  /// Whether `summary`'s row in `section` shows as marked.
  func isMarked(_ summary: SessionSummary, in section: SummarySection) -> Bool {
    markedSection == section && markedSummaries.contains(summary.id)
  }

  /// A ⌘- or ⇧-click on a row of Ended or Archived, as on a tab (`click(_:_:)`) but never
  /// opening it: ⌘ marks or unmarks the row, the preview's row marked with the first when it
  /// is one of the same section; ⇧ marks the rows from the last clicked to this one. The
  /// marks stay in one section, and take those off the window's own rows, whose marks are
  /// where the composer sends. A plain click only clears the summaries' marks, the tabs'
  /// staying as an Elsewhere row's click leaves them: the caller opens the row.
  func click(_ summary: SessionSummary, in section: SummarySection, _ kind: RowClick) {
    if kind != .plain {
      lastBroadcast = nil
      marked = []
    }
    if markedSection != section {
      markedSummaries = []
      markedSection = section
      summaryAnchor = nil
    }
    let rows = rows(of: section).map(\.id)
    switch kind {
    case .plain:
      markedSummaries = []
      summaryAnchor = summary.id
    case .toggle:
      if markedSummaries.isEmpty, let shown = shownSummaryID, shown != summary.id,
        rows.contains(shown)
      {
        markedSummaries = [shown]
      }
      if markedSummaries.remove(summary.id) == nil { markedSummaries.insert(summary.id) }
      summaryAnchor = summary.id
    case .extend:
      guard let end = rows.firstIndex(of: summary.id) else { return }
      let start =
        summaryAnchor.flatMap { rows.firstIndex(of: $0) }
        ?? shownSummaryID.flatMap { rows.firstIndex(of: $0) } ?? end
      markedSummaries.formUnion(rows[min(start, end)...max(start, end)])
    }
  }

  /// The id of the summary the preview shows, when it shows one.
  private var shownSummaryID: SessionSummary.ID? {
    guard let selected, selected.isWatching, let id = selected.sessionID else { return nil }
    return rows(of: markedSection).first { $0.sessionID == id }?.id
  }

  /// The marked rows still listed, in the sidebar's order.
  var markedSummaryRows: [SessionSummary] {
    guard !markedSummaries.isEmpty else { return [] }
    return rows(of: markedSection).filter { markedSummaries.contains($0.id) }
  }

  /// Archives the marked rows of Ended, or unarchives those of Archived, and clears the
  /// marks. False when no row is marked.
  @discardableResult func archiveMarked() -> Bool {
    let rows = markedSummaryRows
    guard !rows.isEmpty else { return false }
    monitor.setArchived(rows, to: markedSection == .ended)
    markedSummaries = []
    summaryAnchor = nil
    return true
  }

  /// ⌘⌫ in the sidebar: archives the marked rows of Ended, else the row of Ended the preview
  /// shows. It only puts sessions away: with Archived's rows marked it does nothing, Unarchive
  /// being the menu's. When the preview's row goes, the preview moves to the next row of
  /// Ended left, else the one before, as Mail moves on from a deleted message, the keys
  /// staying in the list; with none left it closes. False when nothing was archived.
  @discardableResult func archiveFromKeyboard() -> Bool {
    let markedRows = markedSummaryRows
    guard markedRows.isEmpty || markedSection == .ended else { return false }
    let shown = selected.flatMap { $0.isWatching ? $0.sessionID : nil }
    let going =
      markedRows.isEmpty
      ? Array(rows(of: .ended).filter { $0.sessionID == shown }.prefix(1)) : markedRows
    guard !going.isEmpty else { return false }
    let gone = Set(going.map(\.id))
    // Ended whole, past the 20 listed: the row after the last listed slides into view.
    let all = shownGroups.ended
    let shownIndex = all.firstIndex { $0.sessionID == shown && gone.contains($0.id) }
    let next = shownIndex.flatMap { index in
      all[(index + 1)...].first { !gone.contains($0.id) }
        ?? all[..<index].last { !gone.contains($0.id) }
    }
    monitor.setArchived(going, to: true)
    markedSummaries = []
    summaryAnchor = nil
    if shownIndex != nil {
      if let next {
        openEnded(next, focusingComposer: false)
      } else if let preview = selected, preview.isWatching {
        remove(preview)
      }
    }
    return true
  }

  /// Archives every ended row, those past the first 20 too; while searching, those that match.
  func archiveAllEnded() { archiveEnded(shownGroups.ended) }

  /// The rows of `ended` whose last activity is more than `age` ago: what Ended's archive
  /// menu offers to put away, so a session resumed yesterday stays out of "older than a week".
  static func ended(
    _ ended: [SessionSummary], olderThan age: TimeInterval, now: Date = .now
  ) -> [SessionSummary] {
    ended.filter { now.timeIntervalSince($0.modified) > age }
  }

  /// Archives `rows` and drops them from the marked rows.
  func archiveEnded(_ rows: [SessionSummary]) {
    guard !rows.isEmpty else { return }
    monitor.setArchived(rows, to: true)
    if markedSection == .ended { markedSummaries.subtract(rows.map(\.id)) }
  }

  /// The marked rows still held, in the tabs' order.
  var markedSessions: [ProjectSession] { held.filter { marked.contains($0.id) } }

  /// How many marked rows are still held, counted without making the list.
  private var markedCount: Int { held.count { marked.contains($0.id) } }

  /// The composer sends to the marked rows rather than the shown one.
  var sendsToMarked: Bool { markedCount >= 2 }

  /// Whether a marked row could take the composer's prompt now, sent or queued.
  var canSendToMarked: Bool {
    held.contains { marked.contains($0.id) && ($0.session.canSend || $0.session.canQueue) }
  }

  /// The composer's chip: where the prompt goes, or what the last one there did.
  var broadcastLabel: String? {
    guard sendsToMarked else { return nil }
    guard let last = lastBroadcast else {
      return String(localized: "To \(markedCount) sessions")
    }
    let sent = String(localized: "Sent to \(last.sent)")
    return last.skipped == 0 ? sent : sent + " · " + String(localized: "\(last.skipped) skipped")
  }

  /// The prompt to each marked session: now where it could take one, queued in a turn that
  /// runs, skipped where it can't (open elsewhere, moving, starting, or a PDF its agent
  /// can't read). The marks stay.
  @discardableResult func broadcast(
    _ text: String, context: [EditorSelection], attachments: [Attachment],
    autoClose: Bool = false
  ) -> BroadcastResult {
    var result = BroadcastResult(sent: 0, skipped: 0)
    isBroadcasting = true
    defer { isBroadcasting = false }
    let hasPDF = attachments.contains { $0.kind == .pdf }
    for item in markedSessions {
      guard item.session.canSend || item.session.canQueue,
        !hasPDF || item.session.features.acceptsPDF
      else {
        result.skipped += 1
        continue
      }
      item.session.send(text, context: context, attachments: attachments)
      if autoClose, !item.session.isReadOnly { item.closesAfterTurn = true }
      result.sent += 1
    }
    lastBroadcast = result
    return result
  }

  /// Ends each marked session's process; the rows stay.
  func stopMarked() {
    for item in markedSessions { end(item) }
  }

  /// Close N Tabs, on the marked tabs: each closes as `closeTab` closes it, at work handed
  /// to the session host, except those that would ask first (`closeAsk(for:)`), which stay
  /// open and marked, as Close Other Tabs leaves them. The shown one among those closing
  /// gives way to the nearest tab left standing, right of it first as a closed tab's
  /// neighbour is, else left, picked before any closes: a tab on its way out is never shown,
  /// and never reads its transcript.
  func closeMarked() {
    let closing = markedSessions.filter { closeAsk(for: $0) == nil }
    let gone = Set(closing.map(\.id))
    if let selectedID, gone.contains(selectedID),
      let index = sessions.firstIndex(where: { $0.id == selectedID })
    {
      let right = sessions[(index + 1)...].first { !gone.contains($0.id) }
      let left = sessions[..<index].last { !gone.contains($0.id) }
      // Loaded as the first of them closes (`drop`).
      if let next = right ?? left { show(next) } else { self.selectedID = nil }
    }
    for item in closing { closeTab(item) }
  }

  /// `item` ended a turn or stopped: its slot goes to the next waiting session.
  private func fanOutFinished(_ item: ProjectSession) {
    for batch in fanOuts { send(batch.queue.finished(item.id), in: batch) }
    fanOuts.removeAll { $0.queue.isDone }
  }

  /// What `session` was started with, as a batch stores it.
  private func storedEntry(
    of session: AgentSession, state: FanOut<UUID>.State
  ) -> StoredFanOut.Entry {
    StoredFanOut.Entry(
      folder: session.folder.path(percentEncoded: false), name: session.name ?? "",
      accountDirectory: session.accountPick?.directory.path(percentEncoded: false),
      accountIsDefault: session.accountPick?.isDefault, mode: session.modePick, state: state,
      hostID: session.hostID)
  }

  private func storedFanOut(_ batch: FanOutBatch) -> StoredFanOut {
    let entries = zip(batch.queue.ids, batch.plan).map { id, planned in
      let state = batch.queue.state(of: id) ?? .finished
      // A row closed since keeps what it was started with.
      guard let session = sessions.first(where: { $0.id == id })?.session else {
        var entry = planned
        entry.state = state
        return entry
      }
      var entry = storedEntry(of: session, state: state)
      if entry.name.isEmpty { entry.name = planned.name }
      return entry
    }
    return StoredFanOut(
      batch: batch.id, skillName: batch.skillName, prompt: batch.prompt, limit: batch.limit,
      entries: entries, agent: batch.agent)
  }

  /// A session of `folder` that has been started before, which the window kept a row for.
  private func keptARow(in folder: String) -> Bool {
    sessions.contains {
      $0.session.resuming != nil && $0.session.folder.path(percentEncoded: false) == folder
    }
  }

  /// The batches stored with the window, carried on now that `adoptHeld` has brought back the
  /// rows the host held. An entry that was running takes its row, found by the host's id or
  /// else by the mark in the process's meta; when none came back its process is gone, so its
  /// slot goes to the next. A waiting entry becomes a new session in its folder, with its
  /// name, account and mode, sent when its turn comes. Entries done or cancelled only count.
  private func restoreFanOuts() {
    guard !isStopped else { return }
    let stored = storedFanOuts
    storedFanOuts = []
    for stored in stored {
      var ids: [UUID] = []
      var states: [UUID: FanOut<UUID>.State] = [:]
      var created: [(index: Int, entry: StoredFanOut.Entry)] = []
      for (index, entry) in stored.entries.enumerated() {
        var id = UUID()
        var state = entry.state
        var reused = false
        if state == .running {
          let mark = FanOutMark(batch: stored.batch, index: index)
          let row =
            sessions.first {
              $0.session.isHosted && entry.hostID != nil && $0.session.hostID == entry.hostID
            } ?? sessions.first { $0.session.isHosted && $0.session.fanOut == mark }
          if let row {
            id = row.id
            // A turn that ended while away is done; a pending permission is still its turn.
            // A row whose transcript holds no prompt never took the batch's: the quit came
            // while its spawn was unanswered, so the request was lost. It is sent again.
            if !row.session.isAtWork {
              let tookPrompt = row.session.status.firstPrompt != nil
              state = tookPrompt ? .finished : .waiting
              reused = state == .waiting
            }
          } else if entry.hostID == nil, !keptARow(in: entry.folder) {
            // Never reached a host and left no session behind: the prompt was lost with the
            // quit, and a new session in the folder takes it.
            state = .waiting
          } else {
            state = .finished
          }
        }
        ids.append(id)
        if state == .waiting && !reused {
          created.append((index, entry))
        } else {
          states[id] = state
        }
      }
      // Each right of the one before, where a new session would open.
      let start = opensAt
      for (offset, (index, entry)) in created.enumerated() {
        let account = entry.accountDirectory.map {
          ClaudeAccount(
            directory: URL(filePath: $0, directoryHint: .isDirectory),
            isDefault: entry.accountIsDefault ?? false)
        }
        let item = newSession(
          agent: stored.agent ?? .claude,
          folder: URL(filePath: entry.folder, directoryHint: .isDirectory),
          account: account, select: false, at: start + offset)
        item.session.rename(to: entry.name)
        if let mode = entry.mode { item.session.setMode(mode) }
        item.session.fanOut = FanOutMark(batch: stored.batch, index: index)
        ids[index] = item.id
        states[item.id] = .waiting
      }
      let batch = FanOutBatch(
        id: stored.batch, skillName: stored.skillName, prompt: stored.prompt,
        agent: stored.agent ?? .claude, limit: stored.limit, plan: stored.entries,
        queue: FanOut(ids: ids, limit: stored.limit, states: states))
      fanOuts.append(batch)
      // Slots the missing processes left go to the waiting ones.
      send(batch.queue.start(), in: batch)
    }
    fanOuts.removeAll { $0.queue.isDone }
  }

  /// Sends `batch`'s prompt to `ids`; one closed meanwhile passes its slot on. One that
  /// cannot take it (the licence gate, after a trial ended) waits again rather than counting
  /// as running for a turn that never started: Cancel can clear it, and `resumeFanOuts`
  /// sends it once work may be sent.
  private func send(_ ids: [UUID], in batch: FanOutBatch) {
    for id in ids {
      guard let item = sessions.first(where: { $0.id == id }) else {
        send(batch.queue.finished(id), in: batch)
        continue
      }
      guard item.session.canSend || item.session.canQueue else {
        batch.queue.refused(id)
        continue
      }
      item.session.send(batch.prompt)
    }
  }

  /// The batches' waiting sessions, sent into the slots free now: what a refusal left
  /// waiting goes once a trial starts or a key is entered (`EntitlementMonitor.apply()`).
  func resumeFanOuts() {
    guard EntitlementMonitor.allowsWorkNow else { return }
    for batch in fanOuts { send(batch.queue.start(), in: batch) }
    fanOuts.removeAll { $0.queue.isDone }
  }

  /// Hiding the inspector on its Skills tab: the new skills were seen.
  func clearSkillMarks() {
    capabilityMarks.skills.removeAll()
  }

  /// Hiding the inspector on its Connectors tab: the servers that went wrong were seen.
  func clearServerMarks() {
    capabilityMarks.servers.removeAll()
  }

  /// A server row was opened.
  func unmarkServer(_ name: String) {
    capabilityMarks.servers.remove(name)
  }

  /// The window's account may be another now: the lists follow it. Not a runner's window,
  /// whose folder this Mac's accounts list nothing of and no probe of this Mac's reads.
  func accountMayHaveChanged() {
    guard runner == nil else { return }
    let entry = CapabilityStore.shared.capabilities(
      for: folder, account: AccountStore.shared.windowAccount(for: folder))
    guard entry !== capabilities else { return }
    if let capabilityObserver { capabilities.stopObserving(capabilityObserver) }
    // The old account's probe is nobody's now, unless another window shows its lists.
    cancelProbeUnlessShared(capabilities)
    capabilities = entry
    capabilityMarks = CapabilityMarks()
    observeCapabilities()
    entry.loadIfNeeded()
  }

  /// A session's `initialize` lists the project's skills only from the project's own
  /// folder, under the account the lists are for: a worktree is another checkout. The lists
  /// are Claude Code's: a Codex session never speaks for them. Nor does a runner's, whose
  /// folder and account are the runner's, whatever their paths.
  func speaksForProject(_ session: AgentSession) -> Bool {
    !session.isOnRunner
      && ProjectPath.normalize(session.folder) == ProjectPath.normalize(folder)
      && session.agent == .claude
      && capabilities.accountKey.map { session.account?.key == $0 } == true
  }

  /// `handler` hears each change to a file either agent reads the project's skills from, as
  /// it comes (the lists themselves are read again once changes settle).
  func observeSkillFiles(_ handler: @escaping () -> Void) -> UUID {
    let id = UUID()
    skillFileObservers[id] = handler
    return id
  }

  func stopObservingSkillFiles(_ id: UUID) {
    skillFileObservers[id] = nil
  }

  private func tellSkillFileObservers() {
    for handler in skillFileObservers.values { handler() }
  }

  private func observeCapabilities() {
    capabilityObserver = capabilities.observe { [weak self] changes in
      self?.capabilityMarks.add(changes)
    }
  }

  private func capabilityFilesChanged() {
    tellSkillFileObservers()
    capabilityRefresh = settled(replacing: capabilityRefresh) {
      $0.capabilities.refreshIfLoaded()
    }
  }

  private func codexSkillFilesChanged() {
    tellSkillFileObservers()
    codexSkillRefresh = settled(replacing: codexSkillRefresh) {
      CodexSkillStore.shared.skills(for: $0.folder).refreshIfLoaded()
    }
  }

  /// `refresh` once file changes have settled for `capabilityDebounce`, in place of `waiting`.
  private func settled(
    replacing waiting: Task<Void, Never>?, _ refresh: @escaping (Project) -> Void
  ) -> Task<Void, Never> {
    waiting?.cancel()
    let delay = capabilityDebounce
    return Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled, let self else { return }
      refresh(self)
    }
  }

  /// The window is going: its probe too, unless another window shows the same lists.
  private func releaseCapabilities() {
    capabilityRefresh?.cancel()
    codexSkillRefresh?.cancel()
    if let capabilityObserver { capabilities.stopObserving(capabilityObserver) }
    capabilityObserver = nil
    cancelProbeUnlessShared(capabilities)
  }

  /// `entry`'s probe goes, unless another open window shows the same lists.
  private func cancelProbeUnlessShared(_ entry: Capabilities) {
    let shared = OpenSessions.shared.projects.values.contains {
      $0 !== self && $0.capabilities === entry
    }
    if !shared { entry.cancel() }
  }

  /// `target` opened right of the shown tab and shown, or the row already holding it, taken
  /// over unless `watching`. `readOnly` while another process has it open. Watched, it is the
  /// window's one preview tab: the preview it replaces goes as a removed row does, or stays
  /// as a tab of the window's own when something is typed or attached in it, which closing it
  /// would lose. The new preview takes the place of the one it replaces when that one was
  /// shown, so that going through the sidebar's rows leaves the tabs where they were.
  /// Not `showing` (an agent's, through the MCP server), the tab shown stays shown.
  @discardableResult func attach(
    _ target: ResumeTarget, watching: Bool = false, readOnly: Bool = false,
    focusingComposer: Bool = true, showing: Bool = true
  ) -> ProjectSession {
    if target.forks != true, let existing = session(withID: target.sessionID) {
      if !watching { takeOver(existing) }
      if showing { select(existing, focusingComposer: focusingComposer) }
      return existing
    }
    let session = AgentSession(
      folder: URL(filePath: target.cwd, directoryHint: .isDirectory), resuming: target)
    session.isReadOnly = readOnly
    if target.forks == true, let name = forkName(for: target) { session.rename(to: name) }
    let item = make(session)
    item.isWatching = watching
    item.dismissedAsk = dismissedElsewhere[target.sessionID]
    let index = watching ? replacePreview() ?? opensAt : opensAt
    sessions.insert(item, at: index)
    if showing {
      select(item, focusingComposer: focusingComposer)
    } else if selectedID == nil {
      selectedID = item.id
    }
    return item
  }

  /// Where a session opens: right of the shown tab, else after the last.
  private var opensAt: Int {
    selectedID.flatMap { id in sessions.firstIndex { $0.id == id } }.map { $0 + 1 }
      ?? sessions.count
  }

  /// The preview tab out of the way of a new one: taken over when closing it would lose a
  /// draft or attachments, else removed. Where it was when it was the tab shown, for the new
  /// one to take its place, rather than its neighbour shown and loaded for nothing.
  private func replacePreview() -> Int? {
    guard let preview = sessions.first(where: \.isWatching) else { return nil }
    if hasUnsent(preview) {
      takeOver(preview)
      return nil
    }
    let place = preview.id == selectedID ? sessions.firstIndex { $0.id == preview.id } : nil
    if place != nil { selectedID = nil }
    drop(preview) { $0.stop() }
    return place
  }

  /// Something typed or attached in `item` and not sent.
  func hasUnsent(_ item: ProjectSession) -> Bool {
    !item.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || !item.attachments.isEmpty
  }

  /// "Pineapple (fork #2)" for a copy of `target`: its title, numbered after every fork of
  /// it the folder lists, in the window's rows and on disk. Nil when it has no title yet.
  private func forkName(for target: ResumeTarget) -> String? {
    let listed = monitor.summaries(
      under: ProjectPath.normalize(folder))
    let original =
      session(withID: target.sessionID)?.knownTitle
      ?? listed.first { $0.sessionID == target.sessionID }
      .flatMap { $0.title ?? $0.lastPrompt.map { String($0.prefix(80)) } }
    guard let original else { return nil }
    return SessionTitle.forkName(
      of: original, among: sessions.compactMap(\.knownTitle) + listed.compactMap(\.title))
  }

  /// A watched row, the preview tab, becomes one of the window's own where it is: it was
  /// prompted, or attached.
  func takeOver(_ item: ProjectSession) {
    guard item.isWatching else { return }
    item.isWatching = false
  }

  /// The preview tab, or its row in the sidebar, double-clicked: kept as one of the window's
  /// own tabs, as a prompt sent there keeps it.
  func promote(_ item: ProjectSession) {
    takeOver(item)
  }

  /// Starts an idle session's process without sending a prompt yet: clicking "Not started"
  /// on a resumed session lets it initialize and report its skills before the first message.
  func start(_ item: ProjectSession) {
    let session = item.session
    guard session.phase == .idle, session.canSend else { return }
    takeOver(item)
    item.focusRequest += 1
    Task { await session.spawn() }
  }

  /// The window's tabs in order: its own rows and the preview. The strip lists these, and
  /// the window keeps its own rows in this order between launches.
  var tabs: [ProjectSession] { sessions }

  /// `id`'s tab dragged to `index` in the tabs, clamped to them. The tab shown stays shown.
  /// `index` is where the tab ends up, counted once it is out of its old place: moving the
  /// first of three tabs to the end is `2`, not `3`. A drop handler that is handed a
  /// destination counted before the removal, as SwiftUI's `onMove` is, takes one off it when
  /// the tab moves right.
  func moveTab(_ id: ProjectSession.ID, to index: Int) {
    guard let from = sessions.firstIndex(where: { $0.id == id }) else { return }
    let item = sessions.remove(at: from)
    sessions.insert(item, at: min(max(index, 0), sessions.count))
  }

  /// The tabs as Sort Tabs by Name leaves them: by title as Finder sorts names ("task 2"
  /// before "task 10", case and accents aside), the untitled ones last, tabs of one title in
  /// their order. Sorted once: a title the agent picks later moves nothing.
  var tabsSortedByName: [ProjectSession] {
    sessions.enumerated().sorted { lhs, rhs in
      switch (lhs.element.knownTitle, rhs.element.knownTitle) {
      case (let l?, let r?):
        let order = l.localizedStandardCompare(r)
        return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
      case (.some, nil): return true
      case (nil, .some): return false
      case (nil, nil): return lhs.offset < rhs.offset
      }
    }.map(\.element)
  }

  /// Whether Sort Tabs by Name would move any tab.
  var canSortTabsByName: Bool {
    sessions.count > 1 && tabsSortedByName.map(\.id) != sessions.map(\.id)
  }

  /// Sort Tabs by Name: the tabs reordered once, as dragging them would. The tab shown stays
  /// shown.
  func sortTabsByName() {
    guard canSortTabsByName else { return }
    sessions = tabsSortedByName
  }

  /// The tab shown once `item`'s closes: the one right of it, else the one left, else none.
  func neighbour(of item: ProjectSession) -> ProjectSession? {
    guard let index = sessions.firstIndex(where: { $0.id == item.id }) else { return nil }
    if index + 1 < sessions.count { return sessions[index + 1] }
    return index > 0 ? sessions[index - 1] : nil
  }

  /// A copy of a session open elsewhere, continued under a new id beside it. Its own
  /// transcript first: a fork still running its first process resumes its original. Taken
  /// during a turn, the copy ends before it (`midTurnForkPrompt`), made once the transcript
  /// is read: `item` is returned then, as when nothing is forked.
  @discardableResult func fork(_ item: ProjectSession) -> ProjectSession {
    if let prompt = midTurnForkPrompt(item) {
      Task { await fork(item, before: prompt) }
      return item
    }
    guard hasForkableTranscript(item),
      var target = item.session.savedTarget ?? item.session.resuming
    else { return item }
    target.forks = true
    return attach(target)
  }

  /// Forks `item` as it was before the turn its prompt `messageID` opened, with an empty
  /// composer. A fork not made (the prompt not in the file yet) is said in `item`'s
  /// conversation.
  @discardableResult func fork(_ item: ProjectSession, before messageID: String) async
    -> ProjectSession?
  {
    guard let forked = await forkIfAble(item, from: messageID, text: "", duringTurn: true) else {
      item.session.noteNotForked(afterRewind: false)
      return nil
    }
    return forked
  }

  /// Whether `item` has a transcript to copy, and a point to copy it to: the end of the last
  /// finished turn. With no turn running, the whole of it; during one, before the prompt
  /// that opened it, so that the copy never ends on a tool call with no result.
  func canFork(_ item: ProjectSession) -> Bool {
    hasForkableTranscript(item)
      && (!item.session.status.isRunning || midTurnForkPrompt(item) != nil)
  }

  /// During a turn, the prompt that opened it, which a fork taken now cuts before; nil with
  /// no turn running, or none to cut at: a turn no prompt Drakar saw opened, the first turn
  /// (nothing before it), or an agent whose fork can't resume at a message (Codex).
  func midTurnForkPrompt(_ item: ProjectSession) -> String? {
    let session = item.session
    guard session.status.isRunning, offersForkFrom(item),
      let prompt = session.turnOpeningPrompt,
      let first = session.transcript.entries.first(where: {
        if case .prompt = $0.kind { true } else { false }
      }), first.messageID != prompt
    else { return nil }
    return prompt
  }

  /// Whether `item`'s agent forks at all, so that a Fork control shows for it, disabled until
  /// `canFork`. Never a runner session's: its transcript is on the runner, and nothing forks
  /// there in v1 (remote sessions spec §4).
  func offersFork(_ item: ProjectSession) -> Bool {
    item.session.features.forks && !item.session.isOnRunner
  }

  /// Why `item`, offered a fork, can't be forked now, for the Fork control's tooltip; nil
  /// when it can.
  func forkRefusal(for item: ProjectSession) -> String? {
    if !hasForkableTranscript(item) {
      return String(localized: "Nothing to fork until the first turn ends")
    }
    if item.session.status.isRunning, midTurnForkPrompt(item) == nil {
      return String(localized: "Fork once this turn ends (⇧⌘D)")
    }
    return nil
  }

  private func hasForkableTranscript(_ item: ProjectSession) -> Bool {
    offersFork(item) && (item.session.resuming ?? item.session.savedTarget) != nil
  }

  var canForkSelected: Bool { selected.map(canFork) ?? false }

  /// Forks `item` from the prompt `messageID`, cut just before it, with `text` in the new
  /// session's composer. The resume point is read from its transcript off the main actor:
  /// after the message before the prompt, a fork resumed there; before the first prompt,
  /// a plain new session in the same folder with the session's mode and model picks, there
  /// being nothing to keep. Claude Code sessions only, and during a turn only from a prompt
  /// `canForkFrom` allows. A fork not made (a prompt not in the file, one `canForkFrom`
  /// refuses, before or after the read) is said in `item`'s conversation,
  /// `afterRewind` in the note of the rewind that came first.
  @discardableResult func fork(
    _ item: ProjectSession, from messageID: String, text: String, afterRewind: Bool = false
  ) async -> ProjectSession? {
    guard let forked = await forkIfAble(item, from: messageID, text: text) else {
      item.session.noteNotForked(afterRewind: afterRewind)
      return nil
    }
    return forked
  }

  /// Where a fork from a prompt resumes, read from the transcript off the main actor.
  /// Settable so that a test can start a turn while it reads.
  @ObservationIgnored var readResumePoint: (URL, String) async -> ResumePoint? = {
    file, messageID in
    await Task.detached {
      (try? Transcript.lines(contentsOf: file)).flatMap {
        Transcript.resumePoint(before: messageID, in: $0)
      }
    }.value
  }

  /// `duringTurn`: the composer's Fork, cutting before the prompt `messageID` that opened
  /// the running turn, with no prompt to keep.
  private func forkIfAble(
    _ item: ProjectSession, from messageID: String, text: String, duringTurn: Bool = false
  ) async -> ProjectSession? {
    let able = { self.canForkFrom(item, at: messageID) }
    guard able(), var target = item.session.savedTarget ?? item.session.resuming
    else { return nil }
    let point = await readResumePoint(target.transcriptFile, messageID)
    // A turn that started during the read may have opened after `messageID` (a fork cuts
    // before finished turns still) or at a prompt the menu didn't know of yet.
    guard able() else { return nil }
    let forked: ProjectSession
    switch point {
    case nil:
      return nil
    case .after(let message):
      target.forks = true
      target.resumeAt = message
      forked = attach(target)
    case .start:
      // Before the first turn there is nothing to copy: the composer's Fork, which keeps no
      // prompt, would make a blank session, no fork. A prompt's keeps its text, even mid-turn.
      if duringTurn { return nil }
      forked = newSession(agent: .claude, folder: item.session.folder, account: target.account)
      if let mode = item.session.modePick { forked.session.setMode(mode) }
      if let model = item.session.modelPick { forked.session.setModel(model) }
    }
    forked.draft = text
    return forked
  }

  /// Whether `item` can be forked from its prompt `messageID`: only Claude Code's, whose
  /// prompts carry the CLI's message uuids (a Codex prompt's is Drakar's own). During a
  /// turn, from the prompt that opened it or one before it, cut before only finished turns
  /// (`AgentSession.settledPrompts`); not from one taken during the turn.
  func canForkFrom(_ item: ProjectSession, at messageID: String) -> Bool {
    offersForkFrom(item)
      && (!item.session.status.isRunning || item.session.settledPrompts.contains(messageID))
  }

  /// Whether `item`'s agent and history allow forking from a prompt at all, so that its
  /// menu shows the fork, disabled on a prompt `canForkFrom` refuses.
  func offersForkFrom(_ item: ProjectSession) -> Bool {
    hasForkableTranscript(item) && item.session.agent == .claude
  }

  /// Whether `item` can take a name: not while another process has it, or its files move,
  /// nor on a runner with no process to ask (`AgentSession.canRename`).
  func canRename(_ item: ProjectSession) -> Bool { item.session.canRename }

  var canRenameSelected: Bool { selected.map(canRename) ?? false }

  func forkSelected() {
    if let selected, canFork(selected) { fork(selected) }
  }

  /// Whether Open Plan can ask the shown session for its plan: a Claude Code process Drakar
  /// drives, as its permission rules are read. Not a runner's, whose plan file is there and
  /// whose window has no editor.
  var canOpenPlanSelected: Bool {
    guard let session = selected?.session else { return false }
    return session.hasLiveRules && !session.isOnRunner
  }

  func openPlanSelected() async {
    if let selected { await openPlan(selected) }
  }

  /// `item`'s plan file in the side editor, asked of its process with `get_plan`. No plan
  /// yet, or no path to it, and no answer, are each said in its conversation; a file that
  /// will not read is the editor's problem, as for any file link.
  func openPlan(_ item: ProjectSession) async {
    let session = item.session
    guard session.hasLiveRules, !session.isOnRunner else { return }
    guard let reply = await session.readPlan() else {
      session.notePlanUnread()
      return
    }
    guard reply.exists, let path = reply.path else {
      session.noteNoPlan()
      return
    }
    workspace.open(URL(filePath: path))
  }

  /// Whether another app's process has `summary` open between turns, so that it can be
  /// ended for the session to move here. One in another Drakar window has no `live`.
  static func canMoveHere(_ summary: SessionSummary) -> Bool {
    guard let live = summary.live else { return false }
    return live.status != "busy"
  }

  /// Ends the process that has `summary` open and makes the session one of this window's
  /// rows, read-only until the registry says that process is gone (`liveChanged`). False
  /// when it was not ended: it started a turn, or is no longer the process listed.
  @discardableResult func moveHere(_ summary: SessionSummary) -> Bool {
    guard Self.canMoveHere(summary), let live = summary.live, let target = ResumeTarget(summary),
      LiveSession.end(live, account: summary.account)
    else { return false }
    attach(target, readOnly: true)
    return true
  }

  func select(_ item: ProjectSession, focusingComposer: Bool = true) {
    if focusesComposer != focusingComposer { focusesComposer = focusingComposer }
    show(item)
    load(item)
    Attention.shared.refresh()
  }

  /// `item` becomes the tab shown, and is read: `select`'s, and a closed tab's neighbour's,
  /// whose closing loads it and refreshes attention once the tab is gone.
  private func show(_ item: ProjectSession) {
    if selectedID != item.id {
      // Ended by the deck once it has the session drawn; a switch it never got to is over.
      if let pending = pendingSwitch { TabSignposts.switchSuperseded(pending.state) }
      pendingSwitch = (item.id, TabSignposts.switchBegan(to: item.id))
    }
    selectedID = item.id
    item.isUnread = false
  }

  /// Whether the sidebar's Open group, the sessions this window holds, is expanded.
  var showsHeld = true
  /// Whether the sidebar's Ended group is expanded, and lists all its rows rather than the
  /// newest 20.
  var showsEnded = false
  var showsAllEnded = false
  var showsArchived = false

  var archivedEnded: [SessionSummary] { archivedEnded(in: groups) }

  private func archivedEnded(in groups: ProjectGroups) -> [SessionSummary] {
    let archived = monitor.archived
    return groups.ended.filter { archived.contains($0.archiveKey) }
  }

  /// Ended's rows as the sidebar lists them, expanded or not: all of them while searching.
  func listedEnded(_ groups: ProjectGroups) -> [SessionSummary] {
    showsAllEnded || isSearchingSessions ? groups.ended : Array(groups.ended.prefix(20))
  }

  // MARK: Search

  /// What the Sessions pane's search field holds; empty lists every row. Kept while the
  /// window is open, not between launches.
  var sessionSearch = ""
  /// Whether the Sessions pane shows its search field.
  var showsSessionSearch = false

  /// Whether the search narrows the list. Open, Ended and Archived then show expanded, Ended
  /// past its newest 20: a match folded away would read as none.
  var isSearchingSessions: Bool { !SessionFilter(sessionSearch).isEmpty }

  /// Whether each section's rows can be seen, folded by the person or opened by a search.
  var heldShown: Bool { showsHeld || isSearchingSessions }
  var endedShown: Bool { showsEnded || isSearchingSessions }
  var archivedShown: Bool { showsArchived || isSearchingSessions }

  /// The window's own rows the sidebar shows: `listedHeld` that match the search.
  var shownHeld: [ProjectSession] { matching(listedHeld) }

  /// `listedGroups` as the sidebar shows them, Elsewhere and Ended narrowed by the search.
  /// What else reads Elsewhere (the next session wanting the person, the Branches pane)
  /// takes `listedGroups`, which the search leaves whole.
  var shownGroups: ProjectGroups { shown(listed(groups)) }

  private func shown(_ listed: ProjectGroups) -> ProjectGroups {
    var groups = listed
    let filter = SessionFilter(sessionSearch)
    guard !filter.isEmpty else { return groups }
    groups.elsewhere = groups.elsewhere.filter { matches($0, filter) }
    groups.ended = groups.ended.filter { matches($0, filter) }
    return groups
  }

  /// `archivedEnded` that match the search.
  var shownArchived: [SessionSummary] { shown(archived: archivedEnded) }

  private func shown(archived: [SessionSummary]) -> [SessionSummary] {
    let filter = SessionFilter(sessionSearch)
    guard !filter.isEmpty else { return archived }
    return archived.filter { matches($0, filter) }
  }

  /// What the Sessions pane shows, from one reading of `groups`: its header and each of its
  /// sections asking `groups` again had it sort and filter every row several times a redraw.
  struct SidebarLists {
    /// `shownGroups`.
    var groups: ProjectGroups
    /// `shownArchived`.
    var archived: [SessionSummary]
    /// `waitingCount`.
    var waiting: Int
  }

  var sidebarLists: SidebarLists {
    let groups = groups
    return SidebarLists(
      groups: shown(listed(groups)), archived: shown(archived: archivedEnded(in: groups)),
      waiting: waitingCount(elsewhere: groups.elsewhere))
  }

  /// Asked for the search field to take the keys, from the pane's button or Find Session.
  private(set) var sessionSearchRequests = 0

  /// Shows the search field, the keys in it.
  func beginSessionSearch() {
    showsSessionSearch = true
    sessionSearchRequests += 1
  }

  /// Hides the search field and lists every row again.
  func endSessionSearch() {
    sessionSearch = ""
    showsSessionSearch = false
  }

  /// `items` whose row matches the search.
  private func matching(_ items: [ProjectSession]) -> [ProjectSession] {
    let filter = SessionFilter(sessionSearch)
    guard !filter.isEmpty else { return items }
    return items.filter { item in
      filter.matches(
        [
          item.displayTitle, item.session.title, item.session.status.firstPrompt,
          item.preview?.title, item.preview?.lastPrompt,
          subfolder(of: item.session.folder.path(percentEncoded: false)),
        ], sessionID: item.sessionID)
    }
  }

  private func matches(_ summary: SessionSummary, _ filter: SessionFilter) -> Bool {
    filter.matches(
      [summary.title, summary.lastPrompt, summary.cwd.flatMap(subfolder(of:))],
      sessionID: summary.sessionID)
  }

  /// The project's subfolder `path` is in, when not the project's own: the folder name of
  /// the project itself would match every row.
  private func subfolder(of path: String) -> String? {
    ProjectPath.child(of: path, below: folder.path(percentEncoded: false))
  }

  /// Whether the selected row is watching `summary` here, so the list shows it selected.
  func isWatched(_ summary: SessionSummary) -> Bool {
    guard let item = session(withID: summary.sessionID), item.isWatching else { return false }
    return item.id == selectedID
  }

  /// An ended session, watched here. Not `showing` (an agent's, through the MCP server), it
  /// opens as one of the window's own tabs and the tab shown stays: a preview would take the
  /// place of the one the person may be looking at. Its row; nil when the summary names no
  /// folder to resume it in.
  @discardableResult func openEnded(
    _ summary: SessionSummary, focusingComposer: Bool = true, showing: Bool = true
  ) -> ProjectSession? {
    guard let target = ResumeTarget(summary) else { return nil }
    let item = attach(
      target, watching: showing, focusingComposer: focusingComposer, showing: showing)
    item.preview = summary
    return item
  }

  /// The sidebar's ↑ and ↓: the row `offset` rows from the selected one (else the first row),
  /// in the sidebar's order — This Window as sorted, Elsewhere as sorted, then Ended while
  /// expanded, all narrowed by the search — opened as a click opens it, with the keys kept in the list. A held row shows
  /// its tab; Elsewhere and Ended land in the preview, which the next one replaces (a tab
  /// closed at work is taken back as a tab). Not a row another Drakar window holds as a tab:
  /// opened, it brings that window forward and leaves the selection where it was. Stops at
  /// the ends: false when there is no row to go to.
  @discardableResult func stepSidebar(_ offset: Int) -> Bool {
    enum Row {
      case held(ProjectSession)
      case elsewhere(SessionSummary)
      case ended(SessionSummary)
    }
    let groups = shownGroups
    let elsewhere = groups.elsewhere.filter { OpenSessions.shared.locate($0.sessionID) == nil }
    let rows =
      (heldShown ? shownHeld.map(Row.held) : [])
      + elsewhere.map(Row.elsewhere)
      + (endedShown ? listedEnded(groups).map(Row.ended) : [])
      + (archivedShown ? shownArchived.map(Row.ended) : [])
    guard !rows.isEmpty else { return false }
    let selected = self.selected
    let current = rows.firstIndex { row in
      switch row {
      case .held(let item):
        selected?.isWatching == false && selected?.id == item.id
      case .elsewhere(let summary), .ended(let summary):
        selected?.isWatching == true && selected?.sessionID == summary.sessionID
      }
    }
    let index: Int
    if let current {
      index = current + offset
      guard rows.indices.contains(index) else { return false }
    } else {
      index = 0
    }
    switch rows[index] {
    case .held(let item):
      showTab(item, focusingComposer: false)
    case .elsewhere(let summary):
      openElsewhere(summary, focusingComposer: false)
    case .ended(let summary):
      openEnded(summary, focusingComposer: false)
    }
    return true
  }

  /// Shows the tab `offset` tabs from the selected one, in the tabs' order, as a click shows
  /// it. Only the tabs: the sessions listed elsewhere and Ended's are the sidebar's to open,
  /// and Next Session Needing You still reaches one elsewhere that wants the person.
  /// `wrapping` goes round the ends (Previous and Next Session), else stops at them (the
  /// arrow keys, which keep the keys). False when there is no tab.
  @discardableResult func step(
    _ offset: Int, wrapping: Bool, focusingComposer: Bool = true
  ) -> Bool {
    let tabs = tabs
    guard !tabs.isEmpty else { return false }
    let current = tabs.firstIndex { $0.id == selectedID }
    let index =
      switch (current, wrapping) {
      case (nil, _): offset < 0 && wrapping ? tabs.count - 1 : 0
      case (let current?, true): ((current + offset) % tabs.count + tabs.count) % tabs.count
      case (let current?, false): min(max(current + offset, 0), tabs.count - 1)
      }
    showTab(tabs[index], focusingComposer: focusingComposer)
    return true
  }

  /// ⌘1–⌘8: the tab at `index` in the tabs' order, shown as a click shows it; 8 (⌘9) is the
  /// last, however many there are. Past the tabs, nothing changes.
  func selectTab(at index: Int) {
    let tabs = tabs
    guard let item = index == 8 ? tabs.last : tabs.indices.contains(index) ? tabs[index] : nil
    else { return }
    showTab(item)
  }

  /// `item` shown as a click on its tab shows it, its composer taking the keys unless
  /// `focusingComposer` is false. Another tab's composer is the deck's to focus once the
  /// session is in the window (`SessionDeck`), which every switch goes through; the tab
  /// shown already keeps its composer, which only focuses itself on appearing, so it is asked
  /// here. Once either way.
  func showTab(_ item: ProjectSession, focusingComposer: Bool = true) {
    let isShown = item.id == selectedID
    select(item, focusingComposer: focusingComposer)
    if focusingComposer, isShown { item.focusRequest += 1 }
  }

  /// A row Next Session Needing You can go to: one of the window's own, or a session listed
  /// elsewhere.
  enum Stop {
    case row(ProjectSession)
    case elsewhere(SessionSummary)

    var item: ProjectSession? {
      if case .row(let item) = self { item } else { nil }
    }
  }

  /// A row Next Session Needing You weighs: how much it wants the person, whether it is
  /// unread, and whether it is the window's shown tab.
  struct AttentionRow {
    let stop: Stop
    let level: Urgency?
    let isUnread: Bool
    let isSelected: Bool

    /// The session it is, to meet it once when two windows list it.
    var sessionID: String? {
      switch stop {
      case .row(let item): item.sessionID
      case .elsewhere(let summary): summary.sessionID
      }
    }
  }

  /// The window's tabs in their order, the preview among them, then those listed elsewhere
  /// as the sidebar sorts them unless `ownRowsOnly`. A preview watching a session elsewhere
  /// wants what that session does.
  func attentionRows(ownRowsOnly: Bool) -> [AttentionRow] {
    let elsewhere = ownRowsOnly ? [] : listedGroups.elsewhere.filter { $0.live != nil }
    let tabbed = Set(tabs.compactMap(\.sessionID))
    var rows: [AttentionRow] = tabs.map { item in
      let watched =
        item.isWatching ? elsewhere.first { $0.sessionID == item.sessionID } : nil
      let level = item.urgency ?? watched.flatMap { urgency(of: $0) }
      return AttentionRow(
        stop: .row(item), level: level, isUnread: item.isUnread, isSelected: item.id == selectedID)
    }
    for summary in elsewhere where !tabbed.contains(summary.sessionID) {
      rows.append(
        AttentionRow(
          stop: .elsewhere(summary), level: urgency(of: summary), isUnread: false,
          isSelected: false))
    }
    return rows
  }

  /// The first of `ring` at the most urgent level that counts, else the first unread.
  static func first<Row>(in ring: [Row], _ row: (Row) -> AttentionRow) -> Row? {
    for level in Urgency.allCases.reversed() where AttentionChoice.isOn(level, .counts) {
      if let found = ring.first(where: { row($0).level == level }) { return found }
    }
    return ring.first { row($0).isUnread }
  }

  /// The next tab after the selected one that wants the person (`attentionRows`): the most
  /// urgent level that counts first, then unread, wrapping. Never the selected tab.
  func nextNeedingAttention(ownRowsOnly: Bool = false) -> Stop? {
    let rows = attentionRows(ownRowsOnly: ownRowsOnly)
    let start = rows.firstIndex { $0.isSelected } ?? -1
    return Self.first(in: Array(rows[(start + 1)...] + rows[..<max(start, 0)]), \.self)?.stop
  }

  /// A stop in one of the project windows.
  struct Destination {
    let project: Project
    let stop: Stop

    /// Shown as a click on it shows it, its window brought forward when it is not the key one.
    func show() {
      project.show(stop)
      if let window = project.workspace.window, !window.isKeyWindow {
        window.makeKeyAndOrderFront(nil)
      }
    }
  }

  /// Every project window's rows as one ring, starting after this window's shown tab: the
  /// rest of this window's, then the other windows' in their order (`OpenSessions.ordered`)
  /// from the one after this, wrapping, then this window's before the shown tab, which is
  /// never in it. A session two windows list is met once, in the first.
  func attentionRing(ownRowsOnly: Bool) -> [(project: Project, row: AttentionRow)] {
    let mine = attentionRows(ownRowsOnly: ownRowsOnly)
    let start = mine.firstIndex { $0.isSelected } ?? -1
    let projects = OpenSessions.shared.ordered
    let others: [Project] =
      if let index = projects.firstIndex(where: { $0 === self }) {
        Array(projects[(index + 1)...] + projects[..<index])
      } else {
        projects
      }
    var ring = mine[(start + 1)...].map { (project: self, row: $0) }
    for other in others {
      ring += other.attentionRows(ownRowsOnly: ownRowsOnly).map { (project: other, row: $0) }
    }
    ring += mine[..<max(start, 0)].map { (project: self, row: $0) }
    var seen: Set<String> = []
    return ring.filter { entry in
      guard let id = entry.row.sessionID else { return true }
      return seen.insert(id).inserted
    }
  }

  /// Next Session Needing You across every project window: the most urgent level that counts
  /// first, wherever it is, then unread, in `attentionRing`'s order.
  func nextNeedingAttentionInAnyProject(ownRowsOnly: Bool = false) -> Destination? {
    Self.first(in: attentionRing(ownRowsOnly: ownRowsOnly), \.row).map {
      Destination(project: $0.project, stop: $0.row.stop)
    }
  }

  /// The sessions besides the shown one, in any project window, at a level that counts.
  var waitingInAnyProject: Int { attentionInAnyProject().waiting }

  /// What the toolbar and the Session menu show of `attentionInAnyProject`, kept and read
  /// again after changes rather than walked in their bodies on every line an agent writes.
  @ObservationIgnored private(set) lazy var anyProjectAttention = AnyProjectAttention(
    project: self)

  /// `nextNeedingAttentionInAnyProject` and `waitingInAnyProject` from one reading of every
  /// window, for `anyProjectAttention`.
  func attentionInAnyProject() -> (next: Destination?, waiting: Int) {
    let ring = attentionRing(ownRowsOnly: false)
    let counts = { AttentionChoice.isOn($0, .counts) }
    let next = Self.first(in: ring, \.row).map {
      Destination(project: $0.project, stop: $0.row.stop)
    }
    return (next, ring.count { $0.row.level.map(counts) ?? false })
  }

  /// The shown session was answered: unless After Replying stays, the next of the own rows
  /// that wants the person is shown, of this window's or of any project window's, once what
  /// sent the reply has done (a composer still clears its draft). Not while the session
  /// still wants something, nor for a prompt sent to the marked rows, which the person is
  /// working through together; an answer or a Dismiss on the shown row moves on with rows
  /// marked too.
  private func replied(_ item: ProjectSession) {
    guard afterReply != .stays, item.id == selectedID, !isBroadcasting, !isWritingForAgent
    else { return }
    Task { [weak self] in
      guard let self, self.selectedID == item.id, item.urgency == nil else { return }
      // Never the shown one: the deck gives its composer the keys.
      switch self.afterReply {
      case .stays: return
      case .nextInWindow:
        if let next = self.nextNeedingAttention(ownRowsOnly: true) { self.show(next) }
      case .nextInAnyProject:
        self.nextNeedingAttentionInAnyProject(ownRowsOnly: true)?.show()
      }
    }
  }

  func show(_ stop: Stop) {
    switch stop {
    case .row(let item): select(item)
    case .elsewhere(let summary): openElsewhere(summary)
    }
  }

  /// Quiets the row's question or offer until it asks another.
  func dismissAsk(_ item: ProjectSession) {
    item.dismissAsk()
    Attention.shared.refresh()
    replied(item)
  }

  /// Takes back what the session host holds for the window (`adoptHeld`), in the background.
  /// Meanwhile the rows the window kept for its sessions send nothing (`waitsForHost`), so that
  /// none starts its session's process again beside the one the host runs; what is typed in
  /// them stays in the composer, and goes with the row that takes their place.
  @discardableResult func takeBackHeld() -> Task<Void, Never> {
    let waiting = sessions.filter { $0.session.resuming != nil && !$0.session.isProcessRunning }
    for item in waiting { item.session.waitsForHost = true }
    let host = sessionHost
    return Task {
      // A runner's out of reach is no runner holding nothing: taken back once it is reached.
      let listed = host?.isRunner == true ? await host?.listed() : await host?.heldIfRunning()
      let held = listed ?? []
      // The window closed meanwhile: no row is made and nothing is sent, and the batches
      // stay as stored for the next launch.
      let olderHosts = await host?.heldByOlderHosts() ?? []
      guard !isStopped else { return }
      if host?.isRunner == true, listed == nil { takeBackMissed = true }
      await adoptHeld(held, olderHosts: olderHosts)
      restoreFanOuts()
      for item in waiting { item.session.waitsForHost = false }
    }
  }

  /// The processes the session host holds for this window (spec §3 Relaunch, §4): those no
  /// app has come back as rows, live; those another app holds, and all an older host holds
  /// (`olderHosts`), as read-only rows, until that app lets them go. The row the window kept
  /// for the same session gives way to one, as does the blank row a window opens with when
  /// it has nothing else. A window that closes meanwhile takes back nothing more, and leaves
  /// the rest to the next launch.
  ///
  /// Only what the window may take is taken (`SessionMeta.mayBeTaken`, remote sessions spec
  /// §5): on the runner's own Drakar, a process a Mac owns is shown read-only, free or not;
  /// a runner's window takes what this Mac owns, and shows nothing of the rest, which it has
  /// no transcript of (Home lists it). A runner's window hears every `released`, for a
  /// process brought back to this Mac is one it shows nothing of; not a new connection, for
  /// what it finds free then may be a row closed here, which only Home opens again, unless its
  /// take-back never reached the runner (`takeBackOnceReached`).
  ///
  /// A process whose tab was closed at work (`SessionMeta.closedAtWork`) is taken back by no
  /// window on its own, free or another app's; only `reopen(_:among:)` takes it
  /// (`includingClosed`).
  func adoptHeld(
    _ held: [HeldProcess], olderHosts: [HeldProcess] = [], includingClosed: Bool = false
  ) async {
    let own = ProjectPath.normalize(folder.path(percentEncoded: false))
    let ours = { (process: HeldProcess) -> Bool in
      guard !self.adopting.contains(process.id),
        self.sessionHost?.ended.contains(process.id) != true,
        !self.sessions.contains(where: { $0.session.hostID == process.id }),
        let meta = try? JSONDecoder().decode(SessionMeta.self, from: process.meta),
        ProjectPath.normalize(meta.windowFolder) == own
      else { return false }
      guard includingClosed || meta.closedAtWork != true else {
        // Passed over, and listed under Elsewhere instead, while no app holds it.
        if process.attachedApp == nil, let id = meta.sessionID {
          self.closedAtWork[id] = process.id
        }
        return false
      }
      return true
    }
    // Another window of this app's is not another app.
    let isHeldHere = { (process: HeldProcess) in
      OpenSessions.shared.projects.values.contains { project in
        project.sessions.contains { $0.session.hostID == process.id }
      }
    }
    let onRunner = sessionHost?.isRunner == true
    let free = held.filter { $0.attachedApp == nil && ours($0) && mayTake($0) }
    // Another app's, or free but a Mac's.
    let notOurs = held.filter { process in
      process.attachedApp == nil ? !mayTake(process) : !isHeldHere(process)
    }
    let elsewhere =
      onRunner ? [] : (notOurs + olderHosts).filter { ours($0) && !isShownReadOnly($0.id) }
    let ids = (free + elsewhere).map(\.id)
    adopting.formUnion(ids)
    for process in free {
      await takeBack(process)
      adopting.remove(process.id)
      if isStopped { return }
    }
    for process in elsewhere {
      let session = await AgentSession(heldElsewhere: process, accounts: accounts)
      adopting.remove(process.id)
      guard let session else { continue }
      if isStopped { return session.stop() }
      adopt(session)
    }
    let watched = Set(held.map(\.id)).intersection(elsewhere.map(\.id))
    guard !watched.isEmpty || onRunner || !closedAtWork.isEmpty, !isStopped else { return }
    shownHeldElsewhere.formUnion(watched)
    watchReleases()
    // Let go of while its row was being made: no `released` says so again.
    if !watched.isEmpty { await settleShown() }
  }

  /// Hears what the host lets go of and each new connection, for as long as the window is.
  private func watchReleases() {
    sessionHost?.watchReleases(
      for: self, takes: { [weak self] id in self?.released(id) ?? false },
      connected: { [weak self] in
        Task {
          await self?.settleShown()
          await self?.takeBackOnceReached()
          await self?.settleClosed()
        }
      })
  }

  /// The tabs closed at work whose processes the host no longer holds, or has ended, leave
  /// Elsewhere: on a new connection, which no `released` sent while there was none reached.
  private func settleClosed() async {
    guard !closedAtWork.isEmpty, let held = await sessionHost?.listed() else { return }
    let running = Set(held.filter(\.running).map(\.id))
    closedAtWork = closedAtWork.filter { running.contains($0.value) }
  }

  /// Whether the window may attach to `process` on its own, at a launch or on `released`.
  private func mayTake(_ process: HeldProcess) -> Bool {
    guard let meta = try? JSONDecoder().decode(SessionMeta.self, from: process.meta) else {
      return false
    }
    return meta.mayBeTaken(by: ThisMac.name, onRunner: sessionHost?.isRunner == true)
  }

  /// Another app let go of a process one of the window's rows shows read-only (`released`):
  /// the row takes it back, or the session if the process is gone. False when none shows
  /// it, or it is being taken back already, so that of the windows told, one attaches, once.
  private func released(_ id: String) -> Bool {
    // A tab closed at work whose process ended and was forgotten: no longer elsewhere.
    if closedAtWork.values.contains(id) { closedAtWork = closedAtWork.filter { $0.value != id } }
    // A runner's window shows no process it does not hold, so cannot tell at once whether
    // the one let go is its own, brought back to this Mac: it asks, and lets the other
    // windows ask too.
    if sessionHost?.isRunner == true {
      guard !closedHere.contains(id) else { return false }
      Task {
        guard !isStopped, let held = await sessionHost?.listed() else { return }
        await adoptHeld(held.filter { $0.id == id })
      }
      return false
    }
    guard isShownReadOnly(id), !adopting.contains(id) else { return false }
    Task {
      guard let held = await sessionHost?.listed() else { return }
      await settle(id, among: held)
    }
    return true
  }

  /// The take-back a runner window missed (`takeBackMissed`), once a listing comes: what this
  /// Mac owns there and no app holds becomes the window's rows, as at a launch, but for the
  /// rows closed here meanwhile, which only Home opens again. Once.
  private func takeBackOnceReached() async {
    guard takeBackMissed, !isStopped, let held = await sessionHost?.listed() else { return }
    // Another connection's got there first.
    guard takeBackMissed, !isStopped else { return }
    takeBackMissed = false
    await adoptHeld(held.filter { !closedHere.contains($0.id) })
  }

  /// What the host holds now, for each row showing one of its processes read-only: on a new
  /// connection, which no `released` sent while there was none reached.
  private func settleShown() async {
    shownHeldElsewhere = shownHeldElsewhere.filter(isShownReadOnly)
    guard !shownHeldElsewhere.isEmpty, let held = await sessionHost?.listed() else { return }
    for id in shownHeldElsewhere { await settle(id, among: held) }
  }

  /// The row showing `id` read-only takes its process back once no app holds it, or becomes
  /// the session to resume here once the host no longer has it, as a session whose process
  /// elsewhere went away does; unless the row is being taken back already.
  private func settle(_ id: String, among held: [HeldProcess]) async {
    guard !isStopped, isShownReadOnly(id), !adopting.contains(id) else { return }
    if let process = held.first(where: { $0.id == id }) {
      // Held by another app still, or free but a Mac's: left to it, and shown on.
      guard process.attachedApp == nil, mayTake(process) else { return }
      adopting.insert(id)
      defer { adopting.remove(id) }
      await takeBack(process)
    } else if let shown = sessions.first(where: { $0.session.heldElsewhere == id })?.session {
      let session = AgentSession(
        folder: shown.folder, resuming: shown.resuming, agent: shown.agent,
        account: shown.accountPick)
      adopt(session, replacing: id)
      await session.loadHistory()
    }
  }

  /// A process of the window's that Home opened again: taken back if the window may take it,
  /// though its row was closed here, and shown. One whose tab was closed at work loses the
  /// mark, and its end with its turn, once taken back.
  ///
  /// It stays listed as closed at work until it is a tab again, and an open meanwhile (the
  /// second click of a double-click) is this one's: so it never falls through to a preview
  /// beside the tab coming back. Not `showing` (an agent's, through the MCP server), the tab
  /// shown stays shown.
  func reopen(_ hostID: String, among held: [HeldProcess], showing: Bool = true) async {
    guard reopening.insert(hostID).inserted else { return }
    defer { reopening.remove(hostID) }
    closedHere.remove(hostID)
    let process = held.filter { $0.id == hostID }
    let closed = process.contains {
      (try? JSONDecoder().decode(SessionMeta.self, from: $0.meta))?.closedAtWork == true
    }
    await adoptHeld(process, includingClosed: true)
    closedAtWork = closedAtWork.filter { $0.value != hostID }
    guard let item = sessions.first(where: { $0.session.hostID == hostID }) else { return }
    if closed { item.session.reopenedAfterClose() }
    if showing { select(item) }
  }

  private func isShownReadOnly(_ hostID: String) -> Bool {
    sessions.contains { $0.session.heldElsewhere == hostID }
  }

  /// `process` attached and replayed, live, in place of its row. A row showing it read-only
  /// stays as it was should the host refuse: another app took it first. A window that closed
  /// during the replay stops it as it stopped its rows: no process stays attached to this app
  /// with no row to show it. The session, once it has a row.
  ///
  /// On a runner, the runner's own Drakar may take the process over between the listing and
  /// the attach: the host refuses it then, and the row would stay out of reach of a session
  /// no longer this Mac's. Listed again, one this Mac no longer owns closes its tab with the
  /// notice a reconnect gives (`takenOver`).
  @discardableResult private func takeBack(_ process: HeldProcess) async -> AgentSession? {
    guard let session = await reattached(process) else { return nil }
    if session.isOutOfReach, isShownReadOnly(process.id) { return nil }
    var takenOver = false
    if session.isOutOfReach, session.refusedAsHeldElsewhere, let host = sessionHost,
      host.isRunner, case .notOwned = await host.ownership(of: process.id)
    {
      takenOver = true
    }
    guard !isStopped else {
      session.stop()
      return nil
    }
    adopt(session, replacing: process.id)
    if takenOver, let item = sessions.first(where: { $0.session === session }) {
      self.takenOver(item)
      return nil
    }
    return session
  }

  /// `process` attached and replayed, out of reach if the host refused it, and no row's yet.
  /// Nil with no host, a meta this app cannot read, or a window closed meanwhile, which
  /// stops it.
  private func reattached(_ process: HeldProcess) async -> AgentSession? {
    // Asked each time: a replay before this one may have cost the connection.
    guard let host = sessionHost, let client = await host.client(), !isStopped,
      let session = await AgentSession(
        reattaching: process, client: client, throughRunner: host.isRunner, accounts: accounts)
    else { return nil }
    if isStopped {
      session.stop()
      return nil
    }
    return session
  }

  // MARK: - The handoff (remote sessions spec §5)

  /// Open on the Runner, for a runner's session this Mac holds: it is the runner's own
  /// Drakar's from now on, which attaches on `released` if it shows it, or at its next
  /// launch. Its row closes here, and the window with its last row.
  func openOnRunner(_ item: ProjectSession) {
    guard canOpenOnRunner(item) else { return }
    item.session.handOver(to: nil)
    remove(item)
    if sessions.isEmpty { workspace.window?.close() }
  }

  func canOpenOnRunner(_ item: ProjectSession) -> Bool {
    runner != nil && item.session.isOnRunner && item.session.canHandOver
  }

  /// Bring Back, on the runner's own Drakar: the session goes back to the Mac that started
  /// it, whose Drakar attaches on `released`. Shown read-only here from then on, as every
  /// session a Mac owns is.
  func bringBack(_ item: ProjectSession) {
    guard let origin = bringBackDestination(item), let id = item.session.hostID else { return }
    item.session.handOver(to: origin)
    remove(item)
    Task {
      guard let held = await sessionHost?.listed() else { return }
      await adoptHeld(held.filter { $0.id == id })
    }
  }

  /// The Mac Bring Back sends `item` to: the one that started it on this runner. Nil when it
  /// was started here, or this window reaches its host as a runner.
  func bringBackDestination(_ item: ProjectSession) -> String? {
    guard runner == nil, sessionHost?.isRunner == false, item.session.canHandOver else {
      return nil
    }
    return item.session.origin
  }

  /// Take Over Here, on the runner's own Drakar, for a row showing read-only a session a Mac
  /// owns: taken while that Mac does not hold it, and this Mac's from then on, so that Mac
  /// leaves it alone when it comes back. Nil once taken, or the process gone (the row
  /// settles as for any `released`); else why not: the Mac holds it now, or the host could
  /// not give it.
  func takeOver(_ item: ProjectSession) async -> String? {
    guard canTakeOver(item), let id = item.session.heldElsewhere,
      let owner = item.session.belongsTo, !adopting.contains(id)
    else { return nil }
    let inUse = String(localized: "In use on \(owner)")
    let unreachable = String(localized: "Drakar can't reach the session host.")
    guard let held = await sessionHost?.listed() else { return unreachable }
    guard let process = held.first(where: { $0.id == id }) else { return nil }
    guard process.attachedApp == nil else { return inUse }
    adopting.insert(id)
    defer { adopting.remove(id) }
    guard let session = await reattached(process) else {
      return isStopped ? nil : unreachable
    }
    // The row stays as it was.
    guard !session.isOutOfReach else {
      // That Mac attached meanwhile.
      if session.refusedAsHeldElsewhere { return inUse }
      return String(
        localized:
          "Drakar could not take this session over: the session host would not give its process back. It runs on there, still \(owner)'s."
      )
    }
    adopt(session, replacing: id)
    session.claim()
    return nil
  }

  /// A runner's session taken over on the runner while this Mac was away (spec §5): its tab
  /// closes, the window with its last, and a notice says where it went.
  private func takenOver(_ item: ProjectSession) {
    remove(item)
    if sessions.isEmpty { workspace.window?.close() }
    noticeTakenOver(item, sessionHost?.runnerName ?? String(localized: "the runner"))
  }

  func canTakeOver(_ item: ProjectSession) -> Bool {
    runner == nil && item.session.heldElsewhere != nil && item.session.belongsTo != nil
  }

  /// `replacing`: the host's id for the process a read-only row shows, which the session
  /// takes the place of.
  private func adopt(_ session: AgentSession, replacing hostID: String? = nil) {
    let item = make(session)
    let replaced = sessions.firstIndex { row in
      if let hostID, row.session.heldElsewhere == hostID { return true }
      guard !row.session.isProcessRunning else { return false }
      if let id = session.sessionID, row.sessionID == id { return true }
      return sessions.count == 1 && isBlank(row)
    }
    if let replaced {
      let row = sessions[replaced]
      item.draft = row.draft
      item.attachments = row.attachments
      item.dismissedAsk = row.dismissedAsk
      item.preview = row.preview
      item.restoredTitle = row.restoredTitle
      carryReview(from: row, to: item)
      sessions[replaced] = item
      marked.remove(row.id)
      if selectedID == row.id { selectedID = item.id }
    } else {
      // Where a new session opens: a tab taken back or opened again lands by the one shown.
      sessions.insert(item, at: opensAt)
    }
    if selectedID == nil { selectedID = item.id }
    session.reportReplayedCommands()
    // Its process, under the host, is this app's own now, not another app's live session.
    if session.isHosted { SessionMonitor.shared.hostedChanged() }
    Attention.shared.refresh()
  }

  /// `write`, an agent's prompt or answer through the MCP server: After Replying leaves
  /// the tab shown where it is, whose composer the person may be typing in.
  func forAgent(_ write: () -> Void) {
    isWritingForAgent = true
    defer { isWritingForAgent = false }
    write()
  }

  /// The window's blank row, the one a new window makes, if it has one.
  func blankRow() -> ProjectSession? {
    sessions.first(where: isBlank)
  }

  /// A new session never started, nothing typed in it.
  private func isBlank(_ item: ProjectSession) -> Bool {
    item.session.phase == .idle && item.session.resuming == nil
      && !item.session.status.hasEntries && item.draft.isEmpty
      && item.attachments.isEmpty
  }

  /// End Session: stops the process; the row stays, and its next prompt resumes it, or starts
  /// anew on a runner. A stop asked for reports no exit, so its slot in a batch is freed here.
  /// The one way a runner's session ends; every other stop lets it go (spec §4).
  func end(_ item: ProjectSession) {
    item.cancelHeldResume(restoring: true)
    item.session.stop(ending: true)
    fanOutFinished(item)
  }

  /// Another process took `item` up: its process here stops.
  func gaveWay(_ item: ProjectSession) {
    item.session.stop()
    fanOutFinished(item)
    Attention.shared.continuedElsewhere(item, in: self)
  }

  /// `item` gone with nothing to come back to here: its process stopped, if any. Only
  /// `closingTab` remembers a row for Reopen Closed Tab, so this one is kept out of it (Move
  /// to Project, `FolderMoves`, relies on that: it would resume the session where it no
  /// longer is).
  func remove(_ item: ProjectSession) {
    drop(item) { $0.stop() }
  }

  /// Closing a tab (session tabs spec, Closing): its session at work goes on in the session
  /// host, marked closed, and ends with its turn (`AgentSession.closeTab()`); an idle one
  /// stops as a removed row's does. The row goes either way. What closing would lose is
  /// `closeAsk(for:)`'s, asked before.
  func closeTab(_ item: ProjectSession) {
    TabSignposts.closeTab { closingTab(item) }
  }

  private func closingTab(_ item: ProjectSession) {
    let sessionID = item.session.sessionID
    let hostID = item.session.hostID
    let closed = sessionID.map { ClosedTab(item, sessionID: $0) }
    if let sessionID, let link = item.startedBy { closedStartedBy[sessionID] = link }
    let onRunner = item.session.isOnRunner
    var marked = false
    drop(item) { marked = $0.closeTab() }
    // A runner's idle session has nothing here to come back from.
    if let closed, marked || !onRunner { remember(closed) }
    guard marked, let sessionID, let hostID else { return }
    closedAtWork[sessionID] = hostID
    watchReleases()
    // Under the host and no longer this app's row: the registry lists it as elsewhere now.
    SessionMonitor.shared.hostedChanged()
  }

  /// A tab closed in this window, for File › Reopen Closed Tab (⇧⌘T): its session, and what
  /// resumes it should its transcript not be listed yet. A runner's has no target: a session
  /// there comes back only from the session host.
  struct ClosedTab: Equatable {
    var sessionID: String
    var target: ResumeTarget?

    init(sessionID: String, target: ResumeTarget?) {
      self.sessionID = sessionID
      self.target = target
    }

    init(_ item: ProjectSession, sessionID: String) {
      let target = item.session.savedTarget ?? item.session.resuming
      self.init(
        sessionID: sessionID,
        target: target?.forks == true || item.session.isOnRunner ? nil : target)
    }
  }

  /// The tabs closed in this window, the last closed last; kept while the window is open.
  private(set) var closedTabs: [ClosedTab] = []
  /// The parents of the started sessions whose tabs closed in this window, by the child's
  /// session id: a tab opened on one again, however, names its parent again (`make`).
  @ObservationIgnored private var closedStartedBy: [String: StartedBy] = [:]

  private static let closedTabsKept = 20

  private func remember(_ closed: ClosedTab) {
    closedTabs.removeAll { $0.sessionID == closed.sessionID }
    closedTabs.append(closed)
    if closedTabs.count > Self.closedTabsKept { closedTabs.removeFirst() }
  }

  /// File › Reopen Closed Tab (⇧⌘T, as in VS Code and the browsers): the tab closed last in
  /// this window, open again as one of the window's own. One closed at work is taken back
  /// from the session host; one another window holds now brings that window forward; one
  /// open here again since is passed over for the one closed before it.
  func reopenClosedTab() {
    while let tab = closedTabs.popLast() {
      if reopen(tab) { return }
    }
  }

  private func reopen(_ tab: ClosedTab) -> Bool {
    let id = tab.sessionID
    if let held = session(withID: id), !held.isWatching { return false }
    if let (owner, item) = OpenSessions.shared.locate(id) {
      owner.select(item)
      owner.workspace.window?.makeKeyAndOrderFront(nil)
      return true
    }
    if let hostID = closedAtWork[id] {
      Task { await reopenAtWork(hostID, tab) }
      return true
    }
    let groups = groups
    if let summary = groups.elsewhere.first(where: { $0.sessionID == id }) {
      openElsewhere(summary)
      return true
    }
    let summary = groups.ended.first { $0.sessionID == id }
    return resume(tab, summary: summary)
  }

  /// A tab closed at work, taken back while the host still holds its process, else resumed.
  private func reopenAtWork(_ hostID: String, _ tab: ClosedTab) async {
    guard let held = await sessionHost?.listed(), !isStopped else { return }
    if held.contains(where: { $0.id == hostID }) {
      await reopen(hostID, among: held)
    } else {
      closedAtWork = closedAtWork.filter { $0.value != hostID }
      _ = resume(tab, summary: groups.ended.first { $0.sessionID == tab.sessionID })
    }
  }

  /// `tab`'s session resumed as one of the window's own tabs: a preview of it taken over.
  private func resume(_ tab: ClosedTab, summary: SessionSummary?) -> Bool {
    guard runner == nil, let target = summary.flatMap({ ResumeTarget($0) }) ?? tab.target else {
      return false
    }
    let item = attach(target)
    if let summary, item.preview == nil { item.preview = summary }
    return true
  }

  /// What closing `item`'s tab would lose, for the window to ask about first; nil when
  /// nothing. The draft is said first: the turn is lost only with no host to hand it to.
  /// `draftConfirmed` once the person agreed to lose the draft, for what else to ask.
  func closeAsk(for item: ProjectSession, draftConfirmed: Bool = false) -> CloseAsk? {
    if !draftConfirmed, hasUnsent(item) { return .unsentDraft }
    if item.session.isAtWork, !item.session.isHosted { return .stopsTurn }
    return nil
  }

  /// Close Other Tabs: every tab but `item` closes as `closeTab` closes it, except those that
  /// would ask first (`closeAsk(for:)`), which stay open: one menu item is no place for a
  /// dialog per tab, and nothing is lost unasked.
  func closeOthers(than item: ProjectSession) {
    closeQuietly(sessions.filter { $0.id != item.id }, keeping: item)
  }

  /// Close Tabs to the Right: the tabs right of `item`, as `closeOthers(than:)` closes them.
  func closeToTheRight(of item: ProjectSession) {
    guard let index = sessions.firstIndex(where: { $0.id == item.id }) else { return }
    closeQuietly(Array(sessions[(index + 1)...]), keeping: item)
  }

  /// `items` closed but for those that would ask. The shown tab among them gives way to
  /// `item` first, so that no tab on its way out is shown and read in between.
  private func closeQuietly(_ items: [ProjectSession], keeping item: ProjectSession) {
    let closing = items.filter { closeAsk(for: $0) == nil }
    if closing.contains(where: { $0.id == selectedID }) { select(item) }
    for other in closing { closeTab(other) }
  }

  /// `item`'s row out of the window once `stop` has let its session go. Shown, its
  /// `neighbour` is shown in its place.
  private func drop(_ item: ProjectSession, stopping stop: (AgentSession) -> Void) {
    item.cancelHeldResume()
    // Only while waiting out its own stale relay: a `detach` sent on a live connection is never
    // answered `released` to this app, and a Bring Back after it is for this window to take.
    // Handed over, its owner is gone, and a Bring Back of it is this window's too.
    if item.session.isOnRunner, item.session.owner != nil, item.session.isReconnecting,
      let id = item.session.hostID
    {
      closedHere.insert(id)
    }
    stop(item.session)
    if selectedID == item.id {
      if let next = neighbour(of: item) { show(next) } else { selectedID = nil }
    }
    sessions.removeAll { $0.id == item.id }
    marked.remove(item.id)
    fanOutFinished(item)
    if let selected { load(selected) }
    Attention.shared.refresh()
  }

  /// `handingOver` when the window goes: the sessions at work carry on in the session host.
  /// A runner's carry on there whatever the stop, at work or idle.
  func stopAll(handingOver: Bool = false) {
    isStopped = true
    for item in sessions { item.session.stop(handingOver: handingOver) }
    releaseCapabilities()
  }

  /// Rows that want the person at a level that counts: the group's header.
  var waitingCount: Int { waitingCount(elsewhere: groups.elsewhere) }

  private func waitingCount(elsewhere: [SessionSummary]) -> Int {
    let counts = { AttentionChoice.isOn($0, .counts) }
    return sessions.count { $0.urgency.map(counts) ?? false }
      + elsewhere.count { urgency(of: $0).map(counts) ?? false }
  }

  /// Sessions mid-turn, or with a task running in the background.
  var runningCount: Int { sessions.count { $0.session.status.isWorking } }

  /// Sessions mid-turn that closing the window would interrupt: the session host keeps the
  /// others working.
  var stoppedByClosing: Int { RunningSessions.stoppedByLeaving(sessions.map(\.session)) }

  /// The window's own rows; a watched one is not kept.
  var held: [ProjectSession] { sessions.filter { !$0.isWatching } }

  var stored: StoredProject {
    // A session elsewhere that ended will not ask again from that message.
    let ended = Set(groups.ended.map(\.sessionID))
    let dismissed =
      held.compactMap { item -> (String, String)? in
        guard let id = item.sessionID, let message = item.dismissedAsk else { return nil }
        return (id, message)
      } + dismissedElsewhere.filter { !ended.contains($0.key) }.map { ($0.key, $0.value) }
    // Batches not yet restored are kept as they were stored.
    let batches = fanOuts.map(storedFanOut) + storedFanOuts
    // Only an unsent fork's draft is read, so only typing there writes the window again.
    let forks = held.compactMap { item -> StoredFork? in
      let session = item.session
      guard session.savedTarget == nil, session.status.session == nil,
        let target = session.resuming, target.forks == true
      else { return nil }
      return StoredFork(target: target, name: session.name, draft: item.draft)
    }
    let reviews = storedReviews
    let startedBy = storedStartedBy
    let titles = held.compactMap { item -> (String, String)? in
      guard let id = item.session.savedTarget?.sessionID, let title = item.knownTitle else {
        return nil
      }
      return (id, title)
    }
    return StoredProject(
      sessions: held.compactMap(\.session.savedTarget),
      selected: selected.flatMap { $0.isWatching ? nil : $0.session.savedTarget?.sessionID },
      dismissedQuestions: dismissed.isEmpty
        ? nil : Dictionary(dismissed, uniquingKeysWith: { first, _ in first }),
      documents: workspace.documents.isEmpty ? nil : workspace.documents.map(\.path),
      activeDocument: workspace.active?.path,
      focusedPane: workspace.focusedPane,
      sidebarHasKeys: workspace.sidebarHasKeys ? true : nil,
      sessionOrder: sessionOrder == .opened ? nil : sessionOrder,
      movesOnAfterReply: afterReply == .stays ? nil : true,
      movesOnAfterReplyAcrossProjects: afterReply == .nextInAnyProject ? true : nil,
      fanOuts: batches.isEmpty ? nil : batches,
      pendingForks: forks.isEmpty ? nil : forks,
      titles: titles.isEmpty ? nil : Dictionary(titles, uniquingKeysWith: { first, _ in first }),
      reviews: reviews.isEmpty ? nil : reviews,
      startedBy: startedBy.isEmpty ? nil : startedBy)
  }

  /// Closes `item`'s tab once the turn a shortcut with Auto-close sent finishes cleanly,
  /// leaving it open if the turn failed or was interrupted, asked something, or has an
  /// unsent draft.
  func autoCloseIfNeeded(_ item: ProjectSession) -> Bool {
    guard item.closesAfterTurn else { return false }
    item.closesAfterTurn = false
    guard sessions.contains(where: { $0.id == item.id }),
      item.session.transcript.turnEnd == .completed,
      !item.session.status.isWaitingOnPerson,
      item.session.earlierQuestion == nil,
      item.closingAsk?.kind != .question,
      closeAsk(for: item) == nil
    else { return false }
    closeTab(item)
    return true
  }

  /// A turn ended. One that left tasks running in the background did not leave the session
  /// done: each task's report starts a turn of its own, so its batch slot, its auto-close and
  /// "Finished" wait for the turn after the last, or, should none come, for the tasks to end.
  /// What it asked is said at once.
  private func turnEnded(_ item: ProjectSession) {
    // A moved session has its id by the end of its first turn.
    linkEarlier(item)
    // Its children's tabs take its title again: it may have been named since the start.
    if !item.session.status.startedSessions.isEmpty { linkStarted(by: item) }
    // A reviewer whose review went back by itself is closed: nothing more to say of it.
    if item.reviewOf != nil, reviewerTurnEnded(item) { return Attention.shared.refresh() }
    // A forked shortcut's handover was read: the shortcut's own turn starts.
    if followUpTurnEnded(item) { return Attention.shared.refresh() }
    if !item.session.status.backgroundWork.isEmpty {
      item.turnEndAwaitsTasks = true
      guard item.urgency != nil else { return Attention.shared.refresh() }
      if item.id != selectedID { item.isUnread = true }
      Attention.shared.turnEnded(item, in: self)
      return
    }
    item.turnEndAwaitsTasks = false
    fanOutFinished(item)
    if autoCloseIfNeeded(item) { return }
    if item.id != selectedID { item.isUnread = true }
    noteActivity(item)
    Attention.shared.turnEnded(item, in: self)
  }

  /// "Continue when it resets": holds the composer's text, or `continue` when it is empty,
  /// until the usage limit `item` hit lifts, then sends it and says so.
  func holdResume(_ item: ProjectSession) {
    guard let reset = item.usageLimit?.resetsAt else { return }
    let draft = item.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    let text = draft.isEmpty ? ProjectSession.resumeText : draft
    if !draft.isEmpty { item.draft = "" }
    item.holdResume(text, until: reset) { [weak self, weak item] in
      guard let self, let item else { return }
      Attention.shared.resumed(item, in: self)
    }
  }

  func make(_ session: AgentSession) -> ProjectSession {
    if let executableOverride { session.executableOverride = executableOverride }
    session.windowFolder = folder
    session.runner = runner
    if let sessionHost { session.sessionHost = sessionHost }
    // Asked again at each spawn: the runner may be reached by then, though it was not now.
    if runner != nil { session.currentHost = { [weak self] in self?.sessionHost } }
    let item = ProjectSession(session: session)
    if let id = session.resuming?.sessionID ?? session.sessionID, let link = closedStartedBy[id] {
      item.startedBy = link
    }
    session.onTurnEnded = { [weak self, weak item] in
      guard let self, let item else { return }
      self.turnEnded(item)
    }
    session.onStartedSessionsChanged = { [weak self, weak item] in
      guard let self, let item else { return }
      self.linkStarted(by: item)
    }
    session.onBackgroundTasksEnded = { [weak self, weak item] in
      guard let self, let item, item.turnEndAwaitsTasks else { return }
      self.turnEnded(item)
    }
    // A start that failed reports no stop: its slot in a batch is freed all the same.
    session.onFailed = { [weak self, weak item] in
      guard let self, let item else { return }
      item.closesAfterTurn = false
      self.fanOutFinished(item)
    }
    session.onPermissionRequested = { [weak self, weak item] in
      guard let self, let item else { return }
      Attention.shared.permissionRequested(item, in: self)
    }
    session.onPermissionsChanged = { Attention.shared.refresh() }
    session.onTakenOver = { [weak self, weak item] in
      guard let self, let item else { return }
      self.takenOver(item)
    }
    session.onPromptSent = { [weak item] in
      item?.closesAfterTurn = false
      // The person wrote themselves: nothing more goes on its own.
      if item?.heldResume != nil { item?.cancelHeldResume() }
      Attention.shared.refresh()
    }
    session.onReplied = { [weak self, weak item] in
      guard let self, let item else { return }
      self.replied(item)
    }
    session.onStopped = { [weak self, weak item] in
      Attention.shared.refresh()
      guard let self, let item else { return }
      item.closesAfterTurn = false
      // Its background tasks went with it: their end is not a turn's.
      item.turnEndAwaitsTasks = false
      self.fanOutFinished(item)
      guard item.id != self.selectedID, item.hasStopped else { return }
      item.isUnread = true
    }
    session.onInitialized = { [weak self, weak session] reply in
      guard let self, let session, self.speaksForProject(session),
        let skills = ProjectCapabilities.skills(fromInitialize: reply)
      else { return }
      self.capabilities.sessionReported(
        skills: skills, commands: ProjectCapabilities.commands(fromInitialize: reply))
    }
    session.onCommandsChanged = { [weak self, weak session] commands in
      guard let self, let session, self.speaksForProject(session),
        let skills = ProjectCapabilities.skills(fromInitialize: .object(["commands": commands]))
      else { return }
      self.capabilities.sessionReported(
        skills: skills, commands: ProjectCapabilities.commands(fromInitialize: commands))
    }
    return item
  }

  private func load(_ item: ProjectSession) {
    Task { await item.session.loadHistory() }
  }

  /// The title and context from the transcript's end, off the main thread: every restored
  /// row shows them, while only the selected one reads its history.
  private func readPreview(_ item: ProjectSession) {
    guard let target = item.session.resuming else { return }
    let kind = target.agentKind
    if kind == .codex { noteActivity(item) }
    let (id, provider, file, home, account) = (
      target.sessionID, kind.rawValue, target.file, target.account.directory, target.account
    )
    Task { [weak item] in
      let summary = await Task.detached {
        if kind == .claude {
          return SessionIndex.summary(of: URL(filePath: file), account: account)
        }
        return ProviderSessionIndex.summary(
          sessionID: id, provider: provider, home: home, file: file)
      }.value
      if let summary {
        item?.preview = summary
        Attention.shared.refresh()
      }
    }
  }

  /// A row's last activity where nothing watches the agent's files: a Codex rollout file's
  /// date, read off the main thread, and for the others the moment the turn ended. A Claude
  /// row's also comes with its watched transcript's summary, but FSEvents can bring that after
  /// the row rests, and a runner's transcript is not watched at all: the phone's turn-end
  /// notification reads this. Read again when a turn ends, by which point Codex has written
  /// the turn.
  private func noteActivity(_ item: ProjectSession) {
    switch item.session.agent {
    case .claude, .grok, .agy:
      if item.session.sessionID != nil { item.activityDate = .now }
      return
    case .codex: break
    }
    guard let target = item.session.savedTarget ?? item.session.resuming,
      target.agentKind == .codex, !target.file.isEmpty
    else { return }
    let file = target.transcriptFile
    Task { [weak item] in
      let date = await Task.detached {
        try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
      }.value
      item?.activityDate = date
    }
  }
}

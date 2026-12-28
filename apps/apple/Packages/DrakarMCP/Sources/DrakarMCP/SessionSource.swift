import DrakarKit
import Foundation

// What the tools read and steer, as plain values. The app answers `SessionSource` from its
// session model and its host connection; the tests answer it from a fake. Nothing here holds
// a reference into the app, so a tool can be tested with no window, no process and no port.

/// Which CLI runs a session.
public enum Agent: String, Sendable, CaseIterable {
  case claude, codex, agy, grok
}

/// A session's state as a caller reads it, folded from Drakar's own.
public enum SessionState: String, Sendable, CaseIterable {
  case working, waiting, idle, reconnecting, unreachable, ended
}

/// Where a session is held: in a window, by the host in the background, or by another
/// Drakar (`heldBy` names it).
public enum SessionPlace: String, Sendable {
  case window, background, elsewhere
}

/// One session, as the session list shows it.
public struct SessionRow: Sendable, Equatable {
  public var id: String
  public var title: String?
  public var agent: Agent
  /// The project it belongs to: its window's folder.
  public var folder: String
  /// Where it runs when that is not `folder`: a worktree, or the folder an agent started it
  /// in from a session of another project. Nil when it runs in `folder`.
  public var cwd: String?
  /// The runner's display name; nil for this Mac.
  public var runner: String?
  public var state: SessionState
  public var waitingFor: String?
  public var model: String?
  public var contextUsed: Int?
  public var contextLimit: Int?
  public var lastActivity: Date?
  public var place: SessionPlace
  /// Drakar only follows it: another app runs it, or another Drakar holds its process. Nothing
  /// is sent to it from here.
  public var followedOnly: Bool
  /// It reads and writes nothing in its folder: a reviewer, or a session started read-only.
  public var readOnly: Bool
  public var heldBy: String?
  /// What the conversation has cost so far, in US dollars, as the sidebar shows it; nil when
  /// the agent does not say.
  public var costUSD: Double?
  /// The first line of the last thing the agent wrote, cut at `lastLineLimit` characters.
  public var lastLine: String?
  /// The session it works for, when Drakar folds it under that one's tab: a reviewer under
  /// the session it reviews, a team worker under its lead, a session started read-only or
  /// with a role under the one that started it. Nil for a session that stands on its own.
  public var parentID: String?
  /// What it does for `parentID`: `review`, a team role (`implement`, `explore`…), or nil
  /// for a plain read-only start.
  public var role: String?
  /// The ids it had before, oldest first: a team's worker that a usage limit stopped and that
  /// another agent took over. A wait on one of them waits on this session.
  public var replaces: [String] = []
  /// What stopped it and who went on, a sentence for each time.
  public var continued: [String] = []
  /// Why nobody could take over from a worker stopped by a usage limit.
  public var notContinued: String?
  /// Nil when it can lead no team. The phone's alone: no tool gives it out.
  public var team: TeamMark?

  /// How much of the agent's last line a row carries.
  public static let lastLineLimit = 140

  public init(
    id: String, title: String? = nil, agent: Agent, folder: String, cwd: String? = nil,
    runner: String? = nil, state: SessionState, waitingFor: String? = nil, model: String? = nil,
    contextUsed: Int? = nil, contextLimit: Int? = nil, lastActivity: Date? = nil,
    place: SessionPlace, followedOnly: Bool = false, readOnly: Bool = false,
    heldBy: String? = nil, costUSD: Double? = nil, lastLine: String? = nil,
    parentID: String? = nil, role: String? = nil
  ) {
    self.id = id
    self.title = title
    self.agent = agent
    self.folder = folder
    self.cwd = cwd
    self.runner = runner
    self.state = state
    self.waitingFor = waitingFor
    self.model = model
    self.contextUsed = contextUsed
    self.contextLimit = contextLimit
    self.lastActivity = lastActivity
    self.place = place
    self.followedOnly = followedOnly
    self.readOnly = readOnly
    self.heldBy = heldBy
    self.costUSD = costUSD
    self.lastLine = lastLine
    self.parentID = parentID
    self.role = role
  }

  /// Whether a caller naming one of `ids` means this session.
  func isNamed(in ids: Set<String>) -> Bool {
    ids.contains(id) || replaces.contains(where: ids.contains)
  }

  /// `text`'s first non-empty line, trimmed and cut at `lastLineLimit` characters with an
  /// ellipsis: what `lastLine` holds.
  public static func lastLine(of text: String) -> String? {
    let line = text.split(whereSeparator: \.isNewline)
      .lazy.map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty }
    guard let line else { return nil }
    return line.count > lastLineLimit ? String(line.prefix(lastLineLimit - 1)) + "…" : line
  }
}

/// A request waiting on an answer: a tool's permission, or an MCP server's question.
/// `requestID` is the agent's own; the tools give it out as a `RequestID`.
public enum PendingItem: Sendable, Equatable {
  case permission(requestID: String, request: PermissionRequest)
  case elicitation(requestID: String, elicitation: Elicitation)

  public var requestID: String {
    switch self {
    case .permission(let requestID, _), .elicitation(let requestID, _): requestID
    }
  }
}

/// Why a session wants the person.
public enum AttentionKind: String, Sendable {
  case permission, question, plan, elicitation
  case askedInText = "asked_in_text"
  case offeredInText = "offered_in_text"
  /// A message from another session held for the person's review. Only they answer it, in
  /// Drakar's window: no tool does.
  case heldMessage = "held_message"
}

/// One session that wants the person, and what for.
public struct AttentionItem: Sendable, Equatable {
  public var session: SessionRow
  public var kind: AttentionKind
  /// The request to answer; nil for `askedInText`, `offeredInText` and `heldMessage`.
  public var pending: PendingItem?
  /// The ask's text, for the in-text kinds; the sender, for a held message (never its words).
  public var text: String?
  /// A held message's hold: what tells two from one sender apart.
  public var holdID: String?
  /// The teammate's question an `askedInText` of a lead stands for: answered in the team's
  /// notes, not by a message to the lead.
  public var noteID: UUID?
  /// The message a window's in-text ask or offer ends: what tells it from a later one, and
  /// what `send(answering:)` takes.
  public var askID: String?

  /// Whether it can be answered where it is listed: a window's session, which Drakar drives.
  /// A session elsewhere is only followed; a background one has no window to answer in until
  /// it is taken into one.
  /// A held message never is: the CLI takes its answer from the person's own press alone.
  public var answerable: Bool {
    kind != .heldMessage && session.place == .window && !session.followedOnly
  }

  public init(
    session: SessionRow, kind: AttentionKind, pending: PendingItem? = nil, text: String? = nil,
    holdID: String? = nil, noteID: UUID? = nil, askID: String? = nil
  ) {
    self.session = session
    self.kind = kind
    self.pending = pending
    self.text = text
    self.holdID = holdID
    self.noteID = noteID
    self.askID = askID
  }
}

/// One session in full: its row, and what waits on it.
public struct SessionDetail: Sendable, Equatable {
  public var row: SessionRow
  public var pending: [PendingItem]
  /// Messages queued behind the running turn, oldest first.
  public var queued: [String]
  public var permissionMode: String?
  public var accountFolder: String?

  public init(
    row: SessionRow, pending: [PendingItem] = [], queued: [String] = [],
    permissionMode: String? = nil, accountFolder: String? = nil
  ) {
    self.row = row
    self.pending = pending
    self.queued = queued
    self.permissionMode = permissionMode
    self.accountFolder = accountFolder
  }
}

/// A folder a session can be started in.
public struct ProjectRow: Sendable, Equatable {
  public var folder: String
  /// The runner's display name; nil for this Mac.
  public var runner: String?
  public var isOpen: Bool

  public init(folder: String, runner: String? = nil, isOpen: Bool) {
    self.folder = folder
    self.runner = runner
    self.isOpen = isOpen
  }
}

/// The runner Mac, as Settings shows it.
public struct RunnerStatus: Sendable, Equatable {
  public var name: String
  public var isConnected: Bool
  public var drakarVersion: String?
  public var claudeVersion: String?
  public var lastError: String?

  public init(
    name: String, isConnected: Bool, drakarVersion: String? = nil, claudeVersion: String? = nil,
    lastError: String? = nil
  ) {
    self.name = name
    self.isConnected = isConnected
    self.drakarVersion = drakarVersion
    self.claudeVersion = claudeVersion
    self.lastError = lastError
  }
}

/// Whose prompt a start or a message is.
public enum PromptAuthor: Sendable, Equatable {
  /// An agent's, through a tool.
  case agent
  /// The person's, from their phone: sent as their own composer sends it, with their team's
  /// instructions, and theirs from then on. `asksFirst`: it must not act unasked, so a session
  /// it launches that would otherwise take a mode which decides for the person (Settings'
  /// default, or the agent's own when Drakar has none) starts in Ask. For a phone that may send
  /// work but not answer permission prompts.
  case person(asksFirst: Bool)

  public var asksFirst: Bool { self == .person(asksFirst: true) }
}

/// The team a session leads or could lead, on its row.
public struct TeamMark: Sendable, Equatable {
  /// Nil for Solo.
  public var name: String?
  /// Its workers still open.
  public var workers: Int
  /// The questions and blockers nobody answered.
  public var waiting: Int
  /// Moves when its members or its notes do.
  public var revision: Int

  public init(name: String? = nil, workers: Int = 0, waiting: Int = 0, revision: Int = 0) {
    self.name = name
    self.workers = workers
    self.waiting = waiting
    self.revision = revision
  }
}

/// A new session to start, and its first prompt.
public struct StartRequest: Sendable, Equatable {
  public var folder: String
  /// The runner's display name; nil for this Mac.
  public var runner: String?
  public var prompt: String
  /// Nil for the agent Drakar would pick.
  public var agent: Agent?
  public var model: String?
  /// It reads and writes nothing in the folder, as a reviewer does.
  public var readOnly: Bool
  /// The permission mode to start in, set before the first prompt; nil for the project's.
  public var mode: PermissionMode?
  /// A read-only session's reads go unasked, as a reviewer's from a session in Bypass do:
  /// set by the tool only while agents may answer permission prompts, which could allow them
  /// anyway. Ignored unless `readOnly`.
  public var readsUnasked: Bool
  /// The Claude account to run on: `automaticAccount`, or an id `SessionSource.accounts()`
  /// gave; nil to follow the configured routing policy. Only with `agent` `.claude` and no
  /// `runner`.
  public var account: String?
  /// Who asks for it.
  public var author: PromptAuthor
  /// The team it leads from its first prompt, by its id in Settings. For the person's own
  /// starts alone: an agent's leads none.
  public var team: UUID?

  /// `account`'s value that leaves the pick to Drakar.
  public static let automaticAccount = "auto"

  public init(
    folder: String, runner: String? = nil, prompt: String, agent: Agent? = nil,
    model: String? = nil, readOnly: Bool = false, readsUnasked: Bool = false,
    mode: PermissionMode? = nil, account: String? = nil, author: PromptAuthor = .agent,
    team: UUID? = nil
  ) {
    self.folder = folder
    self.runner = runner
    self.prompt = prompt
    self.agent = agent
    self.model = model
    self.readOnly = readOnly
    self.readsUnasked = readsUnasked
    self.mode = mode
    self.account = account
    self.author = author
    self.team = team
  }
}

/// What a lead hands a session of its team, as `drakar_delegate` takes it. The team says which
/// agent, model and account take each.
public enum DelegateRole: String, Sendable, CaseIterable {
  case research, implementation, review
  case factResearch = "fact_research"
  case testing

  public var readOnly: Bool {
    switch self {
    case .research, .review, .factResearch: true
    case .implementation, .testing: false
    }
  }
}

/// Who reviews, as `drakar_review` takes it.
public enum ReviewerPick: Sendable, Equatable {
  /// These choices of the team's review role (agent/model), in order.
  case named([String])
  /// This many, the source's to pick.
  case count(Int)
}

/// A file to show in Drakar's editor, and what to select in it.
public struct OpenFileRequest: Sendable, Equatable {
  public enum Selection: Sendable, Equatable {
    /// Lines `first` through `last`, 1-based.
    case lines(first: Int, last: Int)
    /// The first match of `start`; with `end`, through its first match after that.
    case text(start: String, end: String?)
  }

  /// Absolute, `~` expanded.
  public var path: String
  public var selection: Selection?
  /// Its window comes to the front, without taking the keyboard from the app in use.
  public var bringForward: Bool

  public init(path: String, selection: Selection? = nil, bringForward: Bool = true) {
    self.path = path
    self.selection = selection
    self.bringForward = bringForward
  }
}

/// Where a file was shown.
public struct OpenedFile: Sendable, Equatable {
  public var path: String
  /// The folder of the window it opened in; nil when it opened in its own app (an image, a
  /// PDF), no text view showing it.
  public var window: String?
  /// What was selected, as the lede says it: nil when nothing was asked for.
  public var selected: String?
  /// What was asked for and not found (a line past the end, a text nowhere in the file).
  public var notFound: String?

  public init(
    path: String, window: String?, selected: String? = nil, notFound: String? = nil
  ) {
    self.path = path
    self.window = window
    self.selected = selected
    self.notFound = notFound
  }
}

/// What became of a message: sent now, or queued behind the running turn.
public enum SendOutcome: String, Sendable {
  case sent, queued
}

/// What became of a reload of a session's connectors: made now, or once its running turn
/// ends.
public enum ReloadOutcome: String, Sendable {
  case reloaded
  case afterTurn = "after_turn"
}

/// A refusal whose sentence is meant for the caller.
public struct SessionError: LocalizedError, Sendable, Equatable {
  /// The refusal itself, in words any caller can show: the phone shows this alone.
  public var message: String
  /// What an MCP agent can do next, naming its tools ("drakar_send_message resumes it.").
  public var hint: String?

  public init(_ message: String, hint: String? = nil) {
    self.message = message
    self.hint = hint
  }

  /// What MCP answers: the refusal, then its hint.
  public var errorDescription: String? { hint.map { "\(message) \($0)" } ?? message }

  /// A request answered since it was listed, or whose turn ended: the one sentence for it,
  /// whether the tool or the app finds it gone.
  public static func noLongerWaiting(_ requestID: String) -> SessionError {
    SessionError(
      "Request \(requestID) is no longer waiting: already answered, or the turn ended.")
  }
}

/// What moved in a source, as `changes()` tells it: a hint to look again, not the news itself.
public enum SourceChange: Sendable, Equatable {
  /// A session appeared, went, or changed state, title, cost or last line.
  case sessions
  /// What wants the person changed.
  case attention
}

/// Everything the tools read and do, answered by the app with the calls its own controls make.
public protocol SessionSource: Sendable {
  /// Live sessions (window, background, elsewhere), then, when `includeEnded`, up to
  /// `endedLimit` ended ones newest first.
  func sessions(includeEnded: Bool, endedLimit: Int) async -> [SessionRow]
  func detail(of id: String) async -> SessionDetail?
  /// Most urgent first, Drakar's `Urgency` order (permission, choice, question, offer).
  /// `includeBackground` adds the host's background sessions that wait on the person, which
  /// Home and the Dock leave out and which are not `answerable` where they are.
  func attention(includeBackground: Bool) async -> [AttentionItem]
  func transcript(of id: String) async throws -> Transcript
  func projects() async -> [ProjectRow]
  func runner() async -> RunnerStatus?
  /// This Mac's Claude accounts a start may name, one object each, as `drakar_list_accounts`
  /// answers them: `id` is what `StartRequest.account` takes. Those the person has not made
  /// eligible are left out.
  func accounts() async -> [[String: JSONValue]]
  /// Nil when work may be sent; otherwise the composer's sentence.
  func workRefusal() async -> String?
  /// Settings › MCP Server › Let agents answer permission prompts, read at each call.
  func permissionsAllowed() async -> Bool
  /// Settings › MCP Server › Allow writes, read at each call; nil when the source can't tell.
  /// For `drakar_capabilities` to report: the gate itself is the kit's.
  func writesAllowed() async -> Bool?
  /// Returns the new session's id. Refuses an `account` that is not eligible, or
  /// `automaticAccount` when none can take the session.
  func start(_ request: StartRequest) async throws -> String
  /// Starts a session for `role` (a `DelegateRole`'s raw value) from the team of the tab
  /// `lead` (its UUID), which settles its folder, agent, model and account, and sends it
  /// `prompt`. Returns the new session's id. Both research roles and review are read-only, and
  /// `readsUnasked` (`StartRequest.readsUnasked`) is for those alone: the source ignores it for
  /// implementation or testing. Refuses a tab it does not hold, a role its team leaves out, and a start
  /// past the team's caps.
  func delegate(lead: String, role: String, prompt: String, readsUnasked: Bool, choice: String?)
    async throws
    -> String
  /// Starts read-only `reviewers`, all at once and each on its own, for the tab `lead` (its
  /// UUID), and sends every one `prompt`. Returns JSON text naming the panel's id and its
  /// workers, which the tool forwards as it is. `readsUnasked` is `StartRequest.readsUnasked`.
  /// One out of usage is left out, and said. Refuses a tab it does not hold, a model its team's
  /// review role does not have, a panel past the team's caps, and one nobody can sit on.
  func review(lead: String, prompt: String, reviewers: ReviewerPick, readsUnasked: Bool)
    async throws -> String
  /// The id the session once named `id` has now: a team's worker that a usage limit stopped
  /// goes on as another agent's session, in the same tab. Nil when nothing took its place.
  func successor(of id: String) async -> String?
  /// `askID` (`AttentionItem.askID`): `text` replies to that ask, and is refused, nothing
  /// sent, once the session has moved on from it.
  func send(to id: String, text: String, from author: PromptAuthor, answering askID: String?)
    async throws -> SendOutcome
  /// Ends the running turn as Escape does: what was queued behind it runs next.
  func interrupt(_ id: String) async throws
  /// Ends the running turn as the Stop button does, and drops what was queued behind it.
  func stop(_ id: String) async throws
  /// `closingTab`: its tab closes too, as Close Tab closes it, so the session is listed as
  /// ended rather than staying open in its window. Refused, nothing ended, for a tab holding
  /// a message typed and not sent.
  func end(_ id: String, closingTab: Bool) async throws
  /// Ends a team's worker its lead has reviewed, and closes its tab. The lead's word is not
  /// enough: the source checks that `id` is a worker whose team cleans up after review and
  /// that it is safe to end, and refuses, nothing ended, when it can't tell.
  func endReviewedWorker(_ id: String) async throws
  /// Reload Connectors: the process ends and the session resumes in a new one, which reads
  /// the MCP config again. Mid-turn, once the turn ends, `message` then sent; between turns,
  /// now, `message` sent only when given. Claude Code on this Mac only.
  func reloadConnectors(_ id: String, message: String?) async throws -> ReloadOutcome
  /// Shows a file of this Mac in the editor of the window whose folder holds it, or else of
  /// the window last used, selecting what `request` asks for.
  func openFile(_ request: OpenFileRequest) async throws -> OpenedFile
  /// Answers the request `requestID.raw` names, refused as no longer waiting unless it still
  /// asks what the caller read (`RequestID.names`).
  func answer(_ id: String, requestID: RequestID, with decision: PermissionDecision)
    async throws
  func answer(_ id: String, requestID: RequestID, with answer: ElicitationAnswer) async throws
  /// A background session reattached in its project's window, behind the others, as a write
  /// to it would be, with nothing sent: its real pending requests become answerable. A
  /// window's session is left as it is; one elsewhere, ended or on an unreachable runner is
  /// refused.
  func takeIntoWindow(_ id: String) async throws

  /// One element each time something a caller lists may have moved, coalesced: look again on
  /// each. Buffers the newest one, so a change while the caller was busy is not lost. Ends
  /// when the caller stops iterating.
  func changes() -> AsyncStream<SourceChange>
  /// `id`'s transcript now, then again each time it changes, until the session's transcript
  /// can no longer be read or the caller stops. Throws what `transcript(of:)` would refuse.
  func follow(_ id: String) -> AsyncThrowingStream<Transcript, Error>
}

extension SessionSource {
  /// No account to choose: a source that starts sessions on the configured one only.
  public func accounts() async -> [[String: JSONValue]] { [] }

  /// Not known: a source with no switch to read.
  public func writesAllowed() async -> Bool? { nil }

  /// No tab to review for: a source with none of its own.
  public func review(lead: String, prompt: String, reviewers: ReviewerPick, readsUnasked: Bool)
    async throws -> String
  {
    throw SessionError("Drakar can't start reviews here.")
  }

  /// No session changes agent: a source with no team of its own.
  public func successor(of id: String) async -> String? { nil }

  /// No team to hand work to: a source with no tabs of its own.
  public func delegate(
    lead: String, role: String, prompt: String, readsUnasked: Bool, choice: String?
  )
    async throws -> String
  {
    throw SessionError("Drakar can't delegate work here.")
  }

  /// No team to check the worker against: refused, rather than ended unchecked.
  public func endReviewedWorker(_ id: String) async throws {
    throw SessionError("Drakar can't clean up reviewed workers here.")
  }

  /// No editor to show it in: a source that lists sessions and nothing more.
  public func openFile(_ request: OpenFileRequest) async throws -> OpenedFile {
    throw SessionError("Drakar can't show files here.")
  }

  /// What Home and the Dock count: no background sessions.
  public func attention() async -> [AttentionItem] { await attention(includeBackground: false) }

  /// The request `requestID` (a `RequestID` as the tools and the phone give it out) that
  /// session `id` waits on, or a refusal saying it is not waiting any more: none by that raw
  /// id, or one asking something else than the request the caller read, as a Codex id reused
  /// by a later process does. An id without its fingerprint is refused the same way.
  public func pending(_ requestID: String, of id: String) async throws -> (
    PendingItem, RequestID
  ) {
    guard let detail = await detail(of: id) else { throw SessionIDs.unknown(id) }
    guard let request = RequestID(parsing: requestID),
      let pending = detail.pending.first(where: request.names)
    else {
      throw SessionError.noLongerWaiting(requestID)
    }
    return (pending, request)
  }
}

extension SessionSource {
  public func send(to id: String, text: String) async throws -> SendOutcome {
    try await send(to: id, text: text, from: .agent)
  }

  public func send(to id: String, text: String, from author: PromptAuthor) async throws
    -> SendOutcome
  {
    try await send(to: id, text: text, from: author, answering: nil)
  }
}

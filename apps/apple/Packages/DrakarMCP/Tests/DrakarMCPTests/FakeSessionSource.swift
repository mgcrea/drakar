import DrakarKit
import Foundation

@testable import DrakarMCP

/// Drakar in memory. Every read answers what a test stored; every write records itself in
/// `calls`, with its arguments, and keeps what it was handed, so a test can check the tool
/// passed the source what it meant to.
final class FakeSessionSource: SessionSource, TeamWaitSource, @unchecked Sendable {
  private let lock = NSLock()

  private var inbox: String?
  func postNote(_ note: String) {
    lock.withLock { inbox = note }
    emit(.sessions)
  }
  func teamReader(member: UUID, after: Int, arguments: JSONValue) async throws -> TeamReader {
    { self.lock.withLock { after == 0 ? self.inbox : nil } }
  }

  // MARK: Reads, settable per test

  private var _sessions: [SessionRow] = []
  private var _ended: [SessionRow] = []
  private var _details: [String: SessionDetail] = [:]
  private var _attention: [AttentionItem] = []
  private var _transcripts: [String: Transcript] = [:]
  private var _projects: [ProjectRow] = []
  private var _runner: RunnerStatus?
  private var _accounts: [[String: JSONValue]] = []
  private var _refusal: String?
  private var _allowsPermissions = false
  private var _liveThen: [[SessionRow]] = []
  private var _lookStall: Duration?
  private var _attentionThen: [[AttentionItem]] = []
  private var _backgroundAttention: [AttentionItem] = []
  private var _changeListeners: [UUID: AsyncStream<SourceChange>.Continuation] = [:]
  private var _followers:
    [UUID: (id: String, continuation: AsyncThrowingStream<Transcript, Error>.Continuation)] = [:]

  /// Live sessions, served first.
  var sessions: [SessionRow] {
    get { lock.withLock { _sessions } }
    set { lock.withLock { _sessions = newValue } }
  }
  /// Ended sessions, newest first, served after the live ones when asked for.
  var ended: [SessionRow] {
    get { lock.withLock { _ended } }
    set { lock.withLock { _ended = newValue } }
  }
  var details: [String: SessionDetail] {
    get { lock.withLock { _details } }
    set { lock.withLock { _details = newValue } }
  }
  var attentionItems: [AttentionItem] {
    get { lock.withLock { _attention } }
    set { lock.withLock { _attention = newValue } }
  }
  /// A session with none throws `transcriptMissing`.
  var transcripts: [String: Transcript] {
    get { lock.withLock { _transcripts } }
    set { lock.withLock { _transcripts = newValue } }
  }
  var projectRows: [ProjectRow] {
    get { lock.withLock { _projects } }
    set { lock.withLock { _projects = newValue } }
  }
  var accountRows: [[String: JSONValue]] {
    get { lock.withLock { _accounts } }
    set { lock.withLock { _accounts = newValue } }
  }
  var runnerStatus: RunnerStatus? {
    get { lock.withLock { _runner } }
    set { lock.withLock { _runner = newValue } }
  }
  /// What `workRefusal()` answers: nil lets work through.
  var refusal: String? {
    get { lock.withLock { _refusal } }
    set { lock.withLock { _refusal = newValue } }
  }
  var allowsPermissions: Bool {
    get { lock.withLock { _allowsPermissions } }
    set { lock.withLock { _allowsPermissions = newValue } }
  }

  /// What `sessions` becomes after each look at the live sessions alone, one list per look:
  /// a session moving under `drakar_wait`'s polls. A look that asks for ended sessions too,
  /// as resolving an id does, leaves it be.
  var liveThen: [[SessionRow]] {
    get { lock.withLock { _liveThen } }
    set { lock.withLock { _liveThen = newValue } }
  }
  /// How long each look at the live sessions takes, past the reach of cancellation: a look
  /// at the windows behind a main thread busy elsewhere.
  var lookStall: Duration? {
    get { lock.withLock { _lookStall } }
    set { lock.withLock { _lookStall = newValue } }
  }
  /// What `attentionItems` becomes after each `attention()`, one list per call.
  var attentionThen: [[AttentionItem]] {
    get { lock.withLock { _attentionThen } }
    set { lock.withLock { _attentionThen = newValue } }
  }

  /// Background sessions waiting on the person: listed only by `attention(includeBackground:
  /// true)`, after the others.
  var backgroundAttention: [AttentionItem] {
    get { lock.withLock { _backgroundAttention } }
    set { lock.withLock { _backgroundAttention = newValue } }
  }

  /// How many `changes()` streams are being read now.
  var changeListenerCount: Int { lock.withLock { _changeListeners.count } }

  /// Tells every `changes()` reader that `change` happened.
  func emit(_ change: SourceChange) {
    for continuation in lock.withLock({ Array(_changeListeners.values) }) {
      continuation.yield(change)
    }
  }

  /// Stores `transcript` as `id`'s and hands it to whoever follows `id`.
  func update(_ id: String, to transcript: Transcript) {
    let followers = lock.withLock {
      _transcripts[id] = transcript
      return _followers.values.filter { $0.id == id }.map(\.continuation)
    }
    for follower in followers { follower.yield(transcript) }
  }

  /// Ends every follow of `id` with `error`, as a session whose transcript went would.
  func endFollowing(_ id: String, throwing error: Error? = nil) {
    let followers = lock.withLock { _followers.values.filter { $0.id == id }.map(\.continuation) }
    for follower in followers { follower.finish(throwing: error) }
  }

  // MARK: Writes, settable per test

  private var _startedID = "new-session"
  private var _sendOutcome = SendOutcome.sent
  private var _writeError: SessionError?

  /// The id `start` and `delegate` return.
  var startedID: String {
    get { lock.withLock { _startedID } }
    set { lock.withLock { _startedID = newValue } }
  }
  var sendOutcome: SendOutcome {
    get { lock.withLock { _sendOutcome } }
    set { lock.withLock { _sendOutcome = newValue } }
  }
  /// When set, every write throws it after recording itself.
  var writeError: SessionError? {
    get { lock.withLock { _writeError } }
    set { lock.withLock { _writeError = newValue } }
  }

  // MARK: What the writes received

  private var _calls: [String] = []
  private var _started: StartRequest?
  private var _delegated: Delegated?
  private var _reviewed: Reviewed?
  private var _decision: PermissionDecision?
  private var _elicitationAnswer: ElicitationAnswer?
  private var _answered: RequestID?

  /// Each write, in order: `"start <folder> <prompt>"`, `"delegate <role> <prompt>"`,
  /// `"review <prompt>"`,
  /// `"send <id> <text>"`,
  /// `"interrupt <id>"`, `"stop <id>"`, `"end <id>"`, `"end reviewed <id>"`,
  /// `"permission <id> <raw requestID>"`,
  /// `"elicitation <id> <raw requestID>"`.
  var calls: [String] { lock.withLock { _calls } }
  /// The last request `start` received.
  var started: StartRequest? { lock.withLock { _started } }
  /// What `delegate` was handed.
  struct Delegated: Equatable {
    var choice: String? = nil
    var lead: String
    var role: String
    var prompt: String
    var readsUnasked: Bool
  }
  /// The last delegation received.
  var delegated: Delegated? { lock.withLock { _delegated } }
  /// What `review` was handed.
  struct Reviewed: Equatable {
    var lead: String
    var prompt: String
    var reviewers: ReviewerPick
    var readsUnasked: Bool
  }
  /// The last review received.
  var reviewed: Reviewed? { lock.withLock { _reviewed } }
  /// The last permission decision received.
  var decision: PermissionDecision? { lock.withLock { _decision } }
  /// The last elicitation answer received.
  var elicitationAnswer: ElicitationAnswer? { lock.withLock { _elicitationAnswer } }
  /// The request the last answer named, with its fingerprint.
  var answered: RequestID? { lock.withLock { _answered } }

  static let transcriptMissing = SessionError("No transcript for that session.")

  // MARK: SessionSource

  func sessions(includeEnded: Bool, endedLimit: Int) async -> [SessionRow] {
    if !includeEnded, let stall = lookStall {
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        DispatchQueue.global().asyncAfter(
          deadline: .now() + .milliseconds(Int(stall / .milliseconds(1)))
        ) { done.resume() }
      }
    }
    return lock.withLock {
      let answer = _sessions + (includeEnded ? Array(_ended.prefix(endedLimit)) : [])
      if !includeEnded, !_liveThen.isEmpty { _sessions = _liveThen.removeFirst() }
      return answer
    }
  }

  func detail(of id: String) async -> SessionDetail? { lock.withLock { _details[id] } }

  func attention(includeBackground: Bool) async -> [AttentionItem] {
    lock.withLock {
      let answer = _attention + (includeBackground ? _backgroundAttention : [])
      if !_attentionThen.isEmpty { _attention = _attentionThen.removeFirst() }
      return answer
    }
  }

  func transcript(of id: String) async throws -> Transcript {
    guard let transcript = lock.withLock({ _transcripts[id] }) else {
      throw Self.transcriptMissing
    }
    return transcript
  }

  func projects() async -> [ProjectRow] { lock.withLock { _projects } }
  func runner() async -> RunnerStatus? { lock.withLock { _runner } }
  func accounts() async -> [[String: JSONValue]] { lock.withLock { _accounts } }
  func workRefusal() async -> String? { lock.withLock { _refusal } }
  func permissionsAllowed() async -> Bool { lock.withLock { _allowsPermissions } }

  func start(_ request: StartRequest) async throws -> String {
    try record("start \(request.folder) \(request.prompt)") {
      _started = request
      return _startedID
    }
  }

  func delegate(lead: String, role: String, prompt: String, readsUnasked: Bool, choice: String?)
    async throws
    -> String
  {
    try record("delegate \(role) \(prompt)") {
      _delegated = Delegated(
        choice: choice, lead: lead, role: role, prompt: prompt, readsUnasked: readsUnasked)
      return _startedID
    }
  }

  /// What `review` answers.
  var reviewReport: String {
    get { lock.withLock { _reviewReport } }
    set { lock.withLock { _reviewReport = newValue } }
  }
  private var _reviewReport = #"{"panel":"panel-1","workers":[]}"#

  func review(lead: String, prompt: String, reviewers: ReviewerPick, readsUnasked: Bool)
    async throws -> String
  {
    try record("review \(prompt)") {
      _reviewed = Reviewed(
        lead: lead, prompt: prompt, reviewers: reviewers, readsUnasked: readsUnasked)
      return _reviewReport
    }
  }

  /// The session that took the place of each of these.
  var successors: [String: String] {
    get { lock.withLock { _successors } }
    set { lock.withLock { _successors = newValue } }
  }
  private var _successors: [String: String] = [:]

  func successor(of id: String) async -> String? { successors[id] }

  /// Allow writes as the source tells it; nil when it can't.
  var allowsWrites: Bool? {
    get { lock.withLock { _allowsWrites } }
    set { lock.withLock { _allowsWrites = newValue } }
  }
  private var _allowsWrites: Bool? = false

  func writesAllowed() async -> Bool? { allowsWrites }

  func send(to id: String, text: String, from author: PromptAuthor, answering askID: String?)
    async throws -> SendOutcome
  {
    try record("send \(id) \(text)") { _sendOutcome }
  }

  func interrupt(_ id: String) async throws {
    try record("interrupt \(id)") {}
  }

  func stop(_ id: String) async throws {
    try record("stop \(id)") {}
  }

  func changes() -> AsyncStream<SourceChange> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: SourceChange.self, bufferingPolicy: .bufferingNewest(1))
    let key = UUID()
    lock.withLock { _changeListeners[key] = continuation }
    continuation.onTermination = { [weak self] _ in
      self?.lock.withLock { _ = self?._changeListeners.removeValue(forKey: key) }
    }
    return stream
  }

  func follow(_ id: String) -> AsyncThrowingStream<Transcript, Error> {
    let (stream, continuation) = AsyncThrowingStream.makeStream(of: Transcript.self)
    let key = UUID()
    let current = lock.withLock {
      _followers[key] = (id, continuation)
      return _transcripts[id]
    }
    continuation.onTermination = { [weak self] _ in
      self?.lock.withLock { _ = self?._followers.removeValue(forKey: key) }
    }
    if let current {
      continuation.yield(current)
    } else {
      continuation.finish(throwing: Self.transcriptMissing)
    }
    return stream
  }

  func end(_ id: String, closingTab: Bool) async throws {
    try record(closingTab ? "end \(id) closing tab" : "end \(id)") {}
  }

  func endReviewedWorker(_ id: String) async throws {
    try record("end reviewed \(id)") {}
  }

  /// What `reloadConnectors` answers: a reload now unless a test says the turn runs.
  var reloadOutcome: ReloadOutcome {
    get { lock.withLock { _reloadOutcome } }
    set { lock.withLock { _reloadOutcome = newValue } }
  }
  private var _reloadOutcome = ReloadOutcome.reloaded

  func reloadConnectors(_ id: String, message: String?) async throws -> ReloadOutcome {
    try record("reload \(id)" + (message.map { " \($0)" } ?? "")) { _reloadOutcome }
  }

  /// The last file asked for, and what `openFile` answers.
  var openRequest: OpenFileRequest? { lock.withLock { _openRequest } }
  private var _openRequest: OpenFileRequest?
  var opened: OpenedFile? {
    get { lock.withLock { _opened } }
    set { lock.withLock { _opened = newValue } }
  }
  private var _opened: OpenedFile?

  func openFile(_ request: OpenFileRequest) async throws -> OpenedFile {
    try record("open \(request.path)") {
      _openRequest = request
      return _opened ?? OpenedFile(path: request.path, window: "/Users/me/app")
    }
  }

  func answer(_ id: String, requestID: RequestID, with decision: PermissionDecision)
    async throws
  {
    try record("permission \(id) \(requestID.raw)") {
      _answered = requestID
      _decision = decision
    }
  }

  func answer(_ id: String, requestID: RequestID, with answer: ElicitationAnswer) async throws {
    try record("elicitation \(id) \(requestID.raw)") {
      _answered = requestID
      _elicitationAnswer = answer
    }
  }

  func takeIntoWindow(_ id: String) async throws {
    try record("take \(id)") {}
  }

  /// Logs the call and keeps what it was handed, under the lock, then throws `writeError`
  /// if a test set one.
  private func record<T>(_ call: String, _ keep: () -> T) throws -> T {
    let (result, error) = lock.withLock {
      _calls.append(call)
      return (keep(), _writeError)
    }
    if let error { throw error }
    return result
  }
}

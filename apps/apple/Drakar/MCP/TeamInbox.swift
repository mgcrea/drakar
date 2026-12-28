import DrakarKit
import DrakarMCP
import Foundation
import Observation

struct TeamInbox {
  private var notes: [String] = []
  private(set) var cursor = 0

  // A second client repeating the same arguments cannot reuse an already claimed open call.
  private var claimed: [String] = []
  mutating func claim(_ candidates: [String]) -> Bool {
    guard let id = candidates.first(where: { !claimed.contains($0) }) else { return false }
    claimed.append(id)
    if claimed.count > 200 { claimed.removeFirst() }
    return true
  }

  /// What a relaunch keeps: the cursor, so that a number an agent remembers never stands for a
  /// later note; the latest notes, `read` saying when earlier ones are gone; and the calls
  /// claimed, so that one still open is not carried out twice.
  struct Stored: Codable, Equatable {
    var cursor: Int
    var notes: [String]
    var claimed: [String]
  }

  var stored: Stored? {
    guard cursor > 0 || !claimed.isEmpty else { return nil }
    return Stored(cursor: cursor, notes: notes.suffix(16), claimed: claimed)
  }

  init() {}

  init(_ stored: Stored?) {
    guard let stored else { return }
    notes = stored.notes
    cursor = max(stored.cursor, stored.notes.count)
    claimed = stored.claimed
  }

  // Keep the cursor monotonic across team changes, even when the lead remembers an old cursor.
  mutating func clear() {
    notes.removeAll()
  }

  /// `header` is Drakar's own words, and `text` its author's: only a header starts a line
  /// with `#`, so no note can pass for another, from the person say.
  mutating func post(_ header: String, text: String? = nil) {
    cursor += 1
    notes.append("#\(cursor) \(header)" + (text.map { " — " + Self.quoted($0) } ?? ""))
    if notes.count > 64 { notes.removeFirst() }
  }

  /// `text` with each line after its first marked as going on, and no control characters.
  static func quoted(_ text: String) -> String {
    text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .map { line in
        String(
          String.UnicodeScalarView(
            line.unicodeScalars.filter {
              $0 == "\t" || $0.properties.generalCategory != .control
            }))
      }
      .joined(separator: "\n  | ")
  }

  func read(after: Int) -> String {
    let oldest = cursor - notes.count
    let reset = after > cursor || after < oldest
    let page = notes.dropFirst(reset ? 0 : after - oldest).prefix(8)
    let next = (reset ? oldest : after) + page.count
    var status = "Cursor \(next) of \(cursor)."
    if reset { status += " Earlier notes unavailable." }
    if next < cursor { status += " More notes: read again with after \(next)." }
    return ([status] + page).joined(separator: "\n")
  }
}

struct TeamNote: Identifiable, Codable, Equatable {
  /// How a note that needed a response stopped needing it.
  enum Outcome {
    case answered
    /// The person dismissed it.
    case dismissed
    /// Nobody is left to read a response, or to give one.
    case left
  }

  var id = UUID()
  let sender: UUID
  let recipients: [UUID]
  let senderName: String
  let isPersons: Bool
  let kind: String
  let text: String
  var date = Date()
  let replyTo: UUID?
  var outcome: Outcome?
  var resolved: Bool { outcome != nil }
  var asks: Bool { kind == "question" || kind == "blocker" }
  var needsResponse: Bool { asks || kind == "directive" }
  var answeredBy: Set<UUID> = []
  var isAnsweredByAll: Bool { Set(recipients).isSubset(of: answeredBy) }
  /// Who asks what, for the person.
  var asked: String { String(localized: "\(senderName) asks: \(text)") }

  /// Not `outcome`: only an open note is kept between launches.
  private enum CodingKeys: String, CodingKey {
    case id, sender, recipients, senderName, isPersons, kind, text, date, replyTo, answeredBy
  }
}

@Observable final class TeamActivity {
  private(set) var notes: [TeamNote] = [] { didSet { revision += 1 } }
  /// Moves with the notes, for who holds a copy of them.
  private(set) var revision = 0
  private(set) var unread = 0
  var pending: [TeamNote] { notes.filter { $0.asks && !$0.resolved } }
  /// The tabs the notes name. Weak: a closed one is nobody to ask, nor to answer.
  private struct Member { weak var tab: ProjectSession? }
  private var members: [UUID: Member] = [:]

  /// The asks, oldest first, with their sender at work, waiting, and nobody asked at work to
  /// answer. A sender whose own turn is over waits no more, and says what stopped it in its
  /// reply.
  fileprivate var unheardAsks: [TeamNote] {
    pending.filter { note in
      members[note.sender]?.tab?.isPastReadingNotes == false
        && note.recipients.allSatisfy { members[$0]?.tab?.isPastReadingNotes != false }
    }
  }
  /// The asks the person was alerted to, once each.
  @ObservationIgnored var alertedAsks: Set<UUID> = []

  func know(_ tabs: [ProjectSession]) {
    for tab in tabs where members[tab.memberID]?.tab !== tab {
      members[tab.memberID] = Member(tab: tab)
    }
  }
  /// Whether `id` asked something, or was asked something, still unanswered. A directive it
  /// never acknowledged does not count: a worker whose turn is over reads no more notes, and
  /// would stay open for good.
  func needsWorker(_ id: UUID) -> Bool {
    pending.contains { $0.sender == id || $0.recipients.contains(id) }
  }

  /// `id`'s tab is gone. Nobody would read an answer to what it asked, nor acknowledge a
  /// directive for it. A question put to it stays: the person can answer that.
  func memberLeft(_ id: UUID) {
    for index in notes.indices where notes[index].needsResponse && !notes[index].resolved {
      if notes[index].sender == id {
        notes[index].outcome = .left
      } else if !notes[index].asks, notes[index].recipients.contains(id) {
        notes[index].answeredBy.insert(id)
        if notes[index].isAnsweredByAll { notes[index].outcome = .left }
      }
    }
  }

  /// The notes a relaunch keeps.
  var outstanding: [TeamNote] {
    notes.filter { $0.needsResponse && !$0.resolved }
  }

  func restore(_ notes: [TeamNote]) { self.notes = notes }

  /// Everyone else has left (`memberLeft`).
  func keepMembers(_ present: Set<UUID>) {
    let named = Set(notes.flatMap { [$0.sender] + $0.recipients })
    for id in named.subtracting(present) { memberLeft(id) }
  }

  func dismiss(_ id: UUID) -> Bool {
    guard let index = notes.firstIndex(where: { $0.id == id }), notes[index].asks,
      !notes[index].resolved
    else { return false }
    notes[index].outcome = .dismissed
    return true
  }

  func markRead() { unread = 0 }
  func clear() {
    notes.removeAll()
    alertedAsks = []
    markRead()
  }

  func post(
    sender: ProjectSession, targets: [ProjectSession], kind: String, text: String,
    replyTo: UUID?, human: Bool = false
  ) throws -> UUID {
    let name = human ? "You" : (sender.workerRole == nil ? "Lead" : sender.displayTitle)
    let note = TeamNote(
      sender: sender.memberID, recipients: targets.map(\.memberID), senderName: name,
      isPersons: human,
      kind: kind, text: text, replyTo: replyTo)
    var updated = notes
    if let replyTo {
      if let original = updated.first(where: { $0.id == replyTo }), original.resolved,
        human || original.recipients.contains(sender.memberID)
      {
        throw SessionError(resolution(of: original, to: sender))
      }
      guard let index = updated.firstIndex(where: { $0.id == replyTo }),
        targets.count == 1, updated[index].sender == targets.first?.memberID,
        updated[index].needsResponse,
        human || updated[index].recipients.contains(sender.memberID),
        updated[index].asks ? kind == "answer" : kind == "ack",
        !updated[index].answeredBy.contains(sender.memberID)
      else {
        throw SessionError(
          "That note cannot be answered this way. Send kind answer to a question or blocker, or "
            + "ack to a directive, once, to the member that sent it to you.")
      }
      updated[index].answeredBy.insert(sender.memberID)
      if updated[index].asks || updated[index].isAnsweredByAll {
        updated[index].outcome = .answered
      }
    }
    if notes.count >= 256 {
      // A directive goes before a post is refused, or acknowledging one could be.
      guard
        let index = updated.firstIndex(where: { !$0.needsResponse || $0.resolved })
          ?? updated.firstIndex(where: { !$0.asks })
      else {
        throw SessionError("Resolve an outstanding team note before posting another.")
      }
      updated.remove(at: index)
    }
    updated.append(note)
    know([sender] + targets)
    notes = updated
    if !human { unread += 1 }
    let link = replyTo.map { " replying to \($0.uuidString)" } ?? ""
    let author =
      human ? Self.person : "\(sender.workerRole ?? "lead") \(sender.memberID.uuidString)"
    for target in targets {
      target.teamInbox.post("\(kind) \(note.id.uuidString) from \(author)\(link)", text: text)
    }
    return note.id
  }

  /// Drakar's own word to `lead` on what became of `worker`, which reads as nobody else's.
  func announce(_ text: String, about worker: ProjectSession, to lead: ProjectSession) {
    if notes.count >= 256, let index = notes.firstIndex(where: { !$0.needsResponse || $0.resolved })
    {
      notes.remove(at: index)
    }
    let note = TeamNote(
      sender: worker.memberID, recipients: [lead.memberID], senderName: "Drakar",
      isPersons: false, kind: "update", text: text, replyTo: nil)
    notes.append(note)
    unread += 1
    lead.teamInbox.post(
      "update from Drakar about \(worker.workerRole ?? "worker") \(worker.memberID.uuidString)",
      text: text)
  }

  /// The person, as an inbox names them.
  static let person = "user via team inbox"

  /// Why `note` takes no more responses, with the answer it got: but another worker's is kept
  /// from a panel's reviewer, who works without the others'.
  private func resolution(of note: TeamNote, to member: ProjectSession) -> String {
    switch note.outcome {
    case .dismissed: return "The person dismissed that \(note.kind). It needs no answer."
    case .left: return "That \(note.kind) needs no response: its member has left the team."
    case .answered, nil: break
    }
    guard note.asks, let answer = notes.last(where: { $0.replyTo == note.id }),
      member.panelSeat == nil || answer.isPersons || answer.sender == member.teamLeadTab
    else {
      return "That \(note.kind) is already resolved."
    }
    let author = answer.isPersons ? "the person" : answer.senderName
    return "That \(note.kind) was already answered by \(author): \(TeamInbox.quoted(answer.text))"
  }
}

extension Project {
  func teamMembers(for lead: ProjectSession) -> [ProjectSession] {
    SessionMCPSource.members(lead, in: sessions)
  }

  func postTeamNote(from lead: ProjectSession, to: UUID?, text: String, replyingTo: UUID?) throws {
    let members = teamMembers(for: lead)
    let targets = members.filter {
      ($0 !== lead || replyingTo != nil) && (to == nil || $0.memberID == to)
    }
    guard !targets.isEmpty else { throw SessionError("No matching teammate is available.") }
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 2048
    else {
      throw SessionError("Enter a note of up to 2048 UTF-8 bytes.")
    }
    // Read before: with the log full, answering a note can be what drops it.
    let asked = lead.teamActivity.notes.first { $0.id == replyingTo }
    let id = try lead.teamActivity.post(
      sender: lead, targets: targets, kind: replyingTo == nil ? "update" : "answer", text: text,
      replyTo: replyingTo, human: true)
    // Another's question may be what waits now.
    teamAskChanged(by: lead)
    guard let asked else { return }
    // Those asked, the lead mostly, learn what the person decided rather than answer too.
    for member in members where asked.recipients.contains(member.memberID) {
      member.teamInbox.post(
        "answer \(id.uuidString) from \(TeamActivity.person) to \(asked.sender.uuidString)"
          + " replying to \(asked.id.uuidString), copied to you",
        text: text)
    }
  }

  /// The person needs no answer given to `note`: its sender, and those it asked, are told.
  func dismissTeamNote(_ note: TeamNote, of lead: ProjectSession) {
    guard lead.teamActivity.dismiss(note.id) else { return }
    teamAskChanged(by: lead)
    for member in teamMembers(for: lead)
    where member.memberID == note.sender || note.recipients.contains(member.memberID) {
      member.teamInbox.post(
        "dismissed \(note.id.uuidString) from \(TeamActivity.person)",
        text: "The person dismissed this \(note.kind). Do not wait for an answer.")
    }
  }

  /// What `item`'s next prompt carries for its team. The notes of a team it leads no more go,
  /// unless workers of that team are open still: theirs is the inbox they go on writing to.
  func teamInstructions(for item: ProjectSession, text: String, store: TeamStore = .shared)
    -> String?
  {
    let instructions = item.teamInstructions(
      for: text, store: store, router: { self.workerRouter(item.session.folder) })
    if teamMembers(for: item).count <= 1 {
      if let team = item.notesTeam, team != item.teamID {
        item.teamInbox.clear()
        item.teamActivity.clear()
      }
      item.notesTeam = item.teamID
    }
    return instructions
  }

  /// `item`, of a team, asked something or stopped reading what it is asked: the person is
  /// told when that leaves a teammate waiting on nobody but them.
  func teamAskChanged(by item: ProjectSession) {
    let leadID = item.teamLeadTab ?? item.memberID
    guard !isStopped, let lead = sessions.first(where: { $0.memberID == leadID }) else { return }
    // A tab may have taken another's place since, under the same ID (`carryTeam`).
    lead.teamActivity.know(teamMembers(for: lead))
    Attention.shared.teammateAsked(lead, in: self)
  }

  /// `item` is going from this window: its lead waits on nothing from it any more.
  func leaveTeam(_ item: ProjectSession) {
    guard let leadID = item.teamLeadTab else { return }
    sessions.first { $0.memberID == leadID }?.teamActivity.memberLeft(item.memberID)
  }
}

extension ProjectSession {
  /// The sessions its workers may name as the one that started them: moved to another
  /// provider, the one it was, till its new one is known (`relinkChildren`).
  var startingIDs: Set<String> {
    Set([sessionID].compactMap(\.self) + earlier.compactMap(\.target?.sessionID))
  }

  /// Its turn is over: it reads its inbox only once a message, or a background task's end,
  /// starts another.
  var isPastReadingNotes: Bool {
    !session.status.isRunning && !session.status.isWaitingOnPerson && session.phase != .starting
  }

  /// The asks of teammates that only the person can still answer: this lead's turn is over too.
  var asksForPerson: [TeamNote] {
    let asks = teamActivity.unheardAsks
    return asks.isEmpty || !isPastReadingNotes ? [] : asks
  }

  /// The oldest of `asksForPerson`, in words.
  var teammateAsk: String? { asksForPerson.first?.asked }
}

extension SessionMCPSource: TeamSource, TeamWaitSource {
  /// The lead, and the open workers it delegated, whichever team it was leading then: the
  /// person picking another, or Solo, cuts off nobody at work. Nobody for a session that never
  /// led a team. One that did reads its inbox still, once its last worker is gone.
  @MainActor static func members(_ lead: ProjectSession, in tabs: [ProjectSession])
    -> [ProjectSession]
  {
    guard tabs.contains(where: { $0 === lead }), lead.startedBy == nil, !lead.isWatching
    else { return [] }
    let ids = lead.startingIDs
    guard !ids.isEmpty else { return [] }
    let members = tabs.filter {
      $0 === lead
        || ($0.teamLeadTab == lead.memberID && $0.delegatedTeam != nil
          && $0.startedBy.map { ids.contains($0.sessionID) } == true && !$0.isWatching)
    }
    let hasLed = lead.teamID != nil || members.count > 1 || lead.teamInbox.stored != nil
    return hasLed ? members : []
  }

  @MainActor private func caller(member: UUID, arguments: JSONValue, waiting: Bool) async throws
    -> (Project, ProjectSession)
  {
    var poll = CallerPoll(waiting ? "wait" : "team")
    repeat {
      try Task.checkCancellation()
      for project in openSessions.projects.values where project.runner == nil {
        poll.isAwaited = project.isAwaitingTeam(of: member)
        if poll.isAwaited { break }
        guard let sender = project.sessions.first(where: { $0.memberID == member }),
          !sender.isWatching
        else { continue }
        poll.sawTab = true
        let calls = StartedSession.pendingTeamCalls(
          in: sender.session.transcript, arguments: arguments, waiting: waiting)
        guard !calls.isEmpty else { continue }
        guard sender.teamInbox.claim(calls) else {
          poll.report(.duplicate)
          throw SessionError("That team call has already been handled.")
        }
        poll.report(.claimed)
        return (project, sender)
      }
      #if DEBUG
        try onCallerMiss?()
      #endif
    } while try await poll.retry()
    poll.report(poll.sawTab ? .noMatchingCall : .noEligibleTab)
    if poll.isAwaited { throw SessionError(CallerPoll.awaited) }
    throw SessionError(
      poll.sawTab
        ? "Could not confirm the team call yet. Check the member ID and retry."
        : "No open tab has that member ID: it was closed, or the ID is an old one. "
          + "Check it against your newest team instructions.")
  }

  @MainActor func teamReader(member: UUID, after: Int, arguments: JSONValue) async throws
    -> TeamReader
  {
    let (project, sender) = try await caller(member: member, arguments: arguments, waiting: true)
    return { @MainActor [weak project, weak sender] in
      guard let project, let sender,
        let lead = project.sessions.first(where: {
          $0.memberID == (sender.teamLeadTab ?? sender.memberID)
        }),
        project.teamMembers(for: lead).contains(where: { $0 === sender })
      else { throw SessionError("This team is no longer active.") }
      return sender.teamInbox.cursor == after ? nil : sender.teamInbox.read(after: after)
    }
  }

  @MainActor func team(_ request: TeamRequest) async throws -> String {
    let (project, sender) = try await caller(
      member: request.member, arguments: request.arguments, waiting: false)
    let answer = try Self.exchange(request, from: sender, in: project.sessions)
    if request.kind != nil { project.teamAskChanged(by: sender) }
    return answer
  }

  @MainActor static func exchange(
    _ request: TeamRequest, from sender: ProjectSession, in tabs: [ProjectSession]
  ) throws -> String {
    guard let lead = tabs.first(where: { $0.memberID == (sender.teamLeadTab ?? sender.memberID) })
    else {
      throw SessionError("The lead no longer has this team open.")
    }
    let members = Self.members(lead, in: tabs)
    guard members.contains(where: { $0 === sender }) else {
      throw SessionError("You are outside this team.")
    }
    // A panel's reviewers and the other workers do not see or write to each other.
    let roster = members.filter {
      $0 === lead || $0 === sender || sender === lead
        || (sender.panelSeat == nil && $0.panelSeat == nil)
    }
    var lines = roster.map {
      "\($0.workerRole ?? "lead") \($0.memberID.uuidString) · \($0.session.agent.shortName) · \($0.sessionID ?? "starting")"
    }
    if let to = request.to, let kind = request.kind, let text = request.text {
      guard sender === lead || (kind != "directive" && to != "all") else {
        throw SessionError("Only the lead can broadcast or issue directives.")
      }
      let targets = roster.filter {
        $0 !== sender
          && (to == "all" || (to == "lead" && $0 === lead) || UUID(uuidString: to) == $0.memberID)
      }
      guard !targets.isEmpty else { throw SessionError("No matching teammate. Check the roster.") }
      let id = try lead.teamActivity.post(
        sender: sender, targets: targets, kind: kind, text: text, replyTo: request.replyTo)
      lines.append("Posted \(id.uuidString) to \(targets.count) inbox(es).")
      let idle = targets.filter(\.isPastReadingNotes)
      if !idle.isEmpty {
        lines.append(
          "Not at work, so not reading notes: \(idle.map(\.memberID.uuidString).joined(separator: ", "))."
            + (sender === lead ? " Use drakar_send_message to reach them." : ""))
      }
    }
    lines.append(sender.teamInbox.read(after: request.after))
    return lines.joined(separator: "\n")
  }
}

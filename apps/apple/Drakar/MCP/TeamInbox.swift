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

  // Keep the cursor monotonic across team changes, even when the lead remembers an old cursor.
  mutating func clear() {
    notes.removeAll()
  }

  mutating func post(_ note: String) {
    cursor += 1
    notes.append("#\(cursor) \(note)")
    if notes.count > 64 { notes.removeFirst() }
  }

  func read(after: Int) -> String {
    let oldest = cursor - notes.count
    let reset = after > cursor || after < oldest
    let page = notes.dropFirst(reset ? 0 : after - oldest).prefix(8)
    let next = (reset ? oldest : after) + page.count
    return (["Cursor \(next) of \(cursor)." + (reset ? " Earlier notes unavailable." : "")] + page)
      .joined(separator: "\n")
  }
}

struct TeamNote: Identifiable {
  let id = UUID()
  let sender: UUID
  let recipients: [UUID]
  let senderName: String
  let kind: String
  let text: String
  let date = Date()
  let replyTo: UUID?
  var resolved = false
  var asks: Bool { kind == "question" || kind == "blocker" }
  var needsResponse: Bool { asks || kind == "directive" }
  var answeredBy: Set<UUID> = []
}

@Observable final class TeamActivity {
  private(set) var notes: [TeamNote] = []
  private(set) var unread = 0
  var pending: [TeamNote] { notes.filter { $0.asks && !$0.resolved } }
  func needsWorker(_ id: UUID) -> Bool {
    notes.contains {
      !$0.resolved && $0.needsResponse
        && ($0.sender == id || ($0.recipients.contains(id) && !$0.answeredBy.contains(id)))
    }
  }

  func markRead() { unread = 0 }
  func clear() {
    notes.removeAll()
    markRead()
  }

  func post(
    sender: ProjectSession, targets: [ProjectSession], kind: String, text: String,
    replyTo: UUID?, human: Bool = false
  ) throws -> UUID {
    let name = human ? "You" : (sender.workerRole == nil ? "Lead" : sender.displayTitle)
    let note = TeamNote(
      sender: sender.id, recipients: targets.map(\.id), senderName: name,
      kind: kind, text: text, replyTo: replyTo)
    var updated = notes
    if let replyTo {
      guard let index = updated.firstIndex(where: { $0.id == replyTo }),
        targets.count == 1, updated[index].sender == targets.first?.id,
        !updated[index].resolved, updated[index].needsResponse,
        human || updated[index].recipients.contains(sender.id),
        updated[index].asks ? kind == "answer" : kind == "ack",
        !updated[index].answeredBy.contains(sender.id)
      else {
        throw SessionError("That note cannot be answered by this member or is already resolved.")
      }
      updated[index].answeredBy.insert(sender.id)
      let original = updated[index]
      updated[index].resolved =
        original.asks || Set(original.recipients).isSubset(of: original.answeredBy)
    }
    if notes.count >= 256 {
      guard let index = updated.firstIndex(where: { !$0.needsResponse || $0.resolved }) else {
        throw SessionError("Resolve an outstanding team note before posting another.")
      }
      updated.remove(at: index)
    }
    updated.append(note)
    notes = updated
    if !human { unread += 1 }
    let link = replyTo.map { " replying to \($0.uuidString)" } ?? ""
    let author =
      human ? "user via team inbox" : "\(sender.workerRole ?? "lead") \(sender.id.uuidString)"
    for target in targets {
      target.teamInbox.post("\(kind) \(note.id.uuidString) from \(author)\(link) — \(text)")
    }
    return note.id
  }
}

extension Project {
  func teamMembers(for lead: ProjectSession) -> [ProjectSession] {
    SessionMCPSource.members(lead, in: sessions)
  }

  func postTeamNote(from lead: ProjectSession, to: UUID?, text: String, replyingTo: UUID?) throws {
    let members = teamMembers(for: lead)
    let targets = members.filter {
      ($0 !== lead || replyingTo != nil) && (to == nil || $0.id == to)
    }
    guard !targets.isEmpty else { throw SessionError("No matching teammate is available.") }
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 2048
    else {
      throw SessionError("Enter a note of up to 2048 UTF-8 bytes.")
    }
    _ = try lead.teamActivity.post(
      sender: lead, targets: targets, kind: replyingTo == nil ? "update" : "answer", text: text,
      replyTo: replyingTo, human: true)
  }
}

extension SessionMCPSource: TeamSource, TeamWaitSource {
  @MainActor static func members(_ lead: ProjectSession, in tabs: [ProjectSession])
    -> [ProjectSession]
  {
    guard tabs.contains(where: { $0 === lead }), let team = lead.teamID,
      lead.startedBy == nil, !lead.isWatching, let session = lead.sessionID
    else { return [] }
    return tabs.filter {
      $0 === lead
        || ($0.teamLeadTab == lead.id && $0.delegatedTeam == team
          && $0.startedBy?.sessionID == session && !$0.isWatching)
    }
  }

  @MainActor private func caller(member: UUID, arguments: JSONValue, waiting: Bool) async throws
    -> (Project, ProjectSession)
  {
    var poll = CallerPoll(waiting ? "wait" : "team")
    repeat {
      try Task.checkCancellation()
      for project in openSessions.projects.values where project.runner == nil {
        guard let sender = project.sessions.first(where: { $0.id == member }),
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
    throw SessionError("Could not confirm the team call yet. Check the member ID and retry.")
  }

  @MainActor func teamReader(member: UUID, after: Int, arguments: JSONValue) async throws
    -> TeamReader
  {
    let (project, sender) = try await caller(member: member, arguments: arguments, waiting: true)
    let team = sender.delegatedTeam ?? sender.teamID
    return { @MainActor [weak project, weak sender] in
      guard let project, let sender,
        let lead = project.sessions.first(where: { $0.id == (sender.teamLeadTab ?? sender.id) }),
        lead.teamID == team, project.teamMembers(for: lead).contains(where: { $0 === sender })
      else { throw SessionError("This team is no longer active.") }
      return sender.teamInbox.cursor == after ? nil : sender.teamInbox.read(after: after)
    }
  }

  @MainActor func team(_ request: TeamRequest) async throws -> String {
    let (project, sender) = try await caller(
      member: request.member, arguments: request.arguments, waiting: false)
    return try Self.exchange(request, from: sender, in: project.sessions)
  }

  @MainActor static func exchange(
    _ request: TeamRequest, from sender: ProjectSession, in tabs: [ProjectSession]
  ) throws -> String {
    guard let lead = tabs.first(where: { $0.id == (sender.teamLeadTab ?? sender.id) }) else {
      throw SessionError("The lead no longer has this team open.")
    }
    let members = Self.members(lead, in: tabs)
    guard members.contains(where: { $0 === sender }) else {
      throw SessionError("You are outside this team.")
    }
    var lines = members.map {
      "\($0.workerRole ?? "lead") \($0.id.uuidString) · \($0.session.agent.shortName) · \($0.sessionID ?? "starting")"
    }
    if let to = request.to, let kind = request.kind, let text = request.text {
      guard sender === lead || (kind != "directive" && to != "all") else {
        throw SessionError("Only the lead can broadcast or issue directives.")
      }
      let targets = members.filter {
        $0 !== sender
          && (to == "all" || (to == "lead" && $0 === lead) || UUID(uuidString: to) == $0.id)
      }
      guard !targets.isEmpty else { throw SessionError("No matching teammate. Check the roster.") }
      let id = try lead.teamActivity.post(
        sender: sender, targets: targets, kind: kind, text: text, replyTo: request.replyTo)
      lines.append("Posted \(id.uuidString) to \(targets.count) inbox(es).")
    }
    lines.append(sender.teamInbox.read(after: request.after))
    return lines.joined(separator: "\n")
  }
}

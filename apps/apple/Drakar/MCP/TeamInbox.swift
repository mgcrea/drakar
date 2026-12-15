import DrakarKit
import DrakarMCP
import Foundation

struct TeamInbox {
  private var notes: [String] = []
  private var cursor = 0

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

extension SessionMCPSource: TeamSource {
  @MainActor func team(_ request: TeamRequest) async throws -> String {
    let deadline = ContinuousClock.now + Self.callerLimit
    repeat {
      try Task.checkCancellation()
      for project in openSessions.projects.values where project.runner == nil {
        guard let sender = project.sessions.first(where: { $0.id == request.member }),
          !sender.isWatching,
          StartedSession.hasTeamCall(in: sender.session.transcript, arguments: request.arguments)
        else { continue }
        return try Self.exchange(request, from: sender, in: project.sessions)
      }
      try await Task.sleep(for: .milliseconds(50))
    } while ContinuousClock.now < deadline
    throw SessionError("No matching team call in your open tab.")
  }

  @MainActor static func exchange(
    _ request: TeamRequest, from sender: ProjectSession, in tabs: [ProjectSession]
  ) throws -> String {
    let leadID = sender.teamLeadTab ?? sender.id
    guard let lead = tabs.first(where: { $0.id == leadID }), let team = lead.teamID,
      lead.startedBy == nil, !lead.isWatching, let session = lead.sessionID
    else { throw SessionError("The lead no longer has this team open.") }
    let members = tabs.filter {
      $0 === lead
        || ($0.teamLeadTab == leadID && $0.delegatedTeam == team
          && $0.startedBy?.sessionID == session && !$0.isWatching)
    }
    guard members.contains(where: { $0 === sender }) else {
      throw SessionError("You are outside this team.")
    }
    func label(_ tab: ProjectSession) -> String {
      "\(tab.workerRole ?? "lead") \(tab.id.uuidString)"
    }
    var lines = members.map {
      "\(label($0)) · \($0.session.agent.shortName) · \($0.sessionID ?? "starting")"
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
      for target in targets {
        target.teamInbox.post("\(kind) from \(label(sender)) — \(text)")
      }
      lines.append("Posted to \(targets.count) inbox(es).")
    }
    lines.append(sender.teamInbox.read(after: request.after))
    return lines.joined(separator: "\n")
  }
}

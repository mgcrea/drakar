import DrakarKit
import DrakarMCP
import DrakarRemote
import Foundation

/// What the phone reads and does of teams (docs/remote.md, Teams): the person's side of them,
/// apart from `SessionSource` since no agent's tool has it.
nonisolated protocol RemoteTeamSource: Sendable {
  /// The teams set up here, and the one new sessions lead.
  @MainActor func teamChoices() -> (teams: [AgentTeam], defaultID: UUID?)
  @MainActor func team(of id: String) throws -> WireTeam
  /// As the composer's Team menu picks it, told to the lead with its next prompt.
  @MainActor func setTeam(_ team: UUID?, of id: String) throws
  /// As the Team Inbox leaves a note: to `member`, or to everyone.
  @MainActor func postNote(_ text: String, to member: UUID?, in id: String) throws
  @MainActor func answerNote(_ note: UUID, with text: String, in id: String) throws
  @MainActor func dismissNote(_ note: UUID, in id: String) throws
}

nonisolated enum RemoteTeams {
  /// The latest notes sent beside those that wait, as many as the Mac's own inbox shows.
  static let recentLimit = 30
  /// The waiting ones sent, the oldest first.
  static let waitingLimit = 50

  static let changed = String(localized: "That team isn't there any more.")
  static let settled = String(localized: "That question no longer waits for an answer.")

  /// A team, a member or a note as the phone names it.
  static func id(_ text: String) throws -> UUID {
    guard let id = UUID(uuidString: text) else { throw SessionError(changed) }
    return id
  }

  @MainActor static func choice(_ team: AgentTeam) -> WireTeamChoice {
    WireTeamChoice(
      id: team.id.uuidString, name: team.shownName,
      roles: DelegateRole.allCases.compactMap { role in
        team.worker(for: role.rawValue).map { worker in
          WireTeamChoice.Role(
            name: role.rawValue, isAlways: worker.mode == .preferred,
            workers: ([worker] + worker.fallbacks).map(\.reviewName))
        }
      })
  }

  /// `lead`'s team as its inbox shows it.
  @MainActor static func team(
    of lead: ProjectSession, members: [ProjectSession], team: AgentTeam?
  ) -> WireTeam {
    let activity = lead.teamActivity
    let waiting = activity.pending
    let waitingIDs = Set(waiting.map(\.id))
    let titles = Dictionary(
      members.map { ($0.memberID, $0.displayTitle) }, uniquingKeysWith: { first, _ in first })
    func recipients(_ note: TeamNote) -> String {
      guard note.recipients.count == 1, let id = note.recipients.first else {
        return String(localized: "\(note.recipients.count) members")
      }
      if id == lead.memberID { return String(localized: "Lead") }
      return titles[id] ?? String(localized: "a former member")
    }
    func wire(_ note: TeamNote) -> WireTeamNote {
      WireTeamNote(
        id: note.id.uuidString, kind: WireTeamNote.Kind(rawValue: note.kind) ?? .unknown,
        sender: note.senderName, senderID: note.isPersons ? nil : note.sender.uuidString,
        recipients: recipients(note), text: note.text, date: note.date,
        outcome: note.outcome.map {
          switch $0 {
          case .answered: .answered
          case .dismissed: .dismissed
          case .left: .left
          }
        })
    }
    return WireTeam(
      teamID: team?.id.uuidString,
      members: members.filter { $0 !== lead }.map { member in
        WireTeamMember(
          id: member.memberID.uuidString, sessionID: member.listedID, title: member.displayTitle,
          agent: WireAgent(rawValue: member.session.agent.rawValue) ?? .unknown,
          role: member.workerRole)
      },
      waiting: waiting.prefix(waitingLimit).map(wire),
      recent: activity.notes.filter { !waitingIDs.contains($0.id) }.suffix(recentLimit).map(wire))
  }

  static func mark(_ mark: TeamMark) -> WireTeamMark {
    WireTeamMark(
      name: mark.name, workers: mark.workers, waiting: mark.waiting, revision: mark.revision)
  }
}

extension AgentTeam {
  /// The name as the person reads it.
  var shownName: String {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? String(localized: "Untitled Team") : name
  }
}

extension ProjectSession {
  /// Whether the composer offers it a team to lead.
  var offersTeam: Bool {
    !session.isOnRunner && !session.readsOnly && startedBy == nil && reviewOf == nil
  }
}

extension Project {
  /// The members that workers still open name as their lead, whether or not it leads a team now.
  var leadsWithWorkers: Set<UUID> {
    Set(sessions.compactMap { $0.delegatedTeam == nil ? nil : $0.teamLeadTab })
  }
}

extension SessionMCPSource: RemoteTeamSource {
  /// `item`'s place at the head of a team, for its row; nil when it can lead none, or when
  /// none is set up and none of its workers are left. Members are looked up only for one that
  /// has workers: every row is read each time one moves.
  @MainActor func teamMark(
    of item: ProjectSession, in project: Project, leads: Set<UUID>? = nil
  ) -> TeamMark? {
    guard item.offersTeam, !item.isWatching, !item.session.isReadOnly,
      item.session.heldElsewhere == nil
    else { return nil }
    let activity = item.teamActivity
    let workers =
      (leads ?? project.leadsWithWorkers).contains(item.memberID)
      ? project.teamMembers(for: item).filter { $0 !== item } : []
    guard !teamStore.teams.isEmpty || !workers.isEmpty else { return nil }
    var hasher = Hasher()
    hasher.combine(item.teamID)
    hasher.combine(activity.revision)
    for worker in workers {
      hasher.combine(worker.memberID)
      hasher.combine(worker.listedID)
      hasher.combine(worker.displayTitle)
    }
    return TeamMark(
      name: teamStore.teams.first { $0.id == item.teamID }?.shownName, workers: workers.count,
      waiting: activity.pending.count, revision: hasher.finalize())
  }

  /// Refuses a team that is not set up here any more.
  @MainActor func checkTeam(_ id: UUID) throws {
    guard teamStore.teams.contains(where: { $0.id == id }) else {
      throw SessionError(RemoteTeams.changed)
    }
  }

  @MainActor func teamChoices() -> (teams: [AgentTeam], defaultID: UUID?) {
    (teamStore.teams, teamStore.defaultTeam?.id)
  }

  @MainActor private func lead(_ id: String) throws -> (project: Project, item: ProjectSession) {
    guard let (project, item) = openSessions.locate(id) else {
      throw SessionError(String(localized: "This session isn't open on your Mac any more."))
    }
    guard teamMark(of: item, in: project) != nil else {
      throw SessionError(String(localized: "This session leads no team."))
    }
    return (project, item)
  }

  @MainActor func team(of id: String) throws -> WireTeam {
    let (project, item) = try lead(id)
    return RemoteTeams.team(
      of: item, members: project.teamMembers(for: item),
      team: teamStore.teams.first { $0.id == item.teamID })
  }

  @MainActor func setTeam(_ team: UUID?, of id: String) throws {
    let (_, item) = try lead(id)
    if let team { try checkTeam(team) }
    item.teamID = team
  }

  @MainActor func postNote(_ text: String, to member: UUID?, in id: String) throws {
    let (project, item) = try lead(id)
    try project.postTeamNote(from: item, to: member, text: text, replyingTo: nil)
  }

  @MainActor func answerNote(_ note: UUID, with text: String, in id: String) throws {
    let (project, item) = try lead(id)
    guard let asked = item.teamActivity.notes.first(where: { $0.id == note }) else {
      throw SessionError(RemoteTeams.settled)
    }
    try project.postTeamNote(from: item, to: asked.sender, text: text, replyingTo: note)
  }

  @MainActor func dismissNote(_ note: UUID, in id: String) throws {
    let (project, item) = try lead(id)
    guard let asked = item.teamActivity.pending.first(where: { $0.id == note }) else {
      throw SessionError(RemoteTeams.settled)
    }
    project.dismissTeamNote(asked, of: item)
  }
}

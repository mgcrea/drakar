import DrakarRemote
import SwiftUI

/// The team a session leads, as the Mac's Team Inbox: which one, what waits on an answer, who
/// is on it, the latest notes, and a note to leave. Nothing here starts a turn. Teams are set
/// up on the Mac.
struct TeamView: View {
  let sessionID: String
  /// Shows a member's session, once this sheet is gone.
  let open: (String) -> Void
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  /// Nil until the Mac said which there are.
  @State private var choices: [WireTeamChoice]?

  private var session: WireSession? { model.sessions.first { $0.id == sessionID } }
  private var team: WireTeam? { model.teams[sessionID] }

  /// What asks for the team again: its mark moving, and a connection that comes back.
  private struct Reading: Hashable {
    var mark: WireTeamMark?
    var isOpen: Bool
  }

  var body: some View {
    NavigationStack {
      List {
        Group {
          ConnectionBanner()
          if let session, session.team != nil {
            if let team {
              TeamPicker(session: session, team: team, choices: choices)
              waiting(team)
              members(team)
              if !team.members.isEmpty { note(team) }
              recent(team)
            } else if let refusal = model.refusals[AppModel.teamLoadKey(sessionID)] {
              Text(refusal).foregroundStyle(.secondary)
            } else {
              ProgressView().frame(maxWidth: .infinity)
            }
          } else {
            Text("This session leads no team now.").foregroundStyle(.secondary)
          }
        }
        .listRowBackground(Color.row)
      }
      .grounded()
      .navigationTitle("Team")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
      }
      .task(id: Reading(mark: session?.team, isOpen: model.status == .open)) {
        guard model.status == .open else { return }
        await model.loadTeam(sessionID)
      }
      .task(id: model.status == .open) {
        guard model.status == .open, let found = await model.teamChoices() else { return }
        choices = found.teams
      }
    }
  }

  // MARK: - Notes

  @ViewBuilder private func waiting(_ team: WireTeam) -> some View {
    if !team.waiting.isEmpty {
      Section("Waiting for an Answer") {
        ForEach(team.waiting) { note in
          VStack(alignment: .leading, spacing: 8) {
            NoteView(note: note, tint: .orange)
            if isPastReading(note.senderID, in: team) {
              Text("Its turn is over. It reads an answer only once it is sent another message.")
                .font(.footnote).foregroundStyle(.secondary)
            }
            NoteAnswer(sessionID: sessionID, noteID: note.id, sender: note.sender)
          }
          .padding(.vertical, 2)
        }
      }
    }
  }

  @ViewBuilder private func recent(_ team: WireTeam) -> some View {
    if !team.recent.isEmpty {
      Section("Recent Notes") {
        ForEach(team.recent.reversed()) { note in NoteView(note: note, tint: .secondary) }
      }
    }
  }

  private func note(_ team: WireTeam) -> some View {
    let key = AppModel.noteKey(sessionID)
    let isWritten = model.replies[key]?.isEmpty == false
    let kept = model.noteTargets[sessionID]
    let isMember = team.members.contains { $0.id == kept }
    // Someone who left is kept while there is text: everyone would read what was meant for one.
    let target = isMember || isWritten ? kept : nil
    let isGone = target != nil && !isMember
    return Section {
      Picker(
        "To", selection: Binding(get: { target }, set: { model.noteTargets[sessionID] = $0 })
      ) {
        Text("Everyone").tag(String?.none)
        ForEach(team.members) { member in Text(member.title).tag(String?.some(member.id)) }
        if isGone, let target { Text("No longer on the team").tag(String?.some(target)) }
      }
      ReplyField(key: key, prompt: "Leave a note", refusal: model.writeRefusal, isOff: isGone) {
        .postNote(sessionID: sessionID, member: target, text: $0)
      }
      RefusalText(key: key)
    } header: {
      Text("Leave a Note")
    } footer: {
      Text("Goes to the mailbox, read at the next check. It doesn’t start a turn.")
    }
  }

  // MARK: - Members

  private func row(_ member: WireTeamMember) -> WireSession? {
    member.sessionID.flatMap { id in model.sessions.first { $0.id == id } }
  }

  /// Nobody reads a note there: its turn is over, or it is gone.
  private func isPastReading(_ id: String?, in team: WireTeam) -> Bool {
    guard let member = team.members.first(where: { $0.id == id }) else { return false }
    return row(member).map { $0.state == .idle || $0.state == .ended } ?? false
  }

  private func members(_ team: WireTeam) -> some View {
    Section("Members") {
      if team.members.isEmpty {
        Text("No teammates yet. The lead starts them as needed.").foregroundStyle(.secondary)
      }
      ForEach(team.members) { member in
        let row = row(member)
        Button {
          guard let row else { return }
          dismiss()
          open(row.id)
        } label: {
          HStack(spacing: 8) {
            AgentMark(agent: member.agent).foregroundStyle(member.agent.color)
            VStack(alignment: .leading, spacing: 2) {
              Text(member.title).foregroundStyle(.primary).lineLimit(1)
              if let role = member.role {
                Text(WireTeamChoice.Role.title(role)).font(.caption).foregroundStyle(.secondary)
              }
            }
            Spacer(minLength: 8)
            if let row {
              Text(row.stateLabel).font(.caption).foregroundStyle(row.stateColor)
              Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            } else {
              Text("Starting").font(.caption).foregroundStyle(.secondary)
            }
          }
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(row == nil)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows its session")
      }
    }
  }
}

/// Solo, or one of the teams the Mac offers, and what the picked one's roles are.
private struct TeamPicker: View {
  let session: WireSession
  let team: WireTeam
  let choices: [WireTeamChoice]?
  @Environment(AppModel.self) private var model

  private var key: String { AppModel.teamKey(session.id) }

  var body: some View {
    let picked = choices?.first { $0.id == team.teamID }
    Section {
      Picker("Team", selection: selection) {
        Text("Solo").tag(String?.none)
        ForEach(choices ?? []) { choice in Text(choice.name).tag(String?.some(choice.id)) }
        // Led already, though not one this phone may pick.
        if picked == nil, let id = team.teamID {
          Text(session.team?.name ?? String(localized: "Team")).tag(String?.some(id))
        }
      }
      .disabled(choices == nil || model.writeRefusal != nil || model.inFlight.contains(key))
      if let picked {
        ForEach(picked.roles, id: \.name) { role in
          LabeledContent {
            Text(role.workers.joined(separator: ", ")).font(.footnote)
          } label: {
            Text(WireTeamChoice.Role.title(role.name)).font(.footnote)
            if role.isAlways { Text("Always").font(.caption) }
          }
        }
      }
      RefusalText(key: key)
    } footer: {
      if choices?.isEmpty == true {
        Text("Set teams up on your Mac, in Drakar’s Settings › Teams.")
      } else {
        Text("The session is told with its next message.")
      }
    }
  }

  private var selection: Binding<String?> {
    Binding(
      get: { team.teamID },
      set: { id in Task { await model.setTeam(id, of: session.id) } })
  }
}

/// A note as it was written: who to whom, what kind, when, and how it settled.
private struct NoteView: View {
  let note: WireTeamNote
  let tint: Color

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
        Text("\(note.sender) to \(note.recipients)").fontWeight(.medium).lineLimit(1)
        Text(title).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
        outcome
        Spacer(minLength: 4)
        Text(
          note.date.formatted(
            date: Calendar.current.isDateInToday(note.date) ? .omitted : .abbreviated,
            time: .shortened)
        )
        .foregroundStyle(.secondary).monospacedDigit().fixedSize()
      }
      .font(.caption)
      .accessibilityElement(children: .combine)
      Text(note.text).font(.callout).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  @ViewBuilder private var outcome: some View {
    switch note.outcome {
    case .answered:
      Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        .accessibilityLabel("Answered")
    case .dismissed:
      Image(systemName: "minus.circle").foregroundStyle(.secondary)
        .accessibilityLabel("Dismissed")
    case .left:
      Image(systemName: "minus.circle").foregroundStyle(.secondary)
        .accessibilityLabel("Closed: the member left")
    case .unknown, nil: EmptyView()
    }
  }

  private var title: String {
    switch note.kind {
    case .question: String(localized: "Question")
    case .blocker: String(localized: "Blocker")
    case .answer: String(localized: "Answer")
    case .directive: String(localized: "Directive")
    case .update: String(localized: "Update")
    case .ack: String(localized: "Acknowledged")
    case .unknown: String(localized: "Note")
    }
  }

  private var symbol: String {
    switch note.kind {
    case .question: "questionmark.circle"
    case .blocker: "exclamationmark.octagon"
    case .answer: "arrowshape.turn.up.left"
    case .directive: "flag"
    case .ack: "checkmark"
    case .update, .unknown: "text.bubble"
    }
  }
}

/// What answers a teammate's question, in the team's screen and in the Inbox: the person's
/// words, or none coming.
struct NoteAnswer: View {
  let sessionID: String
  let noteID: String
  var sender: String?
  @Environment(AppModel.self) private var model

  private var key: String { AppModel.noteKey(sessionID, note: noteID) }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ReplyField(
        key: key, prompt: sender.map { "Answer \($0)" } ?? "Answer", refusal: model.writeRefusal
      ) {
        .answerNote(sessionID: sessionID, noteID: noteID, text: $0)
      }
      Button("Dismiss") {
        Task {
          await model.perform(.dismissNote(sessionID: sessionID, noteID: noteID), key: key)
        }
      }
      .buttonStyle(.borderless)
      .font(.footnote)
      .disabled(model.writeRefusal != nil || model.inFlight.contains(key))
      .accessibilityHint("Tells the team that no answer is coming")
      RefusalText(key: key)
    }
  }
}

/// The Mac's refusal of what was sent under `key`, if it refused.
struct RefusalText: View {
  let key: String
  @Environment(AppModel.self) private var model

  var body: some View {
    if let refusal = model.refusals[key] {
      Text(refusal).font(.footnote).foregroundStyle(.red)
    }
  }
}

extension WireTeamChoice.Role {
  /// The Mac's name for a role, in words; one this build does not know as it came.
  static func title(_ name: String) -> String {
    switch name {
    case "research": String(localized: "Research")
    case "implementation": String(localized: "Implementation")
    case "review": String(localized: "Review")
    case "fact_research": String(localized: "Fact Research")
    case "testing": String(localized: "Testing")
    default: name
    }
  }
}

/// A lead's team on its row in the list: its name, and the questions waiting on it.
struct TeamMarkView: View {
  let mark: WireTeamMark

  var body: some View {
    if !mark.isSolo {
      HStack(spacing: 4) {
        Image(systemName: "person.3.fill").imageScale(.small).accessibilityLabel("Team")
        Text(mark.name ?? String(localized: "Team")).lineLimit(1)
        if mark.waiting > 0 {
          Label("\(mark.waiting)", systemImage: "questionmark.circle.fill")
            .labelIconToTitleSpacing(2)
            .foregroundStyle(.orange)
            .accessibilityLabel("\(mark.waiting) waiting for an answer")
        }
      }
    }
  }
}

import DrakarKit
import SwiftUI

/// The inbox of the team a session leads, beside its Team pill: how many notes are unread, and
/// whether a teammate waits on an answer. Nothing while the session works solo, unless workers
/// of the team it led are open still.
///
/// The composer knows its session, not the tab holding it, so the tab is looked up in the open
/// projects. Read here and not in the composer, so that a note redraws this button alone.
struct TeamInboxButton: View {
  let session: AgentSession
  @Binding var teamID: UUID?

  var body: some View {
    if let (project, lead) = place,
      TeamStore.shared.teams.contains(where: { $0.id == teamID })
        || project.teamMembers(for: lead).count > 1
    {
      // Another lead or team starts with empty fields: a draft never goes to the wrong one.
      InboxPill(project: project, lead: lead).id([lead.id, teamID])
    }
  }

  private var place: (Project, ProjectSession)? {
    for project in OpenSessions.shared.projects.values {
      if let lead = project.sessions.first(where: { $0.session === session }) {
        return (project, lead)
      }
    }
    return nil
  }
}

private struct InboxPill: View {
  let project: Project
  let lead: ProjectSession
  @State private var isShown = false
  /// Kept here so that closing the popover loses nothing typed.
  @State private var drafts = TeamInboxDrafts()

  var body: some View {
    let unread = lead.teamActivity.unread
    let waiting = lead.teamActivity.pending.count
    Button {
      isShown.toggle()
    } label: {
      HStack(spacing: 4) {
        Image(systemName: waiting > 0 ? "tray.full" : "tray")
          .foregroundStyle(waiting > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        if unread > 0 {
          Text(verbatim: unread > 99 ? "99+" : "\(unread)")
            .font(.caption2.weight(.semibold)).monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(minWidth: 16, minHeight: 16)
            .background(waiting > 0 ? Color.orange : Color.accentColor, in: Capsule())
        }
      }
      .font(.callout)
    }
    .buttonStyle(PillButtonStyle(horizontalPadding: 6))
    .fixedSize()
    .help("Team inbox: \(Self.summary(unread: unread, waiting: waiting))")
    .accessibilityLabel("Team inbox")
    .accessibilityValue(Self.summary(unread: unread, waiting: waiting))
    .accessibilityIdentifier("composer.teamInbox")
    .popover(isPresented: $isShown, arrowEdge: .top) {
      TeamInboxPanel(project: project, lead: lead, drafts: $drafts) { member in
        isShown = false
        project.select(member)
      }
    }
  }

  private static func summary(unread: Int, waiting: Int) -> String {
    var parts = [
      unread == 0 ? String(localized: "No unread notes") : String(localized: "\(unread) unread")
    ]
    if waiting > 0 { parts.append(String(localized: "\(waiting) waiting for an answer")) }
    return parts.joined(separator: " · ")
  }
}

/// What is being typed in the inbox.
private struct TeamInboxDrafts {
  /// By the note answered.
  var answers: [UUID: String] = [:]
  var message = ""
  /// Who the message goes to; nil for everyone.
  var target: UUID?
}

/// The inbox: what waits on an answer, who is on the team, the latest notes, and a message to
/// leave in a mailbox. Nothing here starts a turn: a teammate reads a note at its next check.
private struct TeamInboxPanel: View {
  let project: Project
  let lead: ProjectSession
  @Binding var drafts: TeamInboxDrafts
  let open: (ProjectSession) -> Void
  @State private var problem: String?

  private static let recentLimit = 30

  var body: some View {
    let members = project.teamMembers(for: lead).filter { $0 !== lead }
    let pending = lead.teamActivity.pending
    let pendingIDs = Set(pending.map(\.id))
    // Newest first. What waits on an answer is listed above, not twice.
    let recent = Array(
      lead.teamActivity.notes.filter { !pendingIDs.contains($0.id) }
        .suffix(Self.recentLimit).reversed())
    VStack(alignment: .leading, spacing: 0) {
      Text("Team Inbox").font(.headline).padding(12)
        .accessibilityAddTraits(.isHeader)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if !pending.isEmpty {
            section("Waiting for an Answer") {
              ForEach(pending) { note in
                PendingNoteCard(
                  note: note, answer: answer(to: note),
                  isPastReading: members.first { $0.memberID == note.sender }?.isPastReadingNotes
                    == true,
                  dismiss: {
                    project.dismissTeamNote(note, of: lead)
                    drafts.answers[note.id] = nil
                  },
                  send: { text in
                    try project.postTeamNote(
                      from: lead, to: note.sender, text: text, replyingTo: note.id)
                    drafts.answers[note.id] = nil
                  })
              }
            }
          }
          ReviewPanelView(lead: lead)
          section("Members") {
            if members.isEmpty { placeholder("No teammates yet. The lead starts them as needed.") }
            ForEach(members) { member in
              TeamMemberRow(member: member) { open(member) }
            }
          }
          section("Recent Notes") {
            if recent.isEmpty { placeholder("No notes yet.") }
            ForEach(recent) { note in
              TeamNoteRow(note: note, recipients: recipients(of: note, among: members))
            }
          }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(maxHeight: 400)
      .fixedSize(horizontal: false, vertical: true)
      Divider()
      composer(members).padding(12)
    }
    .frame(width: 360)
    // On opening, and for a note arriving while the inbox is up.
    .onChange(of: lead.teamActivity.unread, initial: true) { _, unread in
      if unread > 0 { lead.teamActivity.markRead() }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("teamInbox")
  }

  private func section(
    _ title: LocalizedStringKey, @ViewBuilder content: () -> some View
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        .accessibilityAddTraits(.isHeader)
      content()
    }
  }

  private func placeholder(_ text: LocalizedStringKey) -> some View {
    Text(text).font(.callout).foregroundStyle(.tertiary)
  }

  private func answer(to note: TeamNote) -> Binding<String> {
    Binding(
      get: { drafts.answers[note.id] ?? "" }, set: { drafts.answers[note.id] = $0 })
  }

  private func recipients(of note: TeamNote, among members: [ProjectSession]) -> String {
    guard note.recipients.count == 1, let id = note.recipients.first else {
      return String(localized: "\(note.recipients.count) members")
    }
    if id == lead.memberID { return String(localized: "Lead") }
    return members.first { $0.memberID == id }?.displayTitle ?? String(localized: "a former member")
  }

  private func composer(_ members: [ProjectSession]) -> some View {
    // A teammate gone since it was picked stays picked, and nothing can be sent: falling back
    // to everyone would broadcast what was meant for one.
    let isGone = drafts.target.map { id in !members.contains { $0.memberID == id } } ?? false
    let text = drafts.message.trimmingCharacters(in: .whitespacesAndNewlines)
    let canSend = !text.isEmpty && !members.isEmpty && !isGone
    return VStack(alignment: .leading, spacing: 6) {
      Picker("To", selection: $drafts.target) {
        Text("Everyone").tag(UUID?.none)
        ForEach(members) { member in
          Text(member.displayTitle).tag(UUID?.some(member.memberID))
        }
        if isGone, let target = drafts.target {
          Text("No longer on the team").tag(UUID?.some(target))
        }
      }
      .pickerStyle(.menu)
      .controlSize(.small)
      .fixedSize()
      .accessibilityIdentifier("teamInbox.target")
      NoteField(
        prompt: "Leave a note…", sendLabel: "Send Note", text: $drafts.message, canSend: canSend,
        identifier: "teamInbox.message"
      ) {
        do {
          try project.postTeamNote(from: lead, to: drafts.target, text: text, replyingTo: nil)
          drafts.message = ""
          problem = nil
        } catch {
          problem = error.localizedDescription
        }
      }
      if let problem { ProblemText(problem) }
      Text("Goes to the mailbox, read at the next check. It doesn’t start a turn.")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// A question or blocker nobody answered yet, with the person's answer under it.
private struct PendingNoteCard: View {
  let note: TeamNote
  @Binding var answer: String
  /// Its sender's turn is over, so an answer waits for the next one.
  let isPastReading: Bool
  let dismiss: () -> Void
  let send: (String) throws -> Void
  @State private var problem: String?

  var body: some View {
    let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 5) {
        Image(systemName: TeamNoteKind.symbol(of: note.kind)).foregroundStyle(.orange)
          .accessibilityHidden(true)
        Text(note.senderName).fontWeight(.medium).lineLimit(1)
        Text(TeamNoteKind.title(of: note.kind)).foregroundStyle(.secondary)
        Spacer(minLength: 4)
        NoteTime(date: note.date)
      }
      .font(.caption)
      .accessibilityElement(children: .combine)
      Text(note.text).font(.callout).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
      if isPastReading {
        Text("Its turn is over. It reads an answer only once it is sent another message.")
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      NoteField(
        prompt: "Answer \(note.senderName)…", sendLabel: "Send Answer", text: $answer,
        canSend: !text.isEmpty, identifier: "teamInbox.answer"
      ) {
        do {
          try send(text)
          problem = nil
        } catch {
          problem = error.localizedDescription
        }
      }
      if let problem { ProblemText(problem) }
      Button("Dismiss", action: dismiss)
        .buttonStyle(.borderless).font(.caption)
        .help("Stop waiting for an answer and tell the team none is coming")
        .accessibilityIdentifier("teamInbox.dismiss")
    }
    .padding(8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    .accessibilityElement(children: .contain)
  }
}

private struct TeamMemberRow: View {
  let member: ProjectSession
  let open: () -> Void

  var body: some View {
    let agent = member.session.agent
    // The agent map's words and colours for the same states.
    let status = ChildSession(
      id: member.id.uuidString, origin: .review, title: member.displayTitle, agent: agent,
      readOnly: member.session.readsOnly, state: ChildSession.State(member.session)
    ).agentStatus
    Button(action: open) {
      HStack(spacing: 6) {
        AgentIcon(agent: agent).accessibilityLabel(agent.name)
        Text(member.displayTitle).font(.callout).lineLimit(1)
        Spacer(minLength: 8)
        Circle().fill(status.tint).frame(width: 6, height: 6).accessibilityHidden(true)
        Text(status.label).font(.caption).foregroundStyle(.secondary)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Show this session")
    .accessibilityElement(children: .combine)
    .accessibilityHint("Shows this session")
    .accessibilityIdentifier("teamInbox.member")
  }
}

private struct TeamNoteRow: View {
  let note: TeamNote
  let recipients: String

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 5) {
        Image(systemName: TeamNoteKind.symbol(of: note.kind)).foregroundStyle(.secondary)
          .accessibilityHidden(true)
        Text("\(note.senderName) to \(recipients)").fontWeight(.medium).lineLimit(1)
        Text(TeamNoteKind.title(of: note.kind)).foregroundStyle(.secondary)
        switch note.outcome {
        case .answered:
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            .help("Answered").accessibilityLabel("Answered")
        case .dismissed:
          Image(systemName: "minus.circle").foregroundStyle(.secondary)
            .help("Dismissed").accessibilityLabel("Dismissed")
        case .left:
          Image(systemName: "minus.circle").foregroundStyle(.secondary)
            .help("Closed: the member left").accessibilityLabel("Closed: the member left")
        case nil: EmptyView()
        }
        Spacer(minLength: 4)
        NoteTime(date: note.date)
      }
      .font(.caption)
      .accessibilityElement(children: .combine)
      Text(note.text).font(.callout).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// A field and its Send. Return sends; Option-Return starts a line.
private struct NoteField: View {
  let prompt: LocalizedStringKey
  let sendLabel: LocalizedStringKey
  @Binding var text: String
  let canSend: Bool
  let identifier: String
  let send: () -> Void

  var body: some View {
    HStack(alignment: .bottom, spacing: 6) {
      TextField(prompt, text: $text, axis: .vertical)
        .textFieldStyle(.roundedBorder)
        .lineLimit(1...5)
        .onSubmit { if canSend { send() } }
        .accessibilityIdentifier(identifier)
      Button(sendLabel, systemImage: "arrow.up.circle.fill", action: send)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .font(.title3)
        .disabled(!canSend)
        .help(sendLabel)
        .accessibilityIdentifier("\(identifier).send")
    }
  }
}

private struct NoteTime: View {
  let date: Date

  var body: some View {
    let isToday = Calendar.current.isDateInToday(date)
    Text(date.formatted(date: isToday ? .omitted : .abbreviated, time: .shortened))
      .foregroundStyle(.tertiary).monospacedDigit().fixedSize()
  }
}

private struct ProblemText: View {
  let message: String

  init(_ message: String) { self.message = message }

  var body: some View {
    Text(message).font(.caption).foregroundStyle(.red)
      .fixedSize(horizontal: false, vertical: true)
  }
}

private enum TeamNoteKind {
  static func title(of kind: String) -> String {
    switch kind {
    case "question": String(localized: "Question")
    case "blocker": String(localized: "Blocker")
    case "answer": String(localized: "Answer")
    case "directive": String(localized: "Directive")
    case "update": String(localized: "Update")
    case "ack": String(localized: "Acknowledged")
    default: kind.capitalized
    }
  }

  static func symbol(of kind: String) -> String {
    switch kind {
    case "question": "questionmark.circle"
    case "blocker": "exclamationmark.octagon"
    case "answer": "arrowshape.turn.up.left"
    case "directive": "flag"
    case "ack": "checkmark"
    default: "text.bubble"
    }
  }
}

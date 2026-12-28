import DrakarRemote
import SwiftUI

/// What answers one Inbox item where it stands (spec §6.1): the buttons for a permission, the
/// options of a question, the plan and the form behind a sheet, a reply to an ask, Open on Mac
/// for a background session. The phone sends what the person chose; the Mac builds the reply.
struct AnswerControls: View {
  let item: WireAttention
  @Environment(AppModel.self) private var model

  private var key: String { AppModel.key(of: item) }
  private var sessionID: String { item.session.id }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      controls
      if model.inFlight.contains(key) {
        ProgressView().frame(maxWidth: .infinity, alignment: .leading)
      }
      // An answer to a teammate shows its own.
      if item.noteID == nil { RefusalText(key: key) }
    }
    // A List tints a label's icon with the accent, the prominent button's own colour.
    .labelStyle(.titleAndIcon)
    .disabled(model.inFlight.contains(key))
  }

  @ViewBuilder private var controls: some View {
    if !item.answerable {
      if item.session.place == .background {
        Button("Open on Mac", systemImage: "macwindow") {
          send(.takeIntoWindow(sessionID: sessionID))
        }
        .buttonStyle(.bordered)
        .disabled(model.writeRefusal != nil)
      }
    } else if let pending = item.pending {
      switch pending {
      case .permission(let permission): PermissionControls(item: item, permission: permission)
      case .question(let questions): QuestionControls(item: item, questions: questions)
      case .form(let form): FormButton(item: item, form: form)
      case .unknown:
        Text("Answer this one on your Mac.").font(.footnote).foregroundStyle(.secondary)
      }
    } else if let noteID = item.noteID {
      NoteAnswer(sessionID: sessionID, noteID: noteID)
    } else if item.kind == .askedInText || item.kind == .offeredInText {
      // A reply is work for the session, refused as the composer's is.
      ReplyField(key: key, refusal: model.workRefusal) {
        .send(sessionID: sessionID, text: $0, askID: item.askID)
      }
    } else if model.writeRefusal == nil {
      Text("Update Drakar on your Mac to answer from here.")
        .font(.footnote).foregroundStyle(.secondary)
    }
  }

  private func send(_ body: RequestBody) {
    Task { await model.perform(body, key: key) }
  }
}

// MARK: - Permission

struct PermissionControls: View {
  let item: WireAttention
  let permission: WirePermission
  @Environment(AppModel.self) private var model
  @State private var denying = false
  @State private var reason = ""
  @State private var showsPlan = false
  @State private var showsWhole = false

  private var key: String { AppModel.key(of: item) }

  var body: some View {
    if permission.isFolderTrust {
      Text("Trust this folder on the Mac.").font(.footnote).foregroundStyle(.secondary)
    } else if permission.isPlan {
      Button("Read the Plan", systemImage: "list.bullet.clipboard") { showsPlan = true }
        .buttonStyle(.borderedProminent)
        .sheet(isPresented: $showsPlan) {
          PlanSheet(item: item, plan: permission.plan ?? "")
        }
    } else {
      VStack(alignment: .leading, spacing: 8) {
        if let target = permission.target { TargetView(target: target, showsWhole: $showsWhole) }
        if permission.isTargetCut {
          Label("Cut short: the rest is on your Mac.", systemImage: "scissors")
            .font(.footnote).foregroundStyle(.orange)
        }
        if let diff = permission.diff, !diff.isEmpty {
          DisclosureGroup("The change") {
            DiffView(lines: diff, more: permission.diffLinesLeft ?? 0)
          }
          .font(.footnote)
        }
        HStack {
          Button("Allow") { answer(.allow) }
            .buttonStyle(.borderedProminent)
            .disabled(hidesTarget)
          Button("Deny", role: .destructive) { denying = true }
            .buttonStyle(.bordered)
        }
        .disabled(model.writeRefusal != nil)
        ForEach(permission.suggestions) { suggestion in
          Button(suggestion.label) { answer(.allow, always: [suggestion.id]) }
            .buttonStyle(.bordered)
            .font(.footnote)
            .disabled(model.writeRefusal != nil || hidesTarget)
        }
      }
      .alert("Deny \(permission.tool)?", isPresented: $denying) {
        TextField("Why (optional)", text: $reason)
        Button("Deny") { answer(.deny, message: reason) }
          .disabled(model.writeRefusal != nil)
        Button("Deny and Stop the Turn", role: .destructive) {
          answer(.deny, message: reason, interrupt: true)
        }
        .disabled(model.writeRefusal != nil)
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("The session's agent is told why, if you say.")
      }
    }
  }

  /// Part of what would be allowed is folded: it is read before it is allowed.
  private var hidesTarget: Bool {
    !showsWhole && permission.target.map(TargetView.isLong) == true
  }

  private func answer(
    _ verdict: Verdict, always: [Int] = [], message: String = "", interrupt: Bool = false
  ) {
    guard let requestID = item.requestID else { return }
    let body = RequestBody.answerPermission(
      sessionID: item.session.id, requestID: requestID, verdict: verdict, always: always,
      message: message.isEmpty ? nil : message, interrupt: interrupt)
    Task { await model.perform(body, key: key) }
  }
}

/// What a permission prompt would act on, a command or a path, as it is: a long one folded
/// behind a button, since its end is where a surprise would be.
struct TargetView: View {
  let target: String
  @Binding var showsWhole: Bool

  static let foldedLines = 8
  private static let foldedLength = 320

  /// More than the fold surely shows, whatever the width and the text size.
  static func isLong(_ target: String) -> Bool {
    target.count > foldedLength
      || target.split(separator: "\n", omittingEmptySubsequences: false).count > foldedLines
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(target)
        .font(.caption.monospaced())
        .textSelection(.enabled)
        .lineLimit(folds ? Self.foldedLines : nil)
        .frame(maxWidth: .infinity, alignment: .leading)
      if folds {
        Button("Show All to Allow", systemImage: "chevron.down") { showsWhole = true }
          .font(.footnote)
          .buttonStyle(.borderless)
      }
    }
    .padding(8)
    .background(Color.inset, in: .rect(cornerRadius: 6))
  }

  private var folds: Bool { !showsWhole && Self.isLong(target) }
}

extension WirePermission {
  /// Whether its controls show what it would act on: not a plan, read in its own sheet, nor
  /// a folder to trust, answered on the Mac.
  var showsTarget: Bool { target != nil && !isPlan && !isFolderTrust }
}

/// A plan to approve, read in full (spec §6.1): Approve runs it with every edit still asking,
/// Keep Planning sends what to change.
struct PlanSheet: View {
  let item: WireAttention
  let plan: String
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var feedback = ""

  private var key: String { AppModel.key(of: item) }

  var body: some View {
    NavigationStack {
      ScrollView {
        MarkdownText(markdown: plan).padding()
      }
      .background(Color.ground)
      .navigationTitle(item.session.shownTitle)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
      }
      .safeAreaInset(edge: .bottom) {
        VStack(spacing: 8) {
          RefusalNote(key: key)
          TextField("What to change", text: $feedback, axis: .vertical)
            .textFieldStyle(.inset)
            .lineLimit(1...4)
          HStack {
            Button("Keep Planning") { answer(.deny, message: feedback) }
              .buttonStyle(.bordered)
              .disabled(feedback.trimmingCharacters(in: .whitespaces).isEmpty)
            Spacer()
            Button("Approve") { answer(.allow) }
              .buttonStyle(.borderedProminent)
          }
          // Offline, the plan stays readable and the feedback editable; only sending waits.
          .disabled(model.writeRefusal != nil)
          Text("Approved, the session still asks before each edit.")
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .background(.bar)
        .disabled(model.inFlight.contains(key))
      }
    }
  }

  private func answer(_ verdict: Verdict, message: String = "") {
    guard let requestID = item.requestID else { return }
    Task {
      let result = await model.perform(
        .answerPermission(
          sessionID: item.session.id, requestID: requestID, verdict: verdict, always: [],
          message: message.isEmpty ? nil : message, interrupt: false),
        key: key)
      if result != nil { dismiss() }
    }
  }
}

/// Inside a sheet, which hides the Inbox's connection banner: the last answer's refusal, else
/// why the phone can't answer now.
private struct RefusalNote: View {
  let key: String
  @Environment(AppModel.self) private var model

  var body: some View {
    if let refusal = model.refusals[key] {
      Text(refusal).font(.footnote).foregroundStyle(.red)
    } else if let refusal = model.writeRefusal {
      Text(refusal).font(.footnote).foregroundStyle(.secondary)
    }
  }
}

// MARK: - Question

struct QuestionControls: View {
  let item: WireAttention
  let questions: [WireQuestion]
  @Environment(AppModel.self) private var model
  @Environment(\.sessionFocus) private var sessionFocus
  @State private var draft: QuestionDraft

  init(item: WireAttention, questions: [WireQuestion]) {
    self.item = item
    self.questions = questions
    _draft = State(initialValue: QuestionDraft(questions: questions))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      ForEach(questions) { question in
        VStack(alignment: .leading, spacing: 6) {
          if questions.count > 1 || question.question != item.text {
            Text(question.question).font(.subheadline.bold())
          }
          ForEach(question.options, id: \.label) { option in
            let chosen = draft.picked[question.question]?.contains(option.label) == true
            Button {
              draft.pick(option.label, for: question)
            } label: {
              HStack(alignment: .top) {
                Image(systemName: symbol(chosen, multi: question.multiSelect))
                VStack(alignment: .leading) {
                  Text(option.label)
                  if let description = option.description {
                    Text(description).font(.caption).foregroundStyle(.secondary)
                  }
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
          }
          let field = TextField(
            "Other",
            text: Binding(
              get: { draft.other[question.question] ?? "" },
              set: { draft.write($0, for: question) })
          )
          .textFieldStyle(.inset)
          if let sessionFocus {
            let target = SessionFocus.answer(item.key, question.id)
            field.focused(sessionFocus, equals: target).id(target)
          } else {
            field
          }
        }
      }
      Button("Send") {
        guard let answers = draft.answers, let requestID = item.requestID else { return }
        Task {
          await model.perform(
            .answerQuestion(sessionID: item.session.id, requestID: requestID, answers: answers),
            key: AppModel.key(of: item))
        }
      }
      .buttonStyle(.borderedProminent)
      .disabled(draft.answers == nil || model.writeRefusal != nil)
    }
  }

  private func symbol(_ chosen: Bool, multi: Bool) -> String {
    switch (chosen, multi) {
    case (true, true): "checkmark.square.fill"
    case (false, true): "square"
    case (true, false): "largecircle.fill.circle"
    case (false, false): "circle"
    }
  }
}

// MARK: - Form

struct FormButton: View {
  let item: WireAttention
  let form: WireForm
  @State private var shows = false

  var body: some View {
    Button(
      form.canAccept ? "Fill In the Form" : "Answer",
      systemImage: "rectangle.and.pencil.and.ellipsis"
    ) {
      shows = true
    }
    .buttonStyle(.borderedProminent)
    .sheet(isPresented: $shows) { FormSheet(item: item, form: form) }
  }
}

/// An MCP server's form (spec §6.1): a control per field, secrets hidden. A link the server
/// asks to open is the Mac's: here it can be declined or dismissed only.
struct FormSheet: View {
  let item: WireAttention
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var draft: FormDraft

  init(item: WireAttention, form: WireForm) {
    self.item = item
    _draft = State(initialValue: FormDraft(form: form))
  }

  private var form: WireForm { draft.form }
  private var key: String { AppModel.key(of: item) }

  var body: some View {
    NavigationStack {
      Form {
        Group {
          Section {
            Text(form.message)
            if let link = form.link {
              Text(link).font(.footnote.monospaced()).textSelection(.enabled)
              Text("Open this link on your Mac to go on.").font(.footnote).foregroundStyle(
                .secondary)
            } else if form.unsupported {
              Text("Drakar can't show this form. Decline it, or answer it on your Mac.")
                .font(.footnote).foregroundStyle(.secondary)
            }
          } header: {
            Text(form.server)
          }
          if form.canAccept {
            ForEach(form.fields) { field in
              Section {
                FieldControl(field: field, value: $draft.values[field.key])
              } header: {
                // A switch and a picker carry the title already; a field needs it above.
                if field.kind != .flag, field.kind != .choice {
                  Text(field.isRequired ? "\(field.title) *" : field.title)
                }
              } footer: {
                if let description = field.description { Text(description) }
              }
            }
          }
          RefusalNote(key: key)
          Section {
            if form.canAccept {
              Button("Submit") { answer(.accept) }
                .disabled(draft.problem != nil)
              if let problem = draft.problem {
                Text("\(problem.field.title): \(problem.sentence)")
                  .font(.footnote).foregroundStyle(.secondary)
              }
            }
            Button("Decline", role: .destructive) { answer(.decline) }
            Button("Dismiss Without Answering") { answer(.cancel) }
          }
          // Offline, the fields stay editable and Close dismisses; only the answers wait.
          .disabled(model.writeRefusal != nil)
        }
        .listRowBackground(Color.row)
      }
      .grounded()
      .disabled(model.inFlight.contains(key))
      .navigationTitle("Form")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
      }
    }
  }

  private func answer(_ action: FormAction) {
    guard let requestID = item.requestID else { return }
    let values = action == .accept ? draft.sendable : [:]
    Task {
      let result = await model.perform(
        .answerForm(
          sessionID: item.session.id, requestID: requestID, action: action, values: values),
        key: key)
      if result != nil {
        // A secret typed here is not kept once sent.
        draft.values = [:]
        dismiss()
      }
    }
  }
}

struct FieldControl: View {
  let field: WireFormField
  @Binding var value: FormValue?

  var body: some View {
    switch field.kind {
    case .text, .number, .integer, .unknown:
      let numeric = field.kind == .number || field.kind == .integer
      let text = Binding(
        get: { if case .text(let text)? = value { text } else { "" } },
        // A comma-decimal keyboard types "1,5": the Mac reads numbers with a point.
        set: { value = .text(numeric ? $0.replacingOccurrences(of: ",", with: ".") : $0) })
      Group {
        if field.isSecret {
          SecureField(field.title, text: text)
        } else {
          TextField(field.title, text: text)
        }
      }
      // With a minus sign, which the number pads lack.
      .keyboardType(numeric ? .numbersAndPunctuation : .default)
      .textInputAutocapitalization(.never)
      .autocorrectionDisabled()
    case .flag:
      Toggle(
        field.title,
        isOn: Binding(
          get: { if case .flag(let flag)? = value { flag } else { false } },
          set: { value = .flag($0) }))
    case .choice:
      Picker(
        field.title,
        selection: Binding(
          get: { if case .picks(let picks)? = value { picks.first ?? "" } else { "" } },
          set: { value = $0.isEmpty ? nil : .picks([$0]) })
      ) {
        Text("None").tag("")
        ForEach(field.options, id: \.value) { option in Text(option.title).tag(option.value) }
      }
    case .choices:
      ForEach(field.options, id: \.value) { option in
        Toggle(
          option.title,
          isOn: Binding(
            get: { picks.contains(option.value) },
            set: { on in
              let chosen = on ? picks + [option.value] : picks.filter { $0 != option.value }
              // Kept in the options' order, as the Mac's card keeps them.
              value = .picks(field.options.map(\.value).filter(chosen.contains))
            }))
      }
    }
  }

  private var picks: [String] {
    if case .picks(let picks)? = value { picks } else { [] }
  }
}

// MARK: - Reply

/// A reply to a session that asked or offered something in its text: its next message.
struct ReplyField: View {
  let key: String
  var prompt = String(localized: "Reply")
  /// Why nothing can be sent now; nil when it can.
  let refusal: String?
  /// Off for a reason the caller shows.
  var isOff = false
  let request: (String) -> RequestBody
  @Environment(AppModel.self) private var model

  private var text: Binding<String> {
    Binding(get: { model.replies[key] ?? "" }, set: { model.replies[key] = $0 })
  }

  var body: some View {
    HStack(alignment: .bottom) {
      TextField(prompt, text: text, axis: .vertical)
        .textFieldStyle(.inset)
        .lineLimit(1...5)
      Button("Send", systemImage: "arrow.up.circle.fill") {
        Task { await model.sendReply(key, as: request) }
      }
      .labelStyle(.iconOnly)
      .font(.title2)
      // In a List row, only the button sends, not a tap beside the field.
      .buttonStyle(.borderless)
      .disabled(
        refusal != nil || isOff || model.inFlight.contains(key)
          || text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
  }
}

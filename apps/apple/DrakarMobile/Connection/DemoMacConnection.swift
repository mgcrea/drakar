import DrakarRemote
import Foundation

/// A Mac in memory (spec §10): what App Review sees with no Mac to pair, what screenshots
/// show, and what the view models are tested and previewed with.
@MainActor final class DemoMacConnection: MacConnection {
  private(set) var status = ConnectionStatus.connecting
  let macName = "Studio"
  let macMinor = WireVersion.minor
  var onStatus: ((ConnectionStatus) -> Void)?
  var onEvent: ((Event) -> Void)?

  func start() {
    status = .open
    onStatus?(.open)
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains("-DemoStress") { stress() }
    #endif
  }

  #if DEBUG
    private var streaming: Task<Void, Never>?

    /// What the sample leaves out, for checking by hand (docs/remote.md): a turn that writes
    /// without end in a long transcript, and a command too long to show folded.
    private func stress() {
      let id = "demo-docs"
      transcripts[id] = (1...6).flatMap { round in
        Self.transcript(id).map { item in
          var item = item
          item.id += "-\(round)"
          return item
        }
      }
      let command =
        (1...14).map { "cp build/part-\($0).bin /Volumes/Backup/atlas/part-\($0).bin &&" }
        .joined(separator: "\n") + "\nrm -rf build"
      if case .permission(var permission)? = attention[0].pending {
        permission.target = command
        attention[0].pending = .permission(permission)
        attention[0].text = "Bash: \(command.prefix(120))…"
      }
      streaming = Task { [weak self] in
        var text = ""
        for word in 1... {
          try? await Task.sleep(for: .milliseconds(150))
          guard let self, !Task.isCancelled, self.running.contains(id) else { return }
          text += word.isMultiple(of: 40) ? "word \(word).\n\n" : "word \(word) "
          let item = Item(id: "\(id)-stream-\((word - 1) / 200)", kind: .text, text: text)
          if word.isMultiple(of: 200) { text = "" }
          if let index = self.items(id).firstIndex(where: { $0.id == item.id }) {
            self.transcripts[id]?[index] = item
            self.onEvent?(.items(sessionID: id, upserted: [item], removed: [], isRunning: true))
          } else {
            self.append([item], to: id)
          }
        }
      }
    }
  #endif

  func stop() {
    #if DEBUG
      streaming?.cancel()
    #endif
  }
  /// The sample is never notified.
  func register(apnsToken: String, environment: String) {}

  private var sessions = DemoMacConnection.sessions
  private var attention = DemoMacConnection.attention
  private var transcripts: [String: [Item]] = [:]
  private var counter = 0
  private var running: Set<String> = ["demo-docs", "demo-docs-review-1"]

  private func set(_ id: String, state: WireState) {
    guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
    sessions[index].state = state
    changed()
  }

  private func items(_ id: String) -> [Item] { transcripts[id] ?? Self.transcript(id) }

  func wake() async {}

  func request(_ body: RequestBody, timeout: Duration?) async throws -> ResponseResult {
    switch body {
    case .sessions: return .sessions(sessions)
    case .attention: return .attention(attention)
    case .projects:
      return .projects(
        [
          WireProject(folder: "/Users/demo/Projects/atlas", isOpen: true),
          WireProject(folder: "/Users/demo/Projects/beacon", isOpen: true),
        ], runner: nil)
    case .follow(let id, let last):
      return .page(Page.ending(count: last, of: items(id), isRunning: running.contains(id)))
    case .earlier(let id, let before, let count):
      return .page(Page.ending(before: before, count: count, of: items(id)))
    case .unfollow, .unpair: return .ok
    case .stop(let id), .sendNow(let id):
      running.remove(id)
      set(id, state: .idle)
      append([Item(id: next(), kind: .notice, text: "Stopped.")], to: id)
      return .ok
    case .end(let id):
      running.remove(id)
      set(id, state: .ended)
      append([Item(id: next(), kind: .notice, text: "Session ended.")], to: id)
      return .ok
    case .takeIntoWindow(let id):
      if let index = sessions.firstIndex(where: { $0.id == id }) { sessions[index].place = .window }
      attention = attention.map { item in
        var item = item
        if item.session.id == id {
          item.session.place = .window
          item.answerable = true
        }
        return item
      }
      changed()
      return .ok
    case .answerPermission(let id, let requestID, let verdict, _, _, _):
      answered(requestID, in: id, saying: verdict == .allow ? "Allowed." : "Denied.")
      return .ok
    case .answerQuestion(let id, let requestID, let answers):
      answered(requestID, in: id, saying: answers.values.sorted().joined(separator: "; "))
      return .ok
    case .answerForm(let id, let requestID, let action, _):
      answered(requestID, in: id, saying: action == .accept ? "Form sent." : "Form declined.")
      return .ok
    case .send(let id, let text):
      append(
        [
          Item(id: next(), kind: .prompt, text: text),
          Item(
            id: next(), kind: .text,
            text: "This is the sample Mac: on yours, the session would answer here."),
        ],
        to: id)
      attention.removeAll { $0.session.id == id && $0.requestID == nil }
      changed()
      return .sent(queued: false)
    case .start(let start):
      let id = next()
      sessions.insert(
        WireSession(
          id: id, title: String(start.prompt.prefix(40)), agent: start.agent ?? .claude,
          folder: start.folder, state: .working, lastActivity: .now, place: .window), at: 0)
      transcripts[id] = [Item(id: next(), kind: .prompt, text: start.prompt)]
      changed()
      return .started(sessionID: id)
    case .unknown: return .refused("Not in the demo.")
    }
  }

  private func next() -> String {
    counter += 1
    return "demo-item-\(counter)"
  }

  /// A request answered: gone from the Inbox a moment later, as the Mac's list moves.
  private func answered(_ requestID: String, in id: String, saying text: String) {
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(600))
      attention.removeAll { $0.requestID == requestID }
      append([Item(id: next(), kind: .notice, text: text)], to: id)
      changed()
    }
  }

  private func append(_ new: [Item], to id: String) {
    transcripts[id] = items(id) + new
    onEvent?(.items(sessionID: id, upserted: new, removed: [], isRunning: running.contains(id)))
  }

  private func changed() {
    onEvent?(.attentionChanged(attention))
    onEvent?(.sessionsChanged(sessions))
  }

  static let sessions: [WireSession] = [
    WireSession(
      id: "demo-build", title: "Fix the flaky upload test", agent: .claude,
      folder: "/Users/demo/Projects/atlas",
      state: .waiting, waitingFor: "Permission to run make test", model: "claude-opus-5-5",
      contextUsed: 84_000, contextLimit: 200_000,
      lastActivity: .now.addingTimeInterval(-90), place: .window, costUSD: 1.84,
      lastLine: "I'll run the suite again with the fix."),
    WireSession(
      id: "demo-docs", title: "Write the migration guide", agent: .codex,
      folder: "/Users/demo/Projects/atlas",
      state: .working, contextUsed: 251_000, contextLimit: 272_000,
      lastActivity: .now.addingTimeInterval(-20), place: .window, costUSD: 0.62,
      lastLine: "Drafting the section on breaking changes."),
    WireSession(
      id: "demo-review", title: "Review the API branch", agent: .claude,
      folder: "/Users/demo/Projects/beacon",
      state: .idle, waitingFor: "Shall I open a pull request?",
      lastActivity: .now.addingTimeInterval(-1800),
      place: .background, costUSD: 3.10, lastLine: "Shall I open a pull request?"),
    // Two reviewers of the guide, folded under its row.
    WireSession(
      id: "demo-docs-review-1", title: "Review: Write the migration guide", agent: .claude,
      folder: "/Users/demo/Projects/atlas", state: .working,
      lastActivity: .now.addingTimeInterval(-40), place: .window, readOnly: true, costUSD: 0.21,
      lastLine: "Checking every renamed API against the changelog.", parentID: "demo-docs",
      role: "review"),
    WireSession(
      id: "demo-docs-review-2", title: "Review: Write the migration guide", agent: .grok,
      folder: "/Users/demo/Projects/atlas", state: .idle,
      lastActivity: .now.addingTimeInterval(-300), place: .window, readOnly: true,
      lastLine: "Two examples still use the old initializer.", parentID: "demo-docs",
      role: "review"),
  ]

  static let attention: [WireAttention] = [
    WireAttention(
      session: sessions[0], kind: .permission, text: "Bash: make test", requestID: "r1",
      answerable: true,
      pending: .permission(
        WirePermission(
          tool: "Bash", target: "make test",
          suggestions: [.init(id: 0, label: "Always allow Bash(make test) for this session")]))),
    WireAttention(
      session: sessions[1], kind: .question, text: "Which format should the guide use?",
      requestID: "r2", answerable: true,
      pending: .question([
        WireQuestion(
          question: "Which format should the guide use?",
          options: [
            .init(label: "One page", description: "Every change on a single page"),
            .init(label: "By version", description: "A section per release"),
          ], multiSelect: false)
      ])),
    WireAttention(
      session: sessions[1], kind: .plan, text: "Migration guide", requestID: "r3", answerable: true,
      pending: .permission(
        WirePermission(
          tool: "ExitPlanMode", isPlan: true,
          plan:
            "# Migration guide\n\n1. List the breaking changes.\n2. Write a section for each.\n3. Add a checklist at the end."
        ))),
    WireAttention(
      session: sessions[0], kind: .elicitation, text: "github: Pick the repository",
      requestID: "r4", answerable: true,
      pending: .form(
        WireForm(
          server: "github", message: "Pick the repository to open the pull request in.",
          fields: [
            WireFormField(
              key: "repo", title: "Repository", kind: .choice,
              options: [
                .init(value: "atlas", title: "demo/atlas"),
                .init(value: "beacon", title: "demo/beacon"),
              ],
              isRequired: true, initial: .picks(["atlas"])),
            WireFormField(
              key: "draft", title: "Open as a draft", kind: .flag, initial: .flag(true)),
          ]))),
    WireAttention(
      session: sessions[2], kind: .askedInText, text: "Shall I open a pull request?",
      answerable: false),
  ]

  static func transcript(_ id: String) -> [Item] {
    [
      Item(
        id: "\(id)-1", kind: .prompt,
        text: "The upload test fails one run in five. Find out why and fix it."),
      Item(
        id: "\(id)-2", kind: .thinking,
        text: "Likely a race between the upload task and the temp folder cleanup."),
      Item(
        id: "\(id)-3", kind: .tool,
        tool: Tool(
          kind: .search, name: "Grep", target: "removeTemporaryFolder", status: .done,
          output: "Sources/Upload/Uploader.swift:88\nTests/UploadTests.swift:41")),
      Item(
        id: "\(id)-4", kind: .tool,
        tool: Tool(
          kind: .fileChange, name: "Edit", target: "Sources/Upload/Uploader.swift", status: .done,
          diff: [
            DiffLine(kind: .context, text: "    let file = try await stage(upload)"),
            DiffLine(kind: .removed, text: "    removeTemporaryFolder()"),
            DiffLine(kind: .added, text: "    defer { removeTemporaryFolder() }"),
          ])),
      Item(
        id: "\(id)-5", kind: .text,
        text:
          "The cleanup ran **before** the upload finished. Moving it into a `defer` keeps the folder until the task ends.\n\nI'll run the suite again with the fix."
      ),
    ]
  }
}

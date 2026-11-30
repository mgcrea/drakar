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
  }

  func stop() {}

  func request(_ body: RequestBody) async throws -> ResponseResult {
    switch body {
    case .sessions: return .sessions(Self.sessions)
    case .attention: return .attention(Self.attention)
    case .projects:
      return .projects(
        Self.sessions.map { WireProject(folder: $0.folder, isOpen: true) }, runner: nil)
    case .follow(let id, let last):
      return .page(Page.ending(count: last, of: Self.transcript(id), isRunning: id == "demo-build"))
    case .earlier(let id, let before, let count):
      return .page(Page.ending(before: before, count: count, of: Self.transcript(id)))
    case .unfollow, .unpair: return .ok
    default: return .refused("Not in the demo.")
    }
  }

  static let sessions: [WireSession] = [
    WireSession(
      id: "demo-build", title: "Fix the flaky upload test", agent: .claude,
      folder: "/Users/demo/Projects/atlas",
      state: .waiting, waitingFor: "Permission to run make test", model: "claude-opus-5-5",
      lastActivity: .now.addingTimeInterval(-90), place: .window, costUSD: 1.84,
      lastLine: "I'll run the suite again with the fix."),
    WireSession(
      id: "demo-docs", title: "Write the migration guide", agent: .codex,
      folder: "/Users/demo/Projects/atlas",
      state: .working, lastActivity: .now.addingTimeInterval(-20), place: .window, costUSD: 0.62,
      lastLine: "Drafting the section on breaking changes."),
    WireSession(
      id: "demo-review", title: "Review the API branch", agent: .claude,
      folder: "/Users/demo/Projects/beacon",
      state: .idle, waitingFor: "Shall I open a pull request?",
      lastActivity: .now.addingTimeInterval(-1800),
      place: .background, costUSD: 3.10, lastLine: "Shall I open a pull request?"),
  ]

  static let attention: [WireAttention] = [
    WireAttention(
      session: sessions[0], kind: .permission, text: "Bash: make test", requestID: "r1",
      answerable: true),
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

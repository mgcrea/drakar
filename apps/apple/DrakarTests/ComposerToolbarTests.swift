import AppKit
import DrakarKit
import SwiftUI
import Testing

@testable import Drakar

/// The composer's toolbar in a pane too narrow for every label: they fold to their icons in
/// turn, and nothing wraps or runs past the edge.
@MainActor
@Suite("The composer's toolbar at each width")
struct ComposerToolbarTests {
  private let folder: URL

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-toolbar-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  /// A session whose last reply cached for an hour, just now: the timer reads `60m`.
  private func warmSession() async throws -> AgentSession {
    let now = Date.now.formatted(.iso8601)
    let file = folder.appending(path: "warm.jsonl")
    try Data(
      [
        #"{"type":"user","timestamp":"\#(now)","message":{"role":"user","content":"Hi"}}"#,
        #"{"type":"assistant","timestamp":"\#(now)","message":{"id":"m1","model":"claude-opus-5-5","content":[{"type":"text","text":"Hello"}],"usage":{"input_tokens":3,"cache_creation_input_tokens":20000,"cache_read_input_tokens":0,"output_tokens":9,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":20000}}}}"#,
      ].joined(separator: "\n").appending("\n").utf8
    ).write(to: file)
    let session = AgentSession(
      folder: folder,
      resuming: ResumeTarget(
        sessionID: "warm", cwd: folder.path(percentEncoded: false),
        file: file.path(percentEncoded: false),
        accountDirectory: folder.path(percentEncoded: false), accountIsDefault: false))
    await session.loadHistory()
    guard case .warm = try #require(SessionPills.promptCache(of: session)).state(at: .now) else {
      throw CancellationError()
    }
    // The account is the test folder's own, so its list is no other test's.
    ModelCatalog.shared.record(
      [
        ModelOption(
          value: "default", resolvedModel: "claude-haiku-4-5", displayName: "Default"),
        ModelOption(
          value: "opus", resolvedModel: "claude-opus-5-5", displayName: "Opus 5.5",
          supportsAutoMode: true, effortLevels: ["low", "medium", "high"]),
      ], for: try #require(session.effectiveAccount), from: .launched(nil))
    session.setModel("opus")
    session.setEffort("high")
    let models = SessionPills.models(for: session, account: session.effectiveAccount)
    #expect(SessionPills.effortLevels(session, models: models).count == 3)
    return session
  }

  private func composer(_ session: AgentSession) -> some View {
    let item = ProjectSession(session: session)
    item.draft = "Hello"
    return ComposerView(
      text: SessionValue(item, \.draft), autoClose: SessionValue(item, \.armedAutoClose),
      canSend: true, isRunning: true, context: nil, pinned: [], unpin: { _ in },
      send: { _, _ in }, stop: {}, sessionFolder: folder, projectFolder: folder,
      takesFocus: false,
      pills: SessionPills(
        session: session, folder: folder, account: session.effectiveAccount,
        canMoveProvider: true, moveProvider: { _ in },
        gauge: ContextGauge(
          used: 148_000, window: ContextWindow(limit: 200_000, source: .reported)),
        contextActions: ContextPopoverActions(
          commands: { [] }, loadCommands: {}, showDetails: {})),
      review: ReviewControl(sessionAgent: .claude, refusal: { _, _ in nil }, start: { _, _ in }),
      fork: ForkControl(refusal: nil, fork: {}),
      // On, so that its button shows whatever the setting.
      remoteControl: RemoteControlControl(
        state: .on(RemoteControlLink(sessionURL: folder)), refusal: nil, set: { _ in }))
  }

  /// The timer was the one thing in the row that could give way, and wrapped to a letter a
  /// line, making the toolbar taller.
  @Test func nothingWrapsOrOverflowsAsItNarrows() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await warmSession()
    let host = NSHostingController(rootView: composer(session))
    let wide = host.sizeThatFits(in: CGSize(width: 1400, height: 2000))
    // At 506 these buttons are all icons, and nothing is left to fold: narrower still, the row
    // runs past the edge.
    for width in stride(from: 1000.0, through: 510, by: -10) {
      let size = host.sizeThatFits(in: CGSize(width: width, height: 2000))
      #expect(size.height == wide.height, "at \(width)")
      #expect(size.width <= width, "at \(width)")
    }
  }
}

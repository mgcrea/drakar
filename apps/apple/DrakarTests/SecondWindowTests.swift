import AppKit
import DrakarKit
import SupportKitTestHost
import SwiftUI
import Testing

@testable import Drakar

/// One window per project, whatever opened the second: macOS restoring its windows beside
/// Drakar's own reopening gave three projects two tabs each (2026-12-28).
@MainActor
@Suite("A second window on a project", .serialized)
struct SecondWindowTests {
  private let folder = FileManager.default.temporaryDirectory.appending(
    path: "drakar-second-\(UUID().uuidString)", directoryHint: .isDirectory)

  init() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  /// It closes without a project of its own, and what was asked of it goes to the first.
  @Test func itClosesAndHandsOverWhatWasAskedOfIt() async throws {
    let owner = Project(folder: folder)
    let ownerID = UUID()
    OpenSessions.shared.register(owner, window: ownerID)
    defer {
      owner.stopAll()
      OpenSessions.shared.unregister(window: ownerID)
      try? FileManager.default.removeItem(at: folder)
    }
    let path = folder.path(percentEncoded: false)
    let asked = ResumeTarget(
      sessionID: UUID().uuidString, cwd: path, file: path + "none.jsonl", accountDirectory: path,
      accountIsDefault: false)
    OpenSessions.shared.requestAttach(asked, in: path)

    let window = HostedWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .closable])
    window.isReleasedWhenClosed = false
    var hasClosed = false
    let closing = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: window, queue: nil
    ) { _ in MainActor.assumeIsolated { hasClosed = true } }
    defer { NotificationCenter.default.removeObserver(closing) }
    window.contentView = NSHostingView(
      rootView: ContentView(route: .constant(.project(folder))))
    window.layoutIfNeeded()

    let deadline = ContinuousClock.now + .seconds(10)
    while !hasClosed, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(hasClosed)
    #expect(OpenSessions.shared.projects.values.filter { $0.folder == folder }.count == 1)
    #expect(OpenSessions.shared.project(for: .project(folder)) === owner)
    #expect(owner.session(withID: asked.sessionID) != nil)
  }
}

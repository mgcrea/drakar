import AppKit
import DrakarKit
import Foundation
import SupportKit
import SupportKitTestHost
import SwiftUI
import Testing

@testable import Drakar

/// What one small change costs the main thread across eight project windows: a write to the
/// defaults that no view shows, one agent's token count, a letter added to the draft. Each redrew every window whole, which is
/// what made typing lag while agents worked (`docs/performance.md`). Off screen, so it says
/// nothing of drawing, and run only by `make bench-redraws`.
@MainActor
@Suite(
  "Redraw trigger benchmark",
  .enabled(if: ProcessInfo.processInfo.environment["DRAKAR_BENCH"] != nil),
  .serialized)
struct RedrawTriggerBench {
  private static let windows = 8
  private static let times = 20

  @MainActor private final class Stage {
    var windows: [NSWindow] = []
    var registered: [UUID] = []
    var projects: [Project] = []

    func layout() { for window in windows { window.contentView?.layoutSubtreeIfNeeded() } }

    func close() {
      registered.forEach(OpenSessions.shared.unregister(window:))
      for window in windows {
        window.contentView = nil
        window.close()
      }
    }
  }

  @Test func triggers() async throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "drakar-redraw-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let account = ClaudeAccount(
      directory: root.appending(path: "claude-config", directoryHint: .isDirectory),
      isDefault: false)
    let monitor = SessionMonitor(accounts: [account])
    await monitor.start()
    defer { monitor.stop() }

    let stage = Stage()
    defer { stage.close() }
    func open(_ name: String) throws -> Project {
      let folder = root.appending(path: name, directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let project = Project(folder: folder)
      project.monitor = monitor
      let id = UUID()
      OpenSessions.shared.register(project, window: id)
      stage.registered.append(id)
      return project
    }
    // The agent at work is in a project with no window here, so its own transcript is not in
    // the figures: what they say is what it costs the others.
    let fake = root.appending(path: "claude")
    try Self.writeAgent(at: fake)
    let working = try open("working").newSession(agent: .claude)
    working.session.executableOverride = fake
    working.session.accounts = { [] }
    working.session.makeTransport = { AgentProcess($0) }
    defer { working.session.stop() }

    for index in 0..<Self.windows {
      let project = try open("project-\(index)")
      for _ in 0..<3 { project.newSession(agent: .claude) }
      let window = HostedWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700))
      window.contentView = NSHostingView(
        rootView: HStack(spacing: 0) {
          ProjectSidebar(project: project).frame(width: 280)
          VStack(spacing: 0) {
            SessionTabStrip(project: project)
            SelectedSessionPane(project: project)
          }
        }
        .themed())
      stage.windows.append(window)
      stage.projects.append(project)
    }
    stage.layout()
    working.session.send("go")
    try await Bench.wait(for: fake.appendingPathExtension("ready"))
    // Until the windows have settled: each reads its folder and probes its agent first.
    for _ in 0..<160 {
      try await Task.sleep(for: .milliseconds(50))
      stage.layout()
    }

    // The notification alone: what a write posts, without writing to the person's defaults. No
    // value changes, so this is a write no view shows; `PreferenceTests` makes real ones.
    let defaults = try await cost(stage) {
      NotificationCenter.default.post(
        name: UserDefaults.didChangeNotification, object: SupportDefaults.store)
    }
    let step = fake.appendingPathExtension("step")
    let before = working.session.status.contextUsage
    let tokens = try await cost(stage) { try Data().write(to: step) }
    // Every one was taken, none folded into the next.
    #expect(before == nil && working.session.status.contextUsage?.input == Self.times * 1000)
    let item = try #require(stage.projects[0].selected)
    let letter = try await cost(stage) { item.draft += "a" }
    #expect(item.draft.count == Self.times)
    let quiet = try await cost(stage) {}

    func text(_ ms: Double) -> String { String(format: "%.1f ms", ms) }
    print(
      "BENCH redraws: \(Self.windows) windows; main thread for each: nothing \(text(quiet)); "
        + "defaults write no view shows \(text(defaults)); another agent's token count \(text(tokens)); "
        + "letter added to the draft \(text(letter))")
  }

  /// The windows as tabs of one group, as the app's are, and a line written by an agent in
  /// each one's folder: with the hidden ones kept in their windows, then out (`HiddenTabRest`).
  @Test func hiddenTabs() async throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "drakar-redraw-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let account = ClaudeAccount(
      directory: root.appending(path: "claude-config", directoryHint: .isDirectory),
      isDefault: false)
    let monitor = SessionMonitor(accounts: [account])
    let delay = HiddenTabRest.delay
    defer { HiddenTabRest.delay = delay }
    HiddenTabRest.delay = .seconds(600)

    let stage = Stage()
    defer { stage.close() }
    for index in 0..<Self.windows {
      let folder = root.appending(path: "project-\(index)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let project = Project(folder: folder)
      project.monitor = monitor
      project.showsEnded = true
      let id = UUID()
      OpenSessions.shared.register(project, window: id)
      stage.registered.append(id)
      for _ in 0..<3 { project.newSession(agent: .claude) }
      let window = HostedWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
        styleMask: [.titled, .resizable])
      window.contentView = NSHostingView(
        rootView: HStack(spacing: 0) {
          ProjectSidebar(project: project).frame(width: 280)
          VStack(spacing: 0) {
            SessionTabStrip(project: project)
            SelectedSessionPane(project: project)
          }
        }
        .themed())
      if let first = stage.windows.first {
        first.addTabbedWindow(window, ordered: .above)
      }
      stage.windows.append(window)
      stage.projects.append(project)
    }
    let group = try #require(stage.windows[0].tabGroup)
    group.selectedWindow = stage.windows[0]
    var written = 0
    func write() {
      written += 1
      monitor.setProviders(
        stage.projects.enumerated().flatMap { index, project in
          (0..<40).map { number in
            var summary = SessionSummary(
              sessionID: "p\(index)-\(number)", account: account,
              file: root.appending(path: "p\(index)-\(number).jsonl"),
              modified: Date(timeIntervalSinceReferenceDate: Double(number)),
              size: number == 0 ? written : 1)
            summary.cwd = project.folder.path(percentEncoded: false)
            return summary
          }
        })
    }
    write()
    for _ in 0..<160 {
      try await Task.sleep(for: .milliseconds(50))
      stage.layout()
    }
    let kept = try await cost(stage, write)

    // Looked at again, now that a hidden tab rests at once.
    HiddenTabRest.delay = .milliseconds(10)
    group.selectedWindow = stage.windows[1]
    for window in stage.windows { group.selectedWindow = window }
    let clock = ContinuousClock()
    group.selectedWindow = stage.windows[0]
    for _ in 0..<40 {
      try await Task.sleep(for: .milliseconds(50))
      stage.layout()
    }
    // Keys in the sidebar, which AppKit gives them to here, keep it in its window
    // (`RestingView`). While one types they are in the composer.
    let listed = try await cost(stage, write)
    for window in stage.windows.dropFirst() { window.makeFirstResponder(nil) }
    for _ in 0..<40 {
      try await Task.sleep(for: .milliseconds(50))
      stage.layout()
    }
    let resting = try await cost(stage, write)
    let quiet = try await cost(stage) {}
    let shown = clock.measure {
      group.selectedWindow = stage.windows[1]
      stage.windows[1].contentView?.layoutSubtreeIfNeeded()
    }

    func text(_ ms: Double) -> String { String(format: "%.1f ms", ms) }
    print(
      "BENCH hidden tabs: \(Self.windows) tabs, a line written in each project: main thread "
        + "\(text(kept)) with hidden tabs updating, \(text(resting)) with them resting, "
        + "\(text(listed)) with the keys left in their sidebars, "
        + "nothing \(text(quiet)); a resting tab shown in \(text(Bench.ms(shown)))")
  }

  /// Main thread CPU milliseconds for each `trigger`, its updates and layout included.
  private func cost(_ stage: Stage, _ trigger: () throws -> Void) async throws -> Double {
    let start = Bench.mainThreadCPU()
    for _ in 0..<Self.times {
      try trigger()
      for _ in 0..<6 {
        try await Task.sleep(for: .milliseconds(25))
        stage.layout()
      }
    }
    return Bench.ms(Bench.mainThreadCPU() - start) / Double(Self.times)
  }

  /// A `claude` that says one more message, with more tokens in its context, each time
  /// `<file>.step` appears.
  private static func writeAgent(at fake: URL) throws {
    let script = """
      #!/bin/sh
      read -r line
      printf '%s\\n' '{"type":"system","subtype":"init","cwd":"/tmp","session_id":"s-redraw","model":"m","permissionMode":"default"}'
      while read -r line; do case "$line" in *'"type":"user"'*) break;; esac; done
      touch "$0.ready"
      i=1
      while [ -f "$0" ]; do
        if [ -f "$0.step" ]; then
          rm -f "$0.step"
          printf '%s\\n' '{"type":"assistant","message":{"id":"m'$i'","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":'$i'000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":1}},"parent_tool_use_id":null,"session_id":"s-redraw"}'
          i=$((i + 1))
        fi
        sleep 0.02
      done

      """
    try Data(script.utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
  }
}

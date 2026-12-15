import AppKit
import DrakarKit
import Foundation
import SwiftUI
import Testing

@testable import Drakar

/// What whole project windows cost the main thread, which `SessionStreamingBench` cannot say:
/// it hosts the session pane alone. Here each project has its window, a tab of one group as
/// the app's are, with its sidebar listing sessions live elsewhere and ended ones, its tab
/// strip, its session pane and Next Session Needing You's reading of every window. Other
/// sessions write their transcripts meanwhile, as agents at work in terminals do, and one
/// session streams in the window shown.
///
/// By the number of windows and the size of the one shown, so the figures say what scales
/// with which. Not the app's `ContentView`: no inspector, no terminal, and the sidebar's git
/// panes stay folded. Not a test either, and run only by `make bench-window`.
@MainActor
@Suite(
  "Project window benchmark",
  .enabled(if: ProcessInfo.processInfo.environment["DRAKAR_BENCH"] != nil),
  .serialized)
struct ProjectWindowBench {
  private let root: URL
  private let fake: URL
  private let account: ClaudeAccount

  private static let history = 60
  private static let tokens = 600
  private static let pace = "0.01"
  /// Sessions each project lists as live elsewhere, and as ended.
  private static let liveElsewhere = 4
  private static let ended = 40
  /// Lines each live session writes a second while the others' writing is measured.
  private static let linesASecond = 5
  /// How long each span is measured.
  private static let span = Duration.seconds(8)

  nonisolated enum Size: String, CaseIterable {
    case small, large

    var size: NSSize {
      switch self {
      case .small: NSSize(width: 1100, height: 700)
      case .large: NSSize(width: 2600, height: 1500)
      }
    }
  }

  nonisolated struct Case: CustomTestStringConvertible, Sendable {
    let windows: Int
    let size: Size
    var testDescription: String { "\(windows) windows, \(size.rawValue)" }
  }

  nonisolated static let cases = [1, 4, 8].flatMap { windows in
    Size.allCases.map { Case(windows: windows, size: $0) }
  }

  init() throws {
    root = FileManager.default.temporaryDirectory.appending(
      path: "drakar-window-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    fake = root.appending(path: "claude")
    try Bench.writeStandIn(at: fake, history: Self.history, tokens: Self.tokens, pace: Self.pace)
    account = ClaudeAccount(
      directory: root.appending(path: "claude-config", directoryHint: .isDirectory),
      isDefault: false)
  }

  @Test(arguments: cases)
  func projectWindows(_ bench: Case) async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    // Each project's transcripts and the registry of its live sessions, before anything
    // reads them.
    var live: [URL] = []
    let folders = try (0..<bench.windows).map { index in
      let folder = root.appending(path: "project-\(index)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      live += try seed(folder, index: index)
      return folder
    }
    let monitor = SessionMonitor(accounts: [account])
    await monitor.start()
    defer { monitor.stop() }

    var windows: [NSWindow] = []
    var registered: [UUID] = []
    var projects: [Project] = []
    defer {
      registered.forEach(OpenSessions.shared.unregister(window:))
      for window in windows { window.close() }
    }
    for folder in folders {
      let project = Project(folder: folder)
      project.monitor = monitor
      project.showsEnded = true
      await monitor.include(folder: ProjectPath.normalize(folder))
      let id = UUID()
      OpenSessions.shared.register(project, window: id)
      registered.append(id)
      projects.append(project)
    }
    // The first project's session streams; the others each hold an idle tab.
    let item = projects[0].newSession(agent: .claude)
    item.session.executableOverride = fake
    item.session.accounts = { [] }
    item.session.makeTransport = { AgentProcess($0) }
    defer { item.session.stop() }
    for project in projects.dropFirst() { project.newSession(agent: .claude) }

    for project in projects {
      let window = NSWindow(
        contentRect: NSRect(origin: NSPoint(x: 80, y: 80), size: bench.size.size),
        styleMask: [.titled, .resizable, .unifiedTitleAndToolbar], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(rootView: ProjectWindowStandIn(project: project))
      project.workspace.window = window
      if let first = windows.first {
        // A tab behind the first, as the app's project windows are: built and updated, not
        // drawn.
        first.addTabbedWindow(window, ordered: .above)
      } else {
        // Above the windows of whoever is using the Mac: SwiftUI holds back the updates of
        // a window nothing of shows.
        window.level = .floating
        window.orderFrontRegardless()
      }
      windows.append(window)
    }
    windows[0].tabGroup?.selectedWindow = windows[0]

    item.session.send("go")
    try await Bench.wait(for: fake.appendingPathExtension("ready"))
    // The history, the sidebars' lists and the first reading of every window land and draw.
    // Longer with more windows: eight were still settling 3 s in, and read as 23% quiet.
    try await Task.sleep(for: .seconds(3 + bench.windows))
    let listed = projects.map { $0.listedGroups.elsewhere.count }
    #expect(listed.allSatisfy { $0 == Self.liveElsewhere })

    let quiet = try await measure {}
    let writer = Self.write(to: live)
    defer { writer.cancel() }
    // The first FSEvents batches are read and the lists settle before the span.
    try await Task.sleep(for: .seconds(1))
    let writing = try await measure {}
    // To the stream's end rather than over the span: on a loaded Mac the stand-in's 600
    // tokens took more than 8 s.
    let streaming = try await measure(until: fake.appendingPathExtension("done")) {
      try Data().write(to: fake.appendingPathExtension("go"))
    }

    func share(_ spent: Spent) -> String {
      let server = spent.server.map { String(format: "%.0f%%", 100 * Bench.ms($0) / spent.wall) }
      return String(
        format: "%.1f%% (WindowServer %@)", 100 * Bench.ms(spent.main) / spent.wall,
        server ?? "unread")
    }
    print(
      "BENCH window: \(bench.windows) windows \(bench.size.rawValue) "
        + "\(Int(bench.size.size.width))x\(Int(bench.size.size.height)); main thread of a core: "
        + "quiet \(share(quiet)); others writing \(share(writing)); "
        + "streaming too \(share(streaming))")
  }

  private struct Spent {
    let main: Duration
    let server: Duration?
    /// Milliseconds of wall time.
    let wall: Double
  }

  /// The main thread's CPU, and the window server's, from `start` over `span`, or until
  /// `end` exists and what it announced is drawn.
  private func measure(until end: URL? = nil, _ start: () throws -> Void) async throws -> Spent {
    let clock = ContinuousClock()
    let began = clock.now
    let server = Bench.windowServerCPU()
    let main = Bench.mainThreadCPU()
    try start()
    if let end {
      try await Bench.wait(for: end)
      try await Task.sleep(for: .milliseconds(500))
    } else {
      try await Task.sleep(for: Self.span)
    }
    let spent = Bench.mainThreadCPU() - main
    let wall = Bench.ms(clock.now - began)
    let serverSpent = Bench.windowServerCPU().flatMap { end in server.map { end - $0 } }
    return Spent(main: spent, server: serverSpent, wall: wall)
  }

  /// A project folder's transcripts under the account, some of them of sessions the registry
  /// says are live in another process. Returns the live ones' files.
  private func seed(_ folder: URL, index: Int) throws -> [URL] {
    let path = ProjectPath.normalize(folder)
    let transcripts = account.directory.appending(
      path: "projects/\(ProjectPath.encodedPrefixes(for: path)[0])", directoryHint: .isDirectory)
    let registry = account.directory.appending(path: "sessions", directoryHint: .isDirectory)
    for directory in [transcripts, registry] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    // Alive, and no descendant of this process, whose own sessions the registry's reader
    // leaves out.
    let pid = getppid()
    var live: [URL] = []
    for number in 0..<(Self.liveElsewhere + Self.ended) {
      let id = "p\(index)-s\(number)"
      let file = transcripts.appending(path: "\(id).jsonl")
      let first =
        #"{"type":"user","cwd":"\#(path)","sessionId":"\#(id)","message":{"role":"user","content":"Prompt \#(number) of project \#(index)"}}"#
        + "\n"
      try Data(first.utf8).write(to: file)
      guard number < Self.liveElsewhere else { continue }
      live.append(file)
      let entry =
        #"{"pid":\#(pid),"sessionId":"\#(id)","entrypoint":"cli","status":"busy","cwd":"\#(path)","updatedAt":\#(Int(Date.now.timeIntervalSince1970 * 1000))}"#
      try Data(entry.utf8).write(to: registry.appending(path: "\(id).json"))
    }
    return live
  }

  /// Appends a reply's line to each of `files` in turn, `linesASecond` a second each, until
  /// cancelled: what agents at work elsewhere do to the transcripts every window lists.
  private static func write(to files: [URL]) -> Task<Void, Never> {
    let line =
      #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"A line of a reply written by a session at work in another process."}]}}"#
      + "\n"
    let pause = Duration.milliseconds(1000 / linesASecond)
    return Task.detached {
      let handles = files.compactMap { try? FileHandle(forWritingTo: $0) }
      defer { for handle in handles { try? handle.close() } }
      while !Task.isCancelled {
        for handle in handles {
          _ = try? handle.seekToEnd()
          try? handle.write(contentsOf: Data(line.utf8))
        }
        try? await Task.sleep(for: pause)
      }
    }
  }
}

/// A project window's main parts, without the app's scene: the sidebar, the tab strip over
/// the session pane, and the toolbar item that follows every window's attention.
private struct ProjectWindowStandIn: View {
  let project: Project

  var body: some View {
    NavigationSplitView {
      ProjectSidebar(project: project)
        .navigationSplitViewColumnWidth(min: 200, ideal: 280, max: 560)
    } detail: {
      VStack(spacing: 0) {
        SessionTabStrip(project: project)
        SelectedSessionPane(project: project)
      }
    }
    .toolbar {
      ToolbarItem { NextNeedingYouToolbarItem(project: project) }
    }
  }
}

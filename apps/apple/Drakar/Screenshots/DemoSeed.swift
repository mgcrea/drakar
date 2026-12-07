#if DEBUG

  import AppKit
  import DrakarKit
  import OSLog
  import SwiftUI

  /// Screenshot mode: Drakar photographed instead of Drakar used.
  ///
  /// Inert unless `-ScreenshotMode YES` is on the command line, which `appshot capture`
  /// passes and nothing else does. `#if DEBUG` in its entirety, so no shipped binary has it
  /// (`ScreenshotMode` is the always-compiled half, the constant `false` in Release).
  ///
  /// A capture is a second Drakar beside the person's own, under the same bundle id, so it
  /// would otherwise read and write their preferences, list their transcripts, and reach
  /// their session host and its live sessions. Two things keep it off all of that:
  ///
  /// - **A home and a bundle id of its own.** Before anything else runs, `enterFixtureHome`
  ///   writes a fixed home folder (`DemoFixture`) and re-executes the process from a clone of
  ///   the bundle carrying `bundleID`, with `HOME` and `CFFIXED_USER_HOME` pointing at the
  ///   home. `execv` keeps the pid, which is what appshot follows. Preferences (keyed by
  ///   bundle id, which `HOME` alone does not move), Application Support, `~/.claude`,
  ///   `~/.codex` and the session host's socket then all resolve to the capture's own, and
  ///   the home is written afresh every launch.
  /// - **`AppEnvironment.isIsolated`**, which every guard on something that is not a file
  ///   under the home reads: the session host, the runner, iCloud settings, the MCP server,
  ///   updates, keep-awake, the `drakar` command and the editor bridge.
  ///
  /// The fixture's dates are offsets from the launch, written as it starts, so a relative
  /// time ("3m ago", "resets in 2h 14m") draws the same on every run. An absolute one would
  /// not: none of the staged screens shows one, and one that starts to must be pinned.
  nonisolated enum DemoSeed {

    // MARK: - Launch arguments

    /// The names `appshot` passes. Changing one means changing the Makefile's `DEMO_ARGS`.
    private enum Key {
      static let mode = "ScreenshotMode"
      static let stage = "ScreenshotStage"
      static let readyFile = "ScreenshotReadyFile"
      static let appearance = "ScreenshotAppearance"
      static let display = "ScreenshotDisplay"
    }

    /// Set by `enterFixtureHome` for the process it re-executes into.
    private static let homeVariable = "DRAKAR_SCREENSHOT_HOME"
    private static let launchVariable = "DRAKAR_SCREENSHOT_LAUNCH"

    /// The argument domain only, never `UserDefaults.standard` as a whole: one `defaults
    /// write … ScreenshotMode YES` would otherwise put every later launch of the Debug build
    /// into demo mode.
    private static func argument(_ key: String) -> String? {
      let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
      switch arguments[key] {
      case let value as String: return value
      case let value as Bool: return value ? "YES" : "NO"
      case let value as NSNumber: return value.stringValue
      default: return nil
      }
    }

    /// Only once inside the fixture home and under the capture's own bundle id: before the
    /// re-exec nothing may run as a capture, and nothing may ever run as one under the app's.
    static var isEnabled: Bool {
      ProcessInfo.processInfo.environment[homeVariable] != nil
        && Bundle.main.bundleIdentifier == bundleID && isRequested
    }

    /// `-ScreenshotMode YES` on the command line, read the way the argument domain reads it:
    /// the last occurrence wins. `enterFixtureHome`, which runs before the domain may be
    /// read, and `isEnabled` must never disagree, or a process re-executed into the capture's
    /// home would run with none of its guards.
    private static var isRequested: Bool {
      let arguments = CommandLine.arguments
      guard let index = arguments.lastIndex(of: "-\(Key.mode)"), index + 1 < arguments.count
      else { return false }
      return ["yes", "true", "1"].contains(arguments[index + 1].lowercased())
    }

    // MARK: - The fixture home

    /// Called first thing in `DrakarMain`. On a capture's first entry, writes the fixture
    /// home and re-executes into it; never returns then. Anything else returns at once.
    ///
    /// Read from `CommandLine.arguments`, not `UserDefaults`: CFPreferences must not have
    /// started before the home is moved, or it keeps the person's.
    static func enterFixtureHome() {
      let environment = ProcessInfo.processInfo.environment
      if environment[homeVariable] != nil {
        // Inside: a re-executed capture must be one, or it runs unguarded in the clone.
        guard isEnabled else { fail("re-executed into the capture's home, but not as a capture") }
        return
      }
      guard isRequested else { return }

      let root = URL(filePath: rootPath, directoryHint: .isDirectory)
      let home = root.appending(path: "home", directoryHint: .isDirectory)
      let executable: URL
      let launch: Date
      do {
        try claim(root)
        executable = try ownBundle(in: root)
        // After the clone, whose signing takes seconds after a build: every date in the
        // fixture is an offset from this, and the screen is drawn a moment after it.
        launch = Date()
        try DemoFixture(home: home, now: launch).write()
      } catch {
        fail("could not prepare the capture: \(error)")
      }

      let path = home.path(percentEncoded: false)
      setenv("HOME", path, 1)
      setenv("CFFIXED_USER_HOME", path, 1)
      setenv(homeVariable, path, 1)
      setenv(launchVariable, String(launch.timeIntervalSince1970), 1)
      // From the URL, not `path`, which ends in a slash: `\(path)/bin` put `home//bin/codex`
      // in the account picker, where it shows.
      let bin = home.appending(path: "bin").path(percentEncoded: false)
      setenv("PATH", "\(bin):/usr/bin:/bin:/usr/sbin:/sbin", 1)
      // The person's own agent homes, if their environment names any, are not this one's.
      for name in ["CLAUDE_CONFIG_DIR", "CODEX_HOME", "GROK_HOME", "XDG_CONFIG_HOME"] {
        unsetenv(name)
      }
      // Git must not read the person's ~/.gitconfig (it follows HOME now) nor the system's.
      setenv("GIT_CONFIG_NOSYSTEM", "1", 1)

      // argv[0] names the clone, so `ps` shows what runs.
      let arguments = [executable.path(percentEncoded: false)] + CommandLine.arguments.dropFirst()
      var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
      argv.append(nil)
      execv(executable.path(percentEncoded: false), argv)
      fail("could not re-execute into the fixture home: \(String(cString: strerror(errno)))")
    }

    /// A fixed path, not the per-user temporary folder: transcripts and tool results show
    /// absolute paths, and a golden taken on one Mac must match a capture on another. Spelled
    /// `/tmp`, which is how Foundation standardises `/private/tmp`: the home must read the
    /// same way the project paths do, or nothing abbreviates to `~`.
    private static let rootPath = "/tmp/drakar-screenshots"

    /// Takes the capture folder for this run, refusing one that is not this user's own
    /// directory (`/tmp` is everyone's: a planted symlink would point the fixture's deletes
    /// elsewhere, a planted clone would be executed) or that another capture holds (each
    /// rewrites the home and may re-clone the bundle the other runs from).
    ///
    /// The lock is an `flock` on a descriptor the re-executed process inherits, so it holds
    /// for the capture's whole life and goes with it, however it ends. `launched()` keeps
    /// the agents' processes from inheriting it in turn.
    private static func claim(_ root: URL) throws {
      let path = root.path(percentEncoded: false)
      var info = stat()
      if lstat(path, &info) != 0 {
        try FileManager.default.createDirectory(
          at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        guard lstat(path, &info) == 0 else { fail("\(path) could not be created") }
      }
      guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
        fail("\(path) is not a directory of this user's: remove it and capture again")
      }
      let descriptor = open(path + "/capture.lock", O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
      guard descriptor >= 0 else { fail("\(path)/capture.lock could not be opened") }
      // EWOULDBLOCK is another capture still holding the lock, which is expected when one
      // capture overlaps the next. Leave without a crash report. Any other error is broken.
      guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
        if errno == EWOULDBLOCK {
          refuse("another Drakar capture is running from \(path): one at a time")
        }
        fail("could not lock \(path)/capture.lock: \(String(cString: strerror(errno)))")
      }
      setenv(lockVariable, String(descriptor), 1)
    }

    private static let lockVariable = "DRAKAR_SCREENSHOT_LOCK"

    /// The bundle id a capture runs under, so that nothing keyed by the app's own reaches
    /// the person's: their preferences above all, which cfprefsd keeps by bundle id whatever
    /// `HOME` says (measured: a capture under the app's own id read all 1,521 of their keys).
    static let bundleID = "io.mgcrea.Drakar.screenshots"

    /// A clone of this bundle carrying `bundleID`, signed ad hoc (the edited Info.plist breaks
    /// the original seal), and the executable in it to re-execute into. Made again only when
    /// the build changed: cloning is instant on APFS, signing takes a few seconds.
    private static func ownBundle(in root: URL) throws -> URL {
      // Launched from the clone itself (to read a stage's state line): nothing to make.
      if Bundle.main.bundleIdentifier == bundleID, let executable = Bundle.main.executableURL {
        return executable
      }
      let files = FileManager.default
      let source = Bundle.main.bundleURL
      let copy = root.appending(path: "Drakar Screenshots.app", directoryHint: .isDirectory)
      let name = Bundle.main.executableURL?.lastPathComponent ?? "Drakar"
      let stampFile = root.appending(path: "bundle-stamp")
      // The code signature's resource list too: Xcode rewrites it whenever anything in the
      // bundle changed (an asset, a framework, a kit's resources), not only the executable.
      let stamp =
        [
          "Contents/MacOS/\(name)", "Contents/MacOS/\(name).debug.dylib", "Contents/Info.plist",
          "Contents/_CodeSignature/CodeResources",
        ]
        .map { path -> String in
          let attributes = try? files.attributesOfItem(
            atPath: source.appending(path: path).path(percentEncoded: false))
          let date = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
          return "\(path) \(date) \(attributes?[.size] as? Int ?? 0)"
        }
        .joined(separator: "\n") + "\n" + source.path(percentEncoded: false)
      let executable = copy.appending(path: "Contents/MacOS/\(name)")
      if (try? String(contentsOf: stampFile, encoding: .utf8)) == stamp,
        files.fileExists(atPath: executable.path(percentEncoded: false))
      {
        return executable
      }
      try files.createDirectory(at: root, withIntermediateDirectories: true)
      if files.fileExists(atPath: copy.path(percentEncoded: false)) {
        try files.removeItem(at: copy)
      }
      try files.copyItem(at: source, to: copy)
      let plist = copy.appending(path: "Contents/Info.plist")
      var info =
        try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
        as? [String: Any] ?? [:]
      info["CFBundleIdentifier"] = bundleID
      info["CFBundleName"] = "Drakar Screenshots"
      try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: plist)
      let sign = Process()
      sign.executableURL = URL(filePath: "/usr/bin/codesign")
      sign.arguments = ["--force", "--deep", "--sign", "-", copy.path(percentEncoded: false)]
      sign.standardOutput = FileHandle.nullDevice
      sign.standardError = FileHandle.nullDevice
      try sign.run()
      sign.waitUntilExit()
      guard sign.terminationStatus == 0 else {
        throw CocoaError(
          .executableLoad,
          userInfo: [NSLocalizedDescriptionKey: "codesign of the capture bundle failed"])
      }
      try stamp.write(to: stampFile, atomically: true, encoding: .utf8)
      return executable
    }

    /// The capture's preferences, emptied before anything reads them. cfprefsd keeps them by
    /// bundle id in the person's own Library whatever `HOME` says, so without this a project
    /// tracked by one capture is still listed by the next (seen: Home listed every fixture
    /// folder of every earlier run). Only ever `bundleID`'s domain, never the app's.
    static func forgetEarlierCaptures() {
      guard isEnabled, Bundle.main.bundleIdentifier == bundleID else { return }
      UserDefaults.standard.removePersistentDomain(forName: bundleID)
    }

    /// The fixture home, inside the re-executed process.
    static var home: URL {
      URL(
        filePath: ProcessInfo.processInfo.environment[homeVariable] ?? NSHomeDirectory(),
        directoryHint: .isDirectory)
    }

    /// When the fixture was written: every date in it is an offset from this.
    static var launch: Date {
      let seconds = ProcessInfo.processInfo.environment[launchVariable].flatMap(Double.init)
      return seconds.map(Date.init(timeIntervalSince1970:)) ?? .now
    }

    // MARK: - Stages

    enum Stage: String, CaseIterable {
      /// Home: the projects, each agent's sessions, every account's usage.
      case home
      /// The hero: a finished Claude Code turn with its edit, its test run and its cost.
      case session
      /// Claude Code, Codex and Grok Build tabs on one project; the Codex one shown.
      case agents
      /// A session asking for a permission, in its composer.
      case attention
      /// The Changes pane, with a file's diff open beside the session.
      case changes
      /// Codex reviewing the hero's work in a read-only tab beside it, its finding shown.
      case review
      /// The same review sent back: the hero's Claude Code session takes it and fixes it.
      case reviewed
      /// A Claude Code session moved to Grok Build, which carries on from the hand-over.
      case moved
      /// The hero's window with the toolbar's account picker open: two Claude Code accounts,
      /// Codex, Grok Build and Antigravity, each with its limits.
      case accounts
    }

    /// Fails loudly on an unknown stage: a capture that fell back to the default screen
    /// would be a correct-looking picture of the wrong thing.
    static var stage: Stage {
      guard let raw = argument(Key.stage) else { return .home }
      guard let stage = Stage(rawValue: raw) else { fail("unknown stage \(raw)") }
      return stage
    }

    /// The project folder a stage opens its first window on; nil for home.
    static var stageFolder: URL? {
      stage == .home ? nil : DemoFixture.projectFolder(DemoFixture.heroProject, in: home)
    }

    /// Opens the stage's tabs in the project the first window opened on, then says ready.
    @MainActor static func stage(_ project: Project) {
      Task { @MainActor in
        let ids = DemoFixture.tabOrder(for: stage)
        let folder = project.folder.path(percentEncoded: false)
        // Codex's and Grok's sessions are listed by a scan that starts once the accounts
        // are read, a moment after the transcripts: wait for every one the stage opens.
        let summaries = await waitFor("the stage's sessions to be listed") {
          let summaries = SessionMonitor.shared.summaries(under: folder)
          let listed = Set(summaries.map(\.sessionID))
          return ids.allSatisfy(listed.contains) ? summaries : nil
        }
        var opened: [String: ProjectSession] = [:]
        for id in ids {
          guard let summary = summaries.first(where: { $0.sessionID == id }),
            let target = ResumeTarget(summary)
          else { fail("fixture session \(id) cannot be resumed") }
          let item = project.attach(target, focusingComposer: false)
          // As a restore sets it: the row's last activity and gauge. Left to the file
          // watcher, it lands before the tab on one run and after it on the next.
          item.preview = summary
          opened[id] = item
        }
        // The empty session a new project window starts with: not part of any stage.
        for item in project.tabs where !ids.contains(item.session.sessionID ?? "") {
          project.remove(item)
        }
        let shown: ProjectSession
        if stage == .review || stage == .reviewed {
          guard let origin = opened[DemoFixture.ID.flakyTest] else { fail("no session to review") }
          shown = await stageReview(of: origin, in: project, sendsBack: stage == .reviewed)
        } else if stage == .moved {
          guard let item = opened[DemoFixture.shownSession(for: stage)] else {
            fail("no session to move")
          }
          shown = await stageMove(item, in: project)
        } else if stage == .attention {
          // A live turn: the fake `claude` answers the prompt by asking to run a command,
          // and the permission waits in the composer.
          shown = project.newSession(agent: .claude)
          shown.session.send(DemoFixture.attentionPrompt)
          _ = await waitFor("the permission request") {
            shown.session.transcript.pendingPermissions.isEmpty ? nil : true
          }
        } else {
          guard let item = opened[DemoFixture.shownSession(for: stage)] else {
            fail("stage \(stage) shows no tab")
          }
          shown = item
          project.showTab(shown, focusingComposer: false)
          await shown.session.loadHistory()
        }
        if let call = DemoFixture.openedCall(for: stage) {
          // A moment for the transcript to lay its cards out, then open the one asked for.
          try? await Task.sleep(for: .milliseconds(300))
          shown.reveal(call: call)
          // Again once the card has opened and the rows above it are measured: the first
          // scroll lands on estimated heights, a couple of points off from run to run.
          try? await Task.sleep(for: .milliseconds(700))
          shown.reveal(call: call)
        }
        if let path = DemoFixture.openedFile(for: stage) {
          // A click in Changes opens the diff, not the file. Working tree: the fixture
          // leaves the hero's edits unstaged.
          let source = ChangesTab.Source(
            root: project.folder, path: path, side: .workingTree)
          project.workspace.openChanges(source)
          _ = await waitFor("the diff of \(path)") { () -> Bool? in
            guard let tab = project.workspace.activeTab?.changes else { return nil }
            switch tab.state {
            case .loaded(let file): return file == nil ? nil : true
            case .failed(let reason): fail("the diff of \(path) failed: \(reason)")
            case .loading: return nil
            }
          }
        }
        if stage == .accounts {
          await stageAccounts()
        }
        signalReady(project: project)
      }
    }

    /// Asks Codex to review `origin`'s work, as the composer's Review menu does, through the
    /// fake `codex`'s scripted review. Kept, the review is shown in its own tab; sent back,
    /// `origin` is shown once Claude Code's answer to it has landed.
    @MainActor private static func stageReview(
      of origin: ProjectSession, in project: Project, sendsBack: Bool
    ) async -> ProjectSession {
      ClaudeChoice.defaults.set(sendsBack, forKey: PreferenceKey.reviewSendsBack)
      project.showTab(origin, focusingComposer: false)
      await origin.session.loadHistory()
      guard let reviewer = await project.review(origin, with: .codex) else {
        fail("the review did not start")
      }
      _ = await waitFor("Codex's review") {
        reviewer.session.transcript.turnEnd == .completed ? true : nil
      }
      guard sendsBack else {
        project.showTab(reviewer, focusingComposer: false)
        return reviewer
      }
      _ = await waitFor("Claude Code's answer to the review") {
        let transcript = origin.session.transcript
        return project.reviewers(of: origin).isEmpty && transcript.turnEnd == .completed
          && transcript.entries.contains { $0.id == DemoFixture.ID.refundEdit } ? true : nil
      }
      return origin
    }

    /// Moves `item` to Grok Build, as the provider pill's Move to does, and shows its
    /// replacement once Grok's scripted turn has landed.
    @MainActor private static func stageMove(
      _ item: ProjectSession, in project: Project
    ) async -> ProjectSession {
      project.showTab(item, focusingComposer: false)
      await item.session.loadHistory()
      guard let index = project.sessions.firstIndex(where: { $0.id == item.id }),
        await project.moveProvider(item, to: .grok)
      else { fail("the move did not start") }
      let moved = project.sessions[index]
      _ = await waitFor("Grok Build's turn after the move") {
        let transcript = moved.session.transcript
        return transcript.turnEnd == .completed
          && transcript.entries.contains { $0.id == DemoFixture.ID.themeWrite } ? true : nil
      }
      project.showTab(moved, focusingComposer: false)
      return moved
    }

    /// Opens the account picker once every row it lists has its reading, so no meter is
    /// drawn on one run and missing on the next.
    @MainActor private static func stageAccounts() async {
      let store = AccountStore.shared
      _ = await waitFor("every account's limits") {
        store.accounts.count == 2
          && store.accounts.allSatisfy { store.usage(for: $0) != nil }
          && store.codexUsage != nil && store.grokUsage != nil && store.agyUsage != nil
          ? true : nil
      }
      NotificationCenter.default.post(name: ScreenshotMode.showAccounts, object: nil)
      _ = await waitFor("the account picker") {
        NSApp.windows.contains { $0.isVisible && $0.className.contains("Popover") } ? true : nil
      }
      // The popover's own fade-in, and its rows' paths, found a moment after it opens.
      try? await Task.sleep(for: .milliseconds(800))
    }

    /// Home has nothing to open; it is ready once the sessions are listed.
    @MainActor static func stageHome() {
      Task { @MainActor in
        _ = await waitFor("the sessions to be listed") {
          SessionMonitor.shared.isLoaded ? true : nil
        }
        signalReady(project: nil)
      }
    }

    /// Polls `value` until it answers, failing the capture after ten seconds: a stage that
    /// cannot reach its screen must say so, not be photographed half-built.
    @MainActor private static func waitFor<T>(
      _ what: String, _ value: @MainActor () -> T?
    ) async -> T {
      let deadline = ContinuousClock.now + .seconds(10)
      while ContinuousClock.now < deadline {
        if let value = value() { return value }
        try? await Task.sleep(for: .milliseconds(50))
      }
      fail("timed out waiting for \(what)")
    }

    // MARK: - The window

    /// Every window of a capture: one exact size, on the display the capture asked for, so
    /// the picture fills the 16:10 canvas and nothing restored or remembered moves it.
    static let windowSize = CGSize(width: 1440, height: 900)

    @MainActor static func pin(_ window: NSWindow) {
      guard isEnabled, !(window is NSPanel), window.sheetParent == nil else { return }
      // No hover state: a `--no-activate` capture leaves the pointer wherever the person
      // has it, and the message or row under it would draw its hover controls. A window
      // that ignores the mouse gets no tracking events at all.
      window.ignoresMouseEvents = true
      window.setContentSize(windowSize)
      let screen = displayScreen ?? window.screen ?? NSScreen.main
      if let frame = screen?.visibleFrame {
        let size = window.frame.size
        window.setFrameOrigin(
          NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
      }
    }

    /// `-ScreenshotDisplay`, the display appshot was told to draw on, as AppKit knows it.
    @MainActor private static var displayScreen: NSScreen? {
      guard let raw = argument(Key.display), let id = UInt32(raw) else { return nil }
      return NSScreen.screens.first {
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
          .uint32Value == id
      }
    }

    /// Held for the life of the capture: an occluded, backgrounded app is napped, and a
    /// napped one is photographed half-drawn.
    nonisolated(unsafe) private static var activity: NSObjectProtocol?

    @MainActor static func launched() {
      guard isEnabled else { return }
      // The agents' processes must not inherit the capture's lock, or a straggler holds it.
      if let raw = ProcessInfo.processInfo.environment[lockVariable], let descriptor = Int32(raw) {
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
      }
      // Drakar follows the system's appearance; a capture is drawn in the one asked for,
      // whatever this Mac is set to.
      NSApp.appearance = NSAppearance(
        named: argument(Key.appearance) == "light" ? .aqua : .darkAqua)
      activity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .idleSystemSleepDisabled],
        reason: "Screenshot capture")
      // Home lists tracked projects only. Oldest first, so the hero lands on top.
      for name in DemoFixture.trackedProjects {
        ProjectList.shared.track(DemoFixture.projectFolder(name, in: home))
      }
      if stage == .home { stageHome() }
    }

    // MARK: - Ready and state

    private static let log = Logger(subsystem: "io.mgcrea.Drakar", category: "screenshot")

    /// Says what the stage put on screen, then touches the ready file. Two runloop turns
    /// first, so the views the last change invalidated have drawn.
    @MainActor private static func signalReady(project: Project?) {
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(300))
        let window = project?.workspace.window ?? NSApp.windows.first { $0.isVisible }
        // Nothing focused: a focused composer draws its ring on one run and not the next,
        // as whatever AppKit resolved first. Unfocused is also free of a blinking caret.
        window?.makeFirstResponder(nil)
        try? await Task.sleep(for: .milliseconds(100))
        var state: [String: Any] = [
          "stage": stage.rawValue,
          "home": home.path(percentEncoded: false),
          "windows": NSApp.windows.filter(\.isVisible).count,
          // The proof the person's preferences are out of reach: a handful of keys this
          // launch wrote, never the hundreds of theirs.
          "defaultsKeys": UserDefaults.standard.persistentDomain(
            forName: Bundle.main.bundleIdentifier ?? "")?.count ?? 0,
        ]
        if let window {
          state["window"] = [
            "number": window.windowNumber,
            "width": Int(window.frame.width), "height": Int(window.frame.height),
          ]
        }
        if let project {
          state["tabs"] = project.tabs.map { $0.session.title }
          state["shown"] = project.selected?.session.title
          state["entries"] = project.selected?.session.transcript.entries.count
        } else {
          state["sessions"] = SessionMonitor.shared.all.count
        }
        report(state)
        guard let path = argument(Key.readyFile) else { return }
        FileManager.default.createFile(atPath: path, contents: nil)
      }
    }

    private static func report(_ state: [String: Any]) {
      let data = (try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]))
      let line = "SCREENSHOT-STATE " + (data.map { String(decoding: $0, as: UTF8.self) } ?? "{}")
      print(line)
      fflush(stdout)
      log.notice("\(line, privacy: .public)")
    }

    /// Turns a capture away. Same line as `fail`, then exit 1: the lock being held is
    /// expected, and `fatalError` would file a crash report and can raise the quit dialog.
    private static func refuse(_ reason: String) -> Never {
      reportFailure(reason)
      exit(1)
    }

    /// Loud, on stdout and in the log, before trapping: `fatalError`'s own message reaches
    /// neither when the app was launched through `open`. A capture turned away for an
    /// expected reason uses `refuse` and does not trap.
    static func fail(_ reason: String) -> Never {
      reportFailure(reason)
      fatalError(reason)
    }

    private static func reportFailure(_ reason: String) {
      let line = "SCREENSHOT-FAILED \(reason)"
      print(line)
      fflush(stdout)
      log.fault("\(line, privacy: .public)")
    }
  }

#endif

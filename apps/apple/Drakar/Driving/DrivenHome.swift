#if DEBUG

  import AppKit
  import Foundation
  import SupportKit
  import os

  /// A driven copy's home: the screenshot fixture, with whatever a check put in the seed folder
  /// laid over it, written afresh at each launch.
  ///
  /// A driven copy is a Debug build launched beside the person's own Drakar with
  /// `-DrivingChannel YES` (`docs/driving.md`). It shares the person's bundle id, so two things
  /// keep it off their work:
  ///
  /// - **A home of its own.** Before anything else runs, `enter` writes the home and
  ///   re-executes the process with `HOME` and `CFFIXED_USER_HOME` pointing at it. `execv` keeps
  ///   the pid, which Cupertino drives by, and the arguments, so the channel still opens.
  ///   `~/.claude`, `~/.codex`, Application Support and the session host's socket all resolve
  ///   to the driven copy's own. Unlike a screenshot capture it keeps the app's bundle and id:
  ///   its preferences go to `SupportDefaults.store`, a suite of their own.
  /// - **`AppEnvironment.isIsolated`**, which turns off the session host, the runner, iCloud
  ///   settings, the MCP server, updates, keep-awake, the `drakar` command and the editor bridge.
  ///
  /// None of a capture's staging applies: no pinned window, no key-window look, hover as usual.
  ///
  /// Everything lives under `~/Library/Caches/io.mgcrea.Drakar.driven/` of the person's own
  /// home: `home/`, rewritten each launch, and `seed/`, which nothing here writes. A file a
  /// check puts at `seed/<path>` is at `home/<path>` once the copy starts, over the fixture's:
  /// a project at `seed/Projects/<name>/` is listed on Home, and a transcript under
  /// `seed/.claude/projects/<encoded folder>/` is one of its sessions.
  nonisolated enum DrivenHome {
    /// Set by `enter` for the process it re-executes into.
    private static let homeVariable = "DRAKAR_DRIVEN_HOME"
    private static let lockVariable = "DRAKAR_DRIVEN_LOCK"

    /// Inside the driven home, as a driven launch: what every guard asks, through
    /// `DrivenMode`.
    static var isEnabled: Bool {
      ProcessInfo.processInfo.environment[homeVariable] != nil
        && SupportDefaults.isDriven(CommandLine.arguments)
    }

    /// The folder holding `home/` and `seed/`, in the person's own home: read before `enter`
    /// moves `HOME`, and named from the account rather than `HOME` after.
    static var root: URL {
      let account = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) }
      let home =
        account.map { URL(filePath: $0, directoryHint: .isDirectory) }
        ?? FileManager.default.homeDirectoryForCurrentUser
      return home.appending(
        path: "Library/Caches/io.mgcrea.Drakar.driven", directoryHint: .isDirectory)
    }

    /// The driven home, inside the re-executed process.
    static var home: URL {
      URL(
        filePath: ProcessInfo.processInfo.environment[homeVariable] ?? NSHomeDirectory(),
        directoryHint: .isDirectory)
    }

    /// What a check puts in the driven home before launching it; nothing here writes it.
    static var seedFolder: URL { root.appending(path: "seed", directoryHint: .isDirectory) }

    // MARK: - Entering

    /// Called first thing in `DrakarMain`. On a driven launch's first entry, writes the home
    /// and re-executes into it; never returns then. Anything else returns at once.
    static func enter() {
      let environment = ProcessInfo.processInfo.environment
      if environment[homeVariable] != nil {
        guard isEnabled else {
          fail("re-executed into the driven home, but not as a driven launch")
        }
        return
      }
      guard SupportDefaults.isDriven(CommandLine.arguments) else { return }
      // A capture has a home and a bundle of its own, and its staging is what a driven copy
      // must never do: one or the other.
      if CommandLine.arguments.contains("-ScreenshotMode") {
        fail("-DrivingChannel and -ScreenshotMode together: launch one or the other")
      }

      let root = root
      let home = root.appending(path: "home", directoryHint: .isDirectory)
      do {
        try claim(root)
        try DemoFixture(home: home, now: Date()).write()
        try overlay(seedFolder, onto: home)
      } catch {
        fail("could not prepare the driven home: \(error)")
      }

      // No trailing slash: Claude Code's folder names and Drakar's paths are built from it.
      var path = home.path(percentEncoded: false)
      while path.count > 1, path.hasSuffix("/") { path.removeLast() }
      setenv("HOME", path, 1)
      setenv("CFFIXED_USER_HOME", path, 1)
      setenv(homeVariable, path, 1)
      // The fixture's own CLIs, never the person's: the home has no credentials, and a real
      // `claude` would run with their keychain.
      setenv("PATH", "\(path)/bin:/usr/bin:/bin:/usr/sbin:/sbin", 1)
      for name in ["CLAUDE_CONFIG_DIR", "CODEX_HOME", "GROK_HOME", "XDG_CONFIG_HOME"] {
        unsetenv(name)
      }
      setenv("GIT_CONFIG_NOSYSTEM", "1", 1)

      guard let executable = Bundle.main.executablePath else { fail("no executable to re-execute") }
      var argv: [UnsafeMutablePointer<CChar>?] = CommandLine.arguments.map { strdup($0) }
      argv.append(nil)
      execv(executable, argv)
      fail("could not re-execute into the driven home: \(String(cString: strerror(errno)))")
    }

    /// The driven copy's preferences, emptied before anything reads them, so each launch
    /// starts from the registered defaults: Home would otherwise list what an earlier check
    /// tracked. Only ever the driven suite, never the person's domain.
    static func forgetEarlierRuns() {
      guard isEnabled, SupportDefaults.isSeparate, let bundle = Bundle.main.bundleIdentifier
      else { return }
      SupportDefaults.store.removePersistentDomain(
        forName: SupportDefaults.drivenSuiteName(for: bundle))
    }

    /// One driven copy at a time: each rewrites the home the other runs in. An `flock` on a
    /// descriptor the re-executed process inherits, so it holds for the copy's whole life.
    private static func claim(_ root: URL) throws {
      let files = FileManager.default
      try files.createDirectory(
        at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let path = root.path(percentEncoded: false)
      var info = stat()
      guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid()
      else { fail("\(path) is not a directory of this user's") }
      let descriptor = open(path + "/driven.lock", O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
      guard descriptor >= 0 else { fail("\(path)/driven.lock could not be opened") }
      guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
        if errno == EWOULDBLOCK {
          refuse("another driven Drakar is running from \(path): one at a time")
        }
        fail("could not lock \(path)/driven.lock: \(String(cString: strerror(errno)))")
      }
      setenv(lockVariable, String(descriptor), 1)
    }

    /// Copies everything under `seed` into `home`, folder by folder, a file over the
    /// fixture's of the same path. Symbolic links are copied as links, never followed.
    static func overlay(_ seed: URL, onto home: URL) throws {
      let files = FileManager.default
      guard
        let names = try? files.contentsOfDirectory(
          at: seed, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      else { return }
      for source in names {
        let target = home.appending(path: source.lastPathComponent)
        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if values.isDirectory == true, values.isSymbolicLink != true {
          try files.createDirectory(at: target, withIntermediateDirectories: true)
          try overlay(source, onto: target)
        } else {
          if (try? target.checkResourceIsReachable()) == true
            || (try? files.destinationOfSymbolicLink(atPath: target.path(percentEncoded: false)))
              != nil
          {
            try files.removeItem(at: target)
          }
          try files.copyItem(at: source, to: target)
        }
      }
    }

    // MARK: - Launched

    @MainActor private static var activity: (any NSObjectProtocol)?

    /// Once the app is up: Home lists the fixture's projects and the seed's.
    @MainActor static func launched() {
      guard isEnabled else { return }
      // The agents' processes must not inherit the lock, or a straggler holds it.
      if let raw = ProcessInfo.processInfo.environment[lockVariable], let descriptor = Int32(raw) {
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
      }
      // It runs behind the person's windows, where App Nap would slow every check down.
      activity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated], reason: "Driven copy")
      for folder in trackedProjects(in: home) { ProjectList.shared.track(folder) }
    }

    /// The fixture's projects, oldest first, then the seed's by name, so the seed's come
    /// out on top of Home.
    static func trackedProjects(in home: URL) -> [URL] {
      let fixture = DemoFixture.trackedProjects.map { DemoFixture.projectFolder($0, in: home) }
      let projects = home.appending(path: "Projects", directoryHint: .isDirectory)
      let seeded =
        ((try? FileManager.default.contentsOfDirectory(
          atPath: seedFolder.appending(path: "Projects").path(percentEncoded: false))) ?? [])
        .filter { !$0.hasPrefix(".") }
        .sorted()
        .map { projects.appending(path: $0, directoryHint: .isDirectory) }
        .filter { !fixture.contains($0) }
      return fixture + seeded
    }

    // MARK: - Failing

    private static let log = Logger(subsystem: "io.mgcrea.Drakar", category: "driven")

    private static func fail(_ message: String) -> Never {
      log.fault("\(message, privacy: .public)")
      fatalError("Driven launch: \(message)")
    }

    /// Leaves without a crash report: a second driven copy is expected, not broken.
    private static func refuse(_ message: String) -> Never {
      log.error("\(message, privacy: .public)")
      FileHandle.standardError.write(Data("Driven launch: \(message)\n".utf8))
      exit(75)  // EX_TEMPFAIL
    }
  }

#endif

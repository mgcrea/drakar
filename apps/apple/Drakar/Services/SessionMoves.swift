import AppKit
import DrakarKit
import Foundation

/// Moving a folder's sessions to another account: which ones, in what state, and what came
/// of it (`docs/superpowers/specs/2026-10-04-move-sessions-design.md`). `SessionMover` moves
/// the files; this decides, one session at a time and just before its move, whether it may.
enum SessionMoves {
  /// One session that could move.
  struct Candidate: Equatable {
    var sessionID: String
    var title: String
    var transcript: URL
    var account: ClaudeAccount
    var cwd: String?
    /// The agent that writes it, which its relocated target keeps.
    var agent: AgentKind? = nil
  }

  /// A Drakar window holding the session, as the move sees it.
  struct Held: Equatable {
    var hasProcess: Bool
    /// A turn running or a permission waiting: stopping it would lose work.
    var isBusy: Bool
  }

  enum Plan: Equatable {
    case move(stopping: Bool)
    case skip(SkipReason)
  }

  struct Report: Equatable {
    var title: String
    var outcome: MoveOutcome
  }

  static func held(_ session: AgentSession) -> Held {
    Held(
      hasProcess: session.isProcessRunning,
      // Moving already: a second move of the same files would run beside the first.
      isBusy: session.status.isRunning || session.status.isWaitingOnPerson || session.isMoving)
  }

  /// The open sessions not on `target`, one per id. Only Claude Code's: a Codex session's
  /// files are under its Codex home, never a Claude account. The folder's history stays
  /// where it is: a closed session moves from its row's menu, when someone wants it back.
  static func candidates(
    held: [(target: ResumeTarget, title: String)], notOn target: ClaudeAccount
  ) -> [Candidate] {
    var seen: Set<String> = []
    return held.compactMap { resume, title in
      guard resume.agentKind == .claude, resume.account.key != target.key,
        seen.insert(resume.sessionID).inserted
      else { return nil }
      return Candidate(
        sessionID: resume.sessionID, title: title, transcript: resume.transcriptFile,
        account: resume.account, cwd: resume.cwd, agent: resume.agent)
    }
  }

  /// Whether moving is the answer Return gives: when an account the sessions are on is out
  /// of its plan, which is why anyone switches mid-work. Otherwise Not Now is.
  static func prefersMoving(_ usages: [AccountUsage?], now: Date) -> Bool {
    usages.contains { usage in
      [usage?.fiveHour, usage?.sevenDay].contains { window in
        guard let window = window?.current(at: now) else { return false }
        return window.isRejected || window.percent >= 100
      }
    }
  }

  /// A held session busy in its window stays. One a process has open stays too, even when a
  /// window holds it: `liveIDs` leaves out Drakar's own processes, so it is a terminal or
  /// another app writing the transcript (a held row it resumed went read-only).
  static func classify(sessionID: String, held: Held?, liveIDs: Set<String>, host: String) -> Plan {
    if held?.isBusy == true { return .skip(.busy) }
    if liveIDs.contains(sessionID) { return .skip(.runningElsewhere(host)) }
    return .move(stopping: held?.hasProcess ?? false)
  }

  /// One at a time, each judged just before its move: a terminal may resume one, or the
  /// person prompt one, while the others move. `watchers` are the rows only watching the
  /// session, which follow the files too; `mover` stands in for `SessionMover` in tests.
  static func run(
    _ candidates: [Candidate], to target: ClaudeAccount, locate: (String) -> AgentSession?,
    liveIDs: () -> Set<String>, host: (Candidate) -> String,
    watchers: (String) -> [AgentSession] = { _ in [] },
    mover: @escaping @Sendable (URL, ClaudeAccount, ClaudeAccount) -> MoveOutcome = {
      SessionMover.move(transcript: $0, from: $1, to: $2)
    }
  ) async -> [Report] {
    var reports: [Report] = []
    for candidate in candidates {
      let session = locate(candidate.sessionID)
      // Its files are on the runner, whatever this Mac holds at the same path.
      if let runner = session?.runnerName {
        reports.append(Report(title: candidate.title, outcome: .failed(onRunner(runner))))
        continue
      }
      let plan = classify(
        sessionID: candidate.sessionID, held: session.map(held), liveIDs: liveIDs(),
        host: host(candidate))
      guard case .move(let stopping) = plan else {
        if case .skip(let reason) = plan {
          reports.append(Report(title: candidate.title, outcome: .skipped(reason)))
        }
        continue
      }
      // Every row with the id: none may start a process on the old account meanwhile.
      var rows = session.map { [$0] } ?? []
      for watcher in watchers(candidate.sessionID) where !rows.contains(where: { $0 === watcher }) {
        rows.append(watcher)
      }
      for row in rows { row.isMoving = true }
      defer { for row in rows { row.isMoving = false } }
      if stopping, let session, await !session.stopAndWait() {
        reports.append(
          Report(
            title: candidate.title,
            outcome: .failed(String(localized: "Claude Code did not quit in time."))))
        continue
      }
      let transcript = candidate.transcript
      let source = candidate.account
      let outcome = await Task.detached { mover(transcript, source, target) }.value
      if outcome == .moved {
        let file = SessionMover.destination(of: transcript, to: target).path(percentEncoded: false)
        for row in rows {
          row.relocate(
            to: ResumeTarget(
              sessionID: candidate.sessionID,
              cwd: candidate.cwd ?? row.folder.path(percentEncoded: false), file: file,
              accountDirectory: target.key, accountIsDefault: target.isDefault,
              agent: candidate.agent))
        }
      }
      reports.append(Report(title: candidate.title, outcome: outcome))
    }
    return reports
  }

  /// Why a runner session does not move: its account and its files are the runner's.
  static func onRunner(_ runner: String) -> String {
    String(localized: "It runs on \(runner), whose accounts this Mac does not move.")
  }

  /// `Moved 12 sessions to Skitrust. Not moved: 2 running in VS Code, 1 already on Skitrust.`
  static func summary(_ reports: [Report], to name: String) -> String {
    let moved = reports.count { $0.outcome == .moved }
    var text =
      switch moved {
      case 0: String(localized: "Moved no session to \(name).")
      case 1: String(localized: "Moved 1 session to \(name).")
      default: String(localized: "Moved \(moved) sessions to \(name).")
      }
    var skipped: [String] = []
    var counts: [String: Int] = [:]
    var failures: [String] = []
    for report in reports {
      let label: String
      switch report.outcome {
      case .moved: continue
      case .failed(let reason):
        failures.append("“\(report.title)”: \(reason)")
        continue
      case .skipped(.busy): label = String(localized: "busy")
      case .skipped(.alreadyThere): label = String(localized: "already on \(name)")
      case .skipped(.runningElsewhere(let host)): label = String(localized: "running in \(host)")
      }
      if counts[label] == nil { skipped.append(label) }
      counts[label, default: 0] += 1
    }
    if !skipped.isEmpty {
      text +=
        " " + String(localized: "Not moved:") + " "
        + skipped.map { "\(counts[$0] ?? 0) \($0)" }.joined(separator: ", ") + "."
    }
    if !failures.isEmpty {
      text += " " + String(localized: "Failed:") + " " + failures.joined(separator: "; ") + "."
    }
    return text
  }
}

extension SessionMoves {
  /// The app's own answers to `run`'s questions.
  private static func runInApp(_ candidates: [Candidate], to target: ClaudeAccount) async
    -> [Report]
  {
    let monitor = SessionMonitor.shared
    return await run(
      candidates, to: target, locate: { OpenSessions.shared.locate($0)?.1.session },
      liveIDs: { monitor.liveIDs }, host: { hostName(of: $0) },
      watchers: { id in
        OpenSessions.shared.projects.values.compactMap { $0.session(withID: id) }
          .filter(\.isWatching).map(\.session)
      })
  }

  private static func hostName(of candidate: Candidate) -> String {
    let monitor = SessionMonitor.shared
    return monitor.summary(forFile: candidate.transcript).map { monitor.host(of: $0) }
      ?? String(localized: "another app")
  }

  /// After the picker switched to `target`: offer to take the open sessions along, those in
  /// `folder`'s windows, or in every window when `folder` is nil. Asks nothing when there is
  /// nothing to move.
  static func offer(in folder: URL?, to target: ClaudeAccount) {
    let path = folder.map(ProjectPath.normalize)
    // A runner's window holds none of this Mac's sessions.
    let items = OpenSessions.shared.projects.values
      .filter { $0.runner == nil && (path == nil || ProjectPath.normalize($0.folder) == path) }
      .flatMap(\.held)
    let all = candidates(
      held: items.compactMap { item in
        item.session.savedTarget.map { (target: $0, title: item.displayTitle) }
      },
      notOn: target)
    let sessions = Dictionary(
      items.compactMap { item in item.sessionID.map { ($0, item.session) } },
      uniquingKeysWith: { first, _ in first })
    let live = SessionMonitor.shared.liveIDs
    // As `classify` will judge them: open in another app, or busy in their window.
    let elsewhere = all.filter { live.contains($0.sessionID) }
    let busy = all.filter {
      !live.contains($0.sessionID) && sessions[$0.sessionID].map(held)?.isBusy == true
    }
    let movable = all.count - elsewhere.count - busy.count
    guard movable > 0 else { return }
    let store = AccountStore.shared
    let to = store.profile(for: target).name
    let sources = Set(all.map(\.account.key))
    let from = sources.count == 1 ? all.first.map { store.profile(for: $0.account).name } : nil
    let alert = NSAlert()
    alert.messageText =
      switch (movable, from) {
      case (1, let from?): String(localized: "Move the open session from \(from) to \(to)?")
      case (1, nil): String(localized: "Move the open session to \(to)?")
      case (_, let from?):
        String(localized: "Move the \(movable) open sessions from \(from) to \(to)?")
      case (_, nil): String(localized: "Move the \(movable) open sessions to \(to)?")
      }
    var notes = [
      movable == 1
        ? String(localized: "It continues on \(to). Closed sessions stay where they are.")
        : String(localized: "They continue on \(to). Closed sessions stay where they are.")
    ]
    if !elsewhere.isEmpty {
      let hosts = Set(elsewhere.map(hostName(of:))).sorted().joined(separator: ", ")
      notes.append(String(localized: "\(elsewhere.count) running in \(hosts) will stay."))
    }
    if !busy.isEmpty {
      notes.append(String(localized: "\(busy.count) with a turn running will stay."))
    }
    alert.informativeText = notes.joined(separator: " ")
    let move = alert.addButton(
      withTitle: movable == 1
        ? String(localized: "Move Session") : String(localized: "Move \(movable) Sessions"))
    let notNow = alert.addButton(withTitle: String(localized: "Not Now"))
    let usages = sources.compactMap { key in all.first { $0.account.key == key } }
      .map { store.usage(for: $0.account) }
    if !prefersMoving(usages, now: .now) {
      move.keyEquivalent = ""
      notNow.keyEquivalent = "\r"
    }
    let window = NSApp.keyWindow
    alert.ask(over: window) { moves in
      guard moves else { return }
      Task {
        let reports = await runInApp(all, to: target)
        let summary = NSAlert()
        summary.messageText = Self.summary(reports, to: to)
        summary.ask(over: window) { _ in }
      }
    }
  }

  /// One session from its row. Says something only when it did not move; `moved` runs once
  /// it did.
  static func moveOne(
    _ candidate: Candidate, to target: ClaudeAccount, moved: @escaping @MainActor () -> Void = {}
  ) {
    Task {
      let reports = await runInApp([candidate], to: target)
      guard reports.first?.outcome != .moved else { return moved() }
      let alert = NSAlert()
      alert.messageText = Self.summary(reports, to: AccountStore.shared.profile(for: target).name)
      alert.runModal()
    }
  }

  static func candidate(for summary: SessionSummary) -> Candidate {
    Candidate(
      sessionID: summary.sessionID, title: summary.displayTitle, transcript: summary.file,
      account: summary.account, cwd: summary.cwd)
  }

  /// Nil for a session never prompted: it has no files, and starts on the window's account.
  /// Nil for a runner's, refused (remote sessions spec §4).
  static func candidate(for item: ProjectSession) -> Candidate? {
    guard item.session.features.moves, !item.session.isOnRunner else { return nil }
    return item.session.savedTarget.map {
      Candidate(
        sessionID: $0.sessionID, title: item.displayTitle, transcript: $0.transcriptFile,
        account: $0.account, cwd: $0.cwd, agent: $0.agent)
    }
  }

  /// Every discovered account but `current`, for a "Move to" menu.
  static func destinations(from current: ClaudeAccount) -> [ClaudeAccount] {
    AccountStore.shared.accounts.filter { $0.key != current.key }
  }
}

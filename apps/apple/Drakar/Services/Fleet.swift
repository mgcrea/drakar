import AppKit
import DrakarKit
import DrakarMCP
import Foundation
import Observation

/// Every live session Drakar knows of, wherever it runs, sorted into what it wants of the
/// person: the toolbar's counts and its popover's list. Read from `SessionMCPSource.found`,
/// the same list `drakar_list_sessions` answers: the windows' rows, the processes this Mac's
/// and the runner's hosts keep with no window, and the sessions a terminal or VS Code runs.
///
/// Read again a second after anything a window or the registry shows changes, and every
/// `recheck` besides while the app is active, since nothing tells the app what a host holds as
/// it changes. Runs only once a toolbar asked for it (`start`), never in hosted tests.
///
/// A runner's background session, and a Codex one here, report no turn state to this Mac:
/// they read as sleeping whatever they do.
@MainActor @Observable
final class Fleet {
  static let shared = Fleet()

  /// What a session wants of the person, most first.
  enum Bucket: Int, CaseIterable, Comparable {
    case needsYou, working, sleeping

    static func < (lhs: Bucket, rhs: Bucket) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
      switch self {
      case .needsYou: String(localized: "Needs You")
      case .working: String(localized: "Working")
      case .sleeping: String(localized: "Sleeping")
      }
    }

    /// A window's session, by its row's state (`RowState(item)`), which knows its questions
    /// and offers; one whose level does not count (Settings › Attention) only sleeps. One
    /// that only follows a session elsewhere goes by `row`, as it reads. A tab with no process
    /// (`row` ended), restored with the question its last turn ended on, is none.
    static func of(_ state: RowState, row: SessionRow, counts: Bool = true) -> Bucket? {
      if row.state == .ended { return nil }
      return switch state {
      case .waiting, .choosing, .asked, .offered: counts ? .needsYou : .sleeping
      case .working, .runningTool, .background: .working
      case .idle, .limited: .sleeping
      case .elsewhere: of(row)
      case .notStarted, .stopped, .ended: nil
      }
    }

    /// A session with no window, or followed in another process: waiting, or wanting what
    /// its ask says (`waitingFor`), needs the person. One the host keeps while its connection
    /// is lost still holds a process, so it sleeps.
    static func of(_ row: SessionRow) -> Bucket? {
      switch row.state {
      case .ended: nil
      case .waiting: .needsYou
      case _ where row.waitingFor != nil: .needsYou
      case .working: .working
      case .idle, .reconnecting, .unreachable: .sleeping
      }
    }
  }

  struct Entry: Identifiable, Equatable {
    var bucket: Bucket
    var row: SessionRow
    /// Where it shows how it runs: a state's own words, for a window's session.
    var state: RowState?

    var id: String { row.id }

    /// What the list shows of it: not its last line, cost or time, which move all through a
    /// turn and would redraw every toolbar each second.
    static func == (lhs: Entry, rhs: Entry) -> Bool {
      lhs.bucket == rhs.bucket && lhs.state == rhs.state && lhs.row.id == rhs.row.id
        && lhs.row.title == rhs.row.title && lhs.row.waitingFor == rhs.row.waitingFor
        && lhs.row.folder == rhs.row.folder && lhs.row.runner == rhs.row.runner
        && lhs.row.place == rhs.row.place && lhs.row.heldBy == rhs.row.heldBy
    }
  }

  struct Counts: Equatable {
    var needsYou = 0
    var working = 0
    var sleeping = 0

    init(_ entries: [Entry] = []) {
      for entry in entries {
        switch entry.bucket {
        case .needsYou: needsYou += 1
        case .working: working += 1
        case .sleeping: sleeping += 1
        }
      }
    }

    var total: Int { needsYou + working + sleeping }
  }

  /// Read only by the lists, so a change in it redraws an open popover and Home's sidebar,
  /// not the toolbars.
  private(set) var entries: [Entry] = []
  private(set) var counts = Counts()
  /// Whether the list was read once: before, no entry is not yet no session.
  private(set) var hasRead = false

  /// How often what the hosts hold is asked again with nothing else changed.
  static let recheck = Duration.seconds(10)

  @ObservationIgnored private let source: SessionMCPSource
  @ObservationIgnored private var watch: Task<Void, Never>?
  @ObservationIgnored private var tick: Task<Void, Never>?
  @ObservationIgnored private var reading = false
  @ObservationIgnored private var again = false

  init(source: SessionMCPSource = SessionMCPSource()) {
    self.source = source
  }

  /// Starts reading, once; a toolbar appearing calls it.
  func start() {
    guard watch == nil, !AppEnvironment.isHostingTests else { return }
    let source = source
    let changes = Observed.stream(coalescing: SessionMCPSource.changeCoalescing) {
      source.observedStates()
    }
    watch = Task { [weak self] in
      for await _ in changes { await self?.read() }
    }
    tick = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: Self.recheck)
        if NSApplication.shared.isActive { await self?.read() }
      }
    }
  }

  /// Reads the list again; one asked while a read waits on a host runs once it is done.
  func read() async {
    guard !reading else {
      again = true
      return
    }
    reading = true
    defer { reading = false }
    repeat {
      again = false
      let found = await source.found(includeEnded: false, endedLimit: 0)
      let read = Self.entries(of: found)
      if read != entries { entries = read }
      let counted = Counts(read)
      if counted != counts { counts = counted }
      if !hasRead { hasRead = true }
    } while again
  }

  static func entries(of found: [SessionMCPSource.Found]) -> [Entry] {
    found.compactMap { found -> Entry? in
      switch found {
      case .window(_, let item, let row):
        let state = RowState(item)
        let counts = item.urgency.map { AttentionChoice.isOn($0, .counts) } ?? true
        return Bucket.of(state, row: row, counts: counts).map {
          Entry(bucket: $0, row: row, state: state)
        }
      case .background(let background):
        return Bucket.of(background.row).map { Entry(bucket: $0, row: background.row) }
      case .monitored(_, let row):
        return Bucket.of(row).map { Entry(bucket: $0, row: row) }
      }
    }
    .enumerated()
    .sorted { ($0.element.bucket, $0.offset) < ($1.element.bucket, $1.offset) }
    .map(\.element)
  }

  /// Brings the session forward in its project's window, taking it back from the background
  /// or opening the window when none shows it; a beep when it can't (a runner out of reach,
  /// a host that did not answer, a session gone since).
  func show(_ entry: Entry) {
    let source = source
    Task {
      if await !source.reveal(entry.id) { NSSound.beep() }
    }
  }
}

extension SessionMCPSource {
  /// What `Fleet` watches: each window row's state, and each followed session's registry
  /// state, as plain strings. Cheaper than `observedSessions`, whose last lines move while a
  /// turn streams: only a change of state reads the list again.
  @MainActor func observedStates() -> [String] {
    let windows = openSessions.projects.values.flatMap { project in
      project.sessions.map { item in
        "\(item.sessionID ?? "-") \(RowState(item)) \(item.waitingFor ?? "-") "
          + "\(item.urgency.map { AttentionChoice.isOn($0, .counts) } ?? true)"
      }
    }
    let registry = monitor.all.compactMap { summary in
      summary.live.map {
        "\(summary.sessionID) \($0.status ?? "-") \($0.waitingFor ?? "-") \(summary.closingAsk?.text.count ?? 0)"
      }
    }
    return windows.sorted() + registry
  }
}

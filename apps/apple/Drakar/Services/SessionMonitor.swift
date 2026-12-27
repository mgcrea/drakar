import DrakarKit
import Foundation
import Observation
import SupportKit

/// Claude Code transcripts and liveness for the picker and project windows, plus ended
/// sessions from the other providers for project sidebars. Shared by the app's windows.
@Observable
final class SessionMonitor {
  static let shared: SessionMonitor = {
    let monitor = SessionMonitor(
      cacheFile: AppEnvironment.isHostingTests
        ? nil
        : SessionSummaryCache.file(
          bundleID: Bundle.main.bundleIdentifier ?? "io.mgcrea.Drakar",
          home: FileManager.default.homeDirectoryForCurrentUser))
    monitor.archiveDefaults = SupportDefaults.store
    monitor.archived = Set(SupportDefaults.store.stringArray(forKey: archivePreference) ?? [])
    monitor.unarchivedAt =
      SupportDefaults.store.dictionary(forKey: restorePreference) as? [String: Date] ?? [:]
    return monitor
  }()

  /// By transcript path, its folder resolved (`key(_:)`): one id can have a transcript per
  /// account.
  /// Changed through `set(_:)`, which tells the folders' lists what changed.
  private(set) var byFile: [String: SessionSummary] = [:] {
    // Never reads `oldValue`: that would copy the dictionary on each change.
    didSet {
      keptAll = nil
      keptByID = nil
    }
  }
  /// `all` and `byID` as last worked out, until `byFile` changes.
  @ObservationIgnored private var keptAll: [SessionSummary]?
  @ObservationIgnored private var keptByID: [String: SessionSummary]?
  private(set) var isLoaded = false
  /// The other agents' sessions by `SessionSummary.id`. Changed through `setProviders(_:)`,
  /// which tells the folders' lists what changed.
  @ObservationIgnored private var providerSessions: [String: SessionSummary] = [:]
  @ObservationIgnored private var providerScan: Task<Void, Never>?
  private(set) var archived: Set<String> = []
  @ObservationIgnored private var archiveDefaults: UserDefaults?
  private static let archivePreference = "drakar.archivedSessions"

  private static let restorePreference = "drakar.unarchivedAt"
  private(set) var unarchivedAt: [String: Date] = [:]

  /// Archives or unarchives each of `summaries`, saved once for them all.
  func setArchived(_ summaries: some Sequence<SessionSummary>, to value: Bool) {
    let keys = summaries.map(\.archiveKey)
    if value { archived.formUnion(keys) } else { archived.subtract(keys) }
    let now = Date.now
    for key in keys { unarchivedAt[key] = value ? nil : now }
    archiveDefaults?.set(unarchivedAt, forKey: Self.restorePreference)
    archiveDefaults?.set(archived.sorted(), forKey: Self.archivePreference)
  }

  /// Every transcript folder, for home's counts: every session on disk, not only the newest
  /// listed in `byFile`.
  private(set) var folders: [TranscriptFolder] = []
  /// The sessions a `claude` process has open now, outside Drakar.
  private(set) var liveSessions: [LiveSession] = []

  /// Settable for tests, which read a registry of their own.
  @ObservationIgnored var accounts: [ClaudeAccount]
  @ObservationIgnored private var accountModels: [URL: String] = [:]
  @ObservationIgnored private var live: [URL: [String: LiveSession]] = [:]
  @ObservationIgnored private var watchers: [FolderWatcher] = []
  @ObservationIgnored private var sweep: Timer?
  @ObservationIgnored private var included: Set<String> = []
  @ObservationIgnored private var discovery: Task<Void, Never>?
  @ObservationIgnored private let discover: (() async -> [ClaudeAccount])?
  /// Accounts named once the listing has begun: the login shell's `CLAUDE_CONFIG_DIR`.
  @ObservationIgnored private let late: (() async -> [ClaudeAccount])?
  /// Whether `start()` listed the newest sessions, and whether its watchers run: an account
  /// arriving late gets whichever of the two the others already had.
  @ObservationIgnored private var listedNewest = false
  /// The summaries the last launch saved, as `start()` read them.
  @ObservationIgnored private var saved: SessionSummaryCache?
  @ObservationIgnored private var watching = false
  /// Where the launch listing keeps its summaries for the next launch; nil reads every
  /// transcript each time, as tests do.
  @ObservationIgnored private let cacheFile: URL?
  @ObservationIgnored private var generations: [String: Int] = [:]
  /// Transcripts just written, a batch at a time: the open windows catch up and attention is
  /// counted again. Tests watch it instead.
  @ObservationIgnored var written: @MainActor ([SessionSummary]) -> Void = {
    OpenSessions.shared.transcriptsWritten($0)
  }
  /// `realpath` of each transcript folder seen, so a key costs one lookup.
  @ObservationIgnored private var resolvedFolders: [String: String] = [:]
  /// A linked worktree's `cwd` → the same folder in its main checkout, from `folders`.
  @ObservationIgnored private var checkouts: [String: String] = [:] {
    // Grouping reads the checkouts too: the lists are published again even when the same.
    didSet { refreshFolders(publishing: true) }
  }
  /// `ProjectPath.normalize` of each `cwd` seen: `checkout(of:)` is asked for every
  /// transcript a folder's list is built from.
  @ObservationIgnored private var normalizedCwds: [String: String] = [:]
  /// `summaries(under:)` by folder, each kept up to date as transcripts are written: a
  /// window observes its own folder's list, so that a session writing elsewhere does not
  /// redraw it, nor make it look at every transcript on disk again.
  @ObservationIgnored private var underFolder: [String: FolderSummaries] = [:]
  /// `summary(ofSession:)` by id, each kept up to date as transcripts are written: a
  /// session's banner observes its own transcript, not every one on the Mac.
  @ObservationIgnored private var bySession: [String: SessionEntry] = [:]
  @ObservationIgnored private var folderScan: Task<Void, Never>?
  /// Whether the registries were read once: before that, no id is known to be live.
  @ObservationIgnored private(set) var hasReadRegistries = false

  /// `accounts` for tests; the app discovers them, its shell's `CLAUDE_CONFIG_DIR` included.
  /// `discover` replaces the discovery of `~/.claude` and `~/.claude-*`, and `late` the
  /// login shell's, for tests; a test giving `discover` alone has no late accounts.
  init(
    accounts: [ClaudeAccount] = [], discover: (() async -> [ClaudeAccount])? = nil,
    late: (() async -> [ClaudeAccount])? = nil, cacheFile: URL? = nil
  ) {
    self.accounts = accounts
    self.discover = discover
    if let late {
      self.late = late
    } else if discover == nil {
      self.late = { await Self.shellAccounts() }
    } else {
      self.late = nil
    }
    self.cacheFile = cacheFile
  }

  private func startProviderScan() {
    guard providerScan == nil else { return }
    providerScan = Task { [weak self] in
      while !Task.isCancelled {
        guard self != nil else { return }
        let accounts = AccountStore.shared
        let (codex, grok) = (accounts.codexHome, accounts.grokHome)
        let antigravity = FileManager.default.homeDirectoryForCurrentUser
          .appending(path: ".gemini/antigravity-cli")
        let summaries = await Task.detached {
          ProviderSessionIndex.list(codex: codex, grok: grok, antigravity: antigravity)
        }.value
        guard !Task.isCancelled else { return }
        self?.setProviders(summaries)
        try? await Task.sleep(for: .seconds(15))
      }
    }
  }

  /// The ids a `claude` process has open now.
  var liveIDs: Set<String> { Set(live.values.flatMap(\.keys)) }

  /// Every transcript's summary, newest first. Kept between changes: each `drakar_wait` under
  /// way reads it several times a look, and sorting the 500 or more summaries each time
  /// held the main thread.
  var all: [SessionSummary] {
    access(keyPath: \.byFile)
    if let keptAll { return keptAll }
    let sorted = byFile.values.sorted { $0.modified > $1.modified }
    keptAll = sorted
    return sorted
  }

  /// The summaries by session id, the newest of an id's transcripts. Kept as `all` is.
  var byID: [String: SessionSummary] {
    access(keyPath: \.byFile)
    if let keptByID { return keptByID }
    let index = Dictionary(
      all.map { ($0.sessionID, $0) }, uniquingKeysWith: { newest, _ in newest })
    keptByID = index
    return index
  }

  /// The transcripts and other agents' sessions whose `cwd` is `folder` or below it. A view
  /// asking is redrawn when they change, not when another folder's do.
  func summaries(under folder: String) -> [SessionSummary] { folderSummaries(folder).summaries }

  /// Bumped each time `summaries(under: folder)` changes: what a reader keeping a result
  /// built from them compares, since a window's sidebar asks several times per redraw.
  func generation(under folder: String) -> Int { folderSummaries(folder).generation }

  private func folderSummaries(_ folder: String) -> FolderSummaries {
    if let kept = underFolder[folder] { return kept }
    let entry = FolderSummaries(owners: ProjectPath.Owners([folder]))
    entry.refresh(
      files: byFile.filter { belongs($0.value, to: entry) }, providers: providers(of: entry),
      publishing: true)
    underFolder[folder] = entry
    return entry
  }

  private func belongs(_ summary: SessionSummary, to entry: FolderSummaries) -> Bool {
    summary.cwd.map { entry.owners.owner(of: checkout(of: $0)) != nil } ?? false
  }

  private func providers(of entry: FolderSummaries) -> [String: SessionSummary] {
    providerSessions.filter { belongs($0.value, to: entry) }
  }

  /// Takes a scan of the other agents' sessions. Only those that changed are looked at, each
  /// against the folders followed: filtering every transcript on the Mac for every folder
  /// again, at each scan that differed by one line, held the main thread 200 to 230 ms.
  func setProviders(_ sessions: [SessionSummary]) {
    let scanned = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    var changes: [(key: String, summary: SessionSummary?)] = []
    for (id, summary) in scanned where providerSessions[id] != summary {
      changes.append((id, summary))
    }
    for id in providerSessions.keys where scanned[id] == nil { changes.append((id, nil)) }
    guard !changes.isEmpty else { return }
    providerSessions = scanned
    for entry in underFolder.values {
      entry.setProviders(under(entry, of: changes, listed: entry.providers))
    }
  }

  /// Those of `changes` that are `entry`'s: under its folder now, or `listed` there until now.
  private func under(
    _ entry: FolderSummaries, of changes: [(key: String, summary: SessionSummary?)],
    listed: [String: SessionSummary]
  ) -> [(key: String, summary: SessionSummary?)] {
    changes.compactMap { key, summary in
      let isUnder = summary.map { belongs($0, to: entry) } ?? false
      guard isUnder || listed[key] != nil else { return nil }
      return (key, isUnder ? summary : nil)
    }
  }

  /// Every folder's list built again: the checkouts changed.
  private func refreshFolders(publishing: Bool) {
    for entry in underFolder.values {
      entry.refresh(
        files: byFile.filter { belongs($0.value, to: entry) }, providers: providers(of: entry),
        publishing: publishing)
    }
  }

  /// Sets `byFile[key]` for each change, then the lists of the folders a summary was or is
  /// under, each published once for the batch.
  private func apply(_ changes: [(key: String, summary: SessionSummary?)]) {
    var changed: [(key: String, summary: SessionSummary?)] = []
    var touchedIDs: Set<String> = []
    for (key, summary) in changes where byFile[key] != summary {
      for id in [byFile[key]?.sessionID, summary?.sessionID].compactMap(\.self) {
        touchedIDs.insert(id)
      }
      byFile[key] = summary
      changed.append((key, summary))
    }
    guard !changed.isEmpty else { return }
    for id in touchedIDs {
      guard let entry = bySession[id] else { continue }
      let summary = newest(withID: id)
      if entry.summary != summary { entry.summary = summary }
    }
    for entry in underFolder.values {
      entry.set(under(entry, of: changed, listed: entry.files))
    }
  }

  /// `cwd` as it sits in its main checkout: a linked worktree's sessions belong to their
  /// repository. Known once the folders are scanned; until then, `cwd` itself.
  func checkout(of cwd: String) -> String {
    let normalized =
      normalizedCwds[cwd]
      ?? {
        let normalized = ProjectPath.normalize(cwd)
        normalizedCwds[cwd] = normalized
        return normalized
      }()
    return checkouts[normalized] ?? cwd
  }

  /// The summary of `file`, when it is among those read.
  func summary(forFile file: URL) -> SessionSummary? { byFile[key(file)] }

  /// The newest transcript's summary with the session id `id`, as `all.first` finds it,
  /// without sorting every transcript on the Mac or redrawing the view that asks when
  /// another session writes.
  func summary(ofSession id: String) -> SessionSummary? {
    if let kept = bySession[id] { return kept.summary }
    let entry = SessionEntry(summary: newest(withID: id))
    bySession[id] = entry
    return entry.summary
  }

  private func newest(withID id: String) -> SessionSummary? {
    byFile.values.filter { $0.sessionID == id }.max { $0.modified < $1.modified }
  }

  /// Reads `file`'s summary when the newest 500 did not include it: a project row's gauge
  /// is its newest session's, however old.
  func load(_ file: URL, account: ClaudeAccount) async {
    guard summary(forFile: file) == nil else { return }
    let summary = await Task.detached { SessionIndex.summary(of: file, account: account) }.value
    if let summary, self.summary(forFile: file) == nil { merge([summary]) }
  }

  /// The one terminal session of `folder` connected to the bridge, when there is exactly one.
  func connectedSession(under folder: String) -> SessionSummary? {
    let connected = summaries(under: folder).filter { summary in
      summary.live.map { IDEBridge.shared.connectedPIDs.contains($0.pid) } ?? false
    }
    return connected.count == 1 ? connected.first : nil
  }

  func accountModel(for account: ClaudeAccount) -> String? { accountModels[account.directory] }

  /// Where a live session runs, in words.
  /// `project` is the asking window: the session being in it does not make it "another
  /// window".
  func host(of summary: SessionSummary, excluding project: Project? = nil) -> String {
    if let (owner, _) = OpenSessions.shared.locate(summary.sessionID), owner !== project {
      return String(localized: "another Drakar window")
    }
    return switch summary.live?.entrypoint {
    case "claude-vscode": String(localized: "VS Code")
    case "cli": String(localized: "a terminal")
    case "claude-desktop": String(localized: "the Claude app")
    default: String(localized: "another app")
    }
  }

  /// Finds the accounts once, whoever asks first; later callers wait for the same answer.
  /// The login shell is not waited for: it can take seconds, and only an account it alone
  /// names (`CLAUDE_CONFIG_DIR` outside `~/.claude-*`) needs it, which joins when it answers.
  private func ensureAccounts() async {
    if let discovery { return await discovery.value }
    guard accounts.isEmpty else { return }
    let task = Task {
      self.accounts = await (self.discover ?? { ClaudeAccount.discover() })()
      for account in self.accounts {
        self.accountModels[account.directory] = ContextWindow.accountModelID(account)
      }
      if let late = self.late {
        Task { await self.add(late()) }
      }
    }
    discovery = task
    await task.value
  }

  /// The accounts the login shell's environment adds, if any.
  private static func shellAccounts() async -> [ClaudeAccount] {
    guard let directory = (await AgentSession.environment.value)["CLAUDE_CONFIG_DIR"] else {
      return []
    }
    return ClaudeAccount.discover(extra: [URL(filePath: directory, directoryHint: .isDirectory)])
  }

  /// Accounts found after the listing began, read as the others were: their newest sessions
  /// if the launch listed those, each open project's own, and their folders watched.
  private func add(_ found: [ClaudeAccount]) async {
    let known = Set(accounts.map(\.key))
    let new = found.filter { !known.contains($0.key) }
    guard !new.isEmpty else { return }
    accounts += new
    for account in new {
      accountModels[account.directory] = ContextWindow.accountModelID(account)
    }
    if watching { new.forEach(watch) }
    // What the last launch saved of them, as for the others: the copy read at the start,
    // since this launch's own save, made before the shell answered, has them no more.
    let (newest, folders, cache) = (listedNewest, included, saved ?? SessionSummaryCache())
    let listed = await Task.detached {
      return (newest ? SessionIndex.list(accounts: new, limit: 500, cache: cache) : [])
        + folders.flatMap {
          SessionIndex.list(accounts: new, limit: 200, under: $0, cache: cache)
        }
    }.value
    merge(listed)
    readRegistries()
    if newest { saveSummaries() }
    if watching { scanFolders(after: .zero) }
  }

  /// Saves the summaries read, for the next launch. In order: a later snapshot (with an
  /// account the shell named late) never lands under an earlier one.
  private func saveSummaries() {
    guard let cacheFile else { return }
    let summaries = Array(byFile.values)
    Self.cacheWrites.async { try? SessionSummaryCache(summaries).save(to: cacheFile) }
  }

  private static let cacheWrites = DispatchQueue(label: "drakar.session-summaries", qos: .utility)

  /// Returns once every save asked for so far is on disk: what a test waits on before it
  /// plays the next launch.
  func summariesSaved() async {
    await withCheckedContinuation { done in Self.cacheWrites.async { done.resume() } }
  }

  func start() async {
    guard watchers.isEmpty else { return }
    await ensureAccounts()
    guard watchers.isEmpty else { return }
    listedNewest = true
    let accounts = self.accounts
    for account in accounts where accountModels[account.directory] == nil {
      accountModels[account.directory] = ContextWindow.accountModelID(account)
    }
    // Before the long listing: a restored row live in a terminal locks at once.
    readRegistries()
    // Only the transcripts written since the last launch are opened: the rest come from the
    // summaries it saved, which saves reading a gigabyte or more before home can show.
    let cacheFile = self.cacheFile
    let (listed, saved) = await Task.detached {
      let cache = cacheFile.map(SessionSummaryCache.load(from:)) ?? SessionSummaryCache()
      return (SessionIndex.list(accounts: accounts, limit: 500, cache: cache), cache)
    }.value
    self.saved = saved
    merge(listed)
    readRegistries()
    isLoaded = true
    saveSummaries()
    scanFolders(after: .zero)
    // Every account known by now, one that arrived during the listing included.
    self.accounts.forEach(watch)
    watching = true
    // A crashed session leaves its registry file behind: its pid is checked every second.
    sweep = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.sweepDead() }
    }
  }

  private func watch(_ account: ClaudeAccount) {
    for name in ["sessions", "projects"] {
      let folder = account.directory.appending(path: name, directoryHint: .isDirectory)
      if let watcher = FolderWatcher(
        folder: folder,
        onChange: { [weak self] paths in
          self?.changed(paths, in: account)
        })
      {
        watchers.append(watcher)
      }
    }
  }

  func stop() {
    for watcher in watchers { watcher.stop() }
    watchers = []
    watching = false
    sweep?.invalidate()
    sweep = nil
    providerScan?.cancel()
    providerScan = nil
  }

  /// A project window's own sessions, past the 500 newest the app reads at launch.
  func include(folder: String) async {
    if archiveDefaults != nil { startProviderScan() }
    guard included.insert(folder).inserted else { return }
    await ensureAccounts()
    let accounts = self.accounts
    // What the launch and the watchers already read: only the folder's other transcripts
    // are opened.
    let cache = SessionSummaryCache(Array(byFile.values))
    let listed = await Task.detached {
      SessionIndex.list(accounts: accounts, limit: 200, under: folder, cache: cache)
    }.value
    merge(listed)
    // A linked worktree's transcripts are named after its own path, not the folder's.
    let owners = ProjectPath.Owners([folder])
    let worktrees = folders.filter { entry in
      guard let checkout = entry.checkout, let cwd = entry.cwd else { return false }
      return checkout != ProjectPath.normalize(cwd) && owners.owner(of: checkout) != nil
    }
    guard !worktrees.isEmpty else { return }
    let read = await Task.detached {
      worktrees.flatMap { entry in
        entry.sessionIDs.compactMap { id in
          SessionIndex.summary(
            of: entry.folder.appending(path: "\(id).jsonl"), account: entry.account,
            cache: cache)
        }
      }
    }.value
    merge(read)
  }

  /// Rescans the transcript folders, `delay` after the last change asked: a streaming
  /// session writes many times a second, and the counts need none of those in between.
  private func scanFolders(after delay: Duration) {
    folderScan?.cancel()
    let (accounts, previous) = (self.accounts, folders)
    folderScan = Task {
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      let scanned = await Task.detached {
        SessionIndex.folders(accounts: accounts, previous: previous)
      }.value
      guard !Task.isCancelled else { return }
      // Set once: each change of the checkouts builds every folder's list again.
      var checkouts = self.checkouts
      for entry in scanned {
        if let cwd = entry.cwd, let checkout = entry.checkout {
          checkouts[ProjectPath.normalize(cwd)] = checkout
        }
      }
      if checkouts != self.checkouts { self.checkouts = checkouts }
      if scanned != folders { folders = scanned }
    }
  }

  private func merge(_ summaries: [SessionSummary]) {
    apply(
      summaries.map { summary in
        var summary = summary
        summary.live = live[summary.account.directory]?[summary.sessionID]
        return (key(summary.file), summary)
      })
  }

  /// The transcript's path with its folder's links resolved: FSEvents reports resolved
  /// paths, the listing the spelling it was given (`~/.claude` may be a link, the temporary
  /// folder is `/var` → `/private/var`), and a deleted file cannot be resolved itself.
  private func key(_ file: URL) -> String {
    let folder = file.deletingLastPathComponent().path(percentEncoded: false)
    let resolved =
      resolvedFolders[folder]
      ?? {
        let resolved = ProjectPath.resolved(folder)
        resolvedFolders[folder] = resolved
        return resolved
      }()
    return resolved + "/" + file.lastPathComponent
  }

  /// One FSEvents batch: the registries read again if they changed, and the transcripts written
  /// read off the main actor together, then merged and announced once.
  func changed(_ paths: [String], in account: ClaudeAccount) {
    var registry = false
    var files: Set<String> = []
    for path in paths {
      let url = URL(filePath: path)
      if url.pathExtension == "json",
        url.deletingLastPathComponent().lastPathComponent == "sessions"
      {
        registry = true
      } else if url.pathExtension == "jsonl",
        // `<project>/<id>.jsonl` only: a subagent writes under `<project>/<id>/…`.
        url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "projects"
      {
        files.insert(path)
      }
    }
    if registry { readRegistries() }
    guard !files.isEmpty else { return }
    scanFolders(after: .seconds(2))
    let batch = files.map { path in
      let generation = generations[path, default: 0] + 1
      generations[path] = generation
      return (path: path, generation: generation)
    }
    Task {
      let read = await Task.detached {
        batch.map { SessionIndex.summary(of: URL(filePath: $0.path), account: account) }
      }.value
      var written: [SessionSummary] = []
      for (item, summary) in zip(batch, read) {
        // A newer read of this file started meanwhile: its answer wins.
        guard generations[item.path] == item.generation else { continue }
        if let summary { written.append(summary) } else { forget(item.path) }
      }
      guard !written.isEmpty else { return }
      merge(written)
      self.written(written)
    }
  }

  /// A transcript that was deleted leaves the lists.
  private func forget(_ path: String) {
    apply([(key(URL(filePath: path)), nil)])
  }

  /// The session host, or the sessions this app's rows run there, changed: those are not
  /// another app's.
  func hostedChanged() {
    if hasReadRegistries { readRegistries() }
  }

  private func readRegistries() {
    let hosts = Set([SessionHost.shared.hostPID].compactMap { $0 })
    let hostedHere = OpenSessions.shared.hostedHere
    for account in accounts {
      let read = LiveSession.read(account: account, hosts: hosts, hostedHere: hostedHere)
      live[account.directory] = Dictionary(
        read.map { ($0.sessionID, $0) },
        uniquingKeysWith: { first, _ in first })
    }
    apply(
      byFile.compactMap { key, summary in
        let current = live[summary.account.directory]?[summary.sessionID]
        guard summary.live != current else { return nil }
        var summary = summary
        summary.live = current
        return (key, summary)
      })
    let sessions = live.values.flatMap(\.values).sorted { $0.pid < $1.pid }
    if sessions != liveSessions { liveSessions = sessions }
    hasReadRegistries = true
    OpenSessions.shared.liveChanged(liveIDs)
  }

  private func sweepDead() {
    let dead = live.values.contains { sessions in
      sessions.values.contains { !LiveSession.isAlive($0.pid) }
    }
    if dead { readRegistries() }
  }
}

/// One session's newest summary, for `summary(ofSession:)`: observed on its own.
@Observable
private final class SessionEntry {
  var summary: SessionSummary?

  init(summary: SessionSummary?) {
    self.summary = summary
  }
}

/// One folder's `SessionMonitor.summaries(under:)`, observed on its own.
@Observable
private final class FolderSummaries {
  @ObservationIgnored let owners: ProjectPath.Owners
  /// The transcripts under the folder, by `byFile`'s key.
  @ObservationIgnored private(set) var files: [String: SessionSummary] = [:]
  /// The other agents' sessions under the folder, by `SessionSummary.id`.
  @ObservationIgnored private(set) var providers: [String: SessionSummary] = [:]
  /// Observed too: a list published again the same (the checkouts changed) is not a change
  /// of `summaries`, which tells no one, but grouping it may give another answer.
  private(set) var generation = 0
  private(set) var summaries: [SessionSummary] = []

  init(owners: ProjectPath.Owners) {
    self.owners = owners
  }

  /// `publishing` publishes the list even when it is the same.
  func refresh(
    files: [String: SessionSummary], providers: [String: SessionSummary], publishing: Bool
  ) {
    guard publishing || files != self.files || providers != self.providers else { return }
    self.files = files
    self.providers = providers
    publish()
  }

  func set(_ updates: [(key: String, summary: SessionSummary?)]) {
    guard !updates.isEmpty else { return }
    for (key, summary) in updates { files[key] = summary }
    publish()
  }

  func setProviders(_ updates: [(key: String, summary: SessionSummary?)]) {
    guard !updates.isEmpty else { return }
    for (key, summary) in updates { providers[key] = summary }
    publish()
  }

  private func publish() {
    generation += 1
    summaries = Array(files.values) + providers.values
  }
}

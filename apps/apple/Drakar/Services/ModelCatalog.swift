import AppKit
import DrakarKit
import Foundation
import Observation

/// The models each Claude account offers, as the newest `initialize` reply listed them (a
/// session's, or the capability probe's), and Codex's, Antigravity's and Grok's, from their
/// sessions or a short-lived process of their own. In memory; no list is written into Drakar.
///
/// A CLI update can bring new models (Claude Code 2.1.354 added Opus 5.6), so each list
/// remembers the binary it came from, and is read again once the one on disk is another:
/// checked as a model pill or Settings shows, as Drakar comes forward, and after an update.
@Observable
final class ModelCatalog {
  static let shared = ModelCatalog(watchesActivation: true)

  /// Where a list came from.
  enum Source: Equatable {
    /// A process Drakar started in this launch, from the binary it found then (nil when that
    /// could not be read).
    case launched(ExecutableStamp?)
    /// A process reattached from the session host, or its reply replayed from the host's log:
    /// it may run a binary replaced since.
    case reattached
  }

  /// Claude's lists, by account.
  private var lists: [String: [ModelOption]] = [:]
  /// Codex's (one list until Codex accounts, slice 4), Antigravity's and Grok's.
  private var agentLists: [AgentKind: [ModelOption]] = [:]
  /// The binary each list came from, by `key`; none for a reattached process's.
  @ObservationIgnored private var stamps: [String: ExecutableStamp] = [:]
  /// The lists a launched process gave, as against a reattached one's.
  @ObservationIgnored private var launchedKeys: Set<String> = []
  /// The binary on disk a list was last asked again for, and when: a reading that fails is
  /// tried again only after `retryAfter`, not at every check.
  @ObservationIgnored private var askedFor: [String: (stamp: ExecutableStamp, at: Date)] = [:]
  /// The binary on disk as the newest reading of it found it, by `key`, with that reading's
  /// ticket: a reading that ends after a newer one says nothing of the disk now.
  @ObservationIgnored private var onDisk: [String: (stamp: ExecutableStamp, ticket: Int)] = [:]
  @ObservationIgnored private var diskTickets: [String: Int] = [:]
  /// The newest reply from each binary, by `key`: of two from one binary waiting on the disk,
  /// the later is kept.
  @ObservationIgnored private var replyTurns: [String: [ExecutableStamp: Int]] = [:]
  @ObservationIgnored private var replyCount = 0
  /// Each key's newest check: an older one that comes back after it reads nothing into the
  /// catalog, since what it found on disk may be out of date.
  @ObservationIgnored private var checkGeneration: [String: Int] = [:]
  static let retryAfter: TimeInterval = 5 * 60
  /// The folder each account's list was last wanted for, which a probe again runs in.
  @ObservationIgnored private var folders: [String: (URL, ClaudeAccount)] = [:]
  /// The agents whose lists Drakar has shown, which a check covers.
  @ObservationIgnored private var shownAgents: Set<AgentKind> = []
  @ObservationIgnored private var checking: Set<String> = []
  /// The agents whose own reading runs, and those owed one more once it ends.
  @ObservationIgnored private var reading: Set<AgentKind> = []
  @ObservationIgnored private var readingOwed: Set<AgentKind> = []

  /// The `claude` a new session in a folder under an account would start, as it is on disk now.
  @ObservationIgnored var currentStamp: (URL, ClaudeAccount) async -> ExecutableStamp? = {
    folder, account in
    let environment = await AgentSession.environment.value
    let launch = CapabilityProbe.launch(
      folder: folder, account: account, environment: environment, executableOverride: nil)
    guard let executable = launch.executable else { return nil }
    return await Task.detached { ExecutableStamp(of: executable) }.value
  }
  /// Reads the list again, as the probe does; tests give their own.
  /// Asks once more after a probe under way, which may have started on the old binary.
  @ObservationIgnored var reread: (URL, ClaudeAccount) -> Void = { folder, account in
    CapabilityStore.shared.capabilities(for: folder, account: account).refresh()
  }
  /// Codex's, Antigravity's or Grok's binary a new session would start, as it is on disk now.
  @ObservationIgnored var currentAgentStamp: (AgentKind) async -> ExecutableStamp? = { agent in
    let environment = await AgentSession.environment.value
    guard let executable = ModelCatalog.locate(agent, path: environment["PATH"]) else {
      return nil
    }
    return await Task.detached { ExecutableStamp(of: executable) }.value
  }
  /// Stands in for an agent's own reading (`readOnce`), in tests.
  @ObservationIgnored var readAgent: ((AgentKind) async -> Void)?

  init(watchesActivation: Bool = false) {
    guard watchesActivation else { return }
    NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.checkAll() }
    }
  }

  /// Codex's models, from the newest `model/list`.
  var codexModels: [ModelOption]? { agentLists[.codex] }

  /// Antigravity's models, from the newest `session/new` or `config_option_update`.
  var agyModels: [ModelOption]? { agentLists[.agy] }

  /// Grok's models, from the newest `session/new`, or `grok models` when that fails.
  var grokModels: [ModelOption]? { agentLists[.grok] }

  func recordCodex(_ models: [ModelOption], from source: Source = .launched(nil)) {
    record(models, for: .codex, from: source)
  }

  func recordAgy(_ models: [ModelOption], from source: Source = .launched(nil)) {
    record(models, for: .agy, from: source)
  }

  func recordGrok(_ models: [ModelOption], from source: Source = .launched(nil)) {
    record(models, for: .grok, from: source)
  }

  /// Codex's, Antigravity's or Grok's list, kept as a Claude account's is (`record(_:for:from:)`
  /// with an account). Claude's own go by account.
  func record(_ models: [ModelOption], for agent: AgentKind, from source: Source) {
    guard agent != .claude else { return }
    take(
      Self.key(agent), from: source, reader: { await self.currentAgentStamp(agent) },
      keep: { self.agentLists[agent] = models })
  }

  /// The pill lists them before an Antigravity session's first prompt: asks a short-lived
  /// `agy acp` when no list is known yet, else checks the list still comes from the `agy` on
  /// disk.
  func loadAgy() { load(.agy) }

  /// Settings and the pill list them before a Grok session starts: asks a short-lived
  /// `grok agent stdio` (else `grok models`) when no list is known yet, else checks the list
  /// still comes from the `grok` on disk.
  func loadGrok() { load(.grok) }

  /// The pill lists them before a Codex session's first prompt: asks a short-lived
  /// `codex app-server` when no list is known yet, else checks the list still comes from
  /// the `codex` on disk.
  func loadCodex() { load(.codex) }

  private func load(_ agent: AgentKind) {
    shownAgents.insert(agent)
    guard agentLists[agent] != nil else {
      read(agent, queueing: false)
      return
    }
    check(Self.key(agent))
  }

  /// Runs the agent's own reading. While one runs, `queueing` owes one more after it: the one
  /// under way may have started on the binary an update replaced.
  private func read(_ agent: AgentKind, queueing: Bool) {
    guard !reading.contains(agent) else {
      if queueing { readingOwed.insert(agent) }
      return
    }
    reading.insert(agent)
    Task {
      if let readAgent { await readAgent(agent) } else { await readOnce(agent) }
      reading.remove(agent)
      if readingOwed.remove(agent) != nil { read(agent, queueing: false) }
    }
  }

  private func readOnce(_ agent: AgentKind) async {
    let environment = await AgentSession.environment.value
    guard let executable = Self.locate(agent, path: environment["PATH"]) else { return }
    let stamp = await Task.detached { ExecutableStamp(of: executable) }.value
    let home = FileManager.default.homeDirectoryForCurrentUser
    switch agent {
    case .claude:
      return
    case .agy, .grok:
      // `session/new` names the models and their efforts, as a session lists them.
      let configuration = AgyLaunch.configuration(
        executable: executable, environment: environment, folder: home, agent: agent)
      if let snapshot = try? await AgyProbe.read(folder: home, configuration: configuration),
        !snapshot.models.isEmpty
      {
        record(snapshot.models, for: agent, from: .launched(stamp))
        return
      }
      // `grok models` lists ids alone: not over a list from this same `grok`.
      guard agent == .grok, agentLists[.grok] == nil || stamps[Self.key(.grok)] != stamp,
        let result = try? await ProcessRunner.run(
          executable, ["models"], environment: environment, readsErrors: false,
          currentDirectory: home, timeout: .seconds(10)),
        !result.timedOut, result.status == 0
      else { return }
      let models = GrokModels.list(fromOutput: String(decoding: result.output, as: UTF8.self))
      // A session may have given its own list while `grok models` ran.
      if !models.isEmpty, agentLists[.grok] == nil || stamps[Self.key(.grok)] != stamp {
        record(models, for: .grok, from: .launched(stamp))
      }
    case .codex:
      let configuration = CodexLaunch.configuration(
        executable: executable, environment: environment, folder: home)
      let results = try? await CodexOneShot(configuration: configuration).run { previous in
        previous == nil ? ("model/list", .object([:])) : nil
      }
      // An empty list (a reply of another shape) leaves the one known, to be tried again.
      if let list = results?.first, case let models = CodexModels.list(list), !models.isEmpty {
        record(models, for: .codex, from: .launched(stamp))
      }
    }
  }

  /// Where a new session of `agent` finds its binary.
  static func locate(_ agent: AgentKind, path: String?) -> URL? {
    switch agent {
    case .claude: nil
    case .codex: CodexLaunch.locate(path: path)
    case .agy, .grok: AgyLaunch.locate(path: path, binary: agent.rawValue)
    }
  }

  private static func key(_ agent: AgentKind) -> String { "agent:\(agent.rawValue)" }

  func models(for account: ClaudeAccount) -> [ModelOption]? { lists[account.key] }

  /// A launched process's list replaces the account's, unless it comes from a `claude` a
  /// check found replaced: a late reply from a process started before an update. A
  /// reattached one's fills it only while no launched process has given one: it may come
  /// from a `claude` updated since.
  func record(_ models: [ModelOption], for account: ClaudeAccount, from source: Source) {
    let key = account.key
    // Which `claude` runs comes from Settings, not the folder: any folder reads it.
    let folder = folders[key]?.0 ?? FileManager.default.homeDirectoryForCurrentUser
    take(
      key, from: source, reader: { await self.currentStamp(folder, account) },
      keep: { self.lists[key] = models })
  }

  /// Keeps a list from `source` for `key` (`keep`) when it is the one to show. A reattached
  /// process's fills the slot only while no launched process has given one. A launched one's
  /// replaces one from the same binary, or from the binary last found on disk, at once; one
  /// from another binary is a late reply from before an update, or the first from after one,
  /// which only the disk tells apart.
  private func take(
    _ key: String, from source: Source, reader: @escaping () async -> ExecutableStamp?,
    keep: @escaping () -> Void
  ) {
    guard case .launched(let stamp) = source else {
      guard !launchedKeys.contains(key) else { return }
      stamps[key] = nil
      keep()
      return
    }
    replyCount += 1
    let turn = replyCount
    if let stamp { replyTurns[key, default: [:]][stamp] = turn }
    guard let stamp, launchedKeys.contains(key), stamp != stamps[key],
      stamp != onDisk[key]?.stamp
    else {
      kept(stamp, for: key)
      keep()
      return
    }
    Task {
      await readDisk(key, with: reader)
      // Kept only when it is the binary on disk, as the newest reading found it, and no later
      // reply from that binary came meanwhile.
      guard onDisk[key]?.stamp == stamp, replyTurns[key]?[stamp] == turn else { return }
      kept(stamp, for: key)
      keep()
    }
  }

  /// Notes that `key`'s list comes from a launched process on `stamp` now. A list asked for
  /// from that binary has come: a later check may ask for it again at once.
  private func kept(_ stamp: ExecutableStamp?, for key: String) {
    stamps[key] = stamp
    launchedKeys.insert(key)
    if let stamp, askedFor[key]?.stamp == stamp { askedFor[key] = nil }
  }

  /// Reads the binary on disk for `key` into `onDisk`, unless a reading started after this
  /// one has ended first.
  private func readDisk(_ key: String, with reader: () async -> ExecutableStamp?) async {
    let ticket = (diskTickets[key] ?? 0) + 1
    diskTickets[key] = ticket
    guard let current = await reader() else { return }
    if ticket > onDisk[key]?.ticket ?? 0 { onDisk[key] = (current, ticket) }
  }

  /// Asks the probe for `folder` under `account` when no list is known for the account yet,
  /// else checks the list still comes from the `claude` on disk.
  func load(folder: URL, account: ClaudeAccount) {
    folders[account.key] = (folder, account)
    guard lists[account.key] != nil else {
      CapabilityStore.shared.capabilities(for: folder, account: account).loadIfNeeded()
      return
    }
    check(account.key)
  }

  /// Checks every list Drakar has shown against the binary on disk.
  func checkAll() {
    for key in folders.keys { check(key) }
    for agent in shownAgents { check(Self.key(agent)) }
  }

  /// Checks `agent`'s lists (every account's, for Claude) after its update. `force` reads
  /// them again whatever the disk says, when the update moved the version: a binary that is
  /// a wrapper script stays the same file when what it runs is replaced. Forced, a list not
  /// read yet is read too: the first reading may have run on the binary just replaced, or
  /// failed on it.
  func check(agent: AgentKind, force: Bool) {
    let keys =
      agent == .claude
      ? Array(folders.keys) : shownAgents.contains(agent) ? [Self.key(agent)] : []
    for key in keys {
      if force, isUnread(key), let reread = rereader(key) {
        reread()
      } else {
        check(key, force: force)
      }
    }
  }

  private func isUnread(_ key: String) -> Bool {
    if folders[key] != nil { return lists[key] == nil }
    return agentLists.keys.first(where: { Self.key($0) == key }) == nil
  }

  /// Reads the binary on disk for `key`: a Claude account's, or an agent's. Nil when Drakar
  /// has shown no list for it, so knows no folder to look from.
  private func stampReader(_ key: String) -> (() async -> ExecutableStamp?)? {
    if let (folder, account) = folders[key] { return { await self.currentStamp(folder, account) } }
    guard let agent = shownAgents.first(where: { Self.key($0) == key }) else { return nil }
    return { await self.currentAgentStamp(agent) }
  }

  /// Reads `key`'s list again. Nil for a folder deleted since (a worktree), which can start no
  /// probe.
  private func rereader(_ key: String) -> (() -> Void)? {
    if let (folder, account) = folders[key] {
      guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else {
        return nil
      }
      return { self.reread(folder, account) }
    }
    guard let agent = shownAgents.first(where: { Self.key($0) == key }) else { return nil }
    return { self.read(agent, queueing: true) }
  }

  /// Reads `key`'s list again when the binary a new session would start is not the one it
  /// came from: once for each binary found, again after `retryAfter` if that failed. A list
  /// from a binary that could not be read (`.launched(nil)`) has nothing to compare.
  private func check(_ key: String, force: Bool = false) {
    guard !isUnread(key), force || stamps[key] != nil || !launchedKeys.contains(key),
      // A check under way reads the disk after this was asked: only a forced one is owed.
      force || !checking.contains(key),
      let reader = stampReader(key), let reread = rereader(key)
    else { return }
    let generation = (checkGeneration[key] ?? 0) + 1
    checkGeneration[key] = generation
    checking.insert(key)
    Task {
      await readDisk(key, with: reader)
      // A newer check owns the key now: what this one read may be out of date.
      guard checkGeneration[key] == generation else { return }
      checking.remove(key)
      // The newest reading of the disk, this one's or a list's own since.
      guard let current = onDisk[key]?.stamp else { return }
      if !force {
        guard current != stamps[key] else { return }
        if let asked = askedFor[key], asked.stamp == current,
          Date.now.timeIntervalSince(asked.at) < Self.retryAfter
        {
          return
        }
      }
      askedFor[key] = (current, .now)
      reread()
    }
  }
}

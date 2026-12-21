import AppKit
import DrakarKit
import Foundation
import Observation

/// The models each account offers, as the newest `initialize` reply listed them: a
/// session's, or the capability probe's. In memory; no list is written into Drakar.
///
/// A CLI update can bring new models (Claude Code 2.1.354 added Opus 5.6), so each list
/// remembers the `claude` it came from, and is read again once the one on disk is another:
/// checked as a model pill or Settings shows, as Drakar comes forward, and after an update.
@Observable
final class ModelCatalog {
  static let shared = ModelCatalog(watchesActivation: true)

  /// Where a Claude list came from.
  enum Source: Equatable {
    /// A process Drakar started in this launch, from the binary it found then (nil when that
    /// could not be read).
    case launched(ExecutableStamp?)
    /// A process reattached from the session host, or its reply replayed from the host's log:
    /// it may run a `claude` replaced since.
    case reattached
  }

  private var lists: [String: [ModelOption]] = [:]
  /// The binary each list came from; none for a reattached process's.
  @ObservationIgnored private var stamps: [String: ExecutableStamp] = [:]
  /// The lists a launched process gave, as against a reattached one's.
  @ObservationIgnored private var launchedKeys: Set<String> = []
  /// The binary on disk a list was last asked again for, and when: a probe that fails is
  /// tried again only after `retryAfter`, not at every check.
  @ObservationIgnored private var askedFor: [String: (stamp: ExecutableStamp, at: Date)] = [:]
  /// The `claude` on disk as the last check found it, for each account.
  @ObservationIgnored private var onDisk: [String: ExecutableStamp] = [:]
  static let retryAfter: TimeInterval = 5 * 60
  /// The folder each account's list was last wanted for, which a probe again runs in.
  @ObservationIgnored private var folders: [String: (URL, ClaudeAccount)] = [:]
  @ObservationIgnored private var checking: Set<String> = []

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

  init(watchesActivation: Bool = false) {
    guard watchesActivation else { return }
    NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.checkAll() }
    }
  }

  /// Codex's models, from the newest `model/list`: one list until Codex accounts (slice 4).
  private(set) var codexModels: [ModelOption]?
  @ObservationIgnored private var isLoadingCodex = false

  /// Antigravity's models, from the newest `session/new` or `config_option_update`.
  private(set) var agyModels: [ModelOption]?
  @ObservationIgnored private var isLoadingAgy = false

  /// Grok's models, from `grok models` or the newest `session/new`.
  private(set) var grokModels: [ModelOption]?
  @ObservationIgnored private var isLoadingGrok = false

  func recordCodex(_ models: [ModelOption]) { codexModels = models }

  func recordAgy(_ models: [ModelOption]) { agyModels = models }

  func recordGrok(_ models: [ModelOption]) { grokModels = models }

  /// Asks a short-lived `agy acp` for its models, once, when no list is known yet:
  /// the pill lists them before an Antigravity session's first prompt.
  func loadAgy() {
    guard agyModels == nil, !isLoadingAgy else { return }
    isLoadingAgy = true
    Task {
      defer { isLoadingAgy = false }
      let environment = await AgentSession.environment.value
      guard let executable = AgyLaunch.locate(path: environment["PATH"]) else { return }
      let folder = FileManager.default.homeDirectoryForCurrentUser
      let configuration = AgyLaunch.configuration(
        executable: executable, environment: environment, folder: folder)
      if let snapshot = try? await AgyProbe.read(folder: folder, configuration: configuration),
        !snapshot.models.isEmpty
      {
        recordAgy(snapshot.models)
      }
    }
  }

  /// Asks `grok models` for its available models, once, when no list is known yet:
  /// Settings and the pill list them before a Grok session starts.
  func loadGrok() {
    guard grokModels == nil, !isLoadingGrok else { return }
    isLoadingGrok = true
    Task {
      defer { isLoadingGrok = false }
      let environment = await AgentSession.environment.value
      guard let executable = AgyLaunch.locate(path: environment["PATH"], binary: "grok") else {
        return
      }
      let home = FileManager.default.homeDirectoryForCurrentUser
      guard
        let result = try? await ProcessRunner.run(
          executable, ["models"], environment: environment, readsErrors: false,
          currentDirectory: home, timeout: .seconds(10)),
        !result.timedOut, result.status == 0
      else { return }
      let models = GrokModels.list(fromOutput: String(decoding: result.output, as: UTF8.self))
      if !models.isEmpty, grokModels == nil { recordGrok(models) }
    }
  }

  /// Asks a short-lived `codex app-server` for its models, once, when no list is known yet:
  /// the pill lists them before a Codex session's first prompt.
  func loadCodex() {
    guard codexModels == nil, !isLoadingCodex else { return }
    isLoadingCodex = true
    Task {
      defer { isLoadingCodex = false }
      let environment = await AgentSession.environment.value
      guard let executable = CodexLaunch.locate(path: environment["PATH"]) else { return }
      let configuration = CodexLaunch.configuration(
        executable: executable, environment: environment,
        folder: FileManager.default.homeDirectoryForCurrentUser)
      let results = try? await CodexOneShot(configuration: configuration).run { previous in
        previous == nil ? ("model/list", .object([:])) : nil
      }
      if let list = results?.first { recordCodex(CodexModels.list(list)) }
    }
  }

  func models(for account: ClaudeAccount) -> [ModelOption]? { lists[account.key] }

  /// A launched process's list replaces the account's, unless the account's list comes from
  /// the `claude` on disk and this one from another: a late reply from a process started
  /// before an update. A reattached one's fills it only while no launched process has given
  /// one: it may come from a `claude` updated since.
  func record(_ models: [ModelOption], for account: ClaudeAccount, from source: Source) {
    let key = account.key
    switch source {
    case .launched(let stamp):
      if let disk = onDisk[key], stamps[key] == disk, stamp != disk { return }
      lists[key] = models
      stamps[key] = stamp
      launchedKeys.insert(key)
    case .reattached:
      guard !launchedKeys.contains(key) else { return }
      lists[key] = models
      stamps[key] = nil
    }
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

  /// Checks every account's list Drakar has shown against the `claude` on disk. `force`
  /// reads them again whatever the disk says, after an update moved the version: a `claude`
  /// that is a wrapper script stays the same file when what it runs is replaced.
  func checkAll(force: Bool = false) {
    for key in folders.keys { check(key, force: force) }
  }

  /// Reads `key`'s list again when the `claude` a new session would start is not the one it
  /// came from: once for each binary found, again after `retryAfter` if that failed.
  private func check(_ key: String, force: Bool = false) {
    guard let (folder, account) = folders[key], lists[key] != nil else { return }
    // A check under way reads the disk after this was asked: only a forced one is owed.
    guard !checking.contains(key) || force else { return }
    // A folder deleted since (a worktree) can start no probe.
    guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else {
      return
    }
    checking.insert(key)
    Task {
      defer { checking.remove(key) }
      guard let current = await currentStamp(folder, account) else { return }
      onDisk[key] = current
      if !force {
        guard current != stamps[key] else { return }
        if let asked = askedFor[key], asked.stamp == current,
          Date.now.timeIntervalSince(asked.at) < Self.retryAfter
        {
          return
        }
      }
      askedFor[key] = (current, .now)
      reread(folder, account)
    }
  }
}

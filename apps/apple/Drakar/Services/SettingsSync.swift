import DrakarKit
import Foundation
import Observation
import Security
import SupportKit

/// Settings › General › iCloud › Sync settings with iCloud: the settings that are a matter of
/// taste follow the person to every Mac signed in to the same iCloud account, through iCloud's
/// key-value store. Off by default. `docs/icloud-sync.md` is the whole account.
///
/// Each key is its own entry in the store, under its defaults name, and `SettingsSyncPlan`
/// decides each against what this Mac and iCloud last agreed on. One pass runs when sync is
/// switched on, at launch, half a second after this Mac's defaults change, and when the store
/// says another Mac's change arrived.
///
/// The store needs the `com.apple.developer.ubiquity-kvstore-identifier` entitlement, which
/// only the Developer ID build carries, with the profile that validates it. Any other build
/// says it cannot reach iCloud, and never touches the store. A Debug build can be pointed at a
/// JSON file standing in for it with `-syncCloudFile <path>`, so two Debug copies can sync.
@MainActor @Observable
final class SettingsSync {
  static let shared = SettingsSync(
    defaults: SupportDefaults.store, domain: storeDomain, makeCloud: SettingsSync.makeCloud)

  /// The domain `SupportDefaults.store` keeps its values in: the app's, or a driven copy's
  /// suite, which never syncs (`AppEnvironment.isIsolated`) but must never read the person's.
  private static var storeDomain: String {
    let bundle = Bundle.main.bundleIdentifier ?? ""
    return SupportDefaults.isSeparate ? SupportDefaults.drivenSuiteName(for: bundle) : bundle
  }

  enum Status: Equatable {
    case off
    /// No entitlement and no file stand-in: a Debug or Apple Development build.
    case unavailable
    /// Switched on for the first time, giving iCloud a moment to bring down what another Mac
    /// put there, so this one takes it rather than overwriting it.
    case waiting
    /// In step. `broughtIn` is the last time another Mac's settings arrived, and how many.
    case upToDate(broughtIn: (date: Date, count: Int)?)
    /// The store refused a write for want of room: changes here stay here.
    case full

    static func == (lhs: Status, rhs: Status) -> Bool {
      switch (lhs, rhs) {
      case (.off, .off), (.unavailable, .unavailable), (.waiting, .waiting), (.full, .full):
        true
      case (.upToDate(let l), .upToDate(let r)):
        l?.date == r?.date && l?.count == r?.count
      default: false
      }
    }
  }

  private(set) var status: Status = .off

  /// Whether the switch is on. Stays on this Mac.
  var isOn: Bool { defaults.bool(forKey: Keys.enabled) }

  /// Whether this build can reach iCloud, or a file standing in for it.
  var isAvailable: Bool { makeCloud() != nil }

  /// The defaults synced, and the name of their persistent domain: the app's own, or a test's
  /// suite.
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let domain: String
  @ObservationIgnored private let makeCloud: @MainActor () -> SettingsCloud?
  /// How long a first switch-on waits for another Mac's settings to arrive.
  @ObservationIgnored var firstPassWait: Duration = .seconds(10)
  @ObservationIgnored private var cloud: SettingsCloud?
  @ObservationIgnored private var observer: (any NSObjectProtocol)?
  @ObservationIgnored private var pending: Task<Void, Never>?
  @ObservationIgnored private var broughtIn: (date: Date, count: Int)?

  init(
    defaults: UserDefaults, domain: String, makeCloud: @escaping @MainActor () -> SettingsCloud?
  ) {
    self.defaults = defaults
    self.domain = domain
    self.makeCloud = makeCloud
  }

  /// At launch: resumes sync when it was left on.
  func start() {
    if isOn { begin() } else { status = makeCloud() == nil ? .unavailable : .off }
  }

  /// The switch in Settings.
  func setOn(_ on: Bool) {
    defaults.set(on, forKey: Keys.enabled)
    if on { begin() } else { end() }
  }

  // MARK: - Running

  private func begin() {
    guard cloud == nil else { return }
    guard let cloud = makeCloud() else {
      status = .unavailable
      return
    }
    self.cloud = cloud
    cloud.onExternalChange = { [weak self] change in self?.heard(change) }
    observer = NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.schedule() }
    }
    cloud.synchronize()
    if accountChanged() { agreed = nil }
    guard agreed == nil, cloud.values().keys.allSatisfy({ !SyncedPreferences.travels($0) })
    else {
      pass()
      return
    }
    // Nothing agreed yet and nothing up there: either this is the first Mac, or iCloud has
    // not brought down another Mac's settings yet. Wait for the store to say, or ten seconds.
    status = .waiting
    pending = Task { [weak self, firstPassWait] in
      try? await Task.sleep(for: firstPassWait)
      guard !Task.isCancelled else { return }
      self?.pass()
    }
  }

  private func end() {
    pending?.cancel()
    pending = nil
    if let observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
    cloud?.onExternalChange = nil
    cloud = nil
    // What was agreed stays: switched on again, a change made on either side meanwhile is
    // still told from one that was not.
    status = makeCloud() == nil ? .unavailable : .off
  }

  /// A pass half a second after the last change to this Mac's defaults, so a slider dragged
  /// sends its last value, once.
  private func schedule() {
    guard cloud != nil, status != .waiting else { return }
    pending?.cancel()
    pending = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(500))
      guard !Task.isCancelled else { return }
      self?.pass()
    }
  }

  private func heard(_ change: SettingsCloudChange) {
    switch change {
    case .accountChange:
      // Another account's settings: what this Mac agreed with the last one says nothing
      // about them, so this pass is a first one.
      agreed = nil
    case .quotaViolation:
      status = .full
      return
    case .server, .initialSync:
      break
    }
    pending?.cancel()
    pass()
  }

  private func pass() {
    guard let cloud else { return }
    let local = SyncedPreferences.values(in: defaults, domain: domain)
    let remote = cloud.values().compactMapValues(PreferenceValue.init)
      .filter { SyncedPreferences.travels($0.key) }
    let plan = SettingsSyncPlan(local: local, cloud: remote, agreed: agreed)
    // Agreed before the defaults are written, so the change notification that writing them
    // posts finds nothing to send back.
    // Each written only when it changed: every write posts the defaults change that schedules
    // a pass, so an unconditional one would run a pass every half second, for ever.
    if plan.agreed != agreed { agreed = plan.agreed }
    let account = Self.accountDigest()
    if account != defaults.string(forKey: Keys.account) {
      defaults.set(account, forKey: Keys.account)
    }
    for (key, value) in plan.apply { defaults.set(value.object, forKey: key) }
    for key in plan.applyRemovals { defaults.removeObject(forKey: key) }
    for (key, value) in plan.push { cloud.set(value.object, for: key) }
    for key in plan.pushRemovals { cloud.remove(key) }
    if !plan.push.isEmpty || !plan.pushRemovals.isEmpty { cloud.synchronize() }
    if plan.appliedCount > 0 { broughtIn = (Date(), plan.appliedCount) }
    // A write the store refuses for want of room says so afterwards, as a quota change.
    status = .upToDate(broughtIn: broughtIn)
  }

  // MARK: - What this Mac remembers

  private enum Keys {
    static let enabled = "drakar.sync.enabled"
    static let agreed = "drakar.sync.agreed"
    static let account = "drakar.sync.account"
  }

  /// The values this Mac and iCloud last held in common; nil before the first pass.
  private var agreed: [String: PreferenceValue]? {
    get {
      defaults.data(forKey: Keys.agreed).flatMap {
        try? JSONDecoder().decode([String: PreferenceValue].self, from: $0)
      }
    }
    set {
      if let newValue, let data = try? JSONEncoder().encode(newValue) {
        defaults.set(data, forKey: Keys.agreed)
      } else {
        defaults.removeObject(forKey: Keys.agreed)
      }
    }
  }

  /// Whether the iCloud account is not the one the last pass ran with. Unknowable without a
  /// token, and then never claimed.
  private func accountChanged() -> Bool {
    guard let recorded = defaults.string(forKey: Keys.account),
      let current = Self.accountDigest()
    else { return false }
    return recorded != current
  }

  private static func accountDigest() -> String? {
    guard let token = FileManager.default.ubiquityIdentityToken,
      let data = try? NSKeyedArchiver.archivedData(
        withRootObject: token, requiringSecureCoding: true)
    else { return nil }
    return data.base64EncodedString()
  }

  /// The app's store: the key-value store when entitled, or a Debug build's file.
  static func makeCloud() -> SettingsCloud? {
    #if DEBUG
      let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
      if let path = arguments["syncCloudFile"] as? String, !path.isEmpty {
        return FileSettingsCloud.shared(at: URL(filePath: path))
      }
    #endif
    guard let task = SecTaskCreateFromSelf(nil),
      SecTaskCopyValueForEntitlement(
        task, "com.apple.developer.ubiquity-kvstore-identifier" as CFString, nil) != nil
    else { return nil }
    return UbiquitousSettingsCloud.shared
  }
}

// MARK: - Which settings travel

/// The settings that follow the person: how sessions start, the reviewer, the shortcuts, the
/// colours, what the transcript and Attention show, idle compaction, the terminal.
///
/// A list, not every `drakar.` key, so a setting added later stays on its Mac until somebody
/// decides it should travel. What stays, and why:
/// - Paths and what hangs on them: `claudePath`, `newSessionAccount`, the per-folder account
///   and agent picks, the projects, windows and sessions. Another Mac's folders are not here.
/// - What an agent may do: `allowsBypass` and the MCP server's switches. A yes on one Mac
///   does not arm another; a default mode of Bypass that arrives where Bypass is off is shown
///   as not allowed, as one would be after switching it off here.
/// - What is about this Mac: keep-awake (a desktop and a laptop differ), the runner, the
///   linked command, the pane sizes, the licence, Sparkle's, and sync's own.
enum SyncedPreferences {
  static let keys: Set<String> = [
    PreferenceKey.defaultAgent,
    PreferenceKey.defaultModel, PreferenceKey.codexDefaultModel,
    PreferenceKey.agyDefaultModel, PreferenceKey.grokDefaultModel,
    PreferenceKey.codexTitleModel, PreferenceKey.claudeGeneratesTitles,
    PreferenceKey.showsLegacyModels,
    PreferenceKey.defaultMode, PreferenceKey.codexDefaultMode,
    PreferenceKey.agyDefaultMode, PreferenceKey.grokDefaultMode,
    PreferenceKey.defaultEffort,
    PreferenceKey.reviewerAgent, PreferenceKey.reviewSendsBack,
    PreferenceKey.composerShortcuts, PreferenceKey.favoriteComposerShortcut,
    PreferenceKey.accentColor, PreferenceKey.tintsComposerByAgent,
    PreferenceKey.editorLeads, PreferenceKey.pinsLastPrompt, PreferenceKey.showsTimeline,
    PreferenceKey.showsMessageTimes,
    PreferenceKey.contextHighlight, PreferenceKey.showsRemoteControl,
    PreferenceKey.recognisesAsks, PreferenceKey.notifiesTurnEnds,
    PreferenceKey.compactsIdle, PreferenceKey.compactionFirst,
    PreferenceKey.editorScope,
    PreferenceKey.terminalFontSize, PreferenceKey.terminalScrollback,
    PreferenceKey.terminalBell,
  ]

  /// Families of keys: each agent's composer colour, and Attention's grid.
  static let prefixes = ["drakar.agentColor.", "drakar.attention."]

  static func travels(_ key: String) -> Bool {
    keys.contains(key) || prefixes.contains { key.hasPrefix($0) }
  }

  /// This Mac's stored values of the keys that travel. The persistent domain alone: the
  /// registered defaults, the launch arguments and the global domain are not settings anybody
  /// chose.
  static func values(in defaults: UserDefaults, domain: String) -> [String: PreferenceValue] {
    let stored = defaults.persistentDomain(forName: domain) ?? [:]
    return stored.filter { travels($0.key) }.compactMapValues(PreferenceValue.init)
  }
}

// MARK: - The store

enum SettingsCloudChange {
  case server, initialSync, quotaViolation, accountChange
}

/// Where synced settings live: iCloud's key-value store, or a file in a Debug build.
@MainActor
protocol SettingsCloud: AnyObject {
  func values() -> [String: Any]
  func set(_ value: Any, for key: String)
  func remove(_ key: String)
  func synchronize()
  var onExternalChange: ((SettingsCloudChange) -> Void)? { get set }
}

/// `NSUbiquitousKeyValueStore`. Touched only once sync is on: the store starts syncing for the
/// app the first time it is asked for.
@MainActor
final class UbiquitousSettingsCloud: SettingsCloud {
  static let shared = UbiquitousSettingsCloud()

  var onExternalChange: ((SettingsCloudChange) -> Void)?
  private let store = NSUbiquitousKeyValueStore.default

  private init() {
    NotificationCenter.default.addObserver(
      forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store,
      queue: .main
    ) { notification in
      let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
      MainActor.assumeIsolated {
        let change: SettingsCloudChange =
          switch reason {
          case NSUbiquitousKeyValueStoreInitialSyncChange: .initialSync
          case NSUbiquitousKeyValueStoreQuotaViolationChange: .quotaViolation
          case NSUbiquitousKeyValueStoreAccountChange: .accountChange
          default: .server
          }
        UbiquitousSettingsCloud.shared.onExternalChange?(change)
      }
    }
  }

  func values() -> [String: Any] { store.dictionaryRepresentation }
  func set(_ value: Any, for key: String) { store.set(value, forKey: key) }
  func remove(_ key: String) { store.removeObject(forKey: key) }
  func synchronize() { store.synchronize() }
}

#if DEBUG
  /// A property list standing in for iCloud, for two Debug copies to sync through. Read again
  /// every second; a change another copy wrote arrives as a server change.
  @MainActor
  final class FileSettingsCloud: SettingsCloud {
    private static var instances: [URL: FileSettingsCloud] = [:]

    static func shared(at url: URL) -> FileSettingsCloud {
      if let cloud = instances[url] { return cloud }
      let cloud = FileSettingsCloud(url: url)
      instances[url] = cloud
      return cloud
    }

    var onExternalChange: ((SettingsCloudChange) -> Void)?
    private let url: URL
    private var cached: [String: Any] = [:]
    private var poll: Task<Void, Never>?

    private init(url: URL) {
      self.url = url
      cached = read()
      poll = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(1))
          guard let self else { return }
          let now = self.read()
          if !NSDictionary(dictionary: now).isEqual(to: self.cached) {
            self.cached = now
            self.onExternalChange?(.server)
          }
        }
      }
    }

    func values() -> [String: Any] { cached }

    func set(_ value: Any, for key: String) {
      cached = read()
      cached[key] = value
      write()
    }

    func remove(_ key: String) {
      cached = read()
      cached[key] = nil
      write()
    }

    func synchronize() {}

    private func read() -> [String: Any] {
      (try? Data(contentsOf: url)).flatMap {
        try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
      } ?? [:]
    }

    private func write() {
      guard
        let data = try? PropertyListSerialization.data(
          fromPropertyList: cached, format: .xml, options: 0)
      else { return }
      try? data.write(to: url, options: .atomic)
    }
  }
#endif

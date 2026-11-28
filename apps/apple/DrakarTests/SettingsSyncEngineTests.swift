import DrakarKit
import Foundation
import Testing

@testable import Drakar

/// Two Macs, each with its own defaults, syncing through one store that tells the other when
/// a write lands, as iCloud's key-value store does.
@MainActor
@Suite("Settings sync between two Macs", .serialized)
struct SettingsSyncEngineTests {
  /// The store both Macs share. A write from one reaches the other as an external change.
  @MainActor final class Store {
    var values: [String: Any] = [:]
    var macs: [Cloud] = []
  }

  @MainActor final class Cloud: SettingsCloud {
    let store: Store
    var onExternalChange: ((SettingsCloudChange) -> Void)?
    init(_ store: Store) {
      self.store = store
      store.macs.append(self)
    }
    func values() -> [String: Any] { store.values }
    func set(_ value: Any, for key: String) {
      store.values[key] = value
      tellOthers()
    }
    func remove(_ key: String) {
      store.values[key] = nil
      tellOthers()
    }
    func synchronize() {}
    private func tellOthers() {
      for mac in store.macs where mac !== self { mac.onExternalChange?(.server) }
    }
  }

  @MainActor struct Mac {
    let suite: String
    let defaults: UserDefaults
    let sync: SettingsSync

    init(_ store: Store) {
      suite = ScratchDefaults.name()
      defaults = UserDefaults(suiteName: suite)!
      let cloud = Cloud(store)
      sync = SettingsSync(defaults: defaults, domain: suite) { cloud }
      sync.firstPassWait = .milliseconds(10)
    }

    func discard() {
      sync.setOn(false)
      ScratchDefaults.discard(suite)
    }
  }

  /// Long enough for the half-second debounce after a defaults change, and the first pass, on
  /// an idle Mac: for checking that nothing more happens.
  private func settle() async throws { try await Task.sleep(for: .milliseconds(800)) }

  /// Until `condition` holds, or ten seconds: the hosted suite runs its suites side by side, and
  /// a debounce that takes half a second alone can take several under that load.
  private func eventually(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
  }

  private func upToDate(_ mac: Mac) -> Bool {
    if case .upToDate = mac.sync.status { true } else { false }
  }

  @Test func theSecondMacTakesTheFirstsAndKeepsItsOwnLocal() async throws {
    let store = Store()
    let first = Mac(store)
    let second = Mac(store)
    defer {
      first.discard()
      second.discard()
    }
    first.defaults.set("FF0000FF", forKey: PreferenceKey.accentColor)
    first.defaults.set(false, forKey: PreferenceKey.allowsBypass)
    second.defaults.set("00FF00FF", forKey: PreferenceKey.accentColor)
    second.defaults.set("/opt/claude", forKey: PreferenceKey.claudePath)

    first.sync.setOn(true)
    try await eventually { store.values[PreferenceKey.accentColor] != nil }
    #expect(store.values[PreferenceKey.accentColor] as? String == "FF0000FF")
    #expect(store.values[PreferenceKey.allowsBypass] == nil)

    second.sync.setOn(true)
    try await eventually { upToDate(second) }
    #expect(second.defaults.string(forKey: PreferenceKey.accentColor) == "FF0000FF")
    #expect(second.defaults.string(forKey: PreferenceKey.claudePath) == "/opt/claude")
    #expect(store.values[PreferenceKey.claudePath] == nil)
    #expect(second.defaults.object(forKey: PreferenceKey.allowsBypass) == nil)
  }

  @Test func aChangeAndAResetReachTheOtherMac() async throws {
    let store = Store()
    let first = Mac(store)
    let second = Mac(store)
    defer {
      first.discard()
      second.discard()
    }
    first.sync.setOn(true)
    second.sync.setOn(true)
    try await eventually { upToDate(first) && upToDate(second) }

    first.defaults.set(true, forKey: PreferenceKey.pinsLastPrompt)
    first.defaults.set(15.0, forKey: PreferenceKey.terminalFontSize)
    try await eventually {
      second.defaults.object(forKey: PreferenceKey.terminalFontSize) != nil
        && second.defaults.object(forKey: PreferenceKey.pinsLastPrompt) != nil
    }
    #expect(second.defaults.object(forKey: PreferenceKey.pinsLastPrompt) as? Bool == true)
    #expect(second.defaults.double(forKey: PreferenceKey.terminalFontSize) == 15)
    // This store tells the other Mac once per write; iCloud's batches them, so the count is
    // of the last pass only.
    if case .upToDate(let broughtIn?) = second.sync.status {
      #expect(broughtIn.count >= 1)
    } else {
      Issue.record("expected the second Mac to say what arrived, got \(second.sync.status)")
    }

    first.defaults.removeObject(forKey: PreferenceKey.pinsLastPrompt)
    try await eventually { second.defaults.object(forKey: PreferenceKey.pinsLastPrompt) == nil }
    #expect(second.defaults.object(forKey: PreferenceKey.pinsLastPrompt) == nil)
    #expect(store.values[PreferenceKey.pinsLastPrompt] == nil)
  }

  /// A pass writes its record only when it changed: a write posts the defaults change that
  /// schedules the next pass, so an unconditional one would never stop.
  @Test func anIdleMacStopsPassing() async throws {
    let store = Store()
    let mac = Mac(store)
    defer { mac.discard() }
    mac.defaults.set("codex", forKey: PreferenceKey.defaultAgent)
    mac.sync.setOn(true)
    try await eventually { upToDate(mac) }
    try await settle()
    var changes = 0
    let observer = NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: mac.defaults, queue: nil
    ) { _ in changes += 1 }
    defer { NotificationCenter.default.removeObserver(observer) }
    try await settle()
    try await settle()
    #expect(changes == 0)
  }

  @Test func aMacWithSyncOffNeitherSendsNorTakes() async throws {
    let store = Store()
    let first = Mac(store)
    let second = Mac(store)
    defer {
      first.discard()
      second.discard()
    }
    first.sync.setOn(true)
    try await eventually { upToDate(first) }
    second.defaults.set("codex", forKey: PreferenceKey.defaultAgent)
    first.defaults.set("agy", forKey: PreferenceKey.defaultAgent)
    try await eventually { store.values[PreferenceKey.defaultAgent] != nil }
    try await settle()
    #expect(store.values[PreferenceKey.defaultAgent] as? String == "agy")
    #expect(second.defaults.string(forKey: PreferenceKey.defaultAgent) == "codex")
  }

  @Test func securityAndPathsNeverTravel() {
    for key in [
      PreferenceKey.allowsBypass, PreferenceKey.claudePath, PreferenceKey.newSessionAccount,
      PreferenceKey.accountForFolder, PreferenceKey.agentForFolder, PreferenceKey.keepsAwake,
      PreferenceKey.commandLinked, PreferenceKey.compactsIdleByConversation,
      "drakar.mcp.enabled", "drakar.mcp.allowWrites", "drakar.mcp.allowPermissions",
      "drakar.projects", "drakar.openWindows", "runner.settings", "license",
      "drakar.sync.enabled", "drakar.sync.agreed",
    ] {
      #expect(!SyncedPreferences.travels(key), "\(key) must stay on its Mac")
    }
    #expect(SyncedPreferences.travels(PreferenceKey.agentColor(.codex)))
    #expect(SyncedPreferences.travels("drakar.attention.question.badge"))
  }
}

import AppKit
import DrakarKit
import Foundation
import SupportKit
import SupportKitSettings
import Testing

@testable import Drakar

/// A protocol cannot require an enum case, so the fleet convention — every app
/// ships an About pane, and the identifiers behind it never move — is pinned here
/// instead. The raw values are load-bearing: they are the stored pane, the
/// `settings.pane.*` accessibility identifiers and what a screenshot stage names.
@Suite("Settings panes")
struct SettingsPaneTests {
  @Test @MainActor func experimentalTranscriptRouting() {
    func mode(
      _ enabled: Bool, voiceOver: Bool = false, override: CanvasTranscript.Mode? = nil,
      benchmark: Bool = false
    ) -> CanvasTranscript.Mode? {
      CanvasTranscript.resolvedMode(
        enabled: enabled, voiceOver: voiceOver, override: override, benchmark: benchmark)
    }
    #expect(mode(false) == nil)
    #expect(mode(true) == .hybrid)
    func viewport(
      _ enabled: Bool = true, voiceOver: Bool = false,
      override: CanvasTranscript.Mode? = nil, benchmark: Bool = false
    ) -> CanvasTranscript.Mode? {
      CanvasTranscript.resolvedMode(
        enabled: enabled, voiceOver: voiceOver,
        renderer: .viewport, override: override, benchmark: benchmark)
    }
    #expect(viewport() == .atlas)
    #expect(viewport(false) == nil)
    #expect(viewport(voiceOver: true) == nil)
    // Only the viewport draws ahead, and never over a benchmark arm's own placement.
    #expect(CanvasTranscript.drawsAhead(.atlas, benchmark: false))
    #expect(!CanvasTranscript.drawsAhead(.hybrid, benchmark: false))
    #expect(!CanvasTranscript.drawsAhead(.retained, benchmark: false))
    #expect(!CanvasTranscript.drawsAhead(.atlas, benchmark: true))
    #expect(viewport(benchmark: true) == nil)
    #expect(viewport(override: .hybrid) == .hybrid)
    #expect(mode(true, voiceOver: true) == nil)
    #expect(mode(true, benchmark: true) == nil)
    #expect(mode(false, override: .atlas, benchmark: true) == .atlas)
    #expect(mode(true, override: .retained) == .retained)
  }

  @Test @MainActor func duplicateTeamHasIndependentWorkersAndUniqueName() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = TeamStore(defaults: defaults)
    var original = AgentTeam()
    original.name = "Review"
    original.review = TeamWorker(agent: .claude, model: "opus")
    original.limit = 5
    original.proactive = true
    store.teams = [original]
    let copyID = store.add(copying: original)
    #expect(copyID != original.id)
    #expect(store.teams[1].review == original.review)
    #expect(store.teams[1].limit == 5)
    #expect(store.teams[1].proactive)
    store.teams[1].review.model = "sonnet"
    _ = store.add(copying: original)
    #expect(store.teams[0] == original)
    #expect(store.teams[1].name != store.teams[2].name)
    #expect(!store.nameAvailable(" review "))
    #expect(!store.nameAvailable(" "))
    #expect(store.nameAvailable("Review", excluding: original.id))
    #expect(TeamStore(defaults: defaults).teams == store.teams)
  }

  @Test @MainActor func renamingATeamKeepsItsNameWhenTheNewOneIsTaken() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = TeamStore(defaults: defaults)
    let first = store.add()
    let second = store.add()
    for (id, name) in [
      (first, " Astra lead "), (second, "astra LEAD"), (second, " "), (UUID(), "Nobody"),
    ] {
      store.unsavedName = (id, name)
      store.saveName()
      #expect(store.unsavedName == nil)
    }
    #expect(store.teams.map(\.name) == ["Astra lead", "New Team 2"])
    #expect(TeamStore(defaults: defaults).teams == store.teams)
  }

  /// A preset saved before the setting existed, or with a value this Drakar does not know,
  /// cleans up after review; a picked mode is kept.
  @Test @MainActor func workerCleanupDecodesLegacyPresetsAndRoundTrips() throws {
    let legacy = Data(
      """
      [{"id":"\(UUID().uuidString)","name":"Old","limit":2,"proactive":true,
        "research":{"agent":"claude","model":""},
        "implementation":{"agent":"claude","model":""},
        "review":{"agent":"codex","model":""}},
       {"name":"Future","cleanup":"someday"}]
      """.utf8)
    let decoded = try JSONDecoder().decode([AgentTeam].self, from: legacy)
    #expect(decoded.map(\.cleanup) == [.afterReview, .afterReview])
    #expect(decoded[0].limit == 2 && decoded[0].proactive && decoded[0].name == "Old")
    #expect(AgentTeam().cleanup == .afterReview)
    for mode in WorkerCleanup.allCases {
      var team = AgentTeam()
      team.cleanup = mode
      let data = try JSONEncoder().encode(team)
      #expect(try JSONDecoder().decode(AgentTeam.self, from: data) == team)
    }
  }

  @Test @MainActor func workerCleanupInstructionsFollowTheMode() {
    let lead = UUID()
    var team = AgentTeam()
    team.review.fallbacks = [TeamWorker(agent: .claude)]
    let afterReview = team.instructions(lead: lead)
    #expect(
      afterReview.contains(
        "call drakar_end_session with its session ID, close_tab true and reviewed_worker true"))
    #expect(
      afterReview.contains("Keep a worker that failed, hit a usage limit or asked a question open.")
    )
    #expect(afterReview.contains("delegate the same task once more"))
    team.cleanup = .afterLead
    let afterLead = team.instructions(lead: lead)
    #expect(!afterLead.contains("close_tab"))
    #expect(afterLead.contains("Drakar closes them after your turn"))
    #expect(afterLead.contains("delegate the same task once more"))
    team.cleanup = .manual
    let manual = team.instructions(lead: lead)
    #expect(!manual.contains("close_tab"))
    #expect(manual.contains("the person closes them"))
    #expect(manual.contains("delegate the same task once more"))
  }

  /// Duplicate pressed before the typing pause has saved the name.
  @Test @MainActor func duplicatingATeamWhileItsNameIsTypedCopiesTheNewName() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = TeamStore(defaults: defaults)
    let id = store.add()
    let asShown = try #require(store.teams.first)
    store.unsavedName = (id, "Astra lead")
    #expect(store.teams.map(\.name) == ["New Team"])
    _ = store.add(copying: asShown)
    #expect(store.teams.map(\.name) == ["Astra lead", "Astra lead Copy"])
    #expect(store.unsavedName == nil)
  }

  @Test func shipsAnAboutPane() {
    #expect(SettingsPane.allCases.contains { $0.rawValue == "about" })
  }

  /// Add a pane here when it is added to the enum; never rename one that has shipped. A pane
  /// taken out (Transcript) leaves a stored selection that falls back to General.
  @Test func keepsPaneIdentifiersStable() {
    #expect(
      SettingsPane.allCases.map(\.rawValue) == [
        "general", "theme", "composerShortcuts", "voice", "attention",
        "models", "teams", "terminal",
        "runner", "mcp", "iphone",
        "whatsNew", "updates", "about", "licence",
      ])
  }

  @Test func groupsRelatedSettingsInSidebarOrder() {
    let sections: [(SettingsPaneGroup, [Drakar.SettingsPane])] = [
      (.configuration, [.general, .appearance, .shortcuts, .voice, .attention]),
      (.sessions, [.agents, .teams, .terminal]),
      (.connections, [.runner, .mcp, .iphone]),
      (.information, [.whatsNew, .updates, .about, .licence]),
    ]
    #expect(SettingsPane.allCases == sections.flatMap { $0.1 })
    for (group, panes) in sections {
      #expect(SettingsPane.allCases.filter { $0.group == group } == panes)
    }
    let order = sections.map { $0.0 }
    #expect(order == order.sorted())
    #expect(SettingsPane.sectionTitle(for: .configuration) == nil)
    #expect(SettingsPane.sectionTitle(for: .sessions) == "Sessions")
    #expect(SettingsPane.sectionTitle(for: .connections) == "Connections")
    #expect(SettingsPane.sectionTitle(for: .information) == "Information")
  }

  /// A symbol name SF Symbols does not have draws nothing and fails nowhere else: Runner's
  /// sidebar row went out blank under `macbook.and.imac`.
  @Test func everyPaneHasAnIcon() {
    for pane in SettingsPane.allCases {
      #expect(
        NSImage(systemSymbolName: pane.systemImage, accessibilityDescription: nil) != nil,
        "\(pane.rawValue): \(pane.systemImage)")
    }
  }

  /// The slug is the prefix of every defaults key and the tail of every support URL,
  /// so it is not free to drift from the repo's name. `@MainActor` because `Support`
  /// takes the app target's default isolation; without it this does not compile.
  @Test @MainActor func theSupportIdentityIsThisApps() {
    #expect(Support.app.slug == "drakar")
    #expect(Support.app.siteURL.host() == "drakar.mgcrea.io")
  }

  /// The default account is run with `CLAUDE_CONFIG_DIR` unset, because the CLI keys its
  /// keychain item by the variable: picking `~/.claude` must not name it.
  @Test @MainActor func picksTheDefaultAccountByLeavingTheVariableUnset() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    let standard = ClaudeChoice.account(at: home + ".claude")
    #expect(standard.isDefault)
    #expect(ClaudeChoice.account(at: home + ".claude/").isDefault)
    #expect(standard.environment(["CLAUDE_CONFIG_DIR": "/elsewhere"])["CLAUDE_CONFIG_DIR"] == nil)

    let other = ClaudeChoice.account(at: home + ".claude-work")
    #expect(!other.isDefault)
    #expect(other.name == "work")
    #expect(other.environment([:])["CLAUDE_CONFIG_DIR"] == home + ".claude-work")
  }

  @Test @MainActor func composerShortcutDecodesWithoutAutoCloseAndRoundTrips() throws {
    let legacy = Data(
      #"[{"id":"11111111-1111-1111-1111-111111111111","label":"Commit","isEnabled":true,"kind":"skill","skill":"commit-task","prompt":""}]"#
        .utf8)
    let decoded = ComposerShortcut.read(legacy)
    #expect(decoded.count == 1)
    #expect(decoded[0].label == "Commit")
    #expect(decoded[0].skill == "commit-task")
    #expect(decoded[0].icon.isEmpty)
    #expect(decoded[0].iconName == nil)
    #expect(!decoded[0].autoSend)
    #expect(decoded[0].closeAfterTurn == .off)
    #expect(decoded[0].keyChord == nil)

    let saved = ComposerShortcut(
      label: "", icon: "checkmark.circle", isEnabled: true, kind: .skill, skill: "commit-task",
      autoSend: true, closeAfterTurn: .always)
    let encoded = try JSONEncoder().encode([saved])
    let roundTripped = ComposerShortcut.read(encoded)
    #expect(roundTripped.count == 1)
    #expect(roundTripped[0].iconName == "checkmark.circle")
    #expect(roundTripped[0].hasTrigger)
    #expect(roundTripped[0].displayTitle == "/commit-task")
    #expect(roundTripped[0].autoSend)
    #expect(roundTripped[0].closeAfterTurn == .always)
    #expect(roundTripped[0].keyChord == nil)

    let chord = ComposerKeyChord(key: "k", command: true, shift: true)
    var withChord = saved
    withChord.keyChord = chord
    let encodedChord = try JSONEncoder().encode([withChord])
    let restored = try #require(ComposerShortcut.read(encodedChord).first)
    #expect(restored.keyChord == chord)

    let invalidIcon = ComposerShortcut(icon: "not.a.real.symbol.name")
    #expect(invalidIcon.iconName == nil)
    #expect(!invalidIcon.hasTrigger)
  }

  /// `autoClose: true` from before the picker is Always. The Shift cases round-trip, and
  /// they close only on the side of Shift they name.
  @Test @MainActor func closeAfterTurnReadsTheOldBoolAndFollowsShift() throws {
    let turnedOn = ComposerShortcut.read(Data(#"[{"autoClose":true}]"#.utf8))
    #expect(turnedOn.first?.closeAfterTurn == .always)
    let turnedOff = ComposerShortcut.read(Data(#"[{"autoClose":false}]"#.utf8))
    #expect(turnedOff.first?.closeAfterTurn == .off)

    let saved = ComposerShortcut(closeAfterTurn: .whenShift)
    let encoded = try JSONEncoder().encode([saved])
    #expect(ComposerShortcut.read(encoded).first?.closeAfterTurn == .whenShift)

    let mode = ComposerShortcut.CloseAfterTurn.self
    #expect(!mode.off.closes(whenShiftHeld: false))
    #expect(!mode.off.closes(whenShiftHeld: true))
    #expect(mode.always.closes(whenShiftHeld: false))
    #expect(mode.always.closes(whenShiftHeld: true))
    #expect(!mode.whenShift.closes(whenShiftHeld: false))
    #expect(mode.whenShift.closes(whenShiftHeld: true))
    #expect(mode.unlessShift.closes(whenShiftHeld: false))
    #expect(!mode.unlessShift.closes(whenShiftHeld: true))
    #expect(mode.whenShift.followsShift)
    #expect(!mode.always.followsShift)
  }

  @Test @MainActor func everyShortcutPresetIconExists() {
    for preset in ShortcutsPane.presetIcons {
      #expect(
        NSImage(systemSymbolName: preset.symbol, accessibilityDescription: nil) != nil,
        "\(preset.name): \(preset.symbol)")
    }
  }

  @Test @MainActor func toolbarPinsKeepALegacyIdAndStopAtFour() {
    let legacy = "11111111-1111-1111-1111-111111111111"
    #expect(ComposerToolbarPins.ids(in: "") == [])
    #expect(ComposerToolbarPins.ids(in: "  \(legacy)  ") == [legacy])
    #expect(ComposerToolbarPins.ids(in: #"["a","a","","b","c"]"#) == ["a", "b", "c"])
    let crowded = (0..<6).map { "\"id-\($0)\"" }.joined(separator: ",")
    #expect(
      ComposerToolbarPins.ids(in: "[\(crowded)]") == ["id-0", "id-1", "id-2", "id-3"])
    #expect(ComposerToolbarPins.ids(in: "[") == [])

    var stored = legacy
    #expect(ComposerToolbarPins.ids(in: stored) == [legacy])
    stored = ComposerToolbarPins.setting(
      legacy, on: false, among: ComposerToolbarPins.ids(in: stored))
    #expect(stored == "")

    stored = ""
    for index in 0..<6 {
      stored = ComposerToolbarPins.setting(
        "id-\(index)", on: true, among: ComposerToolbarPins.ids(in: stored))
    }
    #expect(ComposerToolbarPins.ids(in: stored) == ["id-0", "id-1", "id-2", "id-3"])
    stored = ComposerToolbarPins.setting(
      "id-1", on: false, among: ComposerToolbarPins.ids(in: stored))
    #expect(ComposerToolbarPins.ids(in: stored) == ["id-0", "id-2", "id-3"])
    stored = ComposerToolbarPins.setting(
      "id-0", on: true, among: ComposerToolbarPins.ids(in: stored))
    #expect(ComposerToolbarPins.ids(in: stored) == ["id-0", "id-2", "id-3"])
    stored = ComposerToolbarPins.setting(
      "id-9", on: true, among: ComposerToolbarPins.ids(in: stored))
    #expect(ComposerToolbarPins.ids(in: stored) == ["id-0", "id-2", "id-3", "id-9"])
    #expect(ComposerToolbarPins.stored([]) == "")
  }
}

/// Settings › Runner (remote sessions spec §2, §3), its model over a defaults suite of each
/// test's own, never the person's: no test reaches their settings, their runner or their ssh.
/// The runner it saves goes to a sink of the test's own, never `SessionHost.runner`, which
/// `RunnerHostTests` alone changes; and its opt-in's host is on a directory of its own.
@MainActor
@Suite("Settings › Runner", .serialized, .timeLimit(.minutes(1)))
struct RunnerPaneTests {
  private let suite = ScratchDefaults.name()
  private let defaults: UserDefaults
  private let root = URL(
    fileURLWithPath: "/tmp/dr-\(UUID().uuidString.prefix(6))", isDirectory: true)
  /// What the pane put in `SessionHost.runner`, in order.
  @MainActor private final class Installed {
    var runners: [RunnerSettings?] = []
  }
  private let installed = Installed()

  init() throws {
    defaults = try #require(UserDefaults(suiteName: suite))
  }

  private func finish() {
    ScratchDefaults.discard(suite)
    try? FileManager.default.removeItem(at: root)
  }

  /// An opt-in of this test's own, its host on the test's own directory, read as the host is
  /// made and put back at once, as `RunnerRoleTests` does; with no helper to start, so it
  /// never runs one.
  private func role() -> RunnerRole {
    SessionHost.testDirectory = root.appending(path: "host", directoryHint: .isDirectory)
    let host = SessionHost(helper: root.appending(path: "no-helper"))
    SessionHost.testDirectory = nil
    return RunnerRole(defaults: defaults, directory: root, host: host)
  }

  private func model(
    open:
      @escaping @MainActor (RunnerSettings) async throws(RunnerFailure) ->
      RunnerConnection.Opened = { _ throws(RunnerFailure) in
        throw RunnerFailure(message: "not reached in this test", stderr: "")
      },
    role: RunnerRole? = nil
  ) -> RunnerPaneModel {
    let installed = installed
    return RunnerPaneModel(
      defaults: defaults, role: role ?? self.role(), install: { installed.runners.append($0) },
      open: open)
  }

  private func eventually(within limit: Duration = .seconds(5), _ condition: () -> Bool) async
    -> Bool
  {
    let deadline = ContinuousClock.now + limit
    while ContinuousClock.now < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return condition()
  }

  private func facts(from source: EnvironmentSource) -> RunnerFacts {
    RunnerFacts(
      drakar: "1.36.0", build: "136", hostMajors: [HostWire.major], home: "/Users/runner",
      user: "runner", hostname: "studio", environment: [:], environmentFrom: source,
      claude: [ClaudeCandidate(path: "/Users/runner/.local/bin/claude", version: "2.1.0")],
      accounts: ["/Users/runner/.claude"])
  }

  @Test func theRunnerPaneIsListed() throws {
    let panes = SettingsPane.allCases
    let runner = try #require(panes.firstIndex(of: .runner))
    let terminal = try #require(panes.firstIndex(of: .terminal))
    #expect(runner == terminal + 1)
    #expect(SettingsPane.runner.title == "Runner")
    #expect(!SettingsPane.runner.systemImage.isEmpty)
  }

  /// Saving no destination removes the runner, and its host with it.
  @Test func anEmptyDestinationMeansNoRunner() {
    defer { finish() }
    RunnerSettings.write(RunnerSettings(name: "Studio", destination: "studio.local"), to: defaults)
    let model = model()
    #expect(model.destination == "studio.local")
    model.destination = "  "
    #expect(model.canSave)
    model.save()
    #expect(RunnerSettings.read(from: defaults) == nil)
    #expect(installed.runners == [nil])
    #expect(!model.canSave)
  }

  /// Saving puts the runner in place; it keeps its id across its edits, and the same runner
  /// again is not saved twice.
  @Test func savingARunnerMakesItsHost() throws {
    defer { finish() }
    let model = model()
    #expect(model.drakarPath == "/Applications/Drakar.app")
    #expect(!model.canSave)
    model.name = "Studio"
    model.destination = " me@studio.local "
    model.save()
    let saved = try #require(RunnerSettings.read(from: defaults))
    #expect(saved.name == "Studio")
    #expect(saved.destination == "me@studio.local")
    #expect(saved.drakarPath == "/Applications/Drakar.app")
    #expect(installed.runners == [saved])
    #expect(!model.canSave)

    model.drakarPath = "~/Applications/Drakar.app"
    #expect(model.canSave)
    model.save()
    let moved = try #require(RunnerSettings.read(from: defaults))
    #expect(moved.id == saved.id)
    #expect(moved.drakarPath == "~/Applications/Drakar.app")
    #expect(installed.runners == [saved, moved])
    // The pane opened again shows it, under the same id.
    #expect(self.model().typed == moved)

    // Removed, then another: another runner, another id.
    model.destination = ""
    model.save()
    model.destination = "other.local"
    model.save()
    #expect(try #require(RunnerSettings.read(from: defaults)).id != saved.id)
  }

  /// Test reaches the runner as typed, unsaved: it shows the facts, names the runner after its
  /// hostname when no name was typed, and closes the connection and its ssh. Nothing is put
  /// in place.
  @Test func testingShowsTheFactsAndLetsGo() async throws {
    var links: [(client: HostClient, peer: Int32, ssh: Process)] = []
    defer {
      for link in links {
        close(link.peer)
        if link.ssh.isRunning { link.ssh.terminate() }
      }
      finish()
    }
    let stated = facts(from: .ssh)
    var opened: [RunnerSettings] = []
    // A connection over a socket pair, carried by an ssh that would outlast the test.
    let model = model(open: { settings throws(RunnerFailure) in
      opened.append(settings)
      var ends: [Int32] = [0, 0]
      let ssh = Process()
      ssh.executableURL = URL(filePath: "/bin/sleep")
      ssh.arguments = ["30"]
      guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0, (try? ssh.run()) != nil else {
        throw RunnerFailure(message: "no fake runner", stderr: "")
      }
      let client = HostClient.connect(fd: ends[0])
      links.append((client, ends[1], ssh))
      return (client, stated, ssh)
    })
    model.destination = "studio.local"
    await model.test()
    #expect(opened.map(\.destination) == ["studio.local"])
    #expect(opened.map(\.name) == [""])
    #expect(model.check == .passed(stated))
    #expect(model.name == "studio")
    let first = try #require(links.first)
    #expect(await eventually { first.client.isClosed })
    #expect(await eventually { !first.ssh.isRunning })
    #expect(installed.runners.isEmpty)
    #expect(RunnerSettings.read(from: defaults) == nil)

    // Facts of another destination are not shown for this one, and a name typed is kept.
    model.name = "Studio"
    model.destination = "other.local"
    #expect(model.check == .idle)
    await model.test()
    #expect(model.check == .passed(stated))
    #expect(model.name == "Studio")
    #expect(links.count == 2)
    #expect(await eventually { links.allSatisfy { $0.client.isClosed } })
  }

  @Test func aFailedTestSaysWhy() async {
    defer { finish() }
    let failure = RunnerFailure(
      message: "ssh to studio.local ended before Drakar answered there.",
      stderr: "Permission denied (publickey).")
    let model = model(open: { _ throws(RunnerFailure) in throw failure })
    model.destination = "studio.local"
    await model.test()
    #expect(model.check == .failed(failure))
    #expect(model.name.isEmpty)
  }

  /// Every change of the opt-in is applied: on, the runner's environment is written.
  @Test func theOptInIsAppliedOnEveryChange() async throws {
    let role = role()
    defer {
      role.accepts = false
      role.apply()
      finish()
    }
    let model = model(role: role)
    #expect(!model.accepts)
    let file = RunnerEnvironment.file(in: root).path(percentEncoded: false)
    model.accepts = true
    #expect(defaults.bool(forKey: RunnerRole.acceptsKey))
    #expect(await eventually(within: .seconds(15)) { FileManager.default.fileExists(atPath: file) })
    try FileManager.default.removeItem(atPath: file)
    model.accepts = false
    #expect(!defaults.bool(forKey: RunnerRole.acceptsKey))
    model.accepts = true
    #expect(await eventually(within: .seconds(15)) { FileManager.default.fileExists(atPath: file) })
  }
}

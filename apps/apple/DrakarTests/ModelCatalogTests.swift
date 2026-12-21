import DrakarKit
import Foundation
import Testing

@testable import Drakar

@MainActor
@Suite("An account's models, read again when its claude changes")
struct ModelCatalogTests {

  final class Calls { var count = 0 }

  /// Exists: a check skips a folder deleted since.
  private let folder = FileManager.default.temporaryDirectory
  private let account = ClaudeAccount(directory: URL(filePath: "/tmp/.claude-a"), isDefault: false)
  private let old = ExecutableStamp(
    path: "/v/2.1.353", size: 1, modified: Date(timeIntervalSince1970: 1))
  private let new = ExecutableStamp(
    path: "/v/2.1.354", size: 2, modified: Date(timeIntervalSince1970: 2))

  private func models(_ name: String) -> [ModelOption] {
    [ModelOption(value: "opus", resolvedModel: "claude-\(name)", displayName: name)]
  }

  /// A catalog whose binary on disk is `current`, counting the readings it asks for.
  private func catalog(current: @escaping () -> ExecutableStamp?) -> (ModelCatalog, Calls) {
    let catalog = ModelCatalog()
    let calls = Calls()
    catalog.currentStamp = { _, _ in current() }
    catalog.reread = { _, _ in calls.count += 1 }
    return (catalog, calls)
  }

  private func settle() async throws {
    for _ in 0..<5 { try await Task.sleep(for: .milliseconds(20)) }
  }

  @Test func aListFromTheClaudeOnDiskIsNotReadAgain() async throws {
    let (catalog, calls) = catalog { self.new }
    catalog.record(models("opus-5-6"), for: account, from: .launched(new))
    catalog.load(folder: folder, account: account)
    try await settle()
    #expect(calls.count == 0)
  }

  @Test func anUpdatedClaudeIsAskedAgainOnce() async throws {
    let (catalog, calls) = catalog { self.new }
    catalog.record(models("opus-5-5"), for: account, from: .launched(old))
    catalog.load(folder: folder, account: account)
    try await settle()
    #expect(calls.count == 1)
    // A probe that failed leaves the old list: the same binary is not asked again.
    catalog.load(folder: folder, account: account)
    catalog.checkAll()
    try await settle()
    #expect(calls.count == 1)
  }

  @Test func checkAllCoversAccountsShownBefore() async throws {
    var current = old
    let (catalog, calls) = catalog { current }
    catalog.record(models("opus-5-5"), for: account, from: .launched(old))
    catalog.load(folder: folder, account: account)
    try await settle()
    #expect(calls.count == 0)
    current = new
    catalog.checkAll()
    try await settle()
    #expect(calls.count == 1)
  }

  @Test func aReattachedListIsCheckedAgainstTheDisk() async throws {
    let (catalog, calls) = catalog { self.new }
    catalog.record(models("opus-5-5"), for: account, from: .reattached)
    #expect(catalog.models(for: account) == models("opus-5-5"))
    catalog.load(folder: folder, account: account)
    try await settle()
    #expect(calls.count == 1)
  }

  @Test func aReattachedListNeverReplacesALaunchedOne() {
    let catalog = ModelCatalog()
    catalog.record(models("opus-5-6"), for: account, from: .launched(new))
    catalog.record(models("opus-5-5"), for: account, from: .reattached)
    #expect(catalog.models(for: account) == models("opus-5-6"))
    catalog.record(models("opus-5-7"), for: account, from: .launched(nil))
    #expect(catalog.models(for: account) == models("opus-5-7"))
  }

  /// A process started before the update answers after the new binary's list came in.
  @Test func aLateReplyFromTheOldClaudeKeepsTheNewList() async throws {
    let (catalog, calls) = catalog { self.new }
    catalog.record(models("opus-5-5"), for: account, from: .launched(old))
    catalog.load(folder: folder, account: account)
    try await settle()
    #expect(calls.count == 1)
    catalog.record(models("opus-5-6"), for: account, from: .launched(new))
    catalog.record(models("opus-5-5"), for: account, from: .launched(old))
    #expect(catalog.models(for: account) == models("opus-5-6"))
  }

  /// An update that moved the version reads again even when the path looks the same, as a
  /// wrapper script's does.
  @Test func aForcedCheckReadsAgainFromTheSameFile() async throws {
    let (catalog, calls) = catalog { self.new }
    catalog.record(models("opus-5-6"), for: account, from: .launched(new))
    catalog.load(folder: folder, account: account)
    try await settle()
    #expect(calls.count == 0)
    catalog.check(agent: .claude, force: true)
    try await settle()
    #expect(calls.count == 1)
  }

  @Test func aDeletedFolderAsksNothing() async throws {
    let (catalog, calls) = catalog { self.new }
    let gone = folder.appending(path: "drakar-gone-\(UUID().uuidString)")
    catalog.record(models("opus-5-5"), for: account, from: .launched(old))
    catalog.load(folder: gone, account: account)
    try await settle()
    #expect(calls.count == 0)
  }

  @Test func noClaudeFoundAsksNothing() async throws {
    let (catalog, calls) = catalog { nil }
    catalog.record(models("opus-5-5"), for: account, from: .launched(old))
    catalog.load(folder: folder, account: account)
    try await settle()
    #expect(calls.count == 0)
  }

  /// A catalog whose Codex, Antigravity and Grok binaries on disk are `current`, noting the
  /// readings it asks for.
  private func agentCatalog(current: @escaping () -> ExecutableStamp?) -> (
    ModelCatalog, Readings
  ) {
    let catalog = ModelCatalog()
    let readings = Readings()
    catalog.currentAgentStamp = { _ in current() }
    catalog.readAgent = { readings.agents.append($0) }
    // Never a reading of the Mac's own: tests give the lists.
    catalog.currentStamp = { _, _ in nil }
    return (catalog, readings)
  }

  final class Readings { var agents: [AgentKind] = [] }

  @Test(arguments: [AgentKind.codex, .agy, .grok])
  func anUpdatedAgentIsAskedAgainOnce(agent: AgentKind) async throws {
    let (catalog, readings) = agentCatalog { self.new }
    catalog.record(models("old"), for: agent, from: .launched(old))
    load(agent, in: catalog)
    try await settle()
    #expect(readings.agents == [agent])
    load(agent, in: catalog)
    catalog.checkAll()
    try await settle()
    #expect(readings.agents == [agent])
  }

  @Test func anAgentListFromTheBinaryOnDiskIsNotReadAgain() async throws {
    let (catalog, readings) = agentCatalog { self.new }
    catalog.recordCodex(models("gpt"), from: .launched(new))
    catalog.loadCodex()
    try await settle()
    #expect(readings.agents.isEmpty)
  }

  @Test func aReattachedAgentListFillsButNeverReplaces() async throws {
    let (catalog, readings) = agentCatalog { self.new }
    catalog.recordGrok(models("old"), from: .reattached)
    #expect(catalog.grokModels == models("old"))
    catalog.loadGrok()
    try await settle()
    #expect(readings.agents == [.grok])
    catalog.recordGrok(models("new"), from: .launched(new))
    catalog.recordGrok(models("old"), from: .reattached)
    #expect(catalog.grokModels == models("new"))
  }

  @Test func aLateReplyFromTheOldAgentKeepsTheNewList() async throws {
    let (catalog, _) = agentCatalog { self.new }
    catalog.recordAgy(models("old"), from: .launched(old))
    catalog.loadAgy()
    try await settle()
    catalog.recordAgy(models("new"), from: .launched(new))
    catalog.recordAgy(models("old"), from: .launched(old))
    #expect(catalog.agyModels == models("new"))
  }

  /// After an update from Settings: only that agent, and only once its list was shown.
  @Test func anUpdateChecksThatAgentAlone() async throws {
    let (catalog, readings) = agentCatalog { self.new }
    catalog.recordCodex(models("gpt"), from: .launched(new))
    catalog.recordGrok(models("grok"), from: .launched(new))
    catalog.check(agent: .codex, force: true)
    try await settle()
    #expect(readings.agents.isEmpty)
    catalog.loadCodex()
    catalog.loadGrok()
    try await settle()
    catalog.check(agent: .codex, force: true)
    try await settle()
    #expect(readings.agents == [.codex])
  }

  /// The binary is updated outside Drakar after a check: a session started on the new one
  /// gives its list before any check sees the disk again.
  @Test func aNewSessionsListIsTakenBeforeTheDiskIsCheckedAgain() async throws {
    var current = old
    let (catalog, _) = agentCatalog { current }
    catalog.recordCodex(models("old"), from: .launched(old))
    catalog.loadCodex()
    try await settle()
    current = new
    catalog.recordCodex(models("new"), from: .launched(new))
    try await settle()  // the disk tells which of the two binaries is current
    #expect(catalog.codexModels == models("new"))
  }

  /// A session started before the update answers after one started after it, with no check
  /// in between.
  @Test func aLateReplyWithNoCheckBetweenKeepsTheNewList() async throws {
    let (catalog, _) = agentCatalog { self.new }
    catalog.loadCodex()
    try await settle()
    catalog.recordCodex(models("new"), from: .launched(new))
    catalog.recordCodex(models("old"), from: .launched(old))
    try await settle()
    #expect(catalog.codexModels == models("new"))
  }

  /// Sessions report models before the list was ever shown: a late one is checked all the
  /// same.
  @Test func aLateReplyBeforeAnyLoadKeepsTheNewList() async throws {
    let (catalog, _) = agentCatalog { self.new }
    catalog.recordAgy(models("new"), from: .launched(new))
    catalog.recordAgy(models("old"), from: .launched(old))
    try await settle()
    #expect(catalog.agyModels == models("new"))
  }

  /// Two replies from the updated binary wait on the disk together: the later one is kept.
  @Test func theLaterOfTwoRepliesFromOneBinaryIsKept() async throws {
    let (catalog, _) = agentCatalog { self.new }
    catalog.recordGrok(models("old"), from: .launched(old))
    catalog.recordGrok(models("first"), from: .launched(new))
    catalog.recordGrok(models("second"), from: .launched(new))
    try await settle()
    #expect(catalog.grokModels == models("second"))
  }

  /// A list from a binary that could not be read has nothing to compare with the disk.
  @Test func aListWithNoStampIsNotReadAgain() async throws {
    let (catalog, readings) = agentCatalog { self.new }
    catalog.recordCodex(models("gpt"))
    catalog.loadCodex()
    try await settle()
    #expect(readings.agents.isEmpty)
  }

  /// Settings updates the agent while its first reading runs: one more is owed.
  @Test func anUpdateWithNoListYetReadsAgain() async throws {
    let (catalog, readings) = agentCatalog { self.new }
    catalog.loadGrok()  // no list: the first reading
    catalog.check(agent: .grok, force: true)
    try await settle()
    #expect(readings.agents == [.grok, .grok])
  }

  private func load(_ agent: AgentKind, in catalog: ModelCatalog) {
    switch agent {
    case .codex: catalog.loadCodex()
    case .agy: catalog.loadAgy()
    case .grok: catalog.loadGrok()
    case .claude: break
    }
  }
}

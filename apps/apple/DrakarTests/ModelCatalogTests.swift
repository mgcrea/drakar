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
    catalog.checkAll(force: true)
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
}

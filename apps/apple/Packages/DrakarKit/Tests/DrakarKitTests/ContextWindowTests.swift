import DrakarKit
import Foundation
import Testing

@Suite("Context window")
struct ContextWindowTests {

  @Test func prefersTheSessionsOwnModel() {
    let window = ContextWindow.resolve(
      sessionModelID: "claude-opus-5[1m]", accountModelID: "sonnet",
      messageModelID: "claude-opus-5", observedTotal: 10)
    #expect(window == ContextWindow(limit: 1_000_000, source: .sessionModel("claude-opus-5[1m]")))
  }

  @Test func fallsBackToTheAccountThenTheMessage() {
    #expect(
      ContextWindow.resolve(
        sessionModelID: nil, accountModelID: "opus[1m]", messageModelID: "claude-opus-5",
        observedTotal: 0
      ).source == .accountDefault("opus[1m]"))
    #expect(
      ContextWindow.resolve(
        sessionModelID: nil, accountModelID: nil, messageModelID: "claude-opus-5",
        observedTotal: 0) == ContextWindow(limit: 1_000_000, source: .assumed("claude-opus-5")))
    #expect(
      ContextWindow.resolve(
        sessionModelID: nil, accountModelID: nil, messageModelID: nil, observedTotal: 0)
        == ContextWindow(limit: 200_000, source: .unknown))
  }

  /// As Claude Code 2.1.354 answered `get_context_usage` for each.
  @Test(arguments: [
    "claude-opus-5-6", "claude-opus-5-5", "claude-opus-5", "claude-opus-4-8", "claude-opus-4-7",
    "claude-sonnet-5-6", "claude-sonnet-5-5", "claude-sonnet-5", "claude-fable-5-2",
    "claude-fable-5-1", "claude-fable-5", "claude-haiku-5-5", "claude-sonnet-4-6[1m]",
    "opus", "sonnet", "haiku", "fable", "best", "default", "opusplan", "opus[1m]",
    // Not out yet, or dated.
    "claude-opus-6", "claude-opus-5-20260101", "claude-opus-4-10",
  ])
  func theseModelsHaveAMillion(id: String) {
    #expect(ContextWindow.limit(forModelID: id) == 1_000_000)
  }

  @Test(arguments: [
    "claude-opus-4-6", "claude-sonnet-4-6", "claude-haiku-4-5-20251001", "claude-haiku-4-5",
    "claude-opus-4-20250514", "claude-opus-4-1-20250805", "claude-3-opus-20240229",
    "claude-3-7-sonnet-20250219", "claude-haiku-5", "claude-opus", "claude", "",
    "us.anthropic.claude-opus-4-6-v1:0", "gpt-6.3-astra", "grok-4.7", "my-gateway-model",
  ])
  func theOthersHaveTheUsualWindow(id: String) {
    #expect(ContextWindow.limit(forModelID: id) == 200_000)
  }

  /// A larger session with no attachment reads 389k against an assumed 200k: the measurement
  /// wins, so the gauge never passes full.
  @Test func usageAboveTheWindowMeansAWiderWindow() {
    let window = ContextWindow.resolve(
      sessionModelID: nil, accountModelID: nil, messageModelID: "claude-opus-4-6",
      observedTotal: 389_013)
    #expect(window == ContextWindow(limit: 1_000_000, source: .observed))
  }

  @Test func aReportedLimitIsTakenAsItIs() throws {
    let gauge = try #require(
      ContextGauge.make(
        usage: TokenUsage(input: 1, cacheCreation: 0, cacheRead: 149_999, output: 0),
        reportedLimit: 200_000, initModelID: "claude-opus-5[1m]", attachmentModelID: nil,
        accountModelID: nil, messageModelID: nil))
    #expect(gauge.window == ContextWindow(limit: 200_000, source: .reported))
    #expect(gauge.fraction == 0.75)
    #expect(gauge.level() == .high)
    #expect(gauge.level(highlightingFrom: 80) == .normal)
  }

  @Test func theInitModelStandsForTheSession() throws {
    let gauge = try #require(
      ContextGauge.make(
        usage: TokenUsage(input: 0, cacheCreation: 0, cacheRead: 950_000, output: 0),
        reportedLimit: nil, initModelID: "claude-opus-5[1m]", attachmentModelID: nil,
        accountModelID: nil, messageModelID: "claude-opus-5"))
    #expect(gauge.window.limit == 1_000_000)
    #expect(gauge.level() == .critical)
    #expect(gauge.level(highlightingFrom: 80) == .critical)
  }

  @Test func theHighlightStartsAtTheChosenShare() {
    let gauge = ContextGauge(used: 55, window: ContextWindow(limit: 100, source: .reported))
    #expect(gauge.level() == .high)
    #expect(gauge.level(highlightingFrom: 60) == .normal)
    #expect(ContextGauge(used: 49, window: gauge.window).level() == .normal)
  }

  @Test func noUsageIsNoGauge() {
    #expect(
      ContextGauge.make(
        usage: nil, reportedLimit: 200_000, initModelID: nil, attachmentModelID: nil,
        accountModelID: nil, messageModelID: nil) == nil)
  }

  @Test func readsTheAccountsConfiguredModel() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "account-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data(#"{"model":"opus[1m]","theme":"dark"}"#.utf8)
      .write(to: folder.appending(path: "settings.json"))
    #expect(
      ContextWindow.accountModelID(ClaudeAccount(directory: folder, isDefault: false)) == "opus[1m]"
    )
    #expect(
      ContextWindow.accountModelID(
        ClaudeAccount(directory: folder.appending(path: "none"), isDefault: false)) == nil)
  }
}

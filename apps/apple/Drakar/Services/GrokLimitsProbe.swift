import DrakarKit
import Foundation

/// Asking Grok Build (`grok`) for the account's live allowance and subscription tier.
///
/// Grok writes no plan limits to disk. Its TUI's `/usage` fetches them, and the same code
/// answers an Agent Client Protocol extension method over `grok agent stdio`:
/// `x.ai/account/usage` since grok 2, `x.ai/billing` before it (each sent on the wire with a
/// leading `_`). Running the user's own `grok` creates no session
/// directory and no `active_sessions.json` entry, sends no prompt, and avoids touching
/// `auth.json`.
nonisolated enum GrokLimitsProbe {
  static let timeout: Duration = .seconds(15)

  /// `$GROK_HOME` when set and non-empty, else `~/.grok`.
  static func resolveHome(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> URL {
    if let custom = environment["GROK_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
      !custom.isEmpty
    {
      return URL(
        filePath: (custom as NSString).expandingTildeInPath, directoryHint: .isDirectory)
    }
    return home.appending(path: ".grok", directoryHint: .isDirectory)
  }

  /// True once `directory` holds xAI Grok Build's markers (`version.json` or `config.toml`,
  /// and `sessions/`), so Macs that have never run Grok Build (or only run the unrelated
  /// community `grok-cli`, which keeps `~/.grok/user-settings.json`) skip probing.
  static func isHomePresent(at directory: URL) -> Bool {
    let fileManager = FileManager.default
    func exists(_ name: String) -> Bool {
      fileManager.fileExists(atPath: directory.appending(path: name).path(percentEncoded: false))
    }
    return (exists("version.json") || exists("config.toml")) && exists("sessions")
  }

  /// Probes `executable` via `grok agent stdio` (`initialize`, then `_x.ai/account/usage`, then
  /// `_x.ai/billing` when that is refused, as grok 1 does)
  /// and returns the decoded allowance, or nil on timeout, cancellation, or error.
  static func limits(
    executable: URL,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    directory: URL = FileManager.default.homeDirectoryForCurrentUser,
    timeout: Duration = timeout
  ) async -> GrokUsage? {
    guard !Task.isCancelled else { return nil }
    let configuration = AgentProcess.Configuration(
      executable: executable,
      arguments: ["agent", "stdio"],
      environment: environment,
      currentDirectory: directory)
    let accountUsage = "_x.ai/account/usage"
    var askedBilling = false
    let output = try? await AgyOneShot(configuration: configuration, timeout: timeout).run(
      tolerating: [accountUsage]
    ) { previous in
      guard let previous else { return (accountUsage, .object([:])) }
      guard previous == .null, !askedBilling else { return nil }
      askedBilling = true
      return ("_x.ai/billing", .object([:]))
    }
    guard !Task.isCancelled, let result = output?.results.last else { return nil }
    return GrokUsage(billingResult: result, at: .now)
  }
}

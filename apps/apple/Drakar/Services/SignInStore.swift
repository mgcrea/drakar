import DrakarKit
import Foundation
import Observation

/// Each Claude account's login as `claude auth status` reports it, and the sign-ins Drakar
/// opened for them: `claude auth login` run in a project window's terminal, with no shell
/// around it, so that its own exit status says how it went. One for the app, since every
/// window shows the same accounts.
///
/// Read at launch and every hour for the account popover's "Sign-in ends in 3 days", when a
/// sign-in card shows, and once a sign-in ends.
@Observable
final class SignInStore {
  static let shared = SignInStore()

  struct Reading: Equatable {
    var status: ClaudeAuthStatus
    var at: Date
  }

  /// By `ClaudeAccount.key`.
  private(set) var readings: [String: Reading] = [:]
  /// Accounts whose `claude auth login` runs in a terminal tab now.
  private(set) var signingIn: Set<String> = []
  /// Why an account's last sign-in from Drakar did not sign it in, until the next one.
  private(set) var failures: [String: String] = [:]

  @ObservationIgnored private var inFlight: [String: Task<ClaudeAuthStatus?, Never>] = [:]
  @ObservationIgnored private var poll: Timer?
  @ObservationIgnored private let read: (ClaudeAccount) async -> ClaudeAuthStatus?

  static let pollInterval: TimeInterval = 3600
  /// A card shown again soon after reads what the last reading said.
  static let throttle: TimeInterval = 15

  /// `read` replaces running `claude auth status`, for tests.
  init(read: ((ClaudeAccount) async -> ClaudeAuthStatus?)? = nil) {
    self.read = read ?? { await Self.readStatus(of: $0) }
  }

  func status(of account: ClaudeAccount) -> ClaudeAuthStatus? { readings[account.key]?.status }
  func isSigningIn(_ account: ClaudeAccount) -> Bool { signingIn.contains(account.key) }
  func failure(of account: ClaudeAccount) -> String? { failures[account.key] }

  /// Reads every account once AccountStore has found them, then every hour. Not in a hosted
  /// test run or a second copy, whose accounts are not the person's.
  func start() async {
    guard !AppEnvironment.isIsolated, poll == nil else { return }
    await AccountStore.shared.start()
    await refreshAll()
    poll = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) {
      [weak self] _ in
      // Discarded and typed, as AccountStore's poll: Swift 6.3 cannot infer it otherwise.
      MainActor.assumeIsolated { _ = Task<Void, Never> { await self?.refreshAll() } }
    }
  }

  /// Every account the popover lists: the shell's alone when none was found.
  private func refreshAll() async {
    let store = AccountStore.shared
    for account in store.accounts.isEmpty ? [store.shellAccount] : store.accounts {
      await refresh(account, force: true)
    }
  }

  /// The account's status read again, unless it was read within `throttle` and `force` is
  /// off. Nil when `claude` could not be run or answered no JSON.
  @discardableResult func refresh(_ account: ClaudeAccount, force: Bool = false) async
    -> ClaudeAuthStatus?
  {
    let key = account.key
    if !force, let reading = readings[key], Date.now.timeIntervalSince(reading.at) < Self.throttle {
      return reading.status
    }
    // A forced read starts after the ask, so one begun before a login finished never
    // answers for it; the newest read started is the one kept.
    if !force, let running = inFlight[key] { return await running.value }
    let task = Task { await read(account) }
    inFlight[key] = task
    let status = await task.value
    guard inFlight[key] == task else { return status }
    inFlight[key] = nil
    if let status { readings[key] = Reading(status: status, at: .now) }
    return status
  }

  /// Runs `claude auth login` for `account` in a new tab of `terminal`, then reads the
  /// status again once it ends. A second ask while one runs does nothing.
  func signIn(_ account: ClaudeAccount, in terminal: ProjectTerminal, folder: URL) async {
    let key = account.key
    guard !signingIn.contains(key) else { return }
    guard let launch = await Self.command(for: account) else {
      failures[key] = String(localized: "Drakar can't find `claude` to sign in with.")
      return
    }
    signingIn.insert(key)
    failures[key] = nil
    let name = AccountStore.shared.profile(for: account).name
    terminal.startCommand(
      title: String(localized: "Sign In · \(name)"), executable: launch.executable,
      arguments: ClaudeAuthStatus.loginArguments, environment: launch.environment, in: folder,
      exitMessage: { code in
        switch code {
        case 0: String(localized: "Sign-in finished")
        case let code?: String(localized: "Sign-in ended with status \(code)")
        case nil: String(localized: "Sign-in stopped")
        }
      },
      finished: { [weak self] code in
        Task { @MainActor in await self?.finished(account, code: code) }
      })
  }

  private func finished(_ account: ClaudeAccount, code: Int32?) async {
    let key = account.key
    let status = await refresh(account, force: true)
    signingIn.remove(key)
    if status?.isSignedIn(at: .now) == true {
      failures[key] = nil
    } else if let code, code != 0 {
      failures[key] = String(localized: "`claude auth login` ended with status \(code).")
    } else if code == nil {
      failures[key] = String(localized: "The sign-in stopped before it finished.")
    } else {
      failures[key] = String(
        localized: "`claude auth status` still reports the account signed out.")
    }
  }

  /// The `claude` sessions run and the account's environment: the login shell's, with its
  /// `CLAUDE_CONFIG_DIR`.
  static func command(for account: ClaudeAccount) async
    -> (executable: URL, environment: [String: String])?
  {
    let preferred = ClaudeChoice.executable
    let environment = account.environment(await AgentSession.environment.value)
    guard let executable = ClaudeLocator.locate(preferred: preferred, path: environment["PATH"])
    else { return nil }
    return (executable, environment)
  }

  private static func readStatus(of account: ClaudeAccount) async -> ClaudeAuthStatus? {
    guard !AppEnvironment.isHostingTests, let launch = await command(for: account) else {
      return nil
    }
    // A signed-out account answers with status 1, and its JSON all the same (2.1.346).
    guard
      let output = try? await ProcessRunner.run(
        launch.executable, ClaudeAuthStatus.arguments, environment: launch.environment,
        readsErrors: false, timeout: .seconds(20)),
      !output.timedOut
    else { return nil }
    return ClaudeAuthStatus(output.output)
  }
}

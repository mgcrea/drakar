import DrakarKit
import Foundation
import Observation

/// The MCP servers of a session's running process, for the Connectors tab, and Reconnect
/// for any of them. The project's probe lists what a new process would connect; this one's
/// can differ, since a server that failed as it started stays failed until it is connected
/// again (docs/claude-stream-json.md, "Reconnecting an MCP server").
@Observable
final class SessionServers {
  /// The process's servers as last read; nil until a read listed them, and again once the
  /// process is gone.
  private(set) var list: [MCPServerEntry]?
  /// Servers a reconnect was sent for, until it is answered and the list read again.
  private(set) var reconnecting: Set<String> = []
  /// Server name to why its last reconnect failed, until the next one.
  private(set) var failures: [String: String] = [:]

  /// Sends a read or a reconnect to the process and waits for its answer: nil without a
  /// process to ask, or with no answer. Set by the session once it exists.
  @ObservationIgnored var ask: (AgentCommand) async -> SessionSignal? = { _ in nil }
  /// While a server is still connecting, the list is read again this often, as the probe
  /// does, at most `connectingReads` times.
  @ObservationIgnored var connectingInterval = CapabilityProbe.statusInterval
  @ObservationIgnored var connectingReads = 10
  /// Bumped with each process: an answer for the one before is dropped.
  @ObservationIgnored private var generation = 0

  /// Reads the list, again while a server is connecting. One unanswered keeps the list shown.
  func read() async {
    let generation = generation
    for attempt in 1...connectingReads {
      guard case .serversAnswered(_, let servers?)? = await ask(.readServers),
        generation == self.generation
      else { return }
      list = servers
      guard attempt < connectingReads, servers.contains(where: { $0.status == .pending })
      else { return }
      try? await Task.sleep(for: connectingInterval)
    }
  }

  /// What a reconnect came to.
  enum ReconnectResult: Equatable {
    case connected
    /// The server's own error, or that the process did not answer.
    case failed(String)
  }

  /// Nothing goes while a reconnect of the server waits. The list is read again either way:
  /// a failure is listed with the server's own error. Nil when a reconnect of it was already
  /// waiting, or the process went meanwhile.
  @discardableResult
  func reconnect(_ name: String) async -> ReconnectResult? {
    guard !reconnecting.contains(name) else { return nil }
    let generation = generation
    reconnecting.insert(name)
    failures[name] = nil
    let answer = await ask(.reconnectServer(name: name))
    guard generation == self.generation else { return nil }
    switch answer {
    case .reconnectAnswered(_, let error)?: failures[name] = error
    default: failures[name] = String(localized: "Claude Code didn't answer.")
    }
    let result: ReconnectResult = failures[name].map { .failed($0) } ?? .connected
    await read()
    guard generation == self.generation else { return nil }
    reconnecting.remove(name)
    return result
  }

  /// A read for the composer's `/mcp reconnect` menu, asked as each key is typed: none while
  /// one runs, or within `freshness` of the last.
  func readIfStale() {
    guard reading == nil else { return }
    if let lastRead, ContinuousClock.now - lastRead < freshness { return }
    let generation = generation
    reading = Task { [weak self] in
      await self?.read()
      // A read for the process before is no read of this one's.
      guard let self, generation == self.generation else { return }
      reading = nil
      // An unanswered read is asked again with the next key.
      if list != nil { lastRead = .now }
    }
  }

  @ObservationIgnored var freshness = Duration.seconds(5)
  @ObservationIgnored private var reading: Task<Void, Never>?
  @ObservationIgnored private var lastRead: ContinuousClock.Instant?

  /// The process went: its list and what was asked of it with it.
  func processEnded() {
    generation += 1
    reading = nil
    lastRead = nil
    list = nil
    reconnecting = []
    failures = [:]
  }
}

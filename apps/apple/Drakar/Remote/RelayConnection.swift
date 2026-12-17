import AppKit
import DrakarRemote
import Foundation
import Network

/// How `RemoteLink` reaches the relay: the real socket, or a test's stand-in.
@MainActor protocol RelayTransport: AnyObject {
  var onFrame: ((Frame) -> Void)? { get set }
  var onStatus: ((RelayStatus) -> Void)? { get set }
  func start()
  func stop()
  /// False when it could not even be handed to the socket: no connection, or too big.
  @discardableResult func send(_ frame: Frame) -> Bool
}

enum RelayStatus: Equatable, Sendable {
  case connecting
  case connected
  /// Lost or refused; the next try in `retryIn`.
  case waiting(reason: String, retryIn: Duration)
}

/// Drakar's one connection to its relay (spec §5.2, §9), and the only network code outside
/// the CLI version check: one WebSocket, to the host Settings › iPhone names, made only while
/// a phone is paired or being paired. `scripts/audit-network.sh` holds it to that.
@MainActor final class RelayConnection: RelayTransport {
  var onFrame: ((Frame) -> Void)?
  var onStatus: ((RelayStatus) -> Void)?

  /// Nil for a host no URL can be made of: the connection then says so and never opens.
  private let request: URLRequest?
  private let session = URLSession(configuration: .ephemeral)
  private var task: URLSessionWebSocketTask?
  /// Each connection's number: what a callback from an older one is told apart by.
  private var generation = 0
  private var backoff = Duration.seconds(1)
  private var retry: Task<Void, Never>?
  private var pings: Task<Void, Never>?
  private let path = NWPathMonitor()
  private var wake: NSObjectProtocol?
  private var running = false
  /// Whether the socket answered its first ping: a connection still opening has its own
  /// timeout, and is not pinged on a wake.
  private var isOpen = false

  static let maximumBackoff = Duration.seconds(60)
  static let pingInterval = Duration.seconds(30)
  /// How long a ping may go unanswered before the socket counts as lost: the one sent on a
  /// wake or a network change, when a dead socket is likely, and the one sent every
  /// `pingInterval`, which may wait behind a page still going up a slow link.
  static let wakePingDeadline = Duration.seconds(5)
  static let pingDeadline = Duration.seconds(15)
  /// How long the first ping, the connection's proof, may take with the socket's opening.
  static let openDeadline = Duration.seconds(30)

  init(host: String, macID: RemoteID, token: String) {
    guard let url = URL(string: "wss://\(host)/v1/mac/\(macID)") else {
      request = nil
      return
    }
    var request = URLRequest(url: url)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.timeoutInterval = 20
    self.request = request
  }

  func start() {
    guard !running else { return }
    running = true
    path.pathUpdateHandler = { [weak self] _ in
      Task { @MainActor in self?.retryNow() }
    }
    path.start(queue: .main)
    wake = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.retryNow() }
    }
    connect()
  }

  func stop() {
    running = false
    generation += 1
    retry?.cancel()
    pings?.cancel()
    task?.cancel(with: .goingAway, reason: nil)
    task = nil
    path.cancel()
    if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
    wake = nil
  }

  @discardableResult func send(_ frame: Frame) -> Bool {
    guard let task, let data = try? frame.encoded() else { return false }
    let generation = generation
    task.send(.data(data)) { [weak self] error in
      guard let error else { return }
      Task { @MainActor in self?.lost(generation, error.localizedDescription) }
    }
    return true
  }

  private func connect() {
    generation += 1
    let generation = generation
    guard let request else {
      onStatus?(
        .waiting(
          reason: String(localized: "The relay's address in Settings › iPhone isn't valid."),
          retryIn: Self.maximumBackoff))
      return
    }
    onStatus?(.connecting)
    isOpen = false
    let task = session.webSocketTask(with: request)
    task.maximumMessageSize = Frame.maximumSize
    self.task = task
    task.resume()
    // The first ping's answer is the connection's proof.
    let deadline = Task<Void, Never> { [weak self] in
      try? await Task.sleep(for: Self.openDeadline)
      guard !Task.isCancelled else { return }
      self?.lost(generation, String(localized: "The relay stopped answering."))
    }
    task.sendPing { [weak self] error in
      Task { @MainActor in
        deadline.cancel()
        guard let self, generation == self.generation else { return }
        if let error { return self.lost(generation, error.localizedDescription) }
        self.backoff = .seconds(1)
        self.isOpen = true
        self.onStatus?(.connected)
        self.receive(generation)
        self.keepAlive(generation)
      }
    }
  }

  private func receive(_ generation: Int) {
    task?.receive { [weak self] result in
      Task { @MainActor in
        guard let self, generation == self.generation else { return }
        switch result {
        case .success(.data(let data)):
          if let frame = try? Frame(decoding: data) { self.onFrame?(frame) }
        case .success:
          break
        case .failure(let error):
          return self.lost(generation, error.localizedDescription)
        }
        self.receive(generation)
      }
    }
  }

  private func keepAlive(_ generation: Int) {
    pings?.cancel()
    pings = Task<Void, Never> { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: Self.pingInterval)
        guard let self, generation == self.generation else { return }
        self.ping(generation, within: Self.pingDeadline)
      }
    }
  }

  /// Pings the socket; no answer within `limit` counts as an error. A socket that died
  /// quietly, as after a sleep or a network change, may not fail for minutes otherwise.
  private func ping(_ generation: Int, within limit: Duration) {
    guard let task else { return }
    let deadline = Task<Void, Never> { [weak self] in
      try? await Task.sleep(for: limit)
      guard !Task.isCancelled else { return }
      self?.lost(generation, String(localized: "The relay stopped answering."))
    }
    task.sendPing { [weak self] error in
      Task { @MainActor in
        deadline.cancel()
        if let error { self?.lost(generation, error.localizedDescription) }
      }
    }
  }

  private func lost(_ generation: Int, _ reason: String) {
    guard running, generation == self.generation else { return }
    self.generation += 1
    pings?.cancel()
    task?.cancel(with: .goingAway, reason: nil)
    task = nil
    let delay = backoff
    backoff = min(backoff * 2, Self.maximumBackoff)
    onStatus?(.waiting(reason: reason, retryIn: delay))
    retry?.cancel()
    retry = Task<Void, Never> { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      self?.connect()
    }
  }

  /// A wake or a new network path: try at once rather than wait out the backoff, and check
  /// a connection that looks up.
  private func retryNow() {
    guard running else { return }
    if task == nil {
      retry?.cancel()
      backoff = .seconds(1)
      connect()
    } else if isOpen {
      ping(generation, within: Self.wakePingDeadline)
    }
  }
}

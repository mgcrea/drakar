import CryptoKit
import DrakarRemote
import Foundation
import Network
import UIKit
import os

/// The phone's end of the relay (spec §4, §6): one WebSocket to the Mac's Durable Object, an
/// end to end channel inside it, opened by the Mac's hello. Reconnects by itself, with a
/// backoff, and at once when the app comes back to the front.
@MainActor final class RelayMacConnection: MacConnection {
  private(set) var status = ConnectionStatus.connecting {
    didSet { if status != oldValue { onStatus?(status) } }
  }
  var macName: String { pairing.macName }
  var macMinor: Int { handshake?.peer?.minor ?? 0 }
  var onStatus: ((ConnectionStatus) -> Void)?
  var onEvent: ((Event) -> Void)?

  private let pairing: PhonePairing
  private let session = URLSession(configuration: .ephemeral)
  private var task: URLSessionWebSocketTask?
  private var channel: Channel?
  private var handshake: Handshake?
  private var generation = 0
  private var backoff = Duration.seconds(1)
  private var loops: [Task<Void, Never>] = []
  private var pending: [UInt32: CheckedContinuation<ResponseResult, Error>] = [:]
  private var nextID: UInt32 = 1
  private var running = false
  private var foreground: NSObjectProtocol?
  private let path = NWPathMonitor()
  /// The network it last named, nil when there was none; unknown until its first word, which
  /// only says where things stand.
  private var network: String??
  /// The APNs token and environment the relay is told on each connection.
  private var registration: (token: String, environment: String)?
  /// Whether this connection's socket has heard from the relay: it is up.
  private var socketUp = false
  /// Restarts a handshake the Mac's hello never opened.
  private var handshakeDeadline: Task<Void, Never>?
  private static let log = Logger(subsystem: "io.mgcrea.Drakar.mobile", category: "Relay")

  init(pairing: PhonePairing) {
    self.pairing = pairing
  }

  func start() {
    guard !running else { return }
    running = true
    foreground = NotificationCenter.default.addObserver(
      forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { _ = Task { await self?.wake() } }
    }
    // Back from Airplane Mode or a tunnel, or from Wi-Fi to cellular: the backoff may have a
    // minute to go, and a socket on the old network says nothing.
    path.pathUpdateHandler = { [weak self] path in
      // The gateway too: two Wi-Fi networks have the same interface.
      let network =
        path.status == .satisfied
        ? (path.availableInterfaces.map(\.name) + path.gateways.map(\.debugDescription))
          .joined(separator: " ") : nil
      Task { @MainActor in await self?.pathMoved(to: network) }
    }
    path.start(queue: .main)
    connect()
  }

  /// Back from the background, or answering from a notification: a connection that says
  /// open is pinged, since its socket may have died while the app was suspended, and
  /// replaced if it does not answer in 3 s. With none up, tries at once. Not while one is
  /// connecting, which a second would replace, crossing their hellos.
  func wake() async {
    guard running else { return }
    if let task, status == .open {
      guard !(await Self.answers(task, within: .seconds(3))), self.task === task, running
      else { return }
      Self.log.notice("the socket did not answer a ping: reconnecting")
    } else if task != nil, status == .connecting {
      return
    }
    backoff = .seconds(1)
    connect()
  }

  /// The path is told again for details too: only another network, or one again, counts. A
  /// connection on its way over the network before is replaced, which `wake` leaves alone.
  private func pathMoved(to network: String?) async {
    let before = self.network
    self.network = .some(network)
    guard running, let before, before != network, network != nil else { return }
    if task != nil, status == .connecting {
      backoff = .seconds(1)
      connect()
    } else {
      await wake()
    }
  }

  /// Whether `task` answers a ping within `limit`.
  private static func answers(_ task: URLSessionWebSocketTask, within limit: Duration) async
    -> Bool
  {
    let once = Once()
    return await withCheckedContinuation { continuation in
      once.continuation = continuation
      task.sendPing { error in Task { @MainActor in once.resume(error == nil) } }
      Task { @MainActor in
        try? await Task.sleep(for: limit)
        once.resume(false)
      }
    }
  }

  /// A continuation resumed by the first of two racers.
  @MainActor private final class Once {
    var continuation: CheckedContinuation<Bool, Never>?
    func resume(_ value: Bool) {
      continuation?.resume(returning: value)
      continuation = nil
    }
  }

  func stop() {
    running = false
    disconnect(failing: ConnectionError(String(localized: "Disconnected.")))
    if let foreground { NotificationCenter.default.removeObserver(foreground) }
    path.cancel()
  }

  func request(_ body: RequestBody, writeID: String?, timeout: Duration?) async throws
    -> ResponseResult
  {
    guard status == .open else { throw ConnectionError(Self.sentence(for: status)) }
    let id = nextID
    nextID &+= 1
    return try await withCheckedThrowingContinuation { continuation in
      pending[id] = continuation
      send(.request(Request(id: id, body: body, writeID: writeID)))
      // A start opens a window and waits for the agent's id, up to 30 s on the Mac, longer
      // on the runner: given time, so a second tap does not start it twice.
      let wait: Duration =
        if let timeout { timeout } else if case .start = body { .seconds(75) } else { .seconds(20) }
      Task<Void, Never> { [weak self] in
        try? await Task.sleep(for: wait)
        self?.pending.removeValue(forKey: id)?.resume(
          throwing: ConnectionError(String(localized: "The Mac didn't answer in time.")))
      }
    }
  }

  func register(apnsToken: String, environment: String) {
    registration = (apnsToken, environment)
    if socketUp { sendRegistration() }
  }

  /// On the device's own socket, not the channel: the relay takes it while the Mac is
  /// offline too, and needs no handshake.
  private func sendRegistration() {
    guard let registration, let task,
      let body = try? JSONEncoder().encode(
        Control.register(apnsToken: registration.token, environment: registration.environment)),
      let frame = try? Frame(kind: .control, peer: .mac, body: body).encoded()
    else { return }
    task.send(.data(frame)) { _ in }
  }

  static func sentence(for status: ConnectionStatus) -> String {
    switch status {
    case .connecting: String(localized: "Connecting to your Mac…")
    case .open: ""
    case .macOffline: String(localized: "Your Mac is offline.")
    case .relayUnreachable: String(localized: "Can't reach the relay.")
    case .unpaired(let reason): reason
    }
  }

  // MARK: - The socket

  private func connect() {
    disconnect(failing: ConnectionError(String(localized: "Reconnecting.")))
    guard running else { return }
    generation += 1
    let generation = generation
    guard
      let url = URL(
        string: "wss://\(pairing.relayHost)/v1/device/\(pairing.macID)/\(pairing.deviceID)")
    else {
      status = .unpaired(String(localized: "This phone's pairing is damaged. Pair it again."))
      return
    }
    var request = URLRequest(url: url)
    request.setValue("Bearer \(pairing.deviceToken)", forHTTPHeaderField: "Authorization")
    request.timeoutInterval = 20
    let task = session.webSocketTask(with: request)
    task.maximumMessageSize = Frame.maximumSize
    self.task = task
    socketUp = false
    resetChannel()
    status = .connecting
    // The relay tells a phone nothing when its Mac is online: the Mac's hello is the next
    // word, and one lost on the way must not leave this connecting. Past the socket's own
    // 20 s to open.
    armHandshakeDeadline(after: .seconds(35))
    task.resume()
    loops.append(
      Task<Void, Never> { [weak self] in
        while !Task.isCancelled {
          do {
            guard let message = try await self?.task?.receive() else { return }
            guard let self, generation == self.generation else { return }
            if case .data(let data) = message { self.received(data) }
          } catch {
            // Cancelled by `disconnect`, which goes on without this socket.
            guard !Task.isCancelled else { return }
            self?.lost(generation, error)
            return
          }
        }
      })
    // A socket that died without closing (Wi-Fi to cellular, a NAT forgetting it) says
    // nothing: one that does not answer a ping is lost.
    loops.append(
      Task<Void, Never> { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(25))
          guard let task = self?.task, generation == self?.generation else { return }
          guard !(await Self.answers(task, within: .seconds(10))) else { continue }
          guard let self, !Task.isCancelled, self.task === task else { return }
          Self.log.notice("the socket did not answer a ping: reconnecting")
          self.lost(generation, ConnectionError(String(localized: "The relay stopped answering.")))
          return
        }
      })
  }

  private func disconnect(failing error: Error) {
    for loop in loops { loop.cancel() }
    loops = []
    cancelHandshakeDeadline()
    task?.cancel(with: .goingAway, reason: nil)
    task = nil
    failPending(error)
  }

  /// Answers every request on its way with `error`: the channel they went on is gone.
  private func failPending(_ error: Error) {
    for continuation in pending.values { continuation.resume(throwing: error) }
    pending = [:]
  }

  private func lost(_ generation: Int, _ error: Error) {
    guard running, generation == self.generation else { return }
    let code = (task?.response as? HTTPURLResponse)?.statusCode
    if code == 401 || task?.closeCode.rawValue == 4001 {
      status = .unpaired(String(localized: "Your Mac no longer knows this phone. Pair it again."))
      disconnect(failing: error)
      return
    }
    if case .macOffline = status {
    } else {
      status = .relayUnreachable(error.localizedDescription)
    }
    let delay = backoff
    backoff = min(backoff * 2, .seconds(60))
    disconnect(failing: error)
    loops.append(
      Task<Void, Never> { [weak self] in
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled else { return }
        self?.connect()
      })
  }

  /// A new connection soon, for a channel that failed.
  private func restart() {
    let generation = generation
    // Backs off as a lost connection does: a frame that keeps failing cannot spin.
    let delay = backoff
    backoff = min(backoff * 2, .seconds(60))
    disconnect(failing: ConnectionError(String(localized: "Reconnecting.")))
    // No socket until the next: a request now is refused at once, not left to time out.
    status = .connecting
    loops.append(
      Task<Void, Never> { [weak self] in
        try? await Task.sleep(for: delay)
        guard let self, !Task.isCancelled, generation == self.generation else { return }
        self.connect()
      })
  }

  /// A fresh channel and handshake: on each connection, and when the Mac's socket opens again.
  private func resetChannel() {
    guard let key = pairing.privateKey, let macKey = pairing.macKey else {
      status = .unpaired(String(localized: "This phone's pairing is damaged. Pair it again."))
      return
    }
    channel = try? Channel.device(
      key, deviceID: pairing.deviceID, macID: pairing.macID, macPublicKey: macKey)
    handshake = Handshake(role: .device, hello: Hello(appVersion: Self.appVersion))
  }

  /// Restarts the connection if the channel is not open in `limit`: a hello lost on the way
  /// would leave it connecting for ever, and `wake` leaves a connecting one alone.
  private func armHandshakeDeadline(after limit: Duration = .seconds(15)) {
    cancelHandshakeDeadline()
    let generation = generation
    handshakeDeadline = Task<Void, Never> { [weak self] in
      try? await Task.sleep(for: limit)
      guard let self, !Task.isCancelled, self.running, generation == self.generation,
        self.status == .connecting
      else { return }
      Self.log.notice("the handshake did not open in time: reconnecting")
      self.restart()
    }
  }

  private func cancelHandshakeDeadline() {
    handshakeDeadline?.cancel()
    handshakeDeadline = nil
  }

  private func received(_ data: Data) {
    guard let frame = try? Frame(decoding: data) else { return }
    // The relay says whether the Mac is online as each socket opens: from then, it is up.
    if !socketUp {
      socketUp = true
      sendRegistration()
    }
    switch frame.kind {
    case .control:
      switch try? JSONDecoder().decode(Control.self, from: frame.body) {
      case .online(let peer) where peer == .mac:
        // The Mac's socket was replaced: nothing sent on the old channel will be answered.
        failPending(ConnectionError(String(localized: "Reconnecting.")))
        resetChannel()
        status = .connecting
        armHandshakeDeadline()
      case .offline(_, let since):
        cancelHandshakeDeadline()
        status = .macOffline(since: since)
        failPending(ConnectionError(String(localized: "Your Mac is offline.")))
      default:
        break
      }
    case .data:
      guard var channel, var handshake else { return }
      do {
        let message = try channel.open(frame.body)
        let wasOpen = handshake.isOpen
        let (replies, deliver) = try handshake.accept(message)
        self.channel = channel
        self.handshake = handshake
        for reply in replies { send(reply) }
        if !wasOpen, handshake.isOpen {
          cancelHandshakeDeadline()
          backoff = .seconds(1)
          status = .open
        }
        if deliver { handle(message) }
      } catch let failure as Handshake.Failure {
        Self.log.notice("handshake failed")
        if case .incompatible(let sentence) = failure {
          status = .unpaired(sentence)
          return disconnect(failing: failure)
        }
        restart()
      } catch {
        // A hello from a connection this one replaced, or worse: a new socket brings a
        // fresh hello.
        Self.log.notice("a frame did not open")
        restart()
      }
    case .notify:
      break
    }
  }

  private func handle(_ message: Message) {
    switch message {
    case .response(let response):
      pending.removeValue(forKey: response.id)?.resume(returning: response.result)
    case .event(let event):
      onEvent?(event)
    case .goodbye(let reason):
      status = .unpaired(reason)
    default:
      break
    }
  }

  private func send(_ message: Message) {
    guard var channel, let task else { return }
    do {
      let sealed = try channel.seal(message)
      self.channel = channel
      let frame = try Frame(kind: .data, peer: .mac, body: sealed).encoded()
      task.send(.data(frame)) { _ in }
    } catch {
      Self.log.notice("a message did not seal")
    }
  }

  static var appVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
  }

  // MARK: - Pairing

  /// Claims the Mac's code at the relay, says who this phone is under the pair key, and
  /// waits for the Mac's acceptance. Returns what to keep.
  static func pair(with code: PairingCode, name: String) async throws -> PhonePairing {
    let deviceID = RemoteID.random()
    let key = StaticPrivateKey()
    let token = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64URL
    // `PairingCode` only holds a host a URL can be made of.
    guard let url = URL(string: "wss://\(code.relayHost)/v1/claim/\(code.macID)/\(deviceID)")
    else { throw ConnectionError(String(localized: "That isn't a Drakar pairing code.")) }
    var request = URLRequest(url: url)
    request.setValue("Bearer \(code.claimToken.base64URL)", forHTTPHeaderField: "Authorization")
    request.setValue(token, forHTTPHeaderField: "X-Drakar-Device-Token")
    request.timeoutInterval = 20
    let session = URLSession(configuration: .ephemeral)
    let task = session.webSocketTask(with: request)
    task.resume()
    defer { task.cancel(with: .normalClosure, reason: nil) }
    return try await withTaskCancellationHandler {
      try await claim(on: task, code: code, name: name, deviceID: deviceID, key: key, token: token)
    } onCancel: {
      task.cancel(with: .goingAway, reason: nil)
    }
  }

  private static func claim(
    on task: URLSessionWebSocketTask, code: PairingCode, name: String, deviceID: RemoteID,
    key: StaticPrivateKey, token: String
  ) async throws -> PhonePairing {
    let sealed = try PairingSeal.seal(
      PairRequest(deviceID: deviceID, devicePublicKey: key.publicKey, name: name),
      with: code.pairKey, mac: code.macID, device: deviceID)
    do {
      try await task.send(.data(try Frame(kind: .data, peer: .mac, body: sealed).encoded()))
    } catch {
      switch (task.response as? HTTPURLResponse)?.statusCode {
      case 401:
        throw ConnectionError(
          String(localized: "This code was used or has expired. Show a new one on your Mac."))
      case 403:
        throw ConnectionError(
          String(
            localized:
              "That Mac has as many phones paired as it can. Revoke one in its Settings › iPhone."))
      default:
        break
      }
      throw ConnectionError(
        String(localized: "Can't reach the relay: \(error.localizedDescription)"))
    }
    let accepted = try await acceptance(on: task, code: code, deviceID: deviceID)
    return PhonePairing(
      relayHost: code.relayHost, macID: code.macID,
      macPublicKey: code.macPublicKey.rawRepresentation, macName: accepted.macName,
      deviceID: deviceID, deviceToken: token, deviceKey: key.rawRepresentation)
  }

  /// The Mac's acceptance of this phone's request, awaited for `limit`. A relay that says the
  /// Mac is away ends it at once: a Mac that comes back forgets the claim.
  static func acceptance(
    on socket: some PairingSocket, code: PairingCode, deviceID: RemoteID,
    within limit: Duration = .seconds(30)
  ) async throws -> PairAccepted {
    let silent = ConnectionError(String(localized: "Your Mac didn't answer. Is Drakar open on it?"))
    return try await withThrowingTaskGroup(of: PairAccepted.self) { group in
      group.addTask {
        // `receive` does not end with its task: only the socket's end frees it, and the group
        // waits for every child, the timeout's error in hand.
        try await withTaskCancellationHandler {
          while true {
            guard case .data(let data) = try await socket.receive(),
              let frame = try? Frame(decoding: data)
            else { continue }
            if frame.kind == .control,
              case .offline? = try? JSONDecoder().decode(Control.self, from: frame.body)
            {
              throw silent
            }
            guard frame.kind == .data,
              let accepted = try? PairingSeal.open(
                PairAccepted.self, from: frame.body, with: code.pairKey, mac: code.macID,
                device: deviceID)
            else { continue }
            return accepted
          }
        } onCancel: {
          socket.end()
        }
      }
      group.addTask {
        try await Task.sleep(for: limit)
        throw silent
      }
      let first = try await group.next()!
      group.cancelAll()
      return first
    }
  }
}

/// What a pairing listens on: the relay's socket, or a test's.
nonisolated protocol PairingSocket: Sendable {
  func receive() async throws -> URLSessionWebSocketTask.Message
  func end()
}

extension URLSessionWebSocketTask: PairingSocket {
  nonisolated func end() { cancel(with: .goingAway, reason: nil) }
}

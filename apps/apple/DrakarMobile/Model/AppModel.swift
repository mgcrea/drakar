import DrakarRemote
import Foundation
import Observation
import UIKit

/// What the app shows, fed by a `MacConnection`: the Inbox, the sessions, the transcripts
/// followed, and where the connection stands.
@MainActor @Observable final class AppModel {
  /// One session's transcript as far as it was sent.
  struct Transcript: Equatable {
    var list = ItemList()
    var error: String?
    var loaded = false

    var items: [Item] { list.items }
    var hasEarlier: Bool { list.hasEarlier }
    var isRunning: Bool { list.isRunning }
  }

  private(set) var pairing: PhonePairing?
  private(set) var isDemo = false
  private(set) var status = ConnectionStatus.connecting
  private(set) var sessions: [WireSession] = []
  private(set) var attention: [WireAttention] = []
  private(set) var licenceRefusal: String?
  private(set) var transcripts: [String: Transcript] = [:]
  private(set) var pairingError: String?
  /// A pairing link from outside, waiting for the person to accept it.
  private(set) var offeredPairing: PairingCode?
  private(set) var isPairing = false
  /// When the last list came: what "offline since" falls back to.
  private(set) var updated: Date?

  /// The writes on their way, by what sent them (an Inbox item, a composer), so a second tap
  /// sends nothing and the row shows a spinner.
  private(set) var inFlight: Set<String> = []
  /// The Mac's last refusal for each of them, kept until the next try.
  private(set) var refusals: [String: String] = [:]

  /// Where the app shows: its tab, and each navigation stack's sessions.
  enum Tab: Hashable { case inbox, sessions, settings }
  var tab = Tab.inbox
  var inboxPath: [String] = []
  var sessionsPath: [String] = []
  /// A session a notification's tap asked for, until a list says whether it still runs.
  @ObservationIgnored private var routed: String?

  @ObservationIgnored private var connection: MacConnection?
  @ObservationIgnored private var followed: Set<String> = []

  var macName: String { connection?.macName ?? pairing?.macName ?? "" }
  var hasMac: Bool { pairing != nil || isDemo }

  init(demo: Bool = ProcessInfo.processInfo.arguments.contains("-DemoMode")) {
    if demo {
      startDemo()
    } else if let pairing = PairingStore.load() {
      self.pairing = pairing
      use(RelayMacConnection(pairing: pairing))
    }
  }

  /// Back in the front: notifications may have been turned on in iOS Settings meanwhile.
  func becameActive() { enableNotifications() }

  /// Paired with a real Mac: asks for notifications once, registers whenever the app comes
  /// to the front (the token can change; notifications turned on in iOS Settings need it),
  /// and tells the relay the token on each connection. The sample never asks.
  private func enableNotifications() {
    guard !isDemo, pairing != nil else { return }
    let notifications = Notifications.shared
    notifications.onToken = { [weak self] token in self?.register(token) }
    Task { await notifications.enable() }
  }

  private func register(_ token: String) {
    guard !isDemo, pairing != nil else { return }
    connection?.register(apnsToken: token, environment: PushRegistration.current)
  }

  // MARK: - Pairing

  /// A `drakar://pair` link opened from outside the app: shown for the person to accept.
  func offer(_ url: URL) {
    guard let code = PairingCode(url: url) else {
      pairingError = String(localized: "That isn't a Drakar pairing code.")
      return
    }
    offeredPairing = code
  }

  func acceptOffer() {
    guard let code = offeredPairing else { return }
    offeredPairing = nil
    Task { await pair(with: code) }
  }

  func declineOffer() { offeredPairing = nil }

  /// A code the person scanned in the app: theirs to pair with.
  func pair(with url: URL) async {
    guard let code = PairingCode(url: url) else {
      pairingError = String(localized: "That isn't a Drakar pairing code.")
      return
    }
    await pair(with: code)
  }

  private func pair(with code: PairingCode) async {
    isPairing = true
    pairingError = nil
    defer { isPairing = false }
    do {
      let pairing = try await RelayMacConnection.pair(with: code, name: UIDevice.current.name)
      try PairingStore.save(pairing)
      stopDemo()
      self.pairing = pairing
      use(RelayMacConnection(pairing: pairing))
      enableNotifications()
    } catch {
      pairingError = error.localizedDescription
    }
  }

  func unpair() async {
    if !isDemo { _ = try? await connection?.request(.unpair) }
    connection?.stop()
    connection = nil
    PairingStore.forget()
    if pairing != nil { Notifications.shared.forget() }
    pairing = nil
    isDemo = false
    clear()
  }

  func startDemo() {
    isDemo = true
    use(DemoMacConnection())
  }

  func stopDemo() {
    guard isDemo else { return }
    isDemo = false
    connection?.stop()
    connection = nil
    clear()
  }

  private func clear() {
    sessions = []
    attention = []
    transcripts = [:]
    followed = []
    status = .connecting
    inboxPath = []
    sessionsPath = []
  }

  // MARK: - The connection

  private func use(_ connection: MacConnection) {
    self.connection?.stop()
    self.connection = connection
    connection.onStatus = { [weak self] status in self?.statusChanged(status) }
    connection.onEvent = { [weak self] event in self?.received(event) }
    connection.start()
    if let token = Notifications.shared.token { register(token) }
    statusChanged(connection.status)
  }

  private func statusChanged(_ status: ConnectionStatus) {
    self.status = status
    guard status == .open else { return }
    Task<Void, Never> {
      await refresh()
      for id in followed { await follow(id) }
    }
  }

  func refresh() async {
    guard let connection else { return }
    if case .sessions(let rows)? = try? await connection.request(.sessions(includeEnded: false)) {
      sessionsChanged(rows)
    }
    if case .attention(let items)? = try? await connection.request(.attention) {
      attentionChanged(items)
    }
  }

  private func received(_ event: Event) {
    switch event {
    case .sessionsChanged(let rows):
      sessionsChanged(rows)
    case .attentionChanged(let items):
      attentionChanged(items)
    case .items(let id, let upserted, let removed, let running):
      transcripts[id]?.list.apply(upserted: upserted, removed: removed, isRunning: running)
    case .licence(let refusal):
      licenceRefusal = refusal
    case .unknown:
      break
    }
  }

  private func sessionsChanged(_ rows: [WireSession]) {
    sessions = rows
    updated = .now
    openRouted()
  }

  /// The phone's notifications follow the Inbox: what was answered or dropped leaves.
  private func attentionChanged(_ items: [WireAttention]) {
    attention = items
    if !isDemo, pairing != nil { Notifications.shared.inboxMoved(items) }
  }

  // MARK: - Routing

  /// A notification tapped: its session, over the Inbox, or the Inbox alone once the list
  /// shows the session gone. Until the Mac answers with a list, the Inbox.
  func open(sessionID: String?) {
    tab = .inbox
    inboxPath = []
    routed = sessionID
    if updated != nil { openRouted() }
  }

  private func openRouted() {
    guard let id = routed else { return }
    routed = nil
    if sessions.contains(where: { $0.id == id }) { inboxPath = [id] }
  }

  // MARK: - Transcripts

  func follow(_ id: String) async {
    followed.insert(id)
    guard let connection else { return }
    do {
      switch try await connection.request(.follow(sessionID: id, last: 60)) {
      case .page(let page):
        transcripts[id] = Transcript(list: ItemList(page: page), loaded: true)
      case .refused(let sentence):
        transcripts[id] = Transcript(error: sentence, loaded: true)
      default:
        break
      }
    } catch {
      var transcript = transcripts[id] ?? Transcript()
      transcript.error = error.localizedDescription
      transcript.loaded = true
      transcripts[id] = transcript
    }
  }

  func unfollow(_ id: String) {
    followed.remove(id)
    Task<Void, Never> { _ = try? await connection?.request(.unfollow(sessionID: id)) }
  }

  func loadEarlier(_ id: String) async {
    guard let connection, let first = transcripts[id]?.items.first else { return }
    guard
      case .page(let page)? = try? await connection.request(
        .earlier(sessionID: id, before: first.id, count: 60))
    else { return }
    transcripts[id]?.list.prepend(page)
  }

  // MARK: - Writes

  /// Why the phone can't write now, in the sentence it shows; nil when it can.
  var writeRefusal: String? {
    switch status {
    case .open:
      guard let connection, connection.macMinor >= 1 else {
        return String(localized: "Update Drakar on your Mac to answer from here.")
      }
      return nil
    case .macOffline:
      return String(localized: "Your Mac is offline.")
    case .connecting:
      return String(localized: "Connecting to your Mac…")
    case .relayUnreachable:
      return String(localized: "Can't reach the relay.")
    case .unpaired(let reason):
      return reason
    }
  }

  /// Why work can't be sent now: the phone's reason, else the Mac's licence sentence.
  var workRefusal: String? { writeRefusal ?? licenceRefusal }

  /// The attention items for one session, answerable first.
  func attention(for sessionID: String) -> [WireAttention] {
    attention.filter { $0.session.id == sessionID }
  }

  /// Sends a write once for `key`; its answer, or nil with the refusal kept under `key`.
  @discardableResult
  func perform(_ body: RequestBody, key: String) async -> ResponseResult? {
    guard !inFlight.contains(key) else { return nil }
    if let refusal = writeRefusal {
      refusals[key] = refusal
      return nil
    }
    guard let connection else { return nil }
    inFlight.insert(key)
    refusals[key] = nil
    defer { inFlight.remove(key) }
    do {
      let result = try await connection.request(body)
      if case .refused(let sentence) = result {
        refusals[key] = sentence
        return nil
      }
      return result
    } catch {
      refusals[key] = error.localizedDescription
      return nil
    }
  }

  func clearRefusal(_ key: String) { refusals[key] = nil }

  /// An answer from a notification's button, by `deadline`: nil once the Mac took it, else
  /// the sentence to tell the person. Wakes the connection and waits for it, but gives up at
  /// once on a Mac offline or a phone unpaired: neither comes back in seconds.
  func answer(_ body: RequestBody, by deadline: ContinuousClock.Instant) async -> String? {
    let notSent = String(localized: "Not sent: open Drakar to answer.")
    guard !isDemo, let connection else { return notSent }
    await connection.wake()
    while status != .open {
      switch status {
      case .macOffline, .unpaired: return notSent
      default: break
      }
      guard ContinuousClock.now < deadline else { return notSent }
      try? await Task.sleep(for: .milliseconds(100))
    }
    if let refusal = writeRefusal { return refusal }
    let left = deadline - ContinuousClock.now
    guard left > .seconds(1) else { return notSent }
    do {
      if case .refused(let sentence) = try await connection.request(body, timeout: left) {
        return sentence
      }
      return nil
    } catch {
      return notSent
    }
  }

  /// The folders a session can start in, and the runner.
  func projects() async -> ([WireProject], WireRunner?) {
    guard case .projects(let projects, let runner)? = try? await connection?.request(.projects)
    else { return ([], nil) }
    return (projects, runner)
  }

  /// An Inbox item's key: its request, or its session's ask.
  static func key(of item: WireAttention) -> String {
    "\(item.session.id)/\(item.requestID ?? item.kind.rawValue)"
  }
}

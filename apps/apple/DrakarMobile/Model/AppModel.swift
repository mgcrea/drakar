import DrakarRemote
import Foundation
import Observation
import UIKit

/// What the app shows, fed by a `MacConnection`: the Inbox, the sessions, the transcripts
/// followed, and where the connection stands.
@MainActor @Observable final class AppModel {
  /// One session's transcript as far as it was sent.
  struct Transcript: Equatable {
    var items: [Item] = []
    var hasEarlier = false
    var isRunning = false
    var error: String?
    var loaded = false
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
    } catch {
      pairingError = error.localizedDescription
    }
  }

  func unpair() async {
    if !isDemo { _ = try? await connection?.request(.unpair) }
    connection?.stop()
    connection = nil
    PairingStore.forget()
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
  }

  // MARK: - The connection

  private func use(_ connection: MacConnection) {
    self.connection?.stop()
    self.connection = connection
    connection.onStatus = { [weak self] status in self?.statusChanged(status) }
    connection.onEvent = { [weak self] event in self?.received(event) }
    connection.start()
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
      sessions = rows
      updated = .now
    }
    if case .attention(let items)? = try? await connection.request(.attention) {
      attention = items
    }
  }

  private func received(_ event: Event) {
    switch event {
    case .sessionsChanged(let rows):
      sessions = rows
      updated = .now
    case .attentionChanged(let items):
      attention = items
    case .items(let id, let upserted, let removed, let running):
      guard var transcript = transcripts[id] else { return }
      transcript.items.removeAll { removed.contains($0.id) }
      for item in upserted {
        if let index = transcript.items.firstIndex(where: { $0.id == item.id }) {
          transcript.items[index] = item
        } else {
          transcript.items.append(item)
        }
      }
      transcript.isRunning = running
      transcripts[id] = transcript
    case .licence(let refusal):
      licenceRefusal = refusal
    case .unknown:
      break
    }
  }

  // MARK: - Transcripts

  func follow(_ id: String) async {
    followed.insert(id)
    guard let connection else { return }
    do {
      switch try await connection.request(.follow(sessionID: id, last: 60)) {
      case .page(let page):
        transcripts[id] = Transcript(
          items: page.items, hasEarlier: page.hasEarlier, isRunning: page.isRunning, loaded: true)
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
    transcripts[id]?.items.insert(contentsOf: page.items, at: 0)
    transcripts[id]?.hasEarlier = page.hasEarlier
  }
}

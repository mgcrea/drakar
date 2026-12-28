import CryptoKit
import DrakarKit
import DrakarMCP
import DrakarRemote
import Foundation
import SupportKit
import os

/// Drakar for iPhone on the Mac (spec §5.2): pairs phones through the relay, keeps one end
/// to end channel per phone, and answers what they ask from the same `SessionSource` the MCP
/// server reads, so the phone sees what an agent sees. Phase 1 reads only.
@MainActor @Observable final class RemoteLink {
  static let shared = RemoteLink(source: SessionMCPSource())

  enum Status: Equatable {
    /// No phone is paired and none is being paired: no connection at all.
    case off
    case connecting
    case connected
    case waiting(String)
  }

  /// A pairing shown as a QR code until it is used or `expires`.
  struct Pairing: Equatable {
    var code: PairingCode
    var expires: Date
  }

  private(set) var status = Status.off
  private(set) var devices: [PairedDevice] = []
  private(set) var pairing: Pairing?
  /// The phones whose channel is open now.
  private(set) var connected: Set<RemoteID> = []
  /// The last thing that went wrong, for the pane.
  private(set) var problem: String?
  /// How each phone's last notification went, as the relay said: in memory only.
  private(set) var pushes: [RemoteID: LastPush] = [:]

  struct LastPush: Equatable {
    var status: PushStatus
    var date: Date
  }

  @ObservationIgnored let store: RemoteStore
  @ObservationIgnored let source: any SessionSource
  @ObservationIgnored let defaults: UserDefaults
  /// How the relay is reached; tests give a stand-in.
  @ObservationIgnored var makeTransport: (RemoteIdentity, String) -> RelayTransport = {
    RelayConnection(host: $1, macID: $0.macID, token: $0.token)
  }
  @ObservationIgnored private var transport: RelayTransport?
  @ObservationIgnored private var identity: RemoteIdentity?
  @ObservationIgnored private var peers: [RemoteID: Peer] = [:]
  @ObservationIgnored private var pairingExpiry: Task<Void, Never>?
  /// What the phones' writes came to, over their reconnections.
  @ObservationIgnored fileprivate let writes = WriteLedger()
  /// The alerts whose fate the relay has not said, by phone and the id each went under: one
  /// per sending, as a session's next can leave before word of the last.
  @ObservationIgnored private var alerts: [RemoteID: [String: (session: String, batch: Int)]] = [:]
  /// What tells the phones that a session wants the person; running while one is paired.
  @ObservationIgnored private(set) var notifier: AwayNotifier?
  /// Whether the person is at this Mac; tests give a stand-in.
  @ObservationIgnored var makePresence: () -> any Presence = { SystemPresence() }

  static let pairingLifetime: TimeInterval = 10 * 60
  static let relayHostKey = "drakar.remote.relayHost"
  static let defaultRelayHost = "relay.drakar.mgcrea.io"
  private static let log = Logger(subsystem: "io.mgcrea.Drakar", category: "Remote")

  init(
    source: any SessionSource, store: RemoteStore = .shared,
    defaults: UserDefaults = SupportDefaults.store
  ) {
    self.source = source
    self.store = store
    self.defaults = defaults
    devices = store.devices()
  }

  /// Drakar's relay, or the one named in Settings › iPhone; a name that is no host is not kept.
  var relayHost: String {
    get {
      defaults.string(forKey: Self.relayHostKey).flatMap {
        PairingCode.isValidRelayHost($0) ? $0 : nil
      } ?? Self.defaultRelayHost
    }
    set {
      let kept = newValue.isEmpty || newValue == Self.defaultRelayHost ? nil : newValue
      if let kept, !PairingCode.isValidRelayHost(kept) { return }
      defaults.set(kept, forKey: Self.relayHostKey)
    }
  }

  // MARK: - Starting and stopping

  /// At launch: connects when a phone is paired, never otherwise (spec §9).
  func startIfPaired() {
    devices = store.devices()
    if !devices.isEmpty || !store.pendingRevokes().isEmpty { connect() }
    updateNotifier()
  }

  /// The notifier runs while a phone is paired, and only then.
  private func updateNotifier() {
    if devices.isEmpty {
      notifier?.stop()
      notifier = nil
    } else if notifier == nil {
      let notifier = AwayNotifier(
        source: source, presence: makePresence(), defaults: defaults
      ) { [weak self] in
        self?.notify($0)
      }
      self.notifier = notifier
      notifier.start()
    }
  }

  private func connect() {
    guard transport == nil else { return }
    do {
      let identity = try store.identity()
      self.identity = identity
      let transport = makeTransport(identity, relayHost)
      transport.onFrame = { [weak self] in self?.received($0) }
      transport.onStatus = { [weak self] in self?.relayStatus($0) }
      self.transport = transport
      status = .connecting
      transport.start()
    } catch {
      problem = error.localizedDescription
    }
  }

  /// Nothing paired and nothing pairing: the connection goes.
  private func disconnectIfIdle() {
    guard devices.isEmpty, pairing == nil, store.pendingRevokes().isEmpty else { return }
    for id in Array(peers.keys) { dropPeer(id) }
    transport?.stop()
    transport = nil
    status = .off
  }

  private func relayStatus(_ relay: RelayStatus) {
    switch relay {
    case .connecting: status = .connecting
    case .connected:
      status = .connected
      problem = nil
      flushRevokes()
      if let pairing { expect(pairing) }
      notifier?.relayIsBack()
    case .waiting(let reason, _):
      status = .waiting(reason)
      loseAlerts()
      for id in Array(peers.keys) { dropPeer(id) }
    }
  }

  // MARK: - Pairing

  /// Shows a QR code good for ten minutes; connects for it.
  func beginPairing() {
    connect()
    guard let identity else { return }
    let code = PairingCode(
      relayHost: relayHost, macID: identity.macID, macPublicKey: identity.privateKey.publicKey)
    let pairing = Pairing(code: code, expires: Date().addingTimeInterval(Self.pairingLifetime))
    self.pairing = pairing
    if status == .connected { expect(pairing) }
    pairingExpiry?.cancel()
    pairingExpiry = Task<Void, Never> { [weak self] in
      try? await Task.sleep(for: .seconds(Self.pairingLifetime))
      guard !Task.isCancelled, self?.pairing == pairing else { return }
      self?.cancelPairing()
    }
  }

  func cancelPairing() {
    // The claim goes at the relay too, with any phone that claimed and was not accepted.
    sendControl(.withdraw)
    pairing = nil
    pairingExpiry?.cancel()
    disconnectIfIdle()
  }

  private func expect(_ pairing: Pairing) {
    sendControl(.expect(claimHash: pairing.code.claimHash, expires: pairing.expires))
  }

  /// A phone's sealed request under the pairing's key: kept, answered, and its channel opened.
  private func paired(_ sealed: Data, from device: RemoteID) {
    guard let pairing, let identity else { return }
    guard
      let request = try? PairingSeal.open(
        PairRequest.self, from: sealed, with: pairing.code.pairKey, mac: identity.macID,
        device: device),
      request.deviceID == device, request.publicKey != nil
    else {
      Self.log.notice("a pairing request did not open")
      return
    }
    let name = String(request.name.prefix(80))
    devices.removeAll { $0.id == device }
    devices.append(
      PairedDevice(id: device, publicKey: request.devicePublicKey, name: name, paired: Date()))
    save()
    self.pairing = nil
    pairingExpiry?.cancel()
    sendControl(.confirm(device: device))
    Self.log.notice("paired a phone")
    updateNotifier()
    if let answer = try? PairingSeal.seal(
      PairAccepted(macName: ThisMac.name), with: pairing.code.pairKey, mac: identity.macID,
      device: device)
    {
      transport?.send(Frame(kind: .data, peer: device, body: answer))
    }
    startPeer(device)
  }

  /// Forgets `device` here and at the relay, which closes its socket. Kept until the relay
  /// has it: a revoke made while the relay is out of reach goes at the next connection.
  func revoke(_ device: RemoteID) {
    store.savePendingRevokes(Array(Set(store.pendingRevokes() + [device])))
    dropPeer(device)
    devices.removeAll { $0.id == device }
    pushes[device] = nil
    alerts[device] = nil
    writes.forget(device)
    notifier?.forget(device)
    save()
    updateNotifier()
    if status == .connected { flushRevokes() } else { connect() }
  }

  /// Sends every revoke still owed, then lets the connection go if nothing else needs it. The
  /// socket's send is not acknowledged: a revoke counts as told once handed to an open socket,
  /// and the connection stays a moment so it leaves before the socket closes.
  private func flushRevokes() {
    let owed = store.pendingRevokes()
    guard !owed.isEmpty else { return }
    let told = owed.filter { sendControl(.revoke(device: $0)) }
    store.savePendingRevokes(owed.filter { !told.contains($0) })
    Task<Void, Never> { [weak self] in
      try? await Task.sleep(for: .seconds(2))
      self?.disconnectIfIdle()
    }
  }

  /// Every phone forgotten, and this Mac's identity with them.
  func forgetAll() {
    for device in devices { sendControl(.revoke(device: device.id)) }
    store.savePendingRevokes([])
    for id in Array(peers.keys) { dropPeer(id) }
    devices = []
    pushes = [:]
    alerts = [:]
    writes.forgetAll()
    save()
    updateNotifier()
    pairing = nil
    transport?.stop()
    transport = nil
    status = .off
    store.forgetIdentity()
    identity = nil
  }

  /// Turns a device's switch on or off; it holds from the device's next request.
  func set(_ device: RemoteID, sendsWork: Bool? = nil, answersPermissions: Bool? = nil) {
    guard let index = devices.firstIndex(where: { $0.id == device }) else { return }
    if let sendsWork { devices[index].sendsWork = sendsWork }
    if let answersPermissions { devices[index].answersPermissions = answersPermissions }
    save()
  }

  /// What `device` may do now, read at each request.
  fileprivate func device(_ id: RemoteID) -> PairedDevice? { devices.first { $0.id == id } }

  private func save() {
    do {
      try store.save(devices)
    } catch {
      problem = error.localizedDescription
    }
  }

  /// What a relay from before notifications answers a `notify` with.
  static let relayWithoutNotifications = "notifications arrive in a later version"

  // MARK: - Frames

  private func received(_ frame: Frame) {
    switch frame.kind {
    case .control:
      guard let control = try? JSONDecoder().decode(Control.self, from: frame.body) else { return }
      switch control {
      case .online(let peer) where devices.contains(where: { $0.id == peer }):
        startPeer(peer)
      case .offline(let peer, _):
        dropPeer(peer)
      case .push(let peer, let status, let id, let retry)
      where devices.contains(where: { $0.id == peer }):
        pushes[peer] = LastPush(status: status, date: Date())
        guard let id else {
          // A relay from before it named the alert: none is sent again.
          alerts[peer] = nil
          break
        }
        let alert = alerts[peer]?.removeValue(forKey: id)
        if retry, let alert {
          notifier?.missed(alert.batch, of: alert.session, by: peer, relayWasUp: true)
        }
      case .limited(let reason) where reason == Self.relayWithoutNotifications:
        // A relay from before notifications dropped a `notify`, which is no channel frame:
        // nothing to restart. Each phone's row says this relay sends none.
        for device in devices { pushes[device.id] = LastPush(status: .unavailable, date: Date()) }
        alerts = [:]
      case .limited(let reason):
        // A frame of ours was dropped, sealed already: each channel may be a frame short, and
        // would fail at the next. Each starts again with a fresh hello.
        Self.log.notice("relay: \(reason, privacy: .public)")
        for id in Array(peers.keys) { restartPeer(id) }
      default:
        break
      }
    case .data:
      if let peer = peers[frame.peer] {
        peer.received(frame.body)
      } else if pairing != nil, !devices.contains(where: { $0.id == frame.peer }) {
        paired(frame.body, from: frame.peer)
      }
    case .notify:
      break
    }
  }

  @discardableResult private func sendControl(_ control: Control) -> Bool {
    guard let body = try? JSONEncoder().encode(control) else { return false }
    return transport?.send(Frame(kind: .control, peer: .mac, body: body)) ?? false
  }

  // MARK: - Notifications

  /// `news` to each paired phone, or each it names, sealed for that phone alone, with the
  /// actions this Mac would take from it. One the relay can't take now goes once it is back,
  /// if what it says still holds.
  func notify(_ news: AwayNotifier.Alert) {
    let told = devices.filter { news.phones?.contains($0.id) ?? true }
    let session = news.notice.session.id
    guard let identity, let transport, status == .connected else {
      for device in told {
        notifier?.missed(news.batch, of: session, by: device.id, relayWasUp: false)
      }
      return
    }
    let collapse = CollapseID.make(sessionID: session, macKey: identity.privateKey)
    for device in told {
      guard let key = device.key else { continue }
      let alert = RemoteMapping.alert(
        for: news.notice, device: device, inboxCount: news.inboxCount)
      let id = UUID().uuidString
      do {
        let sealed = try PushSeal.seal(
          alert, from: identity.privateKey, to: key, macID: identity.macID, deviceID: device.id)
        let body = try JSONEncoder().encode(PushRequest(collapse: collapse, id: id, sealed: sealed))
        if transport.send(Frame(kind: .notify, peer: device.id, body: body)) {
          alerts[device.id, default: [:]][id] = (session, news.batch)
        } else {
          notifier?.missed(news.batch, of: session, by: device.id, relayWasUp: false)
        }
      } catch {
        Self.log.notice("a notification could not be sealed")
      }
    }
  }

  /// The socket went before the relay said how these did: they may not have left. One that did
  /// is replaced on the phone by its double, which shares its collapse id.
  private func loseAlerts() {
    let lost = alerts
    alerts = [:]
    for (phone, sent) in lost {
      for alert in sent.values {
        notifier?.missed(alert.batch, of: alert.session, by: phone, relayWasUp: false)
      }
    }
  }

  /// The phone sent `sessionID` work while its activity was at `lastActivity`: the turn's
  /// end notifies.
  fileprivate func phoneTurn(_ sessionID: String, lastActivity: Date?) {
    notifier?.phoneTurn(sessionID, lastActivity: lastActivity)
  }

  // MARK: - Peers

  /// A fresh channel with `device`, opened by this Mac's hello.
  private func startPeer(_ device: RemoteID) {
    dropPeer(device)
    guard let identity, let paired = devices.first(where: { $0.id == device }),
      let key = paired.key,
      let channel = try? Channel.mac(
        identity.privateKey, macID: identity.macID, device: device, devicePublicKey: key)
    else { return }
    let hello = Hello(
      appVersion: Self.appVersion, macName: ThisMac.name, agentColors: Self.agentColors)
    let peer = Peer(device: device, channel: channel, hello: hello, link: self)
    peers[device] = peer
    peer.send(.hello(hello))
  }

  @ObservationIgnored private var restarts: [RemoteID: Date] = [:]

  /// A channel that lost a frame, started again with a fresh hello; at most once a second per
  /// phone, so a frame that keeps failing cannot spin.
  fileprivate func restartPeer(_ device: RemoteID) {
    dropPeer(device)
    guard status == .connected, devices.contains(where: { $0.id == device }) else { return }
    if let last = restarts[device], Date().timeIntervalSince(last) < 1 {
      // Too soon: once the second is up, unless something started it meanwhile.
      let wait = 1 - Date().timeIntervalSince(last)
      Task<Void, Never> { [weak self] in
        try? await Task.sleep(for: .seconds(wait))
        guard let self, self.peers[device] == nil else { return }
        self.restartPeer(device)
      }
      return
    }
    restarts[device] = Date()
    startPeer(device)
  }

  private func dropPeer(_ device: RemoteID) {
    peers.removeValue(forKey: device)?.close()
    connected.remove(device)
  }

  /// False when the frame never reached the socket: the channel is then a frame short.
  fileprivate func send(_ body: Data, to device: RemoteID) -> Bool {
    transport?.send(Frame(kind: .data, peer: device, body: body)) ?? false
  }

  fileprivate func opened(_ device: RemoteID) {
    connected.insert(device)
    Self.log.notice("a phone's channel opened")
  }

  /// A channel that failed starts again with a fresh hello, as one a frame short does: the
  /// phone's socket stays up and would otherwise hear nothing more. A phone of another major
  /// version, told so in a goodbye, is only dropped.
  fileprivate func failed(_ device: RemoteID, _ error: Error) {
    Self.log.notice("a phone's channel closed: \(String(describing: error), privacy: .public)")
    if case .incompatible? = error as? Handshake.Failure {
      dropPeer(device)
    } else {
      restartPeer(device)
    }
  }

  fileprivate func unpaired(_ device: RemoteID) {
    revoke(device)
  }

  // MARK: - Refusals

  nonisolated static let updateMac = String(
    localized: "This Drakar on the Mac can't do that yet: update it.")
  nonisolated static let notPaired = String(
    localized: "This iPhone isn't paired with this Mac any more.")
  nonisolated static let workOff = String(
    localized:
      "Sending work from this iPhone is off. Turn it on in Drakar's Settings › iPhone on the Mac.")
  nonisolated static let permissionsOff = String(
    localized:
      "Answering permission prompts from this iPhone is off. Turn it on in Drakar's Settings › iPhone on the Mac."
  )
  nonisolated static let folderTrust = String(localized: "Trust this folder on the Mac.")

  static var appVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
  }

  static var agentColors: [String: String] {
    var colors: [String: String] = [:]
    for agent in AgentKind.allCases {
      if let value = SupportDefaults.store.string(forKey: PreferenceKey.agentColor(agent)),
        !value.isEmpty
      {
        colors[agent.rawValue] = value
      }
    }
    return colors
  }
}

/// One phone's open channel: its handshake, its requests, what it follows, and the events it
/// is sent.
@MainActor private final class Peer {
  let device: RemoteID
  private var channel: Channel
  private var handshake: Handshake
  private weak var link: RemoteLink?
  private var events: Task<Void, Never>?
  private var follows: [String: Task<Void, Never>] = [:]
  private var followed: [String: [Item]] = [:]
  /// Whether each followed session was running when the phone was last told.
  private var followedRunning: [String: Bool] = [:]
  /// The oldest item the phone holds of each followed session. A change above it is not
  /// sent: the phone would not know the item, and would add it at the bottom. It gets it as
  /// it is now with the earlier page it asks for.
  private var oldestHeld: [String: String] = [:]
  private var closed = false

  /// The most items one event carries, encoded: well under a frame's 1 MiB.
  static let eventBudget = 512 * 1024
  static let firstPage = 60

  init(device: RemoteID, channel: Channel, hello: Hello, link: RemoteLink) {
    self.device = device
    self.channel = channel
    handshake = Handshake(role: .mac, hello: hello)
    self.link = link
  }

  func close() {
    closed = true
    events?.cancel()
    for task in follows.values { task.cancel() }
    follows = [:]
  }

  /// What a frame may carry once sealed, with room for the header and HPKE's overhead.
  static let plaintextBudget = Frame.maximumSize - 4096

  /// Whether it left: false for a message too big to send, which is dropped, or a frame the
  /// socket refused.
  @discardableResult func send(_ message: Message) -> Bool {
    guard !closed, let link else { return false }
    do {
      // Weighed before sealing: a message sealed and then dropped leaves the phone's channel
      // a frame behind, and every later one would fail.
      var message = message
      if try JSONEncoder.wire.encode(message).count > Self.plaintextBudget {
        guard case .response(let response) = message else { return false }
        message = .response(
          Response(
            id: response.id,
            result: .refused(String(localized: "That's too big to send to the phone."))))
      }
      let sealed = try channel.seal(message)
      guard link.send(sealed, to: device) else {
        link.restartPeer(device)
        return false
      }
      return true
    } catch {
      link.failed(device, error)
      return false
    }
  }

  func received(_ sealed: Data) {
    guard !closed, let link else { return }
    do {
      let message = try channel.open(sealed)
      let wasOpen = handshake.isOpen
      let (replies, deliver) = try handshake.accept(message)
      for reply in replies { send(reply) }
      if !wasOpen, handshake.isOpen {
        link.opened(device)
        startEvents()
      }
      if deliver, case .request(let request) = message { handle(request) }
    } catch let failure as Handshake.Failure {
      if case .incompatible(let sentence) = failure { send(.goodbye(reason: sentence)) }
      link.failed(device, failure)
    } catch {
      link.failed(device, error)
    }
  }

  // MARK: - Requests

  private func handle(_ request: Request) {
    guard let link else { return }
    let source = link.source
    let respond: (ResponseResult) -> Void = { [weak self] result in
      self?.send(.response(Response(id: request.id, result: result)))
    }
    switch request.body {
    case .sessions(let includeEnded):
      Task<Void, Never> {
        let rows = await source.sessions(includeEnded: includeEnded, endedLimit: 50)
        respond(.sessions(rows.map(RemoteMapping.session)))
      }
    case .attention:
      Task<Void, Never> {
        let items = await source.attention(includeBackground: true)
        respond(.attention(RemoteMapping.attention(items, budget: Self.eventBudget)))
      }
    case .projects:
      Task<Void, Never> {
        async let projects = source.projects()
        async let runner = source.runner()
        let (rows, status) = await (projects, runner)
        respond(
          .projects(
            rows.map { WireProject(folder: $0.folder, runner: $0.runner, isOpen: $0.isOpen) },
            runner: status.map { WireRunner(name: $0.name, isConnected: $0.isConnected) }))
      }
    case .teams:
      guard let teams = source as? any RemoteTeamSource else {
        return respond(.teams([], defaultID: nil))
      }
      let (all, defaultID) = teams.teamChoices()
      respond(.teams(all.map(RemoteTeams.choice), defaultID: defaultID?.uuidString))
    case .team(let sessionID):
      do {
        guard let teams = source as? any RemoteTeamSource else {
          throw SessionError(RemoteLink.updateMac)
        }
        respond(.team(try teams.team(of: sessionID)))
      } catch {
        respond(.refused((error as? SessionError)?.message ?? error.localizedDescription))
      }
    case .follow(let sessionID, let last):
      follow(sessionID, last: last, respond: respond)
    case .earlier(let sessionID, let before, let count):
      guard let items = followed[sessionID] else {
        return respond(.refused(String(localized: "Open that session first.")))
      }
      let page = Page.ending(before: before, count: count, of: items)
      if let first = page.items.first(where: { $0.kind != .queued }),
        let held = oldestHeld[sessionID]
      {
        let heldAt = items.firstIndex { $0.id == held }
        if let firstAt = items.firstIndex(where: { $0.id == first.id }),
          firstAt < heldAt ?? items.endIndex
        {
          oldestHeld[sessionID] = first.id
        }
      }
      respond(.page(page))
    case .unfollow(let sessionID):
      follows.removeValue(forKey: sessionID)?.cancel()
      followed[sessionID] = nil
      followedRunning[sessionID] = nil
      oldestHeld[sessionID] = nil
      respond(.ok)
    case .unpair:
      respond(.ok)
      link.unpaired(device)
    case .send, .stop, .sendNow, .takeIntoWindow, .end, .answerPermission, .answerQuestion,
      .answerForm, .start, .setTeam, .postNote, .answerNote, .dismissNote:
      write(request.body, id: request.writeID, respond: respond)
    case .unknown:
      respond(.refused(RemoteLink.updateMac))
    }
  }

  // MARK: - Writes

  /// A write, behind this device's switches, made through `SessionSource` as the window's own
  /// control makes it. A refusal answers in the Mac's sentence, without MCP's hints. One
  /// made already under `id` is answered as it was, once it is done.
  private func write(
    _ body: RequestBody, id: String?, respond: @escaping (ResponseResult) -> Void
  ) {
    guard let link, let paired = link.device(device) else {
      return respond(.refused(RemoteLink.notPaired))
    }
    let id = body.happensOnce ? id : nil
    if let id, let made = link.writes.write(id, by: device) {
      Task<Void, Never> { respond(await made.value) }
      return
    }
    let isOff = body.sendsWork && !paired.sendsWork
    let source = link.source
    let answersPermissions = paired.answersPermissions
    let made = Task<ResponseResult, Never> { [weak link] in
      // Kept as any other: its answer lost, the write must not run once the switch is on.
      if isOff { return .refused(RemoteLink.workOff) }
      do {
        // Where the session's activity stood before the phone's prompt: its turn has ended
        // once the activity moves past it.
        // A start's, before it is made: it returns only once the session has an id, by which
        // point a short turn may have ended.
        var turn: (id: String, lastActivity: Date?)?
        if case .send(let id, _, _) = body {
          turn = (id, await source.detail(of: id)?.row.lastActivity)
        }
        let startedAt = Date()
        let result = try await Self.perform(
          body, on: source, answersPermissions: answersPermissions)
        if case .started(let id) = result { turn = (id, startedAt) }
        if let turn { link?.phoneTurn(turn.id, lastActivity: turn.lastActivity) }
        return result
      } catch let error as SessionError {
        return .refused(error.message)
      } catch {
        return .refused(error.localizedDescription)
      }
    }
    if let id { link.writes.keep(made, as: id, by: device) }
    Task<Void, Never> { respond(await made.value) }
  }

  nonisolated static func perform(
    _ body: RequestBody, on source: any SessionSource, answersPermissions: Bool
  ) async throws -> ResponseResult {
    switch body {
    case .send(let id, let text, let askID):
      let outcome = try await source.send(
        to: id, text: text, from: .person(asksFirst: !answersPermissions), answering: askID)
      return .sent(queued: outcome == .queued)
    case .stop(let id):
      try await source.stop(id)
    case .sendNow(let id):
      try await source.interrupt(id)
    case .takeIntoWindow(let id):
      try await source.takeIntoWindow(id)
    case .end(let id):
      try await source.end(id, closingTab: false)
    case .answerPermission(
      let id, let requestID, let verdict, let always, let message, let interrupt):
      guard answersPermissions else { throw SessionError(RemoteLink.permissionsOff) }
      let (item, named) = try await source.pending(requestID, of: id)
      guard case .permission(_, let request) = item, !request.isChoice else {
        throw SessionError(String(localized: "That request isn't a permission prompt."))
      }
      guard !request.isFolderTrust else { throw SessionError(RemoteLink.folderTrust) }
      let decided: PermissionAnswer.Verdict
      switch verdict {
      case .allow: decided = .allow
      case .deny: decided = .deny
      case .unknown: throw SessionError(RemoteLink.updateMac)
      }
      // The window's own words when the person gives none; a plan keeps planning on none.
      let reason = message ?? (request.isPlan ? nil : "The user denied this.")
      let decision = try PermissionAnswer.decision(
        for: request, verdict: decided, message: reason, interrupt: interrupt && !request.isPlan,
        always: always)
      try await source.answer(id, requestID: named, with: decision)
    case .answerQuestion(let id, let requestID, let answers):
      let (item, named) = try await source.pending(requestID, of: id)
      guard case .permission(_, let request) = item else {
        throw SessionError(String(localized: "That request is a form, not a question."))
      }
      try await source.answer(
        id, requestID: named, with: try QuestionAnswers.decision(answers, for: request))
    case .answerForm(let id, let requestID, let action, let values):
      let (item, named) = try await source.pending(requestID, of: id)
      guard case .elicitation(_, let elicitation) = item else {
        throw SessionError(String(localized: "That request isn't an MCP server's form."))
      }
      let answer: ElicitationAnswer
      switch action {
      case .accept:
        answer = try FormAnswer.accept(values.mapValues(RemoteMapping.input), for: elicitation)
      case .decline: answer = .decline
      case .cancel: answer = .cancel
      case .unknown: throw SessionError(RemoteLink.updateMac)
      }
      try await source.answer(id, requestID: named, with: answer)
    case .start(let start):
      let mode = try start.mode.map(permissionMode)
      if mode?.decidesForThePerson == true, !answersPermissions {
        throw SessionError(RemoteLink.permissionsOff)
      }
      let agent = try start.agent.map { wire in
        guard let agent = Agent(rawValue: wire.rawValue) else {
          throw SessionError(RemoteLink.updateMac)
        }
        return agent
      }
      let id = try await source.start(
        StartRequest(
          folder: start.folder, runner: start.runner, prompt: start.prompt, agent: agent,
          mode: mode, author: .person(asksFirst: !answersPermissions),
          team: try start.teamID.map(RemoteTeams.id)))
      return .started(sessionID: id)
    case .setTeam(let id, let teamID):
      try await teams(source).setTeam(try teamID.map(RemoteTeams.id), of: id)
    case .postNote(let id, let member, let text):
      try await teams(source).postNote(text, to: try member.map(RemoteTeams.id), in: id)
    case .answerNote(let id, let noteID, let text):
      try await teams(source).answerNote(try RemoteTeams.id(noteID), with: text, in: id)
    case .dismissNote(let id, let noteID):
      try await teams(source).dismissNote(try RemoteTeams.id(noteID), in: id)
    default:
      return .refused(RemoteLink.updateMac)
    }
    return .ok
  }

  nonisolated private static func teams(_ source: any SessionSource) throws
    -> any RemoteTeamSource
  {
    guard let teams = source as? any RemoteTeamSource else {
      throw SessionError(RemoteLink.updateMac)
    }
    return teams
  }

  nonisolated static func permissionMode(_ mode: WireStart.Mode) throws -> PermissionMode {
    switch mode {
    case .ask: .ask
    case .plan: .plan
    case .acceptEdits: .acceptEdits
    case .auto: .auto
    case .bypass: .bypass
    case .unknown: throw SessionError(RemoteLink.updateMac)
    }
  }

  private func follow(_ id: String, last: Int, respond: @escaping (ResponseResult) -> Void) {
    follows[id]?.cancel()
    guard let source = link?.source else { return }
    let count = min(max(last, 1), 500)
    follows[id] = Task<Void, Never> { [weak self] in
      var answered = false
      do {
        for try await transcript in source.follow(id) {
          guard let self, !Task.isCancelled else { return }
          let items = RemoteMapping.items(of: transcript)
          if !answered {
            answered = true
            let page = Page.ending(count: count, of: items, isRunning: transcript.isRunning)
            // Not a queued prompt: new entries go in before those, and are the phone's.
            self.oldestHeld[id] = page.items.first { $0.kind != .queued }?.id
            respond(.page(page))
          } else {
            self.sendChanges(
              id, from: self.followed[id] ?? [], to: items, running: transcript.isRunning,
              wasRunning: self.followedRunning[id])
          }
          self.followed[id] = items
          self.followedRunning[id] = transcript.isRunning
        }
      } catch {
        if !answered { respond(.refused(error.localizedDescription)) }
      }
    }
  }

  /// The items that moved, in events each under `eventBudget`.
  /// A turn that starts or ends is told even when no item moved with it: the phone's
  /// "Working…" and its Stop follow `isRunning` alone.
  /// Only items from the oldest the phone holds are upserted; every removed id is sent, as
  /// the phone passes over one it does not know.
  private func sendChanges(
    _ id: String, from old: [Item], to new: [Item], running: Bool, wasRunning: Bool?
  ) {
    var (upserted, removed) = RemoteMapping.changes(from: old, to: new)
    if let held = oldestHeld[id], let start = new.firstIndex(where: { $0.id == held }) {
      let shown = Set(new[start...].map(\.id))
      upserted.removeAll { !shown.contains($0.id) }
    }
    guard !upserted.isEmpty || !removed.isEmpty || running != wasRunning else { return }
    var batch: [Item] = []
    var weight = 0
    for item in upserted {
      let size = (try? JSONEncoder.wire.encode(item).count) ?? 0
      if !batch.isEmpty, weight + size > Self.eventBudget {
        send(.event(.items(sessionID: id, upserted: batch, removed: [], isRunning: running)))
        batch = []
        weight = 0
      }
      batch.append(item)
      weight += size
    }
    send(.event(.items(sessionID: id, upserted: batch, removed: removed, isRunning: running)))
  }

  // MARK: - Events

  private func startEvents() {
    guard let source = link?.source else { return }
    events?.cancel()
    events = Task<Void, Never> { [weak self] in
      var lastSessions: [WireSession]?
      var lastAttention: [WireAttention]?
      var lastRefusal: String??
      // A look now, then at each change, and every 30 s for a host's background sessions,
      // which nothing observes.
      let ticks = Tools.ticks(
        on: source.changes(), every: .seconds(30),
        until: ContinuousClock().now.advanced(by: .seconds(366 * 86_400)))
      var iterator = ticks.makeAsyncIterator()
      repeat {
        guard let self, !Task.isCancelled else { return }
        let sessions = await source.sessions(includeEnded: false, endedLimit: 0).map(
          RemoteMapping.session)
        let attention = RemoteMapping.attention(
          await source.attention(includeBackground: true), budget: Self.eventBudget)
        let refusal = await source.workRefusal()
        // Remembered only once it left, so a list that could not go is tried again.
        if sessions != lastSessions, self.send(.event(.sessionsChanged(sessions))) {
          lastSessions = sessions
        }
        if attention != lastAttention, self.send(.event(.attentionChanged(attention))) {
          lastAttention = attention
        }
        if lastRefusal.map({ $0 != refusal }) ?? true, self.send(.event(.licence(refusal: refusal)))
        {
          lastRefusal = .some(refusal)
        }
      } while await iterator.next() != nil
    }
  }
}

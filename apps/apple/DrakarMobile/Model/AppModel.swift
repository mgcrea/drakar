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

  /// A write the Mac never answered, which it may have done: asked for again as it was, it goes
  /// under the same id, and is done once.
  private struct Unheard {
    var id: String
    var body: RequestBody
    /// Its session's last entry when it went: a prompt after it that says the same is this one.
    var after: String?
    var until: ContinuousClock.Instant
  }
  /// By the key each was sent under.
  @ObservationIgnored private var unheard: [String: Unheard] = [:]
  /// The keys written under since each last sent: what is there now is something else, even in
  /// the same words.
  @ObservationIgnored private var rewritten: Set<String> = []
  /// How long the same words count as the same write: well inside what the Mac remembers
  /// (`WriteLedger.lifetime`), and short enough that a later "yes" is a new one.
  private static let unheardLifetime = Duration.seconds(10 * 60)

  /// The message being written to each session, here so that leaving its screen keeps it. In
  /// memory only, and gone with the pairing.
  var drafts: [String: String] = [:] {
    didSet { noteWriting(from: oldValue, to: drafts, key: Self.composerKey) }
  }
  /// The same for the answers and notes being written, by what they are sent under.
  var replies: [String: String] = [:] {
    didSet { noteWriting(from: oldValue, to: replies) { $0 } }
  }
  /// Who the note being written to a team goes to, by its lead's session; none for everyone.
  /// Kept with its text: written for one, it must not come back addressed to all.
  var noteTargets: [String: String] = [:]

  /// The teams shown, by the session that leads each.
  private(set) var teams: [String: WireTeam] = [:]

  /// Where the app shows: its tab, and each navigation stack's sessions.
  enum Tab: Hashable { case inbox, sessions, settings }
  var tab = Tab.inbox
  var inboxPath: [String] = []
  var sessionsPath: [String] = []
  /// A session a notification's tap asked for, until a list says whether it still runs, and
  /// when that stops mattering: a tap over a list held waits 10 s for the next one.
  @ObservationIgnored private var routed: (id: String, until: ContinuousClock.Instant?)?

  @ObservationIgnored private var connection: MacConnection?
  /// The screens showing each session followed. Both tabs can show the same one, and a tab
  /// that comes to the front follows before the one it replaces lets go.
  @ObservationIgnored private var viewers: [String: Set<UUID>] = [:]
  /// Each session's latest follow request: one made after it answers for it.
  @ObservationIgnored private var loads: [String: Int] = [:]
  /// The pairing on its way, for Cancel.
  @ObservationIgnored private var pairingAttempt: Task<PhonePairing, Error>?
  /// How a code is claimed; tests give a stand-in.
  @ObservationIgnored var claim: @MainActor (PairingCode, String) async throws -> PhonePairing = {
    try await RelayMacConnection.pair(with: $0, name: $1)
  }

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

  /// On a connection of the caller's, paired with nothing: for tests.
  init(connection: MacConnection) { use(connection) }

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
    guard !isPairing else { return }
    isPairing = true
    pairingError = nil
    let claim = claim
    let attempt = Task { try await claim(code, UIDevice.current.name) }
    pairingAttempt = attempt
    defer {
      isPairing = false
      pairingAttempt = nil
    }
    do {
      let pairing = try await attempt.value
      // Cancelled as the Mac accepted: the one before stays, whatever the Mac now lists.
      guard !attempt.isCancelled else { return }
      try PairingStore.save(pairing)
      // Saved: the Mac before (or the sample) goes, with everything it showed, before the new
      // one's first list. Until here a failure leaves the old pairing as it was.
      let replaced = self.pairing != nil && !isDemo
      detach()
      // The old Mac's notifications and badge speak of sessions this phone no longer shows.
      if replaced { Notifications.shared.inboxMoved([]) }
      isDemo = false
      self.pairing = pairing
      use(RelayMacConnection(pairing: pairing))
      enableNotifications()
    } catch {
      // Cancelled by the person: nothing to tell them.
      if !attempt.isCancelled { pairingError = error.localizedDescription }
    }
  }

  /// Gives up on the pairing on its way: the Mac's code is used up, a new one pairs.
  func cancelPairing() { pairingAttempt?.cancel() }

  func dismissPairingError() { pairingError = nil }

  func unpair() async {
    if !isDemo, let connection {
      _ = try? await connection.request(.unpair)
      guard isCurrent(connection) else { return }
    }
    detach()
    PairingStore.forget()
    if pairing != nil { Notifications.shared.forget() }
    pairing = nil
    isDemo = false
  }

  func startDemo() {
    detach()
    isDemo = true
    use(DemoMacConnection())
  }

  func stopDemo() {
    guard isDemo else { return }
    isDemo = false
    detach()
  }

  /// Lets the current connection go and forgets everything it showed: its callbacks and
  /// answers still on their way are ignored from here (see `isCurrent`).
  private func detach() {
    let old = connection
    connection = nil
    old?.onStatus = nil
    old?.onEvent = nil
    old?.stop()
    clear()
  }

  /// Everything one Mac showed, and what the phone was doing with it.
  private func clear() {
    sessions = []
    attention = []
    transcripts = [:]
    viewers = [:]
    loads = [:]
    drafts = [:]
    replies = [:]
    noteTargets = [:]
    teams = [:]
    licenceRefusal = nil
    updated = nil
    inFlight = []
    unheard = [:]
    refusals = [:]
    routed = nil
    status = .connecting
    inboxPath = []
    sessionsPath = []
  }

  // MARK: - The connection

  /// Starts using `connection`. Callers detach the one before first: an ordinary reconnect
  /// stays inside one connection and keeps what it showed.
  private func use(_ connection: MacConnection) {
    self.connection = connection
    connection.onStatus = { [weak self, weak connection] status in
      guard let self, let connection, self.isCurrent(connection) else { return }
      self.statusChanged(status)
    }
    connection.onEvent = { [weak self, weak connection] event in
      guard let self, let connection, self.isCurrent(connection) else { return }
      self.received(event)
    }
    connection.start()
    if let token = Notifications.shared.token { register(token) }
    statusChanged(connection.status)
  }

  /// Whether `connection` is still the one in use: an answer that comes back after a pairing
  /// was replaced or left belongs to a Mac the phone no longer shows.
  private func isCurrent(_ connection: MacConnection) -> Bool { self.connection === connection }

  private func statusChanged(_ status: ConnectionStatus) {
    self.status = status
    guard status == .open, let connection else { return }
    Task<Void, Never> {
      guard isCurrent(connection) else { return }
      await refresh()
      for id in viewers.keys {
        guard isCurrent(connection) else { return }
        // Left while the ones before it were answered.
        guard viewers[id] != nil else { continue }
        await load(id)
      }
    }
  }

  /// The person pulled down, or tapped Retry: a connection that waits to try again tries now,
  /// and one that says open is pinged first.
  func retry() async {
    guard let connection else { return }
    await connection.wake()
    // The spinner stays until it is settled, for a while: `statusChanged` asks for the lists.
    let deadline = ContinuousClock.now + .seconds(10)
    while isCurrent(connection), status == .connecting, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(100))
      if Task.isCancelled { return }
    }
    if isCurrent(connection), status == .open { await refresh() }
  }

  func refresh() async {
    guard let connection else { return }
    if case .sessions(let rows)? = try? await connection.request(.sessions(includeEnded: false)),
      isCurrent(connection)
    {
      sessionsChanged(rows)
    }
    guard isCurrent(connection) else { return }
    if case .attention(let items)? = try? await connection.request(.attention),
      isCurrent(connection)
    {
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
      settleSeen(in: id)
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
  /// shows the session gone. Until the Mac answers with a list, the Inbox. A session the
  /// list held does not show yet (newer than it) waits for the next list, for a while.
  func open(sessionID: String?) {
    tab = .inbox
    inboxPath = []
    routed = nil
    guard let sessionID else { return }
    if sessions.contains(where: { $0.id == sessionID }) {
      inboxPath = [sessionID]
    } else {
      routed = (sessionID, updated == nil ? nil : .now + .seconds(10))
    }
  }

  /// Shows `sessionID` over what its tab shows, from a session already open there.
  func show(_ sessionID: String) {
    switch tab {
    case .inbox: inboxPath.append(sessionID)
    case .sessions: sessionsPath.append(sessionID)
    case .settings: break
    }
  }

  private func openRouted() {
    guard let (id, until) = routed else { return }
    if sessions.contains(where: { $0.id == id }) {
      routed = nil
      inboxPath = [id]
    } else if let until, ContinuousClock.now < until {
      // A list sent before the session started can come first: the next may have it.
    } else {
      routed = nil
    }
  }

  // MARK: - Transcripts

  /// `viewer`, a screen, shows the session: followed from its first viewer to its last, and
  /// asked for again by one that finds it refused. Counted at once, so that a screen gone as
  /// soon as it came is not counted after it left; the page comes with the task returned.
  @discardableResult
  func follow(_ id: String, for viewer: UUID) -> Task<Void, Never>? {
    let isFirst = viewers[id] == nil
    viewers[id, default: []].insert(viewer)
    guard isFirst || transcripts[id]?.error != nil else { return nil }
    return Task { if viewers[id] != nil { await load(id) } }
  }

  func unfollow(_ id: String, for viewer: UUID) {
    guard viewers[id]?.remove(viewer) != nil, viewers[id]?.isEmpty == true else { return }
    viewers[id] = nil
    // The Mac drops a page still on its way: its silence is no failure to show.
    loads[id, default: 0] += 1
    guard let connection else { return }
    Task<Void, Never> { _ = try? await connection.request(.unfollow(sessionID: id)) }
  }

  private func load(_ id: String) async {
    guard let connection else { return }
    let load = (loads[id] ?? 0) + 1
    loads[id] = load
    if transcripts[id]?.error != nil, transcripts[id]?.items.isEmpty == true {
      transcripts[id] = nil
    }
    do {
      // As far back as Load Earlier went: the Mac sends changes from the page's first item
      // on, so what was held above a shorter page would stay as it was.
      let held = transcripts[id]?.items.count { $0.kind != .queued } ?? 0
      let result = try await connection.request(
        .follow(sessionID: id, last: min(max(held, 60), 500)))
      guard isCurrent(connection), loads[id] == load else { return }
      switch result {
      case .page(let page):
        transcripts[id] = Transcript(list: ItemList(page: page), loaded: true)
        settleSeen(in: id)
      case .refused(let sentence):
        transcripts[id] = Transcript(error: sentence, loaded: true)
      default:
        break
      }
    } catch {
      // The Mac answers only the last of two: the one before timing out is no failure.
      guard isCurrent(connection), loads[id] == load else { return }
      var transcript = transcripts[id] ?? Transcript()
      transcript.error = error.localizedDescription
      transcript.loaded = true
      transcripts[id] = transcript
    }
  }

  func loadEarlier(_ id: String) async {
    guard let connection, let first = transcripts[id]?.items.first else { return }
    guard
      case .page(let page)? = try? await connection.request(
        .earlier(sessionID: id, before: first.id, count: 60)),
      isCurrent(connection)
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
    let writeID = writeID(for: body, key: key)
    let after = lastEntry(before: body)
    rewritten.remove(key)
    // Left behind with its Mac: the next one's state is not this write's to touch.
    defer { if isCurrent(connection) { inFlight.remove(key) } }
    do {
      let result = try await connection.request(body, writeID: writeID)
      guard isCurrent(connection) else { return nil }
      unheard[key] = nil
      if case .refused(let sentence) = result {
        refusals[key] = sentence
        return nil
      }
      return result
    } catch {
      guard isCurrent(connection) else { return nil }
      refusals[key] = error.localizedDescription
      if let writeID, !rewritten.contains(key) {
        unheard[key] = Unheard(
          id: writeID, body: body, after: after, until: .now + Self.unheardLifetime)
        if case .send(let id, _, _) = body { settleSeen(in: id) }
      }
      return nil
    }
  }

  /// The id `body` goes under: that of the same write under `key` never answered, or a new one.
  private func writeID(for body: RequestBody, key: String) -> String? {
    guard body.happensOnce else { return nil }
    if let last = unheard[key], last.body == body, .now < last.until { return last.id }
    return UUID().uuidString
  }

  /// What the person writes under a key that a write went under, unanswered or on its way, is
  /// another message.
  private func noteWriting(
    from old: [String: String], to new: [String: String], key: (String) -> String
  ) {
    for id in Set(old.keys).union(new.keys) where old[id] ?? "" != new[id] ?? "" {
      rewritten.insert(key(id))
      unheard[key(id)] = nil
    }
  }

  /// The last entry of the session a message goes to; nil when it is not shown, or a message in
  /// the same words already waits there: it could not be told from this one.
  private func lastEntry(before body: RequestBody) -> String? {
    guard case .send(let id, let text, _) = body, let items = transcripts[id]?.items,
      !items.contains(where: { $0.kind == .queued && Self.says(text, $0) })
    else { return nil }
    return items.last { $0.kind != .queued }?.id
  }

  private static func says(_ text: String, _ item: Item) -> Bool {
    item.text == text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// A message never answered that its session shows since: it went, so its draft goes too,
  /// rather than stay to be sent twice, or to keep its id for the next in the same words.
  private func settleSeen(in id: String) {
    guard !unheard.isEmpty, let items = transcripts[id]?.items else { return }
    for (key, write) in unheard {
      guard case .send(id, let text, _) = write.body,
        let last = items.firstIndex(where: { $0.id == write.after }),
        items[(last + 1)...].contains(where: {
          ($0.kind == .prompt || $0.kind == .queued) && !$0.isSubagent && Self.says(text, $0)
        })
      else { continue }
      unheard[key] = nil
      refusals[key] = nil
      if key == Self.composerKey(id) { drafts[id] = nil } else { replies[key] = nil }
    }
  }

  /// What the composer sends under, and what steers the session: apart, so a message still on
  /// its way never holds back Stop.
  static func composerKey(_ sessionID: String) -> String { "\(sessionID)/composer" }
  static func turnKey(_ sessionID: String) -> String { "\(sessionID)/turn" }
  static func endKey(_ sessionID: String) -> String { "\(sessionID)/end" }

  /// Sends the session's draft, and clears it once the Mac has it: whole, or what of it was
  /// sent when the person wrote on meanwhile.
  func sendDraft(to sessionID: String) async {
    guard let sent = drafts[sessionID] else { return }
    let result = await perform(
      .send(sessionID: sessionID, text: sent), key: Self.composerKey(sessionID))
    guard case .sent? = result else { return }
    drafts[sessionID] = Self.rest(of: drafts[sessionID], after: sent)
  }

  /// Sends the answer or note written under `key`, and clears it once the Mac has it, less
  /// what was typed meanwhile.
  func sendReply(_ key: String, as body: (String) -> RequestBody) async {
    guard let sent = replies[key], await perform(body(sent), key: key) != nil else { return }
    replies[key] = Self.rest(of: replies[key], after: sent)
  }

  /// What was written on after `sent` went.
  private static func rest(of draft: String?, after sent: String) -> String? {
    guard let draft, draft.hasPrefix(sent) else { return draft }
    let rest = draft.dropFirst(sent.count).drop(while: \.isWhitespace)
    return rest.isEmpty ? nil : String(rest)
  }

  // MARK: - Teams

  static func teamKey(_ sessionID: String) -> String { "\(sessionID)/team" }
  /// Apart from the pick's, so that neither one's refusal outlives it under the other.
  static func teamLoadKey(_ sessionID: String) -> String { "\(sessionID)/team/load" }
  static func noteKey(_ sessionID: String, note: String? = nil) -> String {
    "\(sessionID)/note/\(note ?? "new")"
  }

  /// Asks for the team `sessionID` leads. The last of two asked wins: the caller cancels the
  /// one before.
  func loadTeam(_ sessionID: String) async {
    guard let connection else { return }
    let key = Self.teamLoadKey(sessionID)
    do {
      let result = try await connection.request(.team(sessionID: sessionID))
      guard isCurrent(connection), !Task.isCancelled else { return }
      switch result {
      case .team(let team):
        refusals[key] = nil
        teams[sessionID] = team
      case .refused(let sentence): refusals[key] = sentence
      default: break
      }
    } catch {
      guard isCurrent(connection), !Task.isCancelled, teams[sessionID] == nil else { return }
      refusals[key] = error.localizedDescription
    }
  }

  /// The teams a session can lead from here, and the one the Mac gives a new session; nil when
  /// it did not say.
  func teamChoices() async -> (teams: [WireTeamChoice], defaultID: String?)? {
    guard let connection,
      case .teams(let teams, let defaultID)? = try? await connection.request(.teams),
      isCurrent(connection)
    else { return nil }
    return (teams, defaultID)
  }

  /// Has `sessionID` lead `team`, nil for Solo, from its next message on.
  func setTeam(_ team: String?, of sessionID: String) async {
    let before = teams[sessionID]?.teamID
    teams[sessionID]?.teamID = team
    let result = await perform(
      .setTeam(sessionID: sessionID, teamID: team), key: Self.teamKey(sessionID))
    if result == nil, teams[sessionID]?.teamID == team { teams[sessionID]?.teamID = before }
  }

  func clearRefusal(_ key: String) { refusals[key] = nil }

  /// An answer from a notification's button, by `deadline`: nil once the Mac took it, else
  /// the sentence to tell the person. Wakes the connection and waits for it, but gives up at
  /// once on a Mac offline or a phone unpaired: neither comes back in seconds. A connection
  /// lost under it is tried again, when the Mac tells a write asked for twice.
  func answer(_ body: RequestBody, by deadline: ContinuousClock.Instant) async -> String? {
    let notSent = String(localized: "Not sent: open Drakar to answer.")
    guard !isDemo, let connection else { return notSent }
    await connection.wake()
    let writeID = body.happensOnce ? UUID().uuidString : nil
    // What to say when it ends without an answer: once sent, the Mac may well have it.
    var failure = notSent
    var sent = false
    while true {
      while status != .open {
        guard isCurrent(connection) else { return failure }
        switch status {
        case .macOffline, .unpaired: return failure
        default: break
        }
        guard ContinuousClock.now < deadline else { return failure }
        try? await Task.sleep(for: .milliseconds(100))
      }
      guard isCurrent(connection) else { return failure }
      if let refusal = writeRefusal { return refusal }
      let left = deadline - ContinuousClock.now
      guard left > .seconds(1) else { return failure }
      // The Mac that comes back can be an older one, which would do it twice.
      guard !sent || (writeID != nil && connection.macMinor >= 3) else { return failure }
      sent = true
      do {
        if case .refused(let sentence) = try await connection.request(
          body, writeID: writeID, timeout: left)
        {
          return sentence
        }
        return nil
      } catch {
        failure = String(localized: "Your Mac didn't confirm this. Open Drakar to check.")
        guard writeID != nil, connection.macMinor >= 3 else { return failure }
        try? await Task.sleep(for: .milliseconds(100))
      }
    }
  }

  /// The folders a session can start in, and the runner.
  func projects() async -> ([WireProject], WireRunner?) {
    guard let connection,
      case .projects(let projects, let runner)? = try? await connection.request(.projects),
      isCurrent(connection)
    else { return ([], nil) }
    return (projects, runner)
  }

  /// An Inbox item's key: its request, or what its session asks: its message, or its text from
  /// an older Mac, so that a reply left unsent to one ask does not answer the next.
  static func key(of item: WireAttention) -> String {
    if let noteID = item.noteID { return noteKey(item.session.id, note: noteID) }
    let ask = item.requestID ?? item.askID ?? "\(item.kind.rawValue)/\(item.text ?? "")"
    return "\(item.session.id)/\(ask)"
  }
}

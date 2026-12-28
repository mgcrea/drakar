import DrakarRemote
import Foundation
import Testing

@testable import DrakarMobile

@MainActor struct AppModelTests {
  private func page(_ text: String) -> ResponseResult {
    .page(Page(items: [Item(id: text, kind: .text, text: text)], hasEarlier: false))
  }

  /// A model that has asked `mac` for its first lists: from there, what is asked is the
  /// test's.
  private func model(on mac: StandInMac) async throws -> AppModel {
    let model = AppModel(connection: mac)
    try await settles { mac.asked.contains(.attention) }
    try await Task.sleep(for: .milliseconds(20))
    return model
  }

  // MARK: - Following

  /// Both tabs show the session: the one that comes to the front follows before the other
  /// lets go, and the Mac goes on sending.
  @Test func aSessionIsFollowedUntilItsLastViewerLeaves() async throws {
    let mac = StandInMac()
    mac.answer = { [page] in if case .follow = $0 { page("a") } else { .ok } }
    let model = try await model(on: mac)
    let (inbox, sessions) = (UUID(), UUID())

    await model.follow("s", for: inbox)?.value
    await model.follow("s", for: sessions)?.value
    model.unfollow("s", for: inbox)
    // Told twice, as a screen torn down after it disappeared.
    model.unfollow("s", for: inbox)
    try await Task.sleep(for: .milliseconds(50))
    #expect(mac.follows == 1)
    #expect(mac.unfollows == 0)

    model.unfollow("s", for: sessions)
    try await settles { mac.unfollows == 1 }
  }

  /// Left and opened again while the first page was on its way: the Mac answers only the last
  /// request, and the first timing out says nothing about it.
  @Test func anAnswerToAnEarlierFollowIsIgnored() async throws {
    let mac = StandInMac()
    mac.answer = { if case .follow = $0 { nil } else { .ok } }
    let model = try await model(on: mac)
    let (first, second) = (UUID(), UUID())

    let one = Task { await model.follow("s", for: first)?.value }
    try await settles { mac.waiting.count == 1 }
    model.unfollow("s", for: first)
    let two = Task { await model.follow("s", for: second)?.value }
    try await settles { mac.waiting.count == 2 }

    mac.settle(.failure(ConnectionError("The Mac didn't answer in time.")))
    await one.value
    #expect(model.transcripts["s"] == nil)
    mac.settle(.success(page("b")))
    await two.value
    #expect(model.transcripts["s"]?.items.map(\.text) == ["b"])
    #expect(model.transcripts["s"]?.error == nil)
  }

  /// Gone in the turn it came: nothing is left following, and nothing is asked.
  @Test func aScreenGoneAtOnceFollowsNothing() async throws {
    let mac = StandInMac()
    let model = try await model(on: mac)
    let viewer = UUID()
    let load = model.follow("s", for: viewer)
    model.unfollow("s", for: viewer)
    await load?.value
    #expect(mac.follows == 0)

    mac.become(.open)
    try await Task.sleep(for: .milliseconds(50))
    #expect(mac.follows == 0)
  }

  /// The Mac drops the page of a session left: the request's timeout is no failure to show.
  @Test func aPageGivenUpOnLeavesNoError() async throws {
    let mac = StandInMac()
    mac.answer = { if case .follow = $0 { nil } else { .ok } }
    let model = try await model(on: mac)
    let viewer = UUID()
    let load = model.follow("s", for: viewer)
    try await settles { mac.waiting.count == 1 }
    model.unfollow("s", for: viewer)
    mac.settle(.failure(ConnectionError("The Mac didn't answer in time.")))
    await load?.value
    #expect(model.transcripts["s"] == nil)
  }

  @Test func aConnectionThatOpensAgainFollowsWhatIsStillShown() async throws {
    let mac = StandInMac()
    mac.answer = { [page] in if case .follow = $0 { page("a") } else { .ok } }
    let model = try await model(on: mac)
    let (kept, left) = (UUID(), UUID())
    await model.follow("kept", for: kept)?.value
    await model.follow("left", for: left)?.value
    model.unfollow("left", for: left)

    mac.become(.connecting)
    mac.become(.open)
    try await settles { mac.follows == 3 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(mac.follows == 3)
    guard case .follow("kept", _)? = mac.asked.last else {
      Issue.record("\(String(describing: mac.asked.last))")
      return
    }
  }

  // MARK: - Drafts

  @Test func aDraftGoesOnlyOnceTheMacHasIt() async throws {
    let mac = StandInMac()
    let model = try await model(on: mac)
    model.drafts["s"] = "Fix it"

    mac.answer = { _ in .refused("No licence.") }
    await model.sendDraft(to: "s")
    #expect(model.drafts["s"] == "Fix it")
    #expect(model.refusals[AppModel.composerKey("s")] == "No licence.")

    mac.answer = { _ in .sent(queued: false) }
    await model.sendDraft(to: "s")
    #expect(model.drafts["s"] == nil)
    #expect(model.refusals[AppModel.composerKey("s")] == nil)
  }

  @Test func whatWasWrittenWhileSendingStays() async throws {
    let mac = StandInMac()
    let model = try await model(on: mac)
    mac.answer = { if case .send = $0 { nil } else { .ok } }

    model.drafts["s"] = "Fix it"
    let sending = Task { await model.sendDraft(to: "s") }
    try await settles { mac.waiting.count == 1 }
    model.drafts["s"] = "Fix it\nThen test it"
    // On its own key: a message on its way does not hold back Stop.
    let stopped = await model.perform(.stop(sessionID: "s"), key: AppModel.turnKey("s"))
    #expect(stopped == .ok)
    mac.settle(.success(.sent(queued: false)))
    await sending.value
    #expect(model.drafts["s"] == "Then test it")
  }

  // MARK: - A write the Mac never answered

  private let silence = ConnectionError("The Mac didn't answer in time.")

  /// Sends the draft and has the Mac say nothing.
  private func sendUnanswered(_ model: AppModel, on mac: StandInMac) async throws {
    mac.answer = { if case .send = $0 { nil } else { .ok } }
    let sending = Task { await model.sendDraft(to: "s") }
    try await settles { mac.waiting.count == 1 }
    mac.settle(.failure(silence))
    await sending.value
    mac.answer = { _ in .sent(queued: false) }
  }

  @Test func theSameDraftSentAgainIsTheSameWrite() async throws {
    let mac = StandInMac()
    let model = try await model(on: mac)
    model.drafts["s"] = "Push it"
    try await sendUnanswered(model, on: mac)
    let first = try #require(mac.writeIDs.last ?? nil)
    #expect(model.drafts["s"] == "Push it")

    await model.sendDraft(to: "s")
    #expect(mac.writeIDs.last == first)
    #expect(model.drafts["s"] == nil)

    // Answered: the same words are another message now.
    model.drafts["s"] = "Push it"
    await model.sendDraft(to: "s")
    #expect(mac.writeIDs.last != first)
  }

  /// Cleared and written again, or written on, it answers something else.
  @Test func aRewrittenDraftIsAnotherWrite() async throws {
    let mac = StandInMac()
    let model = try await model(on: mac)
    model.drafts["s"] = "Yes"
    try await sendUnanswered(model, on: mac)
    let first = mac.writeIDs.last
    model.drafts["s"] = ""
    model.drafts["s"] = "Yes"
    await model.sendDraft(to: "s")
    #expect(mac.writeIDs.last != first)
  }

  /// Written again before the phone knew there was no answer: another message too.
  @Test func aDraftRewrittenOnItsWayIsAnotherWrite() async throws {
    let mac = StandInMac()
    let model = try await model(on: mac)
    mac.answer = { if case .send = $0 { nil } else { .ok } }
    model.drafts["s"] = "Yes"
    let sending = Task { await model.sendDraft(to: "s") }
    try await settles { mac.waiting.count == 1 }
    let first = mac.writeIDs.last
    model.drafts["s"] = ""
    model.drafts["s"] = "Yes"
    mac.settle(.failure(silence))
    await sending.value
    mac.answer = { _ in .sent(queued: false) }
    await model.sendDraft(to: "s")
    #expect(mac.writeIDs.last != first)
  }

  /// Never answered, but there in the session since: it went, and its draft with it.
  @Test func aMessageItsSessionShowsIsSettled() async throws {
    let mac = StandInMac()
    let model = try await model(on: mac)
    let key = AppModel.composerKey("s")
    let earlier = Item(id: "prompt#1", kind: .prompt, text: "Continue")
    mac.answer = {
      if case .follow = $0 {
        .page(Page(items: [earlier], hasEarlier: false, isRunning: false))
      } else {
        .ok
      }
    }
    await model.follow("s", for: UUID())?.value
    #expect(model.transcripts["s"]?.items == [earlier])
    model.drafts["s"] = "Continue "
    try await sendUnanswered(model, on: mac)
    // The one before in the same words is not it.
    #expect(model.drafts["s"] == "Continue ")
    #expect(model.refusals[key] != nil)

    mac.onEvent?(
      .items(
        sessionID: "s", upserted: [Item(id: "prompt#2", kind: .prompt, text: "Continue")],
        removed: [], isRunning: true))
    #expect(model.drafts["s"] == nil)
    #expect(model.refusals[key] == nil)
  }

  @Test func aStartAskedForAgainIsTheSameAndStopNamesNone() async throws {
    let mac = StandInMac()
    let model = try await model(on: mac)
    let start = RequestBody.start(WireStart(folder: "/w", prompt: "Go"))
    mac.answer = { if case .start = $0 { nil } else { .ok } }
    let starting = Task { await model.perform(start, key: "new") }
    try await settles { mac.waiting.count == 1 }
    mac.settle(.failure(silence))
    _ = await starting.value
    let first = try #require(mac.writeIDs.last ?? nil)
    mac.answer = { _ in .started(sessionID: "s-new") }
    #expect(await model.perform(start, key: "new") == .started(sessionID: "s-new"))
    #expect(mac.writeIDs.last == first)

    await model.perform(.stop(sessionID: "s"), key: AppModel.turnKey("s"))
    #expect(mac.writeIDs.last == .some(nil))
  }

  /// From a notification, the connection lost under the answer is tried again, once more under
  /// the same id, unless the Mac would do it twice.
  @Test func aNotificationsAnswerIsTriedAgainUnderItsID() async throws {
    let body = RequestBody.send(sessionID: "s", text: "Yes", askID: "m")
    for minor in [3, 2] {
      let mac = StandInMac()
      mac.macMinor = minor
      let model = try await model(on: mac)
      mac.answer = { _ in nil }
      let asked = mac.asked.count
      let answering = Task { await model.answer(body, by: .now + .seconds(10)) }
      try await settles { mac.waiting.count == 1 }
      mac.settle(.failure(ConnectionError("Reconnecting.")))
      if minor == 3 {
        try await settles { mac.waiting.count == 1 }
        mac.settle(.success(.sent(queued: false)))
        #expect(await answering.value == nil)
        #expect(mac.asked.count == asked + 2)
        #expect(mac.writeIDs.last == mac.writeIDs[asked])
      } else {
        // It may have gone: "not sent" would have the person send it twice.
        #expect(await answering.value?.contains("didn't confirm") == true)
        #expect(mac.asked.count == asked + 1)
      }
    }
  }

  /// The Mac that comes back is an older one, which would do it twice.
  @Test func aNotificationsAnswerIsNotTriedAgainWithAnOlderMac() async throws {
    let mac = StandInMac()
    let model = try await model(on: mac)
    mac.answer = { _ in nil }
    let asked = mac.asked.count
    let answering = Task {
      await model.answer(.send(sessionID: "s", text: "Yes"), by: .now + .seconds(10))
    }
    try await settles { mac.waiting.count == 1 }
    mac.become(.connecting)
    mac.settle(.failure(ConnectionError("Reconnecting.")))
    try await Task.sleep(for: .milliseconds(150))
    mac.macMinor = 2
    mac.become(.open)
    #expect(await answering.value?.contains("didn't confirm") == true)
    #expect(mac.asked[asked...].filter { if case .send = $0 { true } else { false } }.count == 1)
  }

  // MARK: - Teams

  /// The row's mark says that the team moved, and what is shown is replaced by the answer.
  @Test func aTeamIsShownAsTheMacLastSaidIt() async throws {
    let mac = StandInMac()
    let model = try await model(on: mac)
    mac.answer = { if case .team = $0 { .refused("This session leads no team.") } else { .ok } }
    await model.loadTeam("s")
    #expect(model.teams["s"] == nil)
    #expect(model.refusals[AppModel.teamLoadKey("s")] == "This session leads no team.")

    mac.answer = { if case .team = $0 { .team(WireTeam(teamID: "docs")) } else { .ok } }
    await model.loadTeam("s")
    #expect(model.teams["s"]?.teamID == "docs")
    #expect(model.refusals[AppModel.teamLoadKey("s")] == nil)

    // Its window closed and opened again: what the Mac refused meanwhile goes too.
    mac.answer = { _ in .refused("Gone.") }
    await model.loadTeam("s")
    #expect(model.refusals[AppModel.teamLoadKey("s")] == "Gone.")
    mac.answer = { if case .team = $0 { .team(WireTeam(teamID: "docs")) } else { .ok } }
    await model.loadTeam("s")
    #expect(model.refusals[AppModel.teamLoadKey("s")] == nil)
  }

  @Test func aTeamTheMacRefusesIsPutBack() async throws {
    let mac = StandInMac()
    let model = try await model(on: mac)
    mac.answer = {
      switch $0 {
      case .team: .team(WireTeam(teamID: "docs"))
      case .setTeam: .refused("That team isn't there any more.")
      default: .ok
      }
    }
    await model.loadTeam("s")
    await model.setTeam("build", of: "s")
    #expect(model.teams["s"]?.teamID == "docs")
    #expect(model.refusals[AppModel.teamKey("s")] == "That team isn't there any more.")

    mac.answer = { _ in .ok }
    await model.setTeam(nil, of: "s")
    #expect(model.teams["s"] != nil)
    #expect(model.teams["s"]?.teamID == nil)
    #expect(mac.asked.last == .setTeam(sessionID: "s", teamID: nil))
  }

  @Test func anAnswerToATeammateStaysUntilTheMacHasIt() async throws {
    let mac = StandInMac()
    let model = try await model(on: mac)
    let key = AppModel.noteKey("s", note: "n")
    let answer = { RequestBody.answerNote(sessionID: "s", noteID: "n", text: $0) }
    model.replies[key] = "The new one"

    mac.answer = { _ in .refused("That question no longer waits for an answer.") }
    await model.sendReply(key, as: answer)
    #expect(model.replies[key] == "The new one")
    #expect(model.refusals[key] == "That question no longer waits for an answer.")

    mac.answer = { if case .answerNote = $0 { nil } else { .ok } }
    let sending = Task { await model.sendReply(key, as: answer) }
    try await settles { mac.waiting.count == 1 }
    model.replies[key] = "The new one\nNot the old"
    mac.settle(.success(.ok))
    await sending.value
    #expect(model.replies[key] == "Not the old")
    #expect(mac.asked.last == .answerNote(sessionID: "s", noteID: "n", text: "The new one"))
  }

  /// What is written to one ask is not the next one's, a teammate's or the session's own.
  @Test func eachAskHasItsOwnKey() {
    let session = WireSession(id: "s", agent: .claude, folder: "/w", state: .idle, place: .window)
    func item(_ note: String?, _ text: String = "Go on?") -> WireAttention {
      WireAttention(
        session: session, kind: .askedInText, text: text, noteID: note, answerable: true)
    }
    #expect(AppModel.key(of: item("a")) != AppModel.key(of: item("b")))
    #expect(AppModel.key(of: item("a")) == AppModel.noteKey("s", note: "a"))
    #expect(AppModel.key(of: item(nil)) == AppModel.key(of: item(nil)))
    #expect(AppModel.key(of: item(nil)) != AppModel.key(of: item(nil, "Delete it?")))
    // The same words in a later message are another ask.
    func ask(_ id: String) -> WireAttention {
      WireAttention(
        session: session, kind: .askedInText, text: "Go on?", askID: id, answerable: true)
    }
    #expect(AppModel.key(of: ask("m1")) != AppModel.key(of: ask("m2")))
  }

  // MARK: - Retry

  @Test func retryWakesAConnectionThatWaits() async throws {
    let mac = StandInMac(status: .relayUnreachable("No network."))
    mac.answer = {
      if case .sessions = $0 { .sessions(DemoMacConnection.sessions) } else { .attention([]) }
    }
    let model = AppModel(connection: mac)
    #expect(model.sessions.isEmpty)

    mac.wakesTo = .open
    await model.retry()
    #expect(mac.wakes == 1)
    #expect(model.sessions == DemoMacConnection.sessions)
  }

  // MARK: - Pairing

  private var code: URL {
    PairingCode(
      relayHost: "relay.example", macID: .random(), macPublicKey: StaticPrivateKey().publicKey
    ).url
  }

  @Test func aCancelledPairingSaysNothing() async throws {
    let model = AppModel(connection: StandInMac())
    model.claim = { _, _ in
      try await Task.sleep(for: .seconds(60))
      throw ConnectionError("Too late.")
    }
    let pairing = Task { await model.pair(with: code) }
    try await settles { model.isPairing }
    model.cancelPairing()
    await pairing.value
    #expect(!model.isPairing)
    #expect(model.pairingError == nil)
  }

  /// The Mac's yes and Cancel crossed: what the phone showed stays.
  @Test func aPairingAcceptedAfterCancelIsNotTaken() async throws {
    let mac = StandInMac()
    let model = AppModel(connection: mac)
    model.drafts["s"] = "Kept"
    model.claim = { code, _ in
      try? await Task.sleep(for: .seconds(60))
      return PhonePairing(
        relayHost: code.relayHost, macID: code.macID,
        macPublicKey: code.macPublicKey.rawRepresentation, macName: "New", deviceID: .random(),
        deviceToken: "t", deviceKey: StaticPrivateKey().rawRepresentation)
    }
    let pairing = Task { await model.pair(with: code) }
    try await settles { model.isPairing }
    model.cancelPairing()
    await pairing.value
    #expect(model.macName == "Stand-in")
    #expect(model.drafts["s"] == "Kept")
  }

  @Test func aFailedPairingSaysWhy() async throws {
    let model = AppModel(connection: StandInMac())
    model.claim = { _, _ in throw ConnectionError("Too late.") }
    await model.pair(with: code)
    #expect(!model.isPairing)
    #expect(model.pairingError == "Too late.")
  }
}

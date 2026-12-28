import Foundation
import Testing

@testable import DrakarRemote

/// Wire minor 1: pending requests, the writes, and what the phone builds before sending.
@Suite("Writes")
struct WritesTests {
  private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
    try JSONDecoder.wire.decode(T.self, from: JSONEncoder.wire.encode(value))
  }

  static let session = WireSession(
    id: "s-1", title: "Fix the build", agent: .claude, folder: "/w/app", state: .waiting,
    place: .window)

  static let pendings: [WirePending] = [
    .permission(
      WirePermission(
        tool: "Edit", target: "a.swift", diff: [DiffLine(kind: .added, text: "x")],
        diffLinesLeft: 12, suggestions: [.init(id: 0, label: "Allow Edit for this session")])),
    .permission(WirePermission(tool: "ExitPlanMode", isPlan: true, plan: "# Plan\n1. Fix")),
    .permission(WirePermission(tool: "Trust folder", isFolderTrust: true)),
    .question([
      WireQuestion(
        question: "Which?", header: "Pick", options: [.init(label: "A", description: "first")],
        multiSelect: true)
    ]),
    .form(
      WireForm(
        server: "github", message: "Pick a repo",
        fields: [
          WireFormField(
            key: "repo", title: "Repository", kind: .choice,
            options: [.init(value: "d", title: "Drakar")], isRequired: true,
            initial: .picks(["d"])),
          WireFormField(key: "token", title: "Token", kind: .text, isSecret: true),
        ])),
    .form(WireForm(server: "auth", message: "Sign in", link: "https://example.com")),
  ]

  @Test func everyPendingSurvivesEncoding() throws {
    for pending in Self.pendings {
      let attention = WireAttention(
        session: Self.session, kind: .permission, requestID: "r1", answerable: true,
        pending: pending)
      #expect(try roundTrip(attention) == attention)
    }
  }

  @Test func everyWriteSurvivesEncoding() throws {
    let bodies: [RequestBody] = [
      .send(sessionID: "s-1", text: "Go on"),
      .send(sessionID: "s-1", text: "Yes", askID: "m-1"),
      .stop(sessionID: "s-1"),
      .sendNow(sessionID: "s-1"),
      .takeIntoWindow(sessionID: "s-1"),
      .end(sessionID: "s-1"),
      .answerPermission(
        sessionID: "s-1", requestID: "r1", verdict: .allow, always: [0], message: nil,
        interrupt: false),
      .answerPermission(
        sessionID: "s-1", requestID: "r1", verdict: .deny, always: [], message: "No",
        interrupt: true),
      .answerQuestion(sessionID: "s-1", requestID: "r2", answers: ["Which?": "A, B"]),
      .answerForm(
        sessionID: "s-1", requestID: "r3", action: .accept,
        values: ["repo": .picks(["d"]), "ok": .flag(true), "n": .text("3")]),
      .start(WireStart(folder: "/w/app", agent: .codex, mode: .plan, prompt: "Hi")),
    ]
    for (index, body) in bodies.enumerated() {
      for writeID in [nil, "w-1"] {
        let message = Message.request(Request(id: UInt32(index), body: body, writeID: writeID))
        #expect(try roundTrip(message) == message)
      }
    }
    for result: ResponseResult in [.sent(queued: true), .started(sessionID: "s-2")] {
      let message = Message.response(Response(id: 1, result: result))
      #expect(try roundTrip(message) == message)
    }
  }

  /// A minor-0 Mac's attention has no `pending`; a kind from a later Mac is `.unknown`.
  @Test func olderAndNewerMacsStillDecode() throws {
    let old = Data(
      #"{"session":{"id":"s","agent":"claude","folder":"/w","state":"idle","place":"window","followedOnly":false,"readOnly":false},"kind":"permission","answerable":true}"#
        .utf8)
    #expect(try JSONDecoder.wire.decode(WireAttention.self, from: old).pending == nil)
    let newer = Data(#"{"type":"hologram","hologram":{}}"#.utf8)
    #expect(try JSONDecoder.wire.decode(WirePending.self, from: newer) == .unknown("hologram"))
  }

  /// A phone from before minor 3 names neither its writes nor the ask it replies to.
  @Test func anOlderPhonesWriteStillDecodes() throws {
    let old = Data(#"{"id":4,"body":{"type":"send","sessionID":"s","text":"Go on"}}"#.utf8)
    #expect(
      try JSONDecoder.wire.decode(Request.self, from: old)
        == Request(id: 4, body: .send(sessionID: "s", text: "Go on")))
  }

  /// Asked again, Stop must act again: on the turn that runs by then.
  @Test func whatSteersIsNotDoneOnce() {
    #expect(RequestBody.send(sessionID: "s", text: "x").happensOnce)
    #expect(RequestBody.start(WireStart(folder: "/w", prompt: "x")).happensOnce)
    #expect(RequestBody.postNote(sessionID: "s", member: nil, text: "x").happensOnce)
    for body in [RequestBody.stop(sessionID: "s"), .sendNow(sessionID: "s"), .end(sessionID: "s")] {
      #expect(!body.happensOnce)
    }
  }

  @Test func onlyWorkIsSwitchedAsWork() {
    #expect(RequestBody.send(sessionID: "s", text: "x").sendsWork)
    #expect(RequestBody.start(WireStart(folder: "/w", prompt: "x")).sendsWork)
    #expect(
      !RequestBody.answerQuestion(sessionID: "s", requestID: "r", answers: [:]).sendsWork)
    #expect(!RequestBody.takeIntoWindow(sessionID: "s").sendsWork)
  }

  // MARK: - ItemList

  private func item(_ id: String, _ kind: Item.Kind = .text, _ text: String = "") -> Item {
    Item(id: id, kind: kind, text: text)
  }

  @Test func aGrowingItemIsReplacedInPlace() {
    var list = ItemList(items: [item("a"), item("b", .text, "Hel")])
    list.apply(upserted: [item("b", .text, "Hello")], removed: [], isRunning: true)
    #expect(list.items.map(\.text) == ["", "Hello"])
    #expect(list.isRunning)
  }

  @Test func aNewEntryGoesBeforeTheQueuedPrompts() {
    var list = ItemList(items: [item("a"), item("queued-1", .queued)])
    list.apply(upserted: [item("b"), item("queued-2", .queued)], removed: [], isRunning: true)
    #expect(list.items.map(\.id) == ["a", "b", "queued-1", "queued-2"])
    #expect(list.queued.map(\.id) == ["queued-1", "queued-2"])
  }

  @Test func aRemovedItemGoes() {
    var list = ItemList(items: [item("a"), item("queued-1", .queued)])
    list.apply(upserted: [item("prompt-1", .prompt)], removed: ["queued-1"], isRunning: true)
    #expect(list.items.map(\.id) == ["a", "prompt-1"])
  }

  @Test func anEarlierPageGoesAboveWithoutRepeats() {
    var list = ItemList(items: [item("c"), item("d")], hasEarlier: true)
    list.prepend(Page(items: [item("a"), item("b"), item("c")], hasEarlier: false))
    #expect(list.items.map(\.id) == ["a", "b", "c", "d"])
    #expect(!list.hasEarlier)
  }

  // MARK: - Drafts

  static let which = WireQuestion(
    question: "Which?", options: [.init(label: "A"), .init(label: "B")], multiSelect: true)
  static let why = WireQuestion(
    question: "Why?", options: [.init(label: "Speed")], multiSelect: false)

  @Test func aQuestionDraftIsCompleteOnlyOnceEachIsAnswered() {
    var draft = QuestionDraft(questions: [Self.which, Self.why])
    draft.pick("B", for: Self.which)
    draft.pick("A", for: Self.which)
    #expect(draft.answers == nil)
    draft.write("Because", for: Self.why)
    #expect(draft.answers == ["Which?": "A, B", "Why?": "Because"])
  }

  @Test func aSingleChoicePickReplacesTheOwnText() {
    var draft = QuestionDraft(questions: [Self.why])
    draft.write("Because", for: Self.why)
    draft.pick("Speed", for: Self.why)
    #expect(draft.answers == ["Why?": "Speed"])
  }

  @Test func aFormDraftStartsFromItsInitialValuesAndChecksWhatItCan() throws {
    guard case .form(let form) = Self.pendings[4] else { return }
    var draft = FormDraft(form: form)
    #expect(draft.values["repo"] == .picks(["d"]))
    #expect(draft.problem == nil)
    draft.values["repo"] = .picks([])
    #expect(draft.problem?.field.key == "repo")
    let numbers = WireForm(
      server: "s", message: "",
      fields: [WireFormField(key: "n", title: "N", kind: .integer, isRequired: true)])
    var counted = FormDraft(form: numbers)
    counted.values["n"] = .text("2.5")
    #expect(counted.problem?.sentence == "Enter a whole number.")
    counted.values["n"] = .text("3")
    #expect(counted.problem == nil)
    #expect(counted.sendable == ["n": .text("3")])
  }
}

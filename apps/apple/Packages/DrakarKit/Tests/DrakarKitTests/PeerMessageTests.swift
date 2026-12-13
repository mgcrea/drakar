import DrakarKit
import Foundation
import Testing

/// A message from another session that Claude Code held for the person's review
/// (`system/peer_message_hold`), shaped as 2.1.346's schema describes it.
@Suite("Held messages from other sessions")
struct PeerMessageTests {

  private static func frame(
    state: String = "held", hold: String = "h-1", uuid: String = "m-1",
    cause: String? = "mode-mismatch", canDeliver: Bool = true, preview: Bool = true,
    outcome: String? = nil, scope: String? = "mine", sessionClass: String? = "asks"
  ) -> String {
    var fields = [
      #""type":"system""#, #""subtype":"peer_message_hold""#, #""state":"\#(state)""#,
      #""hold_id":"\#(hold)""#, #""message_uuid":"\#(uuid)""#, #""from":"drakar (pid 42)""#,
      #""from_name":"reviewer\u0007""#, #""verified_pid":42"#,
      #""can_deliver":\#(canDeliver)"#,
    ]
    if let cause { fields.append(#""cause":"\#(cause)""#) }
    if let scope { fields.append(#""always_scope":"\#(scope)""#) }
    if let sessionClass { fields.append(#""session_class":"\#(sessionClass)""#) }
    if let outcome { fields.append(#""outcome":"\#(outcome)""#) }
    if preview {
      fields.append(#""preview":{"text":"Run the tests","is_whole":true,"total_chars":13}"#)
    }
    return "{\(fields.joined(separator: ","))}"
  }

  private func events(_ line: String) throws -> [AgentEvent] {
    var translator = ClaudeTranslator()
    return translator.translate(try StreamMessage(line: Data(line.utf8)), at: nil)
      .filter { if case .retrying = $0 { false } else { true } }
  }

  private func apply(_ lines: [String], to transcript: inout Transcript) throws {
    for line in lines {
      for event in try events(line) { transcript.apply(event) }
    }
  }

  private func text(_ message: ClientMessage) throws -> String {
    String(decoding: try message.line(), as: UTF8.self)
  }

  private func notices(_ transcript: Transcript) -> [String] {
    transcript.entries.compactMap { if case .notice(let text) = $0.kind { text } else { nil } }
  }

  @Test func decodesTheFrame() throws {
    let message = try StreamMessage(line: Data(Self.frame().utf8))
    guard case .system(.peerMessageHold(let hold)) = message else {
      Issue.record("not a held message: \(message)")
      return
    }
    #expect(hold.state == .held)
    #expect(hold.holdID == "h-1")
    #expect(hold.verifiedPID == 42)
    #expect(hold.preview == .init(text: "Run the tests", isWhole: true, totalChars: 13))
    #expect(hold.isAnswerable)
    #expect(hold.offersAlways)
    // The bell the sender put in its name is not shown.
    #expect(hold.sender == "drakar (pid 42) (calls itself @reviewer)")
  }

  @Test func encodesTheRequests() throws {
    #expect(
      try text(.setPeerDelivery(requestID: "peers-1", .watching(true)))
        == #"{"request":{"shows_held_messages":true,"subtype":"set_peer_delivery"},"request_id":"peers-1","type":"control_request"}"#
        + "\n")
    #expect(
      try text(.setPeerDelivery(requestID: "peers-2", .endAlways))
        == #"{"request":{"session":null,"subtype":"set_peer_delivery"},"request_id":"peers-2","type":"control_request"}"#
        + "\n")
    #expect(
      try text(.setPeerDelivery(requestID: "peers-3", .read))
        == #"{"request":{"subtype":"set_peer_delivery"},"request_id":"peers-3","type":"control_request"}"#
        + "\n")
    #expect(
      try text(.decideHeldPeerMessage(requestID: "held-1", holdID: "h-1", .drop))
        == #"{"request":{"decision":"drop","hold_id":"h-1","subtype":"decide_held_peer_message"},"request_id":"held-1","type":"control_request"}"#
        + "\n")
    #expect(
      try text(
        .decideHeldPeerMessage(
          requestID: "held-2", holdID: "h-1", .alwaysInSession(scope: "mine", madeIn: "asks")))
        == #"{"request":{"always":{"made_in":"asks","scope":"mine"},"decision":"deliver","hold_id":"h-1","subtype":"decide_held_peer_message"},"request_id":"held-2","type":"control_request"}"#
        + "\n")
  }

  /// A process started again for the conversation is given its always choice back.
  @Test func encodesTheChoiceCarriedOver() throws {
    #expect(
      try text(
        .setPeerDelivery(
          requestID: "peers-4",
          .watchingKeeping(.init(scope: "mine", madeIn: "prompting", sessionID: "s-1"))))
        == #"{"request":{"session":{"made_in":"prompting","scope":"mine","session_id":"s-1"},"shows_held_messages":true,"subtype":"set_peer_delivery"},"request_id":"peers-4","type":"control_request"}"#
        + "\n")
  }

  @Test func readsTheAlwaysDeliverChoice() throws {
    let on = try JSONValue.parse(
      Data(#"{"always_deliver":{"session":{"scope":"any","paused":true,"session_id":"s"}}}"#.utf8))
    #expect(AlwaysDeliver.session(inReply: on) == AlwaysDeliver(scope: "any", paused: true))
    let off = try JSONValue.parse(Data(#"{"always_deliver":{"session":null}}"#.utf8))
    #expect(AlwaysDeliver.session(inReply: off) == nil)
  }

  /// It wants the person, but does not hold up a turn: the turn goes on without it.
  @Test func waitsForReviewWithoutHoldingUpTheTurn() throws {
    var transcript = Transcript()
    transcript.apply(.turnStarted)
    try apply([Self.frame()], to: &transcript)
    #expect(transcript.pendingPeerMessages.map(\.holdID) == ["h-1"])
    #expect(!transcript.isWaitingOnPerson)
    #expect(transcript.waitingCount == 0)
    #expect(transcript.attentionCount == 1)
    #expect(transcript.status.pendingPeerMessages.count == 1)
    #expect(!transcript.status.isWaitingOnPerson)
    // A turn's end leaves it waiting, unlike a permission.
    transcript.apply(.turnEnded(TurnSummary(outcome: .completed)))
    #expect(transcript.pendingPeerMessages.count == 1)
    #expect(
      notices(transcript) == [
        "Held a message from drakar (pid 42) (calls itself @reviewer) for your review."
      ])
  }

  @Test func leavesOnceReleasedOrDropped() throws {
    var transcript = Transcript()
    try apply([Self.frame(), Self.frame(state: "released", preview: false)], to: &transcript)
    #expect(transcript.pendingPeerMessages.isEmpty)
    #expect(notices(transcript).last?.hasPrefix("Released the held message from drakar") == true)

    try apply(
      [
        Self.frame(hold: "h-2", uuid: "m-2"),
        Self.frame(state: "dropped", hold: "h-2", uuid: "m-2", preview: false, outcome: "denied"),
      ], to: &transcript)
    #expect(transcript.pendingPeerMessages.isEmpty)
    #expect(notices(transcript).last?.hasSuffix("without delivering it: you denied it.") == true)
  }

  /// The extension says nothing of a hold whose cause is `mode-unknown`, so nothing of its
  /// release either.
  @Test func aQuietHoldIsQuietlyReleased() throws {
    var transcript = Transcript()
    try apply(
      [
        Self.frame(cause: "mode-unknown", canDeliver: false, preview: false),
        Self.frame(state: "released", preview: false),
      ], to: &transcript)
    #expect(notices(transcript).isEmpty)
    #expect(transcript.pendingPeerMessages.isEmpty)
  }

  /// A hold the person cannot answer here says why, not "for your review".
  @Test func aHoldWithNoCardSaysWhy() throws {
    var transcript = Transcript()
    try apply(
      [Self.frame(cause: "managed-setting", canDeliver: false, preview: false)], to: &transcript)
    #expect(transcript.pendingPeerMessages.isEmpty)
    #expect(notices(transcript).first?.contains("Your organization set") == true)

    var queued = Transcript()
    try apply([Self.frame(cause: nil, canDeliver: false, preview: false)], to: &queued)
    #expect(notices(queued).first?.hasSuffix("the messages ahead of it.") == true)
  }

  @Test func anAnswerThatTookRemovesTheCard() {
    var transcript = Transcript()
    transcript.apply(
      .peerMessage(
        PeerMessageHold(
          state: .held, holdID: "h-1", canDeliver: true,
          preview: .init(text: "x", isWhole: true, totalChars: 1))))
    transcript.apply(.peerMessageAnswered(.init(holdID: "h-1", outcome: nil, error: "busy")))
    #expect(transcript.pendingPeerMessages.count == 1)
    transcript.apply(.peerMessageAnswered(.init(holdID: "h-1", outcome: "delivered")))
    #expect(transcript.pendingPeerMessages.isEmpty)
  }

  @Test func goesWithTheProcess() throws {
    var transcript = Transcript()
    try apply([Self.frame()], to: &transcript)
    transcript.apply(.alwaysDeliver(AlwaysDeliver(scope: "mine", paused: false)))
    #expect(transcript.status.alwaysDeliver != nil)
    transcript.processExited()
    #expect(transcript.pendingPeerMessages.isEmpty)
    #expect(transcript.alwaysDeliver == nil)
    // The CLI says nothing of a hold it lost with its process: the transcript does.
    #expect(
      notices(transcript).last?.hasPrefix("A held message from another session was dropped") == true
    )
  }
}

import Foundation
import Testing

@testable import DrakarRemote

/// Wire minor 2: the team a session leads, its notes, and a teammate's question answered from
/// the Inbox or a notification.
@Suite("Teams")
struct TeamTests {
  private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
    try JSONDecoder.wire.decode(T.self, from: JSONEncoder.wire.encode(value))
  }

  static let team = WireTeam(
    teamID: "t-1",
    members: [
      WireTeamMember(id: "m-1", sessionID: "s-2", title: "Reviewer", agent: .codex, role: "review"),
      WireTeamMember(id: "m-2", title: "Starting", agent: .claude),
    ],
    waiting: [
      WireTeamNote(
        id: "n-1", kind: .question, sender: "Reviewer", senderID: "m-1", recipients: "Lead",
        text: "Which API?", date: Date(timeIntervalSince1970: 1_800_000_000))
    ],
    recent: [
      WireTeamNote(
        id: "n-0", kind: .directive, sender: "You", recipients: "2 members", text: "Use v2",
        date: Date(timeIntervalSince1970: 1_799_999_000), outcome: .dismissed)
    ])

  @Test func everyRequestAndAnswerSurvivesEncoding() throws {
    let bodies: [RequestBody] = [
      .teams,
      .team(sessionID: "s-1"),
      .setTeam(sessionID: "s-1", teamID: "t-1"),
      .setTeam(sessionID: "s-1", teamID: nil),
      .postNote(sessionID: "s-1", member: "m-1", text: "Use v2"),
      .postNote(sessionID: "s-1", member: nil, text: "Use v2"),
      .answerNote(sessionID: "s-1", noteID: "n-1", text: "The new one"),
      .dismissNote(sessionID: "s-1", noteID: "n-1"),
      .start(WireStart(folder: "/w", prompt: "Go", teamID: "t-1")),
    ]
    for (index, body) in bodies.enumerated() {
      let message = Message.request(Request(id: UInt32(index), body: body))
      #expect(try roundTrip(message) == message)
    }
    let choice = WireTeamChoice(
      id: "t-1", name: "Docs",
      roles: [.init(name: "review", isAlways: true, workers: ["claude/opus", "codex/default"])])
    let results: [ResponseResult] = [
      .teams([choice], defaultID: "t-1"), .teams([], defaultID: nil), .team(Self.team),
      .team(WireTeam()),
    ]
    for result in results {
      let message = Message.response(Response(id: 1, result: result))
      #expect(try roundTrip(message) == message)
    }
  }

  /// What changes a team or writes to one is the Send work switch's; reading it is not.
  @Test func theWritesAreSwitchedAsWork() {
    #expect(RequestBody.setTeam(sessionID: "s", teamID: nil).sendsWork)
    #expect(RequestBody.postNote(sessionID: "s", member: nil, text: "x").sendsWork)
    #expect(RequestBody.answerNote(sessionID: "s", noteID: "n", text: "x").sendsWork)
    #expect(RequestBody.dismissNote(sessionID: "s", noteID: "n").sendsWork)
    #expect(!RequestBody.teams.sendsWork)
    #expect(!RequestBody.team(sessionID: "s").sendsWork)
  }

  /// A minor-1 Mac's row and item have none of it; a later Mac's kinds are `.unknown`.
  @Test func olderAndNewerMacsStillDecode() throws {
    let row =
      #"{"id":"s","agent":"claude","folder":"/w","state":"idle","place":"window","followedOnly":false,"readOnly":false}"#
    #expect(try JSONDecoder.wire.decode(WireSession.self, from: Data(row.utf8)).team == nil)
    let item = #"{"session":\#(row),"kind":"askedInText","answerable":true}"#
    #expect(try JSONDecoder.wire.decode(WireAttention.self, from: Data(item.utf8)).noteID == nil)

    let encoded = try #require(
      String(data: JSONEncoder.wire.encode(Self.team), encoding: .utf8))
    let newer =
      encoded
      .replacingOccurrences(of: #""question""#, with: #""poll""#)
      .replacingOccurrences(of: #""dismissed""#, with: #""merged""#)
    #expect(newer != encoded)
    let team = try JSONDecoder.wire.decode(WireTeam.self, from: Data(newer.utf8))
    #expect(team.waiting.first?.kind == .unknown)
    #expect(team.recent.first?.outcome == .unknown)
  }

  @Test func aTeamWithoutANameIsSoloOnlyOnceItsWorkersAreGone() {
    #expect(WireTeamMark().isSolo)
    #expect(!WireTeamMark(name: "Docs").isSolo)
    #expect(!WireTeamMark(workers: 1).isSolo)
  }

  /// A teammate's question in a notification: its Reply goes to the notes, not to the lead.
  @Test func aNotificationsReplyAnswersTheTeammate() throws {
    let alert = PushAlert(
      kind: .ask, sessionID: "s-1", noteID: "n-1", project: "drakar", title: "Fix it",
      body: "Reviewer asks: Which API?", actions: [.reply], inboxCount: 1,
      sent: Date(timeIntervalSince1970: 1_800_000_000))
    #expect(try roundTrip(alert) == alert)
    let info = PushContent(alert).userInfo
    #expect(
      PushAnswer.request(action: "reply", userInfo: info, text: " The new one ")
        == .answerNote(sessionID: "s-1", noteID: "n-1", text: "The new one"))
  }

  /// It goes once its own question is settled, whatever else the lead's session asks.
  @Test func aTeammatesNotificationGoesWithItsQuestion() {
    let session = WireSession(
      id: "s-1", agent: .claude, folder: "/p", state: .idle, place: .window)
    let delivered: [(id: String, userInfo: [AnyHashable: Any])] = [
      ("waits", ["session": "s-1", "kind": "ask", "note": "n-2"]),
      ("settled", ["session": "s-1", "kind": "ask", "note": "n-1"]),
    ]
    let attention = [
      WireAttention(session: session, kind: .askedInText, noteID: "n-2", answerable: true)
    ]
    #expect(PushAnswer.gone(delivered: delivered, attention: attention) == ["settled"])
  }
}

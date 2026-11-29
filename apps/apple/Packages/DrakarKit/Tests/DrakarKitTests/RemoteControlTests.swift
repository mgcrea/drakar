import DrakarKit
import Foundation
import Testing

/// Claude Code's Remote Control over stream-json, as 2.1.332 answers it.
@Suite("Remote Control")
struct RemoteControlTests {

  private func text(_ message: ClientMessage) throws -> String {
    String(decoding: try message.line(), as: UTF8.self)
  }

  @Test func asksForItByName() throws {
    #expect(
      try text(.remoteControl(requestID: "remote-on-1", enabled: true, name: "Fix the build"))
        == #"{"request":{"enabled":true,"name":"Fix the build","subtype":"remote_control"},"request_id":"remote-on-1","type":"control_request"}"#
        + "\n")
    #expect(
      try text(.remoteControl(requestID: "remote-off-1", enabled: false, name: nil))
        == #"{"request":{"enabled":false,"subtype":"remote_control"},"request_id":"remote-off-1","type":"control_request"}"#
        + "\n")
  }

  @Test func readsTheLinkTurningItOnAnswers() throws {
    let line =
      #"{"type":"control_response","response":{"subtype":"success","request_id":"remote-on-1","response":{"session_url":"https://claude.ai/code/session_01ABC","connect_url":"https://claude.ai/code?environment=","environment_id":"","bridge_epoch":1,"bridge_session_id":"cse_01ABC"}}}"#
    guard case .controlResponse(let response) = try StreamMessage(line: Data(line.utf8)) else {
      Issue.record("not a control response")
      return
    }
    #expect(
      RemoteControlLink(response.response)
        == RemoteControlLink(
          sessionURL: URL(string: "https://claude.ai/code/session_01ABC")!, bridgeEpoch: 1,
          bridgeSessionID: "cse_01ABC"))
    // Turning it off answers an empty success.
    #expect(RemoteControlLink(nil) == nil)
    #expect(RemoteControlLink(.object(["session_url": .string("http://example.com")])) == nil)
  }

  @Test func readsWhetherItIsOffered() {
    #expect(
      RemoteControl.isAvailable(fromInitialize: .object(["remote_control_available": .bool(false)]))
        == false)
    #expect(RemoteControl.isAvailable(fromInitialize: .object([:])) == nil)
    #expect(
      RemoteControl.lockReason(
        fromSettings: .object(["remote_control_policy_lock_reason": .string(" Off by policy ")]))
        == "Off by policy")
    #expect(RemoteControl.lockReason(fromSettings: .object(["applied": .object([:])])) == nil)
  }

  @Test func readsTheBridgeState() throws {
    let line =
      #"{"type":"system","subtype":"bridge_state","state":"failed","detail":"token expired","failure_kind":"terminal","bridge_epoch":2,"uuid":"u","session_id":"s"}"#
    guard case .system(.other("bridge_state", let raw)) = try StreamMessage(line: Data(line.utf8))
    else {
      Issue.record("not a bridge_state line")
      return
    }
    let state = try #require(BridgeState(raw))
    #expect(state == BridgeState(state: "failed", detail: "token expired", bridgeEpoch: 2))
    #expect(state.hasEnded)
    let link = RemoteControlLink(
      sessionURL: URL(string: "https://claude.ai/code/x")!, bridgeEpoch: 1)
    // Word about an older connection is not about this one.
    #expect(!state.concerns(link))
    #expect(BridgeState(state: "failed").concerns(link))
    #expect(!BridgeState(state: "ready").hasEnded)
  }
}

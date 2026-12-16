import DrakarKit
import Foundation
import MCPKit
import Testing

@testable import DrakarMCP

@Suite("drakar_capabilities")
struct CapabilitiesToolTests {
  let source = FakeSessionSource()

  private func call() async throws -> MCPKit.JSONValue {
    let result = await Tools.table(source: source)
      .call(name: "drakar_capabilities", arguments: [:], allowWrites: false)
    #expect(!result.isError, "\(result.text)")
    return try #require(result.structuredContent)
  }

  private func available(_ name: String, in answer: MCPKit.JSONValue) throws -> MCPKit.JSONValue {
    let tools = try #require(answer["tools"]?.arrayValue)
    return try #require(tools.first { $0["name"] == .string(name) }?["available"])
  }

  @Test("It lists the served table, each tool marked as a write or not")
  func listsTable() async throws {
    let tools = try #require(try await call()["tools"]?.arrayValue)
    let served = Tools.table(source: source).listing(allowWrites: true)
    #expect(tools.map { $0["name"] } == served.map { .string($0.name) })
    let writes = tools.filter { $0["writes"] == true }.map { $0["name"] }
    #expect(writes == Tools.writeTools.map { .string($0) })
  }

  @Test("Writes are available only while Allow writes is on, reads always")
  func followsWrites() async throws {
    for allowed in [false, true] {
      source.allowsWrites = allowed
      let answer = try await call()
      #expect(answer["switches"]?["allowWrites"] == .bool(allowed))
      #expect(try available("drakar_review", in: answer) == .bool(allowed))
      #expect(try available("drakar_list_sessions", in: answer) == true)
    }
  }

  @Test("Answering permission prompts needs both switches")
  func followsPermissions() async throws {
    for (writes, permissions) in [(true, false), (false, true), (true, true)] {
      source.allowsWrites = writes
      source.allowsPermissions = permissions
      let answer = try await call()
      #expect(answer["switches"]?["answerPermissions"] == .bool(permissions))
      #expect(
        try available("drakar_answer_permission", in: answer) == .bool(writes && permissions))
    }
  }

  @Test("A source that can't tell the switch answers null, not a guess")
  func unknownWrites() async throws {
    source.allowsWrites = nil
    let answer = try await call()
    #expect(answer["switches"]?["allowWrites"] == .null)
    #expect(try available("drakar_review", in: answer) == .null)
    #expect(try available("drakar_wait", in: answer) == true)
  }

  @Test("The protocol revisions are the kit's, newest first")
  func protocolRevisions() async throws {
    let answer = try await call()
    #expect(answer["protocol"]?["latest"] == .string(MCPVersion.latest.rawValue))
    #expect(
      answer["protocol"]?["supported"]
        == .array(MCPVersion.supported.map { .string($0.rawValue) }))
  }
}

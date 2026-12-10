import DrakarKit
import Foundation
import Testing

/// The `/` menu: every command the CLI lists, its own included, matched as the name is typed.
@Suite("The slash menu")
struct SlashCommandTests {

  private let reply: JSONValue = .object([
    "commands": .array([
      .object([
        "name": .string("compact"), "description": .string("Free up context"),
        "argumentHint": .string("<instructions>"), "builtin": .bool(true),
      ]),
      .object(["name": .string("clear"), "builtin": .bool(true)]),
      .object(["name": .string("__remote-workflow"), "builtin": .bool(true)]),
      .object([
        "name": .string("superpowers:brainstorming"), "description": .string("Before creating"),
      ]),
      .object(["name": .string("check"), "description": .string("Fixes all failing tests")]),
    ])
  ])

  @Test func listsTheCLIsOwnCommandsButNotItsInternalOnes() throws {
    let commands = try #require(ProjectCapabilities.commands(fromInitialize: reply))
    #expect(
      commands.map(\.name) == ["superpowers:brainstorming", "check", "clear", "compact"])
    #expect(commands.first { $0.name == "compact" }?.isBuiltin == true)
    // The inspector's list stays the skills alone.
    #expect(
      ProjectCapabilities.skills(fromInitialize: reply)?.map(\.name)
        == ["superpowers:brainstorming", "check"])
  }

  /// `commands_changed` carries the list bare.
  @Test func readsABareList() throws {
    let list = try #require(reply["commands"])
    #expect(ProjectCapabilities.commands(fromInitialize: list)?.count == 4)
  }

  @Test func onlyAtTheStartOfTheDraftBeforeASpace() {
    #expect(SlashCommand.query(in: "/") == "")
    #expect(SlashCommand.query(in: "/comp") == "comp")
    #expect(SlashCommand.query(in: "/compact now") == nil)
    #expect(SlashCommand.query(in: "say /comp") == nil)
    #expect(SlashCommand.query(in: "") == nil)
  }

  /// The `/name` the caret ends: at the start or after whitespace, never inside a path.
  @Test func theTokenIsTheWordTheCaretEnds() throws {
    let draft = "fix it with /sim then"
    let caret = try #require(draft.range(of: "/sim")).upperBound
    let token = try #require(SlashCommand.token(in: draft, caret: caret))
    #expect(token.query == "sim")
    #expect(!token.atStart)
    #expect(draft[token.range] == "/sim")

    #expect(SlashCommand.token(in: "please /")?.query == "")
    #expect(SlashCommand.token(in: "line\n/dis")?.query == "dis")
    #expect(SlashCommand.token(in: "/dis")?.atStart == true)
    #expect(SlashCommand.token(in: "src/dis") == nil)
    #expect(SlashCommand.token(in: "/usr/bin") == nil)
    #expect(SlashCommand.token(in: "/dis now") == nil)
    #expect(SlashCommand.token(in: "") == nil)
    // A caret inside the word: what is typed up to it.
    let inside = "/sim"
    #expect(
      SlashCommand.token(in: inside, caret: inside.index(before: inside.endIndex))?.query == "si")
    // Going back to the start of a written prompt.
    let back = "/sk fix the bug"
    let atStart = try #require(
      SlashCommand.token(in: back, caret: back.index(back.startIndex, offsetBy: 3)))
    #expect(atStart.atStart)
    #expect(atStart.query == "sk")
  }

  /// The name replaces the token alone; a space is added only when none follows.
  @Test func pickingReplacesTheTokenAlone() throws {
    let back = "/sk fix the bug"
    let token = try #require(
      SlashCommand.token(in: back, caret: back.index(back.startIndex, offsetBy: 3)))
    let picked = SlashCommand.replacing(token, in: back, with: "skill")
    #expect(picked.text == "/skill fix the bug")
    #expect(picked.text[..<picked.caret] == "/skill ")

    let end = "café 🙂 please /sim"
    let tail = try #require(SlashCommand.token(in: end))
    let done = SlashCommand.replacing(tail, in: end, with: "simplify")
    #expect(done.text == "café 🙂 please /simplify ")
    #expect(done.caret == done.text.endIndex)

    // The rest of the word goes when it carries on the name, and stays when it is the
    // prompt's own.
    let inside = "/sim"
    let si = try #require(
      SlashCommand.token(in: inside, caret: inside.index(before: inside.endIndex)))
    #expect(SlashCommand.replacing(si, in: inside, with: "simplify").text == "/simplify ")
    let glued = "/difix the bug"
    let di = try #require(
      SlashCommand.token(in: glued, caret: glued.index(glued.startIndex, offsetBy: 3)))
    let written = SlashCommand.replacing(di, in: glued, with: "distill")
    #expect(written.text == "/distill fix the bug")
    #expect(written.text[..<written.caret] == "/distill ")

    // A line break after the name keeps the caret on its line.
    let lines = "fix /sk\nthen"
    let name = try #require(lines.range(of: "/sk"))
    let atLine = try #require(SlashCommand.token(in: lines, caret: name.upperBound))
    let onLine = SlashCommand.replacing(atLine, in: lines, with: "skill")
    #expect(onLine.text == "fix /skill \nthen")
    #expect(onLine.text[..<onLine.caret] == "fix /skill ")
  }

  @Test func mentionsAreWholeWordsOnce() {
    #expect(
      SlashCommand.mentions(in: "/a then /b, /a and src/c /d/e / /ns:x.") == ["a", "b", "ns:x"])
    #expect(SlashCommand.mayName(in: "/"))
    #expect(SlashCommand.mayName(in: "fix\n/de"))
    #expect(!SlashCommand.mayName(in: "look at src/x"))
  }

  /// The start of the name, or of the part after a namespace, before anywhere inside it.
  @Test func matchesStartsFirst() throws {
    let commands = try #require(ProjectCapabilities.commands(fromInitialize: reply))
    #expect(SlashCommand.matches("c", in: commands).map(\.name) == ["check", "clear", "compact"])
    #expect(
      SlashCommand.matches("brain", in: commands).map(\.name) == ["superpowers:brainstorming"])
    #expect(SlashCommand.matches("pact", in: commands).map(\.name) == ["compact"])
    #expect(SlashCommand.matches("", in: commands).count == 4)
    #expect(SlashCommand.matches("zzz", in: commands).isEmpty)
  }
}

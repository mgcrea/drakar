import Foundation
import UniformTypeIdentifiers

/// The Codex items drawn as tool cards besides commands, file changes and MCP calls: web
/// searches, dynamic tool calls, image views and the calls one agent makes to another. Read
/// from the app-server's schema (codex-cli 0.173.0, 2026-12-03).
extension CodexTranslator {
  /// What a card says of one item: its name, the input it shows, its kind, and on completion
  /// its result.
  struct ToolCard {
    var name: String
    var input: JSONValue
    var kind: ToolKind
    var result: Transcript.ToolResult?
  }

  /// The card for an item of `type`, or nil for a type drawn otherwise or not at all.
  static func toolCard(type: String, item: JSONValue, completed: Bool) -> ToolCard? {
    switch type {
    case "webSearch": webSearch(item, completed: completed)
    case "dynamicToolCall": dynamicToolCall(item, completed: completed)
    case "imageView": imageView(item, completed: completed)
    case "collabAgentToolCall": collabAgentToolCall(item, completed: completed)
    default: nil
    }
  }

  /// A search, a page opened or a find in one: the action says which. The results are
  /// opaque to clients; a title and a link are listed when they hold them.
  private static func webSearch(_ item: JSONValue, completed: Bool) -> ToolCard {
    let action = item["action"]
    let query = item["query"]?.stringValue ?? ""
    let name: String
    let target: String
    switch action?["type"]?.stringValue {
    case "openPage":
      name = String(localized: "Open Page")
      target = action?["url"]?.stringValue ?? query
    case "findInPage":
      name = String(localized: "Find in Page")
      let pattern = action?["pattern"]?.stringValue ?? query
      target = [pattern, action?["url"]?.stringValue].compactMap { $0 }.filter { !$0.isEmpty }
        .joined(separator: " · ")
    default:
      name = String(localized: "Web Search")
      let queries = action?["queries"]?.arrayValue?.compactMap(\.stringValue) ?? []
      target = query.isEmpty ? queries.joined(separator: " · ") : query
    }
    var result: Transcript.ToolResult?
    if completed {
      let lines = (item["results"]?.arrayValue ?? []).compactMap { entry -> String? in
        let title = entry["title"]?.stringValue
        let url = entry["url"]?.stringValue
        let line = [title, url].compactMap { $0 }.joined(separator: " — ")
        return line.isEmpty ? nil : line
      }
      result = .init(content: lines.joined(separator: "\n"), isError: false)
    }
    return ToolCard(
      name: name, input: .object(["query": .string(target)]), kind: .web(target), result: result)
  }

  /// A tool the client registered, by its name; its output's text items, and failed when it
  /// says it did not succeed.
  private static func dynamicToolCall(_ item: JSONValue, completed: Bool) -> ToolCard {
    let tool = item["tool"]?.stringValue ?? ""
    let status = item["status"]?.stringValue
    var result: Transcript.ToolResult?
    if completed, status != "inProgress" {
      let text = (item["contentItems"]?.arrayValue ?? []).compactMap { entry in
        entry["type"]?.stringValue == "inputText" ? entry["text"]?.stringValue : nil
      }
      result = .init(
        content: text.joined(separator: "\n"),
        isError: status == "failed" || item["success"]?.boolValue == false)
    }
    return ToolCard(
      name: tool.isEmpty ? String(localized: "Tool") : tool,
      input: item["arguments"] ?? .object([:]), kind: .other, result: result)
  }

  /// An image Codex looked at, shown in its card once it has.
  private static func imageView(_ item: JSONValue, completed: Bool) -> ToolCard {
    let path = item["path"]?.stringValue ?? ""
    var result: Transcript.ToolResult?
    if completed {
      let url = URL(filePath: path)
      let mediaType =
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "image/png"
      let image = (try? Data(contentsOf: url)).flatMap {
        ToolResultImage($0, mediaType: mediaType, file: url)
      }
      result = .init(content: "", isError: false, images: image.map { [$0] } ?? [])
    }
    return ToolCard(
      name: String(localized: "View Image"), input: .object(["path": .string(path)]),
      kind: .read(path: path), result: result)
  }

  /// One agent's call to others: spawning one, sending it input, waiting on it… Named by the
  /// call, with the prompt it sends or the threads it names under it, and on completion what
  /// each of those last said of itself.
  private static func collabAgentToolCall(_ item: JSONValue, completed: Bool) -> ToolCard {
    let tool = item["tool"]?.stringValue ?? ""
    let threads = (item["receiverThreadIds"]?.arrayValue ?? []).compactMap(\.stringValue)
    var input: [String: JSONValue] = [:]
    // Keys sorted pick the summary: the prompt before the threads.
    if let prompt = item["prompt"]?.stringValue, !prompt.isEmpty {
      input["prompt"] = .string(prompt)
    }
    if !threads.isEmpty { input["threads"] = .string(threads.joined(separator: ", ")) }
    let status = item["status"]?.stringValue
    var result: Transcript.ToolResult?
    if completed, status != "inProgress" {
      var states: [String: JSONValue] = [:]
      if case .object(let object)? = item["agentsStates"] { states = object }
      let lines = states.keys.sorted().map { thread in
        let state = states[thread]
        let said = state?["message"]?.stringValue.map { " — \($0)" } ?? ""
        return "\(thread): \(state?["status"]?.stringValue ?? "?")\(said)"
      }
      result = .init(
        content: lines.joined(separator: "\n"),
        isError: status == "failed" || status == "interrupted")
    }
    return ToolCard(
      name: collabName(tool), input: .object(input), kind: .other, result: result)
  }

  private static func collabName(_ tool: String) -> String {
    switch tool {
    case "spawnAgent": String(localized: "Spawn Agent")
    case "sendInput": String(localized: "Send Input")
    case "resumeAgent": String(localized: "Resume Agent")
    case "wait": String(localized: "Wait for Agents")
    case "closeAgent": String(localized: "Close Agent")
    case "sendMessage": String(localized: "Message Agent")
    case "followupTask": String(localized: "Follow-up Task")
    case "interruptAgent": String(localized: "Interrupt Agent")
    case "listAgents": String(localized: "List Agents")
    default: tool.isEmpty ? String(localized: "Agent") : tool
    }
  }
}

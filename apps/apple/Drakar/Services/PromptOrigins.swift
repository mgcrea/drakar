import CryptoKit
import DrakarKit
import Foundation

struct PromptOrigin: Codable, Equatable, Sendable {
  let sessionID: String?
  let title: String?
  let provider: String?
}

struct PromptOrigins: Sendable {
  private struct Record: Codable, Sendable {
    let origin: PromptOrigin
    let fingerprint: Data
    let time: Date?
    let entryID: String
  }

  private(set) var sessionID: String?
  var pending: [String: PromptOrigin] = [:]
  private var records: [String: Record] = [:]

  private static func fingerprint(_ text: String) -> Data {
    Data(SHA256.hash(data: Data(text.utf8)))
  }

  /// Queued messages only become history when the agent takes them.
  @MainActor mutating func refresh(_ id: String?, transcript: Transcript) {
    let key = "drakar.promptOrigins." + (id ?? "")
    if sessionID != id {
      sessionID = id
      records =
        ClaudeChoice.defaults.data(forKey: key).flatMap {
          try? JSONDecoder().decode([String: Record].self, from: $0)
        } ?? [:]
    }
    guard id != nil, !pending.isEmpty else { return }
    let waiting = Set(transcript.queuedPrompts.map(\.uuid))
    var changed = false
    for (uuid, origin) in pending where !waiting.contains(uuid) {
      pending[uuid] = nil
      guard let entry = transcript.entries.last(where: { $0.messageID == uuid }),
        case .prompt(let text) = entry.kind
      else { continue }
      records[uuid] = Record(
        origin: origin, fingerprint: Self.fingerprint(text),
        time: entry.at, entryID: entry.id)
      changed = true
    }
    if changed, let data = try? JSONEncoder().encode(records) {
      ClaudeChoice.defaults.set(data, forKey: key)
    }
  }

  func origin(for entry: Transcript.Entry) -> PromptOrigin? {
    guard entry.parentToolUseID == nil, case .prompt(let text) = entry.kind else { return nil }
    if let uuid = entry.messageID { return records[uuid]?.origin ?? pending[uuid] }
    // Codex history omits Drakar's UUID. Never attribute a repeated phrase by text alone.
    guard !records.isEmpty else { return nil }
    let matches = records.values.filter { record in
      guard record.entryID == entry.id else { return false }
      if let time = record.time, let at = entry.at {
        guard abs(time.timeIntervalSince(at)) < 5 else { return false }
      }
      return record.fingerprint == Self.fingerprint(text)
    }
    return matches.count == 1 ? matches.first?.origin : nil
  }
}

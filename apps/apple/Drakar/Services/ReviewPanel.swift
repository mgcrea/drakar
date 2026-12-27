import CryptoKit
import DrakarKit
import Foundation
import Observation

extension TeamWorker {
  var reviewName: String {
    let choice = model.trimmingCharacters(in: .whitespacesAndNewlines)
    return agent.rawValue + "/" + (choice.isEmpty ? "default" : choice)
  }
}

/// One file per panel. Session IDs are external input, never path components.
@Observable final class ReviewPanel: Identifiable {
  static let instructions = """


    [Independent review]
    Work independently. Do not read other reviewers' replies or exchange findings.
    Return only a JSON array, [] if there are no findings. Each entry must have these fields:
    {"severity":"high|medium|low","file":"path","page":1,"observation":"...","justification":"...","sources":["..."],"correction":"...","confidence":"high|medium|low"}
    Use null for file or page when irrelevant. Cite only evidence you checked.
    """

  nonisolated struct Finding: Codable {
    enum Level: String, Codable { case high, medium, low }
    let severity: Level
    let file: String?
    let page: Int?
    let observation: String
    let justification: String
    let sources: [String]
    let correction: String
    let confidence: Level
  }

  nonisolated struct Worker: Codable {
    let requested: String
    var session: String?
    var model: String?
    /// The choice that did the review, once `requested` met its limit and another took over.
    var ranAs: String?
    var error: String?
    var reply: String?
    var finished: Date?
    var costUSD: Double?

    var findings: [Finding]? {
      guard var text = reply?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
      if text.hasPrefix("```"), text.hasSuffix("```") {
        text = text.components(separatedBy: .newlines).dropFirst().dropLast().joined(
          separator: "\n")
      }
      return try? JSONDecoder().decode([Finding].self, from: Data(text.utf8))
    }
  }

  /// A choice Drakar left out of a panel it was asked to pick.
  nonisolated struct Skipped: Codable, Equatable {
    let choice: String
    let why: String
  }

  nonisolated struct Record: Codable, Identifiable {
    let id: UUID
    let prompt: String
    let started: Date
    var workers: [Worker]
    var consolidation: String?
    var skipped: [Skipped]?
  }

  let directory: URL
  var record: Record
  var saveError: String?
  var id: UUID { record.id }
  var workers: [Worker] {
    get { record.workers }
    set { record.workers = newValue }
  }
  var consolidation: String? {
    get { record.consolidation }
    set { record.consolidation = newValue }
  }

  nonisolated static func folder(_ lead: String) -> URL {
    let key = SHA256.hash(data: Data(lead.utf8)).map { String(format: "%02x", $0) }.joined()
    return URL.applicationSupportDirectory.appending(path: "io.mgcrea.Drakar/ReviewPanels/\(key)")
  }

  init(
    lead: String, prompt: String, choices: [String], skipped: [Skipped] = [],
    directory: URL? = nil
  ) {
    self.directory = directory ?? Self.folder(lead)
    record = Record(
      id: UUID(), prompt: prompt, started: .now, workers: choices.map { Worker(requested: $0) },
      skipped: skipped.isEmpty ? nil : skipped)
  }

  /// The panel `stored` names, read back from its file; nil when that is gone.
  init?(_ stored: StoredReviewPanel) {
    let directory = URL(filePath: stored.directory, directoryHint: .isDirectory)
    guard
      let data = try? Data(contentsOf: directory.appending(path: "\(stored.id.uuidString).json")),
      let record = try? JSONDecoder().decode(Record.self, from: data)
    else { return nil }
    self.directory = directory
    self.record = record
  }

  func launchReport() throws -> String {
    struct Report: Encodable {
      let panel: UUID
      let workers: [Worker]
      let skipped: [Skipped]?
      let saveError: String?
    }
    let seats = workers.map {
      Worker(requested: $0.requested, session: $0.session, model: $0.model, error: $0.error)
    }
    return String(
      decoding: try JSONEncoder().encode(
        Report(panel: id, workers: seats, skipped: record.skipped, saveError: saveError)),
      as: UTF8.self)
  }

  func finish(_ item: ProjectSession, index: Int) {
    let session = item.session
    workers[index].session = item.sessionID ?? workers[index].session
    workers[index].model = session.runningModel ?? workers[index].model
    workers[index].reply = session.transcript.closingText?.text
    workers[index].finished = .now
    workers[index].costUSD = session.status.costUSD
    workers[index].error =
      workers[index].reply == nil ? item.continuation.refusal ?? "No completed reply" : nil
    persist()
  }

  /// The reviewer's process ended with its turn unfinished, or its tab was `closed`, in which
  /// case it may be at work still. Resumed or opened again, it may reply, which `finish` then
  /// records.
  func stopped(_ item: ProjectSession, index: Int, closed: Bool) {
    let ended = String(localized: "Stopped before it replied")
    let left = String(localized: "Its tab was closed before it replied")
    // Why it never started, or a reply already in, says more.
    guard workers[index].reply == nil,
      workers[index].error.map({ [ended, left].contains($0) }) ?? true
    else { return }
    workers[index].session = item.sessionID ?? workers[index].session
    workers[index].model = item.session.runningModel ?? workers[index].model
    workers[index].finished = .now
    workers[index].error = closed ? left : ended
    persist()
  }

  /// The agents of the other seats, bar those that never started.
  func agents(besides index: Int) -> Set<AgentKind> {
    Set(
      workers.indices.filter { $0 != index }.map { workers[$0] }
        .filter { $0.session != nil || $0.error == nil }
        .compactMap { TeamWorker(reviewName: $0.ranAs ?? $0.requested)?.agent })
  }

  /// The seat at `index` is `choice`'s from now on: who was asked first, when it is the same.
  func give(_ index: Int, to choice: TeamWorker?) {
    let name = choice?.reviewName
    workers[index].ranAs = name == workers[index].requested ? nil : name
  }

  /// Whoever the seat at `index` was given to starts its review.
  func tookOver(_ index: Int) {
    workers[index].model = nil
    workers[index].error = nil
    persist()
  }

  func save() throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let data = try JSONEncoder().encode(record)
    try data.write(to: directory.appending(path: id.uuidString + ".json"), options: .atomic)
  }

  func persist() {
    do {
      try save()
      saveError = nil
    } catch { saveError = error.localizedDescription }
  }

  @concurrent static func history(for lead: String) async throws -> (
    records: [Record], skipped: Int
  ) {
    let folder = folder(lead)
    guard FileManager.default.fileExists(atPath: folder.path) else { return ([], 0) }
    let urls = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil)
    let files = urls.filter { $0.pathExtension == "json" }
    let records = files.compactMap {
      try? JSONDecoder().decode(Record.self, from: Data(contentsOf: $0))
    }.sorted { $0.started > $1.started }
    return (records, files.count - records.count)
  }
}

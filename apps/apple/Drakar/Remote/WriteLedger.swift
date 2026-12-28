import DrakarRemote
import Foundation

/// What each phone's writes came to, by the id the phone gave them: one asked for again, its
/// answer lost with a connection, is answered as it was the first time rather than done twice.
/// In memory only, so a phone that asks again after Drakar was relaunched does it again.
@MainActor final class WriteLedger {
  private struct Write {
    var id: String
    var task: Task<ResponseResult, Never>
    var made: Date
  }

  /// The phone gives up on an id well before (`AppModel.unheardLifetime`).
  static let lifetime: TimeInterval = 60 * 60
  static let capacity = 200
  /// A UUID's 36 with room to spare: an id is the phone's, and kept.
  static let idLimit = 64

  /// Oldest first.
  private var writes: [RemoteID: [Write]] = [:]

  /// The write `phone` made as `id`, done or still running.
  func write(_ id: String, by phone: RemoteID, now: Date = Date()) -> Task<ResponseResult, Never>? {
    writes[phone]?.first { $0.id == id && now.timeIntervalSince($0.made) < Self.lifetime }?.task
  }

  func keep(
    _ task: Task<ResponseResult, Never>, as id: String, by phone: RemoteID, now: Date = Date()
  ) {
    guard id.utf8.count <= Self.idLimit else { return }
    var kept = writes[phone, default: []].filter {
      $0.id != id && now.timeIntervalSince($0.made) < Self.lifetime
    }
    kept.append(Write(id: id, task: task, made: now))
    writes[phone] = kept.suffix(Self.capacity)
  }

  func forget(_ phone: RemoteID) { writes[phone] = nil }
  func forgetAll() { writes = [:] }
}

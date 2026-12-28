import DrakarRemote
import Foundation

@testable import DrakarMobile

/// A Mac a test plays: what it is asked is kept, and an answer comes when the test gives it.
@MainActor final class StandInMac: MacConnection {
  private(set) var status: ConnectionStatus
  let macName = "Stand-in"
  var macMinor = WireVersion.minor
  var onStatus: ((ConnectionStatus) -> Void)?
  var onEvent: ((Event) -> Void)?

  private(set) var asked: [RequestBody] = []
  /// The id each of `asked` went under.
  private(set) var writeIDs: [String?] = []
  private(set) var wakes = 0
  /// Answers a request at once; nil leaves it waiting in `waiting`.
  var answer: (RequestBody) -> ResponseResult? = { _ in .ok }
  private(set) var waiting: [CheckedContinuation<ResponseResult, Error>] = []
  /// What `wake` finds.
  var wakesTo: ConnectionStatus?

  init(status: ConnectionStatus = .open) { self.status = status }

  func start() {}
  func stop() {}
  func register(apnsToken: String, environment: String) {}

  func wake() async {
    wakes += 1
    if let wakesTo { become(wakesTo) }
  }

  func become(_ status: ConnectionStatus) {
    self.status = status
    onStatus?(status)
  }

  func request(_ body: RequestBody, writeID: String?, timeout: Duration?) async throws
    -> ResponseResult
  {
    asked.append(body)
    writeIDs.append(writeID)
    if let answer = answer(body) { return answer }
    return try await withCheckedThrowingContinuation { waiting.append($0) }
  }

  /// Answers the request that waited longest.
  func settle(_ result: Result<ResponseResult, Error>) {
    waiting.removeFirst().resume(with: result)
  }

  var follows: Int { asked.count { if case .follow = $0 { true } else { false } } }
  var unfollows: Int { asked.count { if case .unfollow = $0 { true } else { false } } }
}

/// Lets what the main actor has queued run, until `condition` holds.
@MainActor func settles(_ condition: () -> Bool) async throws {
  let deadline = ContinuousClock.now + .seconds(5)
  while !condition() {
    guard ContinuousClock.now < deadline else { throw TimedOut() }
    try await Task.sleep(for: .milliseconds(5))
  }
}

struct TimedOut: Error {}

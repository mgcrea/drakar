import DrakarRemote
import Foundation

/// Where the phone stands with its Mac.
enum ConnectionStatus: Equatable {
  case connecting
  /// The channel is open: the Mac answers.
  case open
  /// The relay answers, the Mac does not: asleep, or Drakar is not open.
  case macOffline(since: Date?)
  case relayUnreachable(String)
  /// The Mac forgot this phone, or the phone the Mac.
  case unpaired(String)
}

/// The phone's way to its Mac: the relay, or the demo Mac App Review and screenshots use.
@MainActor protocol MacConnection: AnyObject {
  var status: ConnectionStatus { get }
  var macName: String { get }
  /// The wire minor the Mac's hello gave: 1 and up answers the writes, 3 and up does one
  /// asked for twice under its id once.
  var macMinor: Int { get }
  var onStatus: ((ConnectionStatus) -> Void)? { get set }
  var onEvent: ((Event) -> Void)? { get set }
  func start()
  func stop()
  /// Answered within `timeout`, or the connection's own wait for this kind of request.
  /// `writeID` names a write to do once (`Request.writeID`).
  func request(_ body: RequestBody, writeID: String?, timeout: Duration?) async throws
    -> ResponseResult
  /// Connects at once unless on its way, the backoff forgotten; a connection that says open
  /// is pinged first, and replaced if it does not answer (iOS may have suspended the app
  /// under it). For coming back to the front, and for an answer from a notification, which
  /// has seconds rather than a minute.
  func wake() async
  /// Tells the relay where to notify this phone, now if its socket is up, else once it is,
  /// and again on every connection.
  func register(apnsToken: String, environment: String)
}

extension MacConnection {
  func request(_ body: RequestBody, writeID: String? = nil) async throws -> ResponseResult {
    try await request(body, writeID: writeID, timeout: nil)
  }
}

struct ConnectionError: LocalizedError, Equatable {
  var message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

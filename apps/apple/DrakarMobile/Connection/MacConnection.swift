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
  /// The wire minor the Mac's hello gave: 1 and up answers the writes.
  var macMinor: Int { get }
  var onStatus: ((ConnectionStatus) -> Void)? { get set }
  var onEvent: ((Event) -> Void)? { get set }
  func start()
  func stop()
  func request(_ body: RequestBody) async throws -> ResponseResult
  /// Tells the relay where to notify this phone, now if its socket is up, else once it is,
  /// and again on every connection.
  func register(apnsToken: String, environment: String)
}

struct ConnectionError: LocalizedError, Equatable {
  var message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

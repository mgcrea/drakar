import Foundation

/// A Mac's or a phone's identity on the relay: 16 random bytes, unguessable, shown as
/// base64url. Not a secret: the relay routes by it, and tokens say who may use it.
public struct RemoteID: Hashable, Sendable, Codable, CustomStringConvertible {
  public static let byteCount = 16
  /// The frame header's `to` for the Mac: all zeros, which `random()` never makes.
  public static let mac = RemoteID(unchecked: Data(count: byteCount))

  public let bytes: Data

  public init?(bytes: Data) {
    guard bytes.count == Self.byteCount else { return nil }
    self.bytes = bytes
  }

  private init(unchecked bytes: Data) { self.bytes = bytes }

  public static func random() -> RemoteID {
    var bytes = Data(count: byteCount)
    repeat {
      bytes = Data((0..<byteCount).map { _ in UInt8.random(in: .min ... .max) })
    } while bytes == mac.bytes
    return RemoteID(unchecked: bytes)
  }

  public init?(_ text: String) {
    guard let bytes = Data(base64URL: text) else { return nil }
    self.init(bytes: bytes)
  }

  public var description: String { bytes.base64URL }

  public init(from decoder: Decoder) throws {
    let text = try decoder.singleValueContainer().decode(String.self)
    guard let id = RemoteID(text) else {
      throw DecodingError.dataCorrupted(
        .init(codingPath: decoder.codingPath, debugDescription: "not a 16-byte base64url id"))
    }
    self = id
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(description)
  }
}

extension Data {
  /// RFC 4648 §5, no padding: what a URL, a QR code and the relay's paths carry.
  public var base64URL: String {
    base64EncodedString().replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
  }

  public init?(base64URL text: String) {
    var base64 = text.replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    guard !base64.contains("=") else { return nil }
    base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
    guard let data = Data(base64Encoded: base64) else { return nil }
    self = data
  }
}

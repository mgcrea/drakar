import Foundation

/// Bytes kept for as long as a session is open and hardly ever read, held in a file instead of
/// the app's memory.
///
/// Claude Code names no saved copy for most images, so their bytes have to be kept: 845 MB in
/// one long session of screenshots, from 2,034 calls (2027-01-01). Memory like that is swapped
/// out, and counts as the app's, for good. Pages of a mapped file are read when they are
/// looked at and dropped by macOS when it wants the room, and count as nobody's.
///
/// The file has no name from the moment it is made: nobody else can open or cut it short, and
/// macOS frees it once the last `Data` goes, or the app, however it ends.
enum FileBackedData {
  /// Less than this stays in memory: a mapping is whole pages of 16 KB, and a file each.
  static let minimum = 64 * 1024

  /// The same bytes, as slices of one file; `parts` itself when they are few, or when no file
  /// could be written (a full disk).
  static func parts(_ parts: [Data]) -> [Data] {
    guard parts.reduce(0, { $0 + $1.count }) >= minimum, let mapping = Mapping(parts) else {
      return parts
    }
    var offset = 0
    return parts.map { part in
      defer { offset += part.count }
      guard !part.isEmpty else { return Data() }
      // The last of them to go ends the mapping.
      return Data(
        bytesNoCopy: mapping.base + offset, count: part.count,
        deallocator: .custom { _, _ in withExtendedLifetime(mapping) {} })
    }
  }

  /// An unnamed file holding `parts` end to end, mapped. Writable, privately: a `Data` nobody
  /// else holds is changed where it is, which would crash on a read-only page.
  private final class Mapping: @unchecked Sendable {
    let base: UnsafeMutableRawPointer
    private let length: Int

    init?(_ parts: [Data]) {
      var path = Array(
        FileManager.default.temporaryDirectory.appending(path: "drakar-image-XXXXXX").path
          .utf8CString)
      // Made for this user alone to read.
      let file = mkstemp(&path)
      guard file >= 0 else { return nil }
      defer { close(file) }
      // A name that stays would leave the image on disk for good.
      guard unlink(path) == 0 else { return nil }
      for part in parts {
        let isWritten = part.withUnsafeBytes { bytes in
          var done = 0
          while done < bytes.count {
            let count = write(file, bytes.baseAddress! + done, bytes.count - done)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return false }
            done += count
          }
          return true
        }
        guard isWritten else { return nil }
      }
      length = parts.reduce(0) { $0 + $1.count }
      guard let base = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_PRIVATE, file, 0),
        base != MAP_FAILED
      else { return nil }
      self.base = base
    }

    deinit { munmap(base, length) }
  }
}

import Foundation

/// Which build of a CLI a path stands for now: the file its links end at, with its size and
/// modification date. An update changes it whether it relinks (Claude Code's native installer
/// points `~/.local/bin/claude` at `versions/<new>`) or rewrites the file in place (npm,
/// Homebrew). Read from disk alone, so it costs no process.
public struct ExecutableStamp: Sendable, Hashable {
  public let path: String
  public let size: UInt64
  public let modified: Date

  public init(path: String, size: UInt64, modified: Date) {
    self.path = path
    self.size = size
    self.modified = modified
  }

  /// Nil when nothing is at the end of `url`'s links.
  public init?(of url: URL) {
    // `fileExists` follows the links; a dangling one would otherwise stamp the link itself.
    guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
      return nil
    }
    let path = url.resolvingSymlinksInPath().path(percentEncoded: false)
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
      let modified = attributes[.modificationDate] as? Date
    else { return nil }
    self.init(
      path: path, size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0, modified: modified)
  }
}

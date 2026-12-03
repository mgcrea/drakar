import Foundation
import Synchronization

/// A preferences suite of a test's own, and its removal.
///
/// `removePersistentDomain(forName:)` empties a suite but leaves its file in
/// ~/Library/Preferences, so a suite named afresh on every run left one more file each
/// time: 30,000 of them had piled up on the developer's Mac. `discard` deletes the file
/// instead. Not every test discards its suite (a suite made in a struct's `init` has nowhere
/// to do it), so every suite named in a run is also discarded when the test process
/// exits, and the first suite named in a run sweeps the files older runs left behind, runs
/// that crashed before exiting.
enum ScratchDefaults {
  static let prefix = "drakar-tests-"

  /// The suites named in this process, discarded at its exit.
  private static let named = Mutex<[String]>([])

  /// A fresh suite name, every one under `prefix` so the sweep finds it.
  static func name() -> String {
    _ = swept
    let suite = prefix + UUID().uuidString
    named.withLock { $0.append(suite) }
    return suite
  }

  /// Deletes the suite's file, once what the process still held for it is written: a write
  /// left pending would come back as the process exits, after any handler of ours has run.
  /// Only the file: `removePersistentDomain(forName:)` leaves the suite changed, and so
  /// written back, empty. A suite's name is never used again, so nothing reads what it held.
  static func discard(_ suite: String) {
    CFPreferencesAppSynchronize(suite as CFString)
    try? FileManager.default.removeItem(at: file(suite))
  }

  fileprivate static func file(_ suite: String) -> URL {
    URL.libraryDirectory.appending(path: "Preferences/\(suite).plist")
  }

  /// Deletes the files of suites named in runs before this one, and arranges for this run's
  /// to go at exit. An hour old at least, so a test still running in another process keeps
  /// its own.
  private static let swept: Void = {
    let folder = URL.libraryDirectory.appending(path: "Preferences", directoryHint: .isDirectory)
    let files =
      (try? FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    let cutoff = Date.now.addingTimeInterval(-3600)
    for file in files where file.lastPathComponent.hasPrefix(prefix) {
      let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate
      if let modified, modified < cutoff { try? FileManager.default.removeItem(at: file) }
    }
    atexit {
      for suite in ScratchDefaults.named.withLock({ $0 }) { ScratchDefaults.discard(suite) }
    }
  }()
}

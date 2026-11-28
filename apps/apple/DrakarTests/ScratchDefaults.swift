import Foundation

/// A preferences suite of a test's own, and its removal.
///
/// `removePersistentDomain(forName:)` empties a suite but leaves its file in
/// ~/Library/Preferences, so a suite named afresh on every run left one more file each
/// time: 30,000 of them had piled up on the developer's Mac. `discard` deletes the file
/// too, and the first suite named in a run sweeps the files older runs left behind,
/// suites no test discarded and runs that crashed alike.
enum ScratchDefaults {
  static let prefix = "drakar-tests-"

  /// A fresh suite name, every one under `prefix` so the sweep finds it.
  static func name() -> String {
    _ = swept
    return prefix + UUID().uuidString
  }

  /// Empties the suite and deletes its file.
  static func discard(_ suite: String) {
    UserDefaults().removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: file(suite))
  }

  private static func file(_ suite: String) -> URL {
    URL.libraryDirectory.appending(path: "Preferences/\(suite).plist")
  }

  /// Deletes the files of suites named in runs before this one. An hour old at least, so
  /// a test still running in another process keeps its own.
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
  }()
}

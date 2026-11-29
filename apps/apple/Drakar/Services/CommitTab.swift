import DrakarKit
import Foundation
import Observation

/// A commit in an editor tab: its message, who made it, and every file it changed with its
/// diff, read once when the tab opens. A commit doesn't change, so nothing is followed.
///
/// A merge shows what it brought in against its first parent, as VS Code shows one. Not kept
/// across launches, like a subagent's tab.
@Observable final class CommitTab: Identifiable {
  struct Source: Equatable {
    var hash: String
    /// The subject, for the tab until the commit is read.
    var subject: String
    /// The folder git is run in: the one the History pane showed it for.
    var folder: URL

    func isSame(as other: Source) -> Bool {
      hash == other.hash && folder == other.folder
    }
  }

  enum State {
    case loading
    case loaded(GitCommitDetails, [CommitPatch.File])
    case failed(String)
  }

  let id = UUID()
  let source: Source
  private(set) var state: State = .loading
  /// The repository's top folder, which the patch's paths are relative to.
  private(set) var root: URL?
  /// Files folded in the tab, by path.
  var folded: Set<String> = []

  init(_ source: Source) {
    self.source = source
  }

  /// The short hash and the subject; a parent opened from another commit's tab has its
  /// subject once read.
  var title: String {
    var subject = source.subject
    if subject.isEmpty, case .loaded(let details, _) = state { subject = details.commit.subject }
    let hash = source.hash.prefix(7)
    return subject.isEmpty ? String(hash) : "\(hash) \(subject)"
  }

  func load() async {
    guard case .loading = state else { return }
    let folder = source.folder
    do {
      let show = try await Git.run(
        [
          "-c", "log.showSignature=false", "show", "-s", "--decorate=full", "--no-color",
          "--format=\(GitCommitDetails.format)", source.hash, "--",
        ], in: folder)
      guard show.status == 0,
        let details = GitCommitDetails.parse(show: String(decoding: show.output, as: UTF8.self))
      else {
        fail(String(localized: "Git couldn’t read commit \(source.hash.prefix(7))."))
        return
      }
      let patch = try await Git.run(
        [
          "-c", "core.quotePath=false", "-c", "log.showSignature=false", "show", "--format=",
          "--patch", "--find-renames", "--diff-merges=first-parent", "--no-color",
          "--no-ext-diff", source.hash, "--",
        ], in: folder, timeout: .seconds(20))
      guard patch.status == 0 else {
        fail(String(localized: "Git couldn’t read the changes of this commit."))
        return
      }
      let top = try await Git.run(["rev-parse", "--show-toplevel"], in: folder)
      if top.status == 0 {
        let path = String(decoding: top.output, as: UTF8.self)
          .trimmingCharacters(in: .whitespacesAndNewlines)
        root = URL(filePath: path, directoryHint: .isDirectory)
      }
      let files = await Task.detached(priority: .userInitiated) {
        CommitPatch.parse(String(decoding: patch.output, as: UTF8.self))
      }.value
      state = .loaded(details, files)
    } catch {
      fail(String(localized: "Git couldn’t read commit \(source.hash.prefix(7))."))
    }
  }

  /// Unless the tab left before git answered (git stopped, or the wait cancelled): then it
  /// reads again when it shows.
  private func fail(_ message: String) {
    guard !Task.isCancelled else { return }
    state = .failed(message)
  }

  /// `path` of the patch in this Mac's checkout, if it is there now.
  func fileURL(_ path: String) -> URL? {
    guard let root else { return nil }
    let url = root.appending(path: path)
    return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
  }
}

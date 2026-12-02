import DrakarKit
import Foundation
import Observation

/// A changed file of the Changes pane in an editor tab: the whole file, its removed lines and
/// its added ones in place, as VS Code's inline diff editor shows one. Read only; it reads the
/// diff again while it shows, so it follows the agent's writes.
///
/// One tab per file and side: a file staged and changed again since has a tab for each, as
/// in VS Code. Not kept across launches, like a commit's tab.
@Observable final class ChangesTab: Identifiable {
  /// Which two versions of the file the tab compares.
  enum Side: Equatable {
    /// What is staged against HEAD.
    case staged
    /// The working tree against what is staged.
    case workingTree
    /// A file git doesn't track: all of it added.
    case untracked
    /// A conflicted file in the working tree, markers and all, against HEAD.
    case conflict

    var title: String {
      switch self {
      case .staged: String(localized: "Staged")
      case .workingTree: String(localized: "Working Tree")
      case .untracked: String(localized: "Untracked")
      case .conflict: String(localized: "Merge Conflict")
      }
    }
  }

  struct Source: Equatable {
    /// The repository's top folder, which `path` is relative to and git runs in.
    var root: URL
    var path: String
    /// Where a staged rename took it from.
    var originalPath: String?
    var side: Side

    /// The side of `change` a row of `group` shows.
    init(root: URL, change: GitStatus.Change, group: GitStatus.Group) {
      self.root = root
      path = change.path
      originalPath = change.originalPath
      side =
        switch group {
        case .merge: .conflict
        case .staged: .staged
        case .changes: change.code == "??" ? .untracked : .workingTree
        }
    }

    init(root: URL, path: String, originalPath: String? = nil, side: Side) {
      self.root = root
      self.path = path
      self.originalPath = originalPath
      self.side = side
    }

    func isSame(as other: Source) -> Bool {
      root == other.root && path == other.path && side == other.side
    }

    var name: String { (path as NSString).lastPathComponent }
  }

  enum State: Equatable {
    case loading
    /// The file's diff; nil once nothing differs on this side (the change was staged,
    /// committed or undone).
    case loaded(CommitPatch.File?)
    case failed(String)
  }

  /// Lines past which a file is cut, with a count of the rest: a lazy stack builds only the
  /// rows on screen, so a long file costs little, but a rewritten lockfile need not be read
  /// in full.
  nonisolated static let maxLines = 50_000

  let id = UUID()
  let source: Source
  private(set) var state: State = .loading
  /// Git's last answer, so that a reload bringing the same text changes nothing on screen.
  @ObservationIgnored private var lastOutput: Data?

  init(_ source: Source) {
    self.source = source
  }

  /// `name (Working Tree)`, as VS Code titles the tab.
  var title: String { "\(source.name) (\(source.side.title))" }

  /// The file in the checkout now, if it is there.
  var fileURL: URL? {
    let url = source.root.appending(path: source.path)
    return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
  }

  /// The arguments to `git` for this side, with every line of the file as context.
  var arguments: [String] {
    var arguments = [
      "-c", "core.quotePath=false", "diff", "--no-color", "--no-ext-diff",
      "--unified=\(Self.maxLines)", "--src-prefix=a/", "--dst-prefix=b/",
    ]
    switch source.side {
    case .staged:
      arguments += ["--cached", "--find-renames", "--"]
      arguments += [source.path] + (source.originalPath.map { [$0] } ?? [])
    case .workingTree:
      arguments += ["--", source.path]
    case .untracked:
      arguments += ["--no-index", "--", "/dev/null", source.path]
    case .conflict:
      arguments += ["HEAD", "--", source.path]
    }
    return arguments
  }

  /// Reads the diff, keeping what shows until git answers. A failure after a first read
  /// keeps that read on screen: the next one may well succeed.
  func load() async {
    do {
      let output = try await Git.run(arguments, in: source.root, timeout: .seconds(20))
      // 1 is `--no-index` saying the files differ.
      guard output.status == 0 || (source.side == .untracked && output.status == 1) else {
        fail(String(localized: "Git couldn’t read the changes of \(source.name)."))
        return
      }
      guard output.output != lastOutput || state == .loading else { return }
      lastOutput = output.output
      let file = await Task.detached(priority: .userInitiated) {
        CommitPatch.parse(String(decoding: output.output, as: UTF8.self), maxLines: Self.maxLines)
          .first
      }.value
      guard !Task.isCancelled else { return }
      state = .loaded(file)
    } catch {
      fail(String(localized: "Git couldn’t read the changes of \(source.name)."))
    }
  }

  private func fail(_ message: String) {
    guard !Task.isCancelled, case .loading = state else { return }
    state = .failed(message)
  }
}

/// A diff line's numbers in the old and the new file: nil on the side it isn't in.
struct DiffLineNumbers: Equatable {
  var old: Int?
  var new: Int?

  /// Each line's numbers, counting from the file's first line, as a diff with the whole file
  /// for context starts there; a gap moves both on by the lines it leaves out.
  static func number(_ lines: [DiffLine]) -> [DiffLineNumbers] {
    var old = 1
    var new = 1
    return lines.map { line in
      switch line.kind {
      case .context:
        defer {
          old += 1
          new += 1
        }
        return DiffLineNumbers(old: old, new: new)
      case .removed:
        defer { old += 1 }
        return DiffLineNumbers(old: old, new: nil)
      case .added:
        defer { new += 1 }
        return DiffLineNumbers(old: nil, new: new)
      case .gap(let count):
        old += count
        new += count
        return DiffLineNumbers(old: nil, new: nil)
      }
    }
  }
}

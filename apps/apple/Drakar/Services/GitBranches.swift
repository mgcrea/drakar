import DrakarKit
import Foundation

/// The work going on in a repository, for the sidebar's Branches pane: every worktree (the
/// main checkout first) with what it has that the base branch doesn't, and the local
/// branches with commits of their own that no worktree has checked out.
struct GitBranches: Equatable {
  struct Worktree: Identifiable, Equatable {
    let worktree: GitWorktree
    let isMain: Bool
    /// Files changed in it, when read: not for a folder that is gone, nor while the pane is
    /// folded.
    var changes: Int?
    /// Against the base branch; nil on the base branch itself, or when git can't say.
    var vsBase: Divergence?
    /// Against its upstream: nil without one.
    var upstream: Divergence?
    var committed: Date?

    var id: String { worktree.path }
    var url: URL { URL(filePath: worktree.path, directoryHint: .isDirectory) }
    var name: String { (worktree.path as NSString).lastPathComponent }
  }

  struct Branch: Identifiable, Equatable {
    let ref: GitBranchRef
    let vsBase: Divergence?
    var id: String { ref.name }
  }

  /// Equatable, so that a poll which read the same tells no view.
  enum Result: Equatable {
    case repository(GitBranches)
    case noRepository
    case unavailable
  }

  /// What work is measured against (`GitBranchRef.base`); nil in a repository without
  /// branches.
  let base: String?
  let mainCheckout: URL
  let worktrees: [Worktree]
  /// Not checked out anywhere, with commits the base doesn't have (all of them when git
  /// can't count), newest first.
  let branches: [Branch]

  /// Linked worktrees and branches of their own: the folded pane's count.
  var ongoing: Int { worktrees.count(where: { !$0.isMain }) + branches.count }

  /// Whether `worktree`'s branch has nothing the base lacks: merged, or never committed to.
  func isMerged(_ worktree: Worktree) -> Bool {
    guard let branch = worktree.worktree.branch, branch != base else { return false }
    return worktree.vsBase?.ahead == 0
  }

  /// Why `worktree` can't be removed now, if it can't; git's own refusals are left to git.
  /// `windowFolders` are the open windows' folders with their links resolved, as git names
  /// worktrees; `sessions` counts those running in it.
  func blocker(removing worktree: Worktree, windowFolders: [String], sessions: Int) -> String? {
    if worktree.isMain { return String(localized: "It is the main checkout") }
    // `git worktree remove` deletes the folder whole, a worktree made inside it with it:
    // the inner one's sessions and changes are counted on its own row, not this one's.
    if worktrees.contains(where: {
      $0.id != worktree.id && ProjectPath.contains(worktree.id, $0.id)
    }) {
      return String(localized: "Another worktree is inside it")
    }
    if windowFolders.contains(where: { ProjectPath.contains(worktree.id, $0) }) {
      return String(localized: "A Drakar window is open in it")
    }
    if sessions > 0 { return String(localized: "Close its sessions first") }
    if (worktree.changes ?? 0) > 0 { return String(localized: "It has uncommitted changes") }
    if worktree.worktree.isLocked { return String(localized: "It is locked") }
    return nil
  }

  /// This read with the changed-file counts of `kept` where it has none of its own.
  func keepingChanges(of kept: GitBranches) -> GitBranches {
    let counts = Dictionary(
      kept.worktrees.compactMap { worktree in worktree.changes.map { (worktree.id, $0) } },
      uniquingKeysWith: { a, _ in a })
    let worktrees = worktrees.map { worktree in
      var worktree = worktree
      if worktree.changes == nil { worktree.changes = counts[worktree.id] }
      return worktree
    }
    return GitBranches(
      base: base, mainCheckout: mainCheckout, worktrees: worktrees, branches: branches)
  }

  /// Reads the repository `folder` is in, counting each worktree's changed files only when
  /// `withChanges`.
  static func read(in folder: URL, withChanges: Bool) async -> Result {
    do {
      let list = try await Git.run(["worktree", "list", "--porcelain"], in: folder)
      guard list.status == 0 else {
        let error = String(decoding: list.errors, as: UTF8.self)
        return error.hasPrefix("fatal: not a git repository") ? .noRepository : .unavailable
      }
      let all = GitWorktree.parse(porcelain: String(decoding: list.output, as: UTF8.self))
      // A bare repository has no main checkout: its worktrees are all linked ones.
      let hasMainCheckout = all.first.map { !$0.isBare } ?? false
      let listed = all.filter { !$0.isBare }
      guard let main = listed.first else { return .unavailable }
      let mainURL = URL(filePath: main.path, directoryHint: .isDirectory)
      try Task.checkCancellation()

      let refs = try await Git.run(
        ["for-each-ref", "--format=\(GitBranchRef.format)", "refs/heads"], in: mainURL)
      guard refs.status == 0 else { return .unavailable }
      let branches = GitBranchRef.parse(forEachRef: String(decoding: refs.output, as: UTF8.self))
      let base = GitBranchRef.base(among: branches, mainCheckout: main.branch)
      var vsBase: [String: Divergence] = [:]
      if let base {
        // `ahead-behind` is git 2.41's; an older git leaves the counts out.
        let counts = try await Git.run(
          [
            "for-each-ref", "--format=%(refname)%00%(ahead-behind:refs/heads/\(base))",
            "refs/heads",
          ],
          in: mainURL)
        if counts.status == 0 {
          vsBase = GitBranchRef.parse(aheadBehind: String(decoding: counts.output, as: UTF8.self))
        }
      }
      try Task.checkCancellation()

      let byName = Dictionary(branches.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
      let changes = withChanges ? await changeCounts(listed) : [:]
      var worktrees = listed.enumerated().map { index, worktree in
        let ref = worktree.branch.flatMap { byName[$0] }
        return Worktree(
          worktree: worktree, isMain: index == 0 && hasMainCheckout,
          changes: changes[worktree.path],
          vsBase: worktree.branch == base ? nil : worktree.branch.flatMap { vsBase[$0] },
          upstream: ref?.upstream, committed: ref?.committed)
      }
      // The main checkout first, then the latest work: git lists the rest by name.
      worktrees[(hasMainCheckout ? 1 : 0)...].sort {
        ($0.committed ?? .distantPast, $1.name) > ($1.committed ?? .distantPast, $0.name)
      }
      let checkedOut = Set(listed.compactMap(\.branch))
      let others =
        branches
        .filter { !checkedOut.contains($0.name) && $0.name != base }
        .map { Branch(ref: $0, vsBase: vsBase[$0.name]) }
        .filter { $0.vsBase.map { $0.ahead > 0 } ?? true }
        .sorted { ($0.ref.committed ?? .distantPast) > ($1.ref.committed ?? .distantPast) }
      return .repository(
        GitBranches(base: base, mainCheckout: mainURL, worktrees: worktrees, branches: others))
    } catch {
      return .unavailable
    }
  }

  /// Each worktree's changed files, read a few at a time and counted here, as the Changes
  /// pane counts them.
  private static func changeCounts(_ worktrees: [GitWorktree]) async -> [String: Int] {
    let folders = worktrees.filter { !$0.isPrunable }.map(\.path)
    let outputs = await withTaskGroup(of: (String, Data?).self) { group in
      var pending = folders.makeIterator()
      func next() {
        guard let path = pending.next() else { return }
        group.addTask {
          let folder = URL(filePath: path, directoryHint: .isDirectory)
          let status = try? await Git.run(
            ["status", "--porcelain=v2", "-z", "--untracked-files=all"], in: folder)
          return (path, status?.status == 0 ? status?.output : nil)
        }
      }
      for _ in 0..<4 { next() }
      var outputs: [String: Data] = [:]
      for await (path, output) in group {
        if let output { outputs[path] = output }
        next()
      }
      return outputs
    }
    return outputs.mapValues { output in
      let changes = GitStatus(root: URL(filePath: "/"), output: output).changes
      return Set(changes.map(\.path)).count
    }
  }

  /// Removes `worktree` the way `git worktree remove` does, which refuses one with changes or
  /// a lock and forgets one whose folder is gone, then deletes its branch when
  /// `deletingBranch`, which `git branch -d` refuses unless merged. Answers git's complaint,
  /// if any.
  func remove(_ worktree: Worktree, deletingBranch: Bool) async -> String? {
    // No timeout worth the name: a process stopped part way through leaves the folder half
    // deleted and still registered. A worktree full of build products takes a while.
    if let failure = await Self.write(
      ["worktree", "remove", worktree.worktree.path], in: mainCheckout, timeout: .seconds(1800))
    {
      return failure
    }
    guard deletingBranch, let branch = worktree.worktree.branch else { return nil }
    return await Self.write(["branch", "-d", branch], in: mainCheckout, timeout: .seconds(60))
  }

  private static func write(
    _ arguments: [String], in folder: URL, timeout: Duration
  ) async -> String? {
    do {
      let output = try await Git.run(arguments, in: folder, timeout: timeout)
      guard output.status != 0 else { return nil }
      let message = String(decoding: output.errors, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return message.isEmpty
        ? String(localized: "git \(arguments.joined(separator: " ")) failed.") : message
    } catch {
      return error.localizedDescription
    }
  }
}

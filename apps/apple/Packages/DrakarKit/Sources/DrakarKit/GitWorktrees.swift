import Foundation

/// One working tree of a repository, as `git worktree list --porcelain` lists it: the main
/// checkout first, then every linked worktree wherever it lives (`.claude/worktrees/<name>`,
/// `../repo-feature`).
public struct GitWorktree: Sendable, Equatable, Identifiable {
  public var path: String
  /// The commit checked out; nil in a bare repository.
  public var head: String?
  /// The branch checked out, without `refs/heads/`; nil when detached.
  public var branch: String?
  public var isBare = false
  public var isLocked = false
  /// Its folder is gone: `git worktree prune` would forget it.
  public var isPrunable = false

  public var id: String { path }

  public init(
    path: String, head: String? = nil, branch: String? = nil, isBare: Bool = false,
    isLocked: Bool = false, isPrunable: Bool = false
  ) {
    self.path = path
    self.head = head
    self.branch = branch
    self.isBare = isBare
    self.isLocked = isLocked
    self.isPrunable = isPrunable
  }

  /// The branch, or the commit's short id when detached.
  public var title: String {
    branch ?? head.map { String($0.prefix(7)) } ?? (path as NSString).lastPathComponent
  }

  /// `git worktree list --porcelain`: blank-line separated records of `key value` lines.
  public static func parse(porcelain text: String) -> [GitWorktree] {
    var worktrees: [GitWorktree] = []
    var current: GitWorktree?
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      if line.isEmpty {
        if let current { worktrees.append(current) }
        current = nil
        continue
      }
      let key = line.prefix { $0 != " " }
      let value = line.count > key.count ? String(line.dropFirst(key.count + 1)) : ""
      switch key {
      case "worktree": current = GitWorktree(path: ProjectPath.normalize(value))
      case "HEAD": current?.head = value
      case "branch":
        current?.branch = value.hasPrefix("refs/heads/") ? String(value.dropFirst(11)) : value
      case "bare": current?.isBare = true
      case "locked": current?.isLocked = true
      case "prunable": current?.isPrunable = true
      default: continue
      }
    }
    if let current { worktrees.append(current) }
    return worktrees
  }

  /// The worktree a folder sits in: the deepest one containing it, since the main checkout
  /// contains the worktrees under its `.claude/worktrees`.
  public static func owner(of folder: String, among worktrees: [GitWorktree]) -> GitWorktree? {
    worktrees.filter { ProjectPath.contains($0.path, folder) }
      .max { $0.path.utf8.count < $1.path.utf8.count }
  }
}

/// A local branch, as `git for-each-ref refs/heads` reads it with `GitBranchRef.format`.
public struct GitBranchRef: Sendable, Equatable, Identifiable {
  public var name: String
  public var commit: String
  public var committed: Date?
  /// Against its upstream: nil without one.
  public var upstream: Divergence?
  /// Its upstream was deleted.
  public var upstreamGone = false

  public var id: String { name }

  public init(
    name: String, commit: String, committed: Date? = nil, upstream: Divergence? = nil,
    upstreamGone: Bool = false
  ) {
    self.name = name
    self.commit = commit
    self.committed = committed
    self.upstream = upstream
    self.upstreamGone = upstreamGone
  }

  /// One field per NUL, one branch per line: a branch name holds neither.
  public static let format =
    "%(refname)%00%(objectname)%00%(committerdate:unix)%00%(upstream)%00%(upstream:track,nobracket)"

  public static func parse(forEachRef text: String) -> [GitBranchRef] {
    text.split(separator: "\n").compactMap { line in
      let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
      guard fields.count >= 5, fields[0].hasPrefix("refs/heads/") else { return nil }
      let track = fields[4]
      var upstream: Divergence?
      if !fields[3].isEmpty, track != "gone" {
        upstream = Divergence(
          ahead: Self.count(after: "ahead ", in: track),
          behind: Self.count(after: "behind ", in: track))
      }
      return GitBranchRef(
        name: String(fields[0].dropFirst(11)), commit: fields[1],
        committed: TimeInterval(fields[2]).map { Date(timeIntervalSince1970: $0) },
        upstream: upstream, upstreamGone: track == "gone")
    }
  }

  /// `ahead 3, behind 1` → 3 for `ahead `.
  private static func count(after label: String, in track: String) -> Int {
    guard let range = track.range(of: label) else { return 0 }
    return Int(track[range.upperBound...].prefix { $0.isNumber }) ?? 0
  }

  /// The branch work is measured against: `main`, else `master`, else what the main checkout
  /// has checked out.
  public static func base(among branches: [GitBranchRef], mainCheckout: String?) -> String? {
    let names = Set(branches.map(\.name))
    return ["main", "master"].first(where: names.contains) ?? mainCheckout
  }

  /// `git for-each-ref --format=%(refname)%00%(ahead-behind:<base>)`: each branch's commits
  /// ahead of and behind the base.
  public static func parse(aheadBehind text: String) -> [String: Divergence] {
    var result: [String: Divergence] = [:]
    for line in text.split(separator: "\n") {
      let fields = line.split(separator: "\0", omittingEmptySubsequences: false)
      guard fields.count == 2, fields[0].hasPrefix("refs/heads/") else { continue }
      let counts = fields[1].split(separator: " ").compactMap { Int($0) }
      guard counts.count == 2 else { continue }
      result[String(fields[0].dropFirst(11))] = Divergence(ahead: counts[0], behind: counts[1])
    }
    return result
  }
}

/// Commits on one side only of two branches.
public struct Divergence: Sendable, Equatable {
  public var ahead: Int
  public var behind: Int

  public init(ahead: Int, behind: Int) {
    self.ahead = ahead
    self.behind = behind
  }

  public var isEven: Bool { ahead == 0 && behind == 0 }
}

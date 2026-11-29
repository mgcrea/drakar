import DrakarKit
import Foundation

/// The commits the sidebar's History pane shows for a folder: those of the branch checked out
/// there, of its upstream and of the base branch, newest first, so that a worktree's branch
/// shows where it left the base and what it has not pushed.
struct GitHistory {
  /// Where HEAD and the branches are. While they stay put the log is the same, and isn't
  /// read again.
  struct Refs: Equatable {
    /// HEAD's commit; nil in a repository without one.
    var head: String?
    /// The branch checked out; nil on a detached HEAD.
    var branch: String?
    /// The branch's upstream, as a full ref (`refs/remotes/origin/main`).
    var upstream: String?
    /// What work is measured against (`GitBranchRef.base`).
    var base: String?
    /// Every local and remote branch with its commit: one moving changes the labels.
    var listing: String
  }

  enum Result {
    case repository(GitHistory)
    case noRepository
    case unavailable
  }

  let refs: Refs
  /// Nil while the pane is folded: only the unpushed count is read then.
  let commits: [GitCommit]?
  /// One per commit, the graph's lanes.
  let rows: [GitGraph.Row]
  /// The log went on past `limit`.
  let hasMore: Bool
  /// How many commits were asked for.
  let limit: Int
  /// HEAD's commits its upstream doesn't have; nil without an upstream.
  let unpushed: Set<String>?

  /// Commits a read asks for at first, and each Show More adds.
  static let page = 100
  /// Unpushed commits counted at most.
  static let maxUnpushed = 1_000

  /// The ones shown in the graph: HEAD, its upstream and the base, once each.
  var heads: [String] {
    var heads = refs.head == nil ? [] : ["HEAD"]
    if let upstream = refs.upstream { heads.append(upstream) }
    if let base = refs.base, base != refs.branch { heads.append("refs/heads/\(base)") }
    return heads
  }

  /// The colour lanes and their commits, ready to draw: `commits` and `rows` side by side.
  var entries: [(commit: GitCommit, row: GitGraph.Row)] {
    Array(zip(commits ?? [], rows))
  }

  /// Graph columns the widest row needs.
  var graphWidth: Int { rows.map(\.width).max() ?? 1 }

  // MARK: - Reading

  enum RefsResult {
    case refs(Refs)
    case noRepository
    case unavailable
  }

  static func readRefs(in folder: URL) async -> RefsResult {
    do {
      let listing = try await Git.run(
        [
          "for-each-ref", "--format=%(HEAD)%00%(refname)%00%(objectname)%00%(upstream)",
          "refs/heads", "refs/remotes",
        ], in: folder)
      guard listing.status == 0 else {
        let error = String(decoding: listing.errors, as: UTF8.self)
        return error.hasPrefix("fatal: not a git repository") ? .noRepository : .unavailable
      }
      let head = try await Git.run(["rev-parse", "--verify", "--quiet", "HEAD"], in: folder)
      let text = String(decoding: listing.output, as: UTF8.self)
      var refs = Refs(
        head: head.status == 0
          ? String(decoding: head.output, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines) : nil,
        listing: text)
      var locals: [String] = []
      for line in text.split(separator: "\n") {
        let fields = line.split(separator: "\0", omittingEmptySubsequences: false)
          .map(String.init)
        guard fields.count >= 4, fields[1].hasPrefix("refs/heads/") else { continue }
        let name = String(fields[1].dropFirst("refs/heads/".count))
        locals.append(name)
        if fields[0] == "*" {
          refs.branch = name
          refs.upstream = fields[3].isEmpty ? nil : fields[3]
        }
      }
      refs.base = ["main", "master"].first(where: locals.contains)
      return .refs(refs)
    } catch {
      return .unavailable
    }
  }

  /// HEAD's commits the upstream lacks; nil without an upstream, or one git can't find.
  static func readUnpushed(_ refs: Refs, in folder: URL) async -> Set<String>? {
    guard refs.head != nil, let upstream = refs.upstream,
      let listed = try? await Git.run(
        ["rev-list", "--max-count=\(maxUnpushed)", "HEAD", "^\(upstream)", "--"], in: folder),
      listed.status == 0
    else { return nil }
    return Set(
      String(decoding: listed.output, as: UTF8.self).split(separator: "\n").map(String.init))
  }

  /// The first `limit` commits of `heads`, and whether there are more; nil when git fails.
  static func readLog(heads: [String], limit: Int, in folder: URL) async -> (
    commits: [GitCommit], hasMore: Bool
  )? {
    guard !heads.isEmpty else { return ([], false) }
    guard
      let log = try? await Git.run(
        [
          "-c", "log.showSignature=false", "log", "--topo-order", "--decorate=full", "--no-color",
          "--format=\(GitCommit.format)", "--max-count=\(limit + 1)",
        ] + heads + ["--"], in: folder, timeout: .seconds(15)),
      log.status == 0
    else { return nil }
    var commits = GitCommit.parse(log: String(decoding: log.output, as: UTF8.self))
    let hasMore = commits.count > limit
    if hasMore { commits.removeLast(commits.count - limit) }
    return (commits, hasMore)
  }

  init(
    refs: Refs, commits: [GitCommit]?, hasMore: Bool = false, limit: Int = page,
    unpushed: Set<String>?
  ) {
    self.refs = refs
    self.commits = commits
    rows = commits.map(GitGraph.layout) ?? []
    self.hasMore = hasMore
    self.limit = limit
    self.unpushed = unpushed
  }
}

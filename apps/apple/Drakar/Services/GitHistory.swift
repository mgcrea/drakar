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

    /// The remote a branch without an upstream is published to: `origin`, or the only one.
    var publishRemote: String? {
      var remotes: Set<String> = []
      for line in listing.split(separator: "\n") {
        let fields = line.split(separator: "\0", omittingEmptySubsequences: false)
        guard fields.count >= 2, fields[1].hasPrefix("refs/remotes/") else { continue }
        let name = fields[1].dropFirst("refs/remotes/".count).prefix { $0 != "/" }
        if !name.isEmpty { remotes.insert(String(name)) }
      }
      if remotes.contains("origin") { return "origin" }
      return remotes.count == 1 ? remotes.first : nil
    }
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
  /// How many of the upstream's commits HEAD doesn't have, as of the last fetch; nil
  /// without an upstream.
  let behind: Int?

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

  /// How many commits the upstream has that HEAD lacks; nil without an upstream.
  static func readBehind(_ refs: Refs, in folder: URL) async -> Int? {
    guard refs.head != nil, let upstream = refs.upstream,
      let listed = try? await Git.run(
        ["rev-list", "--count", upstream, "^HEAD", "--"], in: folder),
      listed.status == 0
    else { return nil }
    return Int(
      String(decoding: listed.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    )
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
    unpushed: Set<String>?, behind: Int? = nil
  ) {
    self.refs = refs
    self.commits = commits
    rows = commits.map(GitGraph.layout) ?? []
    self.hasMore = hasMore
    self.limit = limit
    self.unpushed = unpushed
    self.behind = behind
  }
}

/// What the History pane's sync button does to the branch checked out in a folder: pull the
/// upstream's commits when it has some (fast-forward only), then push the branch's; or
/// publish a branch that has no upstream yet.
enum GitSync {
  enum Action: Equatable {
    /// Pull `behind` commits if any, then push `ahead` if any.
    case sync(ahead: Int, behind: Int)
    /// Push the branch to `remote` and track it there.
    case publish(branch: String, remote: String)
  }

  /// What the button offers for this history; nil when there is nothing to do.
  static func action(for history: GitHistory) -> Action? {
    guard history.refs.head != nil, let branch = history.refs.branch else { return nil }
    if history.refs.upstream == nil {
      return history.refs.publishRemote.map { .publish(branch: branch, remote: $0) }
    }
    let ahead = history.unpushed?.count ?? 0
    let behind = history.behind ?? 0
    return ahead > 0 || behind > 0 ? .sync(ahead: ahead, behind: behind) : nil
  }

  /// Runs `action` in `folder`; nil once done, else what went wrong, in git's words.
  /// `environment` is the login shell's unless given: its PATH finds credential helpers,
  /// its SSH_AUTH_SOCK the agent a terminal's push would use.
  static func run(
    _ action: Action, in folder: URL, environment given: [String: String]? = nil
  ) async -> String? {
    var environment: [String: String]
    if let given {
      environment = given
    } else {
      environment = await AgentSession.environment.value
    }
    // Nothing may ask on a terminal there isn't.
    environment["GIT_TERMINAL_PROMPT"] = "0"
    let steps: [[String]]
    switch action {
    case .sync(let ahead, let behind):
      steps =
        (behind > 0 ? [["pull", "--ff-only", "--no-rebase"]] : []) + (ahead > 0 ? [["push"]] : [])
    case .publish(let branch, let remote):
      steps = [["push", "--set-upstream", remote, branch]]
    }
    for step in steps {
      do {
        let output = try await Git.run(
          step, in: folder, environment: environment, timeout: .seconds(120))
        if output.timedOut {
          return String(localized: "git \(step[0]) took too long and was stopped.")
        }
        guard output.status == 0 else { return message(from: output) }
      } catch {
        return error.localizedDescription
      }
    }
    return nil
  }

  private static func message(from output: ProcessRunner.Output) -> String {
    let text = String(decoding: output.errors, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if text.contains("Not possible to fast-forward") || text.contains("have diverged") {
      return String(
        localized: "The branch and its upstream have diverged. Merge or rebase it, then sync again."
      )
    }
    return text.isEmpty ? String(localized: "git exited with status \(output.status).") : text
  }
}

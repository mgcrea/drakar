import Foundation

/// A commit as the sidebar's History pane lists it, read by `git log` with `GitCommit.format`.
public struct GitCommit: Sendable, Equatable, Identifiable {
  public var hash: String
  /// First parent first; none for a root commit.
  public var parents: [String]
  public var author: String
  public var authorEmail: String
  public var date: Date
  /// The refs pointing at it, as `--decorate=full` names them.
  public var refs: [GitRefLabel]
  public var subject: String

  public var id: String { hash }
  public var shortHash: String { String(hash.prefix(7)) }
  public var isMerge: Bool { parents.count > 1 }

  public init(
    hash: String, parents: [String] = [], author: String = "", authorEmail: String = "",
    date: Date = .distantPast, refs: [GitRefLabel] = [], subject: String = ""
  ) {
    self.hash = hash
    self.parents = parents
    self.author = author
    self.authorEmail = authorEmail
    self.date = date
    self.refs = refs
    self.subject = subject
  }

  /// One field per NUL, one commit per line: `%s` is the subject alone, on one line. Read
  /// with `--decorate=full`, so that a local branch and a remote one named alike differ.
  public static let format = "%H%x00%P%x00%an%x00%ae%x00%at%x00%D%x00%s"

  public static func parse(log text: String) -> [GitCommit] {
    text.split(separator: "\n").compactMap { line in
      let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
      guard fields.count >= 7, !fields[0].isEmpty else { return nil }
      return GitCommit(
        hash: fields[0], parents: fields[1].split(separator: " ").map(String.init),
        author: fields[2], authorEmail: fields[3],
        date: TimeInterval(fields[4]).map { Date(timeIntervalSince1970: $0) } ?? .distantPast,
        refs: GitRefLabel.parse(decorations: fields[5]),
        // A subject holding a NUL is cut there by git already; one holding the separator
        // can't, so the rest is the subject.
        subject: fields[6...].joined(separator: " "))
    }
  }
}

/// A branch, tag or HEAD on a commit of the History pane.
public struct GitRefLabel: Sendable, Equatable, Hashable {
  public enum Kind: Sendable, Equatable, Hashable {
    case branch, remote, tag
    /// A detached HEAD: no branch checked out.
    case head
  }

  public var name: String
  public var kind: Kind
  /// The branch checked out (`HEAD -> main`), or a detached HEAD itself.
  public var isHead: Bool

  public init(name: String, kind: Kind, isHead: Bool = false) {
    self.name = name
    self.kind = kind
    self.isHead = isHead
  }

  /// `%D` read with `--decorate=full`: `HEAD -> refs/heads/main, refs/remotes/origin/main,
  /// tag: refs/tags/v1.0`. A remote's own HEAD is left out, as VS Code leaves it out: it only
  /// repeats the branch beside it. The checked-out branch comes first.
  public static func parse(decorations text: String) -> [GitRefLabel] {
    let labels: [GitRefLabel] = text.components(separatedBy: ", ").compactMap { part in
      var ref = part.trimmingCharacters(in: .whitespaces)
      var isHead = false
      if ref == "HEAD" { return GitRefLabel(name: "HEAD", kind: .head, isHead: true) }
      if ref.hasPrefix("HEAD -> ") {
        ref.removeFirst("HEAD -> ".count)
        isHead = true
      }
      if ref.hasPrefix("tag: ") { ref.removeFirst("tag: ".count) }
      if let name = ref.dropping(prefix: "refs/heads/") {
        return GitRefLabel(name: name, kind: .branch, isHead: isHead)
      }
      if let name = ref.dropping(prefix: "refs/remotes/") {
        return name.hasSuffix("/HEAD") ? nil : GitRefLabel(name: name, kind: .remote)
      }
      if let name = ref.dropping(prefix: "refs/tags/") {
        return GitRefLabel(name: name, kind: .tag)
      }
      // `refs/stash` and the like: not a branch anyone looks for here.
      return nil
    }
    return labels.filter(\.isHead) + labels.filter { !$0.isHead }
  }
}

extension String {
  fileprivate func dropping(prefix: String) -> String? {
    hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
  }
}

/// The lanes of a commit graph, as VS Code's Source Control graph draws them: each commit in
/// the lane of the child that led to it, a branch's lanes meeting where it forks, a merge's
/// second parent drawn off to a lane of its own.
///
/// Columns are not packed after a lane ends: the next lane to open takes the first free one,
/// so a line never jumps sideways while it runs.
public enum GitGraph {
  public struct Row: Sendable, Equatable {
    /// The commit's column.
    public var column: Int
    /// The colour of the commit's lane, an index into the view's palette.
    public var color: Int
    public var segments: [Segment]
    /// Columns the row spans: the graph's width at this row.
    public var width: Int
  }

  /// A line within one row, from one point to another. Points are a column's top edge, its
  /// middle (the commit's dot) or its bottom edge.
  public struct Segment: Sendable, Equatable {
    public enum End: Sendable, Equatable { case top, middle, bottom }

    public var from: (column: Int, end: End)
    public var to: (column: Int, end: End)
    public var color: Int

    public init(from: (Int, End), to: (Int, End), color: Int) {
      self.from = from
      self.to = to
      self.color = color
    }

    public static func == (a: Segment, b: Segment) -> Bool {
      a.from == b.from && a.to == b.to && a.color == b.color
    }
  }

  /// One row per commit of `commits`, children before parents (`git log --topo-order`).
  /// Parents outside the list keep their lane open to the bottom.
  public static func layout(_ commits: [GitCommit]) -> [Row] {
    /// Per column, the commit the lane goes on to and its colour; nil where none runs.
    var lanes: [(hash: String, color: Int)?] = []
    var nextColor = 0
    func newColor() -> Int {
      defer { nextColor += 1 }
      return nextColor
    }
    func freeColumn() -> Int {
      if let free = lanes.firstIndex(where: { $0 == nil }) { return free }
      lanes.append(nil)
      return lanes.count - 1
    }

    var rows: [Row] = []
    rows.reserveCapacity(commits.count)
    for commit in commits {
      var segments: [Segment] = []
      let arriving = lanes.indices.filter { lanes[$0]?.hash == commit.hash }
      let column: Int
      let color: Int
      if let first = arriving.first, let lane = lanes[first] {
        column = first
        color = lane.color
      } else {
        // A tip: nothing above leads to it.
        column = freeColumn()
        color = newColor()
      }
      for index in arriving {
        if let lane = lanes[index] {
          segments.append(Segment(from: (index, .top), to: (column, .middle), color: lane.color))
        }
        lanes[index] = nil
      }
      for index in lanes.indices {
        if let lane = lanes[index] {
          segments.append(Segment(from: (index, .top), to: (index, .bottom), color: lane.color))
        }
      }
      for (position, parent) in commit.parents.enumerated() {
        if position > 0, let existing = lanes.firstIndex(where: { $0?.hash == parent }),
          let lane = lanes[existing]
        {
          // A merge from a line already drawn: join it.
          segments.append(
            Segment(from: (column, .middle), to: (existing, .bottom), color: lane.color))
          continue
        }
        if position == 0 {
          lanes[column] = (parent, color)
          segments.append(Segment(from: (column, .middle), to: (column, .bottom), color: color))
        } else {
          let target = freeColumn()
          let laneColor = newColor()
          lanes[target] = (parent, laneColor)
          segments.append(
            Segment(from: (column, .middle), to: (target, .bottom), color: laneColor))
        }
      }
      while let last = lanes.last, last == nil { lanes.removeLast() }
      let width =
        segments.reduce(column + 1) { max($0, max($1.from.column, $1.to.column) + 1) }
      rows.append(Row(column: column, color: color, segments: segments, width: width))
    }
    return rows
  }
}

/// The files a commit changed, as `git show --patch` prints them.
public enum CommitPatch {
  public struct File: Sendable, Equatable, Identifiable {
    public enum Status: Sendable, Equatable {
      case modified, added, deleted, renamed
    }

    public var path: String
    /// Where a rename took it from.
    public var oldPath: String?
    public var status: Status
    public var isBinary: Bool
    /// Its hunks, gaps between them; at most `maxLines`.
    public var lines: [DiffLine]
    /// Lines left out past `maxLines`.
    public var omittedLines: Int
    public var added: Int
    public var removed: Int

    public var id: String { path }
  }

  /// `text` split per file. A file of more than `maxLines` keeps its first ones and counts
  /// the rest, so that a rewritten lockfile doesn't build thousands of rows.
  public static func parse(_ text: String, maxLines: Int = 2_000) -> [File] {
    var files: [File] = []
    var current: File?
    var header = true
    /// The first old line after the previous hunk, for the gap before the next.
    var previousEnd: Int?

    func finish() {
      if let current { files.append(current) }
      current = nil
    }

    for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(raw)
      if line.hasPrefix("diff --git ") {
        finish()
        current = File(
          path: Self.path(fromDiffLine: line), oldPath: nil, status: .modified, isBinary: false,
          lines: [], omittedLines: 0, added: 0, removed: 0)
        header = true
        previousEnd = nil
        continue
      }
      guard var file = current else { continue }
      defer { current = file }
      if header {
        if line.hasPrefix("@@") {
          header = false
        } else {
          if line.hasPrefix("new file mode") { file.status = .added }
          if line.hasPrefix("deleted file mode") { file.status = .deleted }
          if let from = line.dropping(prefix: "rename from ") {
            file.oldPath = unquoted(from)
            file.status = .renamed
          }
          if let to = line.dropping(prefix: "rename to ") { file.path = unquoted(to) }
          if line.hasPrefix("Binary files ") || line == "GIT binary patch" {
            file.isBinary = true
          }
          if let path = line.dropping(prefix: "+++ "), path != "/dev/null" {
            file.path = unquoted(String(path.dropping(prefix: "b/") ?? path))
          } else if let path = line.dropping(prefix: "--- "), path != "/dev/null",
            file.status == .deleted
          {
            file.path = unquoted(String(path.dropping(prefix: "a/") ?? path))
          }
          continue
        }
      }
      if line.hasPrefix("@@") {
        if let (start, count) = oldRange(line) {
          if let previousEnd, start > previousEnd {
            append(DiffLine(.gap(start - previousEnd), ""), to: &file, maxLines: maxLines)
          }
          previousEnd = start + count
        }
        continue
      }
      if line.hasPrefix("\\") { continue }
      switch line.first {
      case "+":
        file.added += 1
        append(DiffLine(.added, String(line.dropFirst())), to: &file, maxLines: maxLines)
      case "-":
        file.removed += 1
        append(DiffLine(.removed, String(line.dropFirst())), to: &file, maxLines: maxLines)
      case " ":
        append(DiffLine(.context, String(line.dropFirst())), to: &file, maxLines: maxLines)
      default:
        // The empty line the text ends with, or anything git adds that isn't a diff line.
        break
      }
    }
    finish()
    return files
  }

  private static func append(_ line: DiffLine, to file: inout File, maxLines: Int) {
    if file.lines.count < maxLines {
      file.lines.append(line)
    } else if case .gap = line.kind {
    } else {
      file.omittedLines += 1
    }
  }

  /// `diff --git a/x b/x`: the second half, when the two halves name the same file (a
  /// path with ` b/` in it can't be split otherwise). `+++`, or a rename's lines, correct it.
  private static func path(fromDiffLine line: String) -> String {
    let rest = String(line.dropFirst("diff --git ".count))
    let halves = rest.count - 1
    if halves > 0, halves % 2 == 0 {
      let middle = rest.index(rest.startIndex, offsetBy: halves / 2)
      let a = rest[..<middle]
      let b = rest[rest.index(after: middle)...]
      if a.dropFirst(2) == b.dropFirst(2), a.hasPrefix("a/"), b.hasPrefix("b/") {
        return String(b.dropFirst(2))
      }
    }
    if let range = rest.range(of: " b/", options: .backwards) {
      return String(rest[range.upperBound...])
    }
    return rest
  }

  /// A path git quoted for holding a tab, a newline or a quote: its quotes gone.
  private static func unquoted(_ path: String) -> String {
    guard path.count >= 2, path.hasPrefix("\""), path.hasSuffix("\"") else { return path }
    return String(path.dropFirst().dropLast())
      .replacingOccurrences(of: "\\\"", with: "\"")
      .replacingOccurrences(of: "\\t", with: "\t")
      .replacingOccurrences(of: "\\\\", with: "\\")
  }

  /// The old side of a `@@ -a,b +c,d @@` header, as `PatchText` reads it.
  private static func oldRange(_ header: String) -> (start: Int, count: Int)? {
    guard let minus = header.split(separator: " ").first(where: { $0.hasPrefix("-") }) else {
      return nil
    }
    let parts = minus.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
    guard let start = Int(parts[0]) else { return nil }
    let count = parts.count > 1 ? Int(parts[1]) : 1
    guard let count else { return nil }
    return (count == 0 ? start + 1 : start, count)
  }
}

/// A commit's whole message and who made it, for its tab: `git show -s` with
/// `GitCommitDetails.format`.
public struct GitCommitDetails: Sendable, Equatable {
  public var commit: GitCommit
  /// The message after its subject, trimmed; empty when there is none.
  public var body: String
  public var committer: String
  public var committed: Date

  /// As `GitCommit.format`, then the committer, and the raw message last, since it runs over
  /// several lines.
  public static let format = "%H%x00%P%x00%an%x00%ae%x00%at%x00%D%x00%cn%x00%ct%x00%B"

  public static func parse(show text: String) -> GitCommitDetails? {
    let fields = text.split(separator: "\0", maxSplits: 8, omittingEmptySubsequences: false)
      .map(String.init)
    guard fields.count == 9, !fields[0].isEmpty else { return nil }
    let message = fields[8].trimmingCharacters(in: .whitespacesAndNewlines)
    let subject = message.prefix { $0 != "\n" }
    let body = message.dropFirst(subject.count).trimmingCharacters(in: .whitespacesAndNewlines)
    let commit = GitCommit(
      hash: fields[0].trimmingCharacters(in: .whitespacesAndNewlines),
      parents: fields[1].split(separator: " ").map(String.init),
      author: fields[2], authorEmail: fields[3],
      date: TimeInterval(fields[4]).map { Date(timeIntervalSince1970: $0) } ?? .distantPast,
      refs: GitRefLabel.parse(decorations: fields[5]), subject: String(subject))
    return GitCommitDetails(
      commit: commit, body: body, committer: fields[6],
      committed: TimeInterval(fields[7]).map { Date(timeIntervalSince1970: $0) } ?? commit.date)
  }
}

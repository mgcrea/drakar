import Foundation

/// What a review looks at (docs/superpowers/specs/2026-11-28-review-design.md).
public enum ReviewSubject: Sendable, Equatable {
  /// A plan waiting for approval, its text as the agent wrote it.
  case plan(String)
  /// The folder's uncommitted changes, which the reviewer reads itself: the files the
  /// conversation changed, or the whole working tree when Drakar saw it change none.
  case work(WorkScope)
  /// The approach or conclusion the conversation ended on.
  case answer

  public var kind: Kind {
    switch self {
    case .plan: .plan
    case .work: .work
    case .answer: .answer
    }
  }

  /// The subject without its plan text, for a menu or a preference.
  public enum Kind: String, Sendable, CaseIterable {
    case work, plan, answer

    public var title: String {
      switch self {
      case .work: String(localized: "Work")
      case .plan: String(localized: "Plan")
      case .answer: String(localized: "Last Answer")
      }
    }
  }

  /// The best guess: a plan waiting first, then the work, when there is uncommitted work of
  /// the conversation's (`work`, nil without), else the last answer.
  public static func guess(pendingPlan: String?, work: WorkScope?) -> ReviewSubject {
    if let pendingPlan, !pendingPlan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return .plan(pendingPlan)
    }
    return work.map { .work($0) } ?? .answer
  }
}

/// What a review of the work looks at. Sessions sharing a folder share its working tree, so
/// the reviewer is pointed at the files this conversation changed and told which ones other
/// sessions changed; with no file of its own seen, at the whole tree.
public struct WorkScope: Sendable, Equatable {
  public struct File: Sendable, Equatable {
    /// As the reviewer, running in the session's folder, names it.
    public var path: String
    /// The conversation's edits to it, as its agent made them.
    public var edits: [FileEdit]

    public init(path: String, edits: [FileEdit]) {
      self.path = path
      self.edits = edits
    }
  }

  /// The conversation's files; empty for the whole working tree.
  public var files: [File]
  /// Files other sessions in the folder changed and this conversation did not.
  public var others: [String]

  public static let wholeTree = WorkScope(files: [], others: [])

  public init(files: [File], others: [String]) {
    self.files = files
    self.others = others
  }

  /// `footprint`'s files, and the files of `others` it lacks, named from `folder`.
  public init(footprint: SessionFootprint, others: [String], folder: String) {
    files = footprint.paths.map { path in
      File(
        path: SessionFootprint.display(path, in: folder), edits: footprint.edits[path] ?? [])
    }
    let own = Set(footprint.paths)
    var seen = Set<String>()
    self.others = others.filter { !own.contains($0) && seen.insert($0).inserted }
      .map { SessionFootprint.display($0, in: folder) }
  }

  public var isWholeTree: Bool { files.isEmpty }

  /// The scope of a review of the work in `folder`. `footprint` is the conversation's own
  /// files, `others` those the folder's other sessions edited, and `changed` the
  /// repository's uncommitted files, all absolute; `changed` nil when it could not be read.
  /// Of its files, the conversation's still uncommitted ones; with none of its own seen, the
  /// whole tree when some uncommitted file is not another session's. Nil when nothing
  /// uncommitted is the conversation's work, unless `required` (the person asked for the
  /// work), which takes whatever is known.
  public static func resolve(
    footprint: SessionFootprint, others: [String], changed: Set<String>?, folder: String,
    required: Bool
  ) -> WorkScope? {
    let others = others.filter { path in
      changed?.contains(path) ?? ProjectPath.contains(folder, path)
    }
    if !footprint.isEmpty {
      let own = changed.map { footprint.restricted(to: $0) } ?? footprint
      if !own.isEmpty { return WorkScope(footprint: own, others: others, folder: folder) }
      // Committed or undone since: there is nothing left to see but what was asked for.
      return required ? WorkScope(footprint: footprint, others: others, folder: folder) : nil
    }
    let unclaimed = changed.map { $0.subtracting(others) }
    guard required || unclaimed?.isEmpty == false else { return nil }
    return WorkScope(footprint: footprint, others: others, folder: folder)
  }
}

/// What a reviewer session is sent first: a prompt naming what to review and how to answer,
/// with the conversation as a Markdown document attached, as a handover attaches its own.
public struct ReviewBrief: Sendable, Equatable {
  /// The name the conversation is attached under.
  public static let documentName = "review-context.md"
  /// Smaller than a handover's: the reviewer needs the goal and the turns that led here,
  /// and its context is better spent reading the code.
  public static let defaultMaxCharacters = 60_000

  public let prompt: String
  public let document: String

  /// The brief for `subject`, or nil when the transcript holds no conversation yet.
  /// `inProgress`: the conversation's turn still runs, so its work is unfinished and may
  /// change under the reviewer.
  public init?(
    subject: ReviewSubject, transcript: Transcript,
    earlier: [(provider: String, transcript: Transcript)] = [], title: String? = nil,
    from provider: String, inProgress: Bool = false,
    maxCharacters: Int = defaultMaxCharacters
  ) {
    guard
      let (body, heldWith) = TranscriptHandover.conversation(
        of: transcript, earlier: earlier, from: provider, maxCharacters: maxCharacters)
    else { return nil }
    let title = title?.trimmingCharacters(in: .whitespacesAndNewlines)
    var document = [
      "# \(title.flatMap { $0.isEmpty ? nil : $0 } ?? "Review brief")", "",
      "Transcript of a conversation held with \(heldWith), sent to you for review.",
    ].joined(separator: "\n")
    switch subject {
    case .plan(let plan):
      document +=
        "\n\n## The plan to review\n\n"
        + plan.trimmingCharacters(in: .whitespacesAndNewlines)
    case .work(let scope) where !scope.isWholeTree:
      document += "\n\n" + Self.changes(scope.files, maxCharacters: maxCharacters / 2)
    case .work, .answer: break
    }
    document += "\n\n## Conversation\n\n" + body + "\n"
    self.document = document
    prompt =
      Self.task(subject) + (inProgress ? "\n\n" + Self.inProgressNote : "") + "\n\n"
      + Self.shape
  }

  /// Told to a reviewer of a conversation whose turn still runs.
  public static let inProgressNote = """
    The conversation is still working: its last turn has not ended. Its changes may be \
    incomplete, and files may change while you read them. Judge the direction and what is \
    there so far; do not report as a finding what is merely not written yet. Read a file \
    again before citing a line in it.
    """

  private static func task(_ subject: ReviewSubject) -> String {
    switch subject {
    case .work(let scope) where scope.isWholeTree:
      """
      Review the work in this folder's working tree. The attached \(documentName) holds the \
      conversation that produced it. Read the uncommitted changes yourself (`git status`, \
      `git diff`, and any untracked files) and judge them against what the conversation set \
      out to do: bugs, missed requirements, risky or needless changes, missing tests. No edit \
      by this conversation's own tools was seen: it may have changed files through shell \
      commands, and other sessions may have changed this folder too, so review only the \
      changes the conversation accounts for. Do not edit any file.
      """ + list(scope.others, title: "Changed by other sessions, not part of this review:")
    case .work(let scope):
      """
      Review the work this conversation did in this folder's working tree. Other sessions \
      may share the folder: review only the files listed below, reading their uncommitted \
      changes yourself (`git diff -- <file>`, or the file itself when untracked, and \
      `git log` when it is committed already). The attached \(documentName) holds the \
      conversation that produced the work, and under "\(changesHeading)" its edits as its \
      agent made them: where another session changed the same file, review only the hunks \
      those edits account for. Judge the work against what the conversation set out to do: \
      bugs, missed requirements, risky or needless changes, missing tests. Do not edit any \
      file.
      """ + list(scope.files.map(\.path), title: "Files this conversation changed:")
        + list(scope.others, title: "Changed by other sessions, not part of this review:")
    case .plan:
      """
      Review the plan in the attached \(documentName) before it is carried out; the \
      conversation that produced it is there too. Read whatever code you need to check it: \
      wrong assumptions, missing steps, risks, a simpler route. Do not edit any file.
      """
    case .answer:
      """
      Review the last answer in the attached \(documentName), the conversation it ends. Check \
      its claims and its approach against the code wherever they touch it. Do not edit any \
      file.
      """
    }
  }

  /// The heading the conversation's own edits go under in the document.
  static let changesHeading = "Changes made in this conversation"
  /// Paths a prompt lists at most; the rest are counted.
  static let maxListed = 60

  /// `paths` as a list under `title`, a paragraph of its own; empty without paths.
  private static func list(_ paths: [String], title: String) -> String {
    guard !paths.isEmpty else { return "" }
    var lines = paths.prefix(maxListed).map { "- `\($0)`" }
    if paths.count > maxListed { lines.append("- and \(paths.count - maxListed) more") }
    return "\n\n" + title + "\n" + lines.joined(separator: "\n")
  }

  /// The conversation's edits, a diff block per edit under each file's heading, within
  /// `maxCharacters`: past it, the files left are only named, for `git diff` to show.
  static func changes(_ files: [WorkScope.File], maxCharacters: Int) -> String {
    var text = "## \(changesHeading)\n"
    var omitted: [String] = []
    for file in files {
      let section = "\n### `\(file.path)`\n\n" + file.edits.map(describe).joined(separator: "\n")
      if omitted.isEmpty, text.count + section.count <= maxCharacters {
        text += section
      } else {
        omitted.append(file.path)
      }
    }
    if !omitted.isEmpty {
      text +=
        "\nLeft out for length, read them with `git diff`: "
        + omitted.map { "`\($0)`" }.joined(separator: ", ") + ".\n"
    }
    return text
  }

  private static func describe(_ edit: FileEdit) -> String {
    switch edit.change {
    case .replace(let old, let new):
      return block(LineDiff.lines(old: old, new: new))
    case .write:
      return "Written whole; `git diff` shows what changed.\n"
    case .patch(let text):
      return block(PatchText.lines(text).lines)
    case .delete:
      return "Deleted.\n"
    case .move(let target, let patch):
      let moved = "Moved to `\(target)`.\n"
      return patch.isEmpty ? moved : moved + block(PatchText.lines(patch).lines)
    }
  }

  private static func block(_ lines: [DiffLine]) -> String {
    let body = lines.map { line in
      switch line.kind {
      case .context: " " + line.text
      case .added: "+" + line.text
      case .removed: "-" + line.text
      case .gap: "@@"
      }
    }
    // Longer than any run of backticks in the lines, so a fence in the code ends nothing.
    var longest = 0
    for line in body {
      var run = 0
      for character in line {
        run = character == "`" ? run + 1 : 0
        longest = max(longest, run)
      }
    }
    let fence = String(repeating: "`", count: max(3, longest + 1))
    return fence + "diff\n" + body.joined(separator: "\n") + "\n" + fence + "\n"
  }

  /// The answer's shape, which `ReviewResult` reads the verdict and the count from.
  private static let shape = """
    Answer in this shape, and nothing after it:

    Verdict: one line, sound, sound with changes, or needs rework, and why.

    1. [high|medium|low] The finding, at `file:line` where it applies. Fix: what to do.

    List only findings you checked. None is a fine answer.
    """
}

/// What a reviewer answered: its last turn's text, and what the origin's card shows of it.
public struct ReviewResult: Sendable, Equatable {
  /// The name the review goes back to the origin under.
  public static let documentName = "review.md"

  public let text: String
  /// The `Verdict:` line's text, when the reviewer wrote one.
  public let verdict: String?
  /// Numbered findings.
  public let findingCount: Int

  public init(text: String) {
    self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var verdict: String?
    var verdictNext = false
    var count = 0
    var inFence = false
    for line in self.text.split(separator: "\n", omittingEmptySubsequences: true) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
        inFence.toggle()
        continue
      }
      // Code, quotes and indented sub-steps hold numbered lines that are not findings.
      if inFence || trimmed.hasPrefix(">") { continue }
      let bare = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "*_# "))
      if verdictNext {
        verdictNext = false
        if !bare.isEmpty {
          verdict = bare
          continue
        }
      }
      if verdict == nil, bare.lowercased().hasPrefix("verdict") {
        let rest = bare.dropFirst("verdict".count)
          .trimmingCharacters(in: CharacterSet(charactersIn: ":*_ "))
        // `## Verdict` alone: the verdict is the next line.
        if rest.isEmpty { verdictNext = true } else { verdict = rest }
      } else if line.first.map({ !$0.isWhitespace }) == true, Self.isNumbered(bare) {
        count += 1
      }
    }
    self.verdict = verdict
    findingCount = count
  }

  /// The last turn's text in `transcript`: what follows its last prompt on the main thread.
  /// Nil when that turn wrote none.
  public init?(transcript: Transcript) {
    let main = transcript.entries.filter { $0.parentToolUseID == nil }
    let lastPrompt = main.lastIndex { if case .prompt = $0.kind { true } else { false } }
    let turn = lastPrompt.map { main[main.index(after: $0)...] } ?? main[...]
    let texts = turn.compactMap { entry -> String? in
      if case .text(let text) = entry.kind { return text }
      return nil
    }
    // The answer is the turn's last text; earlier ones narrate the reading.
    guard let last = texts.last?.trimmingCharacters(in: .whitespacesAndNewlines),
      !last.isEmpty
    else { return nil }
    self.init(text: last)
  }

  private static func isNumbered(_ line: String) -> Bool {
    let digits = line.prefix { $0.isASCII && $0.isNumber }
    guard !digits.isEmpty, digits.count <= 3 else { return false }
    // `1. `, `1) `, and bold `**1.** `, whose stars follow the dot.
    var rest = line.dropFirst(digits.count)
    guard rest.first == "." || rest.first == ")" else { return false }
    rest = rest.dropFirst().drop { $0 == "*" || $0 == "_" }
    return rest.first == " "
  }

  /// One line for the origin's card: the verdict and how many findings.
  public var summary: String {
    let count =
      switch findingCount {
      case 0: String(localized: "no findings")
      case 1: String(localized: "1 finding")
      default: String(localized: "\(findingCount) findings")
      }
    guard let verdict else { return count.prefix(1).uppercased() + count.dropFirst() }
    return "\(verdict) (\(count))"
  }

  /// The review as the document sent back to the origin.
  public func document(by reviewer: String) -> String {
    "# Review by \(reviewer)\n\n\(text)\n"
  }

  /// The prompt the origin's composer gets with `document` attached.
  public static func prompt(by reviewer: String, of subject: ReviewSubject.Kind) -> String {
    let what =
      switch subject {
      case .work: "the work"
      case .plan: "the plan"
      case .answer: "your last answer"
      }
    return """
      \(reviewer) reviewed \(what). Its findings are in the attached \(documentName). Address \
      the ones you agree with, and for any you don't, say why.
      """
  }

  /// The feedback a plan waiting for approval gets, the review inline: the plan panel's
  /// field takes text only.
  public func planFeedback(by reviewer: String) -> String {
    """
    \(reviewer) reviewed the plan:

    \(text)

    Revise the plan for the findings you agree with, and for any you don't, say why.
    """
  }

  /// The attached document's name for `reviewer`'s review when several go back together:
  /// one each, `review-codex.md`.
  public static func documentName(for reviewer: String) -> String {
    let slug = reviewer.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
    return "review-\(slug).md"
  }

  /// The prompt for a round of reviews sent back together, each attached as its `document`;
  /// `failed` names the reviewers that gave none. One review and no failure: `prompt(by:of:)`.
  public static func prompt(
    by reviews: [(reviewer: String, document: String)], of subject: ReviewSubject.Kind,
    failed: [String] = []
  ) -> String {
    if reviews.count == 1, failed.isEmpty, let only = reviews.first,
      only.document == documentName
    {
      return prompt(by: only.reviewer, of: subject)
    }
    let what =
      switch subject {
      case .work: "the work"
      case .plan: "the plan"
      case .answer: "your last answer"
      }
    let names = list(reviews.map(\.reviewer))
    let documents = list(reviews.map(\.document))
    var text =
      reviews.count == 1
      ? "\(names) reviewed \(what). Its findings are in the attached \(documents)."
      : "\(names) reviewed \(what). Their findings are in the attached \(documents), one each."
    text += " Address the ones you agree with, and for any you don't, say why."
    if reviews.count > 1 {
      text += " Where the reviews disagree, weigh them yourself."
    }
    return text + failedNote(failed)
  }

  /// The feedback a plan waiting for approval gets from a round of reviews, each inline under
  /// its reviewer's name. One review and no failure: `planFeedback(by:)`.
  public static func planFeedback(
    _ reviews: [(reviewer: String, result: ReviewResult)], failed: [String] = []
  ) -> String {
    if reviews.count == 1, failed.isEmpty, let only = reviews.first {
      return only.result.planFeedback(by: only.reviewer)
    }
    let sections = reviews.map { "## \($0.reviewer)\n\n\($0.result.text)" }
    var tail = "Revise the plan for the findings you agree with, and for any you don't, say why."
    if reviews.count > 1 { tail += " Where the reviews disagree, weigh them yourself." }
    return """
      \(list(reviews.map(\.reviewer))) reviewed the plan:

      \(sections.joined(separator: "\n\n"))

      \(tail)
      """ + failedNote(failed)
  }

  private static func failedNote(_ failed: [String]) -> String {
    switch failed.count {
    case 0: ""
    case 1: " \(failed[0])'s review failed, so it is not included."
    default: " The reviews by \(list(failed)) failed, so they are not included."
    }
  }

  /// "A", "A and B", "A, B and C".
  private static func list(_ names: [String]) -> String {
    guard let last = names.last else { return "" }
    let rest = names.dropLast()
    return rest.isEmpty ? last : rest.joined(separator: ", ") + " and " + last
  }
}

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
  /// The question the conversation's last turn ended asking the person, as its agent wrote
  /// it: other agents give their own answer to it, for ideas, never the person's.
  case question(String)
  /// A question or an idea the person wrote, for other agents to think through at once, the
  /// conversation, when there is one yet, for context.
  case brainstorm(String)

  public var kind: Kind {
    switch self {
    case .plan: .plan
    case .work: .work
    case .answer: .answer
    case .question: .question
    case .brainstorm: .brainstorm
    }
  }

  /// Other agents answer it for ideas rather than review it for findings.
  public var asksForIdeas: Bool { kind.asksForIdeas }

  /// The question or idea other agents are asked about; nil for a review.
  public var idea: String? {
    switch self {
    case .question(let text), .brainstorm(let text): text
    case .plan, .work, .answer: nil
    }
  }

  /// The subject without its plan text, for a menu or a preference.
  public enum Kind: String, Sendable, CaseIterable {
    case work, plan, answer, question, brainstorm

    /// Other agents answer it for ideas rather than review it for findings.
    public var asksForIdeas: Bool { self == .question || self == .brainstorm }

    public var title: String {
      switch self {
      case .work: String(localized: "Work")
      case .plan: String(localized: "Plan")
      case .answer: String(localized: "Last Answer")
      case .question: String(localized: "Last Question")
      case .brainstorm: String(localized: "Brainstorm")
      }
    }
  }

  /// The best guess: a plan waiting first; then a question the last turn ended on that a bare
  /// "Yes" does not answer, a decision the person is asked for; then the work, when there is
  /// uncommitted work of the conversation's (`work`, nil without); then any question ("Want
  /// me to build it?"), which asks to weigh what the answer proposed; else the last answer.
  public static func guess(
    pendingPlan: String?, question: ClosingAsk? = nil, work: WorkScope?
  ) -> ReviewSubject {
    if let pendingPlan, !pendingPlan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return .plan(pendingPlan)
    }
    let question = question.flatMap { $0.kind == .question ? $0 : nil }
    if let question, !question.isYesOrNo { return .question(question.text) }
    if let work { return .work(work) }
    return question.map { .question($0.text) } ?? .answer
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
  /// The conversation, attached as `documentName`; nil for a brainstorm started before
  /// there was any.
  public let document: String?

  /// The brief for `subject`, or nil when the transcript holds no conversation yet, unless
  /// `subject` is a brainstorm, which needs none.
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
    else {
      guard case .brainstorm(let idea) = subject else { return nil }
      document = nil
      prompt = Self.brainstormTask(idea, hasConversation: false) + "\n\n" + Self.answerShape
      return
    }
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
    case .work, .answer, .question, .brainstorm: break
    }
    document += "\n\n## Conversation\n\n" + body + "\n"
    self.document = document
    prompt =
      Self.task(subject, inProgress: inProgress)
      + (inProgress && !subject.asksForIdeas ? "\n\n" + Self.inProgressNote : "") + "\n\n"
      + (subject.asksForIdeas ? Self.answerShape : Self.shape)
  }

  /// Told to a reviewer of a conversation whose turn still runs.
  public static let inProgressNote = """
    The conversation is still working: its last turn has not ended. Its changes may be \
    incomplete, and files may change while you read them. Judge the direction and what is \
    there so far; do not report as a finding what is merely not written yet. Read a file \
    again before citing a line in it.
    """

  /// Told to an agent asked a question the conversation has gone on from.
  public static let questionInProgressNote = """
    The conversation has gone on since: the person may have replied, and a turn may still be \
    running. Answer the question all the same, taking what was said after it into account. \
    Files may change while you read them: read a file again before citing a line in it.
    """

  private static func task(_ subject: ReviewSubject, inProgress: Bool) -> String {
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
    case .question(let question):
      (inProgress
        ? "The agent in the conversation in the attached \(documentName) asked the person this "
          + "question:"
        : "The conversation in the attached \(documentName) ended asking the person this question:")
        + "\n\n" + quoted(question) + "\n\n"
        + (inProgress
          ? questionInProgressNote
          : "The message that asks it is near the end of the conversation.")
          + """
           You are not that person and \
          must not answer for them: they decide, and your answer goes back to the agent that \
          asked, as one idea among others. Give the answer you would recommend, checked against \
          the code wherever it touches it, and say what the question misses or gets wrong. Do \
          not edit any file.
          """
    case .brainstorm(let idea):
      brainstormTask(idea, hasConversation: true)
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

  /// What a brainstorm asks: the person's text quoted, and the conversation it comes from
  /// named when there is one.
  private static func brainstormTask(_ idea: String, hasConversation: Bool) -> String {
    let context =
      hasConversation
      ? " The attached \(documentName) holds the conversation it comes from, for context."
      : ""
    return "The person is thinking this through and asked several agents for ideas, you among "
      + "them:\n\n" + quoted(idea) + "\n\n"
        + """
        Your answer goes back to the agent the person works with, as one idea among others.\
        \(context) Think it through on your own: give the answer you would recommend, checked \
        against the code in this folder wherever it touches it, and the other routes worth \
        weighing. Do not edit any file.
        """
  }

  /// `text` as a Markdown quote.
  private static func quoted(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
      .split(separator: "\n", omittingEmptySubsequences: false)
      .map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
  }

  /// A question's answer's shape, which `ReviewResult` reads the recommendation from.
  private static let answerShape = """
    Answer in this shape, and nothing after it:

    Recommendation: one line, the answer you would give.

    Why: a short paragraph, citing `file:line` where the code settles it.

    Alternatives: the other answers you weighed, and when each would be the better one.

    Missed: what the question leaves out or gets wrong, if anything.
    """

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
  /// The `Recommendation:` line's text, which an answer to a question or a brainstorm opens
  /// with.
  public let recommendation: String?

  public init(text: String) {
    self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var verdict: String?
    var verdictNext = false
    var recommendation: String?
    var recommendationNext = false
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
      if recommendationNext {
        recommendationNext = false
        if !bare.isEmpty {
          recommendation = bare
          continue
        }
      }
      if recommendation == nil, verdict == nil, bare.lowercased().hasPrefix("recommendation"),
        case let after = bare.dropFirst("recommendation".count),
        after.isEmpty || after.first == ":" || after.first == "*" || after.first == "_"
      {
        let rest = after.trimmingCharacters(in: CharacterSet(charactersIn: ":*_ "))
        if rest.isEmpty { recommendationNext = true } else { recommendation = rest }
      } else if verdict == nil, bare.lowercased().hasPrefix("verdict") {
        let rest = bare.dropFirst("verdict".count)
          .trimmingCharacters(in: CharacterSet(charactersIn: ":*_ "))
        // `## Verdict` alone: the verdict is the next line.
        if rest.isEmpty { verdictNext = true } else { verdict = rest }
      } else if line.first.map({ !$0.isWhitespace }) == true, Self.isNumbered(bare) {
        count += 1
      }
    }
    self.verdict = verdict
    self.recommendation = recommendation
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

  /// One line for the origin's card: the recommendation, else the verdict and how many
  /// findings.
  public var summary: String {
    if verdict == nil, let recommendation { return recommendation }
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

  /// The prompt the origin's composer gets with `document` attached. `idea`: what the person
  /// asked a brainstorm, which the origin may never have seen.
  public static func prompt(
    by reviewer: String, of subject: ReviewSubject.Kind, idea: String? = nil
  ) -> String {
    if subject.asksForIdeas {
      return ideasPrompt(by: [reviewer], documents: [documentName], of: subject, idea: idea)
    }
    let what =
      switch subject {
      case .work: "the work"
      case .plan: "the plan"
      case .answer, .question, .brainstorm: "your last answer"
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
  /// `movedOn`: the person wrote since the question the answers are to, which is then quoted.
  public static func prompt(
    by reviews: [(reviewer: String, document: String)], of subject: ReviewSubject.Kind,
    idea: String? = nil, movedOn: Bool = false, failed: [String] = []
  ) -> String {
    if subject.asksForIdeas {
      return ideasPrompt(
        by: reviews.map(\.reviewer), documents: reviews.map(\.document), of: subject, idea: idea,
        movedOn: movedOn)
        + failedNote(failed, what: "answer")
    }
    if reviews.count == 1, failed.isEmpty, let only = reviews.first,
      only.document == documentName
    {
      return prompt(by: only.reviewer, of: subject)
    }
    let what =
      switch subject {
      case .work: "the work"
      case .plan: "the plan"
      case .answer, .question, .brainstorm: "your last answer"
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

  /// What answers to a question or a brainstorm go back with: they are ideas, not the
  /// person's answer, so the origin weighs them and waits.
  private static func ideasPrompt(
    by reviewers: [String], documents: [String], of subject: ReviewSubject.Kind, idea: String?,
    movedOn: Bool = false
  ) -> String {
    let one = reviewers.count == 1
    let names = list(reviewers)
    let idea = idea?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let quoted =
      idea.split(separator: "\n", omittingEmptySubsequences: false)
      .map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n") + "\n\n"
    let movedOn = movedOn && subject == .question && !idea.isEmpty
    var text =
      if subject == .brainstorm, !idea.isEmpty {
        "The person asked \(names) for ideas on this:\n\n" + quoted
      } else if movedOn {
        "\(names) \(one ? "was" : "were") given a question you asked earlier for ideas:\n\n"
          + quoted
      } else {
        "\(names) \(one ? "was" : "were") given your last question for ideas. "
      }
    text +=
      one
      ? "Its answer is in the attached \(list(documents)). It is not the person and did not "
        + "answer for them. Say where you agree with it and where you don't, "
      : "Their answers are in the attached \(list(documents)), one each. They are not the "
        + "person and did not answer for them. Say where they agree and where they differ, "
    if movedOn {
      return text
        + "say whether it changes anything the person has decided or you have done since, then "
        + "wait for the person: do not act on it yet."
    }
    text +=
      subject == .brainstorm
      ? "give your own recommendation, then wait for the person: do not act on it yet."
      : "give your own recommendation, then wait for the person's answer: do not act on it yet."
    return text
  }

  private static func failedNote(_ failed: [String], what: String = "review") -> String {
    switch failed.count {
    case 0: ""
    case 1: " \(failed[0])'s \(what) failed, so it is not included."
    default: " The \(what)s by \(list(failed)) failed, so they are not included."
    }
  }

  /// "A", "A and B", "A, B and C".
  private static func list(_ names: [String]) -> String {
    guard let last = names.last else { return "" }
    let rest = names.dropLast()
    return rest.isEmpty ? last : rest.joined(separator: ", ") + " and " + last
  }
}

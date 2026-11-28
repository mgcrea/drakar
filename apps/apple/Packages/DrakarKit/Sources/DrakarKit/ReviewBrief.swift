import Foundation

/// What a review looks at (docs/superpowers/specs/2026-11-28-review-design.md).
public enum ReviewSubject: Sendable, Equatable {
  /// A plan waiting for approval, its text as the agent wrote it.
  case plan(String)
  /// The folder's uncommitted changes, which the reviewer reads itself.
  case work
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

  /// The best guess: a plan waiting first, then uncommitted changes, else the last answer.
  public static func guess(pendingPlan: String?, hasChanges: Bool) -> ReviewSubject {
    if let pendingPlan, !pendingPlan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return .plan(pendingPlan)
    }
    return hasChanges ? .work : .answer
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
  public init?(
    subject: ReviewSubject, transcript: Transcript,
    earlier: [(provider: String, transcript: Transcript)] = [], title: String? = nil,
    from provider: String, maxCharacters: Int = defaultMaxCharacters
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
    if case .plan(let plan) = subject {
      document +=
        "\n\n## The plan to review\n\n"
        + plan.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    document += "\n\n## Conversation\n\n" + body + "\n"
    self.document = document
    prompt = Self.task(subject) + "\n\n" + Self.shape
  }

  private static func task(_ subject: ReviewSubject) -> String {
    switch subject {
    case .work:
      """
      Review the work in this folder's working tree. The attached \(documentName) holds the \
      conversation that produced it. Read the uncommitted changes yourself (`git status`, \
      `git diff`, and any untracked files) and judge them against what the conversation set \
      out to do: bugs, missed requirements, risky or needless changes, missing tests. Do not \
      edit any file.
      """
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
}

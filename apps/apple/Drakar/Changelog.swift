import SupportKit
import SwiftUI

/// What changed, in the build you are running.
///
/// Generated from the repository's `CHANGELOG.md` by `make changelog`: a copy
/// nobody regenerates is a copy that rots, and here it would rot into the worst
/// possible shape — release notes that confidently describe a different build.
///
/// **Why generated rather than bundled.** The obvious alternative is to ship
/// `CHANGELOG.md` as a resource and parse it at launch. Baking the text in at
/// generation time means the parse happens once, in Node, where
/// `make changelog-check` can assert the result, rather than on every launch
/// where nothing can — and it keeps a markdown parser out of an app that
/// deliberately carries no dependency it does not need.
///
/// Every string below is **raw markdown**. The generator does not decide what
/// bold looks like; `markdown(_:_:)` renders it.
///
/// The list is capped — see `SHOWN` in `scripts/generate-changelog.mjs` —
/// because this is the pane you open after updating, not an archive. The full
/// history is a link away, and `CHANGELOG.md` remains the source of truth.
///
/// Armada's file (cupertino's before it), copied: the direct-distribution apps share no
/// package.
///
/// `nonisolated`, because `SettingsPane.badge` reads `hasUnseen`, and that requirement
/// belongs to SupportKit's `Sendable` protocol, which gives it no actor to run on. Nothing
/// here needs one: the members are constants, `UserDefaults` and the bundle.
nonisolated enum Changelog {
  /// One released version.
  struct Release: Identifiable, Hashable {
    /// `"1.0.0"`. Compared against the marketing version and the seen key.
    let version: String
    /// `"2026-09-14"`. Kept as the ISO string the CHANGELOG wrote rather than a
    /// `Date` literal: a `Date(timeIntervalSince1970:)` in a generated file is
    /// unreadable in a diff, and formatting at generation time would bake the
    /// generating machine's locale into every build.
    ///
    /// Empty for a version written down before its tag (`## [1.0.0] - Unreleased`),
    /// which the tag dates; `WhatsNewPane.dateLine(for:)` shows it as "Unreleased".
    let date: String
    let sections: [Section]

    var id: String { version }
  }

  /// One `### Added` / `### Fixed` block.
  ///
  /// `name` is whatever the CHANGELOG wrote, so nothing here is an enum.
  struct Section: Identifiable, Hashable {
    let name: String
    /// The prose that can sit between the heading and the first bullet.
    /// Dropping it silently shortens the notes, which is exactly the kind of
    /// loss nothing would report.
    let lead: [String]
    let entries: [Entry]

    var id: String { name }
  }

  /// One bullet.
  struct Entry: Identifiable, Hashable {
    /// Emitted rather than derived, so `ForEach` has a stable identity without
    /// hashing prose or inventing a `UUID` that changes every render.
    ///
    /// Unique across the whole **release**, not within its section. SwiftUI
    /// flattens the section/entry `ForEach` pair inside a `Form`, so
    /// per-section numbering collides as soon as a release has two sections —
    /// and the pane then draws the first section's bullet a second time in
    /// place of the second section's.
    let ordinal: Int
    /// The leading `**…**`, asterisks removed — or nil. Not every bullet opens
    /// with one, so this is an optional by observation rather than by caution.
    let headline: String?
    /// The rest, one string per paragraph.
    let body: [String]

    var id: Int { ordinal }
  }

  /// Where the full history lives, since only the most recent releases are here.
  static let historyURL = URL(
    string: "https://github.com/mgcrea/drakar/blob/main/CHANGELOG.md")!

  // MARK: - Which build this is

  /// The marketing version alone: no build number, no `-dev`.
  ///
  /// Not a version line made for showing a human, such as `"1.0.0 (60)"` or a Debug
  /// build's `"1.0.0-dev"`: both are right on screen, and both are wrong for comparing
  /// against a version string written in a defaults key, which they would never equal.
  static var marketingVersion: String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
  }

  /// Whether this build was compiled with `[Unreleased]` still meaning
  /// something. See `unreleased`.
  static var showsUnreleased: Bool {
    #if DEBUG
      return true
    #else
      return false
    #endif
  }

  /// `a` is a later release than `b`, comparing dotted numbers.
  ///
  /// Numeric per component, so `1.10.0` is correctly newer than `1.9.0` — the
  /// comparison a lexicographic one gets backwards. Anything non-numeric compares
  /// as 0, which makes an unparseable version "not newer" rather than a crash.
  static func isVersion(_ a: String, newerThan b: String) -> Bool {
    let left = a.split(separator: ".").map { Int($0) ?? 0 }
    let right = b.split(separator: ".").map { Int($0) ?? 0 }
    for index in 0..<max(left.count, right.count) {
      let l = index < left.count ? left[index] : 0
      let r = index < right.count ? right[index] : 0
      if l != r { return l > r }
    }
    return false
  }

  // MARK: - Seen

  /// The last version whose notes were actually read.
  ///
  /// A marketing version string, not a bool: the question the indicator answers
  /// is "did anything ship since you last looked", which needs the comparison.
  static let seenKey = "changelogSeenVersion"

  /// Seed the seen version on a launch that has never set it.
  ///
  /// Without this, a fresh install lights every indicator on first launch — the
  /// key is absent, so everything looks unread, and Drakar greets somebody who
  /// has never run it with a stack of "new" releases. The cost is that the
  /// indicator does nothing until the *next* release; the alternative costs every
  /// new user a false badge.
  static func markSeenIfUnset() {
    guard SupportDefaults.store.string(forKey: seenKey) == nil else { return }
    markSeen()
  }

  /// Record that the notes for this build have been read.
  static func markSeen() {
    SupportDefaults.store.set(marketingVersion, forKey: seenKey)
  }

  /// Releases newer than the last one whose notes were read.
  ///
  /// Empty rather than everything when the key is unset — see
  /// `markSeenIfUnset()`.
  static var unseen: [Release] {
    guard let seen = SupportDefaults.store.string(forKey: seenKey), !seen.isEmpty else { return [] }
    return releases.filter { isVersion($0.version, newerThan: seen) }
  }

  /// Whether to draw an indicator anywhere.
  ///
  /// DIVERGES from armada, which also answers false under a screenshot capture: an
  /// indicator is news about *this* install, and a plate carrying one depends on which
  /// release the capturing Mac last read the notes for. Drakar has no screenshot mode
  /// yet; the guard belongs here, with the others it moves with, when one arrives.
  static var hasUnseen: Bool {
    !unseen.isEmpty
  }

  // MARK: - Rendering

  /// One markdown string as `Text` can draw it.
  ///
  /// `Text` honours `**bold**`, `_italic_` and links from an `AttributedString`
  /// on its own. It does nothing at all for `` `code` `` — the markdown parser
  /// records that as a semantic `inlinePresentationIntent` and applies no font —
  /// so the loop below is the whole of the missing half.
  ///
  /// The style is a parameter because setting `.font` on a run **overrides** the
  /// view's own `.font()` for that run: a body-sized helper used inside a
  /// caption makes one word jump a size. And the emphasis has to be reapplied,
  /// because headlines here contain code spans inside the bold — assigning a
  /// plain monospaced font would silently un-bold them.
  ///
  /// `Text("**bold**")` renders markdown only for string *literals*, through the
  /// `LocalizedStringKey` overload. Every string here is a variable, which takes
  /// the `StringProtocol` overload and draws the asterisks, so this is not an
  /// embellishment; without it the pane shows raw markdown.
  static func markdown(_ source: String, _ style: Font.TextStyle = .body) -> AttributedString {
    guard
      var text = try? AttributedString(
        markdown: source,
        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    else {
      // Literal asterisks are ugly and honest. Nothing here is worth a crash.
      return AttributedString(source)
    }
    for run in text.runs {
      guard let intent = run.inlinePresentationIntent, intent.contains(.code) else { continue }
      var font = Font.system(style, design: .monospaced)
      if intent.contains(.stronglyEmphasized) { font = font.bold() }
      if intent.contains(.emphasized) { font = font.italic() }
      text[run.range].font = font
    }
    return text
  }

  // MARK: - Generated

  // <generated:changelog> generated from CHANGELOG.md by `make changelog` — do not edit by hand

  /// The most recent 5 releases, newest first.
  ///
  /// Split into one `let` per release rather than a single nested literal.
  /// Swift's expression type-checker is superlinear in the depth of an array
  /// literal, and this one is releases of sections of entries of strings — the
  /// exact shape that turns into a multi-second type-check with no diagnostic.
  // swift-format-ignore
  static let releases: [Release] = [v1_29_1, v1_29_0, v1_28_0, v1_27_0, v1_26_0]

  // swift-format-ignore
  private static let v1_29_1: Release = Release(
    version: "1.29.1",
    date: "2026-12-27",
    sections: [
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Agents waiting for one another slow Drakar down less.",
            body: [
              "Each time an agent checked on the others, Drakar sorted all your sessions again, on the same thread that handles typing and switching tabs. It now keeps the sorted list until a session changes.",
            ]),
          Entry(
            ordinal: 1,
            headline: "A session keeps its team when you move it, fork it or reopen its tab.",
            body: [
              "Moved to another provider, a lead goes on with its workers and their open questions. A fork leads the same team with workers of its own, and so does a session moved or forked into another project. A tab reopened in its window takes its place in the team again, a read-only worker staying read-only.",
            ]),
          Entry(
            ordinal: 2,
            headline: "One setting Drakar can't read no longer loses all your teams.",
            body: [
              "After going back to an older version, an agent or option it does not know now costs that one setting instead of the whole list.",
            ]),
          Entry(
            ordinal: 3,
            headline: "A team role moves on when a model is gone.",
            body: [
              "If an agent no longer offers the model a role names, its next choice starts instead, or the lead is told which others there are.",
            ]),
          Entry(
            ordinal: 4,
            headline: "A reviewer that crashes or is closed is no longer shown as awaiting its reply.",
            body: [
              "The review round says it stopped.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_29_0: Release = Release(
    version: "1.29.0",
    date: "2026-12-26",
    sections: [
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "A team's lead learns that a worker is stuck.",
            body: [
              "When a worker stops on a permission prompt or a question for you, the lead waiting for it is told which one and what it waits for, instead of waiting without a word.",
            ]),
          Entry(
            ordinal: 1,
            headline: "A worker's question reaches you when its lead can't answer.",
            body: [
              "If a worker is waiting on an answer and the lead's turn is over, the lead's session is marked as needing you and Drakar notifies you, as for a session's own question.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 2,
            headline: "Switching teams no longer cuts off workers already running.",
            body: [
              "They stay in the lead's team inbox, with their open questions, after you pick another team or Solo.",
            ]),
          Entry(
            ordinal: 3,
            headline: "The pointer turns into a hand over the link, not over another line.",
            body: [
              "In a reply of several lines drawn with Metal, the hand showed over the wrong line. It also follows the text once a scroll ends.",
            ]),
          Entry(
            ordinal: 4,
            headline: "Replies drawn with Metal match the standard view.",
            body: [
              "Links take your accent colour, a one-line reply keeps its height, and Arabic and Hebrew sit where they do in the standard view, so nothing jumps when a search switches between the two.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_28_0: Release = Release(
    version: "1.28.0",
    date: "2026-12-23",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Dismiss a team's question.",
            body: [
              "In the lead's team inbox, a question or blocker you do not want to answer can be dismissed, and the agents waiting on it are told not to wait.",
            ]),
          Entry(
            ordinal: 1,
            headline: "The session's footer says Metal while Metal draws the conversation.",
            body: [
              "The mark goes while the standard view is shown: during a search, with VoiceOver or Switch Control, or in a session moved from another agent.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 2,
            headline: "Metal now draws the transcript.",
            body: [
              "Scrolling a long session takes a little over half the work it did. Plain replies are drawn with Metal; tool calls, thinking, code, quotes, tables and images look and work as before. A search, VoiceOver, Switch Control and sessions moved from another agent keep the standard view. To go back, turn off Draw the transcript with Metal in Settings › Appearance. It replaces the experimental renderer of 1.27.0 and its Hybrid and Metal viewport choices, and is on even if you had turned that one off.",
            ]),
          Entry(
            ordinal: 3,
            headline: "Cards you opened stay open",
            body: [
              ", and a half-written answer to a question stays written, when you search or scroll far away in a conversation.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 4,
            headline: "An agent team survives a restart of Drakar.",
            body: [
              "Leads and workers still at work keep their links, their roles, their review round and the questions still open between them. Before, an agent calling with the ID it had been given was refused after a restart. Teams already at work when you install this update are not covered: only those this version has saved.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Grok Build's plan usage shows again with Grok 2",
            body: [
              ", which had dropped the request Drakar read it from.",
            ]),
          Entry(
            ordinal: 6,
            headline: "Team notes reach the agent that needs them.",
            body: [
              "Your answer to a worker's question is passed to its lead too, a question whose author has gone is closed instead of waiting forever, and an agent that writes to a teammate no longer at work is told so.",
            ]),
          Entry(
            ordinal: 7,
            headline: "A lead's choice of an agent known to be out of usage is refused at once",
            body: [
              ", naming the team's other choices, instead of starting a worker that fails.",
            ]),
          Entry(
            ordinal: 8,
            headline: "Reviewers in a parallel review work alone.",
            body: [
              "Other workers can no longer write to them, nor they see one another.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_27_0: Release = Release(
    version: "1.27.0",
    date: "2026-12-22",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "An experimental transcript renderer",
            body: [
              ", drawn with Metal, to try in Settings › Appearance. Hybrid caches the history and draws live replies with Metal; Metal viewport draws every visible message with it. Search, tool calls and VoiceOver keep the standard view. Off until you turn it on.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 1,
            headline: "The iPhone's session list folds reviewers and team workers under the session they work for.",
            body: [
              "A team round or a parallel review no longer fills the list with a row per worker: the lead's row says \"3 child sessions · 1 active\", and a tap shows them, a step in. A child waiting for an answer stays in the list on its own, and its questions still reach the Inbox. `drakar_list_sessions` names each one's parent too (`parentID`, `role`). It needs both the Mac and the phone updated; an older Mac's list stays flat.",
            ]),
          Entry(
            ordinal: 2,
            headline: "Agents at work come first, and ended ones fold away.",
            body: [
              "A lead that had closed 250 workers still counted and listed every one. The tab's badge and the sidebar now count only the sessions still open, and the agent map and the Child Sessions popover list those waiting for you first, then those at work, with the ended ones folded at the bottom. Finished subagents fold there too once there are more than five.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 3,
            headline: "Soonest reset picks the account whose week runs out first again, at that account's own pace.",
            body: [
              "Drakar assumed every plan spends at the same rate, so a few sessions on a large plan seemed to fill the rest of its week, and workers went to an account that resets days later. Each account's pace is now learned from its own usage. A model's own weekly limit, such as Fable's, counts too: a Fable session no longer goes to an account whose Fable allowance is nearly gone, and `drakar_list_accounts` shows these limits under `models`.",
            ]),
          Entry(
            ordinal: 4,
            headline: "A Codex session leading a team no longer reports Drakar as unavailable when it reaches it through Bastion.",
            body: [
              "Leads and workers are now told how to find Drakar's tools behind a gateway, and to quote the error when a call really fails.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Unsent text and attachments survive a quit or a crash.",
            body: [
              "What you typed or attached in a session's composer, a new session's included, comes back when the project opens again. Drafts stay on this Mac, in Drakar's Application Support folder, and go once sent or emptied.",
            ]),
          Entry(
            ordinal: 6,
            headline: "Queued messages are no longer lost when Claude Code stops.",
            body: [
              "Messages still waiting behind a turn when its process ends go back to the composer, attachments included.",
            ]),
          Entry(
            ordinal: 7,
            headline: "Stop ends the turn, not the background agents.",
            body: [
              "They run on and report when done; each still has its own Stop.",
            ]),
          Entry(
            ordinal: 8,
            headline: "New models show up once an agent's CLI is updated.",
            body: [
              "The model menus kept the list read when Drakar started, so a model that came with a Claude Code, Codex, Antigravity or Grok update stayed missing until the next launch.",
            ]),
          Entry(
            ordinal: 9,
            headline: "A restored tab resumes on the model it ran.",
            body: [
              "A Fable session brought back when Drakar opened could continue on Claude Code's default model instead.",
            ]),
          Entry(
            ordinal: 10,
            headline: "A reviewer's report no longer reads as a question to you.",
            body: [
              "Code quoted in its findings could mark the reviewer as waiting for an answer and stop its lead from closing it. When a lead may not close a worker, it is now told why.",
            ]),
          Entry(
            ordinal: 11,
            headline: "Less work on each redraw with several projects open",
            body: [
              ", or with a lead that has many child sessions.",
            ]),
          Entry(
            ordinal: 12,
            headline: "The context gauge knows which models have a 1M window.",
            body: [
              "For a session not running, Opus 4.7 and later, Sonnet 5, Haiku 5.5 and Fable were measured against 200K, so the gauge read up to five times too full.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_26_0: Release = Release(
    version: "1.26.0",
    date: "2026-12-20",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Voice dictation.",
            body: [
              "Hold ⌥⇧Space (changeable in Settings › Voice) and speak into the session in front of you. The words are written into your draft as you speak, at the cursor, and Esc puts the draft back as it was. Dictation never sends anything on its own: it fills a question card's answer, and a permission prompt hears only \"deny\". It runs on your Mac, with Apple's dictation, or with Parakeet, a more accurate model Settings › Voice downloads once (483 MB) and shares with Cadence. Names from your project, such as its files and commands, help it hear what you mean. Off until you turn it on.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Fork a Codex session from one of your prompts",
            body: [
              ", as Claude sessions already could.",
            ]),
          Entry(
            ordinal: 2,
            headline: "Fork from a prompt while a turn runs",
            body: [
              ", from any prompt the turn has finished with, including in a turn woken by a background task or one that was already running when you opened the session.",
            ]),
          Entry(
            ordinal: 3,
            headline: "A default team.",
            body: [
              "Settings › Teams › Lead with this team by default gives every new session you start on this Mac its team. Sessions an agent starts and skill batches lead none.",
            ]),
          Entry(
            ordinal: 4,
            headline: "Codex tabs say Codex compacts on its own near the end of its window",
            body: [
              ", in the context popover, the inspector and the gauge's tooltip, so a tab at 90 % no longer looks stuck.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 5,
            headline: "A review still running when Drakar quits or updates comes back to its session.",
            body: [
              "The reviewer's tab came back without its link, so its findings never returned on their own, and a review by several agents went back with that one missing. A review that finishes while Drakar is closed now goes back when you reopen it.",
            ]),
          Entry(
            ordinal: 6,
            headline: "A session keeps its team when its window comes back.",
            body: [
              "Closing and reopening a project, or relaunching Drakar, brought sessions still running in the background back Solo.",
            ]),
          Entry(
            ordinal: 7,
            headline: "A team's worker stays with its lead after an hour idle.",
            body: [
              "Drakar's own compaction of an idle worker detached it, so it came back as a tab of its own and stayed open when its lead closed.",
            ]),
          Entry(
            ordinal: 8,
            headline: "A delegated worker no longer flashes in the tab strip",
            body: [
              "before it is grouped under its lead.",
            ]),
          Entry(
            ordinal: 9,
            headline: "Use for All Projects applies the agent you pick too.",
            body: [
              "Picking Codex, Grok or Antigravity in the toolbar with it ticked changed only the current project.",
            ]),
          Entry(
            ordinal: 10,
            headline: "Fable stays in the model lists",
            body: [
              "after a session is resumed: the Teams picker, Settings and the model pill lost it.",
            ]),
          Entry(
            ordinal: 11,
            headline: "An agent waiting on Drakar gets its answer on time.",
            body: [
              "A team lead's short waits for its workers could take up to 15 minutes to come back; a wait now answers at most 5 seconds past its limit.",
            ]),
          Entry(
            ordinal: 12,
            headline: "Drakar for iPhone, with its own next update",
            body: [
              ", follows your Mac's look: an Appearance setting, the Mac's dark greys, and a composer and transcript drawn as on the Mac, with larger touch areas for Send and Stop.",
            ]),
        ]),
    ])

  /// Work that is written down but not shipped.
  ///
  /// `nil` in any tagged build: CI asserts the CHANGELOG's head section is the
  /// tag's version, so there is no `[Unreleased]` left to emit by then. The
  /// pane shows it in debug builds only, where it is true of what is running.
  // swift-format-ignore
  private static let unreleasedRelease: Release = Release(
    version: "Unreleased",
    date: "",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Workers that run out of usage carry on.",
            body: [
              "When a team's worker hits its usage limit, Drakar moves it to another of your Claude accounts, or hands its task to the role's next agent in the same tab. Half-finished edits go along, with a warning to check them first. The lead keeps waiting on the same worker and is told who took over. Turn it off per team with \"Continue limited workers with another agent\" in Settings › Teams.",
            ]),
          Entry(
            ordinal: 1,
            headline: "A reserve for Codex, Antigravity and Grok Build.",
            body: [
              "Teams start no worker on an agent down to its last 10%, as with your Claude accounts. Change the share for each under Settings › Teams › Account Routing.",
            ]),
          Entry(
            ordinal: 2,
            headline: "Teams on your iPhone, with Drakar for iPhone's next update.",
            body: [
              "See the team a session leads, who is on it and what they wrote. Answer a teammate's question, leave a note, switch teams, or start a session with one. When a phone that may not answer permission prompts starts the work, the lead's workers ask before they edit.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 3,
            headline: "Teams choose agents by the usage they have left.",
            body: [
              "The lead used to spread work evenly over every vendor, so one with a tight limit ran out first. Now it asks for a role, or a number of reviewers, and Drakar picks. An agent on pace to run out before its week resets works only when no other can.",
            ]),
          Entry(
            ordinal: 4,
            headline: "One reviewer without usage no longer stops a review.",
            body: [
              "The others start, and the lead is told who was left out and why.",
            ]),
          Entry(
            ordinal: 5,
            headline: "The composer's Remote Control button is hidden by default.",
            body: [
              "Turn it back on in Settings › Appearance. Typing `/remote-control` works either way, and the button shows while a session is connected, for its link and Turn Off. When Remote Control can't be turned on, typing the command now says why.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 6,
            headline: "Typing lags less while agents work.",
            body: [
              "With many projects open, Drakar redrew all of its windows each time it saved something or an agent's numbers moved, on the same thread that handles typing. It now redraws only what shows the change.",
            ]),
          Entry(
            ordinal: 7,
            headline: "Project tabs you are not looking at no longer slow the one you are.",
            body: [
              "Each hidden tab kept updating its sidebar and inspector as if they were on screen. They now pause two seconds after you leave a tab, and are up to date again when you come back.",
            ]),
          Entry(
            ordinal: 8,
            headline: "Closing a lead closes its finished workers after a relaunch too.",
            body: [
              "Drakar had not read what they did yet, so their tabs stayed open. It now finds out first, and keeps any that failed, asked you something, or may have failed without a record of it.",
            ]),
          Entry(
            ordinal: 9,
            headline: "The cache timer no longer wraps in a narrow composer.",
            body: [
              "With many buttons showing, it was squeezed until its minutes stacked one character per line. The team, effort, permission mode and model labels now shrink to their icons in turn instead, and their tooltips say what is picked.",
            ]),
          Entry(
            ordinal: 10,
            headline: "A phone that may not answer permission prompts can't start a session that skips them.",
            body: [
              "Such a session started in your default mode, even Accept Edits. It now starts in Ask before edits, and so does an ended one with no mode of its own that a message from that phone resumes.",
            ]),
          Entry(
            ordinal: 11,
            headline: "Ask before edits is what you get when you pick it.",
            body: [
              "A session set to Ask before its first prompt still followed the `defaultMode` in Claude Code's own settings, if there was one.",
            ]),
          Entry(
            ordinal: 12,
            headline: "A message from your iPhone counts as yours.",
            body: [
              "Sent to a session that leads a team, it left out the team's instructions, so the session worked alone. A reply to a teammate's question also went to the lead instead of the teammate; answering it needs the iPhone app's next update.",
            ]),
          Entry(
            ordinal: 13,
            headline: "A permission prompt on your iPhone names what it would act on.",
            body: [
              "For some tools it showed another argument, such as a new file's text instead of its path. A notification that can't show all of a command no longer offers Allow.",
            ]),
          Entry(
            ordinal: 14,
            headline: "Drakar for iPhone, with its own next update",
            body: [
              ", shows a command to approve whole, and says so when one is too long to send. It keeps what you were writing when you leave a session, and stays where you read while the agent writes, with a button back to the end. A session open in both tabs no longer stops moving, pairing gives up after 30 seconds and can be cancelled, and Retry or a pull to refresh reconnects at once.",
            ]),
        ]),
    ])

  // swift-format-ignore
  static let unreleased: Release? = unreleasedRelease
  // </generated:changelog>
}

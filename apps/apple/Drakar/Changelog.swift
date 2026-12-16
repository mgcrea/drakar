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
  static let releases: [Release] = [v1_23_0, v1_22_0, v1_21_0, v1_20_0, v1_19_0]

  // swift-format-ignore
  private static let v1_23_0: Release = Release(
    version: "1.23.0",
    date: "2026-12-15",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Team inbox.",
            body: [
              "The lead and its workers can see who is on the team, ask each other questions, report a blocker and share what they found, and the lead can tell every worker at once. An inbox button beside the team picker shows the pending questions and blockers, who is on the team and the recent exchanges, workers' notes to each other included. Answer a question there, send a note to one worker or to all, or jump to a member's tab. A note wakes an agent waiting on its inbox, but never starts a turn.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Workers are named by role",
            body: [
              ": Reviewer #1, Implementer #2, Tester #1, and so on, numbered per lead.",
            ]),
          Entry(
            ordinal: 2,
            headline: "A worker's card shows how it is doing.",
            body: [
              "In the lead's transcript, the card of the call that started a worker shows that worker's live status, and opens its tab.",
            ]),
          Entry(
            ordinal: 3,
            headline: "Subagents show their agent.",
            body: [
              "In the sidebar, the agents and child sessions under a session show which agent runs each, and so does the list behind a tab's badge.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 4,
            headline: "Workers sit under their lead.",
            body: [
              "A worker the lead delegated to, implementation workers included, is grouped behind the badge on the lead's tab, as reviewers already were; Pin Child Tab keeps one in the strip. A tab whose session runs its own subagents has a second badge, which opens its agent map.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Waiting for workers no longer misses one that already finished.",
            body: [
              "An agent waiting on its workers is told at once about those that ended before it started waiting.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 6,
            headline: "Closing a lead's tab closes its finished workers too.",
            body: [
              "Sessions the lead started, through a team or on their own, close with it once their work succeeded and nothing waits on them, unless Close workers is set to Manually or you wrote to one yourself. Reopen Closed Tab brings the lead back first.",
            ]),
          Entry(
            ordinal: 7,
            headline: "The composer's team picker shrinks to its icon",
            body: [
              "when the row is too narrow, instead of pushing the context usage onto a second line.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_22_0: Release = Release(
    version: "1.22.0",
    date: "2026-12-15",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Search finds old prompts.",
            body: [
              "The Sessions pane's search now also reads every prompt you sent in this project's sessions, ended ones included, and lists the sessions that hold a match; a small spinner shows while older prompts are still being read.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Edit a queued message.",
            body: [
              "A Claude Code message waiting for the turn to end has an Edit button beside Send Now and Cancel: it goes back to the composer with its attachments, ahead of what you were typing. Sent again, it joins the end of the queue.",
            ]),
          Entry(
            ordinal: 2,
            headline: "Quote in Reply.",
            body: [
              "Select text in a reply, right-click, Quote in Reply: it lands in the composer as a quote, under the line you were on, with the caret ready for your answer.",
            ]),
          Entry(
            ordinal: 3,
            headline: "Previous Prompt and Next Prompt",
            body: [
              ", ⇧⌥⌘↑ and ⇧⌥⌘↓, jump through the transcript from one of your prompts to the next.",
            ]),
          Entry(
            ordinal: 4,
            headline: "Export a session as Markdown.",
            body: [
              "The session menu has Copy Session as Markdown and Export Session…, its earlier parts included.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Archive ended sessions automatically.",
            body: [
              "Settings › General can archive ended sessions after 24 hours, 3 days, a week or 30 days without activity. Archived sessions stay searchable and can be resumed.",
            ]),
          Entry(
            ordinal: 6,
            headline: "Star a session",
            body: [
              "from its right-click menu to keep it at the top of the sidebar, in the order you chose. Stars come back with the window.",
            ]),
          Entry(
            ordinal: 7,
            headline: "Team workers have alternates.",
            body: [
              "In Settings › Teams, Add Alternate under a role gives it other agents and models to try, in the order the arrows set. Before starting a worker, Drakar skips the choices whose usage is full, and tells the lead why when none is left. A research or review worker that hits its limit mid-turn is retried once on the next choice.",
            ]),
          Entry(
            ordinal: 8,
            headline: "Workers close themselves.",
            body: [
              "Settings › Teams › Close workers: after the lead reviews a worker's work (the default), when the lead's turn ends, or manually. Workers that failed, hit a limit or asked a question stay open.",
            ]),
          Entry(
            ordinal: 9,
            headline: "Fork Codex and Antigravity sessions.",
            body: [
              "The composer's Fork, and Fork conversation from here or Fork entire session on a prompt, now work for Codex and Antigravity sessions too. Grok Build cannot fork yet.",
            ]),
          Entry(
            ordinal: 10,
            headline: "Codex speed.",
            body: [
              "For a Codex model that offers faster tiers, a pill in the composer picks the speed of the next turn.",
            ]),
          Entry(
            ordinal: 11,
            headline: "Two more team roles: fact research and testing.",
            body: [
              "Fact research checks outside facts and cites its sources; testing reproduces issues and writes and runs tests, editing only test files. Each role in Settings › Teams is now Disabled, Optional or Preferred, and the new two start disabled.",
            ]),
          Entry(
            ordinal: 12,
            headline: "The lead knows its team.",
            body: [
              "When you pick, swap or edit a team, or go back to Solo, the lead is told with your next prompt, and Drakar's MCP server lists each worker's role and model.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 13,
            headline: "Sessions another session started are grouped.",
            body: [
              "In the sidebar, a session's agents and child sessions sit under it, behind a disclosure saying how many there are and how many are working. In the tab bar, its read-only children (reviewers, research) sit behind a badge on its tab, which lists them with a preview; Pin Child Tab keeps one in the strip.",
            ]),
          Entry(
            ordinal: 14,
            headline: "Settings' panes are grouped",
            body: [
              "under Sessions and Connections headings.",
            ]),
          Entry(
            ordinal: 15,
            headline: "Prompts sent by another agent are marked.",
            body: [
              "A message a session received through Drakar's MCP server shows \"Agent via MCP\" with the sending session's name, which a click opens, so it is not mistaken for one you wrote.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 16,
            headline: "Sort Project Tabs by Name moves the tabs too.",
            body: [
              "It reordered the windows and left the tab bar as it was, so clicking a project's tab showed another project's sessions, and adding a tab afterwards could crash Drakar.",
            ]),
          Entry(
            ordinal: 17,
            headline: "A composer shortcut no longer types its key too",
            body: [
              ", once it has run.",
            ]),
          Entry(
            ordinal: 18,
            headline: "Typing a team's name no longer lags.",
            body: [
              "Each letter used to redraw every open project window.",
            ]),
          Entry(
            ordinal: 19,
            headline: "VoiceOver names the agent",
            body: [
              "of a session tab and, on iPhone, of a session row.",
            ]),
          Entry(
            ordinal: 20,
            headline: "Drakar for iPhone",
            body: [
              ": a question's answer scrolls above the keyboard, answers that need the Mac are disabled while it is offline (plans, forms and drafts are kept), and pairing another Mac clears what the previous one showed.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_21_0: Release = Release(
    version: "1.21.0",
    date: "2026-12-15",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Teams.",
            body: [
              "In Settings › Teams, choose an agent and a model for research, implementation and review, and how many may work at once. Pick the team in the composer, where it says Solo, and that session leads: it decides what to hand over, and each worker opens in a tab beside it. Research and review only read; implementation edits the same folder. The lead needs Drakar's MCP server, with Allow writes on.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Claude Code sessions agents start can choose their account.",
            body: [
              "In Settings › Teams › Account Routing, turn on the accounts to share and a reserve to keep on each. Drakar can then pick one by what is left of its five-hour and weekly limits, for sessions started through its MCP server, for reviews, or both. An agent can also list those accounts and name one. The sessions you start yourself keep their usual account.",
            ]),
          Entry(
            ordinal: 2,
            headline: "Codex's own subagents show as agents.",
            body: [
              "An agent Codex starts has its card, with its task, its steps and its report, and is listed in the agents pill and the agent map. Its text and its turns used to be mixed into the session's own.",
            ]),
          Entry(
            ordinal: 3,
            headline: "HTML files open as a web page.",
            body: [
              "An `.html` file in the editor shows as its page, with its scripts, styles and pictures from the project, and the edits you have not saved yet. The switch at the right of the editor's tabs, or ⇧⌘V, shows the source. In a project, it loads again when an agent changes the file or a file it uses. A link to another page or text file of the project opens it in a tab, and a web link opens in your browser. Right-click › Inspect Element opens Safari's Web Inspector. The preview loads nothing from the network: what the page tries to fetch is refused and counted in a bar over it.",
            ]),
          Entry(
            ordinal: 4,
            headline: "Sign in again from Drakar.",
            body: [
              "When Claude Code's login runs out (\"this login reached its time limit\"), its card offers Sign In…, which runs `claude auth login` for that session's account in the window's terminal. Once you are signed in, Retry resumes the session in a new process and sends the refused prompt again, or what the composer holds. The account popover warns a week before a login ends, and every Claude account there has Sign In Again… on its right-click menu.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Help › Check for Updates….",
            body: [
              "The menu checks for a new Drakar at once, as Settings › Updates › Check Now does.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 6,
            headline: "Answer Last Question works while a turn runs.",
            body: [
              "Review › Answer Last Question can now be picked mid-turn, even after you have replied: the other agents answer the question the session asked before that turn. Their answers go back once the turn ends.",
            ]),
          Entry(
            ordinal: 7,
            headline: "The sidebar marks sessions another session started.",
            body: [
              "An open session started or used as a reviewer by another has the same arrow there as on its tab, with the other session's name.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 8,
            headline: "A session Codex starts through Bastion is linked to it",
            body: [
              ": its tab names the session that started it, and that session's agents pill lists it.",
            ]),
          Entry(
            ordinal: 9,
            headline: "\"Drop to attach\" no longer stays over a session",
            body: [
              "once the drag is over.",
            ]),
          Entry(
            ordinal: 10,
            headline: "Asking the same agent for a review again works after its tab was closed.",
            body: [
              "With Send Review Back Automatically off, it was refused as already reviewing.",
            ]),
          Entry(
            ordinal: 11,
            headline: "A question followed by a code block reaches the reviewers whole.",
            body: [
              "A blank line inside the code used to leave the question out of what they were asked.",
            ]),
          Entry(
            ordinal: 12,
            headline: "Switching accounts twice in a row no longer moves a session's files twice.",
            body: []),
          Entry(
            ordinal: 13,
            headline: "A file that comes back on disk as you saved it loses its deleted or conflict mark",
            body: [
              "in the editor.",
            ]),
          Entry(
            ordinal: 14,
            headline: "`drakar_open_file` finds the passage an agent names exactly",
            body: [
              ", its indentation and line breaks included.",
            ]),
          Entry(
            ordinal: 15,
            headline: "Long sessions and reviews cost less.",
            body: [
              "A transcript that grows is no longer read whole for its title at each write, and a reviewer at work no longer redraws the session it reviews.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_20_0: Release = Release(
    version: "1.20.0",
    date: "2026-12-13",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Claude Code sessions get a title.",
            body: [
              "After your first prompt, Drakar asks Claude Code for a short title, as the VS Code extension does, and shows it in the tab, the sidebar and Home; Claude Code's own resume list shows it too. A name you give with Rename still wins. Turn it off in Settings › Agents › Claude Code › Title sessions.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Codex sessions can be titled on this Mac.",
            body: [
              "The Codex session title model has a new choice, On this Mac: Apple Intelligence writes the title, with no Codex request.",
            ]),
          Entry(
            ordinal: 2,
            headline: "Messages held from other sessions ask you.",
            body: [
              "When one session sends another a message and only one of them bypasses permission prompts, Claude Code holds the message back. Drakar now shows it as a card above the composer, with its sender, the reason and a preview: Deny, Deliver, or Always Deliver in This Session, which a strip lets you turn off again. Before, the message was dropped unseen after five minutes.",
            ]),
          Entry(
            ordinal: 3,
            headline: "Codex and Antigravity usage limits show their card.",
            body: [
              "A Codex turn refused for its usage limit, or Antigravity's \"Individual quota reached\" warning, now shows the usage-limit card with its reset, marks the session Limited, and offers Continue When It Resets, as Claude Code's limits do.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 4,
            headline: "The floating cards and the find bar are on glass",
            body: [
              ", as the rest of macOS's floating controls are.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 5,
            headline: "Project windows come back after a quit or a crash.",
            body: [
              "Every project window is saved at quit, a quit while windows are still reopening keeps the ones not open yet, and a window shows only its own project's sessions after a crash, never another's.",
            ]),
          Entry(
            ordinal: 6,
            headline: "Grok Build background tasks hold the session.",
            body: [
              "A turn that left a monitor or a background command running no longer reads as done, so a shortcut's close-after-turn waits for it instead of closing the tab and killing it, and the turn Grok starts by itself to read a finished task's report is shown as one.",
            ]),
          Entry(
            ordinal: 7,
            headline: "The context gauge of a Codex or Antigravity session uses its own window",
            body: [
              ", the one the agent reports, rather than Claude Code's 200k.",
            ]),
          Entry(
            ordinal: 8,
            headline: "Clicking beside a rendered Markdown file's text gives the file the keys",
            body: [
              ", which the composer used to keep, so ⌘F and scrolling keys reach the file.",
            ]),
          Entry(
            ordinal: 9,
            headline: "Committing no longer risks a crash in the Changes and Branches panes",
            body: [
              ", which keep one list under their status messages.",
            ]),
          Entry(
            ordinal: 10,
            headline: "A working session's transcript costs less.",
            body: [
              "Its spinner and streaming code blocks take a fraction of the CPU they did.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_19_0: Release = Release(
    version: "1.19.0",
    date: "2026-12-11",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Agents can show you a file.",
            body: [
              "A new MCP tool, `drakar_open_file`, opens a file in the editor of the window whose folder holds it, with the lines or the passage the agent names selected: the code a finding is about, or the plan it just wrote. The window comes to the front without taking the keyboard from the app you are in. It needs Allow writes, and changes nothing on disk.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Markdown files open rendered.",
            body: [
              "A `.md` file in the editor shows as the transcript shows a reply: headings, tables, code, its YAML front matter as a block, and its images, a thumbnail for a file beside it and a link for one on the web, which Drakar does not fetch. The switch at the right of the editor's tabs, or ⇧⌘V, shows the source; each tab keeps its own choice. Its links open files in the editor and jump to its headings, ⌘F searches it, and it follows the file as an agent changes it. Opening it at a line, or a change on disk that clashes with your edits, shows the source.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 2,
            headline: "An agent starting a Codex, Antigravity or Grok Build session gets the model it names.",
            body: [
              "`drakar_start_session` now matches the model against the agent's own list: part of one model's name picks that model, and a name that matches none, or several, is refused with the list before anything starts. Codex used to take an unknown name as is and fail the first turn with a misleading ChatGPT-account error. Claude Code models are passed on as given.",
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
            headline: "Review panels.",
            body: [
              "The lead can ask one reviewer or several in parallel to check the same work. Add alternates under Review in Teams and turn on Prefer a review panel. Open the team inbox to compare findings, read the original replies and see the lead’s conclusions, even after the reviewer tabs close.",
            ]),
          Entry(
            ordinal: 1,
            headline: "MCP diagnostics.",
            body: [
              "`drakar_capabilities` lists the tools Drakar offers, the permission switches and the supported protocol versions.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 2,
            headline: nil,
            body: [
              "Drakar now recognizes team calls wrapped by Antigravity and Grok Build, including those sent through Bastion.",
            ]),
        ]),
    ])

  // swift-format-ignore
  static let unreleased: Release? = unreleasedRelease
  // </generated:changelog>
}

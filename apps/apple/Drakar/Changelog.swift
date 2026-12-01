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
    guard UserDefaults.standard.string(forKey: seenKey) == nil else { return }
    markSeen()
  }

  /// Record that the notes for this build have been read.
  static func markSeen() {
    UserDefaults.standard.set(marketingVersion, forKey: seenKey)
  }

  /// Releases newer than the last one whose notes were read.
  ///
  /// Empty rather than everything when the key is unset — see
  /// `markSeenIfUnset()`.
  static var unseen: [Release] {
    guard let seen = UserDefaults.standard.string(forKey: seenKey), !seen.isEmpty else { return [] }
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
  static let releases: [Release] = [v1_9_0, v1_8_0, v1_7_0, v1_6_0, v1_5_0]

  // swift-format-ignore
  private static let v1_9_0: Release = Release(
    version: "1.9.0",
    date: "2026-12-01",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Drakar for iPhone answers.",
            body: [
              "From the Inbox, allow or deny a permission prompt (with the session-long rule it offers), answer a question, read and approve a plan or send it back with what to change, fill in an MCP server's form, and reply to a session that asked you something. In a session, a composer sends (queued while a turn runs), with Stop, Send Now and End. Start a session from the phone in a project of your Mac's or the runner's, with its agent and mode. A background session opens in its window on the Mac from the phone, and its questions become answerable. The phone sends what you chose; your Mac builds the answer, as its own window would, and refuses what the window refuses.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Per-phone switches.",
            body: [
              "Settings › iPhone has, for each phone, Send work and Answer permission prompts, both on. Questions and forms are always answerable.",
            ]),
          Entry(
            ordinal: 2,
            headline: "App Lock on the phone.",
            body: [
              "Off by default: Face ID or your passcode when Drakar opens, and when it comes back after 5 minutes.",
            ]),
          Entry(
            ordinal: 3,
            headline: "Next Session Needing You goes across projects, on ⌘J.",
            body: [
              "⌘J (was ⇧⌥⌘↓), and a new toolbar button that counts the sessions waiting on you in every project window, go to the next session that wants you wherever it is: a permission prompt or a question in another project comes before an unread session here, and that project's window comes forward. Session › After Replying (also in the sidebar's sort menu) replaces Next After Replying: stay on the session, go to the next one in this window, or the next one in any project.",
            ]),
          Entry(
            ordinal: 4,
            headline: "Previous and next project.",
            body: [
              "Window › Show Previous Project (⌃⌘←) and Show Next Project (⌃⌘→) bring the other project windows forward in turn, in their tab and window order.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Reload Connectors.",
            body: [
              "An MCP server you add while a session is open now connects without quitting Drakar. The Connectors tab's new reload button, or Session › Reload Connectors, resumes the session in a new process, which reads your MCP config again. It's available between turns, for a Claude Code session on this Mac. Approvals you gave for that session only don't carry over, just as after End Session.",
            ]),
          Entry(
            ordinal: 6,
            headline: "Every live session in the toolbar.",
            body: [
              "Beside Next Session Needing You, the toolbar counts the agents working and sleeping in every project, on this Mac and the runner, sessions a terminal or VS Code runs included. Click the counts for a list of every live session by Needs You, Working and Sleeping; click one to show it in its window, taken back from the background if it runs there. A runner's background session and a Codex one in the background count as sleeping whatever they do, since they report no turn state to this Mac.",
            ]),
          Entry(
            ordinal: 7,
            headline: "Open a tool card's file.",
            body: [
              "Click the path on a Read, Write or Edit card to open the file in the editor, at the first line read or at the edit's new text.",
            ]),
          Entry(
            ordinal: 8,
            headline: "Copy a file's path from the file tree.",
            body: [
              "Right-click a file or folder in the sidebar's file tree for Copy Path and Copy Relative Path, which counts from the project's folder.",
            ]),
          Entry(
            ordinal: 9,
            headline: "Message times and day dividers.",
            body: [
              "The transcript shows the time under each of your messages and the day above the first message of each day, for live sessions and for Claude Code and Codex history. The timeline's hover label leads with the turn's time and how long it took, and the rail marks where a new day starts. Turn the times off in Settings › Appearance › Show message times.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 10,
            headline: "The bar over the transcript follows your scroll.",
            body: [
              "Scrolled back, it shows the message that started the turn you're reading, with the time you sent it, and clicking it goes to the top of that turn. At the bottom it shows your latest message, as before.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 11,
            headline: "The timeline's hover label sits beside its turn.",
            body: [
              "It showed at the top of the rail whatever turn you pointed at; it now sits next to that turn and glides between turns.",
            ]),
          Entry(
            ordinal: 12,
            headline: "Grok's allowance reads 0 % after a reset.",
            body: [
              "Right after a new period started, Grok Build's meter showed no usage reading at all instead of 0 %.",
            ]),
          Entry(
            ordinal: 13,
            headline: "Drakar for iPhone is readable in dark mode.",
            body: [
              "Tool names, their targets and the Thinking label drew in dim purple on black.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_8_0: Release = Release(
    version: "1.8.0",
    date: "2026-11-30",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Drakar for iPhone, reading.",
            body: [
              "Pair an iPhone in Settings › iPhone with a QR code, and it sees what your Mac's Drakar holds from anywhere: an Inbox of what your sessions ask you, background sessions included, every session by project with its state, cost and last line, and a session's transcript, live as it streams. Your Mac and your phone talk through Drakar's relay, encrypted end to end: the relay carries what it cannot read. Nothing connects until a phone is paired. Answering and sending from the phone come next.",
            ]),
          Entry(
            ordinal: 1,
            headline: "An agent can start a session in a permission mode.",
            body: [
              "`drakar_start_session` takes `mode`; the modes that let a session do what a prompt would ask need Let agents answer permission prompts. Session rows over the MCP server now carry the conversation's cost and the agent's last line, and `drakar_wait` wakes when a session moves rather than polling every second.",
            ]),
          Entry(
            ordinal: 2,
            headline: "The agents pill counts the sessions a session started.",
            body: [
              "When an agent starts another session through Drakar's MCP server, or you ask for a Review, the composer's agents pill now counts that session while it works, beside the subagents, and its dot turns blue when it waits for your permission or an answer. The agent map lists these sessions in a section of their own, with their agent, title and state (working, waiting for you, idle with a reply ready, in the background, or ended). Click one to go to its tab, Stop to interrupt its turn, or right-click to show the call that started it or to end it. Drakar reads the link from the parent's own transcript, so it is still there after a relaunch. This works for sessions that Claude Code and Antigravity start. Codex sessions don't show their MCP calls yet, so a session that Codex starts isn't counted.",
            ]),
          Entry(
            ordinal: 3,
            headline: "Sync your branch from the History pane.",
            body: [
              "The header counts what to push and to pull (↑3, ↓2, as of the last fetch); click the count to sync: Drakar pulls the upstream's commits if it has any, fast-forward only, then pushes yours. A branch with no upstream gets a cloud button that publishes it to `origin`. A branch that has diverged from its upstream says so and is left for you or an agent to merge or rebase.",
            ]),
          Entry(
            ordinal: 4,
            headline: "Read a text attachment in place.",
            body: [
              "Click a text attachment's chip on a prompt (a `review.md`, a hand-over note) and a sheet shows it, Markdown rendered as the transcript renders it, other text monospaced, with Copy.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 5,
            headline: "An agent that ends a session over the MCP server can close its tab too.",
            body: [
              "`drakar_end_session` takes `close_tab`, which closes the tab as Close Tab does, so a session an agent started and is done with leaves your tabs and is listed with the ended ones; ⇧⌘T brings it back. A tab holding a message you typed and have not sent is never closed that way. A session ended but still in its tab is now listed with the state `ended`, where it read `idle` before.",
            ]),
          Entry(
            ordinal: 6,
            headline: "The Branches pane tells worktrees from branches.",
            body: [
              "Worktrees get a header of their own and an icon of their own.",
            ]),
          Entry(
            ordinal: 7,
            headline: "Busy background tabs cost less.",
            body: [
              "A session's transcript is no longer drawn while its tab is out of sight, and catches up when you show it; the sidebar and the Session menu redraw less while agents stream.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 8,
            headline: "Drakar opens a project window for an agent even when it started with none.",
            body: [
              "An agent over the MCP server got \"Open a Drakar window once, then try again.\" from a Drakar reopened with every window closed; the File menu now hands the window opener over at launch.",
            ]),
          Entry(
            ordinal: 9,
            headline: "Grok Build sessions load the project's AGENTS.md and skills.",
            body: [
              "Grok ignores a folder's AGENTS.md, skills, hooks and MCP servers until you trust it, and it never asked Drakar, so a repository's own skills were missing from every Grok session there. Grok now asks the first time it opens a session in a folder you have not trusted, and Drakar shows the question as a sheet, even in Bypass. Trust it and the session starts again with the folder's instructions and skills; Grok remembers the answer. Agents driving Drakar over MCP cannot answer it for you.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_7_0: Release = Release(
    version: "1.7.0",
    date: "2026-11-29",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Find with ⌘F, as in VS Code.",
            body: [
              "⌘F searches whatever has the keys. In the editor, a find box opens over the file's top-right corner and marks every match as you type, the current one stronger, with ticks down the edge for the rest of the file. It has Match Case, Whole Word and Regular Expression switches, a count (\"3 of 12\"), and ⌘G and ⇧⌘G (or Return and ⇧Return) to step through. ⌥⌘F opens it with a replace row: Replace, or Replace All as one step of Undo, with `$1` filled in from a regular expression. From the composer, the tabs or the transcript itself, ⌘F searches the session's transcript: prompts, replies, thinking, and what tool calls ran and returned, including in cards that are closed. Stepping to a match scrolls there and opens the card or the thinking block it is in, and the timeline rail marks the turns with matches. ⌘E searches for the selection, and the query is shared with the system's find pasteboard, so it carries over to and from Safari or Xcode. Esc closes the box.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Hand work to another agent over Drakar's MCP server.",
            body: [
              "An agent can now start a read-only session at another agent with `drakar_start_session`'s `read_only`, set up as a reviewer is: it reads the folder and writes nothing. While Let agents answer permission prompts is on, its reads go unasked, since the calling agent could allow them anyway. `drakar_wait` with `turn_end` now gives what each session's turn said last, as `reply`, so a hand-off is a start and a wait. Rows name a session Drakar only follows `followedOnly`, and `readOnly` now means a session that writes nothing.",
            ]),
          Entry(
            ordinal: 2,
            headline: "Sync settings with iCloud.",
            body: [
              "Turn it on in Settings › General and each agent's default model, mode and effort, the reviewer, your shortcuts, the colours, the transcript's and Attention's switches, idle compaction and the terminal settings follow you to every Mac signed in to your iCloud account. Projects, folders, accounts, the `claude` path, Bypass, the MCP server, keep-awake and the runner stay on each Mac. The first time, a Mac takes the settings already in iCloud and adds its own for the rest. To reach iCloud, the app now carries three entitlements (its identifier, its team and its iCloud key-value store) where it carried none; the session host still carries none.",
            ]),
          Entry(
            ordinal: 3,
            headline: "History pane in the project sidebar.",
            body: [
              "A collapsible History pane, between Changes and Files, lists the latest commits of the folder Changes shows, with their lanes drawn as VS Code's graph draws them: the branch checked out there, its upstream and `main`, so a worktree's branch shows where it left `main`. Each row has the commit's subject, its branches and tags, and how long ago it was made; commits not pushed yet carry an arrow, and the folded pane counts them. Click a commit to open it in an editor tab with its message, author and every file it changed as a diff (a merge against its first parent), or right-click to copy its hash or message or insert it in the composer. Show More loads older commits. The pane only reads: it never checks out, reverts or resets anything.",
            ]),
          Entry(
            ordinal: 4,
            headline: "Claude Code Remote Control.",
            body: [
              "Start Remote Control from a Claude Code session to continue it from another device.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Search the Sessions pane.",
            body: [
              "Filter the project’s sessions from the pane header.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 6,
            headline: "The inspector's tabs are now Session, Skills and Connectors.",
            body: [
              "Skills and MCP servers each get a tab of their own, with their own filter, in place of the split Skills & MCP tab, and MCP servers are called connectors. Hover a connector to reconnect it: in a running session, it connects again there; otherwise Drakar checks it again as a new session would connect it. Permission rules moved out of the inspector to a sheet, Session › Permission Rules…, which lists, adds and removes them as the Rules tab did.",
            ]),
          Entry(
            ordinal: 7,
            headline: "Grok Build and Antigravity sessions show when they last worked.",
            body: [
              "Their rows in the sidebar and over the MCP server had no last-activity time until reopened; they now take it when a turn ends. A reopened Codex row also keeps the newer of its two dates rather than the one read when it was restored.",
            ]),
          Entry(
            ordinal: 8,
            headline: "Settings › Models is now Settings › Agents.",
            body: [
              "It holds everything about the agents, so New Sessions Run and Allow Bypass Permissions move there from General, above each agent's command, version, account, model, effort and mode.",
            ]),
          Entry(
            ordinal: 9,
            headline: "The context gauges turn amber from 50 %, or the share you choose.",
            body: [
              "The ring in the composer, the sidebar's gauge and the inspector's bar used to wait for 75 %. Pick 50, 60, 70, 75 or 80 % in Settings › Appearance; red still starts at 90 %.",
            ]),
          Entry(
            ordinal: 10,
            headline: "Open a subagent’s transcript in an editor tab.",
            body: [
              "Its card shows the latest steps, and the tab gives you the full conversation.",
            ]),
          Entry(
            ordinal: 11,
            headline: "Fork Claude Code while a turn is running.",
            body: [
              "The fork starts from before the current turn.",
            ]),
          Entry(
            ordinal: 12,
            headline: "Open folders from Home or File › Open Folder.",
            body: [
              "On Home, project search now sits in the Projects header.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_6_0: Release = Release(
    version: "1.6.0",
    date: "2026-11-28",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Ask another agent for a review.",
            body: [
              "The composer's new Review menu lists the agents: pick one and it opens a read-only session there with the conversation attached, asked to review a waiting plan, else the uncommitted changes this session made (other sessions' changes in the same folder are named as out of scope), else the last answer (or pick Work or Last Answer from its submenus). When the reviewer is done, its review goes straight back to your session, which acts on it: a waiting plan is sent back for revision, anything else is sent as a message with the review attached. Turn off Send Review Back Automatically in the menu to get a card with Use instead. A reviewer asks no more than your session does: from a session in Bypass, a Claude Code reviewer runs without prompts inside Claude Code's sandbox, which lets it write nothing in the project; Codex reviewers never ask; Grok Build and Antigravity reviewers read without asking but still ask before running a command.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Branches pane in the project sidebar.",
            body: [
              "A collapsible Branches pane lists every worktree of the project's repository, the main checkout first and then each linked worktree wherever it lives. Each row shows the worktree's branch, how many commits it is ahead of and behind `main` (or how many are unpushed, for `main` itself), its changed files, its last commit and a dot for each session working in it. Below come the local branches with unmerged commits that no worktree has checked out. Click a worktree to see its files in Changes. Its menu starts a session there or removes the worktree, and its merged branch with it. Removal is refused while the worktree has sessions, changes, a lock, an open window or another worktree inside it. The Git pane is now called Changes, and it follows the shown session's folder, so a session in a worktree shows that worktree's changes.",
            ]),
          Entry(
            ordinal: 2,
            headline: "A terminal in the project window.",
            body: [
              "⌃`, the toolbar or View › Show Terminal opens a terminal in the project's folder, and ⌃` hides it again. Settings › Terminal sets its scrollback and bell.",
            ]),
          Entry(
            ordinal: 3,
            headline: "Move a conversation to another agent.",
            body: [
              "The composer's agent pill and the tab's Move to Provider menu start the conversation again at another agent, with what was said so far handed over as an attachment, and the earlier conversation shown above the new one.",
            ]),
          Entry(
            ordinal: 4,
            headline: "Composer shortcuts.",
            body: [
              "Settings › Composer Shortcuts keeps prompts and skills you send often as buttons beside the effort level, each with an icon, an optional keyboard shortcut, Send Immediately, and Close After the Turn. Up to four can also sit in the toolbar.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Subagents in an agent map.",
            body: [
              "Once a session starts a subagent, the composer counts the agents at work, with a dot for the most urgent, and opens a map of the session, its agents nested by the call that started each, and its other background tasks.",
            ]),
          Entry(
            ordinal: 6,
            headline: "A session waiting on background work says so.",
            body: [
              "A turn that ends with a command or subagent still running no longer reads as idle: the transcript lists what it waits on, with how long each has run and a Stop, and the row and tab show a hollow ring. Until the last task ends, the session counts as working for Home, Keep Awake and closing.",
            ]),
          Entry(
            ordinal: 7,
            headline: "Context use in the composer.",
            body: [
              "A ring beside the prompt cache timer shows how full the context is, amber from 75 % and red from 90 %, and opens a popover with the figures, Compact, and a per-conversation choice to compact before the cache expires. Compact now works for Codex, Antigravity and Grok Build too.",
            ]),
          Entry(
            ordinal: 8,
            headline: "A timeline along the transcript.",
            body: [
              "A rail on the transcript's right edge marks each prompt and each agent turn, with marks for file edits, failures and questions. Click or drag to jump to a turn. View › Hide Timeline turns it off.",
            ]),
          Entry(
            ordinal: 9,
            headline: "Claude Code's guess at your next prompt.",
            body: [
              "With Claude Code 2.1.332 or later, the empty composer shows the prompt it expects you to send next, and Tab writes it in.",
            ]),
          Entry(
            ordinal: 10,
            headline: "Agent CLI versions in Settings › Models.",
            body: [
              "Each agent's row shows the installed version beside the newest its vendor publishes, and Update runs the CLI's own `update`. Reading the newest version is a new connection Drakar opens: only while Settings › Models is open, at most every 15 minutes, to the three addresses [SECURITY.md](https://github.com/mgcrea/drakar/blob/main/SECURITY.md) names, with no identifier. Grok's row asks the `grok` you installed.",
            ]),
          Entry(
            ordinal: 11,
            headline: "Images on tool cards.",
            body: [
              "A picture an MCP tool returns, a screenshot read from disk, or a PDF's pages show as thumbnails on the tool's card, and open in Quick Look.",
            ]),
          Entry(
            ordinal: 12,
            headline: "Tool cards say more while closed.",
            body: [
              "A shell call shows its first lines of output, a search its count, a refused call the reason. Cards show paths relative to the project, +/− counts for file changes, and the line range of a read.",
            ]),
          Entry(
            ordinal: 13,
            headline: "Configure MCP clients from Settings.",
            body: [
              "Settings › MCP Server lists Claude Code (a row per account), Codex, Grok Build, Cursor, VS Code and Antigravity CLI, and Configure writes Drakar's address and token into each one's own config, with Remove to take it back out. Configured clients follow a regenerated token or a new port on their own; copying a configuration by hand stays for any other client.",
            ]),
          Entry(
            ordinal: 14,
            headline: "Each conversation's cost.",
            body: [
              "Sidebar rows, the footer and the inspector show the conversation's running cost.",
            ]),
          Entry(
            ordinal: 15,
            headline: "Archive many sessions at once.",
            body: [
              "⌘-click and ⇧-click mark rows of Ended or Archived, and ⌘⌫ archives the marked rows, or the previewed one before moving on to the next.",
            ]),
          Entry(
            ordinal: 16,
            headline: "More from the keyboard and the toolbar.",
            body: [
              "⌥⌘← and ⌥⌘→ show the previous and next session, a project's tab counts its sessions and marks those that need you, a toolbar button opens the Skills window, and the Projects button becomes Tab Overview.",
            ]),
          Entry(
            ordinal: 17,
            headline: "Copy a turn.",
            body: [
              "A copy button appears beside a prompt or a reply under the pointer.",
            ]),
          Entry(
            ordinal: 18,
            headline: "Markdown tables",
            body: [
              "in the transcript.",
            ]),
          Entry(
            ordinal: 19,
            headline: "Grok Build and Antigravity catch up.",
            body: [
              "Grok Build sessions get slash commands, skills and permission modes. Antigravity and Codex questions open the question panel. Antigravity sessions show their cached input tokens. Codex sessions can be titled by a model of your choice (Settings › Models).",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 20,
            headline: "⇧⌘T reopens the last closed tab.",
            body: [
              "File › Reopen Closed Tab brings back the session tab you closed last in the window, and pressing it again goes further back, as in VS Code and the browsers. A session closed while still working is taken back from the background with its turn. File › New Project Tab moves to ⌥⌘T.",
            ]),
          Entry(
            ordinal: 21,
            headline: "Fork moves to the composer",
            body: [
              ", after Review, with the reason it is unavailable in its tooltip.",
            ]),
          Entry(
            ordinal: 22,
            headline: "A cold prompt cache shows in orange",
            body: [
              "when it expired over 50k tokens or more, since the next message costs more. Smaller or compacted conversations keep the dimmed timer.",
            ]),
          Entry(
            ordinal: 23,
            headline: "Clicking a thinking block toggles it and the blocks below",
            body: [
              ", leaving those above where they were. ⌥-click or the context menu expands or collapses them all.",
            ]),
          Entry(
            ordinal: 24,
            headline: "Usage resets show as a clock and a countdown",
            body: [
              ", with the exact date on hover.",
            ]),
          Entry(
            ordinal: 25,
            headline: "Changes lists files in VS Code's sections",
            body: [
              ", with icons and coloured status letters.",
            ]),
          Entry(
            ordinal: 26,
            headline: "A wider conversation column",
            body: [
              ", from 820 to 960 points.",
            ]),
          Entry(
            ordinal: 27,
            headline: "A go-ahead asked in prose counts as a question.",
            body: [
              "\"I'll wait for your go-ahead\" marks the session as asking, and a background task's turn no longer clears it.",
            ]),
          Entry(
            ordinal: 28,
            headline: "The agents' own icons",
            body: [
              "in the toolbar, pills and tabs.",
            ]),
          Entry(
            ordinal: 29,
            headline: "No more Claude Code version warning.",
            body: [
              "The footer and Settings no longer flag a `claude` outside a tested range.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 30,
            headline: "A crash in the transcript.",
            body: [
              "Scrolling could make the window lay itself out again and again until macOS stopped Drakar (1.5.0).",
            ]),
          Entry(
            ordinal: 31,
            headline: "The sidebar keeps its width across updates",
            body: [
              ", and starts wider.",
            ]),
          Entry(
            ordinal: 32,
            headline: "Selecting text across paragraphs",
            body: [
              "of a reply works.",
            ]),
          Entry(
            ordinal: 33,
            headline: "Codex directives",
            body: [
              "such as `::browser-complete` show as a status line, not as text.",
            ]),
          Entry(
            ordinal: 34,
            headline: "Session history",
            body: [
              "no longer lists Antigravity's placeholder sessions, and a session without a summary is named by its first prompt.",
            ]),
          Entry(
            ordinal: 35,
            headline: "Reopened tabs keep their titles",
            body: [
              "for every agent.",
            ]),
          Entry(
            ordinal: 36,
            headline: "The usage toolbar item",
            body: [
              "is no longer cropped.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_5_0: Release = Release(
    version: "1.5.0",
    date: "2026-11-27",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Antigravity and Grok Build agents.",
            body: [
              "Run Antigravity (`agy` over ACP) and Grok Build (`grok agent stdio`) sessions alongside Claude Code and Codex, with model selection, reasoning effort, permissions, session history, and MCP server support.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Toolbar agent switcher and live provider limits.",
            body: [
              "Click the toolbar's account button to switch a folder's agent between Claude Code accounts, Codex, Grok Build, and Antigravity, with live 5h/7d usage meters for Codex, Antigravity model pools, and Grok allowances.",
            ]),
          Entry(
            ordinal: 2,
            headline: "Settings › Models.",
            body: [
              "Configure executables, accounts, default models, effort, and permission modes per provider in one pane.",
            ]),
          Entry(
            ordinal: 3,
            headline: "Git pane in the project sidebar.",
            body: [
              "A collapsible Git section above Files lists modified, staged, and untracked files on the current branch and opens any file on click.",
            ]),
          Entry(
            ordinal: 4,
            headline: "Trailing `+` button on the tab strip.",
            body: [
              "Start a new session right beside the last tab, Option-click for the alternate agent, or right-click to pick any provider.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Open window sessions in the sidebar.",
            body: [
              "The project sidebar's This Window section mirrors the window's open tabs across every agent.",
            ]),
          Entry(
            ordinal: 6,
            headline: "Start idle sessions from the footer.",
            body: [
              "Click `Not started` in the session status bar to launch or restart an idle session.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 7,
            headline: "⌘T opens a new session.",
            body: [
              "New Session moves to ⌘T (replacing ⌘N), while File › New Project Tab moves to ⇧⌘T.",
            ]),
          Entry(
            ordinal: 8,
            headline: "Agent-specific working indicators.",
            body: [
              "The working spinner's animation, colour, and rotating verbs adapt to Claude Code, Codex, Antigravity, and Grok.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 9,
            headline: "Shift-Return in the composer.",
            body: [
              "⇧↩ inserts a newline instead of submitting the prompt.",
            ]),
          Entry(
            ordinal: 10,
            headline: "Single-verb working indicators.",
            body: [
              "Indicators with a single verb no longer repeat a random pick while rotating.",
            ]),
        ]),
    ])

  /// Work that is written down but not shipped.
  ///
  /// `nil` in any tagged build: CI asserts the CHANGELOG's head section is the
  /// tag's version, so there is no `[Unreleased]` left to emit by then. The
  /// pane shows it in debug builds only, where it is true of what is running.
  static let unreleased: Release? = nil
  // </generated:changelog>
}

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
  static let releases: [Release] = [v1_20_0, v1_19_0, v1_18_0, v1_17_0, v1_16_0]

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

  // swift-format-ignore
  private static let v1_18_0: Release = Release(
    version: "1.18.0",
    date: "2026-12-11",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Tabs in the terminal pane.",
            body: [
              "The + in the terminal pane's header, or ⌘T while a shell has the keys, opens another shell in the project's folder, in a tab of its own, named after the shell (\"zsh 2\"). ⌘W in a shell, or the tab's ×, closes it; closing the last one hides the pane. Outside the terminal, ⌘T and ⌘W still start a session and close a tab.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Copy Path and Show in Finder on a project's tab.",
            body: [
              "Right-click a project window's tab for its folder's path, or to show the folder in Finder, above the tab's own items. A runner project's path can be copied only.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_17_0: Release = Release(
    version: "1.17.0",
    date: "2026-12-10",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Ask other agents what they would answer.",
            body: [
              "When a session ends its turn asking you something, Review › Answer Last Question sends the question to another agent, or to all of them at once, with the conversation for context. Review › Brainstorm the Draft does the same with whatever you typed in the composer, attachments included, even in a session that hasn't started yet. Each agent reads the code and gives its recommendation and the alternatives it weighed, without editing anything. Their answers go back to your session, which says where they agree and where they differ, gives its own recommendation and waits for you.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Reconnect an MCP server from the composer.",
            body: [
              "Type `/mcp reconnect ` and the menu lists the session's MCP servers with their status, failed ones first, narrowed as you type. Return reconnects the highlighted one, at once even while a turn runs, and the transcript says whether it came back. With two or more failed, the first row reconnects them all. Claude Code refuses `/mcp reconnect` outside a terminal, so Drakar does it, as Inspector › Connectors does; `/mcp` alone still goes to Claude Code, which answers with a count of its servers.",
            ]),
          Entry(
            ordinal: 2,
            headline: "Switch a session's account from its footer.",
            body: [
              "Click the account name under the composer, such as \"Personal (Max 20x)\", for a menu of your Claude accounts. Picking one moves a started session there, as its tab's Move to does; a tab not started yet starts under it, and so do the window's next sessions.",
            ]),
          Entry(
            ordinal: 3,
            headline: "Go on under another account when one hits its limit.",
            body: [
              "With more than one Claude account, the usage-limit card offers Continue on <account> beside Continue When It Resets, or a menu of them when there are several. It moves the session there and sends what the composer holds, or \"continue\". An account at its own limit is greyed.",
            ]),
          Entry(
            ordinal: 4,
            headline: "Skills complete anywhere in a prompt.",
            body: [
              "Type `/` at the start of a word further into a prompt, or back at the start of one already written, and the menu lists the session's skills, narrowed as you type. Tab or Return writes the name in and keeps the rest of the prompt. Further in, Claude Code's model runs the skill with its Skill tool, and Codex is sent the skill as it is for one at the start; Claude Code's own commands, such as `/compact`, still only run from the start, so the menu leaves them out there. Claude Code and Codex sessions only.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Pick a search result on Home with the keys.",
            body: [
              "While Home's search field has the keys, the first result is highlighted. ↓ or Tab moves the highlight down through the projects, recent folders and sessions, ↑ or ⇧Tab moves it back, and Return opens it. Return used to open the first project only, with nothing showing which.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 6,
            headline: "Long sessions come back faster.",
            body: [
              "Reading a session's lines is about 17 times quicker, so a long conversation reopened after a relaunch, a transcript loaded from disk, and the sidebar's scans of your sessions all take less time. A 50,000-line session the session host kept is replayed in 0.8 s instead of 1.8 s, without the app pausing while it does.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_16_0: Release = Release(
    version: "1.16.0",
    date: "2026-12-07",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Drakar for iPhone notifies you.",
            body: [
              "When a session asks for a permission, asks a question, wants a plan approved or ends a turn you sent from the phone, your iPhone is notified, by default once you have been away from your Mac for 2 minutes or locked its screen. Allow, Deny and Reply work from the notification, after Face ID, without opening the app; tapping it opens the session, or the Inbox once that session is gone. Nothing shows while the app is in front, and a notification leaves once its item does. What notifies is set in Settings › iPhone › Notifications: when you're away, always or never, the delay, and whether a session's offers count. Each phone's row says how its last notification went. Notifications go from Drakar's relay to Apple with a placeholder, and your phone decrypts the real text.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Review the work while its turn runs.",
            body: [
              "Review Work can start before the turn ends, and so can the guess when the conversation already has uncommitted files. The reviewer is told the turn has not ended, so unfinished work is read as unfinished. Review Last Answer stays refused until the turn ends. With nothing of the conversation uncommitted yet, the guess says so instead of reviewing an older answer.",
            ]),
          Entry(
            ordinal: 2,
            headline: "⌥-click Review starts it.",
            body: [
              "⌥-click on the composer's Review icon reviews with the ticked reviewer, skipping the menu.",
            ]),
          Entry(
            ordinal: 3,
            headline: "Drop files to start a session.",
            body: [
              "Files dropped on the Sessions header, or on the empty room past the last tab, open a new session with them attached. The drop says \"Drop for a new session\" where there is room, and ⌥ held at the drop starts the other agent. A tab dragged past the last one still moves there.",
            ]),
          Entry(
            ordinal: 4,
            headline: "Keys for the sidebar and its panes.",
            body: [
              "⌘B hides or shows the sidebar, as in VS Code, beside the Mac's ⌃⌘S. ⌃⇧G folds Changes away or brings it back, as ⇧⌘E already did Files, and ⌃⌘1 to ⌃⌘5 do the same for Sessions, Branches, Changes, History and Files, from the top (View › Sidebar Panes). A pane brought back in a hidden sidebar shows the sidebar too. ⌥⌘B shows or hides the inspector, beside ⌥⌘0.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 5,
            headline: "A subagent's tab opened from its card takes ⌘W.",
            body: [
              "Opening a subagent from its card gives that tab the keys, so ⌘W closes it. It used to leave the keys in the session, where ⌘W closed the session's own tab.",
            ]),
          Entry(
            ordinal: 6,
            headline: "A moved session still tells the agent where it came from.",
            body: [
              "After Move to Project or Fork into Project, the note naming the folder it came from is kept until a prompt actually goes out with it. A start that failed, a session stopped before its first prompt, or a pending fork restored after a relaunch used to lose it.",
            ]),
          Entry(
            ordinal: 7,
            headline: "A shortcut can't take a menu's keys.",
            body: [
              "Settings › Shortcuts refuses keys a menu item already has, ⌘B say, with \"Already used by\". It used to save them, and the shortcut never ran.",
            ]),
          Entry(
            ordinal: 8,
            headline: "No leftover mode, model or effort once a session's process is gone.",
            body: [
              "When the session host was lost, a reattach failed or another window took a session over, its pills, the inspector and `drakar_get_session` kept showing what the gone process had applied.",
            ]),
          Entry(
            ordinal: 9,
            headline: "An agent can reach an older ended session by its id.",
            body: [
              "Drakar's MCP tools find a session by its full id even past the 100 most recently ended, so `drakar_send_message` can resume it. A prefix still only names sessions a listing shows.",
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
            headline: "HTML files open as a web page.",
            body: [
              "An `.html` file in the editor shows as its page, with its scripts, styles and pictures from the project, and the edits you have not saved yet. The switch at the right of the editor's tabs, or ⇧⌘V, shows the source. In a project, it loads again when an agent changes the file or a file it uses. A link to another page or text file of the project opens it in a tab, and a web link opens in your browser. Right-click › Inspect Element opens Safari's Web Inspector. The preview loads nothing from the network: what the page tries to fetch is refused and counted in a bar over it.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Sign in again from Drakar.",
            body: [
              "When Claude Code's login runs out (\"this login reached its time limit\"), its card offers Sign In…, which runs `claude auth login` for that session's account in the window's terminal. Once you are signed in, Retry resumes the session in a new process and sends the refused prompt again, or what the composer holds. The account popover warns a week before a login ends, and every Claude account there has Sign In Again… on its right-click menu.",
            ]),
          Entry(
            ordinal: 2,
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
            ordinal: 3,
            headline: "Answer Last Question works while a turn runs.",
            body: [
              "Review › Answer Last Question can now be picked mid-turn, even after you have replied: the other agents answer the question the session asked before that turn. Their answers go back once the turn ends.",
            ]),
        ]),
    ])

  // swift-format-ignore
  static let unreleased: Release? = unreleasedRelease
  // </generated:changelog>
}

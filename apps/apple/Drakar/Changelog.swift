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
  static let releases: [Release] = [v1_13_1, v1_13_0, v1_12_0, v1_11_0, v1_10_0]

  // swift-format-ignore
  private static let v1_13_1: Release = Release(
    version: "1.13.1",
    date: "2026-12-04",
    sections: [
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "A transcript you open again draws at once.",
            body: [
              "It lays out on the first pass and stays at its end while row heights settle, instead of a blank pane until you scroll. A scroll you are making is not pulled back to the bottom. A row you had left at is returned to only on the next update, then left alone if you have moved on.",
            ]),
          Entry(
            ordinal: 1,
            headline: "An image sent while a turn runs has a file.",
            body: [
              "For a Claude Code session on this Mac, the image is saved and named the way one that opens a turn is, so the agent can copy or attach the photo. The path stays out of the prompt. A session on the runner is unchanged, because that agent cannot read a file on this Mac.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_13_0: Release = Release(
    version: "1.13.0",
    date: "2026-12-03",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "How long ago the session started.",
            body: [
              "The footer shows it, as 5d 3h ago, and the date and time when you point at it. It is read from the first timestamp in the transcript.",
            ]),
          Entry(
            ordinal: 1,
            headline: "A closed MCP tool card shows its result.",
            body: [
              "JSON is shown as key: value lines, in the order it was written. Text shows its first 3 lines, an error its first 8, and a tool that returned nothing says (no output).",
            ]),
          Entry(
            ordinal: 2,
            headline: "Agents can reload a session's connectors.",
            body: [
              "A new MCP tool, `drakar_reload_connectors`, does what Reload Connectors does, so an agent that installs a server through Bastion can start using it without you clicking anything. An agent can reload its own session: the reload waits for its turn to end, then the session resumes in a new process and is told to carry on. It needs Allow writes, works for Claude Code sessions on this Mac, and is refused under Remote Control or within a minute of the last reload.",
            ]),
          Entry(
            ordinal: 3,
            headline: "The account picker on the website.",
            body: [
              "The screenshot gallery shows the toolbar's account picker: your Claude Code accounts, Codex, Grok Build and Antigravity, each with its limits and when they reset.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 4,
            headline: "The project sidebar can no longer cover the window.",
            body: [
              "It stops at 560 points, so its divider stays where you can grab it.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Drakar's tools name all four agents.",
            body: [
              "They say a session can be Claude Code, Codex, Antigravity or Grok Build, and that starting one covers all four, so an agent stops treating Drakar as Claude Code and Codex only.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_12_0: Release = Release(
    version: "1.12.0",
    date: "2026-12-03",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "More Codex activity in the transcript.",
            body: [
              "Web searches, dynamic tool calls, image views and calls to other agents appear as cards. Proposed plans appear as text.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Screenshot gallery on the website.",
            body: [
              "Browse seven screenshots of Drakar, including review, session moves and the Changes pane.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 2,
            headline: "MCP cards identify the tool.",
            body: [
              "Calls from Antigravity, Grok Build and Codex show the tool name, server and first argument. Drakar reads through Bastion's wrapper to show the underlying tool.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_11_0: Release = Release(
    version: "1.11.0",
    date: "2026-12-02",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Continue When It Resets.",
            body: [
              "A usage limit appears in the transcript with a countdown when Claude Code supplies a reset time. Choose Continue When It Resets to send the composer's message a minute after the reset, or send “continue” if the composer is empty. You can cancel and get your draft back.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Switch Claude accounts across projects.",
            body: [
              "The toolbar account picker can switch every project at once and offers to move eligible open Claude sessions to the selected account.",
            ]),
          Entry(
            ordinal: 2,
            headline: "Sort Project Tabs by Name.",
            body: [
              "The Window menu sorts the current window's project tabs in Finder order, with Home tabs last.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 3,
            headline: "Large media files open in their own apps.",
            body: [
              "File links to videos and other binary files over 8 MB open in the associated app.",
            ]),
          Entry(
            ordinal: 4,
            headline: "File links name a disconnected drive or share.",
            body: [
              "If the file's volume is disconnected, Drakar tells you which volume to reconnect.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Timeline hover labels keep the timestamp visible.",
            body: [
              "The timestamp stays inside the label when a prompt wraps onto two lines.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_10_0: Release = Release(
    version: "1.10.0",
    date: "2026-12-02",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "A changed file's diff in a tab.",
            body: [
              "Click a file in the Changes pane to see the whole file in a tab, its removed and added lines in place, on the side of the section you clicked it in: Staged, Working Tree, Untracked or Merge Conflict. The tab keeps up as the file changes. Click a line's number to open the file at that line, or Open File to open it at the first change. Open File in the row's menu opens the file itself, as a click used to.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Sort Tabs by Name.",
            body: [
              "In a tab's context menu, it sorts the window's tabs once, as Finder sorts names (\"task 2\" before \"task 10\"), untitled tabs last. A title the agent picks later moves nothing.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 2,
            headline: "Fork conversation from here works during a turn.",
            body: [
              "Right-click the running turn's prompt, or an earlier one, to fork without waiting for the turn to end; the fork keeps only the finished turns. A message sent during the turn, and the code rewinds, stay disabled until it ends.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 3,
            headline: "A link to a PDF opens it.",
            body: [
              "A file link to a PDF, an image or another file that isn't text opens in its own app. It used to fail, with no word at all when no file was open in the editor; a file that can't open now says so there too.",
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

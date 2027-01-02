# Driving a Debug Drakar beside the person's

How to check a change in a running Drakar without taking the person's screen or quitting their
copy: the `drive-debug-build` skill's recipe, and what is particular to Drakar. First measured on
2026-12-04 (kit 1.31.0, macOS 27).

## Launch

```sh
make build   # in apps/apple, never make run or make quit: they quit the person's Drakar
```

Then `apple_desktop_launch` with `path` set to `apps/apple/.build/Build/Products/Debug/Drakar.app`
and `channel: true`. It answers `channel: true`, a pid and `ready: true`, and starts beside the
person's Drakar. Put that pid on every verb.

**One driven copy at a time.** A second one refuses to start (`another driven Drakar is
running`) and exits 75: both would write the same home. Other sessions drive copies from their own worktrees,
and the `seed/` folder is shared too: check `pgrep -fl DrivingChannel` before writing a seed, or
their next launch picks it up.

## What a driven copy does differently

A Debug launch with `-DrivingChannel YES` (`DrivenHome`, `DrivenMode`):

- **Re-executes into a home of its own** before anything runs:
  `~/Library/Caches/io.mgcrea.Drakar.driven/home/`, the screenshot fixture written afresh at each
  launch, with `seed/` laid over it. `HOME`, `~/.claude`, `~/.codex`, Application Support and the
  session host's socket are all the copy's. `PATH` is the home's `bin/` and the system's: the
  fixture's fake `claude`, never the person's. The pid survives the re-exec, and so does the
  channel.
- **Keeps the app's bundle and id**, so it runs exactly the code being checked. Its preferences
  go to the suite `io.mgcrea.Drakar.driven` (`SupportDefaults.store`, swift-support-kit), emptied
  at each launch. **Settings can be changed freely**: nothing reaches the person's domain.
  `DrivenDefaultsTests` fails on any code that names the standard defaults again.
- **Isolated as a capture is** (`AppEnvironment.isIsolated`, `isSecondCopy`): no session host,
  runner, iCloud settings, MCP server, update check, keep-awake, `drakar` command, editor bridge,
  notification or Dock badge. The licence gate lets it work.
- **Reopens none of the person's windows and saves none over them** (`DrivenLaunch`), and none
  of its own unless seeded (below).
- **Counts its window as in sight** (`NSWindow.isInSight`). It is always under the person's
  windows, and Drakar stops drawing a covered window's transcript, so without this every
  transcript stays as it was when the window was first covered.
- **None of a capture's staging**: no pinned window, no key-window look, hover as usual.

## The seed folder: a check's own transcripts

Anything at `~/Library/Caches/io.mgcrea.Drakar.driven/seed/<path>` is at `home/<path>` once the
copy starts. A project at `seed/Projects/<name>/` is listed on Home, above the fixture's. To
check against one of the person's own transcripts, copy it in:

```sh
apps/apple/scripts/driven-seed.sh ~/.claude/projects/<folder>/<id>.jsonl longread
apps/apple/scripts/driven-seed.sh --clear
```

The copy's `cwd` is rewritten to `home/Projects/longread`, so the driven copy lists it under that
project and never opens the real folder. The original is only read. Its tool cards still name the
person's real paths: don't click one, it would open the real file in the editor.

A transcript written by hand works too, as compact JSON (`"cwd":"…"`, no space after the colon;
Python's `separators=(",", ":")`), as Claude Code writes it. The script rewrites only that form:
with spaces the `cwd` stays as it was, and the project showed "No sessions" (2026-12-22). Its row
is named after the file, not the `sessionId` inside: `marks.jsonl` is `sessions.ended.marks`.

The fixture's fake `claude` (`home/bin/claude`, a Perl script) answers every control request
with an empty success, so `initialize` lists no commands and the composer's `/` menu stays empty.
A `seed/bin/claude` replaces it: copy the fixture's and have it answer `initialize` with
`{commands: [{name, description, argumentHint, builtin?}]}` (done 2026-12-09 to check the `/`
menu). Remove `seed/bin` afterwards.

### A turn that ends

The scripted reply stops at its permission request and has no `result`, so its session stays
Working, and Fork and Move to another agent stay disabled: a press on them answers as done and
does nothing. The fake `claude` reads `home/.demo/claude-reply.jsonl` at each process's first
prompt, so it can be rewritten while the copy runs: an `init`, an `assistant` message and a
`result`, with a `session_id` of its own (2026-12-26).

Fork also needs the session's transcript on disk, which the fake never writes. Put a
`<session id>.jsonl` in the project's folder under `home/.claude/projects/`, beside the
fixture's.

### Reopening windows at launch

A `seed/reopen-windows.json` holding project names under the home's `Projects/`
(`["atlas-api", "fieldnotes"]`; `""` is `Projects/` itself) turns on `ReopenedWindows` in the
driven copy: it reopens them at launch as one window and its tabs, the way the person's Drakar
does after a quit (`ReopenedWindows.seedDrivenCopy`). The window list it saves at ⌘Q is in
`~/Library/Preferences/io.mgcrea.Drakar.driven.plist` (`drakar.openWindows`) until the next
launch empties it. Only the front tab is an accessibility window; its title is the last one
opened. Remove the seed afterwards. Used 2026-12-13: six projects, and a parent folder second,
all reopened.

## Reaching things

- **Home**: `home.project.<absolute folder>`, pressed by accessibility, opens the project.
- **Sidebar**: `sessions.header`; the Ended section's heading is `Ended (N)` (an `AXHeading`, pressable);
  rows are `sessions.ended.<session id>` and `sessions.attached.<tab id>`. A row opens on an
  accessibility press (its default action, added for this and for VoiceOver). A channel click on
  a row does nothing: the list ignores a first click in a window that is not key.
- **Tabs**: `sessions.tab.<session id>` for a session with one, else `sessions.tab.<tab uuid>`
  (a new session's uuid changes at every launch: look it up). Pressing a tab shows it.
- **Transcript**: `transcript`, an `AXScrollArea`. In the standard one its rows are behind
  SwiftUI's opaque list provider: accessibility lists none of them, so read it by picture (below).
  Metal's, the default, lists its cards (next item). Its copy button and pointer shapes follow a
  key window only, so a driven copy never shows them. Scrolling it through the
  channel works, in lines or pixels; positive `dy` goes up.
- **Metal and standard transcripts** (2026-12-23): Metal draws the transcript by default. For the
  standard one, once the copy runs and before opening a session,
  `defaults write io.mgcrea.Drakar.driven drakar.metalTranscript -bool NO`. A session already open
  keeps its renderer, and the next launch empties it. In the Metal
  one, unlike the standard transcript, the cards are listed by accessibility
  (`tool.<call id>.output`, `.image.0`): press them and read their positions back. The Metal
  canvas takes a first click in a driven copy (`CanvasScrollView.takesFirstMouse`), and two
  `click` steps on it are two single clicks: ask for a double click with `count: 2`. It keeps 64
  cards, so a check of what it frees needs a session with far more than that.
- **Composer**: `composer.field`, `composer.send`, `composer.mode`, `session.start`. Its menus
  (`composer.provider`, `composer.team`) open on a press, and their `AXMenuItem`s take one too.
- **Closing a tab**: a channel click on the × at the right end of the selected tab.
- **Teams** (2026-12-26): `composer.team` is there only once a team exists. `drakar.teams` written
  with `defaults` after launch was not picked up, so add one in the copy's Settings:
  `press_menu ["Drakar", "Settings…"]`, `select` the Teams row (an `AXRow` with no name, the
  second under Sessions), press `settings.teams.add`. With `settings.team.default` on, a new
  session leads it. Turn it off again before checking that a team is carried over. A role's agents
  are `settings.team.<role>.agent<N>.agent` and `.model`, N from 0, and with two or more agents
  `.up`, `.down` and `.remove`.
- **HTML preview** (2026-12-13): an `.html` file opened from the Files pane (`files.header`,
  then `file.<name>`) shows its page. Unlike the transcript, WebKit lists the page's
  elements by accessibility: its texts are `AXStaticText` values (have a test page write
  its results into a paragraph and read them back). A link pressed by accessibility opens
  nothing, and neither does a channel click, which WebKit ignores (the page's `onclick`
  never runs): a link opens a tab or the browser only right after a real click or key
  press, so following one is a hand check. The bar over the
  page is `htmlPreview.blocked` ("Remote content blocked (N)"), and the Preview/Source
  switch has segments named `Preview` and `Source`. A seeded project's files can be changed
  under `home/Projects/<name>/` while the copy runs: the folder watcher sees them.

## Reading back

The standard transcript has no accessibility rows, so read it from a capture of the driven window alone,
never by bundle id (both copies' windows are the same size in the same place). Find the window by
pid with `CGWindowListCopyWindowInfo` (`kCGWindowOwnerPID`, layer 0) and capture it with
`screencapture -x -o -l <window number>`. It captures the driven window's own content even though
the person's covers it. The copy has a second layer-0 window, a blank 500×500 one off screen:
take the large one (`kCGWindowIsOnscreen`, or the biggest bounds), or the capture is white
(2026-12-13).

## Traps

- **A preview tab is kept by sending a prompt in it.** A single press opens an Ended row in the
  preview tab, which the next one replaces. The double click that keeps it, and the row's context
  menu (Resume in This Window), are no use: the channel's double click keeps nothing, and
  `show_menu` answers as failed after 2 s although the menu is open, perhaps over the person's
  work, and its item is gone by the next call (2027-01-01). A prompt does (2026-12-26): `set_value` on `composer.field`, then press
  `composer.send`.
- **Menu shortcuts and SwiftUI commands** are disabled in an app that is never active; reach the
  same thing by a button.
- **An app-modal alert comes to the front, over the person's work** (2026-12-17). `runModal()`
  activates even a driven copy. Don't drive a path that reaches one while they are working: ask
  first. An alert shown with `NSAlert.ask(over:then:)` is a sheet of the driven window instead.
- **A send opens a permission sheet.** The fixture's scripted reply asks for a permission
  (`permission.deny`, `permission.allow`), and while that sheet is up, typed keys go to it
  (`responder: SheetPresentationWindow`) and Quit Drakar does nothing. Press
  `permission.deny` first (2026-12-09). Denied, the turn still never ends: see
  "A turn that ends" above.
- **The sidebar's dividers can't be dragged** (`ResizeHandle`, a SwiftUI `DragGesture`,
  2026-12-28): a channel drag on one hits the list behind it and moves nothing. Whether a view
  keeps the keys is a hand check too, the copy's windows never being key.
- **⌘F, ⌘P and the editor's focus are out of reach** (2026-12-11). ⌘F is caught by an
  `NSEvent` local monitor (`FindRouting`), which a channel key never passes through, and ⌘P is
  a SwiftUI command, disabled in a copy that is never active. After a press on a Files row the
  keys stay with the sidebar's hosting view: a file's text view never takes them, so a key
  typed next goes nowhere useful. Check those with unit tests and by hand, the swap a search makes
  from the Metal transcript to the standard one included. Links in a rendered
  Markdown file are `AXLink`s, and pressing one follows it.
- **Quit through the menu**: `press_menu ["Drakar", "Quit Drakar"]` by pid. It quits at once
  (an isolated launch asks nothing). Then check `ps -p <pid>` is gone and the person's Drakar is
  still running.

## Measured on 2026-12-04

- Launch by path with the channel, beside the person's 1.13.0: `channel: true`, `ready: true`; the
  re-exec kept the pid; `ps` showed `-DrivingChannel YES` and `HOME` in the driven home; Home
  listed the fixture's six projects only; `defaults read io.mgcrea.Drakar.driven` held the
  copy's own `drakar.projects`.
- Press (Home project, Ended heading, Ended row, tab), scroll (pixel and line), quit by menu: all
  reached the copy with `lane: channel` or by accessibility, and the person's app stayed in front.
- A long seeded transcript (5 MB) opened at its end; switching tabs and back, at the end or
  scrolled thousands of points up, drew it each time. The blank-on-focus the person reported
  was not reproduced this way: the deck kept the tab's view built (it keeps 6), and rebuilding one
  needs seven kept tabs, which this check did not make.

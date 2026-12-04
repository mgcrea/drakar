# Screenshots

Drakar's marketing captures come from `appshot` (`~/Projects/appshot`), driven by the
`screenshots-*` targets in `apps/apple/Makefile`. The goldens are in
`apps/apple/Screenshots/macos/golden/` (Git LFS, sealed by `manifest.json`), and the captions,
order and background are in `apps/apple/Screenshots/macos/screenshots.config.json`.

```sh
make screenshots-capture   # every stage, dark, behind whatever you are working in
make screenshots-check     # the golden gate
make screenshots-compose   # framed 2880x1800 images, and bare ones for the website
make screenshots-update    # accept the captures as the new goldens (review the diffs first)
```

Drakar is not on the App Store. The framed set is for the README, launch posts and the site.
`compose website` writes into `apps/website/src/assets/screenshots/`, a folder the pipeline
owns: it deletes every `.png` there before writing, so nothing made by hand belongs in it. The
home page's Screenshots section (`apps/website/src/components/Screens.astro`) imports them
statically, so a screen renamed or dropped in the config fails the site's build. It shows eight;
`home` is written but left out. The worktree checkouts have no `source/`, so compose from the
goldens there: `make screenshots-website SOURCE_DIR=$PWD/Screenshots/macos/golden`.

**Accepting one stage.** After `make screenshots-capture SCREENS="x:x" PARTIAL=1`, `source/`
holds that capture alone, and `appshot accept` refuses it ("The capture may have stopped
early"). Copy the other goldens in first (`cp -n golden/*~dark.png source/`), then call
`appshot accept` directly rather than `make screenshots-update`: its compose step would rebuild
the website folder from the partial `source/`, deleting every other screen's image there.

## Stages that run a turn

Most stages only open fixture transcripts. `review`, `reviewed` and `moved` (`DemoSeed.stageReview`,
`stageMove`) call the app's own `Project.review(_:with:)` and `Project.moveProvider(_:to:)`, so a
live agent turn has to come from the fake CLIs. What those need, found the hard way (2026-11-30):

- **Codex must look signed in.** Without an `account/read` reply that holds an `account`, the
  session reports "not signed in" and never opens a thread. `writeReview` writes one, so every
  stage that opens a Codex tab now gets it.
- **Reply files are per method, keyed by thread or session.** The fake `codex`/`grok` reads
  `.demo/rpc/<cli>/<method>-<threadId|sessionId>.jsonl`, else `<method>.jsonl`, `/` spelt `_`, and
  prints every line. A request with neither id (`thread/start`, `session/new`) can only use the
  unkeyed file. Codex: the `turn/start` response, then `turn/started`, the `item/completed`
  items and `turn/completed`. Grok (ACP): the `session/update` notifications first; the
  `session/prompt` response ends the turn.
- **The fake `claude` answers once per process**, from `.demo/claude-reply-<id>.jsonl` when it was
  launched with `--resume=<id>`, else from `.demo/claude-reply.jsonl` (the attention stage's new
  session).
- **`review` turns Send Review Back Automatically off** (`PreferenceKey.reviewSendsBack`). Left on,
  the finished review closes the reviewer's tab, so there would be nothing to show.
- Each of these stages waits for a marker its scripted turn produces (`DemoFixture.ID.refundEdit`,
  `themeWrite`), not only for `turnEnd`, since a resumed transcript is already `.completed` before
  the new turn starts.

## The accounts stage

`accounts` opens the toolbar's account picker over the hero's window. Three things make it
hold still, each learned on the first captures (2026-12-03):

- **Grok Build's and Antigravity's limits are `DemoFixture.grokUsage`/`agyUsage`.** A capture
  runs no live probe (`AppEnvironment.isIsolated`), so without them both rows have no meters.
  The second Claude Code account is `~/.claude-personal`, Codex's limits a `token_count` line
  in the review's rollout.
- **Its countdowns read `ScreenshotMode.fixedNow`**, the fixture's launch. The picker's
  `TimelineView(.everyMinute)` hands out the minute's start, so the time left moved with the
  second the capture landed on (2h 14m on one run, 2h 15m on the next).
- **It scrolls to the test run (`ID.testRun`) first.** The hero's transcript, resumed and shown
  with no scroll request, was drawn empty in a capture; the session stage never showed it
  because it scrolls to its edit.

## Videos

The promo videos for X are rendered from the captures by `appshot compose video --from-stills`,
which needs no app code. They are configured as `videos[]` in the same config: `x` is the
general tour, `x-agents` the review and move pitch. Rects in their beats are in the 2880x1800
capture's pixels. After a recapture, or to change a caption or timing (seconds, no app launch):

```sh
cd apps/apple
appshot compose video --config Screenshots/macos/screenshots.config.json \
  --from-stills Screenshots/macos/source --out Screenshots/macos/videos --appearances dark
```

The output, `Screenshots/macos/videos/`, is git-ignored. The end card's icon,
`Screenshots/macos/card-icon.png`, is `Drakar/Drakar.icon/Assets/1024.png` clipped to a rounded
rectangle (radius 22.37 % of the side). The built app's `Drakar.icns` holds nothing larger than
256 px, which shows blurry on the card.

## A second Drakar beside yours

A capture launches the Debug build as its own process, next to the Drakar you are using, and
never quits or touches yours. That takes more than a launch argument, because Debug and Release
share the bundle id `io.mgcrea.Drakar`:

- **Its own bundle id.** `DemoSeed.enterFixtureHome` (`Drakar/Screenshots/`) clones the Debug
  bundle to `/tmp/drakar-screenshots/Drakar Screenshots.app` with the bundle id
  `io.mgcrea.Drakar.screenshots`, signs the clone ad hoc, and re-executes into it (`execv`
  keeps the pid appshot follows). Preferences are kept by cfprefsd under the bundle id, and
  moving `HOME` alone does not move them: measured, a capture under the app's own id read all
  1,521 of the owner's keys. The capture's own domain is emptied at every launch
  (`forgetEarlierCaptures`). It lives in your real `~/Library/Preferences` and holds nothing
  but fixture paths.
- **Its own home.** `HOME` and `CFFIXED_USER_HOME` point at `/tmp/drakar-screenshots/home`,
  written afresh by `DemoFixture` each launch: six projects with git history, Claude Code
  transcripts, a Codex state database, a Grok Build session, the account's cached usage, and
  fake `claude`, `codex`, `grok` and `agy` executables (Perl, answering from reply files) on a
  `PATH` that holds nothing else of yours. Nothing reaches a model. The path is fixed rather
  than per-user, because tool results print absolute paths, and a golden taken on one Mac
  must match a capture on another.
- **`AppEnvironment.isIsolated`**, true for hosted tests and captures alike, keeps the capture
  off everything that is not a file under that home: the session host and its live sessions,
  the runner, iCloud settings, the MCP server's port, updates, keep-awake, the `drakar`
  command link and the editor bridge.
- **It draws while covered.** The capture never comes forward, so its window is occluded.
  The transcript is drawn only while its composer is in sight, and a covered window is not,
  which left every resumed session blank. A capture counts as in sight, as a driven copy does.

## Determinism

- Every date is an offset from the launch, chosen away from a rounding boundary, so relative
  times draw the same on every run. No staged screen shows an absolute time. One that starts
  to must be pinned. A prompt's clock is that offset from 14:00 UTC (`MessageTime.clock`),
  so it matches on another hour and in another time zone. Stored times keep milliseconds,
  and an offset that lands on a minute draws the one before, so those offsets sit twenty
  seconds inside it. The session-age footer reads this launch too: the minute `TimelineView`
  starts on can be a minute earlier.
- Hover is off in a capture (`hoverTracked`). `--no-activate` leaves the pointer wherever you
  left it, often over the capture's window, and SwiftUI reads the hover state from it.
- The stage clears the first responder before saying it is ready, so a focused composer's ring
  never appears on one run and not the next.
- The appearance is the one appshot asks for (`-ScreenshotAppearance`), whatever this Mac is
  set to.
- Each stage writes `SCREENSHOT-STATE {json}` to stdout and the unified log once its content
  exists, then touches appshot's ready file. To check a stage without a capture run:

  ```sh
  open -g -n "/tmp/drakar-screenshots/Drakar Screenshots.app" --stdout /tmp/state \
    --args -ScreenshotMode YES -ScreenshotStage agents -ScreenshotActivation none
  ```

- One capture at a time: the capture holds an `flock` on `/tmp/drakar-screenshots/capture.lock`
  for its life, and refuses that folder when it is not a directory of yours. A second capture
  prints `SCREENSHOT-FAILED` and exits 1. A capture that is broken still traps.

## Screen Recording

appshot needs Screen Recording for the process that runs it, which macOS attributes to the app
at the top of the chain. Run the targets from a terminal that has it. From an agent session
inside Drakar, that app is Drakar itself.

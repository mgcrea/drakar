# Screenshots

Drakar's marketing captures come from `appshot` (`~/Projects/appshot`), driven by the
`screenshots-*` targets in `apps/apple/Makefile`. The goldens are in
`apps/apple/Screenshots/macos/golden/` (Git LFS, sealed by `manifest.json`), and the captions,
order and background are in `apps/apple/Screenshots/macos/screenshots.config.json`.

```sh
make screenshots-capture   # five stages, dark, behind whatever you are working in
make screenshots-check     # the golden gate
make screenshots-compose   # framed 2880x1800 images, and bare ones for the website
make screenshots-update    # accept the captures as the new goldens (review the diffs first)
```

Drakar is not on the App Store. The framed set is for the README, launch posts and the site.
`compose website` writes into `apps/website/src/assets/screenshots/`, a folder the pipeline
owns: it deletes every `.png` there before writing, so nothing made by hand belongs in it. No
page uses those images yet. The site still draws its windows in HTML.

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

## Determinism

- Every date is an offset from the launch, chosen away from a rounding boundary, so relative
  times draw the same on every run. No staged screen shows an absolute time. One that starts
  to must be pinned.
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

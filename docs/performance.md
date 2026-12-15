# Main-thread performance

The person wants the fastest UI possible, and the main thread is where Drakar loses it:
every window, every session's stream and every file watcher end up there. This is how to
measure it, the rules that keep a streamed token from redrawing the app, and what was tried.
Measured on this Mac (Xcode 27.2, Swift 6.4.2) in November 2026.

## Measuring

- **`make -C apps/apple profile`** attaches Time Profiler to the running Drakar and prints
  the main thread's busy share, its heaviest app functions (inclusive) and its heaviest leaves.
  Profile a Release build made here (`make build-release`): Debug inflates the app's own
  frames. Whether Time Profiler attaches to a notarized build is untried; `sample` does (below).
- **`make -C apps/apple bench`** runs `DrakarTests/SessionStreamingBench`: a stand-in
  `claude` writes 60 replies, then streams 1,000 tokens at about 60 a second into a
  `SessionView` on screen, and the test prints the main thread's CPU per token
  (`BENCH streaming: …`). It builds Release with testability into `.build/bench`, so it never
  rewrites a Release app that is running, and it is skipped unless `DRAKAR_BENCH` is set.
  Run-to-run noise is about ±1 ms a token: run it three times before believing a small
  change. Its idle control (the test host doing nothing for 12 s) costs 7–16% of a core by
  itself, inside the streaming figure too. With the Mac loaded (agents building, the live
  Drakar busy) the idle control swung from 1.5 to 3.8 s across runs on 2026-11-30, and even
  `deck neverShown` moved tenfold: read no figure from a run whose idle control is that high.
- **To see where the bench's time goes**, profile its test host while it streams:
  `scripts/profile.py --pid <pid> --seconds 12 --keep`, about 15 s after the process under
  `.build/bench/Build/Products/Release/Drakar.app` appears. `--keep` leaves the trace for
  `xcrun xctrace export`.
- **The running app, even notarized, can be sampled in place**: `sample <pid> 5` attaches
  without a relaunch, and `log show --signpost --predicate 'subsystem == "io.mgcrea.Drakar"'`
  gives the tab-switch and history-load intervals the person's own clicks took (the log keeps
  them about an hour). On 2026-11-30, 1.7.0 with ten windows and four agents working: the main
  thread was busy in 98% of samples, and a tab switch took 430 to 760 ms, nearly all of it
  waiting for the main thread before the deck even ran.
- **Measure the main thread's own CPU, not the process's.** `top` showed the whole app at
  40–60% while the main thread was pegged. `ps -M -p <pid>` lists threads, the main one first;
  the change in its STIME + UTIME over 10 s is its share of a core (99% on 2026-11-30, 16:35).
  `sample` alone cannot tell idle from busy here: every sample of a saturated main thread is
  in work, and an idle one waits in `mach_msg2_trap`.
  Nor is "not in `mach_msg2_trap`" a busy share: on 2026-12-14 (1.20.0, load average 17) a
  `sample` had the main thread outside it in 99% of samples while `ps -M` gave it about half
  a core, then and again later at load 7 (4.7 s of CPU in 10.1 s). Take the share from
  `ps -M` over a wall time you measured, and use the sample only for where that time goes.
- **`sample` says nothing about pixels.** It sees Drakar's threads; compositing, glass and a
  large or fast display are paid in WindowServer. Its CPU (`ps -o time= -p <pid>`) covers
  every app on screen: 36–57% of a core on that loaded Mac whatever the bench drew, so it
  attributes nothing to Drakar unless the same workload is compared on a quiet Mac. In that
  sample, drawing inside the process (CoreText, CGContext, backing stores) was 1–2% of the
  main thread and glass 0.4%. Whether a 6K display at 95 Hz costs more is still unmeasured.
- **`make -C apps/apple bench-window`** runs `DrakarTests/ProjectWindowBench`: 1, 4 and 8
  project windows as tabs of one group, small (1100×700) and large (2600×1500), each with its
  sidebar (4 sessions live elsewhere, 40 ended), tab strip, session pane and Next Session
  Needing You. It prints the main thread's and WindowServer's share of a core quiet, with the
  live sessions each writing 5 transcript lines a second, and with one session streaming too.
  About 14 minutes with the build. Not `ContentView`: no inspector, no terminal, git panes
  folded. First run, 2026-12-14, load 8–15: others writing 3–7% from one window to eight;
  streaming 18–26% with no trend by size or count (large against small: 25.8/17.9 with one
  window, 19.6/19.1 with four, 21.5/23.4 with eight). So at that scale neither the number of
  windows nor their size shows, within the noise. It does not reproduce the live app, where
  the same day's sample had `AnyProjectAttention.follow()` at 23% of the main thread's
  samples (inclusive, mostly `Project.groups` regrouping and `listed`'s sort): each window
  has its own follower walking every window, and regrouping grows with the transcripts under
  a folder, far more in real folders than the bench's 44. Unproven either way; raise the
  seed before concluding. If the walk is shared one day, share each project's rows, not the
  answer: `attentionRing` starts after each window's own shown tab and keeps a session's
  first occurrence, and Elsewhere's order depends on urgency and activity.
- **The live app under real agents is not a benchmark.** Its load is whatever the agents are
  doing: the same build measured 47% busy with several streaming and 1.5% with one.
- **Replaying a long log**: `ReattachTests/aLongLogReplaysQuickly` takes a 50,000-line host
  log back and prints `BENCH replay: …`, its time, the longest hold the replay measured and
  the longest gap a 10 ms ticker saw on the main actor. Trust the ticker's figure over the
  replay's own. Run it in Release with the bench's `-derivedDataPath .build/bench` and
  `-only-testing:'DrakarTests/ReattachTests/aLongLogReplaysQuickly()'`. On 2026-12-09:
  1.77–2.31 s with `JSONDecoder`, 0.80 s with `JSONParser`, ticker 23 ms both ways.
- **Drawing a streaming reply's Markdown**: `MarkdownTextTests/streamingUpdateCost` takes the
  bench's reply 3 tokens at a time and prints each step's cost per update (`BENCH markdown:
  …`); run it like the replay one. Far steadier than the streaming bench for this path: on
  2026-12-10 an interleaved A/B of `make bench` (4 runs each way, load 6–9) read 3.4–5.0 ms a
  token for both builds, bimodal, and could not see the 0.3 ms this one measured.
- **What `TranscriptView.body` works out from the whole transcript** (rows grouped under their
  calls, the rail's turns, the day dividers) on every update it draws:
  `DRAKAR_BENCH=1 swift test -c release --filter TranscriptTimelineTests/bodyDerivationCost`
  in DrakarKit, on 5,000 rows, prints `BENCH body: …`.
- **The SwiftUI Instruments template's timings are wrong.** It records a backtrace on every
  observation `willSet`, so its own symbolication (`dyld findClosestDefinedSymbol`) shows up
  as the app's cost: one run blamed 17% of the main thread on `AgentSession.transcript.modify`
  that Time Profiler did not see. Use it for counts. Attached to a running app, most updates
  are "created before tracing started", and its updates table exported 4 GB for 30 s.

## Rules that keep a token from redrawing the app

- **Outside the transcript view, read `session.status`, never `session.transcript`.** A view
  body that reads any `session.transcript.X` observes the whole transcript, which changes on
  every token: before `Transcript.Status` existed, a token in any session redrew every
  window's sidebar, Home, attention and keep-awake, and every token of a session rebuilt its
  composer. `Status` carries what rows, counts, the pane's panels, pills, footer and inspector
  read; add a field there rather than reading the transcript.
- **A closure called in a body observes what it reads.** The composer's Review button asked
  `workFiles()`, a closure reading the session's footprint, so it read `session.transcript`
  and was drawn again on every token, walking every entry each time: the app function heaviest
  on the main thread in the bench profile (3%, 2026-12-10). It now reads a count kept by
  `status.editCount`. The same profile led to `Project.midTurnForkPrompt`, which the session
  view asks for its Fork control and which looked for the first prompt in the transcript just
  while a turn runs; it reads `status.firstPromptMessageID` now. Grep what a body calls, and
  the closures it hands down, for `transcript` before trusting them. Another session's counts
  too: `Project.state(of:)` switched on its reviewer's `transcript.turnEnd`, and the reviewed
  session's pane (its review cards sit in the composer's inset) and its Review button, which
  asks it some forty times a pass through `reviewRefusal`, redrew on every line each reviewer
  wrote, its tab shown or not. It reads `status.turnEnd` now (1633760a, 2026-12-14, not
  measured).
- **The transcript view draws `session.displayedTranscript`**, which takes growing text at
  most every 50 ms (20 a second, the person's choice); a new entry, a queued prompt or a change
  of `status` is drawn at once. Actions (rewind, fork) read `transcript`, the source of truth.
- **`Transcript.status` runs after every event, so it must stay O(1).** Anything that walks
  the entries makes a long replay quadratic: a first-prompt scan took
  `ReattachTests.aLongLogReplaysQuickly` (50,000 lines, about 3 s) past its 120 s limit,
  hence `firstPromptIndex`.
- **A second reference to the transcript makes the next in-place change copy every entry.**
  Publishing `displayedTranscript` on every new entry made the same replay take 105 s; while
  a log replays it is published on the 50 ms beat only. For the same reason `transcript`'s
  `didSet` never reads `oldValue`.
- **`@Observable` does not notify when an `Equatable` property is assigned an equal value**
  (the macro's `shouldNotifyObservers`, in Swift 6.2 and later, and in 1.2.0's CI build with
  Xcode 26.6: `nm` shows the helpers). Reassigning an unchanged `Equatable` value is not a
  redraw; a non-`Equatable` one, or a mutation through `_modify`, always is.
- **Nothing O(n) in a `ForEach` row.** Home read a computed `stats` that walked every
  transcript folder once per row: 13 rows × 42 ms a redraw. Compute once above the list and
  let the rows read the result.
- **Home's counts are worked out outside its body.** `HomeCounts` computes the projects'
  stats, the suggested folders and the missing folders once per change of
  `SessionMonitor.folders`, `liveSessions` or the project list, only while a home is on
  screen, for every window at once. Measured on 122 folders and 35 projects (Debug): 3 ms for
  the stats, 2 ms for the suggestions, which the body used to run four times a redraw. Home's
  rows had a context gauge for each project's newest session, read through
  `summary(forFile:)`, so every row observed `byFile` and was drawn again on every line any
  agent wrote; it was dropped (2026-12-05) rather than fed per folder.

- **Observe per folder, never all transcripts.** `SessionMonitor.byFile` changes on every
  line any agent on the Mac writes. A body reading it (through `summaries(under:)`, or the
  Edit menu's Mention item) was redrawn, and every window regrouped all ~1,100 transcripts,
  on each of those writes. `summaries(under:)` and `generation(under:)` read one folder's
  `FolderSummaries`, kept up to date as summaries change.
- **Menu commands are the app's graph.** A command view redrawing updates every window's
  root and rebuilds its toolbar (`ToolbarBridge.makeStorage`). A command reading state that
  streams goes in a view of its own, as `AnswerCommands` does, and reads one folder at most.
- **Not in a body what only needs writing.** `Project.stored` is worked out by
  `StoredProjectTracker`, away from SwiftUI's updates and at most every 250 ms.
- **A hidden tab is not free.** A SwiftUI view streaming in a window tab not shown cost 21%
  of a core against 26% shown (a throwaway two-tab app, 2026-11-30): AppKit skips its drawing,
  not its updates and layout. Drakar's project tabs are windows, so every agent streaming in
  a background tab cost nearly what the shown one did, and four pegged the main thread at
  99% of a core. `AgentSession` draws nothing while its pane is out of sight
  (`setComposerOnScreen`, from the deck's selection and the window's occlusion) and catches
  up when shown.
- **Accessibility costs once anything has read the app.** A throwaway SwiftUI app redrawing
  60 times a second spent about 2.5% of its main thread's busy time on accessibility before
  any accessibility client read it, and about 7% once one read it, still so 45 s later. In the
  live sample it was about 6%. Cupertino, window managers and assistive apps all count as
  clients. Drakar cannot turn it off without breaking them; fewer updates is the lever.

- **An `await` is not a yield.** Awaiting a task that has already finished returns without
  suspending, so a loop that restarts its slice clock after awaiting the next parsed batch
  never lets the main actor go once parsing outruns taking. The replay did exactly that when
  `JSONParser` made every batch ready ahead: one 180 ms hold for 50,000 lines, longer for
  longer logs, while its own measure read 5 ms. Only a `Task.yield()` restarts the clock, or an
  await that did suspend: the replay tells one by its wait (a finished task's value takes
  microseconds), since counting a wait for parsing as a hold made it yield at once after one.
- **`JSONValue.parse` is a direct parser, `JSONParser`.** `JSONDecoder` reached a
  `JSONValue` by trying each case and throwing away the `DecodingError` of each miss: about
  300 µs for a 2 KB assistant line against 18 µs. It matches `JSONDecoder` on all 78,649 lines
  of a real `~/.claude/projects` folder (`DRAKAR_JSON_CORPUS=<folder> swift test --filter
  JSONParserTests`), Foundation's leniencies included: trailing commas, and the first of
  repeated keys wins. Its nesting limit is 128, since each level recurses on a
  cooperative-pool thread's small stack.

- **Whole-transcript work in `TranscriptView.body` runs 20 times a second while a reply
  streams**, so its cost per row is paid by long sessions on every token batch. At 5,000 rows
  on 2026-12-10 it was 3.3 ms an update, 7% of a core: `Calendar.isDate(_:inSameDayAs:)` at
  about a microsecond a prompt, twice (`SameDay` now asks once per day met), and `grouped()`
  copying every entry (it now hands back `entries` itself when nothing ran under a call).
  After: about 0.6–0.8 ms, nearly all of it the rail's row-to-turn index. `Entry.headline`
  reads no further than the first line with text, since a prompt can be a pasted log.

- **A text view is measured at widths it is never drawn at.** On each update SwiftUI asked every
  `MarkdownText` its size twice over, unconstrained, at zero and at the column width (840 in the
  bench). Measured in the view's one container, each change of width laid the whole text out
  again, about 4.5 ms a pass for a 5 KB reply: `LinkText.measureSize` was 32–41% of the main
  thread while streaming (2026-12-10). The coordinator now measures none and zero in layouts of
  their own on the same storage, each kept at its width, and keeps each size until the text
  changes: 0.5%. A probe also found `ensureLayout(for:)` costs milliseconds on long text even
  laid out already, so a cached size skips it.

## What was tried and did not help

- **The composer's `safeAreaInset`.** In the bench profile, sizing the inset makes the
  transcript's `LazyVStack` measure estimates across every entry on each update (about 13% of
  the main thread, and O(entries)). Three rewrites changed nothing measurable (8.7 ms a token
  each): `.frame(minHeight: 0, maxHeight: .infinity)` on the transcript; the bar in a `ZStack`
  over it with `safeAreaPadding` (still `InsetViewLayout`); the same with
  `contentMargins(.bottom, …, for: .scrollContent)`. The lazy stack measures on each layout
  pass whatever wraps it: the lever was fewer passes, which `displayedTranscript` gives.
- **Batching `transcriptChanged()` in a replay.** Measured before building it, on 2026-12-10
  (e1924c4, Release, `aLongLogReplaysQuickly`): skipping it entirely while replaying took the
  main actor's time in `take()` from 178 to 111 ms for 50,000 lines, about 1.3 µs an event,
  and the replay from 0.83–0.88 to 0.77–0.80 s. A batch can save no more than that, and would
  let anything reading `session.status` mid-batch read it stale (`receive()` reads
  `status.isRunning` between events), so it was left alone. Live it is 1.3 µs a token against
  milliseconds of drawing. The replay's wall time is mostly off the main actor (0.18 of
  0.8 s): parsing, or `hosted.replay()` fetching the records, not yet told apart.

- **Read from the code on 2026-12-14 and left alone**, each for its reason:
  `HomeView.resort()` on every search keystroke never reads the query, but re-sorts some 35
  projects on purpose, at a moment the list changes anyway. A replay's 50 ms display
  snapshots (`transcriptChanged`) are what draws a long replay as it loads: about 16 copies of
  the entries per 50,000 lines. `Transcript.apply(.itemDelta)`'s `text + more` copies the
  reply's text, but the displayed transcript shares that string after each 50 ms beat, so an
  in-place append would still copy about every third chunk. `armIdleCompaction()` per line
  reads two defaults, 1–2 µs.

## Off the main thread, and around the edges

None of this shows in `make bench`, which measures one session streaming on screen. It was
read from the code on 2026-12-14 by a review, with counts taken on one Mac; no CPU figure
was measured.

- **Summarizing a transcript reads what it gained, not the file.** Each FSEvents batch has
  `SessionMonitor` summarize the changed transcripts again, off the main thread.
  `SessionIndex.lastValue` searches backwards for a title or the last prompt and runs to the
  start of the file when the key is absent, once per key. On that Mac 167 transcripts over
  1 MB were written in a week and 11 had an `ai-title` line, the largest 84 MB: the usual
  case was two full reads per 0.3 s batch per streaming session. `SessionIndex.endings`
  (54ece985) keeps per path how far the last read went and what it found, and searches past
  that point only. It trusts a file whose 256 bytes before that point are unchanged; a file
  cut short or written anew is read whole. A value read from a transcript's start
  (`firstValue`, `firstPrompt`) stops early and needs none of this.
- **Not done, largest first.** The git panes (`ChangesPane`, `HistoryPane`, `BranchesPane`,
  `ChangesTabView`) poll in every project window, hidden tabs and covered windows included:
  about 130 `git` processes a minute per window with every pane open, about 32 with all
  folded. Window visibility belongs in each `RefreshID`, read as `ComposerOnScreen` reads it.
  `AttentionDefaults` bumps `revision` on any `UserDefaults` write in any suite, and
  `StoredProjectTracker` writes on every tab switch (decoding and encoding the whole of
  `drakar.projectSessions` on main), so each switch redraws every window root and accent view
  250 ms later; AppKit's frame autosave does the same on a resize. A second thing redraws
  them on the same writes, found on 2026-12-15: `@AppStorage` whose key contains a dot, as all
  of Drakar's do (`drakar.…`). In a probe of its own, writing an unrelated key ran the body of
  a view reading a dotted key and left one reading a plain key alone. In the app
  `_logChanges()` named `_editorLeads` (`ContentView`) and `_picks` (`SessionListView`), which
  nobody had written. Bumping `revision` only for a value that changed was tried: those views
  still redrew, so it takes both. Not tried: both at once, or what either saves on a tab
  switch. Until then, don't write the defaults at each letter or drag step. The Teams pane's
  name did: with six nearly empty project windows, in Debug, each letter kept the main run loop
  busy 222 ms (median of 10; 211–244). Saved once the typing pauses (`TeamStore.unsavedName`)
  it is 5.5 ms, then 270 ms once for the save. That is main-thread time after a letter, not
  the time to the letter on screen, which was not measured. `FolderWatcher` handles each
  FSEvents batch path by path on the main thread, and a build writes thousands of paths a
  batch into a watched folder. The provider scan in `SessionMonitor` runs every 15 s whether
  or not the app is active, where `Fleet` skips its tick while it is not.

## Where it stands

`make bench` per token: 9.46 ms on e59b6cb; 7.5–8.7 ms after 9d9c95b (only `LiveTranscript`
reads the transcript in the session pane); 5.2–5.5 ms after 06ebcc8 (20 updates a second).
On 2026-12-09 (690e6a5, the Mac loaded: idle control 1.5–3.3 s, so a rough figure) it read
3.84 ms streaming, deck shown 5.65, hidden 2.30, never shown 2.61.
What is left of each update, from the bench profile, largest first:

- SwiftUI laying the transcript out again, the lazy stack's estimates across every entry
  included: long sessions cost more per update.
- `MarkdownView` parsing the whole streaming message again (`MarkdownBlock.parse` in its
  body): 103 µs an update at 5 KB, about 35 µs a token, left as it is. Styling every block
  again was the larger cost, 705–784 µs, and the storage diff's compare 219 µs: `MarkdownText`
  now keeps the blocks it rendered and restyles only those that changed (39–46 µs), and tells
  the diff where the unchanged text ends (44 µs).
- `TextSelection.Configuration.textLayoutManager` in layout, about 4%.
- `WorkingIndicator`, stepped from a task since cf580029: as a `TimelineView(.periodic)` in
  the transcript it cost about 13 ms of main thread a tick, 11–13% of a core on a visible
  working session with no tokens, 3–4% after. Keep `TimelineView(.periodic)` out of the
  transcript.
- `LastPromptBar` reading `Entry.headline`, about 1%.
- Sidebar rows for sessions elsewhere each calling `OpenSessions.locate`, which walks every
  window's sessions, twice.

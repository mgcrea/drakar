# Main-thread performance

The person wants the fastest UI possible, and the main thread is where Drakar loses it:
every window, every session's stream and every file watcher end up there. This is how to
measure it, the rules that keep a streamed token from redrawing the app, and what was tried.
Unless dated separately, measurements are from this Mac (Xcode 27.2, Swift 6.4.2) in November 2026.

## Transcript canvas

`make bench-canvas` runs the hosted UI workload four times from one Release build
on the SSH host, in order: standard, per-row Metal, Core Graphics, then atlas. See the hosted benchmark
requirements below. Look for the Metal submission marker and check the document heights
and idle controls. One pass is exploratory. The navigation cases time warm tab changes
and row reveals, not continuous scrolling or frame presentation.

Run `make bench-jumps` to compare the original reveal path with direct navigation and
prepared row reuse in both atlas and Core Graphics. The burst measures row visibility
and main-thread CPU for 20 alternating jumps. Atlas also runs 20 paced jumps and reports
request-to-presentation latency from Metal, including retries. Both modes use the same
transaction-backed presentation. Each paced request must have one matching presentation.
Missing or duplicate IDs, extra submissions, unresolved drops and merged frames invalidate
the comparison. The retry totals show how many first attempts needed recovery.

On Eva on 2026-12-19, three separate atlas profile runs measured 100 paced
jumps each. The canvas now writes the top row directly into per-session scroll
memory. The paced test checks that memory against the visible rows and bottom
geometry after each jump. The SwiftUI fallback uses the same storage.

| Scroll storage | Tile to draw CPU total | Median tile to draw | Median presentation | p90 presentation |
| --- | ---: | ---: | ---: | ---: |
| Observable binding | 437 ms | 3.37 ms | 31.62 ms | 37.96 ms |
| Ignored binding experiment | 408 ms | 4.04 ms | 33.33 ms | 42.06 ms |
| Direct memory | 401 ms | 4.06 ms | 33.10 ms | 41.10 ms |

Direct memory avoids a cancellable save during teardown. Neither SessionView.body
nor ComposerView appeared in the 404 main-thread samples inside CanvasWait.
GraphHost.flushTransactions still appeared in 203. These runs were sequential,
without alternating controls. The lower CPU total came with worse median latency.
Repeat with interleaved controls before drawing a speed conclusion.

Run `python3 apps/apple/scripts/bench-remote.py --sizing --profile` from the
repository root to compare automatic AppKit fitting with taking the pane's
proposed size. Both use a fixed atlas. Six rounds alternate in ABBAAB order,
followed by a separate 100-jump profile of the proposed-size path only.

Eva, 2026-12-19, 900 × 785 pt at 2× and 60 Hz. Each arm presented 60 paced
jumps without retries. Medians in milliseconds except the last column.

| Sizing | Tile to draw | First draw | Presentation | p90 presentation |
| --- | ---: | ---: | ---: | ---: |
| Automatic | 4.07 | 7.15 | 36.58 | 43.14 |
| Pane proposal | 3.01 | 5.86 | 34.67 | 41.26 |

The separate profile had zero systemLayoutSizeFitting samples and 64 inclusive
GraphHost.flushTransactions samples out of 220 main-thread samples. The prior
direct-memory trace had 87 and 203 out of 404. These samples help explain the
timing change. Only the six uninstrumented rounds are a same-build comparison.

Run `make bench-presentation` to isolate surface placement. The hosted app runs three
rounds each with the atlas attached to the document and with it above the clip view.
Both paths use direct jumps. The fixed overlay follows the clip view's frame while
the glyph positions follow its bounds. The report separates request to first draw
from final submission to Metal presentation. A late burst callback is counted separately
only when its request predates all paced requests. Presentation measures the text layer.
Run `python3 apps/apple/scripts/test_bench_remote.py` to check the report parser.

Run `make bench-timing` to hold placement fixed and compare deferred display,
immediate text display followed by a Core Animation flush, and a window display
pass before the text display and flush. Both experimental paths require a visible
window and a gap of over 80 ms since the previous direct jump. A flush can commit
unrelated layer changes, so these paths are limited to the benchmark. Timing and
placement reports pool individual samples per mode only when every round passes.
On Eva’s M2, the December 19 run measured 39.14, 35.34 and 39.00 ms median text
presentation respectively over 40 jumps each. A separate deferred run measured
35.34 ms. The difference is too small to justify forcing a transaction commit.

Run `make bench-indicator` to compare the hosted working row with the native atlas
row. Three rounds per mode alternate between the two ends of the same transcript.
The runner checks for a native indicator submission only in the native rounds.
Indicator updates use a separate surface up to 240 × 28 points sharing the viewport’s
glyph cache. Its submissions are independent of viewport drawables and are excluded
from the extra viewport submission count. GPU fallback still invalidates the run.
Use `python3 apps/apple/scripts/bench-remote.py --indicator --profile` to append
one independent native Instruments round.

Only atlas mode uses the native row. It shares the provider frame lists, verbs and
typewriter steps with WorkingIndicator. The Antigravity sparkle masks a gradient
layer because the coverage shader uses one tint per glyph. The animation stops when
the row leaves the viewport, detaches, hides or its window loses visibility.

Run `make bench-predraw` to compare rebuilding the hosted working indicator with reusing its
fixed-height host. The canvas keeps one detached host for up to 350 ms to cover quick
returns. It clears the cache on turn end, agent change or teardown. Both variants keep
the scroll anchor and detach offscreen text rows.

The tile log measures row preparation and mounting (including recycling), geometry
and overlay placement, then the synchronous visibility callback. Total spans the request
through that callback. Wait spans the end of tiling to the first drawable acquisition
attempt. It includes other main-thread work and scheduling. Compute that interval per
request before taking the median. On Eva’s M2, the December 19 comparison measured
8.61 vs 7.82 ms to first draw across 60 jumps per mode. Total main-thread CPU for
three bursts of 20 jumps fell from 161 to 136 ms. Presentation remained around 36 ms.

Run `make profile-jumps` to attach Instruments Time Profiler and Points of Interest
to the hosted Release test process on BENCH_HOST. It records 100 paced jumps, alternating
top and bottom. It requires a visible desktop, permission to attach and enough storage for
the trace. The report and downloaded trace share a basename under `apps/apple/.build`.
The original trace remains in the printed temporary directory on the host. Reanalyze
with `python3 apps/apple/scripts/profile.py --jump-trace PATH.trace`.

CanvasWait starts after tiling and the visibility callback and ends on entry to
`AtlasSurface.updateLayer`. Compare thread CPU with wall time for utilization.
Time Profiler weights include whole samples that can cross short interval boundaries.
Inclusive stack weights overlap. Use unprofiled runs to compare presentation latency.

On Eva’s M2 on December 19, 100 jumps took 524.32 ms in these intervals, including
523.74 ms of main-thread CPU. Median top and bottom intervals were 2.96 and 5.79 ms.
Of 526 main-thread samples, 322 contained GraphHost.flushTransactions and 145
contained NSHostingView.layout. Of the latter, 131 were on jumps to the bottom.
The stacks do not uniquely identify the responsible hosting view.

Run `python3 apps/apple/scripts/bench-remote.py --eager` for eight balanced
rounds of deferred and synchronous text display in the same scroll transaction.
Both use the fixed atlas and stagger requests by 120–136 ms. Each paced frame
records whether its first draw actually ran inside displayIfNeeded. A skipped
or unexpected eager draw invalidates the run. Neither arm forces a CA flush.

On Eva on 2026-12-19, 80 verified jumps per arm, no retries. Median first draw
fell from 5.77 to 2.81 ms. Median presentation fell from 32.34 to 30.31 ms,
but p90 rose from 38.84 to 41.33 ms. The eager path won three of four median
pairs and two of four p90 pairs. Four callbacks from the preceding burst
arrived late in eager rounds and were excluded by request ID. Keep eager
display benchmark-only. Moving work into the jump handler did not reliably
improve tail latency. The benchmark measures paced reveals, not key repeat.

Run `python3 apps/apple/scripts/bench-remote.py --split` to commit after
tiling but wait for scheduling and present in the normal display pass. The
CanvasBench SPI is experimental. Only a visible, isolated direct jump can
stage a drawable. The same stagger and round order as eager apply. Each arm
requires the matching split marker and zero paced retries.

Eva, 2026-12-19, 80 paced jumps per arm. Median request to presentation
was 33.22 ms deferred and 32.70 ms split. P90 was 41.22 and 40.62 ms.
Split won three of four pairs on both metrics, with larger variation between
rounds than the pooled difference. Median submit work was 2.062 vs 1.929 ms
(encoding plus scheduling wait and present, excluding the gap between them).
The split draw timestamp marks early acquisition, not the display pass.
Keep this benchmark-only. Earlier encoding did not remove the CPU cost.

Run `python3 apps/apple/scripts/bench-remote.py --geometry` to test reuse of
immutable Metal instance buffers for direct jumps. Both arms draw each destination
once before measuring. A burst alone can coalesce those draws. The first attempt
without this warm-up missed the first of 20 requests in each cache round (76/80
hits) and failed validation. The measured comparison requires every candidate
frame to hit, every control frame to miss and no retries. It covers exact revisits
only. Labels, streaming changes and continuous scrolling bypass the cache.

Eva, 2026-12-19, display on, eight staggered rounds, 80 measured jumps per arm.
Median submission fell from 2.002 to 0.573 ms. Median request to presentation
was 30.95 vs 31.23 ms and p90 was 37.49 vs 36.79 ms. Submission includes waiting
for scheduling. Keep reuse off by default until mixed workloads justify the
memory cost (eight buffers, up to 4 MiB per renderer plus metadata).

Hosted runs check for a locked desktop before building and before each round,
and request idle display sleep prevention for the runner lifetime. A sleeping
or locked desktop can prevent the transcript from mounting. Discard such runs.

On the busy M5 Max (built-in 120 Hz maximum, 900 × 794 pt at 2×), a separate
geometry run bypassed the idle threshold. Samples before rounds were 74–83%
idle. Across 80 jumps per arm, median submission fell from 0.790 to 0.288 ms,
median presentation from 24.27 to 23.59 ms and p90 from 27.45 to 26.79 ms.
Treat this as exploratory. The machine, viewport and load differ from Eva.

Run `python3 apps/apple/scripts/bench-remote.py --reuse-rows` to exchange
prepared atlas content with mounted rows leaving the viewport. Every candidate
jump must exchange at least one row and controls must exchange none. On Eva
on 2026-12-19, eight rounds exchanged 800 rows across 80 candidate jumps
with 80 controls, without retries. Resolving colors before copying text on
exchange mattered. Always rebuilding on exchange increased mounting time
(1.954 to 2.128 ms). With the color check, mounting fell from 1.937 to
1.569 ms and total tiling from 2.729 to 2.453 ms, but layout rose from
0.524 to 0.722 ms. Presentation median moved from 32.39 to 32.26 ms and
p90 from 39.67 to 38.81 ms. Leave exchanges benchmark-only. Cache eviction
order can differ near the budget and VoiceOver focus needs manual validation.

Run `python3 apps/apple/scripts/bench-remote.py --dispatch` on a fixed-refresh
display. The benchmark sends synthetic arrow events synchronously to a test
responder in its own window, then calls reveal. It excludes hardware input,
the OS event queue and production shortcut routing. Each of eight rounds targets
20 offsets twice, reversing direction at each offset. The previous presentation
anchors the next request. The report bins actual request times into eighths
of a nominal refresh period. It rejects missing pooled bins and presentations
more than an eighth of a period off the grid. A variable display running at a
divisor of its maximum rate can still pass this check.

Eva, 60 Hz, 2026-12-19, 160 paced jumps per arm, no retries. Median window
dispatch to responder was 0.200 ms in both arms. With cached geometry, median
request to submission fell from 8.391 to 7.014 ms, median presentation from
33.59 to 32.56 ms and p90 from 41.22 to 40.34 ms. In the middle two bins
(37.5–62.5% through a refresh), 16/42 control and 25/43 cached jumps landed
by the second refresh. Across all bins 1/160 control and 6/160 cached jumps
needed four refreshes. These are exploratory counts. The sweep does not
establish a reliable deadline or a benefit from delaying input.

### Sustained transcript scrolling

Run `python3 apps/apple/scripts/bench-remote.py --scroll` on the default SSH
host Eva with an awake, unlocked desktop. Set `DRAKAR_BENCH_AUDIO_SOURCE`
to a local swift-audio-models checkout containing the pinned revision if
the host cannot fetch it. One Release build runs SwiftUI and atlas four
times each in ABBA BAAB order. Each trial hosts two tabs with 60 generated
Markdown replies apiece, waits for ingestion, reveals the middle reply and
warms the route. The visible clip moves 12 points per display-link callback,
120 times up and 120 down. This measures warm programmatic scrolling.
Row styling and density can differ, so equal distance need not expose the
same number of replies.

A long tick exceeds 1.5 nominal refresh periods. Compare elapsed time with
240 / Hz to check cadence. Callback intervals measure main-thread pacing.
Only atlas has drawable presentation counters, including retries and
excluding the indicator. Standard's zero counters mean unavailable.
Process CPU excludes WindowServer and GPU time. Peak RSS includes both
tabs and setup. Do not infer input latency or 120 Hz behavior from 60 Hz
runs.

Eva, M2, macOS 27.2.1, Swift 6.4.4, 60 Hz, 900 × 760 points at 2×,
2026-12-19 UTC (working source digest `64e0ddf62e3e`). Median main CPU
per sweep was 1914 ms for SwiftUI and 880 ms for atlas. Median process
CPU per second was 461 and 277 ms respectively. Across 960 intervals each,
SwiftUI had 62 over 25 ms and atlas had zero. Each atlas round presented
239 of 240 submissions. The position of that single drop is unknown.
Fallbacks were logged outside the measured surface window. Investigate
those separately before drawing conclusions about cold starts.

### Retained text strips

Set `DRAKAR_CANVAS=retained` for the same simple histories as atlas. Run
`python3 apps/apple/scripts/bench-remote.py --retained` on a reserved Eva with
the display awake. Core Text draws 256 pt bands on the main thread into
document-space layers. The cache targets 8 MiB per scroll view. Active strips
can exceed it. When a strip within 64 pt is missing, draw up to 320 pt beyond
the viewport within mounted rows. Failed bitmap allocation switches that view
back to the atlas path. The working indicator remains independent.

Eva M2, 60 Hz, 900 × 760 pt at 2×, December 20 2026 13:06 UTC, working sources
`1d2154dda439`. Four interleaved rounds per mode. Medians across rounds.

| Metric | Atlas | Retained |
| --- | ---: | ---: |
| Main CPU per warm sweep (ms) | 649.5 | 594.6 |
| Process CPU per warm sweep (ms) | 878.0 | 645.5 |
| Process peak RSS at sweep end (MiB) | 248.5 | 282.1 |
| Main CPU per streaming token (ms) | 4.06 | 4.87 |
| Tab switch median (ms) | 22.4 | 22.25 |
| Jump preparation median (ms) | 0.95 | 1.80 |
| Synchronous move after 400 ms idle (ms) | 1.00 | 1.23 |

Each retained sweep reattached 30 cached strips, held 704,064 image bytes at
the end and drew zero new strips across 240 moves. Both modes had zero long
ticks. This is a warmed 2,880 pt route through synthetic content. RSS includes
earlier work in the process. The initial 48 MiB prototype peaked at 352.6 MiB
and also used a different preload policy. The comparison cannot isolate budget
effects. The 20 jumps use deterministic separated targets. Navigation and idle
timings stop at view updates, before confirmed presentation. Retained layers
provide no drawable timestamps. Zero submissions cannot establish zero drops.
The hybrid experiment below tests a live atlas tail. Cold jumps through
unique text still need separate measurement because warm strips bypass rasterization.

### Hybrid history and live reply

Run `python3 apps/apple/scripts/bench-remote.py --producer` under the same
Eva lock and desktop conditions described below. The benchmark interleaves
six combinations and repeats them in reverse order. Each streams 1,000 tokens
after 60 history replies. Fixed and multi use absolute 10 ms deadlines after
one or six prompts respectively. Shell sleeps after each token. Keep the
timeline enabled for multi.

Eva M2, 2026-12-21, working sources `4145ea096fa5`, two trials per cell.
Each pair gives standard / hybrid medians.

| Producer | Writer marker (s) | Full displayed model (s) | Main thread (ms/token) |
| --- | --- | --- | --- |
| Fixed | 10.039 / 10.033 | 10.054 / 10.055 | 3.829 / 2.567 |
| Multi | 10.041 / 10.029 | 10.070 / 10.069 | 3.806 / 2.831 |
| Shell | 19.094 / 20.383 | 19.122 / 20.403 | 5.402 / 3.995 |

Both clocks start at the stream signal. The final sleep can put the writer
marker after the first poll that sees the exact reply in displayedTranscript.
Neither clock measures pixel presentation. The shell gap is already present
at the writer marker. This does not isolate scheduling or backpressure.
All 33 logged atlas fallbacks hit the working indicator retry limit. The
parser rejects transcript or unknown atlas fallbacks. Each hybrid trial
reported two dropped live updates. Treat these as preliminary app-level
measurements, including indicator work.

### Hybrid and Metal viewport streaming

Use `--viewport` in place of `--producer` under the same lock. This substitutes
Metal viewport (atlas) for standard in the mirrored schedule. The counters cover
the whole viewport for atlas and only the live row for hybrid. Neither measures
the time to present the final token.

Eva M2, 2026-12-21, working sources `b5f2d2eddc9b`, two trials per cell.
Pairs give hybrid / viewport medians.

| Producer | Main thread (ms/token) | Full displayed model (s) |
| --- | --- | --- |
| Fixed | 2.742 / 2.693 | 10.063 / 10.042 |
| Multi | 2.781 / 2.825 | 10.064 / 10.073 |
| Shell | 4.003 / 3.990 | 20.417 / 20.383 |

Each trial dropped two drawables out of 151–154 submissions for fixed or
multi and 318–322 for shell. Only indicators logged atlas fallbacks (33 hybrid,
33 viewport). This run predates the viewport counter identity check. CPU
differences were below 2% and changed direction across workloads. Compare
cold jumps and scroll behavior separately before changing the default.

### First visits, repeated jumps and scrolling

Run `--history` under the same Eva lock. Eight balanced rounds use 240
numbered Markdown replies. After warming the central scroll route, visit 20
separated rows away from the midpoint and replay the sequence. These are first
visits within a warmed application. The synchronous timer stops after the row
reports visibility and the window processes pending display work. It excludes
any remaining wait for screen presentation.

Eva M2 on 2026-12-21, 900 × 760 pt at 2× and 60 Hz. Each jump cell gives
median / p90 across 80 jumps. Scroll values are medians of four 240-tick
sweeps per renderer, each covering 2,880 pt in four seconds.

| Renderer | First visit ms | Replay ms | Scroll main / process CPU ms | Footprint before / after MiB | Lifetime peak RSS MiB |
| --- | --- | --- | --- | --- | --- |
| Hybrid | 5.033 / 9.809 | 4.598 / 4.858 | 635 / 687 | 231.9 / 231.9 | 327.3 |
| Metal viewport | 3.720 / 8.044 | 2.755 / 2.982 | 616 / 852 | 222.9 / 233.5 | 250.8 |

Neither renderer had a display-link interval over 25 ms. Hybrid reused strips
without drawing new ones on 226 of 240 ticks each run. Its layer presentations
are unmeasured. Metal viewport presented 956 of 960 drawables. The app GPU
counter stayed at zero and is unavailable. These footprint samples preceded
the drawable drain. Subsequent runs sample after draining. Unmeasured fallback
messages occurred before the scroll report and none during navigation.

Use `--history-gpu` separately to trace two Metal viewport runs. The two
median command-buffer GPU durations were 0.236 and 0.237 ms (p95 0.876 and
0.882 ms). Median frame-start to drawable presentation was 31.74 and 31.72 ms.
Both runs dropped only the first drawable. These traces exclude compositor
GPU cost and cannot establish comparative input-to-screen latency.

### Translating the Metal viewport

Run `--translated` under the Eva lock. This uses the history fixture and frame
tracing on both sides. Four rounds per variant alternate in balanced order.
One immutable instance buffer can move by whole device pixels if every row
still matches and each baseline rounds to the same translated position.
The benchmark rejects zero reuse in the candidate or any reuse in the control.
The runtime picker leaves this experiment disabled.

Eva M2 at 60 Hz, 2026-12-21. The candidate reused 187/240 buffers each sweep.
Across 960 submissions per variant, median geometry time fell from 0.2054 to
0.0236 ms. Median presentation time went from 31.80 to 31.91 ms and both
variants dropped four drawables. Median main-thread CPU per four-second sweep
fell from 603 to 582 ms and process CPU from 830 to 794 ms. Median lifetime
peak RSS rose from 250.7 to 253.1 MiB. The small CPU differences need wider
testing. These data show no presentation improvement.

### Standard and experimental transcript comparison

Reserve the remote host with `ssh eva 'mkdir /tmp/renderkit-eva.lock'` before
starting. If acquisition succeeds, release it with `ssh eva 'rmdir /tmp/renderkit-eva.lock'`
on exit. Run `python3 apps/apple/scripts/bench-remote.py --parity` with the
same audio source and desktop requirements as `--scroll`. It alternates standard
and hybrid in ABBA BAAB order in one Release build, using the same scripted
stream, warm sweep, tab switches and jump targets. The summary checks the
workload counts and reports the median of each round statistic. A jump ends
when the target is registered visible and displayIfNeeded returns. Visibility
thresholds differ between renderers. This is not a presentation timestamp.

The stand-in sends one prompt and 60 Markdown replies. This exercises the
single-turn view, without the timeline rail or pointer interactions. The two
views can wrap differently within the same clip. Peak RSS is the process
high-water mark through the sample, including setup and any earlier test.
Only the hybrid streaming path has live drawable counts in this comparison.

Eva M2, December 21 2026 09:20 UTC, working sources `a003bacb056b`,
900 × 760 pt clip at 2× and 60 Hz. Four rounds per renderer.

| Median per round unless noted | Standard | Hybrid |
| --- | ---: | ---: |
| Warm sweep process CPU (ms) | 1957.2 | 678.9 |
| Warm sweep main CPU (ms) | 1901.3 | 622.8 |
| Long ticks across 960 intervals | 67 | 0 |
| Main CPU per streaming token (ms) | 5.46 | 4.20 |
| Elapsed per 1,000-token stream (s) | 19.8 | 21.25 |
| Tab switch median (ms) | 41.35 | 22.95 |
| Jump preparation median (ms) | 61.55 | 1.70 |
| Jump preparation p90 (ms) | 72.10 | 2.80 |
| Process-lifetime peak RSS (MiB) | 277.4 | 283.3 |

Hybrid presented 1,267 of 1,275 live submissions. The standard document
was about 7,917 pt tall versus 5,779 pt for hybrid. The jump tests target
the same replies but cover different distances. Both streams use a paced
stand-in. Lower main-thread CPU did not translate to a shorter elapsed
stream. Measure producer pacing separately before attributing the difference
to the renderer.

Set `DRAKAR_CANVAS=hybrid` to keep retained history and draw the final text
entry of a running turn through the atlas. This is a heuristic because text
entries have no individual completion flag. The overlay leaves the hierarchy
when that row scrolls away. On turn end or a new entry the old text becomes
eligible for strips. The current message still gets full Markdown layout.

Run `python3 apps/apple/scripts/bench-remote.py --hybrid` on a reserved host.
The 12 rounds rotate atlas, retained and hybrid four times each. The streaming
test requires at least two presented live frames and accounts for every submission
after a bounded drain. The warm history sweep requires no live submissions and
checks strip reuse. These are separate workloads. Neither validates presentation
latency while a user scrolls across the growing reply. The headless viewport
tests exercise moving off the active row and back during updates.

Eva M2 at 60 Hz, 900 × 760 pt at 2×, December 20 2026 13:52 UTC,
working sources `4f4d0d67d112`. Medians of four rounds per renderer.

| Metric | Atlas | Retained | Hybrid |
| --- | ---: | ---: | ---: |
| Process CPU per warm sweep (ms) | 867.6 | 670.9 | 664.0 |
| Main CPU per warm sweep (ms) | 642.4 | 615.4 | 609.5 |
| Main CPU per streaming token (ms) | 4.07 | 4.89 | 4.045 |
| Peak RSS (MiB) | 250.8 | 283.0 | 283.0 |
| Jump preparation median (ms) | 1.1 | 1.7 | 1.8 |
| Tab switch median (ms) | 23.3 | 23.1 | 23.55 |
| Synchronous move after idle (ms) | 0.99 | 1.03 | 1.22 |

All three had zero long ticks. Every retained and hybrid sweep reattached
30 strips with zero new rasters. Hybrid presented 1,269 of 1,277 live
submissions, dropping two per round. The small streaming difference from atlas
is within run variation.

Run `--mixed` alone for four hybrid-only rounds. During streaming the driver
scrolls to the oldest entry and back in 30 steps each way. After settling,
the test requires text growth with no live submissions for 600 ms away,
then more text and presentations while following the bottom for 800 ms.

Eva M2 at 60 Hz, December 20 2026 14:10 UTC, sources `21287ae801ba`.
All four rounds passed. Each reattached 103 strips and showed 13–14 frames
during the return observation. Across full streams 1,155 of 1,174 submissions
presented. There were 45 fallback reports from surfaces without counters,
so these figures cannot describe every surface. Missing counters do not
establish that a fallback happened outside the timed interval. The separate warm sweeps
had zero new rasters. Avoid comparing mixed CPU per token with stationary
streaming because the measured work and visibility differ.

### First visible scroll response on Eva

Run `python3 apps/apple/scripts/bench-remote.py --schedule` with the display awake
and the host reserved. Replay with `--schedule-report <capture.txt>` instead.
The 2026-12-20 10:30 UTC run used four balanced repetitions per mode on
Eva (M2, 60 Hz), each moving 2,880 pt in 240 synthetic steps. Response starts
at the first movement callback and ends at the first visible presentation.
Steady samples exclude that presentation. All 3,840 steps were submitted.

| Mode | Tick 1 visible | Median response | Steady median | Median CPU per second |
| --- | ---: | ---: | ---: | ---: |
| atlas | 0/4 | 49.06 ms | 32.79 ms | 216.9 ms |
| firstFlush | 0/4 | 48.84 ms | 32.78 ms | 220.2 ms |
| leadIn | 0/4 | 49.30 ms | 32.78 ms | 222.3 ms |
| scrollFlush | 4/4 | 32.53 ms | 32.78 ms | 235.6 ms |

Only flushing every move recovered tick 1. It cost about 8.6% more CPU.
One baseline round accounted for all 238 steady samples two refreshes
past target, so the baseline p95 of 49.46 ms needs replication. The eight
stationary lead-in callbacks are outside response time. This capture predates
driver start and synchronous submission counters. Both flush modes combine
displayIfNeeded and transaction flush. Test just the first two moves and
separate the two calls before changing production scheduling. These timings
do not measure physical input latency or 120 Hz behavior.

The 12:21 UTC repeat replaces leadIn with twoFlush in `--schedule`.
The report reader accepts both orderings. At 60 Hz the baseline showed tick 1
in 0/4 runs (48.82 ms median), firstFlush in 1/4 (48.77 ms), twoFlush in 3/4
(32.18 ms), and scrollFlush in 4/4 (32.47 ms). Both twoFlush submissions
were synchronous in all four runs. One still dropped tick 1. Median CPU in
ms/s was 232.0, 217.2, 229.0 and 227.7 respectively. The previous CPU penalty
did not repeat. This time one scrollFlush round lagged by an additional
refresh throughout steady scrolling. Keep these schedules experimental.

### Separating display and transaction flush

Run `--boundary` under the Eva lock. Use `--schedule-report FILE` to replay.
Four balanced rounds per variant apply the indicated calls on ticks 1 and 2
only. Response runs from the first movement callback to the first drawable
presentation. The report separates ticks 3–5 and pools ticks 6–240 for steady
timing. It also checks which call submitted each drawable.

Eva M2 at 60 Hz, 2026-12-21, 60 history replies, 240 movements per round.

| Calls | Tick 1 presented first | Median response ms | Steady median / p95 ms | Drops / 960 |
| --- | ---: | ---: | ---: | ---: |
| Neither | 0/4 | 48.944 | 32.784 / 49.453 | 4 |
| Display only | 4/4 | 40.611 | 41.057 / 49.461 | 0 |
| Flush only | 2/4 | 40.457 | 32.778 / 32.796 | 2 |
| Display then flush | 4/4 | 32.251 | 32.778 / 32.797 | 0 |

All three interventions submitted synchronously on both ticks. With both
calls, display submitted all eight and flush submitted none. Display alone
had two rounds a refresh late throughout steady scrolling, so its pooled
median lies between two timing clusters. The combined approach saved about
one refresh at startup in this sample. Earlier twoFlush results varied.
Keep it benchmark-only pending real scroll-event tests. The synthetic driver
does not measure hardware input latency or the impact of flushing unrelated
window transactions.

### Metal viewport wheel startup

In Settings → Appearance, enable the experimental transcript, select Metal
viewport and turn on Accelerate scroll start. The switch defaults off.
Only the opt-in subclass overrides scrollWheel. It allows AppKit responsive
scrolling and requests display plus a transaction flush on the first two
vertical movements. Momentum does not restart the budget. Phase-less mice
start a new burst after 150 ms idle.

Run `--wheel` under the Eva lock. Each display callback sends a generated
pixel NSEvent directly to scrollWheel. The next callback checks the previous
12 pt movement. This bypasses window routing, hardware and trackpad momentum.
A first implementation sampled too early. Deferring the flush to the main
queue also failed validation (238/240 individual moves and ticks 2–3).
The final path runs immediately after tiling on a bounds change.

Eva M2 at 60 Hz, 2026-12-21, four balanced rounds per variant. Both modes
verified every movement. Median callback to first drawable presentation
was 48.911 ms by default and 32.316 ms enabled. The first tick presented
first in 1/4 and 4/4 rounds respectively. Drops were 3/960 and 0/960.
Steady medians from tick 6 were 32.793 and 32.790 ms. Check physical
trackpads, other windows and 120 Hz before considering default adoption.

### Wheel presentation and display synchronization

[Reserve Eva](#measuring), then run `python3 scripts/bench-remote.py --wheel-layer`
from `apps/apple`. Replay locally with
`python3 scripts/bench-remote.py --schedule-report <saved-report>`.

On 2026-12-21, Eva (M2, 60 Hz) ran four balanced passes per mode with accelerated
startup and 240 synthetic 12-point wheel events per pass. Latency measures callback
to reported drawable presentation for shown ticks 6–240. Drops and gaps include
startup. Gaps count consecutive presentations within each pass over 1.5 refresh
periods (25 ms here).

| Presentation | Display sync | Median ms | p95 ms | Drops | Long gaps |
|---|---|---:|---:|---:|---:|
| Transaction | On | 32.787 | 32.801 | 0/960 | 0/956 |
| Command buffer | On | 32.788 | 32.801 | 1/960 | 0/955 |
| Transaction | Off | 32.791 | 32.803 | 0/960 | 0/956 |
| Command buffer | Off | 9.262 | 22.040 | 57/960 | 212/899 |

Keep synchronized transaction presentation. Direct unsynchronized presentation
reduced reported latency but introduced frequent long gaps. These timestamps
cannot establish physical input-to-screen latency or tearing. Compare continuous
target offsets because unsynchronized frames can fall between refresh boundaries.
Only transaction modes record `scheduleMS` because direct submission skips the
blocking scheduling wait.

The follow-up `--wheel-pace` delays synthetic wheel delivery on the main queue
until 4 or 8 ms before the display target. It keeps the original callback as
time zero, including the delay. It does not schedule Metal submission directly.
Reject a replay if a step crosses the next tick or the round median lead
differs from its request by more than 1.5 ms.

On Eva on 2026-12-21 one 4 ms round achieved only 1.91 ms, invalidating the
full comparison. As exploratory data, all four 8 ms rounds achieved 6.92–6.94 ms
and together had 11 long gaps and 6 drops versus 213 gaps and 24 drops for
immediate unsynchronized submission. Median callback to presentation rose
from 9.74 to 32.81 ms. Synchronized transactions had no gaps or drops, but
their median shifted to 49.45 ms. Compare within runs and retain the default.

The `--wheel-time` probe delivers wheel events immediately and requests timed
command-buffer presentation at the display-link target or 4 ms earlier. It
checks request times against primary frame ticks. On Eva M2 at 60 Hz on
2026-12-21 (4 rounds per mode), both timed modes delivered all 960 frames
with two gaps over 25 ms each. Median reported presentation occurred 33.41
and 29.08 ms after the respective requests. Steady callback-to-presentation
medians were 49.46 and 41.10 ms compared with 32.79 ms for synchronized
transactions (zero drops or long gaps) and 9.80 ms for immediate unsynchronized
presentation (31 drops, 214 long gaps). Keep synchronized transactions.
These synthetic timings do not establish physical display latency.

The `--wheel-depth` probe sets and verifies the transcript layer drawable
limit with display sync enabled. Eva M2 at 60 Hz on 2026-12-21, four balanced
rounds per mode and 240 synthetic wheel events per round, produced these
callback-to-presentation medians for shown steady ticks. Acquisition includes
trace setup immediately before nextDrawable and covers all ticks.

| Presentation | Limit | Round medians (ms) | Acquisition p99 (ms) | First tick shown |
|---|---:|---|---:|---:|
| Transaction | 3 | 49.46, 32.79, 32.79, 49.46 | 0.109 | 4/4 |
| Transaction | 2 | 49.46, 32.79, 32.79, 32.79 | 1.088 | 0/4 |
| Direct | 3 | 49.46, 32.79, 49.45, 49.45 | 0.102 | 4/4 |
| Direct | 2 | 48.35, 49.45, 49.46, 49.46 | 16.583 | 0/4 |

All eight drops were tick 1. The two transaction limits tied in three
of four blocks. The pooled 41.04 ms median with three drawables falls
between two timing clusters. Retain the existing default. The limit
controls drawable availability and does not measure actual queue occupancy.

### Document-space Metal overscan

Overscan runs only in the benchmark. The Metal viewport picker still uses
a fixed overlay. Compare CPU within each balanced run. The two comparisons
below share a symmetric control, but its median CPU varied between runs.
Multiplying their percentage gains would overstate the precision of the result.

Run `--wheel-overscan` with the same Eva lock as the layer probe. Both arms
disable accelerated startup. The experimental arm attaches the atlas to the
document, with 64 extra points above and below. While the clip fits, scrolling
moves existing pixels. Layout and text changes still reach AtlasSurface.show.
Leaving the cached region redraws the whole expanded layer.

Eva M2 at 60 Hz on 2026-12-21, four 240-event sweeps per arm at 12 pt per
event, produced 160 Metal submissions versus 960 for the fixed overlay.
All 160 redraws presented, versus 956 control presentations. Median process
CPU per sweep fell from 739.6 to 613.3 ms and main-thread CPU from 547.8
to 535.7 ms. Neither arm had long display-link ticks. All 960 experimental
clip positions fit the view frame. The first redraw was tick 6 in every
sweep. Presentation timestamps cover redraws only. Verify edge pixels,
content freshness and visible response independently before adoption.

The follow-up `--wheel-directional` keeps the texture size fixed. On crossing
an edge, it places 112 pt ahead and 16 pt behind. On Eva M2 at 60 Hz
(2026-12-21, four 240-event sweeps per mode), symmetric and directional
overscan respectively submitted 160 and 96 frames, with zero drops or
long ticks. Median process CPU per sweep was 602.8 and 562.7 ms, main
thread CPU 526.3 and 499.5 ms. This route reverses once per sweep.

OverscanPixelTests compares offscreen 1x and 2x Metal crops with fresh
renders. It also assembles newly rendered edge strips with cached bytes
on the CPU to check seams. The benchmark still redraws the expanded
layer. The fixture explicitly selects AppleColorEmoji because the pinned
renderer refuses .AppleColorEmojiUI. This does not verify onscreen
compositor timing, streaming changes or the fallback renderer.

The `--wheel-edge` probe compares directional full draws with scissored
draws plus GPU copies, only for the immutable transcript sweep. After the
first draw each refill restores the overlap from a private texture and
copies the result back. Only the refill arm requires blit-capable drawables.
The comparison includes this configuration cost. Never reuse this cache
across scene changes. The offscreen test also compares GPU refill output
with a full render.

Eva M2 at 60 Hz (2026-12-21, four 240-event sweeps per arm) presented
96/96 draws per arm with no long ticks. Every edge sweep had 23 refills.
Median summed GPU command time per sweep increased from 7.45 to 33.81 ms.
Median process CPU went from 628.7 to 574.9 ms, with substantial run
variation. Median tileRows CPU was 76.3 of 556.8 main-thread ms for
directional and 66.6 of 507.6 ms for edge. Retain directional full draws
as the experimental baseline.

### Directional scroll CPU

Use `--wheel-cpu` to alternate directional scrolling with a diagnostic arm
that skips visible-range lookup, ID mapping and notification during measurement.
This disables reading-position and rail updates and is unsuitable for users.
Replay the saved output with `--schedule-report`. Timings are inclusive.
Wheel dispatch includes synchronous tiling, and tiling includes visibility work.
Outside-step CPU subtracts the 240 driver step bodies from total main CPU,
including driver overhead and deferred work in the remainder.

Eva M2 at 60 Hz on 2026-12-21, four runs per arm. Median main CPU per
four-second sweep was 512.6 ms normally and 513.1 ms with visibility skipped.
Both presented 96/96 redraws with zero long ticks. Normal medians in ms
were 198.0 inside steps, 314.6 outside, 187.4 in wheel dispatch, 68.7 in
tiling, 5.3 in visibility work and 13.4 in atlas layer updates. Retain the
visibility pipeline.

Run `--wheel-trace` alone on a reserved Eva to attach Time Profiler to one
directional sweep. From `apps/apple`, replay the saved Instruments archive
with `python3 scripts/profile.py --wheel-trace <file.trace>`. The text
report alone lacks the stacks. Reserve `--schedule-report` for balanced runs.
Each WheelGap begins after synthetic input and ends on the next display callback.
The analyzer requires 240 complete intervals. Whole samples can straddle
boundaries. Exclusive groups use the first recognized frame walking from
the leaf up to the nearest QuartzCore commit. Inclusive stacks overlap.

Eva M2 at 60 Hz on 2026-12-21 yielded 302 ms of sampled main-thread
weight across 3,803 ms of gaps. Of 204 ms inside commits, 68 ms matched
SwiftUI or AttributeGraph, 37 tracking areas, 21 layer-tree building,
14 atlas updates and 64 other work. The remaining 98 ms were outside
commit. These are stack associations from one profiled run, not savings
estimates. It showed 24 of 25 submitted drawables with zero long ticks.
Keep this diagnostic separate from unprofiled performance comparisons.

### Isolating scroll cost, and drawing ahead

`--wheel-isolate` runs six arms over the same 240-event sweep, four rounds each, with
the same mean position in the run for every arm. Each round has to prove its condition
held, or the report refuses it: which checkers were loaded, whether SwiftUI hosted the
transcript, how often the clip really moved, how many moves were answered without tiling
and how many text rows were attached.

| Arm | What changes |
| --- | --- |
| `wheelDirectional` | The directional overscan, in the test host as Xcode launches it |
| `wheelUnchecked` | The same, without Main Thread Checker and Thread Performance Checker |
| `wheelCovered` | Unchecked. A move inside drawn pixels skips tiling (`drawsAhead`) |
| `wheelFlat` | Covered, with the text rows kept out of the view tree |
| `wheelBare` | Unchecked, the scroll view alone in a plain window without SwiftUI |
| `wheelLazy` | Unchecked. Only the document's layer moves between refills |

`wheelLazy` leaves hit testing, hover,
the scroller and accessibility stale between refills and has no elasticity. It bounds
what a design could save and may not ship. `wheelFlat` did the same in this run, by
dropping hit testing and accessibility. It is now the shipped `detachesRows` path below.

Eva M2 at 60 Hz, 900 × 760 points at 2×, December 22 2026, working sources `418657e1e7cb`.
Median and range of the four rounds, CPU ms per four-second sweep:

| Arm | Main thread | Range | Process | Tiling | Outside the event steps |
| --- | ---: | ---: | ---: | ---: | ---: |
| `wheelDirectional` | 545.4 | 448–569 | 610.4 | 76.7 | 326.7 |
| `wheelUnchecked` | 478.7 | 463–530 | 538.5 | 65.0 | 291.6 |
| `wheelCovered` | 423.0 | 402–430 | 491.6 | 16.7 | 264.6 |
| `wheelFlat` | 370.3 | 341–472 | 438.5 | 8.9 | 216.1 |
| `wheelBare` | 426.7 | 399–461 | 497.9 | 73.6 | 222.6 |
| `wheelLazy` | 273.4 | 265–278 | 348.5 | 19.7 | 183.8 |

Every arm presented 96 of 96 redraws. There was one long tick, in a `wheelLazy` round.

- **Covered moves pay.** 216 of 240 moves skipped tiling, and main-thread CPU fell 12%.
  The covered and unchecked rounds don't overlap.
- **The checkers cost about 67 ms at the median**, but round 1 ran faster with them than
  any unchecked round, so read that as a direction and not a size.
- **SwiftUI above the scroll view costs about 52 ms.** The bare and unchecked ranges
  touch only at their ends (461 and 463). Most of the sweep remains without it.
- **Row views look worth another 50 ms**, but one flat round took 472 ms. The repeat
  below settles it.
- **The floor is about 273 ms.** Even when only a layer moves, the event, the display
  cycle and the commit remain. Atlas updates are 12 to 14 ms in every arm: drawing
  faster cannot make scrolling much cheaper.
- **Hidden tabs are not the cost.** The window held 73 views, 17 of them hidden, and no
  tracking area in a hidden one.

Not measured: 120 Hz, trackpad momentum, and long or image-heavy transcripts.

**Detached rows.** `--wheel-rows` repeats covered against flat, eight rounds each at the
same mean position. Same Mac and day, commit `784b6beb`:

| Rows | Main thread | Range | Process | Tiling | Outside the event steps |
| --- | ---: | ---: | ---: | ---: | ---: |
| In the view tree | 404.3 | 392–466 | 469.2 | 16.1 | 253.4 |
| Detached | 368.4 | 335–419 | 438.1 | 9.2 | 216.0 |

Main-thread CPU fell 9%, and seven of the eight detached rounds beat every attached one.
Both presented 192 of 192 redraws with no long ticks. The saving is almost all outside
the event, where AppKit walks the tree. The driver calls `scrollWheel` directly, so
neither figure includes the window's own event routing.

So `CanvasScrollView.detachesRows` keeps text rows out of the view tree. The surface
draws their text anyway. A row joins the tree when it is pressed or asked for a menu,
when it has a selection to draw, and for good once accessibility reads the document.
The document forwards that first press, its drag and its release. Hit testing itself
attaches nothing, so over a row nobody has clicked it finds the document: find the row with
`mountedRow(atDocumentY:)`, never by casting the view hit. The pointer's shape did the cast, and
worked only over replies already clicked; a test that clicks first misses it. A detached view inherits no appearance, so tiling hands each row the
scroll view's. Don't leave that set on a row that goes back to being an ordinary view.

**Streaming.** `--ahead` streams 1,000 tokens at a steady pace into the viewport, four
rounds per arm: 2.721 ms a token with the fixed overlay (2.695–2.769), 2.748 drawing
ahead (2.614–2.754), 2.728 with detached rows too (2.700–2.827). No difference to act
on: the larger surface costs nothing measurable, and detached rows save nothing here.

Every hosted figure recorded before this section includes both runtime checkers, which
a shipped app never loads. Comparisons within one of those runs stand. Their absolute
milliseconds overstate the app. The scheme's `disableMainThreadChecker` does nothing for
a prebuilt test bundle: the libraries come from `DYLD_INSERT_LIBRARIES` in the
`.xctestrun`, which the runner edits for the unchecked arms.

`DRAKAR_BENCH_REUSE_BUILD=1` keeps the build in `~/Library/Caches/drakar-bench-tree` on
the remote Mac and builds incrementally.

The Metal viewport picker (`Mode.atlas`) now sets `CanvasScrollView.drawsAhead` and `detachesRows`,
which is the `wheelFlat` path. The plain `atlas` benchmark arm keeps the fixed overlay, so older
reports stay comparable. Hybrid and the standard transcript don't change. What holds it
together, each covered by a test in ViewportTests:

- A move is covered only while the whole clip is inside the drawn surface, inside the
  document and on the same device pixels. A programmatic scroll can stop between pixels,
  where moving cached text would blur it.
- Content, width and height changes always tile. A display with another scale does too.
- Text rows sit below the surface, so a selection highlight never covers text.
- Clicks land on the row whose text is drawn under them, including after covered moves.
- A wheel step over 160 pt could land in a row whose height was only an estimate, and the
  text on screen jumped by the estimate's error (56 and 97 pt in the test). Tiling now
  holds the first measured row in view. This affected every canvas mode.

### Mixed transcripts

`DRAKAR_CANVAS=mixed` draws prose replies with Metal and hosts everything else (prompts,
thinking, tool cards, code, tables, images) as the standard transcript's own SwiftUI views,
placed by the same scroll view. It is what people see unless they turn Metal off. It exists because the viewport
alone suits almost no real session: of 632 local Claude sessions over 20 KB, 616 hold a tool
call. Over 60 sampled sessions the rows were 49% calls, 31% thinking, 14% replies and 7%
prompts, with a median of 85 rows a session and 450 at the 90th percentile.

`scripts/bench-mixed.py scroll` compares it with the standard transcript on a session of that
shape: 252 rows, 12 turns, four images, three tables. Eva M2 at 60 Hz, 760 pt high, without
the runtime checkers, December 22 2026, commits `93a7698f` and `d723e5ba`. Two rounds per arm
each, order standard, mixed, mixed, standard. Main-thread CPU per 240-tick sweep, median and
range of the four rounds:

| Sweep | Standard | Mixed | Long frames, standard | Long frames, mixed |
| --- | ---: | ---: | ---: | ---: |
| First pass, 36 pt a tick | 1,633 (1,606–1,656) | 870 (847–888) | 0 | 4 in every round |
| Back, 36 pt | 1,723 (1,686–1,739) | 790 (789–804) | 0–1 | 3–4 |
| Again, 36 pt | 1,639 (1,624–1,651) | 811 (805–820) | 0 | 2–3 |
| Slow, 12 pt | 1,403 (1,385–1,407) | 643 (614–689) | 0 | 0 |

- **It halves the main-thread work of a scroll**, and streaming takes 1.8 ms a token against
  2.8 (two rounds each, `d723e5ba` only: at `93a7698f` mixed stopped following the reply, so
  that figure is void).
- **It dropped frames the standard transcript did not.** In `d723e5ba`, the run that names
  rows, each of the 18 long frames followed the mounting of two or three rows, with 17 to
  23 ms of main thread (37 to 41 for a table and a diff). None was an image. The cause was
  drawing ahead: the covered moves mount nothing, and the next one mounted all they put off.
- **It uses about 30 MiB more**, 177 against 147 after ten sweeps (see the memory table below).
  The 40 to 70 first reported here came from the benchmark.

**Mounting one row at a time removed most of the long frames.** `CanvasScrollView.spreadsMounts`
prepares one row past the edge on each covered move, up to four. Same benchmark at `df38e94a`,
four rounds per arm:

| Sweep | Standard | Mixed | Long frames, standard | Long frames, mixed |
| --- | ---: | ---: | ---: | ---: |
| First pass, 36 pt a tick | 1,699 | 1,046 | 0 | 0 |
| Back, 36 pt | 1,781 | 963 | 0–1 | 1–2 |
| Again, 36 pt | 1,658 | 1,038 | 0 | 0–1 |
| Slow, 12 pt | 1,477 | 709 | 0 | 0 |

A round went from about nine long frames to two. Each of those left is one expensive row, mostly
a table or a Bash card at 18 to 21 ms. It costs 10 to 28% more main thread than mounting late (the
standard arm also ran 3 to 5% higher in this run).

**Handing an off-screen card's view to the next card of its kind: no gain, removed.** Alone in a
Debug build, giving a hosting controller another row of the same kind costs under half of a new
one. In the scroll it did not show. Eva, `2f001cf1` (which has the code), four rounds per arm,
main-thread ms per sweep:

| Sweep | 64 rows kept | Reuse, 64 | Reuse, 24 | Reuse, 24, two prepared |
| --- | ---: | ---: | ---: | ---: |
| First pass | 1,038 | 1,044 | 1,045 | 1,046 |
| Back | 967 | 1,054 | 1,017 | 1,076 |
| Again | 1,051 | 1,055 | 1,043 | 1,069 |
| Slow | 720 | 982 | 995 | 974 |
| Long frames, all four rounds | 8 | 4 | 14 | 5 |

The slow sweep goes back over rows just seen: kept, they cost nothing, and given away, they are
made again. It also ended 35 to 49 MiB lower, a figure to disregard: this benchmark kept every
card ever made (below), and reuse makes fewer.

**The memory that seemed to leak was the benchmark's.** Over ten sweeps of the same rows the
mixed canvas grew from 176 to 372 MiB with 24 cards kept, and every card that had left it was
still allocated. `leaks --traceTree` found them in an autorelease pool: the one around a test
empties only when the test ends. Posting an event at each step changed nothing. Laying out and
drawing inside a pool of the benchmark's own did, and `memory` now does that. In the app itself,
driven over about 200 cards, 64 were alive for 64 kept. Footprint in MiB, Eva, `71d01359`, two
runs per arm in balanced order:

| | Standard | Mixed, 64 cards kept | Mixed, 24 kept |
| --- | ---: | ---: | ---: |
| First sweep | 132, 133 | 172, 172 | 157, 159 |
| Tenth sweep | 147, 148 | 177, 178 | 166, 166 |

The MiB that `scroll`, `limit` and `shapes` print still include that pool: don't compare them.

**Keeping fewer cards: not worth it.** Eva, `57510023`, four rounds per arm, main-thread ms:

| Sweep | 64 kept | 40 | 24 |
| --- | ---: | ---: | ---: |
| First pass | 1,074 | 1,114 | 1,126 |
| Back | 977 | 977 | 1,008 |
| Again | 1,028 | 1,048 | 1,061 |
| Slow | 871 | 835 | 669 |
| Long frames, all four rounds | 2 | 8 | 10 |

24 saves 11 MiB and a quarter of the slow sweep, and drops more frames at speed.

**The gain holds on other sessions.** Eva, `8e6bfdb4`, two rounds per arm, main-thread ms,
standard then mixed:

| Sweep | Calls alone | Many images | Four times as long |
| --- | ---: | ---: | ---: |
| First pass | 1,632 / 1,109 | 1,668 / 1,081 | 1,702 / 1,053 |
| Back | 1,715 / 1,013 | 1,695 / 984 | 1,821 / 977 |
| Again | 1,621 / 1,097 | 1,636 / 1,031 | 1,711 / 1,024 |
| Slow | 1,424 / 894 | 1,422 / 819 | 1,488 / 865 |
| A streamed token | 3.1 / 2.1 | 3.1 / 2.0 | 3.3 / 2.2 |

32 to 46% less. Either renderer has at most one long frame a sweep.

**The display link at scroll start: no gain here.** Carbone saw fewer uneven first frames
with a display link running that draws nothing. Tried here on cold scrolls after half a second
of rest, with the events sent by a timer thread at six fixed points of the refresh, 144 pt a
step so that each step asks for a frame. Over two runs, 96 scrolls of 30 steps per arm:

| Link | Gaps, first 16 steps | Gaps, later steps | Frames shown | Median latency |
| --- | ---: | ---: | ---: | ---: |
| Off | 52 | 124 | 2,572 of 2,880 | 34.1 ms |
| On | 48 | 108 | 2,598 of 2,880 | 34.1 ms |

The two runs agree and the differences are within what one offset varies from run to run. The
link was removed. The code and its benchmark are in `66190cd9` (of the
first run only the printed totals are left: the second overwrote its file). The driver calls `scrollWheel`
from the main queue, so a cause in the window server's event delivery would not show here, and
120 Hz was not tried.

**At 120 Hz, before the cheaper cards, mixed did less work and was late more often.** M5 Max, built-in display at 120 Hz,
2026-12-22, commit `4152c9e3`, four passes per renderer in balanced order (240 steps a sweep, main-thread
ms as median and range, a late frame being over 12.5 ms between display-link callbacks):

| Sweep | Standard | Mixed | Late, standard | Late, mixed |
| --- | ---: | ---: | ---: | ---: |
| Up, first time | 936 (923–1,039) | 578 (542–694) | 11 of 960 | 15 of 960 |
| Back down | 935 (853–959) | 492 (466–560) | 7 | 24 |
| Up again | 917 (752–966) | 499 (455–522) | 5 | 11 |
| Slow, down | 581 (462–590) | 264 (212–279) | 2 | 0 |

The fast sweeps go 36 pt a step, so 4,320 pt/s, twice Eva's speed. Most of mixed's late frames
mount one hosted row that takes 8 to 14 ms of main thread (a table, Edit, Read or Bash card):
within a frame at 60 Hz, over the 8.3 ms of one here. `spreadsMounts` gives each its own
frame. Since then a slow row is split over two, and mixed is no longer late more often (measured
again below). A Time Machine backup ended during the first of the eight
passes, a mixed one, which has 13 of the 50 late frames. Other agents were at work on the Mac,
and its owner says they were using it, so take the counts of late frames as rough.
These are callbacks, not presentation times, and the scrolls were made by the driver. For
fingers and momentum, `DRAKAR_BENCH_MIXED=hand` opens a window to scroll by hand and counts the
frames the text moved in. Nobody has scrolled it yet.

**Cheaper cards: no long frame left at 60 Hz.** A slow tick of a mixed scroll was one card's
measuring (7 to 8 ms, in the scroll handler) and its first layout in the window (about 6 ms, in
the same frame's commit). The card alone in a loop takes 2 to 3 ms, a table 7. The rest is
probably a processor that slows down between ticks (not checked), so a card timed in a loop
says about a third of what it costs in a scroll. Three changes, kit `0.1.3-scroll.10`:

- **A card that takes over 2 ms to measure goes into the window on the next move**
  (`splitsMountsOver`), so no frame pays for both halves.
- **The canvas watches the pointer for its cards** (`onRowHover`). Each hosted card is a hosting
  view of its own, and one holding an `onHover` updates its graph at every tick: 14 of them took
  2.9 ms a tick to move, against 1.15 without. Tips, taps, buttons, menus and disclosure cost
  nothing measurable. A card with an `NSTextView` costs as much as `onHover` did, and still does.
- **The composer holds its draft as a `SessionValue`, not a `Binding`.** SwiftUI cannot compare
  bindings, so the composer's body ran again whenever anything around it changed: 40 to 60 times
  a sweep in mixed, 97 in standard. Now none. The standard transcript gains from it too.

Eva M2 at 60 Hz, December 23 2026, `c46968a3` (before, six rounds) against `24d87dac` (after,
four), runs in the order before, before, after, before, after. Medians per 240-tick sweep. A
slow tick is one with over 8.33 ms of main thread, the length of a frame at 120 Hz:

| Sweep | Main ms, before | After | Long frames, before | After | Slow ticks, before | After |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mixed, first pass | 1,079 | 1,117 | 2 | 0 | 49 | 32 |
| Mixed, back | 987 | 1,026 | 3 | 0 | 35 | 21 |
| Mixed, again | 1,016 | 1,082 | 4 | 0 | 35 | 23 |
| Mixed, slow | 847 | 661 | 0 | 0 | 7 | 7 |
| Standard, first pass | 1,609 | 1,545 | 0 | 0 | 87 | 70 |
| Standard, back | 1,708 | 1,616 | 1 | 0 | 85 | 65 |
| Standard, again | 1,587 | 1,556 | 0 | 0 | 84 | 74 |
| Standard, slow | 1,434 | 1,368 | 0 | 0 | 44 | 40 |

Long frames are totals over the rounds. The longest gap in mixed went from 33.4 to 18.4 ms. The
split costs 4 to 6% more main thread on the fast sweeps, for a reason not found.

**At 120 Hz mixed is now late no more often than standard**, for 44% less main thread. M5 Max,
built-in display, December 23 2026, on battery, `c46968a3` (before) against `089a84c7`, alternated
in one session; the last five passes of mixed and of standard came after the last one of before. Medians
per 240-tick sweep, late as above (over 12.5 ms between display-link callbacks):

| Sweep | Main ms, standard | Mixed before | Mixed | Late, standard | Mixed before | Mixed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Up, first time | 899 | 706 | 611 | 25 of 2,640 | 61 of 1,440 | 11 of 2,400 |
| Back down | 977 | 710 | 525 | 28 | 82 | 41 |
| Up again | 870 | 606 | 521 | 27 | 53 | 11 |
| Slow, down | 571 | 255 | 200 | 8 | 2 | 5 |
| All, per pass | | | | 8.0 (3–14) | 33 (22–50) | 6.8 (4–12) |

- Mixed is still late more often on the way back down (4.1 a pass against 2.5). One place repeats,
  ticks 130 and 131, late in most passes, with no more than about 12 ms of main thread. Before the
  change a table was mounted there.
- Stalls of 50 to 105 ms, nearly all main-thread work, came once or twice in 5 of 10 mixed passes,
  4 of 11 standard ones and all 6 of before. They move from pass to pass. A trace of one pass caught
  none, so the cause is not known. A disk scan and Spotlight were running during the first passes, and
  stalls were rarer after (2 of the last 10).
- One more mixed pass stopped on the benchmark's "it barely moved" check. Someone touched the Mac
  during it, and it did not come back in the 10 others, but its log was lost: cause not proved.

These are callbacks from driven scrolling, not presentation times. Fingers and momentum are not
measured.

Two things learned on the way:

- **Mounting a card before measuring it: no gain** (2.47 ms against 2.51 for a Bash card, 7.52
  against 7.53 for a table). Removed.
- **A view's `visibleRect` is larger than its bounds** when it does not clip, the default: an
  80 × 30 view in a 300 × 200 window answers the whole window. The first pointer tracking
  asked it whether the pointer was inside, and with a real cursor on Eva every card that had
  passed stayed lit. The unit test called the event methods itself and passed. Test against
  `bounds`. `RENDERKIT_LIVE_HOVER=1` on the kit's
  `HostedRowTests` scrolls cards under a real cursor; it takes the cursor, so run it on Eva.
  Over ssh it may not post mouse events, so it checks rows moving under the pointer, and not the
  pointer moving over rows. The driving channel does neither: its hovers light nothing in
  Drakar's transcript.

To count late frames at 120 Hz, on the Mac you are at: `bench-mixed.py` only runs over ssh, so do
its `RUN` build by hand, without the other test files (`EXCLUDED_SOURCE_FILE_NAMES`), in this
worktree and in one at the commit to compare with. Alternate `scrolling()` between them, 17 s a
pass. `bench-mixed.py report` reads the output, each pass under a `Round <arm>` line. The window
floats over the person's work, and their input can spoil a pass. Don't profile a pass you count:
under `sample` at 1 ms standard had 44 late frames and mixed 87, against about 8 (December 23
2026, one pass each).

`bench-mixed.py mount` and `move` time one card of each kind being mounted, and a screenful being
moved. `trace` records the sweeps with Instruments, for `scripts/slow-ticks.py` to break down.

### Incremental geometry and visibility recovery

Run `python3 apps/apple/scripts/bench-remote.py --row-cache` to compare two
atlas configurations in a single Release build on Eva. The control disables
row geometry reuse. Both sides keep the glyph atlas, use the same scroll
driver and collect frame diagnostics. The report checks cache hits against
total visible row draws and rejects a suspension or resume inside the timed
sweep. After timing, the test orders the window out, changes the viewport
twice while occluded and requires a Metal presentation after ordering it in.

The experimental Drakar atlas opts into RenderKit's independent row cache.
Each entry uses weak TextLayout identity, exact scale and horizontal origin.
It retains the original vertical baseline operands and recomputes rounding
at the new origin. This includes fractional scrolls and half pixels crossing
zero. Stored glyph arrays share a 2 MiB budget and a 256-entry limit. Rows
used on the current or previous pass survive pressure sweeps. Oversized
rows bypass capture. Successful atlas repacks clear all row coordinates.
Whole-viewport buffer reuse remains a separate experiment.

While occluded, hidden or detached, a surface waits for visibility before
acquiring another drawable. It redraws the latest scene when visible.
Visible command failures or exhausted retries still use the CPU fallback.

Eva M2 at 60 Hz, December 20 2026 UTC, working sources `adcb5209e024`.
Four warm rounds per arm, 900 × 760 points at 2×, 240 ticks each.

| Metric | Uncached rows | Cached rows |
| --- | ---: | ---: |
| Median geometry, 960 frames (ms) | 1.249 | 0.207 |
| p95 geometry (ms) | 1.835 | 0.277 |
| Median main CPU per sweep (ms) | 878.0 | 646.8 |
| Median process CPU per sweep (ms) | 1105.9 | 887.7 |
| Median process peak RSS (MiB) | 228.8 | 229.8 |
| Median acquisition to presentation (ms) | 31.935 | 31.923 |

The warm route reused 8,560 of 8,560 eligible row draws versus zero in
the control. Both configurations dropped tick 1 in every round and showed
the other 956 submissions. All eight order-out checks resumed and presented.
Two indicator retry-limit fallbacks occurred outside measurement. The warm
route does not estimate the hit rate for new content or cold jumps.

### Per-frame Metal diagnostics

Use `python3 apps/apple/scripts/bench-remote.py --scroll --frames` on Eva.
The normal benchmark leaves tracing off. The trace adds timing calls, locks
and a GPU completion callback, so compare like-for-like runs. It records no
transcript text. Use the saved `.build/bench-remote-*.txt` report for raw data.

Each atlas round numbers its measured drawable attempts and driver ticks
from 1. The input tick stamps the most recent clip move at draw time. A
missing tick means no attempt was observed for that tick. A dropped drawable
has a zero Metal presentation timestamp. A late display-link callback is a
separate observation. An attempt can fail before submission. The fallback
marker identifies the first blocking condition, surface and measurement scope.

* `acquireMS` covers obtaining the drawable.
* `geometryMS` includes checking the target, geometry cache, glyph lookup,
  rasterization on misses and buffer creation. It excludes upstream row layout.
* `encodeMS` covers command buffer creation and render encoding.
* `scheduleMS` includes commit and the wait for transaction scheduling.
* `gpuMS` comes from command completion and is absent on unavailable timestamps.
* `presentationMS` runs from just before acquisition to actual presentation.
  It overlaps the other intervals and excludes input and layout work.

The summary reports medians and nearest-rank p95 per stage. For each drop it
includes the next callback interval and the gap between adjacent presentations
if both exist. Record export happens after the measured sweep. A bounded drain
waits for completion, presentation and drop decisions. Retried draws outside
the sweep are outside its submission totals.

On Eva (M2, 60 Hz, Swift 6.4.4, December 20 2026 UTC), the instrumented
sweep at source digest `8112f670155c` presented 958 of 960 drawables. Both
drops were tick 1. Every tick submitted once, with zero measured retries
and zero long callbacks. The earlier diagnostic build (`f2331d5cfa37`)
also dropped two first ticks. These runs locate the symptom but do not
establish why the first frame was dropped or whether the same happens
on a physical wheel gesture.

Final trace medians / nearest-rank p95, in milliseconds across four rounds:

| Stage | Median | p95 |
| --- | ---: | ---: |
| Drawable acquisition | 0.061 | 0.091 |
| Geometry | 1.102 | 1.818 |
| Encoding | 0.112 | 0.166 |
| Commit through scheduling | 0.309 | 0.431 |
| GPU | 0.233 | 0.875 |
| Acquisition start to presentation (958 shown) | 31.940 | 48.714 |

Before the measured pass, each atlas round logged one transcript fallback
while its window was occluded. One indicator also reached its retry limit.
There were no measured transcript fallbacks. Check recovery after visibility
returns separately from steady scrolling.

### Sustained display-link probe

Run `python3 apps/apple/scripts/bench-stream.py` for the four clear-only modes
below, `--pool` for three versus two drawables, or `--late` on a 60 Hz
screen for an 8 ms timer before drawing. The default SSH host is Eva. Pass
the saved log path with the same option to replay locally. The probe waits
for two idle samples at or above 90% before each round and discards 30
warm-up frames. Each mode has four rounds of 180 measured callbacks. A
long interval exceeds 1.5 nominal refresh periods. Latency starts at the
display-link callback and ends at Metal's presentation timestamp. Queue time
starts just before commit. GPU duration uses the command buffer timestamps.

On Eva's M2 at 60 Hz on 2026-12-19, all four modes sustained 60 fps with
no measured drops or long intervals. Median callback to presentation was
32.768–32.774 ms. GPU execution was 0.026–0.027 ms and median GPU end to
presentation was 31.91–32.01 ms. Two drawables increased callback to drawable
acquisition from 0.247 to 0.885 ms with no latency gain. In the timer test,
an 8 ms request actually started drawing about 12.14 ms after the callback.
Median presentation moved from 32.765 to 49.438 ms, with one long interval
in 716. Keep the existing transaction and pool settings. This measures a
clear-only surface, not input latency or the cost of rendering transcripts.

Run `make bench-native` to compare the fixed transcript with a standalone AppKit
window that clears one Metal drawable per request. The runner compiles the probe
with `swiftc -O` and interleaves three rounds per mode on the same host. The probe
uses the hosted clip size, backing scale and window level. Pooling requires matching
viewport dimensions, scale and maximum frame rate across all rounds. Each round
uses the same staggered 120–136 ms delays and 20 measured requests. Five initial
probe clears warm the layer. The probe never retries a dropped drawable.

| Mode | Work | Display | Presentation |
| --- | --- | --- | --- |
| fixed | Drakar jump | Deferred | Transaction |
| native | Clear | Deferred | Transaction |
| early | Clear | Immediate | Transaction |
| independent | Clear | Deferred | Command buffer |
| immediate | Clear | Immediate | Command buffer |

Standalone probe only, 2026-12-19, Apple Swift 6.4.4 with -O. Four balanced
rounds per mode, 80 measured clears per mode on each machine. The table shows
median request to drawable presentation in ms, with p90 in parentheses.

| Machine | native | independent | early | immediate |
| --- | ---: | ---: | ---: | ---: |
| Eva M2, 60 Hz, idle | 26.70 (33.43) | 27.34 (33.45) | 28.79 (34.70) | 27.57 (33.64) |
| M5 Max, 120 Hz maximum, busy | 23.55 (26.20) | 23.24 (25.97) | 23.22 (26.54) | 21.08 (24.52) |

Eva had at least 90% idle before each round. The M5 Max had no idle gate.
Use the local numbers only as exploratory results. Neither machine showed a
full refresh of median savings from independent presentation. On the M5 Max
319 of 320 clears spent at least 16.67 ms after submission. This is an
observed distribution, not a guaranteed minimum. Keep text synchronized
with the scroll transaction.

Compare fixed with native first. The standalone app skips text, scrolling, SwiftUI
and the XCTest host. The difference includes all of these. The interval after
submission can include the rest of the Core Animation transaction. The timestamps
measure drawable presentation and cannot establish physical input-to-photon latency.

If the host cannot fetch the private audio dependency, set
`DRAKAR_BENCH_AUDIO_SOURCE=$HOME/Projects/swift-audio-models` for the make command.
The runner archives package sources from the exact revision in Package.resolved and
rewrites only the benchmark copy of DrakarVoice's manifest.

The atlas commits the command buffer and waits for scheduling before presenting in the
scroll transaction. Submit time includes this wait. A zero presentation timestamp can
trigger up to three retries within 90 ms of first submission while the scene is current
and visible. An exhausted scene uses Core Graphics until the scene changes.

The cache holds at most 48 detached rows with an estimated
4 MiB budget. It excludes per-row Metal textures.

Settings → Appearance → Draw the transcript with Metal is on by default since December 23 2026
and means mixed mode (below). It takes effect in open conversations without restarting and stays
on this Mac. VoiceOver, Switch Control, a search, a session moved from another provider and a Mac
without a Metal device use the standard transcript. Hybrid and the viewport were choices in 1.27.0 and are now for benchmarks only.

For development, a valid `DRAKAR_CANVAS` launch override (`cpu`, `metal`, `atlas`,
`retained`, `hybrid` or `mixed`) disables the switch. Remove it and relaunch to restore
the saved preference. `DRAKAR_BENCH` ignores the saved preference so a baseline
run uses the standard transcript.

All six modes use RenderKitScroll's flipped AppKit document, estimated row
heights with a Fenwick index and a viewport margin. Geometry changes cost logarithmic
time per row. The adapter still scans the transcript to check eligibility and row IDs.
Each visible text row uses Core Text. Metal uploads a premultiplied bitmap of the row and
draws a textured triangle. Atlas uses RenderKitText for layout and RenderKitMetal for a
single instanced draw across the viewport. It caches grayscale glyph coverage in a shared
2048² texture. Apple Color Emoji uses a separate 1024² premultiplied RGBA texture,
allocated on demand. Bitmap glyphs use a rounded pen and one cached phase. Both
pages share the draw call. When a page fills, the renderer tries the visible rows
once on fresh pages. Other color fonts, oversized glyphs and scenes that cannot
fit still fall back to Core Graphics. The benchmark
rejects an atlas run with a fallback marker or no submitted frame. All modes still lay
out the changed message in full on the main thread.

The shared package lives in `~/Projects/swift-render-kit`. Until a remote release exists,
`apps/apple/Packages/swift-render-kit` contains a source snapshot of local prerelease `0.1.3-scroll.11`.
Its REVISION file pins the commit. Edit the independent repository first. Refresh from
the tagged Git archive of Sources, Tests, Package.swift, LICENSE and README.md, update
REVISION and check for deleted files. Run `swift test` in the kit for GPU readback tests.
A standalone snapshot keeps builds on a second Mac independent of sibling checkouts.
Work on `RenderKitScroll` happens on the kit's branch `feature/scroll`, which joins the table
branch and the benchmark one Drakar was pinned to.

What is the kit's and what is Drakar's: scrolling, mounting, drawing ahead, the Metal surface
(`RenderKitScroll`, `DrakarCanvas` until 2026-12-22) and the hosting of SwiftUI rows
(`HostedRows`) know nothing of transcripts. `CanvasTranscript` and `CanvasHostedRow` hold what a
row shows, selection, links, Find and quoting. The kit reads its benchmark switches under
`ScrollBenchmark.prefix`, which `DrakarApp` sets to `DRAKAR_`: the scripts kept their names.

What differs from the standard transcript in mixed mode, December 23 2026: opening a search in
the middle of a reply taller than the pane goes to that reply's top; the text of a plain reply is
one accessibility element, whose links the keyboard cannot reach (its Copy is an accessibility
action); its menu has no Services, Speech or Translate. Replies with a quote or struck text are
hosted, since the canvas draws neither the bar nor the strike, and so are those with a tab, which
Core Text wraps elsewhere. The copy button of a reply taller than the pane stays in sight, where
the standard one is at the reply's end. A line in a fallback font (Arabic, Hindi, Thai) is up to a
point taller. `CanvasParityTests` holds the rest to the standard transcript, line by line: add a
case there for any new Markdown the canvas draws.

The other modes are read-only rendering experiments, for benchmarks. They support plain prompt
and text histories. Earlier parts, tool and thinking entries, queues and active search use the
standard view. Prompt styling and code blocks are simplified. Tables, images, rules and
directives can show source text. Hybrid supports dragging within one message, copying its
source and opening web and local session file links. Selection survives reflow and
row eviction and visible streaming updates when the rendered prefix is unchanged.
Prompt clocks and day headings follow the message time preference. Previous and
Next Prompt navigate within the canvas. A single hover button copies the message.
The timeline rail follows the timeline preference for two or more prompts. During
streaming, same-row updates to the rail are coalesced over 125 ms. Some per-message
controls remain unavailable. Its timings cannot establish
a feature-equivalent improvement over the default. Keep canvas comparisons on the
same document, width, scale and machine when comparing drawing costs.

Run `swift test --package-path apps/apple/Packages/swift-render-kit` for geometry, viewport
and text layout tests.

## Measuring

Reserve Eva before running Drakar benchmarks. The remote driver does not take
the lock shared with RenderKit and Bastion. Run `ssh eva mkdir /tmp/renderkit-eva.lock`
and proceed only if it succeeds. Release your lock with `ssh eva rmdir /tmp/renderkit-eva.lock`
even if the benchmark fails. After an interrupted SSH session, check with the
owner and verify remote jobs have stopped before clearing a leftover lock.
Bastion’s `bench-log.sh eva` acquires the lock itself.

- **`make bench-remote BENCH_HOST=eva`** compares the timeline paths on an idle Mac over
  SSH (set the host to another trusted Mac with Xcode as needed). It sends the tracked working
  files of DrakarKit and AgentKit, including local edits, to a fresh temporary directory.
  Untracked, non-ignored package files stop the run. The remote shell uses Armada's Swift
  shim when installed. One Release build warms up the benchmark. After 15 seconds, each
  of eight pairs waits for two CPU samples at least 90% idle. Each path goes first four times.
  The local report in `apps/apple/.build/bench-remote-*.txt` includes the source digest,
  toolchain, idle readings and raw results. Each timing averages 50 passes over 5,000 rows,
  including grouping, timeline construction and lookups. The baseline uses explicit grouping
  and append in the same binary. With eight pairs the nearest-rank p95 is the slowest round.
  This measures CPU work on a fixed transcript. Use the hosted benchmarks below for UI costs.

- **`make bench-remote-ui BENCH_HOST=eva`** uses the same SSH setup for the hosted
  SessionStreamingBench suite. It opens floating windows, so use an unattended Mac with
  the SSH account logged into an unlocked desktop. It builds an ad hoc signed Release
  app with hardened runtime off for the temporary test build, waits for idle CPU once before the suite, and saves the
  BENCH lines locally. Check each streaming case's idle control for interference.
  Navigation measures 20 warm deck switches and 20 alternating jumps between transcript
  ends via row reveal, waiting for the target to be reported visible. Times include 1 ms polling and AppKit display calls. These
  are proxies for view changes, not GPU presentation times or continuous scroll FPS.
- **`make -C apps/apple profile`** attaches Time Profiler to the running Drakar and prints
  the main thread's busy share, its heaviest app functions (inclusive) and its heaviest leaves.
  Profile a Release build made here (`make build-release`): Debug inflates the app's own
  frames. Time Profiler attaches to the notarized app too (2026-12-27, 1.29.0):
  `xcrun xctrace record --template 'Time Profiler' --attach <pid> --time-limit 12s --output x.trace`.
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
- **`make -C apps/apple bench-redraws`** runs `DrakarTests/RedrawTriggerBench`: what one
  defaults write no view shows, one agent's token count and one letter added to the draft cost
  the main thread with eight project windows open, off screen. Run it after touching a preference, `SessionStatus` or
  anything every window reads.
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
- **What each `drakar_wait` costs the main thread**: `SessionMCPSourceTests/waitCost`, run in
  Release like the replay one with `TEST_RUNNER_DRAKAR_BENCH=1`, lists 500 transcripts under 30
  projects and prints `BENCH wait naming` (once a call), `look` (at least every 5 s) and
  `change` (up to once a second). Nothing is written meanwhile, so the kept lists always hit:
  live gains on the last two are smaller.
- **Drawing a streaming reply's Markdown**: `MarkdownTextTests/streamingUpdateCost` takes the
  bench's reply 3 tokens at a time and prints each step's cost per update (`BENCH markdown:
  …`); run it like the replay one. Far steadier than the streaming bench for this path: on
  2026-12-10 an interleaved A/B of `make bench` (4 runs each way, load 6–9) read 3.4–5.0 ms a
  token for both builds, bimodal, and could not see the 0.3 ms this one measured.
- **What `TranscriptView.body` works out from the whole transcript** (rows grouped under their
  calls, the rail's turns, the day dividers) on every update it draws:
  `DRAKAR_BENCH=1 swift test -c release --filter TranscriptTimelineTests/bodyDerivationCost`
  in DrakarKit, on 5,000 rows, prints `BENCH body: …`.
- **A memory probe in a hosted test must turn the run loop inside a pool of its own**
  (`MixedTranscriptBench.turnRunLoop`). The pool around a test empties only when the test ends,
  so after an `await Task.sleep` every view that left the window still looks leaked. An
  `autoreleasepool` around the scroll alone, or posting events, does not help (2026-12-22, *Mixed
  transcripts*). Before hunting a leak, look for `@autoreleasepool content` among the owners in
  `leaks --traceTree=<address> <pid>`; most of what it lists above them is type metadata matched
  by chance. In `heap -s`, count a hosting view's `NSKVONotifying__TtGC7SwiftUI13NSHostingView…`
  class too: views on screen are listed under it.
- **The SwiftUI Instruments template's timings are wrong.** It records a backtrace on every
  observation `willSet`, so its own symbolication (`dyld findClosestDefinedSymbol`) shows up
  as the app's cost: one run blamed 17% of the main thread on `AgentSession.transcript.modify`
  that Time Profiler did not see. Use it for counts. Attached to a running app, most updates
  are "created before tracing started", and its updates table exported 4 GB for 30 s.

## Rules that keep a token from redrawing the app

- **A preference in a view is a `@Preference`, never `@AppStorage`**, and a computed one reads
  `defaults.observed(key)`. SwiftUI follows a key with a dot in it, as all of ours have, by
  running the view again on any write to any key. The app writes its own state every few
  seconds while agents work, so each write redrew every window whole: in a 30 s trace of 1.29.0
  with twelve windows and some sixteen working sessions, nine writes lined up with nine stalls
  of 0.4 to 1.3 s. `PreferenceTests` fails on an `@AppStorage`.
- **`session.status` is followed field by field** (`SessionStatus`): `status.isRunning` hears
  nothing of `status.contextUsage`. As one observed value, a token count from any session
  redrew every window's sidebar, which asks every session for its id. Don't hand the whole
  struct (`unobserved`) to a body.
- **What an age says needs a clock.** "5 minutes ago" written in a row's body moves only when
  the row is redrawn; those rows were kept true by the redraws above. Use `AgeText`.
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
- **A `Binding` parameter defeats SwiftUI's comparison of a view's inputs.** The body runs again
  whenever its parent's does or its environment changes, the bound value untouched. A costly
  view near something that moves takes a `SessionValue` instead, as `ComposerView` does.
  `SessionValueTests.aBindingRunsTheBodyForAnythingAround` fails the day SwiftUI compares them.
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

- **An agent waiting is main-thread work, paid once per wait.** The MCP server reads the app on
  the main actor, for each `drakar_wait` under way, and `AwayNotifier` reads the same lists. On
  2026-12-26 (1.28.0, nine windows, teams running) that was 35, 45 and 47% of the main thread's
  samples: `SessionMonitor.all` sorted every summary at each read, about five times a look, and
  each ended session's row built `ProjectPath.Owners` again, a `realpath` per project. `all` and
  `byID` are now kept until `byFile` changes, and a listing builds its owners once
  (`OpenSessions.owners()`). Medians: naming 92.9 to 1.5 ms, a look 9.1 to 2.3, a change 3.4 to
  0.3; not yet measured in the live app. Build owners outside the loop, not in a row.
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
- **What a hidden tab shows is taken out of its window** (`HiddenTabRest`, 2026-12-28): the
  sidebar and the inspector (`RestingPane`), two seconds after the tab is hidden, and put
  back as it is selected. In a probe of 60 changes, a view in a hidden tab cost 284 ms against
  241 shown, 247 with `isHidden` set too, and 9 out of the window, its hosting view inside
  another's or not. Its state and scroll positions stay.
  - The signal is the tab group's `selectedWindow`, observed: it comes in the turn that
    orders the window in, before it is drawn, so the first frame is whole. Occlusion comes
    after, and `viewWillDraw` also comes once for a tab just hidden. Hence tabs only, not
    windows covered by another app's. AppKit orders the window in before observers hear of it,
    and gives the keys to its first field if nobody has them (`_setUpFirstResponder`): too
    early for an observer to have a say.
  - The tab overview photographs the tabs before `isOverviewVisible` says so: the panes come
    back on the `.prior` notice, or their pictures are blank.
  - A `RestingPane`'s content is in a hosting view of its own. Keep toolbars, scenes' focused
    values, `@SceneStorage` and work that must go on in a hidden tab outside it.
  - Not taken out: the session's pane, the toolbar, the session tab strip, the editor and the
    terminal. The session's was tried. `.onAppear` and `.task` run again as a view returns, and
    there a waiting plan or question takes the keys from them: a "1" typed on for another field
    would have approved the plan. What a `RestingPane` holds must take no keys as it appears.
  - A pane that has the keys stays in its window. SwiftUI drops the view that has them as it
    leaves, and neither a field, nor a list given them back through AppKit or its
    `@FocusState`, kept them on return (in the tests' windows, which are never key).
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
  `ChangesTabView`) poll in every project window, covered ones included. In a hidden tab the
  sidebar's three should stop since 2026-12-28, their `.task` ending as `RestingPane` takes them
  out (not measured); `ChangesTabView`, in the editor, goes on. Measured before that:
  about 130 `git` processes a minute per window with every pane open, about 32 with all
  folded. Window visibility belongs in each `RefreshID`, read as `ComposerOnScreen` reads it.
  Each write still encodes on the main thread: `ProjectMemory.remember` about 145 KB, 7 to
  13 ms, at most every 250 ms a window. So don't write the defaults at each letter or drag
  step. The Teams pane's name did: with six nearly empty project windows, in Debug, each
  letter kept the main run loop busy 222 ms (median of 10; 211–244). Saved once the typing
  pauses (`TeamStore.unsavedName`) it is 5.5 ms, then 270 ms once for the save (measured
  before `@Preference`; not again since). That is main-thread time after a letter, not the
  time to the letter on screen, which was not measured. `FolderWatcher` handles each
  FSEvents batch path by path on the main thread, and a build writes thousands of paths a
  batch into a watched folder. The provider scan in `SessionMonitor` runs every 15 s whether
  or not the app is active, where `Fleet` skips its tick while it is not.

## Where it stands

`RedrawTriggerBench`, 2026-12-27 and 28, Debug, eight windows, on a loaded Mac, main thread for
each change (doing nothing reads 2 to 5 ms). Two runs before, seven after:

| | before | after |
| --- | --- | --- |
| a defaults write no view shows | 54.5–55.9 ms | 2.1–4.2 ms |
| another agent's token count | 25.9–26.9 ms | 2.8–4.3 ms |
| a letter added to the draft | 17.5–22.8 ms | 9.9–20.8 ms |

The first two now cost what doing nothing does. A write some view shows still costs that
view's redraw, not measured here. The letter goes straight into the draft, with no key event,
and its ranges overlap, so no gain is shown for the letter itself: what typing should gain is
not waiting behind the other two.

`RedrawTriggerBench.hiddenTabs`, 2026-12-28, the same way: eight project tabs, an agent writing
a line in each one's folder, 55.7 and 52.1 ms of main thread a time with the hidden tabs
updating, 17.1 and 16.5 with them resting, 46.8 and 49.4 when the sidebars of hidden tabs have
the keys and so stay (3.9 and 2.5 for nothing). Showing a resting tab took 33.6 and 31.1 ms. It
is the sidebar that costs: with the sessions' panes out as well, one run read 29.4 against 30.4.

The live app with these changes has not been measured. Nothing in the traces pointed at
drawing: the time was SwiftUI's graph, layout and toolbars, so Metal would not have helped.

**Memory, 2027-01-01.** The person's copy, up for 4 days with 47 sessions listed in about 14
project windows: an 8.8 GB footprint, 5.4 GB of it in 8.4 million malloc blocks and 1.4 GB in
IOSurfaces, mostly swapped out. Three causes, each found in a driven copy on his own transcripts,
and no leak: six sessions opened and closed in turn, three times over, ended 5,000 blocks up on
342,000, about 430 a switch.

- **Images in tool results were kept in memory**, full size and as a thumbnail: 845 MB of them in
  one long session, before thumbnails (macOS labels blocks of up to 1 MB "Malloc Small", so they
  do not look like images). They are in an unnamed mapped file now (`FileBackedData`), written once
  each time a history is read. Counting them in a transcript file says twice too many: the file
  repeats results.
- **A canvas nobody sees kept its drawables**, up to three of 22 MB at 2896×1974. Only the end of a
  `CAMetalLayer` frees them (a size of 1×1 leaves one), so the kit replaces the layer: by itself
  two seconds after the view leaves its window, and when `HiddenTabRest` says so for a window that
  is a hidden tab. It is drawn again in the turn its tab is selected, before AppKit counts the
  window as visible. A window that is only covered keeps its own: AppKit tells of it too late.
- **Each window kept six sessions built**, 30 MB and 140,000 blocks each. All the windows together
  now hide eight at most (`HiddenSessions`), so a session can be rebuilt because of another
  window: anything typed in its view must be kept with the session (`CardDisclosure`), not in
  `@State`.

On Eva's screen, M2 at 60 Hz, 2027-01-02, the kit in two tabs of 1200×800 points, the screen read
every 9 ms, 20 switches each way idle and 20 with every core busy: no blank with the release, text
up 22 and 29 ms after the switch (16 and 25 when drawables are kept). Without `drawBeforeShown`,
39 of 40 showed the window blank first, for 8 to 49 ms. A session put back in its own window was
never blank. macOS drops the first frame after many switches, released or not, and the kit sends
it again.

Same steps before and after, a session open in each of four project tabs, one of them with 421
images (Debug): malloc 316 → 129 MB, of which images 194 → 0.06 MB; drawables held by hidden
canvases 4 → 0; footprint once macOS had taken back what loading freed 775 → 330 MB (the first with
another project open too). The live app with this is not measured. What is left is mostly the built
views: 870,000 blocks with those four tabs open.

`vmmap -summary <pid>` is fine on the person's copy. `heap` and `leaks` are not: they stop the
process while they walk every block.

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

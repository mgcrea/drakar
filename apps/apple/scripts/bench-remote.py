#!/usr/bin/env python3
"""Run the hosted UI suite or compare timeline implementations in one isolated Release build over SSH."""
from datetime import datetime, timezone
import hashlib
import json
import math
import io
import os
from pathlib import Path
import re
import statistics
import subprocess
import tarfile
import sys

REMOTE = r"""
set -eu
export PATH="$HOME/.local/bin:$PATH:/opt/homebrew/bin"
export LC_ALL=en_US.UTF-8
work=$(mktemp -d /tmp/drakar-bench.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
cd "$work"
tar -xzf -
if [ "${reuse_build:-0}" = 1 ]; then
    # A stable path keeps Xcode's incremental state. Compare by content, since the
    # archive carries no dates. Only the holder of the benchmark lock may use it.
    tree="$HOME/Library/Caches/drakar-bench-tree"
    mkdir -p "$tree"
    rsync -rc --delete --exclude=/.build --exclude=/Vendor "$work"/ "$tree"/
    cd "$tree"
fi
sysctl -n machdep.cpu.brand_string
sw_vers -productVersion
swift --version

wait_idle() {
    i=$1
    tries=0
    while :; do
        idle=$(top -l 3 -n 0 | awk '/CPU usage/ {sub(/%/, "", $7); print $7}' | tail -2)
        if echo "$idle" | awk '$1+0 >= 90 {n++} END {exit n != 2}'; then break; fi
        tries=$((tries+1))
        if [ "$tries" -ge 100 ]; then echo "Host too busy for round $i" >&2; exit 1; fi
        sleep 1
    done
    echo "Round $i idle=$(echo "$idle" | xargs)"
}
"""

DESKTOP = r"""
[ "$(stat -f %Su /dev/console)" = "$(id -un)" ] || { echo "No active desktop" >&2; exit 1; }
check_desktop() {
    if ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes'; then
        echo "Desktop locked; skipping visible-window measurements" >&2
        exit 1
    fi
}
check_desktop
caffeinate -d -w "$$" </dev/null >/dev/null 2>&1 &
"""

UI = DESKTOP + r"""
make sparkle >&2
bench() {
    TEST_RUNNER_DRAKAR_BENCH=1 xcodebuild "$1" -skipPackagePluginValidation \
        -project Drakar.xcodeproj -scheme Drakar -configuration Release ENABLE_TESTABILITY=YES \
        -destination platform=macOS -derivedDataPath .build/bench CURRENT_PROJECT_VERSION=1 ONLY_ACTIVE_ARCH=YES ENABLE_HARDENED_RUNTIME=NO CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
        -only-testing:DrakarTests/SessionStreamingBench > "$work/log" 2>&1 ||
        { grep -E 'error:|failed|BENCH' "$work/log" >&2; tail -20 "$work/log" >&2; exit 1; }
}
bench build-for-testing
# Xcode writes Main Thread Checker and Thread Performance Checker into the test launch,
# in Release too. The app a person runs has neither. Arms that ask for it launch without.
products=.build/bench/Build/Products
rm -f "$products/unchecked.xctestrun"
plutil -convert xml1 -o "$work/run.xml" "$(ls "$products"/*.xctestrun)"
sed -e 's#:[^:<]*/libMainThreadChecker.dylib##g' -e 's#:/usr/lib/libRPAC.dylib##g' \
    -e 's#<string>/usr/lib/libRPAC.dylib</string>#<string></string>#g' \
    "$work/run.xml" > "$products/unchecked.xctestrun"
if grep -qE 'libMainThreadChecker|libRPAC' "$products/unchecked.xctestrun"; then
    echo "Could not remove the runtime checkers" >&2; exit 1
fi
if [ -f MetalProbe.swift ]; then
    export TEST_RUNNER_DRAKAR_NATIVE=1
    swiftc -O -swift-version 6 -parse-as-library MetalProbe.swift -o probe
fi
sleep 15
for mode in UI_MODES; do
    wait_idle "$mode"
    check_desktop
    case "$mode" in
      native|early|independent|immediate)
        ./probe "$mode" "$width" "$height" "$scale" || echo "BENCH probe failed $?"
        continue ;;
    esac
    export TEST_RUNNER_DRAKAR_CANVAS="${mode%-baseline}"
    export TEST_RUNNER_DRAKAR_PRESENT="$mode"
    export TEST_RUNNER_DRAKAR_STAGGER=STAGGER_FLAG
    case "$mode" in
      multi-*|fixed-*|shell-*)
        export TEST_RUNNER_DRAKAR_PRODUCER="${mode%%-*}"
        export TEST_RUNNER_DRAKAR_CANVAS="${mode#*-}"
        case "$mode" in *-overlay|*-ahead|*-detached) export TEST_RUNNER_DRAKAR_CANVAS=atlas ;; esac ;;
      wheelTxn2|wheelTxn3|wheelDirect2|wheelDirect3|wheelTxn|wheelDirect|wheelTxnFree|wheelDirectFree|wheelDirect4Free|wheelDirect8Free|wheelDirectTargetFree|wheelDirectEarlyFree|wheelUnchecked|wheelBare|wheelLazy|wheelCovered|wheelFlat|wheelQuiet|wheelEdge|wheelDirectional|wheelOverscan|wheelFast|wheelControl|displayOnly|flushOnly|translated|fixed|moving|flush|whole|rebuild|profile|hosted|automatic|eager|split|geometry|reuseRows|uncachedRows|twoFlush|firstFlush|scrollFlush|leadIn) export TEST_RUNNER_DRAKAR_CANVAS=atlas ;;
    esac
    case "$mode" in
      *-baseline) export TEST_RUNNER_DRAKAR_JUMP_BASELINE=1 ;;
      *) export TEST_RUNNER_DRAKAR_JUMP_BASELINE=0 ;;
    esac
    checked=1
    case "$mode" in
      wheelUnchecked|wheelBare|wheelLazy|wheelCovered|wheelFlat|*-overlay|*-ahead|*-detached) checked=0 ;;
    esac
    if [ "$mode" = profile ] || [ "${wheel_trace:-0}" = 1 ]; then
        trace_dir=$(mktemp -d /tmp/drakar-profile.XXXXXXXX)
        echo "Trace $trace_dir"
        export TEST_RUNNER_DRAKAR_PROFILE_PID="$work/host.pid"
        bench test-without-building &
        test_job=$!
        for attempt in $(seq 1 120); do
            [ -s "$work/host.pid" ] && break
            sleep 0.25
        done
        pid=$(cat "$work/host.pid")
        case "$pid" in ""|*[!0-9]*) exit 1 ;; esac
        xcrun xctrace record --template "Time Profiler" --instrument "Points of Interest" \
            --attach "$pid" --time-limit 21s --output "$trace_dir/Jump.trace" >&2
        wait "$test_job"
    elif [ "$checked" = 0 ]; then
        TEST_RUNNER_DRAKAR_BENCH=1 xcodebuild test-without-building -xctestrun "$products/unchecked.xctestrun" \
            -destination platform=macOS -only-testing:DrakarTests/SessionStreamingBench > "$work/log" 2>&1 ||
            { grep -E 'error:|failed|BENCH' "$work/log" >&2; tail -20 "$work/log" >&2; exit 1; }
    else
        bench test-without-building
    fi
    if [ -f MetalProbe.swift ]; then
        read -r width height scale rate <<< "$(awk '/BENCH viewport / {print $(NF-3),$(NF-2),$(NF-1),$NF}' "$work/log")"
    fi
    grep 'BENCH ' "$work/log" || { tail -30 "$work/log" >&2; exit 1; }
done
"""

TIMELINE = r"""
cd DrakarKit
export DRAKAR_BENCH=1
run() {
    swift test -c release --skip-build --filter bodyDerivationCost > "$work/log" 2>&1 ||
        { cat "$work/log" >&2; exit 1; }
    grep 'BENCH body:' "$work/log"
}
swift test -c release --filter bodyDerivationCost >&2
sleep 15
for i in 1 2 3 4 5 6 7 8; do
    wait_idle "$i"
    export DRAKAR_BENCH_REVERSE=$(((i+1)%2))
    run
done
"""


def presentation_samples(output, expected=20, *, eager=None, split=None, geometry=None, reuse_rows=None, dispatch=False):
    blocks = re.findall(r"BENCH paced begin(.*?)BENCH paced end", output, re.S)
    if len(blocks) != 1:
        raise ValueError("expected one paced run")
    paced = blocks[0]
    requests = re.findall(r"BENCH paced request (\d+\.\d+)", paced)
    if len(requests) != expected or len(set(requests)) != expected:
        raise ValueError(f"expected {expected} unique paced requests")
    first = min(map(float, requests))
    # A previous burst drawable can report its drop during the paced run.
    # Only exclude callbacks provably older than the earliest paced request.
    frames = re.findall(r"BENCH atlas frame ([0-9.]+) ([^\n]+)", paced)
    older = sum(float(key) < first for key, _ in frames)
    current = [(key, line) for key, line in frames if float(key) >= first]
    if sorted(key for key, _ in current) != sorted(requests) or "BENCH atlas extra submission" in paced:
        raise ValueError("unexpected submissions or mismatched paced requests")
    markers = {"eager": eager, "split": split, "geometry": geometry}
    for name, want in markers.items():
        if want is not None and any(not re.search(rf"\b{name}={int(want)}\b", line) for _, line in current):
            raise ValueError(f"unexpected or missing {name} display marker")
    retries = [key for key in re.findall(r"BENCH atlas retry ([0-9.]+)", paced) if float(key) >= first]
    # A retried jump draws twice, so its timing is not comparable between the two paths.
    for name in ("split", "geometry"):
        if markers[name] is not None and retries:
            raise ValueError(f"retry during {name} comparison")
    if reuse_rows is not None and retries:
        raise ValueError("retry during row comparison")
    if set(retries) - set(requests):
        raise ValueError("unmatched retry")
    if any(not re.search(r"present=[0-9.]+ms coalesced=1\b", line) for _, line in current):
        raise ValueError("dropped or merged paced presentation")
    def samples(name):
        values = [float(m[1]) for _, line in current if (m := re.search(rf"\b{name}=([0-9.]+)ms", line))]
        if len(values) != len(requests):
            raise ValueError(f"incomplete {name} timing")
        return sorted(values)
    metrics = {name: samples(name) for name in ("draw", "post", "present")}
    # Older builds print no submit= field; once one frame has it, every frame must.
    if any(re.search(r"\bsubmit=", line) for _, line in current):
        metrics["submit"] = samples("submit")
    if dispatch:
        events = re.findall(r"BENCH dispatch (\d+\.\d+) (\d+\.\d+) (\d+\.\d+) (\d+)", paced)
        if [e[0] for e in events] != requests or len({e[3] for e in events}) != 1:
            raise ValueError("missing phase reference or mismatched dispatch events")
        frames_by_key = dict(current)
        metrics.update(dispatch=[], ready=[], phase=[], grid_error=[], phase_latency=[], refresh=[])
        previous = None
        for key, received, reference, rate in events:
            anchor, hz = float(reference), int(rate)
            if hz <= 0 or (previous is not None and abs(anchor - previous) > 0.000003):
                raise ValueError("inconsistent presentation anchor")
            line = frames_by_key[key]
            present = float(re.search(r"\bpresent=([0-9.]+)ms", line)[1])
            post = float(re.search(r"\bpost=([0-9.]+)ms", line)[1])
            ready = present - post
            delay = (float(received) - float(key)) * 1000
            if float(key) <= anchor or not 0 <= delay <= ready or post <= 0:
                raise ValueError("invalid dispatch timing")
            metrics["dispatch"].append(delay)
            metrics["ready"].append(ready)
            cycles = (float(key) - anchor) * hz
            previous = float(key) + present / 1000
            metrics["phase"].append(int((cycles % 1) * 8))
            metrics["phase_latency"].append(present)
            shown = cycles + present * hz / 1000
            metrics["refresh"].append(round(shown) - int(cycles))
            error = abs(shown - round(shown))
            if error > 0.125:
                raise ValueError("presentation off nominal refresh grid")
            metrics["grid_error"].append(error * 1000 / hz)
    if "BENCH tile " in paced:
        tiles = re.findall(r"BENCH tile ([0-9.]+) mount=([0-9.]+) layout=([0-9.]+) notify=([0-9.]+) total=([0-9.]+)", paced)
        if sorted(t[0] for t in tiles) != sorted(requests):
            raise ValueError("unmatched tiling samples")
        draws = {key: float(re.search(r"\bdraw=([0-9.]+)ms", line)[1]) for key, line in current}
        for i, stage in enumerate(("mount", "layout", "notify", "total"), 1):
            metrics[stage] = [float(t[i]) for t in tiles]
        metrics["wait"] = [draws[t[0]] - float(t[4]) for t in tiles]
    if reuse_rows is not None:
        counts = re.findall(r"BENCH tile ([0-9.]+) [^\n]*?rows=(\d+) swaps=(\d+)\b", paced)
        if sorted(key for key, _, _ in counts) != sorted(requests):
            raise ValueError("missing row counters")
        metrics["swaps"] = [int(n) for _, _, n in counts]
        metrics["rows"] = [int(n) for _, n, _ in counts]
        if any((count > 0) != reuse_rows for count in metrics["swaps"]):
            raise ValueError("unexpected row exchanges")
    if expected == 100:
        gaps = re.findall(r"BENCH gap ([0-9.]+) elapsed=([0-9.]+) cpu=([0-9.]+)", paced)
        if [key for key, _, _ in gaps] != requests:
            raise ValueError("unmatched or out-of-order CanvasWait intervals")
        metrics["elapsed"] = [float(wall) for _, wall, _ in gaps]
        metrics["cpu"] = [float(cpu) for _, _, cpu in gaps]
    return metrics, len(set(retries)), len(retries), older


def summarize_rounds(mode, rounds):
    def pooled(name):
        return sorted(value for metrics, *_ in rounds for value in metrics[name])

    shown = pooled("present")
    retried, retries, older = (sum(values) for values in list(zip(*rounds))[1:])
    # Each round contains a multiple of ten validated requests. Use nearest-rank p90.
    p90 = shown[len(shown) * 9 // 10 - 1]
    lines = []
    if "elapsed" in rounds[0][0]:
        metrics = rounds[0][0]
        for direction, section in (("all", slice(None)), ("top", slice(0, None, 2)),
                                   ("bottom", slice(1, None, 2))):
            wall, cpu = metrics["elapsed"][section], metrics["cpu"][section]
            lines.append(f"Instrumented {direction}: median {statistics.median(wall):.3f} ms elapsed, "
                         f"{statistics.median(cpu):.3f} ms CPU; totals {sum(wall):.2f} / {sum(cpu):.2f} ms")
    if all("wait" in metrics for metrics, *_ in rounds):
        stages = ("mount", "layout", "notify", "total", "wait")
        lines.append(f"{mode} median ms " + " ".join(
            f"{stage}={statistics.median(pooled(stage)):.3f}" for stage in stages))
    if all("dispatch" in metrics for metrics, *_ in rounds):
        buckets = [[] for _ in range(8)]
        for metrics, *_ in rounds:
            for phase, latency in zip(metrics["phase"], metrics["phase_latency"], strict=True):
                buckets[phase].append(latency)
        middle = [n for metrics, *_ in rounds
                  for phase, n in zip(metrics["phase"], metrics["refresh"], strict=True)
                  if phase in (3, 4)]
        if middle:
            late = sum(n >= 4 for n in pooled("refresh"))
            lines.append(f"{mode} middle two bins within two refreshes {sum(n <= 2 for n in middle)}/{len(middle)}, "
                         f"all phases fourth refresh or later {late}/{len(shown)}")
        bins = list(map(len, buckets))
        if len(rounds) > 1 and not all(bins):
            raise ValueError("incomplete pooled phase coverage")
        medians = [round(statistics.median(bucket), 2) if bucket else None for bucket in buckets]
        lines.append(f"{mode} presentation median ms by phase {medians}")
        lines.append(f"{mode} window to responder median {statistics.median(pooled('dispatch')):.3f} ms, "
                     f"request to submission {statistics.median(pooled('ready')):.3f} ms, "
                     f"phase bins {bins}, max grid deviation {max(pooled('grid_error')):.3f} ms")
    if all("swaps" in metrics for metrics, *_ in rounds):
        lines.append(f"{mode} exchanged {sum(pooled('swaps'))} rows, {sum(pooled('rows'))} tiled rows")
    lines.append(f"{mode} retried {retried}/{len(shown)} jumps, {retries} retries, {older} late burst callbacks")
    if all("submit" in metrics for metrics, *_ in rounds):
        lines.append(f"{mode} submit median {statistics.median(pooled('submit')):.3f} ms")
    return lines + [
        f"{mode} median to first draw {statistics.median(pooled('draw')):.2f} ms, "
        f"last submission to presentation {statistics.median(pooled('post')):.2f} ms",
        f"{mode} request to presentation median {statistics.median(shown):.2f} ms, p90 {p90:.2f} ms",
    ]


SCROLL_MODES = ["standard", "atlas", "atlas", "standard", "atlas", "standard", "standard", "atlas"]
# Balanced Latin square: each variant occupies each run position once.
SCHEDULE_MODES = ["atlas", "firstFlush", "leadIn", "scrollFlush",
                  "firstFlush", "scrollFlush", "atlas", "leadIn",
                  "scrollFlush", "leadIn", "firstFlush", "atlas",
                  "leadIn", "atlas", "scrollFlush", "firstFlush"]
SCROLL_TICKS = 240
SCROLL_DISTANCE = 2880
SCROLL_INTS = ("ticks", "history", "longTicks", "submitted", "shown", "dropped")
SCROLL_NUMBERS = ("hz", "width", "height", "scale", "distance", "elapsed", "mainMS", "cpuMS", "peakMiB", "p90MS")
SCROLL_KEYS = {"renderer", *SCROLL_INTS, *SCROLL_NUMBERS}
SCROLL_CONFLICTS = ("--native", "--timing", "--profile", "--indicator", "--sizing", "--eager", "--split",
                    "--dispatch", "--geometry", "--reuse-rows", "--predraw", "--presentation", "--jumps",
                    "--canvas", "--atlas-only")


def parse_scroll(text, mode):
    """Validate one round's single `BENCH scroll {json}` line and return its fields."""
    if mode not in ("standard", "atlas", "retained", "hybrid"):
        raise ValueError(f"unknown scroll renderer {mode}")
    if re.search(r"BENCH (?:suspended|resumed) .*measured=true", text):
        raise ValueError("transcript suspended during measurement")
    if "BENCH atlas fallback" in text:
        reasons = re.findall(r"BENCH failure reason=(\w+) surface=\w+ measured=true", text)
        raise ValueError("atlas fell back to CPU during measurement" + (" " + ", ".join(reasons) if reasons else ""))
    lines = re.findall(r"BENCH scroll(.*)", text)
    if len(lines) != 1:
        raise ValueError(f"expected one BENCH scroll line, found {len(lines)}")
    if not lines[0].startswith(" "):
        raise ValueError("malformed BENCH scroll line")

    def reject(constant):
        raise ValueError(f"non-finite value {constant}")

    try:
        result = json.loads(lines[0], parse_constant=reject)
    except json.JSONDecodeError as error:
        raise ValueError(f"BENCH scroll is not one JSON object: {error.msg}") from None
    if not isinstance(result, dict):
        raise ValueError("BENCH scroll is not a JSON object")
    if set(result) != SCROLL_KEYS:
        missing, extra = SCROLL_KEYS - set(result), set(result) - SCROLL_KEYS
        raise ValueError(f"BENCH scroll keys: missing {sorted(missing)}, unexpected {sorted(extra)}")
    if result["renderer"] != mode:
        raise ValueError(f"{mode} round reported renderer {result['renderer']!r}")
    for key in SCROLL_INTS:
        if type(result[key]) is not int or result[key] < 0:
            raise ValueError(f"{key} is not a non-negative integer")
    for key in SCROLL_NUMBERS:
        if type(result[key]) not in (int, float) or not math.isfinite(result[key]) or result[key] < 0:
            raise ValueError(f"{key} is not a non-negative number")
    for key in ("hz", "width", "height", "scale", "elapsed", "peakMiB", "history"):
        if result[key] <= 0:
            raise ValueError(f"{key} is not positive")
    if result["ticks"] != SCROLL_TICKS:
        raise ValueError(f"ticks {result['ticks']}, expected {SCROLL_TICKS}")
    if not (result["distance"] > 0 and abs(result["distance"] - SCROLL_DISTANCE) <= SCROLL_DISTANCE * 0.02):
        raise ValueError(f"distance {result['distance']} pt, expected {SCROLL_DISTANCE} pt ±2%")
    if result["elapsed"] * result["hz"] < SCROLL_TICKS - 2 or result["mainMS"] > result["cpuMS"] + 1:
        raise ValueError("inconsistent scroll timing")
    if result["elapsed"] * result["hz"] > SCROLL_TICKS * 1.5:
        raise ValueError("cadence below two-thirds of nominal refresh")
    if result["longTicks"] > result["ticks"]:
        raise ValueError("more long ticks than ticks")
    counts = result["submitted"], result["shown"], result["dropped"]
    if mode != "atlas" and any(counts):
        raise ValueError(f"{mode} round submitted/shown/dropped {counts}, expected none")
    if mode == "hybrid":
        live = re.findall(r"BENCH hybrid live=(\d+) shown=(\d+) dropped=(\d+)", text)
        if len(live) != 1:
            raise ValueError("missing hybrid streaming submissions")
        submitted, shown, dropped = map(int, live[0])
        if shown < 2 or shown + dropped != submitted:
            raise ValueError("inconsistent hybrid streaming presentations")
    if mode in ("retained", "hybrid"):
        strips = re.findall(r"BENCH strips draws=(\d+) hits=(\d+) bytes=(\d+) cachedTicks=(\d+)", text)
        if len(strips) != 1:
            raise ValueError("missing or duplicate strip counters")
        draws, hits, size, cached = map(int, strips[0])
        if size == 0 or draws + hits == 0 or cached > SCROLL_TICKS or draws < SCROLL_TICKS - cached:
            raise ValueError("inconsistent strip activity during sweep")
    if mode == "atlas" and not (result["shown"] > 0 and result["submitted"] == result["shown"] + result["dropped"]):
        raise ValueError(f"atlas submitted/shown/dropped {counts} do not add up")
    return result


def buffer_summary(text, mode, result):
    buffers = re.findall(r"(?m)^BENCH buffers hits=(\d+) submitted=(\d+)$", text)
    if len(buffers) != 1:
        raise ValueError("missing or duplicate buffer counters")
    hit, sent = map(int, buffers[0])
    if sent != result["submitted"] or hit > sent or (hit > 0) != (mode == "translated"):
        raise ValueError("inconsistent viewport reuse")
    return f"buffer hits {hit}/{sent}"


def validate_row_cache(text, mode):
    hits = re.findall(r"BENCH row-cache enabled=(true|false) hits=(\d+) total=(\d+)", text)
    expected = mode == "atlas"
    if len(hits) != 1 or (hits[0][0] == "true") != expected or (int(hits[0][1]) > 0) != expected:
        raise ValueError(f"row cache evidence mismatched for {mode}: {hits}")
    count, total = map(int, hits[0][1:])
    if total <= 0 or count > total or text.count("BENCH recovery presented") != 1:
        raise ValueError("invalid row total or missing visibility recovery")
    return count, total


def summarize_frames(text, result, mode=None):
    """Match records by submission order, even when GPU callbacks finish out of order."""
    records = [json.loads(line) for line in re.findall(r"BENCH render (.*)", text)]
    times = re.findall(r"BENCH intervals (.*)", text)
    for attempt in records:
        if isinstance(attempt, dict) and "failure" in attempt:
            raise ValueError(f"attempt {attempt.get('id')} tick {attempt.get('tick')} failed: {attempt['failure']}")
    if len(records) != result["submitted"] or len(times) != 1:
        raise ValueError("incomplete frame trace")
    intervals = json.loads(times[0])

    def duration(value):
        return type(value) in (float, int) and math.isfinite(value) and value >= 0

    if not isinstance(intervals, list) or len(intervals) != result["ticks"] or not all(map(duration, intervals)):
        raise ValueError("invalid driver intervals")
    stages = ("acquireMS", "geometryMS", "encodeMS", "scheduleMS", "gpuMS", "presentationMS")
    drops = []
    for index, frame in enumerate(records, 1):
        if not isinstance(frame, dict) or type(frame.get("id")) is not int or frame["id"] != index:
            raise ValueError(f"invalid frame sequence at {index}")
        tick = frame.get("tick")
        if type(tick) is not int or not 1 <= tick <= len(intervals):
            raise ValueError(f"invalid tick at {index}")
        if type(frame.get("retry")) is not int or frame["retry"] < 0:
            raise ValueError(f"invalid retry at {index}")
        if ("failure" in frame or frame.get("committed") is not True or frame.get("completed") is not True
                or type(frame.get("dropped")) is not bool):
            raise ValueError(f"failed or incomplete frame {index}: {frame.get('failure')}")
        for key in stages:
            if key == "scheduleMS" and mode in DIRECT_MODES:
                if key in frame:
                    raise ValueError("unexpected transaction wait on direct presentation")
                continue
            if key == "gpuMS" and key not in frame:
                continue
            if key == "presentationMS" and frame["dropped"] and key not in frame:
                continue
            if not duration(frame.get(key)):
                raise ValueError(f"invalid {key} at {index}")
        if frame["dropped"]:
            if "presentedTime" in frame or "presentationMS" in frame:
                raise ValueError("drop has a presentation timestamp")
            drops.append(frame)
        elif not duration(frame.get("presentedTime")) or not frame["presentedTime"]:
            raise ValueError("missing presentation timestamp")
    if len(drops) != result["dropped"]:
        raise ValueError("drop total disagrees with trace")
    missing = sorted(set(range(1, len(intervals) + 1)) - {row["tick"] for row in records})
    lines = [f"unsubmitted ticks={missing} retries={sum(row['retry'] > 0 for row in records)}"]
    for key in stages:
        values = sorted(frame[key] for frame in records if key in frame)
        if values:
            p95 = values[math.ceil(0.95 * len(values)) - 1]
            lines.append(f"{key} n={len(values)} median={statistics.median(values):.3f} p95={p95:.3f}")
    for frame in drops:
        i = frame["id"] - 1
        tick = frame["tick"]
        before = records[i - 1].get("presentedTime") if i else None
        after = records[i + 1].get("presentedTime") if i + 1 < len(records) else None
        gap = f"{(after - before) * 1000:.3f}" if before and after else "unavailable"
        lines.append(f"drop id={i+1} tick={tick} retry={frame['retry']} "
                     f"nextCallbackMS={intervals[tick-1]:.3f} neighbourGapMS={gap}")
    return lines


def summarize_scroll(rounds):
    """Report scroll rounds as (number, mode, result); return (lines, problems)."""
    lines, problems = [], []
    for key in ("hz", "scale", "history", "width", "height"):
        values = {result[key] for _, _, result in rounds}
        if len(values) > 1:
            problems.append(f"scroll {key} differs between rounds: {sorted(values)}")
    for number, mode, r in rounds:
        lines.append(f"{number} {mode} scroll {r['width']:g}x{r['height']:g}@{r['scale']:g}x {r['hz']:g} Hz "
                     f"history {r['history']}: {r['distance']:g} pt in {r['elapsed']:.3f} s, "
                     f"main {r['mainMS']:.1f} ms, CPU {r['cpuMS']:.1f} ms ({r['cpuMS'] / r['elapsed']:.1f} ms/s), "
                     f"process-lifetime peak RSS {r['peakMiB']:.1f} MiB, {r['longTicks']} long ticks, p90 {r['p90MS']:.2f} ms, "
                     f"submitted/shown/dropped {r['submitted']}/{r['shown']}/{r['dropped']}")
    viewports = sorted({f"{r['width']:g}x{r['height']:g}@{r['scale']:g}x" for _, _, r in rounds})
    lines.append(f"Scroll viewports {', '.join(viewports)}")
    for mode in dict.fromkeys(mode for _, mode, _ in rounds):
        group = [r for _, m, r in rounds if m == mode]

        def median(key):
            return statistics.median(r[key] for r in group)

        def total(key):
            return sum(r[key] for r in group)

        lines.append(
            f"Pooled {mode} scroll ({len(group)} rounds) median elapsed {median('elapsed'):.3f} s, "
            f"main {median('mainMS'):.1f} ms, CPU {median('cpuMS'):.1f} ms, "
            f"CPU {statistics.median(r['cpuMS'] / r['elapsed'] for r in group):.1f} ms/s, "
            f"process-lifetime peak RSS {median('peakMiB'):.1f} MiB, p90 interval {median('p90MS'):.2f} ms, "
            f"distance {median('distance'):g} pt; totals {total('longTicks')} long ticks, "
            f"submitted/shown/dropped {total('submitted')}/{total('shown')}/{total('dropped')}")
    return lines, problems


PACED = {"wheelDirect4Free": 4, "wheelDirect8Free": 8}
TIMED = {"wheelDirectTargetFree": 0, "wheelDirectEarlyFree": 4}
DIRECT_MODES = ("wheelDirect2", "wheelDirect3", "wheelDirect", "wheelDirectFree", *PACED, *TIMED)
LAYER_MODES = [{"atlas": "wheelTxn", "firstFlush": "wheelDirect",
                "leadIn": "wheelTxnFree", "scrollFlush": "wheelDirectFree"}[m]
               for m in SCHEDULE_MODES]
PACE_MODES = [{"wheelDirect": "wheelDirect4Free", "wheelTxnFree": "wheelDirect8Free"}.get(m, m)
              for m in LAYER_MODES]
TIME_MODES = [{"wheelDirect": "wheelDirectTargetFree", "wheelTxnFree": "wheelDirectEarlyFree"}.get(m, m)
              for m in LAYER_MODES]
DEPTH_MODES = [{"wheelTxn": "wheelTxn3", "wheelDirect": "wheelDirect2",
                "wheelTxnFree": "wheelTxn2", "wheelDirectFree": "wheelDirect3"}[m]
               for m in LAYER_MODES]
PROBE_MODES = set(LAYER_MODES + PACE_MODES + TIME_MODES + DEPTH_MODES)
WHEEL_MODES = ["wheelFast" if m == "standard" else "wheelControl" for m in SCROLL_MODES]
OVERSCAN_MODES = ["wheelOverscan" if m == "wheelFast" else m for m in WHEEL_MODES]
DIRECTION_MODES = ["wheelDirectional" if m == "wheelControl" else m for m in OVERSCAN_MODES]
EDGE_MODES = ["wheelEdge" if m == "wheelOverscan" else m for m in DIRECTION_MODES]
CPU_MODES = ["wheelQuiet" if m == "wheelOverscan" else m for m in DIRECTION_MODES]
ISOLATE_ARMS = ["wheelDirectional", "wheelUnchecked", "wheelCovered", "wheelFlat", "wheelBare", "wheelLazy"]
# Every arm runs four times at the same mean position, half of them in reverse order.
ISOLATE_MODES = (ISOLATE_ARMS + ISOLATE_ARMS[::-1]
                 + ISOLATE_ARMS[3:] + ISOLATE_ARMS[:3] + ISOLATE_ARMS[2::-1] + ISOLATE_ARMS[:2:-1])
# Rows in the view tree or not: eight rounds each at the same mean position.
ROW_MODES = ["wheelCovered", "wheelFlat", "wheelFlat", "wheelCovered",
             "wheelFlat", "wheelCovered", "wheelCovered", "wheelFlat"] * 2
CACHED = set(DIRECTION_MODES + EDGE_MODES + CPU_MODES + ISOLATE_MODES)
CPU_PROBES = (CPU_MODES, ISOLATE_MODES, ROW_MODES)
BOUNDARY_MODES = [{"firstFlush": "displayOnly", "leadIn": "flushOnly",
                   "scrollFlush": "twoFlush"}.get(m, m) for m in SCHEDULE_MODES]


def schedule_round(text, mode, boundary=False):
    """Report the first visible scroll response separately from steady callback latency."""
    result = parse_scroll(text, "atlas")
    summarize_frames(text, result, mode)
    measured_lead = None
    if mode in PROBE_MODES:
        if mode in DEPTH_MODES and re.findall(r"BENCH drawableLimit (.*)", text) != [mode[-1]]:
            raise ValueError("unexpected drawable limit")
        if mode in PACED:
            evidence = re.findall(r"BENCH pacing (.*)", text)
            if len(evidence) != 1 or not evidence[0].startswith(f"lead={PACED[mode]} samples=240 overruns=0 median="):
                raise ValueError("invalid pacing evidence")
            measured_lead = float(evidence[0].split("median=")[1])
            if not abs(measured_lead - PACED[mode]) <= 1.5:
                raise ValueError("wheel delivery outside pacing tolerance")
        txn = "false" if mode in DIRECT_MODES else "true"
        sync = "false" if mode.endswith("Free") else "true"
        if re.findall(r"BENCH layer (.*)", text) != [f"transaction={txn} sync={sync}"]:
            raise ValueError("unexpected layer configuration")
    wheel = mode in CACHED or mode in WHEEL_MODES or mode in PROBE_MODES
    if wheel:
        expected = "[]" if mode in CACHED or mode == "wheelControl" else "[1, 2]"
        if re.findall(r"BENCH wheel (.*)", text) != [f"moves=240 ticks={expected}"]:
            raise ValueError("invalid wheel movement or acceleration ticks")
    lead, flush = (0, 2) if mode in PROBE_MODES else {**dict.fromkeys(ISOLATE_MODES, (0, 0)), "wheelQuiet": (0, 0), "wheelEdge": (0, 0), "wheelDirectional": (0, 0), "wheelOverscan": (0, 0), "wheelControl": (0, 0), "wheelFast": (0, 2), "displayOnly": (0, 0), "flushOnly": (0, 2), "atlas": (0, 0), "firstFlush": (0, 1), "twoFlush": (0, 2),
                   "scrollFlush": (0, SCROLL_TICKS), "leadIn": (8, 0)}[mode]
    if re.findall(r"BENCH schedule (.*)", text) != [f"{mode} lead={lead} flushes={flush}"]:
        raise ValueError(f"schedule mismatch for {mode}")

    def series(name, count):
        rows = re.findall(rf"BENCH {name} (.*)", text)
        if len(rows) != 1:
            raise ValueError(f"missing or duplicate {name}")
        values = json.loads(rows[0])
        if not isinstance(values, list) or len(values) != count or not all(
                type(v) in (float, int) and math.isfinite(v) and v > 0 for v in values):
            raise ValueError(f"invalid {name}")
        return values

    callbacks = series("callbacks", SCROLL_TICKS + 1)
    targets = series("targets", SCROLL_TICKS + 1)
    intervals = series("intervals", SCROLL_TICKS)
    for a, b, delta in zip(callbacks, callbacks[1:], intervals):
        if abs((b - a) * 1000 - delta) > 0.001:
            raise ValueError("callback clock mismatch")
    frames = [json.loads(line) for line in re.findall(r"BENCH render (.*)", text)]
    acquire = []
    if mode in DEPTH_MODES:
        for frame in frames:
            value = frame.get("acquireMS")
            if type(value) not in (int, float) or not math.isfinite(value) or value < 0:
                raise ValueError("invalid drawable acquisition time")
            acquire.append(value)
    primary = [f["tick"] for f in frames if not f["retry"]]
    if primary != sorted(set(primary)):
        raise ValueError("duplicate or unordered scroll submissions")
    if mode in TIMED:
        # AtlasSurface records one request per primary draw in frame order.
        requested = series("requests", len(primary))
        if any(not 1 <= tick <= SCROLL_TICKS or
               abs((targets[tick - 1] - request) * 1000 - TIMED[mode]) > 0.001
               for tick, request in zip(primary, requested)):
            raise ValueError("presentation request mismatch")
    elif "BENCH requests " in text:
        raise ValueError("unexpected timed presentation")
    missing = sorted(set(range(1, SCROLL_TICKS + 1)) - set(primary))
    shown = {}
    for frame in frames:
        if frame["dropped"]:
            continue
        tick = frame["tick"]
        when = frame["presentedTime"]
        if (when - callbacks[tick - 1]) * 1000 + 0.001 < frame["presentationMS"]:
            raise ValueError("presentation predates scroll callback")
        shown[tick] = min(when, shown.get(tick, when))
    # Include startup and gaps across drops, never bridge separate runs.
    presented = sorted(f["presentedTime"] for f in frames if not f["dropped"])
    gaps = [(b - a) * result["hz"] for a, b in zip(presented, presented[1:])]
    first = min(shown, key=shown.get)
    # Older captures have callback timestamps but no link-start marker.
    driver = re.findall(r"BENCH driver (.*)", text)
    startup = None
    sync = None
    if driver:
        match = re.fullmatch(r"start=([0-9.]+) synchronous=(\d+)", driver[0])
        if len(driver) != 1 or not match:
            raise ValueError("invalid driver marker")
        start, sync = float(match[1]), int(match[2])
        if not 0 < start <= callbacks[0] or sync > (2 if boundary else flush):
            raise ValueError("inconsistent driver marker")
        startup = (shown[first] - start) * 1000
    if wheel and sync != flush:
        raise ValueError("unexpected synchronous wheel submissions")
    stages = []
    if boundary:
        markers = re.findall(r"(?m)^BENCH boundary (.*)$", text)
        if len(markers) != 1 or sync is None:
            raise ValueError("missing boundary evidence")
        stages = json.loads(markers[0])
        display = int(mode in ("displayOnly", "twoFlush"))
        if not isinstance(stages, list) or len(stages) != 2:
            raise ValueError("expected two boundary ticks")
        for tick, stage in enumerate(stages, 1):
            if (not isinstance(stage, list) or len(stage) != 5 or any(type(v) is not int for v in stage)
                    or stage[:3] != [tick, display, flush // 2] or min(stage[3:]) < 0
                    or (stage[3] and not display) or (stage[4] and not flush)
                    or sum(stage[3:]) > sum(f["tick"] == tick for f in frames)):
                raise ValueError("invalid boundary submission")
        if sync != sum(any(stage[3:]) for stage in stages):
            raise ValueError("boundary counts disagree")
    transition = [(t - callbacks[i - 1]) * 1000 for i, t in shown.items() if 3 <= i <= 5]
    later = [(i, t) for i, t in shown.items() if i != first and (not (boundary or wheel) or i > 5)]
    steady = [(t - callbacks[i - 1]) * 1000 for i, t in later]
    target_ms = [(t - targets[i - 1]) * 1000 for i, t in later]
    refreshes = [round(ms * result["hz"] / 1000) for ms in target_ms]
    phase = [abs(ms - n * 1000 / result["hz"]) for ms, n in zip(target_ms, refreshes)]
    if not steady:
        raise ValueError("no steady presentations")
    return result, dict(first=first, acquire=acquire, measured_lead=measured_lead, gaps=gaps, startup=startup, sync=sync, stages=stages, transition=transition, response=(shown[first] - callbacks[0]) * 1000,
                        steady=steady, refreshes=refreshes, target_ms=target_ms, phase=phase, missing=missing, target=(targets[0] - callbacks[0]) * 1000,
                        dropped=[f["tick"] for f in frames if f["dropped"]])


TWO_FLUSH_MODES = ["twoFlush" if mode == "leadIn" else mode for mode in SCHEDULE_MODES]


def isolation(body):
    """(bare, clip synchronizations, covered moves, attached rows) of one round."""
    found = re.findall(r"(?m)^BENCH isolation bare=([01]) syncs=(\d+) covered=(\d+) rows=(\d+)$", body)
    if len(found) != 1:
        raise ValueError("missing or duplicate isolation evidence")
    return tuple(map(int, found[0]))


def isolation_evidence(body, mode):
    """Each arm must prove its condition held. A silent no-op would read as a null result."""
    census = re.findall(r"(?m)^BENCH census mainChecker=([01]) performanceChecker=([01]) (views=\d+ hidden=\d+ hosting=(\d+) .*)$", body)
    bare, syncs, covered, rows = isolation(body)
    if len(census) != 1:
        raise ValueError(f"{mode} missing or duplicate isolation evidence")
    main, performance, description, hosting = census[0]
    if {main, performance} != {"1" if mode == "wheelDirectional" else "0"}:
        raise ValueError(f"{mode} unexpected runtime checkers {main} {performance}")
    if (rows == 0) != (mode == "wheelFlat"):
        raise ValueError(f"{mode} unexpected attached rows {rows}")
    if bare != (mode == "wheelBare") or (mode == "wheelBare") != (hosting == "0"):
        raise ValueError(f"{mode} unexpected window")
    if (0 < syncs < SCROLL_TICKS) != (mode == "wheelLazy"):
        raise ValueError(f"{mode} unexpected clip synchronizations {syncs}")
    if (0 < covered < SCROLL_TICKS) != (mode in ("wheelCovered", "wheelFlat")):
        raise ValueError(f"{mode} unexpected covered moves {covered}")
    return f"checkers={main}{performance} {description} syncs={syncs} covered={covered} rows={rows}"


def wheel_cpu_summary(body, mode, result):
    def metrics(pattern):
        matches = re.findall(r"(?m)^BENCH " + pattern + "$", body)
        if len(matches) != 1:
            raise ValueError(f"{mode} missing or duplicate CPU sample")
        return tuple(map(int, matches[0]))

    step, event, wheel = metrics(r"cpu step=(\d+) event=(\d+) wheel=(\d+)")
    calls, tile = metrics(r"tiling calls=(\d+) ns=(\d+) refills=0")
    notified, visible, update = metrics(r"components visible=(\d+) ns=(\d+) update=(\d+)")
    expected, covered = SCROLL_TICKS, 0
    if mode in ("wheelLazy", "wheelCovered", "wheelFlat"):
        _, syncs, covered, _ = isolation(body)
        expected = syncs or SCROLL_TICKS - covered
    # A covered move reports the visible rows without tiling.
    if (calls != expected or notified != (0 if mode == "wheelQuiet" else calls + covered)
            or bool(notified) != bool(visible) or visible > (step if covered else tile) or event + wheel > step
            or not min(event, wheel, tile, update)):
        raise ValueError(f"{mode} inconsistent CPU counters")
    # These are inclusive scopes. Updates and tiling can occur inside dispatch.
    outside = result["mainMS"] - step / 1e6
    return (f"mainMS={result['mainMS']:.3f} stepMS={step/1e6:.3f} outsideStepMS={outside:.3f} "
            f"eventMS={event/1e6:.3f} wheelMS={wheel/1e6:.3f} tileMS={tile/1e6:.3f} "
            f"visibilityPipelineMS={visible/1e6:.3f} updateMS={update/1e6:.3f}")


def schedule_report(output):
    rounds = output.split("Round ")[1:]
    modes = TWO_FLUSH_MODES if any(r.startswith("twoFlush idle=") for r in rounds) else SCHEDULE_MODES
    boundary = any(r.startswith(("displayOnly idle=", "flushOnly idle=")) for r in rounds)
    if any(r.startswith("wheel") for r in rounds):
        modes = LAYER_MODES if any(r.startswith(("wheelTxn", "wheelDirect")) for r in rounds) else WHEEL_MODES
    if any(r.startswith("wheelOverscan ") for r in rounds):
        modes = DIRECTION_MODES if any(r.startswith("wheelDirectional ") for r in rounds) else OVERSCAN_MODES
    if any(r.startswith("wheelQuiet ") for r in rounds):
        modes = CPU_MODES
    if any(r.startswith("wheelEdge ") for r in rounds):
        modes = EDGE_MODES
    if any(r.startswith("wheelUnchecked ") for r in rounds):
        modes = ISOLATE_MODES
    elif any(r.startswith("wheelFlat ") for r in rounds):
        modes = ROW_MODES
    if any(r.startswith(tuple(DEPTH_MODES)) for r in rounds):
        modes = DEPTH_MODES
    if any(r.startswith(tuple(TIMED)) for r in rounds):
        modes = TIME_MODES
    if any(r.startswith(tuple(PACED)) for r in rounds):
        modes = PACE_MODES
    if boundary:
        modes = BOUNDARY_MODES
    if len(rounds) != len(modes):
        raise ValueError("incomplete schedule experiment")
    groups, rows, lines = {}, [], []
    for number, (mode, body) in enumerate(zip(modes, rounds), 1):
        if not body.startswith(mode + " idle="):
            raise ValueError(f"missing {mode} round {number}")
        result, record = schedule_round(body, mode, boundary)
        if modes in (OVERSCAN_MODES, DIRECTION_MODES, EDGE_MODES, *CPU_PROBES):
            expected = ["240"] if mode in CACHED else []
            if re.findall(r"BENCH covered (.*)", body) != expected:
                raise ValueError("invalid overscan geometry coverage")
            if modes in (ISOLATE_MODES, ROW_MODES):
                lines.append(f"{number} {mode} " + isolation_evidence(body, mode))
            if modes in CPU_PROBES:
                lines.append(f"{number} {mode} " + wheel_cpu_summary(body, mode, result))
            if modes is EDGE_MODES:
                metrics = re.findall(r"(?m)^BENCH tiling calls=(\d+) ns=(\d+) refills=(\d+)$", body)
                if len(metrics) != 1:
                    raise ValueError("missing or duplicate tiling metrics")
                calls, ns, refills = map(int, metrics[0])
                expected_refills = result["submitted"] - 1 if mode == "wheelEdge" else 0
                if not calls or not ns or refills != expected_refills or result["submitted"] < 2:
                    raise ValueError("invalid edge refill evidence")
                frames = [json.loads(line) for line in re.findall(r"BENCH render (.*)", body)]
                gpu = [f["gpuMS"] for f in frames if "gpuMS" in f]
                total = f"{sum(gpu):.3f}" if len(gpu) == len(frames) else "unavailable"
                lines.append(f"{number} {mode} refills={refills} tileCalls={calls} tileCPUms={ns / 1e6:.3f} "
                             f"mainCPUms={result['mainMS']:.3f} gpuMS={total}")
            if record["startup"] is None:
                raise ValueError("missing overscan driver")
            lines.append(f"{number} {mode} redraw only: first presented redraw tick={record['first']} "
                         f"from link start ms={record['startup']:.3f} "
                         f"ticks without submission={len(record['missing'])} drops={result['dropped']}")
            rows.append((number, mode, result))
            continue
        rows.append((number, mode, result))
        groups.setdefault(mode, []).append(record)
        if mode in PACED:
            lines.append(f"{number} {mode} median wheel step lead ms={record['measured_lead']:.3f}")
        if record["startup"] is not None:
            lines.append(f"{number} {mode} linkStartToShownMS={record['startup']:.3f} synchronous={record['sync']}")
        lines.append(f"{number} {mode} firstTick={record['first']} responseMS={record['response']:.3f} "
                     f"targetLeadMS={record['target']:.3f} drops={record['dropped']} unsubmitted={record['missing']}")
    _, problems = summarize_scroll(rows)
    if problems:
        raise ValueError(", ".join(problems))
    if modes in (OVERSCAN_MODES, DIRECTION_MODES, EDGE_MODES, *CPU_PROBES):
        return lines + summarize_scroll(rows)[0]
    for mode, records in groups.items():
        first = statistics.median(r["response"] for r in records)
        steady = sorted(ms for r in records for ms in r["steady"])
        p95 = steady[math.ceil(0.95 * len(steady)) - 1]
        hits = sum(r["first"] == 1 for r in records)
        offsets = [offset for r in records for offset in r["refreshes"]]
        distribution = {n: offsets.count(n) for n in sorted(set(offsets))}
        drops = sum(len(r["dropped"]) for r in records)
        missing = sum(len(r["missing"]) for r in records)
        if boundary:
            for index in range(2):
                display, flush = (sum(r["stages"][index][j] for r in records) for j in (3, 4))
                lines.append(f"{mode} tick {index+1} submissions display={display} flush={flush}")
            transition = [v for r in records for v in r["transition"]]
            median = f"{statistics.median(transition):.3f}" if transition else "unavailable"
            lines.append(f"{mode} ticks 3-5 n={len(transition)} medianMS={median}")
        offset_report = f"steady refreshes after target={distribution}"
        if mode in PROBE_MODES:
            if mode in DEPTH_MODES:
                times = sorted(ms for r in records for ms in r["acquire"])
                budget = 1000 / rows[0][2]["hz"]
                lines.append(f"{mode} acquisition ms median={statistics.median(times):.3f} "
                             f"p95={times[math.ceil(.95 * len(times)) - 1]:.3f} "
                             f"p99={times[math.ceil(.99 * len(times)) - 1]:.3f} max={times[-1]:.3f} "
                             f"over budget={sum(ms > budget for ms in times)}/{len(times)}")
            gaps = [gap for r in records for gap in r["gaps"]]
            lines.append(f"{mode} presentation gaps over 1.5 refresh periods "
                         f"{sum(gap > 1.5 for gap in gaps)}/{len(gaps)}")
            target_ms = sorted(ms for r in records for ms in r["target_ms"])
            if mode in TIMED:
                offsets = [ms + TIMED[mode] for ms in target_ms]
                lines.append(f"{mode} steady presentation minus request median {statistics.median(offsets):.3f} ms, "
                             f"over 1 ms early {sum(ms < -1 for ms in offsets)}/{len(offsets)}")
            phase = sorted(ms for r in records for ms in r["phase"])
            tail = math.ceil(.95 * len(phase)) - 1
            offset_report = (f"steady target offset median={statistics.median(target_ms):.3f} ms "
                             f"p95={target_ms[tail]:.3f} ms, nearest nominal refresh "
                             f"absolute residual p95={phase[tail]:.3f} ms")
        lines.append(f"{mode} first tick shown first {hits}/{len(records)}, median response {first:.3f} ms, "
                     f"drops={drops} unsubmitted={missing}, {offset_report}, "
                     f"steady n={len(steady)} callback to shown median {statistics.median(steady):.3f} ms, "
                     f"p95 {p95:.3f} ms")
    return lines


PARITY_MODES = ["hybrid" if mode == "atlas" else mode for mode in SCROLL_MODES]


HISTORY_MODES = ["hybrid" if m == "standard" else m for m in SCROLL_MODES]


def history_summary(rounds):
    """First visits and immediate replay, timed to visibility and synchronous display."""
    if len(rounds) != len(HISTORY_MODES):
        raise ValueError("incomplete history comparison")
    groups = {"hybrid": [], "atlas": []}
    for mode, body in zip(HISTORY_MODES, rounds):
        route = re.findall(r"(?m)^BENCH route (.*)$", body)
        resources = re.findall(r"(?m)^BENCH resources before=(\d+) after=(\d+) gpuDelta=(\d+)$", body)
        if not body.startswith(mode + " idle=") or len(route) != 1 or len(resources) != 1:
            raise ValueError("missing or misplaced history measurements")
        _, marker, navigation = body.partition("BENCH scroll ")
        if not marker or "BENCH route " not in navigation or "BENCH unmeasured surface fallback" in navigation:
            raise ValueError("unverified history navigation")
        times = json.loads(route[0])
        if not isinstance(times, list) or len(times) != 40 or not all(
                type(t) in (float, int) and math.isfinite(t) and t > 0 for t in times):
            raise ValueError("invalid jump timings")
        before, after, gpu = map(int, resources[0])
        if not before or not after:
            raise ValueError("invalid footprint")
        groups[mode].append((times, before, after, gpu))
    lines = []
    for mode, samples in groups.items():
        for label, offset in (("first", 0), ("replay", 20)):
            values = sorted(t for times, *_ in samples for t in times[offset:offset+20])
            lines.append(f"Pooled synchronous {mode} {label} n={len(values)} median {statistics.median(values):.3f} ms "
                         f"p90 {values[math.ceil(.9 * len(values))-1]:.3f} ms")
        before, after, gpu = [statistics.median(column) for column in list(zip(*samples))[1:]]
        gpu_label = f"{gpu:g}" if gpu else "unavailable"
        lines.append(f"Pooled {mode} median footprint {before/2**20:.1f} -> {after/2**20:.1f} MiB, "
                     f"scroll task GPU counter delta {gpu_label} (excludes compositor)")
    return lines


def parity_summary(rounds):
    """Report medians only for a complete balanced workload, after scroll validation."""
    if len(rounds) != len(PARITY_MODES):
        raise ValueError("incomplete parity rounds")
    groups = {"standard": [], "hybrid": []}
    workloads = set()
    for mode, body in zip(PARITY_MODES, rounds):
        if not body.startswith(mode + " idle="):
            raise ValueError("unexpected parity order")
        stream = re.findall(r"(?m)^BENCH streaming: (\d+) tokens over [\d.]+ s, (\d+) entries; "
                            r"main thread [\d.]+ ms \([\d.]+% of a core, ([\d.]+) ms a token\)", body)
        nav = re.findall(r"(?m)^BENCH navigation: (\d+) tab switches median ([\d.]+) ms, [^\n;]+; "
                         r"(\d+) scrolls over [^\n]+?transcript median ([\d.]+) ms, p90 ([\d.]+) ms", body)
        if len(stream) != 1 or len(nav) != 1:
            raise ValueError("missing or duplicate parity measurements")
        tokens, entries, cost = stream[0]
        switches, switch, jumps, jump, p90 = nav[0]
        workloads.add((tokens, entries, switches, jumps))
        groups[mode].append(tuple(map(float, (cost, switch, jump, p90))))
    if len(workloads) != 1:
        raise ValueError("parity workloads differ")
    lines = []
    for mode, samples in groups.items():
        cost, switch, jump, p90 = map(statistics.median, zip(*samples))
        lines.append(f"Pooled {mode} round medians: streaming main {cost:.3f} ms/token, "
                     f"switch {switch:.2f} ms, jump {jump:.2f} ms, jump p90 {p90:.2f} ms")
    return lines


# Every condition has the same mean run position. Alternate which renderer
# starts each producer pair, then run the six cells in reverse.
_PRODUCER_FIRST = ["multi-standard", "fixed-hybrid", "shell-standard",
                   "multi-hybrid", "fixed-standard", "shell-hybrid"]
PRODUCER_MODES = _PRODUCER_FIRST + _PRODUCER_FIRST[::-1]


VIEWPORT_MODES = [mode.replace("-standard", "-atlas") for mode in PRODUCER_MODES]
# Streaming into the viewport with its fixed overlay, drawing ahead, and drawing ahead with
# detached rows. Without checkers, four rounds each at the same mean position.
AHEAD_MODES = ["fixed-" + arm for arm in (
    "overlay", "ahead", "detached", "detached", "ahead", "overlay",
    "ahead", "detached", "overlay", "overlay", "detached", "ahead")]


def producer_summary(rounds, modes=PRODUCER_MODES):
    """Separate producer completion from observing the full displayed model."""
    if len(rounds) != len(modes):
        raise ValueError("incomplete producer comparison")
    groups = {}
    for mode, body in zip(modes, rounds):
        kind, renderer = mode.split("-")
        turns = 6 if kind == "multi" else 1
        if not body.startswith(mode + " idle="):
            raise ValueError("unexpected producer order")
        markers = re.findall(r"(?m)^BENCH producer mode=(\w+) turns=(\d+) writerMS=([\d.]+) observedMS=([\d.]+)", body)
        streams = re.findall(r"(?m)^BENCH streaming: (\d+) tokens over [\d.]+ s, (\d+) entries; "
                             r"main thread (\d+) ms ", body)
        fallbacks = re.findall(r"(?m)^BENCH atlas fallback(.*)$", body)
        if any(not entry.startswith(" surface=indicator reason=") for entry in fallbacks):
            raise ValueError(f"{mode}: transcript or unclassified atlas fallback")
        if len(markers) != 1 or len(streams) != 1:
            raise ValueError(f"{mode}: invalid producer evidence")
        label, count, writer, observed = markers[0]
        tokens, entries, cpu = map(int, streams[0])
        if (label, int(count), tokens, entries) != (kind, turns, 1000, 61 + turns):
            raise ValueError(f"{mode}: workload mismatch")
        start, end = float(writer), float(observed)
        if not (0 < start < 60000 and 0 < end < 60000):
            raise ValueError(f"{mode}: invalid producer times")
        live = re.findall(r"(?m)^BENCH (hybrid|atlas) live=(\d+) shown=(\d+) dropped=(\d+)", body)
        frames = None
        if renderer in ("hybrid", "atlas", "overlay", "ahead", "detached"):
            placement = re.findall(r"(?m)^BENCH placement ahead=([01]) rows=(\d+)$", body)
            if renderer in ("overlay", "ahead", "detached") and (
                    len(placement) != 1 or (placement[0][0] == "1") != (renderer != "overlay")
                    or (placement[0][1] == "0") != (renderer == "detached")):
                raise ValueError(f"{mode}: unproven placement")
            if len(live) != 1 or live[0][0] != ("hybrid" if renderer == "hybrid" else "atlas"):
                raise ValueError(f"missing {renderer} live measurement")
            frames = tuple(map(int, live[0][1:]))
            total, shown, dropped = frames
            if shown < 2 or total != shown + dropped:
                raise ValueError("invalid live counts")
        elif live or fallbacks:
            raise ValueError("unexpected hybrid activity")
        groups.setdefault(mode, []).append((start, end, end - start, cpu / tokens, len(fallbacks), frames))
    lines = []
    for mode, samples in groups.items():
        writer, observed, lag, cost = map(statistics.median, zip(*(s[:4] for s in samples)))
        coverage = ""
        if samples[0][5]:
            scope = "viewport" if not mode.endswith("-hybrid") else "live row"
            counts = ", ".join("/".join(map(str, sample[5])) for sample in samples)
            coverage = f", {scope} submitted/shown/dropped per run {counts}"
        lines.append(f"{mode} n={len(samples)} median writer {writer:.1f} ms, observed {observed:.1f} ms, "
                     f"observed minus marker {lag:.1f} ms, main {cost:.3f} ms/token, "
                     f"indicator fallbacks {sum(s[4] for s in samples)}{coverage}")
    return lines


def main():
    if any(arg.split("=")[0] == "--schedule-report" for arg in sys.argv[1:]):
        if len(sys.argv) != 3 or sys.argv[1] != "--schedule-report" or sys.argv[2].startswith("--"):
            raise SystemExit("usage: bench-remote.py --schedule-report FILE")
        print(*schedule_report(Path(sys.argv[2]).read_text()), sep="\n")
        return
    viewport = "--viewport" in sys.argv
    ahead = "--ahead" in sys.argv
    producer = viewport or ahead or "--producer" in sys.argv
    if producer and len(sys.argv) != 2:
        raise SystemExit("use --producer, --viewport or --ahead alone")
    translated = "--translated" in sys.argv
    history_gpu = "--history-gpu" in sys.argv or translated
    history_route = "--history" in sys.argv or history_gpu
    parity = "--parity" in sys.argv
    mixed = "--mixed" in sys.argv
    hybrid = "--hybrid" in sys.argv or mixed
    retained = "--retained" in sys.argv or hybrid or parity or history_route
    if retained and len(sys.argv) != 2:
        raise SystemExit("use --translated, --history-gpu, --history, --retained, --hybrid, --parity or --mixed alone")
    row_cache = "--row-cache" in sys.argv
    pace = "--wheel-pace" in sys.argv
    timed = "--wheel-time" in sys.argv
    depth = "--wheel-depth" in sys.argv
    layer_probe = "--wheel-layer" in sys.argv or pace or timed or depth
    rows_probe = "--wheel-rows" in sys.argv
    isolate = rows_probe or "--wheel-isolate" in sys.argv
    cpu_probe = isolate or "--wheel-cpu" in sys.argv
    edge = "--wheel-edge" in sys.argv
    wheel_trace = "--wheel-trace" in sys.argv
    directional = wheel_trace or "--wheel-directional" in sys.argv or edge or cpu_probe
    overscan = "--wheel-overscan" in sys.argv or directional
    wheel = "--wheel" in sys.argv or layer_probe or overscan
    if wheel and len(sys.argv) != 2:
        raise SystemExit("use --wheel, --wheel-trace, --wheel-isolate, --wheel-rows, --wheel-cpu, --wheel-edge, --wheel-directional, --wheel-overscan, --wheel-depth, --wheel-time, --wheel-pace or --wheel-layer alone")
    boundary = "--boundary" in sys.argv
    if boundary and len(sys.argv) != 2:
        raise SystemExit("use --boundary alone")
    schedule = "--schedule" in sys.argv or boundary or wheel
    if row_cache and schedule:
        raise SystemExit("--schedule cannot be combined with --row-cache")
    scroll = "--scroll" in sys.argv or row_cache or schedule or retained
    frames = "--frames" in sys.argv or row_cache or schedule or history_gpu
    if frames and not scroll:
        raise SystemExit("--frames requires --scroll")
    if scroll and (conflicts := [flag for flag in SCROLL_CONFLICTS if flag in sys.argv]):
        raise SystemExit(f"--scroll cannot be combined with {' '.join(conflicts)}")
    native = "--native" in sys.argv
    timing = "--timing" in sys.argv
    profile = "--profile" in sys.argv
    indicator = "--indicator" in sys.argv
    sizing = "--sizing" in sys.argv
    eager = "--eager" in sys.argv
    split = "--split" in sys.argv
    dispatch = "--dispatch" in sys.argv
    geometry = "--geometry" in sys.argv or dispatch
    reuse_rows = "--reuse-rows" in sys.argv
    paired = [flag for flag, on in (("--eager", eager), ("--split", split), ("--geometry", geometry), ("--reuse-rows", reuse_rows)) if on]
    if len(paired) > 1:
        raise SystemExit(f"{' and '.join(paired)} cannot be combined")
    for flag in paired:
        if sizing or indicator or native or timing or profile or "--predraw" in sys.argv:
            raise SystemExit(f"{flag} cannot be combined with other comparisons or profiling")
    if sizing and (indicator or native or timing or "--predraw" in sys.argv):
        raise SystemExit("--sizing cannot be combined with other comparison modes")
    predraw = "--predraw" in sys.argv or indicator or sizing or bool(paired)
    presentation = "--presentation" in sys.argv or timing or native or predraw or profile
    jumps = "--jumps" in sys.argv or presentation
    canvas = "--canvas" in sys.argv or jumps
    ui = "--ui" in sys.argv or canvas or scroll or producer
    modes = ["standard", "metal", "cpu", "atlas"] if canvas else ["standard"]
    if canvas and "--atlas-only" in sys.argv:
        modes = ["atlas"]
    if jumps:
        modes = ["atlas-baseline", "atlas", "cpu-baseline", "cpu"]
    if presentation:
        modes = ["moving", "fixed", "fixed", "moving", "moving", "fixed"]
    if timing:
        modes = ["fixed", "flush", "whole", "whole", "flush", "fixed"]
    if predraw:
        modes = ["rebuild", "hosted", "hosted", "rebuild", "rebuild", "hosted"]
    if indicator:
        modes = ["hosted", "fixed", "fixed", "hosted", "hosted", "fixed"]
    if sizing:
        modes = ["automatic", "fixed", "fixed", "automatic", "automatic", "fixed"]
    if eager:
        modes = ["fixed", "eager", "eager", "fixed", "eager", "fixed", "fixed", "eager"]
    if split:
        modes = ["fixed", "split", "split", "fixed", "split", "fixed", "fixed", "split"]
    if reuse_rows:
        modes = ["reuseRows", "fixed", "fixed", "reuseRows",
                 "fixed", "reuseRows", "reuseRows", "fixed"]
    if geometry:
        modes = ["fixed", "geometry", "geometry", "fixed", "geometry", "fixed", "fixed", "geometry"]
    if profile:
        modes = modes + ["profile"] if indicator or sizing else ["profile"]
    if native:
        modes = ["fixed", "native", "early", "independent", "immediate",
                 "immediate", "independent", "early", "native", "fixed",
                 "native", "independent", "fixed", "immediate", "early"]
    if scroll:
        modes = ["uncachedRows" if m == "standard" else m for m in SCROLL_MODES] if row_cache else SCROLL_MODES
    if retained:
        modes = ["retained" if mode == "standard" else mode for mode in SCROLL_MODES]
    if hybrid:
        modes = ["hybrid", "atlas", "retained", "atlas", "retained", "hybrid",
                 "retained", "hybrid", "atlas", "retained", "atlas", "hybrid"]
    if history_route:
        modes = ["atlas", "atlas"] if history_gpu else HISTORY_MODES
    if translated:
        modes = ["translated" if m == "standard" else m for m in SCROLL_MODES]
    if parity:
        modes = PARITY_MODES
    if schedule:
        modes = WHEEL_MODES if wheel else (BOUNDARY_MODES if boundary else TWO_FLUSH_MODES)
    if overscan:
        modes = ROW_MODES if rows_probe else ISOLATE_MODES if isolate else CPU_MODES if cpu_probe else EDGE_MODES if edge else DIRECTION_MODES if directional else OVERSCAN_MODES
    if wheel_trace:
        modes = ["wheelDirectional"]
    if layer_probe:
        modes = DEPTH_MODES if depth else TIME_MODES if timed else PACE_MODES if pace else LAYER_MODES
    if mixed:
        modes = ["hybrid"] * 4
    if producer:
        modes = AHEAD_MODES if ahead else VIEWPORT_MODES if viewport else PRODUCER_MODES
    apple = Path(__file__).resolve().parents[1]
    os.chdir(apple if ui else apple / "Packages")
    host = os.environ.get("BENCH_HOST", "eva")
    reuse = ui and os.environ.get("DRAKAR_BENCH_REUSE_BUILD") == "1"
    paths = (["Drakar", "DrakarHost", "DrakarTests/BenchSupport.swift", "DrakarTests/SessionStreamingBench.swift", "Drakar.xcodeproj", "Drakar-Info.plist",
              "Drakar.entitlements", "Packages", "Makefile", "EULA"] if ui else ["AgentKit", "DrakarKit"])
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    untracked = subprocess.check_output(
        ["git", "ls-files", "--others", "--exclude-standard", "--", *paths], text=True)
    extra = []
    if ui:
        for name in untracked.splitlines():
            if (name.startswith("Packages/swift-render-kit/") and
                (name.endswith(".swift") or Path(name).name in {"LICENSE", "REVISION", "README.md"})) or name in {"Drakar/Views/CanvasTranscript.swift", "Drakar/Views/CanvasWorkingIndicator.swift", "Packages/DrakarCanvas/Package.swift"} or (
                name.startswith(("Packages/DrakarCanvas/Sources/", "Packages/DrakarCanvas/Tests/"))
                and name.endswith(".swift")
            ):
                extra.append(os.fsencode(name))
        untracked = [name for name in untracked.splitlines() if os.fsencode(name) not in extra]
        untracked = "\n".join(untracked)
    if untracked:
        raise SystemExit("Untracked package files would be omitted. Review before running:\n" + untracked)
    files = subprocess.check_output(["git", "ls-files", "-z", "--", *paths])
    archive = io.BytesIO()
    digest = hashlib.sha256()
    with tarfile.open(fileobj=archive, mode="w:gz") as tar:
        if native:
            probe = Path("scripts/MetalProbe.swift").read_bytes()
            digest.update(hashlib.sha256(probe).digest())
            info = tarfile.TarInfo("MetalProbe.swift")
            info.size = len(probe)
            tar.addfile(info, io.BytesIO(probe))
        audio = os.environ.get("DRAKAR_BENCH_AUDIO_SOURCE") if ui else None
        if audio:
            lock = Path("Drakar.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
            pin = next(x for x in json.loads(lock.read_text())["pins"] if x["identity"] == "swift-audio-models")
            rev = pin["state"]["revision"]
            snapshot = subprocess.check_output(["git", "-C", audio, "archive", "--prefix=Packages/swift-audio-models/",
                                                rev, "Package.swift", "Sources", "Tests"])
            digest.update(hashlib.sha256(snapshot).digest())
            with tarfile.open(fileobj=io.BytesIO(snapshot)) as source:
                for item in source:
                    if item.isfile():
                        tar.addfile(item, source.extractfile(item))
        for name in sorted(files.rstrip(b"\0").split(b"\0") + extra):
            path = Path(os.fsdecode(name))
            if any(parent.is_symlink() for parent in path.parents):
                raise ValueError(path)
            if not path.exists():
                continue
            if not path.is_file() or path.is_symlink():
                raise ValueError(path)
            data = path.read_bytes()
            if audio and str(path) == "Packages/DrakarVoice/Package.swift":
                spec = f'url: "{pin["location"]}", .upToNextMinor(from: "{pin["state"]["version"]}")'.encode()
                if data.count(spec) != 1:
                    raise SystemExit("Audio manifest and lockfile disagree")
                data = data.replace(spec, b'path: "../swift-audio-models"')
            digest.update(name + b"\0" + hashlib.sha256(data).digest())
            info = tarfile.TarInfo(str(path))
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
    start = datetime.now(timezone.utc)
    metadata = f"{start.isoformat()} {host} HEAD {revision} working sources {digest.hexdigest()}"
    print(metadata, flush=True)
    ui_script = UI.replace("STAGGER_FLAG", "1" if paired else "0").replace("UI_MODES", " ".join(modes))
    if wheel_trace:
        ui_script = "wheel_trace=1\n" + ui_script
    if mixed:
        ui_script = "export TEST_RUNNER_DRAKAR_MIXED=1\n" + ui_script
    if dispatch:
        ui_script = "export TEST_RUNNER_DRAKAR_DISPATCH=1\n" + ui_script
    if geometry:
        ui_script = "export TEST_RUNNER_DRAKAR_WARM_VIEWPORTS=1\n" + ui_script
    if history_route:
        ui_script = "export TEST_RUNNER_DRAKAR_HISTORY_ROUTE=1\n" + ui_script
    if retained or producer:
        ui_script = "export TEST_RUNNER_DRAKAR_STRIP_COMPARE=1\n" + ui_script
    elif jumps or scroll:
        ui_script = "export TEST_RUNNER_DRAKAR_JUMPS_ONLY=1\n" + ui_script
    if boundary:
        ui_script = "export TEST_RUNNER_DRAKAR_BOUNDARY=1\n" + ui_script
    if cpu_probe:
        ui_script = "export TEST_RUNNER_DRAKAR_WHEEL_CPU=1\n" + ui_script
    if schedule:
        ui_script = "export TEST_RUNNER_DRAKAR_SCHEDULE=1\n" + ui_script
    if row_cache:
        ui_script = "export TEST_RUNNER_DRAKAR_CHECK_RESUME=1\n" + ui_script
    if frames:
        ui_script = "export TEST_RUNNER_DRAKAR_FRAMES=1\n" + ui_script
    if scroll:
        ui_script = "export TEST_RUNNER_DRAKAR_SCROLL=1\n" + ui_script
    result = subprocess.run(
        ["ssh", "-oBatchMode=yes", "-oConnectTimeout=10", "--", host,
         ("reuse_build=1\n" if reuse else "") + REMOTE + (ui_script if ui else TIMELINE)],
        input=archive.getvalue(), stdout=subprocess.PIPE, timeout=2400 if ui else 1200)
    output = result.stdout.decode()
    print(output)
    if result.returncode:
        raise SystemExit(f"Remote benchmark failed ({result.returncode})")
    invalid = []
    if ui:
        summary = []
        rounds = output.split("Round ")[1:]
        if len(rounds) != len(modes):
            raise SystemExit("Incomplete UI suite")
        groups = {}
        viewport = None
        scrolled = []
        for number, (mode, result_text) in enumerate(zip(modes, rounds), 1):
            if not result_text.startswith(mode + " idle="):
                raise SystemExit(f"Missing {mode} round")
            if producer:
                continue
            if scroll:
                try:
                    renderer = "atlas" if row_cache or schedule or translated else mode
                    result_row = parse_scroll(result_text, renderer)
                    if mixed:
                        check = re.findall(r"BENCH mixed before=([1-9]\d*) away=0 resumed=([1-9]\d*) reused=([1-9]\d*)", result_text)
                        if len(check) != 1:
                            raise ValueError("missing mixed streaming evidence")
                        summary.append(f"{number} mixed before/resumed/reused {check[0]}")
                    if retained:
                        for marker in ("streaming:", "navigation:", "idleMoveMS ", "strips "):
                            if marker == "strips " and renderer in ("atlas", "standard"):
                                continue
                            matches = re.findall("BENCH " + marker + r"[^\n]*", result_text)
                            if len(matches) != 1:
                                raise ValueError(f"missing or duplicate {marker}")
                            summary.append(f"{number} {mode} {matches[0]}")
                    if translated:
                        summary.append(f"{number} {mode} " + buffer_summary(result_text, mode, result_row))
                    if row_cache:
                        hits, total = validate_row_cache(result_text, mode)
                        summary.append(f"{number} {mode} rows reused {hits}/{total} ({hits/total:.1%})")
                    if frames and renderer == "atlas":
                        summary.extend(f"{number} {mode} {line}" for line in summarize_frames(result_text, result_row, mode))
                    scrolled.append((number, mode, result_row))
                except ValueError as error:
                    invalid.append(f"{number} {mode} {error}")
                continue
            if native or sizing or paired:
                found = re.findall(r"BENCH viewport ([0-9.]+) ([0-9.]+) ([0-9.]+) (\d+)", result_text)
                if len(found) != 1 or int(found[0][3]) <= 0 or "BENCH probe failed" in result_text:
                    invalid.append(f"{number} {mode} failed or missing viewport")
                    continue
                viewport = viewport or found[0]
                if found[0] != viewport:
                    invalid.append(f"{number} {mode} viewport changed")
                    continue
            if indicator and result_text.count("BENCH indicator submitted") != int(mode in ("fixed", "profile")):
                invalid.append(f"{number} {mode} unexpected native indicator submission count")
                continue
            if native and mode != "fixed":
                if result_text.count(f"BENCH native {mode}\n") != 1:
                    invalid.append(f"{number} missing native probe marker for {mode}")
                    continue
            else:
                for label in ("navigation",) if jumps else ("streaming", "navigation", "deck shown", "deck hidden", "deck neverShown"):
                    if result_text.count(f"BENCH {label}:") != 1:
                        raise SystemExit(f"Incomplete or duplicate results for {mode} {label}")
                if "BENCH atlas fallback" in result_text:
                    raise SystemExit("Atlas fell back to CPU during measurement")
                if ("BENCH atlas submitted" in result_text) != (mode.startswith("atlas") or presentation):
                    raise SystemExit(f"Unexpected atlas submission status for {mode}")
                if ("BENCH canvas metal submitted" in result_text) != (mode == "metal"):
                    raise SystemExit(f"Unexpected Metal submission status for {mode}")
            if jumps and (mode.startswith("atlas") or presentation):
                try:
                    samples = presentation_samples(result_text, 40 if dispatch else (100 if mode == "profile" else 20),
                                                   eager=(mode == "eager") if eager else None,
                                                   split=(mode == "split") if split else None,
                                                   geometry=(mode == "geometry") if geometry else None,
                                                   reuse_rows=(mode == "reuseRows") if reuse_rows else None,
                                                   dispatch=dispatch)
                    if predraw and mode != "profile" and "wait" not in samples[0]:
                        raise ValueError("missing tiling samples")
                    summary.extend(summarize_rounds(f"{number} {mode}", [samples]))
                    groups.setdefault(mode, []).append(samples)
                except ValueError as error:
                    invalid.append(f"{number} {mode} {error}")
        if schedule and not invalid:
            try:
                if wheel_trace:
                    schedule_round(output, "wheelDirectional")
                    if re.findall(r"BENCH covered (.*)", output) != ["240"]:
                        raise ValueError("invalid trace geometry coverage")
                else:
                    summary.extend(schedule_report(output))
            except ValueError as error:
                invalid.append(str(error))
        if scrolled:
            lines, problems = summarize_scroll(scrolled)
            if invalid or problems:
                lines = [line for line in lines if not line.startswith("Pooled ")]
            summary.extend(lines)
            invalid.extend(problems)
        if producer:
            try:
                summary.extend(producer_summary(rounds, modes))
            except ValueError as error:
                invalid.append(str(error))
        if history_route and not history_gpu and not invalid:
            try:
                summary.extend(history_summary(rounds))
            except ValueError as error:
                invalid.append(str(error))
        if parity and not invalid:
            try:
                summary.extend(parity_summary(rounds))
            except ValueError as error:
                invalid.append(str(error))
        if invalid and (parity or history_route):
            summary = [line for line in summary if not line.startswith("Pooled ")]
        groups.pop("profile", None)
        if presentation and not invalid:
            for mode, group in groups.items():
                summary.extend(summarize_rounds(f"Pooled {mode}", group))
    else:
        pairs = re.findall(r"grouped \+ append \+ lookups (\d+) µs, appendCurrent \+ lookups (\d+) µs", output)
        if len(pairs) != 8:
            raise SystemExit("Expected eight benchmark pairs")
        old, new = zip(*[(int(a), int(b)) for a, b in pairs])
        summary = []
        for label, values in [("baseline", old), ("candidate", new)]:
            summary.append(f"{label}: median {statistics.median(values)} µs, nearest-rank p95 (max) {max(values)} µs, "
                  f"sample variance {statistics.variance(values):.1f} µs²")
        summary.append(f"Median time reduction: {1-statistics.median(new)/statistics.median(old):.1%}")

    if invalid:
        summary.extend(invalid)
    report = (apple / ".build") / start.strftime("bench-remote-%Y%m%dT%H%M%SZ.txt")
    report.parent.mkdir(exist_ok=True)
    report.write_text("\n".join([metadata, output, *summary, ""]))
    print(*summary, f"Report: {report.resolve()}", sep="\n")
    if invalid:
        if producer:
            raise SystemExit("Incomplete producer comparison")
        raise SystemExit("Incomplete scroll comparison" if scroll else "Incomplete paced presentation comparison")
    if profile or wheel_trace:
        analyze_trace(host, output, report, wheel_trace)


def analyze_trace(host, output, report, wheel_trace=False):
    paths = re.findall(r"^Trace (/tmp/drakar-profile\.[A-Za-z0-9]{8})$", output, re.M)
    if len(paths) != 1:
        raise SystemExit("Expected one remote trace")
    trace = report.with_suffix(".trace")
    subprocess.run(["scp", "-B", "-r", "--", f"{host}:{paths[0]}/Jump.trace", str(trace)], check=True)
    analysis = subprocess.check_output(
        [sys.executable, str(Path(__file__).with_name("profile.py")), "--wheel-trace" if wheel_trace else "--jump-trace", str(trace)], text=True)
    with report.open("a") as out:
        out.write(analysis)
    print(f"Trace: {trace}\n{analysis}")


if __name__ == "__main__":
    main()

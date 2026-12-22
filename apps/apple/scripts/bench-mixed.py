#!/usr/bin/env python3
"""Scroll session-shaped transcripts on the benchmark Mac: the standard view against the mixed
canvas, or a scroll's first frames with and without a display link running.

usage: bench-mixed.py scroll [ROUNDS] | start [ROUNDS] | report FILE
"""
from collections import defaultdict
import importlib.util
import json
import os
from pathlib import Path
import re
import statistics
import subprocess
import sys
import tarfile
import io

HERE = Path(__file__).resolve().parent
PATHS = ["Drakar", "DrakarHost", "DrakarTests/BenchSupport.swift", "DrakarTests/MixedTranscriptBench.swift",
         "Drakar.xcodeproj", "Drakar-Info.plist", "Drakar.entitlements", "Packages", "Makefile", "EULA"]
ARMS = ["standard", "mixed", "mixed", "standard"]

RUN = r"""
make sparkle >&2
products=.build/bench/Build/Products
xcodebuild build-for-testing -skipPackagePluginValidation -project Drakar.xcodeproj -scheme Drakar \
    -configuration Release ENABLE_TESTABILITY=YES -destination platform=macOS -derivedDataPath .build/bench \
    CURRENT_PROJECT_VERSION=1 ONLY_ACTIVE_ARCH=YES ENABLE_HARDENED_RUNTIME=NO CODE_SIGN_IDENTITY=- \
    CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= > "$work/log" 2>&1 ||
    { grep -E 'error:' "$work/log" >&2; tail -20 "$work/log" >&2; exit 1; }
rm -f "$products/unchecked.xctestrun"
plutil -convert xml1 -o "$work/run.xml" "$(ls "$products"/*.xctestrun)"
sed -e 's#:[^:<]*/libMainThreadChecker.dylib##g' -e 's#:/usr/lib/libRPAC.dylib##g' \
    -e 's#<string>/usr/lib/libRPAC.dylib</string>#<string></string>#g' \
    "$work/run.xml" > "$products/unchecked.xctestrun"
if grep -qE 'libMainThreadChecker|libRPAC' "$products/unchecked.xctestrun"; then
    echo "Could not remove the runtime checkers" >&2; exit 1
fi
sleep 10
for arm in @arms@; do
    wait_idle "$arm"
    check_desktop
    TEST_RUNNER_DRAKAR_BENCH=1 TEST_RUNNER_DRAKAR_FRAMES=@frames@ TEST_RUNNER_DRAKAR_BENCH_MIXED=@kind@ \
    TEST_RUNNER_DRAKAR_ROUNDS=2 TEST_RUNNER_DRAKAR_CANVAS="$arm" \
        xcodebuild test-without-building -xctestrun "$products/unchecked.xctestrun" -destination platform=macOS \
        -only-testing:DrakarTests/MixedTranscriptBench > "$work/log" 2>&1 ||
        { grep -E 'error:|failed|BENCH mixed' "$work/log" >&2; tail -20 "$work/log" >&2; exit 1; }
    grep -E 'BENCH (mixed|start)' "$work/log"
done
"""

LOCK = r"""
mkdir /tmp/renderkit-eva.lock 2>/dev/null || { echo "The benchmark Mac is in use" >&2; exit 75; }
trap 'rmdir /tmp/renderkit-eva.lock; rm -rf "$work"' EXIT
"""


def spread(values):
    return f"{statistics.median(values):.1f} ({min(values):.1f}–{max(values):.1f})"


def scroll_report(text):
    runs = defaultdict(lambda: defaultdict(list))
    checked = 0
    slow = []
    for part in text.split("Round ")[1:]:
        arm = part.split()[0]
        checked += "checkers=0 " in part
        for line in re.findall(r"BENCH mixed-scroll (\{.*\})", part):
            row = json.loads(line)
            for frame in row.get("slowest", []):
                if arm == "mixed" and frame["ms"] > 1500 / 60:
                    slow.append(f"slow {arm} {row['sweep']} tick={frame['tick']} {frame['ms']:.1f} ms, "
                                f"main {frame['mainMS']:.1f}: {', '.join(frame['mounted']) or 'nothing mounted'}")
            for key, value in row.items():
                if key not in ("sweep", "slowest"):
                    runs[row["sweep"], arm][key].append(value)
        for main, cpu, follow in re.findall(r"mainPerToken=(\S+) cpuPerToken=(\S+) following=(\w+)", part):
            if follow != "true":
                slow.append(f"stream {arm}: left out a pass that stopped following")
                continue
            runs["stream", arm]["mainMS"].append(float(main))
            runs["stream", arm]["cpuMS"].append(float(cpu))
    if checked != len(text.split("Round ")) - 1:
        raise ValueError("a round ran with the runtime checkers")
    out = []
    for (sweep, arm), row in sorted(runs.items()):
        line = f"{sweep:9} {arm:8} n={len(row['mainMS'])} main={spread(row['mainMS'])} cpu={spread(row['cpuMS'])}"
        if sweep != "stream":
            line += (f" long={row['long']} max={spread(row['max'])} moved={spread(row['moved'])}"
                     f" hosts={row['hosts']} MiB={spread(row['mib'])}")
        out.append(line)
    return out + slow


def start_report(text, first=16):
    """Gaps between shown frames, over the first steps of a scroll and the rest."""
    cells = defaultdict(lambda: defaultdict(list))
    for line in re.findall(r"BENCH start (\{.*\})", text):
        p = json.loads(line)
        shown = {}
        for tick, time in p["frames"]:
            shown[int(tick)] = min(time, shown.get(int(tick), time))
        times = sorted((time, tick) for tick, time in shown.items())
        # Two events in one refresh are a miss to count. Half the steps are a broken run.
        if p["submitted"] < 0.7 * len(p["sent"]) or len(shown) < len(p["sent"]) // 2:
            raise ValueError(f"{len(p['sent'])} steps, {p['submitted']} submitted, {len(shown)} shown: "
                             "not a measure of the display")
        cell = cells[p["offset"], p["paced"]]
        early = late = 0
        for (a, _), (b, tick) in zip(times, times[1:]):
            if b - a > 1.5 * p["period"]:
                if tick <= first: early += 1
                else: late += 1
        cell["early"].append(early)
        cell["late"].append(late)
        cell["shown"].append(len(shown))
        cell["steps"].append(len(p["sent"]))
        cell["latency"].append(statistics.median((t - p["sent"][k - 1]) * 1000 for k, t in shown.items()))
        cell["phase"].append(statistics.mean(((s - p["start"]) / p["period"] + p["offset"]) % 1 for s in p["sent"]))
    out = []
    for (offset, paced), c in sorted(cells.items()):
        out.append(f"offset={offset:.2f} link={'on ' if paced else 'off'} passes={len(c['early'])} "
                   f"gaps first {first}={sum(c['early'])} later={sum(c['late'])} shown={sum(c['shown'])}/{sum(c['steps'])} "
                   f"latency={spread(c['latency'])} phase={statistics.mean(c['phase']):.2f}")
    for paced in (False, True):
        rows = [c for (_, p), c in cells.items() if p == paced]
        if rows:
            out.append(f"all link={'on ' if paced else 'off'} gaps first {first}={sum(sum(c['early']) for c in rows)} "
                       f"later={sum(sum(c['late']) for c in rows)} "
                       f"shown={sum(sum(c['shown']) for c in rows)}/{sum(sum(c['steps']) for c in rows)} "
                       f"latency={spread([x for c in rows for x in c['latency']])}")
    return out


def report(text):
    return start_report(text) if "BENCH start " in text else scroll_report(text)


def script_for(kind, rounds):
    arms = ARMS * rounds if kind == "scroll" else ["mixed"] * (2 * rounds)
    return (RUN.replace("@arms@", " ".join(arms)).replace("@kind@", kind)
            .replace("@frames@", "1" if kind == "start" else "0"))


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "report":
        print(*report(Path(sys.argv[2]).read_text()), sep="\n")
        return
    if len(sys.argv) not in (2, 3) or sys.argv[1] not in ("scroll", "start"):
        raise SystemExit(__doc__)
    kind = sys.argv[1]
    rounds = int(sys.argv[2]) if len(sys.argv) == 3 else 1
    spec = importlib.util.spec_from_file_location("bench_remote", HERE / "bench-remote.py")
    remote = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(remote)
    os.chdir(HERE.parent)
    if subprocess.check_output(["git", "status", "--porcelain", "--", *PATHS], text=True).strip():
        raise SystemExit("Commit first: the report names the commit it measured.")
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    archive = io.BytesIO()
    with tarfile.open(fileobj=archive, mode="w:gz") as tar:
        for name in subprocess.check_output(["git", "ls-files", "-z", "--", *PATHS]).rstrip(b"\0").split(b"\0"):
            data = Path(os.fsdecode(name)).read_bytes()
            info = tarfile.TarInfo(os.fsdecode(name))
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
    script = script_for(kind, rounds)
    marker = 'cd "$work"\n'
    if remote.REMOTE.count(marker) != 1:
        raise SystemExit("bench-remote.py changed")
    head = remote.REMOTE.replace(marker, LOCK + marker)
    result = subprocess.run(
        ["ssh", "-oBatchMode=yes", "-oConnectTimeout=10", "--", os.environ.get("BENCH_HOST", "eva"),
         "reuse_build=1\n" + head + remote.DESKTOP + script],
        input=archive.getvalue(), stdout=subprocess.PIPE, timeout=2400)
    text = f"HEAD {revision} {kind}\n" + result.stdout.decode()
    path = Path(f".build/bench-mixed-{kind}-{revision[:8]}.txt")
    path.parent.mkdir(exist_ok=True)
    path.write_text(text)
    if result.returncode:
        raise SystemExit(f"Benchmark failed ({result.returncode}); see {path}")
    print(path, *report(text), sep="\n")


if __name__ == "__main__":
    main()

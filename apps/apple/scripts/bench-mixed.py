#!/usr/bin/env python3
"""Scroll session-shaped transcripts on the benchmark Mac: the standard view against the mixed
canvas.

usage: bench-mixed.py scroll [ROUNDS] | limit [ROUNDS] | shapes [ROUNDS] | memory | mount | move | trace | report FILE

`limit` compares how many hosted rows the mixed canvas keeps, `shapes` the two renderers on sessions of
calls alone, of many images, and four times as long. `memory` goes
over the same rows ten times and lists what stays allocated, and `mount` times one row of each kind,
`move` rows that only move.
`trace` profiles the sweeps and leaves the Instruments trace on the Mac it ran on, for `slow-ticks.py`. An arm is a renderer, then what it sets.
"""
from collections import defaultdict
from datetime import datetime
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
LIMIT = ["mixed", "mixed,HOST_LIMIT=24", "mixed,HOST_LIMIT=40"]
MEMORY = ["standard", "mixed", "mixed,HOST_LIMIT=24"]
PAIR = ["standard", "mixed", "mixed", "standard"]
# These print their own report, and run under a mode of their own.
OWN = ("memory", "mount", "move", "trace")
ARMS = {"scroll": PAIR, "limit": LIMIT + LIMIT[::-1],
        "memory": MEMORY + MEMORY[::-1], "mount": ["mixed"], "move": ["mixed"], "trace": ["mixed"],
        "shapes": [f"{arm},SHAPE={shape}" for arm in PAIR for shape in ("tools", "images", "long")]}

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
    if [ @mode@ = trace ]; then
        trace=$(mktemp -d /tmp/drakar-mixed-trace.XXXXXXXX)
        export TEST_RUNNER_DRAKAR_TRACE="$trace/pid"
        ( for i in $(seq 240); do [ -s "$trace/pid" ] && break; sleep 0.25; done
          exec xcrun xctrace record --template "Time Profiler" --instrument "Points of Interest" \
              --attach "$(cat "$trace/pid")" --time-limit 32s --output "$trace/mixed.trace" > "$trace/log" 2>&1 ) &
        recorder=$!
    fi
    env $(echo "$arm" | tr , '\n' | sed -e 1d -e 's/^/TEST_RUNNER_DRAKAR_/') \
    TEST_RUNNER_DRAKAR_BENCH=1 TEST_RUNNER_DRAKAR_BENCH_MIXED=@test@ TEST_RUNNER_DRAKAR_HEAP="$work/heap" \
    TEST_RUNNER_DRAKAR_ROUNDS=2 TEST_RUNNER_DRAKAR_CANVAS="${arm%%,*}" \
        xcodebuild test-without-building -xctestrun "$products/unchecked.xctestrun" -destination platform=macOS \
        -only-testing:"DrakarTests/MixedTranscriptBench@only@" > "$work/log" 2>&1 ||
        { grep -E 'error:|failed|BENCH mixed' "$work/log" >&2; tail -20 "$work/log" >&2; exit 1; }
    grep -E 'BENCH (mixed|start)' "$work/log"
    if [ @mode@ = trace ]; then
        wait $recorder || { cat "$trace/log" >&2; exit 1; }
        echo "Trace $trace"
    fi
    if [ -f "$work/heap-last.txt" ]; then
        # What the last sweep holds over the second, by class: count, KiB, name.
        awk 'NF >= 4 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ {
                name = $4; for (i = 5; i <= NF; i++) name = name " " $i
                if (FNR == NR) { n[name] += $1; b[name] += $2 } else { m[name] += $1; c[name] += $2 }
             }
             END { for (k in c) if (c[k] - b[k] > 20000) printf "HEAP %d %d %s\n", m[k] - n[k], (c[k] - b[k]) / 1024, k }' \
            "$work/heap-first.txt" "$work/heap-last.txt" | sort -k3 -rn | head -30
        for i in 0 1; do
            [ -f "$work/heap-trace$i.txt" ] || continue
            # The owners. Below them the trace wanders through type metadata.
            echo "TRACE"
            grep -vE '^$|Swift Metadata|Region ' "$work/heap-trace$i.txt" |
                awk 'match($0, /[0-9]+ (<|0x)/) { if (RSTART == 7) skip = /NSView _commonAwake/; if (!skip && RSTART < 34) print }' |
                cut -c1-260 | head -150
        done
        rm "$work"/heap-*.txt
    fi
done
"""

LOCK = r"""
mkdir /tmp/renderkit-eva.lock 2>/dev/null || { echo "The benchmark Mac is in use" >&2; exit 75; }
# Its desktop locks after ten idle minutes, which a build outlasts.
caffeinate -di & awake=$!
trap 'kill $awake; rmdir /tmp/renderkit-eva.lock; rm -rf "$work"' EXIT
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
        hz = float(re.search(r"mixed-open .*?hz=(\d+)", part)[1]) if "hz=" in part else 60
        for line in re.findall(r"BENCH mixed-scroll (\{.*\})", part):
            row = json.loads(line)
            for frame in row.get("slowest", []):
                if not arm.startswith("standard") and frame["ms"] > 1500 / hz:
                    slow.append(f"slow {arm} {row['sweep']} tick={frame['tick']} {frame['ms']:.1f} ms, "
                                f"main {frame['mainMS']:.1f}: {', '.join(frame['mounted']) or 'nothing mounted'}")
            row.setdefault("over8", None)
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
            line += (f" long={row['long']} over8={row['over8']} max={spread(row['max'])} moved={spread(row['moved'])}"
                     f" hosts={row['hosts']} MiB={spread(row['mib'])}")
        out.append(line)
    return out + slow


def script_for(kind, rounds):
    test = kind if kind in ("memory", "mount", "move") else "scroll"
    mode = kind if kind in OWN else "scroll"
    # Swift Testing names a test by its function, parentheses included.
    only = "/scrolling()" if kind == "trace" else ""
    return (RUN.replace("@arms@", " ".join(ARMS[kind] * rounds)).replace("@mode@", mode)
            .replace("@test@", test).replace("@only@", only))


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "report":
        print(*scroll_report(Path(sys.argv[2]).read_text()), sep="\n")
        return
    if len(sys.argv) not in (2, 3) or sys.argv[1] not in ARMS:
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
    # Named by time too: a second run of a commit must not replace the first.
    path = Path(f".build/bench-mixed-{kind}-{revision[:8]}-{datetime.now():%m%d-%H%M%S}.txt")
    path.parent.mkdir(exist_ok=True)
    path.write_text(text)
    if result.returncode:
        raise SystemExit(f"Benchmark failed ({result.returncode}); see {path}")
    print(path, *([text] if kind in OWN else scroll_report(text)), sep="\n")


if __name__ == "__main__":
    main()

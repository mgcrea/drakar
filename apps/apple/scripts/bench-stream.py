"""Run the clear-only, display-linked Metal probe on the remote Mac."""
import io
import os
from pathlib import Path
import runpy
import subprocess
import tarfile
from datetime import datetime, timezone

HERE = Path(__file__).resolve().parent
MODES = "native independent immediate early independent early native immediate early immediate independent native immediate native early independent".split()


POOL = "native double-native double-native native double-native native native double-native".split()


LATE = ["early" if mode == "native" else "late-early" for mode in POOL]


def capture(modes=MODES):
    common = runpy.run_path(str(HERE / "bench-remote.py"))
    shell = common["REMOTE"] + common["DESKTOP"] + """
swiftc -O -swift-version 6 -parse-as-library MetalProbe.swift -o probe
for mode in MODES; do
    wait_idle "$mode"
    check_desktop
    ./probe "stream-$mode" 900 785 2
done
""".replace("MODES", " ".join(modes))
    data = io.BytesIO()
    with tarfile.open(fileobj=data, mode="w:gz") as archive:
        archive.add(HERE / "MetalProbe.swift", "MetalProbe.swift")
    host = os.environ.get("BENCH_HOST", "eva")
    path = HERE.parent / ".build" / datetime.now(timezone.utc).strftime("stream-%Y%m%dT%H%M%SZ.log")
    path.parent.mkdir(exist_ok=True)
    print(host, path, flush=True)
    with path.open("xb") as log:
        subprocess.run(["ssh", "-oBatchMode=yes", "-oConnectTimeout=10", "--", host, shell],
                       input=data.getvalue(), stdout=log, check=True, timeout=1800)
    return path


def analyze(log, modes=MODES):
    import math

    rounds = log.split("Round ")[1:]
    if len(rounds) != len(modes):
        raise ValueError("incomplete stream run")
    groups = {}
    viewport = None
    for mode, block in zip(modes, rounds, strict=True):
        header, marker, geometry, *lines = block.strip().splitlines()
        idle = header.removeprefix(mode + " idle=").split()
        if len(idle) != 2 or not all(90 <= float(x) <= 100 for x in idle):
            raise ValueError("wrong mode or busy host")
        if marker != "BENCH native stream-" + mode or not geometry.startswith("BENCH viewport 900.0 785.0 2.0 "):
            raise ValueError("unexpected stream or viewport")
        viewport = viewport or geometry
        if viewport != geometry or len(lines) != 210:
            raise ValueError("viewport change or incomplete frames")
        hz = int(geometry.split()[-1])
        if hz <= 0 or (modes == LATE and hz != 60):
            raise ValueError("invalid nominal refresh rate")
        frames = []
        last_request = last_shown = 0
        for index, line in enumerate(lines):
            label, number, *values = line.split()
            if label != "FRAME" or int(number) != index or len(values) not in (7, 8):
                raise ValueError("missing or duplicate frame")
            request, acquired, commit, submitted, start, end, shown = map(float, values[:7])
            draw = float(values[7]) if len(values) == 8 else None
            if (draw is not None and not request <= draw <= acquired) or (modes == LATE and draw is None):
                raise ValueError("invalid draw time")
            if mode == "late-early" and (draw is None or draw - request < 0.0079):
                raise ValueError("late draw did not run")
            if not (last_request < request <= acquired <= commit <= submitted < math.inf
                    and commit <= start <= end < math.inf
                    and (shown == 0 or (max(end, submitted, last_shown) < shown < math.inf))):
                raise ValueError(f"invalid frame timestamps in {mode} frame {index}")
            last_request = request
            if shown:
                last_shown = shown
            if index >= 30:
                frames.append((request, acquired, commit, submitted, start, end, shown, draw))
        group = groups.setdefault(mode, dict(drops=0, gaps=0, intervals=0, rounds=[],
                                             draw_offset=[], draw_age=[], to_acquired=[], queue=[], gpu=[], after=[], latency=[]))
        presented = []
        for request, acquired, commit, submitted, start, end, shown, draw in frames:
            group["to_acquired"].append((acquired - request) * 1000)
            group["queue"].append((start - commit) * 1000)
            group["gpu"].append((end - start) * 1000)
            if not shown:
                group["drops"] += 1
                continue
            if draw is not None:
                group["draw_offset"].append((draw - request) * 1000)
                group["draw_age"].append((shown - draw) * 1000)
            presented.append(shown)
            group["after"].append((shown - end) * 1000)
            group["latency"].append((shown - request) * 1000)
        if len(presented) < 2:
            raise ValueError("insufficient presentations")
        group["gaps"] += sum((b - a) * hz > 1.5 for a, b in zip(presented, presented[1:]))
        group["intervals"] += len(presented) - 1
        group["rounds"].append((len(presented) - 1) / (presented[-1] - presented[0]))
    return groups


def report(groups):
    import math
    from statistics import median

    for mode, group in groups.items():
        latency = sorted(group["latency"])
        p90 = latency[math.ceil(0.9 * len(latency)) - 1]
        print(f"{mode}: {median(group['rounds']):.2f} fps, {group['drops']}/{len(group['gpu'])} dropped, "
              f"{group['gaps']}/{group['intervals']} long intervals")
        if group["draw_age"]:
            print(f"  callback to draw median {median(group['draw_offset']):.3f} ms, draw to presentation median {median(group['draw_age']):.3f} ms")
        print("  medians (ms) " + " ".join(
            f"{key}={median(group[key]):.3f}" for key in ("to_acquired", "queue", "gpu", "after", "latency"))
              + f" latency p90={p90:.3f}")


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    variants = parser.add_mutually_exclusive_group()
    variants.add_argument("--late", action="store_true", help="delay drawing by 8 ms on a 60 Hz display")
    variants.add_argument("--pool", action="store_true", help="compare two and three drawables")
    parser.add_argument("log", nargs="?", type=Path, help="replay an existing capture")
    args = parser.parse_args()
    modes = POOL if args.pool else (LATE if args.late else MODES)
    report(analyze((args.log or capture(modes)).read_text(), modes))

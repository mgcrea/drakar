#!/usr/bin/env python3
"""What the main thread did in the slowest ticks of a `bench-mixed.py trace` recording.

usage: slow-ticks.py TRACE [--top N] [--depth N] [--tick SWEEP:TICK]

Prints each slow tick's share per framework pass, then the call tree of the slowest ones.
"""
import argparse
from collections import Counter
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile

spec = importlib.util.spec_from_file_location("profile_main", Path(__file__).with_name("profile.py"))
profile = importlib.util.module_from_spec(spec)
spec.loader.exec_module(profile)
SWEEPS = ("coldUp", "warmDown", "warmUp", "slowDown")
COUNT = 240


def ticks(trace, work):
    points = os.path.join(work, "points.xml")
    with open(points, "wb") as out:
        subprocess.run(["xcrun", "xctrace", "export", "--input", trace, "--xpath",
                        '//table[@schema="os-signpost" and @category="PointsOfInterest"]'], check=True, stdout=out)
    edges = profile.signpost_intervals(points, "WheelGap", COUNT * len(SWEEPS))
    xml = os.path.join(work, "time.xml")
    profile.export(trace, xml)
    found = {}
    for n, thread, weight, stack in profile.timed_samples(xml, edges):
        if thread.startswith("Main Thread"):
            found.setdefault(n, []).append((weight, stack))
    return found, edges


def tree(samples, depth, least):
    lines = []

    def walk(rows, level, at):
        while True:
            groups = {}
            for weight, stack in rows:
                if len(stack) > at:
                    groups.setdefault(stack[at], []).append((weight, stack))
            total = sum(w for w, _ in rows)
            # A chain of single callees says nothing: skip to where it forks.
            if len(groups) == 1 and sum(w for w, _ in next(iter(groups.values()))) == total and len(rows) > 1:
                at += 1
                continue
            break
        if level > depth:
            return
        for (name, binary), rows in sorted(groups.items(), key=lambda g: -sum(w for w, _ in g[1])):
            ms = sum(w for w, _ in rows) / 1e6
            if ms >= least:
                lines.append(f"{'  ' * level}{ms:5.1f} {name[:150]} [{binary}]")
                walk(rows, level + 1, at + 1)

    walk([(w, tuple(reversed(s))) for w, s in samples], 0, 0)
    return lines


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("trace")
    parser.add_argument("--top", type=int, default=8)
    parser.add_argument("--depth", type=int, default=14)
    parser.add_argument("--least", type=float, default=1.0)
    parser.add_argument("--tick")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="drakar-ticks-") as work:
        found, _ = ticks(args.trace, work)
    cost = {n: sum(w for w, _ in rows) / 1e6 for n, rows in found.items()}
    for i, name in enumerate(SWEEPS):
        own = [cost.get(n, 0) for n in range(i * COUNT, (i + 1) * COUNT)]
        passes = Counter()
        for n in range(i * COUNT, (i + 1) * COUNT):
            for weight, stack in found.get(n, []):
                passes[profile.pass_bucket(stack)] += weight / 1e6
        print(f"{name}: {sum(own):.0f} ms, " + ", ".join(f"{k} {v:.0f}" for k, v in passes.most_common()))
    if args.tick:
        sweep, tick = args.tick.split(":")
        chosen = [SWEEPS.index(sweep) * COUNT + int(tick)]
    else:
        chosen = sorted(cost, key=lambda n: -cost[n])[:args.top]
    for n in chosen:
        print(f"\n{SWEEPS[n // COUNT]}:{n % COUNT} {cost[n]:.0f} ms")
        print(*tree(found[n], args.depth, args.least), sep="\n")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""How busy the running Drakar's main thread is, and on what.

Attaches Instruments' Time Profiler to the running app for a while, then prints the main
thread's share of wall time, its heaviest app functions (inclusive) and its heaviest leaf
functions (self). Run the same scenario before and after a change and compare.

    scripts/profile.py [--seconds 30] [--pid PID] [--keep] [--top 40]

The Time Profiler barely slows the app; the SwiftUI template does (it symbolicates a
backtrace on every observation), so its timings are not to be trusted, only its counts.
Profile a Release build made here (`make build-release`): Debug's unoptimised code
inflates the app's own frames, and a notarized build should refuse the attach (not tried).
"""

import argparse
from bisect import bisect_right
import os
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from collections import Counter

APP_BINARIES = ("Drakar", "DrakarKit")


def running_pid():
    out = subprocess.run(["pgrep", "-x", "Drakar"], capture_output=True, text=True).stdout
    pids = out.split()
    if not pids:
        sys.exit("Drakar is not running")
    if len(pids) > 1:
        sys.exit(f"several Drakar processes ({', '.join(pids)}): pass --pid")
    return pids[0]


def record(pid, seconds, trace):
    subprocess.run(
        ["xcrun", "xctrace", "record", "--template", "Time Profiler", "--attach", pid,
         "--time-limit", f"{seconds}s", "--output", trace],
        check=True, stdout=subprocess.DEVNULL)


def export(trace, xml_path):
    query = '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]'
    with open(xml_path, "wb") as out:
        subprocess.run(["xcrun", "xctrace", "export", "--input", trace, "--xpath", query],
                       check=True, stdout=out)


def samples(xml_path, intervals=None):
    """(thread name, weight in ns, stack leaf first as (function, binary)) per sample."""
    times = {}
    frames, binaries, stacks, threads, weights = {}, {}, {}, {}, {}

    def frame(el):
        if el.get("ref"):
            return frames[el.get("ref")]
        binary = el.find("binary")
        name = ""
        if binary is not None:
            if binary.get("ref"):
                name = binaries.get(binary.get("ref"), "")
            else:
                name = binary.get("name", "")
                binaries[binary.get("id")] = name
        value = (el.get("name", "?"), name)
        frames[el.get("id")] = value
        return value

    for _, el in ET.iterparse(xml_path, events=("end",)):
        if el.tag != "row":
            continue
        thread = el.find("thread")
        if thread.get("ref"):
            tname = threads[thread.get("ref")]
        else:
            tname = thread.get("fmt")
            threads[thread.get("id")] = tname
        weight = el.find("weight")
        if weight.get("ref"):
            w = weights[weight.get("ref")]
        else:
            w = int(weight.text)
            weights[weight.get("id")] = w
        trace = el.find("tagged-backtrace")
        if trace is None:
            trace = el.find("backtrace")
        stack = ()
        if trace is not None:
            if trace.get("ref"):
                stack = stacks[trace.get("ref")]
            else:
                stack = tuple(frame(f) for f in trace.findall("frame"))
                stacks[trace.get("id")] = stack
        # Resolve every stack before filtering. Later rows can refer to skipped frames.
        if intervals is not None:
            timestamp = el.find("sample-time")
            if timestamp.get("ref"):
                t = times[timestamp.get("ref")]
            else:
                t = int(timestamp.text)
                times[timestamp.get("id")] = t
            if bisect_right(intervals, t) % 2 == 0:
                el.clear()
                continue
        yield tname, w, stack
        el.clear()


def jump_intervals(xml_path):
    """Return sorted, nonoverlapping CanvasWait boundaries in trace nanoseconds."""
    # xctrace can return the same events from two tables, with shared XML IDs.
    root = ET.parse(xml_path)
    refs = {el.get("id"): el.text for el in root.iter() if el.get("id")}

    def value(row, tag):
        el = row.find(tag)
        if el is None:
            return None
        return refs[el.get("ref")] if el.get("ref") else el.text

    edges = sorted({(int(value(row, "event-time")), value(row, "event-type"))
                    for row in root.iter("row") if value(row, "signpost-name") == "CanvasWait"})
    if not edges or len(edges) % 2 or any(
            kind != ("Begin" if i % 2 == 0 else "End") for i, (_, kind) in enumerate(edges)):
        raise ValueError("Missing or incomplete CanvasWait intervals")
    return [time for time, _ in edges]


def is_app(binary):
    return binary.split(".")[0] in APP_BINARIES


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--seconds", type=int, default=30)
    parser.add_argument("--pid")
    parser.add_argument("--jump-trace", help="Analyze CanvasWait intervals in a saved Instruments trace")
    parser.add_argument("--top", type=int, default=40)
    parser.add_argument("--keep", action="store_true", help="keep the .trace and print its path")
    args = parser.parse_args()

    pid = None if args.jump_trace else args.pid or running_pid()
    work = tempfile.mkdtemp(prefix="drakar-profile-")
    trace = os.path.join(work, "drakar.trace")
    xml_path = os.path.join(work, "time-profile.xml")
    try:
        intervals = None
        if args.jump_trace:
            trace = args.jump_trace
            points = os.path.join(work, "points.xml")
            with open(points, "wb") as out:
                subprocess.run(["xcrun", "xctrace", "export", "--input", trace, "--xpath",
                                '//table[@schema="os-signpost" and @category="PointsOfInterest"]'],
                               check=True, stdout=out)
            intervals = jump_intervals(points)
            if len(intervals) != 200:
                sys.exit(f"Expected 100 CanvasWait intervals, found {len(intervals)//2}")
            print("100 CanvasWait intervals")
        else:
            print(f"Recording Drakar ({pid}) for {args.seconds} s…", file=sys.stderr)
            record(pid, args.seconds, trace)
        export(trace, xml_path)

        per_thread = Counter()
        inclusive, leaf = Counter(), Counter()
        main_ns = count = 0
        framework = Counter()
        for thread, w, stack in samples(xml_path, intervals):
            per_thread[thread] += w
            if not thread.startswith("Main Thread"):
                continue
            main_ns += w
            count += 1
            if intervals:
                for name in ("GraphHost.flushTransactions", "NSHostingView.layout",
                             "NSHostingView.beginTransaction", "CA::Transaction::commit"):
                    if any(name in function for function, _ in stack):
                        framework[name] += w
            if stack:
                function, binary = stack[0]
                leaf[f"{function[:110]}  [{binary}]"] += w
            seen = set()
            for function, binary in stack:
                if is_app(binary) and function not in seen:
                    seen.add(function)
                    inclusive[function] += w

        wall_ns = (sum(end - start for start, end in zip(intervals[::2], intervals[1::2]))
                   if intervals else args.seconds * 1e9)
        if intervals:
            if not count:
                sys.exit("No main-thread samples inside CanvasWait")
            print(f"{count} main-thread samples, inclusive stack weights overlap")
            for name, weight in framework.most_common():
                print(f"  {weight/1e6:.0f} ms {name}")
            print(f"sampled main-thread weight {main_ns/1e6:.0f} ms across {wall_ns/1e6:.0f} ms "
                  "(whole samples can cross interval boundaries)")
        else:
            print(f"main thread busy: {100 * main_ns / wall_ns:.1f}% "
                  f"({main_ns / 1e6:.0f} ms of {args.seconds} s)")
        print(f"all threads: {sum(per_thread.values()) / 1e6:.0f} ms CPU")
        print("\nheaviest app functions on the main thread (inclusive):")
        skip = ("main()", "$main()", "entry_point")
        shown = 0
        for function, w in inclusive.most_common():
            if function == "main" or any(s in function for s in skip):
                continue
            print(f"  {w / 1e6:8.0f} ms {100 * w / max(main_ns, 1):5.1f}%  {function[:140]}")
            shown += 1
            if shown >= args.top:
                break
        print("\nheaviest leaves on the main thread (self):")
        for function, w in leaf.most_common(20):
            print(f"  {w / 1e6:8.0f} ms {100 * w / max(main_ns, 1):5.1f}%  {function}")
        if args.keep and not args.jump_trace:
            kept = os.path.join(tempfile.gettempdir(), f"drakar-{pid}-{os.getpid()}.trace")
            shutil.move(trace, kept)
            print(f"\ntrace: {kept}")
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()

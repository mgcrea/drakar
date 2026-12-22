"""Regression cases for callbacks arriving across jump benchmark boundaries."""
import json
from pathlib import Path
import runpy
import unittest

bench = runpy.run_path(str(Path(__file__).with_name("bench-remote.py")))
parse = bench["presentation_samples"]
summarize = bench["summarize_rounds"]


class PresentationTests(unittest.TestCase):
    def setUp(self):
        self.frames = [
            f"BENCH atlas frame {i}.000000 draw=2ms post=5ms present={i}ms coalesced=1"
            for i in range(1, 21)
        ]
        self.requests = [f"BENCH paced request {i}.000000" for i in range(1, 21)]

    def report(self, frames):
        return "\n".join(["BENCH paced begin", *self.requests, *frames, "BENCH paced end"])

    def test_eager_marker_required_on_each_measured_frame(self):
        for eager in (True, False):
            frames = [f"{frame} eager={int(eager)}" for frame in self.frames]
            parse(self.report(frames), eager=eager)
            for bad in (self.frames[0], f"{self.frames[0]} eager={int(not eager)}"):
                with self.assertRaisesRegex(ValueError, "eager display marker"):
                    parse(self.report([bad, *frames[1:]]), eager=eager)

    def test_split_marker_required_on_each_measured_frame(self):
        for split in (True, False):
            frames = [f"{frame} split={int(split)}" for frame in self.frames]
            parse(self.report(frames), split=split)
            with self.assertRaisesRegex(ValueError, "retry during split"):
                parse(self.report([*frames, "BENCH atlas retry 1.000000"]), split=split)
            for bad in (self.frames[0], f"{self.frames[0]} split={int(not split)}"):
                with self.assertRaisesRegex(ValueError, "split display marker"):
                    parse(self.report([bad, *frames[1:]]), split=split)

    def test_geometry_marker_required_on_each_current_frame(self):
        for geometry in (True, False):
            mark = f"geometry={int(geometry)}"
            frames = [f"{frame} {mark}" for frame in self.frames]
            with self.subTest(geometry=geometry, case="valid"):
                parse(self.report(frames), geometry=geometry)
            with self.subTest(geometry=geometry, case="older frame needs no marker"):
                old = "BENCH atlas frame 0.900000 draw=2ms post=0ms present=dropped coalesced=1"
                metrics, *_, older = parse(self.report([old, *frames]), geometry=geometry)
                self.assertEqual(older, 1)
                self.assertEqual(len(metrics["present"]), 20)
            with self.subTest(geometry=geometry, case="retry"), \
                    self.assertRaisesRegex(ValueError, "geometry"):
                parse(self.report([*frames, "BENCH atlas retry 1.000000"]), geometry=geometry)
            wrong = f"geometry={int(not geometry)}"
            for index in (0, len(frames) - 1):
                plain = self.frames[index]
                for line in (plain, f"{plain} {wrong}", f"{plain} {mark}0"):
                    broken = [*frames[:index], line, *frames[index + 1:]]
                    with self.subTest(geometry=geometry, bad=line), \
                            self.assertRaisesRegex(ValueError, "geometry"):
                        parse(self.report(broken), geometry=geometry)

    def test_dispatch_correlates_by_request(self):
        events = [f"BENCH dispatch {i}.000000 {i}.000100 {i-1}.020000 50" for i in range(1, 21)]
        frames = [f"BENCH atlas frame {i}.000000 draw=2ms post=17ms present=20ms coalesced=1"
                  for i in range(1, 21)]
        log = self.report([*events, *reversed(frames)])
        metrics = parse(log, dispatch=True)[0]
        self.assertEqual(metrics["ready"], [3] * 20)
        self.assertAlmostEqual(metrics["dispatch"][0], 0.1)
        self.assertEqual(metrics["phase_latency"], [20] * 20)
        self.assertTrue(all(n in (1, 2) for n in metrics["refresh"]))
        self.assertLess(max(metrics["grid_error"]), 0.001)
        with self.assertRaisesRegex(ValueError, "coverage"):
            summarize("bad", [parse(log, dispatch=True)] * 2)
        for bad in (log.replace(events[1], events[0]), log.replace("BENCH dispatch", "missing"),
                    log.replace("0.020000 50", "0.025000 50"),
                    log.replace("1.000100", "1.004000")):
            with self.assertRaises(ValueError):
                parse(bad, dispatch=True)

    def test_row_comparison_requires_active_optimization(self):
        for enabled in (False, True):
            tiles = [f"BENCH tile {i}.000000 mount=1 layout=1 notify=0 total=2 rows=3 swaps={int(enabled)}"
                     for i in range(1, 21)]
            report = self.report([*tiles, *self.frames])
            parse(report, reuse_rows=enabled)
            mixed = report.replace(f"swaps={int(enabled)}", f"swaps={int(not enabled)}", 1)
            with self.assertRaisesRegex(ValueError, "row"):
                parse(mixed, reuse_rows=enabled)
            with self.assertRaisesRegex(ValueError, "row"):
                parse(report, reuse_rows=not enabled)
            with self.assertRaisesRegex(ValueError, "row"):
                parse(report.replace("swaps=", "missing=", 1), reuse_rows=enabled)
            with self.assertRaisesRegex(ValueError, "retry"):
                parse(self.report([*tiles, *self.frames, "BENCH atlas retry 1.000000"]), reuse_rows=enabled)

    def test_geometry_defaults_to_unchecked(self):
        mixed = [f"{frame} geometry={i % 2}" for i, frame in enumerate(self.frames)]
        for frames in (self.frames, mixed):
            metrics, retried, retries, older = parse(self.report(frames))
            self.assertEqual(len(metrics["present"]), 20)
            self.assertEqual((retried, retries, older), (0, 0, 0))

    def test_late_burst_does_not_change_percentiles(self):
        old = "BENCH atlas frame 0.900000 draw=2ms post=0ms present=dropped coalesced=1"
        summary = summarize("atlas", [parse(self.report([old, *reversed(self.frames)]))])
        self.assertIn("1 late burst", summary[0])
        self.assertIn("median 10.50 ms, p90 18.00 ms", summary[-1])

    def test_pooled_percentiles_use_individual_frames(self):
        normal = parse(self.report(self.frames))
        slow = parse(self.report([frame.replace("present=", "present=9") for frame in self.frames]))
        summary = summarize("atlas", [normal, normal, slow])
        self.assertIn("0/60 jumps", summary[0])
        self.assertIn("median 15.50 ms, p90 914.00 ms", summary[-1])

    def test_draw_wait_matches_the_request_even_in_reverse_order(self):
        tiles = [f"BENCH tile {i}.000000 mount=0.1 layout=0.2 notify=0.1 total=1.5 rows=3"
                 for i in range(1, 21)]
        data = parse(self.report([*tiles, *reversed(self.frames)]))
        self.assertEqual(data[0]["wait"], [0.5] * 20)
        with self.assertRaises(ValueError):
            parse(self.report([*tiles[:-1], *self.frames]))

    def test_profile_requires_one_gap_per_request_in_order(self):
        requests = [f"BENCH paced request {i}.000000" for i in range(100)]
        frames = [f"BENCH atlas frame {i}.000000 draw=5ms post=20ms present=26ms coalesced=1"
                  for i in range(100)]
        gaps = [f"BENCH gap {i}.000000 elapsed={i % 2 + 3}.0 cpu=2.0" for i in range(100)]
        def profile(lines):
            return parse("\n".join(["BENCH paced begin", *requests, *frames, *lines,
                                    "BENCH paced end"]), 100)
        result = summarize("profile", [profile(gaps)])
        self.assertIn("top: median 3.000", result[1])
        self.assertIn("bottom: median 4.000", result[2])
        for bad in [gaps[:-1], gaps[::-1], gaps + [gaps[0]]]:
            with self.assertRaises(ValueError):
                profile(bad)

    def test_native_clear(self):
        frames = [
            f"BENCH atlas frame {i}.000000 draw=0.333ms post=31.065ms acquire=0.105ms "
            "submit=0.658ms present=32.161ms coalesced=1"
            for i in range(1, 21)
        ]
        metrics, retried, retries, older = parse(self.report(frames))
        self.assertEqual(metrics["present"], [32.161] * 20)
        self.assertEqual((retried, retries, older), (0, 0, 0))
        frames[0] = "BENCH atlas frame 1.000000 present=dropped coalesced=1"
        with self.assertRaises(ValueError):
            parse(self.report(frames))

    def test_invalid_runs(self):
        first, *rest = self.frames
        for bad in ["", rest[0], first.replace("present=1ms", "present=dropped"),
                    first.replace("coalesced=1", "coalesced=2"), first.replace("1.000000", "21.000000"),
                    first + "\nBENCH atlas extra submission"]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                parse(self.report([bad, *rest]))


class ScrollTests(unittest.TestCase):
    """`parse_scroll(text, mode)` reads the one `BENCH scroll {json}` line of a run."""

    def setUp(self):
        self.parse = bench.get("parse_scroll")
        self.assertIsNotNone(self.parse, "bench-remote.py has no parse_scroll")

    def result(self, renderer="standard", **changes):
        shown = {"submitted": 0, "shown": 0, "dropped": 0} if renderer == "standard" else \
            {"submitted": 240, "shown": 236, "dropped": 4}
        data = {"renderer": renderer, "ticks": 240, "hz": 120, "width": 900, "height": 700,
                "scale": 2, "history": 400, "distance": 2880.0, "elapsed": 2.01,
                "mainMS": 812.5, "cpuMS": 1240.0, "peakMiB": 310.4, "longTicks": 3,
                "p90MS": 8.6, **shown}
        data.update(changes)
        return {key: value for key, value in data.items() if value is not ...}

    def log(self, *results):
        lines = [f"BENCH scroll {json.dumps(result)}" for result in results]
        return "\n".join(["Test Suite 'Scroll' started", "BENCH viewport 900 700 2 120",
                          *lines, "Test Suite 'Scroll' passed"])

    def test_valid_runs_parse(self):
        for renderer in ("standard", "atlas"):
            with self.subTest(renderer=renderer):
                expected = self.result(renderer)
                parsed = self.parse(self.log(expected), renderer)
                self.assertIsInstance(parsed, dict)
                for key, value in expected.items():
                    self.assertEqual(parsed[key], value, key)

    def test_hybrid_requires_live_metal_and_retained_sweep(self):
        row = self.result("hybrid", submitted=0, shown=0, dropped=0)
        strips = "BENCH strips draws=0 hits=30 bytes=704064 cachedTicks=240\n"
        live = "BENCH hybrid live=400 shown=399 dropped=1\n"
        self.assertEqual(self.parse(live + strips + self.log(row), "hybrid"), row)
        for incomplete in (live, strips, live + live + strips, live.replace("400", "1") + strips, live.replace("399", "0").replace("dropped=1", "dropped=400") + strips):
            with self.assertRaises(ValueError):
                self.parse(incomplete + self.log(row), "hybrid")

    def test_retained_has_no_drawable_timestamps(self):
        row = self.result("retained", submitted=0, shown=0, dropped=0)
        marker = "BENCH strips draws=0 hits=14 bytes=512000 cachedTicks=240\n"
        self.assertEqual(self.parse(marker + self.log(row), "retained"), row)
        for bad in ("", marker.replace("hits=14", "hits=0"), marker.replace("240", "239")):
            with self.assertRaises(ValueError):
                self.parse(bad + self.log(row), "retained")
        with self.assertRaises(ValueError):
            self.parse(self.log(self.result("retained")), "retained")

    def test_atlas_with_nothing_dropped_parses(self):
        result = self.result("atlas", submitted=240, shown=240, dropped=0)
        self.assertEqual(self.parse(self.log(result), "atlas")["dropped"], 0)

    def test_distance_within_two_percent_of_target(self):
        for distance in (2880 * 0.981, 2880 * 1.019):
            with self.subTest(distance=distance):
                parsed = self.parse(self.log(self.result(distance=distance)), "standard")
                self.assertAlmostEqual(parsed["distance"], distance)
        for distance in (2700, 2880 * 0.97, 2880 * 1.03, 0, -2880):
            with self.subTest(distance=distance), self.assertRaises(ValueError):
                self.parse(self.log(self.result(distance=distance)), "standard")

    def test_wrong_mode(self):
        for renderer, mode in (("standard", "atlas"), ("atlas", "standard"),
                               ("atlas", "metal"), ("metal", "metal")):
            with self.subTest(renderer=renderer, mode=mode), self.assertRaises(ValueError):
                self.parse(self.log(self.result(renderer)), mode)

    def test_exactly_one_line(self):
        result = self.result()
        for bad in ("", self.log(), self.log(result, result),
                    self.log(result, self.result(distance=2870.0)),
                    "BENCH scroll " + json.dumps(result, indent=2),
                    self.log(result).replace("BENCH scroll {", "BENCH scroll {broken", 1)):
            with self.subTest(bad=bad[:60]), self.assertRaises(ValueError):
                self.parse(bad, "standard")

    def test_every_key_required(self):
        for renderer in ("standard", "atlas"):
            for key in self.result(renderer):
                with self.subTest(renderer=renderer, missing=key), self.assertRaises(ValueError):
                    result = self.result(renderer)
                    del result[key]
                    self.parse(self.log(result), renderer)

    def test_ticks_must_be_240(self):
        for ticks in (239, 241, 0):
            with self.subTest(ticks=ticks), self.assertRaises(ValueError):
                self.parse(self.log(self.result(ticks=ticks)), "standard")

    def test_standard_presents_nothing(self):
        for counts in ({"submitted": 1, "shown": 1, "dropped": 0},
                       {"submitted": 0, "shown": 0, "dropped": 1},
                       {"submitted": 0, "shown": 1, "dropped": 0}):
            with self.subTest(**counts), self.assertRaises(ValueError):
                self.parse(self.log(self.result(**counts)), "standard")

    def test_atlas_presentation_must_add_up(self):
        for counts in ({"submitted": 0, "shown": 0, "dropped": 0},
                       {"submitted": 240, "shown": 236, "dropped": 3},
                       {"submitted": 240, "shown": 240, "dropped": 1},
                       {"submitted": 239, "shown": 240, "dropped": 0}):
            with self.subTest(**counts), self.assertRaises(ValueError):
                self.parse(self.log(self.result("atlas", **counts)), "atlas")

    def test_invalid_scroll_timing_and_renderer(self):
        for changes in ({"elapsed": 0.1}, {"elapsed": 4.0}, {"mainMS": 1500}, {"shown": 0, "dropped": 240}):
            with self.subTest(**changes), self.assertRaises(ValueError):
                self.parse(self.log(self.result("atlas", **changes)), "atlas")
        with self.assertRaises(ValueError):
            self.parse("BENCH atlas fallback\n" + self.log(self.result("atlas")), "atlas")
        with self.assertRaises(ValueError):
            self.parse(self.log(self.result()).replace("310.4", "1e999"), "standard")

    def test_visibility_transitions_in_measurement(self):
        for event in ("suspended", "resumed"):
            log = f"BENCH {event} reason=occluded surface=transcript measured=true\n" + self.log(self.result("atlas"))
            with self.assertRaises(ValueError):
                self.parse(log, "atlas")
            self.parse(log.replace("measured=true", "measured=false"), "atlas")

    def test_producer_observation_and_workloads(self):
        report = bench["producer_summary"]
        rounds = []
        for mode in bench["PRODUCER_MODES"]:
            kind, renderer = mode.split("-")
            turns = 6 if kind == "multi" else 1
            rounds.append(f"{mode} idle=99 99\n"
                          f"BENCH producer mode={kind} turns={turns} writerMS=10020.5 observedMS=10030.5\n"
                          f"BENCH streaming: 1000 tokens over 10.5 s, {61+turns} entries; main thread 2134 ms \n"
                          + ("BENCH hybrid live=250 shown=249 dropped=1\n" if renderer == "hybrid" else ""))
        self.assertEqual(len(report(rounds)), 6)
        self.assertIn("observed minus marker 10.0 ms", report(rounds)[0])
        indicator = [r + ("BENCH atlas fallback surface=indicator reason=retryLimit\n"
                          if "-hybrid" in r else "") for r in rounds]
        self.assertIn("indicator fallbacks 2", " ".join(report(indicator)))
        for fallback in ("BENCH atlas fallback", "BENCH atlas fallback surface=transcript reason=retryLimit"):
            with self.assertRaises(ValueError):
                report([r + fallback + "\n" for r in rounds])
        earlier = [r.replace("10030.5", "10010.5") for r in rounds]
        self.assertIn("observed minus marker -10.0 ms", report(earlier)[0])
        self.assertEqual(bench["PRODUCER_MODES"], bench["PRODUCER_MODES"][::-1])
        for old, new in (("10030.5", "0"), ("turns=6", "turns=1"), ("1000 tokens", "500 tokens"),
                         ("shown=249", "shown=248"), ("writerMS", "missing")):
            with self.assertRaises(ValueError):
                report([r.replace(old, new) for r in rounds])
        with self.assertRaises(ValueError):
            report(rounds[:-1])

    def test_viewport_requires_matching_presentations(self):
        modes = bench["VIEWPORT_MODES"]
        self.assertEqual(modes, modes[::-1])
        rounds = []
        for mode in modes:
            kind, renderer = mode.split("-")
            turns = 6 if kind == "multi" else 1
            rounds.append(f"{mode} idle=99 99\n"
                          f"BENCH producer mode={kind} turns={turns} writerMS=10020 observedMS=10030\n"
                          f"BENCH streaming: 1000 tokens over 10.5 s, {61+turns} entries; main thread 2134 ms \n"
                          f"BENCH {renderer} live=250 shown=249 dropped=1\n")
        report = bench["producer_summary"]
        summary = report(rounds, modes)
        self.assertEqual(len(summary), 6)
        for scope in ("viewport", "live row"):
            self.assertIn(f"{scope} submitted/shown/dropped per run 250/249/1, 250/249/1",
                          " ".join(summary))
        for replacement in ("hybrid live=", "missing=", "atlas live=1 shown=1 dropped=0\n"):
            with self.assertRaises(ValueError):
                report([r.replace("atlas live=", replacement) for r in rounds], modes)
        with self.assertRaises(ValueError):
            report(rounds, bench["PRODUCER_MODES"])

    def test_drawing_ahead_while_streaming_proves_its_placement(self):
        modes = bench["AHEAD_MODES"]
        for mode in set(modes):
            self.assertEqual(modes.count(mode), 4)
            self.assertEqual(sum(i for i, m in enumerate(modes) if m == mode), 22)
        rounds = []
        for mode in modes:
            kind, renderer = mode.split("-")
            ahead, rows = renderer != "overlay", 0 if renderer == "detached" else 9
            rounds.append(f"{mode} idle=99 99\n"
                          f"BENCH producer mode={kind} turns=1 writerMS=10020 observedMS=10030\n"
                          f"BENCH placement ahead={int(ahead)} rows={rows}\n"
                          f"BENCH streaming: 1000 tokens over 10.5 s, 62 entries; main thread 2134 ms \n"
                          f"BENCH atlas live=250 shown=249 dropped=1\n")
        report = bench["producer_summary"]
        summary = report(rounds, modes)
        self.assertEqual(len(summary), 3)
        self.assertTrue(all("viewport submitted" in line for line in summary))
        for old, new in (("ahead=1", "ahead=0"), ("rows=9", "rows=0"), ("rows=0", "rows=9"), ("BENCH placement", "BENCH other")):
            with self.subTest(old=old), self.assertRaises(ValueError):
                report([r.replace(old, new) for r in rounds], modes)

    def test_row_comparison_is_balanced(self):
        modes = bench["ROW_MODES"]
        for arm in ("wheelCovered", "wheelFlat"):
            self.assertEqual(sum(i for i, mode in enumerate(modes) if mode == arm), 60)
        lines = bench["schedule_report"](self.isolated_log(modes))
        self.assertEqual(sum("checkers=00" in line for line in lines), 16)

    def test_translation_requires_measured_hits(self):
        summary = bench["buffer_summary"]
        control = "BENCH buffers hits=0 submitted=240\n"
        sample = control.replace("hits=0", "hits=215")
        result = {"submitted": 240}
        self.assertEqual(summary(sample, "translated", result), "buffer hits 215/240")
        self.assertEqual(summary(control, "atlas", result), "buffer hits 0/240")
        for bad in ("", sample + sample, control, sample.replace("215", "241"),
                    sample.replace("240", "239")):
            with self.assertRaises(ValueError):
                summary(bad, "translated", result)
        with self.assertRaises(ValueError):
            summary(sample, "atlas", result)

    def test_history_separates_first_visits_and_replay(self):
        report = bench["history_summary"]
        rounds = [f"{mode} idle=99 99\nBENCH resources before=1048576 after=2097152 gpuDelta=0\nBENCH scroll {{}}\n"
                  f"BENCH route {list(range(1, 41))}\n" for mode in bench["HISTORY_MODES"]]
        summary = " ".join(report(rounds))
        self.assertIn("hybrid first n=80 median 10.500 ms p90 18.000", summary)
        self.assertIn("atlas replay n=80 median 30.500 ms p90 38.000", summary)
        self.assertIn("1.0 -> 2.0 MiB", summary)
        self.assertIn("GPU counter delta unavailable", summary)
        with self.assertRaises(ValueError):
            report([r + "BENCH unmeasured surface fallback\n" for r in rounds])
        for bad in (rounds[:-1], rounds[1:] + rounds[:1],
                    *[[rounds[0].replace(old, new), *rounds[1:]] for old, new in
                      (("before=1048576", "before=0"), ("40]", "NaN]"), (", 40]", "]"),
                       ("BENCH resources", "other"), ("BENCH route", "other"))]):
            with self.assertRaises(ValueError):
                report(bad)

    def test_parity_requires_matching_workloads(self):
        modes = bench["PARITY_MODES"]
        self.assertEqual(modes.count("standard"), 4)
        self.assertEqual(modes, ["standard", "hybrid", "hybrid", "standard", "hybrid", "standard", "standard", "hybrid"])
        rounds = [f"{mode} idle=99 99\n"
                  "BENCH streaming: 400 tokens over 5.2 s, 62 entries; main thread 1600 ms "
                  "(30.8% of a core, 4.00 ms a token); idle control 1 ms over 5.0 s\n"
                  "BENCH navigation: 10 tab switches median 20.0 ms, p90 25.0 ms, max 30.0 ms, "
                  "main thread 80 ms; 20 scrolls over 50000 pt of a 10000 pt transcript "
                  "median 1.5 ms, p90 2.0 ms, max 3.0 ms, main thread 20 ms" for mode in modes]
        report = bench["parity_summary"]
        self.assertIn("jump 1.50 ms", report(rounds)[0])
        for bad in (rounds[:-1], rounds[1:] + rounds[:1], [rounds[0].replace("400 tokens", "399 tokens")] + rounds[1:],
                    [rounds[0].split("BENCH navigation")[0]] + rounds[1:]):
            with self.assertRaises(ValueError):
                report(bad)

    def test_scroll_rounds_match(self):
        for key in ("hz", "width", "height", "history", "scale"):
            rounds = [(1, "standard", self.result()), (2, "atlas", self.result("atlas", **{key: 42}))]
            with self.subTest(key=key):
                self.assertTrue(bench["summarize_scroll"](rounds)[1])

    def test_missing_presentation(self):
        for renderer in ("standard", "atlas"):
            missing = self.result(renderer, submitted=..., shown=..., dropped=...)
            with self.subTest(renderer=renderer), self.assertRaises(ValueError):
                self.parse(self.log(missing), renderer)


    def schedule_fixture(self):
        ticks = [10 + i / 120 for i in range(241)]
        rows = [self.log(self.result("atlas", shown=239, dropped=1, elapsed=2, longTicks=0)),
                "BENCH schedule atlas lead=0 flushes=0",
                "BENCH callbacks " + json.dumps(ticks),
                "BENCH targets " + json.dumps([t + 1 / 120 for t in ticks]),
                "BENCH intervals " + json.dumps([1000 / 120] * 240)]
        for i in range(240):
            frame = dict(id=i+1, tick=i+1, retry=0, committed=True, completed=True,
                         dropped=i == 0, acquireMS=0.1, geometryMS=0.2, encodeMS=0.1, scheduleMS=0.3)
            if i:
                frame.update(presentedTime=ticks[i] + 0.016, presentationMS=15)
            rows.append("BENCH render " + json.dumps(frame))
        return "\n".join(rows)

    def test_overscan_evidence(self):
        rounds = []
        for mode in bench["OVERSCAN_MODES"]:
            log = self.schedule_fixture().replace("atlas lead=", f"{mode} lead=")
            coverage = "BENCH covered 240\n" if mode == "wheelOverscan" else ""
            rounds.append(f"Round {mode} idle=99 99\nBENCH driver start=9.9 synchronous=0\n"
                          f"BENCH wheel moves=240 ticks=[]\n{coverage}{log}\n")
        log = "".join(rounds)
        self.assertEqual(sum("redraw only" in line for line in bench["schedule_report"](log)), 8)
        directional = log.replace("wheelControl", "wheelDirectional").replace(
            "schedule wheelDirectional", "covered 240\nBENCH schedule wheelDirectional")
        self.assertEqual(sum("redraw only" in line for line in bench["schedule_report"](directional)), 8)
        with self.assertRaises(ValueError):
            bench["schedule_report"](directional.replace("covered 240", "covered 239"))
        cpu = directional.replace("wheelOverscan", "wheelQuiet")
        for mode, calls in (("wheelDirectional", 240), ("wheelQuiet", 0)):
            cpu = cpu.replace(f"BENCH schedule {mode}",
                              f"BENCH cpu step=4000000 event=1000000 wheel=2500000\n"
                              f"BENCH tiling calls=240 ns=2000000 refills=0\n"
                              f"BENCH components visible={calls} ns={calls * 100} update=3000000\n"
                              f"BENCH schedule {mode}")
        self.assertEqual(sum("stepMS=4.000" in line for line in bench["schedule_report"](cpu)), 8)
        for old, new in (("visible=0", "visible=1"), ("step=4000000", "step=1"), ("calls=240", "calls=239")):
            with self.assertRaises(ValueError):
                bench["schedule_report"](cpu.replace(old, new))
        edge = directional.replace("wheelOverscan", "wheelEdge")
        for mode, count in (("wheelDirectional", 0), ("wheelEdge", 239)):
            edge = edge.replace(f"BENCH schedule {mode}",
                                f"BENCH tiling calls=240 ns=2000000 refills={count}\nBENCH schedule {mode}")
        self.assertEqual(sum("tileCPUms=2.000" in line for line in bench["schedule_report"](edge)), 8)
        for value in (0, 1, 240):
            with self.assertRaises(ValueError):
                bench["schedule_report"](edge.replace("refills=239", f"refills={value}"))
        for old, new in (("covered 240", "covered 239"), ("moves=240", "moves=239"),
                         ("ticks=[]", "ticks=[1, 2]"), ("flushes=0", "flushes=1")):
            with self.assertRaises(ValueError):
                bench["schedule_report"](log.replace(old, new, 1))

    def isolated_log(self, modes):
        rounds = []
        for mode in modes:
            syncs = 24 if mode == "wheelLazy" else 0
            covered = 200 if mode in ("wheelCovered", "wheelFlat") else 0
            calls = syncs or 240 - covered
            log = self.schedule_fixture().replace("atlas lead=", f"{mode} lead=")
            rounds.append(
                f"Round {mode} idle=99 99\nBENCH driver start=9.9 synchronous=0\n"
                f"BENCH census mainChecker={int(mode == 'wheelDirectional')} performanceChecker={int(mode == 'wheelDirectional')} views=90 hidden=0 "
                f"hosting={0 if mode == 'wheelBare' else 4} areas=5 hiddenAreas=0\n"
                f"BENCH cpu step=4000000 event=1000000 wheel=2500000\nBENCH covered 240\n"
                f"BENCH isolation bare={int(mode == 'wheelBare')} syncs={syncs} covered={covered} rows={0 if mode == 'wheelFlat' else 6}\n"
                f"BENCH wheel moves=240 ticks=[]\n"
                f"BENCH components visible={calls + covered} ns=100 update=3000000\n"
                f"BENCH tiling calls={calls} ns=2000000 refills=0\n{log}\n")
        return "".join(rounds)

    def test_isolated_arms_prove_their_condition(self):
        modes = bench["ISOLATE_MODES"]
        for arm in bench["ISOLATE_ARMS"]:
            self.assertEqual(sum(i for i, mode in enumerate(modes) if mode == arm), 46)
            self.assertEqual(modes.count(arm), 4)
        log = self.isolated_log(modes)
        lines = bench["schedule_report"](log)
        self.assertEqual(sum("checkers=" in line for line in lines), 24)
        self.assertEqual(sum(line.startswith("Pooled ") for line in lines), 6)
        for old, new in (("covered 240", "covered 239"), ("moves=240", "moves=239"), ("bare=1", "bare=0"),
                         ("hosting=0", "hosting=2"), ("census", "other"), ("syncs=24", "syncs=0"),
                         ("mainChecker=1", "mainChecker=0"), ("performanceChecker=1", "performanceChecker=0"),
                         ("mainChecker=0", "mainChecker=1"), ("covered=200", "covered=0"),
                         ("rows=0", "rows=6"), ("rows=6", "rows=0"), ("visible=240", "visible=40")):
            with self.subTest(old=old), self.assertRaises(ValueError):
                bench["schedule_report"](log.replace(old, new, 1))

    def test_drawable_depth(self):
        rounds = []
        for mode in bench["DEPTH_MODES"]:
            direct = mode.startswith("wheelDirect")
            log = self.schedule_fixture().replace("atlas lead=0 flushes=0", f"{mode} lead=0 flushes=2")
            if direct:
                log = log.replace(', "scheduleMS": 0.3', '')
            txn = "false" if direct else "true"
            rounds.append(f"Round {mode} idle=99 99\nBENCH driver start=9.9 synchronous=2\n"
                          f"BENCH drawableLimit {mode[-1]}\nBENCH wheel moves=240 ticks=[1, 2]\n"
                          f"BENCH layer transaction={txn} sync=true\n{log}\n")
        output = "".join(rounds)
        report = bench["schedule_report"](output)
        self.assertEqual(sum("p99=0.100 max=0.100 over budget=0/960" in line for line in report), 4)
        for old, new in (("drawableLimit 2", "drawableLimit 3"), ("drawableLimit", "missing"),
                         ('"acquireMS": 0.1', '"acquireMS": -1')):
            with self.assertRaises(ValueError):
                bench["schedule_report"](output.replace(old, new, 1))

    def test_layer_probe_requires_actual_layer_and_wait_evidence(self):
        rounds = []
        for mode in bench["LAYER_MODES"]:
            direct = mode in ("wheelDirect", "wheelDirectFree")
            txn = "false" if direct else "true"
            sync = "false" if mode.endswith("Free") else "true"
            log = self.schedule_fixture().replace("atlas lead=0 flushes=0", f"{mode} lead=0 flushes=2")
            if direct:
                log = log.replace(', "scheduleMS": 0.3', '')
            rounds.append(f"Round {mode} idle=99 99\nBENCH driver start=9.9 synchronous=2\n"
                          f"BENCH wheel moves=240 ticks=[1, 2]\nBENCH layer transaction={txn} sync={sync}\n{log}\n")
        report = bench["schedule_report"]("".join(rounds))
        self.assertEqual(sum("steady n=940" in line for line in report), 4)
        self.assertEqual(sum("presentation gaps over 1.5 refresh periods 0/952" in line for line in report), 4)
        self.assertEqual(sum("target offset median=7.667 ms" in line for line in report), 4)
        self.assertEqual(sum("absolute residual p95=0.667 ms" in line for line in report), 4)
        timed = []
        for mode, log in zip(bench["TIME_MODES"], rounds):
            if mode in bench["TIMED"]:
                log = log.replace("wheelDirect", mode).replace("wheelTxnFree", mode)
                log = log.replace("transaction=true", "transaction=false").replace("sync=true", "sync=false")
                log = log.replace(', "scheduleMS": 0.3', '')
                requested = [10 + i / 120 - bench["TIMED"][mode] / 1000 for i in range(1, 241)]
                log += "BENCH requests " + json.dumps(requested) + "\n"
            timed.append(log)
        output = "".join(timed)
        self.assertEqual(sum("minus request" in line for line in bench["schedule_report"](output)), 2)
        with self.assertRaisesRegex(ValueError, "request mismatch"):
            bench["schedule_report"](output.replace("BENCH requests [10.", "BENCH requests [11.", 1))
        paced = []
        for mode, log in zip(bench["PACE_MODES"], rounds):
            if mode in bench["PACED"]:
                lead = bench["PACED"][mode]
                log = log.replace("wheelDirect", mode).replace("wheelTxnFree", mode)
                log = log.replace("transaction=true", "transaction=false").replace("sync=true", "sync=false")
                log = log.replace(', "scheduleMS": 0.3', '')
                log += f"BENCH pacing lead={lead} samples=240 overruns=0 median={lead}.0\n"
            paced.append(log)
        output = "".join(paced)
        self.assertEqual(sum("median wheel step lead" in line for line in bench["schedule_report"](output)), 8)
        for bad in ("nan", "-1", "8.0"):
            with self.assertRaises(ValueError):
                bench["schedule_report"](output.replace("median=4.0", "median=" + bad))
        sample = rounds[1]
        for old, new in (("transaction=false", "transaction=true"), ("sync=true", "sync=false"),
                         ("BENCH layer", "absent"), ("BENCH layer", "BENCH layer extra\nBENCH layer"),
                         ('"retry": 0', '"retry": 0, "scheduleMS": 0.1')):
            with self.assertRaises(ValueError):
                bench["schedule_round"](sample.replace(old, new), "wheelDirect")

    def test_wheel_trace_requires_actual_moves_and_start_ticks(self):
        rounds = []
        for mode in bench["WHEEL_MODES"]:
            ticks = [1, 2] if mode == "wheelFast" else []
            log = self.schedule_fixture().replace("atlas lead=0 flushes=0",
                                                   f"{mode} lead=0 flushes={len(ticks)}")
            rounds.append(f"Round {mode} idle=99 99\nBENCH driver start=9.9 synchronous={len(ticks)}\n"
                          f"BENCH wheel moves=240 ticks={ticks}\n{log}\n")
        report = bench["schedule_report"]("".join(rounds))
        self.assertEqual(sum("steady n=940" in line for line in report), 2)
        for old, new in (("moves=240", "moves=239"), ("ticks=[1, 2]", "ticks=[1, 3]"),
                         ("synchronous=2", "synchronous=0"),
                         ("BENCH driver", "absent")):
            with self.assertRaises(ValueError):
                bench["schedule_round"](rounds[0].replace(old, new), "wheelFast")

    def test_boundary_report_separates_calls(self):
        order = bench["BOUNDARY_MODES"]
        rounds = []
        for mode in order:
            display = int(mode in ("displayOnly", "twoFlush"))
            flush = int(mode in ("flushOnly", "twoFlush"))
            stages = [[i, display, flush, display, flush * (1 - display)] for i in (1, 2)]
            log = self.schedule_fixture().replace("atlas lead=0 flushes=0",
                                                   f"{mode} lead=0 flushes={2 * flush}")
            rounds.append(f"Round {mode} idle=99 99\nBENCH driver start=9.9 synchronous={2 * max(display, flush)}\n"
                          f"BENCH boundary {json.dumps(stages)}\n{log}\n")
        report = bench["schedule_report"]("".join(rounds))
        self.assertEqual(sum("first tick shown first 0/4" in line for line in report), 4)
        self.assertIn("flushOnly tick 2 submissions display=0 flush=4", report)
        self.assertIn("twoFlush tick 1 submissions display=4 flush=0", report)
        self.assertIn("atlas ticks 3-5 n=12 medianMS=16.000", report)
        sample = rounds[order.index("displayOnly")]
        for old, new in (("synchronous=2", "synchronous=1"), ("BENCH boundary", "absent"),
                         ("[2, 1, 0, 1, 0]", "[2, 1, 0, 0, 1]"), ("[2, 1", "[1, 1")):
            with self.assertRaises(ValueError):
                bench["schedule_round"](sample.replace(old, new), "displayOnly", True)

    def test_two_flush_requires_two_attempts(self):
        log = self.schedule_fixture().replace("atlas lead=0 flushes=0", "twoFlush lead=0 flushes=2")
        bench["schedule_round"](log, "twoFlush")
        with self.assertRaises(ValueError):
            bench["schedule_round"](log.replace("flushes=2", "flushes=1"), "twoFlush")

    def test_schedule_counts_latency_from_first_move(self):
        _, data = bench["schedule_round"](self.schedule_fixture(), "atlas")
        self.assertEqual(data["first"], 2)
        self.assertAlmostEqual(data["response"], 16 + 1000 / 120)
        self.assertAlmostEqual(data["steady"][0], 16)
        self.assertEqual(len(data["steady"]), 238)
        self.assertEqual(set(data["refreshes"]), {1})

    def test_schedule_reports_link_start_when_available(self):
        log = "BENCH driver start=9.9 synchronous=0\n" + self.schedule_fixture()
        _, data = bench["schedule_round"](log, "atlas")
        self.assertAlmostEqual(data["startup"], 100 + data["response"])
        with self.assertRaises(ValueError):
            bench["schedule_round"](log.replace("synchronous=0", "synchronous=1"), "atlas")

    def test_schedule_records_unsubmitted_tick(self):
        log = self.schedule_fixture()
        lines = [line for line in log.splitlines() if not line.startswith("BENCH render ") or '"tick": 240,' not in line]
        log = "\n".join(lines).replace('"shown": 239', '"shown": 238').replace('"submitted": 240', '"submitted": 239')
        _, data = bench["schedule_round"](log, "atlas")
        self.assertEqual(data["missing"], [240])

    def test_schedule_rejects_bad_evidence(self):
        log = self.schedule_fixture()
        for bad in (log.replace('"tick": 2,', '"tick": 1,', 1),
                    log.replace("flushes=0", "flushes=1"),
                    log.replace("BENCH callbacks [10.0,", "BENCH callbacks [9.0,"),
                    log.replace("BENCH targets", "missing"),
                    log.replace('"presentationMS": 15', '"presentationMS": 25')):
            with self.assertRaises(ValueError):
                bench["schedule_round"](bad, "atlas")

    def test_schedule_report_requires_all_rounds(self):
        with self.assertRaises(ValueError):
            bench["schedule_report"]("Round atlas idle=95 96\n" + self.schedule_fixture())


class TraceTests(unittest.TestCase):
    def setUp(self):
        self.rows = [dict(id=i, tick=i, retry=0, committed=True, completed=True, dropped=i == 2,
                          acquireMS=0.1, geometryMS=0.2, encodeMS=0.3, scheduleMS=0.4)
                     for i in range(1, 4)]
        self.rows[0].update(presentedTime=1.0, presentationMS=30)
        self.rows[2].update(presentedTime=1.033, presentationMS=32)

    def report(self):
        text = "BENCH intervals [16,17,16]\n" + "\n".join("BENCH render " + json.dumps(row) for row in self.rows)
        return bench["summarize_frames"](text, dict(submitted=3, dropped=1, ticks=3))

    def test_middle_drop_and_optional_gpu(self):
        lines = self.report()
        self.assertIn("drop id=2 tick=2 retry=0 nextCallbackMS=17.000 neighbourGapMS=33.000", lines)
        self.assertFalse(any("gpuMS" in line for line in lines))

    def test_incomplete_or_contradictory_frames(self):
        for change in (dict(id=1), dict(tick=0), dict(failure="gpuCommand"), dict(dropped=False),
                       dict(completed=False), dict(presentationMS=0), dict(gpuMS=float("nan"))):
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.rows[1] = dict(self.rows[1], **change)
                self.report()
            self.setUp()

    def test_unsubmitted_refusal_is_identified(self):
        self.rows.append(dict(id=4, tick=3, committed=False, failure="targetDevice"))
        with self.assertRaisesRegex(ValueError, "attempt 4 tick 3 failed: targetDevice"):
            self.report()

    def test_reuse_requires_evidence(self):
        check = bench["validate_row_cache"]
        self.assertEqual(check("BENCH row-cache enabled=true hits=101 total=110\nBENCH recovery presented", "atlas"), (101, 110))
        self.assertEqual(check("BENCH row-cache enabled=false hits=0 total=110\nBENCH recovery presented", "uncachedRows"), (0, 110))
        for data in ("", "BENCH row-cache enabled=true hits=0 total=110\nBENCH recovery presented",
                     "BENCH row-cache enabled=false hits=101 total=110\nBENCH recovery presented",
                     "BENCH row-cache enabled=true hits=101 total=110",
                     "BENCH row-cache enabled=true hits=101 total=100\nBENCH recovery presented"):
            with self.assertRaises(ValueError):
                check(data, "atlas")

    def test_truncated_trace(self):
        self.rows.pop()
        with self.assertRaises(ValueError):
            self.report()


if __name__ == "__main__":
    unittest.main()

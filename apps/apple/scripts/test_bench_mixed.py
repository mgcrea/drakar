import importlib.util
import json
from pathlib import Path
import subprocess
import unittest

spec = importlib.util.spec_from_file_location("bench_mixed", Path(__file__).with_name("bench-mixed.py"))
bench = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bench)


class Report(unittest.TestCase):
    def scroll(self, checkers=0, follow="true"):
        row = json.dumps(dict(sweep="coldUp", mainMS=10, cpuMS=12, long=1, max=20, moved=5, travel=5, hosts=2, mib=100,
                              elapsed=4, p99=17))
        return (f"Round mixed idle=95\nBENCH mixed-open rows=1 checkers={checkers} hz=60 mib=1\nBENCH mixed-scroll {row}\n"
                f"BENCH mixed-stream mainPerToken=1.5 cpuPerToken=2 following={follow}\n")

    def test_the_script_sets_what_the_benchmark_reads(self):
        script = bench.script_for("scroll", 1)
        for text in ("DRAKAR_BENCH_MIXED=scroll ", "in standard mixed mixed standard;"):
            self.assertIn(text, script)

    def test_an_arm_sets_its_switches(self):
        script = bench.script_for("limit", 1)
        self.assertEqual(script.split("for arm in ")[1].split(";")[0].split(), bench.LIMIT + bench.LIMIT[::-1])
        line = next(line for line in script.splitlines() if "env $(" in line)
        shown = subprocess.check_output(["sh", "-c", 'arm=mixed,HOST_LIMIT=24,PREPARE=2\n' + line.rstrip("\\") + " env | grep ^TEST_RUNNER_"],
                                        text=True)
        # Never compare against the whole environment: a failure would print its secrets.
        self.assertEqual(sorted(shown.split()), ["TEST_RUNNER_DRAKAR_HOST_LIMIT=24", "TEST_RUNNER_DRAKAR_PREPARE=2"])

    def test_scroll_rounds(self):
        lines = bench.scroll_report(self.scroll() * 2)
        self.assertIn("coldUp    mixed    n=2 main=10.0", lines[0])
        self.assertIn("stream", lines[1])

    def test_refuses_checkers(self):
        with self.assertRaises(ValueError):
            bench.scroll_report(self.scroll(checkers=1))

    def test_a_lost_follow_drops_only_its_stream(self):
        lines = bench.scroll_report(self.scroll(follow="false") + self.scroll())
        self.assertIn("coldUp    mixed    n=2", lines[0])
        self.assertIn("stream    mixed    n=1", lines[1])
        self.assertIn("left out a pass", lines[2])

    def test_a_slow_frame_names_what_it_mounted(self):
        text = self.scroll().replace('"sweep": "coldUp"', '"sweep": "coldUp", "slowest": '
                                     '[{"tick": 7, "ms": 33.3, "mainMS": 21, "mounted": ["image"]}]')
        self.assertIn("tick=7 33.3 ms, main 21.0: image", bench.scroll_report(text)[-1])
        # Slow is relative to the display.
        text = text.replace("33.3", "15.0")
        self.assertNotIn("slow", " ".join(bench.scroll_report(text)))
        self.assertIn("tick=7 15.0 ms", bench.scroll_report(text.replace("hz=60", "hz=120"))[-1])


if __name__ == "__main__":
    unittest.main()

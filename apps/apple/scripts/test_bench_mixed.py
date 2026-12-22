import importlib.util
import json
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("bench_mixed", Path(__file__).with_name("bench-mixed.py"))
bench = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bench)


def start(paced, frames, sent=None, offset=0.5):
    sent = sent or [i / 60 for i in range(30)]
    return "BENCH start " + json.dumps(dict(offset=offset, paced=paced, start=0, period=1 / 60, sent=sent, frames=frames))


class Report(unittest.TestCase):
    def test_a_skipped_refresh_counts_where_it_ends(self):
        every = [[i + 1, i / 60 + 0.02] for i in range(30)]
        early = [f for f in every if f[0] != 5]
        late = [f for f in every if f[0] != 20]
        lines = bench.start_report("\n".join([start(False, early), start(True, late), start(True, every)]))
        self.assertIn("link=off passes=1 gaps first 16=1 later=0 shown=29/30 latency=20.0", lines[0])
        self.assertIn("link=on  passes=2 gaps first 16=0 later=1 shown=59/60", lines[1])

    def test_a_step_drawn_twice_counts_once(self):
        frames = [[i + 1, i / 60 + 0.02] for i in range(30)] + [[30, 0.6]]
        self.assertIn("gaps first 16=0 later=0 shown=30/30", bench.start_report(start(True, frames))[0])

    def scroll(self, checkers=0, follow="true"):
        row = json.dumps(dict(sweep="coldUp", mainMS=10, cpuMS=12, long=1, max=20, moved=5, travel=5, hosts=2, mib=100,
                              elapsed=4, p99=17))
        return (f"Round mixed idle=95\nBENCH mixed-open rows=1 checkers={checkers} hz=60 mib=1\nBENCH mixed-scroll {row}\n"
                f"BENCH mixed-stream mainPerToken=1.5 cpuPerToken=2 following={follow}\n")

    def test_scroll_rounds(self):
        lines = bench.scroll_report(self.scroll() * 2)
        self.assertIn("coldUp    mixed    n=2 main=10.0", lines[0])
        self.assertIn("stream", lines[1])

    def test_refuses_checkers_and_lost_follow(self):
        for text in (self.scroll(checkers=1), self.scroll(follow="false")):
            with self.assertRaises(ValueError):
                bench.scroll_report(text)


if __name__ == "__main__":
    unittest.main()

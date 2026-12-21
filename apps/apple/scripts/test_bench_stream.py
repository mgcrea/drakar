from pathlib import Path
import runpy
import unittest

analyze = runpy.run_path(str(Path(__file__).with_name("bench-stream.py")))["analyze"]


def fixture(drop=None):
    rows = ["Round native idle=91 95", "BENCH native stream-native", "BENCH viewport 900.0 785.0 2.0 60"]
    for i in range(210):
        t = 10 + i / 60
        shown = 0 if drop == i else t + 0.032
        rows.append(f"FRAME {i} {t} {t+.001} {t+.002} {t+.003} {t+.004} {t+.005} {shown}")
    return "\n".join(rows) + "\n"


class StreamTests(unittest.TestCase):
    def test_warmup_and_round_boundaries(self):
        group = analyze(fixture(0) * 2, ["native"] * 2)["native"]
        self.assertEqual(group["intervals"], 358)
        self.assertEqual(group["drops"], 0)
        self.assertAlmostEqual(group["after"][0], 27)
        self.assertAlmostEqual(group["rounds"][0], 60)

    def test_count_drop_and_gap(self):
        group = analyze(fixture(50), ["native"])["native"]
        self.assertEqual((group["drops"], group["gaps"]), (1, 1))
        self.assertEqual(len(group["latency"]), 179)

    def test_late_requires_delayed_draw(self):
        with self.assertRaisesRegex(ValueError, "late draw"):
            analyze(fixture().replace("Round native", "Round late-early").replace("stream-native", "stream-late-early"), ["late-early"])

    def test_reject_invalid_round(self):
        for old, new in [("FRAME 32 ", "FRAME 31 "), ("91 95", "87 95"),
                         ("stream-native", "stream-early"), ("10.004 ", "0 ")]:
            with self.assertRaises(ValueError):
                analyze(fixture().replace(old, new), ["native"])


if __name__ == "__main__":
    unittest.main()

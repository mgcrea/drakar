"""Time Profiler interval and backtrace regression cases."""
from io import BytesIO
from pathlib import Path
import runpy
import unittest

profile = runpy.run_path(str(Path(__file__).with_name("profile.py")))


class ProfileTests(unittest.TestCase):
    def test_commit_work_uses_nearest_match_and_excludes_outer_callers(self):
        classify = profile["commit_bucket"]
        commit = ("CA::Transaction::commit()", "QuartzCore")
        graph = ("update", "AttributeGraph")
        tracking = ("updateTrackingAreas", "AppKit")
        self.assertEqual(classify([tracking, graph, commit]), "tracking areas")
        self.assertEqual(classify([graph, tracking, commit]), "SwiftUI or graph")
        self.assertEqual(classify([commit, graph]), "other commit")
        self.assertEqual(classify([graph]), "outside commit")

    def test_selects_complete_wheel_intervals(self):
        def read(events):
            rows = "".join(f"<row><event-time>{i}</event-time><event-type>{kind}</event-type>"
                           f"<signpost-name>WheelGap</signpost-name></row>" for i, kind in events)
            data = "<root><row><signpost-name>CanvasWait</signpost-name></row>" + rows * 2 + "</root>"
            return profile["signpost_intervals"](BytesIO(data.encode()), "WheelGap", 2)

        events = [(1, "Begin"), (2, "End"), (3, "Begin"), (4, "End")]
        self.assertEqual(read(events), [1, 2, 3, 4])
        for bad in (events[:-1], events[:2] + [(2, "Begin"), (3, "End")],
                    events[:2] + [(3, "End"), (4, "Begin")]):
            with self.assertRaises(ValueError):
                read(bad)

    def test_excluded_rows_can_define_later_stacks(self):
        data = b"""<root><row><thread id="1" fmt="Main Thread"/><weight id="2">1000</weight>
        <sample-time>1</sample-time><backtrace id="3"><frame id="4" name="draw">
        <binary id="5" name="QuartzCore"/></frame></backtrace></row>"""
        for t in (2, 3, 4):
            data += f"""<row><thread ref="1"/><weight ref="2"/><sample-time>{t}</sample-time>
            <backtrace ref="3"/></row>""".encode()
        samples = profile["samples"](BytesIO(data + b"</root>"), [2, 4])
        self.assertEqual(list(samples), [("Main Thread", 1000, (("draw", "QuartzCore"),))] * 2)


if __name__ == "__main__":
    unittest.main()

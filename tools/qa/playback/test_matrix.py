# SPDX-License-Identifier: MPL-2.0
"""Unit tests of the playback matrix tool (QA-003): what is played and what is red."""

import tempfile
import unittest
from pathlib import Path

import matrix

OK = {"open": "ok", "play": "ok", "seek": "ok", "tracks": "-"}


def run(results, engine="media3", platform="android"):
    return {"platform": platform, "engine": engine,
            "results": [{"id": i, "steps": s} for i, s in results.items()]}


class Cases(unittest.TestCase):
    def test_only_media_that_exists_with_what_to_expect(self):
        entries = [
            {"id": "film", "path": "a.mkv", "source": "synthetic", "expect": {"duration": 3.0},
             "streams": [{"type": "video"}, {"type": "audio"}, {"type": "subtitle"}, {"type": "subtitle"}]},
            {"id": "song", "path": "a.mp3", "source": "synthetic",
             "streams": [{"type": "audio"}, {"type": "video"}]},
            {"id": "broken", "path": "b.mkv", "source": "synthetic", "expect": {"probe": "error"}},
            {"id": "e-truncated", "path": "c.mp4", "source": "synthetic", "expect": {"duration": 4.0}},
            {"id": "subs", "path": "a.srt", "source": "synthetic"},
            {"id": "gone", "path": "gone.mkv", "source": "synthetic"},
        ]
        with tempfile.TemporaryDirectory() as d:
            for e in entries[:-1]:
                (Path(d) / e["path"]).touch()
            got = {c["id"]: c for c in matrix.cases(entries, Path(d))}
            self.assertEqual(matrix.missing(entries, Path(d)), ["gone"])
        self.assertEqual(list(got), ["film", "song", "broken", "e-truncated"])
        self.assertEqual(got["film"], {"id": "film", "path": "a.mkv", "fails": False, "seconds": 3.0,
                                       "video": True, "audio": 1, "subtitles": 2})
        self.assertFalse(got["song"]["video"], "a cover is not a film")
        self.assertTrue(got["broken"]["fails"])
        self.assertNotIn("seconds", got["e-truncated"])


class Report(unittest.TestCase):
    def test_green(self):
        text, green = matrix.report([run({"a": OK}), run({"a": OK}, "libmpv", "windows")], [])
        self.assertTrue(green)
        self.assertIn("| `a` | ✅ | ✅ |", text)

    def test_a_failed_step_is_red_once(self):
        text, green = matrix.report([run({"a": {"open": "ok", "play": "stopped"}})], [])
        self.assertFalse(green)
        self.assertIn("❌", text)
        self.assertIn("играть: stopped", text)
        self.assertNotIn("перемотка", text.split("## Красное")[1])

    def test_a_file_that_did_not_run_or_no_files_are_red(self):
        self.assertFalse(matrix.report([run({"a": OK, "b": OK}), run({"a": OK}, "libmpv")], [])[1])
        self.assertFalse(matrix.report([run({})], [])[1])

    def test_known_only_for_its_engine_and_step(self):
        known = [{"id": "a*", "engine": "media3", "step": "open", "reason": "no AVI"}]
        broken = {"open": "error"}
        text, green = matrix.report([run({"avi": broken})], known)
        self.assertTrue(green, text)
        self.assertIn("no AVI: `avi`", text)
        self.assertFalse(matrix.report([run({"avi": broken}, "libmpv")], known)[1])
        self.assertFalse(matrix.report([run({"avi": {"open": "ok", "play": "x"}})], known)[1])

    def test_an_entry_nobody_needs_is_named(self):
        known = [{"id": "avi", "engine": "media3", "reason": "no AVI"}]
        self.assertIn("Больше не нужно", matrix.report([run({"avi": OK})], known)[0])
        # Not when that engine did not run at all.
        self.assertNotIn("Больше не нужно", matrix.report([run({"avi": OK}, "libmpv")], known)[0])

    def test_the_real_file_loads(self):
        matrix.load_known()


if __name__ == "__main__":
    unittest.main()

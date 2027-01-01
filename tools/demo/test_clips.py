# SPDX-License-Identifier: MPL-2.0
"""Tests of tools/demo/clips.py (PKG-013). No network, no ffmpeg.

Run: python3 -B -m unittest discover -s tools/demo -t tools/demo -v
"""

from __future__ import annotations

import copy
import hashlib
import io
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import clips

CLIP = {
    "id": "demo-a",
    "file": "a.mp4",
    "title": "Sample clip",
    "year": 2020,
    "seconds": 50,
    "overview": "Text.",
    "director": "A Person",
    "genres": [],
    "poster": "p.jpg",
    "backdrop": "b.jpg",
    "licence": "CC-BY-4.0",
    "attribution": "(c) Someone, CC BY 4.0",
    "source": {"url": "https://example.org/a.mp4", "size": 3, "sha256": hashlib.sha256(b"abc").hexdigest()},
}


class ClipsTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        for name in ("p.jpg", "b.jpg"):
            (self.dir / name).write_bytes(b"x")
        self.manifest = {"max_total_bytes": 100, "clips": [copy.deepcopy(CLIP)]}

    def problems(self, require: bool = False) -> list[str]:
        return clips.problems(self.manifest, self.dir, self.dir, require)

    def test_the_committed_list_is_right(self) -> None:
        self.assertEqual(clips.problems(clips.load(), clips.CLIPS, clips.PICTURES), [])

    def test_a_missing_clip_matters_only_for_a_store_build(self) -> None:
        self.assertEqual(self.problems(), [])
        self.assertIn("is not there", self.problems(require=True)[0])
        (self.dir / "a.mp4").write_bytes(b"x" * 100)
        self.assertEqual(self.problems(require=True), [])

    def test_the_limit(self) -> None:
        (self.dir / "a.mp4").write_bytes(b"x" * 101)
        self.assertIn("limit is 100", self.problems()[0])

    def test_licence_attribution_and_paths(self) -> None:
        clip = self.manifest["clips"][0]
        clip["licence"] = "CC-BY-NC-4.0"
        self.assertIn("not allowed", self.problems()[0])
        clip["attribution"] = " "
        self.assertIn("attribution", self.problems()[0])
        clip.update(attribution="x", file="../a.mp4")
        self.assertIn("plain .mp4", self.problems()[0])

    def test_bit_rate_fits_the_limit(self) -> None:
        kbps = clips.video_kbps(5_000_000, 52)
        self.assertLess((kbps + clips.AUDIO_KBPS) * 1000 / 8 * 52, 5_000_000)
        with self.assertRaises(clips.ClipError):
            clips.video_kbps(100_000, 60)

    def test_a_changed_source_is_refused(self) -> None:
        path = self.dir / "src"
        path.write_bytes(b"abc")
        clips.verify(path, CLIP["source"])
        path.write_bytes(b"abd")
        with self.assertRaises(clips.ClipError):
            clips.verify(path, CLIP["source"])

    def test_a_refusal_of_the_site_is_waited_out(self) -> None:
        source = {**CLIP["source"], "url": "https://example.org/a"}
        path = self.dir / "src"
        answers = [OSError("403"), io.BytesIO(b"abc")]
        with mock.patch("urllib.request.urlopen", side_effect=answers), mock.patch("time.sleep") as sleep:
            clips.download(source, path)
        self.assertEqual(path.read_bytes(), b"abc")
        sleep.assert_called_once_with(clips.PAUSES[0])
        with mock.patch("urllib.request.urlopen", side_effect=OSError("403")), mock.patch("time.sleep"):
            with self.assertRaises(OSError):
                clips.download(source, path)


if __name__ == "__main__":
    unittest.main()

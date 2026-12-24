# SPDX-License-Identifier: MPL-2.0
"""Tests of the dataset builder: python3 -m unittest discover tools/hash-dataset/tests"""

import contextlib
import io
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import hash_dataset as hd

FILE = "oshash:8e245d9679d31e12:12909756"
MOVIE = "tmdb:movie:603"
OTHER = "tmdb:movie:604"


def person(*lines: str) -> str:
    return "\n".join([hd.HEADER, *sorted(lines)]) + "\n"


def v(target: str = MOVIE) -> str:
    return f"v {hd.vote(FILE, target)}"


def r(target: str = MOVIE) -> str:
    return f"r {FILE} {target}"


class Votes(unittest.TestCase):
    def test_votes_are_those_of_the_app(self):
        lines = (Path(__file__).parent / "votes.txt").read_text().splitlines()
        cases = [l.split(" ") for l in lines if not l.startswith("#")]
        self.assertGreaterEqual(len(cases), 4)
        for file, target, vote in cases:
            self.assertEqual(hd.vote(file, target), vote)
            hd.read_contribution(person(f"r {file} {target}"))


class Build(unittest.TestCase):
    def test_a_pair_needs_three_people(self):
        text, stats = hd.build([person(r()), person(v())])
        self.assertEqual(text, hd.HEADER + "\n")
        self.assertEqual(stats["too_early"], 1)

    def test_three_votes_ask_for_the_pair_then_one_person_tells_it(self):
        text, _ = hd.build([person(v())] * 3)
        self.assertEqual(text, f"{hd.HEADER}\nw {hd.vote(FILE, MOVIE)}\n")
        self.assertNotIn("8e245d9679d31e12", text)
        text, _ = hd.build([person(r()), person(v()), person(v())])
        self.assertEqual(text, f"{hd.HEADER}\n{r()} 3\n")

    def test_a_dispute_publishes_nothing_until_a_clear_majority(self):
        three = [person(r()), person(v()), person(v())]
        others = [person(r(OTHER)), person(v(OTHER)), person(v(OTHER))]
        text, stats = hd.build(three + others)
        self.assertEqual(text, hd.HEADER + "\n")
        self.assertEqual(stats["disputed"], 1)
        text, stats = hd.build(three + [person(v())] * 6 + others)
        self.assertEqual(text, f"{hd.HEADER}\n{r()} 9\n")

    def test_ids_of_two_providers_do_not_dispute(self):
        anime = "anidb:episode:17617:3"
        show = "tmdb:episode:209867:1:3"
        text, _ = hd.build([person(r(anime), r(show))] * 3)
        self.assertEqual(text, f"{hd.HEADER}\n{r(anime)} 3\n{r(show)} 3\n")


class Check(unittest.TestCase):
    def test_bad_lines_are_refused_and_not_shown(self):
        for line in [
            "r /media/Films/Secret.mkv tmdb:movie:603",
            f"r {FILE} file:8e245d9679d31e12",
            f"r {FILE} tmdb:movie:0603",
            f"r {FILE} tmdb:movie:603 3",
            f"r {FILE} tmdb:episode:1:1:1,tmdb:episode:2:1:2",
            f"r {FILE} tmdb:episode:1:1:1,tmdb:episode:1:1:1",
            f"r {FILE.upper()} {MOVIE}",
            "v 123",
            "w " + "0" * 32,
            "",
        ]:
            with self.assertRaises(hd.Bad) as e:
                hd.read_contribution(person(line))
            self.assertNotIn("Secret", str(e.exception))

    def test_the_file_is_sorted_and_ends_with_a_newline(self):
        for text in [
            "",
            "something\n",
            person(v()).rstrip("\n"),
            person(v()).replace("\n", "\r\n"),
            f"{hd.HEADER}\n{v()}\n{v()}\n",
            f"{hd.HEADER}\n{v()}\n{r()}\n",
        ]:
            with self.assertRaises(hd.Bad):
                hd.read_contribution(text)

    def test_a_pull_request_changes_only_its_authors_file(self):
        hd.check_paths("Alice", ["contributions/alice.txt"])
        for author, changed in [
            ("alice", ["contributions/bob.txt"]),
            ("alice", ["contributions/alice.txt", "contributions/bob.txt"]),
            ("alice", []),
            ("../x", ["contributions/../x.txt"]),
        ]:
            with self.assertRaises(hd.Bad):
                hd.check_paths(author, changed)


class Main(unittest.TestCase):
    def run_main(self, *args: str) -> int:
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            return hd.main(list(args))

    def test_build_and_check(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            out = root / "dataset.txt"
            for name, text in [("a", person(r())), ("b", person(v())), ("c", person(v()))]:
                (root / f"{name}.txt").write_text(text)
            self.assertEqual(self.run_main("check", str(root / "a.txt")), 0)
            sub = root / "in"
            sub.mkdir()
            for name in "abc":
                (root / f"{name}.txt").rename(sub / f"{name}.txt")
            self.assertEqual(self.run_main("build", str(sub), "-o", str(out)), 0)
            self.assertEqual(out.read_text(), f"{hd.HEADER}\n{r()} 3\n")
            self.assertEqual(self.run_main("build", str(sub), "-o", str(out), "-k", "2"), 1)
            (sub / "d.txt").write_text("path /home/x\n")
            self.assertEqual(self.run_main("build", str(sub), "-o", str(out)), 1)


if __name__ == "__main__":
    unittest.main()

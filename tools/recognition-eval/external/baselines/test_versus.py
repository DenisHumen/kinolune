# SPDX-License-Identifier: MPL-2.0
"""Offline tests of the comparison with Jellyfin (no Docker, cargo or network)."""

import os
import re
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import jellyfin  # noqa: E402
import versus  # noqa: E402
import versus_report as report  # noqa: E402

TAXONOMY = {"categories": [{"code": "A1", "name_ru": "Аниме"}, {"code": "A7", "name_ru": "Кириллица"}]}


def case(cid, works, files):
    """works: {ref: (kind, ids)}, files: {path: work ref}"""
    return {"id": cid,
            "input": {"files": [{"path": p, "duration_ms": 1000} for p in files]},
            "labels": {"works": [{"ref": r, "kind": k, "ids": ids} for r, (k, ids) in works.items()],
                       "files": [{"path": p, "work": w} for p, w in files.items()]}}


def item(cid, path, work, decision="auto", kind="movie", categories=("A7",), episodes=None):
    return {"case_id": cid, "path": path, "work": work, "decision": decision, "kind": kind,
            "categories": list(categories), "episodes": episodes or {}}


class ChoiceTest(unittest.TestCase):
    def test_a_part_is_chosen_by_the_hash_of_the_id(self):
        cases = [{"id": f"c{n}"} for n in range(50)]
        some = versus.choose(cases, 10)
        self.assertEqual(len(some), 10)
        self.assertEqual(some, versus.choose(cases, 10))
        again = [c["id"] for c in versus.choose(list(reversed(cases)), 10)]
        self.assertEqual(sorted(again), sorted(c["id"] for c in some), "the order does not matter")
        self.assertEqual(versus.choose(cases, 0), cases)
        self.assertLess({c["id"] for c in some}, {c["id"] for c in versus.choose(cases, 20)})

    def test_folders_with_films_and_series_are_told_apart(self):
        film, show = ("movie", {"tmdb": "movie:1"}), ("show", {"tmdb": "tv:2"})
        self.assertEqual(versus.folder_kind(case("a", {"w": film}, {})), "movies")
        self.assertEqual(versus.folder_kind(case("b", {"w": show}, {})), "tvshows")
        self.assertEqual(versus.folder_kind(case("c", {"w": film, "x": show}, {})), "mixed")


class JellyfinSetupTest(unittest.TestCase):
    AVAILABLE = {"TypeOptions": [{
        "Type": "Series", "ImageFetchers": [{"Name": "TheMovieDb", "DefaultEnabled": True}],
        "MetadataFetchers": [{"Name": "TheMovieDb", "DefaultEnabled": True},
                             {"Name": "The Open Movie Database", "DefaultEnabled": False},
                             {"Name": "AniDB", "DefaultEnabled": True}]}]}

    def test_a_library_keeps_the_sources_that_are_on_by_default(self):
        got = versus.library_options(self.AVAILABLE, "ru", "RU", "/media/x")
        self.assertEqual(got["TypeOptions"][0]["MetadataFetchers"], ["TheMovieDb", "AniDB"])
        self.assertEqual(got["TypeOptions"][0]["ImageFetchers"], [])
        self.assertEqual(got["PreferredMetadataLanguage"], "ru")
        first = versus.library_options(self.AVAILABLE, "ru", "RU", "/media/x", "AniDB")
        self.assertEqual(first["TypeOptions"][0]["MetadataFetchers"], ["AniDB", "TheMovieDb"])

    def test_stub_scripts_quote_names_and_make_equal_files_once(self):
        cases = [case("c", {"w": ("movie", {})}, {
            "Movies/It's $(x).mkv": "w", "Movies/b.mkv": "w", "Movies/b.nfo": "w"})]
        _, jobs = jellyfin.plan_stubs(cases, versus.folder_kind)
        scripts = versus.stub_scripts(jobs, 2)
        text = "".join(scripts.values())
        self.assertEqual(text.count(versus.FFMPEG), 1)
        self.assertEqual(len(re.findall(r"^cp ", text, re.M)), 1)
        self.assertIn("""'/media/L0/movies/Movies/It'"'"'s $(x).mkv'""", text)
        self.assertIn(": > /media/L0/movies/Movies/b.nfo", scripts["first.sh"])

    def test_lost_answers_of_providers_are_counted(self):
        logs = ("[INF] ok\n[ERR] System.Net.Http.HttpRequestException: 503\n"
                "[ERR] TooManyRequests\n")
        self.assertEqual(versus.provider_errors(logs), 2)


class ReportTest(unittest.TestCase):
    def build(self, kinolune, jellyfin_items, **kw):
        cases = [case("c1", {"w": ("movie", {"tmdb": "movie:1"})}, {"a.mkv": "w", "b|c.mkv": "w"}),
                 case("c2", {"w": ("anime", {"anidb": 7})}, {"ova.mkv": "w"})]
        info = {"run": "ru", "version": "12.4.0", "digest": "sha256:0123456789abcdef", "valid": True,
                "date": "2027-01-01", "language": "ru-RU", "fetchers": {"movies: Movie": ["TheMovieDb"]},
                "libraries": 2, "scan_minutes": 1.5, "provider_errors": 0}
        about = {"commit": "abc", "tmdb": "synthetic", "threshold": 0.92, "date": "2027-01-01"}
        return report.build(
            cases=cases, split_of={"c1": "test", "c2": "train"}, taxonomy=TAXONOMY,
            kinolune=(about, kinolune), extra={},
            jellyfin=[(info, jellyfin_items)]
            + [({**info, **x}, jellyfin_items) for x in kw.get("more", [])],
            real=kw.get("real"), corpus={"sha256": "0", "limit": 0})

    def test_a_loss_is_named_and_plex_has_no_number(self):
        ours = [item("c1", "a.mkv", "correct"), item("c1", "b|c.mkv", "wrong"),
                item("c2", "ova.mkv", "correct", kind="anime")]
        theirs = [item("c1", "a.mkv", "wrong"), item("c1", "b|c.mkv", "correct"),
                  item("c2", "ova.mkv", "wrong", kind="anime")]
        r = self.build(ours, theirs)
        self.assertEqual(r["corpus"]["left_out"], 1, "known to AniDB only")
        self.assertEqual(r["systems"][0]["all"],
                         {"files": 2, "right": 1, "silent": 1, "full": 1, "undecided": 0})
        self.assertEqual(r["losses"]["cases"], [{
            "case": "c1", "categories": ["A7"], "outcome": "wrong", "files": 1,
            "example": "b|c.mkv"}])
        plex = next(s for s in r["systems"] if s["name"] == "Plex")
        self.assertEqual(set(plex), {"name", "measured", "reason"})
        text = report.markdown(r)
        self.assertIn("`b\\|c.mkv`", text)
        self.assertIn("не измерено", text)

    def test_a_category_lost_to_jellyfin_is_reported(self):
        ours = [item("c1", "a.mkv", "correct"), item("c1", "b|c.mkv", "correct", "review")]
        theirs = [item("c1", "a.mkv", "correct"), item("c1", "b|c.mkv", "correct")]
        r = self.build(ours, theirs)
        self.assertEqual(r["losses"]["categories"], [{"category": "A7", "worse_in": ["full"]}])
        self.assertEqual(r["losses"]["cases"][0]["outcome"], "review")
        self.assertIn("- A7 Кириллица: реже полностью верно", report.markdown(r))

    def test_a_blocked_plugin_run_has_no_number(self):
        r = self.build([item("c1", "a.mkv", "correct")], [item("c1", "a.mkv", "correct")],
                       more=[{"run": "ru+anidb", "valid": False, "anidb_series": [3, 100]}])
        self.assertNotIn("all", r["systems"][2])
        self.assertIn("не измерено — AniDB ответил только по 3 сериалам из 100", report.markdown(r))


if __name__ == "__main__":
    unittest.main()

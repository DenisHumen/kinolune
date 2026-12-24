# SPDX-License-Identifier: MPL-2.0
"""Offline tests of the META-004 baseline helpers (no guessit, hunch,
ffmpeg or Jellyfin needed)."""

import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import convert  # noqa: E402
import jellyfin  # noqa: E402


def case(cid, works, paths):
    return {"id": cid, "labels": {"works": [{"kind": k} for k in works]},
            "input": {"files": [{"path": p, "duration_ms": 1440000,
                                 "audio_langs": ["jpn", "rus"], "sub_langs": ["eng"]}
                                for p in paths]}}


class ConvertTest(unittest.TestCase):
    def test_anime_episode_without_season_is_absolute(self):
        line = convert.to_line("a.mkv", {"title": "Bleach", "episode": 329, "type": "episode",
                                         "release_group": "FFF", "crc32": "f42b5ffc"})
        self.assertEqual(line["parse"], {"title": "Bleach", "absolute": [329.0],
                                         "release_group": "FFF", "crc32": "F42B5FFC"})
        self.assertEqual(line["type"], "episode")

    def test_season_keeps_episodes_and_lists_take_first(self):
        line = convert.to_line("b.mkv", {"title": ["Dark", "x"], "season": [1, 2],
                                         "episode": [3, 4], "year": "2017"})
        self.assertEqual(line["parse"], {"title": "Dark", "season": 1,
                                         "episodes": [3.0, 4.0], "year": 2017})
        self.assertNotIn("type", line)

    def test_case_line_shape(self):
        row = json.loads(convert.case_line("c1", [("a.mkv", {"title": "A"})]))
        self.assertEqual(row, {"case": "c1", "files": [{"path": "a.mkv", "parse": {"title": "A"}}]})


class JellyfinTest(unittest.TestCase):
    def test_layout_separates_colliding_paths(self):
        rows = jellyfin.layout([
            case("c1", ["anime"], ["Anime/Bleach/01.mkv"]),
            case("c2", ["anime"], ["Anime/Bleach/01.mkv"]),
            case("c3", ["movie"], ["Anime/Bleach/01.mkv"]),
        ])
        self.assertEqual([(c["id"], n, lib) for c, n, lib in rows],
                         [("c1", 0, "tvshows"), ("c2", 1, "tvshows"), ("c3", 0, "movies")])

    def test_anime_films_go_to_a_movie_library(self):
        def lib(*works):
            return jellyfin.library_type({"labels": {"works": list(works)}})
        film = {"kind": "anime", "ids": {"tmdb": "movie:129"}}
        series = {"kind": "anime", "ids": {"tmdb": "tv:30984"}}
        self.assertEqual(lib(film), "movies")
        self.assertEqual(lib(film, series), "tvshows")
        self.assertEqual(lib({"kind": "anime", "ids": {"anidb": 1}}), "tvshows")

    def test_ffmpeg_tracks_and_languages(self):
        f = case("c", ["show"], ["x.mkv"])["input"]["files"][0]
        cmd = jellyfin.ffmpeg_cmd("out.mkv", f, "mkv", "s.srt")
        self.assertIn("color=c=black:s=64x36:r=1:d=1440", cmd)
        self.assertIn("language=rus", cmd)
        self.assertIn("language=eng", cmd)
        self.assertEqual(cmd[-3:], ["-f", "matroska", "out.mkv"])
        avi = jellyfin.ffmpeg_cmd("out.avi", f, "avi", "s.srt")
        self.assertNotIn("s.srt", avi, "subtitles only in Matroska")

    def test_dvd_stub_uses_codecs_of_a_program_stream(self):
        cmd = jellyfin.ffmpeg_cmd("out.vob", {"duration_ms": 1000}, "vob", "s.srt")
        self.assertIn("mpeg2video", cmd)
        self.assertIn("ac3", cmd)
        self.assertNotIn("libx264", cmd)

    def test_stubs_dry_run_writes_manifest(self):
        with tempfile.TemporaryDirectory() as tmp:
            corpus = os.path.join(tmp, "c.jsonl")
            with open(corpus, "w", encoding="utf-8") as f:
                f.write(json.dumps(case("c1", ["movie"], ["Movies/Dune (2021)/Dune.mkv"])) + "\n")
            out = os.path.join(tmp, "stubs")
            jellyfin.main(["stubs", "--dry-run", "--out", out, corpus])
            with open(os.path.join(out, "manifest.json"), encoding="utf-8") as f:
                m = json.load(f)
            self.assertEqual(m["files"], {"L0/movies/Movies/Dune (2021)/Dune.mkv":
                                          {"case": "c1", "path": "Movies/Dune (2021)/Dune.mkv"}})
            self.assertEqual(m["libraries"], [{"name": "L0-movies-Movies",
                                               "path": "L0/movies/Movies", "type": "movies"}])

    def test_convert_items_to_predictions(self):
        manifest = {"files": {
            "L0/movies/Movies/Dune.mkv": {"case": "c1", "path": "Movies/Dune.mkv"},
            "L0/tvshows/Anime/Bleach/01-02.mkv": {"case": "c2", "path": "Anime/Bleach/01-02.mkv"},
            "L0/tvshows/Anime/Bleach/sp.mkv": {"case": "c2", "path": "Anime/Bleach/sp.mkv"},
            "L0/tvshows/Anime/Bleach/329.mkv": {"case": "c5", "path": "329.mkv"},
            "L0/movies/BD/HEAT/BDMV/index.bdmv": {"case": "c6", "path": "HEAT/BDMV/index.bdmv"},
            "L0/movies/Movies/Heat/cd2.mkv": {"case": "c3", "path": "cd2.mkv"},
            "L0/movies/Movies/Heat/trailer.mkv": {"case": "c3", "path": "trailer.mkv"},
            "L0/tvshows/TV/Jeopardy!/extras/bonus.mkv": {"case": "c4", "path": "bonus.mkv"},
        }}
        dump = {"media_root": "/media", "items": [
            {"Type": "Movie", "Path": "/media/L0/movies/Movies/Dune.mkv",
             "ProviderIds": {"Tmdb": "438631", "Imdb": "tt1160419"}},
            {"Type": "Series", "Id": "s1", "ProviderIds": {"Tmdb": "30984", "AniDB": "2369"}},
            {"Type": "Episode", "SeriesId": "s1", "Path": "/media/L0/tvshows/Anime/Bleach/01-02.mkv",
             "ParentIndexNumber": 1, "IndexNumber": 1, "IndexNumberEnd": 2},
            {"Type": "Video", "Path": "/media/L0/tvshows/Anime/Bleach/sp.mkv"},
            {"Type": "Episode", "SeriesId": "s1", "IndexNumber": 329,
             "Path": "/media/L0/tvshows/Anime/Bleach/329.mkv"},
            {"Type": "Movie", "Path": "/media/L0/movies/BD/HEAT", "ProviderIds": {"Tmdb": "949"}},
            {"Type": "Movie", "Path": "/media/L0/movies/Movies/Heat/cd1.mkv",
             "ProviderIds": {"Tmdb": "949", "Tvdb": "12"},
             "Versions": ["/media/L0/movies/Movies/Heat/cd1.mkv"],
             "Parts": ["/media/L0/movies/Movies/Heat/cd2.mkv"],
             "Extras": ["/media/L0/movies/Movies/Heat/trailer.mkv"]},
            {"Type": "Series", "Id": "s2", "ProviderIds": {"Tvdb": "77075"},
             "Path": "/media/L0/tvshows/TV/Jeopardy!",
             "Extras": ["/media/L0/tvshows/TV/Jeopardy!/extras/bonus.mkv"]},
        ]}
        got = jellyfin.convert(manifest, dump)
        self.assertEqual(got["c1"], [{"path": "Movies/Dune.mkv", "confidence": 1.0, "work": {
            "kind": "movie", "ids": {"tmdb": "movie:438631", "imdb": "tt1160419"}}}])
        ep, sp = got["c2"]
        self.assertEqual(ep["work"]["ids"], {"tmdb": "tv:30984", "anidb": 2369})
        self.assertEqual(ep["episodes"], [
            {"tvdb_absolute": n, "tmdb": {"season": 1, "episode": n}, "anidb": {"type": "regular", "number": n}}
            for n in (1, 2)])
        self.assertEqual(sp, {"path": "Anime/Bleach/sp.mkv"}, "unmatched: abstain")
        for file in got["c3"]:
            self.assertEqual(file["work"], {"kind": "movie",
                                            "ids": {"tmdb": "movie:949", "tvdb": "movie:12"}})
        self.assertEqual(got["c5"][0]["episodes"], [{
            "tvdb_absolute": 329, "tmdb": {"season": 1, "episode": 329},
            "anidb": {"type": "regular", "number": 329}}])
        self.assertEqual(got["c6"][0]["work"]["ids"], {"tmdb": "movie:949"}, "a disc folder")
        self.assertEqual(got["c4"], [{"path": "bonus.mkv", "confidence": 1.0, "work": {
            "kind": "show", "ids": {"tvdb": "series:77075"}}}])


if __name__ == "__main__":
    unittest.main()

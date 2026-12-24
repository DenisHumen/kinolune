# SPDX-License-Identifier: MPL-2.0
"""Tests of the corpus tools (META-019). No network, no ffprobe.

    python3 -B -m unittest discover -s tools/recognition-eval/label -p 'test_*.py' -v

CORPUS_VALIDATE=path/to/corpus-validate also checks the saving of a case.
"""

import copy
import http.client
import http.server
import io
import json
import os
import sys
import tempfile
import threading
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import agreement  # noqa: E402
import label_server  # noqa: E402
import pa_corpus_dump as dump  # noqa: E402

EXAMPLES = os.path.join(HERE, "..", "examples", "examples.jsonl")


def touch(root, *paths, data=b"x"):
    for path in paths:
        full = os.path.join(root, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "wb") as f:
            f.write(data)


class Dump(unittest.TestCase):
    def run_dump(self, *paths, words=(), name="Kino"):
        with tempfile.TemporaryDirectory() as tmp:
            library = os.path.join(tmp, name)
            touch(library, *paths)
            out = io.StringIO()
            mask = dump.Masker(words)
            dump.dump(library, out, mask, None, "tester")
            return [json.loads(line) for line in out.getvalue().splitlines()], mask

    def test_groups_by_movie_and_series(self):
        cases, _ = self.run_dump(
            "Movies/Inception (2010)/Inception.mkv",
            "Movies/Inception (2010)/Subs/rus.srt",
            "Movies/Alien (1979)/BDMV/STREAM/00001.m2ts",
            "TV/Lost/Season 1/Lost S01E01.mkv",
            "TV/Lost/Сезон 2/Lost S02E01.mkv",
            "loose.avi",
        )
        paths = [sorted(f["path"] for f in c["input"]["files"]) for c in cases]
        self.assertIn(["Kino/Movies/Inception (2010)/Inception.mkv",
                       "Kino/Movies/Inception (2010)/Subs/rus.srt"], paths)
        self.assertIn(["Kino/Movies/Alien (1979)/BDMV/STREAM/00001.m2ts"], paths)
        self.assertIn(["Kino/TV/Lost/Season 1/Lost S01E01.mkv", "Kino/TV/Lost/Сезон 2/Lost S02E01.mkv"], paths)
        self.assertIn(["Kino/loose.avi"], paths)
        self.assertEqual(len(cases), 4)
        self.assertEqual(len({c["id"] for c in cases}), 4)

    def test_lists_no_other_files(self):
        cases, _ = self.run_dump(
            "Film/film.mkv", "Film/passport.pdf", "Film/.secret.mkv", "Photos/me.jpg",
            "Papers/contract.docx", ".Trash-1000/files/old.mkv", "DCIM/VID_1.mp4")
        self.assertEqual([[f["path"] for f in c["input"]["files"]] for c in cases], [["Kino/Film/film.mkv"]])

    def test_symlinks_are_not_followed(self):
        with tempfile.TemporaryDirectory() as tmp:
            touch(tmp, "private/home.mkv", "lib/Film/film.mkv")
            os.symlink(os.path.join(tmp, "private"), os.path.join(tmp, "lib", "link"))
            os.symlink(os.path.join(tmp, "private/home.mkv"), os.path.join(tmp, "lib/Film/other.mkv"))
            self.assertEqual(dump.walk(os.path.join(tmp, "lib")), ["Film/film.mkv"])

    def test_masks_people(self):
        cases, mask = self.run_dump(
            "ivan_films/IVAN - Дача (petrenko@example.com) +380 67 123 45 67.mkv", "ivan_films/Ivanhoe (1952).mkv",
            words={"ivan"}, name="ivan")
        self.assertEqual(sorted(f["path"] for f in cases[0]["input"]["files"]),
                         ["user/user_films/Ivanhoe (1952).mkv", "user/user_films/user - Дача (mail) phone.mkv"])
        self.assertEqual(mask.hits["petrenko@example.com"], 1)

    def test_names_that_become_equal_stay_apart(self):
        cases, _ = self.run_dump("F/ann.mkv", "F/bob.mkv", words={"ann", "bob"})
        self.assertEqual([f["path"] for f in cases[0]["input"]["files"]], ["Kino/F/user.mkv", "Kino/F/user 2.mkv"])

    def test_personal_words_skip_generic_names(self):
        self.assertFalse({w.lower() for w in dump.personal_words()} & dump.GENERIC)

    def test_oshash_matches_the_core(self):
        # The vectors of pa-catalog's fingerprint.rs, over the same bytes.
        state, data = 1, bytearray()
        for _ in range(1_000_003):
            state = (state * 1_103_515_245 + 12_345) & 0xFFFFFFFF
            data.append(state >> 24)
        with tempfile.TemporaryDirectory() as tmp:
            for n, expect in ((131_072, "671fc8a141cbc9df"), (1_000_003, "616045a5f8de7751")):
                touch(tmp, "f.mkv", data=bytes(data[:n]))
                self.assertEqual(dump.oshash(os.path.join(tmp, "f.mkv"), n), expect)

    def test_reads_ffprobe(self):
        got = dump.from_probe({
            "format": {"duration": "5400.5", "format_name": "matroska,webm",
                       "tags": {"title": "Ivan's film", "encoder": "x", "comment": "home"}},
            "streams": [
                {"codec_type": "video", "codec_name": "mjpeg", "disposition": {"attached_pic": 1}},
                {"codec_type": "video", "codec_name": "hevc", "width": 3840, "height": 2160,
                 "color_transfer": "smpte2084"},
                {"codec_type": "audio", "tags": {"language": "ru"}},
                {"codec_type": "audio", "tags": {"language": "deu"}},
                {"codec_type": "subtitle"},
            ]}, dump.Masker({"Ivan"}))
        self.assertEqual(got, {
            "duration_ms": 5_400_500, "container": "matroska",
            "video": {"width": 3840, "height": 2160, "codec": "hevc", "hdr": "hdr10"},
            "audio_langs": ["rus", "ger"], "sub_langs": ["und"],
            "embedded_tags": {"title": "user's film"}})


class Agreement(unittest.TestCase):
    def setUp(self):
        records = label_server.read_jsonl(EXAMPLES)
        self.a = {r["id"]: copy.deepcopy(r) for r in records}
        self.b = {r["id"]: copy.deepcopy(r) for r in records}
        for r in self.a.values():
            r["review"]["annotators"] = ["ann"]
        for r in self.b.values():
            r["review"]["annotators"] = ["bob"]

    def test_kappa_of_the_textbook(self):
        # 20 yes/yes, 5 yes/no, 10 no/yes, 15 no/no: observed 0.7, chance 0.5.
        pairs = [("y", "y")] * 20 + [("y", "n")] * 5 + [("n", "y")] * 10 + [("n", "n")] * 15
        self.assertAlmostEqual(agreement.kappa(pairs), 0.4)
        self.assertEqual(agreement.kappa([("a", "a")] * 3), 1.0)
        self.assertIsNone(agreement.kappa([]))

    def test_same_labels_agree_and_become_double_labelled(self):
        pairs, differences = agreement.compare(self.a, self.b)
        self.assertEqual(differences, [])
        self.assertTrue(all(agreement.kappa(p) == 1.0 for p in pairs.values()))
        merged = agreement.merge(self.a, self.b, differences, {})
        self.assertTrue(all(r["review"]["double_labelled"] for r in merged))
        self.assertEqual(merged[0]["review"]["annotators"], ["ann", "bob"])

    def test_every_file_is_labelled(self):
        for record in self.a.values():
            self.assertNotIn("unlabelled", [a["role"] for a in agreement.answers(record).values()], record["id"])

    def test_another_episode_is_a_dispute(self):
        case = next(r for r in self.b.values() if any("episodes" in f for f in r["labels"]["files"]))
        label = next(f for f in case["labels"]["files"] if "episodes" in f)
        label["episodes"] = [{"type": "regular", "numbering": {"tmdb": {"season": 99, "episode": 1}}}]
        _, differences = agreement.compare(self.a, self.b)
        self.assertEqual({(d[0], d[2]) for d in differences}, {(case["id"], "identity")})
        merged = {r["id"]: r for r in agreement.merge(self.a, self.b, differences, {})}
        self.assertEqual(merged[case["id"]]["review"]["status"], "disputed")

    def test_anime_must_agree_in_both_schemes(self):
        both = {"anidb": {"type": "regular", "number": 329}, "tmdb": {"season": 15, "episode": 16}}
        other = {**both, "tmdb": {"season": 15, "episode": 17}}
        extra = {**both, "tvdb_absolute": 329}
        one = agreement.episode("anime", {"numbering": both})
        self.assertNotEqual(one, agreement.episode("anime", {"numbering": other}))
        self.assertEqual(one, agreement.episode("anime", {"numbering": extra}))

    def test_a_work_stays_in_one_split(self):
        merged = agreement.merge(self.a, {}, [], {"tmdb:movie:27205": "test"})
        splits = {}
        for r in merged:
            keys = list(agreement.split_keys(r))
            if keys:
                splits.setdefault(keys[0], set()).add(r["split"])
        self.assertTrue(all(len(s) == 1 for s in splits.values()), splits)


class Server(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.record = label_server.read_jsonl(EXAMPLES)[0]
        self.out = os.path.join(self.tmp.name, "ann.jsonl")
        validator = os.environ.get("CORPUS_VALIDATE", "corpus-validate-is-not-here")
        self.store = label_server.Store([self.record], {}, self.out, "ann", validator)
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), None)
        self.port = self.server.server_address[1]
        self.server.RequestHandlerClass = label_server.handler(self.store, self.port)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def ask(self, method, path, body=None, **headers):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=30)
        c.request(method, path, body, {k.replace("_", "-"): v for k, v in headers.items()})
        answer = c.getresponse()
        data = answer.read()
        c.close()
        return answer.status, data

    def test_other_sites_cannot_reach_it(self):
        self.assertEqual(self.ask("GET", "/api/state", Host="evil.example")[0], 403)
        self.assertEqual(self.ask("POST", "/api/case", "{}", Content_Type="text/plain")[0], 400)
        self.assertEqual(self.ask("GET", "/../agreement.py")[0], 404)
        self.assertEqual(self.ask("GET", "/")[0], 200)

    def test_a_second_person_does_not_see_the_first_labels(self):
        status, data = self.ask("GET", "/api/case?id=" + self.record["id"])
        self.assertEqual(status, 200)
        self.assertEqual(set(json.loads(data)), {"id", "files", "parses", "saved"})
        self.assertIsNone(json.loads(data)["saved"])

    def test_second_pass_is_stable(self):
        chosen = [i for i in range(5000) if label_server.in_second_pass(f"case-{i}", 10)]
        self.assertTrue(400 < len(chosen) < 600, len(chosen))

    @unittest.skipUnless(os.environ.get("CORPUS_VALIDATE"), "CORPUS_VALIDATE is not set")
    def test_saves_only_valid_cases(self):
        answer = {"id": self.record["id"], "status": "draft", "categories": self.record["categories"],
                  "labels": copy.deepcopy(self.record["labels"])}
        broken = copy.deepcopy(answer)
        broken["labels"]["files"].pop()
        status, data = self.ask("POST", "/api/case", json.dumps(broken), Content_Type="application/json")
        self.assertEqual((status, json.loads(data)["saved"]), (200, False))
        self.assertFalse(os.path.exists(self.out))
        status, data = self.ask("POST", "/api/case", json.dumps(answer), Content_Type="application/json")
        self.assertEqual((status, json.loads(data)["saved"]), (200, True), data)
        saved = label_server.read_jsonl(self.out)
        self.assertEqual(saved[0]["labels"], self.record["labels"])
        self.assertEqual(saved[0]["review"]["annotators"], ["ann"])


if __name__ == "__main__":
    unittest.main()

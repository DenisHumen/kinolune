# SPDX-License-Identifier: MPL-2.0
"""Tests of publish-iso.py and r2-key.py (DIST-044) on an S3 stand-in.
Run: python3 -B -m unittest tools/release/test_publish_iso.py
With S3_TEST_ENDPOINT (and _KEY, _SECRET, _BUCKET) the upload test uses a real S3 server."""

import contextlib, hashlib, http.server, importlib.util, io, json, os, pathlib, re, shutil, tempfile
import threading, unittest, urllib.parse
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[2]


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, ROOT / path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


pub = load("publish_iso_t", "distro/scripts/publish-iso.py")
keys = load("r2_key_t", "tools/release/r2-key.py")
ENDPOINT = "https://" + "0" * 32 + ".r2.cloudflarestorage.com"
ID, SECRET = "ab" * 16, "cd" * 32


class Store(http.server.BaseHTTPRequestHandler):
    """/b/<key> is the S3 side, /<key> the public address."""

    objects, uploads, puts, wide, break_after = {}, {}, [], False, None

    def log_message(self, *a):
        pass

    def reply(self, status, body=b"", **h):
        self.send_response(status)
        for k, v in h.items():
            self.send_header(k.replace("_", "-"), v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def handle_any(self):
        u = urllib.parse.urlsplit(self.path)
        q = dict(urllib.parse.parse_qsl(u.query, keep_blank_values=True))
        path, c, m = urllib.parse.unquote(u.path), type(self), self.command
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if path == "/":
            return self.reply(200 if c.wide else 403, b"<Error><Code>AccessDenied</Code></Error>")
        if not path.startswith("/b/"):
            o = c.objects.get(path[1:])
            if o is None:
                return self.reply(404)
            if r := re.match(r"bytes=(\d+)-(\d+)", self.headers.get("Range") or ""):
                return self.reply(206, o[0][int(r[1]):int(r[2]) + 1])
            return self.reply(200, o[0])
        key = path[3:]
        if m == "GET" and "uploads" in q:
            return self.reply(200, ("<R>" + "".join(f"<Upload><Key>{k}</Key><UploadId>{i}</UploadId></Upload>"
                                                    for i, (k, _, _) in c.uploads.items()) + "</R>").encode())
        if m == "POST" and "uploads" in q:
            c.uploads[str(len(c.uploads) + 1)] = (key, {}, self.headers.get("x-amz-meta-sha256"))
            return self.reply(200, f"<R><UploadId>{len(c.uploads)}</UploadId></R>".encode())
        if "uploadId" in q:
            _, parts, sha = c.uploads[q["uploadId"]]
            if m == "GET":
                return self.reply(200, ("<R>" + "".join(f"<Part><PartNumber>{n}</PartNumber><ETag>\"{hashlib.md5(b).hexdigest()}\"</ETag></Part>"
                                                        for n, b in parts.items()) + "<IsTruncated>false</IsTruncated></R>").encode())
            if m == "PUT":
                if c.break_after is not None and len(parts) >= c.break_after:
                    return self.reply(403, b"<Error><Code>Broken</Code></Error>")
                parts[int(q["partNumber"])] = body
                c.puts.append(int(q["partNumber"]))
                return self.reply(200, ETag=f'"{hashlib.md5(body).hexdigest()}"')
            c.objects[key] = (b"".join(parts[n] for n in sorted(parts)), sha)
            del c.uploads[q["uploadId"]]
            return self.reply(200, b"<R/>")
        if m == "PUT":
            c.objects[key] = (body, None)
            return self.reply(200)
        if m == "DELETE":
            c.objects.pop(key, None)
            return self.reply(204)
        if key not in c.objects:
            return self.reply(404)
        o = c.objects[key]
        return self.reply(200, o[0], **({"x_amz_meta_sha256": o[1]} if o[1] else {}))

    do_GET = do_PUT = do_POST = do_DELETE = do_HEAD = handle_any


class Base(unittest.TestCase):
    def setUp(self):
        self.d = pathlib.Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.d, True)
        Store.objects, Store.uploads, Store.puts, Store.wide, Store.break_after = {}, {}, [], False, None
        s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Store)
        threading.Thread(target=s.serve_forever, daemon=True).start()
        self.addCleanup(s.server_close)
        self.addCleanup(s.shutdown)
        self.base = f"http://127.0.0.1:{s.server_port}"
        for p in (mock.patch.object(pub, "PUBLIC", self.base), mock.patch.object(pub, "PART", 5 << 20),
                  mock.patch.object(pub, "check_signatures", lambda *a: None)):
            p.start()
            self.addCleanup(p.stop)

    def iso(self, n=0, version="1.0"):
        """As build-iso.sh names it: the version and the build that are inside."""
        p = self.d / f"kinolune-os-{version}_45.20261230.iso{n}-x86_64.iso"
        p.write_bytes(os.urandom(1 << 20) * 17 + bytes([n]))
        return p

    def results(self, iso, **change):
        rows = [{"check": "fact: iso sha256", "ok": None, "detail": pub.hashes(iso)}]
        rows += [{"check": m, "ok": change.get("ok", True), "detail": ""} for m in pub.MUST]
        f = self.d / "results.json"
        f.write_text(json.dumps(rows))
        return f

    def run_(self, *a):
        with contextlib.redirect_stdout(io.StringIO()) as o:
            pub.main([str(x) for x in a])
        return o.getvalue()

    def sources(self, names=("bash-5.3-1.fc45.src.rpm", "ffmpeg-9.0.2.tar.xz")):
        d = self.d / "sources"
        d.mkdir(exist_ok=True)
        files = []
        for n in names:
            (d / n).write_bytes(n.encode() * 100)
            files.append({"file": n, "size": len(n) * 100, "sha256": pub.hashes(d / n), "packages": ["x"], "licences": ["MIT"]})
        (d / "sources.json").write_text(json.dumps({"schema": 1, "files": files}))
        t = self.d / "packages.tsv"
        t.write_text("source\tpackage\tversion\tlicence\nbash-5.3-1.fc45.src.rpm\tbash\t5.3-1.fc45\tGPL-3.0-or-later\n")
        return ["--packages", t, "--sources", d]

    def prepare(self, version, n=0, *more):
        iso = self.iso(n, version)
        out = self.d / f"out-{version}"
        self.run_("prepare", "--iso", iso, "--edition", "server", "--version", version, "--results", self.results(iso), "--out", out, *self.sources(), *more)
        for s in (self.file(version) + ".minisig", "index.json.minisig"):
            (out / s).write_text("signature")
        return out

    @staticmethod
    def file(v):
        return f"kinolune-os-server-{v}-x86_64.iso"

    def env(self):
        real = {k: os.environ.get("S3_TEST_" + k) for k in ("ENDPOINT", "KEY", "SECRET", "BUCKET")}
        return {"R2_ENDPOINT": real["ENDPOINT"] or self.base, "R2_BUCKET": real["BUCKET"] or "b",
                "R2_ACCESS_KEY_ID": real["KEY"] or ID, "R2_SECRET_ACCESS_KEY": real["SECRET"] or SECRET}


class Publish(Base):
    def upload(self, out, *more):
        with mock.patch.dict(os.environ, self.env()):
            return self.run_("upload", "--out", out, *more)

    def test_a_failed_check_or_another_iso_is_refused(self):
        iso = self.iso()
        for res in (self.results(iso, ok=False), self.results(self.iso(1))):
            with self.assertRaises(SystemExit):
                self.run_("prepare", "--iso", iso, "--edition", "server", "--version", "1.0", "--results", res, "--out", self.d / "x", *self.sources())

    def test_the_version_is_the_one_inside(self):
        """BUG-428: 0.1.0-alpha.1 went out with 0.0.0-ci.131 in the installer and the system."""
        for name in ("kinolune-os-0.0.0-ci.131-x86_64.iso", "kinolune-os-1.0.1_45.20261230.iso1-x86_64.iso", "in.iso"):
            iso = self.iso().rename(self.d / name)
            with self.assertRaisesRegex(SystemExit, "is version .*, not 1.0: "):
                self.run_("prepare", "--iso", iso, "--edition", "server", "--version", "1.0", "--results", self.results(iso), "--out", self.d / "x", *self.sources())
        iso = self.iso().rename(self.d / "kinolune-os-1.0-x86_64.iso")  # VERSION=1.0 by hand
        self.run_("prepare", "--iso", iso, "--edition", "server", "--version", "1.0", "--results", self.results(iso), "--out", self.d / "x", "--first", *self.sources())

    def test_a_missing_check_is_refused(self):
        iso = self.iso()
        res = self.results(iso)
        res.write_text(json.dumps(json.loads(res.read_text())[:-1]))
        with self.assertRaisesRegex(SystemExit, "not tested"):
            self.run_("prepare", "--iso", iso, "--edition", "server", "--version", "1.0", "--results", res, "--out", self.d / "x", *self.sources())

    def test_broken_upload_goes_on_and_old_versions_go(self):
        for i in range(1, 4):
            self.upload(self.prepare(f"1.{i}", i))
        out = self.prepare("1.4", 4)
        Store.break_after, Store.puts = 2, []
        with self.assertRaises(pub.S3Error):
            self.upload(out)
        self.assertEqual(json.loads(Store.objects["os/index.json"][0])["releases"][0]["version"], "1.3")
        Store.break_after = None
        self.upload(out)
        self.assertEqual(Store.puts, [1, 2, 3, 4])  # nothing was sent twice, sources were there
        index = json.loads(Store.objects["os/index.json"][0])
        self.assertEqual([r["version"] for r in index["releases"]], ["1.4", "1.3", "1.2"])
        self.assertFalse([k for k in Store.objects if "/1.1/" in k])
        r = index["releases"][0]
        got = Store.objects[r["url"][len(self.base) + 1:]][0]
        self.assertEqual((len(got), hashlib.sha256(got).hexdigest()), (r["size"], r["sha256"]))
        self.run_("verify", "--out", out)

    def test_a_published_version_never_changes(self):
        self.upload(self.prepare("2.0", 1))
        with self.assertRaisesRegex(SystemExit, "already published"):
            self.prepare("2.0", 2)

    def test_dry_run_writes_nothing(self):
        self.assertIn("os/index.json", self.upload(self.prepare("3.0"), "--dry-run"))
        self.assertEqual(Store.objects, {})

    def test_no_version_without_its_sources(self):
        iso = self.iso()
        for names, what in ((["ffmpeg-9.0.2.tar.xz"], "bash-5.3"), (["bash-5.3-1.fc45.src.rpm"], "FFmpeg")):
            with self.assertRaisesRegex(SystemExit, what):
                self.run_("prepare", "--iso", iso, "--edition", "server", "--version", "1.0", "--results", self.results(iso),
                          "--out", self.d / "x", *self.sources(names))
        self.upload(self.prepare("6.0", 1))
        r = json.loads(Store.objects["os/index.json"][0])["releases"][0]
        listed = json.loads(Store.objects[r["sources_url"][len(self.base) + 1:]][0])["files"]
        for e in listed:
            self.assertEqual(hashlib.sha256(Store.objects[e["url"][len(self.base) + 1:]][0]).hexdigest(), e["sha256"])
        self.assertEqual(len(listed), 2)
        self.assertIn("source packages: 0 sent now", self.upload(self.prepare("6.1", 2)))  # shared between versions

    def test_torrent_has_the_web_seed(self):
        t = (self.prepare("4.0") / (self.file("4.0") + ".torrent")).read_bytes()
        url = f"{self.base}/os/server/4.0/{self.file('4.0')}".encode()
        self.assertIn(b"8:url-listl%d:%s" % (len(url), url), t)


class Key(Base):
    def run_key(self, to, expires="2099-01-01", answers=None):
        out, answers = io.StringIO(), iter(answers or (ENDPOINT, ID, SECRET))
        day = keys.datetime.date

        class S3(pub.S3):
            def __init__(s, endpoint, *a):
                super().__init__(self.base, *a)

        if expires == "2099-01-01":
            expires = (day.today() + keys.datetime.timedelta(days=90)).isoformat()
        with mock.patch.object(keys, "S3", S3), mock.patch.object(keys, "S3Error", pub.S3Error), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            try:
                keys.main(["--to", str(to), "--bucket", "b", "--expires", expires], ask=lambda _: next(answers))
                code = None
            except SystemExit as e:
                code = str(e)
        said = out.getvalue() + (code or "")
        self.assertNotIn(SECRET, said)
        self.assertNotIn(ID, said)
        return code

    def test_stored_in_a_file_and_the_test_object_is_gone(self):
        f = self.d / "k" / "r2.env"
        self.assertIsNone(self.run_key(f))
        self.assertIn(f"R2_SECRET_ACCESS_KEY={SECRET}\n", f.read_text())
        self.assertEqual(Store.objects, {})
        self.assertEqual(os.listdir(f.parent), ["r2.env"])
        if os.name != "nt":
            self.assertEqual(f.stat().st_mode & 0o777, 0o600)

    def test_a_wide_key_is_refused(self):
        Store.wide = True
        self.assertIn("too wide", self.run_key(self.d / "r2.env"))
        self.assertFalse((self.d / "r2.env").exists())

    def test_never_into_a_repository(self):
        (self.d / ".git").mkdir()
        self.assertIn("inside a git repository", self.run_key(self.d / "a" / "r2.env"))

    def test_swapped_fields_and_a_past_date(self):
        self.assertIn("swapped", self.run_key(self.d / "r2.env", answers=(ENDPOINT, SECRET, ID)))
        self.assertIn("end date", self.run_key(self.d / "r2.env", expires="2020-01-01"))

    def test_github_gets_it_on_standard_input(self):
        real, calls = keys.subprocess.run, []
        with mock.patch.object(keys.subprocess, "run", lambda cmd, **k: calls.append((cmd, k)) or real(["git", "--version"], stdout=-1)):
            self.assertIsNone(self.run_key("github"))
        self.assertEqual(len(calls), 5)
        self.assertFalse([c for c, _ in calls if SECRET in " ".join(c) or ID in " ".join(c)])
        self.assertIn(SECRET.encode(), [k["input"] for _, k in calls])


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: MPL-2.0
"""Tests of security-age.py and collect-sources.py, no network, no containers (BUG-390, BUG-388).
Run: python3 -B -m unittest distro/tests/test_scripts.py"""

import contextlib, datetime, functools, hashlib, http.server, importlib.util, io, json, pathlib, sys, tempfile, threading, unittest
from unittest import mock

SCRIPTS = pathlib.Path(__file__).resolve().parents[1] / "scripts"


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), SCRIPTS / f"{name}.py")
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


age, sources = load("security-age"), load("collect-sources")
NOW = datetime.datetime(2026, 12, 25, tzinfo=datetime.timezone.utc)


def advisory(name, severity, days, package="p-1", kind="security"):
    return {"name": name, "type": kind, "severity": severity, "nevra": package,
            "buildtime": int((NOW - datetime.timedelta(days=days)).timestamp())}


class Age(unittest.TestCase):
    def test_only_serious_and_old(self):
        got = age.overdue([advisory("A", "Important", 15), advisory("A", "Important", 15, "q-1"), advisory("B", "Critical", 40),
                           advisory("C", "Important", 14), advisory("D", "Moderate", 90), advisory("E", "Important", 90, kind="bugfix")], 14, NOW)
        self.assertEqual(got, {"A": ("Important", 15, ["p-1", "q-1"]), "B": ("Critical", 40, ["p-1"])})

    def test_an_answer_that_cannot_be_read_is_not_good_news(self):
        for code, out in ((1, "[]"), (0, "no json"), (0, '[{"name": "A"}]')):
            r = mock.Mock(returncode=code, stdout=out, stderr="")
            with mock.patch.object(age.subprocess, "run", return_value=r), mock.patch.object(sys, "argv", ["x", "--image", "i"]), \
                    contextlib.redirect_stdout(io.StringIO()), self.assertRaises(SystemExit) as e:
                age.main()
            self.assertNotIn(e.exception.code, (0, None))


class Sources(unittest.TestCase):
    HEAD = "source\tpackage\tversion\tlicence\n"

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = pathlib.Path(tmp.name)
        self.web = self.d / "web"
        self.put("bash", "5.3.15", "2.fc45", sources.LEAD + b"bash")
        quiet = type("Q", (http.server.SimpleHTTPRequestHandler,), {"log_message": lambda *a: None})
        s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(quiet, directory=str(self.web)))
        threading.Thread(target=s.serve_forever, daemon=True).start()
        self.addCleanup(s.server_close)
        self.addCleanup(s.shutdown)
        p = mock.patch.object(sources, "KOJI", f"http://127.0.0.1:{s.server_port}")
        p.start()
        self.addCleanup(p.stop)

    def put(self, n, v, r, body):
        f = self.web / n / v / r / "src" / f"{n}-{v}-{r}.src.rpm"
        f.parent.mkdir(parents=True)
        f.write_bytes(body)

    def run_(self, *rows):
        (self.d / "list.tsv").write_text(self.HEAD + "".join(rows))
        with mock.patch.object(sys, "argv", ["x", "--list", str(self.d / "list.tsv"), "--out", str(self.d / "out"), "--no-ffmpeg"]), \
                contextlib.redirect_stdout(io.StringIO()):
            sources.main()
        return json.loads((self.d / "out/sources.json").read_text())["files"]

    BASH = "bash-5.3.15-2.fc45.src.rpm\tbash\t5.3.15-2.fc45\tGPL-3.0-or-later\n"

    def test_downloads_what_the_list_says(self):
        got = self.run_(self.BASH, self.BASH.replace("\tbash\t", "\tbash-doc\t"))
        self.assertEqual([(f["file"], f["packages"], f["sha256"]) for f in got],
                         [("bash-5.3.15-2.fc45.src.rpm", ["bash", "bash-doc"], hashlib.sha256(sources.LEAD + b"bash").hexdigest())])

    def test_a_missing_or_wrong_file_is_an_error(self):
        self.put("html", "1", "1", b"<html>sorry</html>")
        for row, what in (("gone-1-1.src.rpm\tgone\t1-1\tMIT\n", "gone-1-1"), ("html-1-1.src.rpm\thtml\t1-1\tMIT\n", "not an rpm"),
                          ("../x-1-1.src.rpm\tx\t1\tMIT\n", "strange")):
            with self.assertRaisesRegex(SystemExit, what):
                self.run_(self.BASH, row)
            self.assertFalse((self.d / "out/sources.json").exists())


class Presets(unittest.TestCase):
    """What the preset turns on is named in the image build too: nothing else applies the preset there."""

    def test_every_unit_is_turned_on(self):
        root = pathlib.Path(__file__).resolve().parents[1]
        wanted = [l.split()[1:] for l in (root / "rootfs/usr/lib/systemd/system-preset/40-alpha.preset").read_text().splitlines() if l.startswith("enable ")]
        built = (root / "Containerfile").read_text()
        built = set(built[built.index("systemctl preset alpha-media.service"):].split(";")[0].replace("\\", " ").split())
        names = {u[0].replace("@.", f"@{u[1]}.") if len(u) > 1 else u[0] for u in wanted}
        self.assertGreater(len(names), 30)
        # The session of a person at the screen exists in the desktop image only.
        self.assertEqual(sorted(names - built), ["alpha-updated-session.socket"])


class HelperLogs(unittest.TestCase):
    """BUG-875: LogLevelMax drops what systemd says at each start, and also all that a program writes, unless its level is raised."""

    def test_a_quiet_unit_keeps_the_words_of_its_program(self):
        units = pathlib.Path(__file__).resolve().parents[1] / "rootfs/usr/lib/systemd/system"
        for name in ("storage", "apps", "backup", "files"):
            self.assertIn("LogLevelMax=notice", (units / f"alpha-admin-{name}@.service").read_text().splitlines())
        for unit in units.glob("*.service"):
            lines = unit.read_text().splitlines()
            if any(l.startswith("LogLevelMax=") for l in lines):
                self.assertIn("LogLevelMax=notice", lines, unit.name)
                self.assertIn("SyslogLevel=notice", lines, unit.name)


if __name__ == "__main__":
    unittest.main()

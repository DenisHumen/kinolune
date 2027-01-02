# SPDX-License-Identifier: MPL-2.0
"""Tests of security-age.py, collect-sources.py and small scripts of the system, no network, no containers (BUG-390, BUG-388).
Run: python3 -B -m unittest distro/tests/test_scripts.py"""

import contextlib, datetime, functools, hashlib, http.server, importlib.util, io, json, os, pathlib, re, shutil, subprocess, sys, tempfile, threading, unittest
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


DISTRO = SCRIPTS.parent
ALPHA = DISTRO / "rootfs/usr/libexec/alpha"


class Folder(unittest.TestCase):
    """A folder with files of a system and programs that only pretend."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = pathlib.Path(tmp.name)

    def put(self, name, text, mode=0o644):
        f = self.d / name
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(text)
        f.chmod(mode)
        return f

    def program(self, name, text):
        self.put(f"bin/{name}", "#!/bin/bash\n" + text + "\n", 0o755)

    def run_(self, *command, typed="", **env):
        return subprocess.run(["bash", *map(str, command)], input=typed, capture_output=True, text=True, timeout=60,
                              env={**os.environ, "PATH": f"{self.d}/bin:{os.environ['PATH']}", "KN_T": str(self.d), **env})


class ScreenLanguage(Folder):
    """BUG-963: the server's own screen was in English, whatever language was chosen."""

    def ask(self):
        return self.run_(ALPHA / "kinolune-language", KINOLUNE_ROOT=str(self.d)).stdout.strip()

    def test_the_chosen_one(self):
        self.assertEqual(self.ask(), "")
        self.put("etc/locale.conf", '# fallback\n\nLANG="C.UTF-8"\n')  # what a server has
        self.assertEqual(self.ask(), "")
        self.put("boot/grub2/grubenv", "# GRUB Environment Block\nkinolune_lang=ru\n####")
        self.assertEqual(self.ask(), "ru")
        self.put("var/lib/alpha/install.json", '{\n  "edition": "server",\n  "language": "uk",\n  "hostname": "ru"\n}\n')
        self.assertEqual(self.ask(), "uk")
        self.put("var/lib/alpha/install.json", '{"edition": "desktop", "language": "uk"}')
        self.assertEqual(self.ask(), "uk")
        self.put("etc/locale.conf", "LANG=en_US.UTF-8\n")  # changed in the settings of Desktop
        self.assertEqual(self.ask(), "en")

    def test_everything_on_the_screen_asks_there(self):
        for name in ("libexec/alpha/kinolune-screen", "libexec/alpha/alpha-rescue-login", "libexec/alpha/kinolune-recovery",
                     "libexec/alpha/kinolune-update-screen", "lib/greenboot/green.d/46_kinolune_recovery.sh"):
            text = (DISTRO / "rootfs/usr" / name).read_text()
            self.assertIn("kinolune-language", text, name)
            self.assertNotIn("/etc/locale.conf", text, name)
        unit = (DISTRO / "rootfs/usr/lib/systemd/system/kinolune-console@.service").read_text()
        self.assertIn("EnvironmentFile=-/run/kinolune-screen/%i.lang", unit)
        self.assertIn("console-start %i", unit)
        self.assertNotIn("/etc/locale.conf", unit)


class ScreenFont(Folder):
    """BUG-964: the kernel has no text screen until a letter is written; a font was refused before that, and nobody tried again."""

    def test_waits_for_the_screen(self):
        tty = self.put("tty1", "")
        self.program("setfont", 'echo "$*" >> "$KN_T/calls"; grep -q . "$KN_T/tty1" && (( $(wc -l < "$KN_T/calls") > 2 ))')
        self.assertEqual(self.run_(ALPHA / "kinolune-font", "ter-v16n", tty).returncode, 0)
        self.assertEqual(set((self.d / "calls").read_text().splitlines()), {f"-C {tty} ter-v16n"})
        self.assertTrue(tty.read_text().endswith("\b \b"), "the letter stays on the screen")

    def test_waits_for_the_graphics_driver(self):
        """It takes the screen over from the firmware, and the font is gone."""
        self.program("udevadm", 'echo "udev $*" >> "$KN_T/calls"')
        self.program("setfont", 'echo font >> "$KN_T/calls"')
        for name, want in (("simpledrmdrmfb", ["udev settle --timeout=5", "font"]), ("i915drmfb", ["font"])):
            (self.d / "calls").unlink(missing_ok=True)
            self.assertEqual(self.run_(ALPHA / "kinolune-font", KINOLUNE_FB=str(self.put("fb", name + "\n"))).returncode, 0)
            self.assertEqual((self.d / "calls").read_text().splitlines(), want, name)

    def test_a_screen_without_fonts_does_not_hold_the_start(self):
        self.program("setfont", "exit 1")
        self.program("sleep", 'echo >> "$KN_T/slept"')
        self.assertEqual(self.run_(ALPHA / "kinolune-font").returncode, 1)
        self.assertLessEqual(len((self.d / "slept").read_text()), 30)


class StartScreen(unittest.TestCase):
    @unittest.skipUnless(shutil.which("node"), "no node")
    def test_question_about_the_disk_key(self):
        r = subprocess.run(["node", DISTRO / "tests/start_screen.mjs"], capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


class NewPassword(Folder):
    """BUG-966: "A new password" on an encrypted disk."""

    KEY = "-".join(["cbdefghi", "jklnrtuv"] * 4)

    def setUp(self):
        super().setUp()
        self.program("lsblk", 'case "$*" in *PKNAME) echo "/dev/x3 root /dev/x";; esac')
        self.program("findmnt", "exit 1")
        self.program("blkid", "echo crypto_LUKS")
        self.program("mountpoint", "exit 1")
        self.program("chpasswd", 'cat >> "$KN_T/passwords"')
        self.program("cryptsetup", 'echo "$*" >> "$KN_T/calls"; [[ "$*" == *--disable-external-tokens* ]] || exit 0  # the chip opens it\n'
                                   f'[[ "$(cat)" == "{self.KEY}" ]] || {{ echo "No key available with this passphrase." >&2; exit 2; }}')
        self.program("mount", 'd="$KN_T/root/ostree/deploy/default/deploy/a.0"; mkdir -p "$d/etc" "$d/usr/share/alpha"; touch "$d/usr/share/alpha/version"\n'
                              'echo "wheel:x:10:admin" > "$d/etc/group"; echo "admin:\\$y\\$x:1::::::" > "$d/etc/shadow"')

    def go(self, lang, *typed):
        return self.run_(DISTRO / "installer/live/usr/libexec/alpha/alpha-new-password", lang, typed="\n".join(typed) + "\n", KINOLUNE_ROOT=f"{self.d}/root")

    def test_asks_for_the_key_in_the_chosen_language(self):
        wrong = self.KEY.replace("cb", "bc", 1)
        for lang, name, short, bad in (("ru", "Запасной ключ: ", "64 буквы, а здесь 3", "Этот ключ не открывает диск"),
                                       ("uk", "Запасний ключ: ", "64 літери, а тут 3", "Цей ключ не відкриває диск"),
                                       ("en", "Recovery key: ", "64 letters, here there are 3", "This key does not open the disk")):
            # Without the dashes, in capitals, in two parts: all the same key.
            r = self.go(lang, "abc", wrong, self.KEY.replace("-", "").upper(), "1", "a new password", "a new password")
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertEqual(r.stdout.count(name), 3, r.stdout)
            self.assertIn(short, r.stdout)
            self.assertIn(bad, r.stdout)
            self.assertNotIn("passphrase", r.stdout + r.stderr)
        self.assertEqual((self.d / "passwords").read_text(), "admin:a new password\n" * 3)

    def test_nothing_opens_without_the_key(self):
        r = self.go("ru", "")
        self.assertEqual(r.returncode, 1)
        self.assertFalse((self.d / "calls").exists(), "tried to open the disk without a key")
        self.assertNotIn("Администраторы", r.stdout)

    def test_one_name_for_the_key(self):
        texts = (DISTRO / "installer/internal/tui/i18n.go").read_text()
        for name in re.findall(r'"key.title": +{"(.*) диска", "(.*) of the disk", "(.*) диска"}', texts)[0]:
            for f in ("installer/live/usr/libexec/alpha/alpha-new-password", "branding/plymouth/kinolune/kinolune.script"):
                self.assertIn(name.lower(), (DISTRO / f).read_text().lower(), f)


if __name__ == "__main__":
    unittest.main()

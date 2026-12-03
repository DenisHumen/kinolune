# SPDX-License-Identifier: MPL-2.0
"""Tests for tools/dev/sort-shared-files: python3 -m unittest tools/dev/test_sort_shared_files.py"""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
_loader = importlib.machinery.SourceFileLoader("sort_shared_files", str(HERE / "sort-shared-files"))
_spec = importlib.util.spec_from_loader("sort_shared_files", _loader)
ssf = importlib.util.module_from_spec(_spec)
sys.modules["sort_shared_files"] = ssf  # dataclasses look the module up
_loader.exec_module(ssf)

ARB = """{
  "@@locale": "en",
  "zeta": "Z",
  "alpha": "A {n}",
  "@alpha": {
    "placeholders": {
      "n": {}
    }
  },
  "@mid": {
    "description": "meta before its key"
  },
  "mid": "M"
}
"""

ALLOW = """# licence header
# header comment

zeta  # last
*-*  # star first
alpha  # first word
"""


def arb(*pairs: tuple[str, str]) -> str:
    body = ",\n".join(f'  "{k}": "{v}"' for k, v in pairs)
    return '{\n  "@@locale": "en",\n' + body + "\n}\n"


class Arb(unittest.TestCase):
    def test_sorted_with_metadata_after_key(self):
        out = ssf.canonical(ssf.ARB, ARB)
        self.assertEqual(list(json.loads(out)), ["@@locale", "alpha", "@alpha", "mid", "@mid", "zeta"])
        self.assertEqual(json.loads(out), json.loads(ARB))
        self.assertEqual(sorted(out.replace(",\n", "\n").splitlines()),
                         sorted(ARB.replace(",\n", "\n").splitlines()))

    def test_idempotent(self):
        once = ssf.canonical(ssf.ARB, ARB)
        self.assertEqual(ssf.canonical(ssf.ARB, once), once)

    def test_locale_first_even_if_misplaced(self):
        text = '{\n  "b": "B",\n  "@@locale": "ru",\n  "a": "A"\n}\n'
        self.assertEqual(list(json.loads(ssf.canonical(ssf.ARB, text))), ["@@locale", "a", "b"])

    def test_unknown_layout_is_refused(self):
        for bad in ('{"a": "A"}\n', '{\n\t"a": "A"\n}\n', '{\n  "a": "A",\n}\n',
                    '{\n  "a": "A",\n  "a": "B"\n}\n'):
            with self.assertRaises(ssf.FormatError, msg=bad):
                ssf.canonical(ssf.ARB, bad)


class Allowlist(unittest.TestCase):
    def test_header_kept_entries_sorted(self):
        out = ssf.canonical(ssf.ALLOW, ALLOW)
        self.assertTrue(out.startswith("# licence header\n# header comment\n\n"))
        self.assertEqual([l.split()[0] for l in out.splitlines()[3:]], ["*-*", "alpha", "zeta"])
        self.assertEqual(sorted(out.splitlines()), sorted(ALLOW.splitlines()))

    def test_comment_among_entries_is_refused(self):
        with self.assertRaises(ssf.FormatError):
            ssf.canonical(ssf.ALLOW, "# h\n\nb  # x\n# stray\na  # y\n")


class Merge3(unittest.TestCase):
    def test_union_of_additions_and_deletions(self):
        base = arb(("a", "A"), ("c", "C"), ("e", "E"))
        ours = arb(("a", "A"), ("b", "B"), ("c", "C"), ("e", "E"))
        theirs = arb(("a", "A2"), ("c", "C"), ("d", "D"))  # changed a, added d, dropped e
        out, conflicts = ssf.merge3(ssf.ARB, base, ours, theirs)
        self.assertEqual(conflicts, [])
        self.assertEqual(json.loads(out), {"@@locale": "en", "a": "A2", "b": "B", "c": "C", "d": "D"})

    def test_same_key_changed_both_sides(self):
        base = arb(("a", "A"))
        _, conflicts = ssf.merge3(ssf.ARB, base, arb(("a", "X")), arb(("a", "Y")))
        self.assertEqual(conflicts, ["a"])

    def test_unsorted_side_is_accepted(self):
        """An old PR branch that appended at the end still merges with a sorted main."""
        base = arb(("b", "B"), ("a", "A"))
        ours = arb(("b", "B"), ("a", "A"), ("z", "Z"), ("c", "C"))
        theirs = arb(("a", "A"), ("b", "B"), ("d", "D"))
        out, conflicts = ssf.merge3(ssf.ARB, base, ours, theirs)
        self.assertEqual(conflicts, [])
        self.assertEqual(list(json.loads(out)), ["@@locale", "a", "b", "c", "d", "z"])


def git(cwd: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", "-C", str(cwd), *args], capture_output=True, text=True)


class GitMerge(unittest.TestCase):
    """What the sorted order buys: parallel additions no longer collide."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = Path(self.tmp.name)
        git(self.repo, "init", "-q", "-b", "main")
        git(self.repo, "config", "user.email", "t@example.invalid")
        git(self.repo, "config", "user.name", "t")
        self.arb = self.repo / ssf.ARB_DIR / "app_en.arb"
        self.arb.parent.mkdir(parents=True)

    def tearDown(self):
        self.tmp.cleanup()

    def commit(self, text: str, msg: str) -> None:
        self.arb.write_text(text, encoding="utf-8")
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", msg)

    def branches(self, base: str, a: str, b: str) -> subprocess.CompletedProcess[str]:
        self.commit(base, "base")
        git(self.repo, "checkout", "-q", "-b", "pr")
        self.commit(a, "pr")
        git(self.repo, "checkout", "-q", "main")
        self.commit(b, "main")
        git(self.repo, "checkout", "-q", "pr")
        return git(self.repo, "merge", "-q", "--no-edit", "main")

    keys = [(f"k{i:02d}", str(i)) for i in range(0, 40, 2)]

    def test_appending_conflicts(self):
        r = self.branches(arb(*self.keys), arb(*self.keys, ("musicX", "x")),
                          arb(*self.keys, ("homeY", "y")))
        self.assertNotEqual(r.returncode, 0)

    def test_sorted_insertions_merge_cleanly(self):
        base = ssf.canonical(ssf.ARB, arb(*self.keys))
        a = ssf.canonical(ssf.ARB, arb(*self.keys, ("k07", "x")))
        b = ssf.canonical(ssf.ARB, arb(*self.keys, ("k31", "y")))
        r = self.branches(base, a, b)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(ssf.canonical(ssf.ARB, self.arb.read_text()), self.arb.read_text())

    def test_resolve_after_conflict(self):
        # An old-style PR appended `zzMusic`; main got `zzHome` and `k05`.
        r = self.branches(arb(*self.keys), arb(*self.keys, ("zzMusic", "x")),
                          ssf.canonical(ssf.ARB, arb(*self.keys, ("zzHome", "y"), ("k05", "z"))))
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(ssf.resolve(self.repo), 0)
        out = self.arb.read_text()
        self.assertEqual(
            {k: json.loads(out)[k] for k in ("zzMusic", "zzHome", "k05")},
            {"zzMusic": "x", "zzHome": "y", "k05": "z"},
        )
        self.assertEqual(ssf.canonical(ssf.ARB, out), out)
        self.assertEqual(git(self.repo, "diff", "--name-only", "--diff-filter=U").stdout, "")


class RepoFiles(unittest.TestCase):
    def test_pseudo_locale_order_follows_en(self):
        """tool/pseudo_l10n.dart writes en_XA in app_en.arb order; both sorted keeps them equal."""
        d = ssf.ROOT / ssf.ARB_DIR
        en = [k for k in json.loads((d / "app_en.arb").read_text()) if not k.startswith("@")]
        xa = [k for k in json.loads((d / "app_en_XA.arb").read_text()) if k != "@@locale"]
        self.assertEqual(en, xa)


if __name__ == "__main__":
    unittest.main()

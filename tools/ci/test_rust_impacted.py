# SPDX-License-Identifier: MPL-2.0
"""Tests of tools/ci/rust_impacted.py: python3 -m unittest tools/ci/test_rust_impacted.py"""

from __future__ import annotations

import io
import json
import os
import pathlib
import re
import sys
import tempfile
import textwrap
import unittest
from contextlib import redirect_stderr
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import rust_impacted as ri  # noqa: E402


class SyntheticTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        root = self.root = pathlib.Path(self.tmp.name)

        def crate(path: str, body: str) -> None:
            d = root / path
            d.mkdir(parents=True)
            (d / "Cargo.toml").write_text(textwrap.dedent(body))

        (root / "Cargo.toml").write_text('[workspace]\nmembers = ["core/crates/*", "server"]\n')
        crate("core/crates/base", '[package]\nname = "base"\n')
        crate("core/crates/mid", '[package]\nname = "mid"\n[dependencies]\nbase = { path = "../base" }\n')
        crate("core/crates/top", '[package]\nname = "top"\n[dev-dependencies]\nmid = { path = "../mid" }\n')
        crate("core/crates/pa-ffi", '[package]\nname = "pa-ffi"\n')
        crate("server", '[package]\nname = "srv"\n[dependencies]\nbase = { path = "../core/crates/base" }\n')
        self.dirs, self.deps = ri.crates_from_manifests(root)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def select(self, *changed: str):
        try:
            return ri.select(list(changed), self.dirs, self.deps)
        except ri.Full as e:
            return "full", str(e)

    def test_reverse_dependencies_include_dev_dependencies(self) -> None:
        self.assertEqual(self.select("core/crates/base/src/lib.rs"), (["base"], ["base", "mid", "srv", "top"]))
        self.assertEqual(self.select("core/crates/mid/src/lib.rs"), (["mid"], ["mid", "top"]))
        self.assertEqual(self.select("server/src/main.rs"), (["srv"], ["srv"]))

    def test_global_and_unowned_inputs_go_full(self) -> None:
        for f in ("Cargo.lock", "Cargo.toml", "rust-toolchain.toml", ".config/nextest.toml",
                  "tools/ci/quarantine.txt", "tools/other/thing.rs"):
            with self.subTest(changed=f):
                self.assertEqual(self.select(f)[0], "full")

    def test_extra_inputs_and_ignored_files(self) -> None:
        self.assertEqual(self.select("clients/apple/TVApp/project.yml"), (["pa-ffi"], ["pa-ffi"]))
        self.assertEqual(self.select("docs/dev/notes.md", "core/fuzz/fuzz_targets/x.rs"), ([], []))
        # The Dart half of a mixed PR and packaging files are not Rust inputs.
        self.assertEqual(
            self.select("clients/flutter/app/lib/x.dart", "packaging/server/Dockerfile", "server/src/a.rs"),
            (["srv"], ["srv"]),
        )
        # A crate's own Cargo.toml is that crate, not the workspace.
        self.assertEqual(self.select("core/crates/mid/Cargo.toml")[0], ["mid"])

    def test_metadata_matches_manifests(self) -> None:
        def pkg(name: str, path: str, deps: list[str]) -> dict:
            return {
                "id": f"{name} 0.1.0", "name": name,
                "manifest_path": str(self.root / path / "Cargo.toml"),
                "dependencies": [{"name": d, "path": str(self.root / self.dirs[d])} for d in deps]
                + [{"name": "serde", "source": "registry"}],
            }
        meta = {
            "workspace_root": str(self.root),
            "workspace_members": [f"{n} 0.1.0" for n in self.dirs],
            "packages": [pkg(n, d, sorted(self.deps[n])) for n, d in self.dirs.items()],
        }
        self.assertEqual(ri.crates_from_metadata(json.dumps(meta), self.root), (self.dirs, self.deps))

    def test_output_and_fail_open(self) -> None:
        changed = self.root / "changed.txt"
        changed.write_text("core/crates/mid/src/lib.rs\n")
        out = self.root / "gh"
        with mock.patch.dict(os.environ, {"GITHUB_OUTPUT": str(out)}), redirect_stderr(io.StringIO()):
            ri.main(["--root", str(self.root), "--files", str(changed), "--metadata", str(self.root / "nope.json")])
        self.assertEqual(
            out.read_text(),
            "full=false\npackages=mid top\nfilterset=rdeps(mid)\ncount=2\nos_packages=\n",
        )
        out.unlink()
        with mock.patch.dict(os.environ, {"GITHUB_OUTPUT": str(out)}), redirect_stderr(io.StringIO()):
            ri.main(["--root", str(self.root / "missing"), "--files", str(changed)])
        self.assertTrue(out.read_text().startswith("full=true\npackages=\n"))


REPO = pathlib.Path(__file__).resolve().parents[2]
INCLUDE_RE = re.compile(r"""include_(?:str|bytes)!\(\s*"((?:\.\./)+[^"]*)"\s*\)""")
MANIFEST_JOIN_RE = re.compile(r"""CARGO_MANIFEST_DIR"\)\)?\s*\)?\s*\.join\(\s*"((?:\.\./)+[^"]*)"\s*\)""")
CONCAT_RE = re.compile(r"""env!\("CARGO_MANIFEST_DIR"\),\s*"/((?:\.\./)+[^"]*)\"""")


@unittest.skipUnless((REPO / "Cargo.toml").is_file(), "needs the repository checkout")
class RepoTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.dirs, cls.deps = ri.crates_from_manifests(REPO)

    def test_cross_crate_reads_are_mapped(self) -> None:
        """Every file a test reads from outside its crate selects that crate."""
        checked = 0
        for name, d in sorted(self.dirs.items()):
            for src in sorted((REPO / d).rglob("*.rs")):
                if "target" in src.parts:
                    continue
                text = src.read_text(errors="replace")
                refs = [(src.parent, m) for m in INCLUDE_RE.findall(text)]
                refs += [(REPO / d, m) for m in MANIFEST_JOIN_RE.findall(text) + CONCAT_RE.findall(text)]
                for base, rel in refs:
                    target = os.path.relpath(os.path.normpath(base / rel), REPO).replace(os.sep, "/")
                    if target in (".", "") or target == d or target.startswith(d + "/"):
                        continue  # inside the crate, or the repo root (joined further on)
                    probe = target if "." in target.rsplit("/", 1)[-1] else target + "/x"
                    with self.subTest(crate=name, reads=target):
                        try:
                            _, selected = ri.select([probe], self.dirs, self.deps)
                        except ri.Full:
                            continue  # a global input: everything runs
                        self.assertIn(name, selected, f"add {target} to EXTRA_INPUTS")
                        checked += 1
        self.assertGreater(checked, 3)

    def test_known_answers(self) -> None:
        roots, packages = ri.select(["core/crates/pa-vfs/src/lib.rs"], self.dirs, self.deps)
        self.assertEqual(roots, ["pa-vfs"])
        self.assertIn("pa-ffi", packages)
        self.assertIn("pa-server", packages)
        self.assertLess(len(packages), len(self.dirs))
        _, packages = ri.select(["server/src/main.rs"], self.dirs, self.deps)
        self.assertEqual(packages, ["pa-server"])
        _, packages = ri.select(["docs/dev/db.md"], self.dirs, self.deps)
        self.assertIn("pa-library", packages)


if __name__ == "__main__":
    unittest.main()

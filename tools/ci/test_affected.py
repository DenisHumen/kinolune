# SPDX-License-Identifier: MPL-2.0
"""Tests of tools/ci/affected.py: python3 -m unittest tools/ci/test_affected.py"""

from __future__ import annotations

import pathlib
import sys
import tempfile
import textwrap
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import affected  # noqa: E402


class GlobTest(unittest.TestCase):
    def test_github_paths_semantics(self) -> None:
        pats = ["core/crates/**", "tools/*/versions.sh", "!**/*.md"]
        self.assertTrue(affected.matches("core/crates/pa-vfs/src/lib.rs", pats))
        self.assertFalse(affected.matches("core/crates/pa-vfs/README.md", pats))
        self.assertTrue(affected.matches("tools/mpv/versions.sh", pats))
        self.assertFalse(affected.matches("tools/mpv/sub/versions.sh", pats))
        self.assertFalse(affected.matches("README.md", pats))
        self.assertFalse(affected.matches("core/justfile", pats))

    def test_last_match_wins(self) -> None:
        pats = ["docs/**", "!docs/**/*.md", "docs/dev/ci-affected.md"]
        self.assertTrue(affected.matches("docs/dev/ci-affected.md", pats))
        self.assertFalse(affected.matches("docs/dev/other.md", pats))
        self.assertTrue(affected.matches("docs/api/openapi.yaml", pats))

    def test_parse_patterns_skips_comments(self) -> None:
        text = '# note\n  "a/**"\n\n  b/c.py  # why\n'
        self.assertEqual(affected.parse_patterns(text), ["a/**", "b/c.py"])


class CrateClosureTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        root = pathlib.Path(self.tmp.name)
        self.root = root

        def crate(path: str, body: str) -> None:
            d = root / path
            d.mkdir(parents=True)
            (d / "Cargo.toml").write_text(textwrap.dedent(body))

        (root / "Cargo.toml").write_text(textwrap.dedent("""
            [workspace]
            members = ["core/crates/*", "server"]
            [workspace.dependencies]
            c-shared = { path = "core/crates/c-shared" }
        """))
        crate("core/crates/a", """
            [package]
            name = "a"
            [dependencies]
            b = { path = "../b" }
            [dev-dependencies]
            t = { path = "../t" }
        """)
        crate("core/crates/b", """
            [package]
            name = "b"
            [target.'cfg(unix)'.dependencies]
            c-shared.workspace = true
            [dev-dependencies]
            u = { path = "../u" }
        """)
        crate("core/crates/c-shared", '[package]\nname = "c-shared"\n')
        crate("core/crates/t", '[package]\nname = "t"\n')
        crate("core/crates/u", '[package]\nname = "u"\n')
        crate("server", """
            [package]
            name = "srv"
            [dependencies]
            a = { path = "../core/crates/a" }
        """)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_closure_follows_path_target_and_workspace_deps(self) -> None:
        self.assertEqual(
            affected.crate_closure("a", self.root),
            ["core/crates/a", "core/crates/b", "core/crates/c-shared", "core/crates/t"],
        )

    def test_package_name_differs_from_directory(self) -> None:
        self.assertIn("server", affected.crate_closure("srv", self.root))

    def test_expand(self) -> None:
        pats = affected.expand(["crate:b", "x/**", "!**/*.md"], self.root)
        self.assertEqual(
            pats,
            ["core/crates/b/**", "core/crates/c-shared/**", "core/crates/u/**", "x/**", "!**/*.md"],
        )
        self.assertTrue(affected.matches("core/crates/c-shared/src/lib.rs", pats))
        self.assertFalse(affected.matches("core/crates/a/src/lib.rs", pats))

    def test_unknown_package_fails_open(self) -> None:
        pats = affected.expand(["crate:gone", "!**/*.md"], self.root)
        self.assertEqual(pats, ["**", "!**/*.md"])
        self.assertTrue(affected.matches("anything/at/all.rs", pats))
        self.assertEqual(affected.expand(["x/**", "!crate:gone"], self.root), ["x/**"])


REPO = pathlib.Path(__file__).resolve().parents[2]


def workflow_patterns(name: str) -> list[str]:
    """The `patterns: |` block of the affected job in one workflow."""
    lines = (REPO / ".github/workflows" / name).read_text().splitlines()
    start = next(i for i, l in enumerate(lines) if l.strip() == "patterns: |") + 1
    indent = len(lines[start]) - len(lines[start].lstrip())
    block = []
    for line in lines[start:]:
        if line.strip() and len(line) - len(line.lstrip()) < indent:
            break
        block.append(line)
    return affected.expand(affected.parse_patterns("\n".join(block)), REPO)


@unittest.skipUnless((REPO / "Cargo.toml").is_file(), "needs the repository checkout")
class RepoWorkflowsTest(unittest.TestCase):
    """Fixtures on the real workflows: an under-matching gate would turn the
    heavy suites into silent no-ops, so pin a few known answers."""

    def test_apple_core_follows_pa_ffi_closure(self) -> None:
        pats = workflow_patterns("apple-core.yml")
        self.assertFalse(affected.matches("core/crates/pa-library/src/lib.rs", pats))
        self.assertTrue(affected.matches("core/crates/pa-vfs/src/lib.rs", pats))
        self.assertTrue(affected.matches("core/crates/pa-ffi/src/lib.rs", pats))
        self.assertTrue(affected.matches("Cargo.lock", pats))

    def test_ffi_bindings_sees_out_of_crate_inputs(self) -> None:
        pats = workflow_patterns("ffi-bindings.yml")
        self.assertTrue(affected.matches("clients/apple/TVApp/project.yml", pats))
        self.assertTrue(affected.matches("core/crates/pa-vfs/src/lib.rs", pats))

    def test_docs_only_change_runs_nothing(self) -> None:
        for wf in sorted((REPO / ".github/workflows").glob("*.yml")):
            if "uses: ./.github/workflows/affected.yml" not in wf.read_text():
                continue
            with self.subTest(workflow=wf.name):
                pats = workflow_patterns(wf.name)
                self.assertFalse(affected.matches("docs/ROADMAP.md", pats))
                self.assertTrue(affected.matches(".github/workflows/affected.yml", pats))


if __name__ == "__main__":
    unittest.main()

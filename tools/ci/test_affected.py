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
WORKFLOWS = REPO / ".github/workflows"
# Workflows that build or test something heavy: a PR starts them only through
# their `paths` filter (docs/dev/ci-affected.md).
HEAVY = (
    "android-core", "apple-core", "distro", "distro-iso", "ffi-bindings", "ffmpeg",
    "flavors", "flutter", "fuzz", "libmpv", "libsmb2", "linux-packages", "netem",
    "pa-core", "rust", "server", "soak",
)


def pr_paths(name: str) -> list[str]:
    """`on.pull_request.paths` of one workflow (block or inline list), comments dropped."""
    pats = affected.pr_paths((WORKFLOWS / name).read_text())
    if pats is None:
        raise AssertionError(f"{name}: pull_request has no paths filter")
    return pats


@unittest.skipUnless((REPO / "Cargo.toml").is_file(), "needs the repository checkout")
class RepoWorkflowsTest(unittest.TestCase):
    """Fixtures on the real workflows: an under-matching filter would turn the
    heavy suites into silent no-ops on PRs, so pin a few known answers."""

    def test_heavy_workflows_filter_pull_requests(self) -> None:
        for name in HEAVY:
            with self.subTest(workflow=name):
                pats = pr_paths(f"{name}.yml")
                self.assertTrue(pats)
                self.assertTrue(affected.matches(f".github/workflows/{name}.yml", pats))

    def test_docs_only_change_runs_nothing_heavy(self) -> None:
        for name in HEAVY:
            with self.subTest(workflow=name):
                pats = pr_paths(f"{name}.yml")
                self.assertFalse(affected.matches("docs/ROADMAP.md", pats))
                self.assertFalse(affected.matches("docs/dev/testing.md", pats))

    def test_apple_core_follows_pa_ffi_closure(self) -> None:
        pats = pr_paths("apple-core.yml")
        self.assertFalse(affected.matches("core/crates/pa-twitch/src/lib.rs", pats))
        self.assertTrue(affected.matches("core/crates/pa-vfs/src/lib.rs", pats))
        # TV-007: the library facade of pa-ffi reads pa-catalog.
        self.assertTrue(affected.matches("core/crates/pa-library/src/lib.rs", pats))
        self.assertTrue(affected.matches("core/crates/pa-ffi/src/lib.rs", pats))
        self.assertTrue(affected.matches("Cargo.lock", pats))
        self.assertFalse(affected.matches("core/crates/pa-vfs/README.md", pats))

    def test_ffi_bindings_sees_out_of_crate_inputs(self) -> None:
        pats = pr_paths("ffi-bindings.yml")
        self.assertTrue(affected.matches("clients/apple/TVApp/project.yml", pats))
        self.assertTrue(affected.matches("core/crates/pa-vfs/src/lib.rs", pats))

    def test_server_follows_pa_server_closure(self) -> None:
        pats = pr_paths("server.yml")
        self.assertTrue(affected.matches("core/crates/pa-library/src/lib.rs", pats))
        # SRV-016: the server runs Twitch jobs, so pa-twitch is in its closure now.
        self.assertTrue(affected.matches("core/crates/pa-twitch/src/lib.rs", pats))
        self.assertFalse(affected.matches("core/crates/pa-lyrics/src/lib.rs", pats))

    def test_flutter_ui_change_skips_native_suites(self) -> None:
        f = "clients/flutter/app/lib/screens/home_screen.dart"
        self.assertTrue(affected.matches(f, pr_paths("flutter.yml")))
        for name in ("flavors", "rust", "server", "apple-core", "pa-core", "soak", "netem"):
            with self.subTest(workflow=name):
                self.assertFalse(affected.matches(f, pr_paths(f"{name}.yml")))

    def test_flavors_runs_for_build_inputs(self) -> None:
        pats = pr_paths("flavors.yml")
        self.assertTrue(affected.matches("clients/flutter/app/pubspec.yaml", pats))
        self.assertTrue(affected.matches("clients/flutter/app/android/app/build.gradle.kts", pats))
        self.assertTrue(affected.matches("core/crates/pa-twitch/src/lib.rs", pats))

    def test_no_workflow_uses_the_removed_gate(self) -> None:
        for wf in sorted(WORKFLOWS.glob("*.yml")):
            with self.subTest(workflow=wf.name):
                text = wf.read_text()
                self.assertNotIn("workflows/affected.yml", text)
                self.assertNotIn("queue/", text, "the batch queue is parked")

    def test_crate_blocks_are_in_sync(self) -> None:
        for wf in sorted(WORKFLOWS.glob("*.yml")):
            with self.subTest(workflow=wf.name):
                text = wf.read_text()
                self.assertEqual(affected.sync_text(text, REPO), text)


class LargePrTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        d = pathlib.Path(self.tmp.name)
        (d / "a.yml").write_text('on:\n  pull_request:\n    paths:\n      # x\n      - "a/**"\n  push:\n')
        (d / "b.yml").write_text('on:\n  pull_request:\n    paths: ["b/**", "!**/*.md"]\n')
        (d / "all.yml").write_text("on:\n  pull_request:\n    types: [opened]\n")
        self.wfs = sorted(d.glob("*.yml"))

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_pr_paths(self) -> None:
        by = {w.name: affected.pr_paths(w.read_text()) for w in self.wfs}
        self.assertEqual(by, {"a.yml": ["a/**"], "b.yml": ["b/**", "!**/*.md"], "all.yml": None})

    def test_small_pr_trusts_the_filter(self) -> None:
        self.assertEqual(affected.not_started(["a/x"], set(), self.wfs, limit=3), [])

    def test_large_pr_reports_touched_workflows_without_a_run(self) -> None:
        files = [f"z/{i}" for i in range(5)] + ["a/x", "b/y.md"]
        self.assertEqual(affected.not_started(files, set(), self.wfs, limit=3), [".github/workflows/a.yml"])
        self.assertEqual(affected.not_started(files, {".github/workflows/a.yml"}, self.wfs, limit=3), [])


class SyncPathsTest(CrateClosureTest):
    def test_regenerates_stale_block(self) -> None:
        wf = textwrap.dedent("""\
            on:
              pull_request:
                paths:
                  # BEGIN crate:b (tools/ci/affected.py sync-paths)
                  - "core/crates/b/**"
                  # END crate:b
                  - "x/**"
            """)
        new = affected.sync_text(wf, self.root)
        self.assertIn('      - "core/crates/c-shared/**"\n      - "core/crates/u/**"\n      # END crate:b', new)
        self.assertEqual(affected.sync_text(new, self.root), new)
        f = self.root / "w.yml"
        f.write_text(wf)
        self.assertEqual(affected.sync_paths([f], check=True, root=self.root), 1)
        self.assertEqual(f.read_text(), wf)
        self.assertEqual(affected.sync_paths([f], check=False, root=self.root), 0)
        self.assertEqual(f.read_text(), new)

    def test_unknown_package_fails_open(self) -> None:
        wf = "    # BEGIN crate:gone (x)\n    - \"a/**\"\n    # END crate:gone\n"
        self.assertIn('- "**"', affected.sync_text(wf, self.root))


if __name__ == "__main__":
    unittest.main()

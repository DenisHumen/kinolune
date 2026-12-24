# SPDX-License-Identifier: MPL-2.0
"""Tests for check_signing_secrets.py (BUG-047). Run: python3 -m unittest tools/ci/test_check_signing_secrets.py"""

from __future__ import annotations

import pathlib
import sys
import tempfile
import textwrap
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import check_signing_secrets as lint  # noqa: E402

REPO = pathlib.Path(__file__).resolve().parents[2]


def run(workflow: str) -> tuple[list[str], list[str]]:
    with tempfile.TemporaryDirectory() as tmp:
        path = pathlib.Path(tmp) / "w.yml"
        path.write_text(textwrap.dedent(workflow), encoding="utf-8")
        return lint.check(path)


class SigningSecretsLint(unittest.TestCase):
    def test_key_in_release_environment_passes(self) -> None:
        errors, _ = run(
            """
            on: {push: {tags: ["app-v*"]}}
            jobs:
              sign:
                runs-on: ubuntu-24.04
                environment: release
                steps:
                  - env: {K: "${{ secrets.MINISIGN_RELEASE_KEY }}"}
                    run: echo
            """
        )
        self.assertEqual(errors, [])

    def test_environment_as_mapping_passes(self) -> None:
        errors, _ = run(
            """
            on: push
            jobs:
              sign:
                runs-on: ubuntu-24.04
                environment: {name: release, url: "https://example.invalid"}
                steps: [{run: "echo ${{ secrets.MINISIGN_RELEASE_KEY }}"}]
            """
        )
        self.assertEqual(errors, [])

    def test_key_without_environment_fails(self) -> None:
        errors, _ = run(
            """
            on: push
            jobs:
              assemble:
                runs-on: ubuntu-24.04
                steps:
                  - env: {K: "${{ secrets.MINISIGN_RELEASE_KEY }}"}
                    run: echo
            """
        )
        self.assertEqual(len(errors), 1)
        self.assertIn("MINISIGN_RELEASE_KEY", errors[0])

    def test_key_in_other_environment_fails(self) -> None:
        errors, _ = run(
            """
            on: push
            jobs:
              sign:
                runs-on: ubuntu-24.04
                environment: store
                steps: [{run: "echo ${{ secrets['MINISIGN_RELEASE_KEY'] }}"}]
            """
        )
        self.assertEqual(len(errors), 1)

    def test_store_key_only_in_the_store_environment(self) -> None:
        workflow = """
            on: workflow_dispatch
            jobs:
              upload:
                runs-on: macos-26
                environment: %s
                steps: [{run: "echo ${{ secrets.APPLE_DISTRIBUTION_P12 }}"}]
            """
        self.assertEqual(run(workflow % "store")[0], [])
        errors = run(workflow % "release")[0]
        self.assertEqual(len(errors), 1)
        self.assertIn("`environment: store`", errors[0])

    def test_secrets_inherit_fails(self) -> None:
        errors, _ = run(
            """
            on: push
            jobs:
              call:
                uses: ./.github/workflows/other.yml
                secrets: inherit
            """
        )
        self.assertEqual(len(errors), 1)

    def test_reusable_workflow_fails(self) -> None:
        errors, _ = run(
            """
            on: {workflow_call: {}}
            jobs:
              sign:
                runs-on: ubuntu-24.04
                environment: release
                steps: [{run: "echo ${{ secrets.MINISIGN_RELEASE_KEY }}"}]
            """
        )
        self.assertEqual(len(errors), 1)

    def test_pending_secret_is_a_notice(self) -> None:
        errors, notices = run(
            """
            on: push
            jobs:
              android:
                runs-on: ubuntu-24.04
                steps: [{run: "echo ${{ secrets.ANDROID_KEYSTORE_BASE64 }}"}]
            """
        )
        self.assertEqual(errors, [])
        self.assertEqual(len(notices), 1)

    def test_repository_workflows_pass(self) -> None:
        files = sorted((REPO / ".github" / "workflows").glob("*.yml"))
        self.assertTrue(files)
        errors = [e for f in files for e in lint.check(f)[0]]
        self.assertEqual(errors, [])


if __name__ == "__main__":
    unittest.main()

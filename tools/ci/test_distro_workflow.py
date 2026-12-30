#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""distro.yml: :nightly moves only after every VM test of the same run (CI-022).

Everybody who follows :nightly gets what it points to. The workflow is read as it
is; nothing is started. Run: python3 -B -m unittest tools/ci/test_distro_workflow.py
"""

import re
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
TEXT = (ROOT / ".github/workflows/distro.yml").read_text(encoding="utf-8")
JOBS = yaml.safe_load(TEXT)["jobs"]
VM = sorted(name for name in JOBS if name.startswith("vm-"))
MAIN, REPO = "refs/heads/main", "DenisHumen/kinolune"
#: name -> (event, ref, inputs.promote)
EVENTS = {
    "merge": ("push", MAIN, ""),
    "by hand on main": ("workflow_dispatch", MAIN, "none"),
    "by hand on a branch": ("workflow_dispatch", "refs/heads/fix/x", "none"),
    "promote": ("workflow_dispatch", MAIN, "stable"),
    "night": ("schedule", MAIN, ""),
    "release tag": ("push", "refs/tags/os-v1.2.3", ""),
}
#: A status function in `if` switches off "all needs succeeded".
STATUS = re.compile(r"\b(always|failure|cancelled|success)\s*\(")


def holds(condition: str, event: tuple[str, str, str], repo: str = REPO) -> bool:
    """The `if` of a job for an event, without the state of its needs."""
    name, ref, promote = event
    text = condition.replace("${{", "").replace("}}", "")
    for key, value in {
        "github.event.pull_request.draft": "False", "github.event_name": repr(name), "github.ref": repr(ref),
        "github.repository": repr(repo), "inputs.promote": repr(promote),
    }.items():
        text = text.replace(key, value)
    text = re.sub(r"startsWith\(([^,]+), ([^)]+)\)", r"(\1).startswith(\2)", text)
    text = text.replace("&&", " and ").replace("||", " or ").replace("== false", "== False")
    if not re.fullmatch(r"(?:'[^']*'|[()\s.=!]|\b(?:and|or|startswith|False)\b)*", text):
        raise ValueError(f"this test does not understand: {text}")
    return bool(eval(" ".join(text.split()), {"__builtins__": {}}))  # noqa: S307 - checked above


def nightly_starts(event: tuple[str, str, str], results: dict[str, str] | None = None, repo: str = REPO) -> bool:
    """As GitHub decides: the condition holds and every needed job succeeded."""
    results = results or {}
    for need in JOBS["nightly"]["needs"]:
        ran = holds(JOBS[need]["if"], event, repo)
        if (results.get(need, "success") if ran else "skipped") != "success":
            return False
    return holds(JOBS["nightly"]["if"], event, repo)


class Nightly(unittest.TestCase):
    def test_waits_for_the_image_and_every_vm_test(self):
        self.assertGreaterEqual(len(VM), 3)
        self.assertEqual(sorted(JOBS["nightly"]["needs"]), sorted(["publish", *VM]))

    def test_moves_after_a_merge_and_by_hand_on_main_only(self):
        for name, event in EVENTS.items():
            with self.subTest(name):
                self.assertEqual(nightly_starts(event), name in ("merge", "by hand on main"))
        self.assertFalse(nightly_starts(EVENTS["merge"], repo="somebody/fork"))

    def test_stays_when_any_needed_job_did_not_succeed(self):
        for need in JOBS["nightly"]["needs"]:
            for result in ("failure", "cancelled", "skipped"):
                with self.subTest(f"{need} {result}"):
                    self.assertFalse(nightly_starts(EVENTS["merge"], {need: result}))

    def test_nothing_makes_a_red_job_count_as_green(self):
        self.assertNotRegex(JOBS["nightly"]["if"], STATUS)
        for name in ["publish", *VM]:
            with self.subTest(name):
                self.assertNotRegex(JOBS[name]["if"], STATUS)
                self.assertNotIn("continue-on-error", JOBS[name])
                self.assertFalse([s for s in JOBS[name]["steps"] if "continue-on-error" in s])

    def test_only_two_jobs_move_a_channel(self):
        def moves(job):
            return any(re.search(r"skopeo copy|move-nightly\.sh|:nightly\"?$", s.get("run", ""), re.M) for s in job["steps"])
        self.assertEqual({name for name, job in JOBS.items() if moves(job)}, {"nightly", "promote"})

    def test_only_these_jobs_may_write_packages(self):
        write = {name for name, job in JOBS.items() if job.get("permissions", {}).get("packages") == "write"}
        self.assertEqual(write, {"publish", "nightly", "promote"})
        self.assertEqual(JOBS["nightly"]["permissions"], {"contents": "read", "packages": "write"})

    def test_gets_version_and_digest_of_this_run(self):
        self.assertEqual(JOBS["publish"]["outputs"], {
            "version": "${{ steps.meta.outputs.version }}", "full": "${{ steps.meta.outputs.full }}", "digest": "${{ steps.push.outputs.digest }}"})
        ids = {s.get("id") for s in JOBS["publish"]["steps"]}
        self.assertLessEqual({"meta", "push"}, ids)


if __name__ == "__main__":
    unittest.main()

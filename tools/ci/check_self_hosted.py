#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Lint: jobs that may run on the self-hosted runner stay secret-free (ADR-0197).

A job "may run on the self-hosted runner" when its `runs-on` mentions
`self-hosted` or `kinolune-175`. For every such job this fails when:

- the workflow has any trigger other than push, pull_request,
  workflow_dispatch, schedule and merge_group (pull_request_target,
  workflow_run, issue_comment… would hand the runner untrusted code or a
  write token; merge_group runs already-approved code and the expression
  below sends it to a GitHub-hosted runner);
- the job references `secrets.*` (other than `secrets.GITHUB_TOKEN`), uses
  `secrets: inherit`, or has an `environment`;
- the job (or the workflow, when the job sets none) grants any `write`
  permission or `write-all`;
- `runs-on` is not the guarded expression: it must route fork pull requests
  and Dependabot to a GitHub-hosted runner and honour the
  `vars.KINOLUNE_SELF_HOSTED` switch.

The real boundary is the job-started hook in the runner image
(tools/ci/self-hosted/job-guard.sh); this lint keeps mistakes out of review.
Usage: check_self_hosted.py [workflow dir]   (default .github/workflows)
"""

from __future__ import annotations

import json
import pathlib
import re
import sys

import yaml

ALLOWED_EVENTS = {"push", "pull_request", "workflow_dispatch", "schedule", "merge_group"}
SECRET_RE = re.compile(r"(?<![A-Za-z_])secrets\.(?!GITHUB_TOKEN\b)[A-Za-z_][A-Za-z0-9_]*|secrets\[")
REQUIRED_IN_RUNS_ON = (
    "vars.KINOLUNE_SELF_HOSTED",
    "github.event.pull_request.head.repo.full_name == github.repository",
    "dependabot[bot]",
)


def self_hosted(runs_on: object) -> bool:
    text = json.dumps(runs_on)
    return "self-hosted" in text or "kinolune-175" in text


def has_write(perms: object) -> bool:
    if perms is None:
        return False
    if isinstance(perms, str):
        return perms == "write-all"
    if isinstance(perms, dict):
        return any(v == "write" for v in perms.values())
    return False


def events(doc: dict) -> set[str]:
    on = doc.get("on", doc.get(True))
    if isinstance(on, str):
        return {on}
    if isinstance(on, list):
        return set(on)
    if isinstance(on, dict):
        return set(on)
    return set()


def check(path: pathlib.Path) -> list[str]:
    doc = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
    errors: list[str] = []
    for name, job in (doc.get("jobs") or {}).items():
        if not isinstance(job, dict) or not self_hosted(job.get("runs-on")):
            continue
        where = f"{path}: job {name}"
        bad = events(doc) - ALLOWED_EVENTS
        if bad:
            errors.append(f"{where}: workflow triggers {sorted(bad)} are not allowed on the self-hosted runner")
        body = yaml.safe_dump(job, sort_keys=False)
        if SECRET_RE.search(body) or job.get("secrets") == "inherit":
            errors.append(f"{where}: uses secrets; jobs with secrets stay on GitHub-hosted runners")
        if "environment" in job:
            errors.append(f"{where}: has an environment; deployments stay on GitHub-hosted runners")
        perms = job.get("permissions", doc.get("permissions"))
        if has_write(perms):
            errors.append(f"{where}: grants write permissions ({perms}); self-hosted jobs get a read-only token")
        runs_on = job.get("runs-on")
        if not isinstance(runs_on, str) or any(s not in runs_on for s in REQUIRED_IN_RUNS_ON):
            errors.append(
                f"{where}: runs-on must be the guarded expression from tools/ci/self-hosted/README.md, got {runs_on!r}"
            )
    return errors


def main() -> int:
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".github/workflows")
    files = sorted([*root.glob("*.yml"), *root.glob("*.yaml")])
    errors = [e for f in files for e in check(f)]
    for e in errors:
        print(f"::error::{e}")
    print(f"check_self_hosted: {len(files)} workflows, {len(errors)} problems")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())

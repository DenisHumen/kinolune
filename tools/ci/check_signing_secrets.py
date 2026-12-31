#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Lint: release signing secrets are read only in protected jobs (BUG-047).

A signing secret (SIGNING_SECRETS below) may appear only in a job that
runs in its GitHub Environment: `release` (a required reviewer, the owner;
deployments only from release tags) or `store` (TestFlight and the App
Store, PKG-012; the same reviewer, only from main). So a workflow on another
branch, an agent or a bot cannot read the key: GitHub hands environment
secrets to a job only after the environment's rules pass.

For every workflow this fails when:

- a job references a signing secret (`secrets.NAME`, `secrets['NAME']`)
  and its `environment` is not the one of that secret;
- a job passes `secrets: inherit` to a reusable workflow (that would hand
  the signing secrets to code outside this check);
- a workflow with `on: workflow_call` references a signing secret (the
  caller, not the callee, decides the environment).

PENDING lists signing secrets that are known and still used outside the
environment; they are reported as notices, not errors, until the owner
moves them (see docs/dev/secrets.md). A secret leaves PENDING once every
use is in a `release` job; the lint then keeps it there.

Usage: check_signing_secrets.py [workflow dir]   (default .github/workflows)
"""

from __future__ import annotations

import pathlib
import re
import sys

import yaml

ENVIRONMENT = "release"
STORE = "store"
OS_RELEASE = "os-release"

# Enforced: secret -> the only environment whose jobs may read it.
SIGNING_SECRETS = {
    "MINISIGN_RELEASE_KEY": ENVIRONMENT,  # SHA256SUMS of app releases (PKG-018, ADR-0088)
    # Developer ID and notarization of the macOS app (PKG-008).
    "APPLE_DEVELOPER_ID_P12": ENVIRONMENT,
    "APPLE_DEVELOPER_ID_P12_PASSWORD": ENVIRONMENT,
    "APPLE_NOTARY_KEY": ENVIRONMENT,
    "APPLE_NOTARY_KEY_ID": ENVIRONMENT,
    "APPLE_NOTARY_ISSUER_ID": ENVIRONMENT,
    # TestFlight and the App Store (PKG-012).
    "APPLE_DISTRIBUTION_P12": STORE,
    "APPLE_DISTRIBUTION_P12_PASSWORD": STORE,
    "APP_STORE_CONNECT_KEY": STORE,
    "APP_STORE_CONNECT_KEY_ID": STORE,
    "APP_STORE_CONNECT_ISSUER_ID": STORE,
    "APPLE_PROFILE_IOS_APP": STORE,
    "APPLE_PROFILE_IOS_REMOTE_ACTIVITY": STORE,
    "APPLE_PROFILE_IOS_PUSH_TEXT": STORE,
    "APPLE_PROFILE_TVOS_APP": STORE,
    "APPLE_PROFILE_TVOS_TOPSHELF": STORE,
    # Installer images of Kinolune OS: their signature and the bucket (DIST-044).
    "OS_ISO_MINISIGN_KEY": OS_RELEASE,
    "R2_ENDPOINT": OS_RELEASE,
    "R2_ACCESS_KEY_ID": OS_RELEASE,
    "R2_SECRET_ACCESS_KEY": OS_RELEASE,
}

# Known signing secrets not gated yet (owner decision, BUG-047 PR): only
# reported. Android signing runs in the build job of every dry run; the
# package repository key signs the rpm in `assemble` and the APT/DNF
# repositories; cosign signs NAS-OS images on every push to main.
PENDING = {
    "ANDROID_KEYSTORE_BASE64",
    "ANDROID_KEYSTORE_PASSWORD",
    "ANDROID_KEY_ALIAS",
    "ANDROID_KEY_PASSWORD",
    "PA_PKG_REPO_GPG_KEY",
    "COSIGN_PRIVATE_KEY",
    "COSIGN_PASSWORD",
}

SECRET_RE = re.compile(r"""secrets\s*(?:\.\s*([A-Za-z_][A-Za-z0-9_]*)|\[\s*['"]([A-Za-z_][A-Za-z0-9_]*)['"]\s*\])""")


def secret_names(text: str) -> set[str]:
    return {a or b for a, b in SECRET_RE.findall(text)}


def environment_name(job: dict) -> str | None:
    env = job.get("environment")
    if isinstance(env, str):
        return env
    if isinstance(env, dict) and isinstance(env.get("name"), str):
        return env["name"]
    return None


def triggers(doc: dict) -> set[str]:
    on = doc.get("on", doc.get(True))
    if isinstance(on, str):
        return {on}
    if isinstance(on, (list, dict)):
        return set(on)
    return set()


def check(path: pathlib.Path) -> tuple[list[str], list[str]]:
    doc = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
    errors: list[str] = []
    notices: list[str] = []
    reusable = "workflow_call" in triggers(doc)
    for name, job in (doc.get("jobs") or {}).items():
        if not isinstance(job, dict):
            continue
        where = f"{path}: job {name}"
        if job.get("secrets") == "inherit":
            errors.append(f"{where}: `secrets: inherit` passes the signing secrets on; pass the needed secrets by name")
        used = secret_names(yaml.safe_dump(job, sort_keys=False))
        gated = environment_name(job) == ENVIRONMENT and not reusable
        for secret in sorted(used & SIGNING_SECRETS.keys()):
            environment = SIGNING_SECRETS[secret]
            if reusable:
                errors.append(f"{where}: signing secret {secret} in a reusable workflow; sign in a caller job with `environment: {environment}`")
            elif environment_name(job) != environment:
                errors.append(f"{where}: signing secret {secret} outside `environment: {environment}` (BUG-047)")
        if not gated:
            for secret in sorted(used & PENDING):
                notices.append(f"{where}: signing secret {secret} is not in `environment: {ENVIRONMENT}` yet (owner decision, docs/dev/secrets.md)")
    return errors, notices


def main() -> int:
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".github/workflows")
    files = sorted([*root.glob("*.yml"), *root.glob("*.yaml")])
    errors: list[str] = []
    notices: list[str] = []
    for f in files:
        e, n = check(f)
        errors += e
        notices += n
    for n in notices:
        print(f"::notice::{n}")
    for e in errors:
        print(f"::error::{e}")
    print(f"check_signing_secrets: {len(files)} workflows, {len(errors)} problems, {len(notices)} pending")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())

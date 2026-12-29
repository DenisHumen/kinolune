#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Security fixes of Fedora an OS image lacks for too long (BUG-390).

  security-age.py --image ghcr.io/denishumen/alpha-os:nightly [--days 14]

Asks dnf inside the image for security advisories with newer versions of its packages. Fails
when a Critical or Important one is older than --days; the others are only counted. An answer
that cannot be read is a failure too, not "no fixes". Needs the network, ENGINE (docker or podman).
"""
import argparse, datetime, json, os, subprocess, sys

SERIOUS = ("critical", "important")


def overdue(advisories, days, now):
    """{advisory: (severity, age in days, [packages])} of the serious ones older than days."""
    out = {}
    for a in advisories:
        if a["type"] != "security" or a["severity"].lower() not in SERIOUS:
            continue
        age = (now - datetime.datetime.fromtimestamp(a["buildtime"], datetime.timezone.utc)).days
        if age > days:
            out.setdefault(a["name"], (a["severity"], age, []))[2].append(a["nevra"])
    return out


def main():
    ap = argparse.ArgumentParser(description="Overdue security fixes in an OS image")
    ap.add_argument("--image", required=True)
    ap.add_argument("--days", type=int, default=14)
    a = ap.parse_args()
    r = subprocess.run([os.environ.get("ENGINE", "docker"), "run", "--rm", "--entrypoint", "dnf", a.image,
                        "-q", "--refresh", "updateinfo", "list", "--security", "--json"], capture_output=True, text=True, encoding="utf-8")
    if r.returncode:
        sys.exit(f"dnf did not answer: {r.stderr[-500:]}")
    try:
        found = json.loads(r.stdout or "[]")
        late = overdue(found, a.days, datetime.datetime.now(datetime.timezone.utc))
    except (ValueError, KeyError, TypeError) as e:
        sys.exit(f"the answer of dnf is not understood: {e!r}")
    print(f"{len({x['name'] for x in found})} security advisories have newer packages than {a.image}")
    for name, (severity, age, packages) in sorted(late.items(), key=lambda x: -x[1][1]):
        print(f"  {severity}, {age} days: {name}: {', '.join(sorted(packages)[:4])}{' …' if len(packages) > 4 else ''}")
    if late:
        sys.exit(f"{len(late)} serious fixes are older than {a.days} days: move the base image (distro/scripts/update-base.sh)")
    print(f"nothing serious older than {a.days} days")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
#
# UI-059: dumps the AT-SPI tree of an app (what Orca reads), optionally
# after a node with some text shows up, and checks that one name comes
# before another in reading order (depth first, as Orca reads). Positions
# are not used: under Wayland GTK does not answer GetExtents (it times
# out), so the expected order is given by name.
#
#   atspi_dump.py --app kinolune [--wait-for TEXT] [--before A B]...
#
# Exit 0: in order; 1: a --before check failed; 2: app or node not found.
import argparse
import sys
import time

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, GLib  # noqa: E402


def find_app(name):
    desktop = Atspi.get_desktop(0)
    for i in range(desktop.get_child_count()):
        app = desktop.get_child_at_index(i)
        if app is not None and name in (app.get_name() or ""):
            return app
    return None


def walk(node, depth=0, out=None):
    out = [] if out is None else out
    item = {
        "depth": depth,
        "role": node.get_role_name(),
        "name": (node.get_name() or "").replace("\n", " "),
    }
    out.append(item)
    for i in range(node.get_child_count()):
        child = node.get_child_at_index(i)
        if child is not None:
            walk(child, depth + 1, out)
    return out


def label(item):
    return f"{item['role']} «{item['name']}»" if item["name"] else item["role"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--app", required=True)
    ap.add_argument("--wait-for", default="")
    ap.add_argument("--timeout", type=float, default=60)
    ap.add_argument("--before", nargs=2, action="append", default=[])
    args = ap.parse_args()

    # Fail fast instead of the 25 s D-Bus default while the app starts.
    Atspi.set_timeout(3000, 6000)
    deadline = time.time() + args.timeout
    nodes = None
    while time.time() < deadline:
        try:
            app = find_app(args.app)
            # A slow first answer (the engine builds its tree) times out.
            nodes = walk(app) if app is not None else None
        except GLib.Error as e:
            print(f"retry: {e.message}", file=sys.stderr)
            app = nodes = None
        if nodes is not None:
            if not args.wait_for or any(
                args.wait_for in n["name"] for n in nodes
            ):
                break
        time.sleep(1)
    else:
        print(f"not found: app {args.app!r} / node {args.wait_for!r}")
        if nodes:
            for n in nodes:
                print("  " * n["depth"] + label(n))
        return 2

    for n in nodes:
        print("  " * n["depth"] + label(n))

    rc = 0
    names = [n["name"] for n in nodes]
    for a, b in args.before:
        ia = next((i for i, s in enumerate(names) if a in s), -1)
        ib = next((i for i, s in enumerate(names) if b in s), -1)
        ok = 0 <= ia < ib
        rc = rc or (0 if ok else 1)
        print(f"{'ok' if ok else 'FAIL'}: «{a}» ({ia}) before «{b}» ({ib})")
    roles = {}
    for n in nodes:
        roles[n["role"]] = roles.get(n["role"], 0) + 1
    print("roles:", ", ".join(f"{k} {v}" for k, v in sorted(roles.items())))
    print("result:", "in order" if rc == 0 else "out of order")
    return rc


if __name__ == "__main__":
    sys.exit(main())

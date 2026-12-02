#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
#
# UI-059: dumps the AT-SPI tree of an app (what Orca reads) and checks that
# siblings are in screen order: a child listed after a sibling must not sit
# above it. Optionally waits for a node and checks that one name comes
# before another in reading order (depth first, as Orca reads).
#
#   atspi_dump.py --app kinolune [--wait-for TEXT] [--before A B]...
#
# Exit 0: in order; 1: out of order or a --before check failed; 2: app or
# node not found.
import argparse
import sys
import time

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi  # noqa: E402


def find_app(name):
    desktop = Atspi.get_desktop(0)
    for i in range(desktop.get_child_count()):
        app = desktop.get_child_at_index(i)
        if app is not None and name in (app.get_name() or ""):
            return app
    return None


def walk(node, depth=0, out=None):
    out = [] if out is None else out
    try:
        r = node.get_extents(Atspi.CoordType.WINDOW)
        box = (r.x, r.y, r.width, r.height)
    except Exception:  # noqa: BLE001 - a node can vanish meanwhile
        box = (0, 0, 0, 0)
    item = {
        "depth": depth,
        "role": node.get_role_name(),
        "name": (node.get_name() or "").replace("\n", " "),
        "box": box,
        "children": [],
    }
    out.append(item)
    for i in range(node.get_child_count()):
        child = node.get_child_at_index(i)
        if child is not None:
            item["children"].append(len(out))
            walk(child, depth + 1, out)
    return out


def label(item):
    return f"{item['role']} «{item['name']}»" if item["name"] else item["role"]


def out_of_order(nodes):
    """Siblings listed after one that sits lower on the screen."""
    bad = []
    for parent in nodes:
        kids = [nodes[i] for i in parent["children"]]
        for prev, cur in zip(kids, kids[1:]):
            _, py, _, ph = prev["box"]
            _, cy, _, ch = cur["box"]
            # Below or level with the previous one is fine (rows); above it,
            # with no overlap, is out of screen order.
            if ph > 0 and ch > 0 and cy + ch <= py:
                bad.append((parent, prev, cur))
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--app", required=True)
    ap.add_argument("--wait-for", default="")
    ap.add_argument("--timeout", type=float, default=60)
    ap.add_argument("--before", nargs=2, action="append", default=[])
    args = ap.parse_args()

    deadline = time.time() + args.timeout
    nodes = None
    while time.time() < deadline:
        app = find_app(args.app)
        if app is not None:
            nodes = walk(app)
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
        x, y, w, h = n["box"]
        print(f"{'  ' * n['depth']}{label(n)}  [{x},{y} {w}x{h}]")

    rc = 0
    for parent, prev, cur in out_of_order(nodes):
        rc = 1
        print(
            f"OUT OF ORDER in {label(parent)}: {label(cur)} is listed after "
            f"{label(prev)} but sits above it"
        )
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

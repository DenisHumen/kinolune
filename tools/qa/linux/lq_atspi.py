#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
#
# QA-016 live runs on Linux: reads and drives the app through AT-SPI (what
# Orca sees) inside the headless sway desktop of lq.sh. Under Wayland GTK
# gives no positions, so elements are found by name and pressed through
# their AT-SPI action (Flutter maps it to a tap).
#
#   lq_atspi.py tree [TEXT]            # the tree, or only nodes containing TEXT
#   lq_atspi.py act TEXT [N]           # press the N-th node (0) named TEXT
#   lq_atspi.py wait TEXT [SECONDS]    # wait until a node named TEXT shows up
#   lq_atspi.py focus TEXT [N]         # give a text field the focus
#   lq_atspi.py set TEXT VALUE [N]     # replace the text of a field named TEXT
#
# A name matches exactly first, then as a substring (case ignored).
# Exit 0: done; 2: not found.
import sys
import time

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi  # noqa: E402

APP = "kinolune"
Atspi.set_timeout(3000, 6000)


def find_app():
    desktop = Atspi.get_desktop(0)
    for i in range(desktop.get_child_count()):
        app = desktop.get_child_at_index(i)
        if app is not None and APP in (app.get_name() or ""):
            return app
    return None


def walk(node, depth=0, out=None):
    out = [] if out is None else out
    try:
        name = (node.get_name() or "").replace("\n", " ")
        role = node.get_role_name()
        states = node.get_state_set()
    except Exception:  # noqa: BLE001 - a node can go away while we walk
        return out
    flags = []
    for st, tag in ((Atspi.StateType.CHECKED, "checked"), (Atspi.StateType.SELECTED, "selected"),
                    (Atspi.StateType.FOCUSED, "focused"), (Atspi.StateType.EXPANDED, "expanded")):
        if states.contains(st):
            flags.append(tag)
    out.append({"depth": depth, "role": role, "name": name, "node": node, "flags": flags})
    for i in range(node.get_child_count()):
        child = node.get_child_at_index(i)
        if child is not None:
            walk(child, depth + 1, out)
    return out


def nodes():
    app = find_app()
    if app is None:
        print("app not found")
        sys.exit(2)
    return walk(app)


def matches(items, text):
    low = text.lower()
    exact = [n for n in items if n["name"].lower() == low]
    return exact or [n for n in items if low in n["name"].lower()]


def label(n):
    extra = f" [{', '.join(n['flags'])}]" if n["flags"] else ""
    return f"{'  ' * n['depth']}{n['role']} «{n['name']}»{extra}" if n["name"] else f"{'  ' * n['depth']}{n['role']}{extra}"


def act(node):
    action = node.get_action_iface()
    if action is None or action.get_n_actions() == 0:
        return False
    action.do_action(0)
    return True


def main(argv):
    cmd = argv[1] if len(argv) > 1 else "tree"
    if cmd == "tree":
        items = nodes()
        want = argv[2].lower() if len(argv) > 2 else ""
        for n in items:
            if not want or want in n["name"].lower():
                print(label(n))
        return 0
    if cmd in ("act", "focus"):
        text, idx = argv[2], int(argv[3]) if len(argv) > 3 else 0
        found = matches(nodes(), text)
        if len(found) <= idx:
            print(f"not found: {text!r} ({len(found)} matches)")
            return 2
        n = found[idx]
        if cmd == "focus":
            comp = n["node"].get_component_iface()
            ok = comp is not None and comp.grab_focus()
        else:
            ok = act(n["node"])
            # A label inside a button has no action: press the nearest
            # ancestor that has one.
            parent = n["node"]
            while not ok and parent is not None:
                parent = parent.get_parent()
                ok = parent is not None and act(parent)
        print(("ok: " if ok else "no action: ") + label(n).strip())
        return 0 if ok else 2
    if cmd == "set":
        text, value, idx = argv[2], argv[3], int(argv[4]) if len(argv) > 4 else 0
        found = [n for n in matches(nodes(), text) if n["role"] in ("text", "entry", "password text")]
        if len(found) <= idx:
            print(f"not found: field {text!r}")
            return 2
        editable = found[idx]["node"].get_editable_text_iface()
        ok = editable is not None and editable.set_text_contents(value)
        print(("ok: " if ok else "not editable: ") + label(found[idx]).strip())
        return 0 if ok else 2
    if cmd == "wait":
        text, limit = argv[2], float(argv[3]) if len(argv) > 3 else 30
        end = time.time() + limit
        while time.time() < end:
            app = find_app()
            if app is not None and matches(walk(app), text):
                print(f"ok: {text!r}")
                return 0
            time.sleep(0.5)
        print(f"not found: {text!r}")
        return 2
    print(__doc__)
    return 64


if __name__ == "__main__":
    sys.exit(main(sys.argv))

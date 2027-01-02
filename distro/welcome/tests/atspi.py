# SPDX-License-Identifier: MPL-2.0
"""Prints what a screen reader sees of kinolune-welcome and looks for the names given.
"FOCUS name" has to have the focus: this is what the reader says aloud."""

import sys

import pyatspi


def walk(node, depth=0):
    yield depth, node
    for child in node:
        if child is not None:
            yield from walk(child, depth + 1)


names = []
for app in pyatspi.Registry.getDesktop(0):
    for depth, node in walk(app):
        focused = node.getState().contains(pyatspi.STATE_FOCUSED)
        names.append(node.name)
        if focused:
            names.append(f"FOCUS {node.name}")
        if node.name:
            print("  " * depth, node.getRoleName(), repr(node.name), "FOCUS" if focused else "")
missing = [name for name in sys.argv[1:] if name not in names]
if missing:
    sys.exit(f"the screen reader does not get: {missing}")

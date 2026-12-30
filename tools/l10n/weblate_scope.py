#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""What a pull request of the Hosted Weblate bot may change (COMM-006).

dco.yml accepts the fixed title of the bot, so its pull requests are limited
in return: only translated app strings, never the English template, the
generated pseudo-locale, code or workflows. A new Weblate component (user
docs, tvOS strings) adds its paths here and in docs/dev/translations.md.

Usage: git diff --name-only BASE...HEAD | python3 -I tools/l10n/weblate_scope.py
Exit 1 when a file is out of scope or the list is empty.
"""

from __future__ import annotations

import re
import sys

_ARB = re.compile(r"clients/flutter/app/lib/l10n/app_([A-Za-z]{2,3}(?:_[A-Za-z0-9]+)*)\.arb")
_OURS = {"en", "en_XA"}


def refusal(path: str) -> str | None:
    """Why the bot may not change `path`, or None when it may."""
    m = _ARB.fullmatch(path)
    if not m:
        return "not a translation file"
    if m.group(1) in _OURS:
        return "the template and the pseudo-locale are not translated in Weblate"
    return None


def main() -> int:
    paths = [line.rstrip("\r\n") for line in sys.stdin if line.strip()]
    if not paths:
        print("::error::No changed files on stdin")
        return 1
    bad = 0
    for path in paths:
        why = refusal(path)
        if why:
            bad += 1
            print(f"::error::{path}: {why}")
        else:
            print(f"ok: {path}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

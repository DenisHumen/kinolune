#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Check translated ARB files against the English template (COMM-006).

Community translations arrive as pull requests from Hosted Weblate
(docs/dev/translations.md). This script is the fast, Flutter-free gate for
them and for anyone who edits app_<locale>.arb by hand:

errors (exit 1)
  - invalid JSON or a duplicated key;
  - `@@locale` does not match the file name (app_pt_BR.arb -> pt_BR);
  - a key the template does not have, or `@key` metadata without its key;
  - a message that is not a string, or is empty;
  - an ICU syntax error (unbalanced braces, a broken plural/select);
  - arguments differ from the template ({name}, plural/select kind);
  - a plural without `other`, without the CLDR forms of the language
    (ru/uk/be/pl: one, few, many; cs/sk: one, few; en, de, …: one), or with
    both `=1` and `one` (gen-l10n silently keeps one of them, QA-009);
  - a select without `other`;
  - a straight apostrophe inside a Ukrainian word (з'єднати): the app writes
    it as ’ everywhere (BUG-620);
  - a key missing in a locale listed in --require-complete (ru and uk by
    default: the languages the project ships and keeps complete).

warnings
  - untranslated keys in other locales (Flutter falls back to English);
    the coverage of each locale is printed.

The pseudo-locale app_en_XA.arb is generated (tool/pseudo_l10n.dart) and
skipped. Key order is checked by tools/dev/sort-shared-files.

Usage:
  python3 -I tools/l10n/check_arb.py                  # all locales
  python3 -I tools/l10n/check_arb.py --locale de      # one locale
  python3 -I tools/l10n/check_arb.py --require-complete ru uk de

Standard library only (Python >= 3.10).
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ARB_DIR = ROOT / "clients/flutter/app/lib/l10n"
TEMPLATE_LOCALE = "en"
PSEUDO_LOCALES = {"en_XA"}
DEFAULT_COMPLETE = ("ru", "uk")

# CLDR cardinal plural categories (besides `other`) that a translation must
# spell out. Languages missing here only need `other`; add a row when a
# community language arrives (https://cldr.unicode.org, "Language Plural
# Rules"). Decimal-only categories (e.g. `many` in Czech) are left out:
# counts in the app are integers.
PLURAL_FORMS: dict[str, tuple[str, ...]] = {
    "be": ("one", "few", "many"),
    "cs": ("one", "few"),
    "da": ("one",),
    "de": ("one",),
    "el": ("one",),
    "en": ("one",),
    "es": ("one",),
    "et": ("one",),
    "fi": ("one",),
    "fr": ("one",),
    "hu": ("one",),
    "it": ("one",),
    "ja": (),
    "ka": ("one",),
    "kk": ("one",),
    "ko": (),
    "lt": ("one", "few"),
    "lv": ("zero", "one"),
    "nb": ("one",),
    "nl": ("one",),
    "pl": ("one", "few", "many"),
    "pt": ("one",),
    "ro": ("one", "few"),
    "ru": ("one", "few", "many"),
    "sk": ("one", "few"),
    "sv": ("one",),
    "tr": ("one",),
    "uk": ("one", "few", "many"),
    "zh": (),
}

_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
_FILE = re.compile(r"^app_([A-Za-z]{2,3}(?:_[A-Za-z0-9]+)*)\.arb$")
_CHOICE = {"plural", "select", "selectordinal"}


# з'єднати with the straight sign; the typographic one is right.
_STRAIGHT = re.compile(r"[^\W\d_]'[^\W\d_]")


class IcuError(ValueError):
    pass


@dataclass
class Arg:
    kind: str  # "" for {name}, else plural/select/number/date/…
    selectors: list[str] = field(default_factory=list)


def parse_icu(message: str) -> dict[str, Arg]:
    """Arguments of an ICU message as gen-l10n reads it (no quoting).

    Raises IcuError on unbalanced braces or a malformed argument.
    """
    args: dict[str, Arg] = {}
    pos = _parse_text(message, 0, args, nested=False)
    if pos != len(message):  # pragma: no cover - _parse_text consumes all
        raise IcuError(f"unexpected '}}' at {pos}")
    return args


def _parse_text(s: str, i: int, args: dict[str, Arg], nested: bool) -> int:
    """Literal text with {arguments} until the end (or the closing `}`)."""
    while i < len(s):
        c = s[i]
        if c == "{":
            i = _parse_arg(s, i + 1, args)
        elif c == "}":
            if nested:
                return i
            raise IcuError(f"unmatched '}}' at {i}")
        else:
            i += 1
    if nested:
        raise IcuError("unclosed '{' in a plural/select branch")
    return i


def _skip_ws(s: str, i: int) -> int:
    while i < len(s) and s[i].isspace():
        i += 1
    return i


def _parse_arg(s: str, i: int, args: dict[str, Arg]) -> int:
    i = _skip_ws(s, i)
    m = _NAME.match(s, i)
    if not m:
        raise IcuError(f"argument name expected at {i}")
    name = m.group(0)
    i = _skip_ws(s, m.end())
    if i >= len(s):
        raise IcuError(f"unclosed '{{{name}'")
    if s[i] == "}":
        _add(args, name, Arg(""))
        return i + 1
    if s[i] != ",":
        raise IcuError(f"',' or '}}' expected after '{{{name}' at {i}")
    i = _skip_ws(s, i + 1)
    m = re.compile(r"[a-z]+").match(s, i)
    if not m:
        raise IcuError(f"argument type expected after '{{{name},' at {i}")
    kind = m.group(0)
    i = _skip_ws(s, m.end())
    if i < len(s) and s[i] == "}":
        _add(args, name, Arg(kind))
        return i + 1
    if i >= len(s) or s[i] != ",":
        raise IcuError(f"',' expected after '{{{name}, {kind}' at {i}")
    i += 1
    if kind not in _CHOICE:
        # {n, number, compact} and the like: skip the style.
        end = s.find("}", i)
        if end < 0:
            raise IcuError(f"unclosed '{{{name}, {kind}'")
        _add(args, name, Arg(kind))
        return end + 1
    selectors: list[str] = []
    while True:
        i = _skip_ws(s, i)
        if i >= len(s):
            raise IcuError(f"unclosed '{{{name}, {kind}'")
        if s[i] == "}":
            break
        m = re.compile(r"[^\s{}]+").match(s, i)
        if not m:
            raise IcuError(f"selector expected in '{{{name}, {kind}' at {i}")
        sel = m.group(0)
        i = _skip_ws(s, m.end())
        if sel.startswith("offset:"):
            continue
        if i >= len(s) or s[i] != "{":
            raise IcuError(f"'{{' expected after selector '{sel}' of '{name}'")
        if sel in selectors:
            raise IcuError(f"selector '{sel}' repeated in '{name}'")
        selectors.append(sel)
        i = _parse_text(s, i + 1, args, nested=True) + 1
    if not selectors:
        raise IcuError(f"'{{{name}, {kind}' has no branches")
    _add(args, name, Arg(kind, selectors))
    return i + 1


def _add(args: dict[str, Arg], name: str, arg: Arg) -> None:
    old = args.get(name)
    # {count} inside a plural branch of {count, plural, …}: keep the plural.
    if old is None or (old.kind == "" and arg.kind):
        args[name] = arg
    elif old.kind and arg.kind and old.kind != arg.kind:
        raise IcuError(f"'{name}' used as {old.kind} and {arg.kind}")


@dataclass
class Report:
    errors: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    coverage: dict[str, tuple[int, int]] = field(default_factory=dict)


def _load(path: Path) -> dict[str, object]:
    def no_dupes(pairs: list[tuple[str, object]]) -> dict[str, object]:
        out: dict[str, object] = {}
        for k, v in pairs:
            if k in out:
                raise ValueError(f"duplicate key {k!r}")
            out[k] = v
        return out

    data = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=no_dupes)
    if not isinstance(data, dict):
        raise ValueError("top level is not a JSON object")
    return data


def _messages(arb: dict[str, object]) -> dict[str, object]:
    return {k: v for k, v in arb.items() if not k.startswith("@")}


def _plural_forms(locale: str) -> tuple[str, ...]:
    return PLURAL_FORMS.get(locale.split("_")[0].lower(), ())


def check_locale(
    locale: str,
    arb: dict[str, object],
    template: dict[str, object],
    template_args: dict[str, dict[str, Arg]],
    require_complete: bool,
    report: Report,
) -> None:
    name = f"app_{locale}.arb"

    def err(key: str, msg: str) -> None:
        report.errors.append(f"{name}: {key}: {msg}" if key else f"{name}: {msg}")

    if arb.get("@@locale") != locale:
        err("@@locale", f"is {arb.get('@@locale')!r}, the file name says {locale!r}")
    tmessages = _messages(template)
    messages = _messages(arb)
    for k in arb:
        if k.startswith("@") and not k.startswith("@@") and k[1:] not in messages:
            err(k, "metadata without its message")
    for key in sorted(set(messages) - set(tmessages)):
        err(key, "not in app_en.arb (renamed or removed upstream?)")
    missing = sorted(set(tmessages) - set(messages))
    report.coverage[locale] = (len(tmessages) - len(missing), len(tmessages))
    if missing:
        sample = ", ".join(missing[:5]) + (" …" if len(missing) > 5 else "")
        line = f"{name}: {len(missing)} untranslated key(s): {sample}"
        (report.errors if require_complete else report.warnings).append(line)

    forms = _plural_forms(locale)
    for key in sorted(set(messages) & set(tmessages)):
        value = messages[key]
        if not isinstance(value, str):
            err(key, "message is not a string")
            continue
        if not value.strip():
            err(key, "empty translation (leave it untranslated instead)")
            continue
        if locale == "uk" and (found := _STRAIGHT.search(value)):
            err(key, f"write ’ in '{found.group()}'")
        try:
            args = parse_icu(value)
        except IcuError as e:
            err(key, f"ICU syntax: {e}")
            continue
        targs = template_args.get(key, {})
        if set(args) != set(targs):
            err(
                key,
                "arguments differ from app_en.arb: "
                f"{_fmt(sorted(args))} vs {_fmt(sorted(targs))}",
            )
            continue
        for arg_name, arg in args.items():
            tkind = targs[arg_name].kind
            if arg.kind != tkind:
                err(key, f"'{arg_name}' is {arg.kind or 'plain'} here, {tkind or 'plain'} in app_en.arb")
                continue
            if arg.kind in ("plural", "selectordinal", "select") and "other" not in arg.selectors:
                err(key, f"'{arg_name}' has no 'other' branch")
            if arg.kind == "plural":
                lack = [f for f in forms if f not in arg.selectors]
                if lack:
                    err(key, f"plural '{arg_name}' lacks {', '.join(lack)} for '{locale}'")
                if "=1" in arg.selectors and "one" in arg.selectors:
                    err(key, f"plural '{arg_name}' has both =1 and one (one wins silently)")


def _fmt(names: list[str]) -> str:
    return "{" + ", ".join(names) + "}" if names else "none"


def run(arb_dir: Path, locales: list[str] | None, complete: set[str]) -> Report:
    report = Report()
    tpath = arb_dir / f"app_{TEMPLATE_LOCALE}.arb"
    try:
        template = _load(tpath)
    except (OSError, ValueError) as e:
        report.errors.append(f"{tpath.name}: {e}")
        return report
    template_args: dict[str, dict[str, Arg]] = {}
    for key, value in _messages(template).items():
        if not isinstance(value, str):
            report.errors.append(f"{tpath.name}: {key}: message is not a string")
            continue
        try:
            template_args[key] = parse_icu(value)
        except IcuError as e:
            report.errors.append(f"{tpath.name}: {key}: ICU syntax: {e}")

    found: dict[str, Path] = {}
    for path in sorted(arb_dir.glob("app_*.arb")):
        m = _FILE.match(path.name)
        if not m:
            report.errors.append(f"{path.name}: name must be app_<locale>.arb (e.g. app_pt_BR.arb)")
            continue
        found[m.group(1)] = path
    wanted = locales if locales else sorted(found)
    for locale in wanted:
        if locale == TEMPLATE_LOCALE or locale in PSEUDO_LOCALES:
            continue
        path = found.get(locale)
        if path is None:
            report.errors.append(f"app_{locale}.arb: no such file in {arb_dir}")
            continue
        try:
            arb = _load(path)
        except (OSError, ValueError) as e:
            report.errors.append(f"{path.name}: {e}")
            continue
        check_locale(locale, arb, template, template_args, locale in complete, report)
    for locale in sorted(complete - set(found)):
        report.errors.append(f"app_{locale}.arb: required locale is missing")
    return report


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--dir", type=Path, default=ARB_DIR, help="ARB directory")
    ap.add_argument("--locale", nargs="+", help="check only these locales")
    ap.add_argument(
        "--require-complete",
        nargs="*",
        default=list(DEFAULT_COMPLETE),
        metavar="LOCALE",
        help="locales that must translate every key (default: ru uk)",
    )
    ap.add_argument("-q", "--quiet", action="store_true", help="errors only")
    a = ap.parse_args(argv)
    report = run(a.dir, a.locale, set(a.require_complete))
    if not a.quiet:
        for w in report.warnings:
            print(f"warning: {w}")
        for locale, (done, total) in sorted(report.coverage.items()):
            pct = 100.0 * done / total if total else 100.0
            print(f"app_{locale}.arb: {done}/{total} translated ({pct:.1f} %)")
    for e in report.errors:
        print(f"error: {e}", file=sys.stderr)
    if report.errors:
        print(f"{len(report.errors)} error(s); see docs/dev/translations.md", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

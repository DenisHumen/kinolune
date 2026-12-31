# SPDX-License-Identifier: MPL-2.0
"""Tests for check_arb.py and weblate_scope.py: python3 -I tools/l10n/test_check_arb.py"""

from __future__ import annotations

import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True  # no __pycache__ next to the tools (REUSE)
HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("check_arb", HERE / "check_arb.py")
ca = importlib.util.module_from_spec(_spec)
sys.modules["check_arb"] = ca  # dataclasses look the module up
_spec.loader.exec_module(ca)
_spec = importlib.util.spec_from_file_location("weblate_scope", HERE / "weblate_scope.py")
ws = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ws)

EN = {
    "@@locale": "en",
    "filesCount": "{count, plural, =0{No files} one{1 file} other{{count} files}}",
    "@filesCount": {"placeholders": {"count": {"type": "int"}}},
    "greeting": "Hello, {name}!",
    "@greeting": {"placeholders": {"name": {}}},
    "plain": "Library",
    "role": "{who, select, admin{Admin} other{User}}",
}

RU = {
    "@@locale": "ru",
    "filesCount": "{count, plural, =0{Нет файлов} one{{count} файл} few{{count} файла} many{{count} файлов} other{{count} файла}}",
    "greeting": "Привет, {name}!",
    "plain": "Медиатека",
    "role": "{who, select, admin{Админ} other{Пользователь}}",
}


class ParseIcu(unittest.TestCase):
    def test_simple_and_plural(self) -> None:
        args = ca.parse_icu(EN["filesCount"])
        self.assertEqual(set(args), {"count"})
        self.assertEqual(args["count"].kind, "plural")
        self.assertEqual(args["count"].selectors, ["=0", "one", "other"])
        self.assertEqual(ca.parse_icu("Hi {a} and {b}").keys(), {"a", "b"})
        self.assertEqual(ca.parse_icu("No args").keys(), set())

    def test_cyrillic_branch_text_is_not_an_argument(self) -> None:
        # A naive /\{(\w+)[,}]/ sees "файла" in few{файла} as an argument.
        args = ca.parse_icu("{n, plural, one{файл} few{файла} other{файлов}}")
        self.assertEqual(set(args), {"n"})

    def test_typed_argument(self) -> None:
        self.assertEqual(ca.parse_icu("{size, number, compact} MB")["size"].kind, "number")

    def test_errors(self) -> None:
        for bad in (
            "Hello {name",
            "Hello name}",
            "{1abc}",
            "{n, plural, one{x}",
            "{n, plural, one x}",
            "{n, plural, one{a} one{b} other{c}}",
            "{n, plural, }",
        ):
            with self.subTest(bad=bad), self.assertRaises(ca.IcuError):
                ca.parse_icu(bad)


class CheckFiles(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self._tmp.name)
        self.write("en", EN)
        self.write("ru", RU)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def write(self, locale: str, data: dict | str) -> None:
        text = data if isinstance(data, str) else json.dumps(data, ensure_ascii=False, indent=2)
        (self.dir / f"app_{locale}.arb").write_text(text + "\n", encoding="utf-8")

    def run_check(self, complete: tuple[str, ...] = ("ru",)) -> ca.Report:
        return ca.run(self.dir, None, set(complete))

    def errors_for(self, locale: str, data: dict | str, complete: tuple[str, ...] = ()) -> list[str]:
        self.write(locale, data)
        return self.run_check(complete).errors

    def test_clean(self) -> None:
        report = self.run_check()
        self.assertEqual(report.errors, [])
        self.assertEqual(report.coverage["ru"], (4, 4))

    def test_pseudo_locale_is_skipped(self) -> None:
        self.write("en_XA", "not json at all")
        self.assertEqual(self.run_check().errors, [])

    def test_partial_locale_warns_unless_required(self) -> None:
        de = {"@@locale": "de", "plain": "Mediathek"}
        self.assertEqual(self.errors_for("de", de), [])
        report = self.run_check()
        self.assertEqual(report.coverage["de"], (1, 4))
        self.assertTrue(any("untranslated" in w for w in report.warnings))
        self.assertTrue(self.errors_for("de", de, complete=("ru", "de")))

    def test_missing_key_in_required_locale(self) -> None:
        ru = dict(RU)
        del ru["plain"]
        self.assertTrue(any("untranslated" in e for e in self.errors_for("ru", ru, ("ru",))))

    def test_required_locale_file_missing(self) -> None:
        self.assertTrue(any("required locale is missing" in e for e in self.run_check(("ru", "uk")).errors))

    def assert_error(self, data: dict | str, needle: str, locale: str = "ru") -> None:
        errors = self.errors_for(locale, data)
        self.assertTrue(any(needle in e for e in errors), f"{needle!r} not in {errors}")

    def test_extra_key(self) -> None:
        self.assert_error({**RU, "removedUpstream": "x"}, "not in app_en.arb")

    def test_orphan_metadata(self) -> None:
        self.assert_error({**RU, "@ghost": {}}, "metadata without its message")

    def test_wrong_locale_tag(self) -> None:
        self.assert_error({**RU, "@@locale": "uk"}, "@@locale")

    def test_duplicate_key(self) -> None:
        text = json.dumps(RU, ensure_ascii=False, indent=2)[:-2] + ',\n  "plain": "Снова"\n}'
        self.assert_error(text, "duplicate key")

    def test_invalid_json(self) -> None:
        self.assert_error('{"@@locale": "ru",}', "app_ru.arb")

    def test_empty_translation(self) -> None:
        self.assert_error({**RU, "plain": "  "}, "empty translation")

    def test_straight_apostrophe_in_ukrainian(self) -> None:
        uk = {**RU, "@@locale": "uk"}
        self.assertEqual(self.errors_for("uk", {**uk, "plain": "Під’єднати"}), [])
        self.assertTrue(any("write ’" in e for e in self.errors_for("uk", {**uk, "plain": "Під'єднати"})))

    def test_not_a_string(self) -> None:
        self.assert_error({**RU, "plain": 3}, "not a string")

    def test_renamed_placeholder(self) -> None:
        self.assert_error({**RU, "greeting": "Привет, {имя}!"}, "ICU syntax")
        self.assert_error({**RU, "greeting": "Привет, {user}!"}, "arguments differ")

    def test_dropped_placeholder(self) -> None:
        self.assert_error({**RU, "greeting": "Привет!"}, "arguments differ")

    def test_broken_braces(self) -> None:
        self.assert_error({**RU, "greeting": "Привет, {name!"}, "ICU syntax")

    def test_plural_turned_plain(self) -> None:
        self.assert_error({**RU, "filesCount": "{count} файлов"}, "plain here, plural")

    def test_russian_plural_forms(self) -> None:
        self.assert_error(
            {**RU, "filesCount": "{count, plural, one{{count} файл} other{{count} файлов}}"},
            "lacks few, many",
        )

    def test_plural_needs_other(self) -> None:
        de = {"@@locale": "de", "filesCount": "{count, plural, one{1 Datei}}"}
        self.assert_error(de, "no 'other'", locale="de")

    def test_select_needs_other(self) -> None:
        self.assert_error({**RU, "role": "{who, select, admin{Админ}}"}, "no 'other'")

    def test_eq1_and_one(self) -> None:
        de = {
            "@@locale": "de",
            "filesCount": "{count, plural, =1{Eine Datei} one{1 Datei} other{{count} Dateien}}",
        }
        self.assert_error(de, "both =1 and one", locale="de")

    def test_unknown_language_needs_only_other(self) -> None:
        xx = {"@@locale": "eo", "filesCount": "{count, plural, other{{count} dosieroj}}"}
        self.assertEqual(self.errors_for("eo", xx), [])

    def test_bad_file_name(self) -> None:
        (self.dir / "app_.arb").write_text("{}", encoding="utf-8")
        self.assertTrue(any("name must be" in e for e in self.run_check().errors))


class WeblateScope(unittest.TestCase):
    L10N = "clients/flutter/app/lib/l10n/"

    def test_translations_are_allowed(self) -> None:
        for name in ("app_de.arb", "app_ru.arb", "app_pt_BR.arb", "app_zh_Hant_TW.arb"):
            self.assertIsNone(ws.refusal(self.L10N + name), name)

    def test_everything_else_is_refused(self) -> None:
        for path in (
            self.L10N + "app_en.arb",
            self.L10N + "app_en_XA.arb",
            self.L10N + "l10n.dart",
            self.L10N + "app_de.arb.dart",
            self.L10N + "sub/app_de.arb",
            "app_de.arb",
            "x/" + self.L10N + "app_de.arb",
            ".github/workflows/dco.yml",
        ):
            self.assertIsNotNone(ws.refusal(path), path)


class RepositoryFiles(unittest.TestCase):
    def test_repository_arb_files_pass(self) -> None:
        if not (ca.ARB_DIR / "app_en.arb").exists():
            self.skipTest("no ARB files in this checkout")
        report = ca.run(ca.ARB_DIR, None, set(ca.DEFAULT_COMPLETE))
        self.assertEqual(report.errors, [])


if __name__ == "__main__":
    unittest.main()

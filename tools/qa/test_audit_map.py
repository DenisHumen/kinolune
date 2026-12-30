# SPDX-License-Identifier: MPL-2.0
import unittest

import audit_map as m

HEAD = "| Путь | Назначение | Качество | Улучшено | Безопасность | Уязвимости | Живые тесты |\n"


def table(*rows: str) -> list[m.Row]:
    out, errors = m.parse(HEAD + "\n".join(rows))
    assert not errors, errors
    return out


class AuditMap(unittest.TestCase):
    def test_the_most_exact_row_wins(self):
        rows = table(
            "| `core/a/` | A | — | — | — | — | — |",
            "| `core/a/tests/` | Tests | — | — | · | · | · |",
            "| `core/a/*.toml` | Settings | — | — | — | — | · |",
        )
        owner = m.assign(["core/a/x.rs", "core/a/tests/deep/t.rs", "core/a/C.toml", "core/a/src/d.toml"], rows)
        self.assertEqual(
            [r.path for r in owner.values()], ["core/a/", "core/a/tests/", "core/a/*.toml", "core/a/"]
        )

    def test_a_new_directory_needs_a_row(self):
        rows = table("| `core/a/` | A | — | — | — | — | — |", "| `core/*` | Root | — | — | — | — | — |")
        self.assertEqual(m.check(["core/a/x.rs", "core/justfile"], rows), [])
        self.assertEqual(m.check(["core/a/x.rs", "core/justfile", "core/b/x.rs"], rows), ["no row for core/b/x.rs"])

    def test_a_row_without_files_is_an_error(self):
        rows = table("| `core/a/` | A | — | — | — | — | — |", "| `core/gone/` | Gone | — | — | — | — | — |")
        self.assertEqual(m.check(["core/a/x.rs"], rows), ["line 3: core/gone/ matches no file of its own"])

    def test_marks_are_commits(self):
        _, errors = m.parse(HEAD + "| `a/` | A | `1384e04d4` | да | · | — | — |")
        self.assertEqual(len(errors), 1)
        self.assertIn("Улучшено", errors[0])

    def test_broken_and_double_rows(self):
        _, errors = m.parse("| `a/` | A | — |\n| `b/` | B | — | — | — | — | — |\n| `b/` | B | — | — | — | — | — |")
        self.assertEqual(len(errors), 2)


if __name__ == "__main__":
    unittest.main()

<!-- SPDX-License-Identifier: MPL-2.0 -->
# BUG-089 — тесты сервера на macOS

- Система: macOS
- Сборка: main, 2026-12-23
- Задача: BUG-089 (`docs/tasks/`)
- Кто проверяет: Claude (Mac M1), 2026-12-23

## Шаги
- [x] 1. `cargo test -p pa-server --test libraries --test family_admin --test transcode` на macOS.

## Ожидается
Тесты проходят или записана причина падения (вывод теста в «Результат»).

## Результат
2026-12-23, macOS: все прошли — 3 + 4 + 6 тестов, 0 упавших, 2 пропущены (`ignored`).

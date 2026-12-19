<!-- SPDX-License-Identifier: MPL-2.0 -->
# LIB-030 — база медиатеки на Android пишет через WAL и переживает выключение

- Система: Android 14 (эмулятор x86_64 на сервере сборки, образ `system-images;android-34;default;x86_64`)
- Сборка: ветка `feat/LIB-030-tv-server` от 2026-12-19 (пример `pa_core`, `libpa_frb` собран с этой ветки)
- Задача: [LIB-030](../../tasks/LIB/LIB-030.md), часть (1)
- Кто проверяет: сервер сборки, 2026-12-19

## Шаги
- [x] 1. Запустить `clients/flutter/packages/pa_core/example/integration_test/db_durability_test.dart` на эмуляторе: `flutter test integration_test/db_durability_test.dart -d emulator-5584`.
- [x] 2. Убедиться, что база открыта в режиме WAL, `synchronous = NORMAL` вне надёжных записей, автоматический перенос журнала включён.
- [x] 3. Убедиться, что перенос журнала в файл базы (`checkpoint`) работает и очищает журнал.
- [x] 4. Убедиться, что перенос журнала идёт с `checkpoint_fullfsync` (решение 2026-12-19; на Android SQLite настройку принимает, но вызывает обычный `fsync`).

## Ожидается
Тест проходит, в выводе видна версия SQLite и значения настроек.

## Результат
Пройдено 2026-12-19: `LIB-030 android: sqlite 3.54.1, fullfsync false, checkpoint_fullfsync true`, `All tests passed!`. Первый прогон до включения `checkpoint_fullfsync` тоже прошёл (`checkpoint_fullfsync false`).

## Не проверено
- Настоящее устройство Android и выдёргивание питания: ждём сборки в сторах (решение владельца 2026-12-19).
- «Процесс убит во время записи» × 100 на Android: тест `kill_while_writing.rs` идёт в CI на Linux, macOS и Windows, на эмуляторе не запускался.
- iOS: нужен симулятор или устройство, отдельная проверка.

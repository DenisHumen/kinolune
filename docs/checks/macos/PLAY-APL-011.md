<!-- SPDX-License-Identifier: MPL-2.0 -->
# PLAY-APL-011 — Выбор движка и статистика на Mac

- Система: macOS 13 и новее, один экран; потом с внешним экраном
- Сборка: main не старше PR с PLAY-APL-011
- Задача: PLAY-APL-011
- Кто проверяет: —

## Шаги
- [ ] 1. Тесты `AlphaPlayerKit` на Mac проходят, среди них `PlaybackStatsTests` и случай `stats` у трёх движков.
- [ ] 2. Пример `pa_player_apple`, без `ownEngine` и с `ownEngine: true` в `example/lib/main.dart` (не коммитить): MKV играет, в журнале `pa_player_apple: engine` причина `notProbed`, потом `ownEngine`.
- [ ] 3. Приложение Kinolune после PLAY-APL-014, статистика на одном экране: размер и частота экрана верные; с двумя экранами этих полей нет.

## Ожидается
Всё из шагов работает. Если нет — новая задача `BUG`.

## Результат
Частично, ночь на 2026-12-24, Mac, общая сборка с другими ветками Apple: `PlaybackStatsTests` и `testStats` у трёх движков прошли. Весь набор за один прогон зелёным не был: 7 ошибок в `SubtitleGoldenTests` и `EmbeddedPlayerTests`, оба класса прошли повторно в тот же вечер. Шаги 2 и 3 не проверены.

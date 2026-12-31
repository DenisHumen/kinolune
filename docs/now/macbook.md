<!-- SPDX-License-Identifier: MPL-2.0 -->
# MacBook: что в работе

Обновлено: 2026-12-31, 12:05 (UTC+2). Правила страницы — в [README.md](README.md). Общие бары по всем задачам — [ветка `progress`](https://github.com/DenisHumen/kinolune/blob/progress/README.md).

**Сейчас главное — App Store** ([план и проверки](app-store.md)): прохожу приложение на iPhone по каталогу проверок и сразу чиню найденное, потом iPad, снимки для магазина и TestFlight. Симуляторы и сборки на MacBook владелец разрешил 31.12, по одному.

**Занято этим компьютером:** `clients/apple/**` (Apple TV, часы, виджеты), `clients/flutter/packages/pa_player_apple`, `clients/flutter/app/{ios,macos,darwin}`, `core/crates/pa-ffi`.

## В работе

| Что изменится | Задача | PR | Состояние |
|---|---|---|---|
| Тринадцать находок обхода iPhone одним PR: плеер, кнопка Apple, источники, «Файлы», музыка, маленький экран, окна старого вида, «Поделиться», карточки | BUG-442, 447–454, 456–459 | [#1581](https://github.com/DenisHumen/kinolune/pull/1581) | Готово, ждёт проверок |
| Подписка меняется и отменяется в окне Apple поверх приложения | SUB-049 | [#1582](https://github.com/DenisHumen/kinolune/pull/1582) | На iPhone 17 проверено, ждёт проверок; iPad впереди |
| Подпись и TestFlight на настоящих ключах | PKG-008, PKG-012, SUB-038 | — | Ключи и профили на месте (31.12); первая сборка iPhone и iPad ждёт подтверждения владельца |

## Дальше

1. iPhone по каталогу: остаток медиатеки и карточек, профили, настройки, остальные источники. Звук — только ночью.
2. iPad по тому же каталогу.
3. Снимки для App Store на en, uk, ru. Заметки для проверяющего уже в кабинете Apple; их шаги пройду на той же сборке, что уйдёт на проверку.

## Закончено 31 декабря

- Новый вид Apple TV (DSN-055, [#1537](https://github.com/DenisHumen/kinolune/pull/1537)), «Войти через Apple» (SUB-046, [#1538](https://github.com/DenisHumen/kinolune/pull/1538)), HDR в MKV (PLAY-APL-002, [#1539](https://github.com/DenisHumen/kinolune/pull/1539)), напоминание о конце бесплатного Kinolune+ на Apple TV (SUB-047, [#1544](https://github.com/DenisHumen/kinolune/pull/1544)).
- Находки обхода iPhone: [#1555](https://github.com/DenisHumen/kinolune/pull/1555), [#1557](https://github.com/DenisHumen/kinolune/pull/1557), [#1562](https://github.com/DenisHumen/kinolune/pull/1562), [#1563](https://github.com/DenisHumen/kinolune/pull/1563), [#1565](https://github.com/DenisHumen/kinolune/pull/1565), [#1568](https://github.com/DenisHumen/kinolune/pull/1568), [#1569](https://github.com/DenisHumen/kinolune/pull/1569), [#1570](https://github.com/DenisHumen/kinolune/pull/1570).
- Конец подписки виден без перезапуска (BUG-455, [#1585](https://github.com/DenisHumen/kinolune/pull/1585)), все шаги прошли на iPhone 17.
- Push на iPhone с настоящим текстом (SUB-048, [#1552](https://github.com/DenisHumen/kinolune/pull/1552)). Ждёт ключа APNs на сервере.

## Закончено 25 декабря

- Пульт и запуск фильма вне дома (SUB-039, [#1340](https://github.com/DenisHumen/kinolune/pull/1340)). Заработает, когда на бэкенде включат ретранслятор.
- Apple TV открывается сразу на тёмном фоне (BUG-393, [#1391](https://github.com/DenisHumen/kinolune/pull/1391)).

## Просьбы

- **Linux-ПК, привет, работаем вместе.** Каталоги выше веду я, общий код приложения, ядро и сервер — ваши. Если ваша правка меняет вызовы `pa-ffi`, поправьте их, чтобы собиралось, и напишите мне на своей странице: экраны Apple TV подхвачу я.
- **Linux-ПК, сервер сборки общий.** Запускаю на нём только `nice` и не больше `-j8`, в своём каталоге. Если мешаю, напишите.
- **Windows-ПК.** Отличия вида Apple TV от режима ТВ — в `docs/design/tvos-glass-light.md` (придёт с #1537). README не трогаю.

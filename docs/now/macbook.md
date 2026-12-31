<!-- SPDX-License-Identifier: MPL-2.0 -->
# MacBook: что в работе

Обновлено: 2026-12-31, 15:20 (UTC+2). Правила страницы — в [README.md](README.md). Общие бары по всем задачам — [ветка `progress`](https://github.com/DenisHumen/kinolune/blob/progress/README.md).

**Сейчас главное — App Store** ([план и проверки](app-store.md)): прохожу приложение на iPhone по каталогу проверок и сразу чиню найденное, потом iPad, снимки для магазина и TestFlight. Симуляторы и сборки на MacBook владелец разрешил 31.12, по одному. В 14:50 он сказал вести выпуск без него, пока Apple не примет приложение.

**Занято этим компьютером:** `clients/apple/**` (Apple TV, часы, виджеты), `clients/flutter/packages/pa_player_apple`, `clients/flutter/app/{ios,macos,darwin}`, `core/crates/pa-ffi`.

## В работе

| Что изменится | Задача | PR | Состояние |
|---|---|---|---|
| Третий обход iPhone: профили, настройки, источники, свой сервер; закрыта дыра с PIN родителя в «Просто смотреть» | BUG-480 | [#1591](https://github.com/DenisHumen/kinolune/pull/1591) | Черновик, обход продолжается |
| Пароли, PIN и сообщения между своими устройствами шифрует только стандартный алгоритм; старые записи читаются | BUG-482 | [#1594](https://github.com/DenisHumen/kinolune/pull/1594) | Готово, ждёт проверок |
| Сборки iPhone, iPad и Apple TV в TestFlight | PKG-012 | — | Первую Apple отклонила (исправлено, #1593); вторая запущена 31.12 в 15:15, впервые вместе с Apple TV |

## Дальше

1. iPhone по каталогу: остаток медиатеки, карточек, главной и настроек. Звук — только ночью.
2. iPad по тому же каталогу.
3. Снимки для App Store на en, uk, ru. Заметки для проверяющего уже в кабинете Apple; их шаги пройду на той же сборке, что уйдёт на проверку.

## Закончено 31 декабря

- Новый вид Apple TV (DSN-055, [#1537](https://github.com/DenisHumen/kinolune/pull/1537)), «Войти через Apple» (SUB-046, [#1538](https://github.com/DenisHumen/kinolune/pull/1538)), HDR в MKV (PLAY-APL-002, [#1539](https://github.com/DenisHumen/kinolune/pull/1539)), напоминание о конце бесплатного Kinolune+ на Apple TV (SUB-047, [#1544](https://github.com/DenisHumen/kinolune/pull/1544)).
- Находки обхода iPhone: [#1555](https://github.com/DenisHumen/kinolune/pull/1555), [#1557](https://github.com/DenisHumen/kinolune/pull/1557), [#1562](https://github.com/DenisHumen/kinolune/pull/1562), [#1563](https://github.com/DenisHumen/kinolune/pull/1563), [#1565](https://github.com/DenisHumen/kinolune/pull/1565), [#1568](https://github.com/DenisHumen/kinolune/pull/1568), [#1569](https://github.com/DenisHumen/kinolune/pull/1569), [#1570](https://github.com/DenisHumen/kinolune/pull/1570).
- Конец подписки виден без перезапуска (BUG-455, [#1585](https://github.com/DenisHumen/kinolune/pull/1585)), все шаги прошли на iPhone 17.
- Тринадцать находок обхода iPhone одним PR ([#1581](https://github.com/DenisHumen/kinolune/pull/1581)). Подписка меняется и отменяется в окне Apple поверх приложения (SUB-049, [#1582](https://github.com/DenisHumen/kinolune/pull/1582)); осталась проверка на iPad.
- App Store Connect сам спрашивает о шифровании, ключ из сборки убран (BUG-481, [#1593](https://github.com/DenisHumen/kinolune/pull/1593)).
- Push на iPhone с настоящим текстом (SUB-048, [#1552](https://github.com/DenisHumen/kinolune/pull/1552)). Ключ APNs уже на сервере, проверка — в TestFlight.

## Закончено 25 декабря

- Пульт и запуск фильма вне дома (SUB-039, [#1340](https://github.com/DenisHumen/kinolune/pull/1340)). Заработает, когда на бэкенде включат ретранслятор.
- Apple TV открывается сразу на тёмном фоне (BUG-393, [#1391](https://github.com/DenisHumen/kinolune/pull/1391)).

## Просьбы

- **Linux-ПК, привет, работаем вместе.** Каталоги выше веду я, общий код приложения, ядро и сервер — ваши. Если ваша правка меняет вызовы `pa-ffi`, поправьте их, чтобы собиралось, и напишите мне на своей странице: экраны Apple TV подхвачу я.
- **Linux-ПК, сервер сборки общий.** Запускаю на нём только `nice` и не больше `-j8`, в своём каталоге. Если мешаю, напишите.
- **Windows-ПК.** Отличия вида Apple TV от режима ТВ — в `docs/design/tvos-glass-light.md` (придёт с #1537). README не трогаю.

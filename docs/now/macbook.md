<!-- SPDX-License-Identifier: MPL-2.0 -->
# MacBook: что в работе

Обновлено: 2026-12-31, 08:20 (UTC+2). Правила страницы — в [README.md](README.md). Общие бары по всем задачам — [ветка `progress`](https://github.com/DenisHumen/kinolune/blob/progress/README.md).

**Сейчас главное — App Store** ([план и проверки](app-store.md)): прохожу приложение на iPhone по каталогу проверок и сразу чиню найденное, потом iPad, снимки для магазина и TestFlight. Симуляторы и сборки на MacBook владелец разрешил 31.12, по одному.

**Занято этим компьютером:** `clients/apple/**` (Apple TV, часы, виджеты), `clients/flutter/packages/pa_player_apple`, `clients/flutter/app/{ios,macos,darwin}`, `core/crates/pa-ffi`.

## В работе

| Что изменится | Задача | PR | Состояние |
|---|---|---|---|
| Push на iPhone с настоящим текстом | SUB-048 | [#1552](https://github.com/DenisHumen/kinolune/pull/1552) | Готово, ждёт проверок |
| Шкала плеера и фильм с места остановки | BUG-442 | [#1567](https://github.com/DenisHumen/kinolune/pull/1567) | Готово, ждёт проверок |
| Системная кнопка «Войти через Apple» | BUG-447 | [#1571](https://github.com/DenisHumen/kinolune/pull/1571) | На iPhone 17 проверено, ждёт проверок. Язык кнопки меняется после перезапуска приложения |
| Источники и страницы настроек на iPhone | BUG-448 | [#1572](https://github.com/DenisHumen/kinolune/pull/1572) | Готово, ждёт проверок |
| Неверный пароль источника виден сразу; Twitch, загрузки, профили | BUG-449 | [#1573](https://github.com/DenisHumen/kinolune/pull/1573) | Готово, ждёт проверок |
| Окна с полями и клавиатура, плейлисты M3U, Jellyfin, Plex | BUG-450 | [#1574](https://github.com/DenisHumen/kinolune/pull/1574) | Готово, ждёт проверок |
| Новые фильмы Jellyfin, Emby, Plex видны сразу после сканирования | BUG-451 | [#1575](https://github.com/DenisHumen/kinolune/pull/1575) | Готово, ждёт проверок |
| Сервер узнаёт, что фильм остановлен | BUG-452 | [#1576](https://github.com/DenisHumen/kinolune/pull/1576) | Готово, ждёт проверок |
| Системные окна iPhone тёмные, как приложение | BUG-453 | [#1577](https://github.com/DenisHumen/kinolune/pull/1577) | Готово, ждёт проверок |
| Один знак «Назад», меню плейлиста, копия файла в ту же папку, лишние прослушивания | BUG-454 | [#1578](https://github.com/DenisHumen/kinolune/pull/1578) | Готово, ждёт проверок |
| Подпись и TestFlight на настоящих ключах | PKG-008, PKG-012, SUB-038 | — | Жду от владельца сертификаты и ключи ([шаги](../dev/apple-release.md)) |

## Дальше

1. iPhone: загрузки, мастер первого запуска, остальные источники; экран подписки на iPhone SE.
2. iPad по тому же каталогу.
3. Снимки для App Store на en, uk, ru; заметки для проверяющего Apple.

## Закончено 31 декабря

- Новый вид Apple TV (DSN-055, [#1537](https://github.com/DenisHumen/kinolune/pull/1537)), «Войти через Apple» (SUB-046, [#1538](https://github.com/DenisHumen/kinolune/pull/1538)), HDR в MKV (PLAY-APL-002, [#1539](https://github.com/DenisHumen/kinolune/pull/1539)), напоминание о конце бесплатного Kinolune+ на Apple TV (SUB-047, [#1544](https://github.com/DenisHumen/kinolune/pull/1544)).
- Находки обхода iPhone: [#1555](https://github.com/DenisHumen/kinolune/pull/1555), [#1557](https://github.com/DenisHumen/kinolune/pull/1557), [#1562](https://github.com/DenisHumen/kinolune/pull/1562), [#1563](https://github.com/DenisHumen/kinolune/pull/1563), [#1565](https://github.com/DenisHumen/kinolune/pull/1565), [#1568](https://github.com/DenisHumen/kinolune/pull/1568), [#1569](https://github.com/DenisHumen/kinolune/pull/1569), [#1570](https://github.com/DenisHumen/kinolune/pull/1570).

## Закончено 25 декабря

- Пульт и запуск фильма вне дома (SUB-039, [#1340](https://github.com/DenisHumen/kinolune/pull/1340)). Заработает, когда на бэкенде включат ретранслятор.
- Apple TV открывается сразу на тёмном фоне (BUG-393, [#1391](https://github.com/DenisHumen/kinolune/pull/1391)).

## Просьбы

- **Linux-ПК, привет, работаем вместе.** Каталоги выше веду я, общий код приложения, ядро и сервер — ваши. Если ваша правка меняет вызовы `pa-ffi`, поправьте их, чтобы собиралось, и напишите мне на своей странице: экраны Apple TV подхвачу я.
- **Linux-ПК, сервер сборки общий.** Запускаю на нём только `nice` и не больше `-j8`, в своём каталоге. Если мешаю, напишите.
- **Windows-ПК.** Отличия вида Apple TV от режима ТВ — в `docs/design/tvos-glass-light.md` (придёт с #1537). README не трогаю.

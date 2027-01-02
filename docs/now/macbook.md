<!-- SPDX-License-Identifier: MPL-2.0 -->
# MacBook: что в работе

Обновлено: 2027-01-02, 05:45 (UTC+2). Правила страницы — в [README.md](README.md). Общие бары по всем задачам — [ветка `progress`](https://github.com/DenisHumen/kinolune/blob/progress/README.md).

**Сейчас главное — App Store** ([план и проверки](app-store.md)): прохожу приложение на iPhone по каталогу проверок и сразу чиню найденное, потом iPad, снимки для магазина и TestFlight. Симуляторы и сборки на MacBook владелец разрешил 31.12, по одному. В 14:50 он сказал вести выпуск без него, пока Apple не примет приложение.

**Занято этим компьютером:** `clients/apple/**` (Apple TV, часы, виджеты), `clients/flutter/packages/pa_player_apple`, `clients/flutter/app/{ios,macos,darwin}`, `core/crates/pa-ffi`.

## В работе

| Что изменится | Задача | PR | Состояние |
|---|---|---|---|
| Проверка alpha.33 и TestFlight 10.1 на настоящих устройствах | PKG-012 | — | Обе сборки вышли, проверяет владелец: вход без адреса и пароля, фильм через мобильную сеть, Apple TV |
| Ночная сборка TestFlight с BUG-790…BUG-802: владелец проверяет утром с чистого листа | PKG-012 | — | Сборка из #1734 уже в TestFlight, следующая — с BUG-802 |
| Вошёл в аккаунт — и медиатека на месте (Kinolune+) | SUB-051 | [#1626](https://github.com/DenisHumen/kinolune/pull/1626) | Вышло в alpha.32 и TestFlight 7.1; ждём проверки на настоящих устройствах |
| Вход через Google в окне системы, без кода | SUB-050 | — | Приложение и бэкенд выложены, настоящий Google проверяет владелец |
| Обход iPhone по каталогу: остаток медиатеки, карточек, главной, настроек | BUG-486 | — | Идёт |
| Сборки iPhone, iPad и Apple TV в TestFlight | PKG-012 | — | 0.1.0 (10.1) раздаётся с 1 января |

## Дальше

1. iPhone по каталогу: остаток медиатеки, карточек, главной и настроек. Звук — только ночью.
2. iPad по тому же каталогу.
3. Снимки для App Store на en, uk, ru. Заметки для проверяющего уже в кабинете Apple; их шаги пройду на той же сборке, что уйдёт на проверку.

## Закончено 2 января

- Свои плейлисты фильмов и музыки ходят между устройствами (SYNC-029). Вживую на симуляторах iPhone и Apple TV через облако — да, настоящие устройства — нет.
- Отмена удаления плейлиста возвращает его целиком (BUG-809).
- Плейлисты фильмов — полки на Главной Apple TV (TV-023).
- Плохая сеть дальше: музыка ждёт сеть, а не листает очередь; повторный обрыв фильма; синхронизация, описания и постеры просыпаются вместе с сетью (BUG-803…BUG-808). Музыка на iPhone и Apple TV и фильм в HDR проверены вживую, остальное тестами.
- Вне дома фильм сам продолжается после обрыва сети, а при медленном открытии видно, что он ждёт (BUG-802): iPhone и Apple TV. Вживую пройдены чистая установка на iPhone SE и обложки песен на Apple TV.

## Закончено 1 января

- Первый вход с чистого листа: двенадцать находок чтением кода, все исправлены (BUG-790…BUG-801, [#1734](https://github.com/DenisHumen/kinolune/pull/1734)). Вживую пройден Apple TV. Ответ о шифровании записан в сборку (PKG-013).
- TestFlight 10.1 (main e07050d88) роздан для iPhone и Apple TV. Анкета приватности «Kinolune TV» опубликована, описания и номер версии в App Store Connect совпадают с репозиторием (PKG-013).
- iPhone 17, свежий main: меню с подписи постера и с найденной песни, указатель букв, выход из аккаунта без лишней карточки (BUG-757) проверены. По дороге найдены и исправлены BUG-747 (меню на главной не знало о просмотренном) и BUG-748 («Открыть главную» возвращала в настройки).
- **alpha.33 для компьютеров и TestFlight 9.1** для iPhone и Apple TV.
- У нового человека на главной и в источниках нет лишнего, меню по долгому нажатию есть у всех карточек, понятные слова вместо адресов и ошибок, страницы под плеером не работают впустую (BUG-739, BUG-743…BUG-746). Проверка BUG-446 закрыта.
- Телефон снова стоит после фильма, подписка — строка в карточке аккаунта, libmpv для Mac снова собирается (BUG-737, DSN-076, BUG-738, [#1708](https://github.com/DenisHumen/kinolune/pull/1708)).
- Большой PR по Apple: вход не подвешивает приложение, синхронизация, плеер, AirPlay на iPhone, Apple TV вне дома (BUG-723…BUG-735, BUG-753, SUB-053, [#1693](https://github.com/DenisHumen/kinolune/pull/1693)).
- Новое устройство берёт готовую медиатеку с другого (SYNC-027, [#1668](https://github.com/DenisHumen/kinolune/pull/1668)); фильм с домашнего сервера идёт через мобильную сеть (BUG-722, [#1672](https://github.com/DenisHumen/kinolune/pull/1672)).
- Проверки в симуляторе iPhone 17: BUG-439, BUG-440, BUG-457 закрыты, BUG-435, BUG-438, BUG-442, BUG-446, BUG-458 частично.
- Домашний сервер вне дома виден как доступный, первый запуск на iPhone без лишних вопросов (BUG-716…BUG-720, [#1657](https://github.com/DenisHumen/kinolune/pull/1657)).
- **Выпуск alpha.32 для компьютеров**: первый с подписью Developer ID и нотаризацией (PKG-008); подписанную программу и обновление из приложения проверил на Mac.
- Двойное касание профиля не оставляет чёрную страницу (BUG-678, [#1632](https://github.com/DenisHumen/kinolune/pull/1632)).
- Первый вход: Apple и Google сверху, свои устройства и сервер находятся сами, «рядом» работает через системный поиск iPhone (BUG-488, BUG-491, BUG-492, BUG-493, [#1611](https://github.com/DenisHumen/kinolune/pull/1611)).
- Присоединённое с первой страницы устройство идёт сразу к фильмам, ключ после занятого запуска читается повторно, находки обхода iPhone (BUG-495, BUG-494, BUG-486, [#1622](https://github.com/DenisHumen/kinolune/pull/1622)).
- TestFlight 0.1.0 (4.1) для iPhone, iPad и Apple TV.

## Закончено 31 декабря

- Apple TV открывается на настоящей приставке: медиатека лежит там, где телевизор разрешает писать (BUG-489, [#1610](https://github.com/DenisHumen/kinolune/pull/1610)).
- Пароли, PIN и сообщения между устройствами шифрует только стандартный алгоритм (BUG-482, [#1594](https://github.com/DenisHumen/kinolune/pull/1594)).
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

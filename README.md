<!-- SPDX-License-Identifier: MPL-2.0 -->
<!-- progress-digest: 2bf13dd8349fac1e9e4e5ff8382bc899 -->

# Kinolune — прогресс

Обновлено: **2026-12-12 12:47 UTC** · main [`72d8d31`](https://github.com/DenisHumen/kinolune/commit/72d8d31f4373ae41d327bda40d2f3c56bbf8088c) · страница собирается сама из `docs/ROADMAP.md` и открытых PR ([как](https://github.com/DenisHumen/kinolune/blob/main/tools/roadmap/README.md#страница-прогресса)).

- **Kinolune** `▓▓▓▓▓▓▓▓▓▓▓▓░░░░░░░░ 58% (380/653)` · весь план без багов
- **Система** `▓▓▓▓▓▓▓▓▓▓▓▓▓░░░░░░░ 66% (379/578)` · по объёму 61%
- **Эксперименты** `░░░░░░░░░░░░░░░░░░░░ 0% (0/15)` · M11, M12, M17
- **Подписка** `▓░░░░░░░░░░░░░░░░░░░ 4% (1/27)` · M13
- **Облачные функции (Kinolune+)** `░░░░░░░░░░░░░░░░░░░░ 0% (0/20)` · [cloud] во всех вехах
- **Социальное** `░░░░░░░░░░░░░░░░░░░░ 0% (0/7)` · M15
- **Экосистема** `░░░░░░░░░░░░░░░░░░░░ 0% (0/20)` · M16
- **Диски** `░░░░░░░░░░░░░░░░░░░░ 0% (0/6)` · M14
- **Баги** `▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░░░░░ 71% (64/90)` · открыто: 26
- **Проверки** `░░░░░░░░░░░░░░░░░░░░ 1% (69/9634)` · ячейки каталога на устройствах; только автотесты: 3499
- **Прогноз** ≈ 52 дн. (≈ 02.02.2027) при скорости 6.0 задач/день за 4 дн.

| ⚪ не начато | 🔵 в работе | 🟡 сделано, не проверено | ✅ готово |
|---|---|---|---|
| **283** | **16** | **391** | **53** |

<details><summary><b>Дерево прогресса</b> (как <code>roadmap.py progress</code>)</summary>

```text
Kinolune                         ▓▓▓▓▓▓▓▓▓░░░░░░░ 58% (380/653) · весь план
├─ Система                       ▓▓▓▓▓▓▓▓▓▓░░░░░░ 66% (379/578) · по объёму 61%
│  ├─ Прогноз                     ≈ 52 дн. (≈ 02.02.2027) при скорости 6.0 задач/день за 4 дн.
│  ├─ По размеру                  S — для малого лимита, L — после сброса
│  │  ├─ Маленькие (S)           ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 71% (104/146) · готовы к работе: 14
│  │  ├─ Средние (M)             ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 67% (235/351) · готовы к работе: 38
│  │  └─ Большие (L)             ▓▓▓▓▓▓▓▓░░░░░░░░ 49% (40/81) · готовы к работе: 18
│  ├─ По темам
│  │  ├─ Ядро и источники        ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░ 95% (69/73) · объём 93% · S14/15 M48/50 L7/8
│  │  │  ├─ CORE                 ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░ 94% (15/16) · S5/6 M10/10
│  │  │  ├─ NET                  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░ 92% (24/26) · S4/4 M16/18 L4/4
│  │  │  └─ LIB                  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░ 97% (30/31) · S5/5 M22/22 L3/4
│  │  ├─ Распознавание           ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 69% (29/42) · объём 61% · S7/8 M17/24 L5/10
│  │  │  └─ META                 ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 69% (29/42) · S7/8 M17/24 L5/10
│  │  ├─ Плеер                   ▓▓▓▓▓▓▓▓▓░░░░░░░ 54% (28/52) · объём 53% · S1/4 M21/35 L6/13
│  │  │  ├─ PLAY                 ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 85% (17/20) · S1/1 M13/13 L3/6
│  │  │  ├─ PLAY-AND             ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 90% (9/10) · M8/9 L1/1
│  │  │  ├─ PLAY-DSK             ░░░░░░░░░░░░░░░░ 0% (0/9) · S0/1 M0/6 L0/2
│  │  │  └─ PLAY-APL             ▓▓░░░░░░░░░░░░░░ 15% (2/13) · S0/2 M0/7 L2/4
│  │  ├─ Интерфейс и ТВ          ▓▓▓▓▓▓▓▓▓▓░░░░░░ 65% (82/126) · объём 58% · S23/30 M52/79 L7/17
│  │  │  ├─ UI                   ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 81% (55/68) · S17/19 M34/45 L4/4
│  │  │  ├─ TV                   ▓▓▓▓░░░░░░░░░░░░ 25% (4/16) · S1/3 M2/9 L1/4
│  │  │  └─ DSN                  ▓▓▓▓▓▓▓▓▓░░░░░░░ 55% (23/42) · S5/8 M16/25 L2/9
│  │  ├─ Синхронизация и сервер  ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 79% (37/47) · объём 68% · S6/6 M25/29 L6/12
│  │  │  ├─ SYNC                 ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 81% (17/21) · S1/1 M15/17 L1/3
│  │  │  └─ SRV                  ▓▓▓▓▓▓▓▓▓▓▓▓░░░░ 77% (20/26) · S5/5 M10/12 L5/9
│  │  ├─ Музыка                  ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 68% (13/19) · объём 69% · S1/1 M9/14 L3/4
│  │  │  └─ MUS                  ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 68% (13/19) · S1/1 M9/14 L3/4
│  │  ├─ Twitch                  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 86% (44/51) · объём 84% · S12/13 M29/34 L3/4
│  │  │  └─ TWI                  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 86% (44/51) · S12/13 M29/34 L3/4
│  │  ├─ Дистрибутив             ▓▓▓▓▓░░░░░░░░░░░ 33% (11/33) · объём 37% · S1/2 M7/25 L3/6
│  │  │  └─ DIST                 ▓▓▓▓▓░░░░░░░░░░░ 33% (11/33) · S1/2 M7/25 L3/6
│  │  ├─ Сборка и релизы         ▓▓▓▓▓▓▓▓░░░░░░░░ 51% (29/57) · объём 39% · S19/28 M10/27 L0/2
│  │  │  ├─ PKG                  ▓▓▓▓▓░░░░░░░░░░░ 31% (8/26) · S2/7 M6/17 L0/2
│  │  │  ├─ CI                   ▓▓▓▓▓▓▓▓▓░░░░░░░ 53% (8/15) · S6/8 M2/7
│  │  │  └─ REPO                 ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 81% (13/16) · S11/13 M2/3
│  │  ├─ Качество и тесты        ▓▓▓▓▓▓▓▓▓░░░░░░░ 55% (11/20) · объём 57% · S1/3 M10/17
│  │  │  └─ QA                   ▓▓▓▓▓▓▓▓▓░░░░░░░ 55% (11/20) · S1/3 M10/17
│  │  ├─ Документы и право       ▓▓▓▓▓▓▓░░░░░░░░░ 44% (18/41) · объём 31% · S13/24 M5/14 L0/3
│  │  │  ├─ DOC                  ▓▓▓▓▓▓░░░░░░░░░░ 36% (4/11) · S1/3 M3/7 L0/1
│  │  │  ├─ LEGAL                ▓▓▓▓▓▓▓▓░░░░░░░░ 50% (5/10) · S3/5 M2/5
│  │  │  ├─ COMM                 ▓▓▓░░░░░░░░░░░░░ 20% (2/10) · S2/6 M0/2 L0/2
│  │  │  └─ DEC                  ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 70% (7/10) · S7/10
│  │  ├─ Сайт                    ▓▓▓▓▓▓▓░░░░░░░░░ 44% (4/9) · объём 22% · S3/5 M1/2 L0/2
│  │  │  └─ SITE                 ▓▓▓▓▓▓▓░░░░░░░░░ 44% (4/9) · S3/5 M1/2 L0/2
│  │  └─ Заготовки подписки      ▓▓▓▓▓▓▓▓░░░░░░░░ 50% (4/8) · объём 60% · S3/7 M1/1
│  │     └─ SUB                  ▓▓▓▓▓▓▓▓░░░░░░░░ 50% (4/8) · S3/7 M1/1
│  └─ Ждут владельца             17 · DEC-007, DEC-011, DEC-012, REPO-005, REPO-011, DIST-025 …
├─ Эксперименты                  ░░░░░░░░░░░░░░░░ 0% (0/15) · M11, M12, M17, M18
├─ Подписка                      ▓░░░░░░░░░░░░░░░ 4% (1/27) · M13
├─ Облачные функции (Kinolune+)  ░░░░░░░░░░░░░░░░ 0% (0/20) · [cloud] во всех вехах (M13 17, M16 2, M17 1) · объём 0% · M0/14 L0/6
├─ Социальное                    ░░░░░░░░░░░░░░░░ 0% (0/7) · M15, после подписки
├─ Экосистема                    ░░░░░░░░░░░░░░░░ 0% (0/20) · M16, по команде владельца
├─ Диски                         ░░░░░░░░░░░░░░░░ 0% (0/6) · M14, последним
├─ Баги                          ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 71% (64/90) · исправлено; открыто: 26 (P0 1 · P1 10 · P2 9)
│  ├─ BUG-027                     [P2] Windows: клик по выбранному разделу не закрыл страницу фильма (BU
│  ├─ BUG-029                     [P1] Linux: встроенный плеер Twitch после рекламной паузы падает с «Th
│  ├─ BUG-032                     [P2] Установщик: «извлеките флешку и перезагрузите» ломает live-систем
│  ├─ BUG-033                     [P3] Установщик: первый экран выбора языка — латиницей вместо кириллиц
│  ├─ BUG-045                     [P1] Twitch: отозванное из семьи устройство сохраняет действующий refr
│  ├─ BUG-061                     [P2] Linux/Windows: ссылка `kinolune://twitch/live/<login>` при холодн
│  ├─ BUG-072                     [P1] Синхронизация: приложение не подсказывает объединить устройства —
│  ├─ BUG-075                     [P1] Аниме: сиквелы `Название 2 - S01Exx` в одной папке «сливаются» в
│  ├─ BUG-076                     [P0] Повреждённая БД ядра не замечается и не лечится — скан не работае
│  ├─ BUG-079                     [P1] Аниме: вторая часть («Часть 2», папка `season 2`) при одном сезон
│  ├─ BUG-069                     Twitch: нативный плеер эфира «гоняется» за прямым эфиром — то ускоряет
│  ├─ BUG-066                     [P1] Linux: чат рядом с эфиром Twitch теряет фокус ввода — фокус всё в
│  ├─ BUG-068                     [P1] Linux, NVIDIA: интерфейс только в нижней левой четверти окна; отк
│  ├─ BUG-065                     [P1] Linux: клипы Twitch не воспроизводятся — «This video is either un
│  ├─ BUG-081                     [P1] AirPlay не играет MKV — нужно перекодирование вместо «Всё равно п
│  ├─ BUG-087                     [P2] Аниме-фильмы распознаются как обычные фильмы без аниме-id
│  ├─ BUG-089                     [P2] macOS: clippy и тесты рабочего пространства core падают
│  ├─ BUG-090                     [P2] tvOS: хранилище TV-006 живёт в своей базе, а не в библиотеке ядра
│  ├─ BUG-094                     [P1] iOS: нет libmpv — воспроизведение открывает красный экран ошибки
│  ├─ BUG-096                     [P2] iOS: папка Kinolune в «Файлах» не используется медиатекой
│  ├─ BUG-097                     [P2] iOS: ссылка `kinolune://` при холодном старте теряется
│  ├─ BUG-099                     [P2] tvOS: после возврата из эпизода сериал снова на сезоне 1, фокус —
│  ├─ BUG-100                     [P3] tvOS: Главная и сетки не обновляются, пока приложение открыто
│  ├─ BUG-101                     [P3] tvOS: на Главной в hero видна служебная строка «Core 0.1.0 · stor
│  ├─ BUG-106                     [P3] iOS: карточка «Личное» показывает «0 видео», пока библиотеку не о
│  └─ BUG-107                     [P3] iOS: папка `Inbox` в `Documents` сканируется в основную медиатеку
└─ Проверки                      ░░░░░░░░░░░░░░░░ 1% (69/9634) · на устройствах; только автотесты: 3499 (36%)
   ├─ Android                    ░░░░░░░░░░░░░░░░ 0% (0/1412)
   ├─ Android TV                 ░░░░░░░░░░░░░░░░ 0% (0/1398)
   ├─ iOS                        ░░░░░░░░░░░░░░░░ 0% (0/1259)
   ├─ iPadOS                     ░░░░░░░░░░░░░░░░ 0% (0/1261)
   ├─ macOS                      ░░░░░░░░░░░░░░░░ 0% (0/1425)
   ├─ Windows                    ▓░░░░░░░░░░░░░░░ 4% (56/1396)
   ├─ Linux                      ░░░░░░░░░░░░░░░░ 1% (13/1448)
   └─ tvOS                       ░░░░░░░░░░░░░░░░ 0% (0/35)
```

</details>

## По темам

<details><summary><b>Ядро и источники</b> <code>▓▓▓▓▓▓▓▓▓░ 95% (69/73)</code> · ⚪ 3 · 🔵 1 · 🟡 69 · ✅ 0</summary>

_CORE, NET, LIB_

- 🟡 [**CORE-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L362) `pa-ffi`: каркас UniFFI · S · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L366) flutter_rust_bridge: пакет `pa_core` · M · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L370) Apple: xcframework и SwiftPM `PACore` · M · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L374) Android: AAR `pa-core-android` · S · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L378) `pa-model`: доменные типы · M · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L382) `pa-runtime`: жизненный цикл и конфигурация · M · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L386) `pa-secrets`: хранилище секретов · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L390) `pa-log`, диагностический отчёт, crash-отчёты по opt-in · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L394) Шина событий и модель ошибок · S · M0 · нет строк в каталоге проверок
- ⚪ [**CORE-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L398) Smoke-приложения M0 на 7 платформах · S · M0
- 🟡 [**CORE-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L402) `pa-jobs`: персистентная очередь задач · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L406) `pa-storage`: места хранения, квоты, retention · M · M4 · нет строк в каталоге проверок
- 🟡 [**CORE-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L410) Флейворы сборки `store` и `full` · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L414) Клиент удалённого конфига без серверов · S · M2 · нет строк в каталоге проверок
- 🟡 [**CORE-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L418) Платформенные хранилища секретов: Android Keystore и Apple Keychain · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L422) Диагностика: логи сканирования и проверка pa-log на Windows · S · M1 · нет строк в каталоге проверок
- 🟡 [**NET-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L429) `pa-vfs`: трейт Vfs и локальная ФС · S · M1 · нет строк в каталоге проверок
- 🟡 [**NET-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L433) libsmb2: сборка и `smb2-sys` · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L437) SMB2/3 бэкенд · L · M1 · нет строк в каталоге проверок
- 🟡 [**NET-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L441) WebDAV бэкенд · M · M1 · нет строк в каталоге проверок
- ⚪ [**NET-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L445) NFS v3/v4 бэкенд (libnfs) [P1] · M · M1
- 🟡 [**NET-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L450) SFTP и FTP/FTPS бэкенды [P1] · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L454) `pa-proxy`: loopback HTTP Range-сервер · S · M1 · нет строк в каталоге проверок
- 🟡 [**NET-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L458) Адаптеры ByteSource для FFmpeg и mpv · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L462) mDNS/DNS-SD обнаружение · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L466) WS-Discovery, NetBIOS, Plex GDM, Jellyfin UDP · M · M4 · нет строк в каталоге проверок
- 🟡 [**NET-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L470) Менеджер источников · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L474) Plex: вход, серверы, библиотеки · M · M4 · на устройствах ✅ 0/7
- 🟡 [**NET-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L478) Plex: воспроизведение, прогресс, транскод по запросу · M · M4 · на устройствах ✅ 0/28
- 🟡 [**NET-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L482) Jellyfin: клиент · L · M4 · нет строк в каталоге проверок
- 🟡 [**NET-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L486) Emby: клиент · M · M4 · нет строк в каталоге проверок
- 🟡 [**NET-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L490) Subsonic/OpenSubsonic клиент [P1] · M · M6 · нет строк в каталоге проверок
- 🟡 [**NET-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L494) Облачные хранилища [P1] · L · M4 · на устройствах ✅ 0/70
- 🟡 [**NET-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L498) Прочие источники [P2]: UPnP/DLNA, `.strm`, M3U/M3U8 · M · M10 · нет строк в каталоге проверок
- 🟡 [**NET-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L502) Офлайн-загрузки из источника на устройство [P1] · M · M4 · нет строк в каталоге проверок
- 🟡 [**NET-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L507) Обвязка обнаружения в LAN на Android и Apple · S · M1 · нет строк в каталоге проверок
- 🟡 [**NET-021**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L511) SMB: скорость на каналах с потерями · M · M2 · на устройствах ✅ 0/20
- ⚪ [**NET-022**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L515) Фоновые офлайн-загрузки на iOS [P1] · M · M5
- 🟡 [**NET-023**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L520) Запись в источники: загрузка, папки, перенос, удаление · L · M3 · нет строк в каталоге проверок
- 🟡 [**NET-024**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L524) Постоянная проверка доступности серверов и источников · M · M10 · на устройствах ✅ 0/74
- 🟡 [**NET-025**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L528) Коннектор Nextcloud: вход через браузер, автоадрес, общие папки, быстрое пересканирование · M · M3 · на устройствах ✅ 0/70
- 🟡 [**NET-026**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L532) libsmb2 7.0.0 · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L540) Схема SQLite v1 и миграции · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L544) Политика миграций expand→contract · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L548) `pa-scanner`: поверхностный инкрементальный скан · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L552) Отпечатки файлов: OSHash и ed2k · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L556) Watcher изменений · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L560) `pa-probe`: анализ контейнера · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L564) Структурный анализ папок · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L568) Поиск FTS5 · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L572) Запросы библиотеки: фильтры, сортировки, виды · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L576) Версии, коллекции, избранное, плейлисты · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L580) Прогресс, история, «Продолжить», Up Next · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L584) Профили и фильтры родительского контроля (данные) · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L588) Кэш изображений · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L592) Экспорт и импорт знаний: NFO и ID в имени [P1] · M · M2 · на устройствах ✅ 0/35
- 🟡 [**LIB-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L596) Импорт медиатеки pa_library v0 (релиз 0.1) · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L601) Убрать уязвимый SQLite: refinery → rusqlite_migration · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L605) Образы дисков в скане медиатеки · S · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L609) Скан и воспроизведение сетевых источников через `pa-vfs` · L · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L613) Сетевые источники в собранном приложении: libsmb2 в сборках и проверка на устройствах · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L617) Диски и составные фильмы в приложении: причина «не играет» и склейка частей · M · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-021**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L621) Blu-ray по плейлисту `.mpls` и субтитры частей · M · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-022**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L625) Пользовательские категории, теги и оценки элементов · M · M3 · нет строк в каталоге проверок
- 🟡 [**LIB-023**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L629) Быстрое распознавание большой сетевой медиатеки без зависаний · L · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-024**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L633) Автоматическое распознавание без кнопки «Сканировать» · M · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-025**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L638) Тип содержимого определяется сам: фильмы, сериалы, музыка, аудиокниги, свои видео · M · M3 · нет строк в каталоге проверок
- 🟡 [**LIB-027**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L647) Закинуть файл прямо через приложение · M · M10 · нет строк в каталоге проверок
- 🟡 [**LIB-028**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L651) Закинуть файл — и он сразу виден на всех устройствах: серая карточка с живым прогрессом · L · M10 · на устройствах ✅ 0/7
- 🟡 [**LIB-029**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L656) [P1] Удаление медиа из приложения: файл, его спутники и опустевшая папка · M · M10 · на устройствах ✅ 0/7
- 🔵 [**LIB-030**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L663) [P0] БД не ломается, а сломавшись — чинится сама и приложение работает дальше · L · M2 · [#820](https://github.com/DenisHumen/kinolune/pull/820) черновик
- 🟡 [**LIB-031**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L667) [P1] Папка медиа без вопроса «что здесь лежит»: смешанное содержимое раскладывается само · M · M10 · на устройствах ✅ 1/21
- 🟡 [**LIB-032**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L673) Задел рекомендаций: локальный «вкус» и контекст просмотра — уже сейчас, умный подбор после релиза · M · M10 · на устройствах ✅ 0/7

</details>

<details><summary><b>Распознавание</b> <code>▓▓▓▓▓▓▓░░░ 69% (29/42)</code> · ⚪ 11 · 🔵 2 · 🟡 29 · ✅ 0</summary>

_META_

- 🟡 [**META-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L681) Таксономия, гайд по разметке, формат корпуса · S · M0 · нет строк в каталоге проверок
- 🟡 [**META-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L685) Корпус v0: 2 000 групп · L · M2 · нет строк в каталоге проверок
- 🟡 [**META-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L689) Eval-раннер `pa-eval` · M · M2 · нет строк в каталоге проверок
- ⚪ [**META-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L693) Бейзлайны · M · M2
- 🟡 [**META-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L698) Парсер имён: токенизатор и N-best гипотезы · L · M1 · нет строк в каталоге проверок
- 🟡 [**META-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L702) Правила для аниме и русских релизов · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L706) Нормализация и локальный индекс названий · L · M2 · нет строк в каталоге проверок
- 🟡 [**META-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L710) Встроенные маппинги аниме · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L714) Трейт Provider и клиент TMDB · M · M1 · нет строк в каталоге проверок
- 🟡 [**META-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L718) Клиенты AniList и Shikimori · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L722) AniDB: HTTP и UDP с аккаунтом пользователя · M · M2 · на устройствах ✅ 0/3
- 🟡 [**META-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L727) Дополнительные провайдеры [P1] · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L731) Базовый матчер для M1: название + год → TMDB · S · M1 · нет строк в каталоге проверок
- 🟡 [**META-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L735) Скорер v0 и совместный вывод по группе · L · M2 · нет строк в каталоге проверок
- 🟡 [**META-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L739) Модуль нумерации эпизодов · L · M2 · нет строк в каталоге проверок
- 🟡 [**META-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L743) Пороги, состояния матча, объяснения, API инбокса · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L747) FolderRule и шаблоны релизов из исправлений · M · M2 · нет строк в каталоге проверок
- ⚪ [**META-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L751) Обученный и откалиброванный скорер · L · M2
- ⚪ [**META-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L755) Корпус v1: 10 000 групп и инструмент разметки · L · M2
- 🟡 [**META-021**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L764) Музыкальные метаданные · M · M6 · нет строк в каталоге проверок
- ⚪ [**META-022**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L768) Открытый датасет «хэш → ID» в git [P2] · M · M10
- 🟡 [**META-023**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L772) Парсер: замер на тест-кейсах guessit и anitomy в eval-репо и доводка до ≥ 85 % · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-024**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L776) Адаптер парсера для `pa-eval`: метрики разбора имён · S · M2 · нет строк в каталоге проверок
- ⚪ [**META-025**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L780) Сверка draft-записей корпуса v0 · M · M2
- 🟡 [**META-026**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L785) Скорер кандидатов v0 по локальному индексу: работа, запись франшизы и эпизод · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-027**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L789) Метаданные провайдеров в медиатеке на Rust-ядре · M · M2 · нет строк в каталоге проверок
- ⚪ [**META-028**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L793) Замер распознавания на реальных ответах TMDB · S · M2
- 🟡 [**META-029**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L798) Порядок AniDB у реальных аниме: маппинги Anime-Lists в `episode_mappings` · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-030**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L802) База аниме в приложении с ежедневным обновлением · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-031**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L806) Распознавание аниме по кадрам через trace.moe · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-032**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L810) Распознавание реальных имён: нумерованные папки, мусор сайтов, сиквелы-сезоны, русские названия и постеры · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-033**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L814) Английские и ромадзи-названия при метаданных на русском · S · M2 · нет строк в каталоге проверок
- 🟡 [**META-034**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L819) Проверка распознавания прямо в карточке, без настроек · S · M2 · нет строк в каталоге проверок
- 🟡 [**META-035**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L823) Нумерация, тип и «Забыть правило папки» в «Исправить распознавание» · S · M2 · на устройствах ✅ 0/70
- 🟡 [**META-036**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L827) Причина «На проверку» показывает чистое совпадение названия и поправки отдельно · S · M10 · нет строк в каталоге проверок
- ⚪ [**META-037**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L831) Распознавание чинится само после обновления — и для аниме · M · M2
- ⚪ [**META-038**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L835) Сезоны по папке целиком и самопроверка раскладки · L · M2
- ⚪ [**META-039**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L839) Буквенные и римские сиквелы, спецвыпуски в названии папки, группы эпизодов TMDB · M · M2
- 🔵 [**META-040**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L843) Корпус реальных медиатек и сквозные тесты распознавания · M · M2 · [#821](https://github.com/DenisHumen/kinolune/pull/821) черновик
- ⚪ [**META-041**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L847) [P1] Поиск по переводу и вариантам названия: русское или украинское имя, которого нет в базах, ищется по-английски и по-японски само · L · M2
- 🔵 [**META-042**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L854) [P1] trace.moe работает сам: включён по умолчанию и для всего, что похоже на аниме · M · M2 · [#788](https://github.com/DenisHumen/kinolune/pull/788) черновик
- ⚪ [**META-043**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L859) Редкое кино и сериалы: данные из многих источников и их «дистилляция» · L · M10

</details>

<details><summary><b>Плеер</b> <code>▓▓▓▓▓░░░░░ 54% (28/52)</code> · ⚪ 24 · 🔵 0 · 🟡 28 · ✅ 0</summary>

_PLAY, PLAY-AND, PLAY-DSK, PLAY-APL_

- 🟡 [**PLAY-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L866) LGPL-сборка FFmpeg для всех таргетов · L · M0 · нет строк в каталоге проверок
- 🟡 [**PLAY-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L870) LGPL-сборка libmpv · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L874) Контракт `PlayerEngine` и выбор движка · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L878) Политика дорожек и аудиообработки · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L882) Сессия воспроизведения · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L886) Рендер субтитров в ядре: libass, PGS, VobSub · L · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L890) Внешние субтитры и стиль · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L894) Поиск и загрузка субтитров · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L898) Trickplay-превью · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L902) Модель stats overlay и адаптивный буфер · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L906) Пропуск интро и титров [P1] · L · M4 · нет строк в каталоге проверок
- 🟡 [**PLAY-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L910) Google Cast и AirPlay [P1] · M · M5 · на устройствах ✅ 0/18
- 🟡 [**PLAY-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L914) Наш libmpv в Android-сборке приложения вместо jar media_kit · S · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L918) libdovi в сборке libmpv · M · M2 · нет строк в каталоге проверок
- 🟡 [**PLAY-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L922) Импорт маркеров интро и титров Plex и Jellyfin [P2] · M · M4 · нет строк в каталоге проверок
- 🟡 [**PLAY-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L926) Второй провайдер субтитров: Subdl или Podnapisi [P1] · M · M4 · на устройствах ✅ 0/63
- ⚪ [**PLAY-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L930) Blu-ray и образы дисков: всё играет само · L · M10
- ⚪ [**PLAY-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L935) Меню Blu-ray (HDMV) с переключателем «Показывать / Сразу фильм» · L · M10
- 🟡 [**PLAY-022**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L951) Таймер сна и «Вы ещё смотрите?» · M · M10 · на устройствах ✅ 2/82
- ⚪ [**PLAY-023**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L956) Тактильная отдача в такт звуку фильма (как DualSense на PS5) · L · M10
- 🟡 [**PLAY-AND-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L970) Спайк: встраивание плеера во Flutter без потери HDR · M · M0 · нет строк в каталоге проверок
- 🟡 [**PLAY-AND-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L974) Плагин `pa_player_android` на Media3 · L · M1 · нет строк в каталоге проверок
- ⚪ [**PLAY-AND-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L978) Media3 DataSource поверх ByteSource · M · M1
- 🟡 [**PLAY-AND-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L985) Аудио: FFmpeg-расширение и passthrough · M · M1 · на устройствах ✅ 0/7
- 🟡 [**PLAY-AND-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L990) HDR, Dolby Vision и AFR · M · M1 · на устройствах ✅ 0/8
- 🟡 [**PLAY-AND-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L994) Оверлей субтитров libass и PGS · M · M1 · на устройствах ✅ 0/10
- 🟡 [**PLAY-AND-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L998) Запасной движок libmpv на Android · M · M1 · на устройствах ✅ 0/6
- 🟡 [**PLAY-AND-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1005) MediaSession, фон и PiP · M · M1 · на устройствах ✅ 0/6
- 🟡 [**PLAY-AND-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1009) Интеграция с Android TV [P1] · M · M4 · нет строк в каталоге проверок
- 🟡 [**PLAY-AND-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1013) Stats overlay и матрица устройств · M · M1 · нет строк в каталоге проверок
- ⚪ [**PLAY-DSK-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1020) Спайк: libmpv во Flutter-десктопе · M · M0
- ⚪ [**PLAY-DSK-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1026) Плагин `pa_player_desktop` · L · M1
- ⚪ [**PLAY-DSK-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1030) HDR на десктопе · L · M1
- ⚪ [**PLAY-DSK-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1034) HW-декод и passthrough · M · M1
- ⚪ [**PLAY-DSK-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1038) Окна, полный экран и ввод · M · M1
- ⚪ [**PLAY-DSK-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1042) Системные медиаконтролы · S · M1
- ⚪ [**PLAY-DSK-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1046) Субтитры, зум, деинтерлейсинг и stats в mpv · M · M1
- ⚪ [**PLAY-DSK-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1050) AFR на десктопе [P2] · M · M10
- ⚪ [**PLAY-DSK-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1054) Замеры спайка libmpv на Windows, macOS и реальном Linux-композиторе · M · M1
- 🟡 [**PLAY-APL-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1061) `AlphaPlayerKit` и MPVKit (этап 1) · L · M5 · нет строк в каталоге проверок
- ⚪ [**PLAY-APL-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1065) Путь AVPlayer · M · M5
- ⚪ [**PLAY-APL-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1070) Мост ByteSource для Apple-движков · S · M5
- ⚪ [**PLAY-APL-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1075) Flutter-плагин `pa_player_apple` (iOS, iPadOS, macOS) · M · M5
- ⚪ [**PLAY-APL-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1080) Свой движок, шаг 1: FFmpeg → VideoToolbox → AVSampleBufferDisplayLayer (SDR) · L · M5
- ⚪ [**PLAY-APL-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1084) Свой движок, шаг 2: HDR10, HLG, DV P5 и P8.1 · L · M5
- ⚪ [**PLAY-APL-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1088) Свой движок, шаг 3: DV P7 → P8.1 на лету · M · M5
- ⚪ [**PLAY-APL-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1092) Аудио в своём движке · M · M5
- ⚪ [**PLAY-APL-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1096) AFR на tvOS и macOS · S · M5
- ⚪ [**PLAY-APL-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1100) Субтитры в своём движке · M · M5
- ⚪ [**PLAY-APL-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1104) Логика Auto и stats overlay на Apple · M · M5
- ⚪ [**PLAY-APL-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1108) Матрица устройств Apple · M · M5
- 🟡 [**PLAY-APL-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1112) Своя LGPL-2.1 сборка FFmpeg и libmpv для iOS и tvOS вместо MPVKit · L · M5 · нет строк в каталоге проверок

</details>

<details><summary><b>Интерфейс и ТВ</b> <code>▓▓▓▓▓▓▓░░░ 65% (82/126)</code> · ⚪ 41 · 🔵 3 · 🟡 82 · ✅ 0</summary>

_UI, TV, DSN_

- 🟡 [**UI-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1119) Каркас Flutter-приложения · M · M0 · нет строк в каталоге проверок
- 🟡 [**UI-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1123) Адаптивная навигация · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1127) Тема из токенов и шрифты · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1131) Онбординг · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1135) Экран «Источники» и формы · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1139) Файловый браузер источника · S · M1 · нет строк в каталоге проверок
- 🟡 [**UI-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1143) Главная · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1147) Сетка библиотеки и контекстные меню · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1151) Detail фильма и страницы людей · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1155) Detail сериала, сезоны и эпизоды · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1159) Поиск · S · M1 · на устройствах ✅ 3/132
- 🟡 [**UI-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1163) Инбокс «Нужна проверка» и «Исправить матч» · M · M2 · на устройствах ✅ 1/70
- 🟡 [**UI-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1167) OSD плеера · L · M1 · на устройствах ✅ 0/1
- 🟡 [**UI-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1171) Панели дорожек и субтитров · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1175) Профили и родительский контроль · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1179) Настройки и «О программе» · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1183) Экран «Состояние» (диагностика) · S · M1 · на устройствах ✅ 2/56
- 🟡 [**UI-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1187) Экран загрузок [P1] · M · M4 · на устройствах ✅ 0/299
- 🟡 [**UI-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1191) Pairing по QR и коду · M · M3 · нет строк в каталоге проверок
- 🟡 [**UI-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1195) Локализация ru и en · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-023**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1199) Исправить баги со скриншотов дизайна 2026-11-14 · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-024**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1203) Приложение на Rust-ядре: медиатека, сканер, поиск, прогресс через `pa_core` · L · M2 · нет строк в каталоге проверок
- 🟡 [**UI-021**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1207) Доступность · M · M1 · нет строк в каталоге проверок
- ⚪ [**UI-022**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1211) Особенности платформ · M · M1
- 🟡 [**UI-025**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1216) Личные медиа: своя медиатека без распознавания · L · M3 · нет строк в каталоге проверок
- 🟡 [**UI-026**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1220) Внутренние баннеры уведомлений · M · M3 · нет строк в каталоге проверок
- 🟡 [**UI-027**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1224) Ввод текста на ТВ с телефона · M · M3 · на устройствах ✅ 0/18
- 🟡 [**UI-028**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1229) Простое добавление сетевой папки SMB · M · M3 · нет строк в каталоге проверок
- 🟡 [**UI-029**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1233) SMB на Windows и «Назад» в мастере добавления источника · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-030**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1237) SMB: вход, когда сервер не отдаёт список общих папок · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-031**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1241) SMB: сервер не показывает общие папки — ввести имя самому · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-032**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1245) Личные медиа: превью-кадры вместо плиток · M · M3 · нет строк в каталоге проверок
- 🟡 [**UI-033**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1249) Личные медиа: продолжение просмотра внутри библиотеки · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-034**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1253) Личные медиа: без выбора типа, «Перенести в Личное» у папки, отметка в списке источников · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-035**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1258) Файлы как в Nextcloud: загрузка с телефона, перенос, папки · L · M3 · нет строк в каталоге проверок
- ⚪ [**UI-036**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1263) Трейлеры: видео-баннер в карточке, на весь экран по «вверх» на пульте · M · M3
- 🔵 [**UI-054**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1270) Онлайн-трейлер внутри приложения на Linux, Windows и Kinolune OS · S · M10 · [#817](https://github.com/DenisHumen/kinolune/pull/817) черновик
- 🟡 [**UI-037**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1274) Просмотренность на кадрах серий и постерах: резкая и размытая части · M · M3 · на устройствах ✅ 0/14
- ⚪ [**UI-038**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1279) iOS и iPadOS: раннер Flutter-приложения, Files и ссылки · M · M5
- 🔵 [**UI-039**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1285) Загрузка файлов через браузер (web-upload) [P1] · M · M5 · [#819](https://github.com/DenisHumen/kinolune/pull/819) черновик
- ⚪ [**UI-040**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1289) Виджеты «Продолжить просмотр» [P2] · M · M5
- 🟡 [**UI-041**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1293) Настройки: обычные и расширенные · M · M10 · на устройствах ✅ 5/969
- 🟡 [**UI-042**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1297) Первый запуск в три шага · M · M10 · на устройствах ✅ 7/168
- 🟡 [**UI-043**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1301) Тихое распознавание · S · M10 · на устройствах ✅ 0/7
- 🟡 [**UI-044**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1305) Понятные ошибки и «Всё ли в порядке» · M · M10 · на устройствах ✅ 0/42
- 🟡 [**UI-045**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1309) Общий и голосовой поиск · M · M10 · на устройствах ✅ 3/132
- 🟡 [**UI-046**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1313) Новое устройство по QR — главный способ · M · M10 · на устройствах ✅ 0/36
- 🟡 [**UI-047**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1317) Режим «просто смотреть» · S · M10 · на устройствах ✅ 0/28
- 🟡 [**UI-049**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1325) Отметить просмотренные серии · S · M3 · на устройствах ✅ 0/7
- 🟡 [**UI-052**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1329) Украинский язык интерфейса · M · M3 · на устройствах ✅ 0/7
- 🟡 [**UI-053**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1333) Индикатор доступности и предупреждение о синхронизации · M · M10 · на устройствах ✅ 0/74
- ⚪ [**UI-050**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1338) Пульт в «островке» iPhone (Dynamic Island и Live Activity) · M · M10
- ⚪ [**UI-051**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1350) Пульт в «островке» MacBook (вырез экрана и строка меню) · M · M10
- 🟡 [**UI-055**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1354) Серии сезона одной строкой: стрелки на компьютере, свайп на телефоне, пульт на ТВ · M · M10 · на устройствах ✅ 0/7
- 🟡 [**UI-056**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1364) Общая длительность и «осталось» у сериала, сезона и фильма · S · M10 · нет строк в каталоге проверок
- 🟡 [**UI-057**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1380) Онгоинги: когда выйдет следующая серия · M · M10 · на устройствах ✅ 0/21
- ⚪ [**UI-058**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1384) Первый запуск: «У меня ещё нет сервера» — как поставить серверную часть · M · M10
- 🟡 [**UI-060**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1388) Фокус клавиатуры и пульта в длинных ленивых списках · S · M1 · нет строк в каталоге проверок
- 🟡 [**UI-061**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1392) Крупный шрифт 200 % на остальных экранах · M · M1 · на устройствах ✅ 0/7
- 🟡 [**UI-062**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1397) Тактильная отдача на телефонах · M · M10 · на устройствах ✅ 0/16
- 🟡 [**UI-059**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1403) Linux: дерево доступности для Orca · S · M1 · на устройствах ✅ 0/7
- ⚪ [**UI-063**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1408) Меню по долгому нажатию на карточку: превью, размытый фон, вибро-отдача (как на iPhone) · M · M10
- 🟡 [**UI-064**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1425) Понятный статус «Устройство не в семье» у синхронизации через папку и «Аккаунт AniDB» своего сервера · S · M10 · на устройствах ✅ 0/70
- ⚪ [**UI-065**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1429) Звуки интерфейса на ТВ · M · M10
- ⚪ [**UI-066**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1433) Карточка сериала: у каждого сезона свои постер и фон · S · M10
- ⚪ [**UI-067**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1437) [P2] Кэш трейлеров: трейлер сразу играет вверху карточки и удаляется вместе с медиа · M · M10
- 🟡 [**UI-068**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1442) [P1] Просмотренное приглушено: карточки посмотренных фильмов и сериалов чуть серее — на всех устройствах · S · M10 · на устройствах ✅ 0/14
- 🟡 [**UI-069**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1446) Просмотренное — в конец списков (по выбору) · S · M10 · на устройствах ✅ 0/14
- 🟡 [**TV-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1452) Каркас tvOS-приложения на SwiftUI · S · M0 · нет строк в каталоге проверок
- ⚪ [**TV-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1456) Фокус-движок для Android TV во Flutter · L · M1
- 🔵 [**TV-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1462) TV-плотность компонентов · M · M1 · [#818](https://github.com/DenisHumen/kinolune/pull/818) черновик
- ⚪ [**TV-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1466) Специфика Android TV и производительность · M · M1
- ⚪ [**TV-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1470) Режим Big Picture на десктопе · M · M4
- 🟡 [**TV-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1474) tvOS: хранилище и навигационный каркас · M · M5 · нет строк в каталоге проверок
- ⚪ [**TV-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1479) tvOS: Главная, сетка и Detail · L · M5
- ⚪ [**TV-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1484) tvOS: источники и pairing с iPhone · M · M5
- 🟡 [**TV-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1489) tvOS: OSD плеера поверх AlphaPlayerKit · L · M5 · нет строк в каталоге проверок
- ⚪ [**TV-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1494) tvOS: Top Shelf и иконки · M · M5
- 🟡 [**TV-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1499) tvOS: профили, родительский контроль, настройки, «Состояние» · M · M5 · нет строк в каталоге проверок
- ⚪ [**TV-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1504) tvOS: раздел Twitch · L · M7
- ⚪ [**TV-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1508) tvOS: раздел «Музыка» · M · M6
- ⚪ [**TV-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1512) tvOS: баннеры уведомлений в приложении · S · M5
- ⚪ [**TV-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1532) [P1] tvOS: карточка медиа по образцу лучших сервисов — коротко, с оценками, серии видны сразу · M · M5
- ⚪ [**TV-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1537) tvOS: приглушать просмотренное и просмотренное в конец списка · S · M10
- 🟡 [**DSN-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2241) Инструмент и структура `design/` · S · M0 · нет строк в каталоге проверок
- 🟡 [**DSN-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2245) Токены W3C DTCG · M · M0 · нет строк в каталоге проверок
- 🟡 [**DSN-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2249) Пайплайн Style Dictionary и контраст-линт · S · M0 · нет строк в каталоге проверок
- 🟡 [**DSN-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2253) Набор иконок и конвейер · M · M1 · нет строк в каталоге проверок
- 🟡 [**DSN-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2257) Шрифты · S · M1 · нет строк в каталоге проверок
- 🟡 [**DSN-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2261) Бренд, иконки приложения, плейсхолдеры · L · M5 · нет строк в каталоге проверок
- 🟡 [**DSN-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2266) Иконки источников и сервисов · S · M4 · на устройствах ✅ 0/14
- ⚪ [**DSN-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2271) Макеты: TV как референс · L · M1
- ⚪ [**DSN-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2275) Макеты: музыка и Twitch · M · M6
- ⚪ [**DSN-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2279) Спецификация компонентов · M · M1
- ⚪ [**DSN-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2283) [M9] Полировка фокуса и параллакса · M · M9
- ⚪ [**DSN-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2287) [M9] Материалы Glass и Liquid Glass, динамический акцент · L · M9
- 🟡 [**DSN-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2293) [M9] Движение (motion) · M · M9 · на устройствах ✅ 0/7
- ⚪ [**DSN-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2299) Скриншоты для сторов · M · M10
- ⚪ [**DSN-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2303) [M9] Аудит визуальной консистентности · M · M9
- 🟡 [**DSN-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2307) Бренд: Apple-слои, MSIX, AppStream и иллюстрации пустых состояний · M · M5 · нет строк в каталоге проверок
- ⚪ [**DSN-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2312) Дизайн v2: концепция «одной умной главной» (уровень Netflix/Crunchyroll) · L · M10
- ⚪ [**DSN-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2316) Локальные рекомендации и изучение интересов · L · M10
- ⚪ [**DSN-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2320) Трейлеры: автопоиск, превью на карточке и внутри, выбор языка · M · M10
- ⚪ [**DSN-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2324) Реализация главной v2 во Flutter · L · M10
- ⚪ [**DSN-021**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2329) Полировка v2: анимации, переходы, пустые состояния, доступность · M · M10
- ⚪ [**DSN-022**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2334) Kinolune OS в духе экосистемы Apple: направление и макеты (делать последним) · M · M10
- ⚪ [**DSN-023**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2338) Kinolune OS в духе Apple: тема в образе · L · M10
- 🟡 [**DSN-024**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2342) Задел редизайна в ядре: материал «жидкое стекло» и его токены · M · M9 · нет строк в каталоге проверок
- 🟡 [**DSN-025**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2347) Задел редизайна в ядре: токены и примитивы движения · M · M9 · нет строк в каталоге проверок
- 🟡 [**DSN-026**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2352) Задел редизайна в ядре: API карточки с наведением и окошком-превью · M · M9 · нет строк в каталоге проверок
- 🟡 [**DSN-027**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2357) [M9] Логотип v2 в стиле Apple: иконки приложений и контейнера · M · M9 · нет строк в каталоге проверок
- 🟡 [**DSN-028**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2362) Редизайн: интуитивность как обязательный критерий приёмки · S · M10 · нет строк в каталоге проверок
- ⚪ [**DSN-029**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2367) Редизайн меню настроек: просто, логично, красиво · L · M10
- ⚪ [**DSN-031**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2373) «Уменьшить прозрачность» как в системе: iOS, iPadOS, macOS, Windows · S · M10
- 🟡 [**DSN-032**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2379) «Новое в медиатеке» — баннер с картинкой, описанием, оценками и числом серий · M · M10 · на устройствах ✅ 0/19
- 🟡 [**DSN-033**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2385) «Продолжить просмотр»: карточка записи Twitch читаема, кадры не разрезаны, время не дублируется · M · M10 · на устройствах ✅ 0/14
- 🟡 [**DSN-034**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2391) Стекло дорого, а не дёшево: новый рецепт `PaGlass`; плашка обновления без чёрных краёв, «Что нового» разворачивается плавно · M · M10 · на устройствах ✅ 0/27
- 🟡 [**DSN-035**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2397) Боковое меню компактное, как на macOS и iPadOS · M · M10 · на устройствах ✅ 0/6
- ⚪ [**DSN-036**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2402) Палитра «Графит и серебро» — на выбор владельцу рядом с №12 · M · M10
- 🟡 [**DSN-037**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2408) Окошко превью при наведении: лента кадров из медиа · M · M10 · на устройствах ✅ 0/7
- 🟡 [**DSN-038**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2414) Страница фильма и сериала: кнопки сгруппированы, ничего не убрано · M · M10 · на устройствах ✅ 0/25
- 🟡 [**DSN-039**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2420) Вкладки-капсулы: «жидкий пузырь» перетекает на соседнюю вкладку · M · M10 · на устройствах ✅ 0/7
- 🟡 [**DSN-040**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2426) Картинка на Главной и странице медиа на всю ширину, узкий кадр дорисовывается цветом · M · M10 · на устройствах ✅ 0/7
- 🟡 [**DSN-030**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2432) [P1] Редизайн v2 — день 2026-12-09, дальше всё новое только в новом стиле · L · M10 · на устройствах ✅ 0/56
- ⚪ [**DSN-041**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2441) Экран Kinolune+ (пейволл) в стиле v2 · S · M10
- ⚪ [**DSN-042**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2445) Спокойные ошибки в мастерах источников и сервера · S · M10

</details>

<details><summary><b>Синхронизация и сервер</b> <code>▓▓▓▓▓▓▓▓░░ 79% (37/47)</code> · ⚪ 9 · 🔵 1 · 🟡 37 · ✅ 0</summary>

_SYNC, SRV_

- 🟡 [**SYNC-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1543) `pa-sync`: модель, HLC, LWW и outbox · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1547) Протокол синхронизации · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1551) Эфемерная сессия воспроизведения · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1555) Сопоставление медиа между устройствами · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1559) Pairing устройств («семья устройств») · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1563) P2P-транспорт в LAN и выбор хаба · L · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1567) Синхронизация через хранилище · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1572) Хаб синхронизации на сервере · M · M4 · нет строк в каталоге проверок
- 🟡 [**SYNC-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1576) Профили в синхронизации · S · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1580) Синхронизация списка источников [P1] · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1584) Trakt [P1] · M · M3 · на устройствах ✅ 0/84
- 🟡 [**SYNC-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1588) Тесты сходимости и задержки handoff · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1592) Синхронизация категорий, тегов и оценок · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1596) Прогресс каждую секунду и мгновенная синхронизация · M · M10 · на устройствах ✅ 0/21
- 🟡 [**SYNC-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1600) Семья без настройки · M · M10 · на устройствах ✅ 0/70
- ⚪ [**SYNC-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1605) Кластерная синхронизация серверов (эпик) · L · M4
- 🟡 [**SYNC-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1609) Журнал каждого узла и векторы версий · M · M4 · нет строк в каталоге проверок
- 🟡 [**SYNC-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1613) Устойчивость к разным часам на узлах · M · M4 · на устройствах ✅ 0/21
- ⚪ [**SYNC-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1617) Состав кластера, новый узел и сборка мусора · L · M4
- ⚪ [**SYNC-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1622) Хаос-тесты кластера · M · M4
- 🔵 [**SYNC-021**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1626) Настройки интерфейса синхронизируются между устройствами профиля · M · M10 · [#803](https://github.com/DenisHumen/kinolune/pull/803)
- 🟡 [**SRV-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1633) Каркас сервера · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1637) OpenAPI и контрактные тесты · S · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1641) Аутентификация и pairing клиентов · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1645) TLS и mDNS-анонс · S · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1649) Библиотеки на сервере · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-024**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1653) AniDB UDP и trickplay на сервере · M · M4 · на устройствах ✅ 0/74
- 🟡 [**SRV-025**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1657) Одна библиотека нескольких серверов в приложении · M · M4 · на устройствах ✅ 5/49
- 🟡 [**SRV-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1661) Media API и клиент своего сервера в ядре · L · M4 · на устройствах ✅ 0/78
- 🟡 [**SRV-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1667) Direct play · S · M4 · на устройствах ✅ 0/78
- 🟡 [**SRV-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1671) Транскод-менеджер · L · M4 · на устройствах ✅ 0/78
- ⚪ [**SRV-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1676) HW-ускорение и тон-маппинг · L · M4
- ⚪ [**SRV-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1681) Remux для AVPlayer и транскод аудио · M · M4
- 🟡 [**SRV-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1686) API задач и события WebSocket · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1690) «Оптимизировать для загрузки» [P1] · S · M4 · на устройствах ✅ 0/7
- ⚪ [**SRV-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1694) Удалённый доступ через iroh · L · M4
- ⚪ [**SRV-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1701) Веб-админка сервера · L · M4
- 🟡 [**SRV-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1706) Сервер одной командой: служба, зависимости, Docker · M · M4 · на устройствах ✅ 6/104
- 🟡 [**SRV-021**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1710) Настройка сервера из приложения: найти, подключить, выбрать папки · L · M4 · на устройствах ✅ 6/84
- 🟡 [**SRV-022**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1714) Несколько серверов — одна библиотека, все равны (федерация) · L · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-023**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1718) «Найден новый сервер — нажмите, чтобы настроить» (даже если приложение не запущено) · L · M4 · на устройствах ✅ 0/20
- 🟡 [**SRV-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1729) Хранилище и retention на сервере · M · M4 · нет строк в каталоге проверок
- ⚪ [**SRV-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1734) [full] Twitch-задачи на сервере · M · M7
- 🟡 [**SRV-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1740) Нагрузочные тесты и безопасность сервера · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1745) Сборки сервера · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1750) Сервер сообщает «идёт просмотр» (для обновлений ОС) · S · M8 · нет строк в каталоге проверок
- ⚪ [**SRV-026**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1754) [P1] Установка сервера, понятная новичку: одна команда — и дальше всё в веб-мастере · L · M4

</details>

<details><summary><b>Музыка</b> <code>▓▓▓▓▓▓▓░░░ 68% (13/19)</code> · ⚪ 6 · 🔵 0 · 🟡 13 · ✅ 0</summary>

_MUS_

- 🟡 [**MUS-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1761) Музыкальная библиотека: схема и скан тегов · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1765) Воспроизведение v1 через libmpv в аудиорежиме · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1769) Очередь и плейлисты · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1773) UI музыкальной библиотеки · L · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1777) Now Playing и мини-плеер · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1781) Тексты песен · M · M6 · на устройствах ✅ 0/49
- ⚪ [**MUS-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1785) Системная интеграция аудио · M · M6
- 🟡 [**MUS-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1789) Свой аудиодвижок `pa-audio` · L · M6 · нет строк в каталоге проверок
- ⚪ [**MUS-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1794) Bit-perfect вывод · L · M6
- ⚪ [**MUS-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1798) DSD · M · M6
- ⚪ [**MUS-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1802) Обёртки `pa-audio` для систем · M · M6
- 🟡 [**MUS-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1806) Музыка из Plex, Jellyfin и Subsonic, офлайн-альбомы [P1] · M · M6 · на устройствах ✅ 0/7
- ⚪ [**MUS-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1811) Android Auto [P2] · M · M10
- ⚪ [**MUS-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1815) CarPlay Audio [P2] · M · M10
- 🟡 [**MUS-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1819) Продолжение музыки на другом устройстве, скробблинг, эквалайзер [P1/P2] · M · M6 · на устройствах ✅ 0/63
- 🟡 [**MUS-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1823) Аудиорежим MPVKit на Apple (`AudioKit`) · S · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1827) Распознавание музыки по звуку (AcoustID/Chromaprint) · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1831) Аудиокниги: медиатека и плеер · L · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1835) Аудиокниги: распознавание и метаданные · M · M6 · нет строк в каталоге проверок

</details>

<details><summary><b>Twitch</b> <code>▓▓▓▓▓▓▓▓▓░ 86% (44/51)</code> · ⚪ 5 · 🔵 2 · 🟡 44 · ✅ 0</summary>

_TWI_

- 🟡 [**TWI-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1846) `pa-twitch`: клиент Helix · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1850) Вход через Device Code Flow · M · M7 · нет строк в каталоге проверок
- ⚪ [**TWI-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1854) Прототип режима «без логина» · M · M7
- 🟡 [**TWI-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1860) Воспроизведение: GQL → usher и удалённый конфиг · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1864) Запасной режим: официальный embed · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1868) Live: низкая задержка и реклама «как есть» · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1872) Модель данных Twitch в библиотеке · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1876) Главы и категории VOD · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1880) Уведомления «X в эфире» без облака · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1884) Live-чат: абстракция ChatSource · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1888) Эмоуты и бейджи · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1892) Отрисовка чата · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1896) UI раздела Twitch (Flutter) и брендинг · L · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1900) Плеер Twitch · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1904) Ключи синхронизации и выбор источника · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1911) [full] Чат-replay VOD онлайн · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1915) [full] Загрузчик VOD · L · M7 · на устройствах ✅ 0/5
- 🟡 [**TWI-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1919) [full] Запись live · L · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1924) [full] Хранилище, имена файлов, импорт, правила записи · M · M7 · нет строк в каталоге проверок
- ⚪ [**TWI-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1928) Канареечный тест Twitch в nightly CI · S · M7
- 🔵 [**TWI-021**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1934) Twitch на Android TV · M · M7 · [#812](https://github.com/DenisHumen/kinolune/pull/812) черновик
- 🟡 [**TWI-022**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1939) Мультипросмотр 2–4 стримов [P2] · M · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-023**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1943) Сторонние эмоуты 7TV, BetterTTV, FFZ в чате · M · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-024**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1947) Фильтры и ввод в чате · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-025**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1951) [full] Live DVR по окну плейлиста и «Смотреть с начала эфира» · M · M7 · на устройствах ✅ 0/5
- 🟡 [**TWI-026**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1955) [full] Архив стримов как сериал: стример → игра → части · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-027**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1959) Быстрый переход по стриму: «Пропустить болтовню» · S · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-028**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1963) [full] Сохранение «всё вместе»: видео, чат, игра, метаданные · M · M7 · на устройствах ✅ 0/7
- 🟡 [**TWI-029**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1967) Официальный плеер Twitch на Windows и Linux · M · M10 · на устройствах ✅ 0/1482
- 🟡 [**TWI-030**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1971) [full] Включить нативный плеер Twitch через подписанный конфиг · S · M10 · нет строк в каталоге проверок
- ⚪ [**TWI-031**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1975) Эпик: Twitch — полноценный клиент (запрос владельца 2026-11-25) · L · M10
- 🟡 [**TWI-032**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1980) Аватар и имя аккаунта Twitch в приложении · S · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-033**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1984) Фоллов и отписка из приложения · S · M10 · на устройствах ✅ 0/35
- 🟡 [**TWI-034**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1989) Обзор Twitch: категории, эфиры в категории, поиск стримеров · M · M10 · на устройствах ✅ 0/92
- 🟡 [**TWI-035**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1993) [full] Кнопка «Записать» в эфире и готовая запись по окончании · S · M10 · на устройствах ✅ 0/30
- ⚪ [**TWI-036**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1997) Страница канала целиком: эфир, записи, клипы, расписание, о канале · M · M10
- ⚪ [**TWI-037**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2003) «Ссылки канала»: панели под стримом (баннеры и ссылки) · M · M10
- 🔵 [**TWI-038**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2010) Чат на телефоне, пока эфир идёт на ТВ или компьютере · M · M10 · [#811](https://github.com/DenisHumen/kinolune/pull/811) черновик
- 🟡 [**TWI-039**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2014) Пузырь «Отправлено» с игривой анимацией · S · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-040**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2024) Клип из приложения · S · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-041**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2028) Чат рядом со встроенным плеером Twitch · M · M10 · на устройствах ✅ 0/5
- 🟡 [**TWI-042**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2032) Главы записей Twitch из GQL в плеере · S · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-043**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2037) Свежие превью эфиров при каждом открытии вкладки · S · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-044**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2042) Число зрителей везде: живое обновление и плавная «прокрутка» цифр · M · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-045**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2046) Вход в Twitch на всех своих устройствах (E2E через синхронизацию семьи) · M · M10 · на устройствах ✅ 0/14
- 🟡 [**TWI-046**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2051) «Сейчас в эфире» сверху главной приложения · M · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-047**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2056) Боковая панель фолловов с эфирами (как у Twitch на компьютере) · S · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-048**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2061) Низкая задержка: индикатор отставания и «Догнать эфир» · S · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-049**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2065) Удобный чат: ответы, упоминания, карточка зрителя, пауза прокрутки · M · M10 · на устройствах ✅ 0/51
- 🟡 [**TWI-050**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2070) Уведомления «в эфире» с кадром и кнопкой «Смотреть» · S · M10 · на устройствах ✅ 0/6
- 🟡 [**TWI-051**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2075) Мини-плеер эфира при переходах по приложению · M · M10 · на устройствах ✅ 0/41

</details>

<details><summary><b>Дистрибутив</b> <code>▓▓▓░░░░░░░ 33% (11/33)</code> · ⚪ 22 · 🔵 0 · 🟡 11 · ✅ 0</summary>

_DIST_

- 🟡 [**DIST-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2085) Прототип образа · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2089) Сборка образа в CI и политика подписи · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2093) Брендинг ОС · S · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2097) Установщик: обнаружение дисков (Go) · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2101) Установщик: разметка, `bootc install`, конфигурация, файл ответов · L · M8 · нет строк в каталоге проверок
- ⚪ [**DIST-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2105) Установщик: TUI (bubbletea) · M · M8
- 🟡 [**DIST-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2109) Live-ISO · M · M8 · нет строк в каталоге проверок
- ⚪ [**DIST-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2113) QEMU-тесты установки в CI · M · M8
- 🟡 [**DIST-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2117) `alpha-updated`: агент обновлений · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2121) Снапшоты `/var` и откат состояния · M · M8 · на устройствах ✅ 0/5
- ⚪ [**DIST-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2126) greenboot и тесты обновления и отката · M · M8
- ⚪ [**DIST-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2130) Каналы и поэтапная раскатка · M · M8
- 🟡 [**DIST-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2134) `alpha-admin`: бэкенд (Go) · L · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2138) `alpha-admin`: веб-интерфейс · L · M8 · на устройствах ✅ 0/36
- ⚪ [**DIST-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2142) Сервис хранилища и мастер пулов · L · M8
- ⚪ [**DIST-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2146) Обслуживание и уведомления · M · M8
- ⚪ [**DIST-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2150) Мастер замены диска · M · M8
- ⚪ [**DIST-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2154) Samba, пользователи и firewall · M · M8
- ⚪ [**DIST-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2159) Медиасервер в образе и VAAPI · M · M8
- ⚪ [**DIST-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2163) Вариант образа с NVIDIA [фаза 2] · L · M8
- ⚪ [**DIST-021**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2167) Веб-установщик для NAS без монитора [фаза 2] · M · M10
- ⚪ [**DIST-022**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2171) LUKS2 + TPM2 [фаза 2] · M · M10
- ⚪ [**DIST-023**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2175) Режим «Медиа-архив»: mergerfs + SnapRAID [фаза 2] · M · M10
- ⚪ [**DIST-024**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2179) Хостинг ISO · S · M8
- ⚪ [**DIST-025**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2183) (owner) Раннер с реальным железом · M · M8 · владелец
- ⚪ [**DIST-026**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2187) Переход на новую major-версию Fedora (45 → 46) · M · M10
- ⚪ [**DIST-027**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2191) Бэкапы и снапшоты пулов [P2] · L · M10
- 🟡 [**DIST-032**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2214) Wi-Fi и сеть прямо с главной · M · M8 · на устройствах ✅ 0/34
- ⚪ [**DIST-033**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2218) Сервер Kinolune: настройка с телефона в пару нажатий · M · M10
- ⚪ [**DIST-034**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2222) Установщик: подробный прогресс каждого шага (как в pacman) · M · M8
- ⚪ [**DIST-035**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2226) Обновления Kinolune OS из клиентского приложения · M · M8
- ⚪ [**DIST-036**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2230) Обновления ОС с экрана без пароля: уведомление и меню «Обновить» · M · M10
- ⚪ [**DIST-037**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2234) Загрузка и установка обновления: логотип и аккуратная полоса вместо отладочного текста · M · M10

</details>

<details><summary><b>Сборка и релизы</b> <code>▓▓▓▓▓░░░░░ 51% (29/57)</code> · ⚪ 28 · 🔵 0 · 🟡 8 · ✅ 21</summary>

_PKG, CI, REPO_

- ✅ [**REPO-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L227) Каркас монорепо · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L231) LICENSE, SPDX-заголовки и REUSE · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L235) CONTRIBUTING, CODE_OF_CONDUCT, SECURITY · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L239) DCO-проверка и линт заголовка PR · S · M0 · проверка на устройстве не нужна
- ⚪ [**REPO-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L243) (owner) CODEOWNERS, rulesets и окружения · S · M0 · владелец
- ✅ [**REPO-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L247) Шаблоны issue и PR, метки как код · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L251) AGENTS.md и CLAUDE.md для агентов · S · M0 · проверка на устройстве не нужна
- ⚪ [**REPO-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L255) Закрепить toolchain, `just bootstrap`, Dev Container · M · M0
- ✅ [**REPO-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L259) Политика секретов · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L263) release-please (manifest mode) · S · M0 · проверка на устройстве не нужна
- ⚪ [**REPO-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L268) (owner) Подготовка и переключение репо в публичный режим · S · M0 · владелец
- ✅ [**REPO-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L272) Инструменты ROADMAP: `just roadmap lint` и `just roadmap next` · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L276) Dependabot или Renovate · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L280) Аккуратная структура репозитория · M · M10 · проверка на устройстве не нужна
- ✅ [**REPO-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L284) Живая страница прогресса в ветке `progress` · M · M0 · проверка на устройстве не нужна
- ✅ [**REPO-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L288) Занять задачу одной командой: `just roadmap claim &lt;ID&gt;` · S · M0 · проверка на устройстве не нужна
- ✅ [**CI-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L296) `rust.yml`: fmt, clippy, nextest · S · M0 · проверка на устройстве не нужна
- ✅ [**CI-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L300) Безопасный CI для PR из форков · S · M0 · проверка на устройстве не нужна
- ✅ [**CI-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L304) `cargo deny` и `cargo audit` · S · M0 · проверка на устройстве не нужна
- ⚪ [**CI-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L308) Матрица Rust-таргетов и sccache · M · M0
- ⚪ [**CI-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L312) `flutter.yml` · M · M0
- ⚪ [**CI-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L316) `android.yml`: нативные модули и эмулятор · M · M1
- ⚪ [**CI-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L320) `apple.yml` на macOS-runner · M · M0
- ✅ [**CI-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L324) Кэш и раздача артефактов FFmpeg и libmpv · S · M1 · проверка на устройстве не нужна
- ⚪ [**CI-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L328) Golden-скриншоты Flutter по плотностям · S · M1
- ⚪ [**CI-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L332) Eval распознавания на каждый PR · S · M2
- ⚪ [**CI-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L336) Nightly и релизный пайплайн · M · M1
- ✅ [**CI-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L340) Сетевые интеграционные тесты · M · M1 · проверка на устройстве не нужна
- ✅ [**CI-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L345) Gradle в CI без падений на HTTP 429 от Maven Central · S · M0 · проверка на устройстве не нужна
- ✅ [**CI-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L349) Быстрый CI на PR и экономия токенов агентов на тестах · M · M0 · проверка на устройстве не нужна
- ✅ [**CI-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L354) Дешёвые проверки PR (DCO, заголовок, Roadmap, Hygiene, Legal) на draft-PR · S · M0 · проверка на устройстве не нужна
- ⚪ [**PKG-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2451) Раскладка артефактов, подписи и `releases.json` · S · M1
- ⚪ [**PKG-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2457) Linux: AppImage, deb, rpm · M · M1
- ⚪ [**PKG-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2462) Flathub · M · M10
- ⚪ [**PKG-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2466) AUR · S · M10
- ⚪ [**PKG-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2470) Windows: установщик, автообновление, подпись · M · M1
- ⚪ [**PKG-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2474) winget · S · M10
- ⚪ [**PKG-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2478) [store] Microsoft Store · M · M10
- ⚪ [**PKG-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2482) macOS: DMG, нотаризация, обновления, Homebrew · M · M5
- ⚪ [**PKG-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2486) Android: APK в GitHub Releases · S · M1
- ⚪ [**PKG-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2490) F-Droid · L · M10
- ⚪ [**PKG-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2494) (owner) [store] Google Play · L · M10 · владелец
- ⚪ [**PKG-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2498) (owner) Apple Developer Program и конвейер TestFlight · M · M5 · владелец
- ⚪ [**PKG-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2502) Пакет для ревью App Store · M · M10
- ⚪ [**PKG-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2506) Матрица флейворов store и full по каналам · S · M1
- ⚪ [**PKG-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2510) [store] Чаевые через IAP или удаление экрана донатов · M · M10
- ⚪ [**PKG-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2514) Пакет соответствия LGPL · M · M1
- ⚪ [**PKG-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2518) Автообновление десктопа: каналы и UX · M · M5
- 🟡 [**PKG-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2522) Обновление из приложения (full-флейвор) · M · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2526) macOS: неподписанная сборка приложения в GitHub Releases · M · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2530) Windows: портативная сборка приложения в GitHub Releases · M · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-021**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2534) macOS: падение при старте видео (CoreAudio, alpha.11) и проверка воспроизведения в CI · S · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-022**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2539) Установщик Windows и автообновление на Windows, macOS и Linux · M · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-023**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2543) Репозитории APT и DNF: установка из терминала и обновление через `apt upgrade` / `dnf upgrade` · M · M8 · нет строк в каталоге проверок
- 🟡 [**PKG-024**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2548) Тихие обновления · S · M10 · на устройствах ✅ 0/16
- 🟡 [**PKG-025**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2552) Предрелизная проверка сборки на сервере сборки · M · M10 · нет строк в каталоге проверок
- ⚪ [**PKG-026**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2556) Сборка для Linux на ARM (aarch64) · M · M10

</details>

<details><summary><b>Качество и тесты</b> <code>▓▓▓▓▓▓░░░░ 55% (11/20)</code> · ⚪ 9 · 🔵 0 · 🟡 3 · ✅ 8</summary>

_QA_

- ✅ [**QA-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2564) Тест-стратегия · S · M0 · проверка на устройстве не нужна
- 🟡 [**QA-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2568) Тестовые медиа-сэмплы · M · M0 · на устройствах ✅ 0/2
- ⚪ [**QA-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2572) Матрица воспроизведения (smoke) · M · M1
- ⚪ [**QA-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2576) E2E-тесты Flutter · M · M1
- ✅ [**QA-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2580) Фаззинг · M · M3 · проверка на устройстве не нужна
- ✅ [**QA-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2585) Бюджеты производительности UI · M · M1 · проверка на устройстве не нужна
- 🟡 [**QA-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2589) Тесты на плохой сети · M · M1 · на устройствах ✅ 0/7
- ⚪ [**QA-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2593) Релизный чек-лист · S · M1
- 🟡 [**QA-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2597) Аудит доступности и локализации · M · M1 · на устройствах ✅ 0/14
- ✅ [**QA-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2601) Модель угроз и ревью безопасности · M · M4 · проверка на устройстве не нужна
- ⚪ [**QA-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2605) (owner) Лаборатория устройств и бета-программа · M · M1 · владелец
- ⚪ [**QA-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2609) Отчёты об ошибках от пользователей по кнопке (после редизайна) · M · M10
- ⚪ [**QA-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2613) (owner) Дежурный агент по почте: исправление ошибок из отчётов · S · M10 · владелец
- ✅ [**QA-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2618) Каталог проверок: все кнопки, меню и функции на всех платформах · M · M3 · проверка на устройстве не нужна
- ✅ [**QA-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2622) Исправления по каталогу проверок · M · M3 · проверка на устройстве не нужна
- ✅ [**QA-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2626) Живые e2e-тесты: настоящее приложение, сеть и SMB · M · M10 · проверка на устройстве не нужна
- ✅ [**QA-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2631) Живые тесты на Windows: настоящее установленное приложение · M · M10 · проверка на устройстве не нужна
- ⚪ [**QA-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2636) Живые тесты на macOS: настоящее приложение, захват экрана и клики · M · M10
- ⚪ [**QA-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2641) Живые тесты на симуляторе iPhone и iPad · M · M10
- ⚪ [**QA-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2646) (owner) Проход с экранными чтецами на устройствах · M · M1 · владелец

</details>

<details><summary><b>Документы и право</b> <code>▓▓▓▓░░░░░░ 44% (18/41)</code> · ⚪ 23 · 🔵 0 · 🟡 0 · ✅ 18</summary>

_DOC, LEGAL, COMM, DEC_

- ✅ [**DEC-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L135) (owner) Сделать `DenisHumen/kinolune` публичным; решить судьбу `project_alpha-releases` · S · M0 · проверка на устройстве не нужна
- ✅ [**DEC-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L139) (owner) Лицензия кода: MPL-2.0 (рекомендация) или GPL-3.0 · S · M0 · проверка на устройстве не нужна
- ✅ [**DEC-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L143) (owner) Донаты в store-сборках: без ссылок или «чаевые» через IAP · S · M5 · проверка на устройстве не нужна
- ✅ [**DEC-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L147) (owner) Название и бренд продукта (и имя NAS-ОС) · S · M1 · проверка на устройстве не нужна
- ✅ [**DEC-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L151) (owner) Юридическая позиция по кодекам (H.264/HEVC/AAC, RPM Fusion, своя сборка FFmpeg на сервере) · S · M4 · проверка на устройстве не нужна
- ✅ [**DEC-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L155) (owner) Twitch без логина: публичные данные через GQL или только вход через Device Code Flow · S · M7 · проверка на устройстве не нужна
- ⚪ [**DEC-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L159) (owner) Аккаунты и юрисдикция: Apple Developer, Google Play, SignPath, Microsoft Store · S · M1 · владелец
- ✅ [**DEC-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L163) (owner) Ключ TMDB в открытом коде: встроенный ключ проекта по умолчанию или обязательный свой ключ · S · M2 · проверка на устройстве не нужна
- ⚪ [**DEC-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L212) (owner) Референс дизайна сайта и VPS для сайта-визитки · S · M10 · владелец
- ⚪ [**DEC-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L216) (owner) Железо для Kinolune OS: управление и своё устройство · S · M10 · владелец
- ✅ [**DOC-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2681) Базовый набор ADR · M · M0 · проверка на устройстве не нужна
- ⚪ [**DOC-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2685) Настройка среды разработчика · S · M0
- ✅ [**DOC-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2689) Обзор архитектуры · M · M1 · проверка на устройстве не нужна
- ✅ [**DOC-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2693) Документация API · S · M4 · проверка на устройстве не нужна
- ✅ [**DOC-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2698) Пользовательская документация: приложение · M · M1 · проверка на устройстве не нужна
- ⚪ [**DOC-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2702) Пользовательская документация: сервер · M · M4
- ⚪ [**DOC-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2706) Пользовательская документация: NAS-ОС · M · M8
- ⚪ [**DOC-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2710) Пользовательская документация: Twitch и музыка · S · M7
- ⚪ [**DOC-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2715) Runbooks · M · M7
- ⚪ [**DOC-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2719) Отчёт о качестве распознавания · M · M10
- ⚪ [**DOC-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2723) Пошаговые руководства «для чайника»: как поставить и настроить сервер · L · M10
- ⚪ [**LEGAL-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2730) (owner) Письмо в TMDB · S · M0 · владелец
- ✅ [**LEGAL-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2734) Таблица условий провайдеров · M · M1 · проверка на устройстве не нужна
- ✅ [**LEGAL-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2738) Лицензии данных маппингов аниме · S · M1 · проверка на устройстве не нужна
- ⚪ [**LEGAL-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2742) (owner) Патенты кодеков, Dolby и DTS · M · M4 · владелец
- ✅ [**LEGAL-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2746) Проверка названия и товарных знаков · S · M0 · проверка на устройстве не нужна
- ⚪ [**LEGAL-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2750) (owner) Twitch: ToS, Developer Agreement, регистрация приложения · M · M7 · владелец
- ✅ [**LEGAL-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2754) Политика конфиденциальности · S · M1 · проверка на устройстве не нужна
- ⚪ [**LEGAL-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2758) Политика донатов в сторах · S · M10
- ✅ [**LEGAL-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2763) Аудит лицензий зависимостей и ассетов · M · M1 · проверка на устройстве не нужна
- ⚪ [**LEGAL-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2768) Юридические вопросы дистрибутива · M · M8
- ⚪ [**COMM-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2826) (owner) FUNDING.yml и площадки донатов · S · M0 · владелец
- ✅ [**COMM-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2830) GitHub Discussions и запросы функций · S · M0 · проверка на устройстве не нужна
- ✅ [**COMM-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2834) README на русском и английском · S · M0 · проверка на устройстве не нужна
- ⚪ [**COMM-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2838) Good first issues из ROADMAP · S · M1
- ⚪ [**COMM-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2843) (owner) Каналы общения и анонсы · S · M1 · владелец
- ⚪ [**COMM-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2847) Переводы силами сообщества · S · M10
- ⚪ [**COMM-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2852) Промо-ролики высочайшего качества · L · M10
- ⚪ [**COMM-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2856) Запуск и продвижение: аудитория до подписки · M · M10
- ⚪ [**COMM-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2860) Короткие смешные ролики для TikTok через Blender · M · M10
- ⚪ [**COMM-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2865) Видео-руководства на YouTube: 3D-ролики в Blender и запись установки дистрибутива с озвучкой на трёх языках · L · M10

</details>

<details><summary><b>Сайт</b> <code>▓▓▓▓░░░░░░ 44% (4/9)</code> · ⚪ 5 · 🔵 0 · 🟡 3 · ✅ 1</summary>

_SITE_

- 🟡 [**SITE-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2780) Каркас сайта · M · M1 · на устройствах ✅ 0/41
- ⚪ [**SITE-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2785) Страница «Скачать» · M · M10
- ✅ [**SITE-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2789) Документация и API на сайте · S · M4 · проверка на устройстве не нужна
- 🟡 [**SITE-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2794) Хостинг подписанных манифестов · S · M1 · на устройствах ✅ 0/5
- ⚪ [**SITE-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2799) Донаты и публичный roadmap · S · M1
- ⚪ [**SITE-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2803) (owner) Домен и поддомен загрузок · S · M8 · владелец
- ⚪ [**SITE-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2807) Сайт-визитка на VPS: скачать всё одной кнопкой, QR в сторы, ISO, документация · L · M10
- ⚪ [**SITE-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2813) Сайт: дизайн уровня лучших продуктовых сайтов — коалиция дизайн-агентов (после доработки приложения) · L · M10
- 🟡 [**SITE-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2818) Копия сайта на GitHub Pages уступает kinolune.com; README ведёт на сайт · S · M10 · на устройствах ✅ 0/6

</details>

<details><summary><b>Заготовки подписки</b> <code>▓▓▓▓▓░░░░░ 50% (4/8)</code> · ⚪ 2 · 🔵 2 · 🟡 0 · ✅ 4</summary>

_SUB_

- ✅ [**SUB-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2897) Стратегия и ADR готовности к подписке · S · M10 · проверка на устройстве не нужна
- ✅ [**SUB-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2901) `Entitlements`: одна точка решения доступности · S · M10 · проверка на устройстве не нужна
- ✅ [**SUB-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2906) `ApiKeySource`: ключи провайдеров в одном месте · S · M10 · проверка на устройстве не нужна
- ✅ [**SUB-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2911) `SyncBackend`: общий интерфейс доставки журнала · M · M10 · проверка на устройстве не нужна
- 🔵 [**SUB-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2916) `Notifier`: уведомления через один интерфейс · S · M10 · [#798](https://github.com/DenisHumen/kinolune/pull/798) черновик
- ⚪ [**SUB-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2921) `RemoteAccess`: транспорт вне дома · S · M10
- ⚪ [**SUB-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2926) `AiProvider`: модель для ИИ-функций · S · M10
- 🔵 [**SUB-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2931) Канал обновлений «бета» · S · M10 · [#822](https://github.com/DenisHumen/kinolune/pull/822) черновик

</details>

<details><summary><b>Эксперименты</b> <code>░░░░░░░░░░ 0% (0/15)</code> · ⚪ 14 · 🔵 1 · 🟡 0 · ✅ 0</summary>

_M11, M12, M17_

- 🔵 [**META-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L759) LLM-fallback по opt-in · M · M17 · [#804](https://github.com/DenisHumen/kinolune/pull/804)
- ⚪ [**PLAY-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L939) Меню Blu-ray BD-J (Java) на компьютере и сервере [может быть] · L · M12
- ⚪ [**TV-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1516) Samsung Tizen: исследование Seller Office и ADR пути клиента [P2] · S · M18
- ⚪ [**TV-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1520) (owner) Аккаунт продавца Samsung Seller Office [P2] · S · M18 · владелец
- ⚪ [**TV-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1524) Samsung Tizen: клиент по выбранному пути [P2] · L · M18
- ⚪ [**TV-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1528) (owner) Samsung Tizen: публикация в Samsung Apps [P2] · M · M18 · владелец
- ⚪ [**DIST-028**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2196) ТВ-оболочка ОС: исследование и ADR [может быть] · S · M12
- ⚪ [**DIST-029**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2200) Kinolune-сессия: вход сразу в полноэкранный Kinolune [может быть] · L · M12
- ⚪ [**DIST-030**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2204) Переключение «Рабочий стол ↔ Kinolune» и доработанный KDE Plasma [может быть] · M · M12
- ⚪ [**DIST-031**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2209) Системные настройки внутри оболочки [может быть] · L · M12
- ⚪ [**EXT-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2876) watchOS и visionOS: исследование и ADR [P2] · S · M11
- ⚪ [**EXT-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2880) Apple Watch: пульт воспроизведения [P2] · L · M11
- ⚪ [**EXT-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2884) Apple Watch: уведомления и «сейчас играет» [P2] · M · M11
- ⚪ [**EXT-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2888) visionOS: экспериментальный клиент [P2] · L · M11
- ⚪ [**SUB-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2970) [cloud] ИИ-функции Kinolune+ · L · M17

</details>

<details><summary><b>Подписка</b> <code>░░░░░░░░░░ 4% (1/27)</code> · ⚪ 26 · 🔵 0 · 🟡 0 · ✅ 1</summary>

_M13_

- ⚪ [**DEC-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L220) (owner) Статус «трейдера» по EU DSA для продажи Kinolune+ физлицом · S · M13 · владелец
- ⚪ [**SUB-035**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2936) [P1] Kinolune+: живая оплата сразу (физлицо, позже ФОП) · M · M13
- ⚪ [**SUB-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2942) [cloud] Аккаунт и оплата Kinolune+ · L · M13
- ⚪ [**SUB-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2950) [cloud] Наш ретранслятор для доступа вне дома · M · M13
- ⚪ [**SUB-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2955) [cloud] Облачная синхронизация и бэкап (E2E) · M · M13
- ⚪ [**SUB-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2960) [cloud] Push-уведомления · M · M13
- ⚪ [**SUB-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2965) [cloud] Прокси метаданных и субтитров с квотами · M · M13
- ⚪ [**SUB-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2975) Магазины: модель продажи · M · M13
- ⚪ [**SUB-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2980) Юридическое: условия, конфиденциальность, налоги · M · M13
- ⚪ [**SUB-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2984) Сайт и стратегия v3 · S · M13
- ⚪ [**SUB-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2993) ADR: аккаунты, достижения, бэкенд и админка · M · M13
- ⚪ [**SUB-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3004) Ядро достижений `pa-achievements` · L · M13
- ⚪ [**SUB-021**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3009) Достижения, которые интересно получать: типы условий и первые наборы · M · M13
- ⚪ [**SUB-022**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3014) [cloud] Редкость достижений · M · M13
- ⚪ [**SUB-023**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3024) Достижения в приложении · M · M13
- ⚪ [**SUB-024**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3029) [cloud] Бэкенд на Rust · L · M13
- ⚪ [**SUB-025**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3035) [cloud] Кластер Kubernetes на трёх VPS · L · M13
- ⚪ [**SUB-036**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3041) [cloud] Telegram-бот мониторинга сайта и бэкенда (вход по логину и паролю) · M · M13
- ⚪ [**SUB-026**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3046) [cloud] Веб-админка · L · M13
- ⚪ [**SUB-027**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3051) [cloud] Баны с причиной и отменой подписки · M · M13
- ⚪ [**SUB-028**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3056) [cloud] Подарочные коды на 1, 2 и 3 месяца · M · M13
- ⚪ [**SUB-029**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3061) [cloud] Доступ агентов к бэкенду и админке · M · M13
- ⚪ [**SUB-030**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3066) [cloud] Статистика и обратная связь в админке · M · M13
- ⚪ [**SUB-031**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3071) [cloud] Пульт в «островке» через наше облако · M · M13
- ⚪ [**SUB-032**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3075) [cloud] Облачные аккаунты: принципы с первого дня · M · M13
- ⚪ [**SUB-033**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3079) [cloud] Защита Kinolune+ от обхода [P1] · L · M13
- ✅ [**SUB-034**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3085) Домен `kinolune.com` в клиентах: адреса в одном модуле констант · S · M13 · проверка на устройстве не нужна

</details>

<details><summary><b>Социальное</b> <code>░░░░░░░░░░ 0% (0/7)</code> · ⚪ 7 · 🔵 0 · 🟡 0 · ✅ 0</summary>

_M15_

- ⚪ [**SOC-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3535) ADR социальных функций · M · M15
- ⚪ [**SOC-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3540) Публичный профиль: никнейм, аватар, видимость · M · M15
- ⚪ [**SOC-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3545) Друзья · M · M15
- ⚪ [**SOC-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3550) Что смотрят друзья и их достижения · M · M15
- ⚪ [**SOC-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3555) Дашборды на аккаунте · M · M15
- ⚪ [**SOC-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3560) Передача файлов между друзьями со сквозным шифрованием · L · M15
- ⚪ [**SOC-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3565) Модерация и безопасность социальных функций · M · M15

</details>

<details><summary><b>Экосистема</b> <code>░░░░░░░░░░ 0% (0/20)</code> · ⚪ 20 · 🔵 0 · 🟡 0 · ✅ 0</summary>

_M16_

- ⚪ [**QA-021**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2650) Финальный аудит: карта проекта по файлам с отметками · S · M16
- ⚪ [**QA-022**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2654) Финальный аудит: качество и надёжность кода · L · M16
- ⚪ [**QA-023**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2658) Финальный аудит: улучшения по итогам · L · M16
- ⚪ [**QA-024**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2662) Red team: взлом собственной системы на отдельном VPS · L · M16
- ⚪ [**QA-025**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2666) Blue team: закрытие уязвимостей · L · M16
- ⚪ [**QA-026**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2670) Устойчивость: нагрузка и попытки «положить» систему · M · M16
- ⚪ [**QA-027**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2674) Повторные живые тесты настоящих приложений после аудита · L · M16
- ⚪ [**ECO-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3576) ADR и протокол «приложение ↔ сервер» · M · M16
- ⚪ [**ECO-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3581) Подключение приложений к серверу: одноразовый код, QR, логин · M · M16
- ⚪ [**ECO-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3586) Приём файлов на сервере · M · M16
- ⚪ [**ECO-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3591) «Присланное» в Kinolune · M · M16
- ⚪ [**ECO-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3596) События и синхронизация состояния присланного · S · M16
- ⚪ [**ECO-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3601) Тестовый поставщик и общий e2e · S · M16
- ⚪ [**ECO-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3606) Universal Video Downloader: отправка на сервер Kinolune (в репозитории UVD) · M · M16
- ⚪ [**ECO-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3611) Kinolune desktop как поставщик · S · M16
- ⚪ [**ECO-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3616) [cloud] Экосистема вне дома через облако · M · M16
- ⚪ [**ECO-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3620) UVD ↔ запущенный Kinolune: сопряжение через профиль и общие папки · L · M16
- ⚪ [**ECO-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3624) Живая карточка скачивания из UVD в Kinolune · M · M16
- ⚪ [**ECO-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3628) Отслеживание новых серий из UVD на карточке сериала Kinolune · M · M16
- ⚪ [**ECO-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3632) [cloud] UVD ↔ Kinolune через облако на всех устройствах · M · M16

</details>

<details><summary><b>Диски</b> <code>░░░░░░░░░░ 0% (0/6)</code> · ⚪ 6 · 🔵 0 · 🟡 0 · ✅ 0</summary>

_M14_

- ⚪ [**LIB-026**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L642) Копирование дисков: вопрос открыт (blocked: LEGAL-011) · L · M14
- ⚪ [**PLAY-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L943) Kinolune как Blu-ray/DVD-плеер: смотреть диск прямо с привода · M · M14
- ⚪ [**PLAY-021**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L947) (owner) Защищённые Blu-ray: лицензия AACS для воспроизведения · M · M14 · владелец
- ⚪ [**UI-048**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1321) Баннер «Найден диск» на всех устройствах · S · M14
- ⚪ [**MUS-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L1839) Аудио-CD в FLAC одним нажатием (blocked: LEGAL-011) · M · M14
- ⚪ [**LEGAL-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L2772) Копирование дисков и позиционирование продукта в ЕС и других странах · S · M14

</details>

<details><summary><b>Баги</b> <code>▓▓▓▓▓▓▓░░░ 71% (64/90)</code> · ⚪ 22 · 🔵 4 · 🟡 64 · ✅ 0</summary>

_BUG_

- 🟡 [**BUG-001**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3095) [P0] Память растёт при каждом открытии и закрытии плеера · M · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-002**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3099) [P1] Подвисание в первые 10 секунд первого просмотра по SMB · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-003**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3106) [P1] Состояние ошибки плеера «залипает» после безвредного сообщения mpv · S · M10 · на устройствах ✅ 0/7
- 🟡 [**BUG-004**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3110) [P1] Папка, найденная в сети, сохраняется по IP, а не по имени · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-005**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3114) [P2] Файлы из «свалки» показываются как фильм «clip» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-006**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3118) [P2] Белая вертикальная линия на карточке «Продолжить» · S · M10 · на устройствах ✅ 0/7
- 🟡 [**BUG-007**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3122) [P1] Тест шины событий pa_core зависает в CI · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-008**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3126) [P2] Долгие потоки ядра (синхронизация, поиск в сети) отписываются только со следующим событием · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-009**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3130) [P0] Медиа с верной подсказкой не распознаётся само — пользователя заставляют подтверждать вручную · M · M10 · на устройствах ✅ 0/7
- 🟡 [**BUG-010**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3134) [P1] База аниме не обновляется: сжатый выпуск читается как текст · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-011**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3138) [P1] Фильм с единственным верным кандидатом «Название: подзаголовок» не распознаётся сам · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-012**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3142) [P2] Строка «… стоит проверить» на главной и счётчик проверки в настройках не обновляются после распознавания · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-013**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3146) [P2] «Источники» показывают сырую английскую ошибку хранилища ключей · S · M10 · на устройствах ✅ 0/7
- 🟡 [**BUG-014**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3150) [P2] Серии нераспознанного сериала подписаны по-английски «Episode N» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-015**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3154) [P2] При перемотке в плеере падает построение семантики (`Null check operator` в `_updateSemanticsNodeGeometry`) · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-016**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3159) [P2] Плашка о хранилище ключей остаётся поверх видео в плеере · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-017**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3163) [P2] `tools/qa/e2e/run.sh` не собирает приложение в свежем клоне: нет шрифтов Inter · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-018**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3168) [P0] Папка SMB сканируется, но медиатека пуста: одна паника на имени файла рушит весь скан · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-019**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3173) [P0] На странице сериала не добраться до серий: длинный сезон уходит за край экрана · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-020**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3178) [P1] Пробел или «Воспроизвести» в конце серии запускает ту же серию заново вместо следующей · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-021**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3183) [P2] Фильм из нескольких частей показывает длительность только первой части · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-022**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3188) [P2] Windows: пути со смешанными разделителями · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-023**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3193) [P2] Фильм с точным оригинальным названием уходит на проверку: имя файла сравнивается с русским переводом · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-024**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3198) [P2] Диагностический отчёт на Windows: версия без номера сборки, пустой config.txt, не сказано, куда сохранён · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-025**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3203) [P2] Нажатие на уже выбранный раздел в левой панели не возвращает к списку раздела · S · M10 · на устройствах ✅ 0/7
- ⚪ [**BUG-027**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3208) [P2] Windows: клик по выбранному разделу не закрыл страницу фильма (BUG-025 не воспроизведена) · S · M10
- 🟡 [**BUG-026**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3213) [P0] Twitch: прямой эфир и запись открываются серым экраном, помогает только перезапуск · M · M10 · на устройствах ✅ 0/14
- 🟡 [**BUG-028**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3218) [P0] Linux: прямой эфир Twitch открывается чёрным экраном, видео не идёт · M · M10 · нет строк в каталоге проверок
- ⚪ [**BUG-029**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3223) [P1] Linux: встроенный плеер Twitch после рекламной паузы падает с «There was a network error… (Error #2000)» · M · M10
- 🟡 [**BUG-030**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3231) [P1] Приложение никогда не скачивает удалённую настройку: опубликованная serial 3 (нативный плеер Twitch) не применяется · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-031**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3236) [P1] Установленная ОС не может обновиться: следит за `ghcr.io/denishumen/alpha-os:stable`, такого тега нет · M · M8 · нет строк в каталоге проверок
- ⚪ [**BUG-032**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3242) [P2] Установщик: «извлеките флешку и перезагрузите» ломает live-систему · S · M8
- ⚪ [**BUG-033**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3247) [P3] Установщик: первый экран выбора языка — латиницей вместо кириллицы · S · M8
- 🟡 [**BUG-034**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3253) [P3] ОС: в интерфейсах видны старые имена проекта и подсказка Cockpit · S · M8 · нет строк в каталоге проверок
- 🟡 [**BUG-035**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3258) [P0] Нативный плеер Twitch: эфир не играет (fMP4-сегменты), чат зависает на подключении · M · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-036**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3263) [P0] Чат Twitch со входом бесконечно висит на «Подключение к чату…» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-037**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3268) [P0] CI: «Android store bundle» падает на `jna-5.19.1.aar` после PLAY-AND-003 · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-038**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3273) [P1] CI: три Rust-теста иногда падают на раннерах GitHub и блокируют слияние · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-040**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3278) [P0] Синхронизация через папку принимает поддельные операции: смена адреса источника уводит сохранённый пароль · M · M10 · на устройствах ✅ 0/98
- 🟡 [**BUG-041**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3283) [P1] Сервер: доверие к loopback действует и для запросов через локальный обратный прокси · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-042**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3289) [P2] Сервер без TLS не проверяет `Host`: DNS rebinding к доверию loopback · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-043**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3295) [P2] Вход в семью без кода: поток запросов вытесняет настоящий, сверка всего 32 бита · S · M10 · на устройствах ✅ 0/14
- 🟡 [**BUG-044**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3300) [P1] Сервер в Docker: ключ хранилища секретов лежит в том же томе, что и секреты · S · M10 · нет строк в каталоге проверок
- ⚪ [**BUG-045**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3305) [P1] Twitch: отозванное из семьи устройство сохраняет действующий refresh token общей пары · S · M10
- 🟡 [**BUG-046**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3310) [P2] Первое подключение к своему серверу: отпечаток из mDNS не защищает от посредника, пароль уходит по `http://` без предупреждения · M · M10 · на устройствах ✅ 0/35
- 🟡 [**BUG-047**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3315) [P1] CI: ключ подписи релизов приложения не в защищённом окружении, без ключа релиз выходит неподписанным · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-048**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3320) [P1] NAS-ОС: `alpha-admin` считает CGNAT 100.64/10 домашней сетью · S · M8 · нет строк в каталоге проверок
- 🟡 [**BUG-060**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3325) [P1] SMB: SIGSEGV в `smb2_destroy_context` после отказанного входа, когда параллельно работают другие соединения · S · M1 · нет строк в каталоге проверок
- ⚪ [**BUG-061**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3330) [P2] Linux/Windows: ссылка `kinolune://twitch/live/&lt;login&gt;` при холодном старте открывает «Открыть на Twitch · Воспроизведение появится в следующих версиях» · S · M10
- 🟡 [**BUG-062**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3335) [P2] Android e2e: интеграционные тесты Media3 зависают на свежей установке · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-063**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3340) [P2] ТВ: форма источника без начального фокуса, слабая подсветка фокуса в листе «Добавить источник» · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-064**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3345) [P2] Поиск в настройках не находит «Плеер» (Media3) и «Звук» (passthrough) · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-070**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3350) [P1] Linux: значок «Нет сети» на главной при работающей сети без NetworkManager · S · M1 · на устройствах ✅ 0/1
- 🟡 [**BUG-071**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3355) [P2] Музыка: мини-плеер внизу нельзя закрыть — он висит всегда · S · M6 · на устройствах ✅ 0/7
- ⚪ [**BUG-072**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3359) [P1] Синхронизация: приложение не подсказывает объединить устройства — без этого её не найти · M · M4
- 🟡 [**BUG-073**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3365) [P2] Apple: `just apple tv-core` из корня репозитория не находит скрипт сборки ядра · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-074**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3369) [P2] tvOS: сборка под generic-симулятор падает при линковке x86_64 · S · M5 · нет строк в каталоге проверок
- 🔵 [**BUG-075**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3373) [P1] Аниме: сиквелы `Название 2 - S01Exx` в одной папке «сливаются» в сезон 1 как версии серий («Некий научный Рейлган») · M · M2 · [#785](https://github.com/DenisHumen/kinolune/pull/785) черновик
- ⚪ [**BUG-076**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3378) [P0] Повреждённая БД ядра не замечается и не лечится — скан не работает, удалённое не уходит из медиатеки · M · M2
- 🟡 [**BUG-078**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3384) [P0] Приложение молча открывает пустую медиатеку, если ядро не открыло свою БД — «источник пропал» · S · M2 · на устройствах ✅ 0/14
- ⚪ [**BUG-079**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3389) [P1] Аниме: вторая часть («Часть 2», папка `season 2`) при одном сезоне на TMDB остаётся «Сезоном 2» без данных («Врата») · M · M2
- 🟡 [**BUG-077**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3393) [P2] В сборках Windows и macOS нет встроенной базы аниме · S · M2 · нет строк в каталоге проверок
- ⚪ [**BUG-069**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3398) Twitch: нативный плеер эфира «гоняется» за прямым эфиром — то ускоряет, то замедляет · S · M1
- ⚪ [**BUG-066**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3403) [P1] Linux: чат рядом с эфиром Twitch теряет фокус ввода — фокус всё время уходит в плеер · S · M10
- ⚪ [**BUG-068**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3408) [P1] Linux, NVIDIA: интерфейс только в нижней левой четверти окна; открытие клипа Twitch роняет приложение · S · M1
- ⚪ [**BUG-065**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3413) [P1] Linux: клипы Twitch не воспроизводятся — «This video is either unavailable or not supported in this browser (Error #4000)» · M · M1
- 🟡 [**BUG-080**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3419) [P1] Сервер: при выборе папок нельзя выйти за корень — не дотянуться до `/home/…` · S · M4 · нет строк в каталоге проверок
- ⚪ [**BUG-081**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3423) [P1] AirPlay не играет MKV — нужно перекодирование вместо «Всё равно попробовать» · M · M5
- 🟡 [**BUG-082**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3427) [P1] Детский профиль: вход без PIN, выход только по PIN; возрастной рейтинг — автоматически · M · M4 · нет строк в каталоге проверок
- 🟡 [**BUG-083**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3432) [P2] Главная: квадратная картинка в большой заставке не вписывается в дизайн · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-084**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3436) [P1] Аниме: нельзя пропустить опенинг (первые ~1:30) и эндинг · M · M4 · на устройствах ✅ 0/7
- 🟡 [**BUG-085**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3441) [P2] Плеер: курсор мыши не пропадает при просмотре · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-086**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3445) [P1] Распознавание: русские аниме-спешлы, OVA и фильмы франшизы уходят «На проверку» без кандидатов · M · M3 · на устройствах ✅ 0/7
- ⚪ [**BUG-087**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3450) [P2] Аниме-фильмы распознаются как обычные фильмы без аниме-id · M · M3
- 🟡 [**BUG-088**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3456) [P1] Apple: анализ файлов (длительность, кодеки, дорожки) не работает — FFmpeg не находится · S · M1 · нет строк в каталоге проверок
- ⚪ [**BUG-089**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3460) [P2] macOS: clippy и тесты рабочего пространства core падают · S · M1
- ⚪ [**BUG-090**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3465) [P2] tvOS: хранилище TV-006 живёт в своей базе, а не в библиотеке ядра · S · M5
- ⚪ [**BUG-094**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3469) [P1] iOS: нет libmpv — воспроизведение открывает красный экран ошибки · M · M5
- 🟡 [**BUG-095**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3474) [P2] iPhone: на странице фильма заголовок наезжает на кнопку «Назад» · S · M5 · нет строк в каталоге проверок
- ⚪ [**BUG-096**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3479) [P2] iOS: папка Kinolune в «Файлах» не используется медиатекой · S · M5
- ⚪ [**BUG-097**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3484) [P2] iOS: ссылка `kinolune://` при холодном старте теряется · S · M5
- 🟡 [**BUG-092**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3489) [P3] iOS: иконка 1024 px с альфа-каналом — App Store отклонит загрузку · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-098**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3493) [P3] CI: флак `pa-catalog` `parent_guard::the_token_expires_and_ends_on_request` · S · M5 · нет строк в каталоге проверок
- 🔵 [**BUG-099**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3499) [P2] tvOS: после возврата из эпизода сериал снова на сезоне 1, фокус — на Play · S · M5 · [#814](https://github.com/DenisHumen/kinolune/pull/814)
- 🔵 [**BUG-100**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3503) [P3] tvOS: Главная и сетки не обновляются, пока приложение открыто · S · M5 · [#816](https://github.com/DenisHumen/kinolune/pull/816)
- ⚪ [**BUG-101**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3507) [P3] tvOS: на Главной в hero видна служебная строка «Core 0.1.0 · store» · S · M5
- 🔵 [**BUG-106**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3512) [P3] iOS: карточка «Личное» показывает «0 видео», пока библиотеку не открыть · S · M5 · [#815](https://github.com/DenisHumen/kinolune/pull/815) черновик
- ⚪ [**BUG-107**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3516) [P3] iOS: папка `Inbox` в `Documents` сканируется в основную медиатеку · S · M5
- 🟡 [**BUG-108**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3520) [P1] Twitch: вход бесконечно «ждёт другое устройство», а раздел пишет «Нет связи с Twitch»; чат требует второго входа · M · M10 · на устройствах ✅ 0/20
- 🟡 [**BUG-109**](https://github.com/DenisHumen/kinolune/blob/72d8d31f4373ae41d327bda40d2f3c56bbf8088c/docs/ROADMAP.md#L3525) [P1] Apple: части склеенного фильма (`edl://`) не открываются через `pa-core://`, ночной CI красный · S · M5 · нет строк в каталоге проверок

</details>

---

**Статусы.** ⚪ не начато — `[ ]` и нет открытого PR; 🔵 в работе — `[ ]` и открыт PR с `[ID]` в заголовке или ветка `тип/ID-…`; 🟡 сделано, не проверено — `[x]`, но проверки задачи в `docs/qa/test-catalog.md` не все ✅ (или у задачи приложения нет строк в каталоге); ✅ готово — `[x]` и проверки на устройствах ✅ (или проверять на устройстве нечего: решения, репозиторий, CI, документы).

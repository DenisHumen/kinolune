<!-- SPDX-License-Identifier: MPL-2.0 -->
<!-- progress-digest: 377423137fb0d0564ca0143dc8cf0231 -->

# Kinolune — прогресс

Обновлено: **2026-12-05 00:37 UTC** · main [`0c02899`](https://github.com/DenisHumen/kinolune/commit/0c028991c24b42b35c122946a445a414b7f4d15e) · страница собирается сама из `docs/ROADMAP.md` и открытых PR ([как](https://github.com/DenisHumen/kinolune/blob/main/tools/roadmap/README.md#страница-прогресса)).

- **Kinolune** `▓▓▓▓▓▓▓▓▓▓▓▓░░░░░░░░ 59% (357/608)` · весь план без багов
- **Система** `▓▓▓▓▓▓▓▓▓▓▓▓▓░░░░░░░ 66% (357/540)` · по объёму 62%
- **Эксперименты** `░░░░░░░░░░░░░░░░░░░░ 0% (0/11)` · M11, M12, M17
- **Подписка** `░░░░░░░░░░░░░░░░░░░░ 0% (0/24)` · M13
- **Облачные функции (Kinolune+)** `░░░░░░░░░░░░░░░░░░░░ 0% (0/19)` · [cloud] во всех вехах
- **Социальное** `░░░░░░░░░░░░░░░░░░░░ 0% (0/7)` · M15
- **Экосистема** `░░░░░░░░░░░░░░░░░░░░ 0% (0/20)` · M16
- **Диски** `░░░░░░░░░░░░░░░░░░░░ 0% (0/6)` · M14
- **Баги** `▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░░░░ 74% (45/61)` · открыто: 16
- **Проверки** `░░░░░░░░░░░░░░░░░░░░ 1% (69/9095)` · ячейки каталога на устройствах; только автотесты: 3238
- **Прогноз** ≈ 17 дн. (≈ 22.12.2026) при скорости 15.8 задач/день за 4 дн.

| ⚪ не начато | 🔵 в работе | 🟡 сделано, не проверено | ✅ готово |
|---|---|---|---|
| **267** | **0** | **353** | **49** |

<details><summary><b>Дерево прогресса</b> (как <code>roadmap.py progress</code>)</summary>

```text
Kinolune                         ▓▓▓▓▓▓▓▓▓░░░░░░░ 59% (357/608) · весь план
├─ Система                       ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 66% (357/540) · по объёму 62%
│  ├─ Прогноз                     ≈ 17 дн. (≈ 22.12.2026) при скорости 15.8 задач/день за 4 дн.
│  ├─ По размеру                  S — для малого лимита, L — после сброса
│  │  ├─ Маленькие (S)           ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 72% (97/135) · готовы к работе: 12
│  │  ├─ Средние (M)             ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 67% (222/332) · готовы к работе: 34
│  │  └─ Большие (L)             ▓▓▓▓▓▓▓▓░░░░░░░░ 52% (38/73) · готовы к работе: 16
│  ├─ По темам
│  │  ├─ Ядро и источники        ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░ 94% (66/70) · объём 95% · S14/15 M45/48 L7/7
│  │  │  ├─ CORE                 ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░ 94% (15/16) · S5/6 M10/10
│  │  │  ├─ NET                  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░ 92% (24/26) · S4/4 M16/18 L4/4
│  │  │  └─ LIB                  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░ 96% (27/28) · S5/5 M19/20 L3/3
│  │  ├─ Распознавание           ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 83% (29/35) · объём 79% · S7/8 M17/20 L5/7
│  │  │  └─ META                 ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 83% (29/35) · S7/8 M17/20 L5/7
│  │  ├─ Плеер                   ▓▓▓▓▓▓▓▓▓░░░░░░░ 54% (28/52) · объём 53% · S1/4 M21/35 L6/13
│  │  │  ├─ PLAY                 ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 85% (17/20) · S1/1 M13/13 L3/6
│  │  │  ├─ PLAY-AND             ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 90% (9/10) · M8/9 L1/1
│  │  │  ├─ PLAY-DSK             ░░░░░░░░░░░░░░░░ 0% (0/9) · S0/1 M0/6 L0/2
│  │  │  └─ PLAY-APL             ▓▓░░░░░░░░░░░░░░ 15% (2/13) · S0/2 M0/7 L2/4
│  │  ├─ Интерфейс и ТВ          ▓▓▓▓▓▓▓▓▓▓░░░░░░ 65% (68/105) · объём 55% · S20/22 M43/68 L5/15
│  │  │  ├─ UI                   ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 83% (53/64) · S15/16 M34/44 L4/4
│  │  │  ├─ TV                   ▓▓░░░░░░░░░░░░░░ 14% (2/14) · S1/2 M1/8 L0/4
│  │  │  └─ DSN                  ▓▓▓▓▓▓▓▓░░░░░░░░ 48% (13/27) · S4/4 M8/16 L1/7
│  │  ├─ Синхронизация и сервер  ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 82% (37/45) · объём 72% · S6/6 M25/28 L6/11
│  │  │  ├─ SYNC                 ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 85% (17/20) · S1/1 M15/16 L1/3
│  │  │  └─ SRV                  ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 80% (20/25) · S5/5 M10/12 L5/8
│  │  ├─ Музыка                  ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 68% (13/19) · объём 69% · S1/1 M9/14 L3/4
│  │  │  └─ MUS                  ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 68% (13/19) · S1/1 M9/14 L3/4
│  │  ├─ Twitch                  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 86% (44/51) · объём 84% · S12/13 M29/34 L3/4
│  │  │  └─ TWI                  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 86% (44/51) · S12/13 M29/34 L3/4
│  │  ├─ Дистрибутив             ▓▓▓▓▓░░░░░░░░░░░ 33% (11/33) · объём 37% · S1/2 M7/25 L3/6
│  │  │  └─ DIST                 ▓▓▓▓▓░░░░░░░░░░░ 33% (11/33) · S1/2 M7/25 L3/6
│  │  ├─ Сборка и релизы         ▓▓▓▓▓▓▓▓░░░░░░░░ 48% (26/54) · объём 37% · S17/26 M9/26 L0/2
│  │  │  ├─ PKG                  ▓▓▓▓▓░░░░░░░░░░░ 31% (8/26) · S2/7 M6/17 L0/2
│  │  │  ├─ CI                   ▓▓▓▓▓▓▓░░░░░░░░░ 46% (6/13) · S5/7 M1/6
│  │  │  └─ REPO                 ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 80% (12/15) · S10/12 M2/3
│  │  ├─ Качество и тесты        ▓▓▓▓▓▓▓▓▓░░░░░░░ 55% (11/20) · объём 57% · S1/3 M10/17
│  │  │  └─ QA                   ▓▓▓▓▓▓▓▓▓░░░░░░░ 55% (11/20) · S1/3 M10/17
│  │  ├─ Документы и право       ▓▓▓▓▓▓▓░░░░░░░░░ 44% (18/41) · объём 31% · S13/24 M5/14 L0/3
│  │  │  ├─ DOC                  ▓▓▓▓▓▓░░░░░░░░░░ 36% (4/11) · S1/3 M3/7 L0/1
│  │  │  ├─ LEGAL                ▓▓▓▓▓▓▓▓░░░░░░░░ 50% (5/10) · S3/5 M2/5
│  │  │  ├─ COMM                 ▓▓▓░░░░░░░░░░░░░ 20% (2/10) · S2/6 M0/2 L0/2
│  │  │  └─ DEC                  ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 70% (7/10) · S7/10
│  │  ├─ Сайт                    ▓▓▓▓▓░░░░░░░░░░░ 29% (2/7) · объём 22% · S1/4 M1/2 L0/1
│  │  │  └─ SITE                 ▓▓▓▓▓░░░░░░░░░░░ 29% (2/7) · S1/4 M1/2 L0/1
│  │  └─ Заготовки подписки      ▓▓▓▓▓▓▓▓░░░░░░░░ 50% (4/8) · объём 60% · S3/7 M1/1
│  │     └─ SUB                  ▓▓▓▓▓▓▓▓░░░░░░░░ 50% (4/8) · S3/7 M1/1
│  └─ Ждут владельца             17 · DEC-007, DEC-011, DEC-012, REPO-005, REPO-011, DIST-025 …
├─ Эксперименты                  ░░░░░░░░░░░░░░░░ 0% (0/11) · M11, M12, M17
├─ Подписка                      ░░░░░░░░░░░░░░░░ 0% (0/24) · M13
├─ Облачные функции (Kinolune+)  ░░░░░░░░░░░░░░░░ 0% (0/19) · [cloud] во всех вехах (M13 16, M16 2, M17 1) · объём 0% · M0/13 L0/6
├─ Социальное                    ░░░░░░░░░░░░░░░░ 0% (0/7) · M15, после подписки
├─ Экосистема                    ░░░░░░░░░░░░░░░░ 0% (0/20) · M16, по команде владельца
├─ Диски                         ░░░░░░░░░░░░░░░░ 0% (0/6) · M14, последним
├─ Баги                          ▓▓▓▓▓▓▓▓▓▓▓▓░░░░ 74% (45/61) · исправлено; открыто: 16 (P0 0 · P1 6 · P2 7)
│  ├─ BUG-027                     [P2] Windows: клик по выбранному разделу не закрыл страницу фильма (BU
│  ├─ BUG-029                     [P1] Linux: встроенный плеер Twitch после рекламной паузы падает с «Th
│  ├─ BUG-032                     [P2] Установщик: «извлеките флешку и перезагрузите» ломает live-систем
│  ├─ BUG-033                     [P3] Установщик: первый экран выбора языка — латиницей вместо кириллиц
│  ├─ BUG-034                     [P3] ОС: в интерфейсах видны старые имена проекта и подсказка Cockpit
│  ├─ BUG-045                     [P1] Twitch: отозванное из семьи устройство сохраняет действующий refr
│  ├─ BUG-061                     [P2] Linux/Windows: ссылка `kinolune://twitch/live/<login>` при холодн
│  ├─ BUG-063                     [P2] ТВ: форма источника без начального фокуса, слабая подсветка фокус
│  ├─ BUG-071                     [P2] Музыка: мини-плеер внизу нельзя закрыть — он висит всегда
│  ├─ BUG-072                     [P1] Синхронизация: приложение не подсказывает объединить устройства —
│  ├─ BUG-073                     [P2] Apple: `just apple tv-core` из корня репозитория не находит скрип
│  ├─ BUG-074                     [P2] tvOS: сборка под generic-симулятор падает при линковке x86_64
│  ├─ BUG-069                     Twitch: нативный плеер эфира «гоняется» за прямым эфиром — то ускоряет
│  ├─ BUG-066                     [P1] Linux: чат рядом с эфиром Twitch теряет фокус ввода — фокус всё в
│  ├─ BUG-068                     [P1] Linux, NVIDIA: интерфейс только в нижней левой четверти окна; отк
│  └─ BUG-065                     [P1] Linux: клипы Twitch не воспроизводятся — «This video is either un
└─ Проверки                      ░░░░░░░░░░░░░░░░ 1% (69/9095) · на устройствах; только автотесты: 3238 (36%)
   ├─ Android                    ░░░░░░░░░░░░░░░░ 0% (0/1334)
   ├─ Android TV                 ░░░░░░░░░░░░░░░░ 0% (0/1320)
   ├─ iOS                        ░░░░░░░░░░░░░░░░ 0% (0/1188)
   ├─ iPadOS                     ░░░░░░░░░░░░░░░░ 0% (0/1188)
   ├─ macOS                      ░░░░░░░░░░░░░░░░ 0% (0/1345)
   ├─ Windows                    ▓░░░░░░░░░░░░░░░ 4% (56/1317)
   ├─ Linux                      ░░░░░░░░░░░░░░░░ 1% (13/1369)
   └─ tvOS                       ░░░░░░░░░░░░░░░░ 0% (0/34)
```

</details>

## По темам

<details><summary><b>Ядро и источники</b> <code>▓▓▓▓▓▓▓▓▓░ 94% (66/70)</code> · ⚪ 4 · 🔵 0 · 🟡 66 · ✅ 0</summary>

_CORE, NET, LIB_

- 🟡 [**CORE-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L333) `pa-ffi`: каркас UniFFI · S · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L337) flutter_rust_bridge: пакет `pa_core` · M · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L341) Apple: xcframework и SwiftPM `PACore` · M · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L345) Android: AAR `pa-core-android` · S · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L349) `pa-model`: доменные типы · M · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L353) `pa-runtime`: жизненный цикл и конфигурация · M · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L357) `pa-secrets`: хранилище секретов · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L361) `pa-log`, диагностический отчёт, crash-отчёты по opt-in · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L365) Шина событий и модель ошибок · S · M0 · нет строк в каталоге проверок
- ⚪ [**CORE-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L369) Smoke-приложения M0 на 7 платформах · S · M0
- 🟡 [**CORE-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L373) `pa-jobs`: персистентная очередь задач · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L377) `pa-storage`: места хранения, квоты, retention · M · M4 · нет строк в каталоге проверок
- 🟡 [**CORE-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L381) Флейворы сборки `store` и `full` · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L385) Клиент удалённого конфига без серверов · S · M2 · нет строк в каталоге проверок
- 🟡 [**CORE-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L389) Платформенные хранилища секретов: Android Keystore и Apple Keychain · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L393) Диагностика: логи сканирования и проверка pa-log на Windows · S · M1 · нет строк в каталоге проверок
- 🟡 [**NET-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L400) `pa-vfs`: трейт Vfs и локальная ФС · S · M1 · нет строк в каталоге проверок
- 🟡 [**NET-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L404) libsmb2: сборка и `smb2-sys` · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L408) SMB2/3 бэкенд · L · M1 · нет строк в каталоге проверок
- 🟡 [**NET-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L412) WebDAV бэкенд · M · M1 · нет строк в каталоге проверок
- ⚪ [**NET-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L416) NFS v3/v4 бэкенд (libnfs) [P1] · M · M1
- 🟡 [**NET-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L421) SFTP и FTP/FTPS бэкенды [P1] · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L425) `pa-proxy`: loopback HTTP Range-сервер · S · M1 · нет строк в каталоге проверок
- 🟡 [**NET-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L429) Адаптеры ByteSource для FFmpeg и mpv · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L433) mDNS/DNS-SD обнаружение · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L437) WS-Discovery, NetBIOS, Plex GDM, Jellyfin UDP · M · M4 · нет строк в каталоге проверок
- 🟡 [**NET-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L441) Менеджер источников · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L445) Plex: вход, серверы, библиотеки · M · M4 · на устройствах ✅ 0/7
- 🟡 [**NET-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L449) Plex: воспроизведение, прогресс, транскод по запросу · M · M4 · на устройствах ✅ 0/28
- 🟡 [**NET-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L453) Jellyfin: клиент · L · M4 · нет строк в каталоге проверок
- 🟡 [**NET-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L457) Emby: клиент · M · M4 · нет строк в каталоге проверок
- 🟡 [**NET-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L461) Subsonic/OpenSubsonic клиент [P1] · M · M6 · нет строк в каталоге проверок
- 🟡 [**NET-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L465) Облачные хранилища [P1] · L · M4 · на устройствах ✅ 0/70
- 🟡 [**NET-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L469) Прочие источники [P2]: UPnP/DLNA, `.strm`, M3U/M3U8 · M · M10 · нет строк в каталоге проверок
- 🟡 [**NET-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L473) Офлайн-загрузки из источника на устройство [P1] · M · M4 · нет строк в каталоге проверок
- 🟡 [**NET-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L478) Обвязка обнаружения в LAN на Android и Apple · S · M1 · нет строк в каталоге проверок
- 🟡 [**NET-021**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L482) SMB: скорость на каналах с потерями · M · M2 · на устройствах ✅ 0/20
- ⚪ [**NET-022**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L486) Фоновые офлайн-загрузки на iOS [P1] · M · M5
- 🟡 [**NET-023**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L491) Запись в источники: загрузка, папки, перенос, удаление · L · M3 · нет строк в каталоге проверок
- 🟡 [**NET-024**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L495) Постоянная проверка доступности серверов и источников · M · M10 · на устройствах ✅ 0/74
- 🟡 [**NET-025**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L499) Коннектор Nextcloud: вход через браузер, автоадрес, общие папки, быстрое пересканирование · M · M3 · на устройствах ✅ 0/70
- 🟡 [**NET-026**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L503) libsmb2 7.0.0 · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L511) Схема SQLite v1 и миграции · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L515) Политика миграций expand→contract · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L519) `pa-scanner`: поверхностный инкрементальный скан · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L523) Отпечатки файлов: OSHash и ed2k · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L527) Watcher изменений · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L531) `pa-probe`: анализ контейнера · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L535) Структурный анализ папок · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L539) Поиск FTS5 · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L543) Запросы библиотеки: фильтры, сортировки, виды · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L547) Версии, коллекции, избранное, плейлисты · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L551) Прогресс, история, «Продолжить», Up Next · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L555) Профили и фильтры родительского контроля (данные) · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L559) Кэш изображений · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L563) Экспорт и импорт знаний: NFO и ID в имени [P1] · M · M2 · на устройствах ✅ 0/35
- 🟡 [**LIB-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L567) Импорт медиатеки pa_library v0 (релиз 0.1) · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L572) Убрать уязвимый SQLite: refinery → rusqlite_migration · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L576) Образы дисков в скане медиатеки · S · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L580) Скан и воспроизведение сетевых источников через `pa-vfs` · L · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L584) Сетевые источники в собранном приложении: libsmb2 в сборках и проверка на устройствах · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L588) Диски и составные фильмы в приложении: причина «не играет» и склейка частей · M · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-021**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L592) Blu-ray по плейлисту `.mpls` и субтитры частей · M · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-022**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L596) Пользовательские категории, теги и оценки элементов · M · M3 · нет строк в каталоге проверок
- 🟡 [**LIB-023**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L600) Быстрое распознавание большой сетевой медиатеки без зависаний · L · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-024**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L604) Автоматическое распознавание без кнопки «Сканировать» · M · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-025**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L609) Тип содержимого определяется сам: фильмы, сериалы, музыка, аудиокниги, свои видео · M · M3 · нет строк в каталоге проверок
- 🟡 [**LIB-027**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L618) Закинуть файл прямо через приложение · M · M10 · нет строк в каталоге проверок
- 🟡 [**LIB-028**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L622) Закинуть файл — и он сразу виден на всех устройствах: серая карточка с живым прогрессом · L · M10 · на устройствах ✅ 0/7
- ⚪ [**LIB-029**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L627) [P1] Удаление медиа из приложения: файл, его спутники и опустевшая папка · M · M10

</details>

<details><summary><b>Распознавание</b> <code>▓▓▓▓▓▓▓▓░░ 83% (29/35)</code> · ⚪ 6 · 🔵 0 · 🟡 29 · ✅ 0</summary>

_META_

- 🟡 [**META-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L634) Таксономия, гайд по разметке, формат корпуса · S · M0 · нет строк в каталоге проверок
- 🟡 [**META-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L638) Корпус v0: 2 000 групп · L · M2 · нет строк в каталоге проверок
- 🟡 [**META-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L642) Eval-раннер `pa-eval` · M · M2 · нет строк в каталоге проверок
- ⚪ [**META-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L646) Бейзлайны · M · M2
- 🟡 [**META-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L651) Парсер имён: токенизатор и N-best гипотезы · L · M1 · нет строк в каталоге проверок
- 🟡 [**META-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L655) Правила для аниме и русских релизов · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L659) Нормализация и локальный индекс названий · L · M2 · нет строк в каталоге проверок
- 🟡 [**META-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L663) Встроенные маппинги аниме · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L667) Трейт Provider и клиент TMDB · M · M1 · нет строк в каталоге проверок
- 🟡 [**META-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L671) Клиенты AniList и Shikimori · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L675) AniDB: HTTP и UDP с аккаунтом пользователя · M · M2 · на устройствах ✅ 0/3
- 🟡 [**META-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L680) Дополнительные провайдеры [P1] · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L684) Базовый матчер для M1: название + год → TMDB · S · M1 · нет строк в каталоге проверок
- 🟡 [**META-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L688) Скорер v0 и совместный вывод по группе · L · M2 · нет строк в каталоге проверок
- 🟡 [**META-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L692) Модуль нумерации эпизодов · L · M2 · нет строк в каталоге проверок
- 🟡 [**META-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L696) Пороги, состояния матча, объяснения, API инбокса · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L700) FolderRule и шаблоны релизов из исправлений · M · M2 · нет строк в каталоге проверок
- ⚪ [**META-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L704) Обученный и откалиброванный скорер · L · M2
- ⚪ [**META-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L708) Корпус v1: 10 000 групп и инструмент разметки · L · M2
- 🟡 [**META-021**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L717) Музыкальные метаданные · M · M6 · нет строк в каталоге проверок
- ⚪ [**META-022**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L721) Открытый датасет «хэш → ID» в git [P2] · M · M10
- 🟡 [**META-023**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L725) Парсер: замер на тест-кейсах guessit и anitomy в eval-репо и доводка до ≥ 85 % · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-024**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L729) Адаптер парсера для `pa-eval`: метрики разбора имён · S · M2 · нет строк в каталоге проверок
- ⚪ [**META-025**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L733) Сверка draft-записей корпуса v0 · M · M2
- 🟡 [**META-026**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L738) Скорер кандидатов v0 по локальному индексу: работа, запись франшизы и эпизод · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-027**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L742) Метаданные провайдеров в медиатеке на Rust-ядре · M · M2 · нет строк в каталоге проверок
- ⚪ [**META-028**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L746) Замер распознавания на реальных ответах TMDB · S · M2
- 🟡 [**META-029**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L751) Порядок AniDB у реальных аниме: маппинги Anime-Lists в `episode_mappings` · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-030**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L755) База аниме в приложении с ежедневным обновлением · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-031**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L759) Распознавание аниме по кадрам через trace.moe · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-032**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L763) Распознавание реальных имён: нумерованные папки, мусор сайтов, сиквелы-сезоны, русские названия и постеры · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-033**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L767) Английские и ромадзи-названия при метаданных на русском · S · M2 · нет строк в каталоге проверок
- 🟡 [**META-034**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L772) Проверка распознавания прямо в карточке, без настроек · S · M2 · нет строк в каталоге проверок
- 🟡 [**META-035**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L776) Нумерация, тип и «Забыть правило папки» в «Исправить распознавание» · S · M2 · на устройствах ✅ 0/70
- 🟡 [**META-036**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L780) Причина «На проверку» показывает чистое совпадение названия и поправки отдельно · S · M10 · нет строк в каталоге проверок

</details>

<details><summary><b>Плеер</b> <code>▓▓▓▓▓░░░░░ 54% (28/52)</code> · ⚪ 24 · 🔵 0 · 🟡 28 · ✅ 0</summary>

_PLAY, PLAY-AND, PLAY-DSK, PLAY-APL_

- 🟡 [**PLAY-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L787) LGPL-сборка FFmpeg для всех таргетов · L · M0 · нет строк в каталоге проверок
- 🟡 [**PLAY-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L791) LGPL-сборка libmpv · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L795) Контракт `PlayerEngine` и выбор движка · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L799) Политика дорожек и аудиообработки · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L803) Сессия воспроизведения · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L807) Рендер субтитров в ядре: libass, PGS, VobSub · L · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L811) Внешние субтитры и стиль · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L815) Поиск и загрузка субтитров · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L819) Trickplay-превью · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L823) Модель stats overlay и адаптивный буфер · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L827) Пропуск интро и титров [P1] · L · M4 · нет строк в каталоге проверок
- 🟡 [**PLAY-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L831) Google Cast и AirPlay [P1] · M · M5 · на устройствах ✅ 0/18
- 🟡 [**PLAY-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L835) Наш libmpv в Android-сборке приложения вместо jar media_kit · S · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L839) libdovi в сборке libmpv · M · M2 · нет строк в каталоге проверок
- 🟡 [**PLAY-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L843) Импорт маркеров интро и титров Plex и Jellyfin [P2] · M · M4 · нет строк в каталоге проверок
- 🟡 [**PLAY-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L847) Второй провайдер субтитров: Subdl или Podnapisi [P1] · M · M4 · на устройствах ✅ 0/63
- ⚪ [**PLAY-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L851) Blu-ray и образы дисков: всё играет само · L · M10
- ⚪ [**PLAY-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L856) Меню Blu-ray (HDMV) с переключателем «Показывать / Сразу фильм» · L · M10
- 🟡 [**PLAY-022**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L872) Таймер сна и «Вы ещё смотрите?» · M · M10 · на устройствах ✅ 2/82
- ⚪ [**PLAY-023**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L877) Тактильная отдача в такт звуку фильма (как DualSense на PS5) · L · M10
- 🟡 [**PLAY-AND-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L891) Спайк: встраивание плеера во Flutter без потери HDR · M · M0 · нет строк в каталоге проверок
- 🟡 [**PLAY-AND-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L895) Плагин `pa_player_android` на Media3 · L · M1 · нет строк в каталоге проверок
- ⚪ [**PLAY-AND-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L899) Media3 DataSource поверх ByteSource · M · M1
- 🟡 [**PLAY-AND-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L906) Аудио: FFmpeg-расширение и passthrough · M · M1 · на устройствах ✅ 0/7
- 🟡 [**PLAY-AND-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L911) HDR, Dolby Vision и AFR · M · M1 · на устройствах ✅ 0/8
- 🟡 [**PLAY-AND-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L915) Оверлей субтитров libass и PGS · M · M1 · на устройствах ✅ 0/10
- 🟡 [**PLAY-AND-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L919) Запасной движок libmpv на Android · M · M1 · на устройствах ✅ 0/6
- 🟡 [**PLAY-AND-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L926) MediaSession, фон и PiP · M · M1 · на устройствах ✅ 0/6
- 🟡 [**PLAY-AND-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L930) Интеграция с Android TV [P1] · M · M4 · нет строк в каталоге проверок
- 🟡 [**PLAY-AND-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L934) Stats overlay и матрица устройств · M · M1 · нет строк в каталоге проверок
- ⚪ [**PLAY-DSK-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L941) Спайк: libmpv во Flutter-десктопе · M · M0
- ⚪ [**PLAY-DSK-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L947) Плагин `pa_player_desktop` · L · M1
- ⚪ [**PLAY-DSK-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L951) HDR на десктопе · L · M1
- ⚪ [**PLAY-DSK-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L955) HW-декод и passthrough · M · M1
- ⚪ [**PLAY-DSK-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L959) Окна, полный экран и ввод · M · M1
- ⚪ [**PLAY-DSK-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L963) Системные медиаконтролы · S · M1
- ⚪ [**PLAY-DSK-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L967) Субтитры, зум, деинтерлейсинг и stats в mpv · M · M1
- ⚪ [**PLAY-DSK-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L971) AFR на десктопе [P2] · M · M10
- ⚪ [**PLAY-DSK-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L975) Замеры спайка libmpv на Windows, macOS и реальном Linux-композиторе · M · M1
- 🟡 [**PLAY-APL-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L982) `AlphaPlayerKit` и MPVKit (этап 1) · L · M5 · нет строк в каталоге проверок
- ⚪ [**PLAY-APL-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L986) Путь AVPlayer · M · M5
- ⚪ [**PLAY-APL-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L991) Мост ByteSource для Apple-движков · S · M5
- ⚪ [**PLAY-APL-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L996) Flutter-плагин `pa_player_apple` (iOS, iPadOS, macOS) · M · M5
- ⚪ [**PLAY-APL-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1001) Свой движок, шаг 1: FFmpeg → VideoToolbox → AVSampleBufferDisplayLayer (SDR) · L · M5
- ⚪ [**PLAY-APL-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1005) Свой движок, шаг 2: HDR10, HLG, DV P5 и P8.1 · L · M5
- ⚪ [**PLAY-APL-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1009) Свой движок, шаг 3: DV P7 → P8.1 на лету · M · M5
- ⚪ [**PLAY-APL-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1013) Аудио в своём движке · M · M5
- ⚪ [**PLAY-APL-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1017) AFR на tvOS и macOS · S · M5
- ⚪ [**PLAY-APL-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1021) Субтитры в своём движке · M · M5
- ⚪ [**PLAY-APL-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1025) Логика Auto и stats overlay на Apple · M · M5
- ⚪ [**PLAY-APL-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1029) Матрица устройств Apple · M · M5
- 🟡 [**PLAY-APL-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1033) Своя LGPL-2.1 сборка FFmpeg и libmpv для iOS и tvOS вместо MPVKit · L · M5 · нет строк в каталоге проверок

</details>

<details><summary><b>Интерфейс и ТВ</b> <code>▓▓▓▓▓▓░░░░ 65% (68/105)</code> · ⚪ 37 · 🔵 0 · 🟡 68 · ✅ 0</summary>

_UI, TV, DSN_

- 🟡 [**UI-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1040) Каркас Flutter-приложения · M · M0 · нет строк в каталоге проверок
- 🟡 [**UI-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1044) Адаптивная навигация · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1048) Тема из токенов и шрифты · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1052) Онбординг · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1056) Экран «Источники» и формы · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1060) Файловый браузер источника · S · M1 · нет строк в каталоге проверок
- 🟡 [**UI-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1064) Главная · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1068) Сетка библиотеки и контекстные меню · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1072) Detail фильма и страницы людей · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1076) Detail сериала, сезоны и эпизоды · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1080) Поиск · S · M1 · на устройствах ✅ 3/132
- 🟡 [**UI-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1084) Инбокс «Нужна проверка» и «Исправить матч» · M · M2 · на устройствах ✅ 1/63
- 🟡 [**UI-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1088) OSD плеера · L · M1 · на устройствах ✅ 0/1
- 🟡 [**UI-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1092) Панели дорожек и субтитров · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1096) Профили и родительский контроль · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1100) Настройки и «О программе» · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1104) Экран «Состояние» (диагностика) · S · M1 · на устройствах ✅ 2/56
- 🟡 [**UI-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1108) Экран загрузок [P1] · M · M4 · на устройствах ✅ 0/299
- 🟡 [**UI-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1112) Pairing по QR и коду · M · M3 · нет строк в каталоге проверок
- 🟡 [**UI-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1116) Локализация ru и en · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-023**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1120) Исправить баги со скриншотов дизайна 2026-11-14 · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-024**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1124) Приложение на Rust-ядре: медиатека, сканер, поиск, прогресс через `pa_core` · L · M2 · нет строк в каталоге проверок
- 🟡 [**UI-021**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1128) Доступность · M · M1 · нет строк в каталоге проверок
- ⚪ [**UI-022**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1132) Особенности платформ · M · M1
- 🟡 [**UI-025**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1137) Личные медиа: своя медиатека без распознавания · L · M3 · нет строк в каталоге проверок
- 🟡 [**UI-026**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1141) Внутренние баннеры уведомлений · M · M3 · нет строк в каталоге проверок
- 🟡 [**UI-027**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1145) Ввод текста на ТВ с телефона · M · M3 · на устройствах ✅ 0/18
- 🟡 [**UI-028**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1150) Простое добавление сетевой папки SMB · M · M3 · нет строк в каталоге проверок
- 🟡 [**UI-029**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1154) SMB на Windows и «Назад» в мастере добавления источника · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-030**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1158) SMB: вход, когда сервер не отдаёт список общих папок · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-031**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1162) SMB: сервер не показывает общие папки — ввести имя самому · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-032**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1166) Личные медиа: превью-кадры вместо плиток · M · M3 · нет строк в каталоге проверок
- 🟡 [**UI-033**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1170) Личные медиа: продолжение просмотра внутри библиотеки · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-034**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1174) Личные медиа: без выбора типа, «Перенести в Личное» у папки, отметка в списке источников · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-035**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1179) Файлы как в Nextcloud: загрузка с телефона, перенос, папки · L · M3 · нет строк в каталоге проверок
- ⚪ [**UI-036**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1184) Трейлеры: видео-баннер в карточке, на весь экран по «вверх» на пульте · M · M3
- ⚪ [**UI-054**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1191) Онлайн-трейлер внутри приложения на Linux, Windows и Kinolune OS · S · M10
- 🟡 [**UI-037**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1195) Просмотренность на кадрах серий и постерах: резкая и размытая части · M · M3 · на устройствах ✅ 0/7
- ⚪ [**UI-038**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1200) iOS и iPadOS: раннер Flutter-приложения, Files и ссылки · M · M5
- ⚪ [**UI-039**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1205) Загрузка файлов через браузер (web-upload) [P1] · M · M5
- ⚪ [**UI-040**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1209) Виджеты «Продолжить просмотр» [P2] · M · M5
- 🟡 [**UI-041**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1213) Настройки: обычные и расширенные · M · M10 · на устройствах ✅ 5/907
- 🟡 [**UI-042**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1217) Первый запуск в три шага · M · M10 · на устройствах ✅ 7/154
- 🟡 [**UI-043**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1221) Тихое распознавание · S · M10 · на устройствах ✅ 0/7
- 🟡 [**UI-044**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1225) Понятные ошибки и «Всё ли в порядке» · M · M10 · на устройствах ✅ 0/42
- 🟡 [**UI-045**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1229) Общий и голосовой поиск · M · M10 · на устройствах ✅ 3/132
- 🟡 [**UI-046**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1233) Новое устройство по QR — главный способ · M · M10 · на устройствах ✅ 0/36
- 🟡 [**UI-047**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1237) Режим «просто смотреть» · S · M10 · на устройствах ✅ 0/28
- 🟡 [**UI-049**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1245) Отметить просмотренные серии · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-052**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1249) Украинский язык интерфейса · M · M3 · на устройствах ✅ 0/7
- 🟡 [**UI-053**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1253) Индикатор доступности и предупреждение о синхронизации · M · M10 · на устройствах ✅ 0/74
- ⚪ [**UI-050**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1258) Пульт в «островке» iPhone (Dynamic Island и Live Activity) · M · M10
- ⚪ [**UI-051**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1270) Пульт в «островке» MacBook (вырез экрана и строка меню) · M · M10
- 🟡 [**UI-055**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1274) Серии сезона одной строкой: стрелки на компьютере, свайп на телефоне, пульт на ТВ · M · M10 · на устройствах ✅ 0/7
- 🟡 [**UI-056**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1284) Общая длительность и «осталось» у сериала, сезона и фильма · S · M10 · нет строк в каталоге проверок
- 🟡 [**UI-057**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1300) Онгоинги: когда выйдет следующая серия · M · M10 · на устройствах ✅ 0/21
- ⚪ [**UI-058**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1304) Первый запуск: «У меня ещё нет сервера» — как поставить серверную часть · M · M10
- 🟡 [**UI-060**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1308) Фокус клавиатуры и пульта в длинных ленивых списках · S · M1 · нет строк в каталоге проверок
- 🟡 [**UI-061**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1312) Крупный шрифт 200 % на остальных экранах · M · M1 · на устройствах ✅ 0/7
- 🟡 [**UI-062**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1317) Тактильная отдача на телефонах · M · M10 · на устройствах ✅ 0/16
- 🟡 [**UI-059**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1323) Linux: дерево доступности для Orca · S · M1 · на устройствах ✅ 0/7
- ⚪ [**UI-063**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1328) Меню по долгому нажатию на карточку: превью, размытый фон, вибро-отдача (как на iPhone) · M · M10
- 🟡 [**UI-064**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1343) Понятный статус «Устройство не в семье» у синхронизации через папку и «Аккаунт AniDB» своего сервера · S · M10 · на устройствах ✅ 0/70
- ⚪ [**UI-065**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1347) Звуки интерфейса на ТВ · M · M10
- 🟡 [**TV-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1354) Каркас tvOS-приложения на SwiftUI · S · M0 · нет строк в каталоге проверок
- ⚪ [**TV-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1358) Фокус-движок для Android TV во Flutter · L · M1
- ⚪ [**TV-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1364) TV-плотность компонентов · M · M1
- ⚪ [**TV-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1368) Специфика Android TV и производительность · M · M1
- ⚪ [**TV-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1372) Режим Big Picture на десктопе · M · M4
- 🟡 [**TV-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1376) tvOS: хранилище и навигационный каркас · M · M5 · нет строк в каталоге проверок
- ⚪ [**TV-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1381) tvOS: Главная, сетка и Detail · L · M5
- ⚪ [**TV-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1385) tvOS: источники и pairing с iPhone · M · M5
- ⚪ [**TV-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1389) tvOS: OSD плеера поверх AlphaPlayerKit · L · M5
- ⚪ [**TV-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1393) tvOS: Top Shelf и иконки · M · M5
- ⚪ [**TV-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1397) tvOS: профили, родительский контроль, настройки, «Состояние» · M · M5
- ⚪ [**TV-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1401) tvOS: раздел Twitch · L · M7
- ⚪ [**TV-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1405) tvOS: раздел «Музыка» · M · M6
- ⚪ [**TV-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1409) tvOS: баннеры уведомлений в приложении · S · M5
- 🟡 [**DSN-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2103) Инструмент и структура `design/` · S · M0 · нет строк в каталоге проверок
- 🟡 [**DSN-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2107) Токены W3C DTCG · M · M0 · нет строк в каталоге проверок
- 🟡 [**DSN-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2111) Пайплайн Style Dictionary и контраст-линт · S · M0 · нет строк в каталоге проверок
- 🟡 [**DSN-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2115) Набор иконок и конвейер · M · M1 · нет строк в каталоге проверок
- 🟡 [**DSN-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2119) Шрифты · S · M1 · нет строк в каталоге проверок
- 🟡 [**DSN-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2123) Бренд, иконки приложения, плейсхолдеры · L · M5 · нет строк в каталоге проверок
- 🟡 [**DSN-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2128) Иконки источников и сервисов · S · M4 · на устройствах ✅ 0/14
- ⚪ [**DSN-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2133) Макеты: TV как референс · L · M1
- ⚪ [**DSN-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2137) Макеты: музыка и Twitch · M · M6
- ⚪ [**DSN-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2141) Спецификация компонентов · M · M1
- ⚪ [**DSN-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2145) [M9] Полировка фокуса и параллакса · M · M9
- ⚪ [**DSN-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2149) [M9] Материалы Glass и Liquid Glass, динамический акцент · L · M9
- 🟡 [**DSN-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2155) [M9] Движение (motion) · M · M9 · на устройствах ✅ 0/7
- ⚪ [**DSN-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2161) Скриншоты для сторов · M · M10
- ⚪ [**DSN-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2165) [M9] Аудит визуальной консистентности · M · M9
- 🟡 [**DSN-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2169) Бренд: Apple-слои, MSIX, AppStream и иллюстрации пустых состояний · M · M5 · нет строк в каталоге проверок
- ⚪ [**DSN-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2174) Дизайн v2: концепция «одной умной главной» (уровень Netflix/Crunchyroll) · L · M10
- ⚪ [**DSN-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2178) Локальные рекомендации и изучение интересов · L · M10
- ⚪ [**DSN-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2182) Трейлеры: автопоиск, превью на карточке и внутри, выбор языка · M · M10
- ⚪ [**DSN-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2186) Реализация главной v2 во Flutter · L · M10
- ⚪ [**DSN-021**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2191) Полировка v2: анимации, переходы, пустые состояния, доступность · M · M10
- ⚪ [**DSN-022**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2196) Kinolune OS в духе экосистемы Apple: направление и макеты (делать последним) · M · M10
- ⚪ [**DSN-023**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2200) Kinolune OS в духе Apple: тема в образе · L · M10
- 🟡 [**DSN-024**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2204) Задел редизайна в ядре: материал «жидкое стекло» и его токены · M · M9 · нет строк в каталоге проверок
- 🟡 [**DSN-025**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2209) Задел редизайна в ядре: токены и примитивы движения · M · M9 · нет строк в каталоге проверок
- 🟡 [**DSN-026**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2214) Задел редизайна в ядре: API карточки с наведением и окошком-превью · M · M9 · нет строк в каталоге проверок
- 🟡 [**DSN-027**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2219) [M9] Логотип v2 в стиле Apple: иконки приложений и контейнера · M · M9 · нет строк в каталоге проверок

</details>

<details><summary><b>Синхронизация и сервер</b> <code>▓▓▓▓▓▓▓▓░░ 82% (37/45)</code> · ⚪ 8 · 🔵 0 · 🟡 37 · ✅ 0</summary>

_SYNC, SRV_

- 🟡 [**SYNC-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1416) `pa-sync`: модель, HLC, LWW и outbox · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1420) Протокол синхронизации · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1424) Эфемерная сессия воспроизведения · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1428) Сопоставление медиа между устройствами · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1432) Pairing устройств («семья устройств») · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1436) P2P-транспорт в LAN и выбор хаба · L · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1440) Синхронизация через хранилище · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1445) Хаб синхронизации на сервере · M · M4 · нет строк в каталоге проверок
- 🟡 [**SYNC-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1449) Профили в синхронизации · S · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1453) Синхронизация списка источников [P1] · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1457) Trakt [P1] · M · M3 · на устройствах ✅ 0/84
- 🟡 [**SYNC-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1461) Тесты сходимости и задержки handoff · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1465) Синхронизация категорий, тегов и оценок · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1469) Прогресс каждую секунду и мгновенная синхронизация · M · M10 · на устройствах ✅ 0/21
- 🟡 [**SYNC-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1473) Семья без настройки · M · M10 · на устройствах ✅ 0/49
- ⚪ [**SYNC-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1478) Кластерная синхронизация серверов (эпик) · L · M4
- 🟡 [**SYNC-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1482) Журнал каждого узла и векторы версий · M · M4 · нет строк в каталоге проверок
- 🟡 [**SYNC-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1486) Устойчивость к разным часам на узлах · M · M4 · на устройствах ✅ 0/21
- ⚪ [**SYNC-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1490) Состав кластера, новый узел и сборка мусора · L · M4
- ⚪ [**SYNC-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1495) Хаос-тесты кластера · M · M4
- 🟡 [**SRV-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1502) Каркас сервера · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1506) OpenAPI и контрактные тесты · S · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1510) Аутентификация и pairing клиентов · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1514) TLS и mDNS-анонс · S · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1518) Библиотеки на сервере · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-024**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1522) AniDB UDP и trickplay на сервере · M · M4 · на устройствах ✅ 0/74
- 🟡 [**SRV-025**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1526) Одна библиотека нескольких серверов в приложении · M · M4 · на устройствах ✅ 5/49
- 🟡 [**SRV-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1530) Media API и клиент своего сервера в ядре · L · M4 · на устройствах ✅ 0/78
- 🟡 [**SRV-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1536) Direct play · S · M4 · на устройствах ✅ 0/78
- 🟡 [**SRV-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1540) Транскод-менеджер · L · M4 · на устройствах ✅ 0/78
- ⚪ [**SRV-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1545) HW-ускорение и тон-маппинг · L · M4
- ⚪ [**SRV-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1550) Remux для AVPlayer и транскод аудио · M · M4
- 🟡 [**SRV-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1555) API задач и события WebSocket · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1559) «Оптимизировать для загрузки» [P1] · S · M4 · на устройствах ✅ 0/7
- ⚪ [**SRV-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1563) Удалённый доступ через iroh · L · M4
- ⚪ [**SRV-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1570) Веб-админка сервера · L · M4
- 🟡 [**SRV-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1575) Сервер одной командой: служба, зависимости, Docker · M · M4 · на устройствах ✅ 6/104
- 🟡 [**SRV-021**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1579) Настройка сервера из приложения: найти, подключить, выбрать папки · L · M4 · на устройствах ✅ 6/84
- 🟡 [**SRV-022**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1583) Несколько серверов — одна библиотека, все равны (федерация) · L · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-023**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1587) «Найден новый сервер — нажмите, чтобы настроить» (даже если приложение не запущено) · L · M4 · на устройствах ✅ 0/20
- 🟡 [**SRV-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1598) Хранилище и retention на сервере · M · M4 · нет строк в каталоге проверок
- ⚪ [**SRV-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1603) [full] Twitch-задачи на сервере · M · M7
- 🟡 [**SRV-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1609) Нагрузочные тесты и безопасность сервера · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1614) Сборки сервера · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1619) Сервер сообщает «идёт просмотр» (для обновлений ОС) · S · M8 · нет строк в каталоге проверок

</details>

<details><summary><b>Музыка</b> <code>▓▓▓▓▓▓▓░░░ 68% (13/19)</code> · ⚪ 6 · 🔵 0 · 🟡 13 · ✅ 0</summary>

_MUS_

- 🟡 [**MUS-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1626) Музыкальная библиотека: схема и скан тегов · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1630) Воспроизведение v1 через libmpv в аудиорежиме · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1634) Очередь и плейлисты · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1638) UI музыкальной библиотеки · L · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1642) Now Playing и мини-плеер · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1646) Тексты песен · M · M6 · на устройствах ✅ 0/49
- ⚪ [**MUS-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1650) Системная интеграция аудио · M · M6
- 🟡 [**MUS-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1654) Свой аудиодвижок `pa-audio` · L · M6 · нет строк в каталоге проверок
- ⚪ [**MUS-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1659) Bit-perfect вывод · L · M6
- ⚪ [**MUS-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1663) DSD · M · M6
- ⚪ [**MUS-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1667) Обёртки `pa-audio` для систем · M · M6
- 🟡 [**MUS-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1671) Музыка из Plex, Jellyfin и Subsonic, офлайн-альбомы [P1] · M · M6 · на устройствах ✅ 0/7
- ⚪ [**MUS-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1676) Android Auto [P2] · M · M10
- ⚪ [**MUS-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1680) CarPlay Audio [P2] · M · M10
- 🟡 [**MUS-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1684) Продолжение музыки на другом устройстве, скробблинг, эквалайзер [P1/P2] · M · M6 · на устройствах ✅ 0/63
- 🟡 [**MUS-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1688) Аудиорежим MPVKit на Apple (`AudioKit`) · S · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1692) Распознавание музыки по звуку (AcoustID/Chromaprint) · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1696) Аудиокниги: медиатека и плеер · L · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1700) Аудиокниги: распознавание и метаданные · M · M6 · нет строк в каталоге проверок

</details>

<details><summary><b>Twitch</b> <code>▓▓▓▓▓▓▓▓▓░ 86% (44/51)</code> · ⚪ 7 · 🔵 0 · 🟡 44 · ✅ 0</summary>

_TWI_

- 🟡 [**TWI-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1711) `pa-twitch`: клиент Helix · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1715) Вход через Device Code Flow · M · M7 · нет строк в каталоге проверок
- ⚪ [**TWI-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1719) Прототип режима «без логина» · M · M7
- 🟡 [**TWI-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1725) Воспроизведение: GQL → usher и удалённый конфиг · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1729) Запасной режим: официальный embed · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1733) Live: низкая задержка и реклама «как есть» · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1737) Модель данных Twitch в библиотеке · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1741) Главы и категории VOD · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1745) Уведомления «X в эфире» без облака · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1749) Live-чат: абстракция ChatSource · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1753) Эмоуты и бейджи · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1757) Отрисовка чата · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1761) UI раздела Twitch (Flutter) и брендинг · L · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1765) Плеер Twitch · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1769) Ключи синхронизации и выбор источника · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1776) [full] Чат-replay VOD онлайн · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1780) [full] Загрузчик VOD · L · M7 · на устройствах ✅ 0/5
- 🟡 [**TWI-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1784) [full] Запись live · L · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1789) [full] Хранилище, имена файлов, импорт, правила записи · M · M7 · нет строк в каталоге проверок
- ⚪ [**TWI-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1793) Канареечный тест Twitch в nightly CI · S · M7
- ⚪ [**TWI-021**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1798) Twitch на Android TV · M · M7
- 🟡 [**TWI-022**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1803) Мультипросмотр 2–4 стримов [P2] · M · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-023**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1807) Сторонние эмоуты 7TV, BetterTTV, FFZ в чате · M · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-024**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1811) Фильтры и ввод в чате · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-025**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1815) [full] Live DVR по окну плейлиста и «Смотреть с начала эфира» · M · M7 · на устройствах ✅ 0/5
- 🟡 [**TWI-026**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1819) [full] Архив стримов как сериал: стример → игра → части · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-027**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1823) Быстрый переход по стриму: «Пропустить болтовню» · S · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-028**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1827) [full] Сохранение «всё вместе»: видео, чат, игра, метаданные · M · M7 · на устройствах ✅ 0/7
- 🟡 [**TWI-029**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1831) Официальный плеер Twitch на Windows и Linux · M · M10 · на устройствах ✅ 0/1455
- 🟡 [**TWI-030**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1835) [full] Включить нативный плеер Twitch через подписанный конфиг · S · M10 · нет строк в каталоге проверок
- ⚪ [**TWI-031**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1839) Эпик: Twitch — полноценный клиент (запрос владельца 2026-11-25) · L · M10
- 🟡 [**TWI-032**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1844) Аватар и имя аккаунта Twitch в приложении · S · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-033**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1848) Фоллов и отписка из приложения · S · M10 · на устройствах ✅ 0/35
- 🟡 [**TWI-034**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1853) Обзор Twitch: категории, эфиры в категории, поиск стримеров · M · M10 · на устройствах ✅ 0/85
- 🟡 [**TWI-035**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1857) [full] Кнопка «Записать» в эфире и готовая запись по окончании · S · M10 · на устройствах ✅ 0/30
- ⚪ [**TWI-036**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1861) Страница канала целиком: эфир, записи, клипы, расписание, о канале · M · M10
- ⚪ [**TWI-037**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1867) «Ссылки канала»: панели под стримом (баннеры и ссылки) · M · M10
- ⚪ [**TWI-038**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1872) Чат на телефоне, пока эфир идёт на ТВ или компьютере · M · M10
- 🟡 [**TWI-039**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1876) Пузырь «Отправлено» с игривой анимацией · S · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-040**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1886) Клип из приложения · S · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-041**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1890) Чат рядом со встроенным плеером Twitch · M · M10 · на устройствах ✅ 0/5
- 🟡 [**TWI-042**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1894) Главы записей Twitch из GQL в плеере · S · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-043**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1899) Свежие превью эфиров при каждом открытии вкладки · S · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-044**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1904) Число зрителей везде: живое обновление и плавная «прокрутка» цифр · M · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-045**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1908) Вход в Twitch на всех своих устройствах (E2E через синхронизацию семьи) · M · M10 · на устройствах ✅ 0/14
- 🟡 [**TWI-046**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1913) «Сейчас в эфире» сверху главной приложения · M · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-047**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1918) Боковая панель фолловов с эфирами (как у Twitch на компьютере) · S · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-048**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1923) Низкая задержка: индикатор отставания и «Догнать эфир» · S · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-049**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1927) Удобный чат: ответы, упоминания, карточка зрителя, пауза прокрутки · M · M10 · на устройствах ✅ 0/51
- 🟡 [**TWI-050**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1932) Уведомления «в эфире» с кадром и кнопкой «Смотреть» · S · M10 · на устройствах ✅ 0/6
- 🟡 [**TWI-051**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1937) Мини-плеер эфира при переходах по приложению · M · M10 · на устройствах ✅ 0/41

</details>

<details><summary><b>Дистрибутив</b> <code>▓▓▓░░░░░░░ 33% (11/33)</code> · ⚪ 22 · 🔵 0 · 🟡 11 · ✅ 0</summary>

_DIST_

- 🟡 [**DIST-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1947) Прототип образа · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1951) Сборка образа в CI и политика подписи · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1955) Брендинг ОС · S · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1959) Установщик: обнаружение дисков (Go) · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1963) Установщик: разметка, `bootc install`, конфигурация, файл ответов · L · M8 · нет строк в каталоге проверок
- ⚪ [**DIST-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1967) Установщик: TUI (bubbletea) · M · M8
- 🟡 [**DIST-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1971) Live-ISO · M · M8 · нет строк в каталоге проверок
- ⚪ [**DIST-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1975) QEMU-тесты установки в CI · M · M8
- 🟡 [**DIST-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1979) `alpha-updated`: агент обновлений · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1983) Снапшоты `/var` и откат состояния · M · M8 · на устройствах ✅ 0/5
- ⚪ [**DIST-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1988) greenboot и тесты обновления и отката · M · M8
- ⚪ [**DIST-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1992) Каналы и поэтапная раскатка · M · M8
- 🟡 [**DIST-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1996) `alpha-admin`: бэкенд (Go) · L · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2000) `alpha-admin`: веб-интерфейс · L · M8 · на устройствах ✅ 0/36
- ⚪ [**DIST-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2004) Сервис хранилища и мастер пулов · L · M8
- ⚪ [**DIST-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2008) Обслуживание и уведомления · M · M8
- ⚪ [**DIST-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2012) Мастер замены диска · M · M8
- ⚪ [**DIST-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2016) Samba, пользователи и firewall · M · M8
- ⚪ [**DIST-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2021) Медиасервер в образе и VAAPI · M · M8
- ⚪ [**DIST-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2025) Вариант образа с NVIDIA [фаза 2] · L · M8
- ⚪ [**DIST-021**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2029) Веб-установщик для NAS без монитора [фаза 2] · M · M10
- ⚪ [**DIST-022**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2033) LUKS2 + TPM2 [фаза 2] · M · M10
- ⚪ [**DIST-023**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2037) Режим «Медиа-архив»: mergerfs + SnapRAID [фаза 2] · M · M10
- ⚪ [**DIST-024**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2041) Хостинг ISO · S · M8
- ⚪ [**DIST-025**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2045) (owner) Раннер с реальным железом · M · M8 · владелец
- ⚪ [**DIST-026**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2049) Переход на новую major-версию Fedora (45 → 46) · M · M10
- ⚪ [**DIST-027**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2053) Бэкапы и снапшоты пулов [P2] · L · M10
- 🟡 [**DIST-032**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2076) Wi-Fi и сеть прямо с главной · M · M8 · на устройствах ✅ 0/11
- ⚪ [**DIST-033**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2080) Сервер Kinolune: настройка с телефона в пару нажатий · M · M10
- ⚪ [**DIST-034**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2084) Установщик: подробный прогресс каждого шага (как в pacman) · M · M8
- ⚪ [**DIST-035**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2088) Обновления Kinolune OS из клиентского приложения · M · M8
- ⚪ [**DIST-036**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2092) Обновления ОС с экрана без пароля: уведомление и меню «Обновить» · M · M10
- ⚪ [**DIST-037**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2096) Загрузка и установка обновления: логотип и аккуратная полоса вместо отладочного текста · M · M10

</details>

<details><summary><b>Сборка и релизы</b> <code>▓▓▓▓▓░░░░░ 48% (26/54)</code> · ⚪ 28 · 🔵 0 · 🟡 8 · ✅ 18</summary>

_PKG, CI, REPO_

- ✅ [**REPO-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L213) Каркас монорепо · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L217) LICENSE, SPDX-заголовки и REUSE · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L221) CONTRIBUTING, CODE_OF_CONDUCT, SECURITY · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L225) DCO-проверка и линт заголовка PR · S · M0 · проверка на устройстве не нужна
- ⚪ [**REPO-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L229) (owner) CODEOWNERS, rulesets и окружения · S · M0 · владелец
- ✅ [**REPO-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L233) Шаблоны issue и PR, метки как код · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L237) AGENTS.md и CLAUDE.md для агентов · S · M0 · проверка на устройстве не нужна
- ⚪ [**REPO-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L241) Закрепить toolchain, `just bootstrap`, Dev Container · M · M0
- ✅ [**REPO-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L245) Политика секретов · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L249) release-please (manifest mode) · S · M0 · проверка на устройстве не нужна
- ⚪ [**REPO-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L254) (owner) Подготовка и переключение репо в публичный режим · S · M0 · владелец
- ✅ [**REPO-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L258) Инструменты ROADMAP: `just roadmap lint` и `just roadmap next` · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L262) Dependabot или Renovate · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L266) Аккуратная структура репозитория · M · M10 · проверка на устройстве не нужна
- ✅ [**REPO-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L270) Живая страница прогресса в ветке `progress` · M · M0 · проверка на устройстве не нужна
- ✅ [**CI-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L277) `rust.yml`: fmt, clippy, nextest · S · M0 · проверка на устройстве не нужна
- ✅ [**CI-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L281) Безопасный CI для PR из форков · S · M0 · проверка на устройстве не нужна
- ✅ [**CI-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L285) `cargo deny` и `cargo audit` · S · M0 · проверка на устройстве не нужна
- ⚪ [**CI-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L289) Матрица Rust-таргетов и sccache · M · M0
- ⚪ [**CI-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L293) `flutter.yml` · M · M0
- ⚪ [**CI-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L297) `android.yml`: нативные модули и эмулятор · M · M1
- ⚪ [**CI-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L301) `apple.yml` на macOS-runner · M · M0
- ✅ [**CI-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L305) Кэш и раздача артефактов FFmpeg и libmpv · S · M1 · проверка на устройстве не нужна
- ⚪ [**CI-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L309) Golden-скриншоты Flutter по плотностям · S · M1
- ⚪ [**CI-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L313) Eval распознавания на каждый PR · S · M2
- ⚪ [**CI-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L317) Nightly и релизный пайплайн · M · M1
- ✅ [**CI-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L321) Сетевые интеграционные тесты · M · M1 · проверка на устройстве не нужна
- ✅ [**CI-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L326) Gradle в CI без падений на HTTP 429 от Maven Central · S · M0 · проверка на устройстве не нужна
- ⚪ [**PKG-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2227) Раскладка артефактов, подписи и `releases.json` · S · M1
- ⚪ [**PKG-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2233) Linux: AppImage, deb, rpm · M · M1
- ⚪ [**PKG-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2238) Flathub · M · M10
- ⚪ [**PKG-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2242) AUR · S · M10
- ⚪ [**PKG-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2246) Windows: установщик, автообновление, подпись · M · M1
- ⚪ [**PKG-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2250) winget · S · M10
- ⚪ [**PKG-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2254) [store] Microsoft Store · M · M10
- ⚪ [**PKG-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2258) macOS: DMG, нотаризация, обновления, Homebrew · M · M5
- ⚪ [**PKG-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2262) Android: APK в GitHub Releases · S · M1
- ⚪ [**PKG-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2266) F-Droid · L · M10
- ⚪ [**PKG-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2270) (owner) [store] Google Play · L · M10 · владелец
- ⚪ [**PKG-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2274) (owner) Apple Developer Program и конвейер TestFlight · M · M5 · владелец
- ⚪ [**PKG-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2278) Пакет для ревью App Store · M · M10
- ⚪ [**PKG-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2282) Матрица флейворов store и full по каналам · S · M1
- ⚪ [**PKG-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2286) [store] Чаевые через IAP или удаление экрана донатов · M · M10
- ⚪ [**PKG-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2290) Пакет соответствия LGPL · M · M1
- ⚪ [**PKG-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2294) Автообновление десктопа: каналы и UX · M · M5
- 🟡 [**PKG-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2298) Обновление из приложения (full-флейвор) · M · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2302) macOS: неподписанная сборка приложения в GitHub Releases · M · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2306) Windows: портативная сборка приложения в GitHub Releases · M · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-021**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2310) macOS: падение при старте видео (CoreAudio, alpha.11) и проверка воспроизведения в CI · S · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-022**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2315) Установщик Windows и автообновление на Windows, macOS и Linux · M · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-023**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2319) Репозитории APT и DNF: установка из терминала и обновление через `apt upgrade` / `dnf upgrade` · M · M8 · нет строк в каталоге проверок
- 🟡 [**PKG-024**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2324) Тихие обновления · S · M10 · на устройствах ✅ 0/16
- 🟡 [**PKG-025**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2328) Предрелизная проверка сборки на сервере сборки · M · M10 · нет строк в каталоге проверок
- ⚪ [**PKG-026**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2332) Сборка для Linux на ARM (aarch64) · M · M10

</details>

<details><summary><b>Качество и тесты</b> <code>▓▓▓▓▓▓░░░░ 55% (11/20)</code> · ⚪ 9 · 🔵 0 · 🟡 3 · ✅ 8</summary>

_QA_

- ✅ [**QA-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2340) Тест-стратегия · S · M0 · проверка на устройстве не нужна
- 🟡 [**QA-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2344) Тестовые медиа-сэмплы · M · M0 · на устройствах ✅ 0/2
- ⚪ [**QA-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2348) Матрица воспроизведения (smoke) · M · M1
- ⚪ [**QA-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2352) E2E-тесты Flutter · M · M1
- ✅ [**QA-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2356) Фаззинг · M · M3 · проверка на устройстве не нужна
- ✅ [**QA-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2361) Бюджеты производительности UI · M · M1 · проверка на устройстве не нужна
- 🟡 [**QA-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2365) Тесты на плохой сети · M · M1 · на устройствах ✅ 0/7
- ⚪ [**QA-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2369) Релизный чек-лист · S · M1
- 🟡 [**QA-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2373) Аудит доступности и локализации · M · M1 · на устройствах ✅ 0/14
- ✅ [**QA-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2377) Модель угроз и ревью безопасности · M · M4 · проверка на устройстве не нужна
- ⚪ [**QA-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2381) (owner) Лаборатория устройств и бета-программа · M · M1 · владелец
- ⚪ [**QA-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2385) Отчёты об ошибках от пользователей по кнопке (после редизайна) · M · M10
- ⚪ [**QA-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2389) (owner) Дежурный агент по почте: исправление ошибок из отчётов · S · M10 · владелец
- ✅ [**QA-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2394) Каталог проверок: все кнопки, меню и функции на всех платформах · M · M3 · проверка на устройстве не нужна
- ✅ [**QA-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2398) Исправления по каталогу проверок · M · M3 · проверка на устройстве не нужна
- ✅ [**QA-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2402) Живые e2e-тесты: настоящее приложение, сеть и SMB · M · M10 · проверка на устройстве не нужна
- ✅ [**QA-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2407) Живые тесты на Windows: настоящее установленное приложение · M · M10 · проверка на устройстве не нужна
- ⚪ [**QA-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2412) Живые тесты на macOS: настоящее приложение, захват экрана и клики · M · M10
- ⚪ [**QA-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2417) Живые тесты на симуляторе iPhone и iPad · M · M10
- ⚪ [**QA-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2422) (owner) Проход с экранными чтецами на устройствах · M · M1 · владелец

</details>

<details><summary><b>Документы и право</b> <code>▓▓▓▓░░░░░░ 44% (18/41)</code> · ⚪ 23 · 🔵 0 · 🟡 0 · ✅ 18</summary>

_DOC, LEGAL, COMM, DEC_

- ✅ [**DEC-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L135) (owner) Сделать `DenisHumen/kinolune` публичным; решить судьбу `project_alpha-releases` · S · M0 · проверка на устройстве не нужна
- ✅ [**DEC-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L139) (owner) Лицензия кода: MPL-2.0 (рекомендация) или GPL-3.0 · S · M0 · проверка на устройстве не нужна
- ✅ [**DEC-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L143) (owner) Донаты в store-сборках: без ссылок или «чаевые» через IAP · S · M5 · проверка на устройстве не нужна
- ✅ [**DEC-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L147) (owner) Название и бренд продукта (и имя NAS-ОС) · S · M1 · проверка на устройстве не нужна
- ✅ [**DEC-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L151) (owner) Юридическая позиция по кодекам (H.264/HEVC/AAC, RPM Fusion, своя сборка FFmpeg на сервере) · S · M4 · проверка на устройстве не нужна
- ✅ [**DEC-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L155) (owner) Twitch без логина: публичные данные через GQL или только вход через Device Code Flow · S · M7 · проверка на устройстве не нужна
- ⚪ [**DEC-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L159) (owner) Аккаунты и юрисдикция: Apple Developer, Google Play, SignPath, Microsoft Store · S · M1 · владелец
- ✅ [**DEC-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L163) (owner) Ключ TMDB в открытом коде: встроенный ключ проекта по умолчанию или обязательный свой ключ · S · M2 · проверка на устройстве не нужна
- ⚪ [**DEC-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L198) (owner) Референс дизайна сайта и VPS для сайта-визитки · S · M10 · владелец
- ⚪ [**DEC-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L202) (owner) Железо для Kinolune OS: управление и своё устройство · S · M10 · владелец
- ✅ [**DOC-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2457) Базовый набор ADR · M · M0 · проверка на устройстве не нужна
- ⚪ [**DOC-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2461) Настройка среды разработчика · S · M0
- ✅ [**DOC-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2465) Обзор архитектуры · M · M1 · проверка на устройстве не нужна
- ✅ [**DOC-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2469) Документация API · S · M4 · проверка на устройстве не нужна
- ✅ [**DOC-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2474) Пользовательская документация: приложение · M · M1 · проверка на устройстве не нужна
- ⚪ [**DOC-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2478) Пользовательская документация: сервер · M · M4
- ⚪ [**DOC-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2482) Пользовательская документация: NAS-ОС · M · M8
- ⚪ [**DOC-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2486) Пользовательская документация: Twitch и музыка · S · M7
- ⚪ [**DOC-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2491) Runbooks · M · M7
- ⚪ [**DOC-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2495) Отчёт о качестве распознавания · M · M10
- ⚪ [**DOC-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2499) Пошаговые руководства «для чайника»: как поставить и настроить сервер · L · M10
- ⚪ [**LEGAL-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2506) (owner) Письмо в TMDB · S · M0 · владелец
- ✅ [**LEGAL-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2510) Таблица условий провайдеров · M · M1 · проверка на устройстве не нужна
- ✅ [**LEGAL-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2514) Лицензии данных маппингов аниме · S · M1 · проверка на устройстве не нужна
- ⚪ [**LEGAL-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2518) (owner) Патенты кодеков, Dolby и DTS · M · M4 · владелец
- ✅ [**LEGAL-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2522) Проверка названия и товарных знаков · S · M0 · проверка на устройстве не нужна
- ⚪ [**LEGAL-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2526) (owner) Twitch: ToS, Developer Agreement, регистрация приложения · M · M7 · владелец
- ✅ [**LEGAL-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2530) Политика конфиденциальности · S · M1 · проверка на устройстве не нужна
- ⚪ [**LEGAL-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2534) Политика донатов в сторах · S · M10
- ✅ [**LEGAL-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2539) Аудит лицензий зависимостей и ассетов · M · M1 · проверка на устройстве не нужна
- ⚪ [**LEGAL-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2544) Юридические вопросы дистрибутива · M · M8
- ⚪ [**COMM-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2590) (owner) FUNDING.yml и площадки донатов · S · M0 · владелец
- ✅ [**COMM-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2594) GitHub Discussions и запросы функций · S · M0 · проверка на устройстве не нужна
- ✅ [**COMM-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2598) README на русском и английском · S · M0 · проверка на устройстве не нужна
- ⚪ [**COMM-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2602) Good first issues из ROADMAP · S · M1
- ⚪ [**COMM-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2607) (owner) Каналы общения и анонсы · S · M1 · владелец
- ⚪ [**COMM-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2611) Переводы силами сообщества · S · M10
- ⚪ [**COMM-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2616) Промо-ролики высочайшего качества · L · M10
- ⚪ [**COMM-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2620) Запуск и продвижение: аудитория до подписки · M · M10
- ⚪ [**COMM-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2624) Короткие смешные ролики для TikTok через Blender · M · M10
- ⚪ [**COMM-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2629) Видео-руководства на YouTube: 3D-ролики в Blender и запись установки дистрибутива с озвучкой на трёх языках · L · M10

</details>

<details><summary><b>Сайт</b> <code>▓▓▓░░░░░░░ 29% (2/7)</code> · ⚪ 5 · 🔵 0 · 🟡 1 · ✅ 1</summary>

_SITE_

- 🟡 [**SITE-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2556) Каркас сайта · M · M1 · на устройствах ✅ 0/35
- ⚪ [**SITE-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2561) Страница «Скачать» · M · M10
- ✅ [**SITE-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2565) Документация и API на сайте · S · M4 · проверка на устройстве не нужна
- ⚪ [**SITE-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2570) Хостинг подписанных манифестов · S · M1
- ⚪ [**SITE-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2575) Донаты и публичный roadmap · S · M1
- ⚪ [**SITE-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2579) (owner) Домен и поддомен загрузок · S · M8 · владелец
- ⚪ [**SITE-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2583) Сайт-визитка на VPS: скачать всё одной кнопкой, QR в сторы, ISO, документация · L · M10

</details>

<details><summary><b>Заготовки подписки</b> <code>▓▓▓▓▓░░░░░ 50% (4/8)</code> · ⚪ 4 · 🔵 0 · 🟡 0 · ✅ 4</summary>

_SUB_

- ✅ [**SUB-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2661) Стратегия и ADR готовности к подписке · S · M10 · проверка на устройстве не нужна
- ✅ [**SUB-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2665) `Entitlements`: одна точка решения доступности · S · M10 · проверка на устройстве не нужна
- ✅ [**SUB-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2670) `ApiKeySource`: ключи провайдеров в одном месте · S · M10 · проверка на устройстве не нужна
- ✅ [**SUB-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2675) `SyncBackend`: общий интерфейс доставки журнала · M · M10 · проверка на устройстве не нужна
- ⚪ [**SUB-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2680) `Notifier`: уведомления через один интерфейс · S · M10
- ⚪ [**SUB-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2685) `RemoteAccess`: транспорт вне дома · S · M10
- ⚪ [**SUB-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2690) `AiProvider`: модель для ИИ-функций · S · M10
- ⚪ [**SUB-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2695) Канал обновлений «бета» · S · M10

</details>

<details><summary><b>Эксперименты</b> <code>░░░░░░░░░░ 0% (0/11)</code> · ⚪ 11 · 🔵 0 · 🟡 0 · ✅ 0</summary>

_M11, M12, M17_

- ⚪ [**META-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L712) LLM-fallback по opt-in · M · M17
- ⚪ [**PLAY-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L860) Меню Blu-ray BD-J (Java) на компьютере и сервере [может быть] · L · M12
- ⚪ [**DIST-028**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2058) ТВ-оболочка ОС: исследование и ADR [может быть] · S · M12
- ⚪ [**DIST-029**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2062) Kinolune-сессия: вход сразу в полноэкранный Kinolune [может быть] · L · M12
- ⚪ [**DIST-030**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2066) Переключение «Рабочий стол ↔ Kinolune» и доработанный KDE Plasma [может быть] · M · M12
- ⚪ [**DIST-031**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2071) Системные настройки внутри оболочки [может быть] · L · M12
- ⚪ [**EXT-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2640) watchOS и visionOS: исследование и ADR [P2] · S · M11
- ⚪ [**EXT-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2644) Apple Watch: пульт воспроизведения [P2] · L · M11
- ⚪ [**EXT-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2648) Apple Watch: уведомления и «сейчас играет» [P2] · M · M11
- ⚪ [**EXT-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2652) visionOS: экспериментальный клиент [P2] · L · M11
- ⚪ [**SUB-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2728) [cloud] ИИ-функции Kinolune+ · L · M17

</details>

<details><summary><b>Подписка</b> <code>░░░░░░░░░░ 0% (0/24)</code> · ⚪ 24 · 🔵 0 · 🟡 0 · ✅ 0</summary>

_M13_

- ⚪ [**DEC-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L206) (owner) Статус «трейдера» по EU DSA для продажи Kinolune+ физлицом · S · M13 · владелец
- ⚪ [**SUB-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2700) [cloud] Аккаунт и оплата Kinolune+ · L · M13
- ⚪ [**SUB-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2708) [cloud] Наш ретранслятор для доступа вне дома · M · M13
- ⚪ [**SUB-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2713) [cloud] Облачная синхронизация и бэкап (E2E) · M · M13
- ⚪ [**SUB-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2718) [cloud] Push-уведомления · M · M13
- ⚪ [**SUB-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2723) [cloud] Прокси метаданных и субтитров с квотами · M · M13
- ⚪ [**SUB-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2733) Магазины: модель продажи · M · M13
- ⚪ [**SUB-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2738) Юридическое: условия, конфиденциальность, налоги · M · M13
- ⚪ [**SUB-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2742) Сайт и стратегия v3 · S · M13
- ⚪ [**SUB-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2751) ADR: аккаунты, достижения, бэкенд и админка · M · M13
- ⚪ [**SUB-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2761) Ядро достижений `pa-achievements` · L · M13
- ⚪ [**SUB-021**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2766) Достижения, которые интересно получать: типы условий и первые наборы · M · M13
- ⚪ [**SUB-022**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2771) [cloud] Редкость достижений · M · M13
- ⚪ [**SUB-023**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2781) Достижения в приложении · M · M13
- ⚪ [**SUB-024**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2786) [cloud] Бэкенд на Rust · L · M13
- ⚪ [**SUB-025**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2792) [cloud] Кластер Kubernetes на трёх VPS · L · M13
- ⚪ [**SUB-026**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2797) [cloud] Веб-админка · L · M13
- ⚪ [**SUB-027**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2802) [cloud] Баны с причиной и отменой подписки · M · M13
- ⚪ [**SUB-028**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2807) [cloud] Подарочные коды на 1, 2 и 3 месяца · M · M13
- ⚪ [**SUB-029**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2812) [cloud] Доступ агентов к бэкенду и админке · M · M13
- ⚪ [**SUB-030**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2817) [cloud] Статистика и обратная связь в админке · M · M13
- ⚪ [**SUB-031**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2822) [cloud] Пульт в «островке» через наше облако · M · M13
- ⚪ [**SUB-032**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2826) [cloud] Облачные аккаунты: принципы с первого дня · M · M13
- ⚪ [**SUB-033**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2830) [cloud] Защита Kinolune+ от обхода [P1] · L · M13

</details>

<details><summary><b>Социальное</b> <code>░░░░░░░░░░ 0% (0/7)</code> · ⚪ 7 · 🔵 0 · 🟡 0 · ✅ 0</summary>

_M15_

- ⚪ [**SOC-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3144) ADR социальных функций · M · M15
- ⚪ [**SOC-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3149) Публичный профиль: никнейм, аватар, видимость · M · M15
- ⚪ [**SOC-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3154) Друзья · M · M15
- ⚪ [**SOC-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3159) Что смотрят друзья и их достижения · M · M15
- ⚪ [**SOC-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3164) Дашборды на аккаунте · M · M15
- ⚪ [**SOC-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3169) Передача файлов между друзьями со сквозным шифрованием · L · M15
- ⚪ [**SOC-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3174) Модерация и безопасность социальных функций · M · M15

</details>

<details><summary><b>Экосистема</b> <code>░░░░░░░░░░ 0% (0/20)</code> · ⚪ 20 · 🔵 0 · 🟡 0 · ✅ 0</summary>

_M16_

- ⚪ [**QA-021**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2426) Финальный аудит: карта проекта по файлам с отметками · S · M16
- ⚪ [**QA-022**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2430) Финальный аудит: качество и надёжность кода · L · M16
- ⚪ [**QA-023**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2434) Финальный аудит: улучшения по итогам · L · M16
- ⚪ [**QA-024**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2438) Red team: взлом собственной системы на отдельном VPS · L · M16
- ⚪ [**QA-025**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2442) Blue team: закрытие уязвимостей · L · M16
- ⚪ [**QA-026**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2446) Устойчивость: нагрузка и попытки «положить» систему · M · M16
- ⚪ [**QA-027**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2450) Повторные живые тесты настоящих приложений после аудита · L · M16
- ⚪ [**ECO-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3185) ADR и протокол «приложение ↔ сервер» · M · M16
- ⚪ [**ECO-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3190) Подключение приложений к серверу: одноразовый код, QR, логин · M · M16
- ⚪ [**ECO-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3195) Приём файлов на сервере · M · M16
- ⚪ [**ECO-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3200) «Присланное» в Kinolune · M · M16
- ⚪ [**ECO-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3205) События и синхронизация состояния присланного · S · M16
- ⚪ [**ECO-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3210) Тестовый поставщик и общий e2e · S · M16
- ⚪ [**ECO-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3215) Universal Video Downloader: отправка на сервер Kinolune (в репозитории UVD) · M · M16
- ⚪ [**ECO-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3220) Kinolune desktop как поставщик · S · M16
- ⚪ [**ECO-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3225) [cloud] Экосистема вне дома через облако · M · M16
- ⚪ [**ECO-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3229) UVD ↔ запущенный Kinolune: сопряжение через профиль и общие папки · L · M16
- ⚪ [**ECO-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3233) Живая карточка скачивания из UVD в Kinolune · M · M16
- ⚪ [**ECO-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3237) Отслеживание новых серий из UVD на карточке сериала Kinolune · M · M16
- ⚪ [**ECO-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3241) [cloud] UVD ↔ Kinolune через облако на всех устройствах · M · M16

</details>

<details><summary><b>Диски</b> <code>░░░░░░░░░░ 0% (0/6)</code> · ⚪ 6 · 🔵 0 · 🟡 0 · ✅ 0</summary>

_M14_

- ⚪ [**LIB-026**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L613) Копирование дисков: вопрос открыт (blocked: LEGAL-011) · L · M14
- ⚪ [**PLAY-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L864) Kinolune как Blu-ray/DVD-плеер: смотреть диск прямо с привода · M · M14
- ⚪ [**PLAY-021**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L868) (owner) Защищённые Blu-ray: лицензия AACS для воспроизведения · M · M14 · владелец
- ⚪ [**UI-048**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1241) Баннер «Найден диск» на всех устройствах · S · M14
- ⚪ [**MUS-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L1704) Аудио-CD в FLAC одним нажатием (blocked: LEGAL-011) · M · M14
- ⚪ [**LEGAL-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2548) Копирование дисков и позиционирование продукта в ЕС и других странах · S · M14

</details>

<details><summary><b>Баги</b> <code>▓▓▓▓▓▓▓░░░ 74% (45/61)</code> · ⚪ 16 · 🔵 0 · 🟡 45 · ✅ 0</summary>

_BUG_

- 🟡 [**BUG-001**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2841) [P0] Память растёт при каждом открытии и закрытии плеера · M · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-002**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2845) [P1] Подвисание в первые 10 секунд первого просмотра по SMB · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-003**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2852) [P1] Состояние ошибки плеера «залипает» после безвредного сообщения mpv · S · M10 · на устройствах ✅ 0/7
- 🟡 [**BUG-004**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2856) [P1] Папка, найденная в сети, сохраняется по IP, а не по имени · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-005**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2860) [P2] Файлы из «свалки» показываются как фильм «clip» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-006**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2864) [P2] Белая вертикальная линия на карточке «Продолжить» · S · M10 · на устройствах ✅ 0/7
- 🟡 [**BUG-007**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2868) [P1] Тест шины событий pa_core зависает в CI · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-008**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2872) [P2] Долгие потоки ядра (синхронизация, поиск в сети) отписываются только со следующим событием · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-009**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2876) [P0] Медиа с верной подсказкой не распознаётся само — пользователя заставляют подтверждать вручную · M · M10 · на устройствах ✅ 0/7
- 🟡 [**BUG-010**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2880) [P1] База аниме не обновляется: сжатый выпуск читается как текст · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-011**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2884) [P1] Фильм с единственным верным кандидатом «Название: подзаголовок» не распознаётся сам · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-012**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2888) [P2] Строка «… стоит проверить» на главной и счётчик проверки в настройках не обновляются после распознавания · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-013**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2892) [P2] «Источники» показывают сырую английскую ошибку хранилища ключей · S · M10 · на устройствах ✅ 0/7
- 🟡 [**BUG-014**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2896) [P2] Серии нераспознанного сериала подписаны по-английски «Episode N» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-015**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2900) [P2] При перемотке в плеере падает построение семантики (`Null check operator` в `_updateSemanticsNodeGeometry`) · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-016**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2905) [P2] Плашка о хранилище ключей остаётся поверх видео в плеере · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-017**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2909) [P2] `tools/qa/e2e/run.sh` не собирает приложение в свежем клоне: нет шрифтов Inter · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-018**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2914) [P0] Папка SMB сканируется, но медиатека пуста: одна паника на имени файла рушит весь скан · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-019**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2919) [P0] На странице сериала не добраться до серий: длинный сезон уходит за край экрана · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-020**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2924) [P1] Пробел или «Воспроизвести» в конце серии запускает ту же серию заново вместо следующей · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-021**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2929) [P2] Фильм из нескольких частей показывает длительность только первой части · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-022**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2934) [P2] Windows: пути со смешанными разделителями · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-023**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2939) [P2] Фильм с точным оригинальным названием уходит на проверку: имя файла сравнивается с русским переводом · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-024**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2944) [P2] Диагностический отчёт на Windows: версия без номера сборки, пустой config.txt, не сказано, куда сохранён · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-025**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2949) [P2] Нажатие на уже выбранный раздел в левой панели не возвращает к списку раздела · S · M10 · на устройствах ✅ 0/7
- ⚪ [**BUG-027**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2954) [P2] Windows: клик по выбранному разделу не закрыл страницу фильма (BUG-025 не воспроизведена) · S · M10
- 🟡 [**BUG-026**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2959) [P0] Twitch: прямой эфир и запись открываются серым экраном, помогает только перезапуск · M · M10 · на устройствах ✅ 0/14
- 🟡 [**BUG-028**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2964) [P0] Linux: прямой эфир Twitch открывается чёрным экраном, видео не идёт · M · M10 · нет строк в каталоге проверок
- ⚪ [**BUG-029**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2969) [P1] Linux: встроенный плеер Twitch после рекламной паузы падает с «There was a network error… (Error #2000)» · M · M10
- 🟡 [**BUG-030**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2977) [P1] Приложение никогда не скачивает удалённую настройку: опубликованная serial 3 (нативный плеер Twitch) не применяется · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-031**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2982) [P1] Установленная ОС не может обновиться: следит за `ghcr.io/denishumen/alpha-os:stable`, такого тега нет · M · M8 · нет строк в каталоге проверок
- ⚪ [**BUG-032**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2988) [P2] Установщик: «извлеките флешку и перезагрузите» ломает live-систему · S · M8
- ⚪ [**BUG-033**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2993) [P3] Установщик: первый экран выбора языка — латиницей вместо кириллицы · S · M8
- ⚪ [**BUG-034**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L2998) [P3] ОС: в интерфейсах видны старые имена проекта и подсказка Cockpit · S · M8
- 🟡 [**BUG-035**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3003) [P0] Нативный плеер Twitch: эфир не играет (fMP4-сегменты), чат зависает на подключении · M · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-036**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3008) [P0] Чат Twitch со входом бесконечно висит на «Подключение к чату…» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-037**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3013) [P0] CI: «Android store bundle» падает на `jna-5.19.1.aar` после PLAY-AND-003 · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-038**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3018) [P1] CI: три Rust-теста иногда падают на раннерах GitHub и блокируют слияние · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-040**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3023) [P0] Синхронизация через папку принимает поддельные операции: смена адреса источника уводит сохранённый пароль · M · M10 · на устройствах ✅ 0/98
- 🟡 [**BUG-041**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3028) [P1] Сервер: доверие к loopback действует и для запросов через локальный обратный прокси · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-042**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3034) [P2] Сервер без TLS не проверяет `Host`: DNS rebinding к доверию loopback · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-043**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3040) [P2] Вход в семью без кода: поток запросов вытесняет настоящий, сверка всего 32 бита · S · M10 · на устройствах ✅ 0/14
- 🟡 [**BUG-044**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3045) [P1] Сервер в Docker: ключ хранилища секретов лежит в том же томе, что и секреты · S · M10 · нет строк в каталоге проверок
- ⚪ [**BUG-045**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3050) [P1] Twitch: отозванное из семьи устройство сохраняет действующий refresh token общей пары · S · M10
- 🟡 [**BUG-046**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3055) [P2] Первое подключение к своему серверу: отпечаток из mDNS не защищает от посредника, пароль уходит по `http://` без предупреждения · M · M10 · на устройствах ✅ 0/28
- 🟡 [**BUG-047**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3060) [P1] CI: ключ подписи релизов приложения не в защищённом окружении, без ключа релиз выходит неподписанным · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-048**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3065) [P1] NAS-ОС: `alpha-admin` считает CGNAT 100.64/10 домашней сетью · S · M8 · нет строк в каталоге проверок
- 🟡 [**BUG-060**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3070) [P1] SMB: SIGSEGV в `smb2_destroy_context` после отказанного входа, когда параллельно работают другие соединения · S · M1 · нет строк в каталоге проверок
- ⚪ [**BUG-061**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3075) [P2] Linux/Windows: ссылка `kinolune://twitch/live/&lt;login&gt;` при холодном старте открывает «Открыть на Twitch · Воспроизведение появится в следующих версиях» · S · M10
- 🟡 [**BUG-062**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3080) [P2] Android e2e: интеграционные тесты Media3 зависают на свежей установке · S · M1 · нет строк в каталоге проверок
- ⚪ [**BUG-063**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3085) [P2] ТВ: форма источника без начального фокуса, слабая подсветка фокуса в листе «Добавить источник» · S · M1
- 🟡 [**BUG-064**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3092) [P2] Поиск в настройках не находит «Плеер» (Media3) и «Звук» (passthrough) · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-070**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3097) [P1] Linux: значок «Нет сети» на главной при работающей сети без NetworkManager · S · M1 · на устройствах ✅ 0/1
- ⚪ [**BUG-071**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3102) [P2] Музыка: мини-плеер внизу нельзя закрыть — он висит всегда · S · M6
- ⚪ [**BUG-072**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3106) [P1] Синхронизация: приложение не подсказывает объединить устройства — без этого её не найти · M · M4
- ⚪ [**BUG-073**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3110) [P2] Apple: `just apple tv-core` из корня репозитория не находит скрипт сборки ядра · S · M5
- ⚪ [**BUG-074**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3114) [P2] tvOS: сборка под generic-симулятор падает при линковке x86_64 · S · M5
- ⚪ [**BUG-069**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3119) Twitch: нативный плеер эфира «гоняется» за прямым эфиром — то ускоряет, то замедляет · S · M1
- ⚪ [**BUG-066**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3124) [P1] Linux: чат рядом с эфиром Twitch теряет фокус ввода — фокус всё время уходит в плеер · S · M10
- ⚪ [**BUG-068**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3129) [P1] Linux, NVIDIA: интерфейс только в нижней левой четверти окна; открытие клипа Twitch роняет приложение · S · M1
- ⚪ [**BUG-065**](https://github.com/DenisHumen/kinolune/blob/0c028991c24b42b35c122946a445a414b7f4d15e/docs/ROADMAP.md#L3134) [P1] Linux: клипы Twitch не воспроизводятся — «This video is either unavailable or not supported in this browser (Error #4000)» · M · M1

</details>

---

**Статусы.** ⚪ не начато — `[ ]` и нет открытого PR; 🔵 в работе — `[ ]` и открыт PR с `[ID]` в заголовке или ветка `тип/ID-…`; 🟡 сделано, не проверено — `[x]`, но проверки задачи в `docs/qa/test-catalog.md` не все ✅ (или у задачи приложения нет строк в каталоге); ✅ готово — `[x]` и проверки на устройствах ✅ (или проверять на устройстве нечего: решения, репозиторий, CI, документы).

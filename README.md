<!-- SPDX-License-Identifier: MPL-2.0 -->
<!-- progress-digest: 5e111e34f0ab4e0a6e3461e0b09bd36f -->

# Kinolune — прогресс

Обновлено: **2026-12-19 13:55 UTC** · main [`b52a219`](https://github.com/DenisHumen/kinolune/commit/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e) · страница собирается сама из `docs/ROADMAP.md` и открытых PR ([как](https://github.com/DenisHumen/kinolune/blob/main/tools/roadmap/README.md#страница-прогресса)).

- **Kinolune** `▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░░░░░ 69% (473/690)` · весь план без багов
- **Система** `▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░░░░ 76% (467/614)` · по объёму 72%
- **Эксперименты** `▓▓░░░░░░░░░░░░░░░░░░ 8% (1/13)` · M11, M12, M17
- **Подписка** `▓▓▓░░░░░░░░░░░░░░░░░ 17% (5/30)` · M13
- **Облачные функции (Kinolune+)** `▓░░░░░░░░░░░░░░░░░░░ 5% (1/22)` · [cloud] во всех вехах
- **Социальное** `░░░░░░░░░░░░░░░░░░░░ 0% (0/7)` · M15
- **Экосистема** `░░░░░░░░░░░░░░░░░░░░ 0% (0/20)` · M16
- **Диски** `░░░░░░░░░░░░░░░░░░░░ 0% (0/6)` · M14
- **Баги** `▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓ 98% (172/175)` · открыто: 3
- **Проверки** `▓░░░░░░░░░░░░░░░░░░░ 3% (336/9981)` · ячейки каталога на устройствах; только автотесты: 3593

| ⚪ не начато | 🔵 в работе | 🟡 сделано, не проверено | ✅ готово |
|---|---|---|---|
| **220** | **0** | **573** | **72** |

<details><summary><b>Дерево прогресса</b> (как <code>roadmap.py progress</code>)</summary>

```text
Kinolune                         ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 69% (473/690) · весь план
├─ Система                       ▓▓▓▓▓▓▓▓▓▓▓▓░░░░ 76% (467/614) · по объёму 72%
│  ├─ По размеру                  S — для малого лимита, L — после сброса
│  │  ├─ Маленькие (S)           ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 80% (130/162) · готовы к работе: 10
│  │  ├─ Средние (M)             ▓▓▓▓▓▓▓▓▓▓▓▓░░░░ 78% (284/364) · готовы к работе: 34
│  │  └─ Большие (L)             ▓▓▓▓▓▓▓▓▓▓░░░░░░ 60% (53/88) · готовы к работе: 18
│  ├─ По темам
│  │  ├─ Ядро и источники        ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓ 97% (72/74) · объём 97% · S15/15 M49/51 L8/8
│  │  │  ├─ CORE                 ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓ 100% (16/16) · S6/6 M10/10
│  │  │  ├─ NET                  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░ 92% (24/26) · S4/4 M16/18 L4/4
│  │  │  └─ LIB                  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓ 100% (32/32) · S5/5 M23/23 L4/4
│  │  ├─ Распознавание           ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 81% (34/42) · объём 74% · S7/8 M21/24 L6/10
│  │  │  └─ META                 ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 81% (34/42) · S7/8 M21/24 L6/10
│  │  ├─ Плеер                   ▓▓▓▓▓▓▓▓▓▓░░░░░░ 63% (33/52) · объём 61% · S2/4 M24/35 L7/13
│  │  │  ├─ PLAY                 ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 85% (17/20) · S1/1 M13/13 L3/6
│  │  │  ├─ PLAY-AND             ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 90% (9/10) · M8/9 L1/1
│  │  │  ├─ PLAY-DSK             ▓▓▓▓▓▓▓▓▓░░░░░░░ 56% (5/9) · S1/1 M3/6 L1/2
│  │  │  └─ PLAY-APL             ▓▓░░░░░░░░░░░░░░ 15% (2/13) · S0/2 M0/7 L2/4
│  │  ├─ Интерфейс и ТВ          ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 85% (121/142) · объём 80% · S35/36 M72/86 L14/20
│  │  │  ├─ UI                   ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░ 95% (69/73) · S21/21 M44/48 L4/4
│  │  │  ├─ TV                   ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 88% (15/17) · S3/3 M8/10 L4/4
│  │  │  └─ DSN                  ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 71% (37/52) · S11/12 M20/28 L6/12
│  │  ├─ Синхронизация и сервер  ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 83% (40/48) · объём 75% · S6/6 M26/29 L8/13
│  │  │  ├─ SYNC                 ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 82% (18/22) · S1/1 M16/17 L1/4
│  │  │  └─ SRV                  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 85% (22/26) · S5/5 M10/12 L7/9
│  │  ├─ Музыка                  ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 68% (13/19) · объём 69% · S1/1 M9/14 L3/4
│  │  │  └─ MUS                  ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 68% (13/19) · S1/1 M9/14 L3/4
│  │  ├─ Twitch                  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░ 92% (47/51) · объём 88% · S13/13 M31/34 L3/4
│  │  │  └─ TWI                  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░ 92% (47/51) · S13/13 M31/34 L3/4
│  │  ├─ Дистрибутив             ▓▓▓▓▓▓▓▓▓▓░░░░░░ 62% (23/37) · объём 58% · S1/3 M18/25 L4/9
│  │  │  └─ DIST                 ▓▓▓▓▓▓▓▓▓▓░░░░░░ 62% (23/37) · S1/3 M18/25 L4/9
│  │  ├─ Сборка и релизы         ▓▓▓▓▓▓▓▓▓░░░░░░░ 59% (37/63) · объём 48% · S23/32 M14/29 L0/2
│  │  │  ├─ PKG                  ▓▓▓▓▓░░░░░░░░░░░ 31% (8/26) · S2/7 M6/17 L0/2
│  │  │  ├─ CI                   ▓▓▓▓▓▓▓▓▓▓▓▓░░░░ 76% (13/17) · S8/10 M5/7
│  │  │  └─ REPO                 ▓▓▓▓▓▓▓▓▓▓▓▓▓░░░ 80% (16/20) · S13/15 M3/5
│  │  ├─ Качество и тесты        ▓▓▓▓▓▓▓▓▓░░░░░░░ 59% (13/22) · объём 62% · S1/3 M12/19
│  │  │  └─ QA                   ▓▓▓▓▓▓▓▓▓░░░░░░░ 59% (13/22) · S1/3 M12/19
│  │  ├─ Документы и право       ▓▓▓▓▓▓▓▓░░░░░░░░ 48% (22/46) · объём 35% · S16/28 M6/15 L0/3
│  │  │  ├─ DOC                  ▓▓▓▓▓▓▓▓░░░░░░░░ 50% (8/16) · S4/7 M4/8 L0/1
│  │  │  ├─ LEGAL                ▓▓▓▓▓▓▓▓░░░░░░░░ 50% (5/10) · S3/5 M2/5
│  │  │  ├─ COMM                 ▓▓▓░░░░░░░░░░░░░ 20% (2/10) · S2/6 M0/2 L0/2
│  │  │  └─ DEC                  ▓▓▓▓▓▓▓▓▓▓▓░░░░░ 70% (7/10) · S7/10
│  │  ├─ Сайт                    ▓▓▓▓▓▓▓▓░░░░░░░░ 50% (5/10) · объём 25% · S4/6 M1/2 L0/2
│  │  │  └─ SITE                 ▓▓▓▓▓▓▓▓░░░░░░░░ 50% (5/10) · S4/6 M1/2 L0/2
│  │  └─ Заготовки подписки      ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 88% (7/8) · объём 90% · S6/7 M1/1
│  │     └─ SUB                  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░ 88% (7/8) · S6/7 M1/1
│  └─ Ждут владельца             17 · DEC-007, DEC-011, DEC-012, REPO-005, REPO-011, DIST-025 …
├─ Эксперименты                  ▓░░░░░░░░░░░░░░░ 8% (1/13) · M11, M12, M17
├─ Подписка                      ▓▓▓░░░░░░░░░░░░░ 17% (5/30) · M13
├─ Облачные функции (Kinolune+)  ▓░░░░░░░░░░░░░░░ 5% (1/22) · [cloud] во всех вехах (M13 19, M16 2, M17 1) · объём 3% · M1/16 L0/6
├─ Социальное                    ░░░░░░░░░░░░░░░░ 0% (0/7) · M15, после подписки
├─ Экосистема                    ░░░░░░░░░░░░░░░░ 0% (0/20) · M16, по команде владельца
├─ Диски                         ░░░░░░░░░░░░░░░░ 0% (0/6) · M14, последним
├─ Баги                          ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓ 98% (172/175) · исправлено; открыто: 3 (P0 0 · P1 3 · P2 0)
│  ├─ BUG-029                     [P1] Linux: встроенный плеер Twitch после рекламной паузы падает с «Th
│  ├─ BUG-045                     [P1] Twitch: отозванное из семьи устройство сохраняет действующий refr
│  └─ BUG-072                     [P1] Синхронизация: приложение не подсказывает объединить устройства —
└─ Проверки                      ▓░░░░░░░░░░░░░░░ 3% (336/9981) · на устройствах; только автотесты: 3593 (36%)
   ├─ Android                    ░░░░░░░░░░░░░░░░ 1% (17/1457)
   ├─ Android TV                 ░░░░░░░░░░░░░░░░ 0% (0/1440)
   ├─ iOS                        ░░░░░░░░░░░░░░░░ 0% (0/1307)
   ├─ iPadOS                     ░░░░░░░░░░░░░░░░ 0% (0/1309)
   ├─ macOS                      ░░░░░░░░░░░░░░░░ 0% (0/1479)
   ├─ Windows                    ▓▓░░░░░░░░░░░░░░ 15% (222/1444)
   ├─ Linux                      ▓░░░░░░░░░░░░░░░ 6% (97/1503)
   └─ tvOS                       ░░░░░░░░░░░░░░░░ 0% (0/42)
```

</details>

## По темам

<details><summary><b>Ядро и источники</b> <code>▓▓▓▓▓▓▓▓▓▓ 97% (72/74)</code> · ⚪ 2 · 🔵 0 · 🟡 72 · ✅ 0</summary>

_CORE, NET, LIB_

- 🟡 [**CORE-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L391) `pa-ffi`: каркас UniFFI · S · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L395) flutter_rust_bridge: пакет `pa_core` · M · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L399) Apple: xcframework и SwiftPM `PACore` · M · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L403) Android: AAR `pa-core-android` · S · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L407) `pa-model`: доменные типы · M · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L411) `pa-runtime`: жизненный цикл и конфигурация · M · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L415) `pa-secrets`: хранилище секретов · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L419) `pa-log`, диагностический отчёт, crash-отчёты по opt-in · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L423) Шина событий и модель ошибок · S · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L427) Smoke-приложения M0 на 7 платформах · S · M0 · нет строк в каталоге проверок
- 🟡 [**CORE-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L432) `pa-jobs`: персистентная очередь задач · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L436) `pa-storage`: места хранения, квоты, retention · M · M4 · нет строк в каталоге проверок
- 🟡 [**CORE-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L440) Флейворы сборки `store` и `full` · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L444) Клиент удалённого конфига без серверов · S · M2 · нет строк в каталоге проверок
- 🟡 [**CORE-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L448) Платформенные хранилища секретов: Android Keystore и Apple Keychain · M · M1 · нет строк в каталоге проверок
- 🟡 [**CORE-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L452) Диагностика: логи сканирования и проверка pa-log на Windows · S · M1 · нет строк в каталоге проверок
- 🟡 [**NET-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L459) `pa-vfs`: трейт Vfs и локальная ФС · S · M1 · нет строк в каталоге проверок
- 🟡 [**NET-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L463) libsmb2: сборка и `smb2-sys` · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L467) SMB2/3 бэкенд · L · M1 · нет строк в каталоге проверок
- 🟡 [**NET-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L471) WebDAV бэкенд · M · M1 · нет строк в каталоге проверок
- ⚪ [**NET-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L475) NFS v3/v4 бэкенд (libnfs) [P1] · M · M1
- 🟡 [**NET-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L480) SFTP и FTP/FTPS бэкенды [P1] · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L484) `pa-proxy`: loopback HTTP Range-сервер · S · M1 · нет строк в каталоге проверок
- 🟡 [**NET-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L488) Адаптеры ByteSource для FFmpeg и mpv · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L492) mDNS/DNS-SD обнаружение · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L496) WS-Discovery, NetBIOS, Plex GDM, Jellyfin UDP · M · M4 · нет строк в каталоге проверок
- 🟡 [**NET-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L500) Менеджер источников · M · M1 · нет строк в каталоге проверок
- 🟡 [**NET-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L504) Plex: вход, серверы, библиотеки · M · M4 · на устройствах ✅ 0/7
- 🟡 [**NET-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L508) Plex: воспроизведение, прогресс, транскод по запросу · M · M4 · на устройствах ✅ 0/28
- 🟡 [**NET-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L512) Jellyfin: клиент · L · M4 · нет строк в каталоге проверок
- 🟡 [**NET-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L516) Emby: клиент · M · M4 · нет строк в каталоге проверок
- 🟡 [**NET-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L520) Subsonic/OpenSubsonic клиент [P1] · M · M6 · нет строк в каталоге проверок
- 🟡 [**NET-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L524) Облачные хранилища [P1] · L · M4 · на устройствах ✅ 0/70
- 🟡 [**NET-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L528) Прочие источники [P2]: UPnP/DLNA, `.strm`, M3U/M3U8 · M · M10 · нет строк в каталоге проверок
- 🟡 [**NET-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L532) Офлайн-загрузки из источника на устройство [P1] · M · M4 · нет строк в каталоге проверок
- 🟡 [**NET-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L536) Обвязка обнаружения в LAN на Android и Apple · S · M1 · нет строк в каталоге проверок
- 🟡 [**NET-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L540) SMB: скорость на каналах с потерями · M · M2 · на устройствах ✅ 0/20
- ⚪ [**NET-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L544) Фоновые офлайн-загрузки на iOS [P1] · M · M5
- 🟡 [**NET-023**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L548) Запись в источники: загрузка, папки, перенос, удаление · L · M3 · нет строк в каталоге проверок
- 🟡 [**NET-024**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L552) Постоянная проверка доступности серверов и источников · M · M10 · на устройствах ✅ 1/74
- 🟡 [**NET-025**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L556) Коннектор Nextcloud: вход через браузер, автоадрес, общие папки, быстрое пересканирование · M · M3 · на устройствах ✅ 2/70
- 🟡 [**NET-026**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L560) libsmb2 7.0.0 · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L570) Схема SQLite v1 и миграции · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L574) Политика миграций expand→contract · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L578) `pa-scanner`: поверхностный инкрементальный скан · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L582) Отпечатки файлов: OSHash и ed2k · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L586) Watcher изменений · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L590) `pa-probe`: анализ контейнера · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L594) Структурный анализ папок · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L598) Поиск FTS5 · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L602) Запросы библиотеки: фильтры, сортировки, виды · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L606) Версии, коллекции, избранное, плейлисты · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L610) Прогресс, история, «Продолжить», Up Next · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L614) Профили и фильтры родительского контроля (данные) · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L618) Кэш изображений · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L622) Экспорт и импорт знаний: NFO и ID в имени [P1] · M · M2 · на устройствах ✅ 0/35
- 🟡 [**LIB-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L626) Импорт медиатеки pa_library v0 (релиз 0.1) · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L630) Убрать уязвимый SQLite: refinery → rusqlite_migration · S · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L634) Образы дисков в скане медиатеки · S · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L638) Скан и воспроизведение сетевых источников через `pa-vfs` · L · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L642) Сетевые источники в собранном приложении: libsmb2 в сборках и проверка на устройствах · M · M1 · нет строк в каталоге проверок
- 🟡 [**LIB-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L646) Диски и составные фильмы в приложении: причина «не играет» и склейка частей · M · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L650) Blu-ray по плейлисту `.mpls` и субтитры частей · M · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L654) Пользовательские категории, теги и оценки элементов · M · M3 · нет строк в каталоге проверок
- 🟡 [**LIB-023**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L658) Быстрое распознавание большой сетевой медиатеки без зависаний · L · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-024**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L662) Автоматическое распознавание без кнопки «Сканировать» · M · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-025**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L666) Тип содержимого определяется сам: фильмы, сериалы, музыка, аудиокниги, свои видео · M · M3 · нет строк в каталоге проверок
- 🟡 [**LIB-027**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L675) Закинуть файл прямо через приложение · M · M10 · нет строк в каталоге проверок
- 🟡 [**LIB-028**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L679) Закинуть файл — и он сразу виден на всех устройствах: серая карточка с живым прогрессом · L · M10 · на устройствах ✅ 0/7
- 🟡 [**LIB-029**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L684) [P1] Удаление медиа из приложения: файл, его спутники и опустевшая папка · M · M10 · на устройствах ✅ 0/7
- 🟡 [**LIB-030**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L691) [P0] БД не ломается, а сломавшись — чинится сама и приложение работает дальше · L · M2 · нет строк в каталоге проверок
- 🟡 [**LIB-031**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L700) [P1] Папка медиа без вопроса «что здесь лежит»: смешанное содержимое раскладывается само · M · M10 · на устройствах ✅ 1/21
- 🟡 [**LIB-032**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L705) Задел рекомендаций: локальный «вкус» и контекст просмотра — уже сейчас, умный подбор после релиза · M · M10 · на устройствах ✅ 0/7
- 🟡 [**LIB-033**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L710) [P1] История просмотров не пропадает при удалении медиа: скачал снова через годы — видно, что смотрел и где остановился · M · M10 · нет строк в каталоге проверок

</details>

<details><summary><b>Распознавание</b> <code>▓▓▓▓▓▓▓▓░░ 81% (34/42)</code> · ⚪ 8 · 🔵 0 · 🟡 34 · ✅ 0</summary>

_META_

- 🟡 [**META-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L721) Таксономия, гайд по разметке, формат корпуса · S · M0 · нет строк в каталоге проверок
- 🟡 [**META-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L725) Корпус v0: 2 000 групп · L · M2 · нет строк в каталоге проверок
- 🟡 [**META-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L729) Eval-раннер `pa-eval` · M · M2 · нет строк в каталоге проверок
- ⚪ [**META-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L733) Бейзлайны · M · M2
- 🟡 [**META-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L738) Парсер имён: токенизатор и N-best гипотезы · L · M1 · нет строк в каталоге проверок
- 🟡 [**META-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L742) Правила для аниме и русских релизов · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L746) Нормализация и локальный индекс названий · L · M2 · нет строк в каталоге проверок
- 🟡 [**META-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L750) Встроенные маппинги аниме · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L754) Трейт Provider и клиент TMDB · M · M1 · нет строк в каталоге проверок
- 🟡 [**META-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L758) Клиенты AniList и Shikimori · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L762) AniDB: HTTP и UDP с аккаунтом пользователя · M · M2 · на устройствах ✅ 0/3
- 🟡 [**META-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L767) Дополнительные провайдеры [P1] · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L771) Базовый матчер для M1: название + год → TMDB · S · M1 · нет строк в каталоге проверок
- 🟡 [**META-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L775) Скорер v0 и совместный вывод по группе · L · M2 · нет строк в каталоге проверок
- 🟡 [**META-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L779) Модуль нумерации эпизодов · L · M2 · нет строк в каталоге проверок
- 🟡 [**META-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L783) Пороги, состояния матча, объяснения, API инбокса · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L787) FolderRule и шаблоны релизов из исправлений · M · M2 · нет строк в каталоге проверок
- ⚪ [**META-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L791) Обученный и откалиброванный скорер · L · M2
- ⚪ [**META-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L795) Корпус v1: 10 000 групп и инструмент разметки · L · M2
- 🟡 [**META-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L805) Музыкальные метаданные · M · M6 · нет строк в каталоге проверок
- ⚪ [**META-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L809) Открытый датасет «хэш → ID» в git [P2] · M · M10
- 🟡 [**META-023**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L813) Парсер: замер на тест-кейсах guessit и anitomy в eval-репо и доводка до ≥ 85 % · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-024**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L817) Адаптер парсера для `pa-eval`: метрики разбора имён · S · M2 · нет строк в каталоге проверок
- ⚪ [**META-025**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L821) Сверка draft-записей корпуса v0 · M · M2
- 🟡 [**META-026**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L826) Скорер кандидатов v0 по локальному индексу: работа, запись франшизы и эпизод · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-027**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L830) Метаданные провайдеров в медиатеке на Rust-ядре · M · M2 · нет строк в каталоге проверок
- ⚪ [**META-028**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L834) Замер распознавания на реальных ответах TMDB · S · M2
- 🟡 [**META-029**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L839) Порядок AniDB у реальных аниме: маппинги Anime-Lists в `episode_mappings` · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-030**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L843) База аниме в приложении с ежедневным обновлением · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-031**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L847) Распознавание аниме по кадрам через trace.moe · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-032**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L851) Распознавание реальных имён: нумерованные папки, мусор сайтов, сиквелы-сезоны, русские названия и постеры · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-033**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L855) Английские и ромадзи-названия при метаданных на русском · S · M2 · нет строк в каталоге проверок
- 🟡 [**META-034**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L859) Проверка распознавания прямо в карточке, без настроек · S · M2 · нет строк в каталоге проверок
- 🟡 [**META-035**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L863) Нумерация, тип и «Забыть правило папки» в «Исправить распознавание» · S · M2 · на устройствах ✅ 0/70
- 🟡 [**META-036**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L867) Причина «На проверку» показывает чистое совпадение названия и поправки отдельно · S · M10 · нет строк в каталоге проверок
- 🟡 [**META-037**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L871) Распознавание чинится само после обновления — и для аниме · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-038**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L876) Сезоны по папке целиком и самопроверка раскладки · L · M2 · нет строк в каталоге проверок
- 🟡 [**META-039**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L882) Буквенные и римские сиквелы, спецвыпуски в названии папки, группы эпизодов TMDB · M · M2 · нет строк в каталоге проверок
- 🟡 [**META-040**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L888) Корпус реальных медиатек и сквозные тесты распознавания · M · M2 · нет строк в каталоге проверок
- ⚪ [**META-041**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L893) [P1] Поиск по переводу и вариантам названия: русское или украинское имя, которого нет в базах, ищется по-английски и по-японски само · L · M2
- 🟡 [**META-042**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L900) [P1] trace.moe работает сам: включён по умолчанию и для всего, что похоже на аниме · M · M2 · на устройствах ✅ 0/7
- ⚪ [**META-043**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L906) Редкое кино и сериалы: данные из многих источников и их «дистилляция» · L · M10

</details>

<details><summary><b>Плеер</b> <code>▓▓▓▓▓▓░░░░ 63% (33/52)</code> · ⚪ 19 · 🔵 0 · 🟡 33 · ✅ 0</summary>

_PLAY, PLAY-AND, PLAY-DSK, PLAY-APL_

- 🟡 [**PLAY-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L918) LGPL-сборка FFmpeg для всех таргетов · L · M0 · нет строк в каталоге проверок
- 🟡 [**PLAY-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L922) LGPL-сборка libmpv · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L926) Контракт `PlayerEngine` и выбор движка · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L930) Политика дорожек и аудиообработки · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L934) Сессия воспроизведения · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L938) Рендер субтитров в ядре: libass, PGS, VobSub · L · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L942) Внешние субтитры и стиль · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L946) Поиск и загрузка субтитров · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L950) Trickplay-превью · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L954) Модель stats overlay и адаптивный буфер · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L958) Пропуск интро и титров [P1] · L · M4 · нет строк в каталоге проверок
- 🟡 [**PLAY-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L962) Google Cast и AirPlay [P1] · M · M5 · на устройствах ✅ 0/28
- 🟡 [**PLAY-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L966) Наш libmpv в Android-сборке приложения вместо jar media_kit · S · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L970) libdovi в сборке libmpv · M · M2 · нет строк в каталоге проверок
- 🟡 [**PLAY-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L974) Импорт маркеров интро и титров Plex и Jellyfin [P2] · M · M4 · нет строк в каталоге проверок
- 🟡 [**PLAY-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L978) Второй провайдер субтитров: Subdl или Podnapisi [P1] · M · M4 · на устройствах ✅ 0/63
- ⚪ [**PLAY-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L982) Blu-ray и образы дисков: всё играет само · L · M10
- ⚪ [**PLAY-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L987) Меню Blu-ray (HDMV) с переключателем «Показывать / Сразу фильм» · L · M10
- 🟡 [**PLAY-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1003) Таймер сна и «Вы ещё смотрите?» · M · M10 · на устройствах ✅ 2/82
- ⚪ [**PLAY-023**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1008) Тактильная отдача в такт звуку фильма (как DualSense на PS5) · L · M10
- 🟡 [**PLAY-AND-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1022) Спайк: встраивание плеера во Flutter без потери HDR · M · M0 · нет строк в каталоге проверок
- 🟡 [**PLAY-AND-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1026) Плагин `pa_player_android` на Media3 · L · M1 · нет строк в каталоге проверок
- ⚪ [**PLAY-AND-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1030) Media3 DataSource поверх ByteSource · M · M1
- 🟡 [**PLAY-AND-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1037) Аудио: FFmpeg-расширение и passthrough · M · M1 · на устройствах ✅ 0/7
- 🟡 [**PLAY-AND-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1042) HDR, Dolby Vision и AFR · M · M1 · на устройствах ✅ 0/8
- 🟡 [**PLAY-AND-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1046) Оверлей субтитров libass и PGS · M · M1 · на устройствах ✅ 0/10
- 🟡 [**PLAY-AND-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1050) Запасной движок libmpv на Android · M · M1 · на устройствах ✅ 0/6
- 🟡 [**PLAY-AND-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1057) MediaSession, фон и PiP · M · M1 · на устройствах ✅ 0/6
- 🟡 [**PLAY-AND-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1061) Интеграция с Android TV [P1] · M · M4 · нет строк в каталоге проверок
- 🟡 [**PLAY-AND-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1065) Stats overlay и матрица устройств · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-DSK-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1072) Спайк: libmpv во Flutter-десктопе · M · M0 · нет строк в каталоге проверок
- 🟡 [**PLAY-DSK-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1079) Плагин `pa_player_desktop` · L · M1 · нет строк в каталоге проверок
- ⚪ [**PLAY-DSK-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1084) HDR на десктопе · L · M1
- ⚪ [**PLAY-DSK-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1088) HW-декод и passthrough · M · M1
- 🟡 [**PLAY-DSK-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1092) Окна, полный экран и ввод · M · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-DSK-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1097) Системные медиаконтролы · S · M1 · нет строк в каталоге проверок
- 🟡 [**PLAY-DSK-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1102) Субтитры, зум, деинтерлейсинг и stats в mpv · M · M1 · нет строк в каталоге проверок
- ⚪ [**PLAY-DSK-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1108) AFR на десктопе [P2] · M · M10
- ⚪ [**PLAY-DSK-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1112) Замеры спайка libmpv на Windows, macOS и реальном Linux-композиторе · M · M1
- 🟡 [**PLAY-APL-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1119) `AlphaPlayerKit` и MPVKit (этап 1) · L · M5 · нет строк в каталоге проверок
- ⚪ [**PLAY-APL-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1123) Путь AVPlayer · M · M5
- ⚪ [**PLAY-APL-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1129) Мост ByteSource для Apple-движков · S · M5
- ⚪ [**PLAY-APL-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1134) Flutter-плагин `pa_player_apple` (iOS, iPadOS, macOS) · M · M5
- ⚪ [**PLAY-APL-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1139) Свой движок, шаг 1: FFmpeg → VideoToolbox → AVSampleBufferDisplayLayer (SDR) · L · M5
- ⚪ [**PLAY-APL-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1144) Свой движок, шаг 2: HDR10, HLG, DV P5 и P8.1 · L · M5
- ⚪ [**PLAY-APL-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1149) Свой движок, шаг 3: DV P7 → P8.1 на лету · M · M5
- ⚪ [**PLAY-APL-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1153) Аудио в своём движке · M · M5
- ⚪ [**PLAY-APL-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1158) AFR на tvOS и macOS · S · M5
- ⚪ [**PLAY-APL-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1163) Субтитры в своём движке · M · M5
- ⚪ [**PLAY-APL-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1167) Логика Auto и stats overlay на Apple · M · M5
- ⚪ [**PLAY-APL-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1171) Матрица устройств Apple · M · M5
- 🟡 [**PLAY-APL-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1175) Своя LGPL-2.1 сборка FFmpeg и libmpv для iOS и tvOS вместо MPVKit · L · M5 · нет строк в каталоге проверок

</details>

<details><summary><b>Интерфейс и ТВ</b> <code>▓▓▓▓▓▓▓▓▓░ 85% (121/142)</code> · ⚪ 21 · 🔵 0 · 🟡 121 · ✅ 0</summary>

_UI, TV, DSN_

- 🟡 [**UI-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1182) Каркас Flutter-приложения · M · M0 · нет строк в каталоге проверок
- 🟡 [**UI-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1186) Адаптивная навигация · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1190) Тема из токенов и шрифты · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1194) Онбординг · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1198) Экран «Источники» и формы · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1202) Файловый браузер источника · S · M1 · нет строк в каталоге проверок
- 🟡 [**UI-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1206) Главная · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1210) Сетка библиотеки и контекстные меню · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1214) Detail фильма и страницы людей · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1218) Detail сериала, сезоны и эпизоды · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1222) Поиск · S · M1 · на устройствах ✅ 14/139
- 🟡 [**UI-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1226) Инбокс «Нужна проверка» и «Исправить матч» · M · M2 · на устройствах ✅ 1/77
- 🟡 [**UI-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1230) OSD плеера · L · M1 · на устройствах ✅ 0/1
- 🟡 [**UI-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1234) Панели дорожек и субтитров · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1238) Профили и родительский контроль · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1242) Настройки и «О программе» · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1246) Экран «Состояние» (диагностика) · S · M1 · на устройствах ✅ 2/56
- 🟡 [**UI-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1250) Экран загрузок [P1] · M · M4 · на устройствах ✅ 8/299
- 🟡 [**UI-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1254) Pairing по QR и коду · M · M3 · нет строк в каталоге проверок
- 🟡 [**UI-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1258) Локализация ru и en · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1262) Доступность · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1266) Особенности платформ · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-023**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1272) Исправить баги со скриншотов дизайна 2026-11-14 · M · M1 · нет строк в каталоге проверок
- 🟡 [**UI-024**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1276) Приложение на Rust-ядре: медиатека, сканер, поиск, прогресс через `pa_core` · L · M2 · нет строк в каталоге проверок
- 🟡 [**UI-025**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1280) Личные медиа: своя медиатека без распознавания · L · M3 · нет строк в каталоге проверок
- 🟡 [**UI-026**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1284) Внутренние баннеры уведомлений · M · M3 · нет строк в каталоге проверок
- 🟡 [**UI-027**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1288) Ввод текста на ТВ с телефона · M · M3 · на устройствах ✅ 0/18
- 🟡 [**UI-028**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1292) Простое добавление сетевой папки SMB · M · M3 · нет строк в каталоге проверок
- 🟡 [**UI-029**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1296) SMB на Windows и «Назад» в мастере добавления источника · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-030**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1300) SMB: вход, когда сервер не отдаёт список общих папок · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-031**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1304) SMB: сервер не показывает общие папки — ввести имя самому · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-032**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1308) Личные медиа: превью-кадры вместо плиток · M · M3 · нет строк в каталоге проверок
- 🟡 [**UI-033**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1312) Личные медиа: продолжение просмотра внутри библиотеки · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-034**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1316) Личные медиа: без выбора типа, «Перенести в Личное» у папки, отметка в списке источников · S · M3 · нет строк в каталоге проверок
- 🟡 [**UI-035**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1320) Файлы как в Nextcloud: загрузка с телефона, перенос, папки · L · M3 · нет строк в каталоге проверок
- ⚪ [**UI-036**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1324) Трейлеры: видео-баннер в карточке, на весь экран по «вверх» на пульте · M · M3
- 🟡 [**UI-037**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1331) Просмотренность на кадрах серий и постерах: резкая и размытая части · M · M3 · на устройствах ✅ 0/14
- 🟡 [**UI-038**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1335) iOS и iPadOS: раннер Flutter-приложения, Files и ссылки · M · M5 · нет строк в каталоге проверок
- 🟡 [**UI-039**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1342) Загрузка файлов через браузер (web-upload) [P1] · M · M5 · на устройствах ✅ 0/4
- ⚪ [**UI-040**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1348) Виджеты «Продолжить просмотр» [P2] · M · M5
- 🟡 [**UI-041**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1352) Настройки: обычные и расширенные · M · M10 · на устройствах ✅ 29/1011
- 🟡 [**UI-042**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1356) Первый запуск в три шага · M · M10 · на устройствах ✅ 18/168
- 🟡 [**UI-043**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1360) Тихое распознавание · S · M10 · на устройствах ✅ 0/7
- 🟡 [**UI-044**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1364) Понятные ошибки и «Всё ли в порядке» · M · M10 · на устройствах ✅ 0/42
- 🟡 [**UI-045**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1368) Общий и голосовой поиск · M · M10 · на устройствах ✅ 14/139
- 🟡 [**UI-046**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1372) Новое устройство по QR — главный способ · M · M10 · на устройствах ✅ 0/36
- 🟡 [**UI-047**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1376) Режим «просто смотреть» · S · M10 · на устройствах ✅ 0/28
- 🟡 [**UI-049**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1384) Отметить просмотренные серии · S · M3 · на устройствах ✅ 0/7
- 🟡 [**UI-050**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1388) Пульт в «островке» iPhone (Dynamic Island и Live Activity) · M · M10 · на устройствах ✅ 0/21
- 🟡 [**UI-051**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1400) Пульт в «островке» MacBook (вырез экрана и строка меню) · M · M10 · на устройствах ✅ 0/4
- 🟡 [**UI-052**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1405) Украинский язык интерфейса · M · M3 · на устройствах ✅ 0/7
- 🟡 [**UI-053**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1409) Индикатор доступности и предупреждение о синхронизации · M · M10 · на устройствах ✅ 1/74
- 🟡 [**UI-054**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1413) Онлайн-трейлер внутри приложения на Linux, Windows и Kinolune OS · S · M10 · нет строк в каталоге проверок
- 🟡 [**UI-055**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1420) Серии сезона одной строкой: стрелки на компьютере, свайп на телефоне, пульт на ТВ · M · M10 · на устройствах ✅ 0/7
- 🟡 [**UI-056**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1430) Общая длительность и «осталось» у сериала, сезона и фильма · S · M10 · нет строк в каталоге проверок
- 🟡 [**UI-057**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1446) Онгоинги: когда выйдет следующая серия · M · M10 · на устройствах ✅ 0/21
- ⚪ [**UI-058**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1450) Первый запуск: «У меня ещё нет сервера» — как поставить серверную часть · M · M10
- 🟡 [**UI-059**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1454) Linux: дерево доступности для Orca · S · M1 · на устройствах ✅ 0/7
- 🟡 [**UI-060**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1459) Фокус клавиатуры и пульта в длинных ленивых списках · S · M1 · нет строк в каталоге проверок
- 🟡 [**UI-061**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1463) Крупный шрифт 200 % на остальных экранах · M · M1 · на устройствах ✅ 0/7
- 🟡 [**UI-062**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1468) Тактильная отдача на телефонах · M · M10 · на устройствах ✅ 0/16
- 🟡 [**UI-063**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1472) Меню по долгому нажатию на карточку: превью, размытый фон, вибро-отдача (как на iPhone) · M · M10 · на устройствах ✅ 6/91
- 🟡 [**UI-064**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1490) Понятный статус «Устройство не в семье» у синхронизации через папку и «Аккаунт AniDB» своего сервера · S · M10 · на устройствах ✅ 0/70
- 🟡 [**UI-065**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1494) Звуки интерфейса на ТВ · M · M10 · на устройствах ✅ 0/2
- 🟡 [**UI-066**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1499) Карточка сериала: у каждого сезона свои постер и фон · S · M10 · на устройствах ✅ 0/14
- ⚪ [**UI-067**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1505) [P2] Кэш трейлеров: трейлер сразу играет вверху карточки и удаляется вместе с медиа · M · M10
- 🟡 [**UI-068**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1509) [P1] Просмотренное приглушено: карточки посмотренных фильмов и сериалов чуть серее — на всех устройствах · S · M10 · на устройствах ✅ 0/14
- 🟡 [**UI-069**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1513) Просмотренное — в конец списков (по выбору) · S · M10 · на устройствах ✅ 0/14
- 🟡 [**UI-070**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1517) Поиск прямо с вкладки: на «Фильмах» и «Сериалах» начинаешь печатать — сразу ищется · S · M10 · на устройствах ✅ 0/7
- 🟡 [**UI-071**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1522) Поиск показывает сезоны: «Убийца гоблинов» — отдельно 1-й и 2-й сезон · S · M10 · на устройствах ✅ 0/7
- 🟡 [**UI-072**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1527) [P1] Телефон: содержание вместо пустоты — место на экране · M · M10 · нет строк в каталоге проверок
- 🟡 [**UI-073**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1532) [P1] Вид в духе Apple: ровный фон, системный шрифт, спокойные панели · M · M10 · нет строк в каталоге проверок
- 🟡 [**UI-074**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1537) [P1] Трейлер стоит на странице медиа сразу, а не появляется через несколько секунд · M · M10 · нет строк в каталоге проверок
- 🟡 [**TV-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1553) Каркас tvOS-приложения на SwiftUI · S · M0 · нет строк в каталоге проверок
- 🟡 [**TV-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1557) Фокус-движок для Android TV во Flutter · L · M1 · нет строк в каталоге проверок
- ⚪ [**TV-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1564) TV-плотность компонентов · M · M1
- ⚪ [**TV-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1569) Специфика Android TV и производительность · M · M1
- 🟡 [**TV-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1573) Режим Big Picture на десктопе · M · M4 · нет строк в каталоге проверок
- 🟡 [**TV-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1578) tvOS: хранилище и навигационный каркас · M · M5 · нет строк в каталоге проверок
- 🟡 [**TV-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1583) tvOS: Главная, сетка и Detail · L · M5 · нет строк в каталоге проверок
- 🟡 [**TV-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1589) tvOS: источники и pairing с iPhone · M · M5 · нет строк в каталоге проверок
- 🟡 [**TV-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1594) tvOS: OSD плеера поверх AlphaPlayerKit · L · M5 · нет строк в каталоге проверок
- 🟡 [**TV-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1599) tvOS: Top Shelf и иконки · M · M5 · нет строк в каталоге проверок
- 🟡 [**TV-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1605) tvOS: профили, родительский контроль, настройки, «Состояние» · M · M5 · нет строк в каталоге проверок
- 🟡 [**TV-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1610) tvOS: раздел Twitch · L · M7 · нет строк в каталоге проверок
- 🟡 [**TV-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1614) tvOS: раздел «Музыка» · M · M6 · нет строк в каталоге проверок
- 🟡 [**TV-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1618) tvOS: баннеры уведомлений в приложении · S · M5 · нет строк в каталоге проверок
- 🟡 [**TV-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1624) [P1] tvOS: карточка медиа по образцу лучших сервисов — коротко, с оценками, серии видны сразу · M · M5 · на устройствах ✅ 0/3
- 🟡 [**TV-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1629) tvOS: приглушать просмотренное и просмотренное в конец списка · S · M10 · на устройствах ✅ 0/2
- 🟡 [**TV-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1634) [P1] tvOS: поиск по медиатеке · M · M10 · нет строк в каталоге проверок
- 🟡 [**DSN-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2402) Инструмент и структура `design/` · S · M0 · нет строк в каталоге проверок
- 🟡 [**DSN-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2406) Токены W3C DTCG · M · M0 · нет строк в каталоге проверок
- 🟡 [**DSN-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2410) Пайплайн Style Dictionary и контраст-линт · S · M0 · нет строк в каталоге проверок
- 🟡 [**DSN-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2414) Набор иконок и конвейер · M · M1 · нет строк в каталоге проверок
- 🟡 [**DSN-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2418) Шрифты · S · M1 · нет строк в каталоге проверок
- 🟡 [**DSN-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2422) Бренд, иконки приложения, плейсхолдеры · L · M5 · нет строк в каталоге проверок
- 🟡 [**DSN-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2427) Иконки источников и сервисов · S · M4 · на устройствах ✅ 0/14
- ⚪ [**DSN-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2432) Макеты: TV как референс · L · M1
- ⚪ [**DSN-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2436) Макеты: музыка и Twitch · M · M6
- ⚪ [**DSN-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2440) Спецификация компонентов · M · M1
- ⚪ [**DSN-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2444) [M9] Полировка фокуса и параллакса · M · M9
- 🟡 [**DSN-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2448) [M9] Материалы Glass и Liquid Glass, динамический акцент · L · M9 · нет строк в каталоге проверок
- 🟡 [**DSN-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2455) [M9] Движение (motion) · M · M9 · на устройствах ✅ 0/7
- ⚪ [**DSN-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2461) Скриншоты для сторов · M · M10
- ⚪ [**DSN-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2465) [M9] Аудит визуальной консистентности · M · M9
- 🟡 [**DSN-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2469) Бренд: Apple-слои, MSIX, AppStream и иллюстрации пустых состояний · M · M5 · нет строк в каталоге проверок
- ⚪ [**DSN-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2474) Дизайн v2: концепция «одной умной главной» (уровень Netflix/Crunchyroll) · L · M10
- ⚪ [**DSN-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2478) Локальные рекомендации и изучение интересов · L · M10
- ⚪ [**DSN-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2482) Трейлеры: автопоиск, превью на карточке и внутри, выбор языка · M · M10
- ⚪ [**DSN-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2486) Реализация главной v2 во Flutter · L · M10
- ⚪ [**DSN-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2491) Полировка v2: анимации, переходы, пустые состояния, доступность · M · M10
- ⚪ [**DSN-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2496) Kinolune OS в духе экосистемы Apple: направление и макеты (делать последним) · M · M10
- ⚪ [**DSN-023**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2501) Kinolune OS в духе Apple: тема в образе · L · M10
- 🟡 [**DSN-024**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2505) Задел редизайна в ядре: материал «жидкое стекло» и его токены · M · M9 · нет строк в каталоге проверок
- 🟡 [**DSN-025**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2510) Задел редизайна в ядре: токены и примитивы движения · M · M9 · нет строк в каталоге проверок
- 🟡 [**DSN-026**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2515) Задел редизайна в ядре: API карточки с наведением и окошком-превью · M · M9 · нет строк в каталоге проверок
- 🟡 [**DSN-027**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2520) [M9] Логотип v2 в стиле Apple: иконки приложений и контейнера · M · M9 · нет строк в каталоге проверок
- 🟡 [**DSN-028**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2525) Редизайн: интуитивность как обязательный критерий приёмки · S · M10 · нет строк в каталоге проверок
- ⚪ [**DSN-029**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2530) Редизайн меню настроек: просто, логично, красиво · L · M10
- 🟡 [**DSN-030**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2535) [P1] Редизайн v2 — день 2026-12-09, дальше всё новое только в новом стиле · L · M10 · на устройствах ✅ 1/56
- 🟡 [**DSN-031**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2544) «Уменьшить прозрачность» как в системе: iOS, iPadOS, macOS, Windows · S · M10 · на устройствах ✅ 0/14
- 🟡 [**DSN-032**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2550) «Новое в медиатеке» — баннер с картинкой, описанием, оценками и числом серий · M · M10 · на устройствах ✅ 0/19
- 🟡 [**DSN-033**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2555) «Продолжить просмотр»: карточка записи Twitch читаема, кадры не разрезаны, время не дублируется · M · M10 · на устройствах ✅ 0/14
- 🟡 [**DSN-034**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2560) Стекло дорого, а не дёшево: новый рецепт `PaGlass`; плашка обновления без чёрных краёв, «Что нового» разворачивается плавно · M · M10 · на устройствах ✅ 0/27
- 🟡 [**DSN-035**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2565) Боковое меню компактное, как на macOS и iPadOS · M · M10 · на устройствах ✅ 0/6
- 🟡 [**DSN-036**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2569) Палитра «Графит и серебро» — на выбор владельцу рядом с №12 · M · M10 · на устройствах ✅ 0/7
- 🟡 [**DSN-037**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2574) Окошко превью при наведении: лента кадров из медиа · M · M10 · на устройствах ✅ 0/7
- 🟡 [**DSN-038**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2579) Страница фильма и сериала: кнопки сгруппированы, ничего не убрано · M · M10 · на устройствах ✅ 0/25
- 🟡 [**DSN-039**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2584) Вкладки-капсулы: «жидкий пузырь» перетекает на соседнюю вкладку · M · M10 · на устройствах ✅ 0/7
- 🟡 [**DSN-040**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2589) Картинка на Главной и странице медиа на всю ширину, узкий кадр дорисовывается цветом · M · M10 · на устройствах ✅ 0/7
- 🟡 [**DSN-041**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2594) Экран Kinolune+ (пейволл) в стиле v2 · S · M10 · нет строк в каталоге проверок
- 🟡 [**DSN-042**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2599) Спокойные ошибки в мастерах источников и сервера · S · M10 · нет строк в каталоге проверок
- 🟡 [**DSN-043**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2603) [P2] Телефон: страница проходит под стеклянной панелью вкладок · M · M10 · нет строк в каталоге проверок
- 🟡 [**DSN-044**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2609) [P3] Остатки старой палитры: аватары профилей и заглушки без постера · S · M10 · нет строк в каталоге проверок
- 🟡 [**DSN-045**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2614) [P3] Мелочи дизайна v2 на Apple: серии, ярлыки, подписи, слова · M · M10 · нет строк в каталоге проверок
- 🟡 [**DSN-046**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2629) [P1] Телефон и планшет: раскладка как у Apple, одинаковая на iOS и Android · L · M10 · на устройствах ✅ 0/6
- 🟡 [**DSN-047**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2634) [P1] Плеер: одна тёмная плавающая панель на всех устройствах; в том же виде — трансляция, карточка обновления, эфир и канал Twitch · L · M10 · нет строк в каталоге проверок
- 🟡 [**DSN-048**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2639) [P1] Apple TV: панель плеера в том же виде, что на остальных устройствах · S · M10 · нет строк в каталоге проверок
- 🟡 [**DSN-049**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2644) Проход unslop по экранам компьютера: столбцы настроек, тексты без восклицаний и точек, спокойные подписи · S · M10 · нет строк в каталоге проверок
- 🟡 [**DSN-050**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2649) Liquid Glass как на iPhone: преломление, кромка и свет по образцу Liquid Glass UI · M · M10 · нет строк в каталоге проверок
- 🟡 [**DSN-051**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2654) Проход по всем экранам по Apple HIG (скилл apple-design) · L · M10 · на устройствах ✅ 0/7
- ⚪ [**DSN-052**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2659) Ворота контраста для стекла и состояний · S · M10

</details>

<details><summary><b>Синхронизация и сервер</b> <code>▓▓▓▓▓▓▓▓░░ 83% (40/48)</code> · ⚪ 8 · 🔵 0 · 🟡 40 · ✅ 0</summary>

_SYNC, SRV_

- 🟡 [**SYNC-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1646) `pa-sync`: модель, HLC, LWW и outbox · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1650) Протокол синхронизации · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1654) Эфемерная сессия воспроизведения · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1658) Сопоставление медиа между устройствами · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1662) Pairing устройств («семья устройств») · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1666) P2P-транспорт в LAN и выбор хаба · L · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1670) Синхронизация через хранилище · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1675) Хаб синхронизации на сервере · M · M4 · нет строк в каталоге проверок
- 🟡 [**SYNC-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1679) Профили в синхронизации · S · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1683) Синхронизация списка источников [P1] · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1687) Trakt [P1] · M · M3 · на устройствах ✅ 0/84
- 🟡 [**SYNC-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1691) Тесты сходимости и задержки handoff · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1695) Синхронизация категорий, тегов и оценок · M · M3 · нет строк в каталоге проверок
- 🟡 [**SYNC-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1699) Прогресс каждую секунду и мгновенная синхронизация · M · M10 · на устройствах ✅ 0/21
- 🟡 [**SYNC-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1703) Семья без настройки · M · M10 · на устройствах ✅ 0/70
- ⚪ [**SYNC-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1708) Кластерная синхронизация серверов (эпик) · L · M4
- 🟡 [**SYNC-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1712) Журнал каждого узла и векторы версий · M · M4 · нет строк в каталоге проверок
- 🟡 [**SYNC-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1716) Устойчивость к разным часам на узлах · M · M4 · на устройствах ✅ 0/21
- ⚪ [**SYNC-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1720) Состав кластера, новый узел и сборка мусора · L · M4
- ⚪ [**SYNC-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1725) Хаос-тесты кластера · M · M4
- 🟡 [**SYNC-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1729) Настройки интерфейса синхронизируются между устройствами профиля · M · M10 · на устройствах ✅ 0/28
- ⚪ [**SYNC-023**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1738) Apple TV и свой сервер — полноправные участники живой синхронизации · L · M5
- 🟡 [**SRV-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1745) Каркас сервера · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1749) OpenAPI и контрактные тесты · S · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1753) Аутентификация и pairing клиентов · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1757) TLS и mDNS-анонс · S · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1761) Библиотеки на сервере · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1765) Media API и клиент своего сервера в ядре · L · M4 · на устройствах ✅ 1/78
- 🟡 [**SRV-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1771) Direct play · S · M4 · на устройствах ✅ 1/78
- 🟡 [**SRV-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1775) Транскод-менеджер · L · M4 · на устройствах ✅ 1/78
- ⚪ [**SRV-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1780) HW-ускорение и тон-маппинг · L · M4
- ⚪ [**SRV-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1785) Remux для AVPlayer и транскод аудио · M · M4
- 🟡 [**SRV-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1790) API задач и события WebSocket · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1794) «Оптимизировать для загрузки» [P1] · S · M4 · на устройствах ✅ 0/7
- ⚪ [**SRV-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1798) Удалённый доступ через iroh · L · M4
- 🟡 [**SRV-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1805) Веб-админка сервера · L · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1811) Хранилище и retention на сервере · M · M4 · нет строк в каталоге проверок
- ⚪ [**SRV-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1816) [full] Twitch-задачи на сервере · M · M7
- 🟡 [**SRV-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1822) Нагрузочные тесты и безопасность сервера · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1827) Сборки сервера · M · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1832) Сервер сообщает «идёт просмотр» (для обновлений ОС) · S · M8 · нет строк в каталоге проверок
- 🟡 [**SRV-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1836) Сервер одной командой: служба, зависимости, Docker · M · M4 · на устройствах ✅ 6/104
- 🟡 [**SRV-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1840) Настройка сервера из приложения: найти, подключить, выбрать папки · L · M4 · на устройствах ✅ 6/84
- 🟡 [**SRV-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1844) Несколько серверов — одна библиотека, все равны (федерация) · L · M4 · нет строк в каталоге проверок
- 🟡 [**SRV-023**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1848) «Найден новый сервер — нажмите, чтобы настроить» (даже если приложение не запущено) · L · M4 · на устройствах ✅ 0/20
- 🟡 [**SRV-024**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1859) AniDB UDP и trickplay на сервере · M · M4 · на устройствах ✅ 0/74
- 🟡 [**SRV-025**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1863) Одна библиотека нескольких серверов в приложении · M · M4 · на устройствах ✅ 5/49
- 🟡 [**SRV-026**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1867) [P1] Установка сервера, понятная новичку: одна команда — и дальше всё в веб-мастере · L · M4 · на устройствах ✅ 0/16

</details>

<details><summary><b>Музыка</b> <code>▓▓▓▓▓▓▓░░░ 68% (13/19)</code> · ⚪ 6 · 🔵 0 · 🟡 13 · ✅ 0</summary>

_MUS_

- 🟡 [**MUS-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1875) Музыкальная библиотека: схема и скан тегов · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1879) Воспроизведение v1 через libmpv в аудиорежиме · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1883) Очередь и плейлисты · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1887) UI музыкальной библиотеки · L · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1891) Now Playing и мини-плеер · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1895) Тексты песен · M · M6 · на устройствах ✅ 0/49
- ⚪ [**MUS-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1899) Системная интеграция аудио · M · M6
- 🟡 [**MUS-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1903) Свой аудиодвижок `pa-audio` · L · M6 · нет строк в каталоге проверок
- ⚪ [**MUS-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1908) Bit-perfect вывод · L · M6
- ⚪ [**MUS-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1912) DSD · M · M6
- ⚪ [**MUS-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1916) Обёртки `pa-audio` для систем · M · M6
- 🟡 [**MUS-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1920) Музыка из Plex, Jellyfin и Subsonic, офлайн-альбомы [P1] · M · M6 · на устройствах ✅ 1/7
- ⚪ [**MUS-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1925) Android Auto [P2] · M · M10
- ⚪ [**MUS-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1929) CarPlay Audio [P2] · M · M10
- 🟡 [**MUS-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1933) Продолжение музыки на другом устройстве, скробблинг, эквалайзер [P1/P2] · M · M6 · на устройствах ✅ 0/63
- 🟡 [**MUS-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1937) Аудиорежим MPVKit на Apple (`AudioKit`) · S · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1941) Распознавание музыки по звуку (AcoustID/Chromaprint) · M · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1945) Аудиокниги: медиатека и плеер · L · M6 · нет строк в каталоге проверок
- 🟡 [**MUS-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1949) Аудиокниги: распознавание и метаданные · M · M6 · нет строк в каталоге проверок

</details>

<details><summary><b>Twitch</b> <code>▓▓▓▓▓▓▓▓▓░ 92% (47/51)</code> · ⚪ 4 · 🔵 0 · 🟡 47 · ✅ 0</summary>

_TWI_

- 🟡 [**TWI-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1960) `pa-twitch`: клиент Helix · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1964) Вход через Device Code Flow · M · M7 · нет строк в каталоге проверок
- ⚪ [**TWI-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1968) Прототип режима «без логина» · M · M7
- 🟡 [**TWI-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1974) Воспроизведение: GQL → usher и удалённый конфиг · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1978) Запасной режим: официальный embed · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1982) Live: низкая задержка и реклама «как есть» · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1986) Модель данных Twitch в библиотеке · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1990) Главы и категории VOD · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1994) Уведомления «X в эфире» без облака · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1998) Live-чат: абстракция ChatSource · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2002) Эмоуты и бейджи · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2006) Отрисовка чата · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2010) UI раздела Twitch (Flutter) и брендинг · L · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2014) Плеер Twitch · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2018) Ключи синхронизации и выбор источника · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2025) [full] Чат-replay VOD онлайн · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2029) [full] Загрузчик VOD · L · M7 · на устройствах ✅ 0/5
- 🟡 [**TWI-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2033) [full] Запись live · L · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2038) [full] Хранилище, имена файлов, импорт, правила записи · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2042) Канареечный тест Twitch в nightly CI · S · M7 · нет строк в каталоге проверок
- ⚪ [**TWI-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2049) Twitch на Android TV · M · M7
- 🟡 [**TWI-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2055) Мультипросмотр 2–4 стримов [P2] · M · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-023**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2059) Сторонние эмоуты 7TV, BetterTTV, FFZ в чате · M · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-024**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2063) Фильтры и ввод в чате · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-025**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2067) [full] Live DVR по окну плейлиста и «Смотреть с начала эфира» · M · M7 · на устройствах ✅ 0/5
- 🟡 [**TWI-026**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2071) [full] Архив стримов как сериал: стример → игра → части · M · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-027**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2075) Быстрый переход по стриму: «Пропустить болтовню» · S · M7 · нет строк в каталоге проверок
- 🟡 [**TWI-028**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2079) [full] Сохранение «всё вместе»: видео, чат, игра, метаданные · M · M7 · на устройствах ✅ 0/7
- 🟡 [**TWI-029**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2083) Официальный плеер Twitch на Windows и Linux · M · M10 · на устройствах ✅ 10/1524
- 🟡 [**TWI-030**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2087) [full] Включить нативный плеер Twitch через подписанный конфиг · S · M10 · нет строк в каталоге проверок
- ⚪ [**TWI-031**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2091) Эпик: Twitch — полноценный клиент (запрос владельца 2026-11-25) · L · M10
- 🟡 [**TWI-032**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2096) Аватар и имя аккаунта Twitch в приложении · S · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-033**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2100) Фоллов и отписка из приложения · S · M10 · на устройствах ✅ 1/35
- 🟡 [**TWI-034**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2105) Обзор Twitch: категории, эфиры в категории, поиск стримеров · M · M10 · на устройствах ✅ 0/92
- 🟡 [**TWI-035**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2109) [full] Кнопка «Записать» в эфире и готовая запись по окончании · S · M10 · на устройствах ✅ 0/30
- 🟡 [**TWI-036**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2113) Страница канала целиком: эфир, записи, клипы, расписание, о канале · M · M10 · нет строк в каталоге проверок
- ⚪ [**TWI-037**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2120) «Ссылки канала»: панели под стримом (баннеры и ссылки) · M · M10
- 🟡 [**TWI-038**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2127) Чат на телефоне, пока эфир идёт на ТВ или компьютере · M · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-039**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2134) Пузырь «Отправлено» с игривой анимацией · S · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-040**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2144) Клип из приложения · S · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-041**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2148) Чат рядом со встроенным плеером Twitch · M · M10 · на устройствах ✅ 0/5
- 🟡 [**TWI-042**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2152) Главы записей Twitch из GQL в плеере · S · M10 · нет строк в каталоге проверок
- 🟡 [**TWI-043**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2156) Свежие превью эфиров при каждом открытии вкладки · S · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-044**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2160) Число зрителей везде: живое обновление и плавная «прокрутка» цифр · M · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-045**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2164) Вход в Twitch на всех своих устройствах (E2E через синхронизацию семьи) · M · M10 · на устройствах ✅ 0/14
- 🟡 [**TWI-046**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2169) «Сейчас в эфире» сверху главной приложения · M · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-047**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2174) Боковая панель фолловов с эфирами (как у Twitch на компьютере) · S · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-048**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2179) Низкая задержка: индикатор отставания и «Догнать эфир» · S · M10 · на устройствах ✅ 0/7
- 🟡 [**TWI-049**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2183) Удобный чат: ответы, упоминания, карточка зрителя, пауза прокрутки · M · M10 · на устройствах ✅ 0/51
- 🟡 [**TWI-050**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2188) Уведомления «в эфире» с кадром и кнопкой «Смотреть» · S · M10 · на устройствах ✅ 0/6
- 🟡 [**TWI-051**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2193) Мини-плеер эфира при переходах по приложению · M · M10 · на устройствах ✅ 0/41

</details>

<details><summary><b>Дистрибутив</b> <code>▓▓▓▓▓▓░░░░ 62% (23/37)</code> · ⚪ 14 · 🔵 0 · 🟡 23 · ✅ 0</summary>

_DIST_

- 🟡 [**DIST-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2205) Прототип образа · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2209) Сборка образа в CI и политика подписи · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2213) Брендинг ОС · S · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2217) Установщик: обнаружение дисков (Go) · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2221) Установщик: разметка, `bootc install`, конфигурация, файл ответов · L · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2225) Установщик: TUI (bubbletea) · M · M8 · на устройствах ✅ 0/13
- 🟡 [**DIST-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2230) Live-ISO · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2234) QEMU-тесты установки в CI · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2239) `alpha-updated`: агент обновлений · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2243) Снапшоты `/var` и откат состояния · M · M8 · на устройствах ✅ 0/5
- 🟡 [**DIST-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2248) greenboot и тесты обновления и отката · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2253) Каналы и поэтапная раскатка · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2258) `alpha-admin`: бэкенд (Go) · L · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2262) `alpha-admin`: веб-интерфейс · L · M8 · на устройствах ✅ 0/36
- 🟡 [**DIST-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2266) Сервис хранилища и мастер пулов · L · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2271) Обслуживание и уведомления · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2282) Мастер замены диска · M · M8 · нет строк в каталоге проверок
- 🟡 [**DIST-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2293) Samba, пользователи и firewall · M · M8 · на устройствах ✅ 0/22
- 🟡 [**DIST-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2299) Медиасервер в образе и VAAPI · M · M8 · нет строк в каталоге проверок
- ⚪ [**DIST-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2304) Вариант образа с NVIDIA [фаза 2] · L · M8
- ⚪ [**DIST-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2308) Веб-установщик для NAS без монитора [фаза 2] · M · M10
- ⚪ [**DIST-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2312) LUKS2 + TPM2 [фаза 2] · M · M10
- ⚪ [**DIST-023**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2316) Режим «Медиа-архив»: mergerfs + SnapRAID [фаза 2] · M · M10
- ⚪ [**DIST-024**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2320) Хостинг ISO · S · M8
- ⚪ [**DIST-025**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2324) (owner) Раннер с реальным железом · M · M8 · владелец
- ⚪ [**DIST-026**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2328) Переход на новую major-версию Fedora (45 → 46) · M · M10
- ⚪ [**DIST-027**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2332) Бэкапы и снапшоты пулов [P2] · L · M10
- 🟡 [**DIST-032**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2353) Wi-Fi и сеть прямо с главной · M · M8 · на устройствах ✅ 1/38
- ⚪ [**DIST-033**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2357) Сервер Kinolune: настройка с телефона в пару нажатий · M · M10
- 🟡 [**DIST-034**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2361) Установщик: подробный прогресс каждого шага (как в pacman) · M · M8 · на устройствах ✅ 0/1
- 🟡 [**DIST-035**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2366) Обновления Kinolune OS из клиентского приложения · M · M8 · на устройствах ✅ 0/35
- 🟡 [**DIST-036**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2371) Обновления ОС с экрана без пароля: уведомление и меню «Обновить» · M · M10 · на устройствах ✅ 0/4
- ⚪ [**DIST-037**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2376) Загрузка и установка обновления: логотип и аккуратная полоса вместо отладочного текста · M · M10
- ⚪ [**DIST-038**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2380) AMD: H.264 и HEVC в VA-API через Mesa «freeworld» и проверка версий Mesa в CI · S · M8
- ⚪ [**DIST-039**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2384) Терминал: единый псевдографический интерфейс управления Kinolune OS · L · M10
- ⚪ [**DIST-040**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2388) Веб-управление с нуля: уровень Proxmox VE, без «нейрослопа» · L · M10
- ⚪ [**DIST-041**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2393) Кластер узлов Kinolune OS: все равноправные, без главного · L · M10

</details>

<details><summary><b>Сборка и релизы</b> <code>▓▓▓▓▓▓░░░░ 59% (37/63)</code> · ⚪ 26 · 🔵 0 · 🟡 8 · ✅ 29</summary>

_PKG, CI, REPO_

- ✅ [**REPO-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L229) Каркас монорепо · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L233) LICENSE, SPDX-заголовки и REUSE · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L237) CONTRIBUTING, CODE_OF_CONDUCT, SECURITY · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L241) DCO-проверка и линт заголовка PR · S · M0 · проверка на устройстве не нужна
- ⚪ [**REPO-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L245) (owner) CODEOWNERS, rulesets и окружения · S · M0 · владелец
- ✅ [**REPO-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L249) Шаблоны issue и PR, метки как код · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L253) AGENTS.md и CLAUDE.md для агентов · S · M0 · проверка на устройстве не нужна
- ⚪ [**REPO-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L257) Закрепить toolchain, `just bootstrap`, Dev Container · M · M0
- ✅ [**REPO-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L261) Политика секретов · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L265) release-please (manifest mode) · S · M0 · проверка на устройстве не нужна
- ⚪ [**REPO-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L270) (owner) Подготовка и переключение репо в публичный режим · S · M0 · владелец
- ✅ [**REPO-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L274) Инструменты ROADMAP: `just roadmap lint` и `just roadmap next` · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L278) Dependabot или Renovate · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L282) Аккуратная структура репозитория · M · M10 · проверка на устройстве не нужна
- ✅ [**REPO-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L286) Живая страница прогресса в ветке `progress` · M · M0 · проверка на устройстве не нужна
- ✅ [**REPO-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L290) Занять задачу одной командой: `just roadmap claim &lt;ID&gt;` · S · M0 · проверка на устройстве не нужна
- ✅ [**REPO-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L295) ROADMAP без конфликтов: заметки о ходе задач — в своих файлах, без ручной таблицы счётчиков · S · M1 · проверка на устройстве не нужна
- ⚪ [**REPO-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L299) Проверки на системах — по файлу на проверку; затем задачи ROADMAP — по файлу на задачу · M · M1
- ✅ [**REPO-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L303) Дорожная карта — по файлу на задачу; ROADMAP собирается из файлов; брошенную задачу можно забрать через 3 дня · M · M1 · проверка на устройстве не нужна
- ✅ [**REPO-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L307) Прогресс-бары: отдельно «выполнено и слито» и «выполнено, но ещё не слито» · S · M1 · проверка на устройстве не нужна
- ✅ [**CI-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L314) `rust.yml`: fmt, clippy, nextest · S · M0 · проверка на устройстве не нужна
- ✅ [**CI-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L318) Безопасный CI для PR из форков · S · M0 · проверка на устройстве не нужна
- ✅ [**CI-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L322) `cargo deny` и `cargo audit` · S · M0 · проверка на устройстве не нужна
- ✅ [**CI-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L326) Матрица Rust-таргетов и sccache · M · M0 · проверка на устройстве не нужна
- ✅ [**CI-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L331) `flutter.yml` · M · M0 · проверка на устройстве не нужна
- ⚪ [**CI-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L336) `android.yml`: нативные модули и эмулятор · M · M1
- ✅ [**CI-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L340) `apple.yml` на macOS-runner · M · M0 · проверка на устройстве не нужна
- ✅ [**CI-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L345) Кэш и раздача артефактов FFmpeg и libmpv · S · M1 · проверка на устройстве не нужна
- ⚪ [**CI-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L349) Golden-скриншоты Flutter по плотностям · S · M1
- ⚪ [**CI-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L353) Eval распознавания на каждый PR · S · M2
- ⚪ [**CI-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L357) Nightly и релизный пайплайн · M · M1
- ✅ [**CI-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L361) Сетевые интеграционные тесты · M · M1 · проверка на устройстве не нужна
- ✅ [**CI-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L366) Gradle в CI без падений на HTTP 429 от Maven Central · S · M0 · проверка на устройстве не нужна
- ✅ [**CI-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L370) Быстрый CI на PR и экономия токенов агентов на тестах · M · M0 · проверка на устройстве не нужна
- ✅ [**CI-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L375) Дешёвые проверки PR (DCO, заголовок, Roadmap, Hygiene, Legal) на draft-PR · S · M0 · проверка на устройстве не нужна
- ✅ [**CI-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L380) [P0] Быстрая посадка: полный CI на каждый push в готовый PR и слияние, как только он зелёный · S · M1 · проверка на устройстве не нужна
- ✅ [**CI-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L384) [P0] Тяжёлые проверки — не на PR, а на main и ночью · S · M1 · проверка на устройстве не нужна
- ⚪ [**PKG-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2676) Раскладка артефактов, подписи и `releases.json` · S · M1
- ⚪ [**PKG-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2682) Linux: AppImage, deb, rpm · M · M1
- ⚪ [**PKG-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2687) Flathub · M · M10
- ⚪ [**PKG-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2691) AUR · S · M10
- ⚪ [**PKG-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2695) Windows: установщик, автообновление, подпись · M · M1
- ⚪ [**PKG-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2699) winget · S · M10
- ⚪ [**PKG-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2703) [store] Microsoft Store · M · M10
- ⚪ [**PKG-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2707) macOS: DMG, нотаризация, обновления, Homebrew · M · M5
- ⚪ [**PKG-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2711) Android: APK в GitHub Releases · S · M1
- ⚪ [**PKG-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2715) F-Droid · L · M10
- ⚪ [**PKG-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2719) (owner) [store] Google Play · L · M10 · владелец
- ⚪ [**PKG-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2723) (owner) Apple Developer Program и конвейер TestFlight · M · M5 · владелец
- ⚪ [**PKG-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2727) Пакет для ревью App Store · M · M10
- ⚪ [**PKG-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2731) Матрица флейворов store и full по каналам · S · M1
- ⚪ [**PKG-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2735) [store] Чаевые через IAP или удаление экрана донатов · M · M10
- ⚪ [**PKG-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2739) Пакет соответствия LGPL · M · M1
- ⚪ [**PKG-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2743) Автообновление десктопа: каналы и UX · M · M5
- 🟡 [**PKG-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2747) Обновление из приложения (full-флейвор) · M · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2751) macOS: неподписанная сборка приложения в GitHub Releases · M · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2755) Windows: портативная сборка приложения в GitHub Releases · M · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2759) macOS: падение при старте видео (CoreAudio, alpha.11) и проверка воспроизведения в CI · S · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2763) Установщик Windows и автообновление на Windows, macOS и Linux · M · M1 · нет строк в каталоге проверок
- 🟡 [**PKG-023**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2767) Репозитории APT и DNF: установка из терминала и обновление через `apt upgrade` / `dnf upgrade` · M · M8 · нет строк в каталоге проверок
- 🟡 [**PKG-024**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2772) Тихие обновления · S · M10 · на устройствах ✅ 0/16
- 🟡 [**PKG-025**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2776) Предрелизная проверка сборки на сервере сборки · M · M10 · нет строк в каталоге проверок
- ⚪ [**PKG-026**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2780) Сборка для Linux на ARM (aarch64) · M · M10

</details>

<details><summary><b>Качество и тесты</b> <code>▓▓▓▓▓▓░░░░ 59% (13/22)</code> · ⚪ 9 · 🔵 0 · 🟡 3 · ✅ 10</summary>

_QA_

- ✅ [**QA-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2789) Тест-стратегия · S · M0 · проверка на устройстве не нужна
- 🟡 [**QA-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2793) Тестовые медиа-сэмплы · M · M0 · на устройствах ✅ 0/2
- ⚪ [**QA-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2797) Матрица воспроизведения (smoke) · M · M1
- ⚪ [**QA-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2801) E2E-тесты Flutter · M · M1
- ✅ [**QA-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2805) Фаззинг · M · M3 · проверка на устройстве не нужна
- ✅ [**QA-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2810) Бюджеты производительности UI · M · M1 · проверка на устройстве не нужна
- 🟡 [**QA-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2814) Тесты на плохой сети · M · M1 · на устройствах ✅ 0/7
- ⚪ [**QA-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2818) Релизный чек-лист · S · M1
- 🟡 [**QA-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2822) Аудит доступности и локализации · M · M1 · на устройствах ✅ 0/14
- ✅ [**QA-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2826) Модель угроз и ревью безопасности · M · M4 · проверка на устройстве не нужна
- ⚪ [**QA-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2830) (owner) Лаборатория устройств и бета-программа · M · M1 · владелец
- ⚪ [**QA-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2834) Отчёты об ошибках от пользователей по кнопке (после редизайна) · M · M10
- ⚪ [**QA-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2838) (owner) Дежурный агент по почте: исправление ошибок из отчётов · S · M10 · владелец
- ✅ [**QA-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2842) Каталог проверок: все кнопки, меню и функции на всех платформах · M · M3 · проверка на устройстве не нужна
- ✅ [**QA-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2846) Исправления по каталогу проверок · M · M3 · проверка на устройстве не нужна
- ✅ [**QA-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2850) Живые e2e-тесты: настоящее приложение, сеть и SMB · M · M10 · проверка на устройстве не нужна
- ✅ [**QA-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2854) Живые тесты на Windows: настоящее установленное приложение · M · M10 · проверка на устройстве не нужна
- ⚪ [**QA-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2858) Живые тесты на macOS: настоящее приложение, захват экрана и клики · M · M10
- ⚪ [**QA-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2862) Живые тесты на симуляторе iPhone и iPad · M · M10
- ⚪ [**QA-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2866) (owner) Проход с экранными чтецами на устройствах · M · M1 · владелец
- ✅ [**QA-028**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2898) Живая проверка дизайна v2 на Apple · M · M10 · проверка на устройстве не нужна
- ✅ [**QA-029**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2902) [P1] Приложения Apple на копии реальной медиатеки · M · M10 · проверка на устройстве не нужна

</details>

<details><summary><b>Документы и право</b> <code>▓▓▓▓▓░░░░░ 48% (22/46)</code> · ⚪ 24 · 🔵 0 · 🟡 0 · ✅ 22</summary>

_DOC, LEGAL, COMM, DEC_

- ✅ [**DEC-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L138) (owner) Сделать `DenisHumen/kinolune` публичным; решить судьбу `project_alpha-releases` · S · M0 · проверка на устройстве не нужна
- ✅ [**DEC-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L142) (owner) Лицензия кода: MPL-2.0 (рекомендация) или GPL-3.0 · S · M0 · проверка на устройстве не нужна
- ✅ [**DEC-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L146) (owner) Донаты в store-сборках: без ссылок или «чаевые» через IAP · S · M5 · проверка на устройстве не нужна
- ✅ [**DEC-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L150) (owner) Название и бренд продукта (и имя NAS-ОС) · S · M1 · проверка на устройстве не нужна
- ✅ [**DEC-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L154) (owner) Юридическая позиция по кодекам (H.264/HEVC/AAC, RPM Fusion, своя сборка FFmpeg на сервере) · S · M4 · проверка на устройстве не нужна
- ✅ [**DEC-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L158) (owner) Twitch без логина: публичные данные через GQL или только вход через Device Code Flow · S · M7 · проверка на устройстве не нужна
- ⚪ [**DEC-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L162) (owner) Аккаунты и юрисдикция: Apple Developer, Google Play, SignPath, Microsoft Store · S · M1 · владелец
- ✅ [**DEC-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L166) (owner) Ключ TMDB в открытом коде: встроенный ключ проекта по умолчанию или обязательный свой ключ · S · M2 · проверка на устройстве не нужна
- ⚪ [**DEC-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L170) (owner) Референс дизайна сайта и VPS для сайта-визитки · S · M10 · владелец
- ⚪ [**DEC-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L174) (owner) Железо для Kinolune OS: управление и своё устройство · S · M10 · владелец
- ✅ [**DOC-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2914) Базовый набор ADR · M · M0 · проверка на устройстве не нужна
- ⚪ [**DOC-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2918) Настройка среды разработчика · S · M0
- ✅ [**DOC-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2922) Обзор архитектуры · M · M1 · проверка на устройстве не нужна
- ✅ [**DOC-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2926) Документация API · S · M4 · проверка на устройстве не нужна
- ✅ [**DOC-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2931) Пользовательская документация: приложение · M · M1 · проверка на устройстве не нужна
- ⚪ [**DOC-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2935) Пользовательская документация: сервер · M · M4
- ⚪ [**DOC-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2939) Пользовательская документация: NAS-ОС · M · M8
- ✅ [**DOC-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2944) Пользовательская документация: Twitch и музыка · S · M7 · проверка на устройстве не нужна
- ⚪ [**DOC-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2950) Runbooks · M · M7
- ⚪ [**DOC-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2954) Отчёт о качестве распознавания · M · M10
- ⚪ [**DOC-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2958) Пошаговые руководства «для чайника»: как поставить и настроить сервер · L · M10
- ✅ [**DOC-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2962) Главный README заново: v2, свежие снимки, актуальные платформы · S · M0 · проверка на устройстве не нужна
- ⚪ [**DOC-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2966) README: снимки с телефона (iPhone и Android) · S · M0
- ⚪ [**DOC-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2970) README: снимки с Apple TV · S · M0
- ✅ [**DOC-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2974) Демо-медиатека из фильмов со свободной лицензией · M · M0 · проверка на устройстве не нужна
- ✅ [**DOC-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2978) Короткий README: витрина вместо инструкции · S · M0 · проверка на устройстве не нужна
- ⚪ [**LEGAL-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2985) (owner) Письмо в TMDB · S · M0 · владелец
- ✅ [**LEGAL-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2989) Таблица условий провайдеров · M · M1 · проверка на устройстве не нужна
- ✅ [**LEGAL-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2993) Лицензии данных маппингов аниме · S · M1 · проверка на устройстве не нужна
- ⚪ [**LEGAL-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2997) (owner) Патенты кодеков, Dolby и DTS · M · M4 · владелец
- ✅ [**LEGAL-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3001) Проверка названия и товарных знаков · S · M0 · проверка на устройстве не нужна
- ⚪ [**LEGAL-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3005) (owner) Twitch: ToS, Developer Agreement, регистрация приложения · M · M7 · владелец
- ✅ [**LEGAL-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3009) Политика конфиденциальности · S · M1 · проверка на устройстве не нужна
- ⚪ [**LEGAL-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3013) Политика донатов в сторах · S · M10
- ✅ [**LEGAL-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3018) Аудит лицензий зависимостей и ассетов · M · M1 · проверка на устройстве не нужна
- ⚪ [**LEGAL-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3023) Юридические вопросы дистрибутива · M · M8
- ⚪ [**COMM-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3091) (owner) FUNDING.yml и площадки донатов · S · M0 · владелец
- ✅ [**COMM-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3095) GitHub Discussions и запросы функций · S · M0 · проверка на устройстве не нужна
- ✅ [**COMM-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3099) README на русском и английском · S · M0 · проверка на устройстве не нужна
- ⚪ [**COMM-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3103) Good first issues из ROADMAP · S · M1
- ⚪ [**COMM-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3108) (owner) Каналы общения и анонсы · S · M1 · владелец
- ⚪ [**COMM-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3112) Переводы силами сообщества · S · M10
- ⚪ [**COMM-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3117) Промо-ролики высочайшего качества · L · M10
- ⚪ [**COMM-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3121) Запуск и продвижение: аудитория до подписки · M · M10
- ⚪ [**COMM-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3125) Короткие смешные ролики для TikTok через Blender · M · M10
- ⚪ [**COMM-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3130) Видео-руководства на YouTube: 3D-ролики в Blender и запись установки дистрибутива с озвучкой на трёх языках · L · M10

</details>

<details><summary><b>Сайт</b> <code>▓▓▓▓▓░░░░░ 50% (5/10)</code> · ⚪ 5 · 🔵 0 · 🟡 3 · ✅ 2</summary>

_SITE_

- 🟡 [**SITE-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3035) Каркас сайта · M · M1 · на устройствах ✅ 0/41
- ⚪ [**SITE-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3040) Страница «Скачать» · M · M10
- ✅ [**SITE-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3045) Документация и API на сайте · S · M4 · проверка на устройстве не нужна
- 🟡 [**SITE-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3050) Хостинг подписанных манифестов · S · M1 · на устройствах ✅ 0/5
- ⚪ [**SITE-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3055) Донаты и публичный roadmap · S · M1
- ⚪ [**SITE-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3059) (owner) Домен и поддомен загрузок · S · M8 · владелец
- ⚪ [**SITE-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3064) Сайт-визитка на VPS: скачать всё одной кнопкой, QR в сторы, ISO, документация · L · M10
- ⚪ [**SITE-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3070) Сайт: дизайн уровня лучших продуктовых сайтов — коалиция дизайн-агентов (после доработки приложения) · L · M10
- 🟡 [**SITE-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3075) Копия сайта на GitHub Pages уступает kinolune.com; README ведёт на сайт · S · M10 · на устройствах ✅ 0/6
- ✅ [**SITE-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3080) [P2] В выдаче поисковика у kinolune.com нет логотипа — вместо него серый значок-заглушка · S · M10 · проверка на устройстве не нужна

</details>

<details><summary><b>Заготовки подписки</b> <code>▓▓▓▓▓▓▓▓▓░ 88% (7/8)</code> · ⚪ 1 · 🔵 0 · 🟡 1 · ✅ 6</summary>

_SUB_

- ✅ [**SUB-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3162) Стратегия и ADR готовности к подписке · S · M10 · проверка на устройстве не нужна
- ✅ [**SUB-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3166) `Entitlements`: одна точка решения доступности · S · M10 · проверка на устройстве не нужна
- ✅ [**SUB-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3171) `ApiKeySource`: ключи провайдеров в одном месте · S · M10 · проверка на устройстве не нужна
- ✅ [**SUB-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3176) `SyncBackend`: общий интерфейс доставки журнала · M · M10 · проверка на устройстве не нужна
- ✅ [**SUB-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3181) `Notifier`: уведомления через один интерфейс · S · M10 · проверка на устройстве не нужна
- ⚪ [**SUB-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3187) `RemoteAccess`: транспорт вне дома · S · M10
- ✅ [**SUB-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3192) `AiProvider`: модель для ИИ-функций · S · M10 · проверка на устройстве не нужна
- 🟡 [**SUB-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3197) Канал обновлений «бета» · S · M10 · на устройствах ✅ 0/5

</details>

<details><summary><b>Эксперименты</b> <code>▓░░░░░░░░░ 8% (1/13)</code> · ⚪ 12 · 🔵 0 · 🟡 1 · ✅ 0</summary>

_M11, M12, M17_

- 🟡 [**META-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L799) LLM-fallback по opt-in · M · M17 · нет строк в каталоге проверок
- ⚪ [**META-044**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L910) [P3] Франшизы аниме: что смотреть дальше — предложение продолжения в хронологическом порядке (эксперимент) · M · M17
- ⚪ [**PLAY-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L991) Меню Blu-ray BD-J (Java) на компьютере и сервере [может быть] · L · M12
- ⚪ [**TV-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1639) Режим ТВ: быстрое меню, уведомления, диалоги, экранная клавиатура · L · M12
- ⚪ [**DIST-028**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2336) ТВ-оболочка ОС: исследование и ADR [может быть] · S · M12
- ⚪ [**DIST-029**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2340) Kinolune-сессия: вход сразу в полноэкранный Kinolune [может быть] · L · M12
- ⚪ [**DIST-030**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2344) Переключение «Рабочий стол ↔ Kinolune» и доработанный KDE Plasma [может быть] · M · M12
- ⚪ [**DIST-031**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2349) Системные настройки внутри оболочки [может быть] · L · M12
- ⚪ [**EXT-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3141) watchOS и visionOS: исследование и ADR [P2] · S · M11
- ⚪ [**EXT-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3145) Apple Watch: пульт воспроизведения [P2] · L · M11
- ⚪ [**EXT-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3149) Apple Watch: уведомления и «сейчас играет» [P2] · M · M11
- ⚪ [**EXT-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3153) visionOS: экспериментальный клиент [P2] · L · M11
- ⚪ [**SUB-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3238) [cloud] ИИ-функции Kinolune+ · L · M17

</details>

<details><summary><b>Подписка</b> <code>▓▓░░░░░░░░ 17% (5/30)</code> · ⚪ 25 · 🔵 0 · 🟡 2 · ✅ 3</summary>

_M13_

- ⚪ [**DEC-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L178) (owner) Статус «трейдера» по EU DSA для продажи Kinolune+ физлицом · S · M13 · владелец
- 🟡 [**SYNC-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1733) [P1] Облачная синхронизация за секунды, а не раз в 5 минут · M · M13 · на устройствах ✅ 0/7
- ⚪ [**SUB-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3202) [cloud] Аккаунт и оплата Kinolune+ · L · M13
- ⚪ [**SUB-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3211) [cloud] Наш ретранслятор для доступа вне дома · M · M13
- 🟡 [**SUB-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3219) [cloud] Облачная синхронизация и бэкап (E2E) · M · M13 · на устройствах ✅ 0/7
- ⚪ [**SUB-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3226) [cloud] Push-уведомления · M · M13
- ⚪ [**SUB-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3233) [cloud] Прокси метаданных и субтитров с квотами · M · M13
- ⚪ [**SUB-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3243) Магазины: модель продажи · M · M13
- ⚪ [**SUB-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3248) Юридическое: условия, конфиденциальность, налоги · M · M13
- ⚪ [**SUB-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3252) Сайт и стратегия v3 · S · M13
- ✅ [**SUB-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3256) ADR: аккаунты, достижения, бэкенд и админка · M · M13 · проверка на устройстве не нужна
- ✅ [**SUB-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3267) Ядро достижений `pa-achievements` · L · M13 · проверка на устройстве не нужна
- ⚪ [**SUB-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3274) Достижения, которые интересно получать: типы условий и первые наборы · M · M13
- ⚪ [**SUB-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3279) [cloud] Редкость достижений · M · M13
- ⚪ [**SUB-023**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3289) Достижения в приложении · M · M13
- ⚪ [**SUB-024**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3296) [cloud] Бэкенд на Rust · L · M13
- ⚪ [**SUB-025**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3302) [cloud] Кластер Kubernetes на трёх VPS · L · M13
- ⚪ [**SUB-026**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3308) [cloud] Веб-админка · L · M13
- ⚪ [**SUB-027**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3313) [cloud] Баны с причиной и отменой подписки · M · M13
- ⚪ [**SUB-028**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3319) [cloud] Подарочные коды на 1, 2 и 3 месяца · M · M13
- ⚪ [**SUB-029**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3325) [cloud] Доступ агентов к бэкенду и админке · M · M13
- ⚪ [**SUB-030**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3329) [cloud] Статистика и обратная связь в админке · M · M13
- ⚪ [**SUB-031**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3334) [cloud] Пульт в «островке» через наше облако · M · M13
- ⚪ [**SUB-032**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3338) [cloud] Облачные аккаунты: принципы с первого дня · M · M13
- ⚪ [**SUB-033**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3342) [cloud] Защита Kinolune+ от обхода [P1] · L · M13
- ✅ [**SUB-034**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3349) Домен `kinolune.com` в клиентах: адреса в одном модуле констант · S · M13 · проверка на устройстве не нужна
- ⚪ [**SUB-035**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3354) [P1] Kinolune+: живая оплата сразу (физлицо, позже ФОП) · M · M13
- ⚪ [**SUB-036**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3360) [cloud] Telegram-бот мониторинга сайта и бэкенда (вход по логину и паролю) · M · M13
- ⚪ [**SUB-037**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3365) [cloud] Бэкапы 3-2-1 и переключение уже с двух серверов (план на будущее) · M · M13
- ⚪ [**SUB-038**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3369) [cloud] Проверить настоящий вход через Apple и Google · M · M13

</details>

<details><summary><b>Социальное</b> <code>░░░░░░░░░░ 0% (0/7)</code> · ⚪ 7 · 🔵 0 · 🟡 0 · ✅ 0</summary>

_M15_

- ⚪ [**SOC-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4293) ADR социальных функций · M · M15
- ⚪ [**SOC-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4297) Публичный профиль: никнейм, аватар, видимость · M · M15
- ⚪ [**SOC-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4301) Друзья · M · M15
- ⚪ [**SOC-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4305) Что смотрят друзья и их достижения · M · M15
- ⚪ [**SOC-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4309) Дашборды на аккаунте · M · M15
- ⚪ [**SOC-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4313) Передача файлов между друзьями со сквозным шифрованием · L · M15
- ⚪ [**SOC-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4317) Модерация и безопасность социальных функций · M · M15

</details>

<details><summary><b>Экосистема</b> <code>░░░░░░░░░░ 0% (0/20)</code> · ⚪ 20 · 🔵 0 · 🟡 0 · ✅ 0</summary>

_M16_

- ⚪ [**QA-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2870) Финальный аудит: карта проекта по файлам с отметками · S · M16
- ⚪ [**QA-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2874) Финальный аудит: качество и надёжность кода · L · M16
- ⚪ [**QA-023**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2878) Финальный аудит: улучшения по итогам · L · M16
- ⚪ [**QA-024**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2882) Red team: взлом собственной системы на отдельном VPS · L · M16
- ⚪ [**QA-025**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2886) Blue team: закрытие уязвимостей · L · M16
- ⚪ [**QA-026**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2890) Устойчивость: нагрузка и попытки «положить» систему · M · M16
- ⚪ [**QA-027**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L2894) Повторные живые тесты настоящих приложений после аудита · L · M16
- ⚪ [**ECO-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4334) ADR и протокол «приложение ↔ сервер» · M · M16
- ⚪ [**ECO-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4338) Подключение приложений к серверу: одноразовый код, QR, логин · M · M16
- ⚪ [**ECO-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4342) Приём файлов на сервере · M · M16
- ⚪ [**ECO-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4346) «Присланное» в Kinolune · M · M16
- ⚪ [**ECO-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4350) События и синхронизация состояния присланного · S · M16
- ⚪ [**ECO-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4354) Тестовый поставщик и общий e2e · S · M16
- ⚪ [**ECO-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4358) Universal Video Downloader: отправка на сервер Kinolune (в репозитории UVD) · M · M16
- ⚪ [**ECO-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4362) Kinolune desktop как поставщик · S · M16
- ⚪ [**ECO-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4366) [cloud] Экосистема вне дома через облако · M · M16
- ⚪ [**ECO-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4370) UVD ↔ запущенный Kinolune: сопряжение через профиль и общие папки · L · M16
- ⚪ [**ECO-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4374) Живая карточка скачивания из UVD в Kinolune · M · M16
- ⚪ [**ECO-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4378) Отслеживание новых серий из UVD на карточке сериала Kinolune · M · M16
- ⚪ [**ECO-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4382) [cloud] UVD ↔ Kinolune через облако на всех устройствах · M · M16

</details>

<details><summary><b>Диски</b> <code>░░░░░░░░░░ 0% (0/6)</code> · ⚪ 6 · 🔵 0 · 🟡 0 · ✅ 0</summary>

_M14_

- ⚪ [**LIB-026**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L670) Копирование дисков: вопрос открыт (blocked: LEGAL-011) · L · M14
- ⚪ [**PLAY-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L995) Kinolune как Blu-ray/DVD-плеер: смотреть диск прямо с привода · M · M14
- ⚪ [**PLAY-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L999) (owner) Защищённые Blu-ray: лицензия AACS для воспроизведения · M · M14 · владелец
- ⚪ [**UI-048**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1380) Баннер «Найден диск» на всех устройствах · S · M14
- ⚪ [**MUS-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L1953) Аудио-CD в FLAC одним нажатием (blocked: LEGAL-011) · M · M14
- ⚪ [**LEGAL-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3027) Копирование дисков и позиционирование продукта в ЕС и других странах · S · M14

</details>

<details><summary><b>Баги</b> <code>▓▓▓▓▓▓▓▓▓▓ 98% (172/175)</code> · ⚪ 3 · 🔵 0 · 🟡 172 · ✅ 0</summary>

_BUG_

- 🟡 [**BUG-001**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3402) [P0] Память растёт при каждом открытии и закрытии плеера · M · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-002**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3406) [P1] Подвисание в первые 10 секунд первого просмотра по SMB · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-003**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3413) [P1] Состояние ошибки плеера «залипает» после безвредного сообщения mpv · S · M10 · на устройствах ✅ 0/7
- 🟡 [**BUG-004**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3417) [P1] Папка, найденная в сети, сохраняется по IP, а не по имени · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-005**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3421) [P2] Файлы из «свалки» показываются как фильм «clip» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-006**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3425) [P2] Белая вертикальная линия на карточке «Продолжить» · S · M10 · на устройствах ✅ 0/7
- 🟡 [**BUG-007**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3429) [P1] Тест шины событий pa_core зависает в CI · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-008**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3433) [P2] Долгие потоки ядра (синхронизация, поиск в сети) отписываются только со следующим событием · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-009**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3437) [P0] Медиа с верной подсказкой не распознаётся само — пользователя заставляют подтверждать вручную · M · M10 · на устройствах ✅ 0/7
- 🟡 [**BUG-010**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3441) [P1] База аниме не обновляется: сжатый выпуск читается как текст · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-011**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3445) [P1] Фильм с единственным верным кандидатом «Название: подзаголовок» не распознаётся сам · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-012**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3449) [P2] Строка «… стоит проверить» на главной и счётчик проверки в настройках не обновляются после распознавания · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-013**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3453) [P2] «Источники» показывают сырую английскую ошибку хранилища ключей · S · M10 · на устройствах ✅ 0/7
- 🟡 [**BUG-014**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3457) [P2] Серии нераспознанного сериала подписаны по-английски «Episode N» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-015**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3461) [P2] При перемотке в плеере падает построение семантики (`Null check operator` в `_updateSemanticsNodeGeometry`) · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-016**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3466) [P2] Плашка о хранилище ключей остаётся поверх видео в плеере · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-017**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3470) [P2] `tools/qa/e2e/run.sh` не собирает приложение в свежем клоне: нет шрифтов Inter · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-018**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3474) [P0] Папка SMB сканируется, но медиатека пуста: одна паника на имени файла рушит весь скан · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-019**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3478) [P0] На странице сериала не добраться до серий: длинный сезон уходит за край экрана · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-020**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3482) [P1] Пробел или «Воспроизвести» в конце серии запускает ту же серию заново вместо следующей · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-021**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3486) [P2] Фильм из нескольких частей показывает длительность только первой части · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-022**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3490) [P2] Windows: пути со смешанными разделителями · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-023**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3494) [P2] Фильм с точным оригинальным названием уходит на проверку: имя файла сравнивается с русским переводом · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-024**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3498) [P2] Диагностический отчёт на Windows: версия без номера сборки, пустой config.txt, не сказано, куда сохранён · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-025**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3502) [P2] Нажатие на уже выбранный раздел в левой панели не возвращает к списку раздела · S · M10 · на устройствах ✅ 1/7
- 🟡 [**BUG-026**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3506) [P0] Twitch: прямой эфир и запись открываются серым экраном, помогает только перезапуск · M · M10 · на устройствах ✅ 0/14
- 🟡 [**BUG-027**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3510) [P2] Windows: клик по выбранному разделу не закрыл страницу фильма (BUG-025 не воспроизведена) · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-028**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3515) [P0] Linux: прямой эфир Twitch открывается чёрным экраном, видео не идёт · M · M10 · нет строк в каталоге проверок
- ⚪ [**BUG-029**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3519) [P1] Linux: встроенный плеер Twitch после рекламной паузы падает с «There was a network error… (Error #2000)» · M · M10
- 🟡 [**BUG-030**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3526) [P1] Приложение никогда не скачивает удалённую настройку: опубликованная serial 3 (нативный плеер Twitch) не применяется · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-031**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3530) [P1] Установленная ОС не может обновиться: следит за `ghcr.io/denishumen/alpha-os:stable`, такого тега нет · M · M8 · нет строк в каталоге проверок
- 🟡 [**BUG-032**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3535) [P2] Установщик: «извлеките флешку и перезагрузите» ломает live-систему · S · M8 · нет строк в каталоге проверок
- 🟡 [**BUG-033**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3540) [P3] Установщик: первый экран выбора языка — латиницей вместо кириллицы · S · M8 · нет строк в каталоге проверок
- 🟡 [**BUG-034**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3546) [P3] ОС: в интерфейсах видны старые имена проекта и подсказка Cockpit · S · M8 · нет строк в каталоге проверок
- 🟡 [**BUG-035**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3550) [P0] Нативный плеер Twitch: эфир не играет (fMP4-сегменты), чат зависает на подключении · M · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-036**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3554) [P0] Чат Twitch со входом бесконечно висит на «Подключение к чату…» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-037**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3558) [P0] CI: «Android store bundle» падает на `jna-5.19.1.aar` после PLAY-AND-003 · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-038**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3562) [P1] CI: три Rust-теста иногда падают на раннерах GitHub и блокируют слияние · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-040**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3566) [P0] Синхронизация через папку принимает поддельные операции: смена адреса источника уводит сохранённый пароль · M · M10 · на устройствах ✅ 0/98
- 🟡 [**BUG-041**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3570) [P1] Сервер: доверие к loopback действует и для запросов через локальный обратный прокси · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-042**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3575) [P2] Сервер без TLS не проверяет `Host`: DNS rebinding к доверию loopback · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-043**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3580) [P2] Вход в семью без кода: поток запросов вытесняет настоящий, сверка всего 32 бита · S · M10 · на устройствах ✅ 0/14
- 🟡 [**BUG-044**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3584) [P1] Сервер в Docker: ключ хранилища секретов лежит в том же томе, что и секреты · S · M10 · нет строк в каталоге проверок
- ⚪ [**BUG-045**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3588) [P1] Twitch: отозванное из семьи устройство сохраняет действующий refresh token общей пары · S · M10
- 🟡 [**BUG-046**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3592) [P2] Первое подключение к своему серверу: отпечаток из mDNS не защищает от посредника, пароль уходит по `http://` без предупреждения · M · M10 · на устройствах ✅ 0/35
- 🟡 [**BUG-047**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3596) [P1] CI: ключ подписи релизов приложения не в защищённом окружении, без ключа релиз выходит неподписанным · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-048**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3600) [P1] NAS-ОС: `alpha-admin` считает CGNAT 100.64/10 домашней сетью · S · M8 · нет строк в каталоге проверок
- 🟡 [**BUG-060**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3604) [P1] SMB: SIGSEGV в `smb2_destroy_context` после отказанного входа, когда параллельно работают другие соединения · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-061**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3609) [P2] Linux/Windows: ссылка `kinolune://twitch/live/&lt;login&gt;` при холодном старте открывает «Открыть на Twitch · Воспроизведение появится в следующих версиях» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-062**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3615) [P2] Android e2e: интеграционные тесты Media3 зависают на свежей установке · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-063**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3620) [P2] ТВ: форма источника без начального фокуса, слабая подсветка фокуса в листе «Добавить источник» · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-064**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3625) [P2] Поиск в настройках не находит «Плеер» (Media3) и «Звук» (passthrough) · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-065**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3630) [P1] Linux: клипы Twitch не воспроизводятся — «This video is either unavailable or not supported in this browser (Error #4000)» · M · M1 · на устройствах ✅ 0/15
- 🟡 [**BUG-066**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3637) [P1] Linux: чат рядом с эфиром Twitch теряет фокус ввода — фокус всё время уходит в плеер · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-068**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3643) [P1] Linux, NVIDIA: интерфейс только в нижней левой четверти окна; открытие клипа Twitch роняет приложение · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-069**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3649) Twitch: нативный плеер эфира «гоняется» за прямым эфиром — то ускоряет, то замедляет · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-070**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3655) [P1] Linux: значок «Нет сети» на главной при работающей сети без NetworkManager · S · M1 · на устройствах ✅ 0/1
- 🟡 [**BUG-071**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3660) [P2] Музыка: мини-плеер внизу нельзя закрыть — он висит всегда · S · M6 · на устройствах ✅ 0/7
- ⚪ [**BUG-072**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3664) [P1] Синхронизация: приложение не подсказывает объединить устройства — без этого её не найти · M · M4
- 🟡 [**BUG-073**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3671) [P2] Apple: `just apple tv-core` из корня репозитория не находит скрипт сборки ядра · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-074**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3675) [P2] tvOS: сборка под generic-симулятор падает при линковке x86_64 · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-075**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3679) [P1] Аниме: сиквелы `Название 2 - S01Exx` в одной папке «сливаются» в сезон 1 как версии серий («Некий научный Рейлган») · M · M2 · на устройствах ✅ 0/7
- 🟡 [**BUG-076**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3684) [P0] Повреждённая БД ядра не замечается и не лечится — скан не работает, удалённое не уходит из медиатеки · M · M2 · на устройствах ✅ 0/7
- 🟡 [**BUG-077**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3691) [P2] В сборках Windows и macOS нет встроенной базы аниме · S · M2 · нет строк в каталоге проверок
- 🟡 [**BUG-078**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3695) [P0] Приложение молча открывает пустую медиатеку, если ядро не открыло свою БД — «источник пропал» · S · M2 · на устройствах ✅ 0/14
- 🟡 [**BUG-079**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3700) [P1] Аниме: вторая часть («Часть 2», папка `season 2`) при одном сезоне на TMDB остаётся «Сезоном 2» без данных («Врата») · M · M2 · нет строк в каталоге проверок
- 🟡 [**BUG-080**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3705) [P1] Сервер: при выборе папок нельзя выйти за корень — не дотянуться до `/home/…` · S · M4 · нет строк в каталоге проверок
- 🟡 [**BUG-081**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3709) [P1] AirPlay не играет MKV — нужно перекодирование вместо «Всё равно попробовать» · M · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-082**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3714) [P1] Детский профиль: вход без PIN, выход только по PIN; возрастной рейтинг — автоматически · M · M4 · нет строк в каталоге проверок
- 🟡 [**BUG-083**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3719) [P2] Главная: квадратная картинка в большой заставке не вписывается в дизайн · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-084**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3723) [P1] Аниме: нельзя пропустить опенинг (первые ~1:30) и эндинг · M · M4 · на устройствах ✅ 0/7
- 🟡 [**BUG-085**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3728) [P2] Плеер: курсор мыши не пропадает при просмотре · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-086**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3732) [P1] Распознавание: русские аниме-спешлы, OVA и фильмы франшизы уходят «На проверку» без кандидатов · M · M3 · на устройствах ✅ 0/7
- 🟡 [**BUG-087**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3737) [P2] Аниме-фильмы распознаются как обычные фильмы без аниме-id · M · M3 · нет строк в каталоге проверок
- 🟡 [**BUG-088**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3744) [P1] Apple: анализ файлов (длительность, кодеки, дорожки) не работает — FFmpeg не находится · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-089**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3748) [P2] macOS: clippy и тесты рабочего пространства core падают · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-090**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3754) [P2] tvOS: хранилище TV-006 живёт в своей базе, а не в библиотеке ядра · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-092**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3759) [P3] iOS: иконка 1024 px с альфа-каналом — App Store отклонит загрузку · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-094**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3763) [P1] iOS: нет libmpv — воспроизведение открывает красный экран ошибки · M · M5 · на устройствах ✅ 0/7
- 🟡 [**BUG-095**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3769) [P2] iPhone: на странице фильма заголовок наезжает на кнопку «Назад» · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-096**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3774) [P2] iOS: папка Kinolune в «Файлах» не используется медиатекой · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-097**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3780) [P2] iOS: ссылка `kinolune://` при холодном старте теряется · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-098**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3786) [P3] CI: флак `pa-catalog` `parent_guard::the_token_expires_and_ends_on_request` · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-099**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3792) [P2] tvOS: после возврата из эпизода сериал снова на сезоне 1, фокус — на Play · S · M5 · на устройствах ✅ 0/1
- 🟡 [**BUG-100**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3798) [P3] tvOS: Главная и сетки не обновляются, пока приложение открыто · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-101**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3804) [P3] tvOS: на Главной в hero видна служебная строка «Core 0.1.0 · store» · S · M5 · на устройствах ✅ 0/1
- 🟡 [**BUG-106**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3810) [P3] iOS: карточка «Личное» показывает «0 видео», пока библиотеку не открыть · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-107**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3816) [P3] iOS: папка `Inbox` в `Documents` сканируется в основную медиатеку · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-108**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3821) [P1] Twitch: вход бесконечно «ждёт другое устройство», а раздел пишет «Нет связи с Twitch»; чат требует второго входа · M · M10 · на устройствах ✅ 0/20
- 🟡 [**BUG-109**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3826) [P1] Apple: части склеенного фильма (`edl://`) не открываются через `pa-core://`, ночной CI красный · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-110**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3831) [P0] CI: `cargo deny check advisories` красный на main (RUSTSEC-2026-0662 в `p521`, через `russh`) · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-111**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3836) [P1] Сборка релиза для Windows падает: в образе `windows-2025` нет `unzip` · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-112**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3841) [P1] Аниме: «Пропустить» на эндинге (переход к следующей серии) оставляет текущую серию недосмотренной · S · M2 · нет строк в каталоге проверок
- 🟡 [**BUG-113**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3846) [P1] Аниме, которые ещё выходят: у части тайтлов пропала строка, когда выйдет следующая серия · S · M2 · нет строк в каталоге проверок
- 🟡 [**BUG-114**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3852) [P2] Плашка «Новое в медиатеке» всплывает раньше, чем загрузились постер и данные · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-115**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3857) [P1] Windows: после просмотра на другом устройстве сериал «висит» — нет списка серий, серия не играет, отметка не ставится; помогает только снять процесс · M · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-116**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3864) [P2] rustls 0.23.49: `ring::default_provider` устарел — выбрать криптопровайдер и обновить rustls и ureq · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-117**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3869) [P1] Сервер: разбор индекса Matroska (Cues) падал на испорченном файле — переполнение смещения · S · M4 · нет строк в каталоге проверок
- 🟡 [**BUG-118**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3873) [P0] Windows: база ядра не открывается после обновления — копия перед миграцией падает с «Отказано в доступе» · S · M2 · нет строк в каталоге проверок
- 🟡 [**BUG-119**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3877) [P2] Windows: изменение одного файла пересканирует весь источник · S · M2 · нет строк в каталоге проверок
- 🟡 [**BUG-120**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3881) [P1] Apple TV, Главная: «Вверх» с первого ряда не возвращает к вкладкам · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-121**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3886) [P2] Сетка «Фильмы»/«Сериалы»: исключение при запуске, сохранённая сортировка не применяется до первого изменения · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-122**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3891) [P1] Телефон с вырезом: нижняя панель вдвое выше нужного, выбранный значок чёрный, шов под строкой состояния · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-123**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3896) [P2] iOS: белый экран запуска перед тёмным приложением · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-124**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3901) [P1] iPad: подписи боковой рейки не читаются поверх светлого кадра, затемнение обрывается у рейки · M · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-125**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3907) [P3] Демо-медиатека: «Stream has already been listened to» после прокрутки «Музыки» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-126**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3912) [P1] Windows: медиа с SMB-источника не удаляется из приложения · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-127**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3917) [P1] iOS не собирается: вместе с ureq 3.6 в ядро попал aws-lc · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-128**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3921) [P1] Вход Twitch не передаётся между устройствами через облако · S · M13 · нет строк в каталоге проверок
- 🟡 [**BUG-129**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3926) [P1] Страница медиа: трейлер на macOS роняет окно, «Удалить» пропадает молча, ряд кнопок сдвигается · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-130**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3931) [P1] Страница сериала предлагает первую серию вместо текущей · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-132**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3935) [P1] Apple TV: на русском и украинском интерфейс почти весь английский · M · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-133**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3939) [P2] Apple TV: мелочи Главной и страницы сериала на реальной медиатеке · M · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-134**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3944) [P1] iPhone и iPad: системное «Уменьшение движения» не действует · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-135**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3949) [P2] Удаление: файл уже удалён с другого устройства — запись не убрать из медиатеки · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-136**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3954) [P2] Источник становится «только чтение», если право записи проверяют два устройства сразу · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-137**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3959) [P2] Windows и macOS: widget-тесты приложения зависают навсегда · S · M1 · нет строк в каталоге проверок
- 🟡 [**BUG-138**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3964) [P1] Windows и macOS: онлайн-трейлер в карточке фильма уезжает за правый край · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-139**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3969) [P2] Windows: трейлер на весь экран не запускается сам · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-140**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3974) [P2] Компьютер: Esc не закрывает трейлер на весь экран · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-141**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3979) [P3] Windows: цветная линия в один пиксель под большим кадром на Главной и в карточке · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-142**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3984) [P3] Компьютер: Ctrl+4…7 (⌘4…7) не совпадают с порядком боковой панели · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-143**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3989) [P2] Windows: «Загрузить из файла…» в субтитрах открывает не папку фильма · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-144**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3994) [P2] Windows: «Музыка → Папки» показывает каждый файл отдельной папкой · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-145**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L3999) [P2] Windows: медиаклавиши «следующий» и «предыдущий» не действуют · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-146**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4004) [P1] Windows: экраны с ползунком не существуют для экранного диктора · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-147**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4009) [P3] Переключатель из частей: выбранная часть бирюзовая, не из палитры · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-148**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4014) [P2] Мини-плеер закрывает нижние пункты листа · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-149**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4019) [P3] Две кнопки-значка без подписи для экранного диктора · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-150**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4024) [P3] Плеер: клавиша I открывает «Информацию», но не закрывает · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-151**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4029) [P3] Плеер: главные кнопки сиреневые, не из палитры · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-152**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4034) [P3] Дополнительные материалы: на карточке нет длительности · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-155**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4039) [P0] Синхронизация: новое устройство не получает того, что было до него · M · M4 · нет строк в каталоге проверок
- 🟡 [**BUG-156**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4046) [P0] iPhone и iPad: источники SMB не открываются, в приложении нет libsmb2 · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-157**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4051) [P2] Устройства и вход: списки прыгают, код входа не успеть прочитать, подсказка под вкладками · M · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-158**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4062) [P1] Twitch: догонялка опустошает буфер, эфир подёргивается · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-159**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4067) [P2] Сборка без видеодвижка: вместо сообщения красный экран «No MaterialLocalizations found» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-160**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4071) [P2] AniDB: пакеты ровно через 4 секунды могут прийти чаще и выглядеть как флуд · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-161**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4075) [P1] Windows: сборка падает на новом компиляторе MSVC 14.52 (STL1011) · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-162**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4079) [P1] Apple TV: приложение иногда не собирается в CI на Xcode 16.4 · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-163**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4083) [P2] Ночная проверка Apple: сборке ядра не хватает часа · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-164**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4087) [P2] Apple TV: UI-тесты ссылок Top Shelf и блокировки настроек падают в CI · S · M5 · нет строк в каталоге проверок
- 🟡 [**BUG-170**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4091) [P2] Компьютер: буквы, набранные на другом разделе или в окне, уходят в поиск скрытых «Фильмов» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-171**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4096) [P2] Linux: кнопки-значки только с подсказкой безымянны для Orca · M · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-172**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4101) [P1] Linux: первое же видео роняет приложение, если в системе есть `libmpv.so` (Arch с mpv, Debian и Ubuntu с libmpv-dev) · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-173**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4106) [P2] Сериал: после «Отметить все предыдущие» кнопка «Смотреть» предлагает уже просмотренную серию · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-174**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4111) [P3] Планшет 600–700 dp в портрете: вкладки сверху не помещаются, «Поиск» не виден · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-175**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4116) [P1] Источник, который один раз не ответил, до перезапуска считается «только для чтения» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-176**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4121) [P1] Отменённое копирование и отменённая загрузка оставляют на источнике невидимый `.part` · M · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-177**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4126) [P2] Карточка «Новое в медиатеке» ложится на открытое окно · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-178**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4131) [P2] Сообщения с кнопкой внизу экрана не исчезают · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-179**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4136) [P3] Окно выбора папки SMB показывает служебные `.kinolune` и `.kinolune-trash` · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-180**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4141) [P3] Windows: «Обзор файлов» демо-медиатеки пуст · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-181**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4146) [P2] Кнопка «Загрузить» сиреневая, в мастере SMB сиреневая подложка · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-182**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4151) [P3] «Загружается 1 файл» закрывает прогресс этой же загрузки · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-183**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4156) [P3] Windows: системное окно выбора файлов называется «Select File» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-184**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4161) [P3] Один файл весит 743 МБ на странице фильма и 708 МБ в «Загрузках» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-185**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4166) [P1] Скачанные серии в «Загрузках» и в уведомлении без названия · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-186**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4171) [P2] «Куда загружать файлы?» предлагает источник, который не добавляется в медиатеку · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-187**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4176) [P3] Редактор профиля: выбранный цвет и картинка не названы экранному диктору · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-188**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4181) [P2] «Основному профилю» нельзя задать PIN, пока не придумаешь имя · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-189**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4186) [P1] Детский профиль видит в «Загрузках» скрытые фильмы, может удалить их копии и сменить папку · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-190**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4191) [P2] Windows и macOS: экранный диктор не говорит, включён ли переключатель в настройках · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-191**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4196) [P2] Распознавание: «D.O.A. (1950)» становится «D.O. A.» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-192**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4201) [P2] Скачанный альбом или сезон показывает карточку на каждый трек и серию · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-193**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4206) [P2] Плеер и мини-плеер набраны системным шрифтом, а не Inter · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-194**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4211) [P3] Windows: в настройках плейлист показан как `m3u+file:///C:/…` · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-195**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4216) [P1] Автоочистка загрузок останавливается, если один скачанный фильм скрыт от профиля или пропал из медиатеки · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-196**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4221) [P3] Обрыв связи во время загрузки в WebDAV и Nextcloud показан как «Что-то пошло не так» · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-197**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4226) [P1] Свой сервер Kinolune: сразу после входа источник «Нет доступа», сеанс отозван · M · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-198**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4231) [P2] Фильм со своего сервера показан в поиске дважды, если у него нет TMDB · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-199**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4236) [P2] Карточка «Новое в медиатеке» показывает названия видео, уже убранных в «Личное» под пароль · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-200**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4241) [P2] После «Режима ТВ» экранный диктор видит старый экран до перезапуска · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-201**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4246) [P3] «Личное»: после неверного пароля следующий не набирается, пока не щёлкнешь в поле · S · M10 · нет строк в каталоге проверок
- 🟡 [**BUG-202**](https://github.com/DenisHumen/kinolune/blob/b52a2197b3aec7c346bfdb699c95e73bb0e3b26e/docs/ROADMAP.md#L4251) [P3] Linux со старым системным libmpv: «Invalid parameter for deinterlace flag: auto» уходит в ошибки воспроизведения · S · M10 · нет строк в каталоге проверок

</details>

---

**Статусы.** ⚪ не начато — `[ ]` и нет открытого PR; 🔵 в работе — `[ ]` и открыт PR с `[ID]` в заголовке или ветка `тип/ID-…`; 🟡 сделано, не проверено — `[x]`, но проверки задачи в `docs/qa/test-catalog.md` не все ✅ (или у задачи приложения нет строк в каталоге); ✅ готово — `[x]` и проверки на устройствах ✅ (или проверять на устройстве нечего: решения, репозиторий, CI, документы).

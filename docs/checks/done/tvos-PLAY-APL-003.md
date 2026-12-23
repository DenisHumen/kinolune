<!-- SPDX-License-Identifier: MPL-2.0 -->
# PLAY-APL-003 — фильм с SMB в трёх движках

- Система: симулятор Apple TV 4K, tvOS 27.2
- Сборка: main 2026-12-23
- Задача: PLAY-APL-003

## Шаги
Нужны ядро и `tools/libsmb2/build.sh tvos-sim-arm64` (см. `clients/apple/AGENTS.md`), любой сервер SMB на этом Mac и два фильма от двух минут: `Amber Harbour (2021).mkv` (H.264, AAC) и `Cobalt Garden (2022).mp4` (HEVC, HDR10).

- [x] 1. `TEST_RUNNER_TV_LIVE_SMB=<адрес>/<папка>`, `_USER`, `_PASSWORD`; `SetupLiveUITests/testASourceOfARealServer`: неверный пароль — ошибка, верный — сканирование.
- [x] 2. `PlayLiveUITests`: MKV в libmpv, MKV в своём движке, MP4 с HDR10 в AVPlayer. Фильм идёт, после перемотки продолжается.

## Результат
2026-12-23: все проходят. Какой движок играл, видно в журнале системы: `AVPlayer init` и `AVSampleBufferRenderSynchronizer init` — по одному разу, в своих тестах. На устройстве не проверялось.

<!-- SPDX-License-Identifier: MPL-2.0 -->

# PLAY-AND-007 — запасной движок libmpv (живая проверка 2026-12-04)

Эмулятор Android 14 (AOSP x86_64, swiftshader) на сервере сборки, debug-сборка `main`, «Плеер: Media3 (бета)».
Сэмплы QA-002 `v-mpeg4asp-avi` и `v-wmv` раздаёт Samba-контейнер `pa-test-*` (адрес эмулятора `10.0.2.2`).

`integration_test/media3_fallback_test.dart` (PLY-700) — зелёный трижды:

| Файл | Ответ ядра | Стандартный плеер открылся | Место после закрытия |
|---|---|---|---|
| `mpeg4-asp-mp3.avi` | `avi mpeg4 -> mpv` | 0,97–1,46 с | 2,9–3,0 с из 3,04 с |
| `wmv2-wmav2.wmv` | `asf wmv2 -> mpv` | 0,67–0,71 с | 3,0 с из 3,04 с |

Снимок `01-avi-standard-player.png`: стандартный плеер с `mpeg4-asp-mp3` (поверх — системный запрос уведомлений
чистой установки, см. BUG-062). В `main` тест падал на `pumpAndSettle` после закрытия плеера — исправлено в этом PR.

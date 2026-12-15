<!-- SPDX-License-Identifier: MPL-2.0 -->

# PLAY-DSK-001 (Linux) — зонд `KINOLUNE_EMBED_PROBE` под GNOME/KDE-композиторами, 2026-12-04

Release-сборка приложения (full, `main` 490d8b6), `KINOLUNE_EMBED_PROBE=20 KINOLUNE_EMBED_PROBE_EXIT=1`,
файл 1920×1080, 30 fps, H.264 (синтетический `testsrc2`, 40 с). Контейнер Ubuntu 24.04: настоящие композиторы
GNOME — **mutter 46.2** (`--headless --virtual-monitor 1920x1080`) и KDE — **KWin 5.27.11**
(`kwin_wayland --virtual`), для сравнения sway 1.9 (headless) и Xvfb (X11). Рендер — программный (llvmpipe),
libmpv системный 0.37 (не наш), hwdec нет, `--cpus 6`. Сервер был нагружен (load average 52–67 на 32 потока),
поэтому CPU и время кадра — грубые оценки, сравнивать только между собой.

| Композитор | Сессия | Кадров mpv (из 30) | Потерь | CPU, % ядра | Flutter: кадров/с, raster ср./макс, мс | Janky | RSS, МБ |
|---|---|---|---|---|---|---|---|
| sway 1.9 | Wayland | 30,0 | 0 | 113 | 14,8 · 12,8 / 140 | 51 | 732 |
| mutter 46.2 (GNOME) | Wayland | 30,0 | 0 | 68 | 12,4 · 7,8 / 95 | 3 | 673 |
| KWin 5.27 (KDE) | Wayland | 30,0 | 0 | 82 | 14,0 · 25,4 / 124 | 150 | 664 |
| Xvfb | X11 | 30,0 | 41 | 142 | 16,1 · 23,6 / 134 | 164 | 757 |

Сырые строки `SPIKE_RESULT` (с полем `compositor`) — `spike-results.txt`; `tools/desktop-player-spike/tools/summarize.py`
сводит их. Texture-путь media_kit работает под mutter и KWin так же, как под sway: 30 кадров/с без потерь,
A/V-рассинхрон < 0,02 мс.

Не проверено: настоящая сессия GNOME/KDE с GPU (здесь headless и llvmpipe), Windows и macOS — PLAY-DSK-009.

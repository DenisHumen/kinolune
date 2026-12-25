# ADR-0009: Встраивание libmpv во Flutter-десктоп — текстура для окна, нативная поверхность для полноэкранного HDR

- **Статус:** Предложен
- **Дата:** 2026-11-13
- **Решают:** владелец проекта
- **Связано:** `PLAY-DSK-001` (спайк), `PLAY-DSK-002`…`PLAY-DSK-005`, `PLAY-002`, `PLAY-003`, ADR-0003, `docs/research/02` §2.2, §2.3, §2.8; спайк — [`tools/desktop-player-spike/`](../../tools/desktop-player-spike/), замеры — [`results/2026-11-13-linux-intel-uhd630.md`](../../tools/desktop-player-spike/results/2026-11-13-linux-intel-uhd630.md); зонд в приложении — `clients/flutter/packages/pa_player/lib/src/engine/embed_probe.dart`

## Контекст и проблема

На Windows, Linux и macOS движок — libmpv (ADR-0003). Вопрос — как показать его кадры внутри Flutter-приложения:

- **Texture:** libmpv render API рисует в GL-текстуру, Flutter композитит её как обычный виджет.
- **Нативная поверхность:** mpv сам владеет окном/поверхностью (`vo=gpu-next`, libplacebo) — HWND, X11-окно,
  Wayland-поверхность, `NSView`.

От выбора зависят HDR (ADR-0003 запрещает HDR через `Texture`), OSD поверх видео, фокус клавиатуры и сложность кода.
Спайк собран и прогнан на Linux; Windows и macOS разобраны по документации и опыту других проектов, но не запускались.

## Факторы решения

- HDR10/HLG/DV на HDR-мониторах: нужен вывод 10 бит и HDR-сигнализация (`vo=gpu-next`, ADR-0003).
- Единый Flutter-OSD поверх видео (контролы, субтитры-меню, статистика) без отдельной реализации на каждой ОС.
- Фокус и горячие клавиши (`PLAY-DSK-005`) должны оставаться у Flutter.
- CPU/GPU на слабом железе (iGPU уровня Intel UHD 630) — 4K24 без пропусков.
- Объём и хрупкость нативного кода на трёх ОС и двух оконных системах Linux.

## Рассмотренные варианты

1. **Только Texture** (render API → `FlTextureGL` / DXGI shared handle / `CVPixelBuffer`) — как media_kit.
2. **Только нативная поверхность** (`--wid`/своё окно mpv, `vo=gpu-next`).
3. **Гибрид:** Texture по умолчанию (оконный режим, SDR, превью), нативная поверхность — для полноэкранного
   воспроизведения HDR-контента на HDR-дисплее.

## Что показал спайк (Linux)

Окружение: Flutter 3.50.0 (Impeller, GLES), libmpv 0.41.0, Intel UHD 630 + VAAPI, headless sway (Wayland + XWayland) и Xvfb.
Полная таблица — в [`results/`](../../tools/desktop-player-spike/results/2026-11-13-linux-intel-uhd630.md).

| | Texture, Wayland | Texture, X11 (XWayland) | Native, X11 (`--wid`) | Native, Wayland |
|---|---|---|---|---|
| 1080p30 H.264: показано кадров/с | 30.0 | 30.0 | все (0 пропусков) | все (0 пропусков) |
| 1080p30: CPU процесса, % ядра | 12.5 | 10.2 | 3.0 | 47.5 ¹ |
| 2160p24 HEVC10 HDR10: показано кадров/с | 23.7 ² | 23.7 | все (0 пропусков) | 2 пропуска |
| 2160p24: CPU, % ядра | 11.0 | 9.3 | 2.9 | 52.0 ¹ |
| Рендер кадра mpv в FBO, мс (сред./макс.) | 10 / 95 (1080p), 34 / 181 (4K) | 12 / 92, 34 / 217 | — | — |
| Видео видно в окне приложения | да | да | да | **нет**, отдельное окно mpv |
| Flutter-OSD поверх видео | **да** | **да** | **нет** | **нет** |
| HDR-выход | нет (8-бит SDR, тон-маппинг) | нет | возможен (gpu-next, но X11 без HDR) | возможен (gpu-next + color-management), не проверено |

¹ Скорее всего артефакт headless-композитора без DRM-устройства (Vulkan WSI копирует через CPU); на реальном GNOME/KDE не проверено.
² Нестабильно на общей машине: в другом прогоне 13.6 кадра/с. Причина — FBO размером 4K (см. ниже), не сам подход.

Выводы по Linux:

1. **Texture работает на Wayland и X11, OSD «бесплатный», CPU ~10 % ядра**, hwdec VAAPI zero-copy (`hwdec-current=vaapi`)
   при передаче `wl_display`/`Display*` в render API. Цена — копия кадра в FBO (≈10 мс на 1080p и ≈34 мс на 4K на UHD 630
   с `glFinish`) и только SDR.
2. **Native на X11 — самый дешёвый путь (≈3 % ядра)**, но Flutter не может рисовать поверх: OSD пропадает.
   Под XWayland он работает только с обычным Xlib-окном; дочернее окно через GDK перерисовывается GTK.
3. **На Wayland встроить mpv-окно в окно Flutter нельзя**: в libmpv нет `--wid` для Wayland, mpv открывает своё
   `xdg_toplevel`. Позиция, стек и фокус такого окна под контролем композитора, а не приложения.
4. Нужные приёмы (все в коде спайка): EGL-контекст, разделяемый с контекстом Flutter, создаётся в первом `populate()`
   (Flutter 3.50 использует свои EGL-контексты, `GdkGLContext` не подходит); mpv рендерит на своём потоке
   (на X11 GTK держит GLX-контекст на главном потоке, и `eglMakeCurrent` там падает с `EGL_BAD_ACCESS`);
   `MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME=0`; для `--wid` под XWayland — явный `gpu-context=x11vk,x11egl`.

## Замеры в самом приложении (зонд, 2026-12-03)

Спайк мерил свой код встраивания и только на Linux. С тех пор Texture-путь уже работает в приложении на трёх ОС через
media_kit (ADR-0012; сборки macOS — `PKG-019`, Windows — `PKG-020`): на Windows media_kit отдаёт кадр через ANGLE и
DXGI shared handle, на macOS — через `CVPixelBuffer`, то есть ровно так, как описано ниже для Texture. Где у macOS нет
аппаратного OpenGL, приложение включает программный вывод (`PKG-021`, `macos_gl.dart`). Работоспособность Texture на
Windows и macOS этим подтверждена, замеров нет.

Чтобы замеры для Windows, macOS и реального GNOME/KDE (`PLAY-DSK-009`) снимались с релизной сборки, а не с отдельного
прототипа, в `pa_player` есть зонд `lib/src/engine/embed_probe.dart`. Он выключен, пока его не попросит окружение, и
в воспроизведение не вмешивается — только читает свойства mpv, тайминги кадров Flutter и CPU процесса:

```bash
KINOLUNE_EMBED_PROBE=15 KINOLUNE_EMBED_PROBE_EXIT=1 kinolune /path/clip.mkv          # Linux (сессия по WAYLAND_DISPLAY/GDK_BACKEND)
GDK_BACKEND=x11 KINOLUNE_EMBED_PROBE=15 KINOLUNE_EMBED_PROBE_EXIT=1 kinolune clip.mkv  # XWayland
$env:KINOLUNE_EMBED_PROBE=15; $env:KINOLUNE_EMBED_PROBE_EXIT=1; .\Kinolune.exe clip.mkv   # Windows (PowerShell)
KINOLUNE_EMBED_PROBE=15 KINOLUNE_EMBED_PROBE_EXIT=1 Kinolune.app/Contents/MacOS/Kinolune clip.mkv  # macOS
```

Через 15 с (первые 3 с — прогрев) приложение печатает одну строку `SPIKE_RESULT {json}` с теми же ключами, что и
спайк (`estimated-vf-fps`, `drops_in_window`, `cpu_percent_one_core`, `hwdec-current`, `current-vo`, `max_rss_kb`…), плюс
стоимость кадра Flutter (`flutter_fps`, `flutter_raster_ms_avg/max`, `flutter_janky_frames`) и `session`
(`wayland`/`x11`/`windows`/`macos`). CPU читается из `/proc/self/stat` (Linux), `ps -o cputime=` (macOS) и
`Get-Process` (Windows). `KINOLUNE_EMBED_PROBE_WARMUP=<секунды>` отодвигает начало окна, чтобы успеть перейти в полный экран. Строки складываются в `tools/desktop-player-spike/results/*.jsonl`, таблица —
`tools/desktop-player-spike/tools/summarize.py`. Свой вывод mpv (`PLAY-DSK-003`) зонд отмечает как `"mode": "native"`.

### Windows 11 (2026-12-22)

RTX 5060 Ti, Ryzen 5 7600, монитор 3440×1440 с HDR; полная таблица и оговорки —
[`results/2026-12-22-windows-rtx5060ti.md`](../../tools/desktop-player-spike/results/2026-12-22-windows-rtx5060ti.md). Пропусков кадров нет ни в одном случае.

| Весь экран | Текстура: CPU, % ядра / GPU 3D, % | Своё окно под прозрачным окном приложения: CPU / GPU 3D |
|---|---|---|
| H.264 1080p30 SDR | 14–15 / 2,4 | — (путь только для HDR и Dolby Vision 5) |
| HEVC10 2160p24 HDR10 | 30–41 / 6,5 | 5–9 / 1,9 |
| HEVC10 2160p60 HDR10 | 53–54 / 16–17 | 16 / 5–6 |

- **Flutter-OSD поверх нативной поверхности на Windows работает**: окно видео лежит под окном приложения, а не внутри него
  как дочерний HWND (дочернее окно OSD закрыло бы).
- Цена текстуры в 4K — две лишние работы: декодер копирует кадр через оперативную память (`d3d11va-copy`, наша libmpv
  собрана без взаимодействия с ANGLE), и текстура всегда размером с видео, а не с виджет, вопреки требованию ниже. Задача `PLAY-DSK-010`.

**После `PLAY-DSK-010`** (тот же компьютер, окно 1280×720, по два прогона): кадр идёт из декодера в ANGLE по видеопамяти
(`d3d11va`), текстура — 1211×681, как картинка на экране.

| Окно | До: CPU, % ядра / GPU 3D, % / RSS, МБ | После |
|---|---|---|
| H.264 1080p30 SDR | 11–18 / 2,0 / 412–420 | 12–15 / 0,8 / 381 |
| HEVC10 2160p24 HDR10 | 16–23 / 6,2–6,4 / 714 | 4–18 / 0,9 / 511–514 |
| HEVC10 2160p60 HDR10 | 58–68 / 15,4–15,8 / 741–745 | 25–27 / 2,4–2,7 / 510 |

На весь экран (2560×1440) 22 декабря был один прогон 2160p60: 42 % ядра и 4,1 % GPU вместо 53–54 и 16–17.
24 декабря — три клипа по два прогона в полном приложении на занятом компьютере (66–94 % процессора заняты другим),
поэтому CPU с таблицей выше не сравнивать: 1080p30 — 49–50 % ядра, 2160p24 — 38–41 %, 2160p60 — 58–65 %. Пропущенных и
поздних кадров нет, кадр Flutter — 0,45–0,56 мс ([проверка](../checks/windows/PLAY-DSK-010.md)). Загрузка GPU не сравнивалась,
а клипы HEVC10 в той проверке не имели пометки HDR. Разброс CPU между прогонами большой, GPU и память повторяются.

### macOS (2026-12-22)

MacBook Air M1, встроенный экран, окно 800 точек; таблица и оговорки —
[`results/2026-12-22-macos-m1.md`](../../tools/desktop-player-spike/results/2026-12-22-macos-m1.md).

| CPU, % ядра | Текстура | `NSView`, libmpv | `NSView`, свой движок (ADR-0254) |
|---|---|---|---|
| H.264 1080p30 SDR | 26–36 | 21–23 | 4–5 |
| HEVC10 2160p24 HDR10 | 40–42 | 15–21 | 5 |
| HEVC10 2160p60 HDR10 | 79–85 | 35–38 | 7 |

- **Flutter-OSD поверх `NSView` на macOS работает** — подтверждено снимками окна с обоими движками. Второй OSD на стороне mpv
  здесь не нужен.
- Текстура дорога по той же причине, что на Windows: кадр копируется через оперативную память (`videotoolbox-copy`).
- Плагин `pa_player_apple` (ADR-0180) уже устроен так; перевод приложения на него — `PLAY-APL-014`.
- 2026-12-23 (`PLAY-DSK-011`): libmpv собрана с `videotoolbox-gl`, кадр идёт из декодера прямо в OpenGL. Тот же путь рисования без
  окна: 2160p24 — 9 % ядра вместо 35 %, 2160p60 — 19 % вместо 59 %, картинка та же
  ([замеры](../../tools/desktop-player-spike/results/2026-12-23-macos-m1-zero-copy.md)).

## Решение

Выбран вариант **3 — гибрид**, с Texture как основным путём.

**Texture (по умолчанию, все ОС).** Встраиваемый плеер, оконный режим, мини-плеер, превью, SDR-контент
и HDR-контент на SDR-мониторе (тон-маппинг mpv). Flutter-OSD поверх, фокус всегда у Flutter.

- Linux: render API (OpenGL) → FBO на отдельном render-потоке, EGL-контекст shared с контекстом Flutter → `FlTextureGL`.
- Windows (не проверено): Flutter рисует через ANGLE (D3D11). mpv рендерит в ANGLE-контексте (OpenGL ES) в pbuffer поверх
  D3D11-текстуры с shared handle (`EGL_ANGLE_d3d_share_handle_client_buffer`), Flutter получает её через
  `FlutterDesktopGpuSurfaceDescriptor` (`kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle`). Так делает media_kit.
- macOS (так играет приложение, замеры выше): render API в OpenGL-контекст (CGL, устаревший, но рабочий), цель — IOSurface-текстура,
  Flutter получает `CVPixelBuffer` через `FlutterTexture.copyPixelBuffer`.

**Нативная поверхность (полный экран + HDR-контент + HDR-дисплей; `PLAY-DSK-003`).** Плагин создаёт и сам
управляет окном плеера с `vo=gpu-next`; OSD в этом режиме рисует mpv (OSD/libass через `osd-overlay` и свойства,
состояние приходит из Flutter), а не Flutter.

- Windows (не проверено): дочерний HWND (`--wid`), `gpu-api=d3d11`, `target-colorspace-hint=yes`, Windows HDR.
- Linux Wayland (не проверено на реальном композиторе): своё окно mpv на весь экран (полноэкранный режим),
  HDR через Wayland color-management (KDE Plasma 6, GNOME 48+). Встраивание в окно Flutter — отложено (см. открытые вопросы).
- Linux X11: обычное Xlib-дочернее окно (не через GDK), `gpu-context=x11vk,x11egl`. HDR на X11 нет — режим полезен
  только ради экономии CPU.
- macOS (проверено 2026-12-22): `NSView` с `CAMetalLayer` под прозрачным `FlutterView` в том же окне — здесь, в отличие от
  Linux/Windows, слои композитит Core Animation, поэтому Flutter-OSD остаётся поверх. EDR — `PLAY-DSK-003`.

**Требования к реализации Texture-пути (`PLAY-DSK-002`):** FBO размером с виджет в физических пикселях, а не с видео
(4K-FBO стоит ~34 мс/кадр на iGPU); кольцо из 2–3 текстур с fence (`EGL_KHR_fence_sync`/`GL_ARB_sync`) вместо `glFinish`;
render-поток на плеер; явные `vo`-параметры тон-маппинга (у `gpu` и `gpu-next` по умолчанию разные цвета).

Не входит: собственный HDR-композитинг поверх Flutter, HDR внутри Flutter (`Texture` остаётся SDR), DV-профиль 7 на десктопе.

### Последствия

- Хорошо: один OSD на Flutter для 90 % сценариев на всех ОС; HDR и минимальная нагрузка остаются доступны в полноэкранном режиме;
  Texture-путь проверен на Wayland и X11.
- Плохо: две реализации вывода и два OSD (Flutter и mpv); переключение между ними при входе/выходе из полного экрана
  (пересоздание VO, короткая пауза). Texture стоит ~10 % ядра CPU и лишнюю копию кадра на GPU.
- Требует работы: `PLAY-DSK-002` (Texture-путь по требованиям выше), `PLAY-DSK-003` (нативный HDR-режим и mpv-OSD),
  `PLAY-DSK-005` (полный экран и фокус), проверка на Windows и macOS, замеры на реальном GNOME/KDE и HDR-мониторе (`QA-011`).

## Плюсы и минусы вариантов

### Только Texture

- Плюс: одна реализация, Flutter-OSD и фокус без вопросов на всех ОС; проверено на Linux (Wayland и X11).
- Минус: только 8-бит SDR — нарушает ADR-0003 для HDR; копия кадра (~10 мс 1080p на iGPU); render API mpv — только OpenGL,
  на Windows нужен мост ANGLE↔D3D11, на macOS — устаревший OpenGL.

### Только нативная поверхность

- Плюс: HDR, минимальный CPU (3 % против 10 % на X11), mpv делает всё сам.
- Минус: Flutter не может рисовать поверх (Linux, Windows) — нужен второй OSD; на Wayland нет встраивания вовсе
  (только своё окно); фокус и стек окон — забота плагина на каждой ОС.

### Гибрид

- Плюс: берёт сильные стороны обоих; нативный путь нужен только в одном сценарии (полный экран + HDR).
- Минус: больше кода и тестов; два OSD.

## Открытые вопросы

- Wayland-встраивание: `wl_subsurface` под прозрачной поверхностью Flutter с render API в свой EGL-surface дал бы OSD и
  позиционирование, но без `gpu-next` и HDR-сигнализации mpv. Проверить при `PLAY-DSK-003`, следить за поддержкой
  встраивания на Wayland в upstream mpv.
- Нагрузка native-Wayland (47–52 % CPU в headless) — перемерить на реальном композиторе.
- Реальный GNOME/KDE — замеры зондом приложения (`KINOLUNE_EMBED_PROBE`, метрики `SPIKE_RESULT`), задача `PLAY-DSK-009`.
- Источник ввода в нативном полноэкранном окне: на X11 и Windows дочернее окно mpv с `input-vo-keyboard=no` не забирает клавиатуру,
  но мышь над ним уходит в mpv (`input-cursor=no` отключает только обработку); на Wayland у окна mpv свой фокус — клавиши придётся
  принимать в mpv и пересылать во Flutter.

## Ссылки

- `docs/research/02-client-stack-playback.md` §2.2, §2.3, §2.8
- Спайк: `tools/desktop-player-spike/` (README — инструкция и список ловушек)
- mpv: `libmpv/render.h`, `libmpv/render_gl.h` (render API: только OpenGL и SW), опция `--wid`
- Flutter Linux embedder: `FlTextureGL`, `FlTextureRegistrar`

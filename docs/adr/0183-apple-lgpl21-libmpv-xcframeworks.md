<!-- SPDX-License-Identifier: MPL-2.0 -->
# ADR-0183. Своя LGPL-2.1 сборка libmpv и FFmpeg для iOS, tvOS и macOS: xcframework из tools/mpv, Vulkan через MoltenVK

- **Статус:** Предложен
- **Дата:** 2026-12-01
- **Задача:** PLAY-APL-013
- **Связано:** [ADR-0003](0003-native-player-surfaces-engines.md), [ADR-0005](0005-license-mpl2-dco.md), [ADR-0035](0035-apple-engines-foreign-player-engine-mpvkit.md) (AlphaPlayerKit на MPVKit, профиль `--store`), [ADR-0119](0119-prebuilt-ffmpeg-libmpv.md) (prebuilt по хэшу рецепта), [ADR-0180](0180-apple-flutter-player-plugin.md) (плагин `pa_player_apple`), исследование [02 §3.1](../research/02-client-stack-playback.md)

## Контекст

AlphaPlayerKit (ADR-0035) брал libmpv из MPVKit, а у MPVKit FFmpeg собран с `--enable-version3` (LGPL-3.0). Для App Store политика проекта — только LGPL-2.1, поэтому профиль `--store` лицензионной проверки намеренно падал, и Apple-сборки нельзя было выпускать. У нас уже есть LGPL-2.1 рецепты `tools/ffmpeg` (цели `ios-*`, `tvos-*` собирались в CI) и `tools/mpv` (macOS для media_kit) с GPL-канарейкой; нужно довести их до iOS и tvOS и подключить к AlphaPlayerKit так, чтобы его код (`import Libmpv`, `vo=gpu-next`, `gpu-api=vulkan`, `gpu-context=moltenvk`, `--wid` = `CAMetalLayer`) не менялся.

## Решение

1. **Рецепт.** `tools/mpv` собирает цели `ios-arm64`, `ios-sim-arm64`, `tvos-arm64`, `tvos-sim-arm64` рядом с `macos-arm64`/`macos-x86_64`; FFmpeg — тем же рецептом `tools/ffmpeg` без изменений (LGPL-2.1, без `version3`). Для всех Apple-целей mpv собирается с `-Dvulkan=enabled -Dvideotoolbox-pl=enabled`; на iOS/tvOS звук — `audiounit` (CoreAudio HAL там нет), на macOS — `coreaudio`, как раньше.
2. **Vulkan.** libplacebo собирается с Vulkan (`vk-proc-addr`) и glslang (SPIR-V); Vulkan-драйвер — **MoltenVK** (Apache-2.0) статически внутри libmpv, без Vulkan-loader: `vulkan.pc` указывает на `libMoltenVK.a`. MoltenVK берётся из официального релиза Khronos (`MoltenVK-all.tar`, версия и SHA-256 закреплены в `tools/mpv/versions.sh`, без private API): сборка MoltenVK из исходников удвоила бы время каждой Apple-цели, а лицензия Apache-2.0 не требует отдавать исходники. glslang 16.6.0 собирается из исходников (CMake, без SPIRV-Tools).
3. **Патч mpv** `0004-vulkan-moltenvk-context-for-embedders.patch`: контекст `gpu-context=moltenvk` — Vulkan-поверхность `VK_EXT_metal_surface` на `CAMetalLayer` из `--wid`, размер — `drawableSize` слоя (проверяется на каждом `VOCTRL_CHECK_EVENTS`). В апстриме есть только оконный контекст macOS на Swift/AppKit. Тот же патч собирает `hwdec_vulkan.c` только при FFmpeg с Vulkan-hwcontext (у нас его нет; декодирование — VideoToolbox).
4. **Упаковка.** Локальный SwiftPM-пакет `clients/apple/MPVLGPL`: binary targets `Libmpv` (модуль `Libmpv` с `mpv/*.h`, как у MPVKit) и `Avcodec`, `Avfilter`, `Avformat`, `Avutil`, `Swresample`, `Swscale` — **динамические** framework (LGPL-перелинковка: пользователь может заменить библиотеку), install name `@rpath/<Name>.framework/<Name>`, лицензии и `BUILDINFO` внутри `Libmpv.framework`. xcframework собирает `scripts/make-xcframeworks.sh` из артефактов `tools/mpv` (ничего не пересобирая); каталог `Frameworks/` в git не попадает. AlphaPlayerKit зависит от `.package(path: "../MPVLGPL")` вместо MPVKit.
5. **CI.** `apple-core.yml` вызывает `libmpv.yml` (`apple_only`) — сборки берутся из кэша или релиза `prebuilt` по хэшу рецепта (ADR-0119), — job `mpv-xcframeworks` делает xcframework и проверяет их в профиле `--store` (плюс канарейка `--enable-version3`), jobs `player` и `flutter-plugin` используют их; лицензионная проверка манифеста и бинарников идёт в профиле `--store`. Релиз приложения (`release-app.yml`, `release: true`) по-прежнему собирает только macOS-срезы.
6. **Срезы симуляторов — только arm64** (Mac на Apple silicon, как раннеры CI). Сборки приложений для симулятора исключают x86_64 (`EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`, так сделано в примере `pa_player_apple`). Intel-Mac для разработки под iOS — отдельная задача, если понадобится (цели `*-sim-x86_64` в `tools/ffmpeg` и `tools/mpv`).
7. **Лицензия проверки.** `check-license.sh manifest` теперь требует `MPVLGPL` и запрещает MPVKit в обоих профилях; `binary --store` дополнительно требует FFmpeg с «LGPL version 2.1 or later».

## Рассмотренные варианты

- **Оставить MPVKit** — нельзя выпускать в App Store (LGPL-3.0).
- **Собрать MoltenVK из исходников** — честнее по воспроизводимости, но +20–30 минут на каждую Apple-цель и ещё три закреплённых репозитория (SPIRV-Cross, SPIRV-Headers, Vulkan-Headers MoltenVK); отложено, пока бинарь релиза Khronos закреплён по хэшу.
- **shaderc вместо glslang** — тянет SPIRV-Tools (большая сборка); glslang достаточно для libplacebo.
- **Рендер без Vulkan (OpenGL ES / программный)** — OpenGL ES на Apple устарел, программный рендер не тянет 4K; код AlphaPlayerKit уже рассчитан на `gpu-next` через MoltenVK.
- **Статические framework** — проще в упаковке, но LGPL требует возможности перелинковки; динамические framework это дают без объектных файлов приложения.

## Последствия

- Хорошо: Apple-сборки AlphaPlayerKit и `pa_player_apple` проходят профиль `--store`; один рецепт FFmpeg/libmpv и одна GPL-канарейка на все платформы; libmpv для macOS-приложения (media_kit) теперь тоже умеет Vulkan-вывод.
- Плохо: libmpv на Apple больше на размер MoltenVK и glslang (~10–15 МБ на срез); MoltenVK — бинарь стороннего релиза (закреплён по SHA-256); наш патч к mpv нужно переносить при обновлениях mpv; xcframework не лежат в git — перед локальной сборкой их нужно получить из CI или собрать на Mac.
- glslang содержит сгенерированный Bison парсер под GPL-3.0 **с исключением Bison** (сгенерированный парсер можно распространять на любых условиях) — это не делает libmpv GPL; лицензия glslang кладётся в `licenses/` рядом с остальными.
- Дополнение 2026-12-04: хотя Apache-2.0 не требует отдавать исходники, закреплённый `MoltenVK-all.tar` (как есть, по SHA-256) кладётся в архив исходников `tools/mpv/build.sh sources` (~25 МБ в xz). Причина: `BUILDINFO.txt` macOS-целей записывает хэш MoltenVK, а `packaging/app/lgpl-sources.sh` требует, чтобы каждый записанный вход был в архиве, — иначе релиз падал (ночные пробные прогоны 02–04.12). Так перелинковка libmpv не зависит от того, хранит ли Khronos этот релиз.

## Как проверяем соблюдение

- `apple-core.yml`: `mpv-xcframeworks` (`check-license.sh binary --store` + канарейка), `player` (манифест `--store`, канарейки MPVKit и `-GPL`, XCTest контрактного набора и MKV QA-002 на симуляторах iOS и tvOS, `binary --store`), `flutter-plugin` (`flutter drive` на симуляторе iOS и macOS, `binary --store`).
- `libmpv.yml`: GPL-канарейки рецепта, `check-license.sh --artifact` для каждой Apple-цели, `--run` на `macos-arm64`.

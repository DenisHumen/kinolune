<!-- SPDX-License-Identifier: MPL-2.0 -->

# MPVLGPL

Локальный SwiftPM-пакет с нашей **LGPL-2.1-or-later** сборкой libmpv (`-Dgpl=false`) и FFmpeg (без `--enable-version3`) для iOS, iOS Simulator, tvOS, tvOS Simulator и macOS (PLAY-APL-013, [ADR-0183](../../../docs/adr/0183-apple-lgpl21-libmpv-xcframeworks.md)). Им пользуется [AlphaPlayerKit](../AlphaPlayerKit/README.md) вместо MPVKit (у MPVKit FFmpeg под LGPL-3.0, это не годится для App Store).

- `Libmpv.xcframework` — модуль `Libmpv` (`import Libmpv`: `client.h`, `render.h`, `render_gl.h`, `stream_cb.h`); внутри статически libplacebo, libass, libdovi, glslang и MoltenVK (Vulkan поверх Metal: `vo=gpu-next`, `gpu-api=vulkan`, `gpu-context=moltenvk`, `--wid` — указатель на `CAMetalLayer`). Лицензии и `BUILDINFO-<target>.txt` — в `Libmpv.framework/licenses` (macOS: `Resources/licenses`).
- `Avcodec`, `Avfilter`, `Avformat`, `Avutil`, `Swresample`, `Swscale` `.xcframework` — FFmpeg.

Все framework динамические (LGPL: библиотеку можно заменить), install name `@rpath/<Name>.framework/<Name>`.

## Откуда берутся framework

Каталог `Frameworks/` в git не входит. Его заполняет `scripts/make-xcframeworks.sh` из результатов [`tools/mpv`](../../../tools/mpv/README.md) — сам скрипт ничего не пересобирает:

```bash
# на Mac с Xcode: собрать нужные цели (или скачать артефакты libmpv-<target> из CI: libmpv.yml / apple-core.yml)
for t in macos-arm64 ios-sim-arm64 tvos-sim-arm64; do tools/mpv/build.sh $t; done
clients/apple/MPVLGPL/scripts/make-xcframeworks.sh clients/apple/MPVLGPL/Frameworks tools/mpv/out/macos-arm64 \
  tools/mpv/out/ios-sim-arm64 tools/mpv/out/tvos-sim-arm64
```

Готовый набор для всех срезов — артефакт `MPVLGPL-xcframeworks` job `mpv-xcframeworks` в `.github/workflows/apple-core.yml` (распаковать `ditto -x -k MPVLGPL-Frameworks.zip clients/apple/MPVLGPL`).

## Манифесты приватности

`privacy/Libmpv.xcprivacy` и `privacy/FFmpeg.xcprivacy` скрипт `make-xcframeworks.sh` кладёт в framework до подписи (PKG-013). После обновления mpv или FFmpeg сверьте список: `python3 tools/legal/privacy_manifests.py check-binary <приложение.app>`.

## Проверка лицензии

`clients/apple/AlphaPlayerKit/scripts/check-license.sh binary --store clients/apple/MPVLGPL/Frameworks` — в бинарниках есть `-Dgpl=false` и «LGPL version 2.1 or later» и нет `--enable-gpl`, `--enable-nonfree`, `--enable-version3`, «LGPL version 3», «GPL version». В CI это делает job `mpv-xcframeworks` вместе с канарейкой, которая обязана не пройти.

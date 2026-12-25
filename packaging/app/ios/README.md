<!-- SPDX-License-Identifier: MPL-2.0 -->

# Kinolune для iOS и iPadOS: libmpv для плеера (BUG-094)

Плеер Flutter-приложения на iPhone и iPad — `pa_player` на media_kit с нашим LGPL-2.1 libmpv
(`tools/mpv`, PLAY-APL-013). Решения — [ADR-0230](../../../docs/adr/0230-ios-app-libmpv-media-kit.md).
Раннер приложения — `clients/flutter/app/ios` (UI-038).

## Что встраивается

| Фреймворк | Что это | Лицензия |
|---|---|---|
| `Mpv.framework` | libmpv (`-Dgpl=false`) со статическими libplacebo, libass, MoltenVK, glslang, libdovi | LGPL-2.1-or-later |
| `Avcodec`, `Avfilter`, `Avformat`, `Avutil`, `Swresample`, `Swscale` | FFmpeg без `--enable-version3` (dav1d, libass внутри) | LGPL-2.1-or-later |

Это xcframework со срезами `ios-arm64` и `ios-arm64-simulator` (iOS 15+; симулятор — только arm64,
ADR-0183). Тексты лицензий и `BUILDINFO` обоих артефактов — в `Mpv.framework/licenses`.
Бинарников в git нет: пакет `clients/flutter/packages/media_kit_libs_ios_video` получает их скриптом.

## Как собрать локально

```sh
# 1. Артефакты libmpv для iOS: из релиза `prebuilt` по хешу рецепта (быстро, ~23 МБ) ...
r=$(tools/ci/prebuilt.sh recipe libmpv)
gh release view prebuilt --json assets --jq ".assets[].name" | grep "libmpv-ios.*-$r-"
PA_PREBUILT_URL=https://github.com/DenisHumen/kinolune/releases/download/prebuilt \
  tools/ci/prebuilt.sh fetch libmpv-ios-arm64-$r-<toolchain> /tmp/libmpv-ios-arm64
PA_PREBUILT_URL=https://github.com/DenisHumen/kinolune/releases/download/prebuilt \
  tools/ci/prebuilt.sh fetch libmpv-ios-sim-arm64-$r-<toolchain> /tmp/libmpv-ios-sim-arm64
#    ... или из артефактов прогона libmpv.yml / apple-core.yml (gh run download -n libmpv-ios-arm64 …),
#    или собрать: tools/mpv/build.sh ios-arm64 && tools/mpv/build.sh ios-sim-arm64 (долго).

# 2. xcframework в пакет media_kit_libs_ios_video
packaging/app/ios/mpv-frameworks.sh clients/flutter/packages/media_kit_libs_ios_video/ios/Frameworks \
  /tmp/libmpv-ios-arm64 /tmp/libmpv-ios-sim-arm64

# 3. libsmb2 для источников SMB (BUG-156; секунды, после шага 2)
tools/libsmb2/build.sh ios-arm64 && tools/libsmb2/build.sh ios-sim-arm64
packaging/app/ios/smb-framework.sh clients/flutter/packages/media_kit_libs_ios_video/ios/Frameworks \
  tools/libsmb2/out/ios-arm64 tools/libsmb2/out/ios-sim-arm64

# 4. Сборка приложения (pod install подхватит фреймворки)
cd clients/flutter/app && flutter build ios --simulator --debug
```

`<toolchain>` — восемь знаков хеша Xcode, meson и ninja раннера CI; для симулятора и устройства
подходит любой опубликованный артефакт с нужным хешем рецепта.

Без шага 2 приложение тоже собирается: `media_kit_video` берёт заглушку, а «Смотреть» показывает
«Воспроизведение на этом устройстве пока недоступно» с кнопкой «Назад». Если фреймворки добавили
после первой сборки, выполните `flutter clean` или удалите `ios/Pods`, чтобы CocoaPods пересобрал
`media_kit_video` уже с libmpv.

## Приложение для Apple Watch (EXT-002, EXT-005, EXT-003)

Обычная сборка iOS приложения для часов не содержит: цель watchOS в `Runner.xcodeproj` ломает
`flutter build ios --simulator` (ADR-NNNN `docs/adr/NNNN-watch-remote-through-the-phone.md`).
Его кладёт отдельный шаг после сборки и до подписи:

```sh
packaging/app/ios/embed-watch.sh <…>/Runner.app <…>/WatchApp.app   # в Runner.app/Watch
```

Скрипт проверяет, что приложения парные и собраны под одну среду (устройство или симулятор),
и ставит часам и их виджету версию iPhone-приложения. Подписывать изнутри наружу:
`WatchApp.app/PlugIns/WatchNow.appex`, `WatchApp.app`, `Runner.app`. Часам и виджету нужна
общая App Group `group.app.kinolune.watch`: без неё виджет показывает только «Пульт».
Сборка часов — [`clients/apple/WatchApp`](../../../clients/apple/WatchApp/README.md).

## Манифест приватности и демо (PKG-013)

`smb-framework.sh` кладёт в `smb2.framework` манифест `packaging/app/apple/smb2.xcprivacy`. Перед сборкой для App Store подготовьте ролик демо, иначе проверяющему нечего будет смотреть:

```sh
python3 tools/demo/clips.py fetch            # сеть и ffmpeg
python3 tools/demo/clips.py check --require
```

## Проверки

- CI `flutter.yml` → `ios` (оба флейвора): `Mpv` и шесть фреймворков FFmpeg в `Runner.app/Frameworks`,
  `media_kit_video` линкует `@rpath/Mpv.framework/Mpv`, лицензионный гейт
  `clients/apple/AlphaPlayerKit/scripts/check-license.sh binary --store`.
- Скрипт падает, если артефакт не LGPL (`BUILDINFO.txt`) или в libmpv остались неразрешённые
  `dynamic_lookup`-символы.

## Свой движок Apple (PLAY-APL-014)

После шагов 2 и 3 и перед сборкой:

```sh
PA_FLAVOR=full tools/bindings/build-xcframework.sh ios ios-sim
clients/apple/MPVLGPL/scripts/make-xcframeworks.sh clients/apple/MPVLGPL/Frameworks \
  /tmp/libmpv-ios-arm64 /tmp/libmpv-ios-sim-arm64
packaging/app/apple-engine.sh on ios && (cd clients/flutter/app && flutter pub get)
```

В настройках появится «Новый движок плеера». libmpv и FFmpeg приходят вместе с движком, а
`Mpv.xcframework` только переотдаёт их media_kit. Изменения в `pubspec.lock` и `ios/` после скрипта не
коммитить. Вернуть как было: `packaging/app/apple-engine.sh off`, шаг 2 и `flutter pub get`.

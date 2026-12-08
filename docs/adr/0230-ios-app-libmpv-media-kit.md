<!-- SPDX-License-Identifier: MPL-2.0 -->

# ADR-0230: iOS-сборка Flutter-приложения: media_kit с нашим LGPL-2.1 libmpv как `Mpv.xcframework`, без libmpv — экран «воспроизведение недоступно»

- **Статус:** Предложен
- **Дата:** 2026-12-08
- **Решают:** мейнтейнер (сборки делегированы владельцем, ADR-0011); переход iOS-приложения на `pa_player_apple` — владелец вместе с UI-013
- **Задача:** BUG-094
- **Связано:** `UI-038`, `PLAY-APL-013`, `PLAY-APL-004`, `UI-013`, `PKG-019`; [ADR-0012](0012-release-0-1-player-media-kit.md) (плеер 0.1 — media_kit), [ADR-0089](0089-macos-app-packaging.md) (macOS: наш libmpv фреймворками), [ADR-0180](0180-apple-flutter-player-plugin.md) (плагин `pa_player_apple`), [ADR-0183](0183-apple-lgpl21-libmpv-xcframeworks.md) (LGPL-2.1 xcframework для Apple)

## Контекст и проблема

У Flutter-приложения появился iOS-раннер (UI-038), но в нём нет libmpv: `MediaKit.ensureInitialized` падает
(«Cannot find Mpv.framework/Mpv»), а «Смотреть» открывает красный экран Flutter без выхода назад (BUG-094).
Плеер приложения на всех платформах 0.1 — `pa_player` на media_kit (ADR-0012). На iOS media_kit ищет
`Mpv.framework`: `media_kit_video` линкует `-framework Mpv` из `ios/Frameworks/.symlinks/mpv/ios(-simulator)`
пакета `media_kit_libs_ios_*`, а Dart-часть открывает `Mpv.framework/Mpv`. Готовый пакет
`media_kit_libs_ios_video` скачивает чужую сборку libmpv/FFmpeg — с ней нельзя гарантировать LGPL-2.1
(профиль `--store`, ADR-0035). Своя LGPL-2.1 сборка для iOS и симулятора уже есть (PLAY-APL-013,
`tools/mpv` → артефакты `libmpv-ios-arm64`, `libmpv-ios-sim-arm64`, пакет `clients/apple/MPVLGPL`).
Плагин `pa_player_apple` (ADR-0180) в приложение пока не подключён: он ждёт Flutter-OSD (UI-013).

## Решение

1. **iOS как macOS (ADR-0089).** Свой пакет `clients/flutter/packages/media_kit_libs_ios_video` с тем же
   именем, что ищет `media_kit_video`; приложение зависит от него по пути. Пакет только встраивает
   xcframework (`vendored_frameworks`), регистрировать ему нечего.
2. **Те же фреймворки, что у AlphaPlayerKit.** `packaging/app/ios/mpv-frameworks.sh` делает их скриптом
   `clients/apple/MPVLGPL/scripts/make-xcframeworks.sh` (ADR-0183) из артефактов `libmpv-ios-arm64` и
   `libmpv-ios-sim-arm64`; отличие одно — libmpv называется `Mpv` (`MPVLGPL_LIBMPV_NAME=Mpv`), как ждёт
   media_kit. FFmpeg — `Avcodec`, `Avfilter`, `Avformat`, `Avutil`, `Swresample`, `Swscale`. Скрипт
   ничего не собирает, проверяет `BUILDINFO.txt` (mpv LGPL, FFmpeg LGPL-2.1) и создаёт
   `.symlinks/mpv/ios` и `.symlinks/mpv/ios-simulator` со ссылками на срезы. Бинарники в git не лежат
   (`.gitignore` пакета); локально их берут из релиза `prebuilt` (`tools/ci/prebuilt.sh fetch`) или из
   артефактов `libmpv.yml`.
3. **Вывод — OpenGL ES media_kit.** `media_kit_video` на iOS рисует через `mpv_render_context` с OpenGL;
   наш libmpv собран с `-Dgl=enabled -Dplain-gl=enabled` (адрес функций GL даёт приложение), поэтому
   менять рецепт `tools/mpv` не нужно. Metal/`gpu-next` остаётся для AlphaPlayerKit.
4. **Без libmpv приложение собирается и не падает.** Наша копия `media_kit_video` берёт свою заглушку,
   если у `media_kit_libs_ios_video` нет `Mpv.framework` (сборка без `-framework Mpv`), а `pa_player`
   запоминает ошибку `ensurePaPlayerInitialized` (`paPlayerAvailable`, `paPlayerInitError`).
   `MediaKitEngine` тогда сразу бросает `PlayerEngineUnavailable`, а `PlayerScreen` ловит его — в том
   числе за обёртками фабрики движка в приложении (передача на ТВ, passthrough, частота кадров) — и
   показывает «Воспроизведение на этом устройстве пока недоступно» с кнопкой «Назад» (и системным
   «назад»), а не красный экран. Движок, которому libmpv не нужен, работает как обычно. Медиатека,
   поиск и остальное работают.
5. **CI.** В `flutter.yml` job `libmpv-ios` вызывает `libmpv.yml` с новым входом `ios_only` (только
   `ios-arm64`, `ios-sim-arm64` и исходники; обычно из кэша или `prebuilt`), job `ios` делает
   xcframework перед `flutter build ios --no-codesign` и проверяет: все семь фреймворков встроены,
   `media_kit_video` линкует `@rpath/Mpv.framework/Mpv` (не заглушка), лицензионный гейт
   AlphaPlayerKit `binary --store` на `Runner.app`.
6. **Дальше — `pa_player_apple`.** Когда будет Flutter-OSD (UI-013), iPhone и iPad переходят на нативный
   контроллер ADR-0180 (PiP, AirPlay, Now Playing, Metal). Тогда этот пакет убирается; движок для
   приложения выбирается в одном месте (`PlayerEngineFactory`), экран «недоступно» остаётся для
   сборок без движка.

## Последствия

- Хорошо: «Смотреть» на iPhone и iPad играет нашим LGPL-2.1 libmpv — тот же рецепт и та же GPL-канарейка,
  что на остальных платформах; ни одного нового бинарника в репозитории; сборка без libmpv понятна
  пользователю и разработчику.
- Плохо: OpenGL ES на iOS устарел (Apple его не развивает) и без HDR; PiP, AirPlay-видео и экран
  блокировки — только с `pa_player_apple`. В приложении два набора одинаковых FFmpeg-фреймворков
  появятся, если подключить и `pa_player_apple`, — переход должен убрать этот пакет.
- Подписка: плеер локальный и бесплатный; доступ к функциям Kinolune+ (например, к удалённым
  серверам) решается не здесь, а через `Entitlements` приложения, как на других платформах.

## Как проверяем соблюдение

- Widget-тесты `pa_player` (`test/player_unavailable_test.dart`): без libmpv — сообщение и выход назад
  (кнопкой, стрелкой, системным «назад»), и за обёрнутой фабрикой; движок без libmpv работает.
- CI `flutter.yml` → `ios`: фреймворки встроены, не заглушка, `check-license.sh binary --store`.
- Ручная проверка в симуляторе iPhone и iPad тестовым роликом `testsrc` (звук, субтитры), без
  медиатеки владельца на скриншотах.

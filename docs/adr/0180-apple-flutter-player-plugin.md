<!-- SPDX-License-Identifier: MPL-2.0 -->
# ADR-0180. Flutter-плагин плеера на iOS, iPadOS и macOS: нативный контроллер, OSD вторым движком, PiP через программный рендер mpv

- **Статус:** Принят (владелец 2026-12-01)
- **Дата:** 2026-12-01
- **Задача:** PLAY-APL-004
- **Связано:** [ADR-0003](0003-native-player-surfaces-engines.md) (нативная поверхность), [ADR-0008](0008-android-player-embedding.md) (Android: OSD вторым Flutter-движком), [ADR-0035](0035-apple-engines-foreign-player-engine-mpvkit.md) (AlphaPlayerKit, MPVKit), PLAY-APL-002 (AVPlayer), PLAY-APL-013 (своя LGPL-2.1 сборка), исследование [02 §2.8, §5.3](../research/02-client-stack-playback.md)

## Контекст

PLAY-APL-001 дал `MPVEngine` (libmpv из MPVKit, `vo=gpu-next` в `CAMetalLayer`). Flutter-приложению на iPhone, iPad и Mac нужен плагин: показать видео в нативном контроллере поверх Flutter, управлять им из Flutter-OSD и встроиться в систему — картинка в картинке (PiP), AirPlay, Now Playing и команды экрана блокировки, фоновое аудио. Ограничения:

- системный PiP принимает только `AVPlayerLayer` или `AVSampleBufferDisplayLayer` (AVSBDL); mpv рисует в Metal-слой;
- iOS запрещает работу GPU в фоне: Metal-вывод mpv в фоне надо остановить, звук — продолжать;
- AlphaPlayerKit — локальный SwiftPM-пакет с SwiftPM-зависимостью (MPVKit), CocoaPods-спеки у него нет;
- Flutter подключает SwiftPM-плагины через симлинк рядом со своим пакетом `FlutterFramework`, поэтому относительный путь из манифеста плагина считается от симлинка.

## Решение

1. **Контроллер и OSD — как на Android (ADR-0008, вариант B).** На iPhone и iPad `PlayerViewController` показывается модально на весь экран поверх приложения, на Mac — поверх содержимого окна. Слои снизу вверх: `MPVVideoView` (Metal), AVSBDL для PiP (скрыт, пока PiP не запущен), прозрачный `FlutterViewController` второго движка с точкой входа `osdMain`. Протокол каналов тот же, что у `pa_player_android` (`pa_player_apple/osd`, `pa_player_apple/events`, события ядра в JSON с состоянием после них, `attached` для прогретого OSD), плюс команды `startPictureInPicture`, `stopPictureInPicture`, `showRoutePicker` и уведомления `pictureInPicture`, `pictureInPicturePossible`, `route`. Так один Flutter-OSD (UI-013) работает на обеих мобильных платформах.
2. **PiP — программный рендер mpv в AVSBDL.** По команде PiP `MPVSampleBufferRenderer` создаёт `mpv_render_context` с `MPV_RENDER_API_TYPE_SW`, движок переключает `vo` на `libmpv` прямо во время воспроизведения (mpv пересоздаёт вывод, позиция и дорожки сохраняются), кадры `bgr0` в размере окна PiP идут в `CVPixelBuffer` → `CMSampleBuffer` → AVSBDL. Когда окно PiP закрывается, `vo` возвращается к `gpu-next`, контекст освобождается (обязательно до уничтожения ядра mpv — это делает `closeEngine`). Управление в окне PiP (пауза, ±10 с, прогресс) идёт через те же правила, что и экран блокировки. Автоматический PiP при сворачивании пока выключен: он требует постоянного программного рендера во время обычного просмотра.
3. **Фон.** `AVAudioSession`: `.playback` + `.moviePlayback`, режим фона `audio` у приложения; прерывания (звонок) ставят на паузу и продолжают, если система разрешает; отключение наушников или потеря AirPlay — пауза. При уходе в фон без PiP движок ставит `vo=null` (`setVideoSuspended`), звук продолжается; при возврате — `gpu-next`.
4. **Now Playing и команды.** `NowPlayingSession` (AlphaPlayerKit) публикует название, вторую строку, обложку, длительность, позицию, скорость и место в плейлисте в `MPNowPlayingInfoCenter` (не на каждый тик позиции — система экстраполирует сама) и обрабатывает `MPRemoteCommandCenter`: play/pause/toggle, перемотку по шкале, ±10 с, следующий/предыдущий, скорость. На Mac — ещё `playbackState` для медиаклавиш.
5. **AirPlay.** Пока движок — mpv, AirPlay переносит только звук (видео остаётся на устройстве); кнопка открывает системный `AVRoutePickerView`. Видео по AirPlay — вместе с путём AVPlayer (PLAY-APL-002).
6. **Сборка.** Плагин — только SwiftPM (`darwin/pa_player_apple/Package.swift`, общий код iOS и macOS), без podspec. Путь к AlphaPlayerKit считается от реального места манифеста (`Context.packageDirectory` с раскрытием симлинков), переопределяется `PA_ALPHAPLAYERKIT_PATH`. Системная логика (PiP, рендерер, Now Playing, аудиосессия, хаб событий) живёт в AlphaPlayerKit и покрыта XCTest; tvOS-приложение использует её же.
7. **В приложение Kinolune плагин пока не подключён**, как и `pa_player_android`: у приложения нет iOS-раннера (UI-038), а на macOS экран плеера 0.1 — media_kit с нашим LGPL-2.1 libmpv (ADR-0012); подключение — с OSD (UI-013). До PLAY-APL-013 сборки с MPVKit не для App Store (FFmpeg LGPL-3.0, ADR-0035). Раннер плагина — `example/`.

## Последствия

- Хорошо: один протокол OSD на Android и Apple; PiP работает с любым файлом, который играет mpv (MKV, HEVC, ASS), а не только с тем, что понимает AVPlayer; вся системная логика тестируется без Flutter.
- Плохо: в PiP картинка рисуется на CPU (размер окна PiP, обычно до 1280×720) и без HDR; переключение `vo` даёт короткую чёрную вспышку; автоматического PiP при сворачивании нет. Когда появится свой движок на AVSBDL (PLAY-APL-005), PiP для него станет прямым, а этот путь останется для MPVKit.
- Требует работы: проверка на реальных iPhone и Mac (PiP, экран блокировки, AirPlay, фон, прерывания); OSD приложения (UI-013); iOS-раннер приложения (UI-038); своя LGPL-2.1 сборка (PLAY-APL-013).

## Как проверяем соблюдение

- XCTest AlphaPlayerKit (job `player` в `apple-core.yml`): хаб событий, Now Playing и команды на mock-движке ядра, кадры mpv в AVSBDL и возврат вывода на симуляторах iOS и tvOS.
- Job `flutter-plugin` там же: пример плагина на симуляторе iOS и на macOS (`flutter drive`) — контроллер, Flutter-OSD, события, seek, stats, закрытие и итоговое состояние; LGPL-проверка собранных приложений; скриншоты.
- `flutter test` плагина — каналы и протокол OSD.

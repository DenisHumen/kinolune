<!-- SPDX-License-Identifier: MPL-2.0 -->

# pa_player_apple

Flutter-плагин плеера iOS, iPadOS и macOS (PLAY-APL-004, [ADR-0180](../../../../docs/adr/0180-apple-flutter-player-plugin.md)): видео играет `MPVEngine` из [AlphaPlayerKit](../../../apple/AlphaPlayerKit/README.md) (наша LGPL-2.1-сборка libmpv, Metal через MoltenVK) в нативном контроллере, а OSD — второй Flutter-движок, прозрачный `FlutterViewController` поверх видео. Модель и протокол каналов — как у [`pa_player_android`](../pa_player_android/README.md), поэтому один Flutter-OSD работает на обеих платформах.

Что делает плагин, кроме воспроизведения:

- **Картинка в картинке** (iPhone, iPad, Mac): кадры mpv идут в `AVSampleBufferDisplayLayer` (программный рендер в размере окна PiP), в окне PiP работают пауза, ±10 с и шкала. Запуск — кнопкой в OSD; автоматический PiP при сворачивании пока выключен.
- **Now Playing и команды** экрана блокировки, Пункта управления, наушников, медиаклавиш Mac и часов: название, вторая строка, обложка, позиция, скорость; play/pause, перемотка по шкале, ±10 с, следующий и предыдущий, скорость.
- **Фон** (iOS): `AVAudioSession` `.playback`, звук продолжается в фоне и при беззвучном режиме, прерывания (звонок) ставят на паузу и продолжают, отключение наушников — пауза; видео в фоне без PiP останавливается (iOS не даёт GPU в фоне) и возвращается при открытии приложения.
- **AirPlay**: кнопка открывает системный выбор вывода; пока движок — mpv, по AirPlay идёт звук, видео остаётся на устройстве (видео — с AVPlayer, PLAY-APL-002).

## В приложении

```dart
await PaPlayerApple.prewarmOsd();                    // заранее, например при открытии карточки
final last = await PaPlayerApple.open([
  PlayerItem('file:///…/movie.mkv', title: 'Фильм', subtitle: 'Сезон 1 · Серия 2', artworkPath: posterPath),
], startPositionMs: resumeMs);
// last — EngineState в JSON после закрытия (position_ms, completed…), для «Продолжить просмотр»
```

`ownEngine: true` (бета, [ADR-0254](../../../../docs/adr/0254-own-apple-engine.md)) — играет свой движок: HDR и Dolby Vision показывает система, PiP без второй отрисовки. Файл, который он не открыл, тут же играет libmpv. Разрезанные фильмы (`edl://`) и эфир всегда играет libmpv; порядок выбирает ядро (PLAY-APL-011), сведения о файле — `PlayerItem(facts: …)`, можно не передавать. Причина выбора — в журнале (`pa_player_apple: engine`). AVPlayer в плагине нет.

Приложению нужно:

- iOS: `UIBackgroundModes` → `audio` в `Info.plist` (фон и PiP);
- macOS: `com.apple.security.network.client` для потоков по сети;
- чтобы у OSD-движка были плагины приложения — в `AppDelegate` (iOS) или `MainFlutterWindow` (macOS):
  `PaPlayerApplePlugin.osdPluginRegistrant = { GeneratedPluginRegistrant.register(with: $0) }`
  (macOS: `{ RegisterGeneratedPlugins(registry: $0) }`);
- точка входа OSD (`osdMain` по умолчанию) — в главной библиотеке приложения (`lib/main.dart`) с `@pragma('vm:entry-point')`.

## Под экраном плеера Kinolune

Приложение не открывает контроллер плагина: у него свой экран плеера, и движок работает под ним (PLAY-APL-014, [ADR-NNNN](../../../../docs/adr/NNNN-app-on-apple-engine.md)). Нативная сторона — `AppEngineHost` (канал `app.kinolune/apple_engine`) и `EmbeddedPlayer` из AlphaPlayerKit, сторона Dart — `AppleEngine` в [`pa_player`](../pa_player/README.md). Видео лежит под прозрачным Flutter; Now Playing, звонки и наушники остаются за приложением. На iPhone плагин ещё отвечает на канал `app.kinolune/pip`: системная «картинка в картинке» для фильма на экране.

## OSD-entrypoint

```dart
@pragma('vm:entry-point')
void osdMain() {
  WidgetsFlutterBinding.ensureInitialized();
  final osd = PlayerOsdBridge();
  runApp(MyOsd(osd: osd));
  // osd.state, osd.updates; osd.seek(…), osd.setAudioTrack(…), osd.close();
  // osd.startPictureInPicture(), osd.showRoutePicker();
  // osd.pictureInPictureSupported, osd.pictureInPictureActive, osd.route (ValueNotifier)
}
```

Команды контракта `PlayerEngine` идут по `MethodChannel('pa_player_apple/osd')` (отказ — `PlatformException` с кодом `EngineError`: `invalid_state`, `invalid_argument`, `unsupported`, `closed`…), события — по `EventChannel('pa_player_apple/events')`: JSON события ядра вместе с состоянием после него, первым — `{"event":"snapshot"}`. С нативной стороны в OSD приходят `attached` (прогретый OSD подписывается заново), `pictureInPicture`, `pictureInPicturePossible` и `route` (`{name, airplay, external}`, только iOS).

## Сборка

Только Swift Package Manager (включён во Flutter по умолчанию): `darwin/pa_player_apple/Package.swift` подключает AlphaPlayerKit по пути в репозитории (переопределение — `PA_ALPHAPLAYERKIT_PATH`), а тот — `PACore` из `tools/bindings/PACore`, поэтому сначала `tools/bindings/build-xcframework.sh` (нужен Mac с Xcode). Минимум — iOS 15 и macOS 12.

libmpv и FFmpeg — наши LGPL-2.1-сборки (пакет [`MPVLGPL`](../../../apple/MPVLGPL/README.md), PLAY-APL-013): перед сборкой примера заполните его `Frameworks/`. В сборку приложения Kinolune плагин добавляет `packaging/app/apple-engine.sh` ([macOS](../../../../packaging/app/macos/README.md), [iOS](../../../../packaging/app/ios/README.md)); без него на его месте пустой пакет `../pa_player_apple_none` с тем же именем.

## Пример и тесты

`example/` — раннер плагина на iPhone, iPad и Mac с простым OSD (закрыть, пауза, ±10 с, шкала, PiP, AirPlay).

```bash
cd clients/flutter/packages/pa_player_apple
flutter test                                          # каналы и протокол OSD (на любой ОС)
example/tool/make_sample.sh                           # 12-секундный sample.mkv (ffmpeg)
cd example && flutter drive -d <iPhone-симулятор|macos> \
  --driver test_driver/integration_test.dart --target integration_test/player_test.dart
```

`integration_test/player_test.dart` открывает плеер (с libmpv, потом со своим движком), а его скриптовый OSD через 1 с запрашивает stats, ставит паузу и продолжает, перематывает на 4 с и закрывает плеер на 4,5 с; тест проверяет итоговое состояние. В CI — job `flutter-plugin` в `.github/workflows/apple-core.yml` (симулятор iOS и macOS, LGPL-проверка собранных приложений, скриншоты плеера на iOS — артефакт `pa-player-apple-ios-screenshots`). Логику PiP, Now Playing и аудиосессии проверяют XCTest AlphaPlayerKit (job `player`).

<!-- SPDX-License-Identifier: MPL-2.0 -->

# pa_player_android

Flutter-плагин плеера Android (PLAY-AND-002, ADR-0008 вариант B): видео играет `Media3Engine` ([clients/android/player](../../../android/player/README.md)) в отдельной `PlayerActivity` на `SurfaceView`, а OSD — второй Flutter-движок, прозрачный `FlutterFragment` поверх видео.

Между ними — субтитры (PLAY-AND-006, ADR-0135): видео и `SubtitleOverlay` в рамке по пропорциям видео (`VideoLayout`); ASS рисует libass из `libmpv.so`, которое приложение уже содержит (media_kit), PGS и текст — Media3. В варианте `nativeOsd` оверлей ASS кладётся в кадр `PlayerView`.

## В приложении

```dart
await PaPlayerAndroid.prewarmOsd();             // при открытии карточки: OSD-движок стартует заранее
final last = await PaPlayerAndroid.open([PlayerItem('file:///…/movie.mkv')], startPositionMs: resumeMs);
// last — EngineState в JSON после закрытия плеера (position_ms, completed…), для «Продолжить просмотр»
```

`nativeOsd: true` — запасной вариант A: контроллер Media3 `PlayerView` вместо Flutter-OSD.

Файлы сетевых источников передаются тем же `streamUri` ядра (URL loopback-прокси). Движок читает их прямо из ядра через UniFFI (`CoreDataSource`, PLAY-AND-003, ADR-0127), а если это невозможно — по HTTP через прокси. Плагин при регистрации вызывает `CoreLibrary.preferAppCore()`: в приложении с `pa_core` привязки UniFFI работают с `libpa_frb.so`, той же копией ядра, где запущен прокси, — иначе прямого пути нет и файлы идут через прокси. Для этого `libpa_frb.so` и привязки плагина (`paGenDir`) должны быть собраны из одного коммита. Манифест плагина задаёт `networkSecurityConfig` (cleartext только к `127.0.0.1`/`localhost`); если у приложения есть свой, перенесите туда эти домены.

## OSD-entrypoint

```dart
@pragma('vm:entry-point')
void osdMain() {
  WidgetsFlutterBinding.ensureInitialized();
  final osd = PlayerOsdBridge();
  runApp(MyOsd(osd: osd));   // osd.state, osd.updates; osd.seek(…), osd.setAudioTrack(…), osd.close()
}
```

`PlayerOsdBridge` — команды контракта `PlayerEngine` по `MethodChannel('pa_player_android/osd')` (отказ — `PlatformException` с кодом вида `EngineError`: `invalid_state`, `invalid_argument`, `unsupported`, `closed`…) и события по `EventChannel('pa_player_android/events')`: каждое событие — JSON ядра (`{"event":"position","position_ms":…}`) вместе с состоянием после него. Первым приходит `{"event":"snapshot"}` с текущим состоянием. Прогретый OSD подписывается раньше, чем появляется Activity, поэтому Activity вызывает у него `attached`, и мост подписывается заново.

## Сборка

Android-часть берёт исходники движка из `clients/android/player/src/main/kotlin`. Ядро: если задано свойство Gradle `paGenDir` (`-PpaGenDir=…` или `android/gradle.properties`) — UniFFI-привязки и `libpa_ffi.so` оттуда (после `tools/bindings/build-aar.sh`); без него задача `paUniffiKotlinBindings` собирает `pa-ffi` под хост через cargo и генерирует Kotlin-привязки из того же checkout, что и `libpa_frb.so` приложения, а `libpa_ffi.so` в APK не попадает (привязки работают на `libpa_frb.so`). Нужен `cargo` в `PATH` — он и так нужен хуку `pa_core`. Приложение с этим плагином не должно отдельно подключать AAR `pa-core-android` (те же классы).

В приложении Kinolune плагин подключён как бета-выбор плеера (PLAY-AND-003, ADR-0179): Настройки → Воспроизведение → «Плеер» → «Media3 (бета)», с контроллером Media3 (`nativeOsd`); по умолчанию экран плеера остаётся на media_kit (ADR-0012), полный переход — вместе с OSD приложения во втором движке.

FFmpeg-расширение Media3 (PLAY-AND-004, ADR-0163) — TrueHD, DTS и прочее, для чего у устройства нет декодера, из нашего LGPL FFmpeg: свойство `paFfmpegExtDir` или, без него, каталог `android/ffmpeg-ext` (не в git), куда его кладут `clients/flutter/app/tool/native_libs.sh` и сборка релиза. Без каталога плагин собирается, но TrueHD и DTS играют только через passthrough или платформенный декодер.

## Проверено

- `flutter analyze`, `flutter test` (каналы, порядок событий, переподписка прогретого OSD).
- Временное приложение на эмуляторе Android 14: прогретый OSD, `open` → `Loaded`, позиции, `stats` (h264/aac), `seek(8000)` из OSD, `close` из OSD → `open` вернул состояние с позицией. Вариант A (`nativeOsd`) и реальные устройства (HDR, AFR, время старта) не проверялись.
- PLAY-AND-006, временное приложение на эмуляторе Android 14 (landscape): ASS-караоке с повёрнутой надписью (кириллица из шрифта во вложении MKV, CJK — Noto CJK) над видео по пропорциям с Flutter-OSD и в варианте `nativeOsd`, PGS-картинки через `SubtitleView` — `docs/screenshots/progress/PLAY-AND-006/`. На реальных устройствах — нет.

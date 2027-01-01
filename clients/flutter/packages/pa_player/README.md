<!-- SPDX-License-Identifier: MPL-2.0 -->
# pa_player

Плеер релиза Kinolune 0.1 ([контракт](../../../../docs/dev/release-0.1-contract.md), [ADR-0012](../../../../docs/adr/0012-release-0-1-player-media-kit.md)):
полноэкранный видеоплеер с OSD в духе tvOS и музыкальный плеер в духе Spotify. Движок — [media_kit](https://github.com/media-kit/media-kit) (libmpv) на Linux и Android.

## API

```dart
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  ensurePaPlayerInitialized();          // MediaKit.ensureInitialized()
  runApp(const App());
}

Navigator.push(context, MaterialPageRoute(builder: (_) => PlayerScreen(
  request: PlayRequest(uri: path, title: 'Фильм', startPositionMs: savedMs, subtitleUri: srt),
  onProgress: (posMs, durMs) => library.saveProgress(...), // каждые 5 с, на паузе, перемотке, выходе
  onFinished: () => ...,
)));

final music = MusicPlayerController();          // один на приложение
music.play(tracks, index: 3);                   // List<PlayRequest> (+ artist/album/artworkUri)
NowPlayingBar(controller: music)                // мини-плеер внизу; тап открывает NowPlayingScreen
NowPlayingScreen(controller: music)
```

`PlayRequest` расширен необязательными полями `artist`, `album`, `artworkUri`, `durationMs` (для музыки);
поля контракта не менялись. Движок спрятан за интерфейсом `PlayerEngine`; `PlayerScreen` и
`MusicPlayerController` принимают `engineFactory`, а `package:pa_player/testing.dart` даёт `FakePlayerEngine` —
тесты приложения не требуют libmpv.

## Свой движок Apple (PLAY-APL-014)

`AppleEngine.wrap()` — фабрика для `PlayerScreen` на Mac и iPhone: фильм играет наш движок в слое системы под прозрачным Flutter ([ADR-NNNN](../../../../docs/adr/NNNN-app-on-apple-engine.md)), экран и управление те же. `AppleEngine.probe()` при запуске узнаёт, есть ли движок в сборке (`AppleEngine.available`). Чего он не умеет — файл, `edl://`, HLS, сдвиг и обработка звука, ASS в стиле пользователя, субтитры не SRT/VTT/ASS, — с того же места, с теми же дорожками и скоростью берёт обычный движок. Тесты — `test/apple_engine_test.dart`, с поддельной нативной стороной.

## Видеоплеер

- OSD: название, scrubber с текущим временем, «осталось» и «закончится в ЧЧ:ММ», ±10 с, play/pause, дорожки аудио,
  субтитры (встроенные, «Выкл.», загрузка внешнего файла через встроенный файловый браузер — работает с пультом,
  без системного file picker), скорость (0,5–2×), Info (кодеки, разрешение, частота кадров, формат звука).
  Автоскрытие через 4 с во время воспроизведения; на паузе и при открытой панели OSD не прячется.
- Клавиатура: Space — пауза, ←/→ — ±10 с, ↑/↓ — показать OSD и перейти между scrubber и кнопками, F — полный экран,
  I — Info, M — без звука, Esc — закрыть панель / выйти из полноэкранного режима / выйти.
  Полный экран один на приложение (`windowFullscreen`): включённый приложением (F11, режим ТВ), даже во время
  фильма, Esc и закрытие не трогают, а после мини-окна он возвращается. Экран с видео передаёт себя как `viewer`.
  На Mac окно меняет программа, а не media_kit (`setFullscreen` канала мини-окна, BUG-263): окно ещё едет — она
  дождётся и сделает то, что нажато последним.
- Пульт Android TV: Select — пауза (на scrubber) или нажатие кнопки, ←/→ — перемотка (на scrubber) или переход
  между кнопками, Back — закрыть панель, затем выйти; медиаклавиши Play/Pause/FF/Rewind.
- Мышь и касание: движение мыши или тап показывают OSD, двойной тап по краям — ±10 с, по центру — полный экран.
- Конец и обрыв (BUG-233): libmpv сообщает `completed` и тогда, когда источник пропал. Концом считается только позиция
  у длительности (`EngineState.nearEnd`: 5 с или 2 %); иначе экран ошибки `interrupted`, позиция сохраняется как есть.
- Resume: `startPositionMs` передаётся в mpv как `start` файла. Внешние субтитры из `subtitleUri` подключаются после
  открытия файла; соседние `.srt/.ass` подхватываются автоматически (`sub-auto=fuzzy`).
- Вибрация в такт звуку (PLAY-023): `PlayerScreen(filmHaptics: true)` отдаёт громкость фильма в `pa_haptics`. Её меряет
  боковая ветка `af` (`MpvLevelTap`), сам звук не меняется; без разрешения `FilmHapticsGate` ветки в цепочке нет.
- Субтитры (PLAY-007, [ADR-0042](../../../../docs/adr/0042-subtitle-style-and-sidecars.md)): sidecar-файлы из
  медиатеки (`PlayRequest.subtitles`; сетевые — через loopback-прокси) загружаются после открытия файла, дорожку
  выбирает `pickSubtitle` (выбор, запомненный для сериала, иначе язык пользователя и forced). Текст рисует
  `SubtitleOverlay` в стиле `SubtitleSettings`: по умолчанию «системный стиль» — Android `CaptioningManager` через
  плагин пакета (канал `app.kinolune/captioning`), на десктопе — стандартный вид. В панели субтитров — задержка
  с понятным знаком («Субтитры позже на 0,3 с»), шаг 0,1 с; выбор и задержка уходят в `onSubtitleMemory`.

## Музыка

Вся очередь передаётся в libmpv одним плейлистом с `gapless-audio=yes` и `prefetch-playlist=yes` — переходы между
треками без пауз (следующий файл открывается заранее). Shuffle (текущий трек остаётся первым, остальные
перемешиваются), repeat off/all/one, «назад» после 3 с перематывает трек в начало. Форматы — всё, что декодирует
FFmpeg сборки: MP3, FLAC, ALAC, Opus, AAC, WAV/PCM, Vorbis, WavPack, APE, DSD. Обложка — `artworkUri`, иначе
сгенерированная заглушка; на широких экранах (десктоп, ТВ) обложка слева, очередь справа.

Свой движок (MUS-011, iPhone, iPad и Mac, эксперимент): `PaAudioEngine` управляет `pa-audio` ядра через `MusicCore`,
звук выводит `ApplePcmOutput`. `MusicEngineSwitch` выбирает между ним и libmpv и при сбое продолжает в libmpv
с того же места; монопольный вывод и скорость не 1× — всегда libmpv.

DSD (MUS-010): файл `.dsf` или `.dff` очередь отдаёт libmpv адресом из `DsdStreams`, где ядро на ходу делает из него
WAV: PCM 176,4 кГц или DoP. DoP идёт, только когда устройство занято монопольно, берёт нужную частоту и ничто не меняет
звук; иначе `MediaKitEngine` открывает очередь заново с того же места в PCM. Подробности —
[ADR](../../../../docs/adr/NNNN-dsd-as-a-wav-made-while-read.md).

## Пример

`example/` — приложение для ручной проверки, см. [example/README.md](example/README.md).

## Лицензии (проверено для 0.1)

Dart-пакеты media_kit, media_kit_video, media_kit_libs_linux, media_kit_libs_android_video — MIT.
Транзитивно: wakelock_plus, package_info_plus (BSD-3-Clause), dbus, uuid, image, http, synchronized,
safe_local_storage, uri_parser (MIT/BSD). Всё совместимо с MPL-2.0. Нативные библиотеки:

| Платформа | Что подключаем | Откуда libmpv | Лицензия |
|---|---|---|---|
| Linux | `media_kit_libs_linux` | **системный** `libmpv.so.2`, только динамически: плагин media_kit_video линкуется с ним через pkg-config (для сборки нужны `libmpv-dev`, `libepoxy-dev`, `libgtk-3-dev`), Dart-часть открывает его через `dlopen`; в бандл не кладётся. Пакет скачивает только mimalloc (MIT) | LGPL-2.1+ при сборке mpv с `-Dgpl=false`; дистрибутивные пакеты обычно собраны с GPL — это выбор пользователя/дистрибутива, наш бинарь GPL-кода не содержит. Для AppImage/Flatpak (R01-REL) кладём libmpv из PLAY-002 (`-Dgpl=false` + LGPL-FFmpeg PLAY-001) |
| Android | `media_kit_libs_android_video` 1.3.8 | `libmpv-android-video-build` v1.1.7, flavour **`default`** (`default-<abi>.jar`, MD5 проверяется в Gradle) | FFmpeg 6.0 `--disable-gpl --disable-nonfree --enable-version3` (LGPL-3.0+), mpv `-Dgpl=false` (LGPL-2.1+), libass (ISC), freetype (FTL), fribidi (LGPL-2.1+), harfbuzz (MIT), mbedTLS (Apache-2.0), dav1d (BSD-2), libxml2 (MIT). Итог — **LGPL-3.0+**, `libmpv.so` — отдельная динамическая библиотека в APK |

Проверка собранного APK примера: строка конфигурации FFmpeg внутри `lib/arm64-v8a/libmpv.so` содержит
`--disable-gpl --disable-nonfree --enable-version3` (`strings libmpv.so | grep -- --disable-gpl`).

Чего избегаем:

- **`media_kit_libs_video` / `media_kit_libs_audio`** (зонтичные пакеты) — тянут сборки для Windows/macOS/iOS, которые мы
  не проверяли; подключаем только платформенные пакеты.
- Flavour **`encoders-gpl`** в `libmpv-android-video-build` (libx264, `--enable-gpl`) — GPL, не используем.
  Flavour `full` в 0.1 тоже не нужен.
- `media_kit_libs_android_audio` не нужен: video-вариант включает те же аудиодекодеры.

Обязательства LGPL для APK: в «О программе» приложения (R01-APP) — уведомление о libmpv/FFmpeg, их лицензии и ссылка
на исходники (`media-kit/libmpv-android-video-build` тега v1.1.7 и upstream mpv/FFmpeg); `libmpv.so` можно заменить
(динамическая библиотека). Патентно-обременённые декодеры (HEVC, AAC, AC-3) присутствуют в FFmpeg — вопрос DEC-005,
энкодеров нет.

## Тесты

```bash
flutter analyze && flutter test   # без libmpv: FakePlayerEngine
```

## Проверка на Linux без дисплея

Сборка Linux требует `libmpv-dev`, `libepoxy-dev`, `libgtk-3-dev`, `clang`, `cmake`, `ninja-build`, а также `make` и
C-компилятор `cc`: `media_kit_libs_linux` собирает статический mimalloc (MIT) через `make`. В образе спайка
PLAY-DSK-001 `make`/`gcc` нет — их нужно доустановить (R01-REL: добавить в CI).

```bash
# в образе tools/desktop-player-spike/docker (sway, grim, libmpv); /media — тестовые клипы ffmpeg
bash tool/headless-check.sh /media/clip.mp4 /media/a.flac /media/b.m4a /media/a.opus /media/a.mp3 /media/a.wav
```

Результат (Ubuntu 26.04, libmpv 0.41, headless sway): видео стартует с 5 с (resume), `onProgress` приходит,
OSD скрывается через 4 с; очередь FLAC → ALAC → Opus проигрывается подряд в реальном времени (через 10 с — 1,9 с
третьего трека, без пауз между файлами).

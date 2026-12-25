<!-- SPDX-License-Identifier: MPL-2.0 -->

# AlphaPlayerKit

Apple-движки воспроизведения за контрактом ядра `PlayerEngine` (PLAY-APL, [ADR-0003](../../../docs/adr/0003-native-player-surfaces-engines.md), [ADR-0017](../../../docs/adr/0017-player-engine-contract.md), [ADR-0180](../../../docs/adr/0035-apple-engines-foreign-player-engine-mpvkit.md)). SwiftPM-пакет для iOS 15+, tvOS 15+, macOS 12+; его используют Flutter-плагин `pa_player_apple` (PLAY-APL-004) и tvOS-приложение.

Этап 1 (PLAY-APL-001) — **`MPVEngine`** на нашей LGPL-2.1-сборке libmpv и FFmpeg (пакет [`MPVLGPL`](../MPVLGPL/README.md), PLAY-APL-013; `EngineKind.mpv`, последний движок цепочки Auto на Apple). **`AVPlayerEngine`** (PLAY-APL-002, `EngineKind.avFoundation`, первый в цепочке Auto) — MP4/MOV и HLS с нативным HDR10, HLG, Dolby Vision и Match Content. Дальше — свой движок FFmpeg → VideoToolbox (PLAY-APL-005).

## Использование

```swift
import AlphaPlayerKit
import PACore

let view = MPVVideoView()                       // CAMetalLayer, vo=gpu-next через MoltenVK
let engine = try MPVEngine(configuration: .init(videoOutput: .metal(view.metalLayer)))
engine.setListener(listener: myListener)        // EngineListener: события EngineEvent
try engine.openMedia(request: OpenRequest(
    items: [MediaSource(uri: fileURL.absoluteString, title: "Episode 1")],
    index: 0, startPositionMs: 0, play: true))
// Ядру: ForeignEngine(engine) — тот же pa_playback::PlayerEngine, что и остальные движки.
```

`openMedia` — это `open` контракта (UniFFI экранирует ключевое слово Swift `open` прямо в C-заголовке foreign trait, и заголовок не компилируется), `closeEngine` — `close` (в Kotlin `close()` занят `AutoCloseable`).

Как `MPVEngine` ложится на контракт:

- Состояние и команды — на одной последовательной очереди; команды только запускают работу в mpv, результат приходит событиями. Каждое событие проходит через `engineStateApply` (редьюсер ядра), поэтому `state()` — всегда свёртка событий. Слушатель вызывается на очереди движка и может вызывать движок (вызовы с очереди выполняются сразу).
- В mpv всегда один файл, `keep-open=yes`: плейлист, `RepeatMode`, переход к следующему элементу и `Ended` делает движок. `playing` следует командам, а не свойству `pause` mpv.
- Внешние субтитры и аудио выбирает ядро (LIB-007): `sub-auto=no`, `audio-file-auto=no`. Громкость до 300 % (`volume-max=300`).
- `Position` — каждые 250 мс при воспроизведении, после seek, паузы и смены скорости.
- `settle(timeout:)` ждёт окончания загрузки и seek и шлёт свежий `Position` — для тестов и UI-тестов.
- `MPVBuildInfo.report()` — версии mpv и FFmpeg и `mpv-configuration` для экрана лицензий.

Субтитры (PLAY-007, [ADR-0180](../../../docs/adr/0042-subtitle-style-and-sidecars.md)): `addSidecarSubtitle` добавляет sidecar-файл ядра без выбора; `setSubtitleStyle(_:)` переводит `SubtitleStyle` в опции `sub-*` mpv (размер — доля высоты кадра, как в pa_player); «системный стиль» — `SystemCaptions.current().style()` из MediaAccessibility (iOS, tvOS, macOS; перечитывать по `kMACaptionAppearanceSettingsChangedNotification`); `setSubtitleDelay(milliseconds:)` — положительная задержка показывает субтитры позже.

Не входит в этап 1: HDR-вывод и AFR (PLAY-APL-006, -009).

## Файлы источников без HTTP (PLAY-APL-003)

[ADR-0221](../../../docs/adr/0221-apple-bytesource-bridge.md). Приложение отдаёт движкам URL loopback-прокси ядра (`pa-proxy`, ADR-0038). Если этот прокси работает в той же копии ядра, что и `PACore` (`stream_is_local`), файл читается прямо из ядра (SMB, WebDAV, SFTP и др.), иначе — по HTTP, как раньше.

- `MPVEngine` — протокол mpv `pa-core://` (`mpv_stream_cb_add_ro`): для локальных URL прокси mpv получает `pa-core://<URL>`, чтение идёт через `CoreByteStream` (блоки по 512 КиБ из `CoreByteSource`). `MPVEngineConfiguration.byteSources`: `.core` (по умолчанию), `.disabled` или свой `ByteSourceResolver` (тесты).
- Свой движок (PLAY-APL-005) — `CoreAVIO.readPacket`/`CoreAVIO.seek` для `avio_alloc_context` поверх `CoreByteStream` (`AVSEEK_SIZE`, `AVERROR_EOF`, `AVERROR_EXIT` после `cancel()`).
- `AVPlayerEngine` — URL прокси по HTTP. Приложению нужен `NSAppTransportSecurity` → `NSAllowsLocalNetworking = true` (в tvOS-приложении уже есть).
- Во Flutter-приложении прокси запускает FRB (`pa_frb`), а плагин линкует свою копию `PACore`: прямой путь там пока не срабатывает, mpv читает через прокси.

## AVPlayer (PLAY-APL-002)

[ADR-0211](../../../docs/adr/0211-avplayer-engine.md). Ядро выбирает его (`select_engine`) для MP4/MOV/HLS с кодеками Apple: remux-HLS нашего сервера (SRV-010) и Jellyfin, MP4 с `+faststart`.

```swift
let engine = AVPlayerEngine()
let view = AVPlayerVideoView(engine: engine)    // AVPlayerLayer: HDR/DV/EDR, PiP, AirPlay-видео
engine.setListener(listener: myListener)
engine.setSubtitleTextHandler { text in overlay.text = text }   // sidecar SRT/VTT
try engine.openMedia(request: OpenRequest(items: [MediaSource(uri: hlsURL, title: nil)],
                                          index: 0, startPositionMs: 0, play: true))
// tvOS: на событие Loaded — view.updateDisplayCriteria() (Match Content)
```

- Очередь, свёртка событий, плейлист, повтор и `Ended` — как у `MPVEngine`; `settle(timeout:)` и `playbackClockMs` — для тестов.
- Дорожки — группы выбора медиа `audible`/`legible` (рендишены HLS, alternate group в MP4), без группы — дорожки `AVPlayerItem`. Id: `a<n>`, `s<n>`, `x<n>`. Системный автовыбор выключен: дорожки выбирает ядро; субтитры после загрузки выключены. `setAudioTrack(nil)` — без звука (`isMuted`).
- Внешние субтитры: `addExternalSubtitle`/`addSidecarSubtitle` разбирают SRT и WebVTT (`SidecarSubtitles`), текст активной реплики приходит в `setSubtitleTextHandler`, задержка — `setSubtitleDelay`. ASS/SSA — `Unsupported` (их играет libmpv). Встроенные WebVTT/tx3g/608 рисует `AVPlayerLayer`.
- Громкость без усиления: выше 100 % — 100 %. Скорость 0,5–2× (`timeDomain`), выше — `Unsupported`.
- `stats()`: кодеки по FourCC (в написании FFmpeg), диапазон по функции переноса и `dvcC`/`dvvC` (профиль DV), кадры и битрейт из `accessLog`, `hw_decoder = videotoolbox`, остановки буфера.

## Система: PiP, Now Playing, аудиосессия (PLAY-APL-004)

Общая часть Flutter-плагина [`pa_player_apple`](../../flutter/packages/pa_player_apple/README.md) и tvOS-приложения ([ADR-0180](../../../docs/adr/0180-apple-flutter-player-plugin.md)):

- `EngineEventHub` — слушатель движка, который раздаёт каждое событие с состоянием после него нескольким получателям (OSD, Now Playing, PiP); состояние — свёртка `engineStateApply`.
- `MPVSampleBufferRenderer` — кадры mpv в `AVSampleBufferDisplayLayer`: `mpv_render_context` с `MPV_RENDER_API_TYPE_SW`, `vo=libmpv` на время работы (переключается во время воспроизведения), `bgr0` → `CVPixelBuffer` → `CMSampleBuffer`, размер — `renderBox`. Контекст освобождается до уничтожения ядра (`closeEngine`).
- `FallbackEngine` — свой движок (PLAY-APL-005), а для файла, который он не открыл, libmpv: снаружи это один `PlayerEngine`.
- `AppleEngines.choose` (PLAY-APL-011) — порядок движков для файла: правила в ядре, здесь только возможности устройства (аппаратный AV1).
- Статистика (PLAY-010) у всех трёх движков: профиль, глубина цвета, MaxCLL/MaxFALL, источник, остановки, размер и частота экрана. libmpv — `MPVStats` (те же свойства, что в `mpv_stats.dart`), система — `SystemStats`. Пустое поле значит «не измерить»: у AVPlayer — путь звука, у своего движка — скорость сети. Потерянные кадры своего движка система сообщает с iOS и tvOS 17.4 и macOS 14.4.
- `DolbyVisionConverter` — Dolby Vision профиля 7 как 8.1 для своего движка (PLAY-APL-007): слой улучшения выбрасывается, RPU переписывает libdovi из нашего libmpv; без годных RPU — HDR10. Что вышло, говорят `SampleBufferEngine.dolbyVision` и `stats()` (`dvFelLost`).
- `PictureInPicture` со своим движком берёт его же слой; для mpv — `AVPictureInPictureController` с этим слоем (iOS 15+, macOS 12+, tvOS 15+): `start()` переводит видео в слой и открывает окно PiP, когда система разрешит; при закрытии видео возвращается в Metal; управление в окне PiP — через `NowPlayingSession.handle`.
- `EmbeddedPlayer` — свой движок под чужим интерфейсом (PLAY-APL-014): команды и сообщения словарями, вид с фильмом, PiP; ни Now Playing, ни аудиосессии — они у приложения. После `close()` ничего не шлёт. Им пользуется Flutter-приложение (`AppEngineHost` плагина).
- `NowPlayingSession` — `MPNowPlayingInfoCenter` (название, вторая строка, обложка, длительность, позиция, скорость, место в плейлисте; `NowPlayingInfo.make` — чистая функция) и `MPRemoteCommandCenter` (play/pause/toggle, перемотка по шкале, ±10 с, следующий/предыдущий, скорость) для любого `PlayerEngine`.
- `PlaybackAudioSession` (iOS, tvOS) — `.playback` + `.moviePlayback`, прерывания, отключение наушников → пауза, текущий вывод (`AudioRoute`, AirPlay).
- `MPVEngine.setVideoSuspended(_:)` — `vo=null` без остановки звука (iOS не даёт GPU в фоне).

## Лицензия: только LGPL-2.1 (PLAY-APL-013)

libmpv (`-Dgpl=false`) и FFmpeg (без `--enable-version3`, «LGPL version 2.1 or later») — наши сборки из [`tools/mpv`](../../../tools/mpv/README.md), подключённые локальным пакетом [`../MPVLGPL`](../MPVLGPL/README.md) (xcframework для iOS, iOS Simulator, tvOS, tvOS Simulator и macOS). MPVKit больше не используется: его FFmpeg собран под LGPL-3.0 и не годится для App Store. `scripts/check-license.sh`:

- `manifest [--store]` — зависимость от продукта `MPVLGPL` пакета `../MPVLGPL`, нигде в коде нет MPVKit и продуктов `-GPL` (в CI — канарейки: манифест с MPVKit и с `-GPL` обязаны не пройти);
- `binary [--store] <dir>` — во всех Mach-O собранных продуктов есть `-Dgpl=false` и нет `-Dgpl=true`, `--enable-gpl`, `--enable-nonfree`, «GPL version» (кроме LGPL); в профиле `--store` ещё запрещены `--enable-version3` и «LGPL version 3», и FFmpeg обязан сообщать «LGPL version 2.1 or later».

CI (`apple-core.yml`, jobs `player` и `flutter-plugin`) запускает оба профиля; профиль `--store` — тот, что нужен релизным сборкам ([ADR-0183](../../../docs/adr/0183-apple-lgpl21-libmpv-xcframeworks.md)).

## Тесты

Тестовые медиа генерируются, в git их нет:

```bash
tools/bindings/build-xcframework.sh                      # PACoreFFI.xcframework (macOS + Xcode)
# libmpv + FFmpeg (LGPL-2.1): собрать tools/mpv для macos-arm64, ios-sim-arm64, tvos-sim-arm64 …
# (или скачать артефакты libmpv-<target> из CI) и сделать xcframework:
clients/apple/MPVLGPL/scripts/make-xcframeworks.sh clients/apple/MPVLGPL/Frameworks tools/mpv/out/*os*
clients/apple/AlphaPlayerKit/scripts/make-fixtures.sh /tmp/pa-fixtures      # контрактные MKV (ffmpeg)
clients/apple/AlphaPlayerKit/scripts/make-qa-media.py /tmp/pa-qa-media      # MKV из QA-002
clients/apple/AlphaPlayerKit/scripts/test.sh ios  /tmp/pa-fixtures /tmp/pa-qa-media
clients/apple/AlphaPlayerKit/scripts/test.sh tvos /tmp/pa-fixtures /tmp/pa-qa-media
```

- `MPVEngineContractTests` — 16 случаев `pa_playback::contract::CASES` на `MPVEngine`: Rust-раннер `playerEngineContractRun` вызывает Swift-харнесс (`advance` — реальное время плюс `settle`). Звук `ao=null`, видео `vo=null`, программное декодирование — детерминированно на симуляторах CI.
- `MockEngineRoundTripTests` — mock ядра через те же FFI-трейты: привязки и раннер работают на платформе.
- `SystemIntegrationTests` — хаб событий и Now Playing с командами на mock-движке ядра; кадры mpv в `AVSampleBufferDisplayLayer` и возврат вывода (`vo`) без остановки воспроизведения, освобождение рендерера при закрытии движка.
- `AVPlayerEngineContractTests` — те же 16 случаев на `AVPlayerEngine` с `contract-*.mp4`. Идут вместе с остальными, медиа — те же `PA_PLAYER_FIXTURES`. Случай ждёт в фоновом потоке: AVPlayer сообщает о готовности через главный. `testHEVCTags` — HEVC с меткой `hev1` AVPlayer играет без картинки, движок обязан вернуть ошибку.
- `SubtitleGoldenTests` — ASS, PGS и VobSub своего движка против эталонных кадров mpv (`tools/mpv/tests/subtitles`); `make-fixtures.sh` делает для них файлы и требует DejaVu Sans (`brew install --cask font-dejavu`).
- `SidecarSubtitlesTests`, `AVPlayerSupportTests` — разбор SRT/WebVTT, FourCC → кодек, запись Dolby Vision, id дорожек, правила скорости и громкости; без Apple-фреймворков, идут и в `linux-dev-test.sh`.
- `DolbyVisionConverterTests`, `DolbyVisionMediaTests` — Dolby Vision профиля 7 (PLAY-APL-007): переписанный RPU, оба вида файлов, испорченные данные, время на кадр; файлы рецепта `hdr-dv-p7` через движок. RPU сгенерированы (`pa-hdrmeta rpu`), не из фильмов.
- `MPVMediaTests` — MKV из QA-002 (H.264 Hi10P, HEVC Main10, HDR10, AC-3, E-AC-3, TrueHD, DTS, FLAC 7.1, PGS, VobSub, мультидорожечный `t-multi`) открываются и играют; libmpv собран с `-Dgpl=false`.

Без переменных `PA_PLAYER_FIXTURES` и `PA_QA_MEDIA` медиатесты пропускаются. В CI — job `player` в `.github/workflows/apple-core.yml` (macos-15).

Без Mac: `scripts/linux-dev-test.sh docker` собирает те же исходники и тесты с libmpv дистрибутива в Docker (`swift:6.1-noble`). Это быстрая проверка логики движка, не замена Apple CI: другая версия mpv, не наша LGPL-сборка и без проверки LGPL.

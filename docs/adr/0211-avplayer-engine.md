# ADR-0211: Движок AVPlayer — MP4 и HLS с нативным HDR/DV, свои sidecar-субтитры, Match Content через `AVDisplayManager`

- **Статус:** Предложен
- **Дата:** 2026-12-03
- **Решают:** владелец проекта
- **Связано:** `PLAY-APL-002`; ADR-0003, ADR-0017, ADR-0035, ADR-0180; `PLAY-APL-004` (плагин), `PLAY-APL-009` (AFR), `SRV-010` (remux); `docs/research/02` §2.2, §2.8

## Контекст и проблема

На Apple только системный путь AVFoundation отдаёт на экран Dolby Vision (P5, P8.1), HDR10 и HLG как есть и сам переключает режим телевизора (Match Content). libmpv на Apple только тон-маппит (research/02 §2.2). Ядро уже ставит `EngineKind::AvFoundation` первым в цепочке Auto для MP4/MOV/HLS с кодеками Apple (`pa-playback::caps`). Нужен Swift-движок за тем же контрактом `PlayerEngine` (ADR-0017, ADR-0035), и надо решить, как AVPlayer ложится на контракт там, где он устроен иначе: дорожки, внешние субтитры, громкость, видеоповерхность, режим дисплея.

## Решение

`AVPlayerEngine` в `AlphaPlayerKit` (`EngineKind.avFoundation`):

1. **Очередь и события — как у `MPVEngine`.** Всё состояние на одной последовательной очереди; KVO (`status`, `timeControlStatus`), завершения seek и уведомления (`DidPlayToEndTime`, `FailedToPlayToEndTime`) переходят на неё, устаревшие отбрасываются по номерам поколений. Каждое событие проходит через `engineStateApply`. Плейлист, повтор и `Ended` делает движок: один `AVPlayerItem`, `actionAtItemEnd = .pause`.
2. **Дорожки.** Аудио и субтитры — из групп выбора медиа (`audible`, `legible`): это рендишены HLS и alternate group в MP4. Без группы — дорожки `AVPlayerItem` (включаем одну, иначе AVPlayer смешает все аудио). Id: `a<n>`, `s<n>`, `x<n>` (sidecar). Системные критерии выбора выключены (`appliesMediaSelectionCriteriaAutomatically = false`): дорожки выбирает ядро (LIB-007); субтитры после загрузки выключены. «Без звука» — `isMuted`, громкость в состоянии не меняется.
3. **Внешние субтитры.** В `AVPlayerItem` файл SRT/VTT не добавить. Движок сам разбирает SRT и WebVTT (`SidecarSubtitles`, чистый Swift, тесты и на Linux) и отдаёт текст активной реплики в `setSubtitleTextHandler`; рисует его оверлей плеера (Flutter OSD или SwiftUI). Задержка `setSubtitleDelay` — для них же. ASS/SSA — `Unsupported`: такие файлы играет libmpv (Auto выбирает его, когда в файле ASS). Встроенные WebVTT/tx3g/608 рисует `AVPlayerLayer`.
4. **Громкость без усиления.** Выше 100 % — зажимаем до 100 % и сообщаем применённое значение (контракт это разрешает). Скорость 0,5–2× с коррекцией высоты (`timeDomain`); выше — `Unsupported`.
5. **Видео.** `AVPlayerVideoView` с `AVPlayerLayer` (iOS, tvOS, macOS): нативный HDR/DV/EDR, PiP через `AVPictureInPictureController(playerLayer:)`, видео по AirPlay (`allowsExternalPlayback`). На tvOS вид ставит `window.avDisplayManager.preferredDisplayCriteria = asset.preferredDisplayCriteria` (Match Content; система применяет, только если пользователь включил его в настройках) и снимает при уходе с экрана; приложение вызывает `updateDisplayCriteria()` на событие `Loaded`.
6. **Статистика (PLAY-010).** Кодеки — из FourCC описаний формата в написании FFmpeg; диапазон — из функции переноса (PQ/HLG) и записи `dvcC`/`dvvC` (профиль DV); кадры, битрейт — из `accessLog`; `hw_decoder = videotoolbox`; число остановок буфера — свой счётчик.

## Рассмотренные варианты

- **`AVPlayerViewController`.** Даёт Match Content и PiP «бесплатно», но свой UI и фокус tvOS, не совместимые с общим OSD (ADR-0180). Отклонено; при необходимости его можно использовать в tvOS-приложении поверх того же движка.
- **Внешние субтитры через `AVMutableComposition` или локальный HLS-манифест с WebVTT-рендишеном.** Composition не работает с HLS; свой манифест — лишний сервер и перекодирование SRT → VTT, а стиль всё равно системный. Отклонено: свой оверлей нужен и для ASS/PGS в своём движке (PLAY-APL-005+).
- **`AVPlayer.appliesPreferredDisplayCriteriaAutomatically`.** Не уверены в доступности для `AVPlayerLayer` на всех версиях tvOS; явный `AVDisplayManager` — документированный путь для своих плееров.

## Последствия

- Хорошо: DV/HDR10/HLG и Match Content для remux-HLS нашего сервера и Jellyfin без своего декодера; тот же контракт и тот же контрактный набор, что у `MPVEngine` (MP4-фикстуры в `make-fixtures.sh`).
- Плохо: стиль sidecar-субтитров рисует UI, а встроенных — система (разный вид); нет усиления громкости; ASS/PGS/TrueHD/DTS — только через другие движки (это и так решает Auto).
- **Дополнение 2026-12-17** (первый прогон на Mac, подключение на Apple TV). (а) Контрактный набор проходит целиком и включён в обычный прогон. AVPlayer сообщает о готовности через главный поток, поэтому `settle()` нельзя ждать на нём. (б) HEVC с меткой `hev1` AVPlayer «открывает» со звуком и без картинки, без ошибки; движок проверяет `isPlayable` видеодорожки и отдаёт ошибку, дальше играет libmpv. (в) На Apple TV движок выбирает ядро: `PlayTarget.system_player` (`pa_playback::system_player_is_better`) — только файлы, которые AVPlayer показывает без потерь, а libmpv нет, то есть HDR10, HLG и Dolby Vision в MP4/MOV со звуком Apple и внешними субтитрами SRT/WebVTT. SDR остаётся у libmpv: выигрыша нет, а дорожек и субтитров он понимает больше. Не открылся — тот же файл с того же места играет libmpv. Позже `PlayTarget.system_player` заменил общий порядок движков — [ADR-NNNN](NNNN-apple-auto-engine.md) (PLAY-APL-011).
- **Дополнение 2026-12-30** (HLS со своего сервера). MKV системный проигрыватель не открывает, поэтому для фильма с HDR или Dolby Vision на своём сервере ядро даёт второй адрес, `PlayTarget.system_uri`: HLS с копией видео и звука ([ADR-0196](0196-server-remux.md)) через то же дерево и прокси, что и уменьшенное качество. Его открывает только AVPlayer, остальные движки получают сам файл. Условие — фильм ничего не теряет: remux без перекодирования, не больше одной звуковой дорожки, нет встроенных субтитров. Каталог хранит языки без повторов и без неизвестных, поэтому последнее слово у сервера (API 1.28, `audio_streams` и `subtitle_streams`): лишняя дорожка — отказ, и файл с того же места играет следующий движок. Отклонено: отдавать HLS всегда и терять дорожки; мастер-плейлист со всеми дорожками — это уже работа своего движка, который открывает MKV целиком.
- Не входит: подключение движка в плагин `pa_player_apple` (iPhone, Mac), `ByteSource` → `AVAssetResourceLoader` (PLAY-APL-003), AFR вне Match Content (PLAY-APL-009). Проверка «DV на Apple TV 4K» требует железа.

<!-- SPDX-License-Identifier: MPL-2.0 -->

# Матрица устройств

Где и чем проверен плеер на реальном железе. Список устройств лаборатории и их владельцы — задача QA-011,
общие правила ручных проверок — [testing.md](testing.md) (§7).

Первая таблица — Android-плеер на Media3 (PLAY-AND-010): заполненный stats overlay (модель PLAY-010, ADR-0120) и
ручной чек-лист ниже. Результат прохода — строка в таблице «Результаты» и, если что-то не так, баг в
[docs/qa/bugs.md](../qa/bugs.md). Смежные чек-листы пишут свои результаты сюда же:
[HDR, DV и частота кадров](../qa/android-hdr-afr-checklist.md) (PLAY-AND-005),
[passthrough звука](../qa/android-audio-passthrough-checklist.md) (PLAY-AND-004).

## Устройства Android

| Устройство | Зачем в матрице | Что особенного |
|---|---|---|
| NVIDIA Shield TV (2019) | эталонная ТВ-приставка | DV P5/P7/P8, AI-апскейл, AFR по системной настройке, passthrough TrueHD/DTS-HD |
| Chromecast with Google TV (4K) | самая массовая Google TV | DV P5/P8 без P7 (→ HDR10 базовый слой), AFR только бесшовный (Android 12+) |
| Amazon Fire TV Stick 4K / 4K Max | второй массовый ТВ-стик | Fire OS, свои режимы AFR («Сопоставить частоту кадров»), DV P5/P8 |
| Средний телефон (класс Galaxy A5x / Pixel 6a) | телефонный профиль | экран HDR10 или SDR, без AFR и passthrough, программные декодеры только для редких кодеков |

## Что показывает stats overlay на Media3

Движок Media3 (`Media3Engine.stats()`, `Media3Stats`) заполняет всю модель PLAY-010. Откуда каждое значение:

| Поле | Источник в Media3 | Примечание |
|---|---|---|
| `engine` | `MediaLibraryInfo.VERSION` | «Media3 1.11.1» |
| `container`, `video_codec`, `video_profile` | `Format.containerMimeType`, `sampleMimeType`, `codecs` (RFC 6381) | профиль: High, Main 10, Dolby Vision 8… |
| `video_width/height/fps`, `video_bit_depth` | выбранный видео-`Format`, `ColorInfo.lumaBitdepth` | глубина без `ColorInfo` — по профилю |
| `dynamic_range`, `max_cll`, `max_fall`, `dv_profile` | `ColorInfo.colorTransfer`, `hdrStaticInfo`, DV-профиль из `codecs` | DV 4/9/10 показываются по базовому слою |
| `hw_decoding`, `hw_decoder` | имя декодера из `onVideoDecoderInitialized` | программные: `c2.android.*`, `OMX.google.*`, FFmpeg |
| `dropped_frames` | `onDroppedVideoFrames` | опоздавшие кадры вывода |
| `decoder_dropped_frames` | `DecoderCounters.droppedInputBufferCount` | декодер не успевал; копится через смену декодера |
| `output_width/height/fps` | `Display.Mode` основного дисплея | физический режим, который получает ТВ |
| `output_range` | диапазон потока против HDR-возможностей дисплея | null, пока возможности не известны |
| `afr` | «Частота кадров» + частота дисплея против частоты видео | `switched` — режим сменился после открытия |
| `audio_path`, `audio_passthrough`, `audio_output_channels` | `AudioTrackConfig` из `onAudioTrackInitialized` | что реально открыл `AudioTrack` |
| `bitrate_bps` | битрейт видео + аудио из `Format` | у MKV без тегов битрейта — null |
| `source` | URI элемента: loopback-прокси ядра → `network`, прочий HTTP → `server`, файл → `local` | `live` для живого окна |
| `network_bps` | `DefaultBandwidthMeter.bitrateEstimate` | только не для локальных файлов; до первых байт — оценка Media3 по типу сети |
| `buffered_ms`, `buffer_target_ms` | `bufferedPosition − currentPosition`, `DefaultLoadControl.DEFAULT_MAX_BUFFER_MS` | Media3 держит до 50 с |
| `stalls` | переходы в `STATE_BUFFERING` во время воспроизведения | без старта и перемоток |

Как открыть: в плеере Media3 (`PlayerActivity`) — `OsdBridge.stats()` из Dart; в приложении — оверлей
«Статистика» плеера, когда Media3 станет движком по умолчанию на Android (UI-013).

## Чек-лист (на каждом устройстве)

Файлы — по `id` из [`tools/qa/media/manifest.toml`](../../tools/qa/media/manifest.toml); для сети — те же файлы
на SMB-шаре (через прокси ядра) и на Jellyfin. Ожидания по HDR/AFR и звуку на телевизоре — в смежных чек-листах,
здесь — что видно в stats overlay и что плеер справляется.

- [ ] S1. H.264 1080p локально
  - файл: `v-h264-aac-mp4`
  - ожидаем: `mp4`, `h264` High, 8 бит, `sdr`/`sdr`, аппаратный декодер (`hw_decoding = true`, имя `c2.<вендор>…` или `OMX.<вендор>…`), `source = local`, `network_bps` пусто, `stalls = 0`
- [ ] S2. HEVC Main 10 HDR10 с MaxCLL
  - файл: `hdr-hdr10-hevc-mkv`, `hdr-hdr10-hevc-2160p`
  - ожидаем: `matroska`, `hevc` Main 10, 10 бит, `hdr10`, MaxCLL/MaxFALL как в манифесте; `output_range` = `hdr10` на HDR-ТВ и `sdr` на SDR-экране
- [ ] S3. HLG и HDR10+
  - файл: `hdr-hlg-hevc`, `hdr-hdr10plus-mkv`
  - ожидаем: `hlg`; HDR10+ Media3 по контейнеру не отличает — `hdr10` (ограничение, записать, что показал ТВ)
- [ ] S4. Dolby Vision P5 и P8.1
  - файл: `hdr-dv-p5-mkv`, `hdr-dv-p81-mkv`
  - ожидаем: `dolby_vision5` / `dolby_vision8`, `dv_profile` 5 / 8, профиль «Dolby Vision 5/8»; `output_range` по DV-решению (Chromecast/Shield + DV-ТВ — DV)
- [ ] S5. AV1 и VP9
  - файл: `v-av1-mkv`, `hdr-hdr10-av1`, `v-vp9-webm`
  - ожидаем: на устройствах без аппаратного AV1 — `hw_decoding = false` и честный рост `decoder_dropped_frames` на 4K; на Shield/Chromecast — что есть
- [ ] S6. AFR
  - файл: `afr-23.976`, `afr-25`, `afr-59.94`
  - ожидаем: при «Частота кадров: Авто» `afr = switched` (ТВ был в 60 Гц) или `matched`; `output_fps` = частота ТВ; при «Выкл» — `off`; на телефоне — `unsupported`/`matched`
- [ ] S7. Звук
  - файл: `a-eac3-51`, `a-truehd-51`, `a-pcm-71`
  - ожидаем: с ресивером — `passthrough` и `audio_passthrough = true`; «Всегда декодировать» — `decoded`, `audio_output_channels` 2 или 6; PCM — `lpcm`; `audio_channels` и `audio_sample_rate` как в файле
- [ ] S8. Сеть: SMB через прокси ядра
  - файл: `hdr-hdr10-hevc-2160p` на SMB-шаре (Wi-Fi 5 ГГц и Ethernet)
  - ожидаем: `source = network`, `network_bps` близко к замеру SambaStreamingTest, `buffered_ms` растёт к `buffer_target_ms`; при ограничении скорости ниже битрейта — `stalls` растёт, индикатор «сеть против битрейта» красный
- [ ] S9. Сервер (Jellyfin) без транскода
  - файл: `x-tos-720p`
  - ожидаем: `source = server`, `network_bps` заполнен
- [ ] S10. Монотонность
  - любой файл 10 мин с перемотками
  - ожидаем: `dropped_frames`, `decoder_dropped_frames`, `stalls` только растут; перемотка не увеличивает `stalls`; следующий эпизод плейлиста начинает счётчики с нуля
- [ ] S11. Нагрузка
  - 4K HEVC 10 бит, 30 мин
  - ожидаем: `dropped_frames` не больше 1 на 10 мин на ТВ-приставках; на телефоне записать как есть

## Результаты

Строка на каждый проход: дата, устройство (модель, Android, версия прошивки), сборка приложения, пункты
(✓ — как ожидалось, ✗ — номер бага), заметки (режимы дисплея, декодеры, скорость сети).

| Дата | Устройство | Сборка | S1 | S2 | S3 | S4 | S5 | S6 | S7 | S8 | S9 | S10 | S11 | Заметки |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| — | эмулятор Android 14 x86_64 | автотесты PLAY-AND-010 | — | — | — | — | — | — | — | — | — | — | — | модель заполняется на JVM-тестах `Media3StatsTest`; на эмуляторе только программные декодеры, без HDR и AFR |
| _ждёт_ | NVIDIA Shield TV | | | | | | | | | | | | | |
| _ждёт_ | Chromecast with Google TV | | | | | | | | | | | | | |
| _ждёт_ | Fire TV Stick 4K | | | | | | | | | | | | | |
| _ждёт_ | средний телефон | | | | | | | | | | | | | |

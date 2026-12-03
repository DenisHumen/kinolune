<!-- SPDX-License-Identifier: MPL-2.0 -->
# Фаззинг парсеров (QA-005)

Всё, что приходит извне — имена файлов с чужих шар, плейлисты, ответы
серверов, кадры синхронизации с другого устройства, — разбирается кодом
ядра на Rust. Фаззинг (cargo-fuzz, libFuzzer) кормит эти парсеры
случайно изменёнными входами и ловит паники, переполнения, зависания и
утечки памяти. Основание — 04 §5.3.

## Цели

Крейт `core/fuzz` (свой workspace: libFuzzer требует nightly, основной
workspace остаётся на стабильном Rust).

| Цель | Что разбирает | Код |
|---|---|---|
| `recognition_path` | путь и имя файла: парсер имён, контекст папок | `pa-recognition::parse` |
| `m3u_playlist` | M3U/M3U8-плейлисты и `.strm` по HTTP-ссылке | `pa-vfs-http::parse_m3u`, `parse_strm` |
| `hls_playlist` | HLS master- и media-плейлисты (Twitch usher), перезапись для прокси | `pa-twitch::playback` |
| `sync_frame` | кадры протокола синхронизации; кадр, который декодировался, кодируется и декодируется в то же сообщение | `pa-sync::proto` |
| `webdav_propfind` | ответ `207 Multi-Status` на PROPFIND и разбор href | `pa-vfs-webdav` (фича `fuzzing`) |
| `skip_markers` | метки заставки/титров других программ: EDL, Plex XML/JSON, Jellyfin JSON | `pa-skip::import` |
| `lyrics_text` | текст `.lrc`/`.txt` рядом с треком: BOM, UTF-16, CP1251 | `pa-lyrics::decode_text` |
| `server_range` | заголовок `Range` запросов к файлам, потокам и копиям сервера: отданный диапазон всегда внутри файла | `pa-server` (фича `fuzzing`), `media::parse_range` |
| `server_hls_link` | токен ссылки direct play/HLS и имя части (`index.m3u8`, `init.mp4`, `<n>.m4s`): чужой токен не проходит, у части одно имя | `pa-server::stream::Streams`, `transcode::hls::part` |
| `server_path` | относительный путь файла библиотеки (`..`, абсолютные части, ссылки наружу): найденный файл всегда внутри корня | `pa-server::media::inside` |
| `server_matroska_cues` | индекс ключевых кадров (`Cues`) Matroska-файла библиотеки для remux | `pa-server::transcode::keyframes` |
| `server_probe_json` | JSON `ffprobe` файла библиотеки (теги — из файла) | `pa-server::transcode::probe` |

Чего здесь нет и почему:

- **NFO** — парсера NFO в ядре пока нет (NFO-файлы только распознаются как
  служебные по имени). Цель добавить вместе с парсером.
- **Субтитры** — SRT/ASS/VTT разбирает плеер (libmpv/FFmpeg), не наш код.
- **LRC** — синхронизированный текст разбирается во Flutter
  (`pa_player/lib/src/music/lyrics.dart`), cargo-fuzz к нему неприменим;
  на Rust фаззится декодирование кодировки.
- **SMB** — ответы SMB разбирает libsmb2 (C, LGPL), которую `pa-smb2`
  загружает во время работы; фаззить её — дело апстрима, cargo-fuzz к
  C-библиотеке за `dlopen` не подходит.

## Семена

`core/fuzz/seeds.py` собирает стартовый корпус из тестов: файлы-фикстуры
(`tests/fixtures`, `tests/data`) и строковые литералы тестового кода
каждого парсера, плюс входы из `core/fuzz/regressions/<цель>/`. Корпус
пишется в `core/fuzz/corpus/` (в `.gitignore`).

## Запуск локально

```sh
rustup toolchain install nightly-2026-11-30 --profile minimal
cargo +nightly-2026-11-30 install cargo-fuzz --locked --version 0.13.2
FUZZ_TOOLCHAIN=nightly-2026-11-30 core/fuzz/run.sh 60               # все цели по минуте
FUZZ_TOOLCHAIN=nightly-2026-11-30 core/fuzz/run.sh 1800 sync_frame  # одна цель, 30 минут
```

Падение останавливает прогон; вход лежит в `core/fuzz/artifacts/<цель>/`.
Воспроизвести: `cargo +nightly-2026-11-30 fuzz run --fuzz-dir core/fuzz <цель> <файл>`.

## CI

`.github/workflows/fuzz.yml`:

- **PR**, который трогает фаззящиеся парсеры или сам `core/fuzz`, — каждая
  цель по 60 с от семян из тестов (матрица, цели параллельно).
- **Каждую ночь** — каждая цель по 30 минут от корпуса, который копится в
  кэше Actions (после прогона корпус минимизируется `cargo fuzz cmin`).
- Падение — красная задача и артефакт `fuzz-crash-<цель>` со входом.

## Что делать с найденным

1. Вход — в `core/fuzz/regressions/<цель>/` (он попадёт в семена).
2. Исправление в крейте парсера и **регрессионный тест рядом** с
   минимальным входом (в тесте — ссылка на QA-005).
3. Проверить, что цель проходит этот вход: `cargo fuzz run … <файл>`.

## Найдено при вводе (декабрь 2026)

| Цель | Что | Исправление |
|---|---|---|
| `skip_markers` | `EndTicks` около `u64::MAX` в Jellyfin JSON — переполнение при переводе тиков в миллисекунды | `pa-skip`: сначала деление, тест `huge_jellyfin_ticks_do_not_overflow` |
| `hls_playlist` | огромный `#EXTINF` или `#EXT-X-MEDIA-SEQUENCE` = `u64::MAX` — переполнение при сложении времени и номера сегмента | `pa-twitch`: сложение с насыщением, тест `absurd_numbers_do_not_overflow` |

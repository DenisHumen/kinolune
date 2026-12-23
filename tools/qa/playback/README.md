<!-- SPDX-License-Identifier: MPL-2.0 -->
# Матрица воспроизведения (QA-003)

Каждый образец из [`tools/qa/media`](../media/README.md) играется на каждой платформе и движке. Четыре шага: **открыть** (картинка и звук декодированы, дорожек столько, сколько в файле), **играть** 10 с или до конца файла, **перемотать** назад, **сменить дорожки** (звук и все субтитры). Испорченный файл должен дать ошибку, а не зависнуть.

| Колонка | Чем играет | Где тест |
|---|---|---|
| Linux, Windows · libmpv | наш LGPL-libmpv через `MediaKitEngine`, `vo=null`, `ao=null` — без окна и звука | `pa_player/test/playback_matrix_libmpv_test.dart` |
| Android · Media3 | `Media3Engine` на эмуляторе или устройстве | `clients/android/player/…/PlaybackMatrixTest.kt` |

Как выглядит картинка, HDR и звук на настоящих устройствах, матрица **не** проверяет: это чек-листы (`docs/dev/checklists/`).

## В CI

Workflow [`playback-matrix.yml`](../../../.github/workflows/playback-matrix.yml): каждую ночь и вручную (перед релизом). Таблица — в сводке запуска; красная ячейка роняет задание `Table`.

## У себя

```bash
# Образцы: свой FFmpeg >= 7.1 (`just tests::media`) или контейнер — на Windows и старых дистрибутивах
tools/qa/media/docker.sh ~/pa-media

# libmpv: libmpv.so.2 или libmpv-2.dll из артефакта libmpv.yml
python3 tools/qa/playback/matrix.py libmpv --media ~/pa-media --libmpv <файл библиотеки> --out linux.json
python3 tools/qa/playback/matrix.py libmpv … --only v-h264-aac-mp4     # один образец

# Media3 на подключённом эмуляторе или устройстве
tools/qa/playback/android.sh ~/pa-media android.json -PpaTestJniDir=… -PpaFfmpegExtDir=…

# Таблица из любых результатов
python3 tools/qa/playback/matrix.py report linux.json android.json
```

## Чего движок не умеет

[`known.toml`](known.toml): образец (можно `*`), движок, при желании шаг, и причина. Такая ячейка — ⚠️, а не ❌. Запись, которая больше не нужна, отчёт называет сам — её удаляют. Ошибку, которую можно исправить, сюда не записывают.

Новый образец в `tools/qa/media/manifest.toml` попадает в матрицу сам.

<!-- SPDX-License-Identifier: MPL-2.0 -->

# AlphaAudioKit (MUS-016)

Музыка на Apple в аудиорежиме libmpv — часть MUS-002 для iOS, tvOS и macOS
(исследование 02 §5.2, вариант A; ADR-0024). libmpv и FFmpeg — наши
LGPL-2.1-сборки из `tools/mpv` через пакет [`MPVLGPL`](../MPVLGPL)
(PLAY-APL-013); MPVKit не подключаем.

- `AudioProfile` — тот же профиль, что `AudioProfile` в `pa_player`
  (`clients/flutter/packages/pa_player/lib/src/engine/audio_profile.dart`):
  gapless + prefetch, ReplayGain track/album/auto, pre-amp, защита от
  клиппинга, усиление для файлов без тегов. Поля, значения по умолчанию и
  свойства mpv должны совпадать — при правке одного меняйте и другой.
  Эквалайзера (MUS-015) здесь пока нет.
- `AudioPlayer` — одно ядро mpv без видео; очередь — плейлист самого mpv,
  поэтому стыки между треками без пауз (`gapless-audio`), следующий трек
  декодируется заранее (`prefetch-playlist`). Модуль называется
  `AlphaAudioKit`, чтобы не конфликтовать со сторонней библиотекой AudioKit.

## Тесты

`GaplessTests` — тот же критерий, что `gapless_libmpv_test.dart`: mpv пишет
выход в WAV (`ao=pcm`), тест сравнивает его по сэмплам с неразрезанным
сигналом (длина, смещение каждого трека, ошибка, провалы). WAV-альбом
проверяется всегда; с ffmpeg (`PA_GAPLESS_FFMPEG`) — ещё FLAC, MP3, Opus
и теги ReplayGain. AAC в MP4 пропущен: известная проблема libmpv (MUS-008).

```bash
# macOS (нужны xcframeworks MPVLGPL)
just apple audio-test
# Linux без Mac: libmpv дистрибутива в Docker (не замена Apple CI)
just apple audio-test-linux
```

В CI — job `audiokit` в `.github/workflows/apple-core.yml` (macos-15).

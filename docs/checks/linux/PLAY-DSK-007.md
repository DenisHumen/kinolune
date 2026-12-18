<!-- SPDX-License-Identifier: MPL-2.0 -->
# PLAY-DSK-007 — свойства mpv на тест-сэмплах

- Система: Linux (сервер сборки), наша LGPL-сборка libmpv (tools/mpv, 2026-12-04), ffmpeg из Fedora 45 для сэмплов
- Задача: PLAY-DSK-007
- Дата: 2026-12-18

## Команда
```
PA_LIBMPV_TESTS=1 PA_TEST_FFMPEG=<ffmpeg> LIBMPV_LIBRARY_PATH=<dir>/libmpv.so.2 \
  flutter test test/props_libmpv_test.dart
```

## Результат
Оба теста прошли: субтитры (кто рисует SRT и ASS, переопределение стилей ASS, HDR-яркость, задержка, выключение) и деинтерлейсинг (`auto`, bwdif только на чересстрочных кадрах).

## Не проверено
macOS и Windows (тот же код, другая сборка libmpv).

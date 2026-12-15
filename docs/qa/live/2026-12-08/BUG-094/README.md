<!-- SPDX-License-Identifier: MPL-2.0 -->

# BUG-094: воспроизведение в iOS-сборке (симулятор), 2026-12-08

Сборка `flutter build ios --simulator --debug` (флейвор store) с `Mpv.xcframework` из артефактов
`libmpv-ios-*` (`packaging/app/ios/mpv-frameworks.sh`). Ролик — синтетический `testsrc2` 1280×720,
20 с, H.264 + AAC (синус 440 Гц) + SRT, сделан `ffmpeg` (не медиатека владельца). Файл открыт как
документ: `xcrun simctl openurl <device> file://…/Documents/testsrc-sample.mkv` (канал `app.kinolune/links`).

- `iphone-playback-subtitles.png` — iPhone 17, iOS 26.4: идёт воспроизведение, встроенные SRT-субтитры
  (кириллица через libass), OSD.
- `ipad-playback.png` — iPad Pro 11 (M5), iOS 26.4: воспроизведение, OSD скрыт.

Звук: в логе процесса CoreAudio (`AURemoteIO`) работает всё время воспроизведения и
останавливается в конце файла; на слух не проверялось.

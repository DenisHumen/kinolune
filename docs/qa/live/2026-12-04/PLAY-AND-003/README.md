<!-- SPDX-License-Identifier: MPL-2.0 -->

# PLAY-AND-003 — Media3 поверх ByteSource (живая проверка 2026-12-04, частично)

Эмулятор Android 14 (AOSP x86_64), debug-сборка `main`, «Плеер: Media3 (бета)», Samba-контейнер `pa-test-*`.

- `01-media3-smb-sintel.png` — Sintel 720p (H.264, MKV) в `PlayerActivity` Media3; `CoreDataSource`: «open: in-process (core)»
  (прямой путь без локального прокси). После закрытия место сохранено: 49 с.
- `02-after-smb-restart.png` — Samba остановлена на 25 с во время просмотра и запущена снова: воспроизведение не прерывалось
  (пауза короче буфера), ошибок нет.
- Синтетический 4K-ремукс (HEVC Main10, 40 Мбит/с) декодер эмулятора не берёт (`NO_EXCEEDS_CAPABILITIES`) — ограничение эмулятора.

Не проверено: PLAY-95…PLAY-99 на реальных устройствах, WebDAV в Media3, длинный обрыв и смена пароля.

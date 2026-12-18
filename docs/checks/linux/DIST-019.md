<!-- SPDX-License-Identifier: MPL-2.0 -->
# DIST-019 — аппаратный транскод медиасервера в Kinolune OS

- Система: Kinolune OS на настоящем железе: Intel N100 (или другой Intel с iGPU) и AMD APU
- Сборка: образ ОС из main не старше слияния DIST-019
- Задача: DIST-019
- Кто проверяет: владелец (нужно железо с Intel или AMD; на сервере сборки только NVIDIA)

## Шаги
- [ ] 1. `sudo vainfo --display drm --device /dev/dri/renderD128`: Intel показывает `VAProfileHEVCMain` с `VAEntrypointVLD` и `VAEntrypointEncSlice*` для H.264; AMD — что есть в Mesa Fedora.
- [ ] 2. `sudo journalctl -u alpha-media -b | grep -i -E "hardware|transcod"`: строка о готовом аппаратном методе `vaapi` (нет ошибки «no render node»).
- [ ] 3. В приложении на устройстве без HEVC (например, старый телефон) включить фильм в HEVC: идёт транскод; в журнале `encoder="h264_vaapi"`, загрузка процессора сервера невысокая.
- [ ] 4. На машине без GPU (или с `ALPHA_MEDIA_HWACCEL=off` в `/etc/alpha-media/env`) тот же фильм: сервер честно говорит, что перекодировать нечем (в ОС нет OpenH264), видео с подходящим кодеком играет без транскода.

## Ожидается
Intel: `vainfo` показывает HEVC, сервер транскодирует аппаратно. AMD: декод HEVC и кодирование H.264 только после Mesa «freeworld» (LEGAL-010) — на Mesa Fedora `vainfo` их не покажет.

## Результат
Не проверено.

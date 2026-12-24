<!-- SPDX-License-Identifier: MPL-2.0 -->
# ADR-0270. HDR и Dolby Vision 5 на macOS: слой Metal под прозрачным Flutter, HDR и в окне

- **Статус:** Принят
- **Дата:** 2026-12-23
- **Задача:** PLAY-DSK-003 (часть macOS)
- **Связано:** [ADR-0259](0259-windows-hdr-window-under-the-app.md) (то же для Windows), [ADR-0009](0009-desktop-player-embedding.md), [ADR-0180](0180-apple-flutter-player-plugin.md)

## Контекст

На macOS плеер Flutter показывает видео текстурой media_kit: 8 бит, SDR, старый рендерер mpv. Поэтому HDR-фильм идёт через тон-маппинг, а у Dolby Vision профиля 5 неверные цвета — всё как было на Windows до ADR-0259.

Наша сборка libmpv для macOS уже умеет рисовать в чужой `CAMetalLayer` (`vo=gpu-next`, Vulkan через MoltenVK, наш патч `context_moltenvk`).

## Решение

1. **Видео — слой Metal под видом Flutter в том же окне** (`Runner/VideoLayer.swift`). Вид Flutter теперь лежит внутри общего вида окна; пока слой открыт, фон Flutter прозрачный. Отдельного окна, как на Windows, не нужно: размер, мини-окно и полный экран слой получает вместе с окном.
2. **Общий с Windows код Dart:** тот же канал `app.kinolune/video_window`, тот же вырез в интерфейсе, та же смена вывода на ходу. Отличаются только `gpu-api=vulkan` и `gpu-context=moltenvk`.
3. **HDR — и в окне, не только на весь экран.** macOS сама показывает HDR-слой ярче, а интерфейс рядом оставляет обычным, режим экрана не переключается. Условие одно: экран умеет ярче белого (`maximumPotentialExtendedDynamicRangeColorComponentValue` больше 1). Dolby Vision профиля 5 идёт в слой всегда.
4. **`wantsExtendedDynamicRangeContent` ставится с главного потока.** MoltenVK ставит его из потока libmpv, и система это не подхватывает: слой настроен верно, а яркость остаётся как у SDR. Слой сам переносит значение на главный поток, без ожидания: главный поток может в этот момент ждать libmpv. То же сделано в `MPVMetalLayer` из AlphaPlayerKit (iPhone, iPad).

## Рассмотренные варианты

- **Плагин `pa_player_apple`** (ADR-0180): второй движок Flutter для управления и другой экран плеера. Ради HDR менять весь плеер Mac не нужно.
- **HDR только на весь экран, как на Windows:** на Windows это плата за режим HDR всего монитора, на macOS такого режима нет.
- **Platform view во Flutter** (`AppKitView`): Flutter режет интерфейс над ним на отдельные слои; вырез прозрачного места уже есть и проверен.

## Последствия

- HDR-фильм и Dolby Vision профиля 5 на Mac идут без копирования кадров (`videotoolbox` вместо `videotoolbox-copy`).
- При открытии HDR-фильма вывод меняется с текстуры на слой: картинка на мгновение чёрная.
- Размытие интерфейса поверх такого фильма размывает только пиксели Flutter, как на Windows.
- Обычные SDR-фильмы остаются в текстуре.

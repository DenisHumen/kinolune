<!-- SPDX-License-Identifier: MPL-2.0 -->

# ADR-NNNN: Виджет на Mac читает папку приложения, без App Group

- **Статус:** Предложен
- **Дата:** 2026-12-23
- **Решают:** владелец проекта (мейнтейнер)
- **Связано:** `UI-078`, `UI-040`, `PKG-008`, `PKG-012`; [ADR-0089](0089-macos-app-packaging.md), [ADR-NNNN](NNNN-ios-continue-widget-snapshot.md)

## Контекст и проблема

Виджет «Продолжить просмотр» (UI-040) нужен и на рабочем столе Mac. Extension WidgetKit работает в песочнице, приложение — без неё (ADR-0089), подпись сейчас ad-hoc, позже будет Developer ID (PKG-008). На iPhone снимок лежит в App Group. На Mac группа привязана к команде разработчика, а у подписи ad-hoc команды нет; `containerURL(forSecurityApplicationGroupIdentifier:)` на macOS возвращает адрес и для негодной группы, поэтому ошибку не видно.

## Рассмотренные варианты

1. App Group, как на iPhone; до подписи виджет не работает.
2. Приложение пишет снимок в свою папку, extension читает её по временному исключению песочницы.
3. Локальный сервер в приложении, extension ходит к нему по сети.

## Решение

Выбран **вариант 2**.

- Папка — `~/Library/Application Support/app.kinolune/ContinueWidget`, формат тот же, что на iPhone (`ContinueShared.swift` общий).
- Права extension — песочница и `com.apple.security.temporary-exception.files.home-relative-path.read-only` на одну эту папку, только чтение. Профиль подписи для них не нужен.
- Файл прав один — `packaging/app/macos/entitlements/app.kinolune.ContinueWidget.plist`: его берут Xcode и подпись релиза (PKG-008).
- Правила показа остаются в Dart, как в UI-040: при блокировке папка удаляется.
- Extension требует macOS 14 (рабочий стол, `containerBackground`), приложение — по-прежнему macOS 12.

Вариант 1 отклонён: сейчас не работал бы ни у кого. Вариант 3 отклонён: без запущенного приложения виджет пуст.

## Последствия

- Плюс: одинаково для ad-hoc и Developer ID, без аккаунта разработчика.
- Минус: Mac App Store такие исключения обычно не пропускает; этой сборке нужны App Group и песочница приложения.
- Минус: снимок лежит в обычной папке пользователя, как и сама медиатека.

## Проверка

`macos/RunnerTests/ContinueStoreTests.swift` (папка, постер); запуск виджета системой — `docs/checks/macos/UI-078.md`, пока не проверен.

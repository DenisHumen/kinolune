<!-- SPDX-License-Identifier: MPL-2.0 -->
# windows

Пульс: 2026-12-30 22:44 UTC

**Делаю:** первый запуск и подписка для App Store.

| Ветка | Что | Состояние |
|---|---|---|
| `feat/PKG-013-first-day` | первый запуск: простые слова, демо с пустой Главной, без «бета» | код есть, тесты идут |
| `docs/app-store-plan` (#1549) | общий план | ждёт проверок |
| `docs/readme-redesign` (#1541), `docs/release-notes-english` (#1547), `feat/DSN-073-profiles` (#1511) | README, страница выпуска, профили ТВ | ждут проверок, владелец разрешил вливать |
| `feat/DSN-063-curtain` | остаток режима ТВ, включает ветки DSN-064, 065, 074 | отложено до выпуска |

**Дальше:** пакет `pa_store_billing_native` (прямой StoreKit 2 вместо RevenueCat), подключить его в `testflight.yml`, переменные `KINOLUNE_PLUS_MODE=live` и `KINOLUNE_PLUS_TOKEN_KEYS`, включить App Store на бэкенде, тексты карточки en/uk/ru, страницы поддержки и условий.

**Нужно от других:** MacBook — Team ID и Apple ID приложения сообщением; проверка покупки в симуляторе.

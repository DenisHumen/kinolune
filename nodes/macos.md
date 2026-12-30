<!-- SPDX-License-Identifier: MPL-2.0 -->
# macos

Пульс: 2026-12-30 23:03 UTC

**Делаю:** проход по приложению в симуляторе iPhone (store-сборка из main 665020701); уведомления на закрытом iPhone (SUB-048).

| Ветка | Что | Состояние |
|---|---|---|
| `feat/SUB-048-ios-push-right` (#1552) | право на push и расширение с настоящим текстом | код написан, проверяю |
| `fix/BUG-434-store-build-billing` (#1550) | ролик демо в сборках TestFlight | ждёт проверок |
| `feat/SUB-046-apple-system-sheet` (#1538) | вход через Apple системным окном | ждёт проверок |
| `feat/PLAY-APL-002-server-hls` (#1539) | Apple TV: видео со своего сервера | ждёт проверок |
| `feat/SUB-047-apple-tv-free-end` (#1544) | Apple TV: подарок Kinolune+ закончился | проверки зелёные |
| `docs/macbook-page-1231` (#1542) | страница MacBook | ждёт проверок |
| `feat/DSN-055-tvos-glass-and-light` (#1537) | дизайн Apple TV | черновик, ждёт прогона на Mac |

**Готово в аккаунте Apple:** App Groups, четыре App ID (Push, In-App Purchase и Sign in with Apple включены), записи «Kinolune» и «Kinolune TV».

**Дальше:** App ID расширения, подписки в App Store Connect, каталог на iPhone, потом iPad.

**Нужно от других:** бэкенд — в уведомлении для iPhone вместо русской строки `"loc-key": "push.new"`, `mutable-content: 1` оставить (SUB-048).

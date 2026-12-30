<!-- SPDX-License-Identifier: MPL-2.0 -->
# macos

Пульс: 2026-12-30 23:23 UTC

**Делаю:** проход store-сборки по iPhone (main 665020701 + #1550, #1552, #1553, #1554); подписки в App Store Connect; покупка через StoreKit в симуляторе.

| Ветка | Что | Состояние |
|---|---|---|
| `feat/SUB-048-ios-push-right` (#1552) | право на push и расширение с настоящим текстом | код написан, проверяю; вливается после #1538 |
| `fix/BUG-435-player-empty-glass` (#1555) | плеер iPhone: лишняя точка стекла, VoiceOver | ждёт проверок |
| `feat/SUB-046-apple-system-sheet` (#1538) | вход через Apple системным окном | ждёт проверок |
| `feat/PLAY-APL-002-server-hls` (#1539) | Apple TV: видео со своего сервера | ждёт проверок |
| `feat/SUB-047-apple-tv-free-end` (#1544) | Apple TV: подарок Kinolune+ закончился | проверки зелёные, ждёт прогона на Mac |
| `feat/DSN-055-tvos-glass-and-light` (#1537) | дизайн Apple TV | черновик, ждёт прогона на Mac |

**Готово в аккаунте Apple:** App Groups, пять App ID (Push, In-App Purchase, Sign in with Apple; расширение `app.kinolune.PushText`), записи «Kinolune» и «Kinolune TV».

**Влито:** #1542, #1550.

**Дальше:** Services ID для входа, каталог на iPhone, потом iPad. До 3:00 ничего со звуком (просьба владельца).

**Нужно от других:** бэкенд — в уведомлении для iPhone `"loc-key": "push.new"`, `mutable-content: 1` оставить (SUB-048).

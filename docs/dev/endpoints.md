<!-- SPDX-License-Identifier: MPL-2.0 -->

# Адреса наших сервисов: `kinolune.com` и GitHub Pages (SUB-034)

Решение — [ADR-0226](../adr/0226-domain-kinolune-com-subdomains.md). Домен `kinolune.com` арендован, DNS делегирован, но записей пока нет (2026-12-08): ни `kinolune.com`, ни `api.kinolune.com` не открываются. Поэтому всё, что приложение и сервер читают сейчас, остаётся на GitHub, а адреса на `kinolune.com` лежат в модулях констант и ждут DNS.

## Где лежат адреса

| Язык | Модуль | Что ещё |
|---|---|---|
| Rust (ядро, сервер) | крейт [`pa-endpoints`](../../core/crates/pa-endpoints/src/lib.rs) | `pa-update` (манифесты обновлений) и `pa-remote-config` (зеркала конфига) берут адреса отсюда |
| Flutter | [`lib/endpoints.dart`](../../clients/flutter/app/lib/endpoints.dart) (`KinoluneEndpoints`) | `branding.dart` (оплата Kinolune+ на сайте), `twitch/twitch_embed.dart` (`parent` страницы Twitch) |
| Swift (tvOS) | [`KinoluneSite.swift`](../../clients/apple/TVApp/Sources/Settings/KinoluneSite.swift) (`KinoluneSite`) | `PrivacyPolicyView.swift` (политика конфиденциальности) |

Проверка `tools/ci/check_domain.py` (workflow «Hygiene», job `domain`) падает, если `kinolune.com` встречается в `core/`, `clients/`, `server/` или `distro/` вне этих модулей и их тестов. Markdown и `docs/` не проверяются. Новый адрес добавляется в модуль, а не в код рядом.

Ложных доменов-заглушек (`kinolune.app`, `backend.kinolune.com`) в коде нет: `kinolune.app` в `clients/flutter/app/macos/Runner.xcodeproj` — имя собранного приложения macOS, не домен; его не трогаем.

## Что активно сейчас

| Что | Адрес сейчас (константа) | Адрес на домене (константа) |
|---|---|---|
| Манифесты обновлений `releases.json` + `.minisig` | `https://denishumen.github.io/kinolune/updates` (`UPDATES_BASE`) | `https://update.kinolune.com` (`planned::UPDATE`) |
| Удалённый конфиг | raw `main`, затем Pages (`CONFIG_MIRRORS`) | `https://config.kinolune.com` (`planned::CONFIG`) |
| Сайт, оплата Kinolune+ | `https://denishumen.github.io/kinolune` (`KinoluneEndpoints.site`) | `https://kinolune.com` (`plannedSite`) |
| `parent` встроенного плеера Twitch | `denishumen.github.io` (`pagesHost`) — только origin, который WebView сообщает для страницы, собранной в приложении; ничего не хостится и не запрашивается | — (отдельное решение, сайт не нужен) |
| Документация | ссылки на файлы репозитория | `https://docs.kinolune.com` (`plannedDocs`) |
| Сборки | GitHub Releases | `https://download.kinolune.com` (`plannedDownload`) |
| Репозитории APT/RPM | Pages `/apt`, `/rpm` | не переносятся этой задачей |

Только Kinolune+ (зашиты в приложение, но без подписки не используются): `api.kinolune.com` (`API` / `KinoluneEndpoints.api`, discovery-документ `GET /v1/endpoints`) и `relay.kinolune.com` (`RELAY_DEFAULTS`). Остальные сервисы (`auth`, `push`, `sync`, `stats`) приходят из discovery-документа: `pa_endpoints::Endpoints::from_discovery` принимает только HTTPS на `kinolune.com` и его поддоменах, а чего нет в документе — берёт из кэша или из `Endpoints::fallback()`.

Бесплатные функции не обращаются к `kinolune.com`: без `--dart-define=KINOLUNE_ACCOUNT_URL` у приложения нет клиента бэкенда (`AccountController.fromConfig` → `unavailable`, `plusTokenExchange()` → `null`). Это проверяет `test/endpoints_test.dart`: в этом режиме не создаётся ни одного `HttpClient`.

## Как переключить на домен, когда DNS заработает

Каждое переключение — одна константа и правка теста, который фиксирует «пока на GitHub» (`active_static_hosting_is_still_github` в `pa-endpoints`, `what the app opens today stays on GitHub Pages` в `endpoints_test.dart`):

1. **Обновления.** На `update.kinolune.com` отдаются те же файлы, что на Pages, с тем же путём `/app/{stable,beta}/releases.json` и подписями. Проверить `curl`, что файл и `.minisig` скачиваются и подпись сходится. Затем `UPDATES_BASE = planned::UPDATE`. Подпись не зависит от хоста, поэтому старые сборки продолжают читать Pages — Pages не выключать, пока ими пользуются.
2. **Удалённый конфиг.** Поставить `planned::CONFIG` первым в `CONFIG_MIRRORS`, GitHub оставить запасными: документ подписан, зеркало не может его подменить.
3. **Сайт и оплата.** `KinoluneEndpoints.site = plannedSite`, когда сайт и страница оплаты `/<язык>/plus/checkout/` открываются на `kinolune.com`. Twitch embed от сайта не зависит: страница плеера (и трейлера) собирается в приложении, `parent`/`pagesHost` — только origin для WebView, на сайте для неё ничего не нужно. Перевод `parent` на хост `kinolune.com` — отдельная правка одной константы `twitchEmbedParent`; перед ней проверить, как Twitch проверяет `parent`.
4. **Аккаунт (с `app-v0.1.0-alpha.31`, SUB-040, [порядок](account-release.md)).** Релизные сборки получают `--dart-define=KINOLUNE_ACCOUNT_URL=https://api.kinolune.com` (значение — `KinoluneEndpoints.api`); пустое значение по умолчанию не меняется, чтобы сборки сообщества не ходили к бэкенду.

Схема «сначала домен, потом GitHub» для манифестов обновлений не используется: пока DNS нет, каждый запуск давал бы лишний неудачный запрос, а выигрыша нет. У конфига такой список зеркал уже есть, поэтому там домен просто встаёт первым.

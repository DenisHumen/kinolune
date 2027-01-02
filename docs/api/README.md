# Документация API (DOC-004)

Контракты, которые клиентам, серверу и инструментам сборки нужно читать без исходников. Своих серверов у проекта нет ([ADR-0004](../adr/0004-no-project-servers-local-sync.md)): всё ниже — либо API медиасервера, который пользователь запускает у себя, либо статические файлы в этом репозитории и на GitHub.

| Файл | Что описывает | Источник истины |
|---|---|---|
| [`openapi.json`](openapi.json) | HTTP API медиасервера Kinolune (OpenAPI 3.1, `/api/v1`) | код сервера, генерируется ([ADR-0118](../adr/0118-openapi-contract.md)) |
| [сайт: `/<язык>/api/`](https://denishumen.github.io/kinolune/ru/api/) | всё это в браузере: справочник API сервера, события WebSocket, протокол синхронизации | собирается из этой папки ([`docs/site`](../site/)) |
| [`compat/`](compat/) | замороженные контракты прошлых версий (N-1) | `just server openapi-freeze` |
| [`sync-protocol.md`](sync-protocol.md) | протокол синхронизации устройств: версии, кадры, совместимость | SYNC-002 |
| [`remote-away.md`](remote-away.md) | пульт вне дома: почтовый ящик аккаунта Kinolune+ (SUB-039) | `core/crates/pa-sync/src/lan/service/away.rs`; сервер — наш бэкенд |
| [`join-away.md`](join-away.md) | вход нового устройства в семью вне дома (SUB-043) | `core/crates/pa-sync/src/lan/join_away.rs`; сервер — наш бэкенд |
| [`account-key.md`](account-key.md) | ключи аккаунта у бэкенда: вход нового устройства, пока остальные выключены (SUB-051) | `core/crates/pa-cloud/src/kinolune.rs`; сервер — наш бэкенд |
| [`remote-config.schema.json`](remote-config.schema.json) | подписанный удалённый конфиг `config/remote-config.json` (флаги Twitch, kill-switch'и, ключ релизов) | `core/crates/pa-remote-config/src/model.rs` |
| [`releases.schema.json`](releases.schema.json) | поля ответа GitHub Releases API, которые читает встроенное обновление приложения | `clients/flutter/app/lib/features/updates/releases.dart` |
| [`channels.schema.json`](channels.schema.json) | **черновик** манифеста канала обновлений Kinolune OS | ещё не реализован (SITE-004) |

## HTTP API сервера

`openapi.json` генерируется из `#[utoipa::path]`-обработчиков `server/` — **руками не править**. Новый эндпоинт и перегенерация — по [`server/AGENTS.md`](../../server/AGENTS.md) (`just server openapi`); workflow [`openapi.yml`](../../.github/workflows/openapi.yml) и `rust.yml` проверяют, что файл совпадает с кодом, сервер отвечает по спецификации и замороженные контракты `compat/` не нарушены.

Коротко о текущей версии (`info.version` 1.8):

- **Аутентификация** (SRV-003): `POST /api/v1/auth/setup` (первый администратор), `login` (имя и пароль), `challenge` + `device` (вход привязанного устройства его ключом), `pin` и `GET profiles` (профили на привязанном устройстве), `refresh`, `logout`, `GET me`. Защищённые эндпоинты требуют `Authorization: Bearer <токен>` — PASETO v4.public, живёт 15 минут, продлевается через `/api/v1/auth/refresh`.
- **Пользователи и устройства** (с токеном): `/api/v1/users`, `/api/v1/devices`, приглашение к привязке — `POST /api/v1/pair/invite`, новые устройства того же человека просят доступ — `/api/v1/pair/requests` (SUB-044).
- **Медиа** (SRV-006): `/api/v1/items[/{id}]`, картинки `/api/v1/items/{id}/images/{kind}`, `/api/v1/search`, `/api/v1/libraries`, файлы и субтитры `/api/v1/files/{id}`, `/api/v1/sidecars/{id}`, прогресс `/api/v1/progress[/{key}]`, профиль `/api/v1/profile`.
- **Воспроизведение и поток** (SRV-007, SRV-008, SRV-012): `POST /api/v1/files/{id}/stream` — короткоживущая ссылка прямого воспроизведения (`/api/v1/stream/{token}/{name}`), `POST /api/v1/files/{id}/playback` — как играть файл (прямо или HLS в fMP4 `/api/v1/hls/{token}/{name}`, конец транскода — `DELETE /api/v1/hls/{token}`), оптимизированные копии для загрузки — `/api/v1/files/{id}/optimize`, `/optimized[/{bitrate_kbps}]`.
- **Открытые входы человека** (DIST-052, API 1.32): `sessions` в `GET /api/v1/users` — в скольких приложениях и браузерах он сейчас вошёл.
- **Язык описаний** (BUG-771, API 1.32): `GET /api/v1/system/language` — на каком языке ищутся названия и описания, любому вошедшему; `PUT` — администратору, найденное обновится само.
- **Текст песни** (BUG-811, API 1.33): `GET /api/v1/files/{id}/lyrics` — файл `.lrc`, который лежит рядом с песней; 404, если его нет.
- **Аккаунт владельца на сервере** (SUB-044, API 1.35): `/api/v1/system/account` — вошёл ли сервер в аккаунт Kinolune (`GET`), ответ на вопрос перед входом в семью (`PUT`: `moves`, `agreed`, `alone`), выход (`DELETE`); `POST` и `DELETE /api/v1/system/account/sign-in` — начать вход через Apple или Google (в ответе адрес страницы и короткий код) и отменить его. Только администратору; сеанс и секрет запроса не отдаются. С API 1.36 `lets_in` говорит, подключатся ли новые устройства через аккаунт сами (бывает и когда сервер из аккаунта вышел), `DELETE …/account?close=true` этот вход закрывает, а `GET /api/v1/devices` называет сам сервер в `server_id`.
- **Фильм из приложения на сервер** (SRV-037, API 1.37): `GET|PUT|DELETE /api/v1/libraries/{id}/uploads/{key}?path=&size=` — сколько уже принято, следующая часть (`offset`, до 16 МиБ), отмена. Администратору; только видео, звук и то, что к ним относится. Занятое имя не затирается, нехватка места — 507.
- **Картинка с чужого сайта через свой сервер** (SRV-036, API 1.34): `GET /api/v1/metadata/picture?url=…` — обложка или фон от известной службы описаний; другие адреса не открываются.
- **Предупреждения Kinolune OS** (DIST-073, API 1.38): `GET /api/v1/system/notices` — что система хочет сказать владельцу: диск, место, копии, питание. Слова сразу на трёх языках, `at_ms` растёт, когда стало хуже. Администратору; на другой системе список пуст.
- **Имя сервера** (BUG-761, API 1.31): `GET /api/v1/system/name` — как сервер зовут, любому вошедшему; менять его (`PUT`) может только владелец.
- **Диск в приводе сервера** (PLAY-020, API 1.30): `GET /api/v1/discs` — незащищённый Blu-ray или DVD с тем, что он играет; защищённый диск и аудио-CD только названы. Клипы — `/api/v1/discs/{id}/clips/{name}` с `Range`; место просмотра — обычный прогресс с ключом `file:<id диска>`.
- **Медиатеки для администратора** (SRV-005): `/api/v1/libraries` (добавить, изменить, удалить, `scan`, `status`), обзор папок `/api/v1/folders[/roots]`.
- **Задачи** (SRV-011): `POST /api/v1/jobs` (скан библиотеки), `GET /api/v1/jobs[/{id}]`, `POST /api/v1/jobs/{id}/{pause|resume|cancel|retry}`, `DELETE /api/v1/jobs/{id}`; создавать и управлять — администратор.
- **Семья серверов** (SRV-025): `GET|PUT|DELETE /api/v1/family`, ключ — `GET /api/v1/family/key`.
- **WebSocket:** привязка `GET /api/v1/pair`, синхронизация `GET /api/v1/sync` (протокол — [`sync-protocol.md`](sync-protocol.md)), живые события `GET /api/v1/events` (SRV-011: JSON-кадры `ServerEvent` с полем `type` — `hello`, `job.*`, `scan.progress`, `library.updated`, `discs.changed`, `playback.now`, `server.discovered`, `pair.requests`, `events.lagged`; таблица событий — на странице справочника, раздел «События WebSocket»).
- **Активность сервера** (SRV-019): `GET /api/v1/system/activity` — занят ли сервер (просмотр, запись, сканирование), чтобы агент обновлений ОС отложил перезагрузку. С самой машины сервера (loopback) — без токена, с любой другой — только администратору.
- **Ночное обновление сервера** (SRV-035): `GET|PUT /api/v1/system/night-update` — что принесла последняя ночь и выключатель; администратор. Обновляет таймер самой машины, не сервер.
- **Журнал сервера** (SRV-034): `GET /api/v1/system/log?after=<id>` — последние строки без паролей, ключей, имён и путей; администратор.
- **Нераспознанное** (SRV-034): `GET /api/v1/review`, `POST /api/v1/review/{work}/search`, `PUT /api/v1/review/{work}` — что сервер не узнал, поиск и решение; администратор.
- **Проверка живости:** `/health`, `/healthz` — без токена.
- Ошибки — JSON `{"error": "…"}`. Внутри major-версии API только добавления; клиенты и серверы, чьи major отличаются не больше чем на один, работают вместе (ADR-0118).

Точный список полей и кодов ответа — только в `openapi.json`; этот список — оглавление, при расхождении прав `openapi.json`.

### Просмотр

Справочник генерируется при сборке сайта из `openapi.json` и `sync-protocol.md` ([`docs/site/src/lib/openapi.mjs`](../site/src/lib/openapi.mjs), страницы `docs/site/src/pages/[lang]/api/`): статический HTML без скриптов и без CDN, оформление — токены дизайн-системы. Описания эндпоинтов и полей — на английском (они из doc-комментариев сервера), остальное — на украинском, английском и русском. Сайт публикуется при каждом мерже в `main`, который меняет `docs/api/` или `docs/site/` (workflow `linux-repo.yml`), проверка на PR — `site.yml`: `scripts/check.mjs` роняет сборку на битой ссылке или якоре, в том числе на ссылке на схему, которой нет в `openapi.json`.

Локально (нужен Node.js 22.23 или новее):

```bash
cd docs/site && npm ci && npm run build && npm run check && npm run preview
# затем http://localhost:4321/kinolune/ru/api/
```

Сам JSON — рядом со страницами: `/kinolune/api/openapi.json`, его можно открыть в любом просмотрщике OpenAPI.

## Удалённый конфиг

Формат, правила доверия и подпись — [docs/dev/remote-config.md](../dev/remote-config.md) и [ADR-0039](../adr/0039-remote-config-minisign.md). Схема проверяет только структуру: подпись `remote-config.json.minisig` (minisign) и запрет отката `serial` проверяет приложение. Клиенты игнорируют неизвестные поля, поэтому схема их тоже допускает; неизвестное значение `twitch.player` означает `embed`.

Проверить файл схемой:

```bash
python3 -c 'import json,jsonschema; jsonschema.validate(json.load(open("config/remote-config.json")), json.load(open("docs/api/remote-config.schema.json")))'
```

## Обновления приложения

Отдельного `releases.json` пока нет (PKG-001 открыт). full-сборка приложения (PKG-018, PKG-022, [ADR-0088](../adr/0088-in-app-updates.md)) читает публичный GitHub Releases API: `GET https://api.github.com/repos/DenisHumen/kinolune/releases?per_page=30`, без токена и идентификаторов устройства. Из списка берутся только релизы не-черновики с тегом `app-v<semver>`; канал «стабильные» пропускает пре-релизы. Устанавливается только релиз с `SHA256SUMS` и, если в конфиге есть `updates.release_public_key`, с верной подписью `SHA256SUMS.minisig`. store-сборки обновляет магазин. В CI ответ API подменяет [`release-json.py`](../../packaging/app/update-test/release-json.py).

## Каналы Kinolune OS (черновик)

`channels.schema.json` повторяет манифест из [исследования 05 §4.1](../research/05-nas-linux-distro.md) и [architecture.md](../dev/architecture.md): `version`, `digest`, `rollout`, `min_from`, `notes_url`, `requires_reboot`, `halt`. Он ещё не реализован и не публикуется; формат закрепит SITE-004 (подписанный статический файл на GitHub Pages, не сервер проекта).

## Публикация

Страницы на сайте: <https://denishumen.github.io/kinolune/ru/api/> (а также `/uk/api/`, `/en/api/`) — справочник HTTP API, события WebSocket, протокол синхронизации, JSON-схемы для скачивания. Отдельного шага публикации нет: изменился код сервера → `just server openapi` обновил `openapi.json` → после мержа сайт пересобирается. Поиск по документации и пользовательская документация на сайте — SITE-003.

<!-- SPDX-License-Identifier: MPL-2.0 -->

# Подписанные манифесты на GitHub Pages (SITE-004, PKG-001)

Решение — [ADR-0207](../adr/0207-signed-update-manifests-on-pages.md). Своих серверов нет: клиенты читают статические подписанные файлы с `https://denishumen.github.io/kinolune/`. Адрес задан одной константой `pa_endpoints::UPDATES_BASE`; переход на `update.kinolune.com` после настройки DNS — [endpoints.md](endpoints.md). Pages только копируют готовые пары «файл + `.minisig`», ключей подписи у задачи Pages нет.

| Путь на Pages | Что | Кто подписывает | Ключ для проверки |
|---|---|---|---|
| `/config/remote-config.json` (+ `.minisig`, `minisign.pub`) | Удалённый конфиг: флаги, kill-switch'и, значения Twitch ([remote-config.md](remote-config.md)) | владелец, офлайн | встроенный `PRODUCTION_PUBLIC_KEY` |
| `/updates/app/stable/releases.json` (+ `.minisig`) | Самый новый релиз приложения без суффикса | задача `sign` в `release-app.yml` (окружение `release`) | `updates.release_public_key` из конфига |
| `/updates/app/beta/releases.json` (+ `.minisig`) | Самый новый релиз любого вида | то же | то же |
| `/channels/<ch>.json` | Каналы дистрибутива (DIST-012) — путь зарезервирован | — | — |

CORS: Pages отвечают `Access-Control-Allow-Origin: *`; после каждого развёртывания `linux-repo.yml` проверяет заголовок.

## `releases.json`

Один релиз, пишет `tools/release/release_manifest.py` из `SHA256SUMS` и файлов релиза (пример — [`core/crates/pa-update/testdata/releases.json`](../../core/crates/pa-update/testdata/releases.json); тесты генератора и Rust-клиента сверяются с ним):

```json
{
  "schema": 1, "product": "app", "channel": "beta",
  "version": "0.1.0-alpha.24", "tag": "app-v0.1.0-alpha.24", "prerelease": true,
  "issued_at": "2026-12-03T12:00:00Z",
  "url": "https://github.com/DenisHumen/kinolune/releases/tag/app-v0.1.0-alpha.24",
  "assets": [{ "name": "…AppImage", "sha256": "…", "size": 123, "url": "https://github.com/…/releases/download/…", "flavor": "full" }],
  "compat": {
    "server_api": { "major": 1, "minor": 9, "min_major": 1, "max_major": 2 },
    "sync_protocol": { "version": 2, "min": 1 }
  }
}
```

`flavor` (PKG-014) — вариант сборки, `store` или `full` ([flavors.md](flavors.md)); на GitHub выходят только `full`. Поле есть у каждой сборки и отсутствует у SBOM, архива лицензий и в манифестах, вышедших до PKG-014. Файл незнакомого вида генератор отвергает: сначала его вносят в `BUILDS` или `DOCUMENTS` в `release_manifest.py`.

### Совместимость (`compat`, PKG-001)

Блок пишет генератор из исходников того же коммита, руками его не правят ([ADR-0212](../adr/0212-release-compat-manifest.md)):

| Поле | Откуда | Смысл |
|---|---|---|
| `server_api.major` | `API_MAJOR` в `core/crates/pa-remote/src/lib.rs` (= `server/src/api.rs`, иначе генератор падает) | API сервера, на котором говорит клиент приложения |
| `server_api.minor` | `API_MINOR` в `server/src/api.rs` | минор сервера из того же дерева (справочно) |
| `server_api.min_major`, `max_major` | `major ± 1`, не ниже 1 (ADR-0118) | с какими серверами это приложение работает |
| `sync_protocol.version`, `min` | `PROTOCOL_VERSION` в `pa-sync` и на единицу меньше | синхронизация по LAN и через папку |

Проверка — `pa_update::compat` (чистые функции, после `verify_manifest`):

- **приложение** — `client_advice(свой_диапазон, major_сервера, манифест)`: «совместимы»; «обновите приложение до X» (в манифесте есть более новое приложение, которое говорит с этим сервером; на старую версию не отправляет); «обновите сервер» (сервер старше всех текущих приложений);
- **сервер** — `server_advice(свой_API_MAJOR, манифест)`: «совместимы»; «обновите сервер» (новое приложение его уже не понимает); «сервер новее опубликованных приложений»; «неизвестно» (манифест до PKG-001 без `compat`).

Блок необязательный: манифесты до PKG-001 по-прежнему проходят проверку, `schema` остаётся 1.

Где это работает:

- **Проверка обновлений приложения** (PKG-018/PKG-022, [ADR-0240](../adr/0240-app-update-check-signed-manifest.md)) — `SignedManifestSource` (`clients/flutter/app/lib/features/updates/releases.dart`) → FRB `update_latest_manifest` (`pa-frb`, `app_update.rs`: `compat::fetch_latest` → `verify_manifest`, ключ — `CoreRemoteConfig::release_public_key`). Канал — канал `UpdateController` (сборка с суффиксом — beta). Файл ставится, как и раньше, только после проверки подписанного `SHA256SUMS` того же релиза (лежит рядом с файлами манифеста). Нет ответа — «нет связи»; канал без манифеста (404) — список из `api.github.com`, как до SITE-004 (выбор релиза, установка всё равно только с подписью); манифест отвергнут — «обновлений нет» и предупреждение в журнале, без запасного пути. Описание выпуска — `api.github.com/…/releases/tags/<tag>`, только для показа.
- **Приложение** — экраны «Настройки → Сервер» и настройки найденного сервера: `CoreServerSetupLink.compat` → FRB `server_compat` спрашивает `/health` сервера (без проверки мажора, `pa_remote::probe_unchecked`) и, только если версии API не сходятся, скачивает и проверяет `releases.json` канала (`compat::fetch_latest`; сборка с суффиксом `-…` смотрит канал beta, ключ — встроенный). Строки: «Обновите Kinolune до X», «Обновите сервер», «Сервер устарел: Kinolune X с ним уже не работает» (последнее — из проверки самого сервера). Без сети совет строится по мажорам.
- **Сервер** — `server/src/compat.rs`: при старте и раз в `check_hours` (12 ч) читает `releases.json` своего канала с Pages, проверяет подпись ключом встроенного удалённого конфига и кладёт ответ в поле `compat` ответа `/health` (API 1.12): `advice` (`compatible`, `update_server`, `ahead_of_apps`, `unknown`), `app_version`, `channel`, `checked_ms`; «обновите сервер» ещё и предупреждением в журнале. Ошибка чтения сохраняет прошлый ответ. Настройки — `[updates]`: `compat_check` (вкл.; `ALPHA_MEDIA_COMPAT_CHECK=off`), `channel` (`auto` по умолчанию: стабильный, а пока его нет — бета; `stable`/`beta`), `check_hours`, `manifest_url` (зеркало; подпись читается рядом). Это обычный `GET` двух публичных файлов, о сервере ничего не отправляется.

## Имена артефактов

Каждый файл релиза (кроме `SHA256SUMS`, `releases.json` и их `.minisig`) называется `kinolune-<версия>-<платформа>[-<архитектура>].<расширение>`; генератор отвергает другое имя, так что ночной dry run ловит опечатку до тега.

| Файл | Что |
|---|---|
| `kinolune-<v>-windows-x64-setup.exe` | Windows, установщик |
| `kinolune-<v>-macos-{arm64,x86_64}.dmg` | macOS |
| `kinolune-<v>-{x86_64,aarch64}.AppImage` | Linux, AppImage |
| `kinolune-<v>-linux-{amd64,arm64}.deb`, `kinolune-<v>-linux-{x86_64,aarch64}.rpm` | Linux, пакеты |
| `kinolune-<v>-android-{arm64-v8a,armeabi-v7a}.apk` | Android и Android TV |
| `kinolune-<v>-third-party.tar` | лицензии и исходники LGPL-библиотек (libmpv, FFmpeg, libsmb2) |
| `kinolune-<v>-sbom.spdx.json` | SBOM (SPDX, syft): крейты Rust из `Cargo.lock` и пакеты Dart из `pubspec.lock` приложения — `tools/release/sbom.sh` |
| `SHA256SUMS` + `.minisig` | суммы всех файлов, подпись ключом релизов |
| `releases.json` + `.minisig` | манифест, подпись тем же ключом |

Подписи — minisign (`rsign2`), ключ только в окружении `release` (BUG-047); cosign остаётся для образа ОС (`distro.yml`).

Проверить раскладку локально (без ключа и без сборки) — сделать пустые файлы с этими именами, `sha256sum -- * > SHA256SUMS` и запустить `python3 tools/release/release_manifest.py --version <v> --repo DenisHumen/kinolune --assets <dir> --out releases.json`.

Подпись — `minisign`/`rsign`, prehashed, доверенный комментарий содержит `file:releases.json`. Клиент (`pa_update::manifest::verify_manifest`) сначала проверяет подпись, затем формат; клиент канала `stable` отвергает пред-релизы. Новая `schema` — только вместе с релизом приложения.

## Как публикуется

1. Тег `app-v*` → `release-app.yml`: `assemble` собирает `SHA256SUMS` (и для проверки — `releases.json`, в ночном dry run тоже), `sign` подписывает `SHA256SUMS` и `releases.json`, `publish` прикладывает оба к релизу и без них релиз не создаёт.
2. После релиза (и при изменении `config/remote-config.json*` в `main`) — `linux-repo.yml`: `tools/release/pages_manifests.sh` проверяет подписи и кладёт файлы в артефакт Pages рядом с сайтом и репозиториями `/apt`, `/rpm`.

Проверить руками:

```bash
curl -fsSO https://denishumen.github.io/kinolune/updates/app/beta/releases.json
curl -fsSO https://denishumen.github.io/kinolune/updates/app/beta/releases.json.minisig
minisign -V -P "$(jq -r .updates.release_public_key config/remote-config.json)" -m releases.json
```

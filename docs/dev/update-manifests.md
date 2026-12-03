<!-- SPDX-License-Identifier: MPL-2.0 -->

# Подписанные манифесты на GitHub Pages (SITE-004)

Решение — [ADR-0207](../adr/0207-signed-update-manifests-on-pages.md). Своих серверов нет: клиенты читают статические подписанные файлы с `https://denishumen.github.io/kinolune/`. Pages только копируют готовые пары «файл + `.minisig`», ключей подписи у задачи Pages нет.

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
  "assets": [{ "name": "…AppImage", "sha256": "…", "size": 123, "url": "https://github.com/…/releases/download/…" }]
}
```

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

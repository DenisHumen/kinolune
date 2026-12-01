<!-- SPDX-License-Identifier: MPL-2.0 -->

# ADR-NNNN: Сборки сервера — статический musl-бинарь, образ на Alpine, keyless cosign (SRV-018)

- **Статус:** Предложен
- **Дата:** 2026-12-01
- **Решают:** владелец проекта (поручил решать самому, ADR — для записи), мейнтейнер
- **Связано:** SRV-018, SRV-001, SRV-004, CI-011, SRV-020, SRV-021; [ADR-0004](0004-no-project-servers-local-sync.md), [ADR-0010](0010-nas-os-phase0.md), [ADR-0118](0118-openapi-contract.md); `docs/research/04` §4.4, `docs/research/05` §4.3

## Контекст и проблема

Медиасервер `alpha-media` (крейт `pa-server`) собирался только из исходников. Владельцу нужно запускать его у себя в Docker или службой ОС, а пользователям — скачать готовое. ROADMAP SRV-018: бинарники Linux gnu и musl для x64 и arm64, Docker multi-arch в GHCR с cosign, systemd unit, launchd, служба Windows.

Ограничения: OpenSSL запрещён (`deny.toml`), C-части сервера — только `ring` и встроенный SQLite; нет QEMU для arm64 на нашем сборочном сервере; секрета с ключом cosign в репозитории пока нет.

## Решение

1. **Образ** `ghcr.io/denishumen/kinolune-server` строится из `packaging/server/Dockerfile`: стадия сборки — `rust:<toolchain>-alpine`, бинарь статический (musl, static-pie), рантайм — `alpine` только с `COPY` (без `RUN`), пользователь uid/gid 10001, данные в томе `/var/lib/kinolune-server`, медиа — `/media`. Образ ~30 МБ.
2. **Multi-arch без QEMU:** в CI каждая архитектура собирается нативно на своём раннере (`ubuntu-24.04`, `ubuntu-24.04-arm`), пушится по дайджесту, затем `docker buildx imagetools create` склеивает манифест.
3. **Подпись — keyless cosign** (OIDC GitHub Actions, сертификат Fulcio, запись в Rekor): ключ хранить не нужно, проверка — по identity `…/.github/workflows/server.yml@…`. Ключевая подпись (как у образа ОС, где её требует политика bootc) серверному образу не нужна.
4. **Теги:** `main` → `:edge` и `:sha-<коммит>`; тег `server-v<semver>` → `:<версия>` и `:latest` плюс GitHub Release с бинарниками и `SHA256SUMS`.
5. **Бинарники:** `x86_64`/`aarch64` × `gnu`/`musl`, нативно, без Rust-кэша (собираются с нуля — нет отравления кэша у публикуемых файлов). gnu требует glibc 2.39 (Ubuntu 24.04); для старых систем — musl.
6. **Службы:** systemd — отдельный системный пользователь `kinolune-server` через `sysusers.d` (с группами `video` и `render` для `/dev/dri`), `StateDirectory=kinolune-server` → `/var/lib/kinolune-server`, жёсткая песочница; macOS — launchd-агент пользователя; Windows — обёртка WinSW (MIT), т.к. бинарь — консольная программа без SCM.
7. **mDNS в Docker** требует `network_mode: host`: multicast не проходит через bridge, а фильтр «только домашняя сеть» видит настоящие адреса устройств.

## Рассмотренные варианты

- **distroless/static вместо Alpine** — меньше на ~7 МБ, но без оболочки отладка у пользователя сложнее; Alpine оставляет `sh` для `docker exec`.
- **Кросс-сборка через zig/cargo-zigbuild** — один раннер на всё, но лишняя загрузка инструментов; нативные arm-раннеры бесплатны для публичного репозитория.
- **Ключ cosign в секретах** — нужен владельцу, чтобы его создать и хранить; keyless даёт ту же проверяемость без этого.

## Последствия

- Владелец запускает сервер одной командой `docker compose up -d` (пример — `packaging/server/docker/compose.yaml`) или `systemctl enable --now kinolune-server`.
- Пакет GHCR после первого пуша приватный — владелец один раз делает его публичным (настройки пакета на GitHub).
- Бинарь пока называется `alpha-media` (ADR-0010); переименование — отдельное решение, не трогает образ и юниты, кроме пути.
- Установщик одной командой и мастер в приложении — SRV-020, SRV-021.

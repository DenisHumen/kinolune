<!-- SPDX-License-Identifier: MPL-2.0 -->

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/brand/export/logo/lockup-dark.png">
    <img alt="Kinolune" src="design/brand/export/logo/lockup-light.png" width="420">
  </picture>
</p>

<h3 align="center">Свободный медиаплеер для дома</h3>

<p align="center">Фильмы, сериалы, аниме, музыка и Twitch — на компьютере, телефоне и телевизоре.<br>Ваша медиатека остаётся у вас: всё основное работает локально и бесплатно.</p>

<p align="center">
  <a href="https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true"><img alt="Последний выпуск" src="https://img.shields.io/github/v/release/DenisHumen/kinolune?include_prereleases&amp;label=%D0%B2%D1%8B%D0%BF%D1%83%D1%81%D0%BA&amp;color=8b2942"></a>
  <a href="LICENSE"><img alt="Лицензия MPL-2.0" src="https://img.shields.io/badge/license-MPL--2.0-blue.svg"></a>
  <a href="https://github.com/DenisHumen/kinolune/actions/workflows/rust.yml"><img alt="Rust" src="https://github.com/DenisHumen/kinolune/actions/workflows/rust.yml/badge.svg"></a>
  <a href="https://github.com/DenisHumen/kinolune/actions/workflows/flutter.yml"><img alt="Flutter" src="https://github.com/DenisHumen/kinolune/actions/workflows/flutter.yml/badge.svg"></a>
  <a href="https://github.com/DenisHumen/kinolune/actions/workflows/hygiene.yml"><img alt="Hygiene" src="https://github.com/DenisHumen/kinolune/actions/workflows/hygiene.yml/badge.svg"></a>
  <a href="https://reuse.software/"><img alt="REUSE" src="https://img.shields.io/badge/REUSE-compliant-green"></a>
</p>

<p align="center">
  <a href="https://kinolune.com"><b>kinolune.com</b></a> ·
  <a href="https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true">Скачать</a> ·
  <a href="docs/user/README.md">Руководство</a> ·
  <a href="https://github.com/DenisHumen/kinolune/discussions">Обсуждения</a>
</p>

<p align="center"><b>Русский</b> · <a href="README.en.md">English</a></p>

<p align="center">
  <img alt="Главная Kinolune" src="docs/screenshots/readme/desktop-home.png" width="860">
</p>

## ✨ Возможности

| | |
|---|---|
| 🎬 **Медиатека** | Фильмы, сериалы и аниме распознаются сами — по именам файлов и папок, без ручной разметки. Постеры, описания, актёры, сезоны. |
| ▶️ **Плеер** | Почти любые форматы, 4K и HDR, звук без перекодирования, субтитры, пропуск заставки и титров, «Следующая серия». |
| 📂 **Источники** | Локальные папки, SMB, NFS, WebDAV, облака, Plex, Jellyfin, Emby и свой сервер Kinolune. Устройства в домашней сети находятся сами. |
| 🎵 **Музыка** | mp3, FLAC, ALAC, Opus, DSD; без пауз между треками, тексты песен, миксы. |
| 📺 **Twitch** | Эфиры с чатом, несколько стримов сразу, избранные каналы, записи и архив трансляций. |
| 🔄 **Все устройства** | Продолжить просмотр на любом своём устройстве: прогресс синхронизируется в домашней сети. Профили, детский режим, PIN. |
| 🌍 **Языки** | Интерфейс на украинском, русском и английском. |

## 🖼 Как выглядит

<table>
  <tr>
    <td><img alt="Страница фильма" src="docs/screenshots/readme/desktop-movie-detail.png"></td>
    <td><img alt="Страница сериала" src="docs/screenshots/readme/desktop-show-detail.png"></td>
  </tr>
  <tr>
    <td align="center">Страница фильма</td>
    <td align="center">Страница сериала</td>
  </tr>
  <tr>
    <td><img alt="Музыка" src="docs/screenshots/readme/desktop-music.png"></td>
    <td><img alt="Twitch" src="docs/screenshots/readme/desktop-twitch.png"></td>
  </tr>
  <tr>
    <td align="center">Музыка</td>
    <td align="center">Twitch</td>
  </tr>
</table>

<p align="center"><img alt="Фильмы" src="docs/screenshots/readme/desktop-movies.png" width="860"></p>

<sub>Снимки — с демо-медиатеки: открытые фильмы Blender Foundation (Sintel, Spring, Cosmos Laundromat, Tears of Steel, Big Buck Bunny, Coffee Run, Caminandes), постеры и кадры — © Blender Foundation, [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) и [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), из Wikimedia Commons; остальное нарисовано кодом. Снимки с телефона и Apple TV появятся здесь позже.</sub>

## 🔒 Приватность

Приложение работает у вас: медиатека, история и прогресс хранятся на ваших устройствах, запросы к TMDB и другим сервисам идут прямо с устройства, рекламы и трекинга нет. Подробно — в [политике конфиденциальности](docs/legal/privacy-policy.md).

**Kinolune+** — платная подписка для того, что требует нашего бэкенда: мгновенные уведомления, доступ к своему серверу вне дома через наш ретранслятор, облачная синхронизация и аккаунты. Без подписки эти функции не работают, а всё локальное работает всегда и бесплатно.

## 🧭 Платформы и статус

🚧 **Ранние альфа-версии.** Ошибки возможны — сообщайте о них в [Issues](https://github.com/DenisHumen/kinolune/issues).

| Платформа | Состояние |
|---|---|
| 🐧 Linux (x86_64, ARM64) | альфа: apt, dnf, AppImage, `.tar.gz` |
| 🪟 Windows | альфа: установщик |
| 🍎 macOS (Apple Silicon, Intel) | альфа: `.dmg` |
| 🤖 Android, Android TV | альфа: `.apk` |
| 📱 iPhone, iPad | в разработке |
| 📺 Apple TV | в разработке |
| 🖥 Свой сервер (Docker, systemd) | альфа |
| 💿 Kinolune OS (NAS-дистрибутив) | в планах |

Что сейчас в работе — [docs/STATUS.md](docs/STATUS.md); план — [docs/roadmap/plan.md](docs/roadmap/plan.md), задачи — [docs/tasks/](docs/tasks/); живой прогресс — [ветка `progress`](https://github.com/DenisHumen/kinolune/blob/progress/README.md).

## 📦 Установка

Все сборки — на странице [выпусков приложения](https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true) (самый верхний — последний). Пока это альфа-версии.

**Linux (Ubuntu 24.04+, Debian 13+, Mint 22+)** — репозиторий, дальше обновляется вместе с системой:

```sh
curl -fsSL https://denishumen.github.io/kinolune/apt/kinolune.sources | sudo tee /etc/apt/sources.list.d/kinolune.sources >/dev/null
sudo apt update && sudo apt install kinolune
```

**Linux (Fedora)**:

```sh
curl -fsSL https://denishumen.github.io/kinolune/rpm/kinolune.repo | sudo tee /etc/yum.repos.d/kinolune.repo >/dev/null
sudo dnf install kinolune
```

Команды одинаковы для x86_64 и ARM64. Другие дистрибутивы — AppImage или `.tar.gz` из выпуска. Чтобы во встроенном плеере Twitch (клипы) работало видео, нужны кодеки GStreamer: `sudo apt install gstreamer1.0-libav gstreamer1.0-plugins-bad` (Fedora: `gstreamer1-plugin-libav gstreamer1-plugin-openh264`).

**Windows** — установщик `kinolune-*-windows-x64-setup.exe`, **macOS** — `kinolune-*-macos-arm64.dmg` (Apple Silicon) или `macos-x86_64.dmg` (Intel), **Android и Android TV** — `kinolune-*-android-arm64-v8a.apk` (старые устройства — `armeabi-v7a`). Всё — из [последнего выпуска](https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true). Приложение на Windows, macOS и Linux (AppImage, `.tar.gz`) обновляется само.

## 🏠 Свой сервер (по желанию)

Сервер Kinolune держит медиатеку на одном компьютере или NAS и раздаёт её всем устройствам дома: общий прогресс, транскодирование, «оптимизировать для загрузки». Без него приложение тоже работает — с папками, SMB, NFS, WebDAV и облаками напрямую.

**Docker (Linux amd64 и arm64)** — образ `ghcr.io/denishumen/kinolune-server:latest` всегда указывает на последний выпуск:

```sh
curl -fsSLO https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/docker/compose.yaml
KINOLUNE_MEDIA=/путь/к/медиа docker compose up -d
```

Обновить: `docker compose pull && docker compose up -d`. Логи: `docker compose logs -f`. Ключ секретов сервер хранит в отдельном томе — как его сохранить, см. [packaging/server/README.md](packaging/server/README.md#docker).

**Служба systemd одной командой (Linux)** — скрипт сам берёт последний выпуск сервера, проверяет контрольные суммы и ставит службу с автозапуском:

```sh
curl -fsSL https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/install-server.sh | sudo sh
```

Повторный запуск той же команды — обновление. Удалить службу, сохранив медиатеку и настройки:

```sh
curl -fsSL https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/install-server.sh | sudo sh -s -- --uninstall
```

(`sh -s` читает скрипт из `curl`, а всё после `--` передаётся самому скрипту.) Все параметры: `... | sudo sh -s -- --help`.

Порт сервера — 8487/tcp, поиск в сети — mDNS (5353/udp); по умолчанию сервер доступен только из домашней сети. Подробнее — [docs/user/ru/13-server.md](docs/user/ru/13-server.md).

## 🚀 Как пользоваться

1. Откройте Kinolune и добавьте источник: **Настройки → Источники → Добавить**. Сервер Kinolune, NAS по SMB и Plex/Jellyfin/Emby в домашней сети приложение находит само.
2. Свой сервер настраивается прямо из приложения: найти → стать владельцем → выбрать папки → сканировать.
3. Медиатека распознаётся сама; фильмы, сериалы и аниме появятся на Главной. Прогресс просмотра синхронизируется между вашими устройствами в домашней сети.
4. Twitch — раздел **Стримы**; войти в аккаунт можно в настройках Twitch или с телефона.
5. Доступ к своему серверу вне дома — **Настройки → Сервер → Удалённый доступ** (по умолчанию выключен).

Подробное руководство — [docs/user/](docs/user/README.md).

## 🤝 Участвовать

Pull request'ы приветствуются — см. [CONTRIBUTING](.github/CONTRIBUTING.md) и [кодекс поведения](.github/CODE_OF_CONDUCT.md). AI-агентам — [AGENTS.md](AGENTS.md). Вопросы и идеи — в [Discussions](https://github.com/DenisHumen/kinolune/discussions). Уязвимости — только приватно, см. [SECURITY](.github/SECURITY.md).

Как устроена работа: одна задача — один файл в [`docs/tasks/`](docs/tasks/) и одна ветка `feat/<ID>-…`; взял задачу — сразу открой черновик PR с `[<ID>]` в заголовке. Живые проверки на устройствах — по файлам в [`docs/checks/`](docs/checks/README.md).

<details>
<summary><b>Где что лежит</b></summary>

| Каталог | Что внутри |
|---|---|
| [`core/`](core/) | ядро на Rust: источники, распознавание, медиатека, синхронизация |
| [`clients/`](clients/) | Flutter-приложение и нативные плееры (Android, Apple, десктоп) |
| [`server/`](server/) | медиасервер |
| [`distro/`](distro/) | Kinolune OS — NAS-дистрибутив |
| [`packaging/`](packaging/) | пакеты и установщики |
| [`design/`](design/) | бренд, токены, иконки |
| [`config/`](config/) | подписанный удалённый конфиг |
| [`tools/`](tools/) | сборка библиотек, релизы, QA и тестовые медиа, roadmap |
| [`docs/`](docs/) | документация, ADR, планы, задачи |

</details>

## 📚 Документация

- [docs/user/](docs/user/README.md) — руководство пользователя: установка, источники, распознавание, плеер
- [docs/STRATEGY.md](docs/STRATEGY.md) — стратегия и ключевые решения
- [docs/roadmap/plan.md](docs/roadmap/plan.md) и [docs/tasks/](docs/tasks/) — план и задачи
- [docs/adr/](docs/adr/) — архитектурные решения (ADR)
- [docs/dev/architecture.md](docs/dev/architecture.md) — архитектура для разработчиков
- [docs/research/](docs/research/) — исследования
- [docs/legal/privacy-policy.md](docs/legal/privacy-policy.md) — политика конфиденциальности

## 💜 Поддержать

Площадки для пожертвований ещё подключаются; когда они появятся, ссылки будут здесь и на кнопке **Sponsor**. Уже сейчас очень помогают отчёты об ошибках, примеры неверного распознавания и pull request'ы. А подписка Kinolune+ поддерживает разработку и даёт облачные функции.

## ⚖️ Лицензия

Код — [MPL-2.0](LICENSE). Проект соответствует спецификации [REUSE](https://reuse.software/): лицензия каждого файла указана в его заголовке или в [REUSE.toml](REUSE.toml), тексты лицензий — в [LICENSES/](LICENSES/).

Kinolune не связан с Infuse/Firecore, Plex, Jellyfin, Emby, Twitch, TMDB и другими упомянутыми сервисами; их названия принадлежат владельцам.

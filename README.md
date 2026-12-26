<!-- SPDX-License-Identifier: MPL-2.0 -->

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/brand/export/logo/lockup-dark.png">
    <img alt="Kinolune" src="design/brand/export/logo/lockup-light.png" width="340">
  </picture>
</p>

<p align="center"><b>Домашний медиаплеер, который сам разбирает вашу медиатеку и играет её на всех экранах дома.</b><br>
Бесплатный, с открытым кодом, работает без облака и аккаунта.</p>

<p align="center">
  <a href="https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true">Скачать</a> &nbsp;·&nbsp;
  <a href="https://kinolune.com">kinolune.com</a> &nbsp;·&nbsp;
  <a href="docs/user/README.md">Руководство</a> &nbsp;·&nbsp;
  <a href="README.en.md">English</a>
</p>

<p align="center">
  <a href="https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true"><img alt="release" src="https://img.shields.io/github/v/release/DenisHumen/kinolune?include_prereleases&amp;label=%D0%B2%D1%8B%D0%BF%D1%83%D1%81%D0%BA&amp;color=3a3a3d"></a>
  <a href="LICENSE"><img alt="MPL-2.0" src="https://img.shields.io/badge/license-MPL--2.0-3a3a3d.svg"></a>
  <a href="https://github.com/DenisHumen/kinolune/actions/workflows/flutter.yml"><img alt="Flutter" src="https://github.com/DenisHumen/kinolune/actions/workflows/flutter.yml/badge.svg"></a>
  <a href="https://github.com/DenisHumen/kinolune/actions/workflows/rust.yml"><img alt="Rust" src="https://github.com/DenisHumen/kinolune/actions/workflows/rust.yml/badge.svg"></a>
</p>

<p align="center"><img alt="Главная Kinolune на компьютере" src="docs/screenshots/readme/desktop-home.png" width="900"></p>

## Что он делает

- **Узнаёт фильмы, сериалы и аниме по именам файлов** и сам подтягивает постеры, описания, сезоны и серии. Ничего не нужно переименовывать.
- **Берёт файлы откуда угодно:** папки на компьютере, NAS по SMB и NFS, WebDAV, облака, медиатеки Plex, Jellyfin и Emby.
- **Играет всё, что лежит в медиатеке:** 4K и HDR, внешние и встроенные субтитры, пропуск заставок, продолжение с того же места на другом устройстве.
- **Музыка** — FLAC без пауз между треками, тексты песен.
- **Twitch** — эфиры с чатом и записи, несколько эфиров сразу.
- **Ваши данные остаются у вас:** аккаунт не нужен, рекламы нет, а что вы смотрите, мы не видим. Устройства в доме находят друг друга и делят прогресс просмотра напрямую.
- **Что мы знаем:** раз в день приложение сообщает нам, что оно установлено: платформа, версия и случайное число на один день, [это выключается](docs/user/ru/11-privacy.md). Аккаунт — по желанию, для Kinolune+.

<table>
  <tr>
    <td width="50%"><img alt="Страница фильма" src="docs/screenshots/readme/desktop-movie-detail.png"></td>
    <td width="50%"><img alt="Страница сериала" src="docs/screenshots/readme/desktop-show-detail.png"></td>
  </tr>
  <tr>
    <td width="50%"><img alt="Музыка" src="docs/screenshots/readme/desktop-music.png"></td>
    <td width="50%"><img alt="Twitch" src="docs/screenshots/readme/desktop-twitch.png"></td>
  </tr>
  <tr>
    <td width="50%"><img alt="Главная на Apple TV" src="docs/screenshots/readme/tv-home.png"></td>
    <td width="50%"><img alt="Страница фильма на Apple TV" src="docs/screenshots/readme/tv-movie-detail.png"></td>
  </tr>
  <tr>
    <td width="50%"><img alt="Плеер на Apple TV" src="docs/screenshots/readme/tv-player.png"></td>
    <td width="50%"><img alt="Серия на Apple TV" src="docs/screenshots/readme/tv-episode.png"></td>
  </tr>
</table>

<table>
  <tr>
    <td width="25%"><img alt="Главная на iPhone" src="docs/screenshots/readme/phone-home.png"></td>
    <td width="25%"><img alt="Страница фильма на iPhone" src="docs/screenshots/readme/phone-movie-detail.png"></td>
    <td width="25%"><img alt="Библиотека на iPhone" src="docs/screenshots/readme/phone-library.png"></td>
    <td width="25%"><img alt="Музыка на iPhone" src="docs/screenshots/readme/phone-music.png"></td>
  </tr>
  <tr>
    <td width="25%"><img alt="Главная на Android" src="docs/screenshots/readme/android-home.png"></td>
    <td width="25%"><img alt="Страница фильма на Android" src="docs/screenshots/readme/android-movie-detail.png"></td>
    <td width="25%"><img alt="Библиотека на Android" src="docs/screenshots/readme/android-library.png"></td>
    <td width="25%"><img alt="Музыка на Android" src="docs/screenshots/readme/android-music.png"></td>
  </tr>
</table>

## Скачать

| Где | Как |
|---|---|
| Windows, macOS, Android, Android TV | [последний выпуск](https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true) |
| Linux | apt, dnf или AppImage — [инструкция](docs/user/ru/01-install.md#linux) |
| iPhone, iPad, Apple TV | готовятся |
| Свой сервер | Linux и Mac: `curl -fsSL https://kinolune.com/install.sh \| sh -s -- --docker` — [подробно](docs/user/ru/13-server.md); или [Kinolune OS](docs/user/ru/14-nas-os.md) — система для отдельного компьютера с дисками |

Это ранние альфа-версии: что-то может не работать. Если нашли ошибку, [расскажите о ней](https://github.com/DenisHumen/kinolune/issues).

## Kinolune OS

Kinolune OS — система для домашнего сервера. Её ставят на отдельный компьютер с дисками, и она становится хранилищем медиатеки для всех экранов дома.

- Диски объединяются в пулы по цели: «больше места», «зеркало», «надёжнее».
- Система сама следит за здоровьем дисков и помогает заменить отказавший.
- Обновляется целиком; если что-то пошло не так, возвращается к прошлой версии.
- Настраивается из браузера.

Статус — альфа: [что уже есть и как поставить](docs/user/ru/14-nas-os.md).

## Kinolune+

Всё, что работает у вас дома, бесплатно навсегда. Подписка Kinolune+ нужна только для того, что идёт через наш сервер:

- мгновенные уведомления;
- доступ к своему серверу вне дома;
- синхронизация через облако.

## Участвовать

[Как помочь](.github/CONTRIBUTING.md) · [собрать самому](docs/dev/setup.md) · [задачи](docs/tasks/) · [план и прогресс](docs/roadmap/plan.md) · [обсуждения](https://github.com/DenisHumen/kinolune/discussions) · [устройство проекта](docs/dev/architecture.md) · [правила для AI-агентов](AGENTS.md)

---

<sub>Код — [MPL-2.0](LICENSE), лицензии файлов по [REUSE](https://reuse.software/). На снимках — демо-медиатека с открытыми фильмами © Blender Foundation ([CC BY](https://creativecommons.org/licenses/)). Kinolune не связан с Plex, Jellyfin, Emby, Twitch и TMDB.</sub>

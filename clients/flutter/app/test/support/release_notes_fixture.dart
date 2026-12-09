// SPDX-License-Identifier: MPL-2.0
//
// The release notes of app 0.1.0-alpha.27 as GitHub returns them (the
// download table shortened): Russian «Что нового» and «Исправления», an
// English section, then the generated «Скачать · Download» part. DSN-034
// renders them in the update banner.

import 'package:kinolune/features/updates/releases.dart';

const alpha27Notes = r'''
Kinolune 0.1.0-alpha.27 — redesign v2 «Бордо и графит»

Что нового
- Полный редизайн v2: палитра «Бордо и графит», «жидкое стекло», почти незаметный плывущий свет под экранами.
- Одна умная Главная: большой баннер «Продолжить» и ряды вместо отдельных разделов, «Сейчас в эфире» из Twitch.
- Новые карточки: подъём при наведении, через 3 секунды — стеклянное окошко с описанием, соседние карточки плавно сереют. На телефоне — меню по долгому нажатию.
- Стеклянная навигация: панель вкладок внизу на телефоне, боковая панель на компьютере и планшете, крупный фокус на ТВ.
- Страница фильма и сериала: фон в цвет постера, факты «чипсами», сезоны вкладками. Новая панель управления плеера.
- Настройки v2: короткий список понятных групп, расширенные параметры внутри каждой; ничего не потерялось.
- Twitch, музыка, поиск, сетки медиатеки, аудиокниги, первый запуск, профили, источники, диалоги, листы и уведомления — всё в новом стиле.
- Настройка «Уменьшить прозрачность» (Настройки → Язык и интерфейс → Оформление).
- Удаление медиа из меню приложения, приглашение связать свои устройства на Главной.

Исправления
- Детский профиль открывается без PIN; квадратные обложки помещаются в ряд Главной; существующая медиатека больше не подменяется пустой.

What's new (EN)
- Full v2 redesign: «Bordeaux & graphite» palette, liquid glass, subtle ambient light; one smart Home with a hero and rows; new cards with a 3 s glass preview; glass navigation on every platform; new detail pages and player controls; simpler grouped Settings; Twitch, music, search and library in the new style; a «Reduce transparency» setting.

## Скачать · Download

| | |
|---|---|
| **Windows** 10/11 | [`kinolune-0.1.0-alpha.27-windows-x64-setup.exe`](https://github.com/DenisHumen/kinolune/releases/download/app-v0.1.0-alpha.27/kinolune-0.1.0-alpha.27-windows-x64-setup.exe) |
| **macOS** — Apple M1 и новее · Apple silicon | [`kinolune-0.1.0-alpha.27-macos-arm64.dmg`](https://github.com/DenisHumen/kinolune/releases/download/app-v0.1.0-alpha.27/kinolune-0.1.0-alpha.27-macos-arm64.dmg) |

Дальше приложение обновляется само. · The app updates itself from then on.

<details><summary>Первый запуск · First start</summary>

- **macOS:** приложение пока без нотаризации Apple. Перетащите Kinolune в «Программы», затем правый клик → **Открыть** → **Открыть** (macOS 15+: Настройки → Конфиденциальность и безопасность → **Всё равно открыть**). · Not notarized yet: right-click → **Open** → **Open** (macOS 15+: Privacy & Security → **Open Anyway**).
- **Windows:** установщик без прав администратора. Если SmartScreen предупредит — **Подробнее** → **Выполнить в любом случае**. · No admin rights needed; on SmartScreen click **More info** → **Run anyway**.
- **Linux:** `chmod +x` на AppImage и запуск; .deb/.rpm добавляют репозиторий Kinolune, дальше `apt upgrade` / `dnf upgrade` (README: «Установка на Linux»). · Make the AppImage executable and run it; the .deb/.rpm add the Kinolune repository so `apt upgrade` / `dnf upgrade` bring updates.

</details>

Проверка файлов · Verify: `SHA256SUMS` (подпись minisign · signed), `releases.json` — версии и совместимость · versions and compatibility. SBOM: `kinolune-0.1.0-alpha.27-sbom.spdx.json`. Лицензии и исходники LGPL-библиотек (libmpv, FFmpeg, libsmb2) · Licences and LGPL sources: `kinolune-0.1.0-alpha.27-third-party.tar`. Kinolune — MPL-2.0.
''';

/// The release, as AppRelease.fromGitHub parses it.
final AppRelease alpha27Release = AppRelease.fromGitHub({
  'tag_name': 'app-v0.1.0-alpha.27',
  'name': 'Kinolune 0.1.0-alpha.27',
  'html_url':
      'https://github.com/DenisHumen/kinolune/releases/tag/app-v0.1.0-alpha.27',
  'prerelease': true,
  'body': alpha27Notes,
  'assets': const <Object>[],
})!;

/// app 0.1.0-alpha.26 as GitHub returns it (the download table cut to two
/// rows): list items wrapped onto continuation lines.
const alpha26Notes = r'''
Kinolune 0.1.0-alpha.26

Срочное исправление alpha.25:
- Медиатека снова открывается после обновления с alpha.24 (в alpha.25 изменились комментарии в
  семи уже применённых миграциях базы, и ядро отказывалось открывать базу). Вместе с ней
  возвращается вход в Twitch. Данные не пострадали.
- Базы, созданные на alpha.25, тоже открываются.
- Выпущенные миграции теперь защищены тестом от любых изменений.

Всё остальное — как в alpha.25.

## Скачать · Download

| | |
|---|---|
| **Windows** 10/11 | [`kinolune-0.1.0-alpha.26-windows-x64-setup.exe`](https://github.com/DenisHumen/kinolune/releases/download/app-v0.1.0-alpha.26/kinolune-0.1.0-alpha.26-windows-x64-setup.exe) |
''';

/// app 0.1.0-alpha.23 (only its changelog): a Russian part, then
/// «Kinolune 0.1.0-alpha.23 (English):» with the English one.
const alpha23Notes = r'''
Kinolune 0.1.0-alpha.23

Новое:
- Twitch: наш собственный плеер включается сам. Приложение скачивает подписанную настройку после запуска (BUG-030).
- Twitch: вкладка «Обзор» с категориями и поиском (TWI-034), чат рядом со встроенным плеером (TWI-041), анимированный пузырь отправленного сообщения (TWI-039).
- Twitch: кнопка «Записать» эфир (TWI-035), клип из приложения (TWI-040), подписка на канал через приложение или браузер Twitch (TWI-033).
- Twitch: архив стримов как сериал — стример → игра → части по порядку (TWI-026).
- Плеер: таймер сна и вопрос «Вы ещё смотрите?» (PLAY-022).
- Плеер: Blu-ray, DVD и образы .iso играют сами — основной фильм, все дорожки, главы, ракурсы, «Дополнительно» (PLAY-017).
- Медиатека: файл, который копируется на сервер, сразу виден на всех устройствах серой карточкой с живым прогрессом (LIB-028).
- Сериалы и аниме: дата и обратный отсчёт до следующей серии, карточка невышедшей серии (UI-057); серии сезона в одном ряду (UI-055).
- Linux: сборки для ARM (aarch64): AppImage, .deb, .rpm (PKG-026).

Kinolune OS (дистрибутив):
- Установщик в полноэкранном режиме (DIST-006) с прогрессом каждого шага, скоростью и оставшимся временем (DIST-034).
- Samba: общие папки «Media», личные папки пользователей, Time Machine; пользователи и firewall через админку (DIST-018).
- Веб-интерфейс админки (DIST-014), снимки /var и откат состояния (DIST-010).

Kinolune 0.1.0-alpha.23 (English):
- Twitch: our own player turns on by itself (signed config is fetched after start), browse tab, chat beside the embed, record live, clips, follow, stream archive as a series.
- Player: sleep timer and "Are you still watching?"; Blu-ray, DVD and .iso play by themselves.
- Library: a file being copied to the server shows up on every device as a grey card with live progress.
- Shows and anime: next episode date and countdown.
- Linux arm64 builds.
- Kinolune OS: installer with per-step progress, Samba with per-user folders, admin web UI, /var snapshots.
''';

/// app 0.1.0-alpha.22 (only its changelog): every line in both languages,
/// «RU · EN».
const alpha22Notes = r'''
Kinolune 0.1.0-alpha.22

- **Twitch на Linux под Wayland играет** вместо чёрного экрана (BUG-028). · **Twitch plays on Linux under Wayland** instead of a black player.
- **Общая длительность и «осталось»** у фильма, сезона и всего сериала (UI-056). · **Total runtime and time left** for movies, seasons and whole series.
- **Аватар и имя аккаунта Twitch** в приложении и в профиле (TWI-032). · **Your Twitch avatar and name** in the app.
- **Фильм с точным оригинальным названием** и годом, отличающимся на 1–2, распознаётся сам (BUG-023); в окне проверки причина показывает совпадение названия и штраф за год отдельно (META-036). · **Exact original titles** with a 1–2 year gap are matched automatically; the review reason shows title match and year penalty separately.
- **Диагностический отчёт** говорит, куда сохранён, даёт открыть папку, пишет полную версию и Windows 11 (BUG-024). · **Diagnostic report** shows where it was saved and opens the folder.
- **Плеер больше не падает при перемотке** с включённой экранной читалкой (BUG-015). · **No crash on seek** with screen readers.
- Шаблоны GitHub Discussions на трёх языках, документация API, задачи для новичков из ROADMAP. · GitHub Discussions templates, API docs, good first issues.

- Чат записей Twitch и нативный плеер Twitch включаются после подписи нового конфига. · Twitch VOD chat and the native Twitch player turn on once the new config is signed.
''';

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

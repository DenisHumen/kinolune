<!-- SPDX-License-Identifier: MPL-2.0 -->

# Бренд Kinolune

Краткий брендбук. Рабочее имя продукта — **Kinolune** (ADR-0011, DEC-004). Пока товарные знаки не проверены вручную, имя в UI задаётся одной константой, а репозиторий и пакеты не переименовываются.

**Текущий знак — логотип v3 «Стеклянная луна»** (DSN-058, выбор владельца 2026-12-23): полумесяц и скруглённая кнопка «плей» из прозрачного чёрного стекла с тонким радужным краем. Из него собраны иконки всех приложений и пакетов, страницы сервера, Kinolune OS и первый экран программы. Мастер, рисунки по размерам и правила — в [`v3/README.md`](v3/README.md).

История: [v2 «Стеклянный полумесяц»](v2/README.md) (DSN-027, 2026-12-02 — 2026-12-23) и [v1](v1/) (DSN-006). Из v1 остались бледные водяные знаки в `../placeholders/`.

![Мастер v3](v3/master/glass-black-2048.webp)

## Идея знака

«Кино» + «lune» (луна): полумесяц держит кнопку «плей», как экран, который светится вечером в тёмной комнате. Стекло чёрное и чистое, форму рисует свет: белая дуга внутри серпа с холодным и тёплым краем.

- **Плитка:** скругление с непрерывной кривизной (squircle), как у иконок Apple. Почти чёрное поле, свет сверху слева, лёгкое сияние в чаше луны.
- **Слои** для параллакса tvOS, Icon Composer и adaptive-иконки: фон, луна, «плей».
- **Виды:** основной, тёмный, tinted (только серые, красит система).
- **У каждого размера свой рисунок:** от стекла на 512 px до плоского серебряного знака на 16 px.
- **Плоский знак** одной заливкой: тематическая иконка Android 13+, уведомления, symbolic Linux, терминал.

## Цвета (палитра «Оникс»)

| Роль | Цвет | Где в знаке |
|---|---|---|
| `bg` | `#08080A` | первый экран программы, заставка Android, баннеры |
| поле плитки | `#2A2A30` → `#121215` → `#060608` | фон иконки |
| стекло | `#050506` | тело луны и кнопки |
| край и дуга | белый, `#8FC4FF` → `#FFC98F` по краям | свет |
| серебро | `#C9CFDA` → `#767E8E` | мелкие размеры |
| `text` / чернила | `#F4F4F5` / `#1A1A1B` | словесный знак на тёмном и на светлом |
| загрузка ОС | `#000000` | [решение по ОС](../../docs/design/os-v3/DECISION.md) |

## Шрифт и словесный знак

Словесный знак — **Inter Display SemiBold** (OFL-1.1), трекинг −1 %, переведён в кривые скриптом [`../scripts/brand-wordmark.mjs`](../scripts/brand-wordmark.mjs) в [`src/wordmark.svg`](src/wordmark.svg) — от установленных шрифтов ничего не зависит. Он общий для всех версий знака. Локап — плитка иконки + словесный знак (как в App Store), а не голый знак перед словом.

## Правила использования

- Знак, плитку и словесный знак не растягивать, не поворачивать, не перекрашивать в произвольные цвета, не добавлять обводки и тени поверх собственных.
- Охранное поле вокруг плитки или знака — не меньше ¼ его высоты.
- Минимальный размер: иконка — 16 px (только из мастера 16–32 px, не уменьшением большой); локап — 96 px по ширине.
- На тёмном фоне — `lockup-dark`, на светлом — `lockup-light`; голый знак — `mark` на тёмном, `mark-on-light` на светлом. На фото и арте — только на затемнении (`../placeholders/` → `scrim/*`).
- Монохромный вариант — одна заливка, луна и «плей» одним цветом.
- Чужие логотипы рядом со знаком (Plex, Jellyfin, Twitch и т. п.) — только по их brand guidelines (DSN-007). Ассеты Apple (SF Symbols, шаблоны иконок), Infuse/Firecore, Dolby, DTS, Fedora не используем: всё нарисовано с нуля кодом.

## Файлы

```
brand/
├── src/wordmark.svg       # словесный знак в кривых
├── v3/                    # ТЕКУЩИЙ логотип (DSN-058): исходники, мастер, рисунки по размерам, parts/
├── export/                # файлы всех систем — генерирует brand-build-v3.mjs, руками не править
│   ├── app/               # знак и первый экран внутри приложения: glass, glass-light, start, line (1x, 2x, 3x)
│   ├── apple/ios/         # AppIcon.appiconset (светлый, тёмный, tinted), LaunchImage.imageset
│   ├── apple/icon-composer/Kinolune.icon/   # бандл Icon Composer: слои луны и кнопки
│   ├── apple/macos/       # AppIcon.iconset 16…512 @1x/@2x (`iconutil -c icns` на Mac)
│   ├── apple/tvos/        # Assets.xcassets: слои Back/Middle/Front и Top Shelf
│   ├── android/res/       # mipmap-* (adaptive, round, monochrome), drawable-*: tv_banner, launch_mark, ic_stat_kinolune
│   ├── android/play-store-512.png
│   ├── linux/             # icons/hicolor/{16…512, scalable, symbolic}, .desktop, AppStream metainfo
│   ├── windows/           # app.ico (16, 20, 24, 32, 40, 48, 64, 96, 128, 256), installer/*.bmp, msix/
│   ├── web/               # favicon.svg, favicon.ico, icon-192/512, maskable-512, apple-touch-icon
│   ├── container/         # avatar-512.png, avatar-1024.png (Docker Hub, GHCR)
│   ├── logo/              # mark, mark-on-light, mark-glass, monochrome, lockup-dark/light, social-preview.png
│   ├── os/plymouth/       # загрузка Kinolune OS: знак, 24 кадра света, полоса; ×1 и ×2
│   └── empty-states/      # иллюстрации пустых состояний {dark,light}, preview.png
├── v2/                    # история: «Стеклянный полумесяц» и «Лунный проектор» (DSN-027)
└── v1/                    # история (DSN-006)
```

Где лежат копии (обновляет `npm run brand:apply`, CI сверяет `brand:apply:check`):

| Куда | Что |
|---|---|
| `clients/flutter/app/android/app/src/main/res/` | иконки, баннер ТВ, знак первого экрана, значок уведомлений |
| `clients/flutter/app/ios/Runner/Assets.xcassets/` | иконка и картинка запуска |
| `clients/flutter/app/macos/Runner/Assets.xcassets/AppIcon.appiconset/` | `app_icon_16…1024.png` |
| `clients/flutter/app/windows/runner/resources/app_icon.ico` | иконка программы и установщика |
| `clients/flutter/app/assets/brand/`, `assets/empty-states/` | знак (`KinoluneLogo`), первый экран (`StartScreen`), пустые состояния |
| `clients/apple/TVApp/Resources/Assets.xcassets/` | иконка и Top Shelf tvOS |
| `packaging/app/linux/` | hicolor, scalable, symbolic, metainfo для AppImage, deb и rpm |
| `packaging/app/windows/images/` | картинки установщика (`kinolune.iss`) |
| `server/web/icon.svg`, `distro/admin/internal/webui/static/icon.svg` | страницы сервера и веб-управления ОС |
| `distro/rootfs/usr/share/`, `distro/branding/plymouth/` | иконки, логотип терминала, тема загрузки — своим скриптом `distro/branding/sync-assets.sh` |

Без копий, по путям в `export/`: README (`logo/lockup-*.png`), сайт документации (`docs/site/scripts/sync-assets.mjs`), метка образа сервера `io.artifacthub.package.logo-url`.

## Как пересобрать

```bash
cd design
npm ci                       # один раз
git lfs pull --include "design/brand/v3/parts/**"
npm run brand:v3:export      # → brand/export
npm run brand:apply          # копии в приложениях и пакетах
npm run check                # CI: токены, иконки, «экспорт и копии не устарели»
```

`just design brand` делает всё сразу (и плейсхолдеры v1). Рисунок стекла меняется только после `brand:v3:render` (Chrome и видеокарта), см. [`v3/README.md`](v3/README.md#как-пересобрать). Экспорт лежит в обычном git, не в LFS (≈ 13 МиБ): он нужен сборкам без `git lfs pull`.

Словесный знак меняется редко: возьмите `extras/ttf/InterDisplay-SemiBold.ttf` из закреплённого архива Inter 4.1 (`../fonts/fonts.lock.json`, SHA-256 сверяется) и запустите `just design brand-wordmark <путь к ttf>`, затем `just design brand`.

## Что ещё не сделано

- Бандл `apple/icon-composer/Kinolune.icon` собран без Mac и ещё не открывался в Icon Composer. Проверка и выбор «наше стекло или системное» — `docs/checks/ios/DSN-058.md`.
- Проверка на настоящих устройствах — `docs/checks/*/DSN-058.md`. Поиск похожих знаков не проводился, см. [`v3/README.md`](v3/README.md#похожие-знаки).
- Пакета MSIX ещё нет: ассеты и фрагмент манифеста готовы, `Package.appxmanifest` и сборка — в задаче упаковки для Microsoft Store. В metainfo нет `<releases>`: их добавит релизный скрипт, когда пакеты пойдут во Flathub.
- ID `app.kinolune` из двух частей: `appstreamcli validate` предупреждает (`cid-desktopapp-is-not-rdns`). Смена ID трогает Android applicationId, GTK id и `.desktop` — решение владельца.
- Тема загрузки готова, но в образе ОС нет plymouth: подключение — DIST-037.
- Плейсхолдеры арта (`../placeholders/`, `BrandPlaceholder` в приложении) пока несут бледный водяной знак v1 и холодный фон v1 — их перекрашивает редизайн на палитру v2.
- Аватары Docker Hub и GHCR (`export/container/`) и картинку превью ссылок репозитория (`export/logo/social-preview.png`) загружает владелец вручную.

<!-- SPDX-License-Identifier: MPL-2.0 -->

# Бренд Kinolune

Краткий брендбук. Рабочее имя продукта — **Kinolune** (ADR-0011, DEC-004). Пока товарные знаки не проверены вручную, имя в UI задаётся одной константой, а репозиторий и пакеты не переименовываются.

> **Новый логотип — v3 «Стеклянная луна»** (DSN-058, выбор владельца 2026-12-23): мастер, размеры и плоский знак — в [`v3/README.md`](v3/README.md). Иконки приложений пока собираются из v2, описанного ниже; замена идёт в той же задаче.

**Текущий знак — логотип v2 «Стеклянный полумесяц»** (DSN-027). Владелец выбрал его 2026-12-02 из двух финалистов (PR #513); все иконки приложений, пакетов и контейнера сервера собраны из него. Второй финалист, «Лунный проектор» (`v2/cinema-light/`), остаётся запасным знаком для промо, сайта и заставок; для иконок приложения он не используется. Знак v1 (DSN-006) лежит в [`v1/`](v1/) как история; из него пока собраны только иконки ОС (`distro/`), их переведут на v2 отдельным проходом вместе с логотипом fastfetch.

![Превью знака v2: все виды, размеры, слои](v2/glass-crescent/preview.png)

## Идея знака

«Кино» + «lune» (луна): **полумесяц из матового жидкого стекла держит сплошную кнопку «плей»**, как экран, который светится вечером в тёмной комнате. Свет падает сверху слева, поле идёт от бордо к графиту. Подробно о построении и о том, что поправили после первого тура, — [`v2/glass-crescent/notes.md`](v2/glass-crescent/notes.md).

- **Плитка:** скругление с непрерывной кривизной (squircle), как у иконок Apple: радиус 22,37 % стороны, сглаживание угла 60 %. Это не обычный `rx`.
- **Сетка 1024.** Луна — круг r 318 минус круг r 258; «плей» — равносторонний треугольник со скруглёнными углами. Пара центрируется по оптическому центру.
- **Три слоя:** фон, стекло (полупрозрачный полумесяц), глиф («плей»). Из них собираются Liquid Glass / Icon Composer, параллакс tvOS и adaptive-иконка Android.
- **Виды:** основной (светлый в терминах iOS), тёмный, tinted (только серые, тонирует система). Для 16–32 px у каждого вида свой мастер без размытий и бликов: луна толще, зазор до «плея» больше.
- **Символ** одной заливкой (`monochrome.svg`): тематическая иконка Android 13+, symbolic Linux, монохромные виджеты.

## Цвета (палитра v2 «Бордо и графит»)

Знак построен на палитре [`docs/design/palette-v2.md`](../../docs/design/palette-v2.md). Ни кислотных, ни холодных цветов; градиенты очень мягкие, против полос — лёгкое зерно.

| Роль | Цвет | Где в знаке |
|---|---|---|
| `bg` | `#161214` | низ поля иконки, фон баннера TV, Top Shelf, заставка Android |
| бордо (производный) | `#5C2333` → `#381722` | верх и середина поля |
| `accent` | `#C27580` | кнопка «плей» (`#F6CBD0` → `#DE96A1` → `#B9606E`) и свет «лампы» |
| `accent2` | `#C8B6A6` | стеклянный полумесяц (`#FFF4EA` 58 % → `#C8B6A6` 14 %) |
| `text` | `#EFE6E6` | словесный знак на тёмном |
| чернила | `#1E1619` | словесный знак на светлом |

Контраст на 16 px (WCAG): луна к полю ≈ 10,9:1, «плей» к полю ≈ 7,7:1. Таблица цветов всех трёх видов — в [`notes.md`](v2/glass-crescent/notes.md#цвета). Акцент интерфейса пока прежний (`color.lune.*` в токенах); переход UI на палитру v2 — задача редизайна (DSN-017 и далее), а не этой.

## Шрифт и словесный знак

Словесный знак — **Inter Display SemiBold** (OFL-1.1), трекинг −1 %, переведён в кривые скриптом [`../scripts/brand-wordmark.mjs`](../scripts/brand-wordmark.mjs) в [`src/wordmark.svg`](src/wordmark.svg) — от установленных шрифтов ничего не зависит. Он общий для v1 и v2. Локап v2 — плитка иконки + словесный знак (как в App Store), а не голый знак перед словом.

## Правила использования

- Знак, плитку и словесный знак не растягивать, не поворачивать, не перекрашивать в произвольные цвета, не добавлять обводки и тени поверх собственных.
- Охранное поле вокруг плитки или знака — не меньше ¼ его высоты.
- Минимальный размер: иконка — 16 px (только из мастера 16–32 px, не уменьшением большой); локап — 96 px по ширине.
- На тёмном фоне — `lockup-dark`, на светлом — `lockup-light`; голый знак — `mark` на тёмном, `mark-on-light` на светлом. На фото и арте — только на затемнении (`../placeholders/` → `scrim/*`).
- Монохромный вариант — одна заливка, луна и «плей» одним цветом.
- Запасной знак «Лунный проектор» — только промо, сайт и заставки; рядом с иконкой приложения не ставить.
- Чужие логотипы рядом со знаком (Plex, Jellyfin, Twitch и т. п.) — только по их brand guidelines (DSN-007). Ассеты Apple (SF Symbols, шаблоны иконок), Infuse/Firecore, Dolby, DTS, Fedora не используем: всё нарисовано с нуля кодом.

## Файлы

```
brand/
├── src/wordmark.svg       # словесный знак в кривых (общий для v1 и v2)
├── v2/                    # логотип v2 (DSN-027), подробно — v2/README.md
│   ├── src/               # исходники (правятся руками): common.mjs, glass-crescent.mjs, cinema-light.mjs
│   ├── glass-crescent/    # ТЕКУЩИЙ знак: SVG видов, слои, mark, monochrome, lockup, png/, preview.png, notes.md
│   ├── cinema-light/      # запасной знак (промо, сайт, заставки)
│   └── board.png          # сравнение двух финалистов
├── export/                # иконки всех платформ из glass-crescent — генерирует brand-build-v2.mjs, руками не править
│   ├── apple/ios/         # AppIcon.appiconset: 1024 светлый, тёмный, tinted + Contents.json
│   ├── apple/icon-composer/{light,dark,tinted}/   # background, glass, glyph (SVG + PNG 1024) с запечённым стеклом
│   ├── apple/icon-composer/Kinolune.icon/          # бандл Icon Composer (Liquid Glass): плоские слои, стекло рисует система
│   ├── apple/macos/       # AppIcon.iconset 16…512 @1x/@2x (`iconutil -c icns` на Mac)
│   ├── apple/tvos/        # Assets.xcassets: App Icon & Top Shelf Image.brandassets (слои Back/Middle/Front)
│   ├── android/res/       # mipmap-*/ic_launcher{,_round,_foreground,_background,_monochrome}.png,
│   │                      # mipmap-anydpi-v26/*.xml (adaptive + themed), drawable-xhdpi/tv_banner.png
│   ├── android/play-store-512.png
│   ├── linux/             # icons/hicolor/{16…512, scalable, symbolic}/apps/app.kinolune.*, app.kinolune.desktop,
│   │                      # app.kinolune.metainfo.xml (AppStream: ru/en/uk, скриншоты, цвета branding)
│   ├── windows/app.ico    # 16, 24, 32, 48, 64, 256
│   ├── windows/msix/      # Assets/ (Square44 scale-100…400 + targetsize, Square150, Wide310, StoreLogo), VisualElements.xml
│   ├── web/               # favicon.svg, favicon.ico, icon-192/512, maskable-512, apple-touch-icon
│   ├── container/         # avatar.svg, avatar-512.png, avatar-1024.png (Docker Hub, GHCR)
│   ├── logo/              # mark, mark-on-light, monochrome, lockup-dark/light (SVG + PNG)
│   └── empty-states/      # иллюстрации пустых состояний: {dark,light}/{library,sources,search,watchlist,offline,music}.svg, preview.png
└── v1/                    # знак v1 (DSN-006), история; только иконки ОС в distro/
    ├── src/mark.svg
    ├── export/            # генерирует brand-build.mjs
    └── preview.png
```

Где лежат копии (их обновляет `npm run brand:apply`, CI сверяет `brand:apply:check`):

| Куда | Что |
|---|---|
| `clients/flutter/app/android/app/src/main/res/` | mipmap-иконки (adaptive + themed), `tv_banner`; цвет заставки `ic_launcher_background` = `bg` |
| `clients/flutter/app/macos/Runner/Assets.xcassets/AppIcon.appiconset/` | `app_icon_16…1024.png` из `apple/macos` |
| `clients/flutter/app/windows/runner/resources/app_icon.ico` | `windows/app.ico` (он же иконка установщика) |
| `clients/flutter/app/assets/brand/mark.svg` | `logo/mark.svg` — знак в `KinoluneLogo` (боковая панель, «О программе», первый запуск) |
| `clients/apple/TVApp/Resources/Assets.xcassets/` | `apple/tvos/Assets.xcassets` (иконка и Top Shelf tvOS) |
| `packaging/app/linux/icons/`, `packaging/app/linux/app.kinolune.svg` | hicolor PNG, scalable и symbolic для AppImage, deb и rpm |
| `packaging/app/linux/app.kinolune.metainfo.xml` | AppStream metainfo → `/usr/share/metainfo` в AppImage, deb и rpm |

Без копий, по путям в `export/`: README (`logo/lockup-*.png`), сайт (`docs/site/scripts/sync-assets.mjs`: `logo/lockup-dark.svg`, `web/favicon.*`, `web/apple-touch-icon.png`), метка образа сервера `io.artifacthub.package.logo-url` (`container/avatar-512.png`, см. `packaging/server/README.md`).

## Как пересобрать

```bash
cd design
npm ci                                       # один раз: resvg-js, opentype.js — версии закреплены
npm run brand:v2:export -- glass-crescent    # → brand/export (иконки всех платформ)
npm run brand:apply                          # копии в приложениях и пакетах
npm run brand:v2                             # исходники v2, png/, preview.png, board.png (после правки v2/src)
npm run check                                # CI: токены, иконки, «экспорт и копии не устарели»
```

`just design brand` делает всё сразу (v1 и плейсхолдеры, экспорт v2, копии). Растеризация — [resvg](https://github.com/linebender/resvg) через `@resvg/resvg-js` (MPL-2.0), без платных и системных инструментов; `brand/export` побайтно воспроизводим, CI сверяет его с закоммиченными файлами (`npm run brand:v2:check`). Экспорт лежит в обычном git, не в LFS (≈ 16 МиБ вместе со слоями Apple): он нужен сборкам без `git lfs pull`. Подписи на `preview.png` и `board.png` рисуются системным шрифтом, поэтому их не сверяют.

Запасной знак для промо: `npm run brand:v2:export -- cinema-light --out <каталог>`.

Словесный знак меняется редко: возьмите `extras/ttf/InterDisplay-SemiBold.ttf` из закреплённого архива Inter 4.1 (`../fonts/fonts.lock.json`, SHA-256 сверяется) и запустите `just design brand-wordmark <путь к ttf>`, затем `just design brand`.

## Что ещё не сделано

- Бандл `apple/icon-composer/Kinolune.icon` генерируется, но ещё не открывался в Icon Composer: проверить на Mac вид светлый/тёмный/tinted и подстроить прозрачность и тени стекла (их держит `icon.json`). `.icns` собирается на Mac (`iconutil -c icns`) из `apple/macos/AppIcon.iconset`; Flutter-приложению для macOS хватает `AppIcon.appiconset`.
- iOS-раннера у Flutter-приложения пока нет; когда появится, `apple/ios/AppIcon.appiconset` копируется в него как есть.
- Пакета MSIX ещё нет: ассеты и фрагмент манифеста готовы, `Package.appxmanifest` и сборка — в задаче упаковки для Microsoft Store. В metainfo нет `<releases>`: их добавит релизный скрипт, когда пакеты пойдут во Flathub.
- ID `app.kinolune` из двух частей: `appstreamcli validate` предупреждает (`cid-desktopapp-is-not-rdns`). Смена ID трогает Android applicationId, GTK id и `.desktop` — решение владельца.
- Иллюстрации пустых состояний пока не подключены в приложении — это DSN-021 (через `flutter_svg`, вариант по теме).
- Иконки ОС (`distro/`) и логотип fastfetch — отдельный проход после v2.
- Плейсхолдеры арта (`../placeholders/`, `BrandPlaceholder` в приложении) пока несут бледный водяной знак v1 и холодный фон v1 — их перекрашивает редизайн на палитру v2.
- Аватары Docker Hub и GHCR загружает владелец вручную из `export/container/`.

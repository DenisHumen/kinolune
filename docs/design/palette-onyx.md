<!-- SPDX-License-Identifier: MPL-2.0 -->
# Палитра «Оникс» — где менять цвета

Решение владельца 2026-12-18: палитра №2 «Оникс» заменяет №12 «Бордо и графит» во всех приложениях, на всех сайтах, в админках и в логотипе. Вид: почти чёрный фон, бело-серебряный акцент, холодный серый второстепенный текст. Это делает одно обновление после текущих задач. В веб-управлении Kinolune OS «Оникс» уже включён (DIST-040).

## Цвета

| Роль | Значение |
|---|---|
| Фон | `#08080A` |
| Поверхность | `#141416` |
| Поднятая поверхность | `#1F1F21` (выводится) |
| Текст | `#F4F4F5` |
| Второстепенный текст | `#96969C` |
| Акцент (главная кнопка, фокус) | `#F4F4F5`, подпись на нём `#08080A` |
| Акцент 2 (ссылки, метки) | `#C7C7CC` |
| Статусы | успех `#7FBF8E`, внимание `#D9B36A`, ошибка `#E07A7A` |

Источник — `design/tokens/palettes/onyx.tokens.json`. Остальные роли (стекло, границы, наведение, светлый вариант `onyx-light`) выводит `palette.derive.json`. Сборка: `node design/scripts/tokens-build.mjs`.

## Где переключать

- **Токены (уже есть):** `design/tokens/palettes/onyx.tokens.json` → `tokens.g.dart` (Flutter), `generated/web/tokens.css` (веб). Проверить, что Swift и Kotlin тоже получают палитры, — сейчас генератор отдал только Dart и CSS.
- **Flutter-приложение:**
  - палитра по умолчанию — `clients/flutter/app/lib/theme/kinolune_theme.dart` (`defaultPalette`) и `services/preferences.dart`;
  - выбор палитры — `screens/palette_settings.dart`;
  - тесты — `theme_tokens_test.dart`, `palette_compare*_test.dart`; голдены пересобираются полностью: `--dart-define=KINOLUNE_FLAVOR=full`;
  - 16 файлов с зашитым бордо: `assets/brand/mark.svg` и `assets/empty-states/{dark,light}/*.svg` — перерисовать.
- **Apple TV (SwiftUI):** `clients/apple/TVApp/Sources/Design/RedesignPalette.swift`, тесты `PlayerModelTests.swift`, иконки в `design/brand/export/apple/` (Icon Composer, iOS, macOS, tvOS).
- **Логотип и иконки** (`design/brand/`) — **сделано** (полумесяц в серебре на графите; `PALETTE` в `design/brand/v2/src/common.mjs`, режимы в `glass-crescent.mjs`, затем `brand-build-v2`, `brand:v2:export`, `brand-apply`):
  - `v2/glass-crescent/*` — около 27 SVG с бордо;
  - `export/logo` — `mark`, `lockup-dark`/`light`, `monochrome`;
  - `export/web` — favicon, apple-touch, icon-192/512;
  - `export/android` — res, play-store-512;
  - `export/linux` — иконки и `app.kinolune.svg` в `packaging/app/linux`;
  - `export/container` — аватар;
  - `export/empty-states`.
  
  Полумесяц — в серебре или белом на почти чёрном.
- **Медиасервер:** `server/web/tokens.css` — копия токенов.
- **Веб-управление ОС:** `distro/admin/internal/webui/static/` — готово (`data-palette="onyx"`).
- **Kinolune OS:** тема Plymouth и GRUB, обои, установщик (`distro/branding/`, DIST-037).
- **Приватные репозитории:** сайт (`kinolune-site`) и админка облака (`kinolune-cloud`) — переписываются с нуля уже в «Ониксе».
- **Документы:** `docs/design/palette-v2.md` (основная палитра), README и скриншоты в магазинах — после перекраски.

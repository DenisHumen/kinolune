<!-- SPDX-License-Identifier: MPL-2.0 -->
# Палитра «Оникс» — где менять цвета

Решение владельца 2026-12-18: палитра №2 «Оникс» заменяет №12 «Бордо и графит» во всех приложениях, на всех сайтах, в админках и в логотипе. Вид: почти чёрный фон, бело-серебряный акцент, холодный серый второстепенный текст. **Сделано 2026-12-19 (DSN-036):** «Оникс» — палитра по умолчанию везде, список ниже отмечен.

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

- **Токены:** `design/tokens/palettes/onyx.tokens.json` → `tokens.g.dart` (Flutter), `generated/web/tokens.css` (веб); Apple TV читает файл палитры сам. Android (Kotlin) палитр пока не получает.
- **Flutter-приложение — сделано:**
  - палитра по умолчанию — `clients/flutter/app/lib/theme/kinolune_theme.dart` (`defaultPalette`) и `services/preferences.dart`;
  - выбор палитры — `screens/palette_settings.dart`;
  - тесты — `theme_tokens_test.dart`, `palette_compare*_test.dart`; голдены пересобираются полностью: `--dart-define=KINOLUNE_FLAVOR=full`;
  - знак, надпись логотипа и картинки пустых экранов (`assets/brand`, `assets/empty-states/{dark,light}`, источник — `design/brand/v2/src/empty-states.mjs`) — в «Ониксе»;
  - экраны запуска iOS (`LaunchScreen`, `Main.storyboard`) и Android (`ic_launcher_background`) — фон `#08080A`.
- **Apple TV (SwiftUI) — сделано:** `RedesignPalette.defaultName = "onyx"`, файл палитры в ресурсах (`project.yml`), тест `PlayerModelTests.swift`; иконки — в `design/brand/export/apple/`.
- **Логотип и иконки** (`design/brand/`) — **сделано** (полумесяц в серебре на графите; `PALETTE` в `design/brand/v2/src/common.mjs`, режимы в `glass-crescent.mjs`, затем `brand-build-v2`, `brand:v2:export`, `brand-apply`):
  - `v2/glass-crescent/*` — около 27 SVG с бордо;
  - `export/logo` — `mark`, `lockup-dark`/`light`, `monochrome`;
  - `export/web` — favicon, apple-touch, icon-192/512;
  - `export/android` — res, play-store-512;
  - `export/linux` — иконки и `app.kinolune.svg` в `packaging/app/linux`;
  - `export/container` — аватар;
  - `export/empty-states`.
  
  Полумесяц — в серебре или белом на почти чёрном.
- **Медиасервер — сделано:** `server/web/tokens.css` — копия токенов палитры `onyx`.
- **Веб-управление ОС:** `distro/admin/internal/webui/static/` — готово (`data-palette="onyx"`).
- **Kinolune OS:** иконки и логотип ОС (`distro/branding/sync-assets.sh`, теперь из `design/brand/export`), цвета fastfetch и `ANSI_COLOR` в os-release, значок веб-управления — сделано. Темы Plymouth и GRUB, обои и установщик появятся в DIST-037 сразу в «Ониксе».
- **Приватные репозитории:** сайт (`kinolune-site`) и админка облака (`kinolune-cloud`) — переписываются с нуля уже в «Ониксе».
- **Документы:** `docs/design/palette-v2.md` (основная палитра), README и скриншоты в магазинах — после перекраски.

<!-- SPDX-License-Identifier: MPL-2.0 -->

# Лицензии дизайн-ассетов

Реестр всего стороннего в `design/`: шрифты, наборы иконок, арт, brand-ассеты сервисов. Каждый сторонний файл или набор должен иметь здесь строку **до** мержа. Собственные ассеты проекта распространяются под лицензией репозитория (MPL-2.0), если в строке не указано иное.

Допустимые лицензии: OFL-1.1 (шрифты), ISC, MIT, Apache-2.0, CC0-1.0, CC-BY-4.0 (с атрибуцией). Неясная или несвободная лицензия — не принимаем.

## Шрифты

| Шрифт | Где используется | Лицензия | Источник | Задача | Статус |
|---|---|---|---|---|---|
| Inter Variable 4.1 (`InterVariable.ttf`, `-Italic.ttf`, `.woff2`) | Не-Apple платформы: Flutter (пакет `pa_design`), веб | OFL-1.1, © 2016 The Inter Project Authors; текст лицензии — `Inter-LICENSE.txt`, извлекается рядом со шрифтом и поставляется с ним | https://github.com/rsms/inter/releases/tag/v4.1 | DSN-005 | используется; файлы не в git — `fonts/fonts.lock.json` (SHA-256) |
| Manrope / Golos | — | Manrope и Golos Text — OFL-1.1; лицензия Golos UI как OFL не подтверждена | — | DSN-005 | не нужны: Inter покрывает кириллицу (`decisions/0002-icons-and-fonts.md`) |
| SF Pro (системный) | Только Apple-платформы, **файлы в репо не кладём** | Apple, только для Apple-платформ | — | — | системный |

## Иконки

| Набор | Лицензия | Источник | Задача | Статус |
|---|---|---|---|---|
| Lucide 1.72.0 (`lucide-static`), 103 иконки (из них 11 — глифы источников DSN-007), штрих изменён на 1.75 | ISC, © Lucide Icons and Contributors; производные от Feather — также MIT, © Cole Bemis. Текст — `icons/LICENSE-lucide.txt` | https://lucide.dev, https://github.com/lucide-icons/lucide | DSN-004 | используется: `icons/svg/`, сгенерированные `icons.g.dart`, `PaIcons.xcassets`; знаки на значках Kinolune OS Desktop (DSN-023, `distro/desktop/theme/icons.py`); ещё 34 иконки — `distro/welcome/assets/icons/` (DIST-061) |
| Phosphor | MIT | https://phosphoricons.com | DSN-004 | отклонён (`decisions/0002-icons-and-fonts.md`) |
| SF Symbols | Только Apple-платформы, **в репо не кладём** | — | — | запрещено в репо |

## Brand-ассеты сторонних сервисов

Только официальные файлы и строго по guidelines; ссылка на guidelines обязательна (DSN-007, LEGAL-009). Реестр источников и сервисов — [`icons/sources.json`](icons/sources.json): у каждого стороннего продукта там ссылка на его guidelines, и `npm run icons:lint` не пропустит продукт, ссылки на который нет в этой таблице, или официальный логотип без строки здесь и в `brand_allowed` (`tools/legal/policy.toml`).

Сейчас ни одного чужого логотипа в репозитории и сборках нет: каждый продукт показан **своим нейтральным глифом** (Lucide, ISC — см. «Иконки») и названием текстом. Так требуют сами guidelines: большинство запрещает логотип как знак совместимости или требует письменного разрешения. Свои глифы не повторяют форму и фирменные цвета чужих знаков.

| Сервис | Файлы | Guidelines | Что разрешают (кратко, на 2026-12-02) | Статус |
|---|---|---|---|---|
| Plex | — | https://www.plex.tv/about/privacy-legal/plex-trademarks-and-guidelines/ | Логотип и иконку приложения нельзя использовать, чтобы показать совместимость; иное — с письменного разрешения Plex. Название — «работает с Plex» | нейтральный глиф `source-media-server` |
| Jellyfin | — | https://jellyfin.org/docs/general/contributing/branding/ | Логотип — только для проектов самой организации; сторонним — с разрешения команды | нейтральный глиф `source-media-server` |
| Emby | — | https://emby.media/community/topic/50879-logo-usage-guidelines/ | Публичных guidelines нет; логотип (вместе с цветом) — товарный знак Emby LLC | нейтральный глиф `source-media-server` |
| Nextcloud | — | https://nextcloud.com/trademarks/ | Логотип не менять; использование в сторонних клиентах — по запросу (trademarks@nextcloud.com) | нейтральный глиф `source-sync-folder` |
| MEGA | — | https://mega.io/terms | Отдельных brand guidelines не опубликовано; знаки — по условиям MEGA | нейтральный глиф `source-cloud` |
| Google Drive | — | https://developers.google.com/workspace/drive/api/guides/branding | Логотип можно без предварительного согласования по правилам страницы и Drive API ToS | нейтральный глиф `source-cloud` |
| OneDrive | — | https://www.microsoft.com/en-us/legal/intellectualproperty/trademarks/usage/general | Логотипы Microsoft — только по лицензии; название текстом — по правилам упоминания | нейтральный глиф `source-cloud` |
| Dropbox | — | https://docs.dropboxapi.com/dropbox-api/docs/developer-resources/branding-guide | Логотип — только чтобы показать совместимость, только одобренные файлы, не крупно | нейтральный глиф `source-cloud` |
| Twitch | — | https://brand.twitch.com/ | Glitch — только официальный файл по правилам бренда | нейтральный глиф `live` |
| TMDB | — | https://www.themoviedb.org/about/logos-attribution | Атрибуция обязательна; логотип — только официальные файлы с этой страницы | нейтральный глиф `source-metadata`, атрибуция текстом (`about_screen.dart`) |

Чтобы добавить официальный логотип: файл с сайта владельца (без изменений) → строка выше с путём в «Файлы» → путь в `brand_allowed` → в `icons/sources.json` у сервиса `"mark": "official"` и `"files"`. Решение — за владельцем проекта.

## Прочий сторонний арт

| Файл / каталог | Автор | Лицензия | Источник | Атрибуция |
|---|---|---|---|---|
| — | — | — | — | — |

## Знаки других компаний в кнопках входа

| Файл | Что | Правила | Условия |
|---|---|---|---|
| `clients/flutter/app/assets/signin/google-g.png` | Знак «G» Google из официального `signin-assets.zip` (2026-12-25) | <https://developers.google.com/identity/branding-guidelines> | Товарный знак Google LLC, не под MPL-2.0. Только в кнопке «Войти через Google», без перекраски и обрезки |

## Бренд Kinolune (собственный)

| Файл / каталог | Что | Лицензия | Примечание |
|---|---|---|---|
| `brand/v2/src/*.mjs` и всё сгенерированное в `brand/v2/`; `brand/v1/src/mark.svg`, `icons/svg/source-kinolune.svg` (контур знака для списка источников, DSN-007), `placeholders/*.svg` и всё сгенерированное в `brand/v1/export/`, `placeholders/export/`, `brand/v1/preview.png` | Знак v2 (DSN-027, история), рисунки пустых состояний; знак v1, баннер, плейсхолдеры (DSN-006) | MPL-2.0, project_alpha contributors | Собственная геометрия, без стороннего арта |
| `brand/v3/**`, `brand/export/**` и копии (`scripts/brand-apply.mjs`, `distro/branding/sync-assets.sh`), `scripts/brand-build-v3.mjs`, `scripts/brand-render-v3.mjs` | Логотип v3 «Стеклянная луна» (DSN-058): шейдер, рендеры, плоский знак, иконки всех систем, тема загрузки | MPL-2.0 | Нарисовано своим шейдером проекта, без чужих ассетов. Для рендера нужны Chrome и `playwright-core` (Apache-2.0); в зависимости и продукт они не входят |
| `brand/src/wordmark.svg` | Словесный знак: глифы Inter Display SemiBold 4.1, переведённые в кривые | MPL-2.0 (рисунок); глифы — из шрифта под OFL-1.1 | OFL разрешает использовать шрифт в логотипах и графике; переведённые в кривые надписи — не «Font Software». Сам шрифт в репозиторий не кладём |

Инструменты сборки бренда (только dev-зависимости, в продукт не входят): `@resvg/resvg-js` (MPL-2.0), `opentype.js` (MIT).

## Тексты лицензий

### Lucide (ISC) и Feather (MIT)

Полный текст — дословная копия из пакета: [`icons/LICENSE-lucide.txt`](icons/LICENSE-lucide.txt). Кратко: Lucide — ISC, © 2026 Lucide Icons and Contributors; иконки, производные от Feather, дополнительно MIT, © 2013-present Cole Bemis. У таких SVG заголовок `SPDX-License-Identifier: ISC AND MIT` (проставляет `scripts/icons-import.mjs`). Уведомление должно идти со сборками, которые содержат иконки (экран «Лицензии» в приложении).

### Inter (SIL Open Font License 1.1)

Copyright (c) 2016 The Inter Project Authors (https://github.com/rsms/inter). Полный текст OFL-1.1 — в `Inter-LICENSE.txt`, который `scripts/fonts-fetch.mjs` извлекает из официального архива релиза (SHA-256 закреплён), а также на https://openfontlicense.org. Шрифт не продаётся отдельно и не переименовывается; мы его не модифицируем.


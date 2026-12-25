<!-- SPDX-License-Identifier: MPL-2.0 -->

# Аудит лицензий зависимостей и ассетов (LEGAL-009)

Kinolune — MPL-2.0 (ADR-0005), с заделом на публикацию в сторах. Задача аудита: в сборках нет кода под GPL, всё стороннее совместимо с MPL-2.0, уведомления (notices) идут с каждым релизом, ассеты чистые. Состояние на 2026-12-02: **нарушений нет**, открытые вопросы — в разделе «Решения владельца».

Полная таблица всех зависимостей с лицензиями генерируется скриптом: [`dependency-licences.md`](dependency-licences.md).

## Как это устроено

| Что | Где | Когда |
|---|---|---|
| Rust-крейты: allow-list лицензий, запрет GPL/AGPL/LGPL/SSPL, только crates.io | `.cargo/deny.toml`, `cargo deny check` (CI `deps.yml`, плюс «GPL-канарейка» в pa-ffi) | каждый PR |
| Всё остальное: pub-пакеты, SwiftPM, нативные библиотеки, ассеты; та же проверка Rust-крейтов по `deny.toml` | `tools/legal/licence_audit.py check`, политика `tools/legal/policy.toml` (CI `legal.yml`) | PR, которые меняют lock-файлы, рецепты, ассеты; каждый релиз |
| REUSE: у каждого файла есть лицензия и копирайт | `reuse lint` (CI `hygiene.yml`), `REUSE.toml` | каждый PR |
| Нативные LGPL-сборки: FFmpeg без `--enable-gpl/nonfree/version3`, mpv с `-Dgpl=false`, libsmb2 | `tools/ffmpeg/check-license.sh`, `tools/mpv/check-license.sh`, `tools/libsmb2/check-license.sh`, `packaging/app/android/check-native-licences.sh` | каждая сборка библиотек и релиз |
| Notices в релизе | `release-app.yml` → `kinolune-<версия>-licenses.tar.gz`: `THIRD-PARTY-NOTICES.md`, **`RUST-CRATES.md`** (все крейты ядра с текстами LICENSE/NOTICE из их исходников), **`DEPENDENCIES.md`** (эта таблица на момент релиза), тексты лицензий, состав libmpv и libsmb2, LGPL-исходники | каждый релиз (и `tools/release/precheck.sh`) |
| Лицензии Dart-пакетов в приложении | Flutter сам собирает NOTICES всех пакетов на экран «Лицензии»; свои записи — `clients/flutter/app/lib/licenses.dart` | каждая сборка |

Команды:

```sh
python3 tools/legal/licence_audit.py check      # гейт политики (код выхода 1 при нарушении)
python3 tools/legal/licence_audit.py report     # перегенерировать docs/legal/dependency-licences.md
python3 tools/legal/licence_audit.py notices DIR  # RUST-CRATES.md и DEPENDENCIES.md для релиза
python3 tools/legal/licence_audit.py pub-scan   # после `flutter pub get`: лицензии новых pub-пакетов
python3 -B -m unittest discover -s tools/legal -t tools/legal
```

### Добавляю зависимость — что делать

- **Rust-крейт:** ничего; `cargo deny` и `legal.yml` проверят лицензию по `.cargo/deny.toml`. Новая лицензия в allow-list — только если она пермиссивная и без copyleft, с комментарием, почему.
- **Dart/Flutter-пакет:** `flutter pub get`, затем `licence_audit.py pub-scan` — он допишет пакет в `tools/legal/pub-licences.toml` по файлу LICENSE из pub cache. Проверить глазами (детектор эвристический) и закоммитить. Без строки в этом файле CI падает.
- **Swift-пакет по URL:** сейчас все Swift-пакеты локальные (PACore, MPVLGPL, AlphaPlayerKit, FlutterFramework); CocoaPods macOS — только поды Flutter-плагинов. Внешний `.package(url:)` CI не пропустит, пока его нет в `[swiftpm] allowed_remote` в `policy.toml`.
- **Нативная библиотека:** версия и `<PKG>_LICENSE` в `tools/<lib>/versions.sh` своего рецепта; если рецепта нет — запись `[[native.extra]]` в `policy.toml`. Любой GPL (кроме исключений GCC runtime и Bison), LGPL-3, AGPL, SSPL, nonfree — отказ.
- **Ассет:** строка в `design/LICENSES.md` до мержа; аннотация в `REUSE.toml`, если у файла нет заголовка.

## Политика

| Область | Разрешено | Запрещено | Почему |
|---|---|---|---|
| Rust-крейты (статическая линковка в `pa_core`/`PACore`) | MIT, Apache-2.0 (и WITH LLVM-exception), BSD-2/3, ISC, MPL-2.0, MIT-0, Zlib, Unicode-3.0, CC0-1.0, Unlicense; поштучно данные CDLA-Permissive-2.0 (корневые сертификаты) и IJG (jpeg-encoder) | GPL, AGPL, LGPL, SSPL, проприетарные, неизвестные | статически слинкованный LGPL требует давать пользователю пересобирать программу — в сторах это нереально |
| Dart/Flutter-пакеты (AOT в бинарник) | MIT, MIT-0, BSD-2/3, Apache-2.0, ISC, MPL-2.0, Zlib, Unlicense, CC0-1.0 | то же | то же |
| Нативные библиотеки (отдельные .so/.dll/.dylib) | всё выше + LGPL-2.1-or-later, FTL; GPL-3.0 только WITH GCC-exception-3.1 или Bison-exception-2.2 | GPL, LGPL-3, AGPL, SSPL, nonfree | правило владельца: FFmpeg/mpv — только LGPL-сборки; динамическая линковка позволяет заменить библиотеку (LGPL §6) |
| Шрифты, иконки, арт | OFL-1.1, ISC, MIT, Apache-2.0, CC0-1.0, CC-BY-4.0 (с атрибуцией) | шрифты в git, ассеты Infuse/Firecore, SF Pro/SF Symbols, логотипы сервисов без guidelines | `design/LICENSES.md`, CLAUDE.md |

Совместимость с MPL-2.0: MPL — файловый copyleft, он допускает объединение с кодом под пермиссивными лицензиями и с LGPL-библиотеками как отдельными компонентами. Все разрешённые лицензии совместимы. Двойные лицензии (`MIT OR Apache-2.0 OR LGPL-2.1-or-later` у r-efi, `Apache-2.0 OR BSL-1.0` у ryu и т. п.) мы используем по пермиссивной ветке.

## Результаты (2026-12-02)

| Область | Итог |
|---|---|
| Rust | 558 крейтов в графе (`--all-features`): 502 входят в приложения, 11 — только в сервер, 45 — только сборка и тесты. Все под разрешёнными лицензиями; GPL/LGPL-only — ни одного. `cargo deny check licenses` проходит. 33 крейта не кладут файл лицензии в пакет — для них в `RUST-CRATES.md` ссылка на SPDX-текст. |
| Dart/Flutter | 188 пакетов pub.dev в `clients/flutter/app` и `pa_library`: BSD-3-Clause — 133, MIT — 40, Apache-2.0 — 6, MPL-2.0 — 2 (`dbus`, `nm` от Canonical, Linux), остальное — сочетания MIT/BSD/Apache/Zlib. Запрещённых нет. Наши пакеты — MPL-2.0, форки media_kit — MIT. |
| SwiftPM / CocoaPods | Внешних зависимостей нет: только локальные пакеты и поды Flutter-плагинов. |
| Нативные | FFmpeg 9.0.2, mpv 0.42.0, libplacebo, FriBidi, libsmb2 7.0.0 — LGPL-2.1-or-later, отдельные библиотеки с исходниками в релизе; dav1d, libass, HarfBuzz, FreeType (FTL), zlib, MoltenVK, glslang (Bison-исключение), shaderc, SPIRV-Tools и SPIRV-Cross (Windows, PLAY-DSK-003), Media3 — пермиссивные; libdovi (MIT, PLAY-014) с Rust-крейтами (MIT/Apache-2.0/Zlib/Unicode-3.0) — статически внутри libmpv, список и тексты — `licenses/libmpv/libdovi-crates*.txt`. Сервер (Docker): FFmpeg той же LGPL-сборки + OpenH264 (BSD-2-Clause), libva/libdrm (MIT), рантайм GCC (исключение GCC). |
| Ассеты | см. чек-лист ниже — пройден. |
| REUSE | `reuse lint`: соответствует REUSE 3.3, у всех файлов есть лицензия и копирайт. |

## Чек-лист ассетов

- [x] **Нет ассетов Infuse и Firecore** — ни файлов, ни имён (`check` ищет по именам ассетов); в `docs/legal/naming.md` — правила названий.
- [x] **Нет SF Pro, SF Symbols и других шрифтов Apple** в репозитории; на Apple-платформах SF берётся из системы, на остальных — Inter (OFL-1.1). Файлы шрифтов в git не лежат: `design/scripts/fonts-fetch.mjs` качает Inter по `design/fonts/fonts.lock.json` с SHA-256 (CI падает на любом `.ttf/.otf/.woff*` в git).
- [x] **Иконки** — Lucide 1.72.0 (ISC, производные от Feather — MIT), текст лицензии в `design/icons/LICENSE-lucide.txt`, SPDX в каждом SVG.
- [x] **Собственный бренд** (знак, словесный знак из кривых Inter, плейсхолдеры) — MPL-2.0, `design/LICENSES.md`.
- [x] **Логотипы сервисов (Plex, Jellyfin, Emby, Twitch, TMDB, Trakt) в сборках не используются** — только названия текстом и нейтральные иконки протоколов. CI не пропустит файл с таким именем в `clients/*/assets`, `clients/apple`, `design/brand`, `design/icons`, пока он не внесён в `design/LICENSES.md` со ссылкой на guidelines и в `brand_allowed`. Скриншоты чужих интерфейсов в `docs/screenshots` и golden-тестах — наши собственные экраны с текстом названий, не ассеты.
- [ ] **Знаки Google и Apple в кнопках входа (DSN-054):** товарные знаки Google LLC и Apple Inc., не под MPL-2.0; разрешены только официальными файлами и только в этих кнопках ([Google](https://developers.google.com/identity/branding-guidelines), [Apple](https://developer.apple.com/design/human-interface-guidelines/sign-in-with-apple), сверено 2026-12-25). Файлов в репозитории ещё нет, кнопки из одних слов: их кладут в `clients/flutter/app/assets/signin/` по `README.md` там же до первого релиза со входом
- [x] **Атрибуции по условиям API:** TMDB — фраза «This product uses the TMDB API but is not endorsed or certified by TMDB» в «О программе» и на экране «Лицензии»; Trakt — аналогичная; TheTVDB, TVmaze, fanart.tv, Wikimedia — в «О программе»; у описаний из Википедии и TVmaze и у картинок Commons автор и лицензия подписаны в самой карточке (`docs/legal/providers.md`).
- [x] **Dolby, DTS** — только названия форматов текстом (номинативное использование), без логотипов и знаков сертификации.
- [x] **Референсы `LicenseRef-Reference-Only`** (4 снимка чужих интерфейсов для редизайна) — только в `docs/design/references/`, в сборки не входят; CI проверяет, что этот идентификатор в `REUSE.toml` не стоит ни на чём вне этой папки.
- [x] **Данные:** база аниме (ODbL) — с уведомлением и текстом лицензии в приложении; данные TMDB в git и бандл не кладём.

Guidelines брендов (DSN-007): ссылки на Plex, Jellyfin, Emby, Nextcloud, облака, Twitch и TMDB — в таблице «Brand-ассеты сторонних сервисов» `design/LICENSES.md`, реестр — `design/icons/sources.json` (линтер `icons:lint` проверяет, что ссылка есть). Логотипов сервисов в сборках по-прежнему нет: только нейтральные глифы и названия текстом.

## Решения владельца

1. **OpenH264 и патенты H.264 (сервер, ADR-0191).** OpenH264 собирается из исходников Alpine, поэтому патентная лицензия Cisco (она покрывает только бинарники, которые раздаёт сама Cisco) на нашу сборку не распространяется. Варианты из ADR-0191: (а) оставить как есть — сервер у пользователя, бесплатный, так делают дистрибутивы; (б) скачивать бинарник Cisco при первом запуске; (в) только аппаратные энкодеры. Рекомендация: (а) сейчас, (б) или (в) — до платной подписки на сервере.
2. **Уведомления Rust-крейтов внутри приложения (сторы).** Сейчас тексты лицензий ~500 крейтов ядра идут в архиве лицензий каждого релиза, но не на экране «Лицензии» в приложении (там Dart-пакеты, libmpv, FFmpeg, libsmb2, Media3, Inter, TMDB, ODbL). MIT/BSD требуют прикладывать уведомление к копиям программы; для App Store и Google Play, где архива рядом нет, надёжнее показывать их в приложении. Рекомендация: отдельная задача — при сборке генерировать `RUST-CRATES` в ассет и регистрировать в `LicenseRegistry` (+≈80 КБ в сжатом виде). В этом PR приложение не трогал.
3. **Патенты кодеков в сторах (H.264, HEVC, AAC, AC-3/E-AC-3, DTS).** Это не вопрос авторских лицензий: декодеры FFmpeg и Media3 под LGPL/Apache, но патентные пулы (Access Advance, Via LA и др.) существуют. Обычная практика open source-плееров (VLC, mpv, Kodi) — не лицензировать; на Apple часть форматов уходит в системные декодеры. Вопрос к юристу перед публикацией в сторах вместе с LEGAL-011.
4. **Рантайм Visual C++ на Windows** кладём рядом с `Kinolune.exe` по условиям Microsoft Redistributable — это стандартно; если владелец предпочтёт, можно перейти на статический CRT.

<!-- SPDX-License-Identifier: MPL-2.0 -->

# CI только для затронутого (affected-only)

> Обновлено 2027-01-01. Общая тест-стратегия — [testing.md §6](testing.md#6-ci-что-и-когда-запускается);
> локальный цикл агентов — [agent-test-loop.md](agent-test-loop.md).

**Решение владельца 2027-01-01 (CI-023):** PR проверяем на своём сервере, машины GitHub остаются
сборке выпусков. GitHub выдавал машину через час, а правка экранов просила их 45.

| Чей PR | Где идёт | Что |
|---|---|---|
| Ветка этого репозитория | сервер сборки | одно задание «Rust, server, Flutter» (`pr.yml`): что изменение может сломать; плюс DCO, Hygiene, Roadmap и мелкие проверки на лёгких слотах |
| Форк, Dependabot | машины GitHub | workflow из таблицы ниже, как раньше: чужой код на сервер не попадает (ADR-0197) |

**Сливать можно, когда зелёное задание на сервере.** Windows проверяют на Windows, Apple — на Mac,
если изменение их касается.

**Полный набор** со всеми платформами идёт раз в ночь на `main` (03:05–04:55 UTC) и перед выпуском.
После слияния он не запускается. Проверить одну ветку целиком: `gh workflow run flutter.yml --ref <ветка>`,
так же `rust.yml`, `server.yml`, `flavors.yml`, `pa-core.yml`.

Что задание делает: `tools/ci/pr-plan.sh` выбирает крейты и тесты, `tools/ci/wait-for-room.sh` ждёт
свободного места на сервере (до часа), `tools/ci/warm-target.sh` подключает сборки прошлых проверок.
Если изменение требует всех тестов приложения, они идут в сборке store; вторая сборка ждёт ночи.
Доктесты, тесты с настоящими FFmpeg и libmpv, сборки Android и Linux тоже ночные.

Ниже — правила выбора. Столбец «На PR» теперь относится к форкам, «После слияния» читать как «ночью».

## Как вливать без повторных прогонов

Каждое изменение проверяется один раз (CI-021). Чужое слияние зелёный PR не обесценивает: правила
ветки `main` свежести не требуют, а полный набор на `main` идёт каждую ночь в любом случае.

1. **Конфликта с `main` нет** — ветку не трогать, сливать по своему зелёному прогону. Push ради
   «свежего main» запускает все проверки заново.
2. **Свои PR меняют одни и те же файлы** — собрать цепочку: ветку первого влить во вторую, вторую в
   третью. Отправить все, прогон оставить только у последней, она содержит остальные:

   ```bash
   python3 tools/ci/land.py --only-last 1338 1336 1341
   ```

3. **Последняя зелёная** — влить всю цепочку. Без `--yes` инструмент только проверяет:

   ```bash
   python3 tools/ci/land.py --yes 1338 1336 1341
   ```

   Каждый PR остаётся отдельным коммитом в `main`. После squash следующая ветка обычно
   конфликтует с `main`, хотя изменения те же. Инструмент сам записывает merge-коммит: его
   содержимое — то, что проверил CI, плюс то, что за это время влили другие. Новые прогоны влитых
   PR он останавливает.
4. **Настоящий конфликт с чужим изменением** — инструмент останавливается. Влить `main` в ветку,
   разобрать конфликт, и только эта цепочка проверяется ещё раз.

Сливать только свои PR. Промежуточные коммиты цепочки в `main` отдельно не проверяются, проверен
её итог. Два PR без конфликта, которые ломают друг друга по смыслу, ловит полный прогон на `main`.

## Что идёт на PR, а что — после слияния

| Набор | На PR | После слияния (push в `main`) |
|---|---|---|
| Любой workflow | только если PR меняет его входы (`on.pull_request.paths`) | по своим фильтрам push, как раньше; без push-триггера — нет |
| `check (…)` в `flutter.yml` | format, analyze и тесты пакета — только для проектов, которые изменение достаёт по графу импортов; глобальный вход — все проекты | все проекты |
| Тесты приложения Flutter | только затронутые файлы (`tools/ci/flutter_impacted.py`), 1–4 шарда на флейвор | все файлы, 4 шарда × 2 флейвора; push только с ядром Rust — тесты с настоящим ядром (см. ниже) |
| Linux и Android build smoke | только если менялись входы сборки | всегда |
| `flavors.yml` | `rust` — при изменении ядра и инструментов флейворов; `android` — при изменении входов сборки приложения | оба |
| `rust.yml`: rustfmt, clippy | весь воркспейс | весь воркспейс |
| `rust.yml`: nextest и доктесты | изменённые крейты и все, кто от них зависит (`tools/ci/rust_impacted.py`) | весь воркспейс |
| `rust.yml`: тесты на Windows и macOS | если затронут один из `OS_CRATES` (`tools/ci/rust_impacted.py`): `pa-vfs`, `pa-secrets`, `pa-log`, `pa-library`, `pa-storage`, `pa-sources`, `pa-catalog` | всегда |
| `server.yml`: образы amd64 и arm64 (FFmpeg из исходников, `/health` образа, mDNS из соседнего контейнера, тесты транскода) | только при изменении `server/`, `packaging/server/`, `tools/ffmpeg/`, `Cargo.*`, toolchain, workflow или крейтов `pa-discovery`, `pa-probe`, `pa-trickplay` с их зависимостями (CI-014); бинарники и установка — при любом входе | всегда |
| `apple-core.yml` | job `plan` выбирает: xcframework (ядро `crate:pa-ffi`), TVApp, libmpv, плеер, AudioKit, плагин — по своим входам (CI-014) | push-триггера нет; каждую ночь и вручную — всё |
| `dco`, `hygiene` (с проверкой лимита 300 файлов) | на каждом PR | `hygiene` — да |

Отдельных задач-«гейтов» больше нет. С #567 каждый PR запускал около 16 задач «Affected by this
change?», по одной на тяжёлый workflow. Они стояли в общей очереди из 20 задач. Теперь решение
принимает сам GitHub по `paths`, и незатронутый workflow вообще не стартует. Обязательных
проверок в правилах ветки нет, поэтому отсутствующий workflow ничего не блокирует.

Пакетная очередь `queue/…` отложена. Особый случай для неё убран из всех workflow.

У всех workflow с `pull_request` есть `concurrency`: новый запуск того же PR отменяет старый.
Push, расписание и ручные запуски получают собственную группу (`github.run_id`) и не
отменяются. У тяжёлых workflow осталась прежняя группа по ветке: `main` и теги не отменяются.

## Фильтры путей и `crate:`

Шаблоны записываются в синтаксисе GitHub `paths`: `*` — внутри сегмента пути, `**` — через
сегменты, `!` — исключение, побеждает последний подошедший шаблон.

У GitHub нет `crate:<пакет>`. Поэтому замыкание крейта (его каталог и каталоги всех крейтов
workspace, от которых он зависит) записано в `paths` между сгенерированными маркерами:

```yaml
    paths:
      # BEGIN crate:pa-ffi (tools/ci/affected.py sync-paths)
      - "core/crates/pa-discovery/**"
      - "core/crates/pa-ffi/**"
      # END crate:pa-ffi
```

`python3 tools/ci/affected.py sync-paths` переписывает эти блоки из `Cargo.toml`.
`workflow-lint.yml` запускается при любом изменении `**/Cargo.toml`. Его job «Workflow lint
(hygiene)» прогоняет юнит-тесты инструментов и падает на устаревшем блоке (`sync-paths --check`).
Это быстрая проверка: имя попадает под «hygiene», и `land.py` не сольёт PR, пока она красная.
Так новая path-зависимость не проходит незамеченной. Это важно: у `android-core.yml` и
`apple-core.yml` нет push-триггера, и с устаревшим блоком они не шли бы для нового крейта вообще.
Неизвестный пакет раскрывается в `**`, и набор идёт целиком.

Ограничение GitHub: фильтр `paths` смотрит только первые 300 изменённых файлов, и у PR, и у push.
В огромном PR workflow может не стартовать. У части workflow нет и push-сети: `linux-packages`,
`android-core`, `apple-core`, `soak`, `site` идут только на PR или вручную (`libsmb2`, `ffmpeg`,
`libmpv` ещё и из релизных workflow). Поэтому в `hygiene.yml` есть шаг «Workflows the paths
filter skipped». В PR больше 300 файлов она находит workflow, входы которых PR меняет
(`affected.py large-pr`), и сверяет со списком запусков для вершины PR (Actions API, токен только
на чтение). Если какого-то запуска нет, она падает и называет его. Его запускают вручную
(`gh workflow run <file> --ref <ветка>`) или делят PR. Проверка быстрая и блокирует слияние.

## Тесты приложения Flutter: `flutter_impacted.py`

Задача `discover` во `flutter.yml` на PR сравнивает merge-коммит PR с вершиной базовой ветки
(`HEAD^1`). Только stdlib Python, Flutter SDK не нужен.

1. Строит граф импортов Dart по всем пакетам `clients/flutter/**` и `design/flutter/**`:
   `import`, `export`, `part`, URI `package:` пакетов воркспейса и относительные, условные
   импорты тоже.
2. Выбирает тестовый файл, если он изменён сам, если он транзитивно достаёт изменённый файл
   (через пакеты и их barrel-файлы) или если он назван по изменённому файлу
   (`lib/x/foo_screen.dart` → `test/**/foo*_test.dart`).
3. **Хабы.** Обход не идёт через сборочные файлы приложения: `lib/main.dart`, `lib/app.dart`,
   `lib/shell/**`, `lib/screens/routes.dart`, `lib/services/app_services.dart`,
   `test/support/test_app.dart`. Хабом считается и любой файл приложения, который импортирует
   не меньше 30 файлов воркспейса (сейчас `settings_screen.dart`). Каждый тест целого
   приложения (`testApp()`) достаёт через них все экраны. Без отсечки средний файл `lib/`
   выбирал бы 165 из 201 теста, с ней — 67. Тест, который доходит до изменения только через
   хаб, на PR не выбирается. Например, он поднимает всё приложение и переходит на изменённый
   экран, не импортируя его. Такой тест ловит полный прогон после слияния.
4. Файлы, которых нет в графе:
   - golden-картинка, фикстура или исходник раннера выбирают тесты, которые их называют: по
     имени файла или по шаблону строки с `$var` (`'goldens/shell_$name.png'`);
   - тесты, которые сканируют `Directory('lib')` (линт-тесты), выбираются при любом изменении
     Dart в `lib/` своего пакета;
   - изменение ядра Rust (`core/crates/**`, `Cargo.*`) выбирает тесты с настоящим ядром
     (`test/support/native_library.dart`);
   - файл вне дерева Flutter выбирает тесты, которые читают его по имени
     (`docs/legal/privacy-policy.md` → `settings_about_test.dart`);
   - платформенные каталоги без упоминаний в тестах (`android/`, `linux/`…) и Markdown тестов
     не выбирают.
5. **Строки ARB.** Почти каждая задача добавляет ключи. Если каждый изменённый `.arb` только
   добавляет ключи, выбираются тесты l10n (`test/l10n*_test.dart` и `test/text_scale*_test.dart`
   прогоняют все локали) плюс тесты Dart-файлов с новыми ключами. Существующие ключи и их
   `@`-метаданные при этом не меняются и не удаляются. Правка или удаление строки — полный набор.

**Полный набор (fail-open)**, если изменилось:

- `pubspec.yaml` или `pubspec.lock` любого пакета, `analysis_options.yaml`, `dart_test.yaml`,
  `build.yaml`, `l10n.yaml`, `flutter_test_config.dart`, `flutter_rust_bridge.yaml`;
- правка или удаление строки ARB, `lib/l10n/*.dart`;
- привязки FRB `pa_core/lib/src/rust/**` и хук сборки `pa_core/hook/**`;
- что угодно в `design/flutter/**` (pa_design), `design/fonts/**`, `fonts-fetch.mjs`;
- вход, оболочка, роутер и тема: `main.dart`, `app.dart`, `lib/shell/**`, `routes.dart`,
  `app_services.dart`, `lib/theme/**`, `assets/**`;
- клавиши и геймпад всего приложения: `lib/widgets/tv_focus.dart`, `lib/tv_mode/**` (BUG-342);
- тестовый хелпер (не `_test.dart` в `test/`), до которого доходят не меньше **40** тестовых
  файлов (`FLUTTER_IMPACTED_HELPER_FANIN`). `test_app.dart` достают 162 из 201, следующие
  хелперы — не больше 8, так что порог отделяет «общий для всех» от узкого фейка;
- фикстура в `test/` или ассет, который не называет ни один тест;
- сам инструмент, `flutter_shard.py`, тайминги шардов, `quarantine.*`, `flutter.yml`;
- любая ошибка инструмента.

`discover` отдаёт `app_mode` (`full`, `some` или `none`) и список файлов. Число шардов на
флейвор зависит от выбора: до 25 файлов — 1, до 70 — 2, до 200 — 3, больше или весь набор — 4. Каждый шард сначала
собирает ядро Rust в хуке `pa_core`, это 1–6 мин. При `none` задачи `app tests` пропускаются, а
в сводке запуска написано «no impacted tests». `flutter_shard.py --files` делит выбранный
список по таймингам так же, как полный.

**Build smoke** (Linux, Android) на PR запускается при изменении входов сборки:
`pubspec*`, каталогов `android/`, `ios/`, `linux/`, `macos/`, `windows/` приложения и плагинов,
CMake, Gradle, `pa_core` (FRB и нативная часть), `packaging/app/**`, шрифтов, ядра Rust,
`flutter.yml`, а для iOS-сборки с нашим libmpv (BUG-094) — `clients/apple/MPVLGPL/scripts/**`,
`libmpv.yml` и его рецептов (`tools/mpv/**`, `tools/ffmpeg/**`, `tools/ci/prebuilt.sh`). Список — `BUILD_PATTERNS` в инструменте.

На 28 последних слитых PR с изменениями во Flutter (2026-12-03) получилось: 20 — полный набор,
7 — часть (1–124 файла из ~200), 1 — ни одного файла. Чаще всего полный набор вызывали правки
`test_app.dart`, привязки FRB, `main.dart`, pa_design и правки строк ARB. На таких PR экономия
идёт за счёт остального: нет 16 гейтов, `check (…)` только по затронутым проектам, нет build
smoke и Flavors для UI-правок, Rust по крейтам.

### После слияния: изменение только ядра Rust

На PR `flutter.yml` ядро Rust не запускает: в его `pull_request.paths` нет `core/crates/**`.
Раньше не запускал и push, и тесты Flutter с настоящим ядром (`*_rust_test.dart`, тесты
`pa_core` и `pa_library`) после правки только ядра не шли нигде. Теперь у push в `main` в
`paths` есть `core/crates/**`, `Cargo.toml`, `Cargo.lock`, `rust-toolchain.toml` и `.cargo/**`.

Шаг «Push that changes only the Rust core?» смотрит squash-коммит (`HEAD^1..HEAD`). Если в нём
нет ни одного входа Flutter из push-фильтра (`clients/flutter/**`, `design/flutter/**`,
`design/fonts/**`, `fonts-fetch.mjs`, `packaging/app/**`, входы libmpv для iOS, `flutter.yml`,
`libmpv.yml`), запуск выборочный:

- тесты приложения выбирает тот же `flutter_impacted.py`: изменение ядра достаёт хелпер
  `test/support/native_library.dart`, то есть все тесты с настоящим ядром (сейчас 6 файлов,
  1 шард на флейвор);
- `check (…)` — только `pa_core` и `pa_library`: их тесты вызывают ядро;
- build smoke не идёт: ядро для Android и Linux на push собирает `flavors.yml`.

Если push меняет и Flutter, или шаг не смог определить изменения, идёт полный набор, как раньше.
Кэш сборки ядра в хуке `pa_core` на `main` сохраняется и здесь.

## Тесты Rust: `rust_impacted.py`

Задача `plan` в `rust.yml` на PR:

1. Читает каталоги и зависимости крейтов из `cargo metadata --no-deps` (stable cargo раннера,
   `--offline`). Если не вышло — из `Cargo.toml` (тот же разбор, что в `affected.py`).
2. Сопоставляет изменённые файлы крейтам (самый глубокий каталог крейта). Файлы, которые тесты
   читают из-за пределов своего крейта (`include_str!`, `CARGO_MANIFEST_DIR/../..`), идут через
   `EXTRA_INPUTS`: `tools/recognition-eval/**`, фикстуры `pa-metadata`,
   `clients/apple/TVApp/project.yml`, `config/**`, `tools/remote-config/**`, `tools/qa/media/**`,
   `docs/dev/db.md`, `tools/ci/prebuilt.sh`. Тест `test_rust_impacted.py` ищет такие чтения в
   коде и падает, если новое не учтено.
3. Выбирает изменённые крейты и все крейты, которые от них зависят (обычные, build- и
   dev-зависимости, транзитивно). Это ровно то, что выбирает фильтр nextest `rdeps()`.

Задача `nextest` собирает только эти пакеты (`-p …`) и запускает
`-E 'rdeps(a) | rdeps(b)'` через обёртку карантина (`quarantine.py nextest`, #566). Доктесты —
с тем же `-p`. Шаги с настоящими библиотеками идут только при затронутом крейте:
pa-player-io (prebuilt libmpv), pa-secrets (Secret Service), pa-server-notice (D-Bus).

**Весь воркспейс (fail-open)**, если изменились корневой `Cargo.toml`, `Cargo.lock`,
`rust-toolchain*`, `.cargo/**`, `.config/**` (в том числе `nextest.toml`), `rustfmt.toml`
и `clippy.toml` в корне, сам инструмент, `affected.py`, `quarantine.*` или `rust.yml`. Ещё —
если `.rs` или `Cargo.toml` не принадлежит ни одному крейту, и при любой ошибке. Остальные
файлы вне крейтов ничего не выбирают: Dart-половина смешанного PR, Docker-файлы, документы,
`core/fuzz/` (это не воркспейс, его собирает `fuzz.yml`).

## Карта зависимостей: область → пути → workflow

Замыкания крейтов на 2026-12-03. Источник истины — `Cargo.toml` и блоки `crate:` в workflow.

| Замыкание | Крейты `core/crates/` |
|---|---|
| `crate:pa-ffi` (Apple и Android через UniFFI) | pa-ffi, pa-discovery, pa-flavor, pa-model, pa-playback, pa-proxy, pa-runtime, pa-secrets, pa-smb2, pa-vfs, pa-vfs-smb |
| `crate:pa-server` (сервер, образ) | `server/` и 36 крейтов: все, кроме pa-ffi, pa-flavor, pa-frb, pa-log, pa-lyrics, pa-playback, pa-remote-config, pa-scrobble, pa-skip, pa-trailers, pa-trakt, pa-twitch, pa-twitch-archive, pa-twitch-chat, pa-twitch-live, pa-update |
| pa-frb (Flutter через FRB) | все 52 крейта, поэтому в шаблонах `core/crates/**` |

| Область | Что меняется | Тяжёлые workflow | Лёгкие workflow |
|---|---|---|---|
| Приложение Flutter | `clients/flutter/**`, `design/flutter/**`, `design/fonts/**`, `packaging/app/**` | `flutter` (внутри — только затронутое); `flavors` — только входы сборки; `soak`, `netem` — только движок плеера (`pa_player/lib/src/engine`), `app/linux`, soak-инструменты; `pa-core` — только `packages/pa_core` | `roadmap` (`app/lib`, `pa_player/lib`), `legal` (`app/assets`, `pubspec.lock`) |
| Ядро, общее для всех клиентов | крейты из замыкания `crate:pa-ffi` | `apple-core`, `android-core`, `ffi-bindings`, `pa-core`, `flavors`, `server` (если крейт в `crate:pa-server`), `rust` | `deps` (только `Cargo.toml`) |
| Ядро, только Flutter и сервер (Twitch, библиотека, синхронизация, метаданные…) | крейт вне `crate:pa-ffi` | `pa-core`, `flavors`, `rust`, `server` (если в `crate:pa-server`), `fuzz` (парсеры из его списка), `libsmb2` (`pa-smb2`, `pa-vfs-smb`) | `parser-external` (`pa-recognition`), `recognition-eval` (крейты и файлы распознавания) |
| Сервер | `server/**`, `packaging/server/**` | `server`, `rust`, `fuzz` (парсеры сервера) | `openapi` (`docs/api/**`), `site` |
| Зависимости Rust | `Cargo.toml`, `Cargo.lock`, `rust-toolchain.toml`, `.cargo/**` | все, что собирают Rust: `apple-core`, `android-core`, `ffi-bindings`, `pa-core`, `flavors`, `server`, `rust` | `deps`, `legal`, `workflow-lint` (блоки `crate:`) |
| Apple | `clients/apple/**`, `clients/flutter/packages/pa_player_apple/**`, `design/*/generated/apple/**` | `apple-core` | `legal` (`clients/apple/**`) |
| Нативные библиотеки | `tools/mpv/**`, `tools/ffmpeg/**`, `tools/libsmb2/**`, `tools/media3-ffmpeg/**`, `tools/ci/prebuilt.sh` | `libmpv`, `ffmpeg`, `libsmb2`, `apple-core` (libmpv/FFmpeg), `flutter` (iOS-сборка с libmpv; без `libsmb2`, `media3-ffmpeg`), `server` (FFmpeg сервера) | `legal` (`tools/*/versions.sh`) |
| Apple tvOS (вход тестов pa-ffi) | `clients/apple/TVApp/project.yml` (`include_str!` в `pa-ffi/src/discovery.rs`) | `ffi-bindings`, `apple-core`, `rust` | — |
| Привязки | `tools/bindings/**`, `core/justfile` | `apple-core`, `android-core`, `ffi-bindings`, `pa-core` | — |
| Дистрибутив | `distro/**` | `distro`, `distro-iso` | `distro-go` (`installer`, `updated`, `admin`) |
| Пакеты Linux | `packaging/linux/**`, `packaging/app/linux/**` | `linux-packages`, `flutter` (`packaging/app/**`) | — |
| Дизайн | `design/**` | `flutter` (`design/flutter`, шрифты), `apple-core` (сгенерированные Apple-ассеты) | `design`, `legal`, `site` (web-токены) |
| QA-инструменты | `tools/qa/**` | `apple-core` (`tools/qa/media/**`), `libmpv` (эталоны субтитров), `netem`, `soak`, `rust` и `real-libs` (`tools/qa/media/**`) | `test-media`, `roadmap` (каталог) |
| Документация | `docs/**`, `*.md` | — (`!**/*.md` в Rust- и Apple-наборах); исключения: `docs/dev/db.md` → `rust`, `docs/legal/privacy-policy.md` → `flutter` | `roadmap` (`ROADMAP.md`, `test-catalog.md`), `openapi`, `site` |
| CI | `.github/workflows/<w>.yml`, `tools/ci/*` | сам `<w>`; `flutter_impacted.py`/`flutter_shard.py` → `flutter`; `rust_impacted.py`/`affected.py`/`quarantine.*` → `rust` | `workflow-lint` (`.github/**`, инструменты CI, `**/Cargo.toml`) |

Всегда, без фильтров: `dco`, `hygiene` (на каждом PR), `progress` (метаданные PR).

`progress.yml` (страница прогресса) получает события PR через `pull_request`, а не
`pull_request_target`. GitHub по умолчанию запрещает `pull_request_target` в публичных
репозиториях, и с 2026-12-03 каждый такой запуск заканчивался `startup_failure`. Задача
по-прежнему берёт `main`, а не код PR, и читает PR только через `gh pr list`. PR из форков
она пропускает: у них токен только на чтение. Их подхватит следующий push в `main` или
запуск по расписанию раз в 3 часа.

`deps.yml` на PR запускается только при изменении `Cargo.toml`, `Cargo.lock`, `.cargo/**` и
`rust-toolchain.toml`. Push в `main` и ежедневное расписание проверяют всё.

## Как добавить workflow или вход

- Новый workflow: `on.pull_request.paths` с его входами; у push — свои фильтры или без них.
  Добавьте имя в `HEAVY` в `tools/ci/test_affected.py`, если набор тяжёлый.
- Набор зависит от крейта Rust — добавьте пустой блок `# BEGIN crate:<пакет> (…)` /
  `# END crate:<пакет>` и запустите `python3 tools/ci/affected.py sync-paths`.
- Тест Rust читает файл вне своего крейта — добавьте путь в `EXTRA_INPUTS`
  (`rust_impacted.py`) и в `paths` у `rust.yml`.
- Тест Flutter читает файл не через импорт — назовите файл в тесте (имя или шаблон строки), и
  выбор его увидит. Добавьте путь в `paths` у `flutter.yml`, если файл вне дерева Flutter.
- Сомневаетесь, входит ли файл в набор, — добавьте его. Лишний запуск дешевле пропущенной
  поломки: её поймает только прогон после слияния.

Проверить локально:

```sh
git diff --name-only origin/main... > /tmp/changed.txt
python3 tools/ci/flutter_impacted.py --files /tmp/changed.txt --base origin/main --json
python3 tools/ci/rust_impacted.py --files /tmp/changed.txt --json
python3 tools/ci/affected.py sync-paths --check
python3 -m unittest tools/ci/test_affected.py tools/ci/test_flutter_impacted.py tools/ci/test_rust_impacted.py
```

Для цикла разработки агентов есть свой выбор, быстрее и смелее:
[`tools/dev/test-affected.sh`](agent-test-loop.md).

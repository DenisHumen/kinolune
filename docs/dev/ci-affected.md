<!-- SPDX-License-Identifier: MPL-2.0 -->

# CI только для затронутого (affected-only)

> Обновлено 2026-12-03. Общая тест-стратегия — [testing.md §6](testing.md#6-ci-что-и-когда-запускается);
> локальный цикл агентов — [agent-test-loop.md](agent-test-loop.md).

Полный CI одного PR занимает 60–90 минут, а PR приземляются по одному. Поэтому PR запускает
только те наборы тестов, входные файлы которых он меняет. Так делают Bazel и Nx: PR, который
трогает только `clients/flutter/app/lib/features/twitch`, не собирает Apple-симуляторы, libmpv
и FFmpeg, ISO дистрибутива и образ сервера.

Полный набор запускается всегда:

- на PR пакетной очереди (ветка `queue/…`): он проверяет несколько PR вместе поверх текущего `main`;
- на push в `main` (с прежними фильтрами путей у push), по расписанию, при ручном запуске
  (`workflow_dispatch`), в `merge_group` и при вызове из другого workflow (`release-app.yml`,
  `prebuilt.yml`, `apple-core.yml` → `libmpv.yml`).

## Как это устроено

PR-триггеры остаются прежними: тяжёлые workflow запускаются один раз, на `opened`, `reopened`
и `ready_for_review`. По `synchronize` они не запускаются. Исключения — `pa-core.yml`, `fuzz.yml`
и `linux-packages.yml`: они запускаются и на `synchronize`.

В списке событий обязательно должен быть `ready_for_review`. Все задачи пропускаются на
черновике, а PR очереди открывается черновиком и потом помечается готовым. Workflow без
`ready_for_review` на PR очереди всегда пропущен и пакет не проверяет. Поэтому у `pa-core.yml`
и `deps.yml` событие `ready_for_review` теперь указано явно.

На черновике пропускается и сама задача `affected`: она не занимает раннер, пока PR не готов.

**Лёгкие workflow** (секунды или несколько минут) фильтруются штатным `on.pull_request.paths`.
На PR очереди они запускаются, только если их пути менял кто-то из участников пакета. Diff PR
очереди — это объединение diff всех участников, так что этого достаточно.

**Тяжёлые workflow** не используют `paths` в `pull_request`, потому что фильтр путей не может
учесть имя ветки. Вместо него первая задача `affected` вызывает переиспользуемый
[`.github/workflows/affected.yml`](../../.github/workflows/affected.yml). Он:

1. сразу отвечает `run=true` вне PR, для веток `queue/…` и при `force` (вызов из другого workflow);
2. иначе делает разреженный checkout merge-коммита PR. Скачиваются только `tools/ci/` и все
   `Cargo.toml`, глубина 2, без содержимого остальных файлов;
3. сравнивает изменённые файлы (`git diff HEAD^1 HEAD`, merge-коммит против вершины базовой
   ветки) с шаблонами workflow через [`tools/ci/affected.py`](../../tools/ci/affected.py).

Корневые задачи workflow получают `needs: affected` и условие
`needs.affected.outputs.run == 'true' && (…прежнее условие…)`. Остальные задачи пропускаются
вслед за ними. Если задача ничего не затронула, workflow завершается со статусом «успех»: все
задачи, кроме `affected`, пропущены. Обязательных проверок в правилах ветки нет. Лендер требует
только, чтобы последний запуск каждого workflow не упал, так что пропуск ничего не блокирует.

Шаблоны записываются в синтаксисе GitHub `paths`: `*` — внутри сегмента пути, `**` — через
сегменты, `!` — исключение, побеждает последний подошедший шаблон. Есть одно расширение:

- `crate:<пакет>` — каталоги этого пакета Cargo и всех крейтов workspace, от которых он зависит:
  транзитивно, обычные и build-зависимости, включая `target.*` и `workspace = true`.
  Dev-зависимости учитываются только у самого пакета. Замыкание читается из `Cargo.toml` во время
  запуска, поэтому новая path-зависимость попадает в фильтр без правки workflow.

Если поменялись сами `affected.yml` или `affected.py`, запускаются все тяжёлые workflow.
Тесты `affected.py` (`tools/ci/test_affected.py`, с проверками на настоящих workflow) идут в
`workflow-lint.yml`.

`crate:<пакет>` с неизвестным пакетом (крейт переименован или удалён) не роняет проверку, а
раскрывается в `**` с предупреждением: набор запускается целиком, пока шаблон не поправят.

Проверить шаблоны локально:

```sh
PATTERNS='crate:pa-ffi' python3 tools/ci/affected.py expand          # во что раскрывается
git diff --name-only origin/main... | \
  PATTERNS="$(cat my-patterns.txt)" python3 tools/ci/affected.py match --files -
python3 -m unittest tools/ci/test_affected.py
```

## Карта зависимостей: область → пути → workflow

Замыкания крейтов на 2026-12-03. Источник истины — `Cargo.toml`, таблица только поясняет.

| Замыкание | Крейты `core/crates/` |
|---|---|
| `crate:pa-ffi` (Apple и Android через UniFFI) | pa-ffi, pa-discovery, pa-flavor, pa-model, pa-playback, pa-proxy, pa-runtime, pa-secrets, pa-smb2, pa-vfs, pa-vfs-smb |
| `crate:pa-server` (сервер, образ) | `server/` и 36 крейтов: все, кроме pa-ffi, pa-flavor, pa-frb, pa-log, pa-lyrics, pa-playback, pa-remote-config, pa-scrobble, pa-skip, pa-trailers, pa-trakt, pa-twitch, pa-twitch-archive, pa-twitch-chat, pa-twitch-live, pa-update |
| pa-frb (Flutter через FRB) | все 52 крейта, поэтому в шаблонах `core/crates/**` |

| Область | Что меняется | Тяжёлые workflow (gate `affected`) | Лёгкие workflow (`paths`) |
|---|---|---|---|
| Приложение Flutter | `clients/flutter/**`, `design/flutter/**`, `design/fonts/**`, `packaging/app/**` | `flutter`, `flavors`; `soak`, `netem` — только движок плеера (`pa_player/lib/src/engine`), `app/linux`, soak-инструменты; `pa-core` — только `packages/pa_core` | `roadmap` (`app/lib`, `pa_player/lib`), `legal` (`app/assets`, `pubspec.lock`) |
| Ядро, общее для всех клиентов | крейты из замыкания `crate:pa-ffi` | `apple-core`, `android-core`, `ffi-bindings`, `pa-core`, `flavors`, `server` (если крейт в `crate:pa-server`), `rust` | `deps` (только `Cargo.toml`) |
| Ядро, только Flutter и сервер (Twitch, библиотека, синхронизация, метаданные…) | крейт вне `crate:pa-ffi` | `pa-core`, `flavors`, `rust`, `server` (если в `crate:pa-server`), `fuzz` (парсеры из его списка), `libsmb2` (`pa-smb2`, `pa-vfs-smb`) | `parser-external` (`pa-recognition`) |
| Сервер | `server/**`, `packaging/server/**` | `server`, `rust`, `fuzz` (парсеры сервера) | `openapi` (`docs/api/**`), `site` |
| Зависимости Rust | `Cargo.toml`, `Cargo.lock`, `rust-toolchain.toml`, `.cargo/**` | все, что собирают Rust: `apple-core`, `android-core`, `ffi-bindings`, `pa-core`, `flavors`, `server`, `rust` | `deps`, `legal` |
| Apple | `clients/apple/**`, `clients/flutter/packages/pa_player_apple/**`, `design/*/generated/apple/**` | `apple-core` | `legal` (`clients/apple/**`) |
| Нативные библиотеки | `tools/mpv/**`, `tools/ffmpeg/**`, `tools/libsmb2/**`, `tools/media3-ffmpeg/**`, `tools/ci/prebuilt.sh` | `libmpv`, `ffmpeg`, `libsmb2`, `apple-core` (libmpv/FFmpeg), `server` (FFmpeg сервера) | `legal` (`tools/*/versions.sh`) |
| Apple tvOS (вход тестов pa-ffi) | `clients/apple/TVApp/project.yml` (`include_str!` в `pa-ffi/src/discovery.rs`) | `ffi-bindings`, `apple-core`, `rust` | — |
| Привязки | `tools/bindings/**`, `core/justfile` | `apple-core`, `android-core`, `ffi-bindings`, `pa-core` | — |
| Дистрибутив | `distro/**` | `distro`, `distro-iso` | `distro-go` (`installer`, `updated`, `admin`) |
| Пакеты Linux | `packaging/linux/**`, `packaging/app/linux/**` | `linux-packages`, `flutter` (`packaging/app/**`) | — |
| Дизайн | `design/**` | `flutter` (`design/flutter`, шрифты), `apple-core` (сгенерированные Apple-ассеты) | `design`, `legal`, `site` (web-токены) |
| QA-инструменты | `tools/qa/**` | `apple-core` (`tools/qa/media/**`), `libmpv` (эталоны субтитров), `netem`, `soak` | `test-media`, `roadmap` (каталог) |
| Документация | `docs/**`, `*.md` | — (`!**/*.md` в Rust- и Apple-наборах) | `roadmap` (`ROADMAP.md`, `test-catalog.md`), `openapi`, `site` |
| CI | `.github/workflows/<w>.yml` | сам `<w>`; `affected.yml` и `affected.py` — все тяжёлые | `workflow-lint` (`.github/**`) |

Всегда, без фильтров: `dco`, `hygiene` (на каждом PR), `progress` (метаданные PR).

`rust.yml` с самого начала делит работу через `dorny/paths-filter`: задача `changes` и сводка
`all-green`. Для веток `queue/…` её выход `rust` теперь тоже всегда `true`.

`deps.yml` раньше запускался на каждом PR и на каждом push в него. Теперь на PR он запускается
только при изменении `Cargo.toml`, `Cargo.lock`, `.cargo/**` и `rust-toolchain.toml`. Push в
`main`, очередь и ежедневное расписание по-прежнему проверяют всё. Заодно новая уязвимость
в RustSec больше не роняет посторонние PR.

## Как добавить workflow или вход

- Новый **тяжёлый** workflow: в `pull_request` не пишите `paths`, добавьте задачу `affected`
  (как в `server.yml`) и `needs: affected` с условием в корневые задачи. Если у workflow есть
  задача-сводка с `always()`, добавьте `affected` в её `needs` и проверку
  `needs.affected.outputs.run == 'true'` в её условие (как `flutter-green`). Иначе при пропуске
  сводка упадёт.
- Если workflow можно вызвать через `workflow_call`, добавьте вход `called` (по умолчанию `true`)
  и передайте `force: ${{ inputs.called == true }}`. Вызванный workflow должен собирать всё.
- Новый **лёгкий** workflow: обычный `paths`.
- Набор зависит от крейта Rust — пишите `crate:<пакет>`, а не перечень каталогов.
- Тест читает файл вне своего крейта (`include_str!`, `include_bytes!`, `build.rs`) — добавьте
  этот файл в шаблоны набора и строку в карту выше. `crate:` видит только каталоги крейтов.
- Сомневаетесь, входит ли файл в набор, — добавьте его. Лишний запуск дешевле пропущенной поломки:
  пропущенное поймает только PR очереди.

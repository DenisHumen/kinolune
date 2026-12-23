<!-- SPDX-License-Identifier: MPL-2.0 -->

# AGENTS.md — инструкции для AI-агентов

Общие правила для любого агента (Claude Code, Codex, Cursor, Copilot и др.), который работает в этом репозитории. Правила владельца и заметки для Claude Code — в [.claude/CLAUDE.md](.claude/CLAUDE.md); для людей — [.github/CONTRIBUTING.md](.github/CONTRIBUTING.md). В каталогах областей лежат свои короткие `AGENTS.md` с командами сборки и тестов: [core/](core/AGENTS.md), [clients/flutter/](clients/flutter/AGENTS.md), [clients/apple/](clients/apple/AGENTS.md), [server/](server/AGENTS.md), [distro/](distro/AGENTS.md). Ближайший к изменяемому файлу `AGENTS.md` уточняет этот.

## Структура репозитория

С 2026-11-25 (REPO-014, [ADR-0168](docs/adr/0168-tidy-repository-root.md), [подробно](docs/dev/repo-layout.md)) в корне только то, что обязано там лежать:

| Где | Что |
|---|---|
| `core/`, `server/`, `clients/`, `distro/`, `packaging/`, `design/`, `docs/` | код и документация по областям |
| `tools/` | инструменты: сборка FFmpeg/mpv/libsmb2, `roadmap/`, `release/`, `qa/` (тестовые медиа — `tools/qa/media/`, модуль `just tests::…`), `anime-mappings/` (бывш. `data/`), `desktop-player-spike/` (бывш. `spikes/desktop-player`) |
| `config/` | подписанный удалённый конфиг; **не переносить** — адрес вшит в выпущенные сборки |
| `.github/` | workflows, шаблоны, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `gitleaks/` |
| `.config/` | `mise.toml`, `xcode-version`, `nextest.toml` |
| `.cargo/` | `deny.toml` (`cargo deny check` находит его сам), `audit.toml` |
| `.claude/CLAUDE.md` | правила владельца для Claude Code |
| `.justfile` | корневой justfile (только `mod`-строки) |

Каталогов `site/`, `spikes/`, `data/`, `tests/` больше нет — не создавайте их заново.

Облачные функции Kinolune+ живут в приватном репозитории бэкенда; здесь только клиентские интерфейсы ([подробно](docs/dev/repo-layout.md#облачные-функции-kinolune)).

## Проект за минуту

Свободный медиаплеер для всех платформ (MPL-2.0): Rust-ядро (`core/`), Flutter-приложение (`clients/flutter/`), нативные плееры (`clients/{android,apple,desktop}/`), медиасервер (`server/`), NAS-ОС (`distro/`). Всё основное работает у пользователя локально и бесплатно; функции нашего бэкенда (пуши, доступ вне дома, облако) — только в подписке Kinolune+ (решение владельца 2026-12-01). Решения — [docs/STRATEGY.md](docs/STRATEGY.md) и [docs/adr/](docs/adr/), backlog — [docs/ROADMAP.md](docs/ROADMAP.md).

## Как взять задачу

1. `git fetch origin`. Найдите задачу (`just roadmap next`; файлы задач — `docs/tasks/<направление>/<ID>.md`, план — [docs/roadmap/plan.md](docs/roadmap/plan.md), см. [docs/ROADMAP.md](docs/ROADMAP.md)), у которой все `deps` отмечены `[x]` в `main` и нет открытого PR:
   ```bash
   gh pr list --search "[CORE-012] in:title" --state open
   ```
   Задачи `(owner)` и `(blocked: DEC-…)` не брать.
2. Прочитайте «Что», «done when» и `ref:` задачи, ADR по теме и правила §0.3–0.5 ROADMAP.
3. Займите задачу одной командой — она сразу создаёт worktree, ветку от свежего `origin/main`, пустой подписанный коммит-заявку, push и draft PR (открытый draft PR с `[ID]` в заголовке и есть отметка «в работе»):
   ```bash
   just roadmap claim CORE-012 --slug hlc-clock --summary "add HLC clock and LWW merge" \
     --trailer "Co-Authored-By: <агент> <email>"
   # то же без just: python3 tools/roadmap/roadmap.py claim CORE-012 …; сначала можно --dry-run
   ```
   `claim` читает ROADMAP из `origin/main` и отказывает (код 1), если задача сделана, `(owner)`, `(blocked: …)`, у неё открыты `deps`, уже есть открытый PR с `[ID]` (кроме черновика, не обновлявшегося 3 дня — такая задача считается брошенной и её можно забрать, REPO-018) или удалённая ветка `*/<ID>-*`. Код 3 — две заявки разошлись на секунды и первая чужая: закройте свой PR и возьмите другую задачу. Если заявка упала после push (ветка есть, PR нет) — повторите ту же команду: она продолжит заявку и откроет PR (или удалите ветку `git push origin --delete <ветка>`). Worktree по умолчанию — `.claude/worktrees/<ID>` в основном клоне (`--worktree` меняет путь). Ветка `<type>/<ID>-<slug>`, type ∈ `feat|fix|docs|ci|build|chore|test|refactor|perf` (по умолчанию `feat`, для `BUG-*` — `fix`, и scope нужно указать `--scope`). Несколько задач в одном PR — заявка по первому ID, остальные ID допишите в заголовок.
   Задачи ещё нет в плане (нашли баг) — номер не придумывайте, его выдаст `claim`: `just roadmap claim BUG --new "[P2] Что сломано" --scope lib --slug lost-position` (учитывает `main`, открытые PR и ветки, REPO-021). Раздаёте задачи агентам — заявка сначала, для каждой. CI (`Task is not taken`) краснеет, если задачу держит более старый открытый PR; два PR одной задачи нарочно — строка «Вместе с #N» в описании второго.
4. Сразу после заявки работайте в созданном worktree; тело draft PR дополните по [шаблону](.github/pull_request_template.md) (`gh pr edit`). Без `claim` (нет `gh`) — вручную: `git worktree add … -b <ветка> origin/main`, пустой коммит `git commit -s --allow-empty -m "chore: claim [<ID>]"`, push, `gh pr create --draft` с заголовком `<type>(<scope>): <summary> [<ID>]`.
5. Меняйте только каталоги своего workstream (ROADMAP §0.4). Горячие файлы (§0.5: корневые `Cargo.toml`, `.justfile`, `pubspec.yaml`, роутер, `.arb`, `ROADMAP.md`) — только минимальные добавляющие правки по правилам таблицы. Новые записи в `.arb` и `tools/qa/catalog_allowlist.txt` вставляйте на их место по сортировке, не в конец: `tools/dev/sort-shared-files --fix` (CI проверяет, подробно — [docs/dev/shared-files.md](docs/dev/shared-files.md)). Нужна правка в чужом каталоге — минимальная и с пометкой в PR.
6. **Одна задача — один файл** (REPO-018): в том же PR поставьте `[x]` в файле своей задачи и перенесите его в `docs/tasks/done/<направление>/` (`git mv`); заметки о ходе — в `docs/roadmap/notes/<ID>.md`; проверки на другой системе — `docs/checks/<система>/<ID>.md`. Общие файлы (план, этот файл) в PR задачи не правьте. Новая задача — новый файл `docs/tasks/<направление>/<ID>.md` (формат — §0.1 плана) отдельным коммитом `docs(roadmap): add <ID>`.
7. Перед готовностью: rebase на `origin/main`; локально зелёные тесты изменённых файлов и формат/линтер затронутых крейтов и пакетов (см. «Тесты и CI без лишних токенов» ниже); в описании PR честно указано, что проверено и на каких платформах, а что нет. Полный набор из таблицы «Команды проверки» прогоняет CI, его зелёный статус проверяет координатор при слиянии, не агент.

## Коммиты

- [Conventional Commits](https://www.conventionalcommits.org/) на английском; scope — workstream в нижнем регистре (`core`, `ui`, `play-and`, `repo`, `ci`…).
- Всегда `git commit -s` (DCO). `Signed-off-by` — человек, который запустил агента и отвечает за вклад. Агент указывается трейлером `Co-Authored-By: <агент> <email>`.
- Не переписывать чужие коммиты и `main`, не делать force-push в `main`, не мержить свои PR, не запускать релизные workflow (окружения `release` и `store` требуют подтверждения владельца).
- Никогда не одобрять запуск workflow из форков (`gh run approve`, кнопка «Approve and run») — это решение мейнтейнера после чтения изменений в `.github/`. Задачи на собственном раннере (`kinolune-175-*`) — без секретов и прав на запись; правила и проверка — `tools/ci/self-hosted/README.md`, `tools/ci/check_self_hosted.py`.

## Команды проверки

Новая машина: инструменты, шрифты, сборка и запуск каждой платформы — [docs/dev/setup.md](docs/dev/setup.md).

Инструменты: Rust (версия закреплена в `rust-toolchain.toml`), [`just`](https://github.com/casey/just), Python 3 для `reuse` и `pre-commit`. Остальное — по области (см. `AGENTS.md` области).

| Что | Команда |
|---|---|
| Список рецептов всех областей | `just --list --list-submodules` |
| Rust: формат | `cargo fmt --all --check` |
| Rust: линтер | агенту — `cargo clippy -p <крейт> --all-targets -- -D warnings`; весь workspace (`--workspace`) — CI |
| Rust: тесты | агенту — `cargo nextest run -p <крейт> --test <имя>` (тесты изменённых файлов); весь workspace (`cargo nextest run --workspace`) — CI и люди |
| Лицензии и SPDX | `reuse lint` |
| Зависимости Rust: лицензии (ADR-0005), дубликаты, источники, уязвимости | `cargo deny check` (+ `cargo audit`), конфиг — `.cargo/deny.toml` |
| Секреты и SPDX в изменённых файлах | `pre-commit run --all-files` |

На общей машине ограничивайте параллелизм: `nice cargo … -j4`.

### Тесты и CI без лишних токенов

Подробно и с замерами — [docs/dev/ci-speed.md](docs/dev/ci-speed.md).

- Локально запускайте **только тесты изменённых файлов** (одно правило с [docs/dev/agent-test-loop.md](docs/dev/agent-test-loop.md)): один `flutter test test/<файл>_test.dart`, один `cargo nextest run -p <крейт> --test <имя>`. Полные наборы (`cargo test --workspace`, `flutter test` всего пакета, `tools/dev/test-affected.sh --full`) не запускайте: затронутое на PR и всё после слияния прогоняет CI.
- Вывод держите коротким: `| tail -20`, `| grep`; логи целиком не читайте.
- На draft-PR GitHub запускает только дешёвые проверки (DCO, заголовок PR, Roadmap, Hygiene, Legal; CI-015); тяжёлый CI на черновиках не идёт.
- **Заметки о ходе задачи — в `docs/roadmap/notes/<ID>.md`** (REPO-017): «Сделано частично», «Осталось», «Проверено вживую», ссылки на PR — в свой файл задачи, не под задачей в `docs/ROADMAP.md`. В ROADMAP в PR меняется только галочка (и описание новой задачи). Таблицы счётчиков больше нет — числа даёт `just roadmap progress`.
- **Готово = PR не черновик** (CI-016): когда работа закончена и локальные проверки прошли, подтяните свежий `origin/main` в ветку (merge, без force-push), выполните `gh pr ready` и поставьте метку `train`. С этого момента полный CI идёт на каждый push в PR; автопосадка сливает PR в main сама, как только его CI зелёный (обычно в пределах получаса). Красный CI — чините в том же PR, пока контекст свежий. PR поверх другого PR (цепочкой) не делайте.
- CI после `git push` не опрашивайте: никаких `gh pr checks --watch`, `gh run watch` и циклов `sleep`. Падения CI разбирает тот, кто сливает PR, и возвращает задачу с номером job.

## Обязательно

- Каждый новый исходник начинается с SPDX-заголовка в синтаксисе языка: `// SPDX-License-Identifier: MPL-2.0` (`#` для shell, Python, YAML, TOML; `<!-- -->` для XML и Markdown). Файлы без комментариев и сгенерированный код — запись в [REUSE.toml](REUSE.toml).
- Тесты из `done when` есть и проходят: Rust — `cargo nextest`; Flutter — unit, widget и golden; Android — JUnit и instrumented; Apple — XCTest; Go — `go test`.
- Документация — на русском (пользовательская — на русском и английском); код, идентификаторы, коммиты и заголовки PR — на английском.
- Подписка Kinolune+ в будущем ([ADR-0136](docs/adr/0136-subscription-ready-architecture.md)): код доступа вне дома, синхронизации, уведомлений, ключей провайдеров и ИИ пишется через швы `RemoteAccess`, `SyncBackend`, `Notifier`, `ApiKeySource`, `AiProvider` с бесплатной локальной реализацией по умолчанию; доступность решает только `Entitlements`; никаких платных кнопок, меток и проверок «платности» в коде функций; воспроизведение, источники, медиатека и всё из списка «бесплатно навсегда» не закрываются.
- Новые зависимости — только с совместимой лицензией: MIT, Apache-2.0, BSD, ISC, MPL-2.0, LGPL (только динамическая линковка).
- **Новые экраны и функции — только в стиле редизайна v2** (решение владельца 2026-12-08, DSN-030): роли `KColors` палитры, фон `KBackdrop` (ставится сам), стекло `PaGlass`, карточки `PosterCard`/`LandscapeCard`/`PaCard`, движение `PaMotion`, типографика и скругления темы. Каждый экран проходит чек-лист интуитивности DSN-028 — [docs/design/design-system-v2.md](docs/design/design-system-v2.md); экран в старом стиле — причина вернуть PR.
- **Интерфейсы Kinolune OS — безупречно и без «нейрослопа»** (решение владельца 2026-12-18): графический установщик, веб-управление (ориентир — Proxmox VE) и режим Big Picture проходят все дизайн-скиллы и правила [docs/design/distro-ui-bar.md](docs/design/distro-ui-bar.md).

## Запрещено (ROADMAP §0.3 п.10)

- GPL-код в клиентах. FFmpeg и mpv — только LGPL-сборки, динамически.
- Ассеты, тексты и бренд Infuse/Firecore, Fedora, Dolby/DTS; Apple SF вне Apple-платформ; логотипы сервисов вне их brand guidelines.
- Секреты в git: ключи, токены, пароли, сертификаты. Только `.env.local` (шаблон `.env.example`) и GitHub Secrets — см. [docs/dev/secrets.md](docs/dev/secrets.md).
- Личные данные: имена, email, абсолютные пути домашних каталогов (`/home/<user>`, `C:\Users\<user>`) — в коде, логах, фикстурах и документах.
- Блокировка рекламы Twitch; телеметрия без opt-in; облачные сервисы проекта (ADR-0004).

## Если что-то непонятно

Не угадывайте решения, которые относятся к владельцу (DEC-…, `(owner)`): опишите вопрос в PR в разделе «Решения владельца» и продолжайте с безопасным вариантом по умолчанию.

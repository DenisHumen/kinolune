# project_alpha — дорожная карта и чек-лист разработки

> Версия 1 · 2026-11-13. Источник решений — [`docs/STRATEGY.md`](STRATEGY.md) v2. Если исследование в `docs/research/` расходится со STRATEGY, прав STRATEGY.
>
> **Отменено и в задачи не входит:** облако проекта (04 §2), биллинг, подписки и RevenueCat/Paddle (04 §3), облачный twitch-gateway и EventSub-webhook (06 §1.2–1.4), metadata-шлюз и краудсорс-сервер хэшей (03 §3.5, §4.8), деление функций на free/Pro (01 §1.2). Вместо них — локальные решения: sync по LAN, через папку SMB/WebDAV или через сервер пользователя; запросы к TMDB, Twitch и другим сервисам идут прямо с устройства; донаты.
>
> Ссылки `ref:` указывают на исследования: `01` — продукт и UX, `02` — клиентский стек и плеер, `03` — распознавание, `04` — архитектура, `05` — NAS-дистрибутив, `06` — Twitch, `S` — STRATEGY.

---

## 0. Как пользоваться документом

Этот файл — **единый backlog проекта**. Каждая задача занимает одну строку-чекбокс со стабильным ID и короткими полями. Задачи нарезаны так, чтобы их можно было раздавать параллельным AI-агентам и внешним контрибьюторам: одна задача — одна ветка — один небольшой PR.

### 0.1. Формат задачи

```
- [ ] **CORE-0NN** Короткое название
  - Что: 1–3 строки, что сделать.
  - deps: ID через запятую (или —) · size: S|M|L · parallel: yes|no · веха: M1 · ref: 04 §1.8
  - done when: проверяемые критерии приёмки (тесты, платформы).
```

- **ID стабильны.** Их никогда не перенумеровывают. Новая задача получает следующий свободный номер в своём workstream. Отменённую задачу не удаляют, а зачёркивают с причиной.
- **size:** `S` — до 1 дня, `M` — до 1 недели, `L` — больше недели. L-задачу перед стартом лучше разбить: дочерние задачи получают новые ID, а исходная становится эпиком (закрывается, когда закрыты все дочерние).
- **parallel:** `yes` — задача не трогает общие «горячие» файлы (§0.5) и может идти одновременно с любыми другими задачами без общих deps. `no` — задача меняет общий контракт или горячий файл. Её делает один агент, остальные задачи этого workstream ждут мержа.
- **Пометки в названии:** `(owner)` — делает только владелец: аккаунты, деньги, юридические письма, публикация. `[full]` — код только для full-сборок. `[store]` — только для store-сборок. `[P1]`/`[P2]` — приоритет паритета из 01 §1.5; без пометки — P0.

### 0.2. Легенда статусов

| Отметка | Значение |
|---|---|
| `- [ ]` | Открыта. Если в репозитории есть открытый (draft) PR с `[ID]` в заголовке — задача **занята** |
| `- [x]` | Смержена в `main`, все пункты `done when` выполнены |
| `- [ ] ~~**ID** …~~ (отменена: причина)` | Отменена, ID не переиспользуется |
| `(blocked: DEC-00N)` в названии | Ждёт решения владельца |

Статус «в работе» в этом файле **не ведётся**: его роль играет draft PR. Так не возникает конфликтов из-за правок «взял задачу».

### 0.3. Правила для агентов и контрибьюторов

1. **Выбор задачи.** Брать только задачу, у которой все `deps` уже отмечены `[x]` в `main` и нет открытого PR с её ID (`gh pr list --search "[ID] in:title" --state open`). Скрипт `just roadmap next` (задача REPO-012) выдаёт такие задачи. Задачи `(owner)` агенты не берут.
2. **Одна задача — одна ветка — один worktree.**
   ```bash
   git fetch origin
   git worktree add ../pa-CORE-012 -b feat/CORE-012-hlc-clock origin/main
   ```
   Имя ветки: `<type>/<ID>-<slug>`, где type ∈ `feat|fix|docs|ci|build|chore|test|refactor|perf`.
3. **Сразу открыть draft PR**, чтобы занять задачу. Заголовок — Conventional Commits с ID в конце: `feat(sync): add HLC clock and LWW merge [SYNC-001]`. Scope — имя workstream в нижнем регистре (`core`, `net`, `lib`, `meta`, `play`, `play-and`, `play-apl`, `play-dsk`, `ui`, `tv`, `sync`, `srv`, `mus`, `twi`, `dist`, `dsn`, `pkg`, `qa`, `docs`, `legal`, `site`, `comm`, `repo`, `ci`).
4. **Коммиты с DCO:** `git commit -s`. Строка `Signed-off-by` — от человека, который отвечает за вклад (у агентов — владелец или контрибьютор, запустивший агента). Дополнительно можно указать трейлер `Co-Authored-By` агента.
5. **В том же PR отметить чекбокс своей задачи** (`- [ ]` → `- [x]`) в этом файле. Менять можно только строку своей задачи. Если по ходу появилась новая работа, добавить новую задачу в конец своего workstream со следующим свободным ID отдельным коммитом `docs(roadmap): add <ID>`.
6. **Маленькие PR.** Ориентир — до ~400 изменённых строк рукописного кода (сгенерированный код и фикстуры не считаются). Если задача разрастается, её нужно разбить (п. 0.1).
7. **Тесты обязательны.** Rust — `cargo nextest` (unit и интеграционные), Flutter — unit, widget и golden, Android — JUnit и instrumented на эмуляторе, Apple — XCTest, Go — `go test`. Если в `done when` указаны платформы, в описании PR нужно перечислить, на каких устройствах или симуляторах проверено.
8. **Свои директории.** Менять можно только каталоги своего workstream (§0.4). Нужна правка в чужом каталоге — либо минимальная, с пометкой в PR, либо отдельная задача.
9. **Перед мержем** — rebase на `main`, зелёный CI, squash merge. Ревью — CODEOWNERS (владелец). Агенты не запускают релизные workflow: окружения `release` и `store` требуют подтверждения владельца.
10. **Запреты:** GPL-код в клиентах (FFmpeg и mpv — только LGPL-сборки, динамически); ассеты, тексты и бренд Infuse/Firecore, Fedora, Dolby/DTS, Apple SF вне Apple-платформ; секреты в git (только `.env.local` и GitHub Secrets); блокировка рекламы Twitch; телеметрия без opt-in.
11. **Заголовок лицензии** в каждом новом исходнике: `// SPDX-License-Identifier: MPL-2.0` (или комментарий в синтаксисе языка). Проверяется `reuse lint`.
12. **Язык:** документация и тексты для пользователя — русский и английский. Код, идентификаторы, коммиты и заголовки PR — английский.

**Definition of Done (для всех задач):** CI зелёный; тесты из `done when` есть и проходят; публичный API или поведение задокументированы (rustdoc, dartdoc, `docs/`); новые зависимости прошли `cargo deny` и лицензионную проверку; чекбокс отмечен; `just roadmap lint` проходит.

### 0.4. Целевая структура монорепо и владение каталогами

```
project_alpha/
├── core/crates/          # Rust-ядро: pa-* крейты (один Cargo workspace с server/ и tools/)
├── server/               # медиасервер (axum) + server/web (веб-админка сервера)
├── clients/
│   ├── flutter/          # Flutter-приложение: Android, Android TV, iOS, iPadOS, macOS, Windows, Linux
│   │   └── packages/     # pa_core (FRB), pa_player_android|apple|desktop (плагины плеера)
│   ├── android/          # Kotlin: Media3-плеер, MediaSession/Auto, TV-каналы
│   ├── apple/            # Swift: AlphaPlayerKit, TVApp (SwiftUI, tvOS), AudioKit, CarPlay
│   └── desktop/          # нативный хост libmpv (Win/Linux/macOS)
├── distro/               # NAS-ОС: Containerfile, installer (Go), admin (Go + web), updated (Go), tests
├── design/               # токены DTCG, иконки, бренд, иллюстрации (Git LFS)
├── packaging/            # flatpak, AUR, winget, MSIX, DMG, F-Droid, Docker, nfpm
├── config/               # публичные удалённые конфиги (twitch/remote-config.json и т. п.)
├── tools/                # ffmpeg-сборка, bindings, recognition-eval, roadmap, qa (тестовые медиа, e2e), anime-mappings
└── docs/                 # research, adr, api, dev, user, legal, STRATEGY, ROADMAP
```

Служебные файлы корня (REPO-014, `docs/dev/repo-layout.md`): `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md` и gitleaks — в `.github/`; `CLAUDE.md` — в `.claude/`; `mise.toml` и `xcode-version` — в `.config/`; `deny.toml` — в `.cargo/`; корневой justfile — `.justfile`. Сайт (SITE-001) — в `docs/site/` или отдельном репозитории по DEC-001.

| Workstream | Владеет каталогами |
|---|---|
| REPO | корневые конфиги (`.editorconfig`, `rust-toolchain.toml`, `.config/`, `.gitattributes`, `.justfile`), `.github/` кроме `workflows/` и `FUNDING.yml` (вкл. `.github/CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, `gitleaks/`), `.devcontainer/`, `.claude/CLAUDE.md`, `tools/roadmap/`, `AGENTS.md` |
| CI | `.github/workflows/`, `tools/ci/` |
| CORE | `core/crates/{pa-model,pa-runtime,pa-secrets,pa-log,pa-jobs,pa-ffi}`, `clients/flutter/packages/pa_core/`, `tools/bindings/` |
| NET | `core/crates/{pa-vfs,pa-proxy,pa-discovery,pa-remote}`, `third_party/{libsmb2,libnfs}/` |
| LIB | `core/crates/{pa-library,pa-scanner,pa-probe}` (вкл. `migrations/`) |
| META | `core/crates/{pa-recognition,pa-metadata}`, `tools/recognition-eval/`, `tools/anime-mappings/` |
| PLAY | `core/crates/pa-playback`, `tools/ffmpeg/`, `third_party/{ffmpeg,mpv,libass}/` (скрипты и патчи) |
| PLAY-AND | `clients/android/player/`, `clients/flutter/packages/pa_player_android/` |
| PLAY-APL | `clients/apple/AlphaPlayerKit/`, `clients/flutter/packages/pa_player_apple/` |
| PLAY-DSK | `clients/desktop/`, `clients/flutter/packages/pa_player_desktop/` |
| UI | `clients/flutter/lib/` (кроме `lib/tv/`, `lib/features/music/`, `lib/features/twitch/`, `lib/design/generated/`), runner-проекты `clients/flutter/{android,ios,macos,windows,linux}/` |
| TV | `clients/flutter/lib/tv/`, `clients/apple/TVApp/` |
| SYNC | `core/crates/pa-sync`, `docs/api/sync-protocol.md` |
| SRV | `server/`, `docs/api/openapi.json` |
| MUS | `core/crates/pa-audio`, `clients/flutter/lib/features/music/`, `clients/android/audio/`, `clients/apple/AudioKit/` |
| TWI | `core/crates/pa-twitch`, `clients/flutter/lib/features/twitch/`, `config/twitch/` |
| DIST | `distro/` |
| DSN | `design/`, `clients/flutter/lib/design/generated/` (только генерация) |
| PKG | `packaging/` |
| QA | `tools/qa/` (вкл. тестовые медиа `tools/qa/media/`) |
| DOC | `docs/{adr,dev,user}/` |
| LEGAL | `docs/legal/`, `LICENSES/`, `THIRD_PARTY_NOTICES*` |
| SITE | `docs/site/` (появится в SITE-001) или отдельный репозиторий по DEC-001 |
| COMM | `README*.md`, `.github/FUNDING.yml`, `.github/DISCUSSION_TEMPLATE/` |
| EXT | `clients/apple/WatchApp/`, `clients/apple/VisionApp/` |
| SOC | `clients/flutter/app/lib/features/social/`, социальные сервисы бэкенда Kinolune+ (SUB-024) |
| ECO | `docs/ecosystem/`, протокол в `docs/api/`, приём файлов в `server/`; часть — в репозитории Universal Video Downloader |

### 0.5. Горячие файлы и правила их правки

| Файл | Правило |
|---|---|
| `Cargo.toml` (корень) | `members`: глобы `core/crates/*`, `tools/crates/*` и явные пути (`tools/recognition-eval`; `server` добавляется задачей, создающей `server/Cargo.toml`). Новый крейт в `core/crates/` или `tools/crates/` корень не трогает, крейт в другом месте — добавляет одну строку в `members`. Новая зависимость — одна строка в `[workspace.dependencies]`, по алфавиту. Конфликт решать объединением строк |
| `Cargo.lock` | Не править руками. При конфликте взять версию `main` и выполнить `cargo check --workspace` |
| `.justfile` (корень) | Только строки `mod <area> '<path>/justfile'`. Рецепты — в justfile своей области |
| `core/crates/pa-ffi/src/lib.rs` | Каждый домен экспортируется своим модулем `src/<domain>.rs`. В `lib.rs` добавляется одна строка `mod` |
| `core/crates/pa-library/migrations/` | Имя файла: `YYYYMMDDHHMM_<ID>_<slug>.sql` — номера не конфликтуют. Только expand→contract (LIB-002) |
| `clients/flutter/pubspec.yaml` | Зависимости — по алфавиту, одна строка. Конфликт — объединение |
| `clients/flutter/lib/app/router.dart` | Каждая фича экспортирует `routes.dart`. В роутер добавляется одна строка |
| `clients/flutter/app/lib/l10n/*.arb` | Ключи с префиксом фичи (`player…`, `sources…`), только добавление, на место по сортировке ключа: `tools/dev/sort-shared-files --fix`, CI проверяет. Конфликт — `tools/dev/sort-shared-files --resolve` ([shared-files.md](dev/shared-files.md)) |
| `tools/qa/catalog_allowlist.txt` | Строка на место по сортировке `id`, как у `.arb` |
| `docs/ROADMAP.md` | Только своя строка и новые задачи в конце своего раздела |

---

## 1. Решения владельца (блокеры)

Эти задачи делает только владелец. Пока они не закрыты, зависящие задачи не стартуют.

- [x] **DEC-001** (owner) Сделать `DenisHumen/kinolune` публичным; решить судьбу `project_alpha-releases`
  - Что: публичный репо и релизы через GitHub Releases этого же репо; `project_alpha-releases` — сайт, архив или удаление.
  - deps: — · size: S · parallel: yes · веха: M0 · ref: S §7, §11.1
  - done when: решение записано в ADR (DOC-001); видимость репо переключается в REPO-011.
- [x] **DEC-002** (owner) Лицензия кода: MPL-2.0 (рекомендация) или GPL-3.0
  - Что: зафиксировать лицензию и DCO.
  - deps: — · size: S · parallel: yes · веха: M0 · ref: S §5
  - done when: ADR-0005 принят.
- [x] **DEC-003** (owner) Донаты в store-сборках: без ссылок или «чаевые» через IAP
  - Что: выбрать вариант для App Store, Google Play и Microsoft Store.
  - deps: — · size: S · parallel: yes · веха: M5 · ref: S §4
  - done when: решение записано в ADR; от него зависят PKG-015 и LEGAL-008.
- [x] **DEC-004** (owner) Название и бренд продукта (и имя NAS-ОС)
  - Что: выбрать имя по итогам LEGAL-005, без «Infuse», «Fedora» и «Twitch» в названии.
  - deps: LEGAL-005 · size: S · parallel: yes · веха: M1 · ref: S §11.4, 05 §7
  - done when: имя, домен и хэндлы закреплены; от решения зависят DSN-006 и DIST-003.
- [x] **DEC-005** (owner) Юридическая позиция по кодекам (H.264/HEVC/AAC, RPM Fusion, своя сборка FFmpeg на сервере)
  - Что: принять решение по итогам LEGAL-004.
  - deps: LEGAL-004 · size: S · parallel: yes · веха: M4 · ref: 05 §7, 02 §3.2
  - done when: ADR о составе FFmpeg на сервере и в дистрибутиве.
- [x] **DEC-006** (owner) Twitch без логина: публичные данные через GQL или только вход через Device Code Flow
  - Что: решить по итогам прототипа TWI-003.
  - deps: TWI-003 · size: S · parallel: yes · веха: M7 · ref: S §6
  - done when: ADR; от него зависят TWI-013 и TWI-014.
- [ ] **DEC-007** (owner) Аккаунты и юрисдикция: Apple Developer, Google Play, SignPath, Microsoft Store
  - Что: физлицо или юрлицо, сроки покупки Apple ($99/год — когда готовы ≥ 2 Apple-таргета).
  - deps: — · size: S · parallel: yes · веха: M1 · ref: S §8, 02 §6.2
  - done when: решение записано; от него зависят PKG-005, PKG-008, PKG-011, PKG-012.
- [x] **DEC-008** (owner) Ключ TMDB в открытом коде: встроенный ключ проекта по умолчанию или обязательный свой ключ
  - Что: решить по ответу TMDB (LEGAL-001).
  - deps: LEGAL-001 · size: S · parallel: yes · веха: M2 · ref: S §3, §5
  - done when: ADR; META-009 реализует выбранный вариант.

---

## 2. Вехи

Вехи идут не строго последовательно: после M0 полосы работают параллельно (§5). Веха закрыта, когда закрыты все её задачи и выполнены критерии выхода.

| Веха | Содержание | Критерии выхода |
|---|---|---|
| **M0. Фундамент** | Лицензия и governance, публичный репо, CI-матрица, Rust-ядро вызывается со всех платформ, ADR, LGPL-сборка FFmpeg, каркас дизайн-токенов | `core_version()` вызывается из smoke-приложений на iOS, iPadOS, tvOS, macOS, Android, Windows и Linux, и все они собираются в CI (CORE-010). CI зелёный на всех таргетах. ADR 0001–0007 приняты. `reuse lint`, DCO-проверка и `roadmap lint` обязательны для мержа. FFmpeg собирается как LGPL v2.1+, и это проверяется в CI |
| **M1. Плеер-MVP (режим A) на десктопе и Android** | Локальные папки, SMB, WebDAV → сканер → медиатека → базовое сопоставление с TMDB → нативный плеер на Linux, Windows, macOS (Flutter), Android и Android TV | Источник SMB или WebDAV с 10 000 файлов сканируется (поверхностно) быстрее 60 с по LAN. Grid и Detail работают со скоростью 60 fps. Воспроизведение через libmpv (десктоп) и Media3 (Android): SRT/ASS/PGS, смена дорожек, главы, resume, Up Next, trickplay, stats overlay. На Android TV: HDR10 и passthrough AC-3/E-AC-3 на реальном устройстве, AFR. QA-003 проходит на Linux, Windows и Android |
| **M2. Распознавание v1** | Парсер с N-best гипотезами, локальный индекс названий, TMDB/AniList/Shikimori, маппинги аниме, скорер, инбокс проверки и исправление матчей, корпус и метрики | Размечен корпус ≥ 5 000 групп. Eval идёт в CI на каждый PR. Тихих ошибок ≤ 1 % в целом и ≤ 2 % на аниме. На категориях A1–A4 и A7 ошибок минимум вдвое меньше, чем у бейзлайна Jellyfin. Исправление матча становится правилом папки (FolderRule) |
| **M3. Синхронизация** | HLC, outbox, P2P в LAN, синхронизация через папку SMB/WebDAV, профили, Trakt | Продолжение между двумя устройствами в одной LAN без сервера — с точностью ≤ 2 с, обновление ≤ 1 с. Синхронизация через папку сходится (property-тесты). Профили изолируют прогресс. Офлайн-изменения доходят после реконнекта |
| **M4. Медиасервер (режим B) и совместимость (режим C)** | Сервер на axum: скан, REST и WebSocket, direct play, remux и транскод с HW-ускорением, mDNS, iroh, очередь задач, веб-админка; клиенты Plex, Jellyfin и Emby в приложении | Docker-образ и бинарники для linux x64/arm64, Windows и macOS. Клиент находит сервер по mDNS и играет direct play. Транскод с VAAPI/QSV на Intel N100 даёт ≥ 2 потока 1080p. Удалённое воспроизведение через iroh (relay n0 или свой). Сервер работает хабом синхронизации. Plex, Jellyfin и Emby: вход, библиотеки, воспроизведение, двусторонняя синхронизация «просмотрено» |
| **M5. Apple-клиенты** | Flutter на iOS, iPadOS и macOS; tvOS на SwiftUI; MPVKit и AVPlayer → свой движок FFmpeg + VideoToolbox; HDR и DV | На Apple TV 4K и HDR-телевизоре работают HDR10, DV P5 и P8.1, P7 воспроизводится как P8.1, AFR (`AVDisplayCriteria`) работает, TrueHD декодируется в LPCM 7.1 с честной индикацией. iOS, iPadOS, macOS и tvOS выходят в TestFlight. Top Shelf работает |
| **M6. Музыка** | Библиотека, очередь, gapless, ReplayGain, LRC, mini player, системные медиаконтролы → свой движок, bit-perfect, DSD | Gapless без щелчков на тест-альбоме (проверка по сэмплам). ReplayGain track и album. LRC синхронизирован. Bit-perfect подтверждён на Windows (WASAPI exclusive), macOS (hog mode) и Linux (ALSA hw). DSD воспроизводится через DoP. Android Auto и CarPlay — P2, допустимо после M6 |
| **M7. Twitch** | Device Code Flow, фолловы, live и чат (7TV/BTTV/FFZ), VOD с главами, синхронизация; в full-сборках — загрузки, запись, чат-replay; kill-switch | На всех платформах: вход по QR, live с чатом и эмоутами, VOD с маркерами категорий, resume между устройствами по ключу `twitch:vod:<id>`. Full-сборки скачивают VOD и пишут live на сервере. Канареечный CI ночью зелёный. CI доказывает, что store-бинари не содержат кода архива |
| **M8. NAS-дистрибутив MVP** | Образ bootc, установщик на Go (2 экрана), мастер пулов, Samba, обновления с greenboot и откатом, веб-админка, медиасервер в образе | ISO меньше 1.9 GiB. В QEMU CI проходят установка, обновление N-1→N, автооткат плохого обновления и отказ от неподписанного образа. На реальных Intel N100 и AMD работает VAAPI. ISO опубликован на R2 и в GitHub Release с подписью |
| **M9. Дизайн в стиле tvOS** | Полировка дизайн-системы: фокус и параллакс, Liquid Glass на Apple, Glass с fallback, motion, консистентность на всех платформах | Golden-тесты ключевых экранов на 4 плотностях. Фокус-коэффициенты утверждены на реальном TV. Reduce Motion соблюдается. Blur автоматически выключается на слабых Android TV |
| **M10. Публичный 1.0** | Все каналы публикации, сайт, документация, юридические подтверждения | Опубликованы GitHub Releases, Flathub, AUR, winget, Microsoft Store, F-Droid, Google Play, App Store (iOS, iPadOS, macOS, tvOS), Docker и ISO. Есть письменный ответ TMDB. Сайт со страницей «Скачать» и документацией работает. Релизный чек-лист QA-008 пройден |
| **M11. Apple Watch и visionOS** | Самый низкий приоритет, после доведения M1–M10 до идеала (решение владельца 2026-11-16): пульт и уведомления на Apple Watch, экспериментальный клиент visionOS (§3.25) | ADR EXT-001 принят; пульт на часах управляет воспроизведением на другом устройстве в LAN; visionOS-сборка играет файл в симуляторе |
| **M12. Своя ТВ-оболочка ОС (может быть)** | Эксперимент, решение владельца 2026-11-17: только в собственном дистрибутиве Kinolune OS (DIST), не в приложениях для других ОС; по образу SteamOS/Bazzite — на ПК с Kinolune OS и монитором/телевизором загружается полноэкранная «Kinolune-сессия» вместо рабочего стола, с переключением на KDE Plasma и обратно. Только после 100 % готовности (M1–M11) и глобального редизайна (DSN-017…021); может быть и не будет | ADR DIST-028 принят владельцем; на тестовом ПК вход сразу в Kinolune, «Рабочий стол» и «Вернуться в Kinolune» переключают сессии без перезагрузки |
| **M13. Подписка Kinolune+ (после 100 % и аудитории)** | Решение владельца 2026-11-19 ([ADR-0136](adr/0136-subscription-ready-architecture.md)): облачные сервисы по подписке — доступ вне дома через наш ретранслятор, облачная синхронизация и бэкап с E2E, push, квоты метаданных и субтитров через прокси, ИИ-функции, бета-канал, косметика; аккаунт через Apple и Google, достижения как в Steam с общей редкостью, бэкенд на Rust в Kubernetes и веб-админка (решение владельца 2026-11-22, SUB-019…SUB-030); всё локальное бесплатно навсегда. Запускается только после 100 % основного плана и когда есть аудитория; решение о запуске, цене и составе — за владельцем. Считается отдельной шкалой «Подписка» | Аккаунт и оплата (сайт и IAP) работают; без подписки всё бесплатное работает полностью и без аккаунта; облачные данные зашифрованы на устройстве; политика конфиденциальности и условия опубликованы |
| **M14. Диски (последним)** | Решение владельца 2026-11-19: Kinolune как Blu-ray/DVD-плеер с привода (PLAY-020), баннер «Найден диск» (UI-048), копирование дисков и аудио-CD (LIB-026, MUS-020 — вопрос открыт), лицензия AACS для защищённых дисков (PLAY-021), юридическое заключение по дискам (LEGAL-011). Делается в самую последнюю очередь — после 100 % основного плана, редизайна и выхода продукта; это дополнение, а не основа. Работа с готовыми файлами Blu-ray (папки BDMV, ISO, меню HDMV — PLAY-017, PLAY-018) остаётся в основном плане. Считается отдельной шкалой «Диски» | Незащищённый диск с привода компьютера или сервера играет на всех устройствах; решение по копированию и по лицензии AACS записано в ADR |
| **M15. Kinolune Social (после подписки)** | Решение владельца 2026-11-22: «как Steam, только для фильмов и сериалов» — публичные профили по никнейму, друзья, что смотрят друзья и их достижения, аватарки, дашборды, передача файлов между друзьями со сквозным шифрованием (SOC-001…SOC-007). Строится на облачном аккаунте и достижениях M13, поэтому идёт после подписки; развивается постепенно. Считается отдельной шкалой «Социальное» | Двое пользователей находят друг друга по нику, дружат и видят друг у друга то, что разрешили; файл передаётся так, что сервер не может его прочитать |
| **M16. Экосистема приложений (по команде владельца)** | Решение владельца 2026-11-23: сервер с нашим дистрибутивом объявляет себя в сети, приложения (Universal Video Downloader, Kinolune desktop, другие) подключаются к нему один раз по одноразовому коду, QR или логину и присылают скачанное; присланное видно и управляется в Kinolune, удаление синхронизируется (ECO-001…ECO-009, `docs/ecosystem/`). Старт только по команде владельца, после того как приложение доделано. Считается отдельной шкалой «Экосистема» | Серия, скачанная в UVD на компьютере, сама появляется в Kinolune на ТВ; удаление в Kinolune удаляет её на сервере, UVD показывает «Удалено с сервера» |

---

## 3. Задачи по workstream
- [ ] **DEC-011** (owner) Референс дизайна сайта и VPS для сайта-визитки
  - Что: запрос владельца 2026-11-26. Владелец находит сайт-референс, который нравится (дизайн подправим под наши стили и цвета), и выбирает VPS и домен для сайта-визитки (SITE-007, SITE-006). Сайт — единственное «наше» место в сети, продукт по-прежнему работает локально у пользователя.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-26
  - done when: ссылка на референс и выбранный VPS/домен записаны в ADR или в SITE-007.
- [ ] **DEC-012** (owner) Железо для Kinolune OS: управление и своё устройство
  - Что: запрос владельца 2026-11-27. Для ТВ-сценария нужно управление с пульта телевизора — NAS или ПК с HDMI-CEC; варианты: готовые мини-ПК/NAS с CEC (или USB-адаптер CEC), либо собственное устройство (разработка и производство, например, в Китае). Решения пока нет; до него разработка дистрибутива стоит в конце очереди.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: решение владельца 2026-11-27
  - done when: выбран путь (готовое железо или своё устройство), записан в ADR; от этого зависят DIST-028…031 и образ Desktop/TV.

### 3.1. REPO — репозиторий и governance

- [x] **REPO-001** Каркас монорепо
  - Что: каталоги по §0.4; корневой `Cargo.toml` (workspace, `members` по глобу, `[workspace.dependencies]`), `rust-toolchain.toml`, `.editorconfig`, `.gitignore`, `.gitattributes` (LFS для `design/**`, `tools/qa/media/**`), корневой `justfile` только с `mod`-строками, `.env.example`.
  - deps: — · size: S · parallel: no · веха: M0 · ref: S §7, 04 §4.1
  - done when: `just --list` показывает модули; `cargo metadata` проходит на пустом workspace; `git lfs track` настроен.
- [x] **REPO-002** LICENSE, SPDX-заголовки и REUSE
  - Что: `LICENSE` (MPL-2.0 или по DEC-002), `LICENSES/`, `REUSE.toml` для сгенерированных и сторонних файлов, `reuse lint` в CI.
  - deps: DEC-002, REPO-001 · size: S · parallel: yes · веха: M0 · ref: S §5
  - done when: `reuse lint` зелёный и обязателен в CI.
- [x] **REPO-003** CONTRIBUTING, CODE_OF_CONDUCT, SECURITY
  - Что: CONTRIBUTING (DCO, Conventional Commits, worktree-процесс, ссылка на §0.3); Contributor Covenant 2.1; SECURITY.md с GitHub Private Vulnerability Reporting и сроками ответа.
  - deps: REPO-001 · size: S · parallel: yes · веха: M0 · ref: S §7
  - done when: файлы есть, GitHub показывает их во вкладке Community Standards.
- [x] **REPO-004** DCO-проверка и линт заголовка PR
  - Что: DCO GitHub App или workflow, который проверяет `Signed-off-by` у каждого коммита; `amannn/action-semantic-pull-request` со списком scope из §0.3; проверка `[ID]` в заголовке.
  - deps: REPO-003, CI-001 · size: S · parallel: yes · веха: M0 · ref: S §5, 04 §4.2
  - done when: PR без sign-off или с неверным заголовком красный; тестовый PR из форка проходит проверку.
- [ ] **REPO-005** (owner) CODEOWNERS, rulesets и окружения
  - Что: CODEOWNERS по таблице §0.4; ruleset для `main` (только PR, squash, обязательные проверки, запрет force-push, linear history); окружения `release` и `store` с required reviewer.
  - deps: REPO-004, CI-001 · size: S · parallel: yes · веха: M0 · ref: 04 §4.5
  - done when: прямой push в `main` отклоняется; релизный job ждёт подтверждения.
- [x] **REPO-006** Шаблоны issue и PR, метки как код
  - Что: issue-формы (bug, feature, playback-issue с полем для stats-отчёта, recognition-miss с анонимизированным путём); PR-шаблон (ID, тесты, платформы, чекбокс в ROADMAP, DCO); `.github/labels.yml` (`ws:*`, `M0..M10`, `size:*`, `flavor:store|full`, `good first issue`, `help wanted`) с синхронизацией через action.
  - deps: REPO-001 · size: S · parallel: yes · веха: M0 · ref: 01 §3 п.11
  - done when: метки созданы автоматически; новое issue открывается по форме.
- [x] **REPO-007** AGENTS.md и CLAUDE.md для агентов
  - Что: корневой AGENTS.md (как брать задачу, команды проверки, запреты из §0.3 п.10) плюс короткие AGENTS.md в `core/`, `clients/flutter/`, `clients/apple/`, `server/`, `distro/` с командами сборки и тестов области.
  - deps: REPO-001 · size: S · parallel: yes · веха: M0 · ref: 04 §4.1
  - done when: агент по одному AGENTS.md собирает и тестирует свою область на чистой машине.
- [ ] **REPO-008** Закрепить toolchain, `just bootstrap`, Dev Container
  - Что: `mise.toml` (Flutter/Dart, JDK 17, Go, Node, cargo-ndk), `.xcode-version`, `just bootstrap` для Linux, macOS и Windows; `.devcontainer/` для Linux-части (Rust, Android SDK/NDK, Flutter Linux, Go, podman).
  - deps: REPO-001 · size: M · parallel: yes · веха: M0 · ref: 04 §4.3
  - done when: `just bootstrap && just test` проходит на чистых Ubuntu 24.04, macOS 15 и Windows 11, а также в devcontainer.
- [x] **REPO-009** Политика секретов
  - Что: gitleaks (pre-commit и CI), GitHub secret scanning и push protection, `.env.example` со всеми переменными, документ «какие секреты где живут» (CI, окружения, OIDC).
  - deps: REPO-001 · size: S · parallel: yes · веха: M0 · ref: 04 §4.5, CLAUDE.md
  - done when: коммит с тестовым ключом блокируется локально и в CI.
- [x] **REPO-010** release-please (manifest mode)
  - Что: компоненты `core`, `server`, `app`, `tvos`, `distro`; теги `app-vX.Y.Z`, `server-vX.Y.Z` и т. д.; build number для сторов — `github.run_number`; changelog по Conventional Commits.
  - deps: CI-001 · size: S · parallel: yes · веха: M0 · ref: S §7, 04 §4.2
  - done when: тестовый merge `feat:` создаёт release PR с корректным changelog.
  - Сделано частично: `.github/release-please-config.json`, `.github/release-please-manifest.json` (alpha-серия от `app-v0.1.0-alpha.21`, без тегов и GitHub Release — выпуск по-прежнему вручную, `docs/dev/release.md`), `.github/workflows/release-please.yml`; dry run release-please 17.6.0 на реальной истории main даёт корректные release PR (`chore(release): release app 0.1.0-alpha.21` от alpha.20 с разделами feat/fix). Галочка (2026-12-03): workflow на main открывает release PR по компонентам с changelog (#416 core, #421 app, #423 distro, #447/#502 server; #447 слит).
- [ ] **REPO-011** (owner) Подготовка и переключение репо в публичный режим
  - Что: скан всей истории gitleaks, проверка на приватные ссылки и чужие ассеты, переключение видимости, судьба `project_alpha-releases` по DEC-001, редиректы в README.
  - deps: DEC-001, REPO-002, REPO-009 · size: S · parallel: yes · веха: M0 · ref: S §7
  - done when: репо публичный, в истории нет секретов, Actions на публичных runners работают.
- [x] **REPO-012** Инструменты ROADMAP: `just roadmap lint` и `just roadmap next`
  - Что: скрипт в `tools/roadmap/` (блоки кода игнорируются) проверяет уникальность ID, формат полей, существование ID в deps, отсутствие циклов, что у `[x]` нет открытых deps; `next` выдаёт задачи с закрытыми deps, у которых нет открытого PR (через `gh`).
  - deps: REPO-001 · size: S · parallel: yes · веха: M0 · ref: —
  - done when: lint в CI зелёный на этом файле; `next` на текущем состоянии выдаёт список первой волны (§6).
- [x] **REPO-013** Dependabot или Renovate
  - Что: обновления cargo, pub, gradle, swiftpm, gomod, github-actions; группировка по экосистемам; auto-merge только для patch-обновлений dev-зависимостей.
  - deps: CI-001 · size: S · parallel: yes · веха: M0 · ref: 04 §5.3
  - done when: приходят сгруппированные PR, и CI на них проходит.
- [x] **REPO-014** Аккуратная структура репозитория
  - Что: запрос владельца 2026-11-19 — в корне меньше папок и файлов, главная GitHub выглядит аккуратно, ничего не ломается. План и ограничения — `docs/dev/repo-layout.md`: `CODE_OF_CONDUCT`/`CONTRIBUTING`/`SECURITY` → `.github/`, `CLAUDE.md` → `.claude/`, конфиги gitleaks/deny/mise/xcode → `.github/` и `.config/`, `justfile` → `.justfile`, убрать `site/` и `spikes/` (история в git), `data/` и `tests/` → `tools/`; `config/` не трогать (адрес вшит в выпущенные сборки); README с баннером, бейджами и скриншотом, «About» и social preview. Переносы через `git mv` в «тихое окно» без открытых PR агентов.
  - deps: — · size: M · parallel: no · веха: M10 · ref: docs/dev/repo-layout.md
  - done when: в корне ≤ 10 видимых папок и ≤ 10 видимых файлов; полный CI, пробный релиз (`release-app.yml` dry run), `just bootstrap` в чистом клоне, `reuse lint`, проверка ссылок — зелёные; вкладки GitHub и `raw.githubusercontent.com/.../main/config/...` работают. Сделано 2026-11-25 (ADR-0168, `docs/dev/repo-layout.md`): в корне 10 видимых папок и 8 видимых файлов. Перенесено через `git mv`: `CODE_OF_CONDUCT`/`CONTRIBUTING`/`SECURITY` → `.github/`, `CLAUDE.md` → `.claude/`, gitleaks → `.github/gitleaks/`, `deny.toml` → `.cargo/deny.toml` (cargo-deny находит его сам, в отличие от `.config/`), `mise.toml` и `xcode-version` → `.config/`, `justfile` → `.justfile`, `data/anime-mappings` → `tools/anime-mappings`, `tests/` → `tools/qa/` (модуль `just tests::…` не переименован), `spikes/desktop-player` → `tools/desktop-player-spike` (ещё нужен для headless-проверки `pa_player` и скриншотов); удалены `site/` и `spikes/android-player` (история git, ссылка в ADR-0008). Оставлены намеренно: `config/` (адрес в выпущенных сборках), Cargo workspace в корне, `AGENTS.md`, `.pre-commit-config.yaml`, `.env.example`. README: логотип, бейджи, скриншоты, блоки «Скачать», «Участвовать», «Пожертвовать». Проверено на сервере: `just --list`, `cargo metadata`/`check`/`fmt`/`deny`, `reuse lint`, roadmap lint, check_catalog, `flutter analyze`, `go vet`, actionlint, ссылки. Не проверено: полный CI, пробный релиз, `just bootstrap` в чистом клоне (на сервере нет mise и git-lfs; проверка путей проходит), вкладки GitHub после слияния, «About» и social preview (владелец).
- [x] **REPO-015** Живая страница прогресса в ветке `progress`
  - Что: запрос владельца 2026-11-20 — отдельная страница с прогресс-баром и статусом каждой задачи: не начато, в работе (открытый PR с `[ID]` или веткой `тип/ID-…`), сделано, но не проверено (проверки задачи в `docs/qa/test-catalog.md` не все ✅), готово. `roadmap.py page --out DIR` пишет `index.html` (без внешних ресурсов, светлая и тёмная тема, телефон, фильтр и поиск) и `README.md` (GitHub и мобильное приложение); workflow `progress.yml` обновляет orphan-ветку `progress` после push в `main`, событий PR, по расписанию и вручную, только при изменении содержимого. `main` не трогается.
  - deps: REPO-012 · size: M · parallel: yes · веха: M0 · ref: tools/roadmap/README.md
  - done when: unit-тесты классификации статусов и обоих рендереров зелёные, в HTML нет внешних URL кроме PR и задач; zizmor без замечаний; страница собрана на текущем `main` с реальным `gh pr list`.

### 3.2. CI — сборка и проверки

- [x] **CI-001** `rust.yml`: fmt, clippy, nextest
  - Что: `cargo fmt --check`, `clippy -D warnings`, `cargo nextest` на ubuntu; кэш `Swatinem/rust-cache`; `dorny/paths-filter`; агрегирующий job `all-green` для branch protection.
  - deps: REPO-001 · size: S · parallel: no · веха: M0 · ref: 04 §4.4
  - done when: PR, затрагивающий только `docs/`, не запускает Rust-сборку; `all-green` обязателен.
- [x] **CI-002** Безопасный CI для PR из форков
  - Что: только `pull_request` (не `pull_request_target`) для кода из форков; `permissions: read-all` по умолчанию; actions закреплены по SHA; одобрение запуска для новых контрибьюторов; self-hosted runners никогда не берут PR; секреты только в окружениях.
  - deps: CI-001 · size: S · parallel: yes · веха: M0 · ref: 04 §4.4–4.5
  - done when: тестовый PR из форка не видит секретов; `zizmor` или `actionlint` проходит на всех workflow.
- [x] **CI-003** `cargo deny` и `cargo audit`
  - Что: deny-list лицензий (GPL, AGPL и SSPL запрещены в графе клиентских крейтов), advisories, запрет дубликатов основных крейтов.
  - deps: CI-001, REPO-002 · size: S · parallel: yes · веха: M0 · ref: 02 §3.1, 04 §5.3
  - done when: добавление GPL-крейта в `pa-ffi` роняет CI.
- [ ] **CI-004** Матрица Rust-таргетов и sccache
  - Что: x86_64 и aarch64 для linux-gnu и musl, windows-msvc, apple-darwin universal, aarch64-apple-ios и симулятор, aarch64-apple-tvos и симулятор (tier 3: закреплённый nightly с `-Zbuild-std`), Android arm64-v8a, armeabi-v7a и x86_64 через cargo-ndk; sccache в GitHub cache.
  - deps: CORE-001, CI-001 · size: M · parallel: no · веха: M0 · ref: 04 §4.4, 02 §1.4
  - done when: все таргеты собираются в CI, повторная сборка с кэшем быстрее холодной минимум в 2 раза.
- [ ] **CI-005** `flutter.yml`
  - Что: `flutter analyze`, format, unit и widget-тесты; сборки apk (debug), linux, windows, macos, ios (`--no-codesign`) для обоих флейворов.
  - deps: UI-001, CI-001 · size: M · parallel: no · веха: M0 · ref: 02 §7
  - done when: все пять сборок зелёные на PR, который трогает `clients/flutter/`.
- [ ] **CI-006** `android.yml`: нативные модули и эмулятор
  - Что: Gradle-сборка `clients/android/*`, JUnit, instrumented-тесты на эмуляторе Android TV (API 34) и телефона через `reactivecircus/android-emulator-runner`.
  - deps: CORE-004, CI-001 · size: M · parallel: yes · веха: M1 · ref: 02 §7
  - done when: instrumented smoke (открыть плеер, воспроизвести тестовый файл 5 с) зелёный на эмуляторе.
- [ ] **CI-007** `apple.yml` на macOS-runner
  - Что: сборка xcframework, тесты Swift packages, сборка tvOS-приложения и iOS/macOS runner-ов Flutter; запуск по paths и ночью.
  - deps: CORE-003, CI-001 · size: M · parallel: yes · веха: M0 · ref: 04 §4.4
  - done when: XCTest проходит на симуляторах iOS и tvOS.
- [x] **CI-008** Кэш и раздача артефактов FFmpeg и libmpv
  - Что: сборки из PLAY-001 и PLAY-002 кэшируются по хэшу рецепта и публикуются как артефакты для остальных job; проверка `avutil_license()` = LGPL v2.1+.
  - deps: PLAY-001, PLAY-002 · size: S · parallel: yes · веха: M1 · ref: 02 §3.1
  - done when: job клиента берёт готовый FFmpeg из кэша; сборка с `--enable-gpl` роняет CI.
- [ ] **CI-009** Golden-скриншоты Flutter по плотностям
  - Что: golden-тесты ключевых экранов в 4 плотностях (phone, tablet, desktop, TV) и двух темах; diff прикладывается артефактом к PR.
  - deps: CI-005, DSN-003 · size: S · parallel: yes · веха: M1 · ref: 01 §4.10 п.5
  - done when: изменение токена цвета даёт видимый diff в PR.
- [ ] **CI-010** Eval распознавания на каждый PR
  - Что: при изменениях в `pa-recognition` или `pa-metadata` прогон dev-сплита корпуса (record/replay, без сети), комментарий в PR с diff метрик по категориям A1–A17 и списком новых ошибок.
  - deps: META-003, META-004 · size: S · parallel: yes · веха: M2 · ref: 03 §6.4
  - done when: регресс тихих ошибок больше 0.2 п. п. роняет проверку.
- [ ] **CI-011** Nightly и релизный пайплайн
  - Что: nightly-сборки всех платформ (артефакты хранятся 7 дней); по тегу release-please — матрица, затем SHA256SUMS, подписи cosign или minisign, SBOM (`cargo cyclonedx`, syft) и GitHub Release через окружение `release`.
  - deps: REPO-010, PKG-001, CI-004, CI-005, CI-007 · size: M · parallel: no · веха: M1 · ref: 04 §4.6
  - done when: тестовый тег `app-v0.0.1-rc.1` даёт черновик релиза со всеми артефактами и подписями.
- [ ] **CI-012** Сетевые интеграционные тесты
  - Что: docker-compose с Samba (SMB2/3, signing, encryption), NFS-ganesha, WebDAV (nginx, Apache, `rclone serve`), SFTP и FTP; деградация сети через `tc netem`; общий тест-сьют `pa-vfs`.
  - deps: NET-001, NET-003, NET-004 · size: M · parallel: yes · веха: M1 · ref: 01 §1.5, 02 §4
  - done when: контракт-тесты Vfs запускаются против всех серверов в CI.
- [x] **CI-013** Gradle в CI без падений на HTTP 429 от Maven Central
  - Что: Android-job (`flutter.yml` Android build smoke, `flavors.yml` Android store bundle, `pa-core.yml` Android example APK, `release-app.yml` Android APKs, `android-core.yml`, `ffi-bindings.yml`) падали до сборки: Gradle получал 429 Too Many Requests от `repo.maven.apache.org` и отключал репозиторий. Кэш Gradle user home (зависимости, плагины, wrapper) через `gradle/actions/setup-gradle`, закреплённый по SHA: пишет только `main`, PR и релиз читают; повторы с экспоненциальной паузой (`org.gradle.internal.repository.max.tentatives=8`, пауза от 2 с с удвоением) и длинные HTTP-таймауты в `~/.gradle/gradle.properties` только в CI (`tools/ci/gradle-network.sh`), `settings.gradle` приложения не меняется. Зеркало Google для Maven Central не подключено: init-скрипт поменял бы порядок репозиториев у включённой сборки `flutter_tools/gradle` (у неё нет своих репозиториев, пришлось бы заново добавлять plugin portal) — это не «чисто».
  - deps: — · size: S · parallel: yes · веха: M0 · ref: падения CI 2026-11-25 (Maven 429)
  - done when: все Android-job используют кэш Gradle и повторы; zizmor и actionlint без замечаний; ручной прогон Android-workflow на ветке зелёный. Сделано: `tools/ci/gradle-network.sh` (идемпотентный), `setup-gradle` в четырёх Flutter-Android job, шаг повторов во всех шести; в `release-app.yml` кэш выключен (`cache-disabled`, решение мейнтейнера 2026-11-25: подписанные выпуски без общего кэша), повторы остаются.

### 3.3. CORE — ядро на Rust, FFI, общие сервисы

- [x] **CORE-001** `pa-ffi`: каркас UniFFI
  - Что: крейт `pa-ffi` с UniFFI proc-macro, функция `core_version()`, генерация Kotlin и Swift через `just bindings` (сгенерированное не коммитится, кроме требований Xcode).
  - deps: REPO-001 · size: S · parallel: no · веха: M0 · ref: 02 §1.4, 04 §1.3
  - done when: unit-тест FFI, биндинги Kotlin и Swift генерируются в CI.
- [x] **CORE-002** flutter_rust_bridge: пакет `pa_core`
  - Что: `clients/flutter/packages/pa_core` с FRB codegen, async-функции и Stream; загрузка нативной библиотеки на 5 Flutter-платформах.
  - deps: CORE-001 · size: M · parallel: no · веха: M0 · ref: 02 §1.4
  - done when: Dart-тест вызывает `core_version()` и подписывается на тестовый Stream.
- [x] **CORE-003** Apple: xcframework и SwiftPM `PACore`
  - Что: `tools/bindings/build-xcframework.sh` (ios, ios-sim, tvos, tvos-sim, macos universal), binary target и Swift-обёртка UniFFI.
  - deps: CORE-001 · size: M · parallel: yes · веха: M0 · ref: 02 §1.4, 04 §4.4
  - done when: XCTest на симуляторах iOS и tvOS вызывает `core_version()`.
- [x] **CORE-004** Android: AAR `pa-core-android`
  - Что: cargo-ndk → jniLibs (arm64-v8a, armeabi-v7a, x86_64), Gradle-модуль с UniFFI Kotlin.
  - deps: CORE-001 · size: S · parallel: yes · веха: M0 · ref: 02 §1.4
  - done when: instrumented-тест на эмуляторе вызывает ядро.
- [x] **CORE-005** `pa-model`: доменные типы
  - Что: MediaItem, Work, Season, Episode, MediaFile, Track, Album, Artist, Streamer, Video; `MediaKey` (`file:<fp>`, `tmdb:…`, `twitch:vod:<id>`, `twitch:rec:<id>`, `twitch:clip:<slug>`); `PlaybackItem` (source_type, position, duration, updated_at, device_id); serde и версия схемы.
  - deps: REPO-001 · size: M · parallel: no · веха: M0 · ref: 04 §1.8, 06 §5.2, 01 §2.7
  - done when: round-trip-тесты serde; `MediaKey` парсится и печатается без потерь.
- [x] **CORE-006** `pa-runtime`: жизненный цикл и конфигурация
  - Что: tokio-runtime в ядре, init/shutdown/foreground/background, каталоги данных по платформам (на tvOS — Application Support и Caches), колбэк-интерфейсы платформы, настройки (KV в SQLite, миграции, экспорт и импорт).
  - deps: CORE-001, CORE-005 · size: M · parallel: no · веха: M0 · ref: 02 §4, 04 §1.4 п.5
  - done when: тесты жизненного цикла; повторный init после shutdown работает; настройки переживают перезапуск.
- [x] **CORE-007** `pa-secrets`: хранилище секретов
  - Что: трейт SecretStore. Десктоп — крейт `keyring` (DPAPI, Keychain, Secret Service; без них — зашифрованный файл и предупреждение). Мобильные и tvOS — UniFFI-колбэк в Keychain (`AfterFirstUnlock`) и Android Keystore + Tink. Маскирование секретов в логах.
  - deps: CORE-006 · size: M · parallel: yes · веха: M1 · ref: 04 §5.1
  - done when: интеграционные тесты на Linux, Windows и macOS; на Android и iOS — instrumented-тест и XCTest.
- [x] **CORE-008** `pa-log`, диагностический отчёт, crash-отчёты по opt-in
  - Что: tracing с ротацией, вырезание путей и токенов; экспорт zip-отчёта (логи, версии, конфиг без секретов); перехват panic и сбор нативных крэш-логов локально; отправка — только вручную пользователем (заготовка GitHub issue), без серверов.
  - deps: CORE-006 · size: M · parallel: yes · веха: M1 · ref: 01 §1.5 (приватность), §2.5 п.4, S §1
  - done when: тест проверяет, что в отчёте нет путей пользователя и токенов; без opt-in ничего не сохраняется.
- [x] **CORE-009** Шина событий и модель ошибок
  - Что: стрим событий ядра в UI (library, scan, jobs, sync, playback) через FRB Stream и UniFFI callback; стабильные коды ошибок, текст сообщения формирует клиент через l10n.
  - deps: CORE-006, CORE-002 · size: S · parallel: no · веха: M0 · ref: 04 §1.5
  - done when: Dart-тест получает события скана; у каждой публичной ошибки есть код.
- [ ] **CORE-010** Smoke-приложения M0 на 7 платформах
  - Что: Flutter (Android, iOS, iPadOS, macOS, Windows, Linux) и tvOS (TV-001) показывают `core_version()` и собираются в CI.
  - deps: CORE-002, CORE-003, CORE-004, UI-001, TV-001, CI-004, CI-005, CI-007 · size: S · parallel: yes · веха: M0 · ref: S §9 этап 0, 04 §6 п.1
  - done when: скриншоты со всех платформ в PR; все job CI зелёные.
- [x] **CORE-011** `pa-jobs`: персистентная очередь задач
  - Что: таблица `jobs`, состояния queued → waiting_resources → running → paused/retrying → done/failed/cancelled, приоритеты (live-запись выше всего), лимиты параллельности по типу, backoff, пауза по сети, батарее и Wi-Fi-only, события прогресса.
  - deps: CORE-006, LIB-001 · size: M · parallel: yes · веха: M1 · ref: 04 §1.10
  - done when: задача переживает kill процесса и докачивается; property-тест переходов состояний.
- [x] **CORE-012** `pa-storage`: места хранения, квоты, retention
  - Что: storage_targets (тип, квота, резерв свободного места), оценка размера перед стартом, мониторинг и пауза задач при пересечении резерва, политики «хранить N / X дней / просмотренные через Y», корзина на 7 дней, атомарный перенос tmp → rename, чистка tmp при старте.
  - deps: CORE-011 · size: M · parallel: yes · веха: M4 · ref: 04 §1.10
  - done when: интеграционные тесты квот и retention на временной ФС.
- [x] **CORE-013** Флейворы сборки `store` и `full`
  - Что: cargo features `store`/`full`, `twitch-archive`, `donation-links`; константа флейвора во всех клиентах (dart-define, Gradle flavors, Xcode configs); CI-тест, что store-бинарь не содержит символов и строк архива Twitch и донат-ссылок.
  - deps: CORE-006 · size: M · parallel: no · веха: M1 · ref: S §4, §6; 06 §2.7 п.4
  - done when: CI проверяет store-артефакты всех платформ (`nm` / `strings`) и падает при находке.
- [x] **CORE-014** Клиент удалённого конфига без серверов
  - Что: загрузка подписанного JSON из публичного репо (`config/`, через GitHub Pages или raw), проверка подписи minisign встроенным ключом, ETag, кэш, откат на встроенную копию, флаги kill-switch.
  - deps: CORE-006 · size: S · parallel: yes · веха: M2 · ref: S §3 (Twitch), 06 §2.6
  - done when: тесты: неверная подпись отклоняется; офлайн берётся последняя валидная копия.
- [x] **CORE-015** Платформенные хранилища секретов: Android Keystore и Apple Keychain
  - Что: реализации колбэка `PlatformSecretStore` из CORE-007 — Android (Keystore-ключ + Tink AEAD поверх приватного DataStore) и iOS/iPadOS/tvOS (Keychain, `kSecAttrAccessibleAfterFirstUnlock`); вызов `secrets_open` при старте приложения; доступ к секретам из Flutter (`pa_core` через FRB) на мобильных.
  - deps: CORE-007 · size: M · parallel: yes · веха: M1 · ref: 04 §5.1, docs/dev/secrets.md
  - done when: instrumented-тест на эмуляторе Android и XCTest на симуляторе iOS: запись, чтение, перезапись, удаление, переживает перезапуск процесса.
- [x] **CORE-016** Диагностика: логи сканирования и проверка pa-log на Windows
  - Что: отчёт владельца (Windows, alpha.10) был без логов при включённой диагностике — кроме pa-sync ни один крейт не писал события `tracing`; pa-log на Windows работает (тест на CI Windows и macOS). Скан пишет в журнал смену этапов и все ошибки источников; решения по метаданным — META-033.
  - deps: CORE-008 · size: S · parallel: yes · веха: M1 · ref: отчёт владельца 2026-11-16, ADR-0082
  - done when: тест `pa-log/tests/logs.rs` проходит на Linux, Windows и macOS; скан с включённой диагностикой пишет строки в лог.

### 3.4. NET — источники, сетевые протоколы, Plex/Jellyfin/Emby

- [x] **NET-001** `pa-vfs`: трейт Vfs и локальная ФС
  - Что: `Vfs` (list, stat, open → `ByteSource{read_at, size}`), `LocalFs`, общий контракт-тест-сьют, который обязаны проходить все бэкенды.
  - deps: REPO-001, CORE-005 · size: S · parallel: no · веха: M1 · ref: 02 §1.4, 04 §1.3
  - done when: контракт-тесты проходят на LocalFs под Linux, Windows и macOS.
- [x] **NET-002** libsmb2: сборка и `smb2-sys`
  - Что: вендоринг libsmb2 (LGPL-2.1), сборка динамической библиотеки для всех таргетов (на iOS и tvOS — embedded framework), безопасная Rust-обёртка.
  - deps: NET-001 · size: M · parallel: yes · веха: M1 · ref: 02 §3.1, §4
  - done when: на всех таргетах бинарь линкуется динамически (проверка `otool`/`ldd`/`dumpbin`).
- [x] **NET-003** SMB2/3 бэкенд
  - Что: NTLMSSP, подпись и шифрование SMB3 (`smb3_set_seal`), листинг, чтение с read-ahead и параллельным prefetch (буфер 32–256 МБ, настраиваемый), SMB1 только по явному флагу с предупреждением.
  - deps: NET-002 · size: L · parallel: yes · веха: M1 · ref: 02 §4, 04 §5.2
  - done when: контракт-тесты против Samba в CI; поток 80 Мбит/с держится при netem-профиле «Wi-Fi» (30 мс, 1 % потерь). Итог: контракт-тесты есть; на профиле с потерями 29–66 Мбит/с — цель по скорости вынесена в NET-021 (ADR-0033).
- [x] **NET-004** WebDAV бэкенд
  - Что: reqwest + quick-xml (PROPFIND), Basic и Digest, Range, редиректы, самоподписанные сертификаты с TOFU.
  - deps: NET-001 · size: M · parallel: yes · веха: M1 · ref: 01 §1.5, 02 §4
  - done when: контракт-тесты против nginx, Apache, `rclone serve` и Nextcloud.
- [ ] **NET-005** NFS v3/v4 бэкенд (libnfs) [P1]
  - Что: libnfs (LGPL, динамически), userspace-клиент без mount.
  - deps: NET-001, CI-004 · size: M · parallel: yes · веха: M1 · ref: 02 §4
  - done when: контракт-тесты против NFS-ganesha (v3 и v4).
- [x] **NET-006** SFTP и FTP/FTPS бэкенды [P1]
  - Что: russh + russh-sftp (host key TOFU), suppaftp (REST для seek).
  - deps: NET-001 · size: M · parallel: yes · веха: M1 · ref: 02 §4
  - done when: контракт-тесты против OpenSSH и vsftpd.
- [x] **NET-007** `pa-proxy`: loopback HTTP Range-сервер
  - Что: `127.0.0.1:<port>` со случайным токеном в пути, отдаёт любой ByteSource с поддержкой Range; лимиты соединений; запасной путь для AVPlayer и ExoPlayer.
  - deps: NET-001 · size: S · parallel: yes · веха: M1 · ref: 02 §1.4, 04 §1.2
  - done when: ffprobe и curl читают файл через прокси; запрос без токена получает 403.
- [x] **NET-008** Адаптеры ByteSource для FFmpeg и mpv
  - Что: FFmpeg `AVIOContext` (read/seek) и mpv `stream_cb` (C ABI) поверх ByteSource.
  - deps: NET-001, PLAY-001 · size: M · parallel: yes · веха: M1 · ref: 02 §4
  - done when: тест: libavformat открывает MKV с WebDAV через адаптер; mpv играет `pa://<id>`.
- [x] **NET-009** mDNS/DNS-SD обнаружение
  - Что: `mdns-sd` для `_smb._tcp`, `_webdav._tcp`, `_nfs._tcp`, `_projectalpha._tcp`; на iOS и tvOS — NWBrowser через колбэк; Info.plist (`NSLocalNetworkUsageDescription`, `NSBonjourServices`); Android MulticastLock.
  - deps: CORE-006 · size: M · parallel: yes · веха: M1 · ref: 02 §4, 04 §1.6, ADR-0019
  - done when: тестовый Samba с Avahi находится на Linux, Android и iOS-симуляторе. Сделано в ядре (`pa-discovery`, колбэки `PlatformBrowser` и `MulticastLock`), проверено на Linux; обвязка и проверка на Android и iOS — NET-020.
- [x] **NET-010** WS-Discovery, NetBIOS, Plex GDM, Jellyfin UDP
  - Что: обнаружение Windows-шар (WS-Discovery, NetBIOS NS), Plex (UDP 32414), Jellyfin (UDP 7359); multicast на Apple — только после выдачи entitlement (PKG-012).
  - deps: NET-009 · size: M · parallel: yes · веха: M4 · ref: 02 §4, 04 §1.6
  - done when: в LAN-тесте находятся шара Windows и сервер Jellyfin в Docker.
- [x] **NET-011** Менеджер источников
  - Что: модель источника (тип, адрес, креды в SecretStore, опции, «сканировать в библиотеку», выключение автоскана), статус (онлайн, последний скан, ошибки), тест скорости до источника.
  - deps: NET-001, CORE-007, LIB-001 · size: M · parallel: no · веха: M1 · ref: 01 §2.5 п.3–4, 04 §1.4
  - done when: CRUD-тесты; пароль не попадает ни в SQLite, ни в логи.
- [x] **NET-012** Plex: вход, серверы, библиотеки
  - Что: plex.tv PIN-вход (код на TV), выбор подключения (local, remote, relay), пользователи Plex Home, библиотеки и метаданные в общей модели.
  - deps: NET-011 · size: M · parallel: yes · веха: M4 · ref: 01 §1.5, 04 §1.5
  - done when: интеграционный тест против Plex Media Server в Docker (claim-токен в секретах CI) или записанные ответы. Сделано (ADR-0131): крейт `pa-plex` — вход кодом на plex.tv/link (пароль Plex не вводится), пользователи Plex Home и переключение с PIN, серверы и их подключения, упорядоченные локальное → удалённое → relay (HTTP только в LAN) и проверяемые все сразу, с переходом на следующее при ошибке; библиотеки, элементы с внешними id, картинки и файлы, аудиоплейлисты; `PlexFs` — библиотеки как дерево `pa-vfs` (NFO, постеры, версии, части); вид источника `plex` в `pa-sources` (в хранилище секретов — токен сервера), `PlexSignIn`, `CorePlex` в pa-frb; в приложении «Сервер Plex» — код сразу, «Кто смотрит?», выбор сервера (найденный в сети выбран заранее, единственный добавляется сам). Тесты на синтетических ответах plex.tv и сервера (`pa-plex/tests`, `pa-sources/tests/plex.rs`, `pa-catalog/tests/plex.rs`: скан, плейлист, поток через прокси побайтно); живого Plex в Docker нет — без claim-токена он не отдаёт библиотеки.
- [x] **NET-013** Plex: воспроизведение, прогресс, транскод по запросу
  - Что: URL direct play, timeline и scrobble, двусторонняя синхронизация «просмотрено» и Continue Watching, плейлисты, транскод по долгому нажатию на Play.
  - deps: NET-012, PLAY-003 · size: M · parallel: yes · веха: M4 · ref: 01 §1.5
  - done when: прогресс, выставленный в нашем клиенте, виден в веб-интерфейсе Plex, и наоборот.
- [x] **NET-014** Jellyfin: клиент
  - Что: клиент по OpenAPI, Quick Connect, пользователи, библиотеки, Continue Watching (включая удаление из него), избранное, вторичные адреса, отчёты о воспроизведении, DirectPlay/DirectStream/Transcode HLS, trickplay.
  - deps: NET-011, PLAY-003 · size: L · parallel: yes · веха: M4 · ref: 01 §1.5
  - done when: интеграционные тесты против Jellyfin в Docker (фиксированная версия). Сделано (ADR-0174): крейт `pa-jellyfin` — свой клиент по OpenAPI 10.10 на ureq (вход паролем и Quick Connect, пользователи, библиотеки, Continue Watching и удаление из него, избранное, «просмотрено», вторичные адреса с переключением, отчёты start/progress/stop, DirectPlay/DirectStream/Transcode HLS по профилю устройства, trickplay и Media Segments); `JellyfinFs` — библиотеки сервера как дерево `pa-vfs` (NFO с ид, постеры, trickplay и сегменты как сайдкары), поэтому сервер сканируется в общую медиатеку и играет через прокси; вид источника `jellyfin` в `pa-sources` (в хранилище секретов — токен), `CoreJellyfin` в pa-frb; в приложении форма «Сервер Jellyfin» (пароль или код Quick Connect, другие адреса), HLS-URL сервера для DirectStream/Transcode, отчёты из сохранений прогресса, избранное и «просмотрено» на сервер, импорт позиций/просмотренного/избранного после скана. Тесты против `jellyfin/jellyfin:10.10.7` в Docker со сгенерированной медиатекой (`pa-jellyfin/tests/server/run.sh`): клиент (7 тестов) и скан + поток через прокси побайтно + отчёты (pa-catalog). Пункта «Удалить из „Продолжить просмотр“» в интерфейсе нет (как и для локальных файлов) — вызов есть в ядре и мосте.
- [x] **NET-015** Emby: клиент
  - Что: на базе Jellyfin-клиента с адаптером различий API.
  - deps: NET-014 · size: M · parallel: yes · веха: M4 · ref: 01 §1.5
  - done when: тесты против Emby в Docker. Сделано (ADR-0174): `pa-jellyfin` с `ServerKind::Emby` — заголовки `X-Emby-*`, пути `/Users/{id}/…`, удаление из «Продолжить» через `HideFromResume`, без Quick Connect (вход кодом у Emby — только через облачный Emby Connect), маркеры глав → `<stem>.jellyfin.json`, превью сервера → `<stem>.bif`; вид источника `emby` в `pa-sources`, `CoreJellyfin.probe/sign_in` с видом сервера; в приложении «Сервер Emby» больше не «скоро» (форма только с паролем). Тесты против `emby/embyserver:4.10.2.0` в Docker со сгенерированной медиатекой (`pa-jellyfin/tests/emby/run.sh`): клиент (7 тестов) и скан + поток через прокси + отчёты (pa-catalog). Только локально, не в CI: Emby Server проприетарный, лицензия личная некоммерческая. Превью и метки, которые делает Emby Premiere, проверены юнит-тестами, не против сервера.
- [x] **NET-016** Subsonic/OpenSubsonic клиент [P1]
  - Что: артисты, альбомы, треки, стриминг, scrobble; совместимость с Navidrome.
  - deps: NET-011 · size: M · parallel: yes · веха: M6 · ref: 01 §1.5 (музыка)
  - done when: тесты против Navidrome в Docker.
- [x] **NET-017** Облачные хранилища [P1]
  - Что: сначала MEGA и Google Drive, затем OneDrive и Dropbox (российских сервисов нет — решение владельца 2026-11-24). MEGA — e-mail и пароль (+ код 2FA) или публичная ссылка; Google Drive, OneDrive и Dropbox — OAuth с PKCE (public client, без client secret в коде; если провайдер требует секрет — свой client_id пользователя).
  - deps: NET-004 · size: L · parallel: yes · веха: M4 · ref: 01 §1.5
  - done when: контракт-тесты Vfs против тестовых аккаунтов (вручную, по чек-листу) и моков. Сделано (ADR-0146): крейт `pa-cloud` — любой `Drive` как `pa-vfs` только на чтение (чтение диапазонами с упреждением, кэш листингов, одинаковые имена → ` (2)`, документы без байтов пропускаются); MEGA — свой клиент JSON API без SDK (вход v1/v2 с 2FA, хранится сессия, пароль — нет; AES-CTR расшифровка с любого смещения; публичные ссылки на папку и файл, ключ — в защищённом хранилище); Google Drive, OneDrive, Dropbox — OAuth 2.0 + PKCE, loopback `127.0.0.1:47290` и `kinolune://oauth` на Android со своим клиентом, refresh token в SecretStore с перезаписью при ротации, client ID из сборки (`PA_*_CLIENT_ID`) или свой в «Дополнительно»; виды источника `mega`, `gdrive`, `onedrive`, `dropbox` в `pa-sources`, `CoreCloud` в FRB, пункты «Облачные хранилища» в «Добавить» (ru/en). Тесты: контракт `pa-vfs` для всех четырёх против моков API (MEGA — и для ссылки на папку), векторы NIST/RFC для AES/CTR/PBKDF2, RSA сессии, `pa-sources/tests/cloud.rs`, `test/cloud_source_test.dart`; ручная проверка — [docs/qa/cloud-storages-checklist.md](qa/cloud-storages-checklist.md).
- [x] **NET-018** Прочие источники [P2]: UPnP/DLNA, `.strm`, M3U/M3U8
  - Что: UPnP ContentDirectory browse; разбор `.strm` и плейлистов M3U как источников.
  - deps: NET-011 · size: M · parallel: yes · веха: M10 · ref: 01 §1.5
  - done when: тест против minidlna в Docker; M3U с HTTP-ссылками воспроизводится. Сделано (ADR-0124): крейт `pa-vfs-http` — HTTP-файл с чтением по диапазонам и политика ссылок по зонам (ссылка из списка не ведёт в зону менее публичную, чем место списка; link-local и адрес метаданных облака — никогда; проверка в резолвере на каждом соединении и редиректе), `PlaylistFs` (M3U/M3U8 по ссылке или файлу: файлы по `#EXTINF`, папки по `group-title`, эфиры IPTV не показываются и не планируются — решение владельца 2026-11-18), `.strm` в любом источнике сканируется как видео и играет ссылку; крейт `pa-dlna` — SSDP-поиск на всех интерфейсах, описания устройств, постраничный `Browse`, `DlnaFs` (корень — вид «папки» сервера, чтобы файл попадал в медиатеку один раз); виды источника `dlna` и `playlist` без входа, FRB `dlna_search`; в приложении DLNA-серверы в «В этой сети» и формы «Сервер DLNA / UPnP» и «Плейлист M3U». Тесты против minidlna в Docker (`pa-dlna/tests/minidlna/run.sh`: поиск SSDP, дерево, поток, скан в медиатеку и поток через прокси) и `pa-catalog/tests/links.rs` (M3U из HTTP-ссылок сканируется и играет через прокси побайтно).
- [x] **NET-019** Офлайн-загрузки из источника на устройство [P1]
  - Что: копирование файла через pa-jobs с докачкой по offset; на iOS для SMB/NFS — только в foreground или `BGProcessingTask`; Android — WorkManager + foreground service `dataSync`; на tvOS загрузок нет.
  - deps: NET-001, CORE-011 · size: M · parallel: yes · веха: M4 · ref: 04 §1.9, 02 §4
  - done when: загрузка 4 ГБ с SMB докачивается после обрыва сети; прогресс приходит в UI. Сделано (ADR-0067): крейт `pa-offline` (задача `offline_copy` на pa-jobs + pa-storage, докачка по длине `.part`, версия, части, сайдкары, постер), копия привязана к исходному файлу (`offline_copies`/`offline_files`), `SourceOpener` отдаёт копию; «Загружено» по реальным копиям; `CoreOffline` в pa-frb; кнопки «Скачать», экран «Загрузки» и настройки (папка, Wi-Fi only, «удалять просмотренное»). Стенд Samba/WebDAV: 4 ГБ с SMB докачиваются после обрыва сети на 20 с и после SIGKILL, файл совпадает побайтно и играет через прокси с остановленным Samba. Android в фоне (ADR-0174): foreground service `dataSync` с уведомлением (прогресс, пауза, продолжить, отмена), движок Flutter живёт без активности, пока загрузки идут, WorkManager перезапускает после смерти процесса и подменяет сервис, если его не дали запустить из фона; Wi-Fi only (ограничение сети у кика) и энергосбережение (пауза без видимого UI). Проверено на эмуляторе со стендом Samba/WebDAV. iOS — NET-022.

- [x] **NET-020** Обвязка обнаружения в LAN на Android и Apple
  - Что: Android — `MulticastLock` (`CHANGE_WIFI_MULTICAST_STATE`) как реализация `pa_discovery::MulticastLock`; iOS и tvOS — `NWBrowser` как `PlatformBrowser`, `Info.plist` (`NSLocalNetworkUsageDescription`, `NSBonjourServices` из `bonjour_services()`); экспорт через FFI.
  - deps: NET-009, CORE-002 · size: S · parallel: yes · веха: M1 · ref: ADR-0019, 02 §4
  - done when: тестовый Samba с Avahi находится на Android и в iOS-симуляторе. Сделано: `CoreDiscovery` в pa-frb (поток списков, `MulticastLock` через Dart), «В этой сети» в добавлении источника; `LanDiscovery` + `PlatformBrowser` в pa-ffi, `NWBrowserPlatformBrowser` в PACore, `Info.plist` tvOS. Samba с Avahi в Docker найден на Linux (Rust и UI на настоящем ядре); эмулятор Android находит SMB-хосты LAN, но не docker-сеть (SLIRP); на macOS и симуляторах iOS и tvOS (CI) `NWBrowser` находит `_webdav._tcp`, опубликованный `NWListener`.
- [x] **NET-021** SMB: скорость на каналах с потерями
  - Что: адаптивное число соединений и размер окна prefetch по измеренной скорости и RTT в `pa-vfs-smb`; профиль замера, близкий к реальному Wi-Fi (потери исправляет канальный уровень), плюс прежний netem-профиль.
  - deps: NET-003 · size: M · parallel: yes · веха: M2 · ref: ADR-0033
  - done when: 80 Мбит/с на профиле «30 мс, 1 % потерь» или обоснованный пересмотр цели в ADR-0033 с замером на реальном Wi-Fi. Сделано (ADR-0033, раздел NET-021): `Tuner` в `pa-vfs-smb` удваивает параллельные блоки (4 → 32), пока читатель ждёт сеть и RTT маленького запроса не растёт, откатывает шаг при очереди; окно 64–128 МиБ по скорости и времени блока; блоки позади читателя вытесняются первыми (LRU выбрасывал непрочитанные). Стенд `tests/servers/bench.sh` (профили lan, gige, wifi с 0,1 % потерь после повторов 802.11, lossy 30 мс / 1 %), release, медианы до → после: lossy 23 → 174 Мбит/с, wifi 67 → 159, gige 952 → 951, lan без изменений; тест 80 Мбит/с в контракт-сьюте включён. Замер на настоящем Wi-Fi — строки SRC-127…130 каталога (пример `smb_speed`).
- [ ] **NET-022** Фоновые офлайн-загрузки на iOS [P1]
  - Что: офлайн-копии (ADR-0067) продолжаются в фоне на iOS/iPadOS: WebDAV/HTTP — фоновый `URLSession` (докачка с `.part` по Range после возврата в приложение), SMB/NFS — `BGProcessingTask` (сеть, зарядка по политике) и короткое продление `beginBackgroundTask` при сворачивании; Wi-Fi only через `allowsCellularAccess`/`NWPathMonitor`, режим энергосбережения (`isLowPowerModeEnabled`); прогресс в Live Activity — опционально. По образцу Android (ADR-0174): одна очередь `pa-jobs` в процессе, платформа только держит процесс и будит его.
  - deps: NET-019, PLAY-APL-004 · size: M · parallel: yes · веха: M5 · ref: ADR-0067, ADR-0174, 04 §1.9
  - done when: в симуляторе iOS загрузка с WebDAV стенда продолжается после сворачивания и докачивается после убийства процесса; `e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:…]` поднимает загрузку SMB; Wi-Fi only не качает по сотовой сети.

- [x] **NET-023** Запись в источники: загрузка, папки, перенос, удаление
  - Что: VFS сейчас только читает. Добавить операции записи для локальной папки, SMB (libsmb2 write/mkdir/rename/unlink), WebDAV (PUT/MKCOL/MOVE/COPY/DELETE), SFTP и FTP: создать папку, загрузить файл потоком с докачкой (`.part` + переименование в конце), переименовать/переместить (на сервере, если протокол умеет; иначе копирование + проверка + удаление), удалить в корзину источника (`.kinolune-trash/`, 30 дней) и насовсем; флаг «можно писать» у каждого источника (общая папка только для чтения определяется сама и кнопки записи скрываются); конфликты имён — переименовать/заменить/пропустить; после записи — инкрементальное обновление каталога без полного скана.
  - deps: NET-003, NET-004, NET-006 · size: L · parallel: yes · веха: M3 · ref: ADR-0099
  - done when: контракт-тесты на своих контейнерах Samba, WebDAV (rclone serve), SFTP, FTP и локальной папке: загрузка 1 ГБ с обрывом и докачкой, перенос между папками и между источниками, корзина, источник только для чтения.
- [x] **NET-024** Постоянная проверка доступности серверов и источников
  - Что: запрос владельца 2026-11-24. Один монитор в ядре (`pa-runtime`) для всего, к чему ходит приложение, **независимо от того, как это добавили** (вручную, из «В этой сети», по QR, пришло синхронизацией с другого устройства, папка синхронизации выбрана сама): SMB, NFS, WebDAV, SFTP, FTP, Jellyfin/Emby/Plex, свой сервер Kinolune, хаб и соседи синхронизации в LAN, папка синхронизации, облака. Активная лёгкая проверка по типу (TCP + рукопожатие протокола: SMB negotiate, `/health`, `/System/Ping`, `/identity`, `PROPFIND` корня) раз в 30 с, пока приложение на экране; при недоступности — backoff до 5 мин; сразу — при смене сети и при пробуждении. Пассивные сигналы: любая ошибка или успех реальной операции (скан, воспроизведение, sync) обновляет статус без лишнего запроса. Статусы: «доступен», «медленно» (RTT/таймауты), «нет доступа» (пароль, токен, права), «недоступен с ЧЧ:ММ», «нет сети на устройстве»; история последних переходов. Поток событий в FRB для UI (UI-053) и для синхронизации; на сервере Kinolune тот же монитор следит за соседями кластера (SYNC-019). Телефон в фоне не опрашивает (батарея).
  - deps: NET-011, SYNC-006, SYNC-007, SRV-001 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-24, ADR-0157
  - done when: контракт-тесты на контейнерах Samba, WebDAV, SFTP, FTP, Jellyfin и своём сервере: остановка контейнера → «недоступен» ≤ 35 с, запуск → «доступен» ≤ 10 с после события сети или ≤ 5 мин по backoff; неверный пароль → «нет доступа», а не «недоступен»; источник, пришедший синхронизацией, и папка синхронизации проверяются так же, как добавленные вручную; в фоне на Android нет опросов (тест планировщика). Сделано: монитор `pa_runtime::availability` (чистый автомат `Tracker` + поток `Monitor`) — 30 с на экране, backoff 30 с → 5 мин при недоступности, проверка сразу при смене сети и возврате на экран, на телефоне в фоне опросов нет, на десктопе/ТВ в фоне раз в 5 мин; статусы «доступен / медленно / нет доступа / недоступен с / нет сети» и история переходов; источники всех видов независимо от способа добавления (`pa_sources::availability`: TCP + вход через свой бэкенд, облака не чаще раза в 5 мин), устройства семьи и папка синхронизации (`attach_sync`), свой сервер и хаб (`set_endpoints`, `/health`); пассивные сигналы из статусов сканов, раундов папки и `report_*`; поток в FRB `CoreAvailability.watch()`, в приложении `services.availability` и статус на карточке источника. Контракт-тесты на контейнерах (`pa-sources/tests/availability_servers/run.sh`) написаны, вечерний прогон — за владельцем; свой сервер Kinolune в контракт не входит (нет образа).
- [x] **NET-025** Коннектор Nextcloud: вход через браузер, автоадрес, общие папки, быстрое пересканирование
  - Что: запрос владельца 2026-12-02 — поверх `pa-vfs-webdav` (NET-004) отдельный тип источника «Nextcloud»: вход Login Flow v2 (пользователь вводит только адрес сервера, подтверждает в браузере, приложение получает пароль приложения; свой пароль не вводится и не хранится, отзыв — в настройках Nextcloud); адрес WebDAV `remote.php/dav/files/<user>` определяется сам (`status.php`, capabilities); видны «Поделились со мной» и внешние хранилища; пересканирование по ETag папок (не перечитывать неизменённые); превью личных фото и видео через Preview API; загрузка больших файлов частями с докачкой (chunked upload v2) для экрана «Файлы» (UI-035); плитка «Nextcloud» в мастере источников и на первом запуске (иконка по их brand guidelines, DSN-007). Бесплатно: работает локально, без нашего бэкенда. ownCloud — тем же путём, где API совпадает.
  - deps: NET-004, UI-035 · size: M · parallel: yes · веха: M3 · ref: запрос владельца 2026-12-02
  - done when: контракт-тесты против Nextcloud в контейнере: Login Flow v2 (с фейковым подтверждением), автоопределение адреса, общая папка, повторный скан без изменений не перечитывает каталог (счётчик PROPFIND), загрузка 1 ГБ частями с обрывом и докачкой; widget-тесты мастера (ru/en/uk). Сделано (ADR-0202): крейт `pa-nextcloud` — поиск сервера по `status.php` из того, что ввёл пользователь (без схемы, ссылка из браузера, адрес WebDAV), Login Flow v2, id пользователя и адрес WebDAV через OCS, «Поделились со мной» и внешние хранилища, превью (`core/preview.png`), `NextcloudFs` с кэшем листингов по ETag (неизменённое дерево — один PROPFIND) и chunked upload v2 по 10 МиБ с докачкой по id загрузки; имена `*.part` (запрещены Nextcloud 31) хранятся как `*.kinolune-part`. Источник хранится как `webdav` с `SourceOptions.nextcloud` (без миграции, старые сборки видят WebDAV); FRB `CoreNextcloud`; в приложении плитка «Nextcloud» в мастере и на первом запуске, форма: адрес → браузер → «Вы вошли как…» с общими папками и внешними хранилищами; самоподписанный сертификат по отпечатку; пароль приложения вручную для ownCloud; «Войти заново». Контракт-тесты против nextcloud:31 в Docker (`pa-nextcloud/tests/nextcloud/run.sh`, 7 тестов, вход в браузере играет `confirm_login.py`) прошли на сервере сборки; widget-тесты формы в ru/en/uk. Не сделано: превью в конвейере миниатюр приложения, логотип Nextcloud (нейтральный значок DSN-007 `PaSourceIcon.nextcloud`), проверка на живом устройстве.

### 3.5. LIB — медиатека: БД, сканер, поиск, прогресс

- [x] **LIB-001** Схема SQLite v1 и миграции
  - Что: File, FileGroup, FileGroupMember, Work, ExternalId, Title, Season, Episode, EpisodeMapping, AnimeEntry, Match, MatchCandidate, FolderRule, DisplayPreference, ProviderCache, Profile, Progress, Favorite, Collection, Playlist, jobs; WAL, foreign keys; refinery-миграции; одна схема для клиента и сервера.
  - deps: CORE-005 · size: M · parallel: no · веха: M1 · ref: 03 §5, 04 §1.3, §1.5
  - done when: миграция с нуля проходит; тест целостности FK; схема задокументирована в `docs/dev/db.md`.
- [x] **LIB-002** Политика миграций expand→contract
  - Что: правило «обратная совместимость на одну версию» (нужно для отката сервера и дистрибутива), фикстуры БД всех прошлых версий, тест «новая БД + старый код читает».
  - deps: LIB-001 · size: S · parallel: yes · веха: M1 · ref: 05 §4.2 п.6
  - done when: CI прогоняет миграции на фикстурах всех выпущенных версий.
- [x] **LIB-003** `pa-scanner`: поверхностный инкрементальный скан
  - Что: обход через Vfs, запись (path, size, mtime), сравнение для инкрементального прохода, мягкое удаление пропавших с grace-периодом, события прогресса, отмена.
  - deps: LIB-001, NET-001 · size: M · parallel: no · веха: M1 · ref: 04 §1.4
  - done when: 10 000 файлов на Samba в CI сканируются меньше 60 с; повторный скан без изменений — меньше 10 с.
- [x] **LIB-004** Отпечатки файлов: OSHash и ed2k
  - Что: OSHash (размер + 64 КБ в начале и конце, 2 range-запроса) для всех файлов; ed2k (MD4, блоки по 9 500 КБ) — фоновой задачей, по умолчанию только на сервере и десктопе.
  - deps: LIB-003 · size: S · parallel: yes · веха: M1 · ref: 03 §4.2 [0], [2]
  - done when: тест-векторы OSHash и ed2k совпадают с эталонными реализациями.
- [x] **LIB-005** Watcher изменений
  - Что: `notify` (inotify, FSEvents, ReadDirectoryChangesW) с дебаунсом для локальных путей; SMB2 CHANGE_NOTIFY там, где поддерживается; для остальных сетевых источников — таймер, скан при открытии и pull-to-refresh.
  - deps: LIB-003 · size: M · parallel: yes · веха: M1 · ref: 04 §1.4 п.3, §1.5
  - done when: новый файл в локальной папке появляется в библиотеке меньше чем за 5 с.
- [x] **LIB-006** `pa-probe`: анализ контейнера
  - Что: libavformat по первым 2–8 МБ: контейнер, длительность; видео — кодек, разрешение, тип HDR (HDR10, HDR10+, HLG, DV: профиль и compat id); аудио — кодек, каналы, язык, признак Atmos/JOC; субтитры, главы, теги, вложения.
  - deps: LIB-003, PLAY-001 · size: M · parallel: yes · веха: M1 · ref: 03 §4.2 [2], 02 §2.3
  - done when: на тест-сэмплах QA-002 все поля определяются верно.
- [x] **LIB-007** Структурный анализ папок
  - Что: дисковые структуры (BDMV, VIDEO_TS, ISO) как один элемент; склейка частей (cd1/part1/disc1); extras (`-trailer`, Featurettes, NCOP/NCED, sample, «файл меньше N % длительности соседей»); sidecar-субтитры (`movie.ru.forced.srt`); NFO; локальный арт (poster, fanart, clearlogo).
  - deps: LIB-003 · size: M · parallel: yes · веха: M1 · ref: 03 §4.2 [1], 01 §1.5
  - done when: таблица тест-кейсов A10, A12 и A13 из таксономии проходит.
- [x] **LIB-008** Поиск FTS5
  - Что: индекс фильмов, сериалов, эпизодов, людей, коллекций, Twitch-VOD и стримеров, музыки; ранжирование; нормализация с транслитом; группировка результатов.
  - deps: LIB-001 · size: M · parallel: yes · веха: M1 · ref: 01 §1.5, 06 §5.3
  - done when: запрос «ирония судьбы» находит `Ironiya.sudby…`; поиск по 50 000 элементам быстрее 50 мс.
- [x] **LIB-009** Запросы библиотеки: фильтры, сортировки, виды
  - Что: комбинируемые фильтры (жанр, год, просмотрено, разрешение, HDR, аудиоформат, источник), сортировки, сохранение сортировки отдельно для каждого вида, «умные полки» (сохранённые фильтры, закрепляемые на Home), алфавитный индекс, опция «папки сверху».
  - deps: LIB-001 · size: M · parallel: yes · веха: M1 · ref: 01 §3 п.5
  - done when: тесты комбинаций фильтров; ответ меньше 30 мс на 20 000 элементов.
- [x] **LIB-010** Версии, коллекции, избранное, плейлисты
  - Что: Smart Groups (несколько файлов одного Work: 4K, 1080p, Director's Cut) и версия по умолчанию; коллекции TMDB и пользовательские [P1]; избранное и закрепление на Home; плейлисты видео [P1].
  - deps: LIB-001 · size: M · parallel: yes · веха: M1 · ref: 01 §1.5
  - done when: два файла одного фильма показываются одной карточкой с выбором версии.
- [x] **LIB-011** Прогресс, история, «Продолжить», Up Next
  - Что: запись PlaybackItem, правило «в процессе» (от 2–3 % до 90–95 %, пороги настраиваются), «просмотрено» монотонно, запрос ряда «Продолжить» по `updated_at`, следующий эпизод для Up Next, «Убрать из ряда».
  - deps: LIB-001 · size: M · parallel: yes · веха: M1 · ref: 01 §2.7
  - done when: тесты порогов и Up Next на границе сезонов и для спешлов.
- [x] **LIB-012** Профили и фильтры родительского контроля (данные)
  - Что: Profile (аватар, хэш PIN на Argon2, детский, лимит рейтинга, белый список библиотек и папок, политика «нет рейтинга — скрыто», скрытие арта); все запросы библиотеки учитывают профиль.
  - deps: LIB-001 · size: M · parallel: yes · веха: M1 · ref: 01 §3 п.2, п.6
  - done when: детский профиль не видит ни одного элемента вне белого списка ни через один API (поиск, «Продолжить», файлы).
- [x] **LIB-013** Кэш изображений
  - Что: дисковый LRU с лимитом, декодирование и ресайз вне UI-потока, AVIF и WebP, размеры под плотности; на tvOS — в Caches с переживанием очистки.
  - deps: CORE-006 · size: S · parallel: yes · веха: M1 · ref: 04 §1.4 п.4
  - done when: лимит соблюдается; при прокрутке сетки 10 000 постеров нет пропусков кадров из-за декодирования.
- [x] **LIB-014** Экспорт и импорт знаний: NFO и ID в имени [P1]
  - Что: по команде пользователя записать `.nfo` (формат Kodi/Jellyfin) или переименовать с `{tmdb-…}`; импорт NFO при скане.
  - deps: LIB-007, META-017 · size: M · parallel: yes · веха: M2 · ref: 03 §4.6
  - done when: экспортированный NFO читается Jellyfin в Docker-тесте. Сделано (ADR-0122): раздел «Сохранить в файлах» на странице «Исправить распознавание» — «Записать NFO» (`movie.nfo` / `<видео>.nfo` / `tvshow.nfo`, замена только после вопроса, старый файл в корзину источника) и «Добавить ID в имя папки» (`[tmdbid-…]`) через запись NET-023; при скане ID из имён `[tmdbid-…]` / `{tmdb-…}` решают работу как NFO. Тест `pa-catalog/tests/nfo_jellyfin/run.sh`: Jellyfin 10.10.7 без интернета видит названия, описания и ID из экспорта.
- [x] **LIB-015** Импорт медиатеки pa_library v0 (релиз 0.1)
  - Что: перенос базы Dart-пакета `pa_library` v0 в схему v1 по таблице соответствия из `docs/dev/db.md` §«Переход с pa_library v0»: источники, файлы, произведения, эпизоды, матчи, прогресс по `media_key`; старый файл только на чтение, после успеха — `*.v0.bak`.
  - deps: LIB-001, LIB-004, LIB-011 · size: M · parallel: yes · веха: M1 · ref: ADR-0013
  - done when: тест на фикстуре v0: все элементы и прогресс распознанных видны в v1, повторный запуск ничего не дублирует.

- [x] **LIB-016** Убрать уязвимый SQLite: refinery → rusqlite_migration
  - Что: refinery 0.10 держит rusqlite ≤0.40 → libsqlite3-sys 0.38 с уязвимым встроенным SQLite (RUSTSEC-2026-0459, CVE-2026-119375; фикс в libsqlite3-sys ≥0.39). Заменить refinery на rusqlite_migration (или свой раннер по `PRAGMA user_version`) и поднять rusqlite до ≥0.42 во всём workspace.
  - deps: LIB-001 · size: S · parallel: yes · веха: M1 · ref: docs/dev/db.md
  - done when: `cargo deny check advisories` зелёный; тесты pa-library и pa-runtime проходят; миграции v1 применяются на новой и существующей БД.
- [x] **LIB-017** Образы дисков в скане медиатеки
  - Что: скан записывает `.iso` и разделы VIDEO_TS/BDMV (`.vob`, `.m2ts`) в `files`, чтобы группы LIB-007 доходили до распознавания и приложения как один элемент; выбор основного потока для воспроизведения диска.
  - deps: LIB-007 · size: S · parallel: yes · веха: M2 · ref: ADR-0032, META-013
  - done when: папка BDMV и файл ISO появляются в приложении одним фильмом с метаданными; тест в `pa-catalog`.
- [x] **LIB-018** Скан и воспроизведение сетевых источников через `pa-vfs`
  - Что: скан `pa-catalog` читает SMB и WebDAV через бэкенды `pa-vfs` из `pa-sources` (`SourceManager::connect`), без монтирования gio; приложение перестаёт хранить пароль SMB во flutter_secure_storage (только pa-secrets); воспроизведение сетевых файлов через `pa-player-io` (ByteSource) или loopback-прокси NET-007; переключатель автоскана на экране «Источники» (LIB-005).
  - deps: NET-011, LIB-005, UI-005 · size: L · parallel: no · веха: M1 · ref: ADR-0033, UI-005 PR «Решения владельца»
  - done when: SMB- и WebDAV-источник сканируются и воспроизводятся на Linux и Android без gio; пароль хранится в одном месте; тесты против Samba/WebDAV в docker на сервере сборки.
- [x] **LIB-019** Сетевые источники в собранном приложении: libsmb2 в сборках и проверка на устройствах
  - Что: остаток LIB-018 вне ядра — положить LGPL libsmb2 (ADR-0033, `tools/libsmb2`) рядом с приложением в AppImage/tar.gz и в `jniLibs` APK, как libmpv; проверить в собранном приложении скан и воспроизведение SMB и WebDAV через loopback-прокси (ADR-0038) на Linux и в Android-эмуляторе; локальные постеры и обложки сетевых источников (сейчас приложение ищет их через `dart:io` и для сетевых не показывает) — из `pa_library::groups` (LIB-007) через прокси.
  - deps: LIB-018 · size: M · parallel: yes · веха: M1 · ref: ADR-0033, LIB-018 PR «Не проверено»
  - done when: в релизной сборке Linux и APK (эмулятор) SMB- и WebDAV-источник из docker-стенда сканируется и фильм играет с перемоткой; локальный постер с шары виден в медиатеке.
- [x] **LIB-020** Диски и составные фильмы в приложении: причина «не играет» и склейка частей
  - Что: остаток LIB-017 вне скана — отдать `Item::unplayable` / `Version::unplayable()` через `pa-frb` и показать в приложении причину вместо плеера (образ `.iso`); играть набор VOB DVD и части `cd1`/`cd2` целиком одним URI (EDL mpv `edl://` поверх локальных путей и URL прокси), сейчас играет только первая часть; по желанию — основной поток Blu-ray по самому длинному плейлисту `.mpls`.
  - deps: LIB-017 · size: M · parallel: yes · веха: M2 · ref: ADR-0043, ADR-0038
  - done when: образ ISO в приложении показывает понятное сообщение и не открывает плеер; DVD из двух VOB и фильм из двух частей играют подряд с общей шкалой и перемоткой на Linux и Android (эмулятор).
- [x] **LIB-021** Blu-ray по плейлисту `.mpls` и субтитры частей
  - Что: основной поток Blu-ray по самому длинному плейлисту `.mpls` (парсер MPLS, склейка клипов через EDL, ADR-0045) с миграцией выбора основного потока без потери матчей и прогресса (ADR-0043); субтитры поздних частей (`Movie.cd2.srt`) со сдвигом по длительности частей в общей шкале EDL.
  - deps: LIB-020 · size: M · parallel: yes · веха: M2 · ref: ADR-0043, ADR-0045
  - done when: синтетический BDMV с несколькими `.mpls` выбирает самый длинный; субтитры `cd2` показываются в нужный момент общей шкалы (тест с libmpv на сервере сборки).
- [x] **LIB-022** Пользовательские категории, теги и оценки элементов
  - Что: в ядре (`pa-library`, `pa-catalog`, FRB) — свои категории (создать, переименовать, удалить, вложить элемент в несколько), теги (несколько на видео, автодополнение), оценка 1–5 звёзд; фильтр и сортировка по категории, тегу и оценке; общие для всех медиатек (их использует и UI-025); синхронизация через SYNC как остальные пользовательские данные.
  - deps: LIB-011, LIB-012 · size: M · parallel: yes · веха: M3 · ref: запрос владельца 2026-11-15
  - done when: тесты ядра: категории/теги/оценки сохраняются, фильтр и сортировка по каждому из трёх полей работают, скрытое профилем не утекает.
- [x] **LIB-023** Быстрое распознавание большой сетевой медиатеки без зависаний
  - Что: отчёт владельца (macOS, alpha.7/8): ~200 фильмов, аниме и сериалов на SMB (Samba), файлы 5–60 ГБ (BDRemux, 2160p); первая половина распознаётся 5–10 минут, потом прогресс стоит. Воспроизвести на стенде Samba из ~200 групп с разреженными файлами реального размера, замерить каждую фазу (список, отпечатки, проба, распознавание, метаданные TMDB/AniList/Shikimori с задержками и 429, постеры), найти причину остановки и исправить: проба и отпечатки читают только заголовки (без read-ahead по SMB), ограниченный параллелизм по фазам, у каждого провайдера свой лимит и одинаковые запросы не уходят дважды, Retry-After соблюдается, ed2k никогда не блокирует распознавание (ADR); прогресс показывает фазу, счётчики и ожидание лимита провайдера.
  - deps: LIB-004, LIB-018, META-030 · size: L · parallel: yes · веха: M2 · ref: отчёт владельца 2026-11-15, ADR-0076
  - done when: автоматический замер на стенде Samba из 200 групп проходит все фазы без остановки (время до/после в PR), регрессионный тест на причину остановки, оценка распознавания не хуже; прогресс в приложении показывает фазу и ожидание лимита.
- [x] **LIB-024** Автоматическое распознавание без кнопки «Сканировать»
  - Что: отчёт владельца (macOS, alpha.11, SMB ~1000 файлов): прогон распознавания прервался (приложение упало при запуске видео), часть аниме не распознана, после перезапуска не продолжилось. Найти все пути потери работы (работы без `work_metadata`, `anime_pending`, отложенная проба, убитый скан, прогон без изменений в скане, залипший флаг) и доделывать их сами при каждом запуске и периодически; сетевые источники — проверка при запуске, возврате в приложение, появлении сети и по таймеру (только инкрементальный список, правила LIB-023); локальные папки — watcher; в настройках «Медиатека» — время последней автоматической проверки и сколько ждёт распознавания; логи старта и конца прогона метаданных.
  - deps: LIB-005, LIB-023 · size: M · parallel: yes · веха: M2 · ref: отчёт владельца 2026-11-17, ADR-0097
  - done when: тест ядра — прогон, убитый посреди работы, доделывается следующим; убитый скан доделывается watcher-ом без стартового скана; `check_now` приносит новый файл сетевого источника; тест приложения — после перезапуска без ручного скана медиатека доделана; статус в настройках.

- [x] **LIB-025** Тип содержимого определяется сам: фильмы, сериалы, музыка, аудиокниги, свои видео
  - Что: решение владельца 2026-11-17 — пользователь тип не выбирает нигде, ни при добавлении источника, ни для папки. Тип определяется для каждого файла и папки: видео → фильмы/сериалы/аниме (как сейчас); аудио → музыка или аудиокнига по признакам (m4b/m4a с главами, жанр Audiobook/Speech в тегах, длинные дорожки на папку, слова «аудиокнига», «читает», «audiobook», «narrated by» в пути и тегах, нумерация «Глава/Часть/Chapter»); видео с камер и телефонов (имена `IMG_`/`VID_`/`DSC`/`GOPR`/`PXL_`, дата съёмки и модель камеры в тегах контейнера, нет совпадений в базах) → «Мои видео» без запросов к TMDB. Один источник может содержать всё сразу. Ошибку исправляют одним действием «Это не то» у папки (тип запоминается для папки), без форм. Пока нет вкладки аудиокниг (MUS-018), они показываются разделом «Аудиокниги» внутри «Музыки». Поле типа источника из мастеров и форм убрать (UI-034); старые значения в базе остаются подсказкой, но не ограничением.
  - deps: LIB-024 · size: M · parallel: yes · веха: M3 · ref: ADR-0099, ADR-0098
  - done when: корпус из ≥ 300 анонимизированных путей и тегов (фильмы, сериалы, аниме, альбомы, аудиокниги, ролики с телефонов, смешанные папки) классифицируется ≥ 95 % без участия пользователя, тихих ошибок «фильм ↔ личное видео» < 1 %; тест «Это не то» на папке; в мастерах источников нет выбора типа.
- [ ] **LIB-026** Копирование дисков: вопрос открыт (blocked: LEGAL-011)
  - Решение владельца 2026-11-19 (позже в тот же день): видео-диски пока **не копируем** — Kinolune играет их прямо с привода (PLAY-020); копирование дисков — открытый вопрос до заключения LEGAL-011. Работа с файлами (LIB-027) — как было.
  - Что: запрос владельца 2026-11-19, ADR-0139. Ядро: привод (USB/SATA) обнаруживается сам (Linux — udev/`/dev/sr*`, Windows — WM_DEVICECHANGE, macOS — DiskArbitration); тип диска — аудио-CD, DVD-Video, Blu-ray, диск с файлами, ISO; **признаки защиты** (AACS/BD+, CSS) только читаются — защищённый диск не копируется, понятное сообщение (никаких libaacs-ключей, libbdplus, libdvdcss, MakeMKV). Копирование задачей `pa-jobs`: файлы — как есть; незащищённые DVD/BD — remux в MKV со всеми дорожками и субтитрами (LGPL FFmpeg + libbluray без ключей), иначе папка `VIDEO_TS`/`BDMV`; место — по правилам папок (ADR-0112), отметка происхождения «Скопировано с диска · дата» в медиатеке; распознавание по названию тома и длительностям.
  - deps: LIB-021, CORE-011, NET-023 · size: L · parallel: yes · веха: M14 · ref: запрос владельца 2026-11-19, ADR-0139
  - done when: тесты на образах: незащищённый DVD и BD (сгенерированные) копируются в MKV со всеми дорожками, диск с MP4/MKV — файлами; образ с признаками AACS/CSS не копируется и даёт сообщение «защищён»; прогресс по событиям ядра; отметка «с диска» видна в карточке.
- [x] **LIB-027** Закинуть файл прямо через приложение
  - Что: запрос владельца 2026-11-19, ADR-0139. Перетащить на десктопе, «Поделиться» на Android/iOS, выбор файла или папки (MKV, MP4, папка Blu-ray/DVD, ISO): приложение загружает на сервер/NAS через запись в источники (NET-023, докачка) в нужную папку по типу содержимого и правилам папок, затем распознаёт; без вопросов о происхождении; прогресс на «Загрузках» (UI-018); с ТВ — с телефона по UI-027.
  - deps: NET-023, UI-018 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19, ADR-0139
  - done when: widget- и интеграционные тесты: файл с телефона и папка BDMV с компьютера попадают в нужные папки источника и распознаются; обрыв сети — докачка; скриншоты телефон и компьютер. Сделано (ADR-0150): на компьютере файлы и папки перетаскиваются на окно (`desktop_drop`, подсказка «Отпустите, чтобы добавить в медиатеку»), на Android — «Поделиться» одним или несколькими файлами (MKV, MP4, музыка, ISO), везде — «Добавить в медиатеку» → «Файлы…» / «Папку…» на экране «Загрузки»; каждый объект сортируется сам: фильм, серия (в папку сериала по имени до `S01E02`), музыка, папка Blu-ray/DVD (BDMV, VIDEO_TS) или ISO — к фильмам; фото и видео с камеры — в «Личное» (UI-035); папка вида — та, что уже есть у источника («Фильмы», «Movies», «Кино», «Сериалы», «TV Shows», «Музыка» …), иначе новая «Movies» / «TV Shows» / «Music»; источник для записи — единственный, иначе спрашивается один раз и запоминается; загрузка — очередью NET-023/UI-035 с докачкой из `.part`, после каждого файла обновляются и распознаются только затронутые папки; занятое имя — «Оставить оба» (`name (2)`); обрыв сети — сама продолжает (10 с, 30 с, 2, 5, 10 мин), нет места — остальные файлы источника ждут «Повторить»; прогресс — раздел «В медиатеку» на «Загрузках». Тесты — `app/test/library_upload_test.dart`; с ТВ (UI-027) и iOS Share Extension — не делалось.
- [x] **LIB-028** Закинуть файл — и он сразу виден на всех устройствах: серая карточка с живым прогрессом
  - Что: запрос владельца 2026-11-26, развитие LIB-027 (сейчас прогресс виден только на «Загрузках» того устройства, которое загружает, а в медиатеке файл появляется после окончания и распознавания). Нужно: (1) **распознавание до копирования** — как только файл брошен (drag-and-drop на компьютере, «Поделиться» на телефоне, выбор файла), ядро распознаёт его по имени, размеру и быстрому пробу заголовка (без ожидания загрузки) и показывает маленькую карточку «Это „Дюна: Часть вторая“ (2024)?» с постером: ничего не нажимать — принято само (не нарушать принцип автоматического распознавания, BUG-009: подтверждение необязательное, без модального вопроса), «Не то» — поиск и выбор вручную; (2) **сразу в медиатеке** — элемент появляется в библиотеке (на своём месте: фильм, серия в сезоне сериала, альбом) как серая полупрозрачная карточка с полосой прогресса, «Копируется с <имя устройства> · 42 % · 1,2 ГБ из 2,9 ГБ · 85 МБ/с · ещё 20 с», открыть или воспроизвести нельзя («Станет доступно после копирования»), отменить может устройство-источник и администратор; после проверки и переименования `.part` карточка становится обычной без перезагрузки экрана; (3) **на всех устройствах сразу** — то же состояние видят все устройства семьи (SYNC-015) и сервер: телефон, компьютер, ТВ, веб; при обрыве — «Пауза: <устройство> не в сети», докачка продолжит, при отмене карточка исчезает у всех.
  - Как (нагрузка минимальная): прогресс — эфемерные сообщения, а не записи синхронизации (как сессия воспроизведения SYNC-003, без outbox, журнала и HLC-записей в базу): в LAN по P2P-транспорту/хабу (SYNC-006, SYNC-008) до **10 обновлений в секунду** на загрузку, только когда есть подписчики (открыт экран, где карточка видна), иначе 1/с; сообщение — несколько десятков байт (id загрузки, байты, скорость, состояние), слияние нескольких загрузок в один пакет, отправка только при изменении ≥ 0,5 % или раз в 100 мс, скорость и ETA — скользящее среднее на отправителе; на приёмнике — перерисовка только карточки (без перестройки списка), анимация полосы между обновлениями на стороне UI. В базу пишутся только события «начато», «распознано», «готово», «отменено» (обычной синхронизацией). Позже через облако Kinolune вне дома (SUB-011, ECO-009) — тот же поток со сквозным шифрованием, 1 обновление в секунду.
  - deps: LIB-027, SYNC-006, SYNC-008, SYNC-015 · size: L · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-26, ADR-0150, ADR-0137
  - done when: интеграционный тест на трёх процессах в LAN (источник, сервер, второе устройство): серая карточка появляется на втором устройстве < 1 с после броска, прогресс приходит с частотой 8–10 Гц при подписке и ≤ 1 Гц без неё, после завершения карточка становится доступной < 1 с, отмена и обрыв сети отображаются у всех; распознавание до копирования на корпусе имён ≥ точности LIB-027; замер нагрузки: 4 параллельные загрузки — CPU приложения на приёмнике < 2 % и трафик прогресса < 5 КБ/с; widget-тесты карточки (серая, прогресс, «Не то», недоступна для открытия) на телефоне, компьютере и ТВ (ru/en/uk); живая проверка: файл 2–5 ГБ перетаскивается на компьютере, а на втором компьютере и телефоне видна серая карточка с движущимся прогрессом, снимки в PR. Сделано (ADR-0174): эфемерное сообщение `up` в `pa_sync::upload` (пакет тиков ~60 байт на загрузку, подписка `watch`, отмена `cancel`), темп 10 Гц при подписке и 1 Гц без неё, порог 0,5 %, скорость — скользящее среднее отправителя; хаб сервера пересылает `up`, не сохраняя; в базу — только op `upload.event` (начато, распознано, готово, отменено) и таблица `live_uploads`; распознавание до копирования — планировщик сканера на пути назначения (корпус 25 имён — 25/25 как после сканирования), «Это „…“?» исчезает само через 8 с, «Не то» — поиск и выбор; серая карточка в начале «Фильмов»/«Сериалов» на всех устройствах, «Копируется с … · % · ГБ · МБ/с · ещё …», не открывается, «Пауза: … не в сети», отмена источником или не детским профилем. Тест на трёх процессах (`pa-catalog/tests/live_upload.rs`): карточка < 1 с, 9,9 Гц / 1,0 Гц, готово < 1 с, отмена и обрыв у всех; 4 загрузки при подписке — 0,5 % CPU ядра и 3,6 КБ/с у приёмника. Живая проверка: два приложения под sway (Wayland), SMB-NAS, файл 3 ГБ — карточка на втором приложении через 40 мс, 9,9 Гц, готово через 0,1–0,2 с; снимки и видео — `docs/screenshots/progress/lib-028/`. Не сделано: карточка в сетке музыки и внутри сезона, живая проверка на телефоне, реальное перетаскивание из файлового менеджера (бросок вызывался тем же кодом зоны).

### 3.6. META — распознавание и метаданные

- [x] **META-001** Таксономия, гайд по разметке, формат корпуса
  - Что: отдельный репо `project_alpha-recognition-eval` (данные со смешанными лицензиями в продукт не попадают); категории A1–A17; JSONL-формат (дерево путей, длительность, языки, oshash; разметка: kind, ID, S/E в двух схемах, тип эпизода, extra_type, part, edition); GUIDE.md.
  - deps: — · size: S · parallel: yes · веха: M0 · ref: 03 §1.2, §6.1
  - done when: схема JSONL с валидатором; 50 примеров по всем категориям размечены.
- [x] **META-002** Корпус v0: 2 000 групп
  - Что: публичные RSS-заголовки аниме-релизов, тест-кейсы guessit, anitomy и Sonarr (только как eval-данные), русские релизы, синтетика для A11–A13; сплиты train, dev и закрытый test; git-lfs или DVC.
  - deps: META-001 · size: L · parallel: yes · веха: M2 · ref: 03 §6.1
  - done when: ≥ 2 000 групп, минимум 50 на категорию; валидатор зелёный.
- [x] **META-003** Eval-раннер `pa-eval`
  - Что: прогон пайплайна в режиме record/replay ответов провайдеров (офлайн, детерминированно); метрики: Precision@auto, Coverage, Recall, точность эпизода по схемам, тихие ошибки, ECE, нагрузка на пользователя, производительность; разрез по категориям; отчёт в Markdown и JSON.
  - deps: META-001, REPO-001 · size: M · parallel: yes · веха: M2 · ref: 03 §6.2
  - done when: отчёт по корпусу v0 воспроизводится побайтно при повторном запуске.
- [ ] **META-004** Бейзлайны
  - Что: guessit + наивный поиск TMDB, hunch + TMDB, Jellyfin в Docker (только TMDB, затем с AniDB-плагином) на дереве mkv-заглушек (ffmpeg генерирует нужные длительность и языки).
  - deps: META-002, META-003 · size: M · parallel: yes · веха: M2 · ref: 03 §6.3
  - done when: отчёт «где все проваливаются» по категориям лежит в eval-репо.
- [x] **META-005** Парсер имён: токенизатор и N-best гипотезы
  - Что: форк или вендоринг hunch (MIT) в `pa-recognition/parse`; токенизатор (скобки `[] () {} 【】`, разделители) → классификаторы токенов → `ParsedName` с весами; без кода под LGPL и GPL.
  - deps: REPO-001 · size: L · parallel: yes · веха: M1 · ref: 03 §2.2, §4.2 [3]
  - done when: ≥ 85 % на тест-кейсах guessit (как eval); защита от ReDoS — только линейные регулярки.
- [x] **META-006** Правила для аниме и русских релизов
  - Что: правила в духе anitomy, написанные заново (группа релиза, CRC32, `v2`, батчи, абсолютные номера, `.5`, NCOP/NCED); словари русских студий озвучки и трекеров; двойные названия «Рус / Orig (год)»; «Сезон N, серии 1–8 из 10».
  - deps: META-005 · size: M · parallel: yes · веха: M2 · ref: 03 §1.2 (A1, A4, A6, A7), §3.3
  - done when: поля категорий A1, A4, A6 и A7 корпуса разбираются с точностью ≥ 95 %.
- [x] **META-007** Нормализация и локальный индекс названий
  - Что: NFKC, casefold, варианты ромадзи (`ou`/`ō`/`o`), транслит кириллицы в обе стороны (ГОСТ и бытовой), удаление артиклей; индекс n-gram + BM25 + fuzzy (tantivy или свой) по названиям AniDB titles dump, anime-offline-database, Shikimori и горячему кэшу TMDB.
  - deps: META-005 · size: L · parallel: yes · веха: M2 · ref: 03 §4.2 [4]
  - done when: на корпусе ≥ 90 % верных кандидатов попадают в топ-10 без внешних запросов.
- [x] **META-008** Встроенные маппинги аниме
  - Что: по `docs/legal/anime-mappings.md` — в бандле только производная база из anime-offline-database (ODbL, с атрибуцией, сама под ODbL, воспроизводимая сборка `tools/anime-mappings/build.sh`); Anime-Lists XML и Fribb `anime-list-full.json` (без лицензии) не встраиваются и не зеркалятся — приложение скачивает их с upstream прямо на устройство (зашитые URL, ETag, не чаще раза в сутки, проверка целостности и SHA-256, локальный кэш, атомарная замена); слияние слоёв только в памяти устройства; резервный форк — только для anime-offline-database.
  - deps: REPO-001, LEGAL-003 · size: M · parallel: yes · веха: M2 · ref: S §3, 03 §3.2, §9 п.3
  - done when: офлайн-тест маппинга AniDB ↔ TVDB ↔ TMDB на рукописных фикстурах (без копий Anime-Lists/Fribb); обновление применяется атомарно; в репозитории и бандле нет данных без лицензии.
- [x] **META-009** Трейт Provider и клиент TMDB
  - Что: сетевой слой вне sans-IO ядра; TMDB: поиск, детали, переводы ru-RU, альтернативные названия, episode groups, external ids, изображения, коллекции; rate limit, ProviderCache с TTL; ключ проекта по умолчанию (по DEC-008) и поле «свой ключ».
  - deps: CORE-006 · size: M · parallel: yes · веха: M1 · ref: 03 §3.1, §4.7, S §3
  - done when: тесты на записанных ответах; 429 от TMDB обрабатывается backoff-ом; атрибуция TMDB выводится в UI-016.
- [x] **META-010** Клиенты AniList и Shikimori
  - Что: AniList GraphQL (адаптивный лимит 30–90 запросов в минуту, связи сезонов); Shikimori (User-Agent с именем приложения, 5 запросов в секунду и 90 в минуту, русские названия и описания по MAL ID).
  - deps: META-009 · size: M · parallel: yes · веха: M2 · ref: 03 §3.2
  - done when: тесты на записанных ответах; лимиты соблюдаются под нагрузочным тестом.
- [x] **META-011** AniDB: HTTP и UDP с аккаунтом пользователя
  - Что: HTTP API (метаданные, жёсткое кэширование, дамп названий не чаще раза в сутки); UDP API (`FILE` по ed2k + size, очередь с лимитом 1 пакет в 4 с, обработка бана); только на сервере или десктопе и только по opt-in.
  - deps: META-009, LIB-004 · size: M · parallel: yes · веха: M2 · ref: 03 §3.2, §4.3
  - done when: тест на эмуляторе UDP-сервера; при конфликте хэша и текстового матча побеждает хэш, пользователь получает уведомление.
  - Сделано 2026-12-02 (ADR-0204): `pa_metadata::anidb` — UDP-клиент (`AUTH`, `FILE` по ed2k + размер, очередь 1 пакет в 4 с, бан и паузы с сохранением в базе, повторный вход), HTTP-клиент (аниме с кэшем на неделю, одно аниме не чаще раза в сутки, пауза на сутки при бане), дамп названий не чаще раза в сутки; эмулятор UDP-сервера (фича `anidb-emulator`) и тесты против него; `pa_catalog::anidb` — стадия прогона метаданных на десктопе: хэш подтверждает совпадение или побеждает имя, уведомление «AniDB по хэшу исправил N файлов» на главной; аккаунт AniDB в настройках десктопа (защищённое хранилище). Имя клиента `kinolune`/1 — заглушка до регистрации владельцем. Серверная часть — SRV-024.
- [x] **META-012** Дополнительные провайдеры [P1]
  - Что: TVDB v4 (только ключ пользователя), TVmaze (daily-шоу, CC BY-SA), Fanart.tv (clearlogo и clearart, ключ проекта плюс личный ключ), OpenSubtitles moviehash → ID.
  - deps: META-009 · size: M · parallel: yes · веха: M2 · ref: 03 §3.1
  - done when: тесты на записанных ответах; daily-шоу (A11) матчатся по дате.
- [x] **META-013** Базовый матчер для M1: название + год → TMDB
  - Что: простой путь для M1: лучшая гипотеза парсера → поиск TMDB → выбор по названию, году и типу; результат пишется в Match с `decided_by=scorer_v0`. Сам матчер и запись в медиатеку выделены в META-027 (сделано); здесь остаются учёт групп LIB-007 и замер на корпусе: адаптер `pa-eval run --recognizer tmdb` на записанных ответах TMDB (локально, не в git — условия TMDB).
  - deps: META-005, META-009, LIB-007 · size: S · parallel: yes · веха: M1 · ref: 03 §4.4
  - done when: на западном подмножестве корпуса точность ≥ 85 % (бейзлайн для сравнения).
- [x] **META-014** Скорер v0 и совместный вывод по группе
  - Что: признаки пары (группа, кандидат): похожесть названия, год ±1, тип, согласованность числа и диапазона эпизодов, медиана длительности, язык аудио, хэш-попадания, правила пользователя; ручные веса; решение для группы целиком с ограничениями (эпизоды уникальны, подряд, без дыр).
  - deps: META-007, META-013, LIB-006 · size: L · parallel: no · веха: M2 · ref: 03 §4.2 [5]
  - done when: на A2, A3 и A8 корпуса ошибок минимум на 30 % меньше, чем у META-013.
- [x] **META-015** Модуль нумерации эпизодов
  - Что: каноническое пространство (AniDB для аниме, TMDB для остального); проекции в TVDB aired/DVD/absolute, TMDB episode groups и TheXEM; `.5`, рекапы и NCOP/NCED уходят по типам AniDB; порядок отображения выбирается на уровне серии.
  - deps: META-008, META-014 · size: L · parallel: yes · веха: M2 · ref: 03 §4.2 [6], §4.3
  - done when: точность эпизода на A1–A4 и A16 ≥ 97 % в обеих схемах.
- [x] **META-016** Пороги, состояния матча, объяснения, API инбокса
  - Что: `p ≥ 0.92` — авто; `0.70–0.92` — авто с пометкой «проверьте»; ниже — LLM, если включён, иначе ручная очередь; `explanation_json` с топ-сигналами; MatchCandidate для UI.
  - deps: META-014 · size: M · parallel: yes · веха: M2 · ref: 03 §4.2 [7], §4.6
  - done when: пороги подобраны на dev-сплите под тихие ошибки ≤ 1 %; API инбокса покрыт тестами.
- [x] **META-017** FolderRule и шаблоны релизов из исправлений
  - Что: исправление пользователя распространяется на группу, создаёт правило папки (offset, схема, тип) и шаблон релиза; правила синхронизируются (SYNC-001).
  - deps: META-016 · size: M · parallel: yes · веха: M2 · ref: 03 §4.6
  - done when: новый файл в `Anime/Frieren/` после исправления получает ту же серию и маппинг без запросов к сети.
- [ ] **META-018** Обученный и откалиброванный скорер
  - Что: логистическая регрессия или GBM на признаках корпуса, изотоническая калибровка, веса встроены в крейт, `model_version`, пересчёт матчей при обновлении модели.
  - deps: META-003, META-014, META-019 · size: L · parallel: yes · веха: M2 · ref: 03 §4.2 [5]
  - done when: ECE ≤ 0.03 на test-сплите; тихие ошибки ≤ 1 % при Coverage ≥ 90 %.
- [ ] **META-019** Корпус v1: 10 000 групп и инструмент разметки
  - Что: ≥ 150 групп на категорию; двойная разметка 10 % с расчётом Cohen's κ; простой веб-разметчик (ядро в WASM или локальный сервер); дамп библиотек волонтёров (`pa-corpus-dump`: find + ffprobe + oshash, маскирование имён пользователей и домашних путей).
  - deps: META-002 · size: L · parallel: yes · веха: M2 · ref: 03 §6.1
  - done when: κ ≥ 0.8; test-сплит закрыт и не используется для подбора параметров.
- [ ] **META-020** LLM-fallback по opt-in
  - Что: только локальная модель (OpenAI-совместимый endpoint пользователя: llama.cpp, Ollama) или API-ключ пользователя; обезличенные токены (имена файлов и 1–2 папки), ранжирование ≤ 10 наших кандидатов, ответ — признак для скорера, а не итоговое решение.
  - deps: META-016 · size: M · parallel: yes · веха: M2 · ref: S §3, 03 §4.5
  - done when: по умолчанию выключено; тест: полный путь не уходит в запрос; на группах с `p < 0.70` Coverage растёт без роста тихих ошибок.
  - Примечание (ADR-0136): писать через шов `AiProvider` (SUB-007); бесплатно — выключено, ключ пользователя или локальная модель.
- [x] **META-021** Музыкальные метаданные
  - Что: теги (lofty: ID3v2, Vorbis, MP4, APE), MusicBrainz (1 запрос в секунду, User-Agent), Cover Art Archive, сопоставление релизов; AcoustID — только по opt-in с ключом пользователя или некоммерческим ключом проекта (по LEGAL-002).
  - deps: META-009, LEGAL-002 · size: M · parallel: yes · веха: M6 · ref: 03 §3.4
  - done when: тестовая коллекция из 200 альбомов матчится по MBID на ≥ 95 %.
- [ ] **META-022** Открытый датасет «хэш → ID» в git [P2]
  - Что: формат и экспорт подтверждённых пользователем матчей (oshash/ed2k → ID и маппинг) в виде PR в публичный датасет, только по opt-in; k-анонимность; импорт датасета в индекс; без серверов.
  - deps: META-017 · size: M · parallel: yes · веха: M10 · ref: S §10, 03 §4.8
  - done when: экспорт не содержит путей и имён файлов (тест); импорт ускоряет матч известных релизов.
- [x] **META-023** Парсер: замер на тест-кейсах guessit и anitomy в eval-репо и доводка до ≥ 85 %
  - Что: выделено из META-005 (первый срез парсера — крейт `pa-recognition::parse`). Конвертер тест-кейсов guessit (LGPL) и anitomy (MPL) в `parse`-блоки корпуса — только в eval-репо, в продукт не попадают; отчёт по полям (title, year, season, episodes, absolute, release_group, resolution, source); доводка правил без копирования кода. После закрытия отметить и META-005.
  - deps: META-002, META-005 · size: M · parallel: yes · веха: M2 · ref: 03 §2.2, §6.1
  - done when: ≥ 85 % кейсов guessit по сравниваемым полям, отчёт лежит в eval-репо; регрессионный порог добавлен в CI eval-репо. Сделано: `pa-eval external` (конвертер ожиданий guessit/anitomy в поля `parse`-блока и метрика), кейсы скачиваются по закреплённым коммитам с SHA-256 и в репозиторий не попадают (ADR-0182: роль eval-репо — `tools/recognition-eval/`); парсер 0.4.0: кейсы guessit целиком 49,2 % → 85,4 % (поля 78,1 % → 94,6 %), anitomy 49,0 % → 55,4 %; отчёт `tools/recognition-eval/external/report.md`, порог 85 % — workflow `parser-external.yml`; бейзлайн `parser` корпуса v0 только вырос (title 98,13 → 98,22 %, number 99,22 → 99,79 %), новых тихих ошибок у `scorer`/`tmdb` нет.
- [x] **META-024** Адаптер парсера для `pa-eval`: метрики разбора имён
  - Что: `Recognizer`-адаптер и/или отдельная метрика «Парсинг» (03 §6.2) в `pa-eval` поверх `pa_recognition::parse`: точность по полям `parse`-блоков корпуса для top-1 и N-best, разрез по категориям, отчёт в Markdown и JSON.
  - deps: META-003, META-005 · size: S · parallel: yes · веха: M2 · ref: 03 §6.2
  - done when: отчёт `pa-eval` содержит раздел «Парсинг»; на `examples.jsonl` воспроизводит числа теста `corpus_examples` крейта `pa-recognition`.
- [ ] **META-025** Сверка draft-записей корпуса v0
  - Что: перевести `draft`-записи корпуса v0 (`tools/recognition-eval/corpus`) в `verified`: позиции `tmdb` сериалов (сейчас из эфирного порядка TVmaze) и `tmdb`/`tvdb_absolute` аниме (правила `titles.yaml`) сверить с API TMDB/TVDB через клиент META-009; добавить вторую схему OVA/спешлам, где она есть; расхождения — в `titles.yaml` и `notes`; затем пересчитать бейзлайны.
  - deps: META-002, META-009 · size: M · parallel: yes · веха: M2 · ref: 03 §6.1
  - done when: все записи A1–A4, A9 и A16 `verified` (или `disputed` с `notes`); `corpus-validate --strict` без ошибок.
- [x] **META-026** Скорер кандидатов v0 по локальному индексу: работа, запись франшизы и эпизод
  - Что: выделено из META-014 (та ждёт META-013 и LIB-006): sans-IO модуль `pa_recognition::score` — для каждого файла группы топ-10 `TitleIndex` по N-best гипотезам парсера → интерпретации кандидата (тип и год; для аниме — франшиза из записей с общим базовым ключом названия: номер внутри записи, абсолютный номер через франшизу, явный сезон → n-я запись, перелив номера в следующие записи) → ручные веса, уверенность из лучшего балла и отрыва от другой работы; файлы без своего названия берут решение папки. Адаптер `pa-eval run --recognizer scorer` (офлайн, без провайдеров). Признаки длительности, языка и хэша, запись в Match и совместные ограничения по группе остаются в META-014.
  - deps: META-003, META-007, META-008 · size: M · parallel: yes · веха: M2 · ref: 03 §4.2 [5]
  - done when: на train + dev тихие ошибки ≤ 1 % при пороге авто 0.9, Coverage выше `naive`; test прогнан один раз, отчёт в `baselines/v0/`.
- [x] **META-027** Метаданные провайдеров в медиатеке на Rust-ядре
  - Что: выделено из META-013 (та ждёт LIB-007), чтобы приложение на Rust-ядре (UI-024) не теряло постеры и описания: `Catalog::fetch_metadata` в `pa-catalog` — работы без свежих метаданных → TMDB (по известному id или поиск по названиям и году, ранжирование `TitleIndex`) → детали, переводы (ru/en), сезоны; аниме — AniList (romaji/en/native, MAL id, обложка) и Shikimori (русское название и описание). Пишет external_ids, titles, overview, год, длительность, статус, artwork (постер, фон, кадры эпизодов), данные эпизодов; матчи парсера → `decided_by=scorer`, `model_version=scorer_v0`, ниже 0.92 — `auto_review`; один TMDB id у двух работ — слияние. Миграция: `artwork`, `work_metadata`, `episodes.overview`. `pa-frb`: `fetch_metadata` / `reset_metadata`, постер и фон у `CoreItem`; `RustLibrary` запускает прогон после скана.
  - deps: META-009, META-010, META-026 · size: M · parallel: yes · веха: M2 · ref: 03 §4.4, §4.7
  - done when: тесты `pa-catalog` на синтетических ответах провайдеров (фильм, сериал из двух папок, аниме без TMDB, исправление по id, отозванный ключ, офлайн) зелёные; `Item` отдаёт постер и описание.
- [ ] **META-028** Замер распознавания на реальных ответах TMDB
  - Что: записать локальную «плёнку» ответов TMDB (`pa-eval run --recognizer tmdb --record-tmdb`) ключом владельца по корпусу v0, прогнать замер META-013 на ней; плёнку не коммитить (условия TMDB), в репозиторий — только метрики.
  - deps: META-013, DEC-008 · size: S · parallel: yes · веха: M2 · ref: tools/recognition-eval/baselines/v0
  - done when: точность на западном подмножестве теста ≥ 85 % на реальных ответах, 0 тихих ошибок при пороге 0.92; отчёт в baselines.
  - Сделано частично: `tools/recognition-eval/corpus/gen/real-tmdb.sh` записывает локальные кассеты TMDB (каталог в `.gitignore`), прогоняет замер META-013 на train + dev и test, пишет отчёты `tmdb-real*.md` в baselines и проверяет цели; сам прогон ключом владельца ещё не сделан — у агентов ключа нет.
- [x] **META-029** Порядок AniDB у реальных аниме: маппинги Anime-Lists в `episode_mappings`
  - Что: прогон метаданных (`Catalog::fetch_metadata`) для аниме с TVDB/TMDB id берёт из `MappingIndex` (`pa-anime-mappings`, список Anime-Lists загружается на устройстве, META-008) номера AniDB серий и пишет строки `episode_mappings` со схемой `anidb` (сезон = запись AniDB франшизы, 0 — спецвыпуски, ADR-0046 «порядок серий»), `source = anime_lists`; обновление списка — фоном, без сети порядок AniDB просто не предлагается.
  - deps: META-008, META-027, UI-010 · size: M · parallel: yes · веха: M2 · ref: 03 §4.2, ADR-0046
  - done when: тест `pa-catalog` на синтетическом списке Anime-Lists: аниме из двух сезонов TMDB получает порядок AniDB из двух записей, `show_episodes(Anidb)` перестраивает серии.
- [x] **META-030** База аниме в приложении с ежедневным обновлением
  - Что: anime-offline-database (ODbL) встраивается в сборку, приложение раз в сутки проверяет новый релиз на GitHub (manami-project), скачивает, проверяет и атомарно заменяет файл; скорер (ADR-0084) и нумерация (META-015) работают на устройстве без сети; атрибуция ODbL в «О программе»; переключатель в настройках и строка в политике конфиденциальности.
  - deps: META-014, META-015 · size: M · parallel: yes · веха: M2 · ref: ADR-0084, решение владельца 2026-11-15
  - done when: тест обновления (подменённый релиз, повреждённый файл не заменяет рабочий); A2/A3 улучшаются в пути приложения.
- [x] **META-031** Распознавание аниме по кадрам через trace.moe
  - Что: запасной путь, когда аниме не распознано по имени, папке и базам (или уверенность ниже порога): в фоне снять 5–10 кадров из разных мест файла (мимо опенинга/эндинга, чёрных и титров; `pa-probe`/libmpv), отправить в API trace.moe (`/search?anilistInfo`, ответ — AniList id, эпизод, время), голосовать по ответам и добавлять кадры, пока одна версия не наберёт ≥ 90 % согласия при similarity ≥ 0.9 (или пока не кончится лимит кадров — тогда «на проверку»). Только по согласию: переключатель в настройках (кадры уходят на сторонний сервис), ничего для «Личных медиа» и закрытых библиотек; учёт квот trace.moe (без ключа — малая квота, свой ключ пользователя — опционально), очередь и пауза при исчерпании; результат — с номером эпизода через META-015.
  - deps: META-014, META-015, META-030 · size: M · parallel: yes · веха: M2 · ref: запрос владельца 2026-11-15, https://soruly.github.io/trace.moe-api/
  - done when: тест на записанных ответах trace.moe: неопознанный файл получает верный тайтл и эпизод при ≥ 90 % согласия, несогласованные ответы уходят на проверку; без согласия пользователя запросов нет.
- [x] **META-032** Распознавание реальных имён: нумерованные папки, мусор сайтов, сиквелы-сезоны, русские названия и постеры
  - Что: по реальной медиатеке владельца (alpha.8): папка файлов `NN Название` без других признаков фильма — один сериал (эпизод NN, название эпизода — остаток имени, сериал — по папке); хвосты сайтов (`— смотреть … онлайн бесплатно на …`, домены `*.org`) вырезаются по общим правилам; `Название 2 s1e05`, `Часть 2`, папка `… season 2` — сезон 2; `_` и `[TV]`/`TV`/`OVA` в именах папок; аниме-папки с русскими названиями (тип `show`) проходят через встроенную базу аниме, AniList и Shikimori; название в языке метаданных (русское, если известно), иначе английское/оригинальное; постер Shikimori — запасной.
  - deps: META-014, META-015, META-030 · size: M · parallel: yes · веха: M2 · ref: отчёт владельца 2026-11-15 (alpha.8, macOS)
  - done when: регрессионный тест на анонимизированной структуре реальной медиатеки (`pa-catalog/tests/real_library.rs`): каждый файл — верный тип, работа, сезон и эпизод, без мусора в названиях; замер `pa-eval` на корпусе v0 не хуже.
- [x] **META-033** Английские и ромадзи-названия при метаданных на русском
  - Что: по отчёту владельца (alpha.10, Windows, русский интерфейс): поиск TMDB идёт на языке интерфейса, и у кандидата есть только русское и оригинальное (часто японское) название — `12 Monkeys`, `Princess Mononoke`, `Youjo Senki`, `Darker than Black` не дотягивали до порога и оставались без названия и постера. Когда ничего не набирает порог `auto`, у первых трёх результатов поиска берутся названия на всех языках TMDB (`/translations`, `/alternative_titles`, плюс «голова» названия до подзаголовка через тире) и ранжирование повторяется; отображаемое название остаётся на языке интерфейса. Название в скобках в другой письменности (`12 Monkeys [Двенадцать обезьян]`) — альтернативное название и отдельный поисковый запрос. Лучший не спорный кандидат ниже порога принятия (от 0.6) показывается как `auto_review` вместо «ничего». Журнал (`tracing`): строка на решение по работе, предупреждения об ошибках HTTP и паузах 429.
  - deps: META-014, META-032, LIB-023 · size: S · parallel: yes · веха: M2 · ref: отчёт владельца (alpha.10, Windows), ADR-0096
  - done when: регрессионный тест на синтетических ответах TMDB в форме реальных (`pa-catalog/tests/other_language_titles.rs`) находит все названия из отчёта; замер `pa-eval` на корпусе v0 не хуже.

- [x] **META-034** Проверка распознавания прямо в карточке, без настроек
  - Что: пожелание владельца 2026-11-17 — если элемент не распознан или распознан неточно, это видно и исправляется там, где он открыт, а не в Настройках. Карточка элемента со статусом `auto_review` или из ручной очереди (META-016): вверху полоса «Возможно, это не то» и горизонтальный ряд вариантов (до 5, постер, название, год, «Почему: …»); нажатие на вариант — сразу выбор, метаданные подтягиваются сами; «Верно» убирает полосу; «Найти вручную» и «Это не фильм» — в том же ряду. Нераспознанный файл в медиатеке открывает такую же карточку с вариантами вместо пустой. На главном экране — кнопка «Проверьте распознавание: N» к списку (скрыта, если очередь пуста). Значок «?» на плитке — позже, вместе с UI-037. Экран в Настройках остаётся как общий список. На TV ряд вариантов — фокусируемый, без ловушек фокуса.
  - deps: META-016 · size: S · parallel: yes · веха: M2 · ref: ADR-0101
  - done when: widget-тесты: карточка `auto_review` показывает варианты и выбор применяет матч; «Верно» убирает полосу; нераспознанный файл открывает карточку с вариантами; кнопка на главном скрыта при пустой очереди.
- [x] **META-035** Нумерация, тип и «Забыть правило папки» в «Исправить распознавание»
  - Что: выделено из META-017 (ядро готово, ADR-0112). На странице «Исправить распознавание» сериала — строка «Нумерация»: «Серия в имени + N = серия сезона S» (или «абсолютный номер») и «Тип: фильм / сериал / аниме»; если у работы есть правило папки — строка «Новые файлы папки … следуют этому исправлению» и кнопка «Забыть правило папки». FRB: `set_numbering`, `set_work_kind`, `folder_rules`, `forget_folder_rules` поверх `pa_catalog::folder_rules`; псевдо-локаль en_XA. На TV — фокусируемые поля без ловушек фокуса.
  - deps: META-017, META-034 · size: S · parallel: yes · веха: M2 · ref: 03 §4.6, ADR-0112
  - done when: widget-тесты в обоих флейворах: сдвиг сохраняется и новые файлы папки получают его (фейковое ядро); «Забыть правило папки» убирает строку; тип меняется.
- [x] **META-036** Причина «На проверку» показывает чистое совпадение названия и поправки отдельно
  - Что: выделено из BUG-023. Сейчас «название совпало на N %» — это итоговый балл с поправками за год, ремейк и тип, поэтому точное оригинальное название показывалось как «75 %». Ранжирование (`pa-recognition` TitleIndex, `pa-catalog` rank_all) сохраняет в `MatchSignals` чистое сходство названия и отдельные поправки (год, ремейк, тип); строка причины: «название совпало на 100 % · год отличается на 2 (−8 %)». Старые записи без разбивки показывают прежний текст. ru/en/uk и псевдо-локаль.
  - deps: BUG-023 · size: S · parallel: yes · веха: M10 · ref: BUG-023
  - done when: core-тест полей причины для случая BUG-023 (сходство 1.0, поправка за год −0.08, за ремейк отдельно); widget-тест строки причины во «На проверку»; старые сигналы без разбивки дают прежний текст. Сделано: `pa-recognition` `Candidate` несёт `similarity`, `year_adjust`, `kind_adjust`; `rank_all` добавляет поправку за ремейк; `MatchSignals`/FRB — необязательные поля `title_similarity`, `year_adjust`, `remake_adjust`, `kind_adjust` (старые строки `explanation_json` читаются как раньше); строка причины и «Почему?» — «название совпало на 100 % · год отличается на 2 (−8 %)», «возможно, ремейк (−19 %)», «тип не совпал (−2 %)»; ru/en/uk/en-XA; core-тест `review_reason_split`, widget-тест строки во «На проверку», скриншот `docs/screenshots/progress/meta-036/`.

### 3.7. PLAY — общий плеерный слой

- [x] **PLAY-001** LGPL-сборка FFmpeg для всех таргетов
  - Что: скрипты `tools/ffmpeg/`: shared, `--disable-gpl --disable-nonfree`, dav1d, libass, hwaccel (videotoolbox, mediacodec, d3d11va, vaapi); энкодеры — только нужные (aac, ac3); исходники и патчи публикуются; проверка `avutil_license()`.
  - deps: — · size: L · parallel: yes · веха: M0 · ref: 02 §3.1
  - done when: артефакты для Linux, Windows, macOS, iOS, tvOS и Android собираются; лицензия «LGPL version 2.1 or later».
- [x] **PLAY-002** LGPL-сборка libmpv
  - Что: mpv с `-Dgpl=false`, libplacebo, libass (libdovi — PLAY-014; подключение в Android-APK — PLAY-013); для Linux, Windows и macOS, а также Android (fallback-движок).
  - deps: PLAY-001 · size: M · parallel: yes · веха: M1 · ref: 02 §2.2, §3.1
  - done when: `mpv_client_api_version` доступен; в выводе конфигурации нет GPL.
- [x] **PLAY-003** Контракт `PlayerEngine` и выбор движка
  - Что: `pa-playback`: open(source, startPos), дорожки, seek, скорость, события, статистика; capability-матрица (контейнеры, кодеки, HDR) и логика Auto (Android: Media3 → libmpv; Apple: AVFoundation → свой → MPVKit) с ручным переопределением; mock-движок для UI-тестов.
  - deps: CORE-005, CORE-006 · size: M · parallel: no · веха: M1 · ref: 02 §2.8
  - done when: контракт задокументирован; mock проходит общий набор тестов движка.
- [x] **PLAY-004** Политика дорожек и аудиообработки
  - Что: предпочтительные языки аудио и субтитров по профилю (Auto, Original, конкретный язык), forced и SDH, запоминание выбора на серию; даунмикс с нормализацией, LFE в стерео, Volume Boost до 300 %, задержка аудио.
  - deps: PLAY-003, LIB-012 · size: M · parallel: yes · веха: M1 · ref: 01 §1.4 (Audio, Language), §1.5
  - done when: таблица тест-кейсов выбора дорожек проходит на mock-движке.
- [x] **PLAY-005** Сессия воспроизведения
  - Что: resume с позиции, «Начать сначала», continuous playback и Up Next с обратным отсчётом, запись прогресса каждые 5–10 с, на паузе, при выходе и уходе в фон.
  - deps: PLAY-003, LIB-011 · size: M · parallel: yes · веха: M1 · ref: 01 §2.7
  - done when: kill процесса во время воспроизведения теряет не больше 10 с позиции.
- [x] **PLAY-006** Рендер субтитров в ядре: libass, PGS, VobSub
  - Что: libass → RGBA-оверлей (шрифты из вложений MKV, fallback-шрифты с кириллицей и CJK); PGS и VobSub через битмап-декодеры FFmpeg; композиция с учётом PQ в HDR (яркость 200–300 нит, настраивается).
  - deps: PLAY-001 · size: L · parallel: yes · веха: M1 · ref: 02 §2.6
  - done when: golden-тесты кадров для ASS (стили, караоке), PGS и VobSub.
- [x] **PLAY-007** Внешние субтитры и стиль
  - Что: автозагрузка sidecar-файлов, задержка с понятным знаком, размер, шрифт, позиция и фон, режим «системный стиль» (tvOS, iOS, Android captioning) по умолчанию, запоминание позиции на серию.
  - deps: PLAY-003 · size: M · parallel: yes · веха: M1 · ref: 01 §3 п.7
  - done when: тесты настроек; системный стиль применяется на Android и iOS.
- [x] **PLAY-008** Поиск и загрузка субтитров
  - Что: OpenSubtitles REST (ключ проекта плюс аккаунт пользователя) по moviehash и по ID; ASS сохраняется как ASS; второй провайдер (Subdl или Podnapisi) [P1].
  - deps: PLAY-007, LIB-004 · size: M · parallel: yes · веха: M1 · ref: 01 §1.5, §3 п.7
  - done when: тест на записанных ответах; загруженный ASS сохраняет стили.
- [x] **PLAY-009** Trickplay-превью
  - Что: генерация спрайтов по I-кадрам (FFmpeg): на сервере — фоновой задачей, на клиенте — лениво и по опции; чтение trickplay Jellyfin и BIF; API «кадр по времени».
  - deps: PLAY-001, LIB-006 · size: M · parallel: yes · веха: M1 · ref: 01 §1.5 (live previews)
  - done when: для 2-часового фильма с SMB превью доступно меньше чем за 60 с; seek-превью показывается меньше чем за 100 мс.
- [x] **PLAY-010** Модель stats overlay и адаптивный буфер
  - Что: вход и выход (кодек, профиль, HDR-метаданные MaxCLL/MaxFALL, профиль DV), HW или SW путь, буфер, сеть против битрейта, dropped frames, статус AFR, аудиопуть (passthrough, декод, LPCM); экспорт отчёта в один клик; адаптивный read-ahead и подсказка о транскоде, если источник — сервер.
  - deps: PLAY-003 · size: M · parallel: yes · веха: M1 · ref: 01 §3 п.3–4
  - done when: все движки заполняют одну модель (контрактный тест); отчёт экспортируется из CORE-008.
- [x] **PLAY-011** Пропуск интро и титров [P1]
  - Что: маркеры из глав, Plex и Jellyfin, а также серверное определение интро по аудио-отпечатку между эпизодами сезона; режимы: кнопка, авто через 3 с, мгновенно, выкл.
  - deps: PLAY-005, LIB-006 · size: L · parallel: yes · веха: M4 · ref: 01 §1.4 (Playback), §1.5
  - done when: на тестовом сезоне интро найдено в ≥ 90 % эпизодов с точностью ±2 с.
- [x] **PLAY-012** Google Cast и AirPlay [P1]
  - Что: Cast sender на Android и iOS (только в флейворах без ограничений F-Droid — Cast SDK проприетарный); AirPlay нативно на Apple; на Cast отдаётся HLS от сервера или файл через прокси.
  - deps: PLAY-003 · size: M · parallel: yes · веха: M5 · ref: 01 §1.5
  - done when: воспроизведение на Chromecast и Apple TV по AirPlay с синхронизацией прогресса. Сделано (ADR-0153): Android — официальный Cast sender SDK через свой канал `app.kinolune/cast` и Default Media Receiver (без своего ресивера и аккаунта), в F-Droid выключается `--dart-define=KINOLUNE_GOOGLE_CAST=false` (и SDK не попадает в APK); macOS — AirPlay через AVPlayer и `AVRoutePickerView`. Ресиверу уходит файл через одноразовый LAN-ретранслятор (один файл, 128-битный токен, только на время сессии; `pa-proxy` по-прежнему на 127.0.0.1), если устройство играет контейнер, кодеки и HDR файла, иначе HLS Jellyfin/Emby/Plex, иначе причина и «Всё равно попробовать». Позиция ресивера раз в секунду идёт в тот же путь прогресса («Продолжить», SYNC-003, отчёт серверу), досмотренное отмечается. Кнопка в OSD плеера и «На телевизор» на странице фильма, мини-пульт в оболочке, ru/en; тесты `app/test/cast_test.dart`, `app/test/cast_ui_test.dart`. Осталось проверить вживую (владелец): Chromecast/Google TV (подключение, MP4 с локальной папки и SMB, HLS сервера, прогресс, стоп с ТВ и из уведомления) и Apple TV с Mac (пикер у кнопки, воспроизведение, возврат маршрута); собрать Kotlin- и Swift-мосты. Не входит: iOS (нет iOS-раннера), кнопка на странице сериала, субтитры и Up Next на ТВ.
- [x] **PLAY-013** Наш libmpv в Android-сборке приложения вместо jar media_kit
  - Что: локальная копия `media_kit_libs_android_video` через `dependency_overrides`: Java-обвязка остаётся, скачивание готовых jar убирается; `jniLibs` наполняются `tools/mpv/bundle.sh android` из артефактов `libmpv-android-*` (PLAY-002); `check-native-licences.sh` проверяет APK.
  - deps: PLAY-002 · size: S · parallel: yes · веха: M1 · ref: tools/mpv/README.md
  - done when: release-APK содержит только наши LGPL `libmpv.so`/FFmpeg, видео воспроизводится на устройстве, проверка лицензий зелёная.
- [x] **PLAY-014** libdovi в сборке libmpv
  - Что: libdovi (MIT, Rust, cargo-c) для всех таргетов `tools/mpv`, libplacebo с `-Dlibdovi=enabled`; сейчас DV-reshaping идёт встроенным кодом libplacebo.
  - deps: PLAY-002 · size: M · parallel: yes · веха: M2 · ref: 02 §2.2
  - done when: `BUILDINFO.txt` показывает libdovi на всех таргетах, гейт лицензий зелёный. Сделано: крейт `dolby_vision` 3.4.0 (MIT) по SHA-256 и `--locked`, Rust 1.99.0 + cargo-c 0.10.28 ставит `tools/mpv/lib/rust.sh` в дерево сборки; статическая `libdovi.a` внутри libplacebo/libmpv на всех 12 целях (tvOS — `build-std` на стабильном тулчейне); `BUILDINFO.txt`: `libdovi 3.4.0 (MIT)`, `libplacebo features: … libdovi`; гейт проверяет libdovi в бинарнике и лицензии 23 Rust-крейтов (только пермиссивные), CI-канарейка на GPL-крейт; `check_libdovi.c` (разбор RPU профилей 5/8.1) в сборке Linux и macOS arm64; DV-сэмплы P5/P8.1 и `tests/dovi/check_dovi.py` (L1 в `video-params`) в CI Linux; ADR о libdovi. Замечание: на FFmpeg 9 L1 приходит и через `AVDOVIMetadata`, libdovi — второй разбор RPU.
- [x] **PLAY-015** Импорт маркеров интро и титров Plex и Jellyfin [P2]
  - Что: маркеры Plex (`intro`/`credits` у эпизода) и Jellyfin (Media Segments API, intro-skipper) для файлов с этих серверов, EDL рядом с файлом; источник `import` в `skip_segments` (ADR-0174), приоритет выше аудио-отпечатка.
  - deps: PLAY-011 · size: M · parallel: yes · веха: M4 · ref: 01 §1.4 (Playback), ADR-0174
  - done when: маркеры тестовых серверов Plex и Jellyfin попадают в `PlayRequest.skipSegments` с точностью ±0,5 с.
- [x] **PLAY-016** Второй провайдер субтитров: Subdl или Podnapisi [P1]
  - Что: второй источник для «Найти субтитры» рядом с OpenSubtitles (общий ранжир: совпадение хэша, языки профиля, загрузки); Subdl требует ключ API (регистрация владельцем, `PA_SUBDL_API_KEY` как у OpenSubtitles), у Podnapisi нет документированного API и условий — сначала прояснить условия (LEGAL); ZIP-архивы распаковывать, ASS оставлять ASS.
  - deps: PLAY-008 · size: M · parallel: yes · веха: M4 · ref: 01 §3 п.7, ADR о PLAY-008
  - done when: тест на записанных ответах второго провайдера; его результаты в общем списке плеера. Сделано: SubDL (Podnapisi не подключён — нет API и условий; docs/legal/providers.md, ADR о PLAY-016): `pa_metadata::subdl` (поиск по ID IMDb/TMDB, сезону и серии, без ID — по названию; темп 1 запрос/с, повторы `429`/`5xx`, дневной лимит без повторов), свой разборщик ZIP `pa_metadata::zip_archive` на `flate2` (без новых зависимостей), файл серии из пака сезона, ASS байт в байт; `Catalog::search_subtitles_from` — оба источника параллельно, общий ранжир, отказ одного не прячет другой; в плеере у варианта — источник, внизу «OpenSubtitles.com · SubDL.com»; ключ проекта `PA_SUBDL_API_KEY` (secret репозитория → `CARGO_PA_SUBDL_API_KEY`), без него — поле «Ключ API SubDL» в настройках. Тесты: `pa-metadata/tests/subdl.rs` (кассета и ZIP-фикстуры), `pa-catalog/tests/subtitle_search.rs`, `pa_player/test/subtitle_search_test.dart`, `app/test/online_subtitles_test.dart`.
- [ ] **PLAY-017** Blu-ray и образы дисков: всё играет само
  - Что: запрос владельца 2026-11-19, ADR-0140. Основной фильм Blu-ray (длинный `.mpls`, склейка, seamless branching — поверх LIB-021) со **всеми** дорожками звука и субтитров (PGS) и языками из `.clpi`/`.mpls`, главы, ракурсы (в меню дорожек), «Дополнительно» — другие плейлисты > ~2 мин отдельными элементами карточки, 3D (MVC) как 2D, UHD: HDR10/HDR10+/DV (P7 как P8.1); DVD — самый длинный титул, главы, дорожки, VobSub, ракурсы; **`.iso` открывается виртуально в `pa-vfs`** (UDF 2.5 для BD, ISO 9660/UDF для DVD) без распаковки и играет на всех движках (libmpv, Media3, AVPlayer) — «не играет» из LIB-020 остаётся только для защищённых дисков; без GPL (libdvdnav/libdvdread не используются).
  - deps: LIB-021, LIB-020, PLAY-AND-006 · size: L · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19, ADR-0140
  - done when: тесты на сгенерированных образах: BD-папка и BD-ISO с 3 озвучками, 2 PGS, главами и двумя ракурсами — все дорожки и главы видны, ракурс переключается; DVD-ISO играет с VobSub; «Дополнительно» показывает доп. плейлисты; UHD-фикстура с DV P7 играет как P8.1 (libmpv); защищённый образ — понятное сообщение.
  - Сделано частично 2026-11-26 (#441): `.iso` открывается виртуально в `pa-vfs` (UDF 2.5 и ISO 9660), разбор `.mpls`/`.clpi` (дорожки звука и PGS с языками, главы, ракурсы), «Дополнительно» из других плейлистов, DVD — самый длинный титул с главами и VobSub, защищённый диск — понятное сообщение; в приложении основной фильм одной EDL-лентой, ракурсы во вкладке «Видео». Тесты ядра на сгенерированных BD-папке, BD-ISO и DVD-ISO и тест на настоящем libmpv зелёные. Осталось для галочки: UHD с Dolby Vision P7 как P8.1 (RPU из улучшающего слоя) с фикстурой; живая проверка под Wayland и на Android (Media3 не понимает EDL).
- [ ] **PLAY-018** Меню Blu-ray (HDMV) с переключателем «Показывать / Сразу фильм»
  - Что: запрос владельца 2026-11-19, ADR-0140. libbluray (LGPL-2.1) в сборке libmpv/ядра; меню HDMV (Interactive Graphics + команды) поверх видео, управление пультом, стрелками, мышью и касанием; настройка «Меню диска» в расширенных (UI-041): «Показывать» (по умолчанию) или «Сразу фильм»; кнопки «Меню диска» в карточке и «В меню» в плеере; если меню не поддерживается (BD-J) или не загрузилось за ~5 с — сразу фильм, без чёрного экрана.
  - deps: PLAY-017, UI-041 · size: L · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19, ADR-0140
  - done when: тест на образе с HDMV-меню (сгенерированном): меню показывается, «Play Movie» запускает фильм, «Сразу фильм» пропускает меню; образ с BD-J без Java играет фильм сразу; сборка проходит LGPL-канарейку CI.
- [ ] **PLAY-019** Меню Blu-ray BD-J (Java) на компьютере и сервере [может быть]
  - Что: запрос владельца 2026-11-19, ADR-0140. Эксперимент: меню-приложения BD-J через libbluray + отдельно загружаемую Java-машину (OpenJDK; лицензия — проверить в LEGAL) только на Windows, macOS, Linux и сервере; на телефонах, ТВ и Apple TV — сразу фильм и строка «Меню этого диска здесь не поддерживается».
  - deps: PLAY-018 · size: L · parallel: yes · веха: M12 · ref: запрос владельца 2026-11-19, ADR-0140
  - done when: на компьютере образ с BD-J-меню показывает меню и запускает фильм; без Java — сразу фильм; размер загрузки Java и лицензия описаны в ADR.
- [ ] **PLAY-020** Kinolune как Blu-ray/DVD-плеер: смотреть диск прямо с привода
  - Что: решение владельца 2026-11-19, ADR-0139/ADR-0140. Диск в приводе компьютера или сервера (DIST-033) играет без копирования, пока он вставлен: всё из PLAY-017 (основной фильм, все дорожки, главы, ракурсы, «Дополнительно», UHD HDR/DV) и меню HDMV из PLAY-018; с привода сервера — потоком на ТВ и телефоны семьи (через прокси ядра); вынули диск — элемент «Диск в приводе» исчезает, прогресс просмотра запоминается по идентификатору диска (Disc ID/название тома) и продолжится при следующей вставке. Только незащищённые диски; для защищённых — PLAY-021.
  - deps: PLAY-017, LIB-020 · size: M · parallel: yes · веха: M14 · ref: решение владельца 2026-11-19, ADR-0139/ADR-0140
  - done when: тест с виртуальным приводом (образ незащищённого BD/DVD): «Смотреть» на компьютере и потоком с сервера на клиенте, все дорожки и главы; извлечение диска — элемент исчезает, при повторной вставке «Продолжить» с той же позиции; защищённый образ — понятное сообщение.
- [ ] **PLAY-021** (owner) Защищённые Blu-ray: лицензия AACS для воспроизведения
  - Что: решение владельца 2026-11-19, ADR-0139/ADR-0140. Купленные фильмы на Blu-ray зашифрованы AACS (и BD+); легально их воспроизводит только лицензированный плеер (лицензия AACS LA, правила надёжности: закрытый модуль расшифровки, защищённый вывод HDCP). Для бизнес-версии (свой сервер/приставка) оценить: стоимость и условия лицензии AACS LA, совместимость закрытого модуля с открытым MPL-клиентом (отдельный бинарный модуль только в нашей коммерческой сборке), платформы, где это возможно. Без лицензии защищённые диски не играют и не копируются (ADR-0139).
  - deps: LEGAL-011 · size: M · parallel: yes · веха: M14 · ref: решение владельца 2026-11-19, ADR-0139/ADR-0140
  - done when: заключение по лицензии AACS (стоимость, условия, сроки) в `docs/legal/`; решение владельца — брать лицензию или нет — записано в ADR.
- [x] **PLAY-022** Таймер сна и «Вы ещё смотрите?»
  - Что: запрос владельца 2026-11-25 (п. 5). В меню плеера — таймер сна: «В конце этой серии или фильма», 15, 30, 60 или 90 мин. За 30 с до срабатывания звук плавно затихает и появляется строка «Пауза через 30 с — Продлить». По срабатыванию воспроизведение встаёт на паузу, прогресс сохраняется, Up Next не запускается. После N серий подряд без единого нажатия (по умолчанию 3; можно изменить или выключить) автопереход Up Next (PLAY-005) спрашивает «Вы ещё смотрите?», а без ответа ставит паузу через 60 с. Тот же таймер работает в плеере Twitch (TWI-014) для live и VOD; вариант «в конце серии» там скрыт.
  - deps: PLAY-005, UI-013, TWI-014 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25
  - done when: тесты контроллера на фейковых часах: «в конце серии» ставит паузу и не запускает Up Next; 15 мин — пауза с затуханием звука; «Продлить» добавляет время; 3 серии без ввода — вопрос, затем пауза через 60 с; любое нажатие сбрасывает счётчик. Widget-тесты меню плеера на телефоне, компьютере и ТВ (ru/en/uk), включая плеер Twitch.
  - Сделано 2026-11-26: один `SleepTimerController` на приложение (`pa_player/lib/src/video/sleep_timer.dart`, тексты ru/en/uk в `sleep_timer_strings.dart`) для обычного плеера, нативного плеера Twitch и embed; кнопка-луна в OSD и панель «Таймер сна»; за 30 с — затухание и строка «Пауза через N с — Продлить» («Продлить» = +15 мин, «в конце серии» → 15 мин от сейчас); пауза сохраняет прогресс и не запускает Up Next; «Вы ещё смотрите?» после N автопереходов (по умолчанию 3, «Никогда»…10, хранится в `playback_still_watching_after`), без ответа — пауза через 60 с. Twitch: без «в конце серии»; embed — затухание через `setVolume` JS API встроенного плеера, строка над плеером. Тесты: `sleep_timer_test.dart`, `sleep_timer_menu_test.dart`, `twitch_player_test.dart`, `twitch_embed_test.dart`; живая проверка release-сборки Linux под sway и X11 — `docs/screenshots/progress/play-022/`. Не проверено вживую: embed Twitch, Windows, macOS, Android/TV.
- [ ] **PLAY-023** Тактильная отдача в такт звуку фильма (как DualSense на PS5)
  - Что: запрос владельца 2026-12-01. Во время фильма телефон вибрирует синхронно со звуком: громкие события — взрывы, удары, бас — ощущаются в руке, сила следует громкости и энергии низких частот. **iPhone — включено по умолчанию**, Core Haptics на полную: непрерывное событие (`hapticContinuous`) с кривыми интенсивности и резкости (`CHHapticParameterCurve`) по огибающей звука и короткие `hapticTransient` на пиках; Android — `VibrationEffect` с управлением амплитудой (`createWaveform` с амплитудами на устройствах с `hasAmplitudeControl()`), где есть — `HapticGenerator` (API 31) на аудиосессии плеера; без амплитуды — только пики. Компьютер и ТВ — нет.
  - Заметки по устройству:
    - **отвод звука для анализа:** libmpv — фильтр `af` (lavfi `astats`/`asplit` + свой отвод PCM) или `ao_pcm`-зеркало; AVPlayer — `MTAudioProcessingTap` на `AVPlayerItem.audioMix`; Media3 — свой `AudioProcessor` в цепочке `DefaultAudioSink`. Анализ: моно-сумма → RMS окнами 10–20 мс + отдельная полоса ФНЧ (бикуад ~120 Гц) для баса, огибающая с атакой ~5 мс и спадом ~80 мс, детектор пиков (переход порога относительно скользящего среднего), компрессия динамики, чтобы тихие сцены не молчали, а громкие не «звенели»;
    - **синхрон:** события привязаны к аудиочасам плеера (PTS отвода минус задержка вывода звука: `AVAudioSession.outputLatency`, `AudioTrack` latency), окно вперёд 50–100 мс; цель — расхождение звука и вибрации не больше 20 мс; при перемотке, паузе и смене скорости поток событий сбрасывается;
    - **батарея:** анализ — несколько процентов одного ядра на сжатых окнах без FFT; вибромотор — главный потребитель, поэтому верхняя граница плотности событий и «тихий режим» при заряде ниже 20 % и в режиме энергосбережения; замер расхода на 2-часовом фильме;
    - **когда выключается само:** наушники (проводные, Bluetooth), AirPlay и Cast, внешний экран/HDMI (`AVAudioSession.currentRoute`, `AudioManager.getDevices`); телефон не в руках — лежит на столе (акселерометр/гироскоп: нет микродвижений N секунд или экран вниз) или в подставке; в фоне и в PiP;
    - **настройка:** «Вибрация в такт звуку» с ползунком силы (0–100 %) и порогом «только громкие сцены»; на iPhone по умолчанию вкл., на Android по умолчанию вкл. только на устройствах с управлением амплитудой; общий выключатель «Тактильная отдача» (UI-062) выключает и её;
    - **сервис:** поток событий идёт через тот же `pa_haptics` (новый канал «аудио-огибающая» с пакетной передачей кривых, а не по событию на окно).
  - deps: UI-062, PLAY-APL-004, PLAY-APL-005, PLAY-AND-002 · size: L · parallel: yes · веха: M10 · ref: запрос владельца 2026-12-01
  - done when: тест анализатора на синтетическом звуке (тишина, синус 50 Гц, импульсы, речь): огибающая и пики в ожидаемых местах, задержка анализа ≤ 10 мс; тест синхрона на фейковых аудиочасах (пауза, перемотка, скорость 2×); правила выключения (наушники, AirPlay/Cast, телефон на столе) — unit-тесты; на iPhone и Android-телефоне со сценой взрыва из QA-002 вибрация ощущается в такт (запись экрана + журнал событий), расход батареи за 2 часа замерен и записан.

### 3.8. PLAY-AND — плеер Android и Android TV

- [x] **PLAY-AND-001** Спайк: встраивание плеера во Flutter без потери HDR
  - Что: в `spikes/android-player` (удалён в REPO-014, история git на коммите `2800dc05`) сравнить PlatformView (SurfaceView, Hybrid Composition) и отдельную Activity с нативным SurfaceView; проверить HDR10, DV и AFR на Shield или Chromecast GTV; оверлей OSD на Flutter или нативный.
  - deps: — · size: M · parallel: yes · веха: M0 · ref: 02 §1.3, §2.8
  - done when: ADR-0008 с замерами и выбранным вариантом.
- [x] **PLAY-AND-002** Плагин `pa_player_android` на Media3
  - Что: ExoPlayer по выбранной в спайке схеме, реализация `PlayerEngine` через UniFFI, события и треки, связь с Flutter OSD.
  - deps: PLAY-AND-001, CORE-004, PLAY-003, UI-001 · size: L · parallel: no · веха: M1 · ref: 02 §2.2, §7
  - done when: instrumented-тест воспроизводит MKV H.264 и HEVC; seek и смена дорожек работают.
- [ ] **PLAY-AND-003** Media3 DataSource поверх ByteSource
  - Что: DataSource через UniFFI для SMB, NFS и WebDAV; запасной путь — pa-proxy.
  - deps: PLAY-AND-002, NET-001 · size: M · parallel: yes · веха: M1 · ref: 02 §4
  - done when: 4K-remux с Samba воспроизводится без рывков на эмуляторе и на реальном устройстве.
  - Примечание (ADR-0127): `CoreDataSource` и `stream_open` сделаны, эмуляторная часть проверена (`SambaStreamingTest`, замеры в ADR). Осталось для галочки: проверка на реальных устройствах — строки PLAY-95…PLAY-99 каталога `docs/qa/test-catalog.md` (Samba по Ethernet и Wi-Fi на телефоне и ТВ-приставке, WebDAV, прямой путь в приложении, обрыв источника); до этого плагин нужно подключить к приложению (переход плеера на Media3). Подключено (ADR-0181): «Плеер: Стандартный / Media3 (бета)» в настройках воспроизведения на Android — с Media3 файл открывается в `PlayerActivity` плагина с контроллером Media3 и читается через `CoreDataSource`, что Media3 не открывает — уходит в стандартный плеер; Kotlin-привязки UniFFI генерирует Gradle плагина (без `libpa_ffi.so` в APK). Галочка — после PLAY-95…99 на устройстве с «Media3 (бета)».
  - Сделано частично 2026-12-01 (#262, #470): `CoreDataSource` и подключение «Media3 (бета)» в приложении — см. примечание выше. Осталось для галочки: 4K-remux с Samba на реальных устройствах (PLAY-95…PLAY-99).
- [x] **PLAY-AND-004** Аудио: FFmpeg-расширение и passthrough
  - Что: FFmpeg audio extension (LGPL-сборка из PLAY-001) для TrueHD и DTS; passthrough через AudioTrack (AC3, E_AC3, E_AC3_JOC, DOLBY_TRUEHD, DTS, DTS_HD) по AudioCapabilities HDMI; настройка «авто / всегда декодировать».
  - deps: PLAY-AND-002, PLAY-001 · size: M · parallel: yes · веха: M1 · ref: 02 §2.4
  - done when: ресивер показывает Dolby Atmos (TrueHD) с Shield; на устройстве без passthrough — корректный LPCM.
  - Сделано (ADR-0163): общая логика `clients/android/audio` (`AudioOutputProbe` — что принимает HDMI, `AudioPassthrough.decide` с откатами E-AC-3 JOC → E-AC-3 и DTS-HD → ядро DTS, `audio-spdif` для mpv; `AudioPassthroughTest`); плеер 0.x (media_kit) передаёт битстрим через mpv `audio-spdif` (канал `app.kinolune/audio_passthrough`); Media3 — `PolicyAudioSink`, `EXTENSION_RENDERER_MODE_ON`, честный `audioPassthrough` по `AudioTrackConfig`; FFmpeg-расширение Media3 1.11.1 из нашего LGPL FFmpeg (`tools/media3-ffmpeg`: динамическая линковка, воспроизводимая сборка, гейт LGPL и декодеров TrueHD/MLP/DTS/E-AC-3/AC-3, канарейки в CI `libmpv.yml`); настройка «Звук: Авто (passthrough) / Всегда декодировать» (ru/en/uk). Расширение в APK (2026-12-01, после PLAY-AND-003): `pa_player_android` берёт его из `android/ffmpeg-ext` (туда кладут `native_libs.sh` и `release-app.yml` из артефактов `media3-ffmpeg-android-*` того же запуска `libmpv.yml`; `install` — только при том же FFmpeg, что у libmpv), гейт APK `check-native-licences.sh` требует `libffmpegJNI.so` с динамической линковкой FFmpeg в каждом ABI (`media3ffmpeg=yes`), то же в `tools/release/precheck.sh`; лицензии — экран лицензий и `THIRD-PARTY-NOTICES.md`. LPCM без passthrough проверен на эмуляторе Android 14 без декодеров TrueHD/DTS: `FfmpegAudioTest` (TrueHD 5.1 и DTS 5.1 через `FfmpegAudioRenderer`, «Авто» и «Всегда декодировать») и приложение с «Плеер: Media3 (бета)». На устройствах не проверено (Atmos на ресивере с Shield, телефон) — PLAY-170…174 каталога, чек-лист `docs/qa/android-audio-passthrough-checklist.md`.
- [x] **PLAY-AND-005** HDR, Dolby Vision и AFR
  - Что: HDR10, HDR10+, HLG и DV через MediaCodec; без DV-декодера — откат на базу HDR10; P7 на Shield; AFR через `Surface.setFrameRate` и `setVideoChangeFrameRateStrategy`; опциональная смена разрешения и частоты через `preferredDisplayModeId` (как в Kodi).
  - deps: PLAY-AND-002 · size: M · parallel: yes · веха: M1 · ref: 02 §2.3, §2.7
  - done when: на Chromecast GTV телевизор переключается в DV и 23.976 Гц; stats overlay показывает режим. Сделано (ADR-0147): `clients/android/display` — выбор режима дисплея `AfrModeSelector` (частота видео или наименьшая кратная, 23.976 ≠ 24, опция разрешения), `DisplayModeMatcher` (`preferredDisplayModeId`, `Surface.setFrameRate` бесшовно, возврат режима при выходе), решение Dolby Vision `DolbyVision.decide` (нативно / базовый слой HDR10-HLG-SDR / P5 только через DV-декодер). Media3: `DynamicRangeVideoRenderer`, HEVC-откат для P7, `setVideoChangeFrameRateStrategy`, AFR в `PlayerActivity`. media_kit (плеер 0.x): `DisplayMatcher` и канал `app.kinolune/display` переключают частоту на ТВ, mpv получает `display-fps-override` (stats overlay показывает Гц); HDR в текстуре Flutter не передаётся. Настройки на ТВ «Частота кадров: Авто/Выкл», «Разрешение как у видео»; «Совпадение динамического диапазона» скрыто до перехода на Media3 (UI-013). Тесты — `AfrModeSelectorTest`, `DolbyVisionTest`, `display_match_test.dart`, `display_match_settings_test.dart`; на телевизоре не проверено — PLAY-160…166, чек-лист `docs/qa/android-hdr-afr-checklist.md`.
- [x] **PLAY-AND-006** Оверлей субтитров libass и PGS
  - Что: RGBA-оверлей из PLAY-006 поверх SurfaceView с синхронизацией по времени плеера; PGS — через Media3 или наш рендер.
  - deps: PLAY-AND-002, PLAY-006 · size: M · parallel: yes · веха: M1 · ref: 02 §2.6
  - done when: ASS с караоке синхронизирован с точностью ±1 кадр на тестовом сэмпле.
- [ ] **PLAY-AND-007** Запасной движок libmpv на Android
  - Что: libmpv (из PLAY-002) как второй `PlayerEngine` для форматов, которые не берёт Media3; выбор по логике Auto.
  - deps: PLAY-AND-002, PLAY-002 · size: M · parallel: yes · веха: M1 · ref: 02 §2.8
  - done when: AVI (MPEG-4 ASP) и WMV из QA-002 играют через fallback.
  - Примечание (ADR-0200): с «Media3 (бета)» Auto ядра решает до запуска Media3 — `pa_playback::select_for_file` по пробе медиатеки (или расширению), матрица Media3 уточняется декодерами устройства (`EngineChooser` в `pa_player_android`, `MediaCodecList`; вызов `select_android_engine` в `pa-ffi`); AVI, WMV, MPEG-2 без декодера и WMA сразу идут в стандартный плеер (libmpv), а файл, который Media3 всё же не открыл, закрывает его окно сам. Тесты ядра, плагина и приложения зелёные, APK собирается; для галочки осталось пройти `app/integration_test/media3_fallback_test.dart` (PLY-700) на эмуляторе.
  - Сделано частично 2026-12-03 (#550): выбор libmpv логикой Auto до запуска Media3 — см. примечание выше. Осталось для галочки: прогон `media3_fallback_test.dart` (PLY-700…702) на эмуляторе.
- [x] **PLAY-AND-008** MediaSession, фон и PiP
  - Что: MediaSessionService, уведомление, фоновое аудио, Bluetooth-кнопки, `enterPictureInPictureMode` и автоматический PiP при уходе с экрана.
  - deps: PLAY-AND-002 · size: M · parallel: yes · веха: M1 · ref: 02 §5.3, 06 §6.4
  - done when: управление с гарнитуры и из уведомления работает; PiP переживает поворот экрана.
- [x] **PLAY-AND-009** Интеграция с Android TV [P1]
  - Что: Watch Next / Continue Watching channel, синхронизация с LIB-011, deep links из карточек лаунчера.
  - deps: PLAY-AND-002, LIB-011 · size: M · parallel: yes · веха: M4 · ref: 01 §1.5 (платформенные функции)
  - done when: в Google TV появляется ряд «Продолжить» с нашим контентом.
- [x] **PLAY-AND-010** Stats overlay и матрица устройств
  - Что: заполнение модели PLAY-010 (DecoderCounters, BandwidthMeter, формат выхода); ручной чек-лист на Shield, Chromecast GTV, Fire TV и среднем телефоне.
  - deps: PLAY-AND-002, PLAY-010, QA-002 · size: M · parallel: yes · веха: M1 · ref: 01 §3 п.3, 02 §2.3–2.4
  - done when: чек-лист пройден, результаты в `docs/dev/device-matrix.md`. Сделано: `Media3Engine.stats()` заполняет всю модель PLAY-010 — контейнер, профиль и глубина, HDR-метаданные (MaxCLL/MaxFALL), DV-профиль, имя декодера и `DecoderCounters.droppedInputBufferCount`, режим дисплея и AFR, `output_range`, путь звука и каналы `AudioTrack`, оценка `BandwidthMeter`, цель буфера, число остановок; сборка — чистые функции `Media3Stats` (JUnit `Media3StatsTest`), `OsdBridge.stats()` отдаёт все поля. Чек-лист S1–S11 и таблица результатов для Shield, Chromecast GTV, Fire TV и телефона — `docs/dev/device-matrix.md`; на устройствах не пройден — проходит владелец (QA-011).

### 3.9. PLAY-DSK — плеер Windows, Linux и macOS (Flutter-десктоп)

- [ ] **PLAY-DSK-001** Спайк: libmpv во Flutter-десктопе
  - Что: render API в Texture (SDR, v1) против нативного дочернего окна (HWND, X11, Wayland subsurface, NSView) с `vo=gpu-next` для HDR; влияние на OSD и фокус.
  - deps: — · size: M · parallel: yes · веха: M0 · ref: 02 §2.8 (встраивание во Flutter)
  - done when: ADR-0009 с замерами на Windows, Linux (Wayland и X11) и macOS.
  - Сделано частично: спайк `tools/desktop-player-spike/` (#10) и ADR-0009 с замерами на Linux (Wayland и X11, headless sway); Texture-путь уже работает в приложении на трёх ОС через media_kit (PKG-019, PKG-020). Зонд в приложении `pa_player/lib/src/engine/embed_probe.dart` (выключен, пока не задан `KINOLUNE_EMBED_PROBE`): печатает `SPIKE_RESULT` с метриками спайка и стоимостью кадра Flutter на Linux, Windows и macOS; `summarize.py` сводит его строки. Осталось для галочки: замеры зондом на Windows, macOS и реальном GNOME/KDE — PLAY-DSK-009.
- [ ] **PLAY-DSK-002** Плагин `pa_player_desktop`
  - Что: хост libmpv (Rust или C++) по схеме из ADR, `stream_cb` для ByteSource, `PlayerEngine` через FRB, события и треки.
  - deps: PLAY-DSK-001, PLAY-002, PLAY-003, NET-008, UI-001 · size: L · parallel: no · веха: M1 · ref: 02 §2.2, §2.8
  - done when: на Linux, Windows и macOS воспроизводятся MKV, MP4 и TS из QA-002, с SMB и WebDAV.
- [ ] **PLAY-DSK-003** HDR на десктопе
  - Что: Windows — d3d11, `target-colorspace-hint`, определение режима HDR; Linux — Wayland color-management (KDE Plasma 6, GNOME 48+); macOS — EDR; тон-маппинг libplacebo и libdovi для DV P5/P8 на SDR-экранах.
  - deps: PLAY-DSK-002 · size: L · parallel: yes · веха: M1 · ref: 02 §2.3
  - done when: HDR10-сэмпл выводится в HDR на Windows 11 с HDR-монитором и на KDE Plasma 6; DV P5 без зелёно-фиолетовых цветов.
- [ ] **PLAY-DSK-004** HW-декод и passthrough
  - Что: d3d11va/nvdec (Windows), vaapi/vulkan/nvdec (Linux), videotoolbox (macOS), `auto-safe` с откатом на dav1d; passthrough: WASAPI exclusive + IEC 61937 (`audio-spdif`), ALSA `hdmi:`/`iec958:`, PipeWire; на macOS — CoreAudio hog для AC3 и DTS.
  - deps: PLAY-DSK-002 · size: M · parallel: yes · веха: M1 · ref: 02 §2.4–2.5
  - done when: ресивер показывает TrueHD Atmos с Windows и Linux; stats показывает HW-путь.
- [ ] **PLAY-DSK-005** Окна, полный экран и ввод
  - Что: полный экран, несколько мониторов, «затемнить другие мониторы», горячие клавиши (Space, ←/→, ↑/↓, F, J/K/L), drag & drop, «Открыть с помощью» (ассоциации файлов), мини-плеер «поверх всех» (PiP).
  - deps: PLAY-DSK-002 · size: M · parallel: yes · веха: M1 · ref: 01 §2.4, 06 §6.7
  - done when: чек-лист на трёх ОС пройден.
- [ ] **PLAY-DSK-006** Системные медиаконтролы
  - Что: SMTC (Windows), MPRIS2 (Linux), MPNowPlayingInfoCenter (macOS); запрет скринсейвера во время воспроизведения.
  - deps: PLAY-DSK-002 · size: S · parallel: yes · веха: M1 · ref: 02 §5.3, 01 §1.5
  - done when: медиаклавиши и системные виджеты управляют плеером на трёх ОС.
- [ ] **PLAY-DSK-007** Субтитры, зум, деинтерлейсинг и stats в mpv
  - Что: применение настроек PLAY-004 и PLAY-007 к mpv; режимы зума (Fit, Fill, Crop, 4:3); bwdif; заполнение модели stats из свойств mpv.
  - deps: PLAY-DSK-002, PLAY-010 · size: M · parallel: yes · веха: M1 · ref: 01 §1.5 (плеер)
  - done when: тесты свойств mpv на тест-сэмплах.
- [ ] **PLAY-DSK-008** AFR на десктопе [P2]
  - Что: смена частоты дисплея: Windows — `ChangeDisplaySettingsEx`; Linux — xrandr или wlr-output-management; `display-fps-override`; опция выключена по умолчанию.
  - deps: PLAY-DSK-002 · size: M · parallel: yes · веха: M10 · ref: 02 §2.7
  - done when: 23.976-контент переключает монитор на 24 Гц и возвращает частоту после выхода.
- [ ] **PLAY-DSK-009** Замеры спайка libmpv на Windows, macOS и реальном Linux-композиторе
  - Что: повторить методику `tools/desktop-player-spike` (метрики `SPIKE_RESULT`) на Windows 11 (ANGLE/DXGI-текстура и дочерний HWND), macOS (`CVPixelBuffer` и `NSView` под прозрачным `FlutterView`) и на GNOME/KDE Wayland с реальным монитором; дописать таблицы в ADR-0009.
  - deps: PLAY-DSK-001 · size: M · parallel: yes · веха: M1 · ref: ADR-0009, 02 §2.8
  - done when: в ADR-0009 есть замеры для Windows, macOS и Wayland на реальном композиторе; подтверждено или опровергнуто, что Flutter-OSD работает поверх `NSView` на macOS.

### 3.10. PLAY-APL — плеер iOS, iPadOS, macOS и tvOS

- [x] **PLAY-APL-001** `AlphaPlayerKit` и MPVKit (этап 1)
  - Что: Swift package: MPVKit только в LGPL-варианте (не `-GPL`, проверка в CI), рендер в Metal-слой, `PlayerEngine` через UniFFI; пакет используют и Flutter-плагин, и tvOS-приложение.
  - deps: CORE-003, PLAY-003 · size: L · parallel: no · веха: M5 · ref: 02 §2.2, §3.1, §7
  - done when: MKV из QA-002 играют на симуляторах iOS и tvOS; лицензионная проверка в CI.
- [ ] **PLAY-APL-002** Путь AVPlayer
  - Что: MP4 и HLS (remux от нашего сервера и Jellyfin) через AVPlayer — нативный HDR, DV и Match Content.
  - deps: PLAY-APL-001 · size: M · parallel: yes · веха: M5 · ref: 02 §2.2, §2.8
  - done when: HLS-remux от SRV-010 воспроизводится в DV на Apple TV 4K.
  - Сделано частично 2026-12-03 (ADR-0211): `AVPlayerEngine` в `AlphaPlayerKit` за контрактом `PlayerEngine` (`EngineKind.avFoundation`): MP4/MOV/HLS, дорожки из групп выбора медиа, sidecar SRT/WebVTT своим разбором с текстом для оверлея UI, громкость без усиления, `stats()` с кодеками, диапазоном и профилем DV; `AVPlayerVideoView` (`AVPlayerLayer`, на tvOS — Match Content через `AVDisplayManager`); MP4-фикстуры контракта. Тесты разбора и сопоставлений идут и на Linux. Осталось для галочки: первый прогон на Mac (сборка, контрактный набор `PA_AVPLAYER_CONTRACT=1`, затем включить его в CI), подключить движок в `pa_player_apple` и tvOS-приложение по `select_engine`, живая проверка remux-HLS SRV-010 в DV на Apple TV 4K.
- [ ] **PLAY-APL-003** Мост ByteSource для Apple-движков
  - Что: ByteSource → AVIO (MPVKit, свой движок) и pa-proxy для AVPlayer.
  - deps: PLAY-APL-001, NET-007, NET-008 · size: S · parallel: yes · веха: M5 · ref: 02 §4
  - done when: файл с SMB играет во всех трёх движках.
- [ ] **PLAY-APL-004** Flutter-плагин `pa_player_apple` (iOS, iPadOS, macOS)
  - Что: UIViewController или NSViewController поверх Flutter; PiP (AVPictureInPictureController с AVSampleBufferDisplayLayer), AirPlay, Now Playing и MPRemoteCommandCenter, AVAudioSession для фона.
  - deps: PLAY-APL-001, UI-001 · size: M · parallel: yes · веха: M5 · ref: 02 §2.8, §5.3
  - done when: на iPhone и Mac воспроизведение, PiP и управление с экрана блокировки работают.
  - Сделано частично 2026-12-01 (#471, ADR-0180): плагин `pa_player_apple` (SwiftPM, iOS и macOS) — нативный контроллер плеера, Flutter-OSD второго движка, в AlphaPlayerKit — вывод libmpv в `AVSampleBufferDisplayLayer`, PiP, Now Playing с командами экрана блокировки, `AVAudioSession`; пример с `flutter drive`-смоуком и CI-задача на симуляторе iOS и macOS. Осталось для галочки: воспроизведение, PiP и экран блокировки на настоящих iPhone и Mac.
- [ ] **PLAY-APL-005** Свой движок, шаг 1: FFmpeg → VideoToolbox → AVSampleBufferDisplayLayer (SDR)
  - Что: демуксинг FFmpeg (MKV, MP4, TS) → CMSampleBuffer → VTDecompressionSession (H.264, HEVC Main10, AV1 на A17 Pro/M3+) → AVSBDL; синхронизация через AVSampleBufferRenderSynchronizer; программный fallback.
  - deps: PLAY-APL-001, PLAY-001 · size: L · parallel: no · веха: M5 · ref: 02 §2.2 (путь Infuse), §7
  - done when: SDR-сэмплы из QA-002 воспроизводятся без рассинхрона больше 40 мс на iPhone, Mac и Apple TV.
- [ ] **PLAY-APL-006** Свой движок, шаг 2: HDR10, HLG, DV P5 и P8.1
  - Что: CMFormatDescription с `dvcC`/`dvvC`, HDR-метаданные, EDR на iOS и macOS.
  - deps: PLAY-APL-005 · size: L · parallel: no · веха: M5 · ref: 02 §2.3
  - done when: Apple TV 4K переключает телевизор в DV для P5 и P8.1 из MKV.
- [ ] **PLAY-APL-007** Свой движок, шаг 3: DV P7 → P8.1 на лету
  - Что: отбросить EL, переписать RPU через libdovi (MIT), воспроизвести как P8.1; stats честно показывает, что FEL потерян.
  - deps: PLAY-APL-006 · size: M · parallel: yes · веха: M5 · ref: 02 §2.3
  - done when: P7 MEL и FEL сэмплы воспроизводятся в DV-режиме на Apple TV.
- [ ] **PLAY-APL-008** Аудио в своём движке
  - Что: AVSampleBufferAudioRenderer; E-AC-3 JOC нативно; TrueHD и DTS-HD → FFmpeg-декод → LPCM 7.1; в stats — «TrueHD → LPCM 7.1, метаданные Atmos потеряны».
  - deps: PLAY-APL-005 · size: M · parallel: yes · веха: M5 · ref: 02 §2.4, 01 §3 п.9
  - done when: ресивер получает 7.1 LPCM от Apple TV; E-AC-3 JOC отображается как Atmos.
- [ ] **PLAY-APL-009** AFR на tvOS и macOS
  - Что: `AVDisplayManager.preferredDisplayCriteria = AVDisplayCriteria(refreshRate:formatDescription:)`, ожидание `isDisplayModeSwitchInProgress == false` перед выводом.
  - deps: PLAY-APL-006 · size: S · parallel: yes · веха: M5 · ref: 02 §2.7
  - done when: 23.976 и 25 к/с переключают режим телевизора при включённом Match Content.
- [ ] **PLAY-APL-010** Субтитры в своём движке
  - Что: оверлей libass, PGS и VobSub (CALayer) из PLAY-006, композиция с учётом PQ.
  - deps: PLAY-APL-005, PLAY-006 · size: M · parallel: yes · веха: M5 · ref: 02 §2.6
  - done when: golden-кадры совпадают с десктопным рендером.
- [ ] **PLAY-APL-011** Логика Auto и stats overlay на Apple
  - Что: выбор AVFoundation → свой движок → MPVKit по capability-матрице; заполнение модели PLAY-010 всеми тремя движками.
  - deps: PLAY-APL-002, PLAY-APL-005, PLAY-010 · size: M · parallel: yes · веха: M5 · ref: 02 §2.8
  - done when: регрессионная матрица файлов выбирает ожидаемый движок.
- [ ] **PLAY-APL-012** Матрица устройств Apple
  - Что: ручной и полуавтоматический прогон на iPhone, iPad, Mac (M-серия), Apple TV 4K (2021/2022): HDR10, DV P5/P8.1/P7, TrueHD Atmos, DTS-HD MA, AFR.
  - deps: PLAY-APL-007, PLAY-APL-008, PLAY-APL-009, QA-002 · size: M · parallel: yes · веха: M5 · ref: 02 §2.3–2.4
  - done when: результаты в `docs/dev/device-matrix.md`, блокеров нет.
- [x] **PLAY-APL-013** Своя LGPL-2.1 сборка FFmpeg и libmpv для iOS и tvOS вместо MPVKit
  - Что: xcframework FFmpeg (без `--enable-version3`) и libmpv (`-Dgpl=false`) для iOS, iOS Simulator, tvOS, tvOS Simulator и macOS из `tools/ffmpeg` (цели `ios-*`, `tvos-*` уже есть) и `tools/mpv` (расширить с macOS на iOS и tvOS, MoltenVK/libplacebo); AlphaPlayerKit переходит на неё вместо MPVKit (LGPLv3, только для разработки и CI), `scripts/check-license.sh --store` становится зелёным.
  - deps: PLAY-APL-001, PLAY-001, PLAY-002 · size: L · parallel: yes · веха: M5 · ref: 02 §3.1, ADR-0005, ADR-0035
  - done when: контрактный набор и MKV из QA-002 проходят на симуляторах iOS и tvOS с нашей сборкой; лицензионная проверка в профиле store проходит в CI. Сделано: `tools/mpv` собирает `ios-arm64`, `ios-sim-arm64`, `tvos-arm64`, `tvos-sim-arm64` (и macOS) с выводом `gpu-next` через Vulkan — статический MoltenVK 1.4.2 (релиз Khronos, по SHA-256) и glslang 16.6.0 внутри libmpv, контекст `gpu-context=moltenvk` — наш патч mpv; FFmpeg — тот же рецепт `tools/ffmpeg` (LGPL-2.1). Пакет `clients/apple/MPVLGPL` (динамические xcframework `Libmpv` и FFmpeg, `scripts/make-xcframeworks.sh`) заменил MPVKit в AlphaPlayerKit. `apple-core.yml`: `libmpv.yml` (apple_only) → `mpv-xcframeworks` (проверка `binary --store` + канарейка `--enable-version3`) → `player` (32 XCTest, в т. ч. 16 случаев контракта и MKV QA-002, на симуляторах iOS и tvOS; манифест и бинарники в профиле `--store`; канарейки MPVKit и `-GPL`) и `flutter-plugin`. Решение — ADR-0183.

### 3.11. UI — Flutter-приложение (телефон, планшет, десктоп, общие экраны)

- [x] **UI-001** Каркас Flutter-приложения
  - Что: `clients/flutter`: структура по фичам (`lib/features/<f>/`), go_router с файлом `routes.dart` у каждой фичи, state management по ADR (рекомендация — Riverpod), подключение `pa_core`, флейворы store и full (dart-define, Gradle flavors, Xcode schemes), общие состояния (пустое, skeleton, ошибка источника, ретрай).
  - deps: CORE-002 · size: M · parallel: no · веха: M0 · ref: 02 §7, 01 §4.9 п.10
  - done when: приложение собирается на 5 Flutter-платформах в обоих флейворах; widget-тест каркаса.
- [x] **UI-002** Адаптивная навигация
  - Что: телефон — tab bar «Главная · Библиотека · Twitch · Музыка · Поиск», профиль и настройки через аватар; планшет и десктоп — sidebar; TV — верхнее меню или rail (через TV-002); брейкпоинты compact < 600, medium < 1024, expanded < 1440, large.
  - deps: UI-001 · size: M · parallel: no · веха: M1 · ref: 01 §2.5–2.6, §4.3, §4.10 п.4
  - done when: golden-тесты каркаса на 4 плотностях; вкладку Twitch можно скрыть настройкой.
- [x] **UI-003** Тема из токенов и шрифты
  - Что: подключение `tokens.dart` (DSN-003), тёмная тема по умолчанию и светлая опционально, типографика по плотностям, Inter Variable с кириллицей, табличные цифры для таймкодов, поддержка масштаба текста до 200 %.
  - deps: UI-001, DSN-003, DSN-005 · size: M · parallel: yes · веха: M1 · ref: 01 §4.4–4.5
  - done when: golden-тесты в двух темах; ни одна карточка не ломается при масштабе текста 200 %. Сделано: `lib/theme/kinolune_theme.dart` берёт все цвета из `PaColorScheme`/`PaTokens` (`pa_design`, DSN-003): `buildKinoluneTheme(formFactor, brightness:)` — тёмная (по умолчанию, вид прежний: значения сверены тестом) и светлая; роли `KColors` следуют активной схеме (`KColors.use`), поправки UI-021 (третичный текст 47 %, вторичный текст над артом) выводятся из токенов; Inter Variable из `pa_design` во всех темах, табличные цифры — в стилях таймкодов (были). Литералы цвета в виджетах запрещены тестом `test/literal_colors_test.dart` (`Color(0x…)`, `Color.fromARGB/RGBO`, `Colors.*` кроме `transparent`; старые — списком по файлам, который может только уменьшаться; карточки `widgets/cards.dart` переведены на роли). `test/theme_tokens_test.dart`: golden карточек в тёмной и светлой теме при 100 % и 200 %, без переполнений на телефоне (200 %) и ТВ (130 %); экраны при 200 % — QA-009 (`test/text_scale_test.dart`). Переключателя светлой темы в настройках пока нет (решение владельца), палитра «Бордо и графит» не применена (DSN-017).
- [x] **UI-004** Онбординг
  - Что: выбор режима (только приложение / свой сервер / Plex, Jellyfin, Emby), язык, создание профиля, добавление первого источника с автообнаруженными вариантами.
  - deps: UI-002, NET-011 · size: M · parallel: yes · веха: M1 · ref: S §1 (режимы A/B/C), 01 §2.2
  - done when: integration-тест проходит онбординг с WebDAV из docker-compose.
- [x] **UI-005** Экран «Источники» и формы
  - Что: список со статусом (онлайн, последний скан, ошибки, «Пересканировать»), добавление (обнаруженные — сверху, ручные типы — ниже), формы SMB, NFS, WebDAV, SFTP, FTP, Plex, Jellyfin, Emby; выбор папок для скана, прогресс индексации, тест скорости.
  - deps: UI-002, NET-011, LIB-003 · size: M · parallel: yes · веха: M1 · ref: 01 §2.2 (добавление источника), §2.5 п.3
  - done when: widget-тесты форм; ошибки подключения выводятся понятным текстом по кодам из CORE-009.
- [x] **UI-006** Файловый браузер источника
  - Что: второй путь к контенту: источник → папки → файл → Detail или плеер; сортировка, «папки сверху», опция «показывать имена файлов».
  - deps: UI-005 · size: S · parallel: yes · веха: M1 · ref: 01 §2.1
  - done when: из браузера файлов открывается тот же Detail, что из библиотеки.
- [x] **UI-007** Главная
  - Что: общий ряд «Продолжить» (фильмы, эпизоды, Twitch-VOD; бейдж типа), Up Next, ряды категорий, «Недавно добавленные», избранное, умные полки, источники; баннер handoff «Продолжить на этом устройстве» (через SYNC).
  - deps: UI-002, LIB-009, LIB-011 · size: M · parallel: yes · веха: M1 · ref: 01 §2.2 (Home), §2.7
  - done when: golden-тесты; ряд «Продолжить» обновляется по событию без перезагрузки экрана.
- [x] **UI-008** Сетка библиотеки и контекстные меню
  - Что: постеры 2:3, комбинируемые фильтр-чипы, сортировка, алфавитный индекс, режим списка, бейджи (просмотрено, прогресс, «новое»); контекстное меню по долгому нажатию или правой кнопке (Play, «Просмотрено», избранное, плейлист, «Изменить метаданные», загрузка, удаление).
  - deps: UI-002, LIB-009 · size: M · parallel: yes · веха: M1 · ref: 01 §2.2 (Grid), §2.3, §3 п.5
  - done when: 10 000 элементов прокручиваются со скоростью 60 fps на среднем Android (профиль в QA-006).
- [x] **UI-009** Detail фильма и страницы людей
  - Что: hero-backdrop со скримом, clearlogo, метаданные, тех-бейджи без логотипов Dolby и DTS, внешние рейтинги, Play/Resume («с 1:23:45, iPhone, 5 мин назад»), выбор версии, ссылка на трейлер, актёры и съёмочная группа, extras, коллекция, техническая информация о файле; страницы людей [P1].
  - deps: UI-008, LIB-010 · size: M · parallel: yes · веха: M1 · ref: 01 §2.2 (Detail), §4.5 (бейджи)
  - done when: golden-тесты на 4 плотностях; начальный фокус на Play/Resume.
- [x] **UI-010** Detail сериала, сезоны и эпизоды
  - Что: табы сезонов (включая Specials), эпизоды 16:9 с прогрессом, Hide Spoilers (размытие описаний и кадров непросмотренных), выбор порядка эпизодов (DisplayPreference), кнопка «Resume S2E5».
  - deps: UI-009 · size: M · parallel: yes · веха: M1 · ref: 01 §2.2, §1.4 (Hide Spoilers), 03 §4.2 [6]
  - done when: при смене порядка с TMDB на AniDB эпизоды перестраиваются (тест на фикстуре).
- [x] **UI-011** Поиск
  - Что: группы результатов (фильмы, сериалы, эпизоды, люди, коллекции, стримеры, музыка), история поиска, голосовой ввод [P2].
  - deps: UI-002, LIB-008 · size: S · parallel: yes · веха: M1 · ref: 01 §1.5
  - done when: результаты появляются меньше чем за 100 мс после ввода на 50 000 элементах.
- [x] **UI-012** Инбокс «Нужна проверка» и «Исправить матч»
  - Что: карточки с уверенностью и альтернативами, «Почему?» (топ-сигналы), поиск по всем провайдерам, вставка ID или URL (TMDB, TVDB, AniDB, MAL, Shikimori), применение ко всей группе и создание правила папки.
  - deps: UI-009, META-016, META-017 · size: M · parallel: yes · веха: M2 · ref: 03 §4.6, 01 §1.5
  - done when: integration-тест: исправление применяется к 24 эпизодам и создаёт FolderRule.
- [x] **UI-013** OSD плеера
  - Что: Flutter-оверлей поверх нативной поверхности (по ADR-0008 и 0009): scrubber с trickplay и маркерами глав, «осталось» и «закончится в», треки, скорость (удержание — 2×), зум, пропуск ±N, Skip Intro, карточка Next Up, панель stats; жесты на мобильных (двойной тап, яркость и громкость, pinch); автоскрытие через 4 с.
  - deps: UI-001, PLAY-003, PLAY-009 · size: L · parallel: no · веха: M1 · ref: 01 §2.2 (OSD), §2.3, §4.7
  - done when: widget-тесты на mock-движке; на Android и десктопе OSD работает поверх реального видео.
- [x] **UI-014** Панели дорожек и субтитров
  - Что: аудио, субтитры, видео — выбор, загрузка из OpenSubtitles, задержки, стиль субтитров; на TV — верхняя панель с вкладками.
  - deps: UI-013, PLAY-004, PLAY-007, PLAY-008 · size: M · parallel: yes · веха: M1 · ref: 01 §2.2 (OSD), §3 п.7
  - done when: выбор дорожки сохраняется для серии и применяется к следующему эпизоду.
- [x] **UI-015** Профили и родительский контроль
  - Что: выбор профиля при запуске (опционально), аватары, PIN-пад, детский профиль (белый список, лимит рейтинга, скрытие арта, скрытие Twitch), App Lock и Search Lock.
  - deps: UI-002, LIB-012 · size: M · parallel: yes · веха: M1 · ref: 01 §1.5 (родительский контроль), §2.5 п.2, §3 п.2, п.6
  - done when: integration-тест: детский профиль не может открыть настройки без PIN.
- [x] **UI-016** Настройки и «О программе»
  - Что: разделы General, Sync, Metadata, Collections, Playback, Audio, Language, Parental, Twitch, Music, Server, «Состояние», «О программе»; в «О программе» — лицензии (cargo-about, flutter licenses, SwiftPM), атрибуция TMDB (логотип и фраза), Twitch и MusicBrainz; донат-ссылки только во full-флейворе.
  - deps: UI-002, CORE-013 · size: M · parallel: yes · веха: M1 · ref: 01 §1.4, S §4
  - done when: тест: в store-флейворе на экране «О программе» нет донат-ссылок.
- [x] **UI-017** Экран «Состояние» (диагностика)
  - Что: логи, экспорт отчёта, тест скорости до источника, версии ядра и движков, crash-отчёты (opt-in, отправка вручную).
  - deps: UI-016, CORE-008, PLAY-010 · size: S · parallel: yes · веха: M1 · ref: 01 §2.5 п.4, §3 п.3
  - done when: отчёт экспортируется в один клик на всех платформах.
- [x] **UI-018** Экран загрузок [P1]
  - Что: очередь pa-jobs (прогресс, пауза, отмена), офлайн-копии, занятое место, автоочистка.
  - deps: UI-002, CORE-011, NET-019 · size: M · parallel: yes · веха: M4 · ref: 01 §2.6 (Downloads), 04 §1.9
  - done when: widget-тесты; прогресс обновляется по событиям. Сделано (ADR-0123): прогресс из `core_events` (CORE-009) без перечитывания списка, задачи Twitch в общей очереди игнорируются; «Очередь» с «Приостановить все» / «Продолжить все», «Офлайн-копии», карточка «Место» (полоса загрузки / другие файлы / свободно, «Мало места»), автоочистка «через 7 дней» по умолчанию и «Удалить просмотренное»; одна колонка на телефоне, список и боковая панель на компьютере и ТВ (фокус пульта); вход «Загрузки» в боковой панели и на «Главной» телефона. Тесты — `app/test/downloads_screen_test.dart`, скриншоты — `docs/screenshots/progress/ui-018/`.
- [x] **UI-019** Pairing по QR и коду
  - Что: добавление источника, сервера или настроек на TV с телефона или десктопа в той же LAN (без облака); ввод текста на TV с телефона.
  - deps: UI-002, SYNC-005 · size: M · parallel: yes · веха: M3 · ref: 01 §3 п.12, S §2
  - done when: пароль SMB, введённый на телефоне, попадает на Android TV и сохраняется в SecretStore TV, а не в логи и не в sync-журнал.
- [x] **UI-020** Локализация ru и en
  - Что: gen-l10n (ARB), ключи с префиксом фичи, плюрализация для ru (one, few, many), форматы дат и чисел; CI-проверка отсутствующих ключей; псевдолокализация.
  - deps: UI-001 · size: M · parallel: yes · веха: M1 · ref: CLAUDE.md (язык), 01 §4.4
  - done when: CI падает на непереведённом ключе; длинные русские строки не обрезаются в golden-тестах.
- [x] **UI-023** Исправить баги со скриншотов дизайна 2026-11-14
  - Что: (1) плеер на телефоне в портрете — нижняя панель управления переполняется на 150 px; (2) на телефоне нижняя навигация подсвечивает «Главная» на экране настроек; (3) страница лицензий (showLicensePage) пустая — проверить регистрацию LicenseRegistry; (4) перевести строки `pa_player` (OSD, мини-плеер, «Сейчас играет») через собственный API строк пакета с ru/en.
  - deps: UI-020 · size: M · parallel: yes · веха: M1 · ref: docs/dev/release-0.1-contract.md
  - done when: layout-тест плеера в портрете на телефоне без overflow; навигация подсвечивает активный раздел; лицензии видны; RU-скриншоты плеера на русском.
- [x] **UI-024** Приложение на Rust-ядре: медиатека, сканер, поиск, прогресс через `pa_core`
  - Что: заменить Dart `pa_library` v0 в приложении на Rust-ядро через `pa_core` (FRB): pa-library (схема v1, импорт v0 — LIB-015), pa-scanner, парсер+индекс тайтлов, поиск FTS5, прогресс/«Продолжить»/Up Next, музыка. Dart-пакет остаётся адаптером за тем же интерфейсом `Library`.
  - deps: CORE-002, LIB-003, LIB-008, LIB-011, META-007 · size: L · parallel: no · веха: M2 · ref: docs/dev/release-0.1-contract.md
  - done when: приложение на Linux и Android работает целиком на Rust-ядре; тесты приложения зелёные; старая база v0 импортируется.
- [x] **UI-021** Доступность
  - Что: Semantics для TalkBack, VoiceOver, Narrator и Orca; порядок фокуса клавиатурой; контраст; Reduce Motion (кроссфейд вместо переходов).
  - deps: UI-002 · size: M · parallel: yes · веха: M1 · ref: 01 §1.5 (VoiceOver/TalkBack — P0), §4.7
  - done when: аудит QA-009 без блокеров на ключевых экранах.
- [ ] **UI-022** Особенности платформ
  - Что: десктоп — меню-бар macOS, нативные заголовки окон (Windows 11, GNOME, KDE), один экземпляр, deep links `kinolune://` (было `projectalpha://`; продукт переименован, ADR-0011); мобильные — sidebar на iPad, Android share target, iOS Files и web-upload [P1], виджеты [P2].
  - deps: UI-002 · size: M · parallel: yes · веха: M1 · ref: 01 §2.3–2.4, §4.10 п.3, ADR-0117
  - done when: чек-лист на каждой платформе пройден. Сделано (ADR-0117): ссылки `kinolune://item|play|channel|twitch/vod|search` и файлы аргументами на всех платформах (Android — на телефонах тоже; Windows — установщик, Linux — `.desktop`, macOS — `Info.plist`); один экземпляр с передачей аргументов (Windows `WM_COPYDATA`, Linux D-Bus `GApplication`, macOS LaunchServices); меню-бар macOS (Kinolune · Файл · Вид · Воспроизведение · Окно · Справка); тёмный системный заголовок Windows, GTK-шапка в GNOME и системная рамка в KDE; iPad — адаптивная оболочка UI-002; share target Android — UI-035; на Windows и Linux сочетания меню с Ctrl (Ctrl+1…7, Ctrl+F, Ctrl+,, Ctrl+O; DESK-18). Widget-тесты ссылок, передачи аргументов и меню; Linux: один экземпляр, ссылки второго запуска и GTK-шапка проверены под Xvfb с D-Bus; macOS: сборка и смоук в CI, строка меню видна на скриншоте; Windows: смоук CI передаёт ссылку второму запуску и проверяет регистрацию схемы установщиком. Осталось проверить на устройствах (каталог DESK-11…16, MAC-01…14, LINK-01…05): macOS, Windows 11, GNOME и KDE, Android; iOS Files, web-upload и виджеты вынесены в UI-038…UI-040.
- [x] **UI-025** Личные медиа: своя медиатека без распознавания
  - Что: отдельная вкладка «Личные медиа» во всех флейворах (решение владельца 2026-11-15: вместо раздела 18+ — общий раздел для своих видео: домашние, фоновые, любые). Контент попадает так: (1) при добавлении источника или папки выбирается тип содержимого «Фильмы и сериалы» / «Музыка» / «Личные медиа»; файлы источника с типом «Личные медиа» не распознаются и не уходят в TMDB; (2) элемент основной медиатеки можно перенести в личные медиа и обратно. Внутри — несколько личных библиотек (создаёт пользователь, у каждой свой набор источников и папок), у каждой замок на выбор: нет, PIN, пароль (сложнее PIN, Argon2id в ядре). Категории, теги и оценки 1–5 из LIB-022 с фильтром и сортировкой; превью-кадры вместо постеров. Элементы закрытых библиотек не попадают в «Продолжить», Watch Next, Top Shelf, поиск, рекомендации и уведомления, пока библиотека закрыта; превью скрываются в переключателе приложений.
  - deps: LIB-022, UI-015 · size: L · parallel: yes · веха: M3 · ref: запрос и решение владельца 2026-11-15, ADR-0055, ADR-0059
  - done when: core- и widget-тесты: файлы источника с типом «Личные медиа» не распознаются и не запрашивают TMDB; закрытая библиотека и её элементы недоступны ни через какой API без PIN или пароля и не появляются в общих рядах; перенос элемента туда и обратно работает.
- [x] **UI-026** Внутренние баннеры уведомлений
  - Что: баннер поверх любого экрана (как входящий звонок на Apple TV): новый релиз или серия, «смотрят на другом устройстве», загрузка готова, канал Twitch в эфире, доступно обновление; очередь, автоскрытие, фокус пультом без перехвата; на Android TV и десктопе — тот же компонент.
  - deps: UI-024 · size: M · parallel: yes · веха: M3 · ref: запрос владельца 2026-11-15
  - done when: widget-тесты очереди и фокуса; скриншоты на телефоне, десктопе и Android TV.
- [x] **UI-027** Ввод текста на ТВ с телефона
  - Что: когда на телевизоре (Android TV, tvOS, Big Picture) открыто поле ввода — поиск, адрес и пароль источника, PIN, вход в сервис, — ТВ рассылает запрос ввода сопряжённым устройствам через `pa-sync` (LAN, сквозное шифрование); на телефоне с открытым приложением экран ввода открывается сам, в фоне — локальное уведомление «Ввести с телефона»; набранный текст уходит на ТВ по мере ввода, пароли — только запечатанными; ТВ показывает, с какого устройства идёт ввод, и пульт продолжает работать. Без своих серверов: если приложение на телефоне выгружено системой, уведомление не придёт (на Android — опциональная фоновая служба или UnifiedPush через сервер пользователя (SRV); на iOS — только пока приложение открыто или недавно свёрнуто); это фиксируется в ADR.
  - deps: SYNC-003 · size: M · parallel: yes · веха: M3 · ref: запрос владельца 2026-11-15
  - done when: тест двух экземпляров: запрос ввода с «ТВ» открывает ввод на «телефоне», текст и пароль доходят, отмена на ТВ закрывает ввод на телефоне; скриншоты на эмуляторах Android TV и телефона.

- [x] **UI-028** Простое добавление сетевой папки SMB
  - Что: мастер «сервер → вход → выбор папки» вместо полей «Общая папка» и «Папка внутри»: серверы из поиска в сети (NET-020) или любой вставленный адрес (`192.168.1.10`, `\\server\share\dir`, `smb://…`, `server/share/dir`, путь как на диске); вход по имени и паролю или гостем с проверкой сразу; список общих папок сервера (srvsvc NetShareEnum через libsmb2, без служебных `IPC$`, `C$`, `ADMIN$`, `print$`) и обзор папок с кнопкой «Использовать эту папку»; если пользователь ввёл путь, ядро само подбирает общую папку (`[homes]` по имени пользователя, общая папка с именем из пути) и проверяет кандидатов; понятные ошибки: сервер недоступен, неверный логин или пароль, нет такой общей папки (со списком доступных), нет папки внутри, нет доступа. Та же кнопка «Выбрать папку» в форме изменения, «Проверить связь» у сломанного источника предлагает исправление. Дополнительные параметры (версия SMB, подпись, шифрование, домен) — свёрнуты.
  - deps: NET-020, LIB-018 · size: M · parallel: yes · веха: M3 · ref: запрос владельца 2026-11-15 (ошибка в alpha.7 на macOS)
  - done when: тесты ядра против Samba в Docker (`[homes]`, своя общая папка внутри домашней, гостевая, недоступная): список общих папок, автоподбор `home` + `<user>/smb_shared/torrents/downloads`, каждый вид ошибки; widget-тесты мастера на телефоне, десктопе и ТВ с пультом; скриншоты шагов.
- [x] **UI-029** SMB на Windows и «Назад» в мастере добавления источника
  - Что: на Windows (alpha.9) SMB не подключался ни к одному серверу — шаг «Вход» всегда показывал «Сервер не отвечает»; «Назад» со второго шага на первый превращал окно в серый прямоугольник. Найти и исправить причины, сырые ошибки libsmb2 — в журнал pa-log и в «Подробнее»; на Windows поиск в сети объясняет, что делать, если ничего не найдено (брандмауэр, ввод адреса).
  - deps: UI-028, PKG-020 · size: S · parallel: yes · веха: M3 · ref: ошибка владельца в alpha.9 (Windows x64)
  - done when: на раннере `windows-*` живой тест против SMB-сервера Windows (локальный пользователь и общая папка): список общих папок, обзор папки, чтение байтов, ошибки неверного пароля и отсутствующей общей папки; widget-тест «вперёд-назад» по шагам на десктопе, телефоне и ТВ.
- [x] **UI-030** SMB: вход, когда сервер не отдаёт список общих папок
  - Что: у владельца Samba обрывает запрос списка ресурсов (`ShareEnum`, errno 32), хотя вход проходит; мастер SMB останавливался на шаге входа (macOS). Теперь при такой ошибке (кроме неверного пароля) предлагается домашняя папка пользователя (`[homes]`), если она открывается; автоопределение пути работает по-прежнему.
  - deps: UI-028 · size: S · parallel: yes · веха: M3 · ref: отчёт владельца 2026-11-16, ADR-0092
  - done when: тесты pa-sources зелёные; у владельца мастер доходит до выбора папки.
- [x] **UI-031** SMB: сервер не показывает общие папки — ввести имя самому
  - Что: у владельца Samba без `[homes]` (общие папки `[shared]`, принтеры) обрывает `ShareEnum` (errno 32), вход при этом проходит; запасной вариант UI-030 (домашняя папка) не помогал, и шаг входа показывал «Сервер не отвечает». Ядро отличает «вход прошёл, список не дали» (метка `share list refused`: `IPC$` закрыт или запрос списка оборван уже после входа) от неверного пароля и недоступного сервера. Мастер переходит к шагу 3 с понятным сообщением и полем «Имя общей папки» (подсказка: как в адресе `\\сервер\имя` или в настройках NAS; можно вставить адрес целиком). До этого ядро пробует введённый путь, затем домашнюю папку и частые имена (`shared`, `share`, `public`, `media`, `video`, `Multimedia`) — не больше 14 общих папок, предлагаются только открывшиеся, в каждой ищется хвост введённого пути (`shared` + `torrents/downloads` для `/home/<user>/smb_shared/torrents/downloads`).
  - deps: UI-028, UI-030 · size: S · parallel: yes · веха: M3 · ref: отчёт владельца 2026-11-17, ADR-0092
  - done when: тест ядра против Samba в Docker с закрытым списком и без `[homes]` (вход, неверный пароль, недоступный сервер, подбор `shared`, путь с диска); unit-тест классификации оборванного `ShareEnum` в pa-vfs-smb; widget-тесты ввода имени на десктопе, телефоне и ТВ; скриншоты.
- [x] **UI-032** Личные медиа: превью-кадры вместо плиток
  - Что: у видео личной библиотеки — кадр из самого файла (около 10 % длительности) вместо цветной плитки UI-025: извлечение одного кадра через LGPL FFmpeg ядра (как trickplay PLAY-009, но один кадр), кэш в каталоге приложения с ключом по отпечатку, только пока библиотека открыта; кадры закрытой библиотеки не читаются и не показываются, кэш не попадает в общий кэш картинок и стирается вместе с библиотекой.
  - deps: UI-025, PLAY-009 · size: M · parallel: yes · веха: M3 · ref: UI-025, ADR-0098 (личные медиа)
  - done when: тест ядра: кадр создаётся для открытой библиотеки и отказ для закрытой; widget-тест плитки с кадром; скриншоты.
- [x] **UI-033** Личные медиа: продолжение просмотра внутри библиотеки
  - Что: позиция просмотра личных видео (нераспознанных — по ключу `file:`), ряд «Продолжить» внутри открытой личной библиотеки; без общих рядов, Watch Next, Top Shelf и без синхронизации на другие устройства (или только по явному выбору — решение владельца).
  - deps: UI-025 · size: S · parallel: yes · веха: M3 · ref: UI-025, ADR-0098 (личные медиа)
  - done when: тесты ядра: позиция сохраняется и читается только в открытой библиотеке, не попадает в общий «Продолжить» и в исходящие операции синхронизации; widget-тест ряда.
- [x] **UI-034** Личные медиа: без выбора типа, «Перенести в Личное» у папки, отметка в списке источников
  - Что: без выбора типа содержимого (решение владельца 2026-11-17, ADR-0099: тип определяется сам, LIB-025); «Личное» — не тип источника, а действие у папки в обзоре источника: «Перенести в Личное» / «Вернуть в медиатеку»; добавление папки в личную библиотеку через обзор папок источника вместо ввода пути; источник `personal` помечен в списке источников; источник, который уже синхронизировался и стал личным, удаляется на других устройствах (новые операции `source.*` для личных источников ядро уже не пишет).
  - deps: UI-025, UI-028 · size: S · parallel: yes · веха: M3 · ref: UI-025, ADR-0098 (личные медиа)
  - done when: widget-тесты: в мастере SMB и формах нет выбора типа; папка, перенесённая в «Личное» из обзора, не распознаётся (отметка записана до первого скана); тест pa-sources: источник, ставший личным, уходит с других устройств.

- [x] **UI-035** Файлы как в Nextcloud: загрузка с телефона, перенос, папки
  - Что: в «Личном» и в любом источнике, куда можно писать (NET-023), — файловый вид: загрузить с телефона (выбор из галереи и файлов, «Поделиться → Kinolune» на Android и iOS, несколько файлов сразу, фоновая загрузка с прогрессом и докачкой), создать папку, переименовать, переместить («Переместить в…», на десктопе — перетаскиванием), копировать, удалить в корзину и восстановить; «Личное хранилище» выбирается само (первый источник с записью, иначе папка приложения на устройстве), сменить можно в настройках. Загруженное в «Личное» сразу попадает в открытую личную библиотеку без распознавания; загруженное в другие папки распознаётся как обычно (LIB-025). Автозагрузка новых видео с камеры телефона — опционально [P2].
  - deps: NET-023, UI-025 · size: L · parallel: yes · веха: M3 · ref: ADR-0099, ADR-0098, UI-022 (share target)
  - done when: widget-тесты файлового вида (загрузка, папка, перенос, корзина, конфликт имён); на эмуляторе Android загрузка 3 видео из галереи через «Поделиться» доходит до SMB стенда и появляется в «Личном»; скриншоты телефона и десктопа.

- [ ] **UI-036** Трейлеры: видео-баннер в карточке, на весь экран по «вверх» на пульте
  - Что: решение владельца 2026-11-17 (ADR-0100). Где берём трейлер, по порядку: свой файл рядом с фильмом (`-trailer`, папка `Trailers/`, extras LIB-005), трейлер с медиасервера (Jellyfin/Emby/Plex), TMDB `videos` (YouTube, Vimeo): официальный встроенный плеер `youtube-nocookie.com` (IFrame API) во WebView. Ролики не скачиваем и не вытаскиваем поток (условия YouTube); на tvOS, где нет WebView, — свой файл/сервер или открыть приложение YouTube по ссылке; нет трейлера — медленный «живой» фон из кадров backdrop. Выбор ролика: язык интерфейса → язык оригинала → английский; тип Trailer > Teaser > Clip; официальный канал. Поведение: открыли карточку фильма или сериала — сверху вместо статичного фона через ~1,5 с без звука играет трейлер (повтор, тихое затемнение в конце); на телевизоре фокус стоит на «Смотреть», «вверх» с ряда кнопок открывает трейлер на весь экран со звуком, «Назад» возвращает в карточку на то же место; на телефоне и десктопе — нажатие на баннер или кнопка «Трейлер». Пауза баннера при уходе фокуса/прокрутке, при сворачивании, в режиме энергосбережения и на мобильной сети (настройка «Трейлеры: всегда / только Wi-Fi / никогда»); «уменьшить движение» в системе — без автопревью. Приватность: запросов к YouTube нет, пока карточка не открыта; в настройках можно выключить интернет-трейлеры совсем.
  - deps: META-027, UI-009, UI-010, TV-002 · size: M · parallel: yes · веха: M3 · ref: ADR-0100, DSN-019
  - done when: тест ядра выбора ролика (язык, тип, приоритет своего файла); widget-тесты баннера (автопревью, пауза, «вверх» → полный экран → «Назад» на то же место, режим «никогда»); на эмуляторе Android TV трейлер TMDB играет в баннере и на весь экран; трейлер находится для ≥ 80 % фильмов тестового корпуса; бюджет производительности QA-006 на TV.
  - Продолжение (запрос владельца 2026-11-25): трейлер сам никогда не уводит из приложения. (1) Убрать запасной путь «открыть в приложении YouTube / в браузере» по кнопке «Трейлер» (ADR-0106 для Linux и Windows, ADR-0100 для tvOS): где встроенного плеера нет, онлайн-ролик не предлагается — остаются свой файл, сервер или «живой» фон; Linux и Windows получают встроенный плеер в UI-054 (WebView из TWI-029). (2) Автоматическая навигация WebView за пределы страницы плеера (конечная заставка, редиректы) отклоняется; переход по логотипу YouTube и «Смотреть на YouTube» — только по явному нажатию пользователя, во внешнем браузере, как требуют YouTube API Services Developer Policies (сверить и записать вывод в `docs/legal/providers.md`); плеер не скрываем и не перекрываем. (3) Когда ролик закончился (IFrame `onStateChange` = ENDED, у media_kit — `completed`), полноэкранный трейлер закрывается сам до конечной заставки и возвращает в карточку на то же место, как «Назад»; баннер дальше играет по кругу без звука. (4) Ролик нельзя встроить или он недоступен (ошибки IFrame 100/101/150) — молча берём следующего кандидата `pa-trailers`; кандидатов нет — «живой» фон, кнопка «Трейлер» скрыта. (5) Сверить минимальный размер рамки с YouTube RMF (200×200 px; сейчас порог 108 px высоты), вывод — в `docs/legal/providers.md`; изменения ADR-0100/0106 — новым ADR. Done when: widget-тесты — конец ролика возвращает в карточку с тем же фокусом и прокруткой; ошибка 150 переключает на следующего кандидата; навигация без жеста пользователя отклоняется; кнопка «Трейлер» нигде не вызывает `launchUrl`.
  - Сделано частично 2026-11-17 (#231): крейт `pa-trailers` (свой файл → сервер → TMDB; язык, тип, официальный канал; тесты ядра), баннер с автопревью, полноэкранный режим по «вверх», настройка «Трейлеры», widget-тесты. Осталось для галочки: эмулятор Android TV с трейлером TMDB в баннере и на весь экран, доля ≥ 80 % по корпусу (нужен ключ TMDB), бюджет QA-006 на ТВ; пункты «Продолжения» 2026-11-25.
- [ ] **UI-054** Онлайн-трейлер внутри приложения на Linux, Windows и Kinolune OS
  - Что: запрос владельца 2026-11-25 («не должен перекидывать на сторонний сервис»). Сейчас (ADR-0106) на Linux и Windows в баннере только «живой» фон, а кнопка «Трейлер» открывает YouTube в браузере. WebView на этих системах уже есть — TWI-029 (ADR-0144: WebView2 через `webview_windows`, системный WebKitGTK через `dlopen`). Переиспользовать этот слой для страницы официального плеера `youtube-nocookie.com` (IFrame API) с теми же правилами, что на Android и macOS, и с продолжением UI-036 (автовозврат, замена неэмбедящегося ролика). Новых зависимостей и движков не добавлять. Нет веб-движка в системе — поведение как без WebView (онлайн-ролик не предлагается), приложение не падает. Решение ADR-0106 в части «открыть в браузере» заменить новым ADR.
  - deps: UI-036, TWI-029 · size: S · parallel: yes · веха: M10 · ref: ADR-0100, ADR-0106, ADR-0144, запрос владельца 2026-11-25
  - done when: на Windows 11, Linux (Flatpak и .deb) и в ISO Kinolune OS (QEMU) ролик TMDB играет в баннере без звука и на весь экран со звуком; Esc, «Назад» и конец ролика возвращают в карточку на то же место; без WebKitGTK приложение запускается, онлайн-трейлер не предлагается; тест выбора пути трейлера по платформам; новых зависимостей в `cargo deny`/`pubspec.lock` нет; скриншоты обеих ОС.
- [x] **UI-037** Просмотренность на кадрах серий и постерах: резкая и размытая части
  - Что: решение владельца 2026-11-17 (ADR-0100). Серия (кадр 16:9) и фильм в рядах «Продолжить» и на карточке (кадр/backdrop 16:9): **начато** — просмотренная доля слева резкая, остальное справа размыто и чуть затемнено, по границе тонкая светлая черта, значок «◐» и «ещё 23 мин»; **просмотрено** — кадр целиком резкий, слегка приглушён, значок «✓»; **не смотрели** — чистый кадр с точкой акцентного цвета; ближайшая непросмотренная серия — рамка и подпись «Далее»; с Hide Spoilers (UI-010) кадры будущих серий размыты целиком с номером поверх. Постер фильма 2:3 в сетке — постер не размываем (на нём название): тонкая полоса прогресса снизу и тот же значок; постер сериала — счётчик непросмотренных серий или «✓», когда всё просмотрено. Пороги «начато/просмотрено» — из LIB-011. Не только размытие: полоса и время для слабого зрения и скринридера (семантика «просмотрено 40 %»). Производительность: размытая копия готовится один раз на уменьшенной картинке и кэшируется (LIB-013), без живого blur на каждом кадре TV.
  - deps: LIB-011, LIB-013, UI-010 · size: M · parallel: yes · веха: M3 · ref: ADR-0100, DSN-021
  - done when: golden-тесты четырёх состояний серии и двух состояний постера (светлая и тёмная тема, en_XA); widget-тест: позиция 40 % делит кадр на 40/60; семантика для скринридера; прокрутка ряда из 30 серий на TV в бюджете QA-006; скриншоты.

- [ ] **UI-038** iOS и iPadOS: раннер Flutter-приложения, Files и ссылки
  - Что: `clients/flutter/app/ios` (`flutter create --platforms=ios`), сборка `flutter build ios --no-codesign` в CI для обоих флейворов; `Info.plist`: `UIFileSharingEnabled` и `LSSupportsOpeningDocumentsInPlace` (папка приложения видна в «Файлах»), `CFBundleDocumentTypes` для видео и аудио («Открыть в Kinolune» передаёт файл как аргумент, ADR-0117), `CFBundleURLTypes` для `kinolune://`; ссылки и файлы — в канал `app.kinolune/links` (как macOS). Sidebar iPad — оболочка UI-002 (альбомная — боковое меню, портретная — узкая панель).
  - deps: UI-022, PLAY-APL-013 · size: M · parallel: yes · веха: M5 · ref: ADR-0117
  - done when: сборка без подписи в CI; в симуляторе iOS и iPadOS папка Kinolune видна в «Файлах», `xcrun simctl openurl booted kinolune://search?q=…` открывает поиск, файл из «Файлов» играет; скриншоты iPad в обеих ориентациях.
- [ ] **UI-039** Загрузка файлов через браузер (web-upload) [P1]
  - Что: «Загрузить с компьютера» в «Личном»: приложение на телефоне или планшете поднимает в LAN страницу загрузки по одноразовому коду (QR), файлы идут в ту же очередь загрузок, что UI-035; сервер работает, только пока открыт экран, без доступа к остальному.
  - deps: UI-035, UI-038 · size: M · parallel: yes · веха: M5 · ref: ADR-0117, 01 §1.5
  - done when: тест сервера (код, лимит размера, остановка с экраном); с ноутбука в той же сети видео загружается на эмулятор Android и в симулятор iOS и появляется в «Личном».
- [ ] **UI-040** Виджеты «Продолжить просмотр» [P2]
  - Что: виджет домашнего экрана с рядом «Продолжить» (как Watch Next PLAY-AND-009): iOS — WidgetKit с App Group (нужна подпись, PKG-012), Android — App Widget; нажатие — ссылка `kinolune://play/<id>`; при блокировке приложения или PIN профиля виджет пуст.
  - deps: UI-038, PKG-012, PLAY-AND-009 · size: M · parallel: yes · веха: M5 · ref: ADR-0117
  - done when: на эмуляторе Android и в симуляторе iOS виджет показывает начатые фильмы и открывает воспроизведение; пустеет при блокировке.
- [x] **UI-041** Настройки: обычные и расширенные
  - Что: запрос владельца 2026-11-19 — обычному человеку ничего не нужно настраивать, кто хочет — получает всё. Сейчас 17 разделов и ~70 пунктов на одном экране. **Обычные** (по умолчанию, ≤ 7 пунктов): «Медиатека» (источники: добавить, убрать, статус), «Профили и родительский контроль», «Язык» (интерфейс, аудио и субтитры по умолчанию), «Устройства» (кто в семье, синхронизация — только статус), «Загрузки» (папка и место), «Обновления и о программе». **Расширенные** — переключатель внизу «Показать расширенные настройки» (запоминается): метаданные и ключи провайдеров, правила папок, хранилище и кэш, сеть и буфер, декодер и движок плеера, стиль субтитров и OpenSubtitles, трейлеры, Twitch, выбор папки синхронизации, личные медиа, диагностика и журнал, бета-канал. Правила: у каждого пункта разумное значение по умолчанию, выбранное автоматически; ни один сценарий из каталога проверок не требует расширенных настроек; поиск по настройкам находит и расширенные; настройки, нужные «по месту», — в самом экране (размер субтитров — в меню плеера, тип содержимого — в карточке источника); на ТВ — та же схема с пультом.
  - deps: UI-017 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19
  - done when: widget-тесты: на свежей установке видно ≤ 7 обычных разделов, расширенные скрыты и появляются переключателем, поиск находит расширенный пункт; тест-сценарии каталога (QA-014) проходят без расширенных настроек; скриншоты телефон, компьютер, ТВ.
- [x] **UI-042** Первый запуск в три шага
  - Что: запрос владельца 2026-11-19. Приложение само ищет в сети NAS/общие папки, Plex, Jellyfin, Emby и DLNA (NET-009/010/018) и показывает «Нашли: …» с кнопкой «Добавить» в одно нажатие; плюс «Папка на этом устройстве» и «Ввести адрес». Вопросов про тип содержимого нет — он определяется сам (ADR-0099). Пока сканируется, главная уже заполняется. Пропустить можно; вернуться — из «Медиатеки».
  - deps: NET-010, NET-018, UI-018 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19
  - done when: widget-тест: свежая установка → найденный сервер → «Добавить» → главная заполняется без единого вопроса; скриншоты телефон, компьютер, ТВ.
- [x] **UI-043** Тихое распознавание
  - Что: запрос владельца 2026-11-19. При высокой уверенности ничего не спрашивать; сомнительное — маленький значок на карточке и одна строка на главной («3 фильма стоит проверить»), а не отдельный инбокс в навигации; исправление — из карточки (UI-012).
  - deps: UI-012 · size: S · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19
  - done when: widget-тесты: уверенные совпадения без значка и уведомлений; сомнительные — значок и строка на главной, исправление из карточки убирает их.
- [x] **UI-044** Понятные ошибки и «Всё ли в порядке»
  - Что: запрос владельца 2026-11-19. Все ошибки, видимые человеку, — по стабильным кодам (CORE-009) человеческим языком с одной кнопкой «Исправить» (например «NAS не пускает — проверьте пароль» → форма входа); экран «Всё ли в порядке» (источники, место, синхронизация, обновления) с зелёным/жёлтым/красным статусом; без кодов вида 0xC000006D на виду (они — в «Подробнее» и отчёте UI-017).
  - deps: CORE-009, UI-017 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19
  - done when: тест покрытия: у каждого кода ошибки из `pa_runtime::error_codes` есть текст ru/en и действие; widget-тесты экрана статусов. Сделано: `app/lib/errors/` — текст ru/en и одно действие «Исправить» (форма источника, источники, загрузки, настройки, устройства, обновления, отчёт; «Повторить» для повтора) по каждому общему коду ядра, коды доменов сводятся к общим, незнакомый код → общий текст и отчёт; код и сообщение ядра — только под «Подробнее». Ошибки источников, ошибка плеера (BUG-003: код под «Подробнее») и сообщения диагностики, профилей и проверки распознавания показываются по коду. Экран «Всё ли в порядке» (`diagnostics/health_screen.dart`) — строка в базовом разделе «Обновления и о программе» (UI-041); источники, место, синхронизация, обновления зелёным/жёлтым/красным (серый — не настроено), внизу переход на «Состояние» (UI-017). Тесты — `app/test/friendly_errors_test.dart` (покрытие кодов читает `error_code.rs`), `app/test/health_screen_test.dart`; каталог — SET-110…113, SRC-131, PLAY-108.
- [x] **UI-045** Общий и голосовой поиск
  - Что: запрос владельца 2026-11-19. Один поиск по фильмам, сериалам, музыке, аудиокнигам, личным медиа и Twitch с группами результатов; на ТВ — голосовой ввод (Android TV: распознавание речи системы; tvOS: Siri-диктовка) и ввод с телефона (UI-027); недавние запросы.
  - deps: UI-008, UI-027 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19
  - done when: widget-тесты групп и фокуса на ТВ; голосовой ввод проверен на эмуляторе Android TV. Сделано: «Поиск» спрашивает несколько источников сразу (`UnifiedSearch`, ADR-0150): индекс ядра (фильмы, сериалы, эпизоды, треки — с фильтрами профиля), исполнители и альбомы из музыкального индекса, аудиокниги, личные медиа только из открытых сейчас библиотек (запертая не опрашивается вовсе) и каналы Twitch (через 0,3 с, только при видимых «Стримах»); группы по порядку с «Все» и страницей всех результатов; история — своя у каждого профиля, очищается. ТВ: кнопки «Голосом» (системное распознавание через `RecognizerIntent`, канал `app.kinolune/voice`, без разрешения на микрофон) и «Ввести с телефона» (UI-027) справа от поля; десктоп: Ctrl/⌘+K и «/» открывают поиск с курсором в поле. Widget-тесты групп, «Все», запертых личных медиа, истории по профилям, фокуса на ТВ и сочетаний клавиш — `test/unified_search_test.dart`; проверка голоса на эмуляторе Android TV — в вечернем прогоне. tvOS (Siri-диктовка) — продолжение в задачах tvOS: её клавиатура уже с микрофоном.
- [x] **UI-046** Новое устройство по QR — главный способ
  - Что: запрос владельца 2026-11-19. При первом запуске на ТВ/новом устройстве — QR «Перенести настройки с телефона»: телефон из той же семьи передаёт источники (с паролями через SecretStore, E2E), профили и настройки одним наведением камеры (на базе UI-019 и SYNC-005).
  - deps: UI-019, SYNC-005, UI-042 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19
  - done when: тест: новое устройство после сканирования QR получает источники, профили и пароли и играет фильм без ручного ввода; пароли не попадают в логи и журнал синхронизации. Сделано: ADR-0150; новое устройство показывает QR `kinolune://setup?…` и 6 цифр, телефон открывает приглашение с этим кодом (семья создаётся сама), после `pair.welcome` по тому же соединению идёт пакет с источниками и паролями и настройками, запечатанный ключом семьи (`pa_sync::setup`, `pa_sources::setup`); профили с хэшем PIN — синхронизацией SYNC-009, первый профиль нового устройства не затирает профиль телефона; тесты `pa-catalog/tests/new_device_setup.rs` (пароль только в хранилище секретов ТВ, нет в журнале, outbox, файлах и логах) и `app/test/new_device_setup_test.dart` (ТВ-фокус, перенос с телефона по QR и по коду); живой прогон «играет фильм» — SYNC-35 каталога.
- [x] **UI-047** Режим «просто смотреть»
  - Что: запрос владельца 2026-11-19. Режим профиля для детей и пожилых: крупные карточки, только «Продолжить», избранное и «Ещё серию», без настроек и меню; выход — PIN взрослого профиля.
  - deps: UI-015 · size: S · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19
  - done when: widget-тесты: в режиме нет настроек и меню, выход только по PIN; скриншоты телефон и ТВ.
- [ ] **UI-048** Баннер «Найден диск» на всех устройствах
  - Что: запрос владельца 2026-11-19, ADR-0139. Вставили диск в привод сервера или компьютера — на телефоне, ТВ и компьютере семьи всплывает баннер (UI-026) с обложкой и названием: **«Смотреть»** (PLAY-020) / «Не сейчас»; «Скопировать» появится, только если LEGAL-011 и владелец разрешат копирование (LIB-026); для защищённого диска без лицензии — «Этот диск защищён — воспроизведение пока недоступно» без кнопки.
  - deps: PLAY-020, UI-026 · size: S · parallel: yes · веха: M14 · ref: запрос владельца 2026-11-19, ADR-0139
  - done when: widget-тесты баннера (незащищённый Blu-ray/DVD → «Смотреть», защищённый, аудио-CD) на телефоне, ТВ (фокус пультом) и компьютере; скриншоты.
- [x] **UI-049** Отметить просмотренные серии
  - Что: запрос владельца 2026-11-20. Сейчас «Просмотрено» и «Отметить непросмотренным» есть только в меню карточки в сетке медиатеки; на странице сериала (UI-010) отдельную серию отметить нельзя. Нужно: у каждой серии — отметка «Просмотрено»/«Не просмотрено» по долгому нажатию, правой кнопке, OK на пульте и кнопке «⋯»; «Отметить все предыдущие как просмотренные» (для тех, кто начал смотреть в другом месте); весь сезон и весь сериал одним действием из меню сезона/сериала; после массовой отметки — сообщение с «Отменить» (UI-035). Отметка сразу обновляет вид кадров (UI-037), «Далее» и Up Next (LIB-011), счётчик непросмотренных на постере, уходит в синхронизацию (SYNC-007) и на сервер Jellyfin/Emby/Plex, если серия оттуда. Ядро: массовая отметка одной транзакцией (`mark_watched`/`mark_unwatched` для списка элементов), без отдельного запроса на каждую серию.
  - deps: UI-010, UI-037, LIB-011 · size: S · parallel: yes · веха: M3 · ref: запрос владельца 2026-11-20
  - done when: тест ядра на массовую отметку и откат; widget-тесты: отметка серии, «все предыдущие», сезон целиком, «Отменить», фокус пультом на ТВ; строки `docs/qa/test-catalog.md` добавлены; скриншоты телефон, компьютер и ТВ в `docs/screenshots/progress/ui-049/`. Сделано: ядро — `Catalog::set_watched_many` / `restore_watch_marks` (одна транзакция; запись прогресса в `pa_library` открывает savepoint, поэтому вкладывается), каждая отметка уходит в синхронизацию; FRB `CoreLibrary::set_watched_many` / `restore_watch_marks`, Dart `LibraryWatchMarks.setWatchedMany` / `restoreWatchMarks`. Страница сериала: меню серии (долгое нажатие, правая кнопка, удержание OK, «⋯») с «Просмотрено» / «Не просмотрено» / «Отметить все предыдущие как просмотренные», меню чипа сезона и кнопка «Ещё» (сезон и весь сериал), после массовой отметки — «Отменить» с возвратом отметок и позиций; серверные серии отмечаются и в Jellyfin/Emby/Plex (`episode_marks.dart`). Тесты: `pa-catalog/tests/bulk_watch_marks.rs`, `app/test/episode_marks_test.dart`; каталог — CARD-40…CARD-44. Скриншоты — в вечерний прогон.
- [x] **UI-052** Украинский язык интерфейса
  - Что: решение владельца 2026-11-24: Kinolune — украинский продукт, украинский — полноправный язык интерфейса наравне с английским и русским. `app_uk.arb` с переводом каждого ключа (украинские формы множественного числа one/few/many/other, плейсхолдеры как в английском), украинские строки плеера (`pa_player`); язык системы `uk` → интерфейс на украинском; «Українська» в выборе языка в настройках и в первом запуске; язык метаданных TMDB `uk-UA` при украинском интерфейсе; украинский в метаданных платформ (Android `values-uk`, `CFBundleLocalizations` на macOS, `.desktop` на Linux). Пользовательская документация (`docs/user/`) на украинском — отдельной задачей позже.
  - deps: UI-020 · size: M · parallel: yes · веха: M3 · ref: решение владельца 2026-11-24, UI-020
  - done when: тест: каждый ключ `app_en.arb` есть в `app_uk.arb` с теми же плейсхолдерами, украинские множественные формы на месте, в переводе нет букв ы/э/ё/ъ; «Українська» в выборе языка; widget-тест главной на украинском; раскладка экранов на украинском без переполнения (телефон, компьютер, ТВ). Сделано: `app_uk.arb` (1941 ключ), `PaPlayerStrings.uk` и украинские панели дорожек, «Українська» в настройках и онбординге, `uk-UA` для метаданных, `values-uk` (уведомление загрузок), `CFBundleLocalizations` (en, ru, uk), `Comment[uk]` в `.desktop`; тесты `test/l10n_uk_test.dart`, `packages/pa_player/test/l10n_uk_test.dart`, украинский в `test/l10n_layout_test.dart`. Не сделано: украинская пользовательская документация и строки поиска субтитров (`subtitle_search.dart`, ждёт PLAY-016) — следующими задачами.
- [x] **UI-053** Индикатор доступности и предупреждение о синхронизации
  - Что: запрос владельца 2026-11-24. По статусам NET-024: точка у каждого источника и сервера (списки источников, «Синхронизация», сервер в настройках), строка «Нет доступа к NAS с 14:05» с причиной и одним действием (повторить, ввести пароль, изменить адрес — UI-030); если недоступен то, через что идёт синхронизация (хаб, папка, сервер, сосед кластера) — плашка «Синхронизация через NAS на паузе: 12 изменений ждут на этом устройстве и уйдут сами, когда он появится» с временем последней успешной синхронизации по каждому каналу; баннер (UI-026) только при переходе в «недоступен» дольше 2 мин, не чаще раза в час на источник; на ТВ — фокусируемо. Экран «Состояние» в расширенных настройках: все источники и каналы синхронизации, история, RTT, очередь outbox.
  - deps: NET-024, UI-026 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-24
  - done when: widget-тесты (телефон, компьютер, ТВ) всех статусов ru/en/uk; тест: остановленная папка синхронизации даёт плашку с числом ждущих изменений, после возврата плашка уходит и счётчик обнуляется; баннер не повторяется чаще раза в час. Сделано: точка и строка статуса с причиной простыми словами и одним действием («Повторить», «Ввести пароль», «Изменить адрес» — форма источника) в «Источниках», в списке источников настроек, у папки синхронизации и у серверов в расширенных настройках («Подключения»); у «нет доступа» свои слова; плашка «Синхронизация через … на паузе: N изменений ждут…» с последней синхронизацией по каждому каналу в «Устройствах», «Источниках» и настройках (число — `FolderSyncState.pending` для папки, новая очередь LAN `CoreSync::outbox_pending` для устройств, хаба и сервера); баннер UI-026 только после 2 мин недоступности того, что в этом запуске работало, не чаще раза в час на источник, без устройств семьи; экран «Состояние подключений» (статусы, отклик, последний ответ, каналы и очередь, история); на ТВ всё фокусируемо; строки ru/en/uk и псевдолокаль; тесты `test/availability_indicator_test.dart`.

- [ ] **UI-050** Пульт в «островке» iPhone (Dynamic Island и Live Activity)
  - Что: запрос владельца 2026-11-23. Когда фильм или серия идёт на другом устройстве в сети (телевизор, приставка, компьютер — сессия SYNC-003), iPhone показывает пульт в Dynamic Island и на экране блокировки (Live Activity), не открывая приложение. Референс (временно, чужой скриншот — удалить после задачи): [`docs/design/references/island-remote-reference.jpg`](design/references/island-remote-reference.jpg). Раскладка развёрнутого пульта:
    - шапка: значок и имя устройства, на котором играет («Big TV»), справа — значки «домой» (главный экран Kinolune на ТВ), «развернуть» (открыть полный экран управления в приложении) и выбор устройства;
    - постер, название и серия («S1:E1 · название серии», длинное — с многоточием);
    - шкала прогресса с прошедшим временем слева и остатком справа («12:52 … −25:14»), перемотка по шкале;
    - кнопки «назад» (перемотка), «пауза / играть», «вперёд»;
    - круглый D-pad: вверх, вниз, влево, вправо и OK в центре — навигация по интерфейсу на ТВ (тот же фокус, что у пульта ТВ, TV-002);
    - столбик справа: громкость +, «Назад», громкость −.
    Компактный вид в островке — постер и состояние (играет / пауза), минимальный — значок; развёрнутый — по долгому нажатию. Кнопки — App Intents (`LiveActivityIntent`, iOS 17+), команды идут в сессию SYNC-003 по LAN со сквозным шифрованием (`pa-sync`); на ТВ D-pad и «Назад» попадают в обычную навигацию с фокусом, громкость — громкость плеера Kinolune (системную меняет только Android TV, где это разрешено). Ограничение iOS, которое нужно учесть: пока приложение в фоне, Live Activity обновляется надёжно только push-уведомлениями ActivityKit — локально состояние обновляется, пока приложение активно или выполняет команду; полноценные фоновые обновления — через облако (SUB-031). Dynamic Island есть на iPhone 14 Pro и новее, на остальных — Live Activity на экране блокировки.
  - deps: UI-038, SYNC-003, TV-002 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-23, SYNC-003, UI-027, EXT-002
  - done when: в симуляторе и на iPhone с Dynamic Island: фильм на Android TV (эмулятор) или Big Picture управляется из островка — пауза, перемотка, D-pad, «Назад», громкость; на экране блокировки — тот же пульт; строки в `docs/qa/test-catalog.md`; референс-скриншот удалён из репозитория и из `REUSE.toml`.

- [ ] **UI-051** Пульт в «островке» MacBook (вырез экрана и строка меню)
  - Что: запрос владельца 2026-11-23. Тот же пульт, что UI-050 (раскладка и референс — там), на Mac: компактная «капсула» вокруг выреза экрана (MacBook с вырезом), которая при наведении или клике раскрывается вниз в панель пульта: устройство, постер, название и серия, шкала с временем, «назад / пауза / вперёд», D-pad с OK, громкость + / «Назад» / громкость −, значки «домой», «развернуть», выбор устройства. На Mac без выреза — та же панель из значка в строке меню (по центру сверху или от значка). Панель — нативная (`NSPanel` поверх всех окон, без фокуса у основного окна), работает и когда главное окно Kinolune закрыто (приложение остаётся в строке меню, UI-022); горячие клавиши пульта — по желанию. Команды — в сессию SYNC-003 по LAN, как у UI-050; облако — SUB-031.
  - deps: SYNC-003, UI-022, TV-002 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-23, UI-050
  - done when: на MacBook с вырезом и на Mac без выреза: фильм на другом устройстве управляется из панели (пауза, перемотка, D-pad, «Назад», громкость); панель не крадёт фокус у других приложений; строки в `docs/qa/test-catalog.md`; скриншоты.
- [x] **UI-055** Серии сезона одной строкой: стрелки на компьютере, свайп на телефоне, пульт на ТВ
  - Что: запрос владельца 2026-11-25. Серии сезона идут одним горизонтальным рядом карточек 16:9 под вкладками сезонов и уходят за край экрана. Ряд заменяет сетку на компьютере и ТВ и список на телефоне из BUG-019. Чтобы не повторить BUG-019, ряд ленивый (`ListView.builder`, сезоны в 1000+ серий).
    - **Компьютер:** круглые кнопки ‹ › по краям ряда — видны при наведении и всегда при работе с клавиатуры, листают на ширину видимой части, у начала и конца ряда скрываются. Ряд листают перетаскивание мышью, Shift+колесо и горизонтальный жест тачпада. Обычное колесо над рядом крутит страницу и не застревает. Тонкая полоса прокрутки при наведении.
    - **Телефон и планшет:** свайп с инерцией и доводкой до карточки.
    - **ТВ:** ←/→ переводят фокус на соседнюю серию, ряд едет за фокусом (фокус не дальше второй карточки от края), удержание ускоряет; ↑ — к вкладкам сезонов, ↓ — к следующему блоку.
    - При открытии ряд сам стоит на серии «Далее» (UI-037), иначе на первой.
    - Сезон длиннее 50 серий: над рядом чипы диапазонов «1–50», «51–100»… для прыжка; кнопка «Все серии» открывает прежнюю сетку или список BUG-019 отдельным экраном.
    - В ряду работают отметки UI-049 (меню, долгое нажатие, OK) и Hide Spoilers.
  - deps: UI-010, BUG-019, UI-037, UI-049 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25, BUG-019
  - done when: `show_detail_scroll_test.dart` переписан под ряд и зелёный. Сезон из 200 серий: последняя серия достижима и открывает плеер на телефоне (свайп), на компьютере (кнопка ›, Shift+колесо, тачпад, перетаскивание, клавиши) и на ТВ (D-pad); фокус пульта держит выбранную серию в кадре. Вертикальное колесо над рядом прокручивает страницу. Ряд открывается на «Далее». Чип «151–200» прыгает к 151-й серии. В сезоне из 1000 серий строятся только видимые карточки. «Все серии» открывает сетку. Скриншоты телефона, компьютера и ТВ. Сделано: серии сезона — один ленивый ряд `ListView.builder` карточек одной ширины (`lib/screens/episode_row.dart`): место любой серии в ряду известно без её постройки, строятся только карточки в кадре и по две за краями. Компьютер: круглые ‹ › (`show-episode-row-back`/`-forward`) при наведении мыши и при работе с клавиатуры листают на ширину видимой части и скрываются у концов; перетаскивание мышью, горизонтальный жест тачпада, Shift+колесо (свой обработчик для вертикального колеса с Shift и встроенный — для горизонтального, так что верно и под Wayland, где Shift ось не меняет); обычное колесо уходит странице; тонкая полоса прокрутки при наведении. Телефон и планшет: свайп с инерцией и доводкой до карточки. Клавиатура и пульт: ←/→ — соседняя серия, ряд держит рядом с фокусом по карточке с каждой стороны, удержание ускоряет (1 → 2 → 4 карточки), Home/End — концы, ↑ — чип диапазона или вкладка сезона, ↓ — следующий блок. Ряд открывается на «Далее» (UI-037; на телефоне — первой карточкой, иначе второй) и переезжает к новой «Далее» после просмотра. Сезон длиннее 50 серий — чипы «1–50», «51–100»… (`show-range-*`, номера серий), выбран чип части в кадре. «Все серии» (`show-all-episodes`) в строке сезона открывает прежнюю сетку/список BUG-019 отдельным экраном «Сериал · Сезон N». Отметки UI-049 и Hide Spoilers в ряду работают. ru/en/uk. Тесты `test/show_detail_scroll_test.dart` переписаны под ряд: 200 серий — свайп (телефон, планшет), ›, Shift+колесо (оба вида), тачпад, перетаскивание, клавиши с удержанием и End (компьютер), D-pad с проверкой соседей в кадре и ↑ к чипу/вкладке (ТВ), последняя серия открывает плеер; вертикальное колесо над рядом крутит страницу; «Далее» на телефоне, компьютере и ТВ; чип «151–200»; 1000 серий — меньше 16 построенных карточек; «Все серии» — сетка, где последняя серия достижима на всех форм-факторах; 30-я вкладка сезона. [Скриншоты](screenshots/progress/ui-055/).
- [x] **UI-056** Общая длительность и «осталось» у сериала, сезона и фильма
  - Что: запрос владельца 2026-11-25. Сейчас у фильма на странице уже есть длительность и «осталось N мин» (UI-009; сумма частей — BUG-021). У сериала — только «N серий», «осталось» есть только у отдельной серии. Нужно:
    - страница сериала — «3 сезона · 30 серий · всего 21 ч 40 мин · осталось 12 ч 5 мин»;
    - вкладка или заголовок сезона — «10 серий · 7 ч 10 мин · осталось 2 ч 30 мин»;
    - всё досмотрено — «просмотрено» вместо остатка;
    - фильм — та же формула «всего … · осталось …» на странице и в «Продолжить просмотр».
    Правила:
    - считаем только серии, которые есть в медиатеке;
    - спецвыпуски (сезон 0) входят только в свой сезон, не в итог сериала;
    - «осталось» = непросмотренные серии целиком + недосмотренная часть начатых (пороги LIB-011);
    - длительность серии — как в BUG-021 (`play_duration!`, версия по умолчанию); если файл не пробовали — длительность из метаданных со знаком «≈»;
    - от 100 ч показываем только часы;
    - считает ядро одним запросом в `pa-catalog`, без перебора серий в Dart; пересчёт после просмотра и после отметок UI-049;
    - формат ru/en/uk с формами множественного числа.
  - deps: BUG-021, LIB-011, UI-010, UI-049 · size: S · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25
  - done when: тест ядра на сумму и остаток по сериалу и сезону (начатая серия, просмотренная, серия без длительности → «≈», спецвыпуски отдельно, серия из частей); widget-тесты страниц сериала и фильма на ru/en/uk; после «Отметить сезон просмотренным» остаток пересчитывается без перезахода; запрос для сериала из 1000 серий ≤ 50 мс; скриншоты. Сделано: ядро считает сериал и сезоны одним запросом (`pa-catalog` `runtime.rs`, `ShowEpisodes.runtime` через FRB): длительность файла из списка серий (`play_duration!`, части складываются), без пробы — из метаданных с «≈», остаток по порогам LIB-011, спецвыпуски только в своём сезоне, сезоны — в выбранном порядке серий; шапка сериала «всего … · осталось …», строка сезона под чипами (`show-runtime-season`), «просмотрено» после отметок UI-049 без перезахода; начатый фильм — та же формула на странице и в «Продолжить просмотр»; ru/en/uk; тесты `tests/runtime_totals.rs` (в т. ч. 1000 серий) и `test/runtime_totals_test.dart` (десктоп и телефон).
- [x] **UI-057** Онгоинги: когда выйдет следующая серия
  - Что: запрос владельца 2026-11-25 (п. 5). Для идущих сериалов и аниме на странице сериала — дата выхода следующей серии («Серия 8 — чт, 4 дек»), для аниме — обратный отсчёт до часа. В конце ряда серий (UI-055) — карточка невышедшей серии без кадра (без спойлера), не открывается. На постере в медиатеке — метка «Новая серия в чт», у законченных — «Сериал завершён». Данные: TMDB `next_episode_to_air` и `status`, для аниме — AniList `nextAiringEpisode`, запасной — Shikimori (исключение ADR-0142). Время — в часовом поясе устройства. Обновление при открытии страницы и раз в сутки в фоне; офлайн — последнее значение с пометкой. Появился файл серии — карточка заменяется настоящей серией.
  - deps: META-027, UI-010, UI-055 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25, ADR-0142
  - done when: тесты ядра на синтетических ответах TMDB и AniList: идёт, на перерыве, завершён, дата в прошлом, нет данных, офлайн; widget-тесты страницы сериала и карточки невышедшей серии на телефоне, компьютере и ТВ (ru/en/uk): карточка не открывается, фокус пульта показывает дату. Скриншоты в `docs/screenshots/progress/ui-057/`. Сделано: ядро — таблица `work_airing` и `pa-catalog::airing` (TMDB `next_episode_to_air`/`status`, у аниме AniList `nextAiringEpisode`, запасной Shikimori, затем TMDB), обновление при открытии страницы и раз в сутки в фоне, без сети — прежнее значение с пометкой; core-тесты на синтетических ответах (идёт, перерыв, завершён, дата в прошлом, нет данных, офлайн, файл серии заменяет карточку). Приложение — строка «Серия N — …» (у аниме с обратным отсчётом), карточка невышедшей серии в конце ряда UI-055 (не открывается, фокус пульта показывает дату), метки на постере «Новая серия в …»/«Сериал завершён»; widget-тесты `show_airing_test.dart` на телефоне, компьютере и ТВ в ru/en/uk. Живая проверка релизной Linux-сборки под Wayland (sway) с идущим аниме: строка, карточка и метка на постере видны.
- [ ] **UI-058** Первый запуск: «У меня ещё нет сервера» — как поставить серверную часть
  - Что: запрос владельца 2026-11-26. Если при первом запуске (UI-042) в сети ничего не нашлось, или по кнопке «Как настроить сервер?» — короткий тур на 3–5 экранов с выбором способа: (1) общая папка SMB на компьютере или NAS (Windows, macOS, Linux, роутер); (2) наш дистрибутив Kinolune OS на мини-ПК (скачать ISO, записать на флешку, установить — DIST-034, DIST-033); (3) сервер Kinolune в Docker или бинарником (DOC-006); (4) уже есть Plex, Jellyfin или Emby. В каждом — 3–6 шагов «для чайника»: картинка, одна мысль на шаг, команда с кнопкой «Скопировать», ссылки «Подробно на сайте» и «Смотреть видео» (DOC-011, COMM-010), в конце «Проверить» — приложение само ищет сервер (NET-009) и предлагает добавить. Тексты и команды — из одного источника с сайтом, чтобы не расходились. ru/en/uk. Делать ближе к 100 % прогресса, к публикации в сторах (план на далёкое будущее).
  - deps: UI-042, DOC-011 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-26
  - done when: widget-тесты тура на телефоне, компьютере и ТВ (ru/en/uk): выбор способа, копирование команды, переход по ссылкам, «Проверить» находит фейковый сервер; ссылки ведут на существующие страницы сайта (проверка ссылок в CI).
- [x] **UI-060** Фокус клавиатуры и пульта в длинных ленивых списках
  - Что: найдено в UI-021 и QA-009 — Tab входит в ленивый ряд с видимой карточки; после круга по длинной подстранице («Стиль субтитров») «Назад» вверху выгружен и Tab до него не доходит (Shift+Tab и Esc работают); первый Tab в «Настройках» остаётся на области страницы; на ТВ «Вверх» с первой строки не возвращает в верхнее меню.
  - deps: UI-021 · size: S · parallel: yes · веха: M1 · ref: `docs/qa/ui-021-a11y-audit.md`, `docs/qa/qa-009-a11y-l10n-audit.md`
  - done when: `test/a11y_focus_test.dart` проходит без поправок на ленивые списки; поведение «Вверх» на ТВ согласовано с дизайном ТВ. Сделано: `KeepFocusVisible` — когда Tab приводит фокус снаружи в список или ряд, прокрученный от начала, список прыгает к началу (Shift+Tab — к концу) и фокус встаёт на первый (последний) видимый элемент в порядке чтения, вложенные ряды — так же; поэтому «Назад» длинной подстраницы достижим после круга, а ряд серий Tab входит с первой серии. На ТВ «Вверх» с первого ряда страницы (выше нет фокусируемого) — на вкладку текущего раздела в верхнем меню, страница прокручивается к началу (как панель вкладок tvOS; правило в `01-product-ux-design.md` §4.2). Баннер главной: кроссфейд без ключа на переходе — быстрый проход A → B → A больше не даёт «Duplicate keys». Тест `a11y_focus_test.dart` без поправок: круг возвращается ровно к началу, фокус нигде не остаётся на области страницы (первый Tab в «Настройках»), Shift+Tab без исключения для прокрученных рядов, новый тест прокрученного ряда серий, ТВ ↑ в меню. QA: TV-14, DESK-17.
- [x] **UI-061** Крупный шрифт 200 % на остальных экранах
  - Что: продолжение QA-009 — `test/text_scale_test.dart` покрывает ключевые экраны; добавить диалоги и формы источников, профили и PIN, загрузки, личные медиа, аудиокниги, плеер и чат Twitch, «Сейчас играет» в альбомной ориентации, и исправить переполнения.
  - deps: QA-009 · size: M · parallel: yes · веха: M1 · ref: `docs/qa/qa-009-a11y-l10n-audit.md`
  - done when: тест крупного шрифта (ru и en; телефон, планшет, десктоп, ТВ 130 %) проходит на всех перечисленных экранах в обоих флейворах.
  - Сделано 2026-12-01: `test/text_scale_test.dart` дополнен экранами — формы WebDAV, SMB, SFTP и «Папка на этом устройстве», «Изменить источник», «Удалить источник?», тест скорости; «Кто смотрит?», PIN профиля, App Lock, PIN родителя перед настройками, «Профили» и редактор детского профиля; «Загрузки»; «Личное» (список, PIN библиотеки, библиотека, действия с видео); аудиокниги (список, книга, плеер, главы); плеер Twitch с чатом; «Сейчас играет», видеоплеер, плеер книги и Twitch ещё и на телефоне и планшете в альбомной ориентации — 340 проверок, ru и en, оба флейвора. Исправлено: строка времени плеера книги на 200 % переносится, а не вылезает; плеер книги в альбомной ориентации прокручивается (переполнение на 345 px); «Сейчас играет» на телефоне в альбомной ориентации — обложка слева, название и кнопки справа; в плеере Twitch на крупном шрифте действия — только значки, чтобы не съедать название канала; заголовки AppBar и диалогов были не Inter, а системным шрифтом (стили темы без семейства). Каталог: NAV-24.
- [x] **UI-062** Тактильная отдача на телефонах
  - Что: запрос владельца 2026-12-01. Один сервис `Haptics` (пакет `pa_haptics`) с семантическими событиями вместо разрозненных `HapticFeedback`: нажатие кнопки и карточки, переключатель вкл./выкл., выбор варианта, тик пикера (буквы A–Z), смена раздела, свайп, долгое нажатие, pull-to-refresh, успех, предупреждение, ошибка, тики перемотки и главы, пуск и пауза. Для каждого события — свой подобранный рисунок: на Android `VibrationEffect.Composition` с примитивами (API 30+, если устройство их умеет), иначе предустановленные эффекты (API 29), иначе `HapticFeedbackConstants`; на iPhone — Taptic Engine через Core Haptics (рисунки с интенсивностью и резкостью) и `UIFeedbackGenerator`; на компьютере и ТВ — ничего. Настройка «Тактильная отдача» (на телефонах включена по умолчанию) и «Сила отдачи» (слабая, средняя, сильная); системные выключатели уважаются (Android «Виброотклик при касании», iOS «Системная тактильная отдача»), при «Уменьшить движение» декоративные события (смена раздела, свайп, тики перемотки, карточки) молчат. iOS-часть — в плагине и заработает, когда появится iOS-раннер (PLAY-APL-004).
  - deps: UI-016 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-12-01, ADR-0181 (тактильная отдача)
  - done when: тесты с фейковым бэкендом: какое событие срабатывает на какое действие (карточка, кнопка, переключатель, выбор, буква A–Z, смена раздела, свайп в очереди, долгое нажатие, успех/предупреждение/ошибка, перемотка и главы, пуск/пауза), выключатель и сила в настройках, «Уменьшить движение», компьютер и ТВ молчат; widget-тест настройки на телефоне (ru/en/uk) и её отсутствия на компьютере и ТВ; Kotlin-часть собирается в APK, и на **эмуляторе Android** (не на телефоне) приложение открывается, нажатия, переключатель и смена раздела вызывают `Vibrator` без ошибок (журнал `dumpsys vibrator_manager`), при выключенном системном «Виброотклик при касании» вибраций нет; оба флейвора проходят полный набор тестов.

  - Сделано 2026-12-01: плагин `clients/flutter/packages/pa_haptics` — сервис `Haptics` с 17 событиями (`HapticEvent`), бэкенды канал/пустой/фейковый; Android (Kotlin) — композиции примитивов с запасными путями до `HapticFeedbackConstants`, `USAGE_TOUCH`, системный «Виброотклик при касании»; iOS (Swift, SPM и podspec) — `UIFeedbackGenerator` и паттерны Core Haptics, подключится с iOS-раннером. Отклик подключён к `KFocusable` (кнопки, карточки, долгое нажатие), переключателям и выбору в настройках, полосе A–Z, нижним вкладкам, свайпу в очереди музыки, «Скопировать ссылку», удалению с «Отменить», экрану ошибки, чату Twitch и плееру (пуск/пауза, 2×, тики перемотки и главы); прямых `HapticFeedback` больше нет. Настройка «Тактильная отдача» и «Сила отдачи» (только телефон, ru/en/uk), «Уменьшить движение» глушит декоративные события. ADR-0181, строки каталога SET-162…SET-168. Тесты: `pa_haptics/test/haptics_test.dart`, `pa_player/test/haptics_test.dart`, `app/test/haptics_test.dart`; полный набор в обоих флейворах. Эмулятор Android 14 (свой AVD и adb-сервер без USB): вибрации идут через `Vibrator` (app-op `VIBRATE`), при выключенном системном виброотклике и при выключенной настройке их нет, скриншот `docs/screenshots/progress/ui-062/`. Не проверено: iPhone (нет iOS-раннера), ощущения на реальном телефоне; pull-to-refresh-экранов в приложении пока нет (событие `refresh` готово).
- [x] **UI-059** Linux: дерево доступности для Orca
  - Что: найдено в QA-009 на релизной сборке под Wayland — встраивание Flutter для Linux отдаёт тексты в AT-SPI с ролью «панель» (Orca говорит «панель» вместо текста), а узлы, появившиеся позже (панель с QR-кодом на первом шаге онбординга), ставит в конец списка детей: Orca читает их не на своём месте, хотя в дереве семантики Flutter порядок верный (`test/new_device_setup_test.dart`). Воспроизвести на минимальном примере, сообщить в Flutter, обойти в приложении, если можно (например, держать узел в дереве с начала).
  - deps: QA-009 · size: S · parallel: yes · веха: M1 · ref: `docs/qa/qa-009-a11y-l10n-audit.md`
  - done when: issue в flutter/flutter со ссылкой; дерево AT-SPI первого шага в порядке экрана или обход описан в аудите.
  - Issue в Flutter: https://github.com/flutter/flutter/issues/197773 (подан 2026-12-02); обход в приложении — `StableSemanticsSlot`.
- [ ] **UI-063** Меню по долгому нажатию на карточку: превью, размытый фон, вибро-отдача (как на iPhone)
  - Что: запрос владельца 2026-12-01 (референс — контекстное меню «Фото» в iOS). Развитие простого меню UI-008. **Жест:** долгое нажатие на карточку фильма/сериала/серии (телефон, планшет), правая кнопка или долгое нажатие на тачпаде (компьютер), долгое OK или кнопка «Меню» пульта (ТВ). **Вид:** карточка «поднимается» и увеличивается в живое превью (постер или кадр, название, год, прогресс, для сериала — «Продолжить S2·E5»), остальной экран плавно **размывается и затемняется** (blur ≈ 20, затемнение ≈ 30 %, 200–250 мс, пружинная анимация), под превью — панель меню в «жидком стекле» (palette-v2); закрытие — тап мимо, свайп вниз, «Назад». **Вибро-отдача** (UI-062): отчётливый «тап» при открытии, лёгкие тики при переходе между пунктами, отдельный рисунок для удаления. **Пункты** (скрываются, если неприменимы):
    - быстрый ряд сверху (иконки с подписями): **Смотреть / Продолжить**, **Трейлер**, **В избранное**, **Поделиться**;
    - просмотр: **Отметить просмотренным / непросмотренным**; для сериала — **Продолжить S·E**, **Отметить сезон / до этой серии** (UI-049); **Скрыть из «Продолжить просмотр»**;
    - организация: **Добавить в ›** (подборка, плейлист, категория, тег — LIB-022), **Оценить ›** (звёзды), **Скрыть спойлеры** для сериала;
    - на других устройствах: **Скачать на это устройство** (офлайн, NET-019), **Открыть на другом устройстве ›** (семья устройств, ТВ, handoff — SYNC-003);
    - подробности: **Подробнее** (страница), **Перейти к сериалу / сезону**, **Похожие**, **Актёры и съёмочная группа**;
    - изменить: **Изменение информации ›** — исправить совпадение (META), изменить метаданные, сменить обложку/фон, озвучка и субтитры по умолчанию, **Не распознавать**;
    - файл: **Информация о файле** (контейнер, кодеки, HDR/DV, размер, источник), **Показать в источнике**, **Скопировать ссылку** (`kinolune://`);
    - внизу красным: **Удалить из медиатеки** / **Удалить файл** (в корзину источника, NET-023; с подтверждением и «Отменить»).
    Ограничения: детский профиль — без удаления и изменения; источник только для чтения — без удаления файла; Twitch-записи и присланное — свой набор (Удалить запись, Открыть на Twitch). Доступность: пункты читаются экранным чтецом, всё доступно с клавиатуры и пульта (QA-009). Компоненты — общие, чтобы такое же меню получили серии, музыка и карточки Twitch.
  - deps: UI-008, DSN-024, DSN-025 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-12-01 (вибро-отдача — UI-062, PR #474)
  - done when: widget-тесты на телефоне, планшете, компьютере и ТВ (ru/en/uk): долгое нажатие открывает превью с размытым фоном и меню, нужные пункты для фильма, сериала, серии, детского профиля и источника только для чтения, удаление с подтверждением и «Отменить», закрытие тапом мимо, свайпом и «Назад»; событие вибро-отдачи на открытие и выбор (фейковый Haptics); золотые снимки меню; живая проверка на эмуляторе Android и (когда будет iOS-сборка) на iPhone.
  - План 2026-12-02 (задел редизайна): меню строится на примитивах ядра — стекло DSN-024 и движение DSN-025 (размытый фон, «приподнятое» превью, пружина), вибро-отдача UI-062; зависимость от DSN-017 снята, вид v2 потом меняется токенами. Карточки Twitch-эфира получают то же меню (открыть эфир, страница канала, фоллов, уведомления, «Открыть на Twitch»).
  - Сделано частично 2026-12-03 (#573, #585): общий компонент `long_press_menu.dart` (превью, размытие и затемнение, панель `PaGlass`, движение `PaMotion`, закрытие тапом мимо, свайпом, «Назад», Esc; вибро-отдача; клавиатура и пульт), меню фильма или сериала и меню эфира Twitch; widget-тесты на телефоне, планшете, компьютере и ТВ (ru/en/uk), золотые снимки. Осталось для галочки: пункты без API ядра (удаление из медиатеки и файла, «Трейлер», «Поделиться», «Оценить», «Информация о файле» и др.), меню серии на главной, карточки музыки и записей Twitch, живая проверка на эмуляторе Android и iPhone.
- [x] **UI-064** Понятный статус «Устройство не в семье» у синхронизации через папку и «Аккаунт AniDB» своего сервера
  - Что: два небольших продолжения в интерфейсе. (1) С BUG-040 папка синхронизации переносит только подписанные операции членов семьи устройств; устройство без семьи получает статус `unpaired`. Вместо общей «ошибки» приложение пишет «Устройство не в семье — синхронизация через папку выключена» и даёт кнопку «Подключить к семье» (открывает подключение к семье устройств) — в «Устройства → Папка синхронизации» и в «Состояние». (2) В «Настройки → Сервер → <сервер>» раздел «Аккаунт AniDB» для API своего сервера SRV-024 (`GET/PUT/DELETE /api/v1/anidb`): вход логином и паролем AniDB (пароль хранится только на сервере, уходит только по HTTPS), имя аккаунта, итог последнего прохода (сколько файлов, подтверждено, исправлено, неизвестно, пауза AniDB, ошибка), «Выйти из AniDB».
  - deps: SRV-024 · size: S · parallel: yes · веха: M10 · ref: BUG-040 (PR #542; строка задачи — в PR #539), PR #540 (SRV-024)
  - done when: widget-тесты (ru/en/uk, оба флейвора): статус `unpaired` показывает понятный текст и кнопку «Подключить к семье», которая открывает подключение; раздел «Аккаунт AniDB» — вход, статус с итогом прохода, ошибка (неверный вход, не HTTPS), выход; тесты клиента ядра на тела запросов и ответы `/api/v1/anidb`; строки каталога проверок. Сделано: статус папки `unpaired` (BUG-040) — `FolderSyncError.unpaired`; в «Устройствах» строка «Устройство не в семье — синхронизация через папку выключена» с пояснением (не красная ошибка) и «Подключить к семье» (`devices-folder-pair`: прокрутка к «Присоединиться» и фокус в поле кода; после входа в семью папка синхронизируется сразу); в «Состоянии» — жёлтая строка с той же кнопкой, открывает «Устройства». `pa-remote` `anidb_status`/`set_anidb`/`remove_anidb` (пароль — только по HTTPS или на свою машину; сервер без AniDB → `None`), `CoreServerAdmin.anidb_status/set_anidb/remove_anidb` (FRB), `ServerSession.anidb/setAnidb/removeAnidb`; раздел «Аккаунт AniDB» (`lib/screens/server_anidb_section.dart`) под папками в «Настройки → Сервер → <сервер>»: вход, «Вход выполнен: …», итог последнего прохода (файлы, подтверждено, исправлено, нет в AniDB, пауза AniDB, ошибка, непросмотренные исправления), «Выйти из AniDB» с подтверждением, HTTP без шифрования, старый сервер; ru/en/uk (ключи `ui064*`); тесты `test/folder_sync_unpaired_test.dart`, `test/server_anidb_test.dart` (телефон, компьютер, ТВ), `test/server_setup_test.dart`, `pa-remote` `admin.rs`, `pa-frb` `server_admin.rs`; каталог SET-700…SET-709. Клиент проверен вживую против сервера из PR #540 и сервера без AniDB.

### 3.12. TV — Android TV (Flutter), режим Big Picture и tvOS (SwiftUI)

- [x] **TV-001** Каркас tvOS-приложения на SwiftUI
  - Что: `clients/apple/TVApp` (Xcode-проект с SwiftPM), подключение PACore, экран с `core_version()`, store-флейвор.
  - deps: CORE-003 · size: S · parallel: yes · веха: M0 · ref: 02 §1.3, §7
  - done when: собирается в CI и запускается в симуляторе tvOS.
- [ ] **TV-002** Фокус-движок для Android TV во Flutter
  - Что: обёртка над Focus, FocusTraversalGroup и Shortcuts: геометрическая навигация, память последнего элемента в ряду, фокус-гайды между рядами разной ширины, начальный фокус на Play, «Назад» сначала к началу ряда или меню, долгое Select — контекстное меню; автотест «нет ловушек фокуса» (обход D-pad, клавиатурой и геймпадом).
  - deps: UI-002 · size: L · parallel: no · веха: M1 · ref: 01 §4.2
  - done when: автотест обхода проходит на всех экранах M1.
- [ ] **TV-003** TV-плотность компонентов
  - Что: масштаб при фокусе (постер 1.10, 16:9 1.08, кнопка 1.05 с инверсией), тень и блик (без tilt на D-pad), затемнение через 6–10 с бездействия, safe area 60/80, сетки 5–8 колонок с отступом 40, типографика TV.
  - deps: TV-002, DSN-002 · size: M · parallel: yes · веха: M1 · ref: 01 §4.2–4.4
  - done when: golden-тесты TV-плотности; ручная проверка на телевизоре 1080p и 4K.
- [ ] **TV-004** Специфика Android TV и производительность
  - Что: Leanback launcher intent, баннер, `touchscreen required=false`, медиаклавиши пульта, профиль производительности (blur выключен на слабых устройствах), профилирование на Chromecast GTV и Fire TV Stick.
  - deps: TV-002 · size: M · parallel: yes · веха: M1 · ref: 01 §4.6 (fallback), 02 §1.3
  - done when: прокрутка Home на Fire TV Stick 4K без пропусков кадров больше 5 %.
- [ ] **TV-005** Режим Big Picture на десктопе
  - Что: полный 10-foot UI с геймпадом на тех же TV-компонентах; переключение из меню и по ключу запуска.
  - deps: TV-002, PLAY-DSK-005 · size: M · parallel: yes · веха: M4 · ref: 01 §4.2 (перенос на десктоп)
  - done when: всё приложение проходится геймпадом Xbox на Windows и Linux.
- [ ] **TV-006** tvOS: хранилище и навигационный каркас
  - Что: БД в Application Support, картинки в Caches, восстановление после очистки (быстрый пересканинг или снапшот с сервера или другого устройства); верхний tab bar «Главная · Фильмы · Сериалы · Twitch · Музыка · Поиск · Настройки».
  - deps: TV-001, LIB-001 · size: M · parallel: no · веха: M5 · ref: 02 §4, 04 §1.4 п.5, 01 §2.6
  - done when: XCTest — после удаления Caches библиотека восстанавливается без потери прогресса.
- [ ] **TV-007** tvOS: Главная, сетка и Detail
  - Что: экраны на системном focus engine (`.card`, параллакс постеров), паритет с UI-007–UI-010, hero с затемнением, табы сезонов.
  - deps: TV-006, LIB-009, LIB-011 · size: L · parallel: yes · веха: M5 · ref: 01 §2.2
  - done when: UI-тесты XCUITest навигации пультом; ручная проверка на Apple TV.
- [ ] **TV-008** tvOS: источники и pairing с iPhone
  - Что: формы источников, разрешение Local Network, ввод данных с телефона через pairing.
  - deps: TV-006, NET-011, SYNC-005 · size: M · parallel: yes · веха: M5 · ref: 01 §2.2 (добавление источника), §3 п.12
  - done when: SMB-источник добавляется с iPhone без ввода пароля на пульте.
- [ ] **TV-009** tvOS: OSD плеера поверх AlphaPlayerKit
  - Что: нижняя панель со scrubber и превью, свайп вниз — панель Info, Subtitles, Audio, Video; клики по краям тачпада (Skip Mode), Skip Intro, Next Up.
  - deps: TV-006, PLAY-APL-001 · size: L · parallel: yes · веха: M5 · ref: 01 §2.2 (Player OSD)
  - done when: все действия доступны с Siri Remote и с пульта без тачпада.
- [ ] **TV-010** tvOS: Top Shelf и иконки
  - Что: расширение Top Shelf (sectioned, ряд «Продолжить»), layered app icon, статичное изображение Top Shelf.
  - deps: TV-007, DSN-006 · size: M · parallel: yes · веха: M5 · ref: 01 §1.5 (Top Shelf), §5.2 п.3
  - done when: Top Shelf показывает актуальный ряд «Продолжить» и «Новые релизы» (запрос владельца 2026-11-15: ряд медиа над списком приложений при наведении на иконку).
- [ ] **TV-011** tvOS: профили, родительский контроль, настройки, «Состояние»
  - Что: выбор профиля, PIN, App Lock (в Infuse на tvOS его нет), настройки, диагностика.
  - deps: TV-006, LIB-012 · size: M · parallel: yes · веха: M5 · ref: 01 §3 п.2, п.6
  - done when: XCUITest PIN-сценариев.
- [ ] **TV-012** tvOS: раздел Twitch
  - Что: вход через DCF по QR, Live now, избранное, VOD с главами, чат справа только для чтения, «Ответить» — карточка на телефон.
  - deps: TV-009, TWI-004, TWI-010 · size: L · parallel: yes · веха: M7 · ref: 06 §6.5, 01 §2.6
  - done when: live и VOD с чатом работают на Apple TV.
- [ ] **TV-013** tvOS: раздел «Музыка»
  - Что: Now Playing в стиле Apple Music на tvOS (обложка слева, тексты справа), режим заставки, глобальная кнопка Play/Pause.
  - deps: TV-009, MUS-003 · size: M · parallel: yes · веха: M6 · ref: 01 §4.11
  - done when: альбом играет gapless; тексты синхронизированы.
- [ ] **TV-014** tvOS: баннеры уведомлений в приложении
  - Что: баннер в правом верхнем углу (как системный баннер звонка) для событий UI-026, пока приложение открыто; системные баннеры поверх других приложений tvOS сторонним приложениям не даёт (только бейдж) — это фиксируется в ADR; бейдж на иконке для новых релизов.
  - deps: TV-007, UI-026 · size: S · parallel: yes · веха: M5 · ref: запрос владельца 2026-11-15
  - done when: XCUITest показа и скрытия баннера.

### 3.13. SYNC — синхронизация без облака

- [x] **SYNC-001** `pa-sync`: модель, HLC, LWW и outbox
  - Что: гибридные логические часы, `op_id` (UUIDv7), операции (progress.upsert, watched/unwatch, favorite, rating, плейлисты, folder_rule, настройки без секретов, избранное Twitch); LWW по полю, «просмотрено» монотонно; outbox в SQLite с идемпотентностью и ретраями.
  - deps: CORE-005, LIB-001 · size: M · parallel: no · веха: M3 · ref: 04 §1.8
  - done when: property-тест (proptest): применение операций в любом порядке даёт одно состояние.
- [x] **SYNC-002** Протокол синхронизации
  - Что: `docs/api/sync-protocol.md`; сообщения hello{device_id, cursor}, pb.update, pb.takeover, op, ack, change, pull; версионированный непрозрачный payload (готовность к E2E); одинаков для P2P, хаба на сервере и iroh.
  - deps: SYNC-001 · size: M · parallel: no · веха: M3 · ref: 04 §1.8.1
  - done when: спецификация и тесты кодека сообщений; совместимость версий ±1.
- [x] **SYNC-003** Эфемерная сессия воспроизведения
  - Что: heartbeat каждые 5 с и сразу на pause, seek, stop и уходе в фон; позиция при старте — максимум по HLC; pull с таймаутом 500–800 мс и тост «Перейти к 41:11?»; takeover — пауза на другом устройстве того же профиля (настраивается).
  - deps: SYNC-002, PLAY-005 · size: M · parallel: yes · веха: M3 · ref: 04 §1.8.1
  - done when: интеграционный тест на двух процессах: продолжение с точностью ≤ 2 с.
- [x] **SYNC-004** Сопоставление медиа между устройствами
  - Что: ключ — внешние ID + S/E; иначе отпечаток контента (OSHash); музыка — MBID или хэш тегов и длительности; Twitch — свои ключи; одна шара по разным путям (`smb://nas` и `smb://192.168.1.5`).
  - deps: SYNC-001, LIB-004 · size: M · parallel: yes · веха: M3 · ref: 04 §1.8, 06 §5.2
  - done when: тест: один файл на двух устройствах с разными путями даёт один ключ.
- [x] **SYNC-005** Pairing устройств («семья устройств»)
  - Что: общие ключи через QR или 6-значный код в LAN, список устройств, отзыв устройства, ротация ключей; без облака.
  - deps: SYNC-001, CORE-007 · size: M · parallel: yes · веха: M3 · ref: S §2
  - done when: отозванное устройство больше не может подключиться (тест).
- [x] **SYNC-006** P2P-транспорт в LAN и выбор хаба
  - Что: mDNS `_alpha-sync._tcp` (ADR-0019; `_projectalpha-sync` длиннее 15 символов RFC 6763), WebSocket между устройствами, шифрование (Noise или TLS с ключами из pairing); хабом становится любое включённое устройство (приоритет: сервер, десктоп, ТВ, телефон).
  - deps: SYNC-002, SYNC-005, NET-009 · size: L · parallel: yes · веха: M3 · ref: S §2
  - done when: три устройства в LAN сходятся; при выключении хаба выбирается новый меньше чем за 10 с.
- [x] **SYNC-007** Синхронизация через хранилище
  - Что: `.kinolune/state/<device_id>.jsonl` (ADR-0129) в папке SMB или WebDAV — append-only журнал на каждое устройство, слияние по HLC, компакция в снапшоты, блокировки не нужны (каждое устройство пишет свой файл).
  - deps: SYNC-001, NET-003, NET-004 · size: M · parallel: yes · веха: M3 · ref: S §2
  - done when: тест с тремя устройствами, работающими офлайн и онлайн в произвольном порядке, сходится.
  - Продолжение (SYNC-015, запрос владельца 2026-11-18): папка выбирается и создаётся сама — журналы других устройств, иначе первый записываемый сетевой источник; в настройках строка статуса и «Изменить» (ADR-0129 «Автоматический выбор папки»).
- [x] **SYNC-008** Хаб синхронизации на сервере
  - Что: WebSocket-эндпоинт в SRV; сервер авторитетен для своей библиотеки; fan-out не дольше 200 мс; журнал `server_seq`; клиенты одновременно держат сервер и P2P, дубликаты гасятся по op_id и HLC.
  - deps: SYNC-002, SRV-001 · size: M · parallel: yes · веха: M4 · ref: 04 §1.8.1
  - done when: нагрузочный тест: 50 устройств, 10 сообщений в секунду, задержка p95 меньше 200 мс.
- [x] **SYNC-009** Профили в синхронизации
  - Что: ключ записи `(profile, media_key)`; takeover только внутри профиля; синхронизация профилей и хэшей PIN между устройствами.
  - deps: SYNC-003, LIB-012 · size: S · parallel: yes · веха: M3 · ref: 04 §1.8.1, 01 §2.7
  - done when: прогресс двух профилей одного фильма не конфликтует (тест).
- [x] **SYNC-010** Синхронизация списка источников [P1]
  - Что: конфигурация источников без паролей; пароли — опционально в E2E-контейнере (libsodium secretbox, ключ из pairing).
  - deps: SYNC-005, NET-011 · size: M · parallel: yes · веха: M3 · ref: 04 §5.1, §1.8 (E2E)
  - done when: тест: пароль не появляется в открытом виде ни в журнале, ни в файлах `.project_alpha/state`.
- [x] **SYNC-011** Trakt [P1]
  - Что: вход по device code, scrobble, история, watchlist, оценки, импорт истории; условия для open source-клиента — по LEGAL-002 (client secret или свой client_id пользователя).
  - deps: SYNC-001, LEGAL-002 · size: M · parallel: yes · веха: M3 · ref: S §2, 01 §1.5
  - done when: тест на записанных ответах; scrobble доходит в тестовый аккаунт. Сделано (ADR-0154): крейт `pa-trakt` — вход кодом устройства (код + QR-код страницы активации, работает на ТВ), токены в `pa-secrets` с обновлением и ротацией, scrobble start/pause/stop из пути прогресса плеера (фильм по TMDB/IMDb/TVDB, серия — id сериала + сезон/номер), двусторонняя синхронизация «просмотрено» со временем Trakt (идемпотентно, более новое местное состояние побеждает) и оценок 1–5 ↔ 1–10, watchlist — полка «Trakt: хочу посмотреть» на главной и пункт меню фильма/сериала; лимит записей 1/с и `429` с `Retry-After`; `client_id` проекта из `PA_TRAKT_CLIENT_ID` (`CARGO_PA_TRAKT_*`, `release-app.yml`), secret необязателен, свой Client ID — в расширенных настройках. Тесты на записанных ответах — `pa-trakt/tests/recorded.rs`, `pa-catalog/tests/external_titles.rs`, `app/test/trakt_test.dart`; каталог — TRAKT-01…12. Не проверено: живой scrobble в тестовый аккаунт (нужно приложение Trakt владельца).
- [x] **SYNC-012** Тесты сходимости и задержки handoff
  - Что: симуляция N устройств с офлайн-периодами, перестановками и дублями сообщений; замер задержки «пауза на A → баннер на B» в LAN.
  - deps: SYNC-006, SYNC-007 · size: M · parallel: yes · веха: M3 · ref: 04 §1.8.1
  - done when: задержка p95 ≤ 1 с в LAN; 10 000 случайных сценариев сходятся. Сделано: `pa-sync/tests/sim_convergence.rs` — детерминированная симуляция 2–8 устройств на настоящих `Replica` (HLC), outbox и журналах узлов (SYNC-017): звезда вокруг выбранного хаба, задержки с перестановками, потери и дубли кадров, офлайн с правками, разделения сети (у каждой части свой хаб), рестарты, расхождение часов до ±1 мин; после «лечения» все состояния равны эталону, векторы полные, outbox пуст, свои метки растут; 10 000 сценариев сходятся (сходимость после лечения p50 ≈ 0,9 с, p95 ≈ 1,8 с модельного времени), упавший сценарий повторяется по `PA_SYNC_SIM_SEED`. `pa-sync/tests/handoff_latency.rs` — три настоящих `SyncService` (ПК-хаб, телефон, ТВ) через ретранслятор с задержкой Wi-Fi 5–40 мс в каждую сторону: пауза → баннер p95 ≈ 70 мс, пауза → позиция в чужой библиотеке p95 ≈ 110 мс (120 пауз). Найдено для SYNC-018: после рестарта часы восстанавливаются только из outbox, и правка устройства с отстающими часами может проиграть более старой (тест `a_restart_forgets_applied_stamps`, пока `#[ignore]`). Не проверено: замер на живых устройствах в настоящей Wi-Fi.
- [x] **SYNC-013** Синхронизация категорий, тегов и оценок
  - Что: операции `pa-sync` для своих категорий (по `user_categories.sync_id`), тегов (по `name_key`) и оценок (существующая `rating.set`, звёзды × 2) с элементами по стабильным ключам ADR-0079; запись в outbox из `pa-catalog::Labels`, применение чужих операций с LWW; совместимость со старыми узлами, которые не знают новых видов `op`.
  - deps: LIB-022, SYNC-009 · size: M · parallel: yes · веха: M3 · ref: ADR-0086 (LIB-022), ADR-0079, ADR-0111 (SYNC-013)
  - done when: тест двух реплик: категории, теги и оценки сходятся после офлайн-правок на обеих; старый узел не падает на новых операциях.
- [x] **SYNC-014** Прогресс каждую секунду и мгновенная синхронизация
  - Что: запрос владельца 2026-11-19 (2026-11-18): прогресс пишется раз в секунду и переживает выдёргивание из розетки; по LAN доходит < 1 с, через папку — 1–2 с во время просмотра; перед «Продолжить» на другом устройстве — быстрый запрос свежей позиции (≤ 1 с); медиасерверы — по своему ритму (~10 с). ADR-0137.
  - deps: SYNC-006, SYNC-007 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19
  - done when: тест сбоя (kill -9 после записи) теряет ≤ 1 с; две машины в LAN видят прогресс друг друга < 1 с; через локальную папку < 3 с.
- [x] **SYNC-015** Семья без настройки
  - Что: запрос владельца 2026-11-19. Устройства одной семьи находят друг друга сами: новое устройство в LAN видит «Присоединиться к семье …?», подтверждение — одним нажатием на любом уже доверенном устройстве (без кодов, если оба в одной сети; QR — UI-046); папка синхронизации выбирается сама (продолжение SYNC-007, ADR-0129). Чужие устройства без подтверждения ничего не получают.
  - Сделано: папка синхронизации выбирается и создаётся сама (PR «pick and create the sync folder automatically», ADR-0129 «Автоматический выбор папки»). Присоединение без кодов — ADR-0159 «Присоединение к семье в LAN без кода».
  - deps: SYNC-005, SYNC-007 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19
  - done when: тест: второе устройство в LAN после одного подтверждения получает профили и прогресс; без подтверждения — ничего; синхронизация через папку включается без действий. Сделано: новое устройство видит семьи и устройства-одиночки в LAN (mDNS, TXT `fam`) и просит «Присоединиться» с коротким кодом; любое доверенное устройство показывает диалог (имя, тип, тот же код, на ТВ фокус на «Отклонить»), «Разрешить» открывает приглашение `pa_pairing` только для закреплённого ключа — посторонний с тем же кодом получает отказ; лимит 4 запроса, запрос живёт 2 мин, отказ — 10 мин тишины. Тесты — `pa-sync/tests/service.rs` (`join_family_*`, `second_device_joins_*`), `pa-catalog/tests/family_join.rs` (профили с PIN и прогресс после одного «Разрешить», без него — ничего, папка в режиме «авто»), `app/test/family_join_test.dart`; каталог — SYNC-36…40. Не проверено: живой прогон на двух устройствах в одной Wi-Fi.
- [ ] **SYNC-016** Кластерная синхронизация серверов (эпик)
  - Что: запрос владельца 2026-11-24, схема — ADR-0157. Несколько серверов Kinolune (и устройств-хабов) держат одну и ту же актуальную информацию; любой может быть выключен, отрезан или с неверными часами — после восстановления всё сходится само, ничего не ломается и не теряется. Без ведущего узла (multi-master), без нашего облака. Делится на SYNC-017…SYNC-020; закрывается, когда закрыты они.
  - deps: SYNC-008, SYNC-012 · size: L · parallel: no · веха: M4 · ref: запрос владельца 2026-11-24, ADR-0157
  - done when: закрыты SYNC-017, SYNC-018, SYNC-019, SYNC-020; ADR-0157 принят владельцем.
- [x] **SYNC-017** Журнал каждого узла и векторы версий
  - Что: ADR-0157 §1–2. У каждого узла свой append-only журнал с номером `seq` без пропусков (счётчик, не время) и хэш-цепочкой (`prev_hash`); узел помнит вектор `{node_id: последний seq подряд}`; при встрече узлы обмениваются векторами и досылают недостающие диапазоны (anti-entropy) — полнота доставки не зависит от часов; дыры и порча журнала видны по цепочке и запрашиваются заново; раз в N минут — сверка дайджеста материализованного состояния (дерево хэшей по разделам) и починка расхождений. Совместимо с текущим протоколом (`op_id`, HLC) — новое поле в `hello`, версия протокола +1.
  - deps: SYNC-002, SYNC-008 · size: M · parallel: no · веха: M4 · ref: ADR-0157
  - done when: property-тест: 5 узлов, случайные разрывы, перестановки, дубли и рестарты — векторы и состояния совпадают; испорченная запись журнала обнаруживается и перезапрашивается; старый клиент (протокол N-1) работает с новым сервером. Сделано: `pa_sync::nodelog` — журнал узла (gapless `seq`, `prev`/`hash` SHA-256), вектор версий, дыры и порча с `want`, дайджест состояния (дерево хэшей по разделам); протокол 2 (`hello.vv`, `op.log`, `vv`/`want`/`digest`), версия 1 работает по курсорам; хаб хранит `node_log` в `sync.sqlite3` (миграция схемы 1), LAN-узел — в памяти с периодической anti-entropy, журналы папки — строки с местом в журнале, старые строки нумеруются при чтении; property-тест 5 узлов (256 случаев), тест порчи, тест клиента версии 1 с новым хабом.
- [x] **SYNC-018** Устойчивость к разным часам на узлах
  - Что: ADR-0157 §3. Время решает только порядок конфликтующих правок (LWW), никогда не решает, дошли ли данные. При рукопожатии узлы меряют сдвиг часов (4 метки, как NTP); физическая часть HLC берётся из «времени кластера» — свои часы + медиана сдвигов до соседей, поэтому один узел с часами «в 2030 году» не побеждает всех; операция из будущего дальше порога (по умолчанию 10 мин) применяется, но помечается и попадает в журнал конфликтов, а узел — в статус «часы расходятся» (NET-024/UI-053, админка); прыжок своих часов назад не ломает монотонность HLC; при равенстве — детерминированный порядок по `node_id`. Где можно — типы без часов: «просмотрено» монотонно, множества (категории, плейлисты) — add-wins OR-Set, счётчики — PN.
  - deps: SYNC-017 · size: M · parallel: yes · веха: M4 · ref: ADR-0157, ADR-0044 (поправка на часы)
  - done when: тесты с подменой часов: сдвиг ±1 сутки, +5 лет, прыжок назад на час, дрейф 1 с/мин — состояние сходится одинаково на всех узлах; правка узла с часами +5 лет не перетирает более поздние правки других; предупреждение «часы расходятся» появляется ≤ 1 мин. Сделано: `pa_sync::skew` — сдвиг по 4 меткам (новое эфемерное сообщение `time`, без новой версии протокола; LAN-узел меряет сразу после рукопожатия и раз в 30 с, сервер отвечает), время кластера = свои часы + медиана сдвигов (при двух узлах — более ранние часы), HLC всех узлов (операции, `pb.*`, сервер) на времени кластера; операция дальше 10 мин в будущем применяется, попадает в журнал конфликтов и не тянет часы получателя (раньше отклонялась, а в папке пропускалась); статус «часы расходятся» у соседа и у себя — `DeviceStatus`/`CoreSyncDevice.clock_diverged`, строка «Часы расходятся» в «Устройствах». Тесты — `pa-sync/tests/clock_skew.rs` (±1 сутки, +5 лет, назад на час, дрейф, все сразу, правка +5 лет проигрывает более поздней в любом порядке), `tests/lan.rs` (живые LAN-узлы: предупреждение сразу после рукопожатия), `app/test/devices_test.dart`; каталог — SYN-600…602; ADR-0157 «Реализация §3». Не сделано: типы без часов (OR-Set, PN-счётчик) — смена формата операций; журнал конфликтов только в памяти, страница «Кластер» и правка метки из админки — SYNC-019.
- [ ] **SYNC-019** Состав кластера, новый узел и сборка мусора
  - Что: ADR-0157 §4–6. Серверы объединяются через pairing (SYNC-005) — список членов кластера синхронизируется как обычные данные; репликация каждый с каждым (до ~10 серверов) или через соседей; клиенты подключаются к любому серверу и переключаются без потерь (свой вектор у клиента). Новый узел — снапшот + вектор от любого члена, потом догоняет журнал. Данные, которыми владеет один сервер (каталог его собственных файлов), пишет только он, остальные хранят копию — конфликтов нет. Удаления — надгробия; удалять надгробия и сжимать журнал можно, только когда все члены подтвердили их векторами; член, молчащий дольше 30 дней, исключается из этого барьера автоматически (пометка «не отвечает с …» в админке) и при возвращении переинициализируется со снапшота. Разные версии сервера в кластере: неизвестные операции хранятся и пересылаются без изменений; узел с несовместимой major-версией не применяет, а показывает «обновите сервер». Страница «Кластер» в админке (SRV-014): члены, доступность, отставание в операциях, сдвиг часов.
  - deps: SYNC-017, SYNC-018, SRV-003 · size: L · parallel: yes · веха: M4 · ref: ADR-0157
  - done when: интеграционный тест 3 серверов в Docker: добавление четвёртого со снапшота, удаление члена, сервер выключен 2 дня и вернулся — догнал; надгробия не удаляются, пока один член офлайн; смешанный кластер N и N-1 сходится.
- [ ] **SYNC-020** Хаос-тесты кластера
  - Что: ADR-0157 §7. Стенд из 3–5 серверов и нескольких клиентов в Docker (`pa-test-SYNC020-…`) с внедрением отказов: разделение сети (в том числе асимметричное), потеря и дубли пакетов, kill -9 в середине записи, полный диск, откат часов, рестарт с пустым кэшем; генератор случайных правок; проверка инвариантов после «лечения»: все узлы равны, ни одна подтверждённая правка не потеряна, «просмотрено» не откатилось. Ночной прогон в CI, сид для воспроизведения.
  - deps: SYNC-019 · size: M · parallel: yes · веха: M4 · ref: ADR-0157, SYNC-012
  - done when: 1 000 случайных сценариев за ночь без нарушений инвариантов; любой упавший сценарий воспроизводится по сиду.

### 3.14. SRV — медиасервер (режим B)

- [x] **SRV-001** Каркас сервера
  - Что: `server/` на axum и tokio, конфиг, SQLite WAL через pa-library (тот же код, что в клиенте), `/health`, graceful shutdown, структурные логи.
  - deps: LIB-001, CORE-006 · size: M · parallel: no · веха: M4 · ref: 04 §1.5
  - done when: сервер стартует с пустой БД; интеграционный тест `/health`.
- [x] **SRV-002** OpenAPI и контрактные тесты
  - Что: OpenAPI 3.1 через utoipa, `/api/v1`; `docs/api/openapi.json` генерируется, CI проверяет дрейф; версия протокола и совместимость клиент ↔ сервер ±1 major.
  - deps: SRV-001 · size: S · parallel: yes · веха: M4 · ref: 04 §1.5 (API), §4.2
  - done when: CI падает, если код и спецификация расходятся; контракт-тесты для N-1.
- [x] **SRV-003** Аутентификация и pairing клиентов
  - Что: локальные пользователи (админ и домочадцы), Argon2, PASETO v4.public (access на 15 мин, refresh с ротацией), PIN-профили, rate limit на логин, pairing клиента по QR или коду (без облачного аккаунта), полностью офлайн.
  - deps: SRV-001, SYNC-005 · size: M · parallel: yes · веха: M4 · ref: 04 §1.5 (Auth), §5.3
  - done when: тесты перебора (блокировка), ротации и отзыва токенов. Сделано: аккаунты в `auth.sqlite3` (Argon2id), первый администратор с самой машины или по коду из `setup-code.txt`, PASETO v4.public на 15 мин и одноразовые refresh с обнаружением повторного использования (отзыв сессии), сессия устройства по ключу из SYNC-005 и вход по PIN только на сопряжённом устройстве, блокировка с удвоением по аккаунту и адресу, отзыв устройства гасит его токены, администрирование pairing и устройств — только администратору; по решению владельца 2026-11-25 сервер слушает `0.0.0.0:8487`, но принимает только домашнюю сеть (`clients = "lan"`: loopback, RFC 1918, link-local, ULA; `local`/`any` — явной настройкой), WAN отклоняется до TLS, до первого администратора пиры из LAN видят только `/health` и настройку по одноразовому коду; `server/tests/auth.rs`, `src/net.rs`, OpenAPI 1.1, ADR-0162.
- [x] **SRV-004** TLS и mDNS-анонс
  - Что: самоподписанный сертификат, анонс `_projectalpha._tcp` (TXT: id, v, name, fp), pinning отпечатка в клиенте (TOFU); HTTP без TLS — только по явной опции.
  - deps: SRV-001, NET-009 · size: S · parallel: yes · веха: M4 · ref: 04 §1.6, §5.2
  - done when: клиент находит сервер и отклоняет подменённый сертификат.
- [x] **SRV-005** Библиотеки на сервере
  - Что: скан и watcher локальных дисков, воркер метаданных с очередью и rate limit, фоновый ed2k; библиотеки создаются, меняются и удаляются через API, обзор папок только внутри разрешённых корней (для мастера SRV-021). AniDB UDP с аккаунтом владельца и генерация trickplay на сервере вынесены в SRV-024.
  - deps: SRV-001, LIB-005, META-013 · size: M · parallel: yes · веха: M4 · ref: 04 §1.5, 03 §7.2
  - done when: библиотека на 10 000 файлов индексируется и распознаётся; повторный старт не пересканирует всё заново. Сделано (ADR-0187 «Библиотеки на сервере»): `server/src/libraries.rs` — `[[libraries]]` → источники, один инкрементальный скан `pa-catalog` с guard активности, затем watcher LIB-005 и воркер метаданных с провайдерами и автоприменением приложения (BUG-009) + фоновый ed2k; API администратора `/api/v1/libraries` (создать, изменить, удалить, рескан, статус) и `/api/v1/folders` (корни и папки, `..` и ссылки наружу — 403); события `scan.*`, `metadata.*`, `library.updated` — шов для SRV-011. Тест 10 000 файлов (release): первый старт 1,2 с, повторный 0,2 с без повторного анализа; в обычном прогоне — 600 файлов.
- [x] **SRV-024** AniDB UDP и trickplay на сервере
  - Что: вынесено из SRV-005. (1) AniDB UDP с аккаунтом владельца сервера: сопоставление по ed2k, который сервер уже считает в фоне, с лимитами AniDB (клиент — META-011); (2) генерация trickplay фоновой задачей (`pa_trickplay::Trickplay::ensure`, LGPL FFmpeg сервера) и отдача спрайтов клиентам через Media API.
  - deps: SRV-005, META-011, SRV-011 · size: M · parallel: yes · веха: M4 · ref: 04 §1.5, PLAY-009
  - done when: аниме без названия в имени файла распознаётся сервером по ed2k через AniDB UDP (тест на записанных ответах, лимиты соблюдены); после скана у фильма есть trickplay на сервере, клиент получает кадр по времени быстрее 100 мс в LAN. Сделано (ADR-0199 «AniDB UDP и trickplay на своём сервере»): `server/src/anidb.rs` — аккаунт AniDB владельца через API администратора (`/api/v1/anidb`, пароль только в зашифрованном файле секретов и только по HTTPS), стадия воркера метаданных ed2k → `identify_by_anidb` с одним клиентом на аккаунт между прогонами; CRC32 в имени файла делает файл кандидатом AniDB (`pa_catalog::anidb`); `server/src/trickplay.rs` — задача `trickplay` после каждого скана (BIF/Jellyfin рядом или генерация LGPL FFmpeg сервера, кэш LRU) и Media API `GET /api/v1/files/{id}/trickplay[/{position_ms}]`, клиент `pa_remote::Client::trickplay_frame`, API 1.9. Тесты: `server/tests/anidb_server.rs` (эмулятор AniDB: «[Группа] [CRC].mkv» → сериал AniDB, пакеты не чаще 4 с, без бана, аккаунт переживает перезапуск), `server/tests/trickplay_server.rs` (превью сделаны задачей после скана, кадр 6–13 мс на loopback). Экран аккаунта AniDB сервера в приложении и переход плеера на превью сервера — отдельными задачами.
- [x] **SRV-025** Одна библиотека нескольких серверов в приложении
  - Что: продолжение SRV-022 по запросу владельца (ядро объединения готово, экраны приложения ещё не переключены). Экраны библиотеки приложения (фильмы, сериалы, полки главной, поиск) показывают объединение всех сопряжённых своих серверов через `pa_remote::family::Family` (FRB), в обоих флейворах; произведение на двух серверах — одна карточка с выбором источника; файлы выключенного сервера тихо скрываются и тихо возвращаются. Мастер «Настройки → Серверы → Объединить серверы»: выбрать два и больше сопряжённых сервера, создать или передать ключ семьи через API администратора только по TLS-сессиям с пиннингом (ключ не идёт открытым текстом), показать членов семьи и их состояние; исключение члена — сменой ключа.
  - deps: SRV-022, SRV-021 · size: M · parallel: yes · веха: M4 · ref: ADR-0193, ADR-0188, запрос владельца 2026-12-02
  - done when: виджет-тесты для телефона, ПК и ТВ (ru/en/uk) с ненастоящими данными семьи: одна карточка, два источника, выключенный сервер скрывает только свои произведения; интеграционный тест с двумя настоящими серверами на сервере сборки; живая проверка под headless Wayland со скриншотами в `docs/screenshots/progress/srv-025/` (только по будням 10–18 по Киеву). Сделано (ADR-0194 «Семья серверов в приложении»): API семьи для администратора (`GET|PUT|DELETE /api/v1/family`, `GET /api/v1/family/key`, API 1.6) — ключ только по HTTPS, хранится в зашифрованном файле секретов, новый ключ применяется на ходу (связи старой семьи закрываются); `pa-frb::server_family` строит `Family` из источников «Kinolune» приложения; `FamilyLibraryQueries`/`FamilyHomeCatalog` и поиск показывают объединение, одна карточка с выбором сервера, файлы выключенного сервера скрыты; мастер «Настройки → Сервер → Объединить серверы» с членами семьи и исключением сменой ключа. Тесты: `test/server_family_test.dart` (телефон, ПК, ТВ × ru/en/uk), `server/tests/family_admin.rs` (два настоящих сервера), живая проверка `tools/qa/srv025_live.sh` 2026-12-02 (скриншоты `docs/screenshots/progress/srv-025/`).
- [x] **SRV-006** Media API и клиент своего сервера в ядре
  - Что: библиотеки, элементы, детали, изображения (ресайз и кэш), поиск, прогресс, профили; клиент в `pa-remote` — сервер как источник в общей модели.
  - deps: SRV-002, SRV-003 · size: L · parallel: yes · веха: M4 · ref: 04 §1.5, §1.3
  - done when: Flutter-клиент показывает библиотеку сервера тем же UI, что и режим A.
  - Сделано 2026-12-01: Media API `/api/v1` (OpenAPI 1.2), крейт `pa-remote`, источник `kinolune` в `pa-sources`; e2e: настоящий сервер по HTTPS → pa-remote → скан в `pa-catalog` приложения — фильмы и сериалы в той же базе, что читают экраны режима A; задел под несколько серверов (`server_id`, `uid`, `sources`, `pa_remote::union`). Живая проверка в UI приложения — в SRV-021.
  - Сделано (UI): живая проверка SRV-021 2026-12-01 — настоящий `alpha-media` и Linux-приложение под Wayland (headless sway): после мастера фильмы и сериалы сервера — на главной, в «Фильмах» и «Сериалах» тем же UI (`tools/qa/srv021_live.sh`, скриншоты `docs/screenshots/progress/srv-021/`).
- [x] **SRV-007** Direct play
  - Что: отдача файлов по HTTP Range, доступ только внутри корней библиотек (защита от path traversal), короткоживущие токены в URL.
  - deps: SRV-006 · size: S · parallel: yes · веха: M4 · ref: 04 §1.5 (транскодинг п.1), §5.3
  - done when: фаззинг путей не выходит за корень; seek в 4K-remux работает быстрее 1 с в LAN.
- [x] **SRV-008** Транскод-менеджер
  - Что: FFmpeg — внешний процесс (своя сборка), аргументы только из whitelist; решение direct play / remux / transcode по профилю возможностей клиента; HLS fMP4 с сегментами 4–6 с, плейлист заранее, перезапуск с `-ss` при seek, остановка при простое, лимит параллельности.
  - deps: SRV-007, DEC-005 · size: L · parallel: no · веха: M4 · ref: 04 §1.5, §5.3
  - done when: seek в любую точку транскодируемого потока быстрее 3 с; простаивающие процессы завершаются.
  - Сделано (ADR-0191): `server/src/transcode/`, API 1.5 `POST /api/v1/files/{id}/playback` и `/api/v1/hls/…`, LGPL `ffmpeg`/`ffprobe` в образе (`tools/ffmpeg/server.sh`, +36 МБ), `pa_remote::Client::playback`. Замер в образе на сервере сборки (16 потоков): 4K HEVC Main10 → 1080p H.264, 40 перемоток — 1,5–2,9 с, медиана ≈ 1,9 с; после простоя процессов FFmpeg нет. Remux копией — SRV-010, аппаратное ускорение и тонмаппинг — SRV-009.
- [ ] **SRV-009** HW-ускорение и тон-маппинг
  - Что: VAAPI и QSV (Intel), NVENC (NVIDIA), AMF (AMD, Windows), VideoToolbox (macOS), V4L2 и RKMPP (ARM); автодетект и тестовый прогон из админки; HDR → SDR (tonemap_opencl, tonemap_vaapi или libplacebo).
  - deps: SRV-008 · size: L · parallel: yes · веха: M4 · ref: 04 §1.5, 05 §4.3
  - done when: Intel N100 держит ≥ 2 потока HEVC 4K HDR → 1080p SDR; NVENC проверен на реальной карте.
- [ ] **SRV-010** Remux для AVPlayer и транскод аудио
  - Что: MKV → HLS fMP4 (`-c copy`) для AVPlayer; TrueHD и DTS → E-AC-3 или AAC для мобильных устройств.
  - deps: SRV-008 · size: M · parallel: yes · веха: M4 · ref: 04 §1.5 (транскодинг п.2–3), 02 §2.2
  - done when: Apple TV через AVPlayer играет remux с DV (вместе с PLAY-APL-002).
  - Сделано без галочки (ADR-0196, API 1.8): remux копией — индекс ключевых кадров (Matroska `Cues`, иначе `ffprobe`), плейлист по ключевым кадрам, фрагменты FFmpeg на каждом ключевом кадре склеиваются сервером по `tfdt`; TrueHD/DTS → E-AC-3 5.1 при копии видео; HEVC `hvc1` (DV 5 — `dvh1`), `dvvC`/`colr` сохраняются. Замер на сервере сборки: 4K HEVC 10 бит, 12 мин — перемотка 0,17–0,21 с, FFmpeg ≈ 1 % ядра на поток, пакеты видео совпадают с файлом. Осталось для галочки: живая проверка Apple TV 4K с DV через AVPlayer (вместе с PLAY-APL-002).
- [x] **SRV-011** API задач и события WebSocket
  - Что: `POST /api/v1/jobs` и управление задачами; события job.progress, job.done, scan.progress, now playing, library updated.
  - deps: SRV-006, CORE-011 · size: M · parallel: yes · веха: M4 · ref: 04 §1.10
  - done when: клиент ставит задачу на сервер и видит прогресс в реальном времени.
- [x] **SRV-012** «Оптимизировать для загрузки» [P1]
  - Что: фоновая задача транскода в MP4 (4 или 8 Мбит/с), клиент забирает готовый файл.
  - deps: SRV-011, SRV-008 · size: S · parallel: yes · веха: M4 · ref: 04 §1.9
  - done when: телефон скачивает оптимизированную копию и играет её офлайн. Сделано (ADR-0195 «Оптимизировать для загрузки», API 1.7): задача сервера `transcode_optimize` (`server/src/transcode/optimize.rs`: наш FFmpeg из whitelist SRV-008, MP4 H.264 ≤ 1080p при 8 Мбит/с и ≤ 720p при 4 + стерео AAC, `+faststart`, прогресс `-progress`, одна за раз, `ActivityGuard(Transcode)`, квота `optimized_quota_gb` и `optimized_keep_days` с вытеснением давно не нужных), `POST /api/v1/files/{id}/optimize`, `GET …/optimized`, `GET …/optimized/{kbps}` для любого вошедшего, события `job.*` этих задач — всем вошедшим; в ядре `Vfs::prepare` (`pa-vfs`), `ServerFs` (`pa-remote`), `DownloadOptions::optimize_kbps` и состояние «сервер готовит копию» в `pa-offline` — копия качается обычной офлайн-загрузкой и играет вместо файла; в приложении лист «Как скачать?» (оригинал, 8 или 4 Мбит/с с размером) у фильмов и серий своего сервера, «Сервер готовит копию» на кнопке и в «Загрузках» (ru/en/uk). Проверка: `server/tests/optimize.rs` с настоящим FFmpeg (в CI образа сервера) — сервер, член семьи, ядро приложения (`pa-sources` + `pa-offline`) качает «4 Мбит/с», задача видна в его потоке событий, активность `transcode` держится, после остановки сервера копия — MP4 H.264 + AAC стерео нужной длины, все кадры декодируются (`ffprobe -count_frames`); квота и отказы API; `pa-offline` `tests/offline.rs` (ожидание, отказ сервера, другие источники), widget-тесты листа на телефоне и компьютере × ru/en/uk, живая проверка под Wayland — `tools/qa/srv012_live.sh`.
- [ ] **SRV-013** Удалённый доступ через iroh
  - Что: iroh endpoint сервера (node id = публичный ключ), HTTP поверх QUIC-стрима; по умолчанию публичные relay n0, есть встроенный relay (опция) и relay пользователя; клиент в `pa-remote` выбирает LAN или iroh автоматически; лимит битрейта через relay.
  - deps: SRV-006 · size: L · parallel: yes · веха: M4 · ref: S §2, 04 §1.7
  - done when: воспроизведение через мобильную сеть (CGNAT) работает; прямое соединение устанавливается там, где возможно.
  - Примечание (ADR-0136): писать через шов `RemoteAccess` (SUB-006); свой relay — бесплатно навсегда, наш ретранслятор — Kinolune+ (SUB-011).
- [ ] **SRV-014** Веб-админка сервера
  - Что: SPA в `server/web`, встроена через rust-embed (стек — по ADR, рекомендация TypeScript + Svelte или Preact без SSR, общий с DIST-014): мастер первого запуска, пользователи, библиотеки, задачи, транскод и HW, удалённый доступ, логи, уведомление о новой версии (`releases.json`).
  - deps: SRV-006, DSN-003 · size: L · parallel: yes · веха: M4 · ref: 04 §1.5 (API), §4.7
  - done when: e2e-тест Playwright мастера первого запуска.
  - Заметка владельца 2026-12-01: основная настройка — в приложении (SRV-021); нужна ли веб-админка вообще и в каком объёме — решить позже, не раздувать.
- [x] **SRV-020** Сервер одной командой: служба, зависимости, Docker
  - Что: запрос владельца 2026-12-01. Поставить сервер Kinolune «грамотно и одной командой» на обычный Linux (Debian/Ubuntu, Fedora, Arch), NAS и в Docker: (1) скрипт `install-server.sh` (`curl … | sh` с проверкой подписи), который ставит бинарник из SRV-018 или пакет APT/DNF, зависимости (FFmpeg LGPL, драйверы VA-API по DEC-005), создаёт пользователя `kinolune`, каталоги данных, systemd-службу с автозапуском и открывает порт только в домашней сети (LAN по умолчанию, WAN закрыт); повторный запуск — обновление, `--uninstall` — удаление без потери медиатеки; (2) Docker: готовый `compose.yaml` (тома для данных и медиа, `/dev/dri`, сеть host для mDNS) и одна команда `docker compose up -d`; (3) после установки печатает адрес и «Откройте Kinolune на телефоне или ТВ — сервер найдётся сам». Windows и macOS — служба из SRV-018, установщик позже.
  - deps: SRV-018, SRV-004 · size: M · parallel: yes · веха: M4 · ref: запрос владельца 2026-12-01, DOC-006, UI-058
  - done when: в CI на чистых контейнерах Debian, Ubuntu, Fedora и Arch скрипт ставит сервер, служба поднимается после перезапуска, `/api/v1/info` отвечает, повторный запуск обновляет, `--uninstall` удаляет и оставляет данные; `docker compose up -d` поднимает сервер, mDNS-анонс виден из соседнего контейнера.
- [x] **SRV-021** Настройка сервера из приложения: найти, подключить, выбрать папки
  - Что: запрос владельца 2026-12-01. Приложение само находит в сети новый, ещё не настроенный сервер (mDNS из SRV-004, NET-009) и проводит мастер первого запуска прямо в приложении, без браузера, в духе настройки UniFi: (1) «Найден сервер Kinolune — настроить?»; (2) создать владельца (имя, пароль или PIN, SRV-003) — устройство сразу привязано; (3) выбрать на сервере папки с фильмами, сериалами, аниме, музыкой — обзор файловой системы сервера через API (только чтение, без выхода за разрешённые корни), тип библиотеки для каждой; (4) запуск сканирования с живым прогрессом (SRV-011) и переход в медиатеку. Те же действия позже — в «Настройках → Сервер» (добавить или убрать папку, пересканировать). Работает на телефоне, компьютере и ТВ (пульт); ru/en/uk. Веб-админка (SRV-014) — необязательна: сначала всё в приложении, нужна ли веб-версия — решение владельца позже (DEC).
  - deps: SRV-006, SRV-011 · size: L · parallel: yes · веха: M4 · ref: запрос владельца 2026-12-01
  - done when: интеграционный тест: приложение находит фейковый ненастроенный сервер, создаёт владельца, выбирает две папки, сервер сканирует, медиатека показывает найденное; API обзора папок не выходит за корни (тест на `..` и симлинки); widget-тесты мастера на телефоне, компьютере и ТВ (ru/en/uk). Сделано (ADR-0188 «Настройка своего сервера из приложения»): сервер без владельца объявляет mDNS TXT `setup=1` и `/health` `setup_required` (после создания владельца — переанонс); `pa_remote::admin` и `pa-frb` `CoreServerAdmin` (владелец по коду настройки, корни и папки, библиотеки, рескан, живые события); сканы менеджера библиотек — в потоке событий; в приложении «Найден сервер Kinolune — настроить?» на первом запуске, плашкой на главной и в «Настройках → Сервер», мастер в три шага (владелец — устройство сразу источник, папки с типом, скан вживую → медиатека), «Добавить этот сервер» для настроенного; `server/tests/app_setup.rs` (настоящий сервер без владельца по mDNS, две папки, скан, медиатека; `..`, ссылки и путь вне корня — отказ), `test/server_setup_test.dart` (телефон, компьютер, ТВ × ru, en, uk), живая проверка под Wayland — `tools/qa/srv021_live.sh`.
- [x] **SRV-022** Несколько серверов — одна библиотека, все равны (федерация)
  - Что: запрос владельца 2026-12-01. У пользователя может быть несколько серверов Kinolune (NAS, мини-ПК, ПК); в приложении — одна общая библиотека из файлов всех серверов, без главного сервера. Схема: (1) у каждого сервера постоянный `server_id`, id элементов глобальны (пространство имён сервера), каждый сервер — единственный хозяин своих файлов и их записей, поэтому конфликтов за файлы нет; (2) общий каталог — объединение: один фильм или серия на двух серверах — одна карточка с несколькими источниками (сопоставление по TMDB/TVDB/AniDB id и хэшу файла), источник выключенного сервера тихо пропадает, карточка исчезает только когда источников не осталось, при включении — тихо возвращается; (3) общее состояние пользователя (прогресс, просмотрено, списки, профили, пользователи сервера) синхронизируется между серверами как multi-master на механизмах pa-sync (журналы узлов и векторы версий SYNC-017, правила слияния SYNC-009), без выборов лидера; (4) серверы находят друг друга в LAN (mDNS) и связываются только с согласия владельца (общий ключ «семьи серверов»). Первый шаг — объединение на стороне клиента (клиент подключён ко всем серверам и сливает их каталоги), второй — синхронизация состояния между серверами. Решение оформить ADR.
  - deps: SRV-006, SRV-011 · size: L · parallel: no · веха: M4 · ref: запрос владельца 2026-12-01, SYNC-009, SYNC-017
  - done when: интеграционный тест с тремя серверами: приложение показывает одну библиотеку, дубликат на двух серверах — одна карточка с двумя источниками; выключение сервера убирает только его уникальные элементы без ошибок в UI, включение возвращает; прогресс, отмеченный через сервер A, виден через сервер B; ни один сервер не главный (выключение любого не ломает остальные). Сделано: ядро и синхронизация состояния — PR #500 (ADR-0193, `server/tests/family.rs` с тремя серверами); «приложение показывает одну библиотеку» — SRV-025 (экраны приложения на `Family`, живая проверка 2026-12-02).
- [x] **SRV-023** «Найден новый сервер — нажмите, чтобы настроить» (даже если приложение не запущено)
  - Что: запрос владельца 2026-12-01. Новый, ещё не настроенный сервер сообщает о себе всем устройствам в той же сети, где Kinolune **просто установлен** (не обязательно запущен); нажатие на уведомление открывает приложение сразу в мастере SRV-021 (deep link `kinolune://setup?server=…`). Бесшовно и одинаково на всех платформах:
    - **Компьютер (Windows, macOS, Linux)** — без интернета: лёгкий фоновый агент в трее/автозапуске (по умолчанию включён, выключатель в настройках) слушает mDNS-анонсы (SRV-004) и показывает системное уведомление.
    - **Android** — быстрый путь через наш пуш-релей (FCM), запасной без интернета — периодическая проверка LAN (WorkManager + NSD, на Wi-Fi, задержка до ~15 мин).
    - **iPhone, iPad, Apple TV** — только через пуш (APNs): iOS не даёт приложению слушать сеть в фоне.
    - **Уже настроенный сервер** в той же сети замечает новый и рассылает событие подключённым клиентам (SRV-011).
    - **Пуш-релей — только в подписке Kinolune+** (решение владельца 2026-12-01; реализация через `Notifier`/SUB-013, доступность решает `Entitlements`/SUB-002): маленький наш сервис на бэкенде (SUB-024): приложение регистрирует пуш-токен вместе с отпечатком внешнего IP сети (хэш, TTL 24 ч), новый сервер при первом запуске сообщает релею «я появился» из той же сети, релей шлёт пуш устройствам подписчиков с тем же отпечатком. Из-за CGNAT совпадение IP может задеть соседей, поэтому в пуше нет данных о сервере, а приложение при открытии проверяет mDNS, что сервер действительно в его сети, и иначе молча закрывает уведомление. Без подписки работают бесплатные пути: агент на компьютере, проверка LAN на Android, событие от уже настроенного сервера, уведомление внутри открытого приложения. Сейчас — заготовка: интерфейс и выключенная реализация, релей с фейковыми APNs/FCM в тестовом контейнере; нужны учётки Apple Developer (APNs) и Firebase (FCM) владельца.
  - deps: SRV-011, SRV-021 · size: L · parallel: yes · веха: M4 · ref: запрос владельца 2026-12-01, SUB-013, SUB-032
  - done when: тесты: фейковый ненастроенный сервер в сети — фоновый агент на компьютере показывает уведомление при закрытом приложении, нажатие открывает мастер; Android-проверка LAN находит сервер и показывает уведомление; релей (локальный контейнер) с фейковыми APNs/FCM отправляет пуш только устройствам с тем же отпечатком сети; приложение отбрасывает уведомление, если сервер не найден в LAN; без подписки (`Entitlements`) и при выключенной настройке релей не вызывается. Реальные пуши на iPhone и Android — после учёток владельца.
  - Сделано 2026-12-02 (ADR-0192): одна ссылка `kinolune://setup?server=<id>` (только id; мастер открывается, если сервер найден в LAN устройства и ждёт настройки); `pa-server-notice` — наблюдатель mDNS, общий «уже показано» (`server-notices.json`), агент компьютера; Linux — тот же исполняемый файл с `--notice-agent` (раннер передаёт управление ядру без Flutter), уведомление freedesktop по D-Bus, автозапуск XDG, выключатель «Сообщать о новых серверах в сети» в «Настройки → Сервер»; Android — `ServerNoticeWorker` (WorkManager + NSD, только Wi-Fi); настроенный сервер шлёт `server.discovered` (`[discovery] watch_new_servers`), приложение показывает его в «Настройки → Сервер»; шов релея: `Entitlements`/`Notifier` в `pa-runtime`, `PushRelay` + `RelayGate`, прототип `tools/crates/push-relay` с фейковыми APNs/FCM в контейнере. Осталось: агент на Windows и macOS (нет своей идентичности уведомлений, как у TWI-009), Flatpak (портал Background), живая проверка NSD на телефоне, настоящие пуши — после учёток Apple/Firebase и бэкенда SUB-024.
- [x] **SRV-015** Хранилище и retention на сервере
  - Что: storage targets из `pa-storage`, квоты, корзина, дашборд занятости (по категориям, топ каналов по объёму, что удалится следующим).
  - deps: SRV-011, CORE-012 · size: M · parallel: yes · веха: M4 · ref: 04 §1.10
  - done when: при пересечении резерва задачи ставятся на паузу и приходит уведомление.
  - Сделано 2026-12-03 (ADR-0209): `server/src/storage.rs` — `pa-storage` на сервере (шлюз допуска, монитор, `cleanup`), цели из `[[storage.targets]]` и API, правила retention, корзина (восстановить, удалить), дашборд `GET /api/v1/storage` (цели и место, категории, топ групп-каналов, что удалит следующая чистка, ждущие задачи); при пересечении резерва задачи цели на паузе и администраторам приходит `storage.alert`, при освобождении — `ok` и задачи продолжаются (`server/tests/storage.rs`, свободное место симулировано `FakeFs`). API 1.10. Экран в приложении и веб-админке — отдельно.
- [ ] **SRV-016** [full] Twitch-задачи на сервере
  - Что: вход владельца через DCF в админке, токен в зашифрованном хранилище, мониторинг эфиров и запись по правилам (TWI-009, TWI-018).
  - deps: SRV-011, TWI-009, TWI-018 · size: M · parallel: yes · веха: M7 · ref: 04 §5.1.1, 06 §4.2
  - done when: сервер сам начинает запись в течение 2 минут после старта эфира.
  - Продолжение (запрос владельца 2026-11-25): если в семье есть сервер с этой задачей, кнопка «Записать» (TWI-035) предлагает «Записывать на сервере» — запись не зависит от включённого компьютера, готовая запись видна во всех клиентах.
- [x] **SRV-017** Нагрузочные тесты и безопасность сервера
  - Что: 5 одновременных direct play 4K, 2 транскода на N100, память в простое не больше 150 МБ на ARM; cargo-fuzz для Range, HLS и путей; по умолчанию сервер не слушает WAN, UPnP выключен.
  - deps: SRV-008 · size: M · parallel: yes · веха: M4 · ref: 04 §5.3
  - done when: отчёт нагрузки в `docs/dev/`; fuzz-цели в nightly CI.
  - Сделано 2026-12-02 (`docs/dev/server-load-security.md`): нагрузочный инструмент `cargo run -p pa-server --example load` (клиент приложения: Media API, direct play с моделью буфера плеера, HLS-транскоды, сокеты событий, RSS и процессор сервера); замер в контейнере на 4 ядрах: 5 × 4K 80 Мбит/с без просадок вместе с ~1250 запросами API/с и 20 сокетами событий, 2 транскода 4K HEVC → 1080p ×1,9–2,2, RSS 21–23 МБ в простое (x86_64 musl). 5 целей cargo-fuzz `server_*` (`Range`, токен и части HLS, пути, `Cues` Matroska, JSON `ffprobe`) в `fuzz.yml`, ночью по 30 мин. Ревью: предел соединений (1024 / 128 с адреса), доверие к loopback только самой машине (прокси, DNS rebinding и чужой `Origin` — BUG-041, BUG-042), защитные заголовки. Не проверено: N100 (нужен SRV-009, программно — около реального времени) и память на ARM.
- [x] **SRV-018** Сборки сервера
  - Что: бинарники для linux gnu и musl (x64, arm64), служба Windows, launchd на macOS, systemd unit, Docker multi-arch (amd64 и arm64) в GHCR с cosign; примеры с `/dev/dri` и NVIDIA CDI.
  - deps: SRV-001 · size: M · parallel: yes · веха: M4 · ref: 04 §4.4, 05 §4.3
  - done when: `docker run` и `systemctl start` поднимают сервер; образ подписан.
  - Сделано 2026-12-01 (#490, ADR-0184): образ `ghcr.io/denishumen/kinolune-server` (amd64/arm64) публикуется с main как `:edge` и подписывается keyless cosign в `server.yml` (своя сборка выпуска, без CI-011 — зависимость снята); `docker run`, compose и systemd-служба проверены на сервере сборки и в CI.
- [x] **SRV-019** Сервер сообщает «идёт просмотр» (для обновлений ОС)
  - Что: `GET /api/v1/system/activity` → `{busy, sessions, reason}`: сервер сам знает, что сейчас нельзя перезагружаться — идёт просмотр (отдаваемые потоки direct play/HLS/транскод и heartbeat-ы `pb.update` `playing` от клиентов через хаб синхронизации в пределах TTL), запись или загрузка Twitch, сканирование; `reason` — `playback`, `recording` или `scan`. Агент обновлений ОС (DIST-009) спрашивает его перед применением обновления и перед перезагрузкой и откладывает, пока занято. Доступен только с самой машины (loopback) без токена пользователя, с других адресов — отказ.
  - deps: SRV-001 · size: S · parallel: yes · веха: M8 · ref: DIST-009
  - done when: тесты: простой → не занят; heartbeat `playing` или `paused` → занят до истечения TTL, `stopped` → свободен; запрос не с loopback → отказ; эндпоинт в `docs/api/openapi.json` с контракт-тестом. Сделано: `server/src/activity.rs` (`ActivityGuard` для потоков, записей и сканов; `Hub::watching_now` — `playing` и `paused` в пределах `ttl_ms`, `stopped` сразу освобождает), отказ не с loopback и через прокси, API 1.1; тесты `server/tests/activity.rs`.

### 3.15. MUS — музыкальный плеер

- [x] **MUS-001** Музыкальная библиотека: схема и скан тегов
  - Что: Artist, ReleaseGroup, Release, Recording, Track (MBID), AudioFile, жанры, композиторы, вид «папки»; чтение тегов (ID3v2, Vorbis, MP4, APE через lofty), встроенные обложки и `folder.jpg`, мультидиск.
  - deps: LIB-001, LIB-003 · size: M · parallel: yes · веха: M6 · ref: 03 §5 (музыка), 01 §4.11
  - done when: коллекция из 5 000 треков индексируется; сборники разбираются правильно.
- [x] **MUS-002** Воспроизведение v1 через libmpv в аудиорежиме
  - Что: `gapless-audio`, `prefetch-playlist`, `replaygain=track|album` на десктопе и Android; на Apple — MPVKit audio.
  - deps: PLAY-002, MUS-001 · size: M · parallel: no · веха: M6 · ref: 02 §5.2 (вариант A)
  - done when: тестовый gapless-альбом без пауз на стыках (проверка по сэмплам).
- [x] **MUS-003** Очередь и плейлисты
  - Что: «Сейчас играет», Play Next, Add to Queue, «Далее из: …», история, shuffle и repeat, перетаскивание, «Сохранить как плейлист»; плейлисты и умные плейлисты [P1], импорт и экспорт M3U/M3U8; музыка — глобальное состояние: запуск видео ставит её на паузу.
  - deps: MUS-002 · size: M · parallel: yes · веха: M6 · ref: 01 §4.11 (очередь), §1.5
  - done when: unit-тесты модели очереди; очередь переживает перезапуск приложения.
- [x] **MUS-004** UI музыкальной библиотеки
  - Что: Home музыки (недавнее, часто слушаете, миксы), Library (плейлисты, артисты, альбомы, треки, жанры, композиторы, папки), чипы Hi-Res, Lossless, «Загружено»; страница альбома (бейдж формата, диски), страница артиста.
  - deps: MUS-001, UI-002 · size: L · parallel: yes · веха: M6 · ref: 01 §4.11
  - done when: golden-тесты на 4 плотностях.
- [x] **MUS-005** Now Playing и мини-плеер
  - Что: полноэкранный Now Playing (обложка или размытый фон, transport, выбор вывода, строка «FLAC · 24/96 · bit-perfect»); мини-плеер: капсула над tab bar на телефоне, нижняя панель на десктопе, плашка на TV.
  - deps: MUS-003, MUS-004 · size: M · parallel: yes · веха: M6 · ref: 01 §4.11
  - done when: мини-плеер виден во всех разделах, кроме видеоплеера. Сделано: `NowPlayingBar(style:)` в pa_player — капсула над вкладками (телефон), панель с «предыдущий/пауза/следующий», ползунком со временем и форматом (десктоп, планшет), плашка с фокусом пульта, OK и Play/Pause (ТВ); оболочка выбирает вид по раскладке, видеоплеер (полноэкранный маршрут) закрывает мини-плеер, после видео он на месте. «Сейчас играет»: строка формата из данных файла (`PlayRequest.audioFormat` из MUS-001, кодек движка как запасной), «bit-perfect» — только когда движок это подтверждает (`BitPerfectEngine`, появится с MUS-009) и нет ReplayGain/приглушения; кнопка «Вывод звука» открывает системный выбор (Android 14+ `MediaRouter2.showSystemOutputSwitcher`, 10–13 панель громкости, macOS и Windows — настройки звука; на Linux и iOS нет); «Показать очередь» на телефоне. Тесты — `pa_player/test/now_playing_test.dart`, `app/test/now_playing_test.dart`; каталог — MUS-82…89.
- [x] **MUS-006** Тексты песен
  - Что: USLT и SYLT, `.lrc` рядом с треком, LRCLIB с устройства (User-Agent, локальный кэш), построчная подсветка, переход по тапу на строку, полноэкранный режим.
  - deps: MUS-005 · size: M · parallel: yes · веха: M6 · ref: 01 §4.11, 03 §3.4
  - done when: LRC синхронизирован с точностью ±100 мс. Сделано: крейт `pa-lyrics` (SYLT/USLT/тег текста через lofty, `.lrc` рядом с треком через pa-vfs, в т.ч. SMB/WebDAV), LRCLIB с устройства (User-Agent проекта, кэш на диске, выключатель в настройках), разбор LRC с offset и несколькими метками, подсветка строки с автопрокруткой, переход по нажатию и с пульта, полноэкранный режим, «Текст не найден» (ADR-0158).
- [ ] **MUS-007** Системная интеграция аудио
  - Что: Android — Media3 MediaLibraryService (фон, уведомление, Bluetooth); iOS — AVAudioSession `.playback`, MPNowPlayingInfoCenter, MPRemoteCommandCenter; десктоп — общие с видео SMTC, MPRIS и macOS Now Playing.
  - deps: MUS-002, PLAY-AND-008, PLAY-DSK-006 · size: M · parallel: yes · веха: M6 · ref: 02 §5.3
  - done when: управление с экрана блокировки и гарнитуры на всех платформах.
- [ ] **MUS-008** Свой аудиодвижок `pa-audio`
  - Что: FFmpeg-декод → rubato → кольцевой буфер → cpal (shared); настоящий gapless с учётом delay и padding (iTunSMPB, LAME header), crossfade 0–12 с (внутри альбома выключается), ReplayGain с pre-amp и защитой от клиппинга, R128 для Opus.
  - deps: MUS-002, PLAY-001 · size: L · parallel: no · веха: M6 · ref: 02 §5.1–5.2 (вариант B)
  - done when: стык треков совпадает сэмпл в сэмпл с эталоном на тестовых файлах.
- [ ] **MUS-009** Bit-perfect вывод
  - Что: WASAPI exclusive (Windows), CoreAudio hog mode и смена nominal sample rate (macOS), ALSA `hw:` или PipeWire с `allowed-rates` (Linux), Android 14+ `MIXER_BEHAVIOR_BIT_PERFECT` для USB-DAC; индикатор в UI.
  - deps: MUS-008 · size: L · parallel: yes · веха: M6 · ref: 02 §5.2 (bit-perfect)
  - done when: loopback-тест или USB-DAC с индикацией частоты подтверждает bit-perfect на трёх десктопных ОС.
- [ ] **MUS-010** DSD
  - Что: DSF и DFF → PCM 176.4 кГц по умолчанию; DoP на десктопе в эксклюзивном режиме; native DSD через ASIO — [P2].
  - deps: MUS-009 · size: M · parallel: yes · веха: M6 · ref: 02 §5.1
  - done when: DSD64 проигрывается в PCM и через DoP на совместимом DAC.
- [ ] **MUS-011** Обёртки `pa-audio` для систем
  - Что: Media3 SimpleBasePlayer (Android) и AVAudioSourceNode (Apple), чтобы сохранить системную интеграцию из MUS-007.
  - deps: MUS-008, MUS-007 · size: M · parallel: yes · веха: M6 · ref: 02 §5.3
  - done when: Bluetooth-кнопки и экран блокировки работают со своим движком.
- [x] **MUS-012** Музыка из Plex, Jellyfin и Subsonic, офлайн-альбомы [P1]
  - Что: удалённые музыкальные библиотеки в общей модели; загрузка альбомов и плейлистов через pa-jobs.
  - deps: MUS-001, NET-014, NET-016, CORE-011 · size: M · parallel: yes · веха: M6 · ref: 01 §1.5 (музыка)
  - done when: альбом из Navidrome скачивается и играет офлайн.
  - Сделано (ADR-0130): Subsonic/Navidrome, Jellyfin и Emby — музыка как дерево файлов, плейлисты сервера зеркалятся сканом в аудиоплейлисты (только чтение), «Скачать альбом/плейлист» через офлайн-копии; тест на Navidrome — альбом и плейлист играют с остановленным сервером. Plex (NET-012, ADR-0131): музыкальные библиотеки — тем же деревом файлов, аудиоплейлисты сервера — в `SourceManager::server_playlists`; проверено на синтетических ответах (`pa-catalog/tests/plex.rs`), офлайн-копии — общим путём NET-019.
- [ ] **MUS-013** Android Auto [P2]
  - Что: дерево MediaLibrarySession, медиашаблон, прохождение ревью Google Play.
  - deps: MUS-007 · size: M · parallel: yes · веха: M10 · ref: 02 §5.3
  - done when: проходит Desktop Head Unit; ревью Play одобрено.
- [ ] **MUS-014** CarPlay Audio [P2]
  - Что: CPListTemplate и CPNowPlayingTemplate; entitlement `com.apple.developer.carplay-audio` (заявка в PKG-012).
  - deps: MUS-007, PKG-012 · size: M · parallel: yes · веха: M10 · ref: 02 §5.3
  - done when: работает в симуляторе CarPlay; entitlement получен.
- [x] **MUS-015** Продолжение музыки на другом устройстве, скробблинг, эквалайзер [P1/P2]
  - Что: синхронизация очереди и позиции (по аналогии со Spotify Connect, через SYNC); Last.fm и ListenBrainz с ключом пользователя [P2]; эквалайзер [P2].
  - deps: MUS-003, SYNC-003 · size: M · parallel: yes · веха: M6 · ref: 01 §4.11, §1.5
  - done when: очередь продолжается на втором устройстве с той же позиции. Сделано: эфемерное сообщение `music` (push/pull, очередь запечатана ключом семьи, `pa_sync::music`), «Продолжить на…» и «Забрать сюда» на экране «Музыка» и поверх Now Playing, треки находятся в медиатеке приёмника по тегам, старт с той же секунды + время в пути; `pa-scrobble` в ядре: Last.fm (десктопный вход, свой ключ или ключ сборки `PA_LASTFM_*`) и ListenBrainz (токен), правила 50 %/4 мин/30 с, офлайн-очередь с повторами; 10-полосный эквалайзер с пресетами и предусилением на LGPL-фильтрах (`lavfi`), по профилю, выключен по умолчанию (ADR-0156).
- [x] **MUS-016** Аудиорежим MPVKit на Apple (`AudioKit`)
  - Что: часть MUS-002 для Apple: `clients/apple/AudioKit` на MPVKit (LGPL) с тем же профилем, что `AudioProfile` в `pa_player` (gapless, prefetch, ReplayGain track/album/auto, pre-amp, защита от клиппинга); проверка стыков по сэмплам, как в `gapless_libmpv_test.dart`.
  - deps: MUS-002, PLAY-APL-001 · size: S · parallel: yes · веха: M6 · ref: 02 §5.2 (вариант A), ADR-0024
  - done when: XCTest на macOS проигрывает тестовый альбом через MPVKit без пауз на стыках (проверка по сэмплам). Сделано 2026-12-03: Swift-пакет `clients/apple/AudioKit` (модуль `AlphaAudioKit`, без конфликта со сторонней AudioKit) на `MPVLGPL` — нашей LGPL-2.1-сборке libmpv вместо MPVKit (PLAY-APL-013): `AudioProfile` — близнец профиля `pa_player` (gapless, prefetch, ReplayGain track/album/auto, pre-amp, защита от клиппинга, fallback), `AudioPlayer` — очередь как плейлист mpv в аудиорежиме. XCTest `GaplessTests` — порт `gapless_libmpv_test.dart` (`ao=pcm`, сравнение по сэмплам: WAV, FLAC, MP3, Opus, теги ReplayGain, контроль без gapless); AAC в MP4 пропущен (известная проблема libmpv, MUS-008). Проверено на Linux (libmpv дистрибутива в Docker): 12 тестов зелёные. XCTest на macOS — job `audiokit` в `apple-core.yml` (после слияния); эквалайзер MUS-015 в профиль Swift пока не перенесён.
- [x] **MUS-017** Распознавание музыки по звуку (AcoustID/Chromaprint)
  - Что: треки без тегов или с мусорными тегами распознаются по акустическому отпечатку (Chromaprint, LGPL/MIT, в своей сборке) → AcoustID → MusicBrainz recording/release; только по согласию (переключатель), ключ проекта или пользователя по LEGAL-002; группировка по альбому, совместное решение по папке; на проверку — неуверенные.
  - deps: META-021, LEGAL-002 · size: M · parallel: yes · веха: M6 · ref: запрос владельца 2026-11-17, 03 §3.4
  - done when: тест на записанных ответах AcoustID: папка треков без тегов собирается в верный альбом с номерами треков; без согласия запросов нет. Сделано 2026-12-03 (ADR-0210): ядро — `pa_metadata::acoustid` (ключ проекта `PA_ACOUSTID_APP_KEY` или свой, 3 запроса/с, ключ вне кэша), отпечаток `rusty-chromaprint` (MIT, без LGPL-линковки) по звуку из LGPL FFmpeg `pa-probe`, `Catalog::recognize_music_by_sound` с решением по папке (альбом, а не сборник; номера дисков и треков из релиза), неуверенное — `music_sound_review`/`accept_music_sound`/`dismiss_music_sound`, таблица `music_sound_matches`; тест `pa-catalog/tests/music_sound.rs` на записанных (синтетических) ответах. Не сделано: переключатель и свой ключ в настройках приложения, фоновый запуск после скана, экран «на проверку» (FRB/UI); регистрация приложения AcoustID и Secret — владелец.
- [x] **MUS-018** Аудиокниги: медиатека и плеер
  - Что: тип не выбирается — аудиокниги находит классификатор LIB-025 (ADR-0099); книга = папка mp3/flac/ogg или файл m4b/m4a с главами; автор, чтец, серия, номер в серии; отдельная вкладка; плеер: главы, скорость 0,5–3×, таймер сна, прыжки ±30 с, своё место для каждой книги (синхронизация прогресса через SYNC), продолжение с последнего места; на телефоне — фон и экран блокировки, Android Auto/CarPlay позже.
  - deps: MUS-003, LIB-007 · size: L · parallel: yes · веха: M6 · ref: запрос владельца 2026-11-17
  - done when: тесты: папка с частями и m4b с главами становятся книгами с главами; место сохраняется и синхронизируется; скорость и таймер сна работают.
- [x] **MUS-019** Аудиокниги: распознавание и метаданные
  - Что: разбор имён папок и файлов (`Автор - Название (Чтец)`, номер в серии), теги (album/artist/composer/`©nrt`), сопоставление с открытыми базами (Open Library, Google Books — по LEGAL-002; Audible-данные не использовать), обложки, описание; русскоязычные издания; на проверку — неуверенные.
  - deps: MUS-018, LEGAL-002 · size: M · parallel: yes · веха: M6 · ref: запрос владельца 2026-11-17
  - done when: корпус из 100 реальных структур аудиокниг (анонимизированный) распознаётся ≥ 90 % без тихих ошибок > 1 %.
- [ ] **MUS-020** Аудио-CD в FLAC одним нажатием (blocked: LEGAL-011)
  - Что: запрос владельца 2026-11-19, ADR-0139. Копирование аудио-CD (CD-DA, без защиты) в FLAC: Disc ID → MusicBrainz (альбом, треки, обложка; CD-Text — запасной путь), проверка AccurateRip/CTDB, коррекция смещения привода, повтор чтения при ошибках; альбом сразу в музыке с отметкой «с диска».
  - deps: LIB-026, MUS-012 · size: M · parallel: yes · веха: M14 · ref: запрос владельца 2026-11-19, ADR-0139
  - done when: тест на образе CD (cue/bin): треки совпадают побайтно с эталоном, метаданные из записанного ответа MusicBrainz; альбом виден в музыке.

### 3.16. TWI — Twitch

- [x] **TWI-001** `pa-twitch`: клиент Helix
  - Что: users, channels/followed, streams/followed, streams, channels, videos, clips, games и games/top, search, schedule, chat emotes, badges, color, settings; token bucket по заголовкам `Ratelimit-*`; курсорная пагинация с дедупликацией.
  - deps: CORE-006 · size: M · parallel: yes · веха: M7 · ref: 06 §1.1, §1.4
  - done when: тесты на записанных ответах; 429 обрабатывается корректно.
- [x] **TWI-002** Вход через Device Code Flow
  - Что: публичный client_id без секрета; QR и `user_code`; опрос токена; refresh заранее (меньше 10 мин до истечения) и строго по одному; повторный вход после 30 дней неактивности; отдельный токен на каждое устройство в SecretStore; минимальные scope.
  - deps: TWI-001, CORE-007 · size: M · parallel: yes · веха: M7 · ref: 06 §1.3, 04 §5.1.1
  - done when: тест гонки refresh; токены не появляются в логах и sync-журнале.
- [ ] **TWI-003** Прототип режима «без логина»
  - Что: локальное избранное плюс публичные данные через GQL против обязательного входа через DCF; оценка рисков и отчёт для DEC-006; проверка пунктов «[ПРОВЕРИТЬ]» из 06.
  - deps: TWI-001, TWI-004 · size: M · parallel: yes · веха: M7 · ref: S §6, 06 §1.3
  - done when: отчёт в `docs/adr/`, решение DEC-006 принято.
- [x] **TWI-004** Воспроизведение: GQL → usher и удалённый конфиг
  - Что: PlaybackAccessToken → master playlist для live и VOD; `supported_codecs` по возможностям устройства; выбор качества и audio_only; client-id и хэши persisted queries — в секции `twitch` файла `config/remote-config.json` (подпись minisign, CORE-014, ADR-0039); флаги `twitch.gql_playback`, `chapters_gql`, `chat_replay`, `archive`, `player=embed`; kill-switch по версии приложения.
  - deps: TWI-001, CORE-014 · size: M · parallel: yes · веха: M7 · ref: 06 §2.1, §2.6–2.7
  - done when: live и VOD играют на десктопе; при смене конфига функция выключается без релиза.
- [x] **TWI-005** Запасной режим: официальный embed
  - Что: WebView с `player.twitch.tv` на iOS, Android и десктопе (параметр `parent` — страница-обёртка на GitHub Pages); на tvOS недоступен.
  - deps: TWI-004 · size: M · parallel: yes · веха: M7 · ref: 06 §2.2
  - done when: при флаге `player=embed` live и VOD играют с синхронизацией позиции через JS API.
- [x] **TWI-006** Live: низкая задержка и реклама «как есть»
  - Что: prefetch-сегменты, индикатор задержки, кнопка «К эфиру», DVR в пределах окна плейлиста, «Смотреть с начала эфира» через VOD текущего стрима; распознавание рекламы по EXT-X-DATERANGE, плашка «Реклама · 0:15», запрет перемотки во время рекламы; никакой блокировки рекламы.
  - deps: TWI-004, PLAY-003 · size: M · parallel: yes · веха: M7 · ref: 06 §2.4, §6.4
  - done when: тест подтверждает, что рекламные сегменты не отбрасываются; задержка в low-latency-режиме меньше 5 с.
- [x] **TWI-007** Модель данных Twitch в библиотеке
  - Что: Streamer, Category, Favourite, LiveSession, Video, CategorySegment, Clip, TwitchAsset, ChatLog, RecordRule; миграции; секция «Стримы» (стример — как сериал, VOD — как эпизод).
  - deps: LIB-001, TWI-001 · size: M · parallel: yes · веха: M7 · ref: 06 §5.1, §5.3
  - done when: миграции и тесты запросов; поиск FTS5 индексирует VOD и стримеров.
- [x] **TWI-008** Главы и категории VOD
  - Что: свой таймлайн из `channel.update`, `stream.online` и `stream.offline` (EventSub WebSocket или поллинг) для мониторимых каналов; GQL `moments` — по возможности, с вечным кэшем; запасной вариант — текущая категория с пометкой «≈»; фильтр VOD по категории.
  - deps: TWI-007, TWI-004 · size: M · parallel: yes · веха: M7 · ref: 06 §2.3
  - done when: фильтр «VOD, где была игра X» находит VOD по главам, а не по текущей категории канала.
- [x] **TWI-009** Уведомления «X в эфире» без облака
  - Что: EventSub WebSocket с токеном пользователя (≈ 10 каналов из-за лимита стоимости) плюс поллинг `streams/followed` раз в 60–120 с на сервере, десктопе и Android (опционально в фоне); локальные уведомления; на iOS — только при активном приложении или BGAppRefresh, это честно указано в UI.
  - deps: TWI-002, TWI-007 · size: M · parallel: yes · веха: M7 · ref: 06 §1.2, S §6
  - done when: уведомление приходит не позже чем через 2 минуты после начала эфира на десктопе и сервере. Итог: крейт `pa-twitch-live` (ADR-0174); на выдуманном Twitch с EventSub-сервером — EventSub < 2 с, поллинг ≤ 85 с от сети и ≤ 115 с от батареи при задержке списка Twitch 25 с; Android — пока процесс жив, иначе WorkManager раз в 15 мин и позже; на живом Twitch не проверялось (нет client id); подключение к медиасерверу — SRV-016.
- [x] **TWI-010** Live-чат: абстракция ChatSource
  - Что: анонимный IRC по WebSocket (`justinfan…`, только чтение); с логином — EventSub `channel.chat.message` и `POST /helix/chat/messages`; нормализованная модель ChatMessage; события модерации (удаление, бан, таймаут, режимы чата).
  - deps: TWI-002 · size: M · parallel: yes · веха: M7 · ref: 06 §3.1, §3.3
  - done when: тесты разбора IRCv3 и EventSub на записанных сообщениях.
- [x] **TWI-011** Эмоуты и бейджи
  - Что: Twitch (включая анимированные), 7TV (актуальная версия API — проверить; zero-width; EventAPI), BTTV, FFZ; кэш emote-map на 1 ч и дисковый кэш; анимация декодируется один раз на эмоут.
  - deps: TWI-010 · size: M · parallel: yes · веха: M7 · ref: 06 §3.2
  - done when: чат крупного канала со 100 сообщениями в секунду не загружает CPU больше чем на 15 % на среднем телефоне. Итог: ядро — 0,02–0,13 % ядра CPU сервера на минуту чата; замер на телефоне вместе с отрисовкой — в TWI-012; 7TV/BTTV/FFZ — TWI-023.
- [x] **TWI-012** Отрисовка чата
  - Что: кольцевой буфер на 500–1000 сообщений, батчинг отрисовки каждые 100–200 мс, пауза при прокрутке вверх, прореживание на TV; блок-лист, фильтр слов, подсветка упоминаний, «скрыть ботов»; ввод с автодополнением @ и эмоутов.
  - deps: TWI-011, UI-001 · size: M · parallel: yes · веха: M7 · ref: 06 §3.3–3.4
  - done when: widget-тесты; на TV-плотности чат читается с 3 м (шрифт ≥ 28 pt); чат 100 сообщений/с (эмоуты и бейджи TWI-011) не загружает CPU среднего телефона больше 15 %. Итог: на эмуляторе Android 14 x86_64 (4 vCPU, программная отрисовка swiftshader, profile-сборка) 100 сообщений/с в течение 60 с — 13 % одного ядра (3,3 % всех ядер), с остановленной анимацией эмоутов — 6,7 %, TV-плотность с прореживанием — 5,5 %; на реальном телефоне не замерялось. Блок-лист, фильтры, упоминания и ввод — TWI-024.
- [x] **TWI-013** UI раздела Twitch (Flutter) и брендинг
  - Что: главная модуля (Live now, избранное с кольцом LIVE, «Продолжить», новые VOD с пометкой «удалится через N дней», скачанное, «Скоро в эфире», категории), Following, страница стримера (VOD с полосой глав, хайлайты, клипы, расписание), поиск; модуль называется «Стримы», есть «Открыть на Twitch», атрибуция; sub-only VOD — с замком и deeplink.
  - deps: TWI-007, TWI-008, UI-007, DEC-006 · size: L · parallel: yes · веха: M7 · ref: 06 §6.2–6.3, §1.5, 01 §2.6
  - done when: golden-тесты на 4 плотностях; без логина работает локальное избранное (или DCF — по DEC-006).
- [x] **TWI-014** Плеер Twitch
  - Что: чат сбоку, снизу или поверх видео в зависимости от форм-фактора, режим «театр», скорость 0.5–3×, PiP, «только звук» через музыкальный мини-плеер, тост рейда (без автоперехода).
  - deps: TWI-013, TWI-006, TWI-012 · size: M · parallel: yes · веха: M7 · ref: 06 §6.4, §3.4
  - done when: ручной чек-лист на телефоне, планшете, десктопе и Android TV; на десктопе нативное воспроизведение live и VOD через TWI-004 с подписанным конфигом владельца (живой Twitch в TWI-004 не проверялся).
- [ ] **TWI-015** Ключи синхронизации и выбор источника
  - Что: `twitch:vod:<id>` для онлайн-просмотра и для файла; `twitch:rec:<stream_id>` с маппингом смещения на VOD; для live — «сейчас смотрю канал X»; порядок источников: файл на устройстве → сервер в LAN → сервер через iroh → онлайн.
  - deps: TWI-007, SYNC-003 · size: M · parallel: yes · веха: M7 · ref: 06 §5.2, 04 §1.8
  - done when: VOD, начатый онлайн на телефоне, продолжается из файла на сервере на TV с точностью ≤ 2 с.
  - Продолжение (запрос владельца 2026-11-25): live-часть («сейчас смотрю канал X» — `twitch:live:<login>`, `user_id`, `latency_ms` в `pb.update`) делается раньше в TWI-038 для чата на телефоне; здесь остаются ключи VOD и записей и выбор источника.
- [x] **TWI-016** [full] Чат-replay VOD онлайн
  - Что: GQL `VideoCommentsByOffsetOrCursor` за флагом, формат JSON TwitchDownloader, синхронизация по таймкоду (бинарный поиск), задержка ±N с.
  - deps: TWI-012, TWI-004 · size: M · parallel: yes · веха: M7 · ref: 06 §2.5, §3.4
  - done when: при перемотке чат перерисовывается и совпадает с позицией видео. Сделано (ADR-0174): ядро `pa_twitch::chat_replay` (только full) — GQL `VideoCommentsByOffsetOrCursor` за флагом `twitch.chat_replay` и хэшем из конфига, страницы по offset вокруг позиции (продолжение по offset, внутри одной секунды — по курсору), кэш интервалов, формат JSON TwitchDownloader (и `.json`/`.chat.json.gz` рядом со скачанным VOD — офлайн; загрузчик TWI-017 сохраняет чат рядом), удалённые модераторами не показываются; `CoreChatReplay` рендерит как живой чат (бейджи, эмоуты Twitch и 7TV/BTTV/FFZ, фильтры); в нативном плеере на компьютере чат сбоку с изменяемой и запоминаемой шириной, «театр» — поверх видео, бинарный поиск по позиции, перемотка перерисовывает окно, пауза и скорость следуют плееру, задержка ±1 с до ±30 с, «Чат записи недоступен» при отказе GQL. Тесты: `pa-twitch/tests/chat_replay.rs` (фикстуры GQL → парсер, страницы, перемотка), тесты `pa-frb`, `app/test/twitch_chat_replay_test.dart` (синхронизация, панель, плеер на компьютере, store без replay); каталог TWI-140…TWI-145. С живым Twitch не проверялось; флаг в конфиге выключен до проверки владельцем.
- [x] **TWI-017** [full] Загрузчик VOD
  - Что: HLS-сегменты в 4–8 потоков, докачка по битовой карте сегментов, muted-сегменты помечаются, частичная загрузка (только глава), ремукс в MKV по умолчанию или MP4, ffmetadata (теги `TWITCH_*`, главы), вложения (обложка, аватар), сайдкары (`.chat.json.gz`, `.info.json`, `-thumb.jpg`), проверка ffprobe, атомарный rename; код только под cargo feature `twitch-archive`.
  - deps: TWI-004, CORE-011, CORE-012, CORE-013 · size: L · parallel: yes · веха: M7 · ref: 06 §4.1
  - done when: 3-часовой VOD скачивается с докачкой после kill; длительность сходится с Helix в пределах 2 %.
- [x] **TWI-018** [full] Запись live
  - Что: старт по `stream.online` или поллингу; опрос плейлиста, дедупликация по MEDIA-SEQUENCE, файлы по 1–2 ч, обработка DISCONTINUITY; параллельная запись чата с program-date-time; главы из `channel.update`; финализация; опциональная замена записи официальным VOD.
  - deps: TWI-017, TWI-009, TWI-010 · size: L · parallel: yes · веха: M7 · ref: 06 §4.2
  - done when: 6-часовой эфир записан без пропусков при одном обрыве сети; чат синхронизирован с точностью ±2 с.
  - Примечание (ADR-0062, из TWI-017): монитор места `pa-storage` сейчас ставит на паузу `resources` любые запущенные задачи места, в том числе live-запись, а эфир, который не записан сейчас, потерян. Live-записи (`priority::LIVE`) должны получать приоритет при нехватке места (сначала пауза фоновых загрузок), а перед паузой live-записи монитор должен очищать корзину (`purge_trash`) места — это решение владельца (ADR-0062: «корзина автоматически не очищается раньше 7 дней»).
- [x] **TWI-019** [full] Хранилище, имена файлов, импорт, правила записи
  - Что: раскладка `<login> [<user_id>]/ГГГГ/…` с настраиваемым шаблоном и санитизацией для Windows и SMB; дедупликация по video_id, stream_id и slug; импорт архивов yt-dlp, streamlink и TwitchDownloader; UI правил записи с retention (по умолчанию 14 дней или 10 эфиров) и предупреждением о ToS при включении.
  - deps: TWI-017 · size: M · parallel: yes · веха: M7 · ref: 06 §4.3, §2.7
  - done when: импорт папки TwitchDownloader сопоставляет файлы по video_id и подтягивает главы. Итог: ADR-0174; шаблоны имён с id в конце, импорт TwitchDownloader/yt-dlp/streamlink и своих `.info.json` в `twitch_assets` с главами и чатом, дедупликация, правила записи и AutoRecord на мониторе TWI-009 в приложении, библиотека записей и настройки места; проверено на файлах-фикстурах и фейках, с живым Twitch не проверялось.
- [ ] **TWI-020** Канареечный тест Twitch в nightly CI
  - Что: проверка live, VOD, глав и чат-replay на публичном канале; при сбое — автоматический issue с типом ошибки (`gql_hash_invalid`, `integrity_required`, `usher_403`) и черновик правки remote-config.
  - deps: TWI-004, TWI-010 · size: S · parallel: yes · веха: M7 · ref: 06 §2.6–2.7 п.5
  - done when: искусственно испорченный хэш вызывает открытие issue. Сделано частично 2026-12-03: пример `twitch_canary` в pa-twitch (live и VOD через `PlaybackAccessToken` → usher, главы, `VideoMetadata`, чат-replay, панели; цели — топ эфиров и их архивы, кандидат с `usher_403`/`unavailable`/`not_found` заменяется следующим), `tools/ci/twitch_canary_issue.py` (issue с меткой `twitch-canary`, типом ошибки и неподписанным черновиком remote-config с выключенной функцией; повтор — комментарий в открытый issue) и ночной `twitch-canary.yml` (только расписание и ручной запуск, облачный раннер, без секретов, `issues: write` только у задачи отчёта); `docs/dev/twitch-canary.md`. На живом Twitch с сервера сборки: все проверки зелёные, `--break-hash PlaybackAccessToken` даёт `gql_hash_invalid` у `live` и `vod`, текст issue проверен `--dry-run`. Осталось после слияния: учебный запуск `gh workflow run twitch-canary.yml -f break_hash=PlaybackAccessToken` открывает issue на GitHub.
- [ ] **TWI-021** Twitch на Android TV
  - Что: вход по QR, «Войти с телефона» (код уходит на телефон через локальный sync), живое превью при фокусе дольше 1 с, инфо-панель свайпом вниз, «Ответить» — карточка на телефоне.
  - deps: TWI-013, TV-002, SYNC-006 · size: M · parallel: yes · веха: M7 · ref: 06 §6.5
  - done when: весь сценарий проходится пультом; сообщение в чат отправляется с телефона.
  - Продолжение (запрос владельца 2026-11-25): «Ответить — карточка на телефоне» и сообщение с телефона делаются общим механизмом второго экрана TWI-038 (чат и «Ссылки канала» на телефоне, пузырь TWI-039 на ТВ); здесь остаются только раскладка и пульт Android TV. В deps добавить TWI-038.
- [x] **TWI-022** Мультипросмотр 2–4 стримов [P2]
  - Что: сетка из нескольких live на десктопе и TV, переключение звука.
  - deps: TWI-014 · size: M · parallel: yes · веха: M10 · ref: 06 §6.4
  - done when: 4 потока 720p на десктопе без рассинхрона. Сделано: экран мультипросмотра на компьютере и ТВ (до 4 эфиров), на планшете до 2, на телефоне подсказка; раскладки «Рядом», «Сетка 2×2», «Один крупный»; звук у одного эфира (клик или OK), остальные без звука; потолок качества 720p при двух и четырёх, 1080p у крупного и 480p у маленьких; стрелки, OK и «Назад» на пульте; чат эфира со звуком сбоку на компьютере; нативные плитки (низкая задержка с догоном) или встроенный плеер Twitch там, где WebView показывает несколько (Android, iOS, macOS), иначе объяснение; ADR-0149; widget-тесты на раскладки, звук, качество и фокус на ТВ. Замер 4×720p без рассинхрона на живом Twitch не делался.
- [x] **TWI-023** Сторонние эмоуты 7TV, BetterTTV, FFZ в чате
  - Что: решение владельца 2026-11-20 — приоритет поднят с P2: эмоуты 7TV и BetterTTV есть почти у каждого стримера, без них чат выглядит сломанным. Провайдеры поверх `AssetStore` (TWI-011): 7TV (включая анимированные и zero-width), BetterTTV, FFZ — глобальные наборы и наборы канала, кэш на диске, обновление набора канала при смене эмоутов. **Включено по умолчанию**, отключается в расширенных настройках чата. Только после проверки условий API каждого провайдера (кэш, показ в стороннем клиенте); провайдер с запрещающими условиями не подключаем.
  - deps: TWI-011, LEGAL-002 · size: M · parallel: yes · веха: M10 · ref: 06 §3.2, docs/legal/providers.md §2.4
  - done when: условия каждого провайдера записаны в docs/legal/providers.md; в live-чате и при повторе чата эмоуты 7TV/BTTV/FFZ показываются картинками (анимированные — анимацией, zero-width — поверх соседнего эмоута); тесты на фикстурах; чат крупного канала не превышает бюджет CPU из TWI-012; скриншоты чата на телефоне, компьютере и ТВ. Сделано: условия 7TV, BTTV и FFZ записаны (§2.4, подключены все три; FFZ — без хостинга и перераздачи), ADR-0141; ядро сопоставляет эмоуты по словам, zero-width рисуется поверх предыдущего эмоута, наборы канала обновляются (7TV EventAPI, BTTV/FFZ раз в 10 мин), кэш списков ≤ 24 ч; переключатель в «Расширенных» настройках чата, по умолчанию включён; тесты на записанных ответах; CPU на эмуляторе Android 14 x86_64 (4 vCPU, swiftshader, profile, 100 сообщений/с, 60 с) — 10,4–12,0 % одного ядра с эмоутами 7TV/BTTV/FFZ против 7,7–9,7 % без них, в бюджете 15 %; рендер ядра с набором ~1200 эмоутов — 2,2 мс на минуту чата; скриншоты — widget-рендер. С живыми провайдерами в приложении и в повторе чата (TWI-016 ещё нет) не проверялось.
- [x] **TWI-024** Фильтры и ввод в чате
  - Что: блок-лист пользователей (локально без логина, Helix `user:manage:blocked_users` с логином), фильтр слов, подсветка упоминаний, «скрыть ботов» (локальный список), поле ввода с автодополнением @ и эмоутов, плашка режимов комнаты (slow/sub/emote-only) над полем ввода; поверх чата TWI-012.
  - deps: TWI-012 · size: M · parallel: yes · веха: M7 · ref: 06 §3.3
  - done when: widget-тесты на фильтры и автодополнение; сообщение отправляется через EventSub-источник на фикстурах. Итог: фильтры (блок-лист, слова и regex со скрытием или маскированием, упоминания, боты) применяет ядро до рендеринга; настройки хранятся по профилю на устройстве; синхронизация блок-листа с Helix `user:manage:blocked_users` не сделана; отправка проверена на записанных ответах Helix, с живым Twitch не проверялась.
- [x] **TWI-025** [full] Live DVR по окну плейлиста и «Смотреть с начала эфира»
  - Что: перемотка назад в пределах всего окна live-плейлиста (сейчас — только в пределах кэша плеера, TWI-006), «Смотреть с начала эфира» через VOD текущего стрима с автопереходом на live при догоне; перемотка во время рекламы запрещена (`seek_allowed` из TWI-006).
  - deps: TWI-006, TWI-004 · size: M · parallel: yes · веха: M7 · ref: 06 §6.4
  - done when: на локальном тестовом потоке перемотка на 60 с назад в пределах окна и обратно к эфиру; переход VOD → live при догоне проверен тестом. Сделано: прокси ядра держит окно live-плейлиста до 30 мин и перематывает по нему (`seek`, обрезка плейлиста под `live_start_index`), во время рекламы перемотки нет, прыжок вперёд не обходит непоказанную рекламу; шкала окна, «−N мин», «В эфир», ←/→ ±10/±30 с, End; «Смотреть с начала эфира» — VOD стрима через Helix с нуля и переход в live с той же минуты при догоне; тесты `pa-twitch` (`tests/live.rs`, юнит-тесты прокси), `live_controller_test.dart`, `twitch_live_dvr_test.dart`; ADR-0155.
- [x] **TWI-026** [full] Архив стримов как сериал: стример → игра → части
  - Что: запрос владельца 2026-11-19 — свой клиент Twitch удобнее официального. Сохранённые эфиры и VOD (TWI-017/018/019) показываются как медиатека: стример → игры → «Прохождение X» с частями по порядку (стримы одной игры подряд группируются, номер части, «предыдущая/следующая часть»); поиск и фильтры по стримеру, игре, дате и названию; календарь эфиров; видно, что раньше, что позже, где остановился.
  - deps: TWI-008, TWI-019 · size: M · parallel: yes · веха: M7 · ref: запрос владельца 2026-11-19
  - done when: тест на фикстурах: 12 эфиров одной игры подряд с перерывами собираются в «Прохождение» из 12 частей в порядке дат; поиск по игре/стримеру/дате находит нужные; скриншоты телефон, компьютер, ТВ. Сделано: категории сохранённых файлов из ядра (`pa-twitch-archive`, FRB), группировка `TwitchArchiveLibrary` (стример → прохождения игры с номерами частей, длинный перерыв — новое прохождение, запись и VOD одного эфира — одна часть), поиск по игре/стримеру/дате/названию, фильтры и календарь эфиров; вкладка «Медиатека» в «Записях и загрузках», страница прохождения с «Продолжить · часть N» и автопереходом на следующую часть; прогресс записей по ключу `twitch:rec:` в ядре. Тесты `twitch_archive_library_test.dart`, `twitch_archive_library_screen_test.dart` (скриншоты телефон, компьютер, ТВ), `pa-catalog/tests/twitch_progress.rs`.
- [x] **TWI-027** Быстрый переход по стриму: «Пропустить болтовню»
  - Что: запрос владельца 2026-11-19. Кнопка «К игре» / «Пропустить болтовню» — переход к началу первой игровой главы (TWI-008: смена категории с Just Chatting на игру), полоса глав на таймлайне с иконками игр, переход между главами пультом (вверх/вниз), автоматический старт части прохождения с начала игры; для live — «Смотреть с начала эфира» (TWI-025).
  - deps: TWI-008, TWI-014 · size: S · parallel: yes · веха: M7 · ref: запрос владельца 2026-11-19
  - done when: тест: VOD с главами «Just Chatting 0:00–0:42, Игра 0:42–4:10» — «К игре» ставит 0:42; кнопка скрыта, если болтовни нет; widget-тест полосы глав.
- [ ] **TWI-028** [full] Сохранение «всё вместе»: видео, чат, игра, метаданные
  - Что: запрос владельца 2026-11-19. Сохранённый стрим хранит видео, чат (офлайн-replay из файла, не только онлайн TWI-016), главы и игры, название, обложку, дату и статистику эфира; всё переживает удаление VOD на Twitch; экспорт и импорт совместимы с TwitchDownloader.
  - deps: TWI-016, TWI-019 · size: M · parallel: yes · веха: M7 · ref: запрос владельца 2026-11-19
  - done when: тест: сохранённый эфир без сети показывает видео, чат синхронно с видео, главы и обложку; импорт архива TwitchDownloader даёт то же самое.
- [x] **TWI-029** Официальный плеер Twitch на Windows и Linux
  - Что: отчёт владельца 2026-11-20 на alpha.17 (Windows): вместо плеера — окно «Откройте на Twitch». TWI-005 подключил embed только там, где есть `webview_flutter` (Android, iOS, macOS); на Windows и Linux WebView нет, а нативный плеер выключен конфигом — смотреть внутри приложения нельзя. Решение владельца: оба пути — официальный embed как основа на всех системах, нативный плеер поверх в full-сборке (TWI-030). Подключить WebView на Windows (WebView2) и Linux (WebKitGTK или другой лицензионно совместимый) для страницы-обёртки `player.twitch.tv` с `parent` на GitHub Pages; live и VOD, позиция VOD, полный экран, пульт/клавиатура; без входа в аккаунт, реклама как есть.
  - deps: TWI-005 · size: M · parallel: yes · веха: M10 · ref: ADR-0049, отчёт владельца 2026-11-20
  - done when: на Windows и Linux live и VOD играют внутри Kinolune во всех сборках при выключенном нативном плеере; окно «Откройте на Twitch» остаётся только для sub-only VOD и систем без WebView; лицензии новых библиотек проверены (без GPL); тесты выбора плеера по платформам; скриншоты Windows и Linux. Сделано (ADR-0144): Windows — WebView2 через `webview_windows` (BSD-3-Clause), страница отдаётся самим WebView2 с хоста `parent` (virtual host mapping); Linux — системный WebKitGTK через `dlopen` слоем `GtkOverlay` над FlView (`linux/runner/twitch_webview.cc`), прячется под диалогами; без WebView2/WebKitGTK — «Открыть на Twitch» с подсказкой, что установить; полный экран (кнопка в шапке, F, кнопка плеера), пробел/K, ←/→ ±10 с, Escape; нативный плеер первый, когда конфиг разрешает. Тесты — `app/test/twitch_embed_test.dart`; каталог — TWI-42…45, TWI-57, TWI-116, TWI-117; скриншоты Linux — `docs/screenshots/progress/twi-029/`. Windows: сборка после исправления STL1011 и живая система не проверены.
- [x] **TWI-030** [full] Включить нативный плеер Twitch через подписанный конфиг
  - Что: решение владельца 2026-11-20. Нативный плеер (TWI-004, TWI-014) готов, но в `config/remote-config.json` `twitch.gql_playback: false` и `player: embed`. Подготовить новую версию конфига (`serial` +1): `twitch.gql_playback` и `twitch.chapters_gql` включены, `player: native`, публичный `gql_client_id` и хэши persisted queries; проверить её на встроенной копии в debug и канареечным тестом (TWI-020). **Подписывает владелец** своим ключом minisign офлайн (docs/dev/remote-config.md); агент ключ не трогает. Kill-switch по версии и платформе — на случай, если Twitch сломает API: приложение откатывается на embed (TWI-029).
  - deps: TWI-029 · size: S · parallel: yes · веха: M10 · ref: ADR-0039, ADR-0049, docs/dev/remote-config.md
  - done when: PR с неподписанным документом и инструкцией для владельца; после подписи владельцем full-сборка на Windows, Linux, macOS и Android играет live и VOD нативно; store-сборка и kill-switch уводят на embed; тест на выбор маршрута при каждом сочетании флагов. Подготовлено (ADR-0148): неподписанный `serial` 3 в `tools/remote-config/remote-config.next.json` (нативный плеер, главы GQL, публичный client id и хэши из streamlink/yt-dlp), kill-switch `twitch.native_player` и `twitch.gql_playback` по версии и платформе → embed, настоящая версия сборки для kill-switch'ей, debug-копия `KINOLUNE_DEBUG_REMOTE_CONFIG`, тесты маршрута для всех сочетаний флагов; ждёт подписи владельца (шаги — docs/dev/remote-config.md). Подписано владельцем 2026-11-26: `config/remote-config.json` `serial` 3 опубликован (подпись ключом `5F3D74272765CF77`); перед подписью живая проверка на сервере сборки — live и VOD в нативном плеере под Wayland и X11, чат сбоку, перемотка, без ошибок GQL. Главы VOD из GQL в приложении пока не показываются — TWI-042.
- [ ] **TWI-031** Эпик: Twitch — полноценный клиент (запрос владельца 2026-11-25)
  - Что: по словам владельца, «функционал Twitch в приложении практически нулевой». Ядро Helix, вход DCF, раздел «Стримы», плееры, чат и запись уже есть (TWI-001…030), но нет фоллова, обзора категорий, своей аватарки, кнопки «Записать», полной страницы канала, ссылок канала и чата на телефоне. Дочерние задачи: TWI-032 (аватар), TWI-033 (фоллов), TWI-034 (обзор и поиск), TWI-035 [full] («Записать»), TWI-036 (страница канала), TWI-037 (ссылки канала), TWI-038 (чат на телефоне при эфире на ТВ), TWI-039 (пузырь «Отправлено»). Для проверки на живом Twitch нужен зарегистрированный client id (LEGAL-006, секрет `KINOLUNE_TWITCH_CLIENT_ID` в CI выпуска); без него раздел работает только на избранном (ADR-0049). Первыми идут компьютер и Kinolune OS, Android TV — в TWI-021.
  - deps: TWI-032, TWI-033, TWI-034, TWI-035, TWI-036, TWI-037, TWI-038, TWI-039, LEGAL-006 · size: L · parallel: no · веха: M10 · ref: запрос владельца 2026-11-25, 06 §1.1, §6.2–6.5
  - done when: все дочерние задачи закрыты; на живом Twitch вручную пройден сквозной сценарий на компьютере (Linux, Windows) и на Kinolune OS: вход → своя аватарка → категория → канал → фоллов → эфир → «Записать» → чат на телефоне → сообщение → пузырь «Отправлено». В PR результаты разделены на «проверено» и «не проверено».
  - Продолжение (запрос владельца 2026-12-02, «Twitch-функционал жёстко прокачать»): TWI-044 (живое число зрителей с плавной прокруткой цифр), TWI-045 (вход на всех своих устройствах через E2E-синхронизацию семьи), TWI-046 («Сейчас в эфире» сверху главной), TWI-047 (боковая панель фолловов), TWI-048 (индикатор задержки и «Догнать эфир»), TWI-049 (удобный чат), TWI-050 (уведомления с кадром и «Смотреть»), TWI-051 (мини-плеер эфира).
- [x] **TWI-032** Аватар и имя аккаунта Twitch в приложении
  - Что: запрос владельца 2026-11-25: аватарка с Twitch синхронизируется с приложением и видна в нём. Сейчас `TwitchAccount` хранит только `userId` и `login`. После входа (TWI-002) и при запуске, не чаще раза в 24 ч (правило кэша TWI-007), а также при обновлении раздела приложение запрашивает `GET /helix/users` (`get_current_user`, без нового scope) и сохраняет `display_name` и `profile_image_url`; картинка кэшируется на диске (`pa-imagecache`). Где показывать: чип аккаунта в шапке «Стримов», Настройки → Аккаунты → Twitch, своя строка у поля ввода чата, пузырь «Отправлено» (TWI-039). Аватар профиля Kinolune: новый вид аватара `twitch:<user_id>` (UI-015). Он ставится сам, без вопроса, только профилю, который был активен при входе, и только если у профиля стандартный аватар (цвет или иконка). Свою картинку пользователя не перезаписываем, переключатель «Аватар из Twitch» — в настройках профиля. Детский профиль не трогаем. Вид аватара уходит на другие устройства через синхронизацию профилей (ADR-0102), картинку каждое устройство скачивает само, токен не синхронизируется. При выходе из Twitch возвращается прежний аватар.
  - deps: TWI-002, UI-015 · size: S · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25, 06 §1.1, ADR-0102
  - done when: тест на фейковом Helix: после входа аватар и имя видны в шапке, в аккаунтах и в профиле; смена аватара в фикстуре появляется после обновления; своя картинка профиля и детский профиль не меняются; после выхода аватар прежний; второе устройство после синхронизации профилей показывает тот же аватар. Скриншоты: телефон, компьютер, ТВ. Сделано: `TwitchService.refreshAccount` берёт имя и `profile_image_url` своего аккаунта через существующий `users(ids: [userId])` (тот же `GET /helix/users` с токеном пользователя, без нового scope и без новых FRB-биндингов) — сразу после входа, при запуске и при загрузке раздела не чаще раза в 24 ч, по кнопке «Обновить имя и аватар» сразу; кэш `twitch_account_profile` в настройках без токена; «войдите снова» от Twitch (401 после неудачного обновления) — выход. Аватар (через дисковый кэш картинок LIB-013, `RoundPhoto`, пока нет картинки — первая буква на цвете) и имя: чип аккаунта в шапке «Стримов» с пунктом меню «Обновить имя и аватар», карточка аккаунта в Настройки → Twitch («Обновить», «Выйти» / «Войти через Twitch»), свой аватар у поля ввода чата. Профиль: новый вид аватара `twitch:<user_id>;<прежний цвет или картинка>;<url>` (`AvatarRef`, ≤ 256 символов, иначе без url) — ставится сам только активному при входе профилю со стандартным аватаром и не детскому/ограниченному; новая картинка с Twitch доходит до таких профилей; при выходе возвращается прежний; переключатель «Аватар из Twitch» в редакторе профиля; публичный url уходит с профилем на другие устройства (ADR-0102), картинку каждое качает само, токен не синхронизируется. Строки ru/en/uk + псевдолокаль; тесты `test/twitch_account_avatar_test.dart` (фейковый Helix: вход, 24 ч, обновление, 401 → выход, профиль/детский/своя картинка/выход/второе устройство, шапка на телефоне, компьютере и ТВ, карточка в настройках), golden-эталоны «Стримов» обновлены (новый чип). Пузырь «Отправлено» — в TWI-039.
- [x] **TWI-033** Фоллов и отписка из приложения
  - Что: запрос владельца 2026-11-25. Кнопка «Фолловить / Вы фолловите» на странице канала, в карточке эфира и в плеере. **Проверить до старта** по актуальному справочнику Helix, есть ли публичный эндпоинт фоллова (по 06 §1.1 есть только чтение `user:read:follows`; Create/Delete User Follows удалены в 2021; GQL-мутация требует токен Twitch — не используем). Если эндпоинт есть — фоллов через Helix с доп. scope, запрашиваемым повторным DCF только при первом нажатии. Если нет: нажатие сразу добавляет канал в избранное Kinolune (статус эфира, уведомления TWI-009) и открывает страницу `twitch.tv/<login>` во встроенном WebView (TWI-005/TWI-029) поверх приложения; пользователь сам входит в Twitch и жмёт «Follow», Kinolune не читает куки и не видит пароль; закрытие окна возвращает на канал. Где WebView нет (tvOS, ТВ) — QR и «Открыть на телефоне» (TWI-038). После закрытия окна `channels/followed` перепроверяется, кнопка показывает «Вы фолловите на Twitch ✓». Отписка так же. Текст кнопки различает «в избранном Kinolune» и «фолловите на Twitch». Без входа кнопка только добавляет в избранное.
  - deps: TWI-002, TWI-013, TWI-029 · size: S · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25, 06 §1.1, §1.3, ADR-0049, ADR-0144
  - done when: итог проверки API записан в 06 §1.1 или ADR; widget-тесты на фейковом Helix: нажатие добавляет в избранное и открывает встроенное окно канала (мок WebView), после закрытия статус берётся из `channels/followed`, отписка убирает канал; на ТВ показан QR; если эндпоинт есть — тест запроса с нужным scope. Скриншоты: компьютер (Linux, Windows), телефон, ТВ.
  - Сделано: PR #444 (ADR-0177) — кнопка фоллова на странице канала, в плеерах и меню карточки; статус из Helix `channels/followed`; на ТВ — окно с QR.
- [x] **TWI-034** Обзор Twitch: категории, эфиры в категории, поиск стримеров
  - Что: запрос владельца 2026-11-25. Сейчас поиск возвращает каналы и категории, а страница категории показывает только VOD избранного (TWI-013). Нужно добавить: вкладку «Обзор» в «Стримах» с сеткой популярных категорий (`games/top`, обложки box art, число зрителей) и бесконечной прокруткой; страницу категории с эфирами сейчас (`streams?game_id`, сортировка по зрителям, фильтр языка эфира — по умолчанию язык интерфейса, «Все языки» — одним нажатием) и прежним блоком «Записи избранного с этой игрой» (TWI-008); общий поиск с разделами «Каналы» (сначала в эфире: кольцо LIVE, категория, зрители) и «Категории»; последние запросы хранятся локально; ввод на ТВ — с телефона (UI-027). Раскладки: телефон — список, компьютер — сетка с наведением, ТВ — ряды под пульт с памятью фокуса. Требуется вход (DEC-006); без входа — объяснение и кнопка «Войти».
  - deps: TWI-013 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25, 06 §1.1, §6.2
  - done when: widget-тесты на фейковом Helix: топ категорий листается страницами без дублей, страница категории показывает эфиры по убыванию зрителей и фильтрует по языку, поиск ставит каналы в эфире первыми; фокус-тест ТВ без ловушек; golden-тесты на 4 плотностях. Скриншоты: телефон, компьютер, ТВ. Сделано: ядро — `CoreTwitch.top_categories` (`games/top`) и `category_streams` (`streams?game_id` + `language`) по одной странице с курсором, у эфира язык; фикстурные тесты курсоров, повторов «плавающих» страниц и 429 с `Retry-After`. Приложение — вкладка «Обзор» (сетка популярных категорий с обложками из кэша картинок и местом «№N на Twitch», бесконечная прокрутка без дублей и «Показать ещё» для пульта); страница категории: эфиры по убыванию зрителей с подгрузкой, фильтр языка (по умолчанию язык интерфейса, «Все языки» одним нажатием, «Другой язык», выбор сохраняется), меню эфира (смотреть, канал, избранное), ниже «Записи избранного с этой игрой»; поиск: каналы в эфире первыми с кольцом, категорией, зрителями и «Смотреть эфир», категории обложками, недавние запросы на устройстве; состояния без входа (объяснение и «Войти»), без client id, офлайн с «Повторить», пусто. Числа зрителей у категорий Helix не отдаёт — на плитке место в топе (06 §1.1). Строки ru/en/uk + псевдолокаль; тесты `test/twitch_browse_test.dart` (desktop, phone, tv: пульт до второй страницы без ловушек, фокус возвращается на обложку), golden «Обзора» и категории на 4 плотностях; скриншоты — golden-эталоны, с устройств не сняты; на живом Twitch не проверено (нужен client id, LEGAL-006).
- [x] **TWI-035** [full] Кнопка «Записать» в эфире и готовая запись по окончании
  - Что: запрос владельца 2026-11-25. Ядро записи готово (TWI-018, TWI-019), в сервисе есть `recordNow`, но кнопки нет: записывать можно только автозаписью. Нужно добавить кнопку «● Записать» в плеере эфира, на странице канала и в карточке «Сейчас в эфире». При первом нажатии показывается предупреждение о ToS (строки `twitchRecordWarning*`). Во время записи виден индикатор «Идёт запись 1:23:45 · 2,1 ГБ» с кнопкой «Остановить»; запись продолжается после закрытия плеера, пока приложение запущено (на Kinolune OS — как служба). Начало: «С этого момента» или «С начала эфира» — недостающее начало дописывается из VOD текущего эфира после финализации (TWI-018, «замена официальным VOD»), если VOD у канала есть. Когда эфир заканчивается: финализация, локальное уведомление «Запись эфира <канал> готова», запись с чатом и главами появляется в архиве (TWI-019, TWI-026). В store-сборке кнопки нет (ADR-0007).
  - deps: TWI-018, TWI-019, TWI-014 · size: S · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25, 06 §4.2, ADR-0066
  - done when: widget-тесты: кнопка вызывает `recordNow`, индикатор показывает время и размер, «Остановить» завершает запись; на фейковом рекордере конец эфира даёт уведомление и запись в архиве с чатом; в store-сборке кнопки нет; предупреждение о ToS показывается один раз. Скриншоты: компьютер, ТВ. Сделано: «● Записать» в верхней панели нативного плеера эфира, в панели встроенного плеера Twitch и на странице канала в эфире (full, архив открыт; в store-сборке, у детского профиля и без очереди кнопки нет); предупреждение о ToS один раз на устройство; `recordNow` с этого момента — ядро само находит id канала по логину; во время записи «● Идёт запись 1:23:45 · 2,1 ГБ» и «Остановить» (с подтверждением), в нативном плеере метка «● REC» на видео, видна и со скрытыми кнопками; снэкбар объясняет, что запись идёт и после закрытия плеера, пока Kinolune запущен. Ядро: действие `stop` (`LiveStops`) завершает запись и финализирует её как конец эфира (`end: stopped`), приостановленную — после возобновления; «Остановить» в «Записях и загрузках» теперь сохраняет запись, а не удаляет; к записи прикладывается аватар канала; диск заполнился (`ENOSPC`/`EDQUOT`) — запись останавливается, части MPEG-TS остаются файлом `.ts` без перепаковки (`end: disk_full`); причина конца видна приложению (`CoreTwitchDownload.end`). По окончании — уведомление системы и в приложении «Запись эфира <канал> готова» (или «Диск заполнен…»). Строки ru/en/uk + псевдолокаль; тесты `pa-twitch-archive/tests/live.rs` (стоп, стоп на паузе, стоп до первого сегмента, полный диск через `/dev/full` на фейковом HLS), `test/twitch_record_live_test.dart` (desktop, phone, tv, store), `test/twitch_player_test.dart`; скриншоты — widget-рендер. Не сделано: «С начала эфира» (дописывание начала из VOD — у рекордера TWI-018 нет замены официальным VOD), кнопка в карточке «Сейчас в эфире» (будет со страницей канала TWI-036), «Записывать на сервере» (SRV-016 не готов — скрыто); на Kinolune OS отдельной службы записи нет — запись идёт, пока работает приложение; на живом Twitch не проверено (LEGAL-006).
- [ ] **TWI-036** Страница канала целиком: эфир, записи, клипы, расписание, о канале
  - Что: запрос владельца 2026-11-25: перейти на канал и пользоваться им как на Twitch. Страница TWI-013 есть, но клипы только открываются на Twitch, нет загрузок, фильтров и главной вкладки. Вкладки: «Главная» (эфир сейчас с превью или последний эфир с «Продолжить», ближайшее по расписанию, лучшие клипы за 7 дней); «Записи» (фильтр «Эфиры / Хайлайты / Загрузки», сортировка «Новые / Популярные», полоса глав TWI-008, повтор чата TWI-016 в full); «Клипы» (период 24 ч, 7 дней, 30 дней, всё время; воспроизведение внутри приложения через официальный embed клипа на странице-обёртке TWI-005/TWI-029, в full — нативно, если подписанный конфиг TWI-030 содержит хэш операции клипа); «Расписание» (с «Напомнить» через уведомления TWI-009); «Категории канала» (игры из глав, нажатие фильтрует записи); «О канале» (описание, число фолловеров — `channels/followers` `total`, **проверить**, достаточно ли токена зрителя — партнёр/компаньон, панели TWI-037). В шапке: аватар с кольцом LIVE, «Смотреть», «Фолловить» (TWI-033), колокольчик, «Записать» (TWI-035, full), «Чат», «Открыть на Twitch». Раскладки под телефон, компьютер и ТВ.
  - deps: TWI-013, TWI-033 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25, 06 §1.1, §6.3, ADR-0049
  - done when: widget-тесты на фейковом Helix для каждой вкладки (фильтры записей, периоды клипов, «Напомнить»); клип играет внутри приложения через embed на Linux и Windows; в store-сборке нет GQL-запросов клипов; фокус-тест ТВ. Скриншоты: телефон, компьютер, ТВ.
  - Сделано частично 2026-12-02 (#517): вкладки «Главная», «Записи» (фильтры и сортировка), «Клипы» (периоды, клип внутри приложения через официальный embed), «Расписание» с «Напомнить», «Категории», «О канале»; widget-тесты на фейковом Helix (18), снимки телефона, компьютера и ТВ из widget-рендера. Осталось для галочки: клип на живом Twitch в WebView2 (Windows) и WebKitGTK (Linux), живые скриншоты.
- [ ] **TWI-037** «Ссылки канала»: панели под стримом (баннеры и ссылки)
  - Что: запрос владельца 2026-11-25. Панели «О канале» (картинка, заголовок, текст, ссылка) в Helix не отдаются (**проверить** по справочнику). Источник в full — GQL `ChannelPanels` за флагом `twitch.panels_gql` и хэшем в `twitch.persisted_queries` подписанного конфига (как главы, ADR-0047); флаг включается в следующем `serial` конфига, подписывает владелец (TWI-030). В store-сборке или при выключенном флаге — описание канала из Helix с кликабельными ссылками и «Все панели — на Twitch». Текст панели — подмножество Markdown (ссылки, жирный, списки), без HTML. Кэш 24 ч (TWI-007), картинки — `pa-imagecache`. Панели расширений не показываем («Расширения — на Twitch»). UX: рядом с чатом (плеер на компьютере, экран чата на телефоне) — вкладка «Чат | Ссылки канала» со значком цепочки и числом ссылок; панели также в «О канале» (TWI-036). У ссылки — кнопка с подписью и строкой «откроется в браузере · example.com» (настоящий домен); только http и https; нажатие — системный браузер (`url_launcher`); на ТВ — QR и «Открыть на телефоне» (TWI-038).
  - deps: TWI-013, TWI-036 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25, 06 §1.1, §2.6–2.7, ADR-0047, TWI-030
  - done when: тест на фикстурах GQL: панели разбираются в модель (картинка, ссылка, Markdown), ссылки не http/https отбрасываются; в store-сборке ни одного GQL-запроса даже при включённом флаге; без флага показано описание из Helix с кликабельными ссылками; widget-тесты вкладки «Ссылки канала» с моком `url_launcher`. Скриншоты: телефон, компьютер, ТВ (QR).
  - Сделано частично (PR #570): проверка по справочнику — панелей в Helix нет (записано в 06 §1.1). Ядро `pa_twitch::panels`: GQL `ChannelPanels` только в full за флагом `twitch.panels_gql` и хэшем из `twitch.persisted_queries` (и нужен включённый `twitch.gql_playback`, как у глав), разбор в модель (картинка только https, ссылка баннера, текст — подмножество Markdown: абзацы, списки, жирный, ссылки, голые URL; заголовки — жирным; HTML и картинки выкинуты), только http/https без user info (домен показа = домен перехода), панели расширений считаются, а не показываются, кэш 24 ч; тесты `core/crates/pa-twitch/tests/panels.rs` на фикстурах в обоих флейворах (в store — ни одного запроса даже при включённом флаге). Черновик конфига `serial` 4: флаг и хэш `ChannelPanels` (ждёт живой проверки хэша и подписи владельца). Приложение: `screens/twitch/channel/channel_links.dart` — «О канале» показывает описание из Helix с кликабельными ссылками и кнопками «откроется в браузере · домен», панели (если есть), «Все панели — на Twitch» / «Расширения — на Twitch»; нажатие — системный браузер (`url_launcher`), на ТВ — QR «Открыть на телефоне»; store-сборка не вызывает загрузчик панелей; виджет вкладки чата `ChannelLinksTabLabel` (цепочка, число ссылок). Тесты `test/twitch_channel_links_test.dart` (мок `url_launcher`, телефон, компьютер, ТВ). Осталось для галочки: привязка ядра к приложению (FRB `channelPanelsLoader` в full), вкладка «Чат | Ссылки канала» в плеере компьютера (файл TWI-051) и на экране чата телефона (TWI-038), скриншоты с живыми панелями.
- [ ] **TWI-038** Чат на телефоне, пока эфир идёт на ТВ или компьютере
  - Что: запрос владельца 2026-11-25. Устройство, на котором играет эфир (компьютер, Kinolune OS, позже Android TV), сообщает в сессии воспроизведения SYNC-003 (`pb.update`) ключ `twitch:live:<login>`, `user_id`, название и задержку эфира `latency_ms` — это live-часть TWI-015. Телефон той же семьи с открытым приложением показывает плашку «На “<устройство>” идёт <канал> — Открыть чат». Экран чата на телефоне: шапка (аватар и имя канала, название, «на <устройство>»), вкладки «Чат | Ссылки канала» (TWI-037), поле ввода. Телефон подключается к чату сам: читает анонимно (TWI-010), пишет своим токеном (`user:write:chat`, свой DCF на телефоне — TWI-002). Токены между устройствами не передаются, ТВ ничего не пересылает. Чат по умолчанию задерживается на `latency_ms`, чтобы не опережать картинку на ТВ (отключается). Если ТВ переключил канал (рейд, другой эфир, мультипросмотр TWI-022 — берётся канал со звуком), чат на телефоне переключается сам с тостом «ТВ переключился на X». Эфир на ТВ закрыт — плашка «Эфир на ТВ закончился», чат остаётся. Несколько ТВ — выбор устройства. Ссылка, которую на ТВ нажали «Открыть на телефоне» (TWI-037, TWI-033), приходит запечатанным эфемерным сообщением (как `input`, ADR-0091) и открывается на телефоне. После отправки с телефона пузырь «Отправлено» (TWI-039) показывается на телефоне и на ТВ поверх видео. Фоновые уведомления не добавляем; ограничения «процесс телефона должен быть жив» — как в ADR-0091.
  - deps: SYNC-003, UI-027, TWI-024, TWI-037, TWI-039 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25, ADR-0091, ADR-0044, 06 §6.5
  - done when: интеграционный тест двух экземпляров (как в UI-027): «ТВ» играет фейковый эфир, на «телефоне» появляется плашка, открывается чат нужного канала, сообщение уходит через фейковый Helix, пузырь виден на обоих; смена канала на «ТВ» переключает чат; ссылка «Открыть на телефоне» открывается (мок `url_launcher`); текст ссылки в журнале sync только запечатанный. Скриншоты: телефон, компьютер, эмулятор ТВ.
- [x] **TWI-039** Пузырь «Отправлено» с игривой анимацией
  - Что: запрос владельца 2026-11-25. Пузырь показывается только после ответа Helix `is_sent=true` (TWI-024). Место: правый верхний угол поверх видео и чата, отступ 16 dp, на ТВ — безопасная зона 48 dp. Содержимое: значок ✓, свой аватар (TWI-032), текст сообщения не длиннее 2 строк с многоточием, эмоуты картинками; ширина до 320 dp (ТВ — 420). Фокус и ввод не перехватывает, нажатие сразу скрывает. Анимация на одном контроллере, всего 3,0 с:
    - 0–300 мс — появление: масштаб 0,6 → 1,4, прозрачность 0 → 1, `easeOutCubic`; центр масштаба — правый верхний угол пузыря;
    - 300 мс — «взрыв» из центра пузыря, до 16 частиц: 10 искр (звёздочки 3–5 dp, цвет акцента темы и белый) и 6 конфетти (прямоугольники 2×5 dp, 3 цвета палитры, вращение 360–720°/с); разлёт под случайным углом со скоростью 140–260 dp/с с торможением и гравитацией 300 dp/с²; живут 450–650 мс и гаснут (`easeIn`); отлетают не дальше 120 dp — едва заметно;
    - 300–650 мс — оседание: масштаб 1,4 → 1,0, `easeOutBack` (короткий недолёт до 0,97 и возврат);
    - 650–2600 мс — дрейф вниз и влево на (−28 dp; +20 dp), на ТВ ×1,5, `easeInOutSine`: движение заметно, пузырь остаётся в углу;
    - 2400–3000 мс — исчезновение: прозрачность 1 → 0, масштаб 1,0 → 0,96, `easeIn`.
  - Несколько сообщений подряд: до 3 пузырей стопкой, новый сверху, старые за 200 мс съезжают вниз, четвёртый сразу убирает самый старый. Ошибка (`is_sent=false`): тот же пузырь без частиц, значок «!» и причина из `drop_reason`, держится 5 с. Reduce Motion (UI-021 и системная настройка): без масштаба, частиц и дрейфа — появление 150 мс, показ 2,5 с, исчезновение 300 мс. Экранный диктор объявляет «Сообщение отправлено»; на телефоне — лёгкая вибрация. Частицы рисует один `CustomPainter`, без новых зависимостей.
  - deps: TWI-024, TWI-032, UI-021 · size: S · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25
  - done when: golden-тесты кадров 0, 150, 300, 450, 650, 1500, 2600 и 3000 мс на фейковых часах (телефон, компьютер, ТВ); тест: масштаб в 300 мс — 1,4, в 650 мс — 1,0, в 3000 мс пузыря нет; при Reduce Motion частиц нет; ошибка отправки даёт вариант «!»; стопка из 3 пузырей; в profile-сборке на Linux и Windows поверх играющего эфира нет пропущенных кадров (DevTools timeline, ≤ 16 мс на кадр); бюджет QA-006 на ТВ — при выходе TWI-021. В PR — видео анимации на компьютере и телефоне. Сделано: `lib/features/twitch/chat/sent_bubble.dart` — пузырь в корневом оверлее окна (16 dp, ТВ — 48 dp; ширина до 320/420 dp), один `AnimationController` на пузырь, таймлайн — чистая функция времени (0,6→1,4 `easeOutCubic` от правого верхнего угла; `easeOutBack` с недолётом ровно до 0,97; дрейф (−28; +20) dp, на ТВ ×1,5; исчезновение 1,0→0,96), взрыв из 10 искр и 6 конфетти одним `CustomPainter` с торможением, гравитацией 300 dp/с² и пределом 120 dp; стопка из 3 (старые съезжают за 200 мс), вариант «!» с причиной `drop_reason` на 5 с, Reduce Motion — 150 мс / 2,5 с / 300 мс без масштаба, частиц и дрейфа; `ExcludeFocus`, нажатие скрывает, объявление диктору, лёгкая вибрация на телефоне; строки ru/en/uk. Тесты `test/twitch_sent_bubble_test.dart`: числа таймлайна и частиц, стопка, «!», нажатие, фокус, показ только после `is_sent=true`; golden-кадры 0–3000 мс для телефона, компьютера и ТВ, Reduce Motion и стопки. Сценарий `sent_bubble` в `integration_test/perf_test.dart` поверх плеера (profile, Linux, Xvfb с программной отрисовкой): сборка кадра p90 0,42 мс, худший 1,2 мс; растр p90 19 мс — на уровне OSD плеера на той же машине (18 мс); на реальном GPU Linux/Windows и на ТВ (QA-006, TWI-021) не замерено. Ролики анимации — `docs/screenshots/progress/twi-039`.
- [x] **TWI-040** Клип из приложения
  - Что: запрос владельца 2026-11-25 (п. 5). Кнопка «Клип» в плеере live; на ТВ — в меню плеера, на компьютере — ещё и сочетание клавиш. Helix `POST /clips`; scope `clips:edit` запрашивается повторным DCF только при первом нажатии (минимальные scope, TWI-002). Готовность — `GET /clips?id=`. Затем карточка «Клип готов»: «Смотреть» (встроенно, как клипы в TWI-036), «Скопировать ссылку», «Поделиться» (на телефоне — системное меню), «Открыть на Twitch» для правки. Без входа — ко входу; канал запретил клипы — кнопка неактивна с объяснением. Официальный API — store и full. В VOD кнопки нет (API зрителю не даёт).
  - deps: TWI-002, TWI-014 · size: S · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25, 06 §1.1
  - done when: тесты `pa-twitch` на записанных ответах: успех, ожидание готовности, клипы запрещены, 401 без scope → повторный вход, 429; widget-тест карточки «Клип готов» на телефоне, компьютере и ТВ; токен и scope не попадают в логи; без client id (LEGAL-006) в PR отдельно «на живом Twitch не проверено». Сделано: ядро `pa-twitch` (`clips_api.rs`): `POST /clips` (с `has_delay`), затем `GET /clips?id=` раз в секунду до 15 с; ошибки — понятные исходы (нет входа, нет scope, клипы запрещены с объяснением Twitch, канал не в эфире, не готов за 15 с, 429 с ожиданием); без `clips:edit` ничего не отправляется; вход с `clips:edit` (`start_clips_login`) сохраняет выданные раньше scope. Мост FRB: `start_clips_login`, `can_make_clips`, `make_clip` (биндинги перегенерированы). Приложение: кнопка «Клип» (`twitch-clip`) в шапке нативного и встроенного плеера эфира (store и full) рядом с «Записать» (TWI-035) и таймером сна (PLAY-022), не перекрывает их; на ТВ — в панели плеера (OSD), на компьютере ещё Alt+X (как на twitch.tv; во встроенном плеере не в полноэкранном режиме — поверх плеера Twitch ничего нельзя); в VOD и без client id кнопки нет. Первое нажатие — повторный DCF с пометкой «Twitch также спросит разрешение создавать клипы»; без входа — ко входу; 401 без scope — вход снова и повтор. Карточка «Клип готов»: «Смотреть» (как клипы на странице канала TWI-036 — QR и «Открыть»), «Скопировать ссылку», «Поделиться» (телефон — системное меню Android через `ShareBridge.shareText`), «Открыть на Twitch» (страница правки; на ТВ — QR). Канал запретил клипы — кнопка неактивна с подсказкой «Канал отключил клипы.» до перезапуска. Тесты: `pa-twitch` `tests/clips.rs` на записанных ответах (успех, ожидание готовности, 15 с, клипы запрещены, офлайн, без scope и 401 → новый вход, 429, без входа, токен и scope не попадают в ошибки и логи) и FRB-тест исходов; `test/twitch_clip_test.dart` (вход за scope, повтор без входа, 401, запрет, 429/офлайн/не готов/сеть, Alt+X, VOD, без client id, карточка на телефоне, компьютере и ТВ) и группа «clip» в `test/twitch_player_test.dart` (нативный плеер на компьютере, телефоне и ТВ, кнопки не перекрываются, Alt+X). Строки ru/en/uk + псевдолокаль. Пока открыт вход или карточка, нативный веб-вид встроенного плеера на компьютере прячется (`twitchEmbedCovered`), потом возвращается; вживую — release-сборка Linux под headless sway (Wayland): «Клип» в шапке встроенного плеера рядом с таймером сна и чатом, по нажатию подповерхность WebKitGTK скрыта под диалогом входа и вернулась после него. QA: TWI-196…TWI-199. На живом Twitch не проверено (нет client id, LEGAL-006).
- [x] **TWI-041** Чат рядом со встроенным плеером Twitch
  - Что: сообщение владельца 2026-11-26: «в твич разделе когда включаю просмотр стрима сбоку нет возможности включить чат, а он должен быть». На компьютере (Windows, Linux X11 и Wayland, macOS) эфир сейчас играет официальный встроенный плеер Twitch (TWI-029; нативный плеер — только после подписи серии 3, TWI-030; store-сборки всегда со встроенным), а у экрана встроенного плеера нет боковой панели чата, которая есть у нативного (TWI-012, TWI-023, TWI-024, TWI-016, TWI-039). Нужна та же панель (тот же виджет, не копия) справа от встроенного плеера: кнопка «Показать чат / Скрыть чат» в верхней панели и клавиша C (как в мультипросмотре TWI-022), ширина перетаскивается и запоминается общей настройкой с нативным плеером, в полноэкранном режиме панель скрыта (поверх встроенного плеера ничего класть нельзя — правила Twitch), собственный чат Twitch во встроенном плеере не показываем (у нас свой), без входа — чат только для чтения с «Войти, чтобы писать». На Linux Wayland окно WebKitGTK — нативная подповерхность по прямоугольнику из Dart (BUG-028): панель не должна им перекрываться, прямоугольник при изменении ширины панели сужается.
  - deps: TWI-029, TWI-012, TWI-024, TWI-016 · size: M · parallel: yes · веха: M10 · ref: сообщение владельца 2026-11-26
  - done when: widget-тесты экрана встроенного плеера на компьютере: панель чата есть у эфира, кнопка и C её скрывают и показывают, перетаскивание меняет ширину и сохраняет её в общей настройке, прямоугольник, отданный нативному виду Linux, не заходит на панель и сужается при расширении панели, в полноэкранном режиме панели нет, без входа — «Войти, чтобы писать»; клавиши плеера не срабатывают при наборе текста в поле чата; тесты `twitch_gray_screen`/embed зелёные; строки ru/en/uk + псевдолокаль; строка в каталоге QA. Сделано: у эфира во встроенном плеере на компьютере (и на планшете, где у нативного плеера чат сбоку) справа тот же `TwitchAppChatPanel`, что у нативного плеера (эмоуты, ввод, фильтры, пузырь TWI-039 — внутри панели), с той же полоской `TwitchChatResizeHandle` и общей настройкой ширины `twitch_chat_width` (`readTwitchChatWidth`/`saveTwitchChatWidth`/`twitchSideChatWidth` вынесены из нативного плеера); кнопка «Показать чат / Скрыть чат» (`twitch-embed-chat-toggle`) и клавиша C; плеер Twitch не уже 400 px, в более узком окне панели и кнопки нет; в полноэкранном режиме панель скрыта (наложение поверх встроенного плеера запрещено правилами Twitch, поэтому без режима «театр»); у VOD чата нет; страница — только `Twitch.Player`, чата Twitch в ней нет. Строка с плеером не меняет форму, веб-вид не пересоздаётся. Клавиши плеера (пробел, K, F, C, стрелки) не срабатывают при наборе в поле чата, Escape выходит из поля. Новых строк нет (взяты `twitchPlayerShowChat/HideChat`, `twitchChatSignInToChat`). Тесты `test/twitch_embed_test.dart` (группа TWI-041, в т.ч. прямоугольник канала Linux не заходит на чат и сужается при расширении); вживую — release-сборка Linux под headless sway (Wayland): подповерхность WebKitGTK стоит слева от чата и расширяется на всё окно при скрытии чата. QA: TWI-170…TWI-173.
- [x] **TWI-042** Главы записей Twitch из GQL в плеере
  - Что: найдено живой проверкой TWI-030 (2026-11-26). Подписанный конфиг `serial` 3 включает `twitch.chapters_gql` и хэш `VideoPlayer_ChapterSelectButtonVideo`, запрос глав работает (VOD 2939685398 — 8 глав), но ядро приложения нигде не вызывает `ChapterResolver` / `store_vod_chapters`: плеер показывает только главы, уже сохранённые в базе, а GQL-главы туда не попадают. Подключить получение глав при открытии VOD (full-сборка, флаг конфига), сохранить в базу, показать на полосе перемотки и в списке (TWI-008); заодно обновить устаревшие проверки живого теста `real_twitch` (VOD без варианта «source», сегменты `.mp4`, записываемый VOD) и шаги проверки в `docs/dev/remote-config.md`.
  - deps: TWI-008, TWI-030 · size: S · parallel: yes · веха: M10 · ref: живая проверка TWI-030 2026-11-26
  - done when: тест на записанных ответах: открытие VOD сохраняет главы GQL и показывает их на полосе; живой `real_twitch` проходит на сегодняшних VOD. Сделано: нативный плеер при открытии VOD без глав (или только с «≈») вызывает `CoreTwitch.vod_chapters` — в full-сборке при включённом `twitch.chapters_gql` ядро спрашивает GQL `moments` через `ChapterResolver::resolve_without_helix` (без входа в Twitch и без Helix), сохраняет главы в базу и возвращает их; плеер показывает их на полосе перемотки и в полосе глав, повторно GQL не спрашивается; VOD, открытый ссылкой и неизвестный кэшу, получает главы без сохранения; store-сборка и выключенный флаг — только сохранённые главы. Тесты: `pa-frb` `opening_a_vod_stores_gql_chapters` (записанная форма ответа GQL), Flutter `twitch_player_test.dart` (глава «≈» → главы GQL на ползунке, второй раз без запроса). Живой `real_twitch` обновлён (нет варианта «source», сегменты fMP4 или TS, незаконченный плейлист записываемого VOD, главы без Helix) и проходит 2026-11-27 на двух сегодняшних VOD и на VOD с 8 главами; release-сборка Linux full под sway: VOD по ссылке показывает 8 глав из GQL. Шаги проверки — `docs/dev/remote-config.md`.

- [x] **TWI-043** Свежие превью эфиров при каждом открытии вкладки
  - Что: сообщение владельца 2026-11-27 — на вкладке «Стримы» в «Сейчас в эфире» превью эфиров многодневной давности (видел кадр примерно пятидневной давности). Причины: адрес превью Twitch (`static-cdn.jtvnw.net/previews-ttv/live_user_<login>-{width}x{height}.jpg`) не меняется, а картинка на нём обновляется каждые несколько минут, поэтому дисковый кэш обложек (`pa-imagecache`, срок хранения — недели) и кэш картинок Flutter в памяти отдают старые байты; раздел «Стримы» живёт в `IndexedStack` и при возвращении в него список эфиров заново не запрашивал. Исправить: при каждом открытии раздела и вкладки «Главная» заново запрашивать эфиры; к адресу превью добавлять версию по времени получения эфира (`?v=`, шаг 1 минута); превью эфиров не класть в дисковый кэш (аватары, обложки категорий и записей кэшируются как раньше); пока «Главная» на экране — обновлять раз в 2 минуты.
  - deps: TWI-013 · size: S · parallel: yes · веха: M10 · ref: сообщение владельца 2026-11-27
  - done when: тесты: версия адреса меняется со временем получения и не трогает другие картинки; превью эфира идёт мимо дискового кэша, аватар — через него; «Главная» заново запрашивает эфиры при повторном открытии раздела, при выборе вкладки и по таймеру только пока видна; живая проверка под Wayland — превью меняются между двумя открытиями с промежутком в несколько минут, снимки в `docs/screenshots/progress/twi-043/`. Сделано: `TwitchStream.fetchedAt` (время получения эфира) и `twitchLivePreview` — к адресу превью добавляется `?v=<минуты от эпохи>`, новый запрос эфиров даёт новый адрес и мимо кэша Flutter в памяти; `artworkSource` отдаёт превью `previews-ttv` через `NetworkImage`, минуя дисковый кэш ядра (аватары, обложки категорий и записей — через кэш, как раньше); `TwitchScreen` заново грузит «Главную» при каждом возвращении в раздел (`SectionActive`), при выборе вкладки «Главная», при возвращении приложения на передний план и раз в 2 минуты, пока «Главная» видна (раздел скрыт, открыта другая страница или вкладка — таймер не запрашивает); «Обзор» при возвращении в раздел начинается заново. Ядро эфиры не кэширует (проверено по коду `pa-twitch`). Тесты `test/twitch_live_previews_test.dart`. Вживую — release-сборка Linux (демо-режим, у демо-эфиров настоящие превью четырёх идущих эфиров Twitch) под headless sway (Wayland): открытие в 09:49 и повторное в 09:55 UTC — все четыре кадра новые; через 2,5 минуты с открытой «Главной» эфиры запрошены снова, новый кадр там, где Twitch его уже обновил. QA: TWI-207.

- [x] **TWI-044** Число зрителей везде: живое обновление и плавная «прокрутка» цифр
  - Что: запрос владельца 2026-12-02. (1) Виджет `RollingCount` (`clients/flutter/app/lib/widgets/rolling_count.dart`): при смене числа каждая изменившаяся цифра уезжает вверх или вниз за ~600–900 мс (кривая из токенов движения, пока — локальная константа до DSN-025), ширина не «прыгает» (табличные цифры), компактная запись «12,3 тыс.» / «12.3K» по локали тоже анимируется; при Reduce Motion — мгновенная смена. Семантика для экранных чтецов объявляет только итоговое число, не каждый кадр. (2) `LiveStats` (`clients/flutter/app/lib/twitch/live_stats.dart`): один общий опрос Helix `GET /streams?user_id=…` (до 100 id за запрос) для всех эфиров, которые сейчас на экране; интервал по умолчанию 60 с (не чаще 30 с, лимиты Helix), только пока приложение на переднем плане и есть подписчики; отдаёт число зрителей, название, категорию, время начала и версию превью (TWI-043). (3) Подключить к карточке эфира (`twitch_widgets.dart`), к странице канала и к плеерам (нативному и встроенному) — значок глаза и «12 345» рядом с LIVE.
  - deps: TWI-013, TWI-043 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-12-02, ADR-0049
  - done when: widget-тест: 1 234 → 1 260 даёт промежуточные кадры, а не скачок, и через 1 с показывает 1 260; при Reduce Motion — сразу; переход 9 999 → 10 000 и «999,9 тыс.» → «1 млн» без смены ширины соседей; тест `LiveStats` на фейковых часах и фейковом Helix: id объединяются в один запрос, опрос стоит в фоне и без подписчиков, ошибка 429 увеличивает интервал; число зрителей видно в карточке, на странице канала и в обоих плеерах (widget-тесты на телефоне, компьютере и ТВ).
- [x] **TWI-045** Вход в Twitch на всех своих устройствах (E2E через синхронизацию семьи)
  - Что: запрос владельца 2026-12-02: вошёл в Twitch на одном устройстве — вход есть на всех своих устройствах той же семьи (UI-019, ADR-0026). Бесплатно, без нашего облака: только pa-sync (LAN, папка, iroh). Новая операция `twitch_auth.set {profile, user_id, login, secret}` — LWW-регистр `twitch_auth/<profile>`; `secret` (access и refresh token, срок) запечатан ключом семьи, как пароль источника (ADR-0074, `seal`); в журнале, outbox, логах и отчётах о падении — только `user_id` и `login`, токены не попадают никуда открытым текстом (`pa-secrets`, `redact`). У Twitch refresh token для публичного клиента одноразовый: устройство, обновившее токен, публикует новую пару; устройство, получившее `invalid_grant`, берёт последнюю пару из регистра и повторяет, только потом просит войти заново. Выход: «Выйти на этом устройстве» — удаляет локальную копию и ставит флаг устройства «не подтягивать вход» (снимается входом); «Выйти на всех устройствах» — `POST /oauth2/revoke` и операция-надгробие, все устройства стирают токен. В «Устройствах» видно, на каких устройствах вход активен, и можно выйти на выбранном. Решение оформить ADR.
  - deps: TWI-002, SYNC-010, UI-019 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-12-02, ADR-0026, ADR-0037, ADR-0074
  - done when: тесты `pa-sync` и `pa-twitch` на двух узлах в памяти: вход на A → на B через одну синхронизацию есть аккаунт и рабочий токен; гонка обновления refresh token на A и B сходится к одной паре без выхода; «выйти здесь» на B не трогает A и не возвращается при следующей синхронизации; «выйти везде» отзывает токен (фейковый `/oauth2/revoke`) и стирает его на обоих; операция с открытым токеном отклоняется валидатором; поиск по журналу, outbox и логам теста не находит токен; widget-тест списка устройств с выходом на выбранном; ADR в `docs/adr/`.
  - Сделано: операции `twitch_auth.set/clear/device` в `pa-sync` (`twitch_auth.rs`), пара в контейнере `seal` ключа семьи, валидатор не пропускает токен открытым текстом, в общую папку `set` не пишется; `pa_twitch::TokenSync` (публикация новой пары, `adopt`, `forget_local`, ожидание пары семьи до 2 мин при `invalid_grant`); `CoreTwitchAuthSync` в `pa-frb`; «Twitch на ваших устройствах» в «Устройствах» с выходом на выбранном, здесь и везде; ADR-0205; тесты `pa-sync/tests/twitch_auth.rs` на двух узлах с фейковым Twitch и `test/twitch_auth_sync_test.dart`.
- [x] **TWI-046** «Сейчас в эфире» сверху главной приложения
  - Что: запрос владельца 2026-12-02. Если модуль Twitch включён, на главной приложения (не только на вкладке «Стримы») первой полкой идёт ряд эфиров: фолловы со входом, иначе избранное Kinolune; сортировка по зрителям; на карточке — живой кадр эфира, LIVE, `RollingCount` зрителей (TWI-044), аватар, название, категория, время в эфире. Обновление раз в N (настройка «Обновлять эфиры на главной»: 30 с, 1, 2, 5 мин; по умолчанию 1 мин) — только пока полка видна и приложение на переднем плане; новый кадр подменяет старый плавным кроссфейдом без мигания (адрес с версией, TWI-043). Нажатие открывает эфир, долгое нажатие / меню — страницу канала; канал ушёл из эфира — карточка плавно исчезает; никого в эфире или модуль выключен — полки нет. Фокус пульта на ТВ.
  - deps: TWI-044, TWI-043 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-12-02, TWI-013
  - done when: widget-тесты главной на фейковом Twitch и фейковых часах: полка первая при включённом модуле и отсутствует при выключенном или пустом; через N кадр и число зрителей обновляются, а без видимости полки запросов нет; смена настройки N меняет период; канал вне эфира исчезает; фокус-тест ТВ; golden'ы телефона, компьютера и ТВ.
  - Сделано: `home_live_shelf.dart` — `HomeLiveController` (один на приложение): `channels/followed` не чаще раза в 10 мин плюс избранное Kinolune, `streams?user_id=…` по 100 id за запрос, сортировка по зрителям, отметка времени получения для версии кадра (TWI-043), при ошибке период удваивается до 10 мин; опрос только пока ряд на экране (раздел активен, поверх нет страницы, ряд не прокручен за край, приложение на переднем плане), пропущенный опрос — сразу при появлении. Карточка: `LiveFrame` (новый кадр проявляется поверх старого только после загрузки, не загрузился — остаётся старый), LIVE, `RollingCount` зрителей, время в эфире, аватар, название и категория; нажатие — эфир, долгое нажатие / меню / строка канала — страница канала; ушедший из эфира канал гаснет и сворачивается. Настройка «Обновлять эфиры на главной» (30 с, 1, 2, 5 мин; по умолчанию 1 мин) в Настройки → Twitch. Тесты `test/home_live_shelf_test.dart` (в т. ч. фокус ТВ и golden'ы `home_live_{phone,desktop,tv}.png`). QA: TWI-710…TWI-713.
- [x] **TWI-047** Боковая панель фолловов с эфирами (как у Twitch на компьютере)
  - Что: на компьютере и планшете в разделе «Стримы» слева — список фолловов (или избранного): аватар, имя, категория, красная точка и `RollingCount` зрителей у тех, кто в эфире, сначала эфиры по числу зрителей, затем офлайн; свёрнутый режим — только аватары с точкой, подсказка при наведении; ширина и свёрнутость запоминаются; «Показать ещё». На телефоне — тот же список вкладкой. Данные — из `LiveStats` (TWI-044), без отдельного опроса.
  - deps: TWI-044 · size: S · parallel: yes · веха: M10 · ref: запрос владельца 2026-12-02 (идеи: приложение и сайт Twitch, Xtra)
  - done when: widget-тесты: порядок (эфиры по зрителям, затем офлайн), свёрнутый режим с подсказкой, сохранение ширины и свёрнутости, переход в эфир и на страницу канала; на телефоне — вкладка; ни одного лишнего запроса Helix сверх `LiveStats` (счётчик фейкового транспорта).
  - Сделано: `TwitchFollowedRail` (`lib/screens/twitch/twitch_followed_rail.dart`) слева от раздела «Стримы» на компьютере и планшете: фолловы из последнего ответа «Главной» (`TwitchService.followedChannels`), без входа — избранное; эфиры по зрителям с красной точкой и `RollingCount`, затем «Не в эфире»; свёрнутый режим (аватары с точкой, подсказка «Имя · категория · N зрителей»), перетаскивание края 200–360 пт, ширина и свёрнутость в настройках, окно уже 840 пт — всегда свёрнута; «Показать ещё»/«Показать меньше» по 10; эфир — плеер, офлайн — страница канала, меню эфира по правому клику; на телефоне — вкладка «Отслеживаемые»/«Избранное», на ТВ панели нет. Живые данные — только подписки `LiveStats` (эфиры «Главной» как seed), без входа ничего не запрашивается. Тесты `test/twitch_followed_rail_test.dart`, golden'ы раздела обновлены. QA: TWI-780.
- [x] **TWI-048** Низкая задержка: индикатор отставания и «Догнать эфир»
  - Что: в плеере live показывать задержку от эфира («≈ 3 с»; по `EXT-X-PROGRAM-DATE-TIME` или по позиции относительно края плейлиста) и кнопку «В эфир», когда отставание больше порога; режим «Догонять автоматически» (настройка) — плавное ускорение до 1,05–1,1× без смены высоты звука, пока отставание не вернётся к цели; после паузы — предложение догнать. На время рекламы догонялка выключена, реклама не пропускается (ADR-0052). Только нативный плеер; во встроенном Twitch-плеере задержку показывает сам Twitch.
  - deps: TWI-006, TWI-014 · size: S · parallel: yes · веха: M10 · ref: запрос владельца 2026-12-02, ADR-0052, ADR-0054
  - done when: тесты контроллера на фейковых часах и фейковом плейлисте: отставание считается верно, «В эфир» переносит к краю минус цель, автодогонялка ускоряет и возвращает 1× при достижении цели, во время рекламы ничего не делает; widget-тест индикатора на телефоне, компьютере и ТВ. Сделано: `lib/twitch/twitch_latency.dart` — обёртка телеметрии прокси `TwitchCatchUpTelemetry`: задержка от прокси (или «часы − program date-time под плейхедом»), скорость решает приложение по числам ADR-0052 (`TwitchCatchUpPolicy`: цель 3/8 с, 1,05× выше цели на 1 с, 1,1× — на 3 с, с гистерезисом до цели; реклама, перемотка назад и выключенная настройка — всегда 1×; скорость пользователя не трогаем); `TwitchLatencyView` — уровень (у края / отстали / далеко) и «К эфиру» при отставании больше цели на 2 с, не во время рекламы; `TwitchLatencyController` — настройка «Догонять автоматически» (по умолчанию вкл., `twitch_auto_catch_up`, переносится на новое устройство) и предложение «Догнать эфир» после паузы дольше 5 с. В плеере: индикатор с цветной точкой (`twitch-latency-dot`, токены статусов), «≈ 3 с» на телефоне, крупнее на ТВ, ⏩ и «1.05×» при догоне; переключатель в диалоге «Задержка»; плашка «Отставание от эфира 0:45 · Догнать эфир» поверх видео (на ТВ в фокусе). Высоту тона держит mpv (`audio-pitch-correction`). Строки ru/en/uk. Тесты `test/twitch_latency_test.dart`: фейковый эфир (сегменты 2 с с program date-time, рекламные интервалы, фейковые часы двигают плейхед со скоростью движка) — задержка, «К эфиру» к краю минус цель, догон 1,1×→1,05×→1× у цели, выключенный догон, реклама (1×, «К эфиру» отказывает, без предложения), пауза; widget-тесты индикатора и плашки на телефоне, компьютере и ТВ. QA: TWI-770…TWI-773.
- [x] **TWI-049** Удобный чат: ответы, упоминания, карточка зрителя, пауза прокрутки
  - Что: идеи Chatterino и 7TV (только идеи, без их ассетов). (1) Ответ на сообщение (`reply-parent-msg-id`, Helix Send Chat Message с `reply_parent_message_id`) и показ цитаты над ответом. (2) Подсветка упоминаний своего ника и заданных слов, отдельная вкладка «Упоминания». (3) Карточка зрителя по нажатию на ник: аватар, бейджи, сообщения этого зрителя за сессию, «Ответить», «Упомянуть», «Скрыть у меня». (4) Пауза прокрутки при наведении или скролле вверх с кнопкой «N новых сообщений ↓». (5) Отметка времени и «Первое сообщение» (тег `first-msg`). Без модерации чужих сообщений.
  - deps: TWI-012, TWI-024 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-12-02, 06 §6.5
  - done when: widget-тесты чата на фикстурах IRC/EventSub: цитата ответа, отправка ответа через фейковый Helix с `reply_parent_message_id`, подсветка и вкладка упоминаний, карточка зрителя с его сообщениями, пауза при скролле и счётчик «N новых», возврат вниз; бенчмарк `chat_bench_main` не хуже текущего более чем на 10 %.
  - Сделано: ядро отдаёт родителя ответа (`reply_parent_id`, `reply_parent_login`, `reply_parent_body` в `CoreChatMessage`, FRB перегенерирован); цитата «↳ @автор: текст» над ответом (из сообщения на экране, иначе из цитаты Twitch); ответ из карточки зрителя или меню строки — полоса «Ответ для @имя» над полем (×/Esc), отправка с id родителя → Helix `reply_parent_message_id`; вкладки «Чат» / «Упоминания · N» (до 100 упоминаний, не прореживаются на ТВ); карточка зрителя по нажатию на строку — аватар (Helix `users`), бейджи, его сообщения за сессию со временем, «Ответить», «Упомянуть», «Скрыть у меня» (с профилем — в блок-лист, иначе на сессию); пауза при скролле вверх и под мышью (настройка, вкл.) с «Чат на паузе» / «N новых сообщений ↓»; метка «Первое сообщение» и настройка «Время у сообщений». Тесты `test/chat_ux_test.dart` (21), `pa-frb` `replies_carry_the_parent`; каталог TWI-750…757. Бенчмарк `chat_bench_main` A/B на одном эмуляторе Android x86_64 (100 сообщений/с, 3 × 60 с): main — 23,03 с CPU, ветка — 23,18 с (+0,7 %).
- [x] **TWI-050** Уведомления «в эфире» с кадром и кнопкой «Смотреть»
  - Сделано: кадр эфира (Android — большая картинка, Linux — изображение уведомления, macOS — вложение), название и категория; «Смотреть» открывает эфир в приложении (`kinolune://twitch/live/<логин>`), «Не уведомлять о канале» выключает колокольчик избранного; эфиры одного опроса или в пределах минуты — одно сгруппированное уведомление (нажатие — «Главная» с «Сейчас в эфире»), фоновая проверка Android тоже группирует; тихие часы в настройках (уведомления приходят без звука и всплывающего окна). Тесты — `clients/flutter/app/test/live_notifications_test.dart`; ручная проверка на Linux (Wayland) и Android описана в PR.
  - Что: развитие TWI-009 (без облака, на существующих путях: фоновый опрос на компьютере и Android, локальные уведомления). Уведомление показывает кадр эфира, название и категорию; кнопка «Смотреть» открывает эфир в приложении (deep link), «Не уведомлять о канале»; несколько каналов за один опрос — одно сгруппированное уведомление; тихие часы. Платный push через наш сервер — только Kinolune+ (SUB-013), здесь не делается.
  - deps: TWI-009 · size: S · parallel: yes · веха: M10 · ref: запрос владельца 2026-12-02, ADR-0057
  - done when: тесты планировщика на фейковых часах: группировка, тихие часы, «Не уведомлять» отключает канал; тест разбора deep link открывает нужный эфир; ручная проверка на Linux (Wayland) и Android описана в PR.
- [x] **TWI-051** Мини-плеер эфира при переходах по приложению
  - Что: как в приложении Twitch: смахнуть плеер вниз (телефон), кнопка «Свернуть» или Esc (компьютер) — эфир продолжает играть в плавающем окошке поверх приложения, пока пользователь ходит по разделам; у окошка — кадр, LIVE, `RollingCount`, пауза, закрыть, нажатие разворачивает обратно с тем же потоком и чатом без перезагрузки. Позиция окошка — угол, перетаскивается к ближайшему углу. Нативный плеер; для встроенного плеера Twitch — только где встроенное окно можно переместить, иначе кнопка скрыта. На ТВ не делается (там PiP ОС, TWI-014).
  - deps: TWI-014, TWI-044 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-12-02
  - done when: widget-тесты: свернуть → окошко видно на других экранах, поток не пересоздаётся (счётчик фейкового плеера), развернуть возвращает плеер и чат; перетаскивание прилипает к углу; закрыть останавливает поток; на ТВ кнопки нет.
  - Сделано: «Свернуть» (`twitch-minimize`) в верхней панели нативного плеера для эфира и быстрый свайп вниз по видео на телефоне (яркость и громкость, которые свайп успел поменять, возвращаются); тот же виджет плеера с одним `GlobalKey` переезжает из полноэкранного маршрута в окошко оболочки и обратно за один кадр, поэтому движок, сессия прокси, контроллер задержки и чат не пересоздаются. Окошко 16:9 (на телефоне половина ширины, иначе 320 пт) в углу над всеми разделами, не заезжает на вкладки и полосу музыки; кадр, «В ЭФИРЕ», `LiveViewerCount` с плавной прокруткой, пауза и ✕ на «жидком стекле» (`PaGlass`); нажатие разворачивает плеер с той же позицией и чатом, перетаскивание прилипает к ближайшему углу. Повторное открытие того же канала разворачивает окошко, другой канал заменяет эфир; выключенный Twitch закрывает окошко. Встроенный плеер Twitch (store) и ТВ — без кнопки. Esc на компьютере по-прежнему закрывает плеер (клавиши обрабатывает `pa_player`, перехват — отдельная доработка). Тесты `test/twitch_mini_player_test.dart` (7), каталог TWI-510…514.

### 3.17. DIST — NAS-дистрибутив (Fedora bootc)

> **Решение владельца 2026-11-27: разработка дистрибутива — в самый конец очереди.** Не решён вопрос управления: нужен NAS-сервер или ПК с HDMI-CEC (пульт телевизора), это пока сложно; возможно, придётся разрабатывать своё устройство и производить его (например, в Китае) — решения нет (DEC-012). Новые задачи DIST, ОС-часть DSN-022 и образ Desktop/TV ([ADR о вариантах ОС](adr/)) не берём до завершения остального плана; исключения — поддержка зелёного CI и работающих обновлений уже выпущенного (P0) и мелкие правки по прямой просьбе владельца.

- [x] **DIST-001** Прототип образа
  - Что: `distro/Containerfile` FROM `quay.io/fedora/fedora-bootc:45@sha256:…` (пин по digest), Samba, Avahi, wsdd, firewalld, smartd, заглушки наших сервисов; ручная проверка `bootc switch`, `upgrade` и `rollback` на VM; ADR по фазе 0 (Go для установщика, нативный медиасервер или Quadlet).
  - deps: — · size: M · parallel: yes · веха: M8 · ref: 05 §1.4, §8 (фаза 0)
  - done when: VM переключается на образ и откатывается назад; ADR принят.
- [x] **DIST-002** Сборка образа в CI и политика подписи
  - Что: `podman build` → rechunk → `bootc container lint` → push в GHCR (`:<ver>`, `:beta`, `:stable`) → cosign (ключ в секрете или KMS) → SBOM (syft); на устройстве `policy.json` (по умолчанию reject, sigstoreSigned для нашего образа) и `registries.d` с sigstore attachments.
  - deps: DIST-001 · size: M · parallel: no · веха: M8 · ref: 05 §4.2 п.4, §6.2
  - done when: тест в CI — неподписанный образ отклоняется устройством.
- [x] **DIST-003** Брендинг ОС
  - Что: имя по DEC-004, `os-release` (`ID_LIKE=fedora`), `dnf swap fedora-logos generic-logos`, grub, plymouth и motd без Fedora; формулировка «основано на Fedora Linux». Запрос владельца 2026-11-25: (1) в выводе `fastfetch` — наш логотип (ASCII/ANSI из знака Kinolune, цвета из токенов) и имя «Kinolune OS …» по умолчанию для всех пользователей (`/etc/fastfetch/config.jsonc` или пресет в `/usr/share/fastfetch/`, fastfetch в образе, `LOGO=` в os-release для neofetch-совместимых утилит); (2) везде, где можно, наше имя вместо Fedora: `/usr/lib/os-release` (NAME, PRETTY_NAME, ID, `ID_LIKE=fedora` для совместимости, VERSION, HOME_URL/SUPPORT_URL/BUG_REPORT_URL на наш GitHub, LOGO, VARIANT, ANSI_COLOR), `/etc/issue`, motd, hostname по умолчанию, GRUB (GRUB_DISTRIBUTOR, заголовки BLS bootc/ostree), plymouth (свой логотип), свои иконки `system-logo`/`fedora-logo-icon` поверх generic-logos, `/etc/system-release`, `/etc/redhat-release` — только там, где этого требуют утилиты (задокументировать), lsb_release, если есть. Не ломать `dnf`/`rpm-ostree`/bootc (они читают `ID_LIKE`/`VERSION_ID`). Тест: grep по брендинговым местам собранного образа + `fastfetch --pipe`.
  - deps: DIST-001, DEC-004 · size: S · parallel: yes · веха: M8 · ref: 05 §7
  - done when: `grep -ri fedora` по брендинговым местам образа чист (кроме допустимой фактической ссылки). Сделано: `alpha-branding` при сборке — os-release `Kinolune OS` (`ID=kinolune-os`, `ID_LIKE=fedora`, `VERSION_ID` базы для dnf/bootc), `system-release`, issue, motd с «based on Fedora Linux», `DEFAULT_HOSTNAME=kinolune`, иконка `kinolune-logo-icon`; fastfetch в образе с логотипом-знаком Kinolune для всех пользователей; заголовки BLS — из `PRETTY_NAME`. `fedora-logos` и plymouth в базе нет (тест следит за fedora-logos). Тест `distro/tests/branding.sh` в CI; снимок — docs/screenshots/progress/dist-003.
- [x] **DIST-004** Установщик: обнаружение дисков (Go)
  - Что: `lsblk -J` + udev + `/sys/class/nvme/*/model`; имена вида «Samsung 990 PRO 1TB — /dev/nvme0n1»; десятичные размеры; фильтр loop, zram, sr и загрузочной флешки; признаки существующих данных (PTTYPE, blkid, mdraid); SMART.
  - deps: DIST-001 · size: M · parallel: yes · веха: M8 · ref: 05 §2.4 (чтение дисков)
  - done when: `go test` на записанных выводах lsblk и udev с 10 конфигурациями железа.
- [x] **DIST-005** Установщик: разметка, `bootc install`, конфигурация, файл ответов
  - Что: GPT и UEFI (ESP 1 GiB, /boot 2 GiB, root на btrfs с `@var`, опционально раздел данных); `bootc install to-filesystem` из containers-storage с `--target-imgref ghcr.io/…/alpha-os:stable` и `--enforce-container-sigpolicy`; hostname, пользователь (yescrypt, wheel), NetworkManager connection, `/var/lib/alpha/install.json`; режим `--answers answers.json`.
  - deps: DIST-004 · size: L · parallel: no · веха: M8 · ref: 05 §2.4
  - done when: неинтерактивная установка в QEMU даёт загружаемую систему, которая отслеживает реестр, а не локальный путь. Сделано: `alpha-installer install --answers FILE [--dry-run] [--yes]` (`distro/installer/internal/{answers,install}`, ADR-0166): GPT/UEFI через `sfdisk` (ESP 1 GiB, `/boot` 2 GiB ext4, root btrfs, опционально `kinolune-data`), `bootc install to-filesystem` из `containers-storage` (по умолчанию в контейнере payload через podman) с `--target-imgref` на реестр и `--enforce-container-sigpolicy`, `/var` в сабволюме `@var` через fstab, hostname, пользователь (yescrypt, wheel, `/var/home`), NetworkManager keyfile, `/var/lib/alpha/install.json`, метки SELinux; отказ для загрузочного/смонтированного диска и без `--yes`; минимальный диск ≈20.4 GB вместо временных 16 GB. Go-тесты на фейковом runner; `distro/tests/vm-install.sh` (OVMF, виртуальный NVMe): установленная система загружается, `bootc status` — `registry 10.0.2.2:…/alpha-os:dev`, `bootc upgrade --check` видит новый образ. Live-ISO — DIST-007, Secure Boot и CI-прогон — DIST-008.
- [ ] **DIST-006** Установщик: TUI (bubbletea)
  - Что: экран 1 (hostname, пользователь, пароль дважды, сеть DHCP или статика, выбор интерфейса); экран 2 (диск, «остаток под данные», опция LUKS); подтверждение вводом имени диска; прогресс; перезагрузка; ru и en.
  - deps: DIST-005 · size: M · parallel: yes · веха: M8 · ref: 05 §2.1, §2.3
  - done when: golden-тесты TUI (teatest); ручная установка на реальное железо. Ручная установка в ВМ Proxmox 2026-11-26 прошла (все 7 шагов, установка 3 мин 36 с, загрузка в установленную систему, вход, сеть DHCP, `.local`, Samba, админка `/healthz`); снимки — `docs/screenshots/progress/dist-proxmox-2026-11-26/`; найденное — BUG-031…034, DIST-034. Реальное железо ещё не проверено.
- [x] **DIST-007** Live-ISO
  - Что: `distro/installer/Containerfile` и `image-builder … generic-iso` с `--bootc-installer-payload-ref`; меньше 1.9 GiB (minimal-база, только нужные подпакеты linux-firmware, без документации и локалей, zstd); TUI стартует на tty1.
  - deps: DIST-005, DIST-002 · size: M · parallel: yes · веха: M8 · ref: 05 §6.2–6.3
  - done when: ISO собирается в CI, размер меньше 1.9 GiB, загружается в QEMU с OVMF. Сделано: `distro/scripts/build-iso.sh` — образ ОС (payload) + live-образ `distro/installer/Containerfile` (та же закреплённая база: squashfs хранит одинаковые файлы один раз; без документации, man, чужих локалей и прошивок GPU/NPU/аудио/WWAN; initramfs `dmsquash-live`, zstd) → `image-builder build generic-iso --bootc-installer-payload-ref ghcr.io/denishumen/alpha-os:stable` в привилегированном контейнере Fedora 45, проверка размера; ISO 1292 MiB (squashfs zstd). Меню GRUB «Install Kinolune OS» (+ basic graphics, copy to RAM), метка `Kinolune-OS-Installer`, live-система `Kinolune OS … Installer`; на tty1 и `ttyS0` — текстовое меню `alpha-live-installer` (en/uk/ru: диски, файл ответов с флешки или из примера, `--dry-run`, установка) до TUI DIST-006. Payload читается из squashfs, live-система с `selinux=0`, kmscon на tty1 замаскирован (ADR-0169). CI `.github/workflows/distro-iso.yml` (вручную, `main`, готовые PR в `distro/**`): сборка, размер, `distro/tests/iso-boot.sh` в QEMU/OVMF по последовательной консоли. На сервере сборки: ISO загружается до меню, а `INSTALL=1` ставит ОС с ISO офлайн и установленный диск загружается до входа. Журналы и снимки — docs/screenshots/progress/dist-007. Secure Boot + swtpm и установка в CI — DIST-008.
- [ ] **DIST-008** QEMU-тесты установки в CI
  - Что: OVMF с Secure Boot и swtpm; установка по файлу ответов на виртуальный NVMe и 3 HDD → проверки по SSH (`bootc status`, health-эндпоинты, `smbclient`).
  - deps: DIST-007 · size: M · parallel: yes · веха: M8 · ref: 05 §6.2 (test)
  - done when: сценарий зелёный на каждом PR в `distro/`.
- [x] **DIST-009** `alpha-updated`: агент обновлений
  - Что: check, download-only, apply, rollback через bootc; статус `bootc status --format=json`; API на unix-сокете (GET и POST update, rollback, настройки channel, auto и окна обслуживания); отключение `bootc-fetch-apply-updates.timer`.
  - deps: DIST-002 · size: M · parallel: yes · веха: M8 · ref: 05 §4.1–4.2
  - done when: go-тесты на моке bootc; ручная проверка на VM. Сделано: Go-демон `distro/updated` (только stdlib): check / `--download-only` / `--from-downloaded` + reboot / `switch` канала / rollback, статус из `bootc status --format=json`; API на `/run/alpha-updated/api.sock` (`root:alpha-admin 0660`, socket-юнит, аудит по `SO_PEERCRED`); настройки channel / auto / окно в `/var/lib/alpha/updated`; планировщик окна с вето медиасервера (`GET https://127.0.0.1:8487/api/v1/system/activity`, SRV-019, пин SHA-256 сертификата сервера; сомнение = отложить); таймер bootc замаскирован; тесты на fake bootc и через сокет; ADR-0164. Ручная проверка на VM — ожидает (чек-лист в `distro/updated/README.md`).
- [x] **DIST-010** Снапшоты `/var` и откат состояния
  - Что: read-only снапшот `@var` перед apply, хранение 3 последних, маркер для отката `@var` при откате ОС; совместимость с expand→contract миграциями (LIB-002).
  - deps: DIST-009, LIB-002 · size: M · parallel: yes · веха: M8 · ref: 05 §4.2 п.6, §2.4
  - done when: после отката ОС база медиасервера возвращается к снапшоту и открывается старой версией.
  - Сделано: `alpha-updated` перед перезагрузкой в обновление делает read-only снапшот `@var` в `@var-snapshots/` (хранит 3) и маркер `pending.json`; `alpha-var-restore.service` до `var.mount` возвращает `@var` к снапшоту, если ОС откатилась после загрузки новой версии (старый `/var` сохраняется как `…-replaced`); подтверждение по `boot-complete.target`; статус в `/v1/status`. ADR-0174. QEMU (`distro/tests/vm-install.sh`, шаг 7): обновление через агент → «миграция» базы → откат ОС → база снова схемы 1, медиасервер старой версии отвечает.
- [ ] **DIST-011** greenboot и тесты обновления и отката
  - Что: `required.d` (сеть, alpha-admin `/healthz`, медиасервер `/health`, smbd, root смонтирован rw), `wanted.d` (пулы, GPU — отказ диска с данными не откатывает ОС), `red.d` (диагностика в `/var/lib/alpha/failed-updates` и уведомление); QEMU-сценарии «N-1 → N» и «плохое обновление → автооткат».
  - deps: DIST-009, DIST-008 · size: M · parallel: yes · веха: M8 · ref: 05 §4.2 п.5, §6.2
  - done when: оба сценария зелёные в CI.
- [ ] **DIST-012** Каналы и поэтапная раскатка
  - Что: подписанный манифест `channels/<ch>.json` (minisign) хостится на GitHub Pages (SITE-004); когорты `hash(device_id) mod 100`; переход по digest; `halt` как стоп-кран; окно обслуживания с учётом активных сессий медиасервера.
  - deps: DIST-009, SITE-004 · size: M · parallel: yes · веха: M8 · ref: 05 §4.2 п.3, п.8
  - done when: тест: устройство вне когорты не обновляется; `halt` останавливает раскатку.
- [x] **DIST-013** `alpha-admin`: бэкенд (Go)
  - Что: аутентификация (пользователи ОС и роли), REST поверх D-Bus (systemd, NetworkManager, firewalld, UDisks2, logind), прокси к alpha-updated, самоподписанный TLS.
  - deps: DIST-001 · size: L · parallel: yes · веха: M8 · ref: 05 §5.1
  - done when: go-тесты на моках D-Bus; e2e в QEMU. Сделано: `distro/admin` — демон `alpha-admin` от собственного пользователя без root (песочница systemd, `IPAddressAllow` только LAN), изменения через D-Bus по polkit-правилу `50-alpha-admin.rules` (только наши действия); вход пользователями ОС через PAM-помощник `alpha-admin-auth` (socket-activated, root, `SO_PEERCRED`), входят только администраторы (`wheel`/`alpha-admin`), остальным — «Нет прав администратора»; сессии в памяти, cookie `__Host-` Secure/HttpOnly/SameSite=Strict, CSRF-токен + `Origin`, блокировка пары «учётная запись + адрес» и адреса, лимит попыток; REST: сервисы (статус, перезапуск, журнал), NetworkManager (статус, подключения up/down, Wi-Fi), firewalld (зоны, наши порты runtime+permanent), UDisks2 (диски, SMART, mount/unmount данных, системные ФС из `install.json` не трогаются), logind (перезагрузка/выключение с подтверждением и ингибиторами); прокси к сокету `alpha-updated`; самоподписанный ECDSA-сертификат в `/var/lib/alpha/admin`, отпечаток в `/api/v1/info`; OpenAPI; ADR-0174. Тесты: Go на фейковых systemd/logind/NM/firewalld/UDisks2 на приватном `dbus-daemon`, вход/блокировки/CSRF/прокси к фейковому `alpha-updated`, настоящий PAM в контейнере (`tests/pam-container.sh`), e2e в QEMU (`tests/vm-admin-e2e.sh`).
- [x] **DIST-014** `alpha-admin`: веб-интерфейс
  - Что: вход, дашборд (CPU, RAM, температуры, диски), сеть, пользователи, обновления (версия, release notes, применить или откатить, канал), «Расширенный режим (Cockpit)» только для LAN; управление обновлениями ОС из клиентского приложения через API медиасервера.
  - deps: DIST-013, DIST-009, DSN-003 · size: L · parallel: yes · веха: M8 · ref: 05 §5.1, §8 (фаза 2)
  - done when: e2e Playwright: обновление и откат из UI в QEMU. Сделано: веб-админка в `distro/admin/internal/webui` — статические HTML, CSS и ES-модули, встроенные в `alpha-admin` (`go:embed`), без сборки и CDN, под CSP `default-src 'self'`; ADR-0181. Страницы: вход пользователями ОС, обзор (CPU, RAM, диски с температурой и SMART, обновления, службы, сеть), обновления (проверить, скачать, установить сейчас с подтверждением или в окне обслуживания, откатить, канал, авто-режим, окно; ссылка «Что нового» на GitHub Releases), сеть и доступ из LAN, пользователи, общие папки и SSH (DIST-018, показываются, только если их перечисляет `/api/v1/openapi.yaml`; действия с пользователями повторно спрашивают пароль администратора), диски, службы с журналом, перезагрузка и выключение, «Расширенный режим (Cockpit)» — проём firewalld только для LAN; после перезагрузки страница сама ждёт сервер и открывает вход. Цвета — только семантические токены; палитры стали слоем генератора токенов (`design/tokens/palettes/`, CSS `[data-palette]`), первая — «Бордо и графит» из палитры v2, жидкое стекло с непрозрачным запасным вариантом и переключателем «Без прозрачности». Строки ru/en/uk. Тесты: `webui_test.go` (все ключи строк и плейсхолдеры, копия `tokens.css`, нет литералов цвета, inline-кода и внешних ресурсов, раздача и ETag), e2e `distro/admin/tests/vm-ui-e2e.sh` — две версии образа, Chromium (Playwright) входит, ставит обновление, ждёт перезагрузку, откатывает; версии трёх загрузок сверяются по журналу VM. Управление обновлениями ОС из клиентского приложения через медиасервер вынесено в DIST-035.
- [ ] **DIST-015** Сервис хранилища и мастер пулов
  - Что: выбор по цели («Максимум места», «Зеркало», «Баланс», «Надёжно») с расчётом ёмкости по логике `btrfs filesystem usage`; btrfs single, raid1, raid1c3, raid10; mdadm raid5 и raid6 с btrfs поверх; предупреждения SMART и SMR; сабволюмы media, photos, backups; systemd `.mount`; автоподключение библиотеки медиасервера.
  - deps: DIST-013 · size: L · parallel: yes · веха: M8 · ref: 05 §3.1–3.2
  - done when: QEMU-тест создаёт RAID5 из 3 дисков через API, переживает перезагрузку, библиотека видна серверу.
- [ ] **DIST-016** Обслуживание и уведомления
  - Что: smartd (короткий тест еженедельно, длинный ежемесячно), btrfs scrub, mdadm check по таймерам; `alpha-notify` (веб-UI, push в клиентское приложение через медиасервер, email по SMTP, ntfy или Telegram опционально); пороги заполнения 85 и 95 %.
  - deps: DIST-015 · size: M · parallel: yes · веха: M8 · ref: 05 §3.3
  - done when: деградация RAID в QEMU (отключённый диск) даёт уведомление меньше чем за 5 минут.
- [ ] **DIST-017** Мастер замены диска
  - Что: определение сбойного диска (модель, серийный номер, слот через ID_PATH и ledctl), выбор нового диска, `btrfs replace` или `mdadm --add`, прогресс ребилда.
  - deps: DIST-015, DIST-016 · size: M · parallel: yes · веха: M8 · ref: 05 §3.3 (замена диска)
  - done when: QEMU-сценарий замены диска в RAID1 и RAID5 зелёный.
- [ ] **DIST-018** Samba, пользователи и firewall
  - Что: генерация `smb.conf.d`, шары Media и Users/<name>, синхронизация пользователей (pdbedit), vfs_fruit и Time Machine, wsdd, Avahi (`<host>.local`); firewalld, зона home, только нужные порты; SSH выключен по умолчанию.
  - deps: DIST-013 · size: M · parallel: yes · веха: M8 · ref: 05 §5.2
  - done when: в QEMU-тесте `smbclient` с паролем пользователя админки работает; macOS видит шару.
  - Сделано частично 2026-11-26 (#431): Samba (шары Media и Users, пользователи через помощник с PAM, `fruit`, wsdd, Avahi), firewalld зона `home`, SSH выключен без ключей; `samba-container.sh` и `vm-admin-e2e.sh` в QEMU (`smbclient` с паролем пользователя) прошли. Осталось для галочки: macOS видит шару и Time Machine (NAS-01, NAS-02, NAS-05), Windows через wsdd.
- [ ] **DIST-019** Медиасервер в образе и VAAPI
  - Что: пакет `alpha-media` из SRV-018, systemd unit, группы render и video, `/var/lib/alpha-media`; Intel (intel-media-driver, libvpl) и AMD (mesa-va-drivers-freeworld) — по DEC-005; CI-проверка совпадения версий Mesa freeworld и Fedora.
  - deps: DIST-002, SRV-018, DEC-005 · size: M · parallel: yes · веха: M8 · ref: 05 §4.3, §5.2
  - done when: на Intel N100 и AMD APU `vainfo` показывает HEVC, сервер транскодирует аппаратно.
- [ ] **DIST-020** Вариант образа с NVIDIA [фаза 2]
  - Что: `Containerfile.nvidia` со стадией akmods, подпись kmod своим ключом (KMS), MOK-флоу в установщике и UI; CI не публикует образ, если kmod не собрался под новое ядро.
  - deps: DIST-019 · size: L · parallel: yes · веха: M8 · ref: 05 §4.3
  - done when: NVENC работает на реальной карте с Secure Boot после регистрации MOK.
- [ ] **DIST-021** Веб-установщик для NAS без монитора [фаза 2]
  - Что: HTTP-фронтенд того же бэкенда установщика, PIN на экране TUI, адрес `http://<ip>`.
  - deps: DIST-006, DIST-014 · size: M · parallel: yes · веха: M10 · ref: 05 §2.2 (E), §2.3
  - done when: установка с телефона в той же LAN; без PIN доступ запрещён.
- [ ] **DIST-022** LUKS2 + TPM2 [фаза 2]
  - Что: шифрование системного диска и пулов (`systemd-cryptenroll`, PCR 7), recovery-ключ показывается один раз и в виде QR; по умолчанию выключено.
  - deps: DIST-005 · size: M · parallel: yes · веха: M10 · ref: 05 §2.4 (шифрование)
  - done when: QEMU со swtpm загружается без ввода пароля; recovery-ключ открывает диск.
- [ ] **DIST-023** Режим «Медиа-архив»: mergerfs + SnapRAID [фаза 2]
  - Что: диски разного размера добавляются по одному; `snapraid sync` ежедневно, `scrub -p 5` еженедельно; отображение в мастере пулов.
  - deps: DIST-015 · size: M · parallel: yes · веха: M10 · ref: 05 §3.1–3.2
  - done when: QEMU-тест восстанавливает файлы после потери одного диска.
- [ ] **DIST-024** Хостинг ISO
  - Что: Cloudflare R2 за `download.<domain>`, GitHub Release с `.sha256` и `.sig` (файл меньше 2 GiB), зеркало SourceForge, опционально torrent.
  - deps: DIST-007, SITE-006 · size: S · parallel: yes · веха: M8 · ref: 05 §6.3, S §8
  - done when: страница загрузки ведёт на R2; контрольная сумма и подпись проверяются по инструкции.
- [ ] **DIST-025** (owner) Раннер с реальным железом
  - Что: self-hosted runner с Intel N100, AMD и NVIDIA для ночных тестов дистрибутива и транскодирования; только для main и `workflow_dispatch`.
  - deps: DIST-008 · size: M · parallel: yes · веха: M8 · ref: 05 §6.2, §8 (фаза 2)
  - done when: ночной прогон установки и обновления на железе зелёный.
- [ ] **DIST-026** Переход на новую major-версию Fedora (45 → 46)
  - Что: runbook и первый реальный переход: смена `FROM`, CI, 2–4 недели в beta, затем stable.
  - deps: DIST-011 · size: M · parallel: yes · веха: M10 · ref: 05 §4.2 п.9, §9
  - done when: устройства beta-канала обновились на 46 без откатов.
- [ ] **DIST-027** Бэкапы и снапшоты пулов [P2]
  - Что: снапшоты по расписанию, «Предыдущие версии» в Windows через `vfs_shadow_copy2`, бэкап на USB-диск, в S3 или B2, на другой NAS.
  - deps: DIST-015 · size: L · parallel: yes · веха: M10 · ref: 05 §8 (фаза 3)
  - done when: файл восстанавливается из «Предыдущих версий» в Windows.

- [ ] **DIST-028** ТВ-оболочка ОС: исследование и ADR [может быть]
  - Что: эксперимент по запросу владельца 2026-11-17 («по аналогии со SteamOS и Bazzite»). Брать только после 100 % готовности и редизайна. Сравнить: (а) «Kinolune-сессия» — свой полноэкранный режим на готовом Wayland-композиторе (gamescope — BSD-2, как в SteamOS/Bazzite; или cage — MIT, киоск), приложение в ТВ-режиме; (б) слегка изменённый KDE Plasma (Plasma Bigscreen как ориентир, автозапуск Kinolune, свои настройки); свой композитор с нуля — не делаем (месяцы работы, ниже качество). Переключение как в Bazzite: SDDM с автологином в нужную сессию, «Рабочий стол» ↔ «Вернуться в Kinolune» без перезагрузки; без монитора — headless NAS (DIST-021). Лицензии: только совместимые с MPL/LGPL, без GPL в нашем коде. Дополнение (запрос владельца 2026-11-27): интерфейс ТВ-версии дистрибутива по дизайну должен быть похожим на Apple TV (сетка приложений/разделов, фокус с увеличением, верхняя полка, материалы-стекло) — продумать, как грамотно вписать в Kinolune, без ассетов и названий Apple.
  - deps: DIST-019, DSN-021 · size: S · parallel: yes · веха: M12 · ref: запрос владельца 2026-11-17, docs/research/05-nas-linux-distro.md
  - done when: ADR с выбором композитора и схемой сессий принят владельцем; оценка объёма DIST-029…DIST-031 уточнена.
- [ ] **DIST-029** Kinolune-сессия: вход сразу в полноэкранный Kinolune [может быть]
  - Что: отдельная сессия Wayland (gamescope или cage по ADR DIST-028) с Kinolune в ТВ-режиме на весь экран, автологин при подключённом мониторе/ТВ; Kinolune ставится в `Containerfile` из DNF-репозитория PKG-023 (`/etc/yum.repos.d/kinolune.repo`, ключ `packaging/linux/kinolune-repo-public.asc`); HDR и VRR через композитор; пульт: HDMI-CEC, геймпады, клавиатура; перезапуск приложения при падении; экран блокировки и сон по пульту.
  - deps: DIST-028 · size: L · parallel: yes · веха: M12 · ref: DIST-028
  - done when: на тестовом ПК с ТВ загрузка приводит сразу в Kinolune, пульт по CEC управляет, падение приложения не оставляет чёрный экран.
- [ ] **DIST-030** Переключение «Рабочий стол ↔ Kinolune» и доработанный KDE Plasma [может быть]
  - Что: как «Switch to Desktop» в Bazzite: кнопка в Kinolune переключает на сессию KDE Plasma (процессы Kinolune-сессии останавливаются), ярлык «Вернуться в Kinolune» на рабочем столе — обратно; Plasma слегка изменена под систему (тема по редизайну, автозапуск, крупный режим для дивана); выбор сессии по умолчанию в настройках.
  - deps: DIST-029 · size: M · parallel: yes · веха: M12 · ref: DIST-028
  - done when: переключение в обе стороны без перезагрузки за ≤ 10 с; после перезагрузки открывается выбранная по умолчанию сессия.
  - Продолжение (запрос владельца 2026-11-25): свою тему Plasma и SDDM здесь не делать — брать тему Kinolune OS «в духе экосистемы Apple» из DSN-023.
- [ ] **DIST-031** Системные настройки внутри оболочки [может быть]
  - Что: всё, без чего из Kinolune-сессии иначе пришлось бы выходить на рабочий стол: Wi-Fi и сеть (экран из DIST-032), звук и выход (HDMI/ARC), разрешение и HDR, Bluetooth-пульты и геймпады, питание (сон, выключение), обновления ОС (bootc, DIST) — экраны в стиле приложения, работают с пульта. Дополнение (запрос владельца 2026-11-27): меню настроек — как в Apple TV по понятности: крупные пункты, плавные анимации переходов, у каждого пункта короткая подпись «за что отвечает», понятно, куда нажимать, с пульта и мыши. Внешний вид — в стиле редизайна (DSN-017, DSN-022, docs/design/palette-v2.md); редизайн делается отдельно после завершения функционала, логика может появиться раньше в текущем стиле.
  - deps: DIST-029 · size: L · parallel: yes · веха: M12 · ref: DIST-028
  - done when: на тестовом ПК подключение к Wi-Fi, смена звука на HDMI, пара Bluetooth-пульта и обновление ОС делаются с пульта без рабочего стола.

- [x] **DIST-032** Wi-Fi и сеть прямо с главной
  - Что: запрос владельца 2026-11-18 — на мини-ПК с нашим дистрибутивом Wi-Fi должен настраиваться сразу из Kinolune, без рабочего стола. Через NetworkManager по D-Bus (без root: polkit-правило образа для пользователя Kinolune), показывается, только если в системе есть Wi-Fi-адаптер и NetworkManager (наш дистрибутив и любой Linux-десктоп; на Android/iOS/macOS/Windows — нет, там системные настройки). На главной в верхней панели — значок сети (уровень сигнала, «нет сети», «вход в сеть» для captive portal); по нажатию — панель в стиле приложения: список сетей с сигналом и замком, подключение, ввод пароля (экранная клавиатура или с телефона по UI-027), скрытая сеть, «Забыть сеть», автоподключение, проводная сеть и её статус, IP и «Проверить интернет»; всё с пульта и геймпада, фокус как в ТВ-режиме. Пароли — только в NetworkManager (не в нашей БД, логах и синхронизации). Вид — по дизайн-системе, как оболочка в духе SteamOS (DIST-028…031); DIST-031 берёт этот экран, а не делает свой.
  - deps: DIST-001, UI-027 · size: M · parallel: yes · веха: M8 · ref: запрос владельца 2026-11-18
  - done when: в VM/контейнере с NetworkManager и `mac80211_hwsim` (виртуальные Wi-Fi-точки с WPA2 и открытой) приложение находит сети, подключается с паролем и без, «забывает» сеть, показывает «нет сети» при отключении; widget-тесты панели (ТВ-фокус, телефон, десктоп); значок не показывается без Wi-Fi-адаптера. Сделано (ADR-0167): клиент NetworkManager на Dart по системному D-Bus (пакет `dbus`, MPL-2.0; ядро и FRB не менялись) — поиск сетей с сигналом и замком, подключение с паролем и без, скрытая сеть, «Забыть сеть», автоподключение, вкл./выкл. Wi-Fi, кабель, IP, «Проверить интернет» и captive portal; пароль уходит только в NetworkManager, профиль с неверным паролем удаляется; значок на главной (компьютер, узкое окно, верхнее меню ТВ) и панель «Сеть» с фокусом стрелками, ru/en/uk; только Linux с NetworkManager и Wi-Fi-адаптером; в образе — NetworkManager-wifi и polkit-правило для группы `kinolune` (`sysusers.d`). Тесты — `app/test/network_nm_test.dart` (поддельный NetworkManager на своей шине D-Bus), `app/test/network_panel_test.dart` (компьютер, телефон, ТВ), живой сценарий `distro/tests/wifi-hwsim-vm.sh` (VM Fedora Cloud, `mac80211_hwsim`, точки WPA2 и открытая, пользователь группы `kinolune` без root) — пройден; на настоящем ПК с Wi-Fi и в VM образа Kinolune OS — не проверялось.
- [ ] **DIST-033** Сервер Kinolune: настройка с телефона в пару нажатий
  - Что: запрос владельца 2026-11-19. Готовый сервер (в будущем — своё производство): включили — приложение на телефоне находит его само (NET-009) и настраивает в пару нажатий (UI-042, UI-046, SRV-003: имя, хранилище, Wi-Fi DIST-032), без SSH и веб-админки; телевизор подключается так же. Привод и диски на сервере — позже, веха M14 (PLAY-020).
  - deps: UI-046, SRV-003 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19, ADR-0139
  - done when: в VM с образом дистрибутива первая настройка с телефона (обнаружение, имя, хранилище, Wi-Fi) проходит без SSH и веб-админки; ТВ находит настроенный сервер и играет фильм.
- [ ] **DIST-034** Установщик: подробный прогресс каждого шага (как в pacman)
  - Что: запрос владельца 2026-11-26 после установки в Proxmox. Сейчас во время установки ~3,5 мин висит лог команд и счётчик «Прошло 2m49s» — не видно, что происходит и сколько осталось (`docs/screenshots/progress/dist-proxmox-2026-11-26/``04-installing-no-progress.jpg`). Нужно, как при обновлении в pacman: у каждой задачи своя строка с полосой прогресса — разметка, файловые системы, копирование образа (слои/объекты с МБ, скоростью МБ/с и оставшимся временем), bootloader, настройка пользователя и сети, финализация; общая полоса сверху с общим ETA; лог команд — по клавише (например, `L`) или в `/run/alpha-installer/install.log`. Источник прогресса — вывод `bootc install`/`ostree` (`--progress-fd` в JSON, если есть) и размер payload; где точного прогресса нет — честная «бегущая» полоса со скоростью записи на диск. То же оформление — для обновлений из консоли (`alpha-updated`, позже).
  - deps: DIST-006 · size: M · parallel: yes · веха: M8 · ref: запрос владельца 2026-11-26
  - done when: teatest экрана установки на записанном потоке прогресса (несколько шагов, скорость, ETA, ошибка шага); в QEMU-тесте ISO прогресс движется на всех шагах и финальное время близко к ETA; ru/en/uk. Сделано (done-when выполнен; галочка — после DIST-006, у которого не проверено реальное железо): установщик сообщает о каждой задаче событиями (`distro/installer/internal/install/progress.go`): разметка, файловые системы, копирование образа, загрузчик, пользователь и сеть, завершение; копирование меряется байтами, записанными на целевой диск (`/sys/block/<диск>/stat`), против распакованного размера payload × `CopyRatio` 1.05 (замер в QEMU: 2.22 ГБ на 2.16 ГБ), полоса не доходит до 100 % раньше перехода bootc к загрузчику; у загрузчика — бегущий блок. Экран TUI: строка с полосой `[####----]`, процентом и временем на задачу, у копирования «949 MB of 2.3 GB, 90.8 MB/s, 14s left», сверху «Всего» с общим ETA (скорость текущей задачи + типичное время остальных), `L` — журнал команд; ошибка шага — `[!!]` с текстом и «Не удался шаг: …» на экране ошибки; ru/en/uk. Поток событий — `/run/alpha-installer/progress.jsonl`, его проверяет `alpha-installer progress` (все задачи закончились, копирование двигалось, прогноз на середине в пределах ±25 %). Тесты: записанный поток установки ISO в QEMU — эталонные экраны uk/en/ru, ошибка шага, teatest через рантайм Bubble Tea; `INSTALL=tui distro/tests/iso-boot.sh` ждёт строку копирования со скоростью и запускает `alpha-installer progress`. Ручная проверка на Proxmox и реальном железе — QA INST-13. Консольные обновления (`alpha-updated`) — позже, отдельной задачей.
- [ ] **DIST-035** Обновления Kinolune OS из клиентского приложения
  - Что: выделено из DIST-014. Вкладка «Сервер» клиентского приложения (на NAS с Kinolune OS) показывает версию ОС, наличие обновления, «Установить сейчас», «Откатить» и канал — как веб-админка. Медиасервер на той же машине проксирует администраторам семьи `alpha-admin` (`/api/v1/system/update…`, ADR-0165) или сокет `alpha-updated`; без Kinolune OS раздела нет.
  - deps: DIST-014, DIST-009 · size: M · parallel: yes · веха: M8 · ref: 05 §5.1, §8 (фаза 2)
  - done when: контракт-тест эндпоинта медиасервера на фейковом агенте; widget-тест экрана; e2e в QEMU: обновление и откат из приложения (desktop, Linux под Wayland); ru/en/uk.
- [ ] **DIST-036** Обновления ОС с экрана без пароля: уведомление и меню «Обновить»
  - Что: запрос владельца 2026-11-27. Обновление Kinolune OS ставится из графического интерфейса кнопками, **без пароля sudo**: локальный пользователь сессии (Kinolune-сессия, рабочий стол, ТВ) запускает проверку, загрузку, установку и откат через `alpha-updated` по узкому polkit-правилу (только эти действия, только активная локальная сессия; удалённо — как сейчас, через админку с входом). Когда выходит новая версия, в правом верхнем углу на 3–5 с появляется небольшое аккуратное уведомление «Доступно обновление Kinolune OS <версия>»; нажатие открывает меню обновления: крупная кнопка «Обновить», ниже — описание выпуска (release notes канала, DIST-012), размер и ожидаемое время; после установки — «Перезагрузить сейчас / позже». Ничего не ставится без согласия, кроме автоматического режима, если пользователь его включил. Внешний вид — в стиле редизайна (DSN-017, DSN-022, docs/design/palette-v2.md); редизайн делается отдельно после завершения функционала, логика может появиться раньше в текущем стиле.
  - deps: DIST-035, DIST-012, DIST-011 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-27
  - done when: polkit-тест (локальная активная сессия — да, ssh и неактивная — нет, только наши действия); widget-тесты уведомления (появляется на 3–5 с, исчезает, открывает меню) и меню (кнопка, заметки, ход установки) на ТВ и компьютере (ru/en/uk); e2e в QEMU: уведомление о новой версии → «Обновить» без пароля → перезагрузка в новую версию → откат.
- [ ] **DIST-037** Загрузка и установка обновления: логотип и аккуратная полоса вместо отладочного текста
  - Что: запрос владельца 2026-11-27. При включении и перезагрузке вместо отладочного вывода (POST, сообщения ядра и systemd) — только логотип Kinolune и аккуратная полоса загрузки (plymouth со своей темой, `quiet splash`, тихий GRUB с таймаутом 0 и показом меню по Shift/Esc; на дисплеях без поддержки — простой текстовый режим). Когда ставится обновление (bootc/ostree применяет развёртывание при перезагрузке, `ostree-finalize-staged`, откат greenboot) — та же тема, но с отдельной полосой обновления и временем «осталось ~N с», без технических строк; подробный лог — по клавише и в журнале. Внешний вид — в стиле редизайна (DSN-017, DSN-022, docs/design/palette-v2.md); редизайн делается отдельно после завершения функционала, логика может появиться раньше в текущем стиле.
  - deps: DIST-003, DIST-011, DSN-022 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-27
  - done when: в QEMU снимки экрана загрузки показывают только логотип и полосу (никакого текста ядра/systemd), обновление — полосу и «осталось»; по Esc виден лог; загрузка не медленнее прежней более чем на 1 с; тест образа проверяет тему plymouth и параметры ядра.

### 3.18. DSN — дизайн-система и ассеты

- [x] **DSN-001** Инструмент и структура `design/`
  - Что: выбор Figma или Penpot (для open source рекомендуется Penpot; источник правды — JSON в git, а не файл макетов); каталоги tokens, icons/svg, brand, illustrations, motion, placeholders; `LICENSES.md` для шрифтов и иконок; Git LFS.
  - deps: — · size: S · parallel: yes · веха: M0 · ref: 01 §5.1–5.2
  - done when: ADR о дизайн-инструменте; структура создана.
- [x] **DSN-002** Токены W3C DTCG
  - Что: primitive (палитра, отступы 4–100, радиусы, тени), semantic (`bg/base`, `text/*`, `accent`, `accent/live`, `focus/*`, `badge/*`, `scrim`, `glass/thin|regular|thick`, `motion/*`), component (`poster/focus/scale` и т. п.), профили плотности (TV, desktop, tablet, phone).
  - deps: DSN-001 · size: M · parallel: yes · веха: M0 · ref: 01 §4.3–4.7, §4.10 п.1–2
  - done when: JSON проходит валидацию DTCG; значения из 01 §4 перенесены.
- [x] **DSN-003** Пайплайн Style Dictionary и контраст-линт
  - Что: генерация `tokens.dart`, `Tokens.swift`, `tokens.css` (админки и сайт) в CI; проверка актуальности сгенерированного; проверка контраста WCAG AA для текстовых пар.
  - deps: DSN-002, REPO-001 · size: S · parallel: yes · веха: M0 · ref: 01 §5.2 (CI-шаги)
  - done when: изменение токена без перегенерации роняет CI; пара с контрастом меньше 4.5:1 роняет CI.
- [x] **DSN-004** Набор иконок и конвейер
  - Что: основа — Lucide (ISC) или Phosphor (MIT), доработка (штрих 1.75–2 px на 24 px); svgo и линтер (stroke, viewBox); генерация `Icon.*` для Flutter и asset catalog (или шаблоны SF Symbols) для Swift.
  - deps: DSN-001 · size: M · parallel: yes · веха: M1 · ref: 01 §4.8, §5.2
  - done when: 60 базовых иконок MVP доступны на обеих платформах; линтер в CI.
- [x] **DSN-005** Шрифты
  - Что: Inter Variable (OFL) для не-Apple платформ, проверка кириллицы (запасные варианты — Manrope или Golos UI); на Apple — системный SF; лицензии в `LICENSES.md`; табличные цифры.
  - deps: DSN-001 · size: S · parallel: yes · веха: M1 · ref: 01 §4.4
  - done when: образец типографики ru и en утверждён; шрифты подключены во Flutter.
- [x] **DSN-006** Бренд, иконки приложения, плейсхолдеры
  - Что: логотип; мастер иконки 1024+; layered image для tvOS (2–5 слоёв) и Liquid Glass (Icon Composer); Android adaptive (foreground, background, monochrome) и баннер TV 320×180; Windows ICO и ассеты MSIX; Linux hicolor, `.desktop` и AppStream; собственные плейсхолдеры постеров и обложек; иллюстрации пустых состояний.
  - deps: DSN-001, DEC-004 · size: L · parallel: yes · веха: M5 · ref: 01 §5.2 п.3
  - done when: все платформенные ассеты генерируются из мастер-файлов скриптом.
  - Итог: знак, словесный знак, акцент `color.lune`, Android (adaptive, themed, TV-баннер), Linux, Windows ICO, веб и плейсхолдеры — `design/brand/`; Apple-слои, MSIX, AppStream и пустые состояния перенесены в DSN-016.
- [x] **DSN-007** Иконки источников и сервисов
  - Что: нейтральные иконки протоколов; Plex, Jellyfin, Emby, Twitch и TMDB — только официальные ассеты и строго по их brand guidelines (проверка в LEGAL-009).
  - deps: DSN-004, LEGAL-009 · size: S · parallel: yes · веха: M4 · ref: 01 §4.8, 06 §1.5
  - done when: на каждый brand-ассет есть ссылка на гайдлайн в `LICENSES.md`.
  - Сделано: группа иконок `source` (глифы Lucide и свой полумесяц знака для своего сервера) и реестр `design/icons/sources.json` — 20 источников и сервисов (протоколы, Plex, Jellyfin, Emby, Nextcloud, облака, Twitch, TMDB) → глиф и ссылка на brand guidelines; генерируются `PaSourceIcon` для Flutter и Swift, плитка `PaSourceBadge` на токенах стекла; приложение рисует типы источников этими глифами вместо Material. Чужих логотипов нет: их guidelines запрещают логотип как знак совместимости или требуют разрешения — у каждого продукта ссылка в таблице `design/LICENSES.md`, `icons:lint` её требует, официальный логотип пропускается только со строкой там и в `brand_allowed`.
- [ ] **DSN-008** Макеты: TV как референс
  - Что: Home, сетка, Detail фильма и сериала, OSD плеера, настройки, источники, профили, «Состояние»; затем адаптации для телефона, планшета и десктопа; без ассетов и текстов Infuse.
  - deps: DSN-002 · size: L · parallel: yes · веха: M1 · ref: 01 §2, §4.10 п.6
  - done when: макеты в репо (экспорт или ссылка), владелец утвердил.
- [ ] **DSN-009** Макеты: музыка и Twitch
  - Что: Now Playing, альбом, артист, очередь, тексты, мини-плеер; главная Twitch, канал, VOD с полосой глав, плеер с чатом на всех плотностях.
  - deps: DSN-008 · size: M · parallel: yes · веха: M6 · ref: 01 §4.11, §2.6, 06 §6
  - done when: макеты утверждены владельцем.
- [ ] **DSN-010** Спецификация компонентов
  - Что: состояния default, focused, pressed, disabled и selected для каждого компонента из 01 §4.9 на каждой плотности; handoff-документ.
  - deps: DSN-008 · size: M · parallel: yes · веха: M1 · ref: 01 §4.9, §5.2 п.6
  - done when: `docs/dev/components.md` покрывает все компоненты MVP.
- [ ] **DSN-011** [M9] Полировка фокуса и параллакса
  - Что: tilt по тачпаду на tvOS, блик, layered images для hero и Top Shelf, затемнение при бездействии; коэффициенты подбираются на реальном TV.
  - deps: TV-003, TV-007 · size: M · parallel: yes · веха: M9 · ref: 01 §4.2
  - done when: коэффициенты зафиксированы в токенах; одобрено при проверке на телевизоре.
- [ ] **DSN-012** [M9] Материалы Glass и Liquid Glass, динамический акцент
  - Что: Glass для не-Apple платформ (blur 30–60, насыщенность, тонировка, блик по краю) с автоматическим fallback по профилю производительности; на Apple — нативный `glassEffect`; доминантный цвет арта с проверкой WCAG; Ambient-подсветка в плеере.
  - deps: UI-003 · size: L · parallel: yes · веха: M9 · ref: 01 §4.5–4.6
  - done when: на Fire TV Stick blur выключается автоматически; golden-тесты обоих режимов.
  - План 2026-12-02: материал «жидкое стекло» и его токены в ядре вынесены в DSN-024; здесь остаются динамический акцент, Ambient и нативный материал Apple.
  - Сделано частично (2026-12-03): в `pa_design` — динамический акцент (`PaAccent.dominant` / `fromImage` / `fromProvider`: доминантный цвет арта по оттенкам без серого, чёрного и белого; `ensureContrast` доводит светлоту до WCAG 4,5:1 к поверхности, `onColour` — светлый или тёмный текст на акценте из токенов; `PaDynamicAccent` и `PaArtAccent` с кешем), Ambient-подсветка `PaAmbientLight` (2–3 мягких пятна 6–12 %, дрейф 45 с; без дрейфа при Reduce Motion и слабом профиле, выключена при «Уменьшить прозрачность» и высоком контрасте), профиль производительности `PaDeviceFacts` (Fire TV, ТВ-приставки < 3 ГБ, low-RAM, экономия энергии → без размытия); приложение узнаёт факты устройства на Android (канал `performanceFacts`) и ставит `PaGlassSettings` над всеми экранами. Тесты `design/flutter/pa_design/test/accent_test.dart`, `ambient_test.dart`, golden-тесты Ambient под стеклом в режиме стекла и в fallback. Осталось: проверка на живом Fire TV Stick, нативный `glassEffect` на Apple, подключение Ambient и акцента к плееру и странице «Подробнее» (DSN-020), системный флаг «Уменьшить прозрачность» с платформ.
- [x] **DSN-013** [M9] Движение (motion)
  - Что: spring для фокуса, переходы между страницами, hero-переход (постер → Detail, обложка → Now Playing), появление OSD, кроссфейд арта с debounce; соблюдение Reduce Motion.
  - deps: UI-003 · size: M · parallel: yes · веха: M9 · ref: 01 §4.7
  - done when: при включённом Reduce Motion нет параллакса и tilt (тест).
  - План 2026-12-02: токены и примитивы движения в ядре вынесены в DSN-025; здесь остаются переходы между экранами и OSD.
  - Сделано: на токенах DSN-025 — единый переход страниц `KPageTransitionsBuilder` (motion.page: проявление и подъём на 2 %) на всех платформах, при Reduce Motion — только затухание; `KFocusable` берёт Reduce Motion из `PaMotion` (флаг ОС или настройка приложения): нет масштаба фокуса, «дыхания» блика и блика за курсором (параллакс и tilt), тест `app/test/motion_test.dart`; кроссфейд фона «Главной» — `PaAnimatedSwap` (debounce, без дублирования ключей при A → B → A). OSD плеера уже следовал Reduce Motion (pa_player). Hero «постер → страница» (`PaHero`) подключается вместе с переводом карточек на `PaCard` (DSN-020): одинаковые карточки в нескольких рядах «Главной» требуют тегов, уникальных в пределах маршрута.
- [ ] **DSN-014** Скриншоты для сторов
  - Что: только public domain или CC BY контент (Blender Open Movies) и собственные плейсхолдеры, без арта TMDB; размеры под все сторы.
  - deps: DSN-008, UI-009 · size: M · parallel: yes · веха: M10 · ref: 01 §5.2 (правовые правила)
  - done when: комплекты для App Store, Google Play, Microsoft Store, Flathub и F-Droid готовы.
- [ ] **DSN-015** [M9] Аудит визуальной консистентности
  - Что: сравнение Flutter-экранов и tvOS SwiftUI с макетами на 4 плотностях, исправление расхождений, обновление golden-тестов.
  - deps: CI-009, DSN-012, TV-007 · size: M · parallel: yes · веха: M9 · ref: 01 §4.10
  - done when: список расхождений закрыт; golden-тесты зелёные.
- [x] **DSN-016** Бренд: Apple-слои, MSIX, AppStream и иллюстрации пустых состояний
  - Что: остаток DSN-006, не нужный для релиза 0.1: layered image для tvOS (2–5 слоёв) и Liquid Glass (Icon Composer `.icon`), ассеты MSIX (Square44/150, Wide310, StoreLogo, scale-100…400), AppStream metainfo с иконками, иллюстрации пустых состояний; всё — из мастеров `design/brand/src` тем же генератором.
  - deps: DSN-006 · size: M · parallel: yes · веха: M5 · ref: 01 §5.2 п.3, design/brand/README.md
  - done when: ассеты генерируются `just design brand`, `brand:check` в CI зелёный.
  - Сделано 2026-12-03: из знака v2 «Стеклянный полумесяц» тем же `brand-build-v2.mjs` в `design/brand/export/`: бандл Icon Composer `apple/icon-composer/Kinolune.icon` (плоские слои стекла и глифа, градиент фона со светлым и тёмным видом; стекло, блик и тень добавляет система), слои tvOS Back/Middle/Front уже были; MSIX `windows/msix/Assets` (Square44 scale-100…400 и targetsize-16…256 с unplated, Square150, Wide310, StoreLogo) и фрагмент манифеста `VisualElements.xml`; AppStream `linux/app.kinolune.metainfo.xml` (ru/en/uk, скриншоты 0.1, branding) — копируется в `packaging/app/linux` и ставится в AppImage, deb и rpm в `/usr/share/metainfo`; шесть иллюстраций пустых состояний для тёмного и светлого интерфейса `empty-states/{dark,light}/*.svg` (исходник `design/brand/v2/src/empty-states.mjs`). `npm run check` зелёный. Не проверено: открытие `.icon` в Icon Composer и сборка MSIX — нужен Mac и Windows; подключение иллюстраций в приложении — DSN-021.
- [ ] **DSN-017** Дизайн v2: концепция «одной умной главной» (уровень Netflix/Crunchyroll)
  - Что: новая информационная архитектура — фильмы, сериалы, аниме и музыка рядами карточек на одной главной, минимальное меню; визуальный язык v2 (карточки, hero, переходы, анимации), макеты на 4 плотностях, ТВ-навигация. Основа — docs/design/vision-v2.md. Цвета и материалы — [docs/design/palette-v2.md](design/palette-v2.md) (2026-11-26, предварительный выбор владельца — № 12 «Бордо и графит»): только семантические токены, палитра меняется или сдвигается одним файлом, «жидкое стекло» и почти незаметные переливы градиентов. Референсы настроения (комнаты с домашним кинотеатром) и всплывающее окошко-превью при задержке указателя или фокуса на постере дольше 3 с — там же (2026-11-26).
  - deps: UI-007, UI-008, UI-009, UI-010 · size: L · parallel: no · веха: M10 · ref: docs/design/vision-v2.md, docs/design/palette-v2.md
  - done when: утверждённые владельцем макеты и токены v2; ADR про новую IA.
- [ ] **DSN-018** Локальные рекомендации и изучение интересов
  - Что: модель вкусов по профилю на устройстве (история, досмотры, оценки, жанры, люди, студии), ряды «Потому что вы смотрели…», «Продолжить серию», «Новое по вашим интересам»; объяснимость; без облака.
  - deps: LIB-012, LIB-009, DSN-017 · size: L · parallel: yes · веха: M10 · ref: docs/design/vision-v2.md, ADR-0004
  - done when: офлайн-оценка на синтетической истории просмотров (precision@10 выше базового «популярное по жанру»); тесты приватности (данные не покидают устройство, кроме sync семьи).
- [ ] **DSN-019** Трейлеры: автопоиск, превью на карточке и внутри, выбор языка
  - Что: поведение и источники трейлеров делает UI-036 (ADR-0100); здесь — их вид в новом дизайне: hero с трейлером, переходы баннер → полный экран, выбор языка трейлера в карточке.
  - deps: UI-036, DSN-017 · size: M · parallel: yes · веха: M10 · ref: docs/design/vision-v2.md
  - done when: трейлер находится для ≥ 80 % фильмов тестового корпуса с ключом TMDB; язык переключается; автопревью укладывается в бюджет производительности QA-006.
- [ ] **DSN-020** Реализация главной v2 во Flutter
  - Что: перенос разделов на одну главную по DSN-017, ряды из DSN-018, превью из DSN-019, ТВ и детские профили.
  - deps: DSN-017, DSN-018, DSN-019 · size: L · parallel: no · веха: M10 · ref: docs/design/vision-v2.md
  - done when: golden-тесты на 4 плотностях; ручной чек-лист на телефоне, планшете, десктопе и Android TV.
- [ ] **DSN-021** Полировка v2: анимации, переходы, пустые состояния, доступность
  - Что: hero-переходы, shared-element анимации, скелетоны, пустые состояния, Reduce Motion, контраст, 60 fps.
  - deps: DSN-020 · size: M · parallel: yes · веха: M10 · ref: docs/design/vision-v2.md
  - done when: профиль 60 fps на среднем Android (QA-006); аудит доступности без блокеров.
- [ ] **DSN-022** Kinolune OS в духе экосистемы Apple: направление и макеты (делать последним)
  - Что: запрос владельца 2026-11-25. Дистрибутив оформляется в духе экосистемы Apple (macOS, tvOS): спокойная типографика, полупрозрачные материалы с размытием, крупные скругления, один стиль от загрузки до рабочего стола. Только свои ассеты: без шрифтов SF, иконок, обоев и названий Apple (§0.3 п.10). Охват: загрузка (GRUB, plymouth), вход (SDDM), рабочий стол KDE Plasma (тема Plasma, оформление окон и размытие KWin, иконки, курсоры, обои, системные звуки), установщик (DIST-006), `alpha-admin` (DIST-014), fastfetch; вид будущей Kinolune-сессии (DIST-029…031), если её будут делать. Делается моделью Fable 5.2 с ultracode: это дорого и долго, поэтому задача идёт **только после 100 % основного плана**, кроме облака (M13) и экспериментов (M11, M12). Раньше не брать: до этого дистрибутив живёт на брендинге DIST-003 и токенах DSN-003.
  - deps: DSN-021, DIST-014 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25, docs/design/vision-v2.md
  - done when: владелец принял ADR с направлением: какие принципы берём у Apple и чего не берём из-за лицензий. Макеты всех экранов из охвата лежат в `design/` в светлой и тёмной теме. Токены ОС продолжают токены v2 (DSN-002), а контраст проходит линт DSN-003.
- [ ] **DSN-023** Kinolune OS в духе Apple: тема в образе
  - Что: реализация макетов DSN-022 в образе (`distro/`, Containerfile): тема GRUB и plymouth со знаком Kinolune, тема SDDM, глобальная тема KDE Plasma (стиль, светлая и тёмная схемы, оформление окон, раскладка панелей по макету, размытие KWin с автоотключением на слабой графике), иконки и курсоры под свободными лицензиями с записью в `LICENSES.md`, обои, палитра TUI-установщика, тема `alpha-admin` из токенов. Пользователь возвращает стандартный Breeze одной настройкой. Делается тем же инструментом (Fable 5.2 и ultracode) сразу после DSN-022.
  - deps: DSN-022, DIST-006 · size: L · parallel: yes · веха: M10 · ref: DSN-022
  - done when: собранный образ в QEMU проходит путь от загрузки до рабочего стола в новой теме, без стандартных экранов Fedora и Breeze. Скриншоты GRUB, plymouth, SDDM, рабочего стола, установщика и alpha-admin лежат в `docs/screenshots/progress/dsn-023/`. `distro/tests/branding.sh` проверяет, что новый пользователь получает тему по умолчанию. `reuse lint` и проверка лицензий ассетов зелёные. На VM без 3D размытие выключено.
- [x] **DSN-024** Задел редизайна в ядре: материал «жидкое стекло» и его токены
  - Что: запрос владельца 2026-12-02 — заложить в ядро то, что нужно редизайну v2, чтобы потом менять только токены. Часть DSN-012 без динамического акцента и Ambient. Токены стекла в `design/tokens` (размытие, насыщенность, тонировка от `color.surface`, прозрачность, блик по краю, тень — по уровням `glass.thin / regular / thick`), выводимые из палитры генератором (palette-v2, требование 1). Виджет `PaGlass` в `pa_design`: `BackdropFilter` + тонировка + блик; автоматический fallback без размытия (непрозрачная поверхность) по профилю производительности и настройке «Уменьшить прозрачность»; на Apple позже — нативный материал за тем же API. Экраны пока не переводятся.
  - deps: UI-003 · size: M · parallel: yes · веха: M9 · ref: запрос владельца 2026-12-02, docs/design/palette-v2.md, DSN-012
  - done when: токены стекла генерируются из палитры и меняются сменой одного файла палитры (тест генератора на двух палитрах); golden-тесты `PaGlass` трёх уровней в режиме стекла и в fallback; fallback включается флагом профиля и настройкой (тест); линт литеральных цветов UI-003 зелёный.
  - Сделано: токены `glass.thin/regular/thick` (tint, opacity, blur, saturation, highlight, sheen, shadow-color, shadow, fallback); цвета стекла в палитрах выводит генератор по `design/tokens/palette.derive.json` (палитра их задавать не может), тест на двух палитрах; во Flutter — сгенерированный `PaGlassScheme` (dark, light, по одному на палитру) и виджет `PaGlass` + `PaGlassSettings` в `pa_design` с fallback без размытия по профилю производительности, «Уменьшить прозрачность» и высокому контрасту; golden-тесты трёх уровней в стекле и fallback (тёмная тема и «Бордо и графит»); экраны не переведены.
- [x] **DSN-025** Задел редизайна в ядре: токены и примитивы движения
  - Что: часть DSN-013 без перевода экранов. Токены движения в `design/tokens` (длительности `instant / fast / normal / slow`, кривые `standard / emphasized / decelerate`, пружины фокуса, задержка окошка-превью 3 с, посерение соседей 0,5 с ease-in — palette-v2) и их генерация в `pa_design`. Примитивы: `PaMotion.of(context)` с учётом Reduce Motion ОС и настройки приложения, `PaAnimatedSwap` (кроссфейд с debounce для арта), `PaSpringScale` (масштаб фокуса или наведения), общий hero-тег «постер → страница». `RollingCount` (TWI-044) переводится на эти токены.
  - deps: UI-003 · size: M · parallel: yes · веха: M9 · ref: запрос владельца 2026-12-02, docs/design/palette-v2.md, DSN-013
  - done when: тест генератора токенов движения; widget-тесты: при Reduce Motion длительности 0 и нет масштаба/параллакса, без него — значения из токенов; смена токена меняет длительность без правки кода (тест на подменённом наборе).
  - Сделано: токены `motion.duration.instant/fast/normal/slow` (100/200/300/500 мс), `motion.curve.standard/emphasized/decelerate/accelerate`, `motion.preview.delay/in/out` (3 с), `motion.dim.transition/saturation/brightness` (0,5 с ease-in, предел 60 % насыщенности и 80 % яркости), `motion.count.roll` (0,75 с) рядом с прежними `focus/press/page/osd/hero/crossfade-*`; генератор собирает все `motion.*` в `PaMotionTokens.standard` (с `copyWith`), тест генератора — `design/scripts/test/tokens.test.mjs`. В `pa_design`: `PaMotion.of(context)` (Reduce Motion ОС или `PaMotionSettings.reduceMotion` приложения: длительности 0, без масштаба и параллакса, задержка превью остаётся), `PaAnimatedSwap`, `PaSpringScale` (пружина фокуса), `PaHero` + `PaHeroTag.poster/backdrop`; widget-тесты `design/flutter/pa_design/test/motion_test.dart` (в том числе на подменённом наборе). `RollingCount` берёт длительность и кривую из `motion.count.roll` и слушает настройку приложения. Экраны не переведены; переключатель «Уменьшить движение» в настройках приложения — отдельно (сейчас действует только флаг ОС).
- [x] **DSN-026** Задел редизайна в ядре: API карточки с наведением и окошком-превью
  - Что: одна карточка `PaCard` в `pa_design` вместо разрозненного поведения: слоты (арт, бейджи, заголовок, подпись, прогресс, «живой» слот для LIVE и зрителей), состояния (обычное, фокус, наведение, нажатие, неактивное). Правило palette-v2: сразу при наведении или фокусе — масштаб ×1,06–1,10 с тенью и перекрытием соседей; через 3 с — окошко-превью в стекле (DSN-024) слева или справа, где больше места; соседние карточки ряда сереют за 0,5 с (предел насыщенности и яркости — токены). Ряд `PaCardRow` координирует посерение. Все параметры — токены (DSN-025). Существующие `PosterCard` / `LandscapeCard` пока не переводятся (это DSN-020).
  - deps: DSN-024, DSN-025 · size: M · parallel: yes · веха: M9 · ref: запрос владельца 2026-12-02, docs/design/palette-v2.md
  - done when: widget-тесты на фейковых часах: масштаб сразу при наведении и фокусе пульта, окошко ровно после задержки из токена и с нужной стороны у края экрана, посерение соседей и возврат при уходе, без указателя на телефоне окошка нет, при Reduce Motion — без масштаба; golden'ы состояний.
  - Сделано: в `pa_design` — `PaCard` (слоты: арт, бейджи, «живой» слот, прогресс, заголовок, подпись; состояния `PaCardState` normal/focused/hovered/pressed/disabled, доступны слотам через `PaCard.stateOf`), `PaCardRow` (рисует поднятую карточку поверх соседей и координирует посерение через `PaCardGroup`; для сеток — `PaCardGroupScope`), `PaCardStyle`/`PaCardTheme` (вариант `.poster()`), `PaDim`. Наведение мышью или фокус пульта/клавиатуры сразу поднимают карточку (пружина `PaSpringScale`, `card.hover.scale` ×1,08, тень `card.focus.shadow`); через `motion.preview.delay` — окошко на стекле `PaGlass` с той стороны, где больше места, прижатое к краям отступом `card.preview.margin`; окошко не берёт фокус (пульт идёт дальше по ряду), указатель может перейти на окошко; соседи сереют за `motion.dim.transition` до `motion.dim.saturation/brightness` и возвращаются. Новые токены `card.hover/press/disabled/progress/preview/inset/badge-gap/text-gap/row.gap`. Touch не поднимает карточку и не открывает окошко; Reduce Motion — без масштаба, окошко и посерение сразу. Тесты `design/flutter/pa_design/test/card_test.dart` (фейковые часы, подменённый набор токенов) и golden'ы normal/hovered/focused/pressed/disabled/overlap/preview. Экраны и `PosterCard`/`LandscapeCard` не переведены (DSN-020).
- [x] **DSN-027** [M9] Логотип v2 в стиле Apple: иконки приложений и контейнера
  - Что: запрос владельца 2026-12-02 — новый знак «как будто делали дизайнеры», в стиле Apple: иконка-сквиркл с непрерывной кривизной, 2–3 слоя (фон, стекло, глиф) для Liquid Glass / Icon Composer, светлый, тёмный и tinted варианты, монохромный символ, отдельная настройка для 16–32 px, аватар контейнера (Docker Hub, GHCR). Палитра v2 «Бордо и графит» (`docs/design/palette-v2.md`). Сначала два финалиста на выбор владельца (`design/brand/v2/`), экспорт любого из них во все платформы одной командой (`design/scripts/brand-build-v2.mjs`); настоящие иконки приложения переключаются отдельным PR после выбора. ASCII-лого для fastfetch — позже, не здесь. Номер DSN-020 занят главной v2, а DSN-024…026 — заделом редизайна в ядре (PR #512), поэтому DSN-027 (ветка и первые коммиты PR #513 ещё с номером DSN-024).
  - deps: — · size: M · parallel: yes · веха: M9 · ref: запрос владельца 2026-12-02, design/brand/README.md, docs/design/palette-v2.md
  - done when: владелец выбрал вариант в PR; `node scripts/brand-build-v2.mjs <вариант>` собирает Apple (слои, светлый/тёмный/tinted), Android (adaptive, themed), Windows ICO, Linux hicolor и symbolic, веб и аватар контейнера; `reuse lint` зелёный.
  - Сделано: владелец выбрал вариант A «Стеклянный полумесяц» (glass-crescent) 2026-12-02 в PR #513; иконки переключены: `design/brand/export/` собирается из v2 (`npm run brand:v2:export -- glass-crescent`), копии в Flutter-приложении (Android adaptive + themed, TV-баннер, macOS AppIcon, Windows ICO, знак в `KinoluneLogo`), tvOS TVApp (layered App Icon + Top Shelf), AppImage/deb/rpm (hicolor PNG, scalable, symbolic) обновляет `npm run brand:apply`, CI сверяет `brand:apply:check`; аватар контейнера и метка `io.artifacthub.package.logo-url`. Вариант B — запасной знак для промо. Знак v1 — в `design/brand/v1/` (из него пока только иконки ОС; ОС и fastfetch — отдельным проходом). Скриншоты — `docs/screenshots/progress/dsn-027/`.

### 3.19. PKG — упаковка и каналы публикации

- [ ] **PKG-001** Раскладка артефактов, подписи и `releases.json`
  - Что: имена артефактов, SHA256SUMS, подписи minisign или cosign, SBOM; манифест `releases.json` (версии компонентов, каналы, минимальная версия протокола) на GitHub Pages.
  - deps: REPO-010 · size: S · parallel: no · веха: M1 · ref: 04 §4.6–4.7
  - done when: клиент и сервер проверяют совместимость по `releases.json`.
- [ ] **PKG-002** Linux: AppImage, deb, rpm
  - Что: AppImage с zsync (`gh-releases-zsync`), deb и rpm через nfpm; libmpv и FFmpeg в бандле как LGPL-библиотеки. Запрос владельца 2026-11-19: `kinolune-<v>-linux-amd64.deb` и `kinolune-<v>-linux-x86_64.rpm` — в каждом GitHub Release рядом с AppImage (строки в таблице «Скачать»: «Ubuntu, Debian, Mint — .deb», «Fedora, openSUSE — .rpm»); пакет кладёт `.desktop`, иконку и файл `package-type`, чтобы встроенное обновление (PKG-022) не качало само, а подсказывало `apt`/`dnf`; ставится двойным щелчком (Центр приложений, GNOME Software) и `sudo apt install ./….deb` / `sudo dnf install ./….rpm`.
  - deps: PKG-001, UI-001 · size: M · parallel: yes · веха: M1 · ref: 02 §6.1, 04 §4.7
  - done when: пакеты ставятся и запускаются на Ubuntu 24.04, Debian 13, Fedora 45 и Arch (CI-контейнеры); `.deb` и `.rpm` выкладываются в релиз `release-app.yml`; встроенное обновление в установленном из пакета приложении показывает команду обновления, а не скачивание.
  - сделано (PKG-023, 2026-11-19): `.deb` и `.rpm` через nfpm (`packaging/linux/build-packages.sh`, `nfpm.yaml`) — `/opt/kinolune`, `/usr/bin/kinolune`, `.desktop`, иконка, `package-type`, зависимости по библиотекам бандла; собираются в `release-app.yml` и выкладываются в релиз, ставятся и запускаются (20 с под Xvfb) в контейнерах Ubuntu 24.04, Debian 13 и Fedora (`linux-packages`). Осталось: AppImage с zsync (`gh-releases-zsync`) и проверка в контейнере Arch.
- [ ] **PKG-003** Flathub
  - Что: манифест (`--share=network`, порталы для файлов, модули libmpv и FFmpeg), верификация издателя, PR в flathub.
  - deps: PKG-002 · size: M · parallel: yes · веха: M10 · ref: 02 §6.1, 04 §4.7
  - done when: приложение опубликовано на Flathub.
- [ ] **PKG-004** AUR
  - Что: пакеты `project-alpha-bin` и `-git` (имя — по DEC-004), автообновление PKGBUILD из релизного job.
  - deps: PKG-002 · size: S · parallel: yes · веха: M10 · ref: 02 §6.1
  - done when: `makepkg -si` проходит в CI-контейнере Arch.
- [ ] **PKG-005** Windows: установщик, автообновление, подпись
  - Что: MSIX и EXE (Inno Setup или WiX); Velopack для автообновления (ADR: один механизм для всех десктопов); подпись через SignPath Foundation (заявка владельца, условия проверить) или Certum Open Source.
  - deps: PKG-001, DEC-007 · size: M · parallel: yes · веха: M1 · ref: 02 §6.1, S §8
  - done when: подписанный установщик не вызывает предупреждение SmartScreen «неизвестный издатель»; обновление с beta на stable работает.
- [ ] **PKG-006** winget
  - Что: манифест в `winget-pkgs`, автоматизация через `wingetcreate` в релизном job.
  - deps: PKG-005 · size: S · parallel: yes · веха: M10 · ref: 02 §6.1
  - done when: `winget install` ставит текущую версию.
- [ ] **PKG-007** [store] Microsoft Store
  - Что: регистрация физлица (бесплатно), MSIX store-флейвора (подпись Store), листинг, политика конфиденциальности.
  - deps: PKG-005, LEGAL-007 · size: M · parallel: yes · веха: M10 · ref: 02 §6.1, S §6
  - done when: приложение опубликовано, донат-ссылок нет.
- [ ] **PKG-008** macOS: DMG, нотаризация, обновления, Homebrew
  - Что: Developer ID, hardened runtime, notarytool (API key), DMG; Velopack или Sparkle 2 по ADR; Homebrew cask (неподписанные casks удаляются с 01.09.2026).
  - deps: PKG-001, PKG-012, DEC-007 · size: M · parallel: yes · веха: M5 · ref: 02 §6.1, 04 §4.7
  - done when: Gatekeeper пропускает DMG без обходов; `brew install --cask` работает.
- [ ] **PKG-009** Android: APK в GitHub Releases
  - Что: подпись upload keystore из секретов, ABI split, совместимость с Obtainium.
  - deps: PKG-001, PLAY-AND-002 · size: S · parallel: yes · веха: M1 · ref: 02 §6.2 (этап 0)
  - done when: APK ставится поверх предыдущей версии; подпись проверена `apksigner`.
- [ ] **PKG-010** F-Droid
  - Что: метаданные в структуре fastlane, воспроизводимая сборка из исходников (включая FFmpeg и Rust), без проприетарных зависимостей (флейвор без Cast SDK), anti-features (Twitch — NonFreeNet).
  - deps: PKG-009 · size: L · parallel: yes · веха: M10 · ref: 02 §6.1, S §8
  - done when: MR в fdroiddata принят, сборка на серверах F-Droid проходит.
- [ ] **PKG-011** (owner) [store] Google Play
  - Что: аккаунт за $25, Play App Signing, internal → closed testing (≥ 12 тестеров, 14 дней) → production; отдельное ревью для Android TV; store-флейвор (без загрузок Twitch и донат-ссылок).
  - deps: PKG-009, DEC-007, LEGAL-001, TV-004, QA-011 · size: L · parallel: yes · веха: M10 · ref: 02 §6.1–6.2, S §4
  - done when: приложение для телефонов и TV опубликовано в production.
- [ ] **PKG-012** (owner) Apple Developer Program и конвейер TestFlight
  - Что: аккаунт за $99/год (когда готовы ≥ 2 Apple-таргета), App Store Connect API key в секретах, xcodebuild archive или fastlane, TestFlight для iOS, iPadOS, macOS и tvOS; сразу подать заявки на entitlement multicast networking и CarPlay audio.
  - deps: DEC-007 · size: M · parallel: yes · веха: M5 · ref: 02 §6.2 (этап 2), §4, §5.3
  - done when: сборки всех четырёх таргетов в TestFlight; заявки на entitlement отправлены.
- [ ] **PKG-013** Пакет для ревью App Store
  - Что: privacy nutrition label («данные не собираются»), export compliance, описание раздела Twitch без загрузок, демо-режим для ревьюера (встроенные короткие CC BY-ролики, источник не нужен).
  - deps: PKG-012, LEGAL-007, PLAY-APL-012, TV-011 · size: M · parallel: yes · веха: M10 · ref: 06 §2.7, S §4
  - done when: iOS, macOS и tvOS прошли ревью.
- [ ] **PKG-014** Матрица флейворов store и full по каналам
  - Что: таблица канал → флейвор (store: App Store, Google Play, Microsoft Store; full: GitHub, F-Droid, Flathub, AUR, winget, ISO, Docker); CI-матрица сборок; проверки CORE-013 на всех store-артефактах.
  - deps: CORE-013, PKG-001 · size: S · parallel: yes · веха: M1 · ref: S §6
  - done when: каждый релизный артефакт помечен флейвором; проверка store-сборок обязательна в релизе.
- [ ] **PKG-015** [store] Чаевые через IAP или удаление экрана донатов
  - Что: по DEC-003 — расходуемые покупки на $1, $5 и $10 (StoreKit 2, Play Billing), ничего не открывающие; иначе в store-флейворе экрана донатов нет.
  - deps: DEC-003, PKG-011, PKG-012 · size: M · parallel: yes · веха: M10 · ref: S §4
  - done when: покупки проходят в sandbox; F-Droid-сборка не содержит Play Billing.
- [ ] **PKG-016** Пакет соответствия LGPL
  - Что: исходники и патчи FFmpeg, mpv, libsmb2, libnfs и libass плюс скрипты сборки прикладываются к каждому релизу (или лежат в `project_alpha-thirdparty`); инструкции по перелинковке; `THIRD_PARTY_NOTICES` в бандлах.
  - deps: PLAY-001, PKG-001 · size: M · parallel: yes · веха: M1 · ref: 02 §3.1
  - done when: по инструкции из релиза можно пересобрать и подменить libavcodec в десктоп-сборке.
- [ ] **PKG-017** Автообновление десктопа: каналы и UX
  - Что: каналы stable и beta, проверка подписи обновления, UI «Доступно обновление» с changelog; для Store, Flathub и AUR обновление отдаётся каналу.
  - deps: PKG-002, PKG-005, PKG-008 · size: M · parallel: yes · веха: M5 · ref: 04 §4.7
  - done when: обновление с подделанной подписью отклоняется (тест).
- [x] **PKG-018** Обновление из приложения (full-флейвор)
  - Что: раз в сутки и по кнопке «Проверить обновления» приложение читает GitHub Releases (`releases.json`/API), показывает «Доступна версия X» с changelog, скачивает артефакт своей платформы, проверяет SHA256SUMS (и подпись minisign, когда владелец заведёт ключ) и ставит: Android — через PackageInstaller (REQUEST_INSTALL_PACKAGES только в full), Linux AppImage — атомарная замена файла и перезапуск, tar.gz — инструкция; Windows и macOS — через PKG-005/PKG-008; store-сборки ведут в магазин.
  - deps: CORE-013 · size: M · parallel: yes · веха: M1 · ref: запрос владельца 2026-11-15, PKG-017
  - done when: тест: подменённый или повреждённый артефакт отклоняется; на эмуляторе Android и в Linux AppImage обновление с alpha.N на alpha.N+1 проходит.
- [x] **PKG-019** macOS: неподписанная сборка приложения в GitHub Releases
  - Что: раннер `clients/flutter/app/macos` (`app.kinolune`, иконка, entitlements), наш LGPL libmpv и FFmpeg фреймворками вместо готовых библиотек media_kit, libsmb2, Rust-ядро под arm64 и x86_64; universal `Kinolune.app` с ad-hoc подписью в `kinolune-<версия>-macos.zip` по тегу `app-v*` и артефактом ручного запуска; инструкция обхода Gatekeeper. Нотаризация и Developer ID — PKG-008.
  - deps: PLAY-013, LIB-019 · size: M · parallel: yes · веха: M1 · ref: запрос владельца 2026-11-15, ADR-0174
  - done when: CI собирает zip, приложение в нём запускается на раннере `macos-15` и не падает 30 с (скриншот), гейты LGPL проходят.
- [x] **PKG-020** Windows: портативная сборка приложения в GitHub Releases
  - Что: раннер `clients/flutter/app/windows` (`Kinolune.exe`, иконка, версия, один экземпляр), Rust-ядро под `x86_64-pc-windows-msvc`, наш LGPL libmpv и FFmpeg плюс ANGLE через локальный пакет `media_kit_libs_windows_video`, libsmb2, VC++ runtime рядом с exe; `kinolune-<версия>-windows-x64.zip` по тегу `app-v*` и артефактом ручного запуска; инструкция SmartScreen. Установщик и подпись — PKG-005.
  - deps: PLAY-013, LIB-019 · size: M · parallel: yes · веха: M1 · ref: запрос владельца 2026-11-15, ADR-0174
  - done when: CI собирает zip, приложение в нём запускается на раннере `windows-2025` и не падает 30 с (скриншот), гейты LGPL проходят.
- [x] **PKG-021** macOS: падение при старте видео (CoreAudio, alpha.11) и проверка воспроизведения в CI
  - Что: alpha.11 на macOS падала (SIGSEGV по адресу 0) при открытии видео: media_kit наблюдает `audio-device-list`, mpv перечисляет устройства CoreAudio, а `ca_get_str()` вызывала `cfstr_get_cstr()`, не собранную без cocoa и связанную как `dynamic_lookup` (исправлено патчем `tools/mpv/patches/mpv/0003` и проверкой фреймворков в #200). Здесь — регрессионный тест: `tools/mpv/tests/audio_devices` (C-программа на фреймворках из собранного приложения: наблюдает и читает список устройств, играет сгенерированный AVI через CoreAudio и null) и smoke-тест релиза с воспроизведением файла в приложении (`KINOLUNE_SMOKE_PLAY`). Он же нашёл второе падение: GPU-вывод media_kit_video на macOS force-unwrap'ит пиксельный формат CGL и падает (SIGTRAP), если нет ускоренного OpenGL (виртуальные машины); pa_player теперь заранее спрашивает CGL и в этом случае включает CPU-вывод.
  - deps: PKG-019 · size: S · parallel: yes · веха: M1 · ref: ошибка владельца в alpha.11 (MacBook Air M1, macOS 27)
  - done when: на раннере `macos-26` тест падает на фреймворках alpha.11 и проходит на текущих; приложение играет файл 20 с без падения (скриншот).

- [x] **PKG-022** Установщик Windows и автообновление на Windows, macOS и Linux
  - Что: запрос владельца 2026-11-17 — на всех десктопах приложение ставится один раз и дальше само обновляется до новых релизов, без ручных шагов. Windows: установщик `kinolune-<версия>-windows-x64-setup.exe` (Inno Setup, установка в профиль пользователя без прав администратора, ярлыки в «Пуске» и на рабочем столе, удаление через «Приложения», LGPL-лицензии рядом), портативный zip остаётся. Обновление в приложении (продолжение PKG-018, сейчас только Android и Linux AppImage): раз в сутки и по кнопке проверяется GitHub Releases, артефакт своей платформы скачивается, проверяется по SHA256SUMS и подписи minisign, затем: Windows — тихий запуск нового установщика поверх (`/VERYSILENT /SUPPRESSMSGBOXES`) с перезапуском приложения; macOS — DMG своей архитектуры (PKG-019) монтируется, `Kinolune.app` заменяется атомарно (через временную копию рядом), снимается карантин только с проверенной копии, перезапуск; Linux — AppImage уже есть (PKG-018). Без подписи кода (её даёт PKG-005/PKG-008), поэтому проверка minisign обязательна. Настройка «Обновлять автоматически / только сообщать». Правила — по образцу владельца (репозиторий Universal-Video-Downloader, `src/main/services/updater*.ts`): первая проверка через 5 с после запуска, затем раз в 6 ч по настенным часам (повтор через 30 мин после неудачной, через 60 с после выхода из сна); фоновая проверка «тихая» — ошибка только в лог, без красной полосы; проверка не перебивает идущую загрузку и «перезапустить для установки»; на Mac с Intel-сборкой под Rosetta предлагается arm64; копия из пакета ОС (будущие .deb/.rpm/Flatpak) не обновляет себя, только сообщает со ссылкой на файл своей платформы; полоса «Доступна версия X» с кнопками «Скачать»/«Перезапустить» и changelog; каждое изменение статуса — в лог. На macOS, где замену `.app` сделать нельзя (нет прав на папку), — как в образце: открыть скачанный DMG своей архитектуры.
  - deps: PKG-018, PKG-019, PKG-020 · size: M · parallel: yes · веха: M1 · ref: запрос владельца 2026-11-17, PKG-005, PKG-008
  - done when: CI собирает установщик Windows и проверяет тихую установку и удаление на раннере `windows-2025`; тесты: подменённый или повреждённый артефакт отклоняется на каждой платформе; на раннерах Windows и macOS обновление с alpha.N на alpha.N+1 проходит без участия пользователя и приложение перезапускается новой версией.
- [x] **PKG-023** Репозитории APT и DNF: установка из терминала и обновление через `apt upgrade` / `dnf upgrade`
  - Что: запрос владельца 2026-11-19. Статические подписанные репозитории без своего сервера (GitHub Pages или R2, как ISO в DIST-024): APT (`dists/stable`, `Release`/`InRelease` с подписью, пакеты из PKG-002) и DNF (`repodata` через `createrepo_c`, подписанные rpm, `.repo`-файл); каналы `stable` и `beta` (SUB-008). Установка одной командой из README и сайта: ключ в `/etc/apt/keyrings/kinolune.gpg` + `sources.list.d/kinolune.sources` (deb822) и `/etc/yum.repos.d/kinolune.repo`; `.deb`/`.rpm` из релиза сами добавляют репозиторий при первой установке (как Chrome/VS Code), чтобы дальше обновления приходили через `apt upgrade` / `dnf upgrade`. Публикация репозитория — шаг `release-app.yml` после релиза. Дистрибутив Kinolune OS (DIST) берёт приложение из этого же DNF-репозитория в `Containerfile`. Ключ подписи репозитория создаёт владелец и кладёт в GitHub Secrets (`PA_PKG_REPO_GPG_KEY`), агенты ключей не создают.
  - deps: PKG-022 · size: M · parallel: yes · веха: M8 · ref: запрос владельца 2026-11-19, DIST-024 (часть PKG-002 про .deb/.rpm сделана здесь же; AppImage zsync и Arch остаются в PKG-002)
  - done when: в чистых контейнерах Ubuntu 24.04, Debian 13 и Fedora 45 установка по инструкции из README работает, после публикации следующей версии `apt update && apt upgrade` / `dnf upgrade` обновляют Kinolune; подпись репозитория проверяется (неподписанный или подменённый `InRelease`/`repomd.xml` отклоняется); Containerfile дистрибутива ставит Kinolune из DNF-репозитория.
  - сделано: `packaging/linux/build-repo.sh` + `linux-repo.yml` (GitHub Pages `https://denishumen.github.io/kinolune/`: `/apt`, `/rpm`, `/kinolune.asc`; каналы `stable`/`beta`, по 3 версии), подпись ключом `PA_PKG_REPO_GPG_KEY`, пакеты сами добавляют репозиторий при первой установке, README «Установка на Linux», тест `packaging/linux/test/repo-test.sh` (ADR-0109, раздел «Linux: .deb, .rpm и репозитории APT/DNF»). Containerfile: NAS-образу (headless) приложение не нужно — установка Kinolune из этого DNF-репозитория переходит в DIST-029 (Kinolune-сессия), где оно появится в образе.
- [x] **PKG-024** Тихие обновления
  - Что: запрос владельца 2026-11-19. Без вопроса «Обновить?»: новая версия качается в фоне и ставится при следующем запуске или простое (ничего не играет); короткая заметка «Что нового» после обновления; на ТВ и во время просмотра — никогда не прерывать. Поверх PKG-022 и Android-обновлений (ADR-0088).
  - deps: PKG-022 · size: S · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19
  - done when: e2e-тест обновления на Windows/macOS/Linux без нажатий пользователя; обновление не стартует во время воспроизведения.
- [x] **PKG-025** Предрелизная проверка сборки на сервере сборки
  - Что: решение владельца 2026-11-20 после сбоя alpha.17 (скрипт без права на запуск нашёлся только через час сборки на GitHub). Одна команда `tools/release/precheck.sh` на сервере сборки перед каждым тегом: те же шаги и скрипты `packaging/`, что в `release-app.yml`, — Linux (полная сборка, AppImage, .deb, .rpm, подпись временным одноразовым ключом), Android (APK arm64 и armeabi-v7a, проверка лицензий нативных библиотек), общие проверки (права на запуск у скриптов, которые вызывает CI; ожидаемые файлы; заметки из тега). Кэши Rust/Flutter/Gradle и собранные libmpv/libsmb2 между запусками сохраняются — цель 10–20 мин без изменений нативных библиотек. Прогресс по этапам и итог «можно выпускать» или что сломалось. Windows и macOS — параллельно `release-app.yml` в режиме `dry_run` на GitHub; тег — только когда прошли обе проверки. Адрес сервера и личные пути в репозиторий не попадают.
  - deps: — · size: M · parallel: yes · веха: M10 · ref: PKG-023, сбой релиза alpha.17
  - done when: на сервере сборки precheck повторяет сбой alpha.17 (скрипт без права на запуск) и падает за минуты; на чистом main проходит; время повторного запуска в PR; порядок выпуска в docs/dev обновлён («precheck → dry_run → тег»); проверка прав на запуск — ещё и в CI hygiene. Сделано: `tools/release/precheck.sh` (этапы general/native/assets/linux/android/assemble в контейнере `precheck.Dockerfile`, кэши в `~/.cache/kinolune-precheck`, `--github` запускает dry run Windows и macOS), `tools/release/check_ci_exec.py` и задание `exec-bits` в Hygiene, порядок выпуска — `docs/dev/release.md`. На сервере: сбой alpha.17 (import-key.sh без права на запуск) пойман за 0 с статической проверкой и тем же «Permission denied» в этапе assemble; первый запуск 17 мин, повторный без изменений 1 мин, с изменением кода ядра и Dart 3 мин.
- [ ] **PKG-026** Сборка для Linux на ARM (aarch64)
  - Что: запрос владельца 2026-11-25. Сейчас Linux-сборки только x86_64 (AppImage, .deb, .rpm), macOS уже есть для arm64 и x86_64. Добавить linux-arm64: Rust-ядро под `aarch64-unknown-linux-gnu`, наши LGPL FFmpeg/libmpv и libsmb2 под aarch64 (проверить, что рецепты `tools/ffmpeg` и `libmpv.yml` уже собирают этот таргет, иначе добавить с той же проверкой LGPL/GPL-канарейкой), Flutter `linux-arm64`; задание в `release-app.yml` на ARM-раннере GitHub (`ubuntu-24.04-arm`, бесплатен для публичных репозиториев) без эмуляции; `kinolune-<версия>-aarch64.AppImage`, `.deb` (`arm64`) и `.rpm` (`aarch64`) в релизе и в SHA256SUMS с подписью; APT/DNF-репозитории отдают обе архитектуры; автообновление (PKG-018/022) выбирает файл своей архитектуры; предпроверка `tools/release/precheck.sh` и тест обновления alpha.N → alpha.N+1 на arm64. Kinolune OS под arm64 — отдельной задачей DIST, не здесь.
  - deps: PKG-022, PKG-025 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-25
  - done when: релиз содержит arm64 AppImage, .deb и .rpm; на ARM-раннере (или Raspberry Pi 5 / ARM-ноутбуке) приложение ставится через `apt`/`dnf`, запускается под Wayland, играет локальный файл и SMB; обновление с прошлой альфы на arm64 проходит; лицензионная проверка без GPL.
  - Сделано частично 2026-11-26 (#440): linux-arm64 в `release-app.yml` на `ubuntu-24.04-arm` — libmpv и libsmb2 с GPL-канарейкой, AppImage, `.deb` и `.rpm`, APT/DNF для обеих архитектур, тест обновления alpha.N → alpha.N+1 и Wayland-смоук на arm64 в dry run зелёные. Осталось для галочки: первая альфа с arm64-файлами в релизе, ручной прогон UPD-40 на ARM-железе (apt/dnf, Wayland, локальный файл и SMB), обновление следующей альфы на arm64.

### 3.20. QA — качество, тестовые данные, безопасность

- [x] **QA-001** Тест-стратегия
  - Что: `docs/dev/testing.md`: уровни тестов, что обязательно в PR, golden-тесты, device lab, ручные чек-листы; ответственные за платформы.
  - deps: REPO-001 · size: S · parallel: yes · веха: M0 · ref: 04 §4, 01 §4.10 п.5
  - done when: документ принят; ссылка в CONTRIBUTING.
- [x] **QA-002** Тестовые медиа-сэмплы
  - Что: `tools/qa/media/` в LFS, только свободные лицензии: Blender Open Movies; синтетические сэмплы ffmpeg (все контейнеры и кодеки, HDR10, HDR10+, HLG, DV-метаданные, многоканальное аудио); субтитры ASS, PGS, VobSub; gapless-альбом; манифест с лицензиями.
  - deps: REPO-001 · size: M · parallel: yes · веха: M0 · ref: 01 §5.2, 02 §2
  - done when: манифест описывает каждый файл и его лицензию; общий размер набора меньше 2 ГБ.
- [ ] **QA-003** Матрица воспроизведения (smoke)
  - Что: автоматический прогон «файлы × платформы × движки»: открыть, играть 10 с, seek, сменить дорожку, без ошибок; отчёт-таблица.
  - deps: QA-002, PLAY-AND-002, PLAY-DSK-002 · size: M · parallel: yes · веха: M1 · ref: 02 §2.2
  - done when: матрица зелёная на Linux, Windows и эмуляторе Android; позже — на Apple (M5).
- [ ] **QA-004** E2E-тесты Flutter
  - Что: integration_test: онбординг → WebDAV из docker-compose → скан → Detail → воспроизведение (mock-движок) → прогресс в «Продолжить».
  - deps: UI-005, CI-012 · size: M · parallel: yes · веха: M1 · ref: —
  - done when: e2e выполняется в CI на Linux-десктопе и эмуляторе Android.
- [x] **QA-005** Фаззинг
  - Что: cargo-fuzz для парсера имён, NFO, M3U и LRC, HLS-плейлистов, ответов SMB и WebDAV, сообщений синхронизации; ночной прогон.
  - deps: META-005, NET-004, SYNC-002 · size: M · parallel: yes · веха: M3 · ref: 04 §5.3
  - done when: ночной фаззинг 30 мин на цель без паник; найденные кейсы попадают в регрессионные тесты.
  - Сделано 2026-12-02: `core/fuzz` (свой workspace, nightly) — 7 целей: `recognition_path`, `m3u_playlist`, `hls_playlist`, `sync_frame`, `webdav_propfind`, `skip_markers`, `lyrics_text`; семена из тестов (`core/fuzz/seeds.py`), `core/fuzz/run.sh`, `.github/workflows/fuzz.yml` (PR — 60 с на цель, ночью — 30 мин на цель, корпус в кэше Actions), `docs/qa/fuzzing.md`. Найдено и исправлено с регрессионными тестами: переполнение тиков Jellyfin (`pa-skip`), переполнение времени и номера сегмента HLS (`pa-twitch`). На сервере сборки каждая цель прошла 30 мин без паник. NFO (парсера ещё нет), субтитры (разбирает плеер), LRC (Dart) и SMB (libsmb2, C) — вне cargo-fuzz, причины в `docs/qa/fuzzing.md`. Не проверено: первый ночной прогон в CI.
- [x] **QA-006** Бюджеты производительности UI
  - Что: сетка на 10 000 элементов — 60 fps на среднем телефоне и Android TV-стике; холодный старт меньше 2 с на десктопе; профили и пороги в CI (там, где измеримо).
  - deps: UI-008 · size: M · parallel: yes · веха: M1 · ref: 02 §1.1, 01 §4.6 (fallback)
  - done when: отчёт по замерам; регрессия выше 20 % помечает PR.
- [x] **QA-007** Тесты на плохой сети
  - Что: netem-профили (задержка, потери, ограничение полосы); плеер не встаёт в буферизацию при запасе полосы 2× к битрейту; регрессионный тест жалобы на Infuse.
  - deps: NET-003, PLAY-010 · size: M · parallel: yes · веха: M1 · ref: 01 §3 п.4
  - done when: тесты в CI; индикатор «сеть против битрейта» верен.
- [ ] **QA-008** Релизный чек-лист
  - Что: `docs/dev/release-checklist.md`: миграции и откат, совместимость sync и API ±1, проверки store-флейвора, ручные проверки HDR, DV, passthrough и AFR, лицензии, changelog.
  - deps: CI-011 · size: S · parallel: yes · веха: M1 · ref: 04 §4.2, 05 §6.2
  - done when: чек-лист пройден на первом beta-релизе.
- [x] **QA-009** Аудит доступности и локализации
  - Что: проход каждого экрана с TalkBack, VoiceOver, Narrator и Orca и клавиатурой; масштаб текста 200 %; псевдолокализация и длинные русские строки; проверка плюрализации.
  - deps: UI-020, UI-021 · size: M · parallel: yes · веха: M1 · ref: 01 §1.5, §4.4
  - done when: блокеров нет; найденные проблемы оформлены задачами. Сделано (`docs/qa/qa-009-a11y-l10n-audit.md`): блокеров нет. Шрифт 200 % (Android TV — 130 %) на ключевых экранах ru и en без переполнений — ряды карточек, шапка главной, заголовки с кнопками, онбординг, очередь и мини-плеер растут или переносятся (`test/text_scale_test.dart`); экранный чтец — обложки и надписи на них декоративные, QR-код подписан, имена кнопок не повторяются (тест «no doubled names»), дерево AT-SPI (как у Orca) проверено на релизной сборке Linux под Wayland; клавиатура — Tab по диалогам и подстраницам, «О приложении» больше не ставит фокус за край экрана; локализация — ru/uk полные, захардкоженных строк нет, исправлены «1 tracks», «1 ratings» и затенённая форма `=1`, новые проверки в `l10n_test.dart`. Не исправлено, задачами: QA-020 (проход с чтецами на устройствах), UI-059 (дерево AT-SPI движка Flutter на Linux), UI-060 (фокус в ленивых списках), UI-061 (200 % на остальных экранах).
- [x] **QA-010** Модель угроз и ревью безопасности
  - Что: учётные данные источников, сервер в LAN, pairing, iroh, токены Twitch, удалённый конфиг; ревью по чек-листу; сроки ответа по SECURITY.md.
  - deps: SRV-003, SYNC-005, CORE-007 · size: M · parallel: yes · веха: M4 · ref: 04 §5
  - done when: `docs/dev/threat-model.md` готов; найденные риски оформлены задачами. Сделано (`docs/dev/threat-model.md`): STRIDE по компонентам — приложение и источники, локальный прокси, синхронизация через папку и по LAN, семья устройств, свой сервер (сеть, первый запуск, PASETO, ссылки на поток, каталог данных, кластер), Twitch, удалённый конфиг, обновления и подписи приложения, сервера и ОС, `alpha-admin`/`alpha-updated`, CI и свой runner, требования к будущему бэкенду Kinolune+; активы, атакующие, границы доверия, чек-лист ревью для PR, принятые риски; iroh в коде нет (синхронизация — свой TLS 1.3 с channel binding). Находки — BUG-040 (P0, поддельные операции в общей папке уводят пароль источника), BUG-041, BUG-044, BUG-045, BUG-047, BUG-048 (P1), BUG-042, BUG-043, BUG-046 (P2); лимиты и DoS сервера — в SRV-017. `SECURITY.md` дополнен: будущий бэкенд и зеркала войдут в область.
- [ ] **QA-011** (owner) Лаборатория устройств и бета-программа
  - Что: список реальных устройств (Shield, Chromecast GTV, Fire TV, Apple TV 4K, HDR-телевизор, ресивер с Atmos, USB-DAC, Intel N100) и ответственных; бета-каналы (TestFlight, закрытое тестирование Play с ≥ 12 тестерами, beta для десктопа); сбор отзывов через Discussions.
  - deps: REPO-001 · size: M · parallel: yes · веха: M1 · ref: 02 §6.1, 01 §3 п.10
  - done when: `docs/dev/device-matrix.md` с владельцами устройств; набрано ≥ 12 бета-тестеров.
- [ ] **QA-012** Отчёты об ошибках от пользователей по кнопке (после редизайна)
  - Что: по образцу Universal-Video-Downloader (`src/shared/report.ts`): при любой ошибке (скан, распознавание, воспроизведение, источник, падение) приложение предлагает «Отправить отчёт разработчику» — что именно уйдёт, видно до отправки; отправляется только по нажатию; пути, пароли, токены, IP и адреса вырезает pa-log (CORE-008); версии, платформа, код ошибки, хвост лога; ограничение частоты; доставка — через FormSubmit со случайным алиасом адреса (почта владельца не попадает в публичный код), без своих серверов; в store-сборках — по правилам магазинов.
  - deps: CORE-008, CORE-016, DSN-021 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-17
  - done when: тест: в отчёте нет путей/токенов/адресов, без нажатия ничего не уходит; письмо приходит на почту владельца.
- [ ] **QA-013** (owner) Дежурный агент по почте: исправление ошибок из отчётов
  - Что: запланированная задача раз в 6 часов читает почту владельца (Gmail) на новые отчёты Kinolune, группирует одинаковые, воспроизводит, исправляет, проверяет и выпускает обновление (обновление из приложения — PKG-018); отвечает владельцу сводкой; данные отчётов не попадают в репозиторий.
  - deps: QA-012 · size: S · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-17
  - done when: тестовый отчёт, отправленный из приложения, за ≤ 6 часов превращается в PR с исправлением и релиз.

- [x] **QA-014** Каталог проверок: все кнопки, меню и функции на всех платформах
  - Что: решение владельца 2026-11-17 — третий прогресс-бар «Проверки» рядом с «Система» и «Эксперименты» (`roadmap.py progress`). Файл `docs/qa/test-catalog.md`: по разделам приложения (главная, медиатека, карточки, плеер, музыка, книги, Twitch, Личное, файлы, настройки, синхронизация, обновления, ТВ-навигация…) таблицы `| ID | Проверка | Android | Android TV | iOS | iPadOS | tvOS | macOS | Windows | Linux |` — каждая строка — одна кнопка, пункт меню или функция с ожидаемым результатом; ячейка: ✅ проверено на устройстве (дата), 🤖 только автотесты, ⬜ не проверено, ❌ упало (ссылка на issue), — не применимо. Каталог собирается по коду экранов (каждая кнопка и пункт меню), автотесты отмечаются 🤖 по существующим widget/integration тестам; ручные проверки владелец ставит на реальных устройствах (после 80 %, напоминание). Новая функция без строки в каталоге — замечание в ревью PR.
  - deps: — · size: M · parallel: yes · веха: M3 · ref: запрос владельца 2026-11-17
  - done when: каталог покрывает все экраны приложения на всех платформах (проверка скриптом: каждый `Key`/пункт меню из `lib/` есть в каталоге или в списке исключений); `roadmap.py progress --platforms` показывает три бара и разбивку по платформам. Сделано: `docs/qa/test-catalog.md` — 23 раздела, 898 строк по коду `clients/flutter/app/lib`, `packages/pa_player/lib` и tvOS-приложения; 🤖 по widget-тестам и XCTest с учётом форм-фактора теста, ✅ не выставлено; `tools/qa/check_catalog.py` (+ unit-тесты, список исключений `tools/qa/catalog_allowlist.txt`) в workflow Roadmap для изменений в `lib/` и `docs/qa/`.
- [x] **QA-015** Исправления по каталогу проверок
  - Что: семь мест, найденных при сборке каталога QA-014 (PR #246): текст обновлений для каждого магазина (Google Play, App Store, Microsoft Store) вместо «Flatpak, Snap»; при выключенном «Непрерывном просмотре» карточка «Далее» остаётся, пропадает только автозапуск; нажатие на уведомление «в эфире» открывает канал Twitch; удаление умного плейлиста, правила записи Twitch и «Убрать из списка» у загрузки или записи — сразу с «Отменить» в сообщении, как в файлах (UI-035); долгое нажатие OK/Select на пульте открывает контекстное меню (TV-002); «Отметить непросмотренным» в меню элемента работает через ядро (`progress::mark_unwatched`), неготовый пункт «Удалить» скрыт вместо «скоро»; на ТВ у ряда «Мои видео» есть плитка «Все».
  - deps: QA-014 · size: M · parallel: yes · веха: M3 · ref: запрос владельца 2026-11-18, PR #246 «Найдено в коде»
  - done when: widget-тест на каждое исправление в обоих флейворах; тест ядра на «непросмотрено»; строки `docs/qa/test-catalog.md` обновлены, `tools/qa/check_catalog.py` зелёный; скриншоты видимых изменений в `docs/screenshots/progress/qa-015/`. Сделано: ядро `Catalog::mark_unwatched` (все ключи элемента, sync) и FRB `mark_unwatched`; `NotificationTaps` для нажатий на уведомления; `showUndoSnack` для удаления с «Отменить»; долгое OK в `KFocusable`; тесты — `test/catalog_fixes_test.dart`, `playback_session_test.dart`, `library_grid_test.dart`, `twitch_downloads_test.dart`, `pa-catalog/tests/catalog.rs`; заодно текст сообщений (snack bar) теперь шрифтом приложения.
- [x] **QA-016** Живые e2e-тесты: настоящее приложение, сеть и SMB
  - Что: настоящее приложение (ядро, libmpv, сеть) с чистого профиля на Linux под Xvfb прокликивается против долгоживущего SMB-стенда на сервере сборки с настоящими файлами — без эмуляции. Стенд `tools/qa/e2e/stand.sh up|down|status` (контейнер `pa-test-e2e-smb`, том `pa-test-e2e-media`, шары только для чтения и для записи, одноразовый пользователь вне репозитория; mDNS, NetBIOS, WS-Discovery): открытые фильмы Blender (CC-BY, по sha256) и синтетическая медиатека с реалистичными именами — фильмы, сериалы с сезонами, аниме, музыка, BDMV, «свалка». Сценарии `integration_test/live_test.dart` через `tools/qa/e2e/run.sh`: первый запуск → источник SMB (через обнаружение NET-020, иначе по адресу) → скан → главная → распознавание (только с ключом TMDB из окружения) → фильм: 10 с, перемотка, стоп → «Продолжить» → следующий эпизод → музыка → поиск → настройки → «Сохранить отчёт»; режим `--soak N` (память, остановки, ошибки). Правило владельца: прогоны только по будням 10:00–18:00 по Киеву, иначе `--force`. Не часть CI.
  - deps: QA-002, NET-010, NET-020 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19
  - done when: стенд поднимается одной командой идемпотентно; прогон на сервере сборки проходит шаги с проверкой реального состояния и скриншотами; soak-отчёт с памятью; найденные ошибки исправлены или перечислены в PR. Сделано: `tools/qa/e2e/` (стенд, `library.py`, `run.sh`, образ раннера), `integration_test/live_test.dart`; на сервере сборки 14 шагов зелёные (TMDB пропущен без ключа, переключателя UI-041 ещё нет), soak 40 циклов без сбоев и остановок; исправлено: необработанные ошибки connectivity_plus без системной D-Bus и экспорт диагностического отчёта на Linux без xdg-user-dirs; рост памяти при открытии и закрытии плеера и другие находки — в PR #293.

- [x] **QA-017** Живые тесты на Windows: настоящее установленное приложение
  - Что: запрос владельца 2026-11-21 — тот же подход, что QA-016, но для Windows и без тестовой сборки: агент открывает установленный `Kinolune.exe`, ходит по страницам, нажимает кнопки, смотрит, работает ли то, что обещает план, и записывает расхождения. Проверяется система, а не дизайн (дизайн будет переделан). `tools/qa/windows/kq.ps1` (PowerShell 5.1, без внешних зависимостей): экран — дерево доступности Flutter через MSAA, ввод — `SendInput` (мышь, Юникод, клавиши со скан-кодами), скриншоты — `PrintWindow`; после каждого действия — новые отчёты о сбоях и ошибки журнала приложения, память; чистый профиль (`-Fresh`) с переносом и возвратом профиля пользователя; звук приложения выключен в микшере Windows, пока владелец работает за компьютером. Медиатека — `tools/qa/media/library.py --unique`. Не часть CI. macOS (захват экрана и клики) — QA-018, симулятор iPhone и iPad — QA-019.
  - deps: QA-016 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-21, QA-014
  - done when: скрипт и процедура в репозитории; прогон на Windows 11 с чистого профиля и на профиле владельца; находки — BUG-NNN. Сделано: `tools/qa/windows/` (`kq.ps1`, README), `--unique` в `tools/qa/media/library.py`; прогоны 2026-11-21 (журнал `docs/qa/live-windows-2026-11-21.md`): онбординг, скан, распознавание, плеер, «Продолжить», «Далее», музыка, поиск, отслеживание папки (~2 с), перезапуск, отчёт — работают; находки BUG-020…BUG-025, к BUG-015 добавлен случай Windows.

- [ ] **QA-018** Живые тесты на macOS: настоящее приложение, захват экрана и клики
  - Что: запрос владельца 2026-11-21 — то же, что QA-017 на Windows: агент открывает установленный Kinolune (сборка из GitHub Releases, PKG-019), ходит по страницам, нажимает, сверяет с планом и записывает расхождения; проверяется система, а не дизайн. Экран — дерево доступности macOS (NSAccessibility, которое Flutter отдаёт; чтение через AXUIElement из Swift-скрипта или `osascript`) и захват экрана (`screencapture -l <окно>`), ввод — события мыши и клавиатуры (CGEvent); после каждого действия — отчёты о сбоях и журнал приложения (`~/Library/Application Support/…/diagnostics`), память; чистый профиль с переносом и возвратом профиля владельца; звук приложения выключен на время прогона. Команды и процедура — как у `tools/qa/windows/kq.ps1` (общий план проверки — в README QA-017), медиатека — `tools/qa/media/library.py --unique`. Разрешения «Универсальный доступ» и «Запись экрана» для терминала даёт владелец.
  - deps: QA-017, PKG-019 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-21
  - done when: скрипт и README в `tools/qa/macos/`; прогон на Mac владельца с чистого профиля и на его профиле (Apple Silicon); журнал прогона `docs/qa/live-macos-<дата>.md`; находки — BUG-NNN.

- [ ] **QA-019** Живые тесты на симуляторе iPhone и iPad
  - Что: запрос владельца 2026-11-21 — живой прогон iOS-сборки Kinolune в Simulator на Mac: агент запускает приложение (`xcrun simctl install/launch`), ходит по экранам, нажимает и записывает расхождения с планом. Экран — дерево доступности симулятора (XCUITest-раннер или `idb ui describe-all`) и снимки `xcrun simctl io booted screenshot`; ввод — касания и текст (`idb ui tap/text` или XCUITest), ссылки `xcrun simctl openurl booted kinolune://…`; журнал и отчёты о сбоях приложения из контейнера симулятора; медиатека — папка в «Файлах» симулятора (`xcrun simctl addmedia` / контейнер приложения) и SMB-стенд QA-016. iPhone и iPad, обе ориентации.
  - deps: QA-018, UI-038 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-21
  - done when: скрипт и README в `tools/qa/ios-sim/`; прогон на iPhone и iPad в симуляторе; журнал `docs/qa/live-ios-sim-<дата>.md`; находки — BUG-NNN.

- [ ] **QA-020** (owner) Проход с экранными чтецами на устройствах
  - Что: найдено в QA-009 — ручная часть аудита, которую агент сделать не может: TalkBack (телефон и Android TV), VoiceOver (iPhone, iPad, Mac), Экранный диктор (Windows 11) и Orca (GNOME) по чек-листу `docs/qa/qa-009-a11y-l10n-audit.md`: порядок и текст озвучивания, жесты, объявления, крупный шрифт 200 %, только клавиатура и только пульт.
  - deps: QA-009 · size: M · parallel: yes · веха: M1 · ref: QA-009, 01 §1.5
  - done when: чек-лист пройден на каждом устройстве, отметки в `docs/qa/test-catalog.md` (NAV-22, NAV-24, NAV-25); находки — BUG-NNN.
- [ ] **QA-021** Финальный аудит: карта проекта по файлам с отметками
  - Что: запрос владельца 2026-12-02 — когда проект готов целиком (бэкенд, редизайн, всё задуманное), один документ `docs/qa/final-audit/map.md`: каждый каталог и файл проекта (код, конфиги, CI, скрипты, образы), назначение одной строкой и колонки отметок аудита — качество и надёжность, улучшено, безопасность проверена, уязвимости закрыты, повторные живые тесты; генерируется скриптом из дерева репозитория, отметки ставятся по ходу QA-022…QA-027.
  - deps: — · size: S · parallel: yes · веха: M16 · ref: запрос владельца 2026-12-02
  - done when: карта покрывает 100 % файлов репозитория (скрипт падает на новом файле без строки), отметки ведутся в PR задач аудита.
- [ ] **QA-022** Финальный аудит: качество и надёжность кода
  - Что: по карте QA-021 пачка агентов проходит весь код: ошибки и гонки, обработка ошибок, утечки, паники, тайм-ауты и повторы, конкурентность, тесты и их стабильность, логирование без секретов, долги; находки — задачи с приоритетом в отчёте `docs/qa/final-audit/quality.md`.
  - deps: QA-021 · size: L · parallel: yes · веха: M16 · ref: запрос владельца 2026-12-02
  - done when: все файлы карты отмечены «качество проверено», отчёт с находками и приоритетами.
- [ ] **QA-023** Финальный аудит: улучшения по итогам
  - Что: исправить находки QA-022 (P0 и P1 обязательно, P2 — по решению владельца) отдельными PR с тестами.
  - deps: QA-022 · size: L · parallel: yes · веха: M16 · ref: запрос владельца 2026-12-02
  - done when: P0/P1 закрыты, отметки «улучшено» в карте.
- [ ] **QA-024** Red team: взлом собственной системы на отдельном VPS
  - Что: арендуется отдельный VPS (владелец), на нём развёртываются сервер, дистрибутив, бэкенд и клиенты как у пользователя; одна пачка агентов атакует (аутентификация и токены, синхронизация, Media API и стримы, обход путей, загрузки, обновления и подписи, Twitch-интеграция, бэкенд и админка, DoS и исчерпание ресурсов, цепочка поставок) и записывает каждую находку с воспроизведением в закрытый трекер (не публично до исправления, см. SECURITY.md).
  - deps: QA-023, QA-010, SRV-017 · size: L · parallel: yes · веха: M16 · ref: запрос владельца 2026-12-02
  - done when: прогон по чек-листу атак завершён, каждая находка — запись с воспроизведением и оценкой серьёзности.
- [ ] **QA-025** Blue team: закрытие уязвимостей
  - Что: вторая пачка агентов забирает находки QA-024, пишет исправление и регрессионный тест на каждую, red team перепроверяет; повторять круги, пока новых находок нет.
  - deps: QA-024 · size: L · parallel: yes · веха: M16 · ref: запрос владельца 2026-12-02
  - done when: все находки критичности high/critical закрыты и перепроверены атакующими; два круга подряд без новых находок.
- [ ] **QA-026** Устойчивость: нагрузка и попытки «положить» систему
  - Что: на VPS QA-024 — нагрузочные и стресс-тесты сервера и бэкенда, медленные клиенты, флуд соединений и запросов, большие файлы, обрывы сети, исчерпание диска и памяти; лимиты и деградация без падения.
  - deps: QA-025 · size: M · parallel: yes · веха: M16 · ref: запрос владельца 2026-12-02, SRV-017
  - done when: отчёт с пределами и графиками; ни один сценарий не роняет сервис без восстановления.
- [ ] **QA-027** Повторные живые тесты настоящих приложений после аудита
  - Что: многочасовые прогоны настоящих приложений на всех системах (план из финального тестирования на Mac владельца) после всех правок аудита, чтобы убедиться, что ничего не сломано.
  - deps: QA-025, QA-026 · size: L · parallel: yes · веха: M16 · ref: запрос владельца 2026-12-02
  - done when: полный прогон без регрессий; находки — BUG-NNN и исправлены.

### 3.21. DOC — документация и ADR

- [x] **DOC-001** Базовый набор ADR
  - Что: `docs/adr/0000-template.md` и ADR 0001 (Rust-ядро, UniFFI и FRB), 0002 (Flutter и SwiftUI для tvOS), 0003 (нативные поверхности и движки плеера), 0004 (без серверов проекта; схемы синхронизации), 0005 (лицензия и DCO, по DEC-002), 0006 (раскладка монорепо и владение каталогами), 0007 (флейворы store и full).
  - deps: — · size: M · parallel: yes · веха: M0 · ref: S §3, §5–7, CLAUDE.md
  - done when: ADR 0001–0007 в статусе «принят» (0005 — после DEC-002).
- [ ] **DOC-002** Настройка среды разработчика
  - Что: `docs/dev/setup.md`: bootstrap на Linux, macOS и Windows, just-команды, сборка каждой платформы, эмуляторы и симуляторы, Apple-сборки без платного аккаунта.
  - deps: REPO-008 · size: S · parallel: yes · веха: M0 · ref: 04 §4.3
  - done when: новый контрибьютор собирает проект по документу (проверка «с нуля» в devcontainer).
- [x] **DOC-003** Обзор архитектуры
  - Что: `docs/dev/architecture.md`: ядро, клиенты, сервер, дистрибутив; режимы A, B и C; потоки данных; граф крейтов (генерируется).
  - deps: DOC-001 · size: M · parallel: yes · веха: M1 · ref: 04 §1.1, 02 §2.8
  - done when: схемы актуальны для M1; граф крейтов обновляется в CI.
- [x] **DOC-004** Документация API
  - Что: рендер OpenAPI (Redoc, статически), `sync-protocol.md`, схема удалённого конфига Twitch, формат `releases.json` и манифестов каналов.
  - deps: SRV-002, SYNC-002 · size: S · parallel: yes · веха: M4 · ref: 04 §1.5, §1.8
  - done when: страницы публикуются на сайте (SITE-003).
  - Сделано частично: `docs/api/` — `README.md` (оглавление API сервера 1.8: auth, медиа, поток и воспроизведение, медиатеки, задачи, семья, WebSocket, `/api/v1/system/activity`; удалённый конфиг, обновления), JSON-схемы `remote-config`, ответа GitHub Releases и черновика каналов Kinolune OS (проверены на `config/remote-config.json`, `remote-config.next.json`, фикстуре `release-json.py` и живом ответе API). Сайт (`docs/site`) собирает из `docs/api` статические страницы `/<язык>/api/`: справочник HTTP API из `openapi.json` (эндпоинты по тегам, параметры, ответы, схемы данных, таблица событий WebSocket `ServerEvent`), протокол синхронизации из `sync-protocol.md`, JSON для скачивания — без скриптов и CDN (Redoc-страница с jsDelivr удалена); `scripts/check.mjs` проверяет страницы и якоря, публикация — `linux-repo.yml` при мерже с правкой `docs/api/`. Галочка (2026-12-03): страницы `/ru/api/` и `/en/api/` опубликованы на сайте (SITE-003); формат `releases.json` перенесён в PKG-001.
- [x] **DOC-005** Пользовательская документация: приложение
  - Что: ru и en: установка по платформам, источники (SMB, NFS, WebDAV, Plex, Jellyfin, Emby), именование файлов и исправление матчей (`{tmdb-…}`, NFO), профили и родительский контроль, синхронизация (LAN, папка, сервер), FAQ.
  - deps: UI-005 · size: M · parallel: yes · веха: M1 · ref: 01, 03 §4.6, S §2
  - done when: каждая функция M1–M3 описана; скриншоты без чужого арта.
- [ ] **DOC-006** Пользовательская документация: сервер
  - Что: Docker, бинарники, HW-ускорение по видам GPU, удалённый доступ (iroh, свой relay, Tailscale), резервное копирование БД.
  - deps: SRV-013 · size: M · parallel: yes · веха: M4 · ref: 04 §1.5–1.7
  - done when: установка по документу на чистый Ubuntu проходит.
- [ ] **DOC-007** Пользовательская документация: NAS-ОС
  - Что: запись ISO, установка, мастер пулов, замена диска, обновления и откат, Samba, NVIDIA.
  - deps: DIST-007 · size: M · parallel: yes · веха: M8 · ref: 05
  - done when: установка по документу на реальное железо проходит.
- [ ] **DOC-008** Пользовательская документация: Twitch и музыка
  - Что: вход, различия store- и full-сборок, архив и предупреждение о ToS, уведомления; bit-perfect, DSD, тексты песен.
  - deps: TWI-013, MUS-005 · size: S · parallel: yes · веха: M7 · ref: 06 §2.7, 02 §5
  - done when: страницы опубликованы на сайте.
  - Сделано частично: `docs/user/{ru,en,uk}/07-music-and-audiobooks.md` и `08-twitch.md` — включение раздела, различия store- и full-сборок, вход, обзор, плеер (перемотка эфира, «С начала эфира», реклама, «К игре», официальный плеер и чат рядом), мультипросмотр, клипы, чат и эмоуты 7TV/BTTV/FFZ, чат записи, уведомления, загрузки, запись и предупреждение о ToS, архив как сериал, импорт; музыка с медиасерверов, мини-плеер, «Вывод звука», тексты песен, «Продолжить на другом устройстве», эквалайзер, скробблинг, честно «bit-perfect и DSD пока в работе» (MUS-009, MUS-010); украинские версии впервые. Осталось для галочки: публикация на сайте (SITE-003).
- [ ] **DOC-009** Runbooks
  - Что: релиз; ротация ключей (cosign, MOK, ключ подписи обновлений, Android keystore, minisign удалённого конфига); переход на новую major-версию Fedora; инцидент «Twitch GQL сломался» (правка удалённого конфига, kill-switch).
  - deps: CI-011 · size: M · parallel: yes · веха: M7 · ref: 05 §7 (MOK), 06 §2.6
  - done when: каждый runbook прогнан хотя бы раз «на сухую».
- [ ] **DOC-010** Отчёт о качестве распознавания
  - Что: методология, корпус, метрики и сравнение с Jellyfin, Plex и Infuse по категориям; публикация на сайте.
  - deps: META-004, META-018 · size: M · parallel: yes · веха: M10 · ref: 03 §6.3
  - done when: отчёт воспроизводится скриптом из eval-репо.
- [ ] **DOC-011** Пошаговые руководства «для чайника»: как поставить и настроить сервер
  - Что: запрос владельца 2026-11-26. Учебные пособия, по которым разберётся человек без опыта: скопировал команду — вставил — запустил. Разделы: общая папка SMB (Windows, macOS, Linux, популярные NAS и роутеры), Kinolune OS (скачать ISO, записать флешку — Windows/macOS/Linux, установка, первая настройка, доступ из приложения, обновления), сервер Kinolune в Docker и бинарником, подключение Plex/Jellyfin/Emby, типовые проблемы («не видит сервер», «нет прав», «не играет»). Каждая страница: одна задача, скриншоты каждого шага, блоки команд с копированием, «что должно получиться», «если не получилось». Три языка: украинский, русский, английский (DOC-005 сейчас ru и en — добавить uk). Публикация — на сайте (SITE-003, SITE-007), ссылки — из приложения (UI-058). Делать ближе к 100 % прогресса, к публикации в сторах (план на далёкое будущее).
  - deps: DOC-005, DOC-006, DOC-007 · size: L · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-26
  - done when: руководства по всем способам на трёх языках; проверка «новичком»: каждое руководство пройдено по шагам на чистой машине или ВМ без отклонений от текста (записать в PR, где и как); скриншоты актуальны текущей версии; ссылки проверяются в CI.

### 3.22. LEGAL — юридические проверки

- [ ] **LEGAL-001** (owner) Письмо в TMDB
  - Что: некоммерческий open source с добровольными донатами и публикацией в сторах — запросить письменное подтверждение условий и атрибуции.
  - deps: — · size: S · parallel: yes · веха: M0 · ref: S §5, 03 §3.1
  - done when: письменный ответ сохранён в `docs/legal/`.
- [x] **LEGAL-002** Таблица условий провайдеров
  - Что: AniDB (регистрация UDP и HTTP клиента), AniList, Shikimori, OpenSubtitles, Fanart.tv, MusicBrainz, AcoustID, LRCLIB, Trakt (client secret в open source), TVDB, 7TV, BTTV, FFZ; что разрешено с ключом проекта и что только с ключом пользователя.
  - deps: — · size: M · parallel: yes · веха: M1 · ref: 03 §3, §3.5, 06 §3.2
  - done when: `docs/legal/providers.md`; регистрации клиентов (AniDB, Twitch dev, OpenSubtitles) выполнены владельцем.
- [x] **LEGAL-003** Лицензии данных маппингов аниме
  - Что: Anime-Lists и Fribb — лицензия не указана: открыть issue с запросом; anime-offline-database (ODbL, share-alike) — условия встраивания в бандл.
  - deps: — · size: S · parallel: yes · веха: M1 · ref: 03 §3.2, §4.7
  - done when: решение по каждому источнику записано; META-008 опирается на него.
- [ ] **LEGAL-004** (owner) Патенты кодеков, Dolby и DTS
  - Что: консультация по E-AC-3, TrueHD, DTS-HD, софтверному декодированию HEVC и RPM Fusion в образе; правила для бейджей без логотипов.
  - deps: — · size: M · parallel: yes · веха: M4 · ref: 02 §3.2, 05 §7
  - done when: заключение в `docs/legal/`; передано в DEC-005.
- [x] **LEGAL-005** Проверка названия и товарных знаков
  - Что: поиск конфликтов (EUIPO, USPTO, WIPO), свободные домены и хэндлы; без «Infuse», «Fedora» и «Twitch» в названии.
  - deps: — · size: S · parallel: yes · веха: M0 · ref: S §5, §11.4, 06 §1.5
  - done when: короткий список из 3–5 чистых имён передан в DEC-004.
- [ ] **LEGAL-006** (owner) Twitch: ToS, Developer Agreement, регистрация приложения
  - Что: заключение по воспроизведению через GQL и загрузкам (только full), тексты предупреждений; регистрация приложения в dev-консоли Twitch (публичный client_id).
  - deps: — · size: M · parallel: yes · веха: M7 · ref: 06 §1.5, §2.6
  - done when: заключение в `docs/legal/`; client_id выдан.
- [x] **LEGAL-007** Политика конфиденциальности
  - Что: проект данные не собирает; перечень запросов, которые устройство делает напрямую (TMDB, Twitch, OpenSubtitles и т. д.); crash-отчёты — только по opt-in и вручную; версии для сторов и сайта.
  - deps: — · size: S · parallel: yes · веха: M1 · ref: S §5, 04 §5.4
  - done when: страница опубликована; ссылки из приложения и сторов.
- [ ] **LEGAL-008** Политика донатов в сторах
  - Что: формулировки экрана «О программе» для store-флейвора, правила IAP-чаевых (Apple 3.1.1, платёжная политика Google) по решению DEC-003.
  - deps: DEC-003 · size: S · parallel: yes · веха: M10 · ref: S §4
  - done when: тексты согласованы и использованы в PKG-015 и UI-016.
  - Сделано частично: черновик `docs/legal/store-donations.md` — правила App Store (3.1.1, 3.1.1(a), 3.2.1(vi), 3.2.2(iv)), Google Play (Payments policy, FAQ о чаевых) и Microsoft Store (10.8.1–10.8.2), тексты «О программе» для store-флейвора (сейчас без донатов по ADR-0011) и черновик текста IAP-чаевых ru/uk/en. Сделано частично 2026-12-03: [ADR-0208](adr/0208-store-payments-policy.md) — в store-сборках деньги только через биллинг стора, ссылок на оплату нет, без запасного пути через веб, в том числе для Kinolune+ (после M13); шов `StorePayments` в `clients/flutter/app/lib/store_payments.dart` с тестом в обоих флейворах; в записке — раздел о Kinolune+ в сторах (App Store 3.1.1/3.1.3(b), Play Billing, Microsoft Store 10.8.1). Осталось для галочки: согласование с юристом и владельцем, использование в PKG-015.
- [x] **LEGAL-009** Аудит лицензий зависимостей и ассетов
  - Что: cargo-about, flutter licenses и SwiftPM → `THIRD_PARTY_NOTICES`; запрет GPL в клиентах; совместимость с MPL; проверка ассетов (нет Infuse, Firecore, SF вне Apple), лицензии иконок и шрифтов, brand guidelines Plex, Jellyfin, Emby, Twitch и TMDB.
  - deps: CI-003 · size: M · parallel: yes · веха: M1 · ref: 02 §3, 01 §4.8, §5.2, CLAUDE.md
  - done when: notices генерируются автоматически в каждом релизе; чек-лист ассетов пройден.
  - Сделано: `tools/legal/licence_audit.py` (политика `tools/legal/policy.toml`, лицензии pub-пакетов `tools/legal/pub-licences.toml`) — гейт `check` в CI `legal.yml` и в релизе (Rust по `.cargo/deny.toml`, Dart/Flutter, SwiftPM, нативные библиотеки из `versions.sh`, ассеты), `notices` кладёт `RUST-CRATES.md` (тексты лицензий крейтов ядра) и `DEPENDENCIES.md` в архив лицензий каждого релиза (`release-app.yml`, `precheck.sh`); таблица `docs/legal/dependency-licences.md`, записка и чек-лист ассетов `docs/legal/licence-audit.md` — нарушений нет. Вопросы владельцу: OpenH264 (ADR-0191), notices крейтов в приложении для сторов, патенты кодеков.
- [ ] **LEGAL-010** Юридические вопросы дистрибутива
  - Что: соблюдение товарного знака Fedora, перечень пакетов RPM Fusion, принятие NVIDIA EULA пользователем, ссылки на SRPM и NEVRA в SBOM.
  - deps: DIST-001 · size: M · parallel: yes · веха: M8 · ref: 05 §7
  - done when: заключение в `docs/legal/distro.md`; ISO соответствует ему.
- [ ] **LEGAL-011** Копирование дисков и позиционирование продукта в ЕС и других странах
  - Что: запрос владельца 2026-11-19, ADR-0139. Юридическое заключение: частная копия и сборы по странам ЕС, запрет обхода защиты (директива 2001/29/EC ст. 6, DMCA §1201), что разрешено копировать (аудио-CD, незащищённые диски, файлы), можно ли воспроизводить защищённые диски; тексты приложения, сайта, коробки сервера и привода («копируйте свои диски, которые можно копировать»), пользовательское соглашение (файлы — ответственность пользователя), запрет пиратских функций в продукте (торренты, обход DRM).
  - deps: — · size: S · parallel: yes · веха: M14 · ref: запрос владельца 2026-11-19, ADR-0139
  - done when: заключение юриста по ЕС (минимум DE, FR, NL, PL) и США в `docs/legal/`, ADR-0139 переведён в «Принят» или исправлен; тексты в приложении и на сайте согласованы.
  - Сделано частично: записка для юриста `docs/legal/disk-copying-counsel-brief.md` — рамка ЕС (директива 2001/29/EC ст. 5–6, C-435/12), DE/FR/NL/PL, Украина, США (§1201, §1008), осторожная граница продукта до заключения, вопросы юристу. Осталось для галочки: заключение юриста, решение владельца по ADR-0139, согласованные тексты.

### 3.23. SITE — сайт

- [x] **SITE-001** Каркас сайта
  - Что: GitHub Pages (репо — по DEC-001), статический генератор (Astro или mdBook — по ADR), ru и en, токены из `tokens.css`.
  - deps: DEC-001, DSN-003 · size: M · parallel: yes · веха: M1 · ref: S §9 (этап 10), §7
  - done when: сайт собирается в CI и публикуется.
  - Сделано: Astro в `docs/site` (uk/en/ru, цвета только из `tokens.css`, без сторонних скриптов и шрифтов, ADR-0181); `site.yml` собирает и проверяет сайт на PR, `linux-repo.yml` («Pages») публикует сайт и репозитории `/apt`, `/rpm` одним артефактом GitHub Pages — после релиза, вручную и при пуше в `main` с правкой сайта; проверка роняет сборку, если сайт пишет в пути репозиториев. QA: SITE-01…SITE-07.
- [ ] **SITE-002** Страница «Скачать»
  - Что: автоопределение платформы, ссылки на все каналы, контрольные суммы и подписи, инструкция по проверке.
  - deps: SITE-001, PKG-001 · size: M · parallel: yes · веха: M10 · ref: S §9 (этап 10)
  - done when: для каждой платформы показывается правильная кнопка; ссылки проверяются в CI.
- [ ] **SITE-003** Документация и API на сайте
  - Что: `docs/user` и рендер API (DOC-004), поиск по документации.
  - deps: SITE-001, DOC-005 · size: S · parallel: yes · веха: M4 · ref: —
  - done when: документация обновляется при мерже в main.
- [ ] **SITE-004** Хостинг подписанных манифестов
  - Что: `releases.json`, каналы дистрибутива (`channels/*.json`), зеркало удалённого конфига Twitch, appcast; подписи; CORS для клиентов.
  - deps: SITE-001 · size: S · parallel: yes · веха: M1 · ref: 04 §4.7, 05 §4.1
  - done when: клиент, сервер и `alpha-updated` читают манифесты с Pages и проверяют подписи.
  - Сделано частично: Pages (`linux-repo.yml`, `tools/release/pages_manifests.sh`) публикуют подписанный удалённый конфиг (`/config/remote-config.json` + `.minisig`, зеркало `pa-remote-config`, в том числе значения Twitch) и манифесты релизов приложения `/updates/app/{stable,beta}/releases.json` + `.minisig` — только копируют и проверяют подписи, ключей у Pages нет; манифест пишет `tools/release/release_manifest.py` и подписывает задача `sign` в `release-app.yml` ключом релизов (окружение `release`); пути `/config`, `/updates`, `/channels` зарезервированы в `check.mjs`; CORS — `Access-Control-Allow-Origin: *`, проверяется после развёртывания; appcast — это `releases.json` (ADR-0109). Клиентская проверка — `pa_update::manifest::verify_manifest` (подпись, канал, формат). Документация — `docs/dev/update-manifests.md`, ADR-0207. Осталось: перевести проверку обновлений Flutter-клиента с `api.github.com` на `releases.json` (FRB), чтение манифестов сервером и `alpha-updated` (каналы `channels/*.json` — DIST-012); проверить на первом релизе после слияния.
- [ ] **SITE-005** Донаты и публичный roadmap
  - Что: страница со всеми площадками донатов и прозрачностью расходов; страница прогресса, генерируемая из `docs/ROADMAP.md` (процент по вехам и workstream).
  - deps: SITE-001, COMM-001, REPO-012 · size: S · parallel: yes · веха: M1 · ref: S §4, 01 §3 п.11
  - done when: прогресс обновляется автоматически после мержа.
- [ ] **SITE-006** (owner) Домен и поддомен загрузок
  - Что: домен (по DEC-004), HTTPS, `download.<domain>` → Cloudflare R2.
  - deps: DEC-004 · size: S · parallel: yes · веха: M8 · ref: 05 §6.3, S §4
  - done when: домен и поддомен работают по HTTPS.
- [ ] **SITE-007** Сайт-визитка на VPS: скачать всё одной кнопкой, QR в сторы, ISO, документация
  - Что: запрос владельца 2026-11-26. Сайт-визитка проекта на своём VPS (не только GitHub Pages): определение платформы и кнопка «Скачать» для любого установочного файла (Windows, macOS, Linux deb/rpm/AppImage/arm64, Android APK), кнопки магазинов (App Store, Google Play, Microsoft Store, F-Droid, Flathub) и **QR-коды**, которые с телефона сразу открывают нужный стор; ISO Kinolune OS с контрольными суммами и подписью; отдельная страница подробной документации функций и решения проблем (DOC-011); ссылки на соцсети и сайты разработчика (Discord, TikTok, YouTube и др., COMM-005); ru/en/uk. Дизайн: владелец выберет понравившийся сайт-референс, его подправляем под наш стиль и палитру (docs/design/palette-v2.md, токены) — без копирования чужих брендов и ассетов. Развёртывание на VPS — по одной команде из репозитория (статический сайт + веб-сервер с HTTPS), файлы релизов — из GitHub Releases или зеркала загрузок (SITE-006). Сайт на GitHub Pages (SITE-001) остаётся основой сборки и запасным адресом. Делать ближе к 100 % прогресса, к публикации в сторах (план на далёкое будущее).
  - deps: SITE-001, SITE-002, SITE-006, DEC-011 · size: L · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-26
  - done when: сайт развёрнут на VPS по одной команде, HTTPS; на телефоне QR и кнопки открывают нужные сторы, на компьютере скачивается файл под платформу; ISO с проверкой подписи; страница документации и FAQ; ru/en/uk; Lighthouse ≥ 90 по доступности и скорости; дизайн утверждён владельцем.

### 3.24. COMM — сообщество и пожертвования

- [ ] **COMM-001** (owner) FUNDING.yml и площадки донатов
  - Что: аккаунты GitHub Sponsors, Open Collective (по возможности с фискальным хостом), Liberapay, Ko-fi; `.github/FUNDING.yml` (без российских площадок, ADR-0142).
  - deps: — · size: S · parallel: yes · веха: M0 · ref: S §4, §7
  - done when: кнопка Sponsor в репозитории ведёт на все площадки.
- [x] **COMM-002** GitHub Discussions и запросы функций
  - Что: категории (Q&A, Ideas с голосованием, Show and tell, Announcements, «Ошибки распознавания»); процесс «идея → голосование → статус → задача в ROADMAP».
  - deps: DEC-001 · size: S · parallel: yes · веха: M0 · ref: 01 §3 п.11
  - done when: шаблоны обсуждений созданы; процесс описан в CONTRIBUTING. Сделано: категории Q&A, Ideas, Polls, Show and tell, Announcements, General и Recognition errors (`recognition-errors`) в Discussions; формы на украинском, английском и русском в `.github/DISCUSSION_TEMPLATE/` (имя файла = slug: `q-a`, `ideas`, `recognition-errors`, `show-and-tell`, `announcements`; у Polls форм GitHub не поддерживает, General — свободная тема), в форме ошибок распознавания — только обезличенный путь `<lib>/…`; путь «идея → голоса/Poll → решение → задача в ROADMAP → draft PR → `[x]`» — в разделе Discussions в `.github/CONTRIBUTING.md`.
- [x] **COMM-003** README на русском и английском
  - Что: что это, статус, скриншоты (без чужого арта), ссылки на ROADMAP, скачивание, донаты, документацию; бейджи CI.
  - deps: REPO-001 · size: S · parallel: yes · веха: M0 · ref: S §1
  - done when: README отражает M0; ссылки проверяются в CI.
- [ ] **COMM-004** Good first issues из ROADMAP
  - Что: скрипт создаёт GitHub issues с меткой `good first issue` для S-задач с закрытыми deps, которые проходят правила отбора (без шагов владельца, ключей, оборудования, живых прогонов, LEGAL/SUB/DIST/SRV/SYNC/DEC/PLAY-APL; метки `[gfi]` и `[no-gfi]` в строке задачи — ручное решение), со ссылкой на задачу по ID; синхронизация статуса (tools/roadmap/README.md).
  - deps: REPO-012 · size: S · parallel: yes · веха: M1 · ref: —
  - done when: в репо есть ≥ 10 актуальных good first issues, ни одно не требует владельца, ключей, оборудования или живого стенда.
  - Сделано частично 2026-11-25 (#393): `tools/roadmap/roadmap.py issues` отбирает S-задачи по правилам (метки `[gfi]`/`[no-gfi]`), создаёт и закрывает issues, dry run и тесты. Осталось для галочки: ≥ 10 актуальных good first issues в репозитории (на 2026-12-03 открыто 3).
- [ ] **COMM-005** (owner) Каналы общения и анонсы
  - Что: выбор площадок (Matrix, Telegram, Discord), правила; шаблон анонса релиза; публикация changelog в Discussions. Дополнение (запрос владельца 2026-11-26): Discord для сообщества и соцсети (TikTok, YouTube и др.) настраиваются параллельно с сайтом-визиткой (SITE-007), ссылки — на сайте и в приложении; российские площадки не используем.
  - deps: DEC-001 · size: S · parallel: yes · веха: M1 · ref: S §7
  - done when: ссылки в README; первый анонс опубликован.
- [ ] **COMM-006** Переводы силами сообщества
  - Что: Weblate (libre-план для open source) или Crowdin OSS: подключение ARB-файлов, документации и строк tvOS; правила ревью переводов.
  - deps: UI-020 · size: S · parallel: yes · веха: M10 · ref: —
  - done when: изменения из Weblate приходят PR-ами и проходят CI.
- [ ] **COMM-007** Промо-ролики высочайшего качества
  - Что: запрос владельца 2026-11-19. Когда продукт готов (100 %, редизайн, готовый билд и свой сервер): план съёмки и запись экранов со **всех** устройств (телефон, планшет, компьютер, ТВ, Apple TV, сервер) — каждая панель, кнопка, баннер, трейлеры, плеер, Twitch, музыка, синхронизация «перескочить на другое устройство», подключение Plex/Jellyfin/NAS; сценарий и раскадровка; монтаж в Final Cut Pro на Mac владельца (агент через доступ к экрану), музыка — сгенерированная или свободная без авторских прав (лицензии записать); версии 15/30/60 с и длинный обзор, ru и en, вертикальные для соцсетей. Главные посылы: скорость, удобство, «работает само», связь с Plex/Jellyfin/Emby/NAS, всё локально и бесплатно сейчас; скоро — очень дешёвая подписка с облаком, где всё зашифровано и данные пользователей нам не видны.
  - deps: DSN-021, PKG-012 · size: L · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19
  - done when: ролики 15/30/60 с и обзор на ru и en опубликованы на сайте и в сторах; исходники съёмки и лицензии музыки сохранены; владелец утвердил.
- [ ] **COMM-008** Запуск и продвижение: аудитория до подписки
  - Что: запрос владельца 2026-11-19. План запуска после публикации в App Store, Google Play и остальных каналах (M10): страница продукта, сравнение с Infuse/Plex/Jellyfin-клиентами без чужих логотипов, демо-медиатека без чужого контента, посты и ролики (COMM-007), сообщества (Reddit, форумы NAS, Telegram), обратная связь и рейтинги в сторах, метрики без телеметрии (загрузки сторов, звёзды GitHub). Цель — аудитория и подтверждение, что продукт стоит развивать, прежде чем запускать подписку (M13).
  - deps: COMM-007 · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-19
  - done when: план и календарь публикаций в `docs/`; первые публикации сделаны; владелец утвердил.
- [ ] **COMM-009** Короткие смешные ролики для TikTok через Blender
  - Что: запрос владельца 2026-11-20. Серия коротких вертикальных роликов (15–40 с) с мемами и сюжетами, где Kinolune упоминается косвенно; можно начинать до готовности продукта. Сцены собирает агент в Blender через MCP (бесплатные Poly Haven, Poly Pizza, Sketchfab, генерация Meshy), монтаж — Final Cut Pro на Mac владельца через доступ к экрану; позже в сцены вставляются записи экрана приложения. Соблюдать правила TikTok (метка ИИ, коммерческий контент), вести список ассетов и лицензий, без чужих брендов. План и сервисы — [promo/README.md](promo/README.md).
  - deps: — · size: M · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-20
  - done when: 5 сюжетов утверждены владельцем; первые 3 ролика смонтированы и опубликованы; список ассетов и лицензий к каждому ролику в `docs/promo/`.
  - Сделано частично 2026-11-27 (#317, #460): план и бесплатные сервисы в `docs/promo/README.md`, стиль канала в `docs/promo/world-and-style.md`. Осталось для галочки: 5 сюжетов, утверждённых владельцем, 3 смонтированных и опубликованных ролика, списки ассетов и лицензий.
- [ ] **COMM-010** Видео-руководства на YouTube: 3D-ролики в Blender и запись установки дистрибутива с озвучкой на трёх языках
  - Что: запрос владельца 2026-11-26. (1) Короткие 3D-ролики (Blender через MCP, бесплатные ассеты как в COMM-009) к каждому руководству DOC-011: что такое сервер, общая папка, как подключить телевизор — понятно «для чайника»; (2) пошаговая запись установки Kinolune OS (ISO → флешка → установка → первая настройка → медиатека в приложении) с комментариями и проверкой «готово к работе»; (3) короткие версии для TikTok и Shorts. Озвучка — сгенерированная на украинском, русском и английском (отдельные дорожки или ролики), субтитры на трёх языках. Публикация — YouTube и сайт (SITE-007), ссылки из приложения (UI-058). Никаких чужих брендов и логотипов (Infuse, Fedora, Dolby, DTS). Делать ближе к 100 % прогресса, к публикации в сторах (план на далёкое будущее).
  - deps: DOC-011, DIST-034 · size: L · parallel: yes · веха: M10 · ref: запрос владельца 2026-11-26, COMM-007, COMM-009
  - done when: ролики к каждому руководству DOC-011 и полный ролик установки дистрибутива на трёх языках опубликованы владельцем; исходники сцен Blender и сценарии — в `docs/promo/`.

### 3.25. EXT — Apple Watch и visionOS (после основного плана)

> **Самый низкий приоритет.** Решение владельца (2026-11-16): эти клиенты делаются отдельно и только после того, как запланированное выше доведено до идеала (вехи M1–M10 и полировка после них; веха этого раздела — M11). До этого задачи раздела не брать. ADR пишется в EXT-001, когда до них дойдёт очередь.
>
> Ограничения, найденные при обсуждении: watchOS не даёт обычному приложению Bonjour/mDNS и долгих соединений (Network.framework, WebSocket) — только приложениям с активным аудиопотоком, поэтому часы не подключаются к `pa-sync` (`_alpha-sync._tcp`, WebSocket поверх TLS) напрямую. Ядро на Rust для часов (`arm64_32-apple-watchos`) и для visionOS (`aarch64-apple-visionos`) — цели tier 3, только nightly. Без своего кода уже работает: системное «Исполняется» на часах управляет плеером iPhone через Now Playing и `MPRemoteCommandCenter` (PLAY-APL-004), а локальные уведомления iPhone система сама показывает на часах. iPad-приложение запускается на Vision Pro в режиме совместимости.

- [ ] **EXT-001** watchOS и visionOS: исследование и ADR [P2]
  - Что: проверить на текущих watchOS и visionOS ограничения выше (локальная сеть, фон, WatchConnectivity, LGPL-libmpv/MPVKit под visionOS, Rust-цели); выбрать путь часов — через iPhone (WatchConnectivity, iPhone — участник `pa-sync`) или HTTP к серверу пользователя (SRV) — и объём visionOS-клиента; ADR в `docs/adr/`.
  - deps: PLAY-APL-004, SYNC-012, PKG-012 · size: S · parallel: yes · веха: M11 · ref: —
  - done when: ADR принят владельцем; уточнены deps и объём EXT-002…EXT-004.
- [ ] **EXT-002** Apple Watch: пульт воспроизведения [P2]
  - Что: приложение watchOS на SwiftUI (`clients/apple/WatchApp`) — пауза и продолжение, перемотка, громкость (Digital Crown), следующая серия, выбор устройства, на котором играть; команды идут через iPhone-приложение в сессию воспроизведения `pa-sync` (SYNC-003), поэтому управляются и ТВ, и десктоп, а не только плеер iPhone. Без iPhone рядом — понятное сообщение «нужен телефон в той же сети».
  - deps: EXT-001, SYNC-003, SYNC-006 · size: L · parallel: yes · веха: M11 · ref: —
  - done when: в симуляторе часов, сопряжённом с симулятором iPhone, пауза, перемотка, громкость и следующая серия доходят до плеера на другом устройстве в LAN (тест); выбор устройства показывает только устройства из семьи (SYNC-005).
- [ ] **EXT-003** Apple Watch: уведомления и «сейчас играет» [P2]
  - Что: уведомления без серверов проекта — локальные уведомления iPhone («X в эфире» TWI-009, загрузка готова NET-022, новая серия) с действиями для часов (смотреть на ТВ, отложить); виджет или complication «сейчас играет» со ссылкой на пульт. Ограничение честно в настройках: если iPhone-приложение выгружено системой, уведомление может не прийти (как в ADR-0057).
  - deps: EXT-002, TWI-009, NET-022, UI-026 · size: M · parallel: yes · веха: M11 · ref: ADR-0057
  - done when: в симуляторе уведомление iPhone показывается на часах с действиями; действие «смотреть на ТВ» запускает воспроизведение на выбранном устройстве.
- [ ] **EXT-004** visionOS: экспериментальный клиент [P2]
  - Что: шаг 1 — проверить iPad-приложение на Vision Pro в режиме совместимости и исправить заметные проблемы; шаг 2 (эксперимент) — нативное приложение на SwiftUI (`clients/apple/VisionApp`) на общем коде с TVApp и `AlphaPlayerKit` (LGPL libmpv), окно плеера и полноэкранный режим, ядро через xcframework со срезом visionOS.
  - deps: EXT-001, TV-009, PLAY-APL-004, PKG-013 · size: L · parallel: yes · веха: M11 · ref: —
  - done when: шаг 1 — iPad-сборка проходит основные сценарии в симуляторе visionOS; шаг 2 — нативная сборка в симуляторе visionOS открывает медиатеку и играет файл с SMB; в описании PR отмечено, что проверено не на устройстве.

### 3.26. SUB — готовность к подписке Kinolune+

> Решение владельца (2026-11-19), [ADR-0136](adr/0136-subscription-ready-architecture.md), STRATEGY §12. Подписка вводится **не сейчас** — после 100 % основного плана и появления аудитории (веха M13). Но заготовки делаются уже в основном плане: задачи SUB-002…SUB-008 приводят код к «швам» (интерфейсы с бесплатной локальной реализацией по умолчанию), чтобы при запуске осталось только добавить облачные реализации. **Правило для новых модулей:** в областях доступа вне дома, синхронизации, уведомлений, ключей провайдеров и ИИ — писать сразу через соответствующий шов ADR-0136; проверок «платный ли пользователь» в коде функций нет, только `Entitlements`; функции из списка «бесплатно навсегда» его не спрашивают. До запуска M13 в интерфейсе нет платных кнопок и меток.

- [x] **SUB-001** Стратегия и ADR готовности к подписке
  - Что: решение владельца 2026-11-19 — что платное (только облачные сервисы), что бесплатно навсегда, швы в коде и аудит написанных модулей; STRATEGY v2.1 §12, ADR-0136, этот раздел ROADMAP, правило в AGENTS.md.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: ADR-0136
  - done when: ADR-0136 принят, STRATEGY §12 и раздел SUB в ROADMAP есть. Сделано: ADR-0136, STRATEGY v2.1 §12, раздел 3.26, правило в AGENTS.md.
- [x] **SUB-002** `Entitlements`: одна точка решения доступности
  - Что: сервис в `pa-runtime` (FRB/UniFFI): перечень функций-кандидатов (`remote_relay`, `cloud_sync`, `push`, `provider_quota`, `ai`, `beta_channel`, `cosmetics`), реализация `LocalFree` по умолчанию (облачного нет, всё бесплатное доступно), события изменения через шину CORE-009; во Flutter — один виджет-метка «Kinolune+» и скрытое место в Настройках и «О программе» под аккаунт (не показывается до M13). Тест, что функции из списка «бесплатно навсегда» не зависят от `Entitlements`.
  - deps: CORE-009 · size: S · parallel: yes · веха: M10 · ref: ADR-0136 §2
  - done when: unit-тесты `LocalFree`; widget-тест: без подписки нет ни одной платной метки или кнопки; линт-тест, что `Entitlements` вызывают только модули из таблицы ADR-0136 §2.
  - Сделано 2026-12-03: в `pa-runtime` — `EntitlementService` (одна точка решения: текущий источник, по умолчанию `LocalFree`; смена источника публикует `EntitlementsChanged` через `EventBus` CORE-009 только при изменении набора), `Feature::from_name`, `allowed_features`; unit-тесты; линт-тест `pa-runtime/tests/entitlements_callers.rs` — `Entitlements` упоминают только крейты из таблицы ADR-0136 §2 (pa-runtime, фасады pa-ffi/pa-frb, pa-sync, pa-metadata, pa-update, pa-server-notice), крейты «бесплатно навсегда» не могут попасть в список. Во Flutter — `KinolunePlusBadge` и скрытое место `KinolunePlusAccountSlot` в «Настройках» и «О программе» (до запуска M13, `kKinolunePlusLaunched = false`, не строят ничего); widget-тест: в «Настройках» и «О программе» нет ни одной платной метки, имя «Kinolune+» есть только в виджете метки. Осталось: вывести `EntitlementService` в FRB/UniFFI, когда появится первый потребитель в UI (SUB-010).
- [ ] **SUB-003** `ApiKeySource`: ключи провайдеров в одном месте
  - Что: общий выбор ключа для TMDB, Fanart.tv, OpenSubtitles и будущих провайдеров: ключ пользователя → ключ сборки (`CARGO_PA_*`) → (потом) наш прокси с квотами; клиенты `pa-metadata` и субтитров берут ключ только через него; лимиты и ошибки квоты — общим кодом ошибки.
  - deps: SUB-002 · size: S · parallel: yes · веха: M10 · ref: ADR-0136 §3
  - done when: тесты порядка выбора ключа; поведение TMDB, Fanart.tv и OpenSubtitles не изменилось (записанные ответы).
- [ ] **SUB-004** `SyncBackend`: общий интерфейс доставки журнала
  - Что: LAN (SYNC-005/006) и папка (SYNC-007, ADR-0129) — две реализации одного интерфейса `pa-sync` (отправка, приём, курсоры, статус); место под третью, облачную (E2E, SUB-012); статус синхронизации в UI берёт данные из интерфейса, а не из конкретного пути.
  - deps: SUB-002, SYNC-007 · size: M · parallel: yes · веха: M10 · ref: ADR-0136 §3
  - done when: существующие тесты LAN и папки проходят через интерфейс; тестовая третья реализация (в памяти) сходится с двумя другими.
- [ ] **SUB-005** `Notifier`: уведомления через один интерфейс
  - Что: баннеры UI-026, локальные уведомления Android/iOS/десктопа, «X в эфире» TWI-009, «загрузка готова», «новая серия» — через `Notifier` с локальной реализацией; место под push (SUB-013).
  - deps: SUB-002 · size: S · parallel: yes · веха: M10 · ref: ADR-0136 §3
  - done when: существующие тесты уведомлений проходят через интерфейс; тестовая реализация получает все виды уведомлений.
  - Сделано частично 2026-12-03: в приложении `Notifier` (`lib/notices/notifier.dart`) с бесплатной `LocalNotifier` — через него идут все баннеры UI-026 (лента событий, доступность, ввод с телефона на ТВ, передача музыки) и системное «запись готова» TWI-035; тестовая реализация получает все виды (`notifier_test.dart`), тест запрещает постить в очередь баннеров мимо интерфейса. В ядре `RoutedNotifier` (`pa-runtime`): локальная доставка всегда, push (SUB-013) — только пока `Entitlements` разрешает `Feature::Push`. Осталось: системные «X в эфире» контроллера TWI-009 (вкл. фоновую проверку Android) и уведомление «ввод с ТВ» на телефоне пока вызывают платформенный уведомитель напрямую.
- [ ] **SUB-006** `RemoteAccess`: транспорт вне дома
  - Что: интерфейс подключения к своему серверу/устройствам вне LAN: прямое, iroh со своим relay (SRV-013) — реализации; место под наш ретранслятор (SUB-011). SRV-013 пишется сразу через него.
  - deps: SUB-002, SRV-013 · size: S · parallel: yes · веха: M10 · ref: ADR-0136 §3
  - done when: тест: клиент выбирает транспорт через интерфейс; SRV-013 работает через него.
- [ ] **SUB-007** `AiProvider`: модель для ИИ-функций
  - Что: интерфейс для META-020 и будущих ИИ-функций: выключено по умолчанию, ключ пользователя, локальная модель; место под наш сервис (SUB-015); всё только по включению пользователя, без отправки путей и имён без согласия.
  - deps: SUB-002 · size: S · parallel: yes · веха: M10 · ref: ADR-0136 §3, META-020
  - done when: META-020 работает через интерфейс; тест, что без включения ни один запрос не уходит.
- [ ] **SUB-008** Канал обновлений «бета»
  - Что: в обновлении (PKG-022) канал — параметр (stable/beta), релизы `app-v*-beta.*` в отдельном потоке; переключатель скрыт до M13, потом доступ через `Entitlements`.
  - deps: SUB-002, PKG-022 · size: S · parallel: yes · веха: M10 · ref: ADR-0136 §3
  - done when: e2e-тест обновления на бета-канале (как у stable в PKG-022).
- [ ] **SUB-010** Аккаунт и оплата Kinolune+
  - Что: сервис аккаунтов без пароля: вход через Apple (Sign in with Apple) и Google — решение владельца 2026-11-22 (было: код по почте или IAP-квитанция); подписка оформляется только с таким облачным аккаунтом (решение владельца 2026-11-22); локальный профиль (без аккаунта, синхронизация через папку — SYNC-007) привязывается к облачному аккаунту без потери прогресса и остаётся рабочим без него; почта аккаунта — для служебных писем, рассылки только с согласия; удаление аккаунта из приложения (требование App Store) и выгрузка данных; подписка через сайт и IAP App Store/Google Play, проверка квитанций, `Entitlements` по подписке; сервер — SUB-024, кластер — SUB-025; репозиторий и лицензия серверной части — решение при запуске; без подписки и аккаунта всё бесплатное работает.
  - deps: SUB-002, SUB-019, SUB-024 · size: L · parallel: no · веха: M13 · ref: ADR-0136
  - done when: вход через Apple и Google на всех платформах (на десктопе — через браузер); удаление аккаунта; подписка оформляется на сайте и в обоих сторах, `Entitlements` включает функции на всех устройствах аккаунта; отмена выключает их, локальные данные не теряются.
- [ ] **SUB-011** Наш ретранслятор для доступа вне дома
  - Что: relay (iroh-relay или аналог) для подписчиков, реализация `RemoteAccess`; трафик сквозной шифрованный, сервер не видит содержимое.
  - deps: SUB-006, SUB-010 · size: M · parallel: yes · веха: M13 · ref: ADR-0136
  - done when: телефон в мобильной сети играет фильм с домашнего сервера без белого IP и проброса портов.
- [ ] **SUB-012** Облачная синхронизация и бэкап (E2E)
  - Что: облачная реализация `SyncBackend`: журнал и снапшоты шифруются на устройстве ключом семьи (SYNC-005), сервер хранит только зашифрованные блоки; восстановление на новом устройстве. Сервер — компактное ядро на Rust (запрос владельца 2026-11-19): синхронизация и ретрансляция быстро и без нагрузки, чтобы один арендованный сервер держал много пользователей без масштабирования на множество узлов (замер нагрузки на пользователя — часть задачи). Решение владельца 2026-11-22: сервер работает в кластере из трёх VPS (SUB-025) и переживает падение узла; лёгкость на пользователя остаётся целью.
  - deps: SUB-004, SUB-010 · size: M · parallel: yes · веха: M13 · ref: ADR-0136
  - done when: три устройства сходятся через облако; восстановление на чистом устройстве; сервер в тесте не может прочитать данные.
- [ ] **SUB-013** Push-уведомления
  - Что: реализация `Notifier` через APNs/FCM/UnifiedPush; содержимое уведомлений шифруется на устройстве-источнике.
  - deps: SUB-005, SUB-010 · size: M · parallel: yes · веха: M13 · ref: ADR-0136
  - done when: «загрузка готова» с NAS приходит на телефон с закрытым приложением.
- [ ] **SUB-014** Прокси метаданных и субтитров с квотами
  - Что: реализация `ApiKeySource` через наш прокси (TMDB, Fanart.tv, OpenSubtitles VIP), квоты по подписке, без журналов запросов по пользователю.
  - deps: SUB-003, SUB-010 · size: M · parallel: yes · веха: M13 · ref: ADR-0136
  - done when: подписчик получает результаты без своего ключа; при превышении квоты — понятное сообщение и переход на свой ключ.
- [ ] **SUB-015** ИИ-функции Kinolune+
  - Что: реализация `AiProvider` нашим сервисом: распознавание «трудных» файлов, рекомендации и подборки (LLM, решение владельца 2026-11-19), перевод субтитров, поиск по описанию, краткое содержание серий; всё opt-in.
  - deps: SUB-007, SUB-010 · size: L · parallel: yes · веха: M13 · ref: ADR-0136
  - done when: каждая функция работает у подписчика и не отправляет ничего без включения.
- [ ] **SUB-016** Магазины: модель продажи
  - Что: подписка через IAP в App Store и Google Play (LEGAL-008), покупка приложения в сторах или бесплатно — решение владельца при запуске; восстановление покупок.
  - deps: SUB-010, LEGAL-008 · size: M · parallel: yes · веха: M13 · ref: ADR-0136
  - done when: покупка и восстановление проходят в sandbox обоих сторов.
- [ ] **SUB-017** Юридическое: условия, конфиденциальность, налоги
  - Что: условия подписки, политика возвратов, обновление политики конфиденциальности (облачные сервисы, E2E), налоги и платёжный провайдер.
  - deps: SUB-010 · size: M · parallel: yes · веха: M13 · ref: ADR-0136
  - done when: документы опубликованы на сайте и в приложении, проверены юристом.
- [ ] **SUB-018** Сайт и стратегия v3
  - Что: страница Kinolune+ с честным списком «платно / бесплатно навсегда», стратегия v3 в `docs/STRATEGY.md`, анонс сообществу.
  - deps: SUB-010, SUB-017 · size: S · parallel: yes · веха: M13 · ref: ADR-0136
  - done when: страница опубликована, STRATEGY v3 принята владельцем.

> Решение владельца (2026-11-22): в Kinolune+ входят **аккаунт с входом через Apple и Google**, **достижения как в Steam** с общей редкостью, **бэкенд на Rust в Kubernetes** (несколько дешёвых VPS, переживает падение узла) и **веб-админка** (пользователи, баны, подарочные коды, статистика, достижения). Делается в M13, после 100 % основного плана. Порядок: SUB-019 (ADR и решения владельца) → бэкенд и кластер (SUB-024, SUB-025) → аккаунт (SUB-010) → достижения (SUB-020…SUB-023) → админка и управление (SUB-026…SUB-030).
>
> **Два вида пользователя** (решение владельца 2026-11-22). **Локальный** — то, что есть сейчас: профили на устройствах и синхронизация через папку на сервере с фильмами (SYNC-007, ADR-0129) или по LAN; без аккаунта, без нашего облака, бесплатно навсегда. **Облачный** — добавится в M13: вход через Apple или Google, синхронизация через наше облако «без настройки». Локальный профиль можно привязать к облачному аккаунту без потери прогресса. **Подписка оформляется только с облачным аккаунтом** (вход через Apple или Google — единственный путь). **Достижения — часть подписки:** открываются в фоне у всех (на устройстве, без отправки данных), но без подписки вместо них размытые силуэты без названий и картинок; после оформления подписки всё открытое ранее становится видно, а новые достижения всплывают окном, как в Steam Big Picture. Социальные функции поверх аккаунта — веха M15 (§3.28).

- [ ] **SUB-019** ADR: аккаунты, достижения, бэкенд и админка
  - Что: решение владельца 2026-11-22. Один документ до кода: что хранит сервер и зачем, что видят админы, что уходит с устройства и с чьего согласия; схема сервисов и данных; правила сторов. Решения владельца, которые ADR фиксирует:
    - **Приватность редкости.** Для редкости серверу нужно знать, у скольких аккаунтов тайтл есть в медиатеке и сколько его досмотрели. Это отход от принципа ADR-0136 «сервер не видит данных». Решение владельца 2026-11-22: достижения считаются на устройстве у всех, но на сервер данные уходят только у подписчиков с облачным аккаунтом и включёнными «Достижениями»; уходят TMDB/AniList id и факты «есть / досмотрено / достижение открыто» — без путей, имён файлов, источников и времени просмотра; публично показываются только агрегаты; удаление аккаунта удаляет всё.
    - **Почта.** Приходит от Apple/Google при входе (у Apple может быть скрытый адрес-ретранслятор); письма — только служебные, рассылки — только с отдельного согласия (GDPR).
    - **Бан и деньги.** Google Play и оплату на сайте сервер отменяет сам (API отмены и возврата); в App Store у разработчика нет API отмены подписки — приложение показывает причину бана и как отменить подписку в настройках Apple, а возврат — через Apple. Нужна проверка юристом (SUB-017).
    - **Подарочные коды и App Store 3.1.1.** Свои коды, открывающие платное внутри iOS-приложения, нарушают правило 3.1.1. Варианты: Apple Offer Codes для iOS (коды на 1–12 мес.), свои коды — активация на сайте и в Android-приложении, доступ на iOS по аккаунту (3.1.3(b), multiplatform). Выбор — за владельцем.
    - **Отказоустойчивость.** Кластер из 3 VPS в разных дата-центрах; падение одного узла не прерывает вход, синхронизацию и достижения. SUB-012 («один сервер») уточняется этим решением.
  - deps: SUB-001 · size: M · parallel: no · веха: M13 · ref: запрос владельца 2026-11-22, ADR-0136
  - done when: ADR принят владельцем; раздел о данных — таблица «поле → зачем → кто видит → когда удаляется»; ответы по четырём пунктам выше.

- [ ] **SUB-020** Ядро достижений `pa-achievements`
  - Что: крейт в ядре: модель определений достижений (условия над прогрессом и метаданными, награды, скрытые достижения), локальная проверка после каждого изменения прогресса (`pa-library`) — офлайн, без сети; открытие идемпотентно и не теряется при сбоях; определения скачиваются с бэкенда подписанными (как удалённый конфиг CORE-014, minisign) и кэшируются; открытые достижения синхронизируются на аккаунт (очередь, повтор при сети), конфликты между устройствами сходятся (открыто на любом — открыто). Привязка к тайтлу — по внешним id (TMDB, AniList, TVDB), поэтому одно определение работает у всех независимо от имён файлов. Пока для тайтла нет ни одного определения — у него нет и блока достижений. Без подписки и без аккаунта достижения тоже открываются — в фоне, на устройстве (определения скачиваются без аккаунта, публичный подписанный файл), хранятся локально и никуда не уходят; при оформлении подписки накопленное синхронизируется на аккаунт и становится видно.
  - deps: SUB-019, SUB-010 · size: L · parallel: no · веха: M13 · ref: запрос владельца 2026-11-22
  - done when: unit-тесты условий (серии, сезоны, всё продолжение, повтор, время и порядок просмотра); тест «просмотр без сети → открытие → синхронизация при сети»; тест «открыто без подписки → оформил подписку → всё накопленное на аккаунте»; два устройства одного аккаунта сходятся; без включения «Достижений» ничего не уходит с устройства.

- [ ] **SUB-021** Достижения, которые интересно получать: типы условий и первые наборы
  - Что: не «за каждую серию», а за события, которые хочется обсудить: досмотреть сезон и всё продолжение (2-й, 3-й, 4-й сезоны — ступенями), франшиза или коллекция целиком (TMDB collections), фильм в оригинале с субтитрами, марафон (сезон за N дней), ночной сеанс, вернуться к брошенному сериалу, пересмотр любимого, спецвыпуски и OVA, «первым среди друзей» (только между своими устройствами и семьёй), скрытые достижения-сюрпризы для отдельных тайтлов. Документ-гайд для авторов (тон, названия, иконки без чужих логотипов и кадров — права на изображения) и первые наборы для 50–100 популярных фильмов, сериалов и аниме; набор публикуется из админки (SUB-026) и сразу появляется у пользователей.
  - deps: SUB-020 · size: M · parallel: yes · веха: M13 · ref: запрос владельца 2026-11-22
  - done when: каталог типов условий с примерами; первые наборы опубликованы на тестовом стенде; иконки — свои или со свободной лицензией.

- [ ] **SUB-022** Редкость достижений
  - Что: общая редкость по всем пользователям, включившим «Достижения», пересчёт на бэкенде раз в сутки. Предложение формулы (уточняется в SUB-019):
    - основа, как в Steam: доля **владельцев тайтла** (у кого он в медиатеке), открывших достижение;
    - малые выборки сглаживаются к средней доле похожих достижений (байесовски), чтобы «1 из 1» не стало «100 %, обычное»;
    - редкость самого тайтла (доля пользователей, у кого он есть) повышает уровень: тайтл у единиц — достижение минимум «редкое»;
    - уровни: Обычное · Необычное · Редкое · Эпическое · Легендарное, пороги в конфиге бэкенда; в приложении — уровень и «X % владельцев».
    Примеры владельца — тесты: 10 владельцев, досмотрели все 10 → не редкое; 10 владельцев, досмотрел 1 → редкое; 1 владелец из всех и он досмотрел → редкое (редкий тайтл).
  - deps: SUB-020, SUB-024 · size: M · parallel: yes · веха: M13 · ref: запрос владельца 2026-11-22
  - done when: тесты на примеры владельца и на малые выборки; пересчёт на 1 млн аккаунтов укладывается в минуты; публичные числа только агрегатные.

- [ ] **SUB-023** Достижения в приложении
  - Что: на странице фильма и сериала — полоса достижений (открыто N из M, ближайшее), только если у тайтла есть определения; страница «Достижения» в профиле (по тайтлам, по редкости, недавние, скрытые — «???»); уведомление об открытии (через `Notifier`, SUB-005) с уровнем редкости; на ТВ — навигация пультом; новые наборы с бэкенда появляются сами, без обновления приложения. **Без подписки** (решение владельца 2026-11-22): вместо достижений — размытые силуэты без названий, картинок и описаний, видно только, что достижения есть, и приглашение оформить Kinolune+; открытые в фоне не показываются до подписки. **С подпиской** — окно в духе Steam Big Picture прямо во время просмотра: картинка, название, короткая подпись, уровень редкости и лёгкий приятный звук; не ставит видео на паузу и не перекрывает субтитры, исчезает само, несколько подряд идут очередью; в настройках можно выключить звук или окна.
  - deps: SUB-020, SUB-022 · size: M · parallel: yes · веха: M13 · ref: запрос владельца 2026-11-22
  - done when: widget-тесты (нет определений — нет полосы; появилось одно — полоса появилась без перезапуска; без подписки — только размытые силуэты, ни одного названия в дереве виджетов; окно открытия во время воспроизведения не ставит паузу); строки в `docs/qa/test-catalog.md`; скриншоты на телефоне, десктопе и ТВ.

- [ ] **SUB-024** Бэкенд на Rust
  - Что: сервисы аккаунтов и входа (Sign in with Apple, Google; сессии, удаление и выгрузка данных), подписок (квитанции App Store Server API и Google Play Developer API, уведомления сторов, оплата на сайте), достижений (определения, открытия, редкость), подарочных кодов, банов, статистики; один HTTP API с описанием OpenAPI для приложения и админки; PostgreSQL, миграции, фоновые задачи (пересчёт редкости, продление, истечение кодов); лёгкий по ресурсам (цель ADR-0136: много пользователей на дешёвых узлах; замер нагрузки на пользователя). Репозиторий и лицензия серверной части — решение владельца (SUB-010).
  - deps: SUB-019 · size: L · parallel: no · веха: M13 · ref: запрос владельца 2026-11-22, ADR-0136
  - done when: интеграционные тесты API против PostgreSQL в контейнере; sandbox-квитанции обоих сторов проходят; нагрузочный тест с отчётом «пользователей на узел».

- [ ] **SUB-025** Кластер Kubernetes на трёх VPS
  - Что: k3s (или аналог) на 3 дешёвых VPS в разных дата-центрах, все узлы — управляющие (переживает потерю одного); PostgreSQL с репликами и автопереключением (например, CloudNativePG) и бэкапами в объектное хранилище; ingress и TLS (cert-manager); домены API и админки, отказоустойчивость DNS (несколько A-записей с проверкой здоровья или балансировщик провайдера) — решение при запуске; деплой из CI по тегу (GitOps), секреты вне репозитория; мониторинг и оповещения (метрики, журналы, «узел упал»); админка (SUB-026) — в том же кластере за отдельным доменом и доступом.
  - deps: SUB-024 · size: L · parallel: yes · веха: M13 · ref: запрос владельца 2026-11-22
  - done when: учение «выключить один VPS»: вход, синхронизация и достижения продолжают работать, база переключилась без потери записей; восстановление из бэкапа на чистый кластер; инструкция для владельца.

- [ ] **SUB-026** Веб-админка
  - Что: сайт для админов (вход только для своих: SSO владельца + второй фактор, роли «владелец / модератор / только чтение»): пользователи (поиск, аккаунт, подписка, устройства — без содержимого медиатек), баны (SUB-027), подарочные коды (SUB-028), достижения (редактор определений с предпросмотром, публикация и откат версий, редкость), статистика (SUB-030), журнал всех действий админов. Удобство — главное требование: частые действия в один-два клика.
  - deps: SUB-024, SUB-025 · size: L · parallel: yes · веха: M13 · ref: запрос владельца 2026-11-22
  - done when: e2e-тесты админки (бан, код, публикация достижения); каждое действие видно в журнале; доступ без роли невозможен (тест).

- [ ] **SUB-027** Баны с причиной и отменой подписки
  - Что: бан на срок или навсегда с причиной из админки; приложение показывает причину и срок и закрывает облачные функции (локальное бесплатное работает дальше — ADR-0136); подписка при бане отменяется сама: Google Play — через Developer API, оплата на сайте — у платёжного провайдера; App Store — инструкция в приложении и письмо (API отмены у Apple нет, SUB-019); снятие бана и апелляция по почте; всё в журнале админки.
  - deps: SUB-026, SUB-010 · size: M · parallel: yes · веха: M13 · ref: запрос владельца 2026-11-22
  - done when: тест: бан → причина видна на всех устройствах аккаунта, облачные функции выключены, подписка Google/сайта отменена (sandbox), для App Store показана инструкция; истечение срока снимает бан само.

- [ ] **SUB-028** Подарочные коды на 1, 2 и 3 месяца
  - Что: генерация пачками в админке (срок подписки 1/2/3 мес., срок годности кода, метка кампании — конкурс, розыгрыш), коды одноразовые и неугадываемые, выгрузка списком; активация — по SUB-019 (Apple Offer Codes на iOS, свои коды — на сайте и на Android); учёт, кто и когда активировал; за неделю и в день окончания бесплатного периода — предложение оформить подписку через Apple / Google (IAP), без автоматического списания без согласия.
  - deps: SUB-026, SUB-016 · size: M · parallel: yes · веха: M13 · ref: запрос владельца 2026-11-22
  - done when: тесты генерации и одноразовости; активация на каждой платформе по выбранной схеме; предложение подписки по окончании (sandbox обоих сторов).

- [ ] **SUB-029** Доступ агентов к бэкенду и админке
  - Что: агенты со скиллами изучают бэкенд и помогают управлять: машинное описание API (OpenAPI) и MCP-сервер админки с инструментами только на чтение по умолчанию, изменяющие действия — по отдельной роли и с подтверждением человека; навыки (skills): «что собираем и зачем», «отчёт по нагрузке», «разбор отзывов», «аудит прав»; все действия агентов — в общем журнале админки.
  - deps: SUB-026 · size: M · parallel: yes · веха: M13 · ref: запрос владельца 2026-11-22
  - done when: агент со скиллом строит отчёт по нагрузке и установкам без изменяющих прав; изменяющее действие без подтверждения невозможно (тест).

- [ ] **SUB-030** Статистика и обратная связь в админке
  - Что: только обезличенные и разрешённые данные: число установленных серверов Kinolune и облачных пользователей (запрос владельца 2026-12-01), установки и активные устройства по платформам и версиям, нагрузка и ошибки бэкенда, подписки и коды, достижения (открытия, редкость), отзывы из приложения (QA-012) и сторов; без содержимого медиатек и истории просмотра по пользователю; что именно собираем — таблица из SUB-019 и политика конфиденциальности (SUB-017).
  - deps: SUB-026, SUB-019 · size: M · parallel: yes · веха: M13 · ref: запрос владельца 2026-11-22, QA-012
  - done when: панели статистики на тестовых данных; тест, что в выгрузке статистики нет полей, которых нет в таблице SUB-019.
- [ ] **SUB-031** Пульт в «островке» через наше облако
  - Что: запрос владельца 2026-11-23. Пульт iPhone и Mac (UI-050, UI-051) работает не только в домашней сети: команды и состояние воспроизведения идут через наш ретранслятор (SUB-011) между устройствами одного облачного аккаунта, со сквозным шифрованием — сервер видит только зашифрованные сообщения; на iPhone Live Activity обновляется push-уведомлениями ActivityKit (SUB-013), поэтому пульт живёт и когда приложение в фоне; выбор устройства показывает и домашние, и устройства вне дома. Доступ — через `Entitlements` (облачная функция Kinolune+).
  - deps: UI-050, UI-051, SUB-011, SUB-013, SUB-010 · size: M · parallel: yes · веха: M13 · ref: запрос владельца 2026-11-23, ADR-0136
  - done when: телефон в мобильной сети управляет фильмом на домашнем ТВ из островка; Live Activity обновляется с закрытым приложением; сервер в тесте не может прочитать команды.
- [ ] **SUB-032** Облачные аккаунты: принципы с первого дня
  - Что: запрос владельца 2026-11-27, [исследование 07](research/07-uvd-integration-and-cloud-accounts.md), §4. Два вида пользователей — локальные (как сейчас) и облачные (аккаунт Kinolune); модель профиля уже сейчас с местом под облачную привязку, не ломая локальных. Всё между клиентами и сервером — зашифровано, содержимое — E2E. При входе нового облачного пользователя у нас в админке создаётся его идентификатор, видна только анонимная статистика; каждому можно выдать скидку или пробную подписку на N времени через подписанные права (SUB-002), безопасно, с аудитом и масштабированием. Офлайн-первый: падение нашего бэкенда не ломает работу — синхронизация идёт локально. Обращение к бэкенду только по DNS-имени (из подписанного удалённого конфига с встроенным запасным), чтобы переезжать сменой DNS-записи. Направления, возможны правки.
  - deps: SUB-002, SUB-010, SUB-019 · size: M · parallel: yes · веха: M13 · ref: запрос владельца 2026-11-27, [исследование 07](research/07-uvd-integration-and-cloud-accounts.md)
  - done when: ADR облачных аккаунтов (модель пользователя, шифрование, админка и анонимная статистика, скидки и пробные периоды, офлайн-первый, DNS); проверка, что текущая модель профиля готова к облачной привязке без миграции с потерей данных.

### 3.27. BUG — найденные ошибки

> Решение владельца 2026-11-19: найденные ошибки ведутся как задачи — в этом разделе, со своей шкалой «Баги» в дереве прогресса (не входит в «Систему»). Как заводить и закрывать — `docs/qa/bugs.md`. Важность в названии: **[P0]** — ломает основной сценарий, данные или безопасность; **[P1]** — заметно мешает; **[P2]** — мелочь. Веха — та, к которой ошибку нужно исправить. Новые ошибки — с конца списка, следующим номером.

- [x] **BUG-001** [P0] Память растёт при каждом открытии и закрытии плеера
  - Что: найден живым e2e-тестом QA-016 2026-11-19. Цикл «открыть фильм → играть → перемотать → закрыть» (soak `tools/qa/e2e/run.sh --soak 40`) поднимает RSS с 1,35 до 2,4 ГБ за 40 циклов: ~100 МБ на цикл в начале, ~15–25 МБ к 40-му, без выхода на плато; Dart-сторона движок освобождает. Подозреваются хэндлы libmpv, текстуры видео, кэш демуксера, trickplay и анализ пропусков (pa-skip). Замер 2026-11-20 (прогон `20261120-114624`, `run.sh --profile --soak 100`, режим `app`, main после #314): 100 циклов за 26 мин, 0 неудачных, 0 остановок, 0 ошибок плеера; RSS 806 → 1314 МБ (максимум 1348), за последние 50 циклов 1228 → 1314 МБ, наклон 2,60 МБ/цикл → 130 МБ на 50 циклов (порог 50 МБ) — FAIL. Куча glibc «занято» растёт почти так же (446 → 879 МБ), «свободно» внутри кучи стоит на ~230–330 МБ, потоков 199–207 без роста: это растущие живые выделения, а не фрагментация и не потоки.
  - deps: — · size: M · parallel: yes · веха: M10 · ref: QA-016, PR #293
  - done when: в release-сборке soak 40 и 200 циклов — память выходит на плато (рост за последние 50 циклов < 50 МБ); причина и замеры до/после в PR; регрессионная проверка памяти в `run.sh --soak`. Сделано: причина — media_kit_video на Linux отпускал GL-текстуру Flutter закрытого видео в потоке платформы, где контекст Flutter не текущий, и последний кадр каждого закрытого плеера (до 8 МБ) оставался в памяти (heaptrack: 248,8 МБ в 30 выделениях за 30 циклов). Локальная копия media_kit_video 2.0.1 (`clients/flutter/packages/media_kit_video`, ADR-0161) отпускает текстуру в потоке растеризации; после закрытия плеера на Linux — `malloc_trim`. Release, Xvfb, локальные фильмы (`tools/qa/e2e/player_soak.sh`): 200 циклов — RSS 2080 → 2531 МБ за последние 50 (9,4 МБ/цикл) до и 623 → 640 МБ (−0,02 МБ/цикл, занятое в куче ровное) после; 40 циклов — 10,7 → 0,7 МБ/цикл. `soak_memory.py` проверяет и наклон занятого в куче glibc; без стенда — `player_soak.sh` и CI `soak.yml`. Живой soak по SMB (`run.sh --soak`) с исправлением — в вечерний прогон.
- [ ] **BUG-002** [P1] Подвисание в первые 10 секунд первого просмотра по SMB
  - Что: найден живым e2e-тестом QA-016 2026-11-19. В 4 из 6 прогонов первый запуск фильма с SMB даёт остановку ≥ 1 с в первые 10 с; повторные запуски — без остановок. Вероятно, trickplay и анализ пропусков одновременно читают тот же файл по SMB. Замер 2026-11-20: остановка ≥ 1 с при первом запуске «Большого Бака» в 7 из 7 прогонов дня (debug и profile, `20261120-114219` … `20261120-121842`), всегда одна и в первые 10 с; в soak (повторные запуски) — 0 остановок за 100 циклов.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-016
  - done when: 10 живых прогонов подряд без остановок ≥ 1 с при первом просмотре; фоновые чтения не мешают воспроизведению (приоритет плеера).
  - Сделано частично 2026-12-03 (#538): генерация превью (trickplay) стартует после плеера и идёт с паузами; время до первого кадра по SMB с `tc netem` в среднем 4,9 → 2,8 с. Осталось для галочки: 10 живых прогонов подряд (`tools/qa/e2e/run.sh`) без остановок ≥ 1 с при первом просмотре.
- [x] **BUG-003** [P1] Состояние ошибки плеера «залипает» после безвредного сообщения mpv
  - Что: найден живым e2e-тестом QA-016 2026-11-19. `EngineState.error` остаётся выставленным после нефатального «Could not open codec» (проба аппаратного декодера без GPU); экран плеера `error` не показывает — настоящую ошибку воспроизведения пользователь тоже не увидит.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-016
  - done when: нефатальные сообщения mpv не выставляют `error`; настоящая ошибка (файл не открывается) показывается на экране плеера понятным текстом (UI-044); тесты на оба случая. Сделано: `PlaybackErrorTracker` в pa_player считает фатальными только `fatal`-сообщения mpv, ошибки открытия файла до его загрузки и отказ всех декодеров; ошибка сбрасывается при новом открытии и когда воспроизведение идёт дальше. Экран плеера показывает её по стабильному коду (`open_failed`, `unsupported_format`, `nothing_to_play`) с «Повторить» и «Назад». Тесты — `pa_player/test/playback_error_test.dart`, `playback_error_libmpv_test.dart`; каталог — PLAY-107.
- [x] **BUG-004** [P1] Папка, найденная в сети, сохраняется по IP, а не по имени
  - Что: найден живым e2e-тестом QA-016 2026-11-19. Источник из «В этой сети» сохраняется как `smb://172.23.0.2/media`; после смены адреса по DHCP он перестанет открываться. Сохранять имя (`.local`/NetBIOS) и IP как запасной путь, при недоступности — переискать по имени.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-016, NET-009, NET-010
  - done when: тест: источник из обнаружения хранит имя; смена IP стенда — источник снова открывается без действий пользователя.
- [x] **BUG-005** [P2] Файлы из «свалки» показываются как фильм «clip»
  - Что: найден живым e2e-тестом QA-016 2026-11-19. Файлы из неразобранной папки `Downloads/` без года попадают в «Недавно добавленные» как фильм «clip»; такие файлы должны распознаваться по содержимому или уходить в «Личные медиа»/проверку, но не выдумывать фильм.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-016, ADR-0099
  - done when: тест на «свалке» стенда: ни одного фильма с названием-заглушкой; такие файлы — в проверке или в личных медиа.
- [x] **BUG-006** [P2] Белая вертикальная линия на карточке «Продолжить»
  - Что: найден живым e2e-тестом QA-016 2026-11-19. На карточке ряда «Продолжить» через позицию просмотра проходит белая вертикальная линия (скриншот `docs/screenshots/progress/qa-016/continue-row.png`).
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-016
  - done when: golden-тест карточки «Продолжить» без лишней линии на телефоне, компьютере и ТВ.
- [x] **BUG-007** [P1] Тест шины событий pa_core зависает в CI
  - Что: найден в CI 2026-11-19 (PR #295, #296, #293). `clients/flutter/packages/pa_core/test/events_test.dart` (CORE-009) периодически не получает события: «coreEvents receives scan progress…» и «a scan of an unknown source reports an error code» падают по таймауту 30 с, «a saved position is a playback event» — `Expected: true`, в логе «Fail to post message to Dart»; после этого проверка pa_core висит до лимита 45 мин. На main и других ветках тот же тест проходит — гонка: подписка на общий поток `coreEvents()` закрывается или пересоздаётся между тестами в одном процессе, или события публикуются до подписки.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: CORE-009, ADR-0121
  - done when: 30 прогонов `flutter test test/events_test.dart` подряд (и вместе со всеми тестами pa_core) без падений и зависаний; причина гонки в PR; при ошибке тест падает быстро, а не висит.
- [x] **BUG-008** [P2] Долгие потоки ядра (синхронизация, поиск в сети) отписываются только со следующим событием
  - Что: найден при исправлении BUG-007 (2026-11-19). В flutter_rust_bridge 2.13 отмена подписки на поток из Rust замечается только при следующем сообщении, и ядро об отмене не узнаёт: `CoreSync.events`, поиск в сети (`watch`) и другие долгие потоки держат порт и подписку в ядре до следующего события. Для `coreEvents()` это исправлено схемой «id → подписка, close по id» (ADR-0121, дополнение); перенести ту же схему на остальные долгие потоки.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: BUG-007, ADR-0121
  - done when: для каждого долгого потока ядра отмена завершается сразу на «тихом» потоке (тест как «a cancel ends the stream at once, on a quiet bus too»); `sync_test` не нуждается в обходе `unawaited(sub.cancel())`. Сделано: общий реестр долгих потоков `pa-frb/src/streams.rs` — id из `core_stream_next_id`, закрытие `core_stream_close`; синхронные `CoreSync.events_listen`, `CoreDiscovery.watch_listen`, `CoreOffline.watch_listen` и `core_events_listen`; в pa_core их оборачивает `closableStream`, `events()`/`watch()` прежние; поток ядра отпускает подписку не позже 250 мс; тесты отмены на тихом потоке для всех трёх, обход в `sync_test` убран (дополнение к [ADR-0121](adr/0121-core-event-bus-error-codes.md)). `start_watcher` и потоки Twitch заканчиваются своими `stop`/`close`.
- [x] **BUG-009** [P0] Медиа с верной подсказкой не распознаётся само — пользователя заставляют подтверждать вручную
  - Что: отчёт владельца 2026-11-20 на alpha.17, чистая установка через установщик. В «Недавно добавленных» фильмах и сериалах большая часть карточек — с отметкой «?» и без постера («Princess Mononoke 1997», «Millennium Actress 2001», «Steins;Gate 0», «Psycho-Pass», «Darker than Black», «Darling in the Franxx» и др.), хотя предложенный вариант в проверке верный. Это противоречит главной идее простоты: распознавание должно быть автоматическим везде, где это возможно, а вопрос пользователю — только при настоящей неоднозначности. Похоже на слишком строгий порог автопринятия или потерю очков при сравнении: английское или ромадзи-название файла против русского названия TMDB, аниме (сериал, «Анимация») против фильма, год из названия папки.
  - deps: — · size: M · parallel: yes · веха: M10 · ref: UI-043, ADR-0099
  - done when: на наборе названий из отчёта (английские, ромадзи, с годом и без, аниме-фильмы и аниме-сериалы) верный вариант принимается автоматически; в проверку попадает только настоящая неоднозначность (два близких кандидата, нет совпадения); уже открытые подсказки с той же высокой уверенностью принимаются при следующем сканировании без действий пользователя; регрессионный тест на корпус и доля автопринятия до/после в PR; ложных совпадений на корпусе не прибавилось.
- [x] **BUG-010** [P1] База аниме не обновляется: сжатый выпуск читается как текст
  - Что: живой прогон QA-016 на Linux 2026-11-20 (`20261120-115534`, `20261120-120714`; в журнале — во всех прогонах дня и в 39 из 40 прогонов в `runs/` с 2026-11-19). При запуске в журнале `Anime database update failed: Instance of 'LibraryError'` — ни кода, ни причины. Повтор: Настройки → «Показать расширенные» → Метаданные → «База аниме» → «Проверить сейчас»: снизу «Не удалось обновить, используется текущая база», строка остаётся «На устройстве пока нет базы: она появится с первым обновлением» ([скриншот](screenshots/progress/qa-live-2026-11-20/anime-db-check-failed.png)). Сеть ни при чём: из контейнера раннера тот же GitHub API и выпуск `anime-offline-database.jsonl.zst` отдаются (200, ~6 МБ), а `Updater::refresh_offline_db` из `pa-anime-mappings` с клиентом на curl устанавливает базу (`Updated { entries: 38452 }`). Причина по коду: `pa_catalog::anime_order::Client::get` берёт `HttpTransport::get`, а тот читает тело через `read_to_string` (`pa-metadata/src/http.rs`), и двоичный zstd не проходит как UTF-8. Итог: обновления базы аниме не доходят ни до одного устройства (релиз навсегда остаётся со встроенной базой, сборка без встроенной — без распознавания аниме), а сообщение обещает «текущую базу», которой нет. Ожидалось: «Проверить сейчас» скачивает и ставит выпуск, ошибка в журнале — с кодом и текстом.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: META-030, QA-016
  - done when: обновление через настоящий `UreqTransport` скачивает и ставит `.zst` (тест с локальным HTTP-сервером, отдающим двоичный выпуск); журнал пишет код и сообщение `LibraryError`; без базы на устройстве текст неудачи не говорит про «текущую базу»; в живом прогоне после «Проверить сейчас» у «Базы аниме» виден тег выпуска. Сделано: загрузка `Client` в `pa-catalog` идёт через `HttpTransport::get_bytes` (байты, лимит 64 МиБ, как `MAX_ASSET_BYTES`), а не через текстовый `get`; тест `pa-catalog/tests/anime_db_download.rs` с локальным HTTP-сервером (ответ API, редирект на «CDN», двоичный `.zst`) ставит базу через настоящий `UreqTransport`; журнал пишет `код: сообщение` (`errorDetailOf`); без базы на устройстве — «Не удалось скачать базу аниме, попробуйте позже» (ru/en, виджет-тест). Живой прогон «Проверить сейчас» — не проверен.
- [x] **BUG-011** [P1] Фильм с единственным верным кандидатом «Название: подзаголовок» не распознаётся сам
  - Что: живой прогон QA-016 на Linux 2026-11-20 с ключом TMDB (`20261120-114508`, повторилось в `20261120-115534`, `20261120-120714`; main уже с BUG-009). Файл `Movies/Агент 327 (2017)/Агент 327 (2017).mkv` уходит в проверку «Без совпадения», хотя единственная подсказка на странице — верная «Агент 327: Операция «Парикмахерская»» (2017) ([скриншот](screenshots/progress/qa-live-2026-11-20/agent-327-not-recognised.png)); одно нажатие на неё принимает фильм (TMDB 457784). Название из файла совпадает с частью до двоеточия, год совпадает, других кандидатов нет. Ожидалось: принять само, как и требует BUG-009 («вопрос — только при настоящей неоднозначности»).
  - deps: — · size: S · parallel: yes · веха: M10 · ref: BUG-009, META-034, ADR-0099
  - done when: «Название (год)» против кандидата «Название: подзаголовок» того же года принимается само, если других близких кандидатов нет; случай в регрессионном корпусе распознавания, ложных совпадений на корпусе не прибавилось. Сделано: уровень совпадения `head` индекса названий — название до подзаголовка (`:`, ` - `, ` — `…) с точно тем же годом решается само, без года или с другим годом — подсказка «Проверьте»; общая голова у двух работ одного года — ничья; `scorer_v3` ([ADR-0143](adr/0143-head-title-match.md)); случаи в `auto_recognition.rs` и `recognition-eval/corpus/regression/bug-011.jsonl`.
- [x] **BUG-012** [P2] Строка «… стоит проверить» на главной и счётчик проверки в настройках не обновляются после распознавания
  - Что: живой прогон QA-016 на Linux 2026-11-20 (`20261120-114508`, `20261120-115534`, `20261120-120714`). После первого сканирования без ключа на главной «2 сериала стоит проверить». Затем распознавание TMDB добавляет в проверку ещё 5 фильмов (в «На проверку» 7 записей: 3 «Проверьте», 4 «Без совпадения» — [скриншот](screenshots/progress/qa-live-2026-11-20/review-inbox-7.png)), но главная до конца прогона пишет «2 сериала стоит проверить» ([скриншот](screenshots/progress/qa-live-2026-11-20/home-review-line-stale.png)), а строка распознавания в Настройках — «Проверить: 0, без совпадения: 2»; верные «Проверить: 3, без совпадения: 4» появляются только после ухода со страницы настроек и возврата. Ожидалось: число и вид («7 названий») меняются сразу после распознавания.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: UI-043, META-034
  - done when: виджет-тест: запись, добавленная в проверку прогоном метаданных, сразу меняет строку на главной и счётчик в настройках; в живом прогоне после распознавания строка на главной совпадает с числом записей в «На проверку». Сделано: `RustReviewInbox.changes` теперь несёт и сигнал изменений библиотеки (`RustLibrary.dataChanges`: скан, прогон метаданных, решение, другое устройство), поэтому строка «… стоит проверить» на главной и счётчик «На проверку» в настройках перечитываются сразу после распознавания. Тесты — `app/test/live_run_ui_fixes_test.dart` (BUG-012), `pa_library/test/review_inbox_test.dart`; живой прогон — в вечернем проходе.
- [x] **BUG-013** [P2] «Источники» показывают сырую английскую ошибку хранилища ключей
  - Что: живой прогон QA-016 на Linux без Secret Service (`20261120-114508`, `20261120-115534`). Настройки → Медиатека и источники → «Управление источниками»: в плашке «Пароли хранятся в зашифрованном файле, потому что системное хранилище ключей недоступно: OS keychain: no secret storage is available: zbus error: Failed to connect to address `unix:path=…/bus`: No such file or directory (os error 2)» ([скриншот](screenshots/progress/qa-live-2026-11-20/sources-raw-keychain-error.png)). Верхняя плашка того же приложения говорит то же простыми словами. Ожидалось (UI-044): понятный русский текст, технические подробности — только под «Подробнее»; путь и текст D-Bus — не в основной строке.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: UI-044, CORE-007
  - done when: виджет-тест экрана «Источники» без хранилища ключей: в основной строке нет текста ошибки ядра, он есть под «Подробнее»; то же на ru и en. Сделано: плашка «Источников» говорит простыми словами (ru/en), почему пароли в зашифрованном файле и что сделать — включить или разблокировать хранилище ключей и перезапустить приложение; сообщение ядра (D-Bus, путь) — только под «Подробнее» (`ErrorDetails` из UI-044). Тест — `app/test/live_run_ui_fixes_test.dart` (BUG-013, ru и en).
- [x] **BUG-014** [P2] Серии нераспознанного сериала подписаны по-английски «Episode N»
  - Что: живой прогон QA-016 на Linux 2026-11-20 (`20261120-114508`, тексты экранов в `texts/page-shows-*.txt`). У сериалов без совпадения («Kaijuu Test», «Test Hoshi») в русском интерфейсе серии называются «Episode 13», «Episode 14», «Episode 1»…; у распознанных — названия из TMDB («Эпизод 1», «Падение»). Подпись берётся из `pa_library/lib/src/rust_library.dart` (`'Episode ${i.episode}'`) мимо локализации. Ожидалось: «Серия 13» на русском (или без названия, раз «С2 · Э13» уже есть).
  - deps: — · size: S · parallel: yes · веха: M10 · ref: UI-020
  - done when: подпись серии без названия берётся из l10n (ru и en); тест страницы сериала без совпадения на русском — без «Episode». Сделано: подпись серии без названия берётся из l10n (`showEpisodeUntitled`: «Серия N» / «Episode N») через `UntitledEpisode.title` в `pa_library`, который приложение задаёт из текущего языка; адаптер ядра больше не пишет «Episode» сам. Тесты — `app/test/live_run_ui_fixes_test.dart` (BUG-014), `pa_library/test/rust_library_test.dart`.
- [x] **BUG-015** [P2] При перемотке в плеере падает построение семантики (`Null check operator` в `_updateSemanticsNodeGeometry`)
  - Что: живой прогон QA-016 на Linux 2026-11-20: в каждом прогоне дня (debug и profile, `20261120-114219` … `20261120-120714`) и в прогонах 2026-11-19 — дважды за шаг «seek» (клавиша перемотки и переход на 3:00) исключение `Null check operator used on a null value` в `_RenderObjectSemantics._updateSemanticsNodeGeometry` (`PipelineOwner.flushSemantics`). На Linux мост доступности GTK включён всегда, так что дерево семантики плеера в этот кадр не обновляется у всех, а у пользователей экранного чтеца (Orca) плеер может «молчать». Какой виджет плеера (вероятно, оверлей перемотки или превью) даёт узел без геометрии — не выяснено.
  - Windows (QA-017, 2026-11-21, alpha.19): то же исключение уже при открытии плеера (2 отчёта о сбое на каждое открытие фильма), а не только при перемотке. Семантику включает любое средство доступности (Экранный диктор, `tools/qa/windows/kq.ps1`), так что пользователи диктора тоже его получают.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: UI-013, UI-021
  - done when: виджет-тест плеера с включённой семантикой (`ensureSemantics`): перемотка клавишей и переход по времени без исключений; в журнале живого прогона нет `Null check operator`. Сделано: причина — ошибка Flutter 3.50 ([flutter/flutter#195316](https://github.com/flutter/flutter/issues/195316), исправлена в master коммитом 1c858ec59d, в стабильном 3.50.1 её ещё нет): `PipelineOwner.flushSemantics` берёт устаревший кэш «ближайший предок с чистой геометрией» и строит узел без геометрии. Срабатывает, когда меняется страница, которая построена, но скрыта из дерева семантики: неактивный раздел оболочки (`IndexedStack`) и оболочка под полноэкранным плеером — в живом прогоне это была главная (герой, ряды), а толчком — плашки над навигатором во время воспроизведения (с BUG-016 они под плеером не меняются, поэтому на текущем main живой прогон уже чистый). Воспроизведено в живом прогоне на коммите до BUG-016 с отладочной сборкой Flutter (4 из 4 прогонов). Обход до обновления Flutter: `app/lib/widgets/hidden_semantics.dart` (`HiddenSemantics`) сбрасывает кэши семантики скрытой страницы, когда раздел становится неактивным или оболочка уходит под плеер (`TickerMode` выключен); при показе Flutter строит её семантику заново. Тест `app/test/hidden_semantics_test.dart` (без обхода падает тем же `Null check operator`); живой прогон с исправлением — без ошибки.
- [x] **BUG-016** [P2] Плашка о хранилище ключей остаётся поверх видео в плеере
  - Что: живой прогон QA-016 на Linux без Secret Service (все прогоны 2026-11-20, например `20261120-113959`, `08-after-seek.png`). Плашка «Kinolune хранит пароли и токены в зашифрованном файле…» с кнопкой «Понятно» висит над всем приложением и в полноэкранном плеере закрывает верх кадра ([скриншот](screenshots/progress/qa-live-2026-11-20/player-keychain-banner.png)). Ожидалось: в плеере плашки нет (или она уходит вместе с интерфейсом плеера), видео целиком.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: CORE-007, UI-013
  - done when: виджет-тест: при открытом плеере плашка хранилища ключей не показывается поверх видео, после закрытия плеера — снова на месте, если её не закрыли. Сделано: пока открыт видеоплеер (`PlayerScreen.anyOpen`), верхние плашки (хранилище ключей, libmpv, обновление) и карточки уведомлений UI-026 не показываются и не истекают — ждут закрытия плеера; после закрытия плашка снова на месте, если её не закрыли. Тест — `app/test/live_run_ui_fixes_test.dart` (BUG-016).
- [x] **BUG-017** [P2] `tools/qa/e2e/run.sh` не собирает приложение в свежем клоне: нет шрифтов Inter
  - Что: живой прогон QA-016 2026-11-20 (`20261120-113939`): в новом клоне репозитория `run.sh` падает на сборке — `Error: unable to locate asset entry in pubspec.yaml: "fonts/InterVariable.ttf"`, отчёт пустой. Шрифты в git не лежат (`design/fonts/README.md`), их надо скачать `node design/scripts/fonts-fetch.mjs`, а `run.sh` этого не делает и в README e2e об этом не сказано. После скачивания шрифтов прогон идёт.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-016, DSN-005
  - done when: `run.sh` в свежем клоне сам скачивает шрифты (или сразу останавливается с понятным сообщением, что делать); проверено на новом клоне. Сделано: `run.sh` до стенда и сборки скачивает Inter `node design/scripts/fonts-fetch.mjs`, без Node.js или при ошибке скачивания сразу останавливается с подсказкой; в README e2e — раздел о шрифтах; проверено на свежем клоне на сервере сборки (без Node.js — понятная остановка, с Node.js — шрифты на месте, повторно не качаются).

- [x] **BUG-018** [P0] Папка SMB сканируется, но медиатека пуста: одна паника на имени файла рушит весь скан
  - Что: отчёт владельца 2026-11-21 на Windows. SMB-папка загрузок на домашнем сервере (83 папки, 1021 файл): скан находит все файлы, но «Фильмы» и «Главная» пусты — «Актуально · 0 файлов», «Ждёт распознавания: 1021»; так при добавлении, при ручном скане и после перезапуска. Причина (логи диагностики): `pa_vfs_http::is_strm` резал `str` по байту `len - 5`, и на имени с не-ASCII буквой прямо перед 4-буквенным расширением (`…Фильм.mkv`) падал с паникой `not a char boundary`; паника в потоке probe прерывала весь конвейер до отпечатков и распознавания, поэтому ни один файл источника не доходил до медиатеки, а каждый новый скан падал там же. В папке владельца таких имён было 6 из 1021. Тесты не ловили: без FFmpeg шаг probe пропускается. Попутно: паника в бэкенде при листинге вешала обход папок навсегда (счётчик активных потоков не уменьшался), поток автопроверки умирал от паники, а приложение показывало упавший скан как «Актуально · 0 файлов».
  - deps: — · size: S · parallel: yes · веха: M10 · ref: LIB-006, LIB-018, LIB-023, CORE-016
  - done when: имена с любыми UTF-8 буквами перед расширением сканируются и распознаются; ошибка (паника) на одном файле стоит только этого файла (probe, отпечатки), на одном источнике — только этого источника (ошибка источника, скан идёт дальше), обход папок не зависает, поток автопроверки живёт; скан, оборвавшийся без итогового обновления, показывается как ошибка, а не «Актуально · 0 файлов»; регрессионные тесты с настоящим FFmpeg воспроизводят исходную панику на старом коде; прогон на структуре папки владельца (1021 путь, локальные пустые файлы) — 1021 файл распознан. Сделано: `is_strm` сравнивает байты; `pa-catalog/src/guard.rs` (`per_file`, `per_source`) в probe, отпечатках, `Catalog::scan` (код ошибки `internal`) и watcher; `catch_unwind` в `pa-scanner/src/walk.rs` и в мосте `pa-frb` (`scan`); `rust_library.dart` — поток без `Done` = ошибка. Тесты: `pa-vfs-http` (`is_strm` на кириллице и CJK), `pa-catalog/tests/probe.rs::non_ascii_names_are_probed_and_recognized`, `tests/connect.rs::a_bug_on_one_source_does_not_cost_the_library`, `probe::tests::a_panic_on_one_file_costs_only_that_file`, `guard::tests`.

- [x] **BUG-019** [P0] На странице сериала не добраться до серий: длинный сезон уходит за край экрана
  - Что: отчёт владельца 2026-11-24: «не дает нормально смотреть сериалы: когда открываешь сериал, пролистать серии не даёт — если серий много, они выходят за рамки экрана и до них не добраться». Причина: на компьютере и ТВ серии сезона шли одним горизонтальным рядом (`ListView` фиксированной высоты внутри вертикальной страницы, без полосы прокрутки); колесо мыши крутит страницу по вертикали, а перетаскивать ряд мышью Flutter на компьютере не даёт, так что карточки правее края окна были недостижимы. На телефоне все серии строились разом `Column` — долго на сезонах в сотни серий.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: UI-010, UI-037, UI-049
  - done when: на телефоне, планшете, компьютере (колесо, тачпад, полоса прокрутки, клавиши) и ТВ (D-pad) страница сериала прокручивается до последней серии сезона в 200+ серий, её можно открыть; фокус пульта переходит в серии и держит выбранную в кадре; серии строятся лениво (сезоны в 1000+ серий); последняя вкладка сезона из десятков достижима. Сделано: серии — часть прокрутки самой страницы: на телефоне `SliverList` широких карточек, на компьютере и ТВ — `SliverGrid` карточек 16:9 (число колонок по ширине окна) вместо горизонтального ряда (колонок столько, чтобы карточка была не шире 320/300 px); строятся по мере прокрутки, экран вперёд — заранее (`scrollCacheExtent`); вкладки сезонов по-прежнему переносятся (`Wrap`). Тесты `test/show_detail_scroll_test.dart`: 200 серий на телефоне, планшете, компьютере и ТВ — последняя прокручивается в кадр и открывает плеер, колесо мыши доходит до неё, D-pad доводит фокус до неё и держит в кадре, 30-я вкладка сезона достижима и открывает свои серии; на старом коде тесты компьютера, ТВ и колеса падают. [Скриншоты](screenshots/progress/bug-019/).

- [x] **BUG-020** [P1] Пробел или «Воспроизвести» в конце серии запускает ту же серию заново вместо следующей
  - Что: живой прогон QA-017 на Windows 2026-11-21 (alpha.19, `20261121-124225`, повторилось в `20261121-122301`). Сериал «Пионер Один», С1·Э3: перемотать к концу, дождаться карточки «Далее: С1·Э4, начнётся через 8 с»; серия доиграла — нажать Пробел. Получилось: заново играет С1·Э3 с 0:01, карточка «Далее» пропала; Э3 отмечена просмотренной, но страница сериала предлагает «Продолжить С1 · Э3». Без нажатий «Далее» сам переходит к Э4. Ожидалось: Пробел в конце серии ставит паузу или запускает следующую серию; сериал продолжается со следующей.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-017, PLAY-005, UI-013
  - done when: в конце серии с карточкой «Далее» Пробел и «Воспроизвести» не перезапускают текущую серию; «Продолжить» сериала указывает на следующую серию; тест плеера на этот случай. Сделано: в плеере Пробел, кнопка «Воспроизвести», медиаклавиша Play, OK пульта и команда экрана блокировки в конце серии запускают следующую серию (с карточкой «Далее» и после «Отмена»); после последней серии ничего не делают; заново с начала играет только видео без цепочки «Далее» (фильм, файл вне медиатеки) — значит, позиция у начала поверх досмотренной серии больше не пишется. «Продолжить» сериала (`showContinueTarget` в pa_library) после просмотренной серии ведёт к следующей, даже если поверх записалась маленькая позиция (как и ряд «Продолжить» ядра, где просмотренное не бывает «в процессе»). Тесты: `pa_player` `playback_session_test` (Пробел, кнопка, Play, OK; после «Отмена»; последняя серия; фильм), `pa_library` `playback_session_test` (`showContinueTarget`), ядро `pa-library` `tests/progress.rs` (Up Next после случайной позиции).

- [x] **BUG-021** [P2] Фильм из нескольких частей показывает длительность только первой части
  - Что: живой прогон QA-017 на Windows 2026-11-21. `Movies/Charge (2022)/Charge (2022) - part1.mkv` и `part2.mkv` по 2 мин: на главной и на странице фильма «2022 · 2 мин», в «Технической информации» «Длительность 2 мин»; плеер играет обе части (0:04 / -3:55).
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-017, LIB-020
  - done when: длительность фильма из частей — сумма частей на главной, странице и в технической информации; тест на группу частей. Сделано: в `pa-catalog` одно SQL-выражение `play_duration!` — длительность файла = сумма присутствующих частей той же группы, что играет `play_parts` (LIB-020: `part1`/`part2`, `cd1`/`cd2`, VOB DVD, клипы плейлиста Blu-ray), иначе своя; им читаются карточки фильмов и серий, элемент по id, версии, «Техническая информация» и сортировка медиатеки по длительности; длительность из плеера (вся шкала частей) больше не записывается в непроверенную часть, чтобы не сложиться дважды; прогресс больше не пересчитывается на длительность первой части (позиция 3:00 из 4:00 не превращается в 1:30 из 2:00), «Продолжить просмотр» и «осталось N мин» верны; одиночные файлы, версии LIB-010 и дополнительные материалы не суммируются, недостающая или непроверенная часть в сумму не входит; регрессионный тест — Rust `pa-catalog/tests/part_durations.rs` (сумма частей, сортировка, прогресс, непроверенная часть); виджет-тест `multipart_duration_test.dart` проверяет только, что приложение показывает длительность ядра на главной, странице, в технической информации и «осталось N мин» (код приложения не менялся).

- [x] **BUG-022** [P2] Windows: пути со смешанными разделителями
  - Что: живой прогон QA-017 на Windows 2026-11-21. Источник — локальная папка `C:\…\library`. В «Технической информации» и в заголовке плеера: `C:/Users/…/library\Movies/Charge (2022)/Charge (2022) - part1.mkv`; «Папка загрузок» в настройках: `C:\Users\…\Kinolune/downloads/offline`; источник в настройках — `C:/Users/…`. Корень хранится с `/`, дальше склеивается с `\` и снова `/`.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-017, LIB-018
  - done when: на Windows пути показываются в одном виде (`\`), склейка — через `Path`; unit-тест на путь файла и папки загрузок. Сделано: `pa_vfs::host` — корень из `file://` и `LocalFs` получают родные разделители, файл под корнем и копии офлайн склеиваются по одному имени (`join_relative`); папка загрузок нормализуется при записи и чтении (старые данные не мигрируются — Windows сравнивает пути по компонентам, библиотека продолжает находить файлы); в приложении один помощник `displayLocalPath`/`joinLocalPath` (`package:path`), папка загрузок по умолчанию — через `p.join`; сетевые адреса не меняются; тесты Rust (строковые на любой ОС и `cfg(windows)` в pa-vfs) и Dart с `p.windows`.

- [x] **BUG-023** [P2] Фильм с точным оригинальным названием уходит на проверку: имя файла сравнивается с русским переводом
  - Что: живой прогон QA-017 на Windows 2026-11-21, интерфейс на русском. `Movies/Plan 9 from Outer Space (1959).mkv` — «На проверку»: «уверенность 75 % · название совпало на 75 % · в файле 1959 год, у кандидата 1957». Имя файла совпадает с оригинальным названием TMDB; 75 % — сравнение с «План 9 из открытого космоса». Год расходится из-за даты премьеры (1957, широкий прокат 1959).
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-017, BUG-009, BUG-011, META-033
  - done when: название из файла сравнивается и с оригинальным, и с переведённым названием (берётся лучшее); расхождение года на 1–2 при точном названии не отправляет на проверку единственного кандидата; тест на корпус. Сделано: причина — не перевод (индекс названий и так берёт лучшее из оригинального, переведённого и альтернативных названий, совпадение было точным с `Plan 9 from Outer Space`), а штраф ремейка ×0,8 в `rank_all` (`pa-catalog`) за год, отличающийся больше чем на 1, поверх штрафа индекса за год: 0,94 → 0,75, и «название совпало на 75 %» в причине проверки уже включало этот штраф. Теперь расхождение на 2 года не считается ремейком, если название точное (exact/loose/compact) и других кандидатов с таким названием нет — 0,94, `auto`; ремейк с тем же названием, расхождение 3+ и частичное название по-прежнему уходят на проверку. Тесты `core/crates/pa-catalog/tests/original_title_year_gap.rs`: ru и uk ответы TMDB, ромадзи и английское название аниме из альтернативных названий, ремейк `Dune (1986)`, разрыв 3 года, часть названия. Замер `pa-eval` (матчер TMDB, корпус v0, train + dev и test, западное подмножество 0.75/0.92 и все типы 0.92) — отчёты побайтно те же: в синтетическом каталоге нет фильмов с точным названием и разрывом года в 2.

- [x] **BUG-024** [P2] Диагностический отчёт на Windows: версия без номера сборки, пустой config.txt, не сказано, куда сохранён
  - Что: живой прогон QA-017 на Windows 2026-11-21. Настройки → расширенные → Диагностика → «Экспортировать диагностический отчёт»: окно «Отчёт сохранён» без пути и кнопки «Открыть папку» (файл в «Загрузках», время в имени — UTC: `kinolune-diagnostics-20261121-103837.zip` при местном 12:38); `versions.txt`: `app: 0.1.0 (full)` вместо 0.1.0-alpha.19+50, `platform_version: "Windows 10 Pro" … (Build 26200)` на Windows 11; `config.txt` — 0 байт, хотя `README.txt` отчёта обещает настройки без секретов. Личных данных в архиве нет.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-017, CORE-016, UI-017
  - done when: окно говорит, где файл, и даёт открыть папку; в отчёте полная версия сборки и верное имя Windows; `config.txt` с настройками без секретов; тест экспорта. Сделано: окно «Отчёт сохранён» показывает «Папка» (с разделителями системы) и «Файл» и кнопку «Открыть папку» — Windows `explorer /select`, macOS `open -R` (файл выделен), Linux `xdg-open` папки; на Android та же кнопка — «Поделиться» (системное меню с копией из «Загрузок», `DiagnosticsBridge.share`). Время в имени файла — местное, часовой пояс — в `versions.txt` (`time_zone`). Версия приложения — `kBuildVersion` (`KINOLUNE_VERSION` + `+KINOLUNE_BUILD_NUMBER`, номер сборки релизный workflow теперь передаёт в Dart): одна строка в «О программе», «Состоянии», настройках и отчёте. `platform_version` — понятное имя системы (`friendlyOsVersion`: Windows 11 при сборке ≥ 22000, Windows Server не трогается; macOS; Linux — дистрибутив из os-release и ядро), сырая строка — `platform_version_raw`; то же имя на экране «Состояние». `config.txt` пустой был потому, что попадали только изменённые настройки: теперь все ключи списка (неизменённые — `(default)`), список расширен, ключи с признаками секрета не уходят из приложения (`diagnosticsSecretKey`), значения ядро по-прежнему редактирует. Тесты: `test/diagnostics_test.dart` (диалог: папка, файл, «Открыть папку» и «Поделиться»; имя по местному времени; имена Windows 10/11/Server, macOS, Linux; в config все настройки и ни одного токена, PIN, профиля, истории поиска), `core/crates/pa-log/tests/report.rs` (zip: полная версия, имя Windows 11, config.txt с настройками, секреты вырезаны). Живая проверка на Windows — за владельцем.

- [x] **BUG-025** [P2] Нажатие на уже выбранный раздел в левой панели не возвращает к списку раздела
  - Что: живой прогон QA-017 на Windows 2026-11-21. Фильмы → карточка фильма → «Фильмы» в левой панели: остаётся страница фильма. Ожидалось (как в других медиаплеерах): повторное нажатие на раздел возвращает к его началу.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-017, UI-022
  - done when: нажатие на выбранный раздел возвращает к корню раздела (и прокручивает вверх, если уже в корне); widget-тест. Сделано: повторный выбор раздела в оболочке (`AppShellState._reselect`, `lib/shell/app_shell.dart`) — один путь для бокового меню, узкой панели, нижних вкладок телефона (в т. ч. «Библиотека»), верхнего меню ТВ и меню macOS, мышью, касанием и Enter / Пробел / OK: есть вложенные страницы → навигатор раздела закрывает их до корня, а фокус, если пункт меню активирован с клавиатуры или пульта, остаётся на нём (раньше уходил в страницу, и следующее нажатие не доходило до меню); уже в корне → главная вертикальная прокрутка страницы (самая большая видимая, скрытые вкладки пропускаются) плавно уезжает вверх, при «Убрать анимацию» — сразу. Стеки других разделов, корневой навигатор (плеер, диалоги) и ссылки `kinolune://` не затрагиваются. Тесты `test/section_reselect_test.dart`: десктоп (мышь: закрытие страницы фильма и прокрутка вверх; Enter и Пробел), стеки других разделов сохраняются, узкая панель, телефон («Библиотека»: закрытие и прокрутка), ТВ (OK и Enter). Закрытие страницы по нажатию мышью в widget-тестах работало и до исправления (`popUntil` при повторном выборе есть с R01-APP), так что этот тест охраняет поведение, а не воспроизводит отказ на Windows; новое здесь — прокрутка вверх в корне и удержание фокуса на пункте меню. Сам отказ на Windows не воспроизведён и вынесен в BUG-027.

- [ ] **BUG-027** [P2] Windows: клик по выбранному разделу не закрыл страницу фильма (BUG-025 не воспроизведена)
  - Что: в живом прогоне QA-017 на Windows 2026-11-21 (alpha.19, клик скриптом `tools/qa/windows/kq.ps1`) «Фильмы» → карточка фильма → «Фильмы» в боковом меню оставило страницу фильма. Повторный выбор раздела уже тогда закрывал вложенные страницы (`popUntil` в `AppShellState.select`), и в widget-тесте нажатие мышью работает и на старом коде, так что причина не найдена. Версии: клик не дошёл до окна (в журнале прогона отмечено, что клик мышью иногда не доходит, пока окно не стало активным); `kq click` попал не в тот элемент; страница открылась не на навигаторе раздела.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: BUG-025, QA-017
  - done when: сценарий «Фильмы → карточка → „Фильмы“» повторён на release-сборке Windows настоящей мышью и через `kq click` (с журналом `kq` о способе клика). Воспроизвелось → причина найдена и исправлена, есть тест, который падает на старом коде. Не воспроизвелось → итог прогона записан здесь и в `docs/qa/test-catalog.md` (NAV-07, Windows). Промежуточно (2026-12-03): в widget-тестах `test/section_reselect_test.dart` проверены остальные пути клика, которыми он доходит до пункта меню на Windows, — настоящая мышь (`PointerDeviceKind.mouse`, сначала наведение со страницы), двойной клик, клик, пока фокус клавиатуры внутри страницы фильма, и действие по умолчанию MSAA / UI Automation (им пользуются `kq act`, `kq click` при промахе и Экранный диктор; в тесте — semantics tap). Все закрывают страницу фильма и на текущем коде, то есть в коде оболочки причина не найдена; остаются версии среды (клик не дошёл до неактивного окна, `kq` выбрал не тот элемент) — их закрывает только прогон на Windows.

- [x] **BUG-026** [P0] Twitch: прямой эфир и запись открываются серым экраном, помогает только перезапуск
  - Что: сообщение владельца 2026-11-24, релиз 0.1.0-alpha.20 на macOS (возможно, и на других платформах): открытие прямого эфира или записи (VOD) Twitch показывает сплошной серый экран — release-сборка Flutter рисует ErrorWidget вместо экрана из-за исключения при построении/раскладке; вернуться можно только перезапуском приложения. Подозрения: изменения alpha.20 в пути Twitch (TWI-029, TWI-030, TWI-022, TWI-025, TWI-023, MUS-005/ADR-0153, PLAY-012, BUG-012/016).
  - deps: — · size: M · parallel: yes · веха: M10 · ref: сообщение владельца 2026-11-24, alpha.20 macOS
  - done when: найдена и исправлена причина; widget-тесты открывают live и VOD Twitch на macOS (и Windows/Linux) без исключений; экран Twitch-плеера обёрнут в границу ошибок — вместо серого окна читаемая ошибка с «Повторить» и «Назад» (ru/en/uk), исключение пишется в журнал. Сделано: причина — `setBackgroundColor` у webview_flutter_wkwebview на macOS синхронно бросает `UnimplementedError` (у WKWebView на macOS нет фона и opaque), экран встроенного плеера Twitch падал в initState, а с TWI-029 он открывается на корневом навигаторе поверх всего окна — серый ErrorWidget без выхода. Фон на macOS не задаётся, каждый вызов настройки web view обёрнут (ошибка — в журнал); маршруты нативного плеера, встроенного плеера и мультипросмотра обёрнуты в `ErrorBoundary` (`lib/widgets/error_boundary.dart`, «Повторить»/«Назад», ru/en/uk); тесты `test/twitch_gray_screen_test.dart` (настоящая поверхность web view на поддельной платформе, бросающей как macOS, — до исправления падал; live и VOD на macOS/Windows/Linux через оба пути; граница ошибок).

- [x] **BUG-028** [P0] Linux: прямой эфир Twitch открывается чёрным экраном, видео не идёт
  - Что: сообщение владельца 2026-11-25, релизы 0.1.0-alpha.20 и alpha.21 на Linux (Ubuntu, GNOME, установка через apt): открытие прямого эфира Twitch (например, канала Dariya_Willis) показывает экран встроенного плеера — верхняя панель с «←», именем канала, полноэкранным режимом и «Открыть на Twitch», — но вся область плеера остаётся чёрной, ничего не воспроизводится. Путь — встроенный плеер Twitch в системном WebKitGTK (TWI-029, ADR-0144; удалённая настройка `player: embed`).
  - deps: — · size: M · parallel: yes · веха: M10 · ref: сообщение владельца 2026-11-25, alpha.21 Linux
  - done when: найдена и исправлена причина; регрессионный тест (настройка встроенного плеера на Linux и/или сборка HTML/адреса/`parent`); на Linux-сборке под Xvfb настоящий прямой эфир Twitch и запись (VOD) показывают кадры видео, снимок экрана — в `docs/screenshots/progress/bug-028/`; путь Windows проверен на ту же причину. Сделано: причина — Flutter 3.50 на Wayland рисует FlView в собственную `wl_subsurface` (`FlViewRendererSubsurface`), которую композитор кладёт поверх поверхности окна, поэтому WebKitGTK, лежавший в `GtkOverlay` над FlView (TWI-029), оставался под кадром Flutter — чёрная заглушка вместо плеера на GNOME/KDE; на X11 (и в проверке TWI-029 под Xvfb) этого нет, что подтвердил запуск владельца с `GDK_BACKEND=x11`. Исправление нативное для Wayland (`linux/runner/twitch_webview.cc`): веб-вид живёт в `GTK_WINDOW_POPUP` без фокуса, транзиентном к окну, который GTK 3 отображает как свою subsurface окна поверх Flutter; позиция — по прямоугольнику от Dart в координатах поверхности окна, следует за окном, полным экраном и диалогами (прячется под ними); кнопка полного экрана самого плеера Twitch на Wayland переключает полноэкранный режим окна; X11 оставлен на `GtkOverlay`; `KINOLUNE_TWITCH_WEBKIT_LAYER=overlay|subsurface` — ручной выбор. Добавлена ссылка `kinolune://twitch/live/<login>` (эфир без входа в Twitch, как ссылка VOD). Проверено вживую на сервере: alpha.21 под Wayland (sway) — чёрный экран воспроизведён; новая сборка под Wayland — эфир pgl_cs2 и VOD идут (кадры меняются), «Открыть на Twitch» прячет плеер и возвращает, F/Escape/кнопка плеера — полный экран и обратно, «Назад» закрывает WebKit; под X11 (Xvfb) эфир идёт. Тесты: `test/twitch_embed_test.dart` (сообщение `fullscreen` раннера отдаёт виду всё окно и обратно; страж Wayland-пути в C++), `test/app_links_test.dart` (ссылка эфира). Windows (WebView2 в текстуре Flutter через `webview_windows`, не нативный слой) этой причины не имеет — по коду.

- [ ] **BUG-029** [P1] Linux: встроенный плеер Twitch после рекламной паузы падает с «There was a network error… (Error #2000)»
  - Что: сообщение владельца 2026-11-26, релиз 0.1.0-alpha.22 (.deb, full) на Ubuntu GNOME Wayland, путь — официальный embed Twitch в системном WebKitGTK (TWI-029, BUG-028; подповерхность Wayland). Эфир (любой канал, например thetremba) начинает играть, затем начинается реклама, и сразу после неё плеер показывает «There was a network error. Please try again. (Error #2000)»; «Click Here to Reload Player» не помогает, помогает только повторное открытие эфира, и так каждый раз. Найдено на машине владельца (журнал `journalctl --user`, только чтение): в момент отказа процесс `WebKitWebProcess` пишет `Too many open files` (GStreamer не открывает плагины и сокеты PulseAudio/PipeWire, `GLib-ERROR … Creating pipes for GWakeup`, `WebLoaderStrategy::internallyFailedLoadTimerFired`); у процесса приложения, запущенного из GNOME, мягкий лимит `RLIMIT_NOFILE` 1024 (жёсткий 524288), веб-процессы WebKit наследуют его. В Docker-прогонах BUG-028 лимит по умолчанию выше, поэтому там отказ не виден. WebKitGTK 2.52.6, GStreamer 1.28.2 с `gstreamer1.0-libav` и `plugins-bad` у владельца установлены — пакеты не причина. Кандидаты: (1) главный — исчерпание дескрипторов веб-процессом при смене потока на рекламную вставку (SSAI: новый конвейер MSE/декодеров на каждую паузу, утечка дескрипторов в WebKit/GStreamer) при лимите 1024; исправление — поднять мягкий лимит до жёсткого в `linux/runner/main.cc` до создания веб-вида (как делают Firefox и Chromium; номера дескрипторов процесса приложения не растут, `select()` не задет), проверить прогоном с `--ulimit nofile=1024:524288`; (2) смена кодека/разрешения на стыке рекламы (MSE `changeType`, другой профиль H.264/AAC) в GStreamer WebKit; (3) запросы рекламного сегмента/usher с источника `parent` (GitHub Pages), который Twitch не принимает. Кроме исправления: экран embed при ошибке плеера предлагает «Открыть в нашем плеере» (если нативный путь разрешён) или «Открыть на Twitch». Отложено владельцем 2026-11-26: сначала новые функции.
  - deps: — · size: M · parallel: yes · веха: M10 · ref: сообщение владельца 2026-11-26, alpha.22 Linux, BUG-028, TWI-029
  - done when: причина подтверждена прогоном (release-подобная Linux-сборка, Wayland — sway в Xvfb — и X11, лимит `nofile` 1024, настоящий эфир с рекламой, консоль и сеть WebKit через `WEBKIT_INSPECTOR_SERVER` или пересылку консоли, число дескрипторов веб-процесса во времени); исправлено; эфир идёт ≥2 мин и переживает рекламную паузу на Wayland и X11, снимки — в `docs/screenshots/progress/bug-029/`; регрессионный тест, где возможно; запасной путь на экране embed с widget-тестом.
  - Сделано частично 2026-12-03: исправление главного кандидата — `linux/runner/main.cc` до запуска GTK поднимает мягкий лимит `RLIMIT_NOFILE` до жёсткого (не выше 2^20), веб-процессы WebKitGTK наследуют его; запасной путь на экране embed — «Перезапустить плеер» в шапке на десктопе (`twitch-embed-reload`, новый веб-вид — то, что помогало владельцу) и «Открыть в нашем плеере» (`twitch-embed-native` в шапке и `twitch-embed-failed-native` на экране ошибки), когда нативный путь разрешён; widget-тесты в `test/twitch_embed_test.dart`, каталог TWI-795, TWI-796. Осталось для галочки: живой прогон release-сборки с лимитом 1024 на настоящем эфире с рекламой (Wayland и X11, число дескрипторов веб-процесса), снимки в `docs/screenshots/progress/bug-029/`. Сам Error #2000 из iframe Twitch приложению не виден (у embed API нет события ошибки), поэтому кнопки в шапке, а не автоматический переход.

- [x] **BUG-030** [P1] Приложение никогда не скачивает удалённую настройку: опубликованная serial 3 (нативный плеер Twitch) не применяется
  - Что: сообщение владельца 2026-11-26, alpha.22 Linux: после подписи и публикации `config/remote-config.json` serial 3 (`player: native`, `twitch.gql_playback`) приложение после перезапуска остаётся на встроенной serial 2. Причина: `CoreRemoteConfig.open` (`pa-frb`) только читает встроенную копию и кэш на диске, а `refresh_if_due`/`refresh` в приложении не вызывает никто (`clients/flutter/app/lib` — ни одного вызова), поэтому кэша `<data>/remote-config/remote-config.json.cache.json` (на Linux `~/.local/share/app.kinolune/remote-config/`) нет вовсе. Вторая ловушка в ядре: после загрузки кэша `refresh_due` считает от сохранённого `checked_at`, так что даже с вызовом свежая публикация видна только через `interval_secs` (6 ч) после каждого перезапуска. Release-сборка full содержит нативный путь (`cfg(pa_twitch_native)`: в `libpa_frb.so` alpha.22 есть usher и `PlaybackAccessToken`); kill-switch serial 3 (0.1.0…0.1.0) alpha.22 не задевает. Обход до исправления: положить подписанную копию в кэш вручную — приложение проверяет подпись при загрузке, так что подделать её нельзя (файл `remote-config.json.cache.json` = JSON `{url, etag: null, body, signature, checked_at}`, где `body` и `signature` — байты `config/remote-config.json` и `.minisig` как есть; затем перезапуск).
  - deps: — · size: S · parallel: yes · веха: M10 · ref: сообщение владельца 2026-11-26, CORE-014, TWI-030
  - done when: ядро — первая проверка в каждом запуске due сразу (с `If-None-Match` из кэша), дальше — по `interval_secs`/`retry_secs`; core-тест «каждый старт проверяет один раз, 304 при неизменной копии, без сети — кэш и задержка повтора». Приложение — через ~10 с после старта один `refresh_if_due` в фоне и периодически дальше (без сети — без последствий); при `Updated` новая настройка применяется к маршруту Twitch без перезапуска (или хотя бы со следующего запуска — тогда это сказано в задаче); Dart-тест применения; живая проверка: чистый профиль alpha-сборки получает serial 3 и открывает эфир в нативном плеере. Сделано: ядро (`pa-remote-config`) — первая `refresh_due` каждого запуска due сразу, дальше — по `interval_secs`/`retry_secs`; core-тест `every_start_checks_once_with_the_cached_etag` (304 с `ETag` из кэша, новая serial со следующего старта, без сети — кэш и задержка повтора). Приложение (full) — `RemoteConfigRefresher` (`lib/twitch/remote_config_refresh.dart`): `refreshIfDue` через 10 с после старта в фоне, каждые 30 мин и при возврате на передний план, проверки не пересекаются, ошибки не роняют; при `updated` маршрут Twitch пересчитывается без перезапуска (`TwitchService.applyNativeConfig`, новый нативный источник регистрируется для плеера и мультипросмотра); store-сборка нативного пути не получает (в её `libpa_frb.so` его нет). Журнал: `Remote config: serial N (…)`, `Remote config: updated, serial 3 (remote)`. Тесты `test/remote_config_refresh_test.dart` (оба флейвора). Живая проверка 2026-11-26 на release-сборке Linux (full, версия 0.1.0-alpha.23) с пустой папкой данных: Wayland (sway) и X11 — при старте `serial 2 (builtIn)`, через ~10 с `updated, serial 3 (remote)`, `native Twitch true`; прямой эфир открылся в нативном плеере (1080p60, LIVE, задержка ~4 с) в том же запуске и шёл >2 мин на обоих; повторный старт — `serial 3 (cache)`, проверка — `unchanged` (304). Рекламная пауза за время прогона не попалась. [Скриншоты](screenshots/progress/bug-030/).

- [x] **BUG-031** [P1] Установленная ОС не может обновиться: следит за `ghcr.io/denishumen/alpha-os:stable`, такого тега нет
  - Что: ручная установка в ВМ Proxmox 2026-11-26 (ISO `0.0.0-ci.7`, UEFI/OVMF, q35, VirtIO SCSI 32 ГБ). Установщик и `bootc status` показывают источник обновлений `ostree-image-signed:docker://ghcr.io/denishumen/alpha-os:stable`, но в реестре у `alpha-os` есть только `45.20261113.4` (с 13.11), тега `stable` нет (манифест 404), а `kinolune-os` недоступен анонимно (403). Значит, `bootc upgrade` и `alpha-updated` на любой установленной системе получат ошибку, и обновлений не будет вообще. Проверить, почему `distro.yml` на push в main не публикует новые версии и не двигает каналы (DIST-012), и привести имя образа к бренду (`kinolune-os`) вместе со ссылкой в установщике/`/etc/ostree`/политике подписи, не сломав уже установленные системы (переход через старый тег или `bootc switch` в обновлении).
  - deps: — · size: M · parallel: yes · веха: M8 · ref: ручная установка в ВМ Proxmox 2026-11-26 (ISO `0.0.0-ci.7`, UEFI/OVMF, q35, VirtIO SCSI 32 ГБ), DIST-012, DIST-011
  - done when: после сборки main в реестре есть версия и канал `stable` (и `beta`, если есть), анонимный `pull` работает; в ВМ установка с ISO → `sudo bootc upgrade --check` видит новую версию → `bootc upgrade` + перезагрузка → новая версия, `bootc rollback` возвращает старую; ссылка образа одна и та же в установщике, CI и документации.
  - Сделано: две причины. (1) `distro.yml` не запускался на push в `main` — добавлен триггер `main` + `paths: distro/**` (из PR публикации нет), публикация `:<ver>` и перенос `:nightly` (с подписью, когда есть ключ), job публикации теперь работает и на тегах `os-v*`; promote без закоммиченного ключа переносит канал с предупреждением. (2) Даже с тегом `:stable` устройство не обновилось бы: установщик всегда ставил `--enforce-container-sigpolicy` (origin `ostree-image-signed:`), а образ без ключа несёт стоковую политику `insecureAcceptAnything`, и bootc отказывается («refusing usage»). Теперь установщик читает `ALPHA_SIGNATURE_POLICY` образа и включает подписанный транспорт только для `enforce`; `alpha-updated` при `switch` сохраняет его. Имя образа пока `alpha-os` (переименование — BUG-034). QEMU (`distro/tests/vm-install.sh`, шаг 8): установка → обычный транспорт; воспроизведена ошибка устройства с ISO ci.7 → `bootc switch` на тот же тег → проверка через `alpha-updated` видит новую версию → `bootc upgrade --check` / `upgrade` / перезагрузка → v2 → `bootc rollback` → v1. Шаги владельца (ключ, первая публикация, promote, переход старых устройств) — `distro/README.md`. Первая реальная публикация `:nightly`/`:stable` — после слияния, владельцем.

- [ ] **BUG-032** [P2] Установщик: «извлеките флешку и перезагрузите» ломает live-систему
  - Что: ручная установка в ВМ Proxmox 2026-11-26 (ISO `0.0.0-ci.7`, UEFI/OVMF, q35, VirtIO SCSI 32 ГБ). Финальный экран установщика: «1. Извлеките флешку установщика и перезагрузите компьютер». Если сделать именно так — извлечь носитель, потом выбрать «Перезагрузить», — live-система, работающая с носителя, сыплет `SQUASHFS error: Failed to read block … -5` и перезагрузку уже не выполнить (помогает только Reset). Порядок нужно сделать безопасным: «Перезагрузить» выключает всё нужное и просит извлечь носитель, когда экран погаснет / на экране прошивки, либо перед финальным экраном копирует в RAM то, что нужно для перезагрузки и выключения. Снимок: `docs/screenshots/progress/dist-proxmox-2026-11-26/``06-squashfs-after-eject.jpg`.
  - deps: DIST-006 · size: S · parallel: yes · веха: M8 · ref: ручная установка в ВМ Proxmox 2026-11-26 (ISO `0.0.0-ci.7`, UEFI/OVMF, q35, VirtIO SCSI 32 ГБ)
  - done when: в QEMU-тесте ISO: после установки «извлечь» CD (`eject` через QMP) и выбрать «Перезагрузить» → ВМ перезагружается в установленную систему без ошибок squashfs; текст экрана говорит, когда вынимать носитель.

- [ ] **BUG-033** [P3] Установщик: первый экран выбора языка — латиницей вместо кириллицы
  - Что: ручная установка в ВМ Proxmox 2026-11-26 (ISO `0.0.0-ci.7`, UEFI/OVMF, q35, VirtIO SCSI 32 ГБ). На экране «Мова / Language / Язык» текст выводится транслитом («Mova / Language / Iazyk», «Ukrains'ka», «Russkii», «Цей майстер…» латиницей); после выбора языка кириллица показывается нормально. Похоже, консольный шрифт с кириллицей ставится только после выбора языка — поставить его сразу (vconsole `FONT=` в live-образе, например `eurlatgr`/`ter-v16n`) или рисовать первый экран тем же путём, что и остальные. Снимок: `docs/screenshots/progress/dist-proxmox-2026-11-26/``01-language-transliterated.jpg`.
  - deps: DIST-006 · size: S · parallel: yes · веха: M8 · ref: ручная установка в ВМ Proxmox 2026-11-26 (ISO `0.0.0-ci.7`, UEFI/OVMF, q35, VirtIO SCSI 32 ГБ)
  - done when: golden/teatest первого экрана и проверка в QEMU: «Мова / Language / Язык», «Українська», «Русский» кириллицей на VGA-консоли.

- [ ] **BUG-034** [P3] ОС: в интерфейсах видны старые имена проекта и подсказка Cockpit
  - Что: ручная установка в ВМ Proxmox 2026-11-26 (ISO `0.0.0-ci.7`, UEFI/OVMF, q35, VirtIO SCSI 32 ГБ). После входа в консоль: «Activate the web console with: systemctl enable --now cockpit.socket» (стандартная подсказка Fedora, у нас своя админка на `https://<имя>.local`); описание Samba-сервера — «project_alpha NAS»; имя образа `alpha-os` (BUG-031), сервисы в API — `alpha-admin`, `alpha-media`. Убрать подсказку Cockpit (motd/issue) и заменить своей («Панель управления: https://<имя>.local»), строку Samba — «Kinolune OS (<имя>)». Внутренние имена юнитов можно оставить, но то, что видит пользователь в сети, консоли и API `service`, должно говорить «Kinolune».
  - deps: — · size: S · parallel: yes · веха: M8 · ref: ручная установка в ВМ Proxmox 2026-11-26 (ISO `0.0.0-ci.7`, UEFI/OVMF, q35, VirtIO SCSI 32 ГБ)
  - done when: тест образа (`distro/tests`): в `/etc/issue`/motd нет `cockpit`, есть адрес панели; `testparm -s` даёт `server string = Kinolune OS …`; `smbclient -N -L` показывает новое описание.

- [x] **BUG-035** [P0] Нативный плеер Twitch: эфир не играет (fMP4-сегменты), чат зависает на подключении
  - Что: сообщение владельца 2026-11-27, 0.1.0-alpha.23 (full), компьютер, удалённая настройка serial 3 (`player: native`). (1) Эфир не играет: «Этот файл не воспроизводится», код `unsupported_format`, «Failed to recognize file format»; значок качества 1080p60 — мастер-плейлист разобран. Twitch (usher) теперь отдаёт HLS с сегментами fMP4/CMAF: `#EXT-X-MAP` с init-сегментом, сегменты начинаются с `emsg` (`urn:twitch:id3`), реклама — `EXT-X-DATERANGE` `twitch-stitched-ad`. 26.11 (BUG-030) сегменты были `.ts`, и эфир играл. (2) Чат часто остаётся на «Подключение к чату…», подключился один раз.
  - deps: — · size: M · parallel: yes · веха: M10 · ref: сообщение владельца 2026-11-27, BUG-030, TWI-006, TWI-010, TWI-012, TWI-030
  - done when: причины подтверждены прогоном; в нативном плеере release-подобной Linux-сборки под Wayland эфир с fMP4-сегментами играет не меньше 2 минут (с рекламной паузой, если она будет), запись (VOD) играет; чат подключается 10 из 10 раз; core-тесты прокси (init-сегмент через loopback) и чата с поддельным IRC-сервером (медленное или неудачное первое подключение, переподключение); скриншоты — `docs/screenshots/progress/bug-035/`. Сделано: причина (1) — наш LGPL FFmpeg собран без TLS, а прокси эфира (TWI-006) отдавал плееру `#EXT-X-MAP` init-сегмента fMP4 как есть, с `https://` (воспроизведено на libmpv из deb alpha.23: «https protocol not found», «Failed to open an initialization section»); при сегментах `.ts` init-сегментов не было. Теперь init-сегменты идут через прокси (`m/<id>.mp4`), fMP4-сегменты — `.mp4`/`video/mp4`, сегменты окна DVR сохраняют свой init-сегмент; демуксеры mov/hls в сборке FFmpeg уже были. Причина (2) не воспроизвелась (анонимный чат 10 из 10 и до, и после); единственный путь без статуса и без конца — подвисшее рукопожатие TCP/TLS/WebSocket или сессия без `001`: теперь у IRC тайм-ауты подключения и приветствия по 10 с с повтором по backoff, у транспорта (и для EventSub) — 20 с на рукопожатие и 5 с на каждый адрес. Проверено: прокси + libmpv из deb — эфир fMP4 170 с с рекламой (14 рекламных сегментов), запись с 10:00; приложение под Wayland (sway) — эфир с рекламой и после 2,5 мин, запись, чат 10 из 10; тесты `fmp4_segments_carry_their_init_segment`, `dvr_prefix_keeps_the_init_segment`, `init_segments_and_fmp4_segments_go_through_the_proxy`, `irc_slow_first_connect_and_missing_welcome_are_retried`.

- [x] **BUG-036** [P0] Чат Twitch со входом бесконечно висит на «Подключение к чату…»
  - Что: сообщение владельца 2026-11-27, 0.1.0-alpha.24 (deb, full), Ubuntu GNOME Wayland, нативный плеер, вход в Twitch выполнен. Эфир играет, чат со входом (EventSub, TWI-024) не подключается и не показывает ни ошибки, ни переподключения; анонимный чат (BUG-035) работает. Найти причину прогоном с настоящим входом (только чтение), сделать так, чтобы любой сбой входа или подписки был виден статусом, а не вечным «Подключение…».
  - deps: — · size: S · parallel: yes · веха: M10 · ref: сообщение владельца 2026-11-27, BUG-035, TWI-024
  - done when: причина подтверждена прогоном; core-тесты фейкового сервера на сбой авторизации и на зависший ответ Helix дают видимый статус; код чата со входом (`pa-frb`) с настоящим входом подключается за секунды. Сделано: причина — не токен (scopes `user:read:chat`, `user:write:chat`, `user:read:follows`, токен действителен; EventSub и подписки тем же токеном отвечают `202` за 0,3 с), а среда выполнения: `CoreTwitch` держал Helix-клиент на однопоточном tokio-рантайме, задача keep-alive-соединения из пула reqwest жила на нём и стояла между вызовами `block_on`; чат со входом брал это же соединение из своих рантаймов (эмоуты канала, подписки EventSub) и ждал 30 с таймаута на каждом запросе — 30 с без эмоутов, затем по 30 с на подписку, ни одного статуса первую минуту. Прогон кода `pa-frb` до правки: эмоуты 0 через 30 с, «переподключение» через 61, 92, 124 с с `error sending request`; после — 324 эмоута за 1 с, `Connected` через 3,3 с. Исправление — рантайм `CoreTwitch` многопоточный с одним рабочим потоком. Видимые статусы: таймаут подписки EventSub 15 с (→ «переподключение» с причиной), `403` на `channel.chat.message` — остановка с причиной без повторов, IRC `NOTICE` «Login authentication failed» / «Improperly formatted auth» до приветствия — остановка с причиной. Тесты: `helix_connection_pooled_by_core_twitch_works_from_another_runtime` (loopback keep-alive сервер; на старом рантайме падает по таймауту), четыре новых теста в `pa-twitch-chat/tests/sources.rs`. В собранном приложении не проверено.

- [x] **BUG-037** [P0] CI: «Android store bundle» падает на `jna-5.19.1.aar` после PLAY-AND-003
  - Что: после #470 (PLAY-AND-003, JNA для UniFFI в `pa_player_android`) проверка «Android store bundle» (`flavors.yml`) красная на `main` и во всех PR: `:app:mergeReleaseArtProfile` → «Failed to transform jna-5.19.1.aar … Could not find jna-5.19.1.aar», хотя Maven Central этот файл отдаёт. Найти причину сборкой на сервере тем же способом, что в CI, и починить минимально.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: CI 2026-12-01, PLAY-AND-003, CI-013
  - done when: причина подтверждена; store- и full-сборки appbundle и APK собираются на сервере; `flavors.yml` на ветке зелёный. Сделано: причина — отравленный кэш Gradle этой задачи CI, а не сборочные файлы. Gradle запоминает «артефакт не найден» на 24 часа (`artifact-at-repository` в Gradle User Home) и после этого даже не спрашивает репозиторий; setup-gradle сохраняет Gradle User Home и после неудачной сборки, и все следующие запуски на `main` и в PR (кэш читается из `main`) получали это «не найдено» — сборка падала за ~50 с без запроса к Maven Central. Механизм воспроизведён на сервере (локальный репозиторий: сначала без `.aar` — «Could not find», потом с `.aar` — та же ошибка без единого запроса, `--refresh-dependencies` — находит); та же ревизия `main` с чистым Gradle User Home собирается. Почему первый запрос получил «нет» — по журналам не видно (вероятно, временный сбой Maven Central в тот день, был и запуск с «Repository … disabled due to earlier error»). Сборочные файлы не менялись: JNA везде подключён одинаково (`jna:5.19.1@aar` в `clients/android/player`, `clients/android/secrets`, `pa_player_android`, `tools/bindings/pa-core-android`; jar — только в JVM-тесте `pa-ffi/jvm-smoke`); запасное зеркало Maven Central не добавлено — Gradle берёт артефакт из того репозитория, где нашёл модуль, и от закэшированного «не найдено» оно не спасает. Починка: у задачи `android` в `flavors.yml` своё пространство кэша `GRADLE_BUILD_ACTION_CACHE_KEY_PREFIX: bug037` (при новом отравлении — сменить значение). Проверено на сервере: store и full appbundle и release APK (Media3, PLAY-AND-003), store appbundle для PR #473 (PLAY-AND-004) и #474 (UI-062).

- [x] **BUG-038** [P1] CI: три Rust-теста иногда падают на раннерах GitHub и блокируют слияние
  - Что: 2026-12-01 и 2026-11-27 на CI без изменений в коде падали `pa-offline` `a_dropped_connection_resumes_in_the_same_run` (`attempts` 2 вместо 1, PR #478), `server` `sync_hub::playback_is_forwarded_and_replayed_to_new_devices` (ТВ получил старое `pb.update` второй раз, `main`) и `pa-sync` `service::join_family_without_a_code_after_one_tap` (`sync_addr()` = `None`, PR #462). Найти гонку или предположение о времени в каждом; если гонка в коде продукта — исправить код, иначе сделать тест детерминированным (ожидание условия с большим сроком вместо фиксированных пауз), не ослабляя проверок.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: CI 2026-11-27 и 2026-12-01
  - done when: причина каждого падения объяснена; каждый тест прогнан не меньше 200 раз под нагрузкой (медленный 2-ядерный раннер: `taskset` + нагрузка на процессор и диск) до и после правки — после правки 0 падений. Сделано: (1) `pa-offline` — гонка в продукте: `record` (запись готовой копии в `offline_copies`) читал и потом писал в отложенной транзакции SQLite; если другое соединение с библиотекой успевало записать между чтением и записью, SQLite сразу отвечал «database is locked», не дожидаясь busy timeout, и готовая копия уходила в очередь на второй запуск. Теперь транзакция `IMMEDIATE`; тест `record_waits_for_another_writer` (на старом коде падает всегда). (2) `server` — гонка в продукте: хаб подписывал новое устройство на рассылку до рукопожатия, а снимок «что сейчас играет» брал после; `pb.update`, пришедший между ними, устройство получало дважды, второй раз — после более нового. Подписка и снимок теперь под замком кэша, `pb.update` кладётся в кэш и рассылается под ним же; тест `an_update_during_the_handshake_arrives_once` (на старом коде падает 5 из 5). (3) `pa-sync` — предположение теста: цикл «знакомить, пока не свяжутся» вызывал `sync_addr().unwrap()`, пока телефон перезапускал узел после приёма ТВ (адреса нет); теперь знакомит только запущенные узлы и повторяет. Прогоны на сервере сборки (8 потоков по 2 ядра, по 2 нагрузчика процессора, с диском — `TMPDIR` на диске и `dd conv=fsync`), по 240 запусков: offline до 5, после 0 (только процессор: 0 и 0); sync_hub до 1 (диск) и 0 (процессор), после 0 и 0, новый тест после 0 и 0; service до 2 (процессор) и 0 (диск, повтор), после 0 и 0. Ошибки на старом коде те же, что на CI (`offline.rs:174`, `sync_hub.rs:330`, `service.rs:163`).

- [x] **BUG-040** [P0] Синхронизация через папку принимает поддельные операции: смена адреса источника уводит сохранённый пароль
  - Что: найдено ревью QA-010 (`docs/dev/threat-model.md` §6.3). Журналы `/.kinolune/state/<device>.jsonl` в общей папке не подписаны ключом семьи: хэш-цепочка SYNC-017 ловит порчу, но не подделку, а чтение включается и без семьи (`pa-catalog/src/folder_sync.rs`; папку может выбрать само ядро, SYNC-015). Любой, кто может писать в шару (домочадец со своим аккаунтом NAS, гостевая шара), кладёт журнал «устройства» и операцию `source.upsert` с уже известным `sync_id` и более новым HLC: `pa-sources/src/sync.rs` (`upsert`) меняет адрес источника и оставляет локальный пароль — устройство отправляет пароль SMB/WebDAV на чужой адрес. Так же `profile.upsert` снимает детские ограничения, `source.delete` удаляет источники.
  - deps: — · size: M · parallel: yes · веха: M10 · ref: QA-010, ADR-0129, SYNC-007, SYNC-015, SYNC-017
  - done when: операции из папки принимаются только от устройств семьи и только с подписью ключом устройства (или под MAC ключа семьи); без семьи из папки не применяются операции источников и профилей; смена адреса источника из синхронизации не отправляет локальный пароль на новый адрес без подтверждения пользователя; тесты: поддельный журнал с `source.upsert`/`profile.upsert`/`source.delete` в папке ничего не меняет, подпись чужим ключом отклоняется. Сделано (ADR-0198 «folder-sync-signed-ops»): каждая строка журнала подписана Ed25519-ключом устройства (транскрипт `kinolune.sync.op.v1`: id семьи, id устройства, текст операции; `pa_pairing::opsig`), подпись — последнее поле полезной нагрузки, старые сборки её игнорируют; читатель проверяет подпись по реестру семьи до разбора операции и до журнала узла SYNC-017: журналы чужих и удалённых устройств не читаются (курсор ждёт, пока реестр узнает устройство), неподписанные и чужие строки считаются (`unsigned`/`forged`), в лог — только счётчики и id устройств; без семьи операции не читаются и не пишутся (статус `unpaired`); `own_ops` и автовыбор папки учитывают только подписанное и участников семьи. Миграция: неподписанные журналы никогда не применяются и не переподписываются; первая запись новой сборки заменяет свой журнал новым поколением `"signed":true` без старых строк, а свои операции из `sync_outbox` уходят заново подписанными; устройства без семьи — через сопряжение. Защита в глубину: `source.upsert`, меняющий адрес или пользователя без своего пароля, удаляет локальный пароль — источник просит его заново. Тесты: `pa-sync/tests/folder_signed.rs` (поддельные `source.upsert`, `profile.upsert`, `source.delete` пятью способами — свой журнал, без подписи, чужой ключ с id участника, журнал целиком под id участника, перенесённая подпись — отклоняются; в журнал узла не попадают; два участника сходятся через компакцию; реестр узнаёт устройство позже, удалённое устройство; миграция), `pa-catalog/tests/folder_signed.rs` (две библиотеки: адрес источника и детский профиль не меняются, та же операция с настоящей подписью применяется; миграция с переотправкой очереди; без семьи), `pa-sources/tests/sync.rs` (`a_new_address_without_a_password_drops_the_local_one`), `pa-pairing` `opsig`.

- [x] **BUG-041** [P1] Сервер: доверие к loopback действует и для запросов через локальный обратный прокси
  - Что: найдено ревью QA-010 (`docs/dev/threat-model.md` §8.1). Пока администратора нет (и всегда при `[auth] trust_loopback = true`), `Auth::require_admin` пускает запросы без токена с loopback (`server/src/auth/mod.rs`), а `authenticate` в `server/src/http.rs` пропускает loopback до настройки. Обратный прокси на той же машине (Caddy, nginx, туннель) приходит с loopback, поэтому запрос из интернета через него получает права администратора, а `POST /api/v1/auth/setup` создаёт администратора без кода. Для `/api/v1/system/activity` это уже учтено: заголовки `Forwarded`/`X-Forwarded-For`/`X-Real-IP` лишают доверия (`server/src/activity.rs`).
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-010, ADR-0162, SRV-003
  - done when: запрос с любым из заголовков прокси не считается локальным во всех местах доверия к loopback (одна функция для `authenticate`, `require_admin`, setup и activity); тесты: setup без кода и администрирование до настройки с `X-Forwarded-For` → 403.
  - Сделано 2026-12-03 в SRV-017 (#537): одна функция `http::machine_itself` (нет `Forwarded`/`X-Forwarded-For`/`X-Real-IP`, `Host` — loopback или имя машины, нет чужого `Origin`); промежуточный слой `authenticate` до любого обработчика заменяет адрес такого loopback-запроса на «не локальный», поэтому доверие снимается сразу для `authenticate`, `require_admin` (в том числе `trust_loopback`), setup без кода, AniDB/семьи и `/api/v1/system/activity`. Тест `relayed_loopback_requests_lose_the_machine_trust` (`server/src/http.rs`): с каждым из заголовков прокси администрирование до настройки и setup без кода → 403, сама машина — 200.

- [x] **BUG-042** [P2] Сервер без TLS не проверяет `Host`: DNS rebinding к доверию loopback
  - Что: найдено ревью QA-010 (`docs/dev/threat-model.md` §8.1). При `[tls] enabled = false` страница в браузере на машине сервера может через DNS rebinding обращаться к `http://127.0.0.1:8487` под своим доменом; до создания администратора (или при `trust_loopback`) это права администратора. Сервер не проверяет заголовок `Host` и не отвечает CORS-ом (браузер не прочитает ответ, но изменяющий запрос выполнится).
  - deps: BUG-041 · size: S · parallel: yes · веха: M10 · ref: QA-010, ADR-0162
  - done when: доверие к loopback только при `Host` = `localhost`, `127.0.0.1`, `[::1]` или имени машины из конфига; изменяющие запросы с чужим `Origin` отклоняются; тест с `Host: evil.example`.
  - Сделано 2026-12-03: основное — в SRV-017 (#537): `http::machine_itself` признаёт машиной только запрос с `Host` = `localhost`/`*.localhost`, адрес loopback или имя машины (`gethostname`, с `.local`), без заголовков прокси и без чужого `Origin`; иначе промежуточный слой `authenticate` до любого обработчика снимает доверие loopback, и запрос (в том числе изменяющий) без токена получает 403. Здесь добавлена проверка имени в URI (`:authority` HTTP/2 и absolute-form) — без заголовка `Host` подменённое имя тоже лишает доверия. Тесты (`server/src/http.rs`): `the_machine_itself_by_host_origin_and_proxy_headers` (`Host: evil.example`, адрес LAN, `Origin` чужой и `null`) и `relayed_loopback_requests_lose_the_machine_trust` (администрирование и setup без кода с `Host: evil.example`, чужим `Origin` и `http://evil.example:8487/…` в URI → 403, сама машина — 200). Имя машины берётся из ОС, а не из конфига: отдельная настройка не нужна.

- [x] **BUG-043** [P2] Вход в семью без кода: поток запросов вытесняет настоящий, сверка всего 32 бита
  - Что: найдено ревью QA-010 (`docs/dev/threat-model.md` §7). По ADR-0159 доверенное устройство показывает не больше 4 запросов `_alpha-pair` одновременно, остальные отбрасываются, — посторонний в LAN занимает все слоты и настоящее устройство не может войти (DoS). Код сверки `XXXX-XXXX` — 32 бита от ключа и id семьи, без nonce запроса: совпадение с кодом жертвы подбирается перебором ключей Ed25519 (2³² генераций), и одинаковое имя устройства подделывается.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-010, ADR-0159
  - done when: слоты запросов не вытесняют уже показанный запрос (новые — в очередь с ограничением по адресу/ключу); код сверки ≥ 40 бит и включает nonce запроса и обязательство (commitment) ключа, опубликованное раньше nonce другой стороны; ADR-0159 обновлён; тесты на поток из 100 запросов и на смену кода при другом nonce. Сделано: запрос в три шага по mDNS (`pa_sync::lan::join`, протокол v2) — новое устройство публикует ключ и обязательство `c` (SHA-256 от id, имени, типа, ключа, id семьи и секретного nonce); доверенное устройство отвечает объявлением `ack`/`mn` — nonce семьи, хэш обязательства с ключом семьи (у одиночки — свой секрет); новое устройство берёт первый ответ и раскрывает `rn` и `mn`. Код сверки — 40 бит (8 знаков base32 Крокфорда, `XXXX-XXXX`) от ключа, семьи, обязательства и обоих nonce: перебор офлайн невозможен, поддельный ответ новому устройству не помогает (его nonce ещё секретный), раскрытие с чужим ответом не показывается, запросы v1 не принимаются. Очередь: показано не больше 4 запросов, показанный не вытесняется; известно не больше 16, не больше 2 с одного адреса; полная очередь освобождает место за счёт адреса с наибольшим числом запросов; освободился слот — показывается следующий раскрытый (меньше показанных с его адреса, затем старший), раз в 0,5 с наблюдатель mDNS обновляет список. На новом устройстве код появляется после ответа (`SyncService::join_ask_code`, FRB `join_ask_code`, `FamilyJoinOffer` показывает код, как только он есть). ADR-0159 обновлён (остаток: поток с десятков поддельных адресов задерживает вход — DoS внутри LAN). Тесты: `pa-sync/tests/service.rs` `join_requests_survive_a_flood` (100 запросов с одного адреса: показанный остаётся, настоящий входит, ждущий показывается после ответа, не больше 16 известных, новый запрос того же устройства — новый код, поддельный ответ), модульные тесты `join` (смена кода при другом nonce запроса или семьи, 40 бит, раскрытие не по обязательству отклоняется), обновлены `join_family_*`, `pa-catalog/tests/family_join.rs`, `test/family_join_test.dart` (код появляется после ответа). Каталог: SYN-700, SYN-701.

- [x] **BUG-044** [P1] Сервер в Docker: ключ хранилища секретов лежит в том же томе, что и секреты
  - Что: найдено ревью QA-010 (`docs/dev/threat-model.md` §8.4). Сервер хранит ключ подписи токенов и ключи семьи в `pa_secrets::EncryptedFileStore` в каталоге данных (`server/src/pairing.rs`): `secrets.enc` и `secrets.key` рядом, ключ шифрования — HKDF от `secrets.key` и `/etc/machine-id`. В Docker-образе `/etc/machine-id` обычно нет, а том данных один, поэтому резервная копия или утечка тома (бэкап NAS, общий `docker volume`) раскрывает ключ, которым подписываются access-токены, и ключи семьи.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-010, CORE-007, ADR-0162, ADR-0184
  - done when: ключ хранилища можно отдать отдельно (Docker secret или файл вне тома данных, переменная пути), compose-пример и документация сервера это используют; при отсутствии machine-id сервер пишет предупреждение; есть команда ротации ключа подписи токенов (все сессии завершаются); тест: копия только тома данных без ключа секреты не открывает. Сделано (ADR-0208): `EncryptedFileStore::open_with_key_file` — ключ из отдельного файла (64 hex, 32 байта или фраза ≥ 32 символов, только чтение), свой формат `PASECk1`, без machine-id; старое хранилище с ключом в каталоге при первом открытии перешифровывается и `secrets.key` удаляется (переживает сбой посередине); без ключа такое хранилище не открывается и новый ключ не создаётся (`KeyNeeded`). Сервер: `[secrets] key_file` / `ALPHA_MEDIA_SECRETS_KEY_FILE`, systemd `LoadCredential=secrets-key:…` подхватывается сам; предупреждение в журнале, если ключ лежит в каталоге данных без machine-id; `alpha-media rotate-token-key` — новый ключ подписи, все сессии отозваны, запуск рядом с работающим сервером запрещён блокировкой `server.lock`. `compose.yaml` держит ключ в отдельном томе `kinolune-keys`, сервер создаёт его при первом запуске (`ALPHA_MEDIA_SECRETS_KEY_CREATE` / `[secrets] create_key_file`, 0600, существующий файл не заменяется) — установка остаётся одной командой; Docker secret описан как более строгий вариант; `install-server.sh` создаёт `/etc/kinolune-server/secrets.key` (`root:kinolune-server` 0640) и drop-in с путём, старые установки переезжают при обновлении. Тесты: `pa-secrets` (копия каталога без ключа, чужой ключ, миграция, форматы ключа), `server/tests/secrets_key.rs` (копия данных без ключа не стартует, переезд со старого каталога без потери токенов, ротация отзывает access и refresh, команда ждёт остановки сервера, создание недостающего ключа), `compose-smoke.sh` и `install-smoke.sh` (Debian, Fedora) на сервере сборки.

- [ ] **BUG-045** [P1] Twitch: отозванное из семьи устройство сохраняет действующий refresh token общей пары
  - Что: найдено ревью QA-010 (`docs/dev/threat-model.md` §9). По ADR-0205 пара токенов Twitch общая для семьи; при отзыве устройства пара перезапечатывается новым ключом эпохи, но сам refresh token, который отозванное устройство уже расшифровало, не меняется и остаётся действующим: устройство может обновить пару, получить свою и (так как Twitch сжигает использованный refresh) выбить из входа всю семью.
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-010, ADR-0205, TWI-045
  - done when: после отзыва устройства первое оставшееся устройство с активным входом сразу обновляет пару (старый refresh сгорает) и публикует новую в новой эпохе; если Twitch не сжигает старый refresh, предлагается «Выйти на всех устройствах»; проверено живым тестом (только чтение) и юнит-тестом на `TokenSync`. Сделано: `pa_sync::twitch_auth::plan` при паре в старой эпохе ключа отвечает `Rotate { epoch }` (было `Reseal`); устройство с активным входом вызывает новый `TwitchAuth::rotate` — refresh сразу (refresh token, известный отозванному устройству, сгорает), новая пара уходит через `TokenSync::publish` запечатанной ключом новой эпохи, потом одна проверка старым refresh token (`OldRefresh::Spent`/`StillValid`/`Unknown`; пару, выданную Twitch на проверку, тут же отзываем). Если два оставшихся устройства ротируют одновременно, проигравшее ждёт пару победителя (`AwaitingSync`, как в гонке TWI-045) и берёт её в следующем раунде. Ротация — один раз на эпоху (`twitch-rotated-epoch`), повтор только перезапечатывает. Если Twitch принял старый refresh, в «Устройства» → Twitch предупреждение с «Выйти на всех устройствах» и советом отключить Kinolune в настройках Twitch → «Подключения» (`twitchRevokeRotationWarning`, ru/en/uk; снимается «Выйти на всех устройствах»). Тесты: `pa-sync/tests/twitch_auth.rs` (три устройства, отзыв телефона: старый refresh сгорел, ТВ и ноутбук на одной паре в эпохе 2, телефон получает `ReauthRequired`; Twitch без сжигания замечен; устройство без входа не ротирует), виджет-тесты `twitch_auth_sync_test.dart`; живой тест `pa-twitch/tests/real_twitch_rotation.rs` (refresh, проверка старым токеном, `validate`) готов, но не прогнан — нужен refresh token тестового аккаунта, поэтому задача не отмечена: отметить после живого прогона. Остаток: access token отозванного устройства живёт до истечения (до ~4 ч); если отозванное устройство обновит пару раньше оставшихся, семья теряет вход (`ReauthRequired`) и входит заново.

- [x] **BUG-046** [P2] Первое подключение к своему серверу: отпечаток из mDNS не защищает от посредника, пароль уходит по `http://` без предупреждения
  - Что: найдено ревью QA-010 (`docs/dev/threat-model.md` §8.1). Приложение показывает отпечаток сертификата сервера и при находке по mDNS сверяет его с TXT `fp` (`kinolune_source_form.dart`), но TXT и сертификат подделывает один и тот же атакующий в LAN, а сверку глазами почти никто не делает. Адрес `http://` разрешён (`pa-remote/src/client.rs`, старые ТВ), и вход по паролю идёт открытым текстом.
  - deps: — · size: M · parallel: yes · веха: M10 · ref: QA-010, ADR-0029, SRV-006, SRV-021
  - done when: доверие к серверу можно получить без сверки глазами — через сопряжение кодом (SPAKE2 привязывает отпечаток) или QR с отпечатком с экрана настройки сервера; на `http://` перед вводом пароля явное предупреждение; тесты формы на оба случая. Сделано (ADR NNNN «Код настройки подтверждает сертификат сервера»): код настройки SRV-021 (80 бит) привязывает отпечаток — новый `POST /api/v1/auth/setup/proof` (API 1.9, только пока нет владельца и только по HTTPS) отвечает HMAC-SHA-256 под кодом над случайным nonce устройства и отпечатком своего сертификата (`pa_discovery::setup_proof`); `pa_remote::Client::setup` спрашивает доказательство по соединению, закреплённому на увиденном сертификате, и только после совпадения отправляет код, имя и пароль — посредник со своим сертификатом доказать не может (вопрос, переданный настоящему серверу, даёт доказательство для чужого отпечатка), ничего секретного он не получает; старый сервер без эндпоинта — «обновите сервер», а не тихий вход. Вместо SPAKE2 — HMAC: код длинный и случайный, офлайн-перебор 80 бит невозможен, отдельный PAKE не нужен. На `http://` форма входа и шаг «Владелец» мастера показывают предупреждение (пароль, а при настройке и код уйдут открытым текстом) и ничего не отправляют, пока пользователь не отметит «Понимаю, всё равно продолжить»; по HTTPS мастер пишет, что код заодно проверяет сервер, и неудачное доказательство объясняет словами (ru/en/uk). Тесты: `server/tests/first_connect.rs` (настоящий сервер и TLS-посредник со своим сертификатом между ним и клиентом: отказ `Untrusted`, в расшифрованном потоке посредника нет ни кода, ни пароля, ни имени, сервер остался ненастроенным; неверный код напрямую — тот же отказ; верный код, набранный строчными и без дефисов, — настройка проходит; после настройки — 409), контракт `setup/proof` и доступность из LAN до настройки, `pa-discovery` (RFC 4231 и привязка к коду, nonce и отпечатку), `test/first_connect_trust_test.dart` (вход и настройка по `http://` ждут отметки, по HTTPS — без неё, текст неудачного доказательства). Для уже настроенного сервера (второе устройство) — по-прежнему отпечаток и TXT `fp`; привязка через сопряжение семьи — отдельной задачей, если владелец решит.

- [x] **BUG-047** [P1] CI: ключ подписи релизов приложения не в защищённом окружении, без ключа релиз выходит неподписанным
  - Что: найдено ревью QA-010 (`docs/dev/threat-model.md` §10.2). `MINISIGN_RELEASE_KEY` — секрет репозитория без пароля (`rsign -W`); задача подписи в `.github/workflows/release-app.yml` не использует `environment`, так что любой workflow из ветки этого репозитория (агенты, бот) может прочитать секрет. Если секрета нет, шаг пишет `::warning::` и выпуск продолжается без `SHA256SUMS.minisig` (клиенты с ключом в конфиге его отвергнут — обновление тихо сломано). У образа ОС подпись уже в `environment: release` (`distro.yml`).
  - deps: — · size: S · parallel: yes · веха: M10 · ref: QA-010, PKG-018, ADR-0088
  - done when: секрет перенесён в окружение `release` с правилом «только теги `app-v*`» (настройка — владелец); на теге без ключа задача падает; `workflow-lint` проверяет, что секреты подписи используются только в задачах с `environment: release`. Сделано: подпись `SHA256SUMS` вынесена из `assemble` в отдельную задачу `sign` (`release-app.yml`) с `environment: release`, только на теге `app-v*`; без ключа задача падает, `publish` ждёт `sign` и не публикует релиз без `SHA256SUMS.minisig`; перед подписью `sha256sum -c` сверяет, что подписывается ровно выкладываемое. `tools/ci/check_signing_secrets.py` (+ тесты) в `workflow-lint` роняет PR, если `MINISIGN_RELEASE_KEY` читает задача без `environment: release`, в переиспользуемом workflow или через `secrets: inherit`; ключи Android, `PA_PKG_REPO_GPG_KEY` и cosign пока выводятся как notice. Шаг владельца (`packaging/app/README.md`, шаг 6): в окружении `release` — обязательный ревьюер и правила тегов `app-v*`, `os-v*` и ветки `main`, секрет `MINISIGN_RELEASE_KEY` в окружение, секрет репозитория удалить.

- [x] **BUG-048** [P1] NAS-ОС: `alpha-admin` считает CGNAT 100.64/10 домашней сетью
  - Что: найдено ревью QA-010 (`docs/dev/threat-model.md` §10.4). `distro/admin/internal/netpolicy/netpolicy.go` пускает к входу в админку (самый опасный сервис ОС, ADR-0165) адреса `100.64.0.0/10`, а медиасервер по ADR-0162 их сознательно исключает: там живут другие абоненты провайдера. Машина с адресом CGNAT (провайдер без белого адреса, LTE-роутер в режиме моста) открывает форму входа соседям по провайдеру.
  - deps: — · size: S · parallel: yes · веха: M8 · ref: QA-010, ADR-0165, ADR-0162
  - done when: CGNAT убран из LAN по умолчанию в демоне и в `IPAddressAllow=` юнита; Tailscale и подобные — явной настройкой; `netpolicy_test.go` и e2e-тест ВМ обновлены; ADR-0165 исправлен. Сделано: `netpolicy.Classify` относит 100.64/10 (и его IPv4-mapped форму) к публичным адресам, из `IPAddressAllow=` юнита `alpha-admin.service` диапазон убран; новый флаг `alpha-admin -allow-net <CIDR,…>` добавляет сети поверх LAN (Tailscale: `-allow-net 100.64.0.0/10` плюс тот же диапазон в `IPAddressAllow=` drop-in, пример в `distro/admin/README.md`), `/0` флагом не принимается — для этого есть явный `-allow-public`. Тесты: `TestClassify`, `TestCGNATOnlyExplicitly`, `TestParseNetworks`, `TestListenerExtraNetworks`; e2e ВМ (`vm-admin-e2e.sh`) проверяет, что клиент 100.100.7.7 отклонён по умолчанию и обслуживается только с drop-in `-allow-net`, а публичный адрес и тогда отклонён. ADR-0165 исправлен. Медиасервер (`server/src/net.rs`) проверен: CGNAT уже не LAN, правок не нужно; `pa-vfs-http` Zone (100.64/10 = Lan) — политика исходящих ссылок из списков, там это более строгий вариант, оставлено. Go-тесты прогнаны на сервере сборки; e2e в ВМ не запускался (нужна сборка образа ОС).

### 3.28. SOC — Kinolune Social: профили, друзья, передача файлов

> Решение владельца (2026-11-22): «как Steam, только для фильмов и сериалов» — публичные профили по никнейму, друзья, что смотрят друзья и какие у них достижения, аватарки, дашборды, потом — передача файлов между друзьями с шифрованием, которое наш сервер не может расшифровать. Строится на облачном аккаунте и достижениях Kinolune+ (M13), поэтому веха **M15 — после подписки**, своя шкала «Социальное». Развивается постепенно, не спеша; ничего из этого не нужно для основного плана и не мешает ему. Без облачного аккаунта ничего социального нет, локальный пользователь работает как раньше.

- [ ] **SOC-001** ADR социальных функций
  - Что: что видят друзья и все остальные (по умолчанию — ничего, видимость профиля, истории и достижений — «все / друзья / никто» отдельно); никнеймы и аватары (уникальность, модерация, жалобы); детские профили — без социальных функций; что хранит сервер; правила сторов для пользовательского контента (App Store 1.2: фильтр, жалобы, блокировка, контакт для обращений). Решения владельца, которые ADR фиксирует: **передача файлов** (SOC-006) — даже со сквозным шифрованием это обмен фильмами между людьми: риск авторских претензий к сервису, требования сторов и закона о посредниках (DMCA и аналоги) — нужен разбор юриста (LEGAL) до кода; варианты — только свои файлы (домашнее видео из «Личного»), лимиты размера и срока хранения, только между взаимными друзьями.
  - deps: SUB-019 · size: M · parallel: no · веха: M15 · ref: запрос владельца 2026-11-22
  - done when: ADR принят владельцем; таблица «данные → кто видит → настройка → удаление»; заключение юриста по передаче файлов.

- [ ] **SOC-002** Публичный профиль: никнейм, аватар, видимость
  - Что: никнейм (уникальный, проверка на оскорбления, смена с ограничением частоты), аватар (загрузка, обрезка, модерация), страница профиля по ссылке и по нику: достижения-витрина, редкие достижения, «сейчас смотрит» (по желанию); настройки видимости из SOC-001; профиль скрыт, пока пользователь сам его не откроет.
  - deps: SOC-001, SUB-023 · size: M · parallel: yes · веха: M15 · ref: запрос владельца 2026-11-22
  - done when: тесты видимости (все / друзья / никто) на сервере и в приложении; жалоба на ник и аватар доходит до админки (SUB-026).

- [ ] **SOC-003** Друзья
  - Что: поиск по никнейму, заявка, принятие и отклонение, удаление, блокировка (заблокированный не видит профиль и не может писать заявки), жалоба; список друзей на всех устройствах аккаунта; уведомления о заявках через `Notifier`.
  - deps: SOC-002 · size: M · parallel: yes · веха: M15 · ref: запрос владельца 2026-11-22
  - done when: e2e-тест двух аккаунтов: заявка → принятие → видимость по настройкам; блокировка закрывает всё.

- [ ] **SOC-004** Что смотрят друзья и их достижения
  - Что: страница друга (что смотрел, что смотрит сейчас, достижения, сравнение «у тебя / у друга» по тайтлу), лента друзей («досмотрел сезон», «открыл легендарное достижение»), «у друга есть, у тебя нет» по достижениям тайтла; всё только в пределах настроек видимости друга; без путей, источников и названий файлов — только тайтлы по внешним id.
  - deps: SOC-003 · size: M · parallel: yes · веха: M15 · ref: запрос владельца 2026-11-22
  - done when: тесты: скрытая история не видна никому; лента строится только из разрешённых событий.

- [ ] **SOC-005** Дашборды на аккаунте
  - Что: личная статистика — часы просмотра по месяцам, жанры, любимые сериалы, досмотренные франшизы, редкость коллекции достижений, «год в Kinolune»; витрина на профиле (выбор, что показать друзьям); считается из данных, которые уже есть у аккаунта (SUB-020), без новых сборов.
  - deps: SOC-002 · size: M · parallel: yes · веха: M15 · ref: запрос владельца 2026-11-22
  - done when: дашборд на тестовых данных на телефоне, десктопе и ТВ; ничего не показывается другим без выбора пользователя.

- [ ] **SOC-006** Передача файлов между друзьями со сквозным шифрованием
  - Что: отправка файла другу через наш сервер: шифрование на устройстве отправителя ключом, который знают только два устройства (обмен ключами по аккаунтам друзей), сервер хранит только зашифрованные блоки ограниченное время и не может их расшифровать; возобновление передачи, лимиты размера и срока, отмена; ограничения — по заключению юриста (SOC-001).
  - deps: SOC-001, SOC-003, SUB-025 · size: L · parallel: yes · веха: M15 · ref: запрос владельца 2026-11-22
  - done when: передача 10 ГБ с обрывом и возобновлением; тест, что сервер не может расшифровать блоки (ключ отсутствует на сервере); удаление по сроку.

- [ ] **SOC-007** Модерация и безопасность социальных функций
  - Что: жалобы на профили, ники, аватары и переданные файлы → очередь в админке (SUB-026) с действиями (скрыть, сбросить аватар, бан SUB-027); защита от спама заявками (лимиты), блокировки; детские профили не участвуют; журнал действий модераторов.
  - deps: SOC-002, SUB-026, SUB-027 · size: M · parallel: yes · веха: M15 · ref: запрос владельца 2026-11-22
  - done when: тест полного пути жалобы: из приложения → в админке → действие → пользователь видит результат.

### 3.29. ECO — экосистема приложений: сервер, Kinolune и приложения-поставщики

> **Решение владельца 2026-11-27: экосистема и интеграция с Universal Video Downloader (ECO-*) — в конец очереди, вместе с дистрибутивом.** Сначала основа приложения (ядро) и выход во все сторы; «ништяки» — после того, как приложение будет в сторах.

> Решение владельца (2026-11-23): **старт только по команде владельца**, после того как само приложение доделано. Сервер с нашим дистрибутивом объявляет себя в сети, приложения (сначала Universal Video Downloader, потом Kinolune desktop и другие) находят его, подключаются один раз по одноразовому коду, QR или логину с паролем и присылают скачанное (аниме, серии, стримы Twitch); присланное видно в Kinolune — смотреть, отметить, удалить (удаляется на сервере), а удалённое на сервере помечается у всех. Схема — [`docs/ecosystem/README.md`](ecosystem/README.md), что сделать в UVD — [`docs/ecosystem/uvd-handoff.md`](ecosystem/uvd-handoff.md). Веха **M16**, своя шкала «Экосистема».

- [ ] **ECO-001** ADR и протокол «приложение ↔ сервер»
  - Что: открытая спецификация в `docs/api/` (OpenAPI + события): обнаружение `_kinolune._tcp` с TXT (версия протокола, отпечаток TLS, возможности), одноразовая авторизация (код и QR на 5 минут, подтверждение админом с телефона или в админке, либо логин и пароль), сессии с правами (`upload`, `library:read`, `delete:own`) и истечением после неактивности, докачиваемая загрузка с описанием файла, события. Решения владельца: срок неактивной сессии (предложено 14 дней), кто удаляет присланное, квоты и срок хранения, открытость протокола для сторонних приложений.
  - deps: SRV-003, SRV-004, SRV-011 · size: M · parallel: no · веха: M16 · ref: запрос владельца 2026-11-23, `docs/ecosystem/README.md`
  - done when: ADR принят владельцем; спецификация в `docs/api/` с примерами; контрактные тесты сервера по ней.

- [ ] **ECO-002** Подключение приложений к серверу: одноразовый код, QR, логин
  - Что: на сервере — выдача и проверка одноразовых кодов (одно использование, 5 минут, ограничение попыток), подтверждение по QR из Kinolune (админ), ввод кода в веб-админке сервера (SRV-014) и в Kinolune («Подключённые приложения»), вход логином и паролем; сессия привязана к ключу приложения, продлевается при активности и истекает после N дней без неё; список подключённых приложений с «Отключить»; журнал подключений.
  - deps: ECO-001 · size: M · parallel: yes · веха: M16 · ref: SRV-003, SYNC-005
  - done when: тесты: код работает один раз и только 5 минут, перебор блокируется, сессия живёт при активности и истекает после срока, отключение отзывает токен сразу.

- [ ] **ECO-003** Приём файлов на сервере
  - Что: докачиваемая загрузка по частям (продолжение после обрыва, проверка хэша), проверка места и квоты приложения, папка «Присланное» в библиотеке сервера с раскладкой по описанию (фильм; сериал/сезон/серия; Twitch канал/дата), подсказки распознаванию из описания, без дублей по хэшу, атомарное появление файла в медиатеке после полной загрузки.
  - deps: ECO-001, SRV-005 · size: M · parallel: yes · веха: M16 · ref: запрос владельца 2026-11-23
  - done when: загрузка 10 ГБ с обрывом и продолжением; файл распознаётся по подсказке; повторная отправка не создаёт копию; нехватка места — понятная ошибка до загрузки.

- [ ] **ECO-004** «Присланное» в Kinolune
  - Что: полка на главной и раздел «Присланное» (от какого приложения, когда, статус загрузки), обычные действия — смотреть, отметить просмотренным, удалить; удаление в Kinolune удаляет файл на сервере (с подтверждением, по правам); удалённое на сервере помечается «Удалено с сервера» у всех клиентов, а не исчезает молча.
  - deps: ECO-003, SRV-006 · size: M · parallel: yes · веха: M16 · ref: запрос владельца 2026-11-23
  - done when: widget- и e2e-тесты: присланный файл появляется сам, удаление в Kinolune удаляет на сервере, удаление на сервере даёт метку на всех устройствах.

- [ ] **ECO-005** События и синхронизация состояния присланного
  - Что: события сервера `item.received`, `item.progress`, `item.ready`, `item.watched`, `item.deleted` по WebSocket (SRV-011) для Kinolune и приложений-поставщиков; догон пропущенного по курсору после переподключения; отправитель видит «На сервере / Просмотрено / Удалено с сервера».
  - deps: ECO-001, SRV-011 · size: S · parallel: yes · веха: M16 · ref: запрос владельца 2026-11-23
  - done when: тест: приложение было офлайн, после подключения получает все пропущенные изменения в правильном порядке.

- [ ] **ECO-006** Тестовый поставщик и общий e2e
  - Что: маленький CLI-поставщик в репозитории (Rust) по спецификации ECO-001 — эталон для сторонних приложений и для тестов: находит сервер, подключается кодом, отправляет файл, слушает события; общий e2e «поставщик → сервер → Kinolune → удаление → поставщик видит удаление» в QA (по образцу QA-016).
  - deps: ECO-002, ECO-003, ECO-004, ECO-005 · size: S · parallel: yes · веха: M16 · ref: QA-016
  - done when: e2e проходит на стенде; CLI описан в `docs/ecosystem/`.

- [ ] **ECO-007** Universal Video Downloader: отправка на сервер Kinolune (в репозитории UVD)
  - Что: делается в репозитории [Universal-Video-Downloader](https://github.com/DenisHumen/Universal-Video-Downloader) по [`docs/ecosystem/uvd-handoff.md`](ecosystem/uvd-handoff.md): поиск сервера, одноразовое подключение (код, QR, логин), «Отправить на сервер» и автоотправка для «Новых серий», статусы с сервера, удаление. Здесь задача отмечается, когда изменения выпущены в UVD.
  - deps: ECO-006 · size: M · parallel: yes · веха: M16 · ref: запрос владельца 2026-11-23
  - done when: релиз UVD с отправкой на сервер; общий e2e ECO-006 проходит с настоящим UVD.

- [ ] **ECO-008** Kinolune desktop как поставщик
  - Что: «Отправить на сервер» для своих загрузок и записей Twitch Kinolune на компьютере (TWI-017, TWI-018, NET-019) — тем же протоколом, что UVD; автоотправка записей эфиров по правилу.
  - deps: ECO-006 · size: S · parallel: yes · веха: M16 · ref: TWI-018
  - done when: запись эфира на компьютере сама появляется на сервере и в Kinolune на ТВ.

- [ ] **ECO-009** Экосистема вне дома через облако
  - Что: тот же протокол через ретранслятор Kinolune+ (SUB-011) для облачного аккаунта: отправка на домашний сервер из любой сети, события, подключение приложения через аккаунт вместо кода в LAN; сквозное шифрование — сервер-ретранслятор не видит файлы.
  - deps: ECO-006, SUB-011, SUB-010 · size: M · parallel: yes · веха: M16 · ref: ADR-0136
  - done when: UVD в чужой сети отправляет файл на домашний сервер; ретранслятор в тесте не может прочитать данные.
- [ ] **ECO-010** UVD ↔ запущенный Kinolune: сопряжение через профиль и общие папки
  - Что: запрос владельца 2026-11-27, [исследование 07](research/07-uvd-integration-and-cloud-accounts.md). Universal Video Downloader связывается с запущенным на компьютере (или в LAN) Kinolune desktop: одноразовое сопряжение (код/QR/подтверждение в Kinolune) с выбором профиля Kinolune; Kinolune выдаёт UVD целевые папки медиатеки этого профиля (источники с записью, NET-023, правила папок ADR-0150) — не «полный доступ к диску»; отзыв в «Подключённых приложениях». Протокол — общий с ECO-001 (поставщик ↔ Kinolune вместо сервера). Старт — по команде владельца, после основного функционала и редизайна; сначала исследование и ADR.
  - deps: ECO-001, ECO-002, LIB-027 · size: L · parallel: yes · веха: M16 · ref: запрос владельца 2026-11-27, [исследование 07](research/07-uvd-integration-and-cloud-accounts.md)
  - done when: ADR протокола и сопряжения; на реальных ПК (Windows, macOS, Linux) UVD после сопряжения кладёт скачанное в папки профиля Kinolune, отзыв доступа работает, без открытых наружу портов.
- [ ] **ECO-011** Живая карточка скачивания из UVD в Kinolune
  - Что: запрос владельца 2026-11-27, [исследование 07](research/07-uvd-integration-and-cloud-accounts.md). Поставили на скачивание в UVD — в Kinolune без задержки появляется серая карточка с прогрессом «Скачивается в Universal Video Downloader · % · скорость · ещё N», как при drag-and-drop (LIB-028: эфемерный канал, до 10 обновлений/с в LAN при подписке, в журнал пишутся только события), на всех устройствах семьи; готово → обычная карточка медиатеки. Старт — по команде владельца, после основного функционала и редизайна; сначала исследование и ADR.
  - deps: ECO-010, LIB-028 · size: M · parallel: yes · веха: M16 · ref: запрос владельца 2026-11-27, [исследование 07](research/07-uvd-integration-and-cloud-accounts.md)
  - done when: на двух реальных ПК в LAN: скачивание в UVD видно в Kinolune < 1 с, прогресс 8–10 Гц, отмена и ошибка отражаются; дизайн карточки — по редизайну (palette-v2).
- [ ] **ECO-012** Отслеживание новых серий из UVD на карточке сериала Kinolune
  - Что: запрос владельца 2026-11-27, [исследование 07](research/07-uvd-integration-and-cloud-accounts.md). Watch'и UVD (авто-скачивание новых серий: озвучка, качество, расписание, `releaseAt`) показываются на карточке сериала в Kinolune бейджем «Отслеживание новых серий включено · озвучка · следующая проверка», сопоставление через распознавание Kinolune (TMDB/AniList); управление — в UVD (ссылка `uvd:`); новые серии появляются в медиатеке сами. Старт — по команде владельца, после основного функционала и редизайна; сначала исследование и ADR.
  - deps: ECO-010, UI-057 · size: M · parallel: yes · веха: M16 · ref: запрос владельца 2026-11-27, [исследование 07](research/07-uvd-integration-and-cloud-accounts.md)
  - done when: watch в UVD → бейдж на карточке в Kinolune на всех устройствах семьи; новая серия из UVD попадает в нужный сезон; выключение watch убирает бейдж.
- [ ] **ECO-013** UVD ↔ Kinolune через облако на всех устройствах
  - Что: запрос владельца 2026-11-27, [исследование 07](research/07-uvd-integration-and-cloud-accounts.md). Когда будет облако (Kinolune+): события скачивания, карточки и отслеживание идут через облачный ретранслятор со сквозным шифрованием (SUB-011, ECO-009; прогресс ≤ 1/с) и синхронизируются между ТВ, телефоном и компьютером (SUB-012); без облака — как ECO-010…012 по LAN. Старт — по команде владельца, после основного функционала и редизайна; сначала исследование и ADR.
  - deps: ECO-011, ECO-012, SUB-011, SUB-012 · size: M · parallel: yes · веха: M16 · ref: запрос владельца 2026-11-27, [исследование 07](research/07-uvd-integration-and-cloud-accounts.md)
  - done when: телефон вне дома видит прогресс скачивания на домашнем ПК и бейдж отслеживания; сервер не может прочитать содержимое.

---

## 4. Критический путь

Оценка по size (S = 1, M = 5, L = 15 рабочих дней) и графу deps. Задачи на критическом пути берут первыми и не блокируют посторонними правками.

1. **Фундамент (M0, ~3–4 недели):** REPO-001 → CORE-001 → CORE-002 → UI-001 → CI-005 → CORE-010. Параллельно CORE-003, CORE-004 и TV-001 (smoke на Apple и Android), PLAY-001 (FFmpeg LGPL).
2. **Плеер-MVP (M1, самая длинная цепочка — ядро → медиатека → OSD):** REPO-001 → CORE-005 → LIB-001 → LIB-003 → LIB-006 → PLAY-009 → UI-013; плюс PLAY-001 → PLAY-002 → PLAY-DSK-002 → QA-003 и PLAY-AND-001 → PLAY-AND-002. **LIB-001 и PLAY-003** — общие контракты: их мержат как можно раньше, от них зависит большинство полос.
3. **Распознавание (M2):** META-005 → META-007 → META-014 → META-018, нужен также корпус META-002 → META-019. Корпус — L-задачи с ручной работой, их стоит начинать в первую неделю после M0.
4. **Синхронизация (M3):** LIB-001 → SYNC-001 → SYNC-002 → SYNC-006 → SYNC-012.
5. **Сервер (M4):** LIB-001 → SYNC-001 → SYNC-005 → SRV-003 → SRV-006 → SRV-013; транскод SRV-007 → SRV-008 (блокирован DEC-005, поэтому LEGAL-004 запускается рано).
6. **Самая длинная цепочка проекта — Apple (M5, ~14+ недель):** CORE-006 → PLAY-003 → PLAY-APL-001 → PLAY-APL-005 → PLAY-APL-006 → PLAY-APL-007 → PLAY-APL-012 → PKG-013. Свой движок (FFmpeg → VideoToolbox → AVSBDL) по оценке 02 занимает 2–4 месяца, поэтому PLAY-APL-001 стартует сразу после PLAY-003, не дожидаясь M4.
7. **Twitch (M7):** CORE-006 → TWI-001 → TWI-004 → TWI-017 → TWI-018 → SRV-016. Ядро Twitch (TWI-001…012) не зависит от UI, его можно делать с M1.
8. **NAS-ОС (M8, независимая ветка):** DIST-001 → DIST-004 → DIST-005 → DIST-007 → DIST-008 → DIST-011. Связь с остальным проектом — только DIST-019 (пакет сервера) и SITE-004/006.
9. **Публикация (M10):** внешние сроки, которые нельзя ускорить кодом (§7): ответ TMDB, 14 дней закрытого теста Google Play, ревью App Store, F-Droid и Flathub, подпись Windows.

## 5. Параллельные полосы после M0

Каждая полоса работает в своих каталогах (§0.4), поэтому полосы почти не конфликтуют. Владелец может одновременно запустить по одному агенту на полосу (≈ 12–16 агентов), а в широких полосах — 2–4 агента на независимые задачи.

| # | Полоса | Стартовые задачи (deps закрыты после M0) | Дальше | Агентов |
|---|---|---|---|---|
| A | Сеть | NET-001 → NET-002, NET-004, NET-006, NET-007, NET-009 | NET-003, NET-005, NET-008, NET-010, NET-011 | 2–4 |
| B | Медиатека | LIB-001 (один агент, серийно) → LIB-003, LIB-008, LIB-009, LIB-010, LIB-011, LIB-012, LIB-013 | LIB-004…007 | 1 → 4 |
| C | Распознавание | META-002, META-003, META-005, META-009 | META-006, META-007, META-010, META-013 | 2–3 |
| D | Плеерное ядро | PLAY-002, PLAY-003 (серийно), PLAY-006 | PLAY-004, PLAY-005, PLAY-007…010 | 2 |
| E | Плеер десктопа | PLAY-DSK-002 (после PLAY-002, PLAY-003, NET-008) | PLAY-DSK-003…007 | 1–2 |
| F | Плеер Android | PLAY-AND-002 (после PLAY-003) | PLAY-AND-003…010 | 1–2 |
| G | Flutter UI | UI-002 (серийно) → UI-003, UI-005, UI-008, UI-011, UI-020, UI-022 | UI-007, UI-009, UI-010, UI-013…017 | 2–4 |
| H | TV | TV-002 → TV-003, TV-004 | TV-005 | 1 |
| I | Синхронизация | SYNC-001 (после LIB-001) → SYNC-002, SYNC-004, SYNC-005 | SYNC-006…012 | 1–2 |
| J | Сервер | SRV-001 (после LIB-001) → SRV-002, SRV-004 | SRV-003, SRV-005…019 | 1–2 |
| K | Twitch-ядро | TWI-001 → TWI-002, TWI-004, TWI-007 | TWI-008…012, TWI-017 | 1–2 |
| L | NAS-ОС (Go, podman) | DIST-002, DIST-004, DIST-013 | DIST-005…018 | 2–3 |
| M | Apple (нужен macOS) | PLAY-APL-001 (после PLAY-003), TV-006 | PLAY-APL-002…011, TV-007…011 | 1–2 |
| N | Дизайн | DSN-002…005, DSN-008, DSN-010 | DSN-006, DSN-009 | 1–2 |
| O | Инфраструктура и бумаги | CI-006, CI-012, PKG-001, PKG-014, PKG-016, QA-001, QA-002, DOC-002, DOC-003, LEGAL-002, LEGAL-003, LEGAL-007, LEGAL-009 | CI-009…011, PKG-002…005 | 2 |
| P | Музыка (после LIB-003 и PLAY-002) | MUS-001, MUS-002 | MUS-003…012 | 1 |

Правила координации полос:
- **Контракты мержатся первыми и серийно:** CORE-005 (модель), LIB-001 (схема БД), PLAY-003 (`PlayerEngine`), SYNC-002 (протокол), SRV-002 (OpenAPI), UI-002 (каркас навигации), TV-002 (фокус-движок). Пока они в работе, зависящие задачи не стартуют.
- Изменения контракта после мержа оформляются отдельной задачей с `parallel: no` и пометкой в PR, какие полосы затронуты.
- Для задач, которым нужно железо (HDR, passthrough, AFR, NVIDIA, Apple TV), агент готовит код и автотесты, а проверку на устройстве закрывает владелец по чек-листу из QA-011.

## 6. Первая волна: стартовать сразу

У этих задач нет открытых deps; они в разных каталогах и не конфликтуют друг с другом.

1. **REPO-001** — каркас монорепо (первым смержить: после него открывается вторая волна).
2. **DOC-001** — ADR 0001–0007.
3. **PLAY-001** — LGPL-сборка FFmpeg для всех таргетов.
4. **PLAY-AND-001** — спайк встраивания плеера в Android с HDR и AFR.
5. **PLAY-DSK-001** — спайк встраивания libmpv во Flutter-десктоп.
6. **DIST-001** — прототип образа Fedora bootc.
7. **META-001** — таксономия, гайд по разметке и формат корпуса.
8. **DSN-001** — инструмент дизайна и структура `design/`.
9. **LEGAL-002** — таблица условий провайдеров метаданных и сервисов.
10. **LEGAL-003** — лицензии данных маппингов аниме.
11. **LEGAL-005** — проверка названия и товарных знаков.
12. **LEGAL-007** — политика конфиденциальности.

**Параллельно владелец:** DEC-001, DEC-002, DEC-007, LEGAL-001 (письмо в TMDB), LEGAL-004, LEGAL-006, COMM-001.

**Вторая волна (сразу после мержа REPO-001):** CORE-001, CORE-005, CI-001, REPO-003, REPO-006…009, REPO-012, META-003, META-005, QA-001, QA-002, DSN-002, COMM-003. После CORE-001 — CORE-002…004; после CORE-002 — UI-001; после CORE-003 — TV-001.

## 7. Внешние сроки: запускать заранее

| Что | Почему долго | Задача | Когда начать |
|---|---|---|---|
| Письменный ответ TMDB | Переписка, сроки не контролируем | LEGAL-001 | Неделя 1 |
| Юридическое заключение по кодекам | Блокирует транскод на сервере и образ ОС | LEGAL-004 → DEC-005 | M1 |
| Заключение по ToS Twitch, регистрация client_id | Нужно до первой публичной сборки с Twitch | LEGAL-006 | M1–M2 |
| Подпись Windows через SignPath | Заявка и проверка проекта | PKG-005 | После первой публичной сборки (M1) |
| Entitlement multicast и CarPlay от Apple | Выдаются по заявке, недели | PKG-012 | Сразу после покупки аккаунта Apple |
| Закрытый тест Google Play | ≥ 12 тестеров и 14 дней обязательны для новых личных аккаунтов | QA-011 → PKG-011 | За 1 месяц до релиза на Android |
| Ревью F-Droid и Flathub | Ручное ревью, воспроизводимые сборки | PKG-010, PKG-003 | За 1–2 месяца до M10 |
| Ответы AniDB, Anime-Lists, Fribb | Энтузиастские проекты, отвечают медленно | LEGAL-002, LEGAL-003 | Неделя 1 |
| Переход на Fedora 46 | Окно в 1–2 месяца на каждую major-версию | DIST-026 | Сразу после выхода новой версии Fedora |

## 8. Сводка по количеству задач

| Workstream | Задач | Workstream | Задач |
|---|---|---|---|
| DEC | 10 | SYNC | 20 |
| REPO | 15 | SRV | 25 |
| CI | 13 | MUS | 20 |
| CORE | 16 | TWI | 51 |
| NET | 25 | DIST | 37 |
| LIB | 28 | DSN | 27 |
| META | 36 | PKG | 26 |
| PLAY | 23 | QA | 27 |
| PLAY-AND | 10 | DOC | 11 |
| PLAY-DSK | 9 | LEGAL | 11 |
| PLAY-APL | 13 | SITE | 7 |
| UI | 64 | COMM | 10 |
| TV | 14 | EXT | 4 |
| | | SUB | 31 |
| | | SOC | 7 |
| | | ECO | 13 |
| | | BUG | 47 |
| | | **Всего** | **650** (640 задач + 10 решений владельца) |

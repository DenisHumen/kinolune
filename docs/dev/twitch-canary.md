<!-- SPDX-License-Identifier: MPL-2.0 -->

# Канарейка Twitch (TWI-020)

Нативный плеер Twitch (TWI-004, TWI-014) живёт на недокументированных точках Twitch: GQL
persisted queries и usher. Twitch меняет их без предупреждения (исследование 06 §2.6–2.7).
Канарейка каждую ночь проверяет их теми же запросами, что и приложение. Когда что-то
сломалось, она открывает issue с типом ошибки и черновиком правки remote-config. Так мы
узнаём о поломке раньше пользователей.

## Что проверяется

Канарейка берёт публичный client id и хэши из опубликованного `config/remote-config.json`.
Флаги Twitch в её копии конфига включены все, kill-switch'и не учитываются, поэтому функция,
выключенная сегодня (например, `twitch.chat_replay`), тоже под присмотром.

| Проверка | Операция | Что значит «ok» |
|---|---|---|
| `live` | `PlaybackAccessToken` → usher | master-плейлист живого канала с видео-вариантами |
| `vod` | `PlaybackAccessToken` → usher | то же для публичного VOD |
| `chapters` | `VideoPlayer_ChapterSelectButtonVideo` | запрос глав (moments) отвечает без ошибки |
| `video_metadata` | `VideoMetadata` | у VOD есть длина |
| `chat_replay` | `VideoCommentsByOffsetOrCursor` | страница чата около 0:30 VOD |
| `clip` | `VideoAccessToken_Clip` | клип за неделю у канала из топа: подписанные MP4 с хоста CDN, который пускает ядро (BUG-065) |
| `panels` | `ChannelPanels` | панели канала (если хэш есть в конфиге, иначе `skip`) |

Каналы и VOD канарейка находит сама: обычный GQL-запрос отдаёт топ эфиров и последний архив
каждого канала (и один клип канала за неделю). Если канал ушёл из эфира, VOD удалён или доступен только подписчикам
(`unavailable`, `not_found`, `usher_403`), берётся следующий кандидат, максимум три. Ошибка
считается, только если отказали все. Ошибки, не зависящие от канала (`gql_hash_invalid`,
`integrity_required`, прочие ошибки GQL, `decode`), — сбой сразу. Сетевая ошибка
повторяется один раз. Если не удался сам поиск эфиров, это тоже сбой (`discovery`): иначе все
проверки были бы пропущены, и ночь выглядела бы зелёной.

Канарейка только читает: без входа в Twitch, без Helix, без секретов, без обхода рекламы и
ограничений. В отчёт не попадают токены, подписи и адреса медиа.

## Как устроено

- `core/crates/pa-twitch/examples/twitch_canary.rs` — проверки через код крейта (тот же
  разбор ошибок, что в приложении). Пишет JSON-отчёт: на каждую проверку имя, операцию,
  `ok`/`fail`/`skip`, тип ошибки и короткую деталь.
- `tools/ci/twitch_canary_issue.py` — из отчёта делает issue (метка `twitch-canary`). Если
  открыт issue с тем же заголовком, добавляет в него комментарий, а не плодит новые. В issue:
  таблица проверок, что значит каждый тип ошибки, что затронуто в приложении и неподписанный
  черновик конфига. В черновике следующий `serial` (после `tools/remote-config/remote-config.next.json`,
  если там уже лежит подготовленный) и сломанная функция выключена:

  | Операция | Правка в черновике |
  |---|---|
  | `PlaybackAccessToken` | `twitch.gql_playback: false`, `player: embed` — приложение уходит на встроенный плеер Twitch |
  | `VideoPlayer_ChapterSelectButtonVideo` | `twitch.chapters_gql: false` |
  | `VideoMetadata` | хэш убран из `persisted_queries` (главы работают и без него) |
  | `VideoCommentsByOffsetOrCursor` | `twitch.chat_replay: false` |
  | `ChannelPanels` | `twitch.panels_gql: false` |
  | `VideoAccessToken_Clip` | хэш убран из `persisted_queries` (клипы — во встроенном плеере Twitch) |

  Подписывает черновик **только владелец** своим ключом офлайн
  ([remote-config.md](remote-config.md)). Если новый хэш найден (streamlink, yt-dlp или
  DevTools на twitch.tv), вместо выключения обновляют `twitch.persisted_queries`.

  Как найти хэш (проверено 2026-12-11 на `ChannelPanels`): открыть нужную страницу twitch.tv
  без входа, в консоли обернуть `window.fetch` и записывать `operationName` и
  `extensions.persistedQuery.sha256Hash` у запросов к `gql.twitch.tv`, затем перейти на
  страницу внутри приложения сайта (клик по ссылке, не перезагрузка) — запрос уйдёт уже через
  обёртку. Считать хэш самому по тексту запроса из бандла не получается: веб-клиент Twitch
  хэширует документ после своих преобразований, и `sha256(print(doc))` (даже с `__typename`)
  сервер не знает. Новый хэш проверить одним `curl` к `gql.twitch.tv` с публичным client id,
  затем прогнать канарейку с `--config tools/remote-config/remote-config.next.json`.
- `.github/workflows/twitch-canary.yml` — ночью (`37 3 * * *` UTC) и вручную. Триггера
  `pull_request` нет, так что PR за канарейку не платят. Задача `canary` собирает и запускает
  пример с токеном только на чтение. Маленькая задача `report` запускает скрипт с
  `issues: write`. Обе идут только на облачных раннерах GitHub: прокси собственного раннера не
  пускает к Twitch, а токен на запись туда не попадает никогда (ADR-0197). Отчёт хранится как
  артефакт `twitch-canary-report` 30 дней.

Что делать, когда канарейка упала, по шагам — [runbooks/twitch-broken.md](runbooks/twitch-broken.md).

## Учебная проверка

Испорченный хэш должен открыть issue (критерий TWI-020):

```sh
gh workflow run twitch-canary.yml -R DenisHumen/kinolune -f break_hash=PlaybackAccessToken
```

Канарейка подставляет вместо хэша операции заведомо неверный. Проверки `live` и `vod` падают с
`gql_hash_invalid`, и открывается issue «Канарейка Twitch (учебная проверка, --break-hash
PlaybackAccessToken): gql_hash_invalid» с черновиком, где плеер переведён на embed. Конфиг
трогать не нужно, issue закрывают.

## Локально

```sh
cargo run -p pa-twitch --example twitch_canary --features pa-flavor/full -- \
  --config config/remote-config.json --out /tmp/canary.json
python3 tools/ci/twitch_canary_issue.py --report /tmp/canary.json --dry-run
```

`--live <login>` и `--vod <id>` задают цели вручную; с `--vod` проверка `chapters` пропускается
(ей нужен канал VOD из поиска). `--config tools/remote-config/remote-config.next.json`
проверяет подготовленный, ещё не подписанный конфиг перед подписью. `--dry-run` печатает
заголовок и текст issue вместо публикации.

Подробные ручные проверки на живом Twitch (плеер, прокси, главы, чат-replay с выводом
вариантов) — в `core/crates/pa-twitch/tests/real_twitch.rs`.

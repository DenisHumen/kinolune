<!-- SPDX-License-Identifier: MPL-2.0 -->
# pa-eval — eval-раннер распознавания

Прогоняет распознаватель по корпусу [`recognition-eval`](../../recognition-eval/README.md), считает метрики из исследования [03 §6.2](../../../docs/research/03-metadata-recognition.md) и пишет отчёт в JSON и Markdown (задача META-003). Работает офлайн: ответы провайдеров берутся из записанной «кассеты» (record/replay), поэтому отчёт воспроизводится побайтно.

## Запуск

```bash
# отчёт в stdout (Markdown)
cargo run -p pa-eval -- run tools/recognition-eval/examples/examples.jsonl

# отчёт в файлы, с кассетой ответов провайдеров
cargo run -p pa-eval -- run --recognizer naive --tape tape.jsonl \
    --json report.json --md report.md corpus/dev/*.jsonl

# сравнение с сохранённым бейзлайном (CI): код выхода 1 при регрессе
cargo run -p pa-eval -- compare --baseline baselines/main.json --current report.json \
    --max-silent-regression-pp 0.2 --md diff.md
```

Что изменение делает с распознаванием целиком — `tools/recognition-eval/compare.sh BASE_DIR OUT.md` (см. [README корпуса](../../recognition-eval/README.md#проверка-на-pr)). `compare --brief` пишет только то, что изменилось.

Опции `run`: `--recognizer naive|parser|abstain|scorer|tmdb` (по умолчанию `naive`; `parser` — разбор имён парсером `pa-recognition` без поиска работы; `scorer` — скорер v0 `pa_recognition::score` поверх локального индекса названий, META-026, индекс задаётся `--anime FILE` и `--catalog FILE` как у `candidates`; `--signals FILE` пишет JSONL с признаками и альтернативами каждого решения для разбора ошибок; `tmdb` — матчер медиатеки META-013: группы папок, работы и поиск TMDB из `pa-catalog`, см. [бейзлайны](../../recognition-eval/baselines/v0/README.md)), `--tape FILE`, `--synthetic-tmdb FILE` (синтетический поиск `tmdb/search` по JSONL записей `TitleRecord`, не данные TMDB), `--record-tmdb FILE` (записать кассету с живого TMDB, ключ из `TMDB_API_KEY`; кассету не коммитить — условия TMDB), `--kinds movie,show` (считать метрики только по элементам с работами этих типов; западное подмножество), `--misses FILE` (записать запросы, которых нет на кассете, — по ним строится кассета), `--threshold X` (порог авто, по умолчанию 0.9), `--no-validate` (не проверять корпус валидатором META-001). Код выхода: 0 — ок, 1 — регресс (`compare`), 2 — ошибка аргументов, ввода-вывода или невалидный корпус.

## Кандидаты (META-007)

```bash
# recall@k локального индекса названий, без провайдеров
cargo run -p pa-eval -- candidates --anime tools/anime-mappings/dist/anime-offline-ids.jsonl \
    --catalog tools/recognition-eval/baselines/v0/title-catalog.jsonl \
    --json candidates.json --md candidates.md corpus/train.jsonl corpus/dev.jsonl
```

Опции `candidates`: `--anime FILE` (встроенная база anime-offline-database — бандл `anime-offline-ids.jsonl` или исходный JSONL), `--catalog FILE` (можно несколько; JSONL записей `pa_recognition::title::TitleRecord`, например кэш TMDB), `--k 1,3,5,10`, `--no-validate`. Элемент — размеченный файл, у работы которого есть внешние ID; найден на `k`, если в топ-k есть запись с той же работой (то же правило совпадения ID, что у метрик идентификации). Отчёт: recall@k и MRR в целом, по сплитам, категориям, типам работ и ролям файлов, плюс список промахов.

## Тест-кейсы guessit и anitomy (META-023)

```bash
tools/recognition-eval/external/run.sh --md report.md      # = fetch.sh + pa-eval external
cargo run -p pa-eval -- external --guessit episodes.yml --guessit movies.yml \
    --anitomy data.json --min-case-pct 85 --md report.md --misses misses.jsonl
```

`external` переводит ожидания guessit (YAML-наборы `episodes.yml`, `movies.yml`, `various.yml`) и anitomy (`test/data.json`) в поля `parse`-блока корпуса и считает точность парсера `pa-recognition` по полям `title`, `year`, `season`, `episodes`, `absolute`, `release_group`, `resolution`, `source`: по каждому набору, по полям и долю кейсов, где совпали все поля (top-1 и N-best). Опции: `--guessit FILE` (можно несколько), `--anitomy FILE`, `--source TEXT` (подпись источника в отчёте), `--min-case-pct X` (код выхода 1, если доля кейсов guessit ниже), `--cases FILE` и `--misses FILE` (JSONL сконвертированных кейсов и промахов — содержат чужие данные, только в игнорируемый кэш). Сами кейсы в репозиторий не попадают, правила сравнения и итог — в [`tools/recognition-eval/external/`](../../recognition-eval/external/README.md).

## Как подключить распознаватель

Раннер вызывает трейт `pa_eval::Recognizer`:

```rust
pub trait Recognizer {
    fn name(&self) -> &str;
    fn recognize(&mut self, case: &CaseInput, provider: &mut dyn Provider) -> Vec<FilePrediction>;
}
```

- `CaseInput` — только вход кейса (пути, размеры, длительности, языки, хэши, теги контейнера). Разметку и категории распознаватель не видит.
- `FilePrediction` на каждый файл или каталог диска: `work` (ID работы или `None` — «не знаю»), `episodes` (позиции в любых схемах нумерации), `confidence` в `[0, 1]`, `parse` (разбор имени для метрик парсера).
- Все сетевые запросы — только через `provider`. Распознаватель обязан быть детерминированным: без часов и случайности.

Встроенные бейзлайны нужны, чтобы раннер был проверяем до появления настоящего пайплайна: `abstain` (всё уходит в ручную очередь) и `naive` (грубый разбор имени, один запрос `tmdb/search`, топ-1). Парсер META-005 и пайплайн `pa-recognition` подключаются адаптером к этому трейту.

## Record/replay

Запрос к провайдеру — `ProviderRequest { provider, endpoint, params }`. Кассета — JSONL, строка `{"request": …, "response": …}`, отсортирована по каноническому JSON запроса. `RecordingProvider` оборачивает живой провайдер (META-009 и далее) и пишет кассету, `ReplayProvider` отвечает из неё; запрос, которого нет на кассете, — промах (`tape_misses` в отчёте). Ответ поиска для бейзлайна `naive` нормализован: `{"results": [{"kind", "title", "year", "ids"}]}`.

## Сверка позиций корпуса (META-025)

`pa-eval positions --plan PLAN.json --tape TAPE.jsonl [--live] --out VERDICTS.json [--checked ДАТА]` сверяет позиции эпизодов из `draft`-записей корпуса v0 с провайдерами. План пишет генератор (`generate.py --plan`): сезоны сериалов с эпизодами и датами эфира TVmaze и записи AniDB с местом их серий в сезоне TMDB и в абсолютном порядке TheTVDB по правилам `titles.yaml`.

- Сезон сериала подтверждён, если каждый эпизод TVmaze есть в сезоне TMDB под тем же номером и даты эфира расходятся не больше чем на день.
- Запись аниме подтверждена, если весь её диапазон есть в сезоне TMDB (или в абсолютном порядке TheTVDB), первая серия вышла не дальше года от года записи, а запись, которой сезон заканчивается, заканчивает его ровно (кроме длинных онгоингов).
- Ответы берутся из кассеты; с `--live` недостающие запросы уходят к живым TMDB (`TMDB_API_KEY`) и TheTVDB (`TVDB_API_KEY`, `TVDB_PIN`) и дописываются в кассету. Ответ «не найдено» тоже записывается, поэтому повтор даёт те же вердикты. Кассета содержит данные провайдеров: только локально, не коммитить.
- Результат — файл вердиктов: `verified`, `disputed` с короткой заметкой или `unchecked` для каждого сезона сериала и каждой записи AniDB. Код выхода 1, если что-то осталось `unchecked`.

Всё вместе (план, сверка, перегенерация корпуса, бейзлайны, `corpus-validate --strict`) запускает `tools/recognition-eval/corpus/gen/real-positions.sh`.

## Метрики

Элемент — размеченный файл (или каталог диска). Метрики идентификации считаются по **оцениваемым** элементам: у файла есть работа, а у работы — хотя бы один внешний ID.

| Метрика | Определение |
|---|---|
| Решение | `auto` — работа предсказана с `confidence ≥ порога`; `review` — ниже порога; `manual` — распознаватель воздержался |
| Верная работа | есть общее пространство ID, и во всех общих пространствах значения совпадают |
| Precision@auto | верные авто / все авто |
| Coverage | авто / оцениваемые |
| Recall | верные авто / оцениваемые |
| **Тихие ошибки** | неверные авто / оцениваемые — главный KPI (цель ≤ 0,5 %) |
| ECE, reliability | 10 равных корзин уверенности по элементам с предсказанной работой |
| Нагрузка | доли `review` и `manual` |
| Эпизоды | по каждой схеме (`tmdb`, `tvdb_aired`, `tvdb_dvd`, `tvdb_absolute`, `anidb`, `tmdb_group`): схема размечена, если она есть у всех эпизодов файла; верно — при верном авто-матче и совпадении набора позиций |
| Парсинг | точность по каждому размеченному полю `parse` (название — после нормализации); `number` — номер эпизода без учёта схемы (`episodes` или `absolute`): голое `- 35` пишется одинаково в обеих схемах, выбрать схему может только матчер. В разрезе по категориям «строго» — все поля, кроме `number`; «номер без схемы» — все, кроме `episodes` и `absolute` |
| Производительность | число запросов к провайдерам и на 1 000 файлов, промахи кассеты |

Всё считается целиком, по категориям A1–A17 и по типам (`movie`, `show`, `anime`). Время работы печатается в stderr и в отчёт не входит, иначе он не был бы воспроизводимым.

## Отчёт и сравнение

JSON-отчёт содержит сводные метрики, разрезы и исход по каждому элементу (`items`, отсортированы по `case_id`, `path`) — по ним `compare` строит список новых тихих ошибок, новых ошибок и исправлений. Регресс — рост доли тихих ошибок больше чем на `--max-silent-regression-pp` п. п. (по умолчанию 0,2) в целом или в любой категории. В отчёте нет времени, абсолютных путей и случайного порядка: доли округлены до 6 знаков, словари отсортированы.

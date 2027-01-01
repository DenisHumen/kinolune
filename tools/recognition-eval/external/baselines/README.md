<!-- SPDX-License-Identifier: MPL-2.0 -->
# Внешние бейзлайны распознавания (META-004)

Как получены сравнения с guessit, hunch и Jellyfin ([research 03 §6.3](../../../../docs/research/03-metadata-recognition.md)). Отчёт и выводы — [`baselines/v0/meta004.md`](../../baselines/v0/meta004.md).

Чужие программы никогда не запускаются внутри `pa-eval` и не попадают в продукт или Cargo.lock. Их выход записывается один раз в фикстуру рядом с отчётами, а `pa-eval` только оценивает его — офлайн и побайтно воспроизводимо (`corpus/gen/baselines.sh`).

| Файл | Что делает |
|---|---|
| `record.sh` | записывает разборы guessit и hunch для всех путей корпуса → `baselines/v0/meta004-{guessit,hunch}.parses.jsonl`; нужна сеть (PyPI, crates.io), версии закреплены в скрипте |
| `guessit_parses.py` | guessit (LGPL-3.0) по путям корпуса; запускается только во временном venv из `record.sh` |
| `hunch_driver.rs` | hunch (MIT) с контекстом соседних файлов папки; `record.sh` собирает его отдельным крейтом в `../.cache/` |
| `convert.py` | свойства в стиле guessit → поля `parse` корпуса; одно правило для обоих парсеров: эпизод без сезона — абсолютный номер |
| `jellyfin.py` | Jellyfin: дерево заглушек (`stubs`), настройка и скан через API (`scan`), конвертер в предсказания (`convert`) |
| `versus.py` | DOC-010: всё сравнение с Jellyfin одной командой — файлы, контейнер, настройка, скан, Kinolune на тех же именах, отчёт |
| `versus_report.py` | подсчёт и русский текст отчёта для `versus.py` |
| `summary.py` | сводная таблица «где проваливаются» по категориям → `baselines/v0/meta004-categories.md` |
| `test_baselines.py` | офлайн-тесты помощников (`python3 -B -m unittest discover -s tools/recognition-eval/external/baselines -p 'test_*.py'`) |

## Форматы фикстур

Одна строка — один кейс корпуса. Ключ — весь список путей кейса: один и тот же путь встречается в разных кейсах, а hunch с контекстом соседей может разобрать его по-разному.

```text
meta004-<parser>.parses.jsonl      {"case": id, "files": [{"path", "type": movie|episode, "parse": {title, year, season, episodes, absolute, part, release_group, crc32, version}}]}
meta004-jellyfin.predictions.jsonl {"case": id, "files": [{"path", "work": {"kind", "ids"}, "episodes": [...], "confidence"}]}
```

Оценка: `pa-eval run --recognizer search --parses FILE --name NAME` (наивный поиск TMDB, первый результат) и `pa-eval run --recognizer recorded --predictions FILE --name NAME`. Без `--parses` `search` берёт продуктовый парсер — для сравнения вклада парсера.

## guessit и hunch

```bash
tools/recognition-eval/external/baselines/record.sh     # сеть; пишет две фикстуры
tools/recognition-eval/corpus/gen/baselines.sh          # офлайн; отчёты и сводка
```

Фикстуры привязаны к путям корпуса: после изменения корпуса (`generate.py`) их нужно записать заново, иначе изменившиеся кейсы оцениваются как отказ.

## Kinolune и Jellyfin одной командой (DOC-010)

```bash
python tools/recognition-eval/external/baselines/versus.py                              # скан на русском, заводские настройки
python tools/recognition-eval/external/baselines/versus.py --runs ru,en,ru+mixed,en+mixed   # скан каждого — около получаса
python tools/recognition-eval/external/baselines/versus.py --offline                    # пересчитать отчёт по записанным ответам
```

Нужны Python 3.9+, Docker с интернетом и cargo (или готовый `pa-eval` в `PA_EVAL`). Ключи не нужны. Работает и в Windows: дерево файлов создаётся в томе Docker программой ffmpeg из образа Jellyfin, поэтому имена, запрещённые в Windows, не теряются. Контейнеры `kinolune-versus-*` и том скрипт удаляет за собой, в том числе после сбоя.

Отчёт — [`docs/qa/recognition-versus.md`](../../../../docs/qa/recognition-versus.md) и `.json` рядом. Ответы Jellyfin записываются в [`baselines/versus/`](../../baselines/versus/): пути корпуса, идентификаторы и номера серий, плюс `runs.json` с версией, образом, датой и источниками.

- **Ключ TMDB.** Если в окружении есть `TMDB_API_KEY`, Kinolune тоже ищет в настоящем TMDB; его ответы остаются в `.tmdb-tapes/` и не публикуются. Без ключа он ищет в синтетическом TMDB корпуса, и отчёт говорит об этом прямо.
- **Часть корпуса.** `--limit N` берёт N кейсов с наименьшим SHA-256 от номера: подобрать выгодные имена нельзя.
- **Plex, Infuse и другие.** Ответы, записанные в том же виде, добавляются столбцом: `--offline --extra "Plex=plex.predictions.jsonl"`.
- **AniDB.** AniDB ограничивает частые запросы. Прогон, где плагин получил данные меньше чем по половине сериалов аниме или неудачных запросов больше 50, отмечается как «не измерено»: так вышло 01.01.2027 (272 неудачных, 163 сериала из 274).

Ниже — прежний порядок META-004 по шагам: он нужен, чтобы повторить именно тот замер.

## Jellyfin по шагам (META-004)

Прогон требует Docker и выход контейнера в интернет: к TMDB (встроенный ключ Jellyfin, своего не нужно) и, для второго прогона, к AniDB. Последний раз — 24.12.2026 (с AniDB — 23.12.2026), Jellyfin 10.10.7: заглушки собираются за 3 минуты, скан только с TMDB идёт 5 минут, с AniDB — 15 (плагин сам держит паузы между запросами). Последовательность на машине с Docker:

```bash
cd tools/recognition-eval
python3 external/baselines/jellyfin.py stubs --jobs 6 --out ~/jf-media corpus/v0/*.jsonl   # ffmpeg, 5 631 файл, ~600 МБ
docker run -d --name pa-test-META-004-jellyfin --memory 4g --cpus 5 -p 127.0.0.1:8096:8096 \
    -v ~/jf-media:/media:ro jellyfin/jellyfin:10.10.7
python3 external/baselines/jellyfin.py scan --stubs ~/jf-media --out ~/jf-items.json   # только TMDB
python3 external/baselines/jellyfin.py convert --manifest ~/jf-media/manifest.json \
    --items ~/jf-items.json --out baselines/v0/meta004-jellyfin.predictions.jsonl corpus/v0/*.jsonl
corpus/gen/baselines.sh                                                         # Jellyfin попадёт в сводку
docker rm -f -v pa-test-META-004-jellyfin
```

Второй прогон «TMDB + AniDB» — тот же порядок в новом контейнере. До первого запуска распаковать в `/config/plugins/AniDB_10.0.0.0/` официальный плагин (`anidb_10.0.0.0.zip` из каталога repo.jellyfin.org, для ветки 10.10), сканировать с `--anidb`, фикстуру назвать `meta004-jellyfin-anidb.predictions.jsonl`. AniDB ставится первым источником только в библиотеках, в имени папки которых есть «anime» или «аниме». Много раз подряд не запускать: AniDB блокирует адрес за частые запросы. Ошибки при этом нет, скан просто проходит без его данных. Поэтому после скана посчитать сериалы с идентификатором AniDB: их должны быть сотни; 24.12.2026, через день после прошлого скана, вышло 26 из 443, и запись не взяли.

`scan --dump-only` заново снимает выдачу с уже просканированного сервера. В записи — только пути корпуса, идентификаторы и номера; названия и описания из TMDB и AniDB не публикуются, выгрузка `jf-items.json` остаётся на машине.

Как раскладываются файлы: пути корпуса повторяются в разных кейсах, поэтому кейсы разнесены по слоям `L<n>` без общих путей; кейс идёт в библиотеку `movies`, если все его работы — фильмы (в том числе аниме-фильмы), иначе в `tvshows`; корень библиотеки — первый компонент пути (`Anime/`, `TV/`, `Downloads/`…), то есть общая папка, которую добавил бы пользователь. Получается 60 библиотек. Заглушки: чёрное видео 64×36 при 1 кадре в секунду, секунда тишины на каждый язык аудио, субтитры на каждый язык (только Matroska), длительность — из корпуса; служебные файлы BDMV/VIDEO_TS, `.nfo`, `.iso` создаются пустыми. У Jellyfin нет уверенности: всё, что он сопоставил, — авто-решение с уверенностью 1.0, остальное — отказ.

Что легко прочитать в выдаче Jellyfin неверно (на первом прогоне из-за этого у него выходило 41 % вместо 70 %):

- у `Show - 329.mkv` есть номер и нет сезона, это не «без номера»;
- один сериал из нескольких библиотек список отдаёт одной записью, а серии остальных ссылаются на сериал, которого в списке нет;
- у диска (`BDMV`, `VIDEO_TS`) путь записи — папка, а не файл;
- вторая часть (`cd2`), другая версия файла и трейлеры лежат внутри карточки, а не отдельными записями;
- номера TVDB идут без префикса `series:`.

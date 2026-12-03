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

## Jellyfin (не прогнан)

Прогон требует Docker и выход контейнера в интернет к TMDB (встроенный ключ Jellyfin, своего ключа не нужно). Последовательность на машине с Docker:

```bash
cd tools/recognition-eval
python3 external/baselines/jellyfin.py stubs --out /tmp/jf-media corpus/v0/*.jsonl   # ffmpeg, ~5,6 тыс. файлов, ~1 ГБ
docker run -d --name pa-test-META-004-jellyfin -p 127.0.0.1:8096:8096 \
    -v /tmp/jf-media:/media:ro jellyfin/jellyfin:10.10.7
python3 external/baselines/jellyfin.py scan --stubs /tmp/jf-media --out /tmp/jf-items.json   # только TMDB
python3 external/baselines/jellyfin.py convert --manifest /tmp/jf-media/manifest.json \
    --items /tmp/jf-items.json --out baselines/v0/meta004-jellyfin.predictions.jsonl corpus/v0/*.jsonl
corpus/gen/baselines.sh                                                         # Jellyfin попадёт в сводку
docker rm -f pa-test-META-004-jellyfin
```

Второй прогон «TMDB + AniDB» — тот же порядок в новом контейнере с установленным плагином AniDB и `scan --anidb`; фикстуру назвать `meta004-jellyfin-anidb.predictions.jsonl` и добавить её в `baselines.sh`.

Как раскладываются файлы: пути корпуса повторяются в разных кейсах, поэтому кейсы разнесены по слоям `L<n>` без общих путей; кейс идёт в библиотеку `tvshows`, если среди его работ есть сериал или аниме, иначе в `movies`; корень библиотеки — первый компонент пути (`Anime/`, `TV/`, `Downloads/`…), то есть общая папка, которую добавил бы пользователь. Получается 62 библиотеки. Заглушки: чёрное видео 64×36 при 1 кадре в секунду, секунда тишины на каждый язык аудио, субтитры на каждый язык (только Matroska), длительность — из корпуса; служебные файлы BDMV/VIDEO_TS, `.nfo`, `.iso` создаются пустыми. У Jellyfin нет уверенности: всё, что он сопоставил, — авто-решение с уверенностью 1.0, остальное — отказ.

Что не проверено: команды `scan` (мастер первого запуска, `/Library/VirtualFolders`, ожидание задачи `RefreshLibrary`) написаны по API Jellyfin 10.10 и на живом сервере не запускались; тесты покрывают раскладку, команды ffmpeg и конвертер на рукописном ответе API.

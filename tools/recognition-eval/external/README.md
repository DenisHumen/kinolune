<!-- SPDX-License-Identifier: MPL-2.0 -->
# Парсер на тест-кейсах guessit и anitomy (META-023)

Замер продуктового парсера имён `pa-recognition::parse` на тест-кейсах двух открытых парсеров:

| Набор | Лицензия | Файлы | Ревизия |
|---|---|---|---|
| [guessit](https://github.com/guessit-io/guessit) | LGPL-3.0 | `guessit/test/episodes.yml`, `movies.yml`, `various.yml` | `6eb95dc39931` |
| [anitomy](https://github.com/erengy/anitomy) | MPL-2.0 | `test/data.json` | `8498b538f5dd` |

**Кейсы в репозиторий не попадают** ([ADR-0182](../../../docs/adr/0182-external-parser-test-cases-fetched.md)): `fetch.sh` скачивает их по закреплённым коммитам с проверкой SHA-256 в `.cache/` (в `.gitignore`). Здесь лежат только скрипты и отчёт с агрегатами ([`report.md`](report.md)). Код guessit и anitomy в парсере не используется: правила написаны заново по наблюдаемым соглашениям имён.

## Запуск

```bash
tools/recognition-eval/external/run.sh                       # отчёт в stdout, порог 85 %
tools/recognition-eval/external/run.sh --md tools/recognition-eval/external/report.md
tools/recognition-eval/external/run.sh --misses tools/recognition-eval/external/.cache/misses.jsonl
```

`run.sh` = `fetch.sh` + `pa-eval external … --min-case-pct 85`. Код выхода 1 — доля кейсов guessit ниже порога (`MIN_CASE_PCT`). В CI это workflow [`parser-external.yml`](../../../.github/workflows/parser-external.yml): он запускается на PR, которые трогают `pa-recognition`, `pa-eval` или эту папку.

## Как считается

- Конвертер переводит ожидания в поля `parse`-блока корпуса: guessit `title`, `year`, `season`, `episode`, `absolute_episode`, `release_group`, `screen_size`, `source`; anitomy `title`, `year`, `season`, `episode`, `release_group`, `video_resolution`, `source`.
- Сравниваются только поля, которые есть в ожидании. Строки — без учёта регистра и лишних пробелов, списки — как множества чисел.
- `source` и `resolution` обеих сторон сводятся к одному словарю: guessit пишет `Blu-ray`, `Web`, `720p`, наш парсер и anitomy — как в имени (`BDRip`, `WEB-DL`, `1280x720`).
- У guessit нет абсолютной нумерации: ожидаемый `episode` без `season` засчитывается и нашим `absolute`, если `episodes` пуст (`Show - 105`). Ожидаемый список сезонов засчитывается нашим `seasons` (паки `S01-S05`).
- Пропускаются негативные кейсы guessit (`? -name`), кейсы с нестандартными опциями guessit (`options:`) и кейсы без сравниваемых полей.
- **Кейс засчитан**, если совпали все его сравниваемые поля в лучшей гипотезе (top-1); N-best — в любой гипотезе.

## Итог

| | До (парсер 0.3.1) | После (парсер 0.4.0) |
|---|---:|---:|
| guessit, кейсы top-1 | 49,2 % | 85,4 % |
| guessit, поля | 78,1 % | 94,6 % |
| anitomy, кейсы top-1 | 49,0 % | 55,4 % |
| anitomy, поля | 81,7 % | 84,1 % |

Подробно по наборам и полям — [`report.md`](report.md).

Остаток промахов guessit — в основном места, где проект решил иначе, и они закреплены нашими тестами: полное имя аниме-записи `Title - Subtitle - 05` и `Title Season 3 - 11` (так их называет AniDB), `The Office US`, группа без трекерного тега (`LOL`, не `LOL[ettv]`), сезон из папки `Show season 2/` поверх `s1` в имени файла, `The Godfather Part III` целиком. Остальное — редкие формы (`James_Bond-f21-…`, `VR.180`, номера дисков, обфусцированные имена без папки).

## Бейзлайны guessit, hunch и Jellyfin (META-004)

Выход самих парсеров на путях корпуса и сравнение с Kinolune по категориям — [`baselines/`](baselines/README.md), отчёт — [`../baselines/v0/meta004.md`](../baselines/v0/meta004.md).

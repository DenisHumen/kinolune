# SPDX-License-Identifier: MPL-2.0
"""DOC-010: numbers and text of the comparison made by versus.py.

`build` turns the outcomes of `pa-eval run` into one JSON value, `markdown`
turns that value into the Russian report. Every number and every conclusion
comes from the value: nothing is written by hand, so a new run cannot leave an
old sentence behind.
"""

import datetime
import re

from summary import fully_right, tally

# What Jellyfin can answer with out of the box. A label without any of these
# (an OVA known to AniDB only) cannot be checked, whoever answers.
COMMON_IDS = ("tmdb", "imdb", "tvdb")
NOT_MEASURED = {
    "Plex": "нужна учётная запись Plex, без неё сервер не настраивается",
    "Infuse": "работает только на устройствах Apple и не отдаёт решения через API",
}
KINDS = {"movie": "фильмы", "show": "сериалы", "anime": "аниме"}


def comparable(cases):
    """(case, path) of the labelled files whose work has a common id."""
    out = set()
    for case in cases:
        works = {w["ref"]: w.get("ids") or {} for w in case["labels"]["works"]}
        for file in case["labels"]["files"]:
            ids = works.get(file.get("work"), {})
            if any(ids.get(k) for k in COMMON_IDS):
                out.add((case["id"], file["path"]))
    return out


def counts(items):
    t = tally(items)
    return {"files": t["n"], "right": t["right"], "silent": t["silent"], "full": t["full"],
            "undecided": t["n"] - t["right"] - t["silent"]}


def cuts(items, split_of, codes):
    return {
        "all": counts(items),
        "test": counts([i for i in items if split_of[i["case_id"]] == "test"]),
        "categories": {c: counts([i for i in items if c in i["categories"]]) for c in codes},
        "kinds": {k: counts([i for i in items if i.get("kind") == k]) for k in KINDS},
    }


def read_real(path):
    """{group: (files, right, silent)} from a committed `tmdb-real*` report:
    its tape is TMDB data and stays with whoever recorded it."""
    out = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            m = re.match(r"\| (всё|A\d+|movie|show) \| \d+ \| (\d+) \|(.+)\|$", line.strip())
            if not m or m[1] in out:
                continue
            cells = [c.strip() for c in m[3].split("|")]
            files, recall = int(m[2]), float(cells[2].split()[0])
            silent = int(re.search(r"\((\d+)\)", cells[3])[1])
            out[m[1]] = (files, round(files * recall / 100), silent)
    return out


def same_tmdb(real, runs, split_of, codes):
    """Films and series only, the right work only: what was measured for
    Kinolune on the real TMDB. `runs`: {name: items} of Jellyfin."""
    out = {}
    for split, groups in real.items():
        rows = {}
        for group in ["всё", "movie", "show", *codes]:
            if group not in groups:
                continue
            files, right, silent = groups[group]
            rows[group] = {"kinolune": {"files": files, "right": right, "silent": silent}}
            for name, items in runs.items():
                j = counts([i for i in items if i.get("kind") in ("movie", "show")
                            and (split_of[i["case_id"]] == "test") == (split == "test")
                            and (group in ("всё", i.get("kind")) or group in i["categories"])])
                rows[group][name] = {k: j[k] for k in ("files", "right", "silent")}
        out[split] = rows
    return out


def outcome(item):
    if item["work"] == "wrong" and item["decision"] == "auto":
        return "wrong"
    if item["decision"] == "review":
        return "review"
    if item["decision"] == "manual":
        return "none"
    return "episode"


def lost_cases(kinolune, runs):
    """Cases with files some run of Jellyfin got fully right and Kinolune did not."""
    theirs = {}
    for name, items in runs.items():
        for i in items:
            if fully_right(i):
                theirs.setdefault((i["case_id"], i["path"]), []).append(name)
    lost = {}
    for i in kinolune:
        by = theirs.get((i["case_id"], i["path"]))
        if by and not fully_right(i):
            row = lost.setdefault((i["case_id"], outcome(i)), {
                "case": i["case_id"], "categories": i["categories"], "outcome": outcome(i),
                "files": 0, "example": i["path"], "right_in": set()})
            row["files"] += 1
            row["right_in"] |= set(by)
    for row in lost.values():
        row["right_in"] = [name for name in runs if name in row["right_in"]]
    order = {"wrong": 0, "episode": 1, "none": 2, "review": 3}
    return sorted(lost.values(), key=lambda r: (order[r["outcome"]], -r["files"], r["case"]))


def share(part, whole):
    return part / whole if whole else 0.0


def beaten(ours, runs, good):
    """Where a run of Jellyfin is better: the best one for each measure.
    `good` is the measure that should be high; silent errors should be low."""
    out = []
    for key, sign in ((good, 1), ("silent", -1)):
        mine = sign * share(ours[key], ours["files"])
        best, name = max(((sign * share(c[key], c["files"]), n) for n, c in runs.items()),
                         key=lambda x: x[0])
        if best > mine + 1e-9:
            out.append({"measure": key, "run": name, "kinolune": share(ours[key], ours["files"]),
                        "jellyfin": sign * best})
    return out


def lost_categories(ours, runs):
    """`runs`: the measured systems of Jellyfin."""
    out = []
    for code, mine in ours["categories"].items():
        where = beaten(mine, {s["name"]: s["categories"][code] for s in runs}, "full")
        if where:
            out.append({"category": code, "beaten": where})
    return out


def lost_same_tmdb(tables):
    out = []
    for split, rows in tables.items():
        for group, row in rows.items():
            runs = {name: c for name, c in row.items() if name != "kinolune"}
            where = beaten(row["kinolune"], runs, "right")
            if where:
                out.append({"split": split, "group": group, "beaten": where})
    return out


def build(cases, split_of, taxonomy, kinolune, jellyfin, extra, real, corpus):
    fair = comparable(cases)
    scored = sum(i["work"] != "unscorable" for i in kinolune[1])

    def keep(items):
        return [i for i in items if (i["case_id"], i["path"]) in fair]

    names = {c["code"]: c["name_ru"] for c in taxonomy["categories"]}
    codes = sorted(names, key=lambda c: int(c[1:]))
    about, ours = kinolune[0], keep(kinolune[1])
    runs = [(info, keep(items)) for info, items in jellyfin]
    systems = [{"name": "Kinolune", "measured": True, "about": about,
                **cuts(ours, split_of, codes)}]
    for info, items in runs:
        row = {"name": f"Jellyfin, {info['run']}", "measured": info["valid"], "about": info}
        if info["valid"]:
            row.update(cuts(items, split_of, codes))
        else:
            row["reason"] = f"неудачных запросов к источникам: {info['provider_errors']}"
            if "anidb_series" in info:
                named, series = info["anidb_series"]
                row["reason"] += (f", AniDB ответил только по {named} сериалам из {series} "
                                  "(он ограничивает частые запросы)")
            row["reason"] += "; ответы записаны, но по ним нельзя судить о Jellyfin"
        systems.append(row)
    for name, items in extra.items():
        systems.append({"name": name, "measured": True, "about": {},
                        **cuts(keep(items), split_of, codes)})
    for name, reason in NOT_MEASURED.items():
        if name not in extra:
            systems.append({"name": name, "measured": False, "reason": reason})
    measured = {f"Jellyfin, {info['run']}": items for info, items in runs if info["valid"]}
    tables = same_tmdb(real["groups"], measured, split_of, codes) if real else {}
    return {
        "schema": 1, "date": datetime.date.today().isoformat(),
        "corpus": {**corpus, "cases": len(cases), "scored": scored, "compared": len(ours),
                   "left_out": scored - sum(i["work"] != "unscorable" for i in ours)},
        "categories": {c: names[c] for c in codes},
        "systems": systems,
        "same_tmdb": tables, "same_tmdb_date": real["date"] if real else None,
        "losses": {"categories": lost_categories(
            systems[0], [s for s in systems if s["name"] in measured]),
                   "same_tmdb": lost_same_tmdb(tables),
                   "cases": lost_cases(ours, measured)},
    }


# --- text -------------------------------------------------------------------

def day(iso):
    return ".".join(reversed(iso.split("-")))


def num(n):
    return f"{n:,}".replace(",", " ")


def pct(part, whole):
    return "—" if not whole else f"{100 * part / whole:.1f}".replace(".", ",") + " %"


def both(c, key="full"):
    return f"{pct(c[key], c['files'])} / {pct(c['silent'], c['files'])}"


def table(head, rows):
    return ["| " + " | ".join(head) + " |", "|---|" + "---:|" * (len(head) - 1),
            *("| " + " | ".join(str(c) for c in row) + " |" for row in rows), ""]


def group_name(code, names):
    return f"{code} {names[code]}" if code in names else {
        "всё": "**всё**", "movie": "фильмы", "show": "сериалы"}[code]


def same_tmdb_part(r):
    out = ["## На одном и том же TMDB: фильмы и сериалы", "",
           "Самое честное сравнение из двух: обе программы искали в настоящем TMDB. "
           f"Kinolune измерен {day(r['same_tmdb_date'])} (`baselines/v0/tmdb-real-t092.md`, "
           "`tmdb-real-test-t092.md`), "
           "Jellyfin — сейчас. Kinolune и Jellyfin `ru` "
           "искали на русском. Аниме в том замере Kinolune не было, и он считал только верную "
           "работу, без номера серии. «Отложенная часть» — кейсы, по которым правила Kinolune не "
           "подбирались; она важнее.", ""]
    for split, title in (("test", "Отложенная часть"), ("train+dev", "Остальной корпус")):
        rows = []
        for group, c in r["same_tmdb"][split].items():
            sizes = sorted({x["files"] for x in c.values()})
            rows.append([group_name(group, r["categories"]), " и ".join(map(num, sizes)),
                         *(both(x, "right") for x in c.values())])
        out += [f"### {title}", "", "Верная работа / молча неверная.", ""]
        names = ["Kinolune" if n == "kinolune" else n for n in c]
        out += table(["Группа", "Файлов", *names], rows)
    return out


def all_part(r):
    systems = r["systems"]
    synthetic = systems[0]["about"]["tmdb"] == "synthetic"

    def cells(get):
        return [both(get(s)) if s["measured"] else "не измерено" for s in systems]

    out = [f"## {'Часть корпуса' if r['corpus']['limit'] else 'Весь корпус'} вместе с аниме", ""]
    if synthetic:
        out += ["**Условия не равны, в пользу Kinolune.** Ключа TMDB у этого прогона не было, поэтому "
                "Kinolune искал в замене TMDB, где есть только фильмы и сериалы корпуса, а Jellyfin — в "
                "настоящем TMDB с тысячами тёзок. По этой таблице видно, на каких именах ошибается каждая "
                "программа, но говорить по ней «Kinolune точнее во столько-то раз» нельзя.", ""]
    out += ["«Полностью верно» — верная работа и, если у файла есть серия, верный номер серии. Второе "
            "число — молча неверно: программа сама выбрала чужой фильм или сериал.", ""]
    head = ["Группа", "Файлов", *(s["name"] for s in systems)]
    first = systems[0]
    rows = [["**всё**", num(first["all"]["files"]), *cells(lambda s: s["all"])],
            ["отложенная часть", num(first["test"]["files"]), *cells(lambda s: s["test"])]]
    rows += [[name, num(first["kinds"][k]["files"]), *cells(lambda s, k=k: s["kinds"][k])]
             for k, name in KINDS.items()]
    rows += [[f"{c} {name}", num(first["categories"][c]["files"]),
              *cells(lambda s, c=c: s["categories"][c])] for c, name in r["categories"].items()]
    return out + table(head, rows)


RUNS = {
    "en": "метаданные на английском — так Jellyfin настроен до выбора другого языка",
    "ru": "метаданные на русском, как у Kinolune",
    "mixed": "папки, где вместе лежат фильмы и сериалы, добавлены как «Смешанные», а не как «Сериалы»",
    "anidb": "официальный плагин AniDB, первый источник в библиотеках аниме",
}


def runs_part(r):
    runs = [s for s in r["systems"] if s["name"].startswith("Jellyfin")]
    out = ["Прогоны Jellyfin:", ""]
    for s in runs:
        parts = [RUNS.get(x, x) for x in s["about"]["run"].split("+")]
        out.append(f"- `{s['about']['run']}` — {'; '.join(parts)}."
                   + ("" if s["measured"] else f" Не измерено — {s['reason']}."))
    return out + [""]


def losses_part(r):
    names, lost = r["categories"], r["losses"]
    out = ["## Где Kinolune проигрывает", ""]
    say = {"full": "реже полностью верно", "right": "реже находит верную работу",
           "silent": "чаще ошибается молча"}
    def facts(beaten):
        return "; ".join(f"{say[b['measure']]} ({pct(b['kinolune'], 1)} против {pct(b['jellyfin'], 1)} "
                         f"у `{b['run'].partition(', ')[2]}`)" for b in beaten)

    out += ["Сравнение — с лучшим из прогонов Jellyfin в каждой строке.", ""]
    if lost["same_tmdb"]:
        out += ["На одном и том же TMDB:", ""]
        for x in lost["same_tmdb"]:
            part = "отложенная часть" if x["split"] == "test" else "остальной корпус"
            out.append(f"- {group_name(x['group'], names).strip('*')}, {part}: {facts(x['beaten'])}.")
        out += ["", "Имён здесь нет: ответы TMDB из того замера не публикуются, а в отчёте о нём "
                "остались только числа. Чтобы их увидеть, нужен повтор с ключом TMDB.", ""]
    if lost["categories"]:
        out += ["На всём корпусе:", ""]
        out += [f"- {x['category']} {names[x['category']]}: {facts(x['beaten'])}."
                for x in lost["categories"]]
        out.append("")
    else:
        out += ["На всём корпусе категорий, где Kinolune хуже, нет (условия не равны, см. выше).", ""]
    if lost["cases"]:
        what = {"wrong": "чужая работа", "episode": "не тот номер серии",
                "none": "не найдено", "review": "спросил человека"}
        out += ["### Имена, которые Jellyfin узнал, а Kinolune нет", "",
                f"Кандидаты на исправление. Групп: {len(lost['cases'])}, файлов: "
                f"{sum(c['files'] for c in lost['cases'])}. Сначала худшее. «Спросил человека» — "
                "не ошибка, но человеку пришлось бы отвечать.", ""]
        out += ["| Кейс | Категории | Что сделал Kinolune | Файлов | Верно у Jellyfin | Пример |",
                "|---|---|---|---:|---|---|"]
        for c in lost["cases"]:
            path = c["example"].replace("|", "\\|")
            out.append(f"| `{c['case']}` | {', '.join(c['categories'])} | {what[c['outcome']]} "
                       f"| {c['files']} | {', '.join(n.partition(', ')[2] for n in c['right_in'])} "
                       f"| `{path}` |")
        out.append("")
    return out


def short_part(r):
    out = ["## Коротко", ""]
    k = r["systems"][0]
    runs = [s for s in r["systems"] if s["name"].startswith("Jellyfin") and s["measured"]]

    def line(ours, theirs, key):
        return (f"Kinolune — {pct(ours[key], ours['files'])} и {num(ours['silent'])}; " + "; ".join(
            f"{name} — {pct(c[key], c['files'])} и {num(c['silent'])}" for name, c in theirs) + ".")

    if r["same_tmdb"]:
        row = r["same_tmdb"]["test"]["всё"]
        out += [f"- **Фильмы и сериалы, настоящий TMDB, отложенная часть (файлов: "
                f"{row['kinolune']['files']}).** Верная работа и число молчаливых ошибок: "
                + line(row["kinolune"], [x for x in row.items() if x[0] != "kinolune"], "right")]
    whole = "Часть корпуса" if r["corpus"]["limit"] else "Весь корпус"
    out += [f"- **{whole} с аниме (файлов: {num(k['all']['files'])}).** Полностью верно и число "
            "молчаливых ошибок: " + line(k["all"], [(s["name"], s["all"]) for s in runs], "full")
            + (" Здесь условия не равны, в пользу Kinolune: он искал в замене TMDB."
               if k["about"]["tmdb"] == "synthetic" else ""),
            f"- Kinolune не решает сам {pct(k['all']['undecided'], k['all']['files'])} файлов: их видно в "
            "приложении как вопрос. Jellyfin не спрашивает: что не нашёл, оставляет без ответа, "
            "остальное решает молча."]
    blank = [s["name"] for s in r["systems"] if s["name"] in NOT_MEASURED and not s["measured"]]
    if blank:
        out.append(f"- Не измерены: {', '.join(blank)}. Как их измерить — ниже.")
    return out + [""]


def method_part(r):
    corpus, k, j = r["corpus"], r["systems"][0]["about"], r["systems"][1]["about"]
    runs = [s["about"] for s in r["systems"] if s["name"].startswith("Jellyfin")]
    chosen = (f"{num(corpus['cases'])} кейсов с наименьшим SHA-256 от номера кейса"
              if corpus["limit"] else f"весь корпус v0, {num(corpus['cases'])} кейсов")
    out = [
        "## Как измерено", "", "```bash",
        "python tools/recognition-eval/external/baselines/versus.py" +
        (f" --runs {','.join(x['run'] for x in runs)}" if len(runs) > 1 else "") +
        (f" --limit {corpus['limit']}" if corpus["limit"] else ""),
        "# пересчитать отчёт по записанным ответам, без Docker:",
        "python tools/recognition-eval/external/baselines/versus.py --offline", "```", "",
        f"1. **Файлы.** {chosen[0].upper()}{chosen[1:]} ([формат и источники]"
        "(../../tools/recognition-eval/corpus/README.md)). Внутри — чёрное видео 64×36 нужной длины "
        "с нужными языками дорожек: самих фильмов нет, есть только имена и папки.",
        f"2. **Jellyfin {j['version']}** из официального образа (`{j['digest'][:19]}…`), {j['date']}. "
        f"Настроен через API как со страницы «Добавить библиотеку»: источники — какие отмечены по "
        f"умолчанию ({'; '.join(f'{t} — ' + (', '.join(f) or 'нет') for t, f in sorted(j['fetchers'].items()))}), "
        f"язык {j['language']} (остальные прогоны — так же, с отличиями из списка вверху). Картинки выключены: на распознавание они не влияют. "
        f"Библиотек: {j['libraries']}; фильмы и аниме-фильмы — в «Фильмы», остальное — в «Сериалы». "
        f"Скан шёл {str(j['scan_minutes']).replace('.', ',')} мин, неудачных запросов в журнале: "
        f"{j['provider_errors']}.",
        f"3. **Kinolune**, коммит `{k['commit']}`, {k['date']}: тот же код, что распознаёт медиатеку в "
        f"приложении (`pa-catalog`), порог автоматического решения {str(k['threshold']).replace('.', ',')}. "
        + ("TMDB — настоящий, язык ru-RU." if k["tmdb"] == "real" else
           "TMDB — замена из работ корпуса с русскими и оригинальными названиями (ключа не было)."),
        "4. **Подсчёт** один для всех (`pa-eval`). Работа верна, если совпали все общие с разметкой "
        "идентификаторы; серия — если верен номер хотя бы в одной схеме. Номер без сезона засчитывается "
        "и как сквозной, и как серия первого сезона. Трейлеры и бонусы засчитываются тому, к чему их "
        "прикрепила программа.",
        f"5. **Не сравнивались** файлы, у которых ответ Jellyfin нечем проверить: {corpus['left_out']} из "
        f"{num(corpus['scored'])} размеченных. У их "
        "работы в разметке нет ни TMDB, ни IMDb, ни TVDB. Правило "
        "смотрит на разметку, а не на ответ.", ""]
    return out


LIMITS = """## Чего эти числа не говорят

- Корпус составили мы: имена придумал генератор по образцу настоящих релизов. Правила Kinolune подбирались на train и dev этого корпуса, поэтому смотреть надо на отложенную часть. Часть её ошибок разработчики всё же видели (см. `baselines/v0/README.md`), полностью слепой она уже не считается.
- Как Kinolune узнаёт аниме на настоящем TMDB, не измерено. Там, где у Jellyfin нашёлся тёзка или свежий спин-офф, он может помешать и нам.
- Категории намеренно трудные и не отражают обычную домашнюю медиатеку: там доля простых имён выше у всех.
- Jellyfin не спрашивает человека, а Kinolune спрашивает. Поэтому «верно» и «молча неверно» надо читать вместе: осторожная программа проигрывает в первом и выигрывает во втором.
- Ответы TMDB меняются со временем: новый скан даст немного другие числа. Замер Kinolune на настоящем TMDB сделан раньше этого скана, на коде того дня.
- В Jellyfin можно поправить имена файлов, поставить другие плагины или выбрать работу вручную. Здесь он такой, какой сразу после установки.

## Plex и Infuse: как измерить

Числа не придуманы: столбцы пусты, пока никто не провёл замер.

- **Plex.** Нужна учётная запись. Запустить официальный образ `plexinc/pms-docker` с тем же деревом файлов (его оставляет `jellyfin.py stubs`), создать те же библиотеки с агентами по умолчанию и русским языком, дождаться скана. Решения отдаёт сам сервер: `/library/sections/<номер>/all?includeGuids=1` (идентификаторы TMDB, IMDb, TVDB) и пути файлов в `Media/Part`.
- **Infuse.** Нужен iPhone, iPad, Apple TV или Mac. Добавить то же дерево файлов как сетевую папку, дождаться обработки и записать, что показано у каждого файла: выгрузки у программы нет, поэтому разумно взять часть корпуса (`--limit 200`, выбор по правилу).

Результат записать в том же виде, что `tools/recognition-eval/baselines/versus/*.predictions.jsonl`, и добавить столбец: `versus.py --offline --extra "Plex=plex.jsonl"`.
"""


def markdown(r):
    out = ["<!-- SPDX-" "License-Identifier: MPL-2.0 -->",  # split: not this file's tag
           "# Распознавание: Kinolune и Jellyfin на одних и тех же именах", "",
           f"Отчёт DOC-010, {day(r['date'])}. Файл целиком пишет скрипт (`versus.py`), руками его не правят; те же "
           "числа — в [`recognition-versus.json`](recognition-versus.json).", ""]
    out += short_part(r)
    out += runs_part(r)
    if r["same_tmdb"]:
        out += same_tmdb_part(r)
    out += all_part(r) + losses_part(r) + method_part(r)
    return "\n".join(out) + "\n" + LIMITS

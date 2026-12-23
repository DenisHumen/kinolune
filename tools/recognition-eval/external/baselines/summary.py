# SPDX-License-Identifier: MPL-2.0
"""META-004: one table of "where everyone fails" from `pa-eval run` reports.

    python3 -I summary.py --taxonomy TAXONOMY.json --md OUT.md \
        "guessit + поиск=guessit.json" "Kinolune, медиатека=library.json" ...

For every system and category: work recall (auto and correct, of all
scorable files), silent errors (auto and wrong) and "fully right" — auto,
correct work and, when the file has labelled episodes, the right episode in
at least one numbering scheme. Deterministic: same reports, same bytes.
"""

import argparse
import json


def pct(n, d):
    return "—" if not d else f"{100 * n / d:.1f}".replace(".", ",") + " %"


def fully_right(item):
    if item["decision"] != "auto" or item["work"] != "correct":
        return False
    eps = item.get("episodes") or {}
    return not eps or any(eps.values())


def tally(items):
    scorable = [i for i in items if i["work"] != "unscorable"]
    auto = [i for i in scorable if i["decision"] == "auto"]
    return {
        "n": len(scorable),
        "right": sum(i["work"] == "correct" for i in auto),
        "silent": sum(i["work"] == "wrong" for i in auto),
        "full": sum(fully_right(i) for i in scorable),
        "eps_n": sum(bool(i.get("episodes")) for i in scorable),
        "eps_ok": sum(bool(i.get("episodes")) and fully_right(i) for i in scorable),
    }


def load(spec):
    name, _, path = spec.rpartition("=")
    with open(path, encoding="utf-8") as f:
        report = json.load(f)
    return name, report


def render(systems, taxonomy):
    names = {c["code"]: c["name_ru"] for c in taxonomy["categories"]}
    order = sorted(names, key=lambda c: int(c[1:]))
    out = ["<!-- SPDX-" "License-Identifier: MPL-2.0 -->",  # split: not this file's tag
           "# META-004: где проваливаются бейзлайны — таблицы",
           "",
           "Сгенерировано `external/baselines/summary.py` из отчётов `pa-eval run` "
           "(`corpus/gen/baselines.sh`), весь корпус v0. Выводы — в [`meta004.md`](meta004.md).",
           "",
           "«Верно» — авто-решение с верной работой, «тихие» — авто-решение с неверной "
           "работой, «полностью» — верная работа и, если у файла размечены эпизоды, верный "
           "эпизод хотя бы в одной схеме нумерации. Доли — от оцениваемых файлов.",
           "",
           "## Итог",
           "",
           "| Система | Порог | Оценено | Верно | Тихие ошибки | Полностью верно | Эпизод верно (из файлов с эпизодами) |",
           "|---|---:|---:|---:|---:|---:|---:|"]
    tallies = []
    for name, report in systems:
        items = report["items"]
        t = tally(items)
        tallies.append((name, report, items))
        out.append(f"| {name} | {report['auto_threshold']} | {t['n']} | {pct(t['right'], t['n'])} "
                   f"| {pct(t['silent'], t['n'])} ({t['silent']}) | {pct(t['full'], t['n'])} "
                   f"| {pct(t['eps_ok'], t['eps_n'])} |")
    out += ["", "## По категориям: полностью верно / тихие ошибки", "",
            "| Категория | Оценено | " + " | ".join(n for n, _, _ in tallies) + " |",
            "|---|---:|" + "---:|" * len(tallies)]
    for code in order:
        cells, count = [], 0
        for _, _, items in tallies:
            t = tally([i for i in items if code in i["categories"]])
            count = t["n"]
            cells.append(f"{pct(t['full'], t['n'])} / {pct(t['silent'], t['n'])}")
        out.append(f"| {code} {names[code]} | {count} | " + " | ".join(cells) + " |")
    out += ["", "## По типам: полностью верно / тихие ошибки", "",
            "| Тип | Оценено | " + " | ".join(n for n, _, _ in tallies) + " |",
            "|---|---:|" + "---:|" * len(tallies)]
    for kind in ("movie", "show", "anime"):
        cells, count = [], 0
        for _, _, items in tallies:
            t = tally([i for i in items if i.get("kind") == kind])
            count = t["n"]
            cells.append(f"{pct(t['full'], t['n'])} / {pct(t['silent'], t['n'])}")
        out.append(f"| {kind} | {count} | " + " | ".join(cells) + " |")
    fields = ("title", "year", "season", "episodes", "absolute", "number", "part", "release_group")
    # Jellyfin gives no parsed names at all: no column of zeros for it.
    parsing = [(n, r) for n, r, _ in tallies
               if any(p["correct"] for p in (r["overall"].get("parse") or {}).values())]
    if parsing:
        out += ["", "## Разбор имени по полям (точность)", "",
                "| Поле | " + " | ".join(n for n, _ in parsing) + " |",
                "|---|" + "---:|" * len(parsing)]
        for field in fields:
            cells = []
            for _, r in parsing:
                p = r["overall"]["parse"].get(field)
                cells.append(pct(p["correct"], p["labelled"]) if p else "—")
            out.append(f"| {field} | " + " | ".join(cells) + " |")
    return "\n".join(out) + "\n"


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--taxonomy", required=True)
    ap.add_argument("--md", required=True)
    ap.add_argument("reports", nargs="+", help="NAME=REPORT.json")
    args = ap.parse_args(argv)
    with open(args.taxonomy, encoding="utf-8") as f:
        taxonomy = json.load(f)
    text = render([load(s) for s in args.reports], taxonomy)
    with open(args.md, "w", encoding="utf-8") as f:
        f.write(text)


if __name__ == "__main__":
    main()

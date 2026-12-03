# SPDX-License-Identifier: MPL-2.0
"""META-004: guessit-style properties -> corpus `parse` fields.

guessit and hunch (a guessit port) name properties the same way. Shared by
`guessit_parses.py` and `hunch.sh`, so both parsers are judged by one rule
set — the same one `pa-eval external` uses for the META-023 test cases:
an `episode` without `season` counts as the absolute number.
"""

import json
import sys


def _first(v):
    return v[0] if isinstance(v, list) and v else v


def _int(v):
    v = _first(v)
    if isinstance(v, bool):
        return None
    if isinstance(v, (int, float)):
        return int(v)
    if isinstance(v, str) and v.isdigit():
        return int(v)
    return None


def _numbers(v):
    if v is None:
        return None
    items = v if isinstance(v, list) else [v]
    out = []
    for x in items:
        if isinstance(x, bool):
            continue
        if isinstance(x, (int, float)):
            out.append(float(x))
        elif isinstance(x, str):
            try:
                out.append(float(x))
            except ValueError:
                pass
    return out or None


def _text(v):
    v = _first(v)
    if v is None:
        return None
    v = str(v).strip()
    return v or None


def to_line(path, props):
    """One fixture line for `pa-eval run --recognizer search --parses`."""
    parse = {}
    title = _text(props.get("title"))
    if title:
        parse["title"] = title
    for key in ("year", "season", "part", "version"):
        n = _int(props.get(key))
        if n is not None and n >= 0:
            parse[key] = n
    episodes = _numbers(props.get("episode"))
    absolute = _numbers(props.get("absolute_episode"))
    if episodes and "season" not in parse and not absolute:
        absolute, episodes = episodes, None
    if episodes:
        parse["episodes"] = episodes
    if absolute:
        parse["absolute"] = absolute
    group = _text(props.get("release_group"))
    if group:
        parse["release_group"] = group
    crc = _text(props.get("crc32"))
    if crc:
        parse["crc32"] = crc.upper()
    line = {"path": path}
    kind = _text(props.get("type"))
    if kind in ("movie", "episode"):
        line["type"] = kind
    line["parse"] = parse
    return line


def case_line(case_id, files):
    """A fixture line: `files` are `(path, props)` pairs of one case."""
    return json.dumps(
        {"case": case_id, "files": [to_line(p, props) for p, props in files]},
        ensure_ascii=False,
        sort_keys=True,
    )


if __name__ == "__main__":
    # stdin: {"case", "files": [{"path", "props"}]} (hunch_driver) -> fixture.
    for raw in sys.stdin:
        if raw.strip():
            row = json.loads(raw)
            files = [(f["path"], f["props"]) for f in row["files"]]
            print(case_line(row["case"], files))

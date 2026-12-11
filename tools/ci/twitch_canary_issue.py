#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Twitch canary report -> GitHub issue (TWI-020, docs/dev/twitch-canary.md).

Reads the JSON report of `cargo run -p pa-twitch --example twitch_canary`
and, when a check failed, opens an issue (or comments on the open one with
the same title) that names the error type (`gql_hash_invalid`,
`integrity_required`, `usher_403`, ...) and carries a draft of the
remote-config edit: the next `serial` with the broken feature switched off,
so the app falls back to the embed player or hides the feature until a new
hash is found. The draft is unsigned; only the owner signs
(docs/dev/remote-config.md).

Only stdlib. `gh` does the GitHub side with the job's GITHUB_TOKEN
(`issues: write`). `--dry-run` prints the title and the body instead.

Usage:
  twitch_canary_issue.py --report canary.json --config config/remote-config.json \
      [--next tools/remote-config/remote-config.next.json] [--run-url URL] \
      [--dry-run] [--repo OWNER/NAME]
Exit code: 0 when every check passed or was skipped, 1 when something failed
(after the issue is filed), 2 on a bad report.
"""

from __future__ import annotations

import argparse
import copy
import datetime as dt
import json
import subprocess
import sys

LABEL = "twitch-canary"
TITLE = "Канарейка Twitch: {codes}"
DRILL_TITLE = "Канарейка Twitch (учебная проверка, --break-hash {op}): {codes}"

# What the app loses when an operation breaks, and the config switch that
# turns it off. Playback falls back to the official embed (ADR-0049).
OPERATIONS = {
    "PlaybackAccessToken": {
        "what": "нативный плеер (live и VOD)",
        "flags": {"twitch.gql_playback": False},
        "player": "embed",
    },
    "VideoPlayer_ChapterSelectButtonVideo": {
        "what": "главы VOD из GQL",
        "flags": {"twitch.chapters_gql": False},
    },
    "VideoMetadata": {
        "what": "категория VOD без глав",
        "drop_hash": True,
    },
    "VideoCommentsByOffsetOrCursor": {
        "what": "чат-replay VOD",
        "flags": {"twitch.chat_replay": False},
    },
    "ChannelPanels": {
        "what": "панели канала",
        "flags": {"twitch.panels_gql": False},
    },
    # BUG-065: without the hash clips go back to the official embed.
    "VideoAccessToken_Clip": {
        "what": "клипы в нашем плеере (без хэша — встроенный плеер Twitch)",
        "drop_hash": True,
    },
}

CODE_HINTS = {
    "gql_hash_invalid": (
        "Twitch не знает хэш persisted query (`PersistedQueryNotFound`): веб-клиент "
        "Twitch сменил запрос. Найти новый хэш (streamlink, yt-dlp или DevTools на "
        "twitch.tv) и вписать в `twitch.persisted_queries`; до этого — выключить функцию "
        "черновиком ниже."
    ),
    "integrity_required": (
        "GQL требует client-integrity токен, которого мы не делаем и не обходим. "
        "Выключить функцию черновиком ниже; нативный плеер уходит на embed."
    ),
    "usher_403": (
        "usher отвечает 403 на нескольких каналах подряд: не ограничение одного канала, "
        "а смена правил выдачи плейлистов. Выключить нативный плеер (embed)."
    ),
    "usher_error": "usher отвечает неожиданным статусом.",
    "gql_error": "GQL вернул другую ошибку — см. деталь.",
    "decode": "Ответ Twitch не совпадает с ожидаемой схемой (поменялся формат).",
    "embed": "Конфиг не включил нативный плеер — проверить флаги и kill-switch'и.",
    "network": "Twitch не ответил дважды (сеть раннера или сбой Twitch). Если повторится — разбираться.",
    "discovery": (
        "Не удалось найти эфиры обычным GQL-запросом, остальные проверки пропущены. "
        "Запустить вручную с `--live <login>` и `--vod <id>`."
    ),
    "unavailable": "Ни один из кандидатов не отдал плейлист.",
    "not_found": "Ни один из кандидатов не найден.",
}


def failures(report: dict) -> list[dict]:
    return [c for c in report.get("checks", []) if c.get("status") == "fail"]


def draft_config(
    config: dict, failed: list[dict], now: dt.datetime, min_serial: int = 0
) -> dict | None:
    """The next config with the broken features off; None when nothing to switch.

    `min_serial` is the serial of a prepared, not yet published document
    (tools/remote-config/remote-config.next.json): the draft goes after it.
    """
    draft = copy.deepcopy(config)
    changed = False
    for check in failed:
        rule = OPERATIONS.get(check.get("operation", ""))
        if rule is None or check.get("code") == "network":
            continue
        for flag, value in rule.get("flags", {}).items():
            if draft.setdefault("flags", {}).get(flag) != value:
                draft["flags"][flag] = value
                changed = True
        if "player" in rule and draft.setdefault("twitch", {}).get("player") != rule["player"]:
            draft["twitch"]["player"] = rule["player"]
            changed = True
        if rule.get("drop_hash"):
            queries = draft.setdefault("twitch", {}).setdefault("persisted_queries", {})
            if queries.pop(check["operation"], None) is not None:
                changed = True
    if not changed:
        return None
    draft["serial"] = max(int(config.get("serial", 0)), min_serial) + 1
    draft["issued_at"] = now.strftime("%Y-%m-%dT%H:%M:%SZ")
    return draft


def title(report: dict, failed: list[dict]) -> str:
    codes = ", ".join(sorted({c.get("code") or "?" for c in failed}))
    if report.get("break_hash"):
        return DRILL_TITLE.format(op=report["break_hash"], codes=codes)
    return TITLE.format(codes=codes)


def _cell(text: object) -> str:
    return str(text if text is not None else "—").replace("|", "\\|").replace("\n", " ")


def body(
    report: dict,
    config: dict,
    failed: list[dict],
    now: dt.datetime,
    run_url: str,
    min_serial: int = 0,
) -> str:
    lines = []
    if report.get("break_hash"):
        lines += [
            f"> Учебная проверка: хэш `{report['break_hash']}` испорчен намеренно "
            "(`--break-hash`). Конфиг менять не нужно, issue можно закрыть.",
            "",
        ]
    lines += [
        f"Ночная канарейка Twitch (TWI-020) нашла {len(failed)} сбой(я) "
        f"на конфиге `serial` {report.get('config_serial')}.",
        "",
        "| Проверка | Операция | Итог | Тип ошибки | Цель | Деталь |",
        "|---|---|---|---|---|---|",
    ]
    for c in report.get("checks", []):
        lines.append(
            "| "
            + " | ".join(
                _cell(x)
                for x in (
                    c.get("name"),
                    c.get("operation"),
                    c.get("status"),
                    f"`{c['code']}`" if c.get("code") else None,
                    c.get("target"),
                    c.get("detail"),
                )
            )
            + " |"
        )
    lines += ["", "### Что это значит", ""]
    for code in sorted({c.get("code") for c in failed if c.get("code")}):
        ops = sorted({c.get("operation", "?") for c in failed if c.get("code") == code})
        whats = sorted(
            {OPERATIONS[o]["what"] for o in ops if o in OPERATIONS}
        )
        lines.append(f"- `{code}` ({', '.join(ops)}): {CODE_HINTS.get(code, 'см. деталь.')}")
        if whats:
            lines.append(f"  Затронуто в приложении: {', '.join(whats)}.")
    draft = draft_config(config, failed, now, min_serial)
    lines += ["", "### Черновик правки remote-config", ""]
    if draft is None:
        lines.append(
            "Переключать нечего (сетевой сбой или функция уже выключена). Конфиг не трогать."
        )
    else:
        lines += [
            "Неподписанный черновик: следующий `serial`, сломанная функция выключена "
            "(нативный плеер → embed). Положить в `tools/remote-config/remote-config.next.json`, "
            "подписывает **только владелец** офлайн-ключом — шаги в `docs/dev/remote-config.md`. "
            "Если найден новый хэш, вместо выключения обновить `twitch.persisted_queries`.",
            "",
            "```json",
            json.dumps(draft, ensure_ascii=False, indent=2),
            "```",
        ]
    if run_url:
        lines += ["", f"Запуск: {run_url}"]
    lines += [
        "",
        "Повторить вручную: `gh workflow run twitch-canary.yml`; локально — "
        "`docs/dev/twitch-canary.md`.",
    ]
    return "\n".join(lines) + "\n"


def gh(*args: str, input_text: str | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["gh", *args], input=input_text, text=True, capture_output=True, check=False
    )


def file_issue(repo: str, issue_title: str, issue_body: str) -> str:
    """Comments on the open issue with the same title, else opens one."""
    found = gh(
        "issue", "list", "-R", repo, "--state", "open", "--search",
        f'"{issue_title}" in:title', "--json", "number,title", "--limit", "20",
    )
    if found.returncode == 0:
        for issue in json.loads(found.stdout or "[]"):
            if issue.get("title") == issue_title:
                n = str(issue["number"])
                done = gh("issue", "comment", n, "-R", repo, "--body-file", "-", input_text=issue_body)
                if done.returncode != 0:
                    raise RuntimeError(done.stderr.strip())
                return f"commented on #{n}"
    base = ["issue", "create", "-R", repo, "--title", issue_title, "--body-file", "-"]
    created = gh(*base, "--label", LABEL, input_text=issue_body)
    if created.returncode != 0:
        # The label comes from .github/labels.yml; do not fail over a missing label.
        created = gh(*base, input_text=issue_body)
    if created.returncode != 0:
        raise RuntimeError(created.stderr.strip())
    return created.stdout.strip()


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--report", required=True)
    p.add_argument("--config", default="config/remote-config.json")
    p.add_argument(
        "--next",
        default="tools/remote-config/remote-config.next.json",
        help="prepared unsigned config; the draft serial goes after it (missing file: ignored)",
    )
    p.add_argument("--run-url", default="")
    p.add_argument("--repo", default="DenisHumen/kinolune")
    p.add_argument("--dry-run", action="store_true")
    a = p.parse_args(argv)
    try:
        with open(a.report, encoding="utf-8") as f:
            report = json.load(f)
        with open(a.config, encoding="utf-8") as f:
            config = json.load(f)
    except (OSError, ValueError) as e:
        print(f"twitch_canary_issue: {e}", file=sys.stderr)
        return 2
    if report.get("schema") != 1 or not isinstance(report.get("checks"), list):
        print("twitch_canary_issue: not a canary report (schema 1)", file=sys.stderr)
        return 2
    min_serial = 0
    try:
        with open(a.next, encoding="utf-8") as f:
            min_serial = int(json.load(f).get("serial", 0))
    except (OSError, ValueError, AttributeError):
        pass
    failed = failures(report)
    if not failed:
        print(f"canary green: {len(report['checks'])} checks, no failure")
        return 0
    now = dt.datetime.now(dt.timezone.utc)
    t = title(report, failed)
    b = body(report, config, failed, now, a.run_url, min_serial)
    if a.dry_run:
        print(t)
        print()
        print(b)
    else:
        print(file_issue(a.repo, t, b))
    return 1


if __name__ == "__main__":
    sys.exit(main())

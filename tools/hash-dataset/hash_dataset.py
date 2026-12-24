#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""The open dataset "hash -> id": checks contributions and builds the dataset.

A contribution is the file the app writes ("contributions/<login>.txt"), one
per person. See README.md for the format and for why a pair is published only
after K people voted for it.

    hash_dataset.py check contributions/alice.txt
    hash_dataset.py check --author alice --changed contributions/alice.txt
    hash_dataset.py build contributions -o dataset.txt
"""

from __future__ import annotations

import argparse
import hashlib
import re
import sys
from collections import Counter, defaultdict
from pathlib import Path

HEADER = "kinolune-hash-dataset 1"
# People who must vote for the same pair before it is published.
K = 3
# A hash with two targets keeps one only if it has this many times more votes.
MAJORITY = 3
MAX_LINES = 500_000
MAX_EPISODES = 24

NUMBER = r"(?:0|[1-9][0-9]{0,9})"
ID = r"[1-9][0-9]{0,18}"
FILE = re.compile(rf"oshash:[0-9a-f]{{16}}:{ID}|ed2k:[0-9a-f]{{32}}:{ID}")
MOVIE = re.compile(rf"tmdb:movie:{ID}")
EPISODE = re.compile(rf"(tmdb:episode:{ID}):{NUMBER}:{NUMBER}|(anidb:episode:{ID}):{NUMBER}")
VOTE = re.compile(r"[0-9a-f]{32}")
LOGIN = re.compile(r"[A-Za-z0-9](?:-?[A-Za-z0-9]){0,38}")


class Bad(Exception):
    """The file cannot be accepted."""


def vote(file: str, target: str) -> str:
    """The vote for a pair; the same as `Record::vote` of the app."""
    return hashlib.sha256(f"{HEADER}\n{file} {target}".encode()).hexdigest()[:32]


def target_ok(target: str) -> bool:
    if MOVIE.fullmatch(target):
        return True
    keys = target.split(",")
    if len(keys) > MAX_EPISODES or len(set(keys)) != len(keys):
        return False
    matches = [EPISODE.fullmatch(k) for k in keys]
    return all(matches) and len({m[1] or m[2] for m in matches if m}) == 1


def provider(target: str) -> str:
    return target.split(":", 1)[0]


def read_contribution(text: str) -> tuple[set[str], set[tuple[str, str]]]:
    """Votes and open pairs of one person. An open pair is a vote too."""
    lines = text.split("\n")
    if lines[0] != HEADER:
        raise Bad(f"line 1 is not “{HEADER}”")
    if lines.pop() != "":
        raise Bad("no newline at the end")
    if len(lines) > MAX_LINES:
        raise Bad(f"more than {MAX_LINES} lines")
    if lines[1:] != sorted(set(lines[1:])):
        raise Bad("lines are not sorted, or repeat")
    votes: set[str] = set()
    pairs: set[tuple[str, str]] = set()
    for n, line in enumerate(lines[1:], 2):
        parts = line.split(" ")
        if parts[0] == "v" and len(parts) == 2 and VOTE.fullmatch(parts[1]):
            votes.add(parts[1])
        elif (
            parts[0] == "r"
            and len(parts) == 3
            and FILE.fullmatch(parts[1])
            and target_ok(parts[2])
        ):
            pairs.add((parts[1], parts[2]))
            votes.add(vote(parts[1], parts[2]))
        else:
            # The line is not shown: it may hold what should not be public.
            raise Bad(f"line {n} is not valid")
    return votes, pairs


def build(contributions: list[str], k: int = K) -> tuple[str, dict[str, int]]:
    """The dataset of these contributions, and what is in it."""
    votes: Counter[str] = Counter()
    pairs: set[tuple[str, str]] = set()
    for text in contributions:
        v, p = read_contribution(text)
        votes.update(v)
        pairs |= p
    told: set[str] = set()
    by_file: dict[tuple[str, str], list[tuple[int, str]]] = defaultdict(list)
    early = 0
    for file, target in pairs:
        n = votes[vote(file, target)]
        if n < k:
            early += 1
            continue
        told.add(vote(file, target))
        by_file[file, provider(target)].append((n, target))
    records, disputed = [], 0
    for (file, _), targets in by_file.items():
        targets.sort(key=lambda t: (-t[0], t[1]))
        if len(targets) > 1 and targets[0][0] < MAJORITY * targets[1][0]:
            disputed += 1
            continue
        records.append(f"r {file} {targets[0][1]} {targets[0][0]}")
    wanted = [f"w {v}" for v, n in votes.items() if n >= k and v not in told]
    text = "\n".join([HEADER, *sorted(records), *sorted(wanted)]) + "\n"
    stats = {
        "contributions": len(contributions),
        "records": len(records),
        "wanted": len(wanted),
        "disputed": disputed,
        "too_early": early,
    }
    return text, stats


def check_paths(author: str, changed: list[str]) -> None:
    """A pull request may change only the file of its author: one person, one
    vote."""
    if not LOGIN.fullmatch(author):
        raise Bad("not a GitHub login")
    own = f"contributions/{author}.txt".lower()
    if [c.lower() for c in changed] != [own]:
        raise Bad(f"the pull request may change only {own}")


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = parser.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("check", help="check one contribution")
    c.add_argument("file", nargs="?", type=Path)
    c.add_argument("--author", help="GitHub login of the pull request")
    c.add_argument("--changed", nargs="*", default=[], help="paths the pull request changes")
    b = sub.add_parser("build", help="build the dataset")
    b.add_argument("dir", type=Path)
    b.add_argument("-o", "--out", type=Path, required=True)
    b.add_argument("-k", type=int, default=K, help="people per pair, at least %(default)s")
    args = parser.parse_args(argv)
    try:
        if args.cmd == "check":
            if args.author is not None:
                check_paths(args.author, args.changed)
            path = args.file or Path(args.changed[0] if args.changed else "")
            votes, pairs = read_contribution(path.read_bytes().decode("ascii"))
            print(f"{path}: {len(votes)} votes, {len(pairs)} of them open")
            return 0
        if args.k < K:
            raise Bad(f"-k must be at least {K}")
        texts = []
        logins: set[str] = set()
        for path in sorted(args.dir.glob("*.txt")):
            login = path.stem.lower()
            if not LOGIN.fullmatch(login) or login in logins:
                raise Bad(f"{path}: not a GitHub login, or twice")
            logins.add(login)
            try:
                texts.append(path.read_bytes().decode("ascii"))
                read_contribution(texts[-1])
            except (Bad, UnicodeDecodeError) as e:
                raise Bad(f"{path}: {e}") from None
        text, stats = build(texts, args.k)
        args.out.write_text(text, encoding="ascii", newline="\n")
        print(", ".join(f"{k}: {v}" for k, v in stats.items()))
        return 0
    except (Bad, OSError, UnicodeDecodeError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

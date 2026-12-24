#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Agreement of two annotators (Cohen's kappa), and the merged corpus.

    python3 agreement.py A.jsonl B.jsonl [--min 0.8] [--merge DIR] [--corpus v0/dev.jsonl]...

Compares every file of the cases both people labelled: its role, the kind of
its work and its identity (canonical id and episodes). Exit code 1 when any
kappa is below --min or nothing was labelled twice.

--merge writes DIR/train.jsonl, dev.jsonl and test.jsonl. Where the two agree
the case becomes double_labelled, where they do not it becomes disputed. All
files of one work go to one split; a work known to --corpus keeps its split.
test.jsonl is the closed split: only for final reports, never for tuning, and
it does not belong in the public repository.
"""

import argparse
import collections
import hashlib
import os
import sys

from label_server import read_jsonl, write_jsonl

ASPECTS = ("role", "kind", "identity")


def kappa(pairs):
    """Cohen's kappa of [(a, b)]; 1.0 when both always gave the same single answer."""
    n = len(pairs)
    if not n:
        return None
    same = sum(a == b for a, b in pairs) / n
    left = collections.Counter(a for a, _ in pairs)
    right = collections.Counter(b for _, b in pairs)
    chance = sum(left[k] * right[k] for k in left) / (n * n)
    return 1.0 if chance == 1 else (same - chance) / (1 - chance)


def identity(work):
    """The canonical id (GUIDE §3), or the title while the id is missing."""
    ids = work["ids"]
    name = "anidb" if work["kind"] == "anime" else "tmdb"
    return f"{name}:{ids[name]}" if name in ids else "title:" + work["title"].casefold()


def episode(kind, ep):
    """The numbers GUIDE §5 requires; TVDB orders count only without them."""
    numbering = ep.get("numbering") or {}
    required = [s for s in (("anidb", "tmdb") if kind == "anime" else ("tmdb",)) if s in numbering]
    others = [s for s in ("tmdb_group", "tvdb_aired", "tvdb_dvd", "tvdb_absolute") if s in numbering]
    out = []
    for scheme in required or others[:1]:
        value = numbering[scheme]
        if isinstance(value, dict):
            value = ",".join(f"{k}={value[k]}" for k in sorted(value))
        out.append(f"{scheme}:{value}")
    return "+".join(out) or "date:" + str(ep.get("air_date"))


def answers(record):
    """{input file: {aspect: answer}}; a disc label covers the files below it."""
    works = {w["ref"]: w for w in record["labels"]["works"]}
    exact, discs = {}, {}
    for label in record["labels"]["files"]:
        work = works.get(label.get("work"))
        role = label["role"] + (f":{label['extra_type']}" if "extra_type" in label else "")
        if not work:
            answer = {"role": role, "kind": "none", "identity": "none"}
        else:
            episodes = sorted(episode(work["kind"], e) for e in label.get("episodes", []))
            part = [f"part {label['part']}"] if "part" in label else []
            answer = {"role": role, "kind": work["kind"],
                      "identity": " ".join([identity(work)] + episodes + part)}
        (exact if label.get("unit", "file") == "file" else discs)[label["path"]] = answer
    out = {}
    for f in record["input"]["files"]:
        path = f["path"]
        above = next((a for d, a in discs.items() if path.startswith(d + "/")), None)
        out[path] = exact.get(path) or above or {a: "unlabelled" for a in ASPECTS}
    return out


def compare(a, b):
    """({aspect: [(a, b)]}, [(case, path, aspect, a, b)]) over the shared cases."""
    pairs = {aspect: [] for aspect in ASPECTS}
    differences = []
    for case_id in sorted(set(a) & set(b)):
        left, right = answers(a[case_id]), answers(b[case_id])
        if set(left) != set(right):
            raise ValueError(f"{case_id}: the two people saw different files")
        for path in left:
            for aspect in ASPECTS:
                x, y = left[path][aspect], right[path][aspect]
                pairs[aspect].append((x, y))
                if x != y:
                    differences.append((case_id, path, aspect, x, y))
    return pairs, differences


def split_keys(record):
    """Ids that tie a case to a split: a franchise shares its TMDB id."""
    for work in record["labels"]["works"]:
        for name in ("tmdb", "anidb"):
            if name in work["ids"]:
                yield f"{name}:{work['ids'][name]}"


def split_of(record, known):
    keys = list(split_keys(record))
    for key in keys:
        if key in known:
            return known[key]
    h = int(hashlib.sha256(("split:v1:" + (keys[0] if keys else record["id"])).encode()).hexdigest(), 16) % 100
    return "train" if h < 60 else "dev" if h < 80 else "test"


def merge(a, b, differences, known):
    disputed = {d[0] for d in differences}
    out = []
    for case_id in sorted(set(a) | set(b)):
        record = dict(a.get(case_id) or b[case_id])
        if case_id in a and case_id in b:
            review = dict(record["review"])
            review["annotators"] = sorted({*a[case_id]["review"]["annotators"], *b[case_id]["review"]["annotators"]})
            review["double_labelled"] = True
            statuses = {a[case_id]["review"]["status"], b[case_id]["review"]["status"]}
            if case_id in disputed or "disputed" in statuses:
                review["status"] = "disputed"
            elif "draft" in statuses:
                review["status"] = "draft"
            record["review"] = review
        record["split"] = split_of(record, known)
        for key in split_keys(record):
            known.setdefault(key, record["split"])
        out.append(record)
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("a")
    ap.add_argument("b")
    ap.add_argument("--min", type=float, default=0.8)
    ap.add_argument("--merge", metavar="DIR")
    ap.add_argument("--corpus", action="append", default=[], help="existing corpus: its works keep their split")
    args = ap.parse_args()
    a, b = ({r["id"]: r for r in read_jsonl(p)} for p in (args.a, args.b))
    names = [{n for r in side.values() for n in r["review"]["annotators"]} for side in (a, b)]
    if names[0] & names[1]:
        ap.error("both files are by the same person: " + ", ".join(sorted(names[0] & names[1])))
    pairs, differences = compare(a, b)
    shared = len(set(a) & set(b))
    print(f"{shared} cases and {len(pairs['role'])} files labelled twice")
    ok = shared > 0
    for aspect in ASPECTS:
        value = kappa(pairs[aspect])
        if value is not None:
            ok = ok and value >= args.min
            print(f"  kappa {aspect}: {value:.3f}" + ("" if value >= args.min else f", below {args.min}"))
    for case_id, path, aspect, x, y in differences:
        print(f"{case_id}\t{aspect}\t{path}\t{x}\t{y}")
    if args.merge:
        known = {}
        for path in args.corpus:
            for record in read_jsonl(path):
                for key in split_keys(record):
                    known.setdefault(key, record["split"])
        records = merge(a, b, differences, known)
        os.makedirs(args.merge, exist_ok=True)
        for split in ("train", "dev", "test"):
            part = [r for r in records if r["split"] == split]
            write_jsonl(os.path.join(args.merge, split + ".jsonl"), part)
            print(f"{split}: {len(part)} cases")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())

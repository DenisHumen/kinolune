#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Split a Flutter package's test files into balanced shards for CI.

`flutter test --total-shards` splits the tests *inside* every file, so each
shard still compiles all files one by one; this script gives each shard a
whole-file list instead. Files are weighed by tools/ci/flutter-test-timings.tsv
(seconds per file from `flutter test --reporter json`) and spread with the
longest-first greedy rule, so the shards end at about the same time. A file
missing from the table weighs the median, so new tests are never dropped:
every file lands in exactly one shard.

  flutter_shard.py list  --dir clients/flutter/app --shards 4 --index 1
  flutter_shard.py list  --dir clients/flutter/app --shards 2 --index 1 --files impacted.txt
  flutter_shard.py plan  --dir clients/flutter/app --shards 4
  flutter_shard.py timings report1.json [report2.json ...] > tools/ci/flutter-test-timings.tsv

`--files` limits the plan to the listed test files (paths relative to --dir,
one per line; a pull request's impacted tests, tools/ci/flutter_impacted.py).
Listed files that do not exist are dropped; a shard may come out empty.

`timings` reads JSON reports (the shards upload theirs as artifacts) and keeps,
per file, the time from its first test start to its last test end.
"""

import argparse
import json
import os
import statistics
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_TIMINGS = os.path.join(HERE, "flutter-test-timings.tsv")
# Every file is compiled and started on its own: a fixed cost on top of its tests.
PER_FILE_OVERHEAD = 2.0


def test_files(package_dir):
    out = []
    root = os.path.join(package_dir, "test")
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if not d.startswith("."))
        for name in filenames:
            if name.endswith("_test.dart"):
                path = os.path.join(dirpath, name)
                out.append(os.path.relpath(path, package_dir).replace(os.sep, "/"))
    return sorted(out)


def read_timings(path):
    timings = {}
    if not os.path.exists(path):
        return timings
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            seconds, file = line.split("\t", 1)
            timings[file] = float(seconds)
    return timings


def plan(files, timings, shards):
    known = [timings[f] for f in files if f in timings]
    default = statistics.median(known) if known else 1.0
    weight = {f: timings.get(f, default) + PER_FILE_OVERHEAD for f in files}
    bins = [[0.0, i, []] for i in range(shards)]
    # Longest first; ties by name so every runner computes the same plan.
    for f in sorted(files, key=lambda f: (-weight[f], f)):
        target = min(bins, key=lambda b: (b[0], b[1]))
        target[0] += weight[f]
        target[2].append(f)
    return [(load, sorted(fs)) for load, _, fs in bins]


def cmd_timings(reports):
    start, end, suites, tests = {}, {}, {}, {}
    for report in reports:
        with open(report, encoding="utf-8") as f:
            for line in f:
                try:
                    e = json.loads(line)
                except ValueError:
                    continue
                kind = e.get("type")
                if kind == "suite":
                    suites[(report, e["suite"]["id"])] = e["suite"]["path"]
                elif kind == "testStart":
                    key = (report, e["test"]["suiteID"])
                    tests[(report, e["test"]["id"])] = key
                    start.setdefault(key, e["time"])
                elif kind == "testDone":
                    key = tests.get((report, e["testID"]))
                    if key is not None:
                        end[key] = max(end.get(key, 0), e["time"])
    out = {}
    for key, path in suites.items():
        if key in start and key in end:
            rel = path[path.index("test/"):] if "test/" in path else path
            out[rel] = max(out.get(rel, 0.0), (end[key] - start[key]) / 1000)
    print("# SPDX-" "License-Identifier: MPL-2.0")
    print("# seconds<TAB>test file; written by tools/ci/flutter_shard.py timings")
    for rel, seconds in sorted(out.items()):
        print(f"{seconds:.1f}\t{rel}")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    for name in ("list", "plan"):
        s = sub.add_parser(name)
        s.add_argument("--dir", required=True, help="Flutter package directory")
        s.add_argument("--shards", type=int, required=True)
        s.add_argument("--timings", default=DEFAULT_TIMINGS)
        s.add_argument("--files", help="only these test files (one per line, relative to --dir)")
        if name == "list":
            s.add_argument("--index", type=int, required=True, help="1-based shard index")
    t = sub.add_parser("timings")
    t.add_argument("reports", nargs="+")
    a = p.parse_args()

    if a.cmd == "timings":
        cmd_timings(a.reports)
        return 0
    if a.shards < 1:
        p.error("--shards must be at least 1")
    files = test_files(a.dir)
    if not files:
        print(f"no *_test.dart under {a.dir}/test", file=sys.stderr)
        return 1
    if a.files:
        with open(a.files, encoding="utf-8") as f:
            wanted = {line.strip() for line in f if line.strip()}
        files = [f for f in files if f in wanted]
    shards = plan(files, read_timings(a.timings), a.shards)
    if a.cmd == "plan":
        for i, (load, fs) in enumerate(shards, 1):
            print(f"shard {i}: {len(fs)} files, ~{load:.0f} s")
        return 0
    if not 1 <= a.index <= a.shards:
        p.error("--index must be in 1..--shards")
    chosen = shards[a.index - 1][1]
    if chosen:  # nothing at all for an empty shard: not even a blank line
        print("\n".join(chosen))
    return 0


if __name__ == "__main__":
    sys.exit(main())

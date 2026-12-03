#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# META-028: measure the library's TMDB matcher (META-013) on real TMDB
# responses. The first run records local tapes from live TMDB with your own
# key; later runs replay them offline. Tapes hold TMDB data and are never
# committed (TMDB terms): they live in tools/recognition-eval/.tmdb-tapes/
# (git-ignored). Only the metric reports go to baselines/v0.
#
#   TMDB_API_KEY=... tools/recognition-eval/corpus/gen/real-tmdb.sh
#
# The key comes from TMDB_API_KEY or, if unset, from PA_TMDB_API_KEY in
# .env.local at the repository root (read, not sourced). It is only passed
# to pa-eval through the environment and never written anywhere.
#
# Environment: PA_EVAL (path to a built pa-eval, skips the cargo build),
# TAPES (tape directory), RERECORD=1 (drop old tapes and record again).
# Exit code: 0 — META-028 targets met, 1 — a target missed, 2 — setup error.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
corpus="$here/../v0"
out="$here/../../baselines/v0"
root="$(cd "$here/../../../.." && pwd)"
tapes="${TAPES:-$root/tools/recognition-eval/.tmdb-tapes}"

if [ -n "${PA_EVAL:-}" ]; then
    bin="$PA_EVAL"
else
    cargo build --quiet --release --manifest-path "$root/Cargo.toml" -p pa-eval
    bin="${CARGO_TARGET_DIR:-$root/target}/release/pa-eval"
fi

if [ -z "${TMDB_API_KEY:-}" ] && [ -f "$root/.env.local" ]; then
    TMDB_API_KEY="$(sed -n 's/^[[:space:]]*\(export[[:space:]]\+\)\{0,1\}PA_TMDB_API_KEY[[:space:]]*=[[:space:]]*//p' \
        "$root/.env.local" | tail -n 1 | tr -d "\"'\r")"
    export TMDB_API_KEY
fi

mkdir -p "$tapes"
if [ "${RERECORD:-0}" = 1 ]; then
    rm -f "$tapes"/*.tape.jsonl
fi

tmdb=(--recognizer tmdb --kinds movie,show)
# One tape per run: the matcher asks for more (translations, details) when
# nothing reaches the threshold, so each threshold records its own requests.
run() { # name threshold json md files...
    local name="$1" threshold="$2" json="$3" md="$4"
    shift 4
    local tape="$tapes/$name.tape.jsonl" source
    if [ -s "$tape" ]; then
        source=(--tape "$tape")
    elif [ -n "${TMDB_API_KEY:-}" ]; then
        echo "recording $name from live TMDB..." >&2
        source=(--record-tmdb "$tape")
    else
        echo "no tape $tape and no TMDB_API_KEY (or PA_TMDB_API_KEY in .env.local)" >&2
        exit 2
    fi
    "$bin" run "${tmdb[@]}" "${source[@]}" --threshold "$threshold" \
        --json "$json" --md "$md" "$@"
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

train=("$corpus/train.jsonl" "$corpus/dev.jsonl")
run train-dev-t075 0.75 "$tmp/train-dev-t075.json" "$out/tmdb-real.md" "${train[@]}"
run train-dev-t092 0.92 "$tmp/train-dev-t092.json" "$out/tmdb-real-t092.md" "${train[@]}"
run test-t075 0.75 "$tmp/test-t075.json" "$out/tmdb-real-test.md" "$corpus/test.jsonl"
run test-t092 0.92 "$tmp/test-t092.json" "$out/tmdb-real-test-t092.md" "$corpus/test.jsonl"

# Targets (ROADMAP META-028): accuracy (Recall at the 0.75 acceptance
# threshold) >= 85 % on the western test subset, 0 silent errors at 0.92.
python3 - "$tmp" <<'PY'
import json, sys
tmp = sys.argv[1]
def overall(name):
    with open(f"{tmp}/{name}.json") as f:
        return json.load(f)["overall"]
rows = []
for split in ("train-dev", "test"):
    a, b = overall(f"{split}-t075"), overall(f"{split}-t092")
    rows.append((split, a["scorable"], a["recall"], a["silent_errors"], b["coverage"], b["silent_errors"]))
print("| Срез | Оценено | Точность (0.75) | Тихие ошибки на 0.75 | Coverage на 0.92 | Тихие ошибки на 0.92 |")
print("|---|---:|---:|---:|---:|---:|")
for split, n, recall, silent75, coverage, silent92 in rows:
    print(f"| {split} | {n} | {recall * 100:.2f} % | {silent75} | {coverage * 100:.2f} % | {silent92} |")
_, _, recall, _, _, silent92 = rows[1]
ok = recall >= 0.85 and silent92 == 0
print(f"META-028 test: accuracy {recall * 100:.2f} % (>= 85 %), silent errors at 0.92: {silent92} (0) -> "
      + ("OK" if ok else "MISSED"))
sys.exit(0 if ok else 1)
PY

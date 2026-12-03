#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# META-025: check the draft episode positions of corpus v0 against TMDB and
# TheTVDB, then regenerate the corpus with the verdicts and recompute the
# baselines. The first run records a local tape from the live providers with
# your own keys; later runs replay it offline (and only ask for what the
# tape lacks). The tape holds provider data and is never committed (TMDB and
# TheTVDB terms): it lives in tools/recognition-eval/.tmdb-tapes/
# (git-ignored). Only the verdicts (gen/positions.json), the corpus and the
# reports are committed.
#
#   TMDB_API_KEY=... TVDB_API_KEY=... tools/recognition-eval/corpus/gen/real-positions.sh
#
# Keys come from TMDB_API_KEY / TVDB_API_KEY (+ TVDB_PIN) or, if unset, from
# PA_TMDB_API_KEY / PA_TVDB_API_KEY / PA_TVDB_PIN in .env.local at the
# repository root (read, not sourced). They are only passed to pa-eval
# through the environment and never written anywhere. Without a TheTVDB key
# the TheTVDB absolute positions stay unchecked (their records stay draft).
#
# Environment: PA_EVAL (path to a built pa-eval, skips the cargo build),
# TAPE (tape file), RERECORD=1 (drop the tape and record again),
# NO_BASELINES=1 (verdicts and corpus only).
# Exit code: 0 — every position checked, 1 — some stay unchecked (the
# verdicts are written anyway), 2 — setup error.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../../../.." && pwd)"
tape="${TAPE:-$root/tools/recognition-eval/.tmdb-tapes/positions.tape.jsonl}"

if [ -n "${PA_EVAL:-}" ]; then
    bin="$PA_EVAL"
else
    cargo build --quiet --release --manifest-path "$root/Cargo.toml" -p pa-eval
    bin="${CARGO_TARGET_DIR:-$root/target}/release/pa-eval"
fi

env_local() { # NAME -> value of NAME in .env.local, if any
    [ -f "$root/.env.local" ] || return 0
    sed -n "s/^[[:space:]]*\(export[[:space:]]\+\)\{0,1\}$1[[:space:]]*=[[:space:]]*//p" \
        "$root/.env.local" | tail -n 1 | tr -d "\"'\r"
}
: "${TMDB_API_KEY:=$(env_local PA_TMDB_API_KEY)}"
: "${TVDB_API_KEY:=$(env_local PA_TVDB_API_KEY)}"
: "${TVDB_PIN:=$(env_local PA_TVDB_PIN)}"
# `.env.example` ships placeholders: they are not keys.
[ "$TMDB_API_KEY" = changeme ] && TMDB_API_KEY=
[ "$TVDB_API_KEY" = changeme ] && TVDB_API_KEY=
export TMDB_API_KEY TVDB_API_KEY TVDB_PIN

mkdir -p "$(dirname "$tape")"
if [ "${RERECORD:-0}" = 1 ]; then
    rm -f "$tape"
fi
live=()
if [ -n "$TMDB_API_KEY" ] || [ -n "$TVDB_API_KEY" ]; then
    live=(--live)
elif [ ! -s "$tape" ]; then
    echo "no tape $tape and no TMDB_API_KEY/TVDB_API_KEY (or PA_* keys in .env.local)" >&2
    exit 2
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
python3 "$here/generate.py" --plan "$tmp/plan.json"
status=0
"$bin" positions --plan "$tmp/plan.json" --tape "$tape" "${live[@]}" \
    --out "$here/positions.json" --checked "$(date -u +%F)" || status=$?
if [ "$status" -gt 1 ]; then
    exit "$status"
fi

if [ "${NO_BASELINES:-0}" = 1 ]; then
    python3 "$here/generate.py"
else
    # Regenerates the corpus (generate.py reads positions.json) and every
    # baseline report.
    "$here/baselines.sh"
fi
cargo run --quiet --release --manifest-path "$root/Cargo.toml" -p pa-recognition-eval \
    --bin corpus-validate -- --strict --quiet --min-per-category 50 "$here/../v0"/*.jsonl
exit "$status"

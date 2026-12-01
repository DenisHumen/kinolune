#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# META-023: score the product parser on the guessit and anitomy test cases.
# Fetches the pinned upstream files (fetch.sh), then runs `pa-eval external`
# with the regression threshold. Extra arguments go to `pa-eval external`
# (`--md report.md`, `--misses .cache/misses.jsonl`).
#
#   tools/recognition-eval/external/run.sh [--md OUT.md] [--json OUT.json] ...
#
# Exit code 1: guessit case accuracy below MIN_CASE_PCT (default 85).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
cache="${CACHE_DIR:-$here/.cache}"
"$here/fetch.sh" "$cache" >/dev/null

cargo run --quiet --release --locked --manifest-path "$root/Cargo.toml" -p pa-eval -- external \
  --guessit "$cache/guessit-episodes.yml" \
  --guessit "$cache/guessit-movies.yml" \
  --guessit "$cache/guessit-various.yml" \
  --anitomy "$cache/anitomy-data.json" \
  --source "guessit@6eb95dc39931 (LGPL-3.0, episodes/movies/various.yml)" \
  --source "anitomy@8498b538f5dd (MPL-2.0, test/data.json)" \
  --min-case-pct "${MIN_CASE_PCT:-85}" \
  "$@"

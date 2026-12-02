#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# QA-005: runs the fuzz targets one after another, each for SECONDS, from
# the seed corpus of the tests (seeds.py). Needs a nightly toolchain and
# cargo-fuzz (docs/qa/fuzzing.md). Exits non-zero on the first crash; the
# input lands in core/fuzz/artifacts/<target>/.
#
#   core/fuzz/run.sh 60                     # every target, one minute each
#   core/fuzz/run.sh 1800 sync_frame        # one target, half an hour
#   FUZZ_TOOLCHAIN=nightly core/fuzz/run.sh # another toolchain
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
seconds="${1:-60}"
shift || true
toolchain="${FUZZ_TOOLCHAIN:-nightly}"
mapfile -t all < <(cargo +"$toolchain" fuzz list --fuzz-dir "$here")
targets=("$@")
[ ${#targets[@]} -gt 0 ] || targets=("${all[@]}")

python3 "$here/seeds.py" "${targets[@]}"
for t in "${targets[@]}"; do
    echo "== $t: ${seconds}s"
    cargo +"$toolchain" fuzz run --fuzz-dir "$here" "$t" "$here/corpus/$t" -- \
        -max_total_time="$seconds" -timeout=10 -rss_limit_mb=2048 \
        -max_len=65536 -print_final_stats=1
done

#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# What a change does to recognition (CI-010): the corpus through the
# recognizers of BASE and of this tree, and the difference as Markdown.
#
#   tools/recognition-eval/compare.sh BASE_DIR OUT.md
#   git worktree add ../base origin/main && tools/recognition-eval/compare.sh ../base diff.md
#
# BASE_DIR is a checkout of the code before the change. Both sides read the
# corpus and the catalogs of this tree, so a corrected label is not taken for
# a change of the recognizer. train + dev only: the test split is for final
# reports. Offline except for the anime database (AOD_BUNDLE, or built by
# tools/anime-mappings/build.sh).
#
# Exit code: 0 ok, 1 silent errors grew by more than 0.2 p.p. overall or in a
# category, 2 usage or a run that failed.
set -euo pipefail

[ $# -eq 2 ] || { sed -n '4,17p' "$0" >&2; exit 2; }
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
base="$(cd "$1" && pwd)"
out="$2"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$root/target}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

build() { # DIR NAME
    # Cargo takes the crates of two checkouts for the same ones and compares
    # only file times: without this it answers with the other side's binary.
    # Dependencies stay.
    cargo clean --quiet --release --workspace --manifest-path "$1/Cargo.toml" || exit 2
    cargo build --quiet --release --locked --manifest-path "$1/Cargo.toml" -p pa-eval || exit 2
    cp "$CARGO_TARGET_DIR/release/pa-eval" "$tmp/$2"
}
build "$base" base
build "$root" head

aod="${AOD_BUNDLE:-}"
if [ -z "$aod" ]; then
    "$root/tools/anime-mappings/build.sh" "$tmp/aod" >&2 || exit 2
    aod="$tmp/aod/anime-offline-ids.jsonl"
fi

data="$here/baselines/v0"
corpus=("$here/corpus/v0/train.jsonl" "$here/corpus/v0/dev.jsonl")
library=(--recognizer tmdb --synthetic-tmdb "$data/title-catalog.jsonl"
    --synthetic-tmdb "$data/tmdb-anime-catalog.jsonl" --anime "$aod"
    --anime-lists "$data/anime-lists-synthetic.xml")
scorer=(--recognizer scorer --anime "$aod" --catalog "$data/title-catalog.jsonl")

worse=0
: > "$out"
compare() { # TITLE NAME RUN_OPTIONS...
    local title="$1" name="$2" code=0; shift 2
    "$tmp/head" run "$@" --threshold 0.92 --json "$tmp/$name-head.json" --md /dev/null "${corpus[@]}" >&2 || exit 2
    printf '# %s\n\n' "$title" >> "$out"
    if ! "$tmp/base" run "$@" --threshold 0.92 --json "$tmp/$name-base.json" --md /dev/null "${corpus[@]}" >&2; then
        echo "Прежний \`pa-eval\` не прочитал корпус этой ветки: сравнить не с чем." >> "$out"
        return
    fi
    "$tmp/head" compare --baseline "$tmp/$name-base.json" --current "$tmp/$name-head.json" \
        --max-silent-regression-pp 0.2 --brief --md "$tmp/$name.md" || code=$?
    [ "$code" -le 1 ] || exit 2
    [ "$code" -eq 0 ] || worse=1
    # Its own title says only the names of the recognizers.
    tail -n +3 "$tmp/$name.md" >> "$out"
    echo >> "$out"
}
compare "Медиатека: как распознаёт приложение" library "${library[@]}"
compare "Скорер по локальному индексу, без сети" scorer "${scorer[@]}"
exit "$worse"

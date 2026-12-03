#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# META-004: record what guessit and hunch make of every corpus path, once.
# Needs the network (PyPI, crates.io) and python3 + cargo; everything they
# install lives in the git-ignored ../.cache and never reaches the product.
# The output is two fixtures in baselines/v0 that `corpus/gen/baselines.sh`
# replays offline:
#
#   tools/recognition-eval/external/baselines/record.sh
#
# Versions are pinned below; bump them on purpose and re-record.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
eval_dir="$(cd "$here/../.." && pwd)"
corpus=("$eval_dir"/corpus/v0/train.jsonl "$eval_dir"/corpus/v0/dev.jsonl "$eval_dir"/corpus/v0/test.jsonl)
out="$eval_dir/baselines/v0"
cache="${CACHE_DIR:-$here/../.cache}/baselines"

GUESSIT_VERSION=4.5.5   # LGPL-3.0, PyPI
HUNCH_VERSION=2.0.4     # MIT, crates.io

mkdir -p "$cache"

# guessit: a throwaway venv with the pinned release.
venv="$cache/guessit-$GUESSIT_VERSION"
if [ ! -x "$venv/bin/python" ]; then
    python3 -m venv "$venv"
    "$venv/bin/python" -m pip install --quiet --disable-pip-version-check "guessit==$GUESSIT_VERSION"
fi
"$venv/bin/python" "$here/guessit_parses.py" "${corpus[@]}" > "$out/meta004-guessit.parses.jsonl"

# hunch: a standalone crate outside the workspace, pinned exactly.
drv="$cache/hunch-driver"
mkdir -p "$drv/src"
cat > "$drv/Cargo.toml" <<TOML
[package]
name = "hunch-driver"
version = "0.0.0"
edition = "2024"
publish = false

[dependencies]
hunch = { version = "=$HUNCH_VERSION", default-features = false }
serde_json = "1"

[workspace]
TOML
cp "$here/hunch_driver.rs" "$drv/src/main.rs"
CARGO_TARGET_DIR="$drv/target" cargo build --quiet --release --manifest-path "$drv/Cargo.toml" ${CARGO_BUILD_JOBS:+-j "$CARGO_BUILD_JOBS"}
cat "${corpus[@]}" | "$drv/target/release/hunch-driver" | python3 -I "$here/convert.py" \
    > "$out/meta004-hunch.parses.jsonl"

wc -l "$out"/meta004-*.parses.jsonl
echo "guessit $GUESSIT_VERSION, hunch $HUNCH_VERSION → $out"
